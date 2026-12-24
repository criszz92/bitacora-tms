import 'dart:convert';
import 'dart:io';

import 'package:bitacora/core/constants/app_branding.dart';
import 'package:bitacora/core/services/app_update_service.dart';
import 'package:bitacora/features/trips/domain/services/distance_service.dart';
import 'package:bitacora/features/trips/domain/services/fuzzy_search_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ota_update/ota_update.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('B09A — AppUpdateService.isAllowedOtaUrl (SEC-013)', () {
    test('acepta URLs https:// oficiales dentro de la allowlist del proyecto', () {
      const allowedUrls = [
        'https://github.com/criszz92/bitacora-tms/releases/download/v1.1.26/heirlog-tms-v1.1.26.apk',
        'https://github.com/criszz92/heirlog-tms/releases/download/v1.2.0/heirlog-tms-v1.2.0.apk',
        'https://firebasestorage.googleapis.com/v0/b/bitacora-tms.firebasestorage.app/o/releases%2Fheirlog-tms.apk?alt=media',
        'https://storage.googleapis.com/bitacora-tms.firebasestorage.app/releases/heirlog-tms.apk',
        'https://objects.githubusercontent.com/github-production-release-asset-123456/heirlog-tms.apk',
        'https://release-assets.githubusercontent.com/github-production-release-asset-123456/heirlog-tms.apk',
      ];

      for (final url in allowedUrls) {
        expect(
          AppUpdateService.isAllowedOtaUrl(url),
          isTrue,
          reason: 'Debe aceptar URL oficial permitida: $url',
        );
      }
    });

    test('rechaza http://, dominios arbitrarios, repos ajenos, file://, javascript:, credenciales e IPs', () {
      const rejectedUrls = [
        '',
        '   ',
        'http://github.com/criszz92/bitacora-tms/releases/download/v1.1.26/heirlog-tms.apk',
        'http://firebasestorage.googleapis.com/v0/b/bitacora-tms.firebasestorage.app/o/app.apk',
        'https://evil.com/app.apk',
        'https://github.com/atacante/malware/releases/download/v1.0.0/evil.apk',
        'https://firebasestorage.googleapis.com/v0/b/otro-proyecto.appspot.com/o/evil.apk',
        'https://storage.googleapis.com/otro-bucket/evil.apk',
        'file:///sdcard/Download/heirlog-tms.apk',
        'javascript:alert(1)',
        'https://192.168.1.10/heirlog-tms.apk',
        'https://127.0.0.1/heirlog-tms.apk',
        'https://[::1]/heirlog-tms.apk',
        'https://user:pass@github.com/criszz92/bitacora-tms/releases/download/v1.1.26/app.apk',
        'https://github.com:8443/criszz92/bitacora-tms/releases/download/v1.1.26/app.apk',
        'https://github.com/criszz92/bitacora-tms/releases/../../otro/evil.apk',
      ];

      for (final url in rejectedUrls) {
        expect(
          AppUpdateService.isAllowedOtaUrl(url),
          isFalse,
          reason: 'Debe rechazar URL insegura o fuera de allowlist: $url',
        );
      }
    });
  });

  group('B09A — AppUpdateService verificación criptográfica SHA-256 (SEC-013)', () {
    setUp(() {
      AppUpdateService.resetSessionGuardsForTesting();
    });

    test('verifyApkSha256 valida coincidencia exacta (insensible a mayúsculas/espacios) y rechaza 1 byte alterado o hash mal formado', () {
      final payload = utf8.encode('HEIRLOG-TMS-OFFICIAL-APK-BYTES-V1.1.26');
      final validHash = AppUpdateService.computeSha256Hex(payload);
      expect(validHash.length, equals(64));

      // Coincidencia exacta
      expect(AppUpdateService.verifyApkSha256(payload, validHash), isTrue);
      // Insensible a mayúsculas y espacios externos
      expect(AppUpdateService.verifyApkSha256(payload, '  ${validHash.toUpperCase()} \n'), isTrue);

      // 1 byte alterado -> false
      final tampered = List<int>.from(payload);
      tampered[tampered.length - 1] = tampered.last ^ 0x01;
      expect(AppUpdateService.verifyApkSha256(tampered, validHash), isFalse);

      // Hashes vacíos o mal formados -> false
      expect(AppUpdateService.verifyApkSha256(payload, ''), isFalse);
      expect(AppUpdateService.verifyApkSha256(payload, 'abc123'), isFalse);
      expect(AppUpdateService.verifyApkSha256(payload, 'z' * 64), isFalse);
      expect(AppUpdateService.verifyApkSha256(payload, '${validHash}0'), isFalse);
    });

    test('verifyDownloadedApkFile elimina inmediatamente el APK en disco si falla el SHA-256', () async {
      final tempDir = Directory.systemTemp.createTempSync('heirlog_b09a_ota_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final originalBytes = utf8.encode('APK-BINARIO-VALIDO-HEIRLOG-TMS');
      final validHash = AppUpdateService.computeSha256Hex(originalBytes);

      final validFile = File('${tempDir.path}${Platform.pathSeparator}valid.apk');
      await validFile.writeAsBytes(originalBytes);
      expect(await AppUpdateService.verifyDownloadedApkFile(validFile, validHash), isTrue);
      expect(validFile.existsSync(), isTrue);

      final corruptFile = File('${tempDir.path}${Platform.pathSeparator}corrupt.apk');
      final tamperedBytes = List<int>.from(originalBytes)..[0] = originalBytes[0] ^ 0xFF;
      await corruptFile.writeAsBytes(tamperedBytes);
      expect(corruptFile.existsSync(), isTrue);

      final okCorrupt = await AppUpdateService.verifyDownloadedApkFile(corruptFile, validHash);
      expect(okCorrupt, isFalse);
      expect(
        corruptFile.existsSync(),
        isFalse,
        reason: 'Ante fallo de SHA-256 el APK corrupto debe borrarse del disco de inmediato',
      );

      final unsignedFile = File('${tempDir.path}${Platform.pathSeparator}unsigned.apk');
      await unsignedFile.writeAsBytes(originalBytes);
      final okUnsigned = await AppUpdateService.verifyDownloadedApkFile(unsignedFile, '');
      expect(okUnsigned, isFalse);
      expect(unsignedFile.existsSync(), isFalse);
    });

    test('parseAndValidateRemoteRelease exige URL oficial, sha256 válido y packageId cl.heirlog.tms', () {
      const validUrl =
          'https://github.com/criszz92/bitacora-tms/releases/download/v1.1.26/heirlog-tms-v1.1.26.apk';
      final validSha = AppUpdateService.computeSha256Hex(utf8.encode('apk'));

      final validInfo = AppUpdateService.parseAndValidateRemoteRelease({
        'buildNumber': 37,
        'versionName': '1.1.26',
        'apkUrl': validUrl,
        'sha256': validSha.toUpperCase(),
        'packageId': AppBranding.androidPackageId,
        'releaseNotes': 'Release firmada HEIRLOG TMS',
        'mandatory': true,
      });
      expect(validInfo, isNotNull);
      expect(validInfo!.sha256, equals(validSha));
      expect(validInfo.packageId, equals('cl.heirlog.tms'));

      // Sin sha256 -> rechazada (SEC-013 obligatorio en B09A)
      expect(
        AppUpdateService.parseAndValidateRemoteRelease({
          'buildNumber': 37,
          'versionName': '1.1.26',
          'apkUrl': validUrl,
        }),
        isNull,
      );

      // URL fuera de allowlist -> rechazada
      expect(
        AppUpdateService.parseAndValidateRemoteRelease({
          'buildNumber': 37,
          'versionName': '1.1.26',
          'apkUrl': 'https://evil.com/heirlog-tms.apk',
          'sha256': validSha,
        }),
        isNull,
      );

      // packageId legacy incompatible -> rechazada
      expect(
        AppUpdateService.parseAndValidateRemoteRelease({
          'buildNumber': 37,
          'versionName': '1.1.26',
          'apkUrl': validUrl,
          'sha256': validSha,
          'packageId': 'cl.medlog.bitacora.bitacora',
        }),
        isNull,
      );
    });

    test('executeOtaUpdate bloquea URL no permitida o falta de sha256 antes de invocar el instalador', () async {
      final badUrlEvents = await AppUpdateService.executeOtaUpdate('https://evil.com/app.apk').toList();
      expect(badUrlEvents, hasLength(1));
      expect(badUrlEvents.first.status, equals(OtaStatus.DOWNLOAD_ERROR));

      const validUrl =
          'https://github.com/criszz92/bitacora-tms/releases/download/v1.1.26/heirlog-tms-v1.1.26.apk';
      final missingHashEvents = await AppUpdateService.executeOtaUpdate(validUrl).toList();
      expect(missingHashEvents, hasLength(1));
      expect(missingHashEvents.first.status, equals(OtaStatus.CHECKSUM_ERROR));
    });
  });

  group('B09A — Degradación segura de consumidores SEC-012 sin assets privados', () {
    test('FuzzySearchService y DistanceService degradan a vacío/null sin lanzar FlutterError', () async {
      final fuzzy = FuzzySearchService();
      await fuzzy.loadClientsFromAsset('assets/clientes_limpio_mayusculas.txt');
      expect(fuzzy.search('camanchaca'), isEmpty);

      final distance = DistanceService();
      await distance.loadFromAsset('assets/distancias_clientes.json');
      expect(distance.isLoaded, isFalse);
      expect(distance.lookupKm('WALMART QUILICURA', 'San Antonio'), isNull);
    });
  });

  group('B09A — Contratos de configuración, firma release, AndroidManifest, Web, OTA y rebranding', () {
    test('android/app/build.gradle.kts configura cl.heirlog.tms, R8, shrinkResources y firma desde key.properties sin fallback debug', () {
      final gradle = File('android/app/build.gradle.kts').readAsStringSync();

      expect(gradle, contains('namespace = "cl.heirlog.tms"'));
      expect(gradle, contains('applicationId = "cl.heirlog.tms"'));
      expect(gradle, isNot(contains('cl.medlog.bitacora.bitacora')));
      expect(gradle, contains('isMinifyEnabled = true'));
      expect(gradle, contains('isShrinkResources = true'));
      expect(gradle, contains('key.properties'));
      expect(gradle, contains('signingConfigs'));
      expect(gradle, contains('create("release")'));
      expect(gradle, contains('GradleException'));
      expect(gradle, isNot(contains('signingConfigs.getByName("debug")')));
    });

    test('MainActivity.kt reubicado en cl.heirlog.tms y plantilla android/key.properties.example sin secretos', () {
      final newMain = File('android/app/src/main/kotlin/cl/heirlog/tms/MainActivity.kt');
      expect(newMain.existsSync(), isTrue);
      expect(newMain.readAsStringSync(), contains('package cl.heirlog.tms'));
      expect(Directory('android/app/src/main/kotlin/cl/medlog').existsSync(), isFalse);

      final exampleFile = File('android/key.properties.example');
      expect(exampleFile.existsSync(), isTrue);
      final exampleContent = exampleFile.readAsStringSync();
      expect(exampleContent, contains('storePassword='));
      expect(exampleContent, contains('keyPassword='));
      expect(exampleContent, contains('keyAlias='));
      expect(exampleContent, contains('storeFile='));
      final gitLsResult = Process.runSync('git', ['ls-files', 'android/key.properties']);
      expect(gitLsResult.exitCode, equals(0));
      expect((gitLsResult.stdout as String).trim(), isEmpty,
          reason: 'android/key.properties nunca debe estar rastreado en Git');
      final gitignoreContent = File('.gitignore').readAsStringSync();
      expect(gitignoreContent, contains('android/key.properties'));

      final proguard = File('android/app/proguard-rules.pro').readAsStringSync();
      expect(proguard, contains('cl.heirlog.tms.**'));
      expect(proguard, contains('BackgroundService'));
      expect(proguard, contains('com.google.gson.**'));
      expect(proguard, contains('okhttp3.**'));
      expect(proguard, contains('sk.fourq.otaupdate.**'));
    });

    test('AndroidManifest.xml endurecido con HEIRLOG TMS, allowBackup=false, usesCleartextTraffic=false, stopWithTask=false y maxSdkVersion=32', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();

      expect(manifest, contains('android:label="HEIRLOG TMS"'));
      expect(manifest, contains('android:allowBackup="false"'));
      expect(manifest, contains('android:usesCleartextTraffic="false"'));
      expect(manifest, contains('android:stopWithTask="false"'));
      expect(manifest, contains('READ_EXTERNAL_STORAGE" android:maxSdkVersion="32"'));
      expect(manifest, contains('WRITE_EXTERNAL_STORAGE" android:maxSdkVersion="32"'));
    });

    test('pubspec.yaml retira los 3 assets privados SEC-012, limpia descripción legacy y actualiza dependencias', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();

      expect(pubspec, isNot(contains('clientes_limpio_mayusculas.txt')));
      expect(pubspec, isNot(contains('clientes_geocercas.csv')));
      expect(pubspec, isNot(contains('distancias_clientes.json')));
      expect(pubspec, isNot(contains('A new Flutter project.')));
      expect(pubspec, contains('HEIRLOG TMS'));
      expect(pubspec, contains('crypto:'));
      expect(pubspec, contains('wakelock_plus:'));
      expect(pubspec, isNot(contains('dartz:')));
      expect(pubspec, isNot(contains('freezed_annotation:')));
      expect(pubspec, isNot(contains('json_annotation:')));
      expect(pubspec, isNot(contains('riverpod_annotation:')));
    });

    test('scripts/publicar_ota.js incluye --obfuscate, --split-debug-info, cálculo sha256 y validación key.properties', () {
      final script = File('scripts/publicar_ota.js').readAsStringSync();

      expect(script, contains('--obfuscate'));
      expect(script, contains('--split-debug-info='));
      expect(script, contains("createHash('sha256')"));
      expect(script, contains('sha256'));
      expect(script, contains('cl.heirlog.tms'));
      expect(script, contains('key.properties'));
      expect(script, contains('isAllowedOtaUrl'));
    });

    test('Rebranding consistente en Web, pantallas principales, CabinNavigatorScreen, AppUpdateService y .gitignore', () {
      final indexHtml = File('web/index.html').readAsStringSync();
      expect(indexHtml, contains('<title>HEIRLOG TMS</title>'));
      expect(indexHtml, isNot(contains('A new Flutter project.')));
      expect(indexHtml, contains('icons/apple-touch-icon-180.png'));
      expect(indexHtml, contains('#181A1F'));
      expect(indexHtml, isNot(contains('<div class="splash-monogram">HT</div>')));
      expect(File('assets/branding/heirlog_icon_1024.png').existsSync(), isTrue);
      expect(File('assets/branding/heirlog_logo_horizontal.png').existsSync(), isTrue);
      expect(File('web/icons/apple-touch-icon-180.png').existsSync(), isTrue);

      final webManifest = jsonDecode(File('web/manifest.json').readAsStringSync()) as Map<String, dynamic>;
      expect(webManifest['name'], equals('HEIRLOG TMS'));
      expect(webManifest['short_name'], equals('HEIRLOG'));
      expect(webManifest['theme_color'], equals('#181A1F'));
      expect(webManifest['background_color'], equals('#181A1F'));
      expect(webManifest['description'].toString(), isNot(contains('A new Flutter project.')));

      final driverScreen =
          File('lib/features/driver/presentation/screens/driver_dashboard_screen.dart').readAsStringSync();
      expect(driverScreen, isNot(contains('v1.1.0')));
      expect(driverScreen, isNot(contains('Bitácora Conductor')));

      final adminScreen =
          File('lib/features/admin/presentation/screens/admin_dashboard_screen.dart').readAsStringSync();
      expect(adminScreen, isNot(contains('powered by Bitácora TMS')));
      expect(adminScreen, isNot(contains('HEIRLOG-TMS v1.0')));

      final cabinScreen =
          File('lib/features/driver/presentation/screens/cabin_navigator_screen.dart').readAsStringSync();
      expect(cabinScreen, contains('WakelockPlus.enable()'));
      expect(cabinScreen, contains('WakelockPlus.disable()'));

      final updateSvc = File('lib/core/services/app_update_service.dart').readAsStringSync();
      expect(updateSvc, isNot(contains('debugPrint(')));
      expect(updateSvc, contains('AppLogger.'));

      final gitignore = File('.gitignore').readAsStringSync();
      expect(gitignore, contains('android/key.properties'));
      expect(gitignore, contains('*.jks'));
      expect(gitignore, contains('*.keystore'));
      expect(gitignore, contains('build/debug-info/'));
      expect(gitignore, contains('assets/clientes_limpio_mayusculas.txt'));
      expect(gitignore, contains('assets/distancias_clientes.json'));
      expect(gitignore, contains('assets/data/clientes_geocercas.csv'));

      final rules = File('firestore.rules').readAsStringSync();
      const header = 'match /app_version/{docId} {';
      final start = rules.indexOf(header);
      expect(start, greaterThan(-1));
      final end = rules.indexOf('\n    }', start + header.length);
      final block = rules.substring(start, end + 6);
      expect(block, contains('allow read: if isSignedIn();'));
      expect(block, contains('isSuperAdmin()'));
      expect(block, contains("'sha256'"));
      expect(block, contains("'packageId'"));
    });
  });
}

