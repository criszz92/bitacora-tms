import 'dart:convert';
import 'dart:io';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/core/utils/chilean_financial_calculator.dart';
import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/models/infraestructura_vial_model.dart';
import 'package:bitacora/features/admin/domain/models/ziyu_models.dart';
import 'package:bitacora/features/admin/domain/services/cuenta_corriente_service.dart';
import 'package:bitacora/features/admin/domain/services/modogps_service.dart';
import 'package:bitacora/features/admin/domain/services/trip_toll_audit_service.dart';
import 'package:bitacora/features/admin/domain/services/ziyu_service.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/admin/presentation/widgets/kpi_dashboard_view.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';

void main() {
  const empId = 'emp_4c';
  const plate = 'JHBZ64';
  const vehDocId = '${empId}_$plate';

  final truck = VehicleModel(
    id: vehDocId,
    idEmpresa: empId,
    patente: plate,
    tipoUnidad: 'tractocamion',
    estadoOperativo: 'disponible',
    categoriaPeaje: 'camion_mas_2_ejes',
    rendimientoKmPorLitro: 2.5,
  );

  final plazaAguaAmarilla = PuntoInfraestructuraModel(
    id: 'peaje_agua_amarilla',
    nombre: 'Peaje Agua Amarilla',
    tipo: TipoPuntoInfraestructura.peaje,
    subtipo: 'Troncal',
    lat: -36.8200,
    lng: -72.9500,
    radioMetros: 150,
    sentido: 'Ambos',
    tarifaCamionSimple: 3900,
    tarifaCamionPesado: 6300,
    activo: true,
    creadoPor: 'super_1',
    createdAt: DateTime(2026, 1, 1),
  );

  final plazaCabrero = PuntoInfraestructuraModel(
    id: 'peaje_cabrero',
    nombre: 'Peaje Cabrero',
    tipo: TipoPuntoInfraestructura.peaje,
    subtipo: 'Troncal',
    lat: -37.0300,
    lng: -72.4000,
    radioMetros: 150,
    sentido: 'Ambos',
    tarifaCamionSimple: 3500,
    tarifaCamionPesado: 5800,
    activo: true,
    creadoPor: 'super_1',
    createdAt: DateTime(2026, 1, 1),
  );

  TripModel buildTrip({
    String id = 'trip_4c_1',
    String status = 'Finalizado',
    double value = 350000,
    double extraCostos = 0,
    double sobreEstadia = 0,
    String? vehicleId = plate,
    String? vehicleDocIdParam = vehDocId,
  }) {
    return TripModel(
      id: id,
      idEmpresa: empId,
      idChofer: 'drv_1',
      idJornada: 'jor_1',
      origin: 'San Vicente',
      destination: 'Cabrero',
      status: status,
      startDate: DateTime(2026, 12, 24, 8, 0),
      endDate: DateTime(2026, 12, 24, 12, 30),
      cargoType: 'completo',
      osNumber: 'OS-4C-100',
      containerNumber: 'MSMU3836691',
      guideNumber: '123456',
      client: 'Planta Cabrero',
      mandante: 'Medlog',
      value: value,
      tarifaFlete: value,
      extraCostos: extraCostos,
      sobreEstadia: sobreEstadia,
      billingType: TripModel.billingTypeOs,
      totalKm: 115.0,
      vehicleId: vehicleId,
      vehicleDocId: vehicleDocIdParam,
      comments: '',
    );
  }

  GpsHistoricalTrip buildGpsTripCrossingBothPlazas() {
    return GpsHistoricalTrip(
      plate: plate,
      startTime: DateTime(2026, 12, 24, 8, 0),
      endTime: DateTime(2026, 12, 24, 12, 30),
      totalDistanceKm: 118.4,
      maxSpeed: 84,
      avgSpeed: 62,
      totalPoints: 6,
      stays: const [],
      routePattern: const [],
      points: [
        GpsHistoricalPoint(
          position: const LatLng(-36.8200, -72.9700),
          speed: 65,
          timestamp: DateTime(2026, 12, 24, 8, 40),
        ),
        GpsHistoricalPoint(
          position: const LatLng(-36.8200, -72.9500),
          speed: 45,
          timestamp: DateTime(2026, 12, 24, 8, 45),
        ),
        GpsHistoricalPoint(
          position: const LatLng(-36.8200, -72.9300),
          speed: 70,
          timestamp: DateTime(2026, 12, 24, 8, 50),
        ),
        GpsHistoricalPoint(
          position: const LatLng(-37.0300, -72.4200),
          speed: 72,
          timestamp: DateTime(2026, 12, 24, 10, 10),
        ),
        GpsHistoricalPoint(
          position: const LatLng(-37.0300, -72.4000),
          speed: 40,
          timestamp: DateTime(2026, 12, 24, 10, 15),
        ),
        GpsHistoricalPoint(
          position: const LatLng(-37.0300, -72.3800),
          speed: 70,
          timestamp: DateTime(2026, 12, 24, 10, 20),
        ),
      ],
    );
  }

  tearDown(() {
    TripTollAuditService.clearSessionTollPlazasCache();
  });

  group('Bloque 4C (1) — TripTollAuditService (0 lecturas Firestore)', () {
    test('filtra peajes del viaje, cruza traza GPS y deduplica 1-a-1 plazas ya registradas', () {
      final trip = buildTrip();
      final savedAguaAmarilla = ExpenseModel(
        id: 'exp_toll_1',
        idEmpresa: empId,
        idChofer: 'drv_1',
        idJornada: 'jor_1',
        tripId: trip.id,
        amount: 6300,
        type: 'Peaje',
        date: DateTime(2026, 12, 24, 8, 46),
        description: 'Peaje: Peaje Agua Amarilla',
        status: 'Pagado',
        vehicleId: plate,
        vehicleDocId: vehDocId,
        isExento: true,
        tipoDocumento: ExpenseModel.docComprobantePeaje,
      );
      final fuelSameTrip = ExpenseModel(
        id: 'exp_fuel_1',
        idEmpresa: empId,
        idChofer: 'drv_1',
        idJornada: 'jor_1',
        tripId: trip.id,
        amount: 95000,
        type: 'Combustible',
        litros: 100,
        date: DateTime(2026, 12, 24, 9, 0),
        description: 'Copec',
        status: 'Pagado',
        vehicleId: plate,
      );
      final tollOtherTrip = ExpenseModel(
        id: 'exp_toll_other',
        idEmpresa: empId,
        idChofer: 'drv_1',
        idJornada: 'jor_1',
        tripId: 'otro_viaje',
        amount: 5000,
        type: 'Peaje',
        date: DateTime(2026, 12, 24, 9, 30),
        description: 'Peaje Otro',
        status: 'Pagado',
        vehicleId: plate,
        isExento: true,
        tipoDocumento: ExpenseModel.docComprobantePeaje,
      );

      final summary = TripTollAuditService.buildAuditSummary(
        trip: trip,
        monthlyExpenses: [savedAguaAmarilla, fuelSameTrip, tollOtherTrip],
        gpsTrip: buildGpsTripCrossingBothPlazas(),
        tollPlazas: [plazaAguaAmarilla, plazaCabrero],
        vehicle: truck,
      );

      expect(summary.registeredCount, 1);
      expect(summary.registeredTotal, 6300.0);
      expect(summary.gpsDetectedOnlyCount, 1);
      expect(summary.gpsUnregisteredTotal, 5800.0);
      expect(summary.combinedWithGpsTotal, 12100.0);
      expect(summary.items, hasLength(2));
      expect(summary.items.first.isRegistered, isTrue);
      expect(summary.items.first.plazaName, 'Peaje Agua Amarilla');
      expect(summary.items.last.isGpsUnregistered, isTrue);
      expect(summary.items.last.plazaName, 'Peaje Cabrero');
    });

    test('planManualTollSync cubre no-op, alza, baja en 1 doc, baja multi-plaza y cero sin montos negativos', () {
      final trip = buildTrip();
      final p1 = ExpenseModel(
        id: 'e1',
        idEmpresa: empId,
        idChofer: 'drv_1',
        idJornada: 'jor_1',
        tripId: trip.id,
        amount: 6300,
        type: 'Peaje',
        date: DateTime(2026, 12, 24, 8, 45),
        description: 'Peaje: Agua Amarilla',
        status: 'Pagado',
        vehicleId: plate,
        vehicleDocId: vehDocId,
        isExento: true,
        tipoDocumento: ExpenseModel.docComprobantePeaje,
      );
      final p2 = p1.copyWith(
        id: 'e2',
        amount: 5800,
        description: 'Peaje: Cabrero',
        date: DateTime(2026, 12, 24, 10, 15),
      );

      // No-op (0 escrituras)
      final noOp = TripTollAuditService.planManualTollSync(
        trip: trip,
        existingTripTolls: [p1],
        targetTotalClp: 6300,
        adminUid: 'adm_1',
        vehicle: truck,
      );
      expect(noOp.hasChanges, isFalse);

      // Alza: conserva p1 y crea ajuste manual positivo por el delta
      final inc = TripTollAuditService.planManualTollSync(
        trip: trip,
        existingTripTolls: [p1],
        targetTotalClp: 10000,
        adminUid: 'adm_1',
        vehicle: truck,
      );
      expect(inc.toCreate, hasLength(1));
      expect(inc.toCreate.first.amount, 3700.0);
      expect(inc.toCreate.first.vehicleId, plate);
      expect(inc.toCreate.first.vehicleDocId, vehDocId);
      expect(inc.toCreate.first.isExento, isTrue);
      expect(inc.toCreate.first.tipoDocumento, ExpenseModel.docComprobantePeaje);
      expect(inc.resultingTotal, 10000.0);

      // Baja en 1 documento: actualiza el monto in-place (> 0)
      final decSingle = TripTollAuditService.planManualTollSync(
        trip: trip,
        existingTripTolls: [p1],
        targetTotalClp: 4500,
        adminUid: 'adm_1',
        vehicle: truck,
      );
      expect(decSingle.toUpdate, hasLength(1));
      expect(decSingle.toUpdate.first.id, 'e1');
      expect(decSingle.toUpdate.first.amount, 4500.0);
      expect(decSingle.toDeleteIds, isEmpty);

      // Baja sobre múltiples plazas (12.100 -> 8.000): consolida en 1 doc positivo y borra obsoletos
      final decMulti = TripTollAuditService.planManualTollSync(
        trip: trip,
        existingTripTolls: [p1, p2],
        targetTotalClp: 8000,
        adminUid: 'adm_1',
        vehicle: truck,
      );
      expect(decMulti.toCreate, hasLength(1));
      expect(decMulti.toCreate.first.amount, 8000.0);
      expect(decMulti.toDeleteIds, containsAll(['e1', 'e2']));

      // Llevar a $0: borra los registros de peaje del viaje
      final zeroOut = TripTollAuditService.planManualTollSync(
        trip: trip,
        existingTripTolls: [p1, p2],
        targetTotalClp: 0,
        adminUid: 'adm_1',
        vehicle: truck,
      );
      expect(zeroOut.toCreate, isEmpty);
      expect(zeroOut.toUpdate, isEmpty);
      expect(zeroOut.toDeleteIds, containsAll(['e1', 'e2']));
    });
  });

  group('Bloque 4C (2) — Persistencia AdminRepository e invariantes financieros/Ziyu', () {
    test('updateTripMap preserva vehicleId+vehicleDocId y syncTripTolls impacta Rentabilidad/KPIs sin alterar Ziyu', () async {
      final db = FakeFirebaseFirestore();
      final repo = AdminRepository(db: db);
      final trip = buildTrip();

      await db.collection('empresas').doc(empId).set({
        'nombre': 'Flota 4C SpA',
        'idAdmin': 'adm_1',
        'activo': true,
        'estadoSuscripcion': 'activa',
      });
      await db.collection('vehiculos').doc(vehDocId).set(truck.toMap());
      await db.collection('viajes').doc(trip.id).set(trip.toMap());

      // 1) updateTripMap preserva vehicleId (patente) + vehicleDocId (canónico) incluso si recibe docId
      final updatePayload = trip.toMap();
      updatePayload['vehicleId'] = vehDocId;
      await repo.updateTripMap(trip.id, updatePayload);
      final updatedTripSnap = await db.collection('viajes').doc(trip.id).get();
      expect(updatedTripSnap.data()!['vehicleId'], plate);
      expect(updatedTripSnap.data()!['vehicleDocId'], vehDocId);

      // 2) syncTripTolls persiste ajuste manual en `gastos` + huella en `auditoria`
      final plan = await repo.syncTripTolls(
        trip: trip,
        existingTripTolls: const [],
        targetTotalClp: 14500,
        adminUid: 'adm_1',
        adminNombre: 'Admin 4C',
        vehicle: truck,
      );
      expect(plan.hasChanges, isTrue);
      expect(plan.resultingTotal, 14500.0);

      final gastosSnap = await db.collection('gastos').get();
      expect(gastosSnap.docs, hasLength(1));
      final persistedToll = ExpenseModel.fromMap(gastosSnap.docs.first.data(), gastosSnap.docs.first.id);
      expect(persistedToll.type, 'Peaje');
      expect(persistedToll.amount, 14500.0);
      expect(persistedToll.isExento, isTrue);
      expect(persistedToll.tipoDocumento, ExpenseModel.docComprobantePeaje);
      expect(persistedToll.vehicleId, plate);
      expect(persistedToll.vehicleDocId, vehDocId);
      expect(persistedToll.tripId, trip.id);

      final auditSnap = await db.collection('auditoria').get();
      expect(auditSnap.docs.any((d) => d.data()['accion'] == 'AJUSTE_PEAJES_VIAJE_WEB'), isTrue);

      // 3) Invariante Ziyu / Liquidaciones: el total facturable neto NO cambia con peajes
      final reloadedTrip = TripModel.fromMap(updatedTripSnap.data()!, trip.id);
      expect(reloadedTrip.totalFacturableNeto, 350000.0);
      final ziyuRes = ZiyuService.reconcile(
        ziyuRecords: [
          ZiyuRecord(
            rowIndex: 2,
            osNumber: 'OS-4C-100',
            containerNumber: 'MSMU3836691',
            value: 350000,
            date: DateTime(2026, 12, 24),
            vehiclePlate: plate,
            rawData: 'ziyu-row',
          ),
        ],
        bitacoraTrips: [reloadedTrip],
        vehicles: [truck],
        enforceRegisteredMotorized: true,
      );
      expect(ziyuRes, hasLength(1));
      expect(ziyuRes.first.status, ReconciliationStatus.matched);

      // 4) Rentabilidad Real y Calculadora KPI reflejan exactos $14.500 como peaje exento IVA
      final rent = CuentaCorrienteService.calcularRentabilidadReal(
        movimientos: const [],
        viajes: [reloadedTrip],
        gastos: [persistedToll],
        viaticos: const [],
        vehicles: [truck],
      );
      expect(rent.porPatente, hasLength(1));
      expect(rent.porPatente.first.clave, plate);
      expect(rent.porPatente.first.costoPeajes, 14500.0);
      expect(rent.porPatente.first.margenNeto, 335500.0);

      final fin = ChileanFinancialCalculator.calculateCompanySummary(
        monthlyTrips: [reloadedTrip],
        directExpenses: [persistedToll],
        vehicles: [truck],
        allDrivers: const [],
        config: CompanyConfigModel(idEmpresa: empId),
        periodDate: DateTime(2026, 12, 1),
      );
      expect(fin['totalPeajesExentos'], 14500.0);
      expect(fin['ivaCredito'], 0.0);
    });

    test('syncTripTolls rechaza viajes bloqueados por liquidación/facturación', () async {
      final db = FakeFirebaseFirestore();
      final repo = AdminRepository(db: db);
      final lockedTrip = buildTrip(status: 'Facturada');

      await expectLater(
        repo.syncTripTolls(
          trip: lockedTrip,
          existingTripTolls: const [],
          targetTotalClp: 10000,
          adminUid: 'adm_1',
          vehicle: truck,
        ),
        throwsStateError,
      );
    });
  });

  group('Bloque 4C (3) — Widget Editar Viaje (tarjeta, desglose GPS y persistencia)', () {
    testWidgets(
      'muestra 4ta tarjeta Costo Peajes, desglose GPS, aplica peajes GPS y guarda ajuste manual en Firestore',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final db = FakeFirebaseFirestore();
        final repo = AdminRepository(db: db);
        final trip = buildTrip();

        await db.collection('empresas').doc(empId).set({
          'nombre': 'Flota 4C SpA',
          'idAdmin': 'adm_1',
          'activo': true,
          'estadoSuscripcion': 'activa',
        });
        await db.collection('vehiculos').doc(vehDocId).set(truck.toMap());
        await db.collection('viajes').doc(trip.id).set(trip.toMap());

        final savedToll = ExpenseModel(
          id: 'exp_saved_agua',
          idEmpresa: empId,
          idChofer: 'drv_1',
          idJornada: 'jor_1',
          tripId: trip.id,
          amount: 6300,
          type: 'Peaje',
          date: DateTime(2026, 12, 24, 8, 46),
          description: 'Peaje: Peaje Agua Amarilla',
          status: 'Pagado',
          vehicleId: plate,
          vehicleDocId: vehDocId,
          isExento: true,
          tipoDocumento: ExpenseModel.docComprobantePeaje,
        );
        await db.collection('gastos').doc(savedToll.id).set(savedToll.toMap());

        final adminUser = UserModel(
          uid: 'adm_1',
          nombre: 'Admin 4C',
          email: 'admin@4c.cl',
          rol: 'ADMIN',
          idEmpresa: empId,
          activo: true,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              adminRepositoryProvider.overrideWithValue(repo),
              currentUserProfileProvider.overrideWith((ref) => Stream.value(adminUser)),
              monthlyExpensesProvider.overrideWith((ref) => Stream.value([savedToll])),
              companyConfigProvider.overrideWith(
                (ref) => Stream.value(CompanyConfigModel(idEmpresa: empId)),
              ),
              choferesProvider.overrideWith((ref) => Stream.value(const <UserModel>[])),
            ],
            child: MaterialApp(
              theme: AppTheme.darkTheme,
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) {
                    // Simula KpiDashboardView.build() manteniendo los providers de sesión ya cargados
                    ref.watch(monthlyExpensesProvider);
                    ref.watch(currentUserProfileProvider);
                    ref.watch(companyConfigProvider);
                    ref.watch(choferesProvider);
                    return ElevatedButton(
                      onPressed: () {
                        const KpiDashboardView().openEditTripDialogForTest(
                          context,
                          ref,
                          trip,
                          [truck],
                          gpsOverride: buildGpsTripCrossingBothPlazas(),
                          tollPlazasOverride: [plazaAguaAmarilla, plazaCabrero],
                        );
                      },
                      child: const Text('Abrir Editar Viaje'),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Abrir Editar Viaje'));
        await tester.pumpAndSettle();

        // 1) Cuarta tarjeta Costo Peajes visible en cabecera TELEMETRÍA E HITOS DE RUTA
        expect(find.byKey(const Key('edit_trip_toll_kpi_card')), findsOneWidget);
        expect(find.text('Costo Peajes'), findsOneWidget);
        expect(find.text('\$6.300'), findsWidgets);

        // 2) Desglose auditable de plazas (1 registrada + 1 detectada por GPS)
        expect(find.byKey(const Key('edit_trip_tolls_breakdown')), findsOneWidget);
        expect(find.text('Peaje Agua Amarilla'), findsOneWidget);
        expect(find.text('Registrado'), findsOneWidget);
        expect(find.text('Peaje Cabrero'), findsOneWidget);
        expect(find.text('Detectado GPS'), findsOneWidget);

        // 3) Aplicar peaje GPS -> actualiza campo manual izquierdo y tarjeta Costo Peajes a $12.100
        final applyBtn = find.textContaining('Aplicar 1 peaje(s) GPS al costo');
        expect(applyBtn, findsOneWidget);
        await tester.ensureVisible(applyBtn);
        await tester.tap(applyBtn);
        await tester.pumpAndSettle();

        expect(find.text('\$12.100'), findsOneWidget);

        // 4) Ajustar manualmente el campo izquierdo a $15.000 y guardar
        final peajesField = find.byKey(const Key('edit_trip_peajes_field'));
        await tester.ensureVisible(peajesField);
        await tester.enterText(peajesField, '15000');
        await tester.pumpAndSettle();
        expect(find.text('\$15.000'), findsOneWidget);

        await tester.tap(find.text('Guardar'));
        await tester.pumpAndSettle();

        // 5) Verificar persistencia en Firestore: viaje preserva vehicleId+vehicleDocId y gastos suman $15.000
        final savedTripData = (await db.collection('viajes').doc(trip.id).get()).data()!;
        expect(savedTripData['vehicleId'], plate);
        expect(savedTripData['vehicleDocId'], vehDocId);
        expect(savedTripData['value'], 350000.0);

        final gastosAfter = (await db.collection('gastos').get())
            .docs
            .map((d) => ExpenseModel.fromMap(d.data(), d.id))
            .where((e) => e.tripId == trip.id && e.type == 'Peaje')
            .toList();
        final totalTollsAfter = gastosAfter.fold<double>(0.0, (s, e) => s + e.amount);
        expect(totalTollsAfter, 15000.0);
        for (final g in gastosAfter) {
          expect(g.amount, greaterThan(0));
          expect(g.isExento, isTrue);
          expect(g.tipoDocumento, ExpenseModel.docComprobantePeaje);
          expect(g.vehicleId, plate);
          expect(g.vehicleDocId, vehDocId);
        }
      },
    );

    test('guardias Spark: firestore.indexes.json mantiene 24 índices exactos (0 nuevos)', () {
      final raw = File('firestore.indexes.json').readAsStringSync();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      expect((decoded['indexes'] as List<dynamic>), hasLength(24));
    });
  });
}

