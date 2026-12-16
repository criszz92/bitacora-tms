import 'dart:math' as math;
import '../../../admin/domain/models/client_tariff_model.dart';
import '../models/vehicle_model.dart';
import '../models/vehicle_spec_catalog.dart';

class MopCombinationResult {
  final String codigoMop;
  final String patronEjes;
  final int totalEjes;
  final String detalleTopesEjes;
  final double pbvMaxTon;
  final double? topeEjesRamplaTon;
  final double? taraConjuntoTon;
  final double taraContenedorAplicadaTon;
  final double taraGensetTon;
  final double margenCombustibleTon;
  final double? taraOperacionalTotalTon;
  final double? cargaUtilLegalTon;
  final double? pbvEstimadoTon;
  final double? excesoPesoTon;
  final String pesoTipo; // 'neto' | 'vgm'
  final String? tipoContenedor;
  final String estadoCumplimiento; // 'CUMPLE' | 'SOBREPESO' | 'FICHA_INCOMPLETA'
  final bool fichaIncompleta;
  final bool bloqueante;
  final bool requiereAcreditarSeparacion240m;
  final List<String> advertenciasFichaIncompleta;
  final List<String> advertenciasSobrepeso;
  final List<String> advertenciasRequisitosTramo;

  const MopCombinationResult({
    required this.codigoMop,
    required this.patronEjes,
    required this.totalEjes,
    required this.detalleTopesEjes,
    required this.pbvMaxTon,
    this.topeEjesRamplaTon,
    this.taraConjuntoTon,
    this.taraContenedorAplicadaTon = 0.0,
    this.taraGensetTon = 0.0,
    this.margenCombustibleTon = MopComplianceService.defaultFuelMarginTon,
    this.taraOperacionalTotalTon,
    this.cargaUtilLegalTon,
    this.pbvEstimadoTon,
    this.excesoPesoTon,
    this.pesoTipo = MopComplianceService.pesoTipoNeto,
    this.tipoContenedor,
    this.estadoCumplimiento = MopComplianceService.estadoCumple,
    this.fichaIncompleta = false,
    this.bloqueante = false,
    this.requiereAcreditarSeparacion240m = false,
    this.advertenciasFichaIncompleta = const [],
    this.advertenciasSobrepeso = const [],
    this.advertenciasRequisitosTramo = const [],
  });

  bool get tieneSobrepeso => advertenciasSobrepeso.isNotEmpty;
  bool get tieneIncumplimientoTramo => advertenciasRequisitosTramo.isNotEmpty;
  bool get tieneFichaIncompleta => fichaIncompleta || advertenciasFichaIncompleta.isNotEmpty;
  bool get cumpleMop =>
      estadoCumplimiento == MopComplianceService.estadoCumple &&
      !tieneFichaIncompleta &&
      !tieneSobrepeso;

  List<String> get todasAdvertencias => [
        ...advertenciasFichaIncompleta,
        ...advertenciasSobrepeso,
        ...advertenciasRequisitosTramo,
      ];
}

/// Motor normativo MOP Chile (D.S. N° 158/1980 · Vialidad) para cálculo de conjuntos,
/// PBV máximo legal, tara de contenedor (Neto vs VGM), Genset, combustible operacional
/// y validación de configuraciones de ejes y requisitos de tramo (`CNT-029`, `CNT-030`, `CNT-041`).
class MopComplianceService {
  static const double _topeLegalAbsolutoTon = 45.0;
  static const double topeRigido8x4Ton = 32.0;
  static const double defaultFuelMarginTon = VehicleSpecCatalog.margenCombustibleOperacionalTon;
  static const double defaultGensetTareTon = VehicleSpecCatalog.taraGensetEstandarTon;

  static const String pesoTipoNeto = 'neto';
  static const String pesoTipoVgm = 'vgm';

  static const String estadoCumple = 'CUMPLE';
  static const String estadoSobrepeso = 'SOBREPESO';
  static const String estadoFichaIncompleta = 'FICHA_INCOMPLETA';

