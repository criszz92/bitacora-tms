import '../../../../core/utils/number_utils.dart';

class ContractedRouteTariff {
  final String id;
  final String nombreTramo;
  final String origen;
  final String clientePlanta;
  final String destino;
  final List<String> paradasIntermedias;
  final String tipoOperacion; // 'importacion' | 'exportacion' | 'carga_general'
  final double tarifaFlete;
  final double comisionConductor;
  final double peajesEstimados;
  final double? kmEstimados;
  // Requisitos opcionales de equipo del cliente para este tramo
  final String? traccionRequerida;            // null | '4x2' | '6x2 / 6x4' | 'Solo 6x4'
  final String? subtipoRamplaRequerido;       // VehicleSpecCatalog.subtiposRampla
  final String? ejesRamplaRequeridos;         // Clave MOP: '3RD' | 'RD_2RD' | '2RD' | ...
  final String? capacidadContenedorRequerida; // "1×20'" | "2×20'" | "1×40'" | "1×40' HC" | "1×45'"

  const ContractedRouteTariff({
    required this.id,
    required this.nombreTramo,
    required this.origen,
    required this.clientePlanta,
    required this.destino,
    this.paradasIntermedias = const [],
    this.tipoOperacion = 'carga_general',
    this.tarifaFlete = 0.0,
    this.comisionConductor = 0.0,
    this.peajesEstimados = 0.0,
    this.kmEstimados,
    this.traccionRequerida,
    this.subtipoRamplaRequerido,
    this.ejesRamplaRequeridos,
    this.capacidadContenedorRequerida,
  });

  /// Parsea `KM Estimados` aceptando tanto punto decimal (`"274.2"`) como coma decimal (`"274,2"`)
  /// o agrupación de miles chilena (`"1.250,5"`, `"1.250"`), evitando que `"274.2"` se convierta en `2742`.
  /// Retorna `null` si está vacío, es `<= 0` o tiene formato inválido.
  static double? parseKmEstimados(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final parsed = NumberUtils.parseClDecimal(raw, allowNegative: false);
    if (parsed == null || !parsed.isFinite || parsed <= 0) return null;
    return double.parse(parsed.toStringAsFixed(2));
  }

  /// Formatea `KM Estimados` preservando decimales significativos en formato chileno (`274,2`)
  /// y omitiendo `,0` cuando es entero exacto (`274`).
  static String formatKmEstimados(double? km) {
    if (km == null || !km.isFinite || km <= 0) return '';
    final rounded2 = (km * 100).round() / 100.0;
    if ((rounded2 - rounded2.roundToDouble()).abs() < 1e-6) {
      return rounded2.round().toString();
    }
    final rounded1 = (km * 10).round() / 10.0;
    if ((rounded2 - rounded1).abs() < 1e-6) {
      return rounded1.toStringAsFixed(1).replaceAll('.', ',');
    }
    return rounded2.toStringAsFixed(2).replaceAll('.', ',');
  }

  factory ContractedRouteTariff.fromMap(Map<String, dynamic> map) {
    final rawParadas = (map['paradasIntermedias'] as List?) ?? const [];
    return ContractedRouteTariff(
      id: (map['id'] ?? '').toString(),
      nombreTramo: (map['nombreTramo'] ?? '').toString(),
      origen: (map['origen'] ?? '').toString(),
      clientePlanta: (map['clientePlanta'] ?? '').toString(),
      destino: (map['destino'] ?? '').toString(),
      paradasIntermedias: rawParadas
          .map((e) => e.toString().trim())
          .where((s) => s.isNotEmpty)
          .toList(),
      tipoOperacion: (map['tipoOperacion'] as String?)?.trim().isNotEmpty == true
          ? (map['tipoOperacion'] as String).trim()
          : 'carga_general',
      tarifaFlete: (map['tarifaFlete'] as num?)?.toDouble() ?? 0.0,
      comisionConductor: (map['comisionConductor'] as num?)?.toDouble() ?? 0.0,
      peajesEstimados: (map['peajesEstimados'] as num?)?.toDouble() ?? 0.0,
      kmEstimados: (map['kmEstimados'] as num?)?.toDouble(),
      traccionRequerida: (map['traccionRequerida'] as String?)?.trim().isNotEmpty == true
          ? (map['traccionRequerida'] as String).trim()
          : null,
      subtipoRamplaRequerido: (map['subtipoRamplaRequerido'] as String?)?.trim().isNotEmpty == true
          ? (map['subtipoRamplaRequerido'] as String).trim()
          : null,
      ejesRamplaRequeridos: (map['ejesRamplaRequeridos'] as String?)?.trim().isNotEmpty == true
          ? (map['ejesRamplaRequeridos'] as String).trim()
          : null,
      capacidadContenedorRequerida: (map['capacidadContenedorRequerida'] as String?)?.trim().isNotEmpty == true
          ? (map['capacidadContenedorRequerida'] as String).trim()
          : null,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'nombreTramo': nombreTramo,
      'origen': origen,
      'clientePlanta': clientePlanta,
      'destino': destino,
      if (paradasIntermedias.isNotEmpty) 'paradasIntermedias': paradasIntermedias,
      'tipoOperacion': tipoOperacion,
      'tarifaFlete': tarifaFlete,
      'comisionConductor': comisionConductor,
      'peajesEstimados': peajesEstimados,
      if (kmEstimados != null) 'kmEstimados': kmEstimados,
      if (traccionRequerida != null) 'traccionRequerida': traccionRequerida,
      if (subtipoRamplaRequerido != null) 'subtipoRamplaRequerido': subtipoRamplaRequerido,
      if (ejesRamplaRequeridos != null) 'ejesRamplaRequeridos': ejesRamplaRequeridos,
      if (capacidadContenedorRequerida != null) 'capacidadContenedorRequerida': capacidadContenedorRequerida,
    };
  }

