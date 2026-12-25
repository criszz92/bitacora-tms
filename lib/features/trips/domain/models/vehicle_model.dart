import 'package:cloud_firestore/cloud_firestore.dart';
import '../../../../core/utils/tms_backbone.dart';

class VehicleModel {
  final String id;
  final String idEmpresa; // Candado multi-empresa
  final String patente; // Formato: AB-CD-12 o ABCD12
  final String? marca;
  final String? modelo;
  final int? anio;

  // --- NUEVOS CAMPOS DE MANTENIMIENTO ---
  final double currentOdometer;    // Kilometraje actual del camión
  final double? nextOilChangeKm;   // KM objetivo para próximo cambio de aceite
  final double? lastServiceOdometer; // KM en que se configuró el último servicio (punto de partida de la barra)
  final DateTime? rtExpirationDate; // Vencimiento Revisión Técnica
  final DateTime? soapExpirationDate; // Vencimiento SOAP
  final DateTime? permisoExpirationDate; // Vencimiento Permiso Circulación
  final double rendimientoKmPorLitro; // default: 2.5
  final String categoriaPeaje; // "camion_2_ejes" | "camion_mas_2_ejes"

  // --- CONTROL DE ESTANQUE DIGITAL & EQUIPOS AUXILIARES ---
  final double capacidadEstanqueLitros;     // Capacidad del estanque principal (ej. 600L)
  final bool tanqueCalibrado;               // True si ya se realizó el evento "Full Tank" inicial
  final double? ultimoLlenadoKm;            // Odómetro al momento del último Full Tank
  final DateTime? ultimoLlenadoFecha;       // Fecha del último Full Tank
  final double litrosReservaAlerta;         // Litros mínimos para encender alerta preventiva (ej. 120L)
  
  // Soporte Equipo Auxiliar (Genset / Thermo King / Under-slung)
  final bool tieneEquipoAuxiliar;           // True si tiene generador / thermo asignado
  final String? tipoEquipoAuxiliar;         // 'Genset', 'Thermo King', 'Carrier'
  final String? identificadorAuxiliar;      // Ej: 'GEN-04'
  final double? capacidadEstanqueAuxiliar;  // Capacidad estanque del generador (ej: 200L)
  final double consumoHoraAuxiliar;         // Litros/Hora esperados (ej: 2.5 L/h)
  final double? horometroActualAuxiliar;    // Horas acumuladas de motor del equipo de frío
  final double? ultimoLlenadoHorometroAux;  // Alias legacy del horómetro del último Full Tank auxiliar
  final bool tanqueAuxiliarCalibrado;       // True si el estanque auxiliar fue calibrado (Full Tank independiente)
  final DateTime? ultimoLlenadoFechaAuxiliar; // Fecha del último Full Tank del estanque auxiliar (independiente del tracto)
  final double? ultimoLlenadoHorometroAuxiliar; // Horómetro del último Full Tank del auxiliar (`CNT-034`)
  final double? ultimoRendimientoAuxiliarLph; // Último consumo real medido del auxiliar en L/h (`CNT-033`)
  final double litrosParcialesAcumulados;   // Acumulador atómico de cargas parciales tracto entre Full Tanks (`CNT-033`)
  final double litrosParcialesAuxiliarAcumulados; // Acumulador atómico de cargas parciales auxiliar entre Full Tanks (`CNT-033`)
  final String? ocupadoPorUid;              // UID del conductor con jornada activa en esta unidad (`TODO(B05B)`)
  final String? ocupadoPorNombre;           // Nombre del conductor ocupando la unidad
  final String? jornadaActivaId;            // ID de jornada activa vinculada a esta unidad

  // Soporte Ralentí & Cuidado de Turbo
  final double consumoRalentiLitrosHora;    // Consumo estimado con motor encendido detenido (default: 2.0 L/h)
  final int maxMinutosRalentiAlerta;        // Minutos máximos antes de encender alerta de ralentí excesivo (default: 20 min)

  // Costo de Desgaste de Mantenimiento por KM (Opcional, override por camión)
  final double? costoMantenimientoPorKm;    // Si es null, usa el valor global de la empresa ($49/km)

