import 'dart:math' as math;
import 'package:bitacora/core/utils/tms_backbone.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';

/// Resultado del estado del estanque digital de un vehículo o equipo
class TankState {
  final String vehicleId;
  final String patente;
  final bool isCalibrated;
  final double capacityLitros;
  final double currentLitros;
  final double percentage;
  final double estimatedAutonomyKm;
  final bool isLowFuelAlert;
  final double? lastRealRendimiento;
  final double expectedRendimiento;
  final double rendimientoEfectivo;
  final double fuelValueClp; // Dinero a favor valorizado al precio neto
  final double? onboardComputerL100km; // Lectura del computador a bordo (L/100km)
  final double? factorCorreccion; // Ratio Rendimiento Real / Computador

  // Helper getters de conversión para comparativas
  double? get lastRealL100km => (lastRealRendimiento != null && lastRealRendimiento! > 0)
      ? (100.0 / lastRealRendimiento!)
      : null;

  double get expectedL100km => (expectedRendimiento > 0)
      ? (100.0 / expectedRendimiento)
      : 40.0;

  double? get onboardComputerKmPorLitro => (onboardComputerL100km != null && onboardComputerL100km! > 0)
      ? (100.0 / onboardComputerL100km!)
      : null;

  double? get computerDifferencePct {
    if (lastRealRendimiento != null && onboardComputerKmPorLitro != null && onboardComputerKmPorLitro! > 0) {
      return ((lastRealRendimiento! - onboardComputerKmPorLitro!) / onboardComputerKmPorLitro!) * 100.0;
    }
    return null;
  }

  // Estado del generador / Thermo King auxiliar (si aplica)
  final bool hasAuxiliary;
  final bool auxIsCalibrated;
  final String? auxIdentifier;
  final double auxCapacityLitros;
  final double auxCurrentLitros;
  final double auxPercentage;
  final double auxAutonomyHours;
  final bool auxLowFuelAlert;
  final double? auxLastRealLph;
  final double auxEffectiveLph;

  TankState({
    required this.vehicleId,
    required this.patente,
    required this.isCalibrated,
    required this.capacityLitros,
    required this.currentLitros,
    required this.percentage,
    required this.estimatedAutonomyKm,
    required this.isLowFuelAlert,
    this.lastRealRendimiento,
    required this.expectedRendimiento,
    required this.rendimientoEfectivo,
    required this.fuelValueClp,
    this.onboardComputerL100km,
    this.factorCorreccion,
    this.hasAuxiliary = false,
    this.auxIsCalibrated = false,
    this.auxIdentifier,
    this.auxCapacityLitros = 0.0,
    this.auxCurrentLitros = 0.0,
    this.auxPercentage = 0.0,
    this.auxAutonomyHours = 0.0,
    this.auxLowFuelAlert = false,
    this.auxLastRealLph,
    this.auxEffectiveLph = 0.0,
  });
}

/// Estado global de combustible para toda la flota
class FleetFuelSummary {
  final int totalVehicles;
  final int calibratedVehicles;
  final double totalFleetCapacityLitros;
  final double totalFleetCurrentLitros;
  final double fleetAveragePercentage;
  final double totalMoneyInTanksClp; // Dinero a favor en la calle (Lts * Precio Neto)
  final double litersToFullFleet;    // Cuántos litros faltan para tener la flota al 100%
  final double moneyNeededToFullClp; // Presupuesto necesario para llenar la flota
  final int lowFuelAlertsCount;

  FleetFuelSummary({
    required this.totalVehicles,
    required this.calibratedVehicles,
    required this.totalFleetCapacityLitros,
    required this.totalFleetCurrentLitros,
    required this.fleetAveragePercentage,
    required this.totalMoneyInTanksClp,
    required this.litersToFullFleet,
    required this.moneyNeededToFullClp,
    required this.lowFuelAlertsCount,
  });
}

