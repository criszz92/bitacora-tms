import 'package:cloud_firestore/cloud_firestore.dart';

/// Tipos de movimiento válidos del Libro Auxiliar de Cuenta Corriente por Mandante (Fase 1 - V1.1).
class TipoMovimientoCuentaCorriente {
  static const String facturaEmitida = 'FACTURA_EMITIDA';
  static const String notaDebito = 'NOTA_DEBITO';
  static const String notaCredito = 'NOTA_CREDITO';
  static const String abonoBancario = 'ABONO_BANCARIO';
  static const String compensacionNc = 'COMPENSACION_NC';
  static const String descuentoComercial = 'DESCUENTO_COMERCIAL';
  static const String cesionFactoring = 'CESION_FACTORING';

  static const List<String> all = [
    facturaEmitida,
    notaDebito,
    notaCredito,
    abonoBancario,
    compensacionNc,
    descuentoComercial,
    cesionFactoring,
  ];

  static String label(String tipo) {
    switch (tipo) {
      case facturaEmitida:
        return 'Factura Emitida (+)';
      case notaDebito:
        return 'Nota de Débito (+)';
      case notaCredito:
        return 'Nota de Crédito (-)';
      case abonoBancario:
        return 'Abono Bancario (-)';
      case compensacionNc:
        return 'Compensación NC';
      case descuentoComercial:
        return 'Descuento Comercial (-)';
      case cesionFactoring:
        return 'Cesión Factoring';
      default:
        return tipo;
    }
  }
}

/// Estados válidos de documentos en Cuenta Corriente por Mandante.
class EstadoDocumentoCuentaCorriente {
  static const String pendiente = 'PENDIENTE';
  static const String pagada = 'PAGADA';
  static const String pagadaConCompensacionNc = 'PAGADA_CON_COMPENSACION_NC';
  static const String pagoParcialEnDisputa = 'PAGO_PARCIAL_EN_DISPUTA';
  static const String reversadaNc = 'REVERSADA_NC';
  static const String cedidaFactoring = 'CEDIDA_FACTORING';

  static const List<String> all = [
    pendiente,
    pagada,
    pagadaConCompensacionNc,
    pagoParcialEnDisputa,
    reversadaNc,
    cedidaFactoring,
  ];

  static String label(String estado) {
    switch (estado) {
      case pendiente:
        return 'Pendiente';
      case pagada:
        return 'Pagada';
      case pagadaConCompensacionNc:
        return 'Pagada c/ NC';
      case pagoParcialEnDisputa:
        return 'Parcial en Disputa';
      case reversadaNc:
        return 'Reversada NC';
      case cedidaFactoring:
        return 'Cedida Factoring';
      default:
        return estado;
    }
  }
}

/// Movimiento auditable en la colección `movimientos_cuenta_corriente/{movId}`.
class MovimientoCuentaCorriente {
  final String id;
  final String idEmpresa;
  final String clienteId;
  final String clienteNombre;
  final String tipoMovimiento;
  final String folioDte;
  final String? folioReferencia;
  final String? referenciaOperativa; // LIQ / OT
  final String? liquidacionId; // Vínculo auditable con liquidaciones/{id} al emitir FACTURA_EMITIDA (Bloque 3C)
  final double montoNeto;
  final double montoIva;
  final double montoTotal;
  final double montoAbonado;
  final String? compensadoConFolio;
  final DateTime fechaDocumento;
  final DateTime? fechaVencimiento;
  final String? numeroOperacion;
  final String? motivo;
  final String periodoContable; // YYYY-MM
  final String estadoDocumento;
  final String creadoPor;
  final DateTime creadoAt;
  final String? updatedBy;
  final DateTime? updatedAt;

  const MovimientoCuentaCorriente({
    required this.id,
    required this.idEmpresa,
    required this.clienteId,
    required this.clienteNombre,
    required this.tipoMovimiento,
    this.folioDte = '',
    this.folioReferencia,
    this.referenciaOperativa,
    this.liquidacionId,
    required this.montoNeto,
    required this.montoIva,
    required this.montoTotal,
    this.montoAbonado = 0.0,
    this.compensadoConFolio,
    required this.fechaDocumento,
    this.fechaVencimiento,
    this.numeroOperacion,
    this.motivo,
    required this.periodoContable,
    this.estadoDocumento = EstadoDocumentoCuentaCorriente.pendiente,
    required this.creadoPor,
    required this.creadoAt,
    this.updatedBy,
    this.updatedAt,
  });

