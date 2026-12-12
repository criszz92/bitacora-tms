import '../../../../core/utils/tms_backbone.dart';

class InvitationModel {
  static const Duration defaultTtl = Duration(hours: 48);

  final String id;
  final String codigo; // Ej: "BIT-XXXX-XXXX-XXXX" (o legacy "BIT-XXXX")
  final String idEmpresa; // La empresa a la que pertenece este código
  final bool usada; // true cuando un chofer ya lo usó o fue revocado
  final bool revocada; // true cuando un admin revocó el código
  final DateTime creadaEn;
  final DateTime? expiresAt; // Caducidad (48 h por defecto en códigos nuevos)
  final String? usadaPor; // uid del chofer que lo usó (para auditoría)

  InvitationModel({
    required this.id,
    required this.codigo,
    required this.idEmpresa,
    required this.usada,
    required this.creadaEn,
    this.revocada = false,
    this.expiresAt,
    this.usadaPor,
  });

  /// Indica si la invitación venció respecto a [now] (por defecto `DateTime.now()`).
  bool isExpired([DateTime? now]) {
    if (expiresAt == null) return false;
    return (now ?? DateTime.now()).isAfter(expiresAt!);
  }

  /// Indica si el código puede ser canjeado (no usado, no revocado y vigente).
  bool isValidForRedemption([DateTime? now]) {
    return !usada && !revocada && !isExpired(now);
  }

  Map<String, dynamic> toMap() {
    return {
      'codigo': codigo,
      'idEmpresa': idEmpresa,
      'usada': usada,
      'revocada': revocada,
      'creadaEn': creadaEn.toIso8601String(),
      'expiresAt': expiresAt?.toIso8601String(),
      'usadaPor': usadaPor,
    };
  }

  factory InvitationModel.fromMap(Map<String, dynamic> map, String documentId) {
    return InvitationModel(
      id: documentId,
      codigo: map['codigo'] ?? '',
      idEmpresa: map['idEmpresa'] ?? '',
      usada: map['usada'] == true,
      revocada: map['revocada'] == true,
      creadaEn: TmsBackbone.parseDate(map['creadaEn']),
      expiresAt: TmsBackbone.parseNullableDate(map['expiresAt']),
      usadaPor: map['usadaPor'],
    );
  }
}
