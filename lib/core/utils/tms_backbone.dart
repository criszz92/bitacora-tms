import 'package:cloud_firestore/cloud_firestore.dart';
import '../../features/admin/domain/models/company_config_model.dart';
import '../../features/admin/domain/models/incidencia_model.dart';
import '../../features/auth/domain/models/user_model.dart';
import '../../features/trips/domain/models/expense_model.dart';
import '../../features/trips/domain/models/shift_model.dart';
import '../../features/trips/domain/models/vehicle_model.dart';
import '../../features/trips/domain/models/trip_model.dart';

/// Columna Vertebral Única de Bitácora TMS (Single Source of Truth).
///
/// Centraliza la identidad de vehículos, formato canónico de rutas
/// (INICIO ➔ CLIENTE(S) ➔ DESTINO) y resolución dinámica de precios de diésel
/// y rendimiento real por camión/fecha, evitando cálculos divergentes por pantalla.
class TmsBackbone {
  /// Parsea de forma segura cualquier fecha proveniente de Firestore
  /// (Timestamp, String ISO-8601, DateTime o null) sin lanzar excepciones.
  static DateTime parseDate(dynamic val, {DateTime? fallback}) {
    if (val is Timestamp) return val.toDate();
    if (val is DateTime) return val;
    if (val is String && val.trim().isNotEmpty) {
      return DateTime.tryParse(val.trim()) ?? (fallback ?? DateTime.now());
    }
    return fallback ?? DateTime.now();
  }

  /// Parsea una fecha nullable de Firestore de forma segura.
  static DateTime? parseNullableDate(dynamic val) {
    if (val == null) return null;
    if (val is Timestamp) return val.toDate();
    if (val is DateTime) return val;
    if (val is String && val.trim().isNotEmpty) {
      return DateTime.tryParse(val.trim());
    }
    return null;
  }

