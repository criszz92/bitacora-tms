import '../../../../core/utils/tms_backbone.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../models/mantenimiento_model.dart';
import 'trailer_maintenance_evaluator.dart';

/// Severidad de un contador preventivo de componente.
enum PreventiveCounterSeverity {
  alDia,
  proximo,
  critico,
  vencido,
  sinConfigurar,
}

/// Definición estándar de componente preventivo según tipo de unidad (Tracto vs. Rampla).
class PreventiveComponentSpec {
  final String key;
  final String label;
  final double defaultIntervalKm;
  final int defaultIntervalDays;
  final bool forTrailer;

  const PreventiveComponentSpec({
    required this.key,
    required this.label,
    required this.defaultIntervalKm,
    required this.defaultIntervalDays,
    required this.forTrailer,
  });
}

/// Estado evaluado de un componente preventivo en memoria (`0` lecturas Firestore extra).
class PreventiveComponentStatus {
  final PreventiveComponentSpec spec;
  final double? ultimoKm;
  final double intervaloKm;
  final DateTime? ultimaFecha;
  final int intervaloDias;
  final double? kmRestantes;
  final int? diasRestantes;
  final double progress; // 0.0..1.0
  final PreventiveCounterSeverity severity;
  final String summaryLabel;

  const PreventiveComponentStatus({
    required this.spec,
    this.ultimoKm,
    required this.intervaloKm,
    this.ultimaFecha,
    required this.intervaloDias,
    this.kmRestantes,
    this.diasRestantes,
    required this.progress,
    required this.severity,
    required this.summaryLabel,
  });
}

/// Registro liviano de neumático por posición de eje embebido en `vehiculos/{id}.planPreventivo['neumaticos']`.
class TirePositionRecord {
  static const String estadoNuevo = 'NUEVO';
  static const String estadoRecauchado = 'RECAUCHADO';
  static const String estadoRota = 'ROTA';
  static const String estadoBaja = 'BAJA';

  static const List<String> estadosValidos = [
    estadoNuevo,
    estadoRecauchado,
    estadoRota,
    estadoBaja,
  ];

  final String posicion; // Ej: E1-I, E1-D, E2-II, R1-I
  final String marcaMedida; // Ej: Bridgestone 295/80R22.5
  final DateTime? fechaPostura;
  final double kmPostura;
  final String estadoCiclo; // NUEVO | RECAUCHADO | ROTA | BAJA
  final int recauchajesCount;
  final String? motivoBaja;

  const TirePositionRecord({
    required this.posicion,
    required this.marcaMedida,
    this.fechaPostura,
    this.kmPostura = 0.0,
    this.estadoCiclo = estadoNuevo,
    this.recauchajesCount = 0,
    this.motivoBaja,
  });

  double kmRecorridos(double currentVehicleKm) {
    final diff = currentVehicleKm - kmPostura;
    return diff > 0 ? diff : 0.0;
  }

  factory TirePositionRecord.fromMap(Map<String, dynamic> map) {
    final rawEstado = (map['estadoCiclo'] ?? estadoNuevo).toString().trim().toUpperCase();
    return TirePositionRecord(
      posicion: (map['posicion'] ?? '').toString().trim().toUpperCase(),
      marcaMedida: (map['marcaMedida'] ?? '').toString().trim(),
      fechaPostura: TmsBackbone.parseNullableDate(map['fechaPostura']),
      kmPostura: (map['kmPostura'] as num?)?.toDouble() ?? 0.0,
      estadoCiclo: estadosValidos.contains(rawEstado) ? rawEstado : estadoNuevo,
      recauchajesCount: (map['recauchajesCount'] as num?)?.toInt() ?? 0,
      motivoBaja: (map['motivoBaja']?.toString().trim().isNotEmpty == true)
          ? map['motivoBaja'].toString().trim()
          : null,
    );
  }

  Map<String, dynamic> toMap() => {
        'posicion': posicion.trim().toUpperCase(),
        'marcaMedida': marcaMedida.trim(),
        if (fechaPostura != null) 'fechaPostura': fechaPostura!.toIso8601String(),
        'kmPostura': kmPostura,
        'estadoCiclo': estadoCiclo,
        'recauchajesCount': recauchajesCount,
        if (motivoBaja != null && motivoBaja!.trim().isNotEmpty) 'motivoBaja': motivoBaja!.trim(),
      };
}

