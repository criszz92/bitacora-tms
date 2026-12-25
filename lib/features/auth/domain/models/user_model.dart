import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart' show listEquals, mapEquals;

class UserModel {
  final String uid;
  final String idEmpresa; // El núcleo del Multi-tenant (Aislamiento de datos)
  final String email;
  final String nombre;
  final String rol; // 'ADMIN' o 'CHOFER'

  // Perfil Extendido (Conductores)
  final String? rut;
  final List<String>? licencias;
  final double? sueldoBase;
  final String? tipoContrato; // 'Indefinido', 'Plazo Fijo'
  final double? montoViaticoLocal;
  final double? montoViaticoLargo;
  
  // Parámetros Previsionales
  final double? tasaAFP;
  final double? tasaSalud;
  final String? baseImponible; // 'Total' o 'Sueldo Base'
  final bool? empresaAsumeLeyes; // Sueldo Líquido Pactado
  
  // Toggles de configuración de pagos
  final Map<String, bool>? configuracionPagos;
  final String? patenteAsignada;
  final String? fcmToken; // Token de Firebase Cloud Messaging

  // Documentación y Perfil Operativo
  final DateTime? fechaVencimientoLicencia;
  final DateTime? fechaVencimientoCedula;
  final String? fotoPerfilUrl;

  // Estado Laboral y Ausencias Programadas / Vigentes
  final String estadoLaboral; // 'activo' | 'vacaciones' | 'licencia_medica' | 'permiso'
  final DateTime? ausenciaDesde;
  final DateTime? ausenciaHasta;
  final String? motivoAusencia;

  // Esquema Individual de Comisión (3 niveles)
  final String tipoComision; // 'empresa' | 'porcentaje_personalizado' | 'sin_comision'
  final double? porcentajeComisionPersonalizado;

  // Control de acceso y privilegio explícito (`SEC-001`, `SEC-004`)
  final bool activo; // Default true para no bloquear cuentas vigentes sin el campo
  final bool isSuperAdminFlag; // Mapea el campo booleano `isSuperAdmin` en Firestore (solo lectura cliente)

  /// Eje operativo independiente del eje de autorización (`rol`) — Bloque 4F.
  /// `false` por defecto para `ADMIN`/`SUPER_ADMIN`; jamás otorga ni altera privilegios administrativos.
  final bool esConductorActivo;

  // Modalidades automáticas de viáticos (Fase 2 · Bloque 2B · Sección 2.3)
  static const String modalidadViaticoManual = 'MANUAL';
  static const String modalidadViaticoSemanal = 'SEMANAL';
  static const String modalidadViaticoQuincenal = 'QUINCENAL';
  static const String modalidadViaticoMensual = 'MENSUAL';

  static const List<String> modalidadesViaticoValidas = [
    modalidadViaticoManual,
    modalidadViaticoSemanal,
    modalidadViaticoQuincenal,
    modalidadViaticoMensual,
  ];

  static const Map<String, String> modalidadesViaticoLabels = {
    modalidadViaticoManual: 'Manual (Selección por calendario)',
    modalidadViaticoSemanal: 'Automático Semanal (Lun–Dom)',
    modalidadViaticoQuincenal: 'Automático Quincenal (1–15 / 16–Fin)',
    modalidadViaticoMensual: 'Automático Mensual (Mes calendario)',
  };

  /// Régimen activo de viáticos del conductor (`MANUAL` por defecto en docs legacy).
  /// Gobierno exclusivo `ADMIN` / `SUPER_ADMIN` (bloqueado para `CHOFER` en UI y `firestore.rules`).
  final String modalidadViatico;

  /// Nueva modalidad programada para entrar en vigor en el siguiente ciclo sin traslapes.
  final String? modalidadViaticoPendiente;

  /// Fecha de inicio de vigencia de [modalidadViaticoPendiente].
  final DateTime? modalidadVigenteDesde;

  static String normalizeModalidadViatico(dynamic raw) {
    if (raw is String && raw.trim().isNotEmpty) {
      final up = raw.trim().toUpperCase();
      if (modalidadesViaticoValidas.contains(up)) return up;
    }
    return modalidadViaticoManual;
  }