  /// Normaliza una patente o identificador quitando guiones/espacios en mayúsculas.
  static String normalizePlate(String? raw) {
    if (raw == null) return '';
    return raw.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '').toUpperCase();
  }

  /// Normaliza el nombre de un punto/ubicación (colapsa espacios y unifica "//").
  /// Ej: "BASE //CASA" y "BASE//CASA" -> "BASE // CASA".
  static String normalizeLocation(String? raw) {
    if (raw == null) return '';
    var s = raw.trim().toUpperCase();
    if (s.isEmpty) return '';
    s = s.replaceAll(RegExp(r'\s*//\s*'), ' // ');
    s = s.replaceAll(RegExp(r'\s+'), ' ');
    return s;
  }

  /// Genera la ruta canónica única para TODO el proyecto:
  /// `INICIO ➔ CLIENTE(S) ➔ DESTINO`
  static String canonicalRoute(TripModel trip) {
    final start = normalizeLocation(trip.origin);
    final rawEnd = (trip.puntoDescarga != null && trip.puntoDescarga!.trim().isNotEmpty)
        ? trip.puntoDescarga!
        : trip.destination;
    final end = normalizeLocation(rawEnd);

    final List<String> intermediateClients = [];
    if (trip.paradasIntermedias != null && trip.paradasIntermedias!.isNotEmpty) {
      for (final stop in trip.paradasIntermedias!) {
        final sNorm = normalizeLocation(stop);
        if (sNorm.isNotEmpty && !intermediateClients.contains(sNorm)) {
          intermediateClients.add(sNorm);
        }
      }
    }

    final cNorm = normalizeLocation(trip.client);
    if (cNorm.isNotEmpty &&
        cNorm != 'RETIRO ANTICIPADO' &&
        cNorm != 'MANTENIMIENTO' &&
        cNorm != 'MOVIMIENTO INTERNO' &&
        cNorm != start &&
        cNorm != end &&
        !cNorm.contains('GENERICO') &&
        !cNorm.contains('GENÉRICO') &&
        !intermediateClients.contains(cNorm)) {
      intermediateClients.insert(0, cNorm);
    }

    final sLabel = start.isEmpty ? 'ORIGEN' : start;
    final eLabel = end.isEmpty ? 'DESTINO' : end;

    if (intermediateClients.isNotEmpty) {
      return '$sLabel ➔ ${intermediateClients.join(' / ')} ➔ $eLabel';
    }
    return '$sLabel ➔ $eLabel';
  }

  /// Resuelve un `vehicleId` o patente (ej. "VEH-..." o "JHBZ64" o "JH-BZ-64")
  /// al [VehicleModel] correspondiente, o null si no existe.
  static VehicleModel? findVehicle(String? idOrPlate, List<VehicleModel> vehicles) {
    if (idOrPlate == null || idOrPlate.trim().isEmpty) return null;
    final raw = idOrPlate.trim();
    final norm = normalizePlate(raw);

    for (final v in vehicles) {
      if (v.id == raw || normalizePlate(v.patente) == norm) {
        return v;
      }
    }
    return null;
  }

  /// Retorna el ID canónico del vehículo (`v.id`) para cruzar viajes y gastos
  /// sin importar si fueron guardados con `VEH-...` o con la patente.
  static String canonicalVehicleKey(String? idOrPlate, List<VehicleModel> vehicles) {
    final v = findVehicle(idOrPlate, vehicles);
    if (v != null) return v.id;
    final norm = normalizePlate(idOrPlate);
    return norm.isEmpty ? 'N/A' : norm;
  }

  /// Verifica si un `vehicleId` de viaje o gasto pertenece a un vehículo dado.
  static bool matchesVehicle(String? idOrPlate, VehicleModel vehicle) {
    if (idOrPlate == null || idOrPlate.trim().isEmpty) return false;
    final raw = idOrPlate.trim();
    return raw == vehicle.id || normalizePlate(raw) == normalizePlate(vehicle.patente);
  }

  /// Resuelve el precio base neto vigente por litro de diésel para un vehículo en una fecha (`CNT-009`).
  ///
  /// Preserva `CNT-041`: descuenta el IEPD **antes** de dividir por `(1 + ivaRate)` (Art. 15 D.L. 825),
  /// unificando el cálculo con `calculateExpenseTaxBreakdown`.
  ///
  /// Prioridad (de mayor a menor veracidad operativa):
  /// 1. Última carga real de combustible del mismo vehículo con `litros > 0` y `date <= refDate`.
  /// 2. Última carga real de combustible de la flota con `litros > 0` y `date <= refDate`.
  /// 3. Precio diésel neto configurado en [CompanyConfigModel] para el mes de [refDate].
  static double resolveDieselNetoPrice({
    required DateTime refDate,
    String? vehicleIdOrPlate,
    required List<VehicleModel> vehicles,
    required List<ExpenseModel> fuelExpenses,
    CompanyConfigModel? config,
    double? customUtmValue,
  }) {
    final targetKey = vehicleIdOrPlate != null
        ? canonicalVehicleKey(vehicleIdOrPlate, vehicles)
        : null;

    final validCharges = fuelExpenses.where((e) {
      return e.type.toLowerCase() == 'combustible' &&
          (e.litros ?? 0) > 0 &&
          e.amount > 0 &&
          !e.date.isAfter(refDate);
    }).toList()
      ..sort((a, b) => b.date.compareTo(a.date));

    double priceForCharge(ExpenseModel e) {
      final mKey = '${e.date.year}-${e.date.month.toString().padLeft(2, '0')}';
      final utmVal = customUtmValue ??
          config?.getUtmForMonth(mKey) ??
          CompanyConfigModel.defaultSeedValorUtm;
      final fiscal = config?.resolveFiscalParamsForDate(e.date);
      return resolveFuelBaseNetPricePerLiter(
        e,
        utmValue: utmVal,
        ivaRate: fiscal?.ivaRate ?? 0.19,
        iepdBaseUtmPorM3: fiscal?.iepdBaseUtmPorM3 ?? 1.5,
      );
    }

    // 1. Carga más reciente del mismo vehículo antes o igual a la fecha del viaje
    if (targetKey != null && targetKey != 'N/A') {
      for (final e in validCharges) {
        if (canonicalVehicleKey(e.vehicleId, vehicles) == targetKey) {
          return priceForCharge(e);
        }
      }
    }

    // 2. Carga más reciente de cualquier unidad de la empresa
    if (validCharges.isNotEmpty) {
      return priceForCharge(validCharges.first);
    }

    // 3. Configuración histórica mensual / base de la empresa
    if (config != null) {
      final monthKey =
          '${refDate.year}-${refDate.month.toString().padLeft(2, '0')}';
      return config.getDieselManualForMonth(monthKey) ?? config.precioDieselNeto;
    }

    return 800.0;
  }

  /// Calcula el precio base neto por litro (sin IVA y sin IEPD, Art. 15 D.L. 825 — `CNT-009` + `CNT-041`).
  /// Delega en la misma separación `baseBrutaAfecta = amount - iepdTotal` de `calculateExpenseTaxBreakdown`.
  static double resolveFuelBaseNetPricePerLiter(
    ExpenseModel e, {
    required double utmValue,
    double ivaRate = 0.19,
    double iepdBaseUtmPorM3 = 1.5,
  }) {
    final litros = e.litros ?? 0.0;
    if (litros <= 0) return 0.0;

    final effectiveDoc = e.effectiveTipoDocumento;
    final bool canClaimIva =
        effectiveDoc == ExpenseModel.docFacturaAfecta && !e.isExento;
    if (!canClaimIva) {
      return e.amount / litros;
    }

    final double grossFactor = 1.0 + (ivaRate > 0 ? ivaRate : 0.19);
    final double iepdTotal = (e.iepdFactura != null && e.iepdFactura! >= 0)
        ? e.iepdFactura!
        : (litros * (iepdBaseUtmPorM3 * utmValue / 1000.0));
    final double baseBrutaAfecta = (e.amount - iepdTotal).clamp(0.0, e.amount);
    final double iva = (e.customIva != null && e.customIva! > 0)
        ? e.customIva!
        : (baseBrutaAfecta - (baseBrutaAfecta / grossFactor));
    final double netBase = (baseBrutaAfecta - iva).clamp(0.0, e.amount);
    return netBase / litros;
  }

  /// Resuelve el rendimiento real vigente (Km/L) de un vehículo.
  /// Prioriza el rendimiento real medido entre estanques llenos (`ultimoRendimientoReal`),
  /// luego el esperado del camión (`rendimientoKmPorLitro`).
  static double resolveVehicleEfficiency(VehicleModel? vehicle) {
    if (vehicle != null) {
      if (vehicle.ultimoRendimientoReal != null &&
          vehicle.ultimoRendimientoReal! > 0.5) {
        return vehicle.ultimoRendimientoReal!;
      }
      if (vehicle.rendimientoKmPorLitro > 0.5) {
        return vehicle.rendimientoKmPorLitro;
      }
    }
    return 2.5;
  }

  /// Monto comisionable único de un viaje:
  /// Solo viajes operativos realizados (o preview de despacho si `includeUnfinishedPreview`);
  /// incluye valor base + extraCostos + sobreEstadia.
  static double tripCommissionableAmount(
    TripModel trip, {
    bool includeUnfinishedPreview = false,
  }) {
    final eligible = includeUnfinishedPreview
        ? trip.isOperativo
        : trip.isRealizadoOperativo;
    if (!eligible) return 0.0;
    return trip.value + (trip.extraCostos ?? 0.0) + (trip.sobreEstadia ?? 0.0);
  }

  /// Costo de mantenimiento por KM único:
  /// Prioriza el override específico del camión, o suma las reglas globales de la empresa.
  static double resolveMaintenanceCostPerKm(
    VehicleModel? vehicle,
    CompanyConfigModel config,
  ) {
    if (vehicle?.costoMantenimientoPorKm != null &&
        vehicle!.costoMantenimientoPorKm! > 0) {
      return vehicle.costoMantenimientoPorKm!;
    }
    double total = 0.0;
    for (final rule in config.maintenanceRules) {
      final cost = (rule['cost'] as num?)?.toDouble() ?? 0.0;
      final km = (rule['km'] as num?)?.toDouble() ?? 0.0;
      if (km > 0) total += (cost / km);
    }
    return total;
  }

  /// Cálculo único de viáticos para un conjunto de viajes de un chofer.
  /// Soporta `POR_VIAJE` y `POR_JORNADA` sin duplicar lógica en 7 pantallas.
  static ({double total, Map<String, double> perTrip}) calculateTripsViaticos({
    required List<TripModel> trips,
    required UserModel driver,
    required CompanyConfigModel config,
  }) {
    final Map<String, double> perTrip = {};
    double total = 0.0;
    final largo = driver.montoViaticoLargo ?? 10000.0;
    final local = driver.montoViaticoLocal ?? 6500.0;
    final threshold = config.umbralKilometrosViatico;

    if (config.tipoViatico == 'POR_VIAJE') {
      for (final t in trips) {
        if (t.isRealizadoOperativo) {
          final v = (t.totalKm ?? 0.0) >= threshold ? largo : local;
          perTrip[t.id] = v;
          total += v;
        } else {
          perTrip[t.id] = 0.0;
        }
      }
      return (total: total, perTrip: perTrip);
    }

    final Map<String, List<TripModel>> tripsByDay = {};
    for (final t in trips) {
      if (t.isRealizadoOperativo) {
        final dayKey = '${t.startDate.year}-${t.startDate.month}-${t.startDate.day}';
        tripsByDay.putIfAbsent(dayKey, () => []).add(t);
      } else {
        perTrip[t.id] = 0.0;
      }
    }

    for (final dayTrips in tripsByDay.values) {
      final existsLongTrip = dayTrips.any((t) => (t.totalKm ?? 0.0) >= threshold);
      final dayV = existsLongTrip ? largo : local;
      total += dayV;
      for (final t in dayTrips) {
        perTrip[t.id] = dayV / dayTrips.length;
      }
    }

    return (total: total, perTrip: perTrip);
  }

  /// Calcula el Road Master Score real (0-100) con regla única auditable:
  /// Base 100, -5 por incidencia mecánica/neumáticos/preventivo, -3 por carga Full Tank
  /// bajo 85% del rendimiento base del camión usado, -4 por desvío odómetro/GPS > 10%,
  /// -2 por >50 km sin justificar, +5 por excelencia (0 incidencias y >=15 viajes o >=10.000 km).
  static int calculateRoadMasterScore({
    required String idChofer,
    required DateTime periodoInicio,
    required DateTime periodoFin,
    required List<TripModel> trips,
    required List<ShiftModel> shifts,
    required List<ExpenseModel> fuelExpenses,
    required List<VehicleModel> vehicles,
    required List<IncidenciaModel> incidencias,
  }) {
    bool inPeriod(DateTime dt) => !dt.isBefore(periodoInicio) && !dt.isAfter(periodoFin);

    int score = 100;

    // 1. Incidencias del chofer en el período (tipo mecánica/neumáticos/preventivo)
    final driverIncidencias = incidencias.where((i) {
      if (i.idChofer != idChofer || !inPeriod(i.fecha)) return false;
      final t = i.tipo.toLowerCase().trim();
      return t.contains('mec') || t.contains('neum') || t.contains('prevent');
    }).toList();
    score -= driverIncidencias.length * 5;

    // 2. Penalización rendimiento multi-camión en cargas Full Tank
    for (final expense in fuelExpenses) {
      if (expense.idChofer != idChofer || !inPeriod(expense.date)) continue;
      if (expense.isFullTank != true) continue;
      if (expense.rendimientoTramo == null || expense.rendimientoTramo! <= 0) continue;

      final matchedVehicle =
          vehicles.where((v) => matchesVehicle(expense.vehicleId, v)).firstOrNull;
      if (matchedVehicle != null &&
          matchedVehicle.rendimientoKmPorLitro > 0 &&
          expense.rendimientoTramo! < (0.85 * matchedVehicle.rendimientoKmPorLitro)) {
        score -= 3;
      }
    }

    // 3. Desvío odómetro/GPS y kilómetros sin justificar en jornadas cerradas
    for (final shift in shifts) {
      if (shift.idChofer != idChofer || shift.status != 'Cerrada' || !inPeriod(shift.startTime)) {
        continue;
      }
      if ((shift.odometerVariationPercent ?? 0.0).abs() > 10.0) {
        score -= 4;
      }
      if ((shift.unregisteredKm ?? 0.0) > 50.0 &&
          (shift.unregisteredReason == null || shift.unregisteredReason!.trim().isEmpty)) {
        score -= 2;
      }
    }

    // 4. Bonificación por excelencia (0 incidencias y >=15 viajes o >=10.000 km)
    // Excluye viajes en curso, cancelados, borradores y programados.
    final driverTrips = trips
        .where((t) =>
            t.idChofer == idChofer &&
            TripModel.estadosRealizados.contains(t.status) &&
            inPeriod(t.startDate))
        .toList();
    final totalKm = driverTrips.fold<double>(0.0, (acc, t) => acc + (t.totalKm ?? 0.0));
    if (driverIncidencias.isEmpty && (driverTrips.length >= 15 || totalKm >= 10000.0)) {
      score += 5;
    }

    return score.clamp(0, 100);
  }

  /// Única fuente de verdad tributaria SII (D.L. 825 Art. 15, Art. 23, Ley 19.764 y Ley 18.502 / D.S. 311).
  ///
  /// - Preserva `CNT-041`: resta el IEPD **antes** de dividir por `(1 + ivaRate)`.
  /// - `CNT-003`: **Solo** `'FACTURA_AFECTA'` (con `!isExento`) genera IVA crédito fiscal y recuperación IEPD.
  ///   `'FACTURA_EXENTA'`, `'BOLETA'`, `'COMPROBANTE_PEAJE'` y `'SIN_DOC'` siempre retornan `ivaCredito = 0`.
  /// - `CNT-005`: Separa explícitamente `CAMION_PBV_GE_3860` (tramo Ley 19.764),
  ///   `AUXILIAR_GENSET` (100% IEPD bajo Art. 7° Ley 18.502 / D.S. 311) y
  ///   `VEHICULO_LIVIANO_LT_3860` (0% IEPD), priorizando `iepdFactura` y `customIva` si existen.
  static ExpenseTaxBreakdown calculateExpenseTaxBreakdown({
    required ExpenseModel expense,
    required double utmValue,
    required double pctRecupIepd,
    double ivaRate = 0.19,
    double iepdBaseUtmPorM3 = 1.5,
    VehicleModel? vehicle,
  }) {
    final double amount = expense.amount;
    final String typeLower = expense.type.trim().toLowerCase();
    final double grossFactor = 1.0 + (ivaRate > 0 ? ivaRate : 0.19);
    final bool isActivoFijo = typeLower.contains('activo') ||
        typeLower.contains('inversión') ||
        typeLower.contains('inversion') ||
        typeLower.contains('equipo');

    final String effectiveDoc = expense.effectiveTipoDocumento;
    final bool canClaimIvaCredit =
        effectiveDoc == ExpenseModel.docFacturaAfecta && !expense.isExento;

    if (isActivoFijo) {
      final double iva = !canClaimIvaCredit
          ? 0.0
          : ((expense.customIva != null && expense.customIva! > 0)
              ? expense.customIva!
              : (amount - (amount / grossFactor)));
      return ExpenseTaxBreakdown(
        netoOperativo: 0.0,
        ivaCredito: iva,
        iepdTotal: 0.0,
        recuperacionDiesel: 0.0,
        iepdNoRecuperable: 0.0,
        isActivoFijo: true,
      );
    }

    if (!canClaimIvaCredit || typeLower == 'peaje') {
      return ExpenseTaxBreakdown(
        netoOperativo: amount,
        ivaCredito: 0.0,
        iepdTotal: 0.0,
        recuperacionDiesel: 0.0,
        iepdNoRecuperable: 0.0,
        isActivoFijo: false,
      );
    }

    if (typeLower == 'combustible') {
      final String regimen = expense.resolveRegimenCombustible(vehicle: vehicle);
      final double lts = expense.litros ?? 0.0;
      final double iepdTotal = (expense.iepdFactura != null && expense.iepdFactura! >= 0)
          ? expense.iepdFactura!
          : (lts > 0 ? lts * (iepdBaseUtmPorM3 * utmValue / 1000.0) : 0.0);

      final double truckRatio =
          (pctRecupIepd > 1.0 ? pctRecupIepd / 100.0 : pctRecupIepd).clamp(0.0, 1.0);
      final double recupLey19764;
      final double recupAuxiliar;
      switch (regimen) {
        case ExpenseModel.regimenAuxiliarGenset:
          recupLey19764 = 0.0;
          recupAuxiliar = iepdTotal; // 100% Art. 7° Ley 18.502 / D.S. 311
          break;
        case ExpenseModel.regimenVehiculoLiviano:
          recupLey19764 = 0.0;
          recupAuxiliar = 0.0; // 0% para vehículos < 3.860 kg
          break;
        case ExpenseModel.regimenCamion:
        default:
          recupLey19764 = iepdTotal * truckRatio;
          recupAuxiliar = 0.0;
          break;
      }

      final double recuperacionDiesel = recupLey19764 + recupAuxiliar;
      final double iepdNoRecuperable =
          (iepdTotal - recuperacionDiesel).clamp(0.0, double.infinity);

      // CNT-041 PRESERVADO: restar IEPD ANTES de dividir por (1 + ivaRate)
      final double customIva = expense.customIva ?? 0.0;
      final double combustibleNetoReal;
      final double ivaCreditoCombustible;
      if (customIva <= 0) {
        final double baseBrutaAfecta =
            (amount - iepdTotal).clamp(0.0, double.infinity);
        combustibleNetoReal = baseBrutaAfecta / grossFactor;
        ivaCreditoCombustible = baseBrutaAfecta - combustibleNetoReal;
      } else {
        ivaCreditoCombustible = customIva;
        combustibleNetoReal =
            (amount - customIva - iepdTotal).clamp(0.0, double.infinity);
      }

      return ExpenseTaxBreakdown(
        netoOperativo: combustibleNetoReal + iepdNoRecuperable,
        ivaCredito: ivaCreditoCombustible,
        iepdTotal: iepdTotal,
        recuperacionDiesel: recuperacionDiesel,
        iepdNoRecuperable: iepdNoRecuperable,
        isActivoFijo: false,
        recuperacionLey19764: recupLey19764,
        recuperacionAuxiliarGenset: recupAuxiliar,
        regimenCombustible: regimen,
      );
    }

    final double ivaCredito;
    final double netoOperativo;
    if (expense.customIva != null && expense.customIva! > 0) {
      ivaCredito = expense.customIva!;
      netoOperativo = (amount - ivaCredito).clamp(0.0, amount);
    } else {
      netoOperativo = amount / grossFactor;
      ivaCredito = amount - netoOperativo;
    }

    return ExpenseTaxBreakdown(
      netoOperativo: netoOperativo,
      ivaCredito: ivaCredito,
      iepdTotal: 0.0,
      recuperacionDiesel: 0.0,
      iepdNoRecuperable: 0.0,
      isActivoFijo: false,
    );
  }
}

class ExpenseTaxBreakdown {
  final double netoOperativo;
  final double ivaCredito;
  final double iepdTotal;
  final double recuperacionDiesel;
  final double iepdNoRecuperable;
  final bool isActivoFijo;
  final double recuperacionLey19764;
  final double recuperacionAuxiliarGenset;
  final String? regimenCombustible;

  const ExpenseTaxBreakdown({
    required this.netoOperativo,
    required this.ivaCredito,
    required this.iepdTotal,
    required this.recuperacionDiesel,
    required this.iepdNoRecuperable,
    required this.isActivoFijo,
    this.recuperacionLey19764 = 0.0,
    this.recuperacionAuxiliarGenset = 0.0,
    this.regimenCombustible,
  });
}

