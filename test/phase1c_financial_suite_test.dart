import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bitacora/features/admin/data/repositories/cuenta_corriente_repository.dart';
import 'package:bitacora/features/admin/domain/models/cuenta_corriente_model.dart';
import 'package:bitacora/features/admin/domain/services/bank_payroll_parser.dart';
import 'package:bitacora/features/admin/domain/services/cuenta_corriente_service.dart';
import 'package:bitacora/features/admin/domain/services/reliquidacion_viajes_service.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/viatico_model.dart';

void main() {
  const empId = 'emp_anon_1c';
  const cliId = 'cli_norte_spa';
  const cliNombre = 'Naviera Austral Anon SpA';
  const adminUid = 'admin_uid_1c';

  MovimientoCuentaCorriente mkMov({
    required String id,
    required String tipo,
    required String folio,
    String? folioRef,
    required double totalBruto,
    required DateTime fecha,
    DateTime? fechaVenc,
    String estado = EstadoDocumentoCuentaCorriente.pendiente,
    double montoAbonado = 0.0,
    String? motivo,
  }) {
    final d = CuentaCorrienteService.calcularDesdeBruto(totalBruto);
    return MovimientoCuentaCorriente(
      id: id,
      idEmpresa: empId,
      clienteId: cliId,
      clienteNombre: cliNombre,
      tipoMovimiento: tipo,
      folioDte: folio,
      folioReferencia: folioRef,
      montoNeto: d.neto,
      montoIva: d.iva,
      montoTotal: d.total,
      montoAbonado: montoAbonado,
      fechaDocumento: fecha,
      fechaVencimiento: fechaVenc,
      periodoContable: CuentaCorrienteService.formatPeriodo(fecha),
      estadoDocumento: estado,
      motivo: motivo,
      creadoPor: adminUid,
      creadoAt: fecha,
    );
  }

  TripModel mkTrip({
    required String id,
    required String vehicleId,
    required String mandante,
    required double valueNeto,
    required DateTime startDate,
    String idChofer = 'drv_01',
    double? comision,
    String status = 'Finalizado',
  }) {
    return TripModel(
      id: id,
      idEmpresa: empId,
      idChofer: idChofer,
      idJornada: 'jor_01',
      origin: 'Puerto Sur',
      destination: 'Planta Centro',
      status: status,
      startDate: startDate,
      cargoType: 'completo',
      containerNumber: 'MSCU1234567',
      client: mandante,
      mandante: mandante,
      value: valueNeto,
      billingType: 'OS',
      vehicleId: vehicleId,
      comments: '',
      comisionMontoCalculado: comision,
    );
  }

  group('Fase 1C-1 — Conciliación cross-mes (NC 2026-11 compensando nómina 2026-12) y WriteBatch', () {
    test('fetchContextoCreditosNcCrossMes + aplicarConciliacionNomina compensan NC de noviembre en filtro diciembre', () async {
      final db = FakeFirebaseFirestore();
      final repo = CuentaCorrienteRepository(db: db);

      // Noviembre 2026: Factura #7001 pagada + NC #310 por $238.000 (saldo a favor del mandante)
      await repo.registrarMovimiento(
        mkMov(
          id: 'fac_7001',
          tipo: TipoMovimientoCuentaCorriente.facturaEmitida,
          folio: '7001',
          totalBruto: 238000,
          fecha: DateTime(2026, 11, 5),
          estado: EstadoDocumentoCuentaCorriente.pagada,
          montoAbonado: 238000,
        ),
      );
      await repo.registrarMovimiento(
        mkMov(
          id: 'nc_310',
          tipo: TipoMovimientoCuentaCorriente.notaCredito,
          folio: '310',
          folioRef: '7001',
          totalBruto: 238000,
          fecha: DateTime(2026, 11, 18),
        ),
      );

      // Diciembre 2026: Factura #7050 pendiente por $1.190.000
      await repo.registrarMovimiento(
        mkMov(
          id: 'fac_7050',
          tipo: TipoMovimientoCuentaCorriente.facturaEmitida,
          folio: '7050',
          totalBruto: 1190000,
          fecha: DateTime(2026, 12, 3),
        ),
      );

      // Vista filtrada estrictamente en 2026-12 + fetch complementario cross-mes de NC abiertas
      final movsDic = await repo.fetchMovimientosMandante(
        idEmpresa: empId,
        clienteId: cliId,
        periodoContable: '2026-12',
      );
      expect(movsDic.length, 1);
      expect(movsDic.first.folioDte, '7050');

      final crossNc = await repo.fetchContextoCreditosNcCrossMes(
        idEmpresa: empId,
        clienteId: cliId,
      );
      final contexto = CuentaCorrienteService.fusionarMovimientosSinDuplicados(
        movsDic,
        crossNc,
      );

      // Nómina BCI de diciembre paga $952.000 por #7050 (diferencia exacta = $238.000 = NC #310 de nov)
      const aviso = '''
Fecha de Pago: 15/12/2026
000020261215\tBANCO ESTADO\t7050\tTransferencia\t\$ 952.000
''';
      final nomina = const BciPaymentNoticeAdapter().parse(aviso);
      final conciliacion = ConciliacionBancariaService.conciliarNomina(
        nomina: nomina,
        movimientosMandante: contexto,
        idEmpresa: empId,
        clienteId: cliId,
        clienteNombre: cliNombre,
        creadoPor: adminUid,
      );

      expect(conciliacion.countCompensacionesNc, 1);
      expect(conciliacion.resumenProyectado.saldoFavorMandante, 0.0);

      // Persistencia atómica vía WriteBatch
      final aplicadas = await repo.aplicarConciliacionNomina(
        conciliacion: conciliacion,
        idEmpresa: empId,
        updatedBy: adminUid,
      );
      expect(aplicadas, 1);

      final fac7050Snap = await db.collection('movimientos_cuenta_corriente').doc('fac_7050').get();
      expect(fac7050Snap.data()?['estadoDocumento'], EstadoDocumentoCuentaCorriente.pagadaConCompensacionNc);
      expect(fac7050Snap.data()?['compensadoConFolio'], '310');
    });
  });

  group('Fase 1C-2 — Re-liquidación de Viajes (historialLiquidaciones[])', () {
    test('asocia ACTIVA, bloquea doble facturación, reversa REVERSADA_NC, calcula saldo por refacturar y re-asocia', () {
      final viajeBase = mkTrip(
        id: 'trip_rel_01',
        vehicleId: 'ABCD12',
        mandante: cliNombre,
        valueNeto: 450000,
        startDate: DateTime(2026, 12, 2),
      );

      // 1) Asociar primera liquidación ACTIVA
      final facturado = ReliquidacionViajesService.asociarLiquidacionActiva(
        trip: viajeBase,
        liquidacionId: 'LIQ-2026-01',
        folioDte: '8100',
        fecha: DateTime(2026, 12, 5),
      );
      expect(facturado.status, 'Facturada');
      expect(facturado.liquidacionId, 'LIQ-2026-01');
      expect(facturado.toMap().length, lessThanOrEqualTo(85));

      // 2) Bloqueo de doble facturación
      expect(
        () => ReliquidacionViajesService.asociarLiquidacionActiva(
          trip: facturado,
          liquidacionId: 'LIQ-2026-02',
          folioDte: '8101',
        ),
        throwsA(isA<DobleFacturacionException>()),
      );

      // 3) Reversa por NC -> libera viaje sin borrar historial
      final reversado = ReliquidacionViajesService.reversarPorNotaCredito(
        trip: facturado,
        folioNc: '410',
        motivo: 'Corrección tarifa',
        fecha: DateTime(2026, 12, 8),
      );
      expect(reversado.status, 'Finalizado');
      expect(reversado.liquidacionId, isNull);
      expect(ReliquidacionViajesService.tieneLiquidacionActiva(reversado), isFalse);

      // 4) Saldo pendiente por refacturar tras reversa
      final saldoPendiente = ReliquidacionViajesService.calcularSaldoPorRefacturar([reversado]);
      expect(saldoPendiente.cantidadViajesPorRefacturar, 1);
      expect(saldoPendiente.montoNetoPorRefacturar, 450000.0);

      // 5) Re-asignación a nueva liquidación ACTIVA conservando historial completo
      final reliquidado = ReliquidacionViajesService.asociarLiquidacionActiva(
        trip: reversado,
        liquidacionId: 'LIQ-2026-03',
        folioDte: '8150',
        fecha: DateTime(2026, 12, 10),
      );
      final historial = ReliquidacionViajesService.leerHistorial(reliquidado);
      expect(historial.length, 2);
      expect(historial[0].estado, EstadoHistorialLiquidacion.reversadaNc);
      expect(historial[1].estado, EstadoHistorialLiquidacion.activa);
      expect(historial[1].folioDte, '8150');

      final saldoPost = ReliquidacionViajesService.calcularSaldoPorRefacturar([reliquidado]);
      expect(saldoPost.cantidadViajesPorRefacturar, 0);
      expect(saldoPost.montoNetoPorRefacturar, 0.0);
    });
  });

  group('Fase 1C-3 — Aging (4 buckets) y separación de Factoring', () {
    test('clasifica exactamente los 4 buckets y excluye CEDIDA_FACTORING de morosidad', () {
      final refDate = DateTime(2026, 12, 20);
      final movs = [
        // Por vencer (vence 25/12)
        mkMov(
          id: 'f1',
          tipo: TipoMovimientoCuentaCorriente.facturaEmitida,
          folio: '101',
          totalBruto: 100000,
          fecha: DateTime(2026, 11, 25),
          fechaVenc: DateTime(2026, 12, 25),
        ),
        // Vencida 1–15d (vence 10/12 -> 10 días)
        mkMov(
          id: 'f2',
          tipo: TipoMovimientoCuentaCorriente.facturaEmitida,
          folio: '102',
          totalBruto: 200000,
          fecha: DateTime(2026, 11, 10),
          fechaVenc: DateTime(2026, 12, 10),
        ),
        // Vencida 16–30d (vence 28/11 -> 22 días)
        mkMov(
          id: 'f3',
          tipo: TipoMovimientoCuentaCorriente.facturaEmitida,
          folio: '103',
          totalBruto: 300000,
          fecha: DateTime(2026, 10, 29),
          fechaVenc: DateTime(2026, 11, 28),
        ),
        // Vencida +30d (vence 05/11 -> 45 días)
        mkMov(
          id: 'f4',
          tipo: TipoMovimientoCuentaCorriente.facturaEmitida,
          folio: '104',
          totalBruto: 400000,
          fecha: DateTime(2026, 10, 6),
          fechaVenc: DateTime(2026, 11, 5),
        ),
        // Cedida a Factoring (vencida hace 60d -> NO debe contaminar morosidad)
        mkMov(
          id: 'f5',
          tipo: TipoMovimientoCuentaCorriente.facturaEmitida,
          folio: '105',
          totalBruto: 500000,
          fecha: DateTime(2026, 9, 21),
          fechaVenc: DateTime(2026, 10, 21),
          estado: EstadoDocumentoCuentaCorriente.cedidaFactoring,
        ),
      ];

      final aging = CuentaCorrienteService.calcularAgingYFactoring(
        movimientos: movs,
        fechaReferencia: refDate,
      );

      expect(aging.porVencerMonto, 100000.0);
      expect(aging.porVencerCount, 1);
      expect(aging.vencida1a15Monto, 200000.0);
      expect(aging.vencida1a15Count, 1);
      expect(aging.vencida16a30Monto, 300000.0);
      expect(aging.vencida16a30Count, 1);
      expect(aging.vencidaMas30Monto, 400000.0);
      expect(aging.vencidaMas30Count, 1);
      expect(aging.totalCarteraVencidaMonto, 900000.0);
      expect(aging.totalCedidoFactoringMonto, 500000.0);
      expect(aging.totalCedidoFactoringCount, 1);
    });
  });

  group('Fase 1C-4 — Rentabilidad Real por Patente y por Cliente', () {
    test('descuenta NC y descuentos comerciales sobre ingresos netos y cruza costos directos', () {
      // Facturado neto: $1.000.000; NC neto: $100.000; Descuento comercial neto: $100.000
      // => Ingresos netos reales cliente = $800.000 (factor neto = 0.80)
      final movs = [
        MovimientoCuentaCorriente(
          id: 'm1',
          idEmpresa: empId,
          clienteId: cliId,
          clienteNombre: cliNombre,
          tipoMovimiento: TipoMovimientoCuentaCorriente.facturaEmitida,
          folioDte: '501',
          montoNeto: 1000000,
          montoIva: 190000,
          montoTotal: 1190000,
          fechaDocumento: DateTime(2026, 12, 5),
          periodoContable: '2026-12',
          creadoPor: adminUid,
          creadoAt: DateTime(2026, 12, 5),
        ),
        MovimientoCuentaCorriente(
          id: 'm2',
          idEmpresa: empId,
          clienteId: cliId,
          clienteNombre: cliNombre,
          tipoMovimiento: TipoMovimientoCuentaCorriente.notaCredito,
          folioDte: '502',
          folioReferencia: '501',
          montoNeto: 100000,
          montoIva: 19000,
          montoTotal: 119000,
          fechaDocumento: DateTime(2026, 12, 6),
          periodoContable: '2026-12',
          creadoPor: adminUid,
          creadoAt: DateTime(2026, 12, 6),
        ),
        MovimientoCuentaCorriente(
          id: 'm3',
          idEmpresa: empId,
          clienteId: cliId,
          clienteNombre: cliNombre,
          tipoMovimiento: TipoMovimientoCuentaCorriente.descuentoComercial,
          folioDte: '503',
          montoNeto: 100000,
          montoIva: 19000,
          montoTotal: 119000,
          motivo: 'Multa atraso',
          fechaDocumento: DateTime(2026, 12, 7),
          periodoContable: '2026-12',
          creadoPor: adminUid,
          creadoAt: DateTime(2026, 12, 7),
        ),
      ];

      final trip = mkTrip(
        id: 't1',
        vehicleId: 'XYZW99',
        mandante: cliNombre,
        valueNeto: 1000000,
        startDate: DateTime(2026, 12, 5),
        comision: 80000,
      );

      final gastos = [
        ExpenseModel(
          id: 'g1',
          idEmpresa: empId,
          idChofer: 'drv_01',
          idJornada: 'jor_01',
          tripId: 't1',
          amount: 200000,
          type: 'Combustible',
          date: DateTime(2026, 12, 5),
          description: 'Carga diésel',
          status: 'Rendido',
          vehicleId: 'XYZW99',
        ),
        ExpenseModel(
          id: 'g2',
          idEmpresa: empId,
          idChofer: 'drv_01',
          idJornada: 'jor_01',
          tripId: 't1',
          amount: 50000,
          type: 'Peaje',
          date: DateTime(2026, 12, 5),
          description: 'TAG',
          status: 'Rendido',
          vehicleId: 'XYZW99',
        ),
        ExpenseModel(
          id: 'g3',
          idEmpresa: empId,
          idChofer: 'drv_01',
          idJornada: 'jor_01',
          tripId: 't1',
          amount: 40000,
          type: 'Mantenimiento',
          date: DateTime(2026, 12, 6),
          description: 'Vulcanización',
          status: 'Rendido',
          vehicleId: 'XYZW99',
        ),
      ];

      final viaticos = [
        ViaticoModel(
          id: 'v1',
          idChofer: 'drv_01',
          idEmpresa: empId,
          fechaInicio: DateTime(2026, 12, 5),
          fechaFin: DateTime(2026, 12, 5),
          estado: 'pagado',
          creadoEn: DateTime(2026, 12, 6),
          montoTotal: 30000,
          tripIds: const ['t1'],
        ),
      ];

      final rent = CuentaCorrienteService.calcularRentabilidadReal(
        movimientos: movs,
        viajes: [trip],
        gastos: gastos,
        viaticos: viaticos,
      );

      // Costos directos totales: 200k + 50k + 40k + 80k + 30k = 400k
      // Ingresos netos reales: 800k -> Margen = 400k (50.0%)
      expect(rent.porPatente.length, 1);
      expect(rent.porPatente.first.clave, 'XYZW99');
      expect(rent.porPatente.first.ingresosNetos, 800000.0);
      expect(rent.porPatente.first.costosDirectosTotales, 400000.0);
      expect(rent.porPatente.first.margenNeto, 400000.0);
      expect(rent.porPatente.first.margenPct, closeTo(50.0, 0.01));

      expect(rent.porCliente.length, 1);
      expect(rent.porCliente.first.ingresosNetos, 800000.0);
      expect(rent.porCliente.first.margenNeto, 400000.0);
    });
  });

  group('Fase 1C-5 — Paquete Mensual para Contador (CSV UTF-8 BOM)', () {
    test('genera CSV con BOM UTF-8, delimitador ;, resumen ejecutivo y totales exactos', () {
      final movs = [
        MovimientoCuentaCorriente(
          id: 'c1',
          idEmpresa: empId,
          clienteId: cliId,
          clienteNombre: cliNombre,
          tipoMovimiento: TipoMovimientoCuentaCorriente.facturaEmitida,
          folioDte: '9501',
          montoNeto: 1000000,
          montoIva: 190000,
          montoTotal: 1190000,
          fechaDocumento: DateTime(2026, 12, 4),
          periodoContable: '2026-12',
          creadoPor: adminUid,
          creadoAt: DateTime(2026, 12, 4),
        ),
        MovimientoCuentaCorriente(
          id: 'c2',
          idEmpresa: empId,
          clienteId: cliId,
          clienteNombre: cliNombre,
          tipoMovimiento: TipoMovimientoCuentaCorriente.abonoBancario,
          folioDte: '9501',
          numeroOperacion: '000011223344',
          montoNeto: 1000000,
          montoIva: 190000,
          montoTotal: 1190000,
          montoAbonado: 1190000,
          fechaDocumento: DateTime(2026, 12, 15),
          periodoContable: '2026-12',
          estadoDocumento: EstadoDocumentoCuentaCorriente.pagada,
          creadoPor: adminUid,
          creadoAt: DateTime(2026, 12, 15),
        ),
      ];

      final csv = CuentaCorrienteService.generarCsvPaqueteContador(
        periodo: '2026-12',
        clienteNombre: cliNombre,
        movimientos: movs,
        estadoCerrado: true,
      );

      expect(csv.startsWith('\uFEFF'), isTrue);
      expect(csv, contains('Periodo;2026-12'));
      expect(csv, contains('Estado Periodo;PERIODO_CERRADO'));
      expect(csv, contains('Ventas Netas;1000000'));
      expect(csv, contains('IVA Debito (19%);190000'));
      expect(csv, contains('Abonos Bancarios;1190000'));
      expect(
        csv,
        contains(
          'Fecha;Periodo;Tipo Movimiento;Folio DTE;Folio Ref.;Ref. LIQ/OT;N Operacion;Monto Neto;IVA 19%;Total Bruto;Monto Abonado;Estado;Motivo',
        ),
      );
      expect(csv, contains('04/12/2026;2026-12;FACTURA_EMITIDA;9501'));
    });
  });
}

