import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:uuid/uuid.dart';
import '../../../../core/models/audit_log_model.dart';
import '../../../../core/models/payment_record.dart';
import '../../../../core/utils/chilean_holidays.dart';
import '../../../../core/utils/rut_validator.dart';
import '../../../../core/utils/security_utils.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../domain/services/antifraud_guard_service.dart';
import '../../domain/services/cierre_mensual_service.dart';
import '../../domain/services/dispatch_toll_estimator_service.dart';
import '../../domain/services/fleet_quota_service.dart';
import '../../domain/services/tenant_excel_importer_service.dart';
import '../../domain/services/trip_toll_audit_service.dart';
import '../../domain/services/viatico_automation_service.dart';
import '../../../trips/data/repositories/trip_repository.dart';
import '../../../trips/domain/services/container_validator.dart';
import '../../../trips/domain/services/mop_compliance_service.dart';
import '../../../trips/domain/services/route_mission_service.dart';
import '../../../trips/domain/models/trip_milestone.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/shift_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../../trips/domain/models/viatico_model.dart';
import '../../../auth/domain/models/company_model.dart';
import '../../../auth/domain/models/invitation_model.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../chat/domain/models/fleet_message_model.dart';
import '../../domain/models/client_tariff_model.dart';
import '../../domain/models/infraestructura_vial_model.dart';
import '../../domain/models/liquidacion_model.dart';
import '../../domain/models/company_config_model.dart';
import '../../domain/models/incidencia_model.dart';
import '../../domain/models/recurring_expense_model.dart';
import '../../domain/models/cotizacion_model.dart';

/// Temas de caché de sesión en memoria para sincronización selectiva del Panel Web (Bloque 2).
enum AdminCacheTopic {
  viajes,
  gastos,
  jornadas,
  vehiculos,
  choferes,
  viaticos,
  liquidaciones,
  incidencias,
  clientes,
  config,
  empresa,
  cierres,
  invitaciones,
  cotizaciones,
  anuncios,
  cuentasPorPagar,
  mantenimientos,
}

/// Evento emitido localmente tras una mutación confirmada en `AdminRepository` o vistas Web.
class AdminCacheMutationEvent {
  final String idEmpresa;
  final Set<AdminCacheTopic> topics;
  final List<DateTime> affectedDates;

  const AdminCacheMutationEvent({
    required this.idEmpresa,
    required this.topics,
    this.affectedDates = const <DateTime>[],
  });
}

/// Bus ligero en memoria (0 lecturas/escrituras Firestore) para que los providers `.get()`
/// cacheados en `AdminSessionStore` reflejen mutaciones locales de inmediato sin `.snapshots()`.
class AdminCacheSyncBus {
  AdminCacheSyncBus._();

  static final StreamController<AdminCacheMutationEvent> _controller =
      StreamController<AdminCacheMutationEvent>.broadcast();

  static Stream<AdminCacheMutationEvent> get stream => _controller.stream;

  /// Emite una invalidación/resincronización dirigida para [topics] de [idEmpresa].
  /// Use `idEmpresa: '*'` solo cuando un `delete` no leyó previamente el documento
  /// para evitar una lectura `.get()` extra en Firestore.
  static void notify({
    required String idEmpresa,
    required Set<AdminCacheTopic> topics,
    List<DateTime> affectedDates = const <DateTime>[],
  }) {
    final cleanEmpresa = idEmpresa.trim();
    if (cleanEmpresa.isEmpty || topics.isEmpty) return;
    if (_controller.isClosed) return;
    _controller.add(
      AdminCacheMutationEvent(
        idEmpresa: cleanEmpresa,
        topics: topics,
        affectedDates: affectedDates,
      ),
    );
  }
}

/// Registro con marca temporal de última actualización extraída en cliente para
/// reconciliación incremental en memoria (sin índices compuestos adicionales).
typedef TimestampRecord<T> = ({String id, T model, DateTime? updatedAt});

DateTime? _extractRecordUpdatedAt(Map<String, dynamic> data) {
  return TmsBackbone.parseNullableDate(
    data['updatedAt'] ?? data['actualizadoEn'],
  );
}

/// Resultado de la importación masiva Excel de carga inicial por tenant (`B09B`).
class TenantExcelCommitResult {
  final bool companyUpdated;
  final int vehiclesWritten;
  final int passiveDriversWritten;
  final int clientsWritten;
  final int tariffRoutesWritten;
  final int recurringExpensesWritten;
  final int driversRequiringInvitation;
  final int batchesExecuted;

  const TenantExcelCommitResult({
    required this.companyUpdated,
    required this.vehiclesWritten,
    required this.passiveDriversWritten,
    required this.clientsWritten,
    required this.tariffRoutesWritten,
    required this.recurringExpensesWritten,
    required this.driversRequiringInvitation,
    required this.batchesExecuted,
  });

  int get totalRecordsWritten =>
      (companyUpdated ? 1 : 0) +
      vehiclesWritten +
      passiveDriversWritten +
      clientsWritten +
      recurringExpensesWritten;
}

/// Resultado unificado del registro de gastos/diésel 100% Web (`ARQ-009` / `B07B`).
class WebExpenseSaveResult {
  final bool saved;
  final ExpenseModel? expense;
  final FuelFillRecordResult? fuelResult;
  final TollSaveResult? tollResult;
  final String message;
  final bool isWarning;

  const WebExpenseSaveResult({
    required this.saved,
    this.expense,
    this.fuelResult,
    this.tollResult,
    required this.message,
    this.isWarning = false,
  });
}

/// Repositorio exclusivo del Admin.
/// A diferencia del TripRepository (scoped al chofer actual),
/// este lee datos de toda la empresa usando idEmpresa como filtro.
class AdminRepository {
  final FirebaseFirestore _db;
  final CierreMensualService _cierreService;

  AdminRepository({
    FirebaseFirestore? db,
    CierreMensualService? cierreService,
  })  : _db = db ?? FirebaseFirestore.instance,
        _cierreService = cierreService ?? CierreMensualService(firestore: db);

  Future<void> _queueHistoricalRecalcIfNeeded(String idEmpresa, DateTime recordDate) async {
    if (idEmpresa.isEmpty) return;
    await _cierreService.queueRecalculation(idEmpresa, recordDate);
  }

  /// Encola recálculo desde la fecha más antigua entre [previousDate] y [newDate]
  /// para cubrir movimientos entre meses sin dejar el mes origen corrupto (`CNT-008`).
  Future<void> _queueHistoricalRecalcForDateSpan(
    String idEmpresa,
    DateTime? previousDate,
    DateTime? newDate,
  ) async {
    if (idEmpresa.isEmpty) return;
    DateTime? earliest;
    if (previousDate != null && newDate != null) {
      earliest = previousDate.isBefore(newDate) ? previousDate : newDate;
    } else {
      earliest = previousDate ?? newDate;
    }
    if (earliest != null) {
      await _queueHistoricalRecalcIfNeeded(idEmpresa, earliest);
    }
  }

  /// ID determinístico idempotente para gastos fijos recurrentes materializados (`CNT-008`).
  static String recurringExpenseDocId(
    String idEmpresa,
    String monthKey,
    String recurringId,
  ) {
    final safeEmp = idEmpresa.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final safeRec = recurringId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return 'rec_${safeEmp}_${monthKey}_$safeRec';
  }

  // ─── VIAJES (KPIs) ─────────────────────────────────────────────────────────

  /// Escucha viajes recientes de la empresa con límite defensivo (máx. [limit] docs).
  /// Usa el índice compuesto `viajes (idEmpresa ASC, startDate DESC)`.
  Stream<List<TripModel>> watchAllTrips(String idEmpresa, {int limit = 500}) {
    return _db
        .collection('viajes')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .orderBy('startDate', descending: true)
        .limit(limit)
        .snapshots()
        .map((s) => s.docs.map((d) => TripModel.fromMap(d.data(), d.id)).toList());
  }

  /// Obtiene viajes recientes de los últimos [days] días acotados a [limit] documentos
  /// para construir la línea base de tarifas sin suscripción ilimitada.
  /// Si [driverUid] está presente (rol CHOFER), filtra además por `idChofer` usando
  /// `viajes (idEmpresa ASC, idChofer ASC, startDate DESC)`.
  Future<List<TripModel>> getRecentTripsForBaseline(
    String idEmpresa, {
    String? driverUid,
    int days = 90,
    int limit = 200,
  }) async {
    final cutoffIso = DateTime.now().subtract(Duration(days: days)).toIso8601String();
    Query<Map<String, dynamic>> query = _db
        .collection('viajes')
        .where('idEmpresa', isEqualTo: idEmpresa);
    if (driverUid != null && driverUid.isNotEmpty) {
      query = query.where('idChofer', isEqualTo: driverUid);
    }
    final snap = await query
        .where('startDate', isGreaterThanOrEqualTo: cutoffIso)
        .orderBy('startDate', descending: true)
        .limit(limit)
        .get();
    return snap.docs.map((d) => TripModel.fromMap(d.data(), d.id)).toList();
  }

  /// Escucha gastos de la empresa con límite defensivo (máx. [limit] docs).
  /// Sin `orderBy('date', descending: true)` porque `firestore.indexes.json` solo declara `(idEmpresa ASC, date ASC)`.
  Stream<List<ExpenseModel>> watchAllExpenses(String idEmpresa, {int limit = 500}) {
    return _db
        .collection('gastos')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .limit(limit)
        .snapshots()
        .map((s) => s.docs.map((d) => ExpenseModel.fromMap(d.data(), d.id)).toList());
  }

  /// Retorna todos los viajes del mes indicado para la empresa.
  Stream<List<TripModel>> watchMonthlyTrips(String idEmpresa, DateTime month) {
    final monthStart = DateTime(month.year, month.month, 1).toIso8601String();
    final monthEnd = DateTime(month.year, month.month + 1, 1).toIso8601String();

    return _db
        .collection('viajes')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .where('startDate', isGreaterThanOrEqualTo: monthStart)
        .where('startDate', isLessThan: monthEnd)
        .snapshots()
        .map((s) => s.docs.map((d) => TripModel.fromMap(d.data(), d.id)).toList());
  }

