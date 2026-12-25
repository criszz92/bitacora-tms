import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/foundation.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'core/constants/app_branding.dart';
import 'core/theme/app_theme.dart';
import 'core/router/app_router.dart';
import 'core/utils/app_logger.dart';
import 'firebase_options.dart';
import 'features/trips/domain/services/fuzzy_search_service.dart';
import 'features/trips/domain/services/distance_service.dart';
import 'core/services/push_notification_service.dart';
import 'core/services/location_service.dart';
import 'features/auth/presentation/providers/auth_provider.dart';

/// Tamaño acotado de caché offline de Firestore: 100 MB (móvil y Flutter Web — `PRF-026`).
const int kFirestoreOfflineCacheBytes = 100 * 1024 * 1024;

/// Configura persistencia offline explícita con caché acotado de 100 MB en móvil y Web (`PRF-026`).
/// En Flutter Web habilita sincronización multi-pestaña vía IndexedDB (`WebPersistentMultipleTabManager`)
/// sin afectar móvil (`webPersistentTabManager: null`). Envuelto en `try/catch` para degradar de forma
/// segura en navegadores sin soporte multi-pestaña o instancias mock en tests.
bool configureFirestoreOfflinePersistence({
  FirebaseFirestore? firestore,
  int cacheSizeBytes = kFirestoreOfflineCacheBytes,
  bool? isWebOverride,
}) {
  final isWeb = isWebOverride ?? kIsWeb;
  try {
    final db = firestore ?? FirebaseFirestore.instance;
    db.settings = Settings(
      persistenceEnabled: true,
      cacheSizeBytes: cacheSizeBytes,
      webPersistentTabManager:
          isWeb ? const WebPersistentMultipleTabManager() : null,
    );
    return true;
  } catch (_) {
    if (isWeb) {
      try {
        final db = firestore ?? FirebaseFirestore.instance;
        db.settings = Settings(
          persistenceEnabled: true,
          cacheSizeBytes: cacheSizeBytes,
        );
        return true;
      } catch (_) {}
    }
    return false;
  }
}

/// Diferencia la inicialización de servicios pesados (FCM, permisos OS, GPS background y preferencia de tema)
/// al ciclo post-primer-frame para garantizar arranque en frío < 1,5 s incluso sin señal (`PRF-029`).
void _schedulePostFrameServices() {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(_initializePostFrameServices());
  });
}

Future<void> _initializePostFrameServices() async {
  try {
    await AppTheme.themeNotifier.load();
  } catch (e) {
    AppLogger.e('Startup: error cargando preferencia de tema', e);
  }

  if (kIsWeb) return;

  unawaited(
    PushNotificationService.initialize().catchError((Object e, StackTrace _) {
      AppLogger.e('Startup: error diferido en PushNotificationService', e);
    }),
  );
  unawaited(
    LocationService.initializeService().catchError((Object e, StackTrace _) {
      AppLogger.e('Startup: error diferido en LocationService', e);
    }),
  );
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting('es_CL', null);
  Intl.defaultLocale = 'es_CL';

  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );

  // PRF-026: Habilitar caché persistente acotado (100 MB) antes del primer acceso a Firestore
  configureFirestoreOfflinePersistence();

  // Registro síncrono de handler FCM background (no bloquea el primer frame)
  if (!kIsWeb) {
    try {
      FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
    } catch (e) {
      AppLogger.e('Startup: error registrando handler FCM background', e);
    }
  }

  // SEC-012: Catálogos comerciales privados retirados del bundle público.
  // Los servicios se inicializan vacíos y se alimentan desde Firestore por tenant (`idEmpresa`).
  final fuzzyService = FuzzySearchService();
  final distanceService = DistanceService();

  runApp(
    ValueListenableBuilder<int>(
      valueListenable: appSessionEpoch,
      builder: (context, epoch, _) {
        return ProviderScope(
          key: ValueKey<int>(epoch),
          overrides: [
            // Inyectamos las instancias ya inicializadas en el árbol de providers.
            fuzzySearchProvider.overrideWithValue(fuzzyService),
            distanceServiceProvider.overrideWithValue(distanceService),
          ],
          child: const BitacoraApp(),
        );
      },
    ),
  );

  // PRF-029: Inicialización no bloqueante post-frame de FCM, GPS background y tema guardado
  _schedulePostFrameServices();
}

/// Envuelve un subárbol aplicando el clamp defensivo de tipografía accesible (`ARQ-014`)
/// y forzando formato horario de 24 horas (cero AM/PM) en toda la plataforma.
Widget applyDefensiveTextScaler(BuildContext context, Widget? child) {
  final mediaQuery = MediaQuery.of(context);
  final clampedScaler = MediaQuery.textScalerOf(context).clamp(
    minScaleFactor: 0.9,
    maxScaleFactor: 1.25,
  );
  return MediaQuery(
    data: mediaQuery.copyWith(
      textScaler: clampedScaler,
      alwaysUse24HourFormat: true,
    ),
    child: child ?? const SizedBox.shrink(),
  );
}

class BitacoraApp extends ConsumerWidget {
  const BitacoraApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(appRouterProvider);

    return ValueListenableBuilder<ThemeMode>(
      valueListenable: AppTheme.themeNotifier,
      builder: (context, themeMode, _) {
        return MaterialApp.router(
          title: AppBranding.appName,
          locale: const Locale('es', 'CL'),
          supportedLocales: const [
            Locale('es', 'CL'),
            Locale('es'),
          ],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: themeMode,
          routerConfig: router,
          debugShowCheckedModeBanner: false,
          builder: applyDefensiveTextScaler,
        );
      },
    );
  }
}
