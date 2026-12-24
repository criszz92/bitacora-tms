import '../../../../core/utils/tms_backbone.dart';
import '../../../auth/domain/models/company_model.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/shift_model.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../models/ziyu_models.dart';
import 'modogps_service.dart';

/// Códigos canónicos de candados antifraude (Bloque 3B).
class AntiFraudCode {
  static const String trailerAsMotorized = 'TRAILER_AS_MOTORIZED';
  static const String trailerExpenseBlocked = 'TRAILER_EXPENSE_BLOCKED';
  static const String unregisteredVehicle = 'UNREGISTERED_VEHICLE';
  static const String inactiveVehicle = 'INACTIVE_VEHICLE';
  static const String activeShiftConflict = 'VEHICLE_ACTIVE_SHIFT_CONFLICT';
  static const String activeTripConflict = 'VEHICLE_ACTIVE_TRIP_CONFLICT';
  static const String vehicleHasHistory = 'VEHICLE_HAS_HISTORY';
  static const String vehicleIdentityLocked = 'VEHICLE_IDENTITY_LOCKED';
  static const String invalidPlateFormat = 'INVALID_PLATE_FORMAT';
  static const String duplicatePlate = 'DUPLICATE_PLATE';
  static const String scheduleOverlap = 'VEHICLE_SCHEDULE_OVERLAP';
}

/// Códigos canónicos de alertas silenciosas en colección dedicada `antifraud_signals/{docId}`.
class AntiFraudSignalType {
  static const String collectionName = 'antifraud_signals';
  static const String auditAction = 'ANTI_FRAUD_SIGNAL';
  static const String modoGpsMovingOverQuota = 'MODOGPS_MOVING_OVER_QUOTA';
  static const String excessiveDailyKm = 'EXCESSIVE_DAILY_KM';
  static const String repeatedUnregisteredPlates = 'REPEATED_UNREGISTERED_PLATES';
  static const String frequentQuarterlyDeactivations = 'FREQUENT_QUARTERLY_DEACTIVATIONS';
}

/// Excepción determinista de dominio lanzada al infringir cualquiera de los 7 candados antifraude.
class AntiFraudViolationException implements Exception {
  final String code;
  final String message;
  final Map<String, dynamic> details;

  const AntiFraudViolationException({
    required this.code,
    required this.message,
    this.details = const {},
  });

  @override
  String toString() => message;
}

/// Resultado de validación y normalización de patente (Candado 6).
class PlateValidationResult {
  final bool isValid;
  final String normalizedPlate;
  final String? errorMessage;

  const PlateValidationResult({
    required this.isValid,
    required this.normalizedPlate,
    this.errorMessage,
  });
}

/// Resultado de filtrado de unidades ModoGPS contra `vehiculos` motorizados activos.
class ModoGpsFleetFilterResult {
  final List<GpsUnit> authorizedUnits;
  final List<GpsUnit> blockedUnits;
  final int totalMovingRawUnits;
  final int? maxCamiones;
  final bool triggersOverQuotaSignal;

  const ModoGpsFleetFilterResult({
    required this.authorizedUnits,
    required this.blockedUnits,
    required this.totalMovingRawUnits,
    required this.maxCamiones,
    required this.triggersOverQuotaSignal,
  });
}

/// Resultado de filtro antifraude para registros Ziyu / Proformas (Candado 3).
class ZiyuVehicleFilterResult {
  final List<ZiyuRecord> allowedRecords;
  final List<ZiyuRecord> rejectedRecords;
  final List<String> unregisteredPlates;

  const ZiyuVehicleFilterResult({
    required this.allowedRecords,
    required this.rejectedRecords,
    required this.unregisteredPlates,
  });

  bool get hasRejections => rejectedRecords.isNotEmpty;
}

/// Evento estructurado listo para escribirse en `antifraud_signals/{docId}` sin bloquear al usuario honesto.
class AntiFraudSignalEvent {
  final String signalType;
  final String severity; // 'MEDIUM' | 'HIGH' | 'CRITICAL'
  final String coleccion;
  final String documentoId;
  final Map<String, dynamic> detalles;

