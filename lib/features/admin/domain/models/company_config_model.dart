import '../../../../core/models/fiscal_parameters_model.dart';
import '../../../auth/domain/models/company_model.dart';
import 'recurring_expense_model.dart';

class CompanyConfigModel {
  /// Base imponible legal obligatoria en Chile (Art. 41/42 CT — `CNT-012`).
  /// El modo legacy `'Sueldo Base'` / `'Imponer sobre Sueldo Base'` está retirado y migra a `'Total'`.
  static const String baseImponibleLegal = 'Total';

  /// Migra en memoria cualquier configuración legacy de base imponible hacia la base legal (`'Total'`).
  static String sanitizeBaseImponible(String? raw) {
    return baseImponibleLegal;
  }

  /// Indica si un valor legacy correspondía al modo irregular retirado (`CNT-012`).
  static bool isLegacySueldoBaseMode(String? raw) {
    if (raw == null) return false;
    final lower = raw.trim().toLowerCase();
    return lower == 'sueldo base' || lower == 'imponer sobre sueldo base';
  }

  /// Valores semilla referenciales — [VERIFICAR CON CONTADOR / SII / DT / PREVIRED]
  static const double defaultSeedSueldoMinimo = 553553.0;
  static const double defaultSeedTasaMutual = 3.48;
  static const double defaultSeedTasaSis = 3.5;
  static const double defaultSeedValorUtm = 69500.0;
  static const double defaultSeedPrecioDieselNeto = 950.0;

  final String idEmpresa;
  final double sueldoMinimo;
  final double umbralKilometrosViatico;
  final double tasaMutual;
  final double tasaSIS;
  final double porcentajeComision;
  final String tipoViatico; // 'POR_VIAJE' o 'POR_JORNADA'
  final double valorUTM;    // Valor base de respaldo [VERIFICAR CON CONTADOR / SII / DT / PREVIRED]
  final Map<String, double> utmHistory; // Historial mensual {"2026-12": 69500.0}
  final double precioDieselNeto; // Precio de referencia neto base
  final Map<String, double> dieselHistory; // Historial mensual {"2026-12": 950.0}
  final List<Map<String, dynamic>> maintenanceRules; // Reglas dinámicas de mantenimiento
  final int diasLaboralesMes;            // default: 22
  final double margenObjetivoCotizacion; // default: 25.0 (porcentaje)
  final List<RecurringExpenseModel> gastosRecurrentes; // Gastos fijos mensuales preestablecidos
  final List<String> mesesGastosFijosAplicados; // Meses donde ya se aplicaron ("2026-09")
  
  // ─── Parámetros Tributarios F29 Avanzados (Fuente de Verdad SII) ───────────
  final double tasaPPM; // % de Pago Provisional Mensual sobre ventas netas (semilla: 1.5%)
  /// % según Ley 19.764 (`0 / 31 / 52.5 / 70 / 80%`).
  /// Si no está configurado (`ley19764TramoConfigurado == false`), aplica `0.0%` conservador
  /// sin fallback forzado a `80%` (`CNT-004`).
  final double porcentajeRecuperacionIepd;
  final bool ley19764TramoConfigurado;
  final double remanenteCreditoFiscalAcumulado; // Saldo de IVA crédito arrastrado (ej. por compra de camión)
  final String? periodoInicioRemanente; // Mes-ancla explícito (YYYY-MM) al que corresponde el remanente inicial
  final bool cierresMigrados; // Indica si ya se ejecutó el bootstrapping de cierres_mensuales

  /// Catálogo único anidado de vigencias tributarias/laborales (`CNT-037`).
  /// Retrocompatible cuando es `null` en Firestore.
  final FiscalParametersCatalog? parametrosFiscales;

  final Map<String, dynamic> extras;

  // ─── Datos del Emisor (para PDF de cotizaciones) ─────────────────────────
  final String emisorRazonSocial;
  final String emisorRut;
  final String emisorGiro;
  final String emisorDireccion;
  final String emisorTelefono;
  final String emisorEmail;
  final String emisorLogoBase64; // Logo comprimido en Base64 (~300px ancho)

