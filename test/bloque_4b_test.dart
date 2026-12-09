import 'package:flutter_test/flutter_test.dart';
import 'package:bitacora/features/driver/presentation/widgets/smart_unit_selector.dart';
import 'package:bitacora/features/trips/domain/models/shift_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/presentation/screens/expense_form_screen.dart';

void main() {
  group('Bloque 4B - ExpenseFuelGuardLogic (Fail-Closed & Auxiliar)', () {
    test('bloquea gastos operativos cuando no hay jornada activa y los habilita con jornada abierta', () {
      expect(
        ExpenseFuelGuardLogic.canRegisterOperationalExpense(activeShift: null),
        isFalse,
      );
      expect(
        ExpenseFuelGuardLogic.canRegisterOperationalExpense(
          activeShift: null,
          isEditingHistorical: true,
        ),
        isTrue,
      );

      final shift = ShiftModel(
        id: 'JOR-1',
        idEmpresa: 'emp',
        idChofer: 'drv-1',
        patenteCamion: 'TRAC01',
        startTime: DateTime(2026, 12, 9, 8),
        startOdometer: 100000,
        status: 'Activa',
      );
      expect(
        ExpenseFuelGuardLogic.canRegisterOperationalExpense(activeShift: shift),
        isTrue,
      );
    });

    test('detecta equipo auxiliar en semirremolque activo y lo oculta si la rampla no tiene equipo auxiliar', () {
      final tracto = VehicleModel(
        id: 't1',
        idEmpresa: 'emp',
        patente: 'TRAC01',
        tipoUnidad: 'tractocamion',
        subtipoVehiculo: 'Tractocamión',
        tieneEquipoAuxiliar: true, // dato heredado inválido en tracto: NO debe exponerse
      );

      final ramplaSinAux = VehicleModel(
        id: 'r1',
        idEmpresa: 'emp',
        patente: 'RAMP01',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Plana / Abierta',
        tieneEquipoAuxiliar: false,
      );

      final ramplaConGenset = VehicleModel(
        id: 'r2',
        idEmpresa: 'emp',
        patente: 'RAMP02',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Portacontenedor',
        tieneEquipoAuxiliar: true,
        tipoEquipoAuxiliar: 'Genset / Portacontenedor',
      );

      // Sin rampla auxiliar -> oculto (null)
      expect(
        ExpenseFuelGuardLogic.resolveActiveAuxiliaryUnit(
          vehicles: [tracto, ramplaSinAux],
          activeTractor: tracto,
          activeTrailerPlate: 'RAMP01',
        ),
        isNull,
      );

      // Con rampla Genset activa -> apunta al semirremolque
      final resolved = ExpenseFuelGuardLogic.resolveActiveAuxiliaryUnit(
        vehicles: [tracto, ramplaSinAux, ramplaConGenset],
        activeTractor: tracto,
        activeTrailerPlate: 'RAMP02',
      );
      expect(resolved, isNotNull);
      expect(resolved!.patente, 'RAMP02');
      expect(resolved.isSemirremolque, isTrue);
    });
  });

  group('Bloque 4B - SmartUnitSelectorLogic (Solo tracto y cambio de unidad)', () {
    test('permite alternar entre múltiples unidades motorizadas disponibles y operar sin rampla (null)', () {
      final vehicles = [
        VehicleModel(
          id: 't1',
          idEmpresa: 'emp',
          patente: 'TRAC01',
          tipoUnidad: 'tractocamion',
          estadoOperativo: 'disponible',
        ),
        VehicleModel(
          id: 't2',
          idEmpresa: 'emp',
          patente: 'TRAC02',
          tipoUnidad: 'tractocamion',
          estadoOperativo: 'disponible',
        ),
        VehicleModel(
          id: 't3',
          idEmpresa: 'emp',
          patente: 'TRAC03',
          tipoUnidad: 'tractocamion',
          estadoOperativo: 'en_taller',
        ),
      ];

      final options = SmartUnitSelectorLogic.sortMotorizedUnits(
        vehicles: vehicles,
        habitualPlate: 'TRAC01',
      );

      final availables = options.where((o) => o.isAvailable).toList();
      expect(availables.length, 2);
      expect(availables[0].vehicle.patente, 'TRAC01');
      expect(availables[1].vehicle.patente, 'TRAC02');
      expect(options.last.isAvailable, isFalse);

      // Sin ramplas registradas -> lista vacía y permite selección null (Solo tracto / Tránsito)
      final trailers = SmartUnitSelectorLogic.sortTrailersForTractor(
        vehicles: vehicles,
        selectedTractorPlate: 'TRAC02',
      );
      expect(trailers, isEmpty);
    });
  });
}

