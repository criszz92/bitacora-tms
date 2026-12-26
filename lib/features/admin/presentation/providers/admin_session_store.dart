// ignore_for_file: close_sinks
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../auth/domain/models/company_model.dart';
import '../../../auth/domain/models/invitation_model.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../chat/domain/models/fleet_message_model.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/shift_model.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../../trips/domain/models/viatico_model.dart';
import '../../../trips/domain/services/fuzzy_search_service.dart';
import '../../../trips/domain/services/route_tariff_baseline_service.dart';
import '../../data/repositories/admin_repository.dart';
import '../../domain/models/client_tariff_model.dart';
import '../../domain/models/company_config_model.dart';
import '../../domain/models/cotizacion_model.dart';
import '../../domain/models/cuenta_por_pagar_model.dart';
import '../../domain/models/incidencia_model.dart';
import '../../domain/models/liquidacion_model.dart';
import '../../domain/models/mantenimiento_model.dart';
import '../../domain/services/cierre_mensual_service.dart';

/// Caché de sesión en memoria por tenant (`idEmpresa`) para el Panel Web (Bloque 2).
///
/// Objetivos arquitectónicos (`HEIRLOG_MASTER_BLUEPRINT.md` Sección 8.3):
/// 1. Eliminar re-suscripciones y `.snapshots()` permanentes en vistas históricas/contables.
/// 2. Deduplicar en RAM conjuntos solapados (`viajes`, `gastos`, `viaticos`, `jornadas`).
/// 3. Soportar resincronización incremental tras mutaciones locales (`AdminCacheSyncBus`)
///    o retorno de *Idle Timeout* (`visibilityState == 'hidden'` o ~15 min inactivo),
///    usando exclusivamente los 24 índices compuestos ya desplegados.
class AdminSessionStore {
  final String idEmpresa;
  final AdminRepository _repo;
  final FuzzySearchService? _fuzzySearchService;
  final void Function(List<ClientTariffModel> clients)? _onClientsSynced;

  bool _disposed = false;
  StreamSubscription<AdminCacheMutationEvent>? _syncBusSub;
  StreamSubscription<CierreRecalcStatus>? _cierreStatusSub;

  // ── Contadores diagnósticos (exactos) ──────────────────────────────────────
  int _activeFirestoreSnapshotListeners = 0;
  int get activeFirestoreSnapshotListeners => _activeFirestoreSnapshotListeners;

  int _totalGetQueriesExecuted = 0;
  int get totalGetQueriesExecuted => _totalGetQueriesExecuted;

  int _catalogBundleReadAttempts = 0;
  int get catalogBundleReadAttempts => _catalogBundleReadAttempts;

  int _catalogBundleHits = 0;
  int get catalogBundleHits => _catalogBundleHits;

  int _catalogBundleFallbacks = 0;
  int get catalogBundleFallbacks => _catalogBundleFallbacks;

  bool _catalogBundleChecked = false;
  Future<void>? _inFlightCatalogBundle;

  /// Hidrata en **1 sola lectura `.get()`** (`empresas/{idEmpresa}/meta/catalogos`) los
  /// catálogos maestros del tenant (`vehiculos`, `usuarios`, `clientes`, `config`).
  /// Si el paquete aún no existe o supera el tamaño seguro, marca `_catalogBundleChecked = true`
  /// y cada catálogo realiza fallback transparente a su colección canónica (`Bloque 6A`).
  Future<void> _ensureCatalogBundleHydratedOnce() {
    if (_catalogBundleChecked || idEmpresa.isEmpty) return Future.value();
    final existing = _inFlightCatalogBundle;
    if (existing != null) return existing;

    final future = () async {
      try {
        _catalogBundleReadAttempts++;
        _totalGetQueriesExecuted++;
        final bundle = await _repo.getCatalogBundleOnce(idEmpresa);
        if (_disposed) return;
        _catalogBundleChecked = true;
        if (bundle == null) {
          _catalogBundleFallbacks++;
          return;
        }
        _catalogBundleHits++;

        if (!_vehiclesLoaded) {
          _vehiclesCache = List<VehicleModel>.unmodifiable(bundle.vehiculos);
          _vehiclesLoaded = true;
          _vehiclesStale = false;
          if (_vehiclesController.hasListener) {
            _emitTo(_vehiclesController, _vehiclesCache!);
          }
        }

        if (!_choferesLoaded) {
          _companyUsersCache = List<UserModel>.unmodifiable(bundle.usuarios);
          _choferesCache = List<UserModel>.unmodifiable(
            bundle.usuarios.where((u) => u.isDriverRosterMember),
          );
          _adminsCache = List<UserModel>.unmodifiable(
            bundle.usuarios.where((u) => u.isAdminRole),
          );
          _choferesLoaded = true;
          _choferesStale = false;
          if (_choferesController.hasListener) {
            _emitTo(_choferesController, _choferesCache!);
          }
          if (_adminsController.hasListener) {
            _emitTo(_adminsController, _adminsCache!);
          }
        }

        if (!_clientsLoaded && bundle.clientesPacked) {
          _clientsCache = List<ClientTariffModel>.unmodifiable(bundle.clientes);
          _clientsLoaded = true;
          _clientsStale = false;
          _onClientsSynced?.call(_clientsCache!);
          if (_clientsController.hasListener) {
            _emitTo(_clientsController, _clientsCache!);
          }
        }

        if (!_configLoaded && bundle.config != null) {
          _configCache = bundle.config;
          _configLoaded = true;
          _configStale = false;
          if (_configController.hasListener) {
            _emitTo(_configController, _configCache);
          }
        }
      } catch (_) {
        _catalogBundleChecked = true;
        _catalogBundleFallbacks++;
      } finally {
        _inFlightCatalogBundle = null;
      }
    }();

    _inFlightCatalogBundle = future;
    return future;
  }

  void registerLiveSnapshotStart() {
    _activeFirestoreSnapshotListeners++;
  }

  void registerLiveSnapshotStop() {
    if (_activeFirestoreSnapshotListeners > 0) {
      _activeFirestoreSnapshotListeners--;
    }
  }