  const AntiFraudSignalEvent({
    required this.signalType,
    required this.severity,
    required this.coleccion,
    required this.documentoId,
    required this.detalles,
  });

  Map<String, dynamic> toAuditDetails() => {
        'signalType': signalType,
        'severity': severity,
        ...detalles,
      };

  /// Construye el documento canónico para la colección privada `antifraud_signals/{docId}`
  /// (visible exclusivamente por `SUPER_ADMIN`).
  Map<String, dynamic> toSignalDocument({
    required String id,
    required String idEmpresa,
    required String actorUid,
    String? actorNombre,
    Object? createdAtValue,
  }) =>
      {
        'id': id,
        'idEmpresa': idEmpresa,
        'accion': AntiFraudSignalType.auditAction,
        'signalType': signalType,
        'severity': severity,
        'coleccion': coleccion,
        'documentoId': documentoId,
        'actorUid': actorUid,
        if (actorNombre != null && actorNombre.trim().isNotEmpty)
          'actorNombre': actorNombre.trim(),
        'detalles': toAuditDetails(),
        'createdAt': createdAtValue ?? DateTime.now().toIso8601String(),
      };
}

/// Motor puro, determinista y desacoplado de la UI para el Blindaje Antifraude Operativo
/// y Comercial de HEIRLOG TMS (Bloque 3B — Principio 8 API-First).
class AntiFraudGuardService {
  const AntiFraudGuardService._();

  /// Umbral de alerta silenciosa por kilometraje diario anómalo en 24 h.
  static const double maxDailyKmSignalThreshold = 1300.0;

  /// Ventana de duración predeterminada para viajes sin `endDate` explícito (3 horas).
  static const Duration defaultDispatchWindow = Duration(hours: 3);

  /// Ventana de inmutabilidad de identidad (`patente` / `tipoUnidad`) tras creación.
  static const Duration identityLockGracePeriod = Duration(hours: 24);

  static final RegExp _nonAlnumRegex = RegExp(r'[^A-Z0-9]');
  static final RegExp _chileanPlateRegex = RegExp(r'^(?=.*[A-Z])(?=.*\d)[A-Z0-9]{6}$');
  static final RegExp _foreignPlateRegex = RegExp(r'^[A-Z0-9]{4,12}$');

  // ─── CANDADO 6: Normalización y formato estricto de patente ─────────────────

  /// Normaliza una patente a mayúsculas sin guiones, espacios ni símbolos.
  static String normalizePlate(String? raw) {
    if (raw == null) return '';
    return raw.trim().toUpperCase().replaceAll(_nonAlnumRegex, '');
  }

  /// Genera el ID determinístico por tenant (`${idEmpresa}_${PATENTE_NORMALIZADA}`).
  static String buildTenantVehicleDocId(String idEmpresa, String rawPlate) {
    final safeEmp = idEmpresa.trim();
    final plate = normalizePlate(rawPlate);
    return '${safeEmp}_$plate';
  }

  /// Valida formato chileno estándar (6 caracteres alfanuméricos con al menos 1 letra y 1 dígito)
  /// o formato extranjero controlado (4..12 alfanuméricos) solo si [patenteExtranjera] es `true`.
  static PlateValidationResult validatePlate(
    String? raw, {
    bool patenteExtranjera = false,
  }) {
    final normalized = normalizePlate(raw);
    if (normalized.isEmpty) {
      return const PlateValidationResult(
        isValid: false,
        normalizedPlate: '',
        errorMessage: 'La patente es obligatoria.',
      );
    }

    if (patenteExtranjera) {
      if (!_foreignPlateRegex.hasMatch(normalized)) {
        return PlateValidationResult(
          isValid: false,
          normalizedPlate: normalized,
          errorMessage:
              'Patente extranjera inválida ("$normalized"): usa entre 4 y 12 caracteres alfanuméricos.',
        );
      }
      return PlateValidationResult(isValid: true, normalizedPlate: normalized);
    }

    if (!_chileanPlateRegex.hasMatch(normalized)) {
      return PlateValidationResult(
        isValid: false,
        normalizedPlate: normalized,
        errorMessage:
            'Patente chilena inválida ("$normalized"): debe tener exactamente 6 caracteres alfanuméricos '
            '(ej. ABCD12 o AA1234). Marca "Patente extranjera" solo si corresponde a una unidad internacional.',
      );
    }

    return PlateValidationResult(isValid: true, normalizedPlate: normalized);
  }

