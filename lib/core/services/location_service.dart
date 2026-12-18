import 'dart:async';
import 'dart:convert';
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
  granted, // Permiso concedido — GPS activo
  denied, // Denegado temporalmente — se puede volver a pedir
  deniedForever, // Denegado permanentemente — hay que ir a Ajustes
  serviceDisabled, // El servicio de ubicación está apagado en el dispositivo
}

/// Máquina de estados pura para optimizar autonomía de batería en turnos de 12 h (`PRF-001`, `PRF-002`):
/// - Pausa el GNSS hardware si no hay viaje activo ni navegador en primer plano.
/// - Pausa el GNSS hardware si el camión permanece detenido (< 3 km/h) por >= 5 minutos.
/// - Limita actualizaciones de notificación (máx. cada 30 s o 500 m) y escrituras a disco (30 s o 250 m).
class GpsBatteryPowerPolicy {
  /// Umbral de velocidad estacionaria: 3 km/h ≈ 0,8333 m/s (`PRF-001`).
  static const double stationarySpeedThresholdMps = 3.0 / 3.6;

  /// Tiempo detenido continuo antes de pausar el stream GNSS activo (`PRF-001`).
  static const Duration stationaryPauseDuration = Duration(minutes: 5);

  /// Intervalo de verificación pasiva mientras el camión está estacionado.
  static const Duration stationaryWakeCheckInterval = Duration(seconds: 90);

  /// Intervalo mínimo entre actualizaciones de notificación del Foreground Service.
  static const Duration notificationMinInterval = Duration(seconds: 30);

  /// Distancia mínima entre actualizaciones de notificación del Foreground Service (km).
  static const double notificationMinDeltaKm = 0.5;

  /// Intervalo mínimo entre escrituras de odómetro parcial a SharedPreferences.
  static const Duration prefsPersistMinInterval = Duration(seconds: 30);

  /// Distancia mínima entre escrituras a SharedPreferences (km).
  static const double prefsPersistMinDeltaKm = 0.25;

  DateTime? _stationarySince;
  bool _isPausedForStationary = false;
  DateTime? _lastNotificationAt;
  double _lastNotificationDistanceKm = 0.0;
  DateTime? _lastPrefsPersistAt;
  double _lastPrefsPersistDistanceKm = 0.0;

  bool get isPausedForStationary => _isPausedForStationary;
  DateTime? get stationarySince => _stationarySince;

  /// Evalúa si el stream GNSS continuo debe pausarse para proteger batería en turnos de 12 h.
  bool evaluateShouldPause({
    required double speedMps,
    required double movedMeters,
    required DateTime now,
    required bool isTracking,
    required bool isCabinForeground,
  }) {
    if (!isTracking && !isCabinForeground) {
      _stationarySince = null;
      _isPausedForStationary = false;
      return true;
    }

    if (isCabinForeground) {
      _stationarySince = null;
      _isPausedForStationary = false;
      return false;
    }

    final safeSpeed = (speedMps.isFinite && speedMps >= 0) ? speedMps : 0.0;
    final safeMoved = (movedMeters.isFinite && movedMeters >= 0) ? movedMeters : 0.0;
    final isStationaryNow = safeSpeed < stationarySpeedThresholdMps && safeMoved < 15.0;

    if (isStationaryNow) {
      _stationarySince ??= now;
      if (now.difference(_stationarySince!) >= stationaryPauseDuration) {
        _isPausedForStationary = true;
        return true;
      }
      return false;
    }

    _stationarySince = null;
    _isPausedForStationary = false;
    return false;
  }

  /// Fuerza salida de pausa estacionaria (ej. movimiento detectado o cabina abierta).
  void markMovementResumed() {
    _stationarySince = null;
    _isPausedForStationary = false;
  }

  /// Indica si corresponde refrescar la notificación del FGS (máx. cada 30 s o 500 m).
  bool shouldUpdateNotification({
    required DateTime now,
    required double distanceKm,
  }) {
    if (_lastNotificationAt == null ||
        now.difference(_lastNotificationAt!) >= notificationMinInterval ||
        (distanceKm - _lastNotificationDistanceKm).abs() >= notificationMinDeltaKm) {
      _lastNotificationAt = now;
      _lastNotificationDistanceKm = distanceKm;
      return true;
    }
    return false;
  }

