import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../core/utils/app_logger.dart';
import '../../../admin/domain/services/modogps_service.dart';
import '../../../trips/domain/models/trip_milestone.dart';
import '../../../trips/domain/models/trip_model.dart';

class ResolvedStopGeofence {
  final String name;
  final LatLng center;
  final GpsGeofence geofence;
  final String source; // 'modogps' | 'firebase_csv' | 'online_search'

  const ResolvedStopGeofence({
    required this.name,
    required this.center,
    required this.geofence,
    required this.source,
  });
}

class RouteIncidentMarker {
  final String type;
  final LatLng position;
  final DateTime? createdAt;

  const RouteIncidentMarker({
    required this.type,
    required this.position,
    this.createdAt,
  });
}

class RouteManeuverStep {
  final String instruction;
  final double distanceMeters;
  final LatLng location;

  const RouteManeuverStep({
    required this.instruction,
    required this.distanceMeters,
    required this.location,
  });

  Map<String, dynamic> toMap() => {
        'instruction': instruction,
        'distanceMeters': distanceMeters,
        'lat': location.latitude,
        'lng': location.longitude,
      };

  static RouteManeuverStep? fromMap(Map<String, dynamic> map) {
    final lat = (map['lat'] as num?)?.toDouble();
    final lng = (map['lng'] as num?)?.toDouble();
    if (lat == null || lng == null) return null;
    return RouteManeuverStep(
      instruction: (map['instruction'] ?? '').toString(),
      distanceMeters: (map['distanceMeters'] as num?)?.toDouble() ?? 0.0,
      location: LatLng(lat, lng),
    );
  }
}

class CabinRouteResult {
  final List<LatLng> points;
  final List<RouteManeuverStep> steps;
  final double totalDistanceKm;
  final double durationMinutes;
  final bool isOfficial;
  final bool isDirectFallback;
  final bool isFromOfflineCache;

  const CabinRouteResult({
    required this.points,
    required this.steps,
    required this.totalDistanceKm,
    required this.durationMinutes,
    required this.isOfficial,
    this.isDirectFallback = false,
    this.isFromOfflineCache = false,
  });

  CabinRouteResult copyWith({
    bool? isFromOfflineCache,
    bool? isDirectFallback,
  }) {
    return CabinRouteResult(
      points: points,
      steps: steps,
      totalDistanceKm: totalDistanceKm,
      durationMinutes: durationMinutes,
      isOfficial: isOfficial,
      isDirectFallback: isDirectFallback ?? this.isDirectFallback,
      isFromOfflineCache: isFromOfflineCache ?? this.isFromOfflineCache,
    );
  }
}

/// Estado de backoff exponencial y circuit-breaker por host HTTP (`PRF-027`).
class _HostCircuitState {
  final int consecutiveFailures;
  final DateTime blockedUntil;

  const _HostCircuitState({
    required this.consecutiveFailures,
    required this.blockedUntil,
  });
}

/// Servicio de ruteo para Navegador Cabina (`PRF-005`, `PRF-027`, resiliencia offline B08A):
/// 1) Caché LRU en memoria (5 min TTL) + caché persistente en disco (`SharedPreferences`, 24 h TTL)
///    para rutas activas y geocercas en túneles / zonas sin 4G.
/// 2) Prioriza Rutas Oficiales homologadas en Firestore (`rutas_oficiales`).
/// 3) `http.Client` compartido con timeouts cortos (6 s), backoff exponencial (2s→60s)
///    y cola serializada Nominatim (máx. 1 req cada 1,1 s).
/// 4) Degradación elegante sin lanzar excepciones no controladas offline.
class CabinRoutingService {
  static const Duration _cacheTtl = Duration(minutes: 5);
  static const Duration _diskRouteCacheTtl = Duration(hours: 24);
  static const Duration _osrmTimeout = Duration(seconds: 6);
  static const Duration _nominatimTimeout = Duration(seconds: 6);
  static const Duration _firestoreReadTimeout = Duration(seconds: 4);
  static const Duration _offlineWriteTimeout = Duration(seconds: 3);
  static const int _maxMemoryRouteCacheEntries = 30;
  static const int _maxMemoryGeocodeCacheEntries = 100;
  static const int _maxPersistedRoutePoints = 300;
  static const int _maxPersistedRoutesPerCompany = 8;
  static const int _maxPersistedGeofences = 150;
  static const String _diskRouteIndexPrefix = 'cabin_route_idx_v1_';
  static const String _diskRoutePrefix = 'cabin_route_v1_';
  static const String _diskGeofencePrefix = 'cabin_geofences_v1_';

  static const Distance _haversine = Distance();
  static final http.Client _sharedHttpClient = http.Client();
  static final Map<String, ({CabinRouteResult result, DateTime cachedAt})> _routeCache = {};
  static final Map<String, LatLng> _geocodeMemoryCache = {};
  static final Map<String, _HostCircuitState> _hostCircuits = {};
  static DateTime? _lastNominatimRequestAt;
  static Future<void> _nominatimQueueTail = Future<void>.value();
  static bool _purgedV2Cache = false;

  final FirebaseFirestore _firestore;
  final String? Function() _currentUidResolver;
  final http.Client _httpClient;
  final DateTime Function() _clock;
  final Duration _nominatimMinInterval;
  final Duration _osrmRequestTimeout;
  final Duration _nominatimRequestTimeout;

  CabinRoutingService({
    FirebaseFirestore? firestore,
    String? Function()? currentUidResolver,
    http.Client? httpClient,
    DateTime Function()? clock,
    Duration nominatimMinInterval = const Duration(milliseconds: 1100),
    Duration osrmTimeout = _osrmTimeout,
    Duration nominatimTimeout = _nominatimTimeout,
  })  : _firestore = firestore ?? FirebaseFirestore.instance,
        _currentUidResolver = currentUidResolver ?? _defaultCurrentUid,
        _httpClient = httpClient ?? _sharedHttpClient,
        _clock = clock ?? DateTime.now,
        _nominatimMinInterval = nominatimMinInterval,
        _osrmRequestTimeout = osrmTimeout,
        _nominatimRequestTimeout = nominatimTimeout;

  static String? _defaultCurrentUid() {
    try {
      return FirebaseAuth.instance.currentUser?.uid;
    } catch (_) {
      return null;
    }
  }

  static void clearCacheForTesting() {
    _routeCache.clear();
    _geocodeMemoryCache.clear();
    _hostCircuits.clear();
    _lastNominatimRequestAt = null;
    _nominatimQueueTail = Future<void>.value();
  }

  /// Calcula el tiempo de espera exponencial (`2s → 4s → 8s → 16s → 32s → máx 60s`) (`PRF-027`).
  static Duration computeBackoffDelay(int consecutiveFailures) {
    final safeFailures = consecutiveFailures < 1 ? 1 : consecutiveFailures;
    final expSeconds = 2 * (1 << (safeFailures - 1).clamp(0, 6));
    final clamped = expSeconds > 60 ? 60 : expSeconds;
    return Duration(seconds: clamped);
  }