  /// Lanza [AntiFraudViolationException] si la patente no cumple formato o duplica otra del mismo tenant.
  static String assertValidUniquePlate({
    required String? rawPlate,
    required Iterable<VehicleModel> existingTenantVehicles,
    bool patenteExtranjera = false,
    String? excludeVehicleId,
  }) {
    final validation = validatePlate(rawPlate, patenteExtranjera: patenteExtranjera);
    if (!validation.isValid) {
      throw AntiFraudViolationException(
        code: AntiFraudCode.invalidPlateFormat,
        message: validation.errorMessage!,
        details: {
          'rawPlate': rawPlate ?? '',
          'normalizedPlate': validation.normalizedPlate,
          'patenteExtranjera': patenteExtranjera,
        },
      );
    }

    for (final existing in existingTenantVehicles) {
      if (excludeVehicleId != null && existing.id == excludeVehicleId) continue;
      if (normalizePlate(existing.patente) == validation.normalizedPlate) {
        throw AntiFraudViolationException(
          code: AntiFraudCode.duplicatePlate,
          message:
              'Ya existe una unidad registrada con la patente ${validation.normalizedPlate} en esta empresa.',
          details: {
            'plate': validation.normalizedPlate,
            'existingVehicleId': existing.id,
          },
        );
      }
    }

    return validation.normalizedPlate;
  }

  // ─── CANDADOS 1 Y 3: Unidad motorizada registrada y activa (cero ramplas motrices ni fantasmas) ───

  /// Resuelve una patente o docId contra la flota del tenant y exige que exista como
  /// unidad motorizada activa (`!isSemirremolque && isUnidadMotorizadaActiva`).
  static VehicleModel assertRegisteredActiveMotorized({
    required String? plateOrId,
    required Iterable<VehicleModel> tenantVehicles,
    required String contextLabel,
  }) {
    final raw = (plateOrId ?? '').trim();
    if (raw.isEmpty) {
      throw AntiFraudViolationException(
        code: AntiFraudCode.unregisteredVehicle,
        message:
            'Debe asignar una unidad motorizada registrada y activa en la flota del tenant ($contextLabel).',
        details: {'context': contextLabel},
      );
    }

    final vehicle = TmsBackbone.findVehicle(raw, tenantVehicles.toList());
    return assertActiveMotorizedVehicle(
      vehicle: vehicle,
      rawPlateOrId: raw,
      contextLabel: contextLabel,
    );
  }

  static VehicleModel assertActiveMotorizedVehicle({
    required VehicleModel? vehicle,
    required String rawPlateOrId,
    required String contextLabel,
  }) {
    if (vehicle == null) {
      throw AntiFraudViolationException(
        code: AntiFraudCode.unregisteredVehicle,
        message:
            'Patente "$rawPlateOrId" no registrada en la flota del tenant ($contextLabel). '
            'Regístrala primero como vehículo motorizado activo.',
        details: {'plateOrId': rawPlateOrId, 'context': contextLabel},
      );
    }
    if (vehicle.isSemirremolque) {
      throw AntiFraudViolationException(
        code: AntiFraudCode.trailerAsMotorized,
        message:
            'La unidad "${vehicle.patente}" es un semirremolque/rampla y jamás puede operar '
            'como unidad motriz ($contextLabel).',
        details: {
          'vehicleId': vehicle.id,
          'patente': vehicle.patente,
          'tipoUnidad': vehicle.tipoUnidad,
          'context': contextLabel,
        },
      );
    }
    if (!vehicle.isUnidadMotorizadaActiva) {
      throw AntiFraudViolationException(
        code: AntiFraudCode.inactiveVehicle,
        message:
            'La unidad "${vehicle.patente}" no está activa (estado: ${vehicle.estadoOperativo}) '
            'y no puede operar en $contextLabel.',
        details: {
          'vehicleId': vehicle.id,
          'patente': vehicle.patente,
          'estadoOperativo': vehicle.estadoOperativo,
          'estadoCicloVida': vehicle.estadoCicloVida,
          'context': contextLabel,
        },
      );
    }
    return vehicle;
  }