  // Métricas avanzadas de calibración real de consumo vs computador a bordo
  final double? ultimoRendimientoReal;        // Último rendimiento real medido (km/L)
  final double? ultimoComputadorAbordoL100km; // Última lectura de computador a bordo (L/100km)
  final double? factorCorreccionComputador;   // Factor de ajuste (Rendimiento Real / Rendimiento Computador)

  // Clasificación operativa y vinculación Tractocamión / Semirremolque
  final String tipoUnidad;              // 'tractocamion' | 'semirremolque'
  final String? subtipoRampla;          // 'Portacontenedor' | 'Plana / Abierta' | 'Semirremolque Furgón (sin motor)' | ...
  final String? tractoVinculadoPatente; // Patente del tractocamión habitual (null = pool libre)
  final String estadoOperativo;         // 'disponible' | 'en_taller' | 'fuera_servicio'
  final String? estadoCicloVida;        // Opcional: 'ACTIVO' | 'BAJA' | 'VENDIDO' (solo se serializa si no es null)

  // Blindaje Antifraude (Bloque 3B — estrictamente aditivos; solo se serializan si activos/no-null)
  final bool tieneHistorialOperativo;   // Inmutable true al primer viaje, jornada o gasto
  final DateTime? cupoBloqueadoHasta;   // Timestamp al 1° del mes siguiente tras operar (anti rotación mensual)
  final String? ultimoMesOperado;       // "YYYY-MM" del último mes con actividad operativa
  final bool patenteExtranjera;         // Excepción explícita controlada para patentes fuera del formato chileno de 6 chars
  final DateTime? creadoEn;             // Timestamp de creación para candado de identidad tras 24 h
  final String? viajeActivoId;          // Exclusividad física 1 a 1 (máx. 1 viaje 'En Ruta' simultáneo)

  // Ficha técnica dinámica por rubro (100% retrocompatible)
  final String subtipoVehiculo;         // Default 'Tractocamión' para motorizados
  final int? cantidadEjes;
  final String? configuracionTraccion;  // '4x2' | '6x2' | '6x4' | '8x4'
  final double? taraKg;
  final double? capacidadCargaTon;
  final String? tipoSuspension;         // 'Neumática' | 'Paquete de Resortes' | 'Mixta'
  final bool habilitadoCargasPeligrosas;
  final String? claseCargaPeligrosa;
  final Map<String, dynamic> especificacionesTecnicas;

  /// Mapa resumen aditivo de multi-contadores preventivos y neumáticos por eje (Bloque 2D · Sección 8.6 F).
  /// 1 sola clave top-level (omitida si está vacía para mantener retrocompatibilidad de 53 keys).
  final Map<String, dynamic> planPreventivo;

  bool get isSemirremolque {
    final t = tipoUnidad.trim().toLowerCase();
    return t == 'semirremolque' || t == 'rampla' || t == 'remolque';
  }
  bool get isTractocamion => !isSemirremolque;
  bool get isUnidadMotorizadaActiva {
    if (isSemirremolque) return false;
    final op = estadoOperativo.trim().toLowerCase();
    if (op == 'fuera_servicio' || op == 'inactivo' || op == 'baja') return false;
    final ciclo = estadoCicloVida?.trim().toUpperCase();
    if (ciclo != null && ciclo.isNotEmpty && ciclo != 'ACTIVO') return false;
    return true;
  }
  bool get isSemirremolqueActivo {
    if (!isSemirremolque) return false;
    final op = estadoOperativo.trim().toLowerCase();
    if (op == 'fuera_servicio' || op == 'inactivo' || op == 'baja') return false;
    final ciclo = estadoCicloVida?.trim().toUpperCase();
    if (ciclo != null && ciclo.isNotEmpty && ciclo != 'ACTIVO') return false;
    return true;
  }
  bool hasMonthlyQuotaLock([DateTime? now]) {
    if (isSemirremolque || cupoBloqueadoHasta == null) return false;
    return (now ?? DateTime.now()).isBefore(cupoBloqueadoHasta!);
  }
  bool isIdentityLockedForAdmin([DateTime? now]) {
    if (tieneHistorialOperativo) return true;
    if (creadoEn == null) return false;
    return (now ?? DateTime.now()).difference(creadoEn!) >= const Duration(hours: 24);
  }
  bool get hasActiveTrip => (viajeActivoId ?? '').trim().isNotEmpty;
  double? get effectiveUltimoLlenadoHorometroAuxiliar =>
      ultimoLlenadoHorometroAuxiliar ?? ultimoLlenadoHorometroAux;
  bool get isOcupado => (ocupadoPorUid ?? '').trim().isNotEmpty;

