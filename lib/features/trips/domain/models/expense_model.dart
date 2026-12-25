import '../../../../core/models/payment_record.dart';
import '../../../../core/utils/tms_backbone.dart';
import 'vehicle_model.dart';

class ExpenseModel {
  // ─── Tipos de Documento Tributario Canónicos (CNT-003) ────────────────────
  static const String docFacturaAfecta = 'FACTURA_AFECTA';
  static const String docFacturaExenta = 'FACTURA_EXENTA';
  static const String docBoleta = 'BOLETA';
  static const String docComprobantePeaje = 'COMPROBANTE_PEAJE';
  static const String docSinDoc = 'SIN_DOC';

  static const List<String> tiposDocumentoValidos = [
    docFacturaAfecta,
    docFacturaExenta,
    docBoleta,
    docComprobantePeaje,
    docSinDoc,
  ];

  static const Map<String, String> tiposDocumentoLabels = {
    docFacturaAfecta: 'Factura Afecta a IVA (19% crédito fiscal)',
    docFacturaExenta: 'Factura Exenta (0% IVA crédito)',
    docBoleta: 'Boleta (0% IVA crédito — Art. 23 D.L. 825)',
    docComprobantePeaje: 'Comprobante Peaje / TAG (0% IVA crédito)',
    docSinDoc: 'Sin Documento Tributario (0% IVA crédito)',
  };

  // ─── Regímenes Tributarios de Combustible (CNT-005) ───────────────────────
  static const String regimenCamion = 'CAMION_PBV_GE_3860';
  static const String regimenAuxiliarGenset = 'AUXILIAR_GENSET';
  static const String regimenVehiculoLiviano = 'VEHICULO_LIVIANO_LT_3860';

  static const List<String> regimenesCombustibleValidos = [
    regimenCamion,
    regimenAuxiliarGenset,
    regimenVehiculoLiviano,
  ];

  static const Map<String, String> regimenesCombustibleLabels = {
    regimenCamion: 'Camión PBV ≥ 3.860 kg (Ley 19.764)',
    regimenAuxiliarGenset: 'Auxiliar / Genset / Frío (Ley 18.502 — 100% IEPD)',
    regimenVehiculoLiviano: 'Vehículo Liviano < 3.860 kg / Bencina (0% IEPD)',
  };

  final String id;
  final String idEmpresa;
  final String idChofer;
  final String idJornada;
  final String? tripId;
  final double amount;
  final String type;    // 'Peaje', 'Combustible', 'Seguro', etc.
  final double? litros; // Solo para Combustible (para calcular km/litro)
  final DateTime date;
  final String description;
  final String status;  // 'Pendiente', 'Rendido', 'Pagado'
  final String? vehicleId;    // Patente normalizada del vehículo asociado (ej: 'JHBZ64')
  final String? vehicleDocId; // ID canónico del documento en `vehiculos` (`${idEmpresa}_${PATENTE}`)

  // --- CONTROL AVANZADO DE COMBUSTIBLE Y ESTANQUE DIGITAL ---
  final String? destinoCombustible; // 'CAMION' | 'AUXILIAR'
  final bool isFullTank;            // True si se llenó a tope (evento de calibración/cierre de ciclo)
  final double? odometerAtFill;     // Odómetro del camión al momento de la carga
  final double? horometroAtFill;    // Horómetro del generador/thermo al momento de la carga
  final double? kmRecorridosTramo;  // KM recorridos desde el último Full Tank (calculado)
  final double? rendimientoTramo;   // Km/L real obtenido en este ciclo (calculado)
  final double? litrosCargasIntermedias; // Litros parciales intermedios sumados al ciclo
  final double? onboardComputerL100km; // Lectura del computador a bordo (ej: 34.1 L/100km)
  final double? variacionComputadorPct; // % de diferencia (Real vs Computador a bordo)