  /// Candado 1 en gastos: una rampla jamás puede cargar combustible de tracción (`CAMION`),
  /// combustible sin equipo auxiliar declarado ni gastos propios de ruta (peajes, estacionamiento, viáticos).
  static void assertExpenseAllowedForVehicle({
    required ExpenseModel expense,
    required VehicleModel? vehicle,
  }) {
    final typeLower = expense.type.trim().toLowerCase();
    final isFuel = typeLower == 'combustible';
    final isRouteExpense = typeLower == 'peaje' ||
        typeLower.contains('peaje') ||
        typeLower.contains('viatico') ||
        typeLower.contains('viático') ||
        typeLower.contains('estacionamiento') ||
        typeLower.contains('bencina') ||
        typeLower.contains('adblue');

    final rawVehicleKey = (expense.vehicleId ?? '').trim();

    if (vehicle == null) {
      if (rawVehicleKey.isNotEmpty && (isFuel || isRouteExpense)) {
        throw AntiFraudViolationException(
          code: AntiFraudCode.unregisteredVehicle,
          message:
              'No se puede registrar "$typeLower" para la unidad "$rawVehicleKey": '
              'patente no registrada en la flota del tenant.',
          details: {'vehicleId': rawVehicleKey, 'expenseType': expense.type},
        );
      }
      return;
    }

    if (vehicle.isSemirremolque) {
      if (isRouteExpense) {
        throw AntiFraudViolationException(
          code: AntiFraudCode.trailerExpenseBlocked,
          message:
              'Un semirremolque (${vehicle.patente}) no puede registrar gastos de ruta propios (${expense.type}). '
              'Asocia el gasto a la unidad motorizada.',
          details: {
            'vehicleId': vehicle.id,
            'patente': vehicle.patente,
            'expenseType': expense.type,
          },
        );
      }
      if (isFuel) {
        final destino = (expense.destinoCombustible ?? '').trim().toUpperCase();
        final isValidAuxFuel = destino == 'AUXILIAR' && vehicle.tieneEquipoAuxiliar;
        if (!isValidAuxFuel) {
          throw AntiFraudViolationException(
            code: AntiFraudCode.trailerExpenseBlocked,
            message:
                'El semirremolque ${vehicle.patente} no puede cargar combustible propio de tracción '
                '(solo se admite combustible AUXILIAR si declara equipo de frío/Genset).',
            details: {
              'vehicleId': vehicle.id,
              'patente': vehicle.patente,
              'destinoCombustible': destino,
              'tieneEquipoAuxiliar': vehicle.tieneEquipoAuxiliar,
            },
          );
        }
      }
    }
  }

  // ─── CANDADO 2: Exclusividad física 1 a 1 (máx. 1 jornada activa y 1 viaje En Ruta) ───

  static void assertNoActiveShiftConflict({
    required VehicleModel vehicle,
    required Iterable<ShiftModel> activeShifts,
    String? excludingShiftId,
  }) {
    final targetPlate = normalizePlate(vehicle.patente);
    for (final s in activeShifts) {
      if (excludingShiftId != null && s.id == excludingShiftId) continue;
      if (s.status.trim().toLowerCase() != 'activa') continue;
      if (normalizePlate(s.patenteCamion) == targetPlate) {
        throw AntiFraudViolationException(
          code: AntiFraudCode.activeShiftConflict,
          message:
              'La unidad ${vehicle.patente} ya tiene una jornada activa (${s.id}). '
              'Debe cerrarse la jornada en curso antes de abrir un nuevo turno.',
          details: {
            'patente': vehicle.patente,
            'conflictingShiftId': s.id,
            'conflictingDriverId': s.idChofer,
          },
        );
      }
    }
  }

