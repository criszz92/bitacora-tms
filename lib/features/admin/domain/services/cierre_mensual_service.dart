import 'dart:async';
import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import '../../../../core/models/audit_log_model.dart';
import '../../../../core/utils/app_logger.dart';
import '../../../../core/utils/chilean_financial_calculator.dart';
import '../../../../core/utils/security_utils.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../models/company_config_model.dart';

bool _deepMapEquals(Map<String, dynamic>? a, Map<String, dynamic>? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null) return a == b;
  if (a.length != b.length) return false;
  for (final key in a.keys) {
    if (!b.containsKey(key)) return false;
    final va = a[key];
    final vb = b[key];
    if (va is Map && vb is Map) {
      if (!_deepMapEquals(
        Map<String, dynamic>.from(va),
        Map<String, dynamic>.from(vb),
      )) {
        return false;
      }
    } else if (va is List && vb is List) {
      if (va.length != vb.length) return false;
      for (int i = 0; i < va.length; i++) {
        if (va[i] is Map && vb[i] is Map) {
          if (!_deepMapEquals(
            Map<String, dynamic>.from(va[i] as Map),
            Map<String, dynamic>.from(vb[i] as Map),
          )) {
            return false;
          }
        } else if (va[i] != vb[i]) {
          return false;
        }
      }
    } else if (va != vb) {
      return false;
    }
  }
  return true;
}

class CierreMensualModel {
  final String idEmpresa;
  final String monthKey;
  final double ivaDebito;
  final double ivaCredito;
  final double recuperacionIepd;
  final double remanenteAnterior;
  final double nuevoRemanenteFavor;
  final double ppm;
  final DateTime updatedAt;
  final double ingresosNetos;
  final double gastosNetos;
  final double costosPersonal;
  final double gastosBrutos;
  final double resultadoOperacional;
  final double totalF29Pagar;
  final double flujoCajaReal;
  final double flujoCajaSinIva;
  final int viajesCount;

  // ─── Remanente Art. 27 D.L. 825 en UTM (CNT-007) ──────────────────────────
  final double? remanenteUtm;
  final double? utmAplicada;
  final double? remanenteAnteriorUtm;
  final double? remanenteAnteriorReajustadoClp;
  final bool remanenteSinReajusteUtm;

  // ─── Bloqueo Inmutable y Snapshots Históricos (CNT-008) ───────────────────
  final bool locked;
  final DateTime? lockedAt;
  final String? lockedBy;
  final Map<String, dynamic>? taxParamsSnapshot;
  final Map<String, dynamic>? nominaSnapshot;

  const CierreMensualModel({
    required this.idEmpresa,
    required this.monthKey,
    required this.ivaDebito,
    required this.ivaCredito,
    required this.recuperacionIepd,
    required this.remanenteAnterior,
    required this.nuevoRemanenteFavor,
    required this.ppm,
    required this.updatedAt,
    this.ingresosNetos = 0.0,
    this.gastosNetos = 0.0,
    this.costosPersonal = 0.0,
    this.gastosBrutos = 0.0,
    this.resultadoOperacional = 0.0,
    this.totalF29Pagar = 0.0,
    this.flujoCajaReal = 0.0,
    this.flujoCajaSinIva = 0.0,
    this.viajesCount = 0,
    this.remanenteUtm,
    this.utmAplicada,
    this.remanenteAnteriorUtm,
    this.remanenteAnteriorReajustadoClp,
    this.remanenteSinReajusteUtm = false,
    this.locked = false,
    this.lockedAt,
    this.lockedBy,
    this.taxParamsSnapshot,
    this.nominaSnapshot,
  });

  Map<String, dynamic> toMap({
    bool useServerTimestamp = false,
    bool useLockedAtServerTimestamp = false,
  }) {
    return {
      'idEmpresa': idEmpresa,
      'monthKey': monthKey,
      'ivaDebito': ivaDebito,
      'ivaCredito': ivaCredito,
      'recuperacionIepd': recuperacionIepd,
      'remanenteAnterior': remanenteAnterior,
      'nuevoRemanenteFavor': nuevoRemanenteFavor,
      'ppm': ppm,
      'updatedAt': useServerTimestamp
          ? FieldValue.serverTimestamp()
          : updatedAt.toIso8601String(),
      'ingresosNetos': ingresosNetos,
      'gastosNetos': gastosNetos,
      'costosPersonal': costosPersonal,
      'gastosBrutos': gastosBrutos,
      'resultadoOperacional': resultadoOperacional,
      'totalF29Pagar': totalF29Pagar,
      'flujoCajaReal': flujoCajaReal,
      'flujoCajaSinIva': flujoCajaSinIva,
      'viajesCount': viajesCount,
      if (remanenteUtm != null) 'remanenteUtm': remanenteUtm,
      if (utmAplicada != null) 'utmAplicada': utmAplicada,
      if (remanenteAnteriorUtm != null) 'remanenteAnteriorUtm': remanenteAnteriorUtm,
      if (remanenteAnteriorReajustadoClp != null)
        'remanenteAnteriorReajustadoClp': remanenteAnteriorReajustadoClp,
      'remanenteSinReajusteUtm': remanenteSinReajusteUtm,
      'locked': locked,
      if (useLockedAtServerTimestamp && locked)
        'lockedAt': FieldValue.serverTimestamp()
      else if (lockedAt != null)
        'lockedAt': lockedAt!.toIso8601String(),
      if (lockedBy != null) 'lockedBy': lockedBy,
      if (taxParamsSnapshot != null) 'taxParamsSnapshot': taxParamsSnapshot,
      if (nominaSnapshot != null) 'nominaSnapshot': nominaSnapshot,
    };
  }

  factory CierreMensualModel.fromMap(Map<String, dynamic> map) {
    return CierreMensualModel(
      idEmpresa: map['idEmpresa'] ?? '',
      monthKey: map['monthKey'] ?? '',
      ivaDebito: (map['ivaDebito'] as num?)?.toDouble() ?? 0.0,
      ivaCredito: (map['ivaCredito'] as num?)?.toDouble() ?? 0.0,
      recuperacionIepd: (map['recuperacionIepd'] as num?)?.toDouble() ?? 0.0,
      remanenteAnterior: (map['remanenteAnterior'] as num?)?.toDouble() ?? 0.0,
      nuevoRemanenteFavor: (map['nuevoRemanenteFavor'] as num?)?.toDouble() ?? 0.0,
      ppm: (map['ppm'] as num?)?.toDouble() ?? 0.0,
      updatedAt: TmsBackbone.parseDate(map['updatedAt']),
      ingresosNetos: (map['ingresosNetos'] as num?)?.toDouble() ?? 0.0,
      gastosNetos: (map['gastosNetos'] as num?)?.toDouble() ?? 0.0,
      costosPersonal: (map['costosPersonal'] as num?)?.toDouble() ?? 0.0,
      gastosBrutos: (map['gastosBrutos'] as num?)?.toDouble() ?? 0.0,
      resultadoOperacional: (map['resultadoOperacional'] as num?)?.toDouble() ?? 0.0,
      totalF29Pagar: (map['totalF29Pagar'] as num?)?.toDouble() ?? 0.0,
      flujoCajaReal: (map['flujoCajaReal'] as num?)?.toDouble() ?? 0.0,
      flujoCajaSinIva: (map['flujoCajaSinIva'] as num?)?.toDouble() ?? 0.0,
      viajesCount: (map['viajesCount'] as num?)?.toInt() ?? 0,
      remanenteUtm: (map['remanenteUtm'] as num?)?.toDouble(),
      utmAplicada: (map['utmAplicada'] as num?)?.toDouble(),
      remanenteAnteriorUtm: (map['remanenteAnteriorUtm'] as num?)?.toDouble(),
      remanenteAnteriorReajustadoClp:
          (map['remanenteAnteriorReajustadoClp'] as num?)?.toDouble(),
      remanenteSinReajusteUtm: map['remanenteSinReajusteUtm'] as bool? ?? false,
      locked: map['locked'] as bool? ?? false,
      lockedAt: TmsBackbone.parseNullableDate(map['lockedAt']),
      lockedBy: map['lockedBy']?.toString(),
      taxParamsSnapshot: map['taxParamsSnapshot'] is Map
          ? Map<String, dynamic>.from(map['taxParamsSnapshot'] as Map)
          : null,
      nominaSnapshot: map['nominaSnapshot'] is Map
          ? Map<String, dynamic>.from(map['nominaSnapshot'] as Map)
          : null,
    );
  }

