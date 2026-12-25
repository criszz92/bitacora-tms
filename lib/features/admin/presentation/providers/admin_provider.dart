import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../chat/domain/models/fleet_message_model.dart';
import '../../../trips/domain/services/fuzzy_search_service.dart';
import '../../../trips/domain/services/route_mission_service.dart';
import '../../../trips/domain/services/route_tariff_baseline_service.dart';
import '../../data/repositories/admin_repository.dart';
import '../../domain/services/cierre_mensual_service.dart';
import '../../domain/services/web_idle_detector.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/shift_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../../trips/domain/models/viatico_model.dart';
import '../../../auth/domain/models/company_model.dart';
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
import 'admin_session_store.dart';

export 'admin_session_store.dart';

/// Índices de pestañas del Panel Admin que requieren tiempo real en vivo (Bloque 2 — Sección 8.3).
const int kAdminTabDashboard = 0;
const int kAdminTabDispatchCentral = 1;
const int kAdminTabControlTower = 2;

/// Instancia de Firestore inyectable para pruebas de contención y conteo exacto de listeners.
final adminFirestoreProvider = Provider<FirebaseFirestore>(
  (ref) => FirebaseFirestore.instance,
);

/// Índice de la pestaña activa del Panel Admin.
class ActiveAdminTabNotifier extends Notifier<int> {
  @override
  int build() => kAdminTabDashboard;

  void setTab(int index) {
    if (state != index) {
      state = index;
    }
  }
}

final activeAdminTabIndexProvider =
    NotifierProvider<ActiveAdminTabNotifier, int>(ActiveAdminTabNotifier.new);

/// Activa el *Idle Timeout* en Flutter Web (`kIsWeb`). Sobreescribible en tests VM.
final webIdleEnabledProvider = Provider<bool>((ref) => kIsWeb);

/// Tiempo de inactividad prolongada antes de pausar listeners en Web (~15 min).
final webIdleInactivityDurationProvider = Provider<Duration>(
  (ref) => const Duration(minutes: 15),
);

/// Reloj inyectable para pruebas determinísticas con `fakeAsync`.
final webIdleNowProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// Monitor Riverpod de visibilidad de pestaña (`visibilityState == 'hidden'`) e inactividad Web.
class WebIdleMonitorNotifier extends Notifier<WebIdleState> {
  WebIdleController? _controller;

  @override
  WebIdleState build() {
    final enabled = ref.watch(webIdleEnabledProvider);
    final timeout = ref.watch(webIdleInactivityDurationProvider);
    final nowProvider = ref.watch(webIdleNowProvider);

    final ctrl = WebIdleController(
      enabled: enabled,
      inactivityTimeout: timeout,
      nowProvider: nowProvider,
      onStateChanged: (next) {
        state = next;
      },
    );
    _controller = ctrl;
    ctrl.start(attachDomListeners: kIsWeb);
    ref.onDispose(() {
      ctrl.dispose();
      _controller = null;
    });
    return ctrl.state;
  }

  void handleVisibilityChanged(bool isHidden) {
    _controller?.handleVisibilityChanged(isHidden);
  }

  void recordUserActivity({bool force = false}) {
    _controller?.recordUserActivity(force: force);
  }
}

final webIdleMonitorProvider =
    NotifierProvider<WebIdleMonitorNotifier, WebIdleState>(
  WebIdleMonitorNotifier.new,
);

/// Indica si el panel Web está pausado por pestaña oculta o inactividad prolongada.
final isWebIdlePausedProvider = Provider<bool>(
  (ref) => ref.watch(webIdleMonitorProvider.select((s) => s.isPaused)),
);

/// `true` únicamente cuando la pestaña activa es `Despacho Central` (1) o `Torre de Control` (2)
/// y el navegador NO está pausado por *Idle Timeout*.
final isAdminRealtimeTabActiveProvider = Provider<bool>((ref) {
  final tab = ref.watch(activeAdminTabIndexProvider);
  final paused = ref.watch(isWebIdlePausedProvider);
  return !paused && (tab == kAdminTabDispatchCentral || tab == kAdminTabControlTower);
});

/// Stream que permanece en estado loading sin emitir datos falsos ni cerrarse mientras
/// resuelve `currentUserProfileProvider` durante el cold-start.
Stream<T> _pendingProfileStream<T>() => Stream<T>.multi((_) {});

// Repositorio singleton del admin
final adminRepositoryProvider = Provider<AdminRepository>((ref) {
  return AdminRepository(
    db: ref.watch(adminFirestoreProvider),
    cierreService: ref.watch(cierreMensualServiceProvider),
  );
});

final cierreMensualServiceProvider = Provider<CierreMensualService>((ref) {
  final service = CierreMensualService(
    firestore: ref.watch(adminFirestoreProvider),
  );
  ref.onDispose(service.dispose);
  return service;
});

/// Caché de sesión compartida por `idEmpresa` para eliminar re-suscripciones y lecturas repetidas
/// al navegar entre módulos del Panel Web (Bloque 2 — Sección 8.3).
final adminSessionStoreProvider = Provider<AdminSessionStore>((ref) {
  final idEmpresa = ref.watch(
    currentUserProfileProvider.select((u) => u.value?.idEmpresa ?? ''),
  );
  final repo = ref.watch(adminRepositoryProvider);
  final fuzzy = ref.watch(fuzzySearchProvider);
  final store = AdminSessionStore(
    idEmpresa: idEmpresa,
    repo: repo,
    fuzzySearchService: fuzzy,
    onClientsSynced: (clients) {
      syncTenantClientCatalogs(clients: clients, fuzzySearchService: fuzzy);
    },
  );

  // Resincronización incremental selectiva solo al volver de una pausa (Idle Timeout).
  ref.listen<int>(
    webIdleMonitorProvider.select((s) => s.resumeEpoch),
    (prev, next) {
      if (prev != null && next > prev) {
        final pauseDuration = ref.read(webIdleMonitorProvider).lastPauseDuration;
        store.handleIdleResumed(pauseDuration);
      }
    },
  );

  ref.onDispose(store.dispose);
  return store;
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
  return ref.watch(adminSessionStoreProvider).watchCierresSession();
});