  static String? normalizeOptionalModalidadViatico(dynamic raw) {
    if (raw == null) return null;
    if (raw is String && raw.trim().isNotEmpty) {
      final up = raw.trim().toUpperCase();
      if (modalidadesViaticoValidas.contains(up)) return up;
    }
    return null;
  }

  /// Resuelve la modalidad efectivamente vigente a la fecha [now], promoviendo automáticamente
  /// [modalidadViaticoPendiente] al alcanzar [modalidadVigenteDesde].
  String effectiveModalidadViatico({DateTime? now}) {
    if (modalidadViaticoPendiente != null && modalidadVigenteDesde != null) {
      final ref = now ?? DateTime.now();
      final today = DateTime(ref.year, ref.month, ref.day);
      final effDay = DateTime(
        modalidadVigenteDesde!.year,
        modalidadVigenteDesde!.month,
        modalidadVigenteDesde!.day,
      );
      if (!today.isBefore(effDay)) {
        return modalidadViaticoPendiente!;
      }
    }
    return modalidadViatico;
  }

  /// `true` cuando el conductor opera bajo consolidación automática (`!= 'MANUAL'`),
  /// activando el Doble Candado en APK (`ViaticosRequestScreen`) y `firestore.rules`.
  bool isAutomaticViaticoMode({DateTime? now}) =>
      effectiveModalidadViatico(now: now) != modalidadViaticoManual;

  // Modo Chofer Pasivo 100% Web (`ARQ-008` / `B07A`)
  static const String modoActivoApk = 'activo_apk';
  static const String modoPasivoWeb = 'pasivo_web';

  /// Modo operativo del conductor: `'activo_apk'` (usa la APK en cabina) o `'pasivo_web'` (gestionado 100% desde Web).
  final String modoOperacion;

  /// UID de Firebase Auth vinculado (si existe). `null` para choferes pasivos creados desde Web sin cuenta Auth.
  final String? authUid;

  /// Último timestamp leído por el usuario en el Canal de Flota (`PRF-004`).
  /// Reemplaza el array `readBy` por mensaje para eliminar tormentas de escritura O(N²).
  final DateTime? chatLastReadAt;

  /// Código normalizado de invitación canjeado al registrar un conductor por APK (`B09B` / `B02B`).
  /// Permite validar cruce `get`/`getAfter` contra `invitaciones/{invitationId}` en `firestore.rules`.
  final String? invitationId;

  /// Normaliza `modoOperacion` manteniendo retrocompatibilidad con cuentas legacy sin el campo
  /// y con aliases (`'app_movil'` / `'usaAppMovil: false'`).
  static String normalizeModoOperacion(dynamic raw, {bool? usaAppMovil}) {
    if (raw is String && raw.trim().isNotEmpty) {
      final norm = raw.trim().toLowerCase();
      if (norm == modoPasivoWeb || norm == 'pasivo' || norm == 'solo_web') {
        return modoPasivoWeb;
      }
      if (norm == modoActivoApk || norm == 'app_movil' || norm == 'activo') {
        return modoActivoApk;
      }
    }
    if (usaAppMovil == false) return modoPasivoWeb;
    return modoActivoApk;
  }

  /// Indica si el conductor opera en Modo Pasivo 100% Web (sin necesidad de abrir la APK).
  bool get isChoferPasivo => modoOperacion == modoPasivoWeb;

  /// Alias legible complementario de [isChoferPasivo].
  bool get usaAppMovil => !isChoferPasivo;

  /// Determina si el usuario tiene privilegios de Usuario Maestro / SuperAdmin (`SEC-001`).
  /// Evaluado exclusivamente por rol o bandera explícita del documento (sin email ni idEmpresa).
  bool get isSuperAdmin => rol == 'SUPER_ADMIN' || isSuperAdminFlag == true;

  /// Determina si la cuenta está habilitada para operar (`SEC-004`).
  bool get isActiveAccount =>
      activo && estadoLaboral.trim().toLowerCase() != 'desvinculado';

  /// Eje de autorización estricto (`rol` únicamente — jamás depende de `esConductorActivo`).
  bool get isAdminRole =>
      rol == 'ADMIN' || rol == 'SUPER_ADMIN' || isSuperAdminFlag == true;

