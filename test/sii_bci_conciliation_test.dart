import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:bitacora/features/admin/domain/models/cuenta_corriente_model.dart';
import 'package:bitacora/features/admin/domain/services/bank_payroll_parser.dart';
import 'package:bitacora/features/admin/domain/services/cuenta_corriente_service.dart';
import 'package:bitacora/features/admin/domain/services/sii_dte_csv_parser.dart';

void main() {
  const empId = 'emp_test_anon';
  const cliId = 'cli_mandante_alfa';
  const cliNombre = 'Logística Pacífico Sur SpA';
  const adminUid = 'admin_uid_01';

  MovimientoCuentaCorriente buildFactura({
    required String id,
    required String folio,
    required double totalBruto,
    required DateTime fecha,
    String estado = EstadoDocumentoCuentaCorriente.pendiente,
    double montoAbonado = 0.0,
  }) {
    final d = CuentaCorrienteService.calcularDesdeBruto(totalBruto);
    return MovimientoCuentaCorriente(
      id: id,
      idEmpresa: empId,
      clienteId: cliId,
      clienteNombre: cliNombre,
      tipoMovimiento: TipoMovimientoCuentaCorriente.facturaEmitida,
      folioDte: folio,
      montoNeto: d.neto,
      montoIva: d.iva,
      montoTotal: d.total,
      montoAbonado: montoAbonado,
      fechaDocumento: fecha,
      periodoContable: CuentaCorrienteService.formatPeriodo(fecha),
      estadoDocumento: estado,
      creadoPor: adminUid,
      creadoAt: fecha,
    );
  }

  MovimientoCuentaCorriente buildNc({
    required String id,
    required String folioNc,
    required String folioFacturaRef,
    required double totalBruto,
    required DateTime fecha,
  }) {
    final d = CuentaCorrienteService.calcularDesdeBruto(totalBruto);
    return MovimientoCuentaCorriente(
      id: id,
      idEmpresa: empId,
      clienteId: cliId,
      clienteNombre: cliNombre,
      tipoMovimiento: TipoMovimientoCuentaCorriente.notaCredito,
      folioDte: folioNc,
      folioReferencia: folioFacturaRef,
      montoNeto: d.neto,
      montoIva: d.iva,
      montoTotal: d.total,
      fechaDocumento: fecha,
      periodoContable: CuentaCorrienteService.formatPeriodo(fecha),
      estadoDocumento: EstadoDocumentoCuentaCorriente.pendiente,
      creadoPor: adminUid,
      creadoAt: fecha,
    );
  }

  group('SiiDteCsvParser — CSV oficial SII (15 columnas) y diagnóstico tributario', () {
    test('parsea 4 Acuse Recibo, detecta Reclamado duplicado con IVA en riesgo, evita duplicados y calcula semáforo Ley 19.983', () {
      const csvSii = '\uFEFF'
          'Nro.;RUT Receptor;Nombre Empresa;Folio;Fecha Docto.;Tot. Reparos;Monto Neto;Monto Exento;Monto IVA;Monto Total;Fecha Recep.;Evento;Codigo Otro Impto;Valor Otro Impto;Tasa Otro Impto\r\n'
          '1;76.111.222-k;Logística Pacífico Sur SpA;9001;02/04/2026;0;1.000.000;0;190.000;1.190.000;03/04/2026;Acuse Recibo;;0;\r\n'
          '2;76.111.222-K;Logística Pacífico Sur SpA;9002;03/04/2026;0;800.000;0;152.000;952.000;04/04/2026;Acuse Recibo;;0;\r\n'
          '3;76.111.222-K;Logística Pacífico Sur SpA;9003;04/04/2026;0;500.000;0;95.000;595.000;05/04/2026;Acuse Recibo;;0;\r\n'
          '4;76.111.222-K;Logística Pacífico Sur SpA;9004;05/04/2026;0;600.000;0;114.000;714.000;06/04/2026;Acuse Recibo;;0;\r\n'
          '5;76.111.222-K;Logística Pacífico Sur SpA;9005;05/04/2026;0;600.000;0;114.000;714.000;06/04/2026;Reclamado;;0;\r\n'
          '6;76.111.222-K;Logística Pacífico Sur SpA;9006;10/04/2026;0;400.000;0;76.000;476.000;;;0;\r\n';

      // Simulamos que el folio 9001 ya existía previamente en Cuenta Corriente
      final existentes = [
        buildFactura(
          id: 'mov_9001',
          folio: '9001',
          totalBruto: 1190000,
          fecha: DateTime(2026, 4, 2),
        ),
      ];

      final diag = SiiDteCsvParser.diagnosticarCsv(
        rawCsv: csvSii,
        movimientosExistentes: existentes,
        fechaReferencia: DateTime(2026, 4, 15), // 5 días después del 10/04/2026
      );

      expect(diag.filasParseadas.length, 6);
      expect(diag.filasParseadas.first.rutReceptor, '76111222-K');

      // 4 Acuse Recibo: 1 ya registrado (9001) + 3 listos para importar (9002, 9003, 9004)
      expect(diag.yaRegistrados.length, 1);
      expect(diag.yaRegistrados.first.row.folio, '9001');
      expect(diag.listosParaImportar.length, 3);
      expect(
        diag.listosParaImportar.map((e) => e.row.folio).toList(),
        ['9002', '9003', '9004'],
      );
      expect(diag.totalBrutoListos, 952000 + 595000 + 714000);

      // 1 Folio Reclamado (9005) duplicado de 9004 (mismo monto y fecha) sin NC -> IVA en Riesgo = $114.000
      expect(diag.alertasReclamados.length, 1);
      final alerta = diag.alertasReclamados.first;
      expect(alerta.row.folio, '9005');
      expect(alerta.tieneNcAnuladora, isFalse);
      expect(alerta.ivaEnRiesgo, 114000);
      expect(alerta.esPosibleDuplicado, isTrue);
      expect(alerta.folioDuplicadoDe, '9004');
      expect(diag.totalIvaEnRiesgo, 114000);
      expect(diag.tieneAlertasRojas, isTrue);

      // 1 Folio sin acuse (9006, 10/04/2026 vs ref 15/04/2026 -> 5 días transcurridos, 3 restantes)
      expect(diag.semaforoLey19983.length, 1);
      final sem = diag.semaforoLey19983.first;
      expect(sem.row.folio, '9006');
      expect(sem.diasTranscurridos, 5);
      expect(sem.diasRestantes, 3);
      expect(sem.aceptacionTacitaCumplida, isFalse);
      expect(sem.nivel, 'AMARILLO');
    });

    test('tolera codificación Latin-1 (ISO-8859-1) y extingue IVA en riesgo si ya existe NC anuladora', () {
      const latin1Text =
          'Nro.;RUT Receptor;Nombre Empresa;Folio;Fecha Docto.;Tot. Reparos;Monto Neto;Monto Exento;Monto IVA;Monto Total;Fecha Recep.;Evento;Codigo Otro Impto;Valor Otro Impto;Tasa Otro Impto\n'
          '1;77.222.333-4;Transportes Ñuble Ltda.;9010;01/04/2026;0;300.000;0;57.000;357.000;02/04/2026;Reclamado;;0;\n';
      final bytes = Uint8List.fromList(latin1.encode(latin1Text));
      final decoded = SiiDteCsvParser.decodeBytes(bytes);

      final diag = SiiDteCsvParser.diagnosticarCsv(
        rawCsv: decoded,
        movimientosExistentes: [
          buildNc(
            id: 'nc_9010',
            folioNc: '301',
            folioFacturaRef: '9010',
            totalBruto: 357000,
            fecha: DateTime(2026, 4, 3),
          ),
        ],
        fechaReferencia: DateTime(2026, 4, 15),
      );

      expect(diag.filasParseadas.first.nombreEmpresa, 'Transportes Ñuble Ltda.');
      expect(diag.alertasReclamados.length, 1);
      expect(diag.alertasReclamados.first.tieneNcAnuladora, isTrue);
      expect(diag.alertasReclamados.first.ivaEnRiesgo, 0);
      expect(diag.tieneAlertasRojas, isFalse);
    });
  });

  group('BciPaymentNoticeAdapter & ConciliacionBancariaService', () {
    test('concilia nómina BCI de 4 líneas (3 exactas + 1 parcial compensada peso a peso con NC abierta -> saldo a favor \$0)', () {
      const avisoBci = '''
Estimado Cliente:
Informamos a usted que el cliente Ordenante: Logística Pacífico Sur SpA ha efectuado un pago a su favor.
Fecha de Pago: 20/04/2026
Monto Total Abonado: \$ 3.100.000

Folio\tBanco Destino\tNúmero de Documento\tForma de Pago\tMonto
000020260401\tBANCO ESTADO\t9001\tTransferencia Electrónica\t\$ 1.190.000
000020260402\tBANCO ESTADO\t9002\tTransferencia Electrónica\t\$ 952.000
000020260403\tBANCO ESTADO\t9003\tTransferencia Electrónica\t\$ 595.000
000020260404\tBANCO ESTADO\t9004\tTransferencia Electrónica\t\$ 363.000
''';

      const adapter = BciPaymentNoticeAdapter();
      expect(adapter.canParse(avisoBci), isTrue);

      final nomina = adapter.parse(avisoBci);
      expect(nomina.bankCode, 'BCI');
      expect(nomina.fechaPago, DateTime(2026, 4, 20));
      expect(nomina.montoTotalAbonado, 3100000);
      expect(nomina.clienteOrdenante, contains('Logística Pacífico Sur SpA'));
      expect(nomina.lineas.length, 4);

      // Estado previo en Cuenta Corriente:
      // - Factura #8990 ya PAGADA ($351.000) con Nota de Crédito #401 por $351.000 -> Crédito abierto a favor del mandante = $351.000
      // - Facturas pendientes: #9001 ($1.190.000), #9002 ($952.000), #9003 ($595.000), #9004 ($714.000)
      // - En nómina #9004 llega por $363.000 -> diferencia = $714.000 - $363.000 = $351.000 (calza peso a peso con NC #401)
      final movs = [
        buildFactura(
          id: 'fac_8990',
          folio: '8990',
          totalBruto: 351000,
          fecha: DateTime(2026, 3, 15),
          estado: EstadoDocumentoCuentaCorriente.pagada,
          montoAbonado: 351000,
        ),
        buildNc(
          id: 'nc_401',
          folioNc: '401',
          folioFacturaRef: '8990',
          totalBruto: 351000,
          fecha: DateTime(2026, 3, 25),
        ),
        buildFactura(id: 'fac_9001', folio: '9001', totalBruto: 1190000, fecha: DateTime(2026, 4, 2)),
        buildFactura(id: 'fac_9002', folio: '9002', totalBruto: 952000, fecha: DateTime(2026, 4, 3)),
        buildFactura(id: 'fac_9003', folio: '9003', totalBruto: 595000, fecha: DateTime(2026, 4, 4)),
        buildFactura(id: 'fac_9004', folio: '9004', totalBruto: 714000, fecha: DateTime(2026, 4, 5)),
      ];

      final resumenPrevio = CuentaCorrienteService.calcularResumenMandante(
        movs,
        clienteId: cliId,
        clienteNombre: cliNombre,
      );
      expect(resumenPrevio.saldoFavorMandante, 351000.0);

      final res = ConciliacionBancariaService.conciliarNomina(
        nomina: nomina,
        movimientosMandante: movs,
        idEmpresa: empId,
        clienteId: cliId,
        clienteNombre: cliNombre,
        creadoPor: adminUid,
      );

      expect(res.countPagosExactos, 3);
      expect(res.countCompensacionesNc, 1);
      expect(res.countEnDisputa, 0);
      expect(res.tieneDisputas, isFalse);

      final linea4 = res.resultados[3];
      expect(linea4.clasificacion, TipoResultadoConciliacionLinea.compensacionNcDetectada);
      expect(linea4.nuevoEstadoFactura, EstadoDocumentoCuentaCorriente.pagadaConCompensacionNc);
      expect(linea4.diferencia, 351000.0);
      expect(linea4.asientoCompensacionPropuesto, isNotNull);
      expect(linea4.asientoCompensacionPropuesto!.tipoMovimiento, TipoMovimientoCuentaCorriente.compensacionNc);
      expect(linea4.asientoCompensacionPropuesto!.folioReferencia, '401');

      // Saldo a favor del mandante extinguido a $0 tras aplicar la compensación
      expect(res.resumenProyectado.saldoFavorMandante, 0.0);
      expect(res.resumenProyectado.saldoPorCobrarBruto, 0.0);
    });

    test('clasifica diferencia sin NC como PAGO_PARCIAL_EN_DISPUTA y genera borrador de reclamo con totales exactos', () {
      const avisoDisputa = '''
Aviso de Pago Banco BCI
Fecha de Pago: 22/04/2026
Cliente: Logística Pacífico Sur SpA
Monto Total: \$ 1.500.000

000020260410;BANCO CHILE;9101;Transferencia Electrónica;1.000.000
000020260411;BANCO CHILE;9102;Transferencia Electrónica;500.000
000020260412;BANCO CHILE;9999;Transferencia Electrónica;250.000
''';

      const adapter = BciPaymentNoticeAdapter();
      final nomina = adapter.parse(avisoDisputa);
      expect(nomina.lineas.length, 3);

      // Sin NC abierta:
      // - #9101 facturada por $1.190.000, pagada $1.000.000 -> diferencia $190.000
      // - #9102 facturada por $714.000, pagada $500.000 -> diferencia $214.000
      // - #9999 no existe en Cuenta Corriente -> FOLIO_NO_ENCONTRADO (sin abortar el lote)
      final movs = [
        buildFactura(id: 'fac_9101', folio: '9101', totalBruto: 1190000, fecha: DateTime(2026, 4, 8)),
        buildFactura(id: 'fac_9102', folio: '9102', totalBruto: 714000, fecha: DateTime(2026, 4, 9)),
      ];

      final res = ConciliacionBancariaService.conciliarNomina(
        nomina: nomina,
        movimientosMandante: movs,
        idEmpresa: empId,
        clienteId: cliId,
        clienteNombre: cliNombre,
        creadoPor: adminUid,
      );

      expect(res.countEnDisputa, 2);
      expect(res.countNoEncontrados, 1);
      expect(res.tieneDisputas, isTrue);

      final borrador = ConciliacionBancariaService.generarBorradorReclamo(
        clienteNombre: cliNombre,
        fechaNomina: nomina.fechaPago,
        lineasEnDisputa: res.lineasEnDisputa,
        bancoNombre: nomina.bankName,
      );

      expect(borrador.cantidadFacturasEnDisputa, 2);
      expect(borrador.totalFacturado, 1190000 + 714000); // 1.904.000
      expect(borrador.totalAbonado, 1000000 + 500000); // 1.500.000
      expect(borrador.saldoPendienteTotal, 190000 + 214000); // 404.000
      expect(borrador.asunto, contains('22/04/2026'));
      expect(borrador.asunto, contains('#9101'));
      expect(borrador.asunto, contains('#9102'));
      expect(borrador.cuerpo, contains('Folio DTE | Facturado | Pagado | Diferencia'));
      expect(borrador.cuerpo, contains('\$1.904.000'));
      expect(borrador.cuerpo, contains('\$1.500.000'));
      expect(borrador.cuerpo, contains('\$404.000'));
    });
  });
}

