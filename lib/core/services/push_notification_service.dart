import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter/foundation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../utils/app_logger.dart';
import '../../firebase_options.dart';

/// Top-level background message handler para Firebase Cloud Messaging.
/// Se ejecuta cuando la app está en segundo plano o completamente cerrada.
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  } catch (_) {
    // Si ya fue inicializado, continuar
  }

  AppLogger.d('FCM Background: mensaje recibido');
  final notification = message.notification;
  final title = notification?.title ?? message.data['title'] ?? 'Bitácora TMS';
  final body = notification?.body ?? message.data['body'] ?? '';

  if (title.isNotEmpty || body.isNotEmpty) {
    await PushNotificationService.showCustomNotification(
      id: notification?.hashCode ?? DateTime.now().millisecondsSinceEpoch ~/ 1000,
      title: title,
      body: body,
    );
  }
}

/// Política pura y testeable de visibilidad de descarga `.apk` y textos Web/PWA (`0A.3`).
///
/// Suprime cualquier aviso o enlace de descarga `.apk` en navegadores/PWA Apple
/// (`iOS` iPhone y `iPadOS`/`macOS` Safari en modo escritorio), evitando ofrecer
/// instaladores Android incompatibles a usuarios de iPhone o iPad.
class WebPlatformApkPolicy {
  WebPlatformApkPolicy._();

  /// `true` cuando el cliente corre en Web sobre plataforma Apple (iPhone, iPad o Mac).
  static bool isAppleWeb({
    bool? isWebOverride,
    TargetPlatform? platformOverride,
  }) {
    final web = isWebOverride ?? kIsWeb;
    if (!web) return false;
    final platform = platformOverride ?? defaultTargetPlatform;
    return platform == TargetPlatform.iOS || platform == TargetPlatform.macOS;
  }

  /// `true` únicamente cuando corresponde ofrecer descarga de `.apk` Android desde Web
  /// (navegador Android o escritorio Windows/Linux; jamás en iOS/iPadOS/macOS ni en app nativa).
  static bool shouldShowApkDownloadPrompt({
    bool? isWebOverride,
    TargetPlatform? platformOverride,
  }) {
    final web = isWebOverride ?? kIsWeb;
    if (!web) return false;
    return !isAppleWeb(isWebOverride: web, platformOverride: platformOverride);
  }

  /// Título de la tarjeta informativa de plataforma en el menú lateral de Cabina.
  static String platformCardTitle({
    bool? isWebOverride,
    TargetPlatform? platformOverride,
  }) {
    final web = isWebOverride ?? kIsWeb;
    final platform = platformOverride ?? defaultTargetPlatform;
    if (web) {
      return platform == TargetPlatform.iOS
          ? 'Acceso Web / PWA (iOS)'
          : 'Acceso Web / PWA';
    }
    return platform == TargetPlatform.iOS
        ? 'App Nativa iOS'
        : 'APK Nativa Android';
  }

  /// Descripción de la tarjeta informativa de plataforma en el menú lateral de Cabina.
  static String platformCardDescription({
    bool? isWebOverride,
    TargetPlatform? platformOverride,
  }) {
    final web = isWebOverride ?? kIsWeb;
    if (web) {
      if (isAppleWeb(isWebOverride: web, platformOverride: platformOverride)) {
        return 'Estás conectado en modo Web / PWA. Para experiencia a pantalla completa y avisos del navegador, añádela a tu pantalla de inicio.';
      }
      return 'Estás conectado desde el navegador. Para habilitar GPS continuo en segundo plano y alertas con altavoz, instala la APK.';
    }
    return 'Instalación nativa con motor GPS en segundo plano y alertas prioritarias activas.';
  }
}

/// Resultado de la verificación de alertas y sonidos
class PushTestResult {
  final bool isWeb;
  final bool success;
  final String message;
  final String? error;
  final bool canDownloadAndroidApk;

  const PushTestResult({
    required this.isWeb,
    required this.success,
    required this.message,
    this.error,
    this.canDownloadAndroidApk = false,
  });
}

class PushNotificationService {
  static final FirebaseMessaging _messaging = FirebaseMessaging.instance;
  static final FlutterLocalNotificationsPlugin _localNotificationsPlugin =
      FlutterLocalNotificationsPlugin();

