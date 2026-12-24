import 'dart:io';

import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/domain/models/client_tariff_model.dart';
import 'package:bitacora/features/admin/domain/services/dispatch_availability_service.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/trips/data/repositories/trip_repository.dart';
import 'package:bitacora/features/trips/domain/models/shift_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_spec_catalog.dart';
import 'package:bitacora/features/trips/domain/services/container_validator.dart';
import 'package:bitacora/features/trips/domain/services/mop_compliance_service.dart';
import 'package:bitacora/features/trips/presentation/widgets/axle_schematic_widget.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

UserModel _driver({
  String uid = 'drv-1',
  String nombre = 'Carlos Soto',
  String estadoLaboral = 'activo',
  bool activo = true,
  DateTime? ausenciaDesde,
  DateTime? ausenciaHasta,
  String? motivoAusencia,
}) {
  return UserModel(
    uid: uid,
    idEmpresa: 'emp-b05a',
    email: '$uid@empresa.cl',
    nombre: nombre,
    rol: 'CHOFER',
    estadoLaboral: estadoLaboral,
    activo: activo,
    ausenciaDesde: ausenciaDesde,
    ausenciaHasta: ausenciaHasta,
    motivoAusencia: motivoAusencia,
  );
}

TripModel _sampleTrip({
  String id = 'trip-1',
  String idChofer = 'drv-1',
  String status = 'Programado',
  String? containerNumber,
  String? pesoTipo,
  String? tipoContenedor,
  bool? incluyeGenset,
}) {
  return TripModel(
    id: id,
    idEmpresa: 'emp-b05a',
    idChofer: idChofer,
    idJornada: 'shift-1',
    origin: 'PUERTO SVTI',
    destination: 'PLANTA CHILLAN',
    status: status,
    startDate: DateTime(2026, 12, 10, 8, 0),
    cargoType: containerNumber != null ? 'completo' : 'suelta',
    containerNumber: containerNumber,
    client: 'CLIENTE TEST',
    mandante: 'MANDANTE TEST',
    value: 350000,
    billingType: 'OS',
    comments: '',
    pesoTipo: pesoTipo,
    tipoContenedor: tipoContenedor,
    incluyeGenset: incluyeGenset,
  );
}