  static void assertNoActiveTripConflict({
    required VehicleModel vehicle,
    required Iterable<TripModel> activeTrips,
    String? excludingTripId,
  }) {
    final targetPlate = normalizePlate(vehicle.patente);
    for (final t in activeTrips) {
      if (excludingTripId != null && t.id == excludingTripId) continue;
      final st = t.status.trim().toLowerCase();
      if (st != 'en ruta' && st != 'en tránsito' && st != 'en transito') continue;
      if (TmsBackbone.matchesVehicle(t.vehicleId, vehicle) ||
          normalizePlate(t.vehicleId) == targetPlate) {
        throw AntiFraudViolationException(
          code: AntiFraudCode.activeTripConflict,
          message:
              'La unidad ${vehicle.patente} ya tiene un viaje En Ruta activo (${t.id}). '
              'Cierra o anula el viaje en curso antes de activar otro servicio.',
          details: {
            'patente': vehicle.patente,
            'conflictingTripId': t.id,
            'conflictingDriverId': t.idChofer,
          },
        );
      }
    }
  }

  // ─── CANDADO 4: Bloqueo mensual de cupo ("cambio de camiseta") y borrado con historial ───

  /// Retorna el 1° del mes calendario siguiente a las 00:00:00 UTC (sello `cupoBloqueadoHasta`).
  static DateTime computeMonthlyQuotaLockUntil(DateTime activityDate) {
    final utc = activityDate.toUtc();
    return DateTime.utc(utc.year, utc.month + 1, 1);
  }

  /// Formato `"YYYY-MM"` del último mes con operación registrada.
  static String formatOperatedMonth(DateTime activityDate) {
    final y = activityDate.year.toString().padLeft(4, '0');
    final m = activityDate.month.toString().padLeft(2, '0');
    return '$y-$m';
  }

  /// Calcula el sello más restrictivo (`max(existingLock, nextMonthFirstDay)`).
  static DateTime mergeMonthlyQuotaLock(DateTime? existingLock, DateTime activityDate) {
    final nextLock = computeMonthlyQuotaLockUntil(activityDate);
    if (existingLock != null && existingLock.isAfter(nextLock)) {
      return existingLock;
    }
    return nextLock;
  }

  /// Evalúa si desactivar (`fuera_servicio` / `baja`) puede liberar cupo `camionesActivosCount`.
  static bool canReleaseQuotaOnDeactivation({
    required VehicleModel vehicle,
    DateTime? now,
    bool isSuperAdmin = false,
  }) {
    if (isSuperAdmin) return true;
    if (vehicle.isSemirremolque) return true;
    if (vehicle.cupoBloqueadoHasta == null) return true;
    return !(now ?? DateTime.now()).isBefore(vehicle.cupoBloqueadoHasta!);
  }

  /// Impide a `ADMIN` eliminar físicamente vehículos que ya poseen historial operativo.
  static void assertCanDeleteVehicle({
    required VehicleModel vehicle,
    required bool hasOperationalRecords,
    bool isSuperAdmin = false,
  }) {
    if (isSuperAdmin) return;
    if (vehicle.tieneHistorialOperativo || hasOperationalRecords) {
      throw AntiFraudViolationException(
        code: AntiFraudCode.vehicleHasHistory,
        message:
            'No puedes eliminar el vehículo ${vehicle.patente} porque registra historial operativo '
            '(viajes, jornadas o gastos). Márcalo como Fuera de Servicio o solicita baja a soporte.',
        details: {
          'vehicleId': vehicle.id,
          'patente': vehicle.patente,
          'tieneHistorialOperativo': vehicle.tieneHistorialOperativo,
        },
      );
    }
  }

  // ─── CANDADO 5: Identidad inmutable tras historial o 24 h ───────────────────

