import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bitacora/core/router/app_router.dart';
import 'package:bitacora/core/services/app_update_service.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/features/admin/domain/models/client_tariff_model.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/services/dispatch_availability_service.dart';
import 'package:bitacora/features/admin/domain/services/modogps_service.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/admin/presentation/views/dispatch_central_view.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/features/trips/domain/models/shift_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

UserModel _buildUser({
  String uid = 'drv-1',
  String idEmpresa = 'emp-1',
  String email = 'chofer@empresa.cl',
  String nombre = 'Juan Perez',
  String rol = 'CHOFER',
  List<String>? licencias = const ['A4', 'A5'],
  Map<String, bool>? configuracionPagos = const {'bono': true, 'viatico': false},
  String? fcmToken = 'tok-1',
}) {
  return UserModel(
    uid: uid,
    idEmpresa: idEmpresa,
    email: email,
    nombre: nombre,
    rol: rol,
    rut: '15.123.456-9',
    licencias: licencias,
    sueldoBase: 650000,
    tipoContrato: 'Indefinido',
    montoViaticoLocal: 12000,
    montoViaticoLargo: 25000,
    tasaAFP: 11.44,
    tasaSalud: 7.0,
    baseImponible: 'Total',
    empresaAsumeLeyes: false,
    configuracionPagos: configuracionPagos,
    patenteAsignada: 'ABCD12',
    fcmToken: fcmToken,
    fechaVencimientoLicencia: DateTime(2027, 6, 15),
    fechaVencimientoCedula: DateTime(2028, 1, 10),
    estadoLaboral: 'activo',
    tipoComision: 'empresa',
  );
}

bool _hasCompositeIndex(
  List<dynamic> indexes,
  String collectionGroup,
  List<(String, String)> expectedFields,
) {
  for (final raw in indexes) {
    if (raw is! Map<String, dynamic>) continue;
    if (raw['collectionGroup'] != collectionGroup) continue;
    final fields = raw['fields'] as List<dynamic>? ?? const [];
    if (fields.length != expectedFields.length) continue;
    var matches = true;
    for (var i = 0; i < expectedFields.length; i++) {
      final f = fields[i] as Map<String, dynamic>;
      if (f['fieldPath'] != expectedFields[i].$1 || f['order'] != expectedFields[i].$2) {
        matches = false;
        break;
      }
    }
    if (matches) return true;
  }
  return false;
}

