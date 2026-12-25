import '../../features/auth/domain/models/user_model.dart';
import '../../features/admin/domain/models/company_config_model.dart';
import '../../features/trips/domain/models/trip_model.dart';
import '../../features/admin/domain/models/analytics_models.dart';
import '../../features/trips/domain/models/expense_model.dart';
import '../../features/trips/domain/models/vehicle_model.dart';
import 'tms_backbone.dart';

class ChileanFinancialCalculator {
  /// Rótulo obligatorio Decisión #1 para UI y PDF de Remuneraciones (`CNT-019`).
  static const String preLiquidacionBanner =
      'PRE-LIQUIDACIÓN / ESTIMADOR DE COSTO LABORAL — USO INTERNO (NO REEMPLAZA LIQUIDACIÓN PREVIRED/LRE)';

  /// Rótulo obligatorio Decisión #1 para UI y PDF de Cierre Mensual / F29 (`CNT-019`).
  static const String borradorTributarioBanner =
      'BORRADOR TRIBUTARIO REFERENCIAL — VALIDAR CON CONTADOR ANTES DE DECLARAR EN SII';

  /// Determina si el contrato corresponde a Plazo Fijo / obra o faena (AFC trabajador = 0%, empleador = 3.0% — Ley 19.728, `CNT-019`).
  static bool isPlazoFijoContract(String? tipoContrato) {
    if (tipoContrato == null) return false;
    final lower = tipoContrato.trim().toLowerCase();
    return lower.contains('plazo fijo') || lower.contains('obra') || lower.contains('faena');
  }

  /// Normaliza la base imponible legal (`CNT-012`): jamás permite `'Sueldo Base'` ni excluye comisiones/gratificación.
  static String normalizeBaseImponible(String? raw) =>
      CompanyConfigModel.sanitizeBaseImponible(raw);

  /// Función pura única compartida Web↔APK para la participación (`[0.0, 1.0]`) de [driverUid] en [trip] (`CNT-013`).
  ///
  /// - Sin `tramosRelevo`: devuelve `1.0` solo si `trip.idChofer == driverUid`, si no `0.0`.
  /// - Con `tramosRelevo`: prorratea por km reales registrados de cada tramo sobre la suma total de km de los tramos
  ///   (o equitativo `1 / N` si la suma de km es `0`).
  /// - Garantiza matemáticamente que la suma de participaciones de todos los choferes es `<= 1.0` y nunca negativa.
  static double resolveDriverTripShare(TripModel trip, String driverUid) {
    final cleanUid = driverUid.trim();
    if (cleanUid.isEmpty) return 0.0;

    final relays = trip.tramosRelevo;
    if (relays == null || relays.isEmpty) {
      return trip.idChofer.trim() == cleanUid ? 1.0 : 0.0;
    }

    double extractLegKm(Map<String, dynamic> leg) {
      final raw = (leg['kmRecorridos'] as num?) ??
          (leg['kmTramo'] as num?) ??
          (leg['km'] as num?) ??
          (leg['kmTramoA'] as num?) ??
          (leg['kmTramoB'] as num?);
      final val = raw?.toDouble() ?? 0.0;
      return (val.isFinite && val > 0) ? val : 0.0;
    }

    String extractLegUid(Map<String, dynamic> leg) {
      return (leg['conductorId'] ?? leg['idChofer'] ?? leg['uid'] ?? '').toString().trim();
    }

    final validLegs = relays.where((leg) => extractLegUid(leg).isNotEmpty).toList();
    if (validLegs.isEmpty) {
      return trip.idChofer.trim() == cleanUid ? 1.0 : 0.0;
    }

    double totalLegsKm = 0.0;
    double driverKm = 0.0;
    int driverLegCount = 0;

    for (final leg in validLegs) {
      final km = extractLegKm(leg);
      totalLegsKm += km;
      if (extractLegUid(leg) == cleanUid) {
        driverKm += km;
        driverLegCount++;
      }
    }

    if (driverLegCount == 0) return 0.0;
    if (totalLegsKm > 0) {
      return (driverKm / totalLegsKm).clamp(0.0, 1.0);
    }
    return (driverLegCount / validLegs.length).clamp(0.0, 1.0);
  }

  /// Devuelve los KM atribuibles a [driverUid] en [trip] (evitando duplicar 100% KM entre choferes en un relevo).
  static double resolveDriverTripKm(TripModel trip, String driverUid) {
    final cleanUid = driverUid.trim();
    if (cleanUid.isEmpty) return 0.0;
    final relays = trip.tramosRelevo;
    if (relays != null && relays.isNotEmpty) {
      double kmSum = 0.0;
      bool found = false;
      for (final leg in relays) {
        final uid = (leg['conductorId'] ?? leg['idChofer'] ?? leg['uid'] ?? '').toString().trim();
        if (uid == cleanUid) {
          found = true;
          final raw = (leg['kmRecorridos'] as num?) ??
              (leg['kmTramo'] as num?) ??
              (leg['km'] as num?) ??
              (leg['kmTramoA'] as num?) ??
              (leg['kmTramoB'] as num?);
          final v = raw?.toDouble() ?? 0.0;
          if (v.isFinite && v > 0) kmSum += v;
        }
      }
      if (found) {
        return kmSum > 0 ? kmSum : ((trip.totalKm ?? 0.0) * resolveDriverTripShare(trip, cleanUid));
      }
      return 0.0;
    }
    return trip.idChofer.trim() == cleanUid ? (trip.totalKm ?? 0.0) : 0.0;
  }

  /// Resuelve la comisión atribuible a [driver] en [trip] aplicando `resolveDriverTripShare`
  /// y exigiendo `trip.isRealizadoOperativo` (salvo preview explícito) (`CNT-013`).
  static double resolveTripCommissionForDriver({
    required TripModel trip,
    required CompanyConfigModel config,
    required UserModel driver,
    double? tramoComisionFija,
    bool includeUnfinishedPreview = false,
  }) {
    final eligible = includeUnfinishedPreview
        ? trip.isOperativo
        : trip.isRealizadoOperativo;
    if (!eligible) return 0.0;
    final share = resolveDriverTripShare(trip, driver.uid);
    if (share <= 0.0) return 0.0;
    final fullCommission = resolveTripCommission(
      trip: trip,
      config: config,
      driver: driver,
      tramoComisionFija: tramoComisionFija,
      includeUnfinishedPreview: includeUnfinishedPreview,
    );
    return fullCommission * share;
  }