void main() {
  group('B05A-1 — CNT-029: MOP D.S. 158 (Peso Neto vs VGM, tara contenedor, combustible y taraKg)', () {
    final tracto6x4 = VehicleModel(
      id: 'tracto-6x4',
      idEmpresa: 'emp-b05a',
      patente: 'TRAC64',
      configuracionTraccion: '6x4',
      cantidadEjes: 3,
      taraKg: 8400,
    );
    final rampla3RD = VehicleModel(
      id: 'rampla-3rd',
      idEmpresa: 'emp-b05a',
      patente: 'RAMP33',
      tipoUnidad: 'semirremolque',
      subtipoRampla: 'Portacontenedor',
      cantidadEjes: 3,
      taraKg: 6800,
      especificacionesTecnicas: const {
        'configuracionEjesMop': '3RD',
        'configuracionesContenedor': ["1×40' HC", "2×20'"],
        'soporteReeferGenset': true,
      },
    );

    test("40' Reefer con 28,5 t netas + tracto (8,4t) + rampla (6,8t) + Reefer (4,7t) + Genset (0,9t) + comb. (0,5t) = 49,8 t -> SOBREPESO", () {
      final res = MopComplianceService.evaluate(
        tracto: tracto6x4,
        rampla: rampla3RD,
        pesoCargaTon: 28.5,
        pesoTipo: MopComplianceService.pesoTipoNeto,
        tipoContenedor: "40' Reefer",
        incluyeGenset: true,
      );

      expect(res.codigoMop, 'Tipo 690');
      expect(res.pbvMaxTon, 45.0);
      expect(res.taraConjuntoTon, closeTo(15.2, 0.001));
      expect(res.taraContenedorAplicadaTon, closeTo(4.7, 0.001));
      expect(res.taraGensetTon, closeTo(0.9, 0.001));
      expect(res.margenCombustibleTon, closeTo(0.5, 0.001));
      expect(res.taraOperacionalTotalTon, closeTo(21.3, 0.001));
      expect(res.cargaUtilLegalTon, closeTo(23.7, 0.001));
      expect(res.pbvEstimadoTon, closeTo(49.8, 0.001));
      expect(res.excesoPesoTon, closeTo(4.8, 0.001));
      expect(res.tieneSobrepeso, isTrue);
      expect(res.estadoCumplimiento, MopComplianceService.estadoSobrepeso);
      expect(res.cumpleMop, isFalse);
      expect(res.advertenciasSobrepeso.first, contains('49.8 t'));
    });

    test('Modo VGM NO duplica la tara del contenedor (sí suma Genset desmontable + combustible)', () {
      // Mismo escenario físico expresado en VGM = 28.5 + 4.7 = 33.2 t -> debe dar exactamente 49.8 t
      final vgmWithGenset = MopComplianceService.evaluate(
        tracto: tracto6x4,
        rampla: rampla3RD,
        pesoCargaTon: 33.2,
        pesoTipo: MopComplianceService.pesoTipoVgm,
        tipoContenedor: "40' Reefer",
        incluyeGenset: true,
      );
      expect(vgmWithGenset.taraContenedorAplicadaTon, 0.0);
      expect(vgmWithGenset.taraGensetTon, closeTo(0.9, 0.001));
      expect(vgmWithGenset.margenCombustibleTon, closeTo(0.5, 0.001));
      expect(vgmWithGenset.pbvEstimadoTon, closeTo(49.8, 0.001));
      expect(vgmWithGenset.tieneSobrepeso, isTrue);

      // VGM 28,5 t (ya incluye caja) sin Genset -> 15.2 + 0.5 + 28.5 = 44.2 t <= 45.0 t (CUMPLE)
      final vgmOk = MopComplianceService.evaluate(
        tracto: tracto6x4,
        rampla: rampla3RD,
        pesoCargaTon: 28.5,
        pesoTipo: MopComplianceService.pesoTipoVgm,
        tipoContenedor: "40' Reefer",
        incluyeGenset: false,
      );
      expect(vgmOk.taraContenedorAplicadaTon, 0.0);
      expect(vgmOk.taraGensetTon, 0.0);
      expect(vgmOk.pbvEstimadoTon, closeTo(44.2, 0.001));
      expect(vgmOk.tieneSobrepeso, isFalse);
      expect(vgmOk.cumpleMop, isTrue);
      expect(vgmOk.estadoCumplimiento, MopComplianceService.estadoCumple);
    });

    test('taraKg nula o <= 0 en tracto o rampla devuelve FICHA_INCOMPLETA bloqueante (jamás luz verde)', () {
      final tractoSinTara = tracto6x4.copyWith(taraKg: 0);
      final resTractoCero = MopComplianceService.evaluate(
        tracto: tractoSinTara,
        rampla: rampla3RD,
        pesoCargaTon: 20.0,
      );
      expect(resTractoCero.estadoCumplimiento, MopComplianceService.estadoFichaIncompleta);
      expect(resTractoCero.fichaIncompleta, isTrue);
      expect(resTractoCero.bloqueante, isTrue);
      expect(resTractoCero.cumpleMop, isFalse);
      expect(resTractoCero.taraConjuntoTon, isNull);
      expect(resTractoCero.advertenciasFichaIncompleta, isNotEmpty);

      final ramplaSinTara = VehicleModel(
        id: 'r-no-tara',
        idEmpresa: 'emp-b05a',
        patente: 'RNOTAR',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Portacontenedor',
        taraKg: null,
        especificacionesTecnicas: const {'configuracionEjesMop': '3RD'},
      );
      final resRamplaNula = MopComplianceService.evaluate(
        tracto: tracto6x4,
        rampla: ramplaSinTara,
        pesoCargaTon: 60.0,
      );
      expect(resRamplaNula.estadoCumplimiento, MopComplianceService.estadoFichaIncompleta);
      expect(resRamplaNula.fichaIncompleta, isTrue);
      expect(resRamplaNula.cumpleMop, isFalse);
      expect(resRamplaNula.tieneSobrepeso, isTrue); // 60 t > 45 t también alertado
    });
  });

  group('B05A-2 — CNT-030: 8x4 (32 t), ejes 2RS/3RS/2RS+RD, RS+2RD (23 t), RD_2RD >2,40m, FICHA_INCOMPLETA y configuracionesContenedor', () {
    final tracto4x2 = VehicleModel(
      id: 't-4x2',
      idEmpresa: 'emp-b05a',
      patente: 'TR4X2A',
      configuracionTraccion: '4x2',
      cantidadEjes: 2,
      taraKg: 7000,
    );
    final tracto6x4 = VehicleModel(
      id: 't-6x4',
      idEmpresa: 'emp-b05a',
      patente: 'TR6X4A',
      configuracionTraccion: '6x4',
      cantidadEjes: 3,
      taraKg: 8500,
    );

    VehicleModel makeRampla(String code, {Map<String, dynamic> extraSpecs = const {}, double? taraKg = 6000}) {
      return VehicleModel(
        id: 'r-$code',
        idEmpresa: 'emp-b05a',
        patente: 'RM$code'.replaceAll('+', '').replaceAll('_', ''),
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Portacontenedor',
        taraKg: taraKg,
        especificacionesTecnicas: {
          'configuracionEjesMop': code,
          ...extraSpecs,
        },
      );
    }

    test('Camión rígido 8x4 aplica tope legal MOP 32,0 t (14 + 18 t · 4 ejes)', () {
      final rigido8x4 = VehicleModel(
        id: 'rig-8x4',
        idEmpresa: 'emp-b05a',
        patente: 'TOLV84',
        subtipoVehiculo: 'Camión Rígido',
        configuracionTraccion: '8x4',
        cantidadEjes: 4,
        taraKg: 12500,
      );

      final resOk = MopComplianceService.evaluate(tracto: rigido8x4, pesoCargaTon: 18.0);
      expect(resOk.codigoMop, 'Motorizado 4E (8x4)');
      expect(resOk.patronEjes, '2RS/2RD');
      expect(resOk.totalEjes, 4);
      expect(resOk.detalleTopesEjes, '14 + 18 t');
      expect(resOk.pbvMaxTon, 32.0);
      // 12.5 + 0.5 comb + 18.0 = 31.0 t <= 32.0 t
      expect(resOk.pbvEstimadoTon, closeTo(31.0, 0.001));
      expect(resOk.tieneSobrepeso, isFalse);
      expect(resOk.cumpleMop, isTrue);

      final resOver = MopComplianceService.evaluate(tracto: rigido8x4, pesoCargaTon: 20.0);
      expect(resOver.pbvEstimadoTon, closeTo(33.0, 0.001));
      expect(resOver.tieneSobrepeso, isTrue);
      expect(resOver.excesoPesoTon, closeTo(1.0, 0.001));
    });

    test('Configuraciones 2RS (14 t), 3RS (19 t), 2RS+RD (21 t) y RS+2RD (23 t) devuelven límites D.S. 158 exactos', () {
      // Etiqueta aclarada RS+2RD (23 t) en catálogo
      expect(VehicleSpecCatalog.configuracionesEjesMop['RSRDRD'], contains('RS+2RD (23 t)'));
      expect(VehicleSpecCatalog.configuracionesEjesMopShort['RSRDRD'], 'RS+2RD (23 t)');
      expect(VehicleSpecCatalog.configuracionesEjesMop.containsKey('2RS'), isTrue);
      expect(VehicleSpecCatalog.configuracionesEjesMop.containsKey('3RS'), isTrue);
      expect(VehicleSpecCatalog.configuracionesEjesMop.containsKey('2RS+RD'), isTrue);

      final res2RS = MopComplianceService.evaluate(tracto: tracto4x2, rampla: makeRampla('2RS'));
      expect(res2RS.topeEjesRamplaTon, 14.0);
      expect(res2RS.pbvMaxTon, 32.0); // 18 + 14
      expect(res2RS.totalEjes, 4);

      final res3RS = MopComplianceService.evaluate(tracto: tracto4x2, rampla: makeRampla('3RS'));
      expect(res3RS.topeEjesRamplaTon, 19.0);
      expect(res3RS.pbvMaxTon, 37.0); // 18 + 19
      expect(res3RS.totalEjes, 5);

      final res2RSplusRD = MopComplianceService.evaluate(tracto: tracto4x2, rampla: makeRampla('2RS+RD'));
      expect(res2RSplusRD.topeEjesRamplaTon, 21.0);
      expect(res2RSplusRD.pbvMaxTon, 39.0); // 18 + 21
      expect(res2RSplusRD.totalEjes, 5);

      final resRSplus2RD = MopComplianceService.evaluate(tracto: tracto4x2, rampla: makeRampla('RSRDRD'));
      expect(resRSplus2RD.topeEjesRamplaTon, 23.0);
      expect(resRSplus2RD.pbvMaxTon, 41.0); // 18 + 23
      expect(resRSplus2RD.patronEjes, 'RS/RD/RS+2RD');

      // También acepta alias 'RS+2RD'
      final resAlias = MopComplianceService.evaluate(tracto: tracto6x4, rampla: makeRampla('RS+2RD'));
      expect(resAlias.topeEjesRamplaTon, 23.0);
      expect(resAlias.pbvMaxTon, 45.0); // min(45, 25 + 23)
    });

    test('RD_2RD exige separación > 2,40 m para 29 t / 45 t; sin acreditarla aplica tope conservador 25 t / 43 t', () {
      final sinAcreditar = MopComplianceService.evaluate(
        tracto: tracto4x2,
        rampla: makeRampla('RD_2RD'),
      );
      expect(sinAcreditar.topeEjesRamplaTon, 25.0);
      expect(sinAcreditar.pbvMaxTon, 43.0);
      expect(sinAcreditar.requiereAcreditarSeparacion240m, isTrue);
      expect(sinAcreditar.advertenciasRequisitosTramo.any((w) => w.contains('2,40 m')), isTrue);

      final acreditadoFlag = MopComplianceService.evaluate(
        tracto: tracto4x2,
        rampla: makeRampla('RD_2RD', extraSpecs: const {'separacionEjesMayor240m': true}),
      );
      expect(acreditadoFlag.codigoMop, 'Tipo 510');
      expect(acreditadoFlag.topeEjesRamplaTon, 29.0);
      expect(acreditadoFlag.pbvMaxTon, 45.0);
      expect(acreditadoFlag.requiereAcreditarSeparacion240m, isFalse);

      final acreditadoMetros = MopComplianceService.evaluate(
        tracto: tracto6x4,
        rampla: makeRampla('RD_2RD', extraSpecs: const {'separacionEjesM': 2.55}),
      );
      expect(acreditadoMetros.codigoMop, 'Tipo 630');
      expect(acreditadoMetros.topeEjesRamplaTon, 29.0);
      expect(acreditadoMetros.pbvMaxTon, 45.0);
      expect(acreditadoMetros.requiereAcreditarSeparacion240m, isFalse);
    });

    test('Preserva topes base MOP D.S. 158 (CNT-041): 690, 692, 510, 630, 590, 520 y 420', () {
      final tracto6x2Simple = VehicleModel(
        id: 't-6x2s',
        idEmpresa: 'emp-b05a',
        patente: 'TR6X2S',
        configuracionTraccion: '6x2',
        cantidadEjes: 3,
        taraKg: 8200,
        especificacionesTecnicas: const {'rodadoEjeApoyo': 'Rodado Simple (RSRD · 16t)'},
      );

      expect(MopComplianceService.evaluate(tracto: tracto6x4, rampla: makeRampla('3RD')).codigoMop, 'Tipo 690');
      expect(MopComplianceService.evaluate(tracto: tracto6x4, rampla: makeRampla('3RD')).pbvMaxTon, 45.0);

      expect(MopComplianceService.evaluate(tracto: tracto6x2Simple, rampla: makeRampla('3RD')).codigoMop, 'Tipo 692');
      expect(MopComplianceService.evaluate(tracto: tracto6x2Simple, rampla: makeRampla('3RD')).pbvMaxTon, 45.0);

      final t510 = MopComplianceService.evaluate(
        tracto: tracto4x2,
        rampla: makeRampla('RD_2RD', extraSpecs: const {'separacionEjesMayor240m': true}),
      );
      expect(t510.codigoMop, 'Tipo 510');
      expect(t510.pbvMaxTon, 45.0);

      final t630 = MopComplianceService.evaluate(
        tracto: tracto6x4,
        rampla: makeRampla('RD_2RD', extraSpecs: const {'separacionEjesMayor240m': true}),
      );
      expect(t630.codigoMop, 'Tipo 630');
      expect(t630.pbvMaxTon, 45.0);

      final t590 = MopComplianceService.evaluate(tracto: tracto4x2, rampla: makeRampla('3RD'));
      expect(t590.codigoMop, 'Tipo 590');
      expect(t590.pbvMaxTon, 43.0);

      final t520 = MopComplianceService.evaluate(tracto: tracto6x4, rampla: makeRampla('2RD'));
      expect(t520.codigoMop, 'Tipo 520');
      expect(t520.pbvMaxTon, 43.0);

      final t420 = MopComplianceService.evaluate(tracto: tracto4x2, rampla: makeRampla('2RD'));
      expect(t420.codigoMop, 'Tipo 420');
      expect(t420.pbvMaxTon, 36.0);
    });

    test('Reemplaza fallbacks permisivos por FICHA_INCOMPLETA ante configuración faltante o desconocida', () {
      final tractoSinTraccion = VehicleModel(
        id: 't-none',
        idEmpresa: 'emp-b05a',
        patente: 'NOTRAC',
        taraKg: 8000,
      );
      final resNoTract = MopComplianceService.evaluate(tracto: tractoSinTraccion, pesoCargaTon: 10.0);
      expect(resNoTract.codigoMop, MopComplianceService.estadoFichaIncompleta);
      expect(resNoTract.estadoCumplimiento, MopComplianceService.estadoFichaIncompleta);
      expect(resNoTract.pbvMaxTon, 0.0);
      expect(resNoTract.fichaIncompleta, isTrue);
      expect(resNoTract.cumpleMop, isFalse);

      final ramplaSinEjes = VehicleModel(
        id: 'r-none',
        idEmpresa: 'emp-b05a',
        patente: 'NOEJES',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Portacontenedor',
        cantidadEjes: 2, // Antes caía a fallback permisivo
        taraKg: 6000,
      );
      final resNoEjes = MopComplianceService.evaluate(
        tracto: tracto6x4,
        rampla: ramplaSinEjes,
        pesoCargaTon: 18.0,
      );
      expect(resNoEjes.codigoMop, MopComplianceService.estadoFichaIncompleta);
      expect(resNoEjes.estadoCumplimiento, MopComplianceService.estadoFichaIncompleta);
      expect(resNoEjes.pbvMaxTon, 0.0);
      expect(resNoEjes.fichaIncompleta, isTrue);
      expect(resNoEjes.cumpleMop, isFalse);

      final ramplaDesconocida = makeRampla('EJES_RAROS_99');
      final resUnknown = MopComplianceService.evaluate(tracto: tracto6x4, rampla: ramplaDesconocida);
      expect(resUnknown.estadoCumplimiento, MopComplianceService.estadoFichaIncompleta);
      expect(resUnknown.fichaIncompleta, isTrue);
      expect(resUnknown.pbvMaxTon, 0.0);
    });

    test('Lee configuracionesContenedor de la rampla y alerta incompatibilidad con contenedor despachado o tramo', () {
      final planaCon20 = VehicleModel(
        id: 'plana-20',
        idEmpresa: 'emp-b05a',
        patente: 'PL2020',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Plana / Abierta',
        taraKg: 6200,
        especificacionesTecnicas: const {
          'configuracionEjesMop': '3RD',
          'pinasTwistLocks': true,
          'configuracionesContenedor': ["1×20'"],
          'soporteReeferGenset': false,
        },
      );

      // Incompatible: pide 40' Reefer en plana que solo soporta 1×20' y sin Reefer/Genset
      final resIncompat = MopComplianceService.evaluate(
        tracto: tracto6x4,
        rampla: planaCon20,
        tipoContenedor: "40' Reefer",
        tramo: const ContractedRouteTariff(
          id: 'tr-1',
          nombreTramo: 'Puerto - Planta',
          origen: 'Puerto',
          clientePlanta: 'Planta',
          destino: 'Destino',
          capacidadContenedorRequerida: "1×40' HC",
        ),
      );
      expect(resIncompat.tieneIncumplimientoTramo, isTrue);
      expect(resIncompat.advertenciasRequisitosTramo.any((w) => w.contains('Incompatibilidad contenedor')), isTrue);
      expect(resIncompat.advertenciasRequisitosTramo.any((w) => w.contains('Reefer/Genset')), isTrue);
      expect(resIncompat.advertenciasRequisitosTramo.any((w) => w.contains("1×40' HC")), isTrue);

      // Compatible: plana con twist-locks y configuracionesContenedor ["1×40' HC", "2×20'"]
      final plana40 = planaCon20.copyWith(
        especificacionesTecnicas: const {
          'configuracionEjesMop': '3RD',
          'pinasTwistLocks': true,
          'configuracionesContenedor': ["1×40' HC", "2×20'"],
          'soporteReeferGenset': true,
        },
      );
      final resOk = MopComplianceService.evaluate(
        tracto: tracto6x4,
        rampla: plana40,
        tipoContenedor: "40' HC",
        tramo: const ContractedRouteTariff(
          id: 'tr-2',
          nombreTramo: 'Puerto - Planta',
          origen: 'Puerto',
          clientePlanta: 'Planta',
          destino: 'Destino',
          capacidadContenedorRequerida: "1×40' HC",
        ),
      );
      expect(resOk.tieneIncumplimientoTramo, isFalse);
    });

    testWidgets('AxleSchematicWidget renderiza 8x4, 2RS, 3RS, 2RS+RD, RS+2RD y RD_2RD sin excepciones', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Wrap(
              children: [
                TractorAxleSchematic(traccion: '8x4'),
                TrailerAxleSchematic(mopCode: '2RS'),
                TrailerAxleSchematic(mopCode: '3RS'),
                TrailerAxleSchematic(mopCode: '2RS+RD'),
                TrailerAxleSchematic(mopCode: 'RSRDRD'),
                TrailerAxleSchematic(mopCode: 'RD_2RD'),
              ],
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('B05A-3 — CNT-032: Validador ISO 6346 (U/J/Z/R) y repositorios', () {
    test('Acepta categorías válidas U, J, Z y R con dígito verificador exacto (CNT-041 intacto)', () {
      expect(ContainerValidator.validate('MSMU3836691'), isNull); // U (resto 1)
      expect(ContainerValidator.validate('msmu383669-1'), isNull); // U con guión y minúsculas
      expect(ContainerValidator.validate('MSCJ1234569'), isNull); // J (Genset, resto 9)
      expect(ContainerValidator.validate('MSCZ1234560'), isNull); // Z (Chasis, resto 10 -> 0)
      expect(ContainerValidator.validate('MSCR1234564'), isNull); // R (Reefer, resto 4)
      expect(ContainerValidator.validate(''), isNull); // Vacío permitido en validate()
      expect(ContainerValidator.validate(null), isNull);
    });

    test('Rechaza categoría inválida (ej. X) o dígito verificador erróneo', () {
      final badCat = ContainerValidator.validate('MSCX1234561');
      expect(badCat, isNotNull);
      expect(badCat, contains('U, J, Z o R'));

      final badCheckU = ContainerValidator.validate('MSMU3836699');
      expect(badCheckU, isNotNull);
      expect(badCheckU, contains('Correcto: 1'));

      final badCheckJ = ContainerValidator.validate('MSCJ1234560');
      expect(badCheckJ, isNotNull);
      expect(badCheckJ, contains('Correcto: 9'));

      final badCheckZ = ContainerValidator.validate('MSCZ1234561');
      expect(badCheckZ, isNotNull);
      expect(badCheckZ, contains('Correcto: 0'));

      final badCheckR = ContainerValidator.validate('MSCR1234569');
      expect(badCheckR, isNotNull);
      expect(badCheckR, contains('Correcto: 4'));
    });

    test('TripRepository y AdminRepository rechazan contenedor inválido con ArgumentError y permiten vacío', () async {
      final fakeDb = FakeFirebaseFirestore();
      await fakeDb.collection('vehiculos').doc('emp-b05a_TRAC64').set(
        VehicleModel(id: 'emp-b05a_TRAC64', idEmpresa: 'emp-b05a', patente: 'TRAC64').toMap(),
      );
      final activeAdmin = _driver(uid: 'adm-1').copyWith(rol: 'ADMIN');
      final tripRepo = TripRepository(firestore: fakeDb, currentUser: activeAdmin);
      final adminRepo = AdminRepository(db: fakeDb);

      // 1) Contenedor inválido en startTrip -> ArgumentError
      await expectLater(
        tripRepo.startTrip(_sampleTrip(id: 't-bad', containerNumber: 'MSMU3836699')),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        tripRepo.startTrip(_sampleTrip(id: 't-bad-cat', containerNumber: 'MSCX1234561')),
        throwsA(isA<ArgumentError>()),
      );

      // 2) Contenedor vacío permitido (borrador / carga general)
      await tripRepo.startTrip(_sampleTrip(id: 't-empty', status: 'Borrador', containerNumber: ''));
      final emptyDoc = await fakeDb.collection('viajes').doc('t-empty').get();
      expect(emptyDoc.exists, isTrue);

      // 3) Contenedores válidos J/Z/R permitidos en TripRepository y AdminRepository
      await tripRepo.startTrip(
        _sampleTrip(id: 't-ok-j', status: 'En Ruta', containerNumber: 'MSCJ1234569')
            .copyWith(vehicleId: 'TRAC64'),
      );
      final okJDoc = await fakeDb.collection('viajes').doc('t-ok-j').get();
      expect(okJDoc.exists, isTrue);

      // 4) endTripWithGuide rechaza contenedor inválido y acepta válido R
      await expectLater(
        tripRepo.endTripWithGuide('t-ok-j', 'G-100', totalKm: 120, containerNumber: 'MSCR1234569', isAdminOverride: true),
        throwsA(isA<ArgumentError>()),
      );
      await tripRepo.endTripWithGuide('t-ok-j', 'G-100', totalKm: 120, containerNumber: 'MSCR1234564', isAdminOverride: true);
      final closedDoc = await fakeDb.collection('viajes').doc('t-ok-j').get();
      expect(closedDoc.data()?['status'], 'Finalizado');
      expect(closedDoc.data()?['containerNumber'], 'MSCR1234564');

      // 5) AdminRepository.saveTrip y updateTripMap rechazan contenedor inválido y permiten vacío
      await expectLater(
        adminRepo.saveTrip(_sampleTrip(id: '', containerNumber: 'MSMU3836698')),
        throwsA(isA<ArgumentError>()),
      );
      await adminRepo.saveTrip(_sampleTrip(id: '', status: 'Borrador', containerNumber: null));
      await expectLater(
        adminRepo.updateTripMap('t-empty', {'containerNumber': 'MSCX1234561'}),
        throwsA(isA<ArgumentError>()),
      );
      await adminRepo.updateTripMap('t-empty', {'containerNumber': 'MSCZ1234560'});
      final updatedEmpty = await fakeDb.collection('viajes').doc('t-empty').get();
      expect(updatedEmpty.data()?['containerNumber'], 'MSCZ1234560');
    });
  });

  group('B05A-4 — CNT-017: Art. 25 bis CT, bloqueo estadoLaboral != activo y query dispatchShifts', () {
    test('Bloquea INCONDICIONALMENTE a choferes con estadoLaboral != activo o activo == false (con o sin fechas)', () {
      final refDate = DateTime(2026, 12, 15, 10, 0);
      final drivers = [
        _driver(uid: 'd-ok', nombre: 'Activo', estadoLaboral: 'activo', activo: true),
        _driver(uid: 'd-lic', nombre: 'En Licencia', estadoLaboral: 'licencia'),
        _driver(uid: 'd-lic2', nombre: 'Licencia Med', estadoLaboral: 'licencia_medica'),
        _driver(uid: 'd-vac', nombre: 'Vacaciones', estadoLaboral: 'vacaciones'),
        _driver(uid: 'd-susp', nombre: 'Suspendido', estadoLaboral: 'suspendido'),
        _driver(uid: 'd-desv', nombre: 'Desvinculado', estadoLaboral: 'desvinculado'),
        _driver(uid: 'd-off', nombre: 'Inactivo Flag', estadoLaboral: 'activo', activo: false),
      ];

      final statuses = DispatchAvailabilityService.evaluateDrivers(
        drivers: drivers,
        shifts: const [],
        fechaProgramada: refDate,
        exigirArt25BisEstricto: false,
      );

      final byUid = {for (final s in statuses) s.driver.uid: s};
      expect(byUid['d-ok']!.bloqueado, isFalse);
      for (final blockedUid in ['d-lic', 'd-lic2', 'd-vac', 'd-susp', 'd-desv', 'd-off']) {
        expect(byUid[blockedUid]!.bloqueadoPorAusencia, isTrue, reason: '$blockedUid debe estar bloqueado');
        expect(byUid[blockedUid]!.bloqueado, isTrue, reason: '$blockedUid debe bloquear despacho');
        expect(byUid[blockedUid]!.motivoAusencia, isNotNull);
      }
    });

    test('Repositorios bloquean asignación de servicios/relevos a conductores con estadoLaboral != activo', () async {
      final fakeDb = FakeFirebaseFirestore();
      await fakeDb.collection('usuarios').doc('drv-lic').set({
        'idEmpresa': 'emp-b05a',
        'email': 'lic@emp.cl',
        'nombre': 'Chofer Licencia',
        'rol': 'CHOFER',
        'estadoLaboral': 'licencia_medica',
        'activo': true,
      });

      final tripRepo = TripRepository(firestore: fakeDb, currentUser: _driver(uid: 'adm-1').copyWith(rol: 'ADMIN'));
      final adminRepo = AdminRepository(db: fakeDb);

      await expectLater(
        tripRepo.startTrip(_sampleTrip(id: 't-lic', idChofer: 'drv-lic', status: 'Programado')),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        adminRepo.saveTrip(_sampleTrip(id: '', idChofer: 'drv-lic', status: 'Programado')),
        throwsA(isA<StateError>()),
      );
    });

    test('Distingue conducción (180 h) de tiempos de espera (88 h) y documenta supuesto conservador en legacy', () {
      final driver = _driver(uid: 'drv-25bis');
      final refDate = DateTime(2026, 12, 28, 10, 0);

      // 20 jornadas en dic-2026: cada una 7.5 h conducción + 2.0 h espera = 150 h conducción + 40 h espera (190 h brutas)
      final shiftsOk = List.generate(20, (i) {
        final day = i + 1;
        return ShiftModel(
          id: 's-$day',
          idEmpresa: 'emp-b05a',
          idChofer: driver.uid,
          patenteCamion: 'TRAC64',
          startTime: DateTime(2026, 12, day, 8, 0),
          endTime: DateTime(2026, 12, day, 17, 30),
          startOdometer: 100000 + i * 200,
          endOdometer: 100200 + i * 200,
          status: 'Cerrada',
          horasConduccion: 7.5,
          horasEspera: 2.0,
          horasDescanso: 0.0,
        );
      });

      final evalOk = DispatchAvailabilityService.evaluateDrivers(
        drivers: [driver],
        shifts: shiftsOk,
        fechaProgramada: refDate,
        exigirArt25BisEstricto: true,
      ).first;
      expect(evalOk.horasConduccionMes, closeTo(150.0, 0.01));
      expect(evalOk.horasEsperaMes, closeTo(40.0, 0.01));
      expect(evalOk.usaSupuestoConservadorSinDesglose, isFalse);
      expect(evalOk.advertencias.any((w) => w.contains('180h')), isFalse);
      expect(evalOk.advertencias.any((w) => w.contains('88h')), isFalse);

      // Agregar 4 jornadas de 8 h conducción -> 182 h conducción >= 180 h -> dispara alerta y bloquea en modo estricto
      final shiftsOver180 = [
        ...shiftsOk,
        for (int i = 0; i < 4; i++)
          ShiftModel(
            id: 's-extra-$i',
            idEmpresa: 'emp-b05a',
            idChofer: driver.uid,
            patenteCamion: 'TRAC64',
            startTime: DateTime(2026, 12, 22 + i, 8, 0),
            endTime: DateTime(2026, 12, 22 + i, 16, 0),
            startOdometer: 105000,
            endOdometer: 105200,
            status: 'Cerrada',
            horasConduccion: 8.0,
            horasEspera: 0.0,
          ),
      ];

      final evalOver = DispatchAvailabilityService.evaluateDrivers(
        drivers: [driver],
        shifts: shiftsOver180,
        fechaProgramada: refDate,
        exigirArt25BisEstricto: true,
      ).first;
      expect(evalOver.horasConduccionMes, closeTo(182.0, 0.01));
      expect(evalOver.advertencias.any((w) => w.contains('180h')), isTrue);
      expect(evalOver.bloqueadoPorNorma, isTrue);

      // Jornada histórica sin desglose: no arroja NaN y documenta supuesto conservador
      final legacyShift = ShiftModel(
        id: 's-legacy',
        idEmpresa: 'emp-b05a',
        idChofer: driver.uid,
        patenteCamion: 'TRAC64',
        startTime: DateTime(2026, 12, 10, 8, 0),
        endTime: DateTime(2026, 12, 10, 14, 0),
        startOdometer: 90000,
        endOdometer: 90300,
        status: 'Cerrada',
      );
      final evalLegacy = DispatchAvailabilityService.evaluateDrivers(
        drivers: [driver],
        shifts: [legacyShift],
        fechaProgramada: refDate,
        exigirArt25BisEstricto: false,
      ).first;
      expect(evalLegacy.horasConduccionMes.isNaN, isFalse);
      expect(evalLegacy.horasConduccionMes, closeTo(6.0, 0.01));
      expect(evalLegacy.usaSupuestoConservadorSinDesglose, isTrue);
      expect(evalLegacy.notaSupuestoConservador, isNotNull);
    });

    test('Detecta conducción continua >= 5 h sin pausa de 2 h y descanso insuficiente < 8 h en ciclo 24 h', () {
      final driver = _driver(uid: 'drv-fatiga');

      // Caso A: 3 h conducción + 1 h espera (NO es descanso) + 2,5 h conducción = 5,5 h continuas sin 2 h descanso
      final shift5hViolation = ShiftModel(
        id: 's-5h-bad',
        idEmpresa: 'emp-b05a',
        idChofer: driver.uid,
        patenteCamion: 'TRAC64',
        startTime: DateTime(2026, 12, 15, 6, 0),
        endTime: DateTime(2026, 12, 15, 12, 30),
        startOdometer: 100000,
        endOdometer: 100350,
        status: 'Cerrada',
        segmentosActividad: [
          ShiftActivitySegment(
            tipo: ShiftActivitySegment.conduccion,
            inicio: DateTime(2026, 12, 15, 6, 0),
            fin: DateTime(2026, 12, 15, 9, 0),
          ),
          ShiftActivitySegment(
            tipo: ShiftActivitySegment.espera,
            inicio: DateTime(2026, 12, 15, 9, 0),
            fin: DateTime(2026, 12, 15, 10, 0),
          ),
          ShiftActivitySegment(
            tipo: ShiftActivitySegment.conduccion,
            inicio: DateTime(2026, 12, 15, 10, 0),
            fin: DateTime(2026, 12, 15, 12, 30),
          ),
        ],
      );

      final eval5hBad = DispatchAvailabilityService.evaluateDrivers(
        drivers: [driver],
        shifts: [shift5hViolation],
        fechaProgramada: DateTime(2026, 12, 15, 13, 0), // Solo 0.5 h después
        exigirArt25BisEstricto: true,
      ).first;
      expect(eval5hBad.excedeConduccionContinua5h, isTrue);
      expect(eval5hBad.horasConduccionContinua, closeTo(5.5, 0.01));
      expect(eval5hBad.advertencias.any((w) => w.contains('5h')), isTrue);

      // Mismo turno pero despachando a las 15:00 (2,5 h de descanso posterior >= 2 h) -> se resetea
      final eval5hRested = DispatchAvailabilityService.evaluateDrivers(
        drivers: [driver],
        shifts: [shift5hViolation],
        fechaProgramada: DateTime(2026, 12, 15, 15, 0),
        exigirArt25BisEstricto: true,
      ).first;
      expect(eval5hRested.excedeConduccionContinua5h, isFalse);

      // Caso B: Ciclo 24 h con descansos fragmentados (5 h + 6 h, ninguno >= 8 h ininterrumpido)
      final shiftPart1 = ShiftModel(
        id: 's-24h-1',
        idEmpresa: 'emp-b05a',
        idChofer: driver.uid,
        patenteCamion: 'TRAC64',
        startTime: DateTime(2026, 12, 14, 8, 0),
        endTime: DateTime(2026, 12, 14, 14, 0), // 6h
        startOdometer: 100000,
        endOdometer: 100200,
        status: 'Cerrada',
        horasConduccion: 4.0,
        horasEspera: 2.0,
      );
      final shiftPart2 = ShiftModel(
        id: 's-24h-2',
        idEmpresa: 'emp-b05a',
        idChofer: driver.uid,
        patenteCamion: 'TRAC64',
        startTime: DateTime(2026, 12, 14, 19, 0), // 5h pausa
        endTime: DateTime(2026, 12, 15, 1, 0), // 6h (turno nocturno = 1 día!)
        startOdometer: 100200,
        endOdometer: 100400,
        status: 'Cerrada',
        horasConduccion: 4.0,
        horasEspera: 2.0,
      );

      final eval24hBad = DispatchAvailabilityService.evaluateDrivers(
        drivers: [driver],
        shifts: [shiftPart1, shiftPart2],
        fechaProgramada: DateTime(2026, 12, 15, 7, 0), // 6h pausa -> máx ininterrumpido en 24h = 6h < 8h
        exigirArt25BisEstricto: true,
      ).first;
      expect(eval24hBad.deficitDescanso24h, isTrue);
      expect(eval24hBad.descansoIninterrumpido24h, closeTo(6.0, 0.01));
      expect(eval24hBad.advertencias.any((w) => w.contains('< 8h')), isTrue);
      // Turno nocturno 19:00 -> 01:00 se imputa a 1 día (14/12), no 2 días
      expect(eval24hBad.diasContinuos, 1);
    });

    test('Preserva guarda B01A maxDays = 62 y tolerancia a fechas invertidas', () {
      final driver = _driver(uid: 'drv-b01a');
      final refDate = DateTime(2026, 12, 15, 10, 0);

      final inverted = ShiftModel(
        id: 's-inv',
        idEmpresa: 'emp-b05a',
        idChofer: driver.uid,
        patenteCamion: 'TRAC64',
        startTime: DateTime(2026, 12, 14, 18, 0),
        endTime: DateTime(2026, 12, 10, 8, 0),
        startOdometer: 100,
        endOdometer: 200,
        status: 'Cerrada',
      );
      final extreme = ShiftModel(
        id: 's-ext',
        idEmpresa: 'emp-b05a',
        idChofer: driver.uid,
        patenteCamion: 'TRAC64',
        startTime: DateTime(1995, 1, 1, 8, 0),
        endTime: DateTime(2099, 12, 31, 23, 59),
        startOdometer: 100,
        endOdometer: 200,
        status: 'Cerrada',
      );

      final resInv = DispatchAvailabilityService.evaluateDrivers(
        drivers: [driver],
        shifts: [inverted],
        fechaProgramada: refDate,
        exigirArt25BisEstricto: false,
      ).first;
      expect(resInv.diasContinuos, 0);
      expect(resInv.horasConduccionMes, 0.0);

      final resExt = DispatchAvailabilityService.evaluateDrivers(
        drivers: [driver],
        shifts: [inverted, extreme],
        fechaProgramada: refDate,
        exigirArt25BisEstricto: false,
      ).first;
      expect(resExt.diasContinuos, lessThanOrEqualTo(62));
      expect(resExt.diasContinuos, greaterThan(0));
    });

    test('buildDispatchShiftsQuery filtra rango mensual + lookback ordenado DESC sin perder jornadas tras >150 históricas', () async {
      final fakeDb = FakeFirebaseFirestore();

      // Sembrar 160 jornadas antiguas (ene-oct 2026) que antes saturaban .limit(150) sin orderBy
      for (int i = 0; i < 160; i++) {
        final dt = DateTime(2026, 1, 1, 8, 0).add(Duration(days: i));
        await fakeDb.collection('jornadas').doc('old-$i').set({
          'idEmpresa': 'emp-b05a',
          'idChofer': 'drv-1',
          'patenteCamion': 'TRAC64',
          'startTime': dt.toIso8601String(),
          'endTime': dt.add(const Duration(hours: 8)).toIso8601String(),
          'startOdometer': 100000 + i * 100,
          'status': 'Cerrada',
        });
      }

      // 1 jornada en ventana lookback (28 nov 2026) y 3 jornadas en dic 2026
      await fakeDb.collection('jornadas').doc('lookback-nov28').set({
        'idEmpresa': 'emp-b05a',
        'idChofer': 'drv-1',
        'patenteCamion': 'TRAC64',
        'startTime': DateTime(2026, 11, 28, 22, 0).toIso8601String(),
        'endTime': DateTime(2026, 11, 29, 6, 0).toIso8601String(),
        'startOdometer': 120000,
        'status': 'Cerrada',
      });
      for (final day in [2, 10, 15]) {
        await fakeDb.collection('jornadas').doc('dec-$day').set({
          'idEmpresa': 'emp-b05a',
          'idChofer': 'drv-1',
          'patenteCamion': 'TRAC64',
          'startTime': DateTime(2026, 12, day, 8, 0).toIso8601String(),
          'endTime': DateTime(2026, 12, day, 16, 0).toIso8601String(),
          'startOdometer': 121000 + day * 100,
          'status': 'Cerrada',
        });
      }

      final snap = await buildDispatchShiftsQuery(
        fakeDb,
        idEmpresa: 'emp-b05a',
        evaluatedMonth: DateTime(2026, 12, 1),
      ).get();

      final ids = snap.docs.map((d) => d.id).toList();
      expect(ids, ['dec-15', 'dec-10', 'dec-2', 'lookback-nov28']);
    });
  });

  group('B05A-5 — Verificación de topes de claves en firestore.rules (margen >= 5)', () {
    test('vehiculos, jornadas y viajes respetan límites de keys().size() en firestore.rules con margen >= 5', () {
      final rules = File('firestore.rules').readAsStringSync();

      // 1) vehiculos: 53 claves máx (tras campos aditivos B05B) vs <= 65 (margen 12)
      final fullVehicle = VehicleModel(
        id: 'v1',
        idEmpresa: 'emp-b05a',
        patente: 'ABCD12',
        marca: 'Volvo',
        modelo: 'FH',
        anio: 2025,
        nextOilChangeKm: 50000,
        lastServiceOdometer: 40000,
        rtExpirationDate: DateTime(2027, 1, 1),
        soapExpirationDate: DateTime(2027, 1, 1),
        permisoExpirationDate: DateTime(2027, 1, 1),
        ultimoLlenadoKm: 42000,
        ultimoLlenadoFecha: DateTime(2026, 12, 1),
        tieneEquipoAuxiliar: true,
        tipoEquipoAuxiliar: 'Genset',
        identificadorAuxiliar: 'GEN-1',
        capacidadEstanqueAuxiliar: 200,
        horometroActualAuxiliar: 500,
        ultimoLlenadoHorometroAux: 480,
        costoMantenimientoPorKm: 55,
        ultimoRendimientoReal: 2.6,
        ultimoComputadorAbordoL100km: 38.0,
        factorCorreccionComputador: 1.0,
        subtipoRampla: 'Portacontenedor',
        tractoVinculadoPatente: 'TRAC64',
        cantidadEjes: 4,
        configuracionTraccion: '8x4',
        taraKg: 12500,
        capacidadCargaTon: 19.5,
        tipoSuspension: 'Neumática',
        habilitadoCargasPeligrosas: true,
        claseCargaPeligrosa: 'Clase 3',
        especificacionesTecnicas: const {
          'configuracionEjesMop': 'RD_2RD',
          'separacionEjesMayor240m': true,
          'configuracionesContenedor': ["1×40' HC", "2×20'"],
        },
      );
      expect(fullVehicle.toMap().length, 53);
      expect(65 - fullVehicle.toMap().length, greaterThanOrEqualTo(5));
      expect(rules, contains('request.resource.data.keys().size() <= 65'));

      // 2) jornadas: 17 claves máx vs <= 25 (margen 8)
      final fullShift = ShiftModel(
        id: 'sh1',
        idEmpresa: 'emp-b05a',
        idChofer: 'drv-1',
        patenteCamion: 'TRAC64',
        startTime: DateTime(2026, 12, 10, 8, 0),
        endTime: DateTime(2026, 12, 10, 17, 0),
        startOdometer: 100000,
        endOdometer: 100350,
        status: 'Cerrada',
        tripsKm: 340,
        totalGpsKm: 345,
        unregisteredKm: 5,
        unregisteredReason: 'Desvío',
        odometerVariationPercent: 1.4,
        horasConduccion: 6.0,
        horasEspera: 2.0,
        horasDescanso: 1.0,
        segmentosActividad: [
          ShiftActivitySegment(
            tipo: ShiftActivitySegment.conduccion,
            inicio: DateTime(2026, 12, 10, 8, 0),
            fin: DateTime(2026, 12, 10, 14, 0),
          ),
        ],
      );
      expect(fullShift.toMap().length, 17);
      expect(25 - fullShift.toMap().length, greaterThanOrEqualTo(5));
      expect(rules, contains('request.resource.data.keys().size() <= 25'));

      // 3) viajes: 56 claves en toMap() (+ hasta 10 metadatos de ciclo de vida = 66 máx vs <= 75, margen 9)
      final fullTrip = TripModel(
        id: 'tr1',
        idEmpresa: 'emp-b05a',
        idChofer: 'drv-1',
        idJornada: 'sh1',
        origin: 'A',
        destination: 'B',
        status: 'Finalizado',
        startDate: DateTime(2026, 12, 10, 8, 0),
        endDate: DateTime(2026, 12, 10, 14, 0),
        cargoType: 'completo',
        containerNumber: 'MSMU3836691',
        bookingNumber: 'BK-1',
        guideNumber: 'G-1',
        client: 'CLI',
        mandante: 'MAND',
        value: 350000,
        billingType: 'OS',
        totalKm: 250,
        vehicleId: 'TRAC64',
        comments: 'ok',
        extraCostos: 10000,
        sobreEstadia: 20000,
        kmEditadoPor: 'adm-1',
        kmEditadoEn: DateTime(2026, 12, 10, 15, 0),
        hitoActual: 'Finalizado',
        hitos: const [{'nombre': 'Finalizado'}],
        puntoDescarga: 'B',
        geocercaCarga: 'GEO_A',
        geocercaDescarga: 'GEO_B',
        tramos: const [{'estado': 'completado'}],
        paradasIntermedias: const ['P1'],
        odometroInicioTramo: 100000,
        latInicioTramo: -36.7,
        lngInicioTramo: -73.1,
        kmTramo1: 120,
        kmTramo2: 130,
        comisionTipoAplicado: 'porcentaje_empresa',
        comisionPorcentajeAplicado: 10,
        comisionMontoCalculado: 35000,
        origenRegistro: 'web_despacho',
        tipoOperacion: 'importacion',
        fechaProgramada: DateTime(2026, 12, 10, 8, 0),
        tarifaFlete: 350000,
        patenteRemolque: 'RAMP33',
        requiereConfirmacionCambio: false,
        cambioConfirmadoAt: DateTime(2026, 12, 10, 8, 5),
        tramosRelevo: const [{'conductorId': 'drv-1'}],
        participantesUids: const ['drv-1'],
        relevoInicioAt: DateTime(2026, 12, 10, 11, 0),
        motivoCancelacion: 'n/a',
        pesoCargaTon: 28.5,
        pesoTipo: 'neto',
        tipoContenedor: "40' Reefer",
        incluyeGenset: true,
        odometerApplied: true,
        odometerKmApplied: 250,
      );
      expect(fullTrip.toMap().length, 56);
      expect(85 - (fullTrip.toMap().length + 10), greaterThanOrEqualTo(5));
      expect(rules, contains('function validViajeBounds(d)'));
      expect(rules, contains('d.keys().size() <= 85'));
      expect(rules, contains('validViajeBounds(d)'));
    });
  });
}

