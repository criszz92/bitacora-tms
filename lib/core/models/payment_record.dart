import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import '../utils/tms_backbone.dart';

/// Bloque transversal y aditivo de pago de egresos/liquidaciones (Fase 2 · Bloque 2A).
///
/// Estándar compartido por Viáticos, Remuneraciones, Liquidaciones, Tercerizados (V1.3),
/// Mantenimiento 2.0 (2D) y Gastos, con campos reservados para comprobantes en Cloudflare R2
/// (Fase 5 · Bloque 8A — 0 Firebase Storage).
class PaymentRecord {
  // ─── Estados de pago canónicos ─────────────────────────────────────────────
  static const String estadoPendiente = 'PENDIENTE';
  static const String estadoPagado = 'PAGADO';
  static const String estadoAnulado = 'ANULADO';

  static const List<String> estadosValidos = [
    estadoPendiente,
    estadoPagado,
    estadoAnulado,
  ];

  // ─── Medios de pago canónicos ──────────────────────────────────────────────
  static const String metodoTransferencia = 'TRANSFERENCIA';
  static const String metodoEfectivo = 'EFECTIVO';
  static const String metodoCajaChica = 'CAJA_CHICA';
  static const String metodoCheque = 'CHEQUE';

  static const List<String> metodosValidos = [
    metodoTransferencia,
    metodoEfectivo,
    metodoCajaChica,
    metodoCheque,
  ];

  static const Map<String, String> metodosLabels = {
    metodoTransferencia: 'Transferencia Bancaria',
    metodoEfectivo: 'Efectivo',
    metodoCajaChica: 'Caja Chica',
    metodoCheque: 'Cheque',
  };

  static const Map<String, String> metodosShortLabels = {
    metodoTransferencia: 'Transf.',
    metodoEfectivo: 'Efectivo',
    metodoCajaChica: 'Caja Chica',
    metodoCheque: 'Cheque',
  };

  /// Catálogo de bancos chilenos frecuentes para estandarizar `bancoOrigen` y el control anti-duplicados.
  static const List<String> bancosChile = [
    'Banco de Chile',
    'BancoEstado',
    'Banco Santander',
    'BCI',
    'Scotiabank',
    'Itaú',
    'Banco BICE',
    'Banco Security',
    'Banco Falabella',
    'Banco Ripley',
    'Banco Consorcio',
    'Mercado Pago / Tenpo',
    'Otro',
  ];

  // ─── Campos estructurados en Firestore (Etapa 1 · Spark) ──────────────────
  final String estadoPago; // 'PENDIENTE' | 'PAGADO' | 'ANULADO'
  final DateTime? fechaPago;
  final String? metodoPago; // 'TRANSFERENCIA' | 'EFECTIVO' | 'CAJA_CHICA' | 'CHEQUE'
  final String? bancoOrigen;
  final String? numeroOperacion;
  final String? pagadoPor;
  final DateTime? pagadoAt;
  final String? observacionPago;

  // ─── Campos reservados para Etapa 2 (Fase 5 / V1.5 · Cloudflare R2) ───────
  final String? comprobanteKey;
  final String? comprobanteMime;
  final int? comprobanteSizeKb;
  final DateTime? comprobanteSubidoAt;

  PaymentRecord({
    String estadoPago = estadoPendiente,
    this.fechaPago,
    String? metodoPago,
    String? bancoOrigen,
    String? numeroOperacion,
    String? pagadoPor,
    this.pagadoAt,
    String? observacionPago,
    String? comprobanteKey,
    String? comprobanteMime,
    this.comprobanteSizeKb,
    this.comprobanteSubidoAt,
  })  : estadoPago = _normalizeEstado(estadoPago),
        metodoPago = _normalizeMetodo(metodoPago),
        bancoOrigen = _cleanOptional(bancoOrigen, maxLen: 80),
        numeroOperacion = normalizeOperationNumber(numeroOperacion),
        pagadoPor = _cleanOptional(pagadoPor, maxLen: 128),
        observacionPago = _cleanOptional(observacionPago, maxLen: 300),
        comprobanteKey = _cleanOptional(comprobanteKey, maxLen: 260),
        comprobanteMime = _cleanOptional(comprobanteMime, maxLen: 80);

  bool get isPendiente => estadoPago == estadoPendiente;
  bool get isPagado => estadoPago == estadoPagado;
  bool get isAnulado => estadoPago == estadoAnulado;
  bool get hasReceipt => comprobanteKey != null && comprobanteKey!.isNotEmpty;

  /// Etiqueta legible del estado de respaldo digital (listo para enchufar descarga R2 en Bloque 8A).
  String get receiptStatusLabel =>
      hasReceipt ? 'Comprobante adjunto' : 'Sin comprobante adjunto';

