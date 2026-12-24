import 'dart:async';

import 'web_idle_detector_stub.dart'
    if (dart.library.js_interop) 'web_idle_detector_web.dart' as platform;

/// Estado inmutable del detector de visibilidad e inactividad Web (Bloque 2 — Contención Firebase).
class WebIdleState {
  final bool isHidden;
  final bool isIdleTimeout;
  final DateTime? pausedAt;
  final Duration? lastPauseDuration;
  final int resumeEpoch;

  const WebIdleState({
    this.isHidden = false,
    this.isIdleTimeout = false,
    this.pausedAt,
    this.lastPauseDuration,
    this.resumeEpoch = 0,
  });

  bool get isPaused => isHidden || isIdleTimeout;

  WebIdleState copyWith({
    bool? isHidden,
    bool? isIdleTimeout,
    DateTime? pausedAt,
    bool clearPausedAt = false,
    Duration? lastPauseDuration,
    bool clearLastPauseDuration = false,
    int? resumeEpoch,
  }) {
    return WebIdleState(
      isHidden: isHidden ?? this.isHidden,
      isIdleTimeout: isIdleTimeout ?? this.isIdleTimeout,
      pausedAt: clearPausedAt ? null : (pausedAt ?? this.pausedAt),
      lastPauseDuration: clearLastPauseDuration
          ? null
          : (lastPauseDuration ?? this.lastPauseDuration),
      resumeEpoch: resumeEpoch ?? this.resumeEpoch,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is WebIdleState &&
      other.isHidden == isHidden &&
      other.isIdleTimeout == isIdleTimeout &&
      other.pausedAt == pausedAt &&
      other.lastPauseDuration == lastPauseDuration &&
      other.resumeEpoch == resumeEpoch;

  @override
  int get hashCode =>
      Object.hash(isHidden, isIdleTimeout, pausedAt, lastPauseDuration, resumeEpoch);
}

/// Controlador puro y testeable de pausa automática por pestaña oculta (`visibilityState == 'hidden'`)
/// o inactividad prolongada (~15 min) en Flutter Web. En móvil (`enabled: false`), permanece siempre
/// activo y no crea timers ni listeners DOM.
class WebIdleController {
  final Duration inactivityTimeout;
  final Duration activityThrottle;
  final DateTime Function() _nowProvider;
  final bool enabled;
  final void Function(WebIdleState state) _onStateChanged;

  WebIdleState _state = const WebIdleState();
  Timer? _idleTimer;
  void Function()? _detachDom;
  DateTime? _lastActivityHandledAt;
  bool _disposed = false;

  WebIdleController({
    this.inactivityTimeout = const Duration(minutes: 15),
    this.activityThrottle = const Duration(seconds: 5),
    DateTime Function()? nowProvider,
    required this.enabled,
    required void Function(WebIdleState state) onStateChanged,
  })  : _nowProvider = nowProvider ?? DateTime.now,
        _onStateChanged = onStateChanged;

  WebIdleState get state => _state;

  /// Inicializa el controlador y adjunta listeners DOM cuando [enabled] es `true`.
  void start({bool attachDomListeners = true, bool? initialHiddenOverride}) {
    if (_disposed || !enabled) return;

    final initialHidden = initialHiddenOverride ?? platform.isWebDocumentHidden();
    if (attachDomListeners) {
      _detachDom?.call();
      _detachDom = platform.attachWebIdleDomListeners(
        onVisibilityChanged: handleVisibilityChanged,
        onUserActivity: recordUserActivity,
      );
    }

    if (initialHidden) {
      _idleTimer?.cancel();
      _idleTimer = null;
      _emit(_state.copyWith(isHidden: true, pausedAt: _nowProvider()));
    } else {
      _scheduleIdleTimer();
    }
  }

  void handleVisibilityChanged(bool isHidden) {
    if (_disposed || !enabled) return;

    final now = _nowProvider();
    if (isHidden) {
      if (_state.isHidden) return;
      _idleTimer?.cancel();
      _idleTimer = null;
      _emit(
        _state.copyWith(
          isHidden: true,
          pausedAt: _state.isPaused ? _state.pausedAt : now,
        ),
      );
      return;
    }

    // Pestaña vuelve a estar visible.
    if (!_state.isPaused) {
      _scheduleIdleTimer();
      return;
    }

    final pauseDuration = _state.pausedAt != null ? now.difference(_state.pausedAt!) : null;
    _lastActivityHandledAt = now;
    _emit(
      _state.copyWith(
        isHidden: false,
        isIdleTimeout: false,
        clearPausedAt: true,
        lastPauseDuration: pauseDuration,
        resumeEpoch: _state.resumeEpoch + 1,
      ),
    );
    _scheduleIdleTimer();
  }

  void recordUserActivity({bool force = false}) {
    if (_disposed || !enabled) return;
    // Si la pestaña está oculta, no reactivar hasta visibilityState == 'visible'.
    if (_state.isHidden) return;

    final now = _nowProvider();
    if (_state.isIdleTimeout) {
      final pauseDuration = _state.pausedAt != null ? now.difference(_state.pausedAt!) : null;
      _lastActivityHandledAt = now;
      _emit(
        _state.copyWith(
          isIdleTimeout: false,
          clearPausedAt: true,
          lastPauseDuration: pauseDuration,
          resumeEpoch: _state.resumeEpoch + 1,
        ),
      );
      _scheduleIdleTimer();
      return;
    }

    if (!force &&
        _lastActivityHandledAt != null &&
        now.difference(_lastActivityHandledAt!) < activityThrottle) {
      return;
    }
    _lastActivityHandledAt = now;
    _scheduleIdleTimer();
  }

  void _scheduleIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = Timer(inactivityTimeout, _onInactivityTimeout);
  }

  void _onInactivityTimeout() {
    if (_disposed || !enabled || _state.isHidden || _state.isIdleTimeout) return;
    final now = _nowProvider();
    _idleTimer = null;
    _emit(
      _state.copyWith(
        isIdleTimeout: true,
        pausedAt: now,
      ),
    );
  }

  void _emit(WebIdleState next) {
    if (_disposed || next == _state) return;
    _state = next;
    _onStateChanged(next);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _idleTimer?.cancel();
    _idleTimer = null;
    _detachDom?.call();
    _detachDom = null;
  }
}