  static void assertIdentityMutationAllowed({
    required VehicleModel before,
    required VehicleModel after,
    DateTime? now,
    bool isSuperAdmin = false,
  }) {
    if (isSuperAdmin) return;
    final plateChanged = normalizePlate(before.patente) != normalizePlate(after.patente);
    final typeChanged =
        before.tipoUnidad.trim().toLowerCase() != after.tipoUnidad.trim().toLowerCase() ||
            before.isSemirremolque != after.isSemirremolque;
    if (!plateChanged && !typeChanged) return;

    if (before.isIdentityLockedForAdmin(now)) {
      final reason = before.tieneHistorialOperativo
          ? 'ya posee historial operativo'
          : 'superó la ventana inicial de 24 horas desde su creación';
      throw AntiFraudViolationException(
        code: AntiFraudCode.vehicleIdentityLocked,
        message:
            'La patente y el tipo de unidad de ${before.patente} están bloqueados porque $reason. '
            'Solo SUPER_ADMIN puede corregir errores de tipeo.',
        details: {
          'vehicleId': before.id,
          'beforePlate': before.patente,
          'afterPlate': after.patente,
          'beforeTipoUnidad': before.tipoUnidad,
          'afterTipoUnidad': after.tipoUnidad,
        },
      );
    }
  }

  // ─── CANDADO 7: No-solapamiento horario en Despacho Web ─────────────────────

  static ({DateTime start, DateTime end}) resolveTripTimeWindow(
    TripModel trip, {
    Duration defaultWindow = defaultDispatchWindow,
  }) {
    final start = trip.fechaProgramada ?? trip.startDate;
    final rawEnd = trip.endDate;
    final end = (rawEnd != null && rawEnd.isAfter(start))
        ? rawEnd
        : start.add(defaultWindow);
    return (start: start, end: end);
  }

  static TripModel? findMotorizedScheduleOverlap({
    required TripModel candidate,
    required Iterable<TripModel> existingTrips,
    Duration defaultWindow = defaultDispatchWindow,
  }) {
    final candidateStatus = candidate.status.trim().toLowerCase();
    if (candidateStatus == 'borrador' || candidateStatus == 'cancelado') {
      return null;
    }
    final candPlate = normalizePlate(candidate.vehicleId);
    if (candPlate.isEmpty) return null;

    final candWin = resolveTripTimeWindow(candidate, defaultWindow: defaultWindow);

    for (final other in existingTrips) {
      if (other.id == candidate.id) continue;
      final st = other.status.trim().toLowerCase();
      if (st == 'borrador' || st == 'cancelado') continue;
      if (normalizePlate(other.vehicleId) != candPlate) continue;

      final otherWin = resolveTripTimeWindow(other, defaultWindow: defaultWindow);
      // Intervalos semiabiertos [start, end): turnos consecutivos exactos NO solapan
      if (candWin.start.isBefore(otherWin.end) && otherWin.start.isBefore(candWin.end)) {
        return other;
      }
    }
    return null;
  }

  static void assertNoMotorizedScheduleOverlap({
    required TripModel candidate,
    required Iterable<TripModel> existingTrips,
    Duration defaultWindow = defaultDispatchWindow,
  }) {
    final conflict = findMotorizedScheduleOverlap(
      candidate: candidate,
      existingTrips: existingTrips,
      defaultWindow: defaultWindow,
    );
    if (conflict != null) {
      throw AntiFraudViolationException(
        code: AntiFraudCode.scheduleOverlap,
        message:
            'Conflicto horario en unidad ${normalizePlate(candidate.vehicleId)}: '
            'se superpone con el servicio ${conflict.id} (${conflict.origin} → ${conflict.destination}). '
            'Ajusta la ventana horaria o asigna otra unidad.',
        details: {
          'plate': normalizePlate(candidate.vehicleId),
          'candidateTripId': candidate.id,
          'conflictingTripId': conflict.id,
        },
      );
    }
  }

  // ─── CANDADO 3 (Ziyu / Proformas): Filtro de patentes registradas ───────────