  // ─── Feature Flags & Onboarding Multi-Tenant (B09B / ARQ-017 / ARQ-018) ───
  final bool usaGpsSatelital;
  final bool integracionZiyuHabilitada;
  final bool modogpsHabilitado;
  final bool iaHabilitada;
  final bool onboardingCompletado;
  final double viaticoDiaHabilBase;
  final double viaticoFestivoBase;

  CompanyConfigModel({
    required this.idEmpresa,
    this.sueldoMinimo = defaultSeedSueldoMinimo,
    this.umbralKilometrosViatico = 100,
    this.tasaMutual = defaultSeedTasaMutual,
    this.tasaSIS = defaultSeedTasaSis,
    this.porcentajeComision = 0.0,
    this.tipoViatico = 'POR_JORNADA',
    this.valorUTM = defaultSeedValorUtm,
    this.utmHistory = const {},
    this.precioDieselNeto = defaultSeedPrecioDieselNeto,
    this.dieselHistory = const {},
    this.maintenanceRules = const [],
    this.diasLaboralesMes = 22,
    this.margenObjetivoCotizacion = 25.0,
    this.gastosRecurrentes = const [],
    this.mesesGastosFijosAplicados = const [],
    this.tasaPPM = 1.5,
    double? porcentajeRecuperacionIepd,
    bool? ley19764TramoConfigurado,
    this.remanenteCreditoFiscalAcumulado = 0.0,
    this.periodoInicioRemanente,
    this.cierresMigrados = false,
    this.parametrosFiscales,
    Map<String, dynamic> extras = const {},
    this.emisorRazonSocial = '',
    this.emisorRut = '',
    this.emisorGiro = '',
    this.emisorDireccion = '',
    this.emisorTelefono = '',
    this.emisorEmail = '',
    this.emisorLogoBase64 = '',
    bool? usaGpsSatelital,
    this.integracionZiyuHabilitada = true,
    this.modogpsHabilitado = true,
    this.iaHabilitada = true,
    this.onboardingCompletado = true,
    this.viaticoDiaHabilBase = 0.0,
    this.viaticoFestivoBase = 0.0,
  })  : usaGpsSatelital = usaGpsSatelital ??
            (extras['usaGpsSatelital'] is bool ? extras['usaGpsSatelital'] as bool : true),
        extras = {
          ...extras,
          'usaGpsSatelital': usaGpsSatelital ??
              (extras['usaGpsSatelital'] is bool ? extras['usaGpsSatelital'] as bool : true),
        },
        porcentajeRecuperacionIepd = (porcentajeRecuperacionIepd ?? 0.0).clamp(0.0, 100.0),
        ley19764TramoConfigurado = ley19764TramoConfigurado ??
            (porcentajeRecuperacionIepd != null ||
                (parametrosFiscales?.selectedLey19764TramoId?.trim().isNotEmpty ?? false));

