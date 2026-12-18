import 'dart:convert';
import 'dart:math' as math;
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

/// Modelo de Destino de Entrega (Puerto / Depósito / Terminal)
class DeliveryDestination {
  final String id;
  final String nombre;
  final String tipo; // 'puerto', 'deposito', 'planta'
  final String geocercaModoGps;
  final LatLng ubicacion;
  final String descripcion;

  const DeliveryDestination({
    required this.id,
    required this.nombre,
    required this.tipo,
    required this.geocercaModoGps,
    required this.ubicacion,
    required this.descripcion,
  });
}

/// Punto de muestreo topográfico detallado de una ruta
class ElevationProfilePoint {
  final double distanceKm;
  final double altitudeMeters;
  final double gradePercent;
  final LatLng position;

  const ElevationProfilePoint({
    required this.distanceKm,
    required this.altitudeMeters,
    required this.gradePercent,
    required this.position,
  });
}

/// Tramo o rampa crítica de esfuerzo (cuestas, pendientes sostenidas)
class CriticalGradientSegment {
  final double startKm;
  final double endKm;
  final double lengthKm;
  final double avgGradePercent;
  final double maxGradePercent;
  final double elevationGainMeters;
  final String label;

  const CriticalGradientSegment({
    required this.startKm,
    required this.endKm,
    required this.lengthKm,
    required this.avgGradePercent,
    required this.maxGradePercent,
    required this.elevationGainMeters,
    required this.label,
  });
}

/// Informe analítico topográfico completo punto a punto de una ruta
class RouteTopographyAnalysis {
  final double ascentMeters;
  final double descentMeters;
  final double minAltitude;
  final double maxAltitude;
  final double totalDistanceKm;
  final List<ElevationProfilePoint> points;
  final List<CriticalGradientSegment> criticalRamps;
  final double steepClimbKm; // km con pendiente > 3.5%
  final double moderateClimbKm; // km con pendiente 1.5% a 3.5%
  final double flatKm; // km planos -1.5% a +1.5%
  final double descentKm; // km con pendiente < -1.5%
  final String sourceDescription;

  const RouteTopographyAnalysis({
    required this.ascentMeters,
    required this.descentMeters,
    required this.minAltitude,
    required this.maxAltitude,
    required this.totalDistanceKm,
    required this.points,
    required this.criticalRamps,
    required this.steepClimbKm,
    required this.moderateClimbKm,
    required this.flatKm,
    required this.descentKm,
    required this.sourceDescription,
  });

  static RouteTopographyAnalysis empty() {
    return const RouteTopographyAnalysis(
      ascentMeters: 0,
      descentMeters: 0,
      minAltitude: 0,
      maxAltitude: 0,
      totalDistanceKm: 0,
      points: [],
      criticalRamps: [],
      steepClimbKm: 0,
      moderateClimbKm: 0,
      flatKm: 0,
      descentKm: 0,
      sourceDescription: 'Sin datos',
    );
  }
}

/// Servicio que gestiona la arquitectura de Misión, Tramos, Geocercas y Corredores.
///
/// Multi-tenant (`B09B` / `CNT-038` / `ARQ-017`): no contiene terminales, puertos ni
/// clientes privados hardcodeados de una región o empresa específica. Los puntos y
/// geocercas se inyectan dinámicamente desde los datos del tenant activo (fallback vacío).
class RouteMissionService {
  static List<DeliveryDestination> _tenantDeliveryCatalog = const <DeliveryDestination>[];
  static Map<String, String> _tenantClientGeofences = const <String, String>{};

  /// Catálogo dinámico de destinos/terminales configurado para el tenant activo.
  /// Por defecto está vacío si la empresa aún no ha cargado terminales o geocercas.
  static List<DeliveryDestination> get deliveryCatalog =>
      List<DeliveryDestination>.unmodifiable(_tenantDeliveryCatalog);

  /// Mapa dinámico `CLIENTE_NORMALIZADO -> GEOCERCA` cargado para el tenant activo.
  static Map<String, String> get clientGeofences =>
      Map<String, String>.unmodifiable(_tenantClientGeofences);