  VehicleModel({
    required this.id,
    required this.idEmpresa,
    required this.patente,
    this.marca,
    this.modelo,
    this.anio,
    this.currentOdometer = 0.0,
    this.nextOilChangeKm,
    this.lastServiceOdometer,
    this.rtExpirationDate,
    this.soapExpirationDate,
    this.permisoExpirationDate,
    this.rendimientoKmPorLitro = 2.5,
    this.categoriaPeaje = 'camion_mas_2_ejes',
    this.capacidadEstanqueLitros = 600.0,
    this.tanqueCalibrado = false,
    this.ultimoLlenadoKm,
    this.ultimoLlenadoFecha,
    this.litrosReservaAlerta = 120.0,
    this.tieneEquipoAuxiliar = false,
    this.tipoEquipoAuxiliar,
    this.identificadorAuxiliar,
    this.capacidadEstanqueAuxiliar,
    this.consumoHoraAuxiliar = 2.5,
    this.horometroActualAuxiliar,
    this.ultimoLlenadoHorometroAux,
    this.tanqueAuxiliarCalibrado = false,
    this.ultimoLlenadoFechaAuxiliar,
    this.ultimoLlenadoHorometroAuxiliar,
    this.ultimoRendimientoAuxiliarLph,
    this.litrosParcialesAcumulados = 0.0,
    this.litrosParcialesAuxiliarAcumulados = 0.0,
    this.ocupadoPorUid,
    this.ocupadoPorNombre,
    this.jornadaActivaId,
    this.consumoRalentiLitrosHora = 2.0,
    this.maxMinutosRalentiAlerta = 20,
    this.costoMantenimientoPorKm,
    this.ultimoRendimientoReal,
    this.ultimoComputadorAbordoL100km,
    this.factorCorreccionComputador,
    this.tipoUnidad = 'tractocamion',
    this.subtipoRampla,
    this.tractoVinculadoPatente,
    this.estadoOperativo = 'disponible',
    this.estadoCicloVida,
    this.tieneHistorialOperativo = false,
    this.cupoBloqueadoHasta,
    this.ultimoMesOperado,
    this.patenteExtranjera = false,
    this.creadoEn,
    this.viajeActivoId,
    this.subtipoVehiculo = 'Tractocamión',
    this.cantidadEjes,
    this.configuracionTraccion,
    this.taraKg,
    this.capacidadCargaTon,
    this.tipoSuspension,
    this.habilitadoCargasPeligrosas = false,
    this.claseCargaPeligrosa,
    this.especificacionesTecnicas = const {},
    this.planPreventivo = const {},
  });