  CierreMensualModel copyWith({
    String? idEmpresa,
    String? monthKey,
    double? ivaDebito,
    double? ivaCredito,
    double? recuperacionIepd,
    double? remanenteAnterior,
    double? nuevoRemanenteFavor,
    double? ppm,
    DateTime? updatedAt,
    double? ingresosNetos,
    double? gastosNetos,
    double? costosPersonal,
    double? gastosBrutos,
    double? resultadoOperacional,
    double? totalF29Pagar,
    double? flujoCajaReal,
    double? flujoCajaSinIva,
    int? viajesCount,
    double? remanenteUtm,
    double? utmAplicada,
    double? remanenteAnteriorUtm,
    double? remanenteAnteriorReajustadoClp,
    bool? remanenteSinReajusteUtm,
    bool? locked,
    DateTime? lockedAt,
    bool clearLockedAt = false,
    String? lockedBy,
    bool clearLockedBy = false,
    Map<String, dynamic>? taxParamsSnapshot,
    Map<String, dynamic>? nominaSnapshot,
  }) {
    return CierreMensualModel(
      idEmpresa: idEmpresa ?? this.idEmpresa,
      monthKey: monthKey ?? this.monthKey,
      ivaDebito: ivaDebito ?? this.ivaDebito,
      ivaCredito: ivaCredito ?? this.ivaCredito,
      recuperacionIepd: recuperacionIepd ?? this.recuperacionIepd,
      remanenteAnterior: remanenteAnterior ?? this.remanenteAnterior,
      nuevoRemanenteFavor: nuevoRemanenteFavor ?? this.nuevoRemanenteFavor,
      ppm: ppm ?? this.ppm,
      updatedAt: updatedAt ?? this.updatedAt,
      ingresosNetos: ingresosNetos ?? this.ingresosNetos,
      gastosNetos: gastosNetos ?? this.gastosNetos,
      costosPersonal: costosPersonal ?? this.costosPersonal,
      gastosBrutos: gastosBrutos ?? this.gastosBrutos,
      resultadoOperacional: resultadoOperacional ?? this.resultadoOperacional,
      totalF29Pagar: totalF29Pagar ?? this.totalF29Pagar,
      flujoCajaReal: flujoCajaReal ?? this.flujoCajaReal,
      flujoCajaSinIva: flujoCajaSinIva ?? this.flujoCajaSinIva,
      viajesCount: viajesCount ?? this.viajesCount,
      remanenteUtm: remanenteUtm ?? this.remanenteUtm,
      utmAplicada: utmAplicada ?? this.utmAplicada,
      remanenteAnteriorUtm: remanenteAnteriorUtm ?? this.remanenteAnteriorUtm,
      remanenteAnteriorReajustadoClp:
          remanenteAnteriorReajustadoClp ?? this.remanenteAnteriorReajustadoClp,
      remanenteSinReajusteUtm:
          remanenteSinReajusteUtm ?? this.remanenteSinReajusteUtm,
      locked: locked ?? this.locked,
      lockedAt: clearLockedAt ? null : (lockedAt ?? this.lockedAt),
      lockedBy: clearLockedBy ? null : (lockedBy ?? this.lockedBy),
      taxParamsSnapshot: taxParamsSnapshot ?? this.taxParamsSnapshot,
      nominaSnapshot: nominaSnapshot ?? this.nominaSnapshot,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CierreMensualModel &&
        other.idEmpresa == idEmpresa &&
        other.monthKey == monthKey &&
        other.ivaDebito == ivaDebito &&
        other.ivaCredito == ivaCredito &&
        other.recuperacionIepd == recuperacionIepd &&
        other.remanenteAnterior == remanenteAnterior &&
        other.nuevoRemanenteFavor == nuevoRemanenteFavor &&
        other.ppm == ppm &&
        other.updatedAt == updatedAt &&
        other.ingresosNetos == ingresosNetos &&
        other.gastosNetos == gastosNetos &&
        other.costosPersonal == costosPersonal &&
        other.gastosBrutos == gastosBrutos &&
        other.resultadoOperacional == resultadoOperacional &&
        other.totalF29Pagar == totalF29Pagar &&
        other.flujoCajaReal == flujoCajaReal &&
        other.flujoCajaSinIva == flujoCajaSinIva &&
        other.viajesCount == viajesCount &&
        other.remanenteUtm == remanenteUtm &&
        other.utmAplicada == utmAplicada &&
        other.remanenteAnteriorUtm == remanenteAnteriorUtm &&
        other.remanenteAnteriorReajustadoClp == remanenteAnteriorReajustadoClp &&
        other.remanenteSinReajusteUtm == remanenteSinReajusteUtm &&
        other.locked == locked &&
        other.lockedAt == lockedAt &&
        other.lockedBy == lockedBy &&
        _deepMapEquals(other.taxParamsSnapshot, taxParamsSnapshot) &&
        _deepMapEquals(other.nominaSnapshot, nominaSnapshot);
  }

  @override
  int get hashCode => Object.hashAll([
        idEmpresa,
        monthKey,
        ivaDebito,
        ivaCredito,
        recuperacionIepd,
        remanenteAnterior,
        nuevoRemanenteFavor,
        ppm,
        updatedAt,
        ingresosNetos,
        gastosNetos,
        costosPersonal,
        gastosBrutos,
        resultadoOperacional,
        totalF29Pagar,
        flujoCajaReal,
        flujoCajaSinIva,
        viajesCount,
        remanenteUtm,
        utmAplicada,
        remanenteAnteriorUtm,
        remanenteAnteriorReajustadoClp,
        remanenteSinReajusteUtm,
        locked,
        lockedAt,
        lockedBy,
      ]);
}

class _CarryoverState {
  final double clpFallback;
  final double? utm;
  final bool fromLegacyWithoutUtm;
  final bool isAnchorSeed;