  /// Configura el catálogo operativo del tenant activo (destinos y/o geocercas por cliente).
  static void configureTenantCatalog({
    Iterable<DeliveryDestination>? destinations,
    Map<String, String>? clientGeofences,
  }) {
    if (destinations != null) {
      _tenantDeliveryCatalog = List<DeliveryDestination>.unmodifiable(destinations);
    }
    if (clientGeofences != null) {
      final normalized = <String, String>{};
      clientGeofences.forEach((rawKey, rawVal) {
        final k = rawKey.trim().toUpperCase();
        final v = rawVal.trim();
        if (k.isNotEmpty && v.isNotEmpty) {
          normalized[k] = v;
        }
      });
      _tenantClientGeofences = Map<String, String>.unmodifiable(normalized);
    }
  }

  /// Limpia el catálogo inyectado del tenant (ej. al cerrar sesión o cambiar de empresa).
  static void clearTenantCatalog() {
    _tenantDeliveryCatalog = const <DeliveryDestination>[];
    _tenantClientGeofences = const <String, String>{};
  }

  /// Asocia un nombre de cliente comercial con su geocerca configurada para el tenant activo.
  /// Retorna `null` de forma segura si el tenant no ha registrado una geocerca para ese cliente.
  static String? findGeofenceForClient(
    String clientName, {
    Map<String, String>? tenantGeofences,
    Iterable<DeliveryDestination>? tenantCatalog,
  }) {
    final clean = clientName.toUpperCase().trim();
    if (clean.isEmpty) return null;

    final map = tenantGeofences ?? _tenantClientGeofences;
    if (map.containsKey(clean)) return map[clean];
    for (final entry in map.entries) {
      final key = entry.key.toUpperCase().trim();
      if (key.isNotEmpty && (clean.contains(key) || key.contains(clean))) {
        return entry.value;
      }
    }

    final catalog = tenantCatalog ?? _tenantDeliveryCatalog;
    for (final dest in catalog) {
      final destName = dest.nombre.toUpperCase().trim();
      final destGeo = dest.geocercaModoGps.toUpperCase().trim();
      if ((destName.isNotEmpty && (clean.contains(destName) || destName.contains(clean))) ||
          (destGeo.isNotEmpty && clean.contains(destGeo))) {
        return dest.geocercaModoGps;
      }
    }
    return null;
  }

  /// Asocia un nombre de puerto, terminal o depósito con su geocerca configurada para el tenant.
  /// Retorna `null` de forma segura si no existe coincidencia en el catálogo del tenant.
  static String? findGeofenceForDestination(
    String destinationName, {
    Iterable<DeliveryDestination>? tenantCatalog,
    Map<String, String>? tenantGeofences,
  }) {
    final clean = destinationName.toUpperCase().trim();
    if (clean.isEmpty) return null;

    final catalog = tenantCatalog ?? _tenantDeliveryCatalog;
    for (final dest in catalog) {
      final destName = dest.nombre.toUpperCase().trim();
      final destGeo = dest.geocercaModoGps.toUpperCase().trim();
      if ((destName.isNotEmpty && (clean.contains(destName) || destName.contains(clean))) ||
          (destGeo.isNotEmpty && clean.contains(destGeo))) {
        return dest.geocercaModoGps;
      }
    }

    final map = tenantGeofences ?? _tenantClientGeofences;
    if (map.containsKey(clean)) return map[clean];
    for (final entry in map.entries) {
      final key = entry.key.toUpperCase().trim();
      if (key.isNotEmpty && (clean.contains(key) || key.contains(clean))) {
        return entry.value;
      }
    }
    return null;
  }