  /// Calcula pesos de prorrateo de nómina fija `[0.0, 1.0]` por conductor al filtrar por 1 vehículo (`CNT-022`).
  /// - Si un conductor operó viajes realizados en el mes, su costo fijo se prorratea según participación en [vehicle].
  /// - Si un conductor no tuvo viajes en el mes, solo se imputa `1.0` si tiene [vehicle] asignado habitualmente.
  static Map<String, double> computeDriverProrationForVehicle({
    required VehicleModel vehicle,
    required List<UserModel> allDrivers,
    required List<TripModel> allCompanyMonthlyTrips,
  }) {
    final weights = <String, double>{};
    for (final driver in allDrivers) {
      if (driver.rol != 'CHOFER') continue;
      double totalShares = 0.0;
      double vehicleShares = 0.0;
      for (final t in allCompanyMonthlyTrips) {
        if (!TripModel.estadosRealizados.contains(t.status)) continue;
        final share = resolveDriverTripShare(t, driver.uid);
        if (share <= 0.0) continue;
        totalShares += share;
        if (TmsBackbone.matchesVehicle(t.vehicleId, vehicle)) {
          vehicleShares += share;
        }
      }
      if (totalShares > 0.0) {
        weights[driver.uid] = (vehicleShares / totalShares).clamp(0.0, 1.0);
      } else if (TmsBackbone.matchesVehicle(driver.patenteAsignada, vehicle)) {
        weights[driver.uid] = 1.0;
      } else {
        weights[driver.uid] = 0.0;
      }
    }
    return weights;
  }

  /// Resuelve la comisión de un viaje aplicando la cascada unificada de 3 niveles + snapshot histórico:
  /// 1) Snapshot estampado en el viaje (`trip.comisionMontoCalculado`)
  /// 2) Monto fijo contratado en tramo (`tramoComisionFija > 0`)
  /// 3) Regla individual del conductor (`sin_comision` o `porcentaje_personalizado`)
  /// 4) Regla global de la empresa (`config.porcentajeComision`)
  static double resolveTripCommission({
    required TripModel trip,
    required CompanyConfigModel config,
    UserModel? driver,
    double? tramoComisionFija,
    bool includeUnfinishedPreview = false,
  }) {
    final eligible = includeUnfinishedPreview
        ? trip.isOperativo
        : trip.isRealizadoOperativo;
    if (!eligible) return 0.0;
    if (trip.comisionMontoCalculado != null) {
      return trip.comisionMontoCalculado!;
    }
    if (tramoComisionFija != null && tramoComisionFija > 0) {
      return tramoComisionFija;
    }
    if (driver?.tipoComision == 'sin_comision') {
      return 0.0;
    }
    final commissionable = TmsBackbone.tripCommissionableAmount(
      trip,
      includeUnfinishedPreview: includeUnfinishedPreview,
    );
    if (driver?.tipoComision == 'porcentaje_personalizado' &&
        driver?.porcentajeComisionPersonalizado != null) {
      return commissionable * (driver!.porcentajeComisionPersonalizado! / 100);
    }
    return commissionable * (config.porcentajeComision / 100);
  }

  /// Calcula el costo total para el empleador de un conductor específico en un mes (`CNT-012`, `CNT-013`, `CNT-019`, `CNT-022`).
  ///
  /// - Retira `'Imponer sobre Sueldo Base'` y toggles libres: impone siempre sobre la base legal (`Total Imponible`).
  /// - Usa `resolveDriverTripShare` para prorratear comisiones en relevos.
  /// - Respeta AFC Plazo Fijo (`0%` trabajador / `3.0%` empleador) vs Indefinido (`0.6%` / `2.4%`).
  static double calculateMonthlyEmployerCost({
    required UserModel driver,
    required CompanyConfigModel config,
    required List<TripModel> monthlyTrips,
    double fixedCostWeight = 1.0,
    DateTime? periodDate,
  }) {
    if (driver.rol != 'CHOFER') return 0;

    final weight = fixedCostWeight.clamp(0.0, 1.0);
    final effectiveDate = periodDate ??
        (monthlyTrips.isNotEmpty ? monthlyTrips.first.startDate : DateTime.now());
    final fiscalParams = config.resolveFiscalParamsForDate(effectiveDate);

    final sueldoBase = (driver.sueldoBase ?? config.sueldoMinimo) * weight;

    // 1. Comisión por Facturación (cascada 3 niveles + snapshot histórico + prorrateo relevos CNT-013)
    double comision = 0;
    final List<TripModel> driverViaticoTrips = [];
    for (final trip in monthlyTrips) {
      if (!trip.isRealizadoOperativo) continue;
      final share = resolveDriverTripShare(trip, driver.uid);
      if (share > 0) {
        comision += resolveTripCommissionForDriver(
          trip: trip,
          config: config,
          driver: driver,
        );
        // Viático devengado: asignar al chofer titular del viaje (o si no hay relevo)
        if (trip.idChofer == driver.uid || (trip.tramosRelevo == null || trip.tramosRelevo!.isEmpty)) {
          driverViaticoTrips.add(trip);
        }
      }
    }

    if (weight == 0.0 && comision == 0.0 && driverViaticoTrips.isEmpty) {
      return 0.0;
    }

    // 2. Gratificación Legal (siempre obligatoria según tope Art. 50 CT; sin toggles libres CNT-012)
    final topeGratificacion =
        ((config.sueldoMinimo * fiscalParams.gratificacionTopeMeses) / 12.0) * weight;
    final gratificacion = ((sueldoBase + comision) * 0.25).clamp(0.0, topeGratificacion);

    final totalImponible = sueldoBase + comision + gratificacion;

    // CNT-012: Base imponible legal obligatoria = Total Imponible (ignora legacy 'Sueldo Base')
    final baseParaLeyesSociales = totalImponible;

    // 3. Aportes Patronales Obligatorios (SIS, Mutual, AFC Empleador)
    final sis = baseParaLeyesSociales * (config.tasaSIS / 100.0);
    final mutual = baseParaLeyesSociales * (config.tasaMutual / 100.0);
    final esPlazoFijo = isPlazoFijoContract(driver.tipoContrato);
    final tasaAfcEmpleador = esPlazoFijo ? 0.03 : 0.024;
    final cesantia = baseParaLeyesSociales * tasaAfcEmpleador;

    // 4. Viáticos devengados por fecha de viaje (KPIs / Rentabilidad — Art. 41 CT)
    final viaticosTotales = TmsBackbone.calculateTripsViaticos(
      trips: driverViaticoTrips,
      driver: driver,
      config: config,
    ).total;

    // 5. Costo adicional si la empresa asume descuentos legales del trabajador
    double costoLeyesAsumidas = 0;
    if (driver.empresaAsumeLeyes == true) {
      final descuentoAFP = baseParaLeyesSociales * ((driver.tasaAFP ?? 10.58) / 100.0);
      final descuentoSalud = baseParaLeyesSociales * ((driver.tasaSalud ?? 7.0) / 100.0);
      final descuentoCesantiaTrabajador = esPlazoFijo ? 0.0 : (baseParaLeyesSociales * 0.006);
      costoLeyesAsumidas = descuentoAFP + descuentoSalud + descuentoCesantiaTrabajador;
    }

    return totalImponible + sis + mutual + cesantia + viaticosTotales + costoLeyesAsumidas;
  }

