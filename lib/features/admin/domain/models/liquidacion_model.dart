import 'package:cloud_firestore/cloud_firestore.dart';
import '../../../../core/models/payment_record.dart';
import '../../../../core/utils/tms_backbone.dart';

class LiquidacionModel {
  static const String estadoPendiente = 'pendiente';
  static const String estadoFacturada = 'facturada';
  static const String estadoPagada = 'pagada';
  static const String estadoAnulada = 'anulada';
  static const String estadoAnuladaConNc = 'anulada_con_nc';

  final String id;
  final String idEmpresa;
  final String? numeroLiquidacion; // Correlativo atómico LIQ-YYYY-NNN (`CNT-026`)
  final double montoTotal;         // Total bruto congelado (Neto + IVA) o legacy Neto
  final double? montoNeto;         // Suma neta congelada de viajes re-leídos en transacción
  final double? montoIva;          // IVA congelado (19% según parámetro vigente)
  final double? montoBruto;        // Neto + IVA congelado
  final double? tasaIvaAplicada;   // Tasa IVA aplicada al emitir (ej. 0.19)
  final int viajesCount;
  final String estado;             // 'pendiente' | 'facturada' | 'pagada' | 'anulada' | 'anulada_con_nc'
  final String? nroFactura;
  final String? referencia;        // Título personalizado (ej: Nº de OS)
  final DateTime fechaCreacion;
  final DateTime? fechaPago;
  final String? folioNotaCredito;  // Folio DTE 61 exigido al anular una liquidación facturada (`CNT-026`)
  final String? motivoAnulacion;
  final DateTime? fechaAnulacion;
  final String? anuladoPor;

  // Lista de IDs de los viajes (TripModel) que componen esta liquidación
  final List<String> tripIds;

  // Detalle del cruce Bitácora vs Ziyu para auditoría
  final List<Map<String, dynamic>>? detalleCruce;

  // Bloque transversal de pago y reserva R2 (Fase 2 · Bloque 2A)
  final PaymentRecord? payment;

  bool get isPendiente => estado == estadoPendiente;
  bool get isFacturada => estado == estadoFacturada;
  bool get isPagada => estado == estadoPagada;
  bool get isAnulada => estado == estadoAnulada || estado == estadoAnuladaConNc;

  String get effectiveEstadoPago => payment?.estadoPago ??
      (isPagada
          ? PaymentRecord.estadoPagado
          : (isAnulada ? PaymentRecord.estadoAnulado : PaymentRecord.estadoPendiente));

  double get effectiveTasaIva =>
      (tasaIvaAplicada != null && tasaIvaAplicada!.isFinite && tasaIvaAplicada! >= 0)
          ? tasaIvaAplicada!
          : 0.19;

  double get effectiveMontoNeto => montoNeto ?? montoTotal;

  double get effectiveMontoIva =>
      montoIva ?? (effectiveMontoNeto * effectiveTasaIva).roundToDouble();

  double get effectiveMontoBruto =>
      montoBruto ?? (effectiveMontoNeto + effectiveMontoIva);

  /// Etiqueta de folio segura (jamás lanza `RangeError` por `substring` — `CNT-028`).
  String get displayFolio {
    final num = numeroLiquidacion?.trim();
    if (num != null && num.isNotEmpty) return num;
    final cleanId = id.trim().toUpperCase();
    if (cleanId.isEmpty) return 'LIQ-S/N';
    final shortId = cleanId.length >= 6 ? cleanId.substring(0, 6) : cleanId;
    return 'LIQ-$shortId';
  }

  LiquidacionModel({
    required this.id,
    required this.idEmpresa,
    this.numeroLiquidacion,
    required this.montoTotal,
    this.montoNeto,
    this.montoIva,
    this.montoBruto,
    this.tasaIvaAplicada,
    required this.viajesCount,
    required this.estado,
    this.nroFactura,
    this.referencia,
    required this.fechaCreacion,
    this.fechaPago,
    this.folioNotaCredito,
    this.motivoAnulacion,
    this.fechaAnulacion,
    this.anuladoPor,
    required this.tripIds,
    this.detalleCruce,
    this.payment,
  });

  Map<String, dynamic> toMap() {
    return {
      'idEmpresa': idEmpresa,
      if (numeroLiquidacion != null && numeroLiquidacion!.trim().isNotEmpty)
        'numeroLiquidacion': numeroLiquidacion!.trim(),
      'montoTotal': montoTotal,
      if (montoNeto != null) 'montoNeto': montoNeto,
      if (montoIva != null) 'montoIva': montoIva,
      if (montoBruto != null) 'montoBruto': montoBruto,
      if (tasaIvaAplicada != null) 'tasaIvaAplicada': tasaIvaAplicada,
      'viajesCount': viajesCount,
      'estado': estado,
      'nroFactura': nroFactura,
      'referencia': referencia,
      'fechaCreacion': Timestamp.fromDate(fechaCreacion),
      'fechaPago': fechaPago != null ? Timestamp.fromDate(fechaPago!) : null,
      if (folioNotaCredito != null && folioNotaCredito!.trim().isNotEmpty)
        'folioNotaCredito': folioNotaCredito!.trim(),
      if (motivoAnulacion != null && motivoAnulacion!.trim().isNotEmpty)
        'motivoAnulacion': motivoAnulacion!.trim(),
      if (fechaAnulacion != null) 'fechaAnulacion': Timestamp.fromDate(fechaAnulacion!),
      if (anuladoPor != null && anuladoPor!.trim().isNotEmpty) 'anuladoPor': anuladoPor!.trim(),
      'tripIds': tripIds,
      'detalleCruce': detalleCruce,
      if (payment != null) ...payment!.toFlatMap(useFirestoreTimestamps: true, includeFechaPago: false),
    };
  }

