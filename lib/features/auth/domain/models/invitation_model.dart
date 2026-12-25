import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../../core/utils/tms_backbone.dart';

class InvitationModel {
  static const Duration defaultTtl = Duration(hours: 48);
  static const String rolChofer = 'CHOFER';
  static const String rolAdmin = 'ADMIN';

  final String id;
  final String codigo; // Ej: "BIT-XXXX-XXXX-XXXX" (o legacy "BIT-XXXX")
  final String idEmpresa; // La empresa a la que pertenece este código
  final String rol; // 'CHOFER' (default legacy) o 'ADMIN' (emitido exclusivamente por SUPER_ADMIN)
  final bool usada; // true cuando un usuario ya lo usó o fue revocado
  final bool revocada; // true cuando un admin revocó el código
  final DateTime creadaEn;
  final DateTime? expiresAt; // Caducidad escrita como Timestamp nativo de Firestore (lectura retrocompatible ISO)
  final String? usadaPor; // uid del usuario que lo usó (para auditoría)

  InvitationModel({
    required this.id,
    required this.codigo,
    required this.idEmpresa,
    required this.usada,
    required this.creadaEn,
    String rol = rolChofer,
    this.revocada = false,
    this.expiresAt,
    this.usadaPor,
  }) : rol = normalizeRol(rol);

  static String normalizeRol(dynamic raw) {
    final normalized = (raw ?? rolChofer).toString().trim().toUpperCase();
    return normalized == rolAdmin ? rolAdmin : rolChofer;
  }

  bool get isAdminInvitation => rol == rolAdmin;
  bool get isChoferInvitation => rol == rolChofer;

  /// Filtra únicamente invitaciones de conductores (`rol == 'CHOFER'` o documentos
  /// legacy sin campo `rol`), excluyendo explícitamente invitaciones `rol == 'ADMIN'`
  /// emitidas por `SUPER_ADMIN` desde HEIRLOG Console.
  static List<InvitationModel> filterForDriverManagement(
    Iterable<InvitationModel> invitations,
  ) {
    return invitations.where((inv) => inv.isChoferInvitation).toList();
  }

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
      'rol': rol,
      'usada': usada,
      'revocada': revocada,
      'creadaEn': creadaEn.toIso8601String(),
      'expiresAt': expiresAt != null ? Timestamp.fromDate(expiresAt!) : null,
      'usadaPor': usadaPor,
    };
  }

  factory InvitationModel.fromMap(Map<String, dynamic> map, String documentId) {
    return InvitationModel(
      id: documentId,
      codigo: map['codigo'] ?? '',
      idEmpresa: map['idEmpresa'] ?? '',
      rol: normalizeRol(map['rol']),
      usada: map['usada'] == true,
      revocada: map['revocada'] == true,
      creadaEn: TmsBackbone.parseDate(map['creadaEn']),
      expiresAt: TmsBackbone.parseNullableDate(map['expiresAt']),
      usadaPor: map['usadaPor'],
    );
  }
}