  /// Calcula la Pre-Liquidación v1 / Estimador de Costo Laboral interno (`CNT-012`, `CNT-013`, `CNT-015`, `CNT-019`).
  ///
  /// - Retira `'Imponer sobre Sueldo Base'` y toggles libres: impone siempre sobre Total Imponible legal.
  /// - Aplica AFC trabajador `0%` para contratos `Plazo Fijo` y `0.6%` para `Indefinido`.
  /// - Evita doble pago de viáticos (`CNT-015`): suma `(+) Viáticos pagados en el período` y
  ///   descuenta `(-) Viáticos ya transferidos` (impacto neto `$0` en el líquido a transferir de sueldo),
  ///   exponiendo por separado `Saldo Viáticos Pendiente` (informativo, sin sumar ni restar al líquido).
  static Map<String, dynamic> calculateDriverPayslip({
    required UserModel driver,
    required CompanyConfigModel config,
    required List<TripModel> monthlyTrips,
    double? viaticosYaPagados,
    double? viaticosPendientes,
    double colacion = 0.0,
    double movilizacion = 0.0,
    DateTime? periodDate,
  }) {
    if (driver.rol != 'CHOFER') return {};

    final effectiveDate = periodDate ??
        (monthlyTrips.isNotEmpty ? monthlyTrips.first.startDate : DateTime.now());
    final fiscalParams = config.resolveFiscalParamsForDate(effectiveDate);

    final sueldoBase = driver.sueldoBase ?? config.sueldoMinimo;

    // 1. Comisión con prorrateo único Web↔APK (`resolveDriverTripShare`, solo `isRealizadoOperativo`)
    double comision = 0;
    final List<TripModel> driverOwnedTrips = [];
    for (final trip in monthlyTrips) {
      if (!trip.isRealizadoOperativo) continue;
      final share = resolveDriverTripShare(trip, driver.uid);
      if (share > 0) {
        comision += resolveTripCommissionForDriver(
          trip: trip,
          config: config,
          driver: driver,
        );
        if (trip.idChofer == driver.uid || (trip.tramosRelevo == null || trip.tramosRelevo!.isEmpty)) {
          driverOwnedTrips.add(trip);
        }
      }
    }

    // 2. Gratificación Legal (Art. 50 CT — sin toggles libres CNT-012)
    final topeGratificacion = (config.sueldoMinimo * fiscalParams.gratificacionTopeMeses) / 12.0;
    final gratificacion = ((sueldoBase + comision) * 0.25).clamp(0.0, topeGratificacion);

    final double imponibleFijo = sueldoBase;
    final double imponibleVariable = comision + gratificacion;
    final double totalImponible = imponibleFijo + imponibleVariable;

    // CNT-012: Base imponible legal obligatoria (migra cualquier legacy 'Sueldo Base' a 'Total')
    final bool migratedLegacyBase = CompanyConfigModel.isLegacySueldoBaseMode(driver.baseImponible);
    final double baseParaLeyesSociales = totalImponible;

    // 3. Haberes No Imponibles (Art. 41 CT) + Viáticos sin doble pago (CNT-015)
    final double viaticosPagadosPeriodo =
        (viaticosYaPagados != null && viaticosYaPagados > 0) ? viaticosYaPagados : 0.0;
    final double viaticosYaTransferidos = viaticosPagadosPeriodo;
    final double saldoViaticosPendiente = viaticosPendientes != null
        ? viaticosPendientes.clamp(0.0, double.infinity)
        : (TmsBackbone.calculateTripsViaticos(
                  trips: driverOwnedTrips,
                  driver: driver,
                  config: config,
                ).total -
                viaticosPagadosPeriodo)
            .clamp(0.0, double.infinity);

    final double colacionSafe = colacion > 0 ? colacion : 0.0;
    final double movilizacionSafe = movilizacion > 0 ? movilizacion : 0.0;
    final double totalNoImponible = colacionSafe + movilizacionSafe + viaticosPagadosPeriodo;
    final double totalHaberes = totalImponible + totalNoImponible;

    // 4. Descuentos Legales Trabajador (siempre sobre base imponible legal; AFC 0% en Plazo Fijo — CNT-019)
    final bool esPlazoFijo = isPlazoFijoContract(driver.tipoContrato);
    final double tasaAfpPct = driver.tasaAFP ?? 10.58;
    final double tasaSaludPct = driver.tasaSalud ?? 7.0;
    final double tasaAfcTrabajadorPct = esPlazoFijo ? 0.0 : 0.6;
    final double tasaAfcEmpleadorPct = esPlazoFijo ? 3.0 : 2.4;

    final double descuentoAFP = baseParaLeyesSociales * (tasaAfpPct / 100.0);
    final double descuentoSalud = baseParaLeyesSociales * (tasaSaludPct / 100.0);
    final double descuentoCesantia = baseParaLeyesSociales * (tasaAfcTrabajadorPct / 100.0);
    final double descuentosLegales = descuentoAFP + descuentoSalud + descuentoCesantia;

    // Desglose transparente de descuentos derivados del imponible fijo vs variable
    final double tasaTotalTrabajador = (tasaAfpPct + tasaSaludPct + tasaAfcTrabajadorPct) / 100.0;
    final double descuentosSobreFijo = imponibleFijo * tasaTotalTrabajador;
    final double descuentosSobreVariable = imponibleVariable * tasaTotalTrabajador;

    // Aportes Empleador (informativos para Costo Laboral)
    final double aporteSisEmpleador = baseParaLeyesSociales * (config.tasaSIS / 100.0);
    final double aporteMutualEmpleador = baseParaLeyesSociales * (config.tasaMutual / 100.0);
    final double aporteAfcEmpleador = baseParaLeyesSociales * (tasaAfcEmpleadorPct / 100.0);

    // Cuadratura exacta del líquido a transferir:
    // (+X) Viáticos pagados en el período y (-X) Viáticos ya transferidos se anulan (impacto neto $0).
    // Si empresaAsumeLeyes == true, las leyes asumidas se reflejan explícitamente para mantener aritmética exacta.
    final double leyesAsumidasEmpleador =
        driver.empresaAsumeLeyes == true ? descuentosLegales : 0.0;
    final double totalDescuentos = descuentosLegales + viaticosYaTransferidos;
    final double liquidoAPago = totalHaberes + leyesAsumidasEmpleador - totalDescuentos;

    return {
      'Documento Rotulo': preLiquidacionBanner,
      'Sueldo Base': sueldoBase,
      'Comisiones': comision,
      'Gratificación Legal': gratificacion,
      'Imponible Fijo': imponibleFijo,
      'Imponible Variable': imponibleVariable,
      'Total Imponible': totalImponible,
      'Colación (No Imponible)': colacionSafe,
      'Movilización (No Imponible)': movilizacionSafe,
      'Viáticos pagados en el período': viaticosPagadosPeriodo,
      'Viáticos (No Imponible)': viaticosPagadosPeriodo,
      'Total No Imponible': totalNoImponible,
      'Total Haberes': totalHaberes,
      'AFP': descuentoAFP,
      'Tasa AFP (%)': tasaAfpPct,
      'Salud': descuentoSalud,
      'Tasa Salud (%)': tasaSaludPct,
      'Seguro Cesantía (Trabajador)': descuentoCesantia,
      'Tasa AFC Trabajador (%)': tasaAfcTrabajadorPct,
      'Descuentos Legales': descuentosLegales,
      'Descuentos Sobre Fijo': descuentosSobreFijo,
      'Descuentos Sobre Variable': descuentosSobreVariable,
      'Viáticos ya transferidos': viaticosYaTransferidos,
      'Total Descuentos': totalDescuentos,
      'Leyes Asumidas Empleador': leyesAsumidasEmpleador,
      'Sueldo Líquido': liquidoAPago,
      'Saldo Viáticos Pendiente': saldoViaticosPendiente,
      'Base Imponible Usada': baseParaLeyesSociales,
      'Base Imponible Tipo': CompanyConfigModel.baseImponibleLegal,
      'Base Imponible Migrada': migratedLegacyBase,
      'Es Plazo Fijo': esPlazoFijo,
      'Aporte SIS Empleador': aporteSisEmpleador,
      'Aporte Mutual Empleador': aporteMutualEmpleador,
      'Aporte AFC Empleador': aporteAfcEmpleador,
      'Tasa AFC Empleador (%)': tasaAfcEmpleadorPct,
    };
  }

