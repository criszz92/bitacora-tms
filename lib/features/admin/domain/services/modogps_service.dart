import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import '../../../../core/utils/app_logger.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import 'wialon_caller.dart';

/// Estado explícito de telemetría ModoGPS para una unidad en cabina.
enum GpsTelemetryStatus {
  syncing,
  connected,
  inactive,
  noSignal,
}

/// Instantánea diagnóstica de telemetría para un vehículo individual.
@immutable
class SingleVehicleGpsState {
  final GpsTelemetryStatus status;
  final GpsUnit? unit;
  final String? message;
  final DateTime? lastAttemptAt;

  const SingleVehicleGpsState({
    required this.status,
    this.unit,
    this.message,
    this.lastAttemptAt,
  });

  const SingleVehicleGpsState.syncing()
      : status = GpsTelemetryStatus.syncing,
        unit = null,
        message = 'Sincronizando con ModoGPS...',
        lastAttemptAt = null;
}

final modoGpsServiceProvider = Provider<ModoGpsService>((ref) {
  final service = ModoGpsService();
  ref.onDispose(service.dispose);
  return service;
});

/// Proveedor diagnóstico en vivo para un vehículo por patente (ej: "JH-BZ-64").
/// Inyecta siempre `idEmpresa` desde el perfil autenticado para leer `configuraciones_empresa/{idEmpresa}`
/// sin caer en `secrets/modogps` (restringido por `firestore.rules` para `CHOFER`).
final singleVehicleGpsStatusProvider =
    StreamProvider.autoDispose.family<SingleVehicleGpsState, String>((ref, plate) {
  final service = ref.read(modoGpsServiceProvider);
  final profileScope = ref.watch(
    currentUserProfileProvider.select(
      (u) => (isLoading: u.isLoading, idEmpresa: u.value?.idEmpresa),
    ),
  );
  if (profileScope.isLoading) {
    return Stream<SingleVehicleGpsState>.value(
      const SingleVehicleGpsState.syncing(),
    );
  }
  final idEmpresa = (profileScope.idEmpresa ?? '').trim();
  if (idEmpresa.isEmpty) {
    return Stream<SingleVehicleGpsState>.value(
      const SingleVehicleGpsState(
        status: GpsTelemetryStatus.inactive,
        message: 'ModoGPS inactivo',
      ),
    );
  }
  return service.vehicleStatusStream(
    plate: plate,
    idEmpresa: idEmpresa,
  );
});

/// Proveedor derivado para observar la unidad GPS en vivo compartiendo el mismo polling de 30 s (`PRF-003`).
final singleVehicleGpsProvider =
    Provider.autoDispose.family<AsyncValue<GpsUnit?>, String>((ref, plate) {
  return ref
      .watch(singleVehicleGpsStatusProvider(plate))
      .whenData((state) => state.unit);
});

class GpsGeofence {
  final int id;
  final String name;
  final String description;
  final int type; // 1: line, 2: polygon, 3: circle
  final double radiusMeters;
  final LatLng center;
  final double minLat;
  final double maxLat;
  final double minLng;
  final double maxLng;

  GpsGeofence({
    required this.id,
    required this.name,
    required this.description,
    required this.type,
    required this.radiusMeters,
    required this.center,
    required this.minLat,
    required this.maxLat,
    required this.minLng,
    required this.maxLng,
  });

  bool contains(LatLng point) {
    // Tolerancia espacial para bordes o caleteras (~38m)
    const latMargin = 0.00035;
    const lngMargin = 0.00045;
    final inBox = point.latitude >= (minLat - latMargin) &&
        point.latitude <= (maxLat + latMargin) &&
        point.longitude >= (minLng - lngMargin) &&
        point.longitude <= (maxLng + lngMargin);

    if (!inBox) return false;

    // Si es círculo (3) o tiene radio/ancho definido
    if (type == 3 || radiusMeters > 0) {
      final distMeters = _haversineMeters(point.latitude, point.longitude, center.latitude, center.longitude);
      final maxAllowedDist = radiusMeters < 80 ? 80.0 : radiusMeters * 1.25;
      return distMeters <= maxAllowedDist;
    }

    return inBox;
  }

  static double _haversineMeters(double lat1, double lon1, double lat2, double lon2) {
    const r = 6371000.0;
    const toRad = 0.017453292519943295;
    final dLat = (lat2 - lat1) * toRad;
    final dLon = (lon2 - lon1) * toRad;
    final a = (math.sin(dLat / 2) * math.sin(dLat / 2)) +
        math.cos(lat1 * toRad) * math.cos(lat2 * toRad) * (math.sin(dLon / 2) * math.sin(dLon / 2));
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return r * c;
  }
}

class GpsUnit {
  final String id;
  final String plate;
  final String driverName;
  final LatLng position;
  final double speed;
  final String status; // 'online' (en movimiento), 'detenido', 'offline'
  final DateTime lastUpdate;
  final double? course;
  final bool? isIgnitionOn;
  final double? externalPower;
  final int? satellites;
  final String? currentGeofence; // Nombre de la geocerca actual (ej: "CASA-Base", "PUERTO_CORONEL")
  final double? altitude;
  final double? hardwareMileageKm;
  final int? internalBattery;
  final int? gsmSignal;

  bool get isRalenti => (isIgnitionOn == true) && (speed < 2.0);
  bool get isMoving => (isIgnitionOn == true) && (speed >= 2.0);
  bool get isEngineOff => (isIgnitionOn == false);

  GpsUnit({
    required this.id,
    required this.plate,
    required this.driverName,
    required this.position,
    required this.speed,
    required this.status,
    required this.lastUpdate,
    this.course,
    this.isIgnitionOn,
    this.externalPower,
    this.satellites,
    this.currentGeofence,
    this.altitude,
    this.hardwareMileageKm,
    this.internalBattery,
    this.gsmSignal,
  });
}

class GpsGeofenceStay {
  final String geofenceName;
  final DateTime entryTime;
  final DateTime exitTime;

  Duration get duration => exitTime.difference(entryTime);
  int get durationMinutes => duration.inMinutes;

  GpsGeofenceStay({
    required this.geofenceName,
    required this.entryTime,
    required this.exitTime,
  });
}

class GpsHistoricalPoint {
  final LatLng position;
  final double speed;
  final DateTime timestamp;
  final String? geofence;
  final double? altitude;

  GpsHistoricalPoint({
    required this.position,
    required this.speed,
    required this.timestamp,
    this.geofence,
    this.altitude,
  });
}

class GpsStop {
  final LatLng position;
  final DateTime startTime;
  final DateTime endTime;
  final int durationMinutes;
  final String? geofenceName;

  GpsStop({
    required this.position,
    required this.startTime,
    required this.endTime,
    required this.durationMinutes,
    this.geofenceName,
  });
}

/// Detección inteligente del inicio de jornada/viaje.
/// Cruza: primer GPS del día + primer movimiento real + encendido del motor.
class GpsJourneyStart {
  /// Timestamp del primer punto GPS recibido en el intervalo
  final DateTime firstGpsTime;

