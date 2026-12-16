import 'package:flutter_test/flutter_test.dart';
import 'package:bitacora/features/admin/domain/models/client_tariff_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/domain/services/mop_compliance_service.dart';

void main() {
  group('MopComplianceService (D.S. 158 Chile)', () {
    test('1) 6x4 / 6x2 Doble + 3RD -> Tipo 690 (45.0 t) y cálculo de carga útil con taras', () {
      final tracto = VehicleModel(
        id: 't690',
        idEmpresa: 'emp_test',
        patente: 'TRAC64',
        configuracionTraccion: '6x4',
        cantidadEjes: 3,
        taraKg: 9200,
      );
      final rampla = VehicleModel(
        id: 'r3rd',
        idEmpresa: 'emp_test',
        patente: 'RAMP33',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Portacontenedor',
        cantidadEjes: 3,
        taraKg: 6000,
        especificacionesTecnicas: const {'configuracionEjesMop': '3RD'},
      );

      final res = MopComplianceService.evaluate(tracto: tracto, rampla: rampla, pesoCargaTon: 28.0);
      expect(res.codigoMop, 'Tipo 690');
      expect(res.totalEjes, 6);
      expect(res.pbvMaxTon, 45.0);
      expect(res.taraConjuntoTon, closeTo(15.2, 0.01));
      // CNT-029: descuenta margen operacional de combustible (0.5 t) además de la tara vehicular
      expect(res.cargaUtilLegalTon, closeTo(29.3, 0.01));
      expect(res.tieneSobrepeso, isFalse);
    });

    test('2) 6x2 Simple + 3RD -> Tipo 692 (7 + 16 + 25 t, 45.0 t)', () {
      final tracto = VehicleModel(
        id: 't692',
        idEmpresa: 'emp_test',
        patente: 'TRAC62',
        configuracionTraccion: '6x2',
        cantidadEjes: 3,
        especificacionesTecnicas: const {'rodadoEjeApoyo': 'Rodado Simple (RSRD · 16t)'},
      );
      final rampla = VehicleModel(
        id: 'r3rd',
        idEmpresa: 'emp_test',
        patente: 'RAMP33',
        tipoUnidad: 'semirremolque',
        especificacionesTecnicas: const {'configuracionEjesMop': '3RD'},
      );

      final res = MopComplianceService.evaluate(tracto: tracto, rampla: rampla);
      expect(res.codigoMop, 'Tipo 692');
      expect(res.detalleTopesEjes, '7 + 16 + 25 t');
      expect(res.pbvMaxTon, 45.0);
    });

    test('3) 4x2 + RD_2RD -> Tipo 510 (45.0 t)', () {
      final tracto = VehicleModel(
        id: 't510',
        idEmpresa: 'emp_test',
        patente: 'TRAC42',
        configuracionTraccion: '4x2',
        cantidadEjes: 2,
      );
      final rampla = VehicleModel(
        id: 'rrd2rd',
        idEmpresa: 'emp_test',
        patente: 'RAMP51',
        tipoUnidad: 'semirremolque',
        especificacionesTecnicas: const {
          'configuracionEjesMop': 'RD_2RD',
          'separacionEjesMayor240m': true,
        },
      );

      final res = MopComplianceService.evaluate(tracto: tracto, rampla: rampla);
      expect(res.codigoMop, 'Tipo 510');
      expect(res.totalEjes, 5);
      expect(res.pbvMaxTon, 45.0);
    });

    test('4) Alerta preventiva cuando pesoCargaTon excede carga útil legal', () {
      final tracto = VehicleModel(
        id: 't690',
        idEmpresa: 'emp_test',
        patente: 'TRAC64',
        configuracionTraccion: '6x4',
        taraKg: 9500,
      );
      final rampla = VehicleModel(
        id: 'r3rd',
        idEmpresa: 'emp_test',
        patente: 'RAMP33',
        tipoUnidad: 'semirremolque',
        taraKg: 6500,
        especificacionesTecnicas: const {'configuracionEjesMop': '3RD'},
      );

      final res = MopComplianceService.evaluate(tracto: tracto, rampla: rampla, pesoCargaTon: 31.5);
      expect(res.tieneSobrepeso, isTrue);
      // 16.0 t tara + 0.5 t combustible + 31.5 t carga = 48.0 t -> +3.0 t exceso (CNT-029)
      expect(res.excesoPesoTon, closeTo(3.0, 0.01));
      expect(res.advertenciasSobrepeso.first, contains('3.0 t'));
    });

    test('5) Alerta preventiva cuando tracto/rampla no cumplen requisitos del tramo contratado', () {
      final tracto = VehicleModel(
        id: 't4x2',
        idEmpresa: 'emp_test',
        patente: 'TRAC42',
        configuracionTraccion: '4x2',
      );
      final rampla = VehicleModel(
        id: 'r2rd',
        idEmpresa: 'emp_test',
        patente: 'RAMP22',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Plana / Abierta',
        especificacionesTecnicas: const {'configuracionEjesMop': '2RD'},
      );
      const tramo = ContractedRouteTariff(
        id: 'tramo_1',
        nombreTramo: 'Puerto - Planta',
        origen: 'Puerto',
        clientePlanta: 'Planta',
        destino: 'Destino',
        traccionRequerida: 'Solo 6x4',
        subtipoRamplaRequerido: 'Portacontenedor',
        ejesRamplaRequeridos: '3RD',
        capacidadContenedorRequerida: "1×40' HC",
      );

      final res = MopComplianceService.evaluate(tracto: tracto, rampla: rampla, tramo: tramo);
      expect(res.tieneIncumplimientoTramo, isTrue);
      expect(res.advertenciasRequisitosTramo.length, 4);
    });
  });
}

