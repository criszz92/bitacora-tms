import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart' as ll;
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../../core/services/location_service.dart';
import '../../../../core/utils/road_infrastructure_detector.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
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
    with TickerProviderStateMixin {
  static const String _darkStyleUrl = 'https://tiles.openfreemap.org/styles/dark';
  static final Map<String, DateTime> _lastOffRouteRecalcByVehicle = {};

  MapLibreMapController? _mapController;
  final TextEditingController _altSearchController = TextEditingController();
  final CabinRoutingService _routingService = CabinRoutingService();
  final CabinVoiceService _voiceService = CabinVoiceService();
  final RouteIntelligenceService _intelligenceService = RouteIntelligenceService();

  StreamSubscription<({double latitude, double longitude, double heading, double speed})>? _posSub;
  Timer? _directFallbackTimer;

  ll.LatLng _rawTruckPosition = const ll.LatLng(-36.82699, -73.04977);
  ll.LatLng _displayTruckPosition = const ll.LatLng(-36.82699, -73.04977);
  double _displayTruckHeading = 0.0;
  ll.LatLng get _truckPosition => _rawTruckPosition;

  late final AnimationController _puckAnimController;
  ll.LatLng _animStartPos = const ll.LatLng(-36.82699, -73.04977);
  ll.LatLng _animEndPos = const ll.LatLng(-36.82699, -73.04977);
  double _animStartHeading = 0.0;
  double _animEndHeading = 0.0;

  double _truckAccuracy = 10.0;
  bool _hasInitialGpsFix = false;
  bool _followTruck = true;
  bool _is3DMode = true;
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

  String _maneuverText = 'Calculando ruta...';
  String _routeSummaryText = '';
  bool _isOfficialRoute = false;
  bool _showDirectFallbackBanner = false;
  DateTime? _offRouteSince;
  String? _lastSyncedHito;

  String get _effectiveEmpresaId {
    if (widget.idEmpresa.isNotEmpty) return widget.idEmpresa;
    return ref.read(currentUserProfileProvider).value?.idEmpresa ?? '';
  }

  String get _vehicleCooldownKey =>
      widget.vehicleId.isNotEmpty ? widget.vehicleId : widget.tripId;

  @override
  void initState() {
    super.initState();
    _puckAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
    )..addListener(_onPuckAnimTick);
    _waypoints = List<CabinWaypoint>.from(widget.waypoints);
    _activeRoutePoints = List<ll.LatLng>.from(widget.activeRoutePoints ?? const []);
    _futureRoutePoints = List<ll.LatLng>.from(widget.futureRoutePoints ?? const []);
    if (_futureRoutePoints.length > 2) {
      _futureRouteSegments = [List<ll.LatLng>.from(_futureRoutePoints)];
    }
    _lastSyncedHito = widget.initialStatusLabel;
    if (_isHitoInFaena(widget.initialStatusLabel)) {
      _isInsideClientGeofence = true;
    }
    LocationService.setCabinForeground(true);
    _initLocationAndRoute();
  }

  @override
  void dispose() {
    _puckAnimController.removeListener(_onPuckAnimTick);
    _puckAnimController.dispose();
    _posSub?.cancel();
    _directFallbackTimer?.cancel();
    LocationService.setCabinForeground(false);
    _altSearchController.dispose();
    _voiceService.stop();
    super.dispose();
  }

  LatLng _toMl(ll.LatLng p) => LatLng(p.latitude, p.longitude);

  Future<void> _initLocationAndRoute() async {
    await _startGpsStream();
    _loadActiveIncidents();
    if (_hasInitialGpsFix && _activeRoutePoints.isEmpty) {
      await _autoBuildTripRoute();
    }
  }

  Future<void> _loadActiveIncidents() async {
    final incidents = await _routingService.fetchActiveIncidents();
    if (!mounted) return;
    setState(() => _activeIncidents = incidents);
    _redrawMapLayers();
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
      _posSub?.cancel();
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
    if (!mounted) return;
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
    Geolocator.getLastKnownPosition().then((p) {
      if (p != null && p.accuracy > 0 && mounted) {
        _truckAccuracy = p.accuracy;
      }
    }).catchError((_) {});

    final displacement = _isValidCoord(_rawTruckPosition)
        ? Geolocator.distanceBetween(
            _rawTruckPosition.latitude,
            _rawTruckPosition.longitude,
            newPos.latitude,
            newPos.longitude,
          )
        : 999.0;

    _rawTruckPosition = newPos;
    _evaluateOffRouteDeviation(newPos);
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

  bool _isHitoInFaena(String hito) {
    final h = hito.toLowerCase().trim();
    return h.contains('en faena') ||
        h.contains('faena') ||
        h.contains('cargando') ||
        h.contains('descargando') ||
        h.contains('en cliente');
  }

  Future<void> _triggerAutoMilestoneAdvance() async {
    if (_isAdvancingMilestone || !mounted) return;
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
    final isT2 = _hasClientStop && _isHitoInTramoT2(currentHito);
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
            if (!_isHitoInFaena(currentHito)) {
              unawaited(_triggerAutoMilestoneAdvance());
            }
          }
        } else {
          _clientEntryCandidateAt = null;
        }
        return;
      }

      // Regla B: Salida del Cliente (> 500m fuera durante 8s continuos -> Siguiente Cliente o T2)
      if (_isInsideClientGeofence || _isHitoInFaena(currentHito)) {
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
        !currentHito.toLowerCase().contains('en destino') &&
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
      final fallbackName = widget.destinationName.trim().isNotEmpty
          ? widget.destinationName.trim()
          : widget.clientName.trim();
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
            backgroundColor: Color(0xFF1E2634),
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
    if (ctrl == null || !_styleLoaded) return;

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
  }

  bool _isValidCoord(ll.LatLng p) =>
      p.latitude != 0 && p.longitude != 0 && !p.latitude.isNaN && !p.longitude.isNaN;

  /// Punto de carga inicial: usa exclusivamente `widget.clientName`.
  /// `widget.originName` es solo documental y JAMÁS debe agregarse como parada o waypoint.
  String get _loadingStopName {
    final client = CabinRoutingService.normalizePlaceQuery(widget.clientName);
    final dest = CabinRoutingService.normalizePlaceQuery(widget.destinationName);
    if (client.isNotEmpty &&
        !CabinRoutingService.isBaseOrHomeQuery(client) &&
        client.toUpperCase() != dest.toUpperCase()) {
      return client;
    }
    return '';
  }

  bool get _hasClientStop => _clientStops.isNotEmpty || _loadingStopName.isNotEmpty;

  List<String> _buildOrderedClientNames() {
    final destUpper = CabinRoutingService.normalizePlaceQuery(widget.destinationName).toUpperCase();
    final seen = <String>{};
    final result = <String>[];

    void addCandidate(String raw) {
      final cleaned = CabinRoutingService.normalizePlaceQuery(raw);
      if (cleaned.isEmpty) return;
      final upper = cleaned.toUpperCase();
      if (CabinRoutingService.isBaseOrHomeQuery(cleaned)) return;
      if (upper == destUpper ||
          upper == 'RETIRO ANTICIPADO' ||
          upper == 'MANTENIMIENTO' ||
          upper == 'MOVIMIENTO INTERNO') {
        return;
      }
      if (seen.add(upper)) {
        result.add(cleaned);
      }
    }

    // Secuencia estricta de paradas: primero clientName, luego waypoints (Paradas Intermedias #1, #2...)
    addCandidate(widget.clientName);
    for (final wp in widget.waypoints) {
      addCandidate(wp.name);
    }
    return result;
  }

  bool canAutoAdvanceToFaena(double distanceToLoadingClientMeters) =>
      distanceToLoadingClientMeters <= 300.0;

  bool _isHitoInTramoT2(String hito) {
    final h = hito.toLowerCase().trim();
    return h.contains('ruta a destino') ||
        h.contains('en destino') ||
        h.contains('entrega') ||
        h.contains('finaliz') ||
        h.contains('retorno');
  }

  Future<ll.LatLng?> _resolveStopCoord(
    String stopName, {
    List<CabinWaypoint> presetWaypoints = const [],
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

    final presetValidWaypoints = widget.waypoints.where((w) => _isValidCoord(w.position)).toList();

    final activeHito = hitoOverride ?? _lastSyncedHito ?? widget.initialStatusLabel;
    final clientNames = _buildOrderedClientNames();
    final isT2 = clientNames.isNotEmpty && _isHitoInTramoT2(activeHito);
    if (_isHitoInFaena(activeHito)) {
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
    final destText = widget.destinationName.trim();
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
        final dPos = await _resolveStopCoord(destText, presetWaypoints: presetValidWaypoints);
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
      final intel = await _intelligenceService.evaluateRouteAsync(
        idEmpresa: _effectiveEmpresaId,
        originName: originLabel,
        destinationName: currentTargetWp.name,
        distanceKm: route.totalDistanceKm,
        routePoints: route.points,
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
        }
      }
    } else {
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
          backgroundColor: const Color(0xFF1E2634),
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
      _fitOverview();
      await _voiceService.speak('Ruta alternativa cargada hacia $q');
    } else {
      setState(() => _isLoadingRoute = false);
    }
  }

  void _showSavedRoutesSheet() async {
    final routes = await _routingService.listOfficialRoutes(idEmpresa: _effectiveEmpresaId);
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF161A22),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Rutas Oficiales Guardadas',
                style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              if (routes.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 20),
                  child: Text(
                    'Aún no hay rutas oficiales guardadas.',
                    style: TextStyle(color: Colors.white54, fontSize: 13),
                  ),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: routes.length,
                    separatorBuilder: (_, _) => const Divider(color: Colors.white10, height: 1),
                    itemBuilder: (_, i) {
                      final r = routes[i];
                      final origin = r['originName']?.toString() ?? 'Origen';
                      final client = r['clientName']?.toString() ?? '';
                      final dest = r['destinationName']?.toString() ?? 'Destino';
                      final km = (r['distanceKm'] as num?)?.toDouble() ?? 0;
                      final count = (r['tripCount'] as int?) ?? 1;
                      final title = client.isNotEmpty ? '$origin → $client → $dest' : '$origin → $dest';
                      return ListTile(
                        leading: const Icon(Icons.verified, color: Color(0xFF4ADE80)),
                        title: Text(title, style: const TextStyle(color: Colors.white, fontSize: 13)),
                        subtitle: Text('${km.toStringAsFixed(1)} km · $count viajes', style: const TextStyle(color: Colors.white54, fontSize: 12)),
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
      ),
    );
  }

  void _centerOnTruck() {
    setState(() => _followTruck = true);
    _moveCameraToTruck();
  }

  void _fitOverview() {
    setState(() => _followTruck = false);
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
    if ((maxLat - minLat).abs() < 0.002) {
      minLat -= 0.005;
      maxLat += 0.005;
    }
    if ((maxLng - minLng).abs() < 0.002) {
      minLng -= 0.005;
      maxLng += 0.005;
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
      backgroundColor: const Color(0xFF161A22),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Reportar Incidencia en Ruta',
                style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  _incidentChip(ctx, 'Taco / Accidente', Icons.car_crash, Colors.redAccent),
                  _incidentChip(ctx, 'Carabineros / Pesaje', Icons.local_police, Colors.amber),
                  _incidentChip(ctx, 'Corte / Obra Vial', Icons.construction, Colors.orangeAccent),
                  _incidentChip(ctx, 'Falla Mecánica', Icons.build_circle, Colors.purpleAccent),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _incidentChip(BuildContext ctx, String label, IconData icon, Color color) {
    return ActionChip(
      avatar: Icon(icon, color: color, size: 18),
      label: Text(label, style: const TextStyle(color: Colors.white, fontSize: 13)),
      backgroundColor: const Color(0xFF1E2430),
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
    final currentHito = ref.read(activeTripProvider(widget.tripId))?.hitoActual ??
        _lastSyncedHito ??
        widget.initialStatusLabel;
    final inT2 = _isHitoInTramoT2(currentHito);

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
    final liveTrip = ref.watch(activeTripProvider(widget.tripId));
    final currentHitoLabel = liveTrip?.hitoActual ?? _lastSyncedHito ?? widget.initialStatusLabel;
    final hasClientStop = _hasClientStop;
    final isT2Active = hasClientStop && _isHitoInTramoT2(currentHitoLabel);
    final hasMoreClientStops =
        !isT2Active && _clientStops.isNotEmpty && _activeStopIndex < _clientStops.length - 1;
    final activeClientLabel = _clientStops.isNotEmpty
        ? _clientStops[_activeStopIndex.clamp(0, _clientStops.length - 1)].name
        : _loadingStopName;

    ref.listen<TripModel?>(activeTripProvider(widget.tripId), (prev, next) {
      if (next == null) return;
      final newHito = next.hitoActual;
      if (newHito != null && newHito != _lastSyncedHito) {
        _lastSyncedHito = newHito;
        unawaited(_autoBuildTripRoute(hitoOverride: newHito));
      }
    });

    final currentTarget = hasClientStop
        ? (isT2Active ? widget.destinationName.trim() : activeClientLabel)
        : (_waypoints.isNotEmpty
            ? _waypoints[_currentWaypointIndex.clamp(0, _waypoints.length - 1)].name
            : widget.destinationName.trim());
    final hudHeaderTitle = hasClientStop
        ? (isT2Active
            ? 'Destino: ${widget.destinationName.trim()}'
            : 'Hacia: $activeClientLabel')
        : 'Destino: ${widget.destinationName.trim()}';

    return Scaffold(
      backgroundColor: const Color(0xFF0E131B),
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
                        color: Colors.white,
                        shape: BoxShape.circle,
                        border: Border.all(color: const Color(0xFF0F172A), width: 2.0),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.40),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: const Center(
                        child: Icon(
                          Icons.navigation_rounded,
                          color: Color(0xFFFF9800),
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
                      color: const Color(0xFF141B26).withValues(alpha: 0.94),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.white12),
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
                              icon: const Icon(Icons.arrow_back, color: Colors.white70, size: 20),
                            ),
                            const SizedBox(width: 6),
                            _isLoadingRoute
                                ? const SizedBox(
                                    width: 24,
                                    height: 24,
                                    child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.amber),
                                  )
                                : const Icon(Icons.turn_right, color: Color(0xFF4ADE80), size: 28),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    hudHeaderTitle,
                                    style: const TextStyle(
                                      color: Colors.white,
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
                                    style: const TextStyle(color: Colors.white70, fontSize: 11.5),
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
                                    color: const Color(0xFF1E293B),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: Colors.lightBlueAccent.withValues(alpha: 0.45)),
                                  ),
                                  child: const Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.map_outlined, color: Colors.lightBlueAccent, size: 14),
                                          SizedBox(width: 4),
                                          Text(
                                            'Google Maps',
                                            style: TextStyle(
                                              color: Colors.lightBlueAccent,
                                              fontSize: 11,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ],
                                      ),
                                      Text(
                                        'Solo ref. urbana',
                                        style: TextStyle(color: Colors.white54, fontSize: 9),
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
                                  style: const TextStyle(color: Colors.white, fontSize: 12),
                                  decoration: InputDecoration(
                                    hintText: 'Buscar...',
                                    hintStyle: const TextStyle(color: Colors.white38, fontSize: 11.5),
                                    prefixIcon: IconButton(
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(),
                                      icon: const Icon(Icons.search, color: Colors.white70, size: 16),
                                      onPressed: () => _searchAlternativeRoute(_altSearchController.text),
                                    ),
                                    filled: true,
                                    fillColor: const Color(0xFF1E2634),
                                    contentPadding: EdgeInsets.zero,
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10),
                                      borderSide: BorderSide.none,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                              decoration: BoxDecoration(
                                color: isT2Active
                                    ? const Color(0xFF2D1F0D)
                                    : const Color(0xFF132A2E),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: isT2Active
                                      ? const Color(0xFFFF9800)
                                      : const Color(0xFF2DD4BF),
                                ),
                              ),
                              child: Text(
                                hasClientStop ? (isT2Active ? 'T2' : 'T1') : 'T1',
                                style: TextStyle(
                                  color: isT2Active
                                      ? const Color(0xFFFFB74D)
                                      : const Color(0xFF5EEAD4),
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
                              color: const Color(0xFF1E2634),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: Colors.amberAccent.withValues(alpha: 0.4)),
                            ),
                            child: Row(
                              children: [
                                const SizedBox(
                                  width: 12,
                                  height: 12,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.amberAccent),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    _geocodingStatus.isNotEmpty
                                        ? _geocodingStatus
                                        : 'Geocodificando paradas...',
                                    style: const TextStyle(color: Colors.white70, fontSize: 11),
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
                          color: Colors.amber.shade900.withValues(alpha: 0.92),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.amberAccent),
                        ),
                        child: const Row(
                          children: [
                            Icon(Icons.wifi_off, color: Colors.amberAccent, size: 16),
                            SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Sin ruta vial; usando línea directa. Toca para reintentar',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            Icon(Icons.refresh, color: Colors.amberAccent, size: 16),
                          ],
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 6),
                  // Misión Segmentada T1: Vacío -> T2: Cargado (o directo 2 nodos)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF141B26).withValues(alpha: 0.90),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: hasClientStop
                        ? Row(
                            children: [
                              Expanded(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                                  decoration: BoxDecoration(
                                    color: !isT2Active ? const Color(0xFF2D1F0D) : const Color(0xFF132A2E),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: !isT2Active
                                          ? const Color(0xFFFF9800)
                                          : const Color(0xFF2DD4BF).withValues(alpha: 0.5),
                                    ),
                                  ),
                                  child: Text(
                                    'T1: Vacío ($activeClientLabel)',
                                    style: TextStyle(
                                      color: !isT2Active ? const Color(0xFFFFB74D) : const Color(0xFF5EEAD4),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                              const Padding(
                                padding: EdgeInsets.symmetric(horizontal: 6),
                                child: Icon(Icons.chevron_right, color: Colors.white38, size: 16),
                              ),
                              Expanded(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                                  decoration: BoxDecoration(
                                    color: isT2Active ? const Color(0xFF2D1F0D) : const Color(0xFF1E2430),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: isT2Active ? const Color(0xFFFF9800) : Colors.white12,
                                    ),
                                  ),
                                  child: Text(
                                    'T2: Cargado (${widget.destinationName.trim()})',
                                    style: TextStyle(
                                      color: isT2Active ? const Color(0xFFFFB74D) : Colors.white70,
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
                              color: const Color(0xFF2D1F0D),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: const Color(0xFFFF9800)),
                            ),
                            child: Text(
                              'Ruta Directa: ${widget.destinationName.trim()}',
                              style: const TextStyle(
                                color: Color(0xFFFFB74D),
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ),

          // 3. Botones Laterales Derechos (Chips glassmórficos compactos)
          Positioned(
            right: 12,
            bottom: 225,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                _sideFab(Icons.my_location, _followTruck ? Colors.amber : Colors.white, _centerOnTruck, 'Centrar'),
                const SizedBox(height: 6),
                _pillButton(
                  Icons.layers_outlined,
                  _is3DMode ? '3D' : '2D',
                  _is3DMode ? Colors.amberAccent : Colors.white70,
                  _toggle2D3D,
                ),
                const SizedBox(height: 6),
                _pillButton(Icons.explore_outlined, 'Ruta completa', Colors.cyanAccent, _fitOverview),
                const SizedBox(height: 6),
                _pillButton(Icons.route, 'Rutas oficiales', Colors.greenAccent, _showSavedRoutesSheet),
                const SizedBox(height: 6),
                _sideFab(
                  _isMuted ? Icons.volume_off : Icons.volume_up,
                  _isMuted ? Colors.redAccent : Colors.white,
                  _toggleMute,
                  _isMuted ? 'Silenciado' : 'Audio',
                ),
                const SizedBox(height: 6),
                _pillButton(Icons.warning_amber_rounded, 'Incidencia', Colors.redAccent, _showIncidentSheet),
              ],
            ),
          ),

          // 4. Bottom Sheet Deslizable (Control del Viaje)
          DraggableScrollableSheet(
            initialChildSize: 0.25,
            minChildSize: 0.18,
            maxChildSize: 0.45,
            builder: (context, scrollController) {
              return Container(
                decoration: const BoxDecoration(
                  color: Color(0xFF141B26),
                  borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
                  border: Border(top: BorderSide(color: Colors.white12)),
                ),
                child: ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                  children: [
                    Center(
                      child: Container(
                        width: 38,
                        height: 4,
                        decoration: BoxDecoration(
                          color: Colors.white24,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: const Color(0xFF4ADE80).withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: const Color(0xFF4ADE80).withValues(alpha: 0.65)),
                            ),
                            child: const Text(
                              'GPS Actual',
                              style: TextStyle(color: Color(0xFF4ADE80), fontSize: 11, fontWeight: FontWeight.bold),
                            ),
                          ),
                          for (int i = 0; i < _clientStops.length; i++) ...[
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 4),
                              child: Icon(Icons.arrow_forward, color: Colors.white38, size: 14),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: (!isT2Active && i == _activeStopIndex)
                                    ? const Color(0xFFFF9800).withValues(alpha: 0.22)
                                    : (isT2Active || i < _activeStopIndex)
                                        ? const Color(0xFF4ADE80).withValues(alpha: 0.12)
                                        : const Color(0xFF00E5FF).withValues(alpha: 0.10),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: (!isT2Active && i == _activeStopIndex)
                                      ? const Color(0xFFFF9800)
                                      : (isT2Active || i < _activeStopIndex)
                                          ? const Color(0xFF4ADE80)
                                          : const Color(0xFF00E5FF).withValues(alpha: 0.55),
                                ),
                              ),
                              child: Text(
                                _clientStops.length > 1
                                    ? '${_clientStops[i].name} (${i + 1}/${_clientStops.length})'
                                    : _clientStops[i].name,
                                style: TextStyle(
                                  color: (!isT2Active && i == _activeStopIndex)
                                      ? const Color(0xFFFFB74D)
                                      : (isT2Active || i < _activeStopIndex)
                                          ? const Color(0xFF4ADE80)
                                          : const Color(0xFF67E8F9),
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                          if (hasClientStop && _clientStops.isEmpty && activeClientLabel.isNotEmpty) ...[
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 4),
                              child: Icon(Icons.arrow_forward, color: Colors.white38, size: 14),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: !isT2Active
                                    ? const Color(0xFFFF9800).withValues(alpha: 0.22)
                                    : const Color(0xFF4ADE80).withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: !isT2Active ? const Color(0xFFFF9800) : const Color(0xFF4ADE80),
                                ),
                              ),
                              child: Text(
                                activeClientLabel,
                                style: TextStyle(
                                  color: !isT2Active ? const Color(0xFFFFB74D) : const Color(0xFF4ADE80),
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                          if (widget.destinationName.trim().isNotEmpty) ...[
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 4),
                              child: Icon(Icons.arrow_forward, color: Colors.white38, size: 14),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: (!hasClientStop || isT2Active)
                                    ? const Color(0xFFFF9800).withValues(alpha: 0.22)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: (!hasClientStop || isT2Active)
                                      ? const Color(0xFFFF9800)
                                      : Colors.white24,
                                ),
                              ),
                              child: Text(
                                widget.destinationName.trim(),
                                style: TextStyle(
                                  color: (!hasClientStop || isT2Active)
                                      ? const Color(0xFFFFB74D)
                                      : Colors.white60,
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
                      style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (_isOfficialRoute)
                      const Padding(
                        padding: EdgeInsets.only(top: 2),
                        child: Text('Ruta Oficial Homologada', style: TextStyle(color: Color(0xFF4ADE80), fontSize: 11)),
                      ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: ElevatedButton.icon(
                            onPressed: _advanceWaypoint,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF2563EB),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            icon: const Icon(Icons.fast_forward, size: 18),
                            label: Text(
                              hasMoreClientStops
                                  ? 'SIGUIENTE PARADA (${_activeStopIndex + 1}/${_clientStops.length})'
                                  : 'AVANZAR HITO',
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        OutlinedButton(
                          onPressed: widget.onOpenDetails ?? () => Navigator.pop(context),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white70,
                            side: const BorderSide(color: Colors.white24),
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          child: const Text('Detalles', style: TextStyle(fontSize: 12)),
                        ),
                      ],
                    ),
                  ],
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
    return Tooltip(
      message: tooltip,
      child: Material(
        color: const Color(0xFF141B26).withValues(alpha: 0.82),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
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
    return Material(
      color: const Color(0xFF141B26).withValues(alpha: 0.82),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: accent.withValues(alpha: 0.30)),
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
                  style: const TextStyle(
                    color: Colors.white,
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
