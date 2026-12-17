import 'dart:async';
import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

const Object _draftUnset = Object();

/// Estado inmutable del borrador local de "Nueva Asignación de Servicio" en Despacho Central.
/// Persiste en memoria (Riverpod sin autoDispose) y en almacenamiento local del navegador
/// (`SharedPreferences`) con aislamiento por `idEmpresa` y `uid` — 0 lecturas/escrituras Firestore.
class DispatchDraftState {
  final String tipoOperacion; // 'importacion' | 'exportacion' | 'carga_general'
  final String? selectedClientId;
  final String? selectedTariffId;
  final String origin;
  final String client;
  final String destination;
  final List<String> intermediateStops;
  final String containerNumber;
  final String guideNumber;
  final String osNumber;
  final String billingType; // 'OS' | 'OT' | 'Directo'
  final String pesoTipo; // 'neto' | 'vgm'
  final String? tipoContenedor;
  final bool incluyeGenset;
  final bool documentosPendientes;
  final String tarifaFlete;
  final String pesoCargaTon;
  final String? fechaProgramadaIso;
  final bool hasCustomDate;
  final String? selectedDriverId;
  final String? selectedTractorPlate;
  final String? selectedTrailerPlate;
  final String kmEstimados;
  final String kmSource;
  final String? manualKmCoordsKey;
  final String peajesEstimados;
  final String? precioDiesel;
  final String horasFrioGenset;

  const DispatchDraftState({
    this.tipoOperacion = 'importacion',
    this.selectedClientId,
    this.selectedTariffId,
    this.origin = '',
    this.client = '',
    this.destination = '',
    this.intermediateStops = const [],
    this.containerNumber = '',
    this.guideNumber = '',
    this.osNumber = '',
    this.billingType = 'OS',
    this.pesoTipo = 'neto',
    this.tipoContenedor,
    this.incluyeGenset = false,
    this.documentosPendientes = false,
    this.tarifaFlete = '',
    this.pesoCargaTon = '',
    this.fechaProgramadaIso,
    this.hasCustomDate = false,
    this.selectedDriverId,
    this.selectedTractorPlate,
    this.selectedTrailerPlate,
    this.kmEstimados = '',
    this.kmSource = 'Manual',
    this.manualKmCoordsKey,
    this.peajesEstimados = '',
    this.precioDiesel,
    this.horasFrioGenset = '',
  });

  /// Indica si el usuario ha ingresado o seleccionado algún dato real en el formulario.
  bool get hasUserData {
    return tipoOperacion != 'importacion' ||
        (selectedClientId != null && selectedClientId!.trim().isNotEmpty) ||
        (selectedTariffId != null && selectedTariffId!.trim().isNotEmpty) ||
        origin.trim().isNotEmpty ||
        client.trim().isNotEmpty ||
        destination.trim().isNotEmpty ||
        intermediateStops.any((s) => s.trim().isNotEmpty) ||
        containerNumber.trim().isNotEmpty ||
        guideNumber.trim().isNotEmpty ||
        osNumber.trim().isNotEmpty ||
        billingType != 'OS' ||
        pesoTipo != 'neto' ||
        (tipoContenedor != null && tipoContenedor!.trim().isNotEmpty) ||
        incluyeGenset ||
        documentosPendientes ||
        tarifaFlete.trim().isNotEmpty ||
        pesoCargaTon.trim().isNotEmpty ||
        hasCustomDate ||
        (selectedDriverId != null && selectedDriverId!.trim().isNotEmpty) ||
        (selectedTractorPlate != null && selectedTractorPlate!.trim().isNotEmpty) ||
        (selectedTrailerPlate != null && selectedTrailerPlate!.trim().isNotEmpty) ||
        kmEstimados.trim().isNotEmpty ||
        peajesEstimados.trim().isNotEmpty ||
        (precioDiesel != null && precioDiesel!.trim().isNotEmpty) ||
        horasFrioGenset.trim().isNotEmpty;
  }

