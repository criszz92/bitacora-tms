import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../trips/domain/services/route_tariff_baseline_service.dart';
import '../../data/repositories/admin_repository.dart';
import '../../domain/services/cierre_mensual_service.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/shift_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../../trips/domain/models/viatico_model.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../auth/domain/models/invitation_model.dart';
import '../../domain/models/liquidacion_model.dart';
import '../../domain/models/client_tariff_model.dart';
import '../../domain/models/company_config_model.dart';
import '../../domain/models/incidencia_model.dart';
import '../../../../core/utils/chilean_financial_calculator.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../domain/models/ziyu_models.dart';
import '../../domain/models/analytics_models.dart';

import '../../domain/services/tax_indicator_service.dart';
import '../../domain/services/ai_analytic_service.dart';

/// Stream que permanece en estado loading sin emitir datos falsos ni cerrarse mientras
/// resuelve `currentUserProfileProvider` durante el cold-start.
Stream<T> _pendingProfileStream<T>() => Stream<T>.multi((_) {});

// Repositorio singleton del admin
final adminRepositoryProvider = Provider<AdminRepository>((ref) {
  return AdminRepository(
    cierreService: ref.watch(cierreMensualServiceProvider),
  );
});

final cierreMensualServiceProvider = Provider<CierreMensualService>((ref) {
  final service = CierreMensualService();
  ref.onDispose(service.dispose);
  return service;
});

final cierresMensualesProvider = StreamProvider<Map<String, CierreMensualModel>>((ref) {
  final userScope = ref.watch(
    currentUserProfileProvider.select(
      (u) => (isLoading: u.isLoading, idEmpresa: u.value?.idEmpresa ?? ''),
    ),
  );
  if (userScope.isLoading && userScope.idEmpresa.isEmpty) {
    return _pendingProfileStream<Map<String, CierreMensualModel>>();
  }
  if (userScope.idEmpresa.isEmpty) return Stream.value(const {});
  return FirebaseFirestore.instance
      .collection('cierres_mensuales')
      .where('idEmpresa', isEqualTo: userScope.idEmpresa)
      .snapshots()
      .map((snap) => CierreMensualService.normalizeCierresDocs(
            snap.docs.map((d) => MapEntry(d.id, d.data())),
          ))
      .distinct(CierreMensualService.areCierresMapsEqual);
});

final aiAnalyticServiceProvider = Provider((ref) => AIAnalyticService());

// ─── ESTADO DE ANÁLISIS IA ──────────────────────────────────────────────────

class AIAnalysisNotifier extends Notifier<AsyncValue<String?>> {
  @override
  AsyncValue<String?> build() => const AsyncValue.data(null);

  Future<void> runAnalysis(List<RouteProfitability> data) async {
    state = const AsyncValue.loading();
    try {
      final result = await ref.read(aiAnalyticServiceProvider).analyzeRouteProfitability(data);
      state = AsyncValue.data(result);
    } catch (e, s) {
      state = AsyncValue.error(e, s);
    }
  }
  
  void clear() => state = const AsyncValue.data(null);
}

final aiAnalysisResultProvider = NotifierProvider<AIAnalysisNotifier, AsyncValue<String?>>(() => AIAnalysisNotifier());

// ─── CHAT OPERATIVO IA ──────────────────────────────────────────────────────

class ChatMessage {
  final String role;
  final String content;
  final DateTime timestamp;

  ChatMessage({required this.role, required this.content, required this.timestamp});
}

class OperationalChatNotifier extends Notifier<AsyncValue<List<ChatMessage>>> {
  @override
  AsyncValue<List<ChatMessage>> build() => const AsyncValue.data([]);

  Future<void> sendMessage(String text, List<RouteProfitability> data) async {
    final currentMessages = state.value ?? [];
    final newUserMessage = ChatMessage(role: 'user', content: text, timestamp: DateTime.now());
    
    state = AsyncValue.data([...currentMessages, newUserMessage]);

    try {
      // Preparar historial para la API
      final history = currentMessages.map((m) => {'role': m.role, 'content': m.content}).toList();
      
      final response = await ref.read(aiAnalyticServiceProvider).askOperationalAssistant(
        question: text,
        data: data,
        history: history,
      );

      final aiMessage = ChatMessage(role: 'assistant', content: response, timestamp: DateTime.now());
      state = AsyncValue.data([...state.value!, aiMessage]);
    } catch (e, s) {
      state = AsyncValue.error(e, s);
    }
  }

  void clear() => state = const AsyncValue.data([]);
}

final operationalChatProvider = NotifierProvider<OperationalChatNotifier, AsyncValue<List<ChatMessage>>>(() => OperationalChatNotifier());

final taxIndicatorServiceProvider = Provider((ref) => TaxIndicatorService());

/// Provider que vigila si el mes seleccionado tiene UTM.
/// Si no la tiene, gatilla la sincronización automática con la API.
final utmSyncProvider = FutureProvider<void>((ref) async {
  final month = ref.watch(selectedMonthProvider);
  final config = ref.watch(companyConfigProvider).value;
  final user = ref.read(currentUserProfileProvider).value;
  
  if (user == null || config == null) return;
  
  final monthKey = "${month.year}-${month.month.toString().padLeft(2, '0')}";
  
  // Si no tenemos la UTM para este mes en el historial, sincronizamos el año completo
  if (!config.utmHistory.containsKey(monthKey)) {
    final history = await ref.read(taxIndicatorServiceProvider).fetchUtmYearlyHistory(month.year);
    if (history.isNotEmpty) {
      await ref.read(adminRepositoryProvider).syncUtmHistory(user.idEmpresa, history);
    }
  }
});

