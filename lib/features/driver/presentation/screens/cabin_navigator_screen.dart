import 'dart:async';
import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart' as ll;
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../../../../core/services/location_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/road_infrastructure_detector.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../trips/data/repositories/trip_repository.dart';
import '../../../trips/domain/models/trip_milestone.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/presentation/providers/trip_provider.dart';
import '../../domain/services/cabin_routing_service.dart';
import '../../domain/services/cabin_voice_service.dart';
import '../../domain/services/route_intelligence_service.dart';

/// Hito/parada dentro del recorrido en cabina.
class CabinWaypoint {
  final String name;
  final ll.LatLng position;
  final bool completed;

  const CabinWaypoint({
    required this.name,
    this.position = const ll.LatLng(0, 0),
    this.completed = false,
  });

  CabinWaypoint copyWith({bool? completed}) => CabinWaypoint(
        name: name,
        position: position,
        completed: completed ?? this.completed,
      );
}

/// Pantalla de Navegador GPS Integrado en Cabina con MapLibre 2D/3D.
class CabinNavigatorScreen extends ConsumerStatefulWidget {
  final String tripId;
  final String idEmpresa;
  final String vehicleId;
  final String originName;
  final String clientName;
  final String destinationName;
  final List<CabinWaypoint> waypoints;
  final List<ll.LatLng>? activeRoutePoints;
  final List<ll.LatLng>? futureRoutePoints;
  final String initialStatusLabel;
  final Future<void> Function()? onAdvanceMilestone;
  final VoidCallback? onOpenDetails;

  const CabinNavigatorScreen({
    super.key,
    required this.tripId,
    this.idEmpresa = '',
    this.vehicleId = '',
    required this.originName,
    this.clientName = '',
    required this.destinationName,
    required this.waypoints,
    this.activeRoutePoints,
    this.futureRoutePoints,
    this.initialStatusLabel = 'En Tránsito',
    this.onAdvanceMilestone,
    this.onOpenDetails,
  });

  @override
  ConsumerState<CabinNavigatorScreen> createState() => _CabinNavigatorScreenState();
}