  static bool _initialized = false;

  /// Canal oficial de alta prioridad para notificaciones push de operación (Cloud Functions v2).
  static const String operacionChannelId = 'heirlog_operacion';

  /// Tópico OTA exclusivo para dispositivos Android (`cl.heirlog.tms`).
  static const String otaAndroidTopic = 'heirlog_ota_android';

  /// Clave de deduplicación local del token FCM en `SharedPreferences` (`PRF-006`).
  static String syncedTokenPrefsKey(String uid) => 'last_synced_fcm_token_$uid';

  static Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    try {
      // 1. Configurar notificaciones locales
      const AndroidInitializationSettings initializationSettingsAndroid =
          AndroidInitializationSettings('@mipmap/ic_launcher');
      const InitializationSettings initializationSettings =
          InitializationSettings(android: initializationSettingsAndroid);
      await _localNotificationsPlugin.initialize(settings: initializationSettings);

      // 2. Crear NotificationChannel v4 de alta prioridad en Android con tono binaural
      final androidImplementation = _localNotificationsPlugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      if (androidImplementation != null) {
        // Canal oficial de alta prioridad para operación (app cerrada / Xiaomi HyperOS)
        await androidImplementation.createNotificationChannel(
          const AndroidNotificationChannel(
            operacionChannelId,
            'Operación HEIRLOG TMS',
            description:
                'Canal de máxima prioridad para viajes asignados, avisos masivos y actualizaciones OTA',
            importance: Importance.max,
            playSound: true,
            enableVibration: true,
          ),
        );

        await androidImplementation.createNotificationChannel(
          const AndroidNotificationChannel(
            'bitacora_binaural_v4',
            'Alertas Inteligentes de Ruta (Binaural 528Hz)',
            description:
                'Canal prioritario para advertencias de romanas, peajes y restricciones con tono binaural 528Hz',
            importance: Importance.max,
            playSound: true,
            sound: RawResourceAndroidNotificationSound('bitacora_alert'),
            enableVibration: true,
          ),
        );

        // Canal legacy v3 para compatibilidad con triggers en la nube ya desplegados
        await androidImplementation.createNotificationChannel(
          const AndroidNotificationChannel(
            'bitacora_binaural_v3',
            'Alertas Operacionales Bitácora TMS',
            description: 'Canal compatible para notificaciones push en segundo plano',
            importance: Importance.max,
            playSound: true,
            sound: RawResourceAndroidNotificationSound('bitacora_alert'),
            enableVibration: true,
          ),
        );

        // Solicitar permisos de notificación explícitos para Android 13+ (API 33+)
        await androidImplementation.requestNotificationsPermission();
      }
    } catch (e) {
      AppLogger.e('FCM: error inicializando notificaciones locales', e);
    }

    try {
      // 3. Solicitar permisos en Firebase Messaging
      final settings = await _messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
        provisional: false,
      );
      AppLogger.d('FCM AuthorizationStatus: ${settings.authorizationStatus}');

