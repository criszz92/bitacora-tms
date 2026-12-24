import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../../core/utils/tms_backbone.dart';

class CompanyModel {
  static const String suscripcionActiva = 'activa';
  static const String suscripcionPendiente = 'pendiente';
  static const String suscripcionSuspendida = 'suspendida';
  static const int defaultMaxAdmins = 2;

  static const List<String> estadosSuscripcionValidos = [
    suscripcionActiva,
    suscripcionPendiente,
    suscripcionSuspendida,
  ];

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
  final int? maxCamiones;       // Cupo máximo contratado de unidades motorizadas activas (solo editable por SUPER_ADMIN)
  final int? camionesActivosCount; // Contador operativo sincronizado para validación atómica de cupo en reglas
  final int? maxSemirremolques; // Tope duro de semirremolques (default maxCamiones * 3; solo editable por SUPER_ADMIN)
  final int? semirremolquesActivosCount; // Contador atómico de semirremolques activos (fallback seguro en legacy)
  final int? maxChoferes;       // Tope elástico de conductores (default (maxCamiones * 2) + 1; solo editable por SUPER_ADMIN)
  final int? choferesActivosCount; // Contador atómico de conductores activos (Bloque 3C; fallback seguro en legacy)
  final int? maxAdmins;         // Tope de cuentas ADMIN por empresa (default 2; solo editable por SUPER_ADMIN)
  final int? adminsActivosCount; // Contador atómico de cuentas ADMIN activas (Bloque 3C)
  final String? estadoSuscripcion; // 'activa' | 'pendiente' | 'suspendida' (null legacy -> 'activa'; solo SUPER_ADMIN)
  final DateTime? suscripcionVenceEn; // Timestamp de vencimiento comercial (null = sin vencimiento; solo SUPER_ADMIN)

  /// Tope efectivo de semirremolques: override explícito o `maxCamiones * 3` si existe cupo contratado.
  int? get effectiveMaxSemirremolques =>
      maxSemirremolques ?? (maxCamiones != null ? maxCamiones! * 3 : null);

  /// Tope efectivo de conductores: override explícito o `(maxCamiones * 2) + 1` si existe cupo contratado.
  int? get effectiveMaxChoferes =>
      maxChoferes ?? (maxCamiones != null ? (maxCamiones! * 2) + 1 : null);

  /// Tope efectivo de administradores: override explícito o `2` por defecto.
  int get effectiveMaxAdmins => maxAdmins ?? defaultMaxAdmins;

  /// Estado de suscripción normalizado (retrocompatible: `null` o vacío en docs legacy equivale a `'activa'`).
  String get effectiveEstadoSuscripcion {
    final normalized = (estadoSuscripcion ?? '').trim().toLowerCase();
    if (estadosSuscripcionValidos.contains(normalized)) return normalized;
    return suscripcionActiva;
  }

  /// Indica si la empresa puede ejecutar operaciones de escritura (no suspendida, no pendiente y no vencida).
  bool isSubscriptionWritable([DateTime? now]) {
    if (!activo) return false;
    final state = effectiveEstadoSuscripcion;
    if (state == suscripcionPendiente || state == suscripcionSuspendida) {
      return false;
    }
    if (suscripcionVenceEn != null) {
      final ref = now ?? DateTime.now();
      if (ref.isAfter(suscripcionVenceEn!)) {
        return false;
      }
    }
    return true;
  }

