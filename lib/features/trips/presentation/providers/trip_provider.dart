import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/repositories/trip_repository.dart';
import '../../domain/models/trip_model.dart';
import '../../domain/models/expense_model.dart';
import '../../domain/models/shift_model.dart';
import '../../domain/models/vehicle_model.dart';
import '../../domain/models/viatico_model.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../admin/domain/models/company_config_model.dart';
import '../../../admin/domain/models/incidencia_model.dart';
import '../../domain/services/route_tariff_baseline_service.dart';

// Provides the repository instance, re-creándose únicamente cuando cambia idEmpresa (o uid de sesión)
final tripRepositoryProvider = Provider<TripRepository>((ref) {
  final scope = ref.watch(
    currentUserProfileProvider.select(
      (u) => (idEmpresa: u.value?.idEmpresa, uid: u.value?.uid),
    ),
  );
  final userProfile = ref.read(currentUserProfileProvider).value;
  final repo = (scope.idEmpresa == null || userProfile == null)
      ? TripRepository(currentUser: null)
      : TripRepository(currentUser: userProfile);
  ref.onDispose(repo.dispose);
  return repo;
});

/// Estado reactivo de sincronización offline / caché local de cabina (`PRF-025`, `B08A`).
/// Se alimenta de los metadatos (`isFromCache` / `hasPendingWrites`) de los streams activos
/// del chofer sin abrir listeners ni lecturas adicionales en Firestore.
final cabinSyncStatusProvider = StreamProvider<CabinSyncSnapshot>((ref) {
  final repo = ref.watch(tripRepositoryProvider);
  final controller = StreamController<CabinSyncSnapshot>();

  void emit() {
    if (!controller.isClosed) {
      controller.add(repo.syncStateNotifier.value);
    }
  }

  emit();
  repo.syncStateNotifier.addListener(emit);
  ref.onDispose(() {
    repo.syncStateNotifier.removeListener(emit);
    controller.close();
  });

  return controller.stream;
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

// Escucha en tiempo real (Stream) los gastos de Firestore (autoDispose al cerrar pantalla)
final expensesProvider = StreamProvider.autoDispose<List<ExpenseModel>>((ref) {
  final repo = ref.watch(tripRepositoryProvider);
  return repo.watchRecentExpenses();
});

// Escucha en tiempo real los camiones registrados en la empresa
final vehiclesProvider = StreamProvider<List<VehicleModel>>((ref) {
  final repo = ref.watch(tripRepositoryProvider);
  return repo.watchVehicles();
});

// Escucha en tiempo real las rendiciones de viáticos del chofer (autoDispose al cerrar pantalla)
final viaticosProvider = StreamProvider.autoDispose<List<ViaticoModel>>((ref) {
  final repo = ref.watch(tripRepositoryProvider);
  return repo.watchViaticos();
});

// Escucha en tiempo real la configuración de empresa para pantallas de cabina/chofer
final driverCompanyConfigProvider = StreamProvider<CompanyConfigModel?>((ref) {
  final repo = ref.watch(tripRepositoryProvider);
  return repo.watchCompanyConfig();
});

// Línea base histórica de tarifas para formularios de cabina (scoped por idChofer para choferes)
final driverRouteTariffBaselineProvider =
    FutureProvider.autoDispose<Map<String, RouteTariffStats>>((ref) async {
  final repo = ref.watch(tripRepositoryProvider);
  final trips = await repo.getRecentTripsForBaseline(days: 90, limit: 200);
  return RouteTariffBaselineService.buildRouteBaseline(trips);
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

Future<QuerySnapshot<Map<String, dynamic>>> _getWithOfflineCacheFallback(
  Query<Map<String, dynamic>> query,
) async {
  try {
    return await query.get().timeout(TripRepository.cacheFallbackReadTimeout);
  } on TimeoutException {
    return query.get(const GetOptions(source: Source.cache));
  } on FirebaseException catch (e) {
    if (e.code == 'unavailable' || e.code == 'deadline-exceeded') {
      return query.get(const GetOptions(source: Source.cache));
    }
    rethrow;
  }
}

/// Datos reales del conductor en el mes actual para calcular su Road Master Score.
/// Acotado al mes actual con `.limit(150)` por consulta, sin `ref.watch(vehiclesProvider)`
/// y con fallback automático a caché local si se consulta sin señal (`B08A`).
final driverRoadMasterBundleProvider =
    FutureProvider.autoDispose<DriverRoadMasterBundle>((ref) async {
  final scope = ref.watch(
    currentUserProfileProvider.select(
      (u) => (idEmpresa: u.value?.idEmpresa ?? '', uid: u.value?.uid ?? ''),
    ),
  );
  if (scope.idEmpresa.isEmpty || scope.uid.isEmpty) {
    return const DriverRoadMasterBundle(
      trips: [],
      shifts: [],
      fuelExpenses: [],
      vehicles: [],
      incidencias: [],
    );
  }

  List<VehicleModel> vehicles =
      ref.read(vehiclesProvider).value ?? const <VehicleModel>[];
  if (vehicles.isEmpty) {
    try {
      vehicles = await ref
          .read(vehiclesProvider.future)
          .timeout(TripRepository.cacheFallbackReadTimeout);
    } catch (_) {
      vehicles = const <VehicleModel>[];
    }
  }

  final now = DateTime.now();
  final monthStart = DateTime(now.year, now.month, 1).toIso8601String();
  final monthEnd = DateTime(now.year, now.month + 1, 1).toIso8601String();

  final db = FirebaseFirestore.instance;
  final results = await Future.wait([
    // Índice exacto: viajes (idEmpresa ASC, idChofer ASC, startDate DESC)
    _getWithOfflineCacheFallback(
      db
          .collection('viajes')
          .where('idEmpresa', isEqualTo: scope.idEmpresa)
          .where('idChofer', isEqualTo: scope.uid)
          .where('startDate', isGreaterThanOrEqualTo: monthStart)
          .where('startDate', isLessThan: monthEnd)
          .orderBy('startDate', descending: true)
          .limit(150),
    ),
    // Índice exacto: jornadas (idEmpresa ASC, idChofer ASC, startTime DESC)
    // Filtro status=='Cerrada' aplicado en memoria.
    _getWithOfflineCacheFallback(
      db
          .collection('jornadas')
          .where('idEmpresa', isEqualTo: scope.idEmpresa)
          .where('idChofer', isEqualTo: scope.uid)
          .where('startTime', isGreaterThanOrEqualTo: monthStart)
          .where('startTime', isLessThan: monthEnd)
          .orderBy('startTime', descending: true)
          .limit(150),
    ),
    // Índice exacto: gastos (idEmpresa ASC, idChofer ASC, date DESC)
    _getWithOfflineCacheFallback(
      db
          .collection('gastos')
          .where('idEmpresa', isEqualTo: scope.idEmpresa)
          .where('idChofer', isEqualTo: scope.uid)
          .where('date', isGreaterThanOrEqualTo: monthStart)
          .where('date', isLessThan: monthEnd)
          .orderBy('date', descending: true)
          .limit(150),
    ),
    // Índice exacto: incidencias (idEmpresa ASC, idChofer ASC, fecha DESC)
    _getWithOfflineCacheFallback(
      db
          .collection('incidencias')
          .where('idEmpresa', isEqualTo: scope.idEmpresa)
          .where('idChofer', isEqualTo: scope.uid)
          .where('fecha', isGreaterThanOrEqualTo: monthStart)
          .where('fecha', isLessThan: monthEnd)
          .orderBy('fecha', descending: true)
          .limit(150),
    ),
  ]);

  final trips = results[0]
      .docs
      .map((d) => TripModel.fromMap(d.data(), d.id))
      .where((t) => t.isRealizadoOperativo)
      .toList();
  final shifts = results[1]
      .docs
      .map((d) => ShiftModel.fromMap(d.data(), d.id))
      .where((s) => s.idChofer == scope.uid && s.status == 'Cerrada')
      .toList();
  final fuelExpenses = results[2]
      .docs
      .map((d) => ExpenseModel.fromMap(d.data(), d.id))
      .where((e) =>
          e.type.toLowerCase() == 'combustible' &&
          e.isFullTank &&
          e.destinoCombustible?.trim().toUpperCase() != 'AUXILIAR')
      .toList();
  final incidencias = results[3]
      .docs
      .map((d) => IncidenciaModel.fromMap(d.data(), d.id))
      .toList();

  return DriverRoadMasterBundle(
    trips: trips,
    shifts: shifts,
    fuelExpenses: fuelExpenses,
    vehicles: vehicles,
    incidencias: incidencias,
  );
});

/// Obtiene los destinos más frecuentes visitados por el chofer (autoDispose al cerrar formulario)
final frequentDestinationsProvider = FutureProvider.autoDispose<List<String>>((ref) async {
  final repo = ref.watch(tripRepositoryProvider);
  return repo.getFrequentDestinations(limit: 6);
});
