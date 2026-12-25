import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';
import 'package:uuid/uuid.dart';
import 'package:bitacora/core/auth/admin_cabin_access_policy.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import '../../../../core/utils/chilean_financial_calculator.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../../core/widgets/heirlog_date_picker.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../trips/domain/models/shift_model.dart';
import '../../../trips/domain/models/trip_milestone.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../../trips/domain/models/vehicle_spec_catalog.dart';
import '../../../trips/domain/services/container_validator.dart';
import '../../../trips/domain/services/mop_compliance_service.dart';
import '../../../trips/presentation/widgets/axle_schematic_widget.dart';
import '../../../trips/presentation/providers/trip_provider.dart';
import '../../domain/models/client_tariff_model.dart';
import '../../domain/models/company_config_model.dart';
import '../../domain/models/infraestructura_vial_model.dart';
import '../../domain/services/dispatch_availability_service.dart';
import '../../domain/services/dispatch_toll_estimator_service.dart';
import '../../domain/services/route_tariff_capture_service.dart';
import '../providers/admin_provider.dart';
import '../providers/dispatch_draft_provider.dart';
import '../widgets/control_tower_view.dart';
import '../widgets/admin_responsive_header.dart';
import '../widgets/dispatch_route_tariff_selector.dart';
import '../widgets/web_finalize_trip_dialog.dart';

/// Resultado cacheable de una consulta OSRM real por carretera.
class OsrmRouteResult {
  final List<LatLng> points;
  final double distanceKm;
  final double durationMinutes;

  const OsrmRouteResult({
    required this.points,
    required this.distanceKm,
    required this.durationMinutes,
  });
}

/// Resultado de estimación automática de KM y tiempo en Despacho Central.
class DispatchKmEstimate {
  final double distanceKm;
  final double durationMinutes;
  final String source; // 'Tarifario' | 'Ruta Oficial' | 'Geocercas Est.' | 'Manual'
  final int legsCount;
  final List<String> missingNodes;

  const DispatchKmEstimate({
    required this.distanceKm,
    required this.durationMinutes,
    required this.source,
    this.legsCount = 0,
    this.missingNodes = const [],
  });
}

/// Motor puro (testeable sin UI/Firebase) para cascada automática de KM:
/// Nivel 1: Tarifario -> Nivel 2: Rutas Oficiales (directo/inverso) -> Nivel 3: Geocercas (Haversine x 1.25).
class DispatchKmCascadeCalculator {
  static String normalizePlace(String raw) {
    return raw
        .trim()
        .toLowerCase()
        .replaceAll('á', 'a')
        .replaceAll('à', 'a')
        .replaceAll('ä', 'a')
        .replaceAll('é', 'e')
        .replaceAll('è', 'e')
        .replaceAll('ë', 'e')
        .replaceAll('í', 'i')
        .replaceAll('ì', 'i')
        .replaceAll('ï', 'i')
        .replaceAll('ó', 'o')
        .replaceAll('ò', 'o')
        .replaceAll('ö', 'o')
        .replaceAll('ú', 'u')
        .replaceAll('ù', 'u')
        .replaceAll('ü', 'u')
        .replaceAll('ñ', 'n')
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .toUpperCase();
  }

  /// Parsea `assets/data/clientes_geocercas.csv` (`cliente,latitud,longitud,confianza`).
  static Map<String, ({double lat, double lng})> parseClientesGeocercasCsv(String rawCsv) {
    final result = <String, ({double lat, double lng})>{};
    final lines = rawCsv.split(RegExp(r'\r?\n'));
    for (int i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;
      if (i == 0 && line.toLowerCase().startsWith('cliente')) continue;
      final parts = line.split(',');
      if (parts.length < 3) continue;
      final name = normalizePlace(parts[0]);
      final lat = double.tryParse(parts[1].trim());
      final lng = double.tryParse(parts[2].trim());
      if (name.isNotEmpty && lat != null && lng != null) {
        result[name] = (lat: lat, lng: lng);
      }
    }
    return result;
  }

  /// Construye la secuencia de nodos eliminando únicamente duplicados consecutivos
  /// para preservar viajes ida y vuelta (`A -> B -> A`).
  static List<String> buildLegNodes({
    required String origin,
    required String clientPlanta,
    List<String> intermediateStops = const [],
    required String destination,
  }) {
    final raw = <String>[origin, clientPlanta, ...intermediateStops, destination];
    final nodes = <String>[];
    for (final item in raw) {
      final clean = item.trim();
      if (clean.isEmpty) continue;
      if (nodes.isEmpty || normalizePlace(nodes.last) != normalizePlace(clean)) {
        nodes.add(clean);
      }
    }
    return nodes;
  }

  static double haversineKm(double lat1, double lng1, double lat2, double lng2) {
    const earthRadiusKm = 6371.0;
    final dLat = (lat2 - lat1) * math.pi / 180.0;
    final dLng = (lng2 - lng1) * math.pi / 180.0;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1 * math.pi / 180.0) *
            math.cos(lat2 * math.pi / 180.0) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return earthRadiusKm * c;
  }

  static const Set<String> _stopWords = {'DE', 'LA', 'EL', 'LOS', 'LAS', 'EN', 'DEL', 'PLANTA', 'TERMINAL'};

  /// Coincidencia flexible en 3 pasos:
  /// (a) exacta normalizada, (b) contención mutua, (c) intersección de palabras clave.
  static ({double lat, double lng})? findGeofenceCoord(
    String place,
    Map<String, ({double lat, double lng})> geofenceCoords,
  ) {
    final norm = normalizePlace(place);
    if (norm.isEmpty || geofenceCoords.isEmpty) return null;

    // Paso (a): exacta normalizada
    if (geofenceCoords.containsKey(norm)) return geofenceCoords[norm];

    // Paso (b): contención (a.contains(b) o b.contains(a))
    for (final entry in geofenceCoords.entries) {
      if (entry.key.contains(norm) || norm.contains(entry.key)) {
        return entry.value;
      }
    }

    // Paso (c): intersección de palabras clave significativas
    final queryTokens = norm
        .split(' ')
        .where((t) => t.length >= 3 && !_stopWords.contains(t))
        .toSet();
    if (queryTokens.isEmpty) return null;

    ({double lat, double lng})? bestMatch;
    int bestScore = 0;

    for (final entry in geofenceCoords.entries) {
      final entryTokens = entry.key
          .split(' ')
          .where((t) => t.length >= 3 && !_stopWords.contains(t))
          .toSet();
      if (entryTokens.isEmpty) continue;
      final shared = queryTokens.intersection(entryTokens).length;
      if (shared == 0) continue;
      final allQueryMatch = shared == queryTokens.length;
      final allEntryMatch = shared == entryTokens.length;
      if (allQueryMatch || allEntryMatch || shared >= 2) {
        final score = shared * 10 + (allQueryMatch ? 5 : 0);
        if (score > bestScore) {
          bestScore = score;
          bestMatch = entry.value;
        }
      }
    }
    return bestMatch;
  }

  /// Construye una firma determinista de la secuencia de coordenadas resueltas para detectar cambios de ruta.
  static String buildCoordsKey(
    List<String> nodes,
    Map<String, ({double lat, double lng})> geofenceCoords,
  ) {
    final parts = <String>[];
    for (final n in nodes) {
      final c = findGeofenceCoord(n, geofenceCoords);
      if (c != null) {
        parts.add('${c.lng.toStringAsFixed(5)},${c.lat.toStringAsFixed(5)}');
      }
    }
    return parts.join(';');
  }

  /// Parsea respuesta GeoJSON de OSRM (`routes[0].geometry.coordinates`, `distance`, `duration`).
  static OsrmRouteResult? parseOsrmGeoJson(Map<String, dynamic> json) {
    final routes = json['routes'] as List?;
    if (routes == null || routes.isEmpty) return null;
    final first = routes.first;
    if (first is! Map) return null;
    final distanceM = (first['distance'] as num?)?.toDouble() ?? 0.0;
    final durationS = (first['duration'] as num?)?.toDouble() ?? 0.0;
    final geometry = first['geometry'];
    final rawCoords = (geometry is Map ? geometry['coordinates'] : null) as List?;
    if (rawCoords == null || rawCoords.length < 2) return null;

    final points = <LatLng>[];
    for (final c in rawCoords) {
      if (c is List && c.length >= 2) {
        final lng = (c[0] as num?)?.toDouble();
        final lat = (c[1] as num?)?.toDouble();
        if (lat != null && lng != null) {
          points.add(LatLng(lat, lng));
        }
      }
    }
    if (points.length < 2 || distanceM <= 0) return null;
    return OsrmRouteResult(
      points: points,
      distanceKm: double.parse((distanceM / 1000.0).toStringAsFixed(1)),
      durationMinutes: double.parse((durationS / 60.0).toStringAsFixed(0)),
    );
  }

  /// Combina marcadores que comparten la misma coordenada (ej. ida y vuelta `1/3`).
  static List<({String badge, String tooltip, LatLng point})> mergeRoundTripMarkers(
    List<({int number, String label, LatLng point})> stops,
  ) {
    final grouped = <String, List<({int number, String label, LatLng point})>>{};
    final order = <String>[];
    for (final s in stops) {
      final key = '${s.point.latitude.toStringAsFixed(3)},${s.point.longitude.toStringAsFixed(3)}';
      if (!grouped.containsKey(key)) {
        grouped[key] = [];
        order.add(key);
      }
      grouped[key]!.add(s);
    }
    return order.map((key) {
      final list = grouped[key]!;
      return (
        badge: list.map((e) => '${e.number}').join('/'),
        tooltip: list.map((e) => '${e.number}. ${e.label}').join(' / '),
        point: list.first.point,
      );
    }).toList();
  }

  /// Indica si todas las piernas del corredor ya cuentan con `points` en `rutas_oficiales`.
  static bool hasFullOfficialGeometry({
    required List<String> nodes,
    required List<Map<String, dynamic>> officialRoutes,
  }) {
    if (nodes.length < 2) return false;
    for (int i = 0; i < nodes.length - 1; i++) {
      final a = normalizePlace(nodes[i]);
      final b = normalizePlace(nodes[i + 1]);
      if (a == b) continue;
      bool found = false;
      for (final r in officialRoutes) {
        final rOrig = normalizePlace((r['originName'] ?? '').toString());
        final rDest = normalizePlace((r['destinationName'] ?? '').toString());
        final rawPts = (r['points'] as List?) ?? const [];
        if (rawPts.length >= 2 && ((rOrig == a && rDest == b) || (rOrig == b && rDest == a))) {
          found = true;
          break;
        }
      }
      if (!found) return false;
    }
    return true;
  }

  /// Extrae puntos de polilínea para el mini mapa del corredor combinando rutas oficiales y geocercas.
  static List<LatLng> buildCorridorPolylinePoints({
    required List<String> nodes,
    required List<Map<String, dynamic>> officialRoutes,
    required Map<String, ({double lat, double lng})> geofenceCoords,
  }) {
    final polyline = <LatLng>[];
    for (int i = 0; i < nodes.length - 1; i++) {
      final a = normalizePlace(nodes[i]);
      final b = normalizePlace(nodes[i + 1]);
      if (a == b) continue;

      List<LatLng>? officialSeg;
      for (final r in officialRoutes) {
        final rOrig = normalizePlace((r['originName'] ?? '').toString());
        final rDest = normalizePlace((r['destinationName'] ?? '').toString());
        final rawPts = (r['points'] as List?) ?? const [];
        if (rawPts.length < 2) continue;
        final isDirect = rOrig == a && rDest == b;
        final isReverse = rOrig == b && rDest == a;
        if (isDirect || isReverse) {
          final parsed = rawPts
              .whereType<Map>()
              .map((m) {
                final lat = (m['lat'] as num?)?.toDouble();
                final lng = (m['lng'] as num?)?.toDouble();
                return (lat != null && lng != null) ? LatLng(lat, lng) : null;
              })
              .whereType<LatLng>()
              .toList();
          if (parsed.length >= 2) {
            officialSeg = isReverse ? parsed.reversed.toList() : parsed;
            break;
          }
        }
      }

      if (officialSeg != null) {
        polyline.addAll(officialSeg);
      } else {
        final coordA = findGeofenceCoord(nodes[i], geofenceCoords);
        final coordB = findGeofenceCoord(nodes[i + 1], geofenceCoords);
        if (coordA != null && coordB != null) {
          polyline.add(LatLng(coordA.lat, coordA.lng));
          polyline.add(LatLng(coordB.lat, coordB.lng));
        }
      }
    }
    return polyline;
  }

  static DispatchKmEstimate? computeCascade({
    required double? tramoKmEstimados,
    required List<String> nodes,
    required List<Map<String, dynamic>> officialRoutes,
    required Map<String, ({double lat, double lng})> geofenceCoords,
    double roadFactor = 1.25,
  }) {
    // Nivel 1: Tarifario contratado
    if (tramoKmEstimados != null && tramoKmEstimados > 0) {
      return DispatchKmEstimate(
        distanceKm: tramoKmEstimados,
        durationMinutes: tramoKmEstimados, // ~60 km/h
        source: 'Tarifario',
        legsCount: nodes.length > 1 ? nodes.length - 1 : 1,
      );
    }

    if (nodes.length < 2) return null;

    double totalKm = 0.0;
    double totalMins = 0.0;
    int resolvedLegs = 0;
    bool usedOfficial = false;
    bool usedGeofence = false;
    final missing = <String>{};

    for (int i = 0; i < nodes.length - 1; i++) {
      final rawA = nodes[i];
      final rawB = nodes[i + 1];
      final a = normalizePlace(rawA);
      final b = normalizePlace(rawB);
      if (a == b) continue;

      // Nivel 2: Ruta Oficial (directa A->B o inversa B->A)
      double? legKm;
      double? legMins;
      for (final r in officialRoutes) {
        final rOrig = normalizePlace((r['originName'] ?? '').toString());
        final rDest = normalizePlace((r['destinationName'] ?? '').toString());
        final km = (r['distanceKm'] as num?)?.toDouble() ?? 0.0;
        if (km <= 0) continue;
        if ((rOrig == a && rDest == b) || (rOrig == b && rDest == a)) {
          legKm = km;
          final mins = (r['durationMinutes'] as num?)?.toDouble() ?? 0.0;
          legMins = mins > 0 ? mins : km;
          usedOfficial = true;
          break;
        }
      }

      // Nivel 3: Geocercas (Haversine x 1.25)
      if (legKm == null) {
        final coordA = findGeofenceCoord(rawA, geofenceCoords);
        final coordB = findGeofenceCoord(rawB, geofenceCoords);
        if (coordA == null) missing.add(rawA);
        if (coordB == null) missing.add(rawB);
        if (coordA != null && coordB != null) {
          final rawKm = haversineKm(coordA.lat, coordA.lng, coordB.lat, coordB.lng);
          if (rawKm > 0) {
            legKm = rawKm * roadFactor;
            legMins = legKm; // ~60 km/h
            usedGeofence = true;
          }
        }
      }

      if (legKm != null && legKm > 0) {
        totalKm += legKm;
        totalMins += legMins ?? legKm;
        resolvedLegs++;
      }
    }

    if (totalKm <= 0) {
      return DispatchKmEstimate(
        distanceKm: 0.0,
        durationMinutes: 0.0,
        source: 'Manual',
        legsCount: 0,
        missingNodes: missing.toList(),
      );
    }

    final source = usedGeofence
        ? 'Geocercas Est.'
        : (usedOfficial ? 'Ruta Oficial' : 'Manual');
    return DispatchKmEstimate(
      distanceKm: double.parse(totalKm.toStringAsFixed(1)),
      durationMinutes: double.parse(totalMins.toStringAsFixed(0)),
      source: source,
      legsCount: resolvedLegs,
      missingNodes: missing.toList(),
    );
  }
}

enum _RightColumnSection { both, mapOnly, scheduleOnly }

class DispatchCentralView extends ConsumerStatefulWidget {
  final VoidCallback? onOpenControlTower;

  const DispatchCentralView({
    super.key,
    this.onOpenControlTower,
  });

  @override
  ConsumerState<DispatchCentralView> createState() => _DispatchCentralViewState();
}

class _DispatchCentralViewState extends ConsumerState<DispatchCentralView> {
  int _leftTab = 0; // 0 = Camiones, 1 = Conductores
  int _rightPanelTab = 0; // 0 = Cronograma Diario, 1 = Borradores
  bool _showFleetPanel = false;
  int _mobileDispatchTab = 0; // 0 = Asignar, 1 = Mapa, 2 = Cronograma (< 900 px)
  String? _editingDraftTripId;
  String _tipoOperacion = 'importacion'; // 'importacion' | 'exportacion' | 'carga_general'
  DateTime _fechaProgramada = DateTime.now();
  DateTime _scheduleDate = DateTime.now();
  String _turnFilter = 'todos'; // 'todos' | 'am' | 'pm' | 'noche'

  String? _selectedClientId;
  String? _selectedTramoId;
  String? _selectedDriverId;
  String? _selectedTractorPlate;
  String? _selectedTrailerPlate;
  double? _tramoComisionFija;
  String _pesoTipo = MopComplianceService.pesoTipoNeto; // 'neto' | 'vgm' (CNT-029)
  String? _tipoContenedor; // Ej: "40' Reefer", "20' Dry" (CNT-029)
  bool _incluyeGenset = false;

  final _originCtrl = TextEditingController();
  final _clientPlantaCtrl = TextEditingController();
  final _destinationCtrl = TextEditingController();
  final _containerCtrl = TextEditingController();
  final _guideCtrl = TextEditingController();
  final _osNumberCtrl = TextEditingController();
  String _billingType = TripModel.billingTypeOs;
  bool _documentosPendientes = false;
  bool _saveManualAsTramo = false;
  final _tarifaCtrl = TextEditingController();
  final _pesoCargaCtrl = TextEditingController();
  final _kmEstimadosCtrl = TextEditingController();
  final _peajesEstCtrl = TextEditingController();
  final _dieselRefCtrl = TextEditingController();
  final _horasAuxCtrl = TextEditingController();
  bool _dieselInitDone = false;
  List<Map<String, dynamic>> _officialRoutes = const [];
  List<PuntoInfraestructuraModel> _tollPlazas = const [];
  Map<String, ({double lat, double lng})> _geofenceCoords = const {};
  List<String> _knownGeofenceNames = const [];
  List<String> _tenantPlaceSuggestions = const [];
  static const int _maxOsrmCacheEntries = 50;
  final LinkedHashMap<String, OsrmRouteResult> _osrmCache = LinkedHashMap<String, OsrmRouteResult>();
  List<LatLng> _osrmActivePoints = const [];
  String? _osrmActiveKey;
  String? _lastRoutedCoordsKey;
  String? _manualKmCoordsKey;
  String? _manualPeajesCoordsKey;
  String _peajesSourceLabel = 'Manual';
  double? _selectedTramoPeajesEstimados;
  Timer? _routeDebounceTimer;
  int _routeRequestSeq = 0;
  String _kmSourceLabel = 'Manual';
  double? _estimatedDurationMinutes;
  double? _selectedTramoKmEstimados;
  String? _loadedOfficialRoutesEmpresa;
  bool _isLoadingOfficialRoutes = false;
  String? _loadingOfficialRoutesEmpresa;
  bool _isRecalculatingKm = false;
  final List<TextEditingController> _paradaCtrls = [];

  bool _isSubmitting = false;
  bool _hasCustomDate = false;
  bool _hasCustomDiesel = false;
  bool _isHydratingDraft = false;
  bool _userTouchedForm = false;
  bool _pendingRouteRestore = false;
  int _formVersion = 0;
  String? _hydratedUserKey;
  String _draftEmpresaId = '';
  String _draftUid = '';
  DispatchDraftNotifier? _draftNotifier;
  final _clp = NumberFormat('#,##0', 'es_CL');

  void _syncAvailabilityMonth(DateTime refDate) {
    ref.read(dispatchAvailabilityMonthProvider.notifier).setMonth(refDate);
  }

  @override
  void initState() {
    super.initState();
    _draftNotifier = ref.read(dispatchDraftProvider.notifier);
    for (final c in [
      _originCtrl,
      _clientPlantaCtrl,
      _destinationCtrl,
      _containerCtrl,
      _guideCtrl,
      _osNumberCtrl,
      _tarifaCtrl,
      _pesoCargaCtrl,
      _kmEstimadosCtrl,
      _peajesEstCtrl,
      _dieselRefCtrl,
      _horasAuxCtrl,
    ]) {
      c.addListener(_onFormControllerChanged);
    }
  }

  void _onFormControllerChanged() {
    if (_isHydratingDraft) return;
    _userTouchedForm = true;
    _syncDraftToProvider();
  }

  DispatchDraftState _buildCurrentDraftState() {
    final isContainerOp = _tipoOperacion != TripModel.opCargaGeneral;
    return DispatchDraftState(
      tipoOperacion: _tipoOperacion,
      selectedClientId: _selectedClientId,
      selectedTariffId: _selectedTramoId,
      origin: _originCtrl.text,
      client: _clientPlantaCtrl.text,
      destination: _destinationCtrl.text,
      intermediateStops: _paradaCtrls.map((c) => c.text).toList(),
      containerNumber: isContainerOp ? _containerCtrl.text : '',
      guideNumber: _guideCtrl.text,
      osNumber: _osNumberCtrl.text,
      billingType: _billingType,
      pesoTipo: isContainerOp ? _pesoTipo : MopComplianceService.pesoTipoNeto,
      tipoContenedor: isContainerOp ? _tipoContenedor : null,
      incluyeGenset: isContainerOp && _incluyeGenset,
      documentosPendientes: _documentosPendientes,
      tarifaFlete: _tarifaCtrl.text,
      pesoCargaTon: _pesoCargaCtrl.text,
      fechaProgramadaIso: _hasCustomDate ? TripModel.serializeStartDate(_fechaProgramada) : null,
      hasCustomDate: _hasCustomDate,
      selectedDriverId: _selectedDriverId,
      selectedTractorPlate: _selectedTractorPlate,
      selectedTrailerPlate: _selectedTrailerPlate,
      kmEstimados: _kmEstimadosCtrl.text,
      kmSource: _kmSourceLabel,
      manualKmCoordsKey: _manualKmCoordsKey,
      peajesEstimados: _peajesEstCtrl.text,
      precioDiesel: _hasCustomDiesel ? _dieselRefCtrl.text : null,
      horasFrioGenset: _horasAuxCtrl.text,
    );
  }

  void _syncDraftToProvider() {
    if (_isHydratingDraft || _draftEmpresaId.isEmpty || _draftUid.isEmpty) return;
    _draftNotifier?.updateDraft(
      _buildCurrentDraftState(),
      idEmpresa: _draftEmpresaId,
      uid: _draftUid,
    );
  }

  void _ensureDraftHydrated({
    required String idEmpresa,
    required String uid,
    required CompanyConfigModel? config,
  }) {
    final userKey = DispatchDraftNotifier.storageKeyFor(idEmpresa, uid);
    _draftEmpresaId = idEmpresa;
    _draftUid = uid;
    _draftNotifier ??= ref.read(dispatchDraftProvider.notifier);

    if (_hydratedUserKey == userKey) return;
    _hydratedUserKey = userKey;
    _userTouchedForm = false;

    // SEC-015: delegar siempre a ensureHydrated(idEmpresa, uid) para detectar keyChanged al cambiar de cuenta/empresa
    Future.microtask(() async {
      final hydrated = await _draftNotifier!.ensureHydrated(
        idEmpresa: idEmpresa,
        uid: uid,
      );
      if (!mounted || _userTouchedForm || _hydratedUserKey != userKey) return;
      if (hydrated.hasUserData) {
        _applyDraftToControllers(hydrated, config: config);
      }
    });
  }

  void _applyDraftToControllers(
    DispatchDraftState draft, {
    CompanyConfigModel? config,
  }) {
    _isHydratingDraft = true;
    try {
      setState(() {
        _tipoOperacion = draft.tipoOperacion;
        _selectedClientId = draft.selectedClientId;
        _selectedTramoId = draft.selectedTariffId;
        _selectedDriverId = draft.selectedDriverId;
        _selectedTractorPlate = draft.selectedTractorPlate;
        _selectedTrailerPlate = draft.selectedTrailerPlate;
        _originCtrl.text = draft.origin;
        _clientPlantaCtrl.text = draft.client;
        _destinationCtrl.text = draft.destination;
        final isContainerOp = draft.tipoOperacion != TripModel.opCargaGeneral;
        _containerCtrl.text = isContainerOp ? draft.containerNumber : '';
        _guideCtrl.text = draft.guideNumber;
        _osNumberCtrl.text = draft.osNumber;
        _billingType = TripModel.billingTypesValidos.contains(draft.billingType)
            ? draft.billingType
            : TripModel.billingTypeOs;
        _pesoTipo = isContainerOp
            ? MopComplianceService.normalizePesoTipo(draft.pesoTipo)
            : MopComplianceService.pesoTipoNeto;
        _tipoContenedor = isContainerOp ? draft.tipoContenedor : null;
        _incluyeGenset = isContainerOp && draft.incluyeGenset;
        _documentosPendientes = draft.documentosPendientes;
        _tarifaCtrl.text = draft.tarifaFlete;
        _pesoCargaCtrl.text = draft.pesoCargaTon;
        _kmEstimadosCtrl.text = draft.kmEstimados;
        _kmSourceLabel = draft.kmSource;
        _manualKmCoordsKey = draft.manualKmCoordsKey;
        _peajesEstCtrl.text = draft.peajesEstimados;
        _horasAuxCtrl.text = draft.horasFrioGenset;

        if (draft.hasCustomDate && draft.fechaProgramadaIso != null) {
          final parsed = DateTime.tryParse(draft.fechaProgramadaIso!);
          if (parsed != null) {
            _fechaProgramada = parsed;
            _hasCustomDate = true;
            _syncAvailabilityMonth(parsed);
          }
        }
        if (draft.precioDiesel != null && draft.precioDiesel!.trim().isNotEmpty) {
          _dieselRefCtrl.text = draft.precioDiesel!;
          _dieselInitDone = true;
          _hasCustomDiesel = true;
        } else if (config != null && !_dieselInitDone) {
          _dieselRefCtrl.text = config.precioDieselNeto.toStringAsFixed(0);
          _dieselInitDone = true;
        }

        for (final c in _paradaCtrls) {
          c.removeListener(_onFormControllerChanged);
          c.dispose();
        }
        _paradaCtrls.clear();
        for (final stop in draft.intermediateStops) {
          final ctrl = TextEditingController(text: stop);
          ctrl.addListener(_onFormControllerChanged);
          _paradaCtrls.add(ctrl);
        }
        _formVersion++;
      });
    } finally {
      _isHydratingDraft = false;
    }

    final nodes = DispatchKmCascadeCalculator.buildLegNodes(
      origin: _originCtrl.text,
      clientPlanta: _clientPlantaCtrl.text,
      intermediateStops: _paradaCtrls.map((c) => c.text).toList(),
      destination: _destinationCtrl.text,
    );
    if (nodes.length >= 2) {
      if (_geofenceCoords.isNotEmpty) {
        _onRouteStopsChanged(immediate: true);
      } else {
        _pendingRouteRestore = true;
      }
    }
  }

