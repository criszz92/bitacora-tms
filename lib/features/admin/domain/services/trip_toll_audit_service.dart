import 'dart:math' as math;
import 'package:latlong2/latlong.dart';
import '../../../../core/utils/road_infrastructure_detector.dart';
import '../../../../core/utils/route_live_monitor.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../trips/data/repositories/trip_repository.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../models/infraestructura_vial_model.dart';
import 'dispatch_toll_estimator_service.dart';
import 'modogps_service.dart';

/// Origen auditable de un ítem en el desglose de peajes de un viaje.
enum TripTollEntrySource {
  registeredExpense,
  gpsDetectedUnregistered,
}

/// Cruce de plaza de peaje detectado localmente sobre la traza GPS histórica (`GpsHistoricalTrip`).
class GpsDetectedTollPass {
  final PuntoInfraestructuraModel peaje;
  final DateTime passTime;
  final double distanceMeters;
  final double amount;

  const GpsDetectedTollPass({
    required this.peaje,
    required this.passTime,
    required this.distanceMeters,
    required this.amount,
  });
}

/// Ítem individual del desglose auditable de peajes mostrado en Editar Viaje (Bloque 4C).
class TripTollBreakdownItem {
  final String key;
  final String plazaName;
  final double amount;
  final DateTime timestamp;
  final TripTollEntrySource source;
  final String? expenseId;
  final String? peajeFingerprint;
  final String? sentido;
  final double? distanceMeters;
  final bool isManualAdjustment;
  final ExpenseModel? expense;
  final GpsDetectedTollPass? gpsPass;

  const TripTollBreakdownItem({
    required this.key,
    required this.plazaName,
    required this.amount,
    required this.timestamp,
    required this.source,
    this.expenseId,
    this.peajeFingerprint,
    this.sentido,
    this.distanceMeters,
    this.isManualAdjustment = false,
    this.expense,
    this.gpsPass,
  });

  bool get isRegistered => source == TripTollEntrySource.registeredExpense;
  bool get isGpsUnregistered => source == TripTollEntrySource.gpsDetectedUnregistered;
}

/// Resumen auditable consolidado de peajes de un viaje (0 lecturas Firestore extra).
class TripTollSummary {
  final List<ExpenseModel> registeredExpenses;
  final List<GpsDetectedTollPass> gpsUnregisteredPasses;
  final List<TripTollBreakdownItem> items;
  final double registeredTotal;
  final double gpsUnregisteredTotal;
  final bool hasManualAdjustment;

  const TripTollSummary({
    this.registeredExpenses = const [],
    this.gpsUnregisteredPasses = const [],
    this.items = const [],
    this.registeredTotal = 0.0,
    this.gpsUnregisteredTotal = 0.0,
    this.hasManualAdjustment = false,
  });

  static const TripTollSummary empty = TripTollSummary();

  int get registeredCount => registeredExpenses.length;
  int get gpsDetectedOnlyCount => gpsUnregisteredPasses.length;
  int get totalPassCount => items.length;
  bool get hasAnyTolls => items.isNotEmpty;
  double get combinedWithGpsTotal => registeredTotal + gpsUnregisteredTotal;
}

/// Plan determinista de sincronización sobre la colección `gastos` (`type == 'Peaje'`).
/// Garantiza que cada documento escrito cumple `amount > 0`, `isExento == true`,
/// `tipoDocumento == COMPROBANTE_PEAJE`, `vehicleId = patente` y `vehicleDocId = canónico`.
class TripTollSyncPlan {
  final List<ExpenseModel> toCreate;
  final List<ExpenseModel> toUpdate;
  final List<String> toDeleteIds;
  final double resultingTotal;

  const TripTollSyncPlan({
    this.toCreate = const [],
    this.toUpdate = const [],
    this.toDeleteIds = const [],
    this.resultingTotal = 0.0,
  });

  bool get hasChanges =>
      toCreate.isNotEmpty || toUpdate.isNotEmpty || toDeleteIds.isNotEmpty;

  factory TripTollSyncPlan.noOp({required double resultingTotal}) =>
      TripTollSyncPlan(resultingTotal: resultingTotal);
}

