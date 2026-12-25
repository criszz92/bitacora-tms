import 'dart:convert';
import 'dart:io';

import 'package:bitacora/core/auth/admin_cabin_access_policy.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/features/admin/domain/models/client_tariff_model.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/models/incidencia_model.dart';
import 'package:bitacora/features/admin/domain/services/cierre_mensual_service.dart';
import 'package:bitacora/features/admin/domain/services/modogps_service.dart';
import 'package:bitacora/features/admin/domain/services/tax_indicator_service.dart';
import 'package:bitacora/features/admin/domain/services/trailer_maintenance_evaluator.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/admin/presentation/screens/admin_dashboard_screen.dart';
import 'package:bitacora/features/admin/presentation/views/dispatch_central_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/mantenimiento_admin_view.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/features/chat/data/repositories/fleet_chat_repository.dart';
import 'package:bitacora/features/driver/presentation/screens/cabin_admin_quick_modules.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/shift_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

UserModel _user({
  required String uid,
  required String empId,
  required String rol,
  bool activo = true,
  String nombre = 'Usuario Test',
}) =>
    UserModel(
      uid: uid,
      idEmpresa: empId,
      email: '$uid@heirlog.cl',
      nombre: nombre,
      rol: rol,
      activo: activo,
      estadoLaboral: 'activo',
    );

CompanyConfigModel _config(String empId) => CompanyConfigModel(
      idEmpresa: empId,
      porcentajeComision: 10.0,
      valorUTM: 68000.0,
      precioDieselNeto: 920.0,
      porcentajeRecuperacionIepd: 80.0,
      margenObjetivoCotizacion: 25.0,
    );

KpiData _heavyKpi() => KpiData(
      totalViajes: 124,
      summary: const <String, double>{
        'ingresosNetos': 148500000,
        'gastosBrutos': 68420000,
        'costosPersonal': 24950000,
        'resultadoOperacional': 66080000,
        'margenOperacional': 44.5,
        'ivaDebito': 28215000,
        'ivaCredito': 10923865,
        'recuperacionDiesel': 4120000,
        'remanenteAnterior': 0,
        'ivaNetoPagar': 13171135,
        'nuevoRemanenteFavor': 0,
        'ppmObligatorio': 2227500,
        'totalF29Pagar': 15398635,
        'ingresosBrutos': 176715000,
        'flujoCajaReal': 67946365,
        'margenNetoCaja': 38.4,
        'gastosNetos': 57496135,
        'flujoCajaSinIva': 54775230,
        'margenCajaSinIva': 36.9,
        'totalPeajesExentos': 3250000,
        'mantenimientoTeoricoKm': 4850000,
        'mantenimientoRealEjecutado': 3120000,
        'saldoFondoMantenimiento': 1730000,
      },
    );