final aiAnalyticServiceProvider = Provider<AIAnalyticService>((ref) {
  final service = AIAnalyticService();
  ref.onDispose(service.dispose);
  return service;
});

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
  static const int maxMessages = 40;

  @override
  AsyncValue<List<ChatMessage>> build() => const AsyncValue.data([]);

  List<ChatMessage> _trimMessages(List<ChatMessage> list) {
    if (list.length <= maxMessages) return list;
    return list.sublist(list.length - maxMessages);
  }

  Future<void> sendMessage(String text, List<RouteProfitability> data) async {
    final currentMessages = state.value ?? [];
    final newUserMessage = ChatMessage(role: 'user', content: text, timestamp: DateTime.now());
    
    state = AsyncValue.data(_trimMessages([...currentMessages, newUserMessage]));

    try {
      // Preparar historial acotado para la API
      final history = currentMessages.map((m) => {'role': m.role, 'content': m.content}).toList();
      
      final response = await ref.read(aiAnalyticServiceProvider).askOperationalAssistant(
        question: text,
        data: data,
        history: history,
      );

      final aiMessage = ChatMessage(role: 'assistant', content: response, timestamp: DateTime.now());
      state = AsyncValue.data(_trimMessages([...(state.value ?? const []), aiMessage]));
    } catch (e, s) {
      state = AsyncValue.error(e, s);
    }
  }

  void clear() => state = const AsyncValue.data([]);
}

final operationalChatProvider = NotifierProvider<OperationalChatNotifier, AsyncValue<List<ChatMessage>>>(() => OperationalChatNotifier());

final taxIndicatorServiceProvider = Provider<TaxIndicatorService>((ref) {
  final service = TaxIndicatorService();
  ref.onDispose(service.dispose);
  return service;
});

/// Provider que vigila si el mes seleccionado tiene UTM y sincroniza UF + UTM con estado transparente (`CNT-037`).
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

/// Evalúa en segundo plano la salud/frescura de UF y UTM para el mes seleccionado (`CNT-037`).
/// Expone `isStale`, `isFallback`, `lastUpdatedAt` y `staleWarningMessage` para alertas no bloqueantes.
final taxIndicatorsHealthProvider = FutureProvider.autoDispose<TaxIndicatorsHealth>((ref) async {
  final month = ref.watch(selectedMonthProvider);
  final config = ref.watch(companyConfigProvider).value;
  final service = ref.read(taxIndicatorServiceProvider);
  return service.evaluateIndicatorsHealth(
    referenceMonth: month,
    persistedUtmHistory: config?.utmHistory ?? const {},
    fallbackUtmValue: config?.valorUTM,
  );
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

// ─── STREAMS DE DATOS BASE (respaldados por AdminSessionStore .get() en sesión) ───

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
  return ref.watch(adminSessionStoreProvider).watchMonthlyTrips(month);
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
  return ref.watch(adminSessionStoreProvider).watchMonthlyExpenses(month);
});

/// Ventana acotada de gastos de los últimos 90 días para Estanque Digital (`CNT-034`),
/// deduplicada en memoria con `monthlyExpensesProvider` vía `AdminSessionStore` (0 `.snapshots()`).
final recentFuelExpensesProvider = StreamProvider.autoDispose<List<ExpenseModel>>((ref) {
  final userScope = ref.watch(
    currentUserProfileProvider.select(
      (u) => (isLoading: u.isLoading, idEmpresa: u.value?.idEmpresa ?? ''),
    ),
  );
  if (userScope.isLoading && userScope.idEmpresa.isEmpty) {
    return _pendingProfileStream<List<ExpenseModel>>();
  }
  if (userScope.idEmpresa.isEmpty) return Stream.value(const <ExpenseModel>[]);
  return ref.watch(adminSessionStoreProvider).watchRecentFuelExpenses();
});

final monthlyShiftsProvider = StreamProvider.autoDispose<List<ShiftModel>>((ref) {
  final idEmpresa = ref.watch(
    currentUserProfileProvider.select((u) => u.value?.idEmpresa ?? ''),
  );
  final month = ref.watch(selectedMonthProvider);
  if (idEmpresa.isEmpty) return Stream.value(const <ShiftModel>[]);
  return ref.watch(adminSessionStoreProvider).watchMonthlyShifts(month);
});

/// Deprecated en Panel Web: mantiene compatibilidad reutilizando el mes seleccionado en sesión
/// sin abrir un listener ilimitado sobre toda la colección `viajes`.
final allTripsProvider = StreamProvider.autoDispose<List<TripModel>>((ref) {
  final idEmpresa = ref.watch(
    currentUserProfileProvider.select((u) => u.value?.idEmpresa ?? ''),
  );
  final month = ref.watch(selectedMonthProvider);
  if (idEmpresa.isEmpty) return Stream.value(const <TripModel>[]);
  return ref.watch(adminSessionStoreProvider).watchMonthlyTrips(month);
});

/// Línea base histórica acotada (últimos 90 días, máx. 200 viajes) de tarifas por ruta
/// (ORIGEN ➔ CLIENTE ➔ DESTINO) para detección de fraude.
/// Para choferes (no ADMIN/SUPER_ADMIN), filtra estrictamente por `idChofer == uid`.
/// Cacheada en `AdminSessionStore` para evitar releer 200 docs al navegar entre pestañas.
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
  return ref.watch(adminSessionStoreProvider).getRouteTariffBaseline(
        driverUid: isAdmin ? null : scope.uid,
        days: 90,
        limit: 200,
      );
});