/// Servicio puro API-First para auditar, cruzar geométricamente con `GpsHistoricalTrip`
/// y reconciliar ajustes manuales de peajes en el modal **Editar Viaje** (Ola 2 · Bloque 4C).
///
/// Disciplina Spark:
/// - **0 lecturas Firestore extra**: reutiliza `monthlyExpensesProvider` ya en memoria y
///   el catálogo de peajes en caché de sesión cuando esté disponible.
/// - Jamás contamina `TripModel.value` / `extraCostos` / `sobreEstadia` (preserva Ziyu y Liquidaciones).
class TripTollAuditService {
  static const String manualAdjustmentIdPrefix = 'EXP-TOLL-ADJ-';
  static const String manualAdjustmentFingerprintPrefix = 'manual_adj_';

  /// Caché ligera en memoria de sesión (poblada pasivamente por Despacho / Torre / Infraestructura).
  static List<PuntoInfraestructuraModel> _sessionCachedTollPlazas = const [];

  static List<PuntoInfraestructuraModel> get sessionCachedTollPlazas =>
      _sessionCachedTollPlazas;

  static void seedSessionTollPlazas(Iterable<PuntoInfraestructuraModel> plazas) {
    final active = plazas
        .where((p) => p.activo && p.tipo == TipoPuntoInfraestructura.peaje)
        .toList(growable: false);
    if (active.isNotEmpty) {
      _sessionCachedTollPlazas = active;
    }
  }

  static void clearSessionTollPlazasCache() {
    _sessionCachedTollPlazas = const [];
  }

  /// Determina si un gasto de `monthlyExpensesProvider` corresponde a un peaje del viaje [tripId].
  static bool isTripTollExpense(ExpenseModel expense, String tripId) {
    final cleanTripId = tripId.trim();
    if (cleanTripId.isEmpty) return false;
    if ((expense.tripId ?? '').trim() != cleanTripId) return false;
    final typeLower = expense.type.trim().toLowerCase();
    return typeLower == 'peaje' ||
        expense.effectiveTipoDocumento == ExpenseModel.docComprobantePeaje;
  }

  /// Determina si un gasto es el documento determinista de ajuste manual Web de [tripId].
  static bool isManualAdjustmentExpense(ExpenseModel expense, String tripId) {
    final cleanTripId = tripId.trim();
    if (cleanTripId.isEmpty) return false;
    return expense.id == '$manualAdjustmentIdPrefix$cleanTripId' ||
        (expense.peajeFingerprint ?? '').trim() ==
            '$manualAdjustmentFingerprintPrefix$cleanTripId';
  }

  /// Limpia prefijos repetitivos ("Peaje:", "Peaje -") para presentar un nombre legible de plaza.
  static String cleanPlazaLabel(String rawDescription) {
    final trimmed = rawDescription.trim();
    if (trimmed.isEmpty) return 'Peaje registrado';
    final withoutPrefix = trimmed.replaceFirst(
      RegExp(r'^peaje\s*[:\-]\s*', caseSensitive: false),
      '',
    );
    return withoutPrefix.trim().isEmpty ? trimmed : withoutPrefix.trim();
  }

  /// Filtra en memoria los gastos de peaje ya registrados para [tripId], ordenados cronológicamente.
  static List<ExpenseModel> filterRegisteredTollsForTrip(
    List<ExpenseModel> monthlyExpenses,
    String tripId,
  ) {
    final matched = monthlyExpenses
        .where((e) => isTripTollExpense(e, tripId))
        .toList();
    matched.sort((a, b) => a.date.compareTo(b.date));
    return matched;
  }

