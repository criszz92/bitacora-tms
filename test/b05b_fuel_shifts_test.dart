import 'dart:io';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bitacora/core/utils/tms_backbone.dart';
import 'package:bitacora/features/admin/domain/models/infraestructura_vial_model.dart';
import 'package:bitacora/features/admin/domain/services/fuel_performance_service.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/driver/presentation/widgets/end_trip_dialog.dart';
import 'package:bitacora/features/driver/presentation/widgets/smart_unit_selector.dart';
import 'package:bitacora/features/trips/data/repositories/trip_repository.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/shift_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';

UserModel _makeDriver(String uid, String nombre, {String idEmpresa = 'emp-b05b'}) => UserModel(
      uid: uid,
      idEmpresa: idEmpresa,
      email: '$uid@test.cl',
      nombre: nombre,
      rol: 'CHOFER',
    );

void main() {
  group('B05B-1 — Estanque Digital independiente Tracto vs. Auxiliar/Genset (CNT-034)', () {
    test('Full Tank en AUXILIAR actualiza solo campos auxiliares y L/h sin tocar el tracto', () async {
      final db = FakeFirebaseFirestore();
      final mainLastFillDate = DateTime(2026, 12, 1, 9, 0);
      final auxLastFillDate = DateTime(2026, 12, 5, 8, 0);

      final rigidReefer = VehicleModel(
        id: 'VEH-FRIGO',
        idEmpresa: 'emp-b05b',
        patente: 'FRIG99',
        tipoUnidad: 'tractocamion',
        subtipoVehiculo: 'Camión Rígido Frigorífico',
        capacidadEstanqueLitros: 400,
        currentOdometer: 50500,
        tanqueCalibrado: true,
        ultimoLlenadoKm: 50000,
        ultimoLlenadoFecha: mainLastFillDate,
        ultimoRendimientoReal: 3.2,
        litrosParcialesAcumulados: 75.0,
        tieneEquipoAuxiliar: true,
        tipoEquipoAuxiliar: 'Thermo King',
        capacidadEstanqueAuxiliar: 200,
        consumoHoraAuxiliar: 2.5,
        tanqueAuxiliarCalibrado: true,
        ultimoLlenadoFechaAuxiliar: auxLastFillDate,
        ultimoLlenadoHorometroAuxiliar: 1000.0,
        horometroActualAuxiliar: 1020.0,
        litrosParcialesAuxiliarAcumulados: 40.0,
      );
      await db.collection('vehiculos').doc(rigidReefer.id).set(rigidReefer.toMap());

      final repo = TripRepository(
        firestore: db,
        currentUser: _makeDriver('drv-1', 'Juan Pérez'),
      );

      final fillDate = DateTime(2026, 12, 10, 14, 0);
      final auxFull = ExpenseModel(
        id: 'EXP-AUX-FULL',
        idEmpresa: 'emp-b05b',
        idChofer: 'drv-1',
        idJornada: 'JOR-1',
        amount: 65000,
        type: 'Combustible',
        litros: 60.0, // + 40.0 parciales = 100.0 L en 40 h => 2.50 L/h
        date: fillDate,
        description: 'Full Tank Thermo',
        status: 'Pendiente',
        vehicleId: rigidReefer.id,
        destinoCombustible: 'AUXILIAR',
        isFullTank: true,
        horometroAtFill: 1040.0,
        tipoDocumento: ExpenseModel.docFacturaAfecta,
        regimenCombustible: ExpenseModel.regimenAuxiliarGenset,
      );

      final result = await repo.recordFuelExpense(
        expense: auxFull,
        targetVehicle: rigidReefer,
      );

      expect(result.vehicleUpdated, isTrue);
      expect(result.litrosIntermediosAplicados, closeTo(40.0, 0.01));
      expect(result.kmRecorridosTramo, closeTo(40.0, 0.01)); // deltaHoras
      expect(result.rendimientoTramo, closeTo(2.5, 0.01)); // 100 L / 40 h = 2.5 L/h

      final updatedSnap = await db.collection('vehiculos').doc(rigidReefer.id).get();
      final updated = VehicleModel.fromMap(updatedSnap.data()!, updatedSnap.id);

      // Campos auxiliares actualizados correctamente
      expect(updated.tanqueAuxiliarCalibrado, isTrue);
      expect(updated.ultimoLlenadoHorometroAuxiliar, closeTo(1040.0, 0.01));
      expect(updated.horometroActualAuxiliar, closeTo(1040.0, 0.01));
      expect(updated.ultimoLlenadoFechaAuxiliar, fillDate);
      expect(updated.ultimoRendimientoAuxiliarLph, closeTo(2.5, 0.01));
      expect(updated.litrosParcialesAuxiliarAcumulados, 0.0);

      // Campos del estanque principal del tracto INTACTOS
      expect(updated.tanqueCalibrado, isTrue);
      expect(updated.ultimoLlenadoKm, 50000.0);
      expect(updated.ultimoLlenadoFecha, mainLastFillDate);
      expect(updated.currentOdometer, 50500.0);
      expect(updated.ultimoRendimientoReal, 3.2);
      expect(updated.litrosParcialesAcumulados, 75.0);
    });

    test('Genset con 20 L reales (10%) y cargas antiguas NO queda clavado en 100%', () {
      // Caso exacto CNT-034: Genset 200 L, 2.5 L/h, 72 h usadas (180 L consumidos => 20 L = 10%)
      // con 4 recargas parciales históricas de 80 L cada una anteriores al último llenado.
      final lastAuxFull = DateTime(2026, 12, 1, 8, 0);
      final reefer = VehicleModel(
        id: 'RAMP-REEFER',
        idEmpresa: 'emp-b05b',
        patente: 'RF2026',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Frigorífico / Reefer',
        tieneEquipoAuxiliar: true,
        capacidadEstanqueAuxiliar: 200.0,
        consumoHoraAuxiliar: 2.5,
        tanqueAuxiliarCalibrado: true,
        ultimoLlenadoFechaAuxiliar: lastAuxFull,
        ultimoLlenadoHorometroAuxiliar: 100.0,
        horometroActualAuxiliar: 172.0, // 72 h * 2.5 = 180 L consumidos => 20 L restantes (10%)
      );

      final historicalPartials = List.generate(
        4,
        (i) => ExpenseModel(
          id: 'OLD-AUX-$i',
          idEmpresa: 'emp-b05b',
          idChofer: 'drv-1',
          idJornada: 'J-OLD-$i',
          amount: 80000,
          type: 'Combustible',
          litros: 80.0,
          date: DateTime(2026, 8 + i, 10), // Antes de lastAuxFull
          description: 'Carga parcial histórica',
          status: 'Pagado',
          vehicleId: reefer.id,
          destinoCombustible: 'AUXILIAR',
          isFullTank: false,
        ),
      );

      final metrics = FuelPerformanceService.calculateAuxiliaryTankMetrics(
        vehicle: reefer,
        vehicleExpenses: historicalPartials,
      );

      expect(metrics.isCalibrated, isTrue);
      expect(metrics.currentLitros, closeTo(20.0, 0.1));
      expect(metrics.percentage, closeTo(10.0, 0.1));
      expect(metrics.autonomyHours, closeTo(8.0, 0.1));
      expect(metrics.lowFuelAlert, isTrue);
    });

    test('equipo auxiliar sin calibrar retorna isCalibrated=false y 0% (jamás 100%)', () {
      final uncalibratedReefer = VehicleModel(
        id: 'RAMP-NEW',
        idEmpresa: 'emp-b05b',
        patente: 'RF0001',
        tipoUnidad: 'semirremolque',
        tieneEquipoAuxiliar: true,
        capacidadEstanqueAuxiliar: 200.0,
        tanqueAuxiliarCalibrado: false,
      );

      final metrics = FuelPerformanceService.calculateAuxiliaryTankMetrics(
        vehicle: uncalibratedReefer,
        vehicleExpenses: const [],
      );

      expect(metrics.isCalibrated, isFalse);
      expect(metrics.currentLitros, 0.0);
      expect(metrics.percentage, 0.0);
      expect(metrics.autonomyHours, 0.0);
    });

    test('horómetro regresivo o deltaHoras <= 0 no produce NaN ni Infinity ni corrompe L/h previo', () async {
      final db = FakeFirebaseFirestore();
      final reefer = VehicleModel(
        id: 'RAMP-REG',
        idEmpresa: 'emp-b05b',
        patente: 'RFREG1',
        tipoUnidad: 'semirremolque',
        tieneEquipoAuxiliar: true,
        capacidadEstanqueAuxiliar: 200.0,
        consumoHoraAuxiliar: 2.5,
        tanqueAuxiliarCalibrado: true,
        ultimoLlenadoHorometroAuxiliar: 500.0,
        horometroActualAuxiliar: 520.0,
        ultimoRendimientoAuxiliarLph: 2.4,
      );
      await db.collection('vehiculos').doc(reefer.id).set(reefer.toMap());

      final repo = TripRepository(
        firestore: db,
        currentUser: _makeDriver('drv-1', 'Juan Pérez'),
      );

      // Horómetro menor al previo (490 < 500)
      final regressiveFill = ExpenseModel(
        id: 'EXP-AUX-REG',
        idEmpresa: 'emp-b05b',
        idChofer: 'drv-1',
        idJornada: 'J-1',
        amount: 50000,
        type: 'Combustible',
        litros: 50.0,
        date: DateTime(2026, 12, 11, 10, 0),
        description: 'Error digitación horómetro',
        status: 'Pendiente',
        vehicleId: reefer.id,
        destinoCombustible: 'AUXILIAR',
        isFullTank: true,
        horometroAtFill: 490.0,
      );

      final res = await repo.recordFuelExpense(
        expense: regressiveFill,
        targetVehicle: reefer,
      );

      expect(res.rendimientoTramo, isNull);
      expect(res.warningMessage, isNotNull);

      final vehSnap = await db.collection('vehiculos').doc(reefer.id).get();
      final updated = VehicleModel.fromMap(vehSnap.data()!, vehSnap.id);
      expect(updated.horometroActualAuxiliar, 520.0); // No retrocedió
      expect(updated.ultimoRendimientoAuxiliarLph, 2.4); // No se corrompió con NaN/Infinity
    });
  });

  group('B05B-2 — Full Tank con cargas parciales y camión compartido (CNT-033)', () {
    test('Chofer A carga parcial (100 L) y Chofer B cierra Full Tank (200 L / 900 km) => 3.0 km/L sin leer gastos ajenos', () async {
      final db = FakeFirebaseFirestore();
      final tractor = VehicleModel(
        id: 'VEH-SHARED',
        idEmpresa: 'emp-b05b',
        patente: 'SHRD10',
        capacidadEstanqueLitros: 600.0,
        currentOdometer: 10000.0,
        tanqueCalibrado: true,
        ultimoLlenadoKm: 10000.0,
        ultimoLlenadoFecha: DateTime(2026, 12, 1, 8, 0),
      );
      await db.collection('vehiculos').doc(tractor.id).set(tractor.toMap());

      // 1) Chofer A hace carga parcial de 100 L en ruta (km 10.400)
      final repoA = TripRepository(
        firestore: db,
        currentUser: _makeDriver('drv-a', 'Chofer A'),
      );
      final partialA = ExpenseModel(
        id: 'EXP-PART-A',
        idEmpresa: 'emp-b05b',
        idChofer: 'drv-a',
        idJornada: 'JOR-A',
        amount: 105000,
        type: 'Combustible',
        litros: 100.0,
        date: DateTime(2026, 12, 2, 14, 0),
        description: 'Carga parcial Chofer A',
        status: 'Pendiente',
        vehicleId: tractor.id,
        destinoCombustible: 'CAMION',
        isFullTank: false,
        odometerAtFill: 10400.0,
      );
      await repoA.recordFuelExpense(expense: partialA, targetVehicle: tractor);

      final midSnap = await db.collection('vehiculos').doc(tractor.id).get();
      final midVeh = VehicleModel.fromMap(midSnap.data()!, midSnap.id);
      expect(midVeh.litrosParcialesAcumulados, closeTo(100.0, 0.01));
      expect(midVeh.ultimoLlenadoKm, 10000.0); // Parcial NO resetea punto base Full Tank
      expect(midVeh.currentOdometer, 10400.0);

      // 2) Chofer B toma el mismo camión y cierra Full Tank con 200 L en km 10.900
      final repoB = TripRepository(
        firestore: db,
        currentUser: _makeDriver('drv-b', 'Chofer B'),
      );
      final fullB = ExpenseModel(
        id: 'EXP-FULL-B',
        idEmpresa: 'emp-b05b',
        idChofer: 'drv-b',
        idJornada: 'JOR-B',
        amount: 210000,
        type: 'Combustible',
        litros: 200.0,
        date: DateTime(2026, 12, 3, 18, 0),
        description: 'Full Tank Chofer B',
        status: 'Pendiente',
        vehicleId: tractor.id,
        destinoCombustible: 'CAMION',
        isFullTank: true,
        odometerAtFill: 10900.0,
      );

      final resB = await repoB.recordFuelExpense(expense: fullB, targetVehicle: midVeh);

      // 900 km / (100 L + 200 L) = 3.0 km/L exactos
      expect(resB.kmRecorridosTramo, closeTo(900.0, 0.01));
      expect(resB.litrosIntermediosAplicados, closeTo(100.0, 0.01));
      expect(resB.rendimientoTramo, closeTo(3.0, 0.01));
      expect(resB.expense.rendimientoTramo, closeTo(3.0, 0.01));

      final finalSnap = await db.collection('vehiculos').doc(tractor.id).get();
      final finalVeh = VehicleModel.fromMap(finalSnap.data()!, finalSnap.id);
      expect(finalVeh.ultimoRendimientoReal, closeTo(3.0, 0.01));
      expect(finalVeh.ultimoLlenadoKm, 10900.0);
      expect(finalVeh.litrosParcialesAcumulados, 0.0); // Reiniciado tras Full Tank
    });

    test('rechaza carga con litros sobre 105% de la capacidad del estanque (CNT-033/CNT-035)', () async {
      final db = FakeFirebaseFirestore();
      final tractor = VehicleModel(
        id: 'VEH-CAP',
        idEmpresa: 'emp-b05b',
        patente: 'CAP600',
        capacidadEstanqueLitros: 600.0,
      );
      await db.collection('vehiculos').doc(tractor.id).set(tractor.toMap());
      final repo = TripRepository(firestore: db, currentUser: _makeDriver('drv-1', 'Chofer'));

      final badFill = ExpenseModel(
        id: 'EXP-OVER',
        idEmpresa: 'emp-b05b',
        idChofer: 'drv-1',
        idJornada: 'J-1',
        amount: 900000,
        type: 'Combustible',
        litros: 700.0, // > 600 * 1.05 = 630 L
        date: DateTime(2026, 12, 10),
        description: 'Error litros',
        status: 'Pendiente',
        vehicleId: tractor.id,
        destinoCombustible: 'CAMION',
      );

      await expectLater(
        () => repo.recordFuelExpense(expense: badFill, targetVehicle: tractor),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('B05B-3 — Separación en métricas, Fleet Summary y Matriz de Eficiencia (CNT-034, CNT-035)', () {
    test('FuelPerformanceService excluye diésel AUXILIAR del km/L del camión y lo reporta aparte en L/h', () {
      final truck = VehicleModel(
        id: 'VEH-FRIGO2',
        idEmpresa: 'emp-b05b',
        patente: 'AB-CD-12',
        capacidadEstanqueLitros: 500.0,
        rendimientoKmPorLitro: 3.0,
        tanqueCalibrado: true,
        ultimoLlenadoKm: 20000.0,
        ultimoLlenadoFecha: DateTime(2026, 12, 1, 8, 0),
        currentOdometer: 20300.0, // 300 km / 3.0 = 100 L consumidos => 400 L restantes
        tieneEquipoAuxiliar: true,
        capacidadEstanqueAuxiliar: 200.0,
        consumoHoraAuxiliar: 2.5,
        tanqueAuxiliarCalibrado: true,
        ultimoLlenadoFechaAuxiliar: DateTime(2026, 12, 1, 8, 0),
        ultimoLlenadoHorometroAuxiliar: 100.0,
        horometroActualAuxiliar: 140.0, // 40 h
      );

      final auxFull = ExpenseModel(
        id: 'EXP-AUX-1',
        idEmpresa: 'emp-b05b',
        idChofer: 'drv-1',
        idJornada: 'J-1',
        amount: 100000,
        type: 'Combustible',
        litros: 100.0,
        date: DateTime(2026, 12, 5, 10, 0),
        description: 'Carga Full Genset',
        status: 'Pagado',
        vehicleId: 'ABCD12', // Patente sin guiones
        destinoCombustible: 'AUXILIAR',
        isFullTank: true,
        rendimientoTramo: 2.5, // L/h — jamás debe mezclarse como km/L del tracto
      );

      final state = FuelPerformanceService.calculateVehicleTankState(
        vehicle: truck,
        vehicleExpenses: [auxFull],
        currentOdometer: truck.currentOdometer,
        currentDieselNeto: 800.0,
      );

      // El rendimiento del tracto NO se ve contaminado por el 2.5 L/h del auxiliar
      expect(state.lastRealRendimiento, isNull);
      expect(state.rendimientoEfectivo, closeTo(3.0, 0.01));
      expect(state.currentLitros, closeTo(400.0, 0.1));

      // El auxiliar sí reporta su L/h medido aparte
      expect(state.auxIsCalibrated, isTrue);
      expect(state.auxLastRealLph, closeTo(2.5, 0.01));
    });

    test('calculateFleetSummary excluye unidades sin calibrar de totalCap y déficit (CNT-034)', () {
      // 4 tractos de 600 L: 2 calibrados al 80% (480 L c/u = 960 L), 2 sin calibrar.
      // Debe dar 80.0% de flota calibrada y 240 L ($192.000) de déficit (NO 40% ni $1.152.000).
      VehicleModel makeCalibrated(String id, String pat) => VehicleModel(
            id: id,
            idEmpresa: 'emp-b05b',
            patente: pat,
            capacidadEstanqueLitros: 600.0,
            rendimientoKmPorLitro: 2.5,
            tanqueCalibrado: true,
            ultimoLlenadoKm: 10000.0,
            currentOdometer: 10300.0, // 300 / 2.5 = 120 L consumidos => 480 L (80%)
          );
      VehicleModel makeUncalibrated(String id, String pat) => VehicleModel(
            id: id,
            idEmpresa: 'emp-b05b',
            patente: pat,
            capacidadEstanqueLitros: 600.0,
            tanqueCalibrado: false,
          );

      final summary = FuelPerformanceService.calculateFleetSummary(
        vehicles: [
          makeCalibrated('v1', 'TR01'),
          makeCalibrated('v2', 'TR02'),
          makeUncalibrated('v3', 'TR03'),
          makeUncalibrated('v4', 'TR04'),
        ],
        allExpenses: const [],
        currentDieselNeto: 800.0,
      );

      expect(summary.totalVehicles, 4);
      expect(summary.calibratedVehicles, 2);
      expect(summary.totalFleetCapacityLitros, closeTo(1200.0, 0.01));
      expect(summary.totalFleetCurrentLitros, closeTo(960.0, 0.01));
      expect(summary.fleetAveragePercentage, closeTo(80.0, 0.1));
      expect(summary.litersToFullFleet, closeTo(240.0, 0.1));
      expect(summary.moneyNeededToFullClp, closeTo(192000.0, 1.0));
    });

    test('filtrado de eficiencia ignora viajes Cancelado/Programado (isRealizadoOperativo) y diésel AUXILIAR', () {
      final periodoInicio = DateTime(2026, 12, 1);
      final periodoFin = DateTime(2026, 12, 31, 23, 59, 59);
      final truck = VehicleModel(
        id: 'V-1',
        idEmpresa: 'emp-b05b',
        patente: 'ABCD12',
        rendimientoKmPorLitro: 3.5, // 85% = 2.975 km/L
      );

      final rawTrips = [
        TripModel(
          id: 'T-FIN',
          idEmpresa: 'emp-b05b',
          idChofer: 'drv-1',
          idJornada: 'J-1',
          origin: 'A',
          destination: 'B',
          client: 'C',
          cargoType: 'Contenedor',
          value: 200000,
          billingType: 'OS',
          mandante: 'C',
          comments: '',
          status: 'Finalizado',
          startDate: DateTime(2026, 12, 5),
          totalKm: 300,
        ),
        TripModel(
          id: 'T-CAN',
          idEmpresa: 'emp-b05b',
          idChofer: 'drv-1',
          idJornada: 'J-1',
          origin: 'A',
          destination: 'B',
          client: 'C',
          cargoType: 'Contenedor',
          value: 200000,
          billingType: 'OS',
          mandante: 'C',
          comments: '',
          status: 'Cancelado',
          startDate: DateTime(2026, 12, 6),
          totalKm: 10000,
        ),
        TripModel(
          id: 'T-PROG',
          idEmpresa: 'emp-b05b',
          idChofer: 'drv-1',
          idJornada: 'J-1',
          origin: 'A',
          destination: 'B',
          client: 'C',
          cargoType: 'Contenedor',
          value: 200000,
          billingType: 'OS',
          mandante: 'C',
          comments: '',
          status: 'Programado',
          startDate: DateTime(2026, 12, 7),
          totalKm: 10000,
        ),
      ];

      final rawExpenses = [
        // Carga AUXILIAR con 2.2 L/h (si no se excluye, 2.2 < 2.975 penalizaría -3 pts al chofer!)
        ExpenseModel(
          id: 'E-AUX',
          idEmpresa: 'emp-b05b',
          idChofer: 'drv-1',
          idJornada: 'J-1',
          amount: 90000,
          type: 'Combustible',
          litros: 80,
          date: DateTime(2026, 12, 10),
          description: 'Full Genset',
          status: 'Pagado',
          vehicleId: 'ABCD12',
          destinoCombustible: 'AUXILIAR',
          isFullTank: true,
          rendimientoTramo: 2.2,
        ),
      ];

      // Mismo filtro aplicado en DriverEfficiencyMatrixView y driverRoadMasterBundleProvider
      final operativoTrips = rawTrips.where((t) => t.isRealizadoOperativo).toList();
      final tractionFuel = rawExpenses
          .where((e) =>
              e.type.toLowerCase() == 'combustible' &&
              e.isFullTank &&
              e.destinoCombustible?.trim().toUpperCase() != 'AUXILIAR')
          .toList();

      expect(operativoTrips.map((t) => t.id), equals(['T-FIN']));
      expect(tractionFuel, isEmpty);

      final score = TmsBackbone.calculateRoadMasterScore(
        idChofer: 'drv-1',
        periodoInicio: periodoInicio,
        periodoFin: periodoFin,
        trips: operativoTrips,
        shifts: const [],
        fuelExpenses: tractionFuel,
        vehicles: [truck],
        incidencias: const [],
      );
      expect(score, 100);
    });
  });

  group('B05B-4 — Deduplicación de peajes y tarifa por categoría (CNT-036)', () {
    test('peaje manual registrado durante el viaje evita duplicación al cierre preservando COMPROBANTE_PEAJE', () async {
      final db = FakeFirebaseFirestore();
      final repo = TripRepository(
        firestore: db,
        currentUser: _makeDriver('drv-1', 'Juan Pérez'),
      );
      final tripStart = DateTime(2026, 12, 10, 9, 0);

      // 1) Peaje registrado manualmente en ExpenseFormScreen durante el viaje
      final manualToll = ExpenseModel(
        id: 'EXP-MANUAL-1',
        idEmpresa: 'emp-b05b',
        idChofer: 'drv-1',
        idJornada: 'JOR-1',
        tripId: 'TRIP-1',
        amount: 14800,
        type: 'Peaje',
        date: DateTime(2026, 12, 10, 10, 30),
        description: 'Peaje Agua Amarilla',
        status: 'Pendiente',
        vehicleId: 'ABCD12',
        isExento: false, // Incluso si llega false, repo fuerza exento + COMPROBANTE_PEAJE
      );

      final res1 = await repo.addTollExpenseIfNotDuplicate(
        expense: manualToll,
        isGpsPass: false,
        tripStartDate: tripStart,
      );
      expect(res1.saved, isTrue);
      expect(res1.expense!.isExento, isTrue);
      expect(res1.expense!.tipoDocumento, ExpenseModel.docComprobantePeaje);

      // 2) Al cerrar el viaje (EndTripDialog), intenta registrar el mismo peaje detectado por GPS
      final closureToll = ExpenseModel(
        id: 'EXP-TOLL-TRIP-1-P1-12345',
        idEmpresa: 'emp-b05b',
        idChofer: 'drv-1',
        idJornada: 'JOR-1',
        tripId: 'TRIP-1',
        amount: 14800,
        type: 'Peaje',
        date: DateTime(2026, 12, 10, 10, 0),
        description: 'Peaje: Agua Amarilla (Ruta Itata)',
        status: 'Pendiente',
        vehicleId: 'ABCD12',
        isExento: true,
        tipoDocumento: ExpenseModel.docComprobantePeaje,
      );

      final res2 = await repo.addTollExpenseIfNotDuplicate(
        expense: closureToll,
        sentido: 'Norte a Sur',
        isGpsPass: true,
        tripStartDate: tripStart,
      );
      expect(res2.saved, isFalse);
      expect(res2.duplicateOfId, 'EXP-MANUAL-1');
      expect(res2.message, TollSaveResult.duplicateNotice);

      final allGastos = await db.collection('gastos').get();
      expect(allGastos.docs.length, 1);
      expect(allGastos.docs.first.data()['isExento'], isTrue);
      expect(allGastos.docs.first.data()['tipoDocumento'], ExpenseModel.docComprobantePeaje);
    });

    test('peaje ida y vuelta por la misma plaza (>20 min / distinto sentido) guarda ambas pasadas sin falso duplicado', () async {
      final db = FakeFirebaseFirestore();
      final repo = TripRepository(
        firestore: db,
        currentUser: _makeDriver('drv-1', 'Juan Pérez'),
      );
      final tripStart = DateTime(2026, 12, 10, 8, 0);

      final ida = ExpenseModel(
        id: 'EXP-TOLL-IDA',
        idEmpresa: 'emp-b05b',
        idChofer: 'drv-1',
        idJornada: 'JOR-1',
        tripId: 'TRIP-RT',
        amount: 14800,
        type: 'Peaje',
        date: DateTime(2026, 12, 10, 10, 0),
        description: 'Peaje: Agua Amarilla',
        status: 'Pendiente',
        isExento: true,
        tipoDocumento: ExpenseModel.docComprobantePeaje,
      );
      final vuelta = ExpenseModel(
        id: 'EXP-TOLL-VUELTA',
        idEmpresa: 'emp-b05b',
        idChofer: 'drv-1',
        idJornada: 'JOR-1',
        tripId: 'TRIP-RT',
        amount: 14800,
        type: 'Peaje',
        date: DateTime(2026, 12, 10, 15, 0), // 5 horas después, sentido opuesto
        description: 'Peaje: Agua Amarilla',
        status: 'Pendiente',
        isExento: true,
        tipoDocumento: ExpenseModel.docComprobantePeaje,
      );

      final rIda = await repo.addTollExpenseIfNotDuplicate(
        expense: ida,
        sentido: 'Norte a Sur',
        isGpsPass: true,
        tripStartDate: tripStart,
      );
      final rVuelta = await repo.addTollExpenseIfNotDuplicate(
        expense: vuelta,
        sentido: 'Sur a Norte',
        isGpsPass: true,
        tripStartDate: tripStart,
      );

      expect(rIda.saved, isTrue);
      expect(rVuelta.saved, isTrue);

      final allGastos = await db.collection('gastos').get();
      expect(allGastos.docs.length, 2);
    });

    test('EndTripDialog.resolveTarifaForVehicle selecciona tarifa según categoriaPeaje del vehículo', () {
      final peaje = PuntoInfraestructuraModel(
        id: 'P1',
        nombre: 'Peaje Troncal',
        tipo: TipoPuntoInfraestructura.peaje,
        subtipo: 'Troncal',
        ruta: 'Ruta 5',
        lat: -36.8,
        lng: -73.0,
        radioMetros: 45,
        sentido: 'Bidireccional',
        tarifaCamionSimple: 7400,
        tarifaCamionPesado: 14800,
        creadoPor: 'ADMIN',
        createdAt: DateTime(2026, 1, 1),
      );
      final camion2Ejes = VehicleModel(
        id: 'V2',
        idEmpresa: 'emp-b05b',
        patente: 'TWO222',
        categoriaPeaje: 'camion_2_ejes',
      );
      final tractoPesado = VehicleModel(
        id: 'V6',
        idEmpresa: 'emp-b05b',
        patente: 'HEAV66',
        categoriaPeaje: 'camion_mas_2_ejes',
      );

      expect(EndTripDialog.resolveTarifaForVehicle(peaje, camion2Ejes), 7400.0);
      expect(EndTripDialog.resolveTarifaForVehicle(peaje, tractoPesado), 14800.0);
    });
  });

  group('B05B-5 — Jornadas, bloqueo En Ruta y ocupación segura en SmartUnitSelector (TODO B05B / CNT-036)', () {
    test('startShift marca ocupación en tracto y rampla, SmartUnitSelector advierte sin auto-seleccionar y endShift bloquea En Ruta y luego libera', () async {
      final db = FakeFirebaseFirestore();
      final tractor = VehicleModel(
        id: 'VEH-T1',
        idEmpresa: 'emp-b05b',
        patente: 'TRAC01',
        tipoUnidad: 'tractocamion',
        currentOdometer: 100000,
      );
      final tractor2 = VehicleModel(
        id: 'VEH-T2',
        idEmpresa: 'emp-b05b',
        patente: 'TRAC02',
        tipoUnidad: 'tractocamion',
        currentOdometer: 80000,
      );
      final trailer = VehicleModel(
        id: 'VEH-R1',
        idEmpresa: 'emp-b05b',
        patente: 'RAMP01',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Portacontenedor',
        tractoVinculadoPatente: 'TRAC01',
      );

      await db.collection('vehiculos').doc(tractor.id).set(tractor.toMap());
      await db.collection('vehiculos').doc(tractor2.id).set(tractor2.toMap());
      await db.collection('vehiculos').doc(trailer.id).set(trailer.toMap());

      final repoA = TripRepository(
        firestore: db,
        currentUser: _makeDriver('drv-a', 'Pedro Morales'),
      );

      // 1) Chofer A inicia jornada con TRAC01 + RAMP01
      final shiftA = ShiftModel(
        id: 'JOR-A1',
        idEmpresa: 'emp-b05b',
        idChofer: 'drv-a',
        patenteCamion: 'TRAC01',
        startTime: DateTime(2026, 12, 10, 8, 0),
        startOdometer: 100000,
        status: 'Activa',
      );
      await repoA.startShift(shiftA, driverName: 'Pedro Morales', trailerPlate: 'RAMP01');

      // 2) Chofer B consulta ocupación (rol CHOFER: lee solo vehiculos, sin leer usuarios/jornadas ajenas)
      final repoB = TripRepository(
        firestore: db,
        currentUser: _makeDriver('drv-b', 'Luis Soto'),
      );
      final occupiedForB = await repoB.getOccupiedTractorPlates(excludeDriverId: 'drv-b');
      expect(occupiedForB['TRAC01'], 'Pedro Morales');
      expect(occupiedForB['RAMP01'], 'Pedro Morales');
      expect(occupiedForB.containsKey('TRAC02'), isFalse);

      // Cargar vehículos actualizados desde Firestore
      final vehDocs = (await db.collection('vehiculos').get())
          .docs
          .map((d) => VehicleModel.fromMap(d.data(), d.id))
          .toList();

      // SmartUnitSelector detecta ocupación para Chofer B (tanto tracto como rampla) y JAMÁS auto-selecciona
      final tractorOptsB = SmartUnitSelectorLogic.sortMotorizedUnits(
        vehicles: vehDocs,
        habitualPlate: 'TRAC02',
        occupiedPlatesByDriver: occupiedForB,
        currentDriverUid: 'drv-b',
      );
      expect(SmartUnitSelectorLogic.pickDefaultTractor(tractorOptsB), isNull);
      final optT1 = tractorOptsB.firstWhere((o) => o.vehicle.patente == 'TRAC01');
      expect(optT1.isAvailable, isFalse);
      expect(optT1.blockReason, 'En uso por Pedro Morales');

      final trailerOptsB = SmartUnitSelectorLogic.sortTrailerOptions(
        vehicles: vehDocs,
        selectedTractorPlate: 'TRAC02',
        occupiedPlatesByDriver: occupiedForB,
        currentDriverUid: 'drv-b',
      );
      final optR1 = trailerOptsB.firstWhere((o) => o.vehicle.patente == 'RAMP01');
      expect(optR1.isAvailable, isFalse);
      expect(optR1.blockReason, 'En uso por Pedro Morales');
      expect(
        SmartUnitSelectorLogic.sortTrailersForTractor(
          vehicles: vehDocs,
          selectedTractorPlate: 'TRAC02',
          occupiedPlatesByDriver: occupiedForB,
          currentDriverUid: 'drv-b',
        ),
        isEmpty,
      );

      // 3) Con un viaje 'En Ruta' abierto, endShift BLOQUEA el cierre de jornada
      final openTrip = TripModel(
        id: 'TRIP-OPEN',
        idEmpresa: 'emp-b05b',
        idChofer: 'drv-a',
        idJornada: 'JOR-A1',
        origin: 'Coronel',
        destination: 'Chillán',
        client: 'Cliente X',
        cargoType: 'Contenedor',
        value: 250000,
        billingType: 'OS',
        mandante: 'Cliente X',
        comments: '',
        status: 'En Ruta',
        startDate: DateTime(2026, 12, 10, 9, 0),
        vehicleId: 'TRAC01',
      );
      await db.collection('viajes').doc(openTrip.id).set(openTrip.toMap());

      await expectLater(
        () => repoA.endShift('JOR-A1', 100250),
        throwsA(isA<StateError>()),
      );

      // 4) Finalizar el viaje y cerrar jornada: libera ocupación en tracto y rampla e idempotente en 2do llamado
      await db.collection('viajes').doc(openTrip.id).update({'status': 'Finalizado'});
      await repoA.endShift(
        'JOR-A1',
        100250,
        tripsKm: 240.0,
        totalGpsKm: 248.0,
        unregisteredKm: 10.0,
        odometerVariationPercent: 0.8,
      );

      final t1After = VehicleModel.fromMap(
        (await db.collection('vehiculos').doc(tractor.id).get()).data()!,
        tractor.id,
      );
      final r1After = VehicleModel.fromMap(
        (await db.collection('vehiculos').doc(trailer.id).get()).data()!,
        trailer.id,
      );
      expect(t1After.ocupadoPorUid, isNull);
      expect(t1After.jornadaActivaId, isNull);
      expect(t1After.currentOdometer, 100250.0);
      expect(r1After.ocupadoPorUid, isNull);
      expect(r1After.jornadaActivaId, isNull);

      // Segundo llamado a endShift es idempotente (no lanza error ni duplica cierre)
      await repoA.endShift('JOR-A1', 100250);
      final auditDocs = await db.collection('auditoria').get();
      expect(auditDocs.docs.length, 1);
    });
  });

  group('B05B-6 — Verificación firestore.rules: allowlist vehiculos.update y márgenes >= 5', () {
    test('vehiculos.update incluye exactamente los campos nuevos B05B y conserva topes y isOwner()', () {
      final rules = File('firestore.rules').readAsStringSync();

      // 1) Extraer bloque vehiculos
      const vehHeader = 'match /vehiculos/{docId} {';
      final vehStart = rules.indexOf(vehHeader);
      expect(vehStart, greaterThan(-1));
      final vehEnd = rules.indexOf('\n    }', vehStart);
      final vehBlock = rules.substring(vehStart, vehEnd + 6);

      const expectedNewAllowlistKeys = [
        'tanqueAuxiliarCalibrado',
        'ultimoLlenadoFechaAuxiliar',
        'ultimoLlenadoHorometroAuxiliar',
        'ultimoRendimientoAuxiliarLph',
        'litrosParcialesAcumulados',
        'litrosParcialesAuxiliarAcumulados',
        'ocupadoPorUid',
        'ocupadoPorNombre',
        'jornadaActivaId',
      ];
      for (final key in expectedNewAllowlistKeys) {
        expect(vehBlock, contains("'$key'"), reason: 'Falta $key en allowlist vehiculos.update');
      }

      // 2) Conteo real de claves y margen >= 5 en vehiculos (53 / 65), gastos (26 / 35), jornadas (17 / 25)
      final fullVehicle = VehicleModel(
        id: 'v1',
        idEmpresa: 'emp-b05b',
        patente: 'ABCD12',
        tieneEquipoAuxiliar: true,
        tanqueAuxiliarCalibrado: true,
        ultimoLlenadoFechaAuxiliar: DateTime(2026, 12, 10),
        ultimoLlenadoHorometroAuxiliar: 500,
        ultimoRendimientoAuxiliarLph: 2.5,
        litrosParcialesAcumulados: 50,
        litrosParcialesAuxiliarAcumulados: 20,
        ocupadoPorUid: 'drv-1',
        ocupadoPorNombre: 'Juan',
        jornadaActivaId: 'JOR-1',
      );
      expect(fullVehicle.toMap().length, 53);
      expect(65 - fullVehicle.toMap().length, greaterThanOrEqualTo(5));
      expect(vehBlock, contains('request.resource.data.keys().size() <= 65'));

      final fullExpense = ExpenseModel(
        id: 'e1',
        idEmpresa: 'emp-b05b',
        idChofer: 'drv-1',
        idJornada: 'JOR-1',
        tripId: 'T-1',
        amount: 14800,
        type: 'Peaje',
        litros: 100,
        date: DateTime(2026, 12, 10),
        description: 'Peaje Agua Amarilla',
        status: 'Pendiente',
        vehicleId: 'ABCD12',
        isExento: true,
        customIva: 0,
        tipoDocumento: ExpenseModel.docComprobantePeaje,
        regimenCombustible: ExpenseModel.regimenCamion,
        iepdFactura: 0,
        peajeFingerprint: 'trip:T-1|agua_amarilla',
      );
      expect(fullExpense.toMap().length, 26);
      expect(35 - fullExpense.toMap().length, greaterThanOrEqualTo(5));

      const gastosHeader = 'match /gastos/{docId} {';
      final gastosStart = rules.indexOf(gastosHeader);
      final gastosEnd = rules.indexOf('\n    }', gastosStart);
      final gastosBlock = rules.substring(gastosStart, gastosEnd + 6);
      expect(gastosBlock, contains('request.resource.data.keys().size() <= 35'));
      expect(gastosBlock, contains('isOwner()'));
      expect(gastosBlock, contains('request.resource.data.amount > 0'));
      expect(gastosBlock, contains('request.resource.data.litros <= 2000'));

      final fullShift = ShiftModel(
        id: 'sh1',
        idEmpresa: 'emp-b05b',
        idChofer: 'drv-1',
        patenteCamion: 'ABCD12',
        startTime: DateTime(2026, 12, 10, 8, 0),
        endTime: DateTime(2026, 12, 10, 17, 0),
        startOdometer: 100000,
        endOdometer: 100300,
        status: 'Cerrada',
        tripsKm: 290,
        totalGpsKm: 295,
        unregisteredKm: 10,
        unregisteredReason: 'Retorno a Base vacío',
        odometerVariationPercent: 1.6,
        horasConduccion: 6.0,
        horasEspera: 2.0,
        horasDescanso: 1.0,
        segmentosActividad: [
          ShiftActivitySegment(
            tipo: ShiftActivitySegment.conduccion,
            inicio: DateTime(2026, 12, 10, 8, 0),
            fin: DateTime(2026, 12, 10, 14, 0),
          ),
        ],
      );
      expect(fullShift.toMap().length, 17);
      expect(25 - fullShift.toMap().length, greaterThanOrEqualTo(5));

      const jornadasHeader = 'match /jornadas/{docId} {';
      final jornadasStart = rules.indexOf(jornadasHeader);
      final jornadasEnd = rules.indexOf('\n    }', jornadasStart);
      final jornadasBlock = rules.substring(jornadasStart, jornadasEnd + 6);
      expect(jornadasBlock, contains('request.resource.data.keys().size() <= 25'));
      expect(jornadasBlock, contains('isOwner()'));
    });
  });
}