/// Deprecated en Panel Web: reutiliza la ventana acotada de 90 días en `AdminSessionStore`
/// sin abrir un tercer listener `.snapshots()` sobre `gastos`.
final allExpensesProvider = StreamProvider.autoDispose<List<ExpenseModel>>((ref) {
  final idEmpresa = ref.watch(
    currentUserProfileProvider.select((u) => u.value?.idEmpresa ?? ''),
  );
  if (idEmpresa.isEmpty) return Stream.value(const <ExpenseModel>[]);
  return ref.watch(adminSessionStoreProvider).watchRecentFuelExpenses();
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
  return ref.watch(adminSessionStoreProvider).watchChoferesSession();
});

/// Cuentas administrativas (`ADMIN` / `SUPER_ADMIN`) de la empresa servidas desde la misma
/// consulta `.get()` en caché de `AdminSessionStore` (`0` lecturas extra, `0` índices nuevos).
final companyAdminsProvider = StreamProvider<List<UserModel>>((ref) {
  final userScope = ref.watch(
    currentUserProfileProvider.select(
      (u) => (isLoading: u.isLoading, idEmpresa: u.value?.idEmpresa ?? ''),
    ),
  );
  if (userScope.isLoading && userScope.idEmpresa.isEmpty) {
    return _pendingProfileStream<List<UserModel>>();
  }
  if (userScope.idEmpresa.isEmpty) return Stream.value(const <UserModel>[]);
  return ref.watch(adminSessionStoreProvider).watchCompanyAdminsSession();
});

/// Invitaciones recientes de conductores de la empresa (`rol == 'CHOFER'` o legacy sin rol).
/// Filtra en memoria las invitaciones `rol == 'ADMIN'` emitidas por `SUPER_ADMIN`
/// manteniendo el índice existente `invitaciones: idEmpresa ASC, creadaEn DESC` (0 lecturas/índices extra).
final companyInvitationsProvider =
    StreamProvider.autoDispose<List<InvitationModel>>((ref) {
  final idEmpresa = ref.watch(
    currentUserProfileProvider.select((u) => u.value?.idEmpresa ?? ''),
  );
  if (idEmpresa.isEmpty) return Stream.value(const <InvitationModel>[]);
  return ref
      .watch(adminSessionStoreProvider)
      .watchInvitations()
      .map(InvitationModel.filterForDriverManagement);
});

/// Vehículos de la empresa: `.snapshots()` en vivo SOLO en `Despacho Central` (Tab 1) y
/// `Torre de Control` (Tab 2) con pestaña activa. En el resto de vistas o durante *Idle Timeout*
/// sirve desde `AdminSessionStore` (`0` listeners Firestore).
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

  final store = ref.watch(adminSessionStoreProvider);
  final useLiveRealtime = ref.watch(isAdminRealtimeTabActiveProvider);
  if (!useLiveRealtime) {
    return store.watchVehiclesSession();
  }

  final repo = ref.read(adminRepositoryProvider);
  return Stream<List<VehicleModel>>.multi((emitter) {
    final cached = store.cachedVehicles;
    if (cached != null) {
      emitter.add(cached);
    }
    store.registerLiveSnapshotStart();
    final sub = repo.watchVehicles(userScope.idEmpresa).listen(
      (list) {
        store.seedLiveVehicles(list);
        emitter.add(list);
      },
      onError: emitter.addError,
    );
    emitter.onCancel = () {
      store.registerLiveSnapshotStop();
      return sub.cancel();
    };
  });
});

final adminViaticosProvider = StreamProvider.autoDispose<List<ViaticoModel>>((ref) {
  final idEmpresa = ref.watch(
    currentUserProfileProvider.select((u) => u.value?.idEmpresa ?? ''),
  );
  if (idEmpresa.isEmpty) return Stream.value(const <ViaticoModel>[]);
  return ref.watch(adminSessionStoreProvider).watchViaticos();
});

/// Conteo acotado de viáticos pendientes para el badge lateral del Admin (`PRF-012`).
/// Deduplicado en memoria con `adminViaticosProvider` vía `AdminSessionStore` (0 `.snapshots()`).
final pendingViaticosCountProvider = StreamProvider.autoDispose<int>((ref) {
  final idEmpresa = ref.watch(
    currentUserProfileProvider.select((u) => u.value?.idEmpresa ?? ''),
  );
  if (idEmpresa.isEmpty) return Stream.value(0);
  return ref.watch(adminSessionStoreProvider).watchPendingViaticosCount();
});

final adminIncidenciasProvider = StreamProvider.autoDispose<List<IncidenciaModel>>((ref) {
  final idEmpresa = ref.watch(
    currentUserProfileProvider.select((u) => u.value?.idEmpresa ?? ''),
  );
  if (idEmpresa.isEmpty) return Stream.value(const <IncidenciaModel>[]);
  return ref.watch(adminSessionStoreProvider).watchIncidencias();
});

/// Avisos masivos del panel Web (`empresas/{idEmpresa}/mensajes`, `channelType == 'announcements'`)
/// servidos vía `.get()` acotado/incremental desde `AdminSessionStore` sin tocar el chat móvil.
final adminAnnouncementsProvider =
    StreamProvider.autoDispose<List<FleetMessageModel>>((ref) {
  final idEmpresa = ref.watch(
    currentUserProfileProvider.select((u) => u.value?.idEmpresa ?? ''),
  );
  if (idEmpresa.isEmpty) return Stream.value(const <FleetMessageModel>[]);
  return ref.watch(adminSessionStoreProvider).watchAnnouncements();
});

// ─── STREAMS AUTO-DISPOSE DE DESPACHO CENTRAL Y CLIENTES ─────────────────────