  /// Indica si corresponde persistir distancia/posición en SharedPreferences (máx. cada 30 s o 250 m).
  bool shouldPersistPrefs({
    required DateTime now,
    required double distanceKm,
  }) {
    if (_lastPrefsPersistAt == null ||
        now.difference(_lastPrefsPersistAt!) >= prefsPersistMinInterval ||
        (distanceKm - _lastPrefsPersistDistanceKm).abs() >= prefsPersistMinDeltaKm) {
      _lastPrefsPersistAt = now;
      _lastPrefsPersistDistanceKm = distanceKm;
      return true;
    }
    return false;
  }

  void reset() {
    _stationarySince = null;
    _isPausedForStationary = false;
    _lastNotificationAt = null;
    _lastNotificationDistanceKm = 0.0;
    _lastPrefsPersistAt = null;
    _lastPrefsPersistDistanceKm = 0.0;
  }
}

/// Buffer inteligente de telemetría GPS para `viajes/{tripId}/puntos` (`PRF-003`, `PRF-026`, `SEC-029`):
/// - Cuando [usaGpsSatelital] es `true` (flotas con ModoGPS/Wialon), desactiva el 100% de escrituras.
/// - Cuando [usaGpsSatelital] es `false`, captura 1 punto cada [minDistanceMeters] (500 m por defecto),
///   preserva el timestamp individual real (`capturedAt`) de cada punto (jamás colapsado a un único
///   `FieldValue.serverTimestamp()`), empaqueta hasta [maxPointsPerDoc] (25) puntos en 1 solo documento
///   Firestore y hace flush seguro con timeout corto incluso de los últimos 1..24 puntos al detener.
class TelemetryPointsBuffer {
  static const Distance _distance = Distance();
  static const int maxDocsPerWriteBatch = 400;
  static const int maxPersistedBackupPoints = 200;

  bool usaGpsSatelital;
  final double minDistanceMeters;
  final int maxPointsPerDoc;
  final int maxBufferedPoints;
  final Duration flushTimeout;

  final List<Map<String, dynamic>> _points = [];
  LatLng? _lastCapturedPoint;

  TelemetryPointsBuffer({
    this.usaGpsSatelital = true,
    this.minDistanceMeters = 500.0,
    this.maxPointsPerDoc = 25,
    this.maxBufferedPoints = 2500,
    this.flushTimeout = const Duration(seconds: 3),
  });

  int get pendingCount => _points.length;
  List<Map<String, dynamic>> get pendingPointsSnapshot =>
      _points.map((p) => Map<String, dynamic>.from(p)).toList(growable: false);

  bool get shouldAutoFlush => !usaGpsSatelital && _points.length >= maxPointsPerDoc;

  /// Registra un punto conservando su timestamp real individual (`capturedAt`).
  /// Retorna `true` si el punto fue agregado al buffer.
  bool recordPoint({
    required double lat,
    required double lng,
    required double speed,
    required double accuracy,
    required DateTime capturedAt,
    bool isCabinForeground = false,
  }) {
    if (usaGpsSatelital || isCabinForeground) return false;
    if (!lat.isFinite || !lng.isFinite || (lat == 0.0 && lng == 0.0)) return false;

    final current = LatLng(lat, lng);
    final distM = _lastCapturedPoint == null
        ? minDistanceMeters
        : _distance.as(LengthUnit.Meter, _lastCapturedPoint!, current);
    if (distM < minDistanceMeters) return false;

    _lastCapturedPoint = current;
    final capturedIso = capturedAt.toIso8601String();
    _points.add({
      'lat': lat,
      'lng': lng,
      'capturedAt': capturedIso,
      'timestamp': capturedIso,
      'speed': speed.isFinite ? speed : 0.0,
      'accuracy': accuracy.isFinite ? accuracy : 0.0,
    });

    if (_points.length > maxBufferedPoints) {
      final overflow = _points.length - maxBufferedPoints;
      _points.removeRange(0, overflow);
    }
    return true;
  }