  /// Timestamp del primer movimiento real (speed > 3 km/h)
  final DateTime? firstMotionTime;

  /// Posición GPS donde se detectó el primer movimiento real
  final LatLng? firstMotionPosition;

  /// Si el primer mensaje del intervalo ya mostraba motor encendido (pwr_ext > 0)
  final bool engineOnAtStart;

  /// Nombre de la geocerca en el punto de inicio (si aplica)
  final String? startGeofenceName;

  /// Determinación final inteligente: el inicio "real" de la jornada
  /// Prioridad: firstMotionTime > firstGpsTime
  DateTime get determinedStartTime => firstMotionTime ?? firstGpsTime;
  LatLng? get determinedStartPosition => firstMotionPosition;

  GpsJourneyStart({
    required this.firstGpsTime,
    this.firstMotionTime,
    this.firstMotionPosition,
    required this.engineOnAtStart,
    this.startGeofenceName,
  });
}

/// Detección inteligente del término de jornada/viaje.
/// Cruza: último punto GPS reportado + última geocerca + estado final del motor/vehículo + duración total.
class GpsJourneyEnd {
  /// Timestamp del último punto GPS recibido en el intervalo
  final DateTime lastGpsTime;

  /// Posición GPS del último punto reportado
  final LatLng lastPosition;

  /// Velocidad en el último punto reportado (km/h)
  final double lastSpeed;

  /// Nombre de la geocerca donde terminó el viaje (si aplica)
  final String? endGeofenceName;

  /// Si el camión quedó detenido (speed < 3 km/h) al término
  final bool isStopped;

  /// Duración total estimada de la jornada desde el inicio determinado
  final Duration totalDuration;

  /// Determinación final de término de jornada
  DateTime get determinedEndTime => lastGpsTime;

  GpsJourneyEnd({
    required this.lastGpsTime,
    required this.lastPosition,
    required this.lastSpeed,
    this.endGeofenceName,
    required this.isStopped,
    required this.totalDuration,
  });
}

class GpsTripLeg {
  final int index;
  final String name; // ej: "Tramo 1 (Ida)", "Tramo 2 (Retorno)"
  final DateTime startTime;
  final DateTime endTime;
  final double distanceKm;
  final double maxSpeed;
  final double avgSpeed;
  final List<GpsHistoricalPoint> points;
  final Color color;

  GpsTripLeg({
    required this.index,
    required this.name,
    required this.startTime,
    required this.endTime,
    required this.distanceKm,
    required this.maxSpeed,
    required this.avgSpeed,
    required this.points,
    required this.color,
  });
}

class GpsHistoricalTrip {
  final String plate;
  final DateTime startTime;
  final DateTime endTime;
  final double totalDistanceKm;
  final double maxSpeed;
  final double avgSpeed;
  final int totalPoints;
  final List<GpsGeofenceStay> stays;
  final List<String> routePattern;
  final List<GpsHistoricalPoint> points;
  final List<GpsTripLeg> legs;
  final List<GpsStop> stops;
  final GpsJourneyStart? journeyStart;
  final GpsJourneyEnd? journeyEnd;
  final int idleMinutes;
  final double idleFuelLiters;

  GpsHistoricalTrip({
    required this.plate,
    this.idleMinutes = 0,
    this.idleFuelLiters = 0.0,
    required this.startTime,
    required this.endTime,
    required this.totalDistanceKm,
    required this.maxSpeed,
    required this.avgSpeed,
    required this.totalPoints,
    required this.stays,
    required this.routePattern,
    required this.points,
    this.legs = const [],
    this.stops = const [],
    this.journeyStart,
    this.journeyEnd,
  });
}

class ModoGpsService {
  static const String _defaultHost = 'https://hst-api.wialon.com';
  static const Duration hostCacheTtl = Duration(hours: 2);
  static const Duration defaultPollingInterval = Duration(seconds: 30);
  static const Duration requestTimeout = Duration(seconds: 8);

  static final RegExp _alnumRegex = RegExp(r'[^a-zA-Z0-9]');
  static final RegExp _tokenExtractRegex = RegExp(r'(?:access_token|token)=([a-fA-F0-9]+)');

  static String normalizePlate(String raw) => raw.replaceAll(_alnumRegex, '').toUpperCase();

  final FirebaseFirestore? _firestoreOverride;
  final DateTime Function() _now;
  final http.Client _httpClient;
  final bool _ownsHttpClient;
  bool _isDisposed = false;
  String? _cachedEid;
  String? _cachedEidEmpresa;
  String? _cachedToken;
  String? _cachedTokenEmpresa;
  DateTime? _secretsTokenDeniedAt;
  DateTime? _lastLoginTime;
  String? _cachedHost;
  String? _cachedHostEmpresa;
  DateTime? _cachedHostAt;

  ModoGpsService({
    FirebaseFirestore? firestore,
    DateTime Function()? now,
    http.Client? httpClient,
  })  : _firestoreOverride = firestore,
        _now = now ?? DateTime.now,
        _httpClient = httpClient ?? http.Client(),
        _ownsHttpClient = httpClient == null;

  FirebaseFirestore get _firestore => _firestoreOverride ?? FirebaseFirestore.instance;

