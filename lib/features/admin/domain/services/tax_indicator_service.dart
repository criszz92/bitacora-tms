import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../core/models/fiscal_parameters_model.dart';

/// Estado transparente de frescura y origen de indicadores económicos UF/UTM (`CNT-037`).
class TaxIndicatorResult<T> {
  final T value;
  final bool isStale;
  final bool isFallback;
  final DateTime? lastUpdatedAt;
  final String? staleWarningMessage;

  const TaxIndicatorResult({
    required this.value,
    required this.isStale,
    required this.isFallback,
    required this.lastUpdatedAt,
    required this.staleWarningMessage,
  });
}

/// Snapshot consolidado del estado UF + UTM para mostrar alertas no bloqueantes en la UI tributaria.
class TaxIndicatorsHealth {
  final double? ufValue;
  final double? utmValue;
  final String? utmMonthKey;
  final bool isStale;
  final bool isFallback;
  final DateTime? lastUpdatedAt;
  final String? staleWarningMessage;

  const TaxIndicatorsHealth({
    this.ufValue,
    this.utmValue,
    this.utmMonthKey,
    this.isStale = false,
    this.isFallback = false,
    this.lastUpdatedAt,
    this.staleWarningMessage,
  });
}

class _EndpointBackoffState {
  final int failureCount;
  final DateTime nextAllowedAt;

  const _EndpointBackoffState({
    required this.failureCount,
    required this.nextAllowedAt,
  });
}

/// Servicio resiliente de indicadores tributarios chilenos (UF y UTM) vía mindicador.cl (`CNT-037`, `PRF-018`).
///
/// - Timeout estricto de 6 segundos por solicitud HTTP sin retries infinitos.
/// - Backoff exponencial acotado por endpoint (2 s -> 4 s -> 8 s ... máx. 5 min) ante fallos HTTP.
/// - Cachés en RAM acotados con política LRU (máx. 36 entradas/meses por indicador) + `SharedPreferences`.
/// - Nunca lanza excepción no controlada ante timeout o caída de API; expone `isStale`,
///   `isFallback`, `lastUpdatedAt` y `staleWarningMessage`.
class TaxIndicatorService {
  static const Duration requestTimeout = Duration(seconds: 6);
  static const Duration ufFreshnessTtl = Duration(hours: 24);
  static const Duration baseBackoffDelay = Duration(seconds: 2);
  static const Duration maxBackoffDelay = Duration(minutes: 5);

  /// Cota máxima de entradas mensuales por indicador en RAM (política LRU — `PRF-018`).
  static const int maxCachedEntries = 36;

  /// Cota máxima de años completos UTM en RAM (3 años × 12 meses = 36 meses).
  static const int maxCachedUtmYears = 3;

  /// Valores semilla de último recurso — [VERIFICAR CON CONTADOR / SII / DT / PREVIRED]
  static const double defaultSeedUf = 38500.0;
  static const double defaultSeedUtm = 69500.0;

  static const String _prefsUfKey = 'tax_indicator_uf_cache_v1';
  static const String _prefsUtmKeyPrefix = 'tax_indicator_utm_year_v1_';

  final http.Client _client;
  final bool _ownsClient;
  final DateTime Function() _nowProvider;
  final int _maxEntries;
  final int _maxUtmYears;
  bool _isDisposed = false;

  // Cachés en RAM acotados por política LRU (LinkedHashMap mantiene orden de uso)
  double? _cachedUf;
  DateTime? _ufFetchedAt;
  final LinkedHashMap<String, ({double value, DateTime fetchedAt})> _ufLruCache =
      LinkedHashMap<String, ({double value, DateTime fetchedAt})>();
  final LinkedHashMap<int, Map<String, double>> _utmByYearCache =
      LinkedHashMap<int, Map<String, double>>();
  final LinkedHashMap<int, DateTime> _utmYearFetchedAt =
      LinkedHashMap<int, DateTime>();
  final LinkedHashMap<String, double> _utmMonthlyLruCache =
      LinkedHashMap<String, double>();
  final LinkedHashMap<String, _EndpointBackoffState> _backoffByEndpoint =
      LinkedHashMap<String, _EndpointBackoffState>();

