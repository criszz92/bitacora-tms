import 'dart:convert';
import 'dart:io';

import 'package:bitacora/core/utils/app_logger.dart';
import 'package:bitacora/features/admin/domain/services/modogps_service.dart';
import 'package:bitacora/features/admin/presentation/widgets/flota_admin_view.dart';
import 'package:bitacora/features/auth/data/repositories/auth_repository.dart';
import 'package:bitacora/features/auth/domain/models/invitation_model.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/auth/presentation/screens/login_screen.dart';
import 'package:bitacora/features/driver/domain/services/cabin_routing_service.dart';
import 'package:bitacora/features/trips/data/repositories/trip_repository.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

bool _hasCompositeIndex(
  List<dynamic> indexes,
  String collectionGroup,
  List<(String, String)> expectedFields,
) {
  for (final raw in indexes) {
    if (raw is! Map<String, dynamic>) continue;
    if (raw['collectionGroup'] != collectionGroup) continue;
    final fields = raw['fields'] as List<dynamic>? ?? const [];
    if (fields.length != expectedFields.length) continue;
    var matches = true;
    for (var i = 0; i < expectedFields.length; i++) {
      final f = fields[i] as Map<String, dynamic>;
      if (f['fieldPath'] != expectedFields[i].$1 ||
          f['order'] != expectedFields[i].$2) {
        matches = false;
        break;
      }
    }
    if (matches) return true;
  }
  return false;
}

