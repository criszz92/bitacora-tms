import 'package:cloud_firestore/cloud_firestore.dart';
import '../../../../core/models/payment_record.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../services/sii_dte_csv_parser.dart';

/// Códigos DTE chilenos relevantes en Registro de Compras (`RCV_COMPRAS`) y obligaciones manuales.
class TipoDteCompra {
  static const int facturaElectronica = 33;
  static const int facturaExenta = 34;
  static const int facturaCompra = 46;
  static const int notaDebito = 56;
  static const int notaCredito = 61;
  static const int cuotaManualSinDte = 99;

  static const List<int> all = [
    facturaElectronica,
    facturaExenta,
    facturaCompra,
    notaDebito,
    notaCredito,
    cuotaManualSinDte,
  ];

  static bool isNotaCredito(int tipoDte) => tipoDte == notaCredito;
  static bool isNotaDebito(int tipoDte) => tipoDte == notaDebito;

  static String label(int tipoDte) {
    return switch (tipoDte) {
      facturaElectronica => 'Factura Afecta (33)',
      facturaExenta => 'Factura Exenta (34)',
      facturaCompra => 'Factura de Compra (46)',
      notaDebito => 'Nota de Débito (56)',
      notaCredito => 'Nota de Crédito (61)',
      cuotaManualSinDte => 'Obligación / Leasing',
      _ => 'DTE $tipoDte',
    };
  }

  static String shortBadge(int tipoDte) {
    return switch (tipoDte) {
      facturaElectronica => 'FAC 33',
      facturaExenta => 'EXE 34',
      facturaCompra => 'FCP 46',
      notaDebito => 'ND 56',
      notaCredito => 'NC 61',
      cuotaManualSinDte => 'MANUAL',
      _ => 'DTE $tipoDte',
    };
  }
}

/// Categorías operativas de Cuentas por Pagar (`2.5`).
class CategoriaCompraCxp {
  static const String combustible = 'COMBUSTIBLE';
  static const String tallerMantenimiento = 'TALLER_MANTENIMIENTO';
  static const String neumaticos = 'NEUMATICOS';
  static const String peajesTag = 'PEAJES_TAG';
  static const String leasingCuotas = 'LEASING_CUOTAS';
  static const String serviciosOtros = 'SERVICIOS_OTROS';

  static const List<String> all = [
    combustible,
    tallerMantenimiento,
    neumaticos,
    peajesTag,
    leasingCuotas,
    serviciosOtros,
  ];

  static String label(String cat) {
    return switch (cat) {
      combustible => 'Combustible',
      tallerMantenimiento => 'Taller / Repuestos',
      neumaticos => 'Neumáticos',
      peajesTag => 'Peajes / TAG',
      leasingCuotas => 'Leasing / Cuotas',
      _ => 'Servicios / Otros',
    };
  }

  static String _normProveedor(String raw) {
    var s = raw.trim().toUpperCase();
    const acc = {
      'Á': 'A',
      'É': 'E',
      'Í': 'I',
      'Ó': 'O',
      'Ú': 'U',
      'Ü': 'U',
      'Ñ': 'N',
    };
    acc.forEach((k, v) => s = s.replaceAll(k, v));
    return s;
  }