  /// Cruce geométrico 100% local sobre la traza de [hTrip] contra [tollPlazas], con paridad
  /// exacta de reglas respecto a Cabina (`EndTripDialog`) y Despacho (`DispatchTollEstimatorService`):
  /// pre-filtro bounding-box O(1), distancia a segmento, concordancia de sentido, ventana anti-rebote
  /// de 20 min (soporta ida/vuelta) y desempate *Nearest Gate* (< 180 s).
  static List<GpsDetectedTollPass> detectGpsTollPasses({
    required GpsHistoricalTrip hTrip,
    required List<PuntoInfraestructuraModel> tollPlazas,
    VehicleModel? vehicle,
    int reTriggerMinMinutes = 20,
    int nearestGateWindowSeconds = 180,
  }) {
    if (hTrip.points.length < 2 || tollPlazas.isEmpty) {
      return const [];
    }

    final activeTolls = tollPlazas
        .where((p) => p.activo && p.tipo == TipoPuntoInfraestructura.peaje)
        .toList();
    if (activeTolls.isEmpty) return const [];

    final candidatePasses = <GpsDetectedTollPass>[];

    for (final peaje in activeTolls) {
      final subLower = peaje.subtipo.toLowerCase();
      final isLateral = subLower.contains('lateral') ||
          subLower.contains('ramal') ||
          subLower.contains('salida');
      final baseRadius = RoadInfrastructureDetector.getOptimalDetectionRadius(
        tipoCode: peaje.tipo.code,
        subtipo: peaje.subtipo,
        radioConfigurado: peaje.radioMetros,
      );
      final maxRadius = isLateral
          ? math.max(baseRadius, 45.0)
          : math.max(baseRadius, 120.0);

      DateTime? lastDetectionTime;
      double minDistanceInPass = double.infinity;
      DateTime bestPointTime = hTrip.startTime;

      for (int ptIdx = 0; ptIdx < hTrip.points.length; ptIdx++) {
        final pt = hTrip.points[ptIdx];
        final LatLng segStart =
            ptIdx > 0 ? hTrip.points[ptIdx - 1].position : pt.position;
        final LatLng segEnd = pt.position;

        if (!RouteLiveMonitorEngine.isInsideBoundingBox(
          pointLat: peaje.lat,
          pointLng: peaje.lng,
          segStart: segStart,
          segEnd: segEnd,
          deltaDeg: 0.015,
        )) {
          continue;
        }

        final distM = ptIdx > 0
            ? RoadInfrastructureDetector.calculateDistanceToSegmentMeters(
                peaje.position,
                segStart,
                segEnd,
              )
            : RoadInfrastructureDetector.calculateDistanceMeters(
                peaje.position,
                pt.position,
              );

        if (distM > maxRadius) continue;

        double? ptBearing;
        for (int back = ptIdx - 1; back >= 0; back--) {
          final prevPt = hTrip.points[back];
          if (RoadInfrastructureDetector.calculateDistanceMeters(
                  prevPt.position, pt.position) >=
              15.0) {
            ptBearing = RoadInfrastructureDetector.calculateBearing(
              prevPt.position,
              pt.position,
            );
            break;
          }
        }
        if (ptBearing == null && ptIdx < hTrip.points.length - 1) {
          for (int fwd = ptIdx + 1; fwd < hTrip.points.length; fwd++) {
            final nextPt = hTrip.points[fwd];
            if (RoadInfrastructureDetector.calculateDistanceMeters(
                    pt.position, nextPt.position) >=
                15.0) {
              ptBearing = RoadInfrastructureDetector.calculateBearing(
                pt.position,
                nextPt.position,
              );
              break;
            }
          }
        }

        if (!RoadInfrastructureDetector.matchesDirection(
          truckHeading: ptBearing,
          sentidoPunto: peaje.sentido,
        )) {
          continue;
        }

        if (lastDetectionTime == null ||
            pt.timestamp.difference(lastDetectionTime).inMinutes.abs() >
                reTriggerMinMinutes) {
          if (lastDetectionTime != null && minDistanceInPass < double.infinity) {
            candidatePasses.add(
              GpsDetectedTollPass(
                peaje: peaje,
                passTime: bestPointTime,
                distanceMeters: minDistanceInPass,
                amount: DispatchTollEstimatorService.resolveTarifaForVehicle(
                  peaje,
                  vehicle,
                ),
              ),
            );
          }
          lastDetectionTime = pt.timestamp;
          minDistanceInPass = distM;
          bestPointTime = pt.timestamp;
        } else if (distM < minDistanceInPass) {
          minDistanceInPass = distM;
          bestPointTime = pt.timestamp;
        }
      }

      if (lastDetectionTime != null && minDistanceInPass < double.infinity) {
        candidatePasses.add(
          GpsDetectedTollPass(
            peaje: peaje,
            passTime: bestPointTime,
            distanceMeters: minDistanceInPass,
            amount: DispatchTollEstimatorService.resolveTarifaForVehicle(
              peaje,
              vehicle,
            ),
          ),
        );
      }
    }

    if (candidatePasses.isEmpty) return const [];

    candidatePasses.sort((a, b) => a.passTime.compareTo(b.passTime));

    final resolved = <GpsDetectedTollPass>[];
    for (final cand in candidatePasses) {
      final conflictingIdx = resolved.indexWhere((existing) {
        final diffSec =
            cand.passTime.difference(existing.passTime).inSeconds.abs();
        return diffSec < nearestGateWindowSeconds;
      });
      if (conflictingIdx >= 0) {
        if (cand.distanceMeters < resolved[conflictingIdx].distanceMeters) {
          resolved[conflictingIdx] = cand;
        }
      } else {
        resolved.add(cand);
      }
    }

    resolved.sort((a, b) => a.passTime.compareTo(b.passTime));
    return resolved;
  }