  /// Calcula el resumen financiero consolidado para la empresa con análisis tributario F29 y Fuente de Verdad.
  static Map<String, double> calculateCompanySummary({
    required List<UserModel> allDrivers,
    required List<TripModel> monthlyTrips,
    required List<dynamic> directExpenses,
    required CompanyConfigModel config,
    List<VehicleModel>? vehicles,
    double? customUtmValue,
    double? customDieselValue,
    double? customRemanenteAnterior,
    DateTime? periodDate,
    Map<String, double>? driverProrationWeights,
  }) {
    final DateTime effectivePeriodDate = periodDate ??
        (monthlyTrips.isNotEmpty
            ? monthlyTrips.first.startDate
            : (directExpenses.isNotEmpty && directExpenses.first is ExpenseModel
                ? (directExpenses.first as ExpenseModel).date
                : DateTime.now()));
    final fiscalParams = config.resolveFiscalParamsForDate(effectivePeriodDate);
    final double ivaRate = fiscalParams.ivaRate > 0 ? fiscalParams.ivaRate : 0.19;
    final double iepdBaseUtmPorM3 =
        fiscalParams.iepdBaseUtmPorM3 > 0 ? fiscalParams.iepdBaseUtmPorM3 : 1.5;

    // 1. Ingresos Operacionales Netos (Facturación pura de viajes, sin IVA)
    double totalIngresosNetos = 0;
    double totalKmFlota = 0;
    int totalViajesRealizados = 0;
    final Map<String, double> kmPorVehiculo = {};

    for (final trip in monthlyTrips) {
      if (trip.isRealizadoOperativo) {
        totalIngresosNetos += trip.value + (trip.extraCostos ?? 0) + (trip.sobreEstadia ?? 0);
        totalViajesRealizados++;
      }
      if (TripModel.estadosRealizados.contains(trip.status)) {
        final km = (trip.totalKm ?? 0);
        totalKmFlota += km;
        if (trip.vehicleId != null) {
          kmPorVehiculo[trip.vehicleId!] = (kmPorVehiculo[trip.vehicleId!] ?? 0) + km;
        }
      }
    }

    final double ivaDebito = totalIngresosNetos * ivaRate;

    // 2. Mantenimiento Teórico según KM (Personalizado por camión o global)
    double costoGlobalMantenimientoPorKm = 0.0;
    for (var rule in config.maintenanceRules) {
      final cost = (rule['cost'] as num?)?.toDouble() ?? 0;
      final km = (rule['km'] as num?)?.toDouble() ?? 1;
      if (km > 0) costoGlobalMantenimientoPorKm += (cost / km);
    }

    double provisionMantenimientoTeorica = 0.0;
    if (vehicles != null && vehicles.isNotEmpty) {
      for (final v in vehicles) {
        double kmUnidad = 0.0;
        for (final trip in monthlyTrips) {
          if (TripModel.estadosRealizados.contains(trip.status) &&
              TmsBackbone.matchesVehicle(trip.vehicleId, v)) {
            kmUnidad += (trip.totalKm ?? 0.0);
          }
        }
        final costoKm = TmsBackbone.resolveMaintenanceCostPerKm(v, config);
        provisionMantenimientoTeorica += (kmUnidad * costoKm);
      }
    } else {
      provisionMantenimientoTeorica = totalKmFlota * costoGlobalMantenimientoPorKm;
    }

    // 3. Gastos Reales Pagados y Desglose Tributario SII (Fuente de Verdad única en TmsBackbone)
    final double utmToUse = customUtmValue ?? config.valorUTM;
    // CNT-004: sin fallback forzado a 80% cuando el tramo no está configurado o es 0%.
    final double porcentajeRecup = config.resolveLey19764Ratio(effectivePeriodDate);
    final List<VehicleModel> vehicleList = vehicles ?? const [];

    double totalDesembolsoGastosBrutos = 0;
    double totalGastosOperativosNetos = 0;
    double totalIvaCreditoGastos = 0;
    double litrosDieselReales = 0;
    double recuperacionDiesel = 0;
    double recuperacionLey19764 = 0;
    double recuperacionAuxiliarGenset = 0;
    double totalGastosRealesMantenimiento = 0;
    double totalPeajesExentos = 0;

    for (final rawExpense in directExpenses) {
      final ExpenseModel expense = rawExpense as ExpenseModel;
      final double amount = expense.amount;
      final String typeLower = expense.type.trim().toLowerCase();
      final bool isMaintenance = typeLower.contains('manten') ||
          typeLower.contains('taller') ||
          typeLower.contains('repuesto');

      totalDesembolsoGastosBrutos += amount;

      final matchedVehicle = TmsBackbone.findVehicle(expense.vehicleId, vehicleList);
      final tax = TmsBackbone.calculateExpenseTaxBreakdown(
        expense: expense,
        utmValue: utmToUse,
        pctRecupIepd: porcentajeRecup,
        ivaRate: ivaRate,
        iepdBaseUtmPorM3: iepdBaseUtmPorM3,
        vehicle: matchedVehicle,
      );

      // CNT-023: Fondo de mantenimiento siempre en base NETA (homogénea con provisión $/km)
      if (isMaintenance) {
        totalGastosRealesMantenimiento += tax.netoOperativo;
      }

      totalIvaCreditoGastos += tax.ivaCredito;
      if (!tax.isActivoFijo) {
        totalGastosOperativosNetos += tax.netoOperativo;
      }
      if (typeLower == 'peaje' ||
          expense.effectiveTipoDocumento == ExpenseModel.docComprobantePeaje) {
        totalPeajesExentos += amount;
      } else if (typeLower == 'combustible') {
        litrosDieselReales += expense.litros ?? 0.0;
        recuperacionDiesel += tax.recuperacionDiesel;
        recuperacionLey19764 += tax.recuperacionLey19764;
        recuperacionAuxiliarGenset += tax.recuperacionAuxiliarGenset;
      }
    }

    // 4. Costos de Personal (con prorrateo por vehículo CNT-022 y relevos CNT-013)
    double totalCostosPersonal = 0;
    for (final driver in allDrivers) {
      if (driver.isDriverRosterMember) {
        final double weight = driverProrationWeights != null
            ? (driverProrationWeights[driver.uid] ?? 0.0)
            : 1.0;
        final driverTrips = monthlyTrips
            .where((t) => resolveDriverTripShare(t, driver.uid) > 0)
            .toList();
        totalCostosPersonal += calculateMonthlyEmployerCost(
          driver: driver,
          config: config,
          monthlyTrips: driverTrips,
          fixedCostWeight: weight,
          periodDate: effectivePeriodDate,
        );
      }
    }

    // 5. Ley 19.764: Beneficio Diésel (acumulado por carga desde TmsBackbone)

    // 6. Liquidación Tributaria F29 (Fuente de Verdad SII)
    final double ppmObligatorio = totalIngresosNetos * (config.tasaPPM / 100.0);
    final double remanenteAnterior = customRemanenteAnterior ?? config.remanenteCreditoFiscalAcumulado;
    final double balanceIva = ivaDebito - totalIvaCreditoGastos - recuperacionDiesel - remanenteAnterior;

    double ivaAPagarFinal = 0.0;
    double nuevoRemanenteFavor = 0.0;

    if (balanceIva > 0) {
      ivaAPagarFinal = balanceIva;
      nuevoRemanenteFavor = 0.0;
    } else {
      ivaAPagarFinal = 0.0;
      nuevoRemanenteFavor = balanceIva.abs();
    }

    final double totalF29Pagar = ivaAPagarFinal + ppmObligatorio;

    // 7. Bloques Ejecutivos
    final double resultadoOperacionalNeto = totalIngresosNetos - totalGastosOperativosNetos - totalCostosPersonal;
    final double margenOperacionalPct = totalIngresosNetos > 0 ? (resultadoOperacionalNeto / totalIngresosNetos) * 100 : 0.0;

    final double totalIngresosBrutosCobrados = totalIngresosNetos * (1.0 + ivaRate);
    // Caja con IVA (Bruta): Se cobra con IVA y se paga F29 (incluye el IVA débito neto y PPM)
    final double flujoCajaRealBolsillo = totalIngresosBrutosCobrados - totalDesembolsoGastosBrutos - totalCostosPersonal - totalF29Pagar;
    final double margenNetoCajaPct = totalIngresosBrutosCobrados > 0 ? (flujoCajaRealBolsillo / totalIngresosBrutosCobrados) * 100 : 0.0;

    // Caja SIN IVA (Pura Operación / Exenta de distorsión IVA):
    // Ingresos Netos - Gastos Operacionales Netos - Costos Personal - PPM
    final double flujoCajaSinIva = totalIngresosNetos - totalGastosOperativosNetos - totalCostosPersonal - ppmObligatorio;
    final double margenCajaSinIvaPct = totalIngresosNetos > 0 ? (flujoCajaSinIva / totalIngresosNetos) * 100 : 0.0;

    final double saldoFondoMantenimiento = provisionMantenimientoTeorica - totalGastosRealesMantenimiento;

    return {
      'ingresosNetos': totalIngresosNetos,
      'gastosNetos': totalGastosOperativosNetos,
      'costosPersonal': totalCostosPersonal,
      'resultadoOperacional': resultadoOperacionalNeto,
      'margenOperacional': margenOperacionalPct,
      'ivaDebito': ivaDebito,
      'ivaCredito': totalIvaCreditoGastos,
      'recuperacionDiesel': recuperacionDiesel,
      'recuperacionLey19764': recuperacionLey19764,
      'recuperacionAuxiliarGenset': recuperacionAuxiliarGenset,
      'ley19764SinConfigurar': config.ley19764SinConfigurar ? 1.0 : 0.0,
      'remanenteAnterior': remanenteAnterior,
      'nuevoRemanenteFavor': nuevoRemanenteFavor,
      'ppmObligatorio': ppmObligatorio,
      'ivaNetoPagar': ivaAPagarFinal,
      'totalF29Pagar': totalF29Pagar,
      'ingresosBrutos': totalIngresosBrutosCobrados,
      'gastosBrutos': totalDesembolsoGastosBrutos,
      'flujoCajaReal': flujoCajaRealBolsillo,
      'margenNetoCaja': margenNetoCajaPct,
      'flujoCajaSinIva': flujoCajaSinIva,
      'margenCajaSinIva': margenCajaSinIvaPct,
      'mantenimientoTeoricoKm': provisionMantenimientoTeorica,
      'mantenimientoRealEjecutado': totalGastosRealesMantenimiento,
      'saldoFondoMantenimiento': saldoFondoMantenimiento,
      'costoMantenimientoPorKmGlobal': costoGlobalMantenimientoPorKm,
      'litrosDiesel': litrosDieselReales,
      'totalPeajesExentos': totalPeajesExentos,
      'totalKmFlota': totalKmFlota,
      'totalViajes': totalViajesRealizados.toDouble(),
      'precioDieselNeto': customDieselValue ?? config.precioDieselNeto,
      'ingresos': totalIngresosNetos,
      'gastoTotalReal': totalDesembolsoGastosBrutos + totalCostosPersonal,
      'utilidadReal': resultadoOperacionalNeto,
    };
  }