class FuelPerformanceService {
  /// Simula el nivel cronológico de un estanque desde el último Full Tank (`baseReading`),
  /// aplicando clamping `[0, capacity]` en cada carga parcial con lectura (odómetro/horómetro)
  /// para evitar que un exceso teórico de consumo antiguo borre una recarga parcial reciente (`CNT-034`).
  static double _simulateTankLevel({
    required double capacity,
    required double baseReading,
    required double currentReading,
    required double consumptionPerUnit,
    required List<({double reading, double litros})> datedPartials,
    required double totalPartialsLitros,
  }) {
    if (!capacity.isFinite || capacity <= 0) return 0.0;
    final safeRate = (consumptionPerUnit.isFinite && consumptionPerUnit > 0) ? consumptionPerUnit : 0.0;
    final safeCurrent = (currentReading.isFinite && currentReading >= baseReading) ? currentReading : baseReading;

    final sorted = datedPartials
        .where((p) =>
            p.reading.isFinite &&
            p.litros.isFinite &&
            p.litros > 0 &&
            p.reading >= baseReading &&
            p.reading <= safeCurrent)
        .toList()
      ..sort((a, b) => a.reading.compareTo(b.reading));

    double level = capacity;
    double cursor = baseReading;
    double appliedFromDated = 0.0;

    for (final p in sorted) {
      final delta = p.reading - cursor;
      if (delta > 0 && safeRate > 0) {
        level = (level - (delta * safeRate)).clamp(0.0, capacity);
      }
      level = (level + p.litros).clamp(0.0, capacity);
      cursor = p.reading;
      appliedFromDated += p.litros;
    }

    final remainingDelta = safeCurrent > cursor ? (safeCurrent - cursor) : 0.0;
    final tailBurned = remainingDelta * safeRate;
    final extraPartials = math.max(0.0, totalPartialsLitros - appliedFromDated);

    final finalLevel = ((level + extraPartials) - tailBurned).clamp(0.0, capacity);
    return finalLevel.isFinite ? finalLevel : 0.0;
  }

  /// Calcula el estado del estanque auxiliar (Genset / Frío) en horas, litros y L/h,
  /// completamente independiente del estanque principal del tractocamión (`CNT-034`, `CNT-035`).
  static ({
    bool isCalibrated,
    double capacityLitros,
    double currentLitros,
    double percentage,
    double autonomyHours,
    bool lowFuelAlert,
    double? lastRealLph,
    double effectiveLph,
  }) calculateAuxiliaryTankMetrics({
    required VehicleModel vehicle,
    required List<ExpenseModel> vehicleExpenses,
  }) {
    if (!vehicle.tieneEquipoAuxiliar) {
      return (
        isCalibrated: false,
        capacityLitros: 0.0,
        currentLitros: 0.0,
        percentage: 0.0,
        autonomyHours: 0.0,
        lowFuelAlert: false,
        lastRealLph: null,
        effectiveLph: 0.0,
      );
    }

    final auxCapRaw = vehicle.capacidadEstanqueAuxiliar ?? 200.0;
    final auxCap = (auxCapRaw.isFinite && auxCapRaw > 0) ? auxCapRaw : 200.0;
    final baseConsumoHr = (vehicle.consumoHoraAuxiliar.isFinite && vehicle.consumoHoraAuxiliar > 0)
        ? vehicle.consumoHoraAuxiliar
        : 2.5;

    final ultHorometro = vehicle.effectiveUltimoLlenadoHorometroAuxiliar;
    final isCalibrated = vehicle.tanqueAuxiliarCalibrado || ultHorometro != null;

    // Filtrar estrictamente gastos de combustible auxiliar (jamás contaminar con CAMION)
    final auxExpenses = vehicleExpenses
        .where((e) =>
            e.type.trim().toLowerCase() == 'combustible' &&
            e.destinoCombustible?.trim().toUpperCase() == 'AUXILIAR')
        .toList()
      ..sort((a, b) => b.date.compareTo(a.date));

    double? lastRealLph;
    for (final exp in auxExpenses) {
      if (exp.isFullTank &&
          exp.rendimientoTramo != null &&
          exp.rendimientoTramo!.isFinite &&
          exp.rendimientoTramo! > 0) {
        lastRealLph = exp.rendimientoTramo;
        break;
      }
    }
    if (lastRealLph == null &&
        vehicle.ultimoRendimientoAuxiliarLph != null &&
        vehicle.ultimoRendimientoAuxiliarLph!.isFinite &&
        vehicle.ultimoRendimientoAuxiliarLph! > 0) {
      lastRealLph = vehicle.ultimoRendimientoAuxiliarLph;
    }

    final effectiveLph = (lastRealLph != null && lastRealLph > 0)
        ? (lastRealLph * 0.7 + baseConsumoHr * 0.3)
        : baseConsumoHr;

    if (!isCalibrated) {
      return (
        isCalibrated: false,
        capacityLitros: auxCap,
        currentLitros: 0.0,
        percentage: 0.0,
        autonomyHours: 0.0,
        lowFuelAlert: false,
        lastRealLph: lastRealLph,
        effectiveLph: effectiveLph,
      );
    }

    final baseHorometro = (ultHorometro != null && ultHorometro.isFinite) ? ultHorometro : 0.0;
    final curHorometroRaw = vehicle.horometroActualAuxiliar ?? baseHorometro;
    final curHorometro = (curHorometroRaw.isFinite && curHorometroRaw >= baseHorometro)
        ? curHorometroRaw
        : baseHorometro;

    // CNT-034: Usar exclusivamente `ultimoLlenadoFechaAuxiliar` (jamás `ultimoLlenadoFecha` del tracto ni 2020).
    // Si es un documento legacy sin `ultimoLlenadoFechaAuxiliar`, aceptar únicamente cargas parciales
    // cuyo `horometroAtFill` supere estrictamente el horómetro base (nunca historial anterior).
    final auxBaseDate = vehicle.ultimoLlenadoFechaAuxiliar;
    double auxCargasFromExpenses = 0.0;
    final datedPartials = <({double reading, double litros})>[];

    for (final exp in auxExpenses) {
      if (exp.isFullTank) continue;
      final litros = exp.litros ?? 0.0;
      if (!litros.isFinite || litros <= 0) continue;

      final bool isAfterBaseline;
      if (auxBaseDate != null) {
        isAfterBaseline = exp.date.isAfter(auxBaseDate);
      } else {
        isAfterBaseline = exp.horometroAtFill != null &&
            exp.horometroAtFill!.isFinite &&
            exp.horometroAtFill! > baseHorometro;
      }

      if (isAfterBaseline) {
        auxCargasFromExpenses += litros;
        if (exp.horometroAtFill != null && exp.horometroAtFill!.isFinite) {
          datedPartials.add((reading: exp.horometroAtFill!, litros: litros));
        }
      }
    }

    final accAuxPartials = (vehicle.litrosParcialesAuxiliarAcumulados.isFinite &&
            vehicle.litrosParcialesAuxiliarAcumulados > 0)
        ? vehicle.litrosParcialesAuxiliarAcumulados
        : 0.0;
    final totalAuxPartials = math.max(auxCargasFromExpenses, accAuxPartials);

    final auxCur = _simulateTankLevel(
      capacity: auxCap,
      baseReading: baseHorometro,
      currentReading: curHorometro,
      consumptionPerUnit: effectiveLph,
      datedPartials: datedPartials,
      totalPartialsLitros: totalAuxPartials,
    );

    final auxPct = auxCap > 0 ? (auxCur / auxCap) * 100.0 : 0.0;
    final auxAutonomy = effectiveLph > 0 ? (auxCur / effectiveLph) : 0.0;
    final auxLow = auxCur <= (auxCap * 0.2);

    return (
      isCalibrated: true,
      capacityLitros: auxCap,
      currentLitros: auxCur,
      percentage: auxPct.isFinite ? auxPct : 0.0,
      autonomyHours: auxAutonomy.isFinite ? auxAutonomy : 0.0,
      lowFuelAlert: auxLow,
      lastRealLph: lastRealLph,
      effectiveLph: effectiveLph,
    );
  }

