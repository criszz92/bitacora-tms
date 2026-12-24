import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:bitacora/features/admin/domain/models/client_tariff_model.dart';
import 'package:bitacora/features/admin/domain/services/fuel_performance_service.dart';
import 'package:bitacora/features/admin/presentation/views/dispatch_central_view.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';

void main() {
  group('Bloque 4A - FuelPerformanceService separación de estanques', () {
    test('excluye semirremolques del promedio, capacidad y déficit del estanque principal', () {
      final tracto = VehicleModel(
        id: 't1',
        idEmpresa: 'emp',
        patente: 'TRAC01',
        tipoUnidad: 'tractocamion',
        capacidadEstanqueLitros: 600,
        rendimientoKmPorLitro: 2.5,
        tanqueCalibrado: true,
        ultimoLlenadoKm: 10000,
        currentOdometer: 10500, // 500 km / 2.5 = 200 L consumidos => 400 L restantes (66.7%)
      );

      final ramplaSinAux = VehicleModel(
        id: 'r1',
        idEmpresa: 'emp',
        patente: 'RAMP01',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Portacontenedor',
        capacidadEstanqueLitros: 600, // valor default en modelo; NO debe sumarse nunca
      );

      final ramplaConGenset = VehicleModel(
        id: 'r2',
        idEmpresa: 'emp',
        patente: 'RAMP02',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Frigorífico / Reefer',
        tieneEquipoAuxiliar: true,
        tipoEquipoAuxiliar: 'Equipo Frío / Reefer',
        capacidadEstanqueAuxiliar: 200,
        consumoHoraAuxiliar: 2.5,
        ultimoLlenadoHorometroAux: 100,
        horometroActualAuxiliar: 120, // 20h * 2.5 = 50 L consumidos => 150 L (75%), 60h autonomía
      );

      final summary = FuelPerformanceService.calculateFleetSummary(
        vehicles: [tracto, ramplaSinAux, ramplaConGenset],
        allExpenses: const [],
        currentDieselNeto: 800,
      );

      // Solo cuenta el tractocamión (600 L capacidad, 400 L actuales, 200 L déficit)
      expect(summary.totalVehicles, 1);
      expect(summary.calibratedVehicles, 1);
      expect(summary.totalFleetCapacityLitros, 600.0);
      expect(summary.totalFleetCurrentLitros, closeTo(400.0, 0.1));
      expect(summary.litersToFullFleet, closeTo(200.0, 0.1));
      expect(summary.fleetAveragePercentage, closeTo(66.67, 0.1));

      // La rampla con Genset/Frío calcula su autonomía auxiliar en horas de forma independiente
      final aux = FuelPerformanceService.calculateAuxiliaryTankMetrics(
        vehicle: ramplaConGenset,
        vehicleExpenses: const [],
      );
      expect(aux.capacityLitros, 200.0);
      expect(aux.currentLitros, closeTo(150.0, 0.1));
      expect(aux.percentage, closeTo(75.0, 0.1));
      expect(aux.autonomyHours, closeTo(60.0, 0.1));
      expect(aux.lowFuelAlert, isFalse);
    });
  });

  group('Bloque 4A - DispatchKmCascadeCalculator (A -> B -> A)', () {
    test('Nivel 1 prioriza kmEstimados del Tarifario sobre rutas oficiales y geocercas', () {
      final nodes = DispatchKmCascadeCalculator.buildLegNodes(
        origin: 'Puerto Coronel',
        clientPlanta: 'Forsac Chillán',
        destination: 'Puerto Coronel',
      );
      expect(nodes.length, 3); // Preserva A -> B -> A

      final res = DispatchKmCascadeCalculator.computeCascade(
        tramoKmEstimados: 260,
        nodes: nodes,
        officialRoutes: const [],
        geofenceCoords: const {},
      );
      expect(res, isNotNull);
      expect(res!.distanceKm, 260.0);
      expect(res.source, 'Tarifario');
    });

    test('Nivel 2 suma piernas ida y vuelta A -> B -> A usando ruta oficial en sentido directo e inverso', () {
      final nodes = DispatchKmCascadeCalculator.buildLegNodes(
        origin: 'Puerto Coronel',
        clientPlanta: 'Forsac Chillán',
        destination: 'Puerto Coronel',
      );

      final res = DispatchKmCascadeCalculator.computeCascade(
        tramoKmEstimados: null,
        nodes: nodes,
        officialRoutes: const [
          {
            'originName': 'PUERTO CORONEL',
            'destinationName': 'FORSAC CHILLAN',
            'distanceKm': 125.0,
            'durationMinutes': 110.0,
          },
        ],
        geofenceCoords: const {},
      );

      expect(res, isNotNull);
      expect(res!.distanceKm, 250.0); // 125 ida + 125 vuelta (match inverso)
      expect(res.durationMinutes, 220.0);
      expect(res.source, 'Ruta Oficial');
    });

    test('Nivel 3 usa Haversine x 1.25 para piernas no cubiertas por rutas oficiales (A -> B -> A)', () {
      final nodes = DispatchKmCascadeCalculator.buildLegNodes(
        origin: 'BASE CONCEPCION',
        clientPlanta: 'PLANTA CHILLAN',
        destination: 'BASE CONCEPCION',
      );
      const coords = {
        'BASE CONCEPCION': (lat: -36.8270, lng: -73.0503),
        'PLANTA CHILLAN': (lat: -36.6066, lng: -72.1034),
      };

      final directRaw = DispatchKmCascadeCalculator.haversineKm(
        -36.8270,
        -73.0503,
        -36.6066,
        -72.1034,
      );
      final expectedRoundTrip = double.parse((directRaw * 1.25 * 2).toStringAsFixed(1));

      final res = DispatchKmCascadeCalculator.computeCascade(
        tramoKmEstimados: null,
        nodes: nodes,
        officialRoutes: const [],
        geofenceCoords: coords,
      );

      expect(res, isNotNull);
      expect(res!.source, 'Geocercas Est.');
      expect(res.distanceKm, closeTo(expectedRoundTrip, 0.2));
    });

    test('Normalización sin tildes, coincidencia flexible y parseo CSV local', () {
      const sampleCsv = '''
cliente,latitud,longitud,confianza
FORSAC CHILLAN,-36.580939,-72.102319,alta
PUERTO CORONEL,-37.025872,-73.149208,alta
''';
      final csvCoords = DispatchKmCascadeCalculator.parseClientesGeocercasCsv(sampleCsv);
      expect(csvCoords.length, 2);

      // 'Planta Forsac Chillán' (con tildes y prefijo) debe coincidir con 'FORSAC CHILLAN'
      final matchForsac = DispatchKmCascadeCalculator.findGeofenceCoord('Planta Forsac Chillán', csvCoords);
      expect(matchForsac, isNotNull);
      expect(matchForsac!.lat, closeTo(-36.580939, 0.0001));

      // Cálculo completo ida y vuelta desde CSV sin rutas oficiales
      final nodes = DispatchKmCascadeCalculator.buildLegNodes(
        origin: 'Puerto Coronel',
        clientPlanta: 'Planta Forsac Chillán',
        destination: 'Puerto Coronel',
      );
      final estimate = DispatchKmCascadeCalculator.computeCascade(
        tramoKmEstimados: null,
        nodes: nodes,
        officialRoutes: const [],
        geofenceCoords: csvCoords,
      );
      expect(estimate, isNotNull);
      expect(estimate!.source, 'Geocercas Est.');
      expect(estimate.legsCount, 2);
      expect(estimate.distanceKm, greaterThan(200));
      expect(estimate.missingNodes, isEmpty);
    });

    test('parseOsrmGeoJson parsea geometría vial y mergeRoundTripMarkers combina 1/3', () {
      final parsed = DispatchKmCascadeCalculator.parseOsrmGeoJson({
        'routes': [
          {
            'distance': 264500.0,
            'duration': 11400.0,
            'geometry': {
              'coordinates': [
                [-73.1492, -37.0258],
                [-72.6000, -36.8000],
                [-72.1023, -36.5809],
              ],
            },
          },
        ],
      });
      expect(parsed, isNotNull);
      expect(parsed!.distanceKm, 264.5);
      expect(parsed.durationMinutes, 190.0);
      expect(parsed.points.length, 3);
      expect(parsed.points.first.latitude, closeTo(-37.0258, 0.0001));

      final merged = DispatchKmCascadeCalculator.mergeRoundTripMarkers(const [
        (number: 1, label: 'PUERTO CORONEL', point: LatLng(-37.0258, -73.1492)),
        (number: 2, label: 'FORSAC CHILLAN', point: LatLng(-36.5809, -72.1023)),
        (number: 3, label: 'PUERTO CORONEL', point: LatLng(-37.0258, -73.1492)),
      ]);
      expect(merged.length, 2);
      expect(merged.first.badge, '1/3');
      expect(merged.last.badge, '2');
    });

    test('cambiar una parada intermedia invalida buildCoordsKey y recalcula el corredor completo', () {
      const coords = {
        'PUERTO CORONEL': (lat: -37.025872, lng: -73.149208),
        'FORSAC CHILLAN': (lat: -36.580939, lng: -72.102319),
        'PUERTO SAN VICENTE': (lat: -36.7277, lng: -73.1286),
      };

      final nodes1 = DispatchKmCascadeCalculator.buildLegNodes(
        origin: 'Puerto Coronel',
        clientPlanta: 'Forsac Chillán',
        destination: 'Puerto Coronel',
      );
      final key1 = DispatchKmCascadeCalculator.buildCoordsKey(nodes1, coords);
      final est1 = DispatchKmCascadeCalculator.computeCascade(
        tramoKmEstimados: null,
        nodes: nodes1,
        officialRoutes: const [],
        geofenceCoords: coords,
      );

      // Al cambiar la parada intermedia a Puerto San Vicente, la clave y los KM deben cambiar inmediatamente
      final nodes2 = DispatchKmCascadeCalculator.buildLegNodes(
        origin: 'Puerto Coronel',
        clientPlanta: 'Puerto San Vicente',
        destination: 'Puerto Coronel',
      );
      final key2 = DispatchKmCascadeCalculator.buildCoordsKey(nodes2, coords);
      final est2 = DispatchKmCascadeCalculator.computeCascade(
        tramoKmEstimados: null,
        nodes: nodes2,
        officialRoutes: const [],
        geofenceCoords: coords,
      );

      expect(key1, isNot(equals(key2)));
      expect(est1, isNotNull);
      expect(est2, isNotNull);
      expect(est1!.distanceKm, greaterThan(200));
      expect(est2!.distanceKm, lessThan(120));
    });
  });

  group('Bloque 4A - ContractedRouteTariff.kmEstimados retrocompatibilidad', () {
    test('fromMap sin kmEstimados devuelve null y serialización redonda preserva valor', () {
      final legacy = ContractedRouteTariff.fromMap({
        'id': 'tr_1',
        'nombreTramo': 'Coronel - Chillán',
        'origen': 'Puerto Coronel',
        'clientePlanta': 'Planta',
        'destino': 'Puerto Coronel',
        'tarifaFlete': 280000,
      });
      expect(legacy.kmEstimados, isNull);

      final updated = legacy.copyWith(kmEstimados: 245.0);
      final roundTrip = ContractedRouteTariff.fromMap(updated.toMap());
      expect(roundTrip.kmEstimados, 245.0);
    });
  });

  group('Bloque 1 v2.1 - ContractedRouteTariff.parseKmEstimados y formatKmEstimados', () {
    test('parseKmEstimados preserva decimales con punto o coma y miles chilenos', () {
      expect(ContractedRouteTariff.parseKmEstimados('274.2'), 274.2);
      expect(ContractedRouteTariff.parseKmEstimados('274,2'), 274.2);
      expect(ContractedRouteTariff.parseKmEstimados('274'), 274.0);
      expect(ContractedRouteTariff.parseKmEstimados('1.250,5'), 1250.5);
      expect(ContractedRouteTariff.parseKmEstimados('1.250'), 1250.0);
    });

    test('parseKmEstimados rechaza vacíos, cero, negativos y texto inválido', () {
      expect(ContractedRouteTariff.parseKmEstimados(''), isNull);
      expect(ContractedRouteTariff.parseKmEstimados('   '), isNull);
      expect(ContractedRouteTariff.parseKmEstimados('0'), isNull);
      expect(ContractedRouteTariff.parseKmEstimados('-12'), isNull);
      expect(ContractedRouteTariff.parseKmEstimados('abc'), isNull);
    });

    test('formatKmEstimados preserva decimales significativos y round-trip exacto', () {
      expect(ContractedRouteTariff.formatKmEstimados(274.2), '274,2');
      expect(ContractedRouteTariff.formatKmEstimados(274.0), '274');
      expect(
        ContractedRouteTariff.parseKmEstimados(
          ContractedRouteTariff.formatKmEstimados(274.2),
        ),
        274.2,
      );
    });
  });
}

