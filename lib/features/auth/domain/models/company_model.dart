import '../../../../core/utils/tms_backbone.dart';

class CompanyModel {
  final String id;              // mismo valor que idEmpresa (slug auto-generado)
  final String nombre;          // Razón Social: "Transportes Inostroza SpA"
  final String idAdmin;         // uid del administrador que la creó
  final DateTime creadaEn;
  final String? rut;            // RUT tributario chileno validado Módulo 11 (opcional para retrocompatibilidad)
  final String? nombreFantasia; // Nombre de fantasía / marca comercial del tenant (opcional)
  final String? giro;           // Giro comercial SII (opcional)
  final String? direccion;      // Dirección comercial / base operativa (opcional)
  final String? tipoOperacion;  // Ej: 'Contenedores / Puerto', 'Carga General', 'Mixto' (opcional)
  final bool activo;            // Estado activo del tenant (default true)

  CompanyModel({
    required this.id,
    required this.nombre,
    required this.idAdmin,
    required this.creadaEn,
    this.rut,
    this.nombreFantasia,
    this.giro,
    this.direccion,
    this.tipoOperacion,
    this.activo = true,
  });

  static String? _cleanOptional(dynamic raw) {
    final s = raw?.toString().trim();
    return (s != null && s.isNotEmpty) ? s : null;
  }

  Map<String, dynamic> toMap() {
    final cleanRut = _cleanOptional(rut);
    final cleanFantasia = _cleanOptional(nombreFantasia);
    final cleanGiro = _cleanOptional(giro);
    final cleanDireccion = _cleanOptional(direccion);
    final cleanTipoOp = _cleanOptional(tipoOperacion);
    return {
      'nombre': nombre,
      'idAdmin': idAdmin,
      'creadaEn': creadaEn.toIso8601String(),
      'activo': activo,
      'rut': ?cleanRut,
      'nombreFantasia': ?cleanFantasia,
      'giro': ?cleanGiro,
      'direccion': ?cleanDireccion,
      'tipoOperacion': ?cleanTipoOp,
    };
  }

  factory CompanyModel.fromMap(Map<String, dynamic> map, String documentId) {
    return CompanyModel(
      id: documentId,
      nombre: map['nombre'] ?? '',
      idAdmin: map['idAdmin'] ?? '',
      creadaEn: TmsBackbone.parseDate(map['creadaEn']),
      rut: _cleanOptional(map['rut']),
      nombreFantasia: _cleanOptional(map['nombreFantasia']),
      giro: _cleanOptional(map['giro']),
      direccion: _cleanOptional(map['direccion']),
      tipoOperacion: _cleanOptional(map['tipoOperacion']),
      activo: map['activo'] is bool ? map['activo'] as bool : true,
    );
  }

  CompanyModel copyWith({
    String? id,
    String? nombre,
    String? idAdmin,
    DateTime? creadaEn,
    String? rut,
    bool clearRut = false,
    String? nombreFantasia,
    bool clearNombreFantasia = false,
    String? giro,
    bool clearGiro = false,
    String? direccion,
    bool clearDireccion = false,
    String? tipoOperacion,
    bool clearTipoOperacion = false,
    bool? activo,
  }) {
    return CompanyModel(
      id: id ?? this.id,
      nombre: nombre ?? this.nombre,
      idAdmin: idAdmin ?? this.idAdmin,
      creadaEn: creadaEn ?? this.creadaEn,
      rut: clearRut ? null : (rut ?? this.rut),
      nombreFantasia: clearNombreFantasia ? null : (nombreFantasia ?? this.nombreFantasia),
      giro: clearGiro ? null : (giro ?? this.giro),
      direccion: clearDireccion ? null : (direccion ?? this.direccion),
      tipoOperacion: clearTipoOperacion ? null : (tipoOperacion ?? this.tipoOperacion),
      activo: activo ?? this.activo,
    );
  }
}