  DispatchDraftState copyWith({
    String? tipoOperacion,
    Object? selectedClientId = _draftUnset,
    Object? selectedTariffId = _draftUnset,
    String? origin,
    String? client,
    String? destination,
    List<String>? intermediateStops,
    String? containerNumber,
    String? guideNumber,
    String? osNumber,
    String? billingType,
    String? pesoTipo,
    Object? tipoContenedor = _draftUnset,
    bool? incluyeGenset,
    bool? documentosPendientes,
    String? tarifaFlete,
    String? pesoCargaTon,
    Object? fechaProgramadaIso = _draftUnset,
    bool? hasCustomDate,
    Object? selectedDriverId = _draftUnset,
    Object? selectedTractorPlate = _draftUnset,
    Object? selectedTrailerPlate = _draftUnset,
    String? kmEstimados,
    String? kmSource,
    Object? manualKmCoordsKey = _draftUnset,
    String? peajesEstimados,
    Object? precioDiesel = _draftUnset,
    String? horasFrioGenset,
  }) {
    return DispatchDraftState(
      tipoOperacion: tipoOperacion ?? this.tipoOperacion,
      selectedClientId: identical(selectedClientId, _draftUnset)
          ? this.selectedClientId
          : selectedClientId as String?,
      selectedTariffId: identical(selectedTariffId, _draftUnset)
          ? this.selectedTariffId
          : selectedTariffId as String?,
      origin: origin ?? this.origin,
      client: client ?? this.client,
      destination: destination ?? this.destination,
      intermediateStops: intermediateStops ?? this.intermediateStops,
      containerNumber: containerNumber ?? this.containerNumber,
      guideNumber: guideNumber ?? this.guideNumber,
      osNumber: osNumber ?? this.osNumber,
      billingType: billingType ?? this.billingType,
      pesoTipo: pesoTipo ?? this.pesoTipo,
      tipoContenedor: identical(tipoContenedor, _draftUnset)
          ? this.tipoContenedor
          : tipoContenedor as String?,
      incluyeGenset: incluyeGenset ?? this.incluyeGenset,
      documentosPendientes: documentosPendientes ?? this.documentosPendientes,
      tarifaFlete: tarifaFlete ?? this.tarifaFlete,
      pesoCargaTon: pesoCargaTon ?? this.pesoCargaTon,
      fechaProgramadaIso: identical(fechaProgramadaIso, _draftUnset)
          ? this.fechaProgramadaIso
          : fechaProgramadaIso as String?,
      hasCustomDate: hasCustomDate ?? this.hasCustomDate,
      selectedDriverId: identical(selectedDriverId, _draftUnset)
          ? this.selectedDriverId
          : selectedDriverId as String?,
      selectedTractorPlate: identical(selectedTractorPlate, _draftUnset)
          ? this.selectedTractorPlate
          : selectedTractorPlate as String?,
      selectedTrailerPlate: identical(selectedTrailerPlate, _draftUnset)
          ? this.selectedTrailerPlate
          : selectedTrailerPlate as String?,
      kmEstimados: kmEstimados ?? this.kmEstimados,
      kmSource: kmSource ?? this.kmSource,
      manualKmCoordsKey: identical(manualKmCoordsKey, _draftUnset)
          ? this.manualKmCoordsKey
          : manualKmCoordsKey as String?,
      peajesEstimados: peajesEstimados ?? this.peajesEstimados,
      precioDiesel: identical(precioDiesel, _draftUnset)
          ? this.precioDiesel
          : precioDiesel as String?,
      horasFrioGenset: horasFrioGenset ?? this.horasFrioGenset,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'v': 2,
      'tipoOperacion': tipoOperacion,
      'selectedClientId': selectedClientId,
      'selectedTariffId': selectedTariffId,
      'origin': origin,
      'client': client,
      'destination': destination,
      'intermediateStops': intermediateStops,
      'containerNumber': containerNumber,
      'guideNumber': guideNumber,
      'osNumber': osNumber,
      'billingType': billingType,
      'pesoTipo': pesoTipo,
      'tipoContenedor': tipoContenedor,
      'incluyeGenset': incluyeGenset,
      'documentosPendientes': documentosPendientes,
      'tarifaFlete': tarifaFlete,
      'pesoCargaTon': pesoCargaTon,
      'fechaProgramadaIso': fechaProgramadaIso,
      'hasCustomDate': hasCustomDate,
      'selectedDriverId': selectedDriverId,
      'selectedTractorPlate': selectedTractorPlate,
      'selectedTrailerPlate': selectedTrailerPlate,
      'kmEstimados': kmEstimados,
      'kmSource': kmSource,
      'manualKmCoordsKey': manualKmCoordsKey,
      'peajesEstimados': peajesEstimados,
      'precioDiesel': precioDiesel,
      'horasFrioGenset': horasFrioGenset,
    };
  }

