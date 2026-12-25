import 'dart:math' as math;
import 'package:latlong2/latlong.dart';
import '../../../../core/utils/road_infrastructure_detector.dart';
import '../../../../core/utils/route_live_monitor.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../models/infraestructura_vial_model.dart';

/// Cruce individual de una plaza de peaje detectada sobre el corredor vial.
class EstimatedTollPass {
  final PuntoInfraestructuraModel peaje;
  final double tarifa;
  final double cumulativeKm;
  final double distanceMeters;
  final int passNumber;

  const EstimatedTollPass({
    required this.peaje,
    required this.tarifa,
    required this.cumulativeKm,
    required this.distanceMeters,
    required this.passNumber,
  });
}

/// Resumen compacto agrupado por plaza (ej. ida y vuelta ×2) para exhibición en panel corredor.
class GroupedTollSummary {
  final PuntoInfraestructuraModel peaje;
  final int passCount;
  final double unitTarifa;
  final double totalTarifa;

  const GroupedTollSummary({
    required this.peaje,
    required this.passCount,
    required this.unitTarifa,
    required this.totalTarifa,
  });
}

/// Resultado determinista de estimación de peajes sobre el corredor vial de Despacho Central.
class CorridorTollEstimate {
  final List<EstimatedTollPass> passes;
  final List<GroupedTollSummary> grouped;
  final double totalEstimado;
  final String source; // 'Infraestructura Vial' | 'Sin coincidencias'

  const CorridorTollEstimate({
    this.passes = const [],
    this.grouped = const [],
    this.totalEstimado = 0.0,
    this.source = 'Sin coincidencias',
  });

  static const CorridorTollEstimate empty = CorridorTollEstimate();

  bool get hasTolls => passes.isNotEmpty;
}

/// Motor puro API-First (desacoplado de Flutter y Firestore) para estimar plazas de peaje
/// y costo total de peajes sobre una polilínea vial (OSRM o `rutas_oficiales`) reutilizando
/// exactamente el catálogo `infraestructura_vial` y las reglas geométricas de Cabina
/// (`RoadInfrastructureDetector` + categoría de peaje del vehículo).
class DispatchTollEstimatorService {
  /// Resuelve la tarifa aplicable de [peaje] según `vehicle.categoriaPeaje` (paridad con Cabina):
  /// - `'camion_2_ejes'` prioriza `tarifaCamionSimple`.
  /// - `'camion_mas_2_ejes'` (o sin vehículo) prioriza `tarifaCamionPesado`.
  static double resolveTarifaForVehicle(
    PuntoInfraestructuraModel peaje,
    VehicleModel? vehicle,
  ) {
    if (vehicle?.categoriaPeaje == 'camion_2_ejes') {
      return peaje.tarifaCamionSimple ?? peaje.tarifaCamionPesado ?? 0.0;
    }
    return peaje.tarifaCamionPesado ?? peaje.tarifaCamionSimple ?? 0.0;
  }

  /// Parsea únicamente plazas de peaje activas desde los mapas de `infraestructura_vial`
  /// ya cargados por `AdminRepository.getDispatchRouteSources` (`0` lecturas extra).
  static List<PuntoInfraestructuraModel> parseTollPlazasFromMaps(
    List<Map<String, dynamic>> rawPoints,
  ) {
    final result = <PuntoInfraestructuraModel>[];
    for (int i = 0; i < rawPoints.length; i++) {
      final raw = rawPoints[i];
      final tipo = (raw['tipo'] ?? '').toString().trim().toLowerCase();
      if (tipo != 'peaje') continue;
      if (raw['activo'] == false) continue;

      final lat = (raw['lat'] as num?)?.toDouble() ?? (raw['latitude'] as num?)?.toDouble();
      final lng = (raw['lng'] as num?)?.toDouble() ?? (raw['longitude'] as num?)?.toDouble();
      if (lat == null || lng == null || !lat.isFinite || !lng.isFinite) continue;
      if (lat == 0.0 && lng == 0.0) continue;

      final id = (raw['id'] ?? '${(raw['nombre'] ?? 'peaje')}_$i').toString();
      result.add(PuntoInfraestructuraModel.fromMap(raw, id));
    }
    return result;
  }