  /// Construye los tramos iniciales de la misión predictiva diferenciando por `tipoOperacion` (`ARQ-011`):
  /// - `'exportacion'` (y default retrocompatible si llega `null`):
  ///   Tramo 1 = `posicionamiento_vacio` (base/retiro vacío → planta cliente) → Tramo Final = `cargado` (planta → puerto/destino).
  /// - `'importacion'`:
  ///   Tramo 1 = `cargado` (retiro contenedor cargado en puerto/depósito → planta cliente) → Tramo Final = `devolucion_vacio`
  ///   (planta cliente → depósito vacío, solo cuando existe punto de devolución distinto).
  /// - `'carga_general'`:
  ///   Tramo(s) directos `cargado` sin fabricar tramos ficticios de retiro o devolución de contenedor vacío.
  static List<Map<String, dynamic>> buildMissionLegs({
    required String origin,
    required String client,
    required String puntoDescarga,
    List<String>? paradasIntermedias,
    String? tipoOperacion,
    Iterable<DeliveryDestination>? tenantCatalog,
    Map<String, String>? tenantClientGeofences,
  }) {
    String? resolveClientGeo(String name) => findGeofenceForClient(
          name,
          tenantGeofences: tenantClientGeofences,
          tenantCatalog: tenantCatalog,
        );
    String? resolveDestGeo(String name) => findGeofenceForDestination(
          name,
          tenantCatalog: tenantCatalog,
          tenantGeofences: tenantClientGeofences,
        );
    final legs = <Map<String, dynamic>>[];
    final nowStr = DateTime.now().toIso8601String();
    final cleanOrigin = origin.trim();
    final cleanClient = client.trim();
    final cleanDescarga = puntoDescarga.trim();
    final cleanParadas = (paradasIntermedias ?? const <String>[])
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    // Default retrocompatible para viajes/llamadas históricas sin `tipoOperacion`: 'exportacion'
    final rawOp = (tipoOperacion ?? '').trim().toLowerCase();
    final String normalizedOp = switch (rawOp) {
      'importacion' => 'importacion',
      'carga_general' => 'carga_general',
      'exportacion' => 'exportacion',
      _ => 'exportacion',
    };

    Map<String, dynamic> makeLeg({
      required int index,
      required String tipo,
      required String nombre,
      required String legOrigin,
      required String legDest,
      required String? geocercaDestino,
      required bool active,
    }) {
      return {
        'id': 'tramo_$index',
        'tipo': tipo,
        'nombre': nombre,
        'origen': legOrigin,
        'destino': legDest,
        'geocercaDestino': geocercaDestino,
        'estado': active ? 'en_ruta' : 'pendiente',
        'horaInicio': active ? nowStr : null,
        'horaFin': null,
        'kmGps': null,
        'desnivelPositivoM': 0.0,
        'desnivelNegativoM': 0.0,
        'corredorDetectado': null,
      };
    }

    if (normalizedOp == 'carga_general') {
      // Carga General: solo tramos directos de carga (`cargado`), jamás posicionamiento/devolución de contenedor vacío.
      final bool hasDistinctClientAndDest = cleanClient.isNotEmpty &&
          cleanDescarga.isNotEmpty &&
          cleanClient.toLowerCase() != cleanDescarga.toLowerCase();

      int legIndex = 1;
      if (hasDistinctClientAndDest) {
        legs.add(makeLeg(
          index: legIndex++,
          tipo: 'cargado',
          nombre: 'Tramo 1: Traslado de Carga General',
          legOrigin: cleanOrigin,
          legDest: cleanClient,
          geocercaDestino: resolveClientGeo(cleanClient) ?? resolveDestGeo(cleanClient),
          active: true,
        ));
        String prevStop = cleanClient;
        for (final stop in cleanParadas) {
          legs.add(makeLeg(
            index: legIndex,
            tipo: 'parada_intermedia',
            nombre: 'Tramo $legIndex: Parada Intermedia ($stop)',
            legOrigin: prevStop,
            legDest: stop,
            geocercaDestino: resolveClientGeo(stop) ?? resolveDestGeo(stop),
            active: false,
          ));
          prevStop = stop;
          legIndex++;
        }
        legs.add(makeLeg(
          index: legIndex,
          tipo: 'cargado',
          nombre: 'Tramo $legIndex: Entrega Carga General',
          legOrigin: prevStop,
          legDest: cleanDescarga,
          geocercaDestino: resolveDestGeo(cleanDescarga) ?? resolveClientGeo(cleanDescarga),
          active: false,
        ));
      } else {
        final finalTarget = cleanDescarga.isNotEmpty ? cleanDescarga : cleanClient;
        String prevStop = cleanOrigin;
        if (cleanParadas.isNotEmpty) {
          for (int i = 0; i < cleanParadas.length; i++) {
            final stop = cleanParadas[i];
            legs.add(makeLeg(
              index: legIndex,
              tipo: i == 0 ? 'cargado' : 'parada_intermedia',
              nombre: i == 0
                  ? 'Tramo $legIndex: Traslado Carga General ($stop)'
                  : 'Tramo $legIndex: Parada Intermedia ($stop)',
              legOrigin: prevStop,
              legDest: stop,
              geocercaDestino: resolveClientGeo(stop) ?? resolveDestGeo(stop),
              active: i == 0,
            ));
            prevStop = stop;
            legIndex++;
          }
          if (finalTarget.isNotEmpty) {
            legs.add(makeLeg(
              index: legIndex,
              tipo: 'cargado',
              nombre: 'Tramo $legIndex: Entrega Carga General',
              legOrigin: prevStop,
              legDest: finalTarget,
              geocercaDestino: resolveDestGeo(finalTarget) ?? resolveClientGeo(finalTarget),
              active: false,
            ));
          }
        } else {
          legs.add(makeLeg(
            index: 1,
            tipo: 'cargado',
            nombre: 'Tramo 1: Traslado Directo (Carga General)',
            legOrigin: cleanOrigin,
            legDest: finalTarget,
            geocercaDestino: resolveDestGeo(finalTarget) ?? resolveClientGeo(finalTarget),
            active: true,
          ));
        }
      }
      return legs;
    }

    if (normalizedOp == 'importacion') {
      // Importación: Tramo 1 = Retiro contenedor cargado (Puerto/Depósito -> Planta Cliente)
      final firstTarget = cleanClient.isNotEmpty ? cleanClient : cleanDescarga;
      legs.add(makeLeg(
        index: 1,
        tipo: 'cargado',
        nombre: 'Tramo 1: Retiro Cargado a Planta (Importación)',
        legOrigin: cleanOrigin,
        legDest: firstTarget,
        geocercaDestino: resolveClientGeo(firstTarget) ?? resolveDestGeo(firstTarget),
        active: true,
      ));

      int legIndex = 2;
      String prevStop = firstTarget;
      for (final stop in cleanParadas) {
        legs.add(makeLeg(
          index: legIndex,
          tipo: 'parada_intermedia',
          nombre: 'Tramo $legIndex: Parada Intermedia ($stop)',
          legOrigin: prevStop,
          legDest: stop,
          geocercaDestino: resolveClientGeo(stop) ?? resolveDestGeo(stop),
          active: false,
        ));
        prevStop = stop;
        legIndex++;
      }

      // Tramo Final: Devolución de contenedor vacío solo cuando hay punto de devolución/descarga distinto
      if (cleanDescarga.isNotEmpty &&
          cleanDescarga.toLowerCase() != prevStop.toLowerCase()) {
        legs.add(makeLeg(
          index: legIndex,
          tipo: 'devolucion_vacio',
          nombre: 'Tramo $legIndex: Devolución Contenedor Vacío',
          legOrigin: prevStop,
          legDest: cleanDescarga,
          geocercaDestino: resolveDestGeo(cleanDescarga) ?? resolveClientGeo(cleanDescarga),
          active: false,
        ));
      }
      return legs;
    }

    // Exportación (y default retrocompatible):
    // Tramo 1: Posicionamiento en Vacío (Desde Origen / Base hacia la Planta/Cliente)
    legs.add(makeLeg(
      index: 1,
      tipo: 'posicionamiento_vacio',
      nombre: 'Tramo 1: Posicionamiento a Planta (Vacío)',
      legOrigin: origin,
      legDest: client,
      geocercaDestino: resolveClientGeo(client),
      active: true,
    ));

    int legIndex = 2;

    // Tramos Intermedios (Si se agregaron multi-paradas)
    if (cleanParadas.isNotEmpty) {
      String prevStop = client;
      for (final stop in cleanParadas) {
        legs.add(makeLeg(
          index: legIndex,
          tipo: 'parada_intermedia',
          nombre: 'Tramo $legIndex: Parada Intermedia ($stop)',
          legOrigin: prevStop,
          legDest: stop,
          geocercaDestino: resolveClientGeo(stop) ?? resolveDestGeo(stop),
          active: false,
        ));
        prevStop = stop;
        legIndex++;
      }
    }

    // Tramo Final: Con Carga hacia Puerto o Depósito
    final prevOrigin = cleanParadas.isNotEmpty ? cleanParadas.last : client;

    legs.add(makeLeg(
      index: legIndex,
      tipo: 'cargado',
      nombre: 'Tramo $legIndex: Traslado a Destino (Cargado)',
      legOrigin: prevOrigin,
      legDest: puntoDescarga,
      geocercaDestino: resolveDestGeo(puntoDescarga),
      active: false,
    ));

    return legs;
  }