  Map<String, dynamic> toMap() {
    return {
      'idEmpresa': idEmpresa,
      'patente': patente,
      'marca': marca,
      'modelo': modelo,
      'anio': anio,
      'currentOdometer': currentOdometer,
      'nextOilChangeKm': nextOilChangeKm,
      'lastServiceOdometer': lastServiceOdometer,
      'rtExpirationDate': rtExpirationDate?.toIso8601String(),
      'soapExpirationDate': soapExpirationDate?.toIso8601String(),
      'permisoExpirationDate': permisoExpirationDate?.toIso8601String(),
      'rendimientoKmPorLitro': rendimientoKmPorLitro,
      'categoriaPeaje': categoriaPeaje,
      'capacidadEstanqueLitros': capacidadEstanqueLitros,
      'tanqueCalibrado': tanqueCalibrado,
      'ultimoLlenadoKm': ultimoLlenadoKm,
      'ultimoLlenadoFecha': ultimoLlenadoFecha?.toIso8601String(),
      'litrosReservaAlerta': litrosReservaAlerta,
      'tieneEquipoAuxiliar': tieneEquipoAuxiliar,
      'tipoEquipoAuxiliar': tipoEquipoAuxiliar,
      'identificadorAuxiliar': identificadorAuxiliar,
      'capacidadEstanqueAuxiliar': capacidadEstanqueAuxiliar,
      'consumoHoraAuxiliar': consumoHoraAuxiliar,
      'horometroActualAuxiliar': horometroActualAuxiliar,
      'ultimoLlenadoHorometroAux': ultimoLlenadoHorometroAux ?? ultimoLlenadoHorometroAuxiliar,
      'tanqueAuxiliarCalibrado': tanqueAuxiliarCalibrado,
      'ultimoLlenadoFechaAuxiliar': ultimoLlenadoFechaAuxiliar?.toIso8601String(),
      'ultimoLlenadoHorometroAuxiliar': ultimoLlenadoHorometroAuxiliar ?? ultimoLlenadoHorometroAux,
      'ultimoRendimientoAuxiliarLph': ultimoRendimientoAuxiliarLph,
      'litrosParcialesAcumulados': litrosParcialesAcumulados,
      'litrosParcialesAuxiliarAcumulados': litrosParcialesAuxiliarAcumulados,
      'ocupadoPorUid': ocupadoPorUid,
      'ocupadoPorNombre': ocupadoPorNombre,
      'jornadaActivaId': jornadaActivaId,
      'consumoRalentiLitrosHora': consumoRalentiLitrosHora,
      'maxMinutosRalentiAlerta': maxMinutosRalentiAlerta,
      'costoMantenimientoPorKm': costoMantenimientoPorKm,
      'ultimoRendimientoReal': ultimoRendimientoReal,
      'ultimoComputadorAbordoL100km': ultimoComputadorAbordoL100km,
      'factorCorreccionComputador': factorCorreccionComputador,
      'tipoUnidad': tipoUnidad,
      'subtipoRampla': subtipoRampla,
      'tractoVinculadoPatente': tractoVinculadoPatente,
      'estadoOperativo': estadoOperativo,
      'subtipoVehiculo': subtipoVehiculo,
      'cantidadEjes': cantidadEjes,
      'configuracionTraccion': configuracionTraccion,
      'taraKg': taraKg,
      'capacidadCargaTon': capacidadCargaTon,
      'tipoSuspension': tipoSuspension,
      'habilitadoCargasPeligrosas': habilitadoCargasPeligrosas,
      'claseCargaPeligrosa': habilitadoCargasPeligrosas ? claseCargaPeligrosa : null,
      'especificacionesTecnicas': especificacionesTecnicas,
      if (estadoCicloVida != null && estadoCicloVida!.trim().isNotEmpty)
        'estadoCicloVida': estadoCicloVida!.trim().toUpperCase(),
      if (tieneHistorialOperativo) 'tieneHistorialOperativo': true,
      if (cupoBloqueadoHasta != null)
        'cupoBloqueadoHasta': Timestamp.fromDate(cupoBloqueadoHasta!),
      if (ultimoMesOperado != null && ultimoMesOperado!.trim().isNotEmpty)
        'ultimoMesOperado': ultimoMesOperado!.trim(),
      if (patenteExtranjera) 'patenteExtranjera': true,
      if (creadoEn != null) 'creadoEn': Timestamp.fromDate(creadoEn!),
      if (viajeActivoId != null && viajeActivoId!.trim().isNotEmpty)
        'viajeActivoId': viajeActivoId!.trim(),
      if (planPreventivo.isNotEmpty) 'planPreventivo': planPreventivo,
    };
  }

