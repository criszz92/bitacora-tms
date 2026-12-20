import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bitacora/features/admin/data/repositories/cuenta_corriente_repository.dart';
import 'package:bitacora/features/admin/domain/models/client_tariff_model.dart';
import 'package:bitacora/features/admin/domain/models/cuenta_corriente_model.dart';
import 'package:bitacora/features/admin/domain/services/cuenta_corriente_service.dart';

void main() {
  group('CuentaCorrienteService — Cálculo Neto / IVA 19% / Bruto', () {
    test('calcula con exactitud peso a peso desde Neto y desde Bruto', () {
      final desdeNeto = CuentaCorrienteService.calcularDesdeNeto(1000000);
      expect(desdeNeto.neto, 1000000);
      expect(desdeNeto.iva, 190000);
      expect(desdeNeto.total, 1190000);

      final desdeBruto = CuentaCorrienteService.calcularDesdeBruto(595000);
      expect(desdeBruto.neto, 500000);
      expect(desdeBruto.iva, 95000);
      expect(desdeBruto.total, 595000);
      expect(desdeBruto.neto + desdeBruto.iva, desdeBruto.total);

      // Caso con decimales: garantiza siempre neto + iva == total
      final impar = CuentaCorrienteService.calcularDesdeBruto(123456);
      expect(impar.neto + impar.iva, impar.total);
    });
  });

  group('CuentaCorrienteService — Compensación NC sobre Factura Pagada', () {
    test('escenario completo: Factura A PAGADA -> NC -> saldo a favor y alerta -> abono parcial Factura B -> cierre PAGADA_CON_COMPENSACION_NC y saldo \$0', () {
      final f1Date = DateTime(2026, 11, 5);
      final ncDate = DateTime(2026, 11, 12);
      final f2Date = DateTime(2026, 11, 20);
      final abonoDate = DateTime(2026, 12, 2);

      // 1) Factura A ya PAGADA ($1.000.000 neto + $190.000 IVA = $1.190.000 bruto)
      final facturaA = MovimientoCuentaCorriente(
        id: 'mov-fa',
        idEmpresa: 'emp-demo',
        clienteId: 'cli-mandante-1',
        clienteNombre: 'Mandante Anónimo S.A.',
        tipoMovimiento: TipoMovimientoCuentaCorriente.facturaEmitida,
        folioDte: '10001',
        referenciaOperativa: 'LIQ-101',
        montoNeto: 1000000,
        montoIva: 190000,
        montoTotal: 1190000,
        montoAbonado: 1190000,
        fechaDocumento: f1Date,
        periodoContable: '2026-11',
        estadoDocumento: EstadoDocumentoCuentaCorriente.pagada,
        creadoPor: 'admin-1',
        creadoAt: f1Date,
      );

      final abonoA = MovimientoCuentaCorriente(
        id: 'mov-abono-a',
        idEmpresa: 'emp-demo',
        clienteId: 'cli-mandante-1',
        clienteNombre: 'Mandante Anónimo S.A.',
        tipoMovimiento: TipoMovimientoCuentaCorriente.abonoBancario,
        folioDte: '10001',
        montoNeto: 1000000,
        montoIva: 190000,
        montoTotal: 1190000,
        numeroOperacion: 'OP-9001',
        fechaDocumento: f1Date.add(const Duration(days: 3)),
        periodoContable: '2026-11',
        estadoDocumento: EstadoDocumentoCuentaCorriente.pagada,
        creadoPor: 'admin-1',
        creadoAt: f1Date.add(const Duration(days: 3)),
      );

      // 2) Nota de Crédito sobre Factura A ya pagada ($100.000 neto + $19.000 IVA = $119.000 bruto)
      final ncSobreA = MovimientoCuentaCorriente(
        id: 'mov-nc-501',
        idEmpresa: 'emp-demo',
        clienteId: 'cli-mandante-1',
        clienteNombre: 'Mandante Anónimo S.A.',
        tipoMovimiento: TipoMovimientoCuentaCorriente.notaCredito,
        folioDte: '501',
        folioReferencia: '10001',
        referenciaOperativa: 'LIQ-101',
        montoNeto: 100000,
        montoIva: 19000,
        montoTotal: 119000,
        fechaDocumento: ncDate,
        periodoContable: '2026-11',
        estadoDocumento: EstadoDocumentoCuentaCorriente.pendiente,
        creadoPor: 'admin-1',
        creadoAt: ncDate,
      );

      // 3) Factura B posterior pendiente ($500.000 neto + $95.000 IVA = $595.000 bruto)
      final facturaB = MovimientoCuentaCorriente(
        id: 'mov-fb',
        idEmpresa: 'emp-demo',
        clienteId: 'cli-mandante-1',
        clienteNombre: 'Mandante Anónimo S.A.',
        tipoMovimiento: TipoMovimientoCuentaCorriente.facturaEmitida,
        folioDte: '10002',
        referenciaOperativa: 'LIQ-102',
        montoNeto: 500000,
        montoIva: 95000,
        montoTotal: 595000,
        fechaDocumento: f2Date,
        periodoContable: '2026-11',
        estadoDocumento: EstadoDocumentoCuentaCorriente.pendiente,
        creadoPor: 'admin-1',
        creadoAt: f2Date,
      );

      final movsAntes = [facturaA, abonoA, ncSobreA, facturaB];
      final resumenAntes = CuentaCorrienteService.calcularResumenMandante(
        movsAntes,
        clienteId: 'cli-mandante-1',
      );

      expect(resumenAntes.totalFacturadoBruto, 1785000);
      expect(resumenAntes.totalAbonado, 1190000);
      expect(resumenAntes.saldoPorCobrarBruto, 595000);
      expect(resumenAntes.saldoFavorMandante, 119000);
      expect(resumenAntes.saldoNetoPorCobrar, 476000);
      expect(resumenAntes.tieneAlertaCompensacion, isTrue);
      expect(
        resumenAntes.alertasCompensacionPendiente.single,
        contains('Factura #10001'),
      );
      expect(
        resumenAntes.alertasCompensacionPendiente.single,
        contains('\$119.000'),
      );

      // 4) Llega abono parcial de $476.000 para Factura B (diferencia exacta = $119.000 == NC #501)
      final imputacion = CuentaCorrienteService.evaluarImputacionMixta(
        factura: facturaB,
        montoAbonado: 476000,
        movimientosMandante: movsAntes,
        creadoPor: 'admin-1',
        fechaCompensacion: abonoDate,
      );

      expect(imputacion.calzaConNc, isTrue);
      expect(imputacion.diferencia, 119000);
      expect(
        imputacion.nuevoEstadoFactura,
        EstadoDocumentoCuentaCorriente.pagadaConCompensacionNc,
      );
      expect(imputacion.creditoNcAplicado?.notaCredito.folioDte, '501');
      expect(imputacion.asientoCompensacionPropuesto, isNotNull);
      expect(
        imputacion.asientoCompensacionPropuesto!.tipoMovimiento,
        TipoMovimientoCuentaCorriente.compensacionNc,
      );
      expect(imputacion.asientoCompensacionPropuesto!.folioReferencia, '501');
      expect(imputacion.asientoCompensacionPropuesto!.montoTotal, 119000);

      // 5) Aplicamos el abono + asiento COMPENSACION_NC y cerramos Factura B
      final abonoB = MovimientoCuentaCorriente(
        id: 'mov-abono-b',
        idEmpresa: 'emp-demo',
        clienteId: 'cli-mandante-1',
        clienteNombre: 'Mandante Anónimo S.A.',
        tipoMovimiento: TipoMovimientoCuentaCorriente.abonoBancario,
        folioDte: '10002',
        montoNeto: 400000,
        montoIva: 76000,
        montoTotal: 476000,
        numeroOperacion: 'OP-9055',
        fechaDocumento: abonoDate,
        periodoContable: '2026-12',
        estadoDocumento: EstadoDocumentoCuentaCorriente.pagadaConCompensacionNc,
        creadoPor: 'admin-1',
        creadoAt: abonoDate,
      );

      final facturaBCerrada = facturaB.copyWith(
        estadoDocumento: EstadoDocumentoCuentaCorriente.pagadaConCompensacionNc,
        montoAbonado: 595000,
        compensadoConFolio: '501',
      );

      final movsDespues = [
        facturaA,
        abonoA,
        ncSobreA,
        facturaBCerrada,
        abonoB,
        imputacion.asientoCompensacionPropuesto!,
      ];
      final resumenDespues = CuentaCorrienteService.calcularResumenMandante(
        movsDespues,
        clienteId: 'cli-mandante-1',
      );

      expect(resumenDespues.saldoFavorMandante, 0);
      expect(resumenDespues.saldoPorCobrarBruto, 0);
      expect(resumenDespues.saldoNetoPorCobrar, 0);
      expect(resumenDespues.tieneAlertaCompensacion, isFalse);
      expect(resumenDespues.creditosAbiertosNc, isEmpty);
    });

    test('abono parcial sin NC coincidente clasifica como PAGO_PARCIAL_EN_DISPUTA', () {
      final fDate = DateTime(2026, 12, 1);
      final facturaC = MovimientoCuentaCorriente(
        id: 'mov-fc',
        idEmpresa: 'emp-demo',
        clienteId: 'cli-mandante-2',
        clienteNombre: 'Mandante Dos Ltda.',
        tipoMovimiento: TipoMovimientoCuentaCorriente.facturaEmitida,
        folioDte: '20001',
        montoNeto: 420168,
        montoIva: 79832,
        montoTotal: 500000,
        fechaDocumento: fDate,
        periodoContable: '2026-12',
        estadoDocumento: EstadoDocumentoCuentaCorriente.pendiente,
        creadoPor: 'admin-1',
        creadoAt: fDate,
      );

      final resultado = CuentaCorrienteService.evaluarImputacionMixta(
        factura: facturaC,
        montoAbonado: 350000,
        movimientosMandante: [facturaC],
        creadoPor: 'admin-1',
      );

      expect(resultado.calzaConNc, isFalse);
      expect(resultado.diferencia, 150000);
      expect(
        resultado.nuevoEstadoFactura,
        EstadoDocumentoCuentaCorriente.pagoParcialEnDisputa,
      );
      expect(resultado.asientoCompensacionPropuesto, isNull);
    });
  });

  group('CuentaCorrienteRepository — Bloqueo PERIODO_CERRADO y Clientes Aditivos', () {
    test('rechaza registrar o modificar movimientos sobre un PERIODO_CERRADO', () async {
      final db = FakeFirebaseFirestore();
      final repo = CuentaCorrienteRepository(db: db);

      await repo.cerrarPeriodoContable(
        idEmpresa: 'emp-demo',
        periodo: '2026-11',
        cerradoPor: 'admin-1',
      );

      expect(
        await repo.isPeriodoCerrado(idEmpresa: 'emp-demo', periodo: '2026-11'),
        isTrue,
      );
      expect(
        await repo.isPeriodoCerrado(idEmpresa: 'emp-demo', periodo: '2026-12'),
        isFalse,
      );

      final movEnMesCerrado = MovimientoCuentaCorriente(
        id: 'mov-cerrado',
        idEmpresa: 'emp-demo',
        clienteId: 'cli-1',
        clienteNombre: 'Cliente Demo',
        tipoMovimiento: TipoMovimientoCuentaCorriente.facturaEmitida,
        folioDte: '30001',
        montoNeto: 100000,
        montoIva: 19000,
        montoTotal: 119000,
        fechaDocumento: DateTime(2026, 11, 15),
        periodoContable: '2026-11',
        creadoPor: 'admin-1',
        creadoAt: DateTime(2026, 11, 15),
      );

      await expectLater(
        () => repo.registrarMovimiento(movEnMesCerrado),
        throwsA(isA<PeriodoContableCerradoException>()),
      );
    });

    test('ClientTariffModel conserva retrocompatibilidad con documentos antiguos y serializa campos aditivos V1.1', () {
      // Documento antiguo sin campos V1.1
      final legacy = ClientTariffModel.fromMap({
        'idEmpresa': 'emp-1',
        'razonSocial': 'Cliente Antiguo',
        'aplicaSobreestadia': true,
        'horasLibresSobreestadia': 3.0,
        'valorHoraSobreestadia': 25000.0,
      }, 'cli-legacy');

      expect(legacy.plazoPagoDias, isNull);
      expect(legacy.horasLibresEspera, 3.0);
      expect(legacy.tarifaSobreestadiaHora, 25000.0);

      // Documento nuevo con campos V1.1
      final nuevo = legacy.copyWith(
        plazoPagoDias: 30,
        horasLibresEspera: 4.5,
        tarifaSobreestadiaHora: 32000,
      );
      final serialized = nuevo.toMap();
      expect(serialized['plazoPagoDias'], 30);
      expect(serialized['horasLibresEspera'], 4.5);
      expect(serialized['tarifaSobreestadiaHora'], 32000);

      final roundTrip = ClientTariffModel.fromMap(serialized, 'cli-nuevo');
      expect(roundTrip.plazoPagoDias, 30);
      expect(roundTrip.horasLibresEspera, 4.5);
      expect(roundTrip.tarifaSobreestadiaHora, 32000);
    });
  });
}