  /// Indica si el tipo de contenedor corresponde a una unidad refrigerada (Reefer).
  static bool isReeferContainer(String? tipoContenedor) {
    final norm = (tipoContenedor ?? '').trim().toLowerCase();
    if (norm.isEmpty) return false;
    return norm.contains('reefer') || norm.contains('frigo') || norm.contains('rf');
  }

  /// Resuelve la tara estándar en toneladas del contenedor vacío según su tipo (`CNT-029`).
  static double resolveContainerTareTon(String? tipoContenedor) {
    final raw = (tipoContenedor ?? '').trim();
    if (raw.isEmpty) return 0.0;

    final exact = VehicleSpecCatalog.tarasContenedorTon[raw];
    if (exact != null) return exact;

    final norm = raw.toLowerCase();
    if (norm == 'ninguno' || norm == 'sin contenedor' || norm == 'carga_general') {
      return 0.0;
    }

    final isReefer = isReeferContainer(raw);
    final isDouble20 = norm.contains('2×20') || norm.contains('2x20');
    if (isDouble20) {
      return isReefer ? 6.2 : 4.6;
    }
    if (norm.contains('45')) {
      return 4.8;
    }
    if (norm.contains('40')) {
      if (isReefer) {
        return norm.contains('hc') ? 4.8 : 4.7;
      }
      if (norm.contains('hc') || norm.contains('high')) {
        return 3.9;
      }
      return 3.8;
    }
    if (norm.contains('20')) {
      return isReefer ? 3.1 : 2.3;
    }
    return 0.0;
  }

  /// Normaliza `pesoTipo` a `'neto'` o `'vgm'`.
  static String normalizePesoTipo(String? raw) {
    return (raw ?? '').trim().toLowerCase() == pesoTipoVgm ? pesoTipoVgm : pesoTipoNeto;
  }

