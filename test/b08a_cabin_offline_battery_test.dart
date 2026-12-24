import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bitacora/core/services/location_service.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/driver/domain/services/cabin_routing_service.dart';
import 'package:bitacora/features/driver/domain/services/cabin_voice_service.dart';
import 'package:bitacora/features/driver/domain/services/route_intelligence_service.dart';
import 'package:bitacora/features/trips/data/repositories/trip_repository.dart';
import 'package:bitacora/features/trips/domain/models/shift_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_milestone.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/presentation/providers/trip_draft_provider.dart';
import 'package:bitacora/main.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_async/fake_async.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SettingsCapturingFakeFirestore extends FakeFirebaseFirestore {
  Settings? appliedSettings;

  @override
  set settings(Settings value) {
    appliedSettings = value;
  }

  @override
  Settings get settings => appliedSettings ?? const Settings();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const empId = 'emp-b08a';
  const driverUid = 'chofer-b08a';

  UserModel makeDriver({String uid = driverUid, String empresa = empId}) => UserModel(
        uid: uid,
        idEmpresa: empresa,
        email: '$uid@test.cl',
        nombre: 'Conductor B08A',
        rol: 'CHOFER',
      );

  TripModel makeTrip({
    String id = 'T-PROG-B08A',
    String status = 'Programado',
    String idEmpresa = empId,
    String idChofer = driverUid,
    String idJornada = '',
    DateTime? startDate,
    DateTime? endDate,
    double? totalKm,
    String destination = 'PUERTO CORONEL',
    List<String> participantesUids = const [],
    List<Map<String, dynamic>>? tramos,
    String? hitoActual,
  }) {
    return TripModel(
      id: id,
      idEmpresa: idEmpresa,
      idChofer: idChofer,
      idJornada: idJornada,
      origin: 'BASE CONCEPCION',
      destination: destination,
      status: status,
      startDate: startDate ?? DateTime(2026, 12, 10, 8, 0),
      endDate: endDate,
      cargoType: 'completo',
      client: 'PLANTA CLIENTE A',
      mandante: 'MANDANTE A',
      value: 180000,
      billingType: 'OS',
      totalKm: totalKm,
      vehicleId: 'JH-BZ-64',
      comments: '',
      hitoActual: hitoActual ?? TripMilestone.asignado.persistedValue,
      participantesUids: participantesUids,
      tramos: tramos,
    );
  }

  ShiftModel makeShift({
    String id = 'JOR-B08A-1',
    String patente = 'JH-BZ-64',
    int startOdometer = 125000,
  }) {
    return ShiftModel(
      id: id,
      idEmpresa: empId,
      idChofer: driverUid,
      patenteCamion: patente,
      startTime: DateTime(2026, 12, 16, 7, 30),
      startOdometer: startOdometer,
      status: 'Activa',
    );
  }

  VehicleModel makeVehicle({
    required String id,
    required String patente,
    String tipoUnidad = 'MOTORIZADO',
    double currentOdometer = 120000,
  }) {
    return VehicleModel(
      id: id,
      idEmpresa: empId,
      patente: patente,
      marca: 'Volvo',
      modelo: 'FH16',
      anio: 2024,
      tipoUnidad: tipoUnidad,
      currentOdometer: currentOdometer,
    );
  }

  group('B08A Paso 3 — iniciarViajeProgramado transaccional (hallazgo #1 de B07B)', () {
    test(
      'activa viaje Programado escribiendo startDate ISO-8601 local, TripMilestone.enRutaOrigen, participantesUids y tramos[0] == en_ruta',
      () async {
        SharedPreferences.setMockInitialValues({});
        final db = FakeFirebaseFirestore();
        final repo = TripRepository(firestore: db, currentUser: makeDriver());
        await db.collection('vehiculos').doc('V-TRACTO-OK').set(
          makeVehicle(id: 'V-TRACTO-OK', patente: 'JH-BZ-64').toMap(),
        );

        final trip = makeTrip(
          id: 'T-PROG-OK',
          status: 'Programado',
          participantesUids: const [],
          tramos: [
            {'id': 'tramo_1', 'tipo': 'posicionamiento_vacio', 'destino': 'PLANTA CLIENTE A', 'estado': 'pendiente'},
            {'id': 'tramo_2', 'tipo': 'cargado', 'destino': 'PUERTO CORONEL', 'estado': 'pendiente'},
          ],
        );
        await db.collection('viajes').doc(trip.id).set(trip.toMap());

        await repo.iniciarViajeProgramado(
          tripId: trip.id,
          idJornada: 'JOR-ACTIVA',
          vehicleId: 'jh-bz-64',
          patenteRemolque: 'rm-12-34',
        );

        final doc = (await db.collection('viajes').doc(trip.id).get()).data()!;
        expect(doc['status'], equals('En Ruta'));
        expect(doc['idJornada'], equals('JOR-ACTIVA'));
        expect(doc['hitoActual'], equals(TripMilestone.enRutaOrigen.persistedValue));
        expect(doc['startDate'], isA<String>());
        expect((doc['startDate'] as String).endsWith('Z'), isFalse);
        expect(DateTime.tryParse(doc['startDate'] as String), isNotNull);
        expect(doc['startedAtServer'], isA<Timestamp>());
        expect(doc['vehicleId'], equals('JH-BZ-64'));
        expect(doc['patenteRemolque'], equals('RM-12-34'));

        final participantes = List<String>.from(doc['participantesUids'] as List);
        expect(participantes, equals([driverUid]));

        final tramos = (doc['tramos'] as List).cast<Map<String, dynamic>>();
        expect(tramos.length, equals(2));
        expect(tramos[0]['estado'], equals('en_ruta'));
        expect(tramos[0]['horaInicio'], isA<String>());
        expect(tramos[1]['estado'], equals('pendiente'));
      },
    );

    test(
      'crea jornada y ocupa tracto/rampla atómicamente en la misma transacción cuando recibe shiftToCreate',
      () async {
        SharedPreferences.setMockInitialValues({});
        final db = FakeFirebaseFirestore();
        final repo = TripRepository(firestore: db, currentUser: makeDriver());

        final tractor = makeVehicle(id: 'V-TRACTO', patente: 'JH-BZ-64', currentOdometer: 120000);
        final trailer = makeVehicle(
          id: 'V-RAMPLA',
          patente: 'RM-99-11',
          tipoUnidad: 'REMOLQUE',
          currentOdometer: 0,
        );
        await db.collection('vehiculos').doc(tractor.id).set(tractor.toMap());
        await db.collection('vehiculos').doc(trailer.id).set(trailer.toMap());

        final trip = makeTrip(
          id: 'T-PROG-ATOMIC',
          status: 'Programado',
          tramos: [
            {'id': 'tramo_1', 'tipo': 'posicionamiento_vacio', 'destino': 'PLANTA CLIENTE A', 'estado': 'pendiente'},
          ],
        );
        await db.collection('viajes').doc(trip.id).set(trip.toMap());

        final shift = makeShift(id: 'JOR-ATOMIC-1', patente: 'JH-BZ-64', startOdometer: 125500);
        await repo.iniciarViajeProgramado(
          tripId: trip.id,
          idJornada: shift.id,
          vehicleId: 'JH-BZ-64',
          patenteRemolque: 'RM-99-11',
          shiftToCreate: shift,
          driverName: 'Conductor B08A',
          trailerPlate: 'RM-99-11',
        );

        final shiftSnap = await db.collection('jornadas').doc(shift.id).get();
        expect(shiftSnap.exists, isTrue);
        expect(shiftSnap.data()!['status'], equals('Activa'));

        final tractorDoc = (await db.collection('vehiculos').doc(tractor.id).get()).data()!;
        expect(tractorDoc['currentOdometer'], equals(125500.0));
        expect(tractorDoc['ocupadoPorUid'], equals(driverUid));
        expect(tractorDoc['jornadaActivaId'], equals(shift.id));

        final trailerDoc = (await db.collection('vehiculos').doc(trailer.id).get()).data()!;
        expect(trailerDoc['ocupadoPorUid'], equals(driverUid));
        expect(trailerDoc['jornadaActivaId'], equals(shift.id));

        final tripDoc = (await db.collection('viajes').doc(trip.id).get()).data()!;
        expect(tripDoc['status'], equals('En Ruta'));
        expect(tripDoc['idJornada'], equals(shift.id));
      },
    );

    test(
      'aborta con StateError si el viaje ya fue Cancelado sin mutar viaje, sin crear jornada huérfana ni bloquear vehículo',
      () async {
        SharedPreferences.setMockInitialValues({});
        final db = FakeFirebaseFirestore();
        final repo = TripRepository(firestore: db, currentUser: makeDriver());

        final tractor = makeVehicle(id: 'V-TRACTO', patente: 'JH-BZ-64', currentOdometer: 120000);
        await db.collection('vehiculos').doc(tractor.id).set(tractor.toMap());

        final cancelledTrip = makeTrip(
          id: 'T-CANCELLED',
          status: 'Cancelado',
          hitoActual: TripMilestone.cancelado.persistedValue,
        );
        await db.collection('viajes').doc(cancelledTrip.id).set(cancelledTrip.toMap());

        final orphanCandidateShift = makeShift(id: 'JOR-NO-ORPHAN-1', startOdometer: 126000);

        await expectLater(
          repo.iniciarViajeProgramado(
            tripId: cancelledTrip.id,
            idJornada: orphanCandidateShift.id,
            vehicleId: 'JH-BZ-64',
            shiftToCreate: orphanCandidateShift,
          ),
          throwsA(isA<StateError>()),
        );

        final tripDoc = (await db.collection('viajes').doc(cancelledTrip.id).get()).data()!;
        expect(tripDoc['status'], equals('Cancelado'));
        expect(tripDoc['idJornada'], isEmpty);

        final shiftSnap = await db.collection('jornadas').doc(orphanCandidateShift.id).get();
        expect(shiftSnap.exists, isFalse, reason: 'No debe quedar ninguna jornada huérfana');

        final tractorDoc = (await db.collection('vehiculos').doc(tractor.id).get()).data()!;
        expect(tractorDoc['ocupadoPorUid'], isNull);
        expect(tractorDoc['jornadaActivaId'], isNull);
        expect(tractorDoc['currentOdometer'], equals(120000.0));
      },
    );

    test(
      'aborta con StateError si el viaje ya fue activado desde Web (status == En Ruta) sin sobrescribir ni crear jornada huérfana',
      () async {
        SharedPreferences.setMockInitialValues({});
        final db = FakeFirebaseFirestore();
        final repo = TripRepository(firestore: db, currentUser: makeDriver());

        final originalStart = DateTime(2026, 12, 16, 6, 15);
        final webActiveTrip = makeTrip(
          id: 'T-WEB-ACTIVE',
          status: 'En Ruta',
          idJornada: 'WEB_ADMIN',
          startDate: originalStart,
          hitoActual: TripMilestone.enFaenaCarga.persistedValue,
          participantesUids: [driverUid],
        );
        await db.collection('viajes').doc(webActiveTrip.id).set(webActiveTrip.toMap());

        final orphanShift = makeShift(id: 'JOR-NO-ORPHAN-2');

        await expectLater(
          repo.iniciarViajeProgramado(
            tripId: webActiveTrip.id,
            idJornada: orphanShift.id,
            vehicleId: 'JH-BZ-64',
            shiftToCreate: orphanShift,
          ),
          throwsA(isA<StateError>()),
        );

        final tripDoc = (await db.collection('viajes').doc(webActiveTrip.id).get()).data()!;
        expect(tripDoc['idJornada'], equals('WEB_ADMIN'));
        expect(tripDoc['hitoActual'], equals(TripMilestone.enFaenaCarga.persistedValue));
        expect(tripDoc['startDate'], equals(TripModel.serializeStartDate(originalStart)));

        final shiftSnap = await db.collection('jornadas').doc(orphanShift.id).get();
        expect(shiftSnap.exists, isFalse);
      },
    );

    test('aborta con StateError si el viaje pertenece a otra empresa', () async {
      SharedPreferences.setMockInitialValues({});
      final db = FakeFirebaseFirestore();
      final repo = TripRepository(firestore: db, currentUser: makeDriver(empresa: empId));

      final otherTenantTrip = makeTrip(
        id: 'T-OTRA-EMP',
        status: 'Programado',
        idEmpresa: 'emp-otra',
      );
      await db.collection('viajes').doc(otherTenantTrip.id).set(otherTenantTrip.toMap());

      await expectLater(
        repo.iniciarViajeProgramado(
          tripId: otherTenantTrip.id,
          idJornada: 'JOR-1',
        ),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('B08A Paso 2 — Consultas chofer sin Source.server, persistencia offline y borradores debounced (PRF-025, PRF-026)', () {
    test('getTripsByDateRange (viáticos) lee registros locales/cacheados sin forzar Source.server', () async {
      SharedPreferences.setMockInitialValues({});
      final db = FakeFirebaseFirestore();
      final repo = TripRepository(firestore: db, currentUser: makeDriver());

      final realizedInRange = makeTrip(
        id: 'T-FIN-1',
        status: 'Finalizado',
        startDate: DateTime(2026, 12, 10, 9, 0),
        endDate: DateTime(2026, 12, 10, 12, 0),
        totalKm: 140,
      );
      final cancelledInRange = makeTrip(
        id: 'T-CANC-1',
        status: 'Cancelado',
        startDate: DateTime(2026, 12, 11, 9, 0),
      );
      final outOfRange = makeTrip(
        id: 'T-FIN-OUT',
        status: 'Finalizado',
        startDate: DateTime(2026, 11, 28, 9, 0),
      );

      await db.collection('viajes').doc(realizedInRange.id).set(realizedInRange.toMap());
      await db.collection('viajes').doc(cancelledInRange.id).set(cancelledInRange.toMap());
      await db.collection('viajes').doc(outOfRange.id).set(outOfRange.toMap());

      final results = await repo.getTripsByDateRange(
        DateTime(2026, 12, 1),
        DateTime(2026, 12, 15),
      );

      expect(results.map((t) => t.id).toList(), equals(['T-FIN-1']));

      // Verificación estática de contrato: trip_repository.dart no debe forzar Source.server en ninguna consulta
      final repoSource = File('lib/features/trips/data/repositories/trip_repository.dart').readAsStringSync();
      expect(repoSource.contains('Source.server)'), isFalse);
      expect(repoSource.contains('source: Source.server,'), isFalse);
    });

    test('configureFirestoreOfflinePersistence configura 100 MB sin lanzar error', () {
      final capturingDb = _SettingsCapturingFakeFirestore();
      final configured = configureFirestoreOfflinePersistence(firestore: capturingDb);
      expect(configured, isTrue);
      expect(kFirestoreOfflineCacheBytes, equals(100 * 1024 * 1024));
      expect(capturingDb.appliedSettings?.persistenceEnabled, isTrue);
      expect(capturingDb.appliedSettings?.cacheSizeBytes, equals(100 * 1024 * 1024));

      // En instancias sin setter de settings (FakeFirebaseFirestore / multi-tab Web), degrada sin lanzar
      final plainFakeDb = FakeFirebaseFirestore();
      expect(
        () => configureFirestoreOfflinePersistence(firestore: plainFakeDb),
        returnsNormally,
      );
      expect(configureFirestoreOfflinePersistence(firestore: plainFakeDb), isFalse);
    });

    test('TripDraftNotifier aplica debounce de 500 ms y se recupera limpiamente de JSON corrupto (PRF-026)', () async {
      // 1) JSON corrupto en disco no lanza excepción y se limpia
      SharedPreferences.setMockInitialValues({
        TripDraftNotifier.storageKey: '{corrupto_sin_cerrar',
      });
      final containerCorrupt = ProviderContainer();
      addTearDown(containerCorrupt.dispose);
      final initialState = containerCorrupt.read(tripDraftProvider);
      expect(initialState.origin, isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final prefsAfterCorrupt = await SharedPreferences.getInstance();
      expect(prefsAfterCorrupt.getString(TripDraftNotifier.storageKey), isNull);

      // 2) Debounce 500 ms: múltiples ediciones rápidas consolidan en 1 sola escritura tras 500 ms
      SharedPreferences.setMockInitialValues({});
      fakeAsync((async) {
        final container = ProviderContainer();
        final notifier = container.read(tripDraftProvider.notifier);

        notifier.updateDraft(TripDraft(origin: 'C'));
        notifier.updateDraft(TripDraft(origin: 'CO'));
        notifier.updateDraft(TripDraft(origin: 'CONCEPCION', destination: 'PUERTO SVTI'));

        // Estado en RAM es inmediato
        expect(container.read(tripDraftProvider).origin, equals('CONCEPCION'));

        // Antes de 500 ms aún no se persiste a disco
        async.elapse(const Duration(milliseconds: 300));
        SharedPreferences.getInstance().then((prefs) {
          expect(prefs.getString(TripDraftNotifier.storageKey), isNull);
        });
        async.flushMicrotasks();

        // Tras superar 500 ms se persiste el último valor consolidado
        async.elapse(const Duration(milliseconds: 250));
        async.flushMicrotasks();
        SharedPreferences.getInstance().then((prefs) {
          final saved = prefs.getString(TripDraftNotifier.storageKey);
          expect(saved, isNotNull);
          final decoded = jsonDecode(saved!) as Map<String, dynamic>;
          expect(decoded['origin'], equals('CONCEPCION'));
          expect(decoded['destination'], equals('PUERTO SVTI'));
        });
        async.flushMicrotasks();

        container.dispose();
      });
    });

    test('CabinSyncSnapshot refleja correctamente modo caché offline y escrituras pendientes', () {
      const synced = CabinSyncSnapshot();
      expect(synced.showIndicator, isFalse);
      expect(synced.hasPendingSync, isFalse);

      const cacheOnly = CabinSyncSnapshot(isFromCache: true, hasPendingWrites: false);
      expect(cacheOnly.showIndicator, isTrue);
      expect(cacheOnly.hasPendingSync, isFalse);

      const pending = CabinSyncSnapshot(isFromCache: true, hasPendingWrites: true);
      expect(pending.showIndicator, isTrue);
      expect(pending.hasPendingSync, isTrue);
    });
  });

  group('B08A Paso 1 — Batería 12 h, perfil GPS balanceado y TelemetryPointsBuffer (PRF-001, PRF-002, PRF-003, PRF-026)', () {
    test('configuración GPS de fallback y background cumple ahorro de batería 12 h (sin bestForNavigation ni distanceFilter: 0 ni wakeLock)', () {
      const fallback = LocationService.fallbackLocationSettings;
      expect(fallback.accuracy, isNot(equals(LocationAccuracy.bestForNavigation)));
      expect(fallback.accuracy, equals(LocationAccuracy.high));
      expect(fallback.distanceFilter, greaterThanOrEqualTo(25));

      final bgAndroid = LocationService.buildBackgroundAndroidSettings();
      expect(bgAndroid.accuracy, isNot(equals(LocationAccuracy.bestForNavigation)));
      expect(bgAndroid.distanceFilter, greaterThanOrEqualTo(25));
      expect(bgAndroid.intervalDuration, greaterThanOrEqualTo(const Duration(seconds: 10)));
      expect(
        bgAndroid.foregroundNotificationConfig,
        isNull,
        reason: 'No debe abrir un 2° Foreground Service ni enableWakeLock: true (PRF-001)',
      );
    });

    test('GpsBatteryPowerPolicy pausa GNSS tras 5 min detenido (< 3 km/h) y limita notificaciones/disco', () {
      final policy = GpsBatteryPowerPolicy();
      final t0 = DateTime(2026, 12, 16, 10, 0, 0);

      // Sin viaje y sin navegador abierto -> pausa inmediata
      expect(
        policy.evaluateShouldPause(
          speedMps: 0.0,
          movedMeters: 0.0,
          now: t0,
          isTracking: false,
          isCabinForeground: false,
        ),
        isTrue,
      );

      // En viaje y detenido: a los 4 min sigue activo; a los 5 min pausa GNSS
      expect(
        policy.evaluateShouldPause(
          speedMps: 0.2,
          movedMeters: 2.0,
          now: t0,
          isTracking: true,
          isCabinForeground: false,
        ),
        isFalse,
      );
      expect(
        policy.evaluateShouldPause(
          speedMps: 0.2,
          movedMeters: 1.0,
          now: t0.add(const Duration(minutes: 4, seconds: 59)),
          isTracking: true,
          isCabinForeground: false,
        ),
        isFalse,
      );
      expect(
        policy.evaluateShouldPause(
          speedMps: 0.0,
          movedMeters: 0.0,
          now: t0.add(const Duration(minutes: 5)),
          isTracking: true,
          isCabinForeground: false,
        ),
        isTrue,
      );
      expect(policy.isPausedForStationary, isTrue);

      // En primer plano de CabinNavigator jamás pausa por estacionario
      expect(
        policy.evaluateShouldPause(
          speedMps: 0.0,
          movedMeters: 0.0,
          now: t0.add(const Duration(minutes: 6)),
          isTracking: true,
          isCabinForeground: true,
        ),
        isFalse,
      );

      // Throttle de notificaciones (30 s o 500 m)
      expect(policy.shouldUpdateNotification(now: t0, distanceKm: 1.0), isTrue);
      expect(policy.shouldUpdateNotification(now: t0.add(const Duration(seconds: 10)), distanceKm: 1.1), isFalse);
      expect(policy.shouldUpdateNotification(now: t0.add(const Duration(seconds: 31)), distanceKm: 1.1), isTrue);
      expect(policy.shouldUpdateNotification(now: t0.add(const Duration(seconds: 35)), distanceKm: 1.7), isTrue);
    });

    test('TelemetryPointsBuffer apaga el 100% de escrituras a viajes/{id}/puntos cuando usaGpsSatelital == true (PRF-003)', () async {
      final db = FakeFirebaseFirestore();
      final buffer = TelemetryPointsBuffer(usaGpsSatelital: true);

      final added = buffer.recordPoint(
        lat: -36.8270,
        lng: -73.0498,
        speed: 18.0,
        accuracy: 8.0,
        capturedAt: DateTime(2026, 12, 16, 10, 0),
      );
      expect(added, isFalse);
      expect(buffer.pendingCount, equals(0));

      final flushed = await buffer.flush(
        firestore: db,
        tripId: 'T-SAT-1',
        idEmpresa: empId,
        forcePartial: true,
      );
      expect(flushed, equals(0));

      final snap = await db.collection('viajes').doc('T-SAT-1').collection('puntos').get();
      expect(snap.docs, isEmpty);
    });

    test(
      'TelemetryPointsBuffer (usaGpsSatelital: false) preserva timestamps individuales distintos por punto y hace flush parcial (< 25 pts) al detener',
      () async {
        final db = FakeFirebaseFirestore();
        final buffer = TelemetryPointsBuffer(
          usaGpsSatelital: false,
          minDistanceMeters: 500.0,
          maxPointsPerDoc: 25,
        );

        final ts1 = DateTime(2026, 12, 16, 10, 0, 0);
        final ts2 = DateTime(2026, 12, 16, 10, 2, 30);
        final ts3 = DateTime(2026, 12, 16, 10, 5, 45);

        // 3 puntos separados ~1,1 km cada uno (superan 500 m) con timestamps distintos
        expect(buffer.recordPoint(lat: -36.8000, lng: -73.0500, speed: 15.0, accuracy: 6.0, capturedAt: ts1), isTrue);
        // Punto a ~10 m del primero: debe filtrarse (< 500 m)
        expect(buffer.recordPoint(lat: -36.8001, lng: -73.0500, speed: 15.0, accuracy: 6.0, capturedAt: ts1.add(const Duration(seconds: 5))), isFalse);
        expect(buffer.recordPoint(lat: -36.8100, lng: -73.0500, speed: 17.5, accuracy: 5.5, capturedAt: ts2), isTrue);
        expect(buffer.recordPoint(lat: -36.8200, lng: -73.0500, speed: 20.0, accuracy: 7.0, capturedAt: ts3), isTrue);

        expect(buffer.pendingCount, equals(3));
        expect(buffer.shouldAutoFlush, isFalse);

        // Respaldo JSON en disco (PRF-026)
        final backupJson = buffer.encodeBackupJson();
        final restored = TelemetryPointsBuffer(usaGpsSatelital: false);
        restored.restoreBackupJson(backupJson);
        expect(restored.pendingCount, equals(3));

        // Sin forcePartial no sube todavía (3 < 25)
        final skipped = await buffer.flush(firestore: db, tripId: 'T-MOBILE-1', idEmpresa: empId, forcePartial: false);
        expect(skipped, equals(0));
        expect(buffer.pendingCount, equals(3));

        // Flush forzado al detener servicio (1..24 puntos pendientes)
        final flushedCount = await buffer.flush(
          firestore: db,
          tripId: 'T-MOBILE-1',
          idEmpresa: empId,
          forcePartial: true,
        );
        expect(flushedCount, equals(3));
        expect(buffer.pendingCount, equals(0));

        final snap = await db.collection('viajes').doc('T-MOBILE-1').collection('puntos').get();
        // Empaquetado: 3 puntos en 1 solo documento Firestore (ahorro de escrituras Spark)
        expect(snap.docs.length, equals(1));
        final doc = snap.docs.first.data();
        expect(doc['idEmpresa'], equals(empId));
        expect(doc['count'], equals(3));
        expect(doc['uploadedAt'], isA<Timestamp>());

        final pts = (doc['points'] as List).cast<Map<String, dynamic>>();
        expect(pts.length, equals(3));
        expect(pts[0]['capturedAt'], equals(ts1.toIso8601String()));
        expect(pts[1]['capturedAt'], equals(ts2.toIso8601String()));
        expect(pts[2]['capturedAt'], equals(ts3.toIso8601String()));
        expect(
          {pts[0]['capturedAt'], pts[1]['capturedAt'], pts[2]['capturedAt']}.length,
          equals(3),
          reason: 'Cada punto debe conservar su propio timestamp real sin colapsar a un único serverTimestamp()',
        );
      },
    );
  });

  group('B08A Paso 2 & 4 — Resiliencia offline de cabina, backoff HTTP, rate-limit Nominatim, TTS singleton e inteligencia de ruta', () {
    test(
      'CabinRoutingService sirve ruta vial desde caché persistente ante SocketException/timeout y degrada sin lanzar excepción si no hay caché',
      () async {
        SharedPreferences.setMockInitialValues({});
        CabinRoutingService.clearCacheForTesting();
        final db = FakeFirebaseFirestore();

        const origin = LatLng(-36.8270, -73.0498);
        const dest = LatLng(-37.0290, -73.1500);

        // 1) Llamada online exitosa: OSRM responde 200 y se persiste en SharedPreferences
        final onlineClient = MockClient((request) async {
          return http.Response(
            jsonEncode({
              'routes': [
                {
                  'distance': 28500.0,
                  'duration': 1800.0,
                  'geometry': {
                    'coordinates': [
                      [-73.0498, -36.8270],
                      [-73.1000, -36.9200],
                      [-73.1500, -37.0290],
                    ],
                  },
                  'legs': [
                    {
                      'steps': [
                        {
                          'distance': 12000.0,
                          'name': 'Ruta 160',
                          'maneuver': {
                            'type': 'depart',
                            'modifier': 'straight',
                            'location': [-73.0498, -36.8270],
                          },
                        },
                      ],
                    },
                  ],
                },
              ],
            }),
            200,
          );
        });

        final onlineService = CabinRoutingService(
          firestore: db,
          httpClient: onlineClient,
        );
        final liveRoute = await onlineService.fetchRoute(
          originName: 'GPS Actual',
          destinationName: 'PUERTO CORONEL',
          origin: origin,
          destination: dest,
          idEmpresa: empId,
        );
        expect(liveRoute, isNotNull);
        expect(liveRoute!.isDirectFallback, isFalse);
        expect(liveRoute.isFromOfflineCache, isFalse);
        expect(liveRoute.points.length, equals(3));

        // Esperar microtask de escritura en SharedPreferences y vaciar caché RAM
        await Future<void>.delayed(const Duration(milliseconds: 30));
        CabinRoutingService.clearCacheForTesting();

        // 2) Modo sin señal (SocketException): sirve la ruta vial cacheada en disco sin lanzar excepción
        final offlineClient = MockClient((request) async {
          throw const SocketException('Sin cobertura 4G en túnel');
        });
        final offlineService = CabinRoutingService(
          firestore: db,
          httpClient: offlineClient,
        );
        final cachedRoute = await offlineService.fetchRoute(
          originName: 'GPS Actual',
          destinationName: 'PUERTO CORONEL',
          origin: origin,
          destination: dest,
          idEmpresa: empId,
        );
        expect(cachedRoute, isNotNull);
        expect(cachedRoute!.isFromOfflineCache, isTrue);
        expect(cachedRoute.isDirectFallback, isFalse);
        expect(cachedRoute.points.length, equals(3));

        // 3) Destino nunca cacheado + timeout HTTP: degrada a polilínea directa sin lanzar excepción
        final timeoutClient = MockClient((request) async {
          throw TimeoutException('OSRM timeout');
        });
        CabinRoutingService.clearCacheForTesting();
        final timeoutService = CabinRoutingService(
          firestore: db,
          httpClient: timeoutClient,
        );
        final fallbackRoute = await timeoutService.fetchRoute(
          originName: 'GPS Actual',
          destinationName: 'DESTINO NUEVO SIN CACHE',
          origin: origin,
          destination: const LatLng(-36.6000, -72.1000),
          idEmpresa: empId,
        );
        expect(fallbackRoute, isNotNull);
        expect(fallbackRoute!.isDirectFallback, isTrue);
        expect(fallbackRoute.points.length, equals(2));
      },
    );

    test('CabinRoutingService aplica backoff exponencial (2s→60s) y circuit breaker por host (PRF-027)', () async {
      expect(CabinRoutingService.computeBackoffDelay(1), equals(const Duration(seconds: 2)));
      expect(CabinRoutingService.computeBackoffDelay(2), equals(const Duration(seconds: 4)));
      expect(CabinRoutingService.computeBackoffDelay(3), equals(const Duration(seconds: 8)));
      expect(CabinRoutingService.computeBackoffDelay(4), equals(const Duration(seconds: 16)));
      expect(CabinRoutingService.computeBackoffDelay(5), equals(const Duration(seconds: 32)));
      expect(CabinRoutingService.computeBackoffDelay(6), equals(const Duration(seconds: 60)));
      expect(CabinRoutingService.computeBackoffDelay(10), equals(const Duration(seconds: 60)));

      SharedPreferences.setMockInitialValues({});
      CabinRoutingService.clearCacheForTesting();
      final db = FakeFirebaseFirestore();
      var now = DateTime(2026, 12, 16, 12, 0, 0);
      int httpCalls = 0;

      final client429 = MockClient((request) async {
        httpCalls++;
        return http.Response('Too Many Requests', 429);
      });
      final service = CabinRoutingService(
        firestore: db,
        httpClient: client429,
        clock: () => now,
        nominatimMinInterval: Duration.zero,
      );

      // Primer intento dispara 429 y abre circuit breaker por 2 s en router.project-osrm.org y espejo
      await service.fetchRoute(
        originName: 'A',
        destinationName: 'B',
        origin: const LatLng(-36.8, -73.0),
        destination: const LatLng(-36.9, -73.1),
      );
      final callsAfterFirst = httpCalls;
      expect(callsAfterFirst, greaterThanOrEqualTo(1));
      expect(service.isHostInCooldown('router.project-osrm.org'), isTrue);

      // Segundo intento inmediato dentro del cooldown: 0 requests HTTP adicionales
      await service.fetchRoute(
        originName: 'A',
        destinationName: 'B2',
        origin: const LatLng(-36.81, -73.01),
        destination: const LatLng(-36.91, -73.11),
      );
      expect(httpCalls, equals(callsAfterFirst));

      // Al avanzar el reloj más allá del cooldown, permite reintentar
      now = now.add(const Duration(seconds: 5));
      expect(service.isHostInCooldown('router.project-osrm.org'), isFalse);
    });

    test('CabinRoutingService serializa solicitudes Nominatim respetando intervalo mínimo (PRF-027)', () async {
      SharedPreferences.setMockInitialValues({});
      CabinRoutingService.clearCacheForTesting();
      final db = FakeFirebaseFirestore();
      final timestamps = <DateTime>[];

      final mockNominatim = MockClient((request) async {
        timestamps.add(DateTime.now());
        return http.Response(
          jsonEncode([
            {'lat': '-36.8270', 'lon': '-73.0498', 'display_name': 'Lugar X, Chile'},
          ]),
          200,
        );
      });

      final service = CabinRoutingService(
        firestore: db,
        httpClient: mockNominatim,
        nominatimMinInterval: const Duration(milliseconds: 60),
      );

      await Future.wait([
        service.resolveStopGeofence('BODEGA NORTE UNO'),
        service.resolveStopGeofence('BODEGA SUR DOS'),
      ]);

      expect(timestamps.length, equals(2));
      expect(
        timestamps[1].difference(timestamps[0]).inMilliseconds,
        greaterThanOrEqualTo(45),
        reason: 'Las consultas a Nominatim deben serializarse respetando el rate-limit',
      );
    });

    test('CabinVoiceService es un singleton reutilizable (PRF-005)', () {
      final a = CabinVoiceService();
      final b = CabinVoiceService();
      expect(identical(a, b), isTrue);
      expect(identical(a, CabinVoiceService.instance), isTrue);
    });

    test('RouteIntelligenceService.fetchHistoricalSpeedKmh acotado por idChofer lee solo viajes propios y cachea', () async {
      RouteIntelligenceService.clearCacheForTesting();
      final db = FakeFirebaseFirestore();
      final svc = RouteIntelligenceService(firestore: db);

      // Viaje propio del chofer (120 km en 2 h = 60 km/h)
      await db.collection('viajes').doc('V-OWN-1').set(
        makeTrip(
          id: 'V-OWN-1',
          status: 'Finalizado',
          idChofer: driverUid,
          destination: 'PUERTO CORONEL',
          startDate: DateTime(2026, 12, 10, 8, 0),
          endDate: DateTime(2026, 12, 10, 10, 0),
          totalKm: 120,
        ).toMap(),
      );
      // Viaje de otro chofer (90 km en 1 h = 90 km/h) -> NO debe mezclarse al filtrar por idChofer
      await db.collection('viajes').doc('V-OTHER-1').set(
        makeTrip(
          id: 'V-OTHER-1',
          status: 'Finalizado',
          idChofer: 'otro-chofer',
          destination: 'PUERTO CORONEL',
          startDate: DateTime(2026, 12, 10, 8, 0),
          endDate: DateTime(2026, 12, 10, 9, 0),
          totalKm: 90,
        ).toMap(),
      );

      final result = await svc.fetchHistoricalSpeedKmh(
        idEmpresa: empId,
        originName: 'BASE',
        destinationName: 'PUERTO CORONEL',
        idChofer: driverUid,
      );

      expect(result.samples, equals(1));
      expect(result.avgSpeedKmh, closeTo(60.0, 0.01));
    });

    test('firestore.rules endurece viajes/puntos y participantesUids sin agregar índices nuevos', () {
      final rules = File('firestore.rules').readAsStringSync();
      expect(rules.contains("validOptionalList(request.resource.data, 'points', 50)"), isTrue);
      expect(rules.contains("r.get('participantesUids', []).size() == 0"), isTrue);
      expect(rules.contains("d.participantesUids.size() == 1"), isTrue);
      expect(rules.contains("d.participantesUids[0] == request.auth.uid"), isTrue);
      expect(
        rules.contains("(!('idEmpresa' in request.resource.data) || request.resource.data.idEmpresa == getUserEmpresa())"),
        isTrue,
      );

      final indexesJson = jsonDecode(File('firestore.indexes.json').readAsStringSync()) as Map<String, dynamic>;
      final indexes = indexesJson['indexes'] as List<dynamic>;
      expect(indexes.length, equals(24));
    });
  });
}