  /// Eje operativo unificado (Bloque 4F): cuenta activa que opera como conductor
  /// (`rol == 'CHOFER'` o `ADMIN`/`SUPER_ADMIN` con `esConductorActivo == true`).
  /// Jamás otorga ni modifica privilegios administrativos.
  bool get isOperationalDriver =>
      isActiveAccount && (rol == 'CHOFER' || esConductorActivo == true);

  /// Miembro visible del padrón de conductores (incluye `CHOFER` inactivos para historial/reactivación
  /// y cuentas administrativas con `esConductorActivo == true`).
  bool get isDriverRosterMember =>
      rol == 'CHOFER' || esConductorActivo == true;

  /// Verdadero únicamente para `ADMIN`/`SUPER_ADMIN` habilitado en perfil dual como conductor.
  bool get isDualAdminDriver => isAdminRole && esConductorActivo == true;

  /// Insignia inequívoca de rol y condición operativa para UI (`conductores_view.dart`, Cabina).
  String get operationalRoleBadgeLabel {
    if (isSuperAdmin) {
      return esConductorActivo ? 'SUPER_ADMIN · CONDUCTOR' : 'SUPER_ADMIN';
    }
    if (rol == 'ADMIN') {
      return esConductorActivo ? 'ADMIN · CONDUCTOR' : 'ADMIN';
    }
    return 'CONDUCTOR';
  }

  UserModel({
    required this.uid,
    required this.idEmpresa,
    required this.email,
    required this.nombre,
    required this.rol,
    this.rut,
    this.licencias,
    this.sueldoBase,
    this.tipoContrato,
    this.montoViaticoLocal,
    this.montoViaticoLargo,
    this.tasaAFP,
    this.tasaSalud,
    this.baseImponible,
    this.empresaAsumeLeyes,
    this.configuracionPagos,
    this.patenteAsignada,
    this.fcmToken,
    this.fechaVencimientoLicencia,
    this.fechaVencimientoCedula,
    this.fotoPerfilUrl,
    this.estadoLaboral = 'activo',
    this.ausenciaDesde,
    this.ausenciaHasta,
    this.motivoAusencia,
    this.tipoComision = 'empresa',
    this.porcentajeComisionPersonalizado,
    this.activo = true,
    this.isSuperAdminFlag = false,
    this.esConductorActivo = false,
    String modalidadViatico = modalidadViaticoManual,
    String? modalidadViaticoPendiente,
    this.modalidadVigenteDesde,
    String modoOperacion = modoActivoApk,
    String? authUid,
    this.chatLastReadAt,
    String? invitationId,
  })  : modalidadViatico = normalizeModalidadViatico(modalidadViatico),
        modalidadViaticoPendiente = normalizeOptionalModalidadViatico(modalidadViaticoPendiente),
        modoOperacion = normalizeModoOperacion(modoOperacion),
        authUid = (authUid != null && authUid.trim().isNotEmpty) ? authUid.trim() : null,
        invitationId = (invitationId != null && invitationId.trim().isNotEmpty)
            ? invitationId.trim().toUpperCase()
            : null;

