import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/data/repositories/cuenta_corriente_repository.dart';
import 'package:bitacora/features/admin/domain/models/cuenta_corriente_model.dart';
import 'package:bitacora/features/admin/domain/services/cuenta_corriente_service.dart';
import 'package:bitacora/features/admin/domain/services/fleet_quota_service.dart';
import 'package:bitacora/features/admin/domain/services/super_admin_tenant_service.dart';
import 'package:bitacora/features/auth/data/repositories/auth_repository.dart';
import 'package:bitacora/features/auth/domain/models/company_model.dart';
import 'package:bitacora/features/auth/domain/models/invitation_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';

void main() {
  group('Bloque 3C.1 — CompanyModel, Suscripción y InvitationModel Timestamp', () {
    test('CompanyModel legacy sin campos nuevos conserva retrocompatibilidad activa y 9 claves en toMap()', () {
      final legacy = CompanyModel(
        id: 'emp_legacy',
        nombre: 'Legacy SpA',
        idAdmin: 'adm_1',
        creadaEn: DateTime(2026, 1, 1),
        rut: '76.543.210-3',
        nombreFantasia: 'Legacy',
        giro: 'Transporte',
        direccion: 'Valparaíso',
        tipoOperacion: 'Mixto',
      );
      expect(legacy.toMap().length, 9);
      expect(legacy.effectiveEstadoSuscripcion, CompanyModel.suscripcionActiva);
      expect(legacy.effectiveMaxAdmins, CompanyModel.defaultMaxAdmins);
      expect(legacy.isSubscriptionWritable(DateTime(2026, 12, 24)), isTrue);
      expect(legacy.isReadOnlyBySubscription(DateTime(2026, 12, 24)), isFalse);
    });

    test('Control de suscripción bloquea escrituras en pendiente, suspendida o suscripcionVenceEn vencida', () {
      final now = DateTime.utc(2026, 12, 24, 12, 0);
      final base = CompanyModel(
        id: 'emp_saas',
        nombre: 'SaaS Trans SpA',
        idAdmin: '',
        creadaEn: DateTime.utc(2026, 1, 1),
        maxCamiones: 3,
      );

      final pending = base.copyWith(estadoSuscripcion: CompanyModel.suscripcionPendiente);
      expect(pending.isReadOnlyBySubscription(now), isTrue);
      expect(
        () => FleetQuotaService.assertSubscriptionWritable(pending, now: now),
        throwsA(isA<SubscriptionReadOnlyException>()),
      );

      final suspended = base.copyWith(estadoSuscripcion: CompanyModel.suscripcionSuspendida);
      expect(suspended.isReadOnlyBySubscription(now), isTrue);
      expect(
        () => FleetQuotaService.assertSubscriptionWritable(suspended, now: now),
        throwsA(isA<SubscriptionReadOnlyException>()),
      );

      // SUPER_ADMIN bypass para gobernanza
      expect(
        () => FleetQuotaService.assertSubscriptionWritable(
          suspended,
          now: now,
          isSuperAdmin: true,
        ),
        returnsNormally,
      );

      final expired = base.copyWith(
        estadoSuscripcion: CompanyModel.suscripcionActiva,
        suscripcionVenceEn: DateTime.utc(2026, 12, 23, 23, 59),
      );
      expect(expired.isReadOnlyBySubscription(now), isTrue);
      expect(expired.toMap()['suscripcionVenceEn'], isA<Timestamp>());

      final valid = base.copyWith(
        estadoSuscripcion: CompanyModel.suscripcionActiva,
        suscripcionVenceEn: DateTime.utc(2027, 1, 31, 23, 59),
      );
      expect(valid.isSubscriptionWritable(now), isTrue);
    });

    test('InvitationModel escribe expiresAt como Timestamp nativo y lee legacy ISO string + rol', () {
      final exp = DateTime.utc(2026, 12, 30, 12, 0);
      final adminInv = InvitationModel(
        id: 'BIT-AAAA-BBBB-CCCC',
        codigo: 'BIT-AAAA-BBBB-CCCC',
        idEmpresa: 'emp_1',
        rol: InvitationModel.rolAdmin,
        usada: false,
        creadaEn: DateTime.utc(2026, 12, 28, 12, 0),
        expiresAt: exp,
      );
      final map = adminInv.toMap();
      expect(map['rol'], InvitationModel.rolAdmin);
      expect(map['expiresAt'], isA<Timestamp>());

      // Lectura retrocompatible desde string ISO sin campo rol
      final legacyParsed = InvitationModel.fromMap({
        'codigo': 'BIT-1111-2222-3333',
        'idEmpresa': 'emp_1',
        'usada': false,
        'creadaEn': '2026-12-20T00:00:00.000Z',
        'expiresAt': '2026-12-25T00:00:00.000Z',
      }, 'BIT-1111-2222-3333');
      expect(legacyParsed.rol, InvitationModel.rolChofer);
      expect(legacyParsed.expiresAt, DateTime.utc(2026, 12, 25));
    });
  });

  group('Bloque 3C.2 — SuperAdminTenantService y Puerta Cerrada (Opción 1)', () {
    test('provisionTenantWithAdminInvitation crea empresa + config + invitación ADMIN 1-uso y permite canje atómico', () async {
      final db = FakeFirebaseFirestore();
      final clock = DateTime.utc(2026, 12, 24, 15, 0);
      final superSvc = SuperAdminTenantService(db: db, now: () => clock);
      final authRepo = AuthRepository(firestore: db, now: () => clock);

      final res = await superSvc.provisionTenantWithAdminInvitation(
        superAdminUid: 'super_1',
        nombreEmpresa: 'Transportes Pacífico SpA',
        customEmpresaId: 'emp_pacifico',
        maxCamiones: 3,
        estadoSuscripcion: CompanyModel.suscripcionActiva,
        suscripcionVenceEn: DateTime.utc(2027, 6, 30),
      );

      expect(res.idEmpresa, 'emp_pacifico');
      expect(res.maxCamiones, 3);
      expect(res.maxSemirremolques, 9);
      expect(res.maxChoferes, 7);
      expect(res.maxAdmins, 2);

      final empSnap = await db.collection('empresas').doc('emp_pacifico').get();
      expect(empSnap.exists, isTrue);
      expect(empSnap.data()!['camionesActivosCount'], 0);
      expect(empSnap.data()!['semirremolquesActivosCount'], 0);
      expect(empSnap.data()!['choferesActivosCount'], 0);
      expect(empSnap.data()!['adminsActivosCount'], 0);
      expect(empSnap.data()!['suscripcionVenceEn'], isA<Timestamp>());

      final cfgSnap = await db.collection('configuraciones_empresa').doc('emp_pacifico').get();
      expect(cfgSnap.exists, isTrue);

      final invSnap = await db.collection('invitaciones').doc(res.adminInvitationCode).get();
      expect(invSnap.exists, isTrue);
      expect(invSnap.data()!['rol'], InvitationModel.rolAdmin);
      expect(invSnap.data()!['expiresAt'], isA<Timestamp>());

      // Cliente canjea la invitación ADMIN de 1 uso
      await authRepo.redeemInvitationTransaction(
        uid: 'adm_pacifico_1',
        email: 'admin@pacifico.cl',
        nombre: 'Camila Soto',
        invitationId: res.adminInvitationCode,
      );

      final userSnap = await db.collection('usuarios').doc('adm_pacifico_1').get();
      expect(userSnap.data()!['rol'], 'ADMIN');
      expect(userSnap.data()!['idEmpresa'], 'emp_pacifico');
      expect(userSnap.data()!['invitationId'], res.adminInvitationCode);

      final empAfter = await db.collection('empresas').doc('emp_pacifico').get();
      expect(empAfter.data()!['adminsActivosCount'], 1);

      // Re-uso de la invitación ADMIN falla
      await expectLater(
        () => authRepo.redeemInvitationTransaction(
          uid: 'adm_pacifico_2',
          email: 'otro@pacifico.cl',
          nombre: 'Intruso',
          invitationId: res.adminInvitationCode,
        ),
        throwsA(isA<StateError>()),
      );

      // Emitir 2° invitación ADMIN permitida (1/2 -> 2/2), 3° bloqueada por maxAdmins == 2
      final inv2 = await superSvc.generateAdminInvitation(
        superAdminUid: 'super_1',
        idEmpresa: 'emp_pacifico',
      );
      expect(inv2.isAdminInvitation, isTrue);

      await expectLater(
        () => superSvc.generateAdminInvitation(
          superAdminUid: 'super_1',
          idEmpresa: 'emp_pacifico',
        ),
        throwsA(isA<FleetQuotaExceededException>()),
      );
    });

    test('updateTenantQuotas, updateTenantSubscription y forceReleaseMonthlyQuotaLock operan con auditoría', () async {
      final db = FakeFirebaseFirestore();
      final now = DateTime.utc(2026, 12, 10, 12, 0);
      final superSvc = SuperAdminTenantService(db: db, now: () => now);

      await db.collection('empresas').doc('emp_gov').set({
        'nombre': 'Gov Trans',
        'idAdmin': 'adm_1',
        'creadaEn': '2026-01-01T00:00:00.000Z',
        'activo': true,
        'maxCamiones': 2,
        'camionesActivosCount': 1,
        'estadoSuscripcion': 'activa',
      });
      await db.collection('vehiculos').doc('emp_gov_AA1111').set(
        VehicleModel(
          id: 'emp_gov_AA1111',
          idEmpresa: 'emp_gov',
          patente: 'AA1111',
          tieneHistorialOperativo: true,
          cupoBloqueadoHasta: DateTime.utc(2027, 1, 1),
        ).toMap(),
      );

      await superSvc.updateTenantQuotas(
        superAdminUid: 'super_1',
        idEmpresa: 'emp_gov',
        maxCamiones: 5,
        maxSemirremolques: 12,
        maxChoferes: 11,
        maxAdmins: 3,
        motivo: 'Ampliación comercial Plan Flota',
      );
      final empAfterQuotas = await db.collection('empresas').doc('emp_gov').get();
      expect(empAfterQuotas.data()!['maxCamiones'], 5);
      expect(empAfterQuotas.data()!['maxSemirremolques'], 12);
      expect(empAfterQuotas.data()!['maxChoferes'], 11);
      expect(empAfterQuotas.data()!['maxAdmins'], 3);

      await superSvc.updateTenantSubscription(
        superAdminUid: 'super_1',
        idEmpresa: 'emp_gov',
        estadoSuscripcion: CompanyModel.suscripcionSuspendida,
        suscripcionVenceEn: DateTime.utc(2026, 12, 31),
        motivo: 'Mora 30 días',
      );
      final empAfterSub = await db.collection('empresas').doc('emp_gov').get();
      expect(empAfterSub.data()!['estadoSuscripcion'], 'suspendida');
      expect(empAfterSub.data()!['suscripcionVenceEn'], isA<Timestamp>());

      await superSvc.forceReleaseMonthlyQuotaLock(
        superAdminUid: 'super_1',
        idEmpresa: 'emp_gov',
        vehicleId: 'emp_gov_AA1111',
        motivo: 'Venta confirmada por factura notarial',
      );
      final vehAfter = await db.collection('vehiculos').doc('emp_gov_AA1111').get();
      expect(vehAfter.data()!['estadoOperativo'], 'fuera_servicio');
      expect(vehAfter.data()!['estadoCicloVida'], 'BAJA');
      expect(vehAfter.data()!['cupoBloqueadoHasta'], isNull);

      final empAfterRel = await db.collection('empresas').doc('emp_gov').get();
      expect(empAfterRel.data()!['camionesActivosCount'], 0);
    });
  });

  group('Bloque 3C.3 — Suscripción Solo Lectura, Baja Lógica Choferes y CxC Transaccional', () {
    test('Empresa suspendida bloquea escrituras en AdminRepository y AuthRepository', () async {
      final db = FakeFirebaseFirestore();
      await db.collection('empresas').doc('emp_susp').set({
        'nombre': 'Suspendida SpA',
        'idAdmin': 'adm_s',
        'creadaEn': '2026-01-01T00:00:00.000Z',
        'activo': true,
        'maxCamiones': 2,
        'camionesActivosCount': 0,
        'estadoSuscripcion': 'suspendida',
      });

      final adminRepo = AdminRepository(db: db);
      final authRepo = AuthRepository(firestore: db);

      await expectLater(
        () => adminRepo.addVehicle(
          VehicleModel(
            id: 'emp_susp_BB2222',
            idEmpresa: 'emp_susp',
            patente: 'BB2222',
          ),
        ),
        throwsA(isA<SubscriptionReadOnlyException>()),
      );

      await expectLater(
        () => adminRepo.createPassiveDriver(
          idEmpresa: 'emp_susp',
          nombre: 'Chofer Bloqueado',
          adminUid: 'adm_s',
        ),
        throwsA(isA<SubscriptionReadOnlyException>()),
      );

      await expectLater(
        () => authRepo.generateInvitationCode('emp_susp', creadoPor: 'adm_s'),
        throwsA(isA<SubscriptionReadOnlyException>()),
      );
    });

    test('createPassiveDriver y deactivateDriverSoftDelete sincronizan choferesActivosCount y baja lógica', () async {
      final db = FakeFirebaseFirestore();
      await db.collection('empresas').doc('emp_drv').set({
        'nombre': 'Drivers SpA',
        'idAdmin': 'adm_d',
        'creadaEn': '2026-01-01T00:00:00.000Z',
        'activo': true,
        'maxCamiones': 1,
        'maxChoferes': 1,
        'choferesActivosCount': 0,
        'estadoSuscripcion': 'activa',
      });

      final adminRepo = AdminRepository(db: db);
      final driver = await adminRepo.createPassiveDriver(
        idEmpresa: 'emp_drv',
        nombre: 'Luis Herrera',
        adminUid: 'adm_d',
      );
      expect((await db.collection('empresas').doc('emp_drv').get()).data()!['choferesActivosCount'], 1);

      // Segundo chofer bloqueado por maxChoferes == 1
      await expectLater(
        () => adminRepo.createPassiveDriver(
          idEmpresa: 'emp_drv',
          nombre: 'Pedro Extra',
          adminUid: 'adm_d',
        ),
        throwsA(isA<FleetQuotaExceededException>()),
      );

      // Baja lógica libera choferesActivosCount sin borrar el documento
      await adminRepo.deactivateDriverSoftDelete(
        idEmpresa: 'emp_drv',
        driverUid: driver.uid,
        adminUid: 'adm_d',
        motivo: 'Fin de contrato',
      );
      final drvSnap = await db.collection('usuarios').doc(driver.uid).get();
      expect(drvSnap.exists, isTrue);
      expect(drvSnap.data()!['activo'], isFalse);
      expect(drvSnap.data()!['estadoLaboral'], 'desvinculado');
      expect((await db.collection('empresas').doc('emp_drv').get()).data()!['choferesActivosCount'], 0);
    });

    test('persistirReliquidacionViaje valida cierres_contables en transacción y escribe auditoría', () async {
      final db = FakeFirebaseFirestore();
      final cxcRepo = CuentaCorrienteRepository(db: db);

      final trip = TripModel(
        id: 'trip_reliq_1',
        idEmpresa: 'emp_cxc',
        idChofer: 'drv_1',
        idJornada: 'jor_1',
        vehicleId: 'AA1111',
        origin: 'San Antonio',
        destination: 'Santiago',
        client: 'Cliente Demo',
        mandante: 'Cliente Demo',
        cargoType: 'Carga General',
        billingType: TripModel.billingTypeOs,
        comments: '',
        value: 250000,
        startDate: DateTime(2026, 11, 15, 8, 0),
        status: 'Facturada',
        liquidacionId: 'LIQ-1',
      );
      await db.collection('viajes').doc(trip.id).set(trip.toMap());

      // Cerrar 2026-11 -> debe lanzar PeriodoContableCerradoException
      await cxcRepo.cerrarPeriodoContable(
        idEmpresa: 'emp_cxc',
        periodo: '2026-11',
        cerradoPor: 'adm_cxc',
      );
      await expectLater(
        () => cxcRepo.persistirReliquidacionViaje(
          updatedTrip: trip.copyWith(status: 'Finalizado', clearLiquidacionId: true),
          idEmpresa: 'emp_cxc',
          adminUid: 'adm_cxc',
        ),
        throwsA(isA<PeriodoContableCerradoException>()),
      );

      // Viaje en mes abierto 2026-12 -> persiste atómicamente con auditoría
      final openTrip = trip.copyWith(
        id: 'trip_reliq_2',
        startDate: DateTime(2026, 12, 10, 8, 0),
      );
      await db.collection('viajes').doc(openTrip.id).set(openTrip.toMap());

      await cxcRepo.persistirReliquidacionViaje(
        updatedTrip: openTrip.copyWith(
          status: 'Finalizado',
          clearLiquidacionId: true,
          historialLiquidaciones: const [
            {'liquidacionId': 'LIQ-1', 'estado': 'REVERSADA_NC', 'folioNc': 'NC-500'},
          ],
        ),
        idEmpresa: 'emp_cxc',
        adminUid: 'adm_cxc',
      );

      final updatedSnap = await db.collection('viajes').doc(openTrip.id).get();
      expect(updatedSnap.data()!['status'], 'Finalizado');
      expect(updatedSnap.data()!['liquidacionId'], isNull);

      final auditSnap = await db
          .collection('auditoria')
          .where('idEmpresa', isEqualTo: 'emp_cxc')
          .where('accion', isEqualTo: 'RELIQUIDACION_VIAJE_CXC')
          .get();
      expect(auditSnap.docs, hasLength(1));
    });

    test('registrarMovimiento soporta y valida liquidacionId perteneciente a la misma empresa', () async {
      final db = FakeFirebaseFirestore();
      final cxcRepo = CuentaCorrienteRepository(db: db);

      await db.collection('liquidaciones').doc('LIQ-EMP-A').set({
        'idEmpresa': 'emp_a',
        'estado': 'facturada',
      });
      await db.collection('liquidaciones').doc('LIQ-EMP-B').set({
        'idEmpresa': 'emp_b',
        'estado': 'facturada',
      });

      final movOk = MovimientoCuentaCorriente(
        id: 'mov_ok',
        idEmpresa: 'emp_a',
        clienteId: 'cli_1',
        clienteNombre: 'Cliente A',
        tipoMovimiento: TipoMovimientoCuentaCorriente.facturaEmitida,
        folioDte: '1234',
        liquidacionId: 'LIQ-EMP-A',
        montoNeto: 100000,
        montoIva: 19000,
        montoTotal: 119000,
        fechaDocumento: DateTime(2026, 12, 15),
        periodoContable: '2026-12',
        creadoPor: 'adm_a',
        creadoAt: DateTime(2026, 12, 15),
      );

      await cxcRepo.registrarMovimiento(movOk);
      final saved = await db.collection('movimientos_cuenta_corriente').doc('mov_ok').get();
      expect(saved.data()!['liquidacionId'], 'LIQ-EMP-A');

      // Liquidación de otra empresa debe ser rechazada
      final movCross = movOk.copyWith(id: 'mov_cross', liquidacionId: 'LIQ-EMP-B');
      await expectLater(
        () => cxcRepo.registrarMovimiento(movCross),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('Bloque 3C.4 — Verificación estática de reglas, Storage, Functions e índices', () {
    test('firestore.rules, storage.rules, functions y firestore.indexes.json cumplen contratos Bloque 3C', () {
      final rules = File('firestore.rules').readAsStringSync();
      expect(rules, contains('function isCompanySubscriptionActive(emp)'));
      expect(rules, contains('function validCupoBloqueadoTimestamp(r, d)'));
      expect(rules, contains('function validAdminImmutableTripUpdate(r, d, changed)'));
      expect(rules, contains('match /antifraud_signals/{docId}'));
      expect(rules, contains('allow delete: if isSuperAdmin();'));
      // Gate 0C-2: ventana legacy VEH-* cerrada (requireStrict = true en viajes y jornadas)
      expect(
        rules,
        contains("isAllowedOperationalVehicle(emp, d.get('vehicleDocId', ''), d.get('vehicleId', ''), true)"),
      );
      expect(
        rules,
        contains("isAllowedOperationalVehicle(emp, d.get('vehicleDocId', ''), d.get('patenteCamion', ''), true)"),
      );

      final storage = File('storage.rules').readAsStringSync();
      expect(storage, contains('match /empresas/{empresaId}/usuarios/{uid}/{allPaths=**}'));
      expect(storage, contains('request.auth.uid == uid'));
      expect(storage, contains('allow update, delete: if isCompanyAdmin(empresaId) || isSuperAdmin();'));

      final fnSrc = File('functions/src/index.ts').readAsStringSync();
      expect(fnSrc, contains('function isActiveTenantUser('));
      expect(fnSrc, contains('estadoLaboral === "desvinculado"'));

      final indexes = jsonDecode(File('firestore.indexes.json').readAsStringSync()) as Map<String, dynamic>;
      expect((indexes['indexes'] as List).length, 24);
    });
  });
}