  @override
  void dispose() {
    _draftNotifier?.flushPendingSave();
    _routeDebounceTimer?.cancel();
    for (final c in [
      _originCtrl,
      _clientPlantaCtrl,
      _destinationCtrl,
      _containerCtrl,
      _guideCtrl,
      _osNumberCtrl,
      _tarifaCtrl,
      _pesoCargaCtrl,
      _kmEstimadosCtrl,
      _peajesEstCtrl,
      _dieselRefCtrl,
      _horasAuxCtrl,
    ]) {
      c.removeListener(_onFormControllerChanged);
      c.dispose();
    }
    for (final c in _paradaCtrls) {
      c.removeListener(_onFormControllerChanged);
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _ensureOfficialRoutesLoaded(String idEmpresa, {bool forceReload = false}) async {
    if (idEmpresa.isEmpty) return;
    if (!forceReload &&
        (_loadedOfficialRoutesEmpresa == idEmpresa ||
            (_isLoadingOfficialRoutes && _loadingOfficialRoutesEmpresa == idEmpresa))) {
      return;
    }
    _isLoadingOfficialRoutes = true;
    _loadingOfficialRoutesEmpresa = idEmpresa;

    try {
      final coords = <String, ({double lat, double lng})>{};
      final displayNames = <String>{};
      List<Map<String, dynamic>> officialRoutes = _officialRoutes;
      List<PuntoInfraestructuraModel> tollPlazas = _tollPlazas;

      // 1) Catálogo privado CSV y puertos Biobío hardcodeados retirados (`SEC-012` / `B09B`):
      //    las sugerencias y coordenadas provienen exclusivamente de clientes, tarifario,
      //    rutas oficiales y telemetría del tenant (`idEmpresa`).

      // 2-3) Rutas Oficiales de la empresa e Infraestructura Vial vía AdminRepository (`ARQ-015`)
      try {
        final sources = await ref.read(adminRepositoryProvider).getDispatchRouteSources(idEmpresa);
        officialRoutes = sources.officialRoutes;
        tollPlazas = DispatchTollEstimatorService.parseTollPlazasFromMaps(
          sources.infraestructuraPoints,
        );
        for (final r in officialRoutes) {
          for (final field in const ['originName', 'clientName', 'destinationName']) {
            final key = DispatchKmCascadeCalculator.normalizePlace((r[field] ?? '').toString());
            if (key.isNotEmpty) displayNames.add(key);
          }
          final rawPts = (r['points'] as List?) ?? const [];
          if (rawPts.length >= 2) {
            final firstPt = rawPts.first;
            final lastPt = rawPts.last;
            if (firstPt is Map) {
              final lat = (firstPt['lat'] as num?)?.toDouble();
              final lng = (firstPt['lng'] as num?)?.toDouble();
              final origKey = DispatchKmCascadeCalculator.normalizePlace((r['originName'] ?? '').toString());
              if (origKey.isNotEmpty && lat != null && lng != null) {
                coords.putIfAbsent(origKey, () => (lat: lat, lng: lng));
              }
            }
            if (lastPt is Map) {
              final lat = (lastPt['lat'] as num?)?.toDouble();
              final lng = (lastPt['lng'] as num?)?.toDouble();
              final destKey = DispatchKmCascadeCalculator.normalizePlace((r['destinationName'] ?? '').toString());
              if (destKey.isNotEmpty && lat != null && lng != null) {
                coords.putIfAbsent(destKey, () => (lat: lat, lng: lng));
              }
            }
          }
        }
        for (final d in sources.infraestructuraPoints) {
          final name = (d['nombre'] ?? d['name'] ?? '').toString();
          final lat = (d['lat'] as num?)?.toDouble() ?? (d['latitude'] as num?)?.toDouble();
          final lng = (d['lng'] as num?)?.toDouble() ?? (d['longitude'] as num?)?.toDouble();
          final key = DispatchKmCascadeCalculator.normalizePlace(name);
          if (key.isNotEmpty && lat != null && lng != null) {
            coords[key] = (lat: lat, lng: lng);
            displayNames.add(key);
          }
        }
      } catch (_) {}

      // 5) ModoGPS API (try/catch independiente + timeout 5s para evitar bloqueo por CORS en navegador)
      try {
        if (!mounted) return;
        final modoGeos = await ref
            .read(modoGpsServiceProvider)
            .fetchGeofences(idEmpresa: idEmpresa)
            .timeout(const Duration(seconds: 5), onTimeout: () => <GpsGeofence>[]);
        for (final g in modoGeos) {
          final key = DispatchKmCascadeCalculator.normalizePlace(g.name);
          if (key.isNotEmpty) {
            coords[key] = (lat: g.center.latitude, lng: g.center.longitude);
            displayNames.add(key);
          }
        }
      } catch (_) {}

      final sortedNames = displayNames.toList()..sort();
      if (!mounted) return;
      _loadedOfficialRoutesEmpresa = idEmpresa;
      setState(() {
        _officialRoutes = officialRoutes;
        _tollPlazas = tollPlazas;
        _geofenceCoords = coords;
        _knownGeofenceNames = sortedNames;
      });
      if (_pendingRouteRestore) {
        _pendingRouteRestore = false;
        _onRouteStopsChanged(immediate: true);
      } else {
        _syncCorridorTollsIfAutomatic();
      }
    } finally {
      if (_loadingOfficialRoutesEmpresa == idEmpresa) {
        _isLoadingOfficialRoutes = false;
        _loadingOfficialRoutesEmpresa = null;
      }
    }
  }

  VehicleModel? _findSelectedVehicleInMemory() {
    final plate = _selectedTractorPlate;
    if (plate == null || plate.trim().isEmpty) return null;
    final vehicles = ref.read(adminVehiclesProvider).value ?? const <VehicleModel>[];
    return vehicles
        .where((v) => v.isUnidadMotorizadaActiva && v.patente == plate)
        .firstOrNull;
  }

  ({
    List<String> rawNodes,
    List<({int number, String label, LatLng point})> resolvedStops,
    List<String> missingNodes,
    String currentCoordKey,
    bool hasOfficialGeom,
    bool isRealRoadPolyline,
    List<LatLng> corridorPolyline,
  }) _computeCorridorGeometry() {
    final rawNodes = DispatchKmCascadeCalculator.buildLegNodes(
      origin: _originCtrl.text,
      clientPlanta: _clientPlantaCtrl.text,
      intermediateStops: _paradaCtrls.map((c) => c.text).toList(),
      destination: _destinationCtrl.text,
    );
    final resolvedStops = <({int number, String label, LatLng point})>[];
    final missingNodes = <String>[];
    for (int i = 0; i < rawNodes.length; i++) {
      final coord = DispatchKmCascadeCalculator.findGeofenceCoord(rawNodes[i], _geofenceCoords);
      if (coord != null) {
        resolvedStops.add((number: i + 1, label: rawNodes[i], point: LatLng(coord.lat, coord.lng)));
      } else {
        missingNodes.add(rawNodes[i]);
      }
    }
    final currentCoordKey = resolvedStops
        .map((s) => '${s.point.longitude.toStringAsFixed(5)},${s.point.latitude.toStringAsFixed(5)}')
        .join(';');
    final hasOfficialGeom = DispatchKmCascadeCalculator.hasFullOfficialGeometry(
      nodes: rawNodes,
      officialRoutes: _officialRoutes,
    );
    final osrmPointsForCurrent = (_osrmActiveKey == currentCoordKey && _osrmActivePoints.length >= 2)
        ? _osrmActivePoints
        : (_osrmCache[currentCoordKey]?.points ?? const <LatLng>[]);

    final bool isRealRoadPolyline;
    final List<LatLng> corridorPolyline;
    if (resolvedStops.length < 2) {
      isRealRoadPolyline = false;
      corridorPolyline = const <LatLng>[];
    } else if (hasOfficialGeom) {
      isRealRoadPolyline = true;
      corridorPolyline = DispatchKmCascadeCalculator.buildCorridorPolylinePoints(
        nodes: rawNodes,
        officialRoutes: _officialRoutes,
        geofenceCoords: _geofenceCoords,
      );
    } else if (osrmPointsForCurrent.length >= 2) {
      isRealRoadPolyline = true;
      corridorPolyline = osrmPointsForCurrent;
    } else {
      isRealRoadPolyline = false;
      corridorPolyline = DispatchKmCascadeCalculator.buildCorridorPolylinePoints(
        nodes: rawNodes,
        officialRoutes: _officialRoutes,
        geofenceCoords: _geofenceCoords,
      );
    }

    return (
      rawNodes: rawNodes,
      resolvedStops: resolvedStops,
      missingNodes: missingNodes,
      currentCoordKey: currentCoordKey,
      hasOfficialGeom: hasOfficialGeom,
      isRealRoadPolyline: isRealRoadPolyline,
      corridorPolyline: corridorPolyline,
    );
  }

  /// Actualiza `Peajes Est. ($)` automáticamente desde el catálogo `infraestructura_vial` cuando
  /// hay geometría vial real y el usuario no bloqueó manualmente el monto ni el tramo trae peajes fijos.
  CorridorTollEstimate _syncCorridorTollsIfAutomatic({
    VehicleModel? vehicleOverride,
    bool forceAutoApply = false,
  }) {
    final geom = _computeCorridorGeometry();
    final vehicle = vehicleOverride ?? _findSelectedVehicleInMemory();
    final estimate = DispatchTollEstimatorService.estimateAlongCorridor(
      polyline: geom.corridorPolyline,
      tollPlazas: _tollPlazas,
      vehicle: vehicle,
      isRealRoadPolyline: geom.isRealRoadPolyline,
    );

    final hasTramoTolls =
        _selectedTramoPeajesEstimados != null && _selectedTramoPeajesEstimados! > 0;
    final isManualLocked =
        !forceAutoApply && _manualPeajesCoordsKey != null && _manualPeajesCoordsKey == geom.currentCoordKey;

    if (forceAutoApply || (!isManualLocked && !hasTramoTolls)) {
      if (estimate.hasTolls && estimate.totalEstimado > 0) {
        final nextText = estimate.totalEstimado.round().toString();
        if (_peajesEstCtrl.text != nextText || _peajesSourceLabel != 'Peajes Vial') {
          _isHydratingDraft = true;
          _peajesEstCtrl.text = nextText;
          _isHydratingDraft = false;
          _peajesSourceLabel = 'Peajes Vial';
          _syncDraftToProvider();
        }
      } else if (_peajesSourceLabel == 'Peajes Vial') {
        _isHydratingDraft = true;
        _peajesEstCtrl.clear();
        _isHydratingDraft = false;
        _peajesSourceLabel = 'Manual';
        _syncDraftToProvider();
      }
    }
    return estimate;
  }

  String _formatDecimalKm(double km) {
    final rounded1 = double.parse(km.toStringAsFixed(1));
    return ContractedRouteTariff.formatKmEstimados(rounded1);
  }

  DispatchKmEstimate? _recalculateKmCascade({double? overrideTramoKm}) {
    final nodes = DispatchKmCascadeCalculator.buildLegNodes(
      origin: _originCtrl.text,
      clientPlanta: _clientPlantaCtrl.text,
      intermediateStops: _paradaCtrls.map((c) => c.text).toList(),
      destination: _destinationCtrl.text,
    );
    final estimate = DispatchKmCascadeCalculator.computeCascade(
      tramoKmEstimados: overrideTramoKm ?? _selectedTramoKmEstimados,
      nodes: nodes,
      officialRoutes: _officialRoutes,
      geofenceCoords: _geofenceCoords,
    );
    if (estimate != null && estimate.distanceKm > 0) {
      _kmEstimadosCtrl.text = ContractedRouteTariff.formatKmEstimados(estimate.distanceKm);
      _kmSourceLabel = estimate.source;
      _estimatedDurationMinutes = estimate.durationMinutes;
    }
    return estimate;
  }

  Future<OsrmRouteResult?> _fetchOsrmRouteForNodes(
    List<String> nodes, {
    int? requestSeq,
  }) async {
    final coordString = DispatchKmCascadeCalculator.buildCoordsKey(nodes, _geofenceCoords);
    if (coordString.isEmpty || !coordString.contains(';')) return null;

    final cached = _osrmCache.remove(coordString);
    if (cached != null) {
      _osrmCache[coordString] = cached;
      if (mounted && (requestSeq == null || requestSeq == _routeRequestSeq)) {
        setState(() {
          _osrmActivePoints = cached.points;
          _osrmActiveKey = coordString;
        });
      }
      return cached;
    }

    try {
      final uri = Uri.parse(
        'https://router.project-osrm.org/route/v1/driving/$coordString?overview=simplified&geometries=geojson',
      );
      final resp = await http.get(uri).timeout(const Duration(seconds: 6));
      if (requestSeq != null && requestSeq != _routeRequestSeq) return null;
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map<String, dynamic>) {
          final parsed = DispatchKmCascadeCalculator.parseOsrmGeoJson(decoded);
          if (parsed != null) {
            if (_osrmCache.containsKey(coordString)) {
              _osrmCache.remove(coordString);
            } else if (_osrmCache.length >= _maxOsrmCacheEntries) {
              _osrmCache.remove(_osrmCache.keys.first);
            }
            _osrmCache[coordString] = parsed;
            if (mounted && (requestSeq == null || requestSeq == _routeRequestSeq)) {
              setState(() {
                _osrmActivePoints = parsed.points;
                _osrmActiveKey = coordString;
              });
            }
            return parsed;
          }
        }
      }
    } catch (_) {}
    return null;
  }

  /// Invalida de inmediato datos obsoletos cuando cambia la secuencia de paradas resueltas
  /// y dispara OSRM automáticamente (inmediato en selección/paradas o con debounce de 700 ms al tipear).
  void _onRouteStopsChanged({bool immediate = false, bool fromTramoSelection = false}) {
    final nodes = DispatchKmCascadeCalculator.buildLegNodes(
      origin: _originCtrl.text,
      clientPlanta: _clientPlantaCtrl.text,
      intermediateStops: _paradaCtrls.map((c) => c.text).toList(),
      destination: _destinationCtrl.text,
    );
    final newKey = DispatchKmCascadeCalculator.buildCoordsKey(nodes, _geofenceCoords);

    if (newKey == _lastRoutedCoordsKey) return;

    _routeDebounceTimer?.cancel();
    final seq = ++_routeRequestSeq;

    // 1) Invalidación inmediata de polilínea y KM de la ruta anterior
    _lastRoutedCoordsKey = newKey;
    _osrmActivePoints = const [];
    _osrmActiveKey = null;
    if (!fromTramoSelection) {
      _selectedTramoKmEstimados = null;
      _selectedTramoPeajesEstimados = null;
      if (_peajesSourceLabel == 'Tarifario') {
        _peajesSourceLabel = 'Manual';
      }
    }

    final allowAutoKm = _manualKmCoordsKey != newKey;
    final hasTwoStops = newKey.isNotEmpty && newKey.contains(';');

    if (allowAutoKm) {
      final localEstimate = DispatchKmCascadeCalculator.computeCascade(
        tramoKmEstimados: fromTramoSelection ? _selectedTramoKmEstimados : null,
        nodes: nodes,
        officialRoutes: _officialRoutes,
        geofenceCoords: _geofenceCoords,
      );
      if (localEstimate != null && localEstimate.distanceKm > 0) {
        _kmEstimadosCtrl.text = _formatDecimalKm(localEstimate.distanceKm);
        _kmSourceLabel = localEstimate.source;
        _estimatedDurationMinutes = localEstimate.durationMinutes;
      } else {
        _kmEstimadosCtrl.clear();
        _kmSourceLabel = 'Manual';
        _estimatedDurationMinutes = null;
      }
    }

    if (!hasTwoStops) {
      _isRecalculatingKm = false;
      _syncCorridorTollsIfAutomatic();
      return;
    }

    final hasOfficialGeom = DispatchKmCascadeCalculator.hasFullOfficialGeometry(
      nodes: nodes,
      officialRoutes: _officialRoutes,
    );
    if (hasOfficialGeom) {
      _isRecalculatingKm = false;
      _syncCorridorTollsIfAutomatic();
      return;
    }

    // 2) Hit inmediato en caché OSRM (0 ms, sin petición HTTP)
    final cached = _osrmCache[newKey];
    if (cached != null) {
      _osrmActivePoints = cached.points;
      _osrmActiveKey = newKey;
      _isRecalculatingKm = false;
      if (allowAutoKm && (!fromTramoSelection || _selectedTramoKmEstimados == null || _selectedTramoKmEstimados! <= 0)) {
        _kmEstimadosCtrl.text = _formatDecimalKm(cached.distanceKm);
        _kmSourceLabel = 'Ruta Vial (OSRM)';
      }
      _estimatedDurationMinutes = cached.durationMinutes;
      _syncCorridorTollsIfAutomatic();
      return;
    }

    // 3) Disparo OSRM automático (inmediato o con debounce 700 ms)
    void triggerOsrm() async {
      if (!mounted || seq != _routeRequestSeq) return;
      setState(() => _isRecalculatingKm = true);
      final osrmRes = await _fetchOsrmRouteForNodes(nodes, requestSeq: seq);
      if (!mounted || seq != _routeRequestSeq) return;
      setState(() {
        _isRecalculatingKm = false;
        if (osrmRes != null) {
          _estimatedDurationMinutes = osrmRes.durationMinutes;
          if (_manualKmCoordsKey != newKey &&
              (!fromTramoSelection || _selectedTramoKmEstimados == null || _selectedTramoKmEstimados! <= 0)) {
            _kmEstimadosCtrl.text = _formatDecimalKm(osrmRes.distanceKm);
            _kmSourceLabel = 'Ruta Vial (OSRM)';
          }
          _syncCorridorTollsIfAutomatic();
        }
      });
    }

    if (immediate) {
      triggerOsrm();
    } else {
      _routeDebounceTimer = Timer(const Duration(milliseconds: 700), triggerOsrm);
    }
  }

  Future<void> _handleRecalculateKmPressed(String idEmpresa) async {
    setState(() {
      _isRecalculatingKm = true;
      _kmSourceLabel = 'Calculando...';
    });
    try {
      if (_geofenceCoords.isEmpty) {
        await _ensureOfficialRoutesLoaded(idEmpresa, forceReload: true);
      }
      if (!mounted) return;

      final nodes = DispatchKmCascadeCalculator.buildLegNodes(
        origin: _originCtrl.text,
        clientPlanta: _clientPlantaCtrl.text,
        intermediateStops: _paradaCtrls.map((c) => c.text).toList(),
        destination: _destinationCtrl.text,
      );
      if (nodes.length < 2) {
        setState(() => _kmSourceLabel = 'Manual');
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Ingresa al menos 2 paradas distintas (ej. Origen y Destino) para calcular KM.'),
            backgroundColor: Colors.orange,
          ),
        );
        return;
      }

      // Intentar trazado vial real con OSRM si no hay geometría oficial completa
      _manualKmCoordsKey = null;
      _manualPeajesCoordsKey = null;
      final seq = ++_routeRequestSeq;
      _lastRoutedCoordsKey = DispatchKmCascadeCalculator.buildCoordsKey(nodes, _geofenceCoords);
      OsrmRouteResult? osrmRes;
      final hasOfficialGeom = DispatchKmCascadeCalculator.hasFullOfficialGeometry(
        nodes: nodes,
        officialRoutes: _officialRoutes,
      );
      if (!hasOfficialGeom) {
        osrmRes = await _fetchOsrmRouteForNodes(nodes, requestSeq: seq);
      }
      if (!mounted || seq != _routeRequestSeq) return;