  /// Factory de bootstrap inicial chileno seguro para nuevas empresas (Empresa B — `B09B` / `ARQ-018`).
  ///
  /// - IVA 19% vía [FiscalParametersCatalog.defaultSeed]
  /// - PPM inicial conservador 1.0% (editable)
  /// - Ley 19.764 en 0% conservador (sin configurar hasta que el contador confirme tramo)
  /// - `usaGpsSatelital: false` y flags de integraciones (`Ziyu`, `ModoGPS`, `IA`) en `false`
  ///   hasta ser habilitados por el tenant
  /// - Viáticos base configurables desde `$0` y `onboardingCompletado: false`
  factory CompanyConfigModel.initialDefaults({
    required String idEmpresa,
    String emisorRazonSocial = '',
    String emisorRut = '',
    String emisorGiro = '',
    String emisorDireccion = '',
    String emisorTelefono = '',
    String emisorEmail = '',
    double tasaPPM = 1.0,
    double? porcentajeRecuperacionIepd,
    double viaticoDiaHabilBase = 0.0,
    double viaticoFestivoBase = 0.0,
    bool usaGpsSatelital = false,
    bool integracionZiyuHabilitada = false,
    bool modogpsHabilitado = false,
    bool iaHabilitada = false,
    bool onboardingCompletado = false,
    Map<String, dynamic> extraMetadata = const {},
  }) {
    final defaultCatalog = FiscalParametersCatalog.defaultSeed();
    final String? matchedBracketId = porcentajeRecuperacionIepd != null
        ? defaultCatalog.findBracketIdByPercentage(porcentajeRecuperacionIepd, DateTime.now())
        : null;
    final catalog = matchedBracketId != null
        ? defaultCatalog.copyWith(selectedLey19764TramoId: matchedBracketId)
        : defaultCatalog;

    return CompanyConfigModel(
      idEmpresa: idEmpresa,
      sueldoMinimo: defaultSeedSueldoMinimo,
      umbralKilometrosViatico: 100,
      tasaMutual: defaultSeedTasaMutual,
      tasaSIS: defaultSeedTasaSis,
      porcentajeComision: 0.0,
      tipoViatico: 'POR_JORNADA',
      valorUTM: defaultSeedValorUtm,
      utmHistory: const {},
      precioDieselNeto: defaultSeedPrecioDieselNeto,
      dieselHistory: const {},
      maintenanceRules: const [],
      diasLaboralesMes: 22,
      margenObjetivoCotizacion: 25.0,
      gastosRecurrentes: const [],
      mesesGastosFijosAplicados: const [],
      tasaPPM: tasaPPM,
      porcentajeRecuperacionIepd: porcentajeRecuperacionIepd,
      ley19764TramoConfigurado: porcentajeRecuperacionIepd != null,
      remanenteCreditoFiscalAcumulado: 0.0,
      periodoInicioRemanente: null,
      cierresMigrados: false,
      parametrosFiscales: catalog,
      extras: {
        ...extraMetadata,
        'usaGpsSatelital': usaGpsSatelital,
      },
      emisorRazonSocial: emisorRazonSocial.trim(),
      emisorRut: emisorRut.trim(),
      emisorGiro: emisorGiro.trim(),
      emisorDireccion: emisorDireccion.trim(),
      emisorTelefono: emisorTelefono.trim(),
      emisorEmail: emisorEmail.trim(),
      emisorLogoBase64: '',
      usaGpsSatelital: usaGpsSatelital,
      integracionZiyuHabilitada: integracionZiyuHabilitada,
      modogpsHabilitado: modogpsHabilitado,
      iaHabilitada: iaHabilitada,
      onboardingCompletado: onboardingCompletado,
      viaticoDiaHabilBase: viaticoDiaHabilBase,
      viaticoFestivoBase: viaticoFestivoBase,
    );
  }

  /// Catálogo efectivo de parámetros fiscales (usa el persistido o la semilla referencial).
  FiscalParametersCatalog get effectiveFiscalCatalog =>
      parametrosFiscales ?? FiscalParametersCatalog.defaultSeed();

  /// Resuelve el set de parámetros tributarios/laborales vigente para [date].
  FiscalParameterSet resolveFiscalParamsForDate(DateTime date) =>
      effectiveFiscalCatalog.resolveForDate(date);

  /// Indica si falta configurar el tramo Ley 19.764 de la empresa (`CNT-004`).
  bool get ley19764SinConfigurar => !ley19764TramoConfigurado;

  /// Mensaje de advertencia cuando falta configurar el tramo Ley 19.764.
  String? get ley19764WarningMessage => ley19764SinConfigurar
      ? 'Tramo Ley 19.764 no configurado: aplicando 0% conservador — $kFiscalVerificationTag'
      : null;

  /// Resuelve el porcentaje de recuperación IEPD (`0.0` a `100.0`) vigente para [periodDate].
  /// Jamás aplica fallback forzado a `80%` cuando no hay tramo configurado (`CNT-004`).
  double resolveLey19764Percentage(DateTime periodDate) {
    final selectedBracket = parametrosFiscales?.resolveSelectedBracket(periodDate);
    if (selectedBracket != null) {
      return selectedBracket.porcentajeRecuperacion.clamp(0.0, 100.0);
    }
    if (ley19764TramoConfigurado) {
      return porcentajeRecuperacionIepd.clamp(0.0, 100.0);
    }
    return 0.0;
  }