void main() {
  const empId = 'emp-bloque4e';

  setUpAll(() async {
    await initializeDateFormatting('es_CL', null);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 1. EXCLUSIVIDAD POR ROL Y QUIEBRES RESPONSIVOS (POLÍTICA PURA)
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4E.1 — Política de roles y quiebres responsivos', () {
    test('AdminCabinAccessPolicy habilita switch y módulos solo para ADMIN y SUPER_ADMIN activos', () {
      final admin = _user(uid: 'a1', empId: empId, rol: 'ADMIN');
      final superAdmin = _user(uid: 'sa1', empId: empId, rol: 'SUPER_ADMIN');
      final chofer = _user(uid: 'c1', empId: empId, rol: 'CHOFER');
      final inactiveAdmin = _user(uid: 'a2', empId: empId, rol: 'ADMIN', activo: false);

      expect(AdminCabinAccessPolicy.canSwitchBetweenCabinAndAdmin(admin), isTrue);
      expect(AdminCabinAccessPolicy.canAccessCabinOperationalModules(admin), isTrue);

      expect(AdminCabinAccessPolicy.canSwitchBetweenCabinAndAdmin(superAdmin), isTrue);
      expect(AdminCabinAccessPolicy.canAccessCabinOperationalModules(superAdmin), isTrue);

      expect(AdminCabinAccessPolicy.canSwitchBetweenCabinAndAdmin(chofer), isFalse);
      expect(AdminCabinAccessPolicy.canAccessCabinOperationalModules(chofer), isFalse);

      expect(AdminCabinAccessPolicy.canSwitchBetweenCabinAndAdmin(inactiveAdmin), isFalse);
      expect(AdminCabinAccessPolicy.canAccessCabinOperationalModules(inactiveAdmin), isFalse);

      expect(AdminCabinAccessPolicy.canSwitchBetweenCabinAndAdmin(null), isFalse);
      expect(AdminCabinAccessPolicy.canAccessCabinOperationalModules(null), isFalse);
    });

    test('resolveLayoutTier clasifica exactamente >=1360 desktop, 900-1359 notebook y <900 mobile', () {
      expect(AdminCabinAccessPolicy.resolveLayoutTier(1440), AdminLayoutTier.desktop);
      expect(AdminCabinAccessPolicy.resolveLayoutTier(1360), AdminLayoutTier.desktop);
      expect(AdminCabinAccessPolicy.resolveLayoutTier(1359), AdminLayoutTier.notebook);
      expect(AdminCabinAccessPolicy.resolveLayoutTier(900), AdminLayoutTier.notebook);
      expect(AdminCabinAccessPolicy.resolveLayoutTier(899), AdminLayoutTier.mobile);
      expect(AdminCabinAccessPolicy.resolveLayoutTier(390), AdminLayoutTier.mobile);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 2. ADMIN SHELL 3 QUIEBRES + SWITCH IR A CABINA + KPI MÓVIL SIN OVERFLOW
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4E.2 — AdminDashboardScreen 3 quiebres, SafeArea, Switch y KPI móvil <900px', () {
    Widget buildAdminHarness({
      required FakeFirebaseFirestore fakeDb,
      required UserModel user,
      required Size viewport,
      List<VehicleModel> vehicles = const [],
      List<TripModel> trips = const [],
    }) {
      return ProviderScope(
        overrides: [
          adminFirestoreProvider.overrideWithValue(fakeDb),
          cierreMensualServiceProvider.overrideWithValue(CierreMensualService(firestore: fakeDb)),
          currentUserProfileProvider.overrideWith((ref) => Stream.value(user)),
          pendingViaticosCountProvider.overrideWith((ref) => Stream.value(2)),
          adminVehiclesProvider.overrideWith((ref) => Stream.value(vehicles)),
          choferesProvider.overrideWith((ref) => Stream.value(const <UserModel>[])),
          companyConfigProvider.overrideWith((ref) => Stream.value(_config(empId))),
          kpiProvider.overrideWith((ref) => AsyncValue.data(_heavyKpi())),
          monthlyTripsProvider.overrideWith((ref) => Stream.value(trips)),
          monthlyExpensesProvider.overrideWith((ref) => Stream.value(const <ExpenseModel>[])),
          financialSummaryProvider.overrideWith((ref) => const AsyncValue.data(<String, double>{})),
          taxIndicatorsHealthProvider.overrideWith((ref) => Future.value(const TaxIndicatorsHealth())),
          routeTariffBaselineProvider.overrideWith((ref) => Future.value(const {})),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: SizedBox(
            width: viewport.width,
            height: viewport.height,
            child: const AdminDashboardScreen(),
          ),
        ),
      );
    }

    testWidgets('Viewport móvil 390×844 (<900px): Drawer + SafeArea + KPI grid 2 cols sin RenderFlex overflow y switch visible para ADMIN', (tester) async {
      const size = Size(390, 844);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeDb = FakeFirebaseFirestore();
      await fakeDb.collection('configuraciones_empresa').doc(empId).set({
        'idEmpresa': empId,
        'cierresMigrados': true,
      });

      final sampleTrip = TripModel(
        id: 't-mob-1',
        idEmpresa: empId,
        idChofer: 'ch-1',
        idJornada: 'j-1',
        origin: 'Puerto Coronel',
        destination: 'Depósito San Vicente',
        status: 'Programado',
        startDate: DateTime(2026, 12, 20, 8, 30),
        cargoType: 'completo',
        client: 'Planta Industrial Biobío',
        mandante: 'Medlog Chile',
        value: 420000,
        billingType: 'OS',
        comments: '',
        vehicleId: 'ABCD12',
      );

      final expiringVehicle = VehicleModel(
        id: '${empId}_ABCD12',
        idEmpresa: empId,
        patente: 'ABCD12',
        rtExpirationDate: DateTime.now().add(const Duration(days: 5)),
      );

      await tester.pumpWidget(
        buildAdminHarness(
          fakeDb: fakeDb,
          user: _user(uid: 'adm-1', empId: empId, rol: 'ADMIN', nombre: 'Admin Flota'),
          viewport: size,
          vehicles: [expiringVehicle],
          trips: [sampleTrip],
        ),
      );
      await tester.pumpAndSettle();

      // Cero RenderFlex overflow o excepciones en 390×844
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('kpi_operational_responsive_grid')), findsOneWidget);
      expect(find.byKey(const Key('admin_appbar_switch_to_cabin_btn')), findsOneWidget);
      expect(find.byType(NavigationRail), findsNothing);
      expect(find.byType(SafeArea), findsWidgets);

      // Abrir Drawer y confirmar switch "Ir a Cabina"
      final scaffoldState = tester.firstState<ScaffoldState>(find.byType(Scaffold));
      scaffoldState.openDrawer();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('admin_switch_to_cabin_btn')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Rol CHOFER jamás ve el switch Ir a Cabina en AdminDashboardScreen', (tester) async {
      const size = Size(390, 844);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final fakeDb = FakeFirebaseFirestore();
      await fakeDb.collection('configuraciones_empresa').doc(empId).set({
        'idEmpresa': empId,
        'cierresMigrados': true,
      });

      await tester.pumpWidget(
        buildAdminHarness(
          fakeDb: fakeDb,
          user: _user(uid: 'ch-1', empId: empId, rol: 'CHOFER', nombre: 'Juan Chofer'),
          viewport: size,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('admin_appbar_switch_to_cabin_btn')), findsNothing);
      expect(find.byKey(const Key('admin_switch_to_cabin_btn')), findsNothing);
    });

    testWidgets('Viewport Notebook 1024×768 (900–1359px): renderiza NavigationRail colapsable sin overflow', (tester) async {
      const size = Size(1024, 768);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final fakeDb = FakeFirebaseFirestore();
      await fakeDb.collection('configuraciones_empresa').doc(empId).set({
        'idEmpresa': empId,
        'cierresMigrados': true,
      });

      await tester.pumpWidget(
        buildAdminHarness(
          fakeDb: fakeDb,
          user: _user(uid: 'adm-nb', empId: empId, rol: 'SUPER_ADMIN'),
          viewport: size,
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('admin_notebook_navigation_rail')), findsOneWidget);
      expect(find.byKey(const Key('admin_switch_to_cabin_btn')), findsOneWidget);

      // Expandir rail y validar 0 overflow
      await tester.tap(find.byKey(const Key('admin_rail_toggle_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Ir a Cabina'), findsOneWidget);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 3. DESPACHO CENTRAL RESPONSIVO: 3 PESTAÑAS <900px + PANEL DESPLEGABLE >=1360px
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4E.3 — DispatchCentralView responsivo 3 quiebres', () {
    Widget buildDispatch(FakeFirebaseFirestore fakeDb, Size viewport) {
      return ProviderScope(
        overrides: [
          adminFirestoreProvider.overrideWithValue(fakeDb),
          modoGpsServiceProvider.overrideWithValue(ModoGpsService(firestore: fakeDb)),
          currentUserProfileProvider.overrideWith(
            (ref) => Stream.value(_user(uid: 'adm-d', empId: empId, rol: 'ADMIN')),
          ),
          adminVehiclesProvider.overrideWith((ref) => Stream.value(const <VehicleModel>[])),
          choferesProvider.overrideWith((ref) => Stream.value(const <UserModel>[])),
          companyConfigProvider.overrideWith((ref) => Stream.value(_config(empId))),
          companyClientsProvider(empId).overrideWith((ref) => Stream.value(const <ClientTariffModel>[])),
          dispatchShiftsProvider(empId).overrideWith((ref) => Stream.value(const <ShiftModel>[])),
          dispatchTripsProvider(empId).overrideWith((ref) => Stream.value(const <TripModel>[])),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: SizedBox(
              width: viewport.width,
              height: viewport.height,
              child: const DispatchCentralView(),
            ),
          ),
        ),
      );
    }

    testWidgets('En 390×844 (<900px) muestra 3 pestañas Asignar · Mapa · Cronograma sin RenderFlex overflow', (tester) async {
      const size = Size(390, 844);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final fakeDb = FakeFirebaseFirestore();
      await tester.pumpWidget(buildDispatch(fakeDb, size));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('dispatch_mobile_tab_bar')), findsOneWidget);
      expect(find.text('Nueva Asignación de Servicio'), findsOneWidget);

      await tester.tap(find.byKey(const Key('dispatch_mobile_tab_mapa')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Monitoreo y Corredor de Ruta'), findsOneWidget);

      await tester.tap(find.byKey(const Key('dispatch_mobile_tab_cronograma')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Cronograma Diario'), findsOneWidget);
    });

    testWidgets('En 1440×900 (>=1360px) Flota y Conductores se despliega desde el botón superior', (tester) async {
      const size = Size(1440, 900);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final fakeDb = FakeFirebaseFirestore();
      await tester.pumpWidget(buildDispatch(fakeDb, size));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('dispatch_fleet_panel_toggle')), findsOneWidget);
      expect(find.text('Desplegar'), findsOneWidget);

      await tester.tap(find.byKey(const Key('dispatch_fleet_panel_toggle')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Ocultar'), findsOneWidget);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 4. MÓDULOS OPERATIVOS DE CABINA (EXCLUSIVIDAD DE ROL + .get() BAJO DEMANDA)
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4E.4 — Módulos operativos del Drawer de Cabina (ADMIN/SUPER_ADMIN)', () {
    testWidgets('CHOFER queda bloqueado en Despachar Servicio, Torre rápida y Avisos Masivos', (tester) async {
      final fakeDb = FakeFirebaseFirestore();
      final chofer = _user(uid: 'ch-only', empId: empId, rol: 'CHOFER');

      for (final screen in const [
        CabinQuickDispatchScreen(),
        CabinQuickControlTowerScreen(),
        CabinQuickAnnouncementsScreen(),
      ]) {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              adminFirestoreProvider.overrideWithValue(fakeDb),
              fleetChatRepositoryProvider.overrideWithValue(FleetChatRepository(firestore: fakeDb)),
              modoGpsServiceProvider.overrideWithValue(ModoGpsService(firestore: fakeDb)),
              currentUserProfileProvider.overrideWith((ref) => Stream.value(chofer)),
            ],
            child: MaterialApp(theme: AppTheme.lightTheme, home: screen),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Acceso restringido exclusivamente'), findsOneWidget);
      }
    });

    testWidgets('ADMIN en 390×844 despacha servicio vía .get() bajo demanda y emite aviso masivo sin overflow', (tester) async {
      const size = Size(390, 844);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final fakeDb = FakeFirebaseFirestore();
      final admin = _user(uid: 'adm-cab', empId: empId, rol: 'ADMIN', nombre: 'Jefe Flota');

      await fakeDb.collection('vehiculos').doc('${empId}_TRAC01').set({
        'idEmpresa': empId,
        'patente': 'TRAC01',
        'tipoUnidad': 'tractocamion',
        'subtipoVehiculo': 'Tractocamión',
        'estadoOperativo': 'disponible',
      });
      await fakeDb.collection('usuarios').doc('ch-1').set({
        'idEmpresa': empId,
        'nombre': 'Carlos Silva',
        'email': 'carlos@heirlog.cl',
        'rol': 'CHOFER',
        'activo': true,
        'estadoLaboral': 'activo',
      });
      await fakeDb.collection('configuraciones_empresa').doc(empId).set({
        'idEmpresa': empId,
        'porcentajeComision': 10.0,
      });

      // 1) Despachar Servicio móvil
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('scope_quick_dispatch'),
          overrides: [
            adminFirestoreProvider.overrideWithValue(fakeDb),
            currentUserProfileProvider.overrideWith((ref) => Stream.value(admin)),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const CabinQuickDispatchScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Seleccionar conductor y camión manualmente
      await tester.tap(find.byKey(const Key('quick_dispatch_driver_dd')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Carlos Silva').last);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('quick_dispatch_tractor_dd')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('TRAC01 · Tracto').last);
      await tester.pumpAndSettle();

      await tester.enterText(find.widgetWithText(TextFormField, 'Origen / Retiro'), 'Puerto Coronel');
      await tester.enterText(find.widgetWithText(TextFormField, 'Cliente / Planta *'), 'Planta Sur');
      await tester.enterText(find.widgetWithText(TextFormField, 'Destino Final *'), 'San Vicente');
      await tester.enterText(find.widgetWithText(TextFormField, 'Tarifa Flete (\$) *'), '390000');

      final docsPendingCb = find.byKey(const Key('quick_dispatch_docs_pending_cb'));
      await tester.ensureVisible(docsPendingCb);
      await tester.tap(docsPendingCb);
      await tester.pumpAndSettle();

      final submitBtn = find.byKey(const Key('quick_dispatch_submit_btn'));
      await tester.ensureVisible(submitBtn);
      await tester.pumpAndSettle();
      await tester.tap(submitBtn);
      await tester.pumpAndSettle();

      final viajesSnap = await fakeDb.collection('viajes').get();
      expect(viajesSnap.docs.length, 1);
      expect(viajesSnap.docs.first.data()['status'], 'Programado');
      expect(viajesSnap.docs.first.data()['idChofer'], 'ch-1');
      expect(viajesSnap.docs.first.data()['vehicleId'], 'TRAC01');
      expect(viajesSnap.docs.first.data()['vehicleDocId'], '${empId}_TRAC01');

      // 2) Torre de Control rápida (snapshot .get() bajo demanda, 0 timers, 0 overflow)
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('scope_quick_tower'),
          overrides: [
            adminFirestoreProvider.overrideWithValue(fakeDb),
            modoGpsServiceProvider.overrideWithValue(ModoGpsService(firestore: fakeDb)),
            currentUserProfileProvider.overrideWith((ref) => Stream.value(admin)),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const CabinQuickControlTowerScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('TRAC01'), findsOneWidget);
      expect(find.text('Programado'), findsOneWidget);

      // 3) Avisos Masivos móvil
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('scope_quick_announcements'),
          overrides: [
            adminFirestoreProvider.overrideWithValue(fakeDb),
            fleetChatRepositoryProvider.overrideWithValue(FleetChatRepository(firestore: fakeDb)),
            currentUserProfileProvider.overrideWith((ref) => Stream.value(admin)),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const CabinQuickAnnouncementsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.enterText(
        find.byKey(const Key('quick_announcement_input')),
        'Ventana Coronel cierra a las 22:00 hrs.',
      );
      await tester.tap(find.byKey(const Key('quick_announcement_send_btn')));
      await tester.pumpAndSettle();

      final msgSnap = await fakeDb.collection('empresas').doc(empId).collection('mensajes').get();
      expect(msgSnap.docs.length, 1);
      expect(msgSnap.docs.first.data()['channelType'], 'announcements');
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 5. AJUSTE LIGERO DE RAMPLAS VS. TRACTO EN MANTENIMIENTO (0 LECTURAS EXTRA)
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4E.5 — Mantenimiento diferenciado Ramplas vs. Tracto', () {
    test('TrailerMaintenanceEvaluator evalúa documentación y hereda KM en sesión sin lecturas extra', () {
      final now = DateTime(2026, 12, 25);
      final trailer = VehicleModel(
        id: '${empId}_RAMP99',
        idEmpresa: empId,
        patente: 'RAMP99',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Portacontenedor',
        rtExpirationDate: now.add(const Duration(days: 5)), // Crítico <=7d
        soapExpirationDate: now.add(const Duration(days: 60)),
        permisoExpirationDate: now.add(const Duration(days: 90)),
      );
      final coupledTrip = TripModel(
        id: 't-rampla-1',
        idEmpresa: empId,
        idChofer: 'ch-1',
        idJornada: 'j-1',
        origin: 'Coronel',
        destination: 'Chillán',
        status: 'Finalizado',
        startDate: now.subtract(const Duration(days: 2)),
        cargoType: 'completo',
        client: 'Forsac',
        mandante: 'Medlog',
        value: 350000,
        billingType: 'OS',
        comments: '',
        patenteRemolque: 'RAMP99',
        totalKm: 274.2,
      );

      final snap = TrailerMaintenanceEvaluator.evaluate(
        trailer,
        sessionTrips: [coupledTrip],
        now: now,
      );
      expect(snap.severity, TrailerInspectionSeverity.critico);
      expect(snap.statusLabel, 'Crítico ≤7d');
      expect(snap.coupledTripsInSession, 1);
      expect(snap.inheritedKmInSession, 274.2);
      expect(snap.daysSinceLastCoupledTrip, 2);
    });

    testWidgets('MantenimientoAdminView oculta odómetro y cambio de aceite en Ramplas y los mantiene en Tracto (<900px sin overflow)', (tester) async {
      const size = Size(390, 844);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final fakeDb = FakeFirebaseFirestore();
      final tracto = VehicleModel(
        id: '${empId}_ABCD12',
        idEmpresa: empId,
        patente: 'ABCD12',
        marca: 'Volvo',
        modelo: 'FH 540',
        tipoUnidad: 'tractocamion',
        currentOdometer: 150000,
        lastServiceOdometer: 145000,
        nextOilChangeKm: 160000,
      );
      final rampla = VehicleModel(
        id: '${empId}_RAMP99',
        idEmpresa: empId,
        patente: 'RAMP99',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Portacontenedor',
        tractoVinculadoPatente: 'ABCD12',
        rtExpirationDate: DateTime.now().add(const Duration(days: 45)),
        soapExpirationDate: DateTime.now().add(const Duration(days: 90)),
        permisoExpirationDate: DateTime.now().add(const Duration(days: 120)),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            adminFirestoreProvider.overrideWithValue(fakeDb),
            currentUserProfileProvider.overrideWith(
              (ref) => Stream.value(_user(uid: 'adm-m', empId: empId, rol: 'ADMIN')),
            ),
            adminVehiclesProvider.overrideWith((ref) => Stream.value([tracto, rampla])),
            adminIncidenciasProvider.overrideWith((ref) => Stream.value(const <IncidenciaModel>[])),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const Scaffold(
              body: MantenimientoAdminView(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);

      final tractoCard = find.byKey(const Key('maintenance_tractor_card_ABCD12'));
      final ramplaCard = find.byKey(const Key('maintenance_trailer_card_RAMP99'));
      expect(tractoCard, findsOneWidget);

      // Tracto conserva odómetro y cambio de aceite
      expect(
        find.descendant(of: tractoCard, matching: find.textContaining('odómetro actual')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: tractoCard, matching: find.text('Progreso hacia próximo cambio de aceite')),
        findsOneWidget,
      );

      // En 390×844 con la franja de 5 multi-contadores (Bloque 2D), la 2ª tarjeta queda bajo el pliegue: desplazar hasta hacerla visible
      final fleetListScrollable = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(ramplaCard, 200, scrollable: fleetListScrollable);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(ramplaCard, findsOneWidget);

      // Rampla oculta odómetro y cambio de aceite, mostrando inspección y documentación
      expect(
        find.descendant(of: ramplaCard, matching: find.textContaining('odómetro')),
        findsNothing,
      );
      expect(
        find.descendant(of: ramplaCard, matching: find.textContaining('aceite')),
        findsNothing,
      );
      expect(
        find.descendant(of: ramplaCard, matching: find.text('Inspección y Documentación de Rampla')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: ramplaCard, matching: find.textContaining('Rev. Técnica:')),
        findsOneWidget,
      );
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 6. GUARDIA ESTÁTICA SPARK: 24 ÍNDICES EXACTOS EN firestore.indexes.json
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4E.6 — Disciplina Spark (24 índices intactos)', () {
    test('firestore.indexes.json mantiene exactamente 24 índices compuestos', () {
      final raw = File('firestore.indexes.json').readAsStringSync();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final indexes = decoded['indexes'] as List;
      expect(indexes.length, 24);
    });
  });
}