  /// Clasificador determinista liviano por código tributario SII y razón social / glosa de compra.
  ///
  /// Prioridad #1: `codigoOtroImpuesto` `28` (IEPD diésel) o `35` (gasolina) -> `COMBUSTIBLE`
  /// independientemente del nombre del servicentro concesionario.
  static String inferirCategoria(
    String razonSocial, {
    String? tipoCompra,
    String? codigoOtroImpuesto,
  }) {
    final codOtro =
        (codigoOtroImpuesto ?? '').trim().split(RegExp(r'[.,\s]+')).first;
    if (codOtro == '28' || codOtro == '35') {
      return combustible;
    }

    final norm = _normProveedor('${razonSocial.trim()} ${tipoCompra ?? ''}');
    if (norm.contains('COPEC') ||
        norm.contains('SHELL') ||
        norm.contains('ENEX') ||
        norm.contains('PETROBRAS') ||
        norm.contains('ARAMCO') ||
        norm.contains('COMBUSTIBLE') ||
        norm.contains('DIESEL') ||
        norm.contains('ESMAX')) {
      return combustible;
    }
    if (norm.contains('NEUMAT') ||
        norm.contains('GOODYEAR') ||
        norm.contains('BRIDGESTONE') ||
        norm.contains('MICHELIN') ||
        norm.contains('VULCANIZ')) {
      return neumaticos;
    }
    if (norm.contains('LEASING') ||
        norm.contains('TANNER') ||
        norm.contains('FORUM') ||
        norm.contains('FINANCIER') ||
        norm.contains('CUOTA')) {
      return leasingCuotas;
    }
    if (norm.contains('AUTOPISTA') ||
        norm.contains('CONCESIONARIA') ||
        norm.contains('COSTANERA') ||
        norm.contains('VESPUCIO') ||
        norm.contains('TAG') ||
        norm.contains('RUTA DEL') ||
        norm.contains('PEAJE')) {
      return peajesTag;
    }
    if (norm.contains('MODO GPS') || norm.contains('MODOGPS')) {
      return serviciosOtros;
    }
    if (norm.contains('TALLER') ||
        norm.contains('REPUESTO') ||
        norm.contains('REPUEST') ||
        norm.contains('MUNDOREPUESTOS') ||
        norm.contains('SCANIA') ||
        norm.contains('VOLVO') ||
        norm.contains('KAUFMANN') ||
        norm.contains('DERCO') ||
        norm.contains('SALINAS') ||
        norm.contains('MANTENIM') ||
        norm.contains('LUBRIC') ||
        norm.contains('IMPLEMENTOS') ||
        norm.contains('SK COMERCIAL') ||
        norm.contains('CASA DEL FILTRO') ||
        norm.contains('FILTRO') ||
        norm.contains('CONSTRUMART') ||
        norm.contains('SODIMAC')) {
      return tallerMantenimiento;
    }
    return serviciosOtros;
  }
}

/// Estado canónico de una Cuenta por Pagar (`cuentas_por_pagar/{cxpId}`).
class EstadoCuentaPorPagar {
  static const String pendiente = 'PENDIENTE';
  static const String pagado = 'PAGADO';
  static const String anulado = 'ANULADO';

  static const List<String> all = [pendiente, pagado, anulado];
}

/// Documento espejo de Cuenta por Pagar (`RCV_COMPRAS` SII u obligación manual/leasing — Bloque 2C).
/// Conecta nativamente con [PaymentRecord] (`2A`/`2B`: transferencias, efectivo `VE-AAAA-NNNN`, campos R2).
class CuentaPorPagarModel {
  static const String origenRcvCompras = 'RCV_COMPRAS';
  static const String origenManual = 'MANUAL';

  final String id;
  final String idEmpresa;
  final String origen; // 'RCV_COMPRAS' | 'MANUAL'
  final int tipoDte; // 33, 34, 46, 56, 61, 99
  final String? tipoCompra; // 'Del Giro', 'Activo Fijo', etc.
  final String rutEmisor; // Normalizado: 76123456-K
  final String razonSocialEmisor;
  final String folio;
  final DateTime fechaDocumento;
  final DateTime? fechaRecepcion;
  final DateTime? fechaVencimiento;
  final String periodoContable; // YYYY-MM
  final String categoria;
  final double montoExento;
  final double montoNeto;
  final double montoIvaRecuperable;
  final double montoIvaNoRecuperable;
  final double otrosImpuestos;
  final double montoTotal;
  final String estado; // 'PENDIENTE' | 'PAGADO' | 'ANULADO'
  final String creadoPor;
  final DateTime creadoAt;
  final String? updatedBy;
  final DateTime? updatedAt;
  final String? notas;

  /// Bloque transversal de pago (`2A` / `2B` / reserva `R2`).
  final PaymentRecord? payment;

  const CuentaPorPagarModel({
    required this.id,
    required this.idEmpresa,
    this.origen = origenRcvCompras,
    required this.tipoDte,
    this.tipoCompra,
    required this.rutEmisor,
    required this.razonSocialEmisor,
    required this.folio,
    required this.fechaDocumento,
    this.fechaRecepcion,
    this.fechaVencimiento,
    required this.periodoContable,
    this.categoria = CategoriaCompraCxp.serviciosOtros,
    this.montoExento = 0.0,
    required this.montoNeto,
    required this.montoIvaRecuperable,
    this.montoIvaNoRecuperable = 0.0,
    this.otrosImpuestos = 0.0,
    required this.montoTotal,
    this.estado = EstadoCuentaPorPagar.pendiente,
    required this.creadoPor,
    required this.creadoAt,
    this.updatedBy,
    this.updatedAt,
    this.notas,
    this.payment,
  });

  bool get isNotaCredito => TipoDteCompra.isNotaCredito(tipoDte);
  bool get isPendiente => estado == EstadoCuentaPorPagar.pendiente;
  bool get isPagado => estado == EstadoCuentaPorPagar.pagado;
  bool get isAnulado => estado == EstadoCuentaPorPagar.anulado;

