import '../../../../core/utils/tms_backbone.dart';

class CompanyModel {
  final String id;       // mismo valor que idEmpresa (slug auto-generado)
  final String nombre;   // "Transportes Inostroza SpA"
  final String idAdmin;  // uid del administrador que la creó
  final DateTime creadaEn;
  final String? rut;     // RUT tributario chileno validado Módulo 11 (opcional para retrocompatibilidad)

  CompanyModel({
    required this.id,
    required this.nombre,
    required this.idAdmin,
    required this.creadaEn,
    this.rut,
  });

  Map<String, dynamic> toMap() {
    final cleanRut = rut?.trim();
    return {
      'nombre': nombre,
      'idAdmin': idAdmin,
      'creadaEn': creadaEn.toIso8601String(),
      if (cleanRut != null && cleanRut.isNotEmpty) 'rut': cleanRut,
    };
  }

  factory CompanyModel.fromMap(Map<String, dynamic> map, String documentId) {
    final rawRut = map['rut']?.toString().trim();
    return CompanyModel(
      id: documentId,
      nombre: map['nombre'] ?? '',
      idAdmin: map['idAdmin'] ?? '',
      creadaEn: TmsBackbone.parseDate(map['creadaEn']),
      rut: (rawRut != null && rawRut.isNotEmpty) ? rawRut : null,
    );
  }

  CompanyModel copyWith({
    String? id,
    String? nombre,
    String? idAdmin,
    DateTime? creadaEn,
    String? rut,
    bool clearRut = false,
  }) {
    return CompanyModel(
      id: id ?? this.id,
      nombre: nombre ?? this.nombre,
      idAdmin: idAdmin ?? this.idAdmin,
      creadaEn: creadaEn ?? this.creadaEn,
      rut: clearRut ? null : (rut ?? this.rut),
    );
  }
}
