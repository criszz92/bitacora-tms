import 'dart:async';
import 'dart:math' as math;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import '../../features/admin/domain/models/infraestructura_vial_model.dart';
import '../../features/admin/data/repositories/infraestructura_repository.dart';
import '../../features/admin/domain/services/modogps_service.dart';
import '../services/location_service.dart';
import '../services/push_notification_service.dart';
import 'road_infrastructure_detector.dart';

/// Fuente de telemetría GPS que alimenta al monitor (`ARQ-013`).
/// Mantener posiciones previas separadas impide zigzags artificiales entre
/// el GPS local del teléfono y el GPS satelital con retardo de 30–60 s.
enum RoutePositionSource {
  phone,
  satellite,
}

/// Alerta activa generada en ruta para advertir al conductor
class RouteAlert {
  final String id;
  final String title;
  final String message;
  final TipoPuntoInfraestructura tipo;
  final DateTime timestamp;
  final double distanceMeters;
  final String? puntoId;

  RouteAlert({
    required this.id,
    required this.title,
    required this.message,
    required this.tipo,
    required this.timestamp,
    required this.distanceMeters,
    this.puntoId,
  });
}

/// Estado del monitor de ruta en vivo
class RouteMonitorState {
  final List<RouteAlert> activeAlerts;
  final List<PuntoInfraestructuraModel> passedTolls;
  final double estimatedTollsTotal;
  final DateTime? lastCheckTime;

  RouteMonitorState({
    this.activeAlerts = const [],
    this.passedTolls = const [],
    this.estimatedTollsTotal = 0.0,
    this.lastCheckTime,
  });

  RouteMonitorState copyWith({
    List<RouteAlert>? activeAlerts,
    List<PuntoInfraestructuraModel>? passedTolls,
    double? estimatedTollsTotal,
    DateTime? lastCheckTime,
  }) {
    return RouteMonitorState(
      activeAlerts: activeAlerts ?? this.activeAlerts,
      passedTolls: passedTolls ?? this.passedTolls,
      estimatedTollsTotal: estimatedTollsTotal ?? this.estimatedTollsTotal,
      lastCheckTime: lastCheckTime ?? this.lastCheckTime,
    );
  }
}

/// Diagnóstico por tick de evaluación (permite verificar el pre-filtro *bounding-box* en tests `PRF-006`).
class RouteMonitorEvaluationResult {
  final bool emitted;
  final bool throttled;
  final int boundingBoxSkipped;
  final int haversineEvaluated;
  final List<RouteAlert> newAlerts;
  final RouteMonitorState state;

  const RouteMonitorEvaluationResult({
    required this.emitted,
    required this.throttled,
    required this.boundingBoxSkipped,
    required this.haversineEvaluated,
    required this.newAlerts,
    required this.state,
  });
}

/// Callback opcional para despachar notificaciones locales (inyectable en tests).
typedef RouteAlertNotifier = void Function({
  required int id,
  required String title,
  required String body,
});

/// Motor desacoplado y testeable del monitor de ruta en vivo (`ARQ-013`, `PRF-006`).
/// - Pre-filtra puntos lejanos mediante *bounding-box* rápido `O(1)` antes de cualquier Haversine/segmento.
/// - Separa `previousPhonePos` y `previousSatPos` para evitar cruces falsos por retardo satelital.
/// - Aplica throttle por fuente (50 m / 5 s) y emite únicamente cuando cambian alertas o peajes.
/// - Libera estado, buffers y suscripciones de forma segura en [dispose].
class RouteLiveMonitorEngine {
  /// Margen en grados del *bounding-box* rápido (`0.05° ≈ 5,5 km lat / ~4,4 km lng` en Chile),
  /// superior al mayor umbral de alerta (restricción horaria 4 km / romana 2,5 km / peaje).
  static const double defaultBoundingBoxDeltaDeg = 0.05;
  static const Duration defaultMinEvalInterval = Duration(seconds: 5);
  static const double defaultMinMoveMeters = 50.0;

  final double boundingBoxDeltaDeg;
  final Duration minEvalInterval;
  final double minMoveMeters;
  final RouteAlertNotifier _notify;

  RouteMonitorState _state = RouteMonitorState();
  final Map<String, DateTime> _recentlyNotified = {};

  // ARQ-013: posiciones previas y marcas de throttle estrictamente separadas por fuente GPS
  LatLng? _previousPhonePos;
  LatLng? _previousSatPos;
  DateTime? _lastPhoneEvalAt;
  DateTime? _lastSatEvalAt;

