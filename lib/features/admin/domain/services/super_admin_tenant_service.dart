import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:uuid/uuid.dart';

import '../../../../core/utils/rut_validator.dart';
import '../../../../core/utils/security_utils.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../auth/domain/models/company_model.dart';
import '../../../auth/domain/models/invitation_model.dart';
import '../models/company_config_model.dart';
import 'fleet_quota_service.dart';

/// Resultado inmutable del aprovisionamiento comercial de un tenant por `SUPER_ADMIN`.
class ProvisionTenantResult {
  final String idEmpresa;
  final String adminInvitationCode;
  final DateTime invitationExpiresAt;
  final int maxCamiones;
  final int maxSemirremolques;
  final int maxChoferes;
  final int maxAdmins;
  final String estadoSuscripcion;
  final DateTime? suscripcionVenceEn;

  const ProvisionTenantResult({
    required this.idEmpresa,
    required this.adminInvitationCode,
    required this.invitationExpiresAt,
    required this.maxCamiones,
    required this.maxSemirremolques,
    required this.maxChoferes,
    required this.maxAdmins,
    required this.estadoSuscripcion,
    this.suscripcionVenceEn,
  });
}

/// Servicio puro y desacoplado de la UI (Principio 8 API-First) para la gobernanza
/// comercial SaaS exclusiva de `SUPER_ADMIN` (Opción 1 — Puerta Cerrada, Bloque 3C).
///
/// Centraliza el aprovisionamiento de empresas, emisión de invitaciones `ADMIN`
/// de un solo uso, ajuste de cupos, control de suscripción y liberación manual
/// de cupos mensuales bloqueados por venta/siniestro, listo para conectarse
/// posteriormente al panel `/super-admin` o vía agentes MCP.
class SuperAdminTenantService {
  final FirebaseFirestore _db;
  final DateTime Function() _now;
  final Random _random;

  SuperAdminTenantService({
    FirebaseFirestore? db,
    DateTime Function()? now,
    Random? random,
  })  : _db = db ?? FirebaseFirestore.instance,
        _now = now ?? DateTime.now,
        _random = random ?? Random.secure();

  static const String _inviteAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

  String _generateCode() {
    String block() => List.generate(
          4,
          (_) => _inviteAlphabet[_random.nextInt(_inviteAlphabet.length)],
        ).join();
    return 'BIT-${block()}-${block()}-${block()}';
  }

  static String buildSlugFromCompanyName(String nombreEmpresa, {DateTime? now}) {
    final base = nombreEmpresa
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    final prefix = base.length > 24 ? base.substring(0, 24) : (base.isEmpty ? 'empresa' : base);
    final suffix = ((now ?? DateTime.now()).millisecondsSinceEpoch % 10000)
        .toString()
        .padLeft(4, '0');
    return '${prefix}_$suffix';
  }

