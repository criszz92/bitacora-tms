import 'dart:convert';
import 'dart:io';

import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/domain/models/liquidacion_model.dart';
import 'package:bitacora/features/admin/domain/models/ziyu_models.dart';
import 'package:bitacora/features/admin/domain/services/antifraud_guard_service.dart';
import 'package:bitacora/features/admin/domain/services/fleet_quota_service.dart';
import 'package:bitacora/features/admin/domain/services/modogps_service.dart';
import 'package:bitacora/features/admin/domain/services/ziyu_service.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/admin/presentation/widgets/flota_admin_view.dart';
import 'package:bitacora/features/auth/data/repositories/auth_repository.dart';
import 'package:bitacora/features/auth/domain/models/company_model.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/features/trips/data/repositories/trip_repository.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/shift_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_spec_catalog.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

UserModel _driver(String uid, String emp) => UserModel(
      uid: uid,
      idEmpresa: emp,
      email: '$uid@test.cl',
      nombre: 'Chofer $uid',
      rol: 'CHOFER',
      activo: true,
      estadoLaboral: 'activo',
    );

void main() {
  group('Bloque 3B.1 — Taxonomía estricta, cupos maxSemirremolques y maxChoferes', () {
    test('Catálogo incluye Camión 3/4 y renombra Furgón/Cerrado a Semirremolque Furgón (sin motor)', () {
      expect(VehicleSpecCatalog.subtiposMotorizado, contains('Camión 3/4'));
      expect(
        VehicleSpecCatalog.subtiposRampla,
        contains(VehicleSpecCatalog.subtipoRamplaFurgon),
      );
      expect(
        VehicleSpecCatalog.subtipoRamplaFurgon,
        equals('Semirremolque Furgón (sin motor)'),
      );
      expect(
        VehicleSpecCatalog.normalizeRamplaSubtype('Furgón / Cerrado'),
        equals('Semirremolque Furgón (sin motor)'),
      );
      expect(
        VehicleSpecCatalog.normalizeRamplaSubtype('Furgon / Cerrado'),
        equals('Semirremolque Furgón (sin motor)'),
      );
    });

    test('CompanyModel expone topes efectivos maxSemirremolques=maxCamiones*3 y maxChoferes=(maxCamiones*2)+1', () {
      final base = CompanyModel(
        id: 'emp_tax',
        nombre: 'Taxonomia SpA',
        idAdmin: 'adm_1',
        creadaEn: DateTime(2026, 1, 1),
        maxCamiones: 2,
      );
      expect(base.effectiveMaxSemirremolques, 6);
      expect(base.effectiveMaxChoferes, 5);
      // Aditivo: campos opcionales nulos no se serializan
      expect(base.toMap().containsKey('maxSemirremolques'), isFalse);
      expect(base.toMap().containsKey('maxChoferes'), isFalse);

      final overridden = base.copyWith(maxSemirremolques: 10, maxChoferes: 8);
      expect(overridden.effectiveMaxSemirremolques, 10);
      expect(overridden.effectiveMaxChoferes, 8);
      expect(overridden.toMap()['maxSemirremolques'], 10);
      expect(overridden.toMap()['maxChoferes'], 8);
    });

    test('AdminRepository exige tope duro maxSemirremolques con contador atómico semirremolquesActivosCount', () async {
      final db = FakeFirebaseFirestore();
      final repo = AdminRepository(db: db);

      await db.collection('empresas').doc('emp_s').set({
        'nombre': 'Semi SpA',
        'idAdmin': 'adm_s',
        'creadaEn': '2026-01-01T00:00:00.000Z',
        'maxCamiones': 1, // => default maxSemirremolques = 3
        'camionesActivosCount': 0,
        'semirremolquesActivosCount': 0,
      });

      for (int i = 1; i <= 3; i++) {
        await repo.addVehicle(VehicleModel(
          id: 'emp_s_RM000$i',
          idEmpresa: 'emp_s',
          patente: 'RM000$i',
          tipoUnidad: 'semirremolque',
        ));
      }

      var empSnap = await db.collection('empresas').doc('emp_s').get();
      expect(empSnap.data()!['camionesActivosCount'], 0);
      expect(empSnap.data()!['semirremolquesActivosCount'], 3);

      // 4to semirremolque supera maxCamiones * 3 = 3
      await expectLater(
        () => repo.addVehicle(VehicleModel(
          id: 'emp_s_RM0004',
          idEmpresa: 'emp_s',
          patente: 'RM0004',
          tipoUnidad: 'semirremolque',
        )),
        throwsA(isA<FleetQuotaExceededException>()
            .having((e) => e.resourceType, 'resourceType', QuotaResourceType.semirremolque)),
      );
    });

    test('AuthRepository y AdminRepository bloquean invitaciones y choferes pasivos sobre maxChoferes', () async {
      final db = FakeFirebaseFirestore();
      final adminRepo = AdminRepository(db: db);
      final authRepo = AuthRepository(firestore: db);

      await db.collection('empresas').doc('emp_c').set({
        'nombre': 'Choferes SpA',
        'idAdmin': 'adm_c',
        'creadaEn': '2026-01-01T00:00:00.000Z',
        'maxCamiones': 1, // => default maxChoferes = (1*2)+1 = 3
      });

      // 2 choferes pasivos + 1 invitación pendiente = 3/3
      await adminRepo.createPassiveDriver(
        idEmpresa: 'emp_c',
        nombre: 'Chofer Uno',
        adminUid: 'adm_c',
      );
      await adminRepo.createPassiveDriver(
        idEmpresa: 'emp_c',
        nombre: 'Chofer Dos',
        adminUid: 'adm_c',
      );
      final code = await authRepo.generateInvitationCode('emp_c', creadoPor: 'adm_c');
      expect(code, isNotEmpty);

      // 4to conductor por invitación debe bloquearse
      await expectLater(
        () => authRepo.generateInvitationCode('emp_c', creadoPor: 'adm_c'),
        throwsA(isA<FleetQuotaExceededException>()
            .having((e) => e.resourceType, 'resourceType', QuotaResourceType.driver)),
      );

      // 4to conductor pasivo también debe bloquearse
      await expectLater(
        () => adminRepo.createPassiveDriver(
          idEmpresa: 'emp_c',
          nombre: 'Chofer Cuatro',
          adminUid: 'adm_c',
        ),
        throwsA(isA<FleetQuotaExceededException>()),
      );
    });

    testWidgets('FlotaAdminView muestra botón "+ Agregar Vehículo" cuando hay cupo disponible', (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final company = CompanyModel(
        id: 'emp_btn',
        nombre: 'Fleet UI SpA',
        idAdmin: 'adm_btn',
        creadaEn: DateTime(2026, 1, 1),
        maxCamiones: 3,
        camionesActivosCount: 1,
      );
      final user = UserModel(
        uid: 'adm_btn',
        nombre: 'Admin',
        email: 'admin@btn.cl',
        rol: 'ADMIN',
        idEmpresa: 'emp_btn',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUserProfileProvider.overrideWith((ref) => Stream.value(user)),
            currentCompanyProvider.overrideWith((ref) => Stream.value(company)),
            adminVehiclesProvider.overrideWith(
              (ref) => Stream.value([
                VehicleModel(id: 'emp_btn_AA1111', idEmpresa: 'emp_btn', patente: 'AA1111'),
              ]),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: SizedBox(width: 1200, height: 800, child: FlotaAdminView())),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('+ Agregar Vehículo'), findsOneWidget);
      expect(find.text('+ Agregar Semirremolque'), findsOneWidget);
      expect(find.textContaining('Semirremolques: 0/9'), findsOneWidget);
    });
  });

  group('Bloque 3B.2 — Los 7 Candados Duros Antifraude', () {
    test('Candado 1: semirremolque bloqueado como unidad motriz en viajes, jornadas y gastos de ruta/tracción', () async {
      final db = FakeFirebaseFirestore();
      const emp = 'emp_c1';
      final drv = _driver('drv_1', emp);
      await db.collection('usuarios').doc(drv.uid).set(drv.toMap());
      final rampla = VehicleModel(
        id: '${emp}_RM1001',
        idEmpresa: emp,
        patente: 'RM1001',
        tipoUnidad: 'semirremolque',
        tieneEquipoAuxiliar: false,
      );
      final reeferAux = VehicleModel(
        id: '${emp}_RF2002',
        idEmpresa: emp,
        patente: 'RF2002',
        tipoUnidad: 'semirremolque',
        tieneEquipoAuxiliar: true,
        capacidadEstanqueAuxiliar: 200,
      );
      await db.collection('vehiculos').doc(rampla.id).set(rampla.toMap());
      await db.collection('vehiculos').doc(reeferAux.id).set(reeferAux.toMap());

      final tripRepo = TripRepository(firestore: db, currentUser: drv);
      final adminRepo = AdminRepository(db: db);

      // 1) Abrir jornada con rampla => bloqueado
      await expectLater(
        () => tripRepo.startShift(ShiftModel(
          id: 'jor_rampla',
          idEmpresa: emp,
          idChofer: drv.uid,
          patenteCamion: 'RM1001',
          startTime: DateTime(2026, 12, 10, 8, 0),
          startOdometer: 100,
          status: 'Activa',
        )),
        throwsA(isA<AntiFraudViolationException>()
            .having((e) => e.code, 'code', AntiFraudCode.trailerAsMotorized)),
      );

      // 2) Crear despacho Web con rampla => bloqueado
      await expectLater(
        () => adminRepo.createDispatchTrip(
          trip: TripModel(
            id: 'trip_rampla',
            idEmpresa: emp,
            idChofer: drv.uid,
            idJornada: '',
            origin: 'Base',
            destination: 'Puerto',
            status: 'Programado',
            startDate: DateTime(2026, 12, 10, 9, 0),
            cargoType: 'suelta',
            tipoOperacion: TripModel.opCargaGeneral,
            guideNumber: 'GD-100',
            client: 'Cliente',
            mandante: 'Mandante',
            value: 100000,
            billingType: 'OS',
            comments: '',
            vehicleId: 'RM1001',
          ),
          adminUid: 'adm_1',
        ),
        throwsA(isA<AntiFraudViolationException>()
            .having((e) => e.code, 'code', AntiFraudCode.trailerAsMotorized)),
      );

      // 3) Peaje en rampla => bloqueado
      await expectLater(
        () => tripRepo.addExpense(ExpenseModel(
          id: 'exp_toll_rampla',
          idEmpresa: emp,
          idChofer: drv.uid,
          idJornada: 'j1',
          amount: 15000,
          type: 'Peaje',
          date: DateTime(2026, 12, 10, 10, 0),
          description: 'Peaje Ruta 5',
          status: 'Pendiente',
          vehicleId: rampla.id,
        )),
        throwsA(isA<AntiFraudViolationException>()
            .having((e) => e.code, 'code', AntiFraudCode.trailerExpenseBlocked)),
      );

      // 4) Combustible tracción o sin equipo auxiliar en rampla => bloqueado
      await expectLater(
        () => tripRepo.recordFuelExpense(
          expense: ExpenseModel(
            id: 'exp_fuel_rampla',
            idEmpresa: emp,
            idChofer: drv.uid,
            idJornada: 'j1',
            amount: 50000,
            type: 'Combustible',
            litros: 50,
            date: DateTime(2026, 12, 10, 10, 0),
            description: 'Diesel',
            status: 'Pendiente',
            vehicleId: rampla.id,
            destinoCombustible: 'CAMION',
          ),
          targetVehicle: rampla,
        ),
        throwsA(isA<AntiFraudViolationException>()
            .having((e) => e.code, 'code', AntiFraudCode.trailerExpenseBlocked)),
      );

      // 5) Combustible AUXILIAR en semirremolque con equipo de frío declarado => permitido (compat B05B)
      final auxRes = await tripRepo.recordFuelExpense(
        expense: ExpenseModel(
          id: 'exp_fuel_reefer_ok',
          idEmpresa: emp,
          idChofer: drv.uid,
          idJornada: 'j1',
          amount: 40000,
          type: 'Combustible',
          litros: 40,
          date: DateTime(2026, 12, 10, 11, 0),
          description: 'Diesel Genset',
          status: 'Pendiente',
          vehicleId: reeferAux.id,
          destinoCombustible: 'AUXILIAR',
          isFullTank: true,
          horometroAtFill: 100,
        ),
        targetVehicle: reeferAux,
      );
      expect(auxRes.vehicleUpdated, isTrue);
    });

    test('Candado 2: exclusividad física 1 a 1 (máx. 1 jornada activa y 1 viaje En Ruta; turnos consecutivos permitidos)', () async {
      final db = FakeFirebaseFirestore();
      const emp = 'emp_c2';
      final drvA = _driver('drv_a', emp);
      final drvB = _driver('drv_b', emp);
      await db.collection('usuarios').doc(drvA.uid).set(drvA.toMap());
      await db.collection('usuarios').doc(drvB.uid).set(drvB.toMap());

      final truck = VehicleModel(
        id: '${emp}_AA1122',
        idEmpresa: emp,
        patente: 'AA1122',
        currentOdometer: 10000,
      );
      await db.collection('vehiculos').doc(truck.id).set(truck.toMap());

      final repoA = TripRepository(firestore: db, currentUser: drvA);
      final repoB = TripRepository(firestore: db, currentUser: drvB);

      // Turno día Chofer A abre jornada
      await repoA.startShift(ShiftModel(
        id: 'jor_dia',
        idEmpresa: emp,
        idChofer: drvA.uid,
        patenteCamion: 'AA1122',
        startTime: DateTime(2026, 12, 10, 8, 0),
        startOdometer: 10000,
        status: 'Activa',
      ));

      // Chofer B intenta abrir jornada simultánea en el mismo camión => bloqueado
      await expectLater(
        () => repoB.startShift(ShiftModel(
          id: 'jor_solapada',
          idEmpresa: emp,
          idChofer: drvB.uid,
          patenteCamion: 'AA1122',
          startTime: DateTime(2026, 12, 10, 9, 0),
          startOdometer: 10050,
          status: 'Activa',
        )),
        throwsA(isA<AntiFraudViolationException>()
            .having((e) => e.code, 'code', AntiFraudCode.activeShiftConflict)),
      );

      // Chofer A abre viaje En Ruta #1
      await repoA.startTrip(TripModel(
        id: 'trip_1',
        idEmpresa: emp,
        idChofer: drvA.uid,
        idJornada: 'jor_dia',
        origin: 'Base',
        destination: 'Puerto',
        status: 'En Ruta',
        startDate: DateTime(2026, 12, 10, 8, 30),
        cargoType: 'completo',
        client: 'C1',
        mandante: 'M1',
        value: 100000,
        billingType: 'OS',
        comments: '',
        vehicleId: 'AA1122',
      ));

      // Intento de 2do viaje En Ruta simultáneo en la misma unidad => bloqueado
      await expectLater(
        () => repoA.startTrip(TripModel(
          id: 'trip_2_concurrent',
          idEmpresa: emp,
          idChofer: drvA.uid,
          idJornada: 'jor_dia',
          origin: 'Base',
          destination: 'Planta',
          status: 'En Ruta',
          startDate: DateTime(2026, 12, 10, 9, 0),
          cargoType: 'completo',
          client: 'C1',
          mandante: 'M1',
          value: 90000,
          billingType: 'OS',
          comments: '',
          vehicleId: 'AA1122',
        )),
        throwsA(isA<AntiFraudViolationException>()
            .having((e) => e.code, 'code', AntiFraudCode.activeTripConflict)),
      );

      // Cerrar viaje #1 y cerrar jornada día -> Turno noche Chofer B entra limpio
      await repoA.endTripWithGuide('trip_1', 'G-100', totalKm: 120);
      await repoA.endShift('jor_dia', 10120);

      await repoB.startShift(ShiftModel(
        id: 'jor_noche',
        idEmpresa: emp,
        idChofer: drvB.uid,
        patenteCamion: 'AA1122',
        startTime: DateTime(2026, 12, 10, 20, 0),
        startOdometer: 10120,
        status: 'Activa',
      ));
      final shiftSnap = await db.collection('jornadas').doc('jor_noche').get();
      expect(shiftSnap.exists, isTrue);
    });

    test('Candado 3: anti back-office fantasma en Despacho Web, Ziyu/Proformas y Liquidaciones', () async {
      final db = FakeFirebaseFirestore();
      const emp = 'emp_c3';
      final adminRepo = AdminRepository(db: db);

      final activeTruck = VehicleModel(id: '${emp}_AA1111', idEmpresa: emp, patente: 'AA1111');
      await db.collection('vehiculos').doc(activeTruck.id).set(activeTruck.toMap());

      // Despacho Web con patente no registrada => rechazado
      await expectLater(
        () => adminRepo.createDispatchTrip(
          trip: TripModel(
            id: 'trip_ghost',
            idEmpresa: emp,
            idChofer: '',
            idJornada: '',
            origin: 'Base',
            destination: 'Puerto',
            status: 'Programado',
            startDate: DateTime(2026, 12, 12, 9, 0),
            cargoType: 'suelta',
            tipoOperacion: TripModel.opCargaGeneral,
            guideNumber: 'GD-100',
            client: 'Cliente',
            mandante: 'Mandante',
            value: 150000,
            billingType: 'OS',
            comments: '',
            vehicleId: 'ZZ9999',
          ),
          adminUid: 'adm_1',
        ),
        throwsA(isA<AntiFraudViolationException>()
            .having((e) => e.code, 'code', AntiFraudCode.unregisteredVehicle)),
      );

      // ZiyuService bloquea registros cuya patente no es motorizada activa y reporta patentes omitidas
      final ziyuRecs = [
        ZiyuRecord(osNumber: 'OS-OK', vehiclePlate: 'AA1111', value: 100000, rawData: '', rowIndex: 1),
        ZiyuRecord(osNumber: 'OS-GHOST-1', vehiclePlate: 'ZZ8888', value: 120000, rawData: '', rowIndex: 2),
        ZiyuRecord(osNumber: 'OS-GHOST-2', vehiclePlate: 'ZZ9999', value: 130000, rawData: '', rowIndex: 3),
      ];
      final recon = ZiyuService.reconcile(
        ziyuRecords: ziyuRecs,
        bitacoraTrips: const [],
        vehicles: [activeTruck],
        enforceRegisteredMotorized: true,
      );
      final summary = ZiyuService.summarize(recon);
      expect(summary['unregisteredVehicle'], 2);
      expect(ZiyuService.extractUnregisteredPlates(recon), ['ZZ8888', 'ZZ9999']);

      // Liquidación con viaje fantasma en Firestore => rechazada
      await db.collection('viajes').doc('trip_ghost_legacy').set(
        TripModel(
          id: 'trip_ghost_legacy',
          idEmpresa: emp,
          idChofer: 'drv_1',
          idJornada: 'j1',
          origin: 'A',
          destination: 'B',
          status: 'Finalizado',
          startDate: DateTime(2026, 12, 12, 8, 0),
          cargoType: 'completo',
          client: 'C',
          mandante: 'M',
          value: 100000,
          billingType: 'OS',
          comments: '',
          vehicleId: 'FAKE99',
        ).toMap(),
      );

      await expectLater(
        () => adminRepo.createLiquidacion(
          LiquidacionModel(
            id: '',
            idEmpresa: emp,
            montoTotal: 119000,
            montoNeto: 100000,
            montoIva: 19000,
            montoBruto: 119000,
            viajesCount: 1,
            estado: LiquidacionModel.estadoPendiente,
            referencia: 'LIQ-GHOST',
            fechaCreacion: DateTime(2026, 12, 15),
            tripIds: const ['trip_ghost_legacy'],
          ),
          adminUid: 'adm_1',
        ),
        throwsA(isA<AntiFraudViolationException>()
            .having((e) => e.code, 'code', AntiFraudCode.unregisteredVehicle)),
      );
    });

    test('Candado 4: bloqueo mensual anti-rotación ("cambio de camiseta") y bloqueo de borrado con historial', () async {
      final db = FakeFirebaseFirestore();
      const emp = 'emp_c4';
      final adminRepo = AdminRepository(db: db);

      await db.collection('empresas').doc(emp).set({
        'nombre': 'Rotacion SpA',
        'idAdmin': 'adm_4',
        'creadaEn': '2026-01-01T00:00:00.000Z',
        'maxCamiones': 1,
        'camionesActivosCount': 0,
      });

      final truck1 = VehicleModel(id: '${emp}_AA1111', idEmpresa: emp, patente: 'AA1111');
      await adminRepo.addVehicle(truck1);

      // Registrar viaje -> estampa tieneHistorialOperativo=true y cupoBloqueadoHasta (1° mes siguiente)
      await adminRepo.createDispatchTrip(
        trip: TripModel(
          id: 'trip_lock_1',
          idEmpresa: emp,
          idChofer: '',
          idJornada: '',
          origin: 'Base',
          destination: 'Puerto',
          status: 'Programado',
          startDate: DateTime.now(),
          cargoType: 'suelta',
          tipoOperacion: TripModel.opCargaGeneral,
          guideNumber: 'GD-101',
          client: 'Cliente',
          mandante: 'Mandante',
          value: 100000,
          billingType: 'OS',
          comments: '',
          vehicleId: 'AA1111',
        ),
        adminUid: 'adm_4',
      );

      final lockedSnap = await db.collection('vehiculos').doc(truck1.id).get();
      final lockedVeh = VehicleModel.fromMap(lockedSnap.data()!, lockedSnap.id);
      expect(lockedVeh.tieneHistorialOperativo, isTrue);
      expect(lockedVeh.cupoBloqueadoHasta, isNotNull);
      expect(lockedVeh.hasMonthlyQuotaLock(), isTrue);

      // ADMIN intenta eliminar vehículo con historial => bloqueado
      await expectLater(
        () => adminRepo.deleteVehicle(truck1.id, idEmpresa: emp, isSuperAdmin: false),
        throwsA(isA<AntiFraudViolationException>()
            .having((e) => e.code, 'code', AntiFraudCode.vehicleHasHistory)),
      );

      // ADMIN pasa vehículo a fuera_servicio dentro del mismo mes => NO libera camionesActivosCount
      await adminRepo.updateVehicle(
        lockedVeh.copyWith(estadoOperativo: 'fuera_servicio'),
        isSuperAdmin: false,
      );
      var empSnap = await db.collection('empresas').doc(emp).get();
      expect(empSnap.data()!['camionesActivosCount'], 1);

      // ADMIN intenta ingresar otro camión en el mismo mes ("cambio de camiseta") => bloqueado
      await expectLater(
        () => adminRepo.addVehicle(VehicleModel(
          id: '${emp}_BB2222',
          idEmpresa: emp,
          patente: 'BB2222',
        )),
        throwsA(isA<FleetQuotaExceededException>()),
      );

      // SUPER_ADMIN sí puede liberar cupo por venta/siniestro y eliminar
      await adminRepo.deleteVehicle(truck1.id, idEmpresa: emp, isSuperAdmin: true);
      empSnap = await db.collection('empresas').doc(emp).get();
      expect(empSnap.data()!['camionesActivosCount'], 0);
    });

    test('Candado 5: patente y tipoUnidad inmutables para ADMIN tras historial o 24 h (SUPER_ADMIN override)', () async {
      final db = FakeFirebaseFirestore();
      const emp = 'emp_c5';
      final adminRepo = AdminRepository(db: db);

      await db.collection('empresas').doc(emp).set({
        'nombre': 'Identidad SpA',
        'idAdmin': 'adm_5',
        'creadaEn': '2026-01-01T00:00:00.000Z',
        'maxCamiones': 3,
        'camionesActivosCount': 1,
      });

      final oldVeh = VehicleModel(
        id: '${emp}_AA1111',
        idEmpresa: emp,
        patente: 'AA1111',
        creadoEn: DateTime.now().subtract(const Duration(hours: 30)),
      );
      await db.collection('vehiculos').doc(oldVeh.id).set(oldVeh.toMap());

      // ADMIN intenta cambiar patente pasadas 24 h => bloqueado
      await expectLater(
        () => adminRepo.updateVehicle(
          oldVeh.copyWith(patente: 'BB2222'),
          isSuperAdmin: false,
        ),
        throwsA(isA<AntiFraudViolationException>()
            .having((e) => e.code, 'code', AntiFraudCode.vehicleIdentityLocked)),
      );

      // SUPER_ADMIN sí puede corregir error de tipeo
      await adminRepo.updateVehicle(
        oldVeh.copyWith(patente: 'BB2222'),
        isSuperAdmin: true,
      );
      final updated = await db.collection('vehiculos').doc(oldVeh.id).get();
      expect(updated.data()!['patente'], 'BB2222');
    });

    test('Candado 6: normalización, unicidad por empresa, formato chileno 6 chars y excepción patenteExtranjera', () async {
      final db = FakeFirebaseFirestore();
      const emp = 'emp_c6';
      final adminRepo = AdminRepository(db: db);

      await db.collection('empresas').doc(emp).set({
        'nombre': 'Patentes SpA',
        'idAdmin': 'adm_6',
        'creadaEn': '2026-01-01T00:00:00.000Z',
        'maxCamiones': 5,
        'camionesActivosCount': 0,
      });

      // Normaliza guiones/espacios/minúsculas -> ABCD12
      await adminRepo.addVehicle(VehicleModel(
        id: '${emp}_ABCD12',
        idEmpresa: emp,
        patente: ' ab-cd 12 ',
      ));
      final saved = await db.collection('vehiculos').doc('${emp}_ABCD12').get();
      expect(saved.data()!['patente'], 'ABCD12');

      // Duplicada en misma empresa => bloqueado
      await expectLater(
        () => adminRepo.addVehicle(VehicleModel(
          id: 'otro_id',
          idEmpresa: emp,
          patente: 'AB-CD-12',
        )),
        throwsA(isA<AntiFraudViolationException>()
            .having((e) => e.code, 'code', AntiFraudCode.duplicatePlate)),
      );

      // Formato chileno inválido (7 chars) sin patenteExtranjera => bloqueado
      await expectLater(
        () => adminRepo.addVehicle(VehicleModel(
          id: '${emp}_ABC1234',
          idEmpresa: emp,
          patente: 'ABC1234',
          patenteExtranjera: false,
        )),
        throwsA(isA<AntiFraudViolationException>()
            .having((e) => e.code, 'code', AntiFraudCode.invalidPlateFormat)),
      );

      // Con patenteExtranjera: true (ej. patente argentina AA123BB de 7 chars) => permitido
      await adminRepo.addVehicle(VehicleModel(
        id: '${emp}_AA123BB',
        idEmpresa: emp,
        patente: 'aa-123-bb',
        patenteExtranjera: true,
      ));
      final foreignSaved = await db.collection('vehiculos').doc('${emp}_AA123BB').get();
      expect(foreignSaved.data()!['patente'], 'AA123BB');
      expect(foreignSaved.data()!['patenteExtranjera'], isTrue);
    });

    test('Candado 7: no-solapamiento horario en Despacho Web (superpuesto bloquea; consecutivo pasa)', () async {
      final db = FakeFirebaseFirestore();
      const emp = 'emp_c7';
      final adminRepo = AdminRepository(db: db);

      await db.collection('vehiculos').doc('${emp}_CC3344').set(
        VehicleModel(id: '${emp}_CC3344', idEmpresa: emp, patente: 'CC3344').toMap(),
      );

      final t1Start = DateTime(2026, 12, 20, 8, 0);
      await adminRepo.createDispatchTrip(
        trip: TripModel(
          id: 'disp_1',
          idEmpresa: emp,
          idChofer: '',
          idJornada: '',
          origin: 'Base',
          destination: 'Puerto',
          status: 'Programado',
          startDate: t1Start,
          fechaProgramada: t1Start,
          endDate: t1Start.add(const Duration(hours: 3)), // 08:00..11:00
          cargoType: 'suelta',
          tipoOperacion: TripModel.opCargaGeneral,
          guideNumber: 'GD-103',
          client: 'C',
          mandante: 'M',
          value: 100000,
          billingType: 'OS',
          comments: '',
          vehicleId: 'CC3344',
        ),
        adminUid: 'adm_7',
      );

      // Solapado (09:30..12:30) => bloqueado
      await expectLater(
        () => adminRepo.createDispatchTrip(
          trip: TripModel(
            id: 'disp_overlap',
            idEmpresa: emp,
            idChofer: '',
            idJornada: '',
            origin: 'Base',
            destination: 'Planta',
            status: 'Programado',
            startDate: DateTime(2026, 12, 20, 9, 30),
            fechaProgramada: DateTime(2026, 12, 20, 9, 30),
            cargoType: 'suelta',
            tipoOperacion: TripModel.opCargaGeneral,
            guideNumber: 'GD-102',
            client: 'C',
            mandante: 'M',
            value: 100000,
            billingType: 'OS',
            comments: '',
            vehicleId: 'CC3344',
          ),
          adminUid: 'adm_7',
        ),
        throwsA(isA<AntiFraudViolationException>()
            .having((e) => e.code, 'code', AntiFraudCode.scheduleOverlap)),
      );

      // Consecutivo exacto (11:00..14:00) => permitido
      await adminRepo.createDispatchTrip(
        trip: TripModel(
          id: 'disp_next',
          idEmpresa: emp,
          idChofer: '',
          idJornada: '',
          origin: 'Puerto',
          destination: 'Base',
          status: 'Programado',
          startDate: DateTime(2026, 12, 20, 11, 0),
          fechaProgramada: DateTime(2026, 12, 20, 11, 0),
          cargoType: 'suelta',
          tipoOperacion: TripModel.opCargaGeneral,
          guideNumber: 'GD-103',
          client: 'C',
          mandante: 'M',
          value: 100000,
          billingType: 'OS',
          comments: '',
          vehicleId: 'CC3344',
        ),
        adminUid: 'adm_7',
      );
      final snap = await db.collection('viajes').doc('disp_next').get();
      expect(snap.exists, isTrue);
    });
  });

  group('Bloque 3B.3 — Filtro ModoGPS y las 4 Señales Silenciosas ANTI_FRAUD_SIGNAL', () {
    test('Filtro ModoGPS oculta no registradas/ramplas/inactivas y genera señal (a) sobre maxCamiones', () {
      final company = CompanyModel(
        id: 'emp_gps',
        nombre: 'GPS SpA',
        idAdmin: 'adm_g',
        creadaEn: DateTime(2026, 1, 1),
        maxCamiones: 1,
      );
      final vehicles = [
        VehicleModel(id: 'v1', idEmpresa: 'emp_gps', patente: 'AA1111'),
        VehicleModel(
          id: 'v2',
          idEmpresa: 'emp_gps',
          patente: 'BB2222',
          estadoOperativo: 'fuera_servicio',
        ),
        VehicleModel(
          id: 'v3',
          idEmpresa: 'emp_gps',
          patente: 'RM1001',
          tipoUnidad: 'semirremolque',
        ),
      ];
      GpsUnit makeUnit(String plate, double speed) => GpsUnit(
            id: plate,
            plate: plate,
            driverName: 'Chofer GPS',
            position: const LatLng(-36.82, -73.05),
            speed: speed,
            lastUpdate: DateTime(2026, 12, 20, 10, 0),
            status: speed > 0 ? 'moving' : 'stopped',
          );

      final res = AntiFraudGuardService.filterModoGpsUnits(
        rawUnits: [
          makeUnit('AA-11-11', 65),
          makeUnit('BB-22-22', 55), // inactivo -> bloqueado
          makeUnit('RM-10-01', 60), // rampla -> bloqueado
          makeUnit('ZZ-99-99', 70), // no registrada -> bloqueado
        ],
        tenantVehicles: vehicles,
        company: company,
      );

      expect(res.authorizedUnits.map((u) => u.plate).toList(), ['AA-11-11']);
      expect(res.blockedUnits.length, 3);
      expect(res.totalMovingRawUnits, 4);
      expect(res.triggersOverQuotaSignal, isTrue);

      final sigA = AntiFraudGuardService.evaluateModoGpsOverQuotaSignal(
        idEmpresa: 'emp_gps',
        filterResult: res,
      );
      expect(sigA, isNotNull);
      expect(sigA!.signalType, AntiFraudSignalType.modoGpsMovingOverQuota);
    });

    test('Señales (b) >1.300 km/24h, (c) patentes no registradas repetidas y (d) >=2 bajas trimestre en auditoria', () async {
      final db = FakeFirebaseFirestore();
      const emp = 'emp_sig';
      final adminRepo = AdminRepository(db: db);

      await db.collection('empresas').doc(emp).set({
        'nombre': 'Signals SpA',
        'idAdmin': 'adm_sig',
        'creadaEn': '2026-01-01T00:00:00.000Z',
        'maxCamiones': 5,
        'camionesActivosCount': 0,
      });

      final v1 = VehicleModel(id: '${emp}_AA1111', idEmpresa: emp, patente: 'AA1111');
      final v2 = VehicleModel(id: '${emp}_BB2222', idEmpresa: emp, patente: 'BB2222');
      await adminRepo.addVehicle(v1);
      await adminRepo.addVehicle(v2);

      // Señal (b): >1.300 km en 24h al registrar viaje finalizado (sin bloquear al usuario)
      final now = DateTime(2026, 12, 20, 14, 0);
      await adminRepo.createFinalizedWebTrip(
        trip: TripModel(
          id: 'trip_km_1',
          idEmpresa: emp,
          idChofer: 'drv_1',
          idJornada: 'WEB_ADMIN',
          origin: 'A',
          destination: 'B',
          status: 'Finalizado',
          startDate: now.subtract(const Duration(hours: 10)),
          endDate: now.subtract(const Duration(hours: 2)),
          totalKm: 800,
          cargoType: 'completo',
          client: 'C',
          mandante: 'M',
          value: 200000,
          billingType: 'OS',
          comments: '',
          vehicleId: 'AA1111',
        ),
        adminUid: 'adm_sig',
      );
      await adminRepo.createFinalizedWebTrip(
        trip: TripModel(
          id: 'trip_km_2',
          idEmpresa: emp,
          idChofer: 'drv_1',
          idJornada: 'WEB_ADMIN',
          origin: 'B',
          destination: 'C',
          status: 'Finalizado',
          startDate: now.subtract(const Duration(hours: 1)),
          endDate: now,
          totalKm: 650, // 800 + 650 = 1.450 km > 1.300 km
          cargoType: 'completo',
          client: 'C',
          mandante: 'M',
          value: 200000,
          billingType: 'OS',
          comments: '',
          vehicleId: 'AA1111',
        ),
        adminUid: 'adm_sig',
      );

      // Señal (c): rechazos repetidos de patentes no registradas
      final sigC = AntiFraudGuardService.evaluateRepeatedUnregisteredPlatesSignal(
        idEmpresa: emp,
        source: 'ziyu_csv',
        rejectedPlates: const ['XX1111', 'YY2222'],
        rejectedRowCount: 3,
      );
      expect(sigC, isNotNull);
      await adminRepo.recordAntiFraudSignal(
        idEmpresa: emp,
        signal: sigC!,
        actorUid: 'adm_sig',
      );

      // Señal (d): >=2 bajas/fuera_servicio en el trimestre (v2 dos veces o v1+v2)
      await adminRepo.updateVehicle(
        v1.copyWith(estadoOperativo: 'fuera_servicio'),
        isSuperAdmin: true,
        adminUid: 'adm_sig',
      );
      await adminRepo.updateVehicle(
        v2.copyWith(estadoOperativo: 'fuera_servicio'),
        isSuperAdmin: true,
        adminUid: 'adm_sig',
      );

      final audits = await db
          .collection('auditoria')
          .where('idEmpresa', isEqualTo: emp)
          .where('accion', isEqualTo: AntiFraudSignalType.auditAction)
          .get();
      final signalTypes = audits.docs
          .map((d) => (d.data()['detalles'] as Map)['signalType'])
          .toSet();
      expect(signalTypes, contains(AntiFraudSignalType.excessiveDailyKm));
      expect(signalTypes, contains(AntiFraudSignalType.repeatedUnregisteredPlates));
      expect(signalTypes, contains(AntiFraudSignalType.frequentQuarterlyDeactivations));
      expect(audits.docs.first.data()['fecha'], isA<Timestamp>());
    });

    test('Compatibilidad producción: 0 índices nuevos (24 exactos) y VehicleModel default en 53 claves', () {
      final indexes = jsonDecode(File('firestore.indexes.json').readAsStringSync()) as Map<String, dynamic>;
      expect((indexes['indexes'] as List).length, 24);
      final v = VehicleModel(id: 'emp_AA1111', idEmpresa: 'emp', patente: 'AA1111');
      expect(v.toMap().length, 53);
    });
  });
}