/// KPI por unidad calculado 100% en memoria (`$0`).
class VehicleMaintenanceKpi {
  final String vehicleDocId;
  final String patente;
  final bool esSemirremolque;
  final double costoTotal;
  final double kmOperados;
  final double costoPorKm;
  final int intervencionesCount;
  final int preventivasCount;
  final int correctivasCount;

  const VehicleMaintenanceKpi({
    required this.vehicleDocId,
    required this.patente,
    required this.esSemirremolque,
    required this.costoTotal,
    required this.kmOperados,
    required this.costoPorKm,
    required this.intervencionesCount,
    required this.preventivasCount,
    required this.correctivasCount,
  });
}

/// KPIs globales de mantenimiento de flota calculados 100% en memoria (`$0`).
class FleetMaintenanceKpiSnapshot {
  final double costoTotalFlota;
  final double kmTotalesFlota;
  final double costoPromedioPorKm;
  final int totalIntervenciones;
  final int preventivasCount;
  final int correctivasCount;
  final int inspeccionesCount;
  final double pctPreventivo;
  final double pctCorrectivo;
  final int otsAbiertasCount;
  final int unidadesEnTallerCount;
  final List<VehicleMaintenanceKpi> porUnidad;

  const FleetMaintenanceKpiSnapshot({
    required this.costoTotalFlota,
    required this.kmTotalesFlota,
    required this.costoPromedioPorKm,
    required this.totalIntervenciones,
    required this.preventivasCount,
    required this.correctivasCount,
    required this.inspeccionesCount,
    required this.pctPreventivo,
    required this.pctCorrectivo,
    required this.otsAbiertasCount,
    required this.unidadesEnTallerCount,
    required this.porUnidad,
  });
}

/// Motor puro API-First de Mantenimiento 2.0 y Flota Pesada (Bloque 2D · Sección 8.6 F).
///
/// - Multi-contadores diferenciados Tracto (5) vs. Rampla (5) sobre `vehiculos/{id}.planPreventivo`.
/// - Control liviano de neumáticos por eje en `planPreventivo['neumaticos']`.
/// - KPIs `$/km` y `% Preventivo vs. % Correctivo` calculados en RAM a `$0 CLP/mes`.
class MantenimientoEngineService {
  const MantenimientoEngineService._();

  static const String neumaticosMapKey = 'neumaticos';

  static const List<PreventiveComponentSpec> tractorComponents = [
    PreventiveComponentSpec(
      key: 'aceiteMotor',
      label: 'Aceite de Motor',
      defaultIntervalKm: 15000,
      defaultIntervalDays: 180,
      forTrailer: false,
    ),
    PreventiveComponentSpec(
      key: 'filtrosDiesel',
      label: 'Filtros Diésel',
      defaultIntervalKm: 15000,
      defaultIntervalDays: 180,
      forTrailer: false,
    ),
    PreventiveComponentSpec(
      key: 'cajaDiferencial',
      label: 'Caja y Diferencial',
      defaultIntervalKm: 60000,
      defaultIntervalDays: 365,
      forTrailer: false,
    ),
    PreventiveComponentSpec(
      key: 'secadorAire',
      label: 'Secador de Aire',
      defaultIntervalKm: 40000,
      defaultIntervalDays: 365,
      forTrailer: false,
    ),
    PreventiveComponentSpec(
      key: 'frenos',
      label: 'Sistema de Frenos',
      defaultIntervalKm: 30000,
      defaultIntervalDays: 180,
      forTrailer: false,
    ),
  ];

  static const List<PreventiveComponentSpec> trailerComponents = [
    PreventiveComponentSpec(
      key: 'engrase',
      label: 'Engrase General / 5ª Rueda',
      defaultIntervalKm: 15000,
      defaultIntervalDays: 30,
      forTrailer: true,
    ),
    PreventiveComponentSpec(
      key: 'twistlocks',
      label: 'Twistlocks y Anclajes',
      defaultIntervalKm: 30000,
      defaultIntervalDays: 90,
      forTrailer: true,
    ),
    PreventiveComponentSpec(
      key: 'balatas',
      label: 'Balatas y Frenos Rampla',
      defaultIntervalKm: 40000,
      defaultIntervalDays: 180,
      forTrailer: true,
    ),
    PreventiveComponentSpec(
      key: 'rodamientos',
      label: 'Rodamientos y Mazas',
      defaultIntervalKm: 60000,
      defaultIntervalDays: 180,
      forTrailer: true,
    ),
    PreventiveComponentSpec(
      key: 'lucesAbs',
      label: 'Luces, EBS y ABS',
      defaultIntervalKm: 20000,
      defaultIntervalDays: 60,
      forTrailer: true,
    ),
  ];