/// Sincroniza en memoria los catálogos de búsqueda difusa (`FuzzySearchService`) y
/// geocercas por cliente (`RouteMissionService`) a partir del stream `clientes` del tenant,
/// sin abrir listeners Firestore adicionales (`B09B` / `SEC-012`).
void syncTenantClientCatalogs({
  required List<ClientTariffModel> clients,
  required FuzzySearchService fuzzySearchService,
}) {
  final searchableClients = <String>{};
  final clientGeofences = <String, String>{};
  for (final client in clients) {
    final name = client.razonSocial.trim();
    if (name.isNotEmpty) {
      searchableClients.add(name);
      if (client.geocercasAsociadas.isNotEmpty) {
        final primaryGeo = client.geocercasAsociadas.first.trim();
        if (primaryGeo.isNotEmpty) {
          clientGeofences[name] = primaryGeo;
        }
      }
    }
    for (final tramo in client.tramosContratados) {
      final planta = tramo.clientePlanta.trim();
      if (planta.isNotEmpty) {
        searchableClients.add(planta);
      }
    }
  }
  fuzzySearchService.loadClients(searchableClients);
  RouteMissionService.configureTenantCatalog(clientGeofences: clientGeofences);
}

/// Stream memoizado por empresa de clientes y tarifarios (reutilizado en Despacho y Tarifario).
/// Alimenta automáticamente [FuzzySearchService] y [RouteMissionService] con los clientes del tenant
/// desde `AdminSessionStore` (`.get()` acotado en sesión, 0 `.snapshots()`).
final companyClientsProvider =
    StreamProvider.autoDispose.family<List<ClientTariffModel>, String>((ref, idEmpresa) {
  final fuzzy = ref.read(fuzzySearchProvider);
  if (idEmpresa.isEmpty) {
    fuzzy.loadClients(const <String>[]);
    RouteMissionService.clearTenantCatalog();
    return Stream.value(const <ClientTariffModel>[]);
  }
  return ref.watch(adminSessionStoreProvider).watchClientsSession();
});

/// Notifier del mes evaluado en Despacho Central para la ventana mensual de jornadas Art. 25 bis (`CNT-017`).
class DispatchAvailabilityMonthNotifier extends Notifier<DateTime> {
  @override
  DateTime build() {
    final now = DateTime.now();
    return DateTime(now.year, now.month, 1);
  }

  void setMonth(DateTime date) {
    final target = DateTime(date.year, date.month, 1);
    if (state.year != target.year || state.month != target.month) {
      state = target;
    }
  }
}

/// Mes evaluado en Despacho Central para la ventana mensual de jornadas Art. 25 bis (`CNT-017`).
final dispatchAvailabilityMonthProvider =
    NotifierProvider<DispatchAvailabilityMonthNotifier, DateTime>(
  DispatchAvailabilityMonthNotifier.new,
);

/// Calcula el rango `[rangeStart, rangeEndExclusive)` para consultar jornadas de un mes
/// en Despacho Central, incluyendo [lookbackDays] días previos al día 1 para evaluar
/// conducción continua, descanso 8h/24h y rachas de días al cambio de mes (`CNT-017`).
({DateTime rangeStart, DateTime rangeEndExclusive}) computeDispatchShiftsRange(
  DateTime evaluatedMonth, {
  int lookbackDays = 7,
}) {
  final monthStart = DateTime(evaluatedMonth.year, evaluatedMonth.month, 1);
  final rangeStart = DateTime(monthStart.year, monthStart.month, monthStart.day - lookbackDays);
  final rangeEndExclusive = DateTime(monthStart.year, monthStart.month + 1, 1);
  return (rangeStart: rangeStart, rangeEndExclusive: rangeEndExclusive);
}

/// Construye la consulta acotada de `jornadas` para Despacho Central usando el índice
/// compuesto ya desplegado `jornadas (idEmpresa ASC, startTime DESC)` con rango mensual +
/// margen de lookback y `.limit(...)` seguro para Spark (`CNT-017`).
Query<Map<String, dynamic>> buildDispatchShiftsQuery(
  FirebaseFirestore db, {
  required String idEmpresa,
  required DateTime evaluatedMonth,
  int lookbackDays = 7,
  int limit = 350,
}) {
  final range = computeDispatchShiftsRange(evaluatedMonth, lookbackDays: lookbackDays);
  return db
      .collection('jornadas')
      .where('idEmpresa', isEqualTo: idEmpresa)
      .where('startTime', isGreaterThanOrEqualTo: range.rangeStart.toIso8601String())
      .where('startTime', isLessThan: range.rangeEndExclusive.toIso8601String())
      .orderBy('startTime', descending: true)
      .limit(limit);
}

/// Stream EN VIVO (exclusivo de Despacho Central) de jornadas del mes evaluado (+ margen previo de 7 días)
/// para disponibilidad Art. 25 bis (`CNT-017`). Se pausa automáticamente durante *Idle Timeout* Web.
final dispatchShiftsProvider =
    StreamProvider.autoDispose.family<List<ShiftModel>, String>((ref, idEmpresa) {
  if (idEmpresa.isEmpty) return Stream.value(const <ShiftModel>[]);
  final evaluatedMonth = ref.watch(dispatchAvailabilityMonthProvider);
  final store = ref.watch(adminSessionStoreProvider);
  final isPaused = ref.watch(isWebIdlePausedProvider);
  final db = ref.watch(adminFirestoreProvider);

  if (isPaused) {
    return Stream.value(
      store.cachedDispatchShiftsFor(evaluatedMonth) ?? const <ShiftModel>[],
    );
  }

  return Stream<List<ShiftModel>>.multi((emitter) {
    final cached = store.cachedDispatchShiftsFor(evaluatedMonth);
    if (cached != null) {
      emitter.add(cached);
    }
    store.registerLiveSnapshotStart();
    final sub = buildDispatchShiftsQuery(
      db,
      idEmpresa: idEmpresa,
      evaluatedMonth: evaluatedMonth,
    )
        .snapshots()
        .map((snap) => snap.docs.map((d) => ShiftModel.fromMap(d.data(), d.id)).toList())
        .listen(
      (list) {
        store.ingestLiveDispatchShifts(evaluatedMonth, list);
        emitter.add(list);
      },
      onError: emitter.addError,
    );
    emitter.onCancel = () {
      store.registerLiveSnapshotStop();
      return sub.cancel();
    };
  });
});

