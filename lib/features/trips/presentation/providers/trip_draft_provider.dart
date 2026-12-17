import 'dart:async';
import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Modelo simple para guardar el borrador del viaje
class TripDraft {
  final String client;
  final String origin;
  final String destination;
  final String puntoDescarga;
  final String container;
  final String value;
  final String mandante;
  final String cargoType;
  final bool isZiyu;
  final String? preAssignmentId;

  TripDraft({
    this.client = '',
    this.origin = '',
    this.destination = '',
    this.puntoDescarga = '',
    this.container = '',
    this.value = '',
    this.mandante = '',
    this.cargoType = 'completo',
    this.isZiyu = true,
    this.preAssignmentId,
  });

  Map<String, dynamic> toMap() => {
        'client': client,
        'origin': origin,
        'destination': destination,
        'puntoDescarga': puntoDescarga,
        'container': container,
        'value': value,
        'mandante': mandante,
        'cargoType': cargoType,
        'isZiyu': isZiyu,
        'preAssignmentId': preAssignmentId,
      };

  factory TripDraft.fromMap(Map<String, dynamic> map) => TripDraft(
        client: (map['client'] ?? '').toString(),
        origin: (map['origin'] ?? '').toString(),
        destination: (map['destination'] ?? '').toString(),
        puntoDescarga: (map['puntoDescarga'] ?? '').toString(),
        container: (map['container'] ?? '').toString(),
        value: (map['value'] ?? '').toString(),
        mandante: (map['mandante'] ?? '').toString(),
        cargoType: (map['cargoType'] ?? 'completo').toString(),
        isZiyu: map['isZiyu'] is bool ? map['isZiyu'] as bool : true,
        preAssignmentId: map['preAssignmentId']?.toString(),
      );
}

/// Notifier que gestiona la persistencia local del borrador del viaje (`PRF-026`):
/// - Debounce de 500 ms antes de escribir en `SharedPreferences` (evita 40 escrituras XML por campo).
/// - Protección `try/catch` frente a JSON corrupto tras apagón sin señal.
/// - Limpieza garantizada del `Timer` en `ref.onDispose`.
class TripDraftNotifier extends Notifier<TripDraft> {
  static const String storageKey = 'trip_draft';
  static const Duration debounceDuration = Duration(milliseconds: 500);

  bool _dirtyOrCleared = false;
  Timer? _debounceTimer;
  TripDraft? _pendingDraftToPersist;

  @override
  TripDraft build() {
    _dirtyOrCleared = false;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _pendingDraftToPersist = null;
    ref.onDispose(() {
      _debounceTimer?.cancel();
      _debounceTimer = null;
    });
    unawaited(_loadFromPrefs());
    return TripDraft();
  }

  Future<void> _loadFromPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final jsonStr = prefs.getString(storageKey);
      if (jsonStr == null || jsonStr.trim().isEmpty || _dirtyOrCleared) return;
      final decoded = json.decode(jsonStr);
      if (decoded is Map) {
        if (!_dirtyOrCleared) {
          state = TripDraft.fromMap(Map<String, dynamic>.from(decoded));
        }
      } else {
        await prefs.remove(storageKey);
      }
    } catch (_) {
      // JSON corrupto tras corte de energía: limpiar clave corrupta sin romper el formulario
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(storageKey);
      } catch (_) {}
    }
  }

  Future<void> _persistDraftToDisk(TripDraft draft) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(storageKey, json.encode(draft.toMap()));
    } catch (_) {}
  }

  /// Actualiza el estado en RAM de inmediato y programa persistencia en disco con debounce de 500 ms.
  void updateDraft(TripDraft draft) {
    _dirtyOrCleared = true;
    state = draft;
    _pendingDraftToPersist = draft;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounceDuration, () {
      final toSave = _pendingDraftToPersist;
      _pendingDraftToPersist = null;
      if (toSave != null) {
        unawaited(_persistDraftToDisk(toSave));
      }
    });
  }

  /// Fuerza escritura inmediata a disco si existe un guardado debounced pendiente.
  Future<void> flushPendingSave() async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    final toSave = _pendingDraftToPersist;
    _pendingDraftToPersist = null;
    if (toSave != null) {
      await _persistDraftToDisk(toSave);
    }
  }

  Future<void> clearDraft() async {
    _dirtyOrCleared = true;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _pendingDraftToPersist = null;
    state = TripDraft();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(storageKey);
    } catch (_) {}
  }
}

final tripDraftProvider = NotifierProvider<TripDraftNotifier, TripDraft>(() => TripDraftNotifier());