// ─── MES SELECCIONADO ────────────────────────────────────────────────────────

class SelectedMonthNotifier extends Notifier<DateTime> {
  @override
  DateTime build() {
    final now = DateTime.now();
    return DateTime(now.year, now.month, 1);
  }
  void setMonth(DateTime month) => state = month;
}

final selectedMonthProvider = NotifierProvider<SelectedMonthNotifier, DateTime>(() => SelectedMonthNotifier());

// ─── VEHÍCULO SELECCIONADO ───────────────────────────────────────────────────

class SelectedVehicleNotifier extends Notifier<String?> {
  @override
  String? build() => null;
  void setVehicle(String? id) => state = id;
}

final selectedVehicleProvider = NotifierProvider<SelectedVehicleNotifier, String?>(() => SelectedVehicleNotifier());

// ─── STREAMS DE DATOS BASE ───────────────────────────────────────────────────

final monthlyTripsProvider = StreamProvider<List<TripModel>>((ref) {
  final userScope = ref.watch(
    currentUserProfileProvider.select(
      (u) => (isLoading: u.isLoading, idEmpresa: u.value?.idEmpresa ?? ''),
    ),
  );
  final month = ref.watch(selectedMonthProvider);
  if (userScope.isLoading && userScope.idEmpresa.isEmpty) {
    return _pendingProfileStream<List<TripModel>>();
  }
  if (userScope.idEmpresa.isEmpty) return Stream.value(const <TripModel>[]);
  return ref.read(adminRepositoryProvider).watchMonthlyTrips(userScope.idEmpresa, month);
});

final monthlyExpensesProvider = StreamProvider<List<ExpenseModel>>((ref) {
  final userScope = ref.watch(
    currentUserProfileProvider.select(
      (u) => (isLoading: u.isLoading, idEmpresa: u.value?.idEmpresa ?? ''),
    ),
  );
  final month = ref.watch(selectedMonthProvider);
  if (userScope.isLoading && userScope.idEmpresa.isEmpty) {
    return _pendingProfileStream<List<ExpenseModel>>();
  }
  if (userScope.idEmpresa.isEmpty) return Stream.value(const <ExpenseModel>[]);
  return ref.read(adminRepositoryProvider).watchMonthlyExpenses(userScope.idEmpresa, month);
});

final monthlyShiftsProvider = StreamProvider.autoDispose<List<ShiftModel>>((ref) {
  final idEmpresa = ref.watch(
    currentUserProfileProvider.select((u) => u.value?.idEmpresa ?? ''),
  );
  final month = ref.watch(selectedMonthProvider);
  if (idEmpresa.isEmpty) return Stream.value(const <ShiftModel>[]);
  return ref.read(adminRepositoryProvider).watchMonthlyShifts(idEmpresa, month);
});

final allTripsProvider = StreamProvider.autoDispose<List<TripModel>>((ref) {
  final idEmpresa = ref.watch(
    currentUserProfileProvider.select((u) => u.value?.idEmpresa ?? ''),
  );
  if (idEmpresa.isEmpty) return Stream.value(const <TripModel>[]);
  return ref.read(adminRepositoryProvider).watchAllTrips(idEmpresa);
});

/// Línea base histórica acotada (últimos 90 días, máx. 200 viajes) de tarifas por ruta
/// (ORIGEN ➔ CLIENTE ➔ DESTINO) para detección de fraude.
/// Para choferes (no ADMIN/SUPER_ADMIN), filtra estrictamente por `idChofer == uid`.
final routeTariffBaselineProvider =
    FutureProvider.autoDispose<Map<String, RouteTariffStats>>((ref) async {
  final scope = ref.watch(
    currentUserProfileProvider.select(
      (u) => (
        idEmpresa: u.value?.idEmpresa ?? '',
        uid: u.value?.uid ?? '',
        rol: u.value?.rol ?? '',
      ),
    ),
  );
  if (scope.idEmpresa.isEmpty) return const <String, RouteTariffStats>{};
  final isAdmin = scope.rol == 'ADMIN' || scope.rol == 'SUPER_ADMIN';
  if (!isAdmin && scope.uid.isEmpty) return const <String, RouteTariffStats>{};
  final trips = await ref
      .read(adminRepositoryProvider)
      .getRecentTripsForBaseline(
        scope.idEmpresa,
        driverUid: isAdmin ? null : scope.uid,
        days: 90,
        limit: 200,
      );
  return RouteTariffBaselineService.buildRouteBaseline(trips);
});

final allExpensesProvider = StreamProvider.autoDispose<List<ExpenseModel>>((ref) {
  final idEmpresa = ref.watch(
    currentUserProfileProvider.select((u) => u.value?.idEmpresa ?? ''),
  );
  if (idEmpresa.isEmpty) return Stream.value(const <ExpenseModel>[]);
  return ref.read(adminRepositoryProvider).watchAllExpenses(idEmpresa);
});