  static ZiyuVehicleFilterResult filterZiyuRecordsForRegisteredMotorized({
    required List<ZiyuRecord> records,
    required List<VehicleModel> vehicles,
  }) {
    final activePlates = vehicles
        .where((v) => v.isUnidadMotorizadaActiva)
        .map((v) => normalizePlate(v.patente))
        .where((p) => p.isNotEmpty)
        .toSet();

    final allowed = <ZiyuRecord>[];
    final rejected = <ZiyuRecord>[];
    final unregisteredPlates = <String>{};

    for (final rec in records) {
      final plateNorm = normalizePlate(rec.vehiclePlate);
      if (plateNorm.isNotEmpty && !activePlates.contains(plateNorm)) {
        rejected.add(rec);
        unregisteredPlates.add(plateNorm);
      } else {
        allowed.add(rec);
      }
    }

    return ZiyuVehicleFilterResult(
      allowedRecords: allowed,
      rejectedRecords: rejected,
      unregisteredPlates: unregisteredPlates.toList()..sort(),
    );
  }

  // ─── SECCIÓN 3: Filtro ModoGPS + 4 Señales Silenciosas (`ANTI_FRAUD_SIGNAL`) ───

  /// Filtra estrictamente las unidades de ModoGPS para mostrar SOLO patentes registradas
  /// como motorizadas activas en `vehiculos` del tenant, y evalúa señal (a).
  static ModoGpsFleetFilterResult filterModoGpsUnits({
    required List<GpsUnit> rawUnits,
    required List<VehicleModel> tenantVehicles,
    CompanyModel? company,
  }) {
    final activePlates = tenantVehicles
        .where((v) => v.isUnidadMotorizadaActiva)
        .map((v) => normalizePlate(v.patente))
        .where((p) => p.isNotEmpty)
        .toSet();

    final authorized = <GpsUnit>[];
    final blocked = <GpsUnit>[];
    final movingRawPlates = <String>{};

    for (final unit in rawUnits) {
      final normPlate = normalizePlate(unit.plate);
      if (unit.isMoving || unit.speed > 2.0) {
        movingRawPlates.add(normPlate.isNotEmpty ? normPlate : unit.id);
      }
      if (normPlate.isNotEmpty && activePlates.contains(normPlate)) {
        authorized.add(unit);
      } else {
        blocked.add(unit);
      }
    }

    final maxCap = company?.maxCamiones;
    final triggersSignal = maxCap != null && movingRawPlates.length > maxCap;

    return ModoGpsFleetFilterResult(
      authorizedUnits: authorized,
      blockedUnits: blocked,
      totalMovingRawUnits: movingRawPlates.length,
      maxCamiones: maxCap,
      triggersOverQuotaSignal: triggersSignal,
    );
  }

  /// Señal (a): ModoGPS reporta más patentes en movimiento que `maxCamiones`.
  static AntiFraudSignalEvent? evaluateModoGpsOverQuotaSignal({
    required String idEmpresa,
    required ModoGpsFleetFilterResult filterResult,
  }) {
    if (!filterResult.triggersOverQuotaSignal || filterResult.maxCamiones == null) {
      return null;
    }
    return AntiFraudSignalEvent(
      signalType: AntiFraudSignalType.modoGpsMovingOverQuota,
      severity: 'HIGH',
      coleccion: 'empresas',
      documentoId: idEmpresa,
      detalles: {
        'movingRawUnits': filterResult.totalMovingRawUnits,
        'maxCamiones': filterResult.maxCamiones,
        'authorizedShown': filterResult.authorizedUnits.length,
        'blockedUnregistered': filterResult.blockedUnits.length,
      },
    );
  }