      if (osrmRes != null && (_selectedTramoKmEstimados == null || _selectedTramoKmEstimados! <= 0)) {
        final missing = <String>[];
        for (final n in nodes) {
          if (DispatchKmCascadeCalculator.findGeofenceCoord(n, _geofenceCoords) == null) {
            missing.add(n);
          }
        }
        late CorridorTollEstimate tollEst;
        setState(() {
          _kmEstimadosCtrl.text = _formatDecimalKm(osrmRes!.distanceKm);
          _kmSourceLabel = 'Ruta Vial (OSRM)';
          _estimatedDurationMinutes = osrmRes.durationMinutes;
          tollEst = _syncCorridorTollsIfAutomatic(
            forceAutoApply: _selectedTramoPeajesEstimados == null || _selectedTramoPeajesEstimados! <= 0,
          );
        });
        final legsCount = nodes.length - 1;
        final legsText = legsCount == 1 ? '1 pierna' : '$legsCount piernas';
        final tollNote = tollEst.hasTolls
            ? ' · ${tollEst.passes.length} peaje(s): ${NumberUtils.formatClp(tollEst.totalEstimado)}'
            : '';
        final missingNote = missing.isNotEmpty ? ' · Sin coord.: ${missing.join(', ')}' : '';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'KM recalculados desde Ruta Vial (OSRM): ${_formatDecimalKm(osrmRes.distanceKm)} km ($legsText)$tollNote$missingNote',
            ),
            backgroundColor: const Color(0xFF059669),
          ),
        );
        return;
      }

      late final DispatchKmEstimate? estimate;
      late CorridorTollEstimate tollEst;
      setState(() {
        estimate = _recalculateKmCascade();
        if (osrmRes != null && osrmRes.durationMinutes > 0) {
          _estimatedDurationMinutes = osrmRes.durationMinutes;
        }
        if (estimate == null || estimate!.distanceKm <= 0) {
          _kmSourceLabel = 'Manual';
        }
        tollEst = _syncCorridorTollsIfAutomatic(
          forceAutoApply: _selectedTramoPeajesEstimados == null || _selectedTramoPeajesEstimados! <= 0,
        );
      });

      if (estimate != null && estimate!.distanceKm > 0) {
        final legsText = estimate!.legsCount == 1 ? '1 pierna' : '${estimate!.legsCount} piernas';
        final tollNote = tollEst.hasTolls
            ? ' · ${tollEst.passes.length} peaje(s): ${NumberUtils.formatClp(tollEst.totalEstimado)}'
            : '';
        final missingNote = estimate!.missingNodes.isNotEmpty
            ? ' · Sin coord.: ${estimate!.missingNodes.join(', ')}'
            : '';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'KM recalculados desde ${estimate!.source}: ${_formatDecimalKm(estimate!.distanceKm)} km ($legsText)$tollNote$missingNote',
            ),
            backgroundColor: const Color(0xFF059669),
          ),
        );
      } else {
        final missing = estimate?.missingNodes ?? nodes;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'No se encontraron coordenadas para: ${missing.join(', ')}. Puedes guardarlo en el tramo o elegir una geocerca conocida.',
            ),
            backgroundColor: Colors.orange.shade800,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isRecalculatingKm = false);
    }
  }

  void _applyTramo(ClientTariffModel client, ContractedRouteTariff tramo) {
    setState(() {
      _selectedClientId = client.id;
      _selectedTramoId = tramo.id;
      _saveManualAsTramo = false;
      _tipoOperacion = tramo.tipoOperacion;
      _originCtrl.text = tramo.origen;
      _clientPlantaCtrl.text = tramo.clientePlanta.isNotEmpty ? tramo.clientePlanta : client.razonSocial;
      _destinationCtrl.text = tramo.destino;

      // Poblar paradas intermedias del tramo (si existen) sin dejar residuos previos
      for (final c in _paradaCtrls) {
        c.removeListener(_onFormControllerChanged);
        c.dispose();
      }
      _paradaCtrls.clear();
      for (final stop in tramo.paradasIntermedias) {
        final clean = stop.trim();
        if (clean.isEmpty) continue;
        final ctrl = TextEditingController(text: clean);
        ctrl.addListener(_onFormControllerChanged);
        _paradaCtrls.add(ctrl);
      }

      _tarifaCtrl.text = tramo.tarifaFlete.round().toString();
      if (tramo.peajesEstimados > 0) {
        _peajesEstCtrl.text = tramo.peajesEstimados.round().toString();
        _peajesSourceLabel = 'Tarifario';
        _selectedTramoPeajesEstimados = tramo.peajesEstimados;
      } else {
        _peajesEstCtrl.clear();
        _peajesSourceLabel = 'Manual';
        _selectedTramoPeajesEstimados = null;
      }
      _tramoComisionFija = tramo.comisionConductor > 0 ? tramo.comisionConductor : null;
      _selectedTramoKmEstimados = (tramo.kmEstimados != null && tramo.kmEstimados! > 0)
          ? tramo.kmEstimados
          : null;
      if (_selectedTramoKmEstimados != null) {
        _kmEstimadosCtrl.text = _formatDecimalKm(_selectedTramoKmEstimados!);
        _kmSourceLabel = 'Tarifario';
        _estimatedDurationMinutes = _selectedTramoKmEstimados;
      }
      _manualKmCoordsKey = null;
      _manualPeajesCoordsKey = null;
      _lastRoutedCoordsKey = null;
      _formVersion++;
      _onRouteStopsChanged(immediate: true, fromTramoSelection: true);
    });
    _syncDraftToProvider();
  }

  void _clearSelectedTramo() {
    setState(() {
      _selectedTramoId = null;
      _tramoComisionFija = null;
      _selectedTramoKmEstimados = null;
      _selectedTramoPeajesEstimados = null;
      if (_peajesSourceLabel == 'Tarifario') {
        _peajesSourceLabel = 'Manual';
      }
      _formVersion++;
    });
    _syncDraftToProvider();
  }

  void _selectDriver(
    UserModel driver,
    List<VehicleModel> vehicles,
    List<TripModel> trips,
  ) {
    final sortedUnits = DispatchAvailabilityService.evaluateFleet(
      vehicles: vehicles,
      trips: trips,
      selectedDriver: driver,
    );
    final habitual = sortedUnits.where((u) => u.isHabitual && !u.isBlocked).firstOrNull;
    final chosenPlate = habitual?.vehicle.patente ?? _selectedTractorPlate;
    final sortedTrailers = DispatchAvailabilityService.sortTrailersForTractor(
      vehicles: vehicles,
      selectedTractorPlate: chosenPlate,
    );
    final linkedTrailer = sortedTrailers
        .where((r) =>
            chosenPlate != null &&
            r.tractoVinculadoPatente?.toUpperCase() == chosenPlate.toUpperCase())
        .firstOrNull;

    setState(() {
      _selectedDriverId = driver.uid;
      if (chosenPlate != null) _selectedTractorPlate = chosenPlate;
      if (linkedTrailer != null) _selectedTrailerPlate = linkedTrailer.patente;
      _formVersion++;
      if (_peajesSourceLabel == 'Peajes Vial' && chosenPlate != null) {
        final chosenVehicle = vehicles.where((v) => v.patente == chosenPlate).firstOrNull;
        _syncCorridorTollsIfAutomatic(vehicleOverride: chosenVehicle);
      }
    });
    _syncDraftToProvider();
  }

  void _resetForm({CompanyConfigModel? config, bool showFeedback = false}) {
    _isHydratingDraft = true;
    try {
      setState(() {
        _editingDraftTripId = null;
        _tipoOperacion = 'importacion';
        _selectedClientId = null;
        _selectedTramoId = null;
        _selectedDriverId = null;
        _selectedTractorPlate = null;
        _selectedTrailerPlate = null;
        _tramoComisionFija = null;
        _pesoTipo = MopComplianceService.pesoTipoNeto;
        _tipoContenedor = null;
        _incluyeGenset = false;
        _originCtrl.clear();
        _clientPlantaCtrl.clear();
        _destinationCtrl.clear();
        _containerCtrl.clear();
        _guideCtrl.clear();
        _osNumberCtrl.clear();
        _billingType = TripModel.billingTypeOs;
        _documentosPendientes = false;
        _saveManualAsTramo = false;
        _tarifaCtrl.clear();
        _pesoCargaCtrl.clear();
        _kmEstimadosCtrl.clear();
        _peajesEstCtrl.clear();
        _horasAuxCtrl.clear();
        _kmSourceLabel = 'Manual';
        _estimatedDurationMinutes = null;
        _selectedTramoKmEstimados = null;
        _selectedTramoPeajesEstimados = null;
        _peajesSourceLabel = 'Manual';
        _manualPeajesCoordsKey = null;
        _osrmActivePoints = const [];
        _osrmActiveKey = null;
        _lastRoutedCoordsKey = null;
        _manualKmCoordsKey = null;
        _pendingRouteRestore = false;
        _hasCustomDate = false;
        _hasCustomDiesel = false;
        if (config != null) {
          _dieselRefCtrl.text = config.precioDieselNeto.toStringAsFixed(0);
          _dieselInitDone = true;
        } else {
          _dieselRefCtrl.clear();
          _dieselInitDone = false;
        }
        for (final c in _paradaCtrls) {
          c.removeListener(_onFormControllerChanged);
          c.dispose();
        }
        _paradaCtrls.clear();
        _fechaProgramada = DateTime.now();
        _syncAvailabilityMonth(_fechaProgramada);
        _formVersion++;
      });
    } finally {
      _isHydratingDraft = false;
    }
    unawaited(
      _draftNotifier?.clearDraft(
            idEmpresa: _draftEmpresaId,
            uid: _draftUid,
          ) ??
          Future.value(),
    );
    if (showFeedback && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Formulario limpiado'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  Future<void> _confirmAndClearForm(BuildContext context, CompanyConfigModel? config) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ctx.palette.bgSurface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Text(
          '¿Limpiar formulario?',
          style: TextStyle(color: ctx.palette.textPrimary, fontWeight: FontWeight.bold),
        ),
        content: Text(
          'Se borrarán los datos no enviados de esta asignación.',
          style: TextStyle(color: ctx.palette.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: ctx.palette.dangerText,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Limpiar'),
          ),
        ],
      ),
    );
    if (confirm == true) {
      _resetForm(config: config, showFeedback: true);
    }
  }

  ({String tipo, double? porcentaje, double monto, String chipLabel}) _computeCommissionPreview({
    required double tarifa,
    required CompanyConfigModel? config,
    required UserModel? driver,
  }) {
    final safeConfig = config ?? CompanyConfigModel(idEmpresa: '');
    final dummyTrip = TripModel(
      id: 'preview',
      idEmpresa: safeConfig.idEmpresa,
      idChofer: driver?.uid ?? '',
      idJornada: '',
      origin: _originCtrl.text.trim(),
      destination: _destinationCtrl.text.trim(),
      status: 'En Ruta',
      startDate: _fechaProgramada,
      cargoType: 'completo',
      client: _clientPlantaCtrl.text.trim(),
      mandante: _clientPlantaCtrl.text.trim(),
      value: tarifa,
      billingType: 'OS',
      comments: '',
    );
    final monto = ChileanFinancialCalculator.resolveTripCommission(
      trip: dummyTrip,
      config: safeConfig,
      driver: driver,
      tramoComisionFija: _tramoComisionFija,
      includeUnfinishedPreview: true,
    );

    if (_tramoComisionFija != null && _tramoComisionFija! > 0) {
      return (tipo: 'fijo_tramo', porcentaje: null, monto: monto, chipLabel: 'Fijo Tramo');
    }
    if (driver?.tipoComision == 'sin_comision') {
      return (tipo: 'sin_comision', porcentaje: 0.0, monto: 0.0, chipLabel: 'Sueldo Fijo');
    }
    if (driver?.tipoComision == 'porcentaje_personalizado' &&
        driver?.porcentajeComisionPersonalizado != null) {
      final p = driver!.porcentajeComisionPersonalizado!;
      return (
        tipo: 'porcentaje_conductor',
        porcentaje: p,
        monto: monto,
        chipLabel: '${p.toStringAsFixed(p % 1 == 0 ? 0 : 1)}% Chofer',
      );
    }
    final p = safeConfig.porcentajeComision;
    return (
      tipo: 'porcentaje_empresa',
      porcentaje: p,
      monto: monto,
      chipLabel: '${p.toStringAsFixed(p % 1 == 0 ? 0 : 1)}% Global',
    );
  }

  bool _canDispatch({
    required DriverAvailabilityStatus? selectedDriverStatus,
    required FleetUnitStatus? selectedUnitStatus,
    MopCombinationResult? mopResult,
    double? pesoCarga,
  }) {
    if (_isSubmitting) return false;
    if (_clientPlantaCtrl.text.trim().isEmpty || _destinationCtrl.text.trim().isEmpty) return false;
    if (_selectedDriverId == null || _selectedTractorPlate == null) return false;
    if (selectedDriverStatus == null ||
        selectedDriverStatus.bloqueado ||
        !DispatchAvailabilityService.isDriverLaborallyActive(selectedDriverStatus.driver)) {
      return false;
    }
    final blockInTaller = ref.read(companyConfigProvider).value?.bloquearDespachoEnTaller ?? true;
    if (selectedUnitStatus == null || (selectedUnitStatus.isBlocked && blockInTaller)) return false;

    final isFuture = _fechaProgramada.isAfter(DateTime.now().add(const Duration(minutes: 15)));
    if (selectedUnitStatus.isEnRuta && !isFuture) return false;

    final tarifa = NumberUtils.parseClpInt(_tarifaCtrl.text)?.toDouble() ?? 0.0;
    if (tarifa <= 0) return false;

    // CNT-032 + ARQ-010 + ARQ-011: Validación ISO 6346 estricta solo en Importación/Exportación
    // (Carga General jamás valida ni serializa containerNumber oculto).
    final bool isContainerOp = _tipoOperacion != TripModel.opCargaGeneral;
    final rawContainer = isContainerOp ? _containerCtrl.text.trim() : '';
    if (isContainerOp && rawContainer.isNotEmpty && ContainerValidator.validate(rawContainer) != null) {
      return false;
    }
    if (!_documentosPendientes) {
      if (_tipoOperacion == TripModel.opImportacion) {
        if (ContainerValidator.validateRequired(rawContainer) != null || _guideCtrl.text.trim().isEmpty) {
          return false;
        }
      } else if (_tipoOperacion == TripModel.opCargaGeneral) {
        if (_guideCtrl.text.trim().isEmpty) return false;
      }
    }

    // CNT-029 / CNT-030: Impedir aprobar peso a ciegas si la ficha MOP está incompleta
    if (pesoCarga != null && pesoCarga > 0 && mopResult != null && mopResult.tieneFichaIncompleta) {
      return false;
    }

    return true;
  }

  /// Carga un borrador existente en el formulario de despacho conservando su `_editingDraftTripId`
  /// para actualizar el mismo documento al guardar o despachar (`ARQ-003`).
  void _loadDraftTripIntoForm(
    TripModel draft,
    List<ClientTariffModel> clients,
    CompanyConfigModel? config,
  ) {
    _isHydratingDraft = true;
    try {
      final matchedClient = clients.where((c) {
        final normDraft = draft.mandante.trim().toLowerCase();
        final normClient = draft.client.trim().toLowerCase();
        return c.razonSocial.trim().toLowerCase() == normDraft ||
            c.razonSocial.trim().toLowerCase() == normClient;
      }).firstOrNull;

      setState(() {
        _editingDraftTripId = draft.id;
        _tipoOperacion = ['importacion', 'exportacion', 'carga_general'].contains(draft.tipoOperacion)
            ? draft.tipoOperacion
            : 'carga_general';
        _selectedClientId = matchedClient?.id;
        _selectedTramoId = null;
        _selectedDriverId = draft.idChofer.trim().isNotEmpty ? draft.idChofer.trim() : null;
        _selectedTractorPlate = (draft.vehicleId?.trim().isNotEmpty ?? false)
            ? draft.vehicleId!.trim().toUpperCase()
            : null;
        _selectedTrailerPlate = (draft.patenteRemolque?.trim().isNotEmpty ?? false)
            ? draft.patenteRemolque!.trim().toUpperCase()
            : null;
        _tramoComisionFija = draft.comisionTipoAplicado == 'fijo_tramo'
            ? draft.comisionMontoCalculado
            : null;
        _originCtrl.text = draft.origin;
        _clientPlantaCtrl.text = draft.client;
        _destinationCtrl.text = draft.puntoDescarga ?? draft.destination;
        final isDraftContainerOp = _tipoOperacion != TripModel.opCargaGeneral;
        _containerCtrl.text = isDraftContainerOp ? (draft.containerNumber ?? '') : '';
        _guideCtrl.text = draft.guideNumber ?? '';
        _osNumberCtrl.text = draft.osNumber ?? '';
        _billingType = TripModel.billingTypesValidos.contains(draft.billingType)
            ? draft.billingType
            : TripModel.billingTypeOs;
        _documentosPendientes = (_tipoOperacion == 'importacion' &&
                ((draft.containerNumber ?? '').trim().isEmpty || (draft.guideNumber ?? '').trim().isEmpty)) ||
            (_tipoOperacion == 'carga_general' && (draft.guideNumber ?? '').trim().isEmpty);
        final fare = draft.tarifaFlete ?? draft.value;
        _tarifaCtrl.text = fare > 0 ? fare.toStringAsFixed(0) : '';
        _pesoCargaCtrl.text = (draft.pesoCargaTon != null && draft.pesoCargaTon! > 0)
            ? draft.pesoCargaTon!.toStringAsFixed(1)
            : '';
        _pesoTipo = isDraftContainerOp
            ? MopComplianceService.normalizePesoTipo(draft.pesoTipo)
            : MopComplianceService.pesoTipoNeto;
        _tipoContenedor = isDraftContainerOp ? draft.tipoContenedor : null;
        _incluyeGenset = isDraftContainerOp &&
            (draft.incluyeGenset ?? MopComplianceService.isReeferContainer(draft.tipoContenedor));
        _fechaProgramada = draft.fechaProgramada ?? draft.startDate;
        _syncAvailabilityMonth(_fechaProgramada);
        _hasCustomDate = true;

        for (final c in _paradaCtrls) {
          c.removeListener(_onFormControllerChanged);
          c.dispose();
        }
        _paradaCtrls.clear();
        for (final stop in (draft.paradasIntermedias ?? const <String>[])) {
          final ctrl = TextEditingController(text: stop);
          ctrl.addListener(_onFormControllerChanged);
          _paradaCtrls.add(ctrl);
        }
        _formVersion++;
      });
    } finally {
      _isHydratingDraft = false;
    }
    _onRouteStopsChanged(immediate: true);
    _syncDraftToProvider();
  }

  /// Valida y despacha inmediatamente un borrador desde la pestaña `"Borradores"` (`ARQ-003`).
  /// Si faltan campos mínimos obligatorios, retoma el borrador en el formulario con aviso claro.
  Future<void> _dispatchDraftNow({
    required BuildContext context,
    required TripModel draft,
    required List<ClientTariffModel> clients,
    required List<FleetUnitStatus> fleetStatuses,
    required List<DriverAvailabilityStatus> driverStatuses,
    required CompanyConfigModel? config,
  }) async {
    final missing = <String>[];
    final dest = (draft.puntoDescarga ?? draft.destination).trim();
    final fare = draft.tarifaFlete ?? draft.value;
    if (draft.client.trim().isEmpty) missing.add('Cliente/Planta');
    if (dest.isEmpty) missing.add('Destino');
    if (draft.idChofer.trim().isEmpty) missing.add('Conductor');
    if ((draft.vehicleId ?? '').trim().isEmpty) missing.add('Unidad Motorizada');
    if (fare <= 0) missing.add('Tarifa > \$0');

    final tipo = TripModel.normalizeTipoOperacion(draft.tipoOperacion);
    final rawDraftCont = tipo == TripModel.opCargaGeneral ? '' : (draft.containerNumber ?? '').trim();
    if (tipo == TripModel.opImportacion) {
      if (ContainerValidator.validateRequired(rawDraftCont) != null) {
        missing.add('Contenedor ISO 6346 válido');
      }
      if ((draft.guideNumber ?? '').trim().isEmpty) missing.add('N° Guía');
    } else if (tipo == TripModel.opExportacion) {
      if (rawDraftCont.isNotEmpty && ContainerValidator.validate(rawDraftCont) != null) {
        missing.add('Contenedor ISO 6346 válido');
      }
    } else if (tipo == TripModel.opCargaGeneral) {
      if ((draft.guideNumber ?? '').trim().isEmpty) {
        missing.add('N° Guía');
      }
    }

    final drvStatus = driverStatuses.where((d) => d.driver.uid == draft.idChofer).firstOrNull;
    if (drvStatus != null &&
        (drvStatus.bloqueado || !DispatchAvailabilityService.isDriverLaborallyActive(drvStatus.driver))) {
      missing.add('Conductor bloqueado/inactivo');
    }
    final unitStatus = fleetStatuses.where((f) => f.vehicle.patente == draft.vehicleId).firstOrNull;
    if (unitStatus != null && unitStatus.isBlocked) {
      missing.add('Unidad bloqueada/taller');
    }

    if (missing.isNotEmpty) {
      _loadDraftTripIntoForm(draft, clients, config);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Faltan campos para despachar (${missing.join(', ')}). Borrador abierto en el formulario.',
            ),
            backgroundColor: Colors.orange.shade800,
            duration: const Duration(seconds: 4),
          ),
        );
      }
      return;
    }

    try {
      final currentUser = ref.read(currentUserProfileProvider).value;
      await ref.read(adminRepositoryProvider).dispatchDraftTrip(
            draft: draft,
            adminUid: currentUser?.uid ?? '',
            adminNombre: currentUser?.nombre,
          );
      if (_editingDraftTripId == draft.id) {
        _resetForm(config: config, showFeedback: false);
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Borrador despachado y enviado a cabina (${draft.vehicleId ?? ''}).'),
            backgroundColor: const Color(0xFF059669),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al despachar borrador: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _confirmAndDeleteDraft(
    BuildContext context,
    TripModel draft,
    CompanyConfigModel? config,
  ) async {
    if (draft.status != 'Borrador') return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ctx.palette.bgSurface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Text(
          '¿Eliminar borrador?',
          style: TextStyle(color: ctx.palette.textPrimary, fontWeight: FontWeight.bold),
        ),
        content: Text(
          'Se eliminará permanentemente el borrador "${draft.client.isNotEmpty ? draft.client : 'Sin cliente'} → ${draft.puntoDescarga ?? draft.destination}".',
          style: TextStyle(color: ctx.palette.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: ctx.palette.dangerText,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Eliminar Borrador'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      await ref.read(adminRepositoryProvider).deleteDraftTrip(draft.id);
      if (_editingDraftTripId == draft.id) {
        _resetForm(config: config, showFeedback: false);
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Borrador eliminado.'),
            backgroundColor: Color(0xFF059669),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('No se pudo eliminar el borrador: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<String?> _tryCatalogManualTramo({
    required String idEmpresa,
    required ClientTariffModel? selectedClient,
    required List<ClientTariffModel> clients,
    required List<String> paradas,
    required double tarifa,
  }) async {
    final destino = _destinationCtrl.text.trim();
    final mandanteName = (selectedClient?.razonSocial.trim().isNotEmpty == true)
        ? selectedClient!.razonSocial.trim()
        : _clientPlantaCtrl.text.trim();
    if (destino.isEmpty || mandanteName.isEmpty || tarifa <= 0) {
      return null;
    }

    final peajesEst = NumberUtils.parseClpInt(_peajesEstCtrl.text)?.toDouble() ?? 0.0;
    final kmEst = ContractedRouteTariff.parseKmEstimados(_kmEstimadosCtrl.text);
    final newTramo = RouteTariffCaptureService.buildTramoFromManualDispatch(
      id: const Uuid().v4(),
      tipoOperacion: _tipoOperacion,
      origen: _originCtrl.text.trim(),
      clientePlanta: _clientPlantaCtrl.text.trim(),
      destino: destino,
      paradasIntermedias: paradas,
      tarifaFlete: tarifa,
      peajesEstimados: peajesEst,
      kmEstimados: kmEst,
    );

    final existingTarget = selectedClient ??
        RouteTariffCaptureService.findMatchingClient(
          existingClients: clients,
          mandanteOrClient: mandanteName,
        );

    if (existingTarget != null) {
      if (RouteTariffCaptureService.isDuplicateTramo(newTramo, existingTarget.tramosContratados)) {
        return 'tramo ya existía en Tarifario';
      }
      if (existingTarget.tramosContratados.length >= 200) {
        return 'límite de 200 tramos alcanzado en cliente';
      }
      await ref.read(adminRepositoryProvider).saveClientTariff(
            existingTarget.copyWith(
              tramosContratados: [...existingTarget.tramosContratados, newTramo],
            ),
          );
      return 'tramo catalogado en "${existingTarget.razonSocial}"';
    }

    await ref.read(adminRepositoryProvider).saveClientTariff(
          ClientTariffModel(
            id: const Uuid().v4(),
            idEmpresa: idEmpresa,
            razonSocial: mandanteName,
            tramosContratados: [newTramo],
          ),
        );
    return 'tramo catalogado en nuevo cliente "$mandanteName"';
  }

  Future<void> _submitDispatch({
    required String idEmpresa,
    required bool asDraft,
    required CompanyConfigModel? config,
    required UserModel? driver,
    required ClientTariffModel? client,
    required List<ClientTariffModel> clients,
  }) async {
    setState(() => _isSubmitting = true);
    try {
      final bool isContainerOp = _tipoOperacion != TripModel.opCargaGeneral;
      // CNT-032 + ARQ-011: Validar ISO 6346 únicamente para Importación/Exportación (jamás en Carga General)
      final rawCont = isContainerOp ? _containerCtrl.text.trim() : '';
      if (isContainerOp && rawCont.isNotEmpty) {
        final isoErr = ContainerValidator.validate(rawCont);
        if (isoErr != null) {
          throw ArgumentError('Contenedor ISO 6346 inválido: $isoErr');
        }
      }
      // CNT-017: Bloqueo incondicional por estado laboral != 'activo' al despachar
      if (!asDraft && driver != null && !DispatchAvailabilityService.isDriverLaborallyActive(driver)) {
        throw StateError(
          'No se puede despachar a ${driver.nombre}: ${DispatchAvailabilityService.describeLaboralBlock(driver)}.',
        );
      }

      final tarifa = NumberUtils.parseClpInt(_tarifaCtrl.text)?.toDouble() ?? 0.0;
      final preview = _computeCommissionPreview(tarifa: tarifa, config: config, driver: driver);
      final paradas = _paradaCtrls.map((c) => c.text.trim()).where((s) => s.isNotEmpty).toList();
      final isUpdatingDraft = _editingDraftTripId != null && _editingDraftTripId!.isNotEmpty;
      final docId = isUpdatingDraft ? _editingDraftTripId! : const Uuid().v4();
      final cleanDriverId = (_selectedDriverId ?? '').trim();
      final parsedPeso = NumberUtils.parseClDecimal(_pesoCargaCtrl.text);
      final currentUser = ref.read(currentUserProfileProvider).value;

      final trip = TripModel(
        id: docId,
        idEmpresa: idEmpresa,
        idChofer: cleanDriverId,
        idJornada: '',
        origin: _originCtrl.text.trim().isNotEmpty ? _originCtrl.text.trim() : 'BASE',
        destination: _destinationCtrl.text.trim(),
        puntoDescarga: _destinationCtrl.text.trim(),
        status: asDraft ? 'Borrador' : 'Programado',
        startDate: _fechaProgramada,
        cargoType: isContainerOp ? 'completo' : 'suelta',
        containerNumber: (isContainerOp && rawCont.isNotEmpty) ? ContainerValidator.clean(rawCont) : null,
        guideNumber: _guideCtrl.text.trim().isNotEmpty ? _guideCtrl.text.trim() : null,
        osNumber: _osNumberCtrl.text.trim().isNotEmpty ? _osNumberCtrl.text.trim() : null,
        client: _clientPlantaCtrl.text.trim(),
        mandante: client?.razonSocial ?? _clientPlantaCtrl.text.trim(),
        value: tarifa,
        tarifaFlete: tarifa,
        billingType: _billingType,
        comments: '',
        vehicleId: _selectedTractorPlate,
        patenteRemolque: _selectedTrailerPlate,
        hitoActual: asDraft
            ? TripMilestone.borrador.persistedValue
            : TripMilestone.asignado.persistedValue,
        paradasIntermedias: paradas.isNotEmpty ? paradas : null,
        origenRegistro: 'web_despacho',
        tipoOperacion: _tipoOperacion,
        fechaProgramada: _fechaProgramada,
        comisionTipoAplicado: preview.tipo,
        comisionPorcentajeAplicado: preview.porcentaje,
        comisionMontoCalculado: preview.monto,
        participantesUids: cleanDriverId.isNotEmpty ? <String>[cleanDriverId] : const <String>[],
        pesoCargaTon: parsedPeso,
        pesoTipo: parsedPeso != null && parsedPeso > 0
            ? (isContainerOp ? _pesoTipo : MopComplianceService.pesoTipoNeto)
            : null,
        tipoContenedor: isContainerOp ? _tipoContenedor : null,
        incluyeGenset: isContainerOp && _incluyeGenset ? true : null,
      );

      // Migración B07A #4 + ARQ-011: escritura de despacho a través de AdminRepository
      await ref.read(adminRepositoryProvider).createDispatchTrip(
            trip: trip,
            adminUid: currentUser?.uid ?? '',
            adminNombre: currentUser?.nombre,
            driverName: driver?.nombre,
            isUpdatingDraft: isUpdatingDraft,
            documentosPendientes: _documentosPendientes,
          );

      // Bloque 4D (Sección 8.4.4): catalogar tramo manual en Tarifario si el despachador marcó la casilla
      String? catalogFeedback;
      if (_saveManualAsTramo && _selectedTramoId == null) {
        try {
          catalogFeedback = await _tryCatalogManualTramo(
            idEmpresa: idEmpresa,
            selectedClient: client,
            clients: clients,
            paradas: paradas,
            tarifa: tarifa,
          );
        } catch (_) {
          catalogFeedback = 'no se pudo guardar el tramo en Tarifario';
        }
      }

      if (mounted) {
        final baseMsg = asDraft
            ? (isUpdatingDraft
                ? 'Borrador actualizado correctamente.'
                : 'Borrador de despacho guardado correctamente.')
            : (driver?.isChoferPasivo == true
                ? 'Servicio asignado a conductor Solo Web (${_selectedTractorPlate ?? ''}).'
                : 'Servicio asignado y enviado a cabina (${_selectedTractorPlate ?? ''}).');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              catalogFeedback != null ? '$baseMsg ($catalogFeedback)' : baseMsg,
            ),
            backgroundColor: const Color(0xFF059669),
          ),
        );
        _resetForm(config: config, showFeedback: false);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al despachar servicio: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProfileProvider).value;
    if (user == null || user.idEmpresa.isEmpty) {
      return Center(child: CircularProgressIndicator(color: context.palette.accent));
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgCanvas = isDark ? context.palette.bgCanvas : const Color(0xFFF6F5F2);
    final cardBg = isDark ? context.palette.bgSurface : const Color(0xFFFFFFFF);
    final cardBorder = isDark ? context.palette.borderSubtle : const Color(0xFFE5E2DC);
    final titleColor = isDark ? context.palette.textPrimary : const Color(0xFF1C1917);

    final vehicles = ref.watch(adminVehiclesProvider).value ?? const <VehicleModel>[];
    final drivers = ref.watch(choferesProvider).value ?? const <UserModel>[];
    final config = ref.watch(companyConfigProvider).value;
    final exigirArt25BisEstricto = config?.extras['exigirArt25BisEstricto'] as bool? ?? false;
    if (!_dieselInitDone && config != null) {
      _dieselInitDone = true;
      _isHydratingDraft = true;
      _dieselRefCtrl.text = config.precioDieselNeto.toStringAsFixed(0);
      _isHydratingDraft = false;
    }
    _ensureDraftHydrated(
      idEmpresa: user.idEmpresa,
      uid: user.uid,
      config: config,
    );
    _ensureOfficialRoutesLoaded(user.idEmpresa);

    final clients = ref.watch(companyClientsProvider(user.idEmpresa)).value ?? const <ClientTariffModel>[];
    _tenantPlaceSuggestions = _buildTenantPlaceSuggestions(clients);
    final shifts = ref.watch(dispatchShiftsProvider(user.idEmpresa)).value ?? const <ShiftModel>[];
    final trips = ref.watch(dispatchTripsProvider(user.idEmpresa)).value ?? const <TripModel>[];

    final selectedDriver = drivers.where((d) => d.uid == _selectedDriverId).firstOrNull;
    final fleetStatuses = DispatchAvailabilityService.evaluateFleet(
      vehicles: vehicles,
      trips: trips,
      selectedDriver: selectedDriver,
    );
    final driverStatuses = DispatchAvailabilityService.evaluateDrivers(
      drivers: drivers,
      shifts: shifts,
      fechaProgramada: _fechaProgramada,
      exigirArt25BisEstricto: exigirArt25BisEstricto,
    );
    final trailers = DispatchAvailabilityService.sortTrailersForTractor(
      vehicles: vehicles,
      selectedTractorPlate: _selectedTractorPlate,
    );

    final selectedDriverStatus =
        driverStatuses.where((d) => d.driver.uid == _selectedDriverId).firstOrNull;
    final selectedUnitStatus =
        fleetStatuses.where((f) => f.vehicle.patente == _selectedTractorPlate).firstOrNull;
    final selectedClient =
        clients.where((c) => c.id == _selectedClientId).firstOrNull;

    final leftCol = _buildLeftColumn(
      context: context,
      cardBg: cardBg,
      cardBorder: cardBorder,
      titleColor: titleColor,
      fleetStatuses: fleetStatuses,
      driverStatuses: driverStatuses,
      vehicles: vehicles,
      trips: trips,
    );
    final rightCol = _buildRightColumn(
      context: context,
      cardBg: cardBg,
      cardBorder: cardBorder,
      titleColor: titleColor,
      trips: trips,
      drivers: drivers,
      vehicles: vehicles,
      clients: clients,
      fleetStatuses: fleetStatuses,
      driverStatuses: driverStatuses,
      config: config,
      selectedDriver: selectedDriver,
    );

    return Container(
      color: bgCanvas,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          final tier = AdminCabinAccessPolicy.resolveLayoutTier(w);
          final isMobile = tier == AdminLayoutTier.mobile;
          final isDesktop = tier == AdminLayoutTier.desktop;
          final outerPad = isMobile ? 12.0 : 20.0;

          final centerCol = _buildCenterColumn(
            context: context,
            idEmpresa: user.idEmpresa,
            cardBg: cardBg,
            cardBorder: cardBorder,
            titleColor: titleColor,
            clients: clients,
            selectedClient: selectedClient,
            fleetStatuses: fleetStatuses,
            driverStatuses: driverStatuses,
            trailers: trailers,
            selectedDriverStatus: selectedDriverStatus,
            selectedUnitStatus: selectedUnitStatus,
            config: config,
            vehicles: vehicles,
            trips: trips,
            embeddedInScroll: !isDesktop,
          );

          final fleetToggleBar = _buildFleetPanelToggle(
            context: context,
            cardBg: cardBg,
            cardBorder: cardBorder,
            titleColor: titleColor,
            fleetCount: fleetStatuses.length,
            driversCount: driverStatuses.length,
          );

          if (isMobile) {
            final mapOnly = _buildRightColumn(
              context: context,
              cardBg: cardBg,
              cardBorder: cardBorder,
              titleColor: titleColor,
              trips: trips,
              drivers: drivers,
              vehicles: vehicles,
              clients: clients,
              fleetStatuses: fleetStatuses,
              driverStatuses: driverStatuses,
              config: config,
              selectedDriver: selectedDriver,
              section: _RightColumnSection.mapOnly,
            );
            final scheduleOnly = _buildRightColumn(
              context: context,
              cardBg: cardBg,
              cardBorder: cardBorder,
              titleColor: titleColor,
              trips: trips,
              drivers: drivers,
              vehicles: vehicles,
              clients: clients,
              fleetStatuses: fleetStatuses,
              driverStatuses: driverStatuses,
              config: config,
              selectedDriver: selectedDriver,
              section: _RightColumnSection.scheduleOnly,
            );

            return SafeArea(
              top: false,
              bottom: true,
              child: Padding(
                padding: EdgeInsets.all(outerPad),
                child: Column(
                  children: [
                    fleetToggleBar,
                    if (_showFleetPanel) ...[
                      const SizedBox(height: 10),
                      SizedBox(height: 280, child: leftCol),
                    ],
                    const SizedBox(height: 10),
                    Container(
                      key: const Key('dispatch_mobile_tab_bar'),
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: cardBg,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: cardBorder),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: _mobileTabPill(
                              context,
                              key: const Key('dispatch_mobile_tab_asignar'),
                              icon: Icons.assignment_outlined,
                              label: 'Asignar',
                              active: _mobileDispatchTab == 0,
                              onTap: () => setState(() => _mobileDispatchTab = 0),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: _mobileTabPill(
                              context,
                              key: const Key('dispatch_mobile_tab_mapa'),
                              icon: Icons.alt_route_rounded,
                              label: 'Mapa',
                              active: _mobileDispatchTab == 1,
                              onTap: () => setState(() => _mobileDispatchTab = 1),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: _mobileTabPill(
                              context,
                              key: const Key('dispatch_mobile_tab_cronograma'),
                              icon: Icons.event_note_outlined,
                              label: 'Cronograma',
                              active: _mobileDispatchTab == 2,
                              onTap: () => setState(() => _mobileDispatchTab = 2),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    Expanded(
                      child: switch (_mobileDispatchTab) {
                        0 => SingleChildScrollView(child: centerCol),
                        1 => SingleChildScrollView(child: mapOnly),
                        _ => scheduleOnly,
                      },
                    ),
                  ],
                ),
              ),
            );
          }

          if (tier == AdminLayoutTier.notebook) {
            return Padding(
              padding: EdgeInsets.all(outerPad),
              child: ListView(
                children: [
                  fleetToggleBar,
                  if (_showFleetPanel) ...[
                    const SizedBox(height: 12),
                    SizedBox(height: 290, child: leftCol),
                  ],
                  const SizedBox(height: 14),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 6, child: centerCol),
                      const SizedBox(width: 14),
                      Expanded(flex: 5, child: SizedBox(height: 760, child: rightCol)),
                    ],
                  ),
                ],
              ),
            );
          }

          // Escritorio (>= 1360 px): Flota y Conductores en panel desplegable superior + columnas limpias
          return Padding(
            padding: EdgeInsets.all(outerPad),
            child: Column(
              children: [
                fleetToggleBar,
                if (_showFleetPanel) ...[
                  const SizedBox(height: 12),
                  SizedBox(height: 290, child: leftCol),
                ],
                const SizedBox(height: 14),
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(flex: 5, child: centerCol),
                      const SizedBox(width: 16),
                      Expanded(flex: 4, child: rightCol),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildFleetPanelToggle({
    required BuildContext context,
    required Color cardBg,
    required Color cardBorder,
    required Color titleColor,
    required int fleetCount,
    required int driversCount,
  }) {
    return InkWell(
      key: const Key('dispatch_fleet_panel_toggle'),
      borderRadius: BorderRadius.circular(12),
      onTap: () => setState(() => _showFleetPanel = !_showFleetPanel),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: _showFleetPanel
                ? const Color(0xFFD97706).withValues(alpha: 0.55)
                : cardBorder,
          ),
        ),
        child: Row(
          children: [
            Icon(
              Icons.local_shipping_outlined,
              size: 18,
              color: _showFleetPanel ? context.palette.accentText : context.palette.textSecondary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    'Flota y Conductores',
                    style: TextStyle(color: titleColor, fontSize: 13.5, fontWeight: FontWeight.w800),
                  ),
                  Text(
                    '$fleetCount camiones · $driversCount choferes',
                    style: TextStyle(color: context.palette.textSecondary, fontSize: 12),
                  ),
                ],
              ),
            ),
            Text(
              _showFleetPanel ? 'Ocultar' : 'Desplegar',
              style: TextStyle(
                color: context.palette.accentText,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              _showFleetPanel ? Icons.expand_less_rounded : Icons.expand_more_rounded,
              color: context.palette.accentText,
              size: 20,
            ),
          ],
        ),
      ),
    );
  }

  Widget _mobileTabPill(
    BuildContext context, {
    required Key key,
    required IconData icon,
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return InkWell(
      key: key,
      borderRadius: BorderRadius.circular(9),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 6),
        decoration: BoxDecoration(
          color: active ? context.palette.accentSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 15,
              color: active ? context.palette.accentText : context.palette.textSecondary,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: active ? context.palette.accentText : context.palette.textSecondary,
                  fontSize: 12,
                  fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLeftColumn({
    required BuildContext context,
    required Color cardBg,
    required Color cardBorder,
    required Color titleColor,
    required List<FleetUnitStatus> fleetStatuses,
    required List<DriverAvailabilityStatus> driverStatuses,
    required List<VehicleModel> vehicles,
    required List<TripModel> trips,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cardBorder),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Flota y Conductores',
                  style: TextStyle(color: titleColor, fontSize: 16, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _tabButton(
                        context,
                        label: 'Camiones (${fleetStatuses.length})',
                        active: _leftTab == 0,
                        onTap: () => setState(() => _leftTab = 0),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _tabButton(
                        context,
                        label: 'Conductores (${driverStatuses.length})',
                        active: _leftTab == 1,
                        onTap: () => setState(() => _leftTab = 1),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Divider(color: cardBorder, height: 1),
          Expanded(
            child: _leftTab == 0
                ? ListView.separated(
                    padding: const EdgeInsets.all(12),
                    itemCount: fleetStatuses.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (ctx, i) => _buildUnitCard(ctx, fleetStatuses[i], cardBorder, titleColor),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(12),
                    itemCount: driverStatuses.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (ctx, i) => _buildDriverCard(
                      ctx,
                      driverStatuses[i],
                      cardBorder,
                      titleColor,
                      vehicles,
                      trips,
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildUnitCard(
    BuildContext context,
    FleetUnitStatus unit,
    Color cardBorder,
    Color titleColor,
  ) {
    final isSelected = _selectedTractorPlate == unit.vehicle.patente;
    final (badgeText, badgeColor, badgeBg) = switch (unit.status) {
      FleetUnitAvailabilityStatus.disponible => (
          'DISPONIBLE',
          const Color(0xFF059669),
          const Color(0xFF059669).withValues(alpha: 0.12),
        ),
      FleetUnitAvailabilityStatus.enRuta => (
          'EN RUTA',
          const Color(0xFF2563EB),
          const Color(0xFF2563EB).withValues(alpha: 0.12),
        ),
      FleetUnitAvailabilityStatus.enTaller => (
          'EN TALLER',
          context.palette.dangerText,
          context.palette.dangerSoft,
        ),
    };

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: unit.isBlocked
          ? null
          : () {
              setState(() {
                _selectedTractorPlate = unit.vehicle.patente;
                _formVersion++;
                if (_peajesSourceLabel == 'Peajes Vial') {
                  _syncCorridorTollsIfAutomatic(vehicleOverride: unit.vehicle);
                }
              });
              _syncDraftToProvider();
            },
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: isSelected ? context.palette.accentSoft : context.palette.bgSurfaceElevated,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? const Color(0xFFD97706) : cardBorder,
            width: isSelected ? 1.5 : 1.0,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        unit.vehicle.patente,
                        style: TextStyle(
                          color: titleColor,
                          fontSize: 15,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.1,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: context.palette.bgSurface,
                          borderRadius: BorderRadius.circular(5),
                          border: Border.all(color: cardBorder),
                        ),
                        child: Text(
                          VehicleSpecCatalog.shortMotorizedSubtypeLabel(unit.vehicle.subtipoVehiculo),
                          style: TextStyle(
                            color: context.palette.textSecondary,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(color: badgeBg, borderRadius: BorderRadius.circular(6)),
                  child: Text(
                    badgeText,
                    style: TextStyle(color: badgeColor, fontSize: 10, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              [unit.vehicle.marca, unit.vehicle.modelo, if (unit.vehicle.anio != null) '${unit.vehicle.anio}']
                  .whereType<String>()
                  .join(' '),
              style: TextStyle(color: context.palette.textSecondary, fontSize: 12),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Builder(
              builder: (context) {
                final badges = VehicleSpecCatalog.buildVehicleSpecBadges(unit.vehicle);
                if (badges.isEmpty) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: badges
                        .take(3)
                        .map(
                          (b) => Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: context.palette.bgSurface,
                              borderRadius: BorderRadius.circular(5),
                              border: Border.all(color: cardBorder),
                            ),
                            child: Text(
                              b,
                              style: TextStyle(color: context.palette.textSecondary, fontSize: 9.5),
                            ),
                          ),
                        )
                        .toList(),
                  ),
                );
              },
            ),
            if (unit.isHabitual) ...[
              const SizedBox(height: 4),
              Text(
                '★ Unidad habitual del conductor',
                style: TextStyle(color: context.palette.accentText, fontSize: 11, fontWeight: FontWeight.w600),
              ),
            ],
            if (unit.activeTrip != null) ...[
              const SizedBox(height: 6),
              Text(
                '${unit.activeTrip!.client} → ${unit.activeTrip!.destination}',
                style: TextStyle(color: titleColor, fontSize: 11.5, fontWeight: FontWeight.w600),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                'Hito: ${unit.activeTrip!.hitoActual ?? 'En Ruta'}',
                style: TextStyle(color: context.palette.textSecondary, fontSize: 11),
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () {
                    ref.read(selectedControlTowerPlateProvider.notifier).state = unit.vehicle.patente;
                    widget.onOpenControlTower?.call();
                  },
                  icon: const Icon(Icons.satellite_alt_outlined, size: 14),
                  label: const Text('Ver en Torre de Control', style: TextStyle(fontSize: 11)),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildDriverCard(
    BuildContext context,
    DriverAvailabilityStatus st,
    Color cardBorder,
    Color titleColor,
    List<VehicleModel> vehicles,
    List<TripModel> trips,
  ) {
    final isSelected = _selectedDriverId == st.driver.uid;
    final (badgeText, badgeColor, badgeBg) = st.bloqueadoPorAusencia
        ? ('AUSENTE', context.palette.dangerText, context.palette.dangerSoft)
        : st.tieneAdvertencia
            ? (
                st.bloqueadoPorNorma ? 'BLOQ. ART.25' : 'ALERTA ART.25',
                const Color(0xFFD97706),
                const Color(0xFFF59E0B).withValues(alpha: 0.14),
              )
            : (
                'DISPONIBLE',
                const Color(0xFF059669),
                const Color(0xFF059669).withValues(alpha: 0.12),
              );

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: st.bloqueado ? null : () => _selectDriver(st.driver, vehicles, trips),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: isSelected ? context.palette.accentSoft : context.palette.bgSurfaceElevated,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? const Color(0xFFD97706) : cardBorder,
            width: isSelected ? 1.5 : 1.0,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          st.driver.nombre,
                          style: TextStyle(color: titleColor, fontWeight: FontWeight.bold, fontSize: 13.5),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: (st.isChoferPasivo ? const Color(0xFF8B5CF6) : const Color(0xFF10B981))
                              .withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          st.isChoferPasivo ? 'SOLO WEB' : 'APP',
                          style: TextStyle(
                            color: st.isChoferPasivo ? const Color(0xFF8B5CF6) : const Color(0xFF10B981),
                            fontSize: 8.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(color: badgeBg, borderRadius: BorderRadius.circular(6)),
                  child: Text(
                    badgeText,
                    style: TextStyle(color: badgeColor, fontSize: 9.5, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              st.sinJornadasMoviles
                  ? 'Solo Web · Sin jornadas APK${st.driver.patenteAsignada != null ? ' · ${st.driver.patenteAsignada}' : ''}'
                  : 'Cond.: ${st.horasConduccionMes.toStringAsFixed(0)}h'
                      '${st.horasEsperaMes > 0 ? ' · Esp.: ${st.horasEsperaMes.toStringAsFixed(0)}h' : ''}'
                      ' · Cont.: ${st.diasContinuos}d'
                      '${st.driver.patenteAsignada != null ? ' · ${st.driver.patenteAsignada}' : ''}',
              style: TextStyle(color: context.palette.textSecondary, fontSize: 11),
            ),
            if (st.bloqueadoPorAusencia) ...[
              const SizedBox(height: 4),
              Text(
                '${st.motivoAusencia ?? 'Ausencia'}'
                '${st.fechaRetorno != null ? ' · Retorno ${DateFormat('dd/MM').format(st.fechaRetorno!)}' : ''}',
                style: TextStyle(color: context.palette.dangerText, fontSize: 11, fontWeight: FontWeight.w600),
              ),
            ] else if (st.tieneAdvertencia) ...[
              const SizedBox(height: 4),
              Text(
                st.advertencias.join(' · '),
                style: TextStyle(color: context.palette.accentText, fontSize: 10.5),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCenterColumn({
    required BuildContext context,
    required String idEmpresa,
    required Color cardBg,
    required Color cardBorder,
    required Color titleColor,
    required List<ClientTariffModel> clients,
    required ClientTariffModel? selectedClient,
    required List<FleetUnitStatus> fleetStatuses,
    required List<DriverAvailabilityStatus> driverStatuses,
    required List<VehicleModel> trailers,
    required DriverAvailabilityStatus? selectedDriverStatus,
    required FleetUnitStatus? selectedUnitStatus,
    required CompanyConfigModel? config,
    required List<VehicleModel> vehicles,
    required List<TripModel> trips,
    bool embeddedInScroll = false,
  }) {
    final tarifa = NumberUtils.parseClpInt(_tarifaCtrl.text)?.toDouble() ?? 0.0;
    final preview = _computeCommissionPreview(
      tarifa: tarifa,
      config: config,
      driver: selectedDriverStatus?.driver,
    );
    final selectedTrailerForMop = trailers.where((r) => r.patente == _selectedTrailerPlate).firstOrNull;
    final selectedTramoForMop = selectedClient?.tramosContratados
        .where((t) => t.id == _selectedTramoId)
        .firstOrNull;
    final pesoCargaForMop = NumberUtils.parseClDecimal(_pesoCargaCtrl.text);
    final isContainerOp = _tipoOperacion != 'carga_general';
    final effectiveTipoContenedor = isContainerOp ? _tipoContenedor : null;
    final effectiveIncluyeGenset = isContainerOp ? _incluyeGenset : false;
    final mopEvaluation = selectedUnitStatus != null
        ? MopComplianceService.evaluate(
            tracto: selectedUnitStatus.vehicle,
            rampla: selectedTrailerForMop,
            pesoCargaTon: pesoCargaForMop,
            pesoTipo: _pesoTipo,
            tipoContenedor: effectiveTipoContenedor,
            incluyeGenset: effectiveIncluyeGenset,
            tramo: selectedTramoForMop,
          )
        : null;
    final canDispatch = _canDispatch(
      selectedDriverStatus: selectedDriverStatus,
      selectedUnitStatus: selectedUnitStatus,
      mopResult: mopEvaluation,
      pesoCarga: pesoCargaForMop,
    );

    final draftState = ref.watch(dispatchDraftProvider);
    final hasDraftData = draftState.hasUserData;

    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cardBorder),
      ),
      child: ListView(
        padding: const EdgeInsets.all(20),
        primary: embeddedInScroll ? false : null,
        shrinkWrap: embeddedInScroll,
        physics: embeddedInScroll ? const NeverScrollableScrollPhysics() : null,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    _editingDraftTripId != null
                        ? 'Retomando Borrador de Servicio'
                        : 'Nueva Asignación de Servicio',
                    style: TextStyle(color: titleColor, fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                  if (_editingDraftTripId != null)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                      decoration: BoxDecoration(
                        color: context.palette.infoSoft,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: context.palette.infoText.withValues(alpha: 0.45)),
                      ),
                      child: Text(
                        'Editando borrador #${_editingDraftTripId!.substring(0, math.min(6, _editingDraftTripId!.length))}',
                        style: TextStyle(
                          color: context.palette.infoText,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    )
                  else if (hasDraftData)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                      decoration: BoxDecoration(
                        color: context.palette.accentSoft,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: context.palette.accentText.withValues(alpha: 0.35)),
                      ),
                      child: Text(
                        'Borrador en curso',
                        style: TextStyle(
                          color: context.palette.accentText,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                ],
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: hasDraftData ? context.palette.textSecondary : context.palette.textMuted,
                  side: BorderSide(color: cardBorder),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
                ),
                onPressed: hasDraftData ? () => _confirmAndClearForm(context, config) : null,
                icon: const Icon(Icons.cleaning_services_outlined, size: 15),
                label: const Text('Limpiar', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Asigna cliente, tramo, unidad, rampla y estampa la comisión antes de enviar a cabina.',
            style: TextStyle(color: context.palette.textSecondary, fontSize: 12.5),
          ),
          const SizedBox(height: 16),

          // Tipo de Operación
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _opChip('Importación', 'importacion'),
              _opChip('Exportación', 'exportacion'),
              _opChip('Carga General', 'carga_general'),
            ],
          ),
          if (_tipoOperacion == 'exportacion') ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: context.palette.infoSoft,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: context.palette.infoText.withValues(alpha: 0.35)),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline, size: 16, color: context.palette.infoText),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Exportación: si aún no tienes el contenedor ISO 6346 o la guía, puedes dejarlos vacíos aquí y el conductor deberá ingresarlos obligatoriamente en cabina al cerrar.',
                      style: TextStyle(color: context.palette.infoText, fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          ],

          const SizedBox(height: 16),
          // Cliente (Tarifario) + Selector Enriquecido de Tramo Contratado
          DropdownButtonFormField<String?>(
            key: ValueKey('client_dd_$_formVersion'),
            isExpanded: true,
            initialValue: clients.any((c) => c.id == _selectedClientId) ? _selectedClientId : null,
            dropdownColor: cardBg,
            style: TextStyle(color: titleColor, fontSize: 13),
            decoration: _deco(context, 'Cliente (Tarifario opcional)'),
            items: [
              const DropdownMenuItem<String?>(value: null, child: Text('Ingreso manual')),
              ...clients.map(
                (c) => DropdownMenuItem<String?>(
                  value: c.id,
                  child: Text(c.razonSocial, overflow: TextOverflow.ellipsis),
                ),
              ),
            ],
            onChanged: (v) {
              setState(() {
                _selectedClientId = v;
                _selectedTramoId = null;
                _tramoComisionFija = null;
                _selectedTramoKmEstimados = null;
                _selectedTramoPeajesEstimados = null;
                if (_peajesSourceLabel == 'Tarifario') {
                  _peajesSourceLabel = 'Manual';
                }
                final cli = clients.where((c) => c.id == v).firstOrNull;
                if (cli != null && _clientPlantaCtrl.text.trim().isEmpty) {
                  _clientPlantaCtrl.text = cli.razonSocial;
                  _onRouteStopsChanged(immediate: true);
                }
              });
              _syncDraftToProvider();
            },
          ),
          const SizedBox(height: 14),
          DispatchRouteTariffSelector(
            client: selectedClient,
            selectedTramo: selectedTramoForMop,
            onSelected: (tramo) {
              if (selectedClient != null) {
                _applyTramo(selectedClient, tramo);
              }
            },
            onCleared: selectedTramoForMop != null ? _clearSelectedTramo : null,
            cardBg: cardBg,
            cardBorder: cardBorder,
            titleColor: titleColor,
          ),

          const SizedBox(height: 14),
          AdminResponsiveFormRow(
            breakpoint: 520,
            compactColumns: 1,
            children: [
              _geoTxt(
                context,
                _originCtrl,
                _tipoOperacion == TripModel.opImportacion
                    ? 'Puerto / Retiro Cargado'
                    : (_tipoOperacion == TripModel.opExportacion
                        ? 'Base / Retiro Vacío'
                        : 'Origen / Punto de Carga'),
              ),
              _geoTxt(
                context,
                _clientPlantaCtrl,
                _tipoOperacion == TripModel.opImportacion
                    ? 'Cliente / Planta Descarga *'
                    : (_tipoOperacion == TripModel.opExportacion
                        ? 'Cliente / Planta Carga *'
                        : 'Cliente / Planta *'),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _geoTxt(
            context,
            _destinationCtrl,
            _tipoOperacion == TripModel.opImportacion
                ? 'Depósito Devolución Vacío *'
                : (_tipoOperacion == TripModel.opExportacion
                    ? 'Puerto / Destino Final *'
                    : 'Destino de Entrega *'),
          ),

          // Paradas intermedias dinámicas
          const SizedBox(height: 10),
          for (int i = 0; i < _paradaCtrls.length; i++) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                children: [
                  Expanded(child: _geoTxt(context, _paradaCtrls[i], 'Parada Intermedia #${i + 1}')),
                  IconButton(
                    icon: Icon(Icons.close, size: 18, color: context.palette.dangerText),
                    onPressed: () {
                      setState(() {
                        _paradaCtrls[i].removeListener(_onFormControllerChanged);
                        _paradaCtrls[i].dispose();
                        _paradaCtrls.removeAt(i);
                        _onRouteStopsChanged(immediate: true);
                      });
                      _syncDraftToProvider();
                    },
                  ),
                ],
              ),
            ),
          ],
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () {
                setState(() {
                  final ctrl = TextEditingController();
                  ctrl.addListener(_onFormControllerChanged);
                  _paradaCtrls.add(ctrl);
                });
                _syncDraftToProvider();
              },
              icon: const Icon(Icons.add_location_alt_outlined, size: 16),
              label: const Text('+ Agregar Parada Intermedia', style: TextStyle(fontSize: 12)),
            ),
          ),

          // Contenedor / Guía / Tarifa
          const SizedBox(height: 12),
          Builder(
            builder: (context) {
              final isContainerOp = _tipoOperacion != TripModel.opCargaGeneral;
              final rawCont = isContainerOp ? _containerCtrl.text.trim() : '';
              final contErr = (isContainerOp && rawCont.isNotEmpty)
                  ? ContainerValidator.validate(rawCont)
                  : null;
              final contHelper = (isContainerOp && rawCont.isNotEmpty && contErr == null)
                  ? '✓ ISO 6346: ${ContainerValidator.format(rawCont)}'
                  : null;
              return AdminResponsiveFormRow(
                runSpacing: 14,
                children: [
                  if (isContainerOp)
                    TextField(
                      controller: _containerCtrl,
                      textCapitalization: TextCapitalization.characters,
                      style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
                      decoration: _deco(
                        context,
                        _tipoOperacion == TripModel.opExportacion
                            ? 'Contenedor ISO 6346 (opcional · exigido al cierre)'
                            : (_documentosPendientes ? 'Contenedor ISO 6346 (pendiente)' : 'Contenedor ISO 6346 *'),
                        hint: 'MSMU3836691',
                      ).copyWith(
                        errorText: contErr,
                        helperText: contHelper,
                        helperStyle: const TextStyle(color: Color(0xFF059669), fontSize: 10.5),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  _txt(
                    context,
                    _guideCtrl,
                    _tipoOperacion == TripModel.opExportacion
                        ? 'N° Guía (opcional · exigida al cierre)'
                        : (_documentosPendientes
                            ? 'N° Guía (pendiente)'
                            : (_tipoOperacion == TripModel.opImportacion ? 'N° Guía *' : 'N° Guía / Documento *')),
                  ),
                  _txt(context, _tarifaCtrl, 'Tarifa Flete (\$) *', isNumber: true),
                  _txt(
                    context,
                    _pesoCargaCtrl,
                    (isContainerOp && _pesoTipo == MopComplianceService.pesoTipoVgm)
                        ? 'Peso VGM (Ton)'
                        : 'Peso Neto Carga (Ton)',
                    isNumber: true,
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 14),
          // N° OS + Tipo Facturación + Checkbox Documentos Pendientes (`ARQ-010`)
          AdminResponsiveFormRow(
            runSpacing: 14,
            children: [
              TextField(
                controller: _osNumberCtrl,
                textCapitalization: TextCapitalization.characters,
                style: TextStyle(color: titleColor, fontSize: 13),
                decoration: _deco(context, 'N° OS (Orden de Servicio)', hint: 'Ej: OS-998877'),
              ),
              DropdownButtonFormField<String>(
                key: ValueKey('billing_type_dd_$_formVersion'),
                isExpanded: true,
                initialValue: _billingType,
                dropdownColor: cardBg,
                style: TextStyle(color: titleColor, fontSize: 12.5),
                decoration: _deco(context, 'Tipo Facturación'),
                items: const [
                  DropdownMenuItem(value: TripModel.billingTypeOs, child: Text('OS (Orden de Servicio)')),
                  DropdownMenuItem(value: TripModel.billingTypeOt, child: Text('OT (Orden de Trabajo)')),
                  DropdownMenuItem(value: TripModel.billingTypeDirecto, child: Text('Directo')),
                ],
                onChanged: (v) {
                  if (v != null) {
                    setState(() => _billingType = v);
                    _syncDraftToProvider();
                  }
                },
              ),
              if (_tipoOperacion != 'exportacion')
                CheckboxListTile(
                  value: _documentosPendientes,
                  onChanged: (v) {
                    setState(() => _documentosPendientes = v ?? false);
                    _syncDraftToProvider();
                  },
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(
                    'Documentos pendientes (completar al cierre/conciliación)',
                    style: TextStyle(color: context.palette.textSecondary, fontSize: 11.5, fontWeight: FontWeight.w600),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          // Parámetros MOP D.S. 158: Peso Neto vs VGM, Tipo de Contenedor y Genset (`CNT-029`)
          AdminResponsiveFormRow(
            runSpacing: 14,
            children: [
              if (_tipoOperacion != 'carga_general')
                DropdownButtonFormField<String>(
                  key: ValueKey('peso_tipo_dd_$_formVersion'),
                  isExpanded: true,
                  initialValue: _pesoTipo,
                  dropdownColor: cardBg,
                  style: TextStyle(color: titleColor, fontSize: 12.5),
                  decoration: _deco(context, 'Modalidad de Peso (MOP)'),
                  items: const [
                    DropdownMenuItem(
                      value: MopComplianceService.pesoTipoNeto,
                      child: Text('Peso Neto (carga · suma tara cont.)', overflow: TextOverflow.ellipsis),
                    ),
                    DropdownMenuItem(
                      value: MopComplianceService.pesoTipoVgm,
                      child: Text('VGM (carga + tara cont. ya incluida)', overflow: TextOverflow.ellipsis),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      setState(() => _pesoTipo = v);
                      _syncDraftToProvider();
                    }
                  },
                ),
              if (_tipoOperacion != 'carga_general')
                DropdownButtonFormField<String?>(
                  key: ValueKey('tipo_cont_dd_$_formVersion'),
                  isExpanded: true,
                  initialValue: VehicleSpecCatalog.tarasContenedorTon.containsKey(_tipoContenedor)
                      ? _tipoContenedor
                      : null,
                  dropdownColor: cardBg,
                  style: TextStyle(color: titleColor, fontSize: 12.5),
                  decoration: _deco(context, 'Tipo Contenedor (Tara MOP)'),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Sin contenedor / manual', overflow: TextOverflow.ellipsis),
                    ),
                    ...VehicleSpecCatalog.tarasContenedorTon.entries.map(
                      (e) => DropdownMenuItem<String?>(
                        value: e.key,
                        child: Text(
                          '${e.key} (tara ${e.value.toStringAsFixed(1)} t)',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                  onChanged: (v) {
                    setState(() {
                      _tipoContenedor = v;
                      if (v != null) {
                        _incluyeGenset = MopComplianceService.isReeferContainer(v);
                      } else {
                        _incluyeGenset = false;
                      }
                    });
                    _syncDraftToProvider();
                  },
                ),
              if (_tipoOperacion != 'carga_general')
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilterChip(
                    label: Text(
                      'Con Genset (+${MopComplianceService.defaultGensetTareTon.toStringAsFixed(1)} t)',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: _incluyeGenset ? const Color(0xFFD97706) : context.palette.textSecondary,
                      ),
                    ),
                    selected: _incluyeGenset,
                    selectedColor: context.palette.accentSoft,
                    backgroundColor: context.palette.bgSurfaceElevated,
                    side: BorderSide(
                      color: _incluyeGenset ? const Color(0xFFD97706) : context.palette.borderSubtle,
                    ),
                    onSelected: (v) {
                      setState(() => _incluyeGenset = v);
                      _syncDraftToProvider();
                    },
                  ),
                ),
            ],
          ),

          // Fecha/Hora y Asignación Conductor/Unidad/Rampla
          const SizedBox(height: 14),
          AdminResponsiveFormRow(
            breakpoint: 520,
            compactColumns: 1,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () async {
                  final date = await showHeirlogDatePicker(
                    context: context,
                    initialDate: _fechaProgramada,
                    firstDate: DateTime.now().subtract(const Duration(days: 7)),
                    lastDate: DateTime.now().add(const Duration(days: 90)),
                  );
                  if (date == null || !context.mounted) return;
                  final time = await showTimePicker(
                    context: context,
                    initialTime: TimeOfDay.fromDateTime(_fechaProgramada),
                  );
                  if (!mounted) return;
                  if (time != null) {
                    setState(() {
                      _fechaProgramada = DateTime(date.year, date.month, date.day, time.hour, time.minute);
                      _hasCustomDate = true;
                      _syncAvailabilityMonth(_fechaProgramada);
                    });
                    _syncDraftToProvider();
                  }
                },
                child: InputDecorator(
                  decoration: _deco(context, 'Fecha y Hora Programada'),
                  child: Text(
                    DateFormat('dd/MM/yyyy · HH:mm').format(_fechaProgramada),
                    style: TextStyle(color: titleColor, fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              DropdownButtonFormField<String?>(
                key: ValueKey('driver_dd_$_formVersion'),
                isExpanded: true,
                initialValue: driverStatuses.any((d) => d.driver.uid == _selectedDriverId)
                    ? _selectedDriverId
                    : null,
                dropdownColor: cardBg,
                style: TextStyle(color: titleColor, fontSize: 13),
                decoration: _deco(context, 'Conductor *'),
                items: driverStatuses.map((st) {
                  final modeTag = st.isChoferPasivo ? ' [SOLO WEB]' : '';
                  final suffix = st.bloqueadoPorAusencia
                      ? ' [AUSENTE]'
                      : st.bloqueadoPorNorma
                          ? ' [BLOQ. ART.25]'
                          : st.tieneAdvertencia
                              ? ' [⚠ ART.25]'
                              : '';
                  return DropdownMenuItem<String?>(
                    value: st.driver.uid,
                    enabled: !st.bloqueado,
                    child: Text(
                      '${st.driver.nombre}$modeTag$suffix',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: st.bloqueado ? context.palette.textMuted : titleColor,
                      ),
                    ),
                  );
                }).toList(),
                onChanged: (v) {
                  if (v == null) return;
                  final drv = driverStatuses.where((d) => d.driver.uid == v).firstOrNull?.driver;
                  if (drv != null) _selectDriver(drv, vehicles, trips);
                },
              ),
            ],
          ),

          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String?>(
                  key: ValueKey('tractor_dd_$_formVersion'),
                  isExpanded: true,
                  initialValue: fleetStatuses.any((f) => f.vehicle.patente == _selectedTractorPlate)
                      ? _selectedTractorPlate
                      : null,
                  dropdownColor: cardBg,
                  style: TextStyle(color: titleColor, fontSize: 13),
                  decoration: _deco(context, 'Unidad Motorizada *'),
                  items: fleetStatuses.map((f) {
                    final sub = VehicleSpecCatalog.shortMotorizedSubtypeLabel(f.vehicle.subtipoVehiculo);
                    final tag = f.isHabitual
                        ? ' ★ Habitual'
                        : f.isEnRuta
                            ? ' [En Ruta]'
                            : f.isBlocked
                                ? ' [En Taller]'
                                : '';
                    final blockInTaller =
                        ref.watch(companyConfigProvider).value?.bloquearDespachoEnTaller ?? true;
                    final disabledByTaller = f.isBlocked && blockInTaller;
                    return DropdownMenuItem<String?>(
                      value: f.vehicle.patente,
                      enabled: !disabledByTaller,
                      child: Text(
                        '${f.vehicle.patente} · $sub$tag',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: disabledByTaller
                              ? context.palette.textMuted
                              : (f.isBlocked ? Colors.orangeAccent : titleColor),
                        ),
                      ),
                    );
                  }).toList(),
                  onChanged: (v) {
                    setState(() {
                      _selectedTractorPlate = v;
                      if (_peajesSourceLabel == 'Peajes Vial') {
                        final chosen = vehicles.where((u) => u.patente == v).firstOrNull;
                        _syncCorridorTollsIfAutomatic(vehicleOverride: chosen);
                      }
                    });
                    _syncDraftToProvider();
                  },
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: DropdownButtonFormField<String?>(
                  key: ValueKey('trailer_dd_$_formVersion'),
                  isExpanded: true,
                  initialValue: trailers.any((r) => r.patente == _selectedTrailerPlate)
                      ? _selectedTrailerPlate
                      : null,
                  dropdownColor: cardBg,
                  style: TextStyle(color: titleColor, fontSize: 13),
                  decoration: _deco(context, 'Semirremolque / Rampla'),
                  selectedItemBuilder: (ctx) {
                    return [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Sin rampla asignada',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: ctx.palette.textSecondary, fontSize: 13),
                        ),
                      ),
                      ...trailers.map((r) {
                        final isLinked = _selectedTractorPlate != null &&
                            r.tractoVinculadoPatente?.toUpperCase() == _selectedTractorPlate!.toUpperCase();
                        final tag = isLinked
                            ? ' (Vinculada)'
                            : (r.tractoVinculadoPatente == null ? ' (Pool)' : '');
                        final sub = VehicleSpecCatalog.normalizeRamplaSubtype(r.subtipoRampla).split(' / ').first;
                        return Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            '${r.patente} · $sub$tag',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: titleColor, fontSize: 13),
                          ),
                        );
                      }),
                    ];
                  },
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Sin rampla asignada', maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                    ...trailers.map((r) {
                      final isLinked = _selectedTractorPlate != null &&
                          r.tractoVinculadoPatente?.toUpperCase() == _selectedTractorPlate!.toUpperCase();
                      final tag = isLinked
                          ? '★ Vinculada'
                          : (r.tractoVinculadoPatente == null ? 'Pool' : 'De ${r.tractoVinculadoPatente}');
                      final sub = VehicleSpecCatalog.normalizeRamplaSubtype(r.subtipoRampla).split(' / ').first;
                      final badges = VehicleSpecCatalog.buildVehicleSpecBadges(r);
                      final detailLine = badges.length > 1
                          ? badges.skip(1).join(' · ')
                          : (r.capacidadCargaTon != null ? '${r.capacidadCargaTon} t' : 'Sin ficha técnica');
                      return DropdownMenuItem<String?>(
                        value: r.patente,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '${r.patente} · $sub',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: titleColor,
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  tag,
                                  style: TextStyle(
                                    color: isLinked ? context.palette.accentText : context.palette.textMuted,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                            Text(
                              detailLine,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: context.palette.textSecondary, fontSize: 10.5),
                            ),
                          ],
                        ),
                      );
                    }),
                  ],
                  onChanged: (v) {
                    setState(() => _selectedTrailerPlate = v);
                    _syncDraftToProvider();
                  },
                ),
              ),
            ],
          ),
          Builder(
            builder: (context) {
              final selectedTrailer = selectedTrailerForMop;
              final compatWarning = VehicleSpecCatalog.evaluateTrailerCompatibilityWarning(
                tipoOperacion: _tipoOperacion,
                trailer: selectedTrailer,
                containerSizeHint: effectiveTipoContenedor ?? _containerCtrl.text.trim(),
              );
              final mop = mopEvaluation;

              final allWarnings = <String>[
                ?compatWarning,
                if (mop != null) ...mop.todasAdvertencias,
              ];

              if (selectedTrailer == null && mop == null && allWarnings.isEmpty) return const SizedBox.shrink();

              final trailerChips = selectedTrailer != null
                  ? VehicleSpecCatalog.buildAllTrailerDetailChips(selectedTrailer)
                  : const <String>[];
              final trailerMopCode =
                  selectedTrailer?.especificacionesTecnicas['configuracionEjesMop']?.toString();

              return Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (selectedTrailer != null && trailerChips.isNotEmpty) ...[
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: context.palette.bgSurfaceElevated,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: context.palette.borderSubtle),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            if (trailerMopCode != null && trailerMopCode.isNotEmpty) ...[
                              TrailerAxleSchematic(mopCode: trailerMopCode, compact: true),
                              const SizedBox(width: 10),
                            ],
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Ficha del Semirremolque · ${selectedTrailer.patente}',
                                    style: TextStyle(
                                      color: context.palette.textPrimary,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 5,
                                    runSpacing: 5,
                                    children: trailerChips
                                        .map(
                                          (chip) => Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                                            decoration: BoxDecoration(
                                              color: context.palette.bgSurface,
                                              borderRadius: BorderRadius.circular(6),
                                              border: Border.all(color: context.palette.borderSubtle),
                                            ),
                                            child: Text(
                                              chip,
                                              style: TextStyle(
                                                color: context.palette.textSecondary,
                                                fontSize: 10.5,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        )
                                        .toList(),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (mop != null || allWarnings.isNotEmpty) const SizedBox(height: 8),
                    ],
                    if (mop != null)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: (mop.tieneFichaIncompleta || mop.tieneSobrepeso)
                              ? context.palette.dangerSoft
                              : context.palette.infoSoft,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: ((mop.tieneFichaIncompleta || mop.tieneSobrepeso)
                                    ? context.palette.dangerText
                                    : context.palette.infoText)
                                .withValues(alpha: 0.4),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              (mop.tieneFichaIncompleta || mop.tieneSobrepeso)
                                  ? Icons.gpp_bad_outlined
                                  : Icons.balance_outlined,
                              size: 16,
                              color: (mop.tieneFichaIncompleta || mop.tieneSobrepeso)
                                  ? context.palette.dangerText
                                  : context.palette.infoText,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                mop.tieneFichaIncompleta
                                    ? 'MOP ${mop.estadoCumplimiento}: ${mop.codigoMop} · Completa taraKg y configuración de ejes en Flota antes de validar peso'
                                    : 'Conjunto MOP: ${mop.codigoMop} (${mop.totalEjes} ejes) · PBV Máx: ${mop.pbvMaxTon.toStringAsFixed(1)} t'
                                        '${mop.cargaUtilLegalTon != null ? ' · Carga Útil Legal: ${mop.cargaUtilLegalTon!.toStringAsFixed(1)} t' : ''}'
                                        '${mop.pbvEstimadoTon != null ? ' · PBV Est.: ${mop.pbvEstimadoTon!.toStringAsFixed(1)} t' : ''}',
                                style: TextStyle(
                                  color: (mop.tieneFichaIncompleta || mop.tieneSobrepeso)
                                      ? context.palette.dangerText
                                      : context.palette.infoText,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (allWarnings.isNotEmpty) ...[
                      if (mop != null) const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: (mop != null && (mop.tieneFichaIncompleta || mop.tieneSobrepeso))
                              ? context.palette.dangerSoft
                              : context.palette.accentSoft,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: ((mop != null && (mop.tieneFichaIncompleta || mop.tieneSobrepeso))
                                    ? context.palette.dangerText
                                    : const Color(0xFFD97706))
                                .withValues(alpha: 0.45),
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              size: 17,
                              color: (mop != null && (mop.tieneFichaIncompleta || mop.tieneSobrepeso))
                                  ? context.palette.dangerText
                                  : const Color(0xFFD97706),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                allWarnings.join('\n'),
                                style: TextStyle(
                                  color: (mop != null && (mop.tieneFichaIncompleta || mop.tieneSobrepeso))
                                      ? context.palette.dangerText
                                      : context.palette.accentText,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),

          // Vista previa y estampado de Comisión + Rentabilidad Proyectada
          const SizedBox(height: 14),
          LayoutBuilder(
            builder: (context, c) {
              final kmField = TextField(
                controller: _kmEstimadosCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: const [DecimalTextInputFormatter()],
                style: TextStyle(color: titleColor, fontSize: 13),
                decoration: _deco(context, 'KM Estimados').copyWith(
                  suffixText: _isRecalculatingKm ? 'Recalculando ruta...' : _kmSourceLabel,
                  suffixStyle: TextStyle(
                    color: _isRecalculatingKm ? context.palette.accentText : context.palette.infoText,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                onChanged: (_) => setState(() {
                  _kmSourceLabel = 'Manual';
                  _manualKmCoordsKey = _lastRoutedCoordsKey;
                  _estimatedDurationMinutes = null;
                }),
              );
              final recalcBtn = Tooltip(
                message: 'Recalcular KM, Tiempo y Peajes (Tarifario → Ruta Vial → Infraestructura)',
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: context.palette.infoText,
                    side: BorderSide(color: context.palette.infoText.withValues(alpha: 0.4)),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: _isRecalculatingKm ? null : () => _handleRecalculateKmPressed(idEmpresa),
                  icon: _isRecalculatingKm
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.route_outlined, size: 16),
                  label: Text(
                    _isRecalculatingKm ? 'Calculando...' : 'Recalcular KM',
                    style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                  ),
                ),
              );
              final peajesField = TextField(
                controller: _peajesEstCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                style: TextStyle(color: titleColor, fontSize: 13),
                decoration: _deco(context, 'Peajes Est. (\$)').copyWith(
                  suffixText: _peajesSourceLabel != 'Manual' ? _peajesSourceLabel : null,
                  suffixStyle: TextStyle(
                    color: _peajesSourceLabel == 'Peajes Vial'
                        ? context.palette.accentText
                        : context.palette.infoText,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                onChanged: (_) {
                  setState(() {
                    _peajesSourceLabel = 'Manual';
                    _manualPeajesCoordsKey = _lastRoutedCoordsKey;
                    _selectedTramoPeajesEstimados = null;
                  });
                  _syncDraftToProvider();
                },
              );
              final dieselField = TextField(
                controller: _dieselRefCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                style: TextStyle(color: titleColor, fontSize: 13),
                decoration: _deco(context, 'Diésel (\$/L)'),
                onChanged: (_) {
                  _hasCustomDiesel = true;
                  setState(() {});
                  _syncDraftToProvider();
                },
              );

              if (c.maxWidth < 720) {
                return Column(
                  children: [
                    Row(
                      children: [
                        Expanded(child: kmField),
                        const SizedBox(width: 8),
                        recalcBtn,
                      ],
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(child: peajesField),
                        const SizedBox(width: 10),
                        Expanded(child: dieselField),
                      ],
                    ),
                  ],
                );
              }

              return Row(
                children: [
                  Expanded(child: kmField),
                  const SizedBox(width: 6),
                  recalcBtn,
                  const SizedBox(width: 10),
                  Expanded(child: peajesField),
                  const SizedBox(width: 10),
                  Expanded(child: dieselField),
                ],
              );
            },
          ),
          Builder(
            builder: (context) {
              final selectedTrailer = trailers.where((r) => r.patente == _selectedTrailerPlate).firstOrNull;
              if (selectedTrailer == null || !selectedTrailer.tieneEquipoAuxiliar) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Row(
                  children: [
                    Expanded(
                      child: _txt(
                        context,
                        _horasAuxCtrl,
                        'Horas Frío / Genset (Est.) · ${selectedTrailer.consumoHoraAuxiliar.toStringAsFixed(1)} L/h',
                        isNumber: true,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
          const SizedBox(height: 14),
          Builder(
            builder: (context) {
              final kmEst = ContractedRouteTariff.parseKmEstimados(_kmEstimadosCtrl.text) ?? 0.0;
              final peajes = NumberUtils.parseClpInt(_peajesEstCtrl.text)?.toDouble() ?? 0.0;
              final dieselPrice = NumberUtils.parseClDecimal(_dieselRefCtrl.text) ??
                  (config?.precioDieselNeto ?? 800.0);
              final selectedTruck = selectedUnitStatus?.vehicle;
              final selectedTrailer = selectedTrailerForMop;
              final rend = TmsBackbone.resolveVehicleEfficiency(selectedTruck).clamp(0.5, 20.0);
              final dieselEst = kmEst > 0 ? (kmEst / rend) * dieselPrice : 0.0;
              final horasAux = NumberUtils.parseClDecimal(_horasAuxCtrl.text) ?? 0.0;
              final dieselAuxEst = (selectedTrailer != null && selectedTrailer.tieneEquipoAuxiliar && horasAux > 0)
                  ? horasAux * selectedTrailer.consumoHoraAuxiliar * dieselPrice
                  : 0.0;
              final maintPerKm = config != null
                  ? TmsBackbone.resolveMaintenanceCostPerKm(selectedTruck, config)
                  : (selectedTruck?.costoMantenimientoPorKm ?? 49.0);
              final desgasteEst = kmEst > 0 ? kmEst * maintPerKm : 0.0;
              final margenNeto = tarifa - dieselEst - dieselAuxEst - peajes - preview.monto - desgasteEst;
              final margenPct = tarifa > 0 ? (margenNeto / tarifa) * 100.0 : 0.0;
              final isHealthy = margenNeto > 0 && margenPct >= 10.0;
              final marginColor = isHealthy ? const Color(0xFF059669) : context.palette.dangerText;

              return Container(
                key: const Key('dispatch_profitability_card'),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: context.palette.bgSurfaceElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: cardBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: double.infinity,
                      child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          Text(
                            'Rentabilidad Proyectada',
                            style: TextStyle(color: titleColor, fontSize: 13, fontWeight: FontWeight.bold),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: context.palette.accentSoft,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              preview.chipLabel,
                              style: TextStyle(
                                color: context.palette.accentText,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 14,
                      runSpacing: 6,
                      children: [
                        _metricItem(context, 'Ingreso Flete', NumberUtils.formatClp(tarifa), titleColor),
                        _metricItem(context, 'Diésel Est.', '-${NumberUtils.formatClp(dieselEst)}', context.palette.textSecondary),
                        if (dieselAuxEst > 0)
                          _metricItem(context, 'Diésel Auxiliar', '-${NumberUtils.formatClp(dieselAuxEst)}', context.palette.infoText),
                        _metricItem(context, 'Peajes', '-${NumberUtils.formatClp(peajes)}', context.palette.textSecondary),
                        _metricItem(context, 'Comisión Chofer', '-${NumberUtils.formatClp(preview.monto)}', context.palette.textSecondary),
                        _metricItem(context, 'Desgaste Flota', '-${NumberUtils.formatClp(desgasteEst)}', context.palette.textSecondary),
                      ],
                    ),
                    Divider(color: cardBorder, height: 18),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            'Margen de Contribución Estimado (sin sueldo fijo ni gastos grales.)',
                            style: TextStyle(color: titleColor, fontWeight: FontWeight.bold, fontSize: 12.5),
                          ),
                        ),
                        Text(
                          '${NumberUtils.formatClp(margenNeto)} (${margenPct.toStringAsFixed(1)}%)',
                          key: const Key('dispatch_profitability_margin_text'),
                          style: TextStyle(
                            color: marginColor,
                            fontSize: 16,
                            fontWeight: FontWeight.w900,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),

          if (selectedTramoForMop == null) ...[
            const SizedBox(height: 12),
            InkWell(
              key: const Key('dispatch_save_manual_tramo_tile'),
              borderRadius: BorderRadius.circular(10),
              onTap: () => setState(() => _saveManualAsTramo = !_saveManualAsTramo),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: _saveManualAsTramo
                      ? context.palette.accentSoft
                      : context.palette.bgSurfaceElevated,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: _saveManualAsTramo
                        ? const Color(0xFFD97706).withValues(alpha: 0.55)
                        : cardBorder,
                  ),
                ),
                child: Row(
                  children: [
                    Checkbox(
                      key: const Key('dispatch_save_manual_tramo_checkbox'),
                      value: _saveManualAsTramo,
                      activeColor: const Color(0xFFD97706),
                      visualDensity: VisualDensity.compact,
                      onChanged: (v) => setState(() => _saveManualAsTramo = v ?? false),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Guardar como tramo en Tarifario',
                            style: TextStyle(
                              color: titleColor,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            selectedClient != null
                                ? 'Catalogará esta ruta en "${selectedClient.razonSocial}" al confirmar (anti-duplicados).'
                                : 'Catalogará esta ruta bajo el cliente/mandante ingresado al confirmar (anti-duplicados).',
                            style: TextStyle(
                              color: context.palette.textSecondary,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],

          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, actionConstraints) {
              final draftButton = OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: titleColor,
                  side: BorderSide(color: cardBorder),
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: _isSubmitting || _destinationCtrl.text.trim().isEmpty
                    ? null
                    : () => _submitDispatch(
                          idEmpresa: idEmpresa,
                          asDraft: true,
                          config: config,
                          driver: selectedDriverStatus?.driver,
                          client: selectedClient,
                          clients: clients,
                        ),
                icon: const Icon(Icons.save_as_outlined, size: 18),
                label: const Text('Guardar Borrador'),
              );
              final submitButton = ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFD97706),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: canDispatch
                    ? () => _submitDispatch(
                          idEmpresa: idEmpresa,
                          asDraft: false,
                          config: config,
                          driver: selectedDriverStatus?.driver,
                          client: selectedClient,
                          clients: clients,
                        )
                    : null,
                icon: _isSubmitting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.send_rounded, size: 18),
                label: Text(
                  selectedDriverStatus?.isChoferPasivo == true
                      ? 'Asignar Servicio (Modo Web)'
                      : 'Asignar y Enviar a Cabina',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              );

              if (actionConstraints.maxWidth < 460) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    submitButton,
                    const SizedBox(height: 10),
                    draftButton,
                  ],
                );
              }

              return Row(
                children: [
                  draftButton,
                  const SizedBox(width: 12),
                  Expanded(child: submitButton),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Future<void> _showLiveEditDialog(
    BuildContext context,
    TripModel trip,
    List<UserModel> drivers,
    List<VehicleModel> vehicles,
    CompanyConfigModel? config,
  ) async {
    String editTipoOp = ['importacion', 'exportacion', 'carga_general'].contains(trip.tipoOperacion)
        ? trip.tipoOperacion
        : 'carga_general';
    DateTime editDate = trip.fechaProgramada ?? trip.startDate;
    final originCtrl = TextEditingController(text: trip.origin);
    final clientCtrl = TextEditingController(text: trip.client);
    final destCtrl = TextEditingController(text: trip.puntoDescarga ?? trip.destination);
    final paradasCtrl = TextEditingController(text: (trip.paradasIntermedias ?? const []).join(', '));
    final tarifaCtrl = TextEditingController(
      text: (trip.tarifaFlete ?? trip.value) > 0 ? (trip.tarifaFlete ?? trip.value).toStringAsFixed(0) : '',
    );
    final pesoCtrl = TextEditingController(
      text: trip.pesoCargaTon != null && trip.pesoCargaTon! > 0 ? trip.pesoCargaTon!.toStringAsFixed(1) : '',
    );
    final containerCtrl = TextEditingController(text: trip.containerNumber ?? '');
    final guideCtrl = TextEditingController(text: trip.guideNumber ?? '');
    final osNumberCtrl = TextEditingController(text: trip.osNumber ?? '');
    String editBillingType = TripModel.billingTypesValidos.contains(trip.billingType)
        ? trip.billingType
        : TripModel.billingTypeOs;

    final tractos = vehicles.where((v) => v.isUnidadMotorizadaActiva).toList();
    final ramplas = vehicles
        .where((v) => v.isSemirremolqueActivo && v.estadoOperativo == 'disponible')
        .toList();

    String? selectedDriverId = drivers.any((d) => d.uid == trip.idChofer) ? trip.idChofer : null;
    String? selectedPlate = tractos.any((t) => t.patente == trip.vehicleId) ? trip.vehicleId : null;
    String? selectedTrailer = ramplas.any((r) => r.patente == trip.patenteRemolque) ? trip.patenteRemolque : null;
    String editPesoTipo = MopComplianceService.normalizePesoTipo(trip.pesoTipo);
    String? editTipoContenedor = trip.tipoContenedor;
    bool editIncluyeGenset =
        trip.incluyeGenset ?? MopComplianceService.isReeferContainer(trip.tipoContenedor);
    bool saving = false;

    bool isDriverAbsentOn(UserModel d, DateTime refDate) {
      return !DispatchAvailabilityService.isDriverLaborallyActive(d);
    }

    Widget dlgGeoField(BuildContext ctx, TextEditingController ctrl, String label, VoidCallback refresh) {
      final suggestions = _tenantPlaceSuggestions.isNotEmpty ? _tenantPlaceSuggestions : _knownGeofenceNames;
      if (suggestions.isEmpty) {
        return TextField(
          controller: ctrl,
          style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
          decoration: _deco(ctx, label),
          onChanged: (_) => refresh(),
        );
      }
      return Autocomplete<String>(
        initialValue: TextEditingValue(text: ctrl.text),
        optionsBuilder: (val) {
          final q = DispatchKmCascadeCalculator.normalizePlace(val.text);
          if (q.isEmpty) return suggestions.take(10);
          return suggestions.where((n) => n.contains(q)).take(10);
        },
        onSelected: (sel) {
          ctrl.text = sel;
          refresh();
        },
        fieldViewBuilder: (ctx2, fieldCtrl, focusNode, _) {
          if (fieldCtrl.text != ctrl.text && !focusNode.hasFocus) {
            fieldCtrl.text = ctrl.text;
          }
          return TextField(
            controller: fieldCtrl,
            focusNode: focusNode,
            style: TextStyle(color: ctx2.palette.textPrimary, fontSize: 13),
            decoration: _deco(ctx2, label).copyWith(
              suffixIcon: Icon(Icons.location_on_outlined, size: 15, color: ctx2.palette.textMuted),
            ),
            onChanged: (v) {
              ctrl.text = v;
              refresh();
            },
          );
        },
      );
    }

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final selectedDriver = drivers.where((d) => d.uid == selectedDriverId).firstOrNull;
          final selectedTruck = tractos.where((v) => v.patente == selectedPlate).firstOrNull;
          final selectedRampla = ramplas.where((r) => r.patente == selectedTrailer).firstOrNull;
          final parsedTarifa = NumberUtils.parseClpInt(tarifaCtrl.text)?.toDouble() ?? 0.0;
          final parsedPeso = NumberUtils.parseClDecimal(pesoCtrl.text);

          // Recalcular vista previa de comisión (respetando fijo tramo si venía en el viaje, o % conductor/empresa)
          final safeConfig = config ?? CompanyConfigModel(idEmpresa: trip.idEmpresa);
          final dummyTrip = trip.copyWith(
            idChofer: selectedDriver?.uid ?? '',
            value: parsedTarifa,
            tarifaFlete: parsedTarifa,
            comisionMontoCalculado: null,
          );
          final bool preserveFijoTramo =
              trip.comisionTipoAplicado == 'fijo_tramo' &&
                  trip.comisionMontoCalculado != null &&
                  selectedDriver?.tipoComision != 'sin_comision';
          final calcComision = preserveFijoTramo
              ? trip.comisionMontoCalculado!
              : ChileanFinancialCalculator.resolveTripCommission(
                  trip: TripModel(
                    id: dummyTrip.id,
                    idEmpresa: dummyTrip.idEmpresa,
                    idChofer: selectedDriver?.uid ?? '',
                    idJornada: dummyTrip.idJornada,
                    origin: originCtrl.text.trim(),
                    destination: destCtrl.text.trim(),
                    status: dummyTrip.status,
                    startDate: editDate,
                    cargoType: editTipoOp == 'carga_general' ? 'suelta' : 'completo',
                    client: clientCtrl.text.trim(),
                    mandante: dummyTrip.mandante,
                    value: parsedTarifa,
                    tarifaFlete: parsedTarifa,
                    extraCostos: dummyTrip.extraCostos,
                    sobreEstadia: dummyTrip.sobreEstadia,
                    billingType: dummyTrip.billingType,
                    comments: dummyTrip.comments,
                  ),
                  config: safeConfig,
                  driver: selectedDriver,
                  includeUnfinishedPreview: true,
                );
          final String comTipo;
          final double? comPct;
          if (preserveFijoTramo) {
            comTipo = 'fijo_tramo';
            comPct = null;
          } else if (selectedDriver?.tipoComision == 'sin_comision') {
            comTipo = 'sin_comision';
            comPct = 0.0;
          } else if (selectedDriver?.tipoComision == 'porcentaje_personalizado' &&
              selectedDriver?.porcentajeComisionPersonalizado != null) {
            comTipo = 'porcentaje_conductor';
            comPct = selectedDriver!.porcentajeComisionPersonalizado;
          } else {
            comTipo = 'porcentaje_empresa';
            comPct = safeConfig.porcentajeComision;
          }

          final mop = selectedTruck != null
              ? MopComplianceService.evaluate(
                  tracto: selectedTruck,
                  rampla: selectedRampla,
                  pesoCargaTon: parsedPeso,
                  pesoTipo: editPesoTipo,
                  tipoContenedor: editTipoOp == 'carga_general' ? null : editTipoContenedor,
                  incluyeGenset: editTipoOp == 'carga_general' ? false : editIncluyeGenset,
                )
              : null;

          return Dialog(
            backgroundColor: ctx.palette.bgSurface,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: adminResponsiveDialogWidth(ctx, 680),
                maxHeight: 740,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Header
                  Padding(
                    padding: const EdgeInsets.fromLTRB(22, 18, 16, 12),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: ctx.palette.accentSoft,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(Icons.edit_note_rounded, color: ctx.palette.accentText, size: 20),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Editar Servicio en Vivo',
                                style: TextStyle(
                                  color: ctx.palette.textPrimary,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 16.5,
                                ),
                              ),
                              Text(
                                'Estado actual: ${trip.status} · ID: ${trip.id.substring(0, math.min(8, trip.id.length))}',
                                style: TextStyle(color: ctx.palette.textSecondary, fontSize: 11.5),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.pop(ctx),
                          icon: Icon(Icons.close, color: ctx.palette.textMuted),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: ctx.palette.borderSubtle),

                  // Body con 3 bloques
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // ── BLOQUE 1: RUTA Y OPERACIÓN ──
                          Text(
                            '1. RUTA Y OPERACIÓN',
                            style: TextStyle(
                              color: ctx.palette.textMuted,
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.9,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    for (final op in const [
                                      ('importacion', 'Importación'),
                                      ('exportacion', 'Exportación'),
                                      ('carga_general', 'Carga General'),
                                    ])
                                      ChoiceChip(
                                        label: Text(op.$2, style: const TextStyle(fontSize: 11.5)),
                                        selected: editTipoOp == op.$1,
                                        selectedColor: ctx.palette.accentSoft,
                                        onSelected: (_) => setDlgState(() {
                                          editTipoOp = op.$1;
                                          if (editTipoOp == TripModel.opCargaGeneral) {
                                            containerCtrl.clear();
                                            editTipoContenedor = null;
                                            editIncluyeGenset = false;
                                            editPesoTipo = MopComplianceService.pesoTipoNeto;
                                          }
                                        }),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 10),
                              InkWell(
                                onTap: () async {
                                  final d = await showHeirlogDatePicker(
                                    context: ctx,
                                    initialDate: editDate,
                                    firstDate: DateTime.now().subtract(const Duration(days: 7)),
                                    lastDate: DateTime.now().add(const Duration(days: 90)),
                                  );
                                  if (d == null || !ctx.mounted) return;
                                  final t = await showTimePicker(
                                    context: ctx,
                                    initialTime: TimeOfDay.fromDateTime(editDate),
                                  );
                                  if (!ctx.mounted) return;
                                  if (t != null) {
                                    setDlgState(() => editDate = DateTime(d.year, d.month, d.day, t.hour, t.minute));
                                  }
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                                  decoration: BoxDecoration(
                                    color: ctx.palette.bgSurfaceElevated,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: ctx.palette.borderSubtle),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.calendar_today_outlined, size: 14, color: ctx.palette.accentText),
                                      const SizedBox(width: 6),
                                      Text(
                                        DateFormat('dd/MM/yyyy · HH:mm').format(editDate),
                                        style: TextStyle(
                                          color: ctx.palette.textPrimary,
                                          fontWeight: FontWeight.w700,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: dlgGeoField(ctx, originCtrl, 'Origen (Retiro)', () => setDlgState(() {})),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: dlgGeoField(ctx, clientCtrl, 'Cliente / Planta (Presentación)', () => setDlgState(() {})),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: paradasCtrl,
                                  style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
                                  decoration: _deco(ctx, 'Paradas Intermedias (separadas por coma)'),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: dlgGeoField(ctx, destCtrl, 'Destino Final (Entrega)', () => setDlgState(() {})),
                              ),
                            ],
                          ),

                          const SizedBox(height: 18),
                          // ── BLOQUE 2: RECURSOS ASIGNADOS ──
                          Text(
                            '2. RECURSOS ASIGNADOS',
                            style: TextStyle(
                              color: ctx.palette.textMuted,
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.9,
                            ),
                          ),
                          const SizedBox(height: 10),
                          DropdownButtonFormField<String?>(
                            isExpanded: true,
                            initialValue: selectedDriverId,
                            dropdownColor: ctx.palette.bgSurface,
                            style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
                            decoration: _deco(ctx, 'Conductor Asignado'),
                            items: [
                              const DropdownMenuItem<String?>(value: null, child: Text('Sin conductor asignado')),
                              ...drivers.map((d) {
                                final absent = isDriverAbsentOn(d, editDate);
                                final suffix = absent
                                    ? ' [BLOQUEADO · ${DispatchAvailabilityService.describeLaboralBlock(d)}]'
                                    : '';
                                return DropdownMenuItem<String?>(
                                  value: d.uid,
                                  enabled: !absent,
                                  child: Text(
                                    '${d.nombre}$suffix',
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: absent ? ctx.palette.dangerText : ctx.palette.textPrimary,
                                    ),
                                  ),
                                );
                              }),
                            ],
                            onChanged: (v) => setDlgState(() => selectedDriverId = v),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: DropdownButtonFormField<String?>(
                                  isExpanded: true,
                                  initialValue: selectedPlate,
                                  dropdownColor: ctx.palette.bgSurface,
                                  style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
                                  decoration: _deco(ctx, 'Unidad Motorizada'),
                                  items: [
                                    const DropdownMenuItem<String?>(value: null, child: Text('Mantener actual')),
                                    ...tractos.map((v) {
                                      final blocked = v.estadoOperativo != 'disponible';
                                      final sub = VehicleSpecCatalog.shortMotorizedSubtypeLabel(v.subtipoVehiculo);
                                      return DropdownMenuItem<String?>(
                                        value: v.patente,
                                        enabled: !blocked || v.patente == trip.vehicleId,
                                        child: Text(
                                          '${v.patente} · $sub${blocked ? ' [En Taller]' : ''}',
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: blocked ? ctx.palette.textMuted : ctx.palette.textPrimary,
                                          ),
                                        ),
                                      );
                                    }),
                                  ],
                                  onChanged: (v) => setDlgState(() => selectedPlate = v),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: DropdownButtonFormField<String?>(
                                  isExpanded: true,
                                  initialValue: selectedTrailer,
                                  dropdownColor: ctx.palette.bgSurface,
                                  style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
                                  decoration: _deco(ctx, 'Semirremolque / Rampla'),
                                  items: [
                                    const DropdownMenuItem<String?>(value: null, child: Text('Sin rampla')),
                                    ...ramplas.map(
                                      (r) => DropdownMenuItem<String?>(
                                        value: r.patente,
                                        child: Text(
                                          '${r.patente} · ${r.subtipoRampla ?? 'Rampla'}',
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ),
                                  ],
                                  onChanged: (v) => setDlgState(() => selectedTrailer = v),
                                ),
                              ),
                            ],
                          ),
                          if (mop != null) ...[
                            const SizedBox(height: 8),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                              decoration: BoxDecoration(
                                color: (mop.tieneFichaIncompleta || mop.tieneSobrepeso)
                                    ? ctx.palette.dangerSoft
                                    : ctx.palette.infoSoft,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: ((mop.tieneFichaIncompleta || mop.tieneSobrepeso)
                                          ? ctx.palette.dangerText
                                          : ctx.palette.infoText)
                                      .withValues(alpha: 0.4),
                                ),
                              ),
                              child: Text(
                                mop.tieneFichaIncompleta
                                    ? 'MOP ${mop.estadoCumplimiento}: ${mop.codigoMop} · Completa taraKg/ejes en Flota'
                                    : 'MOP ${mop.codigoMop} (${mop.totalEjes} ejes) · PBV Máx ${mop.pbvMaxTon.toStringAsFixed(1)} t'
                                        '${mop.cargaUtilLegalTon != null ? ' · Carga Útil ${mop.cargaUtilLegalTon!.toStringAsFixed(1)} t' : ''}'
                                        '${mop.pbvEstimadoTon != null ? ' · PBV Est. ${mop.pbvEstimadoTon!.toStringAsFixed(1)} t' : ''}',
                                style: TextStyle(
                                  color: (mop.tieneFichaIncompleta || mop.tieneSobrepeso)
                                      ? ctx.palette.dangerText
                                      : ctx.palette.infoText,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            if (mop.todasAdvertencias.isNotEmpty) ...[
                              const SizedBox(height: 6),
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                                decoration: BoxDecoration(
                                  color: (mop.tieneFichaIncompleta || mop.tieneSobrepeso)
                                      ? ctx.palette.dangerSoft
                                      : ctx.palette.accentSoft,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: ((mop.tieneFichaIncompleta || mop.tieneSobrepeso)
                                            ? ctx.palette.dangerText
                                            : const Color(0xFFD97706))
                                        .withValues(alpha: 0.45),
                                  ),
                                ),
                                child: Text(
                                  mop.todasAdvertencias.join('\n'),
                                  style: TextStyle(
                                    color: (mop.tieneFichaIncompleta || mop.tieneSobrepeso)
                                        ? ctx.palette.dangerText
                                        : ctx.palette.accentText,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ],

                          const SizedBox(height: 18),
                          // ── BLOQUE 3: COMERCIAL Y DOCUMENTOS ──
                          Text(
                            '3. COMERCIAL Y DOCUMENTOS',
                            style: TextStyle(
                              color: ctx.palette.textMuted,
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.9,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: tarifaCtrl,
                                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                  style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
                                  decoration: _deco(ctx, 'Tarifa Flete (\$)'),
                                  onChanged: (_) => setDlgState(() {}),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: TextField(
                                  controller: pesoCtrl,
                                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                  style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
                                  decoration: _deco(ctx, 'Peso Est. Carga (Ton)'),
                                  onChanged: (_) => setDlgState(() {}),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              if (editTipoOp != TripModel.opCargaGeneral) ...[
                                Expanded(
                                  child: TextField(
                                    controller: containerCtrl,
                                    textCapitalization: TextCapitalization.characters,
                                    style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
                                    decoration: _deco(ctx, 'Contenedor (ISO 6346)', hint: 'MSMU3836691').copyWith(
                                      errorText: containerCtrl.text.trim().isNotEmpty
                                          ? ContainerValidator.validate(containerCtrl.text)
                                          : null,
                                    ),
                                    onChanged: (_) => setDlgState(() {}),
                                  ),
                                ),
                                const SizedBox(width: 10),
                              ],
                              Expanded(
                                child: TextField(
                                  controller: guideCtrl,
                                  style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
                                  decoration: _deco(
                                    ctx,
                                    editTipoOp == TripModel.opCargaGeneral ? 'N° Guía / Documento' : 'N° Guía',
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                flex: 3,
                                child: TextField(
                                  controller: osNumberCtrl,
                                  textCapitalization: TextCapitalization.characters,
                                  style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
                                  decoration: _deco(ctx, 'N° OS (Mandante / Servicio)', hint: 'OS-998877'),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                flex: 2,
                                child: DropdownButtonFormField<String>(
                                  isExpanded: true,
                                  initialValue: editBillingType,
                                  dropdownColor: ctx.palette.bgSurface,
                                  style: TextStyle(color: ctx.palette.textPrimary, fontSize: 12.5),
                                  decoration: _deco(ctx, 'Facturación'),
                                  items: const [
                                    DropdownMenuItem(value: TripModel.billingTypeOs, child: Text('OS')),
                                    DropdownMenuItem(value: TripModel.billingTypeOt, child: Text('OT')),
                                    DropdownMenuItem(value: TripModel.billingTypeDirecto, child: Text('Directo')),
                                  ],
                                  onChanged: (v) {
                                    if (v != null) setDlgState(() => editBillingType = v);
                                  },
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: DropdownButtonFormField<String>(
                                  isExpanded: true,
                                  initialValue: editPesoTipo,
                                  dropdownColor: ctx.palette.bgSurface,
                                  style: TextStyle(color: ctx.palette.textPrimary, fontSize: 12.5),
                                  decoration: _deco(ctx, 'Tipo Peso (MOP)'),
                                  items: const [
                                    DropdownMenuItem(value: MopComplianceService.pesoTipoNeto, child: Text('Peso Neto')),
                                    DropdownMenuItem(value: MopComplianceService.pesoTipoVgm, child: Text('VGM')),
                                  ],
                                  onChanged: (v) {
                                    if (v != null) setDlgState(() => editPesoTipo = v);
                                  },
                                ),
                              ),
                              if (editTipoOp != 'carga_general') ...[
                                const SizedBox(width: 10),
                                Expanded(
                                  child: DropdownButtonFormField<String?>(
                                    isExpanded: true,
                                    initialValue: VehicleSpecCatalog.tarasContenedorTon.containsKey(editTipoContenedor)
                                        ? editTipoContenedor
                                        : null,
                                    dropdownColor: ctx.palette.bgSurface,
                                    style: TextStyle(color: ctx.palette.textPrimary, fontSize: 12.5),
                                    decoration: _deco(ctx, 'Tipo Contenedor'),
                                    items: [
                                      const DropdownMenuItem<String?>(value: null, child: Text('Sin definir')),
                                      ...VehicleSpecCatalog.tarasContenedorTon.entries.map(
                                        (e) => DropdownMenuItem<String?>(
                                          value: e.key,
                                          child: Text('${e.key} (${e.value.toStringAsFixed(1)} t)'),
                                        ),
                                      ),
                                    ],
                                    onChanged: (v) => setDlgState(() {
                                      editTipoContenedor = v;
                                      if (v != null) editIncluyeGenset = MopComplianceService.isReeferContainer(v);
                                    }),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 10),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            decoration: BoxDecoration(
                              color: ctx.palette.bgSurfaceElevated,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: ctx.palette.borderSubtle),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'Comisión proyectada ($comTipo${comPct != null ? ' · ${comPct.toStringAsFixed(0)}%' : ''})',
                                  style: TextStyle(color: ctx.palette.textSecondary, fontSize: 11.5),
                                ),
                                Text(
                                  '\$${_clp.format(calcComision)}',
                                  style: TextStyle(
                                    color: ctx.palette.successText,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 13,
                                    fontFeatures: const [FontFeature.tabularFigures()],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (trip.isBloqueadoPorLiquidacion) ...[
                            const SizedBox(height: 14),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: ctx.palette.dangerSoft,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: ctx.palette.dangerText.withValues(alpha: 0.4)),
                              ),
                              child: Row(
                                children: [
                                  Icon(Icons.lock_outline, size: 16, color: ctx.palette.dangerText),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Viaje bloqueado por liquidación/facturación (${trip.status}). Solo lectura.',
                                      style: TextStyle(
                                        color: ctx.palette.dangerText,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          if (trip.tramosRelevo != null && trip.tramosRelevo!.isNotEmpty) ...[
                            const SizedBox(height: 16),
                            _buildRelayHistoryBlock(ctx, trip.tramosRelevo!),
                          ],
                        ],
                      ),
                    ),
                  ),

                  Divider(height: 1, color: ctx.palette.borderSubtle),
                  // Footer: Anular Servicio a la izquierda, Cancelar + Guardar a la derecha
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                    child: Row(
                      children: [
                        Tooltip(
                          message: trip.isBloqueadoPorLiquidacion
                              ? 'Viaje bloqueado por liquidación/facturación'
                              : 'Anular servicio con motivo obligatorio',
                          child: TextButton.icon(
                            style: TextButton.styleFrom(
                              foregroundColor: ctx.palette.dangerText,
                              backgroundColor: ctx.palette.dangerSoft,
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            onPressed: (saving || trip.isBloqueadoPorLiquidacion)
                                ? null
                                : () async {
                                    final motivoCtrl = TextEditingController();
                                    final formKey = GlobalKey<FormState>();
                                    final motivoConfirmado = await showDialog<String>(
                                      context: ctx,
                                      builder: (c2) => AlertDialog(
                                        backgroundColor: c2.palette.bgSurface,
                                        title: Text(
                                          '¿Anular este servicio?',
                                          style: TextStyle(
                                            color: c2.palette.textPrimary,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        content: Form(
                                          key: formKey,
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                'El servicio pasará a estado Cancelado y se detendrá en cabina.',
                                                style: TextStyle(
                                                  color: c2.palette.textSecondary,
                                                  fontSize: 13,
                                                ),
                                              ),
                                              const SizedBox(height: 12),
                                              TextFormField(
                                                controller: motivoCtrl,
                                                maxLines: 2,
                                                style: TextStyle(
                                                  color: c2.palette.textPrimary,
                                                  fontSize: 13,
                                                ),
                                                decoration: _deco(
                                                  c2,
                                                  'Motivo de cancelación *',
                                                  hint: 'Ej: Cliente reprogramó ventana de carga',
                                                ),
                                                validator: (v) {
                                                  if (v == null || v.trim().length < 5) {
                                                    return 'Ingresa un motivo de al menos 5 caracteres.';
                                                  }
                                                  return null;
                                                },
                                              ),
                                            ],
                                          ),
                                        ),
                                        actions: [
                                          TextButton(
                                            onPressed: () => Navigator.pop(c2),
                                            child: const Text('Volver'),
                                          ),
                                          ElevatedButton(
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor: c2.palette.dangerText,
                                              foregroundColor: Colors.white,
                                            ),
                                            onPressed: () {
                                              if (!formKey.currentState!.validate()) return;
                                              Navigator.pop(c2, motivoCtrl.text.trim());
                                            },
                                            child: const Text('Confirmar Anulación'),
                                          ),
                                        ],
                                      ),
                                    );
                                    motivoCtrl.dispose();
                                    if (motivoConfirmado == null || motivoConfirmado.length < 5) return;
                                    setDlgState(() => saving = true);
                                    try {
                                      final currentUser = ref.read(currentUserProfileProvider).value;
                                      await ref.read(adminRepositoryProvider).anularDespacho(
                                            tripId: trip.id,
                                            motivo: motivoConfirmado,
                                            adminUid: currentUser?.uid ?? '',
                                            adminNombre: currentUser?.nombre,
                                            idEmpresa: trip.idEmpresa,
                                          );
                                      if (ctx.mounted) {
                                        Navigator.pop(ctx);
                                        ScaffoldMessenger.of(context).showSnackBar(
                                          const SnackBar(
                                            content: Text('Servicio anulado y retirado de la cola en cabina.'),
                                            backgroundColor: Colors.orange,
                                          ),
                                        );
                                      }
                                    } catch (e) {
                                      if (context.mounted) {
                                        ScaffoldMessenger.of(context).showSnackBar(
                                          SnackBar(
                                            content: Text('No se pudo anular: $e'),
                                            backgroundColor: Colors.red,
                                          ),
                                        );
                                      }
                                    } finally {
                                      if (ctx.mounted) setDlgState(() => saving = false);
                                    }
                                  },
                            icon: const Icon(Icons.cancel_outlined, size: 16),
                            label: const Text('Anular Servicio', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                          ),
                        ),
                        const Spacer(),
                        TextButton(
                          onPressed: saving ? null : () => Navigator.pop(ctx),
                          child: const Text('Cancelar'),
                        ),
                        const SizedBox(width: 8),
                        Tooltip(
                          message: trip.isBloqueadoPorLiquidacion
                              ? 'Viaje bloqueado por liquidación/facturación'
                              : '',
                          child: ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFFD97706),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            onPressed: (saving || trip.isBloqueadoPorLiquidacion)
                                ? null
                                : () async {
                                    final isLiveContainerOp = editTipoOp != TripModel.opCargaGeneral;
                                    final liveCont = isLiveContainerOp ? containerCtrl.text.trim() : '';
                                    if (isLiveContainerOp && liveCont.isNotEmpty) {
                                      final isoErr = ContainerValidator.validate(liveCont);
                                      if (isoErr != null) {
                                        ScaffoldMessenger.of(context).showSnackBar(
                                          SnackBar(
                                            content: Text('Contenedor ISO 6346 inválido: $isoErr'),
                                            backgroundColor: Colors.red,
                                          ),
                                        );
                                        return;
                                      }
                                    }
                                    if (selectedDriver != null &&
                                        !DispatchAvailabilityService.isDriverLaborallyActive(selectedDriver)) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            'Conductor bloqueado: ${DispatchAvailabilityService.describeLaboralBlock(selectedDriver)}.',
                                          ),
                                          backgroundColor: Colors.red,
                                        ),
                                      );
                                      return;
                                    }
                                    setDlgState(() => saving = true);
                                    try {
                                      final paradas = paradasCtrl.text
                                          .split(',')
                                          .map((s) => s.trim())
                                          .where((s) => s.isNotEmpty)
                                          .toList();
                                      await ref.read(tripRepositoryProvider).editarDespachoEnVivo(
                                            tripId: trip.id,
                                            tipoOperacion: editTipoOp,
                                            fechaProgramada: editDate,
                                            origin: originCtrl.text.trim(),
                                            client: clientCtrl.text.trim(),
                                            destination: destCtrl.text.trim(),
                                            paradasIntermedias: paradas,
                                            idChofer: selectedDriverId ?? '',
                                            driverName: selectedDriver?.nombre,
                                            vehicleId: selectedPlate ?? trip.vehicleId,
                                            patenteRemolque: selectedTrailer ?? '',
                                            tarifaFlete: parsedTarifa,
                                            pesoCargaTon: parsedPeso ?? 0.0,
                                            pesoTipo: isLiveContainerOp ? editPesoTipo : MopComplianceService.pesoTipoNeto,
                                            tipoContenedor: isLiveContainerOp ? (editTipoContenedor ?? '') : '',
                                            incluyeGenset: isLiveContainerOp ? editIncluyeGenset : false,
                                            containerNumber: isLiveContainerOp
                                                ? (liveCont.isEmpty ? '' : ContainerValidator.clean(liveCont))
                                                : '',
                                            guideNumber: guideCtrl.text.trim(),
                                            osNumber: osNumberCtrl.text.trim(),
                                            billingType: editBillingType,
                                            comisionTipoAplicado: comTipo,
                                            comisionPorcentajeAplicado: comPct,
                                            comisionMontoCalculado: calcComision,
                                            marcarConfirmacionCambio: (selectedDriverId ?? '').isNotEmpty,
                                          );
                                      if (ctx.mounted) {
                                        Navigator.pop(ctx);
                                        ScaffoldMessenger.of(context).showSnackBar(
                                          const SnackBar(
                                            content: Text('Servicio actualizado y notificado a cabina.'),
                                            backgroundColor: Color(0xFF059669),
                                          ),
                                        );
                                      }
                                    } catch (e) {
                                      if (context.mounted) {
                                        ScaffoldMessenger.of(context).showSnackBar(
                                          SnackBar(
                                            content: Text('Error al actualizar servicio: $e'),
                                            backgroundColor: Colors.red,
                                          ),
                                        );
                                      }
                                    } finally {
                                      if (ctx.mounted) setDlgState(() => saving = false);
                                    }
                                  },
                            icon: const Icon(Icons.save_rounded, size: 16),
                            label: const Text(
                              'Guardar Cambios y Notificar a Cabina',
                              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    originCtrl.dispose();
    clientCtrl.dispose();
    destCtrl.dispose();
    paradasCtrl.dispose();
    tarifaCtrl.dispose();
    pesoCtrl.dispose();
    containerCtrl.dispose();
    guideCtrl.dispose();
    osNumberCtrl.dispose();
  }

  /// Inicia un viaje `'Programado'` directamente desde Despacho Central (`ARQ-007`).
  Future<void> _startTripFromWeb(BuildContext context, TripModel trip) async {
    final adminUser = ref.read(currentUserProfileProvider).value;
    if (adminUser == null || adminUser.uid.isEmpty) return;
    try {
      await ref.read(tripRepositoryProvider).iniciarViajeDesdeWeb(
            tripId: trip.id,
            adminUid: adminUser.uid,
            adminNombre: adminUser.nombre,
          );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Viaje iniciado en ruta desde Web (${trip.vehicleId ?? trip.client}).'),
            backgroundColor: const Color(0xFF059669),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('No se pudo iniciar viaje: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  /// Actualiza el hito operativo de un viaje `'En Ruta'` desde Despacho Central (`ARQ-007`).
  Future<void> _updateMilestoneFromWeb(
    BuildContext context,
    TripModel trip,
    TripMilestone milestone,
  ) async {
    final adminUser = ref.read(currentUserProfileProvider).value;
    if (adminUser == null || adminUser.uid.isEmpty) return;
    try {
      await ref.read(tripRepositoryProvider).actualizarHitoDesdeWeb(
            tripId: trip.id,
            milestone: milestone,
            adminUid: adminUser.uid,
            adminNombre: adminUser.nombre,
          );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Hito actualizado: ${milestone.label}'),
            backgroundColor: const Color(0xFF059669),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('No se pudo actualizar hito: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  /// Abre `WebFinalizeTripDialog` para finalizar un viaje desde Web (`ARQ-007`).
  Future<void> _openWebFinalizeDialog(
    BuildContext context,
    TripModel trip,
    List<UserModel> drivers,
    List<VehicleModel> vehicles,
    CompanyConfigModel? config, {
    required bool allowFromProgramado,
  }) async {
    final closed = await WebFinalizeTripDialog.show(
      context: context,
      trip: trip,
      vehicles: vehicles,
      drivers: drivers,
      config: config,
      allowFromProgramado: allowFromProgramado,
    );
    if (closed == true && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('✓ Viaje finalizado desde Web y odómetro actualizado.'),
          backgroundColor: Color(0xFF059669),
        ),
      );
    }
  }

  Widget _buildRelayHistoryBlock(BuildContext ctx, List<Map<String, dynamic>> rawRelays) {
    final sorted = List<Map<String, dynamic>>.from(rawRelays)
      ..sort((a, b) {
        final fa = (a['fechaRelevo'] ?? a['fechaCierre'] ?? '').toString();
        final fb = (b['fechaRelevo'] ?? b['fechaCierre'] ?? '').toString();
        return fa.compareTo(fb);
      });
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: ctx.palette.bgSurfaceElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: ctx.palette.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.swap_horiz_rounded, size: 15, color: ctx.palette.accentText),
              const SizedBox(width: 6),
              Text(
                'HISTORIAL DE RELEVOS (${sorted.length})',
                style: TextStyle(
                  color: ctx.palette.textMuted,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ...sorted.map((leg) {
            final nombre = (leg['conductorNombre'] ?? leg['conductorId'] ?? 'Conductor').toString();
            final plate = (leg['patenteTracto'] ?? 'S/P').toString();
            final km = (leg['kmRecorridos'] as num?)?.toDouble() ?? 0.0;
            final fechaRaw = leg['fechaRelevo'] ?? leg['fechaCierre'];
            final parsedDate = fechaRaw is String ? DateTime.tryParse(fechaRaw) : null;
            final dateLabel = parsedDate != null ? DateFormat('dd/MM HH:mm').format(parsedDate) : '—';
            final estado = (leg['estadoTramo'] ?? '').toString();
            final isActiveLeg = estado == 'en_curso_relevo';
            return Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: Row(
                children: [
                  Icon(
                    isActiveLeg ? Icons.play_circle_outline : Icons.check_circle_outline,
                    size: 13,
                    color: isActiveLeg ? ctx.palette.accentText : ctx.palette.successText,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '$nombre · $plate',
                      style: TextStyle(
                        color: ctx.palette.textPrimary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text(
                    '${km.toStringAsFixed(1)} km · $dateLabel',
                    style: TextStyle(color: ctx.palette.textSecondary, fontSize: 11),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Future<void> _showRelayDialog(
    BuildContext context,
    TripModel trip,
    List<UserModel> drivers,
    List<VehicleModel> vehicles,
  ) async {
    if (trip.isBloqueadoPorLiquidacion || trip.status != 'En Ruta') return;
    final kmACtrl = TextEditingController();
    final motivoCtrl = TextEditingController();
    final tractos = vehicles
        .where((v) => v.isUnidadMotorizadaActiva && v.estadoOperativo == 'disponible')
        .toList();
    String? conductorBId;
    String selectedPlateB = trip.vehicleId ?? (tractos.isNotEmpty ? tractos.first.patente : '');
    final conductorA = drivers.where((d) => d.uid == trip.idChofer).firstOrNull;
    bool saving = false;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          backgroundColor: ctx.palette.bgSurface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text('Registrar Relevo en Ruta', style: TextStyle(color: ctx.palette.textPrimary, fontWeight: FontWeight.bold)),
          content: SizedBox(
            width: adminResponsiveDialogWidth(ctx, 440),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Conductor A actual: ${conductorA?.nombre ?? 'Sin asignar'} (${trip.vehicleId ?? 'Sin unidad'})',
                    style: TextStyle(color: ctx.palette.textSecondary, fontSize: 12.5),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String?>(
                    initialValue: conductorBId,
                    dropdownColor: ctx.palette.bgSurface,
                    style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
                    decoration: _deco(ctx, 'Conductor B (Relevo) *'),
                    items: drivers
                        .where((d) =>
                            d.uid != trip.idChofer &&
                            DispatchAvailabilityService.isDriverLaborallyActive(d))
                        .map((d) => DropdownMenuItem<String?>(value: d.uid, child: Text(d.nombre)))
                        .toList(),
                    onChanged: (v) => setDlgState(() => conductorBId = v),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: tractos.any((t) => t.patente == selectedPlateB)
                        ? selectedPlateB
                        : (tractos.isNotEmpty ? tractos.first.patente : null),
                    dropdownColor: ctx.palette.bgSurface,
                    style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
                    decoration: _deco(ctx, 'Unidad Motorizada para Tramo B'),
                    items: tractos
                        .map(
                          (v) => DropdownMenuItem(
                            value: v.patente,
                            child: Text(
                              '${v.patente} · ${VehicleSpecCatalog.shortMotorizedSubtypeLabel(v.subtipoVehiculo)}',
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setDlgState(() => selectedPlateB = v);
                    },
                  ),
                  const SizedBox(height: 12),
                  _txt(ctx, kmACtrl, 'KM Recorridos por Conductor A hasta posta *', isNumber: true),
                  const SizedBox(height: 12),
                  _txt(ctx, motivoCtrl, 'Motivo / Posta de relevo (opcional)'),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: saving ? null : () => Navigator.pop(ctx), child: const Text('Cancelar')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFD97706), foregroundColor: Colors.white),
              onPressed: saving
                  ? null
                  : () async {
                      final kmA = NumberUtils.parseClDecimal(kmACtrl.text) ?? -1;
                      if (conductorBId == null || kmA < 0) return;
                      setDlgState(() => saving = true);
                      try {
                        final conductorB = drivers.firstWhere((d) => d.uid == conductorBId);
                        final currentUser = ref.read(currentUserProfileProvider).value;
                        await ref.read(adminRepositoryProvider).registrarRelevoViaje(
                              tripId: trip.id,
                              idEmpresa: trip.idEmpresa,
                              conductorAId: trip.idChofer,
                              conductorANombre: conductorA?.nombre ?? 'Conductor A',
                              patenteTractoA: trip.vehicleId ?? '',
                              kmTramoA: kmA,
                              conductorBId: conductorB.uid,
                              conductorBNombre: conductorB.nombre,
                              patenteTractoB: selectedPlateB,
                              adminUid: currentUser?.uid ?? '',
                              adminNombre: currentUser?.nombre,
                              motivo: motivoCtrl.text.trim().isNotEmpty ? motivoCtrl.text.trim() : null,
                            );
                        if (ctx.mounted) {
                          Navigator.pop(ctx);
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('Relevo registrado hacia ${conductorB.nombre}.'),
                              backgroundColor: const Color(0xFF059669),
                            ),
                          );
                        }
                      } catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('No se pudo registrar el relevo: $e'),
                              backgroundColor: Colors.red,
                            ),
                          );
                        }
                      } finally {
                        if (ctx.mounted) setDlgState(() => saving = false);
                      }
                    },
              child: const Text('Confirmar Relevo'),
            ),
          ],
        ),
      ),
    );
    kmACtrl.dispose();
    motivoCtrl.dispose();
  }

  Widget _buildRightColumn({
    required BuildContext context,
    required Color cardBg,
    required Color cardBorder,
    required Color titleColor,
    required List<TripModel> trips,
    required List<UserModel> drivers,
    required List<VehicleModel> vehicles,
    required List<ClientTariffModel> clients,
    required List<FleetUnitStatus> fleetStatuses,
    required List<DriverAvailabilityStatus> driverStatuses,
    required CompanyConfigModel? config,
    required UserModel? selectedDriver,
    _RightColumnSection section = _RightColumnSection.both,
  }) {
    final dayStart = DateTime(_scheduleDate.year, _scheduleDate.month, _scheduleDate.day);
    final dayEnd = dayStart.add(const Duration(days: 1));
    final draftServices = trips
        .where((t) => t.status == 'Borrador')
        .toList()
      ..sort((a, b) => b.startDate.compareTo(a.startDate));
    final dayServices = trips.where((t) {
      if (t.status == 'Borrador') return false;
      final refDate = t.fechaProgramada ?? t.startDate;
      return !refDate.isBefore(dayStart) && refDate.isBefore(dayEnd);
    }).toList()
      ..sort((a, b) => (a.fechaProgramada ?? a.startDate).compareTo(b.fechaProgramada ?? b.startDate));

    final conflictsByTrip = DispatchAvailabilityService.detectScheduleConflicts(dayServices);
    final filteredServices = dayServices.where((t) {
      final refDate = t.fechaProgramada ?? t.startDate;
      return DispatchAvailabilityService.matchesTurnBlock(refDate, _turnFilter);
    }).toList();

    final driverNames = {for (final d in drivers) d.uid: d.nombre};
    final kmEst = ContractedRouteTariff.parseKmEstimados(_kmEstimadosCtrl.text) ?? 0.0;
    final peajesEst = NumberUtils.parseClpInt(_peajesEstCtrl.text)?.toDouble() ?? 0.0;
    final estMins = (_estimatedDurationMinutes != null && _estimatedDurationMinutes! > 0)
        ? _estimatedDurationMinutes!.round()
        : (kmEst > 0 ? ((kmEst / 60.0) * 60.0).round() : 0);
    final estTimeLabel = estMins >= 60
        ? '${estMins ~/ 60}h ${estMins % 60}m'
        : (estMins > 0 ? '${estMins}m' : '—');

    final geom = _computeCorridorGeometry();
    final rawNodes = geom.rawNodes;
    final displayNodes = rawNodes.isNotEmpty ? rawNodes : const ['Origen', 'Cliente / Planta', 'Destino Final'];
    final resolvedStops = geom.resolvedStops;
    final missingNodes = geom.missingNodes;
    final currentCoordKey = geom.currentCoordKey;
    final isRealRoadPolyline = geom.isRealRoadPolyline;
    final corridorPolyline = geom.corridorPolyline;

    final selectedUnitForTolls = vehicles
        .where((v) => v.isUnidadMotorizadaActiva && v.patente == _selectedTractorPlate)
        .firstOrNull;
    final corridorTolls = DispatchTollEstimatorService.estimateAlongCorridor(
      polyline: corridorPolyline,
      tollPlazas: _tollPlazas,
      vehicle: selectedUnitForTolls,
      isRealRoadPolyline: isRealRoadPolyline,
    );

    final mergedMarkers = DispatchKmCascadeCalculator.mergeRoundTripMarkers(resolvedStops);
    final mapBoundsPoints = corridorPolyline.length >= 2
        ? corridorPolyline
        : resolvedStops.map((s) => s.point).toList();
    final mapKey = ValueKey(
      '$currentCoordKey|road:$isRealRoadPolyline|pts:${corridorPolyline.length}',
    );

    final mapCard = Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF141820),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF232936)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.alt_route_rounded, color: Color(0xFFF59E0B), size: 18),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Monitoreo y Corredor de Ruta',
                  style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.bold),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
                  if (_selectedTractorPlate != null && _selectedTractorPlate!.trim().isNotEmpty)
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        foregroundColor: const Color(0xFFFBBF24),
                        backgroundColor: const Color(0xFFF59E0B).withValues(alpha: 0.14),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                      onPressed: () {
                        ref.read(selectedControlTowerPlateProvider.notifier).state = _selectedTractorPlate;
                        widget.onOpenControlTower?.call();
                      },
                      icon: const Icon(Icons.satellite_alt_outlined, size: 14),
                      label: const Text('Ver unidad en Torre de Control', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (int i = 0; i < displayNodes.length; i++) ...[
                    if (i > 0) const Icon(Icons.arrow_forward, size: 13, color: Colors.white38),
                    Builder(
                      builder: (_) {
                        final label = displayNodes[i];
                        final coord = rawNodes.isNotEmpty
                            ? DispatchKmCascadeCalculator.findGeofenceCoord(label, _geofenceCoords)
                            : null;
                        final hasCoord = coord != null;
                        final dotColor = hasCoord ? const Color(0xFF22C55E) : const Color(0xFFF59E0B);
                        final tip = hasCoord
                            ? 'Georreferenciado: ${coord.lat.toStringAsFixed(4)}, ${coord.lng.toStringAsFixed(4)}'
                            : 'Sin geocerca/coordenadas encontradas';
                        return Tooltip(
                          message: tip,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                            decoration: BoxDecoration(
                              color: i == displayNodes.length - 1
                                  ? const Color(0xFFF59E0B).withValues(alpha: 0.2)
                                  : Colors.white.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: i == displayNodes.length - 1 ? const Color(0xFFF59E0B) : Colors.white12,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 7,
                                  height: 7,
                                  decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  label,
                                  style: TextStyle(
                                    color: i == displayNodes.length - 1 ? const Color(0xFFFBBF24) : Colors.white,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 10),
              // Mini mapa interactivo del corredor
              if (resolvedStops.length >= 2 && mapBoundsPoints.length >= 2)
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: SizedBox(
                    height: 195,
                    width: double.infinity,
                    child: FlutterMap(
                      key: mapKey,
                      options: MapOptions(
                        initialCameraFit: CameraFit.bounds(
                          bounds: LatLngBounds.fromPoints(mapBoundsPoints),
                          padding: const EdgeInsets.all(28),
                        ),
                        interactionOptions: const InteractionOptions(
                          flags: InteractiveFlag.pinchZoom | InteractiveFlag.drag | InteractiveFlag.doubleTapZoom,
                        ),
                      ),
                      children: [
                        TileLayer(
                          urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                          userAgentPackageName: 'cl.bitacora.tms',
                        ),
                        if (corridorPolyline.length >= 2)
                          PolylineLayer(
                            polylines: [
                              Polyline(
                                points: corridorPolyline,
                                color: isRealRoadPolyline
                                    ? const Color(0xFFF59E0B)
                                    : const Color(0xFFF59E0B).withValues(alpha: 0.55),
                                strokeWidth: isRealRoadPolyline ? 4.2 : 3.2,
                              ),
                            ],
                          ),
                        MarkerLayer(
                          markers: mergedMarkers.map((stop) {
                            final isCombined = stop.badge.contains('/');
                            return Marker(
                              point: stop.point,
                              width: isCombined ? 38 : 28,
                              height: 28,
                              child: Tooltip(
                                message: stop.tooltip,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 5),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF141820),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(color: const Color(0xFFF59E0B), width: 2),
                                  ),
                                  alignment: Alignment.center,
                                  child: Text(
                                    stop.badge,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ],
                    ),
                  ),
                )
              else
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.map_outlined, color: Color(0xFFF59E0B), size: 16),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          missingNodes.isNotEmpty
                              ? 'Faltan coordenadas de geocerca para: ${missingNodes.join(', ')}. Selecciona una sugerencia o usa Recalcular KM.'
                              : 'Ingresa al menos 2 paradas georreferenciadas para visualizar el corredor en el mapa.',
                          style: const TextStyle(color: Colors.white70, fontSize: 11),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 12,
                runSpacing: 6,
                children: [
                  Text(
                    'KM Est.: ${kmEst > 0 ? '${_formatDecimalKm(kmEst)} km' : '—'}',
                    key: const Key('corridor_km_summary_text'),
                    style: const TextStyle(color: Color(0xFFFBBF24), fontSize: 11.5, fontWeight: FontWeight.bold),
                  ),
                  Text(
                    'Tiempo Aprox.: $estTimeLabel',
                    style: const TextStyle(color: Colors.white70, fontSize: 11.5),
                  ),
                  Text(
                    'Peajes: ${NumberUtils.formatClp(peajesEst)}',
                    key: const Key('corridor_tolls_summary_text'),
                    style: const TextStyle(color: Colors.white70, fontSize: 11.5),
                  ),
                ],
              ),
              if (corridorTolls.hasTolls) ...[
                const SizedBox(height: 8),
                Container(
                  key: const Key('corridor_detected_tolls_panel'),
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFF59E0B).withValues(alpha: 0.3)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.toll_outlined, size: 14, color: Color(0xFFFBBF24)),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Plazas de peaje detectadas (${corridorTolls.passes.length}) · ${NumberUtils.formatClp(corridorTolls.totalEstimado)}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if ((peajesEst - corridorTolls.totalEstimado).abs() >= 1.0 &&
                              corridorTolls.totalEstimado > 0)
                            TextButton(
                              style: TextButton.styleFrom(
                                foregroundColor: const Color(0xFFFBBF24),
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              onPressed: () {
                                setState(() {
                                  _peajesEstCtrl.text = corridorTolls.totalEstimado.round().toString();
                                  _peajesSourceLabel = 'Peajes Vial';
                                  _manualPeajesCoordsKey = null;
                                  _selectedTramoPeajesEstimados = null;
                                });
                                _syncDraftToProvider();
                              },
                              child: Text(
                                'Usar ${NumberUtils.formatClp(corridorTolls.totalEstimado)}',
                                style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 5,
                        children: corridorTolls.grouped.map((g) {
                          final mult = g.passCount > 1 ? ' ×${g.passCount}' : '';
                          final tagNote = g.peaje.admiteTag ? ' · TAG' : '';
                          return Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: Colors.white12),
                            ),
                            child: Text(
                              '${g.peaje.nombre}$mult · ${NumberUtils.formatClp(g.totalTarifa)}$tagNote',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 4),
              Text(
                'Unidad: ${_selectedTractorPlate ?? 'Por asignar'}'
                '${selectedUnitForTolls != null ? ' (${VehicleSpecCatalog.shortMotorizedSubtypeLabel(selectedUnitForTolls.subtipoVehiculo)})' : ''}'
                '${_selectedTrailerPlate != null ? ' + $_selectedTrailerPlate' : ''}'
                ' · Chofer: ${selectedDriver?.nombre ?? 'Por asignar'}',
                style: const TextStyle(color: Colors.white60, fontSize: 11),
              ),
            ],
          ),
        );

    if (section == _RightColumnSection.mapOnly) {
      return mapCard;
    }

    final scheduleCard = Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: _tabButton(
                              context,
                              label: 'Cronograma (${dayServices.length})',
                              active: _rightPanelTab == 0,
                              onTap: () => setState(() => _rightPanelTab = 0),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _tabButton(
                              context,
                              label: 'Borradores (${draftServices.length})',
                              active: _rightPanelTab == 1,
                              onTap: () => setState(() => _rightPanelTab = 1),
                            ),
                          ),
                        ],
                      ),
                      if (_rightPanelTab == 0) ...[
                        const SizedBox(height: 10),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Flexible(
                              child: Text(
                                'Cronograma Diario',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: titleColor, fontSize: 14, fontWeight: FontWeight.bold),
                              ),
                            ),
                            Row(
                              children: [
                                IconButton(
                                  icon: Icon(Icons.chevron_left, size: 18, color: context.palette.textSecondary),
                                  constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                                  padding: EdgeInsets.zero,
                                  onPressed: () => setState(
                                    () => _scheduleDate = _scheduleDate.subtract(const Duration(days: 1)),
                                  ),
                                ),
                                InkWell(
                                  onTap: () async {
                                    final picked = await showHeirlogDatePicker(
                                      context: context,
                                      initialDate: _scheduleDate,
                                      firstDate: DateTime(2024),
                                      lastDate: DateTime.now().add(const Duration(days: 180)),
                                    );
                                    if (!mounted) return;
                                    if (picked != null) setState(() => _scheduleDate = picked);
                                  },
                                  child: Text(
                                    DateFormat('dd/MM/yyyy').format(_scheduleDate),
                                    style: TextStyle(
                                      color: context.palette.accentText,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  icon: Icon(Icons.chevron_right, size: 18, color: context.palette.textSecondary),
                                  constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                                  padding: EdgeInsets.zero,
                                  onPressed: () => setState(
                                    () => _scheduleDate = _scheduleDate.add(const Duration(days: 1)),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            _turnChip('Todos (${dayServices.length})', 'todos'),
                            _turnChip('AM 06-14h', 'am'),
                            _turnChip('PM 14-22h', 'pm'),
                            _turnChip('Noche 22-06h', 'noche'),
                          ],
                        ),
                      ] else ...[
                        const SizedBox(height: 8),
                        Text(
                          'Borradores guardados listos para retomar o despachar.',
                          style: TextStyle(color: context.palette.textSecondary, fontSize: 11.5),
                        ),
                      ],
                    ],
                  ),
                ),
                Divider(color: cardBorder, height: 1),
                Expanded(
                  child: _rightPanelTab == 1
                      ? (draftServices.isEmpty
                          ? Center(
                              child: Text(
                                'No hay borradores guardados.',
                                style: TextStyle(color: context.palette.textMuted, fontSize: 13),
                              ),
                            )
                          : ListView.separated(
                              padding: const EdgeInsets.all(12),
                              itemCount: draftServices.length,
                              separatorBuilder: (_, _) => const SizedBox(height: 8),
                              itemBuilder: (ctx, i) {
                                final d = draftServices[i];
                                final refTime = d.fechaProgramada ?? d.startDate;
                                final fare = d.tarifaFlete ?? d.value;
                                final isBeingEdited = _editingDraftTripId == d.id;
                                return Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: context.palette.bgSurfaceElevated,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: isBeingEdited ? const Color(0xFFD97706) : cardBorder,
                                      width: isBeingEdited ? 1.5 : 1.0,
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                        children: [
                                          Text(
                                            DateFormat('dd/MM · HH:mm').format(refTime),
                                            style: TextStyle(
                                              color: context.palette.accentText,
                                              fontWeight: FontWeight.bold,
                                              fontSize: 11.5,
                                            ),
                                          ),
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: context.palette.accentSoft,
                                              borderRadius: BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              isBeingEdited ? 'Editando' : 'Borrador',
                                              style: TextStyle(
                                                color: context.palette.accentText,
                                                fontSize: 10.5,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        '${d.client.isNotEmpty ? d.client : 'Sin cliente'} → ${d.puntoDescarga ?? d.destination}',
                                        style: TextStyle(
                                          color: titleColor,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      const SizedBox(height: 4),
                                      Row(
                                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                        children: [
                                          Expanded(
                                            child: Text(
                                              '${d.vehicleId ?? 'Sin unidad'} · ${driverNames[d.idChofer] ?? 'Sin chofer'}',
                                              style: TextStyle(color: context.palette.textSecondary, fontSize: 11.5),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          Text(
                                            fare > 0 ? '\$${_clp.format(fare)}' : 'Tarifa pendiente',
                                            style: TextStyle(
                                              color: fare > 0
                                                  ? const Color(0xFF059669)
                                                  : context.palette.textMuted,
                                              fontWeight: FontWeight.bold,
                                              fontSize: 11.5,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                      Wrap(
                                        spacing: 6,
                                        runSpacing: 4,
                                        alignment: WrapAlignment.end,
                                        children: [
                                          TextButton.icon(
                                            style: TextButton.styleFrom(
                                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                              minimumSize: Size.zero,
                                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                            ),
                                            onPressed: () => _loadDraftTripIntoForm(d, clients, config),
                                            icon: const Icon(Icons.edit_note_rounded, size: 14),
                                            label: const Text('Retomar en Despacho', style: TextStyle(fontSize: 11)),
                                          ),
                                          TextButton.icon(
                                            style: TextButton.styleFrom(
                                              foregroundColor: const Color(0xFF059669),
                                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                              minimumSize: Size.zero,
                                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                            ),
                                            onPressed: () => _dispatchDraftNow(
                                              context: context,
                                              draft: d,
                                              clients: clients,
                                              fleetStatuses: fleetStatuses,
                                              driverStatuses: driverStatuses,
                                              config: config,
                                            ),
                                            icon: const Icon(Icons.send_rounded, size: 13),
                                            label: const Text('Despachar ahora', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                                          ),
                                          TextButton.icon(
                                            style: TextButton.styleFrom(
                                              foregroundColor: context.palette.dangerText,
                                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                              minimumSize: Size.zero,
                                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                            ),
                                            onPressed: () => _confirmAndDeleteDraft(context, d, config),
                                            icon: const Icon(Icons.delete_outline, size: 13),
                                            label: const Text('Eliminar', style: TextStyle(fontSize: 11)),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ))
                      : (filteredServices.isEmpty
                      ? Center(
                          child: Text(
                            'Sin servicios en este bloque horario.',
                            style: TextStyle(color: context.palette.textMuted, fontSize: 13),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.all(12),
                          itemCount: filteredServices.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (ctx, i) {
                            final t = filteredServices[i];
                            final refTime = t.fechaProgramada ?? t.startDate;
                            final fare = t.tarifaFlete ?? t.value;
                            final conflicts = conflictsByTrip[t.id] ?? const <String>[];
                            final sLow = t.status.toLowerCase();
                            final isCancelled = sLow == 'cancelado';
                            final isLocked = t.isBloqueadoPorLiquidacion;
                            final isDarkTheme = Theme.of(context).brightness == Brightness.dark;
                            final isProgramado = sLow == 'programado';
                            final isEnRuta = sLow == 'en ruta';
                            final canRelay = !isCancelled && !isLocked && isEnRuta;
                            final assignedDriver = drivers.where((d) => d.uid == t.idChofer).firstOrNull;
                            final isPassiveDriver = assignedDriver?.isChoferPasivo ?? false;

                            return Opacity(
                              opacity: isCancelled ? 0.72 : 1.0,
                              child: Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: context.palette.bgSurfaceElevated,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: !isCancelled && conflicts.isNotEmpty
                                        ? const Color(0xFFD97706)
                                        : cardBorder,
                                    width: !isCancelled && conflicts.isNotEmpty ? 1.4 : 1.0,
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                      children: [
                                        Text(
                                          DateFormat('HH:mm').format(refTime),
                                          style: TextStyle(
                                            color: isCancelled
                                                ? context.palette.textSecondary
                                                : context.palette.accentText,
                                            fontWeight: FontWeight.bold,
                                            fontSize: 12,
                                            fontFeatures: const [FontFeature.tabularFigures()],
                                          ),
                                        ),
                                        Row(
                                          children: [
                                            if (t.tramosRelevo != null && t.tramosRelevo!.isNotEmpty)
                                              Padding(
                                                padding: const EdgeInsets.only(right: 6),
                                                child: Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                                  decoration: BoxDecoration(
                                                    color: context.palette.accentSoft,
                                                    borderRadius: BorderRadius.circular(5),
                                                  ),
                                                  child: Text(
                                                    'Relevo (${t.tramosRelevo!.length})',
                                                    style: TextStyle(
                                                      color: context.palette.accentText,
                                                      fontSize: 9.5,
                                                      fontWeight: FontWeight.bold,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            if (isLocked)
                                              Padding(
                                                padding: const EdgeInsets.only(right: 6),
                                                child: Tooltip(
                                                  message: 'Viaje bloqueado por liquidación/facturación',
                                                  child: Icon(
                                                    Icons.lock_outline,
                                                    size: 13,
                                                    color: context.palette.dangerText,
                                                  ),
                                                ),
                                              ),
                                            if (!isCancelled && t.requiereConfirmacionCambio)
                                              Padding(
                                                padding: const EdgeInsets.only(right: 6),
                                                child: Icon(
                                                  Icons.notifications_active_outlined,
                                                  size: 14,
                                                  color: context.palette.accentText,
                                                ),
                                              ),
                                            if (isCancelled)
                                              Container(
                                                padding: const EdgeInsets.symmetric(
                                                  horizontal: 7,
                                                  vertical: 2,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: isDarkTheme
                                                      ? context.palette.dangerSoft
                                                      : const Color(0xFFFEE2E2),
                                                  borderRadius: BorderRadius.circular(6),
                                                  border: Border.all(
                                                    color: (isDarkTheme
                                                            ? context.palette.dangerText
                                                            : const Color(0xFFB91C1C))
                                                        .withValues(alpha: 0.28),
                                                  ),
                                                ),
                                                child: Text(
                                                  t.status,
                                                  style: TextStyle(
                                                    color: isDarkTheme
                                                        ? context.palette.dangerText
                                                        : const Color(0xFFB91C1C),
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                              )
                                            else
                                              Text(
                                                t.status,
                                                style: TextStyle(
                                                  color: context.palette.infoText,
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                          ],
                                        ),
                                      ],
                                    ),
                                    if (!isCancelled && conflicts.isNotEmpty) ...[
                                      const SizedBox(height: 4),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: context.palette.accentSoft,
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          '⚠ ${conflicts.toSet().join(' · ')}',
                                          style: TextStyle(
                                            color: context.palette.accentText,
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ],
                                    const SizedBox(height: 4),
                                    Text(
                                      '${t.client} → ${t.destination}',
                                      style: TextStyle(
                                        color: isCancelled
                                            ? context.palette.textSecondary
                                            : titleColor,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 13,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    const SizedBox(height: 4),
                                    Row(
                                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                      children: [
                                        Expanded(
                                          child: Wrap(
                                            spacing: 5,
                                            runSpacing: 2,
                                            crossAxisAlignment: WrapCrossAlignment.center,
                                            children: [
                                              Text(
                                                '${t.vehicleId ?? 'Sin unidad'} · ${driverNames[t.idChofer] ?? 'Sin chofer'}',
                                                style: TextStyle(color: context.palette.textSecondary, fontSize: 11.5),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                              if (isPassiveDriver)
                                                Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                                  decoration: BoxDecoration(
                                                    color: const Color(0xFF8B5CF6).withValues(alpha: 0.14),
                                                    borderRadius: BorderRadius.circular(4),
                                                  ),
                                                  child: const Text(
                                                    'SOLO WEB',
                                                    style: TextStyle(
                                                      color: Color(0xFF8B5CF6),
                                                      fontSize: 8.5,
                                                      fontWeight: FontWeight.w800,
                                                    ),
                                                  ),
                                                ),
                                              if (t.osNumber != null)
                                                Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                                  decoration: BoxDecoration(
                                                    color: context.palette.infoSoft,
                                                    borderRadius: BorderRadius.circular(4),
                                                  ),
                                                  child: Text(
                                                    'OS: ${t.osNumber}',
                                                    style: TextStyle(
                                                      color: context.palette.infoText,
                                                      fontSize: 8.5,
                                                      fontWeight: FontWeight.w700,
                                                    ),
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                        Text(
                                          '\$${_clp.format(fare)}',
                                          style: TextStyle(
                                            color: isCancelled
                                                ? context.palette.textSecondary
                                                : const Color(0xFF059669),
                                            fontWeight: FontWeight.bold,
                                            fontSize: 12,
                                            fontFeatures: const [FontFeature.tabularFigures()],
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (isEnRuta && t.hitoActual != null && t.hitoActual!.trim().isNotEmpty) ...[
                                      const SizedBox(height: 3),
                                      Text(
                                        'Hito: ${t.hitoActual}',
                                        style: TextStyle(color: context.palette.infoText, fontSize: 10.5, fontWeight: FontWeight.w600),
                                      ),
                                    ],
                                    if (!isCancelled) ...[
                                      const SizedBox(height: 6),
                                      Wrap(
                                        alignment: WrapAlignment.end,
                                        spacing: 4,
                                        runSpacing: 4,
                                        children: [
                                          if (isProgramado && !isLocked) ...[
                                            TextButton.icon(
                                              style: TextButton.styleFrom(
                                                foregroundColor: context.palette.infoText,
                                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                                minimumSize: Size.zero,
                                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                              ),
                                              onPressed: () => _startTripFromWeb(context, t),
                                              icon: const Icon(Icons.play_arrow_rounded, size: 14),
                                              label: const Text('Iniciar en Ruta', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                                            ),
                                            TextButton.icon(
                                              style: TextButton.styleFrom(
                                                foregroundColor: const Color(0xFF059669),
                                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                                minimumSize: Size.zero,
                                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                              ),
                                              onPressed: () => _openWebFinalizeDialog(
                                                context,
                                                t,
                                                drivers,
                                                vehicles,
                                                config,
                                                allowFromProgramado: true,
                                              ),
                                              icon: const Icon(Icons.task_alt_rounded, size: 13),
                                              label: const Text('Finalizar Web', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                                            ),
                                          ],
                                          if (isEnRuta && !isLocked) ...[
                                            PopupMenuButton<TripMilestone>(
                                              tooltip: 'Actualizar hito desde Web',
                                              onSelected: (m) => _updateMilestoneFromWeb(context, t, m),
                                              itemBuilder: (_) => const [
                                                PopupMenuItem(value: TripMilestone.enRutaOrigen, child: Text('En Ruta a Origen')),
                                                PopupMenuItem(value: TripMilestone.enFaenaCarga, child: Text('En Faena (Carga / Retiro)')),
                                                PopupMenuItem(value: TripMilestone.enRutaDestino, child: Text('En Ruta a Destino')),
                                                PopupMenuItem(value: TripMilestone.enDestinoDescarga, child: Text('Llegada a Destino (Descarga)')),
                                                PopupMenuItem(value: TripMilestone.retornoBase, child: Text('Retorno a Base / Cierre')),
                                              ],
                                              child: Padding(
                                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                                                child: Row(
                                                  mainAxisSize: MainAxisSize.min,
                                                  children: [
                                                    Icon(Icons.flag_outlined, size: 13, color: context.palette.infoText),
                                                    const SizedBox(width: 3),
                                                    Text(
                                                      'Hito',
                                                      style: TextStyle(
                                                        color: context.palette.infoText,
                                                        fontSize: 11,
                                                        fontWeight: FontWeight.bold,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                            TextButton.icon(
                                              style: TextButton.styleFrom(
                                                foregroundColor: const Color(0xFF059669),
                                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                                minimumSize: Size.zero,
                                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                              ),
                                              onPressed: () => _openWebFinalizeDialog(
                                                context,
                                                t,
                                                drivers,
                                                vehicles,
                                                config,
                                                allowFromProgramado: false,
                                              ),
                                              icon: const Icon(Icons.task_alt_rounded, size: 13),
                                              label: const Text('Finalizar Web', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                                            ),
                                          ],
                                          Tooltip(
                                            message: isLocked
                                                ? 'Viaje bloqueado por liquidación/facturación'
                                                : 'Editar servicio',
                                            child: TextButton.icon(
                                              style: TextButton.styleFrom(
                                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                                minimumSize: Size.zero,
                                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                              ),
                                              onPressed: isLocked
                                                  ? null
                                                  : () => _showLiveEditDialog(context, t, drivers, vehicles, config),
                                              icon: Icon(isLocked ? Icons.lock_outline : Icons.edit_outlined, size: 13),
                                              label: Text(isLocked ? 'Bloqueado' : 'Editar', style: const TextStyle(fontSize: 11)),
                                            ),
                                          ),
                                          if (canRelay)
                                            TextButton.icon(
                                              style: TextButton.styleFrom(
                                                foregroundColor: context.palette.accentText,
                                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                                minimumSize: Size.zero,
                                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                              ),
                                              onPressed: () => _showRelayDialog(context, t, drivers, vehicles),
                                              icon: const Icon(Icons.swap_horiz_rounded, size: 14),
                                              label: const Text('Relevo', style: TextStyle(fontSize: 11)),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            );
                          },
                        )),
                ),
              ],
            ),
          );

    if (section == _RightColumnSection.scheduleOnly) {
      return scheduleCard;
    }

    return Column(
      children: [
        mapCard,
        const SizedBox(height: 14),
        Expanded(child: scheduleCard),
      ],
    );
  }

  Widget _metricItem(BuildContext context, String label, String value, Color valueColor) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: TextStyle(color: context.palette.textMuted, fontSize: 10.5)),
        Text(
          value,
          style: TextStyle(
            color: valueColor,
            fontSize: 12,
            fontWeight: FontWeight.bold,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  Widget _turnChip(String label, String value) {
    final active = _turnFilter == value;
    return ChoiceChip(
      label: Text(
        label,
        style: TextStyle(
          color: active ? const Color(0xFFD97706) : context.palette.textSecondary,
          fontWeight: active ? FontWeight.bold : FontWeight.w500,
          fontSize: 11,
        ),
      ),
      selected: active,
      selectedColor: context.palette.accentSoft,
      backgroundColor: context.palette.bgSurfaceElevated,
      side: BorderSide(color: active ? const Color(0xFFD97706) : context.palette.borderSubtle),
      visualDensity: VisualDensity.compact,
      onSelected: (_) => setState(() => _turnFilter = value),
    );
  }

  Widget _tabButton(BuildContext context, {required String label, required bool active, required VoidCallback onTap}) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          color: active ? context.palette.accentSoft : context.palette.bgSurfaceElevated,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: active ? const Color(0xFFD97706) : context.palette.borderSubtle),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              color: active ? context.palette.accentText : context.palette.textSecondary,
              fontSize: 11.5,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      ),
    );
  }

  Widget _opChip(String label, String value) {
    final active = _tipoOperacion == value;
    return ChoiceChip(
      label: Text(
        label,
        style: TextStyle(
          color: active ? const Color(0xFFD97706) : context.palette.textSecondary,
          fontWeight: active ? FontWeight.bold : FontWeight.w500,
          fontSize: 12,
        ),
      ),
      selected: active,
      selectedColor: context.palette.accentSoft,
      backgroundColor: context.palette.bgSurfaceElevated,
      side: BorderSide(color: active ? const Color(0xFFD97706) : context.palette.borderSubtle),
      onSelected: (_) {
        setState(() {
          _tipoOperacion = value;
          // ARQ-011: al pasar a carga_general, limpiar inmediatamente campos exclusivos de contenedor
          if (value == TripModel.opCargaGeneral) {
            _containerCtrl.clear();
            _tipoContenedor = null;
            _incluyeGenset = false;
            _pesoTipo = MopComplianceService.pesoTipoNeto;
          }
        });
        _syncDraftToProvider();
      },
    );
  }

  InputDecoration _deco(BuildContext context, String label, {String? hint}) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      labelStyle: TextStyle(color: context.palette.textSecondary, fontSize: 12.5, height: 1.25),
      floatingLabelStyle: TextStyle(color: context.palette.textSecondary, fontSize: 12.5, height: 1.25),
      filled: true,
      fillColor: context.palette.bgSurfaceElevated,
      contentPadding: const EdgeInsets.fromLTRB(12, 16, 12, 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: context.palette.borderSubtle),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: context.palette.borderSubtle),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: context.palette.accent, width: 1.4),
      ),
      isDense: false,
    );
  }

  List<String> _buildTenantPlaceSuggestions(List<ClientTariffModel> clients) {
    final names = <String>{..._knownGeofenceNames};
    for (final c in clients) {
      final clientKey = DispatchKmCascadeCalculator.normalizePlace(c.razonSocial);
      if (clientKey.isNotEmpty) names.add(clientKey);
      for (final g in c.geocercasAsociadas) {
        final geoKey = DispatchKmCascadeCalculator.normalizePlace(g);
        if (geoKey.isNotEmpty) names.add(geoKey);
      }
      for (final t in c.tramosContratados) {
        final o = DispatchKmCascadeCalculator.normalizePlace(t.origen);
        final p = DispatchKmCascadeCalculator.normalizePlace(t.clientePlanta);
        final d = DispatchKmCascadeCalculator.normalizePlace(t.destino);
        if (o.isNotEmpty) names.add(o);
        if (p.isNotEmpty) names.add(p);
        if (d.isNotEmpty) names.add(d);
      }
    }
    return names.toList()..sort();
  }

  Widget _geoTxt(
    BuildContext context,
    TextEditingController ctrl,
    String label,
  ) {
    final suggestions = _tenantPlaceSuggestions.isNotEmpty ? _tenantPlaceSuggestions : _knownGeofenceNames;
    if (suggestions.isEmpty) {
      return _txt(context, ctrl, label);
    }
    return Autocomplete<String>(
      initialValue: TextEditingValue(text: ctrl.text),
      optionsBuilder: (textEditingValue) {
        final q = DispatchKmCascadeCalculator.normalizePlace(textEditingValue.text);
        if (q.isEmpty) return suggestions.take(12);
        return suggestions.where((name) => name.contains(q)).take(12);
      },
      onSelected: (selection) {
        ctrl.text = selection;
        setState(() => _onRouteStopsChanged(immediate: true));
      },
      fieldViewBuilder: (ctx, fieldCtrl, focusNode, onFieldSubmitted) {
        if (fieldCtrl.text != ctrl.text && !focusNode.hasFocus) {
          fieldCtrl.text = ctrl.text;
        }
        return TextField(
          controller: fieldCtrl,
          focusNode: focusNode,
          style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
          decoration: _deco(ctx, label).copyWith(
            suffixIcon: Icon(Icons.location_on_outlined, size: 15, color: ctx.palette.textMuted),
          ),
          onChanged: (val) {
            ctrl.text = val;
            setState(() => _onRouteStopsChanged(immediate: false));
          },
        );
      },
    );
  }

  Widget _txt(
    BuildContext context,
    TextEditingController ctrl,
    String label, {
    String? hint,
    bool isNumber = false,
    bool uppercase = false,
  }) {
    return TextField(
      controller: ctrl,
      keyboardType: isNumber ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.text,
      textCapitalization: uppercase ? TextCapitalization.characters : TextCapitalization.none,
      style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
      decoration: _deco(context, label, hint: hint),
      onChanged: (_) => setState(() {}),
    );
  }
}

