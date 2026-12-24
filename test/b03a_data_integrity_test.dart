import 'dart:io';

import 'package:bitacora/core/utils/chilean_financial_calculator.dart';
import 'package:bitacora/core/utils/number_utils.dart';
import 'package:bitacora/core/utils/tms_backbone.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/driver/domain/services/cabin_routing_service.dart';
import 'package:bitacora/features/trips/data/repositories/trip_repository.dart';
import 'package:bitacora/features/trips/domain/models/trip_milestone.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const empId = 'emp-b03a';
  const driverUid = 'chofer-b03a';

  TripModel makeTrip({
    String id = 'T-1',
    String status = 'Finalizado',
    String tipoMovimiento = 'operativo',
    double value = 350000,
    double totalKm = 200,
    String? vehicleId = 'JH-BZ-64',
    DateTime? startDate,
    String? hitoActual,
    List<Map<String, dynamic>>? tramos,
    List<Map<String, dynamic>>? tramosRelevo,
    bool odometerApplied = false,
  }) {
    return TripModel(
      id: id,
      idEmpresa: empId,
      idChofer: driverUid,
      idJornada: 'J-1',
      origin: 'BASE',
      destination: 'PUERTO CORONEL',
      puntoDescarga: 'PUERTO CORONEL',
      client: 'FORSAC CHILLAN',
      mandante: 'FORSAC',
      cargoType: 'completo',
      value: value,
      billingType: 'OS',
      comments: '',
      status: status,
      tipoMovimiento: tipoMovimiento,
      startDate: startDate ?? DateTime(2026, 12, 10, 9, 0),
      totalKm: totalKm,
      vehicleId: vehicleId,
      hitoActual: hitoActual,
      tramos: tramos,
      tramosRelevo: tramosRelevo,
      odometerApplied: odometerApplied,
    );
  }

  group('B03A — 1. CNT-001 startDate ISO-8601 local y lectura defensiva', () {
    test('serializeStartDate retorna ISO-8601 local sin sufijo Z y fromMap lee String y Timestamp', () {
      final localDt = DateTime(2026, 12, 12, 23, 30, 15, 123);
      final serializedLocal = TripModel.serializeStartDate(localDt);
      expect(serializedLocal.endsWith('Z'), isFalse);
      expect(serializedLocal, equals('2026-12-12T23:30:15.123'));

      final utcDt = DateTime.utc(2026, 12, 13, 1, 30, 0);
      final serializedFromUtc = TripModel.serializeStartDate(utcDt);
      expect(serializedFromUtc.endsWith('Z'), isFalse);
      expect(DateTime.parse(serializedFromUtc), equals(utcDt.toLocal()));

      final fromIso = TripModel.fromMap({
        'idEmpresa': empId,
        'idChofer': driverUid,
        'idJornada': 'J-1',
        'origin': 'BASE',
        'destination': 'PUERTO',
        'status': 'Finalizado',
        'startDate': '2026-12-12T22:45:00.000',
        'cargoType': 'completo',
        'client': 'CLI',
        'mandante': 'CLI',
        'value': 100000,
        'billingType': 'OS',
        'comments': '',
      }, 'doc-iso');
      expect(fromIso.startDate, equals(DateTime(2026, 12, 12, 22, 45)));

      final tsDate = DateTime(2026, 12, 11, 14, 20, 0);
      final fromTs = TripModel.fromMap({
        'idEmpresa': empId,
        'idChofer': driverUid,
        'idJornada': 'J-1',
        'origin': 'BASE',
        'destination': 'PUERTO',
        'status': 'Finalizado',
        'startDate': Timestamp.fromDate(tsDate),
        'cargoType': 'completo',
        'client': 'CLI',
        'mandante': 'CLI',
        'value': 100000,
        'billingType': 'OS',
        'comments': '',
      }, 'doc-ts');
      expect(fromTs.startDate, equals(tsDate));
    });

    test('iniciarViajeProgramado escribe startDate como String ISO local y startedAtServer como Timestamp', () async {
      SharedPreferences.setMockInitialValues({});
      final db = FakeFirebaseFirestore();
      final user = UserModel(
        uid: driverUid,
        idEmpresa: empId,
        email: 'chofer@test.cl',
        nombre: 'Juan Chofer',
        rol: 'CHOFER',
      );
      final repo = TripRepository(firestore: db, currentUser: user);
      await db.collection('vehiculos').doc('${empId}_JHBZ64').set(
        VehicleModel(id: '${empId}_JHBZ64', idEmpresa: empId, patente: 'JH-BZ-64').toMap(),
      );
      final scheduled = makeTrip(
        id: 'T-PROG-1',
        status: 'Programado',
        hitoActual: TripMilestone.asignado.persistedValue,
      );
      await db.collection('viajes').doc(scheduled.id).set(scheduled.toMap());

      await repo.iniciarViajeProgramado(
        tripId: scheduled.id,
        idJornada: 'J-ACTIVA',
        vehicleId: 'JH-BZ-64',
      );

      final updated = (await db.collection('viajes').doc(scheduled.id).get()).data()!;
      expect(updated['startDate'], isA<String>());
      expect((updated['startDate'] as String).endsWith('Z'), isFalse);
      expect(updated['startedAtServer'], isA<Timestamp>());
      expect(updated['hitoActual'], equals(TripMilestone.enRutaOrigen.persistedValue));
    });
  });

  group('B03A — 2. CNT-002 TripModel.isRealizadoOperativo y exclusión de no realizados', () {
    test('isRealizadoOperativo es true solo para operativo en estados realizados', () {
      for (final st in const ['Finalizado', 'Liquidada', 'Facturada', 'Pagada']) {
        expect(makeTrip(status: st, tipoMovimiento: 'operativo').isRealizadoOperativo, isTrue,
            reason: 'operativo + $st debe ser true');
      }

      for (final st in const ['Borrador', 'Programado', 'En Ruta', 'Cancelado', 'Pendiente_Aprobacion']) {
        expect(makeTrip(status: st, tipoMovimiento: 'operativo').isRealizadoOperativo, isFalse,
            reason: 'operativo + $st debe ser false');
      }

      expect(makeTrip(status: 'Finalizado', tipoMovimiento: 'retiro_anticipado').isRealizadoOperativo, isFalse);
      expect(makeTrip(status: 'Finalizado', tipoMovimiento: 'traslado_mantenimiento').isRealizadoOperativo, isFalse);
    });

    test('calculateCompanySummary, resolveTripCommission, viáticos y RoadMaster excluyen Cancelado y Programado', () {
      final config = CompanyConfigModel(
        idEmpresa: empId,
        porcentajeComision: 10.0,
        tasaPPM: 1.5,
        valorUTM: 68000,
      );
      final driver = UserModel(
        uid: driverUid,
        idEmpresa: empId,
        email: 'chofer@test.cl',
        nombre: 'Juan Chofer',
        rol: 'CHOFER',
        sueldoBase: 500000,
        montoViaticoLocal: 6500,
        montoViaticoLargo: 10000,
      );

      final trips = [
        makeTrip(id: 'T-OK', status: 'Finalizado', value: 400000, totalKm: 150),
        makeTrip(id: 'T-CANCEL', status: 'Cancelado', value: 450000, totalKm: 200),
        makeTrip(id: 'T-PROG', status: 'Programado', value: 500000, totalKm: 250),
        makeTrip(id: 'T-DRAFT', status: 'Borrador', value: 300000, totalKm: 100),
        makeTrip(id: 'T-ROUTE', status: 'En Ruta', value: 350000, totalKm: 120),
        makeTrip(id: 'T-RETIRO', status: 'Finalizado', tipoMovimiento: 'retiro_anticipado', value: 200000, totalKm: 50),
      ];

      final summary = ChileanFinancialCalculator.calculateCompanySummary(
        allDrivers: [driver],
        monthlyTrips: trips,
        directExpenses: const [],
        config: config,
      );

      expect(summary['ingresosNetos'], closeTo(400000.0, 0.01));
      expect(summary['ivaDebito'], closeTo(400000.0 * 0.19, 0.01));
      expect(summary['ppmObligatorio'], closeTo(400000.0 * 0.015, 0.01));
      // KM flota suma solo viajes con estado realizado (T-OK 150 + T-RETIRO 50 = 200)
      expect(summary['totalKmFlota'], closeTo(200.0, 0.01));

      expect(
        ChileanFinancialCalculator.resolveTripCommission(trip: trips[1], config: config, driver: driver),
        equals(0.0),
      );
      expect(
        ChileanFinancialCalculator.resolveTripCommission(trip: trips[2], config: config, driver: driver),
        equals(0.0),
      );

      final viaticos = TmsBackbone.calculateTripsViaticos(
        trips: trips,
        driver: driver,
        config: config,
      );
      expect(viaticos.total, equals(10000.0));
      expect(viaticos.perTrip['T-CANCEL'], equals(0.0));
      expect(viaticos.perTrip['T-PROG'], equals(0.0));

      // 15 viajes cancelados NO deben otorgar bonificación de excelencia en Road Master Score
      final cancelledTrips = List.generate(
        15,
        (i) => makeTrip(id: 'C-$i', status: 'Cancelado', totalKm: 1000),
      );
      final scoreWithOnlyCancelled = TmsBackbone.calculateRoadMasterScore(
        idChofer: driverUid,
        periodoInicio: DateTime(2026, 12, 1),
        periodoFin: DateTime(2026, 12, 31),
        trips: cancelledTrips,
        shifts: const [],
        fuelExpenses: const [],
        vehicles: const [],
        incidencias: const [],
      );
      // Base 100 sin penalizaciones sigue en 100, pero con 1 incidencia (-5 -> 95) no debe recibir +5
      expect(scoreWithOnlyCancelled, equals(100));
    });
  });

  group('B03A — 3. CNT-006 NumberUtils parseo chileno estricto', () {
    test('parseClpInt maneja miles chilenos, prefijos, negativos controlados y rechaza decimales con punto', () {
      expect(NumberUtils.parseClpInt('150000'), equals(150000));
      expect(NumberUtils.parseClpInt('150.000'), equals(150000));
      expect(NumberUtils.parseClpInt('1.200.000'), equals(1200000));
      expect(NumberUtils.parseClpInt('\$ 185.000'), equals(185000));
      expect(NumberUtils.parseClpInt('CLP 1.250.000'), equals(1250000));
      expect(NumberUtils.parseClpInt('150.000,50'), equals(150001));
      expect(NumberUtils.parseClpInt('-5.000'), isNull);
      expect(NumberUtils.parseClpInt('-5000'), isNull);
      expect(NumberUtils.parseClpInt('-5.000', allowNegative: true), equals(-5000));
      expect(NumberUtils.parseClpInt('-5000', allowNegative: true), equals(-5000));
      expect(NumberUtils.parseClpInt('150.5'), isNull);
      expect(NumberUtils.parseClpInt('12.5'), isNull);
      expect(NumberUtils.parseClpInt('0.125'), isNull);
      expect(NumberUtils.parseClpInt('1.20.000'), isNull);
      expect(NumberUtils.parseClpInt(''), isNull);
    });

    test('parseClDecimal y tryParseDouble resuelven comas, puntos de miles y decimales ambiguos', () {
      expect(NumberUtils.parseClDecimal('10,58'), closeTo(10.58, 1e-9));
      expect(NumberUtils.parseClDecimal('120,5'), closeTo(120.5, 1e-9));
      expect(NumberUtils.parseClDecimal('120.5'), closeTo(120.5, 1e-9));
      expect(NumberUtils.parseClDecimal('10.58'), closeTo(10.58, 1e-9));
      expect(NumberUtils.parseClDecimal('950.5'), closeTo(950.5, 1e-9));
      expect(NumberUtils.parseClDecimal('0.125'), closeTo(0.125, 1e-9));
      expect(NumberUtils.parseClDecimal('1.200'), closeTo(1200.0, 1e-9));
      expect(NumberUtils.parseClDecimal('150.000'), closeTo(150000.0, 1e-9));
      expect(NumberUtils.parseClDecimal('1.200.000'), closeTo(1200000.0, 1e-9));
      expect(NumberUtils.parseClDecimal('1.234,56'), closeTo(1234.56, 1e-9));
      expect(NumberUtils.parseClDecimal('1,234.56'), closeTo(1234.56, 1e-9));
      expect(NumberUtils.parseClDecimal('-5.000'), isNull);
      expect(NumberUtils.parseClDecimal('-5.000', allowNegative: true), closeTo(-5000.0, 1e-9));

      expect(NumberUtils.tryParseDouble('-5.000'), isNull);
      expect(NumberUtils.tryParseDouble('-5.000', allowNegative: true), closeTo(-5000.0, 1e-9));
      expect(NumberUtils.tryParseDouble('10,58'), closeTo(10.58, 1e-9));
      expect(NumberUtils.tryParseDouble('1.234,56'), closeTo(1234.56, 1e-9));
    });

    test('DecimalTextInputFormatter permite puntos de miles y coma decimal chilena', () {
      const formatter = DecimalTextInputFormatter();
      const empty = TextEditingValue.empty;

      final thousands = formatter.formatEditUpdate(
        empty,
        const TextEditingValue(text: '1.200.000'),
      );
      expect(thousands.text, equals('1.200.000'));

      final decimal = formatter.formatEditUpdate(
        empty,
        const TextEditingValue(text: '1.234,56'),
      );
      expect(decimal.text, equals('1.234,56'));

      final rejectedNeg = formatter.formatEditUpdate(
        empty,
        const TextEditingValue(text: '-5000'),
      );
      expect(rejectedNeg.text, equals(''));
    });
  });

  group('B03A — 4. ARQ-004 enum TripMilestone único y sincronización de tramos', () {
    test('fromRaw, isInTramoT2, isInFaena, shouldHighlightFinish y secuencia estricta sin retrocesos', () {
      final transitoDest = TripMilestone.fromRaw('En Tránsito a Destino');
      expect(transitoDest, equals(TripMilestone.enRutaDestino));
      expect(transitoDest.isInTramoT2, isTrue);
      expect(transitoDest.next, equals(TripMilestone.enDestinoDescarga));
      expect(CabinMissionSegments.isHitoInTramoT2('En Tránsito a Destino'), isTrue);

      final plantaCarga = TripMilestone.fromRaw('En Planta / Carga');
      expect(plantaCarga, equals(TripMilestone.enFaenaCarga));
      expect(plantaCarga.isInFaena, isTrue);
      expect(plantaCarga.isInTramoT2, isFalse);
      expect(plantaCarga.next, equals(TripMilestone.enRutaDestino));

      final llegada = TripMilestone.fromRaw('Llegada a Destino (Descarga)');
      expect(llegada, equals(TripMilestone.enDestinoDescarga));
      expect(llegada.shouldHighlightFinish, isTrue);
      expect(TripMilestone.retornoBase.shouldHighlightFinish, isTrue);
      expect(TripMilestone.enRutaDestino.shouldHighlightFinish, isFalse);

      // Secuencia estricta sin retrocesos desde asignado hasta finalizado
      final sequence = <TripMilestone>[];
      TripMilestone? cursor = TripMilestone.asignado;
      while (cursor != null) {
        sequence.add(cursor);
        cursor = cursor.next;
      }
      expect(
        sequence,
        equals([
          TripMilestone.asignado,
          TripMilestone.enRutaOrigen,
          TripMilestone.enFaenaCarga,
          TripMilestone.enRutaDestino,
          TripMilestone.enDestinoDescarga,
          TripMilestone.retornoBase,
          TripMilestone.finalizado,
        ]),
      );
    });

    test('addIntermediateStopToActiveTrip preserva hitoActual y registrarHito sincroniza tramos[].estado', () async {
      SharedPreferences.setMockInitialValues({});
      final db = FakeFirebaseFirestore();
      final user = UserModel(
        uid: driverUid,
        idEmpresa: empId,
        email: 'chofer@test.cl',
        nombre: 'Juan Chofer',
        rol: 'CHOFER',
      );
      final repo = TripRepository(firestore: db, currentUser: user);

      final trip = makeTrip(
        id: 'T-HITO-1',
        status: 'En Ruta',
        hitoActual: TripMilestone.enFaenaCarga.persistedValue,
        tramos: [
          {'id': 'tramo_1', 'tipo': 'posicionamiento_vacio', 'destino': 'FORSAC', 'estado': 'en_ruta'},
          {'id': 'tramo_2', 'tipo': 'cargado', 'destino': 'PUERTO CORONEL', 'estado': 'pendiente'},
        ],
      );
      await db.collection('viajes').doc(trip.id).set(trip.toMap());

      await repo.addIntermediateStopToActiveTrip(
        tripId: trip.id,
        stopName: 'MASISA SAN PEDRO',
        currentTrip: trip,
      );

      final afterStop = (await db.collection('viajes').doc(trip.id).get()).data()!;
      expect(afterStop['hitoActual'], equals(TripMilestone.enFaenaCarga.persistedValue));
      expect((afterStop['paradasIntermedias'] as List), contains('MASISA SAN PEDRO'));

      await repo.registrarHito(trip.id, 'En Tránsito a Destino');
      final afterT2 = (await db.collection('viajes').doc(trip.id).get()).data()!;
      expect(afterT2['hitoActual'], equals(TripMilestone.enRutaDestino.persistedValue));
      final tramosAfterT2 = List<Map<String, dynamic>>.from(afterT2['tramos'] as List);
      expect(tramosAfterT2.first['estado'], equals('completado'));
      expect(tramosAfterT2.last['estado'], equals('en_ruta'));
    });
  });

  group('B03A — 5. CNT-039 y SEC-032 Odómetro atómico idempotente y auditoría serverTimestamp', () {
    test('endTripWithGuide incrementa currentOdometer exactamente 1x y una segunda invocación no vuelve a sumar', () async {
      SharedPreferences.setMockInitialValues({});
      final db = FakeFirebaseFirestore();
      final user = UserModel(
        uid: driverUid,
        idEmpresa: empId,
        email: 'chofer@test.cl',
        nombre: 'Juan Chofer',
        rol: 'CHOFER',
      );
      final repo = TripRepository(firestore: db, currentUser: user);

      await db.collection('vehiculos').doc('VEH-1').set({
        'idEmpresa': empId,
        'patente': 'JH-BZ-64',
        'currentOdometer': 150000.0,
      });

      final trip = makeTrip(
        id: 'T-ODO-1',
        status: 'En Ruta',
        vehicleId: 'JH-BZ-64',
        totalKm: 0,
        hitoActual: TripMilestone.enDestinoDescarga.persistedValue,
        tramos: [
          {'id': 'tramo_1', 'tipo': 'posicionamiento_vacio', 'estado': 'completado'},
          {'id': 'tramo_2', 'tipo': 'cargado', 'estado': 'en_ruta'},
        ],
        odometerApplied: false,
      );
      await db.collection('viajes').doc(trip.id).set(trip.toMap());

      await repo.endTripWithGuide(
        trip.id,
        'GUIA-1001',
        totalKm: 350.0,
        vehicleId: 'JH-BZ-64',
      );

      final vehAfter1 = (await db.collection('vehiculos').doc('VEH-1').get()).data()!;
      final tripAfter1 = (await db.collection('viajes').doc(trip.id).get()).data()!;
      expect((vehAfter1['currentOdometer'] as num).toDouble(), closeTo(150350.0, 0.01));
      expect(tripAfter1['odometerApplied'], isTrue);
      expect((tripAfter1['odometerKmApplied'] as num).toDouble(), closeTo(350.0, 0.01));
      expect(tripAfter1['hitoActual'], equals(TripMilestone.finalizado.persistedValue));
      final tramosAfter = List<Map<String, dynamic>>.from(tripAfter1['tramos'] as List);
      expect(tramosAfter.every((t) => t['estado'] == 'completado'), isTrue);

      // Segunda invocación sobre viaje ya Finalizado (ARQ-001 + idempotencia):
      // aborta con StateError y NO vuelve a incrementar currentOdometer
      await expectLater(
        () => repo.endTripWithGuide(
          trip.id,
          'GUIA-1001',
          totalKm: 350.0,
          vehicleId: 'JH-BZ-64',
        ),
        throwsStateError,
      );

      final vehAfter2 = (await db.collection('vehiculos').doc('VEH-1').get()).data()!;
      expect((vehAfter2['currentOdometer'] as num).toDouble(), closeTo(150350.0, 0.01));

      // SEC-032: auditoría registrada con Timestamp de servidor
      final auditSnap = await db.collection('auditoria').get();
      expect(auditSnap.docs, isNotEmpty);
      expect(auditSnap.docs.first.data()['fecha'], isA<Timestamp>());
    });

    test('cierre con relevo acredita únicamente kmTramoB al Tracto B', () async {
      SharedPreferences.setMockInitialValues({});
      final db = FakeFirebaseFirestore();
      final user = UserModel(
        uid: driverUid,
        idEmpresa: empId,
        email: 'chofer@test.cl',
        nombre: 'Chofer B',
        rol: 'CHOFER',
      );
      final repo = TripRepository(firestore: db, currentUser: user);

      await db.collection('vehiculos').doc('VEH-B').set({
        'idEmpresa': empId,
        'patente': 'TR-AC-02',
        'currentOdometer': 200000.0,
      });

      final relayTrip = makeTrip(
        id: 'T-RELAY-1',
        status: 'En Ruta',
        vehicleId: 'TR-AC-02',
        tramosRelevo: [
          {
            'conductorId': 'chofer-a',
            'patenteTracto': 'TR-AC-01',
            'kmRecorridos': 120.0,
            'estadoTramo': 'cerrado_relevo',
          },
          {
            'conductorId': driverUid,
            'patenteTracto': 'TR-AC-02',
            'kmRecorridos': 0.0,
            'estadoTramo': 'en_curso_relevo',
          },
        ],
      );
      await db.collection('viajes').doc(relayTrip.id).set(relayTrip.toMap());

      await repo.endTripWithGuide(
        relayTrip.id,
        'GUIA-2002',
        totalKm: 300.0,
        vehicleId: 'TR-AC-02',
      );

      final vehB = (await db.collection('vehiculos').doc('VEH-B').get()).data()!;
      final closedTrip = (await db.collection('viajes').doc(relayTrip.id).get()).data()!;
      expect((vehB['currentOdometer'] as num).toDouble(), closeTo(200180.0, 0.01));
      expect(closedTrip['odometerApplied'], isTrue);
      expect((closedTrip['odometerKmApplied'] as num).toDouble(), closeTo(180.0, 0.01));
    });
  });

  group('B03A — 6. Script de migración startDate (dry-run por defecto)', () {
    test('scripts/migrate_startdate_to_iso.js existe y usa --apply y America/Santiago', () {
      final scriptFile = File('scripts/migrate_startdate_to_iso.js');
      expect(scriptFile.existsSync(), isTrue);

      final content = scriptFile.readAsStringSync();
      expect(content, contains('--apply'));
      expect(content, contains('America/Santiago'));
      expect(content, contains('startedAtServer'));
      expect(content, contains('450'));
    });
  });
}

