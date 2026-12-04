import 'package:flutter_test/flutter_test.dart';
import 'package:bitacora/core/utils/tms_backbone.dart';
import 'package:bitacora/features/admin/domain/models/incidencia_model.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/shift_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';

void main() {
  final periodoInicio = DateTime(2026, 11, 1);
  final periodoFin = DateTime(2026, 11, 30, 23, 59, 59);
  const idChofer = 'driver-1';

  TripModel makeTrip(int index, {double km = 200.0}) => TripModel(
        id: 'T-$index',
        idEmpresa: 'emp-1',
        idChofer: idChofer,
        idJornada: 'J-1',
        origin: 'Santiago',
        destination: 'San Antonio',
        client: 'Cliente A',
        cargoType: 'Contenedor',
        value: 250000,
        billingType: 'OS',
        mandante: 'Cliente A',
        comments: '',
        status: 'Finalizado',
        startDate: DateTime(2026, 11, 10),
        totalKm: km,
      );

  IncidenciaModel makeInc(int index, {String tipo = 'Mecánica'}) => IncidenciaModel(
        id: 'INC-$index',
        idEmpresa: 'emp-1',
        vehicleId: 'VEH-1',
        vehiclePatente: 'ABCD12',
        idChofer: idChofer,
        choferNombre: 'Juan Pérez',
        tipo: tipo,
        descripcion: 'Falla en ruta',
        fecha: DateTime(2026, 11, 12),
      );

  group('TmsBackbone.calculateRoadMasterScore', () {
    test('(a) chofer perfecto con >= 15 viajes o >= 10.000 km = 100', () {
      final trips15 = List.generate(15, (i) => makeTrip(i, km: 300.0));
      final scoreByCount = TmsBackbone.calculateRoadMasterScore(
        idChofer: idChofer,
        periodoInicio: periodoInicio,
        periodoFin: periodoFin,
        trips: trips15,
        shifts: [
          ShiftModel(
            id: 'S-1',
            idEmpresa: 'emp-1',
            idChofer: idChofer,
            patenteCamion: 'ABCD12',
            startTime: DateTime(2026, 11, 10),
            startOdometer: 10000,
            endOdometer: 10300,
            status: 'Cerrada',
            odometerVariationPercent: 2.0,
            unregisteredKm: 10.0,
          ),
        ],
        fuelExpenses: const [],
        vehicles: const [],
        incidencias: const [],
      );
      expect(scoreByCount, equals(100));

      final tripsByKm = [makeTrip(1, km: 10200.0)];
      final scoreByKm = TmsBackbone.calculateRoadMasterScore(
        idChofer: idChofer,
        periodoInicio: periodoInicio,
        periodoFin: periodoFin,
        trips: tripsByKm,
        shifts: const [],
        fuelExpenses: const [],
        vehicles: const [],
        incidencias: const [],
      );
      expect(scoreByKm, equals(100));
    });

    test('(b) 3 incidencias (mecánica/neumáticos/preventivo) = 85', () {
      final score = TmsBackbone.calculateRoadMasterScore(
        idChofer: idChofer,
        periodoInicio: periodoInicio,
        periodoFin: periodoFin,
        trips: [makeTrip(1)],
        shifts: const [],
        fuelExpenses: const [],
        vehicles: const [],
        incidencias: [
          makeInc(1, tipo: 'Mecánica'),
          makeInc(2, tipo: 'Neumáticos'),
          makeInc(3, tipo: 'Preventivo'),
        ],
      );
      expect(score, equals(85));
    });

    test('(c) carga Full Tank bajo 85% del rendimiento del camión asignado = penalizado (-3)', () {
      final vehicles = [
        VehicleModel(
          id: 'VEH-1',
          idEmpresa: 'emp-1',
          patente: 'AB-CD-12',
          rendimientoKmPorLitro: 3.0, // 85% = 2.55 km/L
        ),
        VehicleModel(
          id: 'VEH-2',
          idEmpresa: 'emp-1',
          patente: 'XY-ZW-99',
          rendimientoKmPorLitro: 2.5, // 85% = 2.125 km/L
        ),
      ];

      final score = TmsBackbone.calculateRoadMasterScore(
        idChofer: idChofer,
        periodoInicio: periodoInicio,
        periodoFin: periodoFin,
        trips: [makeTrip(1)],
        shifts: const [],
        fuelExpenses: [
          // Bajo 85% en VEH-1 (2.40 < 2.55) -> -3 pts
          ExpenseModel(
            id: 'EXP-1',
            idEmpresa: 'emp-1',
            idChofer: idChofer,
            idJornada: 'J-1',
            amount: 200000,
            type: 'Combustible',
            litros: 200,
            date: DateTime(2026, 11, 14),
            description: 'Carga Full',
            status: 'Pagado',
            vehicleId: 'ABCD12', // Match por patente normalizada
            isFullTank: true,
            rendimientoTramo: 2.40,
          ),
          // Sobre 85% en VEH-2 (2.20 >= 2.125) -> 0 penalización
          ExpenseModel(
            id: 'EXP-2',
            idEmpresa: 'emp-1',
            idChofer: idChofer,
            idJornada: 'J-2',
            amount: 180000,
            type: 'Combustible',
            litros: 180,
            date: DateTime(2026, 11, 15),
            description: 'Carga Full 2',
            status: 'Pagado',
            vehicleId: 'VEH-2',
            isFullTank: true,
            rendimientoTramo: 2.20,
          ),
        ],
        vehicles: vehicles,
        incidencias: const [],
      );
      expect(score, equals(97));
    });

    test('(d) clamp a 0 cuando las penalizaciones superan 100', () {
      final manyIncidencias = List.generate(22, (i) => makeInc(i, tipo: 'Mecánica')); // -110 pts
      final badShifts = List.generate(
        5,
        (i) => ShiftModel(
          id: 'S-$i',
          idEmpresa: 'emp-1',
          idChofer: idChofer,
          patenteCamion: 'ABCD12',
          startTime: DateTime(2026, 11, 5 + i),
          startOdometer: 1000,
          endOdometer: 1200,
          status: 'Cerrada',
          odometerVariationPercent: 18.0, // -4 pts c/u
          unregisteredKm: 120.0, // -2 pts c/u (sin motivo)
        ),
      );
      final score = TmsBackbone.calculateRoadMasterScore(
        idChofer: idChofer,
        periodoInicio: periodoInicio,
        periodoFin: periodoFin,
        trips: [makeTrip(1)],
        shifts: badShifts,
        fuelExpenses: const [],
        vehicles: const [],
        incidencias: manyIncidencias,
      );
      expect(score, equals(0));
    });
  });
}