final choferesProvider = StreamProvider<List<UserModel>>((ref) {
  final userScope = ref.watch(
    currentUserProfileProvider.select(
      (u) => (isLoading: u.isLoading, idEmpresa: u.value?.idEmpresa ?? ''),
    ),
  );
  if (userScope.isLoading && userScope.idEmpresa.isEmpty) {
    return _pendingProfileStream<List<UserModel>>();
  }
  if (userScope.idEmpresa.isEmpty) return Stream.value(const <UserModel>[]);
  return ref.read(adminRepositoryProvider).watchChoferes(userScope.idEmpresa);
});

/// Invitaciones recientes de la empresa (usa índice `invitaciones: idEmpresa ASC, creadaEn DESC`).
final companyInvitationsProvider =
    StreamProvider.autoDispose<List<InvitationModel>>((ref) {
  final idEmpresa = ref.watch(
    currentUserProfileProvider.select((u) => u.value?.idEmpresa ?? ''),
  );
  if (idEmpresa.isEmpty) return Stream.value(const <InvitationModel>[]);
  return ref.read(authRepositoryProvider).watchInvitationCodes(idEmpresa);
});

final adminVehiclesProvider = StreamProvider<List<VehicleModel>>((ref) {
  final userScope = ref.watch(
    currentUserProfileProvider.select(
      (u) => (isLoading: u.isLoading, idEmpresa: u.value?.idEmpresa ?? ''),
    ),
  );
  if (userScope.isLoading && userScope.idEmpresa.isEmpty) {
    return _pendingProfileStream<List<VehicleModel>>();
  }
  if (userScope.idEmpresa.isEmpty) return Stream.value(const <VehicleModel>[]);
  return ref.read(adminRepositoryProvider).watchVehicles(userScope.idEmpresa);
});

final adminViaticosProvider = StreamProvider.autoDispose<List<ViaticoModel>>((ref) {
  final idEmpresa = ref.watch(
    currentUserProfileProvider.select((u) => u.value?.idEmpresa ?? ''),
  );
  if (idEmpresa.isEmpty) return Stream.value(const <ViaticoModel>[]);
  return ref.read(adminRepositoryProvider).watchAllViaticos(idEmpresa);
});

/// Conteo acotado de viáticos pendientes para el badge lateral del Admin (`PRF-012`).
/// Solo igualdad (`idEmpresa`, `estado`) con `.limit(100)`: no requiere índice compuesto.
final pendingViaticosCountProvider = StreamProvider.autoDispose<int>((ref) {
  final idEmpresa = ref.watch(
    currentUserProfileProvider.select((u) => u.value?.idEmpresa ?? ''),
  );
  if (idEmpresa.isEmpty) return Stream.value(0);
  return ref.read(adminRepositoryProvider).watchPendingViaticosCount(idEmpresa);
});

final adminIncidenciasProvider = StreamProvider.autoDispose<List<IncidenciaModel>>((ref) {
  final idEmpresa = ref.watch(
    currentUserProfileProvider.select((u) => u.value?.idEmpresa ?? ''),
  );
  if (idEmpresa.isEmpty) return Stream.value(const <IncidenciaModel>[]);
  return ref.read(adminRepositoryProvider).watchIncidencias(idEmpresa);
});

// ─── STREAMS AUTO-DISPOSE DE DESPACHO CENTRAL Y CLIENTES ─────────────────────

/// Stream memoizado por empresa de clientes y tarifarios (reutilizado en Despacho y Tarifario).
final companyClientsProvider =
    StreamProvider.autoDispose.family<List<ClientTariffModel>, String>((ref, idEmpresa) {
  if (idEmpresa.isEmpty) return Stream.value(const <ClientTariffModel>[]);
  return FirebaseFirestore.instance
      .collection('clientes')
      .where('idEmpresa', isEqualTo: idEmpresa)
      .limit(500)
      .snapshots()
      .map((snap) {
    final list = snap.docs
        .map((d) => ClientTariffModel.fromMap(d.data(), d.id))
        .toList()
      ..sort((a, b) => a.razonSocial.toLowerCase().compareTo(b.razonSocial.toLowerCase()));
    return list;
  });
});

/// Stream memoizado por empresa de jornadas recientes para disponibilidad en Despacho Central.
final dispatchShiftsProvider =
    StreamProvider.autoDispose.family<List<ShiftModel>, String>((ref, idEmpresa) {
  if (idEmpresa.isEmpty) return Stream.value(const <ShiftModel>[]);
  return FirebaseFirestore.instance
      .collection('jornadas')
      .where('idEmpresa', isEqualTo: idEmpresa)
      .limit(150)
      .snapshots()
      .map((snap) => snap.docs.map((d) => ShiftModel.fromMap(d.data(), d.id)).toList());
});

/// Stream memoizado por empresa de viajes recientes para disponibilidad, cronograma y borradores en Despacho Central.
/// Usa el índice compuesto `viajes (idEmpresa ASC, startDate DESC)` para priorizar servicios y borradores recientes.
final dispatchTripsProvider =
    StreamProvider.autoDispose.family<List<TripModel>, String>((ref, idEmpresa) {
  if (idEmpresa.isEmpty) return Stream.value(const <TripModel>[]);
  return FirebaseFirestore.instance
      .collection('viajes')
      .where('idEmpresa', isEqualTo: idEmpresa)
      .orderBy('startDate', descending: true)
      .limit(150)
      .snapshots()
      .map((snap) => snap.docs.map((d) => TripModel.fromMap(d.data(), d.id)).toList());
});

// ─── CONFIGURACIÓN ───────────────────────────────────────────────────────────

