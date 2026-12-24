import '../../../../core/utils/tms_backbone.dart';
import '../../../auth/domain/models/company_model.dart';
import '../../../auth/domain/models/invitation_model.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';

/// Tipo de recurso sujeto a cupo por tenant (Bloque 3B / 3C).
enum QuotaResourceType {
  motorized,
  semirremolque,
  driver,
  admin,
}

/// Excepción determinista lanzada cuando una empresa está en modo solo lectura
/// por suscripción `pendiente`, `suspendida` o vencida (`suscripcionVenceEn`).
class SubscriptionReadOnlyException implements Exception {
  final String idEmpresa;
  final String estadoSuscripcion;
  final DateTime? suscripcionVenceEn;
  final String message;

  const SubscriptionReadOnlyException({
    required this.idEmpresa,
    required this.estadoSuscripcion,
    this.suscripcionVenceEn,
    required this.message,
  });

  @override
  String toString() => message;
}

/// Excepción determinista lanzada cuando una operación supera el cupo
/// contratado por una empresa (`maxCamiones`, `maxSemirremolques` o `maxChoferes`).
class FleetQuotaExceededException implements Exception {
  final String idEmpresa;
  final int activeCount;
  final int maxCamiones;
  final int requestedDelta;
  final QuotaResourceType resourceType;
  final String message;

  const FleetQuotaExceededException({
    required this.idEmpresa,
    required this.activeCount,
    required this.maxCamiones,
    required this.requestedDelta,
    this.resourceType = QuotaResourceType.motorized,
    required this.message,
  });

  int get limit => maxCamiones;

  @override
  String toString() => message;
}

/// Estado evaluado de cupos de una empresa: motorizados, semirremolques y conductores.
class FleetQuotaStatus {
  final int activeMotorizedCount;
  final int? maxCamiones;
  final int inactiveOrRetiredCount;
  final int lockedQuotaInactiveCount;
  final int semirremolquesCount;
  final int activeSemirremolquesCount;
  final int? maxSemirremolques;
  final int activeDriversCount;
  final int pendingInvitationsCount;
  final int? maxChoferes;

  const FleetQuotaStatus({
    required this.activeMotorizedCount,
    required this.maxCamiones,
    required this.inactiveOrRetiredCount,
    this.lockedQuotaInactiveCount = 0,
    required this.semirremolquesCount,
    int? activeSemirremolquesCount,
    this.maxSemirremolques,
    this.activeDriversCount = 0,
    this.pendingInvitationsCount = 0,
    this.maxChoferes,
  }) : activeSemirremolquesCount = activeSemirremolquesCount ?? semirremolquesCount;

  /// Cupos motorizados efectivamente consumidos (activos + dados de baja con sello mensual vigente).
  int get occupiedMotorizedSlots => activeMotorizedCount + lockedQuotaInactiveCount;

  bool get hasLimit => maxCamiones != null;
  int? get remainingSlots =>
      maxCamiones == null ? null : (maxCamiones! - occupiedMotorizedSlots).clamp(0, 1 << 30);
  bool get isAtLimit => maxCamiones != null && occupiedMotorizedSlots >= maxCamiones!;
  bool get isOverLimit => maxCamiones != null && occupiedMotorizedSlots > maxCamiones!;

  bool get hasSemirremolqueLimit => maxSemirremolques != null;
  int? get remainingSemirremolqueSlots => maxSemirremolques == null
      ? null
      : (maxSemirremolques! - activeSemirremolquesCount).clamp(0, 1 << 30);
  bool get isSemirremolqueAtLimit =>
      maxSemirremolques != null && activeSemirremolquesCount >= maxSemirremolques!;

  bool get hasDriverLimit => maxChoferes != null;
  int get committedDriverSlots => activeDriversCount + pendingInvitationsCount;
  int? get remainingDriverSlots =>
      maxChoferes == null ? null : (maxChoferes! - activeDriversCount).clamp(0, 1 << 30);
  int? get remainingInviteSlots =>
      maxChoferes == null ? null : (maxChoferes! - committedDriverSlots).clamp(0, 1 << 30);
  bool get isDriverAtLimit => maxChoferes != null && activeDriversCount >= maxChoferes!;
  bool get isInviteAtLimit => maxChoferes != null && committedDriverSlots >= maxChoferes!;

  bool canAddMotorized({int count = 1}) {
    if (count <= 0) return true;
    if (maxCamiones == null) return true;
    return occupiedMotorizedSlots + count <= maxCamiones!;
  }

  bool canAddSemirremolque({int count = 1}) {
    if (count <= 0) return true;
    if (maxSemirremolques == null) return true;
    return activeSemirremolquesCount + count <= maxSemirremolques!;
  }

  bool canAddDriver({int count = 1, bool includePendingInvitations = false}) {
    if (count <= 0) return true;
    if (maxChoferes == null) return true;
    final current = includePendingInvitations ? committedDriverSlots : activeDriversCount;
    return current + count <= maxChoferes!;
  }
}