  /// Señal (b): Una patente acumula > 1.300 km en una ventana de 24 horas.
  static AntiFraudSignalEvent? evaluateExcessiveDailyKmSignal({
    required String plate,
    required double candidateKm,
    required DateTime referenceTime,
    required Iterable<TripModel> recentTenantTrips,
    String? candidateTripId,
    double thresholdKm = maxDailyKmSignalThreshold,
  }) {
    final normPlate = normalizePlate(plate);
    if (normPlate.isEmpty || !candidateKm.isFinite || candidateKm <= 0) {
      return null;
    }
    final windowStart = referenceTime.subtract(const Duration(hours: 24));
    double totalKm24h = candidateKm;
    int tripCount = 1;

    for (final t in recentTenantTrips) {
      if (candidateTripId != null && t.id == candidateTripId) continue;
      final st = t.status.trim().toLowerCase();
      if (st == 'cancelado' || st == 'borrador') continue;
      if (normalizePlate(t.vehicleId) != normPlate) continue;
      final refDt = t.endDate ?? t.startDate;
      if (refDt.isBefore(windowStart) || refDt.isAfter(referenceTime.add(const Duration(minutes: 5)))) {
        continue;
      }
      final km = t.totalKm ?? 0.0;
      if (km.isFinite && km > 0) {
        totalKm24h += km;
        tripCount++;
      }
    }

    if (totalKm24h <= thresholdKm) return null;

    return AntiFraudSignalEvent(
      signalType: AntiFraudSignalType.excessiveDailyKm,
      severity: 'HIGH',
      coleccion: 'viajes',
      documentoId: candidateTripId ?? normPlate,
      detalles: {
        'patente': normPlate,
        'totalKm24h': double.parse(totalKm24h.toStringAsFixed(1)),
        'thresholdKm': thresholdKm,
        'tripsIn24h': tripCount,
      },
    );
  }

  /// Señal (c): Rechazos repetidos de patentes no registradas en Ziyu / Proformas / CSV.
  static AntiFraudSignalEvent? evaluateRepeatedUnregisteredPlatesSignal({
    required String idEmpresa,
    required String source,
    required Iterable<String> rejectedPlates,
    int rejectedRowCount = 0,
    int threshold = 2,
  }) {
    final cleanPlates = rejectedPlates
        .map(normalizePlate)
        .where((p) => p.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    final effectiveCount =
        rejectedRowCount > cleanPlates.length ? rejectedRowCount : cleanPlates.length;
    if (effectiveCount < threshold) return null;

    return AntiFraudSignalEvent(
      signalType: AntiFraudSignalType.repeatedUnregisteredPlates,
      severity: 'MEDIUM',
      coleccion: 'vehiculos',
      documentoId: idEmpresa,
      detalles: {
        'source': source,
        'rejectedCount': effectiveCount,
        'unregisteredPlates': cleanPlates.take(20).toList(),
      },
    );
  }

  /// Señal (d): `>= 2` bajas o pasos a `fuera_servicio` en el mismo trimestre calendario.
  static ({List<String> updatedQuarterDatesIso, AntiFraudSignalEvent? signal})
      evaluateQuarterlyDeactivationsSignal({
    required String idEmpresa,
    required String vehicleId,
    required String plate,
    required Iterable<dynamic> existingDatesRaw,
    DateTime? now,
    int threshold = 2,
  }) {
    final refNow = now ?? DateTime.now();
    final quarterStartMonth = ((refNow.month - 1) ~/ 3) * 3 + 1;
    final quarterStart = DateTime(refNow.year, quarterStartMonth, 1);

    final kept = <DateTime>[];
    for (final raw in existingDatesRaw) {
      final dt = TmsBackbone.parseNullableDate(raw);
      if (dt != null && !dt.isBefore(quarterStart)) {
        kept.add(dt);
      }
    }
    kept.add(refNow);
    kept.sort();
    final trimmed = kept.length > 20 ? kept.sublist(kept.length - 20) : kept;
    final isoList = trimmed.map((d) => d.toIso8601String()).toList();

    AntiFraudSignalEvent? signal;
    if (trimmed.length >= threshold) {
      signal = AntiFraudSignalEvent(
        signalType: AntiFraudSignalType.frequentQuarterlyDeactivations,
        severity: 'HIGH',
        coleccion: 'vehiculos',
        documentoId: vehicleId,
        detalles: {
          'patente': normalizePlate(plate),
          'quarterDeactivationsCount': trimmed.length,
          'quarter': '${refNow.year}-Q${((refNow.month - 1) ~/ 3) + 1}',
        },
      );
    }

    return (updatedQuarterDatesIso: isoList, signal: signal);
  }
}