final companyConfigProvider = StreamProvider<CompanyConfigModel?>((ref) {
  final userScope = ref.watch(
    currentUserProfileProvider.select(
      (u) => (isLoading: u.isLoading, idEmpresa: u.value?.idEmpresa ?? ''),
    ),
  );
  if (userScope.isLoading && userScope.idEmpresa.isEmpty) {
    return _pendingProfileStream<CompanyConfigModel?>();
  }
  if (userScope.idEmpresa.isEmpty) return Stream.value(null);
  return ref.read(adminRepositoryProvider).watchCompanyConfig(userScope.idEmpresa);
});

/// Indica si los gastos fijos del mes seleccionado ya fueron aplicados.
final gastosFijosAplicadosProvider = Provider<bool>((ref) {
  final config = ref.watch(companyConfigProvider).value;
  final month = ref.watch(selectedMonthProvider);
  if (config == null) return false;
  final monthKey = "${month.year}-${month.month.toString().padLeft(2, '0')}";
  return config.mesesGastosFijosAplicados.contains(monthKey);
});

// ─── KPIs Y FINANZAS ─────────────────────────────────────────────────────────

class KpiData {
  final int totalViajes;
  final Map<String, double> summary;

  double get totalIngresosNetos => summary['ingresosNetos'] ?? 0;
  double get totalGastosBrutos => summary['gastosBrutos'] ?? 0;
  double get totalPersonal => summary['costosPersonal'] ?? 0;
  double get resultadoOperacional => summary['resultadoOperacional'] ?? 0;
  double get margenOperacional => summary['margenOperacional'] ?? 0;
  double get ivaNetoPagar => summary['ivaNetoPagar'] ?? 0;
  double get flujoCajaReal => summary['flujoCajaReal'] ?? 0;
  double get margenNetoCaja => summary['margenNetoCaja'] ?? 0;
  
  // Para F29 detallado & Fuente de Verdad
  double get ivaDebito => summary['ivaDebito'] ?? 0;
  double get ivaCredito => summary['ivaCredito'] ?? 0;
  double get recuperacionDiesel => summary['recuperacionDiesel'] ?? 0;
  double get litrosDiesel => summary['litrosDiesel'] ?? 0;
  double get remanenteAnterior => summary['remanenteAnterior'] ?? 0;
  double get nuevoRemanenteFavor => summary['nuevoRemanenteFavor'] ?? 0;
  double get ppmObligatorio => summary['ppmObligatorio'] ?? 0;
  double get totalF29Pagar => summary['totalF29Pagar'] ?? 0;
  double get gastosNetos => summary['gastosNetos'] ?? 0;
  double get ingresosBrutos => summary['ingresosBrutos'] ?? 0;
  double get mantenimientoTeoricoKm => summary['mantenimientoTeoricoKm'] ?? 0;
  double get mantenimientoRealEjecutado => summary['mantenimientoRealEjecutado'] ?? 0;
  double get saldoFondoMantenimiento => summary['saldoFondoMantenimiento'] ?? 0;
  double get totalPeajesExentos => summary['totalPeajesExentos'] ?? 0;
  double get flujoCajaSinIva => summary['flujoCajaSinIva'] ?? 0;
  double get margenCajaSinIva => summary['margenCajaSinIva'] ?? 0;

  const KpiData({required this.totalViajes, required this.summary});
}