  /// Estima las plazas de peaje cruzadas por [polyline] y su monto total.
  ///
  /// - Requiere `isRealRoadPolyline == true` para evitar falsos positivos sobre líneas rectas.
  /// - Aplica pre-filtro `O(1)` por *bounding-box* (`RouteLiveMonitorEngine.isInsideBoundingBox`).
  /// - Verifica proximidad ortogonal al segmento vial y concordancia de sentido (`RoadInfrastructureDetector`).
  /// - Soporta corredores ida y vuelta (`A -> B -> A`), detectando segundo paso tras avanzar
  ///   al menos [reTriggerMinDistanceKm] km.
  /// - Resuelve casetas paralelas (Nearest Gate) manteniendo la plaza físicamente más cercana
  ///   cuando dos plazas distintas coinciden dentro de `< 0.8 km` del corredor y `< 350 m` entre sí.
  static CorridorTollEstimate estimateAlongCorridor({
    required List<LatLng> polyline,
    required List<PuntoInfraestructuraModel> tollPlazas,
    VehicleModel? vehicle,
    bool isRealRoadPolyline = true,
    double troncalCorridorRadiusMeters = 120.0,
    double lateralCorridorRadiusMeters = 45.0,
    double reTriggerMinDistanceKm = 5.0,
  }) {
    if (!isRealRoadPolyline || polyline.length < 2 || tollPlazas.isEmpty) {
      return CorridorTollEstimate.empty;
    }

    final activeTolls = tollPlazas
        .where((p) => p.activo && p.tipo == TipoPuntoInfraestructura.peaje)
        .toList();
    if (activeTolls.isEmpty) return CorridorTollEstimate.empty;

    // 1) Acumular cruces candidatos por plaza respetando sentido y ventana de re-disparo (ida/vuelta)
    final candidates = <_TollPassCandidate>[];
    final activeWindowByPlaza = <String, _TollPassCandidate>{};

    double cumulativeKm = 0.0;

    for (int i = 0; i < polyline.length - 1; i++) {
      final segStart = polyline[i];
      final segEnd = polyline[i + 1];
      final segMeters = RoadInfrastructureDetector.calculateDistanceMeters(segStart, segEnd);
      if (segMeters < 1.0) continue;

      // Rumbo estable del segmento (si es muy corto, mirar hacia atrás/adelante)
      double? segBearing;
      if (segMeters >= 15.0) {
        segBearing = RoadInfrastructureDetector.calculateBearing(segStart, segEnd);
      } else {
        for (int back = i - 1; back >= 0; back--) {
          if (RoadInfrastructureDetector.calculateDistanceMeters(polyline[back], segEnd) >= 15.0) {
            segBearing = RoadInfrastructureDetector.calculateBearing(polyline[back], segEnd);
            break;
          }
        }
        if (segBearing == null) {
          for (int fwd = i + 2; fwd < polyline.length; fwd++) {
            if (RoadInfrastructureDetector.calculateDistanceMeters(segStart, polyline[fwd]) >= 15.0) {
              segBearing = RoadInfrastructureDetector.calculateBearing(segStart, polyline[fwd]);
              break;
            }
          }
        }
      }

      for (final peaje in activeTolls) {
        // Pre-filtro rápido O(1) por bounding-box antes de Haversine/segmento
        if (!RouteLiveMonitorEngine.isInsideBoundingBox(
          pointLat: peaje.lat,
          pointLng: peaje.lng,
          segStart: segStart,
          segEnd: segEnd,
          deltaDeg: 0.015, // ~1.6 km margen suficiente para cualquier radio de peaje
        )) {
          continue;
        }

        final subLower = peaje.subtipo.toLowerCase();
        final isLateral = subLower.contains('lateral') ||
            subLower.contains('ramal') ||
            subLower.contains('salida');
        final baseRadius = RoadInfrastructureDetector.getOptimalDetectionRadius(
          tipoCode: peaje.tipo.code,
          subtipo: peaje.subtipo,
          radioConfigurado: peaje.radioMetros,
        );
        final maxRadius = isLateral
            ? math.max(baseRadius, lateralCorridorRadiusMeters)
            : math.max(baseRadius, troncalCorridorRadiusMeters);

        final distM = RoadInfrastructureDetector.calculateDistanceToSegmentMeters(
          peaje.position,
          segStart,
          segEnd,
        );
        if (distM > maxRadius) continue;

        if (!RoadInfrastructureDetector.matchesDirection(
          truckHeading: segBearing,
          sentidoPunto: peaje.sentido,
        )) {
          continue;
        }

        // Proyección exacta sobre el segmento [0..1] para que dos segmentos consecutivos
        // que comparten vértice junto a una plaza coincidan en el mismo km acumulado.
        final projFraction = _projectFractionOnSegment(peaje.position, segStart, segEnd);
        final hitKm = cumulativeKm + (projFraction * segMeters / 1000.0);

        final existing = activeWindowByPlaza[peaje.id];
        if (existing == null || (hitKm - existing.cumulativeKm).abs() >= reTriggerMinDistanceKm) {
          final cand = _TollPassCandidate(
            peaje: peaje,
            cumulativeKm: hitKm,
            distanceMeters: distM,
          );
          candidates.add(cand);
          activeWindowByPlaza[peaje.id] = cand;
        } else if (distM < existing.distanceMeters) {
          existing.distanceMeters = distM;
          existing.cumulativeKm = hitKm;
        }
      }

      cumulativeKm += segMeters / 1000.0;
    }

    if (candidates.isEmpty) return CorridorTollEstimate.empty;

    // 2) Desempate Nearest-Gate para casetas paralelas (ej. Norte/Sur o lateral adyacente a troncal)
    candidates.sort((a, b) => a.cumulativeKm.compareTo(b.cumulativeKm));
    final resolved = <_TollPassCandidate>[];

    for (final cand in candidates) {
      bool merged = false;
      for (int idx = resolved.length - 1; idx >= 0; idx--) {
        final prev = resolved[idx];
        if ((cand.cumulativeKm - prev.cumulativeKm).abs() > 0.8) break;
        final physicalGapM = RoadInfrastructureDetector.calculateDistanceMeters(
          cand.peaje.position,
          prev.peaje.position,
        );
        if (physicalGapM <= 350.0) {
          if (cand.distanceMeters < prev.distanceMeters) {
            resolved[idx] = cand;
          }
          merged = true;
          break;
        }
      }
      if (!merged) {
        resolved.add(cand);
      }
    }

    // 3) Construir lista de cruces y resumen agrupado preservando orden de aparición
    final passCountByPlaza = <String, int>{};
    final passes = <EstimatedTollPass>[];
    final groupedOrder = <String>[];
    final groupedMap = <String, _GroupedAccumulator>{};
    double total = 0.0;

    for (final r in resolved) {
      final count = (passCountByPlaza[r.peaje.id] ?? 0) + 1;
      passCountByPlaza[r.peaje.id] = count;
      final rate = resolveTarifaForVehicle(r.peaje, vehicle);
      total += rate;

      passes.add(EstimatedTollPass(
        peaje: r.peaje,
        tarifa: rate,
        cumulativeKm: double.parse(r.cumulativeKm.toStringAsFixed(1)),
        distanceMeters: double.parse(r.distanceMeters.toStringAsFixed(1)),
        passNumber: count,
      ));

      if (!groupedMap.containsKey(r.peaje.id)) {
        groupedOrder.add(r.peaje.id);
        groupedMap[r.peaje.id] = _GroupedAccumulator(
          peaje: r.peaje,
          unitTarifa: rate,
          passCount: 1,
          totalTarifa: rate,
        );
      } else {
        final acc = groupedMap[r.peaje.id]!;
        acc.passCount += 1;
        acc.totalTarifa += rate;
      }
    }

    final grouped = groupedOrder.map((id) {
      final acc = groupedMap[id]!;
      return GroupedTollSummary(
        peaje: acc.peaje,
        passCount: acc.passCount,
        unitTarifa: acc.unitTarifa,
        totalTarifa: acc.totalTarifa,
      );
    }).toList();

    return CorridorTollEstimate(
      passes: passes,
      grouped: grouped,
      totalEstimado: total,
      source: 'Infraestructura Vial',
    );
  }

