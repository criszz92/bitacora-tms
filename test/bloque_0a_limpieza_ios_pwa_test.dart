import 'dart:io';
import 'dart:typed_data';

import 'package:bitacora/core/services/push_notification_service.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/features/driver/presentation/screens/driver_dashboard_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Bloque 0A.3 — Supresión de aviso naranja .apk en iOS/iPadOS Web/PWA', () {
    test('WebPlatformApkPolicy bloquea cualquier oferta .apk en iOS y iPadOS/macOS Web', () {
      // iPhone Safari / PWA
      expect(
        WebPlatformApkPolicy.isAppleWeb(
          isWebOverride: true,
          platformOverride: TargetPlatform.iOS,
        ),
        isTrue,
      );
      expect(
        WebPlatformApkPolicy.shouldShowApkDownloadPrompt(
          isWebOverride: true,
          platformOverride: TargetPlatform.iOS,
        ),
        isFalse,
      );
      expect(
        WebPlatformApkPolicy.platformCardTitle(
          isWebOverride: true,
          platformOverride: TargetPlatform.iOS,
        ),
        equals('Acceso Web / PWA (iOS)'),
      );
      expect(
        WebPlatformApkPolicy.platformCardDescription(
          isWebOverride: true,
          platformOverride: TargetPlatform.iOS,
        ).toLowerCase(),
        isNot(contains('apk')),
      );

      // iPadOS Safari en modo escritorio / macOS Web
      expect(
        WebPlatformApkPolicy.isAppleWeb(
          isWebOverride: true,
          platformOverride: TargetPlatform.macOS,
        ),
        isTrue,
      );
      expect(
        WebPlatformApkPolicy.shouldShowApkDownloadPrompt(
          isWebOverride: true,
          platformOverride: TargetPlatform.macOS,
        ),
        isFalse,
      );
      expect(
        WebPlatformApkPolicy.platformCardDescription(
          isWebOverride: true,
          platformOverride: TargetPlatform.macOS,
        ).toLowerCase(),
        isNot(contains('apk')),
      );

      // Android Web y escritorio Windows conservan la descarga .apk
      expect(
        WebPlatformApkPolicy.shouldShowApkDownloadPrompt(
          isWebOverride: true,
          platformOverride: TargetPlatform.android,
        ),
        isTrue,
      );
      expect(
        WebPlatformApkPolicy.shouldShowApkDownloadPrompt(
          isWebOverride: true,
          platformOverride: TargetPlatform.windows,
        ),
        isTrue,
      );

      // App nativa (Android o futura iOS) jamás ofrece descarga .apk en el banner Web
      expect(
        WebPlatformApkPolicy.shouldShowApkDownloadPrompt(
          isWebOverride: false,
          platformOverride: TargetPlatform.android,
        ),
        isFalse,
      );
      expect(
        WebPlatformApkPolicy.platformCardTitle(
          isWebOverride: false,
          platformOverride: TargetPlatform.android,
        ),
        equals('APK Nativa Android'),
      );
      expect(
        WebPlatformApkPolicy.platformCardTitle(
          isWebOverride: false,
          platformOverride: TargetPlatform.iOS,
        ),
        equals('App Nativa iOS'),
      );
    });

    test('PushNotificationService.testAlertNotification omite .apk en iOS/iPadOS Web y lo mantiene en Android Web', () async {
      final iosResult = await PushNotificationService.testAlertNotification(
        isWebOverride: true,
        platformOverride: TargetPlatform.iOS,
      );
      expect(iosResult.isWeb, isTrue);
      expect(iosResult.success, isTrue);
      expect(iosResult.canDownloadAndroidApk, isFalse);
      expect(iosResult.message.toLowerCase(), isNot(contains('apk')));
      expect(iosResult.message, contains('Safari / iOS'));

      final ipadDesktopResult = await PushNotificationService.testAlertNotification(
        isWebOverride: true,
        platformOverride: TargetPlatform.macOS,
      );
      expect(ipadDesktopResult.isWeb, isTrue);
      expect(ipadDesktopResult.canDownloadAndroidApk, isFalse);
      expect(ipadDesktopResult.message.toLowerCase(), isNot(contains('apk')));

      final androidWebResult = await PushNotificationService.testAlertNotification(
        isWebOverride: true,
        platformOverride: TargetPlatform.android,
      );
      expect(androidWebResult.isWeb, isTrue);
      expect(androidWebResult.success, isTrue);
      expect(androidWebResult.canDownloadAndroidApk, isTrue);
      expect(androidWebResult.message, contains('APK'));
    });

    testWidgets('DriverPlatformInfoCard oculta aviso/botón naranja .apk en iOS e iPadOS Web/PWA', (tester) async {
      var tapped = false;

      Widget buildCard({
        required bool isWeb,
        required TargetPlatform platform,
        ThemeData? theme,
      }) {
        return MaterialApp(
          theme: theme ?? AppTheme.lightTheme,
          home: Scaffold(
            body: DriverPlatformInfoCard(
              appVersionLabel: 'v1.1.27',
              isWebOverride: isWeb,
              platformOverride: platform,
              onDownloadApk: () => tapped = true,
            ),
          ),
        );
      }

      // 1) iPhone Web/PWA (tema claro)
      await tester.pumpWidget(buildCard(isWeb: true, platform: TargetPlatform.iOS));
      expect(find.text('Acceso Web / PWA (iOS)'), findsOneWidget);
      expect(find.byKey(const Key('driver_download_apk_link')), findsNothing);
      expect(find.textContaining('APK'), findsNothing);
      expect(find.textContaining('pantalla de inicio'), findsOneWidget);

      // 2) iPadOS Safari modo escritorio (tema oscuro)
      await tester.pumpWidget(
        buildCard(
          isWeb: true,
          platform: TargetPlatform.macOS,
          theme: AppTheme.darkTheme,
        ),
      );
      expect(find.text('Acceso Web / PWA'), findsOneWidget);
      expect(find.byKey(const Key('driver_download_apk_link')), findsNothing);
      expect(find.textContaining('APK'), findsNothing);

      // 3) Android Web: sí ofrece descarga oficial y dispara callback
      await tester.pumpWidget(buildCard(isWeb: true, platform: TargetPlatform.android));
      expect(find.byKey(const Key('driver_download_apk_link')), findsOneWidget);
      expect(find.text('Descargar APK Nativo Oficial ➔'), findsOneWidget);
      await tester.tap(find.byKey(const Key('driver_download_apk_link')));
      expect(tapped, isTrue);

      // 4) App nativa Android: sin link de descarga
      await tester.pumpWidget(buildCard(isWeb: false, platform: TargetPlatform.android));
      expect(find.text('APK Nativa Android'), findsOneWidget);
      expect(find.byKey(const Key('driver_download_apk_link')), findsNothing);
    });
  });

  group('Bloque 0A.1 / 0A.2 / 0A.4 — Integridad Despacho limpio y PWA iOS/iPad', () {
    test('DispatchPricingService eliminado y Despacho Central sin panel Sugerido ni labels recortados', () {
      expect(
        File('lib/features/admin/domain/services/dispatch_pricing_service.dart').existsSync(),
        isFalse,
      );

      final dispatchSource = File(
        'lib/features/admin/presentation/views/dispatch_central_view.dart',
      ).readAsStringSync();
      expect(dispatchSource, isNot(contains('DispatchPricingService')));
      expect(dispatchSource, isNot(contains('_buildTariffSuggestionPanel')));
      expect(dispatchSource, contains('floatingLabelStyle:'));
      expect(dispatchSource, contains('isDense: false'));

      final selectorSource = File(
        'lib/features/admin/presentation/widgets/dispatch_route_tariff_selector.dart',
      ).readAsStringSync();
      expect(selectorSource, contains('FloatingLabelBehavior.always'));
      expect(selectorSource, contains('isEmpty: false'));
      expect(selectorSource, contains('isDense: false'));
    });

    test('PWA iOS/iPad: meta tags Safari, ícono PNG 180x180, manifest sin portrait-primary y SW CSP', () {
      final indexHtml = File('web/index.html').readAsStringSync();
      expect(indexHtml, contains('viewport-fit=cover'));
      expect(indexHtml, contains('apple-mobile-web-app-capable'));
      expect(indexHtml, contains('#181A1F'));
      expect(indexHtml, contains('apple-touch-icon-180.png'));
      expect(indexHtml, contains('firebase-messaging-sw.js'));
      expect(indexHtml, isNot(contains('>HT<')));

      final manifest = File('web/manifest.json').readAsStringSync();
      expect(manifest, contains('"orientation": "any"'));
      expect(manifest, isNot(contains('portrait-primary')));
      expect(manifest, contains('icons/apple-touch-icon-180.png'));

      final sw = File('web/firebase-messaging-sw.js').readAsStringSync();
      expect(sw, isNot(contains('importScripts(')));
      expect(sw, contains("addEventListener('push'"));

      final firebaseJson = File('firebase.json').readAsStringSync();
      expect(firebaseJson, contains("worker-src 'self' blob:"));

      // Validar firma PNG y dimensiones exactas 180x180 del apple-touch-icon
      final iconBytes = File('web/icons/apple-touch-icon-180.png').readAsBytesSync();
      expect(iconBytes.length, greaterThan(24));
      // Firma PNG estándar: 89 50 4E 47 0D 0A 1A 0A
      expect(iconBytes.sublist(0, 8), equals([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]));
      final header = ByteData.sublistView(Uint8List.fromList(iconBytes));
      final width = header.getUint32(16, Endian.big);
      final height = header.getUint32(20, Endian.big);
      expect(width, equals(180));
      expect(height, equals(180));
    });
  });
}