  const _CarryoverState({
    required this.clpFallback,
    this.utm,
    this.fromLegacyWithoutUtm = false,
    this.isAnchorSeed = false,
  });
}

class CierreBootstrapResult {
  final bool alreadyMigrated;
  final bool needsAnchorPrompt;
  final int migratedCount;
  final double initialRemanente;

  const CierreBootstrapResult({
    this.alreadyMigrated = false,
    this.needsAnchorPrompt = false,
    this.migratedCount = 0,
    this.initialRemanente = 0.0,
  });
}

class CierreLockBusyException extends StateError {
  CierreLockBusyException(super.message);
}

class CierreRecalcStatus {
  final String idEmpresa;
  final bool success;
  final int updatedCount;
  final bool lockBusy;
  final String? error;

  const CierreRecalcStatus({
    required this.idEmpresa,
    required this.success,
    this.updatedCount = 0,
    this.lockBusy = false,
    this.error,
  });
}

/// Servicio dedicado para materialización, bootstrapping con mes-ancla,
/// remanente reajustado en UTM (Art. 27 D.L. 825 — `CNT-007`), bloqueo inmutable con
/// snapshots históricos (`CNT-008`), cola persistente en SharedPreferences y
/// recálculo en cascada con lock transaccional + heartbeat.
/// 100% compatible con Firebase Plan Spark (sin Cloud Functions).
class CierreMensualService {
  static const int _maxOpsPerBatch = 450;
  static const Duration _lockTtl = Duration(seconds: 60);
  static const Duration _heartbeatInterval = Duration(seconds: 25);
  static const Duration defaultDebounceDuration = Duration(seconds: 5);

  static final Map<String, Future<int>> _activeTasks = {};
  static final StreamController<CierreRecalcStatus> _statusController =
      StreamController<CierreRecalcStatus>.broadcast();

  static Stream<CierreRecalcStatus> get statusStream => _statusController.stream;

  final FirebaseFirestore _db;
  final DateTime Function() _nowProvider;
  final Duration _debounceDuration;
  final Map<String, Timer> _debounceTimers = {};
  bool _disposed = false;

  CierreMensualService({
    FirebaseFirestore? firestore,
    DateTime Function()? nowProvider,
    Duration debounceDuration = defaultDebounceDuration,
  })  : _db = firestore ?? FirebaseFirestore.instance,
        _nowProvider = nowProvider ?? DateTime.now,
        _debounceDuration = debounceDuration;

  /// Cancela cualquier recálculo pendiente en ventana de debounce.
  void dispose() {
    _disposed = true;
    for (final timer in _debounceTimers.values) {
      timer.cancel();
    }
    _debounceTimers.clear();
  }

  static String monthKeyFromDate(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}';

  static DateTime parseMonthKey(String monthKey) {
    final parts = monthKey.split('-');
    if (parts.length != 2) return DateTime(DateTime.now().year, DateTime.now().month, 1);
    final year = int.tryParse(parts[0]) ?? DateTime.now().year;
    final month = int.tryParse(parts[1]) ?? DateTime.now().month;
    return DateTime(year, month, 1);
  }

  static String previousMonthKey(String monthKey) {
    final dt = parseMonthKey(monthKey);
    return monthKeyFromDate(DateTime(dt.year, dt.month - 1, 1));
  }

  static String nextMonthKey(String monthKey) {
    final dt = parseMonthKey(monthKey);
    return monthKeyFromDate(DateTime(dt.year, dt.month + 1, 1));
  }

  static List<String> monthsBetweenInclusive(String startKey, String endKey) {
    if (startKey.compareTo(endKey) > 0) return const [];
    final keys = <String>[];
    var cursor = parseMonthKey(startKey);
    final end = parseMonthKey(endKey);
    while (!cursor.isAfter(end)) {
      keys.add(monthKeyFromDate(cursor));
      cursor = DateTime(cursor.year, cursor.month + 1, 1);
    }
    return keys;
  }

  /// Convierte un remanente en CLP a UTM redondeado a 2 decimales (Art. 27 D.L. 825 / práctica SII).
  static double clpToUtm(double clp, double utmValue) {
    if (clp <= 0 || utmValue <= 0) return 0.0;
    return (clp / utmValue * 100.0).round() / 100.0;
  }

  /// Reajusta un remanente expresado en UTM a pesos chilenos enteros usando la UTM del mes siguiente.
  static double utmToClp(double utmAmount, double utmValue) {
    if (utmAmount <= 0 || utmValue <= 0) return 0.0;
    return (utmAmount * utmValue).round().toDouble();
  }

  /// Resuelve el remanente aplicable a un mes siguiente desde un [CierreMensualModel] previo.
  /// Si el cierre previo tiene `remanenteUtm`, reajusta por [targetMonthUtm];
  /// si es un cierre legacy sin `remanenteUtm`, conserva fallback degradado en CLP marcándolo.
  static ({double remanenteClp, double? remanenteUtm, bool sinReajusteUtm})
      resolveCarryoverFromCierre(
    CierreMensualModel prevCierre,
    double targetMonthUtm,
  ) {
    if (prevCierre.remanenteUtm != null) {
      final utm = prevCierre.remanenteUtm!;
      return (
        remanenteClp: utmToClp(utm, targetMonthUtm),
        remanenteUtm: utm,
        sinReajusteUtm: false,
      );
    }
    final fallbackClp = prevCierre.nuevoRemanenteFavor;
    return (
      remanenteClp: fallbackClp,
      remanenteUtm: null,
      sinReajusteUtm: fallbackClp > 0,
    );
  }

  /// Construye snapshot tributario compacto del período para inmunidad histórica (`CNT-008`).
  static Map<String, dynamic> buildTaxParamsSnapshot({
    required CompanyConfigModel config,
    required DateTime periodDate,
    required double utmAplicada,
  }) {
    final params = config.resolveFiscalParamsForDate(periodDate);
    return {
      'vigenciaDesde': params.vigenciaDesdeKey,
      'utmAplicada': utmAplicada,
      'ivaRate': params.ivaRate,
      'tasaPPM': config.tasaPPM,
      'porcentajeRecuperacionIepd': config.resolveLey19764Percentage(periodDate),
      'ley19764TramoConfigurado': config.ley19764TramoConfigurado,
      'iepdBaseUtmPorM3': params.iepdBaseUtmPorM3,
      'notaVerificacion': params.notaVerificacion,
    };
  }

