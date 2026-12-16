import '../../../../core/utils/tms_backbone.dart';

/// Modelo para la colección `viaticos` en Firestore.
/// Registra cada rendición enviada por un conductor, con su estado de pago y snapshot congelado (`CNT-015`).
class ViaticoModel {
  final String id;
  final String idChofer;
  final String idEmpresa;
  final DateTime fechaInicio;
  final DateTime fechaFin;
  final String estado; // 'pendiente' | 'pagado'
  final DateTime creadoEn;
  final double? montoTotal;
  final DateTime? fechaPago;

  /// Campos aditivos de congelamiento inmutable al pagar (`CNT-015`).
  /// Total máx. de claves en Firestore: 10 / 15 (margen 5 en `firestore.rules`).
  final int? diasPagados;
  final List<String>? tripIds;

  ViaticoModel({
    required this.id,
    required this.idChofer,
    required this.idEmpresa,
    required this.fechaInicio,
    required this.fechaFin,
    required this.estado,
    required this.creadoEn,
    this.montoTotal,
    this.fechaPago,
    this.diasPagados,
    this.tripIds,
  });

  bool get isPendiente => estado == 'pendiente';
  bool get isPagado => estado == 'pagado';

  /// Verifica si [tripDate] (día calendario local) queda cubierto por el rango `[fechaInicio, fechaFin]`.
  bool coversDate(DateTime tripDate) {
    final d = DateTime(tripDate.year, tripDate.month, tripDate.day);
    final s = DateTime(fechaInicio.year, fechaInicio.month, fechaInicio.day);
    final e = DateTime(fechaFin.year, fechaFin.month, fechaFin.day);
    return !d.isBefore(s) && !d.isAfter(e);
  }

  /// Verifica si un viaje está cubierto por esta rendición (por `tripIds` congelados o por rango de fechas).
  bool coversTrip(String tripId, DateTime tripStartDate) {
    if (tripIds != null && tripIds!.isNotEmpty) {
      return tripIds!.contains(tripId);
    }
    return coversDate(tripStartDate);
  }

  Map<String, dynamic> toMap() {
    return {
      'idChofer': idChofer,
      'idEmpresa': idEmpresa,
      'fechaInicio': fechaInicio.toIso8601String(),
      'fechaFin': fechaFin.toIso8601String(),
      'estado': estado,
      'creadoEn': creadoEn.toIso8601String(),
      if (montoTotal != null) 'montoTotal': montoTotal,
      if (fechaPago != null) 'fechaPago': fechaPago!.toIso8601String(),
      if (diasPagados != null) 'diasPagados': diasPagados,
      if (tripIds != null) 'tripIds': tripIds,
    };
  }

  factory ViaticoModel.fromMap(Map<String, dynamic> map, String documentId) {
    final rawTripIds = map['tripIds'];
    return ViaticoModel(
      id: documentId,
      idChofer: map['idChofer'] ?? '',
      idEmpresa: map['idEmpresa'] ?? '',
      fechaInicio: TmsBackbone.parseDate(map['fechaInicio']),
      fechaFin: TmsBackbone.parseDate(map['fechaFin']),
      estado: map['estado'] ?? 'pendiente',
      creadoEn: TmsBackbone.parseDate(map['creadoEn']),
      montoTotal: (map['montoTotal'] as num?)?.toDouble(),
      fechaPago: TmsBackbone.parseNullableDate(map['fechaPago']),
      diasPagados: (map['diasPagados'] as num?)?.toInt(),
      tripIds: rawTripIds is List ? rawTripIds.map((e) => e.toString()).toList() : null,
    );
  }
}
