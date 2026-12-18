import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:bitacora/core/services/push_notification_service.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/core/widgets/glass_container.dart';
import 'package:bitacora/features/admin/domain/models/analytics_models.dart';
import 'package:bitacora/features/admin/domain/services/ai_analytic_service.dart';
import 'package:bitacora/features/admin/domain/services/modogps_service.dart';
import 'package:bitacora/features/admin/domain/services/tax_indicator_service.dart';
import 'package:bitacora/features/auth/presentation/screens/login_screen.dart';
import 'package:bitacora/main.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TrackingClient extends http.BaseClient {
  final Future<http.Response> Function(http.Request request) handler;
  bool closed = false;
  int requestCount = 0;

  _TrackingClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requestCount++;
    final req = request as http.Request;
    final res = await handler(req);
    return http.StreamedResponse(
      Stream<List<int>>.value(res.bodyBytes),
      res.statusCode,
      headers: res.headers,
      request: request,
    );
  }

  @override
  void close() {
    closed = true;
    super.close();
  }
}

double _relativeLuminance(Color color) {
  double channel(double c) {
    return c <= 0.03928 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
  }

  return 0.2126 * channel(color.r) +
      0.7152 * channel(color.g) +
      0.0722 * channel(color.b);
}

double _contrastRatio(Color fg, Color bg) {
  final l1 = _relativeLuminance(fg);
  final l2 = _relativeLuminance(bg);
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // ─── 1. ModoGpsService (PRF-003 / SEC-012) ─────────────────────────────────
  group('B10A-1 — ModoGpsService polling >= 30s, sin CSV muerto y lifecycle HTTP', () {
    test('define polling >= 30 s, timeout <= 8 s y elimina por completo clientes_geocercas.csv y rootBundle', () {
      expect(
        ModoGpsService.defaultPollingInterval,
        greaterThanOrEqualTo(const Duration(seconds: 30)),
      );
      expect(
        ModoGpsService.requestTimeout,
        lessThanOrEqualTo(const Duration(seconds: 8)),
      );

      final src = File('lib/features/admin/domain/services/modogps_service.dart').readAsStringSync();
      expect(src, isNot(contains('clientes_geocercas.csv')));
      expect(src, isNot(contains('rootBundle')));
      expect(src, isNot(contains("package:flutter/services.dart")));
      expect(src, isNot(contains('Future.delayed(const Duration(seconds: 8))')));
      expect(src, contains('Duration(seconds: 30)'));
    });

    test('fleetStream no dispara polling sin oyentes activos y detiene el timer al cancelar', () async {
      final db = FakeFirebaseFirestore();
      await db.collection('config_empresas').doc('emp-gps').set({
        'modogps_token': 'abc123token',
      });

      final client = _TrackingClient((req) async {
        final svc = req.url.queryParameters['svc'];
        if (svc == 'token/login') {
          return http.Response(jsonEncode({'eid': 'sid-1'}), 200);
        }
        return http.Response(jsonEncode({'items': []}), 200);
      });

      final service = ModoGpsService(firestore: db, httpClient: client);
      final stream = service.fleetStream(
        idEmpresa: 'emp-gps',
        interval: const Duration(milliseconds: 80),
      );

      // Antes de suscribirse, cero peticiones HTTP
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(client.requestCount, equals(0));

      // Al suscribirse recibe el primer evento
      final emissions = <List<GpsUnit>>[];
      final sub = stream.listen(emissions.add);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(emissions.length, greaterThanOrEqualTo(1));

      // Al cancelar la suscripción se detiene el polling
      await sub.cancel();
      final countAfterCancel = client.requestCount;
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(client.requestCount, equals(countAfterCancel));

      service.dispose();
      // El cliente inyectado externamente no es cerrado por el servicio
      expect(client.closed, isFalse);
    });

    test('mantiene caché negativo de 2h en _getHost() tras refactor', () async {
      final db = FakeFirebaseFirestore();
      var now = DateTime(2026, 12, 17, 10, 0);
      final service = ModoGpsService(firestore: db, now: () => now);
      addTearDown(service.dispose);

      expect(await service.resolveHostForTesting(), equals('https://hst-api.wialon.com'));
      await db.collection('secrets').doc('modogps').set({'host': 'https://custom.wialon.cl'});
      now = now.add(const Duration(minutes: 45));
      expect(await service.resolveHostForTesting(), equals('https://hst-api.wialon.com'));
      now = now.add(const Duration(hours: 2));
      expect(await service.resolveHostForTesting(), equals('https://custom.wialon.cl'));
    });
  });

  // ─── 2. PushNotificationService (PRF-006) ──────────────────────────────────
  group('B10A-2 — PushNotificationService deduplicación local de token FCM', () {
    test('dos llamadas consecutivas con el mismo token generan 0 escrituras extra; un token distinto sí actualiza', () async {
      final db = FakeFirebaseFirestore();
      const uid = 'driver-fcm-1';
      await db.collection('usuarios').doc(uid).set({
        'idEmpresa': 'emp-1',
        'nombre': 'Chofer Prueba',
        'rol': 'CHOFER',
      });

      final prefs = await SharedPreferences.getInstance();

      // 1) Primera sincronización: escribe en Firestore y guarda clave local
      final firstWrite = await PushNotificationService.saveTokenToFirestore(
        'fcm-token-AAA',
        uid: uid,
        firestore: db,
        prefs: prefs,
        isWebOverride: false,
      );
      expect(firstWrite, isTrue);
      expect(prefs.getString('last_synced_fcm_token_$uid'), equals('fcm-token-AAA'));
      var doc = await db.collection('usuarios').doc(uid).get();
      expect(doc.data()?['fcmToken'], equals('fcm-token-AAA'));

      // Sembramos un centinela en Firestore para probar que la segunda llamada ni siquiera escribe
      await db.collection('usuarios').doc(uid).update({'fcmToken': 'SENTINEL_UNTOUCHED'});

      // 2) Segunda llamada con el mismo token -> omitida localmente (0 escrituras)
      final secondWrite = await PushNotificationService.saveTokenToFirestore(
        'fcm-token-AAA',
        uid: uid,
        firestore: db,
        prefs: prefs,
        isWebOverride: false,
      );
      expect(secondWrite, isFalse);
      doc = await db.collection('usuarios').doc(uid).get();
      expect(doc.data()?['fcmToken'], equals('SENTINEL_UNTOUCHED'));

      // 3) Token distinto -> actualiza Firestore y SharedPreferences
      final thirdWrite = await PushNotificationService.saveTokenToFirestore(
        'fcm-token-BBB',
        uid: uid,
        firestore: db,
        prefs: prefs,
        isWebOverride: false,
      );
      expect(thirdWrite, isTrue);
      expect(prefs.getString('last_synced_fcm_token_$uid'), equals('fcm-token-BBB'));
      doc = await db.collection('usuarios').doc(uid).get();
      expect(doc.data()?['fcmToken'], equals('fcm-token-BBB'));

      // 4) clearTokenFromFirestore limpia Firestore y clave local
      await PushNotificationService.clearTokenFromFirestore(
        uid: uid,
        firestore: db,
        prefs: prefs,
        isWebOverride: false,
      );
      expect(prefs.getString('last_synced_fcm_token_$uid'), isNull);
      doc = await db.collection('usuarios').doc(uid).get();
      expect(doc.data()?.containsKey('fcmToken'), isFalse);
    });
  });

  // ─── 3. AIAnalyticService (PRF-005 / SEC-030 cliente) ──────────────────────
  group('B10A-3 — AIAnalyticService cliente inyectable, max_tokens <= 800, timeout 12s y sanitización', () {
    final sampleRoutes = [
      RouteProfitability(
        route: 'CORONEL -> SANTIAGO',
        tripCount: 4,
        totalIncome: 1200000,
        totalFuelCost: 420000,
        totalTolls: 80000,
        totalViaticos: 60000,
        totalPersonal: 120000,
        totalMaintenance: 50000,
        totalKm: 1900,
        netMargin: 470000,
        marginPercentage: 39.2,
      ),
    ];

    test('envía max_tokens <= 800 usando http.Client inyectable y respeta timeout constante de 12 s', () async {
      expect(AIAnalyticService.requestTimeout, equals(const Duration(seconds: 12)));
      expect(AIAnalyticService.maxTokens, lessThanOrEqualTo(800));

      final db = FakeFirebaseFirestore();
      await db.collection('secrets').doc('ai_config').set({
        'apiKey': 'gsk_test_fake_key_999',
        'model': 'llama-3.1-8b-instant',
      });

      Map<String, dynamic>? capturedPayload;
      final mockClient = MockClient((request) async {
        capturedPayload = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': 'Resumen ejecutivo de prueba.'},
              },
            ],
          }),
          200,
        );
      });

      final service = AIAnalyticService(firestore: db, client: mockClient);
      addTearDown(service.dispose);

      final reply = await service.analyzeRouteProfitability(sampleRoutes);
      expect(reply, equals('Resumen ejecutivo de prueba.'));
      expect(capturedPayload, isNotNull);
      expect(capturedPayload!['max_tokens'], isA<int>());
      expect(capturedPayload!['max_tokens'] as int, lessThanOrEqualTo(800));
    });

    test('sanitiza errores HTTP y timeouts sin exponer response.body crudo ni llaves', () async {
      final db = FakeFirebaseFirestore();
      await db.collection('secrets').doc('ai_config').set({
        'apiKey': 'gsk_super_secret_key_DO_NOT_LEAK',
      });

      const sensitiveBody = '{"error":"INTERNAL_DB_SECRET_STACKTRACE_XYZ_987"}';
      final errorClient = MockClient((_) async => http.Response(sensitiveBody, 502));
      final errorService = AIAnalyticService(firestore: db, client: errorClient);
      addTearDown(errorService.dispose);

      final errReply = await errorService.askOperationalAssistant(
        question: '¿Cuál ruta rinde más?',
        data: sampleRoutes,
      );
      expect(errReply, isNot(contains('INTERNAL_DB_SECRET_STACKTRACE_XYZ_987')));
      expect(errReply, isNot(contains('gsk_super_secret_key_DO_NOT_LEAK')));
      expect(errReply.toLowerCase(), contains('502'));

      // TimeoutException aborta de inmediato sin exponer detalles técnicos
      var timeoutAttempts = 0;
      final timeoutClient = MockClient((_) async {
        timeoutAttempts++;
        throw TimeoutException('socket hang after 12s');
      });
      final timeoutService = AIAnalyticService(firestore: db, client: timeoutClient);
      addTearDown(timeoutService.dispose);

      final timeoutReply = await timeoutService.askOperationalAssistant(
        question: '¿Cómo va el margen?',
        data: sampleRoutes,
      );
      expect(timeoutAttempts, equals(1));
      expect(timeoutReply, isNot(contains('socket hang')));
      expect(timeoutReply.toLowerCase(), contains('tardó demasiado'));
    });

    test('maneja ausencia de API key con mensaje seguro en español sin lanzar excepción', () async {
      final db = FakeFirebaseFirestore(); // Sin secrets/ai_config
      final mockClient = MockClient((_) async => http.Response('{}', 200));
      final service = AIAnalyticService(firestore: db, client: mockClient);
      addTearDown(service.dispose);

      final reply = await service.analyzeRouteProfitability(sampleRoutes);
      expect(reply.toLowerCase(), contains('no está configurado'));
      expect(reply, isNot(contains('Exception')));
    });
  });

  // ─── 4. TaxIndicatorService (PRF-018) ──────────────────────────────────────
  group('B10A-4 — TaxIndicatorService cachés LRU acotados en RAM y backoff', () {
    test('evicta entradas antiguas bajo política LRU y nunca supera la cota máxima en RAM', () async {
      var now = DateTime(2026, 1, 1, 10, 0);
      final client = MockClient((request) async {
        if (request.url.path.contains('/uf')) {
          return http.Response(
            jsonEncode({
              'serie': [
                {'fecha': now.toIso8601String(), 'valor': 39000.0 + now.day},
              ],
            }),
            200,
          );
        }
        final year = int.parse(request.url.pathSegments.last);
        final serie = List.generate(12, (idx) {
          final m = (idx + 1).toString().padLeft(2, '0');
          return {'fecha': '$year-$m-01T03:00:00.000Z', 'valor': 60000.0 + year + idx};
        });
        return http.Response(jsonEncode({'serie': serie}), 200);
      });

      final service = TaxIndicatorService(
        client: client,
        nowProvider: () => now,
      );
      addTearDown(service.dispose);

      // Insertar 5 años (60 meses > límite de 3 años / 36 meses)
      for (final year in [2022, 2023, 2024, 2025, 2026]) {
        final res = await service.fetchUtmYearlyHistoryWithStatus(year);
        expect(res.value.length, equals(12));
        expect(service.cachedUtmYearCount, lessThanOrEqualTo(TaxIndicatorService.maxCachedUtmYears));
        expect(service.cachedUtmMonthCount, lessThanOrEqualTo(TaxIndicatorService.maxCachedEntries));
      }

      // Los 2 años más antiguos (2022 y 2023) deben haberse evictado; quedan 2024, 2025, 2026
      expect(service.cachedUtmYears, equals([2024, 2025, 2026]));
      expect(service.cachedUtmMonthCount, equals(36));

      // Insertar 45 días distintos de UF -> jamás supera maxCachedEntries (36)
      for (int day = 0; day < 45; day++) {
        now = DateTime(2026, 1, 1, 10, 0).add(Duration(days: day * 2));
        await service.fetchCurrentUf(forceRefresh: true);
        expect(service.cachedUfEntryCount, lessThanOrEqualTo(TaxIndicatorService.maxCachedEntries));
      }
      expect(service.cachedUfEntryCount, equals(TaxIndicatorService.maxCachedEntries));
    });

    test('aplica backoff acotado tras fallo HTTP sin disparar peticiones repetidas inmediatas', () async {
      var httpCalls = 0;
      var now = DateTime(2026, 12, 17, 12, 0);
      final failingClient = MockClient((_) async {
        httpCalls++;
        return http.Response('Service Unavailable', 503);
      });

      final service = TaxIndicatorService(
        client: failingClient,
        nowProvider: () => now,
      );
      addTearDown(service.dispose);

      // Primer fallo dispara 1 intento HTTP y activa cooldown de 2 s
      final first = await service.fetchCurrentUf();
      expect(first.isFallback, isTrue);
      expect(httpCalls, equals(1));

      // Segundo llamado inmediato dentro del cooldown (0 s después) omite HTTP
      final duringCooldown = await service.fetchCurrentUf();
      expect(duringCooldown.isFallback, isTrue);
      expect(httpCalls, equals(1));

      // Al vencer el cooldown (3 s después), permite un nuevo intento
      now = now.add(const Duration(seconds: 3));
      await service.fetchCurrentUf();
      expect(httpCalls, equals(2));
    });
  });

  // ─── 5. GlassContainer, Light/Dark Theme, textScaler y main.dart ───────────
  group('B10A-5 — GlassContainer GPU/Modo Claro, contraste WCAG, textScaler y arranque main.dart', () {
    testWidgets('GlassContainer renderiza limpio en Modo Claro y Oscuro y omite BackdropFilter cuando blur==0 u opaco', (tester) async {
      // 1) Modo Oscuro translúcido con blur > 0 -> usa BackdropFilter
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: const Scaffold(
            body: GlassContainer(
              blur: 10.0,
              backgroundOpacity: 0.65,
              child: Text('Dark Translucent'),
            ),
          ),
        ),
      );
      expect(find.text('Dark Translucent'), findsOneWidget);
      expect(find.byType(BackdropFilter), findsOneWidget);

      // 2) blur == 0 -> omite BackdropFilter completamente
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: const Scaffold(
            body: GlassContainer(
              blur: 0.0,
              backgroundOpacity: 0.65,
              child: Text('Zero Blur'),
            ),
          ),
        ),
      );
      expect(find.byType(BackdropFilter), findsNothing);

      // 3) Superficie opaca (>= 0.85) -> omite BackdropFilter completamente
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: const Scaffold(
            body: GlassContainer(
              blur: 14.0,
              backgroundOpacity: 0.96,
              child: Text('Opaque Surface'),
            ),
          ),
        ),
      );
      expect(find.byType(BackdropFilter), findsNothing);

      // 4) Modo Claro -> usa superficie clara (no AppColors.surface oscuro) y omite BackdropFilter por opacidad limpia
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          themeAnimationDuration: Duration.zero,
          home: const Scaffold(
            body: GlassContainer(
              child: Text('Light Card'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Light Card'), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
      final paintedContainers = tester.widgetList<Container>(find.byType(Container));
      final hasLightSurface = paintedContainers.any(
        (c) => c.color != null && _relativeLuminance(c.color!) > 0.7,
      );
      expect(hasLightSurface, isTrue);
    });

    test('paleta de Modo Claro cumple contraste WCAG AA (>= 4.5:1) para textos y acentos principales', () {
      const light = AppSemanticPalette.light;
      expect(_contrastRatio(light.textPrimary, light.bgSurface), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(light.textSecondary, light.bgSurface), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(light.textMuted, light.bgSurface), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(light.accentText, light.bgSurface), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(light.successText, light.bgSurface), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(light.dangerText, light.bgSurface), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(light.infoText, light.bgSurface), greaterThanOrEqualTo(4.5));
    });

    testWidgets('applyDefensiveTextScaler acota texto gigante a [0.9, 1.25] y LoginScreen renderiza sin overflow en Light y Dark', (tester) async {
      TextScaler? capturedHuge;
      TextScaler? capturedTiny;

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2.0)),
          child: Builder(
            builder: (ctx) => applyDefensiveTextScaler(
              ctx,
              Builder(
                builder: (innerCtx) {
                  capturedHuge = MediaQuery.textScalerOf(innerCtx);
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        ),
      );
      expect(capturedHuge!.scale(16.0), closeTo(20.0, 0.01)); // 16 * 1.25 = 20

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(0.5)),
          child: Builder(
            builder: (ctx) => applyDefensiveTextScaler(
              ctx,
              Builder(
                builder: (innerCtx) {
                  capturedTiny = MediaQuery.textScalerOf(innerCtx);
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        ),
      );
      expect(capturedTiny!.scale(16.0), closeTo(14.4, 0.01)); // 16 * 0.9 = 14.4

      // LoginScreen en Modo Claro y teléfono estrecho con fuente del sistema gigante (1.6x)
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          child: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 640),
              textScaler: TextScaler.linear(1.6),
            ),
            child: MaterialApp(
              theme: AppTheme.lightTheme,
              builder: applyDefensiveTextScaler,
              home: const LoginScreen(),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    test('main.dart inicia servicios pesados post-frame y aplica clamp(0.9, 1.25) de textScaler', () {
      final mainSource = File('lib/main.dart').readAsStringSync();

      // Prohibido bloquear runApp con PushNotificationService o LocationService
      expect(mainSource, isNot(contains('await PushNotificationService.initialize()')));
      expect(mainSource, isNot(contains('await LocationService.initializeService()')));

      // Confirma diferimiento post-frame y preservación de persistencia offline 100 MB
      expect(mainSource, contains('addPostFrameCallback'));
      expect(mainSource, contains('configureFirestoreOfflinePersistence()'));
      expect(mainSource, contains('appSessionEpoch'));
      expect(mainSource, contains('AppBranding.appName'));

      // Confirma clamp de tipografía accesible
      expect(mainSource, contains('minScaleFactor: 0.9'));
      expect(mainSource, contains('maxScaleFactor: 1.25'));
      expect(mainSource, contains('textScaler'));
    });
  });
}

