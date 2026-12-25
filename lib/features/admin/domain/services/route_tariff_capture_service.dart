import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../models/client_tariff_model.dart';
import 'trip_toll_audit_service.dart';

/// Candidato de tramo detectado desde viajes históricos ya cargados en memoria (Bloque 4D).
class CapturedRouteCandidate {
  final String compositeKey;
  final String mandante;
  final String tipoOperacion;
  final String origen;
  final String clientePlanta;
  final String destino;
  final List<String> paradasIntermedias;
  final String suggestedNombreTramo;
  final double tarifaMasReciente;
  final double? promedioKmReal;
  final int kmSampleCount;
  final double promedioPeajesReal;
  final int tollSampleCount;
  final int tripCount;
  final DateTime ultimaFecha;
  final String? matchedClientId;
  final String? matchedClientName;
  final bool isAlreadyCataloged;

  const CapturedRouteCandidate({
    required this.compositeKey,
    required this.mandante,
    required this.tipoOperacion,
    required this.origen,
    required this.clientePlanta,
    required this.destino,
    this.paradasIntermedias = const [],
    required this.suggestedNombreTramo,
    required this.tarifaMasReciente,
    required this.promedioKmReal,
    required this.kmSampleCount,
    required this.promedioPeajesReal,
    required this.tollSampleCount,
    required this.tripCount,
    required this.ultimaFecha,
    this.matchedClientId,
    this.matchedClientName,
    this.isAlreadyCataloged = false,
  });

  ContractedRouteTariff toContractedRouteTariff({required String id}) {
    return ContractedRouteTariff(
      id: id,
      nombreTramo: suggestedNombreTramo,
      origen: origen,
      clientePlanta: clientePlanta,
      destino: destino,
      paradasIntermedias: paradasIntermedias,
      tipoOperacion: tipoOperacion,
      tarifaFlete: tarifaMasReciente,
      comisionConductor: 0.0,
      peajesEstimados: promedioPeajesReal,
      kmEstimados: promedioKmReal,
    );
  }
}

/// Resultado del análisis bajo demanda del Capturador de Tramos (`0` lecturas Firestore extra).
class RouteCaptureAnalysisResult {
  final List<CapturedRouteCandidate> candidates;
  final int analyzedTripsCount;
  final int skippedDuplicatesCount;

  const RouteCaptureAnalysisResult({
    this.candidates = const [],
    this.analyzedTripsCount = 0,
    this.skippedDuplicatesCount = 0,
  });
}

/// Servicio puro API-First para el **Capturador de Tramos** desde historial y Despacho Manual
/// (Ola 2 · Bloque 4D, `HEIRLOG_MASTER_BLUEPRINT.md` Sección 8.4.4).
///
/// Disciplina Spark:
/// - Opera 100% en memoria sobre viajes y gastos ya cargados (`0` lecturas extra).
/// - Reutiliza `TripTollAuditService.filterRegisteredTollsForTrip` para el promedio real de peajes.
class RouteTariffCaptureService {
  static String normalizeSegment(String raw) {
    return raw
        .trim()
        .toLowerCase()
        .replaceAll('á', 'a')
        .replaceAll('à', 'a')
        .replaceAll('ä', 'a')
        .replaceAll('é', 'e')
        .replaceAll('è', 'e')
        .replaceAll('ë', 'e')
        .replaceAll('í', 'i')
        .replaceAll('ì', 'i')
        .replaceAll('ï', 'i')
        .replaceAll('ó', 'o')
        .replaceAll('ò', 'o')
        .replaceAll('ö', 'o')
        .replaceAll('ú', 'u')
        .replaceAll('ù', 'u')
        .replaceAll('ü', 'u')
        .replaceAll('ñ', 'n')
        .replaceAll(RegExp(r'\s+'), ' ');
  }

  static String normalizeOperacion(String? raw) {
    final norm = (raw ?? '').trim().toLowerCase();
    if (norm == TripModel.opImportacion) return TripModel.opImportacion;
    if (norm == TripModel.opExportacion) return TripModel.opExportacion;
    if (norm == TripModel.opCargaGeneral) return TripModel.opCargaGeneral;
    return TripModel.opCargaGeneral;
  }

