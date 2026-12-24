import '../../../auth/domain/models/company_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';

/// Excepción determinista lanzada cuando una operación supera el cupo
/// `maxCamiones` contratado por una empresa.
class FleetQuotaExceededException implements Exception {
  final String idEmpresa;
  final int activeCount;
  final int maxCamiones;
  final int requestedDelta;
  final String message;

  const FleetQuotaExceededException({
    required this.idEmpresa,
    required this.activeCount,
    required this.maxCamiones,
    required this.requestedDelta,
    required this.message,
  });

  @override
  String toString() => message;
}

/// Estado evaluado del cupo de unidades motorizadas activas de una empresa.
class FleetQuotaStatus {
  final int activeMotorizedCount;
  final int? maxCamiones;
  final int inactiveOrRetiredCount;
  final int semirremolquesCount;

  const FleetQuotaStatus({
    required this.activeMotorizedCount,
    required this.maxCamiones,
    required this.inactiveOrRetiredCount,
    required this.semirremolquesCount,
  });

  bool get hasLimit => maxCamiones != null;
  int? get remainingSlots =>
      maxCamiones == null ? null : (maxCamiones! - activeMotorizedCount).clamp(0, 1 << 30);
  bool get isAtLimit => maxCamiones != null && activeMotorizedCount >= maxCamiones!;
  bool get isOverLimit => maxCamiones != null && activeMotorizedCount > maxCamiones!;

  bool canAddMotorized({int count = 1}) {
    if (count <= 0) return true;
    if (maxCamiones == null) return true;
    return activeMotorizedCount + count <= maxCamiones!;
  }
}

/// Servicio puro y determinista de cupo de flota (`maxCamiones`).
///
/// Reutilizable tanto desde UI Flutter y repositorios como por futuros
/// agentes/sub-agentes IA vía API/MCP (principio API-First).
class FleetQuotaService {
  const FleetQuotaService._();

  static bool countsTowardMotorizedQuota(VehicleModel vehicle) {
    return vehicle.isUnidadMotorizadaActiva;
  }

  static bool mapCountsTowardMotorizedQuota(Map<String, dynamic> data) {
    final tipo = (data['tipoUnidad'] ?? 'tractocamion').toString().trim().toLowerCase();
    if (tipo == 'semirremolque') return false;

    final op = (data['estadoOperativo'] ?? 'disponible').toString().trim().toLowerCase();
    if (op == 'fuera_servicio' || op == 'inactivo' || op == 'baja') return false;

    final cicloRaw = data['estadoCicloVida'];
    if (cicloRaw != null) {
      final ciclo = cicloRaw.toString().trim().toUpperCase();
      if (ciclo.isNotEmpty && ciclo != 'ACTIVO') return false;
    }
    return true;
  }

  static FleetQuotaStatus evaluate({
    required CompanyModel? company,
    required Iterable<VehicleModel> vehicles,
  }) {
    var active = 0;
    var inactiveOrRetired = 0;
    var semirremolques = 0;

    for (final v in vehicles) {
      if (v.isSemirremolque) {
        semirremolques++;
      } else if (countsTowardMotorizedQuota(v)) {
        active++;
      } else {
        inactiveOrRetired++;
      }
    }

    return FleetQuotaStatus(
      activeMotorizedCount: active,
      maxCamiones: company?.maxCamiones,
      inactiveOrRetiredCount: inactiveOrRetired,
      semirremolquesCount: semirremolques,
    );
  }

  static void assertTransitionAllowed({
    required String idEmpresa,
    required int? maxCamiones,
    required int currentActiveCount,
    required int requestedDelta,
  }) {
    if (maxCamiones == null || requestedDelta <= 0) return;
    final nextCount = currentActiveCount + requestedDelta;
    if (nextCount > maxCamiones) {
      throw FleetQuotaExceededException(
        idEmpresa: idEmpresa,
        activeCount: currentActiveCount,
        maxCamiones: maxCamiones,
        requestedDelta: requestedDelta,
        message:
            'Cupo contratado alcanzado ($currentActiveCount/$maxCamiones camiones activos). '
            'Da de baja o marca fuera de servicio una unidad para liberar cupo, o solicita ampliar tu plan.',
      );
    }
  }
}