  bool _disposed = false;
  int _lastBoundingBoxSkipped = 0;
  int _lastHaversineEvaluated = 0;

  final StreamController<RouteMonitorState> _controller =
      StreamController<RouteMonitorState>.broadcast();
  final List<StreamSubscription<dynamic>> _subscriptions = [];

  RouteLiveMonitorEngine({
    this.boundingBoxDeltaDeg = defaultBoundingBoxDeltaDeg,
    this.minEvalInterval = defaultMinEvalInterval,
    this.minMoveMeters = defaultMinMoveMeters,
    RouteAlertNotifier? notifier,
  }) : _notify = notifier ?? _defaultNotify;

  static void _defaultNotify({
    required int id,
    required String title,
    required String body,
  }) {
    PushNotificationService.showCustomNotification(
      id: id,
      title: title,
      body: body,
    );
  }

  RouteMonitorState get currentState => _state;
  Stream<RouteMonitorState> get stream => _controller.stream;
  bool get isDisposed => _disposed;
  LatLng? get previousPhonePos => _previousPhonePos;
  LatLng? get previousSatPos => _previousSatPos;
  int get lastBoundingBoxSkipped => _lastBoundingBoxSkipped;
  int get lastHaversineEvaluated => _lastHaversineEvaluated;

  /// Registra una suscripción para garantizar su cancelación automática al llamar [dispose].
  void attachSubscription(StreamSubscription<dynamic> subscription) {
    if (_disposed) {
      unawaited(subscription.cancel());
      return;
    }
    _subscriptions.add(subscription);
  }

  /// Verifica en `O(1)` si un punto cae dentro del *bounding-box* expandido del segmento `[segStart, segEnd]` (`PRF-006`).
  static bool isInsideBoundingBox({
    required double pointLat,
    required double pointLng,
    required LatLng segStart,
    required LatLng segEnd,
    double deltaDeg = defaultBoundingBoxDeltaDeg,
  }) {
    final minLat = math.min(segStart.latitude, segEnd.latitude) - deltaDeg;
    final maxLat = math.max(segStart.latitude, segEnd.latitude) + deltaDeg;
    if (pointLat < minLat || pointLat > maxLat) return false;

    final minLng = math.min(segStart.longitude, segEnd.longitude) - deltaDeg;
    final maxLng = math.max(segStart.longitude, segEnd.longitude) + deltaDeg;
    if (pointLng < minLng || pointLng > maxLng) return false;

    return true;
  }