  /// Sincroniza lotes empaquetados (hasta [maxPointsPerDoc] puntos por documento) hacia
  /// `viajes/{tripId}/puntos`. Si [forcePartial] es `true`, vacía incluso lotes parciales (1..24 puntos).
  /// Jamás bloquea más allá de [flushTimeout] ni lanza excepciones no controladas offline.
  Future<int> flush({
    required FirebaseFirestore firestore,
    required String tripId,
    String idEmpresa = '',
    bool forcePartial = false,
  }) async {
    final cleanTripId = tripId.trim();
    if (usaGpsSatelital || cleanTripId.isEmpty || _points.isEmpty) {
      return 0;
    }
    if (!forcePartial && _points.length < maxPointsPerDoc) {
      return 0;
    }

    final snapshot = List<Map<String, dynamic>>.from(_points);
    final chunks = <List<Map<String, dynamic>>>[];
    for (int i = 0; i < snapshot.length; i += maxPointsPerDoc) {
      final end = (i + maxPointsPerDoc < snapshot.length) ? i + maxPointsPerDoc : snapshot.length;
      chunks.add(snapshot.sublist(i, end));
    }

    final cleanEmpresa = idEmpresa.trim();

    try {
      for (int batchStart = 0; batchStart < chunks.length; batchStart += maxDocsPerWriteBatch) {
        final batchEnd = (batchStart + maxDocsPerWriteBatch < chunks.length)
            ? batchStart + maxDocsPerWriteBatch
            : chunks.length;
        final batch = firestore.batch();
        for (int idx = batchStart; idx < batchEnd; idx++) {
          final chunk = chunks[idx];
          final docRef = firestore
              .collection('viajes')
              .doc(cleanTripId)
              .collection('puntos')
              .doc();
          final payload = <String, dynamic>{
            if (cleanEmpresa.isNotEmpty) 'idEmpresa': cleanEmpresa,
            'count': chunk.length,
            'firstCapturedAt': chunk.first['capturedAt'],
            'lastCapturedAt': chunk.last['capturedAt'],
            'points': chunk,
            'uploadedAt': FieldValue.serverTimestamp(),
          };
          batch.set(docRef, payload);
        }

        final commitFuture = batch.commit();
        await _awaitNonBlocking(commitFuture, flushTimeout);
      }

      _points.removeRange(0, snapshot.length);
      return snapshot.length;
    } catch (e) {
      AppLogger.e('[GPS] Error sincronizando lote GPS (sin conexión)', e);
      return 0;
    }
  }

  static Future<void> _awaitNonBlocking(Future<void> future, Duration timeout) async {
    final completer = Completer<void>();
    final timer = Timer(timeout, () {
      if (!completer.isCompleted) {
        completer.complete();
      }
    });
    unawaited(
      future.then((_) {
        timer.cancel();
        if (!completer.isCompleted) completer.complete();
      }).catchError((Object err, StackTrace st) {
        timer.cancel();
        if (!completer.isCompleted) {
          completer.completeError(err, st);
        } else {
          AppLogger.e('[GPS] Error diferido al sincronizar puntos offline', err);
        }
      }),
    );
    return completer.future;
  }

  /// Serializa hasta los últimos [maxPersistedBackupPoints] puntos pendientes para respaldo en disco (`PRF-026`).
  String encodeBackupJson() {
    if (_points.isEmpty) return '';
    final slice = _points.length > maxPersistedBackupPoints
        ? _points.sublist(_points.length - maxPersistedBackupPoints)
        : _points;
    return jsonEncode(slice);
  }

  /// Restaura puntos respaldados en disco sin lanzar excepciones ante JSON corrupto (`PRF-026`).
  void restoreBackupJson(String? rawJson) {
    if (rawJson == null || rawJson.trim().isEmpty) return;
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! List) return;
      for (final item in decoded) {
        if (item is Map) {
          final map = Map<String, dynamic>.from(item);
          if (map['lat'] is num && map['lng'] is num && map['capturedAt'] is String) {
            _points.add(map);
          }
        }
      }
      if (_points.length > maxBufferedPoints) {
        _points.removeRange(0, _points.length - maxBufferedPoints);
      }
      if (_points.isNotEmpty) {
        final last = _points.last;
        _lastCapturedPoint = LatLng(
          (last['lat'] as num).toDouble(),
          (last['lng'] as num).toDouble(),
        );
      }
    } catch (_) {}
  }

  void clear() {
    _points.clear();
    _lastCapturedPoint = null;
  }
}

