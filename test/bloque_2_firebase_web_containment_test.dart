import 'dart:async';
import 'dart:convert';

import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/models/cotizacion_model.dart';
import 'package:bitacora/features/admin/domain/models/liquidacion_model.dart';
import 'package:bitacora/features/admin/domain/services/modogps_service.dart';
import 'package:bitacora/features/admin/domain/services/web_idle_detector.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/admin/presentation/providers/cotizador_provider.dart';
import 'package:bitacora/features/admin/presentation/widgets/control_tower_view.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/shift_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/domain/models/viatico_model.dart';
import 'package:bitacora/main.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_async/fake_async.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class _SettingsCapturingFirestore extends FakeFirebaseFirestore {
  Settings? appliedSettings;
  final bool failMultiTab;
  int setAttempts = 0;

  _SettingsCapturingFirestore({this.failMultiTab = false});

  @override
  set settings(Settings settings) {
    setAttempts++;
    if (failMultiTab && settings.webPersistentTabManager != null) {
      throw UnsupportedError('Multi-tab not supported in mock browser');
    }
    appliedSettings = settings;
  }
}

class _CountingHttpClient extends http.BaseClient {
  int requestCount = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requestCount++;
    final svc = request.url.queryParameters['svc'];
    final body = svc == 'token/login'
        ? jsonEncode({'eid': 'sid-mock'})
        : jsonEncode({'items': []});
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(body)),
      200,
    );
  }
}

UserModel _adminUser(String empId) => UserModel(
      uid: 'adm-1',
      idEmpresa: empId,
      email: 'admin@heirlog.cl',
      nombre: 'Admin Web',
      rol: 'ADMIN',
      estadoLaboral: 'activo',
      activo: true,
    );

VehicleModel _sampleVehicle(String empId, String id, String plate) => VehicleModel(
      id: id,
      idEmpresa: empId,
      patente: plate,
      marca: 'Volvo',
      modelo: 'FH500',
      anio: 2024,
      tipoUnidad: 'tractocamion',
      currentOdometer: 100000,
    );

TripModel _sampleTrip(String empId, String id, DateTime startDate, {double value = 500000}) =>
    TripModel(
      id: id,
      idEmpresa: empId,
      idChofer: 'drv-1',
      idJornada: 'J-1',
      origin: 'Coronel',
      destination: 'Santiago',
      client: 'Cliente Demo',
      cargoType: 'completo',
      value: value,
      tarifaFlete: value,
      billingType: 'OS',
      mandante: 'Cliente Demo',
      comments: '',
      status: 'Finalizado',
      startDate: startDate,
      vehicleId: 'ABCD12',
      totalKm: 500,
    );

ExpenseModel _sampleExpense(String empId, String id, DateTime date, {double amount = 100000}) =>
    ExpenseModel(
      id: id,
      idEmpresa: empId,
      idChofer: 'drv-1',
      idJornada: 'J-1',
      amount: amount,
      type: 'Combustible',
      litros: 80,
      date: date,
      description: 'Carga demo',
      status: 'Pagado',
      vehicleId: 'VEH-1',
      destinoCombustible: 'CAMION',
      isFullTank: true,
    );

ViaticoModel _sampleViatico(String empId, String id, DateTime createdAt, {String estado = 'pendiente'}) =>
    ViaticoModel(
      id: id,
      idEmpresa: empId,
      idChofer: 'drv-1',
      fechaInicio: createdAt,
      fechaFin: createdAt,
      estado: estado,
      creadoEn: createdAt,
      montoTotal: 25000,
    );