void main() {
  group('B01A - DispatchAvailabilityService (PRF-019)', () {
    test('tolera jornadas con fechas invertidas y fechas extremas (año 2099) sin colgarse', () {
      final driver = _buildUser(uid: 'drv-corrupt');
      final refDate = DateTime(2026, 12, 12, 10, 0);

      final invertedShift = ShiftModel(
        id: 'shift-inverted',
        idEmpresa: 'emp-1',
        idChofer: driver.uid,
        patenteCamion: 'ABCD12',
        startTime: DateTime(2026, 12, 10, 18, 0),
        endTime: DateTime(2026, 12, 5, 8, 0), // endTime < startTime
        startOdometer: 100000,
        endOdometer: 100200,
        status: 'Cerrada',
      );

      final extremeShift = ShiftModel(
        id: 'shift-2099',
        idEmpresa: 'emp-1',
        idChofer: driver.uid,
        patenteCamion: 'ABCD12',
        startTime: DateTime(2026, 12, 10, 8, 0),
        endTime: DateTime(2099, 12, 31, 23, 59), // fecha futura extrema
        startOdometer: 100200,
        endOdometer: 100500,
        status: 'Cerrada',
      );

      final ancientToExtremeShift = ShiftModel(
        id: 'shift-ancient-2099',
        idEmpresa: 'emp-1',
        idChofer: driver.uid,
        patenteCamion: 'ABCD12',
        startTime: DateTime(1990, 1, 1, 8, 0),
        endTime: DateTime(2099, 12, 31, 23, 59),
        startOdometer: 100,
        endOdometer: 200,
        status: 'Cerrada',
      );

      // Caso 1: Solo jornada invertida no aporta días continuos ni lanza excepción
      final onlyInverted = DispatchAvailabilityService.evaluateDrivers(
        drivers: [driver],
        shifts: [invertedShift],
        fechaProgramada: refDate,
        exigirArt25BisEstricto: false,
      );
      expect(onlyInverted, hasLength(1));
      expect(onlyInverted.first.diasContinuos, 0);

      // Caso 2: Jornadas invertida + extrema 2099 finalizan rápido y acotadas a <= 62 días
      final sw = Stopwatch()..start();
      final combined = DispatchAvailabilityService.evaluateDrivers(
        drivers: [driver],
        shifts: [invertedShift, extremeShift, ancientToExtremeShift],
        fechaProgramada: refDate,
        exigirArt25BisEstricto: false,
      );
      sw.stop();

      expect(combined, hasLength(1));
      expect(combined.first.diasContinuos, lessThanOrEqualTo(62));
      expect(combined.first.diasContinuos, greaterThan(0));
      expect(sw.elapsedMilliseconds, lessThan(500));
    });
  });

  group('B01A - UserModel igualdad por valor (PRF-016)', () {
    test('cumple == y hashCode por valor incluyendo List y Map con distinto orden de claves', () {
      final u1 = _buildUser(
        licencias: ['A4', 'A5'],
        configuracionPagos: {'bono': true, 'viatico': false},
      );
      final u2 = _buildUser(
        licencias: ['A4', 'A5'],
        configuracionPagos: {'viatico': false, 'bono': true},
      );

      expect(u1, equals(u2));
      expect(u1.hashCode, equals(u2.hashCode));
    });

    test('detecta diferencias en rol, idEmpresa y colecciones', () {
      final base = _buildUser();
      final diffRol = base.copyWith(rol: 'ADMIN');
      final diffEmpresa = base.copyWith(idEmpresa: 'emp-2');
      final diffLicencias = base.copyWith(licencias: ['A4']);
      final diffPagos = base.copyWith(configuracionPagos: {'bono': false, 'viatico': false});

      expect(base, isNot(equals(diffRol)));
      expect(base, isNot(equals(diffEmpresa)));
      expect(base, isNot(equals(diffLicencias)));
      expect(base, isNot(equals(diffPagos)));
    });
  });

  group('B01A - firestore.indexes.json (PRF-015)', () {
    test('es JSON válido, incluye los 5 índices nuevos, elimina huérfanos y no tiene duplicados', () {
      final file = File('firestore.indexes.json');
      expect(file.existsSync(), isTrue);

      final decoded = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final indexes = decoded['indexes'] as List<dynamic>;

      // 5 índices compuestos nuevos obligatorios
      expect(
        _hasCompositeIndex(indexes, 'invitaciones', [('idEmpresa', 'ASCENDING'), ('creadaEn', 'DESCENDING')]),
        isTrue,
      );
      expect(
        _hasCompositeIndex(indexes, 'viajes', [('idEmpresa', 'ASCENDING'), ('startDate', 'DESCENDING')]),
        isTrue,
      );
      expect(
        _hasCompositeIndex(indexes, 'jornadas', [('idEmpresa', 'ASCENDING'), ('startTime', 'DESCENDING')]),
        isTrue,
      );
      expect(
        _hasCompositeIndex(
          indexes,
          'viajes',
          [('idEmpresa', 'ASCENDING'), ('idChofer', 'ASCENDING'), ('startDate', 'DESCENDING')],
        ),
        isTrue,
      );
      expect(
        _hasCompositeIndex(
          indexes,
          'incidencias',
          [('idEmpresa', 'ASCENDING'), ('idChofer', 'ASCENDING'), ('fecha', 'DESCENDING')],
        ),
        isTrue,
      );

      // 3 índices huérfanos verificados eliminados
      expect(
        _hasCompositeIndex(indexes, 'raw_positions', [('plate', 'ASCENDING'), ('ts', 'DESCENDING')]),
        isFalse,
      );
      expect(
        _hasCompositeIndex(indexes, 'service_requests', [('status', 'ASCENDING'), ('createdAt', 'DESCENDING')]),
        isFalse,
      );
      expect(
        _hasCompositeIndex(indexes, 'liquidaciones', [('idEmpresa', 'ASCENDING'), ('fechaCreacion', 'DESCENDING')]),
        isFalse,
      );

      // 4 índices adicionales sin consumidores en lib/ eliminados
      expect(
        _hasCompositeIndex(indexes, 'trip_summaries', [('plate', 'ASCENDING'), ('start_time', 'DESCENDING')]),
        isFalse,
      );
      expect(
        _hasCompositeIndex(indexes, 'events', [('type', 'ASCENDING'), ('timestamp', 'DESCENDING')]),
        isFalse,
      );
      expect(
        _hasCompositeIndex(
          indexes,
          'events',
          [('plate', 'ASCENDING'), ('type', 'ASCENDING'), ('timestamp', 'DESCENDING')],
        ),
        isFalse,
      );
      expect(
        _hasCompositeIndex(
          indexes,
          'service_requests',
          [('idEmpresa', 'ASCENDING'), ('status', 'ASCENDING'), ('createdAt', 'DESCENDING')],
        ),
        isFalse,
      );

      // Cero duplicados exactos
      final signatures = indexes.map((raw) {
        final m = raw as Map<String, dynamic>;
        final fields = (m['fields'] as List<dynamic>)
            .map((f) => '${(f as Map<String, dynamic>)['fieldPath']}:${f['order']}')
            .join(',');
        return '${m['collectionGroup']}|${m['queryScope']}|$fields';
      }).toList();
      expect(signatures.toSet().length, equals(signatures.length));
    });
  });

  group('B01A - AppUpdateService TTL 6h y guard de diálogo (PRF-007)', () {
    setUp(() {
      AppUpdateService.resetSessionGuardsForTesting();
    });

    test('shouldSkipCheck omite dentro de 6h, permite fuera de 6h y respeta force: true', () {
      final base = DateTime(2026, 12, 12, 8, 0);
      final lastMs = base.millisecondsSinceEpoch;

      // Sin registro previo -> no omite
      expect(
        AppUpdateService.shouldSkipCheck(lastCheckEpochMs: null, now: base),
        isFalse,
      );

      // Dentro de ventana de 6h (5h 59m) -> omite
      expect(
        AppUpdateService.shouldSkipCheck(
          lastCheckEpochMs: lastMs,
          now: base.add(const Duration(hours: 5, minutes: 59)),
        ),
        isTrue,
      );

      // Exactamente a las 6h -> permite consultar de nuevo
      expect(
        AppUpdateService.shouldSkipCheck(
          lastCheckEpochMs: lastMs,
          now: base.add(const Duration(hours: 6)),
        ),
        isFalse,
      );

      // force: true ignora TTL incluso 1 minuto después
      expect(
        AppUpdateService.shouldSkipCheck(
          lastCheckEpochMs: lastMs,
          now: base.add(const Duration(minutes: 1)),
          force: true,
        ),
        isFalse,
      );
    });

    test('runGuardedDialog impide apilar diálogos en la misma sesión salvo force: true', () async {
      var openCount = 0;
      await AppUpdateService.runGuardedDialog(() async {
        openCount++;
      });
      await AppUpdateService.runGuardedDialog(() async {
        openCount++;
      });
      expect(openCount, 1);

      await AppUpdateService.runGuardedDialog(() async {
        openCount++;
      }, force: true);
      expect(openCount, 2);
    });
  });

  group('B01A - ModoGpsService caché TTL 2h + caché negativo (PRF-008)', () {
    test('cachea el host en memoria por 2h y aplica caché negativo si secrets/modogps no existe', () async {
      final fakeDb = FakeFirebaseFirestore();
      var currentTime = DateTime(2026, 12, 12, 10, 0);
      final service = ModoGpsService(firestore: fakeDb, now: () => currentTime);

      // 1) Sin documento secrets/modogps -> caché negativo con fallback por 2h
      final firstHost = await service.resolveHostForTesting();
      expect(firstHost, 'https://hst-api.wialon.com');

      // 2) Se crea el documento 30 min después, pero sigue en caché negativo
      await fakeDb.collection('secrets').doc('modogps').set({'host': 'https://custom.wialon.test'});
      currentTime = currentTime.add(const Duration(minutes: 30));
      expect(await service.resolveHostForTesting(), 'https://hst-api.wialon.com');

      // 3) Al expirar el TTL de 2h, refresca desde Firestore
      currentTime = currentTime.add(const Duration(hours: 2));
      expect(await service.resolveHostForTesting(), 'https://custom.wialon.test');

      // 4) Un cambio inmediato antes de 2h sigue usando el host cacheado
      await fakeDb.collection('secrets').doc('modogps').set({'host': 'https://next.wialon.test'});
      currentTime = currentTime.add(const Duration(hours: 1));
      expect(await service.resolveHostForTesting(), 'https://custom.wialon.test');
    });
  });

  group('B01A - appRouterProvider estabilidad de instancia (PRF-016)', () {
    test('mantiene la misma instancia de GoRouter cuando cambia fcmToken en el perfil', () async {
      final profileController = StreamController<UserModel?>();
      addTearDown(profileController.close);

      final container = ProviderContainer(
        overrides: [
          authStateProvider.overrideWith((ref) => Stream<User?>.value(null)),
          currentUserProfileProvider.overrideWith((ref) => profileController.stream),
        ],
      );
      addTearDown(container.dispose);

      final router1 = container.read(appRouterProvider);
      final user1 = _buildUser(fcmToken: 'tok-1');
      profileController.add(user1);
      await Future<void>.delayed(Duration.zero);

      profileController.add(user1.copyWith(fcmToken: 'tok-2', nombre: 'Nombre Editado'));
      await Future<void>.delayed(Duration.zero);

      final router2 = container.read(appRouterProvider);
      expect(identical(router1, router2), isTrue);
    });
  });

  group('B01A - DispatchCentralView layout < 1180px y < 820px (PRF-019)', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    Widget buildHarness(double width) {
      final adminUser = _buildUser(uid: 'adm-1', rol: 'ADMIN', nombre: 'Admin Test');
      final fakeDb = FakeFirebaseFirestore();
      return ProviderScope(
        overrides: [
          modoGpsServiceProvider.overrideWithValue(ModoGpsService(firestore: fakeDb)),
          currentUserProfileProvider.overrideWith((ref) => Stream.value(adminUser)),
          adminVehiclesProvider.overrideWith((ref) => Stream.value(const <VehicleModel>[])),
          choferesProvider.overrideWith((ref) => Stream.value(const <UserModel>[])),
          companyConfigProvider.overrideWith((ref) => Stream.value(CompanyConfigModel(idEmpresa: 'emp-1'))),
          companyClientsProvider('emp-1').overrideWith((ref) => Stream.value(const <ClientTariffModel>[])),
          dispatchShiftsProvider('emp-1').overrideWith((ref) => Stream.value(const <ShiftModel>[])),
          dispatchTripsProvider('emp-1').overrideWith((ref) => Stream.value(const <TripModel>[])),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: SizedBox(
              width: width,
              height: 800,
              child: const DispatchCentralView(),
            ),
          ),
        ),
      );
    }

    testWidgets('renderiza sin Vertical viewport unbounded height ni overflow a 900px', (tester) async {
      tester.view.physicalSize = const Size(900, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(buildHarness(900));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Nueva Asignación de Servicio'), findsOneWidget);
      final centerListView = tester.widget<ListView>(
        find.ancestor(
          of: find.text('Nueva Asignación de Servicio'),
          matching: find.byType(ListView),
        ).first,
      );
      expect(centerListView.shrinkWrap, isTrue);
    });

    testWidgets('renderiza sin Vertical viewport unbounded height ni overflow a 700px', (tester) async {
      tester.view.physicalSize = const Size(700, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(buildHarness(700));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Nueva Asignación de Servicio'), findsOneWidget);
      final centerListView = tester.widget<ListView>(
        find.ancestor(
          of: find.text('Nueva Asignación de Servicio'),
          matching: find.byType(ListView),
        ).first,
      );
      expect(centerListView.shrinkWrap, isTrue);
    });

    testWidgets('conserva intacto el layout de 3 columnas >= 1180px sin shrinkWrap', (tester) async {
      tester.view.physicalSize = const Size(1600, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(buildHarness(1600));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Nueva Asignación de Servicio'), findsOneWidget);
      final centerListView = tester.widget<ListView>(
        find.ancestor(
          of: find.text('Nueva Asignación de Servicio'),
          matching: find.byType(ListView),
        ).first,
      );
      expect(centerListView.shrinkWrap, isFalse);
    });
  });
}