/// Calcula el remanente inicial aplicable al mes seleccionado leyendo primero el cierre
/// materializado del mes anterior y consultando Firestore solo para meses activos posteriores.
/// Espera a que resuelvan los providers base para evitar cascadas durante el arranque en frío.
final unclosedCarryoverProvider = FutureProvider.autoDispose<double>((ref) async {
  final userScope = ref.watch(
    currentUserProfileProvider.select(
      (u) => (isLoading: u.isLoading, idEmpresa: u.value?.idEmpresa ?? ''),
    ),
  );
  final month = ref.watch(selectedMonthProvider);
  if (userScope.isLoading && userScope.idEmpresa.isEmpty) {
    await ref.read(currentUserProfileProvider.future);
    return 0.0;
  }
  final idEmpresa = userScope.idEmpresa;
  if (idEmpresa.isEmpty) {
    return 0.0;
  }

  final (configRaw, cierresMap, choferes, allVehicles) = await (
    ref.watch(companyConfigProvider.future),
    ref.watch(cierresMensualesProvider.future),
    ref.watch(choferesProvider.future),
    ref.watch(adminVehiclesProvider.future),
  ).wait;
  final config = configRaw ?? CompanyConfigModel(idEmpresa: idEmpresa);
  final vehicles = allVehicles.where((v) => v.isTractocamion).toList();

  final monthKey = CierreMensualService.monthKeyFromDate(month);
  final prevKey = CierreMensualService.previousMonthKey(monthKey);

  // 1. Lectura O(1) desde cierre materializado del mes inmediatamente anterior
  if (cierresMap.containsKey(prevKey)) {
    return cierresMap[prevKey]!.nuevoRemanenteFavor;
  }

  // 2. Si el mes actual es exactamente el mes-ancla configurado, usar saldo inicial
  if (config.periodoInicioRemanente == monthKey) {
    return config.remanenteCreditoFiscalAcumulado;
  }

  // 3. Buscar el cierre materializado más reciente anterior a `monthKey` para acotar la consulta
  final priorClosedKeys = cierresMap.keys.where((k) => k.compareTo(monthKey) < 0).toList()..sort();
  double remanenteArrastre = config.remanenteCreditoFiscalAcumulado;
  String? startActiveKey;

  if (priorClosedKeys.isNotEmpty) {
    final latestKey = priorClosedKeys.last;
    remanenteArrastre = cierresMap[latestKey]!.nuevoRemanenteFavor;
    startActiveKey = CierreMensualService.nextMonthKey(latestKey);
  } else if (config.periodoInicioRemanente != null &&
      CierreMensualService.isValidMonthKey(config.periodoInicioRemanente)) {
    final anchor = config.periodoInicioRemanente!.trim();
    if (anchor.compareTo(monthKey) >= 0) {
      return config.remanenteCreditoFiscalAcumulado;
    }
    startActiveKey = anchor;
  } else {
    // Último respaldo acotado (máx. 6 meses atrás si aún no se migra) para no escanear toda la BD
    startActiveKey = CierreMensualService.monthKeyFromDate(
      DateTime(month.year, month.month - 6, 1),
    );
  }

  if (startActiveKey.compareTo(prevKey) > 0) {
    return remanenteArrastre;
  }

  final repo = ref.read(adminRepositoryProvider);
  final activeMonths = CierreMensualService.monthsBetweenInclusive(startActiveKey, prevKey);
  for (final pKey in activeMonths) {
    final mDate = CierreMensualService.parseMonthKey(pKey);
    final mTrips = await repo.getTripsForMonth(idEmpresa, mDate);
    final mExpenses = await repo.getExpensesForMonth(idEmpresa, mDate);
    final pUtm = config.utmHistory[pKey] ?? config.valorUTM;
    final pDiesel = config.dieselHistory[pKey] ?? config.precioDieselNeto;

    final mSummary = ChileanFinancialCalculator.calculateCompanySummary(
      allDrivers: choferes,
      monthlyTrips: mTrips,
      directExpenses: mExpenses,
      config: config,
      vehicles: vehicles,
      customUtmValue: pUtm,
      customDieselValue: pDiesel,
      customRemanenteAnterior: remanenteArrastre,
    );
    remanenteArrastre = mSummary['nuevoRemanenteFavor'] ?? 0.0;
  }

  return remanenteArrastre;
});

/// Ventana acotada a 3 meses para Informes Mensuales (sin leer todo el historial de Firestore).
/// Espera a que resuelvan los providers base y reutiliza los streams vivos del mes seleccionado.
final threeMonthsWindowProvider = FutureProvider.autoDispose<
    ({
      List<TripModel> trips,
      List<ExpenseModel> expenses,
      double initialRemanente,
      Map<String, CierreMensualModel> cierres,
    })>((ref) async {
  final userScope = ref.watch(
    currentUserProfileProvider.select(
      (u) => (isLoading: u.isLoading, idEmpresa: u.value?.idEmpresa ?? ''),
    ),
  );
  final month = ref.watch(selectedMonthProvider);
  if (userScope.isLoading && userScope.idEmpresa.isEmpty) {
    await ref.read(currentUserProfileProvider.future);
    return (
      trips: <TripModel>[],
      expenses: <ExpenseModel>[],
      initialRemanente: 0.0,
      cierres: <String, CierreMensualModel>{},
    );
  }
  final idEmpresa = userScope.idEmpresa;
  if (idEmpresa.isEmpty) {
    return (
      trips: <TripModel>[],
      expenses: <ExpenseModel>[],
      initialRemanente: 0.0,
      cierres: <String, CierreMensualModel>{},
    );
  }

  final (
    configRaw,
    cierresMap,
    choferes,
    allVehicles,
    selectedMonthTrips,
    selectedMonthExpenses,
  ) = await (
    ref.watch(companyConfigProvider.future),
    ref.watch(cierresMensualesProvider.future),
    ref.watch(choferesProvider.future),
    ref.watch(adminVehiclesProvider.future),
    ref.watch(monthlyTripsProvider.future),
    ref.watch(monthlyExpensesProvider.future),
  ).wait;
  final config = configRaw ?? CompanyConfigModel(idEmpresa: idEmpresa);
  final vehicles = allVehicles.where((v) => v.isTractocamion).toList();

  final startWindowMonth = DateTime(month.year, month.month - 2, 1);
  final startWindowKey = CierreMensualService.monthKeyFromDate(startWindowMonth);
  final beforeWindowKey = CierreMensualService.previousMonthKey(startWindowKey);

  double initialRemanente = config.remanenteCreditoFiscalAcumulado;
  if (cierresMap.containsKey(beforeWindowKey)) {
    initialRemanente = cierresMap[beforeWindowKey]!.nuevoRemanenteFavor;
  } else if (config.periodoInicioRemanente == startWindowKey) {
    initialRemanente = config.remanenteCreditoFiscalAcumulado;
  } else {
    final priorClosed = cierresMap.keys.where((k) => k.compareTo(startWindowKey) < 0).toList()..sort();
    String? scanStart;
    if (priorClosed.isNotEmpty) {
      initialRemanente = cierresMap[priorClosed.last]!.nuevoRemanenteFavor;
      scanStart = CierreMensualService.nextMonthKey(priorClosed.last);
    } else if (config.periodoInicioRemanente != null &&
        CierreMensualService.isValidMonthKey(config.periodoInicioRemanente) &&
        config.periodoInicioRemanente!.compareTo(startWindowKey) < 0) {
      scanStart = config.periodoInicioRemanente!.trim();
    }
    if (scanStart != null && scanStart.compareTo(beforeWindowKey) <= 0) {
      final repo = ref.read(adminRepositoryProvider);
      for (final pKey in CierreMensualService.monthsBetweenInclusive(scanStart, beforeWindowKey)) {
        final mDate = CierreMensualService.parseMonthKey(pKey);
        final mTrips = await repo.getTripsForMonth(idEmpresa, mDate);
        final mExpenses = await repo.getExpensesForMonth(idEmpresa, mDate);
        final summary = ChileanFinancialCalculator.calculateCompanySummary(
          allDrivers: choferes,
          monthlyTrips: mTrips,
          directExpenses: mExpenses,
          config: config,
          vehicles: vehicles,
          customUtmValue: config.utmHistory[pKey] ?? config.valorUTM,
          customDieselValue: config.getDieselManualForMonth(pKey) ?? config.precioDieselNeto,
          customRemanenteAnterior: initialRemanente,
        );
        initialRemanente = summary['nuevoRemanenteFavor'] ?? 0.0;
      }
    }
  }

  final repo = ref.read(adminRepositoryProvider);
  final List<TripModel> windowTrips = [];
  final List<ExpenseModel> windowExpenses = [];
  for (int i = 2; i >= 0; i--) {
    final m = DateTime(month.year, month.month - i, 1);
    if (i == 0) {
      // Reutilizar streams vivos del mes seleccionado sin repetir .get()
      windowTrips.addAll(selectedMonthTrips);
      windowExpenses.addAll(selectedMonthExpenses);
    } else {
      windowTrips.addAll(await repo.getTripsForMonth(idEmpresa, m));
      windowExpenses.addAll(await repo.getExpensesForMonth(idEmpresa, m));
    }
  }

  return (
    trips: windowTrips,
    expenses: windowExpenses,
    initialRemanente: initialRemanente,
    cierres: cierresMap,
  );
});