  /// Construye snapshot compacto de nómina del período para evitar contaminación retroactiva (`CNT-008`).
  static Map<String, dynamic> buildNominaSnapshot({
    required CompanyConfigModel config,
    required List<UserModel> drivers,
    required DateTime periodDate,
  }) {
    final params = config.resolveFiscalParamsForDate(periodDate);
    final choferes = drivers.where((d) => d.isDriverRosterMember).toList();
    return {
      'vigenciaDesde': params.vigenciaDesdeKey,
      'sueldoMinimo': config.sueldoMinimo,
      'tasaSIS': config.tasaSIS,
      'tasaMutual': config.tasaMutual,
      'porcentajeComision': config.porcentajeComision,
      'tipoViatico': config.tipoViatico,
      'umbralKilometrosViatico': config.umbralKilometrosViatico,
      'choferesCount': choferes.length,
      'choferes': choferes
          .map((d) => {
                'uid': d.uid,
                'nombre': d.nombre,
                'sueldoBase': d.sueldoBase ?? config.sueldoMinimo,
                'tipoContrato': d.tipoContrato ?? 'Indefinido',
                'tasaAFP': d.tasaAFP ?? 10.58,
                'tasaSalud': d.tasaSalud ?? 7.0,
                'tipoComision': d.tipoComision,
                if (d.porcentajeComisionPersonalizado != null)
                  'porcentajeComisionPersonalizado': d.porcentajeComisionPersonalizado,
              })
          .toList(),
    };
  }

  static const String lockCollection = 'cierres_locks';
  static String docIdFor(String idEmpresa, String monthKey) => '${idEmpresa}_$monthKey';
  static String lockDocIdFor(String idEmpresa) => idEmpresa;
  static String pendingPrefsKey(String idEmpresa) => 'pending_cierre_recalc_$idEmpresa';

  static bool isValidMonthKey(String? value) {
    if (value == null) return false;
    final regex = RegExp(r'^\d{4}-(0[1-9]|1[0-2])$');
    return regex.hasMatch(value.trim());
  }

  /// Normaliza documentos de `cierres_mensuales` descartando todo ID que comience por `_lock_`.
  static Map<String, CierreMensualModel> normalizeCierresDocs(
    Iterable<MapEntry<String, Map<String, dynamic>>> docs,
  ) {
    final map = <String, CierreMensualModel>{};
    for (final entry in docs) {
      if (entry.key.startsWith('_lock_')) continue;
      final cierre = CierreMensualModel.fromMap(entry.value);
      if (cierre.monthKey.isNotEmpty) {
        map[cierre.monthKey] = cierre;
      }
    }
    return map;
  }

  /// Compara dos mapas de cierres por contenido real (para `.distinct(...)` en streams).
  /// Evita que acquire/heartbeats/delete del lock `_lock_*` re-disparen `trendProvider`
  /// ni `threeMonthsWindowProvider`.
  static bool areCierresMapsEqual(
    Map<String, CierreMensualModel> previous,
    Map<String, CierreMensualModel> next,
  ) {
    return mapEquals(previous, next);
  }

  /// Lee todos los cierres materializados de la empresa (excluyendo el documento de lock).
  Future<Map<String, CierreMensualModel>> getCierresMap(String idEmpresa) async {
    if (idEmpresa.isEmpty) return {};
    final snap = await _db
        .collection('cierres_mensuales')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .get();
    return normalizeCierresDocs(
      snap.docs.map((doc) => MapEntry(doc.id, doc.data())),
    );
  }

  Future<CierreMensualModel?> getCierre(String idEmpresa, String monthKey) async {
    if (idEmpresa.isEmpty || monthKey.isEmpty) return null;
    final doc = await _db
        .collection('cierres_mensuales')
        .doc(docIdFor(idEmpresa, monthKey))
        .get();
    if (!doc.exists || doc.data() == null) return null;
    return CierreMensualModel.fromMap(doc.data()!);
  }

  /// Busca el mes más antiguo con viajes o gastos registrados (2 lecturas `.limit(1)` Spark-safe).
  Future<String?> findEarliestRecordMonthKey(String idEmpresa) =>
      _findEarliestRecordMonthKey(idEmpresa);

  /// Bloquea de forma inmutable un cierre mensual (`locked: true`) persistiendo
  /// `lockedAt`, `lockedBy` y snapshots históricos (`taxParamsSnapshot`, `nominaSnapshot`) (`CNT-008`).
  /// Si el cierre aún no estaba materializado, lo calcula primero y luego lo bloquea.
  Future<CierreMensualModel> lockMonth({
    required String idEmpresa,
    required String yearMonth,
    required String adminUid,
    String? adminNombre,
  }) async {
    if (idEmpresa.trim().isEmpty) {
      throw ArgumentError('idEmpresa es obligatorio para bloquear un cierre mensual.');
    }
    if (!isValidMonthKey(yearMonth)) {
      throw ArgumentError('Periodo inválido (formato esperado YYYY-MM): "$yearMonth".');
    }
    if (adminUid.trim().isEmpty) {
      throw ArgumentError('adminUid es obligatorio para bloquear un cierre mensual.');
    }

    final cleanMonth = yearMonth.trim();
    return _runWithLock<CierreMensualModel>(
      idEmpresa: idEmpresa,
      action: (lockOwnerId) async {
        final docRef = _db.collection('cierres_mensuales').doc(docIdFor(idEmpresa, cleanMonth));
        final existingSnap = await docRef.get();
        if (existingSnap.exists && existingSnap.data() != null) {
          final existing = CierreMensualModel.fromMap(existingSnap.data()!);
          if (existing.locked) {
            return existing;
          }
        }

        final configSnap =
            await _db.collection('configuraciones_empresa').doc(idEmpresa).get();
        final config = (configSnap.exists && configSnap.data() != null)
            ? CompanyConfigModel.fromMap(configSnap.data()!, configSnap.id)
            : CompanyConfigModel(idEmpresa: idEmpresa);

        final existingCierres = await getCierresMap(idEmpresa);
        final periodDate = parseMonthKey(cleanMonth);
        final mUtm = config.getUtmForMonth(cleanMonth);

        CierreMensualModel target;
        if (existingSnap.exists && existingSnap.data() != null) {
          final current = CierreMensualModel.fromMap(existingSnap.data()!);
          Map<String, dynamic>? taxSnap = current.taxParamsSnapshot;
          Map<String, dynamic>? nominaSnap = current.nominaSnapshot;
          if (taxSnap == null || nominaSnap == null) {
            final driversSnap = await _db
                .collection('usuarios')
                .where('idEmpresa', isEqualTo: idEmpresa)
                .get();
            final drivers = driversSnap.docs
                .map((d) => UserModel.fromMap(d.data(), d.id))
                .where((u) => u.isDriverRosterMember)
                .toList();
            taxSnap ??= buildTaxParamsSnapshot(
              config: config,
              periodDate: periodDate,
              utmAplicada: current.utmAplicada ?? mUtm,
            );
            nominaSnap ??= buildNominaSnapshot(
              config: config,
              drivers: drivers,
              periodDate: periodDate,
            );
          }
          target = current.copyWith(
            utmAplicada: current.utmAplicada ?? mUtm,
            remanenteUtm: current.remanenteUtm ??
                clpToUtm(current.nuevoRemanenteFavor, current.utmAplicada ?? mUtm),
            locked: true,
            lockedAt: _nowProvider(),
            lockedBy: adminUid.trim(),
            taxParamsSnapshot: taxSnap,
            nominaSnapshot: nominaSnap,
          );
        } else {
          final initialCarry = _resolveInitialCarryoverForMonth(
            targetMonthKey: cleanMonth,
            config: config,
            existingCierres: existingCierres,
          );
          final computed = await _computeCascade(
            idEmpresa: idEmpresa,
            config: config,
            fromMonthKey: cleanMonth,
            toMonthKey: cleanMonth,
            initialCarryover: initialCarry,
            existingCierres: existingCierres,
          );
          if (computed.isEmpty) {
            throw StateError('No fue posible calcular el cierre para $cleanMonth.');
          }
          target = computed.first.copyWith(
            locked: true,
            lockedAt: _nowProvider(),
            lockedBy: adminUid.trim(),
          );
        }

        final lockRef = _db.collection(lockCollection).doc(lockDocIdFor(idEmpresa));
        final lockSnap = await lockRef.get();
        if (!lockSnap.exists || lockSnap.data()?['lockOwnerId'] != lockOwnerId) {
          throw StateError('Lock inválido o expirado antes de bloquear cierre mensual.');
        }

        final auditId = const Uuid().v4();
        final auditLog = AuditLogModel(
          id: auditId,
          idUsuario: adminUid.trim(),
          nombreUsuario: (adminNombre != null && adminNombre.trim().isNotEmpty)
              ? adminNombre.trim()
              : 'Administrador',
          idEmpresa: idEmpresa,
          accion: 'BLOQUEO_CIERRE_MENSUAL',
          coleccion: 'cierres_mensuales',
          documentoId: docIdFor(idEmpresa, cleanMonth),
          detalles: {
            'monthKey': cleanMonth,
            'remanenteUtm': target.remanenteUtm,
            'utmAplicada': target.utmAplicada,
            'totalF29Pagar': target.totalF29Pagar,
          },
          fecha: _nowProvider(),
        );
        final auditPayload = auditLog.toMap();
        auditPayload['fecha'] = FieldValue.serverTimestamp();

        final batch = _db.batch();
        batch.set(
          docRef,
          target.toMap(
            useServerTimestamp: true,
            useLockedAtServerTimestamp: true,
          ),
        );
        batch.set(_db.collection('auditoria').doc(auditId), auditPayload);
        await batch.commit();

        return target;
      },
    );
  }