void main() {
  group('B02A-1 — Invitaciones seguras 60 bits, TTL 48h y canje atómico (SEC-016)', () {
    test('generateSecureInvitationCode cumple formato BIT-XXXX-XXXX-XXXX, alfabeto 32 símbolos y unicidad en 100 muestras', () {
      expect(kSecureInvitationAlphabet.length, equals(32));
      expect(kSecureInvitationAlphabet.split('').toSet().length, equals(32));
      for (final ambiguous in ['0', 'O', '1', 'I']) {
        expect(kSecureInvitationAlphabet.contains(ambiguous), isFalse);
      }

      final formatRegex = RegExp(
        r'^BIT-[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]{4}-[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]{4}-[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]{4}$',
      );

      final generated = <String>{};
      for (var i = 0; i < 100; i++) {
        final code = generateSecureInvitationCode();
        expect(formatRegex.hasMatch(code), isTrue, reason: 'Formato inválido: $code');
        final randomPart = code.substring(4).replaceAll('-', '');
        expect(randomPart.length, equals(12)); // 12 * log2(32) = 60 bits
        generated.add(code);
      }
      expect(generated.length, equals(100));
    });

    test('InvitationModel detecta correctamente expiración (expiresAt pasado vs futuro) y revocación', () {
      final now = DateTime(2026, 12, 12, 12, 0);

      final valid = InvitationModel(
        id: 'inv-valid',
        codigo: 'BIT-ABCD-EFGH-JKLM',
        idEmpresa: 'emp_a',
        usada: false,
        creadaEn: now,
        expiresAt: now.add(const Duration(hours: 48)),
      );
      expect(valid.isExpired(now), isFalse);
      expect(valid.isValidForRedemption(now), isTrue);

      final expired = InvitationModel(
        id: 'inv-expired',
        codigo: 'BIT-ABCD-EFGH-JKLN',
        idEmpresa: 'emp_a',
        usada: false,
        creadaEn: now.subtract(const Duration(hours: 72)),
        expiresAt: now.subtract(const Duration(minutes: 1)),
      );
      expect(expired.isExpired(now), isTrue);
      expect(expired.isValidForRedemption(now), isFalse);

      final revoked = InvitationModel(
        id: 'inv-revoked',
        codigo: 'BIT-ABCD-EFGH-JKLP',
        idEmpresa: 'emp_a',
        usada: false,
        revocada: true,
        creadaEn: now,
        expiresAt: now.add(const Duration(hours: 48)),
      );
      expect(revoked.isValidForRedemption(now), isFalse);
    });

    test('AuthRepository valida vigencia, rechaza expiradas y canjea atómicamente una sola vez (TOCTOU)', () async {
      final db = FakeFirebaseFirestore();
      await db.collection('empresas').doc('emp_a').set({
        'nombre': 'Empresa A Test',
        'idAdmin': 'admin_a',
        'creadaEn': '2026-12-12T00:00:00.000Z',
        'activo': true,
      });
      var clock = DateTime(2026, 12, 12, 10, 0);
      final repo = AuthRepository(firestore: db, now: () => clock);

      final code = await repo.generateInvitationCode('emp_a');
      final inv = await repo.validateInvitationCode('  ${code.toLowerCase()}  ');
      expect(inv, isNotNull);
      expect(inv!.expiresAt, equals(clock.add(const Duration(hours: 48))));

      // Canje exitoso del primer chofer
      await repo.redeemInvitationTransaction(
        uid: 'drv-1',
        email: 'drv1@test.cl',
        nombre: 'Chofer 1',
        invitationId: inv.id,
      );

      // Segundo canje simultáneo/posterior sobre la misma invitación debe fallar
      await expectLater(
        () => repo.redeemInvitationTransaction(
          uid: 'drv-2',
          email: 'drv2@test.cl',
          nombre: 'Chofer 2',
          invitationId: inv.id,
        ),
        throwsA(isA<StateError>()),
      );

      // Código expirado (> 48 h) es rechazado en validación
      final code2 = await repo.generateInvitationCode('emp_a');
      clock = clock.add(const Duration(hours: 49));
      expect(await repo.validateInvitationCode(code2), isNull);
    });
  });

  group('B02A-2 — Aislamiento de rutas_oficiales e incidencias_ruta (SEC-006)', () {
    test('buildRouteKey prefija idEmpresa sin colisiones entre Empresa A y Empresa B y neutraliza /', () {
      final keyA = CabinRoutingService.buildRouteKey(
        'empresa_a',
        'Puerto Coronel',
        'Santiago Centro',
      );
      final keyB = CabinRoutingService.buildRouteKey(
        'empresa_b',
        'Puerto Coronel',
        'Santiago Centro',
      );

      expect(keyA, startsWith('empresa_a_'));
      expect(keyB, startsWith('empresa_b_'));
      expect(keyA, isNot(equals(keyB)));
      expect(keyA.contains('/'), isFalse);

      final sanitized = CabinRoutingService.buildRouteKey(
        'emp/a/../b',
        'A/B',
        'C/D',
      );
      expect(sanitized.contains('/'), isFalse);
      expect(sanitized.contains('..'), isFalse);

      expect(
        () => CabinRoutingService.buildRouteKey('   ', 'Origen', 'Destino'),
        throwsArgumentError,
      );
    });

    test('reportIncident aborta sin idEmpresa o idChofer y guarda ambos cuando están presentes', () async {
      final db = FakeFirebaseFirestore();
      final unauthService = CabinRoutingService(
        firestore: db,
        currentUidResolver: () => null,
      );

      final skippedNoUid = await unauthService.reportIncident(
        tripId: 'T-1',
        type: 'Accidente',
        position: const LatLng(-36.82, -73.05),
        idEmpresa: 'emp_a',
      );
      expect(skippedNoUid, isFalse);

      final authNoEmpresaService = CabinRoutingService(
        firestore: db,
        currentUidResolver: () => 'drv-1',
      );
      final skippedNoEmpresa = await authNoEmpresaService.reportIncident(
        tripId: 'T-1',
        type: 'Accidente',
        position: const LatLng(-36.82, -73.05),
        idEmpresa: '',
      );
      expect(skippedNoEmpresa, isFalse);

      final saved = await authNoEmpresaService.reportIncident(
        tripId: 'T-1',
        type: 'Congestión',
        position: const LatLng(-36.82, -73.05),
        idEmpresa: 'emp_a',
      );
      expect(saved, isTrue);

      final snap = await db.collection('incidencias_ruta').get();
      expect(snap.docs.length, equals(1));
      expect(snap.docs.first.data()['idEmpresa'], equals('emp_a'));
      expect(snap.docs.first.data()['idChofer'], equals('drv-1'));
    });
  });

  group('B02A-3 — Validador de patente seguro (SEC-033)', () {
    test('acepta patentes chilenas válidas y rechaza rutas maliciosas o vacías', () {
      expect(isValidVehiclePlateId('JH-BZ-64'), isTrue);
      expect(isValidVehiclePlateId('JHBZ64'), isTrue);
      expect(isValidVehiclePlateId('  ab-cd-12 '), isTrue);

      expect(isValidVehiclePlateId('AB/CD'), isFalse);
      expect(isValidVehiclePlateId('../x'), isFalse);
      expect(isValidVehiclePlateId(''), isFalse);
      expect(isValidVehiclePlateId('   '), isFalse);
      expect(isValidVehiclePlateId('AB CD'), isFalse);
    });
  });

  group('B02A-4 — Mensajes Auth genéricos, política registro y redacción AppLogger (SEC-017 / SEC-025 / SEC-033)', () {
    test('mapAuthErrorMessage oculta email-already-in-use y stacktraces; clave >= 10 solo registro', () {
      final emailInUseMsg = mapAuthErrorMessage(
        FirebaseAuthException(code: 'email-already-in-use', message: 'The email address is already in use'),
        isLogin: false,
      );
      expect(emailInUseMsg.toLowerCase(), isNot(contains('email-already-in-use')));
      expect(emailInUseMsg.toLowerCase(), isNot(contains('already in use')));

      final genericErr = mapAuthErrorMessage(
        Exception('Internal stacktrace: /users/secret/token=12345'),
        isLogin: true,
      );
      expect(genericErr, isNot(contains('stacktrace')));
      expect(genericErr, isNot(contains('12345')));

      expect(validateRegistrationPassword('123456789'), isNotNull);
      expect(validateRegistrationPassword('1234567890'), isNull);
    });

    test('AppLogger.redactSensitive oculta token= y sid= en URLs Wialon y payloads', () {
      const rawUrl =
          'https://hst-api.wialon.com/wialon/ajax.html?svc=core/search_items&token=abc123SECRET&sid=deadbeef999&flags=1';
      final redacted = AppLogger.redactSensitive(rawUrl);

      expect(redacted, isNot(contains('abc123SECRET')));
      expect(redacted, isNot(contains('deadbeef999')));
      expect(redacted, contains('token=[REDACTED]'));
      expect(redacted, contains('sid=[REDACTED]'));

      const jsonUrl =
          'https://hst-api.wialon.com/wialon/ajax.html?svc=token/login&params=%7B%22token%22%3A%22TOPSECRET777%22%7D';
      final redactedJson = AppLogger.redactSensitive(jsonUrl);
      expect(redactedJson, isNot(contains('TOPSECRET777')));
    });
  });

  group('B02A-5 — Aislamiento de consultas chofer y reset de sesión (SEC-015 / SEC-024)', () {
    test('getPartialFuelExpensesSince filtra estrictamente por driverUid (sin leer gastos ajenos)', () async {
      final db = FakeFirebaseFirestore();
      final since = DateTime(2026, 11, 1, 10, 0);

      await db.collection('gastos').doc('E-MINE').set(ExpenseModel(
        id: 'E-MINE',
        idEmpresa: 'emp_a',
        idChofer: 'drv-1',
        idJornada: 'J-1',
        amount: 80000,
        type: 'Combustible',
        litros: 70,
        date: DateTime(2026, 11, 5, 12, 0),
        description: 'Mi carga parcial',
        status: 'Pendiente',
        vehicleId: 'VEH-1',
        destinoCombustible: 'CAMION',
        isFullTank: false,
      ).toMap());

      await db.collection('gastos').doc('E-OTHER').set(ExpenseModel(
        id: 'E-OTHER',
        idEmpresa: 'emp_a',
        idChofer: 'drv-2',
        idJornada: 'J-2',
        amount: 90000,
        type: 'Combustible',
        litros: 80,
        date: DateTime(2026, 11, 6, 12, 0),
        description: 'Carga de otro chofer',
        status: 'Pendiente',
        vehicleId: 'VEH-1',
        destinoCombustible: 'CAMION',
        isFullTank: false,
      ).toMap());

      final repo = TripRepository(
        firestore: db,
        currentUser: UserModel(
          uid: 'drv-1',
          idEmpresa: 'emp_a',
          email: 'drv1@test.cl',
          nombre: 'Chofer 1',
          rol: 'CHOFER',
        ),
      );

      final result = await repo.getPartialFuelExpensesSince(
        vehicleId: 'VEH-1',
        driverUid: 'drv-1',
        sinceDate: since,
      );
      expect(result.map((e) => e.id), equals(['E-MINE']));
    });

    test('ModoGpsService.resetSession limpia caché de host tras cambiar sesión', () async {
      final db = FakeFirebaseFirestore();
      final service = ModoGpsService(firestore: db);

      expect(await service.resolveHostForTesting(), equals('https://hst-api.wialon.com'));
      await db.collection('secrets').doc('modogps').set({'host': 'https://tenant-b.wialon.test'});
      // Antes de resetSession sigue cacheado el host previo
      expect(await service.resolveHostForTesting(), equals('https://hst-api.wialon.com'));

      service.resetSession();
      expect(await service.resolveHostForTesting(), equals('https://tenant-b.wialon.test'));
    });

    test('firestore.indexes.json es JSON válido, tiene 23 índices compuestos e incluye jornadas (idEmpresa, idChofer, startTime DESC)', () {
      final file = File('firestore.indexes.json');
      expect(file.existsSync(), isTrue);

      final decoded = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final indexes = decoded['indexes'] as List<dynamic>;

      expect(indexes.length, greaterThanOrEqualTo(23));
      expect(
        _hasCompositeIndex(
          indexes,
          'jornadas',
          [
            ('idEmpresa', 'ASCENDING'),
            ('idChofer', 'ASCENDING'),
            ('startTime', 'DESCENDING'),
          ],
        ),
        isTrue,
      );
    });
  });
}