/// Servicio puro y determinista de cupos por tenant (`maxCamiones`, `maxSemirremolques`, `maxChoferes`).
///
/// Reutilizable tanto desde UI Flutter y repositorios como por futuros
/// agentes/sub-agentes IA vía API/MCP (Principio 8 API-First).
class FleetQuotaService {
  const FleetQuotaService._();

  static const int defaultSemirremolquesMultiplier = 3;

  static int? resolveEffectiveMaxSemirremolques({
    required int? maxCamiones,
    int? maxSemirremolquesOverride,
  }) {
    if (maxSemirremolquesOverride != null) {
      return maxSemirremolquesOverride < 0 ? 0 : maxSemirremolquesOverride;
    }
    if (maxCamiones == null) return null;
    final safe = maxCamiones < 0 ? 0 : maxCamiones;
    return safe * defaultSemirremolquesMultiplier;
  }

  static int? resolveEffectiveMaxChoferes({
    required int? maxCamiones,
    int? maxChoferesOverride,
  }) {
    if (maxChoferesOverride != null) {
      return maxChoferesOverride < 0 ? 0 : maxChoferesOverride;
    }
    if (maxCamiones == null) return null;
    final safe = maxCamiones < 0 ? 0 : maxCamiones;
    return (safe * 2) + 1;
  }

  static bool isSemirremolqueTipo(dynamic rawTipo) {
    final tipo = (rawTipo ?? 'tractocamion').toString().trim().toLowerCase();
    return tipo == 'semirremolque' || tipo == 'rampla' || tipo == 'remolque';
  }

  static bool _isOperationalActiveMap(Map<String, dynamic> data) {
    final op = (data['estadoOperativo'] ?? 'disponible').toString().trim().toLowerCase();
    if (op == 'fuera_servicio' || op == 'inactivo' || op == 'baja') return false;

    final cicloRaw = data['estadoCicloVida'];
    if (cicloRaw != null) {
      final ciclo = cicloRaw.toString().trim().toUpperCase();
      if (ciclo.isNotEmpty && ciclo != 'ACTIVO') return false;
    }
    return true;
  }

  /// Indica si un vehículo consume 1 cupo de `maxCamiones`.
  /// Incluye unidades motorizadas activas Y unidades motorizadas desactivadas cuyo sello mensual
  /// `cupoBloqueadoHasta` aún está vigente (`now < cupoBloqueadoHasta`).
  static bool countsTowardMotorizedQuota(VehicleModel vehicle, {DateTime? now}) {
    if (vehicle.isSemirremolque) return false;
    if (vehicle.isUnidadMotorizadaActiva) return true;
    return vehicle.hasMonthlyQuotaLock(now);
  }

  static bool mapCountsTowardMotorizedQuota(
    Map<String, dynamic> data, {
    DateTime? now,
    bool includeMonthlyLock = true,
  }) {
    if (isSemirremolqueTipo(data['tipoUnidad'])) return false;
    if (_isOperationalActiveMap(data)) return true;
    if (!includeMonthlyLock) return false;
    final lockUntil = TmsBackbone.parseNullableDate(data['cupoBloqueadoHasta']);
    if (lockUntil == null) return false;
    return (now ?? DateTime.now()).isBefore(lockUntil);
  }

  static bool countsTowardSemirremolqueQuota(VehicleModel vehicle) {
    return vehicle.isSemirremolqueActivo;
  }

  static bool mapCountsTowardSemirremolqueQuota(Map<String, dynamic> data) {
    if (!isSemirremolqueTipo(data['tipoUnidad'])) return false;
    return _isOperationalActiveMap(data);
  }

