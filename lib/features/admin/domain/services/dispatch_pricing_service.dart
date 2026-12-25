import '../../../../core/utils/chilean_financial_calculator.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../../trips/domain/services/route_tariff_baseline_service.dart';
import '../models/client_tariff_model.dart';
import '../models/company_config_model.dart';

/// Nivel de alerta de margen para la tarifa ingresada en Despacho Central.
enum DispatchMarginAlertLevel {
  none,
  warning,
  negative,
}

/// Referencia complementaria del tarifario del cliente o del histórico de viajes del corredor.
class DispatchPricingReference {
  final String source; // 'Tarifario' | 'Histórico'
  final double amount;
  final String label;
  final double? lastTripAmount;
  final DateTime? lastTripDate;
  final int? tripCount;
  final String? tramoId;

  const DispatchPricingReference({
    required this.source,
    required this.amount,
    required this.label,
    this.lastTripAmount,
    this.lastTripDate,
    this.tripCount,
    this.tramoId,
  });
}

/// Resultado determinista y auditable de rentabilidad y sugerencia de tarifa (API-First).
/// Reutiliza `ChileanFinancialCalculator.calculateTripQuote` para garantizar 100% de paridad
/// matemática con el Cotizador de Rutas.
class DispatchPricingResult {
  final double kmEstimados;
  final double rendimientoKmPorLitro;
  final bool usaPromedioFlota;
  final double precioDieselNeto;
  final double margenObjetivoPct;
  final double pctComisionEfectivo;
  final bool comisionEsFijaTramo;
  final String comisionTipoAplicado;
  final double? comisionPorcentajeAplicado;
  final String comisionChipLabel;

  final double litrosConsumidos;
  final double dieselBaseNeto;
  final double iepdNoRecuperable;
  final double dieselEfectivo;
  final double dieselAuxiliar;
  final double peajes;
  final double comisionChofer;
  final double desgasteFlota;
  final double costoMantenimientoPorKm;
  final double costoFijoChofer;
  final double viaticoManual;

  final double costoSinComision;
  final double costoDirectoTotal;
  final double tarifaIngresada;
  final double margenNeto;
  final double margenPorcentaje;
  final double cpk;

  final double puntoEquilibrio;
  final double tarifaSugeridaPorCostos;
  final bool tarifaSugeridaInviable;
  final double tarifaSugerida;
  final String sugerenciaFuente; // 'Costos + Margen' | 'Tarifario' | 'Histórico' | 'Sin datos'

  final double comisionEnSugerida;
  final double costoDirectoEnSugerida;
  final double margenProyectadoEnSugerida;
  final double margenPctEnSugerida;

  final DispatchPricingReference? reference;
  final DispatchMarginAlertLevel alertLevel;
  final String? alertMessage;

  const DispatchPricingResult({
    required this.kmEstimados,
    required this.rendimientoKmPorLitro,
    required this.usaPromedioFlota,
    required this.precioDieselNeto,
    required this.margenObjetivoPct,
    required this.pctComisionEfectivo,
    required this.comisionEsFijaTramo,
    required this.comisionTipoAplicado,
    required this.comisionPorcentajeAplicado,
    required this.comisionChipLabel,
    required this.litrosConsumidos,
    required this.dieselBaseNeto,
    required this.iepdNoRecuperable,
    required this.dieselEfectivo,
    required this.dieselAuxiliar,
    required this.peajes,
    required this.comisionChofer,
    required this.desgasteFlota,
    required this.costoMantenimientoPorKm,
    required this.costoFijoChofer,
    required this.viaticoManual,
    required this.costoSinComision,
    required this.costoDirectoTotal,
    required this.tarifaIngresada,
    required this.margenNeto,
    required this.margenPorcentaje,
    required this.cpk,
    required this.puntoEquilibrio,
    required this.tarifaSugeridaPorCostos,
    required this.tarifaSugeridaInviable,
    required this.tarifaSugerida,
    required this.sugerenciaFuente,
    required this.comisionEnSugerida,
    required this.costoDirectoEnSugerida,
    required this.margenProyectadoEnSugerida,
    required this.margenPctEnSugerida,
    this.reference,
    this.alertLevel = DispatchMarginAlertLevel.none,
    this.alertMessage,
  });