  factory DispatchDraftState.fromJson(Map<String, dynamic>? map) {
    if (map == null || map.isEmpty) return const DispatchDraftState();

    String? nullableString(dynamic v) {
      if (v == null) return null;
      final s = v.toString();
      return s.trim().isEmpty ? null : s;
    }

    final rawTipo = (map['tipoOperacion'] ?? 'importacion').toString();
    const validTipos = {'importacion', 'exportacion', 'carga_general'};
    final tipo = validTipos.contains(rawTipo) ? rawTipo : 'importacion';

    final rawStops = map['intermediateStops'];
    final stops = rawStops is List
        ? rawStops.map((e) => (e ?? '').toString()).toList()
        : const <String>[];

    final rawBilling = (map['billingType'] ?? 'OS').toString().trim();
    const validBillings = {'OS', 'OT', 'Directo'};
    final billing = validBillings.contains(rawBilling) ? rawBilling : 'OS';

    final rawPesoTipo = (map['pesoTipo'] ?? 'neto').toString().trim().toLowerCase();
    final pesoTipoVal = rawPesoTipo == 'vgm' ? 'vgm' : 'neto';

    return DispatchDraftState(
      tipoOperacion: tipo,
      selectedClientId: nullableString(map['selectedClientId']),
      selectedTariffId: nullableString(map['selectedTariffId']),
      origin: (map['origin'] ?? '').toString(),
      client: (map['client'] ?? '').toString(),
      destination: (map['destination'] ?? '').toString(),
      intermediateStops: stops,
      containerNumber: (map['containerNumber'] ?? '').toString(),
      guideNumber: (map['guideNumber'] ?? '').toString(),
      osNumber: (map['osNumber'] ?? '').toString(),
      billingType: billing,
      pesoTipo: pesoTipoVal,
      tipoContenedor: nullableString(map['tipoContenedor']),
      incluyeGenset: map['incluyeGenset'] == true,
      documentosPendientes: map['documentosPendientes'] == true,
      tarifaFlete: (map['tarifaFlete'] ?? '').toString(),
      pesoCargaTon: (map['pesoCargaTon'] ?? '').toString(),
      fechaProgramadaIso: nullableString(map['fechaProgramadaIso']),
      hasCustomDate: map['hasCustomDate'] == true,
      selectedDriverId: nullableString(map['selectedDriverId']),
      selectedTractorPlate: nullableString(map['selectedTractorPlate']),
      selectedTrailerPlate: nullableString(map['selectedTrailerPlate']),
      kmEstimados: (map['kmEstimados'] ?? '').toString(),
      kmSource: (map['kmSource'] ?? 'Manual').toString(),
      manualKmCoordsKey: nullableString(map['manualKmCoordsKey']),
      peajesEstimados: (map['peajesEstimados'] ?? '').toString(),
      precioDiesel: nullableString(map['precioDiesel']),
      horasFrioGenset: (map['horasFrioGenset'] ?? '').toString(),
    );
  }
}