  /// Clave compuesta canónica: `Mandante + Operación + Origen + Planta/Cliente + Destino`.
  static String buildCompositeRouteKey({
    required String mandante,
    required String tipoOperacion,
    required String origen,
    required String clientePlanta,
    required String destino,
  }) {
    return [
      normalizeSegment(mandante),
      normalizeOperacion(tipoOperacion),
      normalizeSegment(origen),
      normalizeSegment(clientePlanta),
      normalizeSegment(destino),
    ].join('|');
  }

  /// Clave canónica de un tramo dentro de un cliente específico (`Operación + Origen + Planta + Destino`).
  static String buildClientTramoKey({
    required String tipoOperacion,
    required String origen,
    required String clientePlanta,
    required String destino,
  }) {
    return [
      normalizeOperacion(tipoOperacion),
      normalizeSegment(origen),
      normalizeSegment(clientePlanta),
      normalizeSegment(destino),
    ].join('|');
  }

  /// Verifica si [candidate] ya existe en [existingTramos] comparando operación, origen, planta y destino.
  static bool isDuplicateTramo(
    ContractedRouteTariff candidate,
    Iterable<ContractedRouteTariff> existingTramos,
  ) {
    final candKey = buildClientTramoKey(
      tipoOperacion: candidate.tipoOperacion,
      origen: candidate.origen,
      clientePlanta: candidate.clientePlanta,
      destino: candidate.destino,
    );
    for (final existing in existingTramos) {
      final exKey = buildClientTramoKey(
        tipoOperacion: existing.tipoOperacion,
        origen: existing.origen,
        clientePlanta: existing.clientePlanta,
        destino: existing.destino,
      );
      if (exKey == candKey) return true;
    }
    return false;
  }

  /// Resuelve el `ClientTariffModel` que coincide por `razonSocial` normalizada.
  static ClientTariffModel? findMatchingClient({
    required List<ClientTariffModel> existingClients,
    required String mandanteOrClient,
  }) {
    final target = normalizeSegment(mandanteOrClient);
    if (target.isEmpty) return null;
    for (final c in existingClients) {
      if (normalizeSegment(c.razonSocial) == target) {
        return c;
      }
    }
    return null;
  }

  /// Construye un nombre legible de tramo deduplicando nodos vacíos o consecutivos idénticos.
  static String buildSuggestedTramoName({
    required String origen,
    required String clientePlanta,
    required String destino,
  }) {
    final nodes = <String>[];
    for (final raw in [origen, clientePlanta, destino]) {
      final clean = raw.trim();
      if (clean.isEmpty) continue;
      if (nodes.isEmpty || normalizeSegment(nodes.last) != normalizeSegment(clean)) {
        nodes.add(clean);
      }
    }
    return nodes.isEmpty ? 'Tramo sin nombre' : nodes.join(' → ');
  }

  /// Construye un `ContractedRouteTariff` limpio desde el flujo `Ingreso manual` de Despacho Central.
  static ContractedRouteTariff buildTramoFromManualDispatch({
    required String id,
    required String tipoOperacion,
    required String origen,
    required String clientePlanta,
    required String destino,
    List<String> paradasIntermedias = const [],
    required double tarifaFlete,
    double peajesEstimados = 0.0,
    double? kmEstimados,
    double comisionConductor = 0.0,
  }) {
    final cleanOrigen = origen.trim();
    final cleanPlanta = clientePlanta.trim();
    final cleanDestino = destino.trim();
    final cleanParadas = paradasIntermedias
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    final cleanKm = (kmEstimados != null && kmEstimados.isFinite && kmEstimados > 0)
        ? double.parse(kmEstimados.toStringAsFixed(1))
        : null;
    final cleanPeajes =
        (peajesEstimados.isFinite && peajesEstimados > 0) ? peajesEstimados.roundToDouble() : 0.0;
    final cleanTarifa =
        (tarifaFlete.isFinite && tarifaFlete > 0) ? tarifaFlete.roundToDouble() : 0.0;
    final cleanComision = (comisionConductor.isFinite && comisionConductor > 0)
        ? comisionConductor.roundToDouble()
        : 0.0;

    return ContractedRouteTariff(
      id: id,
      nombreTramo: buildSuggestedTramoName(
        origen: cleanOrigen,
        clientePlanta: cleanPlanta,
        destino: cleanDestino,
      ),
      origen: cleanOrigen,
      clientePlanta: cleanPlanta,
      destino: cleanDestino,
      paradasIntermedias: cleanParadas,
      tipoOperacion: normalizeOperacion(tipoOperacion),
      tarifaFlete: cleanTarifa,
      comisionConductor: cleanComision,
      peajesEstimados: cleanPeajes,
      kmEstimados: cleanKm,
    );
  }