  ContractedRouteTariff copyWith({
    String? id,
    String? nombreTramo,
    String? origen,
    String? clientePlanta,
    String? destino,
    List<String>? paradasIntermedias,
    String? tipoOperacion,
    double? tarifaFlete,
    double? comisionConductor,
    double? peajesEstimados,
    double? kmEstimados,
    String? traccionRequerida,
    String? subtipoRamplaRequerido,
    String? ejesRamplaRequeridos,
    String? capacidadContenedorRequerida,
  }) {
    return ContractedRouteTariff(
      id: id ?? this.id,
      nombreTramo: nombreTramo ?? this.nombreTramo,
      origen: origen ?? this.origen,
      clientePlanta: clientePlanta ?? this.clientePlanta,
      destino: destino ?? this.destino,
      paradasIntermedias: paradasIntermedias ?? this.paradasIntermedias,
      tipoOperacion: tipoOperacion ?? this.tipoOperacion,
      tarifaFlete: tarifaFlete ?? this.tarifaFlete,
      comisionConductor: comisionConductor ?? this.comisionConductor,
      peajesEstimados: peajesEstimados ?? this.peajesEstimados,
      kmEstimados: kmEstimados ?? this.kmEstimados,
      traccionRequerida: traccionRequerida ?? this.traccionRequerida,
      subtipoRamplaRequerido: subtipoRamplaRequerido ?? this.subtipoRamplaRequerido,
      ejesRamplaRequeridos: ejesRamplaRequeridos ?? this.ejesRamplaRequeridos,
      capacidadContenedorRequerida: capacidadContenedorRequerida ?? this.capacidadContenedorRequerida,
    );
  }
}

class ClientTariffModel {
  final String id;
  final String idEmpresa;
  final String razonSocial;
  final String rut;
  final String contactoNombre;
  final String contactoTelefono;
  final List<String> geocercasAsociadas;
  final bool aplicaSobreestadia;
  final double horasLibresSobreestadia;
  final double valorHoraSobreestadia;
  // Campos aditivos V1.1 (Cobranza / Aging y Sobreestadías)
  final int? plazoPagoDias;
  final num? horasLibresEspera;
  final num? tarifaSobreestadiaHora;
  final List<ContractedRouteTariff> tramosContratados;

  const ClientTariffModel({
    required this.id,
    required this.idEmpresa,
    required this.razonSocial,
    this.rut = '',
    this.contactoNombre = '',
    this.contactoTelefono = '',
    this.geocercasAsociadas = const [],
    this.aplicaSobreestadia = false,
    this.horasLibresSobreestadia = 2.0,
    this.valorHoraSobreestadia = 0.0,
    this.plazoPagoDias,
    this.horasLibresEspera,
    this.tarifaSobreestadiaHora,
    this.tramosContratados = const [],
  });