final financialSummaryProvider = Provider<AsyncValue<Map<String, double>>>((ref) {
  final trips = ref.watch(monthlyTripsProvider).value ?? [];
  final expenses = ref.watch(monthlyExpensesProvider).value ?? [];
  final choferes = ref.watch(choferesProvider).value ?? [];
  final config = ref.watch(companyConfigProvider).value ?? CompanyConfigModel(idEmpresa: '');
  final selectedVehicleId = ref.watch(selectedVehicleProvider);
  final month = ref.watch(selectedMonthProvider);

  // Gatillamos la sincronización en segundo plano (si falta la UTM)
  ref.watch(utmSyncProvider);

  final vehicles = (ref.watch(adminVehiclesProvider).value ?? []).where((v) => v.isTractocamion).toList();
  final cierresAsync = ref.watch(cierresMensualesProvider);
  final cierresMap = cierresAsync.value ?? {};

  // Normalización bidireccional de camión para métricas financieras
  final matchedVehicleObj = vehicles.where((v) => v.id == selectedVehicleId || v.patente == selectedVehicleId).firstOrNull;
  final filterPlate = matchedVehicleObj?.patente.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '').toUpperCase();
  final filterId = matchedVehicleObj?.id ?? selectedVehicleId;

  bool matchesVehicle(String? vId) {
    if (selectedVehicleId == null) return true;
    if (vId == null || vId.isEmpty) return false;
    return vId == filterId || (filterPlate != null && vId.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '').toUpperCase() == filterPlate);
  }

  final filteredTrips = selectedVehicleId == null ? trips : trips.where((t) => matchesVehicle(t.vehicleId)).toList();
  final filteredExpenses = selectedVehicleId == null ? expenses : expenses.where((e) => matchesVehicle(e.vehicleId)).toList();

  // Obtenemos los valores específicos para este mes del historial
  final monthKey = "${month.year}-${month.month.toString().padLeft(2, '0')}";
  final prevMonthKey = CierreMensualService.previousMonthKey(monthKey);
  final utmValue = config.utmHistory[monthKey];
  final dieselValue = config.getDieselManualForMonth(monthKey);

  // Prioridad Spark: usar cierre materializado del mes previo si existe.
  // Solo observar unclosedCarryoverProvider cuando cierresMensuales ya resolvió y falta prevMonthKey.
  final double remanenteAcumuladoMes;
  if (cierresMap.containsKey(prevMonthKey)) {
    remanenteAcumuladoMes = cierresMap[prevMonthKey]!.nuevoRemanenteFavor;
  } else if (cierresAsync.isLoading) {
    remanenteAcumuladoMes = config.remanenteCreditoFiscalAcumulado;
  } else {
    final carryoverAsync = ref.watch(unclosedCarryoverProvider);
    remanenteAcumuladoMes = carryoverAsync.value ?? config.remanenteCreditoFiscalAcumulado;
  }

  final summary = ChileanFinancialCalculator.calculateCompanySummary(
    allDrivers: choferes,
    monthlyTrips: filteredTrips,
    directExpenses: filteredExpenses,
    config: config,
    vehicles: vehicles,
    customUtmValue: utmValue,
    customDieselValue: dieselValue,
    customRemanenteAnterior: remanenteAcumuladoMes,
  );
  return AsyncValue.data(summary);
});

