import '../../../../core/utils/tms_backbone.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';

enum TrailerInspectionSeverity {
  alDia,
  proximo,
  critico,
  vencido,
  sinConfigurar,
}

class TrailerDocumentCheck {
  final String nombre;
  final DateTime? fechaVencimiento;
  final int? diasRestantes;

  const TrailerDocumentCheck({
    required this.nombre,
    this.fechaVencimiento,
    this.diasRestantes,
  });

  bool get isConfigured => fechaVencimiento != null;
  bool get isExpired => diasRestantes != null && diasRestantes! < 0;
  bool get isCritical => diasRestantes != null && diasRestantes! >= 0 && diasRestantes! <= 7;
  bool get isExpiringSoon => diasRestantes != null && diasRestantes! > 7 && diasRestantes! <= 30;
}

class TrailerMaintenanceSnapshot {
  final TrailerInspectionSeverity severity;
  final String statusLabel;
  final List<TrailerDocumentCheck> documents;
  final double inheritedKmInSession;
  final int coupledTripsInSession;
  final int? daysSinceLastCoupledTrip;

  const TrailerMaintenanceSnapshot({
    required this.severity,
    required this.statusLabel,
    required this.documents,
    required this.inheritedKmInSession,
    required this.coupledTripsInSession,
    this.daysSinceLastCoupledTrip,
  });

  int get configuredDocsCount => documents.where((d) => d.isConfigured).length;
}

/// Evaluador puro (0 lecturas Firestore extra) del estado documental y de inspección
/// para Semirremolques / Ramplas (`HEIRLOG_MASTER_BLUEPRINT.md` Sección 8.4.7).
class TrailerMaintenanceEvaluator {
  static TrailerMaintenanceSnapshot evaluate(
    VehicleModel trailer, {
    List<TripModel> sessionTrips = const [],
    DateTime? now,
  }) {
    final referenceNow = now ?? DateTime.now();
    final today = DateTime(referenceNow.year, referenceNow.month, referenceNow.day);

    int? daysUntil(DateTime? target) {
      if (target == null) return null;
      final normalized = DateTime(target.year, target.month, target.day);
      return normalized.difference(today).inDays;
    }

    final docs = [
      TrailerDocumentCheck(
        nombre: 'Rev. Técnica',
        fechaVencimiento: trailer.rtExpirationDate,
        diasRestantes: daysUntil(trailer.rtExpirationDate),
      ),
      TrailerDocumentCheck(
        nombre: 'SOAP',
        fechaVencimiento: trailer.soapExpirationDate,
        diasRestantes: daysUntil(trailer.soapExpirationDate),
      ),
      TrailerDocumentCheck(
        nombre: 'Permiso Circ.',
        fechaVencimiento: trailer.permisoExpirationDate,
        diasRestantes: daysUntil(trailer.permisoExpirationDate),
      ),
    ];

    final configured = docs.where((d) => d.isConfigured).toList();
    final TrailerInspectionSeverity severity;
    final String statusLabel;

    if (configured.isEmpty) {
      severity = TrailerInspectionSeverity.sinConfigurar;
      statusLabel = 'Sin docs';
    } else if (configured.any((d) => d.isExpired)) {
      severity = TrailerInspectionSeverity.vencido;
      statusLabel = 'Docs vencidos';
    } else if (configured.any((d) => d.isCritical)) {
      severity = TrailerInspectionSeverity.critico;
      statusLabel = 'Crítico ≤7d';
    } else if (configured.any((d) => d.isExpiringSoon)) {
      severity = TrailerInspectionSeverity.proximo;
      statusLabel = 'Por vencer';
    } else {
      severity = TrailerInspectionSeverity.alDia;
      statusLabel = 'Al día';
    }

    // KM heredados desde viajes ya cargados en memoria (0 lecturas extra)
    final cleanPlate = TmsBackbone.normalizePlate(trailer.patente);
    double inheritedKm = 0.0;
    int coupledTrips = 0;
    DateTime? latestCoupledDate;

    if (cleanPlate.isNotEmpty && sessionTrips.isNotEmpty) {
      for (final trip in sessionTrips) {
        final tripTrailerPlate = TmsBackbone.normalizePlate(trip.patenteRemolque);
        if (tripTrailerPlate != cleanPlate) continue;
        if (trip.status == 'Cancelado' || trip.status == 'Borrador') continue;
        coupledTrips++;
        if (trip.totalKm != null && trip.totalKm! > 0) {
          inheritedKm += trip.totalKm!;
        }
        final tripRef = trip.endDate ?? trip.startDate;
        if (latestCoupledDate == null || tripRef.isAfter(latestCoupledDate)) {
          latestCoupledDate = tripRef;
        }
      }
    }

    final int? daysSinceLast = latestCoupledDate != null
        ? referenceNow.difference(latestCoupledDate).inDays.clamp(0, 99999)
        : null;

    return TrailerMaintenanceSnapshot(
      severity: severity,
      statusLabel: statusLabel,
      documents: docs,
      inheritedKmInSession: double.parse(inheritedKm.toStringAsFixed(1)),
      coupledTripsInSession: coupledTrips,
      daysSinceLastCoupledTrip: daysSinceLast,
    );
  }
}

