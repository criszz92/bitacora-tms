import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../../../../core/utils/rut_validator.dart';
import '../../../../core/utils/security_utils.dart';
import '../../../admin/domain/models/company_config_model.dart';
import '../../../admin/domain/services/fleet_quota_service.dart';
import '../../domain/models/user_model.dart';
import '../../domain/models/company_model.dart';
import '../../domain/models/invitation_model.dart';

/// Alfabeto seguro de 32 símbolos no ambiguos (sin 0/O/1/I).
/// 12 caracteres aleatorios con `Random.secure()` = `12 * log2(32)` = 60 bits de entropía.
const String kSecureInvitationAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

/// Normaliza un código de invitación a mayúsculas sin espacios (`B09B`).
/// Se utiliza directamente como `docId` en `invitaciones/{codigo}` y en `usuarios/{uid}.invitationId`.
String normalizeInvitationCode(String raw) {
  return raw.trim().toUpperCase().replaceAll(RegExp(r'\s+'), '');
}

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
  // FLUJO ADMIN — Bootstrap Atómico Multi-Tenant (B09B / ARQ-018)
  // ─────────────────────────────────────────────

  /// Crea el perfil de un administrador nuevo junto con `empresas/{empresaId}` y
  /// `configuraciones_empresa/{empresaId}` en un único `WriteBatch` atómico.
  /// Retorna el `idEmpresa` generado.
  Future<String> createAdminProfile({
    required User authUser,
    required String nombre,
    required String nombreEmpresa,
    String? rutEmpresa,
    String? giro,
    String? direccion,
    String? tipoOperacion,
  }) {
    return createAdminProfileForUid(
      uid: authUser.uid,
      email: authUser.email ?? '',
      nombre: nombre,
      nombreEmpresa: nombreEmpresa,
      rutEmpresa: rutEmpresa,
      giro: giro,
      direccion: direccion,
      tipoOperacion: tipoOperacion,
    );
  }

  /// Implementación testeable del bootstrap atómico de Empresa B (`B09B` / `ARQ-018`).
  ///
  /// En un único `WriteBatch` crea simultáneamente:
  /// 1. `empresas/{idEmpresa}` (con nombre, RUT normalizado, `activo: true`, `createdAt: serverTimestamp()`)
  /// 2. `usuarios/{uid}` (`rol: 'ADMIN'`, `idEmpresa`, `activo: true`, `estadoLaboral: 'activo'`, sin `isSuperAdmin`)
  /// 3. `configuraciones_empresa/{idEmpresa}` con [CompanyConfigModel.initialDefaults]
  Future<String> createAdminProfileForUid({
    required String uid,
    required String email,
    required String nombre,
    required String nombreEmpresa,
    String? rutEmpresa,
    String? giro,
    String? direccion,
    String? tipoOperacion,
  }) async {
    final cleanUid = uid.trim();
    final cleanEmail = SecurityUtils.sanitizeText(email.trim());
    final cleanNombre = SecurityUtils.sanitizeText(nombre.trim());
    final cleanEmpresa = SecurityUtils.sanitizeText(nombreEmpresa.trim());
    final cleanGiro = giro != null ? SecurityUtils.sanitizeText(giro.trim()) : null;
    final cleanDireccion = direccion != null ? SecurityUtils.sanitizeText(direccion.trim()) : null;
    final cleanTipoOp = tipoOperacion != null ? SecurityUtils.sanitizeText(tipoOperacion.trim()) : null;

    if (cleanUid.isEmpty) {
      throw ArgumentError('UID de administrador inválido.');
    }
    if (cleanNombre.length < 2) {
      throw ArgumentError('Ingresa tu nombre completo (mínimo 2 caracteres).');
    }
    if (cleanEmpresa.length < 2) {
      throw ArgumentError('Ingresa el nombre o razón social de tu empresa.');
    }

    String? formattedRut;
    final rawRut = (rutEmpresa ?? '').trim();
    if (rawRut.isNotEmpty) {
      final rutError = RutValidator.validateField(rawRut, required: true);
      if (rutError != null) {
        throw ArgumentError(rutError);
      }
      formattedRut = RutValidator.format(rawRut);
    }

    final idEmpresa = _generateEmpresaId(cleanEmpresa);
    final now = _now();

    final company = CompanyModel(
      id: idEmpresa,
      nombre: cleanEmpresa,
      idAdmin: cleanUid,
      creadaEn: now,
      rut: formattedRut,
      giro: (cleanGiro != null && cleanGiro.isNotEmpty) ? cleanGiro : null,
      direccion: (cleanDireccion != null && cleanDireccion.isNotEmpty) ? cleanDireccion : null,
      tipoOperacion: (cleanTipoOp != null && cleanTipoOp.isNotEmpty) ? cleanTipoOp : null,
      activo: true,
    );

    final userProfile = UserModel(
      uid: cleanUid,
      idEmpresa: idEmpresa,
      email: cleanEmail,
      nombre: cleanNombre,
      rol: 'ADMIN',
      activo: true,
      estadoLaboral: 'activo',
      isSuperAdminFlag: false,
    );

    final initialConfig = CompanyConfigModel.initialDefaults(
      idEmpresa: idEmpresa,
      emisorRazonSocial: cleanEmpresa,
      emisorRut: formattedRut ?? '',
      emisorGiro: (cleanGiro != null && cleanGiro.isNotEmpty) ? cleanGiro : '',
      emisorDireccion: (cleanDireccion != null && cleanDireccion.isNotEmpty) ? cleanDireccion : '',
      emisorEmail: cleanEmail,
      extraMetadata: {
        if (cleanTipoOp != null && cleanTipoOp.isNotEmpty) 'tipoOperacion': cleanTipoOp,
      },
    );

    final companyPayload = company.toMap();
    companyPayload['createdAt'] = FieldValue.serverTimestamp();

    final userPayload = userProfile.toMap();
    // Defensa explícita SEC-001: jamás escribir isSuperAdmin desde el cliente
    userPayload.remove('isSuperAdmin');
    userPayload['createdAt'] = FieldValue.serverTimestamp();

    final configPayload = initialConfig.toMap();
    configPayload['createdAt'] = FieldValue.serverTimestamp();

    // Lote único atómico: empresa + usuario ADMIN + configuración inicial de tenant
    final batch = _firestore.batch();
    batch.set(_firestore.collection('empresas').doc(idEmpresa), companyPayload);
    batch.set(_firestore.collection('usuarios').doc(cleanUid), userPayload);
    batch.set(_firestore.collection('configuraciones_empresa').doc(idEmpresa), configPayload);
    await batch.commit();

    return idEmpresa;
  }

  // ─────────────────────────────────────────────
  // FLUJO CHOFER — Registro con código de invitación (B02B cerrado en B09B)
  // ─────────────────────────────────────────────

  /// Valida el código de invitación mediante lectura puntual `invitaciones/{codigoNormalizado}` (`allow get`,
  /// sin `allow list` público — cierra brecha menor de `B02B`).
  /// Retorna `null` si no existe, ya fue usado, fue revocado, expiró o es denegado por reglas.
  Future<InvitationModel?> validateInvitationCode(String code) async {
    final normalizedCode = normalizeInvitationCode(code);
    if (normalizedCode.isEmpty || normalizedCode.contains('/')) return null;

    try {
      final doc = await _firestore.collection('invitaciones').doc(normalizedCode).get();
      if (!doc.exists || doc.data() == null) return null;

      final invitation = InvitationModel.fromMap(doc.data()!, doc.id);
      if (!invitation.isValidForRedemption(_now())) {
        return null;
      }
      return invitation;
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') return null;
      rethrow;
    }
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
  /// atómica mediante `runTransaction` (`SEC-016` / `B09B`, cierra condición TOCTOU y
  /// vincula `invitationId` verificado en `firestore.rules`).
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

  /// Valida suscripción vigente y tope elástico `maxChoferes` (default `(maxCamiones * 2) + 1`)
  /// antes de emitir invitaciones o activar nuevos conductores (Bloques 3B / 3C).
  Future<void> _assertDriverQuotaAvailable({
    required String idEmpresa,
    required bool includePendingInvitations,
    String? excludeInvitationId,
  }) async {
    final empSnap = await _firestore.collection('empresas').doc(idEmpresa).get();
    if (!empSnap.exists || empSnap.data() == null) return;
    final company = CompanyModel.fromMap(empSnap.data()!, empSnap.id);
    FleetQuotaService.assertSubscriptionWritable(company, now: _now());

    final maxChoferes = company.effectiveMaxChoferes;
    if (maxChoferes == null) return;

    final driversSnap = await _firestore
        .collection('usuarios')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .where('rol', isEqualTo: 'CHOFER')
        .get();
    final activeDrivers = driversSnap.docs
        .map((d) => UserModel.fromMap(d.data(), d.id))
        .where((u) => u.isActiveAccount)
        .length;

    int pendingInvites = 0;
    if (includePendingInvitations) {
      final invSnap = await _firestore
          .collection('invitaciones')
          .where('idEmpresa', isEqualTo: idEmpresa)
          .orderBy('creadaEn', descending: true)
          .limit(100)
          .get();
      final now = _now();
      pendingInvites = invSnap.docs
          .where((d) => excludeInvitationId == null || d.id != excludeInvitationId)
          .map((d) => InvitationModel.fromMap(d.data(), d.id))
          .where((inv) => inv.isChoferInvitation && inv.isValidForRedemption(now))
          .length;
    }

    FleetQuotaService.assertDriverTransitionAllowed(
      idEmpresa: idEmpresa,
      maxChoferes: maxChoferes,
      currentCount: activeDrivers + pendingInvites,
      requestedDelta: 1,
      includesPendingInvitations: includePendingInvitations,
    );
  }

  /// Ejecuta el canje atómico en transacción Firestore estricta (TODAS las lecturas `tx.get`
  /// antes de cualquier escritura), soportando invitaciones de 1 uso tanto `CHOFER` como `ADMIN`
  /// emitidas por `SUPER_ADMIN` (Puerta Cerrada — Opción 1, Bloque 3C).
  ///
  /// Guarda `invitationId: codigoNormalizado` en `usuarios/{uid}`, marca `invitaciones/{codigoNormalizado}`
  /// como usada e incrementa atómicamente `choferesActivosCount` o `adminsActivosCount` en `empresas/{idEmpresa}`.
  Future<void> redeemInvitationTransaction({
    required String uid,
    required String email,
    required String nombre,
    required String invitationId,
  }) async {
    final normalizedCode = normalizeInvitationCode(invitationId);
    if (normalizedCode.isEmpty || normalizedCode.contains('/')) {
      throw StateError('El código de invitación no es válido.');
    }
    final cleanUid = uid.trim();
    final cleanNombre = SecurityUtils.sanitizeText(nombre.trim());
    final cleanEmail = SecurityUtils.sanitizeText(email.trim());
    if (cleanUid.isEmpty || cleanNombre.isEmpty) {
      throw ArgumentError('Datos de usuario incompletos para canjear la invitación.');
    }

    final invRef = _firestore.collection('invitaciones').doc(normalizedCode);
    final userRef = _firestore.collection('usuarios').doc(cleanUid);

    // Pre-validación de suscripción y cupo cuando el entorno permite leer la empresa
    try {
      final preInvSnap = await invRef.get();
      if (preInvSnap.exists && preInvSnap.data() != null) {
        final preInv = InvitationModel.fromMap(preInvSnap.data()!, preInvSnap.id);
        final preEmpresa = preInv.idEmpresa.trim();
        if (preEmpresa.isNotEmpty && preInv.isChoferInvitation) {
          await _assertDriverQuotaAvailable(
            idEmpresa: preEmpresa,
            includePendingInvitations: false,
            excludeInvitationId: normalizedCode,
          );
        }
      }
    } on FleetQuotaExceededException {
      rethrow;
    } on SubscriptionReadOnlyException {
      rethrow;
    } catch (_) {
      // Un usuario nuevo sin perfil no puede listar usuarios/empresas; firestore.rules
      // valida suscripción y cupo de forma atómica durante la transacción.
    }

    await _firestore.runTransaction((tx) async {
      // TODAS las lecturas (tx.get) ANTES de cualquier escritura
      final invSnap = await tx.get(invRef);
      final existingUserSnap = await tx.get(userRef);

      if (existingUserSnap.exists) {
        throw StateError('Esta cuenta ya posee un perfil registrado.');
      }
      if (!invSnap.exists || invSnap.data() == null) {
        throw StateError('El código de invitación no existe o ya no está disponible.');
      }

      final liveInv = InvitationModel.fromMap(invSnap.data()!, invSnap.id);
      if (!liveInv.isValidForRedemption(_now())) {
        throw StateError(
          'El código de invitación ya fue utilizado, fue revocado o expiró.',
        );
      }
      final cleanEmpresa = liveInv.idEmpresa.trim();
      if (cleanEmpresa.isEmpty) {
        throw StateError('La invitación no tiene una empresa válida asociada.');
      }

      final targetRol = liveInv.rol;
      final userProfile = UserModel(
        uid: cleanUid,
        idEmpresa: cleanEmpresa,
        email: cleanEmail,
        nombre: cleanNombre,
        rol: targetRol,
        activo: true,
        estadoLaboral: 'activo',
        isSuperAdminFlag: false,
        modoOperacion: UserModel.modoActivoApk,
        authUid: cleanUid,
        invitationId: invSnap.id,
      );

      final userPayload = userProfile.toMap();
      userPayload.remove('isSuperAdmin');

      final empRef = _firestore.collection('empresas').doc(cleanEmpresa);

      // TODAS las escrituras después de las lecturas
      tx.set(userRef, userPayload);
      tx.update(invRef, {
        'usada': true,
        'usadaPor': cleanUid,
        'usadaEn': _now().toIso8601String(),
        'usadaAt': FieldValue.serverTimestamp(),
      });
      tx.update(empRef, {
        if (targetRol == InvitationModel.rolAdmin)
          'adminsActivosCount': FieldValue.increment(1)
        else
          'choferesActivosCount': FieldValue.increment(1),
      });
    });
  }

  // ─────────────────────────────────────────────
  // GESTIÓN DE CÓDIGOS DE INVITACIÓN (Admin)
  // ─────────────────────────────────────────────

  /// Genera un código seguro de 60 bits (`BIT-XXXX-XXXX-XXXX`) con TTL de 48 horas
  /// usando el código normalizado directamente como `docId` en `invitaciones/{codigo}`.
  Future<String> generateInvitationCode(
    String idEmpresa, {
    String? creadoPor,
  }) async {
    final cleanEmpresa = idEmpresa.trim();
    if (cleanEmpresa.isEmpty) {
      throw StateError('No se puede generar una invitación sin empresa asociada.');
    }

    await _assertDriverQuotaAvailable(
      idEmpresa: cleanEmpresa,
      includePendingInvitations: true,
    );

    final now = _now();
    final normalizedCode = normalizeInvitationCode(generateSecureInvitationCode());

    final invitation = InvitationModel(
      id: normalizedCode,
      codigo: normalizedCode,
      idEmpresa: cleanEmpresa,
      usada: false,
      revocada: false,
      creadaEn: now,
      expiresAt: now.add(InvitationModel.defaultTtl),
    );

    final payload = invitation.toMap();
    payload['createdAt'] = FieldValue.serverTimestamp();
    if (creadoPor != null && creadoPor.trim().isNotEmpty) {
      payload['creadoPor'] = creadoPor.trim();
    }

    await _firestore
        .collection('invitaciones')
        .doc(normalizedCode)
        .set(payload);

    return normalizedCode;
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
    final cleanId = invitationId.trim();
    if (cleanId.isEmpty) return;
    await _firestore.collection('invitaciones').doc(cleanId).update({
      'usada': true,
      'revocada': true,
      'revocadaEn': _now().toIso8601String(),
    });
  }

  // ─────────────────────────────────────────────
  // HELPERS PRIVADOS
  // ─────────────────────────────────────────────

  /// Convierte "Transportes Inostroza SpA" → "transportes_inostroza_spa_3F2A"
  String _generateEmpresaId(String nombreEmpresa) {
    var slug = nombreEmpresa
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

    if (slug.isEmpty) {
      slug = 'empresa';
    }
    if (slug.length > 60) {
      slug = slug.substring(0, 60).replaceAll(RegExp(r'_$'), '');
    }

    final suffix = _randomHex(4);
    final candidate = '${slug}_$suffix';
    return candidate.toLowerCase() == 'heirlog' ? 'emp_$candidate' : candidate;
  }

  String _randomHex(int length) {
    const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    final rng = Random.secure();
    return List.generate(length, (_) => chars[rng.nextInt(chars.length)]).join();
  }
}
