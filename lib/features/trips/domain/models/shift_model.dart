import '../../../../core/utils/tms_backbone.dart';

/// Segmento de actividad dentro de una jornada conforme al Art. 25 bis del Código del Trabajo (`CNT-017`).
/// Tipos válidos: `'CONDUCCION'`, `'ESPERA'`, `'DESCANSO'`.
class ShiftActivitySegment {
  static const String conduccion = 'CONDUCCION';
  static const String espera = 'ESPERA';
  static const String descanso = 'DESCANSO';

  final String tipo; // 'CONDUCCION' | 'ESPERA' | 'DESCANSO'
  final DateTime inicio;
  final DateTime fin;

  const ShiftActivitySegment({
    required this.tipo,
    required this.inicio,
    required this.fin,
  });

  double get durationHours {
    final mins = fin.difference(inicio).inMinutes;
    return mins > 0 ? mins / 60.0 : 0.0;
  }

  Map<String, dynamic> toMap() => {
        'tipo': tipo,
        'inicio': inicio.toIso8601String(),
        'fin': fin.toIso8601String(),
      };

  static ShiftActivitySegment? fromMap(Map<String, dynamic> map) {
    final rawTipo = (map['tipo'] ?? '').toString().trim().toUpperCase();
    final inicio = TmsBackbone.parseNullableDate(map['inicio']);
    final fin = TmsBackbone.parseNullableDate(map['fin']);
    if (rawTipo.isEmpty || inicio == null || fin == null) return null;
    final canonicalTipo = switch (rawTipo) {
      'CONDUCCION' || 'CONDUCCIÓN' => conduccion,
      'ESPERA' || 'TIEMPO_ESPERA' => espera,
      'DESCANSO' || 'PAUSA' => descanso,
      _ => rawTipo,
    };
    return ShiftActivitySegment(tipo: canonicalTipo, inicio: inicio, fin: fin);
  }
}

class ShiftModel {
  final String id;
  final String idEmpresa;
  final String idChofer;
  final String patenteCamion; // Qué camión se usa hoy
  final DateTime startTime;
  final DateTime? endTime;
  final int startOdometer;
  final int? endOdometer;
  final String status; // 'Activa', 'Cerrada'
  final double? tripsKm;
  final double? totalGpsKm;
  final double? unregisteredKm;
  final String? unregisteredReason;
  final double? odometerVariationPercent;

  // Campos aditivos tolerantes a null para desglose Art. 25 bis CT (`CNT-017`)
  final double? horasConduccion;
  final double? horasEspera;
  final double? horasDescanso;
  final List<ShiftActivitySegment>? segmentosActividad;

  int get deltaOdometer => (endOdometer != null && endOdometer! >= startOdometer)
      ? (endOdometer! - startOdometer)
      : 0;

  bool get tieneDesgloseArt25Bis =>
      horasConduccion != null ||
      horasEspera != null ||
      horasDescanso != null ||
      (segmentosActividad != null && segmentosActividad!.isNotEmpty);

  ShiftModel({
    required this.id,
    required this.idEmpresa,
    required this.idChofer,
    required this.patenteCamion,
    required this.startTime,
    this.endTime,
    required this.startOdometer,
    this.endOdometer,
    required this.status,
    this.tripsKm,
    this.totalGpsKm,
    this.unregisteredKm,
    this.unregisteredReason,
    this.odometerVariationPercent,
    this.horasConduccion,
    this.horasEspera,
    this.horasDescanso,
    this.segmentosActividad,
  });

  Map<String, dynamic> toMap() {
    return {
      'idEmpresa': idEmpresa,
      'idChofer': idChofer,
      'patenteCamion': patenteCamion,
      'startTime': startTime.toIso8601String(),
      'endTime': endTime?.toIso8601String(),
      'startOdometer': startOdometer,
      'endOdometer': endOdometer,
      'status': status,
      if (tripsKm != null) 'tripsKm': tripsKm,
      if (totalGpsKm != null) 'totalGpsKm': totalGpsKm,
      if (unregisteredKm != null) 'unregisteredKm': unregisteredKm,
      if (unregisteredReason != null) 'unregisteredReason': unregisteredReason,
      if (odometerVariationPercent != null) 'odometerVariationPercent': odometerVariationPercent,
      if (horasConduccion != null) 'horasConduccion': horasConduccion,
      if (horasEspera != null) 'horasEspera': horasEspera,
      if (horasDescanso != null) 'horasDescanso': horasDescanso,
      if (segmentosActividad != null && segmentosActividad!.isNotEmpty)
        'segmentosActividad': segmentosActividad!.map((s) => s.toMap()).toList(),
    };
  }

  factory ShiftModel.fromMap(Map<String, dynamic> map, String documentId) {
    List<ShiftActivitySegment>? parsedSegments;
    final rawSegments = map['segmentosActividad'];
    if (rawSegments is List) {
      final list = rawSegments
          .whereType<Map>()
          .map((m) => ShiftActivitySegment.fromMap(Map<String, dynamic>.from(m)))
          .whereType<ShiftActivitySegment>()
          .toList();
      if (list.isNotEmpty) {
        parsedSegments = list;
      }
    }

    return ShiftModel(
      id: documentId,
      idEmpresa: map['idEmpresa'] ?? '',
      idChofer: map['idChofer'] ?? '',
      patenteCamion: map['patenteCamion'] ?? '',
      startTime: TmsBackbone.parseDate(map['startTime']),
      endTime: TmsBackbone.parseNullableDate(map['endTime']),
      startOdometer: map['startOdometer']?.toInt() ?? 0,
      endOdometer: map['endOdometer']?.toInt(),
      status: map['status'] ?? 'Activa',
      tripsKm: (map['tripsKm'] as num?)?.toDouble(),
      totalGpsKm: (map['totalGpsKm'] as num?)?.toDouble(),
      unregisteredKm: (map['unregisteredKm'] as num?)?.toDouble(),
      unregisteredReason: map['unregisteredReason'] as String?,
      odometerVariationPercent: (map['odometerVariationPercent'] as num?)?.toDouble(),
      horasConduccion: (map['horasConduccion'] as num?)?.toDouble(),
      horasEspera: (map['horasEspera'] as num?)?.toDouble(),
      horasDescanso: (map['horasDescanso'] as num?)?.toDouble(),
      segmentosActividad: parsedSegments,
    );
  }
}
