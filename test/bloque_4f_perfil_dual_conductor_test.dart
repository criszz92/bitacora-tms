import 'dart:convert';
import 'dart:io';

import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/core/utils/chilean_financial_calculator.dart';
import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/services/cierre_mensual_service.dart';
import 'package:bitacora/features/admin/domain/services/dispatch_availability_service.dart';
import 'package:bitacora/features/admin/domain/services/fleet_quota_service.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/admin/presentation/widgets/conductores_view.dart';
import 'package:bitacora/features/auth/domain/models/company_model.dart';
import 'package:bitacora/features/auth/domain/models/invitation_model.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/features/driver/presentation/screens/cabin_admin_quick_modules.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/domain/services/fuzzy_search_service.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const empId = 'emp-bloque4f';

  setUpAll(() async {
    await initializeDateFormatting('es_CL', null);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 1. MODELO UserModel: EJE AUTORIZACIÓN (rol) vs EJE OPERATIVO (esConductorActivo)
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4F.1 — UserModel.isOperationalDriver e insignias diferenciadas', () {
    test('Separa estrictamente autorización (rol) de capacidad operativa (esConductorActivo)', () {
      final choferActivo = UserModel(
        uid: 'ch_1',
        idEmpresa: empId,
        email: 'ch1@heirlog.cl',
        nombre: 'Pedro Chofer',
        rol: 'CHOFER',
        activo: true,
        estadoLaboral: 'activo',
      );
      final choferInactivo = choferActivo.copyWith(uid: 'ch_2', activo: false, estadoLaboral: 'desvinculado');
      final choferForjado = UserModel.fromMap({
        'idEmpresa': empId,
        'email': 'forjado@heirlog.cl',
        'nombre': 'Chofer Forjado',
        'rol': 'CHOFER',
        'activo': true,
        'estadoLaboral': 'activo',
        'esConductorActivo': true,
      }, 'ch_forjado');

      final adminSoloGestion = UserModel(
        uid: 'adm_1',
        idEmpresa: empId,
        email: 'adm1@heirlog.cl',
        nombre: 'María Admin',
        rol: 'ADMIN',
        activo: true,
        estadoLaboral: 'activo',
      );
      final adminConductor = adminSoloGestion.copyWith(
        uid: 'adm_2',
        nombre: 'Carlos Admin Piloto',
        esConductorActivo: true,
      );
      final adminConductorInactivo = adminConductor.copyWith(uid: 'adm_3', activo: false);

      final superSoloGestion = UserModel(
        uid: 'sup_1',
        idEmpresa: empId,
        email: 'sup1@heirlog.cl',
        nombre: 'Cris Super',
        rol: 'SUPER_ADMIN',
        isSuperAdminFlag: true,
        activo: true,
      );
      final superConductor = superSoloGestion.copyWith(esConductorActivo: true);

      // CHOFER
      expect(choferActivo.isOperationalDriver, isTrue);
      expect(choferActivo.isDriverRosterMember, isTrue);
      expect(choferActivo.isAdminRole, isFalse);
      expect(choferActivo.isDualAdminDriver, isFalse);
      expect(choferActivo.operationalRoleBadgeLabel, 'CONDUCTOR');

      expect(choferInactivo.isOperationalDriver, isFalse);
      expect(choferInactivo.isDriverRosterMember, isTrue);

      // esConductorActivo JAMÁS otorga privilegios administrativos a un CHOFER
      expect(choferForjado.isAdminRole, isFalse);
      expect(choferForjado.isSuperAdmin, isFalse);
      expect(choferForjado.isDualAdminDriver, isFalse);
      expect(choferForjado.operationalRoleBadgeLabel, 'CONDUCTOR');

      // ADMIN solo gestión (default aditivo false en docs legacy sin campo)
      final legacyAdmin = UserModel.fromMap({
        'idEmpresa': empId,
        'email': 'legacy@heirlog.cl',
        'nombre': 'Legacy Admin',
        'rol': 'ADMIN',
        'activo': true,
      }, 'adm_legacy');
      expect(legacyAdmin.esConductorActivo, isFalse);
      expect(legacyAdmin.isOperationalDriver, isFalse);
      expect(legacyAdmin.isDriverRosterMember, isFalse);
      expect(legacyAdmin.operationalRoleBadgeLabel, 'ADMIN');

      // ADMIN · CONDUCTOR
      expect(adminConductor.isOperationalDriver, isTrue);
      expect(adminConductor.isDriverRosterMember, isTrue);
      expect(adminConductor.isAdminRole, isTrue);
      expect(adminConductor.isSuperAdmin, isFalse);
      expect(adminConductor.isDualAdminDriver, isTrue);
      expect(adminConductor.operationalRoleBadgeLabel, 'ADMIN · CONDUCTOR');

      // ADMIN inactivo no es operational driver aunque el flag residual viniera true
      expect(adminConductorInactivo.isOperationalDriver, isFalse);

      // SUPER_ADMIN · CONDUCTOR
      expect(superSoloGestion.isOperationalDriver, isFalse);
      expect(superSoloGestion.operationalRoleBadgeLabel, 'SUPER_ADMIN');
      expect(superConductor.isOperationalDriver, isTrue);
      expect(superConductor.isDualAdminDriver, isTrue);
      expect(superConductor.isSuperAdmin, isTrue);
      expect(superConductor.operationalRoleBadgeLabel, 'SUPER_ADMIN · CONDUCTOR');

      // Round-trip toMap / fromMap
      final rt = UserModel.fromMap(adminConductor.toMap(), adminConductor.uid);
      expect(rt.esConductorActivo, isTrue);
      expect(rt.rol, 'ADMIN');
      expect(rt.isOperationalDriver, isTrue);
      expect(rt.operationalRoleBadgeLabel, 'ADMIN · CONDUCTOR');
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 2. CUPO ATÓMICO, BAJA DUAL SEGURA Y JERARQUÍA EN AdminRepository
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4F.2 — Cupo atómico, baja dual segura y jerarquía en AdminRepository', () {
    Future<({FakeFirebaseFirestore db, AdminRepository repo, UserModel admin1, UserModel admin2, UserModel superAdmin, UserModel chofer})>
        seedTenant({int maxChoferes = 2, int choferesCount = 1, int adminsCount = 2}) async {
      final db = FakeFirebaseFirestore();
      await db.collection('empresas').doc(empId).set({
        'nombre': 'Transportes Dual 4F SpA',
        'idAdmin': 'adm_1',
        'creadaEn': '2026-01-01T00:00:00.000Z',
        'activo': true,
        'estadoSuscripcion': 'activa',
        'maxCamiones': 2,
        'camionesActivosCount': 1,
        'maxChoferes': maxChoferes,
        'choferesActivosCount': choferesCount,
        'maxAdmins': 2,
        'adminsActivosCount': adminsCount,
      });

      final superAdmin = UserModel(
        uid: 'sup_1',
        idEmpresa: empId,
        email: 'super@4f.cl',
        nombre: 'Super 4F',
        rol: 'SUPER_ADMIN',
        isSuperAdminFlag: true,
        activo: true,
        estadoLaboral: 'activo',
        esConductorActivo: false,
      );
      final admin1 = UserModel(
        uid: 'adm_1',
        idEmpresa: empId,
        email: 'adm1@4f.cl',
        nombre: 'Admin Uno',
        rol: 'ADMIN',
        activo: true,
        estadoLaboral: 'activo',
        esConductorActivo: false,
      );
      final admin2 = UserModel(
        uid: 'adm_2',
        idEmpresa: empId,
        email: 'adm2@4f.cl',
        nombre: 'Admin Dos',
        rol: 'ADMIN',
        activo: true,
        estadoLaboral: 'activo',
        esConductorActivo: false,
      );
      final chofer = UserModel(
        uid: 'ch_1',
        idEmpresa: empId,
        email: 'ch1@4f.cl',
        nombre: 'Chofer Base',
        rol: 'CHOFER',
        activo: true,
        estadoLaboral: 'activo',
      );

      await db.collection('usuarios').doc(superAdmin.uid).set(superAdmin.toMap()..['isSuperAdmin'] = true);
      await db.collection('usuarios').doc(admin1.uid).set(admin1.toMap());
      await db.collection('usuarios').doc(admin2.uid).set(admin2.toMap());
      await db.collection('usuarios').doc(chofer.uid).set(chofer.toMap());

      final repo = AdminRepository(db: db, cierreService: CierreMensualService(firestore: db));
      return (db: db, repo: repo, admin1: admin1, admin2: admin2, superAdmin: superAdmin, chofer: chofer);
    }

    test('Activar/desactivar esConductorActivo sincroniza choferesActivosCount sin tocar rol ni activo, y bloquea en cupo lleno', () async {
      final ctx = await seedTenant(maxChoferes: 2, choferesCount: 1);

      // 1) Activar admin1 -> choferesActivosCount: 1 -> 2
      final enabled = await ctx.repo.setAdminOperationalDriverStatus(
        idEmpresa: empId,
        targetUid: ctx.admin1.uid,
        enable: true,
        actor: ctx.admin1,
      );
      expect(enabled.esConductorActivo, isTrue);
      expect(enabled.rol, 'ADMIN');
      expect(enabled.activo, isTrue);

      final empAfterEnable = await ctx.db.collection('empresas').doc(empId).get();
      expect(empAfterEnable.data()!['choferesActivosCount'], 2);

      // 2) Cupo lleno (2/2): intentar activar admin2 -> FleetQuotaExceededException
      await expectLater(
        ctx.repo.setAdminOperationalDriverStatus(
          idEmpresa: empId,
          targetUid: ctx.admin2.uid,
          enable: true,
          actor: ctx.admin1,
        ),
        throwsA(isA<FleetQuotaExceededException>()),
      );
      final adm2Snap = await ctx.db.collection('usuarios').doc(ctx.admin2.uid).get();
      expect(adm2Snap.data()!['esConductorActivo'], isFalse);

      // Incluso SUPER_ADMIN bloqueado cuando el cupo del tenant está lleno (2/2)
      await expectLater(
        ctx.repo.setAdminOperationalDriverStatus(
          idEmpresa: empId,
          targetUid: ctx.superAdmin.uid,
          enable: true,
          actor: ctx.superAdmin,
        ),
        throwsA(isA<FleetQuotaExceededException>()),
      );

      // 3) Desactivar admin1 -> choferesActivosCount: 2 -> 1, rol sigue ADMIN y activo sigue true
      final disabled = await ctx.repo.setAdminOperationalDriverStatus(
        idEmpresa: empId,
        targetUid: ctx.admin1.uid,
        enable: false,
        actor: ctx.admin1,
      );
      expect(disabled.esConductorActivo, isFalse);
      expect(disabled.rol, 'ADMIN');
      expect(disabled.activo, isTrue);

      final empAfterDisable = await ctx.db.collection('empresas').doc(empId).get();
      expect(empAfterDisable.data()!['choferesActivosCount'], 1);
      expect(empAfterDisable.data()!['quotaReleaseChoferId'], ctx.admin1.uid);
    });

    test('deactivateAdminAccountSafely en ADMIN dual apaga ambos flags y libera adminsActivosCount + choferesActivosCount en el mismo batch', () async {
      final ctx = await seedTenant(maxChoferes: 2, choferesCount: 1, adminsCount: 2);

      await ctx.repo.setAdminOperationalDriverStatus(
        idEmpresa: empId,
        targetUid: ctx.admin2.uid,
        enable: true,
        actor: ctx.admin1,
      );
      expect((await ctx.db.collection('empresas').doc(empId).get()).data()!['choferesActivosCount'], 2);

      await ctx.repo.deactivateAdminAccountSafely(
        idEmpresa: empId,
        targetAdminUid: ctx.admin2.uid,
        actor: ctx.admin1,
        motivo: 'Fin de funciones',
      );

      final userAfter = (await ctx.db.collection('usuarios').doc(ctx.admin2.uid).get()).data()!;
      expect(userAfter['activo'], isFalse);
      expect(userAfter['estadoLaboral'], 'desvinculado');
      expect(userAfter['esConductorActivo'], isFalse);

      final empAfter = (await ctx.db.collection('empresas').doc(empId).get()).data()!;
      expect(empAfter['adminsActivosCount'], 1);
      expect(empAfter['quotaReleaseAdminId'], ctx.admin2.uid);
      expect(empAfter['choferesActivosCount'], 1);
      expect(empAfter['quotaReleaseChoferId'], ctx.admin2.uid);
    });

    test('Bloqueos de seguridad: CHOFER rechazado y ADMIN jamás puede tocar/desactivar a un SUPER_ADMIN', () async {
      final ctx = await seedTenant(maxChoferes: 3, choferesCount: 1);

      // CHOFER bloqueado en toggle, baja admin y edición de perfil
      await expectLater(
        ctx.repo.setAdminOperationalDriverStatus(
          idEmpresa: empId,
          targetUid: ctx.admin1.uid,
          enable: true,
          actor: ctx.chofer,
        ),
        throwsStateError,
      );
      await expectLater(
        ctx.repo.deactivateAdminAccountSafely(
          idEmpresa: empId,
          targetAdminUid: ctx.admin1.uid,
          actor: ctx.chofer,
        ),
        throwsStateError,
      );
      await expectLater(
        ctx.repo.updateChoferProfile(ctx.chofer.copyWith(nombre: 'Hack'), actor: ctx.chofer),
        throwsStateError,
      );

      // ADMIN bloqueado frente a SUPER_ADMIN en toggle, baja y edición
      await expectLater(
        ctx.repo.setAdminOperationalDriverStatus(
          idEmpresa: empId,
          targetUid: ctx.superAdmin.uid,
          enable: true,
          actor: ctx.admin1,
        ),
        throwsStateError,
      );
      await expectLater(
        ctx.repo.deactivateAdminAccountSafely(
          idEmpresa: empId,
          targetAdminUid: ctx.superAdmin.uid,
          actor: ctx.admin1,
        ),
        throwsStateError,
      );
      await expectLater(
        ctx.repo.updateChoferProfile(
          ctx.superAdmin.copyWith(nombre: 'Super Editado Por Admin'),
          actor: ctx.admin1,
        ),
        throwsStateError,
      );

      // SUPER_ADMIN sí puede habilitarse a sí mismo dentro del cupo
      final superEnabled = await ctx.repo.setAdminOperationalDriverStatus(
        idEmpresa: empId,
        targetUid: ctx.superAdmin.uid,
        enable: true,
        actor: ctx.superAdmin,
      );
      expect(superEnabled.esConductorActivo, isTrue);
      expect(superEnabled.isSuperAdmin, isTrue);
    });

    test('updateChoferProfile en ADMIN · CONDUCTOR guarda campos operativos sin degradar rol ni tocar activo', () async {
      final ctx = await seedTenant(maxChoferes: 3, choferesCount: 1);
      final dualAdmin = await ctx.repo.setAdminOperationalDriverStatus(
        idEmpresa: empId,
        targetUid: ctx.admin1.uid,
        enable: true,
        actor: ctx.admin1,
      );

      // Incluso si el payload pasara rol='CHOFER' o activo=false, el repositorio blinda el perfil dual
      await ctx.repo.updateChoferProfile(
        dualAdmin.copyWith(
          rol: 'CHOFER',
          activo: false,
          esConductorActivo: false,
          licencias: const ['A4', 'A5'],
          patenteAsignada: 'TRCK01',
          montoViaticoLocal: 8500,
          montoViaticoLargo: 14000,
          sueldoBase: 950000,
          tipoComision: 'porcentaje_personalizado',
          porcentajeComisionPersonalizado: 12.5,
        ),
        actor: ctx.admin1,
      );

      final stored = UserModel.fromMap(
        (await ctx.db.collection('usuarios').doc(ctx.admin1.uid).get()).data()!,
        ctx.admin1.uid,
      );
      expect(stored.rol, 'ADMIN');
      expect(stored.activo, isTrue);
      expect(stored.esConductorActivo, isTrue);
      expect(stored.licencias, const ['A4', 'A5']);
      expect(stored.patenteAsignada, 'TRCK01');
      expect(stored.montoViaticoLocal, 8500);
      expect(stored.montoViaticoLargo, 14000);
      expect(stored.sueldoBase, 950000);
      expect(stored.porcentajeComisionPersonalizado, 12.5);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 3. INTEGRACIÓN EN DESPACHO, getChoferesOnce, AdminSessionStore, CUPO Y REMUNERACIONES
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4F.3 — Integración Despacho, CabinQuickDispatch, Remuneraciones y SessionStore', () {
    test('getChoferesOnce, AdminSessionStore, DispatchAvailability, FleetQuota y Remuneraciones incluyen ADMIN · CONDUCTOR y excluyen ADMIN solo gestión', () async {
      final db = FakeFirebaseFirestore();
      await db.collection('usuarios').doc('ch_1').set({
        'idEmpresa': empId,
        'nombre': 'Chofer Titular',
        'email': 'ch1@4f.cl',
        'rol': 'CHOFER',
        'activo': true,
        'estadoLaboral': 'activo',
        'sueldoBase': 600000.0,
      });
      await db.collection('usuarios').doc('adm_dual').set({
        'idEmpresa': empId,
        'nombre': 'Admin Piloto',
        'email': 'dual@4f.cl',
        'rol': 'ADMIN',
        'activo': true,
        'estadoLaboral': 'activo',
        'esConductorActivo': true,
        'sueldoBase': 800000.0,
      });
      await db.collection('usuarios').doc('adm_oficina').set({
        'idEmpresa': empId,
        'nombre': 'Admin Oficina',
        'email': 'oficina@4f.cl',
        'rol': 'ADMIN',
        'activo': true,
        'estadoLaboral': 'activo',
        'esConductorActivo': false,
        'sueldoBase': 1500000.0,
      });

      final repo = AdminRepository(db: db, cierreService: CierreMensualService(firestore: db));

      // 1) getChoferesOnce (usado por CabinQuickDispatchScreen y selectores bajo demanda)
      final roster = await repo.getChoferesOnce(empId);
      expect(roster.map((u) => u.uid).toSet(), {'ch_1', 'adm_dual'});

      // 2) AdminSessionStore sirve tanto choferes como admins desde la misma consulta en caché
      final store = AdminSessionStore(
        idEmpresa: empId,
        repo: repo,
        fuzzySearchService: FuzzySearchService(),
      );
      addTearDown(store.dispose);

      final storeDrivers = await store.watchChoferesSession().first;
      final storeAdmins = await store.watchCompanyAdminsSession().first;
      expect(storeDrivers.map((u) => u.uid).toSet(), {'ch_1', 'adm_dual'});
      expect(storeAdmins.map((u) => u.uid).toSet(), {'adm_dual', 'adm_oficina'});

      // 3) DispatchAvailabilityService y FleetQuotaService
      final allUsers = await repo.getCompanyUsersOnce(empId);
      final admDual = allUsers.firstWhere((u) => u.uid == 'adm_dual');
      final admOficina = allUsers.firstWhere((u) => u.uid == 'adm_oficina');

      expect(DispatchAvailabilityService.isDriverLaborallyActive(admDual), isTrue);
      expect(DispatchAvailabilityService.isDriverLaborallyActive(admOficina), isFalse);
      final quotaStatus = FleetQuotaService.evaluate(
        company: null,
        vehicles: const <VehicleModel>[],
        drivers: allUsers,
      );
      expect(quotaStatus.activeDriversCount, 2);

      // 4) Remuneraciones (ChileanFinancialCalculator) contempla costo laboral de adm_dual e ignora adm_oficina
      final config = CompanyConfigModel(idEmpresa: empId, porcentajeComision: 10.0);
      final summaryWithAll = ChileanFinancialCalculator.calculateCompanySummary(
        monthlyTrips: const <TripModel>[],
        directExpenses: const <ExpenseModel>[],
        allDrivers: allUsers,
        config: config,
      );
      final summaryOnlyRoster = ChileanFinancialCalculator.calculateCompanySummary(
        monthlyTrips: const <TripModel>[],
        directExpenses: const <ExpenseModel>[],
        allDrivers: roster,
        config: config,
      );
      expect(summaryWithAll['costosPersonal'], greaterThan(0));
      expect(summaryWithAll['costosPersonal'], closeTo(summaryOnlyRoster['costosPersonal']!, 0.01));
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 4. WIDGETS: ConductoresView (Insignias, Toggle atómico, Jerarquía) + CabinQuickDispatchScreen
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4F.4 — UI ConductoresView y CabinQuickDispatchScreen', () {
    testWidgets('ConductoresView muestra insignias inequívocas, protege SUPER_ADMIN frente a ADMIN y oculta desactivación de cuenta admin en edición', (tester) async {
      tester.view.physicalSize = const Size(1440, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final db = FakeFirebaseFirestore();
      await db.collection('empresas').doc(empId).set({
        'nombre': 'Transportes Dual SpA',
        'idAdmin': 'adm_actor',
        'creadaEn': '2026-01-01T00:00:00.000Z',
        'activo': true,
        'estadoSuscripcion': 'activa',
        'maxCamiones': 3,
        'maxChoferes': 5,
        'choferesActivosCount': 3,
      });

      final actorAdmin = UserModel(
        uid: 'adm_actor',
        idEmpresa: empId,
        email: 'adm@4f.cl',
        nombre: 'Admin Operador',
        rol: 'ADMIN',
        activo: true,
        estadoLaboral: 'activo',
        esConductorActivo: true,
      );
      final adminOficina = UserModel(
        uid: 'adm_oficina',
        idEmpresa: empId,
        email: 'oficina@4f.cl',
        nombre: 'Admin Oficina',
        rol: 'ADMIN',
        activo: true,
        estadoLaboral: 'activo',
        esConductorActivo: false,
      );
      final superDual = UserModel(
        uid: 'sup_dual',
        idEmpresa: empId,
        email: 'super@4f.cl',
        nombre: 'Super Piloto',
        rol: 'SUPER_ADMIN',
        isSuperAdminFlag: true,
        activo: true,
        estadoLaboral: 'activo',
        esConductorActivo: true,
      );
      final choferBase = UserModel(
        uid: 'ch_base',
        idEmpresa: empId,
        email: 'ch@4f.cl',
        nombre: 'Juan Conductor',
        rol: 'CHOFER',
        activo: true,
        estadoLaboral: 'activo',
      );

      await db.collection('usuarios').doc(actorAdmin.uid).set(actorAdmin.toMap());
      await db.collection('usuarios').doc(adminOficina.uid).set(adminOficina.toMap());
      await db.collection('usuarios').doc(superDual.uid).set(superDual.toMap()..['isSuperAdmin'] = true);
      await db.collection('usuarios').doc(choferBase.uid).set(choferBase.toMap());

      final company = CompanyModel(
        id: empId,
        nombre: 'Transportes Dual SpA',
        idAdmin: actorAdmin.uid,
        creadaEn: DateTime(2026, 1, 1),
        maxCamiones: 3,
        maxChoferes: 5,
        choferesActivosCount: 3,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            adminFirestoreProvider.overrideWithValue(db),
            cierreMensualServiceProvider.overrideWithValue(CierreMensualService(firestore: db)),
            currentUserProfileProvider.overrideWith((ref) => Stream.value(actorAdmin)),
            currentCompanyProvider.overrideWith((ref) => Stream.value(company)),
            choferesProvider.overrideWith((ref) => Stream.value([choferBase, actorAdmin, superDual])),
            companyAdminsProvider.overrideWith((ref) => Stream.value([actorAdmin, adminOficina, superDual])),
            companyConfigProvider.overrideWith((ref) => Stream.value(CompanyConfigModel(idEmpresa: empId))),
            adminVehiclesProvider.overrideWith((ref) => Stream.value(const <VehicleModel>[])),
            companyInvitationsProvider.overrideWith((ref) => Stream.value(const <InvitationModel>[])),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const Scaffold(body: ConductoresView()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Panel de Perfil Dual visible y con insignias diferenciadas
      expect(find.byKey(const Key('admin_dual_driver_panel')), findsOneWidget);
      expect(find.text('CONDUCTOR'), findsAtLeastNWidgets(1));
      expect(find.text('ADMIN · CONDUCTOR'), findsAtLeastNWidgets(1));
      expect(find.text('SUPER_ADMIN · CONDUCTOR'), findsAtLeastNWidgets(1));

      // 2) Switch de SUPER_ADMIN deshabilitado para un actor ADMIN
      final superSwitch = tester.widget<Switch>(find.byKey(const Key('toggle_admin_driver_sup_dual')));
      expect(superSwitch.onChanged, isNull);

      // 3) Switch de ADMIN oficina habilitado -> activar consume +1 cupo en Firestore
      final officeSwitchFinder = find.byKey(const Key('toggle_admin_driver_adm_oficina'));
      expect(tester.widget<Switch>(officeSwitchFinder).onChanged, isNotNull);
      await tester.tap(officeSwitchFinder);
      await tester.pumpAndSettle();

      final officeAfter = (await db.collection('usuarios').doc('adm_oficina').get()).data()!;
      expect(officeAfter['esConductorActivo'], isTrue);
      expect(officeAfter['rol'], 'ADMIN');
      expect((await db.collection('empresas').doc(empId).get()).data()!['choferesActivosCount'], 4);

      // 4) Abrir ficha del SUPER_ADMIN · CONDUCTOR como ADMIN -> banner dual visible, sin switch desactivar cuenta, botón guardar bloqueado
      await tester.tap(find.text('Super Piloto').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dual_admin_edit_banner')), findsOneWidget);
      expect(find.byKey(const Key('driver_active_account_switch')), findsNothing);
      final editScrollable = find.descendant(
        of: find.byType(Form),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.byKey(const Key('driver_edit_save_btn')),
        300,
        scrollable: editScrollable.first,
      );
      final saveBtnLocked = tester.widget<ElevatedButton>(find.byKey(const Key('driver_edit_save_btn')));
      expect(saveBtnLocked.onPressed, isNull);
      expect(find.text('Solo SUPER_ADMIN puede editar'), findsOneWidget);

      // 5) Abrir ficha de ADMIN · CONDUCTOR propio -> banner dual visible, sin switch desactivar cuenta, botón guardar activo
      await tester.tap(find.text('Admin Operador').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dual_admin_edit_banner')), findsOneWidget);
      expect(find.byKey(const Key('driver_active_account_switch')), findsNothing);
      final editScrollable2 = find.descendant(
        of: find.byType(Form),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.byKey(const Key('driver_edit_save_btn')),
        300,
        scrollable: editScrollable2.first,
      );
      final saveBtnEnabled = tester.widget<ElevatedButton>(find.byKey(const Key('driver_edit_save_btn')));
      expect(saveBtnEnabled.onPressed, isNotNull);
    });

    testWidgets('CabinQuickDispatchScreen lista a ADMIN · CONDUCTOR en el selector de Conductor y excluye a ADMIN solo gestión', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final db = FakeFirebaseFirestore();
      final adminActor = UserModel(
        uid: 'adm_piloto',
        idEmpresa: empId,
        email: 'piloto@4f.cl',
        nombre: 'Admin Piloto',
        rol: 'ADMIN',
        activo: true,
        estadoLaboral: 'activo',
        esConductorActivo: true,
      );

      await db.collection('usuarios').doc('adm_piloto').set(adminActor.toMap());
      await db.collection('usuarios').doc('adm_oficina').set({
        'idEmpresa': empId,
        'nombre': 'Admin Oficina Exclusiva',
        'email': 'oficina@4f.cl',
        'rol': 'ADMIN',
        'activo': true,
        'estadoLaboral': 'activo',
        'esConductorActivo': false,
      });
      await db.collection('usuarios').doc('ch_1').set({
        'idEmpresa': empId,
        'nombre': 'Chofer Regular',
        'email': 'ch1@4f.cl',
        'rol': 'CHOFER',
        'activo': true,
        'estadoLaboral': 'activo',
      });
      await db.collection('vehiculos').doc('${empId}_TRCK44').set({
        'idEmpresa': empId,
        'patente': 'TRCK44',
        'tipoUnidad': 'tractocamion',
        'estadoOperativo': 'disponible',
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            adminFirestoreProvider.overrideWithValue(db),
            cierreMensualServiceProvider.overrideWithValue(CierreMensualService(firestore: db)),
            currentUserProfileProvider.overrideWith((ref) => Stream.value(adminActor)),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const CabinQuickDispatchScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Abrir dropdown de Conductor
      final conductorDropdown = find.byKey(const Key('cabin_quick_dispatch_driver_dropdown'));
      if (conductorDropdown.evaluate().isNotEmpty) {
        await tester.ensureVisible(conductorDropdown);
        await tester.tap(conductorDropdown);
      } else {
        final fallbackDropdown = find.text('Conductor *');
        await tester.ensureVisible(fallbackDropdown);
        await tester.tap(fallbackDropdown);
      }
      await tester.pumpAndSettle();

      expect(find.textContaining('Admin Piloto · ADMIN · CONDUCTOR'), findsAtLeastNWidgets(1));
      expect(find.textContaining('Chofer Regular'), findsAtLeastNWidgets(1));
      expect(find.textContaining('Admin Oficina Exclusiva'), findsNothing);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 5. GUARDAS ESTÁTICAS: 24 ÍNDICES EXACTOS Y SEPARACIÓN DE ROLES EN firestore.rules
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4F.5 — Guardas estáticas de índices y reglas Firestore', () {
    test('firestore.indexes.json conserva exactamente 24 índices compuestos (0 índices nuevos)', () {
      final raw = File('firestore.indexes.json').readAsStringSync();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final indexes = decoded['indexes'] as List<dynamic>;
      expect(indexes.length, 24);
    });

    test('firestore.rules mantiene isAdmin/isSuperAdmin desacoplados de esConductorActivo y requireStrict = true', () {
      final rules = File('firestore.rules').readAsStringSync();
      expect(rules, contains('function isOperationalDriverDoc(data)'));
      expect(rules, contains('function isTargetSuperAdminDoc(data)'));
      expect(rules, contains('function canSuperAdminUpdateUserFields(r, d)'));
      expect(rules, contains('!isTargetSuperAdminDoc(r)'));
      // requireStrict=true intacto para viajes/jornadas y cero llamadas con requireStrict=false
      expect(
        rules,
        contains("isAllowedOperationalVehicle(emp, d.get('vehicleDocId', ''), d.get('vehicleId', ''), true)"),
      );
      expect(
        rules,
        contains("isAllowedOperationalVehicle(emp, d.get('vehicleDocId', ''), d.get('patenteCamion', ''), true)"),
      );
      expect(
        RegExp(r'isAllowedOperationalVehicle\([^\n]*,\s*false\)').hasMatch(rules),
        isFalse,
      );
    });
  });
}