  static MopCombinationResult evaluate({
    required VehicleModel tracto,
    VehicleModel? rampla,
    double? pesoCargaTon,
    String pesoTipo = pesoTipoNeto,
    String? tipoContenedor,
    bool? incluyeGenset,
    double? taraContenedorOverrideTon,
    double? taraGensetOverrideTon,
    double margenCombustibleTon = defaultFuelMarginTon,
    ContractedRouteTariff? tramo,
  }) {
    final normalizedPesoTipo = normalizePesoTipo(pesoTipo);
    final cleanTipoContenedor = (tipoContenedor ?? '').trim().isNotEmpty ? tipoContenedor!.trim() : null;

    final traccion = (tracto.configuracionTraccion ?? '').trim().toLowerCase();
    final rodadoApoyo = (tracto.especificacionesTecnicas['rodadoEjeApoyo'] ?? '').toString().toLowerCase();
    final is4x2 = traccion == '4x2';
    final is6x2Simple = traccion == '6x2' && rodadoApoyo.contains('simple');
    final is6x4Or6x2Doble = traccion == '6x4' || (traccion == '6x2' && !is6x2Simple);
    final is8x4 = traccion == '8x4';
    final hasValidTractoConfig = is4x2 || is6x2Simple || is6x4Or6x2Doble || is8x4;

    final advertenciasFichaIncompleta = <String>[];
    final advertenciasSobrepeso = <String>[];
    final advertenciasRequisitos = <String>[];

    if (!hasValidTractoConfig) {
      advertenciasFichaIncompleta.add(
        'FICHA_INCOMPLETA (bloqueante): El motorizado ${tracto.patente} no declara una tracción MOP válida (4x2, 6x2, 6x4 u 8x4).',
      );
    }

    // Resolución estricta de ejes de rampla (SIN fallback permisivo a 3RD / 25 t)
    final ramplaSpec = _resolveRamplaMopSpec(rampla);
    final bool hasValidRamplaConfig = rampla == null || ramplaSpec != null;
    bool requiereAcreditarSeparacion240m = false;

    if (rampla != null && !hasValidRamplaConfig) {
      final rawDeclared = rampla.especificacionesTecnicas['configuracionEjesMop']?.toString().trim();
      advertenciasFichaIncompleta.add(
        'FICHA_INCOMPLETA (bloqueante): El semirremolque ${rampla.patente} '
        '${rawDeclared == null || rawDeclared.isEmpty ? 'no tiene configuracionEjesMop configurada' : 'declara configuracionEjesMop desconocida ("$rawDeclared")'}.',
      );
    }

    String codigoMop;
    String patronEjes;
    int totalEjes;
    String detalleTopes;
    double pbvMax;
    double? topeEjesRamplaTon;
    final String ramplaMopKey = ramplaSpec?.canonicalKey ?? '';

    if (!hasValidTractoConfig || !hasValidRamplaConfig) {
      codigoMop = estadoFichaIncompleta;
      patronEjes = 'SIN DEFINIR';
      totalEjes = (tracto.cantidadEjes ?? 0) + (rampla?.cantidadEjes ?? 0);
      detalleTopes = 'Configuración de ejes MOP incompleta';
      pbvMax = 0.0;
      topeEjesRamplaTon = ramplaSpec?.topeTon;
    } else if (rampla == null) {
      if (is8x4) {
        codigoMop = 'Motorizado 4E (8x4)';
        patronEjes = '2RS/2RD';
        totalEjes = 4;
        detalleTopes = '14 + 18 t';
        pbvMax = topeRigido8x4Ton;
      } else if (is6x4Or6x2Doble) {
        codigoMop = 'Motorizado 3E';
        patronEjes = 'RS/2RD';
        totalEjes = 3;
        detalleTopes = '7 + 18 t';
        pbvMax = 25.0;
      } else if (is6x2Simple) {
        codigoMop = 'Motorizado 3E (RSRD)';
        patronEjes = 'RS/RSRD';
        totalEjes = 3;
        detalleTopes = '7 + 16 t';
        pbvMax = 23.0;
      } else {
        // is4x2 explícito
        codigoMop = 'Motorizado 2E';
        patronEjes = 'RS/RD';
        totalEjes = 2;
        detalleTopes = '7 + 11 t';
        pbvMax = 18.0;
      }
    } else {
      final spec = ramplaSpec!;
      topeEjesRamplaTon = spec.topeTon;
      requiereAcreditarSeparacion240m = spec.requiereAcreditarSeparacion240m;
      if (spec.advertenciaSeparacion != null) {
        advertenciasRequisitos.add(spec.advertenciaSeparacion!);
      }

      // Topes base D.S. 158 preservados (CNT-041): 690, 692, 510, 630, 590, 520, 420
      if (is6x4Or6x2Doble && ramplaMopKey == '3RD') {
        codigoMop = 'Tipo 690';
        patronEjes = 'RS/2RD/3RD';
        totalEjes = 6;
        detalleTopes = '7 + 18 + 25 t';
        pbvMax = _topeLegalAbsolutoTon;
      } else if (is6x2Simple && ramplaMopKey == '3RD') {
        codigoMop = 'Tipo 692';
        patronEjes = 'RS/RSRD/3RD';
        totalEjes = 6;
        detalleTopes = '7 + 16 + 25 t';
        pbvMax = _topeLegalAbsolutoTon;
      } else if (is4x2 && ramplaMopKey == 'RD_2RD') {
        totalEjes = 5;
        if (!spec.requiereAcreditarSeparacion240m) {
          codigoMop = 'Tipo 510';
          patronEjes = 'RS/RD/RD/2RD';
          detalleTopes = '7 + 11 + 11 + 18 t';
          pbvMax = _topeLegalAbsolutoTon;
        } else {
          // Sin separación > 2,40 m acreditada aplica tope conservador de trídem 25 t
          codigoMop = 'Tipo 510 (sin >2,40 m · conservador)';
          patronEjes = 'RS/RD/3RD*';
          detalleTopes = '7 + 11 + 25 t';
          pbvMax = 43.0;
        }
      } else if (is6x4Or6x2Doble && ramplaMopKey == 'RD_2RD') {
        totalEjes = 6;
        if (!spec.requiereAcreditarSeparacion240m) {
          codigoMop = 'Tipo 630';
          patronEjes = 'RS/2RD/RD/2RD';
          detalleTopes = '7 + 18 + 11 + 18 t';
          pbvMax = _topeLegalAbsolutoTon;
        } else {
          codigoMop = 'Tipo 630 (sin >2,40 m · conservador)';
          patronEjes = 'RS/2RD/3RD*';
          detalleTopes = '7 + 18 + 25 t';
          pbvMax = _topeLegalAbsolutoTon;
        }
      } else if (is4x2 && ramplaMopKey == '3RD') {
        codigoMop = 'Tipo 590';
        patronEjes = 'RS/RD/3RD';
        totalEjes = 5;
        detalleTopes = '7 + 11 + 25 t';
        pbvMax = 43.0;
      } else if (is6x4Or6x2Doble && ramplaMopKey == '2RD') {
        codigoMop = 'Tipo 520';
        patronEjes = 'RS/2RD/2RD';
        totalEjes = 5;
        detalleTopes = '7 + 18 + 18 t';
        pbvMax = 43.0;
      } else if (is4x2 && ramplaMopKey == '2RD') {
        codigoMop = 'Tipo 420';
        patronEjes = 'RS/RD/2RD';
        totalEjes = 4;
        detalleTopes = '7 + 11 + 18 t';
        pbvMax = 36.0;
      } else {
        // Combinaciones válidas y explícitas (2RS, 3RS, 2RS+RD, RS+2RD, RD_RD, RD, RS, 8x4 + carro)
        final (tractoAxes, tractoTope, tractoStr, tractoPat) = is8x4
            ? (4, topeRigido8x4Ton, '14 + 18', '2RS/2RD')
            : is4x2
                ? (2, 18.0, '7 + 11', 'RS/RD')
                : is6x2Simple
                    ? (3, 23.0, '7 + 16', 'RS/RSRD')
                    : (3, 25.0, '7 + 18', 'RS/2RD');

        totalEjes = tractoAxes + spec.ejes;
        codigoMop = 'Conjunto ${totalEjes}E';
        patronEjes = '$tractoPat/${spec.patron}';
        detalleTopes = '$tractoStr + ${spec.detalleTope} t';
        pbvMax = math.min(_topeLegalAbsolutoTon, tractoTope + spec.topeTon);
      }
    }

    // Validación obligatoria de taraKg (CNT-029): jamás asumir tara = 0 kg
    final tractoTara = tracto.taraKg;
    final ramplaTara = rampla?.taraKg;
    final bool missingTractoTara = tractoTara == null || tractoTara <= 0;
    final bool missingRamplaTara = rampla != null && (ramplaTara == null || ramplaTara <= 0);

    if (missingTractoTara) {
      advertenciasFichaIncompleta.add(
        'FICHA_INCOMPLETA (bloqueante): Falta registrar taraKg (> 0) del motorizado ${tracto.patente} para certificar peso MOP.',
      );
    }
    if (missingRamplaTara) {
      advertenciasFichaIncompleta.add(
        'FICHA_INCOMPLETA (bloqueante): Falta registrar taraKg (> 0) del semirremolque ${rampla.patente} para certificar peso MOP.',
      );
    }

    // Tara de contenedor (solo en Peso Neto; en VGM ya viene incluida en el peso declarado)
    final double taraContenedorEstandar = taraContenedorOverrideTon != null
        ? math.max(0.0, taraContenedorOverrideTon)
        : resolveContainerTareTon(cleanTipoContenedor);
    final double taraContenedorAplicada =
        normalizedPesoTipo == pesoTipoVgm ? 0.0 : taraContenedorEstandar;

    // Genset desmontable (aplica aparte incluso en modo VGM cuando corresponde)
    final bool effectiveIncluyeGenset = incluyeGenset ?? isReeferContainer(cleanTipoContenedor);
    final double taraGensetTon = effectiveIncluyeGenset
        ? math.max(0.0, taraGensetOverrideTon ?? defaultGensetTareTon)
        : 0.0;

    // Margen operacional de combustible y fluidos (~0,5 t / 500 kg)
    final double safeFuelMarginTon = math.max(0.0, margenCombustibleTon);

    // Cálculo de Tara Vehicular, Tara Operacional Total y Carga Útil Legal
    double? taraConjuntoTon;
    double? taraOperacionalTotalTon;
    double? cargaUtilLegalTon;
    if (!missingTractoTara && !missingRamplaTara) {
      taraConjuntoTon = (tractoTara + (ramplaTara ?? 0.0)) / 1000.0;
      taraOperacionalTotalTon =
          taraConjuntoTon + taraContenedorAplicada + taraGensetTon + safeFuelMarginTon;
      if (pbvMax > 0) {
        cargaUtilLegalTon = math.max(0.0, pbvMax - taraOperacionalTotalTon);
      }
    }

    // Validación de Sobrepeso MOP D.S. 158
    double? pbvEstimadoTon;
    double? excesoPesoTon;
    if (pesoCargaTon != null && pesoCargaTon > 0) {
      if (taraOperacionalTotalTon != null) {
        pbvEstimadoTon = taraOperacionalTotalTon + pesoCargaTon;
        if (pbvMax > 0 && pbvEstimadoTon > pbvMax + 0.01) {
          excesoPesoTon = pbvEstimadoTon - pbvMax;
          final modoLabel = normalizedPesoTipo == pesoTipoVgm ? 'VGM' : 'Peso Neto';
          final extras = <String>[
            'tara veh. ${taraConjuntoTon!.toStringAsFixed(1)} t',
            if (taraContenedorAplicada > 0) 'cont. ${taraContenedorAplicada.toStringAsFixed(1)} t',
            if (taraGensetTon > 0) 'Genset ${taraGensetTon.toStringAsFixed(1)} t',
            if (safeFuelMarginTon > 0) 'comb. ${safeFuelMarginTon.toStringAsFixed(1)} t',
            '$modoLabel ${pesoCargaTon.toStringAsFixed(1)} t',
          ].join(' + ');
          advertenciasSobrepeso.add(
            'Sobrepeso MOP D.S. 158: PBV estimado ${pbvEstimadoTon.toStringAsFixed(1)} t ($extras) '
            'excede en +${excesoPesoTon.toStringAsFixed(1)} t el tope legal de ${pbvMax.toStringAsFixed(1)} t '
            '($codigoMop · requiere permiso de sobrepeso Vialidad).',
          );
        }
      } else if (pbvMax > 0 && pesoCargaTon > pbvMax + 0.01) {
        excesoPesoTon = pesoCargaTon - pbvMax;
        advertenciasSobrepeso.add(
          'Sobrepeso MOP D.S. 158: solo la carga declarada (${pesoCargaTon.toStringAsFixed(1)} t) '
          'ya excede el tope PBV de ${pbvMax.toStringAsFixed(1)} t ($codigoMop) y falta taraKg en ficha.',
        );
      }
    }

    // Compatibilidad de configuracionesContenedor de la rampla con el tipo de contenedor despachado (CNT-030)
    if (rampla != null && cleanTipoContenedor != null) {
      _validateDispatchedContainerCompatibility(
        rampla: rampla,
        tipoContenedor: cleanTipoContenedor,
        incluyeGenset: effectiveIncluyeGenset,
        advertencias: advertenciasRequisitos,
      );
    }

    // Validación de Requisitos del Tramo Contratado
    if (tramo != null) {
      if (tramo.traccionRequerida != null &&
          tramo.traccionRequerida!.isNotEmpty &&
          tramo.traccionRequerida != 'Cualquiera') {
        final req = tramo.traccionRequerida!;
        final ok = switch (req) {
          'Solo 6x4' => traccion == '6x4',
          '6x2 / 6x4' => traccion == '6x2' || traccion == '6x4',
          '4x2' => traccion == '4x2',
          '8x4' => traccion == '8x4',
          _ => true,
        };
        if (!ok) {
          advertenciasRequisitos.add(
            'Requisito tramo: exige tracción "$req" y el tracto ${tracto.patente} declara "${tracto.configuracionTraccion ?? 'sin definir'}".',
          );
        }
      }

      if (tramo.subtipoRamplaRequerido != null && tramo.subtipoRamplaRequerido!.isNotEmpty) {
        final reqSub = VehicleSpecCatalog.normalizeRamplaSubtype(tramo.subtipoRamplaRequerido);
        if (rampla == null) {
          advertenciasRequisitos.add('Requisito tramo: requiere rampla tipo "$reqSub".');
        } else {
          final actualSub = VehicleSpecCatalog.normalizeRamplaSubtype(rampla.subtipoRampla);
          if (actualSub != reqSub) {
            advertenciasRequisitos.add(
              'Requisito tramo: exige rampla "$reqSub" y ${rampla.patente} es "$actualSub".',
            );
          }
        }
      }

      if (tramo.ejesRamplaRequeridos != null && tramo.ejesRamplaRequeridos!.isNotEmpty) {
        final reqEjes = VehicleSpecCatalog.normalizeMopTrailerCode(tramo.ejesRamplaRequeridos);
        if (rampla == null) {
          advertenciasRequisitos.add(
            'Requisito tramo: requiere configuración de ejes MOP "${tramo.ejesRamplaRequeridos}" en rampla.',
          );
        } else if (ramplaMopKey != reqEjes) {
          advertenciasRequisitos.add(
            'Requisito tramo: exige ejes MOP "${tramo.ejesRamplaRequeridos}" y ${rampla.patente} declara "${ramplaMopKey.isEmpty ? 'sin definir' : ramplaMopKey}".',
          );
        }
      }

      if (tramo.capacidadContenedorRequerida != null && tramo.capacidadContenedorRequerida!.isNotEmpty) {
        final reqCap = tramo.capacidadContenedorRequerida!;
        if (rampla == null) {
          advertenciasRequisitos.add('Requisito tramo: requiere rampla apta para contenedor $reqCap.');
        } else {
          // CNT-030: lee configuracionesContenedor + retrocompatibilidad con capacidadesContenedor
          final caps = VehicleSpecCatalog.getContainerConfigs(rampla.especificacionesTecnicas);
          if (!caps.contains(reqCap)) {
            advertenciasRequisitos.add(
              'Requisito tramo: exige capacidad $reqCap y ${rampla.patente} declara ${caps.isEmpty ? 'sin configurar' : caps.join(', ')}.',
            );
          }
        }
      }
    }

    final bool fichaIncompleta = advertenciasFichaIncompleta.isNotEmpty;
    final String estadoCumplimiento = fichaIncompleta
        ? estadoFichaIncompleta
        : (advertenciasSobrepeso.isNotEmpty ? estadoSobrepeso : estadoCumple);

    return MopCombinationResult(
      codigoMop: codigoMop,
      patronEjes: patronEjes,
      totalEjes: totalEjes,
      detalleTopesEjes: detalleTopes,
      pbvMaxTon: pbvMax,
      topeEjesRamplaTon: topeEjesRamplaTon,
      taraConjuntoTon: taraConjuntoTon,
      taraContenedorAplicadaTon: taraContenedorAplicada,
      taraGensetTon: taraGensetTon,
      margenCombustibleTon: safeFuelMarginTon,
      taraOperacionalTotalTon: taraOperacionalTotalTon,
      cargaUtilLegalTon: cargaUtilLegalTon,
      pbvEstimadoTon: pbvEstimadoTon,
      excesoPesoTon: excesoPesoTon,
      pesoTipo: normalizedPesoTipo,
      tipoContenedor: cleanTipoContenedor,
      estadoCumplimiento: estadoCumplimiento,
      fichaIncompleta: fichaIncompleta,
      bloqueante: fichaIncompleta,
      requiereAcreditarSeparacion240m: requiereAcreditarSeparacion240m,
      advertenciasFichaIncompleta: advertenciasFichaIncompleta,
      advertenciasSobrepeso: advertenciasSobrepeso,
      advertenciasRequisitosTramo: advertenciasRequisitos,
    );
  }

