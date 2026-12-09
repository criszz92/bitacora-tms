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
  final double? taraConjuntoTon;
  final double? cargaUtilLegalTon;
  final double? pbvEstimadoTon;
  final double? excesoPesoTon;
  final List<String> advertenciasSobrepeso;
  final List<String> advertenciasRequisitosTramo;

  const MopCombinationResult({
    required this.codigoMop,
    required this.patronEjes,
    required this.totalEjes,
    required this.detalleTopesEjes,
    required this.pbvMaxTon,
    this.taraConjuntoTon,
    this.cargaUtilLegalTon,
    this.pbvEstimadoTon,
    this.excesoPesoTon,
    this.advertenciasSobrepeso = const [],
    this.advertenciasRequisitosTramo = const [],
  });

  bool get tieneSobrepeso => advertenciasSobrepeso.isNotEmpty;
  bool get tieneIncumplimientoTramo => advertenciasRequisitosTramo.isNotEmpty;
  List<String> get todasAdvertencias => [
        ...advertenciasSobrepeso,
        ...advertenciasRequisitosTramo,
      ];
}

/// Motor normativo MOP Chile (D.S. N° 158 / Vialidad) para cálculo de conjuntos,
/// PBV máximo legal, carga útil según taras y validación preventiva de requisitos de tramo.
class MopComplianceService {
  static const double _topeLegalAbsolutoTon = 45.0;