  factory ClientTariffModel.fromMap(Map<String, dynamic> map, String documentId) {
    final rawGeos = (map['geocercasAsociadas'] as List?) ?? const [];
    final rawTramos = (map['tramosContratados'] as List?) ?? const [];
    final legacyHoras = (map['horasLibresSobreestadia'] as num?)?.toDouble() ?? 2.0;
    final legacyValor = (map['valorHoraSobreestadia'] as num?)?.toDouble() ?? 0.0;
    final rawPlazo = (map['plazoPagoDias'] as num?)?.toInt();
    final rawHorasEspera = map['horasLibresEspera'] as num?;
    final rawTarifaHora = map['tarifaSobreestadiaHora'] as num?;
    return ClientTariffModel(
      id: documentId,
      idEmpresa: (map['idEmpresa'] ?? '').toString(),
      razonSocial: (map['razonSocial'] ?? map['nombre'] ?? '').toString(),
      rut: (map['rut'] ?? '').toString(),
      contactoNombre: (map['contactoNombre'] ?? '').toString(),
      contactoTelefono: (map['contactoTelefono'] ?? '').toString(),
      geocercasAsociadas: rawGeos.map((e) => e.toString()).where((s) => s.trim().isNotEmpty).toList(),
      aplicaSobreestadia: map['aplicaSobreestadia'] as bool? ?? false,
      horasLibresSobreestadia: rawHorasEspera?.toDouble() ?? legacyHoras,
      valorHoraSobreestadia: rawTarifaHora?.toDouble() ?? legacyValor,
      plazoPagoDias: (rawPlazo != null && rawPlazo > 0) ? rawPlazo : null,
      horasLibresEspera: rawHorasEspera ?? (map.containsKey('horasLibresSobreestadia') ? legacyHoras : null),
      tarifaSobreestadiaHora: rawTarifaHora ?? (map.containsKey('valorHoraSobreestadia') ? legacyValor : null),
      tramosContratados: rawTramos
          .whereType<Map>()
          .map((m) => ContractedRouteTariff.fromMap(Map<String, dynamic>.from(m)))
          .toList(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'idEmpresa': idEmpresa,
      'razonSocial': razonSocial,
      'nombre': razonSocial,
      'rut': rut,
      'contactoNombre': contactoNombre,
      'contactoTelefono': contactoTelefono,
      'geocercasAsociadas': geocercasAsociadas,
      'aplicaSobreestadia': aplicaSobreestadia,
      'horasLibresSobreestadia': horasLibresSobreestadia,
      'valorHoraSobreestadia': valorHoraSobreestadia,
      if (plazoPagoDias != null) 'plazoPagoDias': plazoPagoDias,
      if (horasLibresEspera != null) 'horasLibresEspera': horasLibresEspera,
      if (tarifaSobreestadiaHora != null) 'tarifaSobreestadiaHora': tarifaSobreestadiaHora,
      'tramosContratados': tramosContratados.map((t) => t.toMap()).toList(),
    };
  }

  ClientTariffModel copyWith({
    String? id,
    String? idEmpresa,
    String? razonSocial,
    String? rut,
    String? contactoNombre,
    String? contactoTelefono,
    List<String>? geocercasAsociadas,
    bool? aplicaSobreestadia,
    double? horasLibresSobreestadia,
    double? valorHoraSobreestadia,
    int? plazoPagoDias,
    num? horasLibresEspera,
    num? tarifaSobreestadiaHora,
    List<ContractedRouteTariff>? tramosContratados,
  }) {
    return ClientTariffModel(
      id: id ?? this.id,
      idEmpresa: idEmpresa ?? this.idEmpresa,
      razonSocial: razonSocial ?? this.razonSocial,
      rut: rut ?? this.rut,
      contactoNombre: contactoNombre ?? this.contactoNombre,
      contactoTelefono: contactoTelefono ?? this.contactoTelefono,
      geocercasAsociadas: geocercasAsociadas ?? this.geocercasAsociadas,
      aplicaSobreestadia: aplicaSobreestadia ?? this.aplicaSobreestadia,
      horasLibresSobreestadia: horasLibresSobreestadia ?? this.horasLibresSobreestadia,
      valorHoraSobreestadia: valorHoraSobreestadia ?? this.valorHoraSobreestadia,
      plazoPagoDias: plazoPagoDias ?? this.plazoPagoDias,
      horasLibresEspera: horasLibresEspera ?? this.horasLibresEspera,
      tarifaSobreestadiaHora: tarifaSobreestadiaHora ?? this.tarifaSobreestadiaHora,
      tramosContratados: tramosContratados ?? this.tramosContratados,
    );
  }
}