  /// Signo contable: Nota de Crédito (DTE 61) resta tanto la obligación CxP como el IVA Crédito.
  int get sign => isNotaCredito ? -1 : 1;

  double get signedTotal => montoTotal * sign;
  double get signedNeto => montoNeto * sign;
  double get signedIvaCredito => montoIvaRecuperable * sign;

  /// Clave determinista de deduplicación dentro del tenant: `tipoDte|rutEmisorNorm|folioNorm`.
  String get dedupKey => buildDedupKey(
        tipoDte: tipoDte,
        rutEmisor: rutEmisor,
        folio: folio,
      );

  static String buildDedupKey({
    required int tipoDte,
    required String rutEmisor,
    required String folio,
  }) {
    final normRut = SiiDteCsvParser.normalizarRut(rutEmisor);
    final normFolio = folio.trim().toUpperCase().replaceAll(RegExp(r'^0+(?=\d)'), '');
    return '$tipoDte|$normRut|$normFolio';
  }

  /// ID determinista de documento en `cuentas_por_pagar/{id}` para importación idempotente `RCV_COMPRAS`.
  static String buildDeterministicDocId({
    required String idEmpresa,
    required int tipoDte,
    required String rutEmisor,
    required String folio,
  }) {
    final emp = idEmpresa.trim().replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
    final rut = SiiDteCsvParser.normalizarRut(rutEmisor).replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    final fol = folio
        .trim()
        .toUpperCase()
        .replaceAll(RegExp(r'^0+(?=\d)'), '')
        .replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    return 'cxp_${emp}_${tipoDte}_${rut}_$fol';
  }

  factory CuentaPorPagarModel.fromMap(Map<String, dynamic> map, String documentId) {
    final fechaDoc = TmsBackbone.parseNullableDate(map['fechaDocumento']) ?? DateTime.now();
    final defaultPeriodo =
        '${fechaDoc.year.toString().padLeft(4, '0')}-${fechaDoc.month.toString().padLeft(2, '0')}';
    final rawPeriodo = (map['periodoContable'] ?? '').toString().trim();

    return CuentaPorPagarModel(
      id: documentId,
      idEmpresa: (map['idEmpresa'] ?? '').toString().trim(),
      origen: (map['origen'] ?? origenRcvCompras).toString().trim(),
      tipoDte: (map['tipoDte'] as num?)?.toInt() ?? TipoDteCompra.facturaElectronica,
      tipoCompra: _cleanOptional(map['tipoCompra']),
      rutEmisor: SiiDteCsvParser.normalizarRut((map['rutEmisor'] ?? '').toString()),
      razonSocialEmisor: (map['razonSocialEmisor'] ?? '').toString().trim(),
      folio: (map['folio'] ?? '').toString().trim(),
      fechaDocumento: fechaDoc,
      fechaRecepcion: TmsBackbone.parseNullableDate(map['fechaRecepcion']),
      fechaVencimiento: TmsBackbone.parseNullableDate(map['fechaVencimiento']),
      periodoContable: rawPeriodo.isNotEmpty ? rawPeriodo : defaultPeriodo,
      categoria: (map['categoria'] ?? CategoriaCompraCxp.serviciosOtros).toString().trim(),
      montoExento: (map['montoExento'] as num?)?.toDouble() ?? 0.0,
      montoNeto: (map['montoNeto'] as num?)?.toDouble() ?? 0.0,
      montoIvaRecuperable: (map['montoIvaRecuperable'] as num?)?.toDouble() ?? 0.0,
      montoIvaNoRecuperable: (map['montoIvaNoRecuperable'] as num?)?.toDouble() ?? 0.0,
      otrosImpuestos: (map['otrosImpuestos'] as num?)?.toDouble() ?? 0.0,
      montoTotal: (map['montoTotal'] as num?)?.toDouble() ?? 0.0,
      estado: (map['estado'] ?? EstadoCuentaPorPagar.pendiente).toString().trim().toUpperCase(),
      creadoPor: (map['creadoPor'] ?? '').toString().trim(),
      creadoAt: TmsBackbone.parseNullableDate(map['creadoAt']) ?? fechaDoc,
      updatedBy: _cleanOptional(map['updatedBy']),
      updatedAt: TmsBackbone.parseNullableDate(map['updatedAt']),
      notas: _cleanOptional(map['notas']),
      payment: PaymentRecord.fromFlatMapOrNull(map),
    );
  }

