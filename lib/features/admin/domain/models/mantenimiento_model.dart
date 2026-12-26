import 'package:cloud_firestore/cloud_firestore.dart';
import '../../../../core/models/payment_record.dart';
import '../../../../core/utils/tms_backbone.dart';

/// Tipos de intervención en la Hoja de Vida de Flota (`mantenimientos`, Bloque 2D).
class TipoIntervencionMantenimiento {
  static const String preventiva = 'PREVENTIVA';
  static const String correctiva = 'CORRECTIVA';
  static const String inspeccion = 'INSPECCION';

  static const List<String> all = [preventiva, correctiva, inspeccion];

  static String label(String tipo) {
    return switch (tipo) {
      preventiva => 'Preventiva',
      correctiva => 'Correctiva',
      inspeccion => 'Inspección',
      _ => tipo,
    };
  }
}

/// Ciclo de vida de una Orden de Trabajo (`PENDIENTE -> EN_TALLER -> CERRADA`).
class EstadoOrdenTrabajo {
  static const String pendiente = 'PENDIENTE';
  static const String enTaller = 'EN_TALLER';
  static const String cerrada = 'CERRADA';

  static const List<String> all = [pendiente, enTaller, cerrada];

  static String label(String estado) {
    return switch (estado) {
      pendiente => 'Pendiente',
      enTaller => 'En Taller',
      cerrada => 'Cerrada',
      _ => estado,
    };
  }
}

/// Modalidad de ejecución del taller (`PROPIO` vs. `EXTERNO`).
class ModalidadTallerMantenimiento {
  static const String propio = 'PROPIO';
  static const String externo = 'EXTERNO';

  static const List<String> all = [propio, externo];

  static String label(String mod) => mod == propio ? 'Taller Propio' : 'Taller Externo';
}

/// Ítem compacto de repuesto o insumo consumido en una intervención.
class RepuestoMantenimientoItem {
  final String nombre;
  final double cantidad;
  final double costoUnitario;

  const RepuestoMantenimientoItem({
    required this.nombre,
    this.cantidad = 1.0,
    required this.costoUnitario,
  });

  double get subtotal => (cantidad * costoUnitario).roundToDouble();

  factory RepuestoMantenimientoItem.fromMap(Map<String, dynamic> map) {
    return RepuestoMantenimientoItem(
      nombre: (map['nombre'] ?? '').toString().trim(),
      cantidad: (map['cantidad'] as num?)?.toDouble() ?? 1.0,
      costoUnitario: (map['costoUnitario'] as num?)?.toDouble() ?? 0.0,
    );
  }

  Map<String, dynamic> toMap() => {
        'nombre': nombre.trim(),
        'cantidad': cantidad,
        'costoUnitario': costoUnitario,
        'subtotal': subtotal,
      };
}

/// Registro auditable de Hoja de Vida y Orden de Trabajo en `mantenimientos/{docId}` (Bloque 2D).
///
/// - Usa `vehicleId` (patente) + `vehicleDocId` (`${idEmpresa}_${PATENTE}`).
/// - Conecta nativamente con [PaymentRecord] (`2A`/`2B`/reserva Cloudflare R2 `8A`) y con CxP (`2C`).
class MantenimientoModel {
  final String id;
  final String idEmpresa;
  final String vehicleId; // Patente normalizada
  final String vehicleDocId; // ${idEmpresa}_${PATENTE}
  final bool esSemirremolque;
  final String tipoIntervencion; // 'PREVENTIVA' | 'CORRECTIVA' | 'INSPECCION'
  final String estadoOt; // 'PENDIENTE' | 'EN_TALLER' | 'CERRADA'
  final String modalidadTaller; // 'PROPIO' | 'EXTERNO'
  final String? proveedorTaller;
  final String? rutProveedorTaller;
  final String? folioFacturaTaller;
  final List<String> componentesAtendidos; // Claves de planPreventivo (ej: aceiteMotor, balatas)
  final String descripcion;
  final String? diagnostico;
  final List<RepuestoMantenimientoItem> repuestos;
  final double costoManoObra;
  final double costoRepuestos;
  final double costoNeto;
  final double costoTotal;
  final double? odometroRegistro; // Odómetro tracto o km heredados rampla
  final DateTime fechaIntervencion;
  final DateTime? fechaIngresoTaller;
  final DateTime? fechaCierre;
  final String? origenIncidenciaId; // Enlace a incidencias/{id} si provino de Reporte de Chofer
  final String? cxpDocId; // Enlace a cuentas_por_pagar/{cxpId} si se generó obligación CxP
  final String? fotoFallaKey; // Reservado Etapa 2 (Cloudflare R2 · Bloque 8A — 0 Firebase Storage)
  final String creadoPor;
  final DateTime creadoAt;
  final String? updatedBy;
  final DateTime? updatedAt;
  final PaymentRecord? payment;

