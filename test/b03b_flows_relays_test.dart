import 'dart:convert';
import 'dart:io';

import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/domain/models/incidencia_model.dart';
import 'package:bitacora/features/admin/domain/models/liquidacion_model.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/trips/data/repositories/trip_repository.dart';
import 'package:bitacora/features/trips/domain/models/trip_milestone.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/viatico_model.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const empId = 'emp-b03b';
  const adminUid = 'admin-1';
  const driverAUid = 'chofer-a';
  const driverBUid = 'chofer-b';

  UserModel makeUser({required String uid, String rol = 'CHOFER', String nombre = 'Usuario'}) {
    return UserModel(
      uid: uid,
      idEmpresa: empId,
      email: '$uid@test.cl',
      nombre: nombre,
      rol: rol,
    );
  }

  TripModel makeTrip({
    required String id,
    String idChofer = driverAUid,
    String idJornada = 'J-1',
    String status = 'En Ruta',
    String? vehicleId = 'AA-BB-11',
    double? totalKm = 0,
    double value = 450000,
    DateTime? startDate,
    List<String> participantesUids = const [],
    List<Map<String, dynamic>>? tramosRelevo,
    bool odometerApplied = false,
  }) {
    return TripModel(
      id: id,
      idEmpresa: empId,
      idChofer: idChofer,
      idJornada: idJornada,
      origin: 'BASE',
      destination: 'PUERTO CORONEL',
      status: status,
      startDate: startDate ?? DateTime(2026, 12, 10, 9, 0),
      cargoType: 'completo',
      client: 'CMPC',
      mandante: 'MEDLOG',
      value: value,
      billingType: 'OS',
      totalKm: totalKm,
      vehicleId: vehicleId,
      comments: '',
      hitoActual: TripMilestone.enRutaOrigen.persistedValue,
      participantesUids: participantesUids,
      tramosRelevo: tramosRelevo,
      odometerApplied: odometerApplied,
    );
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('B03B-1 — ARQ-001: Blindaje de anulación y cierre transaccional', () {
    test('endTripWithGuide aborta si status == Cancelado o idChofer != uid sin incrementar currentOdometer', () async {
      final db = FakeFirebaseFirestore();
      final repoA = TripRepository(firestore: db, currentUser: makeUser(uid: driverAUid));

      await db.collection('vehiculos').doc('VEH-A').set({
        'idEmpresa': empId,
        'patente': 'AA-BB-11',
        'currentOdometer': 100000.0,
      });

      final cancelledTrip = makeTrip(id: 'T-CANCEL-1', status: 'Cancelado');
      await db.collection('viajes').doc(cancelledTrip.id).set(cancelledTrip.toMap());

      await expectLater(
        () => repoA.endTripWithGuide(cancelledTrip.id, 'G-1', totalKm: 250.0, vehicleId: 'AA-BB-11'),
        throwsStateError,
      );

      final vehAfterCancel = (await db.collection('vehiculos').doc('VEH-A').get()).data()!;
      expect((vehAfterCancel['currentOdometer'] as num).toDouble(), closeTo(100000.0, 0.01));
      final tripAfterCancel = (await db.collection('viajes').doc(cancelledTrip.id).get()).data()!;
      expect(tripAfterCancel['status'], equals('Cancelado'));

      // Viaje En Ruta pero asignado a Chofer B: Chofer A no puede cerrarlo con isAdminOverride: false
      final otherDriverTrip = makeTrip(id: 'T-OTHER-1', idChofer: driverBUid, status: 'En Ruta');
      await db.collection('viajes').doc(otherDriverTrip.id).set(otherDriverTrip.toMap());

      await expectLater(
        () => repoA.endTripWithGuide(otherDriverTrip.id, 'G-2', totalKm: 200.0, vehicleId: 'AA-BB-11'),
        throwsStateError,
      );
      final vehAfterOther = (await db.collection('vehiculos').doc('VEH-A').get()).data()!;
      expect((vehAfterOther['currentOdometer'] as num).toDouble(), closeTo(100000.0, 0.01));
    });

    test('endTripWithGuide permite cierre con isAdminOverride: true sobre En Ruta', () async {
      final db = FakeFirebaseFirestore();
      final adminRepo = TripRepository(
        firestore: db,
        currentUser: makeUser(uid: adminUid, rol: 'ADMIN', nombre: 'Admin Ops'),
      );

      await db.collection('vehiculos').doc('VEH-A').set({
        'idEmpresa': empId,
        'patente': 'AA-BB-11',
        'currentOdometer': 100000.0,
      });

      final trip = makeTrip(id: 'T-ADMIN-CLOSE', idChofer: driverAUid, status: 'En Ruta');
      await db.collection('viajes').doc(trip.id).set(trip.toMap());

      await adminRepo.endTripWithGuide(
        trip.id,
        'G-ADMIN-99',
        totalKm: 180.0,
        vehicleId: 'AA-BB-11',
        isAdminOverride: true,
      );

      final closedData = (await db.collection('viajes').doc(trip.id).get()).data()!;
      final vehData = (await db.collection('vehiculos').doc('VEH-A').get()).data()!;
      expect(closedData['status'], equals('Finalizado'));
      expect(closedData['odometerApplied'], isTrue);
      expect((vehData['currentOdometer'] as num).toDouble(), closeTo(100180.0, 0.01));
    });

    test('AdminRepository.anularDespacho rechaza motivo vacío o < 5 chars y audita con motivo válido', () async {
      final db = FakeFirebaseFirestore();
      final adminRepo = AdminRepository(db: db);

      final trip = makeTrip(id: 'T-ANULAR-1', status: 'Programado');
      await db.collection('viajes').doc(trip.id).set(trip.toMap());

      await expectLater(
        () => adminRepo.anularDespacho(tripId: trip.id, motivo: '', adminUid: adminUid),
        throwsArgumentError,
      );
      await expectLater(
        () => adminRepo.anularDespacho(tripId: trip.id, motivo: 'abc', adminUid: adminUid),
        throwsArgumentError,
      );

      await adminRepo.anularDespacho(
        tripId: trip.id,
        motivo: 'Cliente suspendió faena de carga',
        adminUid: adminUid,
        adminNombre: 'Jefe Operaciones',
        idEmpresa: empId,
      );

      final cancelled = (await db.collection('viajes').doc(trip.id).get()).data()!;
      expect(cancelled['status'], equals('Cancelado'));
      expect(cancelled['hitoActual'], equals(TripMilestone.cancelado.persistedValue));
      expect(cancelled['canceladoPor'], equals(adminUid));
      expect(cancelled['canceladoAt'], isA<Timestamp>());
      expect(cancelled['motivoCancelacion'], equals('Cliente suspendió faena de carga'));

      final audits = await db.collection('auditoria').get();
      expect(audits.docs, isNotEmpty);
      expect(audits.docs.first.data()['accion'], equals('ANULACION_DESPACHO'));
      expect(audits.docs.first.data()['fecha'], isA<Timestamp>());
    });
  });

  group('B03B-2 — ARQ-002: Relevos en ruta, odómetro Tramo A/B y doble consulta participantesUids', () {
    test('registrarRelevoViaje acredita 1x kmTramoA al Tracto A, watchActiveTrips muestra viaje a Chofer B y cierre acredita 1x kmTramoB al Tracto B', () async {
      final db = FakeFirebaseFirestore();
      final adminRepo = AdminRepository(db: db);
      final repoA = TripRepository(firestore: db, currentUser: makeUser(uid: driverAUid, nombre: 'Chofer A'));
      final repoB = TripRepository(firestore: db, currentUser: makeUser(uid: driverBUid, nombre: 'Chofer B'));

      await db.collection('vehiculos').doc('VEH-A').set({
        'idEmpresa': empId,
        'patente': 'TR-AC-01',
        'currentOdometer': 150000.0,
      });
      await db.collection('vehiculos').doc('VEH-B').set({
        'idEmpresa': empId,
        'patente': 'TR-AC-02',
        'currentOdometer': 200000.0,
      });

      final trip = makeTrip(
        id: 'T-REL-1',
        idChofer: driverAUid,
        idJornada: 'JORNADA-A',
        status: 'En Ruta',
        vehicleId: 'TR-AC-01',
        participantesUids: [driverAUid],
      );
      await db.collection('viajes').doc(trip.id).set(trip.toMap());

      // Registrar relevo con kmTramoA = 120 km (sin jornada activa previa para B)
      await adminRepo.registrarRelevoViaje(
        tripId: trip.id,
        idEmpresa: empId,
        conductorAId: driverAUid,
        conductorANombre: 'Chofer A',
        patenteTractoA: 'TR-AC-01',
        kmTramoA: 120.0,
        conductorBId: driverBUid,
        conductorBNombre: 'Chofer B',
        patenteTractoB: 'TR-AC-02',
        adminUid: adminUid,
        adminNombre: 'Admin',
        motivo: 'Cambio en posta Chillán',
      );

      final tripAfterRelay = (await db.collection('viajes').doc(trip.id).get()).data()!;
      expect(tripAfterRelay['idChofer'], equals(driverBUid));
      expect(tripAfterRelay['driverName'], equals('Chofer B'));
      expect(tripAfterRelay['vehicleId'], equals('TR-AC-02'));
      expect(tripAfterRelay['relevoInicioAt'], isA<String>());
      expect(
        List<String>.from(tripAfterRelay['participantesUids'] as List),
        containsAll(<String>[driverAUid, driverBUid]),
      );
      final relays = List<Map<String, dynamic>>.from(tripAfterRelay['tramosRelevo'] as List);
      expect(relays.length, equals(2));
      expect(relays.first['odometerApplied'], isTrue);

      // Tracto A recibió exactamente 1 x 120 km
      final vehA = (await db.collection('vehiculos').doc('VEH-A').get()).data()!;
      expect((vehA['currentOdometer'] as num).toDouble(), closeTo(150120.0, 0.01));

      // watchActiveTrips de Chofer B devuelve el viaje aunque no comparta idJornada
      final activeForB = await repoB.watchActiveTrips().first;
      expect(activeForB.map((t) => t.id), contains(trip.id));
      final activeForA = await repoA.watchActiveTrips().first;
      expect(activeForA.map((t) => t.id), isNot(contains(trip.id)));

      // Chofer B cierra enviando kmTramoB = 180 km (totalKm = 300 km)
      await repoB.endTripWithGuide(
        trip.id,
        'GUIA-REL-01',
        totalKm: 300.0,
        kmTramoB: 180.0,
        vehicleId: 'TR-AC-02',
      );

      final vehB = (await db.collection('vehiculos').doc('VEH-B').get()).data()!;
      final closedTrip = (await db.collection('viajes').doc(trip.id).get()).data()!;
      // Tracto B recibió SOLO 180 km (jamás los 300 km totales)
      expect((vehB['currentOdometer'] as num).toDouble(), closeTo(200180.0, 0.01));
      expect((closedTrip['odometerKmApplied'] as num).toDouble(), closeTo(180.0, 0.01));
      expect((closedTrip['totalKm'] as num).toDouble(), closeTo(300.0, 0.01));

      // Viaje legacy de Chofer A sin participantesUids + viaje relevado -> doble consulta fusionada y deduplicada
      final legacyTrip = makeTrip(
        id: 'T-LEGACY-A',
        idChofer: driverAUid,
        status: 'Finalizado',
        startDate: DateTime(2026, 12, 5, 10, 0),
        participantesUids: const [],
      );
      await db.collection('viajes').doc(legacyTrip.id).set(legacyTrip.toMap());

      final driverAMonthTrips = await repoA.getDriverTripsForMonth(
        idEmpresa: empId,
        idChofer: driverAUid,
        month: DateTime(2026, 12, 1),
      );
      expect(driverAMonthTrips.map((t) => t.id).toSet(), equals({'T-REL-1', 'T-LEGACY-A'}));
      expect(driverAMonthTrips.length, equals(2));
    });
  });

  group('B03B-3 — CNT-016: Retro-viajes en Pendiente_Aprobacion, aprobación y rechazo', () {
    test('retro-viaje de chofer queda en Pendiente_Aprobacion sin odómetro; aprobarRetroViaje suma odómetro 1x; rechazarRetroViaje pasa a Cancelado sin odómetro', () async {
      final db = FakeFirebaseFirestore();
      final repoChofer = TripRepository(firestore: db, currentUser: makeUser(uid: driverAUid));
      final adminRepo = AdminRepository(db: db);

      await db.collection('vehiculos').doc('VEH-RETRO').set({
        'idEmpresa': empId,
        'patente': 'RR-TT-99',
        'currentOdometer': 50000.0,
      });

      final retro1 = makeTrip(
        id: 'RETRO-1',
        idChofer: driverAUid,
        idJornada: 'RETROACTIVO',
        status: 'Finalizado', // registerRetroTrip forzará Pendiente_Aprobacion para no-admin
        vehicleId: 'RR-TT-99',
        totalKm: 240.0,
      );

      await repoChofer.registerRetroTrip(
        trip: retro1,
        isAdmin: false,
        registradoPor: driverAUid,
      );

      final stored1 = (await db.collection('viajes').doc('RETRO-1').get()).data()!;
      final parsed1 = TripModel.fromMap(stored1, 'RETRO-1');
      expect(parsed1.status, equals('Pendiente_Aprobacion'));
      expect(parsed1.odometerApplied, isFalse);
      expect(parsed1.isRealizadoOperativo, isFalse);
      expect(parsed1.origenRegistro, equals('retro_chofer'));
      expect(parsed1.participantesUids, equals([driverAUid]));

      // Odómetro intacto antes de aprobar
      final vehBefore = (await db.collection('vehiculos').doc('VEH-RETRO').get()).data()!;
      expect((vehBefore['currentOdometer'] as num).toDouble(), closeTo(50000.0, 0.01));

      // Aprobación de Admin -> Finalizado + odómetro +240 km exactamente 1x
      await adminRepo.aprobarRetroViaje(
        tripId: 'RETRO-1',
        adminUid: adminUid,
        adminNombre: 'Admin',
        idEmpresa: empId,
      );

      final approvedData = (await db.collection('viajes').doc('RETRO-1').get()).data()!;
      final vehAfterApprove = (await db.collection('vehiculos').doc('VEH-RETRO').get()).data()!;
      expect(approvedData['status'], equals('Finalizado'));
      expect(approvedData['aprobadoPor'], equals(adminUid));
      expect(approvedData['aprobadoEn'], isA<Timestamp>());
      expect(approvedData['odometerApplied'], isTrue);
      expect((vehAfterApprove['currentOdometer'] as num).toDouble(), closeTo(50240.0, 0.01));

      // Segunda aprobación debe abortar sin sumar de nuevo
      await expectLater(
        () => adminRepo.aprobarRetroViaje(tripId: 'RETRO-1', adminUid: adminUid, idEmpresa: empId),
        throwsStateError,
      );
      final vehAfterSecond = (await db.collection('vehiculos').doc('VEH-RETRO').get()).data()!;
      expect((vehAfterSecond['currentOdometer'] as num).toDouble(), closeTo(50240.0, 0.01));

      // Segundo retro-viaje rechazado -> Cancelado sin tocar odómetro
      final retro2 = makeTrip(
        id: 'RETRO-2',
        idChofer: driverAUid,
        idJornada: 'RETROACTIVO',
        status: 'Pendiente_Aprobacion',
        vehicleId: 'RR-TT-99',
        totalKm: 310.0,
      );
      await repoChofer.registerRetroTrip(trip: retro2, isAdmin: false, registradoPor: driverAUid);

      await expectLater(
        () => adminRepo.rechazarRetroViaje(tripId: 'RETRO-2', adminUid: adminUid, motivo: 'no'),
        throwsArgumentError,
      );

      await adminRepo.rechazarRetroViaje(
        tripId: 'RETRO-2',
        adminUid: adminUid,
        motivo: 'Viaje duplicado sin guía de respaldo',
        idEmpresa: empId,
      );

      final rejectedData = (await db.collection('viajes').doc('RETRO-2').get()).data()!;
      final vehAfterReject = (await db.collection('vehiculos').doc('VEH-RETRO').get()).data()!;
      expect(rejectedData['status'], equals('Cancelado'));
      expect(rejectedData['motivoCancelacion'], equals('Viaje duplicado sin guía de respaldo'));
      expect((vehAfterReject['currentOdometer'] as num).toDouble(), closeTo(50240.0, 0.01));
    });
  });

  group('B03B-4 — ARQ-005: Inmutabilidad financiera, viáticos > 0, incidencias y liquidaciones Timestamp', () {
    test('TripModel.isBloqueadoPorLiquidacion y bloqueos StateError en repositorios', () async {
      for (final lockedStatus in const ['Liquidada', 'Facturada', 'Pagada']) {
        expect(makeTrip(id: 'L-$lockedStatus', status: lockedStatus).isBloqueadoPorLiquidacion, isTrue);
      }
      for (final openStatus in const ['Borrador', 'Programado', 'En Ruta', 'Finalizado', 'Cancelado', 'Pendiente_Aprobacion']) {
        expect(makeTrip(id: 'O-$openStatus', status: openStatus).isBloqueadoPorLiquidacion, isFalse);
      }

      final db = FakeFirebaseFirestore();
      final adminRepo = AdminRepository(db: db);
      final tripRepo = TripRepository(firestore: db, currentUser: makeUser(uid: adminUid, rol: 'ADMIN'));

      final lockedTrip = makeTrip(id: 'T-LOCK-1', status: 'Facturada');
      await db.collection('viajes').doc(lockedTrip.id).set(lockedTrip.toMap());

      await expectLater(() => adminRepo.saveTrip(lockedTrip), throwsStateError);
      await expectLater(() => adminRepo.updateTripMap(lockedTrip.id, {'value': 1}), throwsStateError);
      await expectLater(() => adminRepo.deleteTrip(lockedTrip.id), throwsStateError);
      await expectLater(
        () => adminRepo.anularDespacho(tripId: lockedTrip.id, motivo: 'Intento indebido', adminUid: adminUid),
        throwsStateError,
      );
      await expectLater(
        () => adminRepo.registrarRelevoViaje(
          tripId: lockedTrip.id,
          idEmpresa: empId,
          conductorAId: driverAUid,
          conductorANombre: 'A',
          patenteTractoA: 'AA-BB-11',
          kmTramoA: 50,
          conductorBId: driverBUid,
          conductorBNombre: 'B',
          patenteTractoB: 'CC-DD-22',
          adminUid: adminUid,
        ),
        throwsStateError,
      );
      await expectLater(
        () => tripRepo.editarDespachoEnVivo(tripId: lockedTrip.id, origin: 'OTRO'),
        throwsStateError,
      );
      await expectLater(
        () => tripRepo.updateTripDetails(lockedTrip.id, totalKm: 999),
        throwsStateError,
      );
    });

    test('markViaticoPaid aborta con monto <= 0; Incidencia y Liquidacion persisten y parsean Timestamp e ISO String', () async {
      final db = FakeFirebaseFirestore();
      final adminRepo = AdminRepository(db: db);

      await db.collection('viaticos').doc('V-1').set({
        'idEmpresa': empId,
        'idChofer': driverAUid,
        'fechaInicio': '2026-12-01T00:00:00.000',
        'fechaFin': '2026-12-05T00:00:00.000',
        'estado': 'pendiente',
        'creadoEn': '2026-12-05T18:00:00.000',
      });

      await expectLater(() => adminRepo.markViaticoPaid('V-1', 0), throwsArgumentError);
      await expectLater(() => adminRepo.markViaticoPaid('V-1', -5000), throwsArgumentError);

      await adminRepo.markViaticoPaid('V-1', 35000);
      final viaticoDoc = (await db.collection('viaticos').doc('V-1').get()).data()!;
      expect(viaticoDoc['estado'], equals('pagado'));
      expect(viaticoDoc['fechaPago'], isA<Timestamp>());
      final parsedViatico = ViaticoModel.fromMap(viaticoDoc, 'V-1');
      expect(parsedViatico.fechaPago, isNotNull);

      // Incidencias: fechaIngresoTaller + fechaResolucion como Timestamp y parseo tolerante
      await db.collection('incidencias').doc('INC-1').set({
        'idEmpresa': empId,
        'vehicleId': 'VEH-1',
        'vehiclePatente': 'AA-BB-11',
        'idChofer': driverAUid,
        'choferNombre': 'Chofer A',
        'tipo': 'Mecánica',
        'descripcion': 'Falla freno',
        'fecha': '2026-12-10T10:00:00.000',
        'estado': 'Pendiente',
      });
      await adminRepo.updateIncidenciaEstado('INC-1', 'En Taller');
      final incTaller = (await db.collection('incidencias').doc('INC-1').get()).data()!;
      expect(incTaller['fechaIngresoTaller'], isA<Timestamp>());

      await adminRepo.updateIncidenciaEstado('INC-1', 'Solucionado');
      final incResolved = (await db.collection('incidencias').doc('INC-1').get()).data()!;
      expect(incResolved['fechaResolucion'], isA<Timestamp>());
      final parsedInc = IncidenciaModel.fromMap(incResolved, 'INC-1');
      expect(parsedInc.fechaIngresoTaller, isNotNull);
      expect(parsedInc.fechaResolucion, isNotNull);

      // Liquidaciones: markLiquidacionPaid persiste Timestamp; fromMap parsea Timestamp e ISO String
      await db.collection('liquidaciones').doc('LIQ-1').set({
        'idEmpresa': empId,
        'montoTotal': 900000.0,
        'viajesCount': 1,
        'estado': 'facturada',
        'fechaCreacion': Timestamp.fromDate(DateTime(2026, 12, 10)),
        'tripIds': ['T-LIQ-1'],
      });
      await db.collection('viajes').doc('T-LIQ-1').set(makeTrip(id: 'T-LIQ-1', status: 'Facturada').toMap());

      await adminRepo.markLiquidacionPaid('LIQ-1', ['T-LIQ-1']);
      final liqPaidData = (await db.collection('liquidaciones').doc('LIQ-1').get()).data()!;
      expect(liqPaidData['fechaPago'], isA<Timestamp>());
      final liqFromTs = LiquidacionModel.fromMap(liqPaidData, 'LIQ-1');
      expect(liqFromTs.fechaPago, isNotNull);

      final liqFromIso = LiquidacionModel.fromMap({
        'idEmpresa': empId,
        'montoTotal': 500000.0,
        'viajesCount': 1,
        'estado': 'pagada',
        'fechaCreacion': '2026-12-01T00:00:00.000',
        'fechaPago': '2026-12-12T15:30:00.000',
        'tripIds': <String>[],
      }, 'LIQ-ISO');
      expect(liqFromIso.fechaPago, equals(DateTime(2026, 12, 12, 15, 30)));
    });
  });

  group('B03B-5 — firestore.rules y firestore.indexes.json', () {
    test('firestore.rules endurece viajes con participantesUids, Pendiente_Aprobacion, campos de auditoría y keys().size() <= 85', () {
      final rules = File('firestore.rules').readAsStringSync();
      const boundsHeader = 'function validViajeBounds(d)';
      final start = rules.indexOf(boundsHeader);
      expect(start, greaterThan(-1));
      final subStart = rules.indexOf('match /puntos/{puntoId}', start);
      expect(subStart, greaterThan(start));
      final viajesBlock = rules.substring(start, subStart);

      expect(viajesBlock, contains('match /viajes/{docId} {'));
      expect(viajesBlock, contains('canCreateViaje(userData())'));
      expect(viajesBlock, contains('canUpdateViaje(userData())'));
      expect(viajesBlock, contains("request.auth.uid in resource.data.get('participantesUids', [])"));
      expect(viajesBlock, contains('d.keys().size() <= 85'));
      expect(viajesBlock, isNot(contains('d.keys().size() <= 60')));
      expect(viajesBlock, contains("'Pendiente_Aprobacion'"));
      expect(viajesBlock, contains("'aprobadoPor'"));
      expect(viajesBlock, contains("'aprobadoEn'"));
      expect(viajesBlock, contains("'participantesUids'"));
      expect(viajesBlock, contains("'canceladoPor'"));
      expect(viajesBlock, contains("'canceladoAt'"));
      expect(viajesBlock, contains("'motivoCancelacion'"));
    });

    test('firestore.indexes.json es JSON válido con exactamente 24 índices compuestos e incluye participantesUids CONTAINS', () {
      final file = File('firestore.indexes.json');
      expect(file.existsSync(), isTrue);

      final decoded = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final indexes = decoded['indexes'] as List<dynamic>;
      expect(indexes.length, equals(24));

      final hasRelayIndex = indexes.any((raw) {
        final m = raw as Map<String, dynamic>;
        if (m['collectionGroup'] != 'viajes') return false;
        final fields = m['fields'] as List<dynamic>;
        if (fields.length != 3) return false;
        final f0 = fields[0] as Map<String, dynamic>;
        final f1 = fields[1] as Map<String, dynamic>;
        final f2 = fields[2] as Map<String, dynamic>;
        return f0['fieldPath'] == 'idEmpresa' &&
            f0['order'] == 'ASCENDING' &&
            f1['fieldPath'] == 'participantesUids' &&
            f1['arrayConfig'] == 'CONTAINS' &&
            f2['fieldPath'] == 'startDate' &&
            f2['order'] == 'DESCENDING';
      });
      expect(hasRelayIndex, isTrue);
    });
  });
}

