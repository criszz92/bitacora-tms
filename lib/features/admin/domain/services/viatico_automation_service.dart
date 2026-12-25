import '../../../../core/utils/chilean_holidays.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/viatico_model.dart';
import '../models/company_config_model.dart';

/// Rango de ciclo calendario cerrado o en curso para viáticos automáticos (`2.3`).
class ViaticoCycleRange {
  final DateTime start;
  final DateTime end;
  final DateTime nextCutoffDate;

  const ViaticoCycleRange({
    required this.start,
    required this.end,
    required this.nextCutoffDate,
  });
}

/// Vista previa del acumulado del período en curso para el Panel de Consulta en Tiempo Real (APK).
class CurrentCycleAccrual {
  final String modalidad;
  final ViaticoCycleRange cycle;
  final int realizedTripsCount;
  final int operativeDaysCount;
  final double accruedAmount;

  const CurrentCycleAccrual({
    required this.modalidad,
    required this.cycle,
    required this.realizedTripsCount,
    required this.operativeDaysCount,
    required this.accruedAmount,
  });
}

/// Motor puro y determinista de consolidación automática de viáticos Spark-Ready (Fase 2 · Bloque 2B · 2.3).
///
/// - Cero Cloud Functions ni jobs programados.
/// - ID determinista idempotente: `auto_{idEmpresa}_{idChofer}_{YYYYMMDD_inicio}_{YYYYMMDD_fin}`.
/// - Compatible con `CHOFER` y perfiles duales `ADMIN · CONDUCTOR` (`isOperationalDriver`).
/// - Si el saldo devengado del ciclo cerrado es `\$0`, no genera solicitud.
class ViaticoAutomationService {
  const ViaticoAutomationService._();