  /// Crea atómicamente una empresa (Puerta Cerrada), su configuración base
  /// (`configuraciones_empresa/{idEmpresa}`) y una invitación `ADMIN` de 1 uso.
  Future<ProvisionTenantResult> provisionTenantWithAdminInvitation({
    required String superAdminUid,
    required String nombreEmpresa,
    required int maxCamiones,
    String? customEmpresaId,
    String? rutEmpresa,
    String? nombreFantasia,
    String? giro,
    String? direccion,
    String? tipoOperacion,
    int? maxSemirremolques,
    int? maxChoferes,
    int? maxAdmins,
    String estadoSuscripcion = CompanyModel.suscripcionActiva,
    DateTime? suscripcionVenceEn,
    Duration invitationTtl = InvitationModel.defaultTtl,
    double? porcentajeRecuperacionIepd,
  }) async {
    final cleanSuperUid = superAdminUid.trim();
    if (cleanSuperUid.isEmpty) {
      throw ArgumentError('superAdminUid es obligatorio.');
    }
    final cleanNombre = SecurityUtils.sanitizeText(nombreEmpresa.trim());
    if (cleanNombre.length < 3) {
      throw ArgumentError('El nombre de la empresa debe tener al menos 3 caracteres.');
    }
    if (maxCamiones < 1) {
      throw ArgumentError('maxCamiones debe ser al menos 1.');
    }

    final normalizedState = estadoSuscripcion.trim().toLowerCase();
    if (!CompanyModel.estadosSuscripcionValidos.contains(normalizedState)) {
      throw ArgumentError(
        'estadoSuscripcion inválido ("$estadoSuscripcion"). Usa activa, pendiente o suspendida.',
      );
    }

    String? formattedRut;
    final rawRut = (rutEmpresa ?? '').trim();
    if (rawRut.isNotEmpty) {
      final rutErr = RutValidator.validateField(rawRut, required: false);
      if (rutErr != null) {
        throw ArgumentError(rutErr);
      }
      formattedRut = RutValidator.format(rawRut);
    }

    final now = _now();
    final idEmpresa = (customEmpresaId != null && customEmpresaId.trim().isNotEmpty)
        ? customEmpresaId.trim()
        : buildSlugFromCompanyName(cleanNombre, now: now);

    final effMaxSemirremolques = FleetQuotaService.resolveEffectiveMaxSemirremolques(
      maxCamiones: maxCamiones,
      maxSemirremolquesOverride: maxSemirremolques,
    )!;
    final effMaxChoferes = FleetQuotaService.resolveEffectiveMaxChoferes(
      maxCamiones: maxCamiones,
      maxChoferesOverride: maxChoferes,
    )!;
    final effMaxAdmins = FleetQuotaService.resolveEffectiveMaxAdmins(
      maxAdminsOverride: maxAdmins,
    );

    final code = _generateCode();
    final expiresAt = now.add(invitationTtl);

    final empRef = _db.collection('empresas').doc(idEmpresa);
    final cfgRef = _db.collection('configuraciones_empresa').doc(idEmpresa);
    final invRef = _db.collection('invitaciones').doc(code);
    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    final company = CompanyModel(
      id: idEmpresa,
      nombre: cleanNombre,
      idAdmin: '',
      creadaEn: now,
      rut: formattedRut,
      nombreFantasia: nombreFantasia != null && nombreFantasia.trim().isNotEmpty
          ? SecurityUtils.sanitizeText(nombreFantasia.trim())
          : null,
      giro: giro != null && giro.trim().isNotEmpty ? SecurityUtils.sanitizeText(giro.trim()) : null,
      direccion: direccion != null && direccion.trim().isNotEmpty
          ? SecurityUtils.sanitizeText(direccion.trim())
          : null,
      tipoOperacion: tipoOperacion != null && tipoOperacion.trim().isNotEmpty
          ? SecurityUtils.sanitizeText(tipoOperacion.trim())
          : null,
      activo: true,
      maxCamiones: maxCamiones,
      camionesActivosCount: 0,
      maxSemirremolques: effMaxSemirremolques,
      semirremolquesActivosCount: 0,
      maxChoferes: effMaxChoferes,
      choferesActivosCount: 0,
      maxAdmins: effMaxAdmins,
      adminsActivosCount: 0,
      estadoSuscripcion: normalizedState,
      suscripcionVenceEn: suscripcionVenceEn,
    );

    final config = CompanyConfigModel.initialDefaults(
      idEmpresa: idEmpresa,
      emisorRazonSocial: cleanNombre,
      emisorRut: formattedRut ?? '',
      porcentajeRecuperacionIepd: porcentajeRecuperacionIepd,
    );

    final invitation = InvitationModel(
      id: code,
      codigo: code,
      idEmpresa: idEmpresa,
      rol: InvitationModel.rolAdmin,
      usada: false,
      revocada: false,
      creadaEn: now,
      expiresAt: expiresAt,
      usadaPor: null,
    );

    await _db.runTransaction<void>((tx) async {
      final empSnap = await tx.get(empRef);
      if (empSnap.exists) {
        throw StateError('Ya existe una empresa registrada con ID "$idEmpresa".');
      }
      final invSnap = await tx.get(invRef);
      if (invSnap.exists) {
        throw StateError('Colisión al generar código de invitación "$code". Reintenta.');
      }

      tx.set(empRef, {
        ...company.toMap(),
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      tx.set(cfgRef, {
        ...config.toMap(),
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      tx.set(invRef, {
        ...invitation.toMap(),
        'creadoPor': cleanSuperUid,
        'createdAt': FieldValue.serverTimestamp(),
      });
      tx.set(auditRef, {
        'id': auditId,
        'idEmpresa': idEmpresa,
        'adminUid': cleanSuperUid,
        'adminNombre': 'SUPER_ADMIN',
        'accion': 'PROVISION_TENANT_SAAS',
        'coleccion': 'empresas',
        'documentoId': idEmpresa,
        'detalles': {
          'nombre': cleanNombre,
          'maxCamiones': maxCamiones,
          'maxSemirremolques': effMaxSemirremolques,
          'maxChoferes': effMaxChoferes,
          'maxAdmins': effMaxAdmins,
          'estadoSuscripcion': normalizedState,
          'adminInvitationCode': code,
        },
        'fecha': FieldValue.serverTimestamp(),
      });
    });

    return ProvisionTenantResult(
      idEmpresa: idEmpresa,
      adminInvitationCode: code,
      invitationExpiresAt: expiresAt,
      maxCamiones: maxCamiones,
      maxSemirremolques: effMaxSemirremolques,
      maxChoferes: effMaxChoferes,
      maxAdmins: effMaxAdmins,
      estadoSuscripcion: normalizedState,
      suscripcionVenceEn: suscripcionVenceEn,
    );
  }

  /// Emite una invitación `ADMIN` de 1 uso para un tenant ya existente,
  /// respetando el tope `maxAdmins` (default 2).
  Future<InvitationModel> generateAdminInvitation({
    required String superAdminUid,
    required String idEmpresa,
    Duration ttl = InvitationModel.defaultTtl,
  }) async {
    final cleanSuperUid = superAdminUid.trim();
    final cleanEmpresa = idEmpresa.trim();
    if (cleanSuperUid.isEmpty || cleanEmpresa.isEmpty) {
      throw ArgumentError('superAdminUid e idEmpresa son obligatorios.');
    }

    final empRef = _db.collection('empresas').doc(cleanEmpresa);
    final empSnap = await empRef.get();
    if (!empSnap.exists || empSnap.data() == null) {
      throw StateError('La empresa "$cleanEmpresa" no existe.');
    }
    final company = CompanyModel.fromMap(empSnap.data()!, empSnap.id);

    // Validar tope maxAdmins (activos + invitaciones ADMIN vigentes)
    final now = _now();
    final usersSnap = await _db
        .collection('usuarios')
        .where('idEmpresa', isEqualTo: cleanEmpresa)
        .where('rol', isEqualTo: InvitationModel.rolAdmin)
        .get();
    final activeAdmins = usersSnap.docs.where((d) {
      final data = d.data();
      final activo = data['activo'] is bool ? data['activo'] as bool : true;
      final estado = (data['estadoLaboral'] ?? 'activo').toString().trim().toLowerCase();
      return activo && estado != 'desvinculado';
    }).length;

    final invSnap = await _db
        .collection('invitaciones')
        .where('idEmpresa', isEqualTo: cleanEmpresa)
        .where('usada', isEqualTo: false)
        .get();
    final pendingAdminInvites = invSnap.docs
        .map((d) => InvitationModel.fromMap(d.data(), d.id))
        .where((inv) => inv.isAdminInvitation && inv.isValidForRedemption(now))
        .length;

    FleetQuotaService.assertAdminTransitionAllowed(
      idEmpresa: cleanEmpresa,
      maxAdmins: company.effectiveMaxAdmins,
      currentCount: activeAdmins + pendingAdminInvites,
      requestedDelta: 1,
    );

    final code = _generateCode();
    final expiresAt = now.add(ttl);
    final invitation = InvitationModel(
      id: code,
      codigo: code,
      idEmpresa: cleanEmpresa,
      rol: InvitationModel.rolAdmin,
      usada: false,
      revocada: false,
      creadaEn: now,
      expiresAt: expiresAt,
      usadaPor: null,
    );

    await _db.collection('invitaciones').doc(code).set({
      ...invitation.toMap(),
      'creadoPor': cleanSuperUid,
      'createdAt': FieldValue.serverTimestamp(),
    });

    return invitation;
  }

  /// Ajusta los cupos contratados (`maxCamiones`, `maxSemirremolques`, `maxChoferes`, `maxAdmins`)
  /// de un tenant existente con trazabilidad en `auditoria`.
  Future<void> updateTenantQuotas({
    required String superAdminUid,
    required String idEmpresa,
    int? maxCamiones,
    int? maxSemirremolques,
    int? maxChoferes,
    int? maxAdmins,
    String? motivo,
  }) async {
    final cleanSuperUid = superAdminUid.trim();
    final cleanEmpresa = idEmpresa.trim();
    if (cleanSuperUid.isEmpty || cleanEmpresa.isEmpty) {
      throw ArgumentError('superAdminUid e idEmpresa son obligatorios.');
    }
    if (maxCamiones != null && maxCamiones < 1) {
      throw ArgumentError('maxCamiones debe ser >= 1.');
    }
    if (maxSemirremolques != null && maxSemirremolques < 0) {
      throw ArgumentError('maxSemirremolques debe ser >= 0.');
    }
    if (maxChoferes != null && maxChoferes < 0) {
      throw ArgumentError('maxChoferes debe ser >= 0.');
    }
    if (maxAdmins != null && maxAdmins < 1) {
      throw ArgumentError('maxAdmins debe ser >= 1.');
    }

    final empRef = _db.collection('empresas').doc(cleanEmpresa);
    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    await _db.runTransaction<void>((tx) async {
      final empSnap = await tx.get(empRef);
      if (!empSnap.exists || empSnap.data() == null) {
        throw StateError('La empresa "$cleanEmpresa" no existe.');
      }

      final patch = <String, dynamic>{
        'updatedAt': FieldValue.serverTimestamp(),
      };
      if (maxCamiones != null) patch['maxCamiones'] = maxCamiones;
      if (maxSemirremolques != null) patch['maxSemirremolques'] = maxSemirremolques;
      if (maxChoferes != null) patch['maxChoferes'] = maxChoferes;
      if (maxAdmins != null) patch['maxAdmins'] = maxAdmins;

      tx.update(empRef, patch);
      tx.set(auditRef, {
        'id': auditId,
        'idEmpresa': cleanEmpresa,
        'adminUid': cleanSuperUid,
        'adminNombre': 'SUPER_ADMIN',
        'accion': 'AJUSTE_CUPOS_TENANT',
        'coleccion': 'empresas',
        'documentoId': cleanEmpresa,
        'detalles': {
          'maxCamiones': ?maxCamiones,
          'maxSemirremolques': ?maxSemirremolques,
          'maxChoferes': ?maxChoferes,
          'maxAdmins': ?maxAdmins,
          if (motivo != null && motivo.trim().isNotEmpty) 'motivo': motivo.trim(),
        },
        'fecha': FieldValue.serverTimestamp(),
      });
    });
  }

  /// Actualiza el estado comercial de suscripción (`activa` | `pendiente` | `suspendida`)
  /// y/o la fecha de vencimiento `suscripcionVenceEn` (`Timestamp?`).
  Future<void> updateTenantSubscription({
    required String superAdminUid,
    required String idEmpresa,
    String? estadoSuscripcion,
    DateTime? suscripcionVenceEn,
    bool clearSuscripcionVenceEn = false,
    String? motivo,
  }) async {
    final cleanSuperUid = superAdminUid.trim();
    final cleanEmpresa = idEmpresa.trim();
    if (cleanSuperUid.isEmpty || cleanEmpresa.isEmpty) {
      throw ArgumentError('superAdminUid e idEmpresa son obligatorios.');
    }

    String? normalizedState;
    if (estadoSuscripcion != null) {
      normalizedState = estadoSuscripcion.trim().toLowerCase();
      if (!CompanyModel.estadosSuscripcionValidos.contains(normalizedState)) {
        throw ArgumentError(
          'estadoSuscripcion inválido ("$estadoSuscripcion"). Usa activa, pendiente o suspendida.',
        );
      }
    }

    final empRef = _db.collection('empresas').doc(cleanEmpresa);
    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    await _db.runTransaction<void>((tx) async {
      final empSnap = await tx.get(empRef);
      if (!empSnap.exists || empSnap.data() == null) {
        throw StateError('La empresa "$cleanEmpresa" no existe.');
      }

      final patch = <String, dynamic>{
        'updatedAt': FieldValue.serverTimestamp(),
      };
      if (normalizedState != null) {
        patch['estadoSuscripcion'] = normalizedState;
      }
      if (clearSuscripcionVenceEn) {
        patch['suscripcionVenceEn'] = null;
      } else if (suscripcionVenceEn != null) {
        patch['suscripcionVenceEn'] = Timestamp.fromDate(suscripcionVenceEn);
      }

      tx.update(empRef, patch);
      tx.set(auditRef, {
        'id': auditId,
        'idEmpresa': cleanEmpresa,
        'adminUid': cleanSuperUid,
        'adminNombre': 'SUPER_ADMIN',
        'accion': 'ACTUALIZAR_SUSCRIPCION_TENANT',
        'coleccion': 'empresas',
        'documentoId': cleanEmpresa,
        'detalles': {
          'estadoSuscripcion': ?normalizedState,
          if (clearSuscripcionVenceEn) 'suscripcionVenceEn': null,
          if (!clearSuscripcionVenceEn && suscripcionVenceEn != null)
            'suscripcionVenceEn': suscripcionVenceEn.toIso8601String(),
          if (motivo != null && motivo.trim().isNotEmpty) 'motivo': motivo.trim(),
        },
        'fecha': FieldValue.serverTimestamp(),
      });
    });
  }

  /// Libera manualmente el sello mensual de cupo (`cupoBloqueadoHasta`) de un vehículo
  /// motorizado (ej. venta o siniestro total) y decrementa `camionesActivosCount` de forma atómica.
  Future<void> forceReleaseMonthlyQuotaLock({
    required String superAdminUid,
    required String idEmpresa,
    required String vehicleId,
    required String motivo,
  }) async {
    final cleanSuperUid = superAdminUid.trim();
    final cleanEmpresa = idEmpresa.trim();
    final cleanVehId = vehicleId.trim();
    final cleanMotivo = SecurityUtils.sanitizeText(motivo.trim());
    if (cleanSuperUid.isEmpty || cleanEmpresa.isEmpty || cleanVehId.isEmpty) {
      throw ArgumentError('superAdminUid, idEmpresa y vehicleId son obligatorios.');
    }
    if (cleanMotivo.length < 5) {
      throw ArgumentError('Debe especificar un motivo auditable (ej. venta o siniestro total).');
    }

    final empRef = _db.collection('empresas').doc(cleanEmpresa);
    final vehRef = _db.collection('vehiculos').doc(cleanVehId);
    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    await _db.runTransaction<void>((tx) async {
      final empSnap = await tx.get(empRef);
      final vehSnap = await tx.get(vehRef);
      if (!empSnap.exists || empSnap.data() == null) {
        throw StateError('La empresa "$cleanEmpresa" no existe.');
      }
      if (!vehSnap.exists || vehSnap.data() == null) {
        throw StateError('El vehículo "$cleanVehId" no existe.');
      }

      final vehData = vehSnap.data()!;
      if ((vehData['idEmpresa'] ?? '').toString().trim() != cleanEmpresa) {
        throw StateError('El vehículo "$cleanVehId" no pertenece a la empresa "$cleanEmpresa".');
      }
      if (FleetQuotaService.isSemirremolqueTipo(vehData['tipoUnidad'])) {
        throw StateError('El bloqueo mensual de cupo solo aplica a vehículos motorizados.');
      }

      final now = _now();
      final wasCounted = FleetQuotaService.mapCountsTowardMotorizedQuota(
        vehData,
        now: now,
        includeMonthlyLock: true,
      );
      final currentCount = (empSnap.data()!['camionesActivosCount'] as num?)?.toInt() ?? 0;
      final nextCount = wasCounted ? (currentCount > 0 ? currentCount - 1 : 0) : currentCount;
      final previousLock = TmsBackbone.parseNullableDate(vehData['cupoBloqueadoHasta']);

      tx.update(vehRef, {
        'estadoOperativo': 'fuera_servicio',
        'estadoCicloVida': 'BAJA',
        'cupoBloqueadoHasta': null,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      tx.update(empRef, {
        'camionesActivosCount': nextCount,
        'quotaReleaseVehicleId': cleanVehId,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      tx.set(auditRef, {
        'id': auditId,
        'idEmpresa': cleanEmpresa,
        'adminUid': cleanSuperUid,
        'adminNombre': 'SUPER_ADMIN',
        'accion': 'LIBERACION_MANUAL_CUPO_MENSUAL',
        'coleccion': 'vehiculos',
        'documentoId': cleanVehId,
        'detalles': {
          'patente': (vehData['patente'] ?? '').toString(),
          'motivo': cleanMotivo,
          'wasCounted': wasCounted,
          'camionesActivosCountBefore': currentCount,
          'camionesActivosCountAfter': nextCount,
          if (previousLock != null) 'previousCupoBloqueadoHasta': previousLock.toIso8601String(),
        },
        'fecha': FieldValue.serverTimestamp(),
      });
    });
  }
}