  static const List<String> tractorTirePositions = [
    'E1-I', 'E1-D',
    'E2-II', 'E2-IE', 'E2-DI', 'E2-DE',
    'E3-II', 'E3-IE', 'E3-DI', 'E3-DE',
  ];

  static const List<String> trailerTirePositions = [
    'R1-I', 'R1-D',
    'R2-I', 'R2-D',
    'R3-I', 'R3-D',
  ];

  static List<PreventiveComponentSpec> specsForVehicle(VehicleModel v) =>
      v.isSemirremolque ? trailerComponents : tractorComponents;

  static List<String> tirePositionsForVehicle(VehicleModel v) =>
      v.isSemirremolque ? trailerTirePositions : tractorTirePositions;

  /// Extrae la lista tipada de neumáticos por eje desde `vehicle.planPreventivo['neumaticos']`.
  static List<TirePositionRecord> readTires(VehicleModel vehicle) {
    final raw = vehicle.planPreventivo[neumaticosMapKey];
    if (raw is! List) return const [];
    final list = <TirePositionRecord>[];
    for (final item in raw) {
      if (item is Map) {
        final rec = TirePositionRecord.fromMap(Map<String, dynamic>.from(item));
        if (rec.posicion.isNotEmpty) list.add(rec);
      }
    }
    return list;
  }