  /// Evalúa una nueva posición proveniente de [source] contra los [puntos] viales.
  RouteMonitorEvaluationResult evaluatePosition({
    required LatLng truckPos,
    required double? truckHeading,
    required DateTime now,
    required List<PuntoInfraestructuraModel> puntos,
    RoutePositionSource source = RoutePositionSource.phone,
    bool bypassThrottle = false,
  }) {
    if (_disposed) {
      return RouteMonitorEvaluationResult(
        emitted: false,
        throttled: false,
        boundingBoxSkipped: 0,
        haversineEvaluated: 0,
        newAlerts: const [],
        state: _state,
      );
    }

    final prevPos = source == RoutePositionSource.phone ? _previousPhonePos : _previousSatPos;
    final lastEvalAt = source == RoutePositionSource.phone ? _lastPhoneEvalAt : _lastSatEvalAt;

    void setSourceCursor(LatLng pos, DateTime evalAt) {
      if (source == RoutePositionSource.phone) {
        _previousPhonePos = pos;
        _lastPhoneEvalAt = evalAt;
      } else {
        _previousSatPos = pos;
        _lastSatEvalAt = evalAt;
      }
    }

    // Descartar coordenadas inválidas (0, 0) o NaN ante reconexiones GPS
    if (!truckPos.latitude.isFinite ||
        !truckPos.longitude.isFinite ||
        (truckPos.latitude == 0.0 && truckPos.longitude == 0.0)) {
      return RouteMonitorEvaluationResult(
        emitted: false,
        throttled: true,
        boundingBoxSkipped: 0,
        haversineEvaluated: 0,
        newAlerts: const [],
        state: _state,
      );
    }

    // PRF-006: throttle por fuente (máx. cada 5 s si se movió < 50 m)
    if (!bypassThrottle && prevPos != null && lastEvalAt != null) {
      final elapsed = now.difference(lastEvalAt);
      if (elapsed < minEvalInterval) {
        final approxDeltaLatM = (truckPos.latitude - prevPos.latitude).abs() * 111320.0;
        final approxDeltaLngM = (truckPos.longitude - prevPos.longitude).abs() * 88000.0;
        final approxMovedM = math.max(approxDeltaLatM, approxDeltaLngM);
        if (approxMovedM < minMoveMeters) {
          return RouteMonitorEvaluationResult(
            emitted: false,
            throttled: true,
            boundingBoxSkipped: 0,
            haversineEvaluated: 0,
            newAlerts: const [],
            state: _state,
          );
        }
      }
    }

    if (puntos.isEmpty) {
      setSourceCursor(truckPos, now);
      _lastBoundingBoxSkipped = 0;
      _lastHaversineEvaluated = 0;
      return RouteMonitorEvaluationResult(
        emitted: false,
        throttled: false,
        boundingBoxSkipped: 0,
        haversineEvaluated: 0,
        newAlerts: const [],
        state: _state,
      );
    }

    final segStart = prevPos ?? truckPos;
    final newAlerts = <RouteAlert>[];
    final currentPassed = List<PuntoInfraestructuraModel>.from(_state.passedTolls);
    double tollsSum = _state.estimatedTollsTotal;
    int bboxSkipped = 0;
    int haversineChecked = 0;

    for (final punto in puntos) {
      if (!punto.activo) continue;

      // PRF-006: pre-filtro rápido por bounding-box ANTES de cualquier cálculo Haversine / polilínea
      if (!isInsideBoundingBox(
        pointLat: punto.lat,
        pointLng: punto.lng,
        segStart: segStart,
        segEnd: truckPos,
        deltaDeg: boundingBoxDeltaDeg,
      )) {
        bboxSkipped++;
        continue;
      }

      haversineChecked++;
      final puntoPos = LatLng(punto.lat, punto.lng);
      final distM = RoadInfrastructureDetector.calculateDistanceMeters(truckPos, puntoPos);

      // 1. Validar sentido / dirección (Norte a Sur vs Sur a Norte)
      final bool matchesDir = RoadInfrastructureDetector.matchesDirection(
        truckHeading: truckHeading,
        sentidoPunto: punto.sentido,
      );

      if (!matchesDir) continue;

      // ─── A) EVALUAR ROMANAS / PESAJE (Alerta preventiva a 1.5 - 2.5 km) ───
      if (punto.tipo == TipoPuntoInfraestructura.romana) {
        if (distM <= 2500 && distM >= 100) {
          final alertId = 'romana-${punto.id}';
          final lastAlert = _recentlyNotified[alertId];

          if (lastAlert == null || now.difference(lastAlert).inMinutes >= 20) {
            final distKmStr = (distM / 1000.0).toStringAsFixed(1);
            final title = '⚠️ PRECAUCIÓN: Romana a $distKmStr km';
            final body = '${punto.nombre} (${punto.ruta}) • Control de pesaje obligatorio.';

            _notify(
              id: punto.id.hashCode,
              title: title,
              body: body,
            );

            _recentlyNotified[alertId] = now;
            newAlerts.add(RouteAlert(
              id: alertId,
              title: title,
              message: body,
              tipo: TipoPuntoInfraestructura.romana,
              timestamp: now,
              distanceMeters: distM,
              puntoId: punto.id,
            ));
          }
        }
      }

      // ─── B) EVALUAR RESTRICCIONES HORARIAS ───
      if (punto.tipo == TipoPuntoInfraestructura.restriccion) {
        if (distM <= 4000) {
          final res = RoadInfrastructureDetector.checkTimeRestriction(
            horarioStr: punto.horarioRestriccion,
            checkTime: now,
            marginMinutes: 25,
          );

          if (res['applies'] == true) {
            final alertId = 'restriccion-${punto.id}';
            final lastAlert = _recentlyNotified[alertId];

            if (lastAlert == null || now.difference(lastAlert).inMinutes >= 30) {
              final title = '⛔ ALERTA: Restricción Horaria';
              final body = '${punto.nombre}: ${res['detail']}';

              _notify(
                id: punto.id.hashCode,
                title: title,
                body: body,
              );

              _recentlyNotified[alertId] = now;
              newAlerts.add(RouteAlert(
                id: alertId,
                title: title,
                message: body,
                tipo: TipoPuntoInfraestructura.restriccion,
                timestamp: now,
                distanceMeters: distM,
                puntoId: punto.id,
              ));
            }
          }
        }
      }

      // ─── C) EVALUAR PEAJES (Cruce efectivo por distancia ortogonal al segmento) ───
      if (punto.tipo == TipoPuntoInfraestructura.peaje) {
        final detectionRadius = RoadInfrastructureDetector.getOptimalDetectionRadius(
          tipoCode: punto.tipo.code,
          subtipo: punto.subtipo,
          radioConfigurado: punto.radioMetros,
        );
        final tollDistM = RoadInfrastructureDetector.calculateDistanceToSegmentMeters(
          puntoPos,
          segStart,
          truckPos,
        );

        if (tollDistM <= detectionRadius || distM <= detectionRadius) {
          final passId = 'peaje-${punto.id}';
          final lastPass = _recentlyNotified[passId];

          if (lastPass == null || now.difference(lastPass).inMinutes >= 15) {
            _recentlyNotified[passId] = now;
            currentPassed.add(punto);

            final rate = punto.tarifaCamionPesado ?? punto.tarifaCamionSimple ?? 0.0;
            tollsSum += rate;

            final title = '🛣️ Peaje Detectado: ${punto.nombre}';
            final body = 'Sentido: ${punto.sentido} • Tarifa estimada: \$${rate.toInt()}';

            _notify(
              id: punto.id.hashCode,
              title: title,
              body: body,
            );

            newAlerts.add(RouteAlert(
              id: passId,
              title: title,
              message: body,
              tipo: TipoPuntoInfraestructura.peaje,
              timestamp: now,
              distanceMeters: distM,
              puntoId: punto.id,
            ));
          }
        }
      }
    }

    setSourceCursor(truckPos, now);
    _lastBoundingBoxSkipped = bboxSkipped;
    _lastHaversineEvaluated = haversineChecked;

    // PRF-006: emitir únicamente cuando cambian activeAlerts o passedTolls (evita rebuilds innecesarios)
    final bool hasMeaningfulChange =
        newAlerts.isNotEmpty || currentPassed.length != _state.passedTolls.length;
    if (hasMeaningfulChange) {
      _state = _state.copyWith(
        activeAlerts: [...newAlerts, ..._state.activeAlerts].take(5).toList(),
        passedTolls: currentPassed,
        estimatedTollsTotal: tollsSum,
        lastCheckTime: now,
      );
      if (!_disposed && !_controller.isClosed) {
        _controller.add(_state);
      }
    }

    return RouteMonitorEvaluationResult(
      emitted: hasMeaningfulChange,
      throttled: false,
      boundingBoxSkipped: bboxSkipped,
      haversineEvaluated: haversineChecked,
      newAlerts: newAlerts,
      state: _state,
    );
  }