  factory UserModel.fromMap(Map<String, dynamic> map, String documentId) {
    DateTime? parseDate(dynamic val) {
      if (val == null) return null;
      if (val is Timestamp) return val.toDate();
      if (val is String) return DateTime.tryParse(val);
      return null;
    }

    return UserModel(
      uid: documentId,
      idEmpresa: map['idEmpresa'] ?? '',
      email: map['email'] ?? '',
      nombre: map['nombre'] ?? '',
      rol: map['rol'] ?? 'CHOFER',
      rut: map['rut'],
      licencias: map['licencias'] != null ? List<String>.from(map['licencias']) : null,
      sueldoBase: (map['sueldoBase'] as num?)?.toDouble(),
      tipoContrato: map['tipoContrato'],
      montoViaticoLocal: (map['montoViaticoLocal'] as num?)?.toDouble(),
      montoViaticoLargo: (map['montoViaticoLargo'] as num?)?.toDouble(),
      tasaAFP: (map['tasaAFP'] as num?)?.toDouble(),
      tasaSalud: (map['tasaSalud'] as num?)?.toDouble(),
      baseImponible: map['baseImponible'],
      empresaAsumeLeyes: map['empresaAsumeLeyes'],
      configuracionPagos: map['configuracionPagos'] != null 
          ? Map<String, bool>.from(map['configuracionPagos']) 
          : null,
      patenteAsignada: map['patenteAsignada'],
      fcmToken: map['fcmToken'],
      fechaVencimientoLicencia: parseDate(map['fechaVencimientoLicencia']),
      fechaVencimientoCedula: parseDate(map['fechaVencimientoCedula']),
      fotoPerfilUrl: map['fotoPerfilUrl'],
      estadoLaboral: (map['estadoLaboral'] as String?)?.trim().isNotEmpty == true
          ? (map['estadoLaboral'] as String).trim()
          : 'activo',
      ausenciaDesde: parseDate(map['ausenciaDesde']),
      ausenciaHasta: parseDate(map['ausenciaHasta']),
      motivoAusencia: map['motivoAusencia'] as String?,
      tipoComision: (map['tipoComision'] as String?)?.trim().isNotEmpty == true
          ? (map['tipoComision'] as String).trim()
          : 'empresa',
      porcentajeComisionPersonalizado: (map['porcentajeComisionPersonalizado'] as num?)?.toDouble(),
      activo: map['activo'] is bool ? map['activo'] as bool : true,
      isSuperAdminFlag: map['isSuperAdmin'] == true,
      esConductorActivo: map['esConductorActivo'] == true,
      modalidadViatico: normalizeModalidadViatico(map['modalidadViatico']),
      modalidadViaticoPendiente:
          normalizeOptionalModalidadViatico(map['modalidadViaticoPendiente']),
      modalidadVigenteDesde: parseDate(map['modalidadVigenteDesde']),
      modoOperacion: normalizeModoOperacion(
        map['modoOperacion'],
        usaAppMovil: map['usaAppMovil'] is bool ? map['usaAppMovil'] as bool : null,
      ),
      authUid: map['authUid'] is String ? map['authUid'] as String : null,
      chatLastReadAt: parseDate(map['chatLastReadAt']),
      invitationId: map['invitationId'] is String ? map['invitationId'] as String : null,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'idEmpresa': idEmpresa,
      'email': email,
      'nombre': nombre,
      'rol': rol,
      if (rut != null) 'rut': rut,
      if (licencias != null) 'licencias': licencias,
      if (sueldoBase != null) 'sueldoBase': sueldoBase,
      if (tipoContrato != null) 'tipoContrato': tipoContrato,
      if (montoViaticoLocal != null) 'montoViaticoLocal': montoViaticoLocal,
      if (montoViaticoLargo != null) 'montoViaticoLargo': montoViaticoLargo,
      if (tasaAFP != null) 'tasaAFP': tasaAFP,
      if (tasaSalud != null) 'tasaSalud': tasaSalud,
      if (baseImponible != null) 'baseImponible': baseImponible,
      if (empresaAsumeLeyes != null) 'empresaAsumeLeyes': empresaAsumeLeyes,
      if (configuracionPagos != null) 'configuracionPagos': configuracionPagos,
      'patenteAsignada': patenteAsignada,
      if (fcmToken != null) 'fcmToken': fcmToken,
      if (fechaVencimientoLicencia != null)
        'fechaVencimientoLicencia': Timestamp.fromDate(fechaVencimientoLicencia!),
      if (fechaVencimientoCedula != null)
        'fechaVencimientoCedula': Timestamp.fromDate(fechaVencimientoCedula!),
      if (fotoPerfilUrl != null) 'fotoPerfilUrl': fotoPerfilUrl,
      'estadoLaboral': estadoLaboral,
      'ausenciaDesde': ausenciaDesde != null ? Timestamp.fromDate(ausenciaDesde!) : null,
      'ausenciaHasta': ausenciaHasta != null ? Timestamp.fromDate(ausenciaHasta!) : null,
      'motivoAusencia': motivoAusencia,
      'tipoComision': tipoComision,
      'porcentajeComisionPersonalizado':
          tipoComision == 'porcentaje_personalizado' ? porcentajeComisionPersonalizado : null,
      'activo': activo,
      if (esConductorActivo || rol != 'CHOFER') 'esConductorActivo': esConductorActivo,
      if (modalidadViatico != modalidadViaticoManual ||
          modalidadViaticoPendiente != null ||
          modalidadVigenteDesde != null) ...{
        'modalidadViatico': modalidadViatico,
        if (modalidadViaticoPendiente != null)
          'modalidadViaticoPendiente': modalidadViaticoPendiente,
        if (modalidadVigenteDesde != null)
          'modalidadVigenteDesde': Timestamp.fromDate(modalidadVigenteDesde!),
      },
      'modoOperacion': modoOperacion,
      if (authUid != null && authUid!.isNotEmpty) 'authUid': authUid,
      if (chatLastReadAt != null) 'chatLastReadAt': Timestamp.fromDate(chatLastReadAt!),
      if (invitationId != null && invitationId!.isNotEmpty) 'invitationId': invitationId,
    };
  }