  /// Construye el resumen auditable de peajes del viaje combinando los gastos ya cargados en
  /// [monthlyExpenses] con el cruce geométrico local sobre [gpsTrip] (deduplicado 1-a-1).
  static TripTollSummary buildAuditSummary({
    required TripModel trip,
    required List<ExpenseModel> monthlyExpenses,
    GpsHistoricalTrip? gpsTrip,
    List<PuntoInfraestructuraModel> tollPlazas = const [],
    VehicleModel? vehicle,
  }) {
    final registered = filterRegisteredTollsForTrip(monthlyExpenses, trip.id);
    final items = <TripTollBreakdownItem>[];
    double registeredTotal = 0.0;
    bool hasManualAdj = false;

    for (final exp in registered) {
      final isAdj = isManualAdjustmentExpense(exp, trip.id);
      if (isAdj) hasManualAdj = true;
      registeredTotal += exp.amount;
      items.add(
        TripTollBreakdownItem(
          key: exp.id,
          plazaName: isAdj
              ? (exp.description.trim().isNotEmpty
                  ? exp.description.trim()
                  : 'Ajuste manual de peajes (Web)')
              : cleanPlazaLabel(exp.description),
          amount: exp.amount,
          timestamp: exp.date,
          source: TripTollEntrySource.registeredExpense,
          expenseId: exp.id,
          peajeFingerprint: exp.peajeFingerprint,
          isManualAdjustment: isAdj,
          expense: exp,
        ),
      );
    }

    final gpsUnregistered = <GpsDetectedTollPass>[];
    double gpsUnregisteredTotal = 0.0;

    if (gpsTrip != null && tollPlazas.isNotEmpty) {
      final detectedPasses = detectGpsTollPasses(
        hTrip: gpsTrip,
        tollPlazas: tollPlazas,
        vehicle: vehicle,
      );
      final matchedExistingIds = <String>{};

      for (final pass in detectedPasses) {
        final fp = ExpenseModel.buildPeajeFingerprint(
          tripId: trip.id,
          idJornada: trip.idJornada,
          plazaOrDescription: pass.peaje.nombre,
          sentido: pass.peaje.sentido,
          passTime: pass.passTime,
          amount: pass.amount,
          includeTimeBucket: true,
        );
        final probe = ExpenseModel(
          id: 'probe-${pass.peaje.id}-${pass.passTime.millisecondsSinceEpoch}',
          idEmpresa: trip.idEmpresa,
          idChofer: trip.idChofer,
          idJornada: trip.idJornada,
          tripId: trip.id,
          amount: pass.amount,
          type: 'Peaje',
          date: pass.passTime,
          description: 'Peaje: ${pass.peaje.nombre}',
          status: 'Pendiente',
          isExento: true,
          tipoDocumento: ExpenseModel.docComprobantePeaje,
          peajeFingerprint: fp,
        );
        final dup = TripRepository.findDuplicateToll(
          candidate: probe,
          existingTolls: registered,
          sentido: pass.peaje.sentido,
          isGpsPass: true,
          alreadyMatchedIds: matchedExistingIds,
        );
        if (dup != null) {
          matchedExistingIds.add(dup.id);
        } else {
          gpsUnregistered.add(pass);
          gpsUnregisteredTotal += pass.amount;
          items.add(
            TripTollBreakdownItem(
              key: 'gps-${pass.peaje.id}-${pass.passTime.millisecondsSinceEpoch}',
              plazaName: pass.peaje.nombre,
              amount: pass.amount,
              timestamp: pass.passTime,
              source: TripTollEntrySource.gpsDetectedUnregistered,
              peajeFingerprint: fp,
              sentido: pass.peaje.sentido,
              distanceMeters: pass.distanceMeters,
              gpsPass: pass,
            ),
          );
        }
      }
    }

    items.sort((a, b) => a.timestamp.compareTo(b.timestamp));

    return TripTollSummary(
      registeredExpenses: registered,
      gpsUnregisteredPasses: gpsUnregistered,
      items: items,
      registeredTotal: registeredTotal,
      gpsUnregisteredTotal: gpsUnregisteredTotal,
      hasManualAdjustment: hasManualAdj,
    );
  }

