import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/repositories/trip_repository.dart';
import '../../domain/models/trip_model.dart';
import '../../domain/models/expense_model.dart';
import '../../domain/models/shift_model.dart';
import '../../domain/models/vehicle_model.dart';
import '../../domain/models/viatico_model.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../admin/domain/models/incidencia_model.dart';
import '../../../admin/domain/models/service_request_model.dart';

// Provides the repository instance, re-creándose si el usuario cambia
final tripRepositoryProvider = Provider<TripRepository>((ref) {
  final userProfile = ref.watch(currentUserProfileProvider).value;
  return TripRepository(currentUser: userProfile);
});

// Escucha en tiempo real si hay una jornada abierta (Inició el día)
final activeShiftProvider = StreamProvider<ShiftModel?>((ref) {
  final repo = ref.watch(tripRepositoryProvider);
  return repo.watchActiveShift();
});

// Escucha en tiempo real (Stream) los viajes activos de Firestore
final activeTripsProvider = StreamProvider<List<TripModel>>((ref) {
  final repo = ref.watch(tripRepositoryProvider);
  return repo.watchActiveTrips();
});

// Escucha en tiempo real los servicios programados desde Despacho Central asignados al conductor
final scheduledTripsProvider = StreamProvider.autoDispose<List<TripModel>>((ref) {
  final repo = ref.watch(tripRepositoryProvider);
  return repo.watchScheduledTrips();
});

// Selector reactivo de un viaje activo específico por ID
final activeTripProvider = Provider.family<TripModel?, String>((ref, tripId) {
  final trips = ref.watch(activeTripsProvider).value ?? const <TripModel>[];
  return trips.where((t) => t.id == tripId).firstOrNull;
});

// Escucha en tiempo real (Stream) todos los viajes de la jornada activa (en ruta y finalizados)
final currentShiftTripsProvider = StreamProvider<List<TripModel>>((ref) {
  final activeShift = ref.watch(activeShiftProvider).value;
  if (activeShift == null) {
    return Stream.value(<TripModel>[]);
  }
  final repo = ref.watch(tripRepositoryProvider);
  return repo.watchShiftTrips(activeShift.id);
});

// Escucha en tiempo real (Stream) los gastos de Firestore
final expensesProvider = StreamProvider<List<ExpenseModel>>((ref) {
  final repo = ref.watch(tripRepositoryProvider);
  return repo.watchRecentExpenses();
});

// Calcula el total de gastos basado únicamente en la JORNADA ACTIVA
final totalExpensesProvider = Provider<AsyncValue<double>>((ref) {
  final expensesState = ref.watch(expensesProvider);
  final activeShiftState = ref.watch(activeShiftProvider);

  if (activeShiftState.value == null) {
    return const AsyncValue.data(0.0);
  }

  return expensesState.whenData((expenses) {
    final shiftExpenses = expenses.where((e) => e.idJornada == activeShiftState.value!.id);
    return shiftExpenses.fold<double>(0.0, (acc, item) => acc + item.amount);
  });
});

// Escucha en tiempo real los camiones registrados en la empresa (para ShiftStartScreen)
final vehiclesProvider = StreamProvider<List<VehicleModel>>((ref) {
  final repo = ref.watch(tripRepositoryProvider);
  return repo.watchVehicles();
});

// Escucha en tiempo real las rendiciones de viáticos del chofer (para pintar el calendario)
final viaticosProvider = StreamProvider<List<ViaticoModel>>((ref) {
  final repo = ref.watch(tripRepositoryProvider);
  return repo.watchViaticos();
});
// Escucha las solicitudes de servicio asignadas por el coordinador al chofer
final assignedRequestsProvider = StreamProvider<List<ServiceRequest>>((ref) {
  final repo = ref.watch(tripRepositoryProvider);
  return repo.watchAssignedRequests();
});

// Escucha el camión específico que el conductor está operando en su jornada actual
final currentVehicleProvider = Provider<AsyncValue<VehicleModel?>>((ref) {
  final shift = ref.watch(activeShiftProvider).value;
  final vehicles = ref.watch(vehiclesProvider).value ?? [];
  
  if (shift == null) return const AsyncValue.data(null);
  
  try {
    final vehicle = vehicles.firstWhere((v) => v.patente == shift.patenteCamion);
    return AsyncValue.data(vehicle);
  } catch (_) {
    return const AsyncValue.data(null);
  }
});

class DriverRoadMasterBundle {
  final List<TripModel> trips;
  final List<ShiftModel> shifts;
  final List<ExpenseModel> fuelExpenses;
  final List<VehicleModel> vehicles;
  final List<IncidenciaModel> incidencias;

  const DriverRoadMasterBundle({
    required this.trips,
    required this.shifts,
    required this.fuelExpenses,
    required this.vehicles,
    required this.incidencias,
  });
}

/// Datos reales del conductor en el mes actual para calcular su Road Master Score.
final driverRoadMasterBundleProvider = FutureProvider<DriverRoadMasterBundle>((ref) async {
  final user = ref.watch(currentUserProfileProvider).value;
  final vehicles = ref.watch(vehiclesProvider).value ?? const <VehicleModel>[];
  if (user == null || user.idEmpresa.isEmpty) {
    return const DriverRoadMasterBundle(
      trips: [],
      shifts: [],
      fuelExpenses: [],
      vehicles: [],
      incidencias: [],
    );
  }

  final db = FirebaseFirestore.instance;
  final results = await Future.wait([
    db
        .collection('viajes')
        .where('idEmpresa', isEqualTo: user.idEmpresa)
        .where('idChofer', isEqualTo: user.uid)
        .get(),
    db
        .collection('jornadas')
        .where('idEmpresa', isEqualTo: user.idEmpresa)
        .where('idChofer', isEqualTo: user.uid)
        .where('status', isEqualTo: 'Cerrada')
        .get(),
    db
        .collection('gastos')
        .where('idEmpresa', isEqualTo: user.idEmpresa)
        .where('idChofer', isEqualTo: user.uid)
        .get(),
    db
        .collection('incidencias')
        .where('idEmpresa', isEqualTo: user.idEmpresa)
        .get(),
  ]);

  final trips = results[0].docs.map((d) => TripModel.fromMap(d.data(), d.id)).toList();
  final shifts = results[1].docs.map((d) => ShiftModel.fromMap(d.data(), d.id)).toList();
  final fuelExpenses = results[2]
      .docs
      .map((d) => ExpenseModel.fromMap(d.data(), d.id))
      .where((e) => e.type.toLowerCase() == 'combustible' && e.isFullTank)
      .toList();
  final incidencias = results[3]
      .docs
      .map((d) => IncidenciaModel.fromMap(d.data(), d.id))
      .where((i) => i.idChofer == user.uid)
      .toList();

  return DriverRoadMasterBundle(
    trips: trips,
    shifts: shifts,
    fuelExpenses: fuelExpenses,
    vehicles: vehicles,
    incidencias: incidencias,
  );
});

/// Obtiene los destinos más frecuentes visitados por el chofer
final frequentDestinationsProvider = FutureProvider<List<String>>((ref) async {
  final repo = ref.watch(tripRepositoryProvider);
  return repo.getFrequentDestinations(limit: 6);
});