  Map<String, dynamic> toMap({bool useFirestoreTimestamps = false}) {
    return {
      'idEmpresa': idEmpresa.trim(),
      'origen': origen,
      'tipoDte': tipoDte,
      if (tipoCompra != null && tipoCompra!.trim().isNotEmpty) 'tipoCompra': tipoCompra!.trim(),
      'rutEmisor': SiiDteCsvParser.normalizarRut(rutEmisor),
      'razonSocialEmisor': razonSocialEmisor.trim(),
      'folio': folio.trim(),
      'fechaDocumento': fechaDocumento.toIso8601String(),
      if (fechaRecepcion != null) 'fechaRecepcion': fechaRecepcion!.toIso8601String(),
      if (fechaVencimiento != null) 'fechaVencimiento': fechaVencimiento!.toIso8601String(),
      'periodoContable': periodoContable.trim(),
      'categoria': categoria,
      'montoExento': montoExento,
      'montoNeto': montoNeto,
      'montoIvaRecuperable': montoIvaRecuperable,
      'montoIvaNoRecuperable': montoIvaNoRecuperable,
      'otrosImpuestos': otrosImpuestos,
      'montoTotal': montoTotal,
      'estado': estado,
      'creadoPor': creadoPor.trim(),
      'creadoAt': useFirestoreTimestamps
          ? Timestamp.fromDate(creadoAt)
          : creadoAt.toIso8601String(),
      if (updatedBy != null && updatedBy!.trim().isNotEmpty) 'updatedBy': updatedBy!.trim(),
      if (updatedAt != null)
        'updatedAt': useFirestoreTimestamps
            ? Timestamp.fromDate(updatedAt!)
            : updatedAt!.toIso8601String(),
      if (notas != null && notas!.trim().isNotEmpty) 'notas': notas!.trim(),
      if (payment != null)
        ...payment!.toFlatMap(useFirestoreTimestamps: useFirestoreTimestamps),
    };
  }

  CuentaPorPagarModel copyWith({
    String? id,
    String? idEmpresa,
    String? origen,
    int? tipoDte,
    String? tipoCompra,
    String? rutEmisor,
    String? razonSocialEmisor,
    String? folio,
    DateTime? fechaDocumento,
    DateTime? fechaRecepcion,
    DateTime? fechaVencimiento,
    String? periodoContable,
    String? categoria,
    double? montoExento,
    double? montoNeto,
    double? montoIvaRecuperable,
    double? montoIvaNoRecuperable,
    double? otrosImpuestos,
    double? montoTotal,
    String? estado,
    String? creadoPor,
    DateTime? creadoAt,
    String? updatedBy,
    DateTime? updatedAt,
    String? notas,
    PaymentRecord? payment,
  }) {
    return CuentaPorPagarModel(
      id: id ?? this.id,
      idEmpresa: idEmpresa ?? this.idEmpresa,
      origen: origen ?? this.origen,
      tipoDte: tipoDte ?? this.tipoDte,
      tipoCompra: tipoCompra ?? this.tipoCompra,
      rutEmisor: rutEmisor ?? this.rutEmisor,
      razonSocialEmisor: razonSocialEmisor ?? this.razonSocialEmisor,
      folio: folio ?? this.folio,
      fechaDocumento: fechaDocumento ?? this.fechaDocumento,
      fechaRecepcion: fechaRecepcion ?? this.fechaRecepcion,
      fechaVencimiento: fechaVencimiento ?? this.fechaVencimiento,
      periodoContable: periodoContable ?? this.periodoContable,
      categoria: categoria ?? this.categoria,
      montoExento: montoExento ?? this.montoExento,
      montoNeto: montoNeto ?? this.montoNeto,
      montoIvaRecuperable: montoIvaRecuperable ?? this.montoIvaRecuperable,
      montoIvaNoRecuperable: montoIvaNoRecuperable ?? this.montoIvaNoRecuperable,
      otrosImpuestos: otrosImpuestos ?? this.otrosImpuestos,
      montoTotal: montoTotal ?? this.montoTotal,
      estado: estado ?? this.estado,
      creadoPor: creadoPor ?? this.creadoPor,
      creadoAt: creadoAt ?? this.creadoAt,
      updatedBy: updatedBy ?? this.updatedBy,
      updatedAt: updatedAt ?? this.updatedAt,
      notas: notas ?? this.notas,
      payment: payment ?? this.payment,
    );
  }

  static String? _cleanOptional(dynamic v) {
    final s = v?.toString().trim() ?? '';
    return s.isEmpty ? null : s;
  }
}

