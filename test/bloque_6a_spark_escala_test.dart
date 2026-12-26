import 'dart:convert';
import 'dart:io';

import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/data/repositories/mantenimiento_repository.dart';
import 'package:bitacora/features/admin/domain/models/client_tariff_model.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/models/mantenimiento_model.dart';
import 'package:bitacora/features/admin/domain/models/tenant_catalog_bundle.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/admin/presentation/widgets/config_admin_view.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Bloque 6A — TenantCatalogBundle (meta/catalogos, tamaño seguro y aislamiento)', () {
    test('Serializa, deserializa, filtra cross-tenant y degrada clientesPacked si excede maxBytes', () {
      const empA = 'emp_bundle_a';
      final vA = VehicleModel(
        id: '${empA}_AA1122',
        idEmpresa: empA,
        patente: 'AA1122',
        tipoUnidad: 'tractocamion',
        currentOdometer: 120000,
      );
      final vForeign = VehicleModel(
        id: 'emp_b_BB3344',
        idEmpresa: 'emp_b',
        patente: 'BB3344',
        tipoUnidad: 'tractocamion',
      );
      final uA = UserModel(
        uid: 'drv_a1',
        idEmpresa: empA,
        email: 'drv@a.cl',
        nombre: 'Chofer Uno',
        rol: 'CHOFER',
        activo: true,
      );
      final cA = ClientTariffModel(
        id: 'cli_a1',
        idEmpresa: empA,
        razonSocial: 'Mandante Alfa',
        rut: '77.123.456-7',
      );
      final cfgA = CompanyConfigModel(
        idEmpresa: empA,
        emisorRazonSocial: 'Transportes Alfa SpA',
        emisorRut: '76.111.222-3',
      );

      final bundle = TenantCatalogBundle(
        idEmpresa: empA,
        updatedAt: DateTime(2026, 12, 1),
        updatedBy: 'adm_a',
        vehiculos: [vA, vForeign],
        usuarios: [uA],
        clientes: [cA],
        config: cfgA,
      );

      final map = bundle.toSafeFirestoreMap();
      expect(map, isNotNull);
      expect(map!['vehiculosCount'], 1); // vForeign filtrado por idEmpresa

      final parsed = TenantCatalogBundle.tryFromMap(map, expectedIdEmpresa: empA);
      expect(parsed, isNotNull);
      expect(parsed!.vehiculos.map((v) => v.patente), ['AA1122']);
      expect(parsed.usuarios.map((u) => u.uid), ['drv_a1']);
      expect(parsed.clientes.map((c) => c.id), ['cli_a1']);
      expect(parsed.config?.emisorRazonSocial, 'Transportes Alfa SpA');
      expect(parsed.clientesPacked, isTrue);

      // Rechazo estricto cross-tenant
      expect(TenantCatalogBundle.tryFromMap(map, expectedIdEmpresa: 'emp_b'), isNull);

      // Candado de tamaño seguro: si clientes hace exceder el límite, degrada a clientesPacked: false
      final fullBytes = TenantCatalogBundle.estimatePayloadBytes(map);
      final compactMap = bundle.toSafeFirestoreMap(maxBytesOverride: fullBytes - 10);
      expect(compactMap, isNotNull);
      expect(compactMap!['clientesPacked'], isFalse);
      expect((compactMap['clientes'] as List), isEmpty);
    });
  });

  group('Bloque 6A — AdminSessionStore (1 lectura con meta/catalogos vs fallback legacy)', () {
    test('Hidrata vehiculos, usuarios, clientes y config en 1 sola lectura .get() usando meta/catalogos', () async {
      final db = FakeFirebaseFirestore();
      final repo = AdminRepository(db: db);
      const emp = 'emp_6a_hit';

      await db.collection('vehiculos').doc('${emp}_TR0001').set(
            VehicleModel(
              id: '${emp}_TR0001',
              idEmpresa: emp,
              patente: 'TR0001',
              tipoUnidad: 'tractocamion',
            ).toMap(),
          );
      await db.collection('usuarios').doc('drv_hit_1').set(
            UserModel(
              uid: 'drv_hit_1',
              idEmpresa: emp,
              email: 'd1@hit.cl',
              nombre: 'Chofer Hit',
              rol: 'CHOFER',
              activo: true,
            ).toMap(),
          );
      await db.collection('usuarios').doc('adm_hit_1').set(
            UserModel(
              uid: 'adm_hit_1',
              idEmpresa: emp,
              email: 'a1@hit.cl',
              nombre: 'Admin Hit',
              rol: 'ADMIN',
              activo: true,
            ).toMap(),
          );
      await db.collection('clientes').doc('cli_hit_1').set(
            ClientTariffModel(
              id: 'cli_hit_1',
              idEmpresa: emp,
              razonSocial: 'Cliente Hit SpA',
            ).toMap(),
          );
      await db.collection('configuraciones_empresa').doc(emp).set(
            CompanyConfigModel(
              idEmpresa: emp,
              emisorRazonSocial: 'Empresa Hit SpA',
            ).toMap(),
          );

      // Construir paquete compacto empresas/{emp}/meta/catalogos
      final built = await repo.rebuildAndSaveCatalogBundle(
        idEmpresa: emp,
        updatedBy: 'adm_hit_1',
      );
      expect(built, isNotNull);

      final store = AdminSessionStore(idEmpresa: emp, repo: repo);
      addTearDown(store.dispose);

      // Abrir los 5 streams de catálogos del Panel Web en paralelo
      final results = await Future.wait<dynamic>([
        store.watchVehiclesSession().first,
        store.watchChoferesSession().first,
        store.watchCompanyAdminsSession().first,
        store.watchClientsSession().first,
        store.watchCompanyConfigSession().first,
      ]);

      expect((results[0] as List<VehicleModel>).map((v) => v.patente), ['TR0001']);
      expect((results[1] as List<UserModel>).map((u) => u.uid), ['drv_hit_1']);
      expect((results[2] as List<UserModel>).map((u) => u.uid), ['adm_hit_1']);
      expect((results[3] as List<ClientTariffModel>).map((c) => c.id), ['cli_hit_1']);
      expect((results[4] as CompanyConfigModel?)?.emisorRazonSocial, 'Empresa Hit SpA');

      // 4 colecciones consolidadas en EXACTAMENTE 1 lectura Firestore!
      expect(store.catalogBundleReadAttempts, 1);
      expect(store.catalogBundleHits, 1);
      expect(store.catalogBundleFallbacks, 0);
      expect(store.totalGetQueriesExecuted, 1);
    });

    test('Fallback transparente a colecciones canónicas si meta/catalogos aún no existe', () async {
      final db = FakeFirebaseFirestore();
      final repo = AdminRepository(db: db);
      const emp = 'emp_6a_legacy';

      await db.collection('vehiculos').doc('${emp}_LG0001').set(
            VehicleModel(
              id: '${emp}_LG0001',
              idEmpresa: emp,
              patente: 'LG0001',
              tipoUnidad: 'tractocamion',
            ).toMap(),
          );
      await db.collection('usuarios').doc('drv_leg_1').set(
            UserModel(
              uid: 'drv_leg_1',
              idEmpresa: emp,
              email: 'd@leg.cl',
              nombre: 'Chofer Legacy',
              rol: 'CHOFER',
              activo: true,
            ).toMap(),
          );
      await db.collection('clientes').doc('cli_leg_1').set(
            ClientTariffModel(
              id: 'cli_leg_1',
              idEmpresa: emp,
              razonSocial: 'Cliente Legacy',
            ).toMap(),
          );

      final store = AdminSessionStore(idEmpresa: emp, repo: repo);
      addTearDown(store.dispose);

      final vehicles = await store.watchVehiclesSession().first;
      final choferes = await store.watchChoferesSession().first;
      final clients = await store.watchClientsSession().first;

      expect(vehicles.map((v) => v.patente), ['LG0001']);
      expect(choferes.map((u) => u.uid), ['drv_leg_1']);
      expect(clients.map((c) => c.id), ['cli_leg_1']);

      // Intentó meta/catalogos 1 sola vez y cayó limpio a las colecciones sin reintentar en cada slice
      expect(store.catalogBundleReadAttempts, 1);
      expect(store.catalogBundleHits, 0);
      expect(store.catalogBundleFallbacks, 1);
    });
  });

  group('Bloque 6A — AdminCacheSyncBus aislamiento estricto (0 wildcards *)', () {
    test('AdminCacheSyncBus.notify rechaza wildcard * y aísla invalidaciones entre tenants', () async {
      expect(
        () => AdminCacheSyncBus.notify(
          idEmpresa: '*',
          topics: const {AdminCacheTopic.viaticos},
        ),
        throwsArgumentError,
      );

      final db = FakeFirebaseFirestore();
      final repo = AdminRepository(db: db);

      expect(
        () => repo.deleteViatico('v1', idEmpresa: '*'),
        throwsArgumentError,
      );
      expect(
        () => repo.softDeleteCotizacion('c1', idEmpresa: ''),
        throwsArgumentError,
      );
      expect(
        () => repo.deleteVehicle('veh1', idEmpresa: '*'),
        throwsArgumentError,
      );

      // Invalidación dirigida a emp_a jamás dispara recarga en storeB (emp_b)
      await db.collection('viaticos').doc('viat_a').set({
        'idEmpresa': 'emp_a',
        'idChofer': 'drv_a',
        'estado': 'pendiente',
        'fechaInicio': DateTime(2026, 11, 1).toIso8601String(),
        'fechaFin': DateTime(2026, 11, 5).toIso8601String(),
        'creadoEn': DateTime(2026, 11, 6).toIso8601String(),
      });
      await db.collection('viaticos').doc('viat_b').set({
        'idEmpresa': 'emp_b',
        'idChofer': 'drv_b',
        'estado': 'pendiente',
        'fechaInicio': DateTime(2026, 11, 1).toIso8601String(),
        'fechaFin': DateTime(2026, 11, 5).toIso8601String(),
        'creadoEn': DateTime(2026, 11, 6).toIso8601String(),
      });

      final storeA = AdminSessionStore(idEmpresa: 'emp_a', repo: repo);
      final storeB = AdminSessionStore(idEmpresa: 'emp_b', repo: repo);
      addTearDown(storeA.dispose);
      addTearDown(storeB.dispose);

      final subA = storeA.watchViaticos().listen((_) {});
      final subB = storeB.watchViaticos().listen((_) {});
      addTearDown(subA.cancel);
      addTearDown(subB.cancel);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final readsBBefore = storeB.totalGetQueriesExecuted;
      await repo.deleteViatico('viat_a', idEmpresa: 'emp_a');
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // storeB no ejecutó ni una sola lectura por la eliminación en emp_a
      expect(storeB.totalGetQueriesExecuted, readsBBefore);
      expect(storeB.cachedSessionViaticos.map((v) => v.id), ['viat_b']);
      expect(storeA.cachedSessionViaticos, isEmpty);
    });
  });

  group('Bloque 6A — Filtro anual en MantenimientoRepository (0 índices compuestos)', () {
    test('fetchMantenimientos filtra por anioIntervencion sin índice compuesto y AdminSessionStore cachea por año', () async {
      final db = FakeFirebaseFirestore();
      final repo = MantenimientoRepository(db: db);
      final adminRepo = AdminRepository(db: db);
      const emp = 'emp_mant_yr';

      final v = VehicleModel(
        id: '${emp}_TR8888',
        idEmpresa: emp,
        patente: 'TR8888',
        tipoUnidad: 'tractocamion',
      );
      await db.collection('vehiculos').doc(v.id).set(v.toMap());

      for (final yr in [2024, 2025, 2026]) {
        await repo.crearOrdenTrabajo(
          ot: MantenimientoModel(
            id: 'OT_$yr',
            idEmpresa: emp,
            vehicleId: v.patente,
            vehicleDocId: v.id,
            tipoIntervencion: TipoIntervencionMantenimiento.preventiva,
            estadoOt: EstadoOrdenTrabajo.pendiente,
            descripcion: 'Servicio año $yr',
            costoTotal: 100000,
            fechaIntervencion: DateTime(yr, 6, 15),
            creadoPor: 'adm_1',
            creadoAt: DateTime(yr, 6, 15),
          ),
          vehicle: v,
          adminUid: 'adm_1',
        );
      }

      final all = await repo.fetchMantenimientos(idEmpresa: emp);
      expect(all.length, 3);

      final only2025 = await repo.fetchMantenimientos(idEmpresa: emp, year: 2025);
      expect(only2025.map((m) => m.id), ['OT_2025']);

      final only2026 = await repo.fetchMantenimientos(idEmpresa: emp, year: 2026);
      expect(only2026.map((m) => m.id), ['OT_2026']);

      final store = AdminSessionStore(idEmpresa: emp, repo: adminRepo);
      addTearDown(store.dispose);
      store.cacheMantenimientos(only2025, year: 2025);
      store.cacheMantenimientos(only2026, year: 2026);
      expect(store.getCachedMantenimientos(year: 2025)?.map((m) => m.id), ['OT_2025']);
      expect(store.getCachedMantenimientos(year: 2026)?.map((m) => m.id), ['OT_2026']);
      expect(store.getCachedMantenimientos(year: 2024), isNull);
    });
  });

  group('Bloque 6A — Switch bloquearDespachoEnTaller en ConfigAdminView', () {
    testWidgets('Expone interruptor bloquearDespachoEnTaller con valor default true', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final fakeDb = FakeFirebaseFirestore();
      final admin = UserModel(
        uid: 'adm_cfg',
        idEmpresa: 'emp_cfg',
        email: 'adm@cfg.cl',
        nombre: 'Admin Config',
        rol: 'ADMIN',
        activo: true,
      );
      final cfg = CompanyConfigModel(idEmpresa: 'emp_cfg');

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            adminFirestoreProvider.overrideWithValue(fakeDb),
            currentUserProfileProvider.overrideWith((ref) => Stream.value(admin)),
            companyConfigProvider.overrideWith((ref) => Stream.value(cfg)),
            adminVehiclesProvider.overrideWith((ref) => Stream.value(const <VehicleModel>[])),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const Scaffold(body: ConfigAdminView()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final swFinder = find.byKey(const Key('switch_bloquear_despacho_taller'));
      final scrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(swFinder, 250, scrollable: scrollable);
      expect(swFinder, findsOneWidget);

      final tile = tester.widget<SwitchListTile>(swFinder);
      expect(tile.value, isTrue);

      await tester.tap(swFinder);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(swFinder).value, isFalse);
    });
  });

  group('Bloque 6A — Guardas estáticas Spark Escala (0 wildcards, poda watch*, 24 índices)', () {
    test('0 wildcards idEmpresa:*, poda de watch* muertos, 24 índices exactos y meta/catalogos en rules', () {
      final adminRepoSrc = File('lib/features/admin/data/repositories/admin_repository.dart')
          .readAsStringSync();
      // Cero llamadas notify con idEmpresa: '*'
      expect(
        RegExp(r"idEmpresa\s*:\s*'\*'").hasMatch(adminRepoSrc),
        isFalse,
        reason: 'No debe quedar ninguna llamada AdminCacheSyncBus.notify con idEmpresa wildcard "*"',
      );

      // Solo watchVehicles permanece con .snapshots() en AdminRepository (reservado para Despacho/Torre)
      final watchMatches = RegExp(r'\bStream<[\w<>,?\s]+>\s+(watch\w+)\s*\(')
          .allMatches(adminRepoSrc)
          .map((m) => m.group(1))
          .toList();
      expect(watchMatches, ['watchVehicles']);

      // InfraestructuraRepository ya no expone watchPuntos ni llamadas .snapshots()
      final infraSrc = File('lib/features/admin/data/repositories/infraestructura_repository.dart')
          .readAsStringSync();
      final infraCodeOnly = infraSrc
          .split('\n')
          .where((l) => !l.trimLeft().startsWith('//'))
          .join('\n');
      expect(infraCodeOnly, isNot(contains('.snapshots(')));
      expect(infraCodeOnly, isNot(contains('watchPuntos')));

      // firestore.rules blinda meta/catalogos y mantiene requireStrict = true
      final rulesSrc = File('firestore.rules').readAsStringSync();
      expect(rulesSrc, contains('match /meta/{metaDoc}'));
      expect(rulesSrc, contains('canWriteTenantCatalogBundle'));
      expect(rulesSrc, contains('isAllowedOperationalVehicle('));

      // 24 índices exactos intactos
      final indexesJson =
          jsonDecode(File('firestore.indexes.json').readAsStringSync()) as Map<String, dynamic>;
      final indexes = indexesJson['indexes'] as List<dynamic>;
      expect(indexes.length, 24);
    });
  });
}