  factory VehicleModel.fromMap(Map<String, dynamic> map, String documentId) {
    final legacyUltHoro = (map['ultimoLlenadoHorometroAux'] as num?)?.toDouble();
    final newUltHoro = (map['ultimoLlenadoHorometroAuxiliar'] as num?)?.toDouble();
    final rawOcupadoUid = (map['ocupadoPorUid'] as String?)?.trim();
    final rawOcupadoNombre = (map['ocupadoPorNombre'] as String?)?.trim();
    final rawJornadaActivaId = (map['jornadaActivaId'] as String?)?.trim();

    return VehicleModel(
      id: documentId,
      idEmpresa: map['idEmpresa'] ?? '',
      patente: map['patente'] ?? '',
      marca: map['marca'],
      modelo: map['modelo'],
      anio: map['anio'],
      currentOdometer: (map['currentOdometer'] as num?)?.toDouble() ?? 0.0,
      nextOilChangeKm: (map['nextOilChangeKm'] as num?)?.toDouble(),
      lastServiceOdometer: (map['lastServiceOdometer'] as num?)?.toDouble(),
      rtExpirationDate: TmsBackbone.parseNullableDate(map['rtExpirationDate']),
      soapExpirationDate: TmsBackbone.parseNullableDate(map['soapExpirationDate']),
      permisoExpirationDate: TmsBackbone.parseNullableDate(map['permisoExpirationDate']),
      rendimientoKmPorLitro: (map['rendimientoKmPorLitro'] as num?)?.toDouble() ?? 2.5,
      categoriaPeaje: map['categoriaPeaje'] ?? 'camion_mas_2_ejes',
      capacidadEstanqueLitros: (map['capacidadEstanqueLitros'] as num?)?.toDouble() ?? 600.0,
      tanqueCalibrado: map['tanqueCalibrado'] as bool? ?? false,
      ultimoLlenadoKm: (map['ultimoLlenadoKm'] as num?)?.toDouble(),
      ultimoLlenadoFecha: TmsBackbone.parseNullableDate(map['ultimoLlenadoFecha']),
      litrosReservaAlerta: (map['litrosReservaAlerta'] as num?)?.toDouble() ?? 120.0,
      tieneEquipoAuxiliar: map['tieneEquipoAuxiliar'] as bool? ?? false,
      tipoEquipoAuxiliar: map['tipoEquipoAuxiliar'],
      identificadorAuxiliar: map['identificadorAuxiliar'],
      capacidadEstanqueAuxiliar: (map['capacidadEstanqueAuxiliar'] as num?)?.toDouble(),
      consumoHoraAuxiliar: (map['consumoHoraAuxiliar'] as num?)?.toDouble() ?? 2.5,
      horometroActualAuxiliar: (map['horometroActualAuxiliar'] as num?)?.toDouble(),
      ultimoLlenadoHorometroAux: legacyUltHoro ?? newUltHoro,
      tanqueAuxiliarCalibrado: map['tanqueAuxiliarCalibrado'] as bool? ?? false,
      ultimoLlenadoFechaAuxiliar: TmsBackbone.parseNullableDate(map['ultimoLlenadoFechaAuxiliar']),
      ultimoLlenadoHorometroAuxiliar: newUltHoro ?? legacyUltHoro,
      ultimoRendimientoAuxiliarLph: (map['ultimoRendimientoAuxiliarLph'] as num?)?.toDouble(),
      litrosParcialesAcumulados: (map['litrosParcialesAcumulados'] as num?)?.toDouble() ?? 0.0,
      litrosParcialesAuxiliarAcumulados: (map['litrosParcialesAuxiliarAcumulados'] as num?)?.toDouble() ?? 0.0,
      ocupadoPorUid: (rawOcupadoUid != null && rawOcupadoUid.isNotEmpty) ? rawOcupadoUid : null,
      ocupadoPorNombre: (rawOcupadoNombre != null && rawOcupadoNombre.isNotEmpty) ? rawOcupadoNombre : null,
      jornadaActivaId: (rawJornadaActivaId != null && rawJornadaActivaId.isNotEmpty) ? rawJornadaActivaId : null,
      consumoRalentiLitrosHora: (map['consumoRalentiLitrosHora'] as num?)?.toDouble() ?? 2.0,
      maxMinutosRalentiAlerta: (map['maxMinutosRalentiAlerta'] as num?)?.toInt() ?? 20,
      costoMantenimientoPorKm: (map['costoMantenimientoPorKm'] as num?)?.toDouble(),
      ultimoRendimientoReal: (map['ultimoRendimientoReal'] as num?)?.toDouble(),
      ultimoComputadorAbordoL100km: (map['ultimoComputadorAbordoL100km'] as num?)?.toDouble(),
      factorCorreccionComputador: (map['factorCorreccionComputador'] as num?)?.toDouble(),
      tipoUnidad: (map['tipoUnidad'] as String?)?.trim().isNotEmpty == true
          ? (map['tipoUnidad'] as String).trim()
          : 'tractocamion',
      subtipoRampla: map['subtipoRampla'] as String?,
      tractoVinculadoPatente: (map['tractoVinculadoPatente'] as String?)?.trim().isNotEmpty == true
          ? (map['tractoVinculadoPatente'] as String).trim()
          : null,
      estadoOperativo: (map['estadoOperativo'] as String?)?.trim().isNotEmpty == true
          ? (map['estadoOperativo'] as String).trim()
          : 'disponible',
      estadoCicloVida: (map['estadoCicloVida'] as String?)?.trim().isNotEmpty == true
          ? (map['estadoCicloVida'] as String).trim().toUpperCase()
          : null,
      tieneHistorialOperativo: map['tieneHistorialOperativo'] == true,
      cupoBloqueadoHasta: TmsBackbone.parseNullableDate(map['cupoBloqueadoHasta']),
      ultimoMesOperado: (map['ultimoMesOperado'] as String?)?.trim().isNotEmpty == true
          ? (map['ultimoMesOperado'] as String).trim()
          : null,
      patenteExtranjera: map['patenteExtranjera'] == true,
      creadoEn: TmsBackbone.parseNullableDate(map['creadoEn'] ?? map['createdAt']),
      viajeActivoId: (map['viajeActivoId'] as String?)?.trim().isNotEmpty == true
          ? (map['viajeActivoId'] as String).trim()
          : null,
      subtipoVehiculo: (map['subtipoVehiculo'] as String?)?.trim().isNotEmpty == true
          ? (map['subtipoVehiculo'] as String).trim()
          : 'Tractocamión',
      cantidadEjes: (map['cantidadEjes'] as num?)?.toInt(),
      configuracionTraccion: map['configuracionTraccion'] as String?,
      taraKg: (map['taraKg'] as num?)?.toDouble(),
      capacidadCargaTon: (map['capacidadCargaTon'] as num?)?.toDouble(),
      tipoSuspension: map['tipoSuspension'] as String?,
      habilitadoCargasPeligrosas: map['habilitadoCargasPeligrosas'] as bool? ?? false,
      claseCargaPeligrosa: map['claseCargaPeligrosa'] as String?,
      especificacionesTecnicas: map['especificacionesTecnicas'] is Map
          ? Map<String, dynamic>.from(map['especificacionesTecnicas'] as Map)
          : const {},
      planPreventivo: map['planPreventivo'] is Map
          ? Map<String, dynamic>.from(map['planPreventivo'] as Map)
          : const {},
    );
  }