  // Estado observable del último acceso
  bool _isStale = false;
  bool _isFallback = false;
  DateTime? _lastUpdatedAt;
  String? _staleWarningMessage;

  TaxIndicatorService({
    http.Client? client,
    DateTime Function()? nowProvider,
    int maxEntries = maxCachedEntries,
    int maxUtmYears = maxCachedUtmYears,
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null,
        _nowProvider = nowProvider ?? DateTime.now,
        _maxEntries = maxEntries < 1 ? 1 : maxEntries,
        _maxUtmYears = maxUtmYears < 1 ? 1 : maxUtmYears;

  bool get isStale => _isStale;
  bool get isFallback => _isFallback;
  DateTime? get lastUpdatedAt => _lastUpdatedAt;
  String? get staleWarningMessage => _staleWarningMessage;

  @visibleForTesting
  int get cachedUtmYearCount => _utmByYearCache.length;

  @visibleForTesting
  List<int> get cachedUtmYears => List<int>.unmodifiable(_utmByYearCache.keys);

  @visibleForTesting
  int get cachedUtmMonthCount => _utmMonthlyLruCache.length;

  @visibleForTesting
  List<String> get cachedUtmMonthKeys => List<String>.unmodifiable(_utmMonthlyLruCache.keys);

  @visibleForTesting
  int get cachedUfEntryCount => _ufLruCache.length;

  @visibleForTesting
  int get trackedBackoffCount => _backoffByEndpoint.length;

  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    _ufLruCache.clear();
    _utmByYearCache.clear();
    _utmYearFetchedAt.clear();
    _utmMonthlyLruCache.clear();
    _backoffByEndpoint.clear();
    if (_ownsClient) {
      _client.close();
    }
  }

  static String monthKeyFromDate(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}';

  static String _dayKeyFromDate(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static void _putLru<K, V>(LinkedHashMap<K, V> map, K key, V value, int maxSize) {
    if (map.containsKey(key)) {
      map.remove(key);
    } else if (map.length >= maxSize) {
      map.remove(map.keys.first);
    }
    map[key] = value;
  }

  static V? _getLru<K, V>(LinkedHashMap<K, V> map, K key) {
    if (!map.containsKey(key)) return null;
    final val = map.remove(key) as V;
    map[key] = val;
    return val;
  }

  void _storeUtmYearInMemory(int year, Map<String, double> history, DateTime fetchedAt) {
    final immutableHistory = Map<String, double>.unmodifiable(history);
    _putLru(_utmByYearCache, year, immutableHistory, _maxUtmYears);
    _putLru(_utmYearFetchedAt, year, fetchedAt, _maxUtmYears);
    for (final entry in immutableHistory.entries) {
      _putLru(_utmMonthlyLruCache, entry.key, entry.value, _maxEntries);
    }
  }

  void _storeUfInMemory(double value, DateTime fetchedAt) {
    _cachedUf = value;
    _ufFetchedAt = fetchedAt;
    _putLru(
      _ufLruCache,
      _dayKeyFromDate(fetchedAt),
      (value: value, fetchedAt: fetchedAt),
      _maxEntries,
    );
  }

  bool _isInBackoff(String endpointKey, DateTime now) {
    final state = _backoffByEndpoint[endpointKey];
    if (state == null) return false;
    return now.isBefore(state.nextAllowedAt);
  }

  void _recordEndpointSuccess(String endpointKey) {
    _backoffByEndpoint.remove(endpointKey);
  }

  void _recordEndpointFailure(String endpointKey, DateTime now) {
    final prev = _backoffByEndpoint[endpointKey];
    final nextFailures = (prev?.failureCount ?? 0) + 1;
    final shift = (nextFailures - 1).clamp(0, 10);
    final rawSeconds = baseBackoffDelay.inSeconds * (1 << shift);
    final clampedSeconds = rawSeconds.clamp(
      baseBackoffDelay.inSeconds,
      maxBackoffDelay.inSeconds,
    );
    _putLru(
      _backoffByEndpoint,
      endpointKey,
      _EndpointBackoffState(
        failureCount: nextFailures,
        nextAllowedAt: now.add(Duration(seconds: clampedSeconds)),
      ),
      _maxEntries,
    );
  }

  /// Ejecuta GET unificado con timeout estricto (6 s) y control de backoff exponencial acotado.
  Future<Map<String, dynamic>?> _fetchJsonWithBackoff({
    required String endpointKey,
    required Uri uri,
    required DateTime now,
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh && _isInBackoff(endpointKey, now)) {
      return null;
    }
    try {
      final response = await _client.get(uri).timeout(requestTimeout);
      if (response.statusCode == 200) {
        final decoded = json.decode(response.body);
        if (decoded is Map<String, dynamic>) {
          _recordEndpointSuccess(endpointKey);
          return decoded;
        }
        if (decoded is Map) {
          _recordEndpointSuccess(endpointKey);
          return Map<String, dynamic>.from(decoded);
        }
      }
      _recordEndpointFailure(endpointKey, now);
      return null;
    } catch (_) {
      _recordEndpointFailure(endpointKey, now);
      return null;
    }
  }

  /// Obtiene el historial mensual de UTM (`{"YYYY-MM": valor}`) para [year].
  /// Mantiene compatibilidad de firma con invocadores previos.
  Future<Map<String, double>> fetchUtmYearlyHistory(int year) async {
    final res = await fetchUtmYearlyHistoryWithStatus(year);
    return res.value;
  }

  /// Obtiene el historial de UTM para [year] junto con metadatos de frescura y fallback.
  Future<TaxIndicatorResult<Map<String, double>>> fetchUtmYearlyHistoryWithStatus(
    int year, {
    String? targetMonthKey,
    bool forceRefresh = false,
  }) async {
    final now = _nowProvider();
    final expectedMonthKey = targetMonthKey ?? monthKeyFromDate(now);
    final endpointKey = 'utm_$year';

    final decoded = await _fetchJsonWithBackoff(
      endpointKey: endpointKey,
      uri: Uri.parse('https://mindicador.cl/api/utm/$year'),
      now: now,
      forceRefresh: forceRefresh,
    );

    if (decoded != null && decoded['serie'] is List) {
      final List serie = decoded['serie'] as List;
      final Map<String, double> history = {};

      for (final item in serie) {
        if (item is! Map) continue;
        final fechaRaw = item['fecha']?.toString();
        final valorRaw = item['valor'];
        if (fechaRaw == null || valorRaw is! num) continue;
        final date = DateTime.tryParse(fechaRaw);
        if (date == null) continue;
        final key = monthKeyFromDate(date);
        history[key] = valorRaw.toDouble();
      }

      if (history.isNotEmpty) {
        _storeUtmYearInMemory(year, history, now);
        await _saveUtmCache(year, history, now);

        final bool missingCurrentMonth =
            year == now.year && !history.containsKey(expectedMonthKey);
        _updateStatus(
          isStale: missingCurrentMonth,
          isFallback: false,
          lastUpdatedAt: now,
          warning: missingCurrentMonth
              ? 'UTM de $expectedMonthKey aún no publicada por mindicador.cl — $kFiscalVerificationTag'
              : null,
        );
        return TaxIndicatorResult(
          value: Map<String, double>.unmodifiable(history),
          isStale: _isStale,
          isFallback: _isFallback,
          lastUpdatedAt: _lastUpdatedAt,
          staleWarningMessage: _staleWarningMessage,
        );
      }
    }

    // Respaldo 1: memoria (LRU) o SharedPreferences
    final cached = await _loadUtmCache(year);
    if (cached != null && cached.history.isNotEmpty) {
      const warn =
          'No se pudo actualizar la UTM en línea; usando caché local — $kFiscalVerificationTag';
      _updateStatus(
        isStale: true,
        isFallback: true,
        lastUpdatedAt: cached.fetchedAt,
        warning: warn,
      );
      return TaxIndicatorResult(
        value: Map<String, double>.unmodifiable(cached.history),
        isStale: _isStale,
        isFallback: _isFallback,
        lastUpdatedAt: _lastUpdatedAt,
        staleWarningMessage: _staleWarningMessage,
      );
    }

    // Respaldo 2: sin caché previa
    final warn =
        'Sin conexión con mindicador.cl para UTM $year; se requiere verificación manual — $kFiscalVerificationTag';
    _updateStatus(
      isStale: true,
      isFallback: true,
      lastUpdatedAt: null,
      warning: warn,
    );
    return TaxIndicatorResult(
      value: const {},
      isStale: true,
      isFallback: true,
      lastUpdatedAt: null,
      staleWarningMessage: warn,
    );
  }

  /// Obtiene la UF vigente (con caché >24h marcada como desactualizada y timeout estricto de 6 s).
  Future<TaxIndicatorResult<double>> fetchCurrentUf({
    double? fallbackSeedUf,
    bool forceRefresh = false,
  }) async {
    final now = _nowProvider();
    final seed = fallbackSeedUf ?? defaultSeedUf;

    if (!forceRefresh &&
        _cachedUf != null &&
        _ufFetchedAt != null &&
        now.difference(_ufFetchedAt!) <= ufFreshnessTtl) {
      _getLru(_ufLruCache, _dayKeyFromDate(_ufFetchedAt!));
      _updateStatus(
        isStale: false,
        isFallback: false,
        lastUpdatedAt: _ufFetchedAt,
        warning: null,
      );
      return TaxIndicatorResult(
        value: _cachedUf!,
        isStale: false,
        isFallback: false,
        lastUpdatedAt: _ufFetchedAt,
        staleWarningMessage: null,
      );
    }

    final decoded = await _fetchJsonWithBackoff(
      endpointKey: 'uf',
      uri: Uri.parse('https://mindicador.cl/api/uf'),
      now: now,
      forceRefresh: forceRefresh,
    );

    if (decoded != null &&
        decoded['serie'] is List &&
        (decoded['serie'] as List).isNotEmpty) {
      final first = (decoded['serie'] as List).first;
      if (first is Map && first['valor'] is num) {
        final value = (first['valor'] as num).toDouble();
        _storeUfInMemory(value, now);
        await _saveUfCache(value, now);

        _updateStatus(
          isStale: false,
          isFallback: false,
          lastUpdatedAt: now,
          warning: null,
        );
        return TaxIndicatorResult(
          value: value,
          isStale: false,
          isFallback: false,
          lastUpdatedAt: now,
          staleWarningMessage: null,
        );
      }
    }

    // Respaldo 1: memoria o SharedPreferences
    final cached = await _loadUfCache();
    if (cached != null) {
      final age = now.difference(cached.fetchedAt);
      final warn =
          'UF en caché local (última actualización hace ${age.inHours} h) — $kFiscalVerificationTag';
      _updateStatus(
        isStale: true,
        isFallback: true,
        lastUpdatedAt: cached.fetchedAt,
        warning: warn,
      );
      return TaxIndicatorResult(
        value: cached.value,
        isStale: true,
        isFallback: true,
        lastUpdatedAt: cached.fetchedAt,
        staleWarningMessage: warn,
      );
    }

    // Respaldo 2: valor semilla referencial
    const warn =
        'No se pudo obtener la UF en línea; usando valor referencial — $kFiscalVerificationTag';
    _updateStatus(
      isStale: true,
      isFallback: true,
      lastUpdatedAt: null,
      warning: warn,
    );
    return TaxIndicatorResult(
      value: seed,
      isStale: true,
      isFallback: true,
      lastUpdatedAt: null,
      staleWarningMessage: warn,
    );
  }

  /// Sincroniza y evalúa en conjunto UF actual + UTM del mes [referenceMonth] para la UI F29.
  Future<TaxIndicatorsHealth> evaluateIndicatorsHealth({
    required DateTime referenceMonth,
    Map<String, double> persistedUtmHistory = const {},
    double? fallbackUtmValue,
  }) async {
    final monthKey = monthKeyFromDate(referenceMonth);
    final ufRes = await fetchCurrentUf();

    double? utmVal = persistedUtmHistory[monthKey];
    bool utmStale = false;
    bool utmFallback = false;
    DateTime? utmUpdatedAt;
    String? utmWarn;

    if (utmVal == null) {
      final utmRes = await fetchUtmYearlyHistoryWithStatus(
        referenceMonth.year,
        targetMonthKey: monthKey,
      );
      utmVal = utmRes.value[monthKey] ?? fallbackUtmValue;
      utmStale = utmRes.isStale || !utmRes.value.containsKey(monthKey);
      utmFallback = utmRes.isFallback || !utmRes.value.containsKey(monthKey);
      utmUpdatedAt = utmRes.lastUpdatedAt;
      utmWarn = utmRes.staleWarningMessage;
    }

    final combinedStale = ufRes.isStale || utmStale;
    final combinedFallback = ufRes.isFallback || utmFallback;
    final combinedUpdatedAt = ufRes.lastUpdatedAt ?? utmUpdatedAt;
    String? warning;
    if (combinedStale || combinedFallback) {
      final parts = <String>[
        ?ufRes.staleWarningMessage,
        ?utmWarn,
      ];
      warning = parts.isNotEmpty
          ? parts.join(' | ')
          : 'Indicadores UF/UTM desactualizados — $kFiscalVerificationTag';
    }

    _updateStatus(
      isStale: combinedStale,
      isFallback: combinedFallback,
      lastUpdatedAt: combinedUpdatedAt,
      warning: warning,
    );

    return TaxIndicatorsHealth(
      ufValue: ufRes.value,
      utmValue: utmVal,
      utmMonthKey: monthKey,
      isStale: combinedStale,
      isFallback: combinedFallback,
      lastUpdatedAt: combinedUpdatedAt,
      staleWarningMessage: warning,
    );
  }

  void _updateStatus({
    required bool isStale,
    required bool isFallback,
    required DateTime? lastUpdatedAt,
    required String? warning,
  }) {
    _isStale = isStale;
    _isFallback = isFallback;
    _lastUpdatedAt = lastUpdatedAt;
    _staleWarningMessage = warning;
  }

  Future<void> _saveUfCache(double value, DateTime fetchedAt) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _prefsUfKey,
        json.encode({
          'value': value,
          'fetchedAt': fetchedAt.toIso8601String(),
        }),
      );
    } catch (_) {}
  }

  Future<({double value, DateTime fetchedAt})?> _loadUfCache() async {
    if (_cachedUf != null && _ufFetchedAt != null) {
      _getLru(_ufLruCache, _dayKeyFromDate(_ufFetchedAt!));
      return (value: _cachedUf!, fetchedAt: _ufFetchedAt!);
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsUfKey);
      if (raw == null || raw.isEmpty) return null;
      final map = json.decode(raw);
      if (map is! Map) return null;
      final val = (map['value'] as num?)?.toDouble();
      final dt = DateTime.tryParse(map['fetchedAt']?.toString() ?? '');
      if (val == null || dt == null) return null;
      _storeUfInMemory(val, dt);
      return (value: val, fetchedAt: dt);
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveUtmCache(
    int year,
    Map<String, double> history,
    DateTime fetchedAt,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        '$_prefsUtmKeyPrefix$year',
        json.encode({
          'history': history,
          'fetchedAt': fetchedAt.toIso8601String(),
        }),
      );
    } catch (_) {}
  }

  Future<({Map<String, double> history, DateTime fetchedAt})?> _loadUtmCache(
    int year,
  ) async {
    final memHistory = _getLru(_utmByYearCache, year);
    final memFetchedAt = _getLru(_utmYearFetchedAt, year);
    if (memHistory != null && memFetchedAt != null) {
      return (
        history: memHistory,
        fetchedAt: memFetchedAt,
      );
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('$_prefsUtmKeyPrefix$year');
      if (raw == null || raw.isEmpty) return null;
      final map = json.decode(raw);
      if (map is! Map) return null;
      final dt = DateTime.tryParse(map['fetchedAt']?.toString() ?? '');
      final rawHist = map['history'];
      if (dt == null || rawHist is! Map) return null;
      final parsed = <String, double>{};
      rawHist.forEach((k, v) {
        if (v is num) parsed[k.toString()] = v.toDouble();
      });
      if (parsed.isEmpty) return null;
      _storeUtmYearInMemory(year, parsed, dt);
      return (history: parsed, fetchedAt: dt);
    } catch (_) {
      return null;
    }
  }
}