  static DateTime _parseDate(dynamic value, {DateTime? fallback}) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String && value.trim().isNotEmpty) {
      final parsed = DateTime.tryParse(value.trim());
      if (parsed != null) return parsed;
    }
    return fallback ?? DateTime.now();
  }

  static DateTime? _parseNullableDate(dynamic value) {
    if (value == null) return null;
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String && value.trim().isNotEmpty) {
      return DateTime.tryParse(value.trim());
    }
    return null;
  }

  static String? _cleanOptional(dynamic value) {
    final s = value?.toString().trim() ?? '';
    return s.isEmpty ? null : s;
  }

  factory MovimientoCuentaCorriente.fromMap(Map<String, dynamic> map, String documentId) {
    final fechaDoc = _parseDate(map['fechaDocumento']);
    final rawPeriodo = (map['periodoContable'] ?? '').toString().trim();
    final defaultPeriodo =
        '${fechaDoc.year.toString().padLeft(4, '0')}-${fechaDoc.month.toString().padLeft(2, '0')}';

    return MovimientoCuentaCorriente(
      id: documentId,
      idEmpresa: (map['idEmpresa'] ?? '').toString().trim(),
      clienteId: (map['clienteId'] ?? '').toString().trim(),
      clienteNombre: (map['clienteNombre'] ?? '').toString().trim(),
      tipoMovimiento: (map['tipoMovimiento'] ?? TipoMovimientoCuentaCorriente.facturaEmitida)
          .toString()
          .trim(),
      folioDte: (map['folioDte'] ?? '').toString().trim(),
      folioReferencia: _cleanOptional(map['folioReferencia']),
      referenciaOperativa: _cleanOptional(map['referenciaOperativa']),
      liquidacionId: _cleanOptional(map['liquidacionId']),
      montoNeto: (map['montoNeto'] as num?)?.toDouble() ?? 0.0,
      montoIva: (map['montoIva'] as num?)?.toDouble() ?? 0.0,
      montoTotal: (map['montoTotal'] as num?)?.toDouble() ?? 0.0,
      montoAbonado: (map['montoAbonado'] as num?)?.toDouble() ?? 0.0,
      compensadoConFolio: _cleanOptional(map['compensadoConFolio']),
      fechaDocumento: fechaDoc,
      fechaVencimiento: _parseNullableDate(map['fechaVencimiento']),
      numeroOperacion: _cleanOptional(map['numeroOperacion']),
      motivo: _cleanOptional(map['motivo']),
      periodoContable: rawPeriodo.isNotEmpty ? rawPeriodo : defaultPeriodo,
      estadoDocumento: (map['estadoDocumento'] ?? EstadoDocumentoCuentaCorriente.pendiente)
          .toString()
          .trim(),
      creadoPor: (map['creadoPor'] ?? '').toString().trim(),
      creadoAt: _parseDate(map['creadoAt'], fallback: fechaDoc),
      updatedBy: _cleanOptional(map['updatedBy']),
      updatedAt: _parseNullableDate(map['updatedAt']),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'idEmpresa': idEmpresa,
      'clienteId': clienteId,
      'clienteNombre': clienteNombre,
      'tipoMovimiento': tipoMovimiento,
      'folioDte': folioDte,
      if (folioReferencia != null && folioReferencia!.trim().isNotEmpty)
        'folioReferencia': folioReferencia!.trim(),
      if (referenciaOperativa != null && referenciaOperativa!.trim().isNotEmpty)
        'referenciaOperativa': referenciaOperativa!.trim(),
      if (liquidacionId != null && liquidacionId!.trim().isNotEmpty)
        'liquidacionId': liquidacionId!.trim(),
      'montoNeto': montoNeto,
      'montoIva': montoIva,
      'montoTotal': montoTotal,
      'montoAbonado': montoAbonado,
      if (compensadoConFolio != null && compensadoConFolio!.trim().isNotEmpty)
        'compensadoConFolio': compensadoConFolio!.trim(),
      'fechaDocumento': fechaDocumento.toIso8601String(),
      if (fechaVencimiento != null) 'fechaVencimiento': fechaVencimiento!.toIso8601String(),
      if (numeroOperacion != null && numeroOperacion!.trim().isNotEmpty)
        'numeroOperacion': numeroOperacion!.trim(),
      if (motivo != null && motivo!.trim().isNotEmpty) 'motivo': motivo!.trim(),
      'periodoContable': periodoContable,
      'estadoDocumento': estadoDocumento,
      'creadoPor': creadoPor,
      'creadoAt': creadoAt.toIso8601String(),
      if (updatedBy != null && updatedBy!.trim().isNotEmpty) 'updatedBy': updatedBy!.trim(),
      if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
    };
  }

  MovimientoCuentaCorriente copyWith({
    String? id,
    String? idEmpresa,
    String? clienteId,
    String? clienteNombre,
    String? tipoMovimiento,
    String? folioDte,
    String? folioReferencia,
    String? referenciaOperativa,
    String? liquidacionId,
    double? montoNeto,
    double? montoIva,
    double? montoTotal,
    double? montoAbonado,
    String? compensadoConFolio,
    DateTime? fechaDocumento,
    DateTime? fechaVencimiento,
    String? numeroOperacion,
    String? motivo,
    String? periodoContable,
    String? estadoDocumento,
    String? creadoPor,
    DateTime? creadoAt,
    String? updatedBy,
    DateTime? updatedAt,
  }) {
    return MovimientoCuentaCorriente(
      id: id ?? this.id,
      idEmpresa: idEmpresa ?? this.idEmpresa,
      clienteId: clienteId ?? this.clienteId,
      clienteNombre: clienteNombre ?? this.clienteNombre,
      tipoMovimiento: tipoMovimiento ?? this.tipoMovimiento,
      folioDte: folioDte ?? this.folioDte,
      folioReferencia: folioReferencia ?? this.folioReferencia,
      referenciaOperativa: referenciaOperativa ?? this.referenciaOperativa,
      liquidacionId: liquidacionId ?? this.liquidacionId,
      montoNeto: montoNeto ?? this.montoNeto,
      montoIva: montoIva ?? this.montoIva,
      montoTotal: montoTotal ?? this.montoTotal,
      montoAbonado: montoAbonado ?? this.montoAbonado,
      compensadoConFolio: compensadoConFolio ?? this.compensadoConFolio,
      fechaDocumento: fechaDocumento ?? this.fechaDocumento,
      fechaVencimiento: fechaVencimiento ?? this.fechaVencimiento,
      numeroOperacion: numeroOperacion ?? this.numeroOperacion,
      motivo: motivo ?? this.motivo,
      periodoContable: periodoContable ?? this.periodoContable,
      estadoDocumento: estadoDocumento ?? this.estadoDocumento,
      creadoPor: creadoPor ?? this.creadoPor,
      creadoAt: creadoAt ?? this.creadoAt,
      updatedBy: updatedBy ?? this.updatedBy,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

/// Documento inmutable en `cierres_contables/{idEmpresa}_{YYYY-MM}`.
class CierreContableModel {
  static const String estadoCerrado = 'PERIODO_CERRADO';

  final String id;
  final String idEmpresa;
  final String periodo; // YYYY-MM
  final String estado;
  final String cerradoPor;
  final DateTime cerradoAt;

  const CierreContableModel({
    required this.id,
    required this.idEmpresa,
    required this.periodo,
    this.estado = estadoCerrado,
    required this.cerradoPor,
    required this.cerradoAt,
  });

  static String buildDocId(String idEmpresa, String periodo) =>
      '${idEmpresa.trim()}_${periodo.trim()}';

  factory CierreContableModel.fromMap(Map<String, dynamic> map, String documentId) {
    final rawCerradoAt = map['cerradoAt'];
    DateTime cerradoAt = DateTime.now();
    if (rawCerradoAt is Timestamp) {
      cerradoAt = rawCerradoAt.toDate();
    } else if (rawCerradoAt is DateTime) {
      cerradoAt = rawCerradoAt;
    } else if (rawCerradoAt is String) {
      cerradoAt = DateTime.tryParse(rawCerradoAt) ?? DateTime.now();
    }

    return CierreContableModel(
      id: documentId,
      idEmpresa: (map['idEmpresa'] ?? '').toString().trim(),
      periodo: (map['periodo'] ?? '').toString().trim(),
      estado: (map['estado'] ?? estadoCerrado).toString().trim(),
      cerradoPor: (map['cerradoPor'] ?? '').toString().trim(),
      cerradoAt: cerradoAt,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'idEmpresa': idEmpresa,
      'periodo': periodo,
      'estado': estado,
      'cerradoPor': cerradoPor,
      'cerradoAt': cerradoAt.toIso8601String(),
    };
  }
}