  /// Resuelve la proporción (`0.0` a `1.0`) de recuperación IEPD Ley 19.764 para [periodDate].
  double resolveLey19764Ratio(DateTime periodDate) =>
      resolveLey19764Percentage(periodDate) / 100.0;

  /// Control opcional de bloqueo en Despacho Central para unidades en estado `en_taller` (Bloque 2D).
  /// `true` por defecto (bloqueo estricto); cuando es `false`, Despacho permite asignar con alerta visible.
  bool get bloquearDespachoEnTaller =>
      extras['bloquearDespachoEnTaller'] is bool
          ? extras['bloquearDespachoEnTaller'] as bool
          : true;

  factory CompanyConfigModel.fromMap(Map<String, dynamic> map, String id) {
    // Procesamos el mapa de historial asegurando tipos correctos
    final Map<String, double> history = {};
    if (map['utmHistory'] != null) {
      (map['utmHistory'] as Map<String, dynamic>).forEach((key, value) {
        history[key] = (value as num).toDouble();
      });
    }

    // Procesamos el historial de Diesel
    final Map<String, double> dHistory = {};
    if (map['dieselHistory'] != null) {
      (map['dieselHistory'] as Map<String, dynamic>).forEach((key, value) {
        dHistory[key] = (value as num).toDouble();
      });
    }

    // Procesamos reglas de mantenimiento
    final List<Map<String, dynamic>> mRules = [];
    if (map['maintenanceRules'] != null) {
      for (var rule in (map['maintenanceRules'] as List)) {
        mRules.add(Map<String, dynamic>.from(rule as Map));
      }
    }

    // Procesamos gastos recurrentes
    final List<RecurringExpenseModel> gRecurrentes = [];
    if (map['gastosRecurrentes'] != null) {
      for (var g in (map['gastosRecurrentes'] as List)) {
        gRecurrentes.add(RecurringExpenseModel.fromMap(Map<String, dynamic>.from(g as Map)));
      }
    }

    // Meses donde se han aplicado los gastos fijos
    final List<String> mesesAplicados = [];
    if (map['mesesGastosFijosAplicados'] != null) {
      for (var m in (map['mesesGastosFijosAplicados'] as List)) {
        mesesAplicados.add(m.toString());
      }
    }

    final FiscalParametersCatalog? fiscalCatalog = map['parametrosFiscales'] is Map
        ? FiscalParametersCatalog.fromMap(
            Map<String, dynamic>.from(map['parametrosFiscales'] as Map),
          )
        : null;

    final double? rawIepdPct = (map['porcentajeRecuperacionIepd'] as num?)?.toDouble();
    final bool hasTramoConfig = rawIepdPct != null ||
        (fiscalCatalog?.selectedLey19764TramoId?.trim().isNotEmpty ?? false);

    final rawAnchor = map['periodoInicioRemanente']?.toString().trim();

    // CNT-012: migrar en memoria cualquier marca legacy `'Sueldo Base'` (en extras o raíz) hacia base legal `'Total'`
    final Map<String, dynamic> rawExtras =
        map['extras'] is Map ? Map<String, dynamic>.from(map['extras'] as Map) : {};
    if (isLegacySueldoBaseMode(rawExtras['baseImponible']?.toString()) ||
        isLegacySueldoBaseMode(map['baseImponible']?.toString())) {
      rawExtras['baseImponible'] = baseImponibleLegal;
    }
    if (isLegacySueldoBaseMode(rawExtras['modoBaseImponible']?.toString()) ||
        isLegacySueldoBaseMode(map['modoBaseImponible']?.toString())) {
      rawExtras['modoBaseImponible'] = baseImponibleLegal;
    }

    return CompanyConfigModel(
      idEmpresa: id,
      sueldoMinimo: (map['sueldoMinimo'] as num?)?.toDouble() ?? defaultSeedSueldoMinimo,
      umbralKilometrosViatico: (map['umbralKilometrosViatico'] as num?)?.toDouble() ?? 100,
      tasaMutual: (map['tasaMutual'] as num?)?.toDouble() ?? defaultSeedTasaMutual,
      tasaSIS: (map['tasaSIS'] as num?)?.toDouble() ?? defaultSeedTasaSis,
      porcentajeComision: (map['porcentajeComision'] as num?)?.toDouble() ?? 0.0,
      tipoViatico: map['tipoViatico'] ?? 'POR_JORNADA',
      valorUTM: (map['valorUTM'] as num?)?.toDouble() ?? defaultSeedValorUtm,
      utmHistory: history,
      precioDieselNeto: (map['precioDieselNeto'] as num?)?.toDouble() ?? defaultSeedPrecioDieselNeto,
      dieselHistory: dHistory,
      maintenanceRules: mRules,
      diasLaboralesMes: map['diasLaboralesMes'] as int? ?? 22,
      margenObjetivoCotizacion: (map['margenObjetivoCotizacion'] as num?)?.toDouble() ?? 25.0,
      gastosRecurrentes: gRecurrentes,
      mesesGastosFijosAplicados: mesesAplicados,
      tasaPPM: (map['tasaPPM'] as num?)?.toDouble() ?? 1.5,
      porcentajeRecuperacionIepd: rawIepdPct,
      ley19764TramoConfigurado: hasTramoConfig,
      remanenteCreditoFiscalAcumulado: (map['remanenteCreditoFiscalAcumulado'] as num?)?.toDouble() ?? 0.0,
      periodoInicioRemanente: (rawAnchor != null && rawAnchor.isNotEmpty) ? rawAnchor : null,
      cierresMigrados: map['cierresMigrados'] as bool? ?? false,
      parametrosFiscales: fiscalCatalog,
      extras: rawExtras,
      emisorRazonSocial: map['emisorRazonSocial'] ?? '',
      emisorRut: map['emisorRut'] ?? '',
      emisorGiro: map['emisorGiro'] ?? '',
      emisorDireccion: map['emisorDireccion'] ?? '',
      emisorTelefono: map['emisorTelefono'] ?? '',
      emisorEmail: map['emisorEmail'] ?? '',
      emisorLogoBase64: map['emisorLogoBase64'] ?? '',
      usaGpsSatelital: map['usaGpsSatelital'] is bool
          ? map['usaGpsSatelital'] as bool
          : (rawExtras['usaGpsSatelital'] is bool ? rawExtras['usaGpsSatelital'] as bool : true),
      integracionZiyuHabilitada:
          map['integracionZiyuHabilitada'] is bool ? map['integracionZiyuHabilitada'] as bool : true,
      modogpsHabilitado: map['modogpsHabilitado'] is bool ? map['modogpsHabilitado'] as bool : true,
      iaHabilitada: map['iaHabilitada'] is bool ? map['iaHabilitada'] as bool : true,
      onboardingCompletado:
          map['onboardingCompletado'] is bool ? map['onboardingCompletado'] as bool : true,
      viaticoDiaHabilBase: (map['viaticoDiaHabilBase'] as num?)?.toDouble() ?? 0.0,
      viaticoFestivoBase: (map['viaticoFestivoBase'] as num?)?.toDouble() ?? 0.0,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'sueldoMinimo': sueldoMinimo,
      'umbralKilometrosViatico': umbralKilometrosViatico,
      'tasaMutual': tasaMutual,
      'tasaSIS': tasaSIS,
      'porcentajeComision': porcentajeComision,
      'tipoViatico': tipoViatico,
      'valorUTM': valorUTM,
      'utmHistory': utmHistory,
      'precioDieselNeto': precioDieselNeto,
      'dieselHistory': dieselHistory,
      'maintenanceRules': maintenanceRules,
      'diasLaboralesMes': diasLaboralesMes,
      'margenObjetivoCotizacion': margenObjetivoCotizacion,
      'gastosRecurrentes': gastosRecurrentes.map((g) => g.toMap()).toList(),
      'mesesGastosFijosAplicados': mesesGastosFijosAplicados,
      'tasaPPM': tasaPPM,
      if (ley19764TramoConfigurado)
        'porcentajeRecuperacionIepd': porcentajeRecuperacionIepd,
      'remanenteCreditoFiscalAcumulado': remanenteCreditoFiscalAcumulado,
      'periodoInicioRemanente': periodoInicioRemanente,
      'cierresMigrados': cierresMigrados,
      if (parametrosFiscales != null)
        'parametrosFiscales': parametrosFiscales!.toMap(),
      'extras': {
        ...extras,
        'usaGpsSatelital': usaGpsSatelital,
      },
      'emisorRazonSocial': emisorRazonSocial,
      'emisorRut': emisorRut,
      'emisorGiro': emisorGiro,
      'emisorDireccion': emisorDireccion,
      'emisorTelefono': emisorTelefono,
      'emisorEmail': emisorEmail,
      'emisorLogoBase64': emisorLogoBase64,
      'usaGpsSatelital': usaGpsSatelital,
      'integracionZiyuHabilitada': integracionZiyuHabilitada,
      'modogpsHabilitado': modogpsHabilitado,
      'iaHabilitada': iaHabilitada,
      'onboardingCompletado': onboardingCompletado,
      'viaticoDiaHabilBase': viaticoDiaHabilBase,
      'viaticoFestivoBase': viaticoFestivoBase,
    };
  }

