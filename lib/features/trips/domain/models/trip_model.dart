import '../../../../core/utils/tms_backbone.dart';

class TripModel {
  final String id;
  final String idEmpresa;       // Multitenancy
  final String idChofer;
  final String idJornada;
  final String origin;
  final String destination;
  final String status;          // 'En Ruta', 'Finalizado', 'Liquidada', 'Facturada', 'Pagada'
  final DateTime startDate;
  final DateTime? endDate;
  final String cargoType;       // 'completo' | 'porteo' | 'suelta'
  final String? containerNumber;
  final String? guideNumber;
  final String client;
  final String mandante;
  final double value;
  final String billingType;     // 'OS' (Ziyu) | 'OT' (Manual)
  final double? totalKm;        // Kilómetros recorridos en este viaje
  final String? bookingNumber;
  final String? vehicleId;     // Patente del vehículo asociado
  final String? vehicleDocId;  // ID canónico del documento en `vehiculos` (`${idEmpresa}_${PATENTE}`)
  final String comments;        // Mantenido en modelo por retrocompatibilidad, no se muestra en UI
  final double? extraCostos;
  final double? sobreEstadia;
  final String? kmEditadoPor;   // UID del usuario que modificó totalKm por última vez
  final DateTime? kmEditadoEn;  // Timestamp de la última edición de totalKm
  final String? hitoActual;     // Hito operativo actual (ej: "En Antepuerto", "En Cliente", etc.)
  final List<Map<String, dynamic>>? hitos; // Historial de hitos registrados con timestamp
  final String tipoMovimiento;  // 'operativo' (default) | 'retiro_anticipado' | 'traslado_mantenimiento'
  final String? puntoDescarga;  // Puerto o Depósito final obligatorio de entrega
  final String? geocercaCarga;  // Geocerca ModoGPS del punto de carga (ej: "FORSAC_CHILLAN")
  final String? geocercaDescarga; // Geocerca ModoGPS del punto de descarga (ej: "PUERTO_CORONEL")
  final List<Map<String, dynamic>>? tramos; // Segmentación inteligente de la misión
  final List<String>? paradasIntermedias; // Paradas intermedias opcionales
  final double? odometroInicioTramo;
  final double? latInicioTramo;
  final double? lngInicioTramo;
  final double? kmTramo1;
  final double? kmTramo2;
  // Snapshot histórico de comisión aplicada al despachar/cerrar el viaje
  final String? comisionTipoAplicado;       // 'fijo_tramo' | 'porcentaje_conductor' | 'porcentaje_empresa' | 'sin_comision'
  final double? comisionPorcentajeAplicado;
  final double? comisionMontoCalculado;

  // Campos de Despacho Central y Relevos
  final String origenRegistro;              // 'web_despacho' | 'manual_app'
  final String tipoOperacion;               // 'importacion' | 'exportacion' | 'carga_general'
  final DateTime? fechaProgramada;
  final double? tarifaFlete;
  final String? patenteRemolque;
  final bool requiereConfirmacionCambio;
  final DateTime? cambioConfirmadoAt;
  final String? ultimoCambioResumen; // Resumen legible de última edición en vivo (`ARQ-012`)
  final List<Map<String, dynamic>>? tramosRelevo;
  final List<String> participantesUids;
  final DateTime? relevoInicioAt;
  final String? motivoCancelacion;
  final double? pesoCargaTon;
  final String? pesoTipo;       // 'neto' | 'vgm' (CNT-029)
  final String? tipoContenedor; // Ej: "20' Dry", "40' HC", "40' Reefer" (CNT-029)
  final bool? incluyeGenset;    // Suma tara desmontable de Genset (+0.9 t) (CNT-029)
  final bool odometerApplied;
  final double? odometerKmApplied;
  final String? liquidacionId;  // Referencia inversa a `liquidaciones/{docId}` (`CNT-026`)
  final List<Map<String, dynamic>>? historialLiquidaciones; // Trazabilidad Viaje ↔ Liquidación ↔ DTE (Fase 1C)
  final String? osNumber;       // Número de Orden de Servicio / OS Medlog-Ziyu (`ARQ-010`)
  final bool cerradoDesdeWeb;   // Trazabilidad de cierre ejecutado desde Web (`ARQ-007`)
  final String? cerradoPorAdminUid; // UID del administrador que cerró el viaje desde Web (`ARQ-007`)