  const MantenimientoModel({
    required this.id,
    required this.idEmpresa,
    required this.vehicleId,
    required this.vehicleDocId,
    this.esSemirremolque = false,
    this.tipoIntervencion = TipoIntervencionMantenimiento.preventiva,
    this.estadoOt = EstadoOrdenTrabajo.pendiente,
    this.modalidadTaller = ModalidadTallerMantenimiento.externo,
    this.proveedorTaller,
    this.rutProveedorTaller,
    this.folioFacturaTaller,
    this.componentesAtendidos = const [],
    required this.descripcion,
    this.diagnostico,
    this.repuestos = const [],
    this.costoManoObra = 0.0,
    this.costoRepuestos = 0.0,
    this.costoNeto = 0.0,
    this.costoTotal = 0.0,
    this.odometroRegistro,
    required this.fechaIntervencion,
    this.fechaIngresoTaller,
    this.fechaCierre,
    this.origenIncidenciaId,
    this.cxpDocId,
    this.fotoFallaKey,
    required this.creadoPor,
    required this.creadoAt,
    this.updatedBy,
    this.updatedAt,
    this.payment,
  });

  bool get isPendiente => estadoOt == EstadoOrdenTrabajo.pendiente;
  bool get isEnTaller => estadoOt == EstadoOrdenTrabajo.enTaller;
  bool get isCerrada => estadoOt == EstadoOrdenTrabajo.cerrada;
  bool get isPagado => payment?.isPagado ?? false;
  bool get isPreventiva => tipoIntervencion == TipoIntervencionMantenimiento.preventiva;
  bool get isCorrectiva => tipoIntervencion == TipoIntervencionMantenimiento.correctiva;
  bool get isInspeccion => tipoIntervencion == TipoIntervencionMantenimiento.inspeccion;