  /// Libera recursos HTTP y cachés en memoria (`PRF-003`, `PRF-005`).
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    resetSession();
    if (_ownsHttpClient) {
      _httpClient.close();
    }
  }

  /// Ejecuta una solicitud Wialon con timeout estricto (`<= 8 s`) y cliente HTTP reutilizable.
  Future<Map<String, dynamic>> _requestWialon(String url) async {
    if (kIsWeb) {
      return callWialon(url).timeout(requestTimeout);
    }
    final res = await _httpClient.get(Uri.parse(url)).timeout(requestTimeout);
    if (res.statusCode == 200) {
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
    }
    throw Exception('Error en respuesta Wialon (${res.statusCode})');
  }

  /// Stream de flota bajo demanda con polling espaciado a 30 s (`PRF-003`).
  /// No realiza ningún polling sin oyentes activos y detiene el temporizador al pausar o cancelar.
  Stream<List<GpsUnit>> fleetStream({
    String? idEmpresa,
    Duration interval = defaultPollingInterval,
  }) {
    final effectiveInterval = interval < const Duration(milliseconds: 50)
        ? defaultPollingInterval
        : interval;
    Timer? timer;
    var active = false;
    var inFlight = false;
    late final StreamController<List<GpsUnit>> controller;

    Future<void> pollOnce() async {
      if (!active || _isDisposed || inFlight || controller.isClosed || !controller.hasListener) {
        return;
      }
      inFlight = true;
      try {
        final units = await fetchFleetData(idEmpresa: idEmpresa);
        if (active && !_isDisposed && !controller.isClosed && controller.hasListener) {
          controller.add(units);
        }
      } catch (e) {
        AppLogger.e('[ModoGPS] Error en polling de flota', e);
      } finally {
        inFlight = false;
        if (active && !_isDisposed && !controller.isClosed && controller.hasListener) {
          timer?.cancel();
          timer = Timer(effectiveInterval, pollOnce);
        }
      }
    }

    controller = StreamController<List<GpsUnit>>(
      onListen: () {
        active = true;
        unawaited(pollOnce());
      },
      onPause: () {
        active = false;
        timer?.cancel();
        timer = null;
      },
      onResume: () {
        if (controller.isClosed) return;
        active = true;
        unawaited(pollOnce());
      },
      onCancel: () {
        active = false;
        timer?.cancel();
        timer = null;
        if (!controller.isClosed) {
          unawaited(controller.close());
        }
      },
    );

    return controller.stream;
  }

  /// Stream diagnóstico para una patente específica en cabina (polling 30 s, timeout <= 8 s).
  /// Distingue explícitamente entre sincronizando, conectado, sin configuración (inactivo)
  /// y sin señal/timeout/unidad no vinculada para evitar estados eternos de "Sincronizando...".
  Stream<SingleVehicleGpsState> vehicleStatusStream({
    required String plate,
    String? idEmpresa,
    Duration interval = defaultPollingInterval,
  }) {
    final cleanTarget = normalizePlate(plate);
    if (cleanTarget.isEmpty) {
      return Stream<SingleVehicleGpsState>.value(
        SingleVehicleGpsState(
          status: GpsTelemetryStatus.inactive,
          message: 'ModoGPS inactivo',
          lastAttemptAt: _now(),
        ),
      );
    }

    final effectiveInterval = interval < const Duration(milliseconds: 50)
        ? defaultPollingInterval
        : interval;
    Timer? timer;
    var active = false;
    var inFlight = false;
    late final StreamController<SingleVehicleGpsState> controller;

    Future<void> pollOnce() async {
      if (!active || _isDisposed || inFlight || controller.isClosed || !controller.hasListener) {
        return;
      }
      inFlight = true;
      try {
        final token = await _getToken(idEmpresa: idEmpresa);
        if (!active || _isDisposed || controller.isClosed || !controller.hasListener) {
          return;
        }
        if (token == null || token.isEmpty) {
          controller.add(
            SingleVehicleGpsState(
              status: GpsTelemetryStatus.inactive,
              message: 'ModoGPS inactivo',
              lastAttemptAt: _now(),
            ),
          );
          return;
        }

        final units = await fetchFleetData(idEmpresa: idEmpresa);
        if (!active || _isDisposed || controller.isClosed || !controller.hasListener) {
          return;
        }

        GpsUnit? matched;
        for (final u in units) {
          if (normalizePlate(u.plate) == cleanTarget) {
            matched = u;
            break;
          }
        }
        if (matched == null && cleanTarget.length >= 6) {
          for (final u in units) {
            if (normalizePlate(u.plate).contains(cleanTarget)) {
              matched = u;
              break;
            }
          }
        }

        if (matched == null) {
          controller.add(
            SingleVehicleGpsState(
              status: GpsTelemetryStatus.noSignal,
              message: 'Sin señal ModoGPS',
              lastAttemptAt: _now(),
            ),
          );
        } else {
          final age = _now().difference(matched.lastUpdate);
          final isStaleOffline = matched.status == 'offline' && age > const Duration(hours: 2);
          controller.add(
            SingleVehicleGpsState(
              status: isStaleOffline ? GpsTelemetryStatus.noSignal : GpsTelemetryStatus.connected,
              unit: matched,
              message: isStaleOffline ? 'Sin señal ModoGPS' : null,
              lastAttemptAt: _now(),
            ),
          );
        }
      } catch (e) {
        AppLogger.e('[ModoGPS] Error consultando telemetría de unidad', e);
        if (active && !_isDisposed && !controller.isClosed && controller.hasListener) {
          controller.add(
            SingleVehicleGpsState(
              status: GpsTelemetryStatus.noSignal,
              message: 'Sin señal ModoGPS',
              lastAttemptAt: _now(),
            ),
          );
        }
      } finally {
        inFlight = false;
        if (active && !_isDisposed && !controller.isClosed && controller.hasListener) {
          timer?.cancel();
          timer = Timer(effectiveInterval, pollOnce);
        }
      }
    }

    controller = StreamController<SingleVehicleGpsState>(
      onListen: () {
        active = true;
        if (!controller.isClosed) {
          controller.add(const SingleVehicleGpsState.syncing());
        }
        unawaited(pollOnce());
      },
      onPause: () {
        active = false;
        timer?.cancel();
        timer = null;
      },
      onResume: () {
        if (controller.isClosed) return;
        active = true;
        unawaited(pollOnce());
      },
      onCancel: () {
        active = false;
        timer?.cancel();
        timer = null;
        if (!controller.isClosed) {
          unawaited(controller.close());
        }
      },
    );

    return controller.stream;
  }

  /// Limpia todas las cachés de sesión en memoria al cerrar sesión o cambiar de tenant (`SEC-015`).
  void resetSession() {
    _cachedEid = null;
    _cachedEidEmpresa = null;
    _cachedToken = null;
    _cachedTokenEmpresa = null;
    _secretsTokenDeniedAt = null;
    _lastLoginTime = null;
    _cachedHost = null;
    _cachedHostEmpresa = null;
    _cachedHostAt = null;
    _cachedFleet = null;
    _cachedFleetEmpresa = null;
    _lastFleetFetch = null;
    _cachedGeofences = null;
    _cachedGeofencesEmpresa = null;
    _lastGeofencesFetch = null;
  }

  /// Extrae el token limpio si el usuario pegó la URL completa de ModoGPS o solo el token
  static String extractToken(String rawInput) {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return '';

    // Si viene como URL completa: ...access_token=XXXXX&...
    final match = _tokenExtractRegex.firstMatch(trimmed);
    if (match != null && match.group(1) != null) {
      return match.group(1)!;
    }

    return trimmed;
  }

  /// Guarda el token (y host opcional `modogps_host`) exclusivamente en
  /// `configuraciones_empresa/{idEmpresa}` (`SEC-018`, `ARQ-016`).
  /// Nunca escribe en el documento global `secrets/modogps` ni en la colección legacy `config_empresas`.
  Future<void> saveToken(String rawInput, {String? idEmpresa, String? host}) async {
    final cleanToken = extractToken(rawInput);
    if (cleanToken.isEmpty) {
      throw Exception('El token ingresado no es válido');
    }

    final normalizedEmpresa = (idEmpresa ?? '').trim();
    if (normalizedEmpresa.isEmpty) {
      throw Exception('No se pudo identificar la empresa para guardar el token de ModoGPS.');
    }

    final payload = <String, dynamic>{
      'modogps_token': cleanToken,
      'modogps_updated_at': _now().toIso8601String(),
    };

    var cleanHost = (host ?? '').trim();
    if (cleanHost.isNotEmpty) {
      if (cleanHost.startsWith('http://')) {
        cleanHost = cleanHost.replaceFirst('http://', 'https://');
      } else if (!cleanHost.startsWith('https://')) {
        cleanHost = 'https://$cleanHost';
      }
      while (cleanHost.endsWith('/')) {
        cleanHost = cleanHost.substring(0, cleanHost.length - 1);
      }
      payload['modogps_host'] = cleanHost;
    }

    await _firestore
        .collection('configuraciones_empresa')
        .doc(normalizedEmpresa)
        .set(payload, SetOptions(merge: true));

    // Resetear sesión y cachés para forzar re-autenticación inmediata
    resetSession();
  }

  Future<String?> _getToken({String? idEmpresa}) async {
    final normalizedEmpresa = (idEmpresa ?? '').trim();
    if (_cachedToken != null &&
        _cachedToken!.isNotEmpty &&
        _cachedTokenEmpresa == normalizedEmpresa) {
      return _cachedToken;
    }

    // 1. Intentar desde la colección unificada `configuraciones_empresa/{idEmpresa}` (`ARQ-016`)
    if (normalizedEmpresa.isNotEmpty) {
      try {
        final doc = await _firestore.collection('configuraciones_empresa').doc(normalizedEmpresa).get();
        if (doc.exists && doc.data() != null) {
          final token = doc.data()!['modogps_token'] as String?;
          if (token != null && token.trim().isNotEmpty) {
            _cachedToken = token.trim();
            _cachedTokenEmpresa = normalizedEmpresa;
            return _cachedToken;
          }
        }
      } catch (_) {}

      // 1b. Fallback legacy de lectura retrocompatible en `config_empresas/{idEmpresa}`
      //     sin borrar ni mutar tokens previos en producción (`ARQ-016`).
      try {
        final legacyDoc = await _firestore.collection('config_empresas').doc(normalizedEmpresa).get();
        if (legacyDoc.exists && legacyDoc.data() != null) {
          final token = legacyDoc.data()!['modogps_token'] as String?;
          if (token != null && token.trim().isNotEmpty) {
            _cachedToken = token.trim();
            _cachedTokenEmpresa = normalizedEmpresa;
            return _cachedToken;
          }
        }
      } catch (_) {}
    }

    // 2. Intentar desde secrets/modogps (con caché negativo de 2h si permission-denied en cuentas CHOFER)
    final now = _now();
    final skipSecretsFallback = _secretsTokenDeniedAt != null &&
        !now.difference(_secretsTokenDeniedAt!).isNegative &&
        now.difference(_secretsTokenDeniedAt!) < hostCacheTtl;
    if (!skipSecretsFallback) {
      try {
        final doc = await _firestore.collection('secrets').doc('modogps').get();
        if (doc.exists && doc.data() != null) {
          final token = doc.data()!['token'] as String?;
          if (token != null && token.trim().isNotEmpty) {
            _cachedToken = token.trim();
            _cachedTokenEmpresa = normalizedEmpresa;
            return _cachedToken;
          }
        }
      } catch (e) {
        _secretsTokenDeniedAt = now;
        AppLogger.d('[ModoGPS] Fallback secrets/modogps omitido en caché negativo (2h)');
      }
    }

    return null;
  }

  Future<String> _getHost({String? idEmpresa}) async {
    final normalizedEmpresa = (idEmpresa ?? '').trim();
    final now = _now();
    if (_cachedHost != null &&
        _cachedHostEmpresa == normalizedEmpresa &&
        _cachedHostAt != null) {
      final elapsed = now.difference(_cachedHostAt!);
      if (!elapsed.isNegative && elapsed < hostCacheTtl) {
        return _cachedHost!;
      }
    }

    String resolvedHost = _defaultHost;
    var foundTenantHost = false;

    // 1. Aislamiento por tenant: leer `modogps_host` desde configuraciones_empresa/{idEmpresa}
    //    y fallback legacy config_empresas/{idEmpresa}. Nunca consultar `secrets/modogps`
    //    cuando existe `idEmpresa` para evitar lecturas denegadas en sesiones CHOFER.
    if (normalizedEmpresa.isNotEmpty) {
      try {
        final doc = await _firestore
            .collection('configuraciones_empresa')
            .doc(normalizedEmpresa)
            .get();
        if (doc.exists && doc.data() != null) {
          final host = doc.data()!['modogps_host'] as String?;
          if (host != null && host.trim().isNotEmpty) {
            resolvedHost = host.trim();
            foundTenantHost = true;
          }
        }
      } catch (_) {}

      if (!foundTenantHost) {
        try {
          final legacyDoc = await _firestore
              .collection('config_empresas')
              .doc(normalizedEmpresa)
              .get();
          if (legacyDoc.exists && legacyDoc.data() != null) {
            final host = legacyDoc.data()!['modogps_host'] as String?;
            if (host != null && host.trim().isNotEmpty) {
              resolvedHost = host.trim();
              foundTenantHost = true;
            }
          }
        } catch (_) {}
      }
    } else {
      // Fallback global legacy solo cuando no hay idEmpresa en contexto
      try {
        final doc = await _firestore.collection('secrets').doc('modogps').get();
        if (doc.exists && doc.data() != null) {
          final host = doc.data()!['host'] as String?;
          if (host != null && host.trim().isNotEmpty) {
            resolvedHost = host.trim();
          }
        }
      } catch (e) {
        // Caché negativo (ej. permission-denied):
        // cachea _defaultHost igualmente por 2 h para evitar lecturas rechazadas en cada tick.
        AppLogger.d('[ModoGPS] Fallback host en caché negativo (2h)');
      }
    }

    if (resolvedHost.startsWith('http://')) {
      resolvedHost = resolvedHost.replaceFirst('http://', 'https://');
    }
    while (resolvedHost.endsWith('/')) {
      resolvedHost = resolvedHost.substring(0, resolvedHost.length - 1);
    }

    _cachedHost = resolvedHost;
    _cachedHostEmpresa = normalizedEmpresa;
    _cachedHostAt = now;
    return resolvedHost;
  }

  @visibleForTesting
  Future<String> resolveHostForTesting({String? idEmpresa}) => _getHost(idEmpresa: idEmpresa);

  @visibleForTesting
  Future<String?> resolveTokenForTesting({String? idEmpresa}) => _getToken(idEmpresa: idEmpresa);

  Future<String?> _ensureSession({String? idEmpresa}) async {
    final normalizedEmpresa = (idEmpresa ?? '').trim();
    if (_cachedEid != null &&
        _cachedEidEmpresa == normalizedEmpresa &&
        _lastLoginTime != null) {
      if (DateTime.now().difference(_lastLoginTime!) < const Duration(hours: 2)) {
        return _cachedEid!;
      }
    }

    final token = await _getToken(idEmpresa: idEmpresa);
    if (token == null || token.isEmpty) {
      AppLogger.d('[ModoGPS] Sin credencial configurada en Firestore para esta empresa.');
      return null;
    }

    final host = await _getHost(idEmpresa: idEmpresa);
    final loginUrl = '$host/wialon/ajax.html?svc=token/login&params=${Uri.encodeComponent(jsonEncode({'token': token}))}';

    final res = await _requestWialon(loginUrl);
    if (res['error'] != null && res['error'] != 0) {
      throw Exception('Error autenticando en ModoGPS (Código: ${res['error']})');
    }

    final eid = res['eid'] as String?;
    if (eid == null || eid.isEmpty) {
      throw Exception('ModoGPS no retornó un ID de sesión válido');
    }

    _cachedEid = eid;
    _cachedEidEmpresa = normalizedEmpresa;
    _lastLoginTime = DateTime.now();
    return eid;
  }

  List<GpsGeofence>? _cachedGeofences;
  String? _cachedGeofencesEmpresa;
  DateTime? _lastGeofencesFetch;
  List<GpsUnit>? _cachedFleet;
  String? _cachedFleetEmpresa;
  DateTime? _lastFleetFetch;

  /// Obtiene las geocercas configuradas en ModoGPS (avl_resource)
  Future<List<GpsGeofence>> fetchGeofences({String? idEmpresa, bool forceRefresh = false}) async {
    final normalizedEmpresa = (idEmpresa ?? '').trim();
    if (!forceRefresh &&
        _cachedGeofences != null &&
        _cachedGeofencesEmpresa == normalizedEmpresa &&
        _lastGeofencesFetch != null) {
      if (DateTime.now().difference(_lastGeofencesFetch!) < const Duration(minutes: 15)) {
        return _cachedGeofences!;
      }
    }

    try {
      final host = await _getHost(idEmpresa: idEmpresa);
      final eid = await _ensureSession(idEmpresa: idEmpresa);
      if (eid == null) return [];

      final spec = {
        'spec': {
          'itemsType': 'avl_resource',
          'propName': 'sys_name',
          'propValueMask': '*',
          'sortType': 'sys_name',
        },
        'force': 1,
        'flags': 4096 + 1, // 4096 = zonas (geocercas)
        'from': 0,
        'to': 0,
      };

      final url = '$host/wialon/ajax.html?svc=core/search_items&params=${Uri.encodeComponent(jsonEncode(spec))}&sid=$eid';
      final res = await _requestWialon(url);

      if (res['items'] is! List) return _cachedGeofences ?? [];

      final geofences = <GpsGeofence>[];
      for (final item in (res['items'] as List)) {
        if (item is! Map || item['zl'] is! Map) continue;
        final zonesMap = item['zl'] as Map;
        for (final entry in zonesMap.entries) {
          final z = entry.value;
          if (z is! Map) continue;
          final b = z['b'] as Map?;
          if (b == null) continue;

          final cenY = (b['cen_y'] as num?)?.toDouble() ?? 0.0;
          final cenX = (b['cen_x'] as num?)?.toDouble() ?? 0.0;
          final minY = (b['min_y'] as num?)?.toDouble() ?? cenY;
          final maxY = (b['max_y'] as num?)?.toDouble() ?? cenY;
          final minX = (b['min_x'] as num?)?.toDouble() ?? cenX;
          final maxX = (b['max_x'] as num?)?.toDouble() ?? cenX;
          final w = (z['w'] as num?)?.toDouble() ?? 100.0;

          geofences.add(GpsGeofence(
            id: (z['id'] as num?)?.toInt() ?? 0,
            name: z['n']?.toString() ?? 'Zona',
            description: z['d']?.toString() ?? '',
            type: (z['t'] as num?)?.toInt() ?? 3,
            radiusMeters: w,
            center: LatLng(cenY, cenX),
            minLat: minY,
            maxLat: maxY,
            minLng: minX,
            maxLng: maxX,
          ));
        }
      }

      _cachedGeofences = geofences;
      _cachedGeofencesEmpresa = normalizedEmpresa;
      _lastGeofencesFetch = DateTime.now();
      AppLogger.d('[ModoGPS] Geocercas cargadas: ${geofences.length}');
      return geofences;
    } catch (e) {
      AppLogger.e('[ModoGPS] Error cargando geocercas', e);
      return _cachedGeofencesEmpresa == normalizedEmpresa ? (_cachedGeofences ?? []) : [];
    }
  }

  Future<List<GpsUnit>> fetchFleetData({String? idEmpresa}) async {
    final normalizedEmpresa = (idEmpresa ?? '').trim();
    // Si se consultó hace menos de 3 segundos para la misma empresa, retornar la caché para no saturar API
    if (_cachedFleet != null &&
        _cachedFleetEmpresa == normalizedEmpresa &&
        _lastFleetFetch != null) {
      if (DateTime.now().difference(_lastFleetFetch!) < const Duration(seconds: 3)) {
        return _cachedFleet!;
      }
    }

    try {
      final host = await _getHost(idEmpresa: idEmpresa);
      String? eid = await _ensureSession(idEmpresa: idEmpresa);
      if (eid == null) return [];

      final searchParams = {
        'spec': {
          'itemsType': 'avl_unit',
          'propName': 'sys_name',
          'propValueMask': '*',
          'sortType': 'sys_name',
        },
        'force': 1,
        'flags': 3150849, // 1 (base) + 1024 (pos) + 4096 (sensors) + 1048576 (last message & prms) + 2097152 (status)
        'from': 0,
        'to': 0,
      };

      var searchUrl = '$host/wialon/ajax.html?svc=core/search_items&params=${Uri.encodeComponent(jsonEncode(searchParams))}&sid=$eid';
      var res = await _requestWialon(searchUrl);

      // Si la sesión expiró (error 1 en Wialon), re-autenticar una vez
      if (res['error'] == 1) {
        _cachedEid = null;
        eid = await _ensureSession(idEmpresa: idEmpresa);
        if (eid == null) return [];
        searchUrl = '$host/wialon/ajax.html?svc=core/search_items&params=${Uri.encodeComponent(jsonEncode(searchParams))}&sid=$eid';
        res = await _requestWialon(searchUrl);
      }

      if (res['error'] != null && res['error'] != 0) {
        throw Exception('Error al consultar unidades en ModoGPS (Código: ${res['error']})');
      }

      final items = res['items'] as List?;
      if (items == null) return [];

      // Cargar geocercas en memoria para etiquetar cada unidad en vivo
      final geofences = await fetchGeofences(idEmpresa: idEmpresa);
      final units = <GpsUnit>[];

      for (final item in items) {
        if (item is! Map) continue;
        final name = item['nm']?.toString() ?? 'S/P';
        final id = item['id']?.toString() ?? '';
        final pos = item['pos'] as Map?;
        final netconn = item['netconn'] as num? ?? 0;
        final lmsg = item['lmsg'] as Map?;
        final prms = item['prms'] as Map?;
        final p = (lmsg?['p'] as Map?);

        // Alimentación externa (batería camión en voltios)
        final pwrExt = ((prms?['pwr_ext'] as Map?)?['v'] as num?)?.toDouble() ??
            (p?['pwr_ext'] as num?)?.toDouble();

        // Contacto / Motor (ACC físico del GPS)
        // NOTA CLAVE: pwr_ext > 0 solo significa energizado.
        // Motor encendido requiere estrictamente acc == 1 (o in1 == 1)
        int? accVal;
        if (prms != null && prms['acc'] is Map) {
          accVal = (prms['acc']['v'] as num?)?.toInt();
        }
        accVal ??= (p?['acc'] as num?)?.toInt();
        if (accVal == null && prms != null && prms['in1'] is Map) {
          accVal = (prms['in1']['v'] as num?)?.toInt();
        }
        accVal ??= (p?['in1'] as num?)?.toInt();

        final isIgnitionOn = accVal != null ? (accVal == 1) : null;

        // Odómetro nativo de hardware acumulado por el GPS (metros -> km)
        final mileageM = ((prms?['mileage'] as Map?)?['v'] as num?)?.toDouble() ??
            (p?['mileage'] as num?)?.toDouble();
        final hardwareKm = mileageM != null ? (mileageM / 1000.0) : null;

        // Batería interna (%) y señal GSM (barras)
        final batteryVal = ((prms?['voltage'] as Map?)?['v'] as num?)?.toInt() ??
            (p?['voltage'] as num?)?.toInt();
        final gsmVal = ((prms?['gsm'] as Map?)?['v'] as num?)?.toInt() ??
            (p?['gsm'] as num?)?.toInt();

        if (pos != null) {
          final lat = (pos['y'] as num?)?.toDouble() ?? 0.0;
          final lng = (pos['x'] as num?)?.toDouble() ?? 0.0;
          final speed = (pos['s'] as num?)?.toDouble() ?? 0.0;
          final course = (pos['c'] as num?)?.toDouble();
          final alt = (pos['z'] as num?)?.toDouble();
          final satCount = pos['sc'] as int?;
          final timestamp = pos['t'] != null
              ? DateTime.fromMillisecondsSinceEpoch((pos['t'] as int) * 1000)
              : DateTime.now();

          String status;
          if (netconn == 1) {
            status = speed > 2.0 ? 'online' : 'detenido';
          } else {
            status = 'offline';
          }

          final point = LatLng(lat, lng);
          String? currentZoneName;
          for (final zone in geofences) {
            if (zone.contains(point)) {
              currentZoneName = zone.name;
              break;
            }
          }

          units.add(GpsUnit(
            id: id,
            plate: name,
            driverName: 'Conductor Asignado',
            position: point,
            speed: speed,
            status: status,
            lastUpdate: timestamp,
            course: course,
            isIgnitionOn: isIgnitionOn,
            externalPower: pwrExt,
            satellites: satCount,
            currentGeofence: currentZoneName,
            altitude: alt,
            hardwareMileageKm: hardwareKm,
            internalBattery: batteryVal,
            gsmSignal: gsmVal,
          ));
        }
      }

      _cachedFleet = units;
      _cachedFleetEmpresa = normalizedEmpresa;
      _lastFleetFetch = DateTime.now();
      return units;
    } catch (e) {
      AppLogger.e('[ModoGPS] fetchFleetData error', e);
      rethrow;
    }
  }

  /// Descarga el recorrido exacto entre startTime y endTime para una patente
  /// y detecta automáticamente las geocercas visitadas, paradas y km reales
  Future<GpsHistoricalTrip?> fetchTripInterval({
    required String plate,
    required DateTime startTime,
    required DateTime endTime,
    String? idEmpresa,
  }) async {
    try {
      final host = await _getHost(idEmpresa: idEmpresa);
      var eid = await _ensureSession(idEmpresa: idEmpresa);
      if (eid == null) return null;
      final cleanTarget = normalizePlate(plate);

      // 1. Buscar la unidad para obtener su ID numérico en Wialon
      final specUnit = {
        'spec': {
          'itemsType': 'avl_unit',
          'propName': 'sys_name',
          'propValueMask': '*',
          'sortType': 'sys_name',
        },
        'force': 1,
        'flags': 1,
        'from': 0,
        'to': 0,
      };

      var uUrl = '$host/wialon/ajax.html?svc=core/search_items&params=${Uri.encodeComponent(jsonEncode(specUnit))}&sid=$eid';
      var uRes = await _requestWialon(uUrl);
      if (uRes['error'] == 1) {
        _cachedEid = null;
        eid = await _ensureSession(idEmpresa: idEmpresa);
        if (eid == null) return null;
        uUrl = '$host/wialon/ajax.html?svc=core/search_items&params=${Uri.encodeComponent(jsonEncode(specUnit))}&sid=$eid';
        uRes = await _requestWialon(uUrl);
      }
      if (uRes['error'] != null && uRes['error'] != 0) {
        throw Exception('Wialon search_items error ${uRes['error']}');
      }
      final items = uRes['items'] as List?;
      if (items == null || items.isEmpty) return null;

      dynamic matchedItem;
      for (final it in items) {
        final nm = normalizePlate(it['nm']?.toString() ?? '');
        if (nm == cleanTarget) {
          matchedItem = it;
          break;
        }
      }
      if (matchedItem == null) {
        AppLogger.d('[ModoGPS] Unidad solicitada no encontrada en Wialon (${items.length} unidades).');
        return null;
      }

      final unitId = matchedItem['id'];
      if (unitId == null) return null;

      // 2. Cargar TODOS los mensajes del intervalo mediante paginación por tiempo
      // Sin este bucle, Wialon corta a los primeros 2000 mensajes en viajes largos/multi-día.
      final timeFrom = startTime.millisecondsSinceEpoch ~/ 1000;
      final timeTo = endTime.millisecondsSinceEpoch ~/ 1000;
      const int batchSize = 2000;
      const int maxBatches = 25; // Hasta 50.000 mensajes

      final List<dynamic> rawMsgs = [];
      int currentFrom = timeFrom;
      final Set<String> seenMsgKeys = {};

      for (int batch = 0; batch < maxBatches && currentFrom <= timeTo; batch++) {
        final loadParams = {
          'itemId': unitId,
          'timeFrom': currentFrom,
          'timeTo': timeTo,
          'flags': 1,        // 1 (posición; 257 en flagsMask filtraba mensajes sin bit 256)
          'flagsMask': 1,
          'loadCount': batchSize,
        };

        var mUrl = '$host/wialon/ajax.html?svc=messages/load_interval&params=${Uri.encodeComponent(jsonEncode(loadParams))}&sid=$eid';
        var mRes = await _requestWialon(mUrl);
        if (mRes['error'] == 1) {
          _cachedEid = null;
          eid = await _ensureSession(idEmpresa: idEmpresa);
          if (eid == null) return null;
          mUrl = '$host/wialon/ajax.html?svc=messages/load_interval&params=${Uri.encodeComponent(jsonEncode(loadParams))}&sid=$eid';
          mRes = await _requestWialon(mUrl);
        }
        if (mRes['error'] != null && mRes['error'] != 0) {
          throw Exception('Wialon load_interval error ${mRes['error']}');
        }
        final batchMsgs = mRes['messages'] as List?;
        if (batchMsgs == null || batchMsgs.isEmpty) break;

        int? lastTsInBatch;
        for (final msg in batchMsgs) {
          if (msg is! Map) continue;
          final ts = (msg['t'] as num?)?.toInt();
          final pos = msg['pos'] as Map?;
          final key = '${ts ?? 0}_${pos?['y'] ?? 0}_${pos?['x'] ?? 0}';
          if (seenMsgKeys.add(key)) {
            rawMsgs.add(msg);
          }
          if (ts != null) {
            lastTsInBatch = ts;
          }
        }

        // Si el lote trajo menos del máximo, ya no quedan más mensajes en el intervalo
        if (batchMsgs.length < batchSize || lastTsInBatch == null) {
          break;
        }

        // Avanzar ventana evitando loop infinito si todos los mensajes tienen el mismo segundo
        currentFrom = lastTsInBatch > currentFrom ? lastTsInBatch : (currentFrom + 1);
      }

      if (rawMsgs.isEmpty) return null;

      final geofences = await fetchGeofences(idEmpresa: idEmpresa);
      final points = <GpsHistoricalPoint>[];

      double totalDistMeters = 0.0;
      double maxSpeed = 0.0;
      double speedSum = 0.0;
      int speedCount = 0;
      int idleSeconds = 0;
      DateTime? prevTs;
      LatLng? prevPos;

      String? currentZone;
      DateTime? currentZoneEntry;
      final stays = <GpsGeofenceStay>[];
      final routePattern = <String>[];

      // ── Variables para detección inteligente de inicio de jornada ──
      DateTime? firstGpsTime;
      LatLng? firstMotionPosition;
      DateTime? firstMotionTime;
      bool engineOnAtStart = false;
      String? startGeofenceName;

      for (final m in rawMsgs) {
        if (m is! Map || m['pos'] == null) continue;
        final pos = m['pos'] as Map;
        final lat = (pos['y'] as num?)?.toDouble() ?? 0.0;
        final lng = (pos['x'] as num?)?.toDouble() ?? 0.0;
        final speed = (pos['s'] as num?)?.toDouble() ?? 0.0;
        final altitude = (pos['z'] as num?)?.toDouble();
        final tsSec = (m['t'] as num?)?.toInt() ?? 0;
        final timestamp = DateTime.fromMillisecondsSinceEpoch(tsSec * 1000);

        // Ignorar puntos con coordenadas nulas o inválidas
        if (lat == 0.0 && lng == 0.0) continue;

        final point = LatLng(lat, lng);

        // ── Detección inteligente de inicio de jornada ────────────────
        if (firstGpsTime == null) {
          // Primer punto GPS del día → hora real en que el dispositivo arrancó
          firstGpsTime = timestamp;

          // Leer sensor de motor del primer mensaje:
          // Wialon puede reportar pwr_ext (energía externa) o acc en m['p']
          final msgParams = m['p'] as Map?;
          final acc = (msgParams?['acc'] as num?) ??  // sensor ACC
                      (msgParams?['ACC'] as num?) ??  // algunas configs mayúsculas
                      (msgParams?['din1'] as num?) ??
                      (msgParams?['in1'] as num?) ?? 0;  // entrada digital 1 (ignition)
          engineOnAtStart = acc > 0;

          // Geocerca del punto de partida
          for (final z in geofences) {
            if (z.contains(point)) {
              startGeofenceName = z.name;
              break;
            }
          }
        }

        // Primer movimiento real: velocidad supera umbral de ruido (> 3 km/h)
        if (firstMotionTime == null && speed > 3.0) {
          firstMotionTime = timestamp;
          firstMotionPosition = point;
        }
        // ─────────────────────────────────────────────────────────────

        if (prevPos != null) {
          final segMeters = GpsGeofence._haversineMeters(prevPos.latitude, prevPos.longitude, lat, lng);
          // Filtrar saltos irreales por pérdida/rebote de señal (> 50 km entre dos mensajes seguidos)
          if (segMeters < 50000) {
            totalDistMeters += segMeters;
          }
        }
        if (prevTs != null) {
          final msgParams = m['p'] as Map?;
          final acc = (msgParams?['acc'] as num?) ??
              (msgParams?['ACC'] as num?) ??
              (msgParams?['din1'] as num?) ??
              (msgParams?['in1'] as num?) ??
              0;
          final dtSec = timestamp.difference(prevTs).inSeconds;
          if (acc > 0 && speed <= 3.0 && dtSec > 0 && dtSec <= 600) {
            idleSeconds += dtSec;
          }
        }
        prevTs = timestamp;
        prevPos = point;

        if (speed > maxSpeed) maxSpeed = speed;
        speedSum += speed;
        speedCount++;

        String? foundZone;
        for (final z in geofences) {
          if (z.contains(point)) {
            foundZone = z.name;
            break;
          }
        }

        points.add(GpsHistoricalPoint(
          position: point,
          speed: speed,
          timestamp: timestamp,
          geofence: foundZone,
          altitude: altitude,
        ));

        // Detectar transiciones de geocerca
        if (foundZone != currentZone) {
          if (currentZone != null && currentZoneEntry != null) {
            final durMin = timestamp.difference(currentZoneEntry).inMinutes;
            // FILTRO DE GEOCERCA: Solo registrar estadía si estuvo al menos 3 minutos
            // (evita pasadas en ruta a alta velocidad como en Orizon)
            if (durMin >= 3) {
              stays.add(GpsGeofenceStay(
                geofenceName: currentZone,
                entryTime: currentZoneEntry,
                exitTime: timestamp,
              ));
            }
          }
          if (foundZone != null) {
            currentZoneEntry = timestamp;
            if (routePattern.isEmpty || routePattern.last != foundZone) {
              routePattern.add(foundZone);
            }
          }
          currentZone = foundZone;
        }
      }

      if (currentZone != null && currentZoneEntry != null && points.isNotEmpty) {
        final durMin = points.last.timestamp.difference(currentZoneEntry).inMinutes;
        if (durMin >= 3) {
          stays.add(GpsGeofenceStay(
            geofenceName: currentZone,
            entryTime: currentZoneEntry,
            exitTime: points.last.timestamp,
          ));
        }
      }

      // ── DETECCIÓN DE PARADAS / DETENCIONES Y SEGMENTACIÓN DE TRAMOS ──
      // Paleta de colores distintivos para los tramos (Ida = Azul/Cyan, Retorno = Morado/Magenta, etc.)
      const legColors = [
        Color(0xFF00E5FF), // Cyan eléctrico (Ida)
        Color(0xFFE040FB), // Magenta/Morado (Retorno)
        Color(0xFFFF9100), // Naranja (Tramo 3)
        Color(0xFF76FF03), // Verde lima (Tramo 4)
        Color(0xFFFFD600), // Amarillo
      ];

      final stops = <GpsStop>[];
      final legs = <GpsTripLeg>[];

      // Analizar secuencias de velocidad 0 o muy baja (< 3 km/h) de más de 8 minutos
      int? stopStartIndex;
      final splitIndices = <int>[]; // Índices donde se corta un tramo para iniciar el siguiente

      for (int i = 0; i < points.length; i++) {
        final p = points[i];
        final isStopped = p.speed < 3.0;

        if (isStopped) {
          stopStartIndex ??= i;
        } else {
          if (stopStartIndex != null) {
            final startP = points[stopStartIndex];
            final prevP = points[i - 1];
            final stopDurationMin = prevP.timestamp.difference(startP.timestamp).inMinutes;

            // Si estuvo detenido >= 8 minutos (ej: repostar diésel, almuerzo, carga/descarga)
            if (stopDurationMin >= 8) {
              stops.add(GpsStop(
                position: startP.position,
                startTime: startP.timestamp,
                endTime: prevP.timestamp,
                durationMinutes: stopDurationMin,
                geofenceName: startP.geofence ?? prevP.geofence,
              ));

              // Este punto de detención corta el tramo para diferenciar Ida vs Retorno
              splitIndices.add(i);
            }
            stopStartIndex = null;
          }
        }
      }

      // Si quedó detenido al final del intervalo
      if (stopStartIndex != null && stopStartIndex < points.length - 1) {
        final startP = points[stopStartIndex];
        final endP = points.last;
        final stopDurationMin = endP.timestamp.difference(startP.timestamp).inMinutes;
        if (stopDurationMin >= 8) {
          stops.add(GpsStop(
            position: startP.position,
            startTime: startP.timestamp,
            endTime: endP.timestamp,
            durationMinutes: stopDurationMin,
            geofenceName: startP.geofence ?? endP.geofence,
          ));
        }
      }

      // Construir los Tramos (Legs) a partir de los puntos de corte
      if (points.isNotEmpty) {
        int currentLegStart = 0;
        int legIdx = 0;

        for (final splitIdx in splitIndices) {
          if (splitIdx > currentLegStart) {
            final legPoints = points.sublist(currentLegStart, splitIdx);
            if (legPoints.length > 5) {
              legs.add(_buildTripLeg(
                index: legIdx + 1,
                name: legIdx == 0 ? 'Tramo 1 (Ida)' : (legIdx == 1 ? 'Tramo 2 (Retorno)' : 'Tramo ${legIdx + 1}'),
                legPoints: legPoints,
                color: legColors[legIdx % legColors.length],
              ));
              legIdx++;
            }
            currentLegStart = splitIdx;
          }
        }

        // Último tramo hasta el final
        if (currentLegStart < points.length) {
          final legPoints = points.sublist(currentLegStart);
          if (legPoints.length > 2) {
            legs.add(_buildTripLeg(
              index: legIdx + 1,
              name: legIdx == 0 ? 'Tramo 1 (Completo)' : (legIdx == 1 ? 'Tramo 2 (Retorno)' : 'Tramo ${legIdx + 1}'),
              legPoints: legPoints,
              color: legColors[legIdx % legColors.length],
            ));
          }
        }
      }

      final avgSpeed = speedCount > 0 ? (speedSum / speedCount) : 0.0;

      // Construir el objeto de inicio de jornada si se detectó al menos el primer GPS
      GpsJourneyStart? journeyStart;
      if (firstGpsTime != null) {
        journeyStart = GpsJourneyStart(
          firstGpsTime: firstGpsTime,
          firstMotionTime: firstMotionTime,
          firstMotionPosition: firstMotionPosition,
          engineOnAtStart: engineOnAtStart,
          startGeofenceName: startGeofenceName,
        );
        AppLogger.d('[ModoGPS] Inicio de jornada detectado (motor=${engineOnAtStart ? "ON" : "OFF"}).');
      }

      // Construir el objeto de término de jornada si hay puntos telemétricos
      GpsJourneyEnd? journeyEnd;
      if (points.isNotEmpty) {
        final lastPoint = points.last;
        final startTimeActual = journeyStart?.determinedStartTime ?? points.first.timestamp;
        final duration = lastPoint.timestamp.isAfter(startTimeActual)
            ? lastPoint.timestamp.difference(startTimeActual)
            : Duration.zero;

        String? endZone = lastPoint.geofence;
        if (endZone == null && stops.isNotEmpty) {
          endZone = stops.last.geofenceName;
        }

        journeyEnd = GpsJourneyEnd(
          lastGpsTime: lastPoint.timestamp,
          lastPosition: lastPoint.position,
          lastSpeed: lastPoint.speed,
          endGeofenceName: endZone,
          isStopped: lastPoint.speed < 3.0,
          totalDuration: duration,
        );
        AppLogger.d('[ModoGPS] Término de jornada detectado (duración=${duration.inHours}h ${duration.inMinutes % 60}m).');
      }

      final idleMinutes = (idleSeconds / 60).round();
      final idleFuelLiters = (idleSeconds / 3600.0) * 2.0; // Base 2.0 L/h; la UI aplica matchedVehicle.consumoRalentiLitrosHora

      return GpsHistoricalTrip(
        plate: plate,
        startTime: startTime,
        endTime: endTime,
        totalDistanceKm: totalDistMeters / 1000.0,
        maxSpeed: maxSpeed,
        avgSpeed: avgSpeed,
        totalPoints: points.length,
        stays: stays,
        routePattern: routePattern,
        points: points,
        legs: legs,
        stops: stops,
        journeyStart: journeyStart,
        journeyEnd: journeyEnd,
        idleMinutes: idleMinutes,
        idleFuelLiters: idleFuelLiters,
      );
    } catch (e) {
      AppLogger.e('[ModoGPS] Error fetchTripInterval', e);
      // Reset sesión por si Wialon la invalidó durante la consulta histórica
      // Así el próximo fetchFleetData (vista en vivo) re-autentica limpiamente
      _cachedEid = null;
      _lastLoginTime = null;
      return null;
    }
  }

  GpsTripLeg _buildTripLeg({
    required int index,
    required String name,
    required List<GpsHistoricalPoint> legPoints,
    required Color color,
  }) {
    double legDist = 0;
    double legMaxSpd = 0;
    double legSumSpd = 0;
    for (int k = 1; k < legPoints.length; k++) {
      final seg = GpsGeofence._haversineMeters(
        legPoints[k - 1].position.latitude,
        legPoints[k - 1].position.longitude,
        legPoints[k].position.latitude,
        legPoints[k].position.longitude,
      );
      if (seg < 50000) legDist += seg;
      if (legPoints[k].speed > legMaxSpd) legMaxSpd = legPoints[k].speed;
      legSumSpd += legPoints[k].speed;
    }

    return GpsTripLeg(
      index: index,
      name: name,
      startTime: legPoints.first.timestamp,
      endTime: legPoints.last.timestamp,
      distanceKm: legDist / 1000.0,
      maxSpeed: legMaxSpd,
      avgSpeed: legPoints.isNotEmpty ? (legSumSpd / legPoints.length) : 0.0,
      points: legPoints,
      color: color,
    );
  }

  /// Retorna la distancia en km acumulada por GPS en un intervalo de tiempo para una patente
  Future<double?> getGpsDistanceForInterval({
    required String plate,
    required DateTime startTime,
    required DateTime endTime,
    String? idEmpresa,
  }) async {
    try {
      final trip = await fetchTripInterval(
        plate: plate,
        startTime: startTime,
        endTime: endTime,
        idEmpresa: idEmpresa,
      );
      return trip?.totalDistanceKm;
    } catch (e) {
      AppLogger.e('[ModoGPS] Error getGpsDistanceForInterval', e);
      return null;
    }
  }
}