class LocationService {
  static const String _distanceKey = 'current_trip_distance';
  static const String _lastLatKey = 'last_lat';
  static const String _lastLngKey = 'last_lng';
  static const String _trackingActiveKey = 'is_tracking_active';
  static const String _currentTripIdKey = 'current_trip_id';
  static const String _currentEmpresaIdKey = 'current_empresa_id';
  static const String _cabinForegroundKey = 'cabin_navigator_foreground';
  static const String _usaGpsSatelitalKey = 'usa_gps_satelital';
  static const String _pendingBufferKey = 'pending_gps_points_buffer_v1';

  /// Perfil balanceado para el stream fallback cuando el Foreground Service no está corriendo (`PRF-002`).
  /// Reemplaza `LocationAccuracy.bestForNavigation` + `distanceFilter: 0` (1 Hz perpetuo).
  static const LocationSettings fallbackLocationSettings = LocationSettings(
    accuracy: LocationAccuracy.high,
    distanceFilter: 25,
  );

  /// Configuración balanceada para turnos de 12 h en Foreground Service Android (`PRF-001`):
  /// Sin `foregroundNotificationConfig` redundante ni `enableWakeLock: true`.
  static AndroidSettings buildBackgroundAndroidSettings() {
    return AndroidSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 25,
      intervalDuration: const Duration(seconds: 10),
    );
  }

  static StreamController<({double latitude, double longitude, double heading, double speed})>?
      _fallbackPosController;
  static StreamSubscription<Position>? _fallbackGeoSub;
  static DateTime? _lastFallbackEmitAt;
  static LatLng? _lastFallbackPos;

  /// Detiene el stream fallback en memoria para evitar dos streams GNSS hardware simultáneos (`PRF-002`).
  static void stopFallbackStream() {
    _fallbackGeoSub?.cancel();
    _fallbackGeoSub = null;
    _lastFallbackEmitAt = null;
    _lastFallbackPos = null;
  }

  /// Configura si la empresa opera con rastreo satelital ModoGPS/Wialon (`PRF-003`).
  /// Cuando `usaGpsSatelital == true`, desactiva escrituras redundantes a `viajes/{id}/puntos`.
  static Future<void> setSatelliteGpsMode(bool usaGpsSatelital) async {
    if (kIsWeb) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_usaGpsSatelitalKey, usaGpsSatelital);
    try {
      FlutterBackgroundService().invoke('setSatelliteGpsMode', {
        'usaGpsSatelital': usaGpsSatelital,
      });
    } catch (_) {}
  }

  /// Solicita al servicio background un flush no bloqueante de puntos pendientes (`PRF-026`).
  static Future<void> flushPendingPoints() async {
    if (kIsWeb) return;
    try {
      final service = FlutterBackgroundService();
      final isRunning = await service.isRunning();
      if (isRunning) {
        service.invoke('flushBuffer');
      }
    } catch (_) {}
  }

  /// Notifica al servicio GPS si CabinNavigatorScreen está activo en primer plano.
  /// Al ir a background (`active: false`), el servicio aplica su política de ahorro/pausa (`PRF-002`).
  static Future<void> setCabinForeground(bool active) async {
    if (kIsWeb) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_cabinForegroundKey, active);
    try {
      FlutterBackgroundService().invoke('setCabinForeground', {'active': active});
    } catch (_) {}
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

  /// Stream unificado de posición GPS para CabinNavigatorScreen.
  /// Reutiliza el único stream del servicio background vía IPC si está corriendo;
  /// en fallback usa perfil balanceado (`LocationAccuracy.high`, `distanceFilter: 25 m`) con throttle.
  static Stream<({double latitude, double longitude, double heading, double speed})>
      watchUnifiedPositions() async* {
    if (kIsWeb) return;
    final service = FlutterBackgroundService();
    bool bgRunning = false;
    try {
      bgRunning = await service.isRunning();
    } catch (_) {}

    if (bgRunning) {
      stopFallbackStream();
      yield* service
          .on('update')
          .where((e) => e != null && e['latitude'] != null && e['longitude'] != null)
          .map((e) {
        return (
          latitude: (e!['latitude'] as num).toDouble(),
          longitude: (e['longitude'] as num).toDouble(),
          heading: (e['heading'] as num?)?.toDouble() ?? 0.0,
          speed: (e['speed'] as num?)?.toDouble() ?? 0.0,
        );
      });
      return;
    }

    // Fallback en memoria balanceado (PRF-002: sin bestForNavigation ni distanceFilter: 0)
    const distCalc = Distance();
    _fallbackPosController ??=
        StreamController<({double latitude, double longitude, double heading, double speed})>.broadcast(
      onListen: () {
        if (_fallbackGeoSub != null) return;
        _fallbackGeoSub = Geolocator.getPositionStream(
          locationSettings: fallbackLocationSettings,
        ).listen((pos) {
          final now = DateTime.now();
          final currentPos = LatLng(pos.latitude, pos.longitude);
          if (_lastFallbackEmitAt != null && _lastFallbackPos != null) {
            final elapsedMs = now.difference(_lastFallbackEmitAt!).inMilliseconds;
            final movedM = distCalc.as(LengthUnit.Meter, _lastFallbackPos!, currentPos);
            if (elapsedMs < 1500 && movedM < 15.0) {
              return;
            }
          }
          _lastFallbackEmitAt = now;
          _lastFallbackPos = currentPos;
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
          stopFallbackStream();
        }
      },
    );

    yield* _fallbackPosController!.stream;
  }

  /// Verifica y solicita permisos GPS.
  /// Retorna un [LocationPermissionResult] detallado para que la UI
  /// pueda reaccionar de forma específica (ej: abrir Ajustes del sistema).
  static Future<LocationPermissionResult> checkAndRequestPermissions() async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      AppLogger.d('[GPS] Servicio de ubicación deshabilitado en el dispositivo.');
      return LocationPermissionResult.serviceDisabled;
    }

    LocationPermission permission = await Geolocator.checkPermission();
    AppLogger.d('[GPS] Permiso actual: $permission');

    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
      AppLogger.d('[GPS] Permiso tras solicitud: $permission');
    }

    if (permission == LocationPermission.deniedForever) {
      AppLogger.d('[GPS] Permiso denegado permanentemente — se requiere ir a Ajustes.');
      return LocationPermissionResult.deniedForever;
    }

    if (permission == LocationPermission.denied) {
      AppLogger.d('[GPS] Permiso denegado temporalmente.');
      return LocationPermissionResult.denied;
    }

    AppLogger.d('[GPS] Permiso concedido: $permission');
    return LocationPermissionResult.granted;
  }

  static Future<void> initializeService() async {
    if (kIsWeb) return;
    final service = FlutterBackgroundService();

    const AndroidNotificationChannel channel = AndroidNotificationChannel(
      'telemetry_service',
      'Servicio de Telemetría y Cabina',
      description: 'Rastreo de ruta activo y alertas en tiempo real',
      importance: Importance.defaultImportance,
    );

    final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
        FlutterLocalNotificationsPlugin();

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

    try {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
    } catch (_) {
      // Ya podría estar inicializado
    }

    final prefs = await SharedPreferences.getInstance();
    const Distance distanceCalculator = Distance();
    final powerPolicy = GpsBatteryPowerPolicy();

    // Estado 100% en memoria inicializado una sola vez desde prefs y actualizado vía IPC (cero prefs.reload() cada 10 m)
    bool isTracking = prefs.getBool(_trackingActiveKey) ?? false;
    bool isCabinForeground = prefs.getBool(_cabinForegroundKey) ?? false;
    bool usaGpsSatelital = prefs.getBool(_usaGpsSatelitalKey) ?? true;
    String? tripId = prefs.getString(_currentTripIdKey);
    String empresaId = prefs.getString(_currentEmpresaIdKey) ?? '';
    double currentDistance = prefs.getDouble(_distanceKey) ?? 0.0;
    double lastLat = prefs.getDouble(_lastLatKey) ?? 0.0;
    double lastLng = prefs.getDouble(_lastLngKey) ?? 0.0;

    final pointsBuffer = TelemetryPointsBuffer(usaGpsSatelital: usaGpsSatelital);
    if (!usaGpsSatelital) {
      pointsBuffer.restoreBackupJson(prefs.getString(_pendingBufferKey));
    }

    StreamSubscription<Position>? geoSub;
    Timer? stationaryWakeTimer;
    bool isStopping = false;
    late void Function() ensureGeoStreamRunning;

    Future<void> persistProgress({bool includeBackup = false}) async {
      try {
        await prefs.setDouble(_distanceKey, currentDistance);
        if (lastLat != 0.0 && lastLng != 0.0) {
          await prefs.setDouble(_lastLatKey, lastLat);
          await prefs.setDouble(_lastLngKey, lastLng);
        }
        if (includeBackup) {
          final encoded = pointsBuffer.encodeBackupJson();
          if (encoded.isEmpty) {
            await prefs.remove(_pendingBufferKey);
          } else {
            await prefs.setString(_pendingBufferKey, encoded);
          }
        }
      } catch (_) {}
    }

    Future<void> flushBufferSafe({required bool forcePartial}) async {
      if (tripId == null || tripId!.trim().isEmpty || pointsBuffer.pendingCount == 0) {
        return;
      }
      await pointsBuffer.flush(
        firestore: FirebaseFirestore.instance,
        tripId: tripId!,
        idEmpresa: empresaId,
        forcePartial: forcePartial,
      );
      await persistProgress(includeBackup: true);
    }

    void cancelStationaryWakeTimer() {
      stationaryWakeTimer?.cancel();
      stationaryWakeTimer = null;
    }

    Future<void> pauseGeoStream({bool startPassiveWakeProbe = false}) async {
      await geoSub?.cancel();
      geoSub = null;
      if (!startPassiveWakeProbe || isStopping) {
        cancelStationaryWakeTimer();
        return;
      }
      if (stationaryWakeTimer != null) return;
      stationaryWakeTimer = Timer.periodic(
        GpsBatteryPowerPolicy.stationaryWakeCheckInterval,
        (_) async {
          if (isStopping || (!isTracking && !isCabinForeground)) {
            cancelStationaryWakeTimer();
            return;
          }
          try {
            final probe = await Geolocator.getLastKnownPosition();
            if (probe == null) return;
            final moved = (lastLat != 0.0 && lastLng != 0.0)
                ? distanceCalculator.as(
                    LengthUnit.Meter,
                    LatLng(lastLat, lastLng),
                    LatLng(probe.latitude, probe.longitude),
                  )
                : 0.0;
            if (probe.speed >= GpsBatteryPowerPolicy.stationarySpeedThresholdMps || moved >= 25.0) {
              powerPolicy.markMovementResumed();
              cancelStationaryWakeTimer();
              // Reanudar stream activo directamente en este isolate al detectar movimiento real
              ensureGeoStreamRunning();
            }
          } catch (_) {}
        },
      );
    }

    ensureGeoStreamRunning = () {
      if (isStopping || geoSub != null) return;
      if (!isTracking && !isCabinForeground) return;
      cancelStationaryWakeTimer();

      try {
        geoSub = Geolocator.getPositionStream(
          locationSettings: buildBackgroundAndroidSettings(),
        ).listen((Position position) async {
          if (isStopping) return;
          final now = DateTime.now();

          double movedMeters = 0.0;
          if (lastLat != 0.0 && lastLng != 0.0) {
            movedMeters = distanceCalculator.as(
              LengthUnit.Meter,
              LatLng(lastLat, lastLng),
              LatLng(position.latitude, position.longitude),
            );
          }

          if (powerPolicy.evaluateShouldPause(
            speedMps: position.speed,
            movedMeters: movedMeters,
            now: now,
            isTracking: isTracking,
            isCabinForeground: isCabinForeground,
          )) {
            await persistProgress(includeBackup: true);
            await pauseGeoStream(startPassiveWakeProbe: isTracking);
            return;
          }

          if (!isTracking) {
            lastLat = position.latitude;
            lastLng = position.longitude;
            service.invoke('update', {
              'distance': currentDistance,
              'latitude': position.latitude,
              'longitude': position.longitude,
              'heading': position.heading,
              'speed': position.speed,
            });
            return;
          }

          if (movedMeters > 5 && movedMeters < 50000) {
            currentDistance += (movedMeters / 1000.0);
          }

          lastLat = position.latitude;
          lastLng = position.longitude;

          if (powerPolicy.shouldPersistPrefs(now: now, distanceKm: currentDistance)) {
            await persistProgress();
          }

          pointsBuffer.recordPoint(
            lat: position.latitude,
            lng: position.longitude,
            speed: position.speed,
            accuracy: position.accuracy,
            capturedAt: position.timestamp,
            isCabinForeground: isCabinForeground,
          );

          if (pointsBuffer.shouldAutoFlush) {
            await flushBufferSafe(forcePartial: false);
          }

          if (service is AndroidServiceInstance &&
              powerPolicy.shouldUpdateNotification(now: now, distanceKm: currentDistance)) {
            unawaited(
              service.setForegroundNotificationInfo(
                title: 'Bitácora - Viaje en Progreso',
                content: 'Distancia: ${currentDistance.toStringAsFixed(2)} KM',
              ),
            );
          }

          service.invoke('update', {
            'distance': currentDistance,
            'latitude': position.latitude,
            'longitude': position.longitude,
            'heading': position.heading,
            'speed': position.speed,
          });
        }, onError: (error) {
          AppLogger.e('[GPS] Error en position stream', error);
          if (service is AndroidServiceInstance) {
            service.setForegroundNotificationInfo(
              title: 'Bitácora - Aviso GPS',
              content: 'No se pudo obtener la ubicación. Verifica el GPS.',
            );
          }
        });
      } catch (e) {
        AppLogger.e('[GPS] Error crítico al iniciar stream', e);
        if (service is AndroidServiceInstance) {
          service.setForegroundNotificationInfo(
            title: 'Bitácora - Aviso GPS',
            content: 'No se pudo iniciar el rastreo GPS.',
          );
        }
      }
    };

    service.on('trackingState').listen((event) async {
      if (event == null || isStopping) return;
      isTracking = (event['active'] as bool?) ?? false;
      tripId = event['tripId']?.toString();
      empresaId = event['empresaId']?.toString() ?? empresaId;
      if (event['resetDistance'] == true) {
        currentDistance = 0.0;
        lastLat = 0.0;
        lastLng = 0.0;
        pointsBuffer.clear();
        powerPolicy.reset();
      }
      if (isTracking) {
        powerPolicy.markMovementResumed();
        ensureGeoStreamRunning();
      } else {
        await flushBufferSafe(forcePartial: true);
        if (!isCabinForeground) {
          await pauseGeoStream(startPassiveWakeProbe: false);
        }
      }
    });

    service.on('setCabinForeground').listen((event) async {
      if (isStopping) return;
      isCabinForeground = (event?['active'] as bool?) ?? false;
      if (isCabinForeground) {
        powerPolicy.markMovementResumed();
        ensureGeoStreamRunning();
      } else if (!isTracking) {
        await pauseGeoStream(startPassiveWakeProbe: false);
      }
    });

    service.on('setSatelliteGpsMode').listen((event) {
      if (event == null) return;
      usaGpsSatelital = (event['usaGpsSatelital'] as bool?) ?? true;
      pointsBuffer.usaGpsSatelital = usaGpsSatelital;
      if (usaGpsSatelital) {
        pointsBuffer.clear();
      }
    });

    service.on('flushBuffer').listen((_) async {
      await flushBufferSafe(forcePartial: true);
    });

    service.on('updateNotification').listen((event) {
      if (service is AndroidServiceInstance && event != null) {
        service.setForegroundNotificationInfo(
          title: event['title']?.toString() ?? 'Bitácora TMS',
          content: event['content']?.toString() ?? 'Segundo plano activo',
        );
      }
    });

    service.on('stopService').listen((_) async {
      if (isStopping) return;
      isStopping = true;
      cancelStationaryWakeTimer();
      await geoSub?.cancel();
      geoSub = null;
      await persistProgress();
      await flushBufferSafe(forcePartial: true);
      await service.stopSelf();
    });

    if (service is AndroidServiceInstance) {
      unawaited(
        service.setForegroundNotificationInfo(
          title: 'Bitácora TMS - Turno Activo',
          content: 'Monitoreo de ruta y alertas activo',
        ),
      );
    }

    // Solo encender GNSS si existe viaje en tracking o navegador abierto en primer plano (`PRF-001`)
    if (isTracking || isCabinForeground) {
      ensureGeoStreamRunning();
    }
  }

  // Suscripción IPC para recibir actualizaciones del servicio background
  static StreamSubscription? _updateSubscription;
  static double _lastKnownDistance = 0.0;

  static Future<void> startTracking({
    required String tripId,
    required String empresaId,
    bool? usaGpsSatelital,
  }) async {
    if (kIsWeb) return;
    stopFallbackStream();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_distanceKey, 0.0);
    await prefs.setDouble(_lastLatKey, 0.0);
    await prefs.setDouble(_lastLngKey, 0.0);
    await prefs.setBool(_trackingActiveKey, true);
    await prefs.setString(_currentTripIdKey, tripId);
    await prefs.setString(_currentEmpresaIdKey, empresaId);
    if (usaGpsSatelital != null) {
      await prefs.setBool(_usaGpsSatelitalKey, usaGpsSatelital);
    }

    _lastKnownDistance = 0.0;

    final service = FlutterBackgroundService();

    await _updateSubscription?.cancel();
    _updateSubscription = service.on('update').listen((event) {
      if (event != null && event['distance'] != null) {
        _lastKnownDistance = (event['distance'] as num).toDouble();
      }
    });

    final isRunning = await service.isRunning();
    if (!isRunning) {
      await service.startService();
    }
    service.invoke('trackingState', {
      'active': true,
      'tripId': tripId,
      'empresaId': empresaId,
      'resetDistance': true,
    });
    if (usaGpsSatelital != null) {
      service.invoke('setSatelliteGpsMode', {'usaGpsSatelital': usaGpsSatelital});
    }
  }

  static Future<double> stopTracking() async {
    if (kIsWeb) return 0.0;
    final service = FlutterBackgroundService();

    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final persistedDistance = prefs.getDouble(_distanceKey) ?? 0.0;

    final distanceToReturn =
        persistedDistance > _lastKnownDistance ? persistedDistance : _lastKnownDistance;

    // stopService dispara flush seguro con timeout corto de los 1..24 puntos antes de stopSelf()
    try {
      final running = await service.isRunning();
      if (running) {
        service.invoke('stopService');
      }
    } catch (_) {
      try {
        service.invoke('stopService');
      } catch (_) {}
    }

    await _updateSubscription?.cancel();
    _updateSubscription = null;
    stopFallbackStream();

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
    await _updateSubscription?.cancel();
    _updateSubscription = null;
    stopFallbackStream();
    _lastKnownDistance = 0.0;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_trackingActiveKey, false);
    await prefs.remove(_distanceKey);
    await prefs.remove(_lastLatKey);
    await prefs.remove(_lastLngKey);
    await prefs.remove(_currentTripIdKey);
    await prefs.remove(_currentEmpresaIdKey);
    await prefs.remove(_cabinForegroundKey);
    await prefs.remove(_pendingBufferKey);
  }

  /// Inicia el Foreground Service para evitar que Android mate la app mientras el chofer está en turno.
  static Future<void> startKeepAlive({String? title, String? content}) async {
    if (kIsWeb) return;
    stopFallbackStream();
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

  /// Detiene el Foreground Service cuando se cierra el turno o la sesión.
  static Future<void> stopKeepAlive() async {
    if (kIsWeb) return;
    stopFallbackStream();
    final service = FlutterBackgroundService();
    final isRunning = await service.isRunning();
    if (isRunning) {
      service.invoke('stopService');
    }
  }
}