/// Stream EN VIVO (exclusivo de Despacho Central) de viajes recientes para disponibilidad,
/// cronograma y borradores. Se pausa automáticamente durante *Idle Timeout* Web e hidrata
/// la memoria compartida de `AdminSessionStore`.
final dispatchTripsProvider =
    StreamProvider.autoDispose.family<List<TripModel>, String>((ref, idEmpresa) {
  if (idEmpresa.isEmpty) return Stream.value(const <TripModel>[]);
  final store = ref.watch(adminSessionStoreProvider);
  final isPaused = ref.watch(isWebIdlePausedProvider);
  final db = ref.watch(adminFirestoreProvider);

  if (isPaused) {
    return Stream.value(store.cachedDispatchTrips ?? const <TripModel>[]);
  }

  return Stream<List<TripModel>>.multi((emitter) {
    final cached = store.cachedDispatchTrips;
    if (cached != null) {
      emitter.add(cached);
    }
    store.registerLiveSnapshotStart();
    final sub = db
        .collection('viajes')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .orderBy('startDate', descending: true)
        .limit(150)
        .snapshots()
        .map((snap) => snap.docs.map((d) => TripModel.fromMap(d.data(), d.id)).toList())
        .listen(
      (list) {
        store.ingestLiveDispatchTrips(list);
        emitter.add(list);
      },
      onError: emitter.addError,
    );
    emitter.onCancel = () {
      store.registerLiveSnapshotStop();
      return sub.cancel();
    };
  });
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
  return ref.watch(adminSessionStoreProvider).watchCompanyConfigSession();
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

/// Resuelve el remanente inicial aplicable a [targetMonthKey] con reajuste Art. 27 D.L. 825 (UTM),
/// respetando `periodoInicioRemanente` (jamás retroactivo) y sin tope arbitrario de 6 meses (`CNT-007`).
Future<({double remanenteClp, double? remanenteUtm, bool sinReajusteUtm})>
    _resolveCarryoverUpToMonth({
  required String idEmpresa,
  required String targetMonthKey,
  required CompanyConfigModel config,
  required Map<String, CierreMensualModel> cierresMap,
  required List<UserModel> choferes,
  required List<VehicleModel> vehicles,
  required AdminSessionStore store,
  required CierreMensualService cierreService,
}) async {
  final targetUtm = config.getUtmForMonth(targetMonthKey);
  final anchor = CierreMensualService.isValidMonthKey(config.periodoInicioRemanente)
      ? config.periodoInicioRemanente!.trim()
      : null;

  // CNT-007 Bug 2: Si se consulta un mes anterior a periodoInicioRemanente, el remanente es $0.
  if (anchor != null && targetMonthKey.compareTo(anchor) < 0) {
    return (remanenteClp: 0.0, remanenteUtm: 0.0, sinReajusteUtm: false);
  }

  // Si el mes es exactamente el mes-ancla configurado, usar saldo inicial.
  if (anchor != null && targetMonthKey == anchor) {
    final initClp = config.remanenteCreditoFiscalAcumulado;
    return (
      remanenteClp: initClp,
      remanenteUtm: initClp > 0 ? CierreMensualService.clpToUtm(initClp, targetUtm) : 0.0,
      sinReajusteUtm: false,
    );
  }

  final prevKey = CierreMensualService.previousMonthKey(targetMonthKey);

  // 1. Lectura O(1) desde cierre materializado del mes inmediatamente anterior (reajustado por UTM).
  if (cierresMap.containsKey(prevKey)) {
    return CierreMensualService.resolveCarryoverFromCierre(
      cierresMap[prevKey]!,
      targetUtm,
    );
  }

  // 2. Buscar el cierre materializado más reciente anterior a targetMonthKey (sin tope de 6 meses).
  final priorClosedKeys = cierresMap.keys
      .where((k) => k.compareTo(targetMonthKey) < 0)
      .toList()
    ..sort();

  double clpFallback = 0.0;
  double? runningUtm;
  bool fromLegacyWithoutUtm = false;
  bool isAnchorSeed = false;
  String? startActiveKey;

  if (priorClosedKeys.isNotEmpty) {
    final latestKey = priorClosedKeys.last;
    final latest = cierresMap[latestKey]!;
    clpFallback = latest.nuevoRemanenteFavor;
    runningUtm = latest.remanenteUtm;
    fromLegacyWithoutUtm = runningUtm == null && latest.nuevoRemanenteFavor > 0;
    startActiveKey = CierreMensualService.nextMonthKey(latestKey);
  } else if (anchor != null) {
    clpFallback = config.remanenteCreditoFiscalAcumulado;
    isAnchorSeed = true;
    startActiveKey = anchor;
  } else {
    // CNT-007: elimina el tope arbitrario de 6 meses usando 2 consultas .limit(1) Spark-safe.
    final earliestKey = await cierreService.findEarliestRecordMonthKey(idEmpresa);
    if (earliestKey == null || earliestKey.compareTo(targetMonthKey) >= 0) {
      final initClp = config.remanenteCreditoFiscalAcumulado;
      return (
        remanenteClp: initClp,
        remanenteUtm: initClp > 0 ? CierreMensualService.clpToUtm(initClp, targetUtm) : 0.0,
        sinReajusteUtm: false,
      );
    }
    clpFallback = config.remanenteCreditoFiscalAcumulado;
    isAnchorSeed = config.remanenteCreditoFiscalAcumulado > 0;
    startActiveKey = earliestKey;
  }

  if (startActiveKey.compareTo(prevKey) <= 0) {
    final activeMonths = CierreMensualService.monthsBetweenInclusive(startActiveKey, prevKey);
    for (final pKey in activeMonths) {
      final mDate = CierreMensualService.parseMonthKey(pKey);
      final pUtm = config.getUtmForMonth(pKey);
      final double monthRemClp;
      if (isAnchorSeed) {
        monthRemClp = clpFallback;
        isAnchorSeed = false;
      } else if (runningUtm != null) {
        monthRemClp = CierreMensualService.utmToClp(runningUtm, pUtm);
      } else {
        monthRemClp = clpFallback;
      }

      final mTrips = await store.getMonthlyTrips(mDate);
      final mExpenses = await store.getMonthlyExpenses(mDate);
      final pDiesel = config.getDieselManualForMonth(pKey) ?? config.precioDieselNeto;

      final mSummary = ChileanFinancialCalculator.calculateCompanySummary(
        allDrivers: choferes,
        monthlyTrips: mTrips,
        directExpenses: mExpenses,
        config: config,
        vehicles: vehicles,
        customUtmValue: pUtm,
        customDieselValue: pDiesel,
        customRemanenteAnterior: monthRemClp,
        periodDate: mDate,
      );
      final nuevoRemClp = mSummary['nuevoRemanenteFavor'] ?? 0.0;
      clpFallback = nuevoRemClp;
      runningUtm = nuevoRemClp > 0 ? CierreMensualService.clpToUtm(nuevoRemClp, pUtm) : 0.0;
      fromLegacyWithoutUtm = false;
    }
  }

  if (isAnchorSeed) {
    return (
      remanenteClp: clpFallback,
      remanenteUtm: clpFallback > 0 ? CierreMensualService.clpToUtm(clpFallback, targetUtm) : 0.0,
      sinReajusteUtm: false,
    );
  }
  if (runningUtm != null) {
    return (
      remanenteClp: CierreMensualService.utmToClp(runningUtm, targetUtm),
      remanenteUtm: runningUtm,
      sinReajusteUtm: false,
    );
  }
  return (
    remanenteClp: clpFallback,
    remanenteUtm: null,
    sinReajusteUtm: fromLegacyWithoutUtm,
  );
}

/// Calcula el remanente inicial aplicable al mes seleccionado leyendo primero el cierre
/// materializado del mes anterior (con reajuste UTM Art. 27 D.L. 825) y consultando Firestore
/// solo para meses abiertos posteriores sin tope arbitrario de 6 meses (`CNT-007`).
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

  final resolved = await _resolveCarryoverUpToMonth(
    idEmpresa: idEmpresa,
    targetMonthKey: monthKey,
    config: config,
    cierresMap: cierresMap,
    choferes: choferes,
    vehicles: vehicles,
    store: ref.read(adminSessionStoreProvider),
    cierreService: ref.read(cierreMensualServiceProvider),
  );
  return resolved.remanenteClp;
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
  final store = ref.read(adminSessionStoreProvider);

  final resolvedInitial = await _resolveCarryoverUpToMonth(
    idEmpresa: idEmpresa,
    targetMonthKey: startWindowKey,
    config: config,
    cierresMap: cierresMap,
    choferes: choferes,
    vehicles: vehicles,
    store: store,
    cierreService: ref.read(cierreMensualServiceProvider),
  );

  final List<TripModel> windowTrips = [];
  final List<ExpenseModel> windowExpenses = [];
  for (int i = 2; i >= 0; i--) {
    final m = DateTime(month.year, month.month - i, 1);
    if (i == 0) {
      // Reutilizar memoria de sesión del mes seleccionado sin repetir .get()
      windowTrips.addAll(selectedMonthTrips);
      windowExpenses.addAll(selectedMonthExpenses);
    } else {
      windowTrips.addAll(await store.getMonthlyTrips(m));
      windowExpenses.addAll(await store.getMonthlyExpenses(m));
    }
  }

  return (
    trips: windowTrips,
    expenses: windowExpenses,
    initialRemanente: resolvedInitial.remanenteClp,
    cierres: cierresMap,
  );
});