  static DateTime _dayOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  static String _yyyymmdd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}${d.month.toString().padLeft(2, '0')}${d.day.toString().padLeft(2, '0')}';

  /// Construye el ID determinista idempotente `auto_{idEmpresa}_{idChofer}_{YYYYMMDD_inicio}_{YYYYMMDD_fin}`.
  static String buildAutoViaticoDocId({
    required String idEmpresa,
    required String idChofer,
    required DateTime start,
    required DateTime end,
  }) {
    final s = _dayOnly(start);
    final e = _dayOnly(end);
    return 'auto_${idEmpresa.trim()}_${idChofer.trim()}_${_yyyymmdd(s)}_${_yyyymmdd(e)}';
  }

  /// Calcula el ciclo en curso y su próxima fecha de corte para [modalidad] a la fecha [now].
  /// Retorna `null` si [modalidad] es `MANUAL`.
  static ViaticoCycleRange? resolveCurrentCycle(String modalidad, DateTime now) {
    final today = _dayOnly(now);
    final norm = UserModel.normalizeModalidadViatico(modalidad);
    switch (norm) {
      case UserModel.modalidadViaticoSemanal:
        // Semana calendario Chile: Lunes (1) → Domingo (7)
        final monday = today.subtract(Duration(days: today.weekday - DateTime.monday));
        final sunday = monday.add(const Duration(days: 6));
        return ViaticoCycleRange(
          start: monday,
          end: sunday,
          nextCutoffDate: sunday.add(const Duration(days: 1)),
        );
      case UserModel.modalidadViaticoQuincenal:
        if (today.day <= 15) {
          final start = DateTime(today.year, today.month, 1);
          final end = DateTime(today.year, today.month, 15);
          return ViaticoCycleRange(
            start: start,
            end: end,
            nextCutoffDate: DateTime(today.year, today.month, 16),
          );
        } else {
          final start = DateTime(today.year, today.month, 16);
          final nextMonthStart = DateTime(today.year, today.month + 1, 1);
          final end = nextMonthStart.subtract(const Duration(days: 1));
          return ViaticoCycleRange(
            start: start,
            end: end,
            nextCutoffDate: nextMonthStart,
          );
        }
      case UserModel.modalidadViaticoMensual:
        final start = DateTime(today.year, today.month, 1);
        final nextMonthStart = DateTime(today.year, today.month + 1, 1);
        final end = nextMonthStart.subtract(const Duration(days: 1));
        return ViaticoCycleRange(
          start: start,
          end: end,
          nextCutoffDate: nextMonthStart,
        );
      case UserModel.modalidadViaticoManual:
      default:
        return null;
    }
  }

  /// Calcula el último ciclo completamente cerrado inmediatamente anterior a [now].
  /// Retorna `null` si [modalidad] es `MANUAL`.
  static ViaticoCycleRange? resolveLastClosedCycle(String modalidad, DateTime now) {
    final current = resolveCurrentCycle(modalidad, now);
    if (current == null) return null;
    final prevDay = current.start.subtract(const Duration(days: 1));
    return resolveCurrentCycle(modalidad, prevDay);
  }

  /// Calcula la fecha de inicio del próximo ciclo calendario (para programar `modalidadVigenteDesde`
  /// sin dejar días huérfanos ni traslapes).
  static DateTime resolveNextCycleStart({
    required String currentModalidad,
    required String targetModalidad,
    required DateTime now,
  }) {
    final current = resolveCurrentCycle(currentModalidad, now);
    if (current != null) return current.nextCutoffDate;
    final target = resolveCurrentCycle(targetModalidad, now);
    if (target != null) return target.nextCutoffDate;
    final today = _dayOnly(now);
    return today.add(const Duration(days: 1));
  }

  /// Evalúa el último ciclo cerrado y construye el [ViaticoModel] determinista si corresponde.
  ///
  /// Retorna `null` si:
  /// - la modalidad efectiva es `MANUAL` o la cuenta no es conductor operativo,
  /// - el documento `auto_...` ya existe o hay traslape con otro comprobante,
  /// - el monto devengado en viajes operativos realizados del ciclo cerrado es `<= \$0`.
  static ViaticoModel? buildClosedCycleCandidate({
    required UserModel driver,
    required CompanyConfigModel config,
    required List<TripModel> cycleTrips,
    required List<ViaticoModel> existingDriverViaticos,
    DateTime? now,
  }) {
    final refNow = now ?? DateTime.now();
    if (!driver.isOperationalDriver) return null;

    final effectiveMod = driver.effectiveModalidadViatico(now: refNow);
    if (effectiveMod == UserModel.modalidadViaticoManual) return null;

    final closedCycle = resolveLastClosedCycle(effectiveMod, refNow);
    if (closedCycle == null) return null;

    final docId = buildAutoViaticoDocId(
      idEmpresa: driver.idEmpresa,
      idChofer: driver.uid,
      start: closedCycle.start,
      end: closedCycle.end,
    );

    // Idempotencia por ID determinista o traslape de fechas
    for (final existing in existingDriverViaticos) {
      if (existing.id == docId) return null;
      final sB = _dayOnly(existing.fechaInicio);
      final eB = _dayOnly(existing.fechaFin);
      if (!closedCycle.start.isAfter(eB) && !closedCycle.end.isBefore(sB)) {
        return null;
      }
    }

    final realizedInCycle = cycleTrips.where((t) {
      if (!t.isRealizadoOperativo) return false;
      final d = _dayOnly(t.startDate);
      return !d.isBefore(closedCycle.start) && !d.isAfter(closedCycle.end);
    }).toList();

    if (realizedInCycle.isEmpty) return null;

    final calc = TmsBackbone.calculateTripsViaticos(
      trips: realizedInCycle,
      driver: driver,
      config: config,
    );
    final total = calc.total.round().toDouble();
    if (!total.isFinite || total <= 0) return null;

    final tripIds = realizedInCycle.map((t) => t.id).toSet().toList();
    final dias = realizedInCycle
        .map((t) => ChileanHolidays.dateKey(t.startDate))
        .toSet()
        .length;

    return ViaticoModel(
      id: docId,
      idChofer: driver.uid,
      idEmpresa: driver.idEmpresa,
      fechaInicio: closedCycle.start,
      fechaFin: closedCycle.end,
      estado: 'pendiente',
      creadoEn: refNow,
      montoTotal: total,
      diasPagados: dias,
      tripIds: tripIds,
    );
  }

  /// Calcula el devengo en tiempo real del ciclo vigente para el Panel de Consulta APK (`2.3`).
  static CurrentCycleAccrual? computeCurrentCycleAccrual({
    required UserModel driver,
    required CompanyConfigModel config,
    required List<TripModel> cycleTrips,
    DateTime? now,
  }) {
    final refNow = now ?? DateTime.now();
    final mod = driver.effectiveModalidadViatico(now: refNow);
    final cycle = resolveCurrentCycle(mod, refNow);
    if (cycle == null) return null;

    final realized = cycleTrips.where((t) {
      if (!t.isRealizadoOperativo) return false;
      final d = _dayOnly(t.startDate);
      return !d.isBefore(cycle.start) && !d.isAfter(cycle.end);
    }).toList();

    final calc = TmsBackbone.calculateTripsViaticos(
      trips: realized,
      driver: driver,
      config: config,
    );
    final days = realized.map((t) => ChileanHolidays.dateKey(t.startDate)).toSet().length;

    return CurrentCycleAccrual(
      modalidad: mod,
      cycle: cycle,
      realizedTripsCount: realized.length,
      operativeDaysCount: days,
      accruedAmount: calc.total.round().toDouble(),
    );
  }
}