final kpiProvider = Provider<AsyncValue<KpiData>>((ref) {
  final summaryAsync = ref.watch(financialSummaryProvider);
  final tripsAsync = ref.watch(monthlyTripsProvider);
  return summaryAsync.when(
    loading: () => const AsyncValue.loading(),
    error: (e, s) => AsyncValue.error(e, s),
    data: (summary) => AsyncValue.data(KpiData(totalViajes: (tripsAsync.value ?? []).length, summary: summary)),
  );
});

// ─── ANALÍTICA Y TENDENCIAS ───────────────────────────────────────────────────

final expenseBreakdownProvider = Provider<AsyncValue<Map<String, double>>>((ref) {
  final summary = ref.watch(financialSummaryProvider).value ?? {};
  final expenses = ref.watch(monthlyExpensesProvider).value ?? [];
  final config = ref.watch(companyConfigProvider).value ?? CompanyConfigModel(idEmpresa: '');
  final month = ref.watch(selectedMonthProvider);
  final monthKey = '${month.year}-${month.month.toString().padLeft(2, '0')}';
  final utmValue = config.utmHistory[monthKey] ?? config.valorUTM;
  final pctRecup = config.porcentajeRecuperacionIepd > 0
      ? (config.porcentajeRecuperacionIepd / 100.0)
      : 0.80;

  final Map<String, double> breakdown = {};
  for (final e in expenses) {
    final tax = TmsBackbone.calculateExpenseTaxBreakdown(
      expense: e,
      utmValue: utmValue,
      pctRecupIepd: pctRecup,
    );
    if (!tax.isActivoFijo && tax.netoOperativo > 0) {
      breakdown[e.type] = (breakdown[e.type] ?? 0) + tax.netoOperativo;
    }
  }
  final personalCost = summary['costosPersonal'] ?? 0;
  if (personalCost > 0) breakdown['Personal/Sueldos'] = personalCost;
  return AsyncValue.data(breakdown);
});

final topClientsProvider = Provider<AsyncValue<List<MapEntry<String, double>>>>((ref) {
  final trips = ref.watch(monthlyTripsProvider).value ?? [];
  final Map<String, double> clientMap = {};
  for (final t in trips) {
    if (!t.isRealizadoOperativo) continue;
    final clientName = t.client.isEmpty ? 'Sin cliente' : t.client;
    clientMap[clientName] = (clientMap[clientName] ?? 0) + t.value;
  }
  final sorted = clientMap.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  return AsyncValue.data(sorted.take(5).toList());
});

final topRoutesProvider = Provider<AsyncValue<List<MapEntry<String, int>>>>((ref) {
  final trips = ref.watch(monthlyTripsProvider).value ?? [];
  final Map<String, int> routeMap = {};
  for (final t in trips) {
    if (!t.isRealizadoOperativo) continue;
    final r = '${t.origin} → ${t.destination}';
    routeMap[r] = (routeMap[r] ?? 0) + 1;
  }
  final sorted = routeMap.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  return AsyncValue.data(sorted.take(5).toList());
});

final routeProfitabilityProvider = Provider<AsyncValue<List<RouteProfitability>>>((ref) {
  final trips = ref.watch(monthlyTripsProvider).value ?? [];
  final expenses = ref.watch(monthlyExpensesProvider).value ?? [];
  final choferes = ref.watch(choferesProvider).value ?? [];
  final config = ref.watch(companyConfigProvider).value ?? CompanyConfigModel(idEmpresa: '');
  
  final results = ChileanFinancialCalculator.calculateRouteProfitability(
    allTrips: trips,
    allExpenses: expenses,
    allDrivers: choferes,
    config: config,
    vehicles: (ref.watch(adminVehiclesProvider).value ?? []).where((v) => v.isTractocamion).toList(),
  );
  
  return AsyncValue.data(results);
});

