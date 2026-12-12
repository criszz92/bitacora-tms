import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/models/liquidacion_model.dart';
import 'package:bitacora/features/admin/domain/services/cierre_mensual_service.dart';
import 'package:bitacora/features/admin/domain/services/modogps_service.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/driver/domain/services/cabin_routing_service.dart';
import 'package:bitacora/features/trips/data/repositories/trip_repository.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';

void main() {
  const empId = 'emp-b01b';

  group('B01B — Cierres mensuales: normalización, igualdad y debounce (PRF-010)', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('normalizeCierresDocs descarta _lock_* y areCierresMapsEqual compara por contenido real', () {
      final updatedAt = DateTime(2026, 11, 30, 23, 59);
      final cierreBase = CierreMensualModel(
        idEmpresa: empId,
        monthKey: '2026-10',
        ivaDebito: 190000,
        ivaCredito: 50000,
        recuperacionIepd: 20000,
        remanenteAnterior: 300000,
        nuevoRemanenteFavor: 180000,
        ppm: 15000,
        updatedAt: updatedAt,
        ingresosNetos: 1000000,
        gastosBrutos: 313000,
        resultadoOperacional: 687000,
        viajesCount: 4,
      );

      final snapWithoutLock = CierreMensualService.normalizeCierresDocs([
        MapEntry('${empId}_2026-10', cierreBase.toMap()),
      ]);

      // Simula snapshot tras acquire/heartbeat del documento _lock_<empId>
      final snapWithLock = CierreMensualService.normalizeCierresDocs([
        MapEntry('_lock_$empId', {
          'idEmpresa': empId,
          'lockOwnerId': 'owner-1',
          'updatedAt': DateTime(2026, 12, 1, 10, 0).toIso8601String(),
        }),
        MapEntry('${empId}_2026-10', cierreBase.toMap()),
        const MapEntry('malformed_empty_key', {'idEmpresa': empId}),
      ]);

      expect(snapWithLock.keys, equals(['2026-10']));
      expect(identical(snapWithoutLock, snapWithLock), isFalse);
      expect(
        CierreMensualService.areCierresMapsEqual(snapWithoutLock, snapWithLock),
        isTrue,
      );

      // Cambio real en un valor debe romper la igualdad
      final modifiedMap = Map<String, dynamic>.from(cierreBase.toMap())
        ..['nuevoRemanenteFavor'] = 150000.0;
      final snapChanged = CierreMensualService.normalizeCierresDocs([
        MapEntry('${empId}_2026-10', modifiedMap),
      ]);
      expect(
        CierreMensualService.areCierresMapsEqual(snapWithoutLock, snapChanged),
        isFalse,
      );
    });

    test('queueRecalculation consolida múltiples solicitudes dentro de la ventana de debounce de 5 s en una sola ejecución', () {
      fakeAsync((async) {
        final db = FakeFirebaseFirestore();
        final config = CompanyConfigModel(
          idEmpresa: empId,
          valorUTM: 66000,
          tasaPPM: 1.5,
          porcentajeRecuperacionIepd: 80.0,
          remanenteCreditoFiscalAcumulado: 500000.0,
          periodoInicioRemanente: '2026-09',
          cierresMigrados: true,
        );
        db.collection('configuraciones_empresa').doc(empId).set(config.toMap());
        for (final m in [9, 10, 11]) {
          final trip = TripModel(
            id: 'T-$m',
            idEmpresa: empId,
            idChofer: 'drv-1',
            idJornada: 'J-$m',
            origin: 'Talcahuano',
            destination: 'Santiago',
            client: 'Cliente Demo',
            cargoType: 'Contenedor',
            value: 1000000,
            billingType: 'OS',
            mandante: 'Cliente Demo',
            comments: '',
            status: 'Finalizado',
            startDate: DateTime(2026, m, 10),
            totalKm: 500,
          );
          db.collection('viajes').doc(trip.id).set(trip.toMap());
        }
        async.flushMicrotasks();

        final service = CierreMensualService(
          firestore: db,
          nowProvider: () => DateTime(2026, 12, 5),
        );

        final events = <CierreRecalcStatus>[];
        final sub = CierreMensualService.statusStream
            .where((e) => e.idEmpresa == empId)
            .listen(events.add);

        // Tres ediciones rápidas consecutivas en 2 segundos (Nov, Sep, Oct)
        service.queueRecalculation(empId, DateTime(2026, 11, 10));
        async.elapse(const Duration(seconds: 1));
        service.queueRecalculation(empId, DateTime(2026, 9, 10));
        async.elapse(const Duration(seconds: 1));
        service.queueRecalculation(empId, DateTime(2026, 10, 10));
        async.flushMicrotasks();

        // A los 4 s desde la última edición aún no debe ejecutarse
        async.elapse(const Duration(seconds: 4));
        async.flushMicrotasks();
        expect(events, isEmpty);

        // Al cumplirse los 5 s desde la última edición ejecuta UNA sola cascada desde 2026-09
        async.elapse(const Duration(seconds: 2));
        async.flushMicrotasks();

        expect(events.length, equals(1));
        expect(events.single.success, isTrue);
        expect(events.single.updatedCount, equals(3));

        sub.cancel();
        service.dispose();
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('dispose cancela el timer de debounce pendiente sin disparar recálculo', () {
      fakeAsync((async) {
        final db = FakeFirebaseFirestore();
        final service = CierreMensualService(
          firestore: db,
          nowProvider: () => clock.now(),
        );

        int executions = 0;
        service.queueRecalculation(
          empId,
          DateTime(2020, 1, 10),
          onFinished: (_, _) => executions++,
        );
        async.flushMicrotasks();
        expect(async.pendingTimers, isNotEmpty);

        service.dispose();
        async.elapse(const Duration(seconds: 10));
        async.flushMicrotasks();

        expect(executions, equals(0));
        expect(async.pendingTimers, isEmpty);
      });
    });
  });

  group('B01B — Filtro derivado de liquidaciones por vehículo (PRF-012)', () {
    test('filterLiquidacionesByVehicle filtra correctamente sin mutar la lista base', () {
      final base = <LiquidacionModel>[
        LiquidacionModel(
          id: 'LIQ-1',
          idEmpresa: empId,
          montoTotal: 1200000,
          viajesCount: 2,
          estado: 'pendiente',
          fechaCreacion: DateTime(2026, 11, 10),
          tripIds: const ['T-1', 'T-2'],
          detalleCruce: const [
            {'tripId': 'T-1', 'vehicleId': 'VEH-A'},
            {'tripId': 'T-2', 'vehicleId': 'VEH-A'},
          ],
        ),
        LiquidacionModel(
          id: 'LIQ-2',
          idEmpresa: empId,
          montoTotal: 800000,
          viajesCount: 1,
          estado: 'facturada',
          fechaCreacion: DateTime(2026, 11, 12),
          tripIds: const ['T-3'],
          detalleCruce: const [
            {'tripId': 'T-3', 'vehicleId': 'VEH-B'},
          ],
        ),
        LiquidacionModel(
          id: 'LIQ-3',
          idEmpresa: empId,
          montoTotal: 500000,
          viajesCount: 1,
          estado: 'pagada',
          fechaCreacion: DateTime(2026, 11, 15),
          tripIds: const ['T-4'],
          detalleCruce: null,
        ),
      ];

      final all = filterLiquidacionesByVehicle(base, null);
      final onlyA = filterLiquidacionesByVehicle(base, 'VEH-A');
      final onlyB = filterLiquidacionesByVehicle(base, 'VEH-B');
      final none = filterLiquidacionesByVehicle(base, 'VEH-Z');

      expect(all.map((l) => l.id), equals(['LIQ-1', 'LIQ-2', 'LIQ-3']));
      expect(onlyA.map((l) => l.id), equals(['LIQ-1']));
      expect(onlyB.map((l) => l.id), equals(['LIQ-2']));
      expect(none, isEmpty);
      // Lista base intacta
      expect(base.length, equals(3));
      expect(base.map((l) => l.id), equals(['LIQ-1', 'LIQ-2', 'LIQ-3']));
    });
  });

  group('B01B — Doble lookup de geocercas en CabinRoutingService (PRF-011)', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      CabinRoutingService.clearCacheForTesting();
    });

    test('geocodePlace omite la segunda búsqueda cuando skipGeofenceLookup es true', () async {
      final db = FakeFirebaseFirestore();
      final service = CabinRoutingService(firestore: db);
      final preloaded = [
        GpsGeofence(
          id: 1,
          name: 'PLANTA SAN VICENTE',
          description: 'Geocerca prueba',
          type: 3,
          radiusMeters: 250,
          center: const LatLng(-36.7277, -73.1286),
          minLat: -36.73,
          maxLat: -36.72,
          minLng: -73.13,
          maxLng: -73.12,
        ),
      ];

      // Cuando skipGeofenceLookup=true, retorna null de inmediato sin ejecutar resolveStopGeofence
      final skipped = await service.geocodePlace(
        'PLANTA SAN VICENTE',
        idEmpresa: empId,
        preloadedGeofences: preloaded,
        skipGeofenceLookup: true,
      );
      expect(skipped, isNull);

      // Con skipGeofenceLookup=false (default), sí resuelve la geocerca pre-cargada
      final resolved = await service.geocodePlace(
        'PLANTA SAN VICENTE',
        idEmpresa: empId,
        preloadedGeofences: preloaded,
      );
      expect(resolved, isNotNull);
      expect(resolved!.latitude, closeTo(-36.7277, 0.0001));
      expect(resolved.longitude, closeTo(-73.1286, 0.0001));
    });
  });

  group('B01B — Consultas acotadas en repositorios (PRF-009 / PRF-011)', () {
    test('TripRepository.getPartialFuelExpensesSince retorna solo cargas parciales CAMION posteriores a sinceDate', () async {
      final db = FakeFirebaseFirestore();
      final since = DateTime(2026, 11, 1, 10, 0);

      Future<void> seedExp(ExpenseModel e) =>
          db.collection('gastos').doc(e.id).set(e.toMap());

      await seedExp(ExpenseModel(
        id: 'E-MATCH',
        idEmpresa: empId,
        idChofer: 'drv-1',
        idJornada: 'J-1',
        amount: 100000,
        type: 'Combustible',
        litros: 85.5,
        date: DateTime(2026, 11, 3, 12, 0),
        description: 'Carga parcial válida',
        status: 'Pendiente',
        vehicleId: 'VEH-1',
        destinoCombustible: 'CAMION',
        isFullTank: false,
      ));
      await seedExp(ExpenseModel(
        id: 'E-FULL',
        idEmpresa: empId,
        idChofer: 'drv-1',
        idJornada: 'J-1',
        amount: 250000,
        type: 'Combustible',
        litros: 200.0,
        date: DateTime(2026, 11, 4, 12, 0),
        description: 'Full tank (no parcial)',
        status: 'Pendiente',
        vehicleId: 'VEH-1',
        destinoCombustible: 'CAMION',
        isFullTank: true,
      ));
      await seedExp(ExpenseModel(
        id: 'E-AUX',
        idEmpresa: empId,
        idChofer: 'drv-1',
        idJornada: 'J-1',
        amount: 40000,
        type: 'Combustible',
        litros: 30.0,
        date: DateTime(2026, 11, 5, 12, 0),
        description: 'Genset auxiliar',
        status: 'Pendiente',
        vehicleId: 'VEH-1',
        destinoCombustible: 'AUXILIAR',
        isFullTank: false,
      ));
      await seedExp(ExpenseModel(
        id: 'E-OLD',
        idEmpresa: empId,
        idChofer: 'drv-1',
        idJornada: 'J-1',
        amount: 90000,
        type: 'Combustible',
        litros: 70.0,
        date: DateTime(2026, 10, 28, 12, 0),
        description: 'Anterior al último llenado',
        status: 'Pendiente',
        vehicleId: 'VEH-1',
        destinoCombustible: 'CAMION',
        isFullTank: false,
      ));

      final repo = TripRepository(
        firestore: db,
        currentUser: UserModel(
          uid: 'drv-1',
          email: 'drv@test.cl',
          nombre: 'Chofer',
          rol: 'CHOFER',
          idEmpresa: empId,
        ),
      );

      final result = await repo.getPartialFuelExpensesSince(
        vehicleId: 'VEH-1',
        vehiclePlate: 'ABCD12',
        sinceDate: since,
        limit: 30,
      );

      expect(result.map((e) => e.id), equals(['E-MATCH']));
    });

    test('AdminRepository.getTripsForViatico aplica rango startDate preservando ventana ±1 día', () async {
      final db = FakeFirebaseFirestore();
      Future<void> seedTrip(String id, DateTime dt) => db.collection('viajes').doc(id).set(
            TripModel(
              id: id,
              idEmpresa: empId,
              idChofer: 'drv-1',
              idJornada: 'J-1',
              origin: 'A',
              destination: 'B',
              client: 'C',
              cargoType: 'Contenedor',
              value: 100000,
              billingType: 'OS',
              mandante: 'C',
              comments: '',
              status: 'Finalizado',
              startDate: dt,
              totalKm: 100,
            ).toMap(),
          );

      await seedTrip('T-OUT-OLD', DateTime(2026, 11, 1, 10, 0));
      await seedTrip('T-IN', DateTime(2026, 11, 12, 10, 0));
      await seedTrip('T-OUT-NEW', DateTime(2026, 11, 25, 10, 0));

      final repo = AdminRepository(db: db);
      final trips = await repo.getTripsForViatico(
        empId,
        'drv-1',
        DateTime(2026, 11, 10),
        DateTime(2026, 11, 15),
      );

      expect(trips.map((t) => t.id), equals(['T-IN']));
    });
  });
}

