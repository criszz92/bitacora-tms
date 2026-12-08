import 'dart:convert';
import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../admin/domain/services/modogps_service.dart';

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
}

class CabinRouteResult {
  final List<LatLng> points;
  final List<RouteManeuverStep> steps;
  final double totalDistanceKm;
  final double durationMinutes;
  final bool isOfficial;
  final bool isDirectFallback;

  const CabinRouteResult({
    required this.points,
    required this.steps,
    required this.totalDistanceKm,
    required this.durationMinutes,
    required this.isOfficial,
    this.isDirectFallback = false,
  });
}

/// Servicio de ruteo para Navegador Cabina:
/// 1) Caché en memoria (5 min TTL por coordenadas a 4 decimales ~11m).
/// 2) Prioriza Rutas Oficiales homologadas en Firestore (`rutas_oficiales`).
/// 3) Fallback gratuito con OSRM (timeout 6s) + polilínea directa sin congelar UI.
/// 4) Registra incidencias en `incidencias_ruta`.
class CabinRoutingService {
  static const Duration _cacheTtl = Duration(minutes: 5);
  static const Distance _haversine = Distance();
  static final Map<String, ({CabinRouteResult result, DateTime cachedAt})> _routeCache = {};
  static final Map<String, LatLng> _geocodeMemoryCache = {};
  static bool _purgedV2Cache = false;

  final FirebaseFirestore _firestore;

  CabinRoutingService({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  static void clearCacheForTesting() {
    _routeCache.clear();
    _geocodeMemoryCache.clear();
  }

  static String _coordCacheKey(LatLng origin, LatLng destination) {
    return '${origin.latitude.toStringAsFixed(4)},${origin.longitude.toStringAsFixed(4)}->'
        '${destination.latitude.toStringAsFixed(4)},${destination.longitude.toStringAsFixed(4)}';
  }

  static String buildRouteKey(String origin, String destination) {
    final o = origin.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]+'), '_');
    final d = destination.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]+'), '_');
    return '${o}__$d';
  }

  Future<CabinRouteResult?> fetchRoute({
    required String originName,
    required String destinationName,
    required LatLng origin,
    required LatLng destination,
    String idEmpresa = '',
  }) async {
    final coordKey = _coordCacheKey(origin, destination);
    final cached = _routeCache[coordKey];
    if (cached != null && DateTime.now().difference(cached.cachedAt) < _cacheTtl) {
      return cached.result;
    }

    final key = buildRouteKey(originName, destinationName);
    CabinRouteResult? officialFallback;
    try {
      final doc = await _firestore.collection('rutas_oficiales').doc(key).get();
      if (doc.exists) {
        final data = doc.data() ?? {};
        // Migración silenciosa de rutas legacy sin idEmpresa
        if (idEmpresa.isNotEmpty &&
            (data['idEmpresa'] == null || data['idEmpresa'].toString().trim().isEmpty)) {
          doc.reference.set({'idEmpresa': idEmpresa}, SetOptions(merge: true)).catchError((_) {});
        }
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
          _routeCache[coordKey] = (result: officialFallback, cachedAt: DateTime.now());
          return officialFallback;
        }
      }
    } catch (_) {
      // Fallback a OSRM si falla lectura de Firestore
    }

    final osrmResult = await _fetchFromOsrm(origin, destination);
    if (osrmResult != null && osrmResult.points.length >= 2) {
      _routeCache[coordKey] = (result: osrmResult, cachedAt: DateTime.now());
      return osrmResult;
    }