final trendProvider = FutureProvider.autoDispose<List<TrendData>>((ref) async {
  final userScope = ref.watch(
    currentUserProfileProvider.select(
      (u) => (isLoading: u.isLoading, idEmpresa: u.value?.idEmpresa ?? ''),
    ),
  );
  if (userScope.isLoading && userScope.idEmpresa.isEmpty) {
    await ref.read(currentUserProfileProvider.future);
    return const <TrendData>[];
  }
  final idEmpresa = userScope.idEmpresa;
  if (idEmpresa.isEmpty) return const <TrendData>[];

  final selectedMonth = ref.watch(selectedMonthProvider);
  final selectedMonthKey = CierreMensualService.monthKeyFromDate(selectedMonth);
  final now = DateTime.now();
  final windowMonths = List<DateTime>.generate(
    6,
    (idx) => DateTime(now.year, now.month - (5 - idx), 1),
  );
  final selectedInWindow = windowMonths.any(
    (m) => CierreMensualService.monthKeyFromDate(m) == selectedMonthKey,
  );

  final configFuture = ref.watch(companyConfigProvider.future);
  final cierresFuture = ref.watch(cierresMensualesProvider.future);
  final choferesFuture = ref.watch(choferesProvider.future);
  final vehiclesFuture = ref.watch(adminVehiclesProvider.future);
  final liveTripsFuture =
      selectedInWindow ? ref.watch(monthlyTripsProvider.future) : null;
  final liveExpensesFuture =
      selectedInWindow ? ref.watch(monthlyExpensesProvider.future) : null;

  final (configRaw, cierresMap, choferes, allVehicles) = await (
    configFuture,
    cierresFuture,
    choferesFuture,
    vehiclesFuture,
  ).wait;
  final List<TripModel>? liveSelectedTrips =
      liveTripsFuture != null ? await liveTripsFuture : null;
  final List<ExpenseModel>? liveSelectedExpenses =
      liveExpensesFuture != null ? await liveExpensesFuture : null;

  final config = configRaw ?? CompanyConfigModel(idEmpresa: idEmpresa);
  final vehicles = allVehicles.where((v) => v.isTractocamion).toList();
  final repo = ref.read(adminRepositoryProvider);
  final results = <TrendData>[];
  final months = ['Ene', 'Feb', 'Mar', 'Abr', 'May', 'Jun', 'Jul', 'Ago', 'Sep', 'Oct', 'Nov', 'Dic'];

  for (int i = 5; i >= 0; i--) {
    final month = DateTime(now.year, now.month - i, 1);
    final monthKey = CierreMensualService.monthKeyFromDate(month);
    final cierre = cierresMap[monthKey];

    if (cierre != null && i > 0) {
      results.add(TrendData(
        label: months[month.month - 1],
        ingresos: cierre.ingresosNetos,
        gastos: cierre.gastosBrutos,
        margen: cierre.resultadoOperacional,
      ));
      continue;
    }

    final List<TripModel> trips;
    final List<ExpenseModel> expenses;
    if (monthKey == selectedMonthKey &&
        liveSelectedTrips != null &&
        liveSelectedExpenses != null) {
      // Reutilizar streams vivos del mes seleccionado sin repetir .get()
      trips = liveSelectedTrips;
      expenses = liveSelectedExpenses;
    } else {
      trips = await repo.getTripsForMonth(idEmpresa, month);
      expenses = await repo.getExpensesForMonth(idEmpresa, month);
    }

    final utmValue = config.utmHistory[monthKey];
    final dieselValue = config.getDieselManualForMonth(monthKey);

    final summary = ChileanFinancialCalculator.calculateCompanySummary(
      allDrivers: choferes,
      monthlyTrips: trips,
      directExpenses: expenses,
      config: config,
      vehicles: vehicles,
      customUtmValue: utmValue,
      customDieselValue: dieselValue,
    );

    results.add(TrendData(
      label: months[month.month - 1],
      ingresos: summary['ingresosNetos'] ?? 0,
      gastos: summary['gastosBrutos'] ?? 0,
      margen: summary['resultadoOperacional'] ?? 0,
    ));
  }
  return results;
});

// ─── LIQUIDACIONES ──────────────────────────────────────────────────────────

/// Filtra en memoria las liquidaciones por [vehicleId] sin mutar la lista base (`PRF-012`).
List<LiquidacionModel> filterLiquidacionesByVehicle(
  List<LiquidacionModel> liquidaciones,
  String? vehicleId,
) {
  if (vehicleId == null || vehicleId.isEmpty) {
    return List<LiquidacionModel>.unmodifiable(liquidaciones);
  }
  return liquidaciones
      .where((liq) => liq.detalleCruce?.any((d) => d['vehicleId'] == vehicleId) ?? false)
      .toList();
}

/// Stream mensual de liquidaciones desacoplado de `selectedVehicleProvider` (`PRF-012`).
/// Cambiar de vehículo ya no destruye ni re-abre el stream de Firestore.
final monthlyLiquidacionesProvider =
    StreamProvider.autoDispose<List<LiquidacionModel>>((ref) {
  final idEmpresa = ref.watch(
    currentUserProfileProvider.select((u) => u.value?.idEmpresa ?? ''),
  );
  final month = ref.watch(selectedMonthProvider);
  if (idEmpresa.isEmpty) return Stream.value(const <LiquidacionModel>[]);
  return ref.read(adminRepositoryProvider).watchLiquidaciones(idEmpresa, month: month);
});

final liquidacionesProvider =
    Provider.autoDispose<AsyncValue<List<LiquidacionModel>>>((ref) {
  final baseAsync = ref.watch(monthlyLiquidacionesProvider);
  final vehicleId = ref.watch(selectedVehicleProvider);
  return baseAsync.whenData(
    (list) => filterLiquidacionesByVehicle(list, vehicleId),
  );
});

// ─── CONCILIACIÓN ZIYU ───────────────────────────────────────────────────────

class ZiyuConciliationState {
  final String? fileName;
  final bool isProcessing;
  final List<ReconciliationResult>? results;
  final Map<String, int>? summary;

  ZiyuConciliationState({this.fileName, this.isProcessing = false, this.results, this.summary});

  ZiyuConciliationState copyWith({String? fileName, bool? isProcessing, List<ReconciliationResult>? results, Map<String, int>? summary}) {
    return ZiyuConciliationState(
      fileName: fileName ?? this.fileName,
      isProcessing: isProcessing ?? this.isProcessing,
      results: results ?? this.results,
      summary: summary ?? this.summary,
    );
  }
}

class ZiyuConciliationNotifier extends Notifier<ZiyuConciliationState> {
  @override
  ZiyuConciliationState build() => ZiyuConciliationState();
  void setProcessing(bool value) => state = state.copyWith(isProcessing: value);
  void setResults(String fileName, List<ReconciliationResult> results, Map<String, int> summary) {
    state = ZiyuConciliationState(fileName: fileName, results: results, summary: summary, isProcessing: false);
  }
  void clear() => state = ZiyuConciliationState();
}

final ziyuConciliationProvider = NotifierProvider<ZiyuConciliationNotifier, ZiyuConciliationState>(() => ZiyuConciliationNotifier());
