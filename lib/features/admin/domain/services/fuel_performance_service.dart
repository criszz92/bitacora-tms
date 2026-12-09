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
  final String? auxIdentifier;
  final double auxCapacityLitros;
  final double auxCurrentLitros;
  final double auxPercentage;
  final double auxAutonomyHours;
  final bool auxLowFuelAlert;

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
    this.auxIdentifier,
    this.auxCapacityLitros = 0.0,
    this.auxCurrentLitros = 0.0,
    this.auxPercentage = 0.0,
    this.auxAutonomyHours = 0.0,
    this.auxLowFuelAlert = false,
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
  /// Calcula el estado del estanque auxiliar (Genset / Frío) en horas y litros,
  /// incluso para semirremolques que no tienen calibración de estanque principal.
  static ({
    double capacityLitros,
    double currentLitros,
    double percentage,
    double autonomyHours,
    bool lowFuelAlert,
  }) calculateAuxiliaryTankMetrics({
    required VehicleModel vehicle,
    required List<ExpenseModel> vehicleExpenses,
  }) {
    if (!vehicle.tieneEquipoAuxiliar) {
      return (
        capacityLitros: 0.0,
        currentLitros: 0.0,
        percentage: 0.0,
        autonomyHours: 0.0,
        lowFuelAlert: false,
      );
    }
    final auxCap = (vehicle.capacidadEstanqueAuxiliar ?? 200.0) > 0
        ? (vehicle.capacidadEstanqueAuxiliar ?? 200.0)
        : 200.0;
    final consumoHr = vehicle.consumoHoraAuxiliar > 0 ? vehicle.consumoHoraAuxiliar : 2.5;
    final ultHorometro = vehicle.ultimoLlenadoHorometroAux ?? 0.0;
    final curHorometro = vehicle.horometroActualAuxiliar ?? ultHorometro;
    final horasUso = (curHorometro >= ultHorometro) ? (curHorometro - ultHorometro) : 0.0;
    final baseFecha = vehicle.ultimoLlenadoFecha ?? DateTime(2020);

    final auxExpenses = vehicleExpenses
        .where((e) => e.type.toLowerCase() == 'combustible' && e.destinoCombustible == 'AUXILIAR')
        .toList();
    double auxCargas = 0.0;
    for (final exp in auxExpenses) {
      if (exp.date.isAfter(baseFecha) && !exp.isFullTank) {
        auxCargas += (exp.litros ?? 0.0);
      }
    }

    final auxConsumo = horasUso * consumoHr;
    double auxCur = (auxCap + auxCargas) - auxConsumo;
    if (auxCur < 0) auxCur = 0;
    if (auxCur > auxCap) auxCur = auxCap;
    final auxPct = auxCap > 0 ? (auxCur / auxCap) * 100.0 : 0.0;
    final auxAutonomy = consumoHr > 0 ? (auxCur / consumoHr) : 0.0;
    final auxLow = auxCur <= (auxCap * 0.2);

    return (
      capacityLitros: auxCap,
      currentLitros: auxCur,
      percentage: auxPct,
      autonomyHours: auxAutonomy,
      lowFuelAlert: auxLow,
    );
  }

  /// Calcula el estado dinámico del estanque de un camión en memoria (costo cero en Firebase)
  static TankState calculateVehicleTankState({
    required VehicleModel vehicle,
    required List<ExpenseModel> vehicleExpenses,
    required double currentOdometer,
    required double currentDieselNeto,
  }) {
    final capacity = vehicle.capacidadEstanqueLitros > 0 ? vehicle.capacidadEstanqueLitros : 600.0;
    final expectedRendimiento = vehicle.rendimientoKmPorLitro > 0 ? vehicle.rendimientoKmPorLitro : 2.5;
    final auxMetrics = calculateAuxiliaryTankMetrics(
      vehicle: vehicle,
      vehicleExpenses: vehicleExpenses,
    );

    // Si nunca se ha realizado una calibración "Full Tank"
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
        auxIdentifier: vehicle.identificadorAuxiliar ?? vehicle.tipoEquipoAuxiliar,
        auxCapacityLitros: auxMetrics.capacityLitros,
        auxCurrentLitros: auxMetrics.currentLitros,
        auxPercentage: auxMetrics.percentage,
        auxAutonomyHours: auxMetrics.autonomyHours,
        auxLowFuelAlert: auxMetrics.lowFuelAlert,
      );
    }

    // 1. Filtrar gastos de combustible del camión posteriores al último Full Tank
    final baseKm = vehicle.ultimoLlenadoKm!;
    final baseFecha = vehicle.ultimoLlenadoFecha ?? DateTime(2020);

    // Cargas parciales (no full) realizadas después del último full
    double cargasParcialesLitros = 0.0;
    double? ultimoRendimientoReal;

    // Buscamos gastos de combustible asociados al camión
    final fuelExpenses = vehicleExpenses
        .where((e) =>
            e.type.toLowerCase() == 'combustible' &&
            (e.destinoCombustible == 'CAMION' || e.destinoCombustible == null))
        .toList();

    fuelExpenses.sort((a, b) => b.date.compareTo(a.date));

    // Si hay cargas con rendimiento calculado, tomamos el más reciente
    for (final exp in fuelExpenses) {
      if (exp.rendimientoTramo != null && exp.rendimientoTramo! > 0) {
        ultimoRendimientoReal = exp.rendimientoTramo;
        break;
      }
    }
    ultimoRendimientoReal ??= vehicle.ultimoRendimientoReal;

    double? lastComputerL100km = vehicle.ultimoComputadorAbordoL100km;
    for (final exp in fuelExpenses) {
      if (exp.onboardComputerL100km != null && exp.onboardComputerL100km! > 0) {
        lastComputerL100km = exp.onboardComputerL100km;
        break;
      }
    }

    double? factorCorreccion = vehicle.factorCorreccionComputador;
    if (ultimoRendimientoReal != null && lastComputerL100km != null && lastComputerL100km > 0) {
      final compKmPorLitro = 100.0 / lastComputerL100km;
      factorCorreccion = double.parse((ultimoRendimientoReal / compKmPorLitro).toStringAsFixed(3));
    }

    for (final exp in fuelExpenses) {
      if (exp.date.isAfter(baseFecha) && !exp.isFullTank) {
        cargasParcialesLitros += (exp.litros ?? 0.0);
      }
    }

    // 2. Kilómetros recorridos desde el último Full Tank
    final kmRecorridos = (currentOdometer >= baseKm) ? (currentOdometer - baseKm) : 0.0;

    // Rendimiento a utilizar (si tenemos rendimiento real medido reciente, lo ponderamos)
    final rendimientoEfectivo = (ultimoRendimientoReal != null && ultimoRendimientoReal > 0)
        ? (ultimoRendimientoReal * 0.7 + expectedRendimiento * 0.3)
        : expectedRendimiento;

    final litrosConsumidos = kmRecorridos / rendimientoEfectivo;
    
    // Litros actuales = Capacidad a tope + Cargas intermedias - Consumo
    double litrosActuales = (capacity + cargasParcialesLitros) - litrosConsumidos;
    if (litrosActuales < 0) litrosActuales = 0;
    if (litrosActuales > capacity) litrosActuales = capacity;

    final percentage = (litrosActuales / capacity) * 100.0;
    final autonomyKm = litrosActuales * rendimientoEfectivo;
    final isLowFuel = litrosActuales <= vehicle.litrosReservaAlerta;
    final fuelValue = litrosActuales * currentDieselNeto;

    // 3. Generador Auxiliar (Reefer / Genset) calculado desde auxMetrics
    return TankState(
      vehicleId: vehicle.id,
      patente: vehicle.patente,
      isCalibrated: true,
      capacityLitros: capacity,
      currentLitros: litrosActuales,
      percentage: percentage,
      estimatedAutonomyKm: autonomyKm,
      isLowFuelAlert: isLowFuel,
      lastRealRendimiento: ultimoRendimientoReal,
      expectedRendimiento: expectedRendimiento,
      rendimientoEfectivo: rendimientoEfectivo,
      fuelValueClp: fuelValue,
      onboardComputerL100km: lastComputerL100km,
      factorCorreccion: factorCorreccion,
      hasAuxiliary: vehicle.tieneEquipoAuxiliar,
      auxIdentifier: vehicle.identificadorAuxiliar ?? vehicle.tipoEquipoAuxiliar,
      auxCapacityLitros: auxMetrics.capacityLitros,
      auxCurrentLitros: auxMetrics.currentLitros,
      auxPercentage: auxMetrics.percentage,
      auxAutonomyHours: auxMetrics.autonomyHours,
      auxLowFuelAlert: auxMetrics.lowFuelAlert,
    );
  }

  /// Calcula el consolidado macro de combustible EXCLUSIVAMENTE para unidades motorizadas (`isTractocamion`).
  /// Los semirremolques nunca contaminan la capacidad, promedio ni déficit del estanque principal.
  static FleetFuelSummary calculateFleetSummary({
    required List<VehicleModel> vehicles,
    required List<ExpenseModel> allExpenses,
    required double currentDieselNeto,
  }) {
    final motorized = vehicles.where((v) => v.isTractocamion).toList();
    int totalVehicles = motorized.length;
    int calibratedCount = 0;
    double totalCap = 0;
    double totalCur = 0;
    int lowFuelAlerts = 0;

    for (final v in motorized) {
      final vExpenses = allExpenses.where((e) => e.vehicleId == v.id || e.vehicleId == v.patente).toList();
      final state = calculateVehicleTankState(
        vehicle: v,
        vehicleExpenses: vExpenses,
        currentOdometer: v.currentOdometer,
        currentDieselNeto: currentDieselNeto,
      );

      totalCap += state.capacityLitros;

      if (state.isCalibrated) {
        calibratedCount++;
        totalCur += state.currentLitros;
        if (state.isLowFuelAlert) {
          lowFuelAlerts++;
        }
      }
    }

    final avgPercentage = totalCap > 0 ? (totalCur / totalCap) * 100.0 : 0.0;
    final moneyInTanks = totalCur * currentDieselNeto;
    final litersToFull = (totalCap - totalCur).clamp(0.0, double.infinity);
    final moneyToFull = litersToFull * currentDieselNeto;

    return FleetFuelSummary(
      totalVehicles: totalVehicles,
      calibratedVehicles: calibratedCount,
      totalFleetCapacityLitros: totalCap,
      totalFleetCurrentLitros: totalCur,
      fleetAveragePercentage: avgPercentage,
      totalMoneyInTanksClp: moneyInTanks,
      litersToFullFleet: litersToFull,
      moneyNeededToFullClp: moneyToFull,
      lowFuelAlertsCount: lowFuelAlerts,
    );
  }
}