  CompanyConfigModel copyWith({
    String? idEmpresa,
    double? sueldoMinimo,
    double? umbralKilometrosViatico,
    double? tasaMutual,
    double? tasaSIS,
    double? porcentajeComision,
    String? tipoViatico,
    double? valorUTM,
    Map<String, double>? utmHistory,
    double? precioDieselNeto,
    Map<String, double>? dieselHistory,
    List<Map<String, dynamic>>? maintenanceRules,
    int? diasLaboralesMes,
    double? margenObjetivoCotizacion,
    List<RecurringExpenseModel>? gastosRecurrentes,
    List<String>? mesesGastosFijosAplicados,
    double? tasaPPM,
    double? porcentajeRecuperacionIepd,
    bool? ley19764TramoConfigurado,
    double? remanenteCreditoFiscalAcumulado,
    String? periodoInicioRemanente,
    bool clearPeriodoInicioRemanente = false,
    bool? cierresMigrados,
    FiscalParametersCatalog? parametrosFiscales,
    Map<String, dynamic>? extras,
    String? emisorRazonSocial,
    String? emisorRut,
    String? emisorGiro,
    String? emisorDireccion,
    String? emisorTelefono,
    String? emisorEmail,
    String? emisorLogoBase64,
    bool? usaGpsSatelital,
    bool? integracionZiyuHabilitada,
    bool? modogpsHabilitado,
    bool? iaHabilitada,
    bool? onboardingCompletado,
    double? viaticoDiaHabilBase,
    double? viaticoFestivoBase,
  }) {
    final nextCatalog = parametrosFiscales ?? this.parametrosFiscales;
    final nextConfigured = ley19764TramoConfigurado ??
        (porcentajeRecuperacionIepd != null
            ? true
            : (this.ley19764TramoConfigurado ||
                (nextCatalog?.selectedLey19764TramoId?.trim().isNotEmpty ?? false)));
    final nextUsaGps = usaGpsSatelital ?? this.usaGpsSatelital;
    return CompanyConfigModel(
      idEmpresa: idEmpresa ?? this.idEmpresa,
      sueldoMinimo: sueldoMinimo ?? this.sueldoMinimo,
      umbralKilometrosViatico: umbralKilometrosViatico ?? this.umbralKilometrosViatico,
      tasaMutual: tasaMutual ?? this.tasaMutual,
      tasaSIS: tasaSIS ?? this.tasaSIS,
      porcentajeComision: porcentajeComision ?? this.porcentajeComision,
      tipoViatico: tipoViatico ?? this.tipoViatico,
      valorUTM: valorUTM ?? this.valorUTM,
      utmHistory: utmHistory ?? this.utmHistory,
      precioDieselNeto: precioDieselNeto ?? this.precioDieselNeto,
      dieselHistory: dieselHistory ?? this.dieselHistory,
      maintenanceRules: maintenanceRules ?? this.maintenanceRules,
      diasLaboralesMes: diasLaboralesMes ?? this.diasLaboralesMes,
      margenObjetivoCotizacion: margenObjetivoCotizacion ?? this.margenObjetivoCotizacion,
      gastosRecurrentes: gastosRecurrentes ?? this.gastosRecurrentes,
      mesesGastosFijosAplicados: mesesGastosFijosAplicados ?? this.mesesGastosFijosAplicados,
      tasaPPM: tasaPPM ?? this.tasaPPM,
      porcentajeRecuperacionIepd: porcentajeRecuperacionIepd ?? this.porcentajeRecuperacionIepd,
      ley19764TramoConfigurado: nextConfigured,
      remanenteCreditoFiscalAcumulado: remanenteCreditoFiscalAcumulado ?? this.remanenteCreditoFiscalAcumulado,
      periodoInicioRemanente: clearPeriodoInicioRemanente
          ? null
          : (periodoInicioRemanente ?? this.periodoInicioRemanente),
      cierresMigrados: cierresMigrados ?? this.cierresMigrados,
      parametrosFiscales: nextCatalog,
      extras: extras ?? this.extras,
      emisorRazonSocial: emisorRazonSocial ?? this.emisorRazonSocial,
      emisorRut: emisorRut ?? this.emisorRut,
      emisorGiro: emisorGiro ?? this.emisorGiro,
      emisorDireccion: emisorDireccion ?? this.emisorDireccion,
      emisorTelefono: emisorTelefono ?? this.emisorTelefono,
      emisorEmail: emisorEmail ?? this.emisorEmail,
      emisorLogoBase64: emisorLogoBase64 ?? this.emisorLogoBase64,
      usaGpsSatelital: nextUsaGps,
      integracionZiyuHabilitada: integracionZiyuHabilitada ?? this.integracionZiyuHabilitada,
      modogpsHabilitado: modogpsHabilitado ?? this.modogpsHabilitado,
      iaHabilitada: iaHabilitada ?? this.iaHabilitada,
      onboardingCompletado: onboardingCompletado ?? this.onboardingCompletado,
      viaticoDiaHabilBase: viaticoDiaHabilBase ?? this.viaticoDiaHabilBase,
      viaticoFestivoBase: viaticoFestivoBase ?? this.viaticoFestivoBase,
    );
  }