  // --- TRATAMIENTO TRIBUTARIO CHILENO (CNT-003, CNT-005) ---
  final bool isExento;              // True si no genera crédito fiscal IVA
  final double? customIva;          // IVA específico informado en factura electrónica (MEPCO)
  final String? tipoDocumento;      // 'FACTURA_AFECTA' | 'FACTURA_EXENTA' | 'BOLETA' | 'COMPROBANTE_PEAJE' | 'SIN_DOC'
  final String? regimenCombustible; // 'CAMION_PBV_GE_3860' | 'AUXILIAR_GENSET' | 'VEHICULO_LIVIANO_LT_3860'
  final double? iepdFactura;        // IEPD exacto impreso en factura electrónica (prioridad sobre estimación UTM)
  final String? peajeFingerprint;   // Clave determinística normalizada para deduplicación de peajes (`CNT-036`)
  final bool creadoDesdeWeb;        // True si fue registrado desde el panel Web Admin (`ARQ-009` / `B07B`)
  final String? creadoPorAdminUid;  // UID del administrador que creó el gasto desde Web
  final PaymentRecord? payment;     // Bloque transversal de pago y reserva R2 (Fase 2 · Bloque 2A)

  bool get isPaidExpense =>
      status.trim().toLowerCase() == 'pagado' || (payment?.isPagado ?? false);

  String get effectiveEstadoPago =>
      payment?.estadoPago ?? (isPaidExpense ? PaymentRecord.estadoPagado : PaymentRecord.estadoPendiente);

  ExpenseModel({
    required this.id,
    required this.idEmpresa,
    required this.idChofer,
    required this.idJornada,
    this.tripId,
    required this.amount,
    required this.type,
    this.litros,
    required this.date,
    required this.description,
    required this.status,
    this.vehicleId,
    String? vehicleDocId,
    this.destinoCombustible = 'CAMION',
    this.isFullTank = false,
    this.odometerAtFill,
    this.horometroAtFill,
    this.kmRecorridosTramo,
    this.rendimientoTramo,
    this.litrosCargasIntermedias,
    this.onboardComputerL100km,
    this.variacionComputadorPct,
    this.isExento = false,
    this.customIva,
    this.tipoDocumento,
    this.regimenCombustible,
    this.iepdFactura,
    this.peajeFingerprint,
    this.creadoDesdeWeb = false,
    String? creadoPorAdminUid,
    this.payment,
  })  : vehicleDocId = (vehicleDocId != null && vehicleDocId.trim().isNotEmpty)
            ? vehicleDocId.trim()
            : null,
        creadoPorAdminUid = (creadoPorAdminUid != null && creadoPorAdminUid.trim().isNotEmpty)
            ? creadoPorAdminUid.trim()
            : null;