  /// Calcula el estado dinámico del estanque de un camión en memoria (costo cero en Firebase).
  /// Separa estrictamente tracción (`CAMION`, km/L) de consumo auxiliar (`AUXILIAR`, L/h) (`CNT-034`, `CNT-035`).
  static TankState calculateVehicleTankState({
    required VehicleModel vehicle,
    required List<ExpenseModel> vehicleExpenses,
    required double currentOdometer,
    required double currentDieselNeto,
  }) {
    final capacity = (vehicle.capacidadEstanqueLitros.isFinite && vehicle.capacidadEstanqueLitros > 0)
        ? vehicle.capacidadEstanqueLitros
        : 600.0;
    final expectedRendimiento =
        (vehicle.rendimientoKmPorLitro.isFinite && vehicle.rendimientoKmPorLitro > 0)
            ? vehicle.rendimientoKmPorLitro
            : 2.5;
    final auxMetrics = calculateAuxiliaryTankMetrics(
      vehicle: vehicle,
      vehicleExpenses: vehicleExpenses,
    );

    // Si nunca se ha realizado una calibración "Full Tank" del tracto
    if (!vehicle.tanqueCalibrado || vehicle.ultimoLlenadoKm == null) {
      return TankState(
        vehicleId: vehicle.id,
        patente: vehicle.patente,
        isCalibrated: false,
        capacityLitros: capacity,
        currentLitros: 0.0,
        percentage: 0.0,
        estimatedAutonomyKm: 0.0,
        isLowFuelAlert: false,
        expectedRendimiento: expectedRendimiento,
        rendimientoEfectivo: expectedRendimiento,
        fuelValueClp: 0.0,
        hasAuxiliary: vehicle.tieneEquipoAuxiliar,
        auxIsCalibrated: auxMetrics.isCalibrated,
        auxIdentifier: vehicle.identificadorAuxiliar ?? vehicle.tipoEquipoAuxiliar,
        auxCapacityLitros: auxMetrics.capacityLitros,
        auxCurrentLitros: auxMetrics.currentLitros,
        auxPercentage: auxMetrics.percentage,
        auxAutonomyHours: auxMetrics.autonomyHours,
        auxLowFuelAlert: auxMetrics.lowFuelAlert,
        auxLastRealLph: auxMetrics.lastRealLph,
        auxEffectiveLph: auxMetrics.effectiveLph,
      );
    }

    // 1. Filtrar gastos de combustible de TRACCIÓN (excluyendo estrictamente AUXILIAR — CNT-035)
    final baseKm = vehicle.ultimoLlenadoKm!;
    final baseFecha = vehicle.ultimoLlenadoFecha;

    double cargasParcialesFromExpenses = 0.0;
    double? ultimoRendimientoReal;

    final fuelExpenses = vehicleExpenses
        .where((e) =>
            e.type.trim().toLowerCase() == 'combustible' &&
            e.destinoCombustible?.trim().toUpperCase() != 'AUXILIAR')
        .toList()
      ..sort((a, b) => b.date.compareTo(a.date));

    // Rendimiento real más reciente de tracción
    for (final exp in fuelExpenses) {
      if (exp.isFullTank &&
          exp.rendimientoTramo != null &&
          exp.rendimientoTramo!.isFinite &&
          exp.rendimientoTramo! > 0) {
        ultimoRendimientoReal = exp.rendimientoTramo;
        break;
      }
    }
    if (ultimoRendimientoReal == null &&
        vehicle.ultimoRendimientoReal != null &&
        vehicle.ultimoRendimientoReal!.isFinite &&
        vehicle.ultimoRendimientoReal! > 0) {
      ultimoRendimientoReal = vehicle.ultimoRendimientoReal;
    }

    double? lastComputerL100km = vehicle.ultimoComputadorAbordoL100km;
    for (final exp in fuelExpenses) {
      if (exp.onboardComputerL100km != null &&
          exp.onboardComputerL100km!.isFinite &&
          exp.onboardComputerL100km! > 0) {
        lastComputerL100km = exp.onboardComputerL100km;
        break;
      }
    }

    double? factorCorreccion = vehicle.factorCorreccionComputador;
    if (ultimoRendimientoReal != null && lastComputerL100km != null && lastComputerL100km > 0) {
      final compKmPorLitro = 100.0 / lastComputerL100km;
      factorCorreccion = double.parse((ultimoRendimientoReal / compKmPorLitro).toStringAsFixed(3));
    }

    final datedPartials = <({double reading, double litros})>[];
    for (final exp in fuelExpenses) {
      if (exp.isFullTank) continue;
      final litros = exp.litros ?? 0.0;
      if (!litros.isFinite || litros <= 0) continue;

      final bool isAfterBaseline;
      if (baseFecha != null) {
        isAfterBaseline = exp.date.isAfter(baseFecha);
      } else {
        isAfterBaseline = exp.odometerAtFill != null &&
            exp.odometerAtFill!.isFinite &&
            exp.odometerAtFill! > baseKm;
      }

      if (isAfterBaseline) {
        cargasParcialesFromExpenses += litros;
        if (exp.odometerAtFill != null && exp.odometerAtFill!.isFinite) {
          datedPartials.add((reading: exp.odometerAtFill!, litros: litros));
        }
      }
    }

    final accPartials = (vehicle.litrosParcialesAcumulados.isFinite &&
            vehicle.litrosParcialesAcumulados > 0)
        ? vehicle.litrosParcialesAcumulados
        : 0.0;
    final totalPartialsLitros = math.max(cargasParcialesFromExpenses, accPartials);

    // 2. Rendimiento efectivo (km/L) y simulación cronológica con clamping por etapa
    final rendimientoEfectivo = (ultimoRendimientoReal != null && ultimoRendimientoReal > 0)
        ? (ultimoRendimientoReal * 0.7 + expectedRendimiento * 0.3)
        : expectedRendimiento;

    final safeOdometer =
        (currentOdometer.isFinite && currentOdometer >= baseKm) ? currentOdometer : baseKm;

    final litrosActuales = _simulateTankLevel(
      capacity: capacity,
      baseReading: baseKm,
      currentReading: safeOdometer,
      consumptionPerUnit: rendimientoEfectivo > 0 ? (1.0 / rendimientoEfectivo) : 0.0,
      datedPartials: datedPartials,
      totalPartialsLitros: totalPartialsLitros,
    );

    final percentage = capacity > 0 ? (litrosActuales / capacity) * 100.0 : 0.0;
    final autonomyKm = litrosActuales * rendimientoEfectivo;
    final isLowFuel = litrosActuales <= vehicle.litrosReservaAlerta;
    final safePrice = (currentDieselNeto.isFinite && currentDieselNeto >= 0) ? currentDieselNeto : 0.0;
    final fuelValue = litrosActuales * safePrice;

    return TankState(
      vehicleId: vehicle.id,
      patente: vehicle.patente,
      isCalibrated: true,
      capacityLitros: capacity,
      currentLitros: litrosActuales,
      percentage: percentage.isFinite ? percentage : 0.0,
      estimatedAutonomyKm: autonomyKm.isFinite ? autonomyKm : 0.0,
      isLowFuelAlert: isLowFuel,
      lastRealRendimiento: ultimoRendimientoReal,
      expectedRendimiento: expectedRendimiento,
      rendimientoEfectivo: rendimientoEfectivo,
      fuelValueClp: fuelValue.isFinite ? fuelValue : 0.0,
      onboardComputerL100km: lastComputerL100km,
      factorCorreccion: factorCorreccion,
      hasAuxiliary: vehicle.tieneEquipoAuxiliar,
      auxIsCalibrated: auxMetrics.isCalibrated,
      auxIdentifier: vehicle.identificadorAuxiliar ?? vehicle.tipoEquipoAuxiliar,
      auxCapacityLitros: auxMetrics.capacityLitros,
      auxCurrentLitros: auxMetrics.currentLitros,
      auxPercentage: auxMetrics.percentage,
      auxAutonomyHours: auxMetrics.autonomyHours,
      auxLowFuelAlert: auxMetrics.lowFuelAlert,
      auxLastRealLph: auxMetrics.lastRealLph,
      auxEffectiveLph: auxMetrics.effectiveLph,
    );
  }