  /// Resuelve la Razón Social del tenant desde `configuraciones_empresa` y `empresas/{id}` (`CNT-019`).
  String resolveEmisorRazonSocial([CompanyModel? company]) {
    if (emisorRazonSocial.trim().isNotEmpty) return emisorRazonSocial.trim();
    if (company != null && company.nombre.trim().isNotEmpty) return company.nombre.trim();
    return 'Empresa sin razón social configurada';
  }

  /// Resuelve el RUT del tenant desde `configuraciones_empresa` y `empresas/{id}` (`CNT-019`).
  String resolveEmisorRut([CompanyModel? company]) {
    if (emisorRut.trim().isNotEmpty) return emisorRut.trim();
    if (company?.rut != null && company!.rut!.trim().isNotEmpty) return company.rut!.trim();
    return 'RUT no configurado';
  }

  /// Retorna el valor de UTM para un mes específico (YYYY-MM)
  double getUtmForMonth(String monthKey) {
    return utmHistory[monthKey] ?? valorUTM;
  }

  /// Retorna el valor de Diesel para un mes específico (YYYY-MM)
  /// Si no existe en historial, retorna null para indicar que usemos el cálculo automático.
  double? getDieselManualForMonth(String monthKey) {
    return dieselHistory[monthKey];
  }
}