  /// Indica si la empresa está restringida a modo solo lectura por mora/suspensión o vencimiento.
  bool isReadOnlyBySubscription([DateTime? now]) => !isSubscriptionWritable(now);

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
    this.maxCamiones,
    this.camionesActivosCount,
    this.maxSemirremolques,
    this.semirremolquesActivosCount,
    this.maxChoferes,
    this.choferesActivosCount,
    this.maxAdmins,
    this.adminsActivosCount,
    this.estadoSuscripcion,
    this.suscripcionVenceEn,
  });

  static int? _parseOptionalNonNegativeInt(dynamic raw) {
    if (raw is int) return raw < 0 ? 0 : raw;
    if (raw is num) {
      final v = raw.toInt();
      return v < 0 ? 0 : v;
    }
    return null;
  }

  static String? _cleanOptional(dynamic raw) {
    final s = raw?.toString().trim();
    return (s != null && s.isNotEmpty) ? s : null;
  }

  static String? _parseOptionalEstadoSuscripcion(dynamic raw) {
    final s = raw?.toString().trim().toLowerCase();
    if (s == null || s.isEmpty) return null;
    return estadosSuscripcionValidos.contains(s) ? s : null;
  }

  Map<String, dynamic> toMap() {
    final cleanRut = _cleanOptional(rut);
    final cleanFantasia = _cleanOptional(nombreFantasia);
    final cleanGiro = _cleanOptional(giro);
    final cleanDireccion = _cleanOptional(direccion);
    final cleanTipoOp = _cleanOptional(tipoOperacion);
    final cleanEstadoSuscripcion = _parseOptionalEstadoSuscripcion(estadoSuscripcion);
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
      if (maxCamiones != null) 'maxCamiones': maxCamiones! < 0 ? 0 : maxCamiones!,
      if (camionesActivosCount != null)
        'camionesActivosCount': camionesActivosCount! < 0 ? 0 : camionesActivosCount!,
      if (maxSemirremolques != null)
        'maxSemirremolques': maxSemirremolques! < 0 ? 0 : maxSemirremolques!,
      if (semirremolquesActivosCount != null)
        'semirremolquesActivosCount':
            semirremolquesActivosCount! < 0 ? 0 : semirremolquesActivosCount!,
      if (maxChoferes != null) 'maxChoferes': maxChoferes! < 0 ? 0 : maxChoferes!,
      if (choferesActivosCount != null)
        'choferesActivosCount': choferesActivosCount! < 0 ? 0 : choferesActivosCount!,
      if (maxAdmins != null) 'maxAdmins': maxAdmins! < 0 ? 0 : maxAdmins!,
      if (adminsActivosCount != null)
        'adminsActivosCount': adminsActivosCount! < 0 ? 0 : adminsActivosCount!,
      'estadoSuscripcion': ?cleanEstadoSuscripcion,
      if (suscripcionVenceEn != null)
        'suscripcionVenceEn': Timestamp.fromDate(suscripcionVenceEn!),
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
      maxCamiones: _parseOptionalNonNegativeInt(map['maxCamiones']),
      camionesActivosCount: _parseOptionalNonNegativeInt(map['camionesActivosCount']),
      maxSemirremolques: _parseOptionalNonNegativeInt(map['maxSemirremolques']),
      semirremolquesActivosCount:
          _parseOptionalNonNegativeInt(map['semirremolquesActivosCount']),
      maxChoferes: _parseOptionalNonNegativeInt(map['maxChoferes']),
      choferesActivosCount: _parseOptionalNonNegativeInt(map['choferesActivosCount']),
      maxAdmins: _parseOptionalNonNegativeInt(map['maxAdmins']),
      adminsActivosCount: _parseOptionalNonNegativeInt(map['adminsActivosCount']),
      estadoSuscripcion: _parseOptionalEstadoSuscripcion(map['estadoSuscripcion']),
      suscripcionVenceEn: TmsBackbone.parseNullableDate(map['suscripcionVenceEn']),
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
    int? maxCamiones,
    bool clearMaxCamiones = false,
    int? camionesActivosCount,
    bool clearCamionesActivosCount = false,
    int? maxSemirremolques,
    bool clearMaxSemirremolques = false,
    int? semirremolquesActivosCount,
    bool clearSemirremolquesActivosCount = false,
    int? maxChoferes,
    bool clearMaxChoferes = false,
    int? choferesActivosCount,
    bool clearChoferesActivosCount = false,
    int? maxAdmins,
    bool clearMaxAdmins = false,
    int? adminsActivosCount,
    bool clearAdminsActivosCount = false,
    String? estadoSuscripcion,
    bool clearEstadoSuscripcion = false,
    DateTime? suscripcionVenceEn,
    bool clearSuscripcionVenceEn = false,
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
      maxCamiones: clearMaxCamiones ? null : (maxCamiones ?? this.maxCamiones),
      camionesActivosCount: clearCamionesActivosCount
          ? null
          : (camionesActivosCount ?? this.camionesActivosCount),
      maxSemirremolques: clearMaxSemirremolques
          ? null
          : (maxSemirremolques ?? this.maxSemirremolques),
      semirremolquesActivosCount: clearSemirremolquesActivosCount
          ? null
          : (semirremolquesActivosCount ?? this.semirremolquesActivosCount),
      maxChoferes: clearMaxChoferes ? null : (maxChoferes ?? this.maxChoferes),
      choferesActivosCount: clearChoferesActivosCount
          ? null
          : (choferesActivosCount ?? this.choferesActivosCount),
      maxAdmins: clearMaxAdmins ? null : (maxAdmins ?? this.maxAdmins),
      adminsActivosCount: clearAdminsActivosCount
          ? null
          : (adminsActivosCount ?? this.adminsActivosCount),
      estadoSuscripcion: clearEstadoSuscripcion
          ? null
          : (estadoSuscripcion ?? this.estadoSuscripcion),
      suscripcionVenceEn: clearSuscripcionVenceEn
          ? null
          : (suscripcionVenceEn ?? this.suscripcionVenceEn),
    );
  }
}