/// Notifier persistente (sin autoDispose) que mantiene el borrador del formulario
/// en memoria entre pestañas y lo persiste localmente en `SharedPreferences`
/// con debounce de 350 ms por clave `dispatch_draft_${idEmpresa}_${uid}`.
class DispatchDraftNotifier extends Notifier<DispatchDraftState> {
  String? _activeKey;
  Timer? _debounceTimer;
  DispatchDraftState? _pendingSaveState;
  String? _pendingSaveKey;
  bool _userModifiedSinceHydrate = false;

  static String storageKeyFor(String idEmpresa, String uid) =>
      'dispatch_draft_${idEmpresa.trim()}_${uid.trim()}';

  @override
  DispatchDraftState build() {
    ref.onDispose(() {
      _debounceTimer?.cancel();
    });
    return const DispatchDraftState();
  }

  /// Hidrata el borrador desde memoria o `SharedPreferences` para la empresa y usuario activos.
  /// Si cambia `idEmpresa` o `uid`, reinicia el estado en memoria para garantizar aislamiento.
  Future<DispatchDraftState> ensureHydrated({
    required String idEmpresa,
    required String uid,
  }) async {
    final key = storageKeyFor(idEmpresa, uid);
    final keyChanged = _activeKey != null && _activeKey != key;
    if (keyChanged) {
      _debounceTimer?.cancel();
      _pendingSaveKey = null;
      _pendingSaveState = null;
      _userModifiedSinceHydrate = false;
      state = const DispatchDraftState();
    }
    _activeKey = key;

    // Si ya hay datos en memoria para esta misma clave (ej. al volver de otra pestaña), úsalos.
    if (state.hasUserData) {
      return state;
    }

    _userModifiedSinceHydrate = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      if (raw == null || raw.trim().isEmpty) {
        return state;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return state;
      }
      // Si el usuario ya empezó a escribir o cambió de cuenta mientras leíamos, no sobreescribir.
      if (_userModifiedSinceHydrate || _activeKey != key) {
        return state;
      }
      final hydrated = DispatchDraftState.fromJson(decoded);
      if (hydrated.hasUserData) {
        state = hydrated;
      }
      return state;
    } catch (_) {
      return state;
    }
  }

  /// Actualiza el borrador en memoria de inmediato y programa persistencia local (350 ms).
  void updateDraft(
    DispatchDraftState next, {
    required String idEmpresa,
    required String uid,
  }) {
    final key = storageKeyFor(idEmpresa, uid);
    _activeKey = key;
    _userModifiedSinceHydrate = true;
    state = next;

    _pendingSaveKey = key;
    _pendingSaveState = next;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 350), () {
      unawaited(_persistToPrefs(key, next));
    });
  }

  /// Dispara de inmediato cualquier guardado pendiente sin tocar el estado del provider
  /// (seguro de invocar desde `dispose()` del widget si había cambios dentro de los 350 ms).
  void flushPendingSave() {
    if (_debounceTimer?.isActive != true) return;
    _debounceTimer?.cancel();
    final key = _pendingSaveKey;
    final draft = _pendingSaveState;
    if (key != null && draft != null) {
      unawaited(_persistToPrefs(key, draft));
    }
  }

  Future<void> _persistToPrefs(String key, DispatchDraftState draft) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!draft.hasUserData) {
        await prefs.remove(key);
      } else {
        await prefs.setString(key, jsonEncode(draft.toJson()));
      }
    } catch (_) {}
  }

  /// Restablece el estado en memoria y elimina la clave persistida localmente.
  Future<void> clearDraft({String? idEmpresa, String? uid}) async {
    _debounceTimer?.cancel();
    _pendingSaveKey = null;
    _pendingSaveState = null;
    _userModifiedSinceHydrate = false;
    final key = (idEmpresa != null && uid != null)
        ? storageKeyFor(idEmpresa, uid)
        : _activeKey;
    state = const DispatchDraftState();
    if (key != null && key.isNotEmpty) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(key);
      } catch (_) {}
    }
  }
}

final dispatchDraftProvider =
    NotifierProvider<DispatchDraftNotifier, DispatchDraftState>(
  DispatchDraftNotifier.new,
);

