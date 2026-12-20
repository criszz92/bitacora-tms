import 'dart:convert';
import 'dart:io';

import 'package:bitacora/features/admin/domain/services/modogps_service.dart';
import 'package:bitacora/features/admin/domain/services/wialon_caller.dart';
import 'package:bitacora/features/admin/presentation/widgets/config_admin_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/control_tower_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/csv_importer_dialog.dart';
import 'package:bitacora/features/admin/presentation/widgets/ziyu_conciliation_view.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('B02B-1 — UserModel.isSuperAdmin sin backdoor (SEC-001)', () {
    test('retorna false para ADMIN/CHOFER con email inostroza/heirlog o idEmpresa heirlog', () {
      final adminInostroza = UserModel(
        uid: 'u-1',
        idEmpresa: 'emp_a',
        email: 'atacante.inostroza@gmail.com',
        nombre: 'Admin Falso',
        rol: 'ADMIN',
      );
      final adminHeirlogEmail = UserModel(
        uid: 'u-2',
        idEmpresa: 'emp_b',
        email: 'admin@heirlog.cl',
        nombre: 'Admin Email',
        rol: 'ADMIN',
      );
      final adminHeirlogEmpresa = UserModel(
        uid: 'u-3',
        idEmpresa: 'heirlog',
        email: 'otro@empresa.cl',
        nombre: 'Admin Empresa',
        rol: 'ADMIN',
      );
      final choferHeirlog = UserModel(
        uid: 'u-4',
        idEmpresa: 'heirlog',
        email: 'chofer.heirlog@gmail.com',
        nombre: 'Chofer',
        rol: 'CHOFER',
      );

      expect(adminInostroza.isSuperAdmin, isFalse);
      expect(adminHeirlogEmail.isSuperAdmin, isFalse);
      expect(adminHeirlogEmpresa.isSuperAdmin, isFalse);
      expect(choferHeirlog.isSuperAdmin, isFalse);
    });

    test('retorna true únicamente con rol SUPER_ADMIN o flag booleano isSuperAdmin == true', () {
      final byRole = UserModel(
        uid: 'sa-1',
        idEmpresa: 'emp_platform',
        email: 'ops@plataforma.cl',
        nombre: 'Super Admin Rol',
        rol: 'SUPER_ADMIN',
      );
      final byFlagFromMap = UserModel.fromMap(
        {
          'idEmpresa': 'emp_platform',
          'email': 'ops2@plataforma.cl',
          'nombre': 'Super Admin Flag',
          'rol': 'ADMIN',
          'isSuperAdmin': true,
        },
        'sa-2',
      );
      final nonBoolFlagFromMap = UserModel.fromMap(
        {
          'idEmpresa': 'emp_platform',
          'email': 'fake@plataforma.cl',
          'nombre': 'Fake Flag',
          'rol': 'ADMIN',
          'isSuperAdmin': 'true',
        },
        'sa-3',
      );

      expect(byRole.isSuperAdmin, isTrue);
      expect(byFlagFromMap.isSuperAdmin, isTrue);
      expect(nonBoolFlagFromMap.isSuperAdmin, isFalse);
      // toMap nunca debe serializar isSuperAdmin desde el cliente
      expect(byFlagFromMap.toMap().containsKey('isSuperAdmin'), isFalse);
    });
  });

  group('B02B-2 — UserModel.isActiveAccount (SEC-004)', () {
    test('retorna true por defecto cuando falta activo o estadoLaboral es activo', () {
      final legacyDoc = UserModel.fromMap(
        {
          'idEmpresa': 'emp_a',
          'email': 'chofer@emp.cl',
          'nombre': 'Chofer Vigente',
          'rol': 'CHOFER',
        },
        'drv-legacy',
      );
      final activeWithLeave = UserModel.fromMap(
        {
          'idEmpresa': 'emp_a',
          'email': 'chofer2@emp.cl',
          'nombre': 'Chofer Vacaciones',
          'rol': 'CHOFER',
          'activo': true,
          'estadoLaboral': 'vacaciones',
        },
        'drv-vac',
      );

      expect(legacyDoc.activo, isTrue);
      expect(legacyDoc.isActiveAccount, isTrue);
      expect(activeWithLeave.isActiveAccount, isTrue);
    });

    test('retorna false cuando activo == false o estadoLaboral == desvinculado', () {
      final inactiveFlag = UserModel.fromMap(
        {
          'idEmpresa': 'emp_a',
          'email': 'ex1@emp.cl',
          'nombre': 'Ex Chofer 1',
          'rol': 'CHOFER',
          'activo': false,
          'estadoLaboral': 'activo',
        },
        'drv-off-1',
      );
      final desvinculado = UserModel.fromMap(
        {
          'idEmpresa': 'emp_a',
          'email': 'ex2@emp.cl',
          'nombre': 'Ex Chofer 2',
          'rol': 'CHOFER',
          'activo': true,
          'estadoLaboral': 'Desvinculado',
        },
        'drv-off-2',
      );

      expect(inactiveFlag.isActiveAccount, isFalse);
      expect(desvinculado.isActiveAccount, isFalse);
    });
  });

  group('B02B-3 — Cabeceras HTTP en firebase.json (SEC-019)', () {
    test('firebase.json es JSON válido y declara las 6 cabeceras de seguridad requeridas', () {
      final file = File('firebase.json');
      expect(file.existsSync(), isTrue);

      final decoded = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final hosting = decoded['hosting'] as Map<String, dynamic>;
      final headersBlocks = hosting['headers'] as List<dynamic>;
      expect(headersBlocks, isNotEmpty);

      final globalBlock = headersBlocks.firstWhere(
        (b) => (b as Map<String, dynamic>)['source'] == '**',
      ) as Map<String, dynamic>;
      final headersList = globalBlock['headers'] as List<dynamic>;
      final headersMap = <String, String>{
        for (final entry in headersList)
          (entry as Map<String, dynamic>)['key'] as String: entry['value'] as String,
      };

      expect(headersMap['Strict-Transport-Security'], contains('max-age=31536000'));
      expect(headersMap['X-Frame-Options'], equals('DENY'));
      expect(headersMap['X-Content-Type-Options'], equals('nosniff'));
      expect(headersMap['Referrer-Policy'], equals('strict-origin-when-cross-origin'));
      expect(headersMap['Permissions-Policy'], contains('geolocation=(self)'));

      final csp = headersMap['Content-Security-Policy'] ?? '';
      expect(csp, contains("frame-ancestors 'none'"));
      expect(csp, contains("object-src 'none'"));
      expect(csp, contains("base-uri 'self'"));
      expect(csp, contains('https://hst-api.wialon.com'));
      expect(csp, contains('https://www.gstatic.com'));
    });
  });

  group('B02B-4 — Whitelist HTTPS en web/index.html y anti-CSRF OAuth (SEC-018)', () {
    test('web/index.html valida protocol https: y whitelist explícita dentro de wialonJsonp', () {
      final html = File('web/index.html').readAsStringSync();
      final fnStart = html.indexOf('window.wialonJsonp');
      expect(fnStart, greaterThan(-1));
      final fnBody = html.substring(fnStart, html.indexOf('</script>', fnStart));

      expect(fnBody, contains('new URL(url)'));
      expect(fnBody, contains("parsed.protocol !== 'https:'"));
      expect(fnBody, contains('ALLOWED_EXACT_HOSTS'));
      expect(fnBody, contains('hst-api.wialon.com'));
      expect(fnBody, contains('.wialon.com'));
      expect(fnBody, contains('.wialon.us'));
      expect(fnBody, contains('.modogps.cl'));
      expect(fnBody, contains('isAllowedWialonHost'));
    });

    test('validateModoGpsOAuthCallback rechaza token sin state o con state distinto y acepta coincidente', () {
      final state = generateModoGpsOAuthState();
      expect(state.length, equals(32));

      saveOAuthSessionState(kModoGpsOAuthStateKey, state);
      final consumed = consumeOAuthSessionState(kModoGpsOAuthStateKey);
      expect(consumed, equals(state));
      expect(consumeOAuthSessionState(kModoGpsOAuthStateKey), isNull);

      final missingState = validateModoGpsOAuthCallback(
        callbackUri: Uri.parse('https://bitacora-tms.web.app/?access_token=abcdef123456'),
        expectedState: state,
      );
      expect(missingState.hadCallbackParams, isTrue);
      expect(missingState.stateValid, isFalse);
      expect(missingState.token, isNull);

      final wrongState = validateModoGpsOAuthCallback(
        callbackUri: Uri.parse('https://bitacora-tms.web.app/#access_token=abcdef123456&state=otro'),
        expectedState: state,
      );
      expect(wrongState.stateValid, isFalse);
      expect(wrongState.token, isNull);

      final validCallback = validateModoGpsOAuthCallback(
        callbackUri: Uri.parse('https://bitacora-tms.web.app/#access_token=abcdef123456&state=$state'),
        expectedState: state,
      );
      expect(validCallback.stateValid, isTrue);
      expect(validCallback.token, equals('abcdef123456'));
    });

    test('ModoGpsService.saveToken guarda solo en configuraciones_empresa y nunca escribe en secrets/modogps', () async {
      final db = FakeFirebaseFirestore();
      final service = ModoGpsService(firestore: db);

      await service.saveToken('deadbeef1234567890', idEmpresa: 'emp_a');

      final companyCfg = await db.collection('configuraciones_empresa').doc('emp_a').get();
      final legacyCfg = await db.collection('config_empresas').doc('emp_a').get();
      final globalSecret = await db.collection('secrets').doc('modogps').get();

      expect(companyCfg.exists, isTrue);
      expect(companyCfg.data()?['modogps_token'], equals('deadbeef1234567890'));
      expect(legacyCfg.exists, isFalse);
      expect(globalSecret.exists, isFalse);
    });
  });

  group('B02B-5 — Reglas firestore.rules y storage.rules (SEC-001..008, SEC-013, SEC-020, SEC-024, SEC-028)', () {
    test('firestore.rules elimina backdoors y define helpers y colecciones endurecidas', () {
      final rules = File('firestore.rules').readAsStringSync();

      // Sin backdoor por email ni elevación por idEmpresa == 'heirlog'
      expect(rules.toLowerCase(), isNot(contains('inostroza')));
      expect(rules.toLowerCase(), isNot(contains('admin@heirlog')));
      expect(rules.toLowerCase(), isNot(contains('contacto@heirlog')));
      expect(rules, isNot(contains("get('idEmpresa', '') == 'heirlog'")));
      expect(rules, isNot(contains("idEmpresa == 'heirlog'")));

      // Helpers obligatorios
      expect(rules, contains('function isActiveUser()'));
      expect(rules, contains('function isCreatingForSameEmpresa()'));
      expect(rules, contains('function isEmpresaImmutable()'));
      expect(rules, contains('function isSuperAdmin()'));
      expect(rules, contains('match /cierres_locks/{empresaId}'));
      expect(rules, contains('match /{document=**}'));
      expect(rules, contains('allow read, write: if false;'));

      // app_version solo SuperAdmin (no CompanyAdmin)
      const appVersionHeader = 'match /app_version/{docId} {';
      final appVersionIdx = rules.indexOf(appVersionHeader);
      expect(appVersionIdx, greaterThan(-1));
      final appVersionBodyStart = appVersionIdx + appVersionHeader.length;
      final appVersionEnd = rules.indexOf('\n    }', appVersionBodyStart);
      expect(appVersionEnd, greaterThan(appVersionBodyStart));
      final appVersionBlock = rules.substring(appVersionIdx, appVersionEnd + 6);
      expect(appVersionBlock, contains('isSuperAdmin()'));
      expect(appVersionBlock, isNot(contains('isCompanyAdmin()')));

      // Sin apropiación legacy en rutas_oficiales
      expect(rules, isNot(contains("!('idEmpresa' in resource.data)")));
    });

    test('storage.rules verifica firestore.exists, cuenta activa, límite 10 MB, MIME y catch-all deny', () {
      final rules = File('storage.rules').readAsStringSync();

      expect(rules.toLowerCase(), isNot(contains('inostroza')));
      expect(rules, isNot(contains("idEmpresa == 'heirlog'")));
      expect(rules, contains('firestore.exists('));
      expect(rules, contains('isActiveUser()'));
      expect(rules, contains('10 * 1024 * 1024'));
      expect(rules, contains('image/.*|audio/.*|application/pdf'));
      expect(rules, contains('allow delete:'));
      expect(rules, contains('match /{allPaths=**}'));
      expect(rules, contains('allow read, write: if false;'));
    });

    test('límites defensivos SEC-028 en CsvImporterDialog, ZiyuConciliationView y ConfigAdminView', () {
      expect(CsvImporterDialog.maxCsvFileBytes, equals(2 * 1024 * 1024));
      expect(CsvImporterDialog.maxCsvRows, equals(500));
      expect(ZiyuConciliationView.maxZiyuFileBytes, equals(5 * 1024 * 1024));
      expect(ZiyuConciliationView.maxZiyuRows, equals(2000));
      expect(ConfigAdminView.maxLogoFileBytes, equals(2 * 1024 * 1024));
    });

    test('Fase 1A — firestore.rules blinda movimientos_cuenta_corriente, cierres_contables y modogps_host <= 200', () {
      final rules = File('firestore.rules').readAsStringSync();

      // 1) configuraciones_empresa acota modogps_host <= 200 en create y update
      final cfgStart = rules.indexOf('match /configuraciones_empresa/{empresaId}');
      final cfgEnd = rules.indexOf('match /config_empresas/{empresaId}', cfgStart);
      expect(cfgStart, greaterThan(-1));
      expect(cfgEnd, greaterThan(cfgStart));
      final cfgBlock = rules.substring(cfgStart, cfgEnd);
      final hostMatches = RegExp(
        r"validOptionalString\(request\.resource\.data,\s*'modogps_host',\s*200\)",
      ).allMatches(cfgBlock);
      expect(hostMatches.length, greaterThanOrEqualTo(2));

      // 2) movimientos_cuenta_corriente: solo ADMIN/SUPER_ADMIN del tenant, inmutable en delete y montos base
      final movStart = rules.indexOf('function canCreateMovimientoCuentaCorriente(u)');
      final movEnd = rules.indexOf('function canCreateCierreContable(u, cierreId)', movStart);
      expect(movStart, greaterThan(-1));
      expect(movEnd, greaterThan(movStart));
      final movBlock = rules.substring(movStart, movEnd);

      expect(movBlock, contains('match /movimientos_cuenta_corriente/{movId}'));
      expect(movBlock, contains('isCompanyAdmin()'));
      expect(movBlock, contains('isCompanyAdminData(u)'));
      expect(movBlock, isNot(contains('isOwner()')));
      expect(movBlock, contains('allow delete: if false;'));
      expect(movBlock, contains("d.get('idEmpresa', '') == r.get('idEmpresa', '')"));
      expect(movBlock, contains('changed.hasOnly(['));
      expect(movBlock, contains("'estadoDocumento'"));
      expect(movBlock, contains("'compensadoConFolio'"));
      expect(movBlock, contains("'montoAbonado'"));
      expect(movBlock, isNot(contains("'montoTotal',\n")));
      expect(movBlock, contains("d.periodoContable.matches('^[0-9]{4}-(0[1-9]|1[0-2])\$')"));
      expect(movBlock, contains('cierres_contables/'));

      // 3) cierres_contables: solo ADMIN/SUPER_ADMIN del tenant, inmutable tras cierre (update/delete false)
      final cierreStart = rules.indexOf('function canCreateCierreContable(u, cierreId)');
      final cierreEnd = rules.indexOf('match /service_requests/{docId}', cierreStart);
      expect(cierreStart, greaterThan(-1));
      expect(cierreEnd, greaterThan(cierreStart));
      final cierreBlock = rules.substring(cierreStart, cierreEnd);

      expect(cierreBlock, contains('match /cierres_contables/{cierreId}'));
      expect(cierreBlock, contains('isCompanyAdmin()'));
      expect(cierreBlock, contains("d.periodo.matches('^[0-9]{4}-(0[1-9]|1[0-2])\$')"));
      expect(cierreBlock, contains("d.get('estado', '') == 'PERIODO_CERRADO'"));
      expect(cierreBlock, contains("cierreId == d.idEmpresa + '_' + d.periodo"));
      expect(cierreBlock, contains('allow update: if false;'));
      expect(cierreBlock, contains('allow delete: if false;'));
    });
  });
}

