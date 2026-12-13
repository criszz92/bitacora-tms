import 'dart:async';
import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../core/utils/chilean_financial_calculator.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../models/company_config_model.dart';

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
  });

  Map<String, dynamic> toMap({bool useServerTimestamp = false}) {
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
        other.viajesCount == viajesCount;
  }

  @override
  int get hashCode => Object.hash(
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
      );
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
/// cola persistente en SharedPreferences y recálculo en cascada con lock transaccional + heartbeat.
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
          final cierres = await _computeCascade(
            idEmpresa: idEmpresa,
            config: config.copyWith(periodoInicioRemanente: anchor),
            fromMonthKey: anchor!,
            toMonthKey: lastClosedKey,
            initialRemanente: config.remanenteCreditoFiscalAcumulado,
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
      _activeTasks.remove(idEmpresa);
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
          double initialRemanente;
          if (anchor != null && fromKey == anchor) {
            initialRemanente = config.remanenteCreditoFiscalAcumulado;
          } else {
            final prevKey = previousMonthKey(fromKey);
            final prevCierre = await getCierre(idEmpresa, prevKey);
            initialRemanente =
                prevCierre?.nuevoRemanenteFavor ?? config.remanenteCreditoFiscalAcumulado;
          }

          final cierres = await _computeCascade(
            idEmpresa: idEmpresa,
            config: config,
            fromMonthKey: fromKey,
            toMonthKey: lastClosedKey,
            initialRemanente: initialRemanente,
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
      debugPrint('Error en CierreMensualService: $e');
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

  Future<List<CierreMensualModel>> _computeCascade({
    required String idEmpresa,
    required CompanyConfigModel config,
    required String fromMonthKey,
    required String toMonthKey,
    required double initialRemanente,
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
          .where('rol', isEqualTo: 'CHOFER')
          .get(),
      _db
          .collection('vehiculos')
          .where('idEmpresa', isEqualTo: idEmpresa)
          .get(),
    ]);

    final allTrips = results[0].docs.map((d) => TripModel.fromMap(d.data(), d.id)).toList();
    final allExpenses = results[1].docs.map((d) => ExpenseModel.fromMap(d.data(), d.id)).toList();
    final drivers = results[2].docs.map((d) => UserModel.fromMap(d.data(), d.id)).toList();
    final vehicles = results[3].docs.map((d) => VehicleModel.fromMap(d.data(), d.id)).toList();

    final cierres = <CierreMensualModel>[];
    double remanenteArrastre = initialRemanente;

    for (final mKey in months) {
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

      final mUtm = config.utmHistory[mKey] ?? config.valorUTM;
      final mDiesel = config.getDieselManualForMonth(mKey) ?? config.precioDieselNeto;

      final summary = ChileanFinancialCalculator.calculateCompanySummary(
        allDrivers: drivers,
        monthlyTrips: mTrips,
        directExpenses: mExpenses,
        config: config,
        vehicles: vehicles,
        customUtmValue: mUtm,
        customDieselValue: mDiesel,
        customRemanenteAnterior: remanenteArrastre,
      );

      final nuevoRemanente = summary['nuevoRemanenteFavor'] ?? 0.0;

      cierres.add(
        CierreMensualModel(
          idEmpresa: idEmpresa,
          monthKey: mKey,
          ivaDebito: summary['ivaDebito'] ?? 0.0,
          ivaCredito: summary['ivaCredito'] ?? 0.0,
          recuperacionIepd: summary['recuperacionDiesel'] ?? 0.0,
          remanenteAnterior: remanenteArrastre,
          nuevoRemanenteFavor: nuevoRemanente,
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
        ),
      );

      remanenteArrastre = nuevoRemanente;
    }

    return cierres;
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