    // Fallback directo entre waypoints si OSRM tarda >6s o no hay señal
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
      final result = await _queryOsrmEndpoint(endpoint);
      if (result != null && result.points.length >= 2) {
        return result;
      }
    }
    return null;
  }

  Future<CabinRouteResult?> _queryOsrmEndpoint(String endpointUrl) async {
    final url = Uri.parse(endpointUrl);
    try {
      final res = await http
          .get(url, headers: const {'User-Agent': 'BitacoraTMS/1.0 (contacto@bitacora.cl)'})
          .timeout(const Duration(seconds: 8));
      if (res.statusCode == 429 || res.statusCode != 200) return null;
      final json = jsonDecode(res.body) as Map<String, dynamic>;
      final routes = json['routes'] as List?;
      if (routes == null || routes.isEmpty) return null;

      final route = routes.first as Map<String, dynamic>;
      final coords = (route['geometry']?['coordinates'] as List?) ?? [];
      final pts = coords
          .whereType<List>()
          .map((c) => LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()))
          .toList();
      if (pts.length < 2) return null;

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

      return CabinRouteResult(
        points: pts,
        steps: steps,
        totalDistanceKm: ((route['distance'] as num?)?.toDouble() ?? 0) / 1000.0,
        durationMinutes: ((route['duration'] as num?)?.toDouble() ?? 0) / 60.0,
        isOfficial: false,
      );
    } catch (_) {
      return null;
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
    _geocodeMemoryCache[normalizedKey] = pos;
    try {
      final prefs = await SharedPreferences.getInstance();
      await _purgeLegacyV2Cache(prefs);
      await prefs.setString(
        'cabin_geo_v3_$normalizedKey',
        jsonEncode({'lat': pos.latitude, 'lng': pos.longitude}),
      );
    } catch (_) {}
  }

  Future<List<GpsGeofence>> loadAvailableGeofences({String idEmpresa = ''}) async {
    try {
      return await ModoGpsService()
          .fetchGeofences(idEmpresa: idEmpresa.isEmpty ? null : idEmpresa)
          .timeout(const Duration(seconds: 5), onTimeout: () => <GpsGeofence>[]);
    } catch (_) {
      return <GpsGeofence>[];
    }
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

    // 1) Fuente 1: Lista en memoria (preloadedGeofences de ModoGPS API + CSV local)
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

    // 2) Fuente 2: Puntos cargados por CSV en Firebase (infraestructura_vial y geocercas)
    ResolvedStopGeofence? fbAllWordsHit;
    ResolvedStopGeofence? fbPartialHit;
    for (final collectionName in ['infraestructura_vial', 'geocercas']) {
      try {
        final snap = await _firestore.collection(collectionName).limit(500).get();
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

    // 3) Fuente 3: Búsqueda en línea (ESTRICTO ÚLTIMO RECURSO) + caché cabin_geo_v3_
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
      _geocodeMemoryCache[qMatch] = cached;
      return ResolvedStopGeofence(
        name: nombreLimpio,
        center: cached,
        geofence: _buildCircularGeofence(name: nombreLimpio, center: cached, radiusMeters: 250.0),
        source: 'online_search',
      );
    }

    final explicitComunas = _knownComunas.where((c) => qMatch.contains(c)).toSet();

    for (final searchText in ['$nombreLimpio, Chile', '$nombreLimpio, Biobio, Chile']) {
      final url = Uri.parse(
        'https://nominatim.openstreetmap.org/search?q=${Uri.encodeComponent(searchText)}'
        '&format=json&limit=5&countrycodes=cl&viewbox=-74.0,-35.8,-71.0,-38.5',
      );
      try {
        final res = await http
            .get(url, headers: {'User-Agent': 'BitacoraTMS/1.0 (contacto@bitacora.cl)'})
            .timeout(const Duration(seconds: 6));
        if (res.statusCode != 200) continue;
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
      } catch (_) {}
    }
    return null;
  }

  Future<List<Map<String, dynamic>>> listOfficialRoutes({required String idEmpresa}) async {
    final Map<String, Map<String, dynamic>> dedup = {};
    if (idEmpresa.isEmpty) return [];

    // 1) Rutas oficiales de la empresa actual
    try {
      final snap = await _firestore
          .collection('rutas_oficiales')
          .where('idEmpresa', isEqualTo: idEmpresa)
          .limit(30)
          .get();
      for (final d in snap.docs) {
        final data = d.data();
        final origin = (data['originName'] ?? '').toString();
        final client = (data['clientName'] ?? '').toString();
        final dest = (data['destinationName'] ?? '').toString();
        final key = buildFullRouteKey(origin, client, dest);
        dedup[key] = {'id': d.id, 'tripCount': 1, ...data};
      }
    } catch (_) {}

    // 2) Lectura acotada para recuperar rutas_oficiales legacy sin idEmpresa y migrarlas en segundo plano
    try {
      final legacySnap = await _firestore.collection('rutas_oficiales').limit(100).get();
      for (final d in legacySnap.docs) {
        final data = d.data();
        final existingEmp = data['idEmpresa']?.toString().trim() ?? '';
        if (existingEmp.isEmpty) {
          d.reference.set({'idEmpresa': idEmpresa}, SetOptions(merge: true)).catchError((_) {});
          final origin = (data['originName'] ?? '').toString();
          final client = (data['clientName'] ?? '').toString();
          final dest = (data['destinationName'] ?? '').toString();
          final key = buildFullRouteKey(origin, client, dest);
          dedup.putIfAbsent(key, () => {'id': d.id, 'idEmpresa': idEmpresa, 'tripCount': 1, ...data});
        }
      }
    } catch (_) {}

    // Complementar con viajes históricos de la empresa, deduplicando por Origen -> Cliente -> Destino
    try {
      final tripsSnap = await _firestore
          .collection('viajes')
          .where('idEmpresa', isEqualTo: idEmpresa)
          .orderBy('startDate', descending: true)
          .limit(80)
          .get();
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
            'idEmpresa': idEmpresa,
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

    return dedup.values.toList();
  }

  static bool isBaseOrHomeQuery(String raw) {
    final m = _normalizeForMatch(raw);
    if (m.isEmpty) return false;
    if (m.contains('CASA MATRIZ')) return false;
    return RegExp(r'\b(BASE|CASA)\b').hasMatch(m);
  }

  Future<LatLng?> geocodePlace(
    String query, {
    String idEmpresa = '',
    LatLng? currentPosition,
    List<GpsGeofence> preloadedGeofences = const [],
  }) async {
    final resolved = await resolveStopGeofence(
      query,
      idEmpresa: idEmpresa,
      preloadedGeofences: preloadedGeofences,
      currentPosition: currentPosition,
    );
    return resolved?.center;
  }

  Future<void> saveOfficialRoute({
    required String idEmpresa,
    required String originName,
    String clientName = '',
    required String destinationName,
    required List<LatLng> points,
    required double distanceKm,
    required double durationMinutes,
  }) async {
    if (points.length < 2) return;
    final key = buildRouteKey(originName, destinationName);
    await _firestore.collection('rutas_oficiales').doc(key).set({
      'idEmpresa': idEmpresa,
      'originName': originName,
      'clientName': clientName,
      'destinationName': destinationName,
      'distanceKm': distanceKm,
      'durationMinutes': durationMinutes,
      'points': points.map((p) => {'lat': p.latitude, 'lng': p.longitude}).toList(),
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  /// Obtiene incidencias activas globales (anónimas, últimas 3 horas) para mostrarlas en el mapa.
  Future<List<RouteIncidentMarker>> fetchActiveIncidents() async {
    try {
      final cutoff = Timestamp.fromDate(DateTime.now().subtract(const Duration(hours: 3)));
      final snap = await _firestore
          .collection('incidencias_ruta')
          .where('active', isEqualTo: true)
          .where('createdAt', isGreaterThanOrEqualTo: cutoff)
          .limit(50)
          .get();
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

  Future<void> reportIncident({
    required String tripId,
    required String type,
    required LatLng position,
    String? idEmpresa,
  }) async {
    await _firestore.collection('incidencias_ruta').add({
      'type': type,
      'lat': position.latitude,
      'lng': position.longitude,
      'createdAt': FieldValue.serverTimestamp(),
      'active': true,
    });
  }
}