  UserModel copyWith({
    String? uid,
    String? idEmpresa,
    String? email,
    String? nombre,
    String? rol,
    String? rut,
    List<String>? licencias,
    double? sueldoBase,
    String? tipoContrato,
    double? montoViaticoLocal,
    double? montoViaticoLargo,
    double? tasaAFP,
    double? tasaSalud,
    String? baseImponible,
    bool? empresaAsumeLeyes,
    Map<String, bool>? configuracionPagos,
    String? patenteAsignada,
    bool clearPatenteAsignada = false,
    String? fcmToken,
    DateTime? fechaVencimientoLicencia,
    DateTime? fechaVencimientoCedula,
    String? fotoPerfilUrl,
    String? estadoLaboral,
    DateTime? ausenciaDesde,
    DateTime? ausenciaHasta,
    String? motivoAusencia,
    bool clearAusencia = false,
    String? tipoComision,
    double? porcentajeComisionPersonalizado,
    bool clearPorcentajeComisionPersonalizado = false,
    bool? activo,
    bool? isSuperAdminFlag,
    bool? esConductorActivo,
    String? modalidadViatico,
    String? modalidadViaticoPendiente,
    bool clearModalidadViaticoPendiente = false,
    DateTime? modalidadVigenteDesde,
    bool clearModalidadVigenteDesde = false,
    String? modoOperacion,
    String? authUid,
    bool clearAuthUid = false,
    DateTime? chatLastReadAt,
    bool clearChatLastReadAt = false,
    String? invitationId,
    bool clearInvitationId = false,
  }) {
    final nextTipoComision = tipoComision ?? this.tipoComision;
    return UserModel(
      uid: uid ?? this.uid,
      idEmpresa: idEmpresa ?? this.idEmpresa,
      email: email ?? this.email,
      nombre: nombre ?? this.nombre,
      rol: rol ?? this.rol,
      rut: rut ?? this.rut,
      licencias: licencias ?? this.licencias,
      sueldoBase: sueldoBase ?? this.sueldoBase,
      tipoContrato: tipoContrato ?? this.tipoContrato,
      montoViaticoLocal: montoViaticoLocal ?? this.montoViaticoLocal,
      montoViaticoLargo: montoViaticoLargo ?? this.montoViaticoLargo,
      tasaAFP: tasaAFP ?? this.tasaAFP,
      tasaSalud: tasaSalud ?? this.tasaSalud,
      baseImponible: baseImponible ?? this.baseImponible,
      empresaAsumeLeyes: empresaAsumeLeyes ?? this.empresaAsumeLeyes,
      configuracionPagos: configuracionPagos ?? this.configuracionPagos,
      patenteAsignada: clearPatenteAsignada ? null : (patenteAsignada ?? this.patenteAsignada),
      fcmToken: fcmToken ?? this.fcmToken,
      fechaVencimientoLicencia: fechaVencimientoLicencia ?? this.fechaVencimientoLicencia,
      fechaVencimientoCedula: fechaVencimientoCedula ?? this.fechaVencimientoCedula,
      fotoPerfilUrl: fotoPerfilUrl ?? this.fotoPerfilUrl,
      estadoLaboral: estadoLaboral ?? this.estadoLaboral,
      ausenciaDesde: clearAusencia ? null : (ausenciaDesde ?? this.ausenciaDesde),
      ausenciaHasta: clearAusencia ? null : (ausenciaHasta ?? this.ausenciaHasta),
      motivoAusencia: clearAusencia ? null : (motivoAusencia ?? this.motivoAusencia),
      tipoComision: nextTipoComision,
      porcentajeComisionPersonalizado:
          (clearPorcentajeComisionPersonalizado || nextTipoComision != 'porcentaje_personalizado')
              ? null
              : (porcentajeComisionPersonalizado ?? this.porcentajeComisionPersonalizado),
      activo: activo ?? this.activo,
      isSuperAdminFlag: isSuperAdminFlag ?? this.isSuperAdminFlag,
      esConductorActivo: esConductorActivo ?? this.esConductorActivo,
      modalidadViatico: modalidadViatico ?? this.modalidadViatico,
      modalidadViaticoPendiente: clearModalidadViaticoPendiente
          ? null
          : (modalidadViaticoPendiente ?? this.modalidadViaticoPendiente),
      modalidadVigenteDesde: clearModalidadVigenteDesde
          ? null
          : (modalidadVigenteDesde ?? this.modalidadVigenteDesde),
      modoOperacion: modoOperacion ?? this.modoOperacion,
      authUid: clearAuthUid ? null : (authUid ?? this.authUid),
      chatLastReadAt: clearChatLastReadAt ? null : (chatLastReadAt ?? this.chatLastReadAt),
      invitationId: clearInvitationId ? null : (invitationId ?? this.invitationId),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is UserModel &&
        other.uid == uid &&
        other.idEmpresa == idEmpresa &&
        other.email == email &&
        other.nombre == nombre &&
        other.rol == rol &&
        other.rut == rut &&
        listEquals(other.licencias, licencias) &&
        other.sueldoBase == sueldoBase &&
        other.tipoContrato == tipoContrato &&
        other.montoViaticoLocal == montoViaticoLocal &&
        other.montoViaticoLargo == montoViaticoLargo &&
        other.tasaAFP == tasaAFP &&
        other.tasaSalud == tasaSalud &&
        other.baseImponible == baseImponible &&
        other.empresaAsumeLeyes == empresaAsumeLeyes &&
        mapEquals(other.configuracionPagos, configuracionPagos) &&
        other.patenteAsignada == patenteAsignada &&
        other.fcmToken == fcmToken &&
        other.fechaVencimientoLicencia == fechaVencimientoLicencia &&
        other.fechaVencimientoCedula == fechaVencimientoCedula &&
        other.fotoPerfilUrl == fotoPerfilUrl &&
        other.estadoLaboral == estadoLaboral &&
        other.ausenciaDesde == ausenciaDesde &&
        other.ausenciaHasta == ausenciaHasta &&
        other.motivoAusencia == motivoAusencia &&
        other.tipoComision == tipoComision &&
        other.porcentajeComisionPersonalizado == porcentajeComisionPersonalizado &&
        other.activo == activo &&
        other.isSuperAdminFlag == isSuperAdminFlag &&
        other.esConductorActivo == esConductorActivo &&
        other.modalidadViatico == modalidadViatico &&
        other.modalidadViaticoPendiente == modalidadViaticoPendiente &&
        other.modalidadVigenteDesde == modalidadVigenteDesde &&
        other.modoOperacion == modoOperacion &&
        other.authUid == authUid &&
        other.chatLastReadAt == chatLastReadAt &&
        other.invitationId == invitationId;
  }

  @override
  int get hashCode => Object.hashAll([
        uid,
        idEmpresa,
        email,
        nombre,
        rol,
        rut,
        licencias == null ? null : Object.hashAll(licencias!),
        sueldoBase,
        tipoContrato,
        montoViaticoLocal,
        montoViaticoLargo,
        tasaAFP,
        tasaSalud,
        baseImponible,
        empresaAsumeLeyes,
        configuracionPagos == null
            ? null
            : Object.hashAllUnordered(
                configuracionPagos!.entries.map((e) => Object.hash(e.key, e.value)),
              ),
        patenteAsignada,
        fcmToken,
        fechaVencimientoLicencia,
        fechaVencimientoCedula,
        fotoPerfilUrl,
        estadoLaboral,
        ausenciaDesde,
        ausenciaHasta,
        motivoAusencia,
        tipoComision,
        porcentajeComisionPersonalizado,
        activo,
        isSuperAdminFlag,
        esConductorActivo,
        modalidadViatico,
        modalidadViaticoPendiente,
        modalidadVigenteDesde,
        modoOperacion,
        authUid,
        chatLastReadAt,
        invitationId,
      ]);
}