class _CabinNavigatorScreenState extends ConsumerState<CabinNavigatorScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const String _darkStyleUrl = 'https://tiles.openfreemap.org/styles/dark';
  static final Map<String, DateTime> _lastOffRouteRecalcByVehicle = {};
  static const Duration _puckCameraThrottle = Duration(milliseconds: 65);
  static const Duration _offRouteEvalThrottle = Duration(seconds: 3);

  MapLibreMapController? _mapController;
  final TextEditingController _altSearchController = TextEditingController();
  final CabinRoutingService _routingService = CabinRoutingService();
  final CabinVoiceService _voiceService = CabinVoiceService();
  final RouteIntelligenceService _intelligenceService = RouteIntelligenceService();

  StreamSubscription<({double latitude, double longitude, double heading, double speed})>? _posSub;
  Timer? _directFallbackTimer;
  bool _isAppPaused = false;
  DateTime? _lastPuckCameraUpdateAt;
  DateTime? _lastOffRouteEvalAt;
  bool _isRedrawingLayers = false;
  bool _pendingRedraw = false;
  bool _isRouteFromOfflineCache = false;

  ll.LatLng _rawTruckPosition = const ll.LatLng(-36.82699, -73.04977);
  ll.LatLng _displayTruckPosition = const ll.LatLng(-36.82699, -73.04977);
  double _displayTruckHeading = 0.0;
  ll.LatLng get _truckPosition => _rawTruckPosition;

  late final AnimationController _puckAnimController;
  ll.LatLng _animStartPos = const ll.LatLng(-36.82699, -73.04977);
  ll.LatLng _animEndPos = const ll.LatLng(-36.82699, -73.04977);
  double _animStartHeading = 0.0;
  double _animEndHeading = 0.0;

  final double _truckAccuracy = 10.0;
  bool _hasInitialGpsFix = false;
  bool _followTruck = true;
  // PRF-005: modo 2D liviano por defecto (tilt: 0) para ahorrar ~60% en tiles 4G y GPU; alternable a 3D.
  bool _is3DMode = false;
  bool _isMuted = false;
  bool _isLoadingRoute = false;
  bool _isGeocodingStops = false;
  String _geocodingStatus = '';
  bool _styleLoaded = false;
  int _currentWaypointIndex = 0;
  int _activeStopIndex = 0;

  late List<CabinWaypoint> _waypoints;
  List<CabinWaypoint> _clientStops = [];
  CabinWaypoint? _destinationStop;
  List<ResolvedStopGeofence> _clientGeofences = [];
  ResolvedStopGeofence? _destinationGeofence;
  List<ll.LatLng> _activeRoutePoints = [];
  List<ll.LatLng> _futureRoutePoints = [];
  List<List<ll.LatLng>> _futureRouteSegments = [];
  final Map<String, List<ll.LatLng>> _futureLegRouteCache = {};
  int _routeRequestId = 0;
  List<RouteIncidentMarker> _activeIncidents = [];

  bool _isInsideClientGeofence = false;
  DateTime? _clientEntryCandidateAt;
  DateTime? _clientExitCandidateAt;
  DateTime? _destEntryCandidateAt;
  bool _isAdvancingMilestone = false;
  bool _isConfirmingLiveChange = false;
  bool _handledTripRevocation = false;

  String _maneuverText = 'Calculando ruta...';
  String _routeSummaryText = '';
  bool _isOfficialRoute = false;
  bool _showDirectFallbackBanner = false;
  DateTime? _offRouteSince;
  String? _lastSyncedHito;
  TripModel? _streamTrip;
  late String _liveClientName;
  late String _liveDestinationName;
  late List<CabinWaypoint> _liveSourceWaypoints;
  String? _lastRouteSignature;

  String get _effectiveEmpresaId {
    if (widget.idEmpresa.isNotEmpty) return widget.idEmpresa;
    return ref.read(currentUserProfileProvider).value?.idEmpresa ?? '';
  }

  String get _vehicleCooldownKey =>
      widget.vehicleId.isNotEmpty ? widget.vehicleId : widget.tripId;

  /// Mantiene la pantalla encendida exclusivamente mientras la cabina está en primer plano
  /// (`PRF-002` / `B09A`), reemplazando el antiguo WakeLock permanente de CPU.
  void _setScreenWakelock(bool enable) {
    unawaited(
      (enable ? WakelockPlus.enable() : WakelockPlus.disable()).catchError((_) {}),
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _puckAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
    )..addListener(_onPuckAnimTick);
    _liveClientName = widget.clientName;
    _liveDestinationName = widget.destinationName;
    _liveSourceWaypoints = List<CabinWaypoint>.from(widget.waypoints);
    _waypoints = List<CabinWaypoint>.from(widget.waypoints);
    _activeRoutePoints = List<ll.LatLng>.from(widget.activeRoutePoints ?? const []);
    _futureRoutePoints = List<ll.LatLng>.from(widget.futureRoutePoints ?? const []);
    if (_futureRoutePoints.length > 2) {
      _futureRouteSegments = [List<ll.LatLng>.from(_futureRoutePoints)];
    }
    _lastSyncedHito = CabinMissionSegments.normalizeHitoLabel(widget.initialStatusLabel);
    if (TripMilestone.fromRaw(widget.initialStatusLabel).isInFaena) {
      _isInsideClientGeofence = true;
    }
    LocationService.setCabinForeground(true);
    _setScreenWakelock(true);
    final initialTrip = widget.tripId.trim().isEmpty
        ? null
        : ref.read(activeTripProvider(widget.tripId));
    if (initialTrip != null) {
      _applyTripSync(initialTrip, fromInit: true);
    }
    _initLocationAndRoute();
  }

  /// Sincroniza ruta, paradas e hito del viaje activo a partir de `activeTripsProvider`
  /// sin abrir un listener extra sobre `viajes/{tripId}` (`PRF-012`).
  void _applyTripSync(TripModel trip, {bool fromInit = false}) {
    final resolvedDest = CabinMissionSegments.resolveFinalDestination(
      destination: trip.destination,
      puntoDescarga: trip.puntoDescarga,
    );
    final newSig = CabinMissionSegments.routeSignatureFromTrip(trip);
    final newWaypoints = (trip.paradasIntermedias ?? const <String>[])
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .map((s) => CabinWaypoint(name: s))
        .toList();

    final isFirstSync = _lastRouteSignature == null;
    final routeChanged = !isFirstSync && newSig != _lastRouteSignature;
    final hitoChanged = trip.hitoActual != null &&
        trip.hitoActual!.trim().isNotEmpty &&
        trip.hitoActual != _lastSyncedHito;

    _streamTrip = trip;
    _lastRouteSignature = newSig;

    if (fromInit) {
      _liveClientName = trip.client;
      _liveDestinationName = resolvedDest.isNotEmpty ? resolvedDest : widget.destinationName;
      if (newWaypoints.isNotEmpty) {
        _liveSourceWaypoints = newWaypoints;
      }
      if (trip.hitoActual != null && trip.hitoActual!.trim().isNotEmpty) {
        _lastSyncedHito = trip.hitoActual;
      }
      return;
    }

    if (!mounted) return;

    if (isFirstSync) {
      setState(() {
        _liveClientName = trip.client;
        _liveDestinationName = resolvedDest.isNotEmpty ? resolvedDest : widget.destinationName;
        if (newWaypoints.isNotEmpty) {
          _liveSourceWaypoints = newWaypoints;
        }
        if (trip.hitoActual != null && trip.hitoActual!.trim().isNotEmpty) {
          _lastSyncedHito = trip.hitoActual;
        }
      });
      return;
    }

    if (routeChanged) {
      setState(() {
        _liveClientName = trip.client;
        _liveDestinationName = resolvedDest;
        _liveSourceWaypoints = newWaypoints;
        _futureLegRouteCache.clear();
        _activeRoutePoints = [];
        _futureRoutePoints = [];
        _futureRouteSegments = [];
        _clientStops = [];
        _destinationStop = null;
        _clientGeofences = [];
        _destinationGeofence = null;
        _activeStopIndex = 0;
        if (trip.hitoActual != null && trip.hitoActual!.trim().isNotEmpty) {
          _lastSyncedHito = trip.hitoActual;
        }
      });
      unawaited(_autoBuildTripRoute(hitoOverride: trip.hitoActual));
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Ruta actualizada desde Despacho Central'),
          backgroundColor: Color(0xFF1E3A8A),
          duration: Duration(seconds: 3),
        ),
      );
    } else if (hitoChanged) {
      setState(() {
        _lastSyncedHito = trip.hitoActual;
      });
      unawaited(_autoBuildTripRoute(hitoOverride: trip.hitoActual));
    }
  }

  /// Detiene la guía activa, informa al conductor con un diálogo claro y sale de Cabina
  /// de forma segura ante anulación o reasignación/relevo en ruta (`ARQ-001`).
  Future<void> _handleTripRevocation({
    required bool cancelled,
    String? motivo,
  }) async {
    if (_handledTripRevocation || !mounted) return;
    _handledTripRevocation = true;

    await _posSub?.cancel();
    _directFallbackTimer?.cancel();
    await _voiceService.stop();
    unawaited(LocationService.setCabinForeground(false));
    _setScreenWakelock(false);
    if (!mounted) return;

    final cleanMotivo = (motivo ?? '').trim();
    final title = cancelled ? 'Servicio Anulado' : 'Servicio Reasignado / Relevado';
    final body = cancelled
        ? (cleanMotivo.isNotEmpty
            ? 'Este servicio fue anulado desde Despacho Central.\n\nMotivo: $cleanMotivo'
            : 'Este servicio fue anulado desde Despacho Central. La guía en cabina se ha detenido.')
        : 'Este servicio fue reasignado o relevado a otro conductor desde Despacho Central. La guía en cabina se ha detenido.';

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        final colors = ctx.heirlogColors;
        return AlertDialog(
          backgroundColor: colors.cardBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: colors.border),
          ),
          title: Row(
            children: [
              Icon(
                cancelled ? Icons.cancel_rounded : Icons.swap_horiz_rounded,
                color: cancelled ? colors.danger : colors.warning,
                size: 24,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          content: Text(
            body,
            style: TextStyle(color: colors.textSecondary, fontSize: 13.5, height: 1.4),
          ),
          actions: [
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: cancelled ? colors.danger : colors.accent,
                foregroundColor: cancelled ? Colors.white : colors.onAccent,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Entendido', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    );

    if (mounted) {
      await Navigator.of(context).maybePop();
    }
  }

  /// Verificación puntual (1 sola lectura) cuando el viaje desaparece de `activeTripsProvider`
  /// para distinguir entre cierre normal, anulación o relevo/reasignación (`ARQ-001`).
  Future<void> _verifyRevocationOnDisappear() async {
    if (_handledTripRevocation || !mounted || widget.tripId.trim().isEmpty) return;
    final currentUid = ref.read(currentUserProfileProvider).value?.uid ?? '';
    try {
      final snap = await FirebaseFirestore.instance
          .collection('viajes')
          .doc(widget.tripId)
          .get();
      if (!mounted || _handledTripRevocation) return;
      if (!snap.exists || snap.data() == null) {
        await _handleTripRevocation(cancelled: true);
        return;
      }
      final data = snap.data()!;
      final status = (data['status'] ?? '').toString();
      final driverId = (data['idChofer'] ?? '').toString();
      final motivo = data['motivoCancelacion']?.toString();

      if (status == 'Cancelado') {
        await _handleTripRevocation(cancelled: true, motivo: motivo);
      } else if (currentUid.isNotEmpty && driverId != currentUid) {
        await _handleTripRevocation(cancelled: false);
      }
    } catch (_) {
      // Si las rules rechazan la lectura tras una reasignación legacy sin participantesUids,
      // asumimos reasignación y detenemos la guía de forma segura.
      if (mounted && !_handledTripRevocation) {
        await _handleTripRevocation(cancelled: false);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (_handledTripRevocation) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      if (!_isAppPaused) {
        _isAppPaused = true;
        _puckAnimController.stop();
        _posSub?.pause();
        _directFallbackTimer?.cancel();
        _directFallbackTimer = null;
        LocationService.setCabinForeground(false);
        _setScreenWakelock(false);
      }
    } else if (state == AppLifecycleState.resumed) {
      if (_isAppPaused) {
        _isAppPaused = false;
        LocationService.setCabinForeground(true);
        _setScreenWakelock(true);
        if (_posSub != null) {
          _posSub!.resume();
        } else {
          unawaited(_startGpsStream());
        }
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _puckAnimController.removeListener(_onPuckAnimTick);
    _puckAnimController.dispose();
    _posSub?.cancel();
    _posSub = null;
    _directFallbackTimer?.cancel();
    _directFallbackTimer = null;
    LocationService.setCabinForeground(false);
    _setScreenWakelock(false);
    _altSearchController.dispose();
    _voiceService.stop();
    super.dispose();
  }

  LatLng _toMl(ll.LatLng p) => LatLng(p.latitude, p.longitude);

  Future<void> _initLocationAndRoute() async {
    await _startGpsStream();
    unawaited(_loadActiveIncidents());
    if (_hasInitialGpsFix && _activeRoutePoints.isEmpty) {
      await _autoBuildTripRoute();
    }
  }

  Future<void> _loadActiveIncidents() async {
    final incidents = await _routingService.fetchActiveIncidents();
    if (!mounted) return;
    setState(() => _activeIncidents = incidents);
    unawaited(_redrawMapLayers());
  }

  Future<void> _startGpsStream() async {
    try {
      final quickPos = await LocationService.getQuickPosition();
      if (quickPos != null && _isValidCoord(quickPos) && mounted) {
        setState(() {
          _rawTruckPosition = quickPos;
          _displayTruckPosition = quickPos;
          _animStartPos = quickPos;
          _animEndPos = quickPos;
          _hasInitialGpsFix = true;
        });
        if (_followTruck) _moveCameraToTruck();
      }
      await _posSub?.cancel();
      _posSub = LocationService.watchUnifiedPositions().listen((pos) {
        if (!mounted) return;
        final newPos = ll.LatLng(pos.latitude, pos.longitude);
        if (!_hasInitialGpsFix && _isValidCoord(newPos)) {
          _hasInitialGpsFix = true;
          _onPositionUpdate(newPos, pos.heading, pos.speed);
          if (_activeRoutePoints.isEmpty) {
            unawaited(_autoBuildTripRoute());
          }
          return;
        }
        _onPositionUpdate(newPos, pos.heading, pos.speed);
      });
    } catch (_) {}
  }

  void _onPuckAnimTick() {
    if (!mounted || _isAppPaused) return;
    final now = DateTime.now();
    if (_puckAnimController.value < 1.0 &&
        _lastPuckCameraUpdateAt != null &&
        now.difference(_lastPuckCameraUpdateAt!) < _puckCameraThrottle) {
      return;
    }
    _lastPuckCameraUpdateAt = now;

    final t = Curves.easeOutCubic.transform(_puckAnimController.value);
    final lat = _animStartPos.latitude + (_animEndPos.latitude - _animStartPos.latitude) * t;
    final lng = _animStartPos.longitude + (_animEndPos.longitude - _animStartPos.longitude) * t;
    final deltaHeading = ((_animEndHeading - _animStartHeading + 540.0) % 360.0) - 180.0;
    final nextHeading = (_animStartHeading + deltaHeading * t + 360.0) % 360.0;

    setState(() {
      _displayTruckPosition = ll.LatLng(lat, lng);
      _displayTruckHeading = nextHeading;
    });
    if (_followTruck) {
      _mapController?.moveCamera(
        CameraUpdate.newCameraPosition(
          CameraPosition(
            target: _toMl(_displayTruckPosition),
            zoom: _is3DMode ? 15.2 : 14.5,
            tilt: _is3DMode ? 52.0 : 0.0,
            bearing: _is3DMode ? _displayTruckHeading : 0.0,
          ),
        ),
      );
    }
  }

  ll.LatLng _snapToActiveRoute(ll.LatLng rawPos) {
    if (_activeRoutePoints.length < 2) return rawPos;
    ll.LatLng bestPoint = rawPos;
    double minDist = double.infinity;

    for (int i = 0; i < _activeRoutePoints.length - 1; i++) {
      final a = _activeRoutePoints[i];
      final b = _activeRoutePoints[i + 1];
      final dx = b.longitude - a.longitude;
      final dy = b.latitude - a.latitude;
      final lenSq = dx * dx + dy * dy;
      final double t = lenSq > 0
          ? (((rawPos.longitude - a.longitude) * dx + (rawPos.latitude - a.latitude) * dy) / lenSq)
              .clamp(0.0, 1.0)
          : 0.0;
      final proj = ll.LatLng(a.latitude + dy * t, a.longitude + dx * t);
      final d = Geolocator.distanceBetween(
        rawPos.latitude,
        rawPos.longitude,
        proj.latitude,
        proj.longitude,
      );
      if (d < minDist) {
        minDist = d;
        bestPoint = proj;
      }
    }
    return minDist <= 22.0 ? bestPoint : rawPos;
  }

  void _onPositionUpdate(ll.LatLng newPos, double heading, double speed) {
    if (_isAppPaused) return;

    final displacement = _isValidCoord(_rawTruckPosition)
        ? Geolocator.distanceBetween(
            _rawTruckPosition.latitude,
            _rawTruckPosition.longitude,
            newPos.latitude,
            newPos.longitude,
          )
        : 999.0;

    _rawTruckPosition = newPos;
    final now = DateTime.now();
    if (speed >= 1.5 &&
        (_lastOffRouteEvalAt == null ||
            now.difference(_lastOffRouteEvalAt!) >= _offRouteEvalThrottle)) {
      _lastOffRouteEvalAt = now;
      _evaluateOffRouteDeviation(newPos);
    }
    _evaluateAutoMilestoneTransition(newPos);

    if (speed < 1.2 && displacement < 3.0) {
      return;
    }

    final targetDisplayPos = _snapToActiveRoute(newPos);
    final targetHeading =
        (speed > 1.5 && !heading.isNaN && heading >= 0) ? heading : _displayTruckHeading;

    _animStartPos = _displayTruckPosition;
    _animEndPos = targetDisplayPos;
    _animStartHeading = _displayTruckHeading;
    _animEndHeading = targetHeading;
    _puckAnimController.forward(from: 0.0);
  }

  Future<void> _triggerAutoMilestoneAdvance() async {
    if (_isAdvancingMilestone || !mounted) return;
    final liveTrip = ref.read(activeTripProvider(widget.tripId)) ?? _streamTrip;
    if (liveTrip?.requiereConfirmacionCambio == true) return;
    _isAdvancingMilestone = true;
    try {
      await widget.onAdvanceMilestone?.call();
      if (!mounted) return;
      final updatedHito = ref.read(activeTripProvider(widget.tripId))?.hitoActual;
      if (updatedHito != null) {
        _lastSyncedHito = updatedHito;
      }
      await _autoBuildTripRoute(hitoOverride: updatedHito);
    } finally {
      _isAdvancingMilestone = false;
    }
  }

  void _evaluateAutoMilestoneTransition(ll.LatLng newPos) {
    if (!(_truckAccuracy > 0 && _truckAccuracy < 35.0) || _isAdvancingMilestone) {
      return;
    }

    final currentHito = ref.read(activeTripProvider(widget.tripId))?.hitoActual ??
        _lastSyncedHito ??
        widget.initialStatusLabel;
    final currentMilestone = TripMilestone.fromRaw(currentHito);
    final isT2 = _hasClientStop && currentMilestone.isInTramoT2;
    final now = DateTime.now();

    if (!isT2 && _clientGeofences.isNotEmpty) {
      final activeIdx = _activeStopIndex.clamp(0, _clientGeofences.length - 1);
      final activeClientGeo = _clientGeofences[activeIdx];
      final insideClient = activeClientGeo.geofence.contains(newPos);

      // Regla A: Entrada al Cliente (10s continuos dentro de geocerca -> En Faena)
      if (!_isInsideClientGeofence) {
        if (insideClient) {
          _clientEntryCandidateAt ??= now;
          if (now.difference(_clientEntryCandidateAt!) >= const Duration(seconds: 10)) {
            _isInsideClientGeofence = true;
            _clientEntryCandidateAt = null;
            if (!currentMilestone.isInFaena) {
              unawaited(_triggerAutoMilestoneAdvance());
            }
          }
        } else {
          _clientEntryCandidateAt = null;
        }
        return;
      }

      // Regla B: Salida del Cliente (> 500m fuera durante 8s continuos -> Siguiente Cliente o T2)
      if (_isInsideClientGeofence || currentMilestone.isInFaena) {
        final distToClientCenter = Geolocator.distanceBetween(
          newPos.latitude,
          newPos.longitude,
          activeClientGeo.center.latitude,
          activeClientGeo.center.longitude,
        );
        if (!insideClient && distToClientCenter > 500.0) {
          _clientExitCandidateAt ??= now;
          if (now.difference(_clientExitCandidateAt!) >= const Duration(seconds: 8)) {
            _isInsideClientGeofence = false;
            _clientExitCandidateAt = null;
            if (_activeStopIndex < _clientStops.length - 1) {
              setState(() {
                _clientStops[_activeStopIndex] =
                    _clientStops[_activeStopIndex].copyWith(completed: true);
                _activeStopIndex++;
                _waypoints = [..._clientStops, ?_destinationStop];
                _currentWaypointIndex = _activeStopIndex;
              });
              unawaited(_recalculateRouteToCurrentWaypoint());
            } else {
              unawaited(_triggerAutoMilestoneAdvance());
            }
          }
        } else {
          _clientExitCandidateAt = null;
        }
      }
      return;
    }

    // Regla C: Llegada a Destino Final en T2 (10s continuos dentro de geocerca -> En Destino)
    if (isT2 &&
        !currentMilestone.shouldHighlightFinish &&
        currentMilestone != TripMilestone.finalizado &&
        _destinationGeofence != null) {
      if (_destinationGeofence!.geofence.contains(newPos)) {
        _destEntryCandidateAt ??= now;
        if (now.difference(_destEntryCandidateAt!) >= const Duration(seconds: 10)) {
          _destEntryCandidateAt = null;
          unawaited(_triggerAutoMilestoneAdvance());
        }
      } else {
        _destEntryCandidateAt = null;
      }
    }
  }

  void _evaluateOffRouteDeviation(ll.LatLng truckPos) {
    if (_activeRoutePoints.length < 2 || _isLoadingRoute || _waypoints.isEmpty) {
      _offRouteSince = null;
      return;
    }

    final distMeters = RoadInfrastructureDetector.calculateMinDistanceToPolylineMeters(
      truckPos,
      _activeRoutePoints,
    );

    if (distMeters > 100.0) {
      final now = DateTime.now();
      _offRouteSince ??= now;
      if (now.difference(_offRouteSince!) > const Duration(seconds: 10)) {
        final lastRecalc = _lastOffRouteRecalcByVehicle[_vehicleCooldownKey];
        if (lastRecalc == null || now.difference(lastRecalc) >= const Duration(seconds: 30)) {
          _lastOffRouteRecalcByVehicle[_vehicleCooldownKey] = now;
          _offRouteSince = null;
          _recalculateRouteToCurrentWaypoint(isOffRouteRecalc: true);
        }
      }
    } else {
      _offRouteSince = null;
    }
  }

  void _updateDirectFallbackTracking(bool isDirectFallback) {
    if (!isDirectFallback) {
      _directFallbackTimer?.cancel();
      _directFallbackTimer = null;
      if (_showDirectFallbackBanner && mounted) {
        setState(() => _showDirectFallbackBanner = false);
      }
      return;
    }

    _directFallbackTimer ??= Timer(const Duration(seconds: 15), () {
      if (mounted) {
        setState(() => _showDirectFallbackBanner = true);
      }
    });
  }

  void _moveCameraToTruck() {
    _mapController?.animateCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(
          target: _toMl(_displayTruckPosition),
          zoom: _is3DMode ? 15.2 : 14.5,
          tilt: _is3DMode ? 52.0 : 0.0,
          bearing: _is3DMode ? _displayTruckHeading : 0.0,
        ),
      ),
    );
  }

  void _toggle2D3D() {
    setState(() => _is3DMode = !_is3DMode);
    _moveCameraToTruck();
  }

  Future<void> _openExternalGoogleMaps() async {
    ll.LatLng? targetPos;
    if (_waypoints.isNotEmpty && _currentWaypointIndex < _waypoints.length) {
      targetPos = _waypoints[_currentWaypointIndex].position;
    } else if (_activeRoutePoints.isNotEmpty) {
      targetPos = _activeRoutePoints.last;
    } else {
      final fallbackName = _liveDestinationName.trim().isNotEmpty
          ? _liveDestinationName.trim()
          : _liveClientName.trim();
      if (fallbackName.isNotEmpty) {
        setState(() {
          _isGeocodingStops = true;
          _geocodingStatus = 'Resolviendo destino "$fallbackName"...';
        });
        targetPos = await _routingService.geocodePlace(
          fallbackName,
          idEmpresa: _effectiveEmpresaId,
        );
        if (mounted) {
          setState(() {
            _isGeocodingStops = false;
            _geocodingStatus = '';
          });
        }
      }
    }
    if (targetPos == null || (targetPos.latitude == 0 && targetPos.longitude == 0)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No se encontraron coordenadas para el destino activo'),
          ),
        );
      }
      return;
    }
    final uri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1&destination=${targetPos.latitude},${targetPos.longitude}&travelmode=driving',
    );
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _redrawMapLayers() async {
    final ctrl = _mapController;
    if (ctrl == null || !_styleLoaded || _isAppPaused) return;
    if (_isRedrawingLayers) {
      _pendingRedraw = true;
      return;
    }
    _isRedrawingLayers = true;
    try {
      await ctrl.clearLines();
      await ctrl.clearCircles();

      // Tramos futuros por red vial real (Cian, strokeWidth: 4.5)
      for (final segPts in _futureRouteSegments) {
        if (segPts.length >= 2) {
          final pts = segPts.map(_toMl).toList();
          await ctrl.addLine(LineOptions(
            geometry: pts,
            lineColor: '#00E5FF',
            lineWidth: 4.5,
            lineOpacity: 0.70,
          ));
        }
      }

      // Conector corto entre posición actual y el inicio de la ruta naranja (< 100 m)
      if (_activeRoutePoints.isNotEmpty && _isValidCoord(_truckPosition)) {
        final firstPt = _activeRoutePoints.first;
        final gapMeters = Geolocator.distanceBetween(
          _truckPosition.latitude,
          _truckPosition.longitude,
          firstPt.latitude,
          firstPt.longitude,
        );
        if (gapMeters > 1.0 && gapMeters < 100.0) {
          await ctrl.addLine(LineOptions(
            geometry: [_toMl(_truckPosition), _toMl(firstPt)],
            lineColor: '#FFB74D',
            lineWidth: 3.5,
            lineOpacity: 0.75,
          ));
        }
      }

      // T1 / Activo: Tramo Activo (Naranja brillante, strokeWidth: 6)
      if (_activeRoutePoints.length >= 2) {
        final pts = _activeRoutePoints.map(_toMl).toList();
        await ctrl.addLine(LineOptions(
          geometry: pts,
          lineColor: '#FF9800',
          lineWidth: 6.0,
          lineOpacity: 1.0,
        ));
      }

      // Marcadores de hitos
      for (int i = 0; i < _waypoints.length; i++) {
        await ctrl.addCircle(CircleOptions(
          geometry: _toMl(_waypoints[i].position),
          circleRadius: 8,
          circleColor: i == _currentWaypointIndex ? '#FF9800' : '#EF4444',
          circleStrokeColor: '#FFFFFF',
          circleStrokeWidth: 2,
        ));
      }

      // Marcadores de incidencias globales
      for (final inc in _activeIncidents) {
        await ctrl.addCircle(CircleOptions(
          geometry: _toMl(inc.position),
          circleRadius: 9,
          circleColor: '#F97316',
          circleStrokeColor: '#FEF08A',
          circleStrokeWidth: 2.5,
        ));
      }
    } finally {
      _isRedrawingLayers = false;
      if (_pendingRedraw && mounted && !_isAppPaused) {
        _pendingRedraw = false;
        unawaited(_redrawMapLayers());
      }
    }
  }

  bool _isValidCoord(ll.LatLng p) =>
      p.latitude != 0 && p.longitude != 0 && !p.latitude.isNaN && !p.longitude.isNaN;

  /// Punto de carga inicial: usa exclusivamente `_liveClientName` (fuente única).
  /// `originName` es solo documental y JAMÁS debe agregarse como parada o waypoint.
  String get _loadingStopName {
    final stops = CabinMissionSegments.buildOrderedClientStops(
      client: _liveClientName,
      finalDestination: _liveDestinationName,
      paradasIntermedias: _liveSourceWaypoints.map((w) => w.name).toList(),
    );
    return stops.isNotEmpty ? stops.first : '';
  }

  bool get _hasClientStop => _clientStops.isNotEmpty || _loadingStopName.isNotEmpty;

  List<String> _buildOrderedClientNames() {
    final rawStops = CabinMissionSegments.buildOrderedClientStops(
      client: _liveClientName,
      finalDestination: _liveDestinationName,
      paradasIntermedias: _liveSourceWaypoints.map((w) => w.name).toList(),
    );
    return rawStops.where((s) {
      final upper = CabinRoutingService.normalizePlaceQuery(s).toUpperCase();
      return upper != 'RETIRO ANTICIPADO' &&
          upper != 'MANTENIMIENTO' &&
          upper != 'MOVIMIENTO INTERNO';
    }).toList();
  }

  Future<ll.LatLng?> _resolveStopCoord(
    String stopName, {
    List<CabinWaypoint> presetWaypoints = const [],
    bool skipGeofenceLookup = false,
  }) async {
    final cleanTarget = CabinRoutingService.normalizePlaceQuery(stopName).toUpperCase();
    for (final wp in presetWaypoints) {
      if (CabinRoutingService.normalizePlaceQuery(wp.name).toUpperCase() == cleanTarget &&
          _isValidCoord(wp.position)) {
        return wp.position;
      }
    }
    return _routingService.geocodePlace(
      stopName,
      idEmpresa: _effectiveEmpresaId,
      currentPosition: _isValidCoord(_truckPosition) ? _truckPosition : null,
      skipGeofenceLookup: skipGeofenceLookup,
    );
  }

  /// Resuelve cola de clientes y destino final tomando SIEMPRE el GPS actual del teléfono como Nodo 0.
  /// `originName` es solo informativo en el HUD y jamás se geocodifica como origen de ruta.
  Future<void> _autoBuildTripRoute({String? hitoOverride}) async {
    if (!mounted) return;
    setState(() {
      _isLoadingRoute = true;
      _isGeocodingStops = true;
      _geocodingStatus = 'Cargando geocercas operativas...';
      _maneuverText = 'Preparando ruta...';
    });

    final allGeofences = await _routingService.loadAvailableGeofences(
      idEmpresa: _effectiveEmpresaId,
    );
    if (!mounted) return;

    final presetValidWaypoints = _liveSourceWaypoints.where((w) => _isValidCoord(w.position)).toList();

    final activeHito = hitoOverride ?? _lastSyncedHito ?? widget.initialStatusLabel;
    final activeMilestone = TripMilestone.fromRaw(activeHito);
    final clientNames = _buildOrderedClientNames();
    final isT2 = clientNames.isNotEmpty && activeMilestone.isInTramoT2;
    if (activeMilestone.isInFaena) {
      _isInsideClientGeofence = true;
    }

    final resolvedClients = <CabinWaypoint>[];
    final resolvedClientGeos = <ResolvedStopGeofence>[];
    for (final clientText in clientNames) {
      if (!mounted) return;
      setState(() => _geocodingStatus = 'Resolviendo parada: $clientText');
      final resolvedGeo = await _routingService.resolveStopGeofence(
        clientText,
        idEmpresa: _effectiveEmpresaId,
        preloadedGeofences: allGeofences,
        currentPosition: _isValidCoord(_truckPosition) ? _truckPosition : null,
      );
      if (resolvedGeo != null && _isValidCoord(resolvedGeo.center)) {
        resolvedClients.add(
          CabinWaypoint(name: clientText, position: resolvedGeo.center, completed: isT2),
        );
        resolvedClientGeos.add(resolvedGeo);
      } else {
        final fallbackPos = await _resolveStopCoord(
          clientText,
          presetWaypoints: presetValidWaypoints,
          skipGeofenceLookup: true,
        );
        if (fallbackPos != null && _isValidCoord(fallbackPos)) {
          resolvedClients.add(
            CabinWaypoint(name: clientText, position: fallbackPos, completed: isT2),
          );
        }
      }
    }

    CabinWaypoint? resolvedDest;
    ResolvedStopGeofence? resolvedDestGeo;
    final destText = _liveDestinationName.trim();
    if (destText.isNotEmpty) {
      if (!mounted) return;
      setState(() => _geocodingStatus = 'Resolviendo destino: $destText');
      resolvedDestGeo = await _routingService.resolveStopGeofence(
        destText,
        idEmpresa: _effectiveEmpresaId,
        preloadedGeofences: allGeofences,
        currentPosition: _isValidCoord(_truckPosition) ? _truckPosition : null,
      );
      if (resolvedDestGeo != null && _isValidCoord(resolvedDestGeo.center)) {
        resolvedDest = CabinWaypoint(name: destText, position: resolvedDestGeo.center);
      } else {
        final dPos = await _resolveStopCoord(
          destText,
          presetWaypoints: presetValidWaypoints,
          skipGeofenceLookup: true,
        );
        if (dPos != null && _isValidCoord(dPos)) {
          resolvedDest = CabinWaypoint(name: destText, position: dPos);
        }
      }
    }

    final resolvedWaypoints = <CabinWaypoint>[
      ...resolvedClients,
      ?resolvedDest,
    ];

    if (!mounted) return;
    setState(() {
      _isGeocodingStops = false;
      _geocodingStatus = '';
    });

    if (resolvedWaypoints.isEmpty) {
      setState(() {
        _isLoadingRoute = false;
        _maneuverText = clientNames.isNotEmpty
            ? 'Sin coordenadas para ${clientNames.first} / $destText'
            : 'Sin coordenadas para $destText';
      });
      return;
    }

    int stopIdx = resolvedClients.isNotEmpty
        ? _activeStopIndex.clamp(0, resolvedClients.length - 1)
        : 0;
    for (int i = 0; i < stopIdx; i++) {
      resolvedClients[i] = resolvedClients[i].copyWith(completed: true);
    }

    final bool goToDestination = isT2 || resolvedClients.isEmpty;
    final int targetIdx = goToDestination ? (resolvedWaypoints.length - 1) : stopIdx;

    setState(() {
      _clientStops = resolvedClients;
      _clientGeofences = resolvedClientGeos;
      _destinationStop = resolvedDest;
      _destinationGeofence = resolvedDestGeo;
      _activeStopIndex = stopIdx;
      _waypoints = resolvedWaypoints;
      _currentWaypointIndex = targetIdx;
    });

    await _recalculateRouteToCurrentWaypoint(isInitial: true);
  }

  String _legCacheKey(ll.LatLng from, ll.LatLng to) =>
      '${from.latitude.toStringAsFixed(5)},${from.longitude.toStringAsFixed(5)}->'
      '${to.latitude.toStringAsFixed(5)},${to.longitude.toStringAsFixed(5)}';

  List<List<ll.LatLng>> _collectCachedFutureSegments(int activeIdx) {
    final segments = <List<ll.LatLng>>[];
    for (int i = activeIdx; i < _waypoints.length - 1; i++) {
      final fromWp = _waypoints[i];
      final toWp = _waypoints[i + 1];
      if (!_isValidCoord(fromWp.position) || !_isValidCoord(toWp.position)) continue;
      final cached = _futureLegRouteCache[_legCacheKey(fromWp.position, toWp.position)];
      if (cached != null && cached.length >= 2) {
        segments.add(cached);
      }
    }
    return segments;
  }

  Future<void> _recalculateRouteToCurrentWaypoint({
    bool isOffRouteRecalc = false,
    bool forceRetry = false,
    bool isInitial = false,
  }) async {
    if (!mounted || _waypoints.isEmpty) return;
    final int reqId = ++_routeRequestId;
    final idx = _currentWaypointIndex.clamp(0, _waypoints.length - 1);
    final currentTargetWp = _waypoints[idx];
    const originLabel = 'GPS Actual';

    if (forceRetry) {
      _futureLegRouteCache.clear();
      CabinRoutingService.clearCacheForTesting();
    }

    setState(() {
      _isLoadingRoute = true;
      _maneuverText = isOffRouteRecalc
          ? 'Recalculando por desvío...'
          : 'Calculando ruta hacia ${currentTargetWp.name}...';
    });

    // Tramo activo por red vial real (GPS actual -> parada activa)
    final route = await _routingService.fetchRoute(
      originName: originLabel,
      destinationName: currentTargetWp.name,
      origin: _truckPosition,
      destination: currentTargetWp.position,
      idEmpresa: _effectiveEmpresaId,
    );

    if (!mounted || reqId != _routeRequestId) return;

    final initialFutureSegments = _collectCachedFutureSegments(idx);
    final initialFutureFlat = initialFutureSegments.expand((s) => s).toList();

    if (route != null && route.points.isNotEmpty) {
      _updateDirectFallbackTracking(route.isDirectFallback);
      final currentDriverUid = ref.read(currentUserProfileProvider).value?.uid;
      final intel = await _intelligenceService.evaluateRouteAsync(
        idEmpresa: _effectiveEmpresaId,
        originName: originLabel,
        destinationName: currentTargetWp.name,
        distanceKm: route.totalDistanceKm,
        routePoints: route.points,
        idChofer: currentDriverUid,
      );
      if (!mounted || reqId != _routeRequestId) return;
      final firstStep = route.steps.isNotEmpty
          ? route.steps.first.instruction
          : 'Sigue la ruta hacia ${currentTargetWp.name}';
      final List<ll.LatLng> activeRoadPts =
          route.isDirectFallback ? const <ll.LatLng>[] : route.points;
      setState(() {
        _activeRoutePoints = activeRoadPts;
        _futureRouteSegments = initialFutureSegments;
        _futureRoutePoints = initialFutureFlat;
        _isOfficialRoute = route.isOfficial;
        _isRouteFromOfflineCache = route.isFromOfflineCache;
        _maneuverText = firstStep;
        _routeSummaryText =
            '${route.totalDistanceKm.toStringAsFixed(1)} km · ~${_formatDuration(intel.estimatedTruckMinutes.round())} · ${intel.summaryReason}';
        _isLoadingRoute = false;
      });
      await _redrawMapLayers();
      _followTruck = true;
      _moveCameraToTruck();
      if (isOffRouteRecalc) {
        await _voiceService.speak('Desvío detectado. Recalculando ruta hacia ${currentTargetWp.name}.');
      } else {
        await _voiceService.speak('Iniciando ruta hacia ${currentTargetWp.name}. $firstStep');
      }

      // Calcular tramos futuros consecutivos por carretera en serie (pausa 300 ms, sin líneas rectas)
      for (int i = idx; i < _waypoints.length - 1; i++) {
        if (!mounted || reqId != _routeRequestId) return;
        final fromWp = _waypoints[i];
        final toWp = _waypoints[i + 1];
        if (!_isValidCoord(fromWp.position) || !_isValidCoord(toWp.position)) continue;

        final key = _legCacheKey(fromWp.position, toWp.position);
        if (_futureLegRouteCache.containsKey(key)) continue;

        await Future.delayed(const Duration(milliseconds: 300));
        if (!mounted || reqId != _routeRequestId) return;

        final legRoute = await _routingService.fetchRoute(
          originName: fromWp.name,
          destinationName: toWp.name,
          origin: fromWp.position,
          destination: toWp.position,
          idEmpresa: _effectiveEmpresaId,
        );
        if (!mounted || reqId != _routeRequestId) return;

        if (legRoute != null && !legRoute.isDirectFallback && legRoute.points.length >= 2) {
          _futureLegRouteCache[key] = legRoute.points;
          final updatedSegments = _collectCachedFutureSegments(idx);
          setState(() {
            _futureRouteSegments = updatedSegments;
            _futureRoutePoints = updatedSegments.expand((s) => s).toList();
          });
          await _redrawMapLayers();
          if (!mounted) return;
        }
      }
    } else {
      if (!mounted) return;
      setState(() {
        _isLoadingRoute = false;
        _maneuverText = 'No se pudo calcular la ruta';
      });
    }
  }

  Future<void> _searchAlternativeRoute(String query) async {
    final q = query.trim();
    if (q.isEmpty) return;
    setState(() {
      _isLoadingRoute = true;
      _isGeocodingStops = true;
      _geocodingStatus = 'Buscando "$q"...';
      _maneuverText = 'Buscando "$q"...';
    });
    final pos = await _routingService.geocodePlace(q, idEmpresa: _effectiveEmpresaId);
    if (!mounted) return;
    setState(() {
      _isGeocodingStops = false;
      _geocodingStatus = '';
    });
    if (pos == null) {
      setState(() => _isLoadingRoute = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('No se encontró "$q" en el mapa'),
        ),
      );
      return;
    }

    final route = await _routingService.fetchRoute(
      originName: 'Posición actual',
      destinationName: q,
      origin: _truckPosition,
      destination: pos,
      idEmpresa: _effectiveEmpresaId,
    );
    if (!mounted) return;
    if (route != null && route.points.isNotEmpty) {
      _updateDirectFallbackTracking(route.isDirectFallback);
      _routeRequestId++;
      setState(() {
        _waypoints = [CabinWaypoint(name: q, position: pos)];
        _currentWaypointIndex = 0;
        _activeRoutePoints = route.isDirectFallback ? const [] : route.points;
        _futureRoutePoints = [];
        _futureRouteSegments = [];
        _isOfficialRoute = route.isOfficial;
        _maneuverText = route.steps.isNotEmpty ? route.steps.first.instruction : 'Ruta hacia $q';
        _routeSummaryText = '${route.totalDistanceKm.toStringAsFixed(1)} km · ${route.durationMinutes.round()} min';
        _isLoadingRoute = false;
      });
      await _redrawMapLayers();
      if (!mounted) return;
      _fitOverview();
      await _voiceService.speak('Ruta alternativa cargada hacia $q');
    } else {
      if (!mounted) return;
      setState(() => _isLoadingRoute = false);
    }
  }

  void _showSavedRoutesSheet() async {
    final routes = await _routingService.listOfficialRoutes(idEmpresa: _effectiveEmpresaId);
    if (!mounted) return;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: context.heirlogColors.cardBg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        final colors = ctx.heirlogColors;
        return SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              16,
              16,
              MediaQuery.viewPaddingOf(ctx).bottom + 16,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Rutas Oficiales Guardadas',
                  style: TextStyle(color: colors.textPrimary, fontSize: 17, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                if (routes.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Text(
                      'Aún no hay rutas oficiales guardadas.',
                      style: TextStyle(color: colors.textSecondary, fontSize: 13),
                    ),
                  )
                else
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: routes.length,
                      separatorBuilder: (_, _) => Divider(color: colors.border, height: 1),
                      itemBuilder: (_, i) {
                        final r = routes[i];
                        final origin = r['originName']?.toString() ?? 'Origen';
                        final client = r['clientName']?.toString() ?? '';
                        final dest = r['destinationName']?.toString() ?? 'Destino';
                        final km = (r['distanceKm'] as num?)?.toDouble() ?? 0;
                        final count = (r['tripCount'] as int?) ?? 1;
                        final title = client.isNotEmpty ? '$origin → $client → $dest' : '$origin → $dest';
                        return ListTile(
                          leading: Icon(Icons.verified, color: colors.success),
                          title: Text(title, style: TextStyle(color: colors.textPrimary, fontSize: 13)),
                          subtitle: Text('${km.toStringAsFixed(1)} km · $count viajes', style: TextStyle(color: colors.textSecondary, fontSize: 12)),
                          trailing: TextButton(
                          onPressed: () async {
                            Navigator.pop(ctx);
                            final rawPts = (r['points'] as List?) ?? [];
                            final pts = rawPts
                                .whereType<Map>()
                                .map((p) => ll.LatLng((p['lat'] as num).toDouble(), (p['lng'] as num).toDouble()))
                                .toList();
                            if (pts.length >= 2) {
                              _routeRequestId++;
                              setState(() {
                                _activeRoutePoints = pts;
                                _futureRoutePoints = [];
                                _futureRouteSegments = [];
                                _isOfficialRoute = true;
                                _maneuverText = 'Ruta oficial: $dest';
                                _routeSummaryText = '${km.toStringAsFixed(1)} km';
                                _waypoints = [CabinWaypoint(name: dest, position: pts.last)];
                                _currentWaypointIndex = 0;
                              });
                              await _redrawMapLayers();
                              _fitOverview();
                            }
                          },
                          child: const Text('Cargar'),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _centerOnTruck() {
    setState(() => _followTruck = true);
    _moveCameraToTruck();
  }

  double? _distanceToActiveClientMeters() {
    if (_clientStops.isEmpty || !_isValidCoord(_truckPosition)) return null;
    final target = _clientStops[_activeStopIndex.clamp(0, _clientStops.length - 1)].position;
    if (!_isValidCoord(target)) return null;
    return Geolocator.distanceBetween(
      _truckPosition.latitude,
      _truckPosition.longitude,
      target.latitude,
      target.longitude,
    );
  }

  Future<void> _confirmLiveDispatchChange(TripModel trip) async {
    if (_isConfirmingLiveChange) return;
    setState(() => _isConfirmingLiveChange = true);
    try {
      final repo = ref.read(tripRepositoryProvider);
      await repo.confirmarCambioDespacho(trip.id);
      if (!mounted) return;
      final queued = repo.lastWriteWasQueuedOffline;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            queued
                ? 'Confirmación guardada offline — se sincronizará al volver la señal'
                : '✓ Cambio de Despacho Central confirmado',
            style: queued ? const TextStyle(color: Colors.black, fontWeight: FontWeight.bold) : null,
          ),
          backgroundColor: queued ? const Color(0xFFF59E0B) : Colors.green,
          duration: const Duration(seconds: 3),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al confirmar cambio: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isConfirmingLiveChange = false);
    }
  }

  Future<void> _jumpDirectlyToT2() async {
    if (_isAdvancingMilestone) return;
    final liveTrip = ref.read(activeTripProvider(widget.tripId)) ?? _streamTrip;
    if (liveTrip?.requiereConfirmacionCambio == true) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Confirma primero el cambio de Despacho Central antes de avanzar el hito.',
            style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
          ),
          backgroundColor: Color(0xFFF59E0B),
        ),
      );
      return;
    }
    setState(() => _isAdvancingMilestone = true);
    try {
      final t2Hito = TripMilestone.enRutaDestino.persistedValue;
      final repo = ref.read(tripRepositoryProvider);
      await repo.registrarHito(
        widget.tripId,
        t2Hito,
      );
      if (!mounted) return;
      setState(() {
        _lastSyncedHito = t2Hito;
        _isInsideClientGeofence = false;
        _clientEntryCandidateAt = null;
        _clientExitCandidateAt = null;
      });
      if (repo.lastWriteWasQueuedOffline) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Hito T2 guardado offline — se sincronizará al volver la señal',
              style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
            ),
            backgroundColor: Color(0xFFF59E0B),
            duration: Duration(seconds: 3),
          ),
        );
      }
      await _autoBuildTripRoute(hitoOverride: t2Hito);
    } catch (_) {
      // No bloquear la navegación ante error temporal
    } finally {
      if (mounted) {
        setState(() => _isAdvancingMilestone = false);
      }
    }
  }

  void _fitOverview() {
    setState(() => _followTruck = false);
    final distToClient = _distanceToActiveClientMeters();
    final isNearT1 = _hasClientStop &&
        !TripMilestone.fromRaw(_lastSyncedHito ?? widget.initialStatusLabel).isInTramoT2 &&
        ((distToClient != null && distToClient < 200.0) || _isInsideClientGeofence);
    if (isNearT1 && _isValidCoord(_displayTruckPosition)) {
      // Evitar zoom extremo sobre un trazo de 0.0 km cuando ya está dentro de la planta
      _mapController?.animateCamera(
        CameraUpdate.newCameraPosition(
          CameraPosition(
            target: _toMl(_displayTruckPosition),
            zoom: 15.5,
            tilt: 0.0,
            bearing: 0.0,
          ),
        ),
      );
      return;
    }

    final allPts = <ll.LatLng>[
      if (_isValidCoord(_truckPosition)) _truckPosition,
      ..._waypoints.map((w) => w.position).where(_isValidCoord),
      ..._activeRoutePoints.where(_isValidCoord),
      ..._futureRoutePoints.where(_isValidCoord),
    ];
    if (allPts.isEmpty) {
      _moveCameraToTruck();
      return;
    }
    double minLat = allPts.first.latitude, maxLat = allPts.first.latitude;
    double minLng = allPts.first.longitude, maxLng = allPts.first.longitude;
    for (final p in allPts) {
      if (p.latitude < minLat) minLat = p.latitude;
      if (p.latitude > maxLat) maxLat = p.latitude;
      if (p.longitude < minLng) minLng = p.longitude;
      if (p.longitude > maxLng) maxLng = p.longitude;
    }
    // Garantizar un margen mínimo para que el auto-encuadre no supere zoom ~16.0
    if ((maxLat - minLat).abs() < 0.006) {
      minLat -= 0.006;
      maxLat += 0.006;
    }
    if ((maxLng - minLng).abs() < 0.006) {
      minLng -= 0.006;
      maxLng += 0.006;
    }
    _mapController?.animateCamera(
      CameraUpdate.newLatLngBounds(
        LatLngBounds(southwest: LatLng(minLat, minLng), northeast: LatLng(maxLat, maxLng)),
        left: 48,
        top: 170,
        right: 72,
        bottom: 240,
      ),
    );
  }

  void _toggleMute() {
    setState(() {
      _isMuted = !_isMuted;
      _voiceService.isMuted = _isMuted;
    });
    if (_isMuted) _voiceService.stop();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(_isMuted ? 'Audio de navegación silenciado' : 'Voz y alertas activadas'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _showIncidentSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: context.heirlogColors.cardBg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        final colors = ctx.heirlogColors;
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              20,
              16,
              20,
              MediaQuery.viewPaddingOf(ctx).bottom + 16,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Reportar Incidencia en Ruta',
                  style: TextStyle(color: colors.textPrimary, fontSize: 17, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    _incidentChip(ctx, 'Taco / Accidente', Icons.car_crash, colors.danger),
                    _incidentChip(ctx, 'Carabineros / Pesaje', Icons.local_police, colors.warning),
                    _incidentChip(ctx, 'Corte / Obra Vial', Icons.construction, colors.accent),
                    _incidentChip(ctx, 'Falla Mecánica', Icons.build_circle, colors.manualBadge),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _incidentChip(BuildContext ctx, String label, IconData icon, Color color) {
    final colors = ctx.heirlogColors;
    return ActionChip(
      avatar: Icon(icon, color: color, size: 18),
      label: Text(label, style: TextStyle(color: colors.textPrimary, fontSize: 13)),
      backgroundColor: colors.surfaceElevated,
      side: BorderSide(color: color.withValues(alpha: 0.45)),
      onPressed: () async {
        Navigator.pop(ctx);
        await _routingService.reportIncident(
          tripId: widget.tripId,
          type: label,
          position: _truckPosition,
        );
        if (!mounted) return;
        setState(() {
          _activeIncidents = [
            ..._activeIncidents,
            RouteIncidentMarker(type: label, position: _truckPosition, createdAt: DateTime.now()),
          ];
        });
        await _redrawMapLayers();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Incidencia reportada: $label'),
            backgroundColor: Colors.orange.shade800,
          ),
        );
      },
    );
  }

  Future<void> _advanceWaypoint() async {
    final liveTrip = ref.read(activeTripProvider(widget.tripId)) ?? _streamTrip;
    if (liveTrip?.requiereConfirmacionCambio == true) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Confirma primero el cambio de Despacho Central antes de avanzar el hito.',
            style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
          ),
          backgroundColor: Color(0xFFF59E0B),
        ),
      );
      return;
    }
    final currentHito = liveTrip?.hitoActual ??
        _lastSyncedHito ??
        widget.initialStatusLabel;
    final inT2 = TripMilestone.fromRaw(currentHito).isInTramoT2;

    if (!inT2 && _clientStops.isNotEmpty && _activeStopIndex < _clientStops.length - 1) {
      setState(() {
        _clientStops[_activeStopIndex] = _clientStops[_activeStopIndex].copyWith(completed: true);
        _activeStopIndex++;
        _isInsideClientGeofence = false;
        _clientEntryCandidateAt = null;
        _clientExitCandidateAt = null;
        _waypoints = [
          ..._clientStops,
          ?_destinationStop,
        ];
        _currentWaypointIndex = _activeStopIndex;
      });
      await _recalculateRouteToCurrentWaypoint();
      return;
    }

    _isInsideClientGeofence = false;
    _clientEntryCandidateAt = null;
    _clientExitCandidateAt = null;
    await _triggerAutoMilestoneAdvance();
  }

  @override
  Widget build(BuildContext context) {
    final liveTrip = ref.watch(activeTripProvider(widget.tripId)) ?? _streamTrip;
    final currentHitoLabel = CabinMissionSegments.normalizeHitoLabel(
      liveTrip?.hitoActual ?? _lastSyncedHito ?? widget.initialStatusLabel,
    );
    final hasClientStop = _hasClientStop;
    final isT2Active = hasClientStop && TripMilestone.fromRaw(currentHitoLabel).isInTramoT2;
    final hasMoreClientStops =
        !isT2Active && _clientStops.isNotEmpty && _activeStopIndex < _clientStops.length - 1;
    final activeClientLabel = _clientStops.isNotEmpty
        ? _clientStops[_activeStopIndex.clamp(0, _clientStops.length - 1)].name
        : _loadingStopName;
    final distToActiveClient = !isT2Active ? _distanceToActiveClientMeters() : null;
    final isNearT1Plant = !isT2Active &&
        hasClientStop &&
        ((distToActiveClient != null && distToActiveClient < 200.0) || _isInsideClientGeofence);

    ref.listen<TripModel?>(activeTripProvider(widget.tripId), (prev, next) {
      if (!mounted || _handledTripRevocation) return;
      final currentUid = ref.read(currentUserProfileProvider).value?.uid ?? '';
      if (next == null) {
        if (prev != null) {
          _directFallbackTimer?.cancel();
          setState(() {
            _streamTrip = null;
          });
          unawaited(_verifyRevocationOnDisappear());
        }
        return;
      }
      if (next.status == 'Cancelado') {
        unawaited(_handleTripRevocation(cancelled: true, motivo: next.motivoCancelacion));
        return;
      }
      if (currentUid.isNotEmpty && next.idChofer != currentUid) {
        unawaited(_handleTripRevocation(cancelled: false));
        return;
      }
      _applyTripSync(next);
    });

    final liveDestText = _liveDestinationName.trim();
    final currentTarget = hasClientStop
        ? (isT2Active ? liveDestText : activeClientLabel)
        : (_waypoints.isNotEmpty
            ? _waypoints[_currentWaypointIndex.clamp(0, _waypoints.length - 1)].name
            : liveDestText);
    final hudHeaderTitle = hasClientStop
        ? (isT2Active ? 'Destino: $liveDestText' : 'Hacia: $activeClientLabel')
        : 'Destino: $liveDestText';
    final colors = context.heirlogColors;

    return Scaffold(
      backgroundColor: colors.scaffoldBg,
      body: Stack(
        children: [
          // 1. Mapa Vectorial 3D MapLibre
          MapLibreMap(
            styleString: _darkStyleUrl,
            initialCameraPosition: CameraPosition(
              target: _toMl(_displayTruckPosition),
              zoom: _is3DMode ? 15.0 : 14.5,
              tilt: _is3DMode ? 52.0 : 0.0,
              bearing: _is3DMode ? _displayTruckHeading : 0.0,
            ),
            myLocationEnabled: false,
            compassEnabled: false,
            onMapCreated: (ctrl) => _mapController = ctrl,
            onStyleLoadedCallback: () {
              _styleLoaded = true;
              _redrawMapLayers();
            },
          ),

          // Marcador circular limpio estilo puck de navegación con flecha direccional
          if (_followTruck)
            IgnorePointer(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.only(top: 110),
                  child: Transform.rotate(
                    alignment: Alignment.center,
                    angle: (_is3DMode ? 0.0 : _displayTruckHeading) * math.pi / 180.0,
                    child: Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: colors.cardBg,
                        shape: BoxShape.circle,
                        border: Border.all(color: colors.textPrimary, width: 2.0),
                        boxShadow: [
                          BoxShadow(
                            color: colors.textPrimary.withValues(alpha: 0.25),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Center(
                        child: Icon(
                          Icons.navigation_rounded,
                          color: colors.accent,
                          size: 22,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),

          // 2. Barra Superior Flotante + Misión Segmentada (T1 / T2)
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: colors.cardBg.withValues(alpha: 0.95),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: colors.border),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Fila 1: Volver + ícono de maniobra + destino activo completo (hasta 2 líneas)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            IconButton(
                              onPressed: () => Navigator.pop(context),
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                              icon: Icon(Icons.arrow_back, color: colors.textPrimary, size: 20),
                            ),
                            const SizedBox(width: 6),
                            _isLoadingRoute
                                ? SizedBox(
                                    width: 24,
                                    height: 24,
                                    child: CircularProgressIndicator(strokeWidth: 2.5, color: colors.accent),
                                  )
                                : Icon(Icons.turn_right, color: colors.success, size: 28),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    hudHeaderTitle,
                                    style: TextStyle(
                                      color: colors.textPrimary,
                                      fontSize: 15,
                                      fontWeight: FontWeight.bold,
                                      height: 1.2,
                                    ),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    _routeSummaryText.isNotEmpty ? _routeSummaryText : _maneuverText,
                                    style: TextStyle(color: colors.textSecondary, fontSize: 11.5),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        // Fila 2: Google Maps ("Solo ref. urbana") + Buscar + Chip de tramo activo (T1 / T2)
                        Row(
                          children: [
                            Tooltip(
                              message: 'Abrir en Google Maps',
                              child: InkWell(
                                onTap: _openExternalGoogleMaps,
                                borderRadius: BorderRadius.circular(10),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: colors.infoSoft,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: colors.info.withValues(alpha: 0.45)),
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.map_outlined, color: colors.info, size: 14),
                                          const SizedBox(width: 4),
                                          Text(
                                            'Google Maps',
                                            style: TextStyle(
                                              color: colors.info,
                                              fontSize: 11,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ],
                                      ),
                                      Text(
                                        'Solo ref. urbana',
                                        style: TextStyle(color: colors.textMuted, fontSize: 9),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: SizedBox(
                                height: 36,
                                child: TextField(
                                  controller: _altSearchController,
                                  textInputAction: TextInputAction.search,
                                  onSubmitted: _searchAlternativeRoute,
                                  style: TextStyle(color: colors.textPrimary, fontSize: 12),
                                  decoration: InputDecoration(
                                    hintText: 'Buscar...',
                                    hintStyle: TextStyle(color: colors.textMuted, fontSize: 11.5),
                                    prefixIcon: IconButton(
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(),
                                      icon: Icon(Icons.search, color: colors.textSecondary, size: 16),
                                      onPressed: () => _searchAlternativeRoute(_altSearchController.text),
                                    ),
                                    filled: true,
                                    fillColor: colors.inputFill,
                                    contentPadding: EdgeInsets.zero,
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10),
                                      borderSide: BorderSide(color: colors.border),
                                    ),
                                    enabledBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10),
                                      borderSide: BorderSide(color: colors.border),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                              decoration: BoxDecoration(
                                color: isT2Active ? colors.accentSoft : colors.infoSoft,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: isT2Active ? colors.accent : colors.info,
                                ),
                              ),
                              child: Text(
                                hasClientStop ? (isT2Active ? 'T2' : 'T1') : 'T1',
                                style: TextStyle(
                                  color: isT2Active ? colors.accentDeep : colors.info,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (_isGeocodingStops) ...[
                          const SizedBox(height: 8),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(
                              color: colors.warningSoft,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: colors.warning.withValues(alpha: 0.4)),
                            ),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 12,
                                  height: 12,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: colors.warning),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    _geocodingStatus.isNotEmpty
                                        ? _geocodingStatus
                                        : 'Geocodificando paradas...',
                                    style: TextStyle(color: colors.textSecondary, fontSize: 11),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (_showDirectFallbackBanner) ...[
                    const SizedBox(height: 6),
                    InkWell(
                      onTap: () => _recalculateRouteToCurrentWaypoint(forceRetry: true),
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: colors.warningSoft,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: colors.warning),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.wifi_off, color: colors.warning, size: 16),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Sin ruta vial; usando línea directa. Toca para reintentar',
                                style: TextStyle(
                                  color: colors.warning,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            Icon(Icons.refresh, color: colors.warning, size: 16),
                          ],
                        ),
                      ),
                    ),
                  ],
                  Builder(
                    builder: (context) {
                      final syncState =
                          ref.watch(cabinSyncStatusProvider).value ?? const CabinSyncSnapshot();
                      if (!syncState.showIndicator && !_isRouteFromOfflineCache) {
                        return const SizedBox.shrink();
                      }
                      final String bannerText = syncState.hasPendingSync
                          ? 'Modo sin señal · Hitos pendientes de sincronizar al recuperar cobertura'
                          : (_isRouteFromOfflineCache
                              ? 'Sin señal 4G · Usando ruta vial guardada en caché local'
                              : 'Modo sin señal · Operando con caché local');
                      return Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                          decoration: BoxDecoration(
                            color: colors.cardBg.withValues(alpha: 0.95),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: colors.warning.withValues(alpha: 0.65),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                syncState.hasPendingSync
                                    ? Icons.cloud_upload_outlined
                                    : Icons.cloud_off_rounded,
                                color: colors.warning,
                                size: 14,
                              ),
                              const SizedBox(width: 7),
                              Expanded(
                                child: Text(
                                  bannerText,
                                  style: TextStyle(
                                    color: colors.warning,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                  if (liveTrip != null && liveTrip.requiereConfirmacionCambio) ...[
                    const SizedBox(height: 6),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                      decoration: BoxDecoration(
                        color: colors.cardBg.withValues(alpha: 0.96),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: colors.accent, width: 1.4),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.notifications_active_rounded, color: colors.accent, size: 16),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  'Cambio de Despacho pendiente de confirmación',
                                  style: TextStyle(
                                    color: colors.textPrimary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            (liveTrip.ultimoCambioResumen ?? '').trim().isNotEmpty
                                ? liveTrip.ultimoCambioResumen!.trim()
                                : 'Despacho Central modificó este servicio. Confirma antes de avanzar hitos.',
                            style: TextStyle(
                              color: colors.textSecondary,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              height: 1.3,
                            ),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 7),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton.icon(
                              onPressed: _isConfirmingLiveChange
                                  ? null
                                  : () => _confirmLiveDispatchChange(liveTrip),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: colors.accent,
                                foregroundColor: colors.onAccent,
                                padding: const EdgeInsets.symmetric(vertical: 7),
                                minimumSize: const Size(double.infinity, 34),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                              ),
                              icon: _isConfirmingLiveChange
                                  ? SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(strokeWidth: 2, color: colors.onAccent),
                                    )
                                  : const Icon(Icons.check_circle_outline, size: 16),
                              label: Text(
                                _isConfirmingLiveChange
                                    ? 'Confirmando...'
                                    : 'Confirmar Cambio Recibido',
                                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 6),
                  // Misión Segmentada adaptada a tipoOperacion (ARQ-011)
                  Builder(
                    builder: (context) {
                      final opType = TripModel.normalizeTipoOperacion(liveTrip?.tipoOperacion);
                      final t1Prefix = opType == TripModel.opImportacion
                          ? 'T1: Retiro Cargado'
                          : (opType == TripModel.opCargaGeneral ? 'T1: Carga' : 'T1: Vacío');
                      final t2Prefix = opType == TripModel.opImportacion
                          ? 'T2: Devolución Vacío'
                          : (opType == TripModel.opCargaGeneral ? 'T2: Entrega' : 'T2: Cargado');
                      return Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          color: colors.cardBg.withValues(alpha: 0.94),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: colors.border),
                        ),
                        child: hasClientStop
                            ? Row(
                                children: [
                                  Expanded(
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                                      decoration: BoxDecoration(
                                        color: !isT2Active ? colors.accentSoft : colors.successSoft,
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(
                                          color: !isT2Active
                                              ? colors.accent
                                              : colors.success.withValues(alpha: 0.55),
                                        ),
                                      ),
                                      child: Text(
                                        '$t1Prefix ($activeClientLabel)',
                                        style: TextStyle(
                                          color: !isT2Active ? colors.accentDeep : colors.success,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 6),
                                    child: Icon(Icons.chevron_right, color: colors.textMuted, size: 16),
                                  ),
                                  Expanded(
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                                      decoration: BoxDecoration(
                                        color: isT2Active ? colors.accentSoft : colors.surfaceElevated,
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(
                                          color: isT2Active ? colors.accent : colors.border,
                                        ),
                                      ),
                                      child: Text(
                                        '$t2Prefix ($liveDestText)',
                                        style: TextStyle(
                                          color: isT2Active ? colors.accentDeep : colors.textSecondary,
                                          fontSize: 11,
                                          fontWeight: isT2Active ? FontWeight.bold : FontWeight.w500,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ),
                                ],
                              )
                            : Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                                decoration: BoxDecoration(
                                  color: colors.accentSoft,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: colors.accent),
                                ),
                                child: Text(
                                  'Ruta Directa: $liveDestText',
                                  style: TextStyle(
                                    color: colors.accentDeep,
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                      );
                    },
                  ),
                  if (isNearT1Plant && liveDestText.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    InkWell(
                      onTap: _isAdvancingMilestone ? null : _jumpDirectlyToT2,
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: colors.success,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.check_circle_rounded, color: Colors.white, size: 16),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Ya estás en ${CabinMissionSegments.formatGeofenceLabel(activeClientLabel)} · Ir a T2 ($liveDestText)',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.bold,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 6),
                            const Icon(Icons.arrow_forward_rounded, color: Colors.white, size: 16),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),

          // 3. Botones Laterales Derechos (Chips compactos)
          Positioned(
            right: 12,
            bottom: 225,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                _sideFab(Icons.my_location, _followTruck ? colors.accent : colors.textPrimary, _centerOnTruck, 'Centrar'),
                const SizedBox(height: 6),
                _pillButton(
                  Icons.layers_outlined,
                  _is3DMode ? '3D' : '2D',
                  _is3DMode ? colors.accentDeep : colors.textSecondary,
                  _toggle2D3D,
                ),
                const SizedBox(height: 6),
                _pillButton(Icons.explore_outlined, 'Ruta completa', colors.info, _fitOverview),
                const SizedBox(height: 6),
                _pillButton(Icons.route, 'Rutas oficiales', colors.success, _showSavedRoutesSheet),
                const SizedBox(height: 6),
                _sideFab(
                  _isMuted ? Icons.volume_off : Icons.volume_up,
                  _isMuted ? colors.danger : colors.textPrimary,
                  _toggleMute,
                  _isMuted ? 'Silenciado' : 'Audio',
                ),
                const SizedBox(height: 6),
                _pillButton(Icons.warning_amber_rounded, 'Incidencia', colors.danger, _showIncidentSheet),
              ],
            ),
          ),

          // 4. Bottom Sheet Deslizable (Control del Viaje) con SafeArea
          DraggableScrollableSheet(
            initialChildSize: 0.25,
            minChildSize: 0.18,
            maxChildSize: 0.45,
            builder: (context, scrollController) {
              final sheetColors = context.heirlogColors;
              return Container(
                decoration: BoxDecoration(
                  color: sheetColors.cardBg,
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
                  border: Border(top: BorderSide(color: sheetColors.border)),
                ),
                child: SafeArea(
                  top: false,
                  child: ListView(
                    controller: scrollController,
                    padding: EdgeInsets.fromLTRB(
                      16,
                      10,
                      16,
                      MediaQuery.viewPaddingOf(context).bottom + 16,
                    ),
                    children: [
                      Center(
                        child: Container(
                          width: 38,
                          height: 4,
                          decoration: BoxDecoration(
                            color: sheetColors.borderStrong,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        physics: const BouncingScrollPhysics(),
                        padding: const EdgeInsets.only(right: 28),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: sheetColors.successSoft,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: sheetColors.success.withValues(alpha: 0.65)),
                              ),
                              child: Text(
                                'GPS Actual',
                                style: TextStyle(color: sheetColors.success, fontSize: 11, fontWeight: FontWeight.bold),
                              ),
                            ),
                            for (int i = 0; i < _clientStops.length; i++) ...[
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                child: Icon(Icons.arrow_forward, color: sheetColors.textMuted, size: 14),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: (!isT2Active && i == _activeStopIndex)
                                      ? sheetColors.accentSoft
                                      : (isT2Active || i < _activeStopIndex)
                                          ? sheetColors.successSoft
                                          : sheetColors.infoSoft,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: (!isT2Active && i == _activeStopIndex)
                                        ? sheetColors.accent
                                        : (isT2Active || i < _activeStopIndex)
                                            ? sheetColors.success
                                            : sheetColors.info.withValues(alpha: 0.55),
                                  ),
                                ),
                                child: Text(
                                  _clientStops.length > 1
                                      ? '${_clientStops[i].name} (${i + 1}/${_clientStops.length})'
                                      : _clientStops[i].name,
                                  style: TextStyle(
                                    color: (!isT2Active && i == _activeStopIndex)
                                        ? sheetColors.accentDeep
                                        : (isT2Active || i < _activeStopIndex)
                                            ? sheetColors.success
                                            : sheetColors.info,
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                            if (hasClientStop && _clientStops.isEmpty && activeClientLabel.isNotEmpty) ...[
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                child: Icon(Icons.arrow_forward, color: sheetColors.textMuted, size: 14),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: !isT2Active ? sheetColors.accentSoft : sheetColors.successSoft,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: !isT2Active ? sheetColors.accent : sheetColors.success,
                                  ),
                                ),
                                child: Text(
                                  activeClientLabel,
                                  style: TextStyle(
                                    color: !isT2Active ? sheetColors.accentDeep : sheetColors.success,
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                            if (liveDestText.isNotEmpty) ...[
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                child: Icon(Icons.arrow_forward, color: sheetColors.textMuted, size: 14),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: (!hasClientStop || isT2Active)
                                      ? sheetColors.accentSoft
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: (!hasClientStop || isT2Active)
                                        ? sheetColors.accent
                                        : sheetColors.border,
                                  ),
                                ),
                                child: Text(
                                  liveDestText,
                                  style: TextStyle(
                                    color: (!hasClientStop || isT2Active)
                                        ? sheetColors.accentDeep
                                        : sheetColors.textSecondary,
                                    fontSize: 11,
                                    fontWeight: (!hasClientStop || isT2Active)
                                        ? FontWeight.bold
                                        : FontWeight.normal,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Hito: $currentHitoLabel - Camino a $currentTarget',
                        style: TextStyle(color: sheetColors.textPrimary, fontSize: 14, fontWeight: FontWeight.w600),
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (_isOfficialRoute)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text('Ruta Oficial Homologada', style: TextStyle(color: sheetColors.success, fontSize: 11)),
                        ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: ElevatedButton.icon(
                              onPressed: _advanceWaypoint,
                              style: ElevatedButton.styleFrom(
                                backgroundColor: liveTrip?.requiereConfirmacionCambio == true
                                    ? sheetColors.inputFill
                                    : sheetColors.accent,
                                foregroundColor: liveTrip?.requiereConfirmacionCambio == true
                                    ? sheetColors.textMuted
                                    : sheetColors.onAccent,
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                              icon: Icon(
                                liveTrip?.requiereConfirmacionCambio == true
                                    ? Icons.lock_outline
                                    : Icons.fast_forward,
                                size: 18,
                              ),
                              label: Text(
                                liveTrip?.requiereConfirmacionCambio == true
                                    ? 'CONFIRMA CAMBIO PRIMERO'
                                    : (hasMoreClientStops
                                        ? 'SIGUIENTE PARADA (${_activeStopIndex + 1}/${_clientStops.length})'
                                        : 'AVANZAR HITO'),
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          OutlinedButton(
                            onPressed: widget.onOpenDetails ?? () => Navigator.pop(context),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: sheetColors.textSecondary,
                              side: BorderSide(color: sheetColors.border),
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            child: const Text('Detalles', style: TextStyle(fontSize: 12)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  String _formatDuration(int totalMinutes) {
    if (totalMinutes <= 0) return '1 min';
    if (totalMinutes < 60) return '$totalMinutes min';
    final hours = totalMinutes ~/ 60;
    final mins = totalMinutes % 60;
    return mins == 0 ? '$hours h' : '$hours h $mins min';
  }

  Widget _sideFab(IconData icon, Color color, VoidCallback onTap, String tooltip) {
    final colors = context.heirlogColors;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: colors.cardBg.withValues(alpha: 0.92),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: colors.border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: SizedBox(
            width: 36,
            height: 36,
            child: Icon(icon, color: color, size: 18),
          ),
        ),
      ),
    );
  }

  Widget _pillButton(IconData icon, String label, Color accent, VoidCallback onTap) {
    final colors = context.heirlogColors;
    return Material(
      color: colors.cardBg.withValues(alpha: 0.92),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: accent.withValues(alpha: 0.4)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: SizedBox(
          height: 34,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: accent, size: 16),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 10.5,
                    height: 1.0,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