  static MopCombinationResult evaluate({
    required VehicleModel tracto,
    VehicleModel? rampla,
    double? pesoCargaTon,
    ContractedRouteTariff? tramo,
  }) {
    final traccion = (tracto.configuracionTraccion ?? '').trim().toLowerCase();
    final rodadoApoyo = (tracto.especificacionesTecnicas['rodadoEjeApoyo'] ?? '').toString().toLowerCase();
    final is6x2Simple = traccion == '6x2' && rodadoApoyo.contains('simple');
    final is6x4Or6x2Doble = traccion == '6x4' || (traccion == '6x2' && !is6x2Simple);
    final is4x2 = traccion == '4x2' || (traccion.isEmpty && (tracto.cantidadEjes ?? 3) == 2);

    final ramplaMop = _resolveRamplaMopKey(rampla);

    late final String codigoMop;
    late final String patronEjes;
    late final int totalEjes;
    late final String detalleTopes;
    late final double pbvMax;

    if (rampla == null) {
      if (is6x4Or6x2Doble) {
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
        codigoMop = 'Motorizado 2E';
        patronEjes = 'RS/RD';
        totalEjes = tracto.cantidadEjes ?? 2;
        detalleTopes = '7 + 11 t';
        pbvMax = 18.0;
      }
    } else if (is6x4Or6x2Doble && ramplaMop == '3RD') {
      codigoMop = 'Tipo 690';
      patronEjes = 'RS/2RD/3RD';
      totalEjes = 6;
      detalleTopes = '7 + 18 + 25 t';
      pbvMax = 45.0;
    } else if (is6x2Simple && ramplaMop == '3RD') {
      codigoMop = 'Tipo 692';
      patronEjes = 'RS/RSRD/3RD';
      totalEjes = 6;
      detalleTopes = '7 + 16 + 25 t';
      pbvMax = 45.0;
    } else if (is4x2 && ramplaMop == 'RD_2RD') {
      codigoMop = 'Tipo 510';
      patronEjes = 'RS/RD/RD/2RD';
      totalEjes = 5;
      detalleTopes = '7 + 11 + 11 + 18 t';
      pbvMax = 45.0;
    } else if (is6x4Or6x2Doble && ramplaMop == 'RD_2RD') {
      codigoMop = 'Tipo 630';
      patronEjes = 'RS/2RD/RD/2RD';
      totalEjes = 6;
      detalleTopes = '7 + 18 + 11 + 18 t';
      pbvMax = 45.0;
    } else if (is4x2 && ramplaMop == '3RD') {
      codigoMop = 'Tipo 590';
      patronEjes = 'RS/RD/3RD';
      totalEjes = 5;
      detalleTopes = '7 + 11 + 25 t';
      pbvMax = 43.0;
    } else if (is6x4Or6x2Doble && ramplaMop == '2RD') {
      codigoMop = 'Tipo 520';
      patronEjes = 'RS/2RD/2RD';
      totalEjes = 5;
      detalleTopes = '7 + 18 + 18 t';
      pbvMax = 43.0;
    } else if (is4x2 && ramplaMop == '2RD') {
      codigoMop = 'Tipo 420';
      patronEjes = 'RS/RD/2RD';
      totalEjes = 4;
      detalleTopes = '7 + 11 + 18 t';
      pbvMax = 36.0;
    } else {
      // Fallback genérico acotado al tope legal de 45.0 t D.S. 158
      final tractoAxes = is4x2 ? 2 : (tracto.cantidadEjes ?? 3);
      final tractoTope = is4x2 ? 18.0 : (is6x2Simple ? 23.0 : 25.0);
      final tractoStr = is4x2 ? '7 + 11' : (is6x2Simple ? '7 + 16' : '7 + 18');
      final tractoPat = is4x2 ? 'RS/RD' : (is6x2Simple ? 'RS/RSRD' : 'RS/2RD');

      final (rAxes, rTope, rStr, rPat) = switch (ramplaMop) {
        '3RD' => (3, 25.0, '25', '3RD'),
        'RSRDRD' => (3, 23.0, '23', 'RSRDRD'),
        'RD_2RD' => (3, 29.0, '11 + 18', 'RD/2RD'),
        '2RD' => (2, 18.0, '18', '2RD'),
        'RD_RD' => (2, 22.0, '11 + 11', 'RD/RD'),
        'RD' => (1, 11.0, '11', 'RD'),
        _ => (rampla.cantidadEjes ?? 3, 25.0, '25', '3RD'),
      };

      totalEjes = tractoAxes + rAxes;
      codigoMop = 'Conjunto ${totalEjes}E';
      patronEjes = '$tractoPat/$rPat';
      detalleTopes = '$tractoStr + $rStr t';
      pbvMax = math.min(_topeLegalAbsolutoTon, tractoTope + rTope);
    }

    // Cálculo de Tara y Carga Útil Legal
    double? taraConjuntoTon;
    double? cargaUtilLegalTon;
    final tractoTara = tracto.taraKg;
    final ramplaTara = rampla?.taraKg;
    if (tractoTara != null && tractoTara > 0 && (rampla == null || (ramplaTara != null && ramplaTara > 0))) {
      taraConjuntoTon = (tractoTara + (ramplaTara ?? 0.0)) / 1000.0;
      cargaUtilLegalTon = math.max(0.0, pbvMax - taraConjuntoTon);
    }

    // Validación de Sobrepeso (Preventiva, NO bloqueante)
    double? pbvEstimadoTon;
    double? excesoPesoTon;
    final advertenciasSobrepeso = <String>[];
    if (pesoCargaTon != null && pesoCargaTon > 0 && taraConjuntoTon != null) {
      pbvEstimadoTon = taraConjuntoTon + pesoCargaTon;
      if (pbvEstimadoTon > pbvMax + 0.01) {
        excesoPesoTon = pbvEstimadoTon - pbvMax;
        advertenciasSobrepeso.add(
          'Sobrepeso MOP D.S. 158: PBV estimado ${pbvEstimadoTon.toStringAsFixed(1)} t excede en '
          '+${excesoPesoTon.toStringAsFixed(1)} t el tope legal de ${pbvMax.toStringAsFixed(1)} t '
          '($codigoMop · requiere permiso de sobrepeso Vialidad).',
        );
      }
    }

    // Validación de Requisitos del Tramo (Preventiva, NO bloqueante)
    final advertenciasRequisitos = <String>[];
    if (tramo != null) {
      if (tramo.traccionRequerida != null &&
          tramo.traccionRequerida!.isNotEmpty &&
          tramo.traccionRequerida != 'Cualquiera') {
        final req = tramo.traccionRequerida!;
        final ok = switch (req) {
          'Solo 6x4' => traccion == '6x4',
          '6x2 / 6x4' => traccion == '6x2' || traccion == '6x4',
          '4x2' => traccion == '4x2',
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
        final reqEjes = tramo.ejesRamplaRequeridos!;
        if (rampla == null) {
          advertenciasRequisitos.add(
            'Requisito tramo: requiere configuración de ejes MOP "$reqEjes" en rampla.',
          );
        } else if (ramplaMop != reqEjes) {
          advertenciasRequisitos.add(
            'Requisito tramo: exige ejes MOP "$reqEjes" y ${rampla.patente} declara "$ramplaMop".',
          );
        }
      }

      if (tramo.capacidadContenedorRequerida != null && tramo.capacidadContenedorRequerida!.isNotEmpty) {
        final reqCap = tramo.capacidadContenedorRequerida!;
        if (rampla == null) {
          advertenciasRequisitos.add('Requisito tramo: requiere rampla apta para contenedor $reqCap.');
        } else {
          final caps = ((rampla.especificacionesTecnicas['capacidadesContenedor'] as List?) ?? const [])
              .map((e) => e.toString())
              .toList();
          if (!caps.contains(reqCap)) {
            advertenciasRequisitos.add(
              'Requisito tramo: exige capacidad $reqCap y ${rampla.patente} declara ${caps.isEmpty ? 'sin configurar' : caps.join(', ')}.',
            );
          }
        }
      }
    }

    return MopCombinationResult(
      codigoMop: codigoMop,
      patronEjes: patronEjes,
      totalEjes: totalEjes,
      detalleTopesEjes: detalleTopes,
      pbvMaxTon: pbvMax,
      taraConjuntoTon: taraConjuntoTon,
      cargaUtilLegalTon: cargaUtilLegalTon,
      pbvEstimadoTon: pbvEstimadoTon,
      excesoPesoTon: excesoPesoTon,
      advertenciasSobrepeso: advertenciasSobrepeso,
      advertenciasRequisitosTramo: advertenciasRequisitos,
    );
  }

  static String _resolveRamplaMopKey(VehicleModel? rampla) {
    if (rampla == null) return '';
    final explicit = rampla.especificacionesTecnicas['configuracionEjesMop']?.toString().trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    return switch (rampla.cantidadEjes) {
      1 => 'RD',
      2 => '2RD',
      _ => '3RD',
    };
  }
}