      // 4. Mostrar notificaciones como HUD/banner incluso si la app está en primer plano
      await _messaging.setForegroundNotificationPresentationOptions(
        alert: true,
        badge: true,
        sound: true,
      );
    } catch (e) {
      AppLogger.e('FCM: error configurando permisos o presentación foreground', e);
    }

    // 5. Escuchar mensajes en FOREGROUND (Primer plano)
    FirebaseMessaging.onMessage.listen((RemoteMessage message) {
      AppLogger.d('FCM: mensaje recibido en foreground');
      _showLocalNotification(message);
    });

    // 6. Escuchar cuando se refresca el token FCM
    _messaging.onTokenRefresh.listen((token) {
      AppLogger.d('FCM: token refrescado');
      saveTokenToFirestore(token);
    });

    // 7. Sincronización continua de token con FirebaseAuth (deduplicada localmente en SharedPreferences)
    FirebaseAuth.instance.authStateChanges().listen((user) async {
      if (user != null) {
        try {
          AppLogger.d('FCM: usuario autenticado, verificando sincronización de token');
          final token = await _messaging.getToken();
          if (token != null) {
            await saveTokenToFirestore(token, uid: user.uid);
          }
          await subscribeToOtaAndroid();
        } catch (e) {
          AppLogger.e('FCM: error al obtener token', e);
        }
      }
    });
  }

  /// Fuerza la sincronización del token FCM para el usuario actual (usado tras login exitoso)
  static Future<void> syncToken() async {
    try {
      final token = await _messaging.getToken();
      final user = FirebaseAuth.instance.currentUser;
      if (token != null && user != null) {
        await saveTokenToFirestore(token, uid: user.uid);
      }
    } catch (e) {
      AppLogger.e('FCM: error en syncToken', e);
    }
  }

  /// Emite una alerta de prueba en el altavoz / notificación local y sincroniza el token FCM.
  static Future<PushTestResult> testAlertNotification({
    bool? isWebOverride,
    TargetPlatform? platformOverride,
  }) async {
    final isWeb = isWebOverride ?? kIsWeb;
    if (isWeb) {
      final canOfferApk = WebPlatformApkPolicy.shouldShowApkDownloadPrompt(
        isWebOverride: true,
        platformOverride: platformOverride,
      );
      if (!canOfferApk) {
        return const PushTestResult(
          isWeb: true,
          success: true,
          canDownloadAndroidApk: false,
          message:
              'ℹ️ Acceso Web / PWA: En Safari / iOS las alertas usan notificaciones del navegador. Añade HEIRLOG TMS a tu pantalla de inicio para experiencia a pantalla completa.',
        );
      }
      return const PushTestResult(
        isWeb: true,
        success: true,
        canDownloadAndroidApk: true,
        message:
            'ℹ️ Acceso Web / PWA: Las notificaciones nativas en segundo plano y tonos con pantalla bloqueada requieren la APK instalada. Puedes descargar la APK oficial desde el menú.',
      );
    }

    try {
      final androidImpl = _localNotificationsPlugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      if (androidImpl != null) {
        final areEnabled = await androidImpl.areNotificationsEnabled();
        if (areEnabled == false) {
          final granted = await androidImpl.requestNotificationsPermission();
          if (granted != true) {
            return const PushTestResult(
              isWeb: false,
              success: false,
              message: '⚠️ Permiso de notificaciones deshabilitado en Android. Actívalas en Ajustes > Aplicaciones > HEIRLOG-TMS.',
            );
          }
        }

        // Intentar registrar canal prioritario con tono bitacora_alert
        try {
          await androidImpl.createNotificationChannel(
            const AndroidNotificationChannel(
              'bitacora_binaural_v4',
              'Alertas Inteligentes de Ruta (Binaural 528Hz)',
              description:
                  'Canal prioritario para advertencias de romanas, peajes y restricciones con tono binaural 528Hz',
              importance: Importance.max,
              playSound: true,
              sound: RawResourceAndroidNotificationSound('bitacora_alert'),
              enableVibration: true,
            ),
          );
        } catch (channelErr) {
          AppLogger.e('FCM: canal con sonido personalizado falló, usando sonido estándar', channelErr);
          await androidImpl.createNotificationChannel(
            const AndroidNotificationChannel(
              'bitacora_binaural_v4',
              'Alertas Inteligentes de Ruta (Binaural 528Hz)',
              description:
                  'Canal prioritario para advertencias de romanas, peajes y restricciones',
              importance: Importance.max,
              playSound: true,
              enableVibration: true,
            ),
          );
        }
      }

      await showCustomNotification(
        id: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        title: '🔔 Alerta Bitácora TMS (Nativo)',
        body: 'Altavoz y canal binaural 528Hz activo. Notificación de alta prioridad verificada en tu Android.',
      );
      await syncToken();
      return const PushTestResult(
        isWeb: false,
        success: true,
        message: '✓ Alerta binaural emitida al altavoz (APK Android Nativa Activa).',
      );
    } catch (e) {
      AppLogger.e('FCM: error en testAlertNotification', e);
      return PushTestResult(
        isWeb: false,
        success: false,
        message: 'No se pudo emitir la alerta sonora en el dispositivo.',
        error: e.toString(),
      );
    }
  }

  /// Persiste el token FCM en `usuarios/{uid}` únicamente si difiere del último token
  /// sincronizado localmente en `SharedPreferences` (`last_synced_fcm_token_$uid`, `PRF-006`).
  /// Si coincide, omite completamente la lectura y escritura en Firestore y retorna `false`.
  static Future<bool> saveTokenToFirestore(
    String token, {
    String? uid,
    FirebaseFirestore? firestore,
    SharedPreferences? prefs,
    bool? isWebOverride,
  }) async {
    final cleanToken = token.trim();
    final targetUid = (uid ?? FirebaseAuth.instance.currentUser?.uid ?? '').trim();
    if (cleanToken.isEmpty || targetUid.isEmpty) {
      AppLogger.d('FCM: no hay usuario autenticado o token válido para asociar todavía.');
      return false;
    }

    final prefsKey = syncedTokenPrefsKey(targetUid);
    SharedPreferences? storage = prefs;
    try {
      storage ??= await SharedPreferences.getInstance();
      final lastSynced = storage.getString(prefsKey);
      if (lastSynced == cleanToken) {
        AppLogger.d('FCM: token sin cambios en caché local, omitiendo acceso a Firestore.');
        return false;
      }
    } catch (e) {
      AppLogger.e('FCM: error leyendo caché local de token', e);
    }

    try {
      final db = firestore ?? FirebaseFirestore.instance;
      final docRef = db.collection('usuarios').doc(targetUid);
      final docSnap = await docRef.get();
      final idEmpresa = (docSnap.data()?['idEmpresa'] as String? ?? '').trim();
      // SEC-017: jamás crear documentos `usuarios/{uid}` prematuramente antes de /register-profile
      if (!docSnap.exists || idEmpresa.isEmpty) {
        AppLogger.d('FCM: omitiendo guardado de token (perfil incompleto o sin empresa).');
        return false;
      }

      final useWebPayload = isWebOverride ?? kIsWeb;
      final payload = useWebPayload
          ? <String, dynamic>{
              'fcmTokenWeb': cleanToken,
              'fcmWebUpdatedAt': FieldValue.serverTimestamp(),
            }
          : <String, dynamic>{
              'fcmToken': cleanToken,
              'fcmUpdatedAt': FieldValue.serverTimestamp(),
              'platform': defaultTargetPlatform.name,
            };
      await docRef.update(payload);
      try {
        await storage?.setString(prefsKey, cleanToken);
      } catch (e) {
        AppLogger.e('FCM: error guardando caché local de token', e);
      }
      AppLogger.d('FCM: token (${useWebPayload ? "Web" : "Móvil"}) actualizado en Firestore.');
      return true;
    } catch (e) {
      AppLogger.e('FCM: error al actualizar token en Firestore', e);
      return false;
    }
  }

  /// Limpia el token FCM en caché local y en Firestore antes de cerrar sesión (`SEC-015`, `PRF-006`).
  static Future<void> clearTokenFromFirestore({
    String? uid,
    FirebaseFirestore? firestore,
    SharedPreferences? prefs,
    bool? isWebOverride,
  }) async {
    final targetUid = (uid ?? FirebaseAuth.instance.currentUser?.uid ?? '').trim();
    if (targetUid.isEmpty) return;

    try {
      final storage = prefs ?? await SharedPreferences.getInstance();
      await storage.remove(syncedTokenPrefsKey(targetUid));
    } catch (e) {
      AppLogger.e('FCM: error limpiando caché local de token', e);
    }

    try {
      final db = firestore ?? FirebaseFirestore.instance;
      final docRef = db.collection('usuarios').doc(targetUid);
      final docSnap = await docRef.get();
      if (!docSnap.exists) return;
      final useWebPayload = isWebOverride ?? kIsWeb;
      final payload = useWebPayload
          ? <String, dynamic>{
              'fcmTokenWeb': FieldValue.delete(),
              'fcmWebUpdatedAt': FieldValue.serverTimestamp(),
            }
          : <String, dynamic>{
              'fcmToken': FieldValue.delete(),
              'fcmUpdatedAt': FieldValue.serverTimestamp(),
            };
      await docRef.update(payload);
      AppLogger.d('FCM: token eliminado de Firestore en cierre de sesión.');
    } catch (e) {
      AppLogger.e('FCM: error al limpiar token en cierre de sesión', e);
    }

    await unsubscribeFromOtaAndroid();
  }

  static void _showLocalNotification(RemoteMessage message) {
    final notification = message.notification;
    final title = notification?.title ?? message.data['title'] ?? 'Bitácora TMS';
    final body = notification?.body ?? message.data['body'] ?? '';

    if (title.isNotEmpty || body.isNotEmpty) {
      showCustomNotification(
        id: notification?.hashCode ?? DateTime.now().millisecondsSinceEpoch ~/ 1000,
        title: title,
        body: body,
      );
    }
  }

  /// Canal exclusivo con sonido armónico binaural propio de Bitácora TMS (v4 limpio)
  static final AndroidNotificationDetails _binauralAlertChannel = AndroidNotificationDetails(
    'bitacora_binaural_v4',
    'Alertas Inteligentes de Ruta (Binaural 528Hz)',
    channelDescription:
        'Canal prioritario para advertencias de romanas, peajes y restricciones con tono binaural 528Hz',
    importance: Importance.max,
    priority: Priority.high,
    icon: '@mipmap/ic_launcher',
    enableVibration: true,
    vibrationPattern: Int64List.fromList([0, 250, 150, 400]),
    playSound: true,
    sound: const RawResourceAndroidNotificationSound('bitacora_alert'),
    audioAttributesUsage: AudioAttributesUsage.notification,
  );

  /// Dispara una alerta sonora y visual que activa la pantalla y suena fuerte con el tono binaural
  static Future<void> showCustomNotification({
    required int id,
    required String title,
    required String body,
  }) async {
    try {
      final NotificationDetails platformChannelSpecifics = NotificationDetails(
        android: _binauralAlertChannel,
      );

      await _localNotificationsPlugin.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: platformChannelSpecifics,
      );
    } catch (e) {
      AppLogger.e('FCM: falló notificación con sonido personalizado, usando sonido estándar', e);
      const fallbackDetails = NotificationDetails(
        android: AndroidNotificationDetails(
          'bitacora_general_alerts',
          'Alertas Bitácora TMS',
          channelDescription: 'Canal general de notificaciones',
          importance: Importance.max,
          priority: Priority.high,
          playSound: true,
          enableVibration: true,
        ),
      );
      await _localNotificationsPlugin.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: fallbackDetails,
      );
    }
  }

  /// Suscribe el dispositivo al tópico de la empresa para Avisos Masivos ($0 de costo y 0 lecturas)
  static Future<void> subscribeToCompanyAnnouncements(String companyId) async {
    if (kIsWeb || companyId.trim().isEmpty) return;
    try {
      final topic = 'empresa_${companyId.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')}_avisos';
      await _messaging.subscribeToTopic(topic);
      AppLogger.d('FCM: suscrito al tópico de avisos de empresa.');
    } catch (e) {
      AppLogger.e('FCM: error al suscribir a tópico', e);
    }
  }

  /// Desuscribe el dispositivo del tópico de avisos al cerrar sesión (`SEC-015`).
  static Future<void> unsubscribeFromCompanyAnnouncements(String companyId) async {
    if (kIsWeb || companyId.trim().isEmpty) return;
    try {
      final topic = 'empresa_${companyId.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')}_avisos';
      await _messaging.unsubscribeFromTopic(topic);
      AppLogger.d('FCM: desuscrito del tópico de avisos de empresa.');
    } catch (e) {
      AppLogger.e('FCM: error al desuscribir de tópico', e);
    }
  }

  /// Suscribe al tópico OTA exclusivamente en Android (`!kIsWeb && TargetPlatform.android`).
  static Future<void> subscribeToOtaAndroid() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _messaging.subscribeToTopic(otaAndroidTopic);
      AppLogger.d('FCM: suscrito al tópico OTA Android.');
    } catch (e) {
      AppLogger.e('FCM: error al suscribir al tópico OTA Android', e);
    }
  }

  /// Desuscribe del tópico OTA Android al cerrar sesión.
  static Future<void> unsubscribeFromOtaAndroid() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _messaging.unsubscribeFromTopic(otaAndroidTopic);
      AppLogger.d('FCM: desuscrito del tópico OTA Android.');
    } catch (e) {
      AppLogger.e('FCM: error al desuscribir del tópico OTA Android', e);
    }
  }
}