  // ── Helpers de estado/controllers ──────────────────────────────────────────
  static String monthKey(DateTime dt) =>
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}';

  static DateTime _monthStart(DateTime dt) => DateTime(dt.year, dt.month, 1);
  static DateTime _monthEnd(DateTime dt) => DateTime(dt.year, dt.month + 1, 1);

  bool _shouldAcceptRecord(DateTime? existingUpdatedAt, DateTime? incomingUpdatedAt) {
    if (existingUpdatedAt == null || incomingUpdatedAt == null) return true;
    return !incomingUpdatedAt.isBefore(existingUpdatedAt);
  }

  void _emitTo<T>(StreamController<T> controller, T value) {
    if (_disposed || controller.isClosed) return;
    controller.add(value);
  }

  void _emitErrorTo<T>(StreamController<T> controller, Object error, StackTrace stack) {
    if (_disposed || controller.isClosed) return;
    controller.addError(error, stack);
  }

  // ── 1. VIAJES (deduplicados entre meses, histórico y Despacho Central) ─────
  final Map<String, TripModel> _tripsById = {};
  final Map<String, DateTime?> _tripUpdatedAt = {};
  final Set<String> _loadedTripMonths = {};
  final Set<String> _staleTripMonths = {};
  final Map<String, Future<void>> _inFlightTripMonths = {};
  final Map<String, StreamController<List<TripModel>>> _tripMonthControllers = {};
  final Map<String, Map<String, RouteTariffStats>> _baselineCache = {};
  final Map<String, Future<Map<String, RouteTariffStats>>> _inFlightBaselines = {};
  List<TripModel>? _cachedDispatchTrips;

  List<TripModel>? get cachedDispatchTrips => _cachedDispatchTrips;

  /// Todos los viajes ya cargados en memoria durante la sesión (0 lecturas Firestore extra).
  List<TripModel> get cachedSessionTrips => List<TripModel>.unmodifiable(_tripsById.values);

  /// Todos los gastos ya cargados en memoria durante la sesión (0 lecturas Firestore extra).
  List<ExpenseModel> get cachedSessionExpenses => List<ExpenseModel>.unmodifiable(_expensesById.values);

  /// Todos los viáticos ya cargados en memoria durante la sesión (0 lecturas Firestore extra).
  List<ViaticoModel> get cachedSessionViaticos => List<ViaticoModel>.unmodifiable(_viaticosById.values);

  /// Todas las liquidaciones ya cargadas en memoria durante la sesión (0 lecturas Firestore extra).
  List<LiquidacionModel> get cachedSessionLiquidaciones {
    final byId = <String, LiquidacionModel>{};
    for (final list in _liqByMonth.values) {
      for (final l in list) {
        byId[l.id] = l;
      }
    }
    return List<LiquidacionModel>.unmodifiable(byId.values);
  }

  // ── 1B. CUENTAS POR PAGAR (Bloque 2C · caché en memoria bajo demanda, 0 listeners) ──
  final Map<String, List<CuentaPorPagarModel>> _cxpByPeriodo = {};
  final Set<String> _staleCxpPeriodos = {};

  /// Todas las Cuentas por Pagar ya cargadas en memoria durante la sesión (0 lecturas extra).
  List<CuentaPorPagarModel> get cachedSessionCuentasPorPagar {
    final byId = <String, CuentaPorPagarModel>{};
    for (final list in _cxpByPeriodo.values) {
      for (final item in list) {
        byId[item.id] = item;
      }
    }
    return List<CuentaPorPagarModel>.unmodifiable(byId.values);
  }

  /// Almacena en caché el resultado bajo demanda `.get()` de un período CxP (`YYYY-MM`).
  void cacheCuentasPorPagarPeriodo(String periodoContable, List<CuentaPorPagarModel> items) {
    final key = periodoContable.trim().isEmpty ? '__ALL__' : periodoContable.trim();
    _cxpByPeriodo[key] = List<CuentaPorPagarModel>.unmodifiable(items);
    _staleCxpPeriodos.remove(key);
  }

  /// Retorna la lista cacheada del período CxP si no está marcada stale (o `null` si requiere `.get()`).
  List<CuentaPorPagarModel>? getCachedCuentasPorPagarPeriodo(String periodoContable) {
    final key = periodoContable.trim().isEmpty ? '__ALL__' : periodoContable.trim();
    if (_staleCxpPeriodos.contains(key)) return null;
    return _cxpByPeriodo[key];
  }

  // ── 1C. MANTENIMIENTO 2.0 (Bloque 2D / 6A · caché por año bajo demanda, 0 listeners) ──
  final Map<int?, List<MantenimientoModel>> _mantenimientosByYear = {};
  final Set<int?> _staleMantenimientosYears = {};

  List<MantenimientoModel> get cachedSessionMantenimientos {
    final byId = <String, MantenimientoModel>{};
    for (final list in _mantenimientosByYear.values) {
      for (final item in list) {
        byId[item.id] = item;
      }
    }
    return List<MantenimientoModel>.unmodifiable(byId.values);
  }

  void cacheMantenimientos(List<MantenimientoModel> items, {int? year}) {
    _mantenimientosByYear[year] = List<MantenimientoModel>.unmodifiable(items);
    _staleMantenimientosYears.remove(year);
  }

  List<MantenimientoModel>? getCachedMantenimientos({int? year}) {
    if (_staleMantenimientosYears.contains(year)) return null;
    return _mantenimientosByYear[year];
  }

  List<TripModel> _sliceTripsForMonth(String mKey) {
    final parts = mKey.split('-');
    final year = int.parse(parts[0]);
    final month = int.parse(parts[1]);
    final start = DateTime(year, month, 1);
    final end = DateTime(year, month + 1, 1);
    return _tripsById.values
        .where((t) => !t.startDate.isBefore(start) && t.startDate.isBefore(end))
        .toList();
  }

  Future<void> _ensureTripMonthLoaded(DateTime month, {bool force = false}) {
    final key = monthKey(month);
    if (!force && _loadedTripMonths.contains(key) && !_staleTripMonths.contains(key)) {
      return Future.value();
    }
    final existing = _inFlightTripMonths[key];
    if (existing != null) return existing;

    final future = () async {
      try {
        _totalGetQueriesExecuted++;
        final records = await _repo.getMonthlyTripsRecords(idEmpresa, _monthStart(month));
        if (_disposed) return;

        final start = _monthStart(month);
        final end = _monthEnd(month);
        final incomingIds = <String>{};

        for (final rec in records) {
          incomingIds.add(rec.id);
          if (_shouldAcceptRecord(_tripUpdatedAt[rec.id], rec.updatedAt)) {
            _tripsById[rec.id] = rec.model;
            _tripUpdatedAt[rec.id] = rec.updatedAt;
          }
        }

        // Reconciliar eliminaciones o cambios de mes dentro del rango completo consultado.
        if (records.length < 600) {
          final staleIds = _tripsById.entries
              .where((e) =>
                  !incomingIds.contains(e.key) &&
                  !e.value.startDate.isBefore(start) &&
                  e.value.startDate.isBefore(end))
              .map((e) => e.key)
              .toList();
          for (final id in staleIds) {
            _tripsById.remove(id);
            _tripUpdatedAt.remove(id);
          }
        }

        _loadedTripMonths.add(key);
        _staleTripMonths.remove(key);
        final ctrl = _tripMonthControllers[key];
        if (ctrl != null && ctrl.hasListener) {
          _emitTo(ctrl, _sliceTripsForMonth(key));
        }
      } catch (e, s) {
        final ctrl = _tripMonthControllers[key];
        if (ctrl != null && ctrl.hasListener && !_loadedTripMonths.contains(key)) {
          _emitErrorTo(ctrl, e, s);
        }
      } finally {
        _inFlightTripMonths.remove(key)?.ignore();
      }
    }();

    _inFlightTripMonths[key] = future;
    return future;
  }

  /// Obtiene viajes del mes reutilizando la memoria de sesión (`0` lecturas si ya está cargado).
  Future<List<TripModel>> getMonthlyTrips(DateTime month, {bool force = false}) async {
    final key = monthKey(month);
    await _ensureTripMonthLoaded(month, force: force);
    return _sliceTripsForMonth(key);
  }

  /// Stream reactivo sin `.snapshots()` para vistas mensuales/históricas/contables.
  Stream<List<TripModel>> watchMonthlyTrips(DateTime month) {
    if (idEmpresa.isEmpty) return Stream.value(const <TripModel>[]);
    final key = monthKey(month);
    final ctrl = _tripMonthControllers.putIfAbsent(
      key,
      () => StreamController<List<TripModel>>.broadcast(),
    );

    return Stream<List<TripModel>>.multi((emitter) {
      if (_loadedTripMonths.contains(key)) {
        emitter.add(_sliceTripsForMonth(key));
      }
      final sub = ctrl.stream.listen(
        emitter.add,
        onError: emitter.addError,
      );
      unawaited(_ensureTripMonthLoaded(month));
      emitter.onCancel = sub.cancel;
    });
  }

  /// Hidrata la memoria compartida desde el snapshot en vivo de `Despacho Central`
  /// con `0` lecturas adicionales a Firestore.
  void ingestLiveDispatchTrips(List<TripModel> liveTrips) {
    if (_disposed) return;
    _cachedDispatchTrips = List<TripModel>.unmodifiable(liveTrips);
    final touchedMonths = <String>{};
    for (final trip in liveTrips) {
      _tripsById[trip.id] = trip;
      touchedMonths.add(monthKey(trip.startDate));
    }
    for (final key in touchedMonths) {
      if (_loadedTripMonths.contains(key)) {
        final ctrl = _tripMonthControllers[key];
        if (ctrl != null && ctrl.hasListener) {
          _emitTo(ctrl, _sliceTripsForMonth(key));
        }
      }
    }
  }

  /// Baseline histórico cacheado por `(driverUid ?? '*')` para evitar re-leer 200 docs al volver de `autoDispose`.
  Future<Map<String, RouteTariffStats>> getRouteTariffBaseline({
    String? driverUid,
    int days = 90,
    int limit = 200,
    bool force = false,
  }) {
    final scopeKey = (driverUid != null && driverUid.isNotEmpty) ? driverUid : '*';
    if (!force && _baselineCache.containsKey(scopeKey)) {
      return Future.value(_baselineCache[scopeKey]!);
    }
    final existing = _inFlightBaselines[scopeKey];
    if (existing != null) return existing;

    final future = () async {
      try {
        _totalGetQueriesExecuted++;
        final trips = await _repo.getRecentTripsForBaseline(
          idEmpresa,
          driverUid: driverUid,
          days: days,
          limit: limit,
        );
        final stats = RouteTariffBaselineService.buildRouteBaseline(trips);
        if (!_disposed) {
          _baselineCache[scopeKey] = stats;
        }
        return stats;
      } finally {
        _inFlightBaselines.remove(scopeKey)?.ignore();
      }
    }();
    _inFlightBaselines[scopeKey] = future;
    return future;
  }

  // ── 2. GASTOS (deduplica monthlyExpenses + recentFuelExpenses + allExpenses) ─
  final Map<String, ExpenseModel> _expensesById = {};
  final Map<String, DateTime?> _expenseUpdatedAt = {};
  final Set<String> _loadedExpenseMonths = {};
  final Set<String> _staleExpenseMonths = {};
  final Map<String, Future<void>> _inFlightExpenseMonths = {};
  final Map<String, StreamController<List<ExpenseModel>>> _expenseMonthControllers = {};

  bool _recent90dLoaded = false;
  bool _recent90dTruncated = false;
  bool _recent90dStale = false;
  DateTime? _recent90dCoverageStart;
  DateTime? _recent90dLastSync;
  Future<void>? _inFlightRecent90d;
  final StreamController<List<ExpenseModel>> _recent90dController =
      StreamController<List<ExpenseModel>>.broadcast();

  List<ExpenseModel> _sliceExpensesForMonth(String mKey) {
    final parts = mKey.split('-');
    final year = int.parse(parts[0]);
    final month = int.parse(parts[1]);
    final start = DateTime(year, month, 1);
    final end = DateTime(year, month + 1, 1);
    return _expensesById.values
        .where((e) => !e.date.isBefore(start) && e.date.isBefore(end))
        .toList();
  }

  List<ExpenseModel> _sliceRecent90dExpenses() {
    final cutoff = _recent90dCoverageStart ?? DateTime.now().subtract(const Duration(days: 90));
    return _expensesById.values
        .where((e) => !e.date.isBefore(cutoff))
        .toList()
      ..sort((a, b) => b.date.compareTo(a.date));
  }

  bool _isMonthCoveredByRecent90d(DateTime month) {
    if (!_recent90dLoaded || _recent90dTruncated || _recent90dStale) return false;
    final coverage = _recent90dCoverageStart;
    if (coverage == null) return false;
    return !_monthStart(month).isBefore(coverage);
  }

  void _notifyActiveExpenseListeners({Set<String>? onlyMonths}) {
    if (onlyMonths != null) {
      for (final key in onlyMonths) {
        final ctrl = _expenseMonthControllers[key];
        if (ctrl != null && ctrl.hasListener) {
          _emitTo(ctrl, _sliceExpensesForMonth(key));
        }
      }
    } else {
      for (final entry in _expenseMonthControllers.entries) {
        if (entry.value.hasListener) {
          _emitTo(entry.value, _sliceExpensesForMonth(entry.key));
        }
      }
    }
    if (_recent90dController.hasListener && _recent90dLoaded) {
      _emitTo(_recent90dController, _sliceRecent90dExpenses());
    }
  }

  Future<void> _ensureExpenseMonthLoaded(DateTime month, {bool force = false}) {
    final key = monthKey(month);
    if (!force) {
      if (_loadedExpenseMonths.contains(key) && !_staleExpenseMonths.contains(key)) {
        return Future.value();
      }
      if (_isMonthCoveredByRecent90d(month)) {
        _loadedExpenseMonths.add(key);
        _staleExpenseMonths.remove(key);
        return Future.value();
      }
    }

    final existing = _inFlightExpenseMonths[key];
    if (existing != null) return existing;

    final future = () async {
      try {
        _totalGetQueriesExecuted++;
        final records = await _repo.getMonthlyExpensesRecords(idEmpresa, _monthStart(month));
        if (_disposed) return;

        final start = _monthStart(month);
        final end = _monthEnd(month);
        final incomingIds = <String>{};

        for (final rec in records) {
          incomingIds.add(rec.id);
          if (_shouldAcceptRecord(_expenseUpdatedAt[rec.id], rec.updatedAt)) {
            _expensesById[rec.id] = rec.model;
            _expenseUpdatedAt[rec.id] = rec.updatedAt;
          }
        }
        if (records.length < 600) {
          final staleIds = _expensesById.entries
              .where((e) =>
                  !incomingIds.contains(e.key) &&
                  !e.value.date.isBefore(start) &&
                  e.value.date.isBefore(end))
              .map((e) => e.key)
              .toList();
          for (final id in staleIds) {
            _expensesById.remove(id);
            _expenseUpdatedAt.remove(id);
          }
        }

        _loadedExpenseMonths.add(key);
        _staleExpenseMonths.remove(key);
        _notifyActiveExpenseListeners(onlyMonths: {key});
      } catch (e, s) {
        final ctrl = _expenseMonthControllers[key];
        if (ctrl != null && ctrl.hasListener && !_loadedExpenseMonths.contains(key)) {
          _emitErrorTo(ctrl, e, s);
        }
      } finally {
        _inFlightExpenseMonths.remove(key)?.ignore();
      }
    }();

    _inFlightExpenseMonths[key] = future;
    return future;
  }

  Future<void> _ensureRecent90dLoaded({bool force = false, bool incremental = false}) {
    if (!force && _recent90dLoaded && !_recent90dStale) {
      return Future.value();
    }
    final existing = _inFlightRecent90d;
    if (existing != null) return existing;

    final future = () async {
      try {
        _totalGetQueriesExecuted++;
        final useIncremental =
            incremental && _recent90dLoaded && _recent90dLastSync != null && !_recent90dTruncated;
        final sinceDate = useIncremental
            ? _recent90dLastSync!.subtract(const Duration(minutes: 5))
            : DateTime.now().subtract(const Duration(days: 90));

        final records = await _repo.getRecentExpensesWindowRecords(
          idEmpresa,
          sinceDate: sinceDate,
          days: 90,
          limit: 400,
        );
        if (_disposed) return;

        if (!useIncremental) {
          _recent90dCoverageStart = sinceDate;
          _recent90dTruncated = records.length >= 400;
          final incomingIds = records.map((r) => r.id).toSet();
          if (!_recent90dTruncated) {
            final staleIds = _expensesById.entries
                .where((e) => !incomingIds.contains(e.key) && !e.value.date.isBefore(sinceDate))
                .map((e) => e.key)
                .toList();
            for (final id in staleIds) {
              _expensesById.remove(id);
              _expenseUpdatedAt.remove(id);
            }
          }
        }

        for (final rec in records) {
          if (_shouldAcceptRecord(_expenseUpdatedAt[rec.id], rec.updatedAt)) {
            _expensesById[rec.id] = rec.model;
            _expenseUpdatedAt[rec.id] = rec.updatedAt;
          }
        }

        _recent90dLastSync = DateTime.now();
        _recent90dLoaded = true;
        _recent90dStale = false;
        _notifyActiveExpenseListeners();
      } catch (e, s) {
        if (_recent90dController.hasListener && !_recent90dLoaded) {
          _emitErrorTo(_recent90dController, e, s);
        }
      } finally {
        _inFlightRecent90d = null;
      }
    }();

    _inFlightRecent90d = future;
    return future;
  }

  Future<List<ExpenseModel>> getMonthlyExpenses(DateTime month, {bool force = false}) async {
    final key = monthKey(month);
    await _ensureExpenseMonthLoaded(month, force: force);
    return _sliceExpensesForMonth(key);
  }

  Stream<List<ExpenseModel>> watchMonthlyExpenses(DateTime month) {
    if (idEmpresa.isEmpty) return Stream.value(const <ExpenseModel>[]);
    final key = monthKey(month);
    final ctrl = _expenseMonthControllers.putIfAbsent(
      key,
      () => StreamController<List<ExpenseModel>>.broadcast(),
    );

    return Stream<List<ExpenseModel>>.multi((emitter) {
      if (_loadedExpenseMonths.contains(key) || _isMonthCoveredByRecent90d(month)) {
        emitter.add(_sliceExpensesForMonth(key));
      }
      final sub = ctrl.stream.listen(
        emitter.add,
        onError: emitter.addError,
      );
      unawaited(_ensureExpenseMonthLoaded(month));
      emitter.onCancel = sub.cancel;
    });
  }

  Stream<List<ExpenseModel>> watchRecentFuelExpenses() {
    if (idEmpresa.isEmpty) return Stream.value(const <ExpenseModel>[]);
    return Stream<List<ExpenseModel>>.multi((emitter) {
      if (_recent90dLoaded) {
        emitter.add(_sliceRecent90dExpenses());
      }
      final sub = _recent90dController.stream.listen(
        emitter.add,
        onError: emitter.addError,
      );
      unawaited(_ensureRecent90dLoaded());
      emitter.onCancel = sub.cancel;
    });
  }

  // ── 3. JORNADAS (reutiliza snapshots en vivo de Despacho Central) ──────────
  final Map<String, ShiftModel> _shiftsById = {};
  final Map<String, DateTime?> _shiftUpdatedAt = {};
  final Set<String> _loadedShiftMonths = {};
  final Set<String> _staleShiftMonths = {};
  final Map<String, Future<void>> _inFlightShiftMonths = {};
  final Map<String, StreamController<List<ShiftModel>>> _shiftMonthControllers = {};
  final Map<String, List<ShiftModel>> _cachedDispatchShiftsByMonth = {};

  List<ShiftModel>? cachedDispatchShiftsFor(DateTime month) =>
      _cachedDispatchShiftsByMonth[monthKey(month)];

  List<ShiftModel> _sliceShiftsForMonth(String mKey) {
    final parts = mKey.split('-');
    final year = int.parse(parts[0]);
    final month = int.parse(parts[1]);
    final start = DateTime(year, month, 1);
    final end = DateTime(year, month + 1, 1);
    return _shiftsById.values
        .where((s) => !s.startTime.isBefore(start) && s.startTime.isBefore(end))
        .toList();
  }

  Future<void> _ensureShiftMonthLoaded(DateTime month, {bool force = false}) {
    final key = monthKey(month);
    if (!force && _loadedShiftMonths.contains(key) && !_staleShiftMonths.contains(key)) {
      return Future.value();
    }
    final existing = _inFlightShiftMonths[key];
    if (existing != null) return existing;

    final future = () async {
      try {
        _totalGetQueriesExecuted++;
        final records = await _repo.getMonthlyShiftsRecords(idEmpresa, _monthStart(month));
        if (_disposed) return;

        for (final rec in records) {
          if (_shouldAcceptRecord(_shiftUpdatedAt[rec.id], rec.updatedAt)) {
            _shiftsById[rec.id] = rec.model;
            _shiftUpdatedAt[rec.id] = rec.updatedAt;
          }
        }
        _loadedShiftMonths.add(key);
        _staleShiftMonths.remove(key);
        final ctrl = _shiftMonthControllers[key];
        if (ctrl != null && ctrl.hasListener) {
          _emitTo(ctrl, _sliceShiftsForMonth(key));
        }
      } catch (e, s) {
        final ctrl = _shiftMonthControllers[key];
        if (ctrl != null && ctrl.hasListener && !_loadedShiftMonths.contains(key)) {
          _emitErrorTo(ctrl, e, s);
        }
      } finally {
        _inFlightShiftMonths.remove(key)?.ignore();
      }
    }();
    _inFlightShiftMonths[key] = future;
    return future;
  }

  Stream<List<ShiftModel>> watchMonthlyShifts(DateTime month) {
    if (idEmpresa.isEmpty) return Stream.value(const <ShiftModel>[]);
    final key = monthKey(month);
    final ctrl = _shiftMonthControllers.putIfAbsent(
      key,
      () => StreamController<List<ShiftModel>>.broadcast(),
    );

    return Stream<List<ShiftModel>>.multi((emitter) {
      if (_loadedShiftMonths.contains(key)) {
        emitter.add(_sliceShiftsForMonth(key));
      }
      final sub = ctrl.stream.listen(
        emitter.add,
        onError: emitter.addError,
      );
      unawaited(_ensureShiftMonthLoaded(month));
      emitter.onCancel = sub.cancel;
    });
  }

  /// Hidrata `jornadas` del mes desde el snapshot en vivo de `Despacho Central`.
  void ingestLiveDispatchShifts(DateTime evaluatedMonth, List<ShiftModel> liveShifts) {
    if (_disposed) return;
    final key = monthKey(evaluatedMonth);
    _cachedDispatchShiftsByMonth[key] = List<ShiftModel>.unmodifiable(liveShifts);
    for (final s in liveShifts) {
      _shiftsById[s.id] = s;
    }
    if (liveShifts.length < 350) {
      _loadedShiftMonths.add(key);
      _staleShiftMonths.remove(key);
    }
    final ctrl = _shiftMonthControllers[key];
    if (ctrl != null && ctrl.hasListener) {
      _emitTo(ctrl, _sliceShiftsForMonth(key));
    }
  }

  // ── 4. VIÁTICOS (deduplica badge lateral + bandeja + remuneraciones) ───────
  final Map<String, ViaticoModel> _viaticosById = {};
  final Map<String, DateTime?> _viaticoUpdatedAt = {};
  bool _viaticosLoaded = false;
  bool _viaticosStale = false;
  String? _viaticosMaxCreadoEnIso;
  int? _pendingViaticosCountCache;
  bool _pendingCountStale = false;
  Future<void>? _inFlightViaticos;
  Future<void>? _inFlightPendingCount;
  final StreamController<List<ViaticoModel>> _viaticosController =
      StreamController<List<ViaticoModel>>.broadcast();
  final StreamController<int> _pendingCountController =
      StreamController<int>.broadcast();

  List<ViaticoModel> _sortedViaticos() {
    final list = _viaticosById.values.toList()
      ..sort((a, b) => b.creadoEn.compareTo(a.creadoEn));
    return list;
  }

  int _computePendingCount() {
    if (_viaticosLoaded) {
      return _viaticosById.values.where((v) => v.estado == 'pendiente').length;
    }
    return _pendingViaticosCountCache ?? 0;
  }

  Future<void> _ensureViaticosLoaded({bool force = false, bool incremental = false}) {
    if (!force && _viaticosLoaded && !_viaticosStale) {
      return Future.value();
    }
    final existing = _inFlightViaticos;
    if (existing != null) return existing;

    final future = () async {
      try {
        final useIncremental = incremental && _viaticosLoaded && _viaticosMaxCreadoEnIso != null;
        if (useIncremental) {
          _totalGetQueriesExecuted += 2;
          final results = await Future.wait([
            _repo.getViaticosRecords(idEmpresa, createdAfterIso: _viaticosMaxCreadoEnIso),
            _repo.getPendingViaticosRecords(idEmpresa),
          ]);
          if (_disposed) return;
          final newer = results[0];
          final pendingNow = results[1];
          final pendingIds = pendingNow.map((r) => r.id).toSet();

          for (final rec in [...newer, ...pendingNow]) {
            if (_shouldAcceptRecord(_viaticoUpdatedAt[rec.id], rec.updatedAt)) {
              _viaticosById[rec.id] = rec.model;
              _viaticoUpdatedAt[rec.id] = rec.updatedAt;
            }
          }
          // Si un viático que estaba pendiente ya no aparece en pendingNow, refrescar completo.
          final lostPending = _viaticosById.values
              .any((v) => v.estado == 'pendiente' && !pendingIds.contains(v.id));
          if (lostPending) {
            _totalGetQueriesExecuted++;
            final full = await _repo.getViaticosRecords(idEmpresa);
            if (_disposed) return;
            _viaticosById.clear();
            _viaticoUpdatedAt.clear();
            for (final rec in full) {
              _viaticosById[rec.id] = rec.model;
              _viaticoUpdatedAt[rec.id] = rec.updatedAt;
            }
          }
          _pendingViaticosCountCache = pendingNow.length;
        } else {
          _totalGetQueriesExecuted++;
          final records = await _repo.getViaticosRecords(idEmpresa);
          if (_disposed) return;
          _viaticosById.clear();
          _viaticoUpdatedAt.clear();
          for (final rec in records) {
            _viaticosById[rec.id] = rec.model;
            _viaticoUpdatedAt[rec.id] = rec.updatedAt;
          }
          _pendingViaticosCountCache =
              _viaticosById.values.where((v) => v.estado == 'pendiente').length;
        }

        if (_viaticosById.isNotEmpty) {
          final sorted = _sortedViaticos();
          _viaticosMaxCreadoEnIso = sorted.first.creadoEn.toIso8601String();
        }
        _viaticosLoaded = true;
        _viaticosStale = false;
        _pendingCountStale = false;

        if (_viaticosController.hasListener) {
          _emitTo(_viaticosController, _sortedViaticos());
        }
        if (_pendingCountController.hasListener) {
          _emitTo(_pendingCountController, _computePendingCount());
        }
      } catch (e, s) {
        if (_viaticosController.hasListener && !_viaticosLoaded) {
          _emitErrorTo(_viaticosController, e, s);
        }
      } finally {
        _inFlightViaticos = null;
      }
    }();
    _inFlightViaticos = future;
    return future;
  }

  Future<void> _ensurePendingCountLoaded({bool force = false}) {
    if (!force && _viaticosLoaded && !_viaticosStale) {
      _pendingViaticosCountCache =
          _viaticosById.values.where((v) => v.estado == 'pendiente').length;
      return Future.value();
    }
    if (!force && _pendingViaticosCountCache != null && !_pendingCountStale) {
      return Future.value();
    }
    final existing = _inFlightPendingCount;
    if (existing != null) return existing;

    final future = () async {
      try {
        _totalGetQueriesExecuted++;
        final pending = await _repo.getPendingViaticosRecords(idEmpresa);
        if (_disposed) return;
        _pendingViaticosCountCache = pending.length;
        _pendingCountStale = false;
        if (_pendingCountController.hasListener) {
          _emitTo(_pendingCountController, pending.length);
        }
      } finally {
        _inFlightPendingCount = null;
      }
    }();
    _inFlightPendingCount = future;
    return future;
  }

  Stream<List<ViaticoModel>> watchViaticos() {
    if (idEmpresa.isEmpty) return Stream.value(const <ViaticoModel>[]);
    return Stream<List<ViaticoModel>>.multi((emitter) {
      if (_viaticosLoaded) {
        emitter.add(_sortedViaticos());
      }
      final sub = _viaticosController.stream.listen(
        emitter.add,
        onError: emitter.addError,
      );
      unawaited(_ensureViaticosLoaded());
      emitter.onCancel = sub.cancel;
    });
  }

  Stream<int> watchPendingViaticosCount() {
    if (idEmpresa.isEmpty) return Stream.value(0);
    return Stream<int>.multi((emitter) {
      if (_viaticosLoaded || _pendingViaticosCountCache != null) {
        emitter.add(_computePendingCount());
      }
      final sub = _pendingCountController.stream.listen(
        emitter.add,
        onError: emitter.addError,
      );
      unawaited(_ensurePendingCountLoaded());
      emitter.onCancel = sub.cancel;
    });
  }

  // ── 5. VEHÍCULOS (live en Tab 1/2, sesión .get() en el resto) ──────────────
  List<VehicleModel>? _vehiclesCache;
  bool _vehiclesLoaded = false;
  bool _vehiclesStale = false;
  Future<void>? _inFlightVehicles;
  final StreamController<List<VehicleModel>> _vehiclesController =
      StreamController<List<VehicleModel>>.broadcast();

  List<VehicleModel>? get cachedVehicles => _vehiclesCache;

  void seedLiveVehicles(List<VehicleModel> list) {
    if (_disposed) return;
    _vehiclesCache = List<VehicleModel>.unmodifiable(list);
    _vehiclesLoaded = true;
    _vehiclesStale = false;
    if (_vehiclesController.hasListener) {
      _emitTo(_vehiclesController, _vehiclesCache!);
    }
  }

  Future<void> _ensureVehiclesLoaded({bool force = false}) {
    if (!force && _vehiclesLoaded && !_vehiclesStale) return Future.value();
    final existing = _inFlightVehicles;
    if (existing != null) return existing;

    final future = () async {
      try {
        if (!force && !_catalogBundleChecked) {
          await _ensureCatalogBundleHydratedOnce();
          if (_disposed || (_vehiclesLoaded && !_vehiclesStale)) return;
        }
        _totalGetQueriesExecuted++;
        final list = await _repo.getVehiclesOnce(idEmpresa);
        if (_disposed) return;
        _vehiclesCache = List<VehicleModel>.unmodifiable(list);
        _vehiclesLoaded = true;
        _vehiclesStale = false;
        if (_vehiclesController.hasListener) {
          _emitTo(_vehiclesController, _vehiclesCache!);
        }
      } catch (e, s) {
        if (_vehiclesController.hasListener && !_vehiclesLoaded) {
          _emitErrorTo(_vehiclesController, e, s);
        }
      } finally {
        _inFlightVehicles = null;
      }
    }();
    _inFlightVehicles = future;
    return future;
  }

  Stream<List<VehicleModel>> watchVehiclesSession() {
    if (idEmpresa.isEmpty) return Stream.value(const <VehicleModel>[]);
    return Stream<List<VehicleModel>>.multi((emitter) {
      if (_vehiclesLoaded && _vehiclesCache != null) {
        emitter.add(_vehiclesCache!);
      }
      final sub = _vehiclesController.stream.listen(
        emitter.add,
        onError: emitter.addError,
      );
      unawaited(_ensureVehiclesLoaded());
      emitter.onCancel = sub.cancel;
    });
  }

  // ── 6. CHOFERES Y ADMINS DEL TENANT (1 sola lectura .get() en RAM) ────────
  List<UserModel>? _companyUsersCache;
  List<UserModel>? _choferesCache;
  List<UserModel>? _adminsCache;
  bool _choferesLoaded = false;
  bool _choferesStale = false;
  Future<void>? _inFlightChoferes;
  final StreamController<List<UserModel>> _choferesController =
      StreamController<List<UserModel>>.broadcast();
  final StreamController<List<UserModel>> _adminsController =
      StreamController<List<UserModel>>.broadcast();

  Future<void> _ensureChoferesLoaded({bool force = false}) {
    if (!force && _choferesLoaded && !_choferesStale) return Future.value();
    final existing = _inFlightChoferes;
    if (existing != null) return existing;

    final future = () async {
      try {
        if (!force && !_catalogBundleChecked) {
          await _ensureCatalogBundleHydratedOnce();
          if (_disposed || (_choferesLoaded && !_choferesStale)) return;
        }
        _totalGetQueriesExecuted++;
        final allUsers = await _repo.getCompanyUsersOnce(idEmpresa);
        if (_disposed) return;
        _companyUsersCache = List<UserModel>.unmodifiable(allUsers);
        _choferesCache = List<UserModel>.unmodifiable(
          allUsers.where((u) => u.isDriverRosterMember),
        );
        _adminsCache = List<UserModel>.unmodifiable(
          allUsers.where((u) => u.isAdminRole),
        );
        _choferesLoaded = true;
        _choferesStale = false;
        if (_choferesController.hasListener) {
          _emitTo(_choferesController, _choferesCache!);
        }
        if (_adminsController.hasListener) {
          _emitTo(_adminsController, _adminsCache!);
        }
      } catch (e, s) {
        if (_choferesController.hasListener && !_choferesLoaded) {
          _emitErrorTo(_choferesController, e, s);
        }
        if (_adminsController.hasListener && !_choferesLoaded) {
          _emitErrorTo(_adminsController, e, s);
        }
      } finally {
        _inFlightChoferes = null;
      }
    }();
    _inFlightChoferes = future;
    return future;
  }

  List<UserModel>? get cachedCompanyUsers => _companyUsersCache;

  Stream<List<UserModel>> watchChoferesSession() {
    if (idEmpresa.isEmpty) return Stream.value(const <UserModel>[]);
    return Stream<List<UserModel>>.multi((emitter) {
      if (_choferesLoaded && _choferesCache != null) {
        emitter.add(_choferesCache!);
      }
      final sub = _choferesController.stream.listen(
        emitter.add,
        onError: emitter.addError,
      );
      unawaited(_ensureChoferesLoaded());
      emitter.onCancel = sub.cancel;
    });
  }

  /// Cuentas administrativas del tenant servidas desde la misma caché `.get()` (`0` lecturas extra).
  Stream<List<UserModel>> watchCompanyAdminsSession() {
    if (idEmpresa.isEmpty) return Stream.value(const <UserModel>[]);
    return Stream<List<UserModel>>.multi((emitter) {
      if (_choferesLoaded && _adminsCache != null) {
        emitter.add(_adminsCache!);
      }
      final sub = _adminsController.stream.listen(
        emitter.add,
        onError: emitter.addError,
      );
      unawaited(_ensureChoferesLoaded());
      emitter.onCancel = sub.cancel;
    });
  }

  // ── 7. CONFIGURACIÓN DE EMPRESA ────────────────────────────────────────────
  CompanyConfigModel? _configCache;
  bool _configLoaded = false;
  bool _configStale = false;
  Future<void>? _inFlightConfig;
  final StreamController<CompanyConfigModel?> _configController =
      StreamController<CompanyConfigModel?>.broadcast();

  Future<void> _ensureConfigLoaded({bool force = false}) {
    if (!force && _configLoaded && !_configStale) return Future.value();
    final existing = _inFlightConfig;
    if (existing != null) return existing;

    final future = () async {
      try {
        if (!force && !_catalogBundleChecked) {
          await _ensureCatalogBundleHydratedOnce();
          if (_disposed || (_configLoaded && !_configStale)) return;
        }
        _totalGetQueriesExecuted++;
        final cfg = await _repo.getCompanyConfigOnce(idEmpresa);
        if (_disposed) return;
        _configCache = cfg;
        _configLoaded = true;
        _configStale = false;
        if (_configController.hasListener) {
          _emitTo(_configController, _configCache);
        }
      } catch (e, s) {
        if (_configController.hasListener && !_configLoaded) {
          _emitErrorTo(_configController, e, s);
        }
      } finally {
        _inFlightConfig = null;
      }
    }();
    _inFlightConfig = future;
    return future;
  }

  Stream<CompanyConfigModel?> watchCompanyConfigSession() {
    if (idEmpresa.isEmpty) return Stream.value(null);
    return Stream<CompanyConfigModel?>.multi((emitter) {
      if (_configLoaded) {
        emitter.add(_configCache);
      }
      final sub = _configController.stream.listen(
        emitter.add,
        onError: emitter.addError,
      );
      unawaited(_ensureConfigLoaded());
      emitter.onCancel = sub.cancel;
    });
  }

  // ── 8. EMPRESA (empresas/{idEmpresa}) ──────────────────────────────────────
  CompanyModel? _companyCache;
  bool _companyLoaded = false;
  bool _companyStale = false;
  Future<void>? _inFlightCompany;
  final StreamController<CompanyModel?> _companyController =
      StreamController<CompanyModel?>.broadcast();

  Future<void> _ensureCompanyLoaded({bool force = false}) {
    if (!force && _companyLoaded && !_companyStale) return Future.value();
    final existing = _inFlightCompany;
    if (existing != null) return existing;

    final future = () async {
      try {
        _totalGetQueriesExecuted++;
        final company = await _repo.getCompany(idEmpresa);
        if (_disposed) return;
        _companyCache = company;
        _companyLoaded = true;
        _companyStale = false;
        if (_companyController.hasListener) {
          _emitTo(_companyController, _companyCache);
        }
      } catch (e, s) {
        if (_companyController.hasListener && !_companyLoaded) {
          _emitErrorTo(_companyController, e, s);
        }
      } finally {
        _inFlightCompany = null;
      }
    }();
    _inFlightCompany = future;
    return future;
  }

  Stream<CompanyModel?> watchCompanySession() {
    if (idEmpresa.isEmpty) return Stream.value(null);
    return Stream<CompanyModel?>.multi((emitter) {
      if (_companyLoaded) {
        emitter.add(_companyCache);
      }
      final sub = _companyController.stream.listen(
        emitter.add,
        onError: emitter.addError,
      );
      unawaited(_ensureCompanyLoaded());
      emitter.onCancel = sub.cancel;
    });
  }

  // ── 9. CIERRES MENSUALES ───────────────────────────────────────────────────
  Map<String, CierreMensualModel>? _cierresCache;
  bool _cierresLoaded = false;
  bool _cierresStale = false;
  Future<void>? _inFlightCierres;
  final StreamController<Map<String, CierreMensualModel>> _cierresController =
      StreamController<Map<String, CierreMensualModel>>.broadcast();

  Future<void> _ensureCierresLoaded({bool force = false}) {
    if (!force && _cierresLoaded && !_cierresStale) return Future.value();
    final existing = _inFlightCierres;
    if (existing != null) return existing;

    final future = () async {
      try {
        _totalGetQueriesExecuted++;
        final map = await _repo.getCierresMensualesOnce(idEmpresa);
        if (_disposed) return;
        final changed = _cierresCache == null ||
            !CierreMensualService.areCierresMapsEqual(_cierresCache!, map);
        _cierresCache = map;
        _cierresLoaded = true;
        _cierresStale = false;
        if (changed && _cierresController.hasListener) {
          _emitTo(_cierresController, map);
        }
      } catch (e, s) {
        if (_cierresController.hasListener && !_cierresLoaded) {
          _emitErrorTo(_cierresController, e, s);
        }
      } finally {
        _inFlightCierres = null;
      }
    }();
    _inFlightCierres = future;
    return future;
  }

  Stream<Map<String, CierreMensualModel>> watchCierresSession() {
    if (idEmpresa.isEmpty) return Stream.value(const {});
    return Stream<Map<String, CierreMensualModel>>.multi((emitter) {
      if (_cierresLoaded && _cierresCache != null) {
        emitter.add(_cierresCache!);
      }
      final sub = _cierresController.stream.listen(
        emitter.add,
        onError: emitter.addError,
      );
      unawaited(_ensureCierresLoaded());
      emitter.onCancel = sub.cancel;
    });
  }

  // ── 10. CLIENTES & TARIFARIO ───────────────────────────────────────────────
  List<ClientTariffModel>? _clientsCache;
  bool _clientsLoaded = false;
  bool _clientsStale = false;
  Future<void>? _inFlightClients;
  final StreamController<List<ClientTariffModel>> _clientsController =
      StreamController<List<ClientTariffModel>>.broadcast();

  Future<void> _ensureClientsLoaded({bool force = false}) {
    if (!force && _clientsLoaded && !_clientsStale) return Future.value();
    final existing = _inFlightClients;
    if (existing != null) return existing;

    final future = () async {
      try {
        if (!force && !_catalogBundleChecked) {
          await _ensureCatalogBundleHydratedOnce();
          if (_disposed || (_clientsLoaded && !_clientsStale)) return;
        }
        _totalGetQueriesExecuted++;
        final list = await _repo.getClientTariffsOnce(idEmpresa);
        if (_disposed) return;
        _clientsCache = List<ClientTariffModel>.unmodifiable(list);
        _clientsLoaded = true;
        _clientsStale = false;
        _onClientsSynced?.call(_clientsCache!);
        if (_clientsController.hasListener) {
          _emitTo(_clientsController, _clientsCache!);
        }
      } catch (e, s) {
        if (_clientsController.hasListener && !_clientsLoaded) {
          _emitErrorTo(_clientsController, e, s);
        }
      } finally {
        _inFlightClients = null;
      }
    }();
    _inFlightClients = future;
    return future;
  }

  Stream<List<ClientTariffModel>> watchClientsSession() {
    if (idEmpresa.isEmpty) {
      _fuzzySearchService?.loadClients(const <String>[]);
      return Stream.value(const <ClientTariffModel>[]);
    }
    return Stream<List<ClientTariffModel>>.multi((emitter) {
      if (_clientsLoaded && _clientsCache != null) {
        emitter.add(_clientsCache!);
      }
      final sub = _clientsController.stream.listen(
        emitter.add,
        onError: emitter.addError,
      );
      unawaited(_ensureClientsLoaded());
      emitter.onCancel = sub.cancel;
    });
  }

  // ── 11. LIQUIDACIONES POR MES ──────────────────────────────────────────────
  final Map<String, List<LiquidacionModel>> _liqByMonth = {};
  final Set<String> _staleLiqMonths = {};
  final Map<String, Future<void>> _inFlightLiqMonths = {};
  final Map<String, StreamController<List<LiquidacionModel>>> _liqControllers = {};

  Future<void> _ensureLiqMonthLoaded(DateTime month, {bool force = false}) {
    final key = monthKey(month);
    if (!force && _liqByMonth.containsKey(key) && !_staleLiqMonths.contains(key)) {
      return Future.value();
    }
    final existing = _inFlightLiqMonths[key];
    if (existing != null) return existing;

    final future = () async {
      try {
        _totalGetQueriesExecuted++;
        final records = await _repo.getLiquidacionesRecords(idEmpresa, month: month);
        if (_disposed) return;
        final list = List<LiquidacionModel>.unmodifiable(records.map((r) => r.model));
        _liqByMonth[key] = list;
        _staleLiqMonths.remove(key);
        final ctrl = _liqControllers[key];
        if (ctrl != null && ctrl.hasListener) {
          _emitTo(ctrl, list);
        }
      } catch (e, s) {
        final ctrl = _liqControllers[key];
        if (ctrl != null && ctrl.hasListener && !_liqByMonth.containsKey(key)) {
          _emitErrorTo(ctrl, e, s);
        }
      } finally {
        _inFlightLiqMonths.remove(key)?.ignore();
      }
    }();
    _inFlightLiqMonths[key] = future;
    return future;
  }

  Stream<List<LiquidacionModel>> watchMonthlyLiquidaciones(DateTime month) {
    if (idEmpresa.isEmpty) return Stream.value(const <LiquidacionModel>[]);
    final key = monthKey(month);
    final ctrl = _liqControllers.putIfAbsent(
      key,
      () => StreamController<List<LiquidacionModel>>.broadcast(),
    );

    return Stream<List<LiquidacionModel>>.multi((emitter) {
      final cached = _liqByMonth[key];
      if (cached != null) {
        emitter.add(cached);
      }
      final sub = ctrl.stream.listen(
        emitter.add,
        onError: emitter.addError,
      );
      unawaited(_ensureLiqMonthLoaded(month));
      emitter.onCancel = sub.cancel;
    });
  }

  // ── 12. INCIDENCIAS ────────────────────────────────────────────────────────
  final Map<String, IncidenciaModel> _incidenciasById = {};
  final Map<String, DateTime?> _incidenciaUpdatedAt = {};
  bool _incidenciasLoaded = false;
  bool _incidenciasStale = false;
  Timestamp? _incidenciasMaxFecha;
  Future<void>? _inFlightIncidencias;
  final StreamController<List<IncidenciaModel>> _incidenciasController =
      StreamController<List<IncidenciaModel>>.broadcast();

  List<IncidenciaModel> _sortedIncidencias() {
    return _incidenciasById.values.toList()
      ..sort((a, b) => b.fecha.compareTo(a.fecha));
  }

  Future<void> _ensureIncidenciasLoaded({bool force = false, bool incremental = false}) {
    if (!force && _incidenciasLoaded && !_incidenciasStale) return Future.value();
    final existing = _inFlightIncidencias;
    if (existing != null) return existing;

    final future = () async {
      try {
        _totalGetQueriesExecuted++;
        final useIncremental =
            incremental && _incidenciasLoaded && _incidenciasMaxFecha != null;
        final records = await _repo.getIncidenciasRecords(
          idEmpresa,
          sinceFecha: useIncremental ? _incidenciasMaxFecha : null,
        );
        if (_disposed) return;

        if (!useIncremental) {
          _incidenciasById.clear();
          _incidenciaUpdatedAt.clear();
        }
        for (final rec in records) {
          if (_shouldAcceptRecord(_incidenciaUpdatedAt[rec.id], rec.updatedAt)) {
            _incidenciasById[rec.id] = rec.model;
            _incidenciaUpdatedAt[rec.id] = rec.updatedAt;
          }
        }
        final sorted = _sortedIncidencias();
        if (sorted.isNotEmpty) {
          _incidenciasMaxFecha = Timestamp.fromDate(sorted.first.fecha);
        }
        _incidenciasLoaded = true;
        _incidenciasStale = false;
        if (_incidenciasController.hasListener) {
          _emitTo(_incidenciasController, sorted);
        }
      } catch (e, s) {
        if (_incidenciasController.hasListener && !_incidenciasLoaded) {
          _emitErrorTo(_incidenciasController, e, s);
        }
      } finally {
        _inFlightIncidencias = null;
      }
    }();
    _inFlightIncidencias = future;
    return future;
  }

  Stream<List<IncidenciaModel>> watchIncidencias() {
    if (idEmpresa.isEmpty) return Stream.value(const <IncidenciaModel>[]);
    return Stream<List<IncidenciaModel>>.multi((emitter) {
      if (_incidenciasLoaded) {
        emitter.add(_sortedIncidencias());
      }
      final sub = _incidenciasController.stream.listen(
        emitter.add,
        onError: emitter.addError,
      );
      unawaited(_ensureIncidenciasLoaded());
      emitter.onCancel = sub.cancel;
    });
  }

  // ── 13. INVITACIONES ───────────────────────────────────────────────────────
  final Map<String, InvitationModel> _invitationsById = {};
  final Map<String, DateTime?> _invitationUpdatedAt = {};
  bool _invitationsLoaded = false;
  bool _invitationsStale = false;
  String? _invitationsMaxCreadaEnIso;
  Future<void>? _inFlightInvitations;
  final StreamController<List<InvitationModel>> _invitationsController =
      StreamController<List<InvitationModel>>.broadcast();

  List<InvitationModel> _sortedInvitations() {
    return _invitationsById.values.toList()
      ..sort((a, b) => b.creadaEn.compareTo(a.creadaEn));
  }

  Future<void> _ensureInvitationsLoaded({bool force = false, bool incremental = false}) {
    if (!force && _invitationsLoaded && !_invitationsStale) return Future.value();
    final existing = _inFlightInvitations;
    if (existing != null) return existing;

    final future = () async {
      try {
        _totalGetQueriesExecuted++;
        final useIncremental =
            incremental && _invitationsLoaded && _invitationsMaxCreadaEnIso != null;
        final records = await _repo.getInvitationCodesRecords(
          idEmpresa,
          createdAfterIso: useIncremental ? _invitationsMaxCreadaEnIso : null,
        );
        if (_disposed) return;

        if (!useIncremental) {
          _invitationsById.clear();
          _invitationUpdatedAt.clear();
        }
        for (final rec in records) {
          if (_shouldAcceptRecord(_invitationUpdatedAt[rec.id], rec.updatedAt)) {
            _invitationsById[rec.id] = rec.model;
            _invitationUpdatedAt[rec.id] = rec.updatedAt;
          }
        }
        final sorted = _sortedInvitations();
        if (sorted.isNotEmpty) {
          _invitationsMaxCreadaEnIso = sorted.first.creadaEn.toIso8601String();
        }
        _invitationsLoaded = true;
        _invitationsStale = false;
        if (_invitationsController.hasListener) {
          _emitTo(_invitationsController, sorted);
        }
      } catch (e, s) {
        if (_invitationsController.hasListener && !_invitationsLoaded) {
          _emitErrorTo(_invitationsController, e, s);
        }
      } finally {
        _inFlightInvitations = null;
      }
    }();
    _inFlightInvitations = future;
    return future;
  }

  Stream<List<InvitationModel>> watchInvitations() {
    if (idEmpresa.isEmpty) return Stream.value(const <InvitationModel>[]);
    return Stream<List<InvitationModel>>.multi((emitter) {
      if (_invitationsLoaded) {
        emitter.add(_sortedInvitations());
      }
      final sub = _invitationsController.stream.listen(
        emitter.add,
        onError: emitter.addError,
      );
      unawaited(_ensureInvitationsLoaded());
      emitter.onCancel = sub.cancel;
    });
  }

  // ── 14. COTIZACIONES ───────────────────────────────────────────────────────
  final Map<String, CotizacionModel> _cotizacionesById = {};
  final Map<String, DateTime?> _cotizacionUpdatedAt = {};
  bool _cotizacionesLoaded = false;
  bool _cotizacionesStale = false;
  Timestamp? _cotizacionesMaxCreatedAt;
  Future<void>? _inFlightCotizaciones;
  final StreamController<List<CotizacionModel>> _cotizacionesController =
      StreamController<List<CotizacionModel>>.broadcast();

  List<CotizacionModel> _sortedCotizaciones() {
    return _cotizacionesById.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  Future<void> _ensureCotizacionesLoaded({bool force = false, bool incremental = false}) {
    if (!force && _cotizacionesLoaded && !_cotizacionesStale) return Future.value();
    final existing = _inFlightCotizaciones;
    if (existing != null) return existing;

    final future = () async {
      try {
        _totalGetQueriesExecuted++;
        final useIncremental =
            incremental && _cotizacionesLoaded && _cotizacionesMaxCreatedAt != null;
        final records = await _repo.getCotizacionesRecords(
          idEmpresa,
          createdAfter: useIncremental ? _cotizacionesMaxCreatedAt : null,
        );
        if (_disposed) return;

        if (!useIncremental) {
          _cotizacionesById.clear();
          _cotizacionUpdatedAt.clear();
        }
        for (final rec in records) {
          if (_shouldAcceptRecord(_cotizacionUpdatedAt[rec.id], rec.updatedAt)) {
            _cotizacionesById[rec.id] = rec.model;
            _cotizacionUpdatedAt[rec.id] = rec.updatedAt;
          }
        }
        final sorted = _sortedCotizaciones();
        if (sorted.isNotEmpty) {
          _cotizacionesMaxCreatedAt = Timestamp.fromDate(sorted.first.createdAt);
        }
        _cotizacionesLoaded = true;
        _cotizacionesStale = false;
        if (_cotizacionesController.hasListener) {
          _emitTo(_cotizacionesController, sorted);
        }
      } catch (e, s) {
        if (_cotizacionesController.hasListener && !_cotizacionesLoaded) {
          _emitErrorTo(_cotizacionesController, e, s);
        }
      } finally {
        _inFlightCotizaciones = null;
      }
    }();
    _inFlightCotizaciones = future;
    return future;
  }

  Stream<List<CotizacionModel>> watchCotizaciones() {
    if (idEmpresa.isEmpty) return Stream.value(const <CotizacionModel>[]);
    return Stream<List<CotizacionModel>>.multi((emitter) {
      if (_cotizacionesLoaded) {
        emitter.add(_sortedCotizaciones());
      }
      final sub = _cotizacionesController.stream.listen(
        emitter.add,
        onError: emitter.addError,
      );
      unawaited(_ensureCotizacionesLoaded());
      emitter.onCancel = sub.cancel;
    });
  }

  // ── 15. ANUNCIOS MASIVOS (Admin Web .get(), sin tocar chat móvil) ──────────
  final Map<String, FleetMessageModel> _announcementsById = {};
  bool _announcementsLoaded = false;
  bool _announcementsStale = false;
  Timestamp? _announcementsMaxCreatedAt;
  Future<void>? _inFlightAnnouncements;
  final StreamController<List<FleetMessageModel>> _announcementsController =
      StreamController<List<FleetMessageModel>>.broadcast();

  List<FleetMessageModel> _sortedAnnouncements() {
    return _announcementsById.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  Future<void> _ensureAnnouncementsLoaded({bool force = false, bool incremental = false}) {
    if (!force && _announcementsLoaded && !_announcementsStale) return Future.value();
    final existing = _inFlightAnnouncements;
    if (existing != null) return existing;

    final future = () async {
      try {
        _totalGetQueriesExecuted++;
        final useIncremental =
            incremental && _announcementsLoaded && _announcementsMaxCreatedAt != null;
        final list = await _repo.getFleetAnnouncementsOnce(
          idEmpresa,
          createdAfter: useIncremental ? _announcementsMaxCreatedAt : null,
        );
        if (_disposed) return;

        if (!useIncremental) {
          _announcementsById.clear();
        }
        for (final msg in list) {
          _announcementsById[msg.id] = msg;
        }
        final sorted = _sortedAnnouncements();
        if (sorted.isNotEmpty) {
          _announcementsMaxCreatedAt = Timestamp.fromDate(sorted.first.createdAt);
        }
        _announcementsLoaded = true;
        _announcementsStale = false;
        if (_announcementsController.hasListener) {
          _emitTo(_announcementsController, sorted);
        }
      } catch (e, s) {
        if (_announcementsController.hasListener && !_announcementsLoaded) {
          _emitErrorTo(_announcementsController, e, s);
        }
      } finally {
        _inFlightAnnouncements = null;
      }
    }();
    _inFlightAnnouncements = future;
    return future;
  }

  Stream<List<FleetMessageModel>> watchAnnouncements() {
    if (idEmpresa.isEmpty) return Stream.value(const <FleetMessageModel>[]);
    return Stream<List<FleetMessageModel>>.multi((emitter) {
      if (_announcementsLoaded) {
        emitter.add(_sortedAnnouncements());
      }
      final sub = _announcementsController.stream.listen(
        emitter.add,
        onError: emitter.addError,
      );
      unawaited(_ensureAnnouncementsLoaded());
      emitter.onCancel = sub.cancel;
    });
  }

  // ── Constructor y sincronización reactiva ──────────────────────────────────
  AdminSessionStore({
    required this.idEmpresa,
    required AdminRepository repo,
    FuzzySearchService? fuzzySearchService,
    void Function(List<ClientTariffModel> clients)? onClientsSynced,
  })  : _repo = repo,
        _fuzzySearchService = fuzzySearchService,
        _onClientsSynced = onClientsSynced {
    _syncBusSub = AdminCacheSyncBus.stream.listen(_handleMutationEvent);
    _cierreStatusSub = CierreMensualService.statusStream.listen((event) {
      if (_disposed || idEmpresa.isEmpty) return;
      if (event.idEmpresa != idEmpresa) return;
      if (event.success && event.updatedCount > 0) {
        _cierresStale = true;
        if (_cierresController.hasListener) {
          unawaited(_ensureCierresLoaded(force: true));
        }
      }
    });
  }

  void _handleMutationEvent(AdminCacheMutationEvent event) {
    if (_disposed || idEmpresa.isEmpty) return;
    if (event.idEmpresa != idEmpresa) return;

    final affectedMonthKeys = event.affectedDates.map(monthKey).toSet();

    for (final topic in event.topics) {
      switch (topic) {
        case AdminCacheTopic.viajes:
          _baselineCache.clear();
          // Reconciliación explícita de eliminaciones incluso en meses con >= 600 docs (Bloque 6A).
          for (final delId in event.deletedIds) {
            _tripsById.remove(delId);
            _tripUpdatedAt.remove(delId);
          }
          final targetMonths = affectedMonthKeys.isNotEmpty
              ? affectedMonthKeys
              : _loadedTripMonths.toSet();
          for (final key in targetMonths) {
            _staleTripMonths.add(key);
            final ctrl = _tripMonthControllers[key];
            if (ctrl != null && ctrl.hasListener) {
              final parts = key.split('-');
              unawaited(_ensureTripMonthLoaded(
                DateTime(int.parse(parts[0]), int.parse(parts[1]), 1),
                force: true,
              ));
            }
          }
          break;
        case AdminCacheTopic.gastos:
          final targetMonths = affectedMonthKeys.isNotEmpty
              ? affectedMonthKeys
              : _loadedExpenseMonths.toSet();
          for (final key in targetMonths) {
            _staleExpenseMonths.add(key);
            final ctrl = _expenseMonthControllers[key];
            if (ctrl != null && ctrl.hasListener) {
              final parts = key.split('-');
              unawaited(_ensureExpenseMonthLoaded(
                DateTime(int.parse(parts[0]), int.parse(parts[1]), 1),
                force: true,
              ));
            }
          }
          if (_recent90dLoaded) {
            _recent90dStale = true;
            if (_recent90dController.hasListener) {
              unawaited(_ensureRecent90dLoaded(force: true, incremental: false));
            }
          }
          break;
        case AdminCacheTopic.jornadas:
          final targetMonths = affectedMonthKeys.isNotEmpty
              ? affectedMonthKeys
              : _loadedShiftMonths.toSet();
          for (final key in targetMonths) {
            _staleShiftMonths.add(key);
            final ctrl = _shiftMonthControllers[key];
            if (ctrl != null && ctrl.hasListener) {
              final parts = key.split('-');
              unawaited(_ensureShiftMonthLoaded(
                DateTime(int.parse(parts[0]), int.parse(parts[1]), 1),
                force: true,
              ));
            }
          }
          break;
        case AdminCacheTopic.vehiculos:
          _vehiclesStale = true;
          if (_vehiclesController.hasListener) {
            unawaited(_ensureVehiclesLoaded(force: true));
          }
          break;
        case AdminCacheTopic.choferes:
          _choferesStale = true;
          if (_choferesController.hasListener || _adminsController.hasListener) {
            unawaited(_ensureChoferesLoaded(force: true));
          }
          break;
        case AdminCacheTopic.viaticos:
          for (final delId in event.deletedIds) {
            _viaticosById.remove(delId);
            _viaticoUpdatedAt.remove(delId);
          }
          _viaticosStale = true;
          _pendingCountStale = true;
          if (_viaticosController.hasListener) {
            unawaited(_ensureViaticosLoaded(force: true, incremental: false));
          } else if (_pendingCountController.hasListener) {
            unawaited(_ensurePendingCountLoaded(force: true));
          }
          break;
        case AdminCacheTopic.liquidaciones:
          final targetMonths = affectedMonthKeys.isNotEmpty
              ? affectedMonthKeys
              : _liqByMonth.keys.toSet();
          for (final key in targetMonths) {
            _staleLiqMonths.add(key);
            final ctrl = _liqControllers[key];
            if (ctrl != null && ctrl.hasListener) {
              final parts = key.split('-');
              unawaited(_ensureLiqMonthLoaded(
                DateTime(int.parse(parts[0]), int.parse(parts[1]), 1),
                force: true,
              ));
            }
          }
          break;
        case AdminCacheTopic.incidencias:
          _incidenciasStale = true;
          if (_incidenciasController.hasListener) {
            unawaited(_ensureIncidenciasLoaded(force: true, incremental: false));
          }
          break;
        case AdminCacheTopic.clientes:
          _clientsStale = true;
          if (_clientsController.hasListener) {
            unawaited(_ensureClientsLoaded(force: true));
          }
          break;
        case AdminCacheTopic.config:
          _configStale = true;
          if (_configController.hasListener) {
            unawaited(_ensureConfigLoaded(force: true));
          }
          break;
        case AdminCacheTopic.empresa:
          _companyStale = true;
          if (_companyController.hasListener) {
            unawaited(_ensureCompanyLoaded(force: true));
          }
          break;
        case AdminCacheTopic.cierres:
          _cierresStale = true;
          if (_cierresController.hasListener) {
            unawaited(_ensureCierresLoaded(force: true));
          }
          break;
        case AdminCacheTopic.invitaciones:
          _invitationsStale = true;
          if (_invitationsController.hasListener) {
            unawaited(_ensureInvitationsLoaded(force: true, incremental: false));
          }
          break;
        case AdminCacheTopic.cotizaciones:
          for (final delId in event.deletedIds) {
            _cotizacionesById.remove(delId);
            _cotizacionUpdatedAt.remove(delId);
          }
          _cotizacionesStale = true;
          if (_cotizacionesController.hasListener) {
            unawaited(_ensureCotizacionesLoaded(force: true, incremental: false));
          }
          break;
        case AdminCacheTopic.anuncios:
          _announcementsStale = true;
          if (_announcementsController.hasListener) {
            unawaited(_ensureAnnouncementsLoaded(force: true, incremental: false));
          }
          break;
        case AdminCacheTopic.cuentasPorPagar:
          _staleCxpPeriodos.addAll(_cxpByPeriodo.keys);
          break;
        case AdminCacheTopic.mantenimientos:
          _staleMantenimientosYears.addAll(_mantenimientosByYear.keys);
          break;
      }
    }
  }

  /// Resincroniza incrementalmente **solo** los slices que tienen oyentes activos en la vista
  /// actual al volver de `Idle Timeout` (`visibilityState == 'hidden'` o >= 15 min inactivo).
  /// Los slices cacheados sin oyentes se marcan `stale` para refrescarse solo si se vuelven a abrir.
  void handleIdleResumed(Duration? pauseDuration) {
    if (_disposed || idEmpresa.isEmpty) return;
    if (pauseDuration != null && pauseDuration < const Duration(seconds: 15)) {
      return;
    }

    // Viajes: solo resincronizar meses con oyentes activos.
    for (final key in _loadedTripMonths.toList()) {
      _staleTripMonths.add(key);
      final ctrl = _tripMonthControllers[key];
      if (ctrl != null && ctrl.hasListener) {
        final parts = key.split('-');
        unawaited(_ensureTripMonthLoaded(
          DateTime(int.parse(parts[0]), int.parse(parts[1]), 1),
          force: true,
        ));
      }
    }

    // Gastos: ventana reciente incremental y meses con oyentes activos.
    if (_recent90dLoaded) {
      _recent90dStale = true;
      if (_recent90dController.hasListener) {
        unawaited(_ensureRecent90dLoaded(force: true, incremental: true));
      }
    }
    for (final key in _loadedExpenseMonths.toList()) {
      _staleExpenseMonths.add(key);
      final ctrl = _expenseMonthControllers[key];
      if (ctrl != null && ctrl.hasListener) {
        final parts = key.split('-');
        unawaited(_ensureExpenseMonthLoaded(
          DateTime(int.parse(parts[0]), int.parse(parts[1]), 1),
          force: true,
        ));
      }
    }

    // Jornadas: solo meses con oyentes activos.
    for (final key in _loadedShiftMonths.toList()) {
      _staleShiftMonths.add(key);
      final ctrl = _shiftMonthControllers[key];
      if (ctrl != null && ctrl.hasListener) {
        final parts = key.split('-');
        unawaited(_ensureShiftMonthLoaded(
          DateTime(int.parse(parts[0]), int.parse(parts[1]), 1),
          force: true,
        ));
      }
    }

    // Viáticos y badge lateral: incremental si están visibles.
    if (_viaticosLoaded) {
      _viaticosStale = true;
      if (_viaticosController.hasListener) {
        unawaited(_ensureViaticosLoaded(force: true, incremental: true));
      }
    }
    if (_pendingViaticosCountCache != null) {
      _pendingCountStale = true;
      if (!_viaticosController.hasListener && _pendingCountController.hasListener) {
        unawaited(_ensurePendingCountLoaded(force: true));
      }
    }

    // Catálogos y vistas administrativas/contables.
    if (_vehiclesLoaded) {
      _vehiclesStale = true;
      if (_vehiclesController.hasListener) {
        unawaited(_ensureVehiclesLoaded(force: true));
      }
    }
    if (_choferesLoaded) {
      _choferesStale = true;
      if (_choferesController.hasListener || _adminsController.hasListener) {
        unawaited(_ensureChoferesLoaded(force: true));
      }
    }
    if (_configLoaded) {
      _configStale = true;
      if (_configController.hasListener) {
        unawaited(_ensureConfigLoaded(force: true));
      }
    }
    if (_companyLoaded) {
      _companyStale = true;
      if (_companyController.hasListener) {
        unawaited(_ensureCompanyLoaded(force: true));
      }
    }
    if (_cierresLoaded) {
      _cierresStale = true;
      if (_cierresController.hasListener) {
        unawaited(_ensureCierresLoaded(force: true));
      }
    }
    if (_clientsLoaded) {
      _clientsStale = true;
      if (_clientsController.hasListener) {
        unawaited(_ensureClientsLoaded(force: true));
      }
    }
    for (final key in _liqByMonth.keys.toList()) {
      _staleLiqMonths.add(key);
      final ctrl = _liqControllers[key];
      if (ctrl != null && ctrl.hasListener) {
        final parts = key.split('-');
        unawaited(_ensureLiqMonthLoaded(
          DateTime(int.parse(parts[0]), int.parse(parts[1]), 1),
          force: true,
        ));
      }
    }
    if (_incidenciasLoaded) {
      _incidenciasStale = true;
      if (_incidenciasController.hasListener) {
        unawaited(_ensureIncidenciasLoaded(force: true, incremental: true));
      }
    }
    if (_invitationsLoaded) {
      _invitationsStale = true;
      if (_invitationsController.hasListener) {
        unawaited(_ensureInvitationsLoaded(force: true, incremental: true));
      }
    }
    if (_cotizacionesLoaded) {
      _cotizacionesStale = true;
      if (_cotizacionesController.hasListener) {
        unawaited(_ensureCotizacionesLoaded(force: true, incremental: true));
      }
    }
    if (_announcementsLoaded) {
      _announcementsStale = true;
      if (_announcementsController.hasListener) {
        unawaited(_ensureAnnouncementsLoaded(force: true, incremental: true));
      }
    }
    _staleCxpPeriodos.addAll(_cxpByPeriodo.keys);
    _staleMantenimientosYears.addAll(_mantenimientosByYear.keys);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _syncBusSub?.cancel();
    _cierreStatusSub?.cancel();

    for (final c in _tripMonthControllers.values) {
      c.close();
    }
    for (final c in _expenseMonthControllers.values) {
      c.close();
    }
    for (final c in _shiftMonthControllers.values) {
      c.close();
    }
    for (final c in _liqControllers.values) {
      c.close();
    }
    _recent90dController.close();
    _viaticosController.close();
    _pendingCountController.close();
    _vehiclesController.close();
    _choferesController.close();
    _adminsController.close();
    _configController.close();
    _companyController.close();
    _cierresController.close();
    _clientsController.close();
    _incidenciasController.close();
    _invitationsController.close();
    _cotizacionesController.close();
    _announcementsController.close();
  }
}

