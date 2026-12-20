import 'dart:async';
import 'dart:convert';

import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/core/utils/route_live_monitor.dart';
import 'package:bitacora/core/services/silent_navigator_service.dart';
import 'package:bitacora/features/admin/domain/services/modogps_service.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/features/driver/presentation/screens/driver_dashboard_screen.dart';
import 'package:bitacora/features/trips/data/repositories/trip_repository.dart';
import 'package:bitacora/features/trips/domain/models/shift_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/presentation/providers/trip_provider.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Tema Claro / Oscuro / Sistema (Persistencia y Tokens)', () {
    test('ThemeModeNotifier persiste light, dark y system en SharedPreferences', () async {
      final notifier = ThemeModeNotifier();
      addTearDown(notifier.dispose);

      expect(notifier.value, ThemeMode.dark);

      await notifier.setMode(ThemeMode.light);
      expect(notifier.value, ThemeMode.light);
      var prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('heirlog_theme_mode'), 'light');

      await notifier.setMode(ThemeMode.system);
      expect(notifier.value, ThemeMode.system);
      prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('heirlog_theme_mode'), 'system');

      // Recarga desde preferencia persistida en un nuevo notificador
      final reloaded = ThemeModeNotifier();
      addTearDown(reloaded.dispose);
      await reloaded.load();
      expect(reloaded.value, ThemeMode.system);
    });

    test('HeirlogColors y MaterialApp themes definen paleta clara y oscura completas', () {
      final lightExt = AppTheme.lightTheme.extension<HeirlogColors>();
      final darkExt = AppTheme.darkTheme.extension<HeirlogColors>();

      expect(lightExt, isNotNull);
      expect(darkExt, isNotNull);
      expect(lightExt!.scaffoldBg, const Color(0xFFF4F6F8));
      expect(lightExt.cardBg, const Color(0xFFFFFFFF));
      expect(lightExt.border, const Color(0xFFE2E8F0));
      expect(lightExt.textPrimary, const Color(0xFF0F172A));
      expect(lightExt.textSecondary, const Color(0xFF475569));
      expect(lightExt.accent, const Color(0xFFD97706));
      expect(lightExt.success, const Color(0xFF059669));

      expect(AppTheme.lightTheme.scaffoldBackgroundColor, const Color(0xFFF4F6F8));
      expect(AppTheme.lightTheme.bottomSheetTheme.backgroundColor, const Color(0xFFFFFFFF));
      expect(AppTheme.lightTheme.dialogTheme.backgroundColor, const Color(0xFFFFFFFF));
      expect(AppTheme.darkTheme.scaffoldBackgroundColor, AppColors.background);
    });
  });

  group('ModoGPS — Diagnóstico sin congelamiento en Sincronizando', () {
    test('lee token desde configuraciones_empresa/{idEmpresa} y emite estado connected', () async {
      final db = FakeFirebaseFirestore();
      await db.collection('configuraciones_empresa').doc('emp-cabina').set({
        'modogps_token': 'valid-wialon-token',
      });

      final nowEpoch = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final client = MockClient((req) async {
        final svc = req.url.queryParameters['svc'];
        if (svc == 'token/login') {
          return http.Response(jsonEncode({'eid': 'sid-cabina'}), 200);
        }
        if (svc == 'core/search_items') {
          final params = req.url.queryParameters['params'] ?? '';
          if (params.contains('avl_resource')) {
            return http.Response(jsonEncode({'items': []}), 200);
          }
          return http.Response(
            jsonEncode({
              'items': [
                {
                  'id': 42,
                  'nm': 'JH-BZ-64 Tracto',
                  'netconn': 1,
                  'pos': {
                    'y': -36.8201,
                    'x': -73.0444,
                    's': 68,
                    't': nowEpoch,
                    'c': 180,
                    'sc': 12,
                  },
                  'lmsg': {
                    't': nowEpoch,
                    'p': {'pwr_ext': 24.4},
                  },
                },
              ],
            }),
            200,
          );
        }
        return http.Response(jsonEncode({}), 200);
      });

      final service = ModoGpsService(firestore: db, httpClient: client);
      addTearDown(service.dispose);

      final emissions = <SingleVehicleGpsState>[];
      final sub = service
          .vehicleStatusStream(
            plate: 'JH-BZ-64',
            idEmpresa: 'emp-cabina',
            interval: const Duration(seconds: 30),
          )
          .listen(emissions.add);
      addTearDown(sub.cancel);

      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(emissions.length, greaterThanOrEqualTo(2));
      expect(emissions.first.status, GpsTelemetryStatus.syncing);
      expect(emissions.last.status, GpsTelemetryStatus.connected);
      expect(emissions.last.unit, isNotNull);
      expect(emissions.last.unit!.speed, closeTo(68.0, 0.1));
    });

    test('emite ModoGPS inactivo si la empresa no tiene token configurado', () async {
      final db = FakeFirebaseFirestore();
      final client = MockClient((_) async => http.Response('{}', 200));
      final service = ModoGpsService(firestore: db, httpClient: client);
      addTearDown(service.dispose);

      final emissions = <SingleVehicleGpsState>[];
      final sub = service
          .vehicleStatusStream(
            plate: 'JH-BZ-64',
            idEmpresa: 'emp-sin-token',
            interval: const Duration(seconds: 30),
          )
          .listen(emissions.add);
      addTearDown(sub.cancel);

      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(emissions.last.status, GpsTelemetryStatus.inactive);
      expect(emissions.last.message, contains('ModoGPS inactivo'));
    });

    test('emite Sin señal ModoGPS si falla la conexión o la patente no existe en flota', () async {
      final db = FakeFirebaseFirestore();
      await db.collection('configuraciones_empresa').doc('emp-offline').set({
        'modogps_token': 'token-ok',
      });

      final client = MockClient((req) async {
        final svc = req.url.queryParameters['svc'];
        if (svc == 'token/login') {
          return http.Response(jsonEncode({'eid': 'sid-1'}), 200);
        }
        return http.Response(jsonEncode({'items': []}), 200);
      });

      final service = ModoGpsService(firestore: db, httpClient: client);
      addTearDown(service.dispose);

      final emissions = <SingleVehicleGpsState>[];
      final sub = service
          .vehicleStatusStream(
            plate: 'XX-YY-99',
            idEmpresa: 'emp-offline',
            interval: const Duration(seconds: 30),
          )
          .listen(emissions.add);
      addTearDown(sub.cancel);

      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(emissions.last.status, GpsTelemetryStatus.noSignal);
      expect(emissions.last.message, contains('Sin señal ModoGPS'));
    });

    test('aisla modogps_host por tenant en configuraciones_empresa / config_empresas sin leer secrets/modogps', () async {
      final db = FakeFirebaseFirestore();
      await db.collection('secrets').doc('modogps').set({
        'host': 'https://global-secret.wialon.test',
      });
      await db.collection('config_empresas').doc('emp-legacy-host').set({
        'modogps_host': 'https://legacy-tenant.wialon.test/',
      });

      final service = ModoGpsService(firestore: db);
      addTearDown(service.dispose);

      // 1. saveToken persiste modogps_host normalizado en configuraciones_empresa/{idEmpresa}
      await service.saveToken(
        'abcdef1234567890',
        idEmpresa: 'emp-host',
        host: 'http://gps.empresa.cl/',
      );
      final saved =
          (await db.collection('configuraciones_empresa').doc('emp-host').get()).data()!;
      expect(saved['modogps_token'], 'abcdef1234567890');
      expect(saved['modogps_host'], 'https://gps.empresa.cl');

      // 2. Resuelve host desde configuraciones_empresa sin tocar secrets/modogps
      expect(
        await service.resolveHostForTesting(idEmpresa: 'emp-host'),
        'https://gps.empresa.cl',
      );

      // 3. Fallback legacy a config_empresas/{idEmpresa}
      expect(
        await service.resolveHostForTesting(idEmpresa: 'emp-legacy-host'),
        'https://legacy-tenant.wialon.test',
      );

      // 4. Tenant sin host configurado usa default sin caer en secrets/modogps
      expect(
        await service.resolveHostForTesting(idEmpresa: 'emp-sin-host'),
        'https://hst-api.wialon.com',
      );
    });
  });

  group('DriverDashboardScreen — Tarjeta Unificada, Temas y Cero Overflow Multipantalla', () {
    final testUser = UserModel(
      uid: 'chofer-1',
      email: 'chofer@heirlog.cl',
      nombre: 'Carlos Mendoza',
      rol: 'CHOFER',
      idEmpresa: 'emp-1',
      patenteAsignada: 'JH-BZ-64',
    );

    final testShift = ShiftModel(
      id: 'JOR-1',
      idEmpresa: 'emp-1',
      idChofer: 'chofer-1',
      patenteCamion: 'JH-BZ-64',
      startTime: DateTime(2026, 12, 19, 7, 30),
      startOdometer: 150000,
      status: 'Activa',
    );

    final activeExportTrip = TripModel(
      id: 'TRIP-ACTIVE',
      idEmpresa: 'emp-1',
      idChofer: 'chofer-1',
      idJornada: 'JOR-1',
      vehicleId: 'JH-BZ-64',
      patenteRemolque: 'JA-45-88',
      origin: 'Base Coronel Sur',
      client: 'CMPC Celulosa Santa Fe Planta Norte',
      mandante: 'CMPC',
      destination: 'Puerto Coronel Terminal Marítimo',
      cargoType: 'Contenedor 40 HC',
      billingType: 'Flete',
      value: 280000,
      comments: '',
      status: 'En Ruta',
      hitoActual: 'En Faena (Carga / Retiro)',
      origenRegistro: 'web_despacho',
      tipoOperacion: 'exportacion',
      startDate: DateTime(2026, 12, 19, 8, 0),
    );

    final scheduledNextTrip = TripModel(
      id: 'TRIP-NEXT',
      idEmpresa: 'emp-1',
      idChofer: 'chofer-1',
      idJornada: '',
      origin: 'Puerto Lirquén',
      client: 'Arauco Horcones',
      mandante: 'Arauco',
      destination: 'Base Talcahuano',
      cargoType: 'Contenedor 40',
      billingType: 'Flete',
      value: 220000,
      comments: '',
      status: 'Programado',
      origenRegistro: 'web_despacho',
      tipoOperacion: 'importacion',
      startDate: DateTime(2026, 12, 19, 14, 0),
      fechaProgramada: DateTime(2026, 12, 19, 14, 0),
    );

    final completedTrip = TripModel(
      id: 'TRIP-DONE',
      idEmpresa: 'emp-1',
      idChofer: 'chofer-1',
      idJornada: 'JOR-1',
      origin: 'Base Coronel',
      client: 'Masisa',
      mandante: 'Masisa',
      destination: 'San Vicente',
      cargoType: 'Carga Suelta',
      billingType: 'Flete',
      value: 150000,
      comments: '',
      status: 'Completado',
      totalKm: 42.5,
      startDate: DateTime(2026, 12, 19, 6, 0),
      endDate: DateTime(2026, 12, 19, 7, 15),
    );

    final liveGpsState = SingleVehicleGpsState(
      status: GpsTelemetryStatus.connected,
      unit: GpsUnit(
        id: 'u1',
        plate: 'JH-BZ-64',
        driverName: 'Carlos Mendoza',
        position: const LatLng(-36.82, -73.04),
        speed: 68.0,
        status: 'online',
        lastUpdate: DateTime.now(),
        isIgnitionOn: true,
      ),
    );

    Future<void> pumpDashboard(
      WidgetTester tester, {
      required Size viewport,
      required double textScale,
      required ThemeMode themeMode,
    }) async {
      tester.view.physicalSize = viewport;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeDb = FakeFirebaseFirestore();
      final fakeRepo = TripRepository(firestore: fakeDb, currentUser: testUser);

      final overflowErrors = <FlutterErrorDetails>[];
      final originalOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        if (details.exceptionAsString().contains('RenderFlex overflowed')) {
          overflowErrors.add(details);
        } else {
          originalOnError?.call(details);
        }
      };

      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              currentUserProfileProvider.overrideWith((_) => Stream.value(testUser)),
              tripRepositoryProvider.overrideWithValue(fakeRepo),
              activeShiftProvider.overrideWith((_) => Stream.value(testShift)),
              activeTripsProvider.overrideWith((_) => Stream.value([activeExportTrip])),
              currentShiftTripsProvider.overrideWith(
                (_) => Stream.value([activeExportTrip, completedTrip]),
              ),
              scheduledTripsProvider.overrideWith((_) => Stream.value([scheduledNextTrip])),
              vehiclesProvider.overrideWith((_) => Stream.value(const <VehicleModel>[])),
              currentVehicleProvider.overrideWith((_) => const AsyncValue<VehicleModel?>.data(null)),
              cabinSyncStatusProvider.overrideWith((_) => Stream.value(const CabinSyncSnapshot())),
              singleVehicleGpsStatusProvider('JH-BZ-64').overrideWith(
                (_) => Stream.value(liveGpsState),
              ),
              routeMonitorStreamProvider('JH-BZ-64').overrideWith(
                (_) => Stream.value(RouteMonitorState()),
              ),
              silentNavigatorObserverProvider('JH-BZ-64').overrideWith((_) {}),
            ],
            child: MaterialApp(
              theme: AppTheme.lightTheme,
              darkTheme: AppTheme.darkTheme,
              themeMode: themeMode,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(textScale),
                ),
                child: child!,
              ),
              home: const DriverDashboardScreen(),
            ),
          ),
        );

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
      } finally {
        FlutterError.onError = originalOnError;
      }

      expect(
        overflowErrors,
        isEmpty,
        reason: 'RenderFlex overflow en $viewport ($themeMode, scale $textScale): ${overflowErrors.map((e) => e.exceptionAsString()).join('\n')}',
      );

      // Verifica elementos clave de la tarjeta unificada, botón directo TERMINAR VIAJE y Modo Foco
      expect(find.text('EN JORNADA'), findsOneWidget);
      expect(find.text('DESPACHO CENTRAL'), findsOneWidget);
      expect(find.textContaining('En tránsito · 68 km/h'), findsOneWidget);
      expect(find.textContaining('Requisito: Ingresar Contenedor ISO'), findsOneWidget);
      expect(find.text('TERMINAR VIAJE'), findsOneWidget);
      expect(find.byIcon(Icons.more_horiz_rounded), findsNothing);
      expect(find.text('Navegar'), findsOneWidget);
      expect(find.text('Contenedor / Guía'), findsOneWidget);
      expect(find.text('Gastos / Más'), findsOneWidget);

      // Desplaza hacia abajo para verificar secciones en Modo Foco incluso en 360x640 @ 1.2x
      final listFinder = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('PRÓXIMO SERVICIO'),
        220,
        scrollable: listFinder,
        maxScrolls: 15,
      );
      expect(find.text('PRÓXIMO SERVICIO'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Completados hoy (1)'),
        220,
        scrollable: listFinder,
        maxScrolls: 15,
      );
      expect(find.text('Completados hoy (1)'), findsOneWidget);

      // Regresa arriba para abrir modal "Selecciona el Tipo de Movimiento" y verificar 0 overflow
      await tester.scrollUntilVisible(
        find.text('Nuevo Movimiento'),
        -260,
        scrollable: listFinder,
        maxScrolls: 15,
      );
      await tester.tap(find.text('Nuevo Movimiento'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Selecciona el Tipo de Movimiento'), findsOneWidget);
      expect(find.text('Traslado a Mantenimiento'), findsOneWidget);

      // Cierra el modal para evitar tickers abiertos al finalizar
      Navigator.of(tester.element(find.text('Selecciona el Tipo de Movimiento'))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
    }

    testWidgets('Tema Claro en viewport angosto 360x640 con textScale 1.2x (0 overflows)', (tester) async {
      await pumpDashboard(
        tester,
        viewport: const Size(360, 640),
        textScale: 1.2,
        themeMode: ThemeMode.light,
      );
    });

    testWidgets('Tema Oscuro en viewport estándar 412x915 (0 overflows)', (tester) async {
      await pumpDashboard(
        tester,
        viewport: const Size(412, 915),
        textScale: 1.0,
        themeMode: ThemeMode.dark,
      );
    });

    testWidgets('Traslado a Mantenimiento oculta T2 y Contenedor/Guía y muestra TERMINAR VIAJE directo', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final maintenanceTrip = TripModel(
        id: 'TRIP-MANT',
        idEmpresa: 'emp-1',
        idChofer: 'chofer-1',
        idJornada: 'JOR-1',
        vehicleId: 'JH-BZ-64',
        origin: 'Base Coronel',
        client: 'Taller Volvo',
        mandante: 'Interno',
        destination: 'Taller Volvo Talcahuano',
        cargoType: 'Sin Carga',
        billingType: 'Flete',
        value: 0,
        comments: '',
        status: 'En Ruta',
        tipoMovimiento: 'traslado_mantenimiento',
        startDate: DateTime(2026, 12, 19, 9, 0),
      );

      final fakeDb = FakeFirebaseFirestore();
      final fakeRepo = TripRepository(firestore: fakeDb, currentUser: testUser);

      final overflowErrors = <FlutterErrorDetails>[];
      final originalOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        if (details.exceptionAsString().contains('RenderFlex overflowed')) {
          overflowErrors.add(details);
        } else {
          originalOnError?.call(details);
        }
      };

      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              currentUserProfileProvider.overrideWith((_) => Stream.value(testUser)),
              tripRepositoryProvider.overrideWithValue(fakeRepo),
              activeShiftProvider.overrideWith((_) => Stream.value(testShift)),
              activeTripsProvider.overrideWith((_) => Stream.value([maintenanceTrip])),
              currentShiftTripsProvider.overrideWith((_) => Stream.value([maintenanceTrip])),
              scheduledTripsProvider.overrideWith((_) => Stream.value(const <TripModel>[])),
              vehiclesProvider.overrideWith((_) => Stream.value(const <VehicleModel>[])),
              currentVehicleProvider.overrideWith((_) => const AsyncValue<VehicleModel?>.data(null)),
              cabinSyncStatusProvider.overrideWith((_) => Stream.value(const CabinSyncSnapshot())),
              singleVehicleGpsStatusProvider('JH-BZ-64').overrideWith((_) => Stream.value(liveGpsState)),
              routeMonitorStreamProvider('JH-BZ-64').overrideWith((_) => Stream.value(RouteMonitorState())),
              silentNavigatorObserverProvider('JH-BZ-64').overrideWith((_) {}),
            ],
            child: MaterialApp(
              theme: AppTheme.lightTheme,
              darkTheme: AppTheme.darkTheme,
              themeMode: ThemeMode.light,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.2)),
                child: child!,
              ),
              home: const DriverDashboardScreen(),
            ),
          ),
        );

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
      } finally {
        FlutterError.onError = originalOnError;
      }

      expect(
        overflowErrors,
        isEmpty,
        reason: overflowErrors.map((e) => e.exceptionAsString()).join('\n'),
      );
      expect(find.text('SIN GANANCIA · TALLER'), findsOneWidget);
      expect(find.text('TERMINAR VIAJE'), findsOneWidget);
      expect(find.text('Navegar'), findsOneWidget);
      expect(find.text('Gastos / Más'), findsOneWidget);
      expect(find.text('Contenedor / Guía'), findsNothing);
      expect(find.textContaining('T2:'), findsNothing);
      expect(find.text('Faena'), findsNothing);
      expect(find.text('Faena / Carga'), findsNothing);
    });
  });
}