  /// Consulta si un host HTTP está temporalmente en cooldown por fallos recientes (`PRF-027`).
  bool isHostInCooldown(String host) {
    final state = _hostCircuits[host];
    if (state == null) return false;
    return _clock().isBefore(state.blockedUntil);
  }

  /// Devuelve el número de fallos consecutivos registrados para [host] (útil para diagnóstico/tests).
  int hostFailureCount(String host) => _hostCircuits[host]?.consecutiveFailures ?? 0;

  void _recordHostFailure(String host) {
    final prev = _hostCircuits[host]?.consecutiveFailures ?? 0;
    final next = prev + 1;
    final delay = computeBackoffDelay(next);
    _hostCircuits[host] = _HostCircuitState(
      consecutiveFailures: next,
      blockedUntil: _clock().add(delay),
    );
  }

  void _recordHostSuccess(String host) {
    _hostCircuits.remove(host);
  }

  /// Ejecuta solicitudes a Nominatim en una cola estrictamente secuencial respetando >= 1,1 s entre peticiones (`PRF-027`).
  Future<T> _runWithNominatimRateLimit<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    final prev = _nominatimQueueTail;
    final current = prev.then((_) async {
      final now = _clock();
      if (_lastNominatimRequestAt != null) {
        final elapsed = now.difference(_lastNominatimRequestAt!);
        if (elapsed < _nominatimMinInterval) {
          await Future<void>.delayed(_nominatimMinInterval - elapsed);
        }
      }
      _lastNominatimRequestAt = _clock();
      try {
        final result = await action();
        completer.complete(result);
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    _nominatimQueueTail = current.catchError((_) {});
    return completer.future;
  }

  static void _putMemoryRoute(String key, CabinRouteResult result, DateTime now) {
    _routeCache.remove(key);
    _routeCache[key] = (result: result, cachedAt: now);
    while (_routeCache.length > _maxMemoryRouteCacheEntries) {
      _routeCache.remove(_routeCache.keys.first);
    }
  }

  static void _putMemoryGeocode(String key, LatLng pos) {
    _geocodeMemoryCache.remove(key);
    _geocodeMemoryCache[key] = pos;
    while (_geocodeMemoryCache.length > _maxMemoryGeocodeCacheEntries) {
      _geocodeMemoryCache.remove(_geocodeMemoryCache.keys.first);
    }
  }

  static String _coordCacheKey(LatLng origin, LatLng destination) {
    return '${origin.latitude.toStringAsFixed(4)},${origin.longitude.toStringAsFixed(4)}->'
        '${destination.latitude.toStringAsFixed(4)},${destination.longitude.toStringAsFixed(4)}';
  }

  static String _diskRouteStorageKey(String idEmpresa, String destinationName) {
    final emp = idEmpresa.trim().isEmpty ? 'anon' : idEmpresa.trim();
    final dest = _normalizeForMatch(destinationName).replaceAll(RegExp(r'[^A-Z0-9]+'), '_');
    return '$_diskRoutePrefix${emp}_$dest';
  }

  static List<LatLng> _downsamplePoints(List<LatLng> pts, int maxPoints) {
    if (pts.length <= maxPoints) return pts;
    final sampled = <LatLng>[pts.first];
    final step = (pts.length - 2) / (maxPoints - 2);
    for (int i = 1; i < maxPoints - 1; i++) {
      final idx = (i * step).round().clamp(1, pts.length - 2);
      sampled.add(pts[idx]);
    }
    sampled.add(pts.last);
    return sampled;
  }

  Future<void> _saveRouteToDiskCache({
    required String idEmpresa,
    required String destinationName,
    required LatLng origin,
    required LatLng destination,
    required CabinRouteResult result,
  }) async {
    if (result.isDirectFallback || result.points.length < 2) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final storageKey = _diskRouteStorageKey(idEmpresa, destinationName);
      final compactPts = _downsamplePoints(result.points, _maxPersistedRoutePoints);
      final payload = <String, dynamic>{
        'savedAt': _clock().toIso8601String(),
        'originLat': origin.latitude,
        'originLng': origin.longitude,
        'destLat': destination.latitude,
        'destLng': destination.longitude,
        'totalDistanceKm': result.totalDistanceKm,
        'durationMinutes': result.durationMinutes,
        'isOfficial': result.isOfficial,
        'points': compactPts.map((p) => [p.latitude, p.longitude]).toList(),
        'steps': result.steps.take(30).map((s) => s.toMap()).toList(),
      };
      await prefs.setString(storageKey, jsonEncode(payload));

      // Mantener índice acotado LRU por empresa para no inflar SharedPreferences
      final idxKey = '$_diskRouteIndexPrefix${idEmpresa.trim().isEmpty ? 'anon' : idEmpresa.trim()}';
      final keys = List<String>.from(prefs.getStringList(idxKey) ?? const <String>[]);
      keys.remove(storageKey);
      keys.add(storageKey);
      while (keys.length > _maxPersistedRoutesPerCompany) {
        final evicted = keys.removeAt(0);
        await prefs.remove(evicted);
      }
      await prefs.setStringList(idxKey, keys);
    } catch (_) {}
  }

  Future<CabinRouteResult?> _readRouteFromDiskCache({
    required String idEmpresa,
    required String destinationName,
    required LatLng destination,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final storageKey = _diskRouteStorageKey(idEmpresa, destinationName);
      final raw = prefs.getString(storageKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final map = Map<String, dynamic>.from(decoded);
      final savedAt = DateTime.tryParse((map['savedAt'] ?? '').toString());
      if (savedAt == null || _clock().difference(savedAt) > _diskRouteCacheTtl) {
        await prefs.remove(storageKey);
        return null;
      }

      // Validar que el destino cacheado coincida razonablemente (< 5 km) con el destino actual
      final cachedDestLat = (map['destLat'] as num?)?.toDouble();
      final cachedDestLng = (map['destLng'] as num?)?.toDouble();
      if (cachedDestLat != null && cachedDestLng != null) {
        final destDriftM = _haversine.as(
          LengthUnit.Meter,
          destination,
          LatLng(cachedDestLat, cachedDestLng),
        );
        if (destDriftM > 5000.0) return null;
      }

      final rawPts = map['points'];
      if (rawPts is! List || rawPts.length < 2) return null;
      final pts = <LatLng>[];
      for (final item in rawPts) {
        if (item is List && item.length >= 2 && item[0] is num && item[1] is num) {
          pts.add(LatLng((item[0] as num).toDouble(), (item[1] as num).toDouble()));
        }
      }
      if (pts.length < 2) return null;

      final steps = <RouteManeuverStep>[];
      final rawSteps = map['steps'];
      if (rawSteps is List) {
        for (final s in rawSteps) {
          if (s is Map) {
            final parsed = RouteManeuverStep.fromMap(Map<String, dynamic>.from(s));
            if (parsed != null) steps.add(parsed);
          }
        }
      }

      return CabinRouteResult(
        points: pts,
        steps: steps,
        totalDistanceKm: (map['totalDistanceKm'] as num?)?.toDouble() ?? 0.0,
        durationMinutes: (map['durationMinutes'] as num?)?.toDouble() ?? 0.0,
        isOfficial: map['isOfficial'] == true,
        isDirectFallback: false,
        isFromOfflineCache: true,
      );
    } catch (_) {
      return null;
    }
  }

  /// Construye un ID de documento determinista aislado por tenant (`SEC-006`):
  /// `${idEmpresaSanitizado}_${ORIGIN}__${DEST}` sin caracteres `/`.
  static String buildRouteKey(
    String idEmpresa,
    String origin,
    String destination,
  ) {
    final emp = idEmpresa
        .trim()
        .replaceAll('/', '_')
        .replaceAll(RegExp(r'[^a-zA-Z0-9_-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    if (emp.isEmpty) {
      throw ArgumentError.value(
        idEmpresa,
        'idEmpresa',
        'idEmpresa no puede estar vacío al construir una clave de ruta.',
      );
    }
    final o = origin
        .trim()
        .toUpperCase()
        .replaceAll('/', '_')
        .replaceAll(RegExp(r'[^A-Z0-9]+'), '_');
    final d = destination
        .trim()
        .toUpperCase()
        .replaceAll('/', '_')
        .replaceAll(RegExp(r'[^A-Z0-9]+'), '_');
    return '${emp}_${o}__$d';
  }

  Future<CabinRouteResult?> fetchRoute({
    required String originName,
    required String destinationName,
    required LatLng origin,
    required LatLng destination,
    String idEmpresa = '',
  }) async {
    final cleanEmpresa = idEmpresa.trim();
    final coordKey = '$cleanEmpresa|${_coordCacheKey(origin, destination)}';
    final now = _clock();
    final cached = _routeCache[coordKey];
    if (cached != null && now.difference(cached.cachedAt) < _cacheTtl) {
      return cached.result;
    }

    CabinRouteResult? officialFallback;
    if (cleanEmpresa.isNotEmpty) {
      try {
        final key = buildRouteKey(cleanEmpresa, originName, destinationName);
        final doc = await _firestore
            .collection('rutas_oficiales')
            .doc(key)
            .get()
            .timeout(_firestoreReadTimeout);
        if (doc.exists) {
          final data = doc.data() ?? {};
          final docEmpresa = (data['idEmpresa'] ?? '').toString().trim();
          // SEC-006: nunca apropiarse ni consumir rutas de otro tenant o sin idEmpresa
          if (docEmpresa == cleanEmpresa) {
            final rawPts = (data['points'] as List?) ?? [];
            final pts = rawPts
                .whereType<Map>()
                .map((p) => LatLng((p['lat'] as num).toDouble(), (p['lng'] as num).toDouble()))
                .toList();
            if (pts.length >= 2) {
              officialFallback = CabinRouteResult(
                points: pts,
                steps: const [],
                totalDistanceKm: (data['distanceKm'] as num?)?.toDouble() ?? 0,
                durationMinutes: (data['durationMinutes'] as num?)?.toDouble() ?? 0,
                isOfficial: true,
              );
              _putMemoryRoute(coordKey, officialFallback, _clock());
              unawaited(_saveRouteToDiskCache(
                idEmpresa: cleanEmpresa,
                destinationName: destinationName,
                origin: origin,
                destination: destination,
                result: officialFallback,
              ));
              return officialFallback;
            }
          }
        }
      } catch (_) {
        // Fallback a OSRM / caché disco si falla lectura de Firestore
      }
    }

    final osrmResult = await _fetchFromOsrm(origin, destination);
    if (osrmResult != null && osrmResult.points.length >= 2) {
      _putMemoryRoute(coordKey, osrmResult, _clock());
      unawaited(_saveRouteToDiskCache(
        idEmpresa: cleanEmpresa,
        destinationName: destinationName,
        origin: origin,
        destination: destination,
        result: osrmResult,
      ));
      return osrmResult;
    }

    // Respaldo offline persistente (SharedPreferences): sirve la última ruta vial guardada en túneles / sin 4G
    final diskCached = await _readRouteFromDiskCache(
      idEmpresa: cleanEmpresa,
      destinationName: destinationName,
      destination: destination,
    );
    if (diskCached != null && diskCached.points.length >= 2) {
      _putMemoryRoute(coordKey, diskCached, _clock());
      return diskCached;
    }

    // Fallback directo entre waypoints si OSRM tarda >6s o no hay señal ni caché previa
    final directKm = _haversine.as(LengthUnit.Kilometer, origin, destination);
    final directMinutes = directKm > 0 ? (directKm / 55.0) * 60.0 : 1.0;
    return CabinRouteResult(
      points: [origin, destination],
      steps: [
        RouteManeuverStep(
          instruction: 'Ruta directa hacia $destinationName',
          distanceMeters: directKm * 1000.0,
          location: destination,
        ),
      ],
      totalDistanceKm: directKm,
      durationMinutes: directMinutes,
      isOfficial: false,
      isDirectFallback: true,
    );
  }

  Future<CabinRouteResult?> _fetchFromOsrm(LatLng origin, LatLng destination) async {
    final coords =
        '${origin.longitude},${origin.latitude};${destination.longitude},${destination.latitude}'
        '?overview=full&geometries=geojson&steps=true';

    final engines = [
      'https://router.project-osrm.org/route/v1/driving/$coords',
      'https://routing.openstreetmap.de/routed-car/route/v1/driving/$coords',
    ];

    for (final endpoint in engines) {
      final host = Uri.parse(endpoint).host;
      if (isHostInCooldown(host)) continue;

      final outcome = await _queryOsrmEndpoint(endpoint);
      if (outcome.route != null && outcome.route!.points.length >= 2) {
        return outcome.route;
      }
      // Si falló por ausencia de red (SocketException / ClientException), abortar espejos redundantes
      if (outcome.isOfflineNetworkError) {
        break;
      }
    }
    return null;
  }

  Future<({CabinRouteResult? route, bool isOfflineNetworkError})> _queryOsrmEndpoint(
    String endpointUrl,
  ) async {
    final url = Uri.parse(endpointUrl);
    final host = url.host;
    try {
      final res = await _httpClient
          .get(url, headers: const {'User-Agent': 'BitacoraTMS/1.0 (contacto@bitacora.cl)'})
          .timeout(_osrmRequestTimeout);
      if (res.statusCode == 429 || res.statusCode >= 500) {
        _recordHostFailure(host);
        return (route: null, isOfflineNetworkError: false);
      }
      if (res.statusCode != 200) {
        return (route: null, isOfflineNetworkError: false);
      }
      _recordHostSuccess(host);
      final json = jsonDecode(res.body) as Map<String, dynamic>;
      final routes = json['routes'] as List?;
      if (routes == null || routes.isEmpty) {
        return (route: null, isOfflineNetworkError: false);
      }

      final route = routes.first as Map<String, dynamic>;
      final coords = (route['geometry']?['coordinates'] as List?) ?? [];
      final pts = coords
          .whereType<List>()
          .map((c) => LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()))
          .toList();
      if (pts.length < 2) {
        return (route: null, isOfflineNetworkError: false);
      }

      final steps = <RouteManeuverStep>[];
      final legs = (route['legs'] as List?) ?? [];
      for (final leg in legs) {
        final rawSteps = (leg['steps'] as List?) ?? [];
        for (final s in rawSteps) {
          final loc = s['maneuver']?['location'] as List?;
          if (loc == null || loc.length < 2) continue;
          final name = (s['name'] as String?)?.trim() ?? '';
          final modifier = (s['maneuver']?['modifier'] as String?) ?? '';
          final type = (s['maneuver']?['type'] as String?) ?? 'continue';
          final instruction = _formatSpanishInstruction(type, modifier, name);
          steps.add(RouteManeuverStep(
            instruction: instruction,
            distanceMeters: (s['distance'] as num?)?.toDouble() ?? 0,
            location: LatLng((loc[1] as num).toDouble(), (loc[0] as num).toDouble()),
          ));
        }
      }

      return (
        route: CabinRouteResult(
          points: pts,
          steps: steps,
          totalDistanceKm: ((route['distance'] as num?)?.toDouble() ?? 0) / 1000.0,
          durationMinutes: ((route['duration'] as num?)?.toDouble() ?? 0) / 60.0,
          isOfficial: false,
        ),
        isOfflineNetworkError: false,
      );
    } on SocketException {
      _recordHostFailure(host);
      return (route: null, isOfflineNetworkError: true);
    } on http.ClientException {
      _recordHostFailure(host);
      return (route: null, isOfflineNetworkError: true);
    } on TimeoutException {
      _recordHostFailure(host);
      return (route: null, isOfflineNetworkError: false);
    } catch (_) {
      return (route: null, isOfflineNetworkError: false);
    }
  }

  String _formatSpanishInstruction(String type, String modifier, String street) {
    final via = street.isNotEmpty ? ' hacia $street' : '';
    if (type == 'arrive') return 'Has llegado a tu destino';
    if (type == 'depart') return 'Inicia el recorrido$via';
    if (modifier.contains('right')) return 'Doble a la derecha$via';
    if (modifier.contains('left')) return 'Doble a la izquierda$via';
    return 'Continúa recto$via';
  }

  static String buildFullRouteKey(String origin, String client, String destination) {
    final o = origin.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]+'), '_');
    final c = client.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]+'), '_');
    final d = destination.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]+'), '_');
    return '${o}__${c}__$d';
  }

  static String normalizePlaceQuery(String raw) {
    return raw
        .replaceAll('//', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String _normalizeForMatch(String raw) {
    return normalizePlaceQuery(raw.replaceAll('_', ' ').replaceAll('-', ' '))
        .toUpperCase()
        .replaceAll('Á', 'A')
        .replaceAll('É', 'E')
        .replaceAll('Í', 'I')
        .replaceAll('Ó', 'O')
        .replaceAll('Ú', 'U')
        .replaceAll('Ü', 'U')
        .replaceAll('Ñ', 'N');
  }

  static LatLng? _extractLatLngFromDoc(Map<String, dynamic> d) {
    final directLat = (d['lat'] as num?)?.toDouble() ??
        (d['latitud'] as num?)?.toDouble() ??
        (d['latitude'] as num?)?.toDouble();
    final directLng = (d['lng'] as num?)?.toDouble() ??
        (d['longitud'] as num?)?.toDouble() ??
        (d['longitude'] as num?)?.toDouble();
    if (directLat != null && directLng != null && directLat != 0 && directLng != 0) {
      return LatLng(directLat, directLng);
    }

    for (final nestedKey in ['center', 'ubicacion', 'position', 'coordenadas']) {
      final val = d[nestedKey];
      if (val is GeoPoint && val.latitude != 0 && val.longitude != 0) {
        return LatLng(val.latitude, val.longitude);
      }
      if (val is Map) {
        final nLat = (val['lat'] as num?)?.toDouble() ??
            (val['latitud'] as num?)?.toDouble() ??
            (val['latitude'] as num?)?.toDouble();
        final nLng = (val['lng'] as num?)?.toDouble() ??
            (val['longitud'] as num?)?.toDouble() ??
            (val['longitude'] as num?)?.toDouble();
        if (nLat != null && nLng != null && nLat != 0 && nLng != 0) {
          return LatLng(nLat, nLng);
        }
      }
    }

    for (final listKey in ['points', 'poligono', 'polygon']) {
      final rawPts = d[listKey];
      if (rawPts is List && rawPts.isNotEmpty) {
        double sumLat = 0;
        double sumLng = 0;
        int count = 0;
        for (final item in rawPts) {
          if (item is GeoPoint && item.latitude != 0 && item.longitude != 0) {
            sumLat += item.latitude;
            sumLng += item.longitude;
            count++;
          } else if (item is Map) {
            final pLat = (item['lat'] as num?)?.toDouble() ?? (item['latitud'] as num?)?.toDouble();
            final pLng = (item['lng'] as num?)?.toDouble() ?? (item['longitud'] as num?)?.toDouble();
            if (pLat != null && pLng != null && pLat != 0 && pLng != 0) {
              sumLat += pLat;
              sumLng += pLng;
              count++;
            }
          }
        }
        if (count > 0) {
          return LatLng(sumLat / count, sumLng / count);
        }
      }
    }
    return null;
  }

  Future<void> _purgeLegacyV2Cache(SharedPreferences prefs) async {
    if (_purgedV2Cache) return;
    _purgedV2Cache = true;
    try {
      final legacyKeys = prefs.getKeys().where((k) => k.startsWith('cabin_geo_v2_')).toList();
      for (final k in legacyKeys) {
        await prefs.remove(k);
      }
    } catch (_) {}
  }

  Future<LatLng?> _readGeocodeCache(String normalizedKey) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await _purgeLegacyV2Cache(prefs);
      final raw = prefs.getString('cabin_geo_v3_$normalizedKey');
      if (raw == null || raw.isEmpty) return null;
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final lat = (map['lat'] as num?)?.toDouble();
      final lng = (map['lng'] as num?)?.toDouble();
      if (lat != null && lng != null && lat != 0 && lng != 0) {
        return LatLng(lat, lng);
      }
    } catch (_) {}
    return null;
  }

  Future<void> _saveGeocodeCache(String normalizedKey, LatLng pos) async {
    if (pos.latitude == 0 || pos.longitude == 0) return;
    _putMemoryGeocode(normalizedKey, pos);
    try {
      final prefs = await SharedPreferences.getInstance();
      await _purgeLegacyV2Cache(prefs);
      await prefs.setString(
        'cabin_geo_v3_$normalizedKey',
        jsonEncode({'lat': pos.latitude, 'lng': pos.longitude}),
      );
    } catch (_) {}
  }

  Future<void> _saveGeofencesDiskCache(String idEmpresa, List<GpsGeofence> geofences) async {
    if (geofences.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = '$_diskGeofencePrefix${idEmpresa.trim().isEmpty ? 'default' : idEmpresa.trim()}';
      final compact = geofences.take(_maxPersistedGeofences).map((g) => {
            'id': g.id,
            'name': g.name,
            'desc': g.description,
            'type': g.type,
            'r': g.radiusMeters,
            'lat': g.center.latitude,
            'lng': g.center.longitude,
            'minLat': g.minLat,
            'maxLat': g.maxLat,
            'minLng': g.minLng,
            'maxLng': g.maxLng,
          }).toList();
      await prefs.setString(key, jsonEncode(compact));
    } catch (_) {}
  }

  Future<List<GpsGeofence>> _readGeofencesDiskCache(String idEmpresa) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = '$_diskGeofencePrefix${idEmpresa.trim().isEmpty ? 'default' : idEmpresa.trim()}';
      final raw = prefs.getString(key);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final list = <GpsGeofence>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final m = Map<String, dynamic>.from(item);
        final lat = (m['lat'] as num?)?.toDouble();
        final lng = (m['lng'] as num?)?.toDouble();
        if (lat == null || lng == null) continue;
        list.add(GpsGeofence(
          id: (m['id'] as num?)?.toInt() ?? 0,
          name: (m['name'] ?? '').toString(),
          description: (m['desc'] ?? '').toString(),
          type: (m['type'] as num?)?.toInt() ?? 3,
          radiusMeters: (m['r'] as num?)?.toDouble() ?? 200.0,
          center: LatLng(lat, lng),
          minLat: (m['minLat'] as num?)?.toDouble() ?? (lat - 0.002),
          maxLat: (m['maxLat'] as num?)?.toDouble() ?? (lat + 0.002),
          minLng: (m['minLng'] as num?)?.toDouble() ?? (lng - 0.002),
          maxLng: (m['maxLng'] as num?)?.toDouble() ?? (lng + 0.002),
        ));
      }
      return list;
    } catch (_) {
      return const [];
    }
  }

  Future<List<GpsGeofence>> loadAvailableGeofences({String idEmpresa = ''}) async {
    try {
      final live = await ModoGpsService()
          .fetchGeofences(idEmpresa: idEmpresa.isEmpty ? null : idEmpresa)
          .timeout(const Duration(seconds: 5), onTimeout: () => <GpsGeofence>[]);
      if (live.isNotEmpty) {
        unawaited(_saveGeofencesDiskCache(idEmpresa, live));
        return live;
      }
    } catch (_) {}
    // Fallback offline a geocercas cacheadas localmente en SharedPreferences
    return _readGeofencesDiskCache(idEmpresa);
  }

  static GpsGeofence _buildCircularGeofence({
    required String name,
    required LatLng center,
    double radiusMeters = 200.0,
    String description = '',
  }) {
    final latDelta = radiusMeters / 111000.0;
    final cosLat = math.cos(center.latitude * math.pi / 180.0).abs().clamp(0.01, 1.0);
    final lngDelta = radiusMeters / (111000.0 * cosLat);
    return GpsGeofence(
      id: name.hashCode,
      name: name,
      description: description,
      type: 3,
      radiusMeters: radiusMeters,
      center: center,
      minLat: center.latitude - latDelta,
      maxLat: center.latitude + latDelta,
      minLng: center.longitude - lngDelta,
      maxLng: center.longitude + lngDelta,
    );
  }

  static const List<String> _knownComunas = [
    'CHILLAN',
    'CORONEL',
    'TALCAHUANO',
    'SAN VICENTE',
    'CONCEPCION',
    'SAN PEDRO',
    'LOTA',
    'LOS ANGELES',
    'CABRERO',
    'ARAUCO',
    'CURANILAHUE',
    'TOMÉ',
    'TOME',
    'PENCO',
    'LIRQUEN',
    'HUALPEN',
    'NACIMIENTO',
    'YUMBEL',
    'BULNES',
    'SAN CARLOS',
    'SANTIAGO',
    'VALPARAISO',
    'SAN ANTONIO',
  ];

  static bool _hasConflictingComuna(String queryNorm, String candidateNorm) {
    final queryComunas = _knownComunas.where((c) => queryNorm.contains(c)).toSet();
    if (queryComunas.isEmpty) return false;
    final candidateComunas = _knownComunas.where((c) => candidateNorm.contains(c)).toSet();
    if (candidateComunas.isEmpty) return false;
    return queryComunas.intersection(candidateComunas).isEmpty;
  }

  static List<String> _expandQueryAliases(String normalizedQuery) {
    final aliases = <String>[normalizedQuery];
    void addAlias(String a) {
      if (a.isNotEmpty && !aliases.contains(a)) aliases.add(a);
    }

    if (normalizedQuery.contains('SAN VICENTE') || normalizedQuery.contains('SVTI')) {
      addAlias('PUERTO SVTI');
      addAlias('SVTI');
    }
    if (normalizedQuery.contains('CORONEL') && normalizedQuery.contains('PUERTO')) {
      addAlias('PUERTO CORONEL');
    }
    if (normalizedQuery.contains('LIRQUEN') && normalizedQuery.contains('PUERTO')) {
      addAlias('PUERTO LIRQUEN');
    }
    if (normalizedQuery.contains('TALCAHUANO') && normalizedQuery.contains('PUERTO')) {
      addAlias('PUERTO TALCAHUANO');
      addAlias('PUERTO SVTI');
    }
    return aliases;
  }

  Future<ResolvedStopGeofence?> resolveStopGeofence(
    String query, {
    String idEmpresa = '',
    List<GpsGeofence> preloadedGeofences = const [],
    LatLng? currentPosition,
  }) async {
    final nombreLimpio = normalizePlaceQuery(query);
    if (nombreLimpio.isEmpty) return null;
    final qMatch = _normalizeForMatch(nombreLimpio);
    final queryAliases = _expandQueryAliases(qMatch);

    if (isBaseOrHomeQuery(nombreLimpio)) {
      if (currentPosition != null &&
          currentPosition.latitude != 0 &&
          currentPosition.longitude != 0) {
        return ResolvedStopGeofence(
          name: nombreLimpio,
          center: currentPosition,
          geofence: _buildCircularGeofence(
            name: nombreLimpio,
            center: currentPosition,
            radiusMeters: 250.0,
          ),
          source: 'modogps',
        );
      }
      return null;
    }

    // 1) Fuente 1: Lista en memoria (preloadedGeofences de ModoGPS API + CSV local + caché disco)
    if (preloadedGeofences.isNotEmpty) {
      for (final alias in queryAliases) {
        final aliasWords = alias.split(' ').where((w) => w.length >= 3).toList();
        GpsGeofence? exactHit;
        GpsGeofence? allWordsHit;
        GpsGeofence? partialHit;

        for (final g in preloadedGeofences) {
          final gNameNorm = _normalizeForMatch(g.name);
          if (gNameNorm.isEmpty) continue;
          final gDescNorm = _normalizeForMatch(g.description);
          final combined = '$gNameNorm $gDescNorm';

          if (gNameNorm == alias) {
            exactHit = g;
            break;
          }
          if (allWordsHit == null &&
              aliasWords.isNotEmpty &&
              aliasWords.every((w) => combined.contains(w))) {
            allWordsHit = g;
          }
          if (partialHit == null &&
              !_hasConflictingComuna(alias, gNameNorm) &&
              (gNameNorm.contains(alias) || alias.contains(gNameNorm))) {
            partialHit = g;
          }
        }

        final chosen = exactHit ?? allWordsHit ?? partialHit;
        if (chosen != null) {
          return ResolvedStopGeofence(
            name: chosen.name,
            center: chosen.center,
            geofence: chosen,
            source: 'modogps',
          );
        }
      }
    }

    // 2) Fuente 2: Puntos cargados por CSV en Firebase (infraestructura_vial y geocercas) con timeout corto
    ResolvedStopGeofence? fbAllWordsHit;
    ResolvedStopGeofence? fbPartialHit;
    for (final collectionName in ['infraestructura_vial', 'geocercas']) {
      try {
        final snap = await _firestore
            .collection(collectionName)
            .limit(500)
            .get()
            .timeout(_firestoreReadTimeout);
        for (final doc in snap.docs) {
          final d = doc.data();
          final candidate = (d['nombre'] ??
                  d['name'] ??
                  d['cliente'] ??
                  d['titulo'] ??
                  d['razonSocial'] ??
                  '')
              .toString();
          final cNameNorm = _normalizeForMatch(candidate);
          if (cNameNorm.isEmpty) continue;
          final pos = _extractLatLngFromDoc(d);
          if (pos == null) continue;

          final descNorm = _normalizeForMatch((d['subtipo'] ?? d['descripcion'] ?? '').toString());
          final combined = '$cNameNorm $descNorm';
          final radius = (d['radioMetros'] as num?)?.toDouble() ?? 200.0;

          for (final alias in queryAliases) {
            final aliasWords = alias.split(' ').where((w) => w.length >= 3).toList();
            if (cNameNorm == alias) {
              return ResolvedStopGeofence(
                name: candidate,
                center: pos,
                geofence: _buildCircularGeofence(name: candidate, center: pos, radiusMeters: radius),
                source: 'firebase_csv',
              );
            }
            if (fbAllWordsHit == null &&
                aliasWords.isNotEmpty &&
                aliasWords.every((w) => combined.contains(w))) {
              fbAllWordsHit = ResolvedStopGeofence(
                name: candidate,
                center: pos,
                geofence: _buildCircularGeofence(name: candidate, center: pos, radiusMeters: radius),
                source: 'firebase_csv',
              );
            }
            if (fbPartialHit == null &&
                !_hasConflictingComuna(alias, cNameNorm) &&
                (cNameNorm.contains(alias) || alias.contains(cNameNorm))) {
              fbPartialHit = ResolvedStopGeofence(
                name: candidate,
                center: pos,
                geofence: _buildCircularGeofence(name: candidate, center: pos, radiusMeters: radius),
                source: 'firebase_csv',
              );
            }
          }
        }
      } catch (_) {}
    }
    if (fbAllWordsHit != null) return fbAllWordsHit;
    if (fbPartialHit != null) return fbPartialHit;

    // Respaldo portuario determinista si ModoGPS/Firebase no respondieron para San Vicente / SVTI
    if (qMatch.contains('SAN VICENTE') || qMatch.contains('SVTI')) {
      const svtiPos = LatLng(-36.7277, -73.1286);
      return ResolvedStopGeofence(
        name: 'PUERTO_SVTI',
        center: svtiPos,
        geofence: _buildCircularGeofence(name: 'PUERTO_SVTI', center: svtiPos, radiusMeters: 250.0),
        source: 'modogps',
      );
    }

    // 3) Fuente 3: Búsqueda en línea (ESTRICTO ÚLTIMO RECURSO) + caché cabin_geo_v3_ + rate-limit Nominatim 1 req/1,1 s
    final memCached = _geocodeMemoryCache[qMatch];
    if (memCached != null) {
      return ResolvedStopGeofence(
        name: nombreLimpio,
        center: memCached,
        geofence: _buildCircularGeofence(name: nombreLimpio, center: memCached, radiusMeters: 250.0),
        source: 'online_search',
      );
    }

    final cached = await _readGeocodeCache(qMatch);
    if (cached != null) {
      _putMemoryGeocode(qMatch, cached);
      return ResolvedStopGeofence(
        name: nombreLimpio,
        center: cached,
        geofence: _buildCircularGeofence(name: nombreLimpio, center: cached, radiusMeters: 250.0),
        source: 'online_search',
      );
    }

    const nominatimHost = 'nominatim.openstreetmap.org';
    if (isHostInCooldown(nominatimHost)) {
      return null;
    }

    final explicitComunas = _knownComunas.where((c) => qMatch.contains(c)).toSet();

    for (final searchText in ['$nombreLimpio, Chile', '$nombreLimpio, Biobio, Chile']) {
      if (isHostInCooldown(nominatimHost)) break;
      final url = Uri.parse(
        'https://nominatim.openstreetmap.org/search?q=${Uri.encodeComponent(searchText)}'
        '&format=json&limit=5&countrycodes=cl&viewbox=-74.0,-35.8,-71.0,-38.5',
      );
      try {
        final res = await _runWithNominatimRateLimit(
          () => _httpClient
              .get(url, headers: const {'User-Agent': 'BitacoraTMS/1.0 (contacto@bitacora.cl)'})
              .timeout(_nominatimRequestTimeout),
        );
        if (res.statusCode == 429 || res.statusCode >= 500) {
          _recordHostFailure(nominatimHost);
          break;
        }
        if (res.statusCode != 200) continue;
        _recordHostSuccess(nominatimHost);
        final list = jsonDecode(res.body) as List?;
        if (list == null || list.isEmpty) continue;

        for (final rawItem in list) {
          if (rawItem is! Map<String, dynamic>) continue;
          final displayNorm = _normalizeForMatch((rawItem['display_name'] ?? '').toString());
          if (explicitComunas.isNotEmpty &&
              !explicitComunas.any((c) => displayNorm.contains(c))) {
            continue;
          }
          final lat = double.tryParse(rawItem['lat']?.toString() ?? '');
          final lon = double.tryParse(rawItem['lon']?.toString() ?? '');
          if (lat != null && lon != null && lat != 0 && lon != 0) {
            final pos = LatLng(lat, lon);
            await _saveGeocodeCache(qMatch, pos);
            return ResolvedStopGeofence(
              name: nombreLimpio,
              center: pos,
              geofence: _buildCircularGeofence(name: nombreLimpio, center: pos, radiusMeters: 250.0),
              source: 'online_search',
            );
          }
        }
      } on SocketException {
        _recordHostFailure(nominatimHost);
        break;
      } on http.ClientException {
        _recordHostFailure(nominatimHost);
        break;
      } on TimeoutException {
        _recordHostFailure(nominatimHost);
        break;
      } catch (_) {}
    }
    return null;
  }

  Future<List<Map<String, dynamic>>> listOfficialRoutes({
    required String idEmpresa,
    String? idChofer,
  }) async {
    final Map<String, Map<String, dynamic>> dedup = {};
    final cleanEmpresa = idEmpresa.trim();
    if (cleanEmpresa.isEmpty) return [];

    // 1) Rutas oficiales estrictamente de la empresa actual (SEC-006: sin migración oportunista de docs ajenos/legacy)
    try {
      final snap = await _firestore
          .collection('rutas_oficiales')
          .where('idEmpresa', isEqualTo: cleanEmpresa)
          .limit(30)
          .get()
          .timeout(_firestoreReadTimeout);
      for (final d in snap.docs) {
        final data = d.data();
        final origin = (data['originName'] ?? '').toString();
        final client = (data['clientName'] ?? '').toString();
        final dest = (data['destinationName'] ?? '').toString();
        final key = buildFullRouteKey(origin, client, dest);
        dedup[key] = {'id': d.id, 'tripCount': 1, ...data};
      }
    } catch (_) {}

    // 2) Complementar con viajes históricos del propio conductor (compatible con B02B isOwner())
    final effectiveUid = (idChofer ?? _currentUidResolver() ?? '').trim();
    if (effectiveUid.isNotEmpty) {
      try {
        final tripsSnap = await _firestore
            .collection('viajes')
            .where('idEmpresa', isEqualTo: cleanEmpresa)
            .where('idChofer', isEqualTo: effectiveUid)
            .orderBy('startDate', descending: true)
            .limit(80)
            .get()
            .timeout(_firestoreReadTimeout);
        for (final doc in tripsSnap.docs) {
          final t = doc.data();
          final origin = (t['origin'] ?? '').toString().trim();
          final client = (t['client'] ?? '').toString().trim();
          final dest = (t['destination'] ?? '').toString().trim();
          if (origin.isEmpty || dest.isEmpty) continue;
          final key = buildFullRouteKey(origin, client, dest);
          if (dedup.containsKey(key)) {
            dedup[key]!['tripCount'] = ((dedup[key]!['tripCount'] as int?) ?? 1) + 1;
          } else {
            dedup[key] = {
              'id': doc.id,
              'idEmpresa': cleanEmpresa,
              'originName': origin,
              'clientName': client,
              'destinationName': dest,
              'distanceKm': (t['totalKm'] as num?)?.toDouble() ?? 0,
              'tripCount': 1,
              'points': const [],
            };
          }
        }
      } catch (_) {}
    }

    return dedup.values.toList();
  }

  static bool isBaseOrHomeQuery(String raw) {
    final m = _normalizeForMatch(raw);
    if (m.isEmpty) return false;
    if (m.contains('CASA MATRIZ')) return false;
    return RegExp(r'\b(BASE|CASA)\b').hasMatch(m);
  }

  /// Geocodifica una parada delegando en [resolveStopGeofence].
  /// Cuando [skipGeofenceLookup] es `true` (porque el llamador ya invocó `resolveStopGeofence`
  /// y recibió `null`), omite inmediatamente la segunda consulta redundante (`PRF-011`).
  Future<LatLng?> geocodePlace(
    String query, {
    String idEmpresa = '',
    LatLng? currentPosition,
    List<GpsGeofence> preloadedGeofences = const [],
    bool skipGeofenceLookup = false,
  }) async {
    if (skipGeofenceLookup) return null;
    final resolved = await resolveStopGeofence(
      query,
      idEmpresa: idEmpresa,
      preloadedGeofences: preloadedGeofences,
      currentPosition: currentPosition,
    );
    return resolved?.center;
  }

  /// Obtiene incidencias activas globales (anónimas, últimas 3 horas) para mostrarlas en el mapa.
  Future<List<RouteIncidentMarker>> fetchActiveIncidents() async {
    try {
      final cutoff = Timestamp.fromDate(_clock().subtract(const Duration(hours: 3)));
      final snap = await _firestore
          .collection('incidencias_ruta')
          .where('active', isEqualTo: true)
          .where('createdAt', isGreaterThanOrEqualTo: cutoff)
          .orderBy('createdAt', descending: true)
          .limit(50)
          .get()
          .timeout(_firestoreReadTimeout);
      return snap.docs.map((doc) {
        final d = doc.data();
        final lat = (d['lat'] as num?)?.toDouble();
        final lng = (d['lng'] as num?)?.toDouble();
        if (lat == null || lng == null) return null;
        return RouteIncidentMarker(
          type: (d['type'] ?? 'Incidencia').toString(),
          position: LatLng(lat, lng),
          createdAt: (d['createdAt'] as Timestamp?)?.toDate(),
        );
      }).whereType<RouteIncidentMarker>().toList();
    } catch (_) {
      return [];
    }
  }

  /// Registra una incidencia vial en `incidencias_ruta` exigiendo `idEmpresa` e `idChofer` (`SEC-006`).
  /// Aborta sin escribir si cualquiera de los dos es nulo o vacío. Offline-first (timeout 3 s).
  Future<bool> reportIncident({
    required String tripId,
    required String type,
    required LatLng position,
    String? idEmpresa,
    String? idChofer,
  }) async {
    final resolvedChofer = (idChofer ?? _currentUidResolver() ?? '').trim();
    if (resolvedChofer.isEmpty) return false;

    var resolvedEmpresa = (idEmpresa ?? '').trim();
    if (resolvedEmpresa.isEmpty) {
      try {
        final userDoc = await _firestore
            .collection('usuarios')
            .doc(resolvedChofer)
            .get()
            .timeout(_firestoreReadTimeout);
        resolvedEmpresa = (userDoc.data()?['idEmpresa'] ?? '').toString().trim();
      } catch (_) {}
    }
    if (resolvedEmpresa.isEmpty) return false;

    final writeFuture = _firestore.collection('incidencias_ruta').add({
      'idEmpresa': resolvedEmpresa,
      'idChofer': resolvedChofer,
      if (tripId.trim().isNotEmpty) 'tripId': tripId.trim(),
      'type': type,
      'lat': position.latitude,
      'lng': position.longitude,
      'createdAt': FieldValue.serverTimestamp(),
      'active': true,
    });
    final completer = Completer<void>();
    final timer = Timer(_offlineWriteTimeout, () {
      if (!completer.isCompleted) completer.complete();
    });
    unawaited(
      writeFuture.then((_) {
        timer.cancel();
        if (!completer.isCompleted) completer.complete();
      }).catchError((Object err) {
        timer.cancel();
        AppLogger.e('[CabinRouting] Error diferido al reportar incidencia', err);
        if (!completer.isCompleted) completer.complete();
      }),
    );
    await completer.future;
    return true;
  }
}

