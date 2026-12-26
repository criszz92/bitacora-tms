import 'dart:io';

import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/data/repositories/cuenta_corriente_repository.dart';
import 'package:bitacora/features/admin/domain/models/client_tariff_model.dart';
import 'package:bitacora/features/admin/domain/models/cuenta_corriente_model.dart';
import 'package:bitacora/features/admin/domain/services/fleet_quota_service.dart';
import 'package:bitacora/features/admin/domain/services/tenant_excel_importer_service.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/admin/presentation/widgets/flota_admin_view.dart';
import 'package:bitacora/features/auth/domain/models/company_model.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/domain/models/viatico_model.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Bloque 3.1 — Cupo duro maxCamiones (modelos, servicio y repositorio)', () {
    test('CompanyModel serializa maxCamiones y camionesActivosCount solo si no son null', () {
      final legacy = CompanyModel(
        id: 'emp_legacy',
        nombre: 'Legacy SpA',
        idAdmin: 'adm_1',
        creadaEn: DateTime(2026, 1, 1),
      );
      expect(legacy.toMap().containsKey('maxCamiones'), isFalse);
      expect(legacy.toMap().containsKey('camionesActivosCount'), isFalse);

      final limited = CompanyModel.fromMap(
        {
          'nombre': 'Flota Beta SpA',
          'idAdmin': 'adm_b',
          'creadaEn': '2026-01-01T00:00:00.000Z',
          'maxCamiones': 3,
          'camionesActivosCount': -2,
        },
        'emp_b',
      );
      expect(limited.maxCamiones, 3);
      expect(limited.camionesActivosCount, 0);
      expect(limited.toMap()['maxCamiones'], 3);
      expect(limited.toMap()['camionesActivosCount'], 0);
    });

    test('VehicleModel mantiene 53 claves por defecto y estadoCicloVida solo si no es null', () {
      final base = VehicleModel(
        id: 'v1',
        idEmpresa: 'emp_a',
        patente: 'AA1111',
      );
      expect(base.toMap().length, 53);
      expect(base.toMap().containsKey('estadoCicloVida'), isFalse);
      expect(base.isUnidadMotorizadaActiva, isTrue);

      final baja = base.copyWith(estadoCicloVida: 'baja');
      expect(baja.toMap()['estadoCicloVida'], 'BAJA');
      expect(baja.isUnidadMotorizadaActiva, isFalse);

      final fuera = base.copyWith(estadoOperativo: 'fuera_servicio');
      expect(fuera.isUnidadMotorizadaActiva, isFalse);

      final rampla = base.copyWith(tipoUnidad: 'semirremolque');
      expect(rampla.isUnidadMotorizadaActiva, isFalse);
    });

    test('AdminRepository bloquea crear/reactivar sobre maxCamiones y libera cupo en baja', () async {
      final db = FakeFirebaseFirestore();
      final repo = AdminRepository(db: db);

      await db.collection('empresas').doc('emp_q').set({
        'nombre': 'Quota Test SpA',
        'idAdmin': 'adm_q',
        'creadaEn': '2026-01-01T00:00:00.000Z',
        'maxCamiones': 2,
        'camionesActivosCount': 0,
      });

      final t1 = VehicleModel(id: 'emp_q_AA1111', idEmpresa: 'emp_q', patente: 'AA1111');
      final t2 = VehicleModel(id: 'emp_q_BB2222', idEmpresa: 'emp_q', patente: 'BB2222');
      final t3 = VehicleModel(id: 'emp_q_CC3333', idEmpresa: 'emp_q', patente: 'CC3333');
      final r1 = VehicleModel(
        id: 'emp_q_RMPL01',
        idEmpresa: 'emp_q',
        patente: 'RMPL01',
        tipoUnidad: 'semirremolque',
      );

      await repo.addVehicle(t1);
      await repo.addVehicle(t2);
      await repo.addVehicle(r1); // Semirremolque NO consume cupo

      var empSnap = await db.collection('empresas').doc('emp_q').get();
      expect(empSnap.data()!['camionesActivosCount'], 2);

      // 3er tractocamión debe fallar con FleetQuotaExceededException
      await expectLater(
        () => repo.addVehicle(t3),
        throwsA(isA<FleetQuotaExceededException>()),
      );

      // Dar de baja t2 libera 1 cupo
      await repo.updateVehicle(t2.copyWith(estadoOperativo: 'fuera_servicio'));
      empSnap = await db.collection('empresas').doc('emp_q').get();
      expect(empSnap.data()!['camionesActivosCount'], 1);
      expect(empSnap.data()!['quotaReleaseVehicleId'], 'emp_q_BB2222');

      // Ahora t3 entra sin problemas
      await repo.addVehicle(t3);
      empSnap = await db.collection('empresas').doc('emp_q').get();
      expect(empSnap.data()!['camionesActivosCount'], 2);

      // Reactivar t2 ahora debe bloquearse por cupo lleno
      await expectLater(
        () => repo.updateVehicle(t2.copyWith(estadoOperativo: 'disponible')),
        throwsA(isA<FleetQuotaExceededException>()),
      );

      // Eliminar t3 libera cupo y actualiza contador
      await repo.deleteVehicle('emp_q_CC3333', idEmpresa: 'emp_q');
      empSnap = await db.collection('empresas').doc('emp_q').get();
      expect(empSnap.data()!['camionesActivosCount'], 1);
      expect(empSnap.data()!['quotaReleaseVehicleId'], 'emp_q_CC3333');
    });

    test('commitTenantExcelImport bloquea importación que supere maxCamiones antes de escribir', () async {
      final db = FakeFirebaseFirestore();
      final repo = AdminRepository(db: db);

      await db.collection('empresas').doc('emp_imp').set({
        'nombre': 'Import Test SpA',
        'idAdmin': 'adm_imp',
        'creadaEn': '2026-01-01T00:00:00.000Z',
        'maxCamiones': 1,
        'camionesActivosCount': 0,
      });

      final plan = TenantExcelImportPlan(
        idEmpresa: 'emp_imp',
        vehicles: [
          VehicleModel(id: 'v1', idEmpresa: 'emp_imp', patente: 'AA1111'),
          VehicleModel(id: 'v2', idEmpresa: 'emp_imp', patente: 'BB2222'),
        ],
      );

      await expectLater(
        () => repo.commitTenantExcelImport(
          idEmpresa: 'emp_imp',
          adminUid: 'adm_imp',
          plan: plan,
        ),
        throwsA(isA<FleetQuotaExceededException>()),
      );

      final vehs = await db.collection('vehiculos').where('idEmpresa', isEqualTo: 'emp_imp').get();
      expect(vehs.docs, isEmpty);
    });

    testWidgets('FlotaAdminView muestra banner de cupo y bloquea Agregar Camión al límite', (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final company = CompanyModel(
        id: 'emp_ui',
        nombre: 'UI Fleet SpA',
        idAdmin: 'adm_ui',
        creadaEn: DateTime(2026, 1, 1),
        maxCamiones: 1,
        camionesActivosCount: 1,
      );
      final user = UserModel(
        uid: 'adm_ui',
        nombre: 'Admin UI',
        email: 'admin@ui.cl',
        rol: 'ADMIN',
        idEmpresa: 'emp_ui',
      );
      final vehicles = [
        VehicleModel(id: 'v1', idEmpresa: 'emp_ui', patente: 'AA1111'),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUserProfileProvider.overrideWith((ref) => Stream.value(user)),
            currentCompanyProvider.overrideWith((ref) => Stream.value(company)),
            adminVehiclesProvider.overrideWith((ref) => Stream.value(vehicles)),
          ],
          child: const MaterialApp(
            home: Scaffold(body: SizedBox(width: 1200, height: 800, child: FlotaAdminView())),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Cupo contratado completo: 1/1 camiones activos'), findsOneWidget);
      expect(find.text('Cupo Completo'), findsOneWidget);
      expect(find.text('+ Agregar Semirremolque'), findsOneWidget);
    });
  });

  group('Bloque 3.2 — PWA iPhone/iPad y Service Worker local CSP-compatible', () {
    test('web/index.html, web/manifest.json y web/firebase-messaging-sw.js cumplen requisitos', () {
      final indexHtml = File('web/index.html').readAsStringSync();
      final manifest = File('web/manifest.json').readAsStringSync();
      final sw = File('web/firebase-messaging-sw.js').readAsStringSync();

      expect(indexHtml, contains('viewport-fit=cover'));
      expect(indexHtml, contains('apple-mobile-web-app-capable'));
      expect(indexHtml, contains('black-translucent'));
      expect(indexHtml, contains('theme-color'));
      expect(indexHtml, contains('safe-area-inset-top'));
      expect(indexHtml, contains('firebase-messaging-sw.js'));
      expect(indexHtml, contains('apple-touch-icon-180.png'));

      expect(manifest, contains('"orientation": "any"'));
      expect(manifest, contains('icons/apple-touch-icon-180.png'));
      expect(manifest, contains('"180x180"'));

      expect(sw, isNot(contains('importScripts(')));
      expect(sw, isNot(contains('https://')));
      expect(sw, contains("addEventListener('push'"));
      expect(sw, contains("addEventListener('notificationclick'"));
    });
  });

  group('Bloque 3.3 — Aislamiento Multi-Tenant E2E (Empresa A vs Empresa B ficticia)', () {
    test('Cero fuga de vehículos, clientes, viajes, gastos, viáticos, FCM y sesión', () async {
      final db = FakeFirebaseFirestore();
      final repo = AdminRepository(db: db);

      // Seed Empresa A y Empresa B
      await db.collection('empresas').doc('emp_a').set({
        'nombre': 'Alpha Transportes SpA',
        'idAdmin': 'adm_a',
        'creadaEn': '2026-01-01T00:00:00.000Z',
        'maxCamiones': 5,
        'camionesActivosCount': 0,
      });
      await db.collection('empresas').doc('emp_b').set({
        'nombre': 'Beta Logística SpA',
        'idAdmin': 'adm_b',
        'creadaEn': '2026-01-01T00:00:00.000Z',
        'maxCamiones': 2,
        'camionesActivosCount': 0,
      });

      // Vehículos aislados
      await repo.addVehicle(VehicleModel(id: 'emp_a_AA1111', idEmpresa: 'emp_a', patente: 'AA1111'));
      await repo.addVehicle(VehicleModel(id: 'emp_b_BB2222', idEmpresa: 'emp_b', patente: 'BB2222'));

      // Clientes aislados
      await db.collection('clientes').doc('cli_a').set(
            ClientTariffModel(
              id: 'cli_a',
              idEmpresa: 'emp_a',
              razonSocial: 'Mandante Alpha',
            ).toMap(),
          );
      await db.collection('clientes').doc('cli_b').set(
            ClientTariffModel(
              id: 'cli_b',
              idEmpresa: 'emp_b',
              razonSocial: 'Mandante Beta',
            ).toMap(),
          );

      // Viajes, gastos y viáticos aislados
      final now = DateTime(2026, 12, 20, 10, 0);
      await db.collection('viajes').doc('trip_a').set(
            TripModel(
              id: 'trip_a',
              idEmpresa: 'emp_a',
              idChofer: 'drv_a',
              idJornada: 'jor_a',
              client: 'Mandante Alpha',
              mandante: 'Mandante Alpha',
              origin: 'San Antonio',
              destination: 'Santiago',
              cargoType: 'Contenedor 40',
              billingType: 'Flete',
              comments: '',
              startDate: now,
              value: 150000,
              status: 'Finalizado',
            ).toMap(),
          );
      await db.collection('viajes').doc('trip_b').set(
            TripModel(
              id: 'trip_b',
              idEmpresa: 'emp_b',
              idChofer: 'drv_b',
              idJornada: 'jor_b',
              client: 'Mandante Beta',
              mandante: 'Mandante Beta',
              origin: 'Valparaíso',
              destination: 'Rancagua',
              cargoType: 'Contenedor 20',
              billingType: 'Flete',
              comments: '',
              startDate: now,
              value: 220000,
              status: 'Finalizado',
            ).toMap(),
          );
      await db.collection('gastos').doc('exp_a').set(
            ExpenseModel(
              id: 'exp_a',
              idEmpresa: 'emp_a',
              idChofer: 'drv_a',
              idJornada: 'jor_a',
              amount: 12000,
              type: 'Peaje',
              date: now,
              description: 'Peaje Alpha',
              status: 'Pagado',
            ).toMap(),
          );
      await db.collection('viaticos').doc('viat_b').set(
            ViaticoModel(
              id: 'viat_b',
              idEmpresa: 'emp_b',
              idChofer: 'drv_b',
              fechaInicio: now,
              fechaFin: now,
              estado: 'pendiente',
              creadoEn: now,
              diasPagados: 1,
              montoTotal: 15000,
            ).toMap(),
          );

      // Usuarios (choferes + fcmToken) aislados
      await db.collection('usuarios').doc('drv_a').set({
        ...UserModel(
          uid: 'drv_a',
          nombre: 'Chofer Alpha',
          email: 'chofer@alpha.cl',
          rol: 'CHOFER',
          idEmpresa: 'emp_a',
        ).toMap(),
        'fcmToken': 'fcm-alpha-secret-token',
      });
      await db.collection('usuarios').doc('drv_b').set({
        ...UserModel(
          uid: 'drv_b',
          nombre: 'Chofer Beta',
          email: 'chofer@beta.cl',
          rol: 'CHOFER',
          idEmpresa: 'emp_b',
        ).toMap(),
        'fcmToken': 'fcm-beta-secret-token',
      });

      // Invitaciones y liquidaciones aisladas
      await db.collection('invitaciones').doc('INV-ALPHA-1').set({
        'codigo': 'INV-ALPHA-1',
        'idEmpresa': 'emp_a',
        'usada': false,
        'creadoPor': 'adm_a',
      });
      await db.collection('invitaciones').doc('INV-BETA-1').set({
        'codigo': 'INV-BETA-1',
        'idEmpresa': 'emp_b',
        'usada': false,
        'creadoPor': 'adm_b',
      });
      await db.collection('liquidaciones').doc('liq_a').set({
        'idEmpresa': 'emp_a',
        'clienteId': 'cli_a',
        'estado': 'emitida',
        'total': 150000,
      });
      await db.collection('liquidaciones').doc('liq_b').set({
        'idEmpresa': 'emp_b',
        'clienteId': 'cli_b',
        'estado': 'emitida',
        'total': 220000,
      });

      // Movimientos de Cuenta Corriente aislados
      final ccRepo = CuentaCorrienteRepository(db: db);
      await db.collection(CuentaCorrienteRepository.movimientosCollection).doc('mov_a').set(
            MovimientoCuentaCorriente(
              id: 'mov_a',
              idEmpresa: 'emp_a',
              clienteId: 'cli_a',
              clienteNombre: 'Mandante Alpha',
              tipoMovimiento: TipoMovimientoCuentaCorriente.facturaEmitida,
              folioDte: '1001',
              montoNeto: 100000,
              montoIva: 19000,
              montoTotal: 119000,
              fechaDocumento: now,
              periodoContable: '2026-12',
              creadoPor: 'adm_a',
              creadoAt: now,
            ).toMap(),
          );
      await db.collection(CuentaCorrienteRepository.movimientosCollection).doc('mov_b').set(
            MovimientoCuentaCorriente(
              id: 'mov_b',
              idEmpresa: 'emp_b',
              clienteId: 'cli_b',
              clienteNombre: 'Mandante Beta',
              tipoMovimiento: TipoMovimientoCuentaCorriente.facturaEmitida,
              folioDte: '2001',
              montoNeto: 200000,
              montoIva: 38000,
              montoTotal: 238000,
              fechaDocumento: now,
              periodoContable: '2026-12',
              creadoPor: 'adm_b',
              creadoAt: now,
            ).toMap(),
          );

      // Verificación estricta de consultas por idEmpresa (vía .get() tras poda de watchChoferes en Bloque 6A)
      final choferesB = await repo.getChoferesOnce('emp_b');
      expect(choferesB.map((u) => u.uid), ['drv_b']);
      expect(choferesB.any((u) => u.uid == 'drv_a'), isFalse);

      final invB = await db.collection('invitaciones').where('idEmpresa', isEqualTo: 'emp_b').get();
      expect(invB.docs.map((d) => d.id), ['INV-BETA-1']);

      final liqB = await db.collection('liquidaciones').where('idEmpresa', isEqualTo: 'emp_b').get();
      expect(liqB.docs.map((d) => d.id), ['liq_b']);

      final ccCrossAttempt = await ccRepo.fetchMovimientosMandante(
        idEmpresa: 'emp_b',
        clienteId: 'cli_a',
      );
      expect(ccCrossAttempt, isEmpty);

      final ccAlpha = await ccRepo.fetchMovimientosMandante(
        idEmpresa: 'emp_a',
        clienteId: 'cli_a',
      );
      expect(ccAlpha.map((m) => m.id), ['mov_a']);

      final vehA = await repo.watchVehicles('emp_a').first;
      final vehB = await repo.watchVehicles('emp_b').first;
      expect(vehA.map((v) => v.patente), ['AA1111']);
      expect(vehB.map((v) => v.patente), ['BB2222']);

      final tripsB = await repo.getTripsUntil('emp_b', DateTime(2027, 1, 1));
      expect(tripsB.map((t) => t.id), ['trip_b']);
      final expensesB = await repo.getExpensesUntil('emp_b', DateTime(2027, 1, 1));
      expect(expensesB, isEmpty);

      // Verificación AdminSessionStore: cambio de tenant no filtra datos previos
      final storeA = AdminSessionStore(repo: repo, idEmpresa: 'emp_a');
      final storeB = AdminSessionStore(repo: repo, idEmpresa: 'emp_b');
      final resTripsA = await storeA.getMonthlyTrips(DateTime(2026, 12, 1));
      final resTripsB = await storeB.getMonthlyTrips(DateTime(2026, 12, 1));
      expect(resTripsA.map((t) => t.id), ['trip_a']);
      expect(resTripsB.map((t) => t.id), ['trip_b']);
      storeA.dispose();
      storeB.dispose();

      // Verificación commitTenantExcelImport bloquea plan con idEmpresa distinto
      final wrongPlan = TenantExcelImportPlan(
        idEmpresa: 'emp_a',
        vehicles: [VehicleModel(id: 'v_x', idEmpresa: 'emp_a', patente: 'XX9999')],
      );
      await expectLater(
        () => repo.commitTenantExcelImport(
          idEmpresa: 'emp_b',
          adminUid: 'adm_b',
          plan: wrongPlan,
        ),
        throwsA(isA<StateError>()),
      );
    });
  });
}