  factory MantenimientoModel.fromMap(Map<String, dynamic> map, String docId) {
    final fecha = TmsBackbone.parseNullableDate(map['fechaIntervencion']) ?? DateTime.now();
    final rawRepuestos = map['repuestos'];
    final repuestos = <RepuestoMantenimientoItem>[];
    if (rawRepuestos is List) {
      for (final item in rawRepuestos) {
        if (item is Map) {
          repuestos.add(RepuestoMantenimientoItem.fromMap(Map<String, dynamic>.from(item)));
        }
      }
    }

    return MantenimientoModel(
      id: docId,
      idEmpresa: (map['idEmpresa'] ?? '').toString().trim(),
      vehicleId: (map['vehicleId'] ?? '').toString().trim(),
      vehicleDocId: (map['vehicleDocId'] ?? '').toString().trim(),
      esSemirremolque: map['esSemirremolque'] == true,
      tipoIntervencion: (map['tipoIntervencion'] ?? TipoIntervencionMantenimiento.preventiva)
          .toString()
          .trim()
          .toUpperCase(),
      estadoOt: (map['estadoOt'] ?? EstadoOrdenTrabajo.cerrada).toString().trim().toUpperCase(),
      modalidadTaller: (map['modalidadTaller'] ?? ModalidadTallerMantenimiento.externo)
          .toString()
          .trim()
          .toUpperCase(),
      proveedorTaller: _cleanOpt(map['proveedorTaller']),
      rutProveedorTaller: _cleanOpt(map['rutProveedorTaller']),
      folioFacturaTaller: _cleanOpt(map['folioFacturaTaller']),
      componentesAtendidos: map['componentesAtendidos'] is List
          ? (map['componentesAtendidos'] as List).map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList()
          : const [],
      descripcion: (map['descripcion'] ?? '').toString().trim(),
      diagnostico: _cleanOpt(map['diagnostico']),
      repuestos: repuestos,
      costoManoObra: (map['costoManoObra'] as num?)?.toDouble() ?? 0.0,
      costoRepuestos: (map['costoRepuestos'] as num?)?.toDouble() ?? 0.0,
      costoNeto: (map['costoNeto'] as num?)?.toDouble() ?? 0.0,
      costoTotal: (map['costoTotal'] as num?)?.toDouble() ?? 0.0,
      odometroRegistro: (map['odometroRegistro'] as num?)?.toDouble(),
      fechaIntervencion: fecha,
      fechaIngresoTaller: TmsBackbone.parseNullableDate(map['fechaIngresoTaller']),
      fechaCierre: TmsBackbone.parseNullableDate(map['fechaCierre']),
      origenIncidenciaId: _cleanOpt(map['origenIncidenciaId']),
      cxpDocId: _cleanOpt(map['cxpDocId']),
      fotoFallaKey: _cleanOpt(map['fotoFallaKey']),
      creadoPor: (map['creadoPor'] ?? '').toString().trim(),
      creadoAt: TmsBackbone.parseNullableDate(map['creadoAt']) ?? fecha,
      updatedBy: _cleanOpt(map['updatedBy']),
      updatedAt: TmsBackbone.parseNullableDate(map['updatedAt']),
      payment: PaymentRecord.fromFlatMapOrNull(map),
    );
  }

  Map<String, dynamic> toMap({bool useFirestoreTimestamps = false}) {
    return {
      'idEmpresa': idEmpresa.trim(),
      'vehicleId': vehicleId.trim(),
      'vehicleDocId': vehicleDocId.trim(),
      'esSemirremolque': esSemirremolque,
      'tipoIntervencion': tipoIntervencion,
      'estadoOt': estadoOt,
      'modalidadTaller': modalidadTaller,
      if (proveedorTaller != null && proveedorTaller!.trim().isNotEmpty)
        'proveedorTaller': proveedorTaller!.trim(),
      if (rutProveedorTaller != null && rutProveedorTaller!.trim().isNotEmpty)
        'rutProveedorTaller': rutProveedorTaller!.trim(),
      if (folioFacturaTaller != null && folioFacturaTaller!.trim().isNotEmpty)
        'folioFacturaTaller': folioFacturaTaller!.trim(),
      if (componentesAtendidos.isNotEmpty) 'componentesAtendidos': componentesAtendidos,
      'descripcion': descripcion.trim(),
      if (diagnostico != null && diagnostico!.trim().isNotEmpty)
        'diagnostico': diagnostico!.trim(),
      if (repuestos.isNotEmpty) 'repuestos': repuestos.map((r) => r.toMap()).toList(),
      'costoManoObra': costoManoObra,
      'costoRepuestos': costoRepuestos,
      'costoNeto': costoNeto,
      'costoTotal': costoTotal,
      if (odometroRegistro != null) 'odometroRegistro': odometroRegistro,
      'fechaIntervencion': fechaIntervencion.toIso8601String(),
      'anioIntervencion': fechaIntervencion.year,
      if (fechaIngresoTaller != null) 'fechaIngresoTaller': fechaIngresoTaller!.toIso8601String(),
      if (fechaCierre != null) 'fechaCierre': fechaCierre!.toIso8601String(),
      if (origenIncidenciaId != null && origenIncidenciaId!.trim().isNotEmpty)
        'origenIncidenciaId': origenIncidenciaId!.trim(),
      if (cxpDocId != null && cxpDocId!.trim().isNotEmpty) 'cxpDocId': cxpDocId!.trim(),
      if (fotoFallaKey != null && fotoFallaKey!.trim().isNotEmpty)
        'fotoFallaKey': fotoFallaKey!.trim(),
      'creadoPor': creadoPor.trim(),
      'creadoAt': useFirestoreTimestamps
          ? Timestamp.fromDate(creadoAt)
          : creadoAt.toIso8601String(),
      if (updatedBy != null && updatedBy!.trim().isNotEmpty) 'updatedBy': updatedBy!.trim(),
      if (updatedAt != null)
        'updatedAt': useFirestoreTimestamps
            ? Timestamp.fromDate(updatedAt!)
            : updatedAt!.toIso8601String(),
      if (payment != null)
        ...payment!.toFlatMap(useFirestoreTimestamps: useFirestoreTimestamps),
    };
  }