  static void _validateDispatchedContainerCompatibility({
    required VehicleModel rampla,
    required String tipoContenedor,
    required bool incluyeGenset,
    required List<String> advertencias,
  }) {
    final norm = tipoContenedor.trim().toUpperCase();
    if (norm.isEmpty || norm == 'NINGUNO' || norm == 'SIN CONTENEDOR') return;

    final sub = VehicleSpecCatalog.normalizeRamplaSubtype(rampla.subtipoRampla);
    final specs = rampla.especificacionesTecnicas;

    if (sub != 'Portacontenedor' && sub != 'Plana / Abierta') {
      advertencias.add(
        'Incompatibilidad equipo: ${rampla.patente} ($sub) no es apta para contenedor $tipoContenedor.',
      );
      return;
    }

    if (sub == 'Plana / Abierta' && specs['pinasTwistLocks'] != true) {
      advertencias.add(
        'Incompatibilidad equipo: La rampla plana ${rampla.patente} no declara Piñas / Twist-locks para $tipoContenedor.',
      );
    }

    final configs = VehicleSpecCatalog.getContainerConfigs(specs);
    if (configs.isNotEmpty) {
      final normConfigs = configs.map((c) => c.toUpperCase()).toList();
      final isDouble20 = norm.contains('2×20') || norm.contains('2X20');
      final is45 = norm.contains('45');
      final is40 = norm.contains('40');
      final is20 = norm.contains('20') && !isDouble20;

      bool supported = true;
      if (isDouble20) {
        supported = normConfigs.any((c) => c.contains('2×20') || c.contains('2X20'));
      } else if (is45) {
        supported = normConfigs.any((c) => c.contains('45'));
      } else if (is40) {
        supported = normConfigs.any((c) => c.contains('40') || c.contains('45'));
      } else if (is20) {
        supported = normConfigs.any((c) => c.contains('20'));
      }

      if (!supported) {
        advertencias.add(
          'Incompatibilidad contenedor: ${rampla.patente} solo soporta [${configs.join(', ')}] y no es compatible con $tipoContenedor.',
        );
      }
    }

    final needsReeferSupport = isReeferContainer(tipoContenedor) || incluyeGenset;
    if (needsReeferSupport &&
        !rampla.tieneEquipoAuxiliar &&
        specs['soporteReeferGenset'] == false) {
      advertencias.add(
        'Incompatibilidad Reefer/Genset: ${rampla.patente} declara soporteReeferGenset deshabilitado para $tipoContenedor.',
      );
    } else if (needsReeferSupport &&
        configs.isNotEmpty &&
        !rampla.tieneEquipoAuxiliar &&
        specs['soporteReeferGenset'] != true) {
      advertencias.add(
        'Incompatibilidad Reefer/Genset: ${rampla.patente} no declara soporte Reefer/Genset para $tipoContenedor.',
      );
    }
  }