/// Segmento operativo derivado desde la fuente única del viaje (`TripModel`).
class CabinMissionSegment {
  final String tipo; // 'posicionamiento_vacio' | 'intermedio' | 'cargado' | 'directo'
  final String badgeLabel; // 'T1: Vacío' | 'Intermedio' | 'T2: Cargado' | 'Ruta Directa'
  final String destino;
  final String estado; // 'completado' | 'en_ruta' | 'pendiente'

  const CabinMissionSegment({
    required this.tipo,
    required this.badgeLabel,
    required this.destino,
    required this.estado,
  });

  bool get isDone => estado == 'completado';
  bool get isCurrent => estado == 'en_ruta';
}

/// Fuente única de verdad para segmentos de ruta, etiquetas de geocerca e hitos
/// compartida entre `DriverDashboardScreen` y `CabinNavigatorScreen`.
class CabinMissionSegments {
  /// Formatea un nombre de geocerca técnico (ej. `FIORDO_AUSTRAL_SUCURSAL`)
  /// a una etiqueta legible (`FIORDO AUSTRAL SUCURSAL`).
  static String formatGeofenceLabel(String raw) {
    return raw.replaceAll('_', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Unifica el texto del hito mostrado entre el Dashboard y el Navegador usando [TripMilestone].
  static String normalizeHitoLabel(String? raw) {
    return TripMilestone.fromRaw(raw).label;
  }

  /// Resuelve el destino final canónico del viaje (`puntoDescarga` o `destination`).
  static String resolveFinalDestination({
    required String destination,
    String? puntoDescarga,
  }) {
    final desc = (puntoDescarga ?? '').trim();
    if (desc.isNotEmpty) return desc;
    return destination.trim();
  }

  static bool isBaseOrHomeLabel(String text) {
    final up = CabinRoutingService.normalizePlaceQuery(text).toUpperCase();
    return up.isEmpty ||
        up == 'BASE' ||
        up == 'CASA' ||
        up.contains('BASE') ||
        up.contains('CASA');
  }

  static bool isHitoInTramoT2(String? hito) {
    return TripMilestone.fromRaw(hito).isInTramoT2;
  }

  static bool isHitoInFaena(String? hito) {
    return TripMilestone.fromRaw(hito).isInFaena;
  }

  /// Verifica si el nombre de la geocerca satelital actual coincide con el cliente/planta de carga.
  static bool geofenceMatchesTarget(String? geofenceName, String? targetName) {
    final g = CabinRoutingService.normalizePlaceQuery(
      formatGeofenceLabel(geofenceName ?? ''),
    ).toUpperCase();
    final t = CabinRoutingService.normalizePlaceQuery(
      formatGeofenceLabel(targetName ?? ''),
    ).toUpperCase();
    if (g.isEmpty || t.isEmpty) return false;
    if (g == t || g.contains(t) || t.contains(g)) return true;
    final gWords = g.split(' ').where((w) => w.length >= 3).toSet();
    final tWords = t.split(' ').where((w) => w.length >= 3).toSet();
    if (gWords.isEmpty || tWords.isEmpty) return false;
    return tWords.every(gWords.contains) || gWords.every(tWords.contains);
  }

  /// Cola ordenada y deduplicada de paradas de cliente/carga (sin incluir el destino final).
  static List<String> buildOrderedClientStops({
    required String client,
    required String finalDestination,
    List<String> paradasIntermedias = const [],
  }) {
    final destNorm = CabinRoutingService.normalizePlaceQuery(finalDestination).toUpperCase();
    final result = <String>[];
    final seen = <String>{};

    void tryAdd(String raw) {
      final cleaned = raw.trim();
      if (cleaned.isEmpty || isBaseOrHomeLabel(cleaned)) return;
      final norm = CabinRoutingService.normalizePlaceQuery(cleaned).toUpperCase();
      if (norm.isEmpty || norm == destNorm || seen.contains(norm)) return;
      seen.add(norm);
      result.add(cleaned);
    }

    tryAdd(client);
    for (final stop in paradasIntermedias) {
      tryAdd(stop);
    }
    return result;
  }

  /// Construye la lista canónica de segmentos a partir de `TripModel`.
  /// Siempre refleja los nombres más recientes de `client`, `paradasIntermedias`
  /// y `puntoDescarga ?? destination`, sin quedar pegado a `tramos` obsoletos.
  static List<CabinMissionSegment> buildFromTrip(TripModel trip) {
    return buildSegments(
      origin: trip.origin,
      client: trip.client,
      destination: trip.destination,
      puntoDescarga: trip.puntoDescarga,
      paradasIntermedias: trip.paradasIntermedias ?? const [],
      hitoActual: trip.hitoActual,
      persistedTramos: trip.tramos,
    );
  }

  static List<CabinMissionSegment> buildSegments({
    required String origin,
    required String client,
    required String destination,
    String? puntoDescarga,
    List<String> paradasIntermedias = const [],
    String? hitoActual,
    List<Map<String, dynamic>>? persistedTramos,
  }) {
    final finalDest = resolveFinalDestination(
      destination: destination,
      puntoDescarga: puntoDescarga,
    );
    final clientStops = buildOrderedClientStops(
      client: client,
      finalDestination: finalDest,
      paradasIntermedias: paradasIntermedias,
    );

    if (clientStops.isEmpty && finalDest.isEmpty) {
      return const [];
    }

    final milestone = TripMilestone.fromRaw(hitoActual);
    final inT2 = milestone.isInTramoT2;
    final isFinalized = milestone == TripMilestone.finalizado;

    if (clientStops.isEmpty) {
      return [
        CabinMissionSegment(
          tipo: 'directo',
          badgeLabel: 'Ruta Directa',
          destino: finalDest,
          estado: isFinalized ? 'completado' : 'en_ruta',
        ),
      ];
    }

    final segments = <CabinMissionSegment>[];
    for (int i = 0; i < clientStops.length; i++) {
      final persistedDone = persistedTramos != null &&
          i < persistedTramos.length &&
          persistedTramos[i]['estado'] == 'completado';
      final isDone = inT2 || persistedDone;
      final isCurrent = !inT2 && !isDone && (i == 0 || segments.every((s) => s.isDone));
      segments.add(
        CabinMissionSegment(
          tipo: i == 0 ? 'posicionamiento_vacio' : 'intermedio',
          badgeLabel: i == 0 ? 'T1: Vacío' : 'Intermedio',
          destino: clientStops[i],
          estado: isDone ? 'completado' : (isCurrent ? 'en_ruta' : 'pendiente'),
        ),
      );
    }

    if (finalDest.isNotEmpty) {
      segments.add(
        CabinMissionSegment(
          tipo: 'cargado',
          badgeLabel: 'T2: Cargado',
          destino: finalDest,
          estado: isFinalized ? 'completado' : (inT2 ? 'en_ruta' : 'pendiente'),
        ),
      );
    }

    return segments;
  }

  /// Firma determinista de ruta para detectar ediciones en vivo desde Despacho Web.
  static String routeSignatureFromTrip(TripModel trip) {
    final finalDest = resolveFinalDestination(
      destination: trip.destination,
      puntoDescarga: trip.puntoDescarga,
    );
    final stops = (trip.paradasIntermedias ?? const <String>[])
        .map((s) => CabinRoutingService.normalizePlaceQuery(s).toUpperCase())
        .where((s) => s.isNotEmpty)
        .join(',');
    return [
      CabinRoutingService.normalizePlaceQuery(trip.origin).toUpperCase(),
      CabinRoutingService.normalizePlaceQuery(trip.client).toUpperCase(),
      CabinRoutingService.normalizePlaceQuery(finalDest).toUpperCase(),
      stops,
    ].join('|');
  }
}