  /// Calcula la rentabilidad desglosada por ruta con desglose quirúrgico de costos.
  static List<RouteProfitability> calculateRouteProfitability({
    required List<TripModel> allTrips,
    required List<ExpenseModel> allExpenses,
    required List<UserModel> allDrivers,
    required CompanyConfigModel config,
    List<VehicleModel> vehicles = const [],
    DateTime? periodDate,
  }) {
    final realizedTrips = allTrips
        .where((t) => TripModel.estadosRealizados.contains(t.status))
        .toList();
    if (realizedTrips.isEmpty) return [];

    final DateTime effectivePeriodDate = periodDate ?? realizedTrips.first.startDate;
    final fiscalParams = config.resolveFiscalParamsForDate(effectivePeriodDate);
    final double ivaRate = fiscalParams.ivaRate > 0 ? fiscalParams.ivaRate : 0.19;
    final double iepdBaseUtmPorM3 =
        fiscalParams.iepdBaseUtmPorM3 > 0 ? fiscalParams.iepdBaseUtmPorM3 : 1.5;
    final String routeMonthKey =
        '${effectivePeriodDate.year}-${effectivePeriodDate.month.toString().padLeft(2, '0')}';
    final double routeUtm = config.getUtmForMonth(routeMonthKey);

    final Map<String, double> vehicleTotalKm = {};
    final Map<String, double> vehicleDieselNetCost = {};
    final Map<String, double> vehicleGenericTollsCost = {}; 
    final Map<String, double> directTripTolls = {};

    for (final trip in realizedTrips) {
      final vid = TmsBackbone.canonicalVehicleKey(trip.vehicleId, vehicles);
      vehicleTotalKm[vid] = (vehicleTotalKm[vid] ?? 0) + (trip.totalKm ?? 0);
    }

    // CNT-004: sin fallback forzado a 80% cuando falta tramo o está en 0%.
    final double pctRecupRoute = config.resolveLey19764Ratio(effectivePeriodDate);

    for (final exp in allExpenses) {
      final vid = TmsBackbone.canonicalVehicleKey(exp.vehicleId, vehicles);
      final typeLower = exp.type.toLowerCase();
      final matchedVehicle = TmsBackbone.findVehicle(exp.vehicleId, vehicles);
      final tax = TmsBackbone.calculateExpenseTaxBreakdown(
        expense: exp,
        utmValue: routeUtm,
        pctRecupIepd: pctRecupRoute,
        ivaRate: ivaRate,
        iepdBaseUtmPorM3: iepdBaseUtmPorM3,
        vehicle: matchedVehicle,
      );
      if (typeLower == 'combustible') {
        vehicleDieselNetCost[vid] = (vehicleDieselNetCost[vid] ?? 0) + tax.netoOperativo;
      } else if (typeLower == 'peaje') {
        if (exp.tripId != null && exp.tripId!.isNotEmpty) {
          directTripTolls[exp.tripId!] = (directTripTolls[exp.tripId!] ?? 0) + tax.netoOperativo;
        } else {
          vehicleGenericTollsCost[vid] = (vehicleGenericTollsCost[vid] ?? 0) + tax.netoOperativo;
        }
      }
    }

    final Map<String, double> driverDailyValue = {};
    final Map<String, int> tripsPerDriverDay = {};
    final Map<String, double> tripViaticos = {};

    for (final driver in allDrivers) {
      if (driver.isDriverRosterMember) {
        final driverTrips = realizedTrips
            .where((t) => resolveDriverTripShare(t, driver.uid) > 0)
            .toList();
        
        final Set<String> uniqueDays = {};
        for (final t in driverTrips) {
          DateTime current = DateTime(t.startDate.year, t.startDate.month, t.startDate.day);
          final rawEnd = t.endDate ?? t.startDate;
          final endD = DateTime(rawEnd.year, rawEnd.month, rawEnd.day);
          // CNT-018: guarda estricta endDate < startDate + avance calendario inmune a DST
          final effectiveEnd = endD.isBefore(current) ? current : endD;
          while (!current.isAfter(effectiveEnd)) {
            final dayKey = "${driver.uid}_${current.year}-${current.month}-${current.day}";
            uniqueDays.add(dayKey);
            tripsPerDriverDay[dayKey] = (tripsPerDriverDay[dayKey] ?? 0) + 1;
            current = DateTime(current.year, current.month, current.day + 1);
          }
        }
        
        final ownedTrips = driverTrips
            .where((t) => t.idChofer == driver.uid || (t.tramosRelevo == null || t.tramosRelevo!.isEmpty))
            .toList();
        final viaticoCalc = TmsBackbone.calculateTripsViaticos(
          trips: ownedTrips,
          driver: driver,
          config: config,
        );
        final double totalViaticos = viaticoCalc.total;
        viaticoCalc.perTrip.forEach((tid, val) {
          tripViaticos[tid] = (tripViaticos[tid] ?? 0.0) + val;
        });
        
        final totalUniqueDays = uniqueDays.length;
        final dMonthlyCost = calculateMonthlyEmployerCost(
          driver: driver,
          config: config,
          monthlyTrips: driverTrips,
          periodDate: effectivePeriodDate,
        );
        
        double totalComisiones = 0;
        for (final t in driverTrips) {
          if (t.isRealizadoOperativo) {
            totalComisiones += resolveTripCommissionForDriver(
              trip: t,
              config: config,
              driver: driver,
            );
          }
        }
        
        double fixedCost = (dMonthlyCost - totalComisiones - totalViaticos).clamp(0.0, double.infinity);
        
        driverDailyValue[driver.uid] = totalUniqueDays > 0 ? (fixedCost / totalUniqueDays) : fixedCost;
      }
    }

    final driverById = {for (final d in allDrivers) d.uid: d};
    final Map<String, List<Map<String, double>>> routeStats = {};

    for (final trip in realizedTrips) {
      final routeKey = TmsBackbone.canonicalRoute(trip);
      final vid = TmsBackbone.canonicalVehicleKey(trip.vehicleId, vehicles);
      final matchedVehicle = TmsBackbone.findVehicle(trip.vehicleId, vehicles);
      final tripKm = trip.totalKm ?? 0;
      
      final truckTotalKm = vehicleTotalKm[vid] ?? 0;
      double fuelNetCost = 0;
      if (truckTotalKm > 0) {
        fuelNetCost = ((vehicleDieselNetCost[vid] ?? 0) / truckTotalKm) * tripKm;
      }

      double tollsCost = 0;
      tollsCost += (directTripTolls[trip.id] ?? 0);
      if (truckTotalKm > 0) {
        tollsCost += ((vehicleGenericTollsCost[vid] ?? 0) / truckTotalKm) * tripKm;
      }

      // A) Costo Fijo (Valor Día Exacto, inmune a DST y endDate < startDate — CNT-018)
      double baseSalaryCost = 0;
      DateTime current = DateTime(trip.startDate.year, trip.startDate.month, trip.startDate.day);
      final rawEnd = trip.endDate ?? trip.startDate;
      final endD = DateTime(rawEnd.year, rawEnd.month, rawEnd.day);
      final effectiveEnd = endD.isBefore(current) ? current : endD;
      while (!current.isAfter(effectiveEnd)) {
        final dayKey = "${trip.idChofer}_${current.year}-${current.month}-${current.day}";
        final tripsOnThisDay = tripsPerDriverDay[dayKey] ?? 1;
        baseSalaryCost += (driverDailyValue[trip.idChofer] ?? 0) / tripsOnThisDay;
        current = DateTime(current.year, current.month, current.day + 1);
      }

      // B) Costo Variable (Comisión prorrateada entre participantes del viaje — CNT-013)
      double commissionCost = 0.0;
      if (trip.tramosRelevo != null && trip.tramosRelevo!.isNotEmpty) {
        for (final d in allDrivers) {
          if (d.rol != 'CHOFER') continue;
          final share = resolveDriverTripShare(trip, d.uid);
          if (share > 0) {
            commissionCost += resolveTripCommissionForDriver(
              trip: trip,
              config: config,
              driver: d,
            );
          }
        }
      } else {
        commissionCost = resolveTripCommission(
          trip: trip,
          config: config,
          driver: driverById[trip.idChofer],
        );
      }

      // C) Viáticos (0 si no es operativo)
      double viatico = tripViaticos[trip.id] ?? 0.0;

      double personalCost = baseSalaryCost + commissionCost;
      final effectiveMaintPerKm = TmsBackbone.resolveMaintenanceCostPerKm(matchedVehicle, config);
      double maintenanceCost = tripKm * effectiveMaintPerKm;

      final facturableTotal = trip.isRealizadoOperativo
          ? (trip.value + (trip.extraCostos ?? 0) + (trip.sobreEstadia ?? 0))
          : 0.0;
      routeStats.putIfAbsent(routeKey, () => []).add({
        'income': facturableTotal,
        'fuel': fuelNetCost,
        'tolls': tollsCost,
        'viatico': viatico,
        'personal': personalCost,
        'maintenance': maintenanceCost,
        'km': tripKm,
      });
    }

    final List<RouteProfitability> results = [];
    routeStats.forEach((route, trips) {
      double totalIncome = 0;
      double totalFuel = 0;
      double totalTolls = 0;
      double totalViaticos = 0;
      double totalPersonal = 0;
      double totalMaintenance = 0;
      double totalKm = 0;

      for (final t in trips) {
        totalIncome += t['income']!;
        totalFuel += t['fuel']!;
        totalTolls += t['tolls']!;
        totalViaticos += t['viatico']!;
        totalPersonal += t['personal']!;
        totalMaintenance += t['maintenance']!;
        totalKm += t['km'] ?? 0;
      }

      final netMargin = totalIncome - totalFuel - totalTolls - totalViaticos - totalPersonal - totalMaintenance;
      final marginPct = totalIncome > 0 ? (netMargin / totalIncome) * 100 : 0.0;

      results.add(RouteProfitability(
        route: route,
        tripCount: trips.length,
        totalKm: totalKm,
        totalIncome: totalIncome,
        totalFuelCost: totalFuel,
        totalTolls: totalTolls,
        totalViaticos: totalViaticos,
        totalPersonal: totalPersonal,
        totalMaintenance: totalMaintenance,
        netMargin: netMargin,
        marginPercentage: marginPct,
      ));
    });

    results.sort((a, b) => b.netMargin.compareTo(a.netMargin));
    return results;
  }