  /// Calcula el consolidado macro de combustible EXCLUSIVAMENTE para unidades motorizadas (`isTractocamion`)
  /// que estén **calibradas** (`CNT-034`): los camiones sin calibrar y los semirremolques jamás
  /// distorsionan la capacidad evaluada, el porcentaje promedio ni el déficit para llenar.
  static FleetFuelSummary calculateFleetSummary({
    required List<VehicleModel> vehicles,
    required List<ExpenseModel> allExpenses,
    required double currentDieselNeto,
  }) {
    final motorized = vehicles.where((v) => v.isTractocamion).toList();
    final int totalVehicles = motorized.length;
    int calibratedCount = 0;
    double calibratedCap = 0;
    double totalCur = 0;
    int lowFuelAlerts = 0;

    for (final v in motorized) {
      final vExpenses = allExpenses
          .where((e) => TmsBackbone.matchesVehicle(e.vehicleId, v))
          .toList();
      final state = calculateVehicleTankState(
        vehicle: v,
        vehicleExpenses: vExpenses,
        currentOdometer: v.currentOdometer,
        currentDieselNeto: currentDieselNeto,
      );

      if (state.isCalibrated) {
        calibratedCount++;
        calibratedCap += state.capacityLitros;
        totalCur += state.currentLitros;
        if (state.isLowFuelAlert) {
          lowFuelAlerts++;
        }
      }
    }

    final safePrice = (currentDieselNeto.isFinite && currentDieselNeto >= 0) ? currentDieselNeto : 0.0;
    final avgPercentage = calibratedCap > 0 ? (totalCur / calibratedCap) * 100.0 : 0.0;
    final moneyInTanks = totalCur * safePrice;
    final litersToFull = (calibratedCap - totalCur).clamp(0.0, double.infinity);
    final moneyToFull = litersToFull * safePrice;

    return FleetFuelSummary(
      totalVehicles: totalVehicles,
      calibratedVehicles: calibratedCount,
      totalFleetCapacityLitros: calibratedCap,
      totalFleetCurrentLitros: totalCur,
      fleetAveragePercentage: avgPercentage.isFinite ? avgPercentage : 0.0,
      totalMoneyInTanksClp: moneyInTanks.isFinite ? moneyInTanks : 0.0,
      litersToFullFleet: litersToFull.isFinite ? litersToFull : 0.0,
      moneyNeededToFullClp: moneyToFull.isFinite ? moneyToFull : 0.0,
      lowFuelAlertsCount: lowFuelAlerts,
    );
  }
}

