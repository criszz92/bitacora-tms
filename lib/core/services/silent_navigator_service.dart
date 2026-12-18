import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:latlong2/latlong.dart';
import '../../features/trips/domain/models/trip_milestone.dart';
import '../../features/trips/domain/models/trip_model.dart';
import '../../features/trips/presentation/providers/trip_provider.dart';
import '../../features/admin/domain/services/modogps_service.dart';
import '../../features/trips/domain/services/route_mission_service.dart';
import 'push_notification_service.dart';
import '../utils/app_logger.dart';

/// Evento de llegada detectada satelitalmente pendiente de confirmación por el chofer
class PendingArrivalEvent {
  final String tripId;
  final String tramoId;
  final String destino;
  final String? geocerca;
  final DateTime detectedAt;
  final double currentOdometer;

  const PendingArrivalEvent({
    required this.tripId,
    required this.tramoId,
    required this.destino,
    this.geocerca,
    required this.detectedAt,
    this.currentOdometer = 0.0,
  });
}

/// Notifier que mantiene en memoria si hay una confirmación de llegada pendiente
class PendingArrivalNotifier extends Notifier<PendingArrivalEvent?> {
  @override
  PendingArrivalEvent? build() => null;

  void setPendingArrival(PendingArrivalEvent event) {
    state = event;
  }

  void clear() {
    state = null;
  }
}

final pendingArrivalProvider = NotifierProvider<PendingArrivalNotifier, PendingArrivalEvent?>(() {
  return PendingArrivalNotifier();
});

/// Servicio de Navegación Silenciosa (Shadow Navigator)
/// Optimizado con buffers acotados (`PRF-018`), throttle ante inmovilidad y escritura offline-first (`PRF-025`).
class SilentNavigatorService {
  static const int maxAltitudeSamplesPerLeg = 200;
  static const int maxNotifiedLegsCache = 50;
  static const Duration telemetryThrottleInterval = Duration(seconds: 5);
  static const double telemetryMinDisplacementMeters = 25.0;
  static const Duration offlineWriteTimeout = Duration(seconds: 3);
  static const Distance _distance = Distance();

  final Ref _ref;
  final FirebaseFirestore _firestore;

  // Evita disparar múltiples notificaciones para el mismo tramo en una ventana de 25 minutos (acotado)
  final Map<String, DateTime> _notifiedLegs = {};

  // Buffer acotado de altitudes para cálculo de perfil topográfico en memoria
  final Map<String, List<double>> _altitudesBuffer = {};

  // Throttle de evaluación repetida cuando el camión está detenido
  String? _lastEvaluatedKey;
  LatLng? _lastEvaluatedPosition;
  String? _lastEvaluatedGeofence;
  DateTime? _lastEvaluatedAt;

