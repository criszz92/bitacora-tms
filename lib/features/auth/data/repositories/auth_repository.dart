import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../../domain/models/user_model.dart';
import '../../domain/models/company_model.dart';
import '../../domain/models/invitation_model.dart';

/// Alfabeto seguro de 32 símbolos no ambiguos (sin 0/O/1/I).
/// 12 caracteres aleatorios con `Random.secure()` = `12 * log2(32)` = 60 bits de entropía.
const String kSecureInvitationAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

/// Genera un código de invitación criptográficamente seguro (`SEC-016`):
/// 12 símbolos de [kSecureInvitationAlphabet] en formato `BIT-XXXX-XXXX-XXXX`.
String generateSecureInvitationCode([Random? random]) {
  final rng = random ?? Random.secure();
  final raw = List<String>.generate(
    12,
    (_) => kSecureInvitationAlphabet[rng.nextInt(kSecureInvitationAlphabet.length)],
  ).join();
  return 'BIT-${raw.substring(0, 4)}-${raw.substring(4, 8)}-${raw.substring(8, 12)}';
}

class AuthRepository {
  final FirebaseFirestore _firestore;
  final DateTime Function() _now;

  AuthRepository({
    FirebaseFirestore? firestore,
    DateTime Function()? now,
  })  : _firestore = firestore ?? FirebaseFirestore.instance,
        _now = now ?? DateTime.now;

  // ─────────────────────────────────────────────
  // FLUJO ADMIN — Primer registro
  // ─────────────────────────────────────────────

  /// Crea el perfil de un administrador nuevo.
  /// Genera un idEmpresa único a partir del nombre de la empresa.
  /// Crea el documento en `empresas` y en `usuarios`.
  Future<void> createAdminProfile({
    required User authUser,
    required String nombre,
    required String nombreEmpresa,
  }) async {
    final idEmpresa = _generateEmpresaId(nombreEmpresa);

    final company = CompanyModel(
      id: idEmpresa,
      nombre: nombreEmpresa,
      idAdmin: authUser.uid,
      creadaEn: _now(),
    );

    final userProfile = UserModel(
      uid: authUser.uid,
      idEmpresa: idEmpresa,
      email: authUser.email ?? '',
      nombre: nombre,
      rol: 'ADMIN',
    );

    // Transacción atómica: ambos documentos se crean juntos
    final batch = _firestore.batch();
    batch.set(_firestore.collection('empresas').doc(idEmpresa), company.toMap());
    batch.set(_firestore.collection('usuarios').doc(authUser.uid), userProfile.toMap());
    await batch.commit();
  }

  // ─────────────────────────────────────────────
  // FLUJO CHOFER — Registro con código de invitación
  // ─────────────────────────────────────────────

  /// Valida el código de invitación (normalizado con `.trim().toUpperCase()`).
  /// Compatible con códigos nuevos (`BIT-XXXX-XXXX-XXXX`) y códigos legacy mientras no venzan.
  /// Retorna `null` si no existe, ya fue usado, fue revocado o expiró.
  Future<InvitationModel?> validateInvitationCode(String code) async {
    final normalizedCode = code.trim().toUpperCase();
    if (normalizedCode.isEmpty) return null;

    final snapshot = await _firestore
        .collection('invitaciones')
        .where('codigo', isEqualTo: normalizedCode)
        .where('usada', isEqualTo: false)
        .limit(1)
        .get();

    if (snapshot.docs.isEmpty) return null;

    final doc = snapshot.docs.first;
    final invitation = InvitationModel.fromMap(doc.data(), doc.id);
    if (!invitation.isValidForRedemption(_now())) {
      return null;
    }
    return invitation;
  }

  /// Obtiene el nombre comercial amigable de la empresa si está accesible (sin exponer `idEmpresa`).
  Future<String?> getCompanyDisplayName(String idEmpresa) async {
    if (idEmpresa.trim().isEmpty) return null;
    try {
      final snap = await _firestore.collection('empresas').doc(idEmpresa).get();
      final name = (snap.data()?['nombre'] as String? ?? '').trim();
      return name.isNotEmpty ? name : null;
    } catch (_) {
      return null;
    }
  }

  /// Crea el perfil del chofer y marca el código de invitación como usado de forma
  /// atómica mediante `runTransaction` (`SEC-016`, cierra condición TOCTOU).
  Future<void> createChoferProfile({
    required User authUser,
    required String nombre,
    required InvitationModel invitation,
  }) async {
    await redeemInvitationTransaction(
      uid: authUser.uid,
      email: authUser.email ?? '',
      nombre: nombre,
      invitationId: invitation.id,
    );
  }

