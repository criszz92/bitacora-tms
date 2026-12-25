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
import 'package:bitacora/features/admin/data/repositories/mantenimiento_repository.dart';
import 'package:bitacora/features/admin/domain/models/incidencia_model.dart';
import 'package:bitacora/features/admin/domain/models/mantenimiento_model.dart';
import 'package:bitacora/features/admin/domain/services/mantenimiento_engine_service.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/admin/presentation/widgets/mantenimiento_admin_view.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/features/driver/presentation/screens/cabin_admin_quick_modules.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';

void main() {
  setUpAll(() async {
    await initializeDateFormatting('es_CL', null);
  });

  group('Bloque 2D — Multi-contadores Tracto vs Rampla, Neumáticos por Eje y KPIs \$/km en RAM', () {
    test('Evalúa 5 componentes diferenciados en Tracto (con fallback aceite legacy) vs 5 en Rampla (km heredados/días)', () {
      final now = DateTime(2026, 12, 20);
      final tracto = VehicleModel(
        id: 'emp_2d_TRCK71',
        idEmpresa: 'emp_2d',
        patente: 'TRCK71',
        tipoUnidad: 'tractocamion',
        currentOdometer: 114500,
        lastServiceOdometer: 100000,
        nextOilChangeKm: 115000,
        planPreventivo: {
          'frenos': {
            'ultimoKm': 80000,
            'intervaloKm': 30000,
            'ultimaFecha': DateTime(2026, 1, 10).toIso8601String(),
            'intervaloDias': 180,
          },
        },
      );
      final tractoStatuses = MantenimientoEngineService.evaluatePreventiveCounters(tracto, now: now);
      expect(tractoStatuses.length, 5);
      final aceite = tractoStatuses.firstWhere((s) => s.spec.key == 'aceiteMotor');
      expect(aceite.kmRestantes, 500);
      expect(aceite.severity, PreventiveCounterSeverity.critico);

      final frenos = tractoStatuses.firstWhere((s) => s.spec.key == 'frenos');
      expect(frenos.severity, PreventiveCounterSeverity.vencido);

      final rampla = VehicleModel(
        id: 'emp_2d_RM9988',
        idEmpresa: 'emp_2d',
        patente: 'RM9988',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Portacontenedor',
        planPreventivo: {
          'engrase': {
            'ultimoKm': 0,
            'intervaloKm': 15000,
            'ultimaFecha': DateTime(2026, 11, 1).toIso8601String(),
            'intervaloDias': 30,
          },
        },
      );
      final ramplaStatuses = MantenimientoEngineService.evaluatePreventiveCounters(rampla, now: now);
      expect(ramplaStatuses.length, 5);
      expect(ramplaStatuses.map((s) => s.spec.key), containsAll(['engrase', 'twistlocks', 'balatas', 'rodamientos', 'lucesAbs']));
      expect(ramplaStatuses.firstWhere((s) => s.spec.key == 'engrase').severity, PreventiveCounterSeverity.vencido);

      // Neumáticos por eje en 1 sola clave planPreventivo
      final withTire = MantenimientoEngineService.upsertTireInPlan(
        tracto.planPreventivo,
        TirePositionRecord(
          posicion: 'E1-I',
          marcaMedida: 'Bridgestone 295/80R22.5',
          fechaPostura: DateTime(2026, 6, 1),
          kmPostura: 90000,
          estadoCiclo: TirePositionRecord.estadoRecauchado,
          recauchajesCount: 1,
        ),
      );
      final updatedTracto = tracto.copyWith(planPreventivo: withTire);
      final tires = MantenimientoEngineService.readTires(updatedTracto);
      expect(tires.length, 1);
      expect(tires.first.posicion, 'E1-I');
      expect(tires.first.kmRecorridos(updatedTracto.currentOdometer), 24500);
      // VehicleModel con planPreventivo tiene exactamente 54 keys (<= 65) y sin planPreventivo conserva 53 keys
      expect(VehicleModel(id: 'v0', idEmpresa: 'emp_2d', patente: 'AA1122').toMap().length, 53);
      expect(updatedTracto.toMap().length, 54);
    });

    test('computeKpis calcula \$/km, % Preventivo vs % Correctivo y aísla estrictamente por idEmpresa', () {
      final v1 = VehicleModel(
        id: 'emp_a_TRCK71',
        idEmpresa: 'emp_a',
        patente: 'TRCK71',
        estadoOperativo: 'en_taller',
      );
      final vOther = VehicleModel(
        id: 'emp_b_XXXX99',
        idEmpresa: 'emp_b',
        patente: 'XXXX99',
      );

      final trips = [
        TripModel(
          id: 't1',
          idEmpresa: 'emp_a',
          idChofer: 'drv_1',
          idJornada: 'j1',
          vehicleId: 'TRCK71',
          origin: 'Stgo',
          destination: 'Valpo',
          client: 'Cli',
          mandante: 'Cli',
          cargoType: 'Contenedor',
          billingType: 'Flete',
          comments: '',
          startDate: DateTime(2026, 12, 5),
          status: 'Finalizado',
          totalKm: 1000,
          value: 500000,
        ),
        TripModel(
          id: 't_b',
          idEmpresa: 'emp_b',
          idChofer: 'drv_b',
          idJornada: 'j2',
          vehicleId: 'XXXX99',
          origin: 'Stgo',
          destination: 'Arica',
          client: 'Cli',
          mandante: 'Cli',
          cargoType: 'Contenedor',
          billingType: 'Flete',
          comments: '',
          startDate: DateTime(2026, 12, 5),
          status: 'Finalizado',
          totalKm: 9000,
          value: 900000,
        ),
      ];

      final mants = [
        MantenimientoModel(
          id: 'ot1',
          idEmpresa: 'emp_a',
          vehicleId: 'TRCK71',
          vehicleDocId: 'emp_a_TRCK71',
          tipoIntervencion: TipoIntervencionMantenimiento.preventiva,
          estadoOt: EstadoOrdenTrabajo.cerrada,
          descripcion: 'Aceite',
          costoTotal: 150000,
          fechaIntervencion: DateTime(2026, 12, 6),
          creadoPor: 'adm_a',
          creadoAt: DateTime(2026, 12, 6),
        ),
        MantenimientoModel(
          id: 'ot2',
          idEmpresa: 'emp_a',
          vehicleId: 'TRCK71',
          vehicleDocId: 'emp_a_TRCK71',
          tipoIntervencion: TipoIntervencionMantenimiento.preventiva,
          estadoOt: EstadoOrdenTrabajo.cerrada,
          descripcion: 'Filtros',
          costoTotal: 50000,
          fechaIntervencion: DateTime(2026, 12, 10),
          creadoPor: 'adm_a',
          creadoAt: DateTime(2026, 12, 10),
        ),
        MantenimientoModel(
          id: 'ot3',
          idEmpresa: 'emp_a',
          vehicleId: 'TRCK71',
          vehicleDocId: 'emp_a_TRCK71',
          tipoIntervencion: TipoIntervencionMantenimiento.correctiva,
          estadoOt: EstadoOrdenTrabajo.enTaller,
          descripcion: 'Alternador',
          costoTotal: 100000,
          fechaIntervencion: DateTime(2026, 12, 15),
          creadoPor: 'adm_a',
          creadoAt: DateTime(2026, 12, 15),
        ),
        // Ruido emp_b -> debe ignorarse
        MantenimientoModel(
          id: 'ot_b',
          idEmpresa: 'emp_b',
          vehicleId: 'XXXX99',
          vehicleDocId: 'emp_b_XXXX99',
          tipoIntervencion: TipoIntervencionMantenimiento.correctiva,
          estadoOt: EstadoOrdenTrabajo.cerrada,
          descripcion: 'Motor B',
          costoTotal: 5000000,
          fechaIntervencion: DateTime(2026, 12, 15),
          creadoPor: 'adm_b',
          creadoAt: DateTime(2026, 12, 15),
        ),
      ];

      final kpi = MantenimientoEngineService.computeKpis(
        idEmpresa: 'emp_a',
        vehicles: [v1, vOther],
        mantenimientos: mants,
        trips: trips,
      );

      expect(kpi.costoTotalFlota, 300000);
      expect(kpi.kmTotalesFlota, 1000);
      expect(kpi.costoPromedioPorKm, 300.0); // $300/km
      expect(kpi.preventivasCount, 2);
      expect(kpi.correctivasCount, 1);
      expect(kpi.pctPreventivo, closeTo(66.67, 0.1));
      expect(kpi.pctCorrectivo, closeTo(33.33, 0.1));
      expect(kpi.otsAbiertasCount, 1);
      expect(kpi.unidadesEnTallerCount, 1);
    });
  });

  group('Bloque 2D — MantenimientoRepository (Ciclo Incidencia -> OT -> Cierre -> CxP -> Pago Efectivo)', () {
    late FakeFirebaseFirestore fakeDb;
    late MantenimientoRepository repo;
    late VehicleModel tracto;

    setUp(() async {
      fakeDb = FakeFirebaseFirestore();
      repo = MantenimientoRepository(db: fakeDb);
      tracto = VehicleModel(
        id: 'emp_2d_TRCK71',
        idEmpresa: 'emp_2d',
        patente: 'TRCK71',
        currentOdometer: 210000,
        estadoOperativo: 'disponible',
      );
      await fakeDb.collection('vehiculos').doc(tracto.id).set(tracto.toMap());
      await fakeDb.collection('incidencias').doc('inc_1').set(
        IncidenciaModel(
          id: 'inc_1',
          idEmpresa: 'emp_2d',
          vehicleId: tracto.id,
          vehiclePatente: tracto.patente,
          idChofer: 'drv_1',
          choferNombre: 'Chofer Uno',
          tipo: 'Mecánica',
          descripcion: 'Ruido en frenos eje delantero',
          fecha: DateTime(2026, 12, 18),
        ).toMap(),
      );
    });

    test('Ciclo completo Reporte -> OT EN_TALLER -> CERRADA (resetea planPreventivo + crea CxP) -> Pago Efectivo VE-2026-0001', () async {
      // 1. Promover reporte de chofer a OT EN_TALLER -> inmoviliza vehículo e incidencia
      final createdOt = await repo.crearOrdenTrabajo(
        ot: MantenimientoModel(
          id: 'OT-2D-001',
          idEmpresa: 'emp_2d',
          vehicleId: tracto.patente,
          vehicleDocId: tracto.id,
          tipoIntervencion: TipoIntervencionMantenimiento.correctiva,
          estadoOt: EstadoOrdenTrabajo.enTaller,
          modalidadTaller: ModalidadTallerMantenimiento.externo,
          proveedorTaller: 'Taller Frenos Sur',
          rutProveedorTaller: '76.111.222-3',
          folioFacturaTaller: '4589',
          componentesAtendidos: const ['frenos', 'aceiteMotor'],
          descripcion: 'Cambio de balatas y aceite',
          costoTotal: 350000,
          odometroRegistro: 210000,
          fechaIntervencion: DateTime(2026, 12, 18),
          creadoPor: 'adm_1',
          creadoAt: DateTime(2026, 12, 18),
        ),
        vehicle: tracto,
        adminUid: 'adm_1',
        adminNombre: 'Admin 2D',
        origenIncidenciaId: 'inc_1',
      );

      final vehInTaller = await fakeDb.collection('vehiculos').doc(tracto.id).get();
      expect(vehInTaller.data()?['estadoOperativo'], 'en_taller');
      final incInTaller = await fakeDb.collection('incidencias').doc('inc_1').get();
      expect(incInTaller.data()?['estado'], 'En Taller');

      // 2. Cerrar OT con puente a CxP -> libera unidad, resetea planPreventivo y crea cuentas_por_pagar
      final closedOt = await repo.transicionarEstadoOt(
        ot: createdOt,
        vehicle: tracto.copyWith(estadoOperativo: 'en_taller'),
        nuevoEstado: EstadoOrdenTrabajo.cerrada,
        adminUid: 'adm_1',
        adminNombre: 'Admin 2D',
        odometroCierre: 210050,
        costoFinalTotal: 350000,
        enviarACxp: true,
      );
      expect(closedOt.isCerrada, isTrue);
      expect(closedOt.cxpDocId, 'cxp_ot_OT-2D-001');

      final vehAfter = await fakeDb.collection('vehiculos').doc(tracto.id).get();
      expect(vehAfter.data()?['estadoOperativo'], 'disponible');
      expect(vehAfter.data()?['lastServiceOdometer'], 210050);
      expect(vehAfter.data()?['nextOilChangeKm'], 225050);
      final plan = vehAfter.data()?['planPreventivo'] as Map<String, dynamic>?;
      expect(plan?['frenos']?['ultimoKm'], 210050);
      expect(plan?['aceiteMotor']?['ultimoKm'], 210050);

      final incClosed = await fakeDb.collection('incidencias').doc('inc_1').get();
      expect(incClosed.data()?['estado'], 'Solucionado');

      final cxpSnap = await fakeDb.collection('cuentas_por_pagar').doc('cxp_ot_OT-2D-001').get();
      expect(cxpSnap.exists, isTrue);
      expect(cxpSnap.data()?['categoria'], 'TALLER_MANTENIMIENTO');
      expect(cxpSnap.data()?['montoTotal'], 350000);

      // 3. Registrar pago de mantenimiento en EFECTIVO -> emite VE-2026-0001 en contadores
      final cashPay = await repo.registrarPagoMantenimiento(
        ot: closedOt,
        payment: PaymentRecord(
          estadoPago: PaymentRecord.estadoPagado,
          fechaPago: DateTime(2026, 12, 20),
          metodoPago: PaymentRecord.metodoEfectivo,
          pagadoPor: 'adm_1',
        ),
        adminUid: 'adm_1',
        adminNombre: 'Admin 2D',
      );
      expect(cashPay.folioEfectivo, 'VE-2026-0001');
      expect(cashPay.estadoConformidad, PaymentRecord.conformidadEntregadoPorConfirmar);
    });
  });

  group('Bloque 2D — Widgets (Mantenimiento 2.0 móvil 390x844 + Alerta/Bloqueo EN_TALLER en CabinQuickDispatch)', () {
    testWidgets('MantenimientoAdminView muestra 4 pestañas, multi-contadores diferenciados Tracto/Rampla y 0 overflow en 390x844', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final fakeDb = FakeFirebaseFirestore();
      final adminUser = UserModel(
        uid: 'adm_m',
        idEmpresa: 'emp_m',
        email: 'adm@m.cl',
        nombre: 'Admin Mant',
        rol: 'ADMIN',
        activo: true,
      );
      final tracto = VehicleModel(
        id: 'emp_m_TRCK71',
        idEmpresa: 'emp_m',
        patente: 'TRCK71',
        tipoUnidad: 'tractocamion',
        currentOdometer: 120000,
        lastServiceOdometer: 110000,
        nextOilChangeKm: 125000,
      );
      final rampla = VehicleModel(
        id: 'emp_m_RM9988',
        idEmpresa: 'emp_m',
        patente: 'RM9988',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Plana',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            adminFirestoreProvider.overrideWithValue(fakeDb),
            currentUserProfileProvider.overrideWith((ref) => Stream.value(adminUser)),
            adminVehiclesProvider.overrideWith((ref) => Stream.value([tracto, rampla])),
            adminIncidenciasProvider.overrideWith((ref) => Stream.value(const <IncidenciaModel>[])),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const MantenimientoAdminView(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Multi-contadores diferenciados visibles y sin mencionar aceite/odómetro en rampla
      expect(find.byKey(const Key('plan_preventivo_strip_TRCK71')), findsOneWidget);
      final ramplaStrip = find.byKey(const Key('plan_preventivo_strip_RM9988'));
      final fleetListScrollable = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(ramplaStrip, 200, scrollable: fleetListScrollable);
      expect(ramplaStrip, findsOneWidget);
      expect(
        find.descendant(of: ramplaStrip, matching: find.textContaining('Aceite')),
        findsNothing,
      );

      // Navegar a pestaña Hoja de Vida y OTs
      await tester.ensureVisible(find.byKey(const Key('maint_tab_hoja_vida')));
      await tester.tap(find.byKey(const Key('maint_tab_hoja_vida')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('btn_nueva_ot_mantenimiento')), findsOneWidget);

      // Navegar a pestaña Reportes de Choferes (verifica 0 overflow móvil en _IncidenciasTab)
      await tester.ensureVisible(find.text('Reportes de Choferes'));
      await tester.tap(find.text('Reportes de Choferes'));
      await tester.pumpAndSettle();
      expect(find.text('Control de Taller e Incidencias'), findsOneWidget);

      // Navegar a pestaña KPIs y Neumáticos
      await tester.ensureVisible(find.byKey(const Key('maint_tab_kpis')));
      await tester.tap(find.byKey(const Key('maint_tab_kpis')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('mantenimiento_kpis_tab')), findsOneWidget);
    });

    testWidgets('CabinQuickDispatchScreen respeta bloquearDespachoEnTaller y muestra aviso EN_TALLER cuando el bloqueo es opcional', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final fakeDb = FakeFirebaseFirestore();
      final adminUser = UserModel(
        uid: 'adm_qd',
        idEmpresa: 'emp_qd',
        email: 'adm@qd.cl',
        nombre: 'Admin QD',
        rol: 'ADMIN',
        activo: true,
      );
      final driver = UserModel(
        uid: 'drv_qd',
        idEmpresa: 'emp_qd',
        email: 'drv@qd.cl',
        nombre: 'Chofer QD',
        rol: 'CHOFER',
        activo: true,
      );
      final tallerTruck = VehicleModel(
        id: 'emp_qd_TALL01',
        idEmpresa: 'emp_qd',
        patente: 'TALL01',
        tipoUnidad: 'tractocamion',
        estadoOperativo: 'en_taller',
      );
      await fakeDb.collection('usuarios').doc(driver.uid).set(driver.toMap());
      await fakeDb.collection('vehiculos').doc(tallerTruck.id).set(tallerTruck.toMap());
      await fakeDb.collection('configuraciones_empresa').doc('emp_qd').set({
        'idEmpresa': 'emp_qd',
        'extras': {'bloquearDespachoEnTaller': false},
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            adminFirestoreProvider.overrideWithValue(fakeDb),
            adminRepositoryProvider.overrideWithValue(AdminRepository(db: fakeDb)),
            currentUserProfileProvider.overrideWith((ref) => Stream.value(adminUser)),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const CabinQuickDispatchScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Seleccionar unidad EN_TALLER (permitido porque bloquearDespachoEnTaller == false) -> muestra alerta visible
      final dd = find.byKey(const Key('quick_dispatch_tractor_dd'));
      await tester.ensureVisible(dd);
      await tester.tap(dd);
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('TALL01').last);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('quick_dispatch_taller_warning')), findsOneWidget);
    });
  });

  group('Bloque 2D — Guardas estáticas Spark (24 índices, 0 Storage, 0 snapshots, reglas 2D)', () {
    test('firestore.indexes.json mantiene exactamente 24 índices compuestos (0 índices nuevos)', () {
      final raw = File('firestore.indexes.json').readAsStringSync();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final indexes = decoded['indexes'] as List<dynamic>;
      expect(indexes.length, 24);
    });

    test('Archivos nuevos de 2D mantienen 0 Firebase Storage y 0 listeners en tiempo real', () {
      final files = [
        'lib/features/admin/domain/models/mantenimiento_model.dart',
        'lib/features/admin/domain/services/mantenimiento_engine_service.dart',
        'lib/features/admin/data/repositories/mantenimiento_repository.dart',
        'lib/features/admin/presentation/widgets/mantenimiento_2d_tabs.dart',
      ];
      for (final path in files) {
        final src = File(path).readAsStringSync();
        expect(src, isNot(contains('firebase_storage')), reason: path);
        expect(src, isNot(contains('FirebaseStorage')), reason: path);
        expect(src, isNot(contains('.snapshots(')), reason: path);
      }
    });

    test('firestore.rules protege mantenimientos y planPreventivo manteniendo requireStrict=true', () {
      final rules = File('firestore.rules').readAsStringSync();
      expect(rules, contains('match /mantenimientos/{docId}'));
      expect(rules, contains('function canCreateMantenimiento(u)'));
      expect(rules, contains('function canUpdateMantenimiento(u)'));
      expect(rules, contains("d.planPreventivo.keys().size() <= 15"));
      expect(rules, contains("isAllowedOperationalVehicle(emp, d.get('vehicleDocId', ''), d.get('vehicleId', ''), true)"));
      expect(rules, contains("isAllowedOperationalVehicle(emp, d.get('vehicleDocId', ''), d.get('patenteCamion', ''), true)"));
    });
  });
}