  /// Devuelve una copia actualizada del mapa `planPreventivo` incorporando o reemplazando un neumático.
  static Map<String, dynamic> upsertTireInPlan(
    Map<String, dynamic> currentPlan,
    TirePositionRecord tire,
  ) {
    final nextPlan = Map<String, dynamic>.from(currentPlan);
    final raw = nextPlan[neumaticosMapKey];
    final list = <TirePositionRecord>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          list.add(TirePositionRecord.fromMap(Map<String, dynamic>.from(item)));
        }
      }
    }
    final idx = list.indexWhere((t) => t.posicion == tire.posicion.trim().toUpperCase());
    if (idx >= 0) {
      list[idx] = tire;
    } else {
      list.add(tire);
    }
    nextPlan[neumaticosMapKey] = list.map((t) => t.toMap()).toList();
    return nextPlan;
  }

  /// Evalúa todos los multi-contadores preventivos de [vehicle] sin lecturas Firestore extra.
  /// Para tractos usa `currentOdometer` (con fallback a `lastServiceOdometer`/`nextOilChangeKm` en `aceiteMotor`).
  /// Para ramplas usa días calendario y km heredados desde [sessionTrips].
  static List<PreventiveComponentStatus> evaluatePreventiveCounters(
    VehicleModel vehicle, {
    List<TripModel> sessionTrips = const [],
    DateTime? now,
  }) {
    final refNow = now ?? DateTime.now();
    final today = DateTime(refNow.year, refNow.month, refNow.day);
    final specs = specsForVehicle(vehicle);

    final double effectiveKm = vehicle.isSemirremolque
        ? TrailerMaintenanceEvaluator.evaluate(vehicle, sessionTrips: sessionTrips, now: refNow)
            .inheritedKmInSession
        : vehicle.currentOdometer;

    return specs.map((spec) {
      final rawEntry = vehicle.planPreventivo[spec.key];
      final entry = rawEntry is Map ? Map<String, dynamic>.from(rawEntry) : const <String, dynamic>{};

      double? ultimoKm = (entry['ultimoKm'] as num?)?.toDouble();
      double intervaloKm = (entry['intervaloKm'] as num?)?.toDouble() ?? spec.defaultIntervalKm;
      DateTime? ultimaFecha = TmsBackbone.parseNullableDate(entry['ultimaFecha']);
      int intervaloDias = (entry['intervaloDias'] as num?)?.toInt() ?? spec.defaultIntervalDays;

      // Retrocompatibilidad automática con campos legacy de cambio de aceite en tractos
      if (!vehicle.isSemirremolque && spec.key == 'aceiteMotor' && ultimoKm == null) {
        if (vehicle.lastServiceOdometer != null) {
          ultimoKm = vehicle.lastServiceOdometer;
        } else if (vehicle.nextOilChangeKm != null && vehicle.nextOilChangeKm! > 0) {
          ultimoKm = (vehicle.nextOilChangeKm! - spec.defaultIntervalKm).clamp(0.0, double.infinity);
        }
        if (vehicle.nextOilChangeKm != null &&
            vehicle.lastServiceOdometer != null &&
            vehicle.nextOilChangeKm! > vehicle.lastServiceOdometer!) {
          intervaloKm = vehicle.nextOilChangeKm! - vehicle.lastServiceOdometer!;
        }
      }

      if (ultimoKm == null && ultimaFecha == null) {
        return PreventiveComponentStatus(
          spec: spec,
          intervaloKm: intervaloKm,
          intervaloDias: intervaloDias,
          progress: 0.0,
          severity: PreventiveCounterSeverity.sinConfigurar,
          summaryLabel: 'Sin registro',
        );
      }

      double? kmRestantes;
      double kmProgress = 0.0;
      if (ultimoKm != null && intervaloKm > 0) {
        final targetKm = ultimoKm + intervaloKm;
        kmRestantes = targetKm - effectiveKm;
        kmProgress = ((effectiveKm - ultimoKm) / intervaloKm).clamp(0.0, 1.0);
      }

      int? diasRestantes;
      double dayProgress = 0.0;
      if (ultimaFecha != null && intervaloDias > 0) {
        final lastDay = DateTime(ultimaFecha.year, ultimaFecha.month, ultimaFecha.day);
        final elapsedDays = today.difference(lastDay).inDays;
        diasRestantes = intervaloDias - elapsedDays;
        dayProgress = (elapsedDays / intervaloDias).clamp(0.0, 1.0);
      }

      final progress = (kmProgress > dayProgress) ? kmProgress : dayProgress;
      final isOverdue = (kmRestantes != null && kmRestantes <= 0) ||
          (diasRestantes != null && diasRestantes <= 0);
      final isCritical = !isOverdue &&
          ((kmRestantes != null && kmRestantes <= 1000) ||
              (diasRestantes != null && diasRestantes <= 7) ||
              progress >= 0.90);
      final isWarning = !isOverdue && !isCritical && progress >= 0.75;

      final severity = isOverdue
          ? PreventiveCounterSeverity.vencido
          : (isCritical
              ? PreventiveCounterSeverity.critico
              : (isWarning
                  ? PreventiveCounterSeverity.proximo
                  : PreventiveCounterSeverity.alDia));

      final parts = <String>[];
      if (!vehicle.isSemirremolque && kmRestantes != null) {
        parts.add(
          kmRestantes >= 0
              ? 'Faltan ${kmRestantes.round()} km'
              : 'Vencido por ${kmRestantes.abs().round()} km',
        );
      }
      if (diasRestantes != null) {
        parts.add(
          diasRestantes >= 0 ? '${diasRestantes}d restantes' : 'Vencido hace ${diasRestantes.abs()}d',
        );
      }

      return PreventiveComponentStatus(
        spec: spec,
        ultimoKm: ultimoKm,
        intervaloKm: intervaloKm,
        ultimaFecha: ultimaFecha,
        intervaloDias: intervaloDias,
        kmRestantes: kmRestantes,
        diasRestantes: diasRestantes,
        progress: progress,
        severity: severity,
        summaryLabel: parts.isEmpty ? 'Al día' : parts.join(' · '),
      );
    }).toList();
  }

  /// Actualiza el mapa `planPreventivo` tras cerrar una OT que atendió [componentesAtendidos].
  static Map<String, dynamic> applyClosedWorkOrderToPlan({
    required VehicleModel vehicle,
    required List<String> componentesAtendidos,
    required DateTime fechaCierre,
    double? odometroCierre,
    String? otId,
  }) {
    final nextPlan = Map<String, dynamic>.from(vehicle.planPreventivo);
    final specsByKey = {for (final s in specsForVehicle(vehicle)) s.key: s};
    final kmStamp = odometroCierre ?? (vehicle.isSemirremolque ? 0.0 : vehicle.currentOdometer);

    for (final rawKey in componentesAtendidos) {
      final key = rawKey.trim();
      final spec = specsByKey[key];
      if (spec == null) continue;
      final prev = nextPlan[key] is Map
          ? Map<String, dynamic>.from(nextPlan[key] as Map)
          : <String, dynamic>{};
      nextPlan[key] = {
        'ultimoKm': kmStamp,
        'intervaloKm': (prev['intervaloKm'] as num?)?.toDouble() ?? spec.defaultIntervalKm,
        'ultimaFecha': fechaCierre.toIso8601String(),
        'intervaloDias': (prev['intervaloDias'] as num?)?.toInt() ?? spec.defaultIntervalDays,
        if (otId != null && otId.trim().isNotEmpty) 'ultimaOtId': otId.trim(),
      };
    }
    return nextPlan;
  }

  /// Calcula KPIs de confiabilidad (`$/km` y `% Preventivo vs. % Correctivo`) 100% en memoria (`$0`).
  static FleetMaintenanceKpiSnapshot computeKpis({
    required String idEmpresa,
    required List<VehicleModel> vehicles,
    required List<MantenimientoModel> mantenimientos,
    required List<TripModel> trips,
  }) {
    final cleanEmp = idEmpresa.trim();
    final scopedVehicles = vehicles.where((v) => v.idEmpresa.trim() == cleanEmp).toList();
    final scopedMant = mantenimientos.where((m) => m.idEmpresa.trim() == cleanEmp).toList();
    final scopedTrips = trips
        .where((t) =>
            t.idEmpresa.trim() == cleanEmp &&
            t.status != 'Cancelado' &&
            t.status != 'Borrador')
        .toList();

    int prevCount = 0;
    int corrCount = 0;
    int inspCount = 0;
    int openOts = 0;
    double totalCost = 0.0;

    for (final m in scopedMant) {
      if (!m.isCerrada) openOts++;
      if (m.isPreventiva) {
        prevCount++;
      } else if (m.isCorrectiva) {
        corrCount++;
      } else {
        inspCount++;
      }
      if (m.costoTotal > 0) totalCost += m.costoTotal;
    }

    final int prevPlusCorr = prevCount + corrCount;
    final double pctPrev = prevPlusCorr > 0 ? (prevCount * 100.0 / prevPlusCorr) : 0.0;
    final double pctCorr = prevPlusCorr > 0 ? (corrCount * 100.0 / prevPlusCorr) : 0.0;

    double fleetKm = 0.0;
    final unitKpis = <VehicleMaintenanceKpi>[];

    for (final v in scopedVehicles) {
      final normPlate = TmsBackbone.normalizePlate(v.patente);
      double unitKm = 0.0;
      for (final t in scopedTrips) {
        final matches = v.isSemirremolque
            ? TmsBackbone.normalizePlate(t.patenteRemolque) == normPlate
            : TmsBackbone.matchesVehicle(t.vehicleId, v);
        if (matches && t.totalKm != null && t.totalKm! > 0) {
          unitKm += t.totalKm!;
        }
      }
      if (!v.isSemirremolque) fleetKm += unitKm;

      final unitMants = scopedMant.where((m) =>
          m.vehicleDocId == v.id || TmsBackbone.normalizePlate(m.vehicleId) == normPlate).toList();
      final unitCost = unitMants.fold<double>(0.0, (s, m) => s + (m.costoTotal > 0 ? m.costoTotal : 0.0));
      final unitPrev = unitMants.where((m) => m.isPreventiva).length;
      final unitCorr = unitMants.where((m) => m.isCorrectiva).length;

      unitKpis.add(VehicleMaintenanceKpi(
        vehicleDocId: v.id,
        patente: v.patente,
        esSemirremolque: v.isSemirremolque,
        costoTotal: unitCost,
        kmOperados: unitKm,
        costoPorKm: unitKm > 0 ? (unitCost / unitKm) : 0.0,
        intervencionesCount: unitMants.length,
        preventivasCount: unitPrev,
        correctivasCount: unitCorr,
      ));
    }

    unitKpis.sort((a, b) => b.costoTotal.compareTo(a.costoTotal));

    final inWorkshopCount = scopedVehicles
        .where((v) => v.estadoOperativo.trim().toLowerCase() == 'en_taller')
        .length;

    return FleetMaintenanceKpiSnapshot(
      costoTotalFlota: totalCost,
      kmTotalesFlota: fleetKm,
      costoPromedioPorKm: fleetKm > 0 ? (totalCost / fleetKm) : 0.0,
      totalIntervenciones: scopedMant.length,
      preventivasCount: prevCount,
      correctivasCount: corrCount,
      inspeccionesCount: inspCount,
      pctPreventivo: pctPrev,
      pctCorrectivo: pctCorr,
      otsAbiertasCount: openOts,
      unidadesEnTallerCount: inWorkshopCount,
      porUnidad: unitKpis,
    );
  }
}