  factory LiquidacionModel.fromMap(Map<String, dynamic> map, String documentId) {
    return LiquidacionModel(
      id: documentId,
      idEmpresa: map['idEmpresa'] ?? '',
      numeroLiquidacion: (map['numeroLiquidacion'] as String?)?.trim().isNotEmpty == true
          ? (map['numeroLiquidacion'] as String).trim()
          : null,
      montoTotal: (map['montoTotal'] as num?)?.toDouble() ?? 0.0,
      montoNeto: (map['montoNeto'] as num?)?.toDouble(),
      montoIva: (map['montoIva'] as num?)?.toDouble(),
      montoBruto: (map['montoBruto'] as num?)?.toDouble(),
      tasaIvaAplicada: (map['tasaIvaAplicada'] as num?)?.toDouble(),
      viajesCount: (map['viajesCount'] as num?)?.toInt() ?? 0,
      estado: (map['estado'] as String?)?.trim().isNotEmpty == true
          ? (map['estado'] as String).trim()
          : estadoPendiente,
      nroFactura: map['nroFactura'] as String?,
      referencia: map['referencia'] as String?,
      fechaCreacion: TmsBackbone.parseDate(map['fechaCreacion']),
      fechaPago: TmsBackbone.parseNullableDate(map['fechaPago']),
      folioNotaCredito: (map['folioNotaCredito'] as String?)?.trim().isNotEmpty == true
          ? (map['folioNotaCredito'] as String).trim()
          : null,
      motivoAnulacion: (map['motivoAnulacion'] as String?)?.trim().isNotEmpty == true
          ? (map['motivoAnulacion'] as String).trim()
          : null,
      fechaAnulacion: TmsBackbone.parseNullableDate(map['fechaAnulacion']),
      anuladoPor: (map['anuladoPor'] as String?)?.trim().isNotEmpty == true
          ? (map['anuladoPor'] as String).trim()
          : null,
      tripIds: List<String>.from(map['tripIds'] ?? const <String>[]),
      detalleCruce: map['detalleCruce'] != null
          ? (map['detalleCruce'] as List)
              .whereType<Map>()
              .map((i) => Map<String, dynamic>.from(i))
              .toList()
          : null,
      payment: PaymentRecord.fromFlatMapOrNull(map),
    );
  }

  LiquidacionModel copyWith({
    String? id,
    String? idEmpresa,
    String? numeroLiquidacion,
    double? montoTotal,
    double? montoNeto,
    double? montoIva,
    double? montoBruto,
    double? tasaIvaAplicada,
    int? viajesCount,
    String? estado,
    String? nroFactura,
    String? referencia,
    DateTime? fechaCreacion,
    DateTime? fechaPago,
    String? folioNotaCredito,
    String? motivoAnulacion,
    DateTime? fechaAnulacion,
    String? anuladoPor,
    List<String>? tripIds,
    List<Map<String, dynamic>>? detalleCruce,
    PaymentRecord? payment,
  }) {
    return LiquidacionModel(
      id: id ?? this.id,
      idEmpresa: idEmpresa ?? this.idEmpresa,
      numeroLiquidacion: numeroLiquidacion ?? this.numeroLiquidacion,
      montoTotal: montoTotal ?? this.montoTotal,
      montoNeto: montoNeto ?? this.montoNeto,
      montoIva: montoIva ?? this.montoIva,
      montoBruto: montoBruto ?? this.montoBruto,
      tasaIvaAplicada: tasaIvaAplicada ?? this.tasaIvaAplicada,
      viajesCount: viajesCount ?? this.viajesCount,
      estado: estado ?? this.estado,
      nroFactura: nroFactura ?? this.nroFactura,
      referencia: referencia ?? this.referencia,
      fechaCreacion: fechaCreacion ?? this.fechaCreacion,
      fechaPago: fechaPago ?? this.fechaPago,
      folioNotaCredito: folioNotaCredito ?? this.folioNotaCredito,
      motivoAnulacion: motivoAnulacion ?? this.motivoAnulacion,
      fechaAnulacion: fechaAnulacion ?? this.fechaAnulacion,
      anuladoPor: anuladoPor ?? this.anuladoPor,
      tripIds: tripIds ?? this.tripIds,
      detalleCruce: detalleCruce ?? this.detalleCruce,
      payment: payment ?? this.payment,
    );
  }
}