  /// Etiqueta corta de medio de pago (`Transf.`, `Efectivo`, `Caja Chica`, `Cheque`).
  String get metodoShortLabel =>
      metodosShortLabels[metodoPago] ?? (metodoPago ?? 'Pago');

  /// Etiqueta completa de medio de pago.
  String get metodoLabel =>
      metodosLabels[metodoPago] ?? (metodoPago ?? 'Sin especificar');

  /// Indica si el medio de pago requiere `bancoOrigen` y `numeroOperacion`.
  static bool requiresBankAndOperation(String? metodo) {
    final m = _normalizeMetodo(metodo);
    return m == metodoTransferencia || m == metodoCheque;
  }

  /// Normaliza `numeroOperacion` preservando alfanuméricos/guiones para visualización (`# 0012-345` → `0012-345`).
  static String? normalizeOperationNumber(String? raw) {
    if (raw == null) return null;
    var s = raw.trim().toUpperCase();
    s = s.replaceFirst(RegExp(r'^[#N°º\.\s]+'), '');
    s = s.replaceAll(RegExp(r'\s+'), '');
    if (s.isEmpty) return null;
    return s.length > 80 ? s.substring(0, 80) : s;
  }

  /// Normaliza `bancoOrigen` a forma canónica alfanumérica para detección robusta de duplicados.
  static String canonicalBankKey(String? rawBank) {
    if (rawBank == null) return '';
    var s = rawBank.trim().toLowerCase();
    const acc = {
      'á': 'a',
      'é': 'e',
      'í': 'i',
      'ó': 'o',
      'ú': 'u',
      'ü': 'u',
      'ñ': 'n',
    };
    acc.forEach((k, v) => s = s.replaceAll(k, v));
    s = s.replaceAll(RegExp(r'\bbanco\b'), ' ');
    s = s.replaceAll(RegExp(r'[^a-z0-9]'), '');
    return s;
  }

  /// Normaliza `numeroOperacion` a solo alfanuméricos sin ceros a la izquierda redundantes (salvo `'0'`).
  static String canonicalOperationKey(String? rawOp) {
    final norm = normalizeOperationNumber(rawOp);
    if (norm == null) return '';
    final alnum = norm.replaceAll(RegExp(r'[^A-Z0-9]'), '');
    if (alnum.isEmpty) return '';
    return alnum;
  }

  /// Clave compuesta determinista `banco|operacion` para control anti-duplicados por tenant (`2.1`).
  /// Retorna `null` si falta `numeroOperacion` o `bancoOrigen`.
  static String? buildDuplicateKey({
    required String? bancoOrigen,
    required String? numeroOperacion,
  }) {
    final bank = canonicalBankKey(bancoOrigen);
    final op = canonicalOperationKey(numeroOperacion);
    if (bank.isEmpty || op.isEmpty) return null;
    return '$bank|$op';
  }

  String? get duplicateKey => buildDuplicateKey(
        bancoOrigen: bancoOrigen,
        numeroOperacion: numeroOperacion,
      );

  /// Resumen compacto por fila según Blueprint `2.2` (`Transf. · Op. #XXXXXX · DD/MM`).
  /// Siempre en formato 24h / `dd/MM` (cero AM/PM).
  String compactSummaryLine({DateTime? fallbackDate}) {
    final parts = <String>[];
    if (metodoPago != null) {
      final short = metodoShortLabel;
      if (bancoOrigen != null &&
          bancoOrigen!.isNotEmpty &&
          (metodoPago == metodoTransferencia || metodoPago == metodoCheque)) {
        parts.add('$short ${_shortBankName(bancoOrigen!)}');
      } else {
        parts.add(short);
      }
    }
    if (numeroOperacion != null && numeroOperacion!.isNotEmpty) {
      parts.add('Op. #$numeroOperacion');
    }
    final dt = fechaPago ?? fallbackDate;
    if (dt != null) {
      parts.add(DateFormat('dd/MM').format(dt));
    }
    if (parts.isEmpty) return 'Pago registrado';
    return parts.join(' · ');
  }

  static String _shortBankName(String bank) {
    final clean = bank.trim();
    if (clean.toLowerCase().startsWith('banco ')) {
      final rest = clean.substring(6).trim();
      if (rest.isNotEmpty) return rest;
    }
    return clean;
  }

  static String _normalizeEstado(String raw) {
    final up = raw.trim().toUpperCase();
    if (estadosValidos.contains(up)) return up;
    if (up == 'PAGADA') return estadoPagado;
    if (up == 'ANULADA' || up == 'ANULADA_CON_NC') return estadoAnulado;
    return estadoPendiente;
  }

  static String? _normalizeMetodo(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final up = raw.trim().toUpperCase();
    if (metodosValidos.contains(up)) return up;
    return null;
  }

  static String? _cleanOptional(String? raw, {required int maxLen}) {
    if (raw == null) return null;
    final s = raw.trim();
    if (s.isEmpty) return null;
    return s.length > maxLen ? s.substring(0, maxLen) : s;
  }

