import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/domain/models/ziyu_models.dart';
import 'package:bitacora/features/admin/domain/services/cierre_mensual_service.dart';
import 'package:bitacora/features/admin/domain/services/dispatch_availability_service.dart';
import 'package:bitacora/features/admin/domain/services/ziyu_service.dart';
import 'package:bitacora/features/admin/presentation/widgets/web_finalize_trip_dialog.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/trips/data/repositories/trip_repository.dart';
import 'package:bitacora/features/trips/domain/models/shift_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_milestone.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';

UserModel _adminUser({String uid = 'admin-1', String idEmpresa = 'emp-b07a'}) => UserModel(
      uid: uid,
      idEmpresa: idEmpresa,
      email: 'admin@empresa.cl',
      nombre: 'Admin Operaciones',
      rol: 'ADMIN',
    );

TripModel _makeTrip({
  required String id,
  String idEmpresa = 'emp-b07a',
  String idChofer = 'pasivo_emp_b07a_001',
  String status = 'Programado',
  DateTime? startDate,
  DateTime? endDate,
  String? vehicleId = 'TRAC64',
  String? osNumber,
  String? containerNumber,
  String? guideNumber,
  String billingType = 'OS',
  double value = 250000,
  double? tarifaFlete = 250000,
  double? extraCostos,
  double? sobreEstadia,
  double? totalKm,
  String? comisionTipoAplicado = 'porcentaje_empresa',
  double? comisionPorcentajeAplicado = 10.0,
  double? comisionMontoCalculado = 25000.0,
  List<Map<String, dynamic>>? tramosRelevo,
  DateTime? relevoInicioAt,
}) {
  return TripModel(
    id: id,
    idEmpresa: idEmpresa,
    idChofer: idChofer,
    idJornada: '',
    origin: 'PUERTO SAN VICENTE',
    destination: 'CHILLAN',
    puntoDescarga: 'CHILLAN',
    status: status,
    startDate: startDate ?? DateTime(2026, 12, 10, 8, 0),
    endDate: endDate,
    cargoType: 'completo',
    tipoOperacion: 'importacion',
    client: 'CLIENTE DEMO',
    mandante: 'MEDLOG',
    value: value,
    tarifaFlete: tarifaFlete,
    extraCostos: extraCostos,
    sobreEstadia: sobreEstadia,
    billingType: billingType,
    osNumber: osNumber,
    containerNumber: containerNumber,
    guideNumber: guideNumber,
    vehicleId: vehicleId,
    totalKm: totalKm,
    comments: '',
    hitoActual: status == 'Programado' ? TripMilestone.asignado.persistedValue : null,
    comisionTipoAplicado: comisionTipoAplicado,
    comisionPorcentajeAplicado: comisionPorcentajeAplicado,
    comisionMontoCalculado: comisionMontoCalculado,
    tramosRelevo: tramosRelevo,
    relevoInicioAt: relevoInicioAt,
  );
}