  VehicleModel copyWith({
    String? id,
    String? idEmpresa,
    String? patente,
    String? marca,
    String? modelo,
    int? anio,
    double? currentOdometer,
    double? nextOilChangeKm,
    double? lastServiceOdometer,
    DateTime? rtExpirationDate,
    DateTime? soapExpirationDate,
    DateTime? permisoExpirationDate,
    double? rendimientoKmPorLitro,
    String? categoriaPeaje,
    double? capacidadEstanqueLitros,
    bool? tanqueCalibrado,
    double? ultimoLlenadoKm,
    DateTime? ultimoLlenadoFecha,
    double? litrosReservaAlerta,
    bool? tieneEquipoAuxiliar,
    String? tipoEquipoAuxiliar,
    String? identificadorAuxiliar,
    double? capacidadEstanqueAuxiliar,
    double? consumoHoraAuxiliar,
    double? horometroActualAuxiliar,
    double? ultimoLlenadoHorometroAux,
    bool? tanqueAuxiliarCalibrado,
    DateTime? ultimoLlenadoFechaAuxiliar,
    double? ultimoLlenadoHorometroAuxiliar,
    double? ultimoRendimientoAuxiliarLph,
    double? litrosParcialesAcumulados,
    double? litrosParcialesAuxiliarAcumulados,
    String? ocupadoPorUid,
    String? ocupadoPorNombre,
    String? jornadaActivaId,
    bool clearOcupacion = false,
    double? consumoRalentiLitrosHora,
    int? maxMinutosRalentiAlerta,
    double? costoMantenimientoPorKm,
    double? ultimoRendimientoReal,
    double? ultimoComputadorAbordoL100km,
    double? factorCorreccionComputador,
    String? tipoUnidad,
    String? subtipoRampla,
    String? tractoVinculadoPatente,
    bool clearTractoVinculado = false,
    String? estadoOperativo,
    String? estadoCicloVida,
    bool clearEstadoCicloVida = false,
    bool? tieneHistorialOperativo,
    DateTime? cupoBloqueadoHasta,
    bool clearCupoBloqueadoHasta = false,
    String? ultimoMesOperado,
    bool? patenteExtranjera,
    DateTime? creadoEn,
    String? viajeActivoId,
    bool clearViajeActivoId = false,
    String? subtipoVehiculo,
    int? cantidadEjes,
    String? configuracionTraccion,
    double? taraKg,
    double? capacidadCargaTon,
    String? tipoSuspension,
    bool? habilitadoCargasPeligrosas,
    String? claseCargaPeligrosa,
    Map<String, dynamic>? especificacionesTecnicas,
    Map<String, dynamic>? planPreventivo,
  }) {
    final nextPeligrosas = habilitadoCargasPeligrosas ?? this.habilitadoCargasPeligrosas;
    return VehicleModel(
      id: id ?? this.id,
      idEmpresa: idEmpresa ?? this.idEmpresa,
      patente: patente ?? this.patente,
      marca: marca ?? this.marca,
      modelo: modelo ?? this.modelo,
      anio: anio ?? this.anio,
      currentOdometer: currentOdometer ?? this.currentOdometer,
      nextOilChangeKm: nextOilChangeKm ?? this.nextOilChangeKm,
      lastServiceOdometer: lastServiceOdometer ?? this.lastServiceOdometer,
      rtExpirationDate: rtExpirationDate ?? this.rtExpirationDate,
      soapExpirationDate: soapExpirationDate ?? this.soapExpirationDate,
      permisoExpirationDate: permisoExpirationDate ?? this.permisoExpirationDate,
      rendimientoKmPorLitro: rendimientoKmPorLitro ?? this.rendimientoKmPorLitro,
      categoriaPeaje: categoriaPeaje ?? this.categoriaPeaje,
      capacidadEstanqueLitros: capacidadEstanqueLitros ?? this.capacidadEstanqueLitros,
      tanqueCalibrado: tanqueCalibrado ?? this.tanqueCalibrado,
      ultimoLlenadoKm: ultimoLlenadoKm ?? this.ultimoLlenadoKm,
      ultimoLlenadoFecha: ultimoLlenadoFecha ?? this.ultimoLlenadoFecha,
      litrosReservaAlerta: litrosReservaAlerta ?? this.litrosReservaAlerta,
      tieneEquipoAuxiliar: tieneEquipoAuxiliar ?? this.tieneEquipoAuxiliar,
      tipoEquipoAuxiliar: tipoEquipoAuxiliar ?? this.tipoEquipoAuxiliar,
      identificadorAuxiliar: identificadorAuxiliar ?? this.identificadorAuxiliar,
      capacidadEstanqueAuxiliar: capacidadEstanqueAuxiliar ?? this.capacidadEstanqueAuxiliar,
      consumoHoraAuxiliar: consumoHoraAuxiliar ?? this.consumoHoraAuxiliar,
      horometroActualAuxiliar: horometroActualAuxiliar ?? this.horometroActualAuxiliar,
      ultimoLlenadoHorometroAux:
          ultimoLlenadoHorometroAux ?? ultimoLlenadoHorometroAuxiliar ?? this.ultimoLlenadoHorometroAux,
      tanqueAuxiliarCalibrado: tanqueAuxiliarCalibrado ?? this.tanqueAuxiliarCalibrado,
      ultimoLlenadoFechaAuxiliar: ultimoLlenadoFechaAuxiliar ?? this.ultimoLlenadoFechaAuxiliar,
      ultimoLlenadoHorometroAuxiliar:
          ultimoLlenadoHorometroAuxiliar ?? ultimoLlenadoHorometroAux ?? this.ultimoLlenadoHorometroAuxiliar,
      ultimoRendimientoAuxiliarLph: ultimoRendimientoAuxiliarLph ?? this.ultimoRendimientoAuxiliarLph,
      litrosParcialesAcumulados: litrosParcialesAcumulados ?? this.litrosParcialesAcumulados,
      litrosParcialesAuxiliarAcumulados:
          litrosParcialesAuxiliarAcumulados ?? this.litrosParcialesAuxiliarAcumulados,
      ocupadoPorUid: clearOcupacion ? null : (ocupadoPorUid ?? this.ocupadoPorUid),
      ocupadoPorNombre: clearOcupacion ? null : (ocupadoPorNombre ?? this.ocupadoPorNombre),
      jornadaActivaId: clearOcupacion ? null : (jornadaActivaId ?? this.jornadaActivaId),
      consumoRalentiLitrosHora: consumoRalentiLitrosHora ?? this.consumoRalentiLitrosHora,
      maxMinutosRalentiAlerta: maxMinutosRalentiAlerta ?? this.maxMinutosRalentiAlerta,
      costoMantenimientoPorKm: costoMantenimientoPorKm ?? this.costoMantenimientoPorKm,
      ultimoRendimientoReal: ultimoRendimientoReal ?? this.ultimoRendimientoReal,
      ultimoComputadorAbordoL100km: ultimoComputadorAbordoL100km ?? this.ultimoComputadorAbordoL100km,
      factorCorreccionComputador: factorCorreccionComputador ?? this.factorCorreccionComputador,
      tipoUnidad: tipoUnidad ?? this.tipoUnidad,
      subtipoRampla: subtipoRampla ?? this.subtipoRampla,
      tractoVinculadoPatente: clearTractoVinculado
          ? null
          : (tractoVinculadoPatente ?? this.tractoVinculadoPatente),
      estadoOperativo: estadoOperativo ?? this.estadoOperativo,
      estadoCicloVida: clearEstadoCicloVida ? null : (estadoCicloVida ?? this.estadoCicloVida),
      tieneHistorialOperativo: tieneHistorialOperativo ?? this.tieneHistorialOperativo,
      cupoBloqueadoHasta: clearCupoBloqueadoHasta
          ? null
          : (cupoBloqueadoHasta ?? this.cupoBloqueadoHasta),
      ultimoMesOperado: ultimoMesOperado ?? this.ultimoMesOperado,
      patenteExtranjera: patenteExtranjera ?? this.patenteExtranjera,
      creadoEn: creadoEn ?? this.creadoEn,
      viajeActivoId: clearViajeActivoId ? null : (viajeActivoId ?? this.viajeActivoId),
      subtipoVehiculo: subtipoVehiculo ?? this.subtipoVehiculo,
      cantidadEjes: cantidadEjes ?? this.cantidadEjes,
      configuracionTraccion: configuracionTraccion ?? this.configuracionTraccion,
      taraKg: taraKg ?? this.taraKg,
      capacidadCargaTon: capacidadCargaTon ?? this.capacidadCargaTon,
      tipoSuspension: tipoSuspension ?? this.tipoSuspension,
      habilitadoCargasPeligrosas: nextPeligrosas,
      claseCargaPeligrosa: nextPeligrosas ? (claseCargaPeligrosa ?? this.claseCargaPeligrosa) : null,
      especificacionesTecnicas: especificacionesTecnicas ?? this.especificacionesTecnicas,
      planPreventivo: planPreventivo ?? this.planPreventivo,
    );
  }

