import 'package:flutter_test/flutter_test.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_spec_catalog.dart';

void main() {
  group('VehicleModel retrocompatibilidad y VehicleSpecCatalog', () {
    test('fromMap con documento antiguo sin campos nuevos aplica defaults seguros', () {
      final legacyMap = <String, dynamic>{
        'idEmpresa': 'emp_test',
        'patente': 'ABCD12',
        'marca': 'Volvo',
        'modelo': 'FH',
        'anio': 2022,
      };

      final v = VehicleModel.fromMap(legacyMap, 'doc_legacy_1');
      expect(v.tipoUnidad, 'tractocamion');
      expect(v.estadoOperativo, 'disponible');
      expect(v.subtipoVehiculo, 'Tractocamión');
      expect(v.habilitadoCargasPeligrosas, isFalse);
      expect(v.especificacionesTecnicas, isEmpty);
      expect(v.cantidadEjes, isNull);
    });

    test('serialización redonda de especificacionesTecnicas y campos transversales', () {
      final trailer = VehicleModel(
        id: 'rem_1',
        idEmpresa: 'emp_test',
        patente: 'RMPL99',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Portacontenedor',
        cantidadEjes: 3,
        capacidadCargaTon: 28.5,
        taraKg: 5400,
        tipoSuspension: 'Neumática',
        habilitadoCargasPeligrosas: true,
        claseCargaPeligrosa: 'Clase 3 - Líquidos Inflamables',
        especificacionesTecnicas: const {
          'capacidadesContenedor': ["1×40' HC", "2×20'"],
          'soporteReeferGenset': true,
          'extensible': false,
        },
      );

      final roundTrip = VehicleModel.fromMap(trailer.toMap(), trailer.id);
      expect(roundTrip.isSemirremolque, isTrue);
      expect(roundTrip.cantidadEjes, 3);
      expect(roundTrip.capacidadCargaTon, 28.5);
      expect(roundTrip.habilitadoCargasPeligrosas, isTrue);
      expect(roundTrip.claseCargaPeligrosa, 'Clase 3 - Líquidos Inflamables');
      expect(roundTrip.especificacionesTecnicas['soporteReeferGenset'], isTrue);

      final badges = VehicleSpecCatalog.buildVehicleSpecBadges(roundTrip);
      expect(badges, contains('Portacontenedor'));
      expect(badges, contains('Genset'));
    });

    test('evaluateTrailerCompatibilityWarning alerta en combinaciones incompatibles sin bloquear', () {
      final tolva = VehicleModel(
        id: 't1',
        idEmpresa: 'emp_test',
        patente: 'TOLV11',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Tolva / Batea',
      );
      expect(
        VehicleSpecCatalog.evaluateTrailerCompatibilityWarning(
          tipoOperacion: 'importacion',
          trailer: tolva,
        ),
        isNotNull,
      );

      final portacont20 = VehicleModel(
        id: 'p20',
        idEmpresa: 'emp_test',
        patente: 'PC2020',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Portacontenedor',
        especificacionesTecnicas: const {
          'capacidadesContenedor': ["1×20'"],
        },
      );
      expect(
        VehicleSpecCatalog.evaluateTrailerCompatibilityWarning(
          tipoOperacion: 'exportacion',
          trailer: portacont20,
          containerSizeHint: "40' HC",
        ),
        isNotNull,
      );

      final portacont40 = portacont20.copyWith(
        especificacionesTecnicas: const {
          'capacidadesContenedor': ["1×40' HC", "2×20'"],
        },
      );
      expect(
        VehicleSpecCatalog.evaluateTrailerCompatibilityWarning(
          tipoOperacion: 'importacion',
          trailer: portacont40,
          containerSizeHint: "40' HC",
        ),
        isNull,
      );
    });
  });
}