  /// Reabre un cierre mensual bloqueado exigiendo `motivo` auditado (`>= 5` caracteres) (`CNT-008`).
  Future<void> unlockMonth({
    required String idEmpresa,
    required String yearMonth,
    required String adminUid,
    required String motivo,
    String? adminNombre,
  }) async {
    if (idEmpresa.trim().isEmpty) {
      throw ArgumentError('idEmpresa es obligatorio para reabrir un cierre mensual.');
    }
    if (!isValidMonthKey(yearMonth)) {
      throw ArgumentError('Periodo inválido (formato esperado YYYY-MM): "$yearMonth".');
    }
    if (adminUid.trim().isEmpty) {
      throw ArgumentError('adminUid es obligatorio para reabrir un cierre mensual.');
    }
    final cleanMotivo = SecurityUtils.sanitizeText(motivo.trim());
    if (cleanMotivo.length < 5) {
      throw ArgumentError(
        'El motivo de reapertura es obligatorio y debe tener al menos 5 caracteres.',
      );
    }

    final cleanMonth = yearMonth.trim();
    final docId = docIdFor(idEmpresa, cleanMonth);
    final docRef = _db.collection('cierres_mensuales').doc(docId);
    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    await _db.runTransaction<void>((tx) async {
      final snap = await tx.get(docRef);
      if (!snap.exists || snap.data() == null) {
        throw StateError('El cierre mensual $cleanMonth no existe.');
      }

      final auditLog = AuditLogModel(
        id: auditId,
        idUsuario: adminUid.trim(),
        nombreUsuario: (adminNombre != null && adminNombre.trim().isNotEmpty)
            ? adminNombre.trim()
            : 'Administrador',
        idEmpresa: idEmpresa,
        accion: 'REAPERTURA_CIERRE_MENSUAL',
        coleccion: 'cierres_mensuales',
        documentoId: docId,
        detalles: {
          'monthKey': cleanMonth,
          'motivo': cleanMotivo,
        },
        fecha: _nowProvider(),
      );
      final auditPayload = auditLog.toMap();
      auditPayload['fecha'] = FieldValue.serverTimestamp();

      tx.update(docRef, {
        'locked': false,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      tx.set(auditRef, auditPayload);
    });
  }

  /// Recalcula explícitamente un período (y su cascada hacia meses posteriores abiertos),
  /// omitiendo siempre meses con `locked == true` (`CNT-008`).
  Future<int> recalculateMonth(String idEmpresa, String yearMonth) async {
    if (idEmpresa.isEmpty || !isValidMonthKey(yearMonth)) return 0;
    final cleanMonth = yearMonth.trim();
    final existing = await getCierre(idEmpresa, cleanMonth);
    if (existing != null && existing.locked) {
      return 0;
    }

    final configSnap =
        await _db.collection('configuraciones_empresa').doc(idEmpresa).get();
    if (!configSnap.exists || configSnap.data() == null) return 0;
    final config = CompanyConfigModel.fromMap(configSnap.data()!, configSnap.id);

    final currentKey = monthKeyFromDate(_nowProvider());
    final lastClosedKey = previousMonthKey(currentKey);
    final toKey = cleanMonth.compareTo(lastClosedKey) > 0 ? cleanMonth : lastClosedKey;

    return _runWithLock<int>(
      idEmpresa: idEmpresa,
      action: (lockOwnerId) async {
        final existingCierres = await getCierresMap(idEmpresa);
        final initialCarry = _resolveInitialCarryoverForMonth(
          targetMonthKey: cleanMonth,
          config: config,
          existingCierres: existingCierres,
        );
        final cierres = await _computeCascade(
          idEmpresa: idEmpresa,
          config: config,
          fromMonthKey: cleanMonth,
          toMonthKey: toKey,
          initialCarryover: initialCarry,
          existingCierres: existingCierres,
        );
        await _verifyLockAndCommitBatches(
          idEmpresa: idEmpresa,
          lockOwnerId: lockOwnerId,
          cierres: cierres,
        );
        return cierres.length;
      },
    );
  }

  /// Bootstrapping inicial de cierres históricos desde [periodoInicioRemanente] hasta currentMonth - 1.
  /// Si hay remanente > 0 sin mes-ancla, retorna `needsAnchorPrompt: true` sin asumir 0 ni el mes actual.
  Future<CierreBootstrapResult> ensureBootstrapped(
    String idEmpresa, {
    String? anchorMonthOverride,
  }) async {
    if (idEmpresa.isEmpty) return const CierreBootstrapResult();

    final configRef = _db.collection('configuraciones_empresa').doc(idEmpresa);
    final configSnap = await configRef.get();
    if (!configSnap.exists || configSnap.data() == null) {
      return const CierreBootstrapResult();
    }

    var config = CompanyConfigModel.fromMap(configSnap.data()!, configSnap.id);
    if (config.cierresMigrados) {
      return const CierreBootstrapResult(alreadyMigrated: true);
    }

    String? anchor = isValidMonthKey(anchorMonthOverride)
        ? anchorMonthOverride!.trim()
        : (isValidMonthKey(config.periodoInicioRemanente)
            ? config.periodoInicioRemanente!.trim()
            : null);

    if (config.remanenteCreditoFiscalAcumulado > 0 && anchor == null) {
      return CierreBootstrapResult(
        alreadyMigrated: false,
        needsAnchorPrompt: true,
        initialRemanente: config.remanenteCreditoFiscalAcumulado,
      );
    }

    anchor ??= await _findEarliestRecordMonthKey(idEmpresa);

    final now = _nowProvider();
    final currentMonthKey = monthKeyFromDate(now);
    final lastClosedKey = previousMonthKey(currentMonthKey);

    if (anchorMonthOverride != null && isValidMonthKey(anchorMonthOverride)) {
      await configRef.set(
        {'periodoInicioRemanente': anchorMonthOverride.trim()},
        SetOptions(merge: true),
      );
      config = config.copyWith(periodoInicioRemanente: anchorMonthOverride.trim());
    }

    int writtenCount = 0;
    if (anchor != null && anchor.compareTo(lastClosedKey) <= 0) {
      writtenCount = await _runWithLock(
        idEmpresa: idEmpresa,
        action: (lockOwnerId) async {
          final existingCierres = await getCierresMap(idEmpresa);
          final cierres = await _computeCascade(
            idEmpresa: idEmpresa,
            config: config.copyWith(periodoInicioRemanente: anchor),
            fromMonthKey: anchor!,
            toMonthKey: lastClosedKey,
            initialCarryover: _CarryoverState(
              clpFallback: config.remanenteCreditoFiscalAcumulado,
              isAnchorSeed: true,
            ),
            existingCierres: existingCierres,
          );
          await _verifyLockAndCommitBatches(
            idEmpresa: idEmpresa,
            lockOwnerId: lockOwnerId,
            cierres: cierres,
            markMigratedConfig: true,
            anchorToPersist: anchor,
          );
          return cierres.length;
        },
      );
    } else {
      await configRef.set(
        {
          'cierresMigrados': true,
          'periodoInicioRemanente': ?anchor,
        },
        SetOptions(merge: true),
      );
    }

    return CierreBootstrapResult(
      alreadyMigrated: false,
      needsAnchorPrompt: false,
      migratedCount: writtenCount,
    );
  }

  Future<String?> _findEarliestRecordMonthKey(String idEmpresa) async {
    String? earliestKey;

    final tripsSnap = await _db
        .collection('viajes')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .orderBy('startDate', descending: false)
        .limit(1)
        .get();
    if (tripsSnap.docs.isNotEmpty) {
      final dt = TmsBackbone.parseDate(tripsSnap.docs.first.data()['startDate']);
      earliestKey = monthKeyFromDate(dt);
    }

    final expensesSnap = await _db
        .collection('gastos')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .orderBy('date', descending: false)
        .limit(1)
        .get();
    if (expensesSnap.docs.isNotEmpty) {
      final dt = TmsBackbone.parseDate(expensesSnap.docs.first.data()['date']);
      final expKey = monthKeyFromDate(dt);
      if (earliestKey == null || expKey.compareTo(earliestKey) < 0) {
        earliestKey = expKey;
      }
    }

    return earliestKey;
  }

  /// Encola en SharedPreferences el mes más antiguo pendiente de recálculo y lo ejecuta en segundo plano
  /// sin bloquear el hilo de guardado de viajes/gastos.
  Future<void> queueRecalculation(
    String idEmpresa,
    DateTime mesEditado, {
    void Function(bool success, String? error)? onFinished,
  }) async {
    if (idEmpresa.isEmpty) return;
    final editedKey = monthKeyFromDate(mesEditado);
    final currentKey = monthKeyFromDate(_nowProvider());
    if (editedKey.compareTo(currentKey) >= 0) return;

    final prefs = await SharedPreferences.getInstance();
    final key = pendingPrefsKey(idEmpresa);
    final existing = prefs.getString(key);
    final targetKey = (existing != null && existing.compareTo(editedKey) < 0)
        ? existing
        : editedKey;
    await prefs.setString(key, targetKey);

    if (_disposed) return;

    _debounceTimers.remove(idEmpresa)?.cancel();
    if (_debounceDuration <= Duration.zero) {
      unawaited(processPendingRecalculation(idEmpresa, onFinished: onFinished));
      return;
    }

    _debounceTimers[idEmpresa] = Timer(_debounceDuration, () {
      _debounceTimers.remove(idEmpresa);
      if (_disposed) return;
      unawaited(processPendingRecalculation(idEmpresa, onFinished: onFinished));
    });
  }

  /// Verifica si existe una tarea pendiente en SharedPreferences y la ejecuta (útil al iniciar sesión admin o en tests).
  Future<int> processPendingRecalculation(
    String idEmpresa, {
    void Function(bool success, String? error)? onFinished,
  }) async {
    if (idEmpresa.isEmpty) return 0;
    _debounceTimers.remove(idEmpresa)?.cancel();
    if (_activeTasks.containsKey(idEmpresa)) {
      return _activeTasks[idEmpresa]!;
    }

    final future = _executePendingInternal(idEmpresa, onFinished: onFinished);
    _activeTasks[idEmpresa] = future;
    try {
      return await future;
    } finally {
      unawaited(_activeTasks.remove(idEmpresa));
    }
  }

  Future<int> _executePendingInternal(
    String idEmpresa, {
    void Function(bool success, String? error)? onFinished,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = pendingPrefsKey(idEmpresa);
      final pendingMonth = prefs.getString(key);
      if (pendingMonth == null || !isValidMonthKey(pendingMonth)) {
        return 0;
      }

      final configRef = _db.collection('configuraciones_empresa').doc(idEmpresa);
      final configSnap = await configRef.get();
      if (!configSnap.exists || configSnap.data() == null) {
        await prefs.remove(key);
        return 0;
      }
      final config = CompanyConfigModel.fromMap(configSnap.data()!, configSnap.id);

      var fromKey = pendingMonth;
      final anchor = isValidMonthKey(config.periodoInicioRemanente)
          ? config.periodoInicioRemanente!.trim()
          : null;
      if (anchor != null && fromKey.compareTo(anchor) < 0) {
        fromKey = anchor;
      }

      final currentKey = monthKeyFromDate(_nowProvider());
      final lastClosedKey = previousMonthKey(currentKey);
      if (fromKey.compareTo(lastClosedKey) > 0) {
        await prefs.remove(key);
        onFinished?.call(true, null);
        return 0;
      }

      final updatedCount = await _runWithLock(
        idEmpresa: idEmpresa,
        action: (lockOwnerId) async {
          final existingCierres = await getCierresMap(idEmpresa);
          final initialCarryover = _resolveInitialCarryoverForMonth(
            targetMonthKey: fromKey,
            config: config,
            existingCierres: existingCierres,
          );

          final cierres = await _computeCascade(
            idEmpresa: idEmpresa,
            config: config,
            fromMonthKey: fromKey,
            toMonthKey: lastClosedKey,
            initialCarryover: initialCarryover,
            existingCierres: existingCierres,
          );

          await _verifyLockAndCommitBatches(
            idEmpresa: idEmpresa,
            lockOwnerId: lockOwnerId,
            cierres: cierres,
          );
          return cierres.length;
        },
      );

      // Si durante la ejecución no se encoló un mes aún más antiguo, limpiar cola
      final latestPending = prefs.getString(key);
      if (latestPending == null || latestPending.compareTo(pendingMonth) >= 0) {
        await prefs.remove(key);
      } else {
        // Quedó un mes más antiguo pendiente -> reintentar en cascada
        return await _executePendingInternal(idEmpresa, onFinished: onFinished);
      }

      _statusController.add(CierreRecalcStatus(
        idEmpresa: idEmpresa,
        success: true,
        updatedCount: updatedCount,
      ));
      onFinished?.call(true, null);
      return updatedCount;
    } catch (e) {
      AppLogger.e('Error en CierreMensualService', e);
      final isLockBusy = e is CierreLockBusyException ||
          (e is StateError && e.message.contains('Lock de cierres mensuales ocupado'));
      _statusController.add(CierreRecalcStatus(
        idEmpresa: idEmpresa,
        success: false,
        lockBusy: isLockBusy,
        error: e.toString(),
      ));
      onFinished?.call(false, e.toString());
      return 0;
    }
  }

  _CarryoverState _resolveInitialCarryoverForMonth({
    required String targetMonthKey,
    required CompanyConfigModel config,
    required Map<String, CierreMensualModel> existingCierres,
  }) {
    final anchor = isValidMonthKey(config.periodoInicioRemanente)
        ? config.periodoInicioRemanente!.trim()
        : null;

    // CNT-007 Bug 2: jamás aplicar remanente de compra de camión a meses previos al ancla.
    if (anchor != null && targetMonthKey.compareTo(anchor) < 0) {
      return const _CarryoverState(clpFallback: 0.0, utm: 0.0);
    }

    if (anchor != null && targetMonthKey == anchor) {
      return _CarryoverState(
        clpFallback: config.remanenteCreditoFiscalAcumulado,
        isAnchorSeed: true,
      );
    }

    final prevKey = previousMonthKey(targetMonthKey);
    final prevCierre = existingCierres[prevKey];
    if (prevCierre != null) {
      if (prevCierre.remanenteUtm != null) {
        return _CarryoverState(
          clpFallback: prevCierre.nuevoRemanenteFavor,
          utm: prevCierre.remanenteUtm!,
        );
      }
      return _CarryoverState(
        clpFallback: prevCierre.nuevoRemanenteFavor,
        fromLegacyWithoutUtm: prevCierre.nuevoRemanenteFavor > 0,
      );
    }

    if (anchor == null) {
      return _CarryoverState(
        clpFallback: config.remanenteCreditoFiscalAcumulado,
        isAnchorSeed: config.remanenteCreditoFiscalAcumulado > 0,
      );
    }
    return const _CarryoverState(clpFallback: 0.0, utm: 0.0);
  }

  Future<List<CierreMensualModel>> _computeCascade({
    required String idEmpresa,
    required CompanyConfigModel config,
    required String fromMonthKey,
    required String toMonthKey,
    required _CarryoverState initialCarryover,
    required Map<String, CierreMensualModel> existingCierres,
  }) async {
    final months = monthsBetweenInclusive(fromMonthKey, toMonthKey);
    if (months.isEmpty) return const [];

    final rangeStart = parseMonthKey(fromMonthKey);
    final endDt = parseMonthKey(toMonthKey);
    final rangeEndExclusive = DateTime(endDt.year, endDt.month + 1, 1);

    final startIso = rangeStart.toIso8601String();
    final endIso = rangeEndExclusive.toIso8601String();

    final results = await Future.wait([
      _db
          .collection('viajes')
          .where('idEmpresa', isEqualTo: idEmpresa)
          .where('startDate', isGreaterThanOrEqualTo: startIso)
          .where('startDate', isLessThan: endIso)
          .get(),
      _db
          .collection('gastos')
          .where('idEmpresa', isEqualTo: idEmpresa)
          .where('date', isGreaterThanOrEqualTo: startIso)
          .where('date', isLessThan: endIso)
          .get(),
      _db
          .collection('usuarios')
          .where('idEmpresa', isEqualTo: idEmpresa)
          .get(),
      _db
          .collection('vehiculos')
          .where('idEmpresa', isEqualTo: idEmpresa)
          .get(),
    ]);

    final allTrips = results[0].docs.map((d) => TripModel.fromMap(d.data(), d.id)).toList();
    final allExpenses = results[1].docs.map((d) => ExpenseModel.fromMap(d.data(), d.id)).toList();
    final drivers = results[2].docs
        .map((d) => UserModel.fromMap(d.data(), d.id))
        .where((u) => u.isDriverRosterMember)
        .toList();
    final vehicles = results[3].docs.map((d) => VehicleModel.fromMap(d.data(), d.id)).toList();

    final cierresToWrite = <CierreMensualModel>[];
    var carryover = initialCarryover;

    for (final mKey in months) {
      // CNT-008: jamás sobrescribir meses bloqueados (`locked == true`),
      // pero sí preservar el encadenamiento de su `remanenteUtm` hacia meses abiertos posteriores.
      final existing = existingCierres[mKey];
      if (existing != null && existing.locked) {
        if (existing.remanenteUtm != null) {
          carryover = _CarryoverState(
            clpFallback: existing.nuevoRemanenteFavor,
            utm: existing.remanenteUtm!,
          );
        } else {
          carryover = _CarryoverState(
            clpFallback: existing.nuevoRemanenteFavor,
            fromLegacyWithoutUtm: existing.nuevoRemanenteFavor > 0,
          );
        }
        continue;
      }

      final mStart = parseMonthKey(mKey);
      final mEnd = DateTime(mStart.year, mStart.month + 1, 1);

      final mTrips = allTrips
          .where((t) =>
              !t.startDate.isBefore(mStart) &&
              t.startDate.isBefore(mEnd) &&
              TripModel.estadosRealizados.contains(t.status))
          .toList();
      final mExpenses = allExpenses
          .where((e) => !e.date.isBefore(mStart) && e.date.isBefore(mEnd))
          .toList();

      final mUtm = config.getUtmForMonth(mKey);
      final mDiesel = config.getDieselManualForMonth(mKey) ?? config.precioDieselNeto;

      // CNT-007: reajuste en UTM (Art. 27 D.L. 825)
      final double remanenteAnteriorReajustadoClp;
      final double? remanenteAnteriorUtm;
      final bool sinReajusteUtm;
      if (carryover.isAnchorSeed) {
        remanenteAnteriorReajustadoClp = carryover.clpFallback;
        remanenteAnteriorUtm =
            remanenteAnteriorReajustadoClp > 0 ? clpToUtm(remanenteAnteriorReajustadoClp, mUtm) : 0.0;
        sinReajusteUtm = false;
      } else if (carryover.utm != null) {
        remanenteAnteriorUtm = carryover.utm!;
        remanenteAnteriorReajustadoClp = utmToClp(remanenteAnteriorUtm, mUtm);
        sinReajusteUtm = false;
      } else {
        remanenteAnteriorUtm = null;
        remanenteAnteriorReajustadoClp = carryover.clpFallback;
        sinReajusteUtm = carryover.fromLegacyWithoutUtm;
      }

      final summary = ChileanFinancialCalculator.calculateCompanySummary(
        allDrivers: drivers,
        monthlyTrips: mTrips,
        directExpenses: mExpenses,
        config: config,
        vehicles: vehicles,
        customUtmValue: mUtm,
        customDieselValue: mDiesel,
        customRemanenteAnterior: remanenteAnteriorReajustadoClp,
        periodDate: mStart,
      );

      final nuevoRemanenteClp = summary['nuevoRemanenteFavor'] ?? 0.0;
      final nuevoRemanenteUtm =
          nuevoRemanenteClp > 0 ? clpToUtm(nuevoRemanenteClp, mUtm) : 0.0;

      cierresToWrite.add(
        CierreMensualModel(
          idEmpresa: idEmpresa,
          monthKey: mKey,
          ivaDebito: summary['ivaDebito'] ?? 0.0,
          ivaCredito: summary['ivaCredito'] ?? 0.0,
          recuperacionIepd: summary['recuperacionDiesel'] ?? 0.0,
          remanenteAnterior: remanenteAnteriorReajustadoClp,
          nuevoRemanenteFavor: nuevoRemanenteClp,
          ppm: summary['ppmObligatorio'] ?? 0.0,
          updatedAt: _nowProvider(),
          ingresosNetos: summary['ingresosNetos'] ?? 0.0,
          gastosNetos: summary['gastosNetos'] ?? 0.0,
          costosPersonal: summary['costosPersonal'] ?? 0.0,
          gastosBrutos: summary['gastosBrutos'] ?? 0.0,
          resultadoOperacional: summary['resultadoOperacional'] ?? 0.0,
          totalF29Pagar: summary['totalF29Pagar'] ?? 0.0,
          flujoCajaReal: summary['flujoCajaReal'] ?? 0.0,
          flujoCajaSinIva: summary['flujoCajaSinIva'] ?? 0.0,
          viajesCount: mTrips.where((t) => t.isRealizadoOperativo).length,
          remanenteUtm: nuevoRemanenteUtm,
          utmAplicada: mUtm,
          remanenteAnteriorUtm: remanenteAnteriorUtm,
          remanenteAnteriorReajustadoClp: remanenteAnteriorReajustadoClp,
          remanenteSinReajusteUtm: sinReajusteUtm,
          locked: false,
          taxParamsSnapshot: buildTaxParamsSnapshot(
            config: config,
            periodDate: mStart,
            utmAplicada: mUtm,
          ),
          nominaSnapshot: buildNominaSnapshot(
            config: config,
            drivers: drivers,
            periodDate: mStart,
          ),
        ),
      );

      carryover = _CarryoverState(
        clpFallback: nuevoRemanenteClp,
        utm: nuevoRemanenteUtm,
      );
    }

    return cierresToWrite;
  }

  Future<T> _runWithLock<T>({
    required String idEmpresa,
    required Future<T> Function(String lockOwnerId) action,
  }) async {
    final lockRef = _db.collection(lockCollection).doc(lockDocIdFor(idEmpresa));
    final lockOwnerId =
        '${DateTime.now().microsecondsSinceEpoch}_${math.Random().nextInt(1 << 30)}';

    // Adquirir lock con runTransaction (expiración 60s)
    await _db.runTransaction<void>((tx) async {
      final snap = await tx.get(lockRef);
      final now = _nowProvider();
      if (snap.exists && snap.data() != null) {
        final data = snap.data()!;
        final existingOwner = data['lockOwnerId']?.toString() ?? '';
        final expiresAt = TmsBackbone.parseNullableDate(data['expiresAt']);
        if (existingOwner.isNotEmpty &&
            existingOwner != lockOwnerId &&
            (expiresAt == null || expiresAt.isAfter(now))) {
          throw CierreLockBusyException(
            'Lock de cierres mensuales ocupado por $existingOwner',
          );
        }
      }
      tx.set(lockRef, {
        'idEmpresa': idEmpresa,
        'lockOwnerId': lockOwnerId,
        'acquiredAt': now.toIso8601String(),
        'updatedAt': now.toIso8601String(),
        'expiresAt': now.add(_lockTtl).toIso8601String(),
      });
    });

    final heartbeatTimer = Timer.periodic(_heartbeatInterval, (_) {
      final refreshNow = _nowProvider();
      lockRef
          .set({
            'idEmpresa': idEmpresa,
            'lockOwnerId': lockOwnerId,
            'updatedAt': refreshNow.toIso8601String(),
            'expiresAt': refreshNow.add(_lockTtl).toIso8601String(),
          }, SetOptions(merge: true))
          .catchError((_) {});
    });

    try {
      return await action(lockOwnerId);
    } finally {
      heartbeatTimer.cancel();
      try {
        await _db.runTransaction<void>((tx) async {
          final snap = await tx.get(lockRef);
          if (snap.exists && snap.data()?['lockOwnerId'] == lockOwnerId) {
            tx.delete(lockRef);
          }
        });
      } catch (_) {}
    }
  }

  @visibleForTesting
  Future<T> runWithLockForTest<T>({
    required String idEmpresa,
    required Future<T> Function(String lockOwnerId) action,
  }) =>
      _runWithLock(idEmpresa: idEmpresa, action: action);

  Future<void> _verifyLockAndCommitBatches({
    required String idEmpresa,
    required String lockOwnerId,
    required List<CierreMensualModel> cierres,
    bool markMigratedConfig = false,
    String? anchorToPersist,
  }) async {
    final lockRef = _db.collection(lockCollection).doc(lockDocIdFor(idEmpresa));
    final lockSnap = await lockRef.get();
    if (!lockSnap.exists || lockSnap.data()?['lockOwnerId'] != lockOwnerId) {
      throw StateError('Lock inválido o expirado antes de confirmar cierres mensuales');
    }

    final ops = <void Function(WriteBatch batch)>[];
    for (final c in cierres) {
      if (c.locked) continue;
      final ref = _db.collection('cierres_mensuales').doc(docIdFor(idEmpresa, c.monthKey));
      ops.add((batch) => batch.set(ref, c.toMap(useServerTimestamp: true)));
    }

    if (markMigratedConfig) {
      final configRef = _db.collection('configuraciones_empresa').doc(idEmpresa);
      ops.add((batch) => batch.set(
            configRef,
            {
              'cierresMigrados': true,
              'periodoInicioRemanente': ?anchorToPersist,
            },
            SetOptions(merge: true),
          ));
    }

    for (int i = 0; i < ops.length; i += _maxOpsPerBatch) {
      final end = math.min(i + _maxOpsPerBatch, ops.length);
      final batch = _db.batch();
      for (int j = i; j < end; j++) {
        ops[j](batch);
      }
      await batch.commit();
    }
  }
}