  /// Calcula en tiempo real si un servicio de transporte propuesto es rentable (`CNT-009`, `CNT-021`):
  /// - Modela el combustible con SII Art. 15 D.L. 825: `Costo Efectivo = Base Neta + IEPD no recuperable`.
  /// - Separa estrictamente el desglose operacional neto (`costoNetoTotal + utilidadNeta == tarifaNeta`)
  ///   del flujo informativo de IVA (traslación).
  /// - Aplica `tarifaMinimaSugerida = costoSinComision / (1 - margenObjetivo - tasaComision)` con guarda `m + c < 1`.
  /// - Calcula `cpk = costoNetoTotal / kmTotal` (costo por kilómetro real, separado de `tarifaPorKm`).
  static Map<String, double> calculateTripQuote({
    required UserModel driver,
    required VehicleModel vehicle,
    required CompanyConfigModel config,
    required double kmPosicionamiento,
    required double kmRuta,
    required double tarifaPropuesta,
    required double precioDieselNeto,
    required double peajes,
    required double viaticoManual,
    required int diasViaje,
    required double margenObjetivo, // porcentaje, ej. 25.0
    bool idaYVuelta = false,
    double? customUtmValue,
    DateTime? periodDate,
  }) {
    final DateTime quoteDate = periodDate ?? DateTime.now();
    final quoteFiscalParams = config.resolveFiscalParamsForDate(quoteDate);
    final double ivaRate = quoteFiscalParams.ivaRate > 0 ? quoteFiscalParams.ivaRate : 0.19;
    final double iepdBaseUtmPorM3 =
        quoteFiscalParams.iepdBaseUtmPorM3 > 0 ? quoteFiscalParams.iepdBaseUtmPorM3 : 1.5;
    final String quoteMonthKey =
        '${quoteDate.year}-${quoteDate.month.toString().padLeft(2, '0')}';
    final double utmToUse = customUtmValue ?? config.getUtmForMonth(quoteMonthKey);

    // 1. KM total y peajes efectivos
    final double kmRutaEfectivo = idaYVuelta ? (kmRuta * 2) : kmRuta;
    final double kmTotal = kmPosicionamiento + kmRutaEfectivo;
    final double peajesEfectivo = idaYVuelta ? (peajes * 2) : peajes;

    // 2. Combustible bajo Art. 15 D.L. 825 + Ley 19.764 (`CNT-009`)
    // En surtidor: Precio Bruto = Precio Base Neto * (1 + IVA) + IEPD.
    // Costo operacional neto real = Combustible Base Neto + IEPD no recuperable.
    final double rendimiento = TmsBackbone.resolveVehicleEfficiency(vehicle);
    final double litrosConsumidos = rendimiento > 0 ? (kmTotal / rendimiento) : 0.0;
    final double combustibleBaseNeto = litrosConsumidos * precioDieselNeto;
    final double iepdTotal = litrosConsumidos * (iepdBaseUtmPorM3 * utmToUse / 1000.0);
    final double pctRecup = ExpenseModel.isLightVehicleForIepd(vehicle)
        ? 0.0
        : config.resolveLey19764Ratio(quoteDate);
    final double recuperacionLey19764 = iepdTotal * pctRecup;
    final double iepdNoRecuperable = (iepdTotal - recuperacionLey19764).clamp(0.0, iepdTotal);
    final double costoEfectivoCombustible = combustibleBaseNeto + iepdNoRecuperable;

    final double creditoIvaCombustible = combustibleBaseNeto * ivaRate;
    final double combustibleBruto = combustibleBaseNeto + creditoIvaCombustible + iepdTotal;

    // 3. Flujo IVA separado (Informativo — Traslación, NO altera utilidad neta operacional — CNT-021)
    final double ivaDebito = tarifaPropuesta * ivaRate;
    final double ivaNetoTraslacion = ivaDebito - creditoIvaCombustible;
    final double totalFacturaCliente = tarifaPropuesta + ivaDebito;

    // 4. Comisión efectiva del conductor (respeta sin_comision y porcentaje_personalizado — CNT-013 / CNT-021)
    final double pctComisionEfectivo;
    if (driver.tipoComision == 'sin_comision') {
      pctComisionEfectivo = 0.0;
    } else if (driver.tipoComision == 'porcentaje_personalizado' &&
        driver.porcentajeComisionPersonalizado != null) {
      pctComisionEfectivo = driver.porcentajeComisionPersonalizado!.clamp(0.0, 100.0);
    } else {
      pctComisionEfectivo = config.porcentajeComision.clamp(0.0, 100.0);
    }
    final double comision = tarifaPropuesta * (pctComisionEfectivo / 100.0);

    // 5. Mantenimiento (Fuente única TmsBackbone)
    final double costoMantenimientoPorKm = TmsBackbone.resolveMaintenanceCostPerKm(vehicle, config);
    final double mantenimiento = kmTotal * costoMantenimientoPorKm;

    // 6. Costo fijo del chofer (prorrateo diario)
    final double costoMensualFijo = calculateMonthlyEmployerCost(
      driver: driver,
      config: config,
      monthlyTrips: const [],
      periodDate: quoteDate,
    );
    final double costoFijoDiario =
        config.diasLaboralesMes > 0 ? (costoMensualFijo / config.diasLaboralesMes) : 0.0;
    final double costoFijoChofer = costoFijoDiario * diasViaje;

    // 7. Costos Operacionales Netos y Utilidad Neta (cuadratura exacta: costoNetoTotal + utilidadNeta == tarifaPropuesta)
    final double costoSinComision = costoEfectivoCombustible +
        peajesEfectivo +
        viaticoManual +
        mantenimiento +
        costoFijoChofer;
    final double costoNetoTotal = costoSinComision + comision;
    final double utilidadNeta = tarifaPropuesta - costoNetoTotal;

    // 8. Indicadores exactos (`cpk` = Costo/KM, separado de `tarifaPorKm` = Ingreso/KM — CNT-021)
    final double margenPorcentaje =
        tarifaPropuesta > 0 ? (utilidadNeta / tarifaPropuesta) * 100.0 : 0.0;
    final double tarifaPorKm = kmTotal > 0 ? (tarifaPropuesta / kmTotal) : 0.0;
    final double cpk = kmTotal > 0 ? (costoNetoTotal / kmTotal) : 0.0;

    // 9. Tarifa mínima sugerida exacta: costoSinComision / (1 - m - c), con guarda m + c < 1 (`CNT-021`)
    final double mRatio = margenObjetivo / 100.0;
    final double cRatio = pctComisionEfectivo / 100.0;
    final double denominador = 1.0 - mRatio - cRatio;
    final bool tarifaMinimaInviable = denominador <= 0.0001;
    final double tarifaMinimaSugerida =
        tarifaMinimaInviable ? 0.0 : (costoSinComision / denominador);

    return {
      'kmTotal': kmTotal,
      'litrosConsumidos': litrosConsumidos,
      'combustibleNeto': combustibleBaseNeto,
      'iepdTotal': iepdTotal,
      'iepdNoRecuperable': iepdNoRecuperable,
      'costoEfectivoCombustible': costoEfectivoCombustible,
      'combustibleBruto': combustibleBruto,
      'creditoIvaCombustible': creditoIvaCombustible,
      'ivaDebito': ivaDebito,
      'ivaNetoTraslacion': ivaNetoTraslacion,
      'totalFacturaCliente': totalFacturaCliente,
      'pctComisionEfectivo': pctComisionEfectivo,
      'comision': comision,
      'mantenimiento': mantenimiento,
      'costoFijoChofer': costoFijoChofer,
      'recuperacionLey19764': recuperacionLey19764,
      'costoSinComision': costoSinComision,
      'costoNetoTotal': costoNetoTotal,
      'costoTotalReal': costoNetoTotal,
      'utilidadNeta': utilidadNeta,
      'margenNetoReal': utilidadNeta,
      'margenPorcentaje': margenPorcentaje,
      'tarifaPorKm': tarifaPorKm,
      'cpk': cpk,
      'tarifaMinimaSugerida': tarifaMinimaSugerida,
      'tarifaMinimaInviable': tarifaMinimaInviable ? 1.0 : 0.0,
    };
  }
}