  /// Detecta si el punto actual o la trayectoria corresponde a uno de los corredores principales
  /// (Ruta 152 Itata vs Ruta 146 Cabrero vs Ruta 5 Sur)
  static String? detectCorridor(double lat, double lng) {
    // 1. Corredor Autopista del Itata (Ruta 152):
    // Conecta Chillán con Concepción entre lat -36.60 y -36.75, lng -72.60 y -72.95
    if (lat >= -36.78 && lat <= -36.58 && lng >= -72.95 && lng <= -72.30) {
      // Diferenciamos si está más al norte (Ruta 152 Itata)
      if (lat < -36.65) {
        return 'Ruta 152 (Autopista del Itata)';
      }
    }

    // 2. Corredor Autopista Concepción - Cabrero (Ruta 146):
    // Cruza desde Cabrero (-37.03, -72.40) hacia Concepción (-36.82, -73.05)
    if (lat >= -37.10 && lat <= -36.80 && lng >= -72.95 && lng <= -72.40) {
      return 'Ruta 146 (Autopista Cabrero)';
    }

    // 3. Corredor Ruta 5 Sur (Eje Longitudinal):
    // Entre Chillán y Los Ángeles alrededor de longitud -72.30 a -72.10
    if (lat >= -37.45 && lat <= -36.45 && lng >= -72.40 && lng <= -72.05) {
      return 'Ruta 5 Sur';
    }

    return null;
  }