  SilentNavigatorService(this._ref, {FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  /// Libera buffers en memoria al cerrar sesión o destruir el provider.
  void dispose() {
    _notifiedLegs.clear();
    _altitudesBuffer.clear();
    _lastEvaluatedKey = null;
    _lastEvaluatedPosition = null;
    _lastEvaluatedGeofence = null;
    _lastEvaluatedAt = null;
  }

  void _pruneCaches(DateTime now) {
    if (_notifiedLegs.length > maxNotifiedLegsCache) {
      _notifiedLegs.removeWhere((_, dt) => now.difference(dt).inHours >= 2);
      while (_notifiedLegs.length > maxNotifiedLegsCache) {
        _notifiedLegs.remove(_notifiedLegs.keys.first);
      }
    }
    if (_altitudesBuffer.length > 6) {
      final oldestKey = _altitudesBuffer.keys.first;
      _altitudesBuffer.remove(oldestKey);
    }
  }

  /// Evalúa la posición satelital del camión contra el tramo activo del viaje
  void processTelemetry({
    required TripModel activeTrip,
    required GpsUnit unit,
  }) {
    if (activeTrip.tramos == null || activeTrip.tramos!.isEmpty) return;

    final tramo = activeTrip.tramoActual;
    if (tramo == null || tramo['estado'] != 'en_ruta') return;

    final tramoId = tramo['id']?.toString() ?? 'tramo_1';
    final now = DateTime.now();
    final evalKey = '${activeTrip.id}:$tramoId';
    final currentGeocerca = unit.currentGeofence?.toUpperCase().trim();

    // Throttle: si no cambió el tramo ni la geocerca y el camión no se movió >= 25 m en < 5 s, omitir trabajo
    if (_lastEvaluatedKey == evalKey &&
        _lastEvaluatedGeofence == currentGeocerca &&
        _lastEvaluatedAt != null &&
        _lastEvaluatedPosition != null &&
        now.difference(_lastEvaluatedAt!) < telemetryThrottleInterval) {
      final movedM = _distance.as(LengthUnit.Meter, _lastEvaluatedPosition!, unit.position);
      if (movedM < telemetryMinDisplacementMeters) {
        return;
      }
    }
    _lastEvaluatedKey = evalKey;
    _lastEvaluatedGeofence = currentGeocerca;
    _lastEvaluatedPosition = unit.position;
    _lastEvaluatedAt = now;
    _pruneCaches(now);

    final targetDestino = tramo['destino']?.toString() ?? activeTrip.client;
    final targetGeocerca = tramo['geocercaDestino']?.toString() ??
        RouteMissionService.findGeofenceForClient(targetDestino) ??
        RouteMissionService.findGeofenceForDestination(targetDestino);

    // 1. Acumular altitud en buffer acotado (máx. 200 muestras por tramo)
    if (unit.altitude != null && unit.altitude! > 0) {
      final buf = _altitudesBuffer.putIfAbsent(tramoId, () => []);
      buf.add(unit.altitude!);
      if (buf.length > maxAltitudeSamplesPerLeg) {
        buf.removeAt(0);
      }
    }

    // 2. Comprobar si el camión ingresó a la geocerca de destino
    bool isInTargetGeocerca = false;

    if (currentGeocerca != null && targetGeocerca != null) {
      final cleanTarget = targetGeocerca.toUpperCase().trim();
      isInTargetGeocerca = currentGeocerca == cleanTarget ||
          currentGeocerca.contains(cleanTarget) ||
          cleanTarget.contains(currentGeocerca);
    }

    // Si aún no coincide por nombre exacto, verificar si el camión está en el catálogo de puertos
    if (!isInTargetGeocerca && targetGeocerca != null) {
      for (final dest in RouteMissionService.deliveryCatalog) {
        if (dest.geocercaModoGps.toUpperCase() == targetGeocerca.toUpperCase()) {
          final distM = _distance.as(
            LengthUnit.Meter,
            unit.position,
            dest.ubicacion,
          );
          if (distM <= 450.0) {
            isInTargetGeocerca = true;
            break;
          }
        }
      }
    }

    if (!isInTargetGeocerca) return;

    // 3. Verificar si ya fue notificado recientemente para no spamear
    final lastNotif = _notifiedLegs[tramoId];
    if (lastNotif != null && now.difference(lastNotif).inMinutes < 25) {
      return;
    }

    _notifiedLegs[tramoId] = now;

    // 4. Disparar Notificación Local (Push sonora con vibración estilo WhatsApp / Waze)
    PushNotificationService.showCustomNotification(
      id: tramoId.hashCode,
      title: '📍 ¡Llegaste a $targetDestino!',
      body: 'Camión detenido en geocerca. Toca aquí para confirmar tu llegada.',
    );

    // 5. Publicar evento en el Notifier para que la pantalla del chofer muestre el banner interactivo
    _ref.read(pendingArrivalProvider.notifier).setPendingArrival(
          PendingArrivalEvent(
            tripId: activeTrip.id,
            tramoId: tramoId,
            destino: targetDestino,
            geocerca: targetGeocerca,
            detectedAt: now,
            currentOdometer: unit.hardwareMileageKm ?? 0.0,
          ),
        );

    AppLogger.d('[SilentNavigator] Llegada detectada a tramo activo.');
  }

  /// Confirma la llegada al destino del tramo y avanza al siguiente tramo de la misión.
  /// Usa patrón offline-first (timeout corto 3 s sin colgar la UI si no hay señal).
  Future<void> confirmLegArrival({
    required TripModel trip,
    required String tramoId,
  }) async {
    if (trip.tramos == null || trip.tramos!.isEmpty) return;

    final nowStr = DateTime.now().toIso8601String();
    final updatedTramos = List<Map<String, dynamic>>.from(trip.tramos!);
    final currentIdx = updatedTramos.indexWhere((t) => t['id'] == tramoId);
    if (currentIdx < 0) return;

    // Calcular perfil topográfico acumulado en este tramo
    final altitudes = _altitudesBuffer[tramoId] ?? [];
    final elevation = RouteMissionService.computeElevationProfile(altitudes);

    // Marcar tramo actual como COMPLETADO
    final currentLeg = Map<String, dynamic>.from(updatedTramos[currentIdx]);
    currentLeg['estado'] = 'completado';
    currentLeg['horaFin'] = nowStr;
    currentLeg['desnivelPositivoM'] = elevation['ascentMeters'];
    currentLeg['desnivelNegativoM'] = elevation['descentMeters'];
    updatedTramos[currentIdx] = currentLeg;

    // Determinar siguiente hito operativo canónico (TripMilestone)
    TripMilestone nextMilestone = TripMilestone.fromRaw(trip.hitoActual);
    String? nextDestName;

    // Si hay un siguiente tramo en la misión, pasarlo a EN RUTA
    if (currentIdx + 1 < updatedTramos.length) {
      final nextLeg = Map<String, dynamic>.from(updatedTramos[currentIdx + 1]);
      nextLeg['estado'] = 'en_ruta';
      nextLeg['horaInicio'] = nowStr;
      updatedTramos[currentIdx + 1] = nextLeg;
      nextDestName = nextLeg['destino']?.toString();

      if (currentLeg['tipo'] == 'posicionamiento_vacio') {
        nextMilestone = TripMilestone.enFaenaCarga;
      } else {
        nextMilestone = TripMilestone.enRutaDestino;
      }
    } else {
      // Era el último tramo de la misión
      nextMilestone = TripMilestone.enDestinoDescarga;
    }

    final canonicalHito = nextMilestone.persistedValue;

    // Registrar hito en el historial del viaje
    final hitos = List<Map<String, dynamic>>.from(trip.hitos ?? []);
    hitos.add({
      'nombre': canonicalHito,
      'hito': canonicalHito,
      if (nextDestName != null && nextDestName.trim().isNotEmpty) 'destino': nextDestName.trim(),
      'timestamp': nowStr,
      'origen': 'navegador_silencioso_confirmado',
      'tramoId': tramoId,
    });

    // Actualizar en Firestore con patrón offline-first (sin bloquear en zonas sin señal)
    final updateFuture = _firestore.collection('viajes').doc(trip.id).update({
      'tramos': updatedTramos,
      'hitoActual': canonicalHito,
      'hitos': hitos,
    });
    final completer = Completer<void>();
    final timer = Timer(offlineWriteTimeout, () {
      if (!completer.isCompleted) {
        completer.complete();
      }
    });
    unawaited(
      updateFuture.then((_) {
        timer.cancel();
        if (!completer.isCompleted) completer.complete();
      }).catchError((Object err, StackTrace st) {
        timer.cancel();
        if (!completer.isCompleted) {
          if (err is FirebaseException &&
              (err.code == 'unavailable' || err.code == 'deadline-exceeded')) {
            completer.complete();
          } else {
            completer.completeError(err, st);
          }
        } else {
          AppLogger.e('[SilentNavigator] Error diferido al sincronizar llegada', err);
        }
      }),
    );
    await completer.future;

    // Limpiar evento pendiente
    _ref.read(pendingArrivalProvider.notifier).clear();
    _altitudesBuffer.remove(tramoId);
  }
}

/// Provider que mantiene la instancia del navegador silencioso y libera buffers al destruirse.
final silentNavigatorServiceProvider = Provider<SilentNavigatorService>((ref) {
  final service = SilentNavigatorService(ref);
  ref.onDispose(service.dispose);
  return service;
});

/// Listener reactivo que monitorea en background la telemetría del camión respecto al viaje activo.
/// Solo se suscribe a `singleVehicleGpsProvider` cuando hay viaje `'En Ruta'` y patente válida.
final silentNavigatorObserverProvider = Provider.autoDispose.family<void, String>((ref, plate) {
  if (plate.trim().isEmpty) return;
  final activeTrip = ref.watch(
    currentShiftTripsProvider.select(
      (async) => async.value?.where((t) => t.status == 'En Ruta').firstOrNull,
    ),
  );
  if (activeTrip == null) return;

  ref.listen<AsyncValue<GpsUnit?>>(
    singleVehicleGpsProvider(plate),
    (previous, next) {
      final unit = next.value;
      if (unit != null) {
        ref.read(silentNavigatorServiceProvider).processTelemetry(
              activeTrip: activeTrip,
              unit: unit,
            );
      }
    },
  );
});
