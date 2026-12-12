import 'dart:async';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../utils/app_logger.dart';
import '../../firebase_options.dart';

/// Resultado detallado de la solicitud de permisos GPS.
enum LocationPermissionResult {
  granted,        // Permiso concedido — GPS activo
  denied,         // Denegado temporalmente — se puede volver a pedir
  deniedForever,  // Denegado permanentemente — hay que ir a Ajustes
  serviceDisabled, // El servicio de ubicación está apagado en el dispositivo
}

class LocationService {
  static const String _distanceKey = 'current_trip_distance';
  static const String _lastLatKey = 'last_lat';
  static const String _lastLngKey = 'last_lng';
  static const String _trackingActiveKey = 'is_tracking_active';
  static const String _currentTripIdKey = 'current_trip_id';
  static const String _currentEmpresaIdKey = 'current_empresa_id';
  static const String _cabinForegroundKey = 'cabin_navigator_foreground';

  static StreamController<({double latitude, double longitude, double heading, double speed})>?
      _fallbackPosController;
  static StreamSubscription<Position>? _fallbackGeoSub;

  /// Notifica al servicio GPS si CabinNavigatorScreen está activo en primer plano.
  /// Cuando está en primer plano se suspenden los envíos de puntos a Firestore, manteniendo el mismo stream hardware.
  static Future<void> setCabinForeground(bool active) async {
    if (kIsWeb) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_cabinForegroundKey, active);
    FlutterBackgroundService().invoke('setCabinForeground', {'active': active});
  }

  /// Retorna la última posición conocida o actual sin abrir streams paralelos de Geolocator.
  static Future<LatLng?> getQuickPosition() async {
    try {
      final last = await Geolocator.getLastKnownPosition();
      if (last != null) return LatLng(last.latitude, last.longitude);
      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
        return null;
      }
      final current = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
      ).timeout(const Duration(seconds: 5));
      return LatLng(current.latitude, current.longitude);
    } catch (_) {
      final prefs = await SharedPreferences.getInstance();
      final lat = prefs.getDouble(_lastLatKey);
      final lng = prefs.getDouble(_lastLngKey);
      if (lat != null && lng != null && lat != 0.0 && lng != 0.0) {
        return LatLng(lat, lng);
      }
      return null;
    }
  }

  /// Stream unificado de posición GPS para CabinNavigatorScreen (distanceFilter: 10 m fijo).
  /// Reutiliza el único stream del servicio background vía IPC si está corriendo, evitando cortes al reiniciar hardware.
  static Stream<({double latitude, double longitude, double heading, double speed})>
      watchUnifiedPositions() async* {
    final service = FlutterBackgroundService();
    bool bgRunning = false;
    try {
      bgRunning = await service.isRunning();
    } catch (_) {}

    if (bgRunning) {
      yield* service.on('update').where((e) => e != null && e['latitude'] != null && e['longitude'] != null).map((e) {
        return (
          latitude: (e!['latitude'] as num).toDouble(),
          longitude: (e['longitude'] as num).toDouble(),
          heading: (e['heading'] as num?)?.toDouble() ?? 0.0,
          speed: (e['speed'] as num?)?.toDouble() ?? 0.0,
        );
      });
      return;
    }

    // Fallback en memoria si el Foreground Service no estaba activo: un único stream compartido con distanceFilter: 10
    _fallbackPosController ??=
        StreamController<({double latitude, double longitude, double heading, double speed})>.broadcast(
      onListen: () {
        if (_fallbackGeoSub != null) return;
        _fallbackGeoSub = Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.bestForNavigation,
            distanceFilter: 0,
          ),
        ).listen((pos) {
          _fallbackPosController?.add((
            latitude: pos.latitude,
            longitude: pos.longitude,
            heading: pos.heading,
            speed: pos.speed,
          ));
        }, onError: (_) {});
      },
      onCancel: () {
        if (_fallbackPosController?.hasListener == false) {
          _fallbackGeoSub?.cancel();
          _fallbackGeoSub = null;
        }
      },
    );

    yield* _fallbackPosController!.stream;
  }

  /// Verifica y solicita permisos GPS.
  /// Retorna un [LocationPermissionResult] detallado para que la UI
  /// pueda reaccionar de forma específica (ej: abrir Ajustes del sistema).
  static Future<LocationPermissionResult> checkAndRequestPermissions() async {
    // 1. Verificar si el servicio de ubicación está habilitado
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      AppLogger.d('[GPS] Servicio de ubicación deshabilitado en el dispositivo.');
      return LocationPermissionResult.serviceDisabled;
    }

    // 2. Verificar permiso actual
    LocationPermission permission = await Geolocator.checkPermission();
    AppLogger.d('[GPS] Permiso actual: $permission');

    // 3. Si está denegado temporalmente, solicitamos
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
      AppLogger.d('[GPS] Permiso tras solicitud: $permission');
    }

    // 4. Clasificar el resultado
    if (permission == LocationPermission.deniedForever) {
      AppLogger.d('[GPS] Permiso denegado permanentemente — se requiere ir a Ajustes.');
      return LocationPermissionResult.deniedForever;
    }

    if (permission == LocationPermission.denied) {
      AppLogger.d('[GPS] Permiso denegado temporalmente.');
      return LocationPermissionResult.denied;
    }

    // whileInUse o always → OK
    AppLogger.d('[GPS] Permiso concedido: $permission');
    return LocationPermissionResult.granted;
  }

  static Future<void> initializeService() async {
    final service = FlutterBackgroundService();

    const AndroidNotificationChannel channel = AndroidNotificationChannel(
      'telemetry_service',
      'Servicio de Telemetría y Cabina',
      description: 'Rastreo de ruta activo y alertas en tiempo real',
      importance: Importance.defaultImportance,
    );

    final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin = FlutterLocalNotificationsPlugin();

    await flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(channel);

    await service.configure(
      androidConfiguration: AndroidConfiguration(
        onStart: onStart,
        autoStart: false,
        isForegroundMode: true,
        notificationChannelId: 'telemetry_service',
        initialNotificationTitle: 'Bitácora Telemetría',
        initialNotificationContent: 'Preparando rastreo...',
        foregroundServiceNotificationId: 888,
        autoStartOnBoot: false,
      ),
      iosConfiguration: IosConfiguration(
        autoStart: false,
        onForeground: onStart,
        onBackground: onIosBackground,
      ),
    );
  }

  @pragma('vm:entry-point')
  static Future<bool> onIosBackground(ServiceInstance service) async {
    return true;
  }

  @pragma('vm:entry-point')
  static void onStart(ServiceInstance service) async {
    DartPluginRegistrant.ensureInitialized();

    // Inicializar Firebase en el isolate de background
    try {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
    } catch (_) {
      // Ya podría estar inicializado
    }

    final prefs = await SharedPreferences.getInstance();
    final Distance distanceCalculator = const Distance();

    service.on('stopService').listen((event) {
      service.stopSelf();
    });

    service.on('updateNotification').listen((event) {
      if (service is AndroidServiceInstance && event != null) {
        service.setForegroundNotificationInfo(
          title: event['title']?.toString() ?? "Bitácora TMS",
          content: event['content']?.toString() ?? "Segundo plano activo",
        );
      }
    });

    final List<Map<String, dynamic>> pointsBuffer = [];
    bool isCabinForeground = prefs.getBool(_cabinForegroundKey) ?? false;
    LatLng? lastFirestorePoint;

    service.on('setCabinForeground').listen((event) {
      isCabinForeground = (event?['active'] as bool?) ?? false;
    });

    // Actualizar notificación inmediatamente para confirmar que el servicio arrancó
    if (service is AndroidServiceInstance) {
      service.setForegroundNotificationInfo(
        title: "Bitácora TMS - Turno Activo",
        content: "Monitoreo de ruta y alertas activo",
      );
    }

    // Stream único GPS con distanceFilter: 10 m fijo (sin reiniciar hardware)
    try {
      Geolocator.getPositionStream(
        locationSettings: AndroidSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 10, // Cada 10 metros fijo
          foregroundNotificationConfig: const ForegroundNotificationConfig(
            notificationTitle: "Bitácora Telemetría",
            notificationText: "Rastreando ruta en segundo plano",
            enableWakeLock: true,
          ),
        ),
      ).listen((Position position) async {
        await prefs.reload();
        final isTracking = prefs.getBool(_trackingActiveKey) ?? false;
        isCabinForeground = prefs.getBool(_cabinForegroundKey) ?? isCabinForeground;

        // Si no hay viaje activo en tracking, solo emitimos posición a 10 m si CabinNavigator/Monitor está escuchando
        if (!isTracking) {
          service.invoke('update', {
            "distance": prefs.getDouble(_distanceKey) ?? 0.0,
            "latitude": position.latitude,
            "longitude": position.longitude,
            "heading": position.heading,
            "speed": position.speed,
          });
          return;
        }

        final String? tripId = prefs.getString(_currentTripIdKey);

        double lastLat = prefs.getDouble(_lastLatKey) ?? 0.0;
        double lastLng = prefs.getDouble(_lastLngKey) ?? 0.0;
        double currentDistance = prefs.getDouble(_distanceKey) ?? 0.0;

        if (lastLat != 0.0 && lastLng != 0.0) {
          final double traveled = distanceCalculator.as(
            LengthUnit.Meter,
            LatLng(lastLat, lastLng),
            LatLng(position.latitude, position.longitude),
          );

          if (traveled > 5 && traveled < 50000) {
            currentDistance += (traveled / 1000);
            await prefs.setDouble(_distanceKey, currentDistance);
          }
        }

        await prefs.setDouble(_lastLatKey, position.latitude);
        await prefs.setDouble(_lastLngKey, position.longitude);

        // Filtro lógico >= 30 m solo para subir puntos a Firestore cuando CabinNavigatorScreen NO está en primer plano
        final currentLatLng = LatLng(position.latitude, position.longitude);
        final distSinceLastUpload = lastFirestorePoint == null
            ? 999.0
            : distanceCalculator.as(LengthUnit.Meter, lastFirestorePoint!, currentLatLng);

        if (!isCabinForeground && distSinceLastUpload >= 30.0) {
          lastFirestorePoint = currentLatLng;
          pointsBuffer.add({
            'lat': position.latitude,
            'lng': position.longitude,
            'timestamp': DateTime.now().toIso8601String(),
            'speed': position.speed,
            'accuracy': position.accuracy,
          });
        }

        // SUBIR A FIRESTORE CADA 25 PUNTOS (Ahorro crítico de batería y reducción de 80% en escrituras Firestore)
        if (tripId != null && pointsBuffer.length >= 25) {
          try {
            final firestore = FirebaseFirestore.instance;
            final batch = firestore.batch();
            
            for (var point in pointsBuffer) {
              final docRef = firestore
                  .collection('viajes')
                  .doc(tripId)
                  .collection('puntos')
                  .doc();
              batch.set(docRef, {
                ...point,
                'timestamp': FieldValue.serverTimestamp(),
              });
            }
            
            await batch.commit();
            pointsBuffer.clear();
          } catch (e) {
            AppLogger.e('[GPS] Error sincronizando lote GPS (sin conexión)', e);
            // Mantener hasta 2.500 puntos en buffer offline (~75 km de ruta en sombra celular sin pérdida de datos)
            if (pointsBuffer.length > 2500) {
              pointsBuffer.removeRange(0, 100);
            }
          }
        }

        if (service is AndroidServiceInstance) {
          service.setForegroundNotificationInfo(
            title: "Bitácora - Viaje en Progreso",
            content: "Distancia: ${currentDistance.toStringAsFixed(2)} KM",
          );
        }

        service.invoke('update', {
          "distance": currentDistance,
          "latitude": position.latitude,
          "longitude": position.longitude,
          "heading": position.heading,
          "speed": position.speed,
        });
      }, onError: (error) {
        AppLogger.e('[GPS] Error en position stream', error);
        if (service is AndroidServiceInstance) {
          service.setForegroundNotificationInfo(
            title: "Bitácora - Error GPS",
            content: "No se pudo obtener la ubicación. Verifica el GPS.",
          );
        }
      });
    } catch (e) {
      AppLogger.e('[GPS] Error crítico al iniciar stream', e);
      if (service is AndroidServiceInstance) {
        service.setForegroundNotificationInfo(
          title: "Bitácora - Error GPS",
          content: "No se pudo iniciar el rastreo GPS.",
        );
      }
    }
  }

  // Suscripción IPC para recibir actualizaciones del servicio background
  static StreamSubscription? _updateSubscription;
  static double _lastKnownDistance = 0.0;

  static Future<void> startTracking({required String tripId, required String empresaId}) async {
    if (kIsWeb) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_distanceKey, 0.0);
    await prefs.setDouble(_lastLatKey, 0.0);
    await prefs.setDouble(_lastLngKey, 0.0);
    await prefs.setBool(_trackingActiveKey, true);
    await prefs.setString(_currentTripIdKey, tripId);
    await prefs.setString(_currentEmpresaIdKey, empresaId);
    
    _lastKnownDistance = 0.0;
    
    final service = FlutterBackgroundService();

    // Cancelar listener previo para evitar duplicados y memory leaks
    _updateSubscription?.cancel();

    _updateSubscription = service.on('update').listen((event) {
      if (event != null && event['distance'] != null) {
        _lastKnownDistance = (event['distance'] as num).toDouble();
      }
    });
    
    await service.startService();
  }

  static Future<double> stopTracking() async {
    if (kIsWeb) return 0.0;
    final service = FlutterBackgroundService();
    
    // 1. Leer la distancia persistida ANTES de matar el servicio.
    //    SharedPreferences es la fuente de verdad (escrita por el isolate de background).
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload(); // Forzar recarga fresca desde disco
    final persistedDistance = prefs.getDouble(_distanceKey) ?? 0.0;
    
    // 2. Usar el mayor entre el valor en memoria (IPC) y el persistido (disco).
    //    Esto cubre ambos escenarios: listener activo vs listener perdido.
    final distanceToReturn = persistedDistance > _lastKnownDistance
        ? persistedDistance
        : _lastKnownDistance;
    
    // 3. Detener el servicio de background
    service.invoke('stopService');
    
    // 4. Cancelar la suscripción IPC
    _updateSubscription?.cancel();
    _updateSubscription = null;
    
    // 5. Limpiar estado en SharedPreferences y memoria
    _lastKnownDistance = 0.0;
    await prefs.setBool(_trackingActiveKey, false);
    await prefs.remove(_distanceKey);
    await prefs.remove(_lastLatKey);
    await prefs.remove(_lastLngKey);
    await prefs.remove(_currentTripIdKey);
    await prefs.remove(_currentEmpresaIdKey);
    
    return distanceToReturn;
  }

  /// Limpia claves de sesión GPS persistidas en SharedPreferences y suscripciones locales (`SEC-015`).
  static Future<void> clearSessionPrefs() async {
    _updateSubscription?.cancel();
    _updateSubscription = null;
    _fallbackGeoSub?.cancel();
    _fallbackGeoSub = null;
    _lastKnownDistance = 0.0;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_trackingActiveKey, false);
    await prefs.remove(_distanceKey);
    await prefs.remove(_lastLatKey);
    await prefs.remove(_lastLngKey);
    await prefs.remove(_currentTripIdKey);
    await prefs.remove(_currentEmpresaIdKey);
    await prefs.remove(_cabinForegroundKey);
  }

  /// Inicia el Foreground Service para evitar que Android mate la app mientras el chofer está en turno
  static Future<void> startKeepAlive({String? title, String? content}) async {
    if (kIsWeb) return;
    final service = FlutterBackgroundService();
    final isRunning = await service.isRunning();
    if (!isRunning) {
      await service.startService();
    }
    service.invoke('updateNotification', {
      'title': title ?? 'Bitácora TMS - Turno Activo',
      'content': content ?? 'Monitoreo de ruta y alertas activo',
    });
  }

  /// Detiene el Foreground Service cuando se cierra el turno o la sesión
  static Future<void> stopKeepAlive() async {
    if (kIsWeb) return;
    final service = FlutterBackgroundService();
    final isRunning = await service.isRunning();
    if (isRunning) {
      service.invoke('stopService');
    }
  }
}