  static FleetQuotaStatus evaluate({
    required CompanyModel? company,
    required Iterable<VehicleModel> vehicles,
    Iterable<UserModel> drivers = const <UserModel>[],
    Iterable<InvitationModel> invitations = const <InvitationModel>[],
    DateTime? now,
  }) {
    final refNow = now ?? DateTime.now();
    var activeMotorized = 0;
    var inactiveOrRetired = 0;
    var lockedQuotaInactive = 0;
    var totalSemirremolques = 0;
    var activeSemirremolques = 0;

    for (final v in vehicles) {
      if (v.isSemirremolque) {
        totalSemirremolques++;
        if (v.isSemirremolqueActivo) {
          activeSemirremolques++;
        }
      } else if (v.isUnidadMotorizadaActiva) {
        activeMotorized++;
      } else {
        inactiveOrRetired++;
        if (v.hasMonthlyQuotaLock(refNow)) {
          lockedQuotaInactive++;
        }
      }
    }

    final activeDrivers = drivers
        .where((u) => u.rol.trim().toUpperCase() == 'CHOFER' && u.isActiveAccount)
        .length;
    final pendingInvites =
        invitations.where((inv) => inv.isValidForRedemption(refNow)).length;

    return FleetQuotaStatus(
      activeMotorizedCount: activeMotorized,
      maxCamiones: company?.maxCamiones,
      inactiveOrRetiredCount: inactiveOrRetired,
      lockedQuotaInactiveCount: lockedQuotaInactive,
      semirremolquesCount: totalSemirremolques,
      activeSemirremolquesCount: activeSemirremolques,
      maxSemirremolques: company?.effectiveMaxSemirremolques,
      activeDriversCount: activeDrivers,
      pendingInvitationsCount: pendingInvites,
      maxChoferes: company?.effectiveMaxChoferes,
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
        resourceType: QuotaResourceType.motorized,
        message:
            'Cupo contratado alcanzado ($currentActiveCount/$maxCamiones vehículos motorizados activos). '
            'Da de baja una unidad sin bloqueo mensual vigente o solicita ampliar tu plan.',
      );
    }
  }

  static void assertSemirremolqueTransitionAllowed({
    required String idEmpresa,
    required int? maxSemirremolques,
    required int currentActiveCount,
    required int requestedDelta,
  }) {
    if (maxSemirremolques == null || requestedDelta <= 0) return;
    final nextCount = currentActiveCount + requestedDelta;
    if (nextCount > maxSemirremolques) {
      throw FleetQuotaExceededException(
        idEmpresa: idEmpresa,
        activeCount: currentActiveCount,
        maxCamiones: maxSemirremolques,
        requestedDelta: requestedDelta,
        resourceType: QuotaResourceType.semirremolque,
        message:
            'Tope de semirremolques alcanzado ($currentActiveCount/$maxSemirremolques semirremolques activos). '
            'Marca una rampla como Fuera de Servicio o solicita a SUPER_ADMIN ampliar maxSemirremolques.',
      );
    }
  }

  static int resolveEffectiveMaxAdmins({int? maxAdminsOverride}) {
    if (maxAdminsOverride != null) {
      return maxAdminsOverride < 1 ? 1 : maxAdminsOverride;
    }
    return CompanyModel.defaultMaxAdmins;
  }

  /// Valida que la empresa posea suscripción vigente y activa para operaciones de escritura.
  /// `SUPER_ADMIN` omite esta restricción para tareas de gobernanza y soporte.
  static void assertSubscriptionWritable(
    CompanyModel? company, {
    DateTime? now,
    bool isSuperAdmin = false,
  }) {
    if (isSuperAdmin || company == null) return;
    final refNow = now ?? DateTime.now();
    if (company.isSubscriptionWritable(refNow)) return;

    final state = company.effectiveEstadoSuscripcion;
    final vencida = company.suscripcionVenceEn != null &&
        refNow.isAfter(company.suscripcionVenceEn!);
    final motivo = !company.activo
        ? 'la cuenta de la empresa se encuentra desactivada'
        : state == CompanyModel.suscripcionSuspendida
            ? 'la suscripción se encuentra suspendida'
            : state == CompanyModel.suscripcionPendiente
                ? 'la suscripción se encuentra pendiente de activación'
                : vencida
                    ? 'la suscripción venció el ${company.suscripcionVenceEn!.toIso8601String().substring(0, 10)}'
                    : 'la suscripción no permite escrituras';

    throw SubscriptionReadOnlyException(
      idEmpresa: company.id,
      estadoSuscripcion: state,
      suscripcionVenceEn: company.suscripcionVenceEn,
      message:
          'Modo solo lectura activo: $motivo. Puedes consultar historial y descargas, '
          'pero las creaciones y ediciones operativas están bloqueadas hasta regularizar el plan.',
    );
  }

  static void assertAdminTransitionAllowed({
    required String idEmpresa,
    required int maxAdmins,
    required int currentCount,
    required int requestedDelta,
  }) {
    if (requestedDelta <= 0) return;
    final safeMax = maxAdmins < 1 ? 1 : maxAdmins;
    final nextCount = currentCount + requestedDelta;
    if (nextCount > safeMax) {
      throw FleetQuotaExceededException(
        idEmpresa: idEmpresa,
        activeCount: currentCount,
        maxCamiones: safeMax,
        requestedDelta: requestedDelta,
        resourceType: QuotaResourceType.admin,
        message:
            'Tope de administradores alcanzado ($currentCount/$safeMax cuentas ADMIN). '
            'Solicita a SUPER_ADMIN ampliar maxAdmins si necesitas cuentas administrativas adicionales.',
      );
    }
  }

  static void assertDriverTransitionAllowed({
    required String idEmpresa,
    required int? maxChoferes,
    required int currentCount,
    required int requestedDelta,
    bool includesPendingInvitations = false,
  }) {
    if (maxChoferes == null || requestedDelta <= 0) return;
    final nextCount = currentCount + requestedDelta;
    if (nextCount > maxChoferes) {
      final scope = includesPendingInvitations
          ? 'conductores activos + invitaciones vigentes'
          : 'conductores activos';
      throw FleetQuotaExceededException(
        idEmpresa: idEmpresa,
        activeCount: currentCount,
        maxCamiones: maxChoferes,
        requestedDelta: requestedDelta,
        resourceType: QuotaResourceType.driver,
        message:
            'Tope de conductores alcanzado ($currentCount/$maxChoferes $scope). '
            'Revoca invitaciones pendientes, desactiva conductores inactivos o solicita ampliar tu plan.',
      );
    }
  }
}