  /// Libera todas las suscripciones, estado interno y cierra el stream (`ARQ-013`).
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final subs = List<StreamSubscription<dynamic>>.from(_subscriptions);
    _subscriptions.clear();
    for (final sub in subs) {
      try {
        await sub.cancel();
      } catch (_) {}
    }
    _recentlyNotified.clear();
    _previousPhonePos = null;
    _previousSatPos = null;
    _lastPhoneEvalAt = null;
    _lastSatEvalAt = null;
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

/// StreamProvider.autoDispose.family que emite el estado del monitor de ruta actualizado en vivo
final routeMonitorStreamProvider =
    StreamProvider.autoDispose.family<RouteMonitorState, String>((ref, targetPlate) async* {
  final engine = RouteLiveMonitorEngine();

  // 1. Suscripción GPS del teléfono (fuente `phone`, aislada de la antena satelital)
  final unifiedPosSub = LocationService.watchUnifiedPositions().listen(
    (pos) {
      final puntos = ref.read(puntosInfraestructuraProvider).value ?? const [];
      engine.evaluatePosition(
        truckPos: LatLng(pos.latitude, pos.longitude),
        truckHeading: pos.heading,
        now: DateTime.now(),
        puntos: puntos,
        source: RoutePositionSource.phone,
      );
    },
    onError: (_) {
      // Tolerar desconexiones momentáneas de GPS sin derribar el provider (`ARQ-013`)
    },
  );
  engine.attachSubscription(unifiedPosSub);

  // 2. Respaldo satelital ModoGPS (fuente `satellite`, separada para evitar zigzags `ARQ-013`)
  ref.listen<AsyncValue<GpsUnit?>>(
    singleVehicleGpsProvider(targetPlate),
    (previous, next) {
      final unit = next.value;
      if (unit == null) return;
      final puntos = ref.read(puntosInfraestructuraProvider).value ?? const [];
      engine.evaluatePosition(
        truckPos: unit.position,
        truckHeading: unit.course,
        now: DateTime.now(),
        puntos: puntos,
        source: RoutePositionSource.satellite,
      );
    },
  );

  ref.onDispose(() {
    unawaited(engine.dispose());
  });

  yield engine.currentState;
  yield* engine.stream;
});