  /// Construye un plan determinista de creación/actualización/borrado sobre `gastos`
  /// para que la suma de peajes del viaje coincida exactamente con [targetTotalClp],
  /// preservando `amount > 0`, `isExento == true`, `COMPROBANTE_PEAJE`, `vehicleId = patente`
  /// y `vehicleDocId = canónico` (`requireStrict = true`).
  static TripTollSyncPlan planManualTollSync({
    required TripModel trip,
    required List<ExpenseModel> existingTripTolls,
    required double targetTotalClp,
    required String adminUid,
    VehicleModel? vehicle,
    List<GpsDetectedTollPass> appliedGpsPasses = const [],
  }) {
    final double target = (targetTotalClp.isFinite && targetTotalClp > 0)
        ? targetTotalClp.roundToDouble()
        : 0.0;
    final double currentTotal =
        existingTripTolls.fold<double>(0.0, (sum, e) => sum + e.amount);

    final String cleanPlate = TmsBackbone.normalizePlate(
      vehicle?.patente ?? trip.vehicleId,
    );
    final String? effectiveVehicleId =
        cleanPlate.isNotEmpty ? cleanPlate : trip.vehicleId?.trim();
    final String? effectiveVehicleDocId =
        (vehicle != null && vehicle.id.trim().isNotEmpty)
            ? vehicle.id.trim()
            : trip.vehicleDocId;
    final String effectiveJornada =
        trip.idJornada.trim().isNotEmpty ? trip.idJornada.trim() : 'WEB_ADMIN';
    final DateTime baseDate = trip.endDate ?? trip.startDate;
    final String cleanAdmin = adminUid.trim();
    final String adjId = '$manualAdjustmentIdPrefix${trip.id}';
    final String adjFp = '$manualAdjustmentFingerprintPrefix${trip.id}';

    ExpenseModel buildManualAdjExpense(double amount, {required String description}) {
      return ExpenseModel(
        id: adjId,
        idEmpresa: trip.idEmpresa,
        idChofer: trip.idChofer,
        idJornada: effectiveJornada,
        tripId: trip.id,
        amount: amount.roundToDouble(),
        type: 'Peaje',
        date: baseDate,
        description: description,
        status: 'Pagado',
        vehicleId: effectiveVehicleId,
        vehicleDocId: effectiveVehicleDocId,
        isExento: true,
        tipoDocumento: ExpenseModel.docComprobantePeaje,
        peajeFingerprint: adjFp,
        creadoDesdeWeb: true,
        creadoPorAdminUid: cleanAdmin.isNotEmpty ? cleanAdmin : null,
      );
    }

    // 1) Si se aplicaron plazas detectadas por GPS y el monto objetivo alcanza para cubrirlas
    final validAppliedGps =
        appliedGpsPasses.where((p) => p.amount > 0 && p.amount.isFinite).toList();
    if (validAppliedGps.isNotEmpty) {
      final double gpsSum =
          validAppliedGps.fold<double>(0.0, (sum, p) => sum + p.amount.roundToDouble());
      if (target + 0.5 >= currentTotal + gpsSum) {
        final toCreate = <ExpenseModel>[];
        final toUpdate = <ExpenseModel>[];
        for (int i = 0; i < validAppliedGps.length; i++) {
          final pass = validAppliedGps[i];
          final fp = ExpenseModel.buildPeajeFingerprint(
            tripId: trip.id,
            idJornada: effectiveJornada,
            plazaOrDescription: pass.peaje.nombre,
            sentido: pass.peaje.sentido,
            passTime: pass.passTime,
            amount: pass.amount,
            includeTimeBucket: true,
          );
          toCreate.add(
            ExpenseModel(
              id: 'EXP-TOLL-WEB-${trip.id}-${pass.passTime.millisecondsSinceEpoch}-$i',
              idEmpresa: trip.idEmpresa,
              idChofer: trip.idChofer,
              idJornada: effectiveJornada,
              tripId: trip.id,
              amount: pass.amount.roundToDouble(),
              type: 'Peaje',
              date: pass.passTime,
              description: 'Peaje: ${pass.peaje.nombre}',
              status: 'Pagado',
              vehicleId: effectiveVehicleId,
              vehicleDocId: effectiveVehicleDocId,
              isExento: true,
              tipoDocumento: ExpenseModel.docComprobantePeaje,
              peajeFingerprint: fp,
              creadoDesdeWeb: true,
              creadoPorAdminUid: cleanAdmin.isNotEmpty ? cleanAdmin : null,
            ),
          );
        }

        final double extraDelta = (target - (currentTotal + gpsSum)).roundToDouble();
        if (extraDelta >= 1.0) {
          final existingAdj = existingTripTolls
              .where((e) => isManualAdjustmentExpense(e, trip.id))
              .firstOrNull;
          if (existingAdj != null) {
            toUpdate.add(
              existingAdj.copyWith(
                amount: (existingAdj.amount + extraDelta).roundToDouble(),
                vehicleId: effectiveVehicleId,
                vehicleDocId: effectiveVehicleDocId,
                isExento: true,
                tipoDocumento: ExpenseModel.docComprobantePeaje,
              ),
            );
          } else {
            toCreate.add(
              buildManualAdjExpense(
                extraDelta,
                description: 'Ajuste manual de peajes (Web)',
              ),
            );
          }
        }

        return TripTollSyncPlan(
          toCreate: toCreate,
          toUpdate: toUpdate,
          resultingTotal: target,
        );
      }
    }

    // 2) Sin cambios respecto al total registrado
    if ((target - currentTotal).abs() < 1.0) {
      return TripTollSyncPlan.noOp(resultingTotal: currentTotal);
    }

    // 3) Monto objetivo en $0: eliminar todos los peajes asociados al viaje
    if (target <= 0.0) {
      return TripTollSyncPlan(
        toDeleteIds: existingTripTolls.map((e) => e.id).toList(),
        resultingTotal: 0.0,
      );
    }

    final existingAdj = existingTripTolls
        .where((e) => isManualAdjustmentExpense(e, trip.id))
        .firstOrNull;

    // 4) Incremento sobre lo registrado: crear o incrementar doc de ajuste manual
    if (target > currentTotal) {
      final double delta = (target - currentTotal).roundToDouble();
      if (existingAdj != null) {
        return TripTollSyncPlan(
          toUpdate: [
            existingAdj.copyWith(
              amount: (existingAdj.amount + delta).roundToDouble(),
              vehicleId: effectiveVehicleId,
              vehicleDocId: effectiveVehicleDocId,
              isExento: true,
              tipoDocumento: ExpenseModel.docComprobantePeaje,
            ),
          ],
          resultingTotal: target,
        );
      }
      return TripTollSyncPlan(
        toCreate: [
          buildManualAdjExpense(
            delta,
            description: currentTotal > 0
                ? 'Ajuste manual de peajes (Web)'
                : 'Peajes del viaje (ajuste manual Web)',
          ),
        ],
        resultingTotal: target,
      );
    }

    // 5) Reducción manteniendo cada documento estrictamente > $0 (`firestore.rules`)
    final double excess = (currentTotal - target).roundToDouble();

    if (existingTripTolls.length == 1) {
      final single = existingTripTolls.first;
      return TripTollSyncPlan(
        toUpdate: [
          single.copyWith(
            amount: target,
            vehicleId: effectiveVehicleId,
            vehicleDocId: effectiveVehicleDocId,
            isExento: true,
            tipoDocumento: ExpenseModel.docComprobantePeaje,
          ),
        ],
        resultingTotal: target,
      );
    }

    if (existingAdj != null && existingAdj.amount + 0.5 >= excess) {
      final double remainingAdj = (existingAdj.amount - excess).roundToDouble();
      if (remainingAdj < 1.0) {
        return TripTollSyncPlan(
          toDeleteIds: [existingAdj.id],
          resultingTotal: target,
        );
      }
      return TripTollSyncPlan(
        toUpdate: [
          existingAdj.copyWith(
            amount: remainingAdj,
            vehicleId: effectiveVehicleId,
            vehicleDocId: effectiveVehicleDocId,
            isExento: true,
            tipoDocumento: ExpenseModel.docComprobantePeaje,
          ),
        ],
        resultingTotal: target,
      );
    }

    // Consolidar múltiples plazas obsoletas en un único registro manual positivo por `target`
    final consolidated = buildManualAdjExpense(
      target,
      description: 'Peajes del viaje (ajuste manual Web)',
    );
    final toDelete = existingTripTolls
        .where((e) => e.id != adjId)
        .map((e) => e.id)
        .toList();

    return TripTollSyncPlan(
      toCreate: existingAdj == null ? [consolidated] : const [],
      toUpdate: existingAdj != null ? [consolidated] : const [],
      toDeleteIds: toDelete,
      resultingTotal: target,
    );
  }
}