  MantenimientoModel copyWith({
    String? id,
    String? idEmpresa,
    String? vehicleId,
    String? vehicleDocId,
    bool? esSemirremolque,
    String? tipoIntervencion,
    String? estadoOt,
    String? modalidadTaller,
    String? proveedorTaller,
    String? rutProveedorTaller,
    String? folioFacturaTaller,
    List<String>? componentesAtendidos,
    String? descripcion,
    String? diagnostico,
    List<RepuestoMantenimientoItem>? repuestos,
    double? costoManoObra,
    double? costoRepuestos,
    double? costoNeto,
    double? costoTotal,
    double? odometroRegistro,
    DateTime? fechaIntervencion,
    DateTime? fechaIngresoTaller,
    DateTime? fechaCierre,
    String? origenIncidenciaId,
    String? cxpDocId,
    String? fotoFallaKey,
    String? creadoPor,
    DateTime? creadoAt,
    String? updatedBy,
    DateTime? updatedAt,
    PaymentRecord? payment,
  }) {
    return MantenimientoModel(
      id: id ?? this.id,
      idEmpresa: idEmpresa ?? this.idEmpresa,
      vehicleId: vehicleId ?? this.vehicleId,
      vehicleDocId: vehicleDocId ?? this.vehicleDocId,
      esSemirremolque: esSemirremolque ?? this.esSemirremolque,
      tipoIntervencion: tipoIntervencion ?? this.tipoIntervencion,
      estadoOt: estadoOt ?? this.estadoOt,
      modalidadTaller: modalidadTaller ?? this.modalidadTaller,
      proveedorTaller: proveedorTaller ?? this.proveedorTaller,
      rutProveedorTaller: rutProveedorTaller ?? this.rutProveedorTaller,
      folioFacturaTaller: folioFacturaTaller ?? this.folioFacturaTaller,
      componentesAtendidos: componentesAtendidos ?? this.componentesAtendidos,
      descripcion: descripcion ?? this.descripcion,
      diagnostico: diagnostico ?? this.diagnostico,
      repuestos: repuestos ?? this.repuestos,
      costoManoObra: costoManoObra ?? this.costoManoObra,
      costoRepuestos: costoRepuestos ?? this.costoRepuestos,
      costoNeto: costoNeto ?? this.costoNeto,
      costoTotal: costoTotal ?? this.costoTotal,
      odometroRegistro: odometroRegistro ?? this.odometroRegistro,
      fechaIntervencion: fechaIntervencion ?? this.fechaIntervencion,
      fechaIngresoTaller: fechaIngresoTaller ?? this.fechaIngresoTaller,
      fechaCierre: fechaCierre ?? this.fechaCierre,
      origenIncidenciaId: origenIncidenciaId ?? this.origenIncidenciaId,
      cxpDocId: cxpDocId ?? this.cxpDocId,
      fotoFallaKey: fotoFallaKey ?? this.fotoFallaKey,
      creadoPor: creadoPor ?? this.creadoPor,
      creadoAt: creadoAt ?? this.creadoAt,
      updatedBy: updatedBy ?? this.updatedBy,
      updatedAt: updatedAt ?? this.updatedAt,
      payment: payment ?? this.payment,
    );
  }

  static String? _cleanOpt(dynamic v) {
    final s = v?.toString().trim() ?? '';
    return s.isEmpty ? null : s;
  }
}