/// Stream del documento del tenant (`empresas/{idEmpresa}`: Razón Social y RUT — `CNT-019`).
final currentCompanyProvider = StreamProvider<CompanyModel?>((ref) {
  final userScope = ref.watch(
    currentUserProfileProvider.select(
      (u) => (isLoading: u.isLoading, idEmpresa: u.value?.idEmpresa ?? ''),
    ),
  );
  if (userScope.isLoading && userScope.idEmpresa.isEmpty) {
    return _pendingProfileStream<CompanyModel?>();
  }
  if (userScope.idEmpresa.isEmpty) return Stream.value(null);
  return ref.watch(adminSessionStoreProvider).watchCompanySession();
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
  final effectiveUtm = utmValue ?? config.valorUTM;
  final dieselValue = config.getDieselManualForMonth(monthKey);
  final anchor = CierreMensualService.isValidMonthKey(config.periodoInicioRemanente)
      ? config.periodoInicioRemanente!.trim()
      : null;

  // Prioridad Spark: usar cierre materializado del mes previo reajustado por UTM si existe.
  // Respetar mes-ancla (0 si monthKey < anchor) para cerrar CNT-007.
  final double remanenteAcumuladoMes;
  if (anchor != null && monthKey.compareTo(anchor) < 0) {
    remanenteAcumuladoMes = 0.0;
  } else if (anchor != null && monthKey == anchor) {
    remanenteAcumuladoMes = config.remanenteCreditoFiscalAcumulado;
  } else if (cierresMap.containsKey(prevMonthKey)) {
    remanenteAcumuladoMes = CierreMensualService.resolveCarryoverFromCierre(
      cierresMap[prevMonthKey]!,
      effectiveUtm,
    ).remanenteClp;
  } else if (cierresAsync.isLoading) {
    remanenteAcumuladoMes = 0.0;
  } else {
    final carryoverAsync = ref.watch(unclosedCarryoverProvider);
    remanenteAcumuladoMes = carryoverAsync.value ?? 0.0;
  }

  // CNT-022: cuando se filtra por 1 vehículo, prorratear nómina fija según participación real en esa unidad
  final Map<String, double>? prorationWeights = matchedVehicleObj != null
      ? ChileanFinancialCalculator.computeDriverProrationForVehicle(
          vehicle: matchedVehicleObj,
          allDrivers: choferes,
          allCompanyMonthlyTrips: trips,
        )
      : null;

  final summary = ChileanFinancialCalculator.calculateCompanySummary(
    allDrivers: choferes,
    monthlyTrips: filteredTrips,
    directExpenses: filteredExpenses,
    config: config,
    vehicles: matchedVehicleObj != null ? [matchedVehicleObj] : vehicles,
    customUtmValue: utmValue,
    customDieselValue: dieselValue,
    customRemanenteAnterior: remanenteAcumuladoMes,
    periodDate: month,
    driverProrationWeights: prorationWeights,
  );
  return AsyncValue.data(summary);
});

