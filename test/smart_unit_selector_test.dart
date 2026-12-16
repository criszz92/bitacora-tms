import 'package:flutter_test/flutter_test.dart';
import 'package:bitacora/features/driver/presentation/widgets/smart_unit_selector.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';

VehicleModel _buildUnit({
  required String id,
  required String patente,
  String tipoUnidad = 'tractocamion',
  String estadoOperativo = 'disponible',
  String? tractoVinculadoPatente,
  String? subtipoRampla,
}) {
  return VehicleModel(
    id: id,
    idEmpresa: 'emp-test',
    patente: patente,
    marca: 'MarcaTest',
    modelo: 'ModeloTest',
    anio: 2024,
    tipoUnidad: tipoUnidad,
    estadoOperativo: estadoOperativo,
    tractoVinculadoPatente: tractoVinculadoPatente,
    subtipoRampla: subtipoRampla,
  );
}

void main() {
  group('SmartUnitSelectorLogic - Validación ISO 6346', () {
    test('acepta contenedor ISO 6346 válido (4 letras + 7 dígitos y dígito verificador correcto)', () {
      expect(SmartUnitSelectorLogic.validateExportContainer('MSMU3836691'), isNull);
      expect(SmartUnitSelectorLogic.validateExportContainer('msmu383669-1'), isNull);
    });

    test('rechaza vacío, longitud inválida, prefijo incorrecto y dígito verificador erróneo', () {
      expect(SmartUnitSelectorLogic.validateExportContainer(''), isNotNull);
      expect(SmartUnitSelectorLogic.validateExportContainer('MSMU123'), isNotNull);
      expect(SmartUnitSelectorLogic.validateExportContainer('MSMX3836691'), isNotNull);
      expect(SmartUnitSelectorLogic.validateExportContainer('MSMU3836699'), isNotNull);
    });
  });

  group('SmartUnitSelectorLogic - Ordenamiento de Unidades Motorizadas', () {
    test('coloca unidad habitual #1, luego disponibles y al final bloqueadas con motivo exacto', () {
      final vehicles = [
        _buildUnit(id: '1', patente: 'CCDD33', estadoOperativo: 'disponible'),
        _buildUnit(id: '2', patente: 'AABB11', estadoOperativo: 'en_taller'),
        _buildUnit(id: '3', patente: 'EEFF55', estadoOperativo: 'disponible'),
        _buildUnit(id: '4', patente: 'GGHH77', estadoOperativo: 'disponible'),
        _buildUnit(id: '5', patente: 'RAMP01', tipoUnidad: 'semirremolque'),
      ];

      final options = SmartUnitSelectorLogic.sortMotorizedUnits(
        vehicles: vehicles,
        habitualPlate: 'EEFF55',
        occupiedPlatesByDriver: {'GGHH77': 'Carlos Soto'},
      );

      // Excluye semirremolques
      expect(options.length, 4);

      // #1 Unidad habitual (disponible)
      expect(options[0].vehicle.patente, 'EEFF55');
      expect(options[0].isHabitual, isTrue);
      expect(options[0].isAvailable, isTrue);

      // #2 Resto de disponibles
      expect(options[1].vehicle.patente, 'CCDD33');
      expect(options[1].isAvailable, isTrue);

      // #3 Bloqueadas (en taller / en ruta con otro conductor)
      final blocked = options.sublist(2);
      expect(blocked.every((o) => !o.isAvailable), isTrue);
      final taller = blocked.firstWhere((o) => o.vehicle.patente == 'AABB11');
      expect(taller.blockReason, 'En taller');
      final enRuta = blocked.firstWhere((o) => o.vehicle.patente == 'GGHH77');
      expect(enRuta.blockReason, 'En uso por Carlos Soto');

      // Regla B05B: selección 100% manual (nunca auto-asigna tracto por defecto)
      expect(SmartUnitSelectorLogic.pickDefaultTractor(options), isNull);
    });

    test('si unidad habitual está en taller aparece #1 bloqueada y no se preselecciona', () {
      final vehicles = [
        _buildUnit(id: '1', patente: 'TTAA10', estadoOperativo: 'en_taller'),
        _buildUnit(id: '2', patente: 'TTBB20', estadoOperativo: 'disponible'),
      ];

      final options = SmartUnitSelectorLogic.sortMotorizedUnits(
        vehicles: vehicles,
        habitualPlate: 'TTAA10',
      );

      expect(options.first.vehicle.patente, 'TTAA10');
      expect(options.first.isHabitual, isTrue);
      expect(options.first.isAvailable, isFalse);
      expect(options.first.blockReason, 'En taller');
      expect(SmartUnitSelectorLogic.pickDefaultTractor(options), isNull);
    });
  });

  group('SmartUnitSelectorLogic - Prioridad de Semirremolques', () {
    test('prioriza rampla vinculada al tracto, luego Pool / Relevos y excluye taller', () {
      final vehicles = [
        _buildUnit(
          id: 'r1',
          patente: 'RM-OTRO',
          tipoUnidad: 'semirremolque',
          tractoVinculadoPatente: 'OTRO99',
          subtipoRampla: 'Plana',
        ),
        _buildUnit(
          id: 'r2',
          patente: 'RM-POOL',
          tipoUnidad: 'semirremolque',
          tractoVinculadoPatente: null,
          subtipoRampla: 'Portacontenedor',
        ),
        _buildUnit(
          id: 'r3',
          patente: 'RM-LINK',
          tipoUnidad: 'semirremolque',
          tractoVinculadoPatente: 'TTBB20',
          subtipoRampla: 'Portacontenedor',
        ),
        _buildUnit(
          id: 'r4',
          patente: 'RM-TALL',
          tipoUnidad: 'semirremolque',
          estadoOperativo: 'en_taller',
        ),
      ];

      final sorted = SmartUnitSelectorLogic.sortTrailersForTractor(
        vehicles: vehicles,
        selectedTractorPlate: 'TTBB20',
      );

      expect(sorted.map((e) => e.patente).toList(), ['RM-LINK', 'RM-POOL', 'RM-OTRO']);
    });
  });
}

