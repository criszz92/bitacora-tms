import 'dart:convert';
import 'dart:io';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:bitacora/core/models/payment_record.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/data/repositories/cuenta_por_pagar_repository.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/models/cuenta_corriente_model.dart';
import 'package:bitacora/features/admin/domain/models/cuenta_por_pagar_model.dart';
import 'package:bitacora/features/admin/domain/services/flujo_caja_real_service.dart';
import 'package:bitacora/features/admin/domain/services/payment_duplicate_checker.dart';
import 'package:bitacora/features/admin/domain/services/sii_rcv_compras_parser.dart';
import 'package:bitacora/features/admin/domain/services/viatico_automation_service.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/admin/presentation/widgets/cxp_flujo_caja_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/viaticos_admin_view.dart';
import 'package:bitacora/features/auth/domain/models/company_model.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/viatico_model.dart';

void main() {
  setUpAll(() async {
    await initializeDateFormatting('es_CL', null);
  });

  group('Bloque 2C — Parser API-First RCV_COMPRAS y Deduplicación por Tenant', () {
    const sampleRcvCsv = '\uFEFF'
        'Nro;Tipo Doc;Tipo Compra;RUT Proveedor;Razon Social;Folio;Fecha Docto;Fecha Recepcion;Fecha Acuse;Monto Exento;Monto Neto;Monto IVA Recuperable;Monto Iva No Recuperable;Codigo IVA No Rec.;Monto Total\n'
        '1;33;Del Giro;99.520.000-7;COPEC S.A.;001234;05/12/2026;05/12/2026;;0;100000;19000;0;;119000\n'
        '2;33;Del Giro;76.555.444-k;NEUMATICOS DEL SUR SPA;5501;10/12/2026;10/12/2026;;0;200000;38000;0;;238000\n'
        '3;61;Del Giro;76.555.444-K;NEUMATICOS DEL SUR SPA;99;12/12/2026;12/12/2026;;0;50000;9500;0;;59500\n'
        '4;33;Del Giro;99.520.000-7;COPEC S.A.;1234;05/12/2026;05/12/2026;;0;100000;19000;0;;119000\n'
        '5;34;Del Giro;77.111.222-3;LEASING TANNER S.A.;8800;15/12/2026;15/12/2026;;350000;0;0;0;;350000\n';

    test('Parsea RCV_COMPRAS SII (FAC 33, EXE 34, NC 61), auto-clasifica categorías y deduplica por (tipoDte, rut, folio) aislado por tenant', () {
      final existingSameTenant = CuentaPorPagarModel(
        id: 'cxp_emp_a_33_76555444K_5501',
        idEmpresa: 'emp_a',
        tipoDte: 33,
        rutEmisor: '76.555.444-K',
        razonSocialEmisor: 'NEUMATICOS DEL SUR SPA',
        folio: '5501',
        fechaDocumento: DateTime(2026, 12, 10),
        periodoContable: '2026-12',
        montoNeto: 200000,
        montoIvaRecuperable: 38000,
        montoTotal: 238000,
        creadoPor: 'adm_a',
        creadoAt: DateTime(2026, 12, 10),
      );

      // Mismo folio/RUT pero de OTRA empresa -> NO debe marcarse como duplicado en emp_a
      final existingOtherTenant = CuentaPorPagarModel(
        id: 'cxp_emp_b_33_995200007_1234',
        idEmpresa: 'emp_b',
        tipoDte: 33,
        rutEmisor: '99.520.000-7',
        razonSocialEmisor: 'COPEC S.A.',
        folio: '1234',
        fechaDocumento: DateTime(2026, 12, 5),
        periodoContable: '2026-12',
        montoNeto: 100000,
        montoIvaRecuperable: 19000,
        montoTotal: 119000,
        creadoPor: 'adm_b',
        creadoAt: DateTime(2026, 12, 5),
      );

      final diag = SiiRcvComprasParser.diagnosticarCsv(
        rawCsv: sampleRcvCsv,
        idEmpresa: 'emp_a',
        existentes: [existingSameTenant, existingOtherTenant],
      );

      expect(diag.filasParseadas.length, 5);
      // 5501 ya existe en emp_a (duplicado en libro), 1234 repetido en fila 4 (duplicado en archivo)
      expect(diag.duplicadosEnLibro.length, 1);
      expect(diag.duplicadosEnArchivo.length, 1);
      expect(diag.listosParaImportar.length, 3);
      expect(diag.countNotasCredito, 1);

      // Categorías auto-inferidas
      expect(diag.listosParaImportar[0].categoriaSugerida, CategoriaCompraCxp.combustible);
      expect(diag.listosParaImportar[1].categoriaSugerida, CategoriaCompraCxp.neumaticos);
      expect(diag.listosParaImportar[2].categoriaSugerida, CategoriaCompraCxp.leasingCuotas);

      // Totales con signo (NC 61 resta Neto, IVA Crédito y Total)
      // Neto: +100.000 (COPEC) - 50.000 (NC) + 0 (Leasing exento) = 50.000
      expect(diag.totalNetoListos, 50000);
      // IVA Crédito: +19.000 - 9.500 = 9.500
      expect(diag.totalIvaCreditoListos, 9500);
      // Total Bruto: +119.000 - 59.500 + 350.000 = 409.500
      expect(diag.totalBrutoListos, 409500);
    });

    test('Tolera codificación Latin-1 (ISO-8859-1) y separador coma', () {
      const csvLatin =
          'Tipo Doc,RUT Proveedor,Razón Social,Folio,Fecha Docto,Monto Neto,Monto IVA Recuperable,Monto Total\n'
          '33,76.888.999-0,Taller Camión Peña,700,18-12-2026,50000,9500,59500\n';
      final bytes = latin1.encode(csvLatin);
      final decoded = SiiRcvComprasParser.decodeBytes(bytes);
      final parsed = SiiRcvComprasParser.parseCsv(decoded);
      expect(parsed.rows.length, 1);
      expect(parsed.rows.first.razonSocial, 'Taller Camión Peña');
      expect(parsed.rows.first.categoriaSugerida, CategoriaCompraCxp.tallerMantenimiento);
      expect(parsed.rows.first.montoIvaRecuperable, 9500);
    });
  });

  group('Bloque 2C — Flujo de Caja Real (CxC vs. CxP), IVA Neto Estimado y Anti-Duplicados', () {
    test('Calcula exactamente Flujo de Caja Real, Liquidez Semanal, IVA Neto Estimado y aísla por idEmpresa', () {
      final movsCxc = [
        // Factura emitida y pagada (emp_a)
        MovimientoCuentaCorriente(
          id: 'm1',
          idEmpresa: 'emp_a',
          clienteId: 'cli_1',
          clienteNombre: 'Mandante 1',
          tipoMovimiento: TipoMovimientoCuentaCorriente.facturaEmitida,
          folioDte: '101',
          montoNeto: 1000000,
          montoIva: 190000,
          montoTotal: 1190000,
          montoAbonado: 1190000,
          fechaDocumento: DateTime(2026, 12, 5),
          periodoContable: '2026-12',
          estadoDocumento: EstadoDocumentoCuentaCorriente.pagada,
          creadoPor: 'adm_a',
          creadoAt: DateTime(2026, 12, 5),
        ),
        // Factura emitida pendiente (emp_a)
        MovimientoCuentaCorriente(
          id: 'm2',
          idEmpresa: 'emp_a',
          clienteId: 'cli_1',
          clienteNombre: 'Mandante 1',
          tipoMovimiento: TipoMovimientoCuentaCorriente.facturaEmitida,
          folioDte: '102',
          montoNeto: 500000,
          montoIva: 95000,
          montoTotal: 595000,
          fechaDocumento: DateTime(2026, 12, 18),
          fechaVencimiento: DateTime(2026, 12, 24),
          periodoContable: '2026-12',
          estadoDocumento: EstadoDocumentoCuentaCorriente.pendiente,
          creadoPor: 'adm_a',
          creadoAt: DateTime(2026, 12, 18),
        ),
        // Nota de Crédito emitida (resta IVA Débito)
        MovimientoCuentaCorriente(
          id: 'm3',
          idEmpresa: 'emp_a',
          clienteId: 'cli_1',
          clienteNombre: 'Mandante 1',
          tipoMovimiento: TipoMovimientoCuentaCorriente.notaCredito,
          folioDte: '10',
          montoNeto: 100000,
          montoIva: 19000,
          montoTotal: 119000,
          fechaDocumento: DateTime(2026, 12, 12),
          periodoContable: '2026-12',
          estadoDocumento: EstadoDocumentoCuentaCorriente.pagada,
          creadoPor: 'adm_a',
          creadoAt: DateTime(2026, 12, 12),
        ),
        // Ruido de otro tenant (emp_b) -> DEBE ser ignorado
        MovimientoCuentaCorriente(
          id: 'm_b',
          idEmpresa: 'emp_b',
          clienteId: 'cli_b',
          clienteNombre: 'Otro',
          tipoMovimiento: TipoMovimientoCuentaCorriente.facturaEmitida,
          folioDte: '999',
          montoNeto: 9000000,
          montoIva: 1710000,
          montoTotal: 10710000,
          fechaDocumento: DateTime(2026, 12, 5),
          periodoContable: '2026-12',
          estadoDocumento: EstadoDocumentoCuentaCorriente.pagada,
          creadoPor: 'adm_b',
          creadoAt: DateTime(2026, 12, 5),
        ),
      ];

      final cxps = [
        // CxP Combustible pagada
        CuentaPorPagarModel(
          id: 'c1',
          idEmpresa: 'emp_a',
          tipoDte: 33,
          rutEmisor: '99520000-7',
          razonSocialEmisor: 'COPEC',
          folio: '100',
          fechaDocumento: DateTime(2026, 12, 6),
          periodoContable: '2026-12',
          categoria: CategoriaCompraCxp.combustible,
          montoNeto: 400000,
          montoIvaRecuperable: 76000,
          montoTotal: 476000,
          estado: EstadoCuentaPorPagar.pagado,
          creadoPor: 'adm_a',
          creadoAt: DateTime(2026, 12, 6),
          payment: PaymentRecord(
            estadoPago: PaymentRecord.estadoPagado,
            fechaPago: DateTime(2026, 12, 7),
            metodoPago: PaymentRecord.metodoTransferencia,
            bancoOrigen: 'BCI',
            numeroOperacion: 'OP-5555',
          ),
        ),
        // CxP Taller pendiente
        CuentaPorPagarModel(
          id: 'c2',
          idEmpresa: 'emp_a',
          tipoDte: 33,
          rutEmisor: '76111222-3',
          razonSocialEmisor: 'Taller Sur',
          folio: '200',
          fechaDocumento: DateTime(2026, 12, 15),
          fechaVencimiento: DateTime(2026, 12, 22),
          periodoContable: '2026-12',
          categoria: CategoriaCompraCxp.tallerMantenimiento,
          montoNeto: 200000,
          montoIvaRecuperable: 38000,
          montoTotal: 238000,
          estado: EstadoCuentaPorPagar.pendiente,
          creadoPor: 'adm_a',
          creadoAt: DateTime(2026, 12, 15),
        ),
        // NC 61 proveedor -> resta CxP e IVA Crédito
        CuentaPorPagarModel(
          id: 'c3',
          idEmpresa: 'emp_a',
          tipoDte: 61,
          rutEmisor: '76111222-3',
          razonSocialEmisor: 'Taller Sur',
          folio: '12',
          fechaDocumento: DateTime(2026, 12, 16),
          periodoContable: '2026-12',
          montoNeto: 50000,
          montoIvaRecuperable: 9500,
          montoTotal: 59500,
          estado: EstadoCuentaPorPagar.pendiente,
          creadoPor: 'adm_a',
          creadoAt: DateTime(2026, 12, 16),
        ),
      ];

      final viaticos = [
        ViaticoModel(
          id: 'v1',
          idChofer: 'drv_1',
          idEmpresa: 'emp_a',
          fechaInicio: DateTime(2026, 12, 1),
          fechaFin: DateTime(2026, 12, 10),
          estado: 'pagado',
          creadoEn: DateTime(2026, 12, 11),
          montoTotal: 60000,
          fechaPago: DateTime(2026, 12, 12),
        ),
        ViaticoModel(
          id: 'v2',
          idChofer: 'drv_1',
          idEmpresa: 'emp_a',
          fechaInicio: DateTime(2026, 12, 11),
          fechaFin: DateTime(2026, 12, 20),
          estado: 'pendiente',
          creadoEn: DateTime(2026, 12, 21),
          montoTotal: 40000,
        ),
      ];

      final gastos = [
        // Remuneración pagada (Sueldo)
        ExpenseModel(
          id: 'g_rem',
          idEmpresa: 'emp_a',
          idChofer: 'drv_1',
          idJornada: '',
          amount: 300000,
          type: 'Sueldo',
          date: DateTime(2026, 12, 28),
          description: 'Remuneración 2026-12',
          status: 'Pagado',
          isExento: true,
          tipoDocumento: ExpenseModel.docSinDoc,
        ),
        // Factura afecta en gastos (NO debe duplicar contra RCV_COMPRAS)
        ExpenseModel(
          id: 'g_fac',
          idEmpresa: 'emp_a',
          idChofer: 'drv_1',
          idJornada: 'j1',
          amount: 476000,
          type: 'Combustible',
          date: DateTime(2026, 12, 6),
          description: 'Diesel',
          status: 'Pagado',
          isExento: false,
          tipoDocumento: ExpenseModel.docFacturaAfecta,
        ),
      ];

      final snap = FlujoCajaRealService.compute(
        idEmpresa: 'emp_a',
        periodMonth: DateTime(2026, 12, 1),
        movimientosCxc: movsCxc,
        cuentasPorPagar: cxps,
        viaticos: viaticos,
        gastos: gastos,
        remanenteIvaMesAnterior: 20000,
      );

      // CxC: cobrado 1.190.000, por cobrar 595.000
      expect(snap.cxcCobradoReal, 1190000);
      expect(snap.cxcPorCobrar, 595000);

      // Egresos pagados: CxP 476.000 + Viático 60.000 + Remuneración 300.000 = 836.000
      expect(snap.cxpProveedoresPagado, 476000);
      expect(snap.viaticosPagados, 60000);
      expect(snap.remuneracionesPagadas, 300000);
      expect(snap.totalEgresosPagados, 836000);

      // Por pagar: CxP (238.000 - 59.500 = 178.500) + Viático 40.000 = 218.500
      expect(snap.cxpProveedoresPorPagar, 178500);
      expect(snap.viaticosPorPagar, 40000);
      expect(snap.totalObligacionesPorPagar, 218500);

      // Flujo de Caja Real Neto = 1.190.000 - 836.000 = 354.000
      expect(snap.flujoCajaRealNeto, 354000);

      // IVA Débito: 190.000 + 95.000 - 19.000 = 266.000
      // IVA Crédito: 76.000 + 38.000 - 9.500 = 104.500
      // Remanente anterior: 20.000 -> IVA a pagar = 266.000 - 104.500 - 20.000 = 141.500
      expect(snap.ivaDebitoEstimado, 266000);
      expect(snap.ivaCreditoEstimado, 104500);
      expect(snap.ivaNetoAPagarEstimado, 141500);
      expect(snap.remanenteProyectadoSiguienteMes, 0);
      expect(snap.semanas.length, 5); // Diciembre tiene 31 días -> 5 semanas

      // Anti-duplicados transversal detecta OP-5555 de CxP en el mismo tenant y lo ignora en emp_b
      final dupSame = PaymentDuplicateChecker.findDuplicates(
        idEmpresa: 'emp_a',
        bancoOrigen: 'Banco BCI',
        numeroOperacion: 'OP-5555',
        cuentasPorPagar: cxps,
      );
      expect(dupSame.length, 1);
      expect(dupSame.first.module, 'Cuenta por Pagar');

      final dupCross = PaymentDuplicateChecker.findDuplicates(
        idEmpresa: 'emp_b',
        bancoOrigen: 'Banco BCI',
        numeroOperacion: 'OP-5555',
        cuentasPorPagar: cxps,
      );
      expect(dupCross, isEmpty);
    });
  });

  group('Bloque 2C — CuentaPorPagarRepository (FakeFirebaseFirestore)', () {
    late FakeFirebaseFirestore fakeDb;
    late CuentaPorPagarRepository repo;

    setUp(() {
      fakeDb = FakeFirebaseFirestore();
      repo = CuentaPorPagarRepository(db: fakeDb);
    });

    test('importarLoteRcvCompras, marcarCuentaPorPagarPagada (EFECTIVO VE-AAAA-NNNN) y anularCuentaPorPagar con auditoría', () async {
      final item1 = CuentaPorPagarModel(
        id: CuentaPorPagarModel.buildDeterministicDocId(
          idEmpresa: 'emp_2c',
          tipoDte: 33,
          rutEmisor: '99.520.000-7',
          folio: '1001',
        ),
        idEmpresa: 'emp_2c',
        tipoDte: 33,
        rutEmisor: '99520000-7',
        razonSocialEmisor: 'COPEC S.A.',
        folio: '1001',
        fechaDocumento: DateTime(2026, 12, 5),
        periodoContable: '2026-12',
        categoria: CategoriaCompraCxp.combustible,
        montoNeto: 100000,
        montoIvaRecuperable: 19000,
        montoTotal: 119000,
        creadoPor: 'adm_2c',
        creadoAt: DateTime(2026, 12, 5),
      );
      final item2 = item1.copyWith(
        id: CuentaPorPagarModel.buildDeterministicDocId(
          idEmpresa: 'emp_2c',
          tipoDte: 33,
          rutEmisor: '76.111.222-3',
          folio: '2002',
        ),
        rutEmisor: '76111222-3',
        razonSocialEmisor: 'TALLER MECANICO',
        folio: '2002',
      );

      final count = await repo.importarLoteRcvCompras(
        idEmpresa: 'emp_2c',
        items: [item1, item2],
        adminUid: 'adm_2c',
        adminNombre: 'Admin 2C',
      );
      expect(count, 2);

      // Pago en EFECTIVO emite correlativo VE-2026-0001 en contadores
      final cashPayment = await repo.marcarCuentaPorPagarPagada(
        item: item1,
        payment: PaymentRecord(
          estadoPago: PaymentRecord.estadoPagado,
          fechaPago: DateTime(2026, 12, 10),
          metodoPago: PaymentRecord.metodoEfectivo,
          pagadoPor: 'adm_2c',
        ),
        adminUid: 'adm_2c',
        adminNombre: 'Admin 2C',
      );
      expect(cashPayment.folioEfectivo, 'VE-2026-0001');
      expect(cashPayment.estadoConformidad, PaymentRecord.conformidadEntregadoPorConfirmar);
      expect(cashPayment.hashVerificacion, isNotNull);

      final counter = await fakeDb.collection('contadores').doc('vales_efectivo_emp_2c_2026').get();
      expect(counter.data()?['seq'], 1);

      // Anulación lógica exige motivo >= 5 chars
      await expectLater(
        () => repo.anularCuentaPorPagar(item: item2, motivo: 'err', adminUid: 'adm_2c'),
        throwsArgumentError,
      );
      await repo.anularCuentaPorPagar(
        item: item2,
        motivo: 'Factura duplicada anulada por proveedor',
        adminUid: 'adm_2c',
      );

      final loaded = await repo.fetchCuentasPorPagar(
        idEmpresa: 'emp_2c',
        periodoContable: '2026-12',
      );
      expect(loaded.length, 2);
      expect(loaded.where((c) => c.isPagado).length, 1);
      expect(loaded.where((c) => c.isAnulado).length, 1);
    });
  });

  group('Bloque 2C — Widgets (Consolidación Pasivos Viáticos + CxpFlujoCajaView Responsivo < 900px)', () {
    testWidgets('ViaticosAdminView muestra botón Consolidar ciclos cerrados bajo demanda y consolida chofer SOLO WEB al pulsar', (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final fakeDb = FakeFirebaseFirestore();
      final adminRepo = AdminRepository(db: fakeDb);
      final adminUser = UserModel(
        uid: 'adm_v',
        idEmpresa: 'emp_v',
        email: 'adm@v.cl',
        nombre: 'Admin V',
        rol: 'ADMIN',
        activo: true,
      );
      final passiveAutoDriver = UserModel(
        uid: 'drv_pasivo',
        idEmpresa: 'emp_v',
        email: 'pasivo@v.cl',
        nombre: 'Chofer Pasivo Auto',
        rol: 'CHOFER',
        activo: true,
        modoOperacion: UserModel.modoPasivoWeb,
        modalidadViatico: UserModel.modalidadViaticoQuincenal,
        montoViaticoLocal: 8000,
        montoViaticoLargo: 12000,
      );

      // Sembrar un viaje realizado en el último ciclo quincenal cerrado
      final closedCycle = ViaticoAutomationService.resolveLastClosedCycle(
        UserModel.modalidadViaticoQuincenal,
        DateTime.now(),
      )!;
      final tripInClosedCycle = TripModel(
        id: 'trip_closed_1',
        idEmpresa: 'emp_v',
        idChofer: passiveAutoDriver.uid,
        idJornada: 'j_1',
        vehicleId: 'TRCK71',
        origin: 'Santiago',
        destination: 'San Antonio',
        client: 'Mandante',
        mandante: 'Mandante',
        cargoType: 'Contenedor',
        billingType: 'Flete',
        comments: '',
        startDate: DateTime(closedCycle.start.year, closedCycle.start.month, closedCycle.start.day, 9, 0),
        endDate: DateTime(closedCycle.start.year, closedCycle.start.month, closedCycle.start.day, 15, 0),
        status: 'Finalizado',
        totalKm: 120,
        value: 200000,
      );
      await fakeDb.collection('viajes').doc(tripInClosedCycle.id).set(tripInClosedCycle.toMap());

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUserProfileProvider.overrideWith((ref) => Stream.value(adminUser)),
            adminRepositoryProvider.overrideWithValue(adminRepo),
            adminViaticosProvider.overrideWith((ref) => Stream.value(const <ViaticoModel>[])),
            choferesProvider.overrideWith((ref) => Stream.value([passiveAutoDriver])),
            companyConfigProvider.overrideWith((ref) => Stream.value(CompanyConfigModel(idEmpresa: 'emp_v'))),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const Scaffold(body: ViaticosAdminView()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 0 consolidaciones automáticas al abrir la vista (0 lecturas en reposo)
      final beforeSnap = await fakeDb.collection('viaticos').get();
      expect(beforeSnap.docs, isEmpty);

      // Al pulsar "Consolidar ciclos cerrados" consolida exactamente el ciclo cerrado del chofer pasivo
      final btn = find.byKey(const Key('btn_consolidar_ciclos_pasivos'));
      expect(btn, findsOneWidget);
      await tester.tap(btn);
      await tester.pumpAndSettle();

      final afterSnap = await fakeDb.collection('viaticos').get();
      expect(afterSnap.docs.length, 1);
      expect(afterSnap.docs.first.id, startsWith('auto_emp_v_drv_pasivo_'));
    });

    testWidgets('CxpFlujoCajaView renderiza Bandeja CxP y Flujo de Caja Real + Disclaimer IVA sin overflow en móvil 390x844', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final fakeDb = FakeFirebaseFirestore();
      final now = DateTime.now();
      final periodo = FlujoCajaRealService.formatPeriodo(now);
      final adminUser = UserModel(
        uid: 'adm_m',
        idEmpresa: 'emp_m',
        email: 'adm@m.cl',
        nombre: 'Admin Mobile',
        rol: 'ADMIN',
        activo: true,
      );

      final cxpDoc = CuentaPorPagarModel(
        id: 'cxp_emp_m_33_995200007_1001',
        idEmpresa: 'emp_m',
        tipoDte: 33,
        rutEmisor: '99520000-7',
        razonSocialEmisor: 'COPEC S.A.',
        folio: '1001',
        fechaDocumento: DateTime(now.year, now.month, 5),
        periodoContable: periodo,
        categoria: CategoriaCompraCxp.combustible,
        montoNeto: 100000,
        montoIvaRecuperable: 19000,
        montoTotal: 119000,
        estado: EstadoCuentaPorPagar.pendiente,
        creadoPor: 'adm_m',
        creadoAt: DateTime(now.year, now.month, 5),
      );
      await fakeDb.collection('cuentas_por_pagar').doc(cxpDoc.id).set(cxpDoc.toMap());

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            adminFirestoreProvider.overrideWithValue(fakeDb),
            currentUserProfileProvider.overrideWith((ref) => Stream.value(adminUser)),
            adminViaticosProvider.overrideWith((ref) => Stream.value(const <ViaticoModel>[])),
            monthlyExpensesProvider.overrideWith((ref) => Stream.value(const <ExpenseModel>[])),
            companyConfigProvider.overrideWith((ref) => Stream.value(CompanyConfigModel(idEmpresa: 'emp_m'))),
            currentCompanyProvider.overrideWith((ref) => Stream.value(CompanyModel(
              id: 'emp_m',
              nombre: 'Transportes M',
              idAdmin: 'adm_m',
              creadaEn: DateTime(2026, 1, 1),
            ))),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const Scaffold(body: CxpFlujoCajaView()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tab 1 (Bandeja CxP): filtro uniforme y botón Registrar Pago visibles sin overflow
      expect(find.byKey(const Key('payment_tray_filter_bar')), findsOneWidget);
      final payBtn = find.byKey(Key('cxp_pay_btn_${cxpDoc.id}'));
      await tester.scrollUntilVisible(payBtn, 200, scrollable: find.byType(Scrollable).first);
      expect(payBtn, findsOneWidget);

      // Volver arriba y cambiar a Tab 2 (Flujo de Caja Real & IVA Estimado)
      final tab2 = find.byKey(const Key('cxp_tab_flujo_caja'));
      await tester.scrollUntilVisible(tab2, -200, scrollable: find.byType(Scrollable).first);
      await tester.tap(tab2);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('iva_disclaimer_banner')), findsOneWidget);
      expect(find.textContaining('validar con tu contador'), findsOneWidget);
      final semanal = find.byKey(const Key('flujo_caja_semanal_section'));
      await tester.scrollUntilVisible(semanal, 200, scrollable: find.byType(Scrollable).first);
      expect(semanal, findsOneWidget);
    });

    testWidgets('CxpFlujoCajaView en mes histórico carga gastos vía AdminSessionStore.getMonthlyExpenses sin mutar selectedMonthProvider', (tester) async {
      tester.view.physicalSize = const Size(1440, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final fakeDb = FakeFirebaseFirestore();
      final now = DateTime.now();
      final currentMonth = DateTime(now.year, now.month, 1);
      final prevMonth = DateTime(now.year, now.month - 1, 1);
      final prevPeriod = FlujoCajaRealService.formatPeriodo(prevMonth);

      final adminUser = UserModel(
        uid: 'adm_hist',
        idEmpresa: 'emp_hist',
        email: 'adm@h.cl',
        nombre: 'Admin Hist',
        rol: 'ADMIN',
        activo: true,
      );

      // Sembrar remuneración en mes anterior ($777.000) y en mes actual ($111.000)
      await fakeDb.collection('gastos').doc('rem_prev').set(
        ExpenseModel(
          id: 'rem_prev',
          idEmpresa: 'emp_hist',
          idChofer: 'drv_1',
          idJornada: '',
          amount: 777000,
          type: 'Sueldo',
          date: DateTime(prevMonth.year, prevMonth.month, 25),
          description: 'Remuneración $prevPeriod',
          status: 'Pagado',
          isExento: true,
          tipoDocumento: ExpenseModel.docSinDoc,
        ).toMap(),
      );
      await fakeDb.collection('gastos').doc('rem_curr').set(
        ExpenseModel(
          id: 'rem_curr',
          idEmpresa: 'emp_hist',
          idChofer: 'drv_1',
          idJornada: '',
          amount: 111000,
          type: 'Sueldo',
          date: DateTime(currentMonth.year, currentMonth.month, 10),
          description: 'Remuneración actual',
          status: 'Pagado',
          isExento: true,
          tipoDocumento: ExpenseModel.docSinDoc,
        ).toMap(),
      );

      final container = ProviderContainer(
        overrides: [
          adminFirestoreProvider.overrideWithValue(fakeDb),
          currentUserProfileProvider.overrideWith((ref) => Stream.value(adminUser)),
          adminViaticosProvider.overrideWith((ref) => Stream.value(const <ViaticoModel>[])),
          companyConfigProvider.overrideWith((ref) => Stream.value(CompanyConfigModel(idEmpresa: 'emp_hist'))),
          currentCompanyProvider.overrideWith((ref) => Stream.value(CompanyModel(
            id: 'emp_hist',
            nombre: 'Transportes Hist',
            idAdmin: 'adm_hist',
            creadaEn: DateTime(2026, 1, 1),
          ))),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const Scaffold(body: CxpFlujoCajaView()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final initialGlobalMonth = container.read(selectedMonthProvider);

      // Cambiar a Tab 2 y retroceder 1 mes histórico
      await tester.tap(find.byKey(const Key('cxp_tab_flujo_caja')));
      await tester.pumpAndSettle();
      expect(find.textContaining('111.000'), findsWidgets);

      await tester.tap(find.byKey(const Key('cxp_prev_month_btn')));
      await tester.pumpAndSettle();

      // selectedMonthProvider NO fue mutado y muestra los $777.000 del mes histórico
      expect(container.read(selectedMonthProvider), initialGlobalMonth);
      expect(find.textContaining('777.000'), findsWidgets);
      expect(find.textContaining('111.000'), findsNothing);
    });
  });

  group('Bloque 2C — Guardas estáticas Spark (24 índices exactos, 0 Storage, 0 snapshots, reglas 2C)', () {
    test('firestore.indexes.json mantiene exactamente 24 índices compuestos (0 índices nuevos)', () {
      final raw = File('firestore.indexes.json').readAsStringSync();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final indexes = decoded['indexes'] as List<dynamic>;
      expect(indexes.length, 24);
    });

    test('Todos los archivos nuevos de 2C mantienen 0 Firebase Storage y 0 listeners .snapshots()', () {
      final files = [
        'lib/features/admin/domain/models/cuenta_por_pagar_model.dart',
        'lib/features/admin/domain/services/sii_rcv_compras_parser.dart',
        'lib/features/admin/domain/services/flujo_caja_real_service.dart',
        'lib/features/admin/data/repositories/cuenta_por_pagar_repository.dart',
        'lib/features/admin/presentation/widgets/cxp_flujo_caja_view.dart',
      ];
      for (final path in files) {
        final src = File(path).readAsStringSync();
        expect(src, isNot(contains('firebase_storage')), reason: path);
        expect(src, isNot(contains('FirebaseStorage')), reason: path);
        expect(src, isNot(contains('.snapshots(')), reason: path);
      }
    });

    test('firestore.rules protege cuentas_por_pagar solo para ADMIN/SUPER_ADMIN y mantiene requireStrict=true', () {
      final rules = File('firestore.rules').readAsStringSync();
      expect(rules, contains('match /cuentas_por_pagar/{cxpId}'));
      expect(rules, contains('function canCreateCuentaPorPagar(u)'));
      expect(rules, contains('function canUpdateCuentaPorPagar(u)'));
      expect(rules, contains("isAllowedOperationalVehicle(emp, d.get('vehicleDocId', ''), d.get('vehicleId', ''), true)"));
      expect(rules, contains("isAllowedOperationalVehicle(emp, d.get('vehicleDocId', ''), d.get('patenteCamion', ''), true)"));
    });
  });
}