  bool get hasSuggestion => !tarifaSugeridaInviable && tarifaSugerida > 0.0;
  int get tarifaSugeridaClp => tarifaSugerida.round();
  bool get isBelowBreakEven =>
      tarifaIngresada > 0.0 && puntoEquilibrio > 0.0 && tarifaIngresada < (puntoEquilibrio - 0.5);
  bool get hasNegativeMargin => tarifaIngresada > 0.0 && margenNeto < -0.5;
  bool get isHealthyMargin =>
      tarifaIngresada > 0.0 && !hasNegativeMargin && !isBelowBreakEven && margenPorcentaje >= 10.0;
}

/// Motor puro y determinista de Sugerencia de Valor y Rentabilidad Proyectada (API-First).
///
/// - Desacoplado de Flutter y de Firestore (0 lecturas, 0 listeners).
/// - Delega el núcleo financiero directamente en [ChileanFinancialCalculator.calculateTripQuote]
///   para asegurar 100% de paridad matemática con el Cotizador.
/// - Cuando aún no hay unidad asignada, calcula el promedio real de la flota motorizada activa
///   (`isUnidadMotorizadaActiva`) excluyendo siempre semirremolques y unidades dadas de baja.
class DispatchPricingService {
  static String _normalizeToken(String raw) {
    return raw
        .trim()
        .toLowerCase()
        .replaceAll('á', 'a')
        .replaceAll('à', 'a')
        .replaceAll('ä', 'a')
        .replaceAll('é', 'e')
        .replaceAll('è', 'e')
        .replaceAll('ë', 'e')
        .replaceAll('í', 'i')
        .replaceAll('ì', 'i')
        .replaceAll('ï', 'i')
        .replaceAll('ó', 'o')
        .replaceAll('ò', 'o')
        .replaceAll('ö', 'o')
        .replaceAll('ú', 'u')
        .replaceAll('ù', 'u')
        .replaceAll('ü', 'u')
        .replaceAll('ñ', 'n')
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Resuelve el rendimiento (km/L), desgaste ($/km) y vehículo efectivo para el cálculo.
  /// Si [selectedVehicle] es nulo, calcula el promedio ponderado simple de las unidades
  /// motorizadas activas (`isUnidadMotorizadaActiva`), excluyendo semirremolques y bajas.
  static ({
    VehicleModel effectiveVehicle,
    double efficiencyKmPerL,
    double maintenanceCostPerKm,
    bool isFleetAverage,
  }) resolveEffectiveVehicle({
    required VehicleModel? selectedVehicle,
    required List<VehicleModel> fleetVehicles,
    required CompanyConfigModel config,
  }) {
    if (selectedVehicle != null) {
      final eff = TmsBackbone.resolveVehicleEfficiency(selectedVehicle).clamp(0.5, 25.0);
      final maint = TmsBackbone.resolveMaintenanceCostPerKm(selectedVehicle, config);
      return (
        effectiveVehicle: selectedVehicle,
        efficiencyKmPerL: eff,
        maintenanceCostPerKm: maint,
        isFleetAverage: false,
      );
    }

    final activeMotorized = fleetVehicles.where((v) => v.isUnidadMotorizadaActiva).toList();
    if (activeMotorized.isEmpty) {
      final fallbackMaint = TmsBackbone.resolveMaintenanceCostPerKm(null, config);
      final synthetic = VehicleModel(
        id: '__fleet_default__',
        idEmpresa: config.idEmpresa,
        patente: 'FLOTA',
        rendimientoKmPorLitro: 2.5,
        costoMantenimientoPorKm: fallbackMaint > 0 ? fallbackMaint : null,
      );
      return (
        effectiveVehicle: synthetic,
        efficiencyKmPerL: 2.5,
        maintenanceCostPerKm: fallbackMaint,
        isFleetAverage: true,
      );
    }

    double sumEff = 0.0;
    double sumMaint = 0.0;
    bool allLight = true;
    for (final v in activeMotorized) {
      sumEff += TmsBackbone.resolveVehicleEfficiency(v).clamp(0.5, 25.0);
      sumMaint += TmsBackbone.resolveMaintenanceCostPerKm(v, config);
      if (!ExpenseModel.isLightVehicleForIepd(v)) {
        allLight = false;
      }
    }

    final avgEff = (sumEff / activeMotorized.length).clamp(0.5, 25.0);
    final avgMaint = sumMaint / activeMotorized.length;

    final synthetic = VehicleModel(
      id: '__fleet_avg__',
      idEmpresa: config.idEmpresa,
      patente: 'FLOTA_AVG',
      subtipoVehiculo: allLight ? 'Camioneta / Escolta' : 'Tractocamión',
      rendimientoKmPorLitro: avgEff,
      costoMantenimientoPorKm: avgMaint > 0 ? avgMaint : null,
    );
    return (
      effectiveVehicle: synthetic,
      efficiencyKmPerL: avgEff,
      maintenanceCostPerKm: avgMaint,
      isFleetAverage: true,
    );
  }

  /// Busca una referencia complementaria de tarifa desde:
  /// 1) El tarifario contratado del cliente (coincidencia de tramo en memoria).
  /// 2) El histórico reciente de viajes del tenant (último valor y moda ponderada de `RouteTariffBaselineService`).
  static DispatchPricingReference? resolveComplementaryReference({
    required List<ClientTariffModel> clients,
    required List<TripModel> historicalTrips,
    Map<String, RouteTariffStats>? precomputedBaseline,
    String? selectedClientId,
    String? selectedTramoId,
    required String mandante,
    required String origin,
    required String clientPlanta,
    required String destination,
  }) {
    final normOrig = _normalizeToken(origin);
    final normPlanta = _normalizeToken(clientPlanta);
    final normDest = _normalizeToken(destination);
    final normMandante = _normalizeToken(mandante);

    // 1) Coincidencia en Tarifario del Cliente (si el usuario está en modo manual o sin tramo elegido,
    //    o también para mostrar respaldo cuando la ruta manual coincide con un tramo contratado).
    if (clients.isNotEmpty && (normDest.isNotEmpty || normPlanta.isNotEmpty)) {
      final candidateClients = selectedClientId != null && selectedClientId.trim().isNotEmpty
          ? clients.where((c) => c.id == selectedClientId).toList()
          : clients.where((c) {
              if (normMandante.isEmpty && normPlanta.isEmpty) return true;
              final normRazon = _normalizeToken(c.razonSocial);
              return (normMandante.isNotEmpty &&
                      (normRazon == normMandante ||
                          normRazon.contains(normMandante) ||
                          normMandante.contains(normRazon))) ||
                  (normPlanta.isNotEmpty &&
                      (normRazon == normPlanta ||
                          normRazon.contains(normPlanta) ||
                          normPlanta.contains(normRazon)));
            }).toList();

      ContractedRouteTariff? bestTramo;
      ClientTariffModel? bestClient;
      int bestScore = 0;

      for (final c in candidateClients) {
        for (final t in c.tramosContratados) {
          if (t.tarifaFlete <= 0) continue;
          if (selectedTramoId != null && t.id == selectedTramoId) {
            // El tramo ya está seleccionado directamente; buscamos mejor una referencia histórica
            // complementaria, salvo que devolvamos este al final si no hay histórico.
            continue;
          }
          final tOrig = _normalizeToken(t.origen);
          final tPlanta = _normalizeToken(t.clientePlanta);
          final tDest = _normalizeToken(t.destino);

          int score = 0;
          if (normDest.isNotEmpty && tDest.isNotEmpty && (tDest == normDest || tDest.contains(normDest) || normDest.contains(tDest))) {
            score += 4;
          }
          if (normPlanta.isNotEmpty && tPlanta.isNotEmpty && (tPlanta == normPlanta || tPlanta.contains(normPlanta) || normPlanta.contains(tPlanta))) {
            score += 3;
          }
          if (normOrig.isNotEmpty && tOrig.isNotEmpty && (tOrig == normOrig || tOrig.contains(normOrig) || normOrig.contains(tOrig))) {
            score += 3;
          }

          // Exigir al menos destino + (origen o planta) para evitar falsas coincidencias amplias
          final matchedCorridor = score >= 7 || (normOrig.isEmpty && score >= 7) || (normPlanta.isEmpty && score >= 7);
          if (matchedCorridor && score > bestScore) {
            bestScore = score;
            bestTramo = t;
            bestClient = c;
          }
        }
      }

      if (bestTramo != null && bestClient != null) {
        return DispatchPricingReference(
          source: 'Tarifario',
          amount: bestTramo.tarifaFlete,
          label: '${bestClient.razonSocial} · ${bestTramo.nombreTramo}',
          tramoId: bestTramo.id,
        );
      }
    }

    // 2) Coincidencia histórica desde viajes recientes del tenant (0 lecturas extra)
    if (historicalTrips.isNotEmpty && (normPlanta.isNotEmpty || normDest.isNotEmpty)) {
      final baseline = precomputedBaseline ?? RouteTariffBaselineService.buildRouteBaseline(historicalTrips);
      final stats = RouteTariffBaselineService.getSuggestedStats(
        mandante: mandante.isNotEmpty ? mandante : clientPlanta,
        origin: origin,
        client: clientPlanta.isNotEmpty ? clientPlanta : mandante,
        destination: destination,
        baseline: baseline,
      );

      // Buscar también el último viaje histórico coincidente por fecha descendente
      TripModel? latestMatch;
      for (final trip in historicalTrips) {
        if (!trip.isOperativo || trip.value <= 0 || trip.isRetiroAnticipado) continue;
        final tClient = _normalizeToken(trip.client);
        final tMandante = _normalizeToken(trip.mandante);
        final tDest = _normalizeToken(
          (trip.puntoDescarga != null && trip.puntoDescarga!.trim().isNotEmpty)
              ? trip.puntoDescarga!
              : trip.destination,
        );
        final tOrig = _normalizeToken(trip.origin);

        final clientMatches = (normPlanta.isNotEmpty &&
                (tClient == normPlanta || tMandante == normPlanta)) ||
            (normMandante.isNotEmpty &&
                (tMandante == normMandante || tClient == normMandante));
        final destMatches = normDest.isEmpty ||
            (tDest.isNotEmpty && (tDest == normDest || tDest.contains(normDest) || normDest.contains(tDest)));
        final origMatches = normOrig.isEmpty ||
            tOrig.isEmpty ||
            tOrig == normOrig ||
            tOrig.contains(normOrig) ||
            normOrig.contains(tOrig);

        if (clientMatches && destMatches && origMatches) {
          if (latestMatch == null || trip.startDate.isAfter(latestMatch.startDate)) {
            latestMatch = trip;
          }
        }
      }

      if (stats != null && stats.suggestedTariff > 0) {
        return DispatchPricingReference(
          source: 'Histórico',
          amount: stats.suggestedTariff,
          label: stats.totalTrips > 1
              ? 'Histórico (${stats.totalTrips} viajes)'
              : 'Último viaje histórico',
          lastTripAmount: latestMatch?.value,
          lastTripDate: latestMatch?.startDate,
          tripCount: stats.totalTrips,
        );
      }

      if (latestMatch != null && latestMatch.value > 0) {
        return DispatchPricingReference(
          source: 'Histórico',
          amount: latestMatch.value,
          label: 'Último viaje histórico',
          lastTripAmount: latestMatch.value,
          lastTripDate: latestMatch.startDate,
          tripCount: 1,
        );
      }
    }

    // 3) Si hay un tramo contratado seleccionado explícitamente, conservarlo como referencia secundaria
    if (selectedClientId != null && selectedTramoId != null) {
      final client = clients.where((c) => c.id == selectedClientId).firstOrNull;
      final tramo = client?.tramosContratados.where((t) => t.id == selectedTramoId).firstOrNull;
      if (client != null && tramo != null && tramo.tarifaFlete > 0) {
        return DispatchPricingReference(
          source: 'Tarifario',
          amount: tramo.tarifaFlete,
          label: '${client.razonSocial} · ${tramo.nombreTramo}',
          tramoId: tramo.id,
        );
      }
    }

    return null;
  }

  /// Calcula la **Tarifa Sugerida de Flete** y la **Rentabilidad Proyectada** con 100% paridad
  /// con el Cotizador (`ChileanFinancialCalculator.calculateTripQuote`).
  ///
  /// - En Despacho Central usa `diasViaje: 0` y `viaticoManual: 0.0` (margen de contribución directo:
  ///   diésel efectivo Art. 15/Ley 19.764 + diésel auxiliar + peajes + comisión + desgaste flota).
  /// - Si se pasa `diasViaje >= 1` y/o `viaticoManual > 0`, replica de forma idéntica el Cotizador completo.
  static DispatchPricingResult calculate({
    required CompanyConfigModel? config,
    required VehicleModel? selectedVehicle,
    required List<VehicleModel> fleetVehicles,
    VehicleModel? selectedTrailer,
    UserModel? selectedDriver,
    required double kmEstimados,
    required double peajesEstimados,
    double? precioDieselNeto,
    double horasAuxiliar = 0.0,
    double tarifaIngresada = 0.0,
    double? margenObjetivoPct,
    double? tramoComisionFija,
    double viaticoManual = 0.0,
    int diasViaje = 0,
    double? customUtmValue,
    DateTime? periodDate,
    List<ClientTariffModel> clients = const [],
    List<TripModel> historicalTrips = const [],
    Map<String, RouteTariffStats>? precomputedBaseline,
    String? selectedClientId,
    String? selectedTramoId,
    String mandante = '',
    String origin = '',
    String clientPlanta = '',
    String destination = '',
  }) {
    final safeConfig = config ?? CompanyConfigModel(idEmpresa: '');
    final effectiveDate = periodDate ?? DateTime.now();
    final monthKey =
        '${effectiveDate.year}-${effectiveDate.month.toString().padLeft(2, '0')}';

    final safeKm = (kmEstimados.isFinite && kmEstimados > 0) ? kmEstimados : 0.0;
    final safePeajes = (peajesEstimados.isFinite && peajesEstimados > 0) ? peajesEstimados : 0.0;
    final safeTarifa = (tarifaIngresada.isFinite && tarifaIngresada > 0) ? tarifaIngresada : 0.0;
    final safeHorasAux = (horasAuxiliar.isFinite && horasAuxiliar > 0) ? horasAuxiliar : 0.0;
    final safeViatico = (viaticoManual.isFinite && viaticoManual > 0) ? viaticoManual : 0.0;
    final safeDias = diasViaje > 0 ? diasViaje : 0;

    final resolvedDiesel = (precioDieselNeto != null && precioDieselNeto.isFinite && precioDieselNeto > 0)
        ? precioDieselNeto
        : (safeConfig.getDieselManualForMonth(monthKey) ?? safeConfig.precioDieselNeto);

    final resolvedMargenObj =
        (margenObjetivoPct != null && margenObjetivoPct.isFinite && margenObjetivoPct >= 0)
            ? margenObjetivoPct.clamp(0.0, 95.0)
            : safeConfig.margenObjetivoCotizacion.clamp(0.0, 95.0);

    final resolvedVeh = resolveEffectiveVehicle(
      selectedVehicle: selectedVehicle,
      fleetVehicles: fleetVehicles,
      config: safeConfig,
    );

    final effectiveDriver = selectedDriver ??
        UserModel(
          uid: '__dispatch_default_driver__',
          email: '',
          nombre: 'Conductor Estándar',
          rol: 'CHOFER',
          idEmpresa: safeConfig.idEmpresa,
          tipoComision: 'porcentaje_empresa',
        );

    // 1) Reutilizar exactamente el motor del Cotizador (Art. 15 D.L. 825 + Ley 19.764 + mantenimiento + comisión)
    final quote = ChileanFinancialCalculator.calculateTripQuote(
      driver: effectiveDriver,
      vehicle: resolvedVeh.effectiveVehicle,
      config: safeConfig,
      kmPosicionamiento: 0.0,
      kmRuta: safeKm,
      tarifaPropuesta: safeTarifa,
      precioDieselNeto: resolvedDiesel,
      peajes: safePeajes,
      viaticoManual: safeViatico,
      diasViaje: safeDias,
      margenObjetivo: resolvedMargenObj,
      idaYVuelta: false,
      customUtmValue: customUtmValue,
      periodDate: effectiveDate,
    );

    final double litrosConsumidos = quote['litrosConsumidos'] ?? 0.0;
    final double dieselBaseNeto = quote['combustibleNeto'] ?? 0.0;
    final double iepdNoRecuperable = quote['iepdNoRecuperable'] ?? 0.0;
    final double dieselEfectivo = quote['costoEfectivoCombustible'] ?? 0.0;
    final double desgasteFlota = quote['mantenimiento'] ?? 0.0;
    final double costoFijoChofer = quote['costoFijoChofer'] ?? 0.0;

    // 2) Combustible auxiliar (Genset / Reefer en semirremolque con equipo auxiliar)
    final double dieselAuxiliar =
        (selectedTrailer != null && selectedTrailer.tieneEquipoAuxiliar && safeHorasAux > 0)
            ? safeHorasAux * selectedTrailer.consumoHoraAuxiliar * resolvedDiesel
            : 0.0;

    // 3) Cascada unificada de comisión:
    //    Fijo de tramo > Sin comisión (chofer) > % personalizado (chofer) > % global (empresa)
    final bool hasFixedTramoComm = tramoComisionFija != null &&
        tramoComisionFija.isFinite &&
        tramoComisionFija > 0;
    final double pctComisionEfectivo;
    final double comisionChofer;
    final String comisionTipoAplicado;
    final double? comisionPorcentajeAplicado;
    final String comisionChipLabel;

    if (hasFixedTramoComm) {
      pctComisionEfectivo = 0.0;
      comisionChofer = tramoComisionFija;
      comisionTipoAplicado = 'fijo_tramo';
      comisionPorcentajeAplicado = null;
      comisionChipLabel = 'Fijo Tramo';
    } else if (selectedDriver?.tipoComision == 'sin_comision') {
      pctComisionEfectivo = 0.0;
      comisionChofer = 0.0;
      comisionTipoAplicado = 'sin_comision';
      comisionPorcentajeAplicado = 0.0;
      comisionChipLabel = 'Sueldo Fijo';
    } else if (selectedDriver?.tipoComision == 'porcentaje_personalizado' &&
        selectedDriver?.porcentajeComisionPersonalizado != null) {
      pctComisionEfectivo = quote['pctComisionEfectivo'] ??
          selectedDriver!.porcentajeComisionPersonalizado!.clamp(0.0, 100.0);
      comisionChofer = quote['comision'] ?? (safeTarifa * (pctComisionEfectivo / 100.0));
      comisionTipoAplicado = 'porcentaje_conductor';
      comisionPorcentajeAplicado = pctComisionEfectivo;
      comisionChipLabel =
          '${pctComisionEfectivo.toStringAsFixed(pctComisionEfectivo % 1 == 0 ? 0 : 1)}% Chofer';
    } else {
      pctComisionEfectivo = quote['pctComisionEfectivo'] ?? safeConfig.porcentajeComision.clamp(0.0, 100.0);
      comisionChofer = quote['comision'] ?? (safeTarifa * (pctComisionEfectivo / 100.0));
      comisionTipoAplicado = 'porcentaje_empresa';
      comisionPorcentajeAplicado = pctComisionEfectivo;
      comisionChipLabel =
          '${pctComisionEfectivo.toStringAsFixed(pctComisionEfectivo % 1 == 0 ? 0 : 1)}% Global';
    }

    // 4) Costos sin comisión porcentual y costos totales a la tarifa actual
    final double costoBaseSinComisionPorcentual = (quote['costoSinComision'] ?? 0.0) +
        dieselAuxiliar +
        (hasFixedTramoComm ? tramoComisionFija : 0.0);
    final double costoDirectoTotal =
        costoBaseSinComisionPorcentual + (hasFixedTramoComm ? 0.0 : comisionChofer);
    final double margenNeto = safeTarifa - costoDirectoTotal;
    final double margenPorcentaje = safeTarifa > 0.0 ? (margenNeto / safeTarifa) * 100.0 : 0.0;
    final double cpk = safeKm > 0.0 ? (costoDirectoTotal / safeKm) : 0.0;

    // 5) Punto de equilibrio y Tarifa Sugerida de Flete (idéntica al Cotizador: costoSinCom / (1 - m - c))
    final double mRatio = resolvedMargenObj / 100.0;
    final double cRatio = hasFixedTramoComm ? 0.0 : (pctComisionEfectivo / 100.0);
    final double denomBreakEven = 1.0 - cRatio;
    final double puntoEquilibrio = (costoBaseSinComisionPorcentual > 0.0 && denomBreakEven > 0.0001)
        ? (costoBaseSinComisionPorcentual / denomBreakEven)
        : 0.0;

    final double denomSugerida = 1.0 - mRatio - cRatio;
    final bool tarifaSugeridaInviable = denomSugerida <= 0.0001;
    final double tarifaSugeridaPorCostos = (!tarifaSugeridaInviable && costoBaseSinComisionPorcentual > 0.0)
        ? (costoBaseSinComisionPorcentual / denomSugerida)
        : 0.0;

    // 6) Referencia complementaria (tarifario cliente / histórico corredor)
    final DispatchPricingReference? reference = resolveComplementaryReference(
      clients: clients,
      historicalTrips: historicalTrips,
      precomputedBaseline: precomputedBaseline,
      selectedClientId: selectedClientId,
      selectedTramoId: selectedTramoId,
      mandante: mandante,
      origin: origin,
      clientPlanta: clientPlanta,
      destination: destination,
    );

    final double tarifaSugerida;
    final String sugerenciaFuente;
    if (!tarifaSugeridaInviable && tarifaSugeridaPorCostos > 0.0) {
      tarifaSugerida = tarifaSugeridaPorCostos;
      sugerenciaFuente = 'Costos + Margen';
    } else if (reference != null && reference.amount > 0.0) {
      tarifaSugerida = reference.amount;
      sugerenciaFuente = reference.source;
    } else {
      tarifaSugerida = 0.0;
      sugerenciaFuente = 'Sin datos';
    }

    // 7) Desglose proyectado al aplicar la tarifa sugerida
    final double comisionEnSugerida = hasFixedTramoComm
        ? tramoComisionFija
        : (tarifaSugerida * cRatio);
    final double costoDirectoEnSugerida =
        costoBaseSinComisionPorcentual + (hasFixedTramoComm ? 0.0 : comisionEnSugerida);
    final double margenProyectadoEnSugerida =
        tarifaSugerida > 0.0 ? (tarifaSugerida - costoDirectoEnSugerida) : 0.0;
    final double margenPctEnSugerida = tarifaSugerida > 0.0
        ? (margenProyectadoEnSugerida / tarifaSugerida) * 100.0
        : 0.0;

    // 8) Diagnóstico visual de alerta sobre la tarifa ingresada
    DispatchMarginAlertLevel alertLevel = DispatchMarginAlertLevel.none;
    String? alertMessage;

    if (safeTarifa > 0.0 && costoBaseSinComisionPorcentual > 0.0) {
      if (margenNeto < -0.5 || safeTarifa < (puntoEquilibrio - 0.5)) {
        alertLevel = DispatchMarginAlertLevel.negative;
        alertMessage =
            'Bajo punto de equilibrio (${NumberUtils.formatClp(puntoEquilibrio)}): margen negativo ${NumberUtils.formatClp(margenNeto)} (${margenPorcentaje.toStringAsFixed(1)}%).';
      } else if (margenPorcentaje < 10.0) {
        alertLevel = DispatchMarginAlertLevel.warning;
        alertMessage =
            'Margen ajustado (${margenPorcentaje.toStringAsFixed(1)}%), cerca del punto de equilibrio (${NumberUtils.formatClp(puntoEquilibrio)}).';
      }
    }

    return DispatchPricingResult(
      kmEstimados: safeKm,
      rendimientoKmPorLitro: resolvedVeh.efficiencyKmPerL,
      usaPromedioFlota: resolvedVeh.isFleetAverage,
      precioDieselNeto: resolvedDiesel,
      margenObjetivoPct: resolvedMargenObj,
      pctComisionEfectivo: pctComisionEfectivo,
      comisionEsFijaTramo: hasFixedTramoComm,
      comisionTipoAplicado: comisionTipoAplicado,
      comisionPorcentajeAplicado: comisionPorcentajeAplicado,
      comisionChipLabel: comisionChipLabel,
      litrosConsumidos: litrosConsumidos,
      dieselBaseNeto: dieselBaseNeto,
      iepdNoRecuperable: iepdNoRecuperable,
      dieselEfectivo: dieselEfectivo,
      dieselAuxiliar: dieselAuxiliar,
      peajes: safePeajes,
      comisionChofer: comisionChofer,
      desgasteFlota: desgasteFlota,
      costoMantenimientoPorKm: resolvedVeh.maintenanceCostPerKm,
      costoFijoChofer: costoFijoChofer,
      viaticoManual: safeViatico,
      costoSinComision: costoBaseSinComisionPorcentual,
      costoDirectoTotal: costoDirectoTotal,
      tarifaIngresada: safeTarifa,
      margenNeto: margenNeto,
      margenPorcentaje: margenPorcentaje,
      cpk: cpk,
      puntoEquilibrio: puntoEquilibrio,
      tarifaSugeridaPorCostos: tarifaSugeridaPorCostos,
      tarifaSugeridaInviable: tarifaSugeridaInviable,
      tarifaSugerida: tarifaSugerida,
      sugerenciaFuente: sugerenciaFuente,
      comisionEnSugerida: comisionEnSugerida,
      costoDirectoEnSugerida: costoDirectoEnSugerida,
      margenProyectadoEnSugerida: margenProyectadoEnSugerida,
      margenPctEnSugerida: margenPctEnSugerida,
      reference: reference,
      alertLevel: alertLevel,
      alertMessage: alertMessage,
    );
  }
}