  /// Agrupa viajes históricos ya en memoria por `Mandante + Operación + Origen + Planta/Cliente + Destino`,
  /// proponiendo la tarifa más reciente junto al promedio real de KM (1 decimal) y peajes reales
  /// (reutilizando `TripTollAuditService.filterRegisteredTollsForTrip`), excluyendo duplicados ya catalogados.
  static RouteCaptureAnalysisResult extractCandidateRoutes({
    required List<TripModel> historicalTrips,
    required List<ExpenseModel> expenses,
    required List<ClientTariffModel> existingClients,
    ClientTariffModel? filterClient,
    bool includeAlreadyCataloged = false,
  }) {
    final normalizedFilterClient =
        filterClient != null ? normalizeSegment(filterClient.razonSocial) : null;

    // 1) Pre-indexar claves ya catalogadas para detección O(1) anti-duplicados.
    final catalogedCompositeKeys = <String>{};
    final catalogedByClientId = <String, Set<String>>{};
    for (final client in existingClients) {
      final clientTramoKeys = <String>{};
      for (final tramo in client.tramosContratados) {
        catalogedCompositeKeys.add(
          buildCompositeRouteKey(
            mandante: client.razonSocial,
            tipoOperacion: tramo.tipoOperacion,
            origen: tramo.origen,
            clientePlanta: tramo.clientePlanta,
            destino: tramo.destino,
          ),
        );
        clientTramoKeys.add(
          buildClientTramoKey(
            tipoOperacion: tramo.tipoOperacion,
            origen: tramo.origen,
            clientePlanta: tramo.clientePlanta,
            destino: tramo.destino,
          ),
        );
      }
      catalogedByClientId[client.id] = clientTramoKeys;
    }

    // 2) Filtrar viajes realizados operativos válidos y agrupar por clave compuesta.
    final grouped = <String, List<TripModel>>{};
    int analyzedCount = 0;

    for (final trip in historicalTrips) {
      if (!trip.isRealizadoOperativo) continue;
      if (trip.effectiveTarifaFlete <= 0) continue;

      final mandante =
          trip.mandante.trim().isNotEmpty ? trip.mandante.trim() : trip.client.trim();
      final destino = (trip.puntoDescarga != null && trip.puntoDescarga!.trim().isNotEmpty)
          ? trip.puntoDescarga!.trim()
          : trip.destination.trim();
      if (mandante.isEmpty || destino.isEmpty) continue;

      if (normalizedFilterClient != null &&
          normalizeSegment(mandante) != normalizedFilterClient) {
        continue;
      }

      analyzedCount++;
      final key = buildCompositeRouteKey(
        mandante: mandante,
        tipoOperacion: trip.tipoOperacion,
        origen: trip.origin,
        clientePlanta: trip.client,
        destino: destino,
      );
      grouped.putIfAbsent(key, () => <TripModel>[]).add(trip);
    }

    // 3) Agregar cada grupo: tarifa más reciente + promedio real KM (1 decimal) + promedio real peajes.
    final candidates = <CapturedRouteCandidate>[];
    int skippedDuplicates = 0;

    for (final entry in grouped.entries) {
      final groupTrips = List<TripModel>.from(entry.value)
        ..sort((a, b) {
          final cmp = b.startDate.compareTo(a.startDate);
          if (cmp != 0) return cmp;
          final endA = a.endDate ?? a.startDate;
          final endB = b.endDate ?? b.startDate;
          return endB.compareTo(endA);
        });

      final latest = groupTrips.first;
      final mandante = latest.mandante.trim().isNotEmpty
          ? latest.mandante.trim()
          : latest.client.trim();
      final tipoOp = normalizeOperacion(latest.tipoOperacion);
      final origen = latest.origin.trim();
      final planta = latest.client.trim();
      final destino = (latest.puntoDescarga != null && latest.puntoDescarga!.trim().isNotEmpty)
          ? latest.puntoDescarga!.trim()
          : latest.destination.trim();
      final paradas = (latest.paradasIntermedias ?? const <String>[])
          .map((p) => p.trim())
          .where((p) => p.isNotEmpty)
          .toList();

      final matchedClient = filterClient ??
          findMatchingClient(existingClients: existingClients, mandanteOrClient: mandante);

      final clientTramoKey = buildClientTramoKey(
        tipoOperacion: tipoOp,
        origen: origen,
        clientePlanta: planta,
        destino: destino,
      );
      final alreadyCataloged = catalogedCompositeKeys.contains(entry.key) ||
          (matchedClient != null &&
              (catalogedByClientId[matchedClient.id]?.contains(clientTramoKey) ?? false));

      if (alreadyCataloged && !includeAlreadyCataloged) {
        skippedDuplicates++;
        continue;
      }

      // Promedio real de KM (preservando 1 decimal)
      double kmSum = 0.0;
      int kmSamples = 0;
      for (final t in groupTrips) {
        final km = t.totalKm;
        if (km != null && km.isFinite && km > 0) {
          kmSum += km;
          kmSamples++;
        }
      }
      final double? avgKm = kmSamples > 0
          ? double.parse((kmSum / kmSamples).toStringAsFixed(1))
          : null;

      // Promedio real de peajes reutilizando `TripTollAuditService.filterRegisteredTollsForTrip`
      double tollSum = 0.0;
      int tollSamples = 0;
      for (final t in groupTrips) {
        final tripTolls = TripTollAuditService.filterRegisteredTollsForTrip(expenses, t.id);
        if (tripTolls.isEmpty) continue;
        final tripTollTotal = tripTolls.fold<double>(0.0, (acc, e) => acc + e.amount);
        if (tripTollTotal > 0) {
          tollSum += tripTollTotal;
          tollSamples++;
        }
      }
      final double avgTolls =
          tollSamples > 0 ? (tollSum / tollSamples).roundToDouble() : 0.0;

      candidates.add(
        CapturedRouteCandidate(
          compositeKey: entry.key,
          mandante: mandante,
          tipoOperacion: tipoOp,
          origen: origen,
          clientePlanta: planta,
          destino: destino,
          paradasIntermedias: paradas,
          suggestedNombreTramo: buildSuggestedTramoName(
            origen: origen,
            clientePlanta: planta,
            destino: destino,
          ),
          tarifaMasReciente: latest.effectiveTarifaFlete.roundToDouble(),
          promedioKmReal: avgKm,
          kmSampleCount: kmSamples,
          promedioPeajesReal: avgTolls,
          tollSampleCount: tollSamples,
          tripCount: groupTrips.length,
          ultimaFecha: latest.startDate,
          matchedClientId: matchedClient?.id,
          matchedClientName: matchedClient?.razonSocial,
          isAlreadyCataloged: alreadyCataloged,
        ),
      );
    }

    // Ordenar candidatos por mayor recurrencia (tripCount desc) y fecha más reciente.
    candidates.sort((a, b) {
      final cmpCount = b.tripCount.compareTo(a.tripCount);
      if (cmpCount != 0) return cmpCount;
      return b.ultimaFecha.compareTo(a.ultimaFecha);
    });

    return RouteCaptureAnalysisResult(
      candidates: candidates,
      analyzedTripsCount: analyzedCount,
      skippedDuplicatesCount: skippedDuplicates,
    );
  }
}