void main() {
  group('B07A-1 — Alta y modelo de Chofer Pasivo 100% Web (ARQ-008)', () {
    test('createPassiveDriver crea perfil CHOFER pasivo válido, sin isSuperAdmin y audita el alta', () async {
      final db = FakeFirebaseFirestore();
      final adminRepo = AdminRepository(
        db: db,
        cierreService: CierreMensualService(firestore: db),
      );

      final created = await adminRepo.createPassiveDriver(
        idEmpresa: 'emp-b07a',
        nombre: 'Pedro González',
        rut: '15123456-9',
        patenteAsignada: 'jh-bz-64',
        sueldoBase: 600000,
        tipoContrato: 'Indefinido',
        licencias: const ['A5', 'a2'],
        adminUid: 'admin-1',
        adminNombre: 'Admin Operaciones',
      );

      expect(created.uid, startsWith('pasivo_'));
      expect(created.rol, equals('CHOFER'));
      expect(created.isChoferPasivo, isTrue);
      expect(created.usaAppMovil, isFalse);
      expect(created.modoOperacion, equals(UserModel.modoPasivoWeb));
      expect(created.authUid, isNull);
      expect(created.activo, isTrue);
      expect(created.estadoLaboral, equals('activo'));
      expect(created.rut, equals('15.123.456-9'));
      expect(created.patenteAsignada, equals('JH-BZ-64'));
      expect(created.isSuperAdmin, isFalse);

      final docSnap = await db.collection('usuarios').doc(created.uid).get();
      expect(docSnap.exists, isTrue);
      final stored = docSnap.data()!;
      expect(stored['rol'], equals('CHOFER'));
      expect(stored['modoOperacion'], equals(UserModel.modoPasivoWeb));
      expect(stored.containsKey('isSuperAdmin'), isFalse);
      expect(stored['creadoPorAdminUid'], equals('admin-1'));

      final auditSnap = await db.collection('auditoria').get();
      expect(auditSnap.docs.length, equals(1));
      expect(auditSnap.docs.first.data()['accion'], equals('ALTA_CHOFER_PASIVO_WEB'));
    });

    test('createPassiveDriver rechaza RUT inválido y RUT duplicado en la misma empresa', () async {
      final db = FakeFirebaseFirestore();
      final adminRepo = AdminRepository(
        db: db,
        cierreService: CierreMensualService(firestore: db),
      );

      await expectLater(
        () => adminRepo.createPassiveDriver(
          idEmpresa: 'emp-b07a',
          nombre: 'Chofer Rut Malo',
          rut: '15.123.456-0',
          adminUid: 'admin-1',
        ),
        throwsA(isA<ArgumentError>()),
      );

      await adminRepo.createPassiveDriver(
        idEmpresa: 'emp-b07a',
        nombre: 'Chofer Uno',
        rut: '76.543.210-3',
        adminUid: 'admin-1',
      );

      // Mismo RUT en formato sin puntos debe rechazarse en la misma empresa
      await expectLater(
        () => adminRepo.createPassiveDriver(
          idEmpresa: 'emp-b07a',
          nombre: 'Chofer Duplicado',
          rut: '76543210-3',
          adminUid: 'admin-1',
        ),
        throwsA(isA<StateError>()),
      );

      // En otra empresa sí es permitido (aislamiento multi-tenant)
      final otherTenant = await adminRepo.createPassiveDriver(
        idEmpresa: 'emp-otra',
        nombre: 'Chofer Empresa B',
        rut: '76543210-3',
        adminUid: 'admin-2',
      );
      expect(otherTenant.idEmpresa, equals('emp-otra'));
    });

    test('UserModel retrocompatibilidad, igualdad GoRouter y DispatchAvailabilityService sin jornadas APK', () {
      final legacy = UserModel.fromMap({
        'idEmpresa': 'emp-1',
        'email': 'legacy@test.cl',
        'nombre': 'Legacy',
        'rol': 'CHOFER',
      }, 'uid-legacy');
      expect(legacy.modoOperacion, equals(UserModel.modoActivoApk));
      expect(legacy.isChoferPasivo, isFalse);
      expect(legacy.usaAppMovil, isTrue);

      final passiveA = legacy.copyWith(modoOperacion: UserModel.modoPasivoWeb);
      final passiveB = legacy.copyWith(modoOperacion: UserModel.modoPasivoWeb);
      expect(passiveA == passiveB, isTrue);
      expect(passiveA.hashCode, equals(passiveB.hashCode));
      expect(passiveA == legacy, isFalse);

      // DispatchAvailabilityService con 0 jornadas móviles: activo disponible; licencia médica bloqueado
      final passiveActive = UserModel(
        uid: 'pasivo_1',
        idEmpresa: 'emp-1',
        email: '',
        nombre: 'Pasivo Activo',
        rol: 'CHOFER',
        modoOperacion: UserModel.modoPasivoWeb,
      );
      final passiveOnLeave = passiveActive.copyWith(
        uid: 'pasivo_2',
        nombre: 'Pasivo Licencia',
        estadoLaboral: 'licencia_medica',
      );
      final passiveInactive = passiveActive.copyWith(
        uid: 'pasivo_3',
        nombre: 'Pasivo Inactivo',
        activo: false,
      );

      final evals = DispatchAvailabilityService.evaluateDrivers(
        drivers: [passiveActive, passiveOnLeave, passiveInactive],
        shifts: const <ShiftModel>[],
        fechaProgramada: DateTime(2026, 12, 15, 9, 0),
        exigirArt25BisEstricto: true,
      );

      final stActive = evals.firstWhere((e) => e.driver.uid == 'pasivo_1');
      final stLeave = evals.firstWhere((e) => e.driver.uid == 'pasivo_2');
      final stInactive = evals.firstWhere((e) => e.driver.uid == 'pasivo_3');

      expect(stActive.bloqueado, isFalse);
      expect(stActive.isChoferPasivo, isTrue);
      expect(stActive.sinJornadasMoviles, isTrue);

      expect(stLeave.bloqueado, isTrue);
      expect(stLeave.bloqueadoPorAusencia, isTrue);

      expect(stInactive.bloqueado, isTrue);
      expect(stInactive.bloqueadoPorAusencia, isTrue);
    });
  });

  group('B07A-2 — Flujo 100% Web (Programado → En Ruta → Finalizado) e idempotencia odómetro (ARQ-007)', () {
    test('ciclo completo Programado → En Ruta → Hito → Finalizado Web con odómetro 1x, ContainerValidator y bloqueos', () async {
      final db = FakeFirebaseFirestore();
      final cierreSvc = CierreMensualService(firestore: db);
      final admin = _adminUser();
      final tripRepo = TripRepository(
        firestore: db,
        currentUser: admin,
        cierreService: cierreSvc,
      );

      await db.collection('vehiculos').doc('veh-64').set({
        'idEmpresa': 'emp-b07a',
        'patente': 'TRAC64',
        'currentOdometer': 100000.0,
        'tipoUnidad': 'tractocamion',
      });

      final driverId = 'pasivo_emp_b07a_drv1';
      await db.collection('usuarios').doc(driverId).set({
        'idEmpresa': 'emp-b07a',
        'email': '',
        'nombre': 'Juan Pasivo',
        'rol': 'CHOFER',
        'activo': true,
        'estadoLaboral': 'activo',
        'modoOperacion': UserModel.modoPasivoWeb,
      });

      final startDt = DateTime(2026, 12, 10, 8, 30);
      final trip = _makeTrip(
        id: 'T-WEB-1',
        idChofer: driverId,
        status: 'Programado',
        startDate: startDt,
        vehicleId: 'TRAC64',
        value: 300000,
        tarifaFlete: 300000,
        comisionTipoAplicado: 'porcentaje_empresa',
        comisionPorcentajeAplicado: 10.0,
        comisionMontoCalculado: 30000.0,
      );
      await db.collection('viajes').doc(trip.id).set(trip.toMap());

      // Sin allowFromProgramado, endTripWithGuide rechaza cerrar un viaje que aún está Programado
      await expectLater(
        () => tripRepo.endTripWithGuide(
          trip.id,
          'G-555',
          totalKm: 180.0,
          isAdminOverride: true,
          cerradoDesdeWeb: true,
          cerradoPorAdminUid: admin.uid,
        ),
        throwsA(isA<StateError>()),
      );

      // 1) Iniciar viaje desde Web (Programado → En Ruta)
      await tripRepo.iniciarViajeDesdeWeb(
        tripId: trip.id,
        adminUid: admin.uid,
        adminNombre: admin.nombre,
        startDate: startDt,
      );

      final startedSnap = await db.collection('viajes').doc(trip.id).get();
      expect(startedSnap.data()!['status'], equals('En Ruta'));
      expect(startedSnap.data()!['hitoActual'], equals(TripMilestone.enRutaOrigen.persistedValue));
      expect(startedSnap.data()!['startDate'], equals(TripModel.serializeStartDate(startDt)));
      expect(startedSnap.data()!['participantesUids'], contains(driverId));

      // 2) Actualizar hito intermedio desde Web
      await tripRepo.actualizarHitoDesdeWeb(
        tripId: trip.id,
        milestone: TripMilestone.enRutaDestino,
        adminUid: admin.uid,
        adminNombre: admin.nombre,
      );
      final hitoSnap = await db.collection('viajes').doc(trip.id).get();
      expect(hitoSnap.data()!['hitoActual'], equals(TripMilestone.enRutaDestino.persistedValue));

      // 3) Contenedor ISO 6346 inválido (dígito verificador incorrecto) es rechazado antes de escribir
      await expectLater(
        () => tripRepo.endTripWithGuide(
          trip.id,
          'G-555',
          totalKm: 180.0,
          containerNumber: 'MSMU3836690', // DV correcto es 1
          isAdminOverride: true,
          cerradoDesdeWeb: true,
          cerradoPorAdminUid: admin.uid,
        ),
        throwsA(isA<ArgumentError>()),
      );

      // 4) endDate < startDate es rechazado
      await expectLater(
        () => tripRepo.endTripWithGuide(
          trip.id,
          'G-555',
          totalKm: 180.0,
          endDate: startDt.subtract(const Duration(hours: 1)),
          isAdminOverride: true,
          cerradoDesdeWeb: true,
          cerradoPorAdminUid: admin.uid,
        ),
        throwsA(isA<ArgumentError>()),
      );

      // 5) Cierre Web válido (con categoría ISO 'J' / 'U' válida, osNumber, nueva tarifa y extras)
      final endDt = DateTime(2026, 12, 10, 14, 15);
      await tripRepo.endTripWithGuide(
        trip.id,
        'G-555',
        totalKm: 185.5,
        containerNumber: 'MSMU3836691',
        osNumber: '  OS-998877  ',
        billingType: TripModel.billingTypeOs,
        endDate: endDt,
        value: 350000,
        extraCostos: 20000,
        sobreEstadia: 30000,
        isAdminOverride: true,
        cerradoDesdeWeb: true,
        cerradoPorAdminUid: admin.uid,
      );

      final closedSnap = await db.collection('viajes').doc(trip.id).get();
      final closed = TripModel.fromMap(closedSnap.data()!, trip.id);
      expect(closed.status, equals('Finalizado'));
      expect(closed.hitoActual, equals(TripMilestone.finalizado.persistedValue));
      expect(closed.endDate, equals(endDt));
      expect(closed.osNumber, equals('OS-998877'));
      expect(closed.guideNumber, equals('G-555'));
      expect(closed.containerNumber, equals('MSMU3836691'));
      expect(closed.value, equals(350000));
      expect(closed.tarifaFlete, equals(350000));
      // Comisión recalculada sobre 350.000 + 20.000 + 30.000 = 400.000 * 10% = 40.000
      expect(closed.comisionMontoCalculado, equals(40000));
      expect(closed.odometerApplied, isTrue);
      expect(closed.odometerKmApplied, equals(185.5));
      expect(closed.cerradoDesdeWeb, isTrue);
      expect(closed.cerradoPorAdminUid, equals(admin.uid));

      final vehSnap = await db.collection('vehiculos').doc('veh-64').get();
      expect((vehSnap.data()!['currentOdometer'] as num).toDouble(), equals(100185.5));

      // 6) Rechaza un segundo cierre sobre el mismo viaje ya Finalizado (odómetro sigue 1x)
      await expectLater(
        () => tripRepo.endTripWithGuide(
          trip.id,
          'G-555',
          totalKm: 185.5,
          isAdminOverride: true,
          cerradoDesdeWeb: true,
          cerradoPorAdminUid: admin.uid,
        ),
        throwsA(isA<StateError>()),
      );
      final vehSnapAfter = await db.collection('vehiculos').doc('veh-64').get();
      expect((vehSnapAfter.data()!['currentOdometer'] as num).toDouble(), equals(100185.5));

      // 7) Rechaza cierre sobre viaje Cancelado y sobre viaje Liquidada
      final cancelled = _makeTrip(id: 'T-CANC', status: 'Cancelado');
      final liquidated = _makeTrip(id: 'T-LIQ', status: 'Liquidada');
      await db.collection('viajes').doc(cancelled.id).set(cancelled.toMap());
      await db.collection('viajes').doc(liquidated.id).set(liquidated.toMap());

      await expectLater(
        () => tripRepo.endTripWithGuide(
          cancelled.id,
          'G-1',
          totalKm: 50,
          isAdminOverride: true,
          cerradoDesdeWeb: true,
          allowFromProgramado: true,
        ),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        () => tripRepo.endTripWithGuide(
          liquidated.id,
          'G-2',
          totalKm: 50,
          isAdminOverride: true,
          cerradoDesdeWeb: true,
          allowFromProgramado: true,
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('createFinalizedWebTrip crea viaje cerrado directo Web con odómetro 1x, osNumber y value==tarifaFlete', () async {
      final db = FakeFirebaseFirestore();
      final adminRepo = AdminRepository(
        db: db,
        cierreService: CierreMensualService(firestore: db),
      );
      await db.collection('vehiculos').doc('veh-77').set({
        'idEmpresa': 'emp-b07a',
        'patente': 'TRAC77',
        'currentOdometer': 50000.0,
        'tipoUnidad': 'tractocamion',
      });

      final created = await adminRepo.createFinalizedWebTrip(
        trip: _makeTrip(
          id: '',
          status: 'Finalizado',
          startDate: DateTime(2026, 12, 5, 9, 0),
          endDate: DateTime(2026, 12, 5, 13, 0),
          vehicleId: 'TRAC77',
          osNumber: ' OS-DIRECT-01 ',
          containerNumber: 'MSMU3836691',
          guideNumber: 'G-900',
          value: 280000,
          tarifaFlete: null,
          totalKm: 140.0,
        ),
        adminUid: 'admin-1',
        adminNombre: 'Admin',
      );

      expect(created.status, equals('Finalizado'));
      expect(created.osNumber, equals('OS-DIRECT-01'));
      expect(created.value, equals(280000));
      expect(created.tarifaFlete, equals(280000));
      expect(created.odometerApplied, isTrue);
      expect(created.odometerKmApplied, equals(140.0));
      expect(created.cerradoDesdeWeb, isTrue);
      expect(created.cerradoPorAdminUid, equals('admin-1'));

      final vehSnap = await db.collection('vehiculos').doc('veh-77').get();
      expect((vehSnap.data()!['currentOdometer'] as num).toDouble(), equals(50140.0));
    });

    test('cierre Web sobre viaje con relevo aplica solo kmTramoB al tracto B y prorratea comisión', () async {
      final db = FakeFirebaseFirestore();
      final admin = _adminUser();
      final tripRepo = TripRepository(
        firestore: db,
        currentUser: admin,
        cierreService: CierreMensualService(firestore: db),
      );

      await db.collection('vehiculos').doc('veh-b').set({
        'idEmpresa': 'emp-b07a',
        'patente': 'TRACB2',
        'currentOdometer': 200000.0,
        'tipoUnidad': 'tractocamion',
      });

      final startDt = DateTime(2026, 12, 12, 7, 0);
      final relayAt = DateTime(2026, 12, 12, 11, 0);
      final endDt = DateTime(2026, 12, 12, 15, 0);

      final trip = _makeTrip(
        id: 'T-RELAY-WEB',
        idChofer: 'pasivo_drv_b',
        status: 'En Ruta',
        startDate: startDt,
        vehicleId: 'TRACB2',
        value: 300000,
        tarifaFlete: 300000,
        comisionTipoAplicado: 'porcentaje_empresa',
        comisionPorcentajeAplicado: 10.0,
        comisionMontoCalculado: 30000.0,
        relevoInicioAt: relayAt,
        tramosRelevo: [
          {
            'conductorId': 'drv_a',
            'patenteTracto': 'TRACA1',
            'kmRecorridos': 150.0,
            'estadoTramo': 'cerrado_relevo',
          },
          {
            'conductorId': 'pasivo_drv_b',
            'patenteTracto': 'TRACB2',
            'kmRecorridos': 0.0,
            'estadoTramo': 'en_curso_relevo',
          },
        ],
      );
      await db.collection('viajes').doc(trip.id).set(trip.toMap());

      await tripRepo.endTripWithGuide(
        trip.id,
        'G-REL-1',
        kmTramoB: 50.0,
        osNumber: 'OS-REL-2026',
        endDate: endDt,
        value: 400000,
        isAdminOverride: true,
        cerradoDesdeWeb: true,
        cerradoPorAdminUid: admin.uid,
      );

      final closed = TripModel.fromMap(
        (await db.collection('viajes').doc(trip.id).get()).data()!,
        trip.id,
      );
      expect(closed.totalKm, equals(200.0)); // 150 + 50
      expect(closed.odometerApplied, isTrue);
      expect(closed.odometerKmApplied, equals(50.0)); // solo Tramo B
      expect(closed.comisionMontoCalculado, equals(40000.0)); // 10% de 400.000
      expect(closed.tramosRelevo!.length, equals(2));
      expect((closed.tramosRelevo![0]['proporcionKm'] as num).toDouble(), equals(0.75));
      expect((closed.tramosRelevo![1]['proporcionKm'] as num).toDouble(), equals(0.25));
      expect((closed.tramosRelevo![0]['comisionProporcional'] as num).toDouble(), equals(30000.0));
      expect((closed.tramosRelevo![1]['comisionProporcional'] as num).toDouble(), equals(10000.0));

      final vehB = await db.collection('vehiculos').doc('veh-b').get();
      expect((vehB.data()!['currentOdometer'] as num).toDouble(), equals(200050.0));
    });
  });

  group('B07A-3 — ZiyuService.reconcile prioridad #1 byOs y retiro isSmartMatch legacy', () {
    test('byOs empata determinísticamente 1-a-1 por osNumber aunque difiera guía y haya otro viaje igual fecha', () {
      final sameDay = DateTime(2026, 12, 11, 10, 0);

      final tripTarget = _makeTrip(
        id: 'T-BY-OS',
        status: 'Finalizado',
        startDate: sameDay,
        endDate: sameDay.add(const Duration(hours: 4)),
        vehicleId: 'AA-BB-11',
        osNumber: 'OS-998877',
        guideNumber: 'GUIA-DIFERENTE-999',
        containerNumber: null,
        value: 320000,
        tarifaFlete: 320000,
      );

      // Otro viaje en la misma fecha con la misma guía del Excel para probar que byOs gana como prioridad #1
      final tripDistractor = _makeTrip(
        id: 'T-SAME-DAY',
        status: 'Finalizado',
        startDate: sameDay,
        endDate: sameDay.add(const Duration(hours: 3)),
        vehicleId: 'AA-BB-11',
        osNumber: 'OS-111111',
        guideNumber: '554433',
        containerNumber: null,
        value: 320000,
        tarifaFlete: 320000,
      );

      final ziyuRec = ZiyuRecord(
        rowIndex: 2,
        osNumber: 'OS-998877',
        guideNumber: '554433',
        vehiclePlate: 'AABB11',
        date: sameDay,
        value: 320000,
        rawData: 'OS-998877 | 554433 | 320000',
      );

      final results = ZiyuService.reconcile(
        ziyuRecords: [ziyuRec],
        bitacoraTrips: [tripDistractor, tripTarget],
        vehicles: [
          VehicleModel(id: 'v1', patente: 'AA-BB-11', idEmpresa: 'emp-b07a'),
        ],
      );

      final matched = results.where((r) => r.status == ReconciliationStatus.matched).toList();
      expect(matched.length, equals(1));
      expect((matched.first.tripModel as TripModel).id, equals('T-BY-OS'));
      expect(matched.first.matchKey, equals('OS: OS-998877'));

      final onlyBit = results.where((r) => r.status == ReconciliationStatus.onlyInBitacora).toList();
      expect(onlyBit.length, equals(1));
      expect((onlyBit.first.tripModel as TripModel).id, equals('T-SAME-DAY'));
      expect(onlyBit.first.matchKey, equals('OS-111111'));
    });

    test('ZiyuRecord.isSmartMatch delega a isStrictSmartMatch sin falsos positivos por dígitos ni strip G', () {
      // Falsos positivos eliminados
      expect(ZiyuRecord.isSmartMatch('MSCU1234567', 'HLXU1234567'), isFalse);
      expect(ZiyuRecord.isSmartMatch('GESU1234567', 'ESU1234567'), isFalse);
      expect(ZiyuRecord.isSmartMatch('12345', '991234588'), isFalse);
      expect(ZiyuRecord.isSmartMatch('MSCU1234567', '1234567'), isFalse);

      // Coincidencias legítimas preservadas
      expect(ZiyuRecord.isSmartMatch('OS-998877', '998877'), isTrue);
      expect(ZiyuRecord.isSmartMatch('OS-998877', 'OS998877'), isTrue);
      expect(ZiyuRecord.isSmartMatch('G-123456', '123456'), isTrue);
      expect(ZiyuRecord.isSmartMatch('GUIA 554433', '554433'), isTrue);
      expect(ZiyuRecord.isSmartMatch('GESU1234567', 'GESU-123456-7'), isTrue);
    });
  });

  group('B07A-4 — Limpieza bloque muerto en AdminRepository.updateIncidenciaEstado', () {
    test('updateIncidenciaEstado actualiza estado/fechas sin escribir tarifaFlete ni comisionMontoCalculado', () async {
      final db = FakeFirebaseFirestore();
      final adminRepo = AdminRepository(
        db: db,
        cierreService: CierreMensualService(firestore: db),
      );

      await db.collection('incidencias').doc('inc-1').set({
        'idEmpresa': 'emp-b07a',
        'idChofer': 'drv-1',
        'vehicleId': 'veh-1',
        'vehiclePatente': 'TRAC64',
        'tipo': 'Mecánica',
        'descripcion': 'Fuga aire freno',
        'estado': 'Pendiente',
        'fecha': Timestamp.fromDate(DateTime(2026, 12, 10)),
      });

      final ingresoDt = DateTime(2026, 12, 11, 9, 0);
      await adminRepo.updateIncidenciaEstado(
        'inc-1',
        'En Taller',
        fechaIngresoTaller: ingresoDt,
      );

      final inTaller = (await db.collection('incidencias').doc('inc-1').get()).data()!;
      expect(inTaller['estado'], equals('En Taller'));
      expect(inTaller['fechaIngresoTaller'], isA<Timestamp>());
      expect(inTaller.containsKey('tarifaFlete'), isFalse);
      expect(inTaller.containsKey('comisionMontoCalculado'), isFalse);

      final resDt = DateTime(2026, 12, 12, 18, 0);
      await adminRepo.updateIncidenciaEstado(
        'inc-1',
        'Solucionado',
        fechaResolucion: resDt,
      );

      final solved = (await db.collection('incidencias').doc('inc-1').get()).data()!;
      expect(solved['estado'], equals('Solucionado'));
      expect(solved['fechaResolucion'], isA<Timestamp>());
      expect(solved.containsKey('tarifaFlete'), isFalse);
      expect(solved.containsKey('comisionMontoCalculado'), isFalse);
    });
  });

  group('B07A-5 — Guarda de telemetría GPS con endDate == null o ventana insegura', () {
    test('GpsTelemetryWindowGuard bloquea consulta y aplicación de KM cuando endDate == null o > 72 h', () {
      final start = DateTime(2026, 12, 1, 8, 0);

      final noEnd = GpsTelemetryWindowGuard.evaluate(startDate: start, endDate: null);
      expect(noEnd.canQueryGps, isFalse);
      expect(noEnd.canApplyGpsKm, isFalse);
      expect(noEnd.warningMessage, contains('sin fecha de cierre'));

      final reversed = GpsTelemetryWindowGuard.evaluate(
        startDate: start,
        endDate: start.subtract(const Duration(minutes: 30)),
      );
      expect(reversed.canQueryGps, isFalse);
      expect(reversed.canApplyGpsKm, isFalse);

      final tooLong = GpsTelemetryWindowGuard.evaluate(
        startDate: start,
        endDate: start.add(const Duration(days: 5)),
      );
      expect(tooLong.canQueryGps, isFalse);
      expect(tooLong.canApplyGpsKm, isFalse);
      expect(tooLong.warningMessage, contains('72 h'));

      final bounded = GpsTelemetryWindowGuard.evaluate(
        startDate: start,
        endDate: start.add(const Duration(hours: 6)),
      );
      expect(bounded.canQueryGps, isTrue);
      expect(bounded.canApplyGpsKm, isTrue);
      expect(bounded.warningMessage, isNull);
      expect(bounded.duration, equals(const Duration(hours: 6)));
    });
  });

  group('B07A-6 — firestore.rules márgenes >= 5 en usuarios y viajes, soporte osNumber e índices intactos', () {
    test('usuarios y viajes mantienen margen >= 5, validan osNumber y protegen isSuperAdmin/CHOFER', () {
      final rules = File('firestore.rules').readAsStringSync();

      // 1) Bloque usuarios
      final usrStart = rules.indexOf('match /usuarios/{userId}');
      final usrEnd = rules.indexOf('match /empresas/{empresaId}', usrStart);
      expect(usrStart, greaterThan(-1));
      expect(usrEnd, greaterThan(usrStart));
      final usrBlock = rules.substring(usrStart, usrEnd);

      expect(usrBlock, contains('request.resource.data.keys().size() <= 40'));
      expect(usrBlock, contains('request.resource.data.keys().size() <= 50'));
      expect(usrBlock, contains("validOptionalString(request.resource.data, 'modoOperacion', 30)"));
      expect(usrBlock, contains("validOptionalString(request.resource.data, 'authUid', 128)"));
      expect(usrBlock, contains("!('isSuperAdmin' in request.resource.data)"));
      expect(usrBlock, contains('(isCompanyAdmin() && isCreatingForSameEmpresa())'));

      final fullPassiveUser = UserModel(
        uid: 'pasivo_emp_1_abc',
        idEmpresa: 'emp-b07a',
        email: '',
        nombre: 'Chofer Full',
        rol: 'CHOFER',
        rut: '15.123.456-9',
        licencias: const ['A5'],
        sueldoBase: 600000,
        tipoContrato: 'Indefinido',
        montoViaticoLocal: 6500,
        montoViaticoLargo: 10000,
        tasaAFP: 10.58,
        tasaSalud: 7.0,
        baseImponible: 'Total',
        empresaAsumeLeyes: false,
        configuracionPagos: const {'AFP': true},
        patenteAsignada: 'TRAC64',
        fcmToken: 'tok',
        fechaVencimientoLicencia: DateTime(2028, 1, 1),
        fechaVencimientoCedula: DateTime(2028, 1, 1),
        fotoPerfilUrl: 'https://example.com/a.jpg',
        estadoLaboral: 'activo',
        ausenciaDesde: DateTime(2026, 1, 1),
        ausenciaHasta: DateTime(2026, 1, 2),
        motivoAusencia: 'n/a',
        tipoComision: 'porcentaje_personalizado',
        porcentajeComisionPersonalizado: 12.0,
        activo: true,
        modoOperacion: UserModel.modoPasivoWeb,
        authUid: 'auth-uid-linked',
      );
      final maxUserCreateKeys = fullPassiveUser.toMap().length + 2; // + createdAt + creadoPorAdminUid
      final maxUserUpdateKeys = fullPassiveUser.toMap().length + 10; // + runtime fcm/meta keys
      expect(40 - maxUserCreateKeys, greaterThanOrEqualTo(5));
      expect(50 - maxUserUpdateKeys, greaterThanOrEqualTo(5));

      // 2) Bloque viajes (incluye helpers validViajeBounds / canCreateViaje / canUpdateViaje)
      final trpStart = rules.indexOf('function validViajeBounds(d)');
      final trpEnd = rules.indexOf('match /puntos/{puntoId}', trpStart);
      expect(trpStart, greaterThan(-1));
      expect(trpEnd, greaterThan(trpStart));
      final trpBlock = rules.substring(trpStart, trpEnd);

      expect(trpBlock, contains('match /viajes/{docId}'));
      expect(trpBlock, contains('canCreateViaje(userData())'));
      expect(trpBlock, contains('canUpdateViaje(userData())'));
      expect(trpBlock, contains('d.keys().size() <= 85'));
      expect(trpBlock, contains("validOptionalString(d, 'osNumber', 60)"));
      expect(trpBlock, contains("validOptionalString(d, 'cerradoPorAdminUid', 128)"));
      expect(trpBlock, contains("'osNumber'"));
      expect(trpBlock, contains("'cerradoDesdeWeb'"));
      expect(trpBlock, contains("'cerradoPorAdminUid'"));

      final fullTrip = TripModel(
        id: 'tr-full',
        idEmpresa: 'emp-b07a',
        idChofer: 'pasivo_1',
        idJornada: 'WEB_ADMIN',
        origin: 'A',
        destination: 'B',
        status: 'Finalizado',
        startDate: DateTime(2026, 12, 10, 8, 0),
        endDate: DateTime(2026, 12, 10, 14, 0),
        cargoType: 'completo',
        containerNumber: 'MSMU3836691',
        bookingNumber: 'BK-1',
        guideNumber: 'G-1',
        client: 'CLI',
        mandante: 'MAND',
        value: 350000,
        billingType: 'OS',
        totalKm: 250,
        vehicleId: 'TRAC64',
        comments: 'ok',
        extraCostos: 10000,
        sobreEstadia: 20000,
        kmEditadoPor: 'adm-1',
        kmEditadoEn: DateTime(2026, 12, 10, 15, 0),
        hitoActual: 'Finalizado',
        hitos: const [{'nombre': 'Finalizado'}],
        puntoDescarga: 'B',
        geocercaCarga: 'GEO_A',
        geocercaDescarga: 'GEO_B',
        tramos: const [{'estado': 'completado'}],
        paradasIntermedias: const ['P1'],
        odometroInicioTramo: 100000,
        latInicioTramo: -36.7,
        lngInicioTramo: -73.1,
        kmTramo1: 120,
        kmTramo2: 130,
        comisionTipoAplicado: 'porcentaje_empresa',
        comisionPorcentajeAplicado: 10,
        comisionMontoCalculado: 35000,
        origenRegistro: 'web_despacho',
        tipoOperacion: 'importacion',
        fechaProgramada: DateTime(2026, 12, 10, 8, 0),
        tarifaFlete: 350000,
        patenteRemolque: 'RAMP33',
        requiereConfirmacionCambio: false,
        cambioConfirmadoAt: DateTime(2026, 12, 10, 8, 5),
        tramosRelevo: const [{'conductorId': 'pasivo_1'}],
        participantesUids: const ['pasivo_1'],
        relevoInicioAt: DateTime(2026, 12, 10, 11, 0),
        motivoCancelacion: 'n/a',
        pesoCargaTon: 28.5,
        pesoTipo: 'neto',
        tipoContenedor: "40' Reefer",
        incluyeGenset: true,
        odometerApplied: true,
        odometerKmApplied: 250,
        liquidacionId: 'emp-b07a_LIQ-2026-001',
        osNumber: 'OS-998877',
        cerradoDesdeWeb: true,
        cerradoPorAdminUid: 'admin-1',
      );
      final maxTripKeys = fullTrip.toMap().length + 10; // + 10 metadatos servidor/ciclo de vida
      expect(fullTrip.toMap().length, equals(60));
      expect(maxTripKeys, equals(70));
      expect(85 - maxTripKeys, greaterThanOrEqualTo(5));

      // 3) firestore.indexes.json intacto en 24 índices
      final indexesJson = jsonDecode(File('firestore.indexes.json').readAsStringSync()) as Map<String, dynamic>;
      expect((indexesJson['indexes'] as List).length, equals(24));
    });
  });
}

