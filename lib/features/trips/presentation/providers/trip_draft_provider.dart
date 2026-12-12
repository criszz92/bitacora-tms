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
    client: map['client'] ?? '',
    origin: map['origin'] ?? '',
    destination: map['destination'] ?? '',
    puntoDescarga: map['puntoDescarga'] ?? '',
    container: map['container'] ?? '',
    value: map['value'] ?? '',
    mandante: map['mandante'] ?? '',
    cargoType: map['cargoType'] ?? 'completo',
    isZiyu: map['isZiyu'] ?? true,
    preAssignmentId: map['preAssignmentId'],
  );
}

/// Notifier que gestiona la persistencia local del borrador del viaje
class TripDraftNotifier extends Notifier<TripDraft> {
  static const _key = 'trip_draft';
  
  bool _dirtyOrCleared = false;

  @override
  TripDraft build() {
    _dirtyOrCleared = false;
    _loadFromPrefs();
    return TripDraft();
  }

  Future<void> _loadFromPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final jsonStr = prefs.getString(_key);
      if (jsonStr != null && !_dirtyOrCleared) {
        state = TripDraft.fromMap(json.decode(jsonStr));
      }
    } catch (_) {}
  }

  Future<void> updateDraft(TripDraft draft) async {
    _dirtyOrCleared = true;
    state = draft;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, json.encode(draft.toMap()));
    } catch (_) {}
  }

  Future<void> clearDraft() async {
    _dirtyOrCleared = true;
    state = TripDraft();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_key);
    } catch (_) {}
  }
}

final tripDraftProvider = NotifierProvider<TripDraftNotifier, TripDraft>(() => TripDraftNotifier());