Future<void> _flush() async {
  await Future<void>.delayed(const Duration(milliseconds: 30));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const empId = 'emp-bloque2';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Bloque 2.1 — IndexedDB multi-pestaña en main.dart', () {
    test('en Web habilita WebPersistentMultipleTabManager y caché 100 MB', () {
      final db = _SettingsCapturingFirestore();
      final ok = configureFirestoreOfflinePersistence(
        firestore: db,
        isWebOverride: true,
      );
      expect(ok, isTrue);
      expect(db.setAttempts, equals(1));
      expect(db.appliedSettings?.persistenceEnabled, isTrue);
      expect(db.appliedSettings?.cacheSizeBytes, equals(kFirestoreOfflineCacheBytes));
      expect(
        db.appliedSettings?.webPersistentTabManager,
        isA<WebPersistentMultipleTabManager>(),
      );
    });

    test('en móvil mantiene webPersistentTabManager en null sin romper APK/iOS', () {
      final db = _SettingsCapturingFirestore();
      final ok = configureFirestoreOfflinePersistence(
        firestore: db,
        isWebOverride: false,
      );
      expect(ok, isTrue);
      expect(db.setAttempts, equals(1));
      expect(db.appliedSettings?.persistenceEnabled, isTrue);
      expect(db.appliedSettings?.cacheSizeBytes, equals(kFirestoreOfflineCacheBytes));
      expect(db.appliedSettings?.webPersistentTabManager, isNull);
    });

    test('degrada de forma segura si multi-tab falla en Web o sobre FakeFirebaseFirestore', () {
      final fallbackDb = _SettingsCapturingFirestore(failMultiTab: true);
      final okFallback = configureFirestoreOfflinePersistence(
        firestore: fallbackDb,
        isWebOverride: true,
      );
      expect(okFallback, isTrue);
      expect(fallbackDb.setAttempts, equals(2));
      expect(fallbackDb.appliedSettings?.persistenceEnabled, isTrue);
      expect(fallbackDb.appliedSettings?.webPersistentTabManager, isNull);

      final plainFake = FakeFirebaseFirestore();
      expect(
        configureFirestoreOfflinePersistence(firestore: plainFake, isWebOverride: true),
        isFalse,
      );
    });
  });

  group('Bloque 2.2 — Conteo exacto de listeners y deduplicación en AdminSessionStore', () {
    late FakeFirebaseFirestore db;
    late DateTime currentMonth;
    late DateTime now;

    setUp(() async {
      db = FakeFirebaseFirestore();
      now = DateTime.now();
      currentMonth = DateTime(now.year, now.month, 1);

      await db.collection('configuraciones_empresa').doc(empId).set(
            CompanyConfigModel(idEmpresa: empId).toMap(),
          );
      await db.collection('vehiculos').doc('VEH-1').set(
            _sampleVehicle(empId, 'VEH-1', 'ABCD12').toMap(),
          );
      await db.collection('viajes').doc('T-1').set(
            _sampleTrip(empId, 'T-1', DateTime(now.year, now.month, 5)).toMap(),
          );
      await db.collection('gastos').doc('E-1').set(
            _sampleExpense(empId, 'E-1', DateTime(now.year, now.month, 6)).toMap(),
          );
      await db.collection('viaticos').doc('V-1').set(
            _sampleViatico(empId, 'V-1', DateTime(now.year, now.month, 7), estado: 'pendiente').toMap(),
          );
      await db.collection('viaticos').doc('V-2').set(
            _sampleViatico(empId, 'V-2', DateTime(now.year, now.month, 4), estado: 'pagado').toMap(),
          );
      await db.collection('jornadas').doc('J-1').set(
            ShiftModel(
              id: 'J-1',
              idEmpresa: empId,
              idChofer: 'drv-1',
              patenteCamion: 'ABCD12',
              startTime: DateTime(now.year, now.month, 5, 8, 0),
              startOdometer: 100000,
              status: 'Cerrada',
            ).toMap(),
          );
      await db.collection('liquidaciones').doc('L-1').set(
            LiquidacionModel(
              id: 'L-1',
              idEmpresa: empId,
              montoTotal: 500000,
              viajesCount: 1,
              estado: 'pendiente',
              fechaCreacion: DateTime(now.year, now.month, 8),
              tripIds: const ['T-1'],
            ).toMap(),
          );
      await db.collection('cotizaciones').doc('C-1').set(
            CotizacionModel(
              id: 'C-1',
              numeroCotizacion: 'COT-001',
              idEmpresa: empId,
              origen: 'Coronel',
              destino: 'Santiago',
              clienteNombre: 'Cliente Demo',
              clienteRut: '76.123.456-7',
              clienteContacto: 'contacto@demo.cl',
              vehicleId: 'VEH-1',
              vehiclePatente: 'ABCD12',
              idChofer: 'drv-1',
              nombreChofer: 'Chofer Demo',
              kmPosicionamiento: 10,
              kmRuta: 500,
              tarifaPropuesta: 600000,
              precioDieselNeto: 950,
              peajes: 35000,
              viaticoManual: 20000,
              diasViaje: 1,
              margenObjetivo: 20,
              kmTotal: 510,
              litrosConsumidos: 204,
              combustibleNeto: 193800,
              combustibleBruto: 230622,
              comision: 60000,
              mantenimiento: 25000,
              costoFijoChofer: 30000,
              creditoIvaCombustible: 36822,
              recuperacionLey19764: 15000,
              ivaDebito: 114000,
              costoTotalReal: 420000,
              margenNetoReal: 180000,
              margenPorcentaje: 30,
              cpk: 823,
              tarifaMinimaSugerida: 525000,
              estado: 'borrador',
              creadoPor: 'adm-1',
              createdAt: DateTime(now.year, now.month, 3),
            ).toMap(),
          );
      await db
          .collection('empresas')
          .doc(empId)
          .collection('mensajes')
          .doc('M-1')
          .set({
        'companyId': empId,
        'channelType': 'announcements',
        'senderId': 'adm-1',
        'senderName': 'Admin Web',
        'senderRole': 'ADMIN',
        'content': 'Aviso de prueba',
        'type': 'broadcast',
        'isUrgent': false,
        'createdAt': Timestamp.fromDate(DateTime(now.year, now.month, 2)),
      });
    });

    ProviderContainer buildContainer({bool idleEnabled = false}) {
      return ProviderContainer(
        overrides: [
          adminFirestoreProvider.overrideWithValue(db),
          currentUserProfileProvider.overrideWith((_) => Stream.value(_adminUser(empId))),
          webIdleEnabledProvider.overrideWithValue(idleEnabled),
        ],
      );
    }

    test('Dashboard y vistas históricas/contables operan con 0 listeners .snapshots() y reutilizan caché', () async {
      final container = buildContainer();
      addTearDown(container.dispose);

      // Esperar resolución inicial de perfil
      final profileSub = container.listen(currentUserProfileProvider, (_, _) {});
      addTearDown(profileSub.close);
      await _flush();
      final store = container.read(adminSessionStoreProvider);
      container.read(selectedMonthProvider.notifier).setMonth(currentMonth);

      // Suscribir todos los providers de Dashboard + vistas históricas/contables
      final subs = [
        container.listen(monthlyTripsProvider, (_, _) {}),
        container.listen(monthlyExpensesProvider, (_, _) {}),
        container.listen(recentFuelExpensesProvider, (_, _) {}),
        container.listen(monthlyShiftsProvider, (_, _) {}),
        container.listen(adminVehiclesProvider, (_, _) {}),
        container.listen(choferesProvider, (_, _) {}),
        container.listen(companyConfigProvider, (_, _) {}),
        container.listen(cierresMensualesProvider, (_, _) {}),
        container.listen(pendingViaticosCountProvider, (_, _) {}),
        container.listen(adminViaticosProvider, (_, _) {}),
        container.listen(monthlyLiquidacionesProvider, (_, _) {}),
        container.listen(cotizacionesProvider, (_, _) {}),
        container.listen(adminAnnouncementsProvider, (_, _) {}),
      ];
      await _flush();

      // 0 listeners .snapshots() activos fuera de Despacho Central / Torre de Control
      expect(store.activeFirestoreSnapshotListeners, equals(0));
      expect(container.read(monthlyTripsProvider).value?.length, equals(1));
      expect(container.read(monthlyExpensesProvider).value?.length, equals(1));
      expect(container.read(recentFuelExpensesProvider).value?.length, equals(1));
      expect(container.read(adminViaticosProvider).value?.length, equals(2));
      expect(container.read(pendingViaticosCountProvider).value, equals(1));
      expect(container.read(monthlyLiquidacionesProvider).value?.length, equals(1));
      expect(container.read(cotizacionesProvider).value?.length, equals(1));
      expect(container.read(adminAnnouncementsProvider).value?.length, equals(1));

      // Cancelar y volver a suscribir (simula cambiar de pestaña y regresar)
      final queriesAfterFirstLoad = store.totalGetQueriesExecuted;
      for (final s in subs) {
        s.close();
      }
      await _flush();

      final revisitSubs = [
        container.listen(monthlyTripsProvider, (_, _) {}),
        container.listen(monthlyExpensesProvider, (_, _) {}),
        container.listen(recentFuelExpensesProvider, (_, _) {}),
        container.listen(monthlyShiftsProvider, (_, _) {}),
        container.listen(adminViaticosProvider, (_, _) {}),
        container.listen(pendingViaticosCountProvider, (_, _) {}),
        container.listen(monthlyLiquidacionesProvider, (_, _) {}),
        container.listen(cotizacionesProvider, (_, _) {}),
        container.listen(adminAnnouncementsProvider, (_, _) {}),
      ];
      await _flush();

      expect(store.activeFirestoreSnapshotListeners, equals(0));
      // 0 consultas .get() adicionales al re-entrar a vistas ya cacheadas en la misma sesión
      expect(store.totalGetQueriesExecuted, equals(queriesAfterFirstLoad));

      for (final s in revisitSubs) {
        s.close();
      }
    });

    test('Despacho Central abre exactamente 3 listeners, Torre de Control 1 y vistas contables 0', () async {
      final container = buildContainer();
      addTearDown(container.dispose);

      final profileSub = container.listen(currentUserProfileProvider, (_, _) {});
      addTearDown(profileSub.close);
      await _flush();
      final store = container.read(adminSessionStoreProvider);

      // 1) Dashboard (Tab 0) -> 0 listeners
      final vehSub = container.listen(adminVehiclesProvider, (_, _) {});
      await _flush();
      expect(store.activeFirestoreSnapshotListeners, equals(0));

      // 2) Despacho Central (Tab 1) -> exactamente 3 listeners (vehiculos, dispatchShifts, dispatchTrips)
      container.read(activeAdminTabIndexProvider.notifier).setTab(kAdminTabDispatchCentral);
      final dispatchShiftSub = container.listen(dispatchShiftsProvider(empId), (_, _) {});
      final dispatchTripSub = container.listen(dispatchTripsProvider(empId), (_, _) {});
      await _flush();
      expect(store.activeFirestoreSnapshotListeners, equals(3));

      // 3) Torre de Control (Tab 2) -> cierra dispatchShifts y dispatchTrips; queda 1 listener (vehiculos)
      dispatchShiftSub.close();
      dispatchTripSub.close();
      container.read(activeAdminTabIndexProvider.notifier).setTab(kAdminTabControlTower);
      await _flush();
      expect(store.activeFirestoreSnapshotListeners, equals(1));

      // 4) Liquidaciones (Tab 11) -> 0 listeners
      container.read(activeAdminTabIndexProvider.notifier).setTab(11);
      await _flush();
      expect(store.activeFirestoreSnapshotListeners, equals(0));

      vehSub.close();
    });

    test('mutación vía AdminRepository actualiza providers .get() sin abrir .snapshots()', () async {
      final container = buildContainer();
      addTearDown(container.dispose);

      final profileSub = container.listen(currentUserProfileProvider, (_, _) {});
      addTearDown(profileSub.close);
      await _flush();
      final store = container.read(adminSessionStoreProvider);
      container.read(selectedMonthProvider.notifier).setMonth(currentMonth);

      final tripSub = container.listen(monthlyTripsProvider, (_, _) {});
      await _flush();
      expect(container.read(monthlyTripsProvider).value?.length, equals(1));
      expect(store.activeFirestoreSnapshotListeners, equals(0));

      await container.read(adminRepositoryProvider).saveTrip(
            _sampleTrip(empId, '', DateTime(now.year, now.month, 10), value: 750000),
          );
      await _flush();

      expect(container.read(monthlyTripsProvider).value?.length, equals(2));
      expect(store.activeFirestoreSnapshotListeners, equals(0));
      tripSub.close();
    });
  });

  group('Bloque 2.3 — Web Idle Timeout y resincronización limpia', () {
    test('visibilityState == hidden pausa inmediatamente los 3 listeners y al volver resincroniza incrementalmente', () async {
      final db = FakeFirebaseFirestore();
      final now = DateTime.now();
      var fakeClock = now;

      await db.collection('vehiculos').doc('VEH-1').set(
            _sampleVehicle(empId, 'VEH-1', 'ABCD12').toMap(),
          );
      await db.collection('viajes').doc('T-1').set(
            _sampleTrip(empId, 'T-1', DateTime(now.year, now.month, 5)).toMap(),
          );
      await db.collection('jornadas').doc('J-1').set(
            ShiftModel(
              id: 'J-1',
              idEmpresa: empId,
              idChofer: 'drv-1',
              patenteCamion: 'ABCD12',
              startTime: DateTime(now.year, now.month, 5, 8, 0),
              startOdometer: 100000,
              status: 'Cerrada',
            ).toMap(),
          );

      final container = ProviderContainer(
        overrides: [
          adminFirestoreProvider.overrideWithValue(db),
          currentUserProfileProvider.overrideWith((_) => Stream.value(_adminUser(empId))),
          webIdleEnabledProvider.overrideWithValue(true),
          webIdleNowProvider.overrideWithValue(() => fakeClock),
        ],
      );
      addTearDown(container.dispose);

      final profileSub = container.listen(currentUserProfileProvider, (_, _) {});
      addTearDown(profileSub.close);
      await _flush();
      final store = container.read(adminSessionStoreProvider);
      container.read(selectedMonthProvider.notifier).setMonth(DateTime(now.year, now.month, 1));
      container.read(activeAdminTabIndexProvider.notifier).setTab(kAdminTabDispatchCentral);

      final subs = [
        container.listen(adminVehiclesProvider, (_, _) {}),
        container.listen(dispatchShiftsProvider(empId), (_, _) {}),
        container.listen(dispatchTripsProvider(empId), (_, _) {}),
        container.listen(monthlyTripsProvider, (_, _) {}),
      ];
      await _flush();

      expect(store.activeFirestoreSnapshotListeners, equals(3));
      expect(container.read(monthlyTripsProvider).value?.length, equals(1));

      // Pestaña oculta -> pausa inmediata, 0 listeners, conserva caché en memoria
      container.read(webIdleMonitorProvider.notifier).handleVisibilityChanged(true);
      await _flush();
      expect(container.read(isWebIdlePausedProvider), isTrue);
      expect(store.activeFirestoreSnapshotListeners, equals(0));
      expect(container.read(monthlyTripsProvider).value?.length, equals(1));

      // Cambio externo en servidor mientras la pestaña estaba oculta (sin escribir por bus local)
      await db.collection('viajes').doc('T-EXT').set(
            _sampleTrip(empId, 'T-EXT', DateTime(now.year, now.month, 12)).toMap(),
          );

      // Vuelve visible después de 2 minutos -> reactiva listeners y resincroniza slice activo
      fakeClock = fakeClock.add(const Duration(minutes: 2));
      container.read(webIdleMonitorProvider.notifier).handleVisibilityChanged(false);
      await _flush();

      expect(container.read(isWebIdlePausedProvider), isFalse);
      expect(store.activeFirestoreSnapshotListeners, equals(3));
      expect(container.read(monthlyTripsProvider).value?.length, equals(2));

      for (final s in subs) {
        s.close();
      }
    });

    test('inactividad de 15 minutos pausa listeners y detiene polling HTTP de ModoGPS; actividad reactiva', () {
      fakeAsync((async) {
        final db = FakeFirebaseFirestore();
        db.collection('config_empresas').doc(empId).set({
          'modogps_token': 'token-demo',
        });
        async.flushMicrotasks();

        final httpClient = _CountingHttpClient();
        final gpsService = ModoGpsService(firestore: db, httpClient: httpClient);

        final container = ProviderContainer(
          overrides: [
            adminFirestoreProvider.overrideWithValue(db),
            modoGpsServiceProvider.overrideWithValue(gpsService),
            currentUserProfileProvider.overrideWith((_) => Stream.value(_adminUser(empId))),
            webIdleEnabledProvider.overrideWithValue(true),
            webIdleInactivityDurationProvider.overrideWithValue(const Duration(minutes: 15)),
            webIdleNowProvider.overrideWithValue(() => async.getClock(DateTime(2026, 12, 23, 12, 0)).now()),
          ],
        );
        addTearDown(() {
          container.dispose();
          gpsService.dispose();
        });

        container.listen(currentUserProfileProvider, (_, _) {});
        async.flushMicrotasks();
        final store = container.read(adminSessionStoreProvider);
        container.read(activeAdminTabIndexProvider.notifier).setTab(kAdminTabControlTower);

        final vehSub = container.listen(adminVehiclesProvider, (_, _) {});
        final fleetSub = container.listen(fleetStreamProvider, (_, _) {});
        async.elapse(const Duration(milliseconds: 50));

        expect(store.activeFirestoreSnapshotListeners, equals(1));
        expect(container.read(isWebIdlePausedProvider), isFalse);

        // A los 14m 59s sigue activo
        async.elapse(const Duration(minutes: 14, seconds: 58));
        expect(container.read(isWebIdlePausedProvider), isFalse);
        expect(store.activeFirestoreSnapshotListeners, equals(1));

        // Al cumplirse 15m 00s entra en pausa y baja listeners a 0
        async.elapse(const Duration(seconds: 5));
        expect(container.read(isWebIdlePausedProvider), isTrue);
        expect(container.read(webIdleMonitorProvider).isIdleTimeout, isTrue);
        expect(store.activeFirestoreSnapshotListeners, equals(0));

        final requestsAtPause = httpClient.requestCount;
        async.elapse(const Duration(minutes: 2));
        expect(httpClient.requestCount, equals(requestsAtPause));

        // Actividad del usuario reactiva listeners y limpia idle timeout
        container.read(webIdleMonitorProvider.notifier).recordUserActivity(force: true);
        async.elapse(const Duration(milliseconds: 50));
        expect(container.read(isWebIdlePausedProvider), isFalse);
        expect(store.activeFirestoreSnapshotListeners, equals(1));

        vehSub.close();
        fleetSub.close();
      });
    });

    test('WebIdleController en modo móvil (enabled: false) no pausa ni crea timers', () {
      fakeAsync((async) {
        final ctrl = WebIdleController(
          enabled: false,
          inactivityTimeout: const Duration(minutes: 15),
          onStateChanged: (_) {},
        );
        ctrl.start(attachDomListeners: false, initialHiddenOverride: true);
        expect(ctrl.state.isPaused, isFalse);
        expect(async.pendingTimers, isEmpty);

        ctrl.handleVisibilityChanged(true);
        async.elapse(const Duration(hours: 1));
        expect(ctrl.state.isPaused, isFalse);
        ctrl.dispose();
      });
    });
  });
}