  static _RamplaMopSpec? _resolveRamplaMopSpec(VehicleModel? rampla) {
    if (rampla == null) return null;
    final specs = rampla.especificacionesTecnicas;
    final raw = specs['configuracionEjesMop']?.toString().trim();
    if (raw == null || raw.isEmpty) return null;

    final key = VehicleSpecCatalog.normalizeMopTrailerCode(raw);
    final bool hasSepGt240 = specs['separacionEjesMayor240m'] == true ||
        ((specs['separacionEjesM'] as num?)?.toDouble() ?? 0.0) > 2.40;
    final bool explicitlySepLe240 = specs['separacionEjesMayor240m'] == false ||
        (specs['separacionEjesM'] is num && (specs['separacionEjesM'] as num).toDouble() <= 2.40);

    switch (key) {
      case '3RD':
        return const _RamplaMopSpec(
          canonicalKey: '3RD',
          ejes: 3,
          topeTon: 25.0,
          detalleTope: '25',
          patron: '3RD',
        );
      case 'RSRDRD':
        return const _RamplaMopSpec(
          canonicalKey: 'RSRDRD',
          ejes: 3,
          topeTon: 23.0,
          detalleTope: '23',
          patron: 'RS+2RD',
        );
      case '2RS+RD':
        return const _RamplaMopSpec(
          canonicalKey: '2RS+RD',
          ejes: 3,
          topeTon: 21.0,
          detalleTope: '21',
          patron: '2RS+RD',
        );
      case '3RS':
        return const _RamplaMopSpec(
          canonicalKey: '3RS',
          ejes: 3,
          topeTon: 19.0,
          detalleTope: '19',
          patron: '3RS',
        );
      case 'RD_2RD':
        if (hasSepGt240) {
          return const _RamplaMopSpec(
            canonicalKey: 'RD_2RD',
            ejes: 3,
            topeTon: 29.0,
            detalleTope: '11 + 18',
            patron: 'RD/2RD',
          );
        }
        return _RamplaMopSpec(
          canonicalKey: 'RD_2RD',
          ejes: 3,
          topeTon: 25.0,
          detalleTope: '25',
          patron: '3RD*',
          requiereAcreditarSeparacion240m: true,
          advertenciaSeparacion:
              'RD_2RD sin separación > 2,40 m acreditada en ${rampla.patente}: D.S. 158 exige acreditar distancia > 2,40 m para 29 t (11+18 t); se aplica tope conservador de 25 t.',
        );
      case '2RD':
        return const _RamplaMopSpec(
          canonicalKey: '2RD',
          ejes: 2,
          topeTon: 18.0,
          detalleTope: '18',
          patron: '2RD',
        );
      case '2RS':
        return const _RamplaMopSpec(
          canonicalKey: '2RS',
          ejes: 2,
          topeTon: 14.0,
          detalleTope: '14',
          patron: '2RS',
        );
      case 'RD_RD':
        if (explicitlySepLe240) {
          return _RamplaMopSpec(
            canonicalKey: 'RD_RD',
            ejes: 2,
            topeTon: 18.0,
            detalleTope: '18',
            patron: '2RD*',
            requiereAcreditarSeparacion240m: true,
            advertenciaSeparacion:
                'RD_RD con separación <= 2,40 m en ${rampla.patente}: se aplica tope conservador de tándem 18 t en lugar de 22 t (11+11 t).',
          );
        }
        return const _RamplaMopSpec(
          canonicalKey: 'RD_RD',
          ejes: 2,
          topeTon: 22.0,
          detalleTope: '11 + 11',
          patron: 'RD/RD',
        );
      case 'RD':
        return const _RamplaMopSpec(
          canonicalKey: 'RD',
          ejes: 1,
          topeTon: 11.0,
          detalleTope: '11',
          patron: 'RD',
        );
      case 'RS':
        return const _RamplaMopSpec(
          canonicalKey: 'RS',
          ejes: 1,
          topeTon: 7.0,
          detalleTope: '7',
          patron: 'RS',
        );
      default:
        return null;
    }
  }
}

class _RamplaMopSpec {
  final String canonicalKey;
  final int ejes;
  final double topeTon;
  final String detalleTope;
  final String patron;
  final bool requiereAcreditarSeparacion240m;
  final String? advertenciaSeparacion;

  const _RamplaMopSpec({
    required this.canonicalKey,
    required this.ejes,
    required this.topeTon,
    required this.detalleTope,
    required this.patron,
    this.requiereAcreditarSeparacion240m = false,
    this.advertenciaSeparacion,
  });
}