  /// Calcula la fracción proyectada `[0.0, 1.0]` de [point] sobre `[segStart, segEnd]`.
  static double _projectFractionOnSegment(
    LatLng point,
    LatLng segStart,
    LatLng segEnd,
  ) {
    final latRad = segStart.latitude * math.pi / 180.0;
    const metersPerDegLat = 111320.0;
    final metersPerDegLng = 111320.0 * math.cos(latRad);
    final abx = (segEnd.longitude - segStart.longitude) * metersPerDegLng;
    final aby = (segEnd.latitude - segStart.latitude) * metersPerDegLat;
    final px = (point.longitude - segStart.longitude) * metersPerDegLng;
    final py = (point.latitude - segStart.latitude) * metersPerDegLat;
    final abLenSq = abx * abx + aby * aby;
    if (abLenSq <= 1e-6) return 0.0;
    return ((px * abx + py * aby) / abLenSq).clamp(0.0, 1.0);
  }
}

class _TollPassCandidate {
  final PuntoInfraestructuraModel peaje;
  double cumulativeKm;
  double distanceMeters;

  _TollPassCandidate({
    required this.peaje,
    required this.cumulativeKm,
    required this.distanceMeters,
  });
}

class _GroupedAccumulator {
  final PuntoInfraestructuraModel peaje;
  final double unitTarifa;
  int passCount;
  double totalTarifa;

  _GroupedAccumulator({
    required this.peaje,
    required this.unitTarifa,
    required this.passCount,
    required this.totalTarifa,
  });
}