  /// Ejecuta el canje atómico en transacción Firestore validando `!usada`, `!revocada` y vigencia.
  Future<void> redeemInvitationTransaction({
    required String uid,
    required String email,
    required String nombre,
    required String invitationId,
  }) async {
    final invRef = _firestore.collection('invitaciones').doc(invitationId);
    final userRef = _firestore.collection('usuarios').doc(uid);

    await _firestore.runTransaction((tx) async {
      final invSnap = await tx.get(invRef);
      if (!invSnap.exists || invSnap.data() == null) {
        throw StateError('El código de invitación no existe o ya no está disponible.');
      }

      final liveInv = InvitationModel.fromMap(invSnap.data()!, invSnap.id);
      if (!liveInv.isValidForRedemption(_now())) {
        throw StateError(
          'El código de invitación ya fue utilizado, fue revocado o expiró.',
        );
      }
      if (liveInv.idEmpresa.trim().isEmpty) {
        throw StateError('La invitación no tiene una empresa válida asociada.');
      }

      final userProfile = UserModel(
        uid: uid,
        idEmpresa: liveInv.idEmpresa,
        email: email,
        nombre: nombre,
        rol: 'CHOFER',
      );

      tx.set(userRef, userProfile.toMap());
      tx.update(invRef, {
        'usada': true,
        'usadaPor': uid,
        'usadaEn': _now().toIso8601String(),
      });
    });
  }

  // ─────────────────────────────────────────────
  // GESTIÓN DE CÓDIGOS DE INVITACIÓN (Admin)
  // ─────────────────────────────────────────────

  /// Genera un código seguro de 60 bits (`BIT-XXXX-XXXX-XXXX`) con TTL de 48 horas.
  Future<String> generateInvitationCode(String idEmpresa) async {
    if (idEmpresa.trim().isEmpty) {
      throw StateError('No se puede generar una invitación sin empresa asociada.');
    }

    final now = _now();
    final code = generateSecureInvitationCode();

    final invitation = InvitationModel(
      id: _firestore.collection('invitaciones').doc().id,
      codigo: code,
      idEmpresa: idEmpresa,
      usada: false,
      revocada: false,
      creadaEn: now,
      expiresAt: now.add(InvitationModel.defaultTtl),
    );

    await _firestore
        .collection('invitaciones')
        .doc(invitation.id)
        .set(invitation.toMap());

    return code;
  }

  /// Escucha las invitaciones recientes de la empresa usando el índice
  /// `invitaciones: idEmpresa ASC, creadaEn DESC`.
  Stream<List<InvitationModel>> watchInvitationCodes(
    String idEmpresa, {
    int limit = 30,
  }) {
    if (idEmpresa.trim().isEmpty) {
      return Stream.value(const <InvitationModel>[]);
    }
    return _firestore
        .collection('invitaciones')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .orderBy('creadaEn', descending: true)
        .limit(limit)
        .snapshots()
        .map(
          (snap) => snap.docs
              .map((doc) => InvitationModel.fromMap(doc.data(), doc.id))
              .toList(),
        );
  }

  /// Revoca una invitación pendiente marcándola como usada y revocada.
  Future<void> revokeInvitationCode(String invitationId) async {
    if (invitationId.trim().isEmpty) return;
    await _firestore.collection('invitaciones').doc(invitationId).update({
      'usada': true,
      'revocada': true,
      'revocadaEn': _now().toIso8601String(),
    });
  }

  // ─────────────────────────────────────────────
  // HELPERS PRIVADOS
  // ─────────────────────────────────────────────

  /// Convierte "Transportes Inostroza SpA" → "transportes_inostroza_spa_3f2a"
  String _generateEmpresaId(String nombreEmpresa) {
    final slug = nombreEmpresa
        .toLowerCase()
        .replaceAll(RegExp(r'[áàä]'), 'a')
        .replaceAll(RegExp(r'[éèë]'), 'e')
        .replaceAll(RegExp(r'[íìï]'), 'i')
        .replaceAll(RegExp(r'[óòö]'), 'o')
        .replaceAll(RegExp(r'[úùü]'), 'u')
        .replaceAll(RegExp(r'ñ'), 'n')
        .replaceAll(RegExp(r'[^a-z0-9]'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');

    final suffix = _randomHex(4);
    return '${slug}_$suffix';
  }

  String _randomHex(int length) {
    const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    final rng = Random.secure();
    return List.generate(length, (_) => chars[rng.nextInt(chars.length)]).join();
  }
}