final kpiProvider = Provider<AsyncValue<KpiData>>((ref) {
  final summaryAsync = ref.watch(financialSummaryProvider);
  return summaryAsync.when(
    loading: () => const AsyncValue.loading(),
    error: (e, s) => AsyncValue.error(e, s),
    data: (summary) => AsyncValue.data(
      KpiData(
        totalViajes: (summary['totalViajes'] ?? 0).round(),
        summary: summary,
      ),
    ),
  );
});

// ─── ANALÍTICA Y TENDENCIAS ───────────────────────────────────────────────────

final expenseBreakdownProvider = Provider<AsyncValue<Map<String, double>>>((ref) {
  final summary = ref.watch(financialSummaryProvider).value ?? {};
  final allExpenses = ref.watch(monthlyExpensesProvider).value ?? [];
  final selectedVehicleId = ref.watch(selectedVehicleProvider);
  final config = ref.watch(companyConfigProvider).value ?? CompanyConfigModel(idEmpresa: '');
  final vehicles = ref.watch(adminVehiclesProvider).value ?? const <VehicleModel>[];
  final matchedFilterVehicle = selectedVehicleId != null
      ? TmsBackbone.findVehicle(selectedVehicleId, vehicles)
      : null;
  final expenses = matchedFilterVehicle != null
      ? allExpenses.where((e) => TmsBackbone.matchesVehicle(e.vehicleId, matchedFilterVehicle)).toList()
      : (selectedVehicleId != null
          ? allExpenses.where((e) => e.vehicleId == selectedVehicleId).toList()
          : allExpenses);
  final month = ref.watch(selectedMonthProvider);
  final monthKey = '${month.year}-${month.month.toString().padLeft(2, '0')}';
  final utmValue = config.getUtmForMonth(monthKey);
  final fiscalParams = config.resolveFiscalParamsForDate(month);
  // CNT-004: sin fallback forzado a 80%.
  final pctRecup = config.resolveLey19764Ratio(month);

  final Map<String, double> breakdown = {};
  for (final e in expenses) {
    final matchedVehicle = TmsBackbone.findVehicle(e.vehicleId, vehicles);
    final tax = TmsBackbone.calculateExpenseTaxBreakdown(
      expense: e,
      utmValue: utmValue,
      pctRecupIepd: pctRecup,
      ivaRate: fiscalParams.ivaRate,
      iepdBaseUtmPorM3: fiscalParams.iepdBaseUtmPorM3,
      vehicle: matchedVehicle,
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
  final selectedVehicleId = ref.watch(selectedVehicleProvider);
  final vehicles = ref.watch(adminVehiclesProvider).value ?? const <VehicleModel>[];
  final matchedFilterVehicle = selectedVehicleId != null
      ? TmsBackbone.findVehicle(selectedVehicleId, vehicles)
      : null;

  final Map<String, double> clientMap = {};
  for (final t in trips) {
    if (!t.isRealizadoOperativo) continue;
    if (matchedFilterVehicle != null && !TmsBackbone.matchesVehicle(t.vehicleId, matchedFilterVehicle)) {
      continue;
    } else if (selectedVehicleId != null && matchedFilterVehicle == null && t.vehicleId != selectedVehicleId) {
      continue;
    }
    final cleanName = t.client.trim();
    final clientName = cleanName.isEmpty ? 'Sin cliente' : cleanName;
    final amount = TmsBackbone.tripCommissionableAmount(t);
    clientMap[clientName] = (clientMap[clientName] ?? 0.0) + amount;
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
  final selectedMonth = ref.watch(selectedMonthProvider);
  
  final results = ChileanFinancialCalculator.calculateRouteProfitability(
    allTrips: trips,
    allExpenses: expenses,
    allDrivers: choferes,
    config: config,
    vehicles: (ref.watch(adminVehiclesProvider).value ?? []).where((v) => v.isTractocamion).toList(),
    periodDate: selectedMonth,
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
  final store = ref.read(adminSessionStoreProvider);
  final cierreService = ref.read(cierreMensualServiceProvider);
  final results = <TrendData>[];
  final months = ['Ene', 'Feb', 'Mar', 'Abr', 'May', 'Jun', 'Jul', 'Ago', 'Sep', 'Oct', 'Nov', 'Dic'];

  // CNT-007 Bug 3: mantener arrastre real en UTM en meses sin cierre (jamás reaplicar remanente inicial en cada mes).
  final firstWindowKey = CierreMensualService.monthKeyFromDate(windowMonths.first);
  final initialTrendCarry = await _resolveCarryoverUpToMonth(
    idEmpresa: idEmpresa,
    targetMonthKey: firstWindowKey,
    config: config,
    cierresMap: cierresMap,
    choferes: choferes,
    vehicles: vehicles,
    store: store,
    cierreService: cierreService,
  );
  double runningClpFallback = initialTrendCarry.remanenteClp;
  double? runningUtm = initialTrendCarry.remanenteUtm;
  bool isFirstUnadjusted = true;

  for (int i = 5; i >= 0; i--) {
    final month = DateTime(now.year, now.month - i, 1);
    final monthKey = CierreMensualService.monthKeyFromDate(month);
    final cierre = cierresMap[monthKey];

    if (cierre != null && i > 0) {
      runningClpFallback = cierre.nuevoRemanenteFavor;
      runningUtm = cierre.remanenteUtm;
      isFirstUnadjusted = false;
      // CNT-023: base 100% NETA (ingresosNetos - (gastosNetos + costosPersonal) == resultadoOperacional)
      results.add(TrendData(
        label: months[month.month - 1],
        ingresos: cierre.ingresosNetos,
        gastos: cierre.gastosNetos + cierre.costosPersonal,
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
      trips = await store.getMonthlyTrips(month);
      expenses = await store.getMonthlyExpenses(month);
    }

    final utmValue = config.utmHistory[monthKey];
    final effectiveUtm = utmValue ?? config.valorUTM;
    final dieselValue = config.getDieselManualForMonth(monthKey);
    final double monthRemanenteClp = isFirstUnadjusted
        ? runningClpFallback
        : (runningUtm != null
            ? CierreMensualService.utmToClp(runningUtm, effectiveUtm)
            : runningClpFallback);
    isFirstUnadjusted = false;

    final summary = ChileanFinancialCalculator.calculateCompanySummary(
      allDrivers: choferes,
      monthlyTrips: trips,
      directExpenses: expenses,
      config: config,
      vehicles: vehicles,
      customUtmValue: utmValue,
      customDieselValue: dieselValue,
      customRemanenteAnterior: monthRemanenteClp,
      periodDate: month,
    );

    final nuevoRemClp = summary['nuevoRemanenteFavor'] ?? 0.0;
    runningClpFallback = nuevoRemClp;
    runningUtm = nuevoRemClp > 0 ? CierreMensualService.clpToUtm(nuevoRemClp, effectiveUtm) : 0.0;

    // CNT-023: base 100% NETA homogénea (gastosNetos + costosPersonal)
    results.add(TrendData(
      label: months[month.month - 1],
      ingresos: summary['ingresosNetos'] ?? 0,
      gastos: (summary['gastosNetos'] ?? 0) + (summary['costosPersonal'] ?? 0),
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
  final normTarget = TmsBackbone.normalizePlate(vehicleId);
  return liquidaciones
      .where((liq) =>
          liq.detalleCruce?.any((d) {
            final v = (d['vehicleId'] ?? '').toString().trim();
            final p = (d['vehiclePlate'] ?? '').toString().trim();
            return v == vehicleId ||
                (normTarget.isNotEmpty &&
                    (TmsBackbone.normalizePlate(v) == normTarget ||
                        TmsBackbone.normalizePlate(p) == normTarget));
          }) ??
          false)
      .toList();
}

/// Stream mensual de liquidaciones desacoplado de `selectedVehicleProvider` (`PRF-012`),
/// respaldado por `AdminSessionStore` (`.get()` acotado/cacheado, 0 `.snapshots()`).
final monthlyLiquidacionesProvider =
    StreamProvider.autoDispose<List<LiquidacionModel>>((ref) {
  final idEmpresa = ref.watch(
    currentUserProfileProvider.select((u) => u.value?.idEmpresa ?? ''),
  );
  final month = ref.watch(selectedMonthProvider);
  if (idEmpresa.isEmpty) return Stream.value(const <LiquidacionModel>[]);
  return ref.watch(adminSessionStoreProvider).watchMonthlyLiquidaciones(month);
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
  final List<ZiyuRecord> ziyuRecords;
  final List<ReconciliationResult>? results;
  final Map<String, int>? summary;
  final int skippedRejectedCount;

  ZiyuConciliationState({
    this.fileName,
    this.isProcessing = false,
    this.ziyuRecords = const [],
    this.results,
    this.summary,
    this.skippedRejectedCount = 0,
  });

  ZiyuConciliationState copyWith({
    String? fileName,
    bool clearFileName = false,
    bool? isProcessing,
    List<ZiyuRecord>? ziyuRecords,
    List<ReconciliationResult>? results,
    Map<String, int>? summary,
    int? skippedRejectedCount,
  }) {
    return ZiyuConciliationState(
      fileName: clearFileName ? null : (fileName ?? this.fileName),
      isProcessing: isProcessing ?? this.isProcessing,
      ziyuRecords: ziyuRecords ?? this.ziyuRecords,
      results: results ?? this.results,
      summary: summary ?? this.summary,
      skippedRejectedCount: skippedRejectedCount ?? this.skippedRejectedCount,
    );
  }
}

class ZiyuConciliationNotifier extends Notifier<ZiyuConciliationState> {
  @override
  ZiyuConciliationState build() => ZiyuConciliationState();
  void setProcessing(bool value) => state = state.copyWith(isProcessing: value);
  void setResults(
    String? fileName,
    List<ReconciliationResult> results,
    Map<String, int> summary, {
    int skippedRejectedCount = 0,
    List<ZiyuRecord>? ziyuRecords,
  }) {
    final normalizedName = (fileName != null && fileName.trim().isNotEmpty) ? fileName.trim() : null;
    state = ZiyuConciliationState(
      fileName: normalizedName,
      ziyuRecords: ziyuRecords ?? state.ziyuRecords,
      results: results,
      summary: summary,
      isProcessing: false,
      skippedRejectedCount: skippedRejectedCount,
    );
  }
  void clear() => state = ZiyuConciliationState();
}

final ziyuConciliationProvider = NotifierProvider<ZiyuConciliationNotifier, ZiyuConciliationState>(() => ZiyuConciliationNotifier());