  /// Verifica si un mapa de Firestore contiene algún campo del bloque transversal `2A`.
  static bool hasStructuredPaymentFields(Map<String, dynamic> map) {
    return map.containsKey('estadoPago') ||
        map.containsKey('metodoPago') ||
        map.containsKey('bancoOrigen') ||
        map.containsKey('numeroOperacion') ||
        map.containsKey('pagadoPor') ||
        map.containsKey('pagadoAt') ||
        map.containsKey('observacionPago') ||
        map.containsKey('comprobanteKey');
  }

  /// Parsea un [PaymentRecord] desde campos planos de un documento Firestore.
  /// Retorna `null` si el documento legacy no tiene ningún campo estructurado de pago.
  static PaymentRecord? fromFlatMapOrNull(Map<String, dynamic> map) {
    if (!hasStructuredPaymentFields(map)) return null;
    return PaymentRecord(
      estadoPago: (map['estadoPago'] ?? estadoPendiente).toString(),
      fechaPago: TmsBackbone.parseNullableDate(map['fechaPago']),
      metodoPago: map['metodoPago']?.toString(),
      bancoOrigen: map['bancoOrigen']?.toString(),
      numeroOperacion: map['numeroOperacion']?.toString(),
      pagadoPor: map['pagadoPor']?.toString(),
      pagadoAt: TmsBackbone.parseNullableDate(map['pagadoAt']),
      observacionPago: map['observacionPago']?.toString(),
      comprobanteKey: map['comprobanteKey']?.toString(),
      comprobanteMime: map['comprobanteMime']?.toString(),
      comprobanteSizeKb: (map['comprobanteSizeKb'] as num?)?.toInt(),
      comprobanteSubidoAt: TmsBackbone.parseNullableDate(map['comprobanteSubidoAt']),
    );
  }

  /// Serializa los campos planos aditivos listos para hacer merge en Firestore (`viaticos`, `gastos`, `liquidaciones`, etc.).
  /// Cuando [useFirestoreTimestamps] es `true`, persiste `fechaPago`, `pagadoAt` y `comprobanteSubidoAt` como `Timestamp`.
  Map<String, dynamic> toFlatMap({
    bool useFirestoreTimestamps = false,
    bool includeFechaPago = true,
  }) {
    dynamic encodeDate(DateTime dt) =>
        useFirestoreTimestamps ? Timestamp.fromDate(dt) : dt.toIso8601String();

    return {
      'estadoPago': estadoPago,
      if (includeFechaPago && fechaPago != null) 'fechaPago': encodeDate(fechaPago!),
      if (metodoPago != null) 'metodoPago': metodoPago,
      if (bancoOrigen != null) 'bancoOrigen': bancoOrigen,
      if (numeroOperacion != null) 'numeroOperacion': numeroOperacion,
      if (pagadoPor != null) 'pagadoPor': pagadoPor,
      if (pagadoAt != null) 'pagadoAt': encodeDate(pagadoAt!),
      if (observacionPago != null) 'observacionPago': observacionPago,
      if (comprobanteKey != null) 'comprobanteKey': comprobanteKey,
      if (comprobanteMime != null) 'comprobanteMime': comprobanteMime,
      if (comprobanteSizeKb != null) 'comprobanteSizeKb': comprobanteSizeKb,
      if (comprobanteSubidoAt != null) 'comprobanteSubidoAt': encodeDate(comprobanteSubidoAt!),
    };
  }

  PaymentRecord copyWith({
    String? estadoPago,
    DateTime? fechaPago,
    String? metodoPago,
    String? bancoOrigen,
    String? numeroOperacion,
    String? pagadoPor,
    DateTime? pagadoAt,
    String? observacionPago,
    String? comprobanteKey,
    String? comprobanteMime,
    int? comprobanteSizeKb,
    DateTime? comprobanteSubidoAt,
  }) {
    return PaymentRecord(
      estadoPago: estadoPago ?? this.estadoPago,
      fechaPago: fechaPago ?? this.fechaPago,
      metodoPago: metodoPago ?? this.metodoPago,
      bancoOrigen: bancoOrigen ?? this.bancoOrigen,
      numeroOperacion: numeroOperacion ?? this.numeroOperacion,
      pagadoPor: pagadoPor ?? this.pagadoPor,
      pagadoAt: pagadoAt ?? this.pagadoAt,
      observacionPago: observacionPago ?? this.observacionPago,
      comprobanteKey: comprobanteKey ?? this.comprobanteKey,
      comprobanteMime: comprobanteMime ?? this.comprobanteMime,
      comprobanteSizeKb: comprobanteSizeKb ?? this.comprobanteSizeKb,
      comprobanteSubidoAt: comprobanteSubidoAt ?? this.comprobanteSubidoAt,
    );
  }
}