  /// Devuelve una cadena legible: "AB-CD-12 · Ford Cargo 2021"
  String get displayName {
    final detalles = [if (marca != null) marca, if (modelo != null) modelo, if (anio != null) anio.toString()];
    return detalles.isEmpty ? patente : '$patente · ${detalles.join(' ')}';
  }

  // --- LÓGICA DE ALERTAS DE DOCUMENTACIÓN ---

  /// Retorna una lista de documentos que vencen en menos de [days] días
  List<Map<String, dynamic>> getExpiringDocuments(int days) {
    final now = DateTime.now();
    final threshold = DateTime(now.year, now.month, now.day).add(Duration(days: days));
    List<Map<String, dynamic>> expiring = [];

    final docs = {
      'Revisión Técnica': rtExpirationDate,
      'SOAP': soapExpirationDate,
      'Permiso de Circulación': permisoExpirationDate,
    };

    docs.forEach((name, date) {
      if (date != null && date.isBefore(threshold)) {
        final remainingDays = date.difference(now).inDays;
        expiring.add({
          'nombre': name,
          'fecha': date,
          'diasRestantes': remainingDays,
          'esCritico': remainingDays <= 1,
        });
      }
    });

    return expiring;
  }

  bool get hasExpiringDocs => getExpiringDocuments(7).isNotEmpty;
}