  Future<DocumentReference<Map<String, dynamic>>?> _resolveVehicleRef(
    String? vehicleKey,
    String empresaId,
  ) async {
    if (vehicleKey == null || vehicleKey.trim().isEmpty) return null;
    final trimmed = vehicleKey.trim();

    final directRef = _db.collection('vehiculos').doc(trimmed);
    final directSnap = await directRef.get();
    if (directSnap.exists) return directRef;

    if (empresaId.isEmpty) return null;
    final byPlate = await _db
        .collection('vehiculos')
        .where('idEmpresa', isEqualTo: empresaId)
        .where('patente', isEqualTo: trimmed)
        .limit(1)
        .get();
    if (byPlate.docs.isNotEmpty) return byPlate.docs.first.reference;

    final normalizedKey = trimmed.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '').toUpperCase();
    final allEmpresa = await _db
        .collection('vehiculos')
        .where('idEmpresa', isEqualTo: empresaId)
        .get();
    for (final doc in allEmpresa.docs) {
      final plate = (doc.data()['patente'] as String? ?? '')
          .replaceAll(RegExp(r'[^a-zA-Z0-9]'), '')
          .toUpperCase();
      if (plate == normalizedKey) return doc.reference;
    }
    return null;
  }

  Map<String, dynamic> _buildAuditPayload({
    required String id,
    required String idEmpresa,
    required String adminUid,
    String? adminNombre,
    required String accion,
    required String coleccion,
    required String documentoId,
    required Map<String, dynamic> detalles,
  }) {
    final log = AuditLogModel(
      id: id,
      idUsuario: adminUid,
      nombreUsuario: (adminNombre != null && adminNombre.trim().isNotEmpty)
          ? adminNombre.trim()
          : 'Administrador',
      idEmpresa: idEmpresa,
      accion: accion,
      coleccion: coleccion,
      documentoId: documentoId,
      detalles: detalles,
      fecha: DateTime.now(),
    );
    final payload = log.toMap();
    payload['fecha'] = FieldValue.serverTimestamp();
    return payload;
  }

  /// Valida que la suscripción de la empresa permita escrituras operativas (Bloque 3C).
  Future<CompanyModel?> _assertSubscriptionWritable(
    String idEmpresa, {
    bool isSuperAdmin = false,
  }) async {
    final cleanEmpresa = idEmpresa.trim();
    if (cleanEmpresa.isEmpty || isSuperAdmin) return null;
    final empSnap = await _db.collection('empresas').doc(cleanEmpresa).get();
    if (!empSnap.exists || empSnap.data() == null) return null;
    final company = CompanyModel.fromMap(empSnap.data()!, empSnap.id);
    FleetQuotaService.assertSubscriptionWritable(company, isSuperAdmin: isSuperAdmin);
    return company;
  }

  /// Registra una señal silenciosa antifraude (`ANTI_FRAUD_SIGNAL`) en la colección dedicada
  /// `antifraud_signals/{docId}` (visible exclusivamente para `SUPER_ADMIN`) sin bloquear al usuario.
  Future<void> recordAntiFraudSignal({
    required String idEmpresa,
    required AntiFraudSignalEvent signal,
    String actorUid = 'SYSTEM',
    String? actorNombre,
  }) async {
    final cleanEmpresa = idEmpresa.trim();
    if (cleanEmpresa.isEmpty) return;
    try {
      final signalId = const Uuid().v4();
      await _db.collection(AntiFraudSignalType.collectionName).doc(signalId).set(
            signal.toSignalDocument(
              id: signalId,
              idEmpresa: cleanEmpresa,
              actorUid: actorUid.trim().isNotEmpty ? actorUid.trim() : 'SYSTEM',
              actorNombre: actorNombre ?? 'Radar Antifraude',
              createdAtValue: FieldValue.serverTimestamp(),
            ),
          );
    } catch (_) {
      // Silencioso por diseño: jamás bloquea una operación legítima.
    }
  }

  Future<List<VehicleModel>> _fetchTenantVehicles(String idEmpresa) async {
    final cleanEmpresa = idEmpresa.trim();
    if (cleanEmpresa.isEmpty) return const <VehicleModel>[];
    final snap = await _db
        .collection('vehiculos')
        .where('idEmpresa', isEqualTo: cleanEmpresa)
        .get();
    return snap.docs.map((d) => VehicleModel.fromMap(d.data(), d.id)).toList();
  }

  Future<VehicleModel> _assertActiveMotorizedForTenant({
    required String idEmpresa,
    required String? plateOrId,
    required String contextLabel,
  }) async {
    final vehicles = await _fetchTenantVehicles(idEmpresa);
    return AntiFraudGuardService.assertRegisteredActiveMotorized(
      plateOrId: plateOrId,
      tenantVehicles: vehicles,
      contextLabel: contextLabel,
    );
  }

  Map<String, dynamic> _buildVehicleHistoryStampPatch(
    Map<String, dynamic>? existingVehData,
    DateTime activityDate, {
    bool isMotorized = true,
    String? activeTripId,
  }) {
    final patch = <String, dynamic>{
      'tieneHistorialOperativo': true,
    };
    if (isMotorized) {
      final existingLock =
          TmsBackbone.parseNullableDate(existingVehData?['cupoBloqueadoHasta']);
      final nextLock =
          AntiFraudGuardService.mergeMonthlyQuotaLock(existingLock, activityDate);
      patch['cupoBloqueadoHasta'] = Timestamp.fromDate(nextLock);
      patch['ultimoMesOperado'] =
          AntiFraudGuardService.formatOperatedMonth(activityDate);
      if (activeTripId != null && activeTripId.trim().isNotEmpty) {
        patch['viajeActivoId'] = activeTripId.trim();
      }
    }
    return patch;
  }

  Future<void> _assertNoMotorizedOverlapInDb({
    required String idEmpresa,
    required TripModel candidate,
  }) async {
    final cleanEmpresa = idEmpresa.trim();
    if (cleanEmpresa.isEmpty) return;
    final st = candidate.status.trim().toLowerCase();
    if (st == 'borrador' || st == 'cancelado') return;
    if (AntiFraudGuardService.normalizePlate(candidate.vehicleId).isEmpty) return;

    final win = AntiFraudGuardService.resolveTripTimeWindow(candidate);
    final queryStart = win.start.subtract(const Duration(hours: 24)).toIso8601String();
    final queryEnd = win.end.add(const Duration(hours: 24)).toIso8601String();

    final snap = await _db
        .collection('viajes')
        .where('idEmpresa', isEqualTo: cleanEmpresa)
        .where('startDate', isGreaterThanOrEqualTo: queryStart)
        .where('startDate', isLessThanOrEqualTo: queryEnd)
        .limit(100)
        .get();
    final existing = snap.docs.map((d) => TripModel.fromMap(d.data(), d.id)).toList();
    AntiFraudGuardService.assertNoMotorizedScheduleOverlap(
      candidate: candidate,
      existingTrips: existing,
    );
  }

  Future<void> _assertNoActiveTripConflictInDb({
    required String idEmpresa,
    required VehicleModel vehicle,
    String? excludingTripId,
  }) async {
    final cleanEmpresa = idEmpresa.trim();
    if (cleanEmpresa.isEmpty) return;

    final recordedActive = (vehicle.viajeActivoId ?? '').trim();
    if (recordedActive.isNotEmpty && recordedActive != excludingTripId) {
      final activeSnap = await _db.collection('viajes').doc(recordedActive).get();
      if (activeSnap.exists && activeSnap.data() != null) {
        final activeTrip = TripModel.fromMap(activeSnap.data()!, activeSnap.id);
        AntiFraudGuardService.assertNoActiveTripConflict(
          vehicle: vehicle,
          activeTrips: [activeTrip],
          excludingTripId: excludingTripId,
        );
      }
    }

    final recentSnap = await _db
        .collection('viajes')
        .where('idEmpresa', isEqualTo: cleanEmpresa)
        .orderBy('startDate', descending: true)
        .limit(50)
        .get();
    final recentTrips =
        recentSnap.docs.map((d) => TripModel.fromMap(d.data(), d.id)).toList();
    AntiFraudGuardService.assertNoActiveTripConflict(
      vehicle: vehicle,
      activeTrips: recentTrips,
      excludingTripId: excludingTripId,
    );
  }

  Future<void> _checkExcessiveDailyKmSignal({
    required String idEmpresa,
    required String? plate,
    required double candidateKm,
    required DateTime referenceTime,
    String? tripId,
    String actorUid = 'ADMIN',
    String? actorNombre,
  }) async {
    final cleanEmpresa = idEmpresa.trim();
    final normPlate = AntiFraudGuardService.normalizePlate(plate);
    if (cleanEmpresa.isEmpty || normPlate.isEmpty || candidateKm <= 0) return;
    try {
      final sinceIso = referenceTime.subtract(const Duration(hours: 36)).toIso8601String();
      final snap = await _db
          .collection('viajes')
          .where('idEmpresa', isEqualTo: cleanEmpresa)
          .where('startDate', isGreaterThanOrEqualTo: sinceIso)
          .orderBy('startDate', descending: true)
          .limit(50)
          .get();
      final recent = snap.docs.map((d) => TripModel.fromMap(d.data(), d.id)).toList();
      final signal = AntiFraudGuardService.evaluateExcessiveDailyKmSignal(
        plate: normPlate,
        candidateKm: candidateKm,
        referenceTime: referenceTime,
        recentTenantTrips: recent,
        candidateTripId: tripId,
      );
      if (signal != null) {
        await recordAntiFraudSignal(
          idEmpresa: cleanEmpresa,
          signal: signal,
          actorUid: actorUid,
          actorNombre: actorNombre,
        );
      }
    } catch (_) {}
  }

  Future<void> _assertDriverQuotaForNewActive(String idEmpresa, {int delta = 1}) async {
    final cleanEmpresa = idEmpresa.trim();
    if (cleanEmpresa.isEmpty || delta <= 0) return;
    final empSnap = await _db.collection('empresas').doc(cleanEmpresa).get();
    if (!empSnap.exists || empSnap.data() == null) return;
    final company = CompanyModel.fromMap(empSnap.data()!, empSnap.id);
    final maxChoferes = company.effectiveMaxChoferes;
    if (maxChoferes == null) return;

    final driversSnap = await _db
        .collection('usuarios')
        .where('idEmpresa', isEqualTo: cleanEmpresa)
        .get();
    final activeDrivers = driversSnap.docs
        .map((d) => UserModel.fromMap(d.data(), d.id))
        .where((u) => u.isOperationalDriver)
        .length;

    // Contabilizar también invitaciones pendientes vigentes (índice #14 existente: idEmpresa ASC, creadaEn DESC)
    final invSnap = await _db
        .collection('invitaciones')
        .where('idEmpresa', isEqualTo: cleanEmpresa)
        .orderBy('creadaEn', descending: true)
        .limit(100)
        .get();
    final now = DateTime.now();
    final pendingInvites = invSnap.docs
        .map((d) => InvitationModel.fromMap(d.data(), d.id))
        .where((inv) => inv.isChoferInvitation && inv.isValidForRedemption(now))
        .length;

    FleetQuotaService.assertDriverTransitionAllowed(
      idEmpresa: cleanEmpresa,
      maxChoferes: maxChoferes,
      currentCount: activeDrivers + pendingInvites,
      requestedDelta: delta,
      includesPendingInvitations: pendingInvites > 0,
    );
  }

  Future<bool> _vehicleHasOperationalHistory(
    String idEmpresa,
    VehicleModel vehicle,
  ) async {
    if (vehicle.tieneHistorialOperativo) return true;
    final cleanEmpresa = idEmpresa.trim();
    if (cleanEmpresa.isEmpty) return false;
    final normPlate = AntiFraudGuardService.normalizePlate(vehicle.patente);

    // 1. Jornadas (índice #20 existente: idEmpresa ASC, patenteCamion ASC, startTime DESC)
    final shiftExact = await _db
        .collection('jornadas')
        .where('idEmpresa', isEqualTo: cleanEmpresa)
        .where('patenteCamion', isEqualTo: vehicle.patente)
        .orderBy('startTime', descending: true)
        .limit(1)
        .get();
    if (shiftExact.docs.isNotEmpty) return true;

    final recentShifts = await _db
        .collection('jornadas')
        .where('idEmpresa', isEqualTo: cleanEmpresa)
        .orderBy('startTime', descending: true)
        .limit(50)
        .get();
    for (final d in recentShifts.docs) {
      if (AntiFraudGuardService.normalizePlate(d.data()['patenteCamion']?.toString()) ==
          normPlate) {
        return true;
      }
    }

    // 2. Viajes (índice #4 existente: idEmpresa ASC, startDate DESC)
    final recentTrips = await _db
        .collection('viajes')
        .where('idEmpresa', isEqualTo: cleanEmpresa)
        .orderBy('startDate', descending: true)
        .limit(100)
        .get();
    for (final d in recentTrips.docs) {
      final data = d.data();
      if (TmsBackbone.matchesVehicle(data['vehicleId']?.toString(), vehicle) ||
          TmsBackbone.matchesVehicle(data['patenteRemolque']?.toString(), vehicle)) {
        return true;
      }
    }

    // 3. Gastos (índice #7 existente: idEmpresa ASC, date ASC)
    final recentExpenses = await _db
        .collection('gastos')
        .where('idEmpresa', isEqualTo: cleanEmpresa)
        .orderBy('date', descending: false)
        .limit(100)
        .get();
    for (final d in recentExpenses.docs) {
      if (TmsBackbone.matchesVehicle(d.data()['vehicleId']?.toString(), vehicle)) {
        return true;
      }
    }

    return false;
  }

  /// Verifica que el conductor asignado esté laboralmente activo (`CNT-017`).
  /// Si el documento `usuarios/{driverUid}` existe y tiene `activo == false` o `estadoLaboral != 'activo'`,
  /// bloquea el despacho/asignación con [StateError]. Omite borradores/cancelados o `driverUid` vacío.
  Future<void> _assertDriverLaborallyActive(String driverUid, {String? status}) async {
    final cleanUid = driverUid.trim();
    if (cleanUid.isEmpty) return;
    if (status == 'Borrador' || status == 'Cancelado') return;
    final snap = await _db.collection('usuarios').doc(cleanUid).get();
    if (!snap.exists || snap.data() == null) return;
    final data = snap.data()!;
    final activo = data['activo'] is bool ? data['activo'] as bool : true;
    final estado = (data['estadoLaboral'] as String?)?.trim().toLowerCase() ?? 'activo';
    if (!activo || (estado.isNotEmpty && estado != 'activo')) {
      final motivo = !activo ? 'cuenta inactiva' : estado;
      throw StateError(
        'No se puede asignar el servicio al conductor ($cleanUid): estado laboral "$motivo" (requiere activo).',
      );
    }
  }

  Future<void> saveTrip(TripModel trip) async {
    await _assertSubscriptionWritable(trip.idEmpresa);
    ContainerValidator.assertValidIfPresent(trip.containerNumber);
    await _assertDriverLaborallyActive(trip.idChofer, status: trip.status);

    DateTime? previousStartDate;
    if (trip.id.isNotEmpty) {
      final existingSnap = await _db.collection('viajes').doc(trip.id).get();
      final existingData = existingSnap.data();
      final existingStatus = (existingData?['status'] ?? '').toString();
      if (TripModel.estadosInmutables.contains(existingStatus)) {
        throw StateError(
          'Viaje bloqueado por liquidación/facturación ($existingStatus). No puede modificarse.',
        );
      }
      if (existingData?['startDate'] != null) {
        previousStartDate = TmsBackbone.parseNullableDate(existingData!['startDate']);
      }
    }

    final isDraftOrCancelled = trip.status == 'Borrador' || trip.status == 'Cancelado';
    VehicleModel? validatedVehicle;
    if (!isDraftOrCancelled || (trip.vehicleId ?? '').trim().isNotEmpty) {
      validatedVehicle = await _assertActiveMotorizedForTenant(
        idEmpresa: trip.idEmpresa,
        plateOrId: trip.vehicleId,
        contextLabel: 'Guardar Viaje',
      );
    }

    final tripToSave = validatedVehicle != null
        ? trip.copyWith(vehicleId: validatedVehicle.patente)
        : trip;

    if (!isDraftOrCancelled && validatedVehicle != null) {
      await _assertNoMotorizedOverlapInDb(
        idEmpresa: trip.idEmpresa,
        candidate: tripToSave,
      );
      if (tripToSave.status == 'En Ruta') {
        await _assertNoActiveTripConflictInDb(
          idEmpresa: trip.idEmpresa,
          vehicle: validatedVehicle,
          excludingTripId: trip.id.isNotEmpty ? trip.id : null,
        );
      }
    }

    String savedTripId = trip.id;
    if (trip.id.isEmpty) {
      final docRef = _db.collection('viajes').doc();
      savedTripId = docRef.id;
      final participants = tripToSave.participantesUids.isNotEmpty
          ? tripToSave.participantesUids.toSet().toList()
          : (tripToSave.idChofer.trim().isNotEmpty
              ? <String>[tripToSave.idChofer.trim()]
              : const <String>[]);
      final newTrip = tripToSave.copyWith(id: docRef.id, participantesUids: participants);
      final newPayload = newTrip.toMap();
      if (validatedVehicle != null) newPayload['vehicleDocId'] = validatedVehicle.id;
      await docRef.set(newPayload);
    } else {
      final docRef = _db.collection('viajes').doc(trip.id);
      final updatePayload = tripToSave.toMap();
      if (validatedVehicle != null) updatePayload['vehicleDocId'] = validatedVehicle.id;
      await docRef.update(updatePayload);
    }

    if (!isDraftOrCancelled && validatedVehicle != null) {
      try {
        final vehRef = _db.collection('vehiculos').doc(validatedVehicle.id);
        final vehSnap = await vehRef.get();
        if (vehSnap.exists) {
          await vehRef.update(
            _buildVehicleHistoryStampPatch(
              vehSnap.data(),
              tripToSave.startDate,
              isMotorized: true,
              activeTripId: tripToSave.status == 'En Ruta' ? savedTripId : null,
            ),
          );
        }
      } catch (_) {}
    }

    await _queueHistoricalRecalcForDateSpan(trip.idEmpresa, previousStartDate, trip.startDate);
    AdminCacheSyncBus.notify(
      idEmpresa: trip.idEmpresa,
      topics: validatedVehicle != null
          ? const {AdminCacheTopic.viajes, AdminCacheTopic.vehiculos}
          : const {AdminCacheTopic.viajes},
      affectedDates: [?previousStartDate, trip.startDate],
    );
  }

  Future<void> updateTripMap(String tripId, Map<String, dynamic> data) async {
    if (data.containsKey('containerNumber') && data['containerNumber'] is String) {
      ContainerValidator.assertValidIfPresent(data['containerNumber'] as String);
    }
    final docRef = _db.collection('viajes').doc(tripId);
    final existingSnap = await docRef.get();
    final existingData = existingSnap.data();
    if (existingData != null) {
      final existingStatus = (existingData['status'] ?? '').toString();
      if (TripModel.estadosInmutables.contains(existingStatus)) {
        throw StateError(
          'Viaje bloqueado por liquidación/facturación ($existingStatus). No puede modificarse.',
        );
      }
    }
    if (data.containsKey('idChofer') && data['idChofer'] is String) {
      final nextStatus = (data['status'] ?? existingData?['status'])?.toString();
      await _assertDriverLaborallyActive(
        (data['idChofer'] as String).trim(),
        status: nextStatus,
      );
    }
    final payload = Map<String, dynamic>.from(data);

    // Candados 1, 2 y 3: si se modifica vehicleId o se activa el viaje, exigir motorizada activa
    final targetEmpresa = (existingData?['idEmpresa'] ?? data['idEmpresa'] ?? '').toString().trim();
    final nextStatus = (payload['status'] ?? existingData?['status'] ?? '').toString();
    final isDraftOrCancelled = nextStatus == 'Borrador' || nextStatus == 'Cancelado';
    if (targetEmpresa.isNotEmpty &&
        payload.containsKey('vehicleId') &&
        (payload['vehicleId']?.toString().trim().isNotEmpty == true || !isDraftOrCancelled)) {
      final veh = await _assertActiveMotorizedForTenant(
        idEmpresa: targetEmpresa,
        plateOrId: payload['vehicleId']?.toString(),
        contextLabel: 'Edición de Viaje',
      );
      payload['vehicleId'] = veh.patente;
      payload['vehicleDocId'] = veh.id;
      if (nextStatus == 'En Ruta') {
        await _assertNoActiveTripConflictInDb(
          idEmpresa: targetEmpresa,
          vehicle: veh,
          excludingTripId: tripId,
        );
      }
    }

    // Normalizar osNumber (trim -> null si vacío) (`ARQ-010`)
    if (payload.containsKey('osNumber')) {
      final rawOs = payload['osNumber'];
      final cleanOs = rawOs == null ? null : SecurityUtils.sanitizeText(rawOs.toString().trim());
      payload['osNumber'] = (cleanOs != null && cleanOs.isNotEmpty) ? cleanOs : null;
    }

    // CNT-013: sincronizar tarifaFlete y recalcular comisionMontoCalculado al editar tarifas/extras
    final bool tariffChanged = payload.containsKey('value') ||
        payload.containsKey('tarifaFlete') ||
        payload.containsKey('extraCostos') ||
        payload.containsKey('sobreEstadia');
    if (tariffChanged && existingData != null) {
      if (payload.containsKey('value') && !payload.containsKey('tarifaFlete')) {
        payload['tarifaFlete'] = payload['value'];
      }
      if (!payload.containsKey('comisionMontoCalculado')) {
        final String comTipo =
            (payload['comisionTipoAplicado'] ?? existingData['comisionTipoAplicado'] ?? '')
                .toString();
        final double? comPct =
            ((payload['comisionPorcentajeAplicado'] ?? existingData['comisionPorcentajeAplicado'])
                    as num?)
                ?.toDouble();
        if ((comTipo == 'porcentaje_conductor' || comTipo == 'porcentaje_empresa') &&
            comPct != null &&
            comPct >= 0) {
          final double newVal =
              ((payload['value'] ?? existingData['value']) as num?)?.toDouble() ?? 0.0;
          final double newExtra =
              ((payload['extraCostos'] ?? existingData['extraCostos']) as num?)?.toDouble() ?? 0.0;
          final double newEstadia =
              ((payload['sobreEstadia'] ?? existingData['sobreEstadia']) as num?)?.toDouble() ?? 0.0;
          final double newBase = newVal + newExtra + newEstadia;
          payload['comisionMontoCalculado'] =
              double.parse((newBase * (comPct / 100.0)).toStringAsFixed(0));
        } else if (comTipo == 'sin_comision') {
          payload['comisionMontoCalculado'] = 0.0;
        }
      }
    }

    await docRef.update(payload);
    final empId = existingData?['idEmpresa']?.toString() ?? data['idEmpresa']?.toString() ?? '';
    final prevDt = TmsBackbone.parseNullableDate(existingData?['startDate']);
    final newDt = TmsBackbone.parseNullableDate(data['startDate'] ?? existingData?['startDate']);
    try {
      await _queueHistoricalRecalcForDateSpan(empId, prevDt, newDt);
    } catch (_) {}
    AdminCacheSyncBus.notify(
      idEmpresa: empId.isNotEmpty ? empId : '*',
      topics: const {AdminCacheTopic.viajes},
      affectedDates: [?prevDt, ?newDt],
    );
  }

  Future<void> deleteTrip(String tripId) async {
    final docRef = _db.collection('viajes').doc(tripId);
    String empId = '';
    DateTime? startDt;
    String existingStatus = '';
    String idJornada = '';
    String idChofer = '';
    String vehiclePlate = '';
    String trailerPlate = '';

    final snap = await docRef.get();
    final docData = snap.data();
    if (docData != null) {
      existingStatus = (docData['status'] ?? '').toString();
      if (TripModel.estadosInmutables.contains(existingStatus)) {
        throw StateError(
          'Viaje bloqueado por liquidación/facturación ($existingStatus). No puede eliminarse.',
        );
      }
      empId = docData['idEmpresa']?.toString() ?? '';
      idJornada = (docData['idJornada'] ?? '').toString().trim();
      idChofer = (docData['idChofer'] ?? '').toString().trim();
      vehiclePlate = (docData['vehicleId'] ?? '').toString().trim();
      trailerPlate = (docData['patenteRemolque'] ?? '').toString().trim();
      if (docData['startDate'] != null) {
        startDt = TmsBackbone.parseDate(docData['startDate']);
      }
    }
    await docRef.delete();
    if (existingStatus == 'En Ruta' && empId.isNotEmpty) {
      await _releaseOrphanTripVehicleOccupancy(
        idEmpresa: empId,
        idJornada: idJornada,
        idChofer: idChofer,
        tractorPlate: vehiclePlate,
        trailerPlate: trailerPlate,
        tripId: tripId,
      );
    }
    if (startDt != null) {
      await _queueHistoricalRecalcIfNeeded(empId, startDt);
    }
    AdminCacheSyncBus.notify(
      idEmpresa: empId.isNotEmpty ? empId : '*',
      topics: existingStatus == 'En Ruta'
          ? const {AdminCacheTopic.viajes, AdminCacheTopic.vehiculos}
          : const {AdminCacheTopic.viajes},
      affectedDates: [?startDt],
    );
  }

  /// Crea o actualiza un servicio/borrador de Despacho Central a través del repositorio (`ARQ-011`, `B07A` #4).
  /// - Valida `idEmpresa` no vacío y limpia/ignora campos de contenedor cuando `tipoOperacion == 'carga_general'`.
  /// - Aplica `ContainerValidator` en `'importacion'` / `'exportacion'` cuando hay contenedor (y exige contenedor + guía
  ///   en `'importacion'` si no es borrador ni tiene `documentosPendientes == true`).
  /// - Sincroniza `value == tarifaFlete`, serializa `startDate` vía `TripModel.serializeStartDate`, genera `tramos`
  ///   con `RouteMissionService.buildMissionLegs(..., tipoOperacion: ...)` y registra auditoría atómica con
  ///   `FieldValue.serverTimestamp()`.
  /// - Dispara `queueRecalculation` vía `CierreMensualService` si la fecha despachada afecta un mes cerrado/retroactivo.
  Future<TripModel> createDispatchTrip({
    required TripModel trip,
    required String adminUid,
    String? adminNombre,
    String? driverName,
    bool isUpdatingDraft = false,
    bool documentosPendientes = false,
  }) async {
    final cleanEmpresa = trip.idEmpresa.trim();
    if (cleanEmpresa.isEmpty) {
      throw ArgumentError('No se puede despachar un servicio sin idEmpresa válido.');
    }
    await _assertSubscriptionWritable(cleanEmpresa);

    final tipoOp = TripModel.normalizeTipoOperacion(trip.tipoOperacion);
    final isContainerOp = tipoOp != TripModel.opCargaGeneral;
    final isDraft = trip.status == 'Borrador';

    // ARQ-011: Carga General jamás valida ni persiste campos exclusivos de contenedor
    String? effectiveContainer;
    if (isContainerOp) {
      final rawCont = (trip.containerNumber ?? '').trim();
      if (rawCont.isNotEmpty) {
        ContainerValidator.assertValidIfPresent(rawCont);
        effectiveContainer = ContainerValidator.clean(rawCont);
      } else if (!isDraft && !documentosPendientes && tipoOp == TripModel.opImportacion) {
        final err = ContainerValidator.validateRequired(rawCont);
        if (err != null) {
          throw ArgumentError('Contenedor ISO 6346 requerido en Importación: $err');
        }
      }
    }

    final cleanGuide = TripModel.normalizeOptionalString(
      trip.guideNumber != null ? SecurityUtils.sanitizeText(trip.guideNumber!.trim()) : null,
    );
    if (!isDraft && !documentosPendientes) {
      if (tipoOp == TripModel.opImportacion && cleanGuide == null) {
        throw ArgumentError('La guía de despacho es obligatoria en Importación (o marca Documentos pendientes).');
      }
      if (tipoOp == TripModel.opCargaGeneral && cleanGuide == null) {
        throw ArgumentError('La guía / documento es obligatoria en Carga General (o marca Documentos pendientes).');
      }
    }

    final cleanDriverId = trip.idChofer.trim();
    if (!isDraft && cleanDriverId.isNotEmpty) {
      await _assertDriverLaborallyActive(cleanDriverId, status: trip.status);
    }

    // Candados 1 y 3 (Bloque 3B): Despacho Web exige unidad motorizada registrada y activa
    VehicleModel? validatedVehicle;
    if (!isDraft || (trip.vehicleId ?? '').trim().isNotEmpty) {
      validatedVehicle = await _assertActiveMotorizedForTenant(
        idEmpresa: cleanEmpresa,
        plateOrId: trip.vehicleId,
        contextLabel: 'Despacho Web',
      );
    }

    final cleanOrigin = SecurityUtils.sanitizeText(
      trip.origin.trim().isNotEmpty ? trip.origin.trim() : 'BASE',
    );
    final cleanClient = SecurityUtils.sanitizeText(trip.client.trim());
    final cleanDest = SecurityUtils.sanitizeText(
      (trip.puntoDescarga ?? trip.destination).trim().isNotEmpty
          ? (trip.puntoDescarga ?? trip.destination).trim()
          : trip.destination.trim(),
    );
    final cleanMandante = SecurityUtils.sanitizeText(
      trip.mandante.trim().isNotEmpty ? trip.mandante.trim() : cleanClient,
    );
    final cleanOs = TripModel.normalizeOptionalString(
      trip.osNumber != null ? SecurityUtils.sanitizeText(trip.osNumber!.trim()) : null,
    );
    final cleanParadas = (trip.paradasIntermedias ?? const <String>[])
        .map((s) => SecurityUtils.sanitizeText(s.trim()))
        .where((s) => s.isNotEmpty)
        .toList();

    final double syncedTarifa = trip.effectiveTarifaFlete;
    final String normalizedBilling = TripModel.billingTypesValidos.contains(trip.billingType)
        ? trip.billingType
        : TripModel.billingTypeOs;
    final double? normalizedPeso =
        (trip.pesoCargaTon != null && trip.pesoCargaTon! > 0) ? trip.pesoCargaTon : null;
    final String? normalizedPesoTipo = normalizedPeso != null
        ? (isContainerOp
            ? MopComplianceService.normalizePesoTipo(trip.pesoTipo)
            : MopComplianceService.pesoTipoNeto)
        : null;
    final String? normalizedTipoCont =
        isContainerOp ? TripModel.normalizeOptionalString(trip.tipoContenedor) : null;
    final bool? normalizedGenset =
        (isContainerOp && trip.incluyeGenset == true) ? true : null;

    final List<Map<String, dynamic>>? missionLegs =
        (trip.tramos != null && trip.tramos!.isNotEmpty)
            ? trip.tramos
            : (trip.isOperativo && cleanDest.isNotEmpty
                ? RouteMissionService.buildMissionLegs(
                    origin: cleanOrigin,
                    client: cleanClient,
                    puntoDescarga: cleanDest,
                    paradasIntermedias: cleanParadas.isNotEmpty ? cleanParadas : null,
                    tipoOperacion: tipoOp,
                  )
                : null);

    final participants = <String>{
      ...trip.participantesUids.map((s) => s.trim()).where((s) => s.isNotEmpty),
      if (cleanDriverId.isNotEmpty) cleanDriverId,
    }.toList();

    final docId = trip.id.trim().isNotEmpty ? trip.id.trim() : const Uuid().v4();
    final normalizedTrip = TripModel(
      id: docId,
      idEmpresa: cleanEmpresa,
      idChofer: cleanDriverId,
      idJornada: trip.idJornada,
      origin: cleanOrigin,
      destination: cleanDest,
      puntoDescarga: cleanDest.isNotEmpty ? cleanDest : null,
      status: trip.status.trim().isNotEmpty ? trip.status.trim() : 'Programado',
      startDate: trip.startDate,
      endDate: trip.endDate,
      cargoType: isContainerOp ? 'completo' : 'suelta',
      containerNumber: effectiveContainer,
      bookingNumber: trip.bookingNumber,
      guideNumber: cleanGuide,
      client: cleanClient,
      mandante: cleanMandante,
      value: syncedTarifa,
      tarifaFlete: syncedTarifa,
      billingType: normalizedBilling,
      totalKm: trip.totalKm,
      vehicleId: validatedVehicle?.patente ??
          TripModel.normalizeOptionalString(trip.vehicleId)?.toUpperCase(),
      patenteRemolque: TripModel.normalizeOptionalString(trip.patenteRemolque)?.toUpperCase(),
      comments: SecurityUtils.sanitizeText(trip.comments.trim()),
      extraCostos: trip.extraCostos,
      sobreEstadia: trip.sobreEstadia,
      hitoActual: trip.hitoActual ??
          (isDraft
              ? TripMilestone.borrador.persistedValue
              : TripMilestone.asignado.persistedValue),
      hitos: trip.hitos,
      tipoMovimiento: trip.tipoMovimiento,
      geocercaCarga: trip.geocercaCarga ?? RouteMissionService.findGeofenceForClient(cleanClient),
      geocercaDescarga:
          trip.geocercaDescarga ?? RouteMissionService.findGeofenceForDestination(cleanDest),
      tramos: missionLegs,
      paradasIntermedias: cleanParadas.isNotEmpty ? cleanParadas : null,
      comisionTipoAplicado: trip.comisionTipoAplicado,
      comisionPorcentajeAplicado: trip.comisionPorcentajeAplicado,
      comisionMontoCalculado: trip.comisionMontoCalculado,
      origenRegistro: trip.origenRegistro.trim().isNotEmpty ? trip.origenRegistro.trim() : 'web_despacho',
      tipoOperacion: tipoOp,
      fechaProgramada: trip.fechaProgramada ?? trip.startDate,
      requiereConfirmacionCambio: trip.requiereConfirmacionCambio,
      cambioConfirmadoAt: trip.cambioConfirmadoAt,
      ultimoCambioResumen: trip.ultimoCambioResumen,
      participantesUids: participants,
      pesoCargaTon: normalizedPeso,
      pesoTipo: normalizedPesoTipo,
      tipoContenedor: normalizedTipoCont,
      incluyeGenset: normalizedGenset,
      osNumber: cleanOs,
      cerradoDesdeWeb: trip.cerradoDesdeWeb,
      cerradoPorAdminUid: trip.cerradoPorAdminUid,
    );

    // Candados 2 y 7 (Bloque 3B): no-solapamiento horario + exclusividad 1-a-1 si 'En Ruta'
    if (!isDraft && validatedVehicle != null) {
      await _assertNoMotorizedOverlapInDb(
        idEmpresa: cleanEmpresa,
        candidate: normalizedTrip,
      );
      if (normalizedTrip.status == 'En Ruta') {
        await _assertNoActiveTripConflictInDb(
          idEmpresa: cleanEmpresa,
          vehicle: validatedVehicle,
          excludingTripId: docId,
        );
      }
    }

    final payload = normalizedTrip.toMap();
    if (validatedVehicle != null) {
      payload['vehicleDocId'] = validatedVehicle.id;
    }
    // Asegurar limpieza explícita en Firestore si un borrador previo migró de contenedor a carga_general
    if (!isContainerOp) {
      payload['containerNumber'] = null;
      payload['tipoContenedor'] = null;
      payload['incluyeGenset'] = null;
    }
    if (driverName != null && driverName.trim().isNotEmpty) {
      payload['driverName'] = SecurityUtils.sanitizeText(driverName.trim());
    }
    payload['updatedAt'] = FieldValue.serverTimestamp();

    final tripRef = _db.collection('viajes').doc(docId);
    final vehRef = (!isDraft && validatedVehicle != null)
        ? _db.collection('vehiculos').doc(validatedVehicle.id)
        : null;
    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);
    final auditPayload = _buildAuditPayload(
      id: auditId,
      idEmpresa: cleanEmpresa,
      adminUid: adminUid.trim().isNotEmpty ? adminUid.trim() : 'ADMIN',
      adminNombre: adminNombre,
      accion: isDraft
          ? (isUpdatingDraft ? 'ACTUALIZACION_BORRADOR_DESPACHO' : 'CREACION_BORRADOR_DESPACHO')
          : (isUpdatingDraft ? 'DESPACHO_DESDE_BORRADOR' : 'CREACION_DESPACHO_CENTRAL'),
      coleccion: 'viajes',
      documentoId: docId,
      detalles: {
        'tipoOperacion': tipoOp,
        'status': normalizedTrip.status,
        'idChofer': cleanDriverId,
        'vehicleId': normalizedTrip.vehicleId,
        'value': syncedTarifa,
        'tarifaFlete': syncedTarifa,
        'startDate': TripModel.serializeStartDate(normalizedTrip.startDate),
        'osNumber': ?cleanOs,
        'containerNumber': ?effectiveContainer,
      },
    );

    DateTime? previousStartDate;
    await _db.runTransaction<void>((tx) async {
      // TODAS las lecturas (tx.get) ANTES de cualquier escritura
      final existingSnap = await tx.get(tripRef);
      final vehSnap = vehRef != null ? await tx.get(vehRef) : null;
      if (existingSnap.exists && existingSnap.data() != null) {
        final existingData = existingSnap.data()!;
        final existingEmpresa = (existingData['idEmpresa'] ?? '').toString().trim();
        if (existingEmpresa.isNotEmpty && existingEmpresa != cleanEmpresa) {
          throw StateError('El servicio pertenece a otra empresa y no puede sobrescribirse.');
        }
        final existingStatus = (existingData['status'] ?? '').toString();
        if (TripModel.estadosInmutables.contains(existingStatus)) {
          throw StateError(
            'Viaje bloqueado por liquidación/facturación ($existingStatus). No puede modificarse.',
          );
        }
        previousStartDate = TmsBackbone.parseNullableDate(existingData['startDate']);
      }

      // TODAS las escrituras después de las lecturas
      if (isUpdatingDraft && existingSnap.exists) {
        tx.update(tripRef, payload);
      } else {
        tx.set(tripRef, payload);
      }
      if (vehRef != null && vehSnap != null && vehSnap.exists) {
        tx.update(
          vehRef,
          _buildVehicleHistoryStampPatch(
            vehSnap.data(),
            normalizedTrip.startDate,
            isMotorized: true,
            activeTripId: normalizedTrip.status == 'En Ruta' ? docId : null,
          ),
        );
      }
      tx.set(auditRef, auditPayload);
    });

    await _queueHistoricalRecalcForDateSpan(
      cleanEmpresa,
      previousStartDate,
      normalizedTrip.startDate,
    );
    AdminCacheSyncBus.notify(
      idEmpresa: cleanEmpresa,
      topics: vehRef != null
          ? const {AdminCacheTopic.viajes, AdminCacheTopic.vehiculos}
          : const {AdminCacheTopic.viajes},
      affectedDates: [?previousStartDate, normalizedTrip.startDate],
    );
    return normalizedTrip;
  }

  /// Promueve un borrador (`status == 'Borrador'`) a `'Programado'` de forma transaccional y auditada (`ARQ-003`, `ARQ-011`).
  Future<void> dispatchDraftTrip({
    required TripModel draft,
    required String adminUid,
    String? adminNombre,
  }) async {
    final cleanEmpresa = draft.idEmpresa.trim();
    if (cleanEmpresa.isEmpty) {
      throw ArgumentError('El borrador no tiene idEmpresa válido.');
    }
    await _assertSubscriptionWritable(cleanEmpresa);
    final cleanDriverId = draft.idChofer.trim();
    if (cleanDriverId.isEmpty) {
      throw ArgumentError('Debe asignar un conductor antes de despachar el borrador.');
    }
    await _assertDriverLaborallyActive(cleanDriverId, status: 'Programado');

    final tipoOp = TripModel.normalizeTipoOperacion(draft.tipoOperacion);
    final isContainerOp = tipoOp != TripModel.opCargaGeneral;
    if (isContainerOp && (draft.containerNumber ?? '').trim().isNotEmpty) {
      ContainerValidator.assertValidIfPresent(draft.containerNumber);
    }

    final refDate = draft.fechaProgramada ?? draft.startDate;
    final validatedVehicle = await _assertActiveMotorizedForTenant(
      idEmpresa: cleanEmpresa,
      plateOrId: draft.vehicleId,
      contextLabel: 'Despacho desde Borrador',
    );
    final candidateTrip = draft.copyWith(
      status: 'Programado',
      vehicleId: validatedVehicle.patente,
      startDate: refDate,
      fechaProgramada: refDate,
    );
    await _assertNoMotorizedOverlapInDb(
      idEmpresa: cleanEmpresa,
      candidate: candidateTrip,
    );

    final tripRef = _db.collection('viajes').doc(draft.id);
    final vehRef = _db.collection('vehiculos').doc(validatedVehicle.id);
    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    DateTime? previousStartDate;
    await _db.runTransaction<void>((tx) async {
      // TODAS las lecturas antes de escrituras
      final snap = await tx.get(tripRef);
      final vehSnap = await tx.get(vehRef);
      if (!snap.exists || snap.data() == null) {
        throw StateError('El borrador ya no existe.');
      }
      final data = snap.data()!;
      final existingEmpresa = (data['idEmpresa'] ?? '').toString().trim();
      if (existingEmpresa != cleanEmpresa) {
        throw StateError('El borrador no pertenece a la empresa activa.');
      }
      final status = (data['status'] ?? '').toString();
      if (status != 'Borrador') {
        throw StateError('Solo se pueden despachar borradores (estado actual: "$status").');
      }
      previousStartDate = TmsBackbone.parseNullableDate(data['startDate']);

      final dest = (draft.puntoDescarga ?? draft.destination).trim();
      final updates = <String, dynamic>{
        'status': 'Programado',
        'hitoActual': TripMilestone.asignado.persistedValue,
        'startDate': TripModel.serializeStartDate(refDate),
        'vehicleId': validatedVehicle.patente,
        'vehicleDocId': validatedVehicle.id,
        'participantesUids': <String>[cleanDriverId],
        'updatedAt': FieldValue.serverTimestamp(),
      };
      if (!isContainerOp) {
        updates['containerNumber'] = null;
        updates['tipoContenedor'] = null;
        updates['incluyeGenset'] = null;
        updates['cargoType'] = 'suelta';
      }
      if ((data['tramos'] is! List || (data['tramos'] as List).isEmpty) && dest.isNotEmpty) {
        updates['tramos'] = RouteMissionService.buildMissionLegs(
          origin: draft.origin.trim().isNotEmpty ? draft.origin.trim() : 'BASE',
          client: draft.client.trim(),
          puntoDescarga: dest,
          paradasIntermedias: draft.paradasIntermedias,
          tipoOperacion: tipoOp,
        );
      }

      tx.update(tripRef, updates);
      if (vehSnap.exists) {
        tx.update(
          vehRef,
          _buildVehicleHistoryStampPatch(vehSnap.data(), refDate, isMotorized: true),
        );
      }
      tx.set(
        auditRef,
        _buildAuditPayload(
          id: auditId,
          idEmpresa: cleanEmpresa,
          adminUid: adminUid.trim().isNotEmpty ? adminUid.trim() : 'ADMIN',
          adminNombre: adminNombre,
          accion: 'DESPACHO_DESDE_BORRADOR',
          coleccion: 'viajes',
          documentoId: draft.id,
          detalles: {
            'tipoOperacion': tipoOp,
            'idChofer': cleanDriverId,
            'vehicleId': validatedVehicle.patente,
            'startDate': TripModel.serializeStartDate(refDate),
          },
        ),
      );
    });

    await _queueHistoricalRecalcForDateSpan(cleanEmpresa, previousStartDate, refDate);
    AdminCacheSyncBus.notify(
      idEmpresa: cleanEmpresa,
      topics: const {AdminCacheTopic.viajes, AdminCacheTopic.vehiculos},
      affectedDates: [?previousStartDate, refDate],
    );
  }

  /// Elimina un borrador de despacho únicamente si su estado actual es `'Borrador'` (`ARQ-003`).
  Future<void> deleteDraftTrip(String tripId) async {
    final docRef = _db.collection('viajes').doc(tripId);
    final snap = await docRef.get();
    if (!snap.exists || snap.data() == null) return;
    final status = (snap.data()!['status'] ?? '').toString();
    if (status != 'Borrador') {
      throw StateError(
        'Solo se pueden eliminar borradores (estado actual: "$status").',
      );
    }
    final empId = (snap.data()!['idEmpresa'] ?? '').toString().trim();
    final startDt = TmsBackbone.parseNullableDate(snap.data()!['startDate']);
    await docRef.delete();
    AdminCacheSyncBus.notify(
      idEmpresa: empId.isNotEmpty ? empId : '*',
      topics: const {AdminCacheTopic.viajes},
      affectedDates: [?startDt],
    );
  }

  /// Anula un despacho exigiendo `motivoCancelacion` obligatorio (>= 5 caracteres) (`ARQ-001`, `ARQ-005`).
  Future<void> anularDespacho({
    required String tripId,
    required String motivo,
    required String adminUid,
    String? adminNombre,
    String? idEmpresa,
  }) async {
    final cleanMotivo = SecurityUtils.sanitizeText(motivo.trim());
    if (cleanMotivo.length < 5) {
      throw ArgumentError(
        'El motivo de cancelación es obligatorio y debe tener al menos 5 caracteres.',
      );
    }

    final tripRef = _db.collection('viajes').doc(tripId);
    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    String? recalcEmpresa;
    DateTime? recalcStartDate;
    String cancelledPrevStatus = '';
    String cancelledJornadaId = '';
    String cancelledChoferId = '';
    String cancelledTractorPlate = '';
    String cancelledTrailerPlate = '';

    await _db.runTransaction<void>((tx) async {
      final snap = await tx.get(tripRef);
      if (!snap.exists || snap.data() == null) {
        throw StateError('El viaje no existe y no puede anularse.');
      }
      final data = snap.data()!;
      final tripEmpresa = (data['idEmpresa'] ?? '').toString();
      if (idEmpresa != null && idEmpresa.isNotEmpty && tripEmpresa != idEmpresa) {
        throw StateError('El viaje no pertenece a la empresa activa.');
      }
      final status = (data['status'] ?? '').toString();
      if (TripModel.estadosInmutables.contains(status)) {
        throw StateError(
          'Viaje bloqueado por liquidación/facturación ($status). No puede anularse.',
        );
      }

      recalcEmpresa = tripEmpresa.isNotEmpty ? tripEmpresa : (idEmpresa ?? '');
      recalcStartDate = TmsBackbone.parseNullableDate(data['startDate']);
      cancelledPrevStatus = status;
      cancelledJornadaId = (data['idJornada'] ?? '').toString().trim();
      cancelledChoferId = (data['idChofer'] ?? '').toString().trim();
      cancelledTractorPlate = (data['vehicleId'] ?? '').toString().trim();
      cancelledTrailerPlate = (data['patenteRemolque'] ?? '').toString().trim();

      tx.update(tripRef, {
        'status': 'Cancelado',
        'hitoActual': TripMilestone.cancelado.persistedValue,
        'requiereConfirmacionCambio': false,
        'canceladoAt': FieldValue.serverTimestamp(),
        'canceladoPor': adminUid,
        'motivoCancelacion': cleanMotivo,
        'updatedAt': FieldValue.serverTimestamp(),
      });

      tx.set(
        auditRef,
        _buildAuditPayload(
          id: auditId,
          idEmpresa: tripEmpresa.isNotEmpty ? tripEmpresa : (idEmpresa ?? ''),
          adminUid: adminUid,
          adminNombre: adminNombre,
          accion: 'ANULACION_DESPACHO',
          coleccion: 'viajes',
          documentoId: tripId,
          detalles: {'motivoCancelacion': cleanMotivo, 'estadoAnterior': status},
        ),
      );
    });

    if (cancelledPrevStatus == 'En Ruta' &&
        recalcEmpresa != null &&
        recalcEmpresa!.isNotEmpty) {
      await _releaseOrphanTripVehicleOccupancy(
        idEmpresa: recalcEmpresa!,
        idJornada: cancelledJornadaId,
        idChofer: cancelledChoferId,
        tractorPlate: cancelledTractorPlate,
        trailerPlate: cancelledTrailerPlate,
        tripId: tripId,
      );
    }

    if (recalcEmpresa != null && recalcStartDate != null) {
      await _queueHistoricalRecalcIfNeeded(recalcEmpresa!, recalcStartDate!);
    }
    AdminCacheSyncBus.notify(
      idEmpresa: (recalcEmpresa != null && recalcEmpresa!.isNotEmpty)
          ? recalcEmpresa!
          : (idEmpresa ?? '*'),
      topics: cancelledPrevStatus == 'En Ruta'
          ? const {AdminCacheTopic.viajes, AdminCacheTopic.vehiculos}
          : const {AdminCacheTopic.viajes},
      affectedDates: [?recalcStartDate],
    );
  }

  /// Registra un relevo `'En Ruta'` de forma estrictamente transaccional (`ARQ-002`, `B03A` TODO):
  /// actualiza `idChofer`/`driverName`/`vehicleId`/`idJornada`/`relevoInicioAt`/`tramosRelevo`/`participantesUids`,
  /// acredita `kmTramoA` al `currentOdometer` del Tracto A en la misma transacción y audita la acción.
  Future<void> registrarRelevoViaje({
    required String tripId,
    required String idEmpresa,
    required String conductorAId,
    required String conductorANombre,
    required String patenteTractoA,
    required double kmTramoA,
    required String conductorBId,
    required String conductorBNombre,
    required String patenteTractoB,
    required String adminUid,
    String? adminNombre,
    String? motivo,
  }) async {
    if (kmTramoA < 0 || !kmTramoA.isFinite) {
      throw ArgumentError('Los kilómetros del Tramo A deben ser mayores o iguales a 0.');
    }
    if (conductorBId.trim().isEmpty) {
      throw ArgumentError('Debe especificar el conductor de relevo (Conductor B).');
    }
    await _assertDriverLaborallyActive(conductorBId.trim());

    final tripRef = _db.collection('viajes').doc(tripId);
    final preSnap = await tripRef.get();
    if (!preSnap.exists || preSnap.data() == null) {
      throw StateError('El viaje no existe y no puede relevarse.');
    }
    final preData = preSnap.data()!;
    final preStatus = (preData['status'] ?? '').toString();
    if (TripModel.estadosInmutables.contains(preStatus)) {
      throw StateError(
        'Viaje bloqueado por liquidación/facturación ($preStatus). No puede registrarse relevo.',
      );
    }
    if (preStatus != 'En Ruta') {
      throw StateError(
        'Solo se puede registrar relevo en viajes En Ruta (estado actual: "$preStatus").',
      );
    }
    final effectiveEmpresa =
        idEmpresa.isNotEmpty ? idEmpresa : (preData['idEmpresa'] ?? '').toString();

    // Búsqueda previa (fuera de tx) de jornada activa del Chofer B y ref del Tracto A
    String? activeShiftBId;
    if (effectiveEmpresa.isNotEmpty) {
      final shiftSnap = await _db
          .collection('jornadas')
          .where('idEmpresa', isEqualTo: effectiveEmpresa)
          .where('idChofer', isEqualTo: conductorBId.trim())
          .where('status', isEqualTo: 'Activa')
          .limit(1)
          .get();
      if (shiftSnap.docs.isNotEmpty) {
        activeShiftBId = shiftSnap.docs.first.id;
      }
    }

    final vehicleARef = await _resolveVehicleRef(patenteTractoA.trim(), effectiveEmpresa);
    final validatedVehicleB = await _assertActiveMotorizedForTenant(
      idEmpresa: effectiveEmpresa,
      plateOrId: patenteTractoB.trim(),
      contextLabel: 'Relevo en Ruta',
    );
    await _assertNoActiveTripConflictInDb(
      idEmpresa: effectiveEmpresa,
      vehicle: validatedVehicleB,
      excludingTripId: tripId,
    );
    final vehicleBRef = _db.collection('vehiculos').doc(validatedVehicleB.id);

    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    String? recalcEmpresa;
    DateTime? recalcStartDate;
    bool applyOdoA = false;

    await _db.runTransaction<void>((tx) async {
      // TODAS las lecturas (tx.get) antes de cualquier escritura
      final tripSnap = await tx.get(tripRef);
      final vehicleASnap = vehicleARef != null ? await tx.get(vehicleARef) : null;
      final vehicleBSnap = (vehicleARef != null && vehicleBRef.path == vehicleARef.path)
          ? vehicleASnap
          : await tx.get(vehicleBRef);

      if (!tripSnap.exists || tripSnap.data() == null) {
        throw StateError('El viaje no existe y no puede relevarse.');
      }
      final data = tripSnap.data()!;
      final tripEmpresa = (data['idEmpresa'] ?? '').toString();
      if (effectiveEmpresa.isNotEmpty && tripEmpresa != effectiveEmpresa) {
        throw StateError('El viaje no pertenece a la empresa activa.');
      }
      final status = (data['status'] ?? '').toString();
      if (TripModel.estadosInmutables.contains(status)) {
        throw StateError(
          'Viaje bloqueado por liquidación/facturación ($status). No puede registrarse relevo.',
        );
      }
      if (status != 'En Ruta') {
        throw StateError(
          'Solo se puede registrar relevo en viajes En Ruta (estado actual: "$status").',
        );
      }

      recalcEmpresa = tripEmpresa.isNotEmpty ? tripEmpresa : effectiveEmpresa;
      recalcStartDate = TmsBackbone.parseNullableDate(data['startDate']);

      final existingRelays = ((data['tramosRelevo'] as List?) ?? const [])
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .where((m) => m['estadoTramo'] != 'en_curso_relevo')
          .toList();

      final nowIso = TripModel.serializeStartDate(DateTime.now());
      final applyOdoATx = kmTramoA > 0 && vehicleARef != null && (vehicleASnap?.exists ?? false);
      applyOdoA = applyOdoATx;
      final cleanMotivo = motivo != null ? SecurityUtils.sanitizeText(motivo.trim()) : null;

      existingRelays.add({
        'conductorId': conductorAId.trim(),
        'conductorNombre': SecurityUtils.sanitizeText(conductorANombre.trim()),
        'patenteTracto': patenteTractoA.trim().toUpperCase(),
        'kmRecorridos': kmTramoA,
        'estadoTramo': 'cerrado_relevo',
        'fechaRelevo': nowIso,
        'odometerApplied': applyOdoATx,
        if (cleanMotivo != null && cleanMotivo.isNotEmpty) 'motivo': cleanMotivo,
      });
      existingRelays.add({
        'conductorId': conductorBId.trim(),
        'conductorNombre': SecurityUtils.sanitizeText(conductorBNombre.trim()),
        'patenteTracto': patenteTractoB.trim().toUpperCase(),
        'kmRecorridos': 0.0,
        'estadoTramo': 'en_curso_relevo',
        'fechaRelevo': nowIso,
      });

      final participants = <String>{};
      final rawParticipants = data['participantesUids'];
      if (rawParticipants is List) {
        for (final p in rawParticipants) {
          final s = p?.toString().trim() ?? '';
          if (s.isNotEmpty) participants.add(s);
        }
      }
      final prevChofer = (data['idChofer'] ?? '').toString().trim();
      if (prevChofer.isNotEmpty) participants.add(prevChofer);
      if (conductorAId.trim().isNotEmpty) participants.add(conductorAId.trim());
      participants.add(conductorBId.trim());

      // ESCRITURAS (todas después de los tx.get)
      final sameVehicle = vehicleARef != null && vehicleARef.path == vehicleBRef.path;
      if (vehicleARef != null && (vehicleASnap?.exists ?? false)) {
        final patchA = <String, dynamic>{
          if (applyOdoATx) 'currentOdometer': FieldValue.increment(kmTramoA),
          if (!sameVehicle && (vehicleASnap!.data()?['viajeActivoId']?.toString() ?? '') == tripId)
            'viajeActivoId': null,
          if (sameVehicle)
            ..._buildVehicleHistoryStampPatch(
              vehicleASnap!.data(),
              DateTime.now(),
              isMotorized: true,
              activeTripId: tripId,
            ),
        };
        if (patchA.isNotEmpty) {
          tx.update(vehicleARef, patchA);
        }
      }
      if (!sameVehicle && (vehicleBSnap?.exists ?? false)) {
        tx.update(
          vehicleBRef,
          _buildVehicleHistoryStampPatch(
            vehicleBSnap!.data(),
            DateTime.now(),
            isMotorized: true,
            activeTripId: tripId,
          ),
        );
      }

      tx.update(tripRef, {
        'idChofer': conductorBId.trim(),
        'driverName': SecurityUtils.sanitizeText(conductorBNombre.trim()),
        'vehicleId': validatedVehicleB.patente,
        'vehicleDocId': validatedVehicleB.id,
        'idJornada': activeShiftBId ?? '',
        'relevoInicioAt': nowIso,
        'tramosRelevo': existingRelays,
        'participantesUids': participants.toList(),
        'requiereConfirmacionCambio': true,
        'cambioConfirmadoAt': null,
        'ultimoCambioResumen': SecurityUtils.sanitizeText(
          'Relevo en ruta: Tracto ${validatedVehicleB.patente} · Conductor ${conductorBNombre.trim()}',
        ),
        'updatedAt': FieldValue.serverTimestamp(),
      });

      tx.set(
        auditRef,
        _buildAuditPayload(
          id: auditId,
          idEmpresa: tripEmpresa.isNotEmpty ? tripEmpresa : effectiveEmpresa,
          adminUid: adminUid,
          adminNombre: adminNombre,
          accion: 'RELEVO_EN_RUTA',
          coleccion: 'viajes',
          documentoId: tripId,
          detalles: {
            'conductorAId': conductorAId.trim(),
            'patenteTractoA': patenteTractoA.trim().toUpperCase(),
            'kmTramoA': kmTramoA,
            'odometerAppliedA': applyOdoA,
            'conductorBId': conductorBId.trim(),
            'patenteTractoB': patenteTractoB.trim().toUpperCase(),
            if (cleanMotivo != null && cleanMotivo.isNotEmpty) 'motivo': cleanMotivo,
          },
        ),
      );
    });

    if (recalcEmpresa != null && recalcStartDate != null) {
      await _queueHistoricalRecalcIfNeeded(recalcEmpresa!, recalcStartDate!);
    }
    AdminCacheSyncBus.notify(
      idEmpresa: (recalcEmpresa != null && recalcEmpresa!.isNotEmpty) ? recalcEmpresa! : '*',
      topics: applyOdoA
          ? const {AdminCacheTopic.viajes, AdminCacheTopic.vehiculos}
          : const {AdminCacheTopic.viajes},
      affectedDates: [?recalcStartDate],
    );
  }

  /// Aprueba un viaje retroactivo en estado `'Pendiente_Aprobacion'` (`CNT-016`):
  /// lo pasa a `'Finalizado'`, suma `totalKm` al odómetro del vehículo una sola vez (`odometerApplied`)
  /// y registra auditoría de forma atómica.
  Future<void> aprobarRetroViaje({
    required String tripId,
    required String adminUid,
    String? adminNombre,
    String? idEmpresa,
  }) async {
    final tripRef = _db.collection('viajes').doc(tripId);
    final preSnap = await tripRef.get();
    final preData = preSnap.data();
    final effectiveEmpresa =
        (idEmpresa != null && idEmpresa.isNotEmpty) ? idEmpresa : (preData?['idEmpresa'] ?? '').toString();
    final preVehicleKey = preData?['vehicleId']?.toString();
    final vehicleRef = await _resolveVehicleRef(preVehicleKey, effectiveEmpresa);

    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    String? recalcEmpresa;
    DateTime? recalcStartDate;
    double approvedKm = 0.0;
    String? approvedPlate;

    await _db.runTransaction<void>((tx) async {
      // TODAS las lecturas (tx.get) antes de cualquier escritura
      final tripSnap = await tx.get(tripRef);
      final vehicleSnap = vehicleRef != null ? await tx.get(vehicleRef) : null;

      if (!tripSnap.exists || tripSnap.data() == null) {
        throw StateError('El viaje retroactivo no existe.');
      }
      final data = tripSnap.data()!;
      final tripEmpresa = (data['idEmpresa'] ?? '').toString();
      if (idEmpresa != null && idEmpresa.isNotEmpty && tripEmpresa != idEmpresa) {
        throw StateError('El viaje no pertenece a la empresa activa.');
      }
      final status = (data['status'] ?? '').toString();
      if (status != 'Pendiente_Aprobacion') {
        throw StateError(
          'Solo se pueden aprobar viajes en estado Pendiente_Aprobacion (actual: "$status").',
        );
      }

      final alreadyApplied = data['odometerApplied'] == true;
      final totalKm = (data['totalKm'] as num?)?.toDouble() ?? 0.0;
      approvedKm = totalKm;
      approvedPlate = (data['vehicleId'] ?? '').toString();
      final applyOdo =
          !alreadyApplied && totalKm > 0 && vehicleRef != null && (vehicleSnap?.exists ?? false);

      final tripStartDt = TmsBackbone.parseDate(data['startDate']);
      final updates = <String, dynamic>{
        'status': 'Finalizado',
        'hitoActual': TripMilestone.finalizado.persistedValue,
        'aprobadoPor': adminUid,
        'aprobadoEn': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      };
      if (applyOdo) {
        updates['odometerApplied'] = true;
        updates['odometerKmApplied'] = totalKm;
      }
      if (vehicleRef != null && (vehicleSnap?.exists ?? false)) {
        final vehPatch = _buildVehicleHistoryStampPatch(
          vehicleSnap!.data(),
          tripStartDt,
          isMotorized: !FleetQuotaService.isSemirremolqueTipo(vehicleSnap.data()?['tipoUnidad']),
        );
        if (applyOdo) {
          vehPatch['currentOdometer'] = FieldValue.increment(totalKm);
        }
        tx.update(vehicleRef, vehPatch);
      }

      tx.update(tripRef, updates);
      tx.set(
        auditRef,
        _buildAuditPayload(
          id: auditId,
          idEmpresa: tripEmpresa.isNotEmpty ? tripEmpresa : effectiveEmpresa,
          adminUid: adminUid,
          adminNombre: adminNombre,
          accion: 'APROBACION_RETRO_VIAJE',
          coleccion: 'viajes',
          documentoId: tripId,
          detalles: {
            'totalKm': totalKm,
            'odometerApplied': applyOdo,
          },
        ),
      );

      recalcEmpresa = tripEmpresa;
      recalcStartDate = tripStartDt;
    });

    if (recalcEmpresa != null && recalcStartDate != null && approvedKm > 0) {
      await _checkExcessiveDailyKmSignal(
        idEmpresa: recalcEmpresa!,
        plate: approvedPlate,
        candidateKm: approvedKm,
        referenceTime: recalcStartDate!,
        tripId: tripId,
        actorUid: adminUid,
        actorNombre: adminNombre,
      );
    }

    if (recalcEmpresa != null && recalcStartDate != null) {
      await _queueHistoricalRecalcIfNeeded(recalcEmpresa!, recalcStartDate!);
    }
    AdminCacheSyncBus.notify(
      idEmpresa: (recalcEmpresa != null && recalcEmpresa!.isNotEmpty) ? recalcEmpresa! : '*',
      topics: const {AdminCacheTopic.viajes, AdminCacheTopic.vehiculos},
      affectedDates: [?recalcStartDate],
    );
  }

  /// Rechaza un viaje retroactivo en `'Pendiente_Aprobacion'` (`CNT-016`):
  /// exige motivo (>= 5 chars), lo pasa a `'Cancelado'` sin tocar odómetro y audita.
  Future<void> rechazarRetroViaje({
    required String tripId,
    required String adminUid,
    required String motivo,
    String? adminNombre,
    String? idEmpresa,
  }) async {
    final cleanMotivo = SecurityUtils.sanitizeText(motivo.trim());
    if (cleanMotivo.length < 5) {
      throw ArgumentError(
        'El motivo de rechazo es obligatorio y debe tener al menos 5 caracteres.',
      );
    }

    final tripRef = _db.collection('viajes').doc(tripId);
    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    await _db.runTransaction<void>((tx) async {
      final tripSnap = await tx.get(tripRef);
      if (!tripSnap.exists || tripSnap.data() == null) {
        throw StateError('El viaje retroactivo no existe.');
      }
      final data = tripSnap.data()!;
      final tripEmpresa = (data['idEmpresa'] ?? '').toString();
      if (idEmpresa != null && idEmpresa.isNotEmpty && tripEmpresa != idEmpresa) {
        throw StateError('El viaje no pertenece a la empresa activa.');
      }
      final status = (data['status'] ?? '').toString();
      if (status != 'Pendiente_Aprobacion') {
        throw StateError(
          'Solo se pueden rechazar viajes en estado Pendiente_Aprobacion (actual: "$status").',
        );
      }

      tx.update(tripRef, {
        'status': 'Cancelado',
        'hitoActual': TripMilestone.cancelado.persistedValue,
        'canceladoPor': adminUid,
        'canceladoAt': FieldValue.serverTimestamp(),
        'motivoCancelacion': cleanMotivo,
        'updatedAt': FieldValue.serverTimestamp(),
      });

      tx.set(
        auditRef,
        _buildAuditPayload(
          id: auditId,
          idEmpresa: tripEmpresa.isNotEmpty ? tripEmpresa : (idEmpresa ?? ''),
          adminUid: adminUid,
          adminNombre: adminNombre,
          accion: 'RECHAZO_RETRO_VIAJE',
          coleccion: 'viajes',
          documentoId: tripId,
          detalles: {'motivoCancelacion': cleanMotivo},
        ),
      );
    });
    AdminCacheSyncBus.notify(
      idEmpresa: '*',
      topics: const {AdminCacheTopic.viajes},
    );
  }

  /// Registra directamente desde Web un viaje ya ejecutado (ej. chofer pasivo sin pasar por cabina)
  /// en una transacción estricta e idempotente (`ARQ-007`, `ARQ-010`):
  /// valida `ContainerValidator`, `endDate >= startDate`, chofer laboralmente activo, sincroniza `value` ↔ `tarifaFlete`,
  /// normaliza `osNumber`, acredita `1 × totalKm` al odómetro (`odometerApplied: true`), registra `auditoria`
  /// y encola recálculo histórico si aplica.
  Future<TripModel> createFinalizedWebTrip({
    required TripModel trip,
    required String adminUid,
    String? adminNombre,
  }) async {
    final cleanEmpresa = trip.idEmpresa.trim();
    if (cleanEmpresa.isEmpty) {
      throw ArgumentError('idEmpresa es obligatorio para registrar un viaje desde Web.');
    }
    await _assertSubscriptionWritable(cleanEmpresa);
    if (trip.idChofer.trim().isEmpty) {
      throw ArgumentError('Debe asignar un conductor válido al viaje.');
    }
    ContainerValidator.assertValidIfPresent(trip.containerNumber);
    await _assertDriverLaborallyActive(trip.idChofer, status: 'Finalizado');

    final DateTime effectiveStart = trip.startDate;
    final DateTime effectiveEnd = trip.endDate ?? effectiveStart;
    if (effectiveEnd.isBefore(effectiveStart)) {
      throw ArgumentError(
        'La fecha de término no puede ser anterior a la fecha de inicio del viaje.',
      );
    }

    final double effectiveTarifa = trip.effectiveTarifaFlete;
    if (!effectiveTarifa.isFinite || effectiveTarifa < 0) {
      throw ArgumentError('La tarifa del flete debe ser mayor o igual a \$0.');
    }
    final double totalKm = (trip.totalKm != null && trip.totalKm!.isFinite && trip.totalKm! > 0)
        ? trip.totalKm!
        : 0.0;

    final String effectiveBillingType = TripModel.billingTypesValidos.contains(trip.billingType)
        ? trip.billingType
        : TripModel.billingTypeOs;
    final cleanOs = trip.osNumber != null
        ? SecurityUtils.sanitizeText(trip.osNumber!.trim())
        : null;
    final cleanGuide = trip.guideNumber != null
        ? SecurityUtils.sanitizeText(trip.guideNumber!.trim())
        : null;
    final cleanContainer = trip.containerNumber != null && trip.containerNumber!.trim().isNotEmpty
        ? ContainerValidator.clean(trip.containerNumber!)
        : null;
    final cleanChofer = trip.idChofer.trim();
    final participants = <String>{
      ...trip.participantesUids.map((e) => e.trim()).where((e) => e.isNotEmpty),
      cleanChofer,
    }.toList();

    final docRef = trip.id.trim().isEmpty
        ? _db.collection('viajes').doc()
        : _db.collection('viajes').doc(trip.id.trim());
    // Candados 1 y 3 (Bloque 3B): todo viaje finalizado desde Web exige unidad motorizada registrada y activa
    final validatedVehicle = await _assertActiveMotorizedForTenant(
      idEmpresa: cleanEmpresa,
      plateOrId: trip.vehicleId,
      contextLabel: 'Viaje Finalizado Web',
    );
    final vehicleRef = _db.collection('vehiculos').doc(validatedVehicle.id);
    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    late TripModel createdTrip;
    bool applyOdo = false;

    await _db.runTransaction<void>((tx) async {
      // TODAS las lecturas (tx.get) ANTES de cualquier escritura
      final existingTripSnap = await tx.get(docRef);
      final vehicleSnap = await tx.get(vehicleRef);

      if (existingTripSnap.exists) {
        throw StateError('El viaje ${docRef.id} ya existe y no puede crearse dos veces.');
      }

      final applyOdoTx = totalKm > 0 && vehicleSnap.exists;
      applyOdo = applyOdoTx;
      final endIso = TripModel.serializeStartDate(effectiveEnd);

      createdTrip = trip.copyWith(
        id: docRef.id,
        idEmpresa: cleanEmpresa,
        idChofer: cleanChofer,
        idJornada: trip.idJornada.trim().isNotEmpty ? trip.idJornada.trim() : 'WEB_ADMIN',
        origin: SecurityUtils.sanitizeText(trip.origin.trim()),
        destination: SecurityUtils.sanitizeText(trip.destination.trim()),
        puntoDescarga: SecurityUtils.sanitizeText((trip.puntoDescarga ?? trip.destination).trim()),
        client: SecurityUtils.sanitizeText(trip.client.trim()),
        mandante: SecurityUtils.sanitizeText(
          trip.mandante.trim().isNotEmpty ? trip.mandante.trim() : trip.client.trim(),
        ),
        comments: SecurityUtils.sanitizeText(trip.comments.trim()),
        status: 'Finalizado',
        hitoActual: TripMilestone.finalizado.persistedValue,
        startDate: effectiveStart,
        endDate: effectiveEnd,
        value: effectiveTarifa,
        tarifaFlete: effectiveTarifa,
        billingType: effectiveBillingType,
        osNumber: (cleanOs != null && cleanOs.isNotEmpty) ? cleanOs : null,
        clearOsNumber: cleanOs == null || cleanOs.isEmpty,
        guideNumber: (cleanGuide != null && cleanGuide.isNotEmpty) ? cleanGuide : null,
        containerNumber: cleanContainer,
        vehicleId: validatedVehicle.patente,
        totalKm: totalKm,
        origenRegistro: 'web_cierre_directo',
        participantesUids: participants,
        odometerApplied: applyOdoTx,
        odometerKmApplied: applyOdoTx ? totalKm : null,
        cerradoDesdeWeb: true,
        cerradoPorAdminUid: adminUid,
        hitos: [
          ...?trip.hitos,
          {
            'nombre': TripMilestone.finalizado.persistedValue,
            'timestamp': endIso,
            'origen': 'web_cierre_directo',
            'adminUid': adminUid,
          },
        ],
      );

      final payload = createdTrip.toMap();
      payload['vehicleDocId'] = validatedVehicle.id;
      payload['startedAtServer'] = FieldValue.serverTimestamp();
      payload['updatedAt'] = FieldValue.serverTimestamp();

      // ESCRITURAS después de todas las lecturas
      if (vehicleSnap.exists) {
        final vehPatch = _buildVehicleHistoryStampPatch(
          vehicleSnap.data(),
          effectiveStart,
          isMotorized: true,
        );
        if (applyOdoTx) {
          vehPatch['currentOdometer'] = FieldValue.increment(totalKm);
        }
        tx.update(vehicleRef, vehPatch);
      }
      tx.set(docRef, payload);
      tx.set(
        auditRef,
        _buildAuditPayload(
          id: auditId,
          idEmpresa: cleanEmpresa,
          adminUid: adminUid,
          adminNombre: adminNombre,
          accion: 'ALTA_VIAJE_FINALIZADO_WEB',
          coleccion: 'viajes',
          documentoId: docRef.id,
          detalles: {
            'idChofer': cleanChofer,
            'totalKm': totalKm,
            'odometerApplied': applyOdo,
            'value': effectiveTarifa,
            'billingType': effectiveBillingType,
            if (cleanOs != null && cleanOs.isNotEmpty) 'osNumber': cleanOs,
          },
        ),
      );
    });

    if (totalKm > 0) {
      await _checkExcessiveDailyKmSignal(
        idEmpresa: cleanEmpresa,
        plate: validatedVehicle.patente,
        candidateKm: totalKm,
        referenceTime: effectiveEnd,
        tripId: createdTrip.id,
        actorUid: adminUid,
        actorNombre: adminNombre,
      );
    }

    await _queueHistoricalRecalcIfNeeded(cleanEmpresa, effectiveStart);
    AdminCacheSyncBus.notify(
      idEmpresa: cleanEmpresa,
      topics: const {AdminCacheTopic.viajes, AdminCacheTopic.vehiculos},
      affectedDates: [effectiveStart],
    );
    return createdTrip;
  }

  /// Retorna los viajes OS operativos en estado `'Finalizado'` sin liquidar,
  /// listos para conciliación Ziyu (`CNT-026`, `CNT-027`). Acotado con `.limit(500)` para Spark.
  Future<List<TripModel>> getTripsForConciliation(String idEmpresa, {int limit = 500}) async {
    final snapshot = await _db
        .collection('viajes')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .where('billingType', isEqualTo: 'OS')
        .where('status', isEqualTo: 'Finalizado')
        .limit(limit)
        .get();

    return snapshot.docs
        .map((d) => TripModel.fromMap(d.data(), d.id))
        .where((t) =>
            t.isRealizadoOperativo &&
            t.status == 'Finalizado' &&
            (t.liquidacionId == null || t.liquidacionId!.trim().isEmpty) &&
            t.totalFacturableNeto > 0)
        .toList();
  }

  /// Retorna todos los gastos del mes indicado para la empresa.
  Stream<List<ExpenseModel>> watchMonthlyExpenses(String idEmpresa, DateTime month) {
    final monthStart = DateTime(month.year, month.month, 1).toIso8601String();
    final monthEnd = DateTime(month.year, month.month + 1, 1).toIso8601String();

    return _db
        .collection('gastos')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .where('date', isGreaterThanOrEqualTo: monthStart)
        .where('date', isLessThan: monthEnd)
        .snapshots()
        .map((s) => s.docs.map((d) => ExpenseModel.fromMap(d.data(), d.id)).toList());
  }

  /// Ventana acotada de gastos recientes (por defecto 90 días, máx. [limit] docs) para
  /// Estanque Digital sin corte artificial de fin de mes (`CNT-034`).
  /// Usa el índice compuesto ya desplegado `gastos (idEmpresa ASC, date ASC)`.
  Stream<List<ExpenseModel>> watchRecentExpensesWindow(
    String idEmpresa, {
    int days = 90,
    int limit = 400,
  }) {
    final cutoff = DateTime.now().subtract(Duration(days: days)).toIso8601String();
    return _db
        .collection('gastos')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .where('date', isGreaterThanOrEqualTo: cutoff)
        .limit(limit)
        .snapshots()
        .map((s) {
      final list = s.docs.map((d) => ExpenseModel.fromMap(d.data(), d.id)).toList()
        ..sort((a, b) => b.date.compareTo(a.date));
      return list;
    });
  }

  /// Libera ocupación residual en `vehiculos/{id}` cuando un viaje `'En Ruta'` es eliminado o anulado desde Web.
  /// - Si la jornada asociada ya no existe o no está `'Activa'`, libera tracto y semirremolque vinculados.
  /// - Si la jornada sigue `'Activa'`, conserva el tracto asignado a la jornada pero libera el semirremolque del viaje eliminado
  ///   cuando no corresponde a la patente principal de la jornada.
  Future<void> _releaseOrphanTripVehicleOccupancy({
    required String idEmpresa,
    required String idJornada,
    required String idChofer,
    required String tractorPlate,
    required String trailerPlate,
    String? tripId,
  }) async {
    if (idEmpresa.isEmpty) return;

    String normalizePlate(String raw) =>
        raw.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

    bool shiftStillActive = false;
    String activeShiftTractorNorm = '';
    if (idJornada.isNotEmpty) {
      try {
        final shiftSnap = await _db.collection('jornadas').doc(idJornada).get();
        final shiftData = shiftSnap.data();
        if (shiftSnap.exists &&
            shiftData != null &&
            (shiftData['status'] ?? '').toString() == 'Activa') {
          shiftStillActive = true;
          activeShiftTractorNorm =
              normalizePlate((shiftData['patenteCamion'] ?? '').toString());
        }
      } catch (_) {}
    }

    final targetTractorNorm = normalizePlate(tractorPlate);
    final targetTrailerNorm = normalizePlate(trailerPlate);

    try {
      final snap = await _db
          .collection('vehiculos')
          .where('idEmpresa', isEqualTo: idEmpresa)
          .get();

      for (final doc in snap.docs) {
        final data = doc.data();
        final docPlateNorm = normalizePlate((data['patente'] ?? '').toString());
        final docOccUid = (data['ocupadoPorUid'] ?? '').toString().trim();
        final docShiftId = (data['jornadaActivaId'] ?? '').toString().trim();
        final docViajeActivo = (data['viajeActivoId'] ?? '').toString().trim();

        final matchesTripLock =
            tripId != null && tripId.isNotEmpty && docViajeActivo == tripId;
        final belongsToDriverOrShift =
            (idJornada.isNotEmpty && docShiftId == idJornada) ||
            (idChofer.isNotEmpty && docOccUid == idChofer);

        final matchesTractor =
            targetTractorNorm.isNotEmpty && docPlateNorm == targetTractorNorm;
        final matchesTrailer =
            targetTrailerNorm.isNotEmpty && docPlateNorm == targetTrailerNorm;

        final patch = <String, dynamic>{};
        if (matchesTripLock || (matchesTractor && docViajeActivo.isNotEmpty && tripId == null)) {
          patch['viajeActivoId'] = null;
        }

        if (belongsToDriverOrShift) {
          final bool shouldReleaseShift;
          if (!shiftStillActive) {
            shouldReleaseShift = (idJornada.isNotEmpty && docShiftId == idJornada) ||
                matchesTractor ||
                matchesTrailer;
          } else {
            // Jornada activa: mantener el tracto de la jornada, liberar solo el semirremolque del viaje borrado
            shouldReleaseShift = matchesTrailer && docPlateNorm != activeShiftTractorNorm;
          }

          if (shouldReleaseShift) {
            patch['ocupadoPorUid'] = null;
            patch['ocupadoPorNombre'] = null;
            patch['jornadaActivaId'] = null;
          }
        }

        if (patch.isNotEmpty) {
          await doc.reference.update(patch);
        }
      }
    } catch (_) {}
  }

  /// Libera la ocupación cross-chofer (`ocupadoPorUid`, `ocupadoPorNombre`, `jornadaActivaId`)
  /// de cualquier unidad vinculada a una jornada cerrada administrativamente (`TODO(B05B)`).
  Future<void> releaseShiftVehicleOccupancy({
    required String idEmpresa,
    required String shiftId,
  }) async {
    if (idEmpresa.isEmpty || shiftId.isEmpty) return;
    final snap = await _db
        .collection('vehiculos')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .get();
    for (final doc in snap.docs) {
      if ((doc.data()['jornadaActivaId'] ?? '').toString() == shiftId) {
        await doc.reference.update({
          'ocupadoPorUid': null,
          'ocupadoPorNombre': null,
          'jornadaActivaId': null,
        });
      }
    }
    AdminCacheSyncBus.notify(
      idEmpresa: idEmpresa,
      topics: const {AdminCacheTopic.vehiculos},
    );
  }

  /// Retorna todas las jornadas iniciadas en el mes indicado para la empresa.
  Stream<List<ShiftModel>> watchMonthlyShifts(String idEmpresa, DateTime month) {
    final monthStart = DateTime(month.year, month.month, 1).toIso8601String();
    final monthEnd = DateTime(month.year, month.month + 1, 1).toIso8601String();

    return _db
        .collection('jornadas')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .where('startTime', isGreaterThanOrEqualTo: monthStart)
        .where('startTime', isLessThan: monthEnd)
        .snapshots()
        .map((s) => s.docs.map((d) => ShiftModel.fromMap(d.data(), d.id)).toList());
  }

  /// Versión Future (para analítica de tendencia histórica)
  Future<List<TripModel>> getTripsForMonth(String idEmpresa, DateTime month) async {
    final monthStart = DateTime(month.year, month.month, 1).toIso8601String();
    final monthEnd = DateTime(month.year, month.month + 1, 1).toIso8601String();

    final snap = await _db
        .collection('viajes')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .where('startDate', isGreaterThanOrEqualTo: monthStart)
        .where('startDate', isLessThan: monthEnd)
        .get();

    return snap.docs.map((d) => TripModel.fromMap(d.data(), d.id)).toList();
  }

  /// Obtiene el último odómetro real registrado para un vehículo consultando sus jornadas
  Future<double?> getLatestOdometerForVehicle(String idEmpresa, String patente) async {
    try {
      final snapshot = await _db
          .collection('jornadas')
          .where('idEmpresa', isEqualTo: idEmpresa)
          .where('patenteCamion', isEqualTo: patente)
          .orderBy('startTime', descending: true)
          .limit(1)
          .get();

      if (snapshot.docs.isEmpty) return null;
      
      final data = snapshot.docs.first.data();
      final endOdometer = data['endOdometer'];
      final startOdometer = data['startOdometer'];
      
      if (endOdometer != null) {
        return (endOdometer as num).toDouble();
      } else if (startOdometer != null) {
        return (startOdometer as num).toDouble();
      }
      return null;
    } catch (e) {
      return null;
    }
  }

  Future<List<ExpenseModel>> getExpensesForMonth(String idEmpresa, DateTime month) async {
    final monthStart = DateTime(month.year, month.month, 1).toIso8601String();
    final monthEnd = DateTime(month.year, month.month + 1, 1).toIso8601String();
    final snap = await _db
        .collection('gastos')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .where('date', isGreaterThanOrEqualTo: monthStart)
        .where('date', isLessThan: monthEnd)
        .get();
    return snap.docs.map((d) => ExpenseModel.fromMap(d.data(), d.id)).toList();
  }

  Future<void> saveExpense(
    ExpenseModel expense, {
    String? adminUid,
    String? adminNombre,
  }) async {
    await _assertSubscriptionWritable(expense.idEmpresa);
    final typeLower = expense.type.trim().toLowerCase();
    final ExpenseModel normalizedExpense;
    if (typeLower == 'peaje') {
      normalizedExpense = expense.copyWith(
        isExento: true,
        tipoDocumento: ExpenseModel.docComprobantePeaje,
      );
    } else if (ExpenseModel.isSueldoCategory(expense.type)) {
      final safeDoc = (expense.tipoDocumento != null &&
              ExpenseModel.tiposDocumentoValidos.contains(expense.tipoDocumento) &&
              expense.tipoDocumento != ExpenseModel.docFacturaAfecta)
          ? expense.tipoDocumento!
          : ExpenseModel.docSinDoc;
      normalizedExpense = expense.copyWith(
        isExento: true,
        tipoDocumento: safeDoc,
      );
    } else if (expense.tipoDocumento != null &&
        ExpenseModel.tiposDocumentoValidos.contains(expense.tipoDocumento)) {
      normalizedExpense = expense.copyWith(
        isExento: ExpenseModel.isExentoForTipoDocumento(expense.tipoDocumento),
      );
    } else {
      normalizedExpense = expense;
    }

    // Candados 1 y 3 en saveExpense: impedir combustible principal o gastos de ruta en ramplas / patentes fantasmas
    VehicleModel? expenseVeh;
    if ((normalizedExpense.vehicleId ?? '').trim().isNotEmpty &&
        normalizedExpense.idEmpresa.trim().isNotEmpty) {
      final vehRef = await _resolveVehicleRef(
        normalizedExpense.vehicleId,
        normalizedExpense.idEmpresa,
      );
      if (vehRef != null) {
        final vehSnap = await vehRef.get();
        if (vehSnap.exists && vehSnap.data() != null) {
          expenseVeh = VehicleModel.fromMap(vehSnap.data()!, vehSnap.id);
        }
      }
      AntiFraudGuardService.assertExpenseAllowedForVehicle(
        expense: normalizedExpense,
        vehicle: expenseVeh,
      );
    }

    DateTime? previousDate;
    String persistedId;
    if (normalizedExpense.id.isEmpty) {
      final ref = await _db.collection('gastos').add(normalizedExpense.toMap());
      persistedId = ref.id;
    } else {
      final docRef = _db.collection('gastos').doc(normalizedExpense.id);
      persistedId = normalizedExpense.id;
      try {
        final existingSnap = await docRef.get();
        previousDate = TmsBackbone.parseNullableDate(existingSnap.data()?['date']);
      } catch (_) {}
      await docRef.update(normalizedExpense.toMap());
    }

    if (expenseVeh != null && !expenseVeh.tieneHistorialOperativo) {
      try {
        await _db
            .collection('vehiculos')
            .doc(expenseVeh.id)
            .update({'tieneHistorialOperativo': true});
      } catch (_) {}
    }

    if (adminUid != null && adminUid.trim().isNotEmpty && normalizedExpense.idEmpresa.isNotEmpty) {
      final auditId = const Uuid().v4();
      await _db.collection('auditoria').doc(auditId).set(
            _buildAuditPayload(
              id: auditId,
              idEmpresa: normalizedExpense.idEmpresa,
              adminUid: adminUid.trim(),
              adminNombre: adminNombre,
              accion: normalizedExpense.id.isEmpty ? 'REGISTRO_GASTO_WEB' : 'EDICION_GASTO_WEB',
              coleccion: 'gastos',
              documentoId: persistedId,
              detalles: {
                'type': normalizedExpense.type,
                'amount': normalizedExpense.amount,
                'tipoDocumento': normalizedExpense.effectiveTipoDocumento,
                'isExento': normalizedExpense.isExento,
                'idChofer': normalizedExpense.idChofer,
                if (normalizedExpense.vehicleId != null) 'vehicleId': normalizedExpense.vehicleId,
                if (normalizedExpense.tripId != null) 'tripId': normalizedExpense.tripId,
              },
            ),
          );
    }

    await _queueHistoricalRecalcForDateSpan(
      normalizedExpense.idEmpresa,
      previousDate,
      normalizedExpense.date,
    );
    AdminCacheSyncBus.notify(
      idEmpresa: normalizedExpense.idEmpresa,
      topics: const {AdminCacheTopic.gastos},
      affectedDates: [?previousDate, normalizedExpense.date],
    );
  }

  /// Registra un gasto 100% desde el panel Web (`ARQ-009` / `B07B`), preservando `CNT-003`, `CNT-005`,
  /// `CNT-008`, `CNT-033..036`:
  /// - **Combustible**: delega en `TripRepository.recordFuelExpense(..., isAdminOverride: true)` para calibrar
  ///   y actualizar atómicamente el Estanque Digital (tracto `km/L` o auxiliar/Genset `L/h`) sin mezclar estanques.
  /// - **Peaje**: garantiza `isExento: true` + `COMPROBANTE_PEAJE` y deduplicación por `peajeFingerprint`
  ///   cuando hay viaje/jornada vinculada.
  /// - **Otros gastos**: aplica validaciones tributarias, persiste atómicamente con `auditoria`
  ///   (`FieldValue.serverTimestamp()`) y dispara `queueRecalculation` para el mes de la fecha del gasto.
  Future<WebExpenseSaveResult> createWebExpense({
    required ExpenseModel expense,
    required String adminUid,
    String? adminNombre,
    VehicleModel? targetVehicle,
    DateTime? tripStartDate,
    TripRepository? tripRepository,
  }) async {
    final cleanEmpresa = expense.idEmpresa.trim();
    if (cleanEmpresa.isEmpty) {
      throw ArgumentError('idEmpresa es obligatorio para registrar un gasto desde Web.');
    }
    await _assertSubscriptionWritable(cleanEmpresa);
    final cleanAdmin = adminUid.trim();
    if (cleanAdmin.isEmpty) {
      throw ArgumentError('adminUid es obligatorio para registrar un gasto desde Web.');
    }
    if (!expense.amount.isFinite || expense.amount <= 0) {
      throw ArgumentError('El monto del gasto debe ser mayor a \$0.');
    }

    final cleanType = expense.type.trim();
    if (cleanType.isEmpty) {
      throw ArgumentError('La categoría del gasto es obligatoria.');
    }
    final typeLower = cleanType.toLowerCase();
    final cleanDesc = SecurityUtils.sanitizeText(expense.description.trim());
    final cleanId = expense.id.trim().isNotEmpty
        ? expense.id.trim()
        : 'EXP-WEB-${DateTime.now().millisecondsSinceEpoch}-${const Uuid().v4().substring(0, 6)}';
    final effectiveJornada =
        expense.idJornada.trim().isNotEmpty ? expense.idJornada.trim() : 'WEB_ADMIN';
    final effectiveStatus =
        expense.status.trim().isNotEmpty ? expense.status.trim() : 'Pagado';

    final preparedBase = expense.copyWith(
      id: cleanId,
      idEmpresa: cleanEmpresa,
      idChofer: expense.idChofer.trim(),
      idJornada: effectiveJornada,
      type: cleanType,
      description: cleanDesc,
      status: effectiveStatus,
      creadoDesdeWeb: true,
      creadoPorAdminUid: cleanAdmin,
    );

    final effectiveTripRepo = tripRepository ??
        TripRepository(
          firestore: _db,
          cierreService: _cierreService,
        );

    // Candado 1 y 3: validar compatibilidad del vehículo antes de escribir gasto Web
    VehicleModel? preResolvedWebVehicle = targetVehicle;
    if (preResolvedWebVehicle == null &&
        (preparedBase.vehicleId ?? '').trim().isNotEmpty) {
      final vehRef = await _resolveVehicleRef(preparedBase.vehicleId, cleanEmpresa);
      if (vehRef != null) {
        final vehSnap = await vehRef.get();
        if (vehSnap.exists && vehSnap.data() != null) {
          preResolvedWebVehicle = VehicleModel.fromMap(vehSnap.data()!, vehSnap.id);
        }
      }
    }
    if ((preparedBase.vehicleId ?? '').trim().isNotEmpty || preResolvedWebVehicle != null) {
      AntiFraudGuardService.assertExpenseAllowedForVehicle(
        expense: preparedBase,
        vehicle: preResolvedWebVehicle,
      );
    }

    // 1. Combustible: delegación directa a TripRepository.recordFuelExpense (Estanque Digital atómico)
    if (typeLower == 'combustible') {
      final litros = preparedBase.litros;
      if (litros == null || !litros.isFinite || litros <= 0) {
        throw ArgumentError('Los litros cargados deben ser mayores a 0.');
      }
      if (litros > 2000) {
        throw ArgumentError('Los litros cargados no pueden superar 2.000 L por registro.');
      }

      VehicleModel? resolvedVehicle = targetVehicle;
      if (resolvedVehicle == null &&
          preparedBase.vehicleId != null &&
          preparedBase.vehicleId!.trim().isNotEmpty) {
        final vehRef = await _resolveVehicleRef(preparedBase.vehicleId, cleanEmpresa);
        if (vehRef != null) {
          final vehSnap = await vehRef.get();
          if (vehSnap.exists && vehSnap.data() != null) {
            resolvedVehicle = VehicleModel.fromMap(vehSnap.data()!, vehSnap.id);
          }
        }
      }

      if (resolvedVehicle != null) {
        final fuelRes = await effectiveTripRepo.recordFuelExpense(
          expense: preparedBase,
          targetVehicle: resolvedVehicle,
          isAdminOverride: true,
          adminUid: cleanAdmin,
          adminNombre: adminNombre,
        );
        final isAux = fuelRes.expense.destinoCombustible?.trim().toUpperCase() == 'AUXILIAR';
        String msg = isAux
            ? 'Carga auxiliar/Genset registrada exitosamente.'
            : 'Carga de diésel registrada exitosamente.';
        bool warn = false;
        if (fuelRes.rendimientoTramo != null) {
          if (isAux) {
            msg =
                '¡Full Tank Auxiliar! Consumo real: ${fuelRes.rendimientoTramo!.toStringAsFixed(2)} L/h';
          } else {
            final l100 = (100.0 / fuelRes.rendimientoTramo!).toStringAsFixed(1);
            msg =
                '¡Full Tank! Rendimiento real: ${fuelRes.rendimientoTramo!.toStringAsFixed(2)} km/L ($l100 L/100km)';
            if (fuelRes.litrosIntermediosAplicados > 0) {
              msg += ' (+${fuelRes.litrosIntermediosAplicados.toStringAsFixed(0)} L parciales)';
            }
          }
        } else if (fuelRes.warningMessage != null) {
          msg = fuelRes.warningMessage!;
          warn = true;
        }
        return WebExpenseSaveResult(
          saved: true,
          expense: fuelRes.expense,
          fuelResult: fuelRes,
          message: msg,
          isWarning: warn,
        );
      }
      // Si se registra combustible general sin unidad asociada, cae al guardado transaccional estándar
    }

    // 2. Peaje: exento obligatorio + COMPROBANTE_PEAJE + deduplicación si hay viaje/jornada
    if (typeLower == 'peaje') {
      final tollRes = await effectiveTripRepo.addTollExpenseIfNotDuplicate(
        expense: preparedBase,
        tripStartDate: tripStartDate,
        isAdminOverride: true,
        adminUid: cleanAdmin,
        adminNombre: adminNombre,
      );
      return WebExpenseSaveResult(
        saved: tollRes.saved,
        expense: tollRes.expense,
        tollResult: tollRes,
        message: tollRes.message,
        isWarning: !tollRes.saved,
      );
    }

    // 3. Otros gastos generales/operativos (Mantención, Seguro, Arriendo, Sueldo, Activos, Otros)
    final String effectiveTipoDoc;
    if (ExpenseModel.isSueldoCategory(cleanType)) {
      effectiveTipoDoc = (preparedBase.tipoDocumento != null &&
              ExpenseModel.tiposDocumentoValidos.contains(preparedBase.tipoDocumento) &&
              preparedBase.tipoDocumento != ExpenseModel.docFacturaAfecta)
          ? preparedBase.tipoDocumento!
          : ExpenseModel.docSinDoc;
    } else if (preparedBase.tipoDocumento != null &&
        ExpenseModel.tiposDocumentoValidos.contains(preparedBase.tipoDocumento)) {
      effectiveTipoDoc = preparedBase.tipoDocumento!;
    } else {
      effectiveTipoDoc = ExpenseModel.defaultTipoDocumentoForCategory(cleanType);
    }
    final effectiveIsExento = ExpenseModel.isExentoForTipoDocumento(effectiveTipoDoc);

    final finalExpense = preparedBase.copyWith(
      tipoDocumento: effectiveTipoDoc,
      isExento: effectiveIsExento,
    );

    final docRef = _db.collection('gastos').doc(finalExpense.id);
    final vehHistRef = (preResolvedWebVehicle != null && !preResolvedWebVehicle.tieneHistorialOperativo)
        ? _db.collection('vehiculos').doc(preResolvedWebVehicle.id)
        : null;
    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    await _db.runTransaction<void>((tx) async {
      // TODAS las lecturas (tx.get) ANTES de cualquier escritura
      final existingSnap = await tx.get(docRef);
      final vehHistSnap = vehHistRef != null ? await tx.get(vehHistRef) : null;
      if (existingSnap.exists) {
        throw StateError('Este gasto ya fue registrado (${finalExpense.id}).');
      }

      tx.set(docRef, finalExpense.toMap());
      if (vehHistRef != null && (vehHistSnap?.exists ?? false)) {
        tx.update(vehHistRef, {'tieneHistorialOperativo': true});
      }
      tx.set(
        auditRef,
        _buildAuditPayload(
          id: auditId,
          idEmpresa: cleanEmpresa,
          adminUid: cleanAdmin,
          adminNombre: adminNombre,
          accion: 'REGISTRO_GASTO_WEB',
          coleccion: 'gastos',
          documentoId: finalExpense.id,
          detalles: {
            'type': finalExpense.type,
            'amount': finalExpense.amount,
            'tipoDocumento': finalExpense.tipoDocumento,
            'isExento': finalExpense.isExento,
            'idChofer': finalExpense.idChofer,
            if (finalExpense.vehicleId != null) 'vehicleId': finalExpense.vehicleId,
            if (finalExpense.tripId != null) 'tripId': finalExpense.tripId,
          },
        ),
      );
    });

    await _queueHistoricalRecalcIfNeeded(cleanEmpresa, finalExpense.date);
    AdminCacheSyncBus.notify(
      idEmpresa: cleanEmpresa,
      topics: const {AdminCacheTopic.gastos},
      affectedDates: [finalExpense.date],
    );

    return WebExpenseSaveResult(
      saved: true,
      expense: finalExpense,
      message: 'Gasto registrado exitosamente.',
    );
  }

  /// Sincroniza en `gastos` el ajuste manual / detección GPS de peajes desde **Editar Viaje**
  /// (Ola 2 · Bloque 4C) en un solo `WriteBatch` atómico con auditoría, sin alterar tarifas
  /// ni romper Liquidaciones / Ziyu (`0` lecturas extra de `gastos`).
  Future<TripTollSyncPlan> syncTripTolls({
    required TripModel trip,
    required List<ExpenseModel> existingTripTolls,
    required double targetTotalClp,
    required String adminUid,
    String? adminNombre,
    VehicleModel? vehicle,
    List<GpsDetectedTollPass> appliedGpsPasses = const [],
  }) async {
    if (trip.isBloqueadoPorLiquidacion) {
      throw StateError(
        'Viaje bloqueado por liquidación/facturación (${trip.status}). No se pueden modificar sus peajes.',
      );
    }

    final cleanEmpresa = trip.idEmpresa.trim();
    if (cleanEmpresa.isEmpty) {
      throw ArgumentError('idEmpresa es obligatorio para sincronizar peajes del viaje.');
    }

    final plan = TripTollAuditService.planManualTollSync(
      trip: trip,
      existingTripTolls: existingTripTolls,
      targetTotalClp: targetTotalClp,
      adminUid: adminUid,
      vehicle: vehicle,
      appliedGpsPasses: appliedGpsPasses,
    );

    if (!plan.hasChanges) {
      return plan;
    }

    await _assertSubscriptionWritable(cleanEmpresa);

    if (vehicle != null) {
      for (final exp in [...plan.toCreate, ...plan.toUpdate]) {
        AntiFraudGuardService.assertExpenseAllowedForVehicle(
          expense: exp,
          vehicle: vehicle,
        );
      }
    }

    final batch = _db.batch();
    final affectedDates = <DateTime>[trip.startDate];
    if (trip.endDate != null) affectedDates.add(trip.endDate!);

    for (final exp in plan.toCreate) {
      batch.set(_db.collection('gastos').doc(exp.id), exp.toMap());
      affectedDates.add(exp.date);
    }
    for (final exp in plan.toUpdate) {
      batch.set(_db.collection('gastos').doc(exp.id), exp.toMap(), SetOptions(merge: true));
      affectedDates.add(exp.date);
    }
    for (final delId in plan.toDeleteIds) {
      batch.delete(_db.collection('gastos').doc(delId));
    }

    final cleanAdmin = adminUid.trim();
    if (cleanAdmin.isNotEmpty) {
      final auditId = const Uuid().v4();
      batch.set(
        _db.collection('auditoria').doc(auditId),
        _buildAuditPayload(
          id: auditId,
          idEmpresa: cleanEmpresa,
          adminUid: cleanAdmin,
          adminNombre: adminNombre,
          accion: 'AJUSTE_PEAJES_VIAJE_WEB',
          coleccion: 'gastos',
          documentoId: trip.id,
          detalles: {
            'tripId': trip.id,
            'previousTotal': existingTripTolls.fold<double>(0.0, (s, e) => s + e.amount),
            'resultingTotal': plan.resultingTotal,
            'createdCount': plan.toCreate.length,
            'updatedCount': plan.toUpdate.length,
            'deletedCount': plan.toDeleteIds.length,
            if (vehicle != null) 'vehicleId': vehicle.patente,
            if (vehicle != null) 'vehicleDocId': vehicle.id,
          },
        ),
      );
    }

    await batch.commit();
    await _queueHistoricalRecalcIfNeeded(cleanEmpresa, trip.startDate);
    AdminCacheSyncBus.notify(
      idEmpresa: cleanEmpresa,
      topics: const {AdminCacheTopic.gastos},
      affectedDates: affectedDates,
    );
    return plan;
  }

  Future<void> deleteExpense(String expenseId) async {
    String empId = '';
    DateTime? expDate;
    try {
      final snap = await _db.collection('gastos').doc(expenseId).get();
      final docData = snap.data();
      if (docData != null) {
        empId = docData['idEmpresa']?.toString() ?? '';
        if (docData['date'] != null) {
          expDate = TmsBackbone.parseDate(docData['date']);
        }
      }
    } catch (_) {}
    await _db.collection('gastos').doc(expenseId).delete();
    if (expDate != null) {
      await _queueHistoricalRecalcIfNeeded(empId, expDate);
    }
    AdminCacheSyncBus.notify(
      idEmpresa: empId.isNotEmpty ? empId : '*',
      topics: const {AdminCacheTopic.gastos},
      affectedDates: [?expDate],
    );
  }

  /// Prepara (solo lectura dentro de una transacción) el próximo folio correlativo atómico
  /// `VE-AAAA-NNNN` en `contadores/vales_efectivo_${idEmpresa}_${year}` (Fase 2 · Bloque 2B · 2.4).
  Future<({
    DocumentReference<Map<String, dynamic>> ref,
    bool exists,
    int year,
    int nextSeq,
    String folio,
  })> _readCashVoucherCounterInTx(
    Transaction tx, {
    required String idEmpresa,
    required DateTime payDate,
  }) async {
    final year = payDate.year;
    final ref = _db.collection('contadores').doc('vales_efectivo_${idEmpresa}_$year');
    final snap = await tx.get(ref);
    final currentSeq = (snap.data()?['seq'] as num?)?.toInt() ?? 0;
    final nextSeq = currentSeq + 1;
    final folio = PaymentRecord.formatCashVoucherFolio(year, nextSeq);
    return (
      ref: ref,
      exists: snap.exists,
      year: year,
      nextSeq: nextSeq,
      folio: folio,
    );
  }

  void _writeCashVoucherCounterInTx(
    Transaction tx, {
    required DocumentReference<Map<String, dynamic>> ref,
    required bool exists,
    required String idEmpresa,
    required int year,
    required int nextSeq,
  }) {
    final payload = <String, dynamic>{
      'idEmpresa': idEmpresa,
      'tipo': 'vales_efectivo',
      'anio': year,
      'seq': nextSeq,
      'updatedAt': FieldValue.serverTimestamp(),
    };
    if (exists) {
      tx.update(ref, payload);
    } else {
      tx.set(ref, payload);
    }
  }

  PaymentRecord _enrichCashVoucherPayment({
    required PaymentRecord base,
    required String folio,
    required String idEmpresa,
    required String receptorUid,
    required double monto,
    required DateTime payDate,
  }) {
    final hash = PaymentRecord.computeVerificationHash(
      folioEfectivo: folio,
      idEmpresa: idEmpresa,
      receptorUid: receptorUid,
      monto: monto,
      fechaPago: payDate,
    );
    return base.copyWith(
      estadoPago: PaymentRecord.estadoPagado,
      folioEfectivo: folio,
      estadoConformidad: PaymentRecord.conformidadEntregadoPorConfirmar,
      hashVerificacion: hash,
    );
  }

  /// Registra el pago estructurado de un gasto existente (Bloque 2A / 2B), preservando intactos
  /// `vehicleId`, `vehicleDocId` y todos los campos tributarios/de combustible.
  /// Si el medio de pago es `EFECTIVO`, emite atómicamente folio `VE-AAAA-NNNN` y `hashVerificacion`.
  Future<PaymentRecord> markExpensePaid(
    ExpenseModel expense, {
    required PaymentRecord payment,
    String? adminUid,
    String? adminNombre,
  }) async {
    final cleanEmpresa = expense.idEmpresa.trim();
    if (cleanEmpresa.isEmpty) {
      throw ArgumentError('idEmpresa es obligatorio para registrar pago de gasto.');
    }
    if (expense.amount <= 0 || !expense.amount.isFinite) {
      throw ArgumentError('El monto del gasto debe ser mayor a \$0.');
    }
    await _assertSubscriptionWritable(cleanEmpresa);

    final now = DateTime.now();
    var paidPayment = payment.copyWith(
      estadoPago: PaymentRecord.estadoPagado,
      pagadoPor: payment.pagadoPor ?? adminUid,
      pagadoAt: payment.pagadoAt ?? now,
    );

    final docRef = _db.collection('gastos').doc(expense.id);
    final auditId = const Uuid().v4();

    if (paidPayment.isCashPayment) {
      final payDate = paidPayment.fechaPago ?? now;
      paidPayment = await _db.runTransaction<PaymentRecord>((tx) async {
        final counter = await _readCashVoucherCounterInTx(
          tx,
          idEmpresa: cleanEmpresa,
          payDate: payDate,
        );
        final enriched = _enrichCashVoucherPayment(
          base: paidPayment,
          folio: counter.folio,
          idEmpresa: cleanEmpresa,
          receptorUid: expense.idChofer.isNotEmpty ? expense.idChofer : expense.id,
          monto: expense.amount,
          payDate: payDate,
        );

        final updates = <String, dynamic>{
          'status': 'Pagado',
          ...enriched.toFlatMap(useFirestoreTimestamps: true),
          'updatedAt': FieldValue.serverTimestamp(),
        };
        if (expense.vehicleId != null && expense.vehicleId!.trim().isNotEmpty) {
          updates['vehicleId'] = expense.vehicleId!.trim();
        }
        if (expense.vehicleDocId != null && expense.vehicleDocId!.trim().isNotEmpty) {
          updates['vehicleDocId'] = expense.vehicleDocId!.trim();
        }

        _writeCashVoucherCounterInTx(
          tx,
          ref: counter.ref,
          exists: counter.exists,
          idEmpresa: cleanEmpresa,
          year: counter.year,
          nextSeq: counter.nextSeq,
        );
        tx.update(docRef, updates);
        tx.set(
          _db.collection('auditoria').doc(auditId),
          _buildAuditPayload(
            id: auditId,
            idEmpresa: cleanEmpresa,
            adminUid: adminUid ?? enriched.pagadoPor ?? 'admin',
            adminNombre: adminNombre,
            accion: 'PAGO_GASTO_2A',
            coleccion: 'gastos',
            documentoId: expense.id,
            detalles: {
              'type': expense.type,
              'amount': expense.amount,
              'metodoPago': enriched.metodoPago,
              'folioEfectivo': enriched.folioEfectivo,
              'estadoConformidad': enriched.estadoConformidad,
            },
          ),
        );
        return enriched;
      });
    } else {
      final batch = _db.batch();
      final updates = <String, dynamic>{
        'status': 'Pagado',
        ...paidPayment.toFlatMap(useFirestoreTimestamps: true),
        'updatedAt': FieldValue.serverTimestamp(),
      };
      if (expense.vehicleId != null && expense.vehicleId!.trim().isNotEmpty) {
        updates['vehicleId'] = expense.vehicleId!.trim();
      }
      if (expense.vehicleDocId != null && expense.vehicleDocId!.trim().isNotEmpty) {
        updates['vehicleDocId'] = expense.vehicleDocId!.trim();
      }

      batch.update(docRef, updates);
      batch.set(
        _db.collection('auditoria').doc(auditId),
        _buildAuditPayload(
          id: auditId,
          idEmpresa: cleanEmpresa,
          adminUid: adminUid ?? paidPayment.pagadoPor ?? 'admin',
          adminNombre: adminNombre,
          accion: 'PAGO_GASTO_2A',
          coleccion: 'gastos',
          documentoId: expense.id,
          detalles: {
            'type': expense.type,
            'amount': expense.amount,
            'metodoPago': paidPayment.metodoPago,
            'bancoOrigen': paidPayment.bancoOrigen,
            'numeroOperacion': paidPayment.numeroOperacion,
          },
        ),
      );
      await batch.commit();
    }

    await _queueHistoricalRecalcIfNeeded(cleanEmpresa, expense.date);
    AdminCacheSyncBus.notify(
      idEmpresa: cleanEmpresa,
      topics: const {AdminCacheTopic.gastos},
      affectedDates: [expense.date],
    );
    return paidPayment;
  }

  /// Registra el pago mensual de remuneración de un conductor (incluyendo perfiles duales `ADMIN · CONDUCTOR`)
  /// como egreso `'Sueldo'` (`SIN_DOC`, exento IVA) en `gastos` con bloque de pago `2A`/`2B` (0 colecciones/índices nuevos).
  /// Si el medio de pago es `EFECTIVO`, emite atómicamente folio `VE-AAAA-NNNN`.
  Future<ExpenseModel> recordPayrollPayment({
    required String idEmpresa,
    required UserModel driver,
    required DateTime periodMonth,
    required double amount,
    required PaymentRecord payment,
    required String adminUid,
    String? adminNombre,
  }) async {
    final cleanEmpresa = idEmpresa.trim();
    if (cleanEmpresa.isEmpty) {
      throw ArgumentError('idEmpresa es obligatorio para registrar pago de remuneración.');
    }
    if (!driver.isDriverRosterMember) {
      throw StateError('El usuario seleccionado no pertenece al padrón operativo de conductores.');
    }
    if (!amount.isFinite || amount <= 0) {
      throw ArgumentError('El monto de remuneración debe ser mayor a \$0.');
    }
    await _assertSubscriptionWritable(cleanEmpresa);

    final now = DateTime.now();
    var paidPayment = payment.copyWith(
      estadoPago: PaymentRecord.estadoPagado,
      pagadoPor: payment.pagadoPor ?? adminUid,
      pagadoAt: payment.pagadoAt ?? now,
    );
    final monthKey =
        '${periodMonth.year}-${periodMonth.month.toString().padLeft(2, '0')}';
    final docId = 'REM-${cleanEmpresa}_${monthKey}_${driver.uid}';
    final payDate = paidPayment.fechaPago ?? DateTime(periodMonth.year, periodMonth.month, 28);
    final expenseDate = (payDate.year == periodMonth.year && payDate.month == periodMonth.month)
        ? payDate
        : DateTime(periodMonth.year, periodMonth.month, 28);
    final roundedAmount = amount.round().toDouble();
    final auditId = const Uuid().v4();

    late ExpenseModel expense;
    if (paidPayment.isCashPayment) {
      expense = await _db.runTransaction<ExpenseModel>((tx) async {
        final counter = await _readCashVoucherCounterInTx(
          tx,
          idEmpresa: cleanEmpresa,
          payDate: payDate,
        );
        final enriched = _enrichCashVoucherPayment(
          base: paidPayment,
          folio: counter.folio,
          idEmpresa: cleanEmpresa,
          receptorUid: driver.uid,
          monto: roundedAmount,
          payDate: payDate,
        );
        final built = ExpenseModel(
          id: docId,
          idEmpresa: cleanEmpresa,
          idChofer: driver.uid,
          idJornada: '',
          amount: roundedAmount,
          type: 'Sueldo',
          date: expenseDate,
          description: 'Remuneración $monthKey · ${driver.nombre}',
          status: 'Pagado',
          isExento: true,
          tipoDocumento: ExpenseModel.docSinDoc,
          creadoDesdeWeb: true,
          creadoPorAdminUid: adminUid,
          payment: enriched,
        );
        final payload = built.toMap();
        payload['updatedAt'] = FieldValue.serverTimestamp();
        payload.addAll(enriched.toFlatMap(useFirestoreTimestamps: true));

        _writeCashVoucherCounterInTx(
          tx,
          ref: counter.ref,
          exists: counter.exists,
          idEmpresa: cleanEmpresa,
          year: counter.year,
          nextSeq: counter.nextSeq,
        );
        tx.set(_db.collection('gastos').doc(docId), payload);
        tx.set(
          _db.collection('auditoria').doc(auditId),
          _buildAuditPayload(
            id: auditId,
            idEmpresa: cleanEmpresa,
            adminUid: adminUid,
            adminNombre: adminNombre,
            accion: 'PAGO_REMUNERACION_2A',
            coleccion: 'gastos',
            documentoId: docId,
            detalles: {
              'idChofer': driver.uid,
              'driverNombre': driver.nombre,
              'periodo': monthKey,
              'amount': built.amount,
              'metodoPago': enriched.metodoPago,
              'folioEfectivo': enriched.folioEfectivo,
              'estadoConformidad': enriched.estadoConformidad,
            },
          ),
        );
        return built;
      });
    } else {
      expense = ExpenseModel(
        id: docId,
        idEmpresa: cleanEmpresa,
        idChofer: driver.uid,
        idJornada: '',
        amount: roundedAmount,
        type: 'Sueldo',
        date: expenseDate,
        description: 'Remuneración $monthKey · ${driver.nombre}',
        status: 'Pagado',
        isExento: true,
        tipoDocumento: ExpenseModel.docSinDoc,
        creadoDesdeWeb: true,
        creadoPorAdminUid: adminUid,
        payment: paidPayment,
      );

      final payload = expense.toMap();
      payload['updatedAt'] = FieldValue.serverTimestamp();
      payload.addAll(paidPayment.toFlatMap(useFirestoreTimestamps: true));

      final batch = _db.batch();
      batch.set(_db.collection('gastos').doc(docId), payload);
      batch.set(
        _db.collection('auditoria').doc(auditId),
        _buildAuditPayload(
          id: auditId,
          idEmpresa: cleanEmpresa,
          adminUid: adminUid,
          adminNombre: adminNombre,
          accion: 'PAGO_REMUNERACION_2A',
          coleccion: 'gastos',
          documentoId: docId,
          detalles: {
            'idChofer': driver.uid,
            'driverNombre': driver.nombre,
            'periodo': monthKey,
            'amount': expense.amount,
            'metodoPago': paidPayment.metodoPago,
            'bancoOrigen': paidPayment.bancoOrigen,
            'numeroOperacion': paidPayment.numeroOperacion,
          },
        ),
      );
      await batch.commit();
    }

    await _queueHistoricalRecalcIfNeeded(cleanEmpresa, expenseDate);
    AdminCacheSyncBus.notify(
      idEmpresa: cleanEmpresa,
      topics: const {AdminCacheTopic.gastos},
      affectedDates: [expenseDate],
    );
    return expense;
  }

  // ─── GASTOS FIJOS RECURRENTES ───────────────────────────────────────────────

  /// Aplica los gastos fijos recurrentes al mes indicado de forma **atómica e idempotente**
  /// mediante `runTransaction` + ID de documento determinístico `rec_${idEmpresa}_${yearMonth}_${recurringId}` (`CNT-008`).
  /// Respeta `gasto.isExento` e inyecta `tipoDocumento` explícito (`CNT-003`).
  Future<int> applyRecurringExpenses({
    required String idEmpresa,
    required String adminUid,
    required DateTime month,
    required List<RecurringExpenseModel> gastosRecurrentes,
  }) async {
    if (idEmpresa.trim().isEmpty) return 0;
    final activeExpenses = gastosRecurrentes.where((g) => g.activo).toList();
    if (activeExpenses.isEmpty) return 0;

    final monthKey = "${month.year}-${month.month.toString().padLeft(2, '0')}";
    // Fecha: primer día del mes (`CNT-008`)
    final expenseDate = DateTime(month.year, month.month, 1);
    final configRef = _db.collection('configuraciones_empresa').doc(idEmpresa);

    final createdCount = await _db.runTransaction<int>((tx) async {
      // TODAS las lecturas (tx.get) antes de cualquier escritura
      final configSnap = await tx.get(configRef);
      final appliedMonths = ((configSnap.data()?['mesesGastosFijosAplicados'] as List?) ?? const [])
          .map((m) => m.toString())
          .toSet();

      final docRefs = <String, DocumentReference<Map<String, dynamic>>>{};
      final existingSnaps = <String, DocumentSnapshot<Map<String, dynamic>>>{};
      for (final gasto in activeExpenses) {
        final docId = recurringExpenseDocId(idEmpresa, monthKey, gasto.id);
        final ref = _db.collection('gastos').doc(docId);
        docRefs[gasto.id] = ref;
        existingSnaps[gasto.id] = await tx.get(ref);
      }

      if (appliedMonths.contains(monthKey) &&
          activeExpenses.every((g) => existingSnaps[g.id]?.exists ?? false)) {
        return 0;
      }

      // ESCRITURAS
      int count = 0;
      for (final gasto in activeExpenses) {
        final existing = existingSnaps[gasto.id];
        if (existing != null && existing.exists) continue;

        final tipoLower = gasto.tipo.trim().toLowerCase();
        final bool effectiveIsExento =
            tipoLower == 'peaje' || ExpenseModel.isSueldoCategory(gasto.tipo)
                ? true
                : gasto.isExento;
        final String effectiveTipoDoc = tipoLower == 'peaje'
            ? ExpenseModel.docComprobantePeaje
            : (effectiveIsExento
                ? ExpenseModel.docFacturaExenta
                : ExpenseModel.docFacturaAfecta);

        final docRef = docRefs[gasto.id]!;
        final expense = ExpenseModel(
          id: docRef.id,
          idEmpresa: idEmpresa,
          idChofer: adminUid,
          idJornada: 'GASTO_FIJO',
          amount: gasto.monto,
          type: gasto.tipo,
          date: expenseDate,
          description: '[Gasto Fijo] ${gasto.nombre}',
          status: 'Pagado',
          vehicleId: gasto.vehicleId,
          isExento: effectiveIsExento,
          tipoDocumento: effectiveTipoDoc,
        );
        tx.set(docRef, expense.toMap());
        count++;
      }

      if (!appliedMonths.contains(monthKey)) {
        if (configSnap.exists) {
          tx.update(configRef, {
            'mesesGastosFijosAplicados': FieldValue.arrayUnion([monthKey]),
          });
        } else {
          tx.set(
            configRef,
            {
              'mesesGastosFijosAplicados': [monthKey],
            },
            SetOptions(merge: true),
          );
        }
      }

      return count;
    });

    if (createdCount > 0) {
      await _queueHistoricalRecalcIfNeeded(idEmpresa, expenseDate);
      AdminCacheSyncBus.notify(
        idEmpresa: idEmpresa,
        topics: const {AdminCacheTopic.gastos, AdminCacheTopic.config},
        affectedDates: [expenseDate],
      );
    }
    return createdCount;
  }

  // ─── VIÁTICOS (Admin panel) ─────────────────────────────────────────────────

  /// Rendiciones de la empresa ordenadas por fecha con límite defensivo (`PRF-012`).
  /// Usa el índice compuesto `viaticos (idEmpresa ASC, creadoEn DESC)`.
  Stream<List<ViaticoModel>> watchAllViaticos(String idEmpresa, {int limit = 200}) {
    return _db
        .collection('viaticos')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .orderBy('creadoEn', descending: true)
        .limit(limit)
        .snapshots()
        .map((s) => s.docs.map((d) => ViaticoModel.fromMap(d.data(), d.id)).toList());
  }

  /// Escucha únicamente el conteo de viáticos pendientes (máx. [limit]) para el badge lateral
  /// sin suscribirse a todo el historial de rendiciones (`PRF-012`).
  /// Consulta de solo igualdad: no requiere índice compuesto en Firestore.
  Stream<int> watchPendingViaticosCount(String idEmpresa, {int limit = 100}) {
    return _db
        .collection('viaticos')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .where('estado', isEqualTo: 'pendiente')
        .limit(limit)
        .snapshots()
        .map((s) => s.docs.length);
  }

  /// Marca una rendición como pagada congelando de forma inmutable `montoTotal`, `fechaPago`,
  /// `diasPagados`, `tripIds` y opcionalmente el bloque transversal de pago `2A`/`2B` (`CNT-015`, `SEC-033`, `2A`, `2B`).
  /// Si `payment.isCashPayment == true`, emite correlativo atómico `VE-AAAA-NNNN` + `ENTREGADO_POR_CONFIRMAR`
  /// + `hashVerificacion` y registra auditoría `EMISION_VALE_EFECTIVO`.
  /// Si la rendición ya estaba pagada, conserva su snapshot congelado sin sobrescribirlo.
  Future<PaymentRecord?> markViaticoPaid(
    String viaticoId,
    double montoTotal, {
    int? diasPagados,
    List<String>? tripIds,
    PaymentRecord? payment,
    String? adminNombre,
  }) async {
    if (montoTotal <= 0 || !montoTotal.isFinite) {
      throw ArgumentError('El monto del viático a pagar debe ser mayor a \$0.');
    }
    final docRef = _db.collection('viaticos').doc(viaticoId);
    final roundedTotal = montoTotal.round().toDouble();

    if (payment != null && payment.isCashPayment) {
      final now = DateTime.now();
      final payDate = payment.fechaPago ?? now;
      final paidBase = payment.copyWith(
        estadoPago: PaymentRecord.estadoPagado,
        fechaPago: payDate,
        pagadoAt: payment.pagadoAt ?? now,
      );
      String notifiedEmpresa = '*';
      final resultPayment = await _db.runTransaction<PaymentRecord?>((tx) async {
        // TODAS las lecturas ANTES de cualquier escritura
        final existing = await tx.get(docRef);
        if (!existing.exists || existing.data() == null) {
          throw StateError('La rendición de viático $viaticoId no existe.');
        }
        final data = existing.data()!;
        if (data['estado'] == 'pagado') {
          return PaymentRecord.fromFlatMapOrNull(data);
        }
        final empId = (data['idEmpresa'] ?? '').toString().trim();
        final idChofer = (data['idChofer'] ?? '').toString().trim();
        if (empId.isEmpty) {
          throw StateError('El viático $viaticoId no tiene idEmpresa válido.');
        }
        notifiedEmpresa = empId;

        final counter = await _readCashVoucherCounterInTx(
          tx,
          idEmpresa: empId,
          payDate: payDate,
        );
        final enriched = _enrichCashVoucherPayment(
          base: paidBase,
          folio: counter.folio,
          idEmpresa: empId,
          receptorUid: idChofer,
          monto: roundedTotal,
          payDate: payDate,
        );

        final Map<String, dynamic> updates = {
          'estado': 'pagado',
          'montoTotal': roundedTotal,
          'fechaPago': Timestamp.fromDate(payDate),
        };
        if (diasPagados != null && diasPagados >= 0) {
          updates['diasPagados'] = diasPagados;
        }
        if (tripIds != null) {
          updates['tripIds'] = tripIds.toSet().toList();
        }
        updates.addAll(
          enriched.toFlatMap(useFirestoreTimestamps: true, includeFechaPago: false),
        );

        final auditId = const Uuid().v4();
        _writeCashVoucherCounterInTx(
          tx,
          ref: counter.ref,
          exists: counter.exists,
          idEmpresa: empId,
          year: counter.year,
          nextSeq: counter.nextSeq,
        );
        tx.update(docRef, updates);
        tx.set(
          _db.collection('auditoria').doc(auditId),
          _buildAuditPayload(
            id: auditId,
            idEmpresa: empId,
            adminUid: enriched.pagadoPor ?? 'admin',
            adminNombre: adminNombre,
            accion: 'EMISION_VALE_EFECTIVO',
            coleccion: 'viaticos',
            documentoId: viaticoId,
            detalles: {
              'idChofer': idChofer,
              'montoTotal': roundedTotal,
              'folioEfectivo': enriched.folioEfectivo,
              'estadoConformidad': enriched.estadoConformidad,
              'hashVerificacion': enriched.hashVerificacion,
            },
          ),
        );
        return enriched;
      });
      AdminCacheSyncBus.notify(
        idEmpresa: notifiedEmpresa,
        topics: const {AdminCacheTopic.viaticos},
      );
      return resultPayment;
    }

    final existing = await docRef.get();
    if (existing.exists && existing.data()?['estado'] == 'pagado') {
      // Comprobante ya pagado e inmutable: no alterar el monto congelado
      return existing.data() != null
          ? PaymentRecord.fromFlatMapOrNull(existing.data()!)
          : null;
    }
    final empId = (existing.data()?['idEmpresa'] ?? '').toString().trim();
    final Map<String, dynamic> updates = {
      'estado': 'pagado',
      'montoTotal': roundedTotal,
      'fechaPago': payment?.fechaPago != null
          ? Timestamp.fromDate(payment!.fechaPago!)
          : FieldValue.serverTimestamp(),
    };
    if (diasPagados != null && diasPagados >= 0) {
      updates['diasPagados'] = diasPagados;
    }
    if (tripIds != null) {
      updates['tripIds'] = tripIds.toSet().toList();
    }
    PaymentRecord? paid;
    if (payment != null) {
      paid = payment.copyWith(
        estadoPago: PaymentRecord.estadoPagado,
        pagadoAt: payment.pagadoAt ?? DateTime.now(),
      );
      updates.addAll(
        paid.toFlatMap(useFirestoreTimestamps: true, includeFechaPago: false),
      );
    }
    await docRef.update(updates);
    AdminCacheSyncBus.notify(
      idEmpresa: empId.isNotEmpty ? empId : '*',
      topics: const {AdminCacheTopic.viaticos},
    );
    return paid;
  }

  /// Contingencia física (Bloque 2B · 2.4): permite a `ADMIN`/`SUPER_ADMIN` cerrar un pago en efectivo
  /// (`ENTREGADO_POR_CONFIRMAR -> CONFIRMADO_FISICO`) exigiendo `motivoContingencia` (`>= 5` chars)
  /// y dejando trazabilidad inmutable en `auditoria`.
  Future<void> confirmCashViaticoPhysicalContingency({
    required String viaticoId,
    required String idEmpresa,
    required String motivoContingencia,
    required UserModel actor,
  }) async {
    final cleanId = viaticoId.trim();
    final cleanEmpresa = idEmpresa.trim();
    final cleanMotivo = motivoContingencia.trim();
    if (cleanId.isEmpty || cleanEmpresa.isEmpty) {
      throw ArgumentError('viaticoId e idEmpresa son obligatorios.');
    }
    if (!actor.isAdminRole || !actor.isActiveAccount) {
      throw StateError('Operación restringida a administradores activos.');
    }
    if (!actor.isSuperAdmin && actor.idEmpresa.trim() != cleanEmpresa) {
      throw StateError('Acceso denegado: aislamiento multi-tenant.');
    }
    if (cleanMotivo.length < 5) {
      throw ArgumentError('Debe ingresar un motivo obligatorio (mín. 5 caracteres) para la contingencia física.');
    }
    if (!actor.isSuperAdmin) {
      await _assertSubscriptionWritable(cleanEmpresa);
    }

    final viaticoRef = _db.collection('viaticos').doc(cleanId);
    final auditId = const Uuid().v4();

    await _db.runTransaction<void>((tx) async {
      final snap = await tx.get(viaticoRef);
      if (!snap.exists || snap.data() == null) {
        throw StateError('El comprobante de viático $cleanId no existe.');
      }
      final data = snap.data()!;
      if ((data['idEmpresa'] ?? '').toString().trim() != cleanEmpresa) {
        throw StateError('Acceso denegado: el viático pertenece a otra empresa.');
      }
      if (data['estado'] != 'pagado' || data['metodoPago'] != PaymentRecord.metodoEfectivo) {
        throw StateError('Solo se puede confirmar por contingencia física un viático pagado en EFECTIVO.');
      }
      if (data['estadoConformidad'] != PaymentRecord.conformidadEntregadoPorConfirmar) {
        throw StateError('Este vale de efectivo ya fue confirmado anteriormente.');
      }

      tx.update(viaticoRef, {
        'estadoConformidad': PaymentRecord.conformidadConfirmadoFisico,
        'confirmadoPor': actor.uid,
        'confirmadoAt': FieldValue.serverTimestamp(),
        'motivoContingencia': cleanMotivo,
      });
      tx.set(
        _db.collection('auditoria').doc(auditId),
        _buildAuditPayload(
          id: auditId,
          idEmpresa: cleanEmpresa,
          adminUid: actor.uid,
          adminNombre: actor.nombre,
          accion: 'CONFIRMACION_FISICA_VALE_EFECTIVO',
          coleccion: 'viaticos',
          documentoId: cleanId,
          detalles: {
            'idChofer': data['idChofer'],
            'folioEfectivo': data['folioEfectivo'],
            'montoTotal': data['montoTotal'],
            'motivoContingencia': cleanMotivo,
          },
        ),
      );
    });

    AdminCacheSyncBus.notify(
      idEmpresa: cleanEmpresa,
      topics: const {AdminCacheTopic.viaticos},
    );
  }

  /// Consolida de forma determinista e idempotente el último ciclo cerrado de un conductor en modalidad
  /// automática (`SEMANAL` / `QUINCENAL` / `MENSUAL`, `0` Cloud Functions, salta `\$0` — Bloque 2B · 2.3).
  Future<ViaticoModel?> consolidateAutoViaticoForDriverIfDue({
    required UserModel driver,
    required CompanyConfigModel config,
    required List<ViaticoModel> existingDriverViaticos,
    DateTime? now,
  }) async {
    final refNow = now ?? DateTime.now();
    if (!driver.isOperationalDriver) return null;
    final effectiveMod = driver.effectiveModalidadViatico(now: refNow);
    if (effectiveMod == UserModel.modalidadViaticoManual) return null;

    final closedCycle = ViaticoAutomationService.resolveLastClosedCycle(effectiveMod, refNow);
    if (closedCycle == null) return null;

    final docId = ViaticoAutomationService.buildAutoViaticoDocId(
      idEmpresa: driver.idEmpresa,
      idChofer: driver.uid,
      start: closedCycle.start,
      end: closedCycle.end,
    );
    // Pre-chequeo en memoria para 0 lecturas Firestore si el ciclo ya está consolidado o cubierto
    for (final existing in existingDriverViaticos) {
      if (existing.id == docId) return null;
      final sB = DateTime(existing.fechaInicio.year, existing.fechaInicio.month, existing.fechaInicio.day);
      final eB = DateTime(existing.fechaFin.year, existing.fechaFin.month, existing.fechaFin.day);
      if (!closedCycle.start.isAfter(eB) && !closedCycle.end.isBefore(sB)) {
        return null;
      }
    }

    final cycleTrips = await getTripsForViatico(
      driver.idEmpresa,
      driver.uid,
      closedCycle.start,
      closedCycle.end,
    );
    final candidate = ViaticoAutomationService.buildClosedCycleCandidate(
      driver: driver,
      config: config,
      cycleTrips: cycleTrips,
      existingDriverViaticos: existingDriverViaticos,
      now: refNow,
    );
    if (candidate == null) return null;

    final viaticoRef = _db.collection('viaticos').doc(candidate.id);
    final created = await _db.runTransaction<bool>((tx) async {
      final snap = await tx.get(viaticoRef);
      if (snap.exists) return false;
      tx.set(viaticoRef, candidate.toMap());
      return true;
    });
    if (!created) return null;

    AdminCacheSyncBus.notify(
      idEmpresa: driver.idEmpresa,
      topics: const {AdminCacheTopic.viaticos},
    );
    return candidate;
  }

  /// Actualiza la modalidad de viáticos (`MANUAL | SEMANAL | QUINCENAL | MENSUAL`) de un conductor
  /// o perfil dual (`ADMIN · CONDUCTOR`), con programación opcional desde el próximo ciclo y
  /// auditoría inmutable `CAMBIO_MODALIDAD_VIATICO` (Bloque 2B · 2.3).
  Future<UserModel> updateDriverViaticoModality({
    required String idEmpresa,
    required String targetUid,
    required String nuevaModalidad,
    required UserModel actor,
    bool programarDesdeSiguienteCiclo = true,
    DateTime? now,
  }) async {
    final cleanEmpresa = idEmpresa.trim();
    final cleanTargetUid = targetUid.trim();
    final normMod = UserModel.normalizeOptionalModalidadViatico(nuevaModalidad);
    if (cleanEmpresa.isEmpty || cleanTargetUid.isEmpty) {
      throw ArgumentError('idEmpresa y targetUid son obligatorios.');
    }
    if (normMod == null) {
      throw ArgumentError('Modalidad de viático inválida: $nuevaModalidad.');
    }
    if (!actor.isAdminRole || !actor.isActiveAccount) {
      throw StateError('Operación restringida a administradores activos.');
    }
    if (!actor.isSuperAdmin && actor.idEmpresa.trim() != cleanEmpresa) {
      throw StateError('Acceso denegado: aislamiento multi-tenant.');
    }
    if (!actor.isSuperAdmin) {
      await _assertSubscriptionWritable(cleanEmpresa);
    }

    final userRef = _db.collection('usuarios').doc(cleanTargetUid);
    final userSnap = await userRef.get();
    if (!userSnap.exists || userSnap.data() == null) {
      throw StateError('El usuario $cleanTargetUid no existe.');
    }
    final target = UserModel.fromMap(userSnap.data()!, userSnap.id);
    if (target.idEmpresa.trim() != cleanEmpresa) {
      throw StateError('Acceso denegado: el conductor pertenece a otra empresa.');
    }
    if (!target.isDriverRosterMember) {
      throw StateError('Solo se puede configurar modalidad de viáticos en conductores operativos.');
    }
    if (target.isSuperAdmin && !actor.isSuperAdmin) {
      throw StateError('Un ADMIN no puede modificar la modalidad de viáticos de un SUPER_ADMIN.');
    }

    final refNow = now ?? DateTime.now();
    final currentEffective = target.effectiveModalidadViatico(now: refNow);
    final Map<String, dynamic> updates;
    late UserModel updatedModel;

    if (programarDesdeSiguienteCiclo && currentEffective != normMod) {
      final vigenteDesde = ViaticoAutomationService.resolveNextCycleStart(
        currentModalidad: currentEffective,
        targetModalidad: normMod,
        now: refNow,
      );
      updates = {
        'modalidadViatico': currentEffective,
        'modalidadViaticoPendiente': normMod,
        'modalidadVigenteDesde': Timestamp.fromDate(vigenteDesde),
      };
      updatedModel = target.copyWith(
        modalidadViatico: currentEffective,
        modalidadViaticoPendiente: normMod,
        modalidadVigenteDesde: vigenteDesde,
      );
    } else {
      updates = {
        'modalidadViatico': normMod,
        'modalidadViaticoPendiente': null,
        'modalidadVigenteDesde': null,
      };
      updatedModel = target.copyWith(
        modalidadViatico: normMod,
        clearModalidadViaticoPendiente: true,
        clearModalidadVigenteDesde: true,
      );
    }

    final auditId = const Uuid().v4();
    final batch = _db.batch();
    batch.update(userRef, updates);
    batch.set(
      _db.collection('auditoria').doc(auditId),
      _buildAuditPayload(
        id: auditId,
        idEmpresa: cleanEmpresa,
        adminUid: actor.uid,
        adminNombre: actor.nombre,
        accion: 'CAMBIO_MODALIDAD_VIATICO',
        coleccion: 'usuarios',
        documentoId: cleanTargetUid,
        detalles: {
          'targetNombre': target.nombre,
          'modalidadAnterior': currentEffective,
          'modalidadNueva': normMod,
          'programada': programarDesdeSiguienteCiclo && currentEffective != normMod,
          if (updatedModel.modalidadVigenteDesde != null)
            'modalidadVigenteDesde': ChileanHolidays.dateKey(updatedModel.modalidadVigenteDesde!),
        },
      ),
    );
    await batch.commit();

    AdminCacheSyncBus.notify(
      idEmpresa: cleanEmpresa,
      topics: const {AdminCacheTopic.choferes},
    );
    return updatedModel;
  }

  /// Elimina una rendición de viáticos pendiente de Firestore (Modo Admin).
  Future<void> deleteViatico(String viaticoId) async {
    await _db.collection('viaticos').doc(viaticoId).delete();
    AdminCacheSyncBus.notify(
      idEmpresa: '*',
      topics: const {AdminCacheTopic.viaticos},
    );
  }

  /// Obtiene los viajes operativos realizados de un chofer en el rango calendario EXACTO
  /// `[start 00:00:00.000, end 23:59:59.999]` (sin desfase `±1 día` e inmune a DST — `CNT-015`, `CNT-018`).
  /// Incluye viajes en los que participó como relevo (`participantesUids`), deduplicados por `trip.id`,
  /// reutilizando únicamente los índices desplegados:
  /// - `viajes (idEmpresa ASC, idChofer ASC, startDate DESC)`
  /// - `viajes (idEmpresa ASC, participantesUids CONTAINS, startDate DESC)`
  Future<List<TripModel>> getTripsForViatico(
    String idEmpresa,
    String idChofer,
    DateTime start,
    DateTime end,
  ) async {
    final cleanEmpresa = idEmpresa.trim();
    final cleanChofer = idChofer.trim();
    if (cleanEmpresa.isEmpty || cleanChofer.isEmpty) {
      return const [];
    }
    final startDay = DateTime(start.year, start.month, start.day);
    final endDay = DateTime(end.year, end.month, end.day);
    if (endDay.isBefore(startDay)) {
      return const [];
    }
    final rangeStart = DateTime(startDay.year, startDay.month, startDay.day, 0, 0, 0, 0);
    final rangeEndExclusive = DateTime(endDay.year, endDay.month, endDay.day + 1, 0, 0, 0, 0);
    final startIso = rangeStart.toIso8601String();
    final endIso = rangeEndExclusive.toIso8601String();

    final results = await Future.wait([
      _db
          .collection('viajes')
          .where('idEmpresa', isEqualTo: cleanEmpresa)
          .where('idChofer', isEqualTo: cleanChofer)
          .where('startDate', isGreaterThanOrEqualTo: startIso)
          .where('startDate', isLessThan: endIso)
          .orderBy('startDate', descending: true)
          .get(),
      _db
          .collection('viajes')
          .where('idEmpresa', isEqualTo: cleanEmpresa)
          .where('participantesUids', arrayContains: cleanChofer)
          .where('startDate', isGreaterThanOrEqualTo: startIso)
          .where('startDate', isLessThan: endIso)
          .orderBy('startDate', descending: true)
          .get(),
    ]);

    final byId = <String, TripModel>{};
    for (final snapshot in results) {
      for (final doc in snapshot.docs) {
        byId[doc.id] = TripModel.fromMap(doc.data(), doc.id);
      }
    }

    final matched = byId.values.where((t) {
      return t.isRealizadoOperativo &&
          !t.startDate.isBefore(rangeStart) &&
          t.startDate.isBefore(rangeEndExclusive);
    }).toList()
      ..sort((a, b) => b.startDate.compareTo(a.startDate));
    return matched;
  }

  /// Verifica si el rango calendario `[startDate, endDate]` (iteración `DateTime(y, m, d + 1)`, inmune a DST)
  /// o alguno de los [candidateTripIds] se traslapa con un comprobante `'pagado'` o `'pendiente'` existente
  /// del mismo conductor (`CNT-015`, `CNT-018`, `ARQ-008`).
  static ViaticoModel? findOverlappingViatico({
    required DateTime startDate,
    required DateTime endDate,
    required List<ViaticoModel> existingDriverViaticos,
    Iterable<String> candidateTripIds = const [],
  }) {
    final candidateDays = ChileanHolidays.getCalendarDaysInclusive(startDate, endDate)
        .map(ChileanHolidays.dateKey)
        .toSet();
    if (candidateDays.isEmpty) return null;
    final candTrips = candidateTripIds
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet();

    for (final existing in existingDriverViaticos) {
      if (!existing.isPagado && !existing.isPendiente) continue;
      final existingDays = ChileanHolidays.getCalendarDaysInclusive(
        existing.fechaInicio,
        existing.fechaFin,
      ).map(ChileanHolidays.dateKey);
      if (existingDays.any(candidateDays.contains)) {
        return existing;
      }
      if (candTrips.isNotEmpty && existing.tripIds != null && existing.tripIds!.isNotEmpty) {
        if (existing.tripIds!.any((tid) => candTrips.contains(tid.trim()))) {
          return existing;
        }
      }
    }
    return null;
  }

  /// Crea una rendición de viáticos 100% desde el panel Web (`ARQ-008` / `B07B`), soportando
  /// tanto choferes pasivos (`SOLO WEB`) como choferes con APK (`APP MÓVIL`):
  /// - Valida `idEmpresa`, conductor de la empresa y `endDate >= startDate`.
  /// - Consulta viajes realizados (`isRealizadoOperativo`) en el rango exacto `[start 00:00, end 23:59:59.999]`.
  /// - Calcula el monto sugerido vía `TmsBackbone.calculateTripsViaticos` (permite ajuste manual justificado > $0).
  /// - Bloquea traslape de días o viajes contra comprobantes `'pagado'`/`'pendiente'` existentes del mismo chofer.
  /// - Si `marcarPagado == true`, congela inmediatamente `montoTotal > 0`, `diasPagados`, `tripIds` y
  ///   `fechaPago` (`Timestamp`), registrando auditoría atómica y `queueRecalculation` si aplica.
  Future<ViaticoModel> createViatico({
    required String idEmpresa,
    required String idChofer,
    required DateTime startDate,
    required DateTime endDate,
    required String adminUid,
    String? adminNombre,
    bool marcarPagado = false,
    DateTime? fechaPago,
    double? montoManualOverride,
    String? motivoAjuste,
    CompanyConfigModel? configOverride,
    String? customDocId,
    PaymentRecord? payment,
  }) async {
    final cleanEmpresa = idEmpresa.trim();
    if (cleanEmpresa.isEmpty) {
      throw ArgumentError('idEmpresa es obligatorio para registrar un viático.');
    }
    final cleanChofer = idChofer.trim();
    if (cleanChofer.isEmpty) {
      throw ArgumentError('Debe seleccionar un conductor válido.');
    }
    final cleanAdmin = adminUid.trim();
    if (cleanAdmin.isEmpty) {
      throw ArgumentError('adminUid es obligatorio para registrar un viático desde Web.');
    }

    final startDay = DateTime(startDate.year, startDate.month, startDate.day);
    final endDay = DateTime(endDate.year, endDate.month, endDate.day);
    if (endDay.isBefore(startDay)) {
      throw ArgumentError('La fecha de término no puede ser anterior a la fecha de inicio.');
    }

    if (montoManualOverride != null &&
        (!montoManualOverride.isFinite || montoManualOverride <= 0)) {
      throw ArgumentError('El monto del viático debe ser mayor a \$0.');
    }

    // 1. Validar conductor y cargar configuración de empresa
    final driverRef = _db.collection('usuarios').doc(cleanChofer);
    final preDriverSnap = await driverRef.get();
    if (!preDriverSnap.exists || preDriverSnap.data() == null) {
      throw StateError('El conductor seleccionado ($cleanChofer) no existe.');
    }
    final driver = UserModel.fromMap(preDriverSnap.data()!, preDriverSnap.id);
    if (driver.idEmpresa.trim() != cleanEmpresa) {
      throw StateError('El conductor seleccionado no pertenece a la empresa activa.');
    }
    if (!driver.isDriverRosterMember) {
      throw StateError('Solo se pueden emitir viáticos para cuentas con rol CHOFER.');
    }

    CompanyConfigModel effectiveConfig;
    if (configOverride != null) {
      effectiveConfig = configOverride;
    } else {
      final cfgSnap = await _db.collection('configuraciones_empresa').doc(cleanEmpresa).get();
      effectiveConfig = (cfgSnap.exists && cfgSnap.data() != null)
          ? CompanyConfigModel.fromMap(cfgSnap.data()!, cfgSnap.id)
          : CompanyConfigModel(idEmpresa: cleanEmpresa);
    }

    // 2. Obtener viajes realizados en el rango exacto (sin ±1 día) y calcular viático único
    final realizedTrips = await getTripsForViatico(cleanEmpresa, cleanChofer, startDay, endDay);
    final calc = TmsBackbone.calculateTripsViaticos(
      trips: realizedTrips,
      driver: driver,
      config: effectiveConfig,
    );
    final suggestedTotal = calc.total.round().toDouble();
    final tripIds = realizedTrips.map((t) => t.id).toSet().toList()..sort();
    final diasConViajes = realizedTrips
        .map((t) => ChileanHolidays.dateKey(t.startDate))
        .toSet()
        .length;

    final effectiveTotal = montoManualOverride != null
        ? montoManualOverride.round().toDouble()
        : suggestedTotal;
    if (!effectiveTotal.isFinite || effectiveTotal <= 0) {
      throw ArgumentError(
        'El monto del viático debe ser mayor a \$0 (no se encontraron viajes operativos realizados con viático en el rango).',
      );
    }

    final isManualOverride =
        montoManualOverride != null && (effectiveTotal - suggestedTotal).abs() >= 1.0;
    final cleanMotivo = motivoAjuste != null ? SecurityUtils.sanitizeText(motivoAjuste.trim()) : '';
    if (isManualOverride && cleanMotivo.length < 5) {
      throw ArgumentError(
        'Al ajustar manualmente el monto del viático debes ingresar un motivo justificado (mínimo 5 caracteres).',
      );
    }

    // 3. Bloquear traslape de fechas o viajes ya cubiertos (usa índice viaticos: idEmpresa, idChofer, creadoEn DESC)
    final existingViaticosSnap = await _db
        .collection('viaticos')
        .where('idEmpresa', isEqualTo: cleanEmpresa)
        .where('idChofer', isEqualTo: cleanChofer)
        .orderBy('creadoEn', descending: true)
        .limit(200)
        .get();
    final existingViaticos = existingViaticosSnap.docs
        .map((d) => ViaticoModel.fromMap(d.data(), d.id))
        .toList();

    final overlap = findOverlappingViatico(
      startDate: startDay,
      endDate: endDay,
      existingDriverViaticos: existingViaticos,
      candidateTripIds: tripIds,
    );
    if (overlap != null) {
      String fmt(DateTime d) =>
          '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
      throw StateError(
        'El rango o los viajes seleccionados se traslapan con un comprobante ${overlap.estado} '
        'existente (${fmt(overlap.fechaInicio)} al ${fmt(overlap.fechaFin)}).',
      );
    }

    // 4. Persistencia atómica estricta (todas las lecturas tx.get ANTES de cualquier tx.set)
    final docId = (customDocId != null && customDocId.trim().isNotEmpty)
        ? customDocId.trim()
        : 'VIAT-WEB-${DateTime.now().millisecondsSinceEpoch}-${const Uuid().v4().substring(0, 6)}';
    final viaticoRef = _db.collection('viaticos').doc(docId);
    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    final now = DateTime.now();
    final effectiveDias = diasConViajes > 0
        ? diasConViajes
        : ChileanHolidays.calendarDaysCountInclusive(startDay, endDay);
    final effectiveEstado = marcarPagado ? 'pagado' : 'pendiente';
    final effectiveFechaPago = marcarPagado ? (fechaPago ?? now) : null;

    final effectivePayment = (marcarPagado && payment != null)
        ? payment.copyWith(
            estadoPago: PaymentRecord.estadoPagado,
            fechaPago: payment.fechaPago ?? effectiveFechaPago,
            pagadoPor: payment.pagadoPor ?? cleanAdmin,
            pagadoAt: payment.pagadoAt ?? now,
          )
        : null;

    var createdModel = ViaticoModel(
      id: docId,
      idChofer: cleanChofer,
      idEmpresa: cleanEmpresa,
      fechaInicio: startDay,
      fechaFin: endDay,
      estado: effectiveEstado,
      creadoEn: now,
      montoTotal: effectiveTotal,
      fechaPago: effectiveFechaPago,
      diasPagados: effectiveDias,
      tripIds: tripIds,
      creadoDesdeWeb: true,
      creadoPorAdminUid: cleanAdmin,
      payment: effectivePayment,
    );

    final isCashPaid = marcarPagado && effectivePayment != null && effectivePayment.isCashPayment;

    await _db.runTransaction<void>((tx) async {
      // TODAS las lecturas (tx.get) ANTES de cualquier escritura
      final driverSnap = await tx.get(driverRef);
      final existingSnap = await tx.get(viaticoRef);
      final cashCounter = isCashPaid
          ? await _readCashVoucherCounterInTx(
              tx,
              idEmpresa: cleanEmpresa,
              payDate: effectivePayment.fechaPago ?? effectiveFechaPago ?? now,
            )
          : null;

      if (!driverSnap.exists || driverSnap.data() == null) {
        throw StateError('El conductor seleccionado ($cleanChofer) ya no existe.');
      }
      if ((driverSnap.data()!['idEmpresa'] ?? '').toString().trim() != cleanEmpresa) {
        throw StateError('El conductor seleccionado no pertenece a la empresa activa.');
      }
      if (existingSnap.exists) {
        throw StateError('Esta rendición de viático ya fue registrada ($docId).');
      }

      PaymentRecord? finalPayment = effectivePayment;
      if (isCashPaid && cashCounter != null) {
        final payDt = effectivePayment.fechaPago ?? effectiveFechaPago ?? now;
        finalPayment = _enrichCashVoucherPayment(
          base: effectivePayment,
          folio: cashCounter.folio,
          idEmpresa: cleanEmpresa,
          receptorUid: cleanChofer,
          monto: effectiveTotal,
          payDate: payDt,
        );
        createdModel = createdModel.copyWith(payment: finalPayment);
      }

      final payload = createdModel.toMap();
      if (marcarPagado) {
        // Congelar fechaPago como Timestamp nativo (`CNT-015`, hallazgo B07A)
        final payDt = finalPayment?.fechaPago ?? fechaPago;
        payload['fechaPago'] = payDt != null
            ? Timestamp.fromDate(payDt)
            : FieldValue.serverTimestamp();
        if (finalPayment != null) {
          payload.addAll(
            finalPayment.toFlatMap(
              useFirestoreTimestamps: true,
              includeFechaPago: false,
            ),
          );
        }
      }

      // TODAS las escrituras DESPUÉS de todas las lecturas
      if (isCashPaid && cashCounter != null) {
        _writeCashVoucherCounterInTx(
          tx,
          ref: cashCounter.ref,
          exists: cashCounter.exists,
          idEmpresa: cleanEmpresa,
          year: cashCounter.year,
          nextSeq: cashCounter.nextSeq,
        );
      }
      tx.set(viaticoRef, payload);
      tx.set(
        auditRef,
        _buildAuditPayload(
          id: auditId,
          idEmpresa: cleanEmpresa,
          adminUid: cleanAdmin,
          adminNombre: adminNombre,
          accion: marcarPagado ? 'CREACION_Y_PAGO_VIATICO_WEB' : 'CREACION_VIATICO_WEB',
          coleccion: 'viaticos',
          documentoId: docId,
          detalles: {
            'idChofer': cleanChofer,
            'modoOperacionChofer': driver.modoOperacion,
            'fechaInicio': ChileanHolidays.dateKey(startDay),
            'fechaFin': ChileanHolidays.dateKey(endDay),
            'estado': effectiveEstado,
            'montoSugerido': suggestedTotal,
            'montoTotal': effectiveTotal,
            'diasPagados': effectiveDias,
            'tripsCount': tripIds.length,
            if (isManualOverride) 'motivoAjuste': cleanMotivo,
            if (finalPayment?.metodoPago != null) 'metodoPago': finalPayment!.metodoPago,
            if (finalPayment?.folioEfectivo != null) 'folioEfectivo': finalPayment!.folioEfectivo,
            if (finalPayment?.estadoConformidad != null)
              'estadoConformidad': finalPayment!.estadoConformidad,
          },
        ),
      );
    });

    await _queueHistoricalRecalcForDateSpan(
      cleanEmpresa,
      startDay,
      effectiveFechaPago ?? endDay,
    );
    AdminCacheSyncBus.notify(
      idEmpresa: cleanEmpresa,
      topics: const {AdminCacheTopic.viaticos},
      affectedDates: [startDay, effectiveFechaPago ?? endDay],
    );

    return createdModel;
  }

  // ─── LIQUIDACIONES (Facturación y Pagos) ───────────────────────────────────

  /// Tope de viajes por transacción atómica de liquidación (deja margen seguro bajo 500 ops de Firestore:
  /// 450 viajes + 1 contador + 1 liquidación + 1 auditoría = 453 ops <= 500 — `CNT-026`).
  static const int maxTripsPerAtomicLiquidacion = 450;

  Stream<List<LiquidacionModel>> watchLiquidaciones(String idEmpresa, {DateTime? month, String? vehicleId}) {
    Query query = _db.collection('liquidaciones').where('idEmpresa', isEqualTo: idEmpresa);

    // Si hay mes, filtramos por el rango de ese mes (usa índice liquidaciones: idEmpresa ASC, fechaCreacion ASC)
    if (month != null) {
      final start = Timestamp.fromDate(DateTime(month.year, month.month, 1));
      final end = Timestamp.fromDate(DateTime(month.year, month.month + 1, 1));
      query = query.where('fechaCreacion', isGreaterThanOrEqualTo: start).where('fechaCreacion', isLessThan: end);
    }

    return query.snapshots().map((s) {
      final list = s.docs
          .map((d) => LiquidacionModel.fromMap(d.data() as Map<String, dynamic>, d.id))
          .toList()
        ..sort((a, b) => b.fechaCreacion.compareTo(a.fechaCreacion));

      if (vehicleId != null && vehicleId.trim().isNotEmpty) {
        final normTarget = TmsBackbone.normalizePlate(vehicleId);
        return list.where((liq) {
          return liq.detalleCruce?.any((d) {
                final v = (d['vehicleId'] ?? '').toString().trim();
                final p = (d['vehiclePlate'] ?? '').toString().trim();
                return v == vehicleId ||
                    (normTarget.isNotEmpty &&
                        (TmsBackbone.normalizePlate(v) == normTarget ||
                            TmsBackbone.normalizePlate(p) == normTarget));
              }) ??
              false;
        }).toList();
      }

      return list;
    });
  }

  /// Genera una liquidación de forma estrictamente atómica (ACID) anti doble-facturación (`CNT-026`):
  /// 1. Valida lote no vacío, deduplicado y `<= 450` viajes.
  /// 2. Re-lee TODOS los viajes + `contadores/liquidaciones_${idEmpresa}_YYYY` antes de cualquier escritura.
  /// 3. Exige en cada viaje: existencia, pertenencia a `liq.idEmpresa`, `status == 'Finalizado'`,
  ///    `tipoMovimiento == 'operativo'` y `liquidacionId == null/vacío`. Si uno falla, aborta todo.
  /// 4. Genera correlativo secuencial atómico `LIQ-YYYY-NNN` en `contadores/`.
  /// 5. Calcula y congela `montoNeto`, `montoIva` (según [ivaRate]), `montoBruto` y `montoTotal`
  ///    directamente desde los viajes re-leídos en la transacción (sin confiar en totales del estado UI).
  /// 6. Marca todos los viajes como `'Liquidada'` + `liquidacionId`, escribe `auditoria` y encola recálculo si aplica.
  Future<LiquidacionModel> createLiquidacion(
    LiquidacionModel liq, {
    String? adminUid,
    String? adminNombre,
    double ivaRate = 0.19,
  }) async {
    final cleanEmpresa = liq.idEmpresa.trim();
    if (cleanEmpresa.isEmpty) {
      throw ArgumentError('idEmpresa es obligatorio para crear una liquidación.');
    }

    final uniqueTripIds = <String>[];
    final seen = <String>{};
    for (final rawId in liq.tripIds) {
      final clean = rawId.trim();
      if (clean.isNotEmpty && seen.add(clean)) {
        uniqueTripIds.add(clean);
      }
    }
    if (uniqueTripIds.isEmpty) {
      throw ArgumentError('Debe seleccionar al menos un viaje válido para generar la liquidación.');
    }
    if (uniqueTripIds.length > maxTripsPerAtomicLiquidacion) {
      throw ArgumentError(
        'El lote supera el máximo de $maxTripsPerAtomicLiquidacion viajes por liquidación atómica '
        '(recibidos: ${uniqueTripIds.length}). Divide los viajes en lotes menores.',
      );
    }

    final effectiveIvaRate = (ivaRate.isFinite && ivaRate >= 0 && ivaRate <= 0.5) ? ivaRate : 0.19;
    final now = DateTime.now();
    final year = now.year;
    final counterRef = _db.collection('contadores').doc('liquidaciones_${cleanEmpresa}_$year');
    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    // Índice del detalleZiyu entrante por tripId para enriquecer metadata de cruce (OS/contenedor/valor Ziyu)
    final incomingDetailByTrip = <String, Map<String, dynamic>>{};
    for (final item in liq.detalleCruce ?? const <Map<String, dynamic>>[]) {
      final tid = (item['tripId'] ?? '').toString().trim();
      if (tid.isNotEmpty) {
        incomingDetailByTrip[tid] = Map<String, dynamic>.from(item);
      }
    }

    // Candado 3 (Bloque 3B): precargar flota del tenant para impedir liquidar patentes fantasma o ramplas
    final tenantVehicles = await _fetchTenantVehicles(cleanEmpresa);

    late LiquidacionModel createdModel;
    DateTime? earliestTripDate;

    await _db.runTransaction<void>((transaction) async {
      // 1. TODAS LAS LECTURAS (tx.get) ANTES DE CUALQUIER ESCRITURA
      final counterSnap = await transaction.get(counterRef);
      final tripSnaps = <String, DocumentSnapshot<Map<String, dynamic>>>{};
      for (final tripId in uniqueTripIds) {
        tripSnaps[tripId] = await transaction.get(_db.collection('viajes').doc(tripId));
      }

      // 2. VALIDACIÓN ESTRICTA DE CADA VIAJE (elegibilidad + anti doble-facturación primero, luego Candado 3)
      double computedNeto = 0.0;
      final refreshedDetalle = <Map<String, dynamic>>[];
      final validatedTrips = <({String id, TripModel trip, String label})>[];

      for (final tripId in uniqueTripIds) {
        final snap = tripSnaps[tripId]!;
        if (!snap.exists || snap.data() == null) {
          throw StateError('El viaje $tripId no existe en Firestore. Operación abortada.');
        }
        final data = snap.data()!;
        final tripEmpresa = (data['idEmpresa'] ?? '').toString().trim();
        if (tripEmpresa != cleanEmpresa) {
          throw StateError(
            'El viaje $tripId pertenece a otra empresa ($tripEmpresa). Operación abortada.',
          );
        }

        final trip = TripModel.fromMap(data, tripId);
        final label = (trip.containerNumber?.trim().isNotEmpty == true)
            ? trip.containerNumber!.trim()
            : ((trip.guideNumber?.trim().isNotEmpty == true) ? trip.guideNumber!.trim() : tripId);

        if (trip.status != 'Finalizado') {
          throw StateError(
            'El viaje $label no está disponible para liquidar (estado actual: "${trip.status}", requiere "Finalizado").',
          );
        }
        if (!trip.isOperativo || trip.isRetiroAnticipado || trip.isMantenimiento) {
          throw StateError(
            'El viaje $label no corresponde a un servicio operativo facturable (${trip.tipoMovimiento}).',
          );
        }
        final existingLiqId = (data['liquidacionId'] ?? '').toString().trim();
        if (existingLiqId.isNotEmpty) {
          throw StateError(
            'El viaje $label ya pertenece a la liquidación $existingLiqId (bloqueo anti doble-facturación).',
          );
        }
        validatedTrips.add((id: tripId, trip: trip, label: label));
      }

      for (final item in validatedTrips) {
        final tripId = item.id;
        final trip = item.trip;
        final label = item.label;

        // Candado 3 (Bloque 3B): ningún viaje entra a Liquidaciones si su patente no es motorizada registrada y activa
        AntiFraudGuardService.assertRegisteredActiveMotorized(
          plateOrId: trip.vehicleId,
          tenantVehicles: tenantVehicles,
          contextLabel: 'Liquidación ($label)',
        );

        if (earliestTripDate == null || trip.startDate.isBefore(earliestTripDate!)) {
          earliestTripDate = trip.startDate;
        }

        final tripNeto = trip.totalFacturableNeto;
        computedNeto += tripNeto;

        final prevDetail = incomingDetailByTrip[tripId];
        final rawZiyuVal = (prevDetail?['ziyuValue'] as num?)?.toDouble();
        final effectiveZiyuVal =
            (rawZiyuVal != null && rawZiyuVal.isFinite) ? rawZiyuVal : tripNeto;
        final diffZiyuMinusBitacora =
            double.parse((effectiveZiyuVal - tripNeto).toStringAsFixed(0));

        refreshedDetalle.add({
          'tripId': tripId,
          'vehicleId': trip.vehicleId,
          if (prevDetail?['vehiclePlate'] != null) 'vehiclePlate': prevDetail!['vehiclePlate'],
          'os': prevDetail?['os'] ?? trip.osNumber ?? trip.guideNumber ?? trip.containerNumber ?? tripId,
          'bitacoraValue': tripNeto,
          'ziyuValue': effectiveZiyuVal,
          'diferencia': diffZiyuMinusBitacora,
          'contenedor': prevDetail?['contenedor'] ?? trip.containerNumber,
        });
      }

      // 3. CORRELATIVO ATÓMICO EN contadores/liquidaciones_${idEmpresa}_$year
      final prevSeq = counterSnap.exists ? ((counterSnap.data()?['seq'] as num?)?.toInt() ?? 0) : 0;
      final nextSeq = prevSeq + 1;
      final numeroLiquidacion = 'LIQ-$year-${nextSeq.toString().padLeft(3, '0')}';
      final effectiveDocId = '${cleanEmpresa}_$numeroLiquidacion';

      final montoNeto = computedNeto.roundToDouble();
      final montoIva = (montoNeto * effectiveIvaRate).roundToDouble();
      final montoBruto = montoNeto + montoIva;

      final cleanRef = liq.referencia?.trim();
      final safeRef = (cleanRef != null && cleanRef.isNotEmpty)
          ? SecurityUtils.sanitizeText(cleanRef)
          : numeroLiquidacion;

      createdModel = liq.copyWith(
        id: effectiveDocId,
        idEmpresa: cleanEmpresa,
        numeroLiquidacion: numeroLiquidacion,
        montoNeto: montoNeto,
        montoIva: montoIva,
        montoBruto: montoBruto,
        montoTotal: montoBruto,
        tasaIvaAplicada: effectiveIvaRate,
        viajesCount: uniqueTripIds.length,
        estado: LiquidacionModel.estadoPendiente,
        referencia: safeRef,
        fechaCreacion: now,
        tripIds: uniqueTripIds,
        detalleCruce: refreshedDetalle,
      );

      // 4. TODAS LAS ESCRITURAS DESPUÉS DE TODAS LAS LECTURAS
      transaction.set(
        counterRef,
        {
          'seq': nextSeq,
          'idEmpresa': cleanEmpresa,
          'updatedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );

      final liqRef = _db.collection('liquidaciones').doc(effectiveDocId);
      final liqPayload = createdModel.toMap();
      liqPayload['createdAtServer'] = FieldValue.serverTimestamp();
      transaction.set(liqRef, liqPayload);

      for (final tripId in uniqueTripIds) {
        transaction.update(_db.collection('viajes').doc(tripId), {
          'status': 'Liquidada',
          'liquidacionId': effectiveDocId,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }

      transaction.set(
        auditRef,
        _buildAuditPayload(
          id: auditId,
          idEmpresa: cleanEmpresa,
          adminUid: adminUid ?? 'admin',
          adminNombre: adminNombre,
          accion: 'CREACION_LIQUIDACION',
          coleccion: 'liquidaciones',
          documentoId: effectiveDocId,
          detalles: {
            'numeroLiquidacion': numeroLiquidacion,
            'viajesCount': uniqueTripIds.length,
            'montoNeto': montoNeto,
            'montoIva': montoIva,
            'montoBruto': montoBruto,
          },
        ),
      );
    });

    if (earliestTripDate != null) {
      await _queueHistoricalRecalcIfNeeded(cleanEmpresa, earliestTripDate!);
    }
    AdminCacheSyncBus.notify(
      idEmpresa: cleanEmpresa,
      topics: const {AdminCacheTopic.liquidaciones, AdminCacheTopic.viajes},
      affectedDates: [?earliestTripDate],
    );

    return createdModel;
  }

  /// Anula de forma atómica y auditable una liquidación no pagada (`CNT-026`):
  /// - `'pendiente'` → `'anulada'` (revierte viajes a `'Finalizado'`, `liquidacionId: null`, preservando `odometerApplied`).
  /// - `'facturada'` → `'anulada_con_nc'` (EXIGE `folioNotaCredito` DTE 61 — Art. 57 D.L. 825).
  /// - `'pagada'` → BLOQUEADO con [StateError].
  /// Jamás borra el documento histórico de `liquidaciones`.
  Future<void> anularLiquidacion({
    required String liqId,
    required String motivo,
    String? folioNotaCredito,
    required String adminUid,
    String? adminNombre,
  }) async {
    final cleanMotivo = SecurityUtils.sanitizeText(motivo.trim());
    if (cleanMotivo.length < 5) {
      throw ArgumentError('El motivo de anulación es obligatorio (mínimo 5 caracteres).');
    }

    final liqRef = _db.collection('liquidaciones').doc(liqId);
    final preSnap = await liqRef.get();
    if (!preSnap.exists || preSnap.data() == null) {
      throw StateError('La liquidación $liqId no existe.');
    }
    final preData = preSnap.data()!;
    final preTripIds = List<String>.from(preData['tripIds'] ?? const <String>[])
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    if (preTripIds.length > maxTripsPerAtomicLiquidacion) {
      throw StateError(
        'La liquidación excede el máximo de $maxTripsPerAtomicLiquidacion viajes por transacción.',
      );
    }

    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    String idEmpresa = '';
    DateTime? earliestTripDate;

    await _db.runTransaction<void>((tx) async {
      // 1. TODAS LAS LECTURAS PRIMERO
      final liqSnap = await tx.get(liqRef);
      if (!liqSnap.exists || liqSnap.data() == null) {
        throw StateError('La liquidación $liqId no existe.');
      }
      final liqData = liqSnap.data()!;
      idEmpresa = (liqData['idEmpresa'] ?? '').toString().trim();
      final estado = (liqData['estado'] ?? '').toString().trim();
      final storedTripIds = List<String>.from(liqData['tripIds'] ?? const <String>[])
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toSet()
          .toList();

      if (estado == LiquidacionModel.estadoPagada) {
        throw StateError('No se puede anular ni eliminar una liquidación ya Pagada.');
      }
      if (estado == LiquidacionModel.estadoAnulada ||
          estado == LiquidacionModel.estadoAnuladaConNc) {
        throw StateError('La liquidación ya fue anulada previamente.');
      }

      final cleanNc = folioNotaCredito?.trim() ?? '';
      final String targetEstado;
      if (estado == LiquidacionModel.estadoFacturada) {
        if (cleanNc.isEmpty) {
          throw ArgumentError(
            'Anular una liquidación facturada exige ingresar el Folio de Nota de Crédito SII (DTE 61 — Art. 57 D.L. 825).',
          );
        }
        targetEstado = LiquidacionModel.estadoAnuladaConNc;
      } else if (estado == LiquidacionModel.estadoPendiente) {
        targetEstado = LiquidacionModel.estadoAnulada;
      } else {
        throw StateError('Transición de estado inválida desde "$estado".');
      }

      final tripSnaps = <String, DocumentSnapshot<Map<String, dynamic>>>{};
      for (final tid in storedTripIds) {
        tripSnaps[tid] = await tx.get(_db.collection('viajes').doc(tid));
      }

      // 2. TODAS LAS ESCRITURAS DESPUÉS
      final liqUpdates = <String, dynamic>{
        'estado': targetEstado,
        'motivoAnulacion': cleanMotivo,
        'fechaAnulacion': FieldValue.serverTimestamp(),
        'anuladoPor': adminUid,
        'updatedAt': FieldValue.serverTimestamp(),
      };
      if (cleanNc.isNotEmpty) {
        liqUpdates['folioNotaCredito'] = SecurityUtils.sanitizeText(cleanNc);
      }
      tx.update(liqRef, liqUpdates);

      for (final tid in storedTripIds) {
        final tSnap = tripSnaps[tid];
        if (tSnap == null || !tSnap.exists || tSnap.data() == null) continue;
        final tData = tSnap.data()!;
        final dt = TmsBackbone.parseNullableDate(tData['startDate']);
        if (dt != null && (earliestTripDate == null || dt.isBefore(earliestTripDate!))) {
          earliestTripDate = dt;
        }
        // Revertir a 'Finalizado' y liquidacionId: null SIN tocar odometerApplied (permanece true)
        tx.update(_db.collection('viajes').doc(tid), {
          'status': 'Finalizado',
          'liquidacionId': null,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }

      tx.set(
        auditRef,
        _buildAuditPayload(
          id: auditId,
          idEmpresa: idEmpresa,
          adminUid: adminUid,
          adminNombre: adminNombre,
          accion: 'ANULACION_LIQUIDACION',
          coleccion: 'liquidaciones',
          documentoId: liqId,
          detalles: {
            'estadoAnterior': estado,
            'estadoNuevo': targetEstado,
            'motivoAnulacion': cleanMotivo,
            if (cleanNc.isNotEmpty) 'folioNotaCredito': cleanNc,
            'viajesRevertidos': storedTripIds.length,
          },
        ),
      );
    });

    if (idEmpresa.isNotEmpty && earliestTripDate != null) {
      await _queueHistoricalRecalcIfNeeded(idEmpresa, earliestTripDate!);
    }
    AdminCacheSyncBus.notify(
      idEmpresa: idEmpresa.isNotEmpty ? idEmpresa : '*',
      topics: const {AdminCacheTopic.liquidaciones, AdminCacheTopic.viajes},
      affectedDates: [?earliestTripDate],
    );
  }

  /// Elimina una liquidación únicamente si está en estado `'pendiente'` (borrador no facturado).
  /// Bloquea estrictamente liquidaciones `'facturada'` (exige `anularLiquidacion` con Nota de Crédito)
  /// y `'pagada'` (`CNT-026`). Ejecuta reversión atómica en `runTransaction` preservando `odometerApplied`.
  Future<void> deleteLiquidacion(
    String liqId,
    List<String> tripIds, {
    String? adminUid,
    String? adminNombre,
    String? motivo,
  }) async {
    final liqRef = _db.collection('liquidaciones').doc(liqId);
    final preSnap = await liqRef.get();
    if (!preSnap.exists || preSnap.data() == null) {
      throw StateError('La liquidación $liqId no existe.');
    }
    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    String idEmpresa = '';
    DateTime? earliestTripDate;

    await _db.runTransaction<void>((tx) async {
      // 1. TODAS LAS LECTURAS PRIMERO
      final liqSnap = await tx.get(liqRef);
      if (!liqSnap.exists || liqSnap.data() == null) {
        throw StateError('La liquidación $liqId no existe.');
      }
      final liqData = liqSnap.data()!;
      idEmpresa = (liqData['idEmpresa'] ?? '').toString().trim();
      final estado = (liqData['estado'] ?? '').toString().trim();

      if (estado == LiquidacionModel.estadoPagada) {
        throw StateError('No se puede eliminar una liquidación en estado Pagada.');
      }
      if (estado == LiquidacionModel.estadoFacturada) {
        throw StateError(
          'No se puede eliminar una liquidación Facturada. Debe anularse con Folio de Nota de Crédito (DTE 61).',
        );
      }
      if (estado != LiquidacionModel.estadoPendiente) {
        throw StateError('Solo se pueden eliminar liquidaciones en estado Pendiente (actual: "$estado").');
      }

      final storedTripIds = List<String>.from(liqData['tripIds'] ?? tripIds)
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toSet()
          .toList();

      final tripSnaps = <String, DocumentSnapshot<Map<String, dynamic>>>{};
      for (final tid in storedTripIds) {
        tripSnaps[tid] = await tx.get(_db.collection('viajes').doc(tid));
      }

      // 2. TODAS LAS ESCRITURAS DESPUÉS
      tx.delete(liqRef);

      for (final tid in storedTripIds) {
        final tSnap = tripSnaps[tid];
        if (tSnap == null || !tSnap.exists || tSnap.data() == null) continue;
        final dt = TmsBackbone.parseNullableDate(tSnap.data()!['startDate']);
        if (dt != null && (earliestTripDate == null || dt.isBefore(earliestTripDate!))) {
          earliestTripDate = dt;
        }
        tx.update(_db.collection('viajes').doc(tid), {
          'status': 'Finalizado',
          'liquidacionId': null,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }

      tx.set(
        auditRef,
        _buildAuditPayload(
          id: auditId,
          idEmpresa: idEmpresa,
          adminUid: adminUid ?? 'admin',
          adminNombre: adminNombre,
          accion: 'ELIMINACION_LIQUIDACION_PENDIENTE',
          coleccion: 'liquidaciones',
          documentoId: liqId,
          detalles: {
            'viajesRevertidos': storedTripIds.length,
            if (motivo != null && motivo.trim().isNotEmpty) 'motivo': motivo.trim(),
          },
        ),
      );
    });

    if (idEmpresa.isNotEmpty && earliestTripDate != null) {
      await _queueHistoricalRecalcIfNeeded(idEmpresa, earliestTripDate!);
    }
    AdminCacheSyncBus.notify(
      idEmpresa: idEmpresa.isNotEmpty ? idEmpresa : '*',
      topics: const {AdminCacheTopic.liquidaciones, AdminCacheTopic.viajes},
      affectedDates: [?earliestTripDate],
    );
  }

  /// Vincula una Factura SII única a una liquidación en estado `'pendiente'` (`pendiente` → `facturada`),
  /// de forma atómica (`runTransaction`) y verificando unicidad de `nroFactura` dentro de la empresa (`CNT-026`).
  Future<void> linkFactura(
    String liqId,
    String nroFactura,
    List<String> tripIds, {
    String? adminUid,
    String? adminNombre,
  }) async {
    final cleanFolio = SecurityUtils.sanitizeText(nroFactura.trim());
    if (cleanFolio.isEmpty) {
      throw ArgumentError('El número de factura SII es obligatorio.');
    }

    final liqRef = _db.collection('liquidaciones').doc(liqId);
    final preSnap = await liqRef.get();
    if (!preSnap.exists || preSnap.data() == null) {
      throw StateError('La liquidación $liqId no existe.');
    }
    final preEmpresa = (preSnap.data()!['idEmpresa'] ?? '').toString().trim();

    // Validar unicidad de nroFactura dentro de la empresa entre liquidaciones vigentes (no anuladas)
    if (preEmpresa.isNotEmpty) {
      final dupSnap = await _db
          .collection('liquidaciones')
          .where('idEmpresa', isEqualTo: preEmpresa)
          .where('nroFactura', isEqualTo: cleanFolio)
          .limit(5)
          .get();
      for (final d in dupSnap.docs) {
        if (d.id == liqId) continue;
        final st = (d.data()['estado'] ?? '').toString();
        if (st != LiquidacionModel.estadoAnulada &&
            st != LiquidacionModel.estadoAnuladaConNc) {
          throw StateError(
            'La Factura SII N° $cleanFolio ya está vinculada a otra liquidación vigente (${d.id}).',
          );
        }
      }
    }

    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    await _db.runTransaction<void>((tx) async {
      // 1. TODAS LAS LECTURAS PRIMERO
      final liqSnap = await tx.get(liqRef);
      if (!liqSnap.exists || liqSnap.data() == null) {
        throw StateError('La liquidación $liqId no existe.');
      }
      final liqData = liqSnap.data()!;
      final idEmpresa = (liqData['idEmpresa'] ?? '').toString().trim();
      final estado = (liqData['estado'] ?? '').toString().trim();

      if (estado != LiquidacionModel.estadoPendiente) {
        throw StateError(
          'Solo se puede vincular factura a una liquidación Pendiente (estado actual: "$estado").',
        );
      }

      final effectiveTripIds = List<String>.from(liqData['tripIds'] ?? tripIds)
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toSet()
          .toList();

      final tripSnaps = <String, DocumentSnapshot<Map<String, dynamic>>>{};
      for (final tid in effectiveTripIds) {
        tripSnaps[tid] = await tx.get(_db.collection('viajes').doc(tid));
      }

      // 2. TODAS LAS ESCRITURAS DESPUÉS
      tx.update(liqRef, {
        'estado': LiquidacionModel.estadoFacturada,
        'nroFactura': cleanFolio,
        'updatedAt': FieldValue.serverTimestamp(),
      });

      for (final tid in effectiveTripIds) {
        if (tripSnaps[tid]?.exists ?? false) {
          tx.update(_db.collection('viajes').doc(tid), {
            'status': 'Facturada',
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      }

      tx.set(
        auditRef,
        _buildAuditPayload(
          id: auditId,
          idEmpresa: idEmpresa,
          adminUid: adminUid ?? 'admin',
          adminNombre: adminNombre,
          accion: 'VINCULAR_FACTURA_LIQUIDACION',
          coleccion: 'liquidaciones',
          documentoId: liqId,
          detalles: {
            'nroFactura': cleanFolio,
            'viajesCount': effectiveTripIds.length,
          },
        ),
      );
    });
    AdminCacheSyncBus.notify(
      idEmpresa: '*',
      topics: const {AdminCacheTopic.liquidaciones, AdminCacheTopic.viajes},
    );
  }

  /// Marca la liquidación (`facturada` → `pagada`) y todos sus viajes como `'Pagada'` de forma atómica
  /// (`runTransaction`), guardando `fechaPago` como `Timestamp` (`ARQ-005`) y bloqueando pagos duplicados (`CNT-026`).
  Future<void> markLiquidacionPaid(
    String liqId,
    List<String> tripIds, {
    DateTime? fechaPago,
    String? adminUid,
    String? adminNombre,
    PaymentRecord? payment,
  }) async {
    final liqRef = _db.collection('liquidaciones').doc(liqId);
    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    await _db.runTransaction<void>((tx) async {
      // 1. TODAS LAS LECTURAS PRIMERO
      final liqSnap = await tx.get(liqRef);
      if (!liqSnap.exists || liqSnap.data() == null) {
        throw StateError('La liquidación $liqId no existe.');
      }
      final liqData = liqSnap.data()!;
      final idEmpresa = (liqData['idEmpresa'] ?? '').toString().trim();
      final estado = (liqData['estado'] ?? '').toString().trim();

      if (estado == LiquidacionModel.estadoPagada) {
        throw StateError('Esta liquidación ya fue marcada como Pagada.');
      }
      if (estado != LiquidacionModel.estadoFacturada) {
        throw StateError(
          'Solo se puede registrar pago sobre una liquidación Facturada (estado actual: "$estado").',
        );
      }

      final effectiveTripIds = List<String>.from(liqData['tripIds'] ?? tripIds)
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toSet()
          .toList();

      final tripSnaps = <String, DocumentSnapshot<Map<String, dynamic>>>{};
      for (final tid in effectiveTripIds) {
        tripSnaps[tid] = await tx.get(_db.collection('viajes').doc(tid));
      }

      // 2. TODAS LAS ESCRITURAS DESPUÉS
      final effectivePayDate = payment?.fechaPago ?? fechaPago;
      final liqUpdates = <String, dynamic>{
        'estado': LiquidacionModel.estadoPagada,
        'fechaPago': effectivePayDate != null
            ? Timestamp.fromDate(effectivePayDate)
            : FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      };
      if (payment != null) {
        final paid = payment.copyWith(
          estadoPago: PaymentRecord.estadoPagado,
          pagadoPor: payment.pagadoPor ?? adminUid,
          pagadoAt: payment.pagadoAt ?? DateTime.now(),
        );
        liqUpdates.addAll(
          paid.toFlatMap(useFirestoreTimestamps: true, includeFechaPago: false),
        );
      } else {
        liqUpdates['estadoPago'] = PaymentRecord.estadoPagado;
      }
      tx.update(liqRef, liqUpdates);

      for (final tid in effectiveTripIds) {
        if (tripSnaps[tid]?.exists ?? false) {
          tx.update(_db.collection('viajes').doc(tid), {
            'status': 'Pagada',
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      }

      tx.set(
        auditRef,
        _buildAuditPayload(
          id: auditId,
          idEmpresa: idEmpresa,
          adminUid: adminUid ?? 'admin',
          adminNombre: adminNombre,
          accion: 'PAGO_LIQUIDACION',
          coleccion: 'liquidaciones',
          documentoId: liqId,
          detalles: {
            'viajesCount': effectiveTripIds.length,
            if (liqData['nroFactura'] != null) 'nroFactura': liqData['nroFactura'],
          },
        ),
      );
    });
    AdminCacheSyncBus.notify(
      idEmpresa: '*',
      topics: const {AdminCacheTopic.liquidaciones, AdminCacheTopic.viajes},
    );
  }

  // ─── FLOTA (Vehículos) ─────────────────────────────────────────────────────

  Stream<List<VehicleModel>> watchVehicles(String idEmpresa) {
    return _db
        .collection('vehiculos')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .snapshots()
        .map((s) => s.docs.map((d) => VehicleModel.fromMap(d.data(), d.id)).toList());
  }

  Future<void> addVehicle(
    VehicleModel v, {
    bool isSuperAdmin = false,
  }) async {
    final cleanEmpresa = v.idEmpresa.trim();
    await _assertSubscriptionWritable(cleanEmpresa, isSuperAdmin: isSuperAdmin);
    final existingVehicles =
        cleanEmpresa.isNotEmpty ? await _fetchTenantVehicles(cleanEmpresa) : const <VehicleModel>[];

    // Candado 6: normalización estricta, formato chileno 6 chars (o extranjera controlada) y unicidad por tenant
    final normalizedPlate = AntiFraudGuardService.assertValidUniquePlate(
      rawPlate: v.patente,
      existingTenantVehicles: existingVehicles,
      patenteExtranjera: v.patenteExtranjera,
      excludeVehicleId: v.id,
    );

    final now = DateTime.now();
    final normalizedVehicle = v.copyWith(
      patente: normalizedPlate,
      creadoEn: v.creadoEn ?? now,
    );

    final countsMotorized =
        FleetQuotaService.countsTowardMotorizedQuota(normalizedVehicle, now: now);
    final countsSemirremolque =
        FleetQuotaService.countsTowardSemirremolqueQuota(normalizedVehicle);

    final vehRef = _db.collection('vehiculos').doc(normalizedVehicle.id);
    final empRef = _db.collection('empresas').doc(cleanEmpresa);

    if (cleanEmpresa.isEmpty || (!countsMotorized && !countsSemirremolque)) {
      await vehRef.set(normalizedVehicle.toMap());
      AdminCacheSyncBus.notify(
        idEmpresa: cleanEmpresa.isNotEmpty ? cleanEmpresa : '*',
        topics: const {AdminCacheTopic.vehiculos},
      );
      return;
    }

    await _db.runTransaction<void>((tx) async {
      final empSnap = await tx.get(empRef);
      final empData = empSnap.data();
      final maxCamiones = (empData?['maxCamiones'] as num?)?.toInt();

      if (countsMotorized) {
        int currentActiveCount = 0;
        if (empData != null && empData['camionesActivosCount'] is num) {
          currentActiveCount = (empData['camionesActivosCount'] as num).toInt();
          if (currentActiveCount < 0) currentActiveCount = 0;
        } else {
          currentActiveCount = existingVehicles
              .where((item) =>
                  item.id != normalizedVehicle.id &&
                  FleetQuotaService.countsTowardMotorizedQuota(item, now: now))
              .length;
        }

        FleetQuotaService.assertTransitionAllowed(
          idEmpresa: cleanEmpresa,
          maxCamiones: maxCamiones,
          currentActiveCount: currentActiveCount,
          requestedDelta: 1,
        );

        tx.set(vehRef, normalizedVehicle.toMap());
        if (empSnap.exists) {
          tx.update(empRef, {
            'camionesActivosCount': currentActiveCount + 1,
            'quotaReleaseVehicleId': null,
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      } else {
        // Semirremolque activo: no descuenta maxCamiones, pero respeta maxSemirremolques (default maxCamiones * 3)
        final maxSemiOverride = (empData?['maxSemirremolques'] as num?)?.toInt();
        final effectiveMaxSemi = FleetQuotaService.resolveEffectiveMaxSemirremolques(
          maxCamiones: maxCamiones,
          maxSemirremolquesOverride: maxSemiOverride,
        );

        int currentSemiCount = 0;
        if (empData != null && empData['semirremolquesActivosCount'] is num) {
          currentSemiCount = (empData['semirremolquesActivosCount'] as num).toInt();
          if (currentSemiCount < 0) currentSemiCount = 0;
        } else {
          currentSemiCount = existingVehicles
              .where((item) =>
                  item.id != normalizedVehicle.id &&
                  FleetQuotaService.countsTowardSemirremolqueQuota(item))
              .length;
        }

        FleetQuotaService.assertSemirremolqueTransitionAllowed(
          idEmpresa: cleanEmpresa,
          maxSemirremolques: effectiveMaxSemi,
          currentActiveCount: currentSemiCount,
          requestedDelta: 1,
        );

        tx.set(vehRef, normalizedVehicle.toMap());
        if (empSnap.exists) {
          tx.update(empRef, {
            'semirremolquesActivosCount': currentSemiCount + 1,
            'quotaReleaseVehicleId': null,
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      }
    });

    AdminCacheSyncBus.notify(
      idEmpresa: cleanEmpresa,
      topics: const {AdminCacheTopic.vehiculos, AdminCacheTopic.empresa},
    );
  }

  Future<void> updateVehicle(
    VehicleModel v, {
    bool isSuperAdmin = false,
    bool forceQuotaReleaseBySuperAdmin = false,
    String? adminUid,
    String? adminNombre,
  }) async {
    final cleanEmpresa = v.idEmpresa.trim();
    await _assertSubscriptionWritable(cleanEmpresa, isSuperAdmin: isSuperAdmin);
    final vehRef = _db.collection('vehiculos').doc(v.id);
    final empRef = _db.collection('empresas').doc(cleanEmpresa);

    final existingVehicles =
        cleanEmpresa.isNotEmpty ? await _fetchTenantVehicles(cleanEmpresa) : const <VehicleModel>[];

    // Candado 6: normalización + formato + unicidad por empresa
    final normalizedPlate = AntiFraudGuardService.assertValidUniquePlate(
      rawPlate: v.patente,
      existingTenantVehicles: existingVehicles,
      patenteExtranjera: v.patenteExtranjera,
      excludeVehicleId: v.id,
    );

    if (cleanEmpresa.isEmpty) {
      await vehRef.update(v.copyWith(patente: normalizedPlate).toMap());
      AdminCacheSyncBus.notify(
        idEmpresa: '*',
        topics: const {AdminCacheTopic.vehiculos},
      );
      return;
    }

    final now = DateTime.now();

    await _db.runTransaction<void>((tx) async {
      // TODAS las lecturas (tx.get) ANTES de cualquier escritura
      final beforeSnap = await tx.get(vehRef);
      final empSnap = await tx.get(empRef);
      final beforeData = beforeSnap.data();
      final empData = empSnap.data();

      final beforeModel =
          beforeData != null ? VehicleModel.fromMap(beforeData, v.id) : null;

      if (beforeModel != null) {
        // Candado 5: identidad inmutable (patente y tipoUnidad) tras historial o 24 h para ADMIN
        AntiFraudGuardService.assertIdentityMutationAllowed(
          before: beforeModel,
          after: v.copyWith(patente: normalizedPlate),
          now: now,
          isSuperAdmin: isSuperAdmin,
        );
      }

      // Preservar campos de sellado/antifraude no editables por ADMIN
      final effectiveHasHistory =
          (beforeModel?.tieneHistorialOperativo ?? false) || v.tieneHistorialOperativo;
      final effectiveCreadoEn = beforeModel?.creadoEn ?? v.creadoEn;
      final bool clearLock = isSuperAdmin && forceQuotaReleaseBySuperAdmin;
      final effectiveLockUntil = clearLock
          ? null
          : (beforeModel?.cupoBloqueadoHasta ?? v.cupoBloqueadoHasta);
      final effectiveLastMonth =
          beforeModel?.ultimoMesOperado ?? v.ultimoMesOperado;

      final sanitizedAfter = v.copyWith(
        patente: normalizedPlate,
        tieneHistorialOperativo: effectiveHasHistory,
        creadoEn: effectiveCreadoEn,
        cupoBloqueadoHasta: effectiveLockUntil,
        clearCupoBloqueadoHasta: clearLock,
        ultimoMesOperado: effectiveLastMonth,
      );

      final wasMotorizedActive = beforeModel != null && beforeModel.isUnidadMotorizadaActiva;
      final willMotorizedActive = sanitizedAfter.isUnidadMotorizadaActiva;
      final wasHoldingMotorizedSlot = beforeData != null &&
          FleetQuotaService.mapCountsTowardMotorizedQuota(beforeData, now: now);
      final willHoldMotorizedSlot = (clearLock && !willMotorizedActive)
          ? false
          : FleetQuotaService.countsTowardMotorizedQuota(sanitizedAfter, now: now);

      final wasSemiActive = beforeData != null &&
          FleetQuotaService.mapCountsTowardSemirremolqueQuota(beforeData);
      final willSemiActive =
          FleetQuotaService.countsTowardSemirremolqueQuota(sanitizedAfter);

      final maxCamiones = (empData?['maxCamiones'] as num?)?.toInt();
      final maxSemiOverride = (empData?['maxSemirremolques'] as num?)?.toInt();
      final effectiveMaxSemi = FleetQuotaService.resolveEffectiveMaxSemirremolques(
        maxCamiones: maxCamiones,
        maxSemirremolquesOverride: maxSemiOverride,
      );

      int currentMotorizedCount = 0;
      if (empData != null && empData['camionesActivosCount'] is num) {
        currentMotorizedCount = (empData['camionesActivosCount'] as num).toInt();
        if (currentMotorizedCount < 0) currentMotorizedCount = 0;
      } else {
        currentMotorizedCount = existingVehicles
            .where((item) => FleetQuotaService.countsTowardMotorizedQuota(item, now: now))
            .length;
      }

      int currentSemiCount = 0;
      if (empData != null && empData['semirremolquesActivosCount'] is num) {
        currentSemiCount = (empData['semirremolquesActivosCount'] as num).toInt();
        if (currentSemiCount < 0) currentSemiCount = 0;
      } else {
        currentSemiCount = existingVehicles
            .where((item) => FleetQuotaService.countsTowardSemirremolqueQuota(item))
            .length;
      }

      final empPatch = <String, dynamic>{};

      // 1) Delta de cupo motorizado (respetando sello mensual cupoBloqueadoHasta en Candado 4)
      if (!wasHoldingMotorizedSlot && willHoldMotorizedSlot) {
        FleetQuotaService.assertTransitionAllowed(
          idEmpresa: cleanEmpresa,
          maxCamiones: maxCamiones,
          currentActiveCount: currentMotorizedCount,
          requestedDelta: 1,
        );
        empPatch['camionesActivosCount'] = currentMotorizedCount + 1;
        empPatch['quotaReleaseVehicleId'] = null;
      } else if (wasHoldingMotorizedSlot && !willHoldMotorizedSlot) {
        empPatch['camionesActivosCount'] = (currentMotorizedCount - 1).clamp(0, 1 << 30);
        empPatch['quotaReleaseVehicleId'] = v.id;
      }

      // 2) Delta de cupo semirremolques (maxSemirremolques)
      if (!wasSemiActive && willSemiActive) {
        FleetQuotaService.assertSemirremolqueTransitionAllowed(
          idEmpresa: cleanEmpresa,
          maxSemirremolques: effectiveMaxSemi,
          currentActiveCount: currentSemiCount,
          requestedDelta: 1,
        );
        empPatch['semirremolquesActivosCount'] = currentSemiCount + 1;
        empPatch['quotaReleaseVehicleId'] = null;
      } else if (wasSemiActive && !willSemiActive) {
        empPatch['semirremolquesActivosCount'] = (currentSemiCount - 1).clamp(0, 1 << 30);
        empPatch['quotaReleaseVehicleId'] = v.id;
      }

      // 3) Señal silenciosa (d): >= 2 bajas/fuera_servicio de motorizados en el trimestre
      AntiFraudSignalEvent? deactivationSignal;
      if (wasMotorizedActive && !willMotorizedActive) {
        final rawQuarterDates =
            (empData?['bajasTrimestreFechas'] as List?) ?? const <dynamic>[];
        final eval = AntiFraudGuardService.evaluateQuarterlyDeactivationsSignal(
          idEmpresa: cleanEmpresa,
          vehicleId: v.id,
          plate: normalizedPlate,
          existingDatesRaw: rawQuarterDates,
          now: now,
        );
        empPatch['bajasTrimestreFechas'] = eval.updatedQuarterDatesIso;
        deactivationSignal = eval.signal;
      }

      // TODAS las escrituras DESPUÉS de todas las lecturas
      final vehPayload = sanitizedAfter.toMap();
      if (clearLock) {
        vehPayload['cupoBloqueadoHasta'] = null;
      }
      tx.update(vehRef, vehPayload);

      if (empSnap.exists && empPatch.isNotEmpty) {
        empPatch['updatedAt'] = FieldValue.serverTimestamp();
        tx.update(empRef, empPatch);
      }

      if (deactivationSignal != null) {
        final signalId = const Uuid().v4();
        tx.set(
          _db.collection(AntiFraudSignalType.collectionName).doc(signalId),
          deactivationSignal.toSignalDocument(
            id: signalId,
            idEmpresa: cleanEmpresa,
            actorUid: (adminUid != null && adminUid.trim().isNotEmpty)
                ? adminUid.trim()
                : 'ADMIN',
            actorNombre: adminNombre ?? 'Radar Antifraude',
            createdAtValue: FieldValue.serverTimestamp(),
          ),
        );
      }
    });

    AdminCacheSyncBus.notify(
      idEmpresa: cleanEmpresa,
      topics: const {AdminCacheTopic.vehiculos, AdminCacheTopic.empresa},
    );
  }

  // ─── INCIDENCIAS (Reportes de Choferes) ─────────────────────────────────────

  /// Incidencias de la empresa ordenadas por fecha con límite defensivo (`PRF-012`).
  /// Usa el índice compuesto `incidencias (idEmpresa ASC, fecha DESC)`.
  Stream<List<IncidenciaModel>> watchIncidencias(String idEmpresa, {int limit = 200}) {
    return _db
        .collection('incidencias')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .orderBy('fecha', descending: true)
        .limit(limit)
        .snapshots()
        .map((s) => s.docs.map((d) => IncidenciaModel.fromMap(d.data(), d.id)).toList());
  }

  /// Guarda o actualiza una incidencia desde el panel de administración
  Future<void> saveIncidencia(IncidenciaModel incidencia) async {
    if (incidencia.id.isEmpty) {
      final docRef = _db.collection('incidencias').doc();
      final newInc = incidencia.copyWith(id: docRef.id);
      await docRef.set(newInc.toMap());
    } else {
      await _db.collection('incidencias').doc(incidencia.id).update(incidencia.toMap());
    }
    AdminCacheSyncBus.notify(
      idEmpresa: incidencia.idEmpresa,
      topics: const {AdminCacheTopic.incidencias},
    );
  }

  Future<void> updateIncidenciaEstado(
    String id,
    String nuevoEstado, {
    DateTime? fechaResolucion,
    DateTime? fechaIngresoTaller,
  }) async {
    final docRef = _db.collection('incidencias').doc(id);
    final existingSnap = await docRef.get();
    final existingData = existingSnap.data();

    final Map<String, dynamic> data = {'estado': nuevoEstado};
    final lower = nuevoEstado.trim().toLowerCase();

    if (fechaIngresoTaller != null) {
      data['fechaIngresoTaller'] = Timestamp.fromDate(fechaIngresoTaller);
    } else if ((lower == 'en taller' || lower == 'en_taller') &&
        existingData?['fechaIngresoTaller'] == null) {
      data['fechaIngresoTaller'] = FieldValue.serverTimestamp();
    }

    if (fechaResolucion != null) {
      data['fechaResolucion'] = Timestamp.fromDate(fechaResolucion);
    } else if (lower == 'solucionado' ||
        lower == 'resuelta' ||
        lower == 'cerrada') {
      data['fechaResolucion'] = FieldValue.serverTimestamp();
    }

    await docRef.update(data);
    final incEmp = (existingData?['idEmpresa'] ?? '').toString().trim();
    AdminCacheSyncBus.notify(
      idEmpresa: incEmp.isNotEmpty ? incEmp : '*',
      topics: const {AdminCacheTopic.incidencias},
    );
  }

  Future<void> convertIncidenciaToExpense(
    IncidenciaModel incidencia,
    double amount, {
    DateTime? fechaResolucion,
    DateTime? fechaIngresoTaller,
    String? tallerProveedor,
    String? numeroFactura,
    String tipoDocumento = ExpenseModel.docFacturaAfecta,
  }) async {
    final docRef = _db.collection('gastos').doc();
    final expenseDate = fechaResolucion ?? DateTime.now();
    final effectiveTipoDoc = ExpenseModel.tiposDocumentoValidos.contains(tipoDocumento)
        ? tipoDocumento
        : ExpenseModel.docFacturaAfecta;
    final expense = ExpenseModel(
      id: docRef.id,
      idEmpresa: incidencia.idEmpresa,
      idChofer: incidencia.idChofer,
      idJornada: 'ReporteAdmin',
      amount: amount,
      type: 'Mantención',
      date: expenseDate,
      description: '[Taller: ${tallerProveedor ?? "General"}] ${incidencia.descripcion}',
      status: 'Pagado',
      vehicleId: incidencia.vehiclePatente,
      isExento: ExpenseModel.isExentoForTipoDocumento(effectiveTipoDoc),
      tipoDocumento: effectiveTipoDoc,
    );

    final batch = _db.batch();
    batch.set(docRef, expense.toMap());

    final Map<String, dynamic> incUpdate = {
      'estado': 'Solucionado',
      'costoReparacion': amount,
      'fechaResolucion': fechaResolucion != null
          ? Timestamp.fromDate(fechaResolucion)
          : FieldValue.serverTimestamp(),
    };
    if (fechaIngresoTaller != null) {
      incUpdate['fechaIngresoTaller'] = Timestamp.fromDate(fechaIngresoTaller);
    }
    if (tallerProveedor != null) incUpdate['tallerProveedor'] = tallerProveedor;
    if (numeroFactura != null) incUpdate['numeroFactura'] = numeroFactura;

    batch.update(_db.collection('incidencias').doc(incidencia.id), incUpdate);
    await batch.commit();
    // CNT-008: disparador de recálculo histórico faltante en conversión de incidencia a gasto
    await _queueHistoricalRecalcIfNeeded(incidencia.idEmpresa, expenseDate);
    AdminCacheSyncBus.notify(
      idEmpresa: incidencia.idEmpresa,
      topics: const {AdminCacheTopic.incidencias, AdminCacheTopic.gastos},
      affectedDates: [expenseDate],
    );
  }

  Future<void> deleteVehicle(
    String vehicleId, {
    String? idEmpresa,
    bool isSuperAdmin = false,
    String? adminUid,
    String? adminNombre,
  }) async {
    final vehRef = _db.collection('vehiculos').doc(vehicleId);
    final preSnap = await vehRef.get();
    if (!preSnap.exists) return;
    final preData = preSnap.data() ?? const <String, dynamic>{};
    String resolvedEmpresa = idEmpresa?.trim() ?? '';
    if (resolvedEmpresa.isEmpty) {
      resolvedEmpresa = (preData['idEmpresa'] ?? '').toString().trim();
    }

    final preModel = VehicleModel.fromMap(preData, vehicleId);
    // Candado 4: ADMIN jamás puede eliminar un vehículo que tenga historial (>=1 viaje, jornada o gasto)
    if (!isSuperAdmin) {
      final hasHistory = await _vehicleHasOperationalHistory(resolvedEmpresa, preModel);
      AntiFraudGuardService.assertCanDeleteVehicle(
        vehicle: preModel,
        hasOperationalRecords: hasHistory,
        isSuperAdmin: false,
      );
    }

    final existingVehicles = resolvedEmpresa.isNotEmpty
        ? await _fetchTenantVehicles(resolvedEmpresa)
        : const <VehicleModel>[];
    final now = DateTime.now();

    await _db.runTransaction<void>((tx) async {
      // TODAS las lecturas antes de cualquier escritura
      final beforeSnap = await tx.get(vehRef);
      if (!beforeSnap.exists) return;
      final beforeData = beforeSnap.data() ?? const <String, dynamic>{};
      final liveModel = VehicleModel.fromMap(beforeData, vehicleId);

      if (!isSuperAdmin && liveModel.tieneHistorialOperativo) {
        AntiFraudGuardService.assertCanDeleteVehicle(
          vehicle: liveModel,
          hasOperationalRecords: true,
          isSuperAdmin: false,
        );
      }

      if (resolvedEmpresa.isEmpty) {
        tx.delete(vehRef);
        return;
      }

      final empRef = _db.collection('empresas').doc(resolvedEmpresa);
      final empSnap = await tx.get(empRef);
      final empData = empSnap.data();

      final wasMotorizedSlot =
          FleetQuotaService.mapCountsTowardMotorizedQuota(beforeData, now: now);
      final wasSemiActive =
          FleetQuotaService.mapCountsTowardSemirremolqueQuota(beforeData);
      final canReleaseMotorized = AntiFraudGuardService.canReleaseQuotaOnDeactivation(
        vehicle: liveModel,
        now: now,
        isSuperAdmin: isSuperAdmin,
      );

      final empPatch = <String, dynamic>{};
      AntiFraudSignalEvent? deactivationSignal;

      if (wasMotorizedSlot && canReleaseMotorized) {
        int currentActiveCount = 0;
        if (empData != null && empData['camionesActivosCount'] is num) {
          currentActiveCount = (empData['camionesActivosCount'] as num).toInt();
          if (currentActiveCount < 0) currentActiveCount = 0;
        } else {
          currentActiveCount = existingVehicles
              .where((item) => FleetQuotaService.countsTowardMotorizedQuota(item, now: now))
              .length;
        }
        empPatch['camionesActivosCount'] = (currentActiveCount - 1).clamp(0, 1 << 30);
        empPatch['quotaReleaseVehicleId'] = vehicleId;
      }

      if (!liveModel.isSemirremolque && liveModel.isUnidadMotorizadaActiva) {
        final rawQuarterDates =
            (empData?['bajasTrimestreFechas'] as List?) ?? const <dynamic>[];
        final eval = AntiFraudGuardService.evaluateQuarterlyDeactivationsSignal(
          idEmpresa: resolvedEmpresa,
          vehicleId: vehicleId,
          plate: liveModel.patente,
          existingDatesRaw: rawQuarterDates,
          now: now,
        );
        empPatch['bajasTrimestreFechas'] = eval.updatedQuarterDatesIso;
        deactivationSignal = eval.signal;
      }

      if (wasSemiActive) {
        int currentSemiCount = 0;
        if (empData != null && empData['semirremolquesActivosCount'] is num) {
          currentSemiCount = (empData['semirremolquesActivosCount'] as num).toInt();
          if (currentSemiCount < 0) currentSemiCount = 0;
        } else {
          currentSemiCount = existingVehicles
              .where((item) => FleetQuotaService.countsTowardSemirremolqueQuota(item))
              .length;
        }
        empPatch['semirremolquesActivosCount'] = (currentSemiCount - 1).clamp(0, 1 << 30);
        empPatch['quotaReleaseVehicleId'] = vehicleId;
      }

      tx.delete(vehRef);
      if (empSnap.exists && empPatch.isNotEmpty) {
        empPatch['updatedAt'] = FieldValue.serverTimestamp();
        tx.update(empRef, empPatch);
      }
      if (deactivationSignal != null) {
        final signalId = const Uuid().v4();
        tx.set(
          _db.collection(AntiFraudSignalType.collectionName).doc(signalId),
          deactivationSignal.toSignalDocument(
            id: signalId,
            idEmpresa: resolvedEmpresa,
            actorUid: (adminUid != null && adminUid.trim().isNotEmpty)
                ? adminUid.trim()
                : 'ADMIN',
            actorNombre: adminNombre ?? 'Radar Antifraude',
            createdAtValue: FieldValue.serverTimestamp(),
          ),
        );
      }
    });

    AdminCacheSyncBus.notify(
      idEmpresa: resolvedEmpresa.isNotEmpty ? resolvedEmpresa : '*',
      topics: const {AdminCacheTopic.vehiculos, AdminCacheTopic.empresa},
    );
  }

  // ─── CONDUCTORES ────────────────────────────────────────────────────────────

  /// Genera un ID de documento limpio con prefijo `pasivo_` que jamás colisiona con UIDs de Firebase Auth (`ARQ-008`).
  static String buildPassiveDriverDocId(String idEmpresa, {String? randomSuffix}) {
    final safeEmp = idEmpresa
        .trim()
        .replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')
        .replaceAll(RegExp(r'_+'), '_');
    final empPart = safeEmp.length > 24 ? safeEmp.substring(0, 24) : safeEmp;
    final suffix = (randomSuffix != null && randomSuffix.trim().isNotEmpty)
        ? randomSuffix.trim().replaceAll(RegExp(r'[^a-zA-Z0-9]'), '')
        : const Uuid().v4().replaceAll('-', '').substring(0, 12);
    return 'pasivo_${empPart}_$suffix';
  }

  /// Verifica unicidad de RUT chileno (en forma canónica) entre conductores de una misma empresa (`ARQ-008`).
  Future<void> _assertUniqueDriverRut({
    required String idEmpresa,
    required String canonicalRut,
    String? excludeUid,
  }) async {
    final snap = await _db
        .collection('usuarios')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .get();
    for (final doc in snap.docs) {
      if (excludeUid != null && doc.id == excludeUid) continue;
      final candidate = UserModel.fromMap(doc.data(), doc.id);
      if (!candidate.isDriverRosterMember) continue;
      final existingRaw = (doc.data()['rut'] as String?)?.trim() ?? '';
      if (existingRaw.isEmpty) continue;
      if (RutValidator.canonical(existingRaw) == canonicalRut) {
        final existingName = (doc.data()['nombre'] as String?)?.trim() ?? doc.id;
        throw StateError(
          'Ya existe un conductor ($existingName) registrado con el RUT ${RutValidator.format(canonicalRut)} en esta empresa.',
        );
      }
    }
  }

  /// Da de alta un **Chofer Pasivo (Solo Web)** directamente en `usuarios/{pasivo_...}` sin requerir
  /// cuenta Firebase Auth ni código de invitación (`ARQ-008` / `B07A`).
  /// Valida nombre obligatorio, RUT chileno (Módulo 11 + unicidad por empresa si se informa),
  /// fija `rol: 'CHOFER'`, `modoOperacion: 'pasivo_web'`, `authUid: null`, `activo: true`,
  /// `estadoLaboral: 'activo'` y **jamás** escribe `isSuperAdmin`.
  Future<UserModel> createPassiveDriver({
    required String idEmpresa,
    required String nombre,
    String? rut,
    String? email,
    List<String>? licencias,
    String? patenteAsignada,
    double? sueldoBase,
    String tipoContrato = 'Indefinido',
    double? montoViaticoLocal,
    double? montoViaticoLargo,
    double? tasaAFP,
    double? tasaSalud,
    bool empresaAsumeLeyes = false,
    String tipoComision = 'empresa',
    double? porcentajeComisionPersonalizado,
    DateTime? fechaVencimientoLicencia,
    DateTime? fechaVencimientoCedula,
    required String adminUid,
    String? adminNombre,
    String? customDocId,
  }) async {
    final cleanEmpresa = idEmpresa.trim();
    if (cleanEmpresa.length < 3 || cleanEmpresa.length > 80) {
      throw ArgumentError('idEmpresa inválido para dar de alta al conductor.');
    }
    final cleanNombre = SecurityUtils.sanitizeText(nombre.trim());
    if (cleanNombre.length < 2) {
      throw ArgumentError('El nombre completo del conductor es obligatorio (mínimo 2 caracteres).');
    }

    // Bloque 3C: validar suscripción activa + tope elástico maxChoferes
    await _assertSubscriptionWritable(cleanEmpresa);
    await _assertDriverQuotaForNewActive(cleanEmpresa);

    String? formattedRut;
    final rawRut = (rut ?? '').trim();
    if (rawRut.isNotEmpty) {
      final rutErr = RutValidator.validateField(rawRut, required: false);
      if (rutErr != null) {
        throw ArgumentError(rutErr);
      }
      formattedRut = RutValidator.format(rawRut);
      await _assertUniqueDriverRut(
        idEmpresa: cleanEmpresa,
        canonicalRut: RutValidator.canonical(rawRut),
      );
    }

    final cleanEmail = SecurityUtils.sanitizeText((email ?? '').trim().toLowerCase());
    final cleanPatente = (patenteAsignada != null && patenteAsignada.trim().isNotEmpty)
        ? patenteAsignada.trim().toUpperCase()
        : null;
    final normalizedTipoComision = const ['empresa', 'porcentaje_personalizado', 'sin_comision']
            .contains(tipoComision)
        ? tipoComision
        : 'empresa';
    final normalizedCustomPct = normalizedTipoComision == 'porcentaje_personalizado'
        ? porcentajeComisionPersonalizado
        : null;
    final cleanLicenses = (licencias ?? const <String>[])
        .map((l) => l.trim().toUpperCase())
        .where((l) => l.isNotEmpty)
        .toSet()
        .toList();

    final docId = (customDocId != null && customDocId.trim().isNotEmpty)
        ? customDocId.trim()
        : buildPassiveDriverDocId(cleanEmpresa);
    final userRef = _db.collection('usuarios').doc(docId);
    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    final newDriver = UserModel(
      uid: docId,
      idEmpresa: cleanEmpresa,
      email: cleanEmail,
      nombre: cleanNombre,
      rol: 'CHOFER',
      rut: formattedRut,
      licencias: cleanLicenses.isNotEmpty ? cleanLicenses : null,
      sueldoBase: sueldoBase,
      tipoContrato: tipoContrato,
      montoViaticoLocal: montoViaticoLocal,
      montoViaticoLargo: montoViaticoLargo,
      tasaAFP: tasaAFP ?? 10.58,
      tasaSalud: tasaSalud ?? 7.0,
      baseImponible: CompanyConfigModel.baseImponibleLegal,
      empresaAsumeLeyes: empresaAsumeLeyes,
      configuracionPagos: const {
        'Gratificación': true,
        'Seguro Cesantía': true,
        'SIS': true,
        'Mutual': true,
        'AFP': true,
        'Salud': true,
      },
      patenteAsignada: cleanPatente,
      fechaVencimientoLicencia: fechaVencimientoLicencia,
      fechaVencimientoCedula: fechaVencimientoCedula,
      estadoLaboral: 'activo',
      tipoComision: normalizedTipoComision,
      porcentajeComisionPersonalizado: normalizedCustomPct,
      activo: true,
      isSuperAdminFlag: false,
      modoOperacion: UserModel.modoPasivoWeb,
      authUid: null,
    );

    final payload = newDriver.toMap();
    // Defensa explícita SEC-001: jamás escribir isSuperAdmin desde cliente
    payload.remove('isSuperAdmin');
    payload['createdAt'] = FieldValue.serverTimestamp();
    payload['creadoPorAdminUid'] = adminUid;

    final empRef = _db.collection('empresas').doc(cleanEmpresa);
    await _db.runTransaction<void>((tx) async {
      // TODAS las lecturas (tx.get) ANTES de cualquier escritura
      final existingSnap = await tx.get(userRef);
      final empSnap = await tx.get(empRef);
      if (existingSnap.exists) {
        throw StateError('Ya existe un registro de usuario con ID $docId.');
      }

      if (empSnap.exists && empSnap.data() != null) {
        final company = CompanyModel.fromMap(empSnap.data()!, empSnap.id);
        FleetQuotaService.assertSubscriptionWritable(company);
        final currentChoferes = company.choferesActivosCount ?? 0;
        FleetQuotaService.assertDriverTransitionAllowed(
          idEmpresa: cleanEmpresa,
          maxChoferes: company.effectiveMaxChoferes,
          currentCount: currentChoferes,
          requestedDelta: 1,
        );
        tx.update(empRef, {
          'choferesActivosCount': currentChoferes + 1,
          'quotaReleaseChoferId': null,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }

      tx.set(userRef, payload);
      tx.set(
        auditRef,
        _buildAuditPayload(
          id: auditId,
          idEmpresa: cleanEmpresa,
          adminUid: adminUid,
          adminNombre: adminNombre,
          accion: 'ALTA_CHOFER_PASIVO_WEB',
          coleccion: 'usuarios',
          documentoId: docId,
          detalles: {
            'nombre': cleanNombre,
            'rut': ?formattedRut,
            'modoOperacion': UserModel.modoPasivoWeb,
            'patenteAsignada': ?cleanPatente,
          },
        ),
      );
    });

    AdminCacheSyncBus.notify(
      idEmpresa: cleanEmpresa,
      topics: const {AdminCacheTopic.choferes},
    );
    return newDriver;
  }

  /// Todos los conductores operativos del padrón (`rol == 'CHOFER'` o `ADMIN`/`SUPER_ADMIN` con `esConductorActivo == true`).
  Stream<List<UserModel>> watchChoferes(String idEmpresa) {
    return _db
        .collection('usuarios')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .snapshots()
        .map((s) => s.docs
            .map((d) => UserModel.fromMap(d.data(), d.id))
            .where((u) => u.isDriverRosterMember)
            .toList());
  }

  /// Habilita o deshabilita el modo conductor operativo (`esConductorActivo`) en un `ADMIN` o `SUPER_ADMIN`
  /// mediante `WriteBatch` atómico sincronizando `empresas/{idEmpresa}.choferesActivosCount` (Bloque 4F).
  ///
  /// Reglas inquebrantables:
  /// - Jamás altera `rol` ni desactiva `activo` de la cuenta administrativa.
  /// - `CHOFER` jamás puede invocar esta operación; `ADMIN` jamás puede modificar a un `SUPER_ADMIN`.
  /// - Activar (`false → true`) consume +1 cupo y bloquea si `choferesActivosCount >= effectiveMaxChoferes`.
  /// - Desactivar (`true → false`) libera -1 cupo (piso 0) con prueba atómica `quotaReleaseChoferId`.
  Future<UserModel> setAdminOperationalDriverStatus({
    required String idEmpresa,
    required String targetUid,
    required bool enable,
    required UserModel actor,
  }) async {
    final cleanEmpresa = idEmpresa.trim();
    final cleanTargetUid = targetUid.trim();
    if (cleanEmpresa.isEmpty || cleanTargetUid.isEmpty) {
      throw ArgumentError('idEmpresa y targetUid son obligatorios.');
    }
    if (!actor.isAdminRole || !actor.isActiveAccount) {
      throw StateError('Solo un ADMIN o SUPER_ADMIN activo puede gestionar el modo conductor.');
    }
    if (!actor.isSuperAdmin && actor.idEmpresa.trim() != cleanEmpresa) {
      throw StateError('Acceso denegado: aislamiento multi-tenant.');
    }

    final userRef = _db.collection('usuarios').doc(cleanTargetUid);
    final empRef = _db.collection('empresas').doc(cleanEmpresa);
    final userSnap = await userRef.get();
    final empSnap = await empRef.get();

    if (!userSnap.exists || userSnap.data() == null) {
      throw StateError('El usuario $cleanTargetUid no existe.');
    }
    final target = UserModel.fromMap(userSnap.data()!, userSnap.id);
    if (target.idEmpresa.trim() != cleanEmpresa) {
      throw StateError('Acceso denegado: el usuario pertenece a otra empresa.');
    }
    if (!target.isAdminRole) {
      throw StateError('El interruptor de perfil dual aplica únicamente a cuentas ADMIN o SUPER_ADMIN.');
    }
    if (target.isSuperAdmin && !actor.isSuperAdmin) {
      throw StateError('Un ADMIN no puede modificar el perfil de un SUPER_ADMIN.');
    }
    if (enable && !target.isActiveAccount) {
      throw StateError('No se puede habilitar como conductor a una cuenta administrativa inactiva.');
    }
    if (target.esConductorActivo == enable) {
      return target;
    }

    CompanyModel? company;
    if (empSnap.exists && empSnap.data() != null) {
      company = CompanyModel.fromMap(empSnap.data()!, empSnap.id);
      if (!actor.isSuperAdmin) {
        FleetQuotaService.assertSubscriptionWritable(company);
      }
    }

    if (enable) {
      await _assertDriverQuotaForNewActive(cleanEmpresa);
      if (company != null) {
        final currentChoferes = company.choferesActivosCount ?? 0;
        FleetQuotaService.assertDriverTransitionAllowed(
          idEmpresa: cleanEmpresa,
          maxChoferes: company.effectiveMaxChoferes,
          currentCount: currentChoferes,
          requestedDelta: 1,
        );
      }
    }

    final batch = _db.batch();
    batch.update(userRef, {
      'esConductorActivo': enable,
    });

    if (company != null) {
      final currentChoferes = company.choferesActivosCount ?? 0;
      if (enable) {
        batch.update(empRef, {
          'choferesActivosCount': currentChoferes + 1,
          'quotaReleaseChoferId': null,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } else {
        final nextChoferes = currentChoferes > 0 ? currentChoferes - 1 : 0;
        batch.update(empRef, {
          'choferesActivosCount': nextChoferes,
          'quotaReleaseChoferId': cleanTargetUid,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
    }

    final auditId = const Uuid().v4();
    batch.set(
      _db.collection('auditoria').doc(auditId),
      _buildAuditPayload(
        id: auditId,
        idEmpresa: cleanEmpresa,
        adminUid: actor.uid,
        adminNombre: actor.nombre,
        accion: enable ? 'ACTIVAR_ADMIN_CONDUCTOR' : 'DESACTIVAR_ADMIN_CONDUCTOR',
        coleccion: 'usuarios',
        documentoId: cleanTargetUid,
        detalles: {
          'targetNombre': target.nombre,
          'targetRol': target.rol,
          'esConductorActivo': enable,
        },
      ),
    );

    await batch.commit();

    AdminCacheSyncBus.notify(
      idEmpresa: cleanEmpresa,
      topics: const {AdminCacheTopic.choferes, AdminCacheTopic.empresa},
    );
    return target.copyWith(esConductorActivo: enable);
  }

  /// Baja lógica segura de una cuenta `ADMIN`: si tenía `esConductorActivo == true`,
  /// apaga ambos flags y libera atómicamente `adminsActivosCount` y `choferesActivosCount`
  /// en el mismo `WriteBatch` para evitar contadores fantasma (Bloque 4F).
  Future<void> deactivateAdminAccountSafely({
    required String idEmpresa,
    required String targetAdminUid,
    required UserModel actor,
    String? motivo,
  }) async {
    final cleanEmpresa = idEmpresa.trim();
    final cleanTargetUid = targetAdminUid.trim();
    if (cleanEmpresa.isEmpty || cleanTargetUid.isEmpty) {
      throw ArgumentError('idEmpresa y targetAdminUid son obligatorios.');
    }
    if (!actor.isAdminRole || !actor.isActiveAccount) {
      throw StateError('Operación restringida a administradores activos.');
    }
    if (!actor.isSuperAdmin && actor.idEmpresa.trim() != cleanEmpresa) {
      throw StateError('Acceso denegado: aislamiento multi-tenant.');
    }

    final userRef = _db.collection('usuarios').doc(cleanTargetUid);
    final empRef = _db.collection('empresas').doc(cleanEmpresa);
    final userSnap = await userRef.get();
    final empSnap = await empRef.get();

    if (!userSnap.exists || userSnap.data() == null) {
      throw StateError('La cuenta $cleanTargetUid no existe.');
    }
    final target = UserModel.fromMap(userSnap.data()!, userSnap.id);
    if (target.idEmpresa.trim() != cleanEmpresa) {
      throw StateError('Acceso denegado: la cuenta pertenece a otra empresa.');
    }
    if (target.isSuperAdmin && !actor.isSuperAdmin) {
      throw StateError('Un ADMIN no puede desactivar a un SUPER_ADMIN.');
    }
    if (!target.isAdminRole) {
      throw StateError('Usa deactivateDriverSoftDelete para cuentas de rol CHOFER.');
    }

    final batch = _db.batch();
    batch.update(userRef, {
      'activo': false,
      'estadoLaboral': 'desvinculado',
      'esConductorActivo': false,
    });

    if (empSnap.exists && empSnap.data() != null && target.isActiveAccount) {
      final company = CompanyModel.fromMap(empSnap.data()!, empSnap.id);
      if (!actor.isSuperAdmin) {
        FleetQuotaService.assertSubscriptionWritable(company);
      }
      final empUpdates = <String, dynamic>{
        'updatedAt': FieldValue.serverTimestamp(),
      };
      if (target.rol == 'ADMIN') {
        final curAdmins = company.adminsActivosCount ?? 0;
        empUpdates['adminsActivosCount'] = curAdmins > 0 ? curAdmins - 1 : 0;
        empUpdates['quotaReleaseAdminId'] = cleanTargetUid;
      }
      if (target.esConductorActivo) {
        final curChoferes = company.choferesActivosCount ?? 0;
        empUpdates['choferesActivosCount'] = curChoferes > 0 ? curChoferes - 1 : 0;
        empUpdates['quotaReleaseChoferId'] = cleanTargetUid;
      }
      if (empUpdates.length > 1) {
        batch.update(empRef, empUpdates);
      }
    }

    final auditId = const Uuid().v4();
    batch.set(
      _db.collection('auditoria').doc(auditId),
      _buildAuditPayload(
        id: auditId,
        idEmpresa: cleanEmpresa,
        adminUid: actor.uid,
        adminNombre: actor.nombre,
        accion: 'BAJA_LOGICA_ADMIN',
        coleccion: 'usuarios',
        documentoId: cleanTargetUid,
        detalles: {
          'targetNombre': target.nombre,
          'liberoCupoConductor': target.esConductorActivo,
          if (motivo != null && motivo.trim().isNotEmpty) 'motivo': motivo.trim(),
        },
      ),
    );

    await batch.commit();
    AdminCacheSyncBus.notify(
      idEmpresa: cleanEmpresa,
      topics: const {AdminCacheTopic.choferes, AdminCacheTopic.empresa},
    );
  }

  /// Actualiza los datos extendidos de un conductor (CHOFER o perfil dual ADMIN/SUPER_ADMIN)
  /// preservando estrictamente la separación entre eje de autorización (`rol`/`activo`) y eje operativo,
  /// y sincronizando atómicamente `choferesActivosCount` ante activaciones o bajas de `CHOFER`.
  Future<void> updateChoferProfile(UserModel user, {UserModel? actor}) async {
    if (actor != null && (!actor.isAdminRole || !actor.isActiveAccount)) {
      throw StateError('Solo administradores activos pueden editar fichas de conductores.');
    }
    final cleanNombre = SecurityUtils.sanitizeText(user.nombre.trim());
    if (cleanNombre.length < 2) {
      throw ArgumentError('El nombre completo del conductor es obligatorio.');
    }

    final cleanEmpresa = user.idEmpresa.trim();
    if (cleanEmpresa.isNotEmpty && !(actor?.isSuperAdmin ?? false)) {
      await _assertSubscriptionWritable(cleanEmpresa);
    }

    final userRef = _db.collection('usuarios').doc(user.uid);
    final preSnap = await userRef.get();
    final existing = (preSnap.exists && preSnap.data() != null)
        ? UserModel.fromMap(preSnap.data()!, preSnap.id)
        : null;

    // Bloqueo de jerarquía y prevención de escalada de privilegios
    if (existing != null) {
      if (existing.isSuperAdmin && !(actor?.isSuperAdmin ?? false)) {
        throw StateError('Un ADMIN no puede modificar el perfil de un SUPER_ADMIN.');
      }
      if (!existing.isSuperAdmin && (user.rol == 'SUPER_ADMIN' || user.isSuperAdminFlag)) {
        throw StateError('No se permite elevar privilegios de un conductor a SUPER_ADMIN.');
      }
    } else if (user.rol == 'SUPER_ADMIN' || user.isSuperAdminFlag) {
      throw StateError('No se permite elevar privilegios de un conductor a SUPER_ADMIN.');
    }

    String? formattedRut;
    final rawRut = (user.rut ?? '').trim();
    if (rawRut.isNotEmpty) {
      final rutErr = RutValidator.validateField(rawRut, required: false);
      if (rutErr != null) {
        throw ArgumentError(rutErr);
      }
      formattedRut = RutValidator.format(rawRut);
      if (cleanEmpresa.isNotEmpty) {
        await _assertUniqueDriverRut(
          idEmpresa: cleanEmpresa,
          canonicalRut: RutValidator.canonical(rawRut),
          excludeUid: user.uid,
        );
      }
    }

    final bool isExistingAdmin = existing?.isAdminRole ?? user.isAdminRole;
    if (isExistingAdmin) {
      // Perfil Dual (`ADMIN` / `SUPER_ADMIN` operativo): jamas alterar `rol`, `isSuperAdmin`, `activo` ni `esConductorActivo` desde esta ficha.
      final safeEstadoLaboral = user.estadoLaboral.trim().toLowerCase() == 'desvinculado'
          ? (existing?.estadoLaboral ?? 'activo')
          : user.estadoLaboral;
      final sanitizedDual = user.copyWith(
        nombre: cleanNombre,
        rut: formattedRut,
        rol: existing?.rol ?? user.rol,
        activo: existing?.activo ?? user.activo,
        isSuperAdminFlag: existing?.isSuperAdminFlag ?? user.isSuperAdminFlag,
        esConductorActivo: existing?.esConductorActivo ?? user.esConductorActivo,
        estadoLaboral: safeEstadoLaboral,
      );
      final payload = sanitizedDual.toMap();
      if (formattedRut == null) {
        payload['rut'] = null;
      }
      payload.remove('isSuperAdmin');
      payload.remove('rol');
      payload.remove('activo');
      payload.remove('esConductorActivo');

      await userRef.update(payload);
      AdminCacheSyncBus.notify(
        idEmpresa: user.idEmpresa,
        topics: const {AdminCacheTopic.choferes},
      );
      return;
    }

    // Baja lógica coherente para rol CHOFER: activo == false -> estadoLaboral 'desvinculado'
    final normalizedEstadoLaboral = !user.activo
        ? 'desvinculado'
        : (user.estadoLaboral.trim().toLowerCase() == 'desvinculado'
            ? 'activo'
            : user.estadoLaboral);

    final sanitizedUser = user.copyWith(
      nombre: cleanNombre,
      rut: formattedRut,
      rol: 'CHOFER',
      estadoLaboral: normalizedEstadoLaboral,
      isSuperAdminFlag: false,
      esConductorActivo: false,
    );

    final payload = sanitizedUser.toMap();
    if (formattedRut == null) {
      payload['rut'] = null;
    }
    payload.remove('isSuperAdmin');

    if (cleanEmpresa.isEmpty) {
      await userRef.update(payload);
      AdminCacheSyncBus.notify(
        idEmpresa: user.idEmpresa,
        topics: const {AdminCacheTopic.choferes},
      );
      return;
    }

    final empRef = _db.collection('empresas').doc(cleanEmpresa);

    // Pre-chequeo de cuota incluyendo invitaciones pendientes si es reactivación
    final preActive = existing?.isOperationalDriver ?? true;
    if (!preActive && sanitizedUser.isOperationalDriver) {
      await _assertDriverQuotaForNewActive(cleanEmpresa);
    }

    await _db.runTransaction<void>((tx) async {
      // TODAS las lecturas (tx.get) ANTES de cualquier escritura
      final beforeSnap = await tx.get(userRef);
      final empSnap = await tx.get(empRef);

      final wasActive = beforeSnap.exists && beforeSnap.data() != null
          ? UserModel.fromMap(beforeSnap.data()!, beforeSnap.id).isOperationalDriver
          : true;
      final nowActive = sanitizedUser.isOperationalDriver;

      if (empSnap.exists && empSnap.data() != null) {
        final company = CompanyModel.fromMap(empSnap.data()!, empSnap.id);
        FleetQuotaService.assertSubscriptionWritable(company);

        if (!wasActive && nowActive) {
          final currentChoferes = company.choferesActivosCount ?? 0;
          FleetQuotaService.assertDriverTransitionAllowed(
            idEmpresa: cleanEmpresa,
            maxChoferes: company.effectiveMaxChoferes,
            currentCount: currentChoferes,
            requestedDelta: 1,
          );
          tx.update(empRef, {
            'choferesActivosCount': currentChoferes + 1,
            'quotaReleaseChoferId': null,
            'updatedAt': FieldValue.serverTimestamp(),
          });
        } else if (wasActive && !nowActive) {
          final currentChoferes = company.choferesActivosCount ?? 0;
          final nextChoferes = currentChoferes > 0 ? currentChoferes - 1 : 0;
          tx.update(empRef, {
            'choferesActivosCount': nextChoferes,
            'quotaReleaseChoferId': user.uid,
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      }

      tx.update(userRef, payload);
    });

    AdminCacheSyncBus.notify(
      idEmpresa: user.idEmpresa,
      topics: const {AdminCacheTopic.choferes, AdminCacheTopic.empresa},
    );
  }

  /// Baja lógica obligatoria de un conductor (`activo: false`, `estadoLaboral: 'desvinculado'`),
  /// liberando `choferesActivosCount` de forma atómica sin borrado físico del historial (Bloque 3C).
  Future<void> deactivateDriverSoftDelete({
    required String idEmpresa,
    required String driverUid,
    required String adminUid,
    String? adminNombre,
    String? motivo,
  }) async {
    final cleanEmpresa = idEmpresa.trim();
    final cleanDriverUid = driverUid.trim();
    final cleanAdminUid = adminUid.trim();
    if (cleanEmpresa.isEmpty || cleanDriverUid.isEmpty) {
      throw ArgumentError('idEmpresa y driverUid son obligatorios para desvincular un conductor.');
    }

    final userRef = _db.collection('usuarios').doc(cleanDriverUid);
    final empRef = _db.collection('empresas').doc(cleanEmpresa);
    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);

    await _db.runTransaction<void>((tx) async {
      final userSnap = await tx.get(userRef);
      final empSnap = await tx.get(empRef);
      if (!userSnap.exists || userSnap.data() == null) {
        throw StateError('El conductor $cleanDriverUid no existe.');
      }
      final driver = UserModel.fromMap(userSnap.data()!, userSnap.id);
      if (driver.idEmpresa.trim() != cleanEmpresa) {
        throw StateError('Acceso denegado: el conductor pertenece a otra empresa.');
      }
      if (driver.rol.trim().toUpperCase() != 'CHOFER') {
        throw StateError('Solo se puede aplicar baja lógica operativa sobre cuentas de rol CHOFER.');
      }

      if (empSnap.exists && empSnap.data() != null) {
        final company = CompanyModel.fromMap(empSnap.data()!, empSnap.id);
        FleetQuotaService.assertSubscriptionWritable(company);
        if (driver.isActiveAccount) {
          final currentChoferes = company.choferesActivosCount ?? 0;
          final nextChoferes = currentChoferes > 0 ? currentChoferes - 1 : 0;
          tx.update(empRef, {
            'choferesActivosCount': nextChoferes,
            'quotaReleaseChoferId': cleanDriverUid,
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      }

      tx.update(userRef, {
        'activo': false,
        'estadoLaboral': 'desvinculado',
      });
      tx.set(
        auditRef,
        _buildAuditPayload(
          id: auditId,
          idEmpresa: cleanEmpresa,
          adminUid: cleanAdminUid.isNotEmpty ? cleanAdminUid : 'admin',
          adminNombre: adminNombre,
          accion: 'BAJA_LOGICA_CONDUCTOR',
          coleccion: 'usuarios',
          documentoId: cleanDriverUid,
          detalles: {
            'nombre': driver.nombre,
            if (motivo != null && motivo.trim().isNotEmpty) 'motivo': motivo.trim(),
          },
        ),
      );
    });

    AdminCacheSyncBus.notify(
      idEmpresa: cleanEmpresa,
      topics: const {AdminCacheTopic.choferes, AdminCacheTopic.empresa},
    );
  }

  /// Obtiene todos los viajes hasta una fecha final (para cálculo de remanente acumulado)
  Future<List<TripModel>> getTripsUntil(String idEmpresa, DateTime until) async {
    final untilStr = until.toIso8601String();
    final snap = await _db
        .collection('viajes')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .where('startDate', isLessThan: untilStr)
        .get();
    return snap.docs.map((d) => TripModel.fromMap(d.data(), d.id)).toList();
  }

  /// Obtiene todos los gastos hasta una fecha final (para cálculo de remanente acumulado)
  Future<List<ExpenseModel>> getExpensesUntil(String idEmpresa, DateTime until) async {
    final untilStr = until.toIso8601String();
    final snap = await _db
        .collection('gastos')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .where('date', isLessThan: untilStr)
        .get();
    return snap.docs.map((d) => ExpenseModel.fromMap(d.data(), d.id)).toList();
  }

  // ─── CONFIGURACIÓN DE EMPRESA ──────────────────────────────────────────────

  /// Obtiene la configuración global de la empresa (Sueldo mínimo, Umbral KM, etc.)
  Stream<CompanyConfigModel?> watchCompanyConfig(String idEmpresa) {
    return _db
        .collection('configuraciones_empresa')
        .doc(idEmpresa)
        .snapshots()
        .map((doc) => doc.exists ? CompanyConfigModel.fromMap(doc.data()!, doc.id) : null);
  }

  /// Escucha los datos del tenant (`empresas/{idEmpresa}`: Razón Social y RUT) (`CNT-019`).
  Stream<CompanyModel?> watchCompany(String idEmpresa) {
    if (idEmpresa.isEmpty) return Stream.value(null);
    return _db
        .collection('empresas')
        .doc(idEmpresa)
        .snapshots()
        .map((doc) => (doc.exists && doc.data() != null)
            ? CompanyModel.fromMap(doc.data()!, doc.id)
            : null);
  }

  /// Obtiene puntualmente el documento del tenant (`empresas/{idEmpresa}`).
  Future<CompanyModel?> getCompany(String idEmpresa) async {
    if (idEmpresa.isEmpty) return null;
    final doc = await _db.collection('empresas').doc(idEmpresa).get();
    if (!doc.exists || doc.data() == null) return null;
    return CompanyModel.fromMap(doc.data()!, doc.id);
  }

  /// Actualiza los cupos contratados (`maxCamiones`, `maxSemirremolques`, `maxChoferes`)
  /// de una empresa (blindado en reglas exclusivamente para SUPER_ADMIN).
  Future<void> setCompanyMaxCamiones({
    required String idEmpresa,
    required int? maxCamiones,
    int? maxSemirremolques,
    int? maxChoferes,
    bool updateMaxSemirremolques = false,
    bool updateMaxChoferes = false,
  }) async {
    final cleanEmpresa = idEmpresa.trim();
    if (cleanEmpresa.isEmpty) {
      throw ArgumentError('idEmpresa obligatorio para actualizar cupos de empresa.');
    }
    if (maxCamiones != null && maxCamiones < 0) {
      throw ArgumentError('maxCamiones no puede ser negativo.');
    }
    if (maxSemirremolques != null && maxSemirremolques < 0) {
      throw ArgumentError('maxSemirremolques no puede ser negativo.');
    }
    if (maxChoferes != null && maxChoferes < 0) {
      throw ArgumentError('maxChoferes no puede ser negativo.');
    }
    final patch = <String, dynamic>{
      'maxCamiones': maxCamiones,
      if (updateMaxSemirremolques || maxSemirremolques != null)
        'maxSemirremolques': maxSemirremolques,
      if (updateMaxChoferes || maxChoferes != null) 'maxChoferes': maxChoferes,
      'updatedAt': FieldValue.serverTimestamp(),
    };
    await _db.collection('empresas').doc(cleanEmpresa).update(patch);
    AdminCacheSyncBus.notify(
      idEmpresa: cleanEmpresa,
      topics: const {AdminCacheTopic.empresa},
    );
  }

  /// Guarda o actualiza la configuración de la empresa.
  Future<void> updateCompanyConfig(CompanyConfigModel config) async {
    final payload = config.toMap();
    payload['updatedAt'] = FieldValue.serverTimestamp();
    await _db
        .collection('configuraciones_empresa')
        .doc(config.idEmpresa)
        .set(payload, SetOptions(merge: true));
    AdminCacheSyncBus.notify(
      idEmpresa: config.idEmpresa,
      topics: const {AdminCacheTopic.config},
    );
  }

  /// Sincroniza el historial de UTM en la configuración de la empresa.
  /// Fusiona los nuevos datos con los existentes para no perder registros antiguos.
  Future<void> syncUtmHistory(String idEmpresa, Map<String, double> newHistory) async {
    final docRef = _db.collection('configuraciones_empresa').doc(idEmpresa);
    final doc = await docRef.get();
    
    if (doc.exists) {
      final currentMap = Map<String, dynamic>.from(doc.data()?['utmHistory'] ?? {});
      // Fusionamos: nuevos datos sobreescriben o añaden a los actuales
      newHistory.forEach((key, value) {
        currentMap[key] = value;
      });
      
      await docRef.update({
        'utmHistory': currentMap,
        'utmUpdatedAt': FieldValue.serverTimestamp(),
      });
    } else {
      // Si no existe el doc, lo creamos solo con el historial (fallback raro)
      await docRef.set(
        {
          'utmHistory': newHistory,
          'utmUpdatedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );
    }
    AdminCacheSyncBus.notify(
      idEmpresa: idEmpresa,
      topics: const {AdminCacheTopic.config},
    );
  }

  /// Persiste de forma atómica por chunks (`WriteBatch <= 450` ops) e idempotente el
  /// plan de carga inicial Excel del tenant (`B09B`).
  ///
  /// - Valida estrictamente pertenencia al `idEmpresa` del Admin autenticado.
  /// - Usa IDs determinísticos para `vehiculos`, `usuarios` (choferes pasivos),
  ///   `clientes` y `gastosRecurrentes`, evitando duplicados al re-subir la plantilla.
  /// - Registra un único resumen en `auditoria` y encola recálculo contable si
  ///   se cargaron gastos fijos o parámetros tributarios.
  Future<TenantExcelCommitResult> commitTenantExcelImport({
    required String idEmpresa,
    required String adminUid,
    String? adminNombre,
    required TenantExcelImportPlan plan,
    String? fileName,
  }) async {
    final cleanEmpresa = idEmpresa.trim();
    final cleanAdminUid = adminUid.trim();
    if (cleanEmpresa.length < 3 || cleanEmpresa.length > 80) {
      throw ArgumentError('idEmpresa inválido para ejecutar la importación Excel.');
    }
    if (cleanAdminUid.isEmpty) {
      throw ArgumentError('UID de administrador obligatorio para auditar la importación.');
    }
    if (plan.idEmpresa.trim() != cleanEmpresa) {
      throw StateError(
        'El plan de importación pertenece a otra empresa (${plan.idEmpresa}) y fue bloqueado por aislamiento multi-tenant.',
      );
    }
    if (plan.hasFatalError) {
      throw StateError(plan.fatalError!);
    }
    if (!plan.hasImportableRecords) {
      return TenantExcelCommitResult(
        companyUpdated: false,
        vehiclesWritten: 0,
        passiveDriversWritten: 0,
        clientsWritten: 0,
        tariffRoutesWritten: 0,
        recurringExpensesWritten: 0,
        driversRequiringInvitation: plan.requierenInvitacion.length,
        batchesExecuted: 0,
      );
    }

    // Lectura previa de configuración actual para fusionar gastos recurrentes sin sobreescribir historial
    final configRef = _db.collection('configuraciones_empresa').doc(cleanEmpresa);
    final existingConfigSnap = await configRef.get();
    final baseConfig = (existingConfigSnap.exists && existingConfigSnap.data() != null)
        ? CompanyConfigModel.fromMap(existingConfigSnap.data()!, cleanEmpresa)
        : CompanyConfigModel.initialDefaults(idEmpresa: cleanEmpresa);

    final writeOps = <void Function(WriteBatch batch)>[];

    // 1) Patch de empresas/{idEmpresa}
    final patch = plan.empresaPatch;
    bool companyUpdated = false;
    if (patch != null && !patch.isEmpty) {
      final empUpdates = <String, dynamic>{
        if (patch.razonSocial != null) 'nombre': patch.razonSocial,
        if (patch.nombreFantasia != null) 'nombreFantasia': patch.nombreFantasia,
        if (patch.rut != null) 'rut': patch.rut,
        if (patch.giro != null) 'giro': patch.giro,
        if (patch.direccion != null) 'direccion': patch.direccion,
        if (patch.tipoOperacion != null) 'tipoOperacion': patch.tipoOperacion,
        'updatedAt': FieldValue.serverTimestamp(),
      };
      if (empUpdates.length > 1) {
        final empRef = _db.collection('empresas').doc(cleanEmpresa);
        writeOps.add((batch) => batch.set(empRef, empUpdates, SetOptions(merge: true)));
        companyUpdated = true;
      }
    }

    // 2) Patch de configuraciones_empresa/{idEmpresa} (datos emisor + fiscales + gastos fijos)
    final mergedExpensesById = <String, RecurringExpenseModel>{
      for (final g in baseConfig.gastosRecurrentes) g.id: g,
    };
    for (final imp in plan.recurringExpenses) {
      mergedExpensesById[imp.expense.id] = imp.expense;
    }
    final mergedExpenses = mergedExpensesById.values.toList();
    if (mergedExpenses.length > 100) {
      throw StateError(
        'El total de gastos fijos (${mergedExpenses.length}) supera el máximo de 100 registros por empresa.',
      );
    }

    if (companyUpdated || (patch != null && !patch.isEmpty) || plan.recurringExpenses.isNotEmpty) {
      var nextCatalog = baseConfig.effectiveFiscalCatalog;
      double? nextIepd = baseConfig.ley19764TramoConfigurado
          ? baseConfig.porcentajeRecuperacionIepd
          : null;
      bool nextLeyConfigured = baseConfig.ley19764TramoConfigurado;

      if (patch?.porcentajeRecuperacionIepd != null) {
        nextIepd = patch!.porcentajeRecuperacionIepd!;
        nextLeyConfigured = true;
        final bracketId = nextCatalog.findBracketIdByPercentage(nextIepd, DateTime.now());
        if (bracketId != null) {
          nextCatalog = nextCatalog.copyWith(selectedLey19764TramoId: bracketId);
        }
      }

      final nextExtras = Map<String, dynamic>.from(baseConfig.extras);
      if (patch?.tipoOperacion != null) {
        nextExtras['tipoOperacion'] = patch!.tipoOperacion;
      }

      final nextConfig = baseConfig.copyWith(
        emisorRazonSocial: patch?.razonSocial ?? baseConfig.emisorRazonSocial,
        emisorRut: patch?.rut ?? baseConfig.emisorRut,
        emisorGiro: patch?.giro ?? baseConfig.emisorGiro,
        emisorDireccion: patch?.direccion ?? baseConfig.emisorDireccion,
        emisorTelefono: patch?.telefono ?? baseConfig.emisorTelefono,
        emisorEmail: patch?.correoAdmin ?? baseConfig.emisorEmail,
        tasaPPM: patch?.tasaPpm ?? baseConfig.tasaPPM,
        porcentajeRecuperacionIepd: nextIepd,
        ley19764TramoConfigurado: nextLeyConfigured,
        parametrosFiscales: nextCatalog,
        viaticoDiaHabilBase: patch?.viaticoDiaHabil ?? baseConfig.viaticoDiaHabilBase,
        viaticoFestivoBase: patch?.viaticoFestivo ?? baseConfig.viaticoFestivoBase,
        gastosRecurrentes: mergedExpenses,
        onboardingCompletado: true,
        extras: nextExtras,
      );

      final cfgPayload = nextConfig.toMap();
      cfgPayload['updatedAt'] = FieldValue.serverTimestamp();
      writeOps.add((batch) => batch.set(configRef, cfgPayload, SetOptions(merge: true)));
      companyUpdated = true;
    }

    // 3) Vehículos (ID determinístico ${idEmpresa}_${PATENTE}) con validación de cupos maxCamiones y maxSemirremolques
    int projectedActiveVehicles = 0;
    int projectedActiveSemis = 0;
    final empRef = _db.collection('empresas').doc(cleanEmpresa);
    final empSnap = await empRef.get();
    final empData = empSnap.data();
    final maxCamiones = (empData?['maxCamiones'] as num?)?.toInt();
    final maxSemiOverride = (empData?['maxSemirremolques'] as num?)?.toInt();
    final effectiveMaxSemi = FleetQuotaService.resolveEffectiveMaxSemirremolques(
      maxCamiones: maxCamiones,
      maxSemirremolquesOverride: maxSemiOverride,
    );
    final effectiveMaxChoferes = FleetQuotaService.resolveEffectiveMaxChoferes(
      maxCamiones: maxCamiones,
      maxChoferesOverride: (empData?['maxChoferes'] as num?)?.toInt(),
    );

    final importNow = DateTime.now();
    if (plan.vehicles.isNotEmpty) {
      final existingVehSnap = await _db
          .collection('vehiculos')
          .where('idEmpresa', isEqualTo: cleanEmpresa)
          .get();
      final existingModels = existingVehSnap.docs
          .map((d) => VehicleModel.fromMap(d.data(), d.id))
          .toList();

      final existingActiveByDocId = <String, bool>{
        for (final doc in existingVehSnap.docs)
          doc.id: FleetQuotaService.mapCountsTowardMotorizedQuota(doc.data(), now: importNow),
      };
      final existingSemiByDocId = <String, bool>{
        for (final doc in existingVehSnap.docs)
          doc.id: FleetQuotaService.mapCountsTowardSemirremolqueQuota(doc.data()),
      };
      final currentActiveCount =
          existingActiveByDocId.values.where((isActive) => isActive).length;
      final currentSemiCount =
          existingSemiByDocId.values.where((isActive) => isActive).length;
      final simulatedActiveByDocId = Map<String, bool>.from(existingActiveByDocId);
      final simulatedSemiByDocId = Map<String, bool>.from(existingSemiByDocId);

      for (final v in plan.vehicles) {
        final plateValidation = AntiFraudGuardService.validatePlate(
          v.patente,
          patenteExtranjera: v.patenteExtranjera,
        );
        if (!plateValidation.isValid) {
          throw AntiFraudViolationException(
            code: AntiFraudCode.invalidPlateFormat,
            message: plateValidation.errorMessage!,
          );
        }
        final plate = plateValidation.normalizedPlate;
        final docId = TenantExcelImporterService.buildVehicleDocId(cleanEmpresa, plate);
        // Evitar duplicados contra vehículos existentes con docId distinto
        AntiFraudGuardService.assertValidUniquePlate(
          rawPlate: plate,
          existingTenantVehicles: existingModels,
          patenteExtranjera: v.patenteExtranjera,
          excludeVehicleId: docId,
        );
        simulatedActiveByDocId[docId] =
            FleetQuotaService.countsTowardMotorizedQuota(v, now: importNow);
        simulatedSemiByDocId[docId] =
            FleetQuotaService.countsTowardSemirremolqueQuota(v);
      }

      projectedActiveVehicles =
          simulatedActiveByDocId.values.where((isActive) => isActive).length;
      final motorDelta = projectedActiveVehicles - currentActiveCount;
      FleetQuotaService.assertTransitionAllowed(
        idEmpresa: cleanEmpresa,
        maxCamiones: maxCamiones,
        currentActiveCount: currentActiveCount,
        requestedDelta: motorDelta,
      );

      projectedActiveSemis =
          simulatedSemiByDocId.values.where((isActive) => isActive).length;
      final semiDelta = projectedActiveSemis - currentSemiCount;
      FleetQuotaService.assertSemirremolqueTransitionAllowed(
        idEmpresa: cleanEmpresa,
        maxSemirremolques: effectiveMaxSemi,
        currentActiveCount: currentSemiCount,
        requestedDelta: semiDelta,
      );

      if (empSnap.exists && (motorDelta != 0 || semiDelta != 0)) {
        writeOps.add((batch) => batch.update(empRef, {
              if (motorDelta != 0) 'camionesActivosCount': projectedActiveVehicles,
              if (semiDelta != 0) 'semirremolquesActivosCount': projectedActiveSemis,
              'quotaReleaseVehicleId': null,
              'updatedAt': FieldValue.serverTimestamp(),
            }));
      }
    }

    // Validar tope elástico de conductores (maxChoferes) antes de escribir choferes pasivos
    if (plan.passiveDrivers.isNotEmpty && effectiveMaxChoferes != null) {
      final existingDriversSnap = await _db
          .collection('usuarios')
          .where('idEmpresa', isEqualTo: cleanEmpresa)
          .get();
      final simulatedActiveDrivers = <String, bool>{
        for (final doc in existingDriversSnap.docs)
          doc.id: UserModel.fromMap(doc.data(), doc.id).isOperationalDriver,
      };
      final currentActiveDrivers =
          simulatedActiveDrivers.values.where((isActive) => isActive).length;
      for (final impDriver in plan.passiveDrivers) {
        final canonicalRut = RutValidator.canonical(impDriver.user.rut ?? '');
        final docId = buildPassiveDriverDocId(
          cleanEmpresa,
          randomSuffix: canonicalRut.isNotEmpty ? canonicalRut : impDriver.user.uid,
        );
        simulatedActiveDrivers[docId] = impDriver.user.isActiveAccount;
      }
      final projectedActiveDrivers =
          simulatedActiveDrivers.values.where((isActive) => isActive).length;
      FleetQuotaService.assertDriverTransitionAllowed(
        idEmpresa: cleanEmpresa,
        maxChoferes: effectiveMaxChoferes,
        currentCount: currentActiveDrivers,
        requestedDelta: projectedActiveDrivers - currentActiveDrivers,
      );
    }

    for (final v in plan.vehicles) {
      final plate = TenantExcelImporterService.normalizePlate(v.patente);
      final docId = TenantExcelImporterService.buildVehicleDocId(cleanEmpresa, plate);
      final scopedVehicle = v.copyWith(
        id: docId,
        idEmpresa: cleanEmpresa,
        patente: plate,
        creadoEn: v.creadoEn ?? importNow,
      );
      final vehRef = _db.collection('vehiculos').doc(docId);
      final payload = scopedVehicle.toMap();
      writeOps.add((batch) => batch.set(vehRef, payload, SetOptions(merge: true)));
    }

    // 4) Conductores SOLO WEB como Choferes Pasivos (nunca APP MÓVIL ni isSuperAdmin)
    for (final impDriver in plan.passiveDrivers) {
      final canonicalRut = RutValidator.canonical(impDriver.user.rut ?? '');
      final docId = buildPassiveDriverDocId(
        cleanEmpresa,
        randomSuffix: canonicalRut.isNotEmpty ? canonicalRut : impDriver.user.uid,
      );
      final scopedDriver = impDriver.user.copyWith(
        uid: docId,
        idEmpresa: cleanEmpresa,
        rol: 'CHOFER',
        modoOperacion: UserModel.modoPasivoWeb,
        clearAuthUid: true,
        isSuperAdminFlag: false,
      );
      final payload = scopedDriver.toMap();
      // Defensa SEC-001: jamás serializar isSuperAdmin
      payload.remove('isSuperAdmin');
      payload['creadoPorAdminUid'] = cleanAdminUid;
      payload['updatedAt'] = FieldValue.serverTimestamp();
      final userRef = _db.collection('usuarios').doc(docId);
      writeOps.add((batch) => batch.set(userRef, payload, SetOptions(merge: true)));
    }

    // 5) Clientes y Tarifario (ID determinístico por empresa y cliente)
    for (final c in plan.clients) {
      final docId = TenantExcelImporterService.buildClientDocId(cleanEmpresa, c.razonSocial);
      final scopedClient = c.copyWith(
        id: docId,
        idEmpresa: cleanEmpresa,
      );
      final payload = scopedClient.toMap();
      payload['updatedAt'] = FieldValue.serverTimestamp();
      final clientRef = _db.collection('clientes').doc(docId);
      writeOps.add((batch) => batch.set(clientRef, payload, SetOptions(merge: true)));
    }

    // 6) Registro único de auditoría
    final auditId = const Uuid().v4();
    final auditRef = _db.collection('auditoria').doc(auditId);
    final auditPayload = _buildAuditPayload(
      id: auditId,
      idEmpresa: cleanEmpresa,
      adminUid: cleanAdminUid,
      adminNombre: adminNombre,
      accion: 'IMPORTACION_EXCEL_CARGA_INICIAL',
      coleccion: 'empresas',
      documentoId: cleanEmpresa,
      detalles: {
        if (fileName != null && fileName.trim().isNotEmpty)
          'archivo': SecurityUtils.sanitizeText(fileName.trim()),
        'empresaActualizada': companyUpdated,
        'vehiculos': plan.vehicles.length,
        'conductoresPasivos': plan.passiveDrivers.length,
        'conductoresRequierenInvitacion': plan.requierenInvitacion.length,
        'clientes': plan.clients.length,
        'tramos': plan.totalTariffRoutes,
        'gastosFijos': plan.recurringExpenses.length,
        'erroresOmitidos': plan.errors.length,
      },
    );
    writeOps.add((batch) => batch.set(auditRef, auditPayload));

    // Ejecución estricta en chunks <= 450 operaciones por WriteBatch
    final chunks = TenantExcelImportPlan.chunkList(
      writeOps,
      chunkSize: TenantExcelImporterService.maxBatchOps,
    );
    for (final chunk in chunks) {
      final batch = _db.batch();
      for (final op in chunk) {
        op(batch);
      }
      await batch.commit();
    }

    if (plan.recurringExpenses.isNotEmpty || plan.hasFiscalConfigChanges) {
      final now = DateTime.now();
      await _queueHistoricalRecalcIfNeeded(cleanEmpresa, DateTime(now.year, now.month, 1));
    }
    AdminCacheSyncBus.notify(
      idEmpresa: cleanEmpresa,
      topics: const {
        AdminCacheTopic.empresa,
        AdminCacheTopic.config,
        AdminCacheTopic.vehiculos,
        AdminCacheTopic.choferes,
        AdminCacheTopic.clientes,
      },
    );

    return TenantExcelCommitResult(
      companyUpdated: companyUpdated,
      vehiclesWritten: plan.vehicles.length,
      passiveDriversWritten: plan.passiveDrivers.length,
      clientsWritten: plan.clients.length,
      tariffRoutesWritten: plan.totalTariffRoutes,
      recurringExpensesWritten: plan.recurringExpenses.length,
      driversRequiringInvitation: plan.requierenInvitacion.length,
      batchesExecuted: chunks.length,
    );
  }

  // ─── SOLICITUDES DE SERVICIO (IA Inbox) ───────────────────────────────────

  /// Busca el último viaje realizado en la misma ruta para sugerir una tarifa.
  Future<double?> getSuggestedRate(String idEmpresa, String origin, String destination) async {
    final snap = await _db
        .collection('viajes')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .where('origin', isEqualTo: origin)
        .where('destination', isEqualTo: destination)
        .orderBy('startDate', descending: true)
        .limit(1)
        .get();
    
    if (snap.docs.isEmpty) return null;
    return (snap.docs.first.data()['value'] as num?)?.toDouble();
  }

  // ─── COTIZACIONES ───────────────────────────────────────────────────────────

  Future<CotizacionModel> saveCotizacion(CotizacionModel cotizacion) async {
    final docRef = _db.collection('cotizaciones').doc(); 
    
    final year = DateTime.now().year;
    final counterRef = _db.collection('contadores').doc('cotizaciones_${cotizacion.idEmpresa}_$year');
    
    String assignedNum = '';

    await _db.runTransaction<void>((transaction) async {
      final counterDoc = await transaction.get(counterRef);
      int seq = 0;
      if (counterDoc.exists) {
        seq = (counterDoc.data()?['seq'] as num?)?.toInt() ?? 0;
      }
      final int newSeq = seq + 1;
      transaction.set(
          counterRef,
          {'seq': newSeq, 'idEmpresa': cotizacion.idEmpresa},
          SetOptions(merge: true),
      );

      assignedNum = 'COT-$year-${newSeq.toString().padLeft(3, '0')}';

      final updatedCotizacion = cotizacion.copyWith(
        id: docRef.id,
        numeroCotizacion: assignedNum,
      );

      final cotPayload = updatedCotizacion.toMap();
      cotPayload['createdAt'] = FieldValue.serverTimestamp();
      transaction.set(docRef, cotPayload);
    });

    AdminCacheSyncBus.notify(
      idEmpresa: cotizacion.idEmpresa,
      topics: const {AdminCacheTopic.cotizaciones},
    );
    return cotizacion.copyWith(id: docRef.id, numeroCotizacion: assignedNum);
  }

  Future<void> updateCotizacion(CotizacionModel cotizacion) async {
    // Preserve static fields by letting the backend override whatever is in the passed model 
    // with the existing static fields if needed, OR we can just do an update of specific fields.
    // However, the cleanest is to update the document with all fields from the model, but 
    // we should trust the presentation layer passed the original static fields in the model.
    // The user said: "Debe preservar explícitamente estos campos estaticos del documento original (no tomarlos del modelo que llega): createdAt, numeroCotizacion, creadoPor, idEmpresa."
    // So we fetch the existing doc, merge it into the new model, and then update.
    
    final docRef = _db.collection('cotizaciones').doc(cotizacion.id);
    final doc = await docRef.get();
    
    if (doc.exists) {
      final data = doc.data()!;
      final updatedData = cotizacion.toMap();
      
      // Preserve static fields
      updatedData['createdAt'] = data['createdAt'];
      updatedData['numeroCotizacion'] = data['numeroCotizacion'];
      updatedData['creadoPor'] = data['creadoPor'];
      updatedData['idEmpresa'] = data['idEmpresa'];
      updatedData['updatedAt'] = FieldValue.serverTimestamp();
      
      await docRef.update(updatedData);
      AdminCacheSyncBus.notify(
        idEmpresa: cotizacion.idEmpresa,
        topics: const {AdminCacheTopic.cotizaciones},
      );
    }
  }

  Future<void> softDeleteCotizacion(String id) async {
    await _db.collection('cotizaciones').doc(id).update({
      'eliminada': true,
      'updatedAt': FieldValue.serverTimestamp(),
    });
    AdminCacheSyncBus.notify(
      idEmpresa: '*',
      topics: const {AdminCacheTopic.cotizaciones},
    );
  }

  Future<void> updateCotizacionStatus(String id, String newStatus) async {
    await _db.collection('cotizaciones').doc(id).update({
      'estado': newStatus,
      'updatedAt': FieldValue.serverTimestamp(),
    });
    AdminCacheSyncBus.notify(
      idEmpresa: '*',
      topics: const {AdminCacheTopic.cotizaciones},
    );
  }

  /// Escucha cotizaciones recientes acotadas a [limit] documentos (`PRF-012`).
  /// Usa el índice `cotizaciones (idEmpresa ASC, createdAt DESC)`.
  /// El filtro `eliminada` se mantiene en Dart porque `(idEmpresa, eliminada, createdAt DESC)`
  /// no está declarado en `firestore.indexes.json` (además el historial muestra anuladas).
  Stream<List<CotizacionModel>> watchCotizaciones(String idEmpresa, {int limit = 50}) {
    return _db
        .collection('cotizaciones')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .orderBy('createdAt', descending: true)
        .limit(limit)
        .snapshots()
        .map((s) => s.docs.map((d) => CotizacionModel.fromMap(d.data(), d.id)).toList());
  }

  // ─── INFRAESTRUCTURA VIAL EN LOTES, DESPACHO, CLIENTES E INCIDENCIAS (PRF-013 / ARQ-015) ───

  /// Guarda masivamente puntos de infraestructura vial en lotes `WriteBatch` <= 450 ops (`PRF-013`).
  /// Retorna la cantidad de documentos escritos y el número de batches ejecutados.
  Future<({int written, int batches})> guardarPuntosBatch(
    List<PuntoInfraestructuraModel> puntos, {
    int chunkSize = 450,
  }) async {
    if (puntos.isEmpty) return (written: 0, batches: 0);
    final effectiveChunkSize = chunkSize.clamp(1, 450);
    int written = 0;
    int batches = 0;

    for (int i = 0; i < puntos.length; i += effectiveChunkSize) {
      final end = (i + effectiveChunkSize) > puntos.length
          ? puntos.length
          : (i + effectiveChunkSize);
      final batch = _db.batch();
      for (int j = i; j < end; j++) {
        final punto = puntos[j];
        if (punto.id.isEmpty) {
          final docRef = _db.collection('infraestructura_vial').doc();
          batch.set(docRef, punto.toMap());
        } else {
          final docRef = _db.collection('infraestructura_vial').doc(punto.id);
          batch.set(docRef, punto.toMap(), SetOptions(merge: true));
        }
        written++;
      }
      await batch.commit();
      batches++;
    }

    return (written: written, batches: batches);
  }

  /// Carga rutas oficiales de la empresa e infraestructura vial para cascada KM en Despacho (`ARQ-015`).
  /// Valida `idEmpresa` y encapsula consultas acotadas sin tocar Firestore directamente desde la UI.
  Future<({
    List<Map<String, dynamic>> officialRoutes,
    List<Map<String, dynamic>> infraestructuraPoints,
  })> getDispatchRouteSources(
    String idEmpresa, {
    int officialRoutesLimit = 60,
    int infraestructuraLimit = 200,
  }) async {
    final emp = idEmpresa.trim();
    if (emp.isEmpty) {
      throw ArgumentError('idEmpresa es obligatorio para consultar fuentes de despacho.');
    }

    List<Map<String, dynamic>> officialRoutes = [];
    List<Map<String, dynamic>> infraPoints = [];

    try {
      final snap = await _db
          .collection('rutas_oficiales')
          .where('idEmpresa', isEqualTo: emp)
          .limit(officialRoutesLimit)
          .get();
      officialRoutes = snap.docs.map((d) => d.data()).toList();
    } catch (_) {}

    try {
      final infraSnap = await _db
          .collection('infraestructura_vial')
          .limit(infraestructuraLimit)
          .get();
      infraPoints = infraSnap.docs
          .map((d) => <String, dynamic>{'id': d.id, ...d.data()})
          .toList();
      TripTollAuditService.seedSessionTollPlazas(
        DispatchTollEstimatorService.parseTollPlazasFromMaps(infraPoints),
      );
    } catch (_) {}

    return (
      officialRoutes: officialRoutes,
      infraestructuraPoints: infraPoints,
    );
  }

  /// Guarda o actualiza un cliente y su tarifario validando `idEmpresa` (`ARQ-015`).
  Future<String> saveClientTariff(ClientTariffModel client) async {
    final emp = client.idEmpresa.trim();
    if (emp.isEmpty) {
      throw ArgumentError('idEmpresa es obligatorio para guardar un cliente.');
    }
    final docId = client.id.trim().isEmpty ? const Uuid().v4() : client.id.trim();
    final normalized = client.copyWith(id: docId, idEmpresa: emp);
    await _db
        .collection('clientes')
        .doc(docId)
        .set(normalized.toMap(), SetOptions(merge: true));
    AdminCacheSyncBus.notify(
      idEmpresa: emp,
      topics: const {AdminCacheTopic.clientes},
    );
    return docId;
  }

  /// Elimina un cliente del tarifario validando pertenencia a [idEmpresa] (`ARQ-015`).
  Future<void> deleteClientTariff({
    required String idEmpresa,
    required String clientId,
  }) async {
    final emp = idEmpresa.trim();
    final id = clientId.trim();
    if (emp.isEmpty || id.isEmpty) {
      throw ArgumentError('idEmpresa y clientId son obligatorios para eliminar un cliente.');
    }
    final docRef = _db.collection('clientes').doc(id);
    final snap = await docRef.get();
    if (!snap.exists) return;
    final docEmp = (snap.data()?['idEmpresa'] ?? '').toString().trim();
    if (docEmp.isNotEmpty && docEmp != emp) {
      throw StateError('El cliente no pertenece a la empresa activa.');
    }
    await docRef.delete();
    AdminCacheSyncBus.notify(
      idEmpresa: emp,
      topics: const {AdminCacheTopic.clientes},
    );
  }

  /// Registra una incidencia de taller y, si está solucionada con costo > 0, crea el gasto
  /// asociado atómicamente en un `WriteBatch` y encola recálculo histórico F29 (`ARQ-015`, `CNT-008`).
  Future<String> createIncidenciaWithOptionalExpense({
    required IncidenciaModel incidencia,
    bool createExpenseIfSolved = true,
    String tipoDocumento = ExpenseModel.docFacturaAfecta,
  }) async {
    final emp = incidencia.idEmpresa.trim();
    if (emp.isEmpty) {
      throw ArgumentError('idEmpresa es obligatorio para registrar una incidencia.');
    }
    final docRef = _db.collection('incidencias').doc();
    final preparedInc = incidencia.copyWith(id: docRef.id, idEmpresa: emp);
    final costo = preparedInc.costoReparacion;
    final shouldCreateExpense =
        createExpenseIfSolved && costo != null && costo > 0 && preparedInc.estado == 'Solucionado';

    if (shouldCreateExpense) {
      final gastoRef = _db.collection('gastos').doc();
      final expenseDate = preparedInc.fechaResolucion ?? DateTime.now();
      final effectiveTipoDoc = ExpenseModel.tiposDocumentoValidos.contains(tipoDocumento)
          ? tipoDocumento
          : ExpenseModel.docFacturaAfecta;
      final tallerLabel =
          (preparedInc.tallerProveedor != null && preparedInc.tallerProveedor!.trim().isNotEmpty)
              ? preparedInc.tallerProveedor!.trim()
              : 'General';
      final expense = ExpenseModel(
        id: gastoRef.id,
        idEmpresa: emp,
        idChofer: preparedInc.idChofer,
        idJornada: 'ReporteAdmin',
        amount: costo,
        type: 'Mantención',
        date: expenseDate,
        description: '[Taller: $tallerLabel] ${preparedInc.descripcion}',
        status: 'Pagado',
        vehicleId: preparedInc.vehicleId,
        isExento: ExpenseModel.isExentoForTipoDocumento(effectiveTipoDoc),
        tipoDocumento: effectiveTipoDoc,
      );
      final batch = _db.batch();
      batch.set(docRef, preparedInc.toMap());
      batch.set(gastoRef, expense.toMap());
      await batch.commit();
      await _queueHistoricalRecalcIfNeeded(emp, expenseDate);
      AdminCacheSyncBus.notify(
        idEmpresa: emp,
        topics: const {AdminCacheTopic.incidencias, AdminCacheTopic.gastos},
        affectedDates: [expenseDate],
      );
    } else {
      await docRef.set(preparedInc.toMap());
      AdminCacheSyncBus.notify(
        idEmpresa: emp,
        topics: const {AdminCacheTopic.incidencias},
      );
    }

    return docRef.id;
  }

  // ─── LECTURAS .get() ACOTADAS E INCREMENTALES PARA SESIÓN WEB (BLOQUE 2) ───

  /// Obtiene viajes del mes con `.get()` acotado y marca `updatedAt` para merge incremental en RAM.
  /// Usa índice existente `viajes (idEmpresa ASC, startDate ASC)`.
  Future<List<TimestampRecord<TripModel>>> getMonthlyTripsRecords(
    String idEmpresa,
    DateTime month, {
    int limit = 600,
  }) async {
    final monthStart = DateTime(month.year, month.month, 1).toIso8601String();
    final monthEnd = DateTime(month.year, month.month + 1, 1).toIso8601String();
    final snap = await _db
        .collection('viajes')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .where('startDate', isGreaterThanOrEqualTo: monthStart)
        .where('startDate', isLessThan: monthEnd)
        .limit(limit)
        .get();
    return snap.docs.map((d) {
      final data = d.data();
      return (
        id: d.id,
        model: TripModel.fromMap(data, d.id),
        updatedAt: _extractRecordUpdatedAt(data),
      );
    }).toList();
  }

  /// Obtiene gastos del mes con `.get()` acotado y marca `updatedAt` para merge incremental en RAM.
  /// Usa índice existente `gastos (idEmpresa ASC, date ASC)`.
  Future<List<TimestampRecord<ExpenseModel>>> getMonthlyExpensesRecords(
    String idEmpresa,
    DateTime month, {
    int limit = 600,
  }) async {
    final monthStart = DateTime(month.year, month.month, 1).toIso8601String();
    final monthEnd = DateTime(month.year, month.month + 1, 1).toIso8601String();
    final snap = await _db
        .collection('gastos')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .where('date', isGreaterThanOrEqualTo: monthStart)
        .where('date', isLessThan: monthEnd)
        .limit(limit)
        .get();
    return snap.docs.map((d) {
      final data = d.data();
      return (
        id: d.id,
        model: ExpenseModel.fromMap(data, d.id),
        updatedAt: _extractRecordUpdatedAt(data),
      );
    }).toList();
  }

  /// Ventana acotada de gastos recientes (`days` días o incremental desde [sinceDate]).
  /// Usa índice existente `gastos (idEmpresa ASC, date ASC)`.
  Future<List<TimestampRecord<ExpenseModel>>> getRecentExpensesWindowRecords(
    String idEmpresa, {
    DateTime? sinceDate,
    int days = 90,
    int limit = 400,
  }) async {
    final cutoff = (sinceDate ?? DateTime.now().subtract(Duration(days: days))).toIso8601String();
    final snap = await _db
        .collection('gastos')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .where('date', isGreaterThanOrEqualTo: cutoff)
        .limit(limit)
        .get();
    final list = snap.docs.map((d) {
      final data = d.data();
      return (
        id: d.id,
        model: ExpenseModel.fromMap(data, d.id),
        updatedAt: _extractRecordUpdatedAt(data),
      );
    }).toList()
      ..sort((a, b) => b.model.date.compareTo(a.model.date));
    return list;
  }

  /// Obtiene jornadas del mes con `.get()` acotado.
  /// Usa índice existente `jornadas (idEmpresa ASC, startTime ASC)`.
  Future<List<TimestampRecord<ShiftModel>>> getMonthlyShiftsRecords(
    String idEmpresa,
    DateTime month, {
    int limit = 400,
  }) async {
    final monthStart = DateTime(month.year, month.month, 1).toIso8601String();
    final monthEnd = DateTime(month.year, month.month + 1, 1).toIso8601String();
    final snap = await _db
        .collection('jornadas')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .where('startTime', isGreaterThanOrEqualTo: monthStart)
        .where('startTime', isLessThan: monthEnd)
        .limit(limit)
        .get();
    return snap.docs.map((d) {
      final data = d.data();
      return (
        id: d.id,
        model: ShiftModel.fromMap(data, d.id),
        updatedAt: _extractRecordUpdatedAt(data),
      );
    }).toList();
  }

  /// Snapshot único de vehículos de la empresa (`.get()` acotado).
  Future<List<VehicleModel>> getVehiclesOnce(
    String idEmpresa, {
    int limit = 300,
  }) async {
    final snap = await _db
        .collection('vehiculos')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .limit(limit)
        .get();
    return snap.docs.map((d) => VehicleModel.fromMap(d.data(), d.id)).toList();
  }

  /// Snapshot único de todos los usuarios de la empresa (`.get()` acotado por `idEmpresa`, 0 índices nuevos).
  Future<List<UserModel>> getCompanyUsersOnce(
    String idEmpresa, {
    int limit = 300,
  }) async {
    final snap = await _db
        .collection('usuarios')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .limit(limit)
        .get();
    return snap.docs.map((d) => UserModel.fromMap(d.data(), d.id)).toList();
  }

  /// Snapshot único del padrón de conductores (`CHOFER` + `ADMIN`/`SUPER_ADMIN` con `esConductorActivo == true`).
  Future<List<UserModel>> getChoferesOnce(
    String idEmpresa, {
    int limit = 300,
  }) async {
    final users = await getCompanyUsersOnce(idEmpresa, limit: limit);
    return users.where((u) => u.isDriverRosterMember).toList();
  }

  /// Snapshot único de configuración de empresa (`configuraciones_empresa/{idEmpresa}`).
  Future<CompanyConfigModel?> getCompanyConfigOnce(String idEmpresa) async {
    final doc = await _db.collection('configuraciones_empresa').doc(idEmpresa).get();
    if (!doc.exists || doc.data() == null) return null;
    return CompanyConfigModel.fromMap(doc.data()!, doc.id);
  }

  /// Snapshot único de cierres mensuales materializados (normalizados sin `_lock_*`).
  Future<Map<String, CierreMensualModel>> getCierresMensualesOnce(String idEmpresa) async {
    final snap = await _db
        .collection('cierres_mensuales')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .get();
    return CierreMensualService.normalizeCierresDocs(
      snap.docs.map((d) => MapEntry(d.id, d.data())),
    );
  }

  /// Snapshot único de clientes y tarifario (`.get()` acotado, ordenado por razón social).
  Future<List<ClientTariffModel>> getClientTariffsOnce(
    String idEmpresa, {
    int limit = 500,
  }) async {
    final snap = await _db
        .collection('clientes')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .limit(limit)
        .get();
    return snap.docs
        .map((d) => ClientTariffModel.fromMap(d.data(), d.id))
        .toList()
      ..sort((a, b) => a.razonSocial.toLowerCase().compareTo(b.razonSocial.toLowerCase()));
  }

  /// Obtiene rendiciones de viáticos acotadas o incrementales por `creadoEn`.
  /// Usa índice existente `viaticos (idEmpresa ASC, creadoEn DESC)`.
  Future<List<TimestampRecord<ViaticoModel>>> getViaticosRecords(
    String idEmpresa, {
    String? createdAfterIso,
    int limit = 200,
  }) async {
    Query<Map<String, dynamic>> query = _db
        .collection('viaticos')
        .where('idEmpresa', isEqualTo: idEmpresa);
    if (createdAfterIso != null && createdAfterIso.isNotEmpty) {
      query = query.where('creadoEn', isGreaterThan: createdAfterIso);
    }
    final snap = await query
        .orderBy('creadoEn', descending: true)
        .limit(limit)
        .get();
    return snap.docs.map((d) {
      final data = d.data();
      return (
        id: d.id,
        model: ViaticoModel.fromMap(data, d.id),
        updatedAt: _extractRecordUpdatedAt(data),
      );
    }).toList();
  }

  /// Consulta ligera de solo igualdad para viáticos pendientes (sin índice compuesto).
  Future<List<TimestampRecord<ViaticoModel>>> getPendingViaticosRecords(
    String idEmpresa, {
    int limit = 100,
  }) async {
    final snap = await _db
        .collection('viaticos')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .where('estado', isEqualTo: 'pendiente')
        .limit(limit)
        .get();
    return snap.docs.map((d) {
      final data = d.data();
      return (
        id: d.id,
        model: ViaticoModel.fromMap(data, d.id),
        updatedAt: _extractRecordUpdatedAt(data),
      );
    }).toList();
  }

  /// Obtiene incidencias acotadas o incrementales por `fecha`.
  /// Usa índice existente `incidencias (idEmpresa ASC, fecha DESC)`.
  Future<List<TimestampRecord<IncidenciaModel>>> getIncidenciasRecords(
    String idEmpresa, {
    Timestamp? sinceFecha,
    int limit = 200,
  }) async {
    Query<Map<String, dynamic>> query = _db
        .collection('incidencias')
        .where('idEmpresa', isEqualTo: idEmpresa);
    if (sinceFecha != null) {
      query = query.where('fecha', isGreaterThanOrEqualTo: sinceFecha);
    }
    final snap = await query
        .orderBy('fecha', descending: true)
        .limit(limit)
        .get();
    return snap.docs.map((d) {
      final data = d.data();
      return (
        id: d.id,
        model: IncidenciaModel.fromMap(data, d.id),
        updatedAt: _extractRecordUpdatedAt(data),
      );
    }).toList();
  }

  /// Obtiene liquidaciones acotadas del mes indicado.
  /// Usa índice existente `liquidaciones (idEmpresa ASC, fechaCreacion ASC)`.
  Future<List<TimestampRecord<LiquidacionModel>>> getLiquidacionesRecords(
    String idEmpresa, {
    DateTime? month,
    int limit = 300,
  }) async {
    Query<Map<String, dynamic>> query = _db
        .collection('liquidaciones')
        .where('idEmpresa', isEqualTo: idEmpresa);
    if (month != null) {
      final start = Timestamp.fromDate(DateTime(month.year, month.month, 1));
      final end = Timestamp.fromDate(DateTime(month.year, month.month + 1, 1));
      query = query
          .where('fechaCreacion', isGreaterThanOrEqualTo: start)
          .where('fechaCreacion', isLessThan: end);
    }
    final snap = await query.limit(limit).get();
    final list = snap.docs.map((d) {
      final data = d.data();
      return (
        id: d.id,
        model: LiquidacionModel.fromMap(data, d.id),
        updatedAt: _extractRecordUpdatedAt(data),
      );
    }).toList()
      ..sort((a, b) => b.model.fechaCreacion.compareTo(a.model.fechaCreacion));
    return list;
  }

  /// Obtiene cotizaciones recientes acotadas o incrementales por `createdAt`.
  /// Usa índice existente `cotizaciones (idEmpresa ASC, createdAt DESC)`.
  Future<List<TimestampRecord<CotizacionModel>>> getCotizacionesRecords(
    String idEmpresa, {
    Timestamp? createdAfter,
    int limit = 50,
  }) async {
    Query<Map<String, dynamic>> query = _db
        .collection('cotizaciones')
        .where('idEmpresa', isEqualTo: idEmpresa);
    if (createdAfter != null) {
      query = query.where('createdAt', isGreaterThan: createdAfter);
    }
    final snap = await query
        .orderBy('createdAt', descending: true)
        .limit(limit)
        .get();
    return snap.docs.map((d) {
      final data = d.data();
      return (
        id: d.id,
        model: CotizacionModel.fromMap(data, d.id),
        updatedAt: _extractRecordUpdatedAt(data),
      );
    }).toList();
  }

  /// Obtiene invitaciones recientes acotadas o incrementales por `creadaEn`.
  /// Usa índice existente `invitaciones (idEmpresa ASC, creadaEn DESC)`.
  Future<List<TimestampRecord<InvitationModel>>> getInvitationCodesRecords(
    String idEmpresa, {
    String? createdAfterIso,
    int limit = 30,
  }) async {
    Query<Map<String, dynamic>> query = _db
        .collection('invitaciones')
        .where('idEmpresa', isEqualTo: idEmpresa);
    if (createdAfterIso != null && createdAfterIso.isNotEmpty) {
      query = query.where('creadaEn', isGreaterThan: createdAfterIso);
    }
    final snap = await query
        .orderBy('creadaEn', descending: true)
        .limit(limit)
        .get();
    return snap.docs.map((d) {
      final data = d.data();
      return (
        id: d.id,
        model: InvitationModel.fromMap(data, d.id),
        updatedAt: _extractRecordUpdatedAt(data),
      );
    }).toList();
  }

  /// Obtiene anuncios masivos del panel Web con `.get()` acotado o incremental por `createdAt`.
  /// Usa índice existente `mensajes (channelType ASC, createdAt DESC)`.
  Future<List<FleetMessageModel>> getFleetAnnouncementsOnce(
    String idEmpresa, {
    Timestamp? createdAfter,
    int limit = 40,
  }) async {
    final cleanCompany = idEmpresa.trim();
    if (cleanCompany.isEmpty) return const <FleetMessageModel>[];
    Query<Map<String, dynamic>> query = _db
        .collection('empresas')
        .doc(cleanCompany)
        .collection('mensajes')
        .where('channelType', isEqualTo: 'announcements');
    if (createdAfter != null) {
      query = query.where('createdAt', isGreaterThan: createdAfter);
    }
    final snap = await query
        .orderBy('createdAt', descending: true)
        .limit(limit)
        .get();
    return snap.docs.map((d) => FleetMessageModel.fromFirestore(d)).toList();
  }
}