  static const String billingTypeOs = 'OS';
  static const String billingTypeOt = 'OT';
  static const String billingTypeDirecto = 'Directo';
  static const List<String> billingTypesValidos = [
    billingTypeOs,
    billingTypeOt,
    billingTypeDirecto,
  ];

  static const String opImportacion = 'importacion';
  static const String opExportacion = 'exportacion';
  static const String opCargaGeneral = 'carga_general';
  static const List<String> tiposOperacionValidos = [
    opImportacion,
    opExportacion,
    opCargaGeneral,
  ];

  /// Normaliza `tipoOperacion` a uno de los 3 valores canónicos (`ARQ-011`).
  static String normalizeTipoOperacion(dynamic raw) {
    final norm = (raw ?? '').toString().trim().toLowerCase();
    if (norm == opExportacion) return opExportacion;
    if (norm == opCargaGeneral) return opCargaGeneral;
    return opImportacion;
  }

  /// Normaliza texto opcional haciendo `.trim()` y devolviendo `null` si queda vacío.
  static String? normalizeOptionalString(dynamic raw) {
    if (raw == null) return null;
    final trimmed = raw.toString().trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static const Set<String> estadosRealizados = {
    'Finalizado',
    'Liquidada',
    'Facturada',
    'Pagada',
  };

  static const Set<String> estadosInmutables = {
    'Liquidada',
    'Facturada',
    'Pagada',
  };

  /// Serializa `startDate` siempre como ISO-8601 local (sin sufijo `Z`),
  /// compatible con queries de rango mensuales `"YYYY-MM-01T00:00:00.000"` e índices compuestos.
  static String serializeStartDate(DateTime dt) =>
      (dt.isUtc ? dt.toLocal() : dt).toIso8601String();

  bool get isOperativo => tipoMovimiento == 'operativo';
  bool get isRealizadoOperativo =>
      isOperativo && estadosRealizados.contains(status);
  bool get isBloqueadoPorLiquidacion => estadosInmutables.contains(status);
  bool get isRetiroAnticipado => tipoMovimiento == 'retiro_anticipado';
  bool get isMantenimiento => tipoMovimiento == 'traslado_mantenimiento';
  bool get generaGanancia => isOperativo;

  /// Tarifa neta unificada (`value` ↔ `tarifaFlete`) para eliminar desincronización (`CNT-028`).
  double get effectiveTarifaFlete => (value > 0) ? value : (tarifaFlete ?? 0.0);

  /// Monto neto facturable total del viaje incluyendo `extraCostos` y `sobreEstadia` (`CNT-027`).
  double get totalFacturableNeto =>
      effectiveTarifaFlete + (extraCostos ?? 0.0) + (sobreEstadia ?? 0.0);

  /// Obtiene el índice del tramo actualmente en curso (o 0 por defecto)
  int get tramoActualIndex {
    if (tramos == null || tramos!.isEmpty) return 0;
    final idx = tramos!.indexWhere((t) => t['estado'] == 'en_ruta');
    return idx >= 0 ? idx : (tramos!.length - 1);
  }

  /// Retorna el tramo actualmente activo de la misión
  Map<String, dynamic>? get tramoActual {
    if (tramos == null || tramos!.isEmpty) return null;
    return tramos![tramoActualIndex];
  }

  bool get hasMultipleTramos => tramos != null && tramos!.length > 1;

  /// Genera la ruta desglosada en 3 pasos: INICIO ➔ CLIENTE(S) ➔ PUERTO/DESTINO
  String get displayRoute3Steps {
    final start = origin.trim().isNotEmpty ? origin.trim() : 'INICIO';
    final end = (puntoDescarga != null && puntoDescarga!.trim().isNotEmpty)
        ? puntoDescarga!.trim()
        : (destination.trim().isNotEmpty ? destination.trim() : 'DESTINO');

    final List<String> intermediateClients = [];
    if (paradasIntermedias != null && paradasIntermedias!.isNotEmpty) {
      for (final p in paradasIntermedias!) {
        final pTrim = p.trim();
        if (pTrim.isNotEmpty && !intermediateClients.contains(pTrim)) {
          intermediateClients.add(pTrim);
        }
      }
    }

    final cTrim = client.trim();
    if (cTrim.isNotEmpty &&
        cTrim.toUpperCase() != 'RETIRO ANTICIPADO' &&
        cTrim.toUpperCase() != 'MANTENIMIENTO' &&
        cTrim.toUpperCase() != 'MOVIMIENTO INTERNO' &&
        cTrim.toUpperCase() != start.toUpperCase() &&
        cTrim.toUpperCase() != end.toUpperCase()) {
      if (!intermediateClients.contains(cTrim)) {
        intermediateClients.insert(0, cTrim);
      }
    }

    if (intermediateClients.isNotEmpty) {
      final clientsStr = intermediateClients.join(' / ');
      return '$start ➔ $clientsStr ➔ $end';
    }

    if (isRetiroAnticipado) {
      return '$start ➔ [RETIRO VACÍO] ➔ $end';
    }
    if (isMantenimiento) {
      return '$start ➔ [MANTENCIÓN] ➔ $end';
    }

    return '$start ➔ $end';
  }

  TripModel({
    required this.id,
    required this.idEmpresa,
    required this.idChofer,
    required this.idJornada,
    required this.origin,
    required this.destination,
    required this.status,
    required this.startDate,
    this.endDate,
    required this.cargoType,
    this.containerNumber,
    this.bookingNumber,
    this.guideNumber,
    required this.client,
    required this.mandante,
    required this.value,
    required this.billingType,
    this.totalKm,
    this.vehicleId,
    String? vehicleDocId,
    required this.comments,
    this.extraCostos,
    this.sobreEstadia,
    this.kmEditadoPor,
    this.kmEditadoEn,
    this.hitoActual,
    this.hitos,
    this.tipoMovimiento = 'operativo',
    this.puntoDescarga,
    this.geocercaCarga,
    this.geocercaDescarga,
    this.tramos,
    this.paradasIntermedias,
    this.odometroInicioTramo,
    this.latInicioTramo,
    this.lngInicioTramo,
    this.kmTramo1,
    this.kmTramo2,
    this.comisionTipoAplicado,
    this.comisionPorcentajeAplicado,
    this.comisionMontoCalculado,
    this.origenRegistro = 'manual_app',
    this.tipoOperacion = 'importacion',
    this.fechaProgramada,
    this.tarifaFlete,
    this.patenteRemolque,
    this.requiereConfirmacionCambio = false,
    this.cambioConfirmadoAt,
    String? ultimoCambioResumen,
    this.tramosRelevo,
    this.participantesUids = const [],
    this.relevoInicioAt,
    this.motivoCancelacion,
    this.pesoCargaTon,
    this.pesoTipo,
    this.tipoContenedor,
    this.incluyeGenset,
    this.odometerApplied = false,
    this.odometerKmApplied,
    this.liquidacionId,
    this.historialLiquidaciones,
    String? osNumber,
    this.cerradoDesdeWeb = false,
    String? cerradoPorAdminUid,
  })  : vehicleDocId = normalizeOptionalString(vehicleDocId),
        ultimoCambioResumen = normalizeOptionalString(ultimoCambioResumen),
        osNumber = normalizeOptionalString(osNumber),
        cerradoPorAdminUid = normalizeOptionalString(cerradoPorAdminUid);

  Map<String, dynamic> toMap() {
    return {
      'idEmpresa': idEmpresa,
      'idChofer': idChofer,
      'idJornada': idJornada,
      'origin': origin,
      'destination': destination,
      'status': status,
      'startDate': serializeStartDate(startDate),
      'endDate': endDate?.toIso8601String(),
      'cargoType': cargoType,
      'containerNumber': containerNumber,
      'bookingNumber': bookingNumber,
      'guideNumber': guideNumber,
      'client': client,
      'mandante': mandante,
      'value': value,
      'billingType': billingType,
      'totalKm': totalKm,
      'vehicleId': vehicleId,
      if (vehicleDocId != null && vehicleDocId!.trim().isNotEmpty)
        'vehicleDocId': vehicleDocId!.trim(),
      'comments': comments,
      'extraCostos': extraCostos,
      'sobreEstadia': sobreEstadia,
      'tipoMovimiento': tipoMovimiento,
      if (kmEditadoPor != null) 'kmEditadoPor': kmEditadoPor,
      if (kmEditadoEn != null) 'kmEditadoEn': kmEditadoEn!.toIso8601String(),
      if (hitoActual != null) 'hitoActual': hitoActual,
      if (hitos != null) 'hitos': hitos,
      if (puntoDescarga != null) 'puntoDescarga': puntoDescarga,
      if (geocercaCarga != null) 'geocercaCarga': geocercaCarga,
      if (geocercaDescarga != null) 'geocercaDescarga': geocercaDescarga,
      if (tramos != null) 'tramos': tramos,
      if (paradasIntermedias != null) 'paradasIntermedias': paradasIntermedias,
      if (odometroInicioTramo != null) 'odometroInicioTramo': odometroInicioTramo,
      if (latInicioTramo != null) 'latInicioTramo': latInicioTramo,
      if (lngInicioTramo != null) 'lngInicioTramo': lngInicioTramo,
      if (kmTramo1 != null) 'kmTramo1': kmTramo1,
      if (kmTramo2 != null) 'kmTramo2': kmTramo2,
      if (comisionTipoAplicado != null) 'comisionTipoAplicado': comisionTipoAplicado,
      if (comisionPorcentajeAplicado != null) 'comisionPorcentajeAplicado': comisionPorcentajeAplicado,
      if (comisionMontoCalculado != null) 'comisionMontoCalculado': comisionMontoCalculado,
      'origenRegistro': origenRegistro,
      'tipoOperacion': tipoOperacion,
      if (fechaProgramada != null) 'fechaProgramada': fechaProgramada!.toIso8601String(),
      if (tarifaFlete != null) 'tarifaFlete': tarifaFlete,
      if (patenteRemolque != null) 'patenteRemolque': patenteRemolque,
      'requiereConfirmacionCambio': requiereConfirmacionCambio,
      if (cambioConfirmadoAt != null) 'cambioConfirmadoAt': cambioConfirmadoAt!.toIso8601String(),
      if (ultimoCambioResumen != null) 'ultimoCambioResumen': ultimoCambioResumen,
      if (tramosRelevo != null) 'tramosRelevo': tramosRelevo,
      'participantesUids': participantesUids,
      if (relevoInicioAt != null) 'relevoInicioAt': serializeStartDate(relevoInicioAt!),
      if (motivoCancelacion != null) 'motivoCancelacion': motivoCancelacion,
      if (pesoCargaTon != null) 'pesoCargaTon': pesoCargaTon,
      if (pesoTipo != null) 'pesoTipo': pesoTipo,
      if (tipoContenedor != null) 'tipoContenedor': tipoContenedor,
      if (incluyeGenset != null) 'incluyeGenset': incluyeGenset,
      'odometerApplied': odometerApplied,
      if (odometerKmApplied != null) 'odometerKmApplied': odometerKmApplied,
      if (liquidacionId != null && liquidacionId!.trim().isNotEmpty) 'liquidacionId': liquidacionId!.trim(),
      if (historialLiquidaciones != null && historialLiquidaciones!.isNotEmpty)
        'historialLiquidaciones': historialLiquidaciones,
      if (osNumber != null && osNumber!.trim().isNotEmpty) 'osNumber': osNumber!.trim(),
      if (cerradoDesdeWeb) 'cerradoDesdeWeb': true,
      if (cerradoPorAdminUid != null && cerradoPorAdminUid!.trim().isNotEmpty)
        'cerradoPorAdminUid': cerradoPorAdminUid!.trim(),
    };
  }

  factory TripModel.fromMap(Map<String, dynamic> map, String documentId) {
    final rawValue = (map['value'] as num?)?.toDouble() ?? 0.0;
    final rawTarifaFlete = (map['tarifaFlete'] as num?)?.toDouble();
    // CNT-028: Unificar value ↔ tarifaFlete (si value viene 0 pero tarifaFlete > 0, no facturar $0)
    final double unifiedValue =
        (rawValue > 0 || rawTarifaFlete == null || rawTarifaFlete <= 0)
            ? rawValue
            : rawTarifaFlete;
    final double? unifiedTarifa =
        rawTarifaFlete ?? (unifiedValue > 0 ? unifiedValue : null);
    final rawLiqId = (map['liquidacionId'] as String?)?.trim();

    return TripModel(
      id: documentId,
      idEmpresa: map['idEmpresa'] ?? '',
      idChofer: map['idChofer'] ?? '',
      idJornada: map['idJornada'] ?? '',
      origin: map['origin'] ?? '',
      destination: map['destination'] ?? '',
      status: map['status'] ?? '',
      startDate: TmsBackbone.parseDate(map['startDate']),
      endDate: TmsBackbone.parseNullableDate(map['endDate']),
      cargoType: map['cargoType'] ?? (map['containerNumber'] != null ? 'completo' : 'suelta'),
      containerNumber: map['containerNumber'],
      bookingNumber: map['bookingNumber'],
      guideNumber: map['guideNumber'],
      client: map['client'] ?? '',
      mandante: map['mandante'] ?? '',
      value: unifiedValue,
      billingType: map['billingType'] ?? 'OS',
      totalKm: map['totalKm']?.toDouble(),
      vehicleId: map['vehicleId'],
      vehicleDocId: normalizeOptionalString(map['vehicleDocId']),
      comments: map['comments'] ?? '',
      extraCostos: map['extraCostos']?.toDouble(),
      sobreEstadia: map['sobreEstadia']?.toDouble(),
      kmEditadoPor: map['kmEditadoPor'],
      kmEditadoEn: TmsBackbone.parseNullableDate(map['kmEditadoEn']),
      hitoActual: map['hitoActual'],
      hitos: map['hitos'] != null ? List<Map<String, dynamic>>.from(map['hitos']) : null,
      tipoMovimiento: map['tipoMovimiento'] ?? 'operativo',
      puntoDescarga: map['puntoDescarga'],
      geocercaCarga: map['geocercaCarga'],
      geocercaDescarga: map['geocercaDescarga'],
      tramos: map['tramos'] != null ? List<Map<String, dynamic>>.from(map['tramos']) : null,
      paradasIntermedias: map['paradasIntermedias'] != null ? List<String>.from(map['paradasIntermedias']) : null,
      odometroInicioTramo: (map['odometroInicioTramo'] as num?)?.toDouble(),
      latInicioTramo: (map['latInicioTramo'] as num?)?.toDouble(),
      lngInicioTramo: (map['lngInicioTramo'] as num?)?.toDouble(),
      kmTramo1: (map['kmTramo1'] as num?)?.toDouble(),
      kmTramo2: (map['kmTramo2'] as num?)?.toDouble(),
      comisionTipoAplicado: map['comisionTipoAplicado'] as String?,
      comisionPorcentajeAplicado: (map['comisionPorcentajeAplicado'] as num?)?.toDouble(),
      comisionMontoCalculado: (map['comisionMontoCalculado'] as num?)?.toDouble(),
      origenRegistro: (map['origenRegistro'] as String?)?.trim().isNotEmpty == true
          ? (map['origenRegistro'] as String).trim()
          : 'manual_app',
      tipoOperacion: (map['tipoOperacion'] as String?)?.trim().isNotEmpty == true
          ? (map['tipoOperacion'] as String).trim()
          : 'importacion',
      fechaProgramada: TmsBackbone.parseNullableDate(map['fechaProgramada']),
      tarifaFlete: unifiedTarifa,
      patenteRemolque: map['patenteRemolque'] as String?,
      requiereConfirmacionCambio: map['requiereConfirmacionCambio'] as bool? ?? false,
      cambioConfirmadoAt: TmsBackbone.parseNullableDate(map['cambioConfirmadoAt']),
      ultimoCambioResumen: normalizeOptionalString(map['ultimoCambioResumen']),
      tramosRelevo: map['tramosRelevo'] != null
          ? List<Map<String, dynamic>>.from(
              (map['tramosRelevo'] as List).whereType<Map>().map((m) => Map<String, dynamic>.from(m)),
            )
          : null,
      participantesUids: map['participantesUids'] is List
          ? (map['participantesUids'] as List)
              .map((e) => e?.toString().trim() ?? '')
              .where((s) => s.isNotEmpty)
              .toList()
          : const [],
      relevoInicioAt: TmsBackbone.parseNullableDate(map['relevoInicioAt']),
      motivoCancelacion: map['motivoCancelacion'] as String?,
      pesoCargaTon: (map['pesoCargaTon'] as num?)?.toDouble(),
      pesoTipo: map['pesoTipo'] as String?,
      tipoContenedor: map['tipoContenedor'] as String?,
      incluyeGenset: map['incluyeGenset'] is bool ? map['incluyeGenset'] as bool : null,
      odometerApplied: map['odometerApplied'] as bool? ?? false,
      odometerKmApplied: (map['odometerKmApplied'] as num?)?.toDouble(),
      liquidacionId: (rawLiqId != null && rawLiqId.isNotEmpty) ? rawLiqId : null,
      historialLiquidaciones: map['historialLiquidaciones'] is List
          ? List<Map<String, dynamic>>.from(
              (map['historialLiquidaciones'] as List)
                  .whereType<Map>()
                  .map((m) => Map<String, dynamic>.from(m)),
            )
          : null,
      osNumber: normalizeOptionalString(map['osNumber']),
      cerradoDesdeWeb: map['cerradoDesdeWeb'] == true,
      cerradoPorAdminUid: normalizeOptionalString(map['cerradoPorAdminUid']),
    );
  }

  TripModel copyWith({
    String? id,
    String? idEmpresa,
    String? idChofer,
    String? idJornada,
    String? origin,
    String? destination,
    String? status,
    DateTime? startDate,
    DateTime? endDate,
    String? cargoType,
    String? containerNumber,
    String? bookingNumber,
    String? guideNumber,
    String? client,
    String? mandante,
    double? value,
    String? billingType,
    double? totalKm,
    String? vehicleId,
    String? vehicleDocId,
    bool clearVehicleDocId = false,
    String? comments,
    double? extraCostos,
    double? sobreEstadia,
    String? kmEditadoPor,
    DateTime? kmEditadoEn,
    String? hitoActual,
    List<Map<String, dynamic>>? hitos,
    String? tipoMovimiento,
    String? puntoDescarga,
    String? geocercaCarga,
    String? geocercaDescarga,
    List<Map<String, dynamic>>? tramos,
    List<String>? paradasIntermedias,
    String? comisionTipoAplicado,
    double? comisionPorcentajeAplicado,
    double? comisionMontoCalculado,
    String? origenRegistro,
    String? tipoOperacion,
    DateTime? fechaProgramada,
    double? tarifaFlete,
    String? patenteRemolque,
    bool? requiereConfirmacionCambio,
    DateTime? cambioConfirmadoAt,
    String? ultimoCambioResumen,
    bool clearUltimoCambioResumen = false,
    List<Map<String, dynamic>>? tramosRelevo,
    List<String>? participantesUids,
    DateTime? relevoInicioAt,
    String? motivoCancelacion,
    double? pesoCargaTon,
    String? pesoTipo,
    String? tipoContenedor,
    bool? incluyeGenset,
    bool? odometerApplied,
    double? odometerKmApplied,
    String? liquidacionId,
    bool clearLiquidacionId = false,
    List<Map<String, dynamic>>? historialLiquidaciones,
    String? osNumber,
    bool clearOsNumber = false,
    bool? cerradoDesdeWeb,
    String? cerradoPorAdminUid,
    bool clearCerradoPorAdminUid = false,
  }) {
    return TripModel(
      id: id ?? this.id,
      idEmpresa: idEmpresa ?? this.idEmpresa,
      idChofer: idChofer ?? this.idChofer,
      idJornada: idJornada ?? this.idJornada,
      origin: origin ?? this.origin,
      destination: destination ?? this.destination,
      status: status ?? this.status,
      startDate: startDate ?? this.startDate,
      endDate: endDate ?? this.endDate,
      cargoType: cargoType ?? this.cargoType,
      containerNumber: containerNumber ?? this.containerNumber,
      bookingNumber: bookingNumber ?? this.bookingNumber,
      guideNumber: guideNumber ?? this.guideNumber,
      client: client ?? this.client,
      mandante: mandante ?? this.mandante,
      value: value ?? this.value,
      billingType: billingType ?? this.billingType,
      totalKm: totalKm ?? this.totalKm,
      vehicleId: vehicleId ?? this.vehicleId,
      vehicleDocId: clearVehicleDocId ? null : (vehicleDocId ?? this.vehicleDocId),
      comments: comments ?? this.comments,
      extraCostos: extraCostos ?? this.extraCostos,
      sobreEstadia: sobreEstadia ?? this.sobreEstadia,
      kmEditadoPor: kmEditadoPor ?? this.kmEditadoPor,
      kmEditadoEn: kmEditadoEn ?? this.kmEditadoEn,
      hitoActual: hitoActual ?? this.hitoActual,
      hitos: hitos ?? this.hitos,
      tipoMovimiento: tipoMovimiento ?? this.tipoMovimiento,
      puntoDescarga: puntoDescarga ?? this.puntoDescarga,
      geocercaCarga: geocercaCarga ?? this.geocercaCarga,
      geocercaDescarga: geocercaDescarga ?? this.geocercaDescarga,
      tramos: tramos ?? this.tramos,
      paradasIntermedias: paradasIntermedias ?? this.paradasIntermedias,
      odometroInicioTramo: odometroInicioTramo,
      latInicioTramo: latInicioTramo,
      lngInicioTramo: lngInicioTramo,
      kmTramo1: kmTramo1,
      kmTramo2: kmTramo2,
      comisionTipoAplicado: comisionTipoAplicado ?? this.comisionTipoAplicado,
      comisionPorcentajeAplicado: comisionPorcentajeAplicado ?? this.comisionPorcentajeAplicado,
      comisionMontoCalculado: comisionMontoCalculado ?? this.comisionMontoCalculado,
      origenRegistro: origenRegistro ?? this.origenRegistro,
      tipoOperacion: tipoOperacion ?? this.tipoOperacion,
      fechaProgramada: fechaProgramada ?? this.fechaProgramada,
      tarifaFlete: tarifaFlete ?? this.tarifaFlete,
      patenteRemolque: patenteRemolque ?? this.patenteRemolque,
      requiereConfirmacionCambio: requiereConfirmacionCambio ?? this.requiereConfirmacionCambio,
      cambioConfirmadoAt: cambioConfirmadoAt ?? this.cambioConfirmadoAt,
      ultimoCambioResumen: clearUltimoCambioResumen
          ? null
          : (ultimoCambioResumen != null
              ? normalizeOptionalString(ultimoCambioResumen)
              : this.ultimoCambioResumen),
      tramosRelevo: tramosRelevo ?? this.tramosRelevo,
      participantesUids: participantesUids ?? this.participantesUids,
      relevoInicioAt: relevoInicioAt ?? this.relevoInicioAt,
      motivoCancelacion: motivoCancelacion ?? this.motivoCancelacion,
      pesoCargaTon: pesoCargaTon ?? this.pesoCargaTon,
      pesoTipo: pesoTipo ?? this.pesoTipo,
      tipoContenedor: tipoContenedor ?? this.tipoContenedor,
      incluyeGenset: incluyeGenset ?? this.incluyeGenset,
      odometerApplied: odometerApplied ?? this.odometerApplied,
      odometerKmApplied: odometerKmApplied ?? this.odometerKmApplied,
      liquidacionId: clearLiquidacionId ? null : (liquidacionId ?? this.liquidacionId),
      historialLiquidaciones: historialLiquidaciones ?? this.historialLiquidaciones,
      osNumber: clearOsNumber
          ? null
          : (osNumber != null ? normalizeOptionalString(osNumber) : this.osNumber),
      cerradoDesdeWeb: cerradoDesdeWeb ?? this.cerradoDesdeWeb,
      cerradoPorAdminUid: clearCerradoPorAdminUid
          ? null
          : (cerradoPorAdminUid != null
              ? normalizeOptionalString(cerradoPorAdminUid)
              : this.cerradoPorAdminUid),
    );
  }
}