  /// Normaliza el nombre o descripción de una plaza de peaje para deduplicación robusta (`CNT-036`).
  /// Remueve acentos, puntuación y palabras genéricas (`peaje`, `plaza`, `troncal`, `lateral`, `tag`).
  static String normalizePeajeName(String raw) {
    String s = raw.trim().toLowerCase();
    // Remover paréntesis con ruta secundaria al final (ej: "(Ruta 5 Sur)")
    s = s.replaceAll(RegExp(r'\([^)]*\)'), ' ');
    const replacements = {
      'á': 'a',
      'é': 'e',
      'í': 'i',
      'ó': 'o',
      'ú': 'u',
      'ü': 'u',
      'ñ': 'n',
    };
    replacements.forEach((k, v) => s = s.replaceAll(k, v));
    s = s.replaceAll(RegExp(r'[^a-z0-9\s]'), ' ');
    const stopWords = {'peaje', 'plaza', 'troncal', 'lateral', 'tag', 'portico', 'de', 'del', 'la', 'el', 'los', 'las'};
    final tokens = s
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty && !stopWords.contains(t))
        .toList();
    return tokens.join('_');
  }

  /// Normaliza el sentido vial de una pasada por peaje para distinguir ida vs. vuelta (`CNT-036`).
  static String normalizePeajeSentido(String? rawSentido) {
    if (rawSentido == null || rawSentido.trim().isEmpty) return '';
    String s = rawSentido.trim().toLowerCase();
    const replacements = {'á': 'a', 'é': 'e', 'í': 'i', 'ó': 'o', 'ú': 'u', 'ñ': 'n'};
    replacements.forEach((k, v) => s = s.replaceAll(k, v));
    s = s.replaceAll(RegExp(r'[^a-z0-9]+'), '_').replaceAll(RegExp(r'^_+|_+$'), '');
    if (s == 'bidireccional' || s == 'ambos' || s == 'ambos_sentidos') return '';
    return s;
  }

  /// Genera una clave determinística `peajeFingerprint` para identificar una pasada única de peaje (`CNT-036`).
  /// Incluye `tripId` (o `idJornada` si no hay viaje), plaza normalizada, sentido (si aplica) y ventana de 20 minutos
  /// cuando proviene de paso GPS con sentido/hora para permitir ida y vuelta por la misma plaza sin falsos duplicados.
  static String buildPeajeFingerprint({
    required String? tripId,
    required String plazaOrDescription,
    String? idJornada,
    String? sentido,
    DateTime? passTime,
    double? amount,
    bool includeTimeBucket = false,
  }) {
    final scope = (tripId != null && tripId.trim().isNotEmpty)
        ? 'trip:${tripId.trim()}'
        : 'jor:${(idJornada ?? '').trim()}';
    final normPlaza = normalizePeajeName(plazaOrDescription);
    final normSentido = normalizePeajeSentido(sentido);
    final plazaPart = normPlaza.isNotEmpty
        ? normPlaza
        : 'amt:${(amount ?? 0).round()}';
    final parts = <String>[scope, plazaPart];
    if (normSentido.isNotEmpty) {
      parts.add('dir:$normSentido');
    }
    if (includeTimeBucket && passTime != null) {
      final bucket20m = passTime.millisecondsSinceEpoch ~/ (20 * 60 * 1000);
      parts.add('b20:$bucket20m');
    }
    final rawKey = parts.join('|');
    return rawKey.length <= 160 ? rawKey : rawKey.substring(0, 160);
  }

  /// Tipo de documento por defecto para una categoría de gasto (`CNT-003`):
  /// - `'Peaje'` → `'COMPROBANTE_PEAJE'`
  /// - `'Sueldo'` → `'SIN_DOC'` (remuneraciones no son hecho gravado con IVA)
  /// - `'Arriendo'` → `'FACTURA_EXENTA'` (arriendo sin amoblar exento Art. 12 E N°11 D.L. 825)
  /// - `'Seguro'` → `'FACTURA_AFECTA'` (primas de seguros comerciales/carga están afectas a IVA 19%)
  /// - Demás categorías → `'FACTURA_AFECTA'`
  static String defaultTipoDocumentoForCategory(String category) {
    final lower = category.trim().toLowerCase();
    if (lower == 'peaje') return docComprobantePeaje;
    if (lower.contains('sueldo') || lower.contains('remuner')) return docSinDoc;
    if (lower.contains('arriendo')) return docFacturaExenta;
    return docFacturaAfecta;
  }

  /// Indica si un `tipoDocumento` corresponde a documento sin crédito fiscal IVA.
  static bool isExentoForTipoDocumento(String? tipoDoc) {
    return tipoDoc != docFacturaAfecta;
  }

  /// Indica si la categoría corresponde a remuneraciones (jamás genera IVA crédito).
  static bool isSueldoCategory(String category) {
    final lower = category.trim().toLowerCase();
    return lower.contains('sueldo') || lower.contains('remuner');
  }

  /// Determina si un vehículo corresponde a vehículo liviano (`PBV < 3.860 kg`) para `CNT-005`.
  static bool isLightVehicleForIepd(VehicleModel? vehicle) {
    if (vehicle == null) return false;
    final sub = vehicle.subtipoVehiculo.trim().toLowerCase();
    if (sub.contains('camioneta') ||
        sub.contains('escolta') ||
        sub.contains('liviano') ||
        sub.contains('auto')) {
      return true;
    }
    if (vehicle.taraKg != null && vehicle.capacidadCargaTon != null) {
      final pbvKg = vehicle.taraKg! + (vehicle.capacidadCargaTon! * 1000.0);
      if (pbvKg > 0 && pbvKg < 3860.0) {
        return true;
      }
    }
    return false;
  }

  /// Regla determinística de retrocompatibilidad para `tipoDocumento` (`CNT-003`):
  /// 1. Todo gasto de categoría `'Peaje'` siempre resuelve a `'COMPROBANTE_PEAJE'`.
  /// 2. Todo gasto de categoría `'Sueldo'` nunca puede ser `'FACTURA_AFECTA'` (resuelve a `'SIN_DOC'` si venía como afecto/nulo).
  /// 3. Si `tipoDocumento` está informado y es válido, se respeta.
  /// 4. Para gastos históricos sin `tipoDocumento`:
  ///    - `isExento == true` → `'FACTURA_EXENTA'`
  ///    - Categoría `'Arriendo'` → `'FACTURA_EXENTA'`
  ///    - En otro caso → `'FACTURA_AFECTA'`
  String get effectiveTipoDocumento {
    final typeLower = type.trim().toLowerCase();
    if (typeLower == 'peaje') return docComprobantePeaje;
    if (isSueldoCategory(type)) {
      if (tipoDocumento != null &&
          tiposDocumentoValidos.contains(tipoDocumento) &&
          tipoDocumento != docFacturaAfecta) {
        return tipoDocumento!;
      }
      return docSinDoc;
    }
    if (tipoDocumento != null && tiposDocumentoValidos.contains(tipoDocumento)) {
      return tipoDocumento!;
    }
    if (isExento) return docFacturaExenta;
    if (typeLower.contains('arriendo')) return docFacturaExenta;
    return docFacturaAfecta;
  }

  /// Solo `'FACTURA_AFECTA'` con `!isExento` otorga derecho a IVA Crédito Fiscal (`CNT-003`).
  bool get generatesIvaCredit {
    final doc = effectiveTipoDocumento;
    if (doc != docFacturaAfecta) return false;
    if (tipoDocumento == null && isExento) return false;
    return !isExento;
  }

  /// Régimen tributario de combustible efectivo (sin vehículo en contexto).
  String get effectiveRegimenCombustible => resolveRegimenCombustible();

  /// Regla determinística de retrocompatibilidad para `regimenCombustible` (`CNT-005`):
  /// 1. Si `regimenCombustible` está informado y es válido, se respeta.
  /// 2. Si `destinoCombustible == 'AUXILIAR'` → `'AUXILIAR_GENSET'` (Ley 18.502 / D.S. 311).
  /// 3. Si el vehículo asociado es liviano (`PBV < 3.860 kg`) → `'VEHICULO_LIVIANO_LT_3860'`.
  /// 4. En otro caso → `'CAMION_PBV_GE_3860'` (Ley 19.764).
  String resolveRegimenCombustible({VehicleModel? vehicle}) {
    if (regimenCombustible != null &&
        regimenesCombustibleValidos.contains(regimenCombustible)) {
      return regimenCombustible!;
    }
    if (destinoCombustible?.trim().toUpperCase() == 'AUXILIAR') {
      return regimenAuxiliarGenset;
    }
    if (isLightVehicleForIepd(vehicle)) {
      return regimenVehiculoLiviano;
    }
    return regimenCamion;
  }

  Map<String, dynamic> toMap() {
    return {
      'idEmpresa': idEmpresa,
      'idChofer': idChofer,
      'idJornada': idJornada,
      'tripId': tripId,
      'amount': amount,
      'type': type,
      'litros': litros,
      'date': date.toIso8601String(),
      'description': description,
      'status': status,
      'vehicleId': vehicleId,
      if (vehicleDocId != null && vehicleDocId!.trim().isNotEmpty)
        'vehicleDocId': vehicleDocId!.trim(),
      'destinoCombustible': destinoCombustible,
      'isFullTank': isFullTank,
      'odometerAtFill': odometerAtFill,
      'horometroAtFill': horometroAtFill,
      'kmRecorridosTramo': kmRecorridosTramo,
      'rendimientoTramo': rendimientoTramo,
      'litrosCargasIntermedias': litrosCargasIntermedias,
      'onboardComputerL100km': onboardComputerL100km,
      'variacionComputadorPct': variacionComputadorPct,
      'isExento': isExento,
      'customIva': customIva,
      if (tipoDocumento != null) 'tipoDocumento': tipoDocumento,
      if (regimenCombustible != null) 'regimenCombustible': regimenCombustible,
      if (iepdFactura != null) 'iepdFactura': iepdFactura,
      if (peajeFingerprint != null && peajeFingerprint!.trim().isNotEmpty)
        'peajeFingerprint': peajeFingerprint!.trim(),
      if (creadoDesdeWeb) 'creadoDesdeWeb': true,
      if (creadoPorAdminUid != null && creadoPorAdminUid!.trim().isNotEmpty)
        'creadoPorAdminUid': creadoPorAdminUid!.trim(),
      if (payment != null) ...payment!.toFlatMap(),
    };
  }

  factory ExpenseModel.fromMap(Map<String, dynamic> map, String documentId) {
    final typeStr = (map['type'] ?? '').toString();
    final typeLower = typeStr.trim().toLowerCase();
    final rawTipoDoc = map['tipoDocumento']?.toString().trim();
    final validTipoDoc =
        (rawTipoDoc != null && tiposDocumentoValidos.contains(rawTipoDoc))
            ? rawTipoDoc
            : null;
    final rawRegimen = map['regimenCombustible']?.toString().trim();
    final validRegimen =
        (rawRegimen != null && regimenesCombustibleValidos.contains(rawRegimen))
            ? rawRegimen
            : null;

    // CNT-003: 'Seguro' es AFECTO por defecto (D.L. 825); solo Peaje/Sueldo/Arriendo son exentos por defecto.
    final bool resolvedIsExento = map['isExento'] as bool? ??
        (validTipoDoc != null
            ? isExentoForTipoDocumento(validTipoDoc)
            : (typeLower == 'peaje' ||
                isSueldoCategory(typeStr) ||
                typeLower.contains('arriendo')));

    return ExpenseModel(
      id: documentId,
      idEmpresa: map['idEmpresa'] ?? '',
      idChofer: map['idChofer'] ?? '',
      idJornada: map['idJornada'] ?? '',
      tripId: map['tripId'],
      amount: map['amount']?.toDouble() ?? 0.0,
      type: typeStr,
      litros: map['litros']?.toDouble(),
      date: TmsBackbone.parseDate(map['date']),
      description: map['description'] ?? '',
      status: map['status'] ?? 'Pendiente',
      vehicleId: map['vehicleId'],
      vehicleDocId: (map['vehicleDocId'] as String?)?.trim().isNotEmpty == true
          ? (map['vehicleDocId'] as String).trim()
          : null,
      destinoCombustible: map['destinoCombustible'] ?? 'CAMION',
      isFullTank: map['isFullTank'] as bool? ?? false,
      odometerAtFill: (map['odometerAtFill'] as num?)?.toDouble(),
      horometroAtFill: (map['horometroAtFill'] as num?)?.toDouble(),
      kmRecorridosTramo: (map['kmRecorridosTramo'] as num?)?.toDouble(),
      rendimientoTramo: (map['rendimientoTramo'] as num?)?.toDouble(),
      litrosCargasIntermedias: (map['litrosCargasIntermedias'] as num?)?.toDouble(),
      onboardComputerL100km: (map['onboardComputerL100km'] as num?)?.toDouble(),
      variacionComputadorPct: (map['variacionComputadorPct'] as num?)?.toDouble(),
      isExento: resolvedIsExento,
      customIva: (map['customIva'] as num?)?.toDouble(),
      tipoDocumento: validTipoDoc,
      regimenCombustible: validRegimen,
      iepdFactura: (map['iepdFactura'] as num?)?.toDouble(),
      peajeFingerprint: (map['peajeFingerprint'] as String?)?.trim().isNotEmpty == true
          ? (map['peajeFingerprint'] as String).trim()
          : null,
      creadoDesdeWeb: map['creadoDesdeWeb'] == true,
      creadoPorAdminUid: (map['creadoPorAdminUid'] as String?)?.trim().isNotEmpty == true
          ? (map['creadoPorAdminUid'] as String).trim()
          : null,
      payment: PaymentRecord.fromFlatMapOrNull(map),
    );
  }

  ExpenseModel copyWith({
    String? id,
    String? idEmpresa,
    String? idChofer,
    String? idJornada,
    String? tripId,
    double? amount,
    String? type,
    double? litros,
    DateTime? date,
    String? description,
    String? status,
    String? vehicleId,
    String? vehicleDocId,
    bool clearVehicleDocId = false,
    String? destinoCombustible,
    bool? isFullTank,
    double? odometerAtFill,
    double? horometroAtFill,
    double? kmRecorridosTramo,
    double? rendimientoTramo,
    double? litrosCargasIntermedias,
    double? onboardComputerL100km,
    double? variacionComputadorPct,
    bool? isExento,
    double? customIva,
    bool clearCustomIva = false,
    String? tipoDocumento,
    String? regimenCombustible,
    bool clearRegimenCombustible = false,
    double? iepdFactura,
    bool clearIepdFactura = false,
    String? peajeFingerprint,
    bool clearPeajeFingerprint = false,
    bool? creadoDesdeWeb,
    String? creadoPorAdminUid,
    PaymentRecord? payment,
    bool clearVehicleId = false,
    bool clearTripId = false,
  }) {
    return ExpenseModel(
      id: id ?? this.id,
      idEmpresa: idEmpresa ?? this.idEmpresa,
      idChofer: idChofer ?? this.idChofer,
      idJornada: idJornada ?? this.idJornada,
      tripId: clearTripId ? null : (tripId ?? this.tripId),
      amount: amount ?? this.amount,
      type: type ?? this.type,
      litros: litros ?? this.litros,
      date: date ?? this.date,
      description: description ?? this.description,
      status: status ?? this.status,
      vehicleId: clearVehicleId ? null : (vehicleId ?? this.vehicleId),
      vehicleDocId: clearVehicleDocId ? null : (vehicleDocId ?? this.vehicleDocId),
      destinoCombustible: destinoCombustible ?? this.destinoCombustible,
      isFullTank: isFullTank ?? this.isFullTank,
      odometerAtFill: odometerAtFill ?? this.odometerAtFill,
      horometroAtFill: horometroAtFill ?? this.horometroAtFill,
      kmRecorridosTramo: kmRecorridosTramo ?? this.kmRecorridosTramo,
      rendimientoTramo: rendimientoTramo ?? this.rendimientoTramo,
      litrosCargasIntermedias: litrosCargasIntermedias ?? this.litrosCargasIntermedias,
      onboardComputerL100km: onboardComputerL100km ?? this.onboardComputerL100km,
      variacionComputadorPct: variacionComputadorPct ?? this.variacionComputadorPct,
      isExento: isExento ?? this.isExento,
      customIva: clearCustomIva ? null : (customIva ?? this.customIva),
      tipoDocumento: tipoDocumento ?? this.tipoDocumento,
      regimenCombustible: clearRegimenCombustible
          ? null
          : (regimenCombustible ?? this.regimenCombustible),
      iepdFactura: clearIepdFactura ? null : (iepdFactura ?? this.iepdFactura),
      peajeFingerprint: clearPeajeFingerprint ? null : (peajeFingerprint ?? this.peajeFingerprint),
      creadoDesdeWeb: creadoDesdeWeb ?? this.creadoDesdeWeb,
      creadoPorAdminUid: creadoPorAdminUid ?? this.creadoPorAdminUid,
      payment: payment ?? this.payment,
    );
  }
}