  /// Calcula el desnivel topográfico acumulado (metros subidos vs metros bajados)
  /// a partir de la secuencia de altitudes en metros ('pos.z')
  static Map<String, double> computeElevationProfile(List<double> altitudes) {
    if (altitudes.length < 2) {
      return {'ascentMeters': 0.0, 'descentMeters': 0.0};
    }

    double ascent = 0.0;
    double descent = 0.0;

    for (int i = 1; i < altitudes.length; i++) {
      final diff = altitudes[i] - altitudes[i - 1];
      // Ignorar fluctuaciones de ruido satelital menores a 2 metros
      if (diff > 2.0) {
        ascent += diff;
      } else if (diff < -2.0) {
        descent += diff.abs();
      }
    }

    return {
      'ascentMeters': double.parse(ascent.toStringAsFixed(1)),
      'descentMeters': double.parse(descent.toStringAsFixed(1)),
    };
  }

  /// Genera un análisis topográfico completo y riguroso punto a punto de la ruta.
  /// Si el GPS físico trajo altitudes válidas las utiliza; de lo contrario consulta el modelo SRTM satelital.
  static Future<RouteTopographyAnalysis> analyzeDetailedTopography({
    required List<LatLng> coordinates,
    List<double?>? rawHardwareAltitudes,
  }) async {
    if (coordinates.length < 2) return RouteTopographyAnalysis.empty();

    // 1. Calcular distancias acumuladas punto a punto
    final distancePoints = <double>[0.0];
    const distanceCalc = Distance();
    double totalDistKm = 0.0;

    for (int i = 1; i < coordinates.length; i++) {
      final meters = distanceCalc.as(LengthUnit.Meter, coordinates[i - 1], coordinates[i]);
      totalDistKm += (meters / 1000.0);
      distancePoints.add(totalDistKm);
    }

    // 2. Determinar altitudes (Hardware GPS o SRTM Satelital)
    List<double> altitudes = [];
    String sourceDesc = 'ModoGPS Telemetría pos.z';

    final hasHardware = rawHardwareAltitudes != null &&
        rawHardwareAltitudes.length == coordinates.length &&
        rawHardwareAltitudes.whereType<double>().any((a) => a > 0);

    if (hasHardware) {
      altitudes = rawHardwareAltitudes.map((a) => (a ?? 0.0)).toList();
    } else {
      // Muestrear ordenadamente entre 40 y 60 puntos
      sourceDesc = 'Modelo Digital de Elevación SRTM (Open-Meteo DEM)';
      final step = math.max(1, coordinates.length ~/ 50);
      final sampledIndices = <int>[];
      for (int i = 0; i < coordinates.length; i += step) {
        sampledIndices.add(i);
        if (sampledIndices.length >= 50) break;
      }
      if (sampledIndices.last != coordinates.length - 1) {
        sampledIndices.add(coordinates.length - 1);
      }

      final sampledCoords = sampledIndices.map((idx) => coordinates[idx]).toList();
      final lats = sampledCoords.map((p) => p.latitude.toStringAsFixed(4)).join(',');
      final lngs = sampledCoords.map((p) => p.longitude.toStringAsFixed(4)).join(',');

      try {
        final uri = Uri.parse('https://api.open-meteo.com/v1/elevation?latitude=$lats&longitude=$lngs');
        final res = await http.get(uri).timeout(const Duration(seconds: 7));

        if (res.statusCode == 200) {
          final data = jsonDecode(res.body) as Map;
          final rawElev = (data['elevation'] as List?)?.map((e) => (e as num).toDouble()).toList();
          if (rawElev != null && rawElev.isNotEmpty) {
            // Interpolar linealmente para tener altura en cada punto de coordenada
            altitudes = List.generate(coordinates.length, (i) {
              // Buscar índice sampled más cercano
              int bestSample = 0;
              int minDiff = 999999;
              for (int s = 0; s < sampledIndices.length; s++) {
                final diff = (sampledIndices[s] - i).abs();
                if (diff < minDiff) {
                  minDiff = diff;
                  bestSample = s;
                }
              }
              return bestSample < rawElev.length ? rawElev[bestSample] : 0.0;
            });
          }
        }
      } catch (_) {}
    }

    if (altitudes.isEmpty || altitudes.length != coordinates.length) {
      return RouteTopographyAnalysis.empty();
    }

    // 3. Análisis punto a punto: Pendientes, Desniveles y Categorización
    final profilePoints = <ElevationProfilePoint>[];
    double totalAscent = 0.0;
    double totalDescent = 0.0;
    double minAlt = altitudes.first;
    double maxAlt = altitudes.first;

    double steepClimbKm = 0.0;
    double moderateClimbKm = 0.0;
    double flatKm = 0.0;
    double descentKm = 0.0;

    // Segmentos críticos de esfuerzo
    final criticalRamps = <CriticalGradientSegment>[];
    double currentRampStartKm = -1;
    double currentRampElevGain = 0;
    double currentRampMaxGrade = 0;
    double currentRampSumGrade = 0;
    int currentRampCount = 0;

    for (int i = 0; i < coordinates.length; i++) {
      final alt = altitudes[i];
      if (alt < minAlt) minAlt = alt;
      if (alt > maxAlt) maxAlt = alt;

      double gradePercent = 0.0;
      double segmentDistKm = 0.0;

      if (i > 0) {
        segmentDistKm = distancePoints[i] - distancePoints[i - 1];
        final distMeters = segmentDistKm * 1000.0;
        final deltaH = alt - altitudes[i - 1];

        if (distMeters > 5.0) {
          gradePercent = (deltaH / distMeters) * 100.0;
          // Limitar valores anómalos de GPS
          gradePercent = gradePercent.clamp(-18.0, 18.0);
        }

        if (deltaH > 1.5) {
          totalAscent += deltaH;
        } else if (deltaH < -1.5) {
          totalDescent += deltaH.abs();
        }

        // Categorizar km de marcha
        if (gradePercent > 3.5) {
          steepClimbKm += segmentDistKm;
          // Acumular rampa crítica
          if (currentRampStartKm < 0) {
            currentRampStartKm = distancePoints[i - 1];
            currentRampElevGain = 0;
            currentRampMaxGrade = gradePercent;
            currentRampSumGrade = gradePercent;
            currentRampCount = 1;
          } else {
            if (deltaH > 0) currentRampElevGain += deltaH;
            if (gradePercent > currentRampMaxGrade) currentRampMaxGrade = gradePercent;
            currentRampSumGrade += gradePercent;
            currentRampCount++;
          }
        } else {
          if (currentRampStartKm >= 0) {
            final rampLen = distancePoints[i] - currentRampStartKm;
            if (rampLen >= 0.4 && currentRampElevGain >= 12.0) {
              criticalRamps.add(CriticalGradientSegment(
                startKm: currentRampStartKm,
                endKm: distancePoints[i],
                lengthKm: rampLen,
                avgGradePercent: currentRampCount > 0 ? (currentRampSumGrade / currentRampCount) : 3.5,
                maxGradePercent: currentRampMaxGrade,
                elevationGainMeters: currentRampElevGain,
                label: 'Cuesta / Rampa Km ${currentRampStartKm.toStringAsFixed(1)} - ${distancePoints[i].toStringAsFixed(1)}',
              ));
            }
            currentRampStartKm = -1;
          }

          if (gradePercent >= 1.5 && gradePercent <= 3.5) {
            moderateClimbKm += segmentDistKm;
          } else if (gradePercent >= -1.5 && gradePercent < 1.5) {
            flatKm += segmentDistKm;
          } else {
            descentKm += segmentDistKm;
          }
        }
      }

      profilePoints.add(ElevationProfilePoint(
        distanceKm: distancePoints[i],
        altitudeMeters: alt,
        gradePercent: gradePercent,
        position: coordinates[i],
      ));
    }

    // Cerrar rampa si terminó al final de la ruta
    if (currentRampStartKm >= 0) {
      final rampLen = totalDistKm - currentRampStartKm;
      if (rampLen >= 0.4 && currentRampElevGain >= 12.0) {
        criticalRamps.add(CriticalGradientSegment(
          startKm: currentRampStartKm,
          endKm: totalDistKm,
          lengthKm: rampLen,
          avgGradePercent: currentRampCount > 0 ? (currentRampSumGrade / currentRampCount) : 3.5,
          maxGradePercent: currentRampMaxGrade,
          elevationGainMeters: currentRampElevGain,
          label: 'Rampa de Llegada Km ${currentRampStartKm.toStringAsFixed(1)}',
        ));
      }
    }

    return RouteTopographyAnalysis(
      ascentMeters: double.parse(totalAscent.toStringAsFixed(0)),
      descentMeters: double.parse(totalDescent.toStringAsFixed(0)),
      minAltitude: double.parse(minAlt.toStringAsFixed(0)),
      maxAltitude: double.parse(maxAlt.toStringAsFixed(0)),
      totalDistanceKm: double.parse(totalDistKm.toStringAsFixed(1)),
      points: profilePoints,
      criticalRamps: criticalRamps,
      steepClimbKm: double.parse(steepClimbKm.toStringAsFixed(1)),
      moderateClimbKm: double.parse(moderateClimbKm.toStringAsFixed(1)),
      flatKm: double.parse(flatKm.toStringAsFixed(1)),
      descentKm: double.parse(descentKm.toStringAsFixed(1)),
      sourceDescription: sourceDesc,
    );
  }
}

