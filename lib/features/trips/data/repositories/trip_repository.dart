import 'dart:async';
import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:geolocator/geolocator.dart';
import 'package:uuid/uuid.dart';
import '../../../../core/utils/app_logger.dart';
import '../../domain/models/trip_milestone.dart';
import '../../domain/models/trip_model.dart';
import '../../domain/models/expense_model.dart';
import '../../domain/models/shift_model.dart';
import '../../domain/models/vehicle_model.dart';
import '../../domain/models/viatico_model.dart';
import '../../../auth/domain/models/company_model.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../admin/domain/models/company_config_model.dart';
import '../../../admin/domain/models/incidencia_model.dart';
import '../../../../core/models/audit_log_model.dart';
import '../../../../core/models/payment_record.dart';
import '../../../../core/utils/security_utils.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../admin/domain/services/antifraud_guard_service.dart';
import '../../../admin/domain/services/cierre_mensual_service.dart';
import '../../../admin/domain/services/viatico_automation_service.dart';
import '../../domain/services/container_validator.dart';
import '../../domain/services/route_mission_service.dart';

/// Resultado del registro atómico de una carga de combustible y actualización de estanque (`CNT-033`, `CNT-034`).
class FuelFillRecordResult {
  final ExpenseModel expense;
  final double? rendimientoTramo; // km/L para CAMION, L/h para AUXILIAR
  final double? kmRecorridosTramo; // deltaKm para CAMION, deltaHoras para AUXILIAR
  final double litrosIntermediosAplicados;
  final double? variacionComputadorPct;
  final bool vehicleUpdated;
  final String? warningMessage;

  const FuelFillRecordResult({
    required this.expense,
    this.rendimientoTramo,
    this.kmRecorridosTramo,
    this.litrosIntermediosAplicados = 0.0,
    this.variacionComputadorPct,
    this.vehicleUpdated = false,
    this.warningMessage,
  });
}

/// Resultado idempotente al registrar un peaje con deduplicación (`CNT-036`).
class TollSaveResult {
  static const String duplicateNotice = 'Peaje ya registrado — omitido para evitar duplicado';

  final bool saved;
  final ExpenseModel? expense;
  final String? duplicateOfId;
  final String message;

  const TollSaveResult({
    required this.saved,
    this.expense,
    this.duplicateOfId,
    required this.message,
  });
}

/// Excepción controlada cuando una operación transaccional estricta (ej. cierre o activación
/// de despacho sujeto a anulación/relevo concurrente) requiere conectividad momentánea (`B08A`).
class OfflineTransactionRequiredException implements Exception {
  final String message;

  const OfflineTransactionRequiredException([
    this.message =
        'Sin conexión a internet para validar esta operación de forma segura. Tus datos permanecen en el formulario; reintenta al recuperar señal.',
  ]);

  @override
  String toString() => message;
}

/// Estado observable de sincronización offline/caché de los streams de cabina (`PRF-025`, `B08A`).
class CabinSyncSnapshot {
  final bool isFromCache;
  final bool hasPendingWrites;
  final bool lastWriteQueuedOffline;
  final DateTime? updatedAt;

  const CabinSyncSnapshot({
    this.isFromCache = false,
    this.hasPendingWrites = false,
    this.lastWriteQueuedOffline = false,
    this.updatedAt,
  });

  bool get hasPendingSync => hasPendingWrites || lastWriteQueuedOffline;
  bool get showIndicator => hasPendingSync || isFromCache;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CabinSyncSnapshot &&
        other.isFromCache == isFromCache &&
        other.hasPendingWrites == hasPendingWrites &&
        other.lastWriteQueuedOffline == lastWriteQueuedOffline;
  }

  @override
  int get hashCode => Object.hash(isFromCache, hasPendingWrites, lastWriteQueuedOffline);
}

class TripRepository {
  /// Mensaje estándar para snackbar al encolar una escritura offline (`PRF-025`).
  static const String offlineSavedNotice =
      'Guardado offline — se sincronizará al volver la señal';

  /// Tiempo máximo de espera antes de liberar la UI cuando Firestore encola en caché local (`PRF-025`).
  static const Duration offlineWriteTimeout = Duration(seconds: 3);

  /// Tiempo máximo de espera antes de caer a caché local en lecturas `.get()` del chofer.
  static const Duration cacheFallbackReadTimeout = Duration(seconds: 4);

  /// Tiempo máximo de espera para transacciones estrictas (`endTripWithGuide`, `iniciarViajeProgramado`).
  static const Duration transactionNetworkTimeout = Duration(seconds: 6);

  final FirebaseFirestore _firestore;
  final UserModel? currentUser;
  final CierreMensualService _cierreService;
  final Duration _offlineWriteTimeout;
  final Duration _readTimeout;
  final Duration _transactionTimeout;

  final ValueNotifier<CabinSyncSnapshot> syncStateNotifier =
      ValueNotifier<CabinSyncSnapshot>(const CabinSyncSnapshot());
  bool _lastWriteWasQueuedOffline = false;
  bool _disposed = false;

  TripRepository({
    FirebaseFirestore? firestore,
    this.currentUser,
    CierreMensualService? cierreService,
    Duration offlineWriteTimeout = TripRepository.offlineWriteTimeout,
    Duration readTimeout = TripRepository.cacheFallbackReadTimeout,
    Duration transactionTimeout = TripRepository.transactionNetworkTimeout,
  })  : _firestore = firestore ?? FirebaseFirestore.instance,
        _cierreService = cierreService ?? CierreMensualService(firestore: firestore),
        _offlineWriteTimeout = offlineWriteTimeout,
        _readTimeout = readTimeout,
        _transactionTimeout = transactionTimeout;

  /// Indica si la última escritura de cabina quedó encolada en caché local offline (`PRF-025`).
  bool get lastWriteWasQueuedOffline => _lastWriteWasQueuedOffline;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    syncStateNotifier.dispose();
  }

  static bool _isOfflineNetworkError(Object error) {
    if (error is TimeoutException) return true;
    if (error is FirebaseException) {
      return error.code == 'unavailable' || error.code == 'deadline-exceeded';
    }
    return false;
  }

  void _updateSyncState(CabinSyncSnapshot next) {
    if (_disposed) return;
    if (syncStateNotifier.value != next) {
      syncStateNotifier.value = next;
    }
  }

  void _recordSnapshotMetadata(SnapshotMetadata metadata) {
    final prev = syncStateNotifier.value;
    final bool clearedOfflineQueue = !metadata.isFromCache && !metadata.hasPendingWrites;
    _updateSyncState(
      CabinSyncSnapshot(
        isFromCache: metadata.isFromCache,
        hasPendingWrites: metadata.hasPendingWrites,
        lastWriteQueuedOffline: clearedOfflineQueue ? false : prev.lastWriteQueuedOffline,
        updatedAt: DateTime.now(),
      ),
    );
  }

  void _markWriteQueuedOffline() {
    _lastWriteWasQueuedOffline = true;
    final prev = syncStateNotifier.value;
    _updateSyncState(
      CabinSyncSnapshot(
        isFromCache: prev.isFromCache,
        hasPendingWrites: true,
        lastWriteQueuedOffline: true,
        updatedAt: DateTime.now(),
      ),
    );
  }

  /// Ejecuta una escritura Firestore con patrón offline-first (`PRF-025`):
  /// si el ACK del servidor no llega dentro de [_offlineWriteTimeout] (o devuelve `unavailable`),
  /// libera la UI dejando la operación encolada en la persistencia local de Firestore sin errores no controlados.
  Future<bool> _awaitWriteOfflineSafe(
    Future<void> writeFuture, {
    bool updateLastFlag = true,
  }) async {
    final completer = Completer<bool>();
    final timer = Timer(_offlineWriteTimeout, () {
      if (!completer.isCompleted) {
        if (updateLastFlag) _markWriteQueuedOffline();
        completer.complete(true);
      }
    });

    unawaited(
      writeFuture.then((_) {
        timer.cancel();
        if (!completer.isCompleted) {
          completer.complete(false);
        }
      }).catchError((Object err, StackTrace st) {
        timer.cancel();
        if (!completer.isCompleted) {
          if (_isOfflineNetworkError(err)) {
            if (updateLastFlag) _markWriteQueuedOffline();
            completer.complete(true);
          } else {
            completer.completeError(err, st);
          }
        } else {
          AppLogger.e('[OfflineSync] Error diferido al sincronizar escritura Firestore', err);
        }
      }),
    );

    return completer.future;
  }

  /// Ejecuta una consulta `.get()` usando `Source.serverAndCache` por defecto y cae a `Source.cache`
  /// ante timeout o desconexión temporal (`PRF-025`).
  Future<QuerySnapshot<Map<String, dynamic>>> _getQueryWithCacheFallback(
    Query<Map<String, dynamic>> query,
  ) async {
    try {
      return await query.get().timeout(_readTimeout);
    } catch (e) {
      if (_isOfflineNetworkError(e)) {
        try {
          return await query.get(const GetOptions(source: Source.cache));
        } catch (_) {
          rethrow;
        }
      }
      rethrow;
    }
  }

  /// Ejecuta `docRef.get()` cayendo a `Source.cache` ante timeout o desconexión temporal.
  Future<DocumentSnapshot<Map<String, dynamic>>> _getDocWithCacheFallback(
    DocumentReference<Map<String, dynamic>> docRef,
  ) async {
    try {
      return await docRef.get().timeout(_readTimeout);
    } catch (e) {
      if (_isOfflineNetworkError(e)) {
        try {
          return await docRef.get(const GetOptions(source: Source.cache));
        } catch (_) {
          rethrow;
        }
      }
      rethrow;
    }
  }

  // Extraemos el candado de seguridad directamente del perfil conectado
  String get currentEmpresaId => currentUser?.idEmpresa ?? '';
  String get currentChoferId => currentUser?.uid ?? '';

  // ================= JORNADA (SHIFT) =================
  
  // Observa si el chofer tiene un turno de trabajo abierto hoy
  Stream<ShiftModel?> watchActiveShift() {
    return _firestore
        .collection('jornadas')
        .where('idEmpresa', isEqualTo: currentEmpresaId)
        .where('idChofer', isEqualTo: currentChoferId)
        .where('status', isEqualTo: 'Activa')
        .limit(1)
        .snapshots(includeMetadataChanges: true)
        .map((snapshot) {
      _recordSnapshotMetadata(snapshot.metadata);
      if (snapshot.docs.isEmpty) return null;
      final doc = snapshot.docs.first;
      return ShiftModel.fromMap(doc.data(), doc.id);
    });
  }

  Future<void> startShift(
    ShiftModel shift, {
    String? driverName,
    String? trailerPlate,
  }) async {
    _lastWriteWasQueuedOffline = false;
    final effectiveEmpresa =
        shift.idEmpresa.trim().isNotEmpty ? shift.idEmpresa.trim() : currentEmpresaId;

    // Candados 1, 2 y 3 (Bloque 3B): solo unidad motorizada registrada y activa, máx. 1 jornada activa
    ({DocumentReference<Map<String, dynamic>> ref, VehicleModel vehicle})? resolvedTractor;
    try {
      resolvedTractor = await _resolveAndAssertActiveMotorized(
        plateOrId: shift.patenteCamion,
        empresaId: effectiveEmpresa,
        contextLabel: 'inicio de jornada',
      );
      await _assertNoActiveShiftConflict(
        vehicle: resolvedTractor.vehicle,
        empresaId: effectiveEmpresa,
        excludingShiftId: shift.id,
      );
    } catch (e) {
      if (!_isOfflineNetworkError(e)) rethrow;
    }

    final normalizedShift = resolvedTractor != null
        ? ShiftModel(
            id: shift.id,
            idEmpresa: effectiveEmpresa,
            idChofer: shift.idChofer,
            patenteCamion: resolvedTractor.vehicle.patente,
            startTime: shift.startTime,
            endTime: shift.endTime,
            startOdometer: shift.startOdometer,
            endOdometer: shift.endOdometer,
            status: shift.status,
            tripsKm: shift.tripsKm,
            totalGpsKm: shift.totalGpsKm,
            unregisteredKm: shift.unregisteredKm,
            unregisteredReason: shift.unregisteredReason,
            odometerVariationPercent: shift.odometerVariationPercent,
          )
        : shift;

    final shiftPayload = normalizedShift.toMap();
    if (resolvedTractor != null) {
      shiftPayload['vehicleDocId'] = resolvedTractor.ref.id;
    }

    await _awaitWriteOfflineSafe(
      _firestore.collection('jornadas').doc(normalizedShift.id).set(shiftPayload),
    );

    final effectiveDriverName = (driverName ?? currentUser?.nombre ?? '').trim();
    final safeDriverName =
        effectiveDriverName.isNotEmpty ? effectiveDriverName : 'Otro conductor';

    // Actualizar odómetro (monotónico), ocupación cross-chofer y sello mensual antifraude en vehiculos
    try {
      final tractorRef =
          resolvedTractor?.ref ?? await _resolveVehicleRef(normalizedShift.patenteCamion, effectiveEmpresa);
      if (tractorRef != null) {
        final snap = await _getDocWithCacheFallback(tractorRef);
        final data = snap.data();
        final existingOdo = (data?['currentOdometer'] as num?)?.toDouble() ?? 0.0;
        final patch = <String, dynamic>{
          'ocupadoPorUid': normalizedShift.idChofer,
          'ocupadoPorNombre': safeDriverName,
          'jornadaActivaId': normalizedShift.id,
          ..._buildVehicleHistoryStampPatch(
            existingData: data,
            activityDate: normalizedShift.startTime,
            isMotorized: true,
          ),
        };
        if (normalizedShift.startOdometer.toDouble() >= existingOdo) {
          patch['currentOdometer'] = normalizedShift.startOdometer.toDouble();
        }
        await _awaitWriteOfflineSafe(tractorRef.update(patch), updateLastFlag: false);
      }
    } catch (_) {}

    // Marcar también ocupación e historial en el semirremolque/rampla si fue seleccionado (CNT-036)
    final cleanTrailer = (trailerPlate ?? '').trim();
    if (cleanTrailer.isNotEmpty) {
      try {
        final trailerRef = await _resolveVehicleRef(cleanTrailer, effectiveEmpresa);
        if (trailerRef != null) {
          await _awaitWriteOfflineSafe(
            trailerRef.update({
              'ocupadoPorUid': normalizedShift.idChofer,
              'ocupadoPorNombre': safeDriverName,
              'jornadaActivaId': normalizedShift.id,
              'tieneHistorialOperativo': true,
            }),
            updateLastFlag: false,
          );
        }
      } catch (_) {}
    }
  }

  Future<void> endShift(
    String shiftId,
    int endOdometer, {
    double? tripsKm,
    double? totalGpsKm,
    double? unregisteredKm,
    String? unregisteredReason,
    double? odometerVariationPercent,
  }) async {
    _lastWriteWasQueuedOffline = false;
    final shiftRef = _firestore.collection('jornadas').doc(shiftId);
    final shiftSnap = await _getDocWithCacheFallback(shiftRef);
    if (!shiftSnap.exists || shiftSnap.data() == null) {
      throw StateError('La jornada $shiftId no existe.');
    }
    final shiftMap = shiftSnap.data()!;
    final shiftEmpresa = (shiftMap['idEmpresa'] ?? currentEmpresaId).toString();
    final shiftChofer = (shiftMap['idChofer'] ?? currentChoferId).toString();
    final shiftPatente = (shiftMap['patenteCamion'] ?? '').toString();
    final currentStatus = (shiftMap['status'] ?? '').toString();

    // Idempotencia: si la jornada ya fue cerrada, asegurar liberación de ocupación sin doble cierre ni doble auditoría
    if (currentStatus == 'Cerrada') {
      await _releaseShiftVehicleOccupancy(
        idEmpresa: shiftEmpresa,
        shiftId: shiftId,
        driverUid: shiftChofer,
        tractorPlate: shiftPatente,
      );
      return;
    }

    // CNT-036: Bloquear cierre de jornada si existen viajes 'En Ruta' abiertos para este conductor
    if (shiftEmpresa.isNotEmpty && shiftChofer.isNotEmpty) {
      final openTripsSnap = await _getQueryWithCacheFallback(
        _firestore
            .collection('viajes')
            .where('idEmpresa', isEqualTo: shiftEmpresa)
            .where('idChofer', isEqualTo: shiftChofer)
            .where('status', isEqualTo: 'En Ruta')
            .limit(20),
      );
      if (openTripsSnap.docs.isNotEmpty) {
        throw StateError(
          'No puedes cerrar la jornada mientras tengas ${openTripsSnap.docs.length} viaje(s) En Ruta abierto(s). Finaliza primero tus viajes activos.',
        );
      }
    }

    final startOdometer = (shiftMap['startOdometer'] as num?)?.toInt() ?? 0;
    if (endOdometer < startOdometer) {
      throw ArgumentError(
        'El odómetro final ($endOdometer km) no puede ser menor al odómetro inicial ($startOdometer km).',
      );
    }

    final startTime = TmsBackbone.parseDate(shiftMap['startTime']);
    final now = DateTime.now();
    final effectiveEndTime = now.isBefore(startTime) ? startTime : now;

    double? sanitizeNonNeg(double? value) {
      if (value == null || !value.isFinite) return null;
      return value < 0 ? 0.0 : value;
    }

    final safeTripsKm = sanitizeNonNeg(tripsKm);
    final safeGpsKm = sanitizeNonNeg(totalGpsKm);
    final safeUnregKm = sanitizeNonNeg(unregisteredKm);
    final safeVariation = sanitizeNonNeg(odometerVariationPercent);
    final cleanReason = unregisteredReason?.trim();

    final updateData = <String, dynamic>{
      'endTime': effectiveEndTime.toIso8601String(),
      'endOdometer': endOdometer,
      'status': 'Cerrada',
    };
    if (safeTripsKm != null) updateData['tripsKm'] = safeTripsKm;
    if (safeGpsKm != null) updateData['totalGpsKm'] = safeGpsKm;
    if (safeUnregKm != null) updateData['unregisteredKm'] = safeUnregKm;
    if (cleanReason != null && cleanReason.isNotEmpty) {
      updateData['unregisteredReason'] = SecurityUtils.sanitizeText(cleanReason);
    }
    if (safeVariation != null) updateData['odometerVariationPercent'] = safeVariation;

    await _awaitWriteOfflineSafe(shiftRef.update(updateData));

    // Actualizar odómetro monotónico y liberar ocupación de tracto y semirremolque vinculados a esta jornada
    await _releaseShiftVehicleOccupancy(
      idEmpresa: shiftEmpresa,
      shiftId: shiftId,
      driverUid: shiftChofer,
      tractorPlate: shiftPatente,
      endOdometer: endOdometer.toDouble(),
    );

    final auditDetails = <String, dynamic>{
      'endOdometer': endOdometer,
      'durationMinutes': effectiveEndTime.difference(startTime).inMinutes,
    };
    if (safeTripsKm != null) auditDetails['tripsKm'] = safeTripsKm;
    if (safeGpsKm != null) auditDetails['totalGpsKm'] = safeGpsKm;
    if (safeUnregKm != null) auditDetails['unregisteredKm'] = safeUnregKm;
    if (safeVariation != null) auditDetails['odometerVariationPercent'] = safeVariation;

    await _logAction(
      accion: 'CIERRE_JORNADA',
      coleccion: 'jornadas',
      documentoId: shiftId,
      detalles: auditDetails,
    );
  }

  /// Libera `ocupadoPorUid`, `ocupadoPorNombre` y `jornadaActivaId` en todas las unidades
  /// (tracto + rampla) asociadas a [shiftId], y actualiza el odómetro del tracto de forma monotónica.
  /// Solo escribe campos incluidos en la allowlist `vehiculos.update` de `firestore.rules`.
  Future<void> _releaseShiftVehicleOccupancy({
    required String idEmpresa,
    required String shiftId,
    required String driverUid,
    required String tractorPlate,
    double? endOdometer,
  }) async {
    if (idEmpresa.isEmpty) return;
    try {
      final vehSnap = await _getQueryWithCacheFallback(
        _firestore
            .collection('vehiculos')
            .where('idEmpresa', isEqualTo: idEmpresa),
      );
      final normTractor = TmsBackbone.normalizePlate(tractorPlate);

      for (final doc in vehSnap.docs) {
        final data = doc.data();
        final vPlate = TmsBackbone.normalizePlate(data['patente'] as String?);
        final docJornada = (data['jornadaActivaId'] as String?)?.trim() ?? '';
        final docOcupado = (data['ocupadoPorUid'] as String?)?.trim() ?? '';

        final isTargetTractor = normTractor.isNotEmpty && vPlate == normTractor;
        final isLinkedToShift = docJornada == shiftId ||
            (isTargetTractor && driverUid.isNotEmpty && docOcupado == driverUid);

        if (!isTargetTractor && !isLinkedToShift) continue;

        final patch = <String, dynamic>{};
        if (isTargetTractor && endOdometer != null && endOdometer.isFinite) {
          final existingOdo = (data['currentOdometer'] as num?)?.toDouble() ?? 0.0;
          if (endOdometer >= existingOdo) {
            patch['currentOdometer'] = endOdometer;
          }
        }
        if (isLinkedToShift) {
          patch['ocupadoPorUid'] = null;
          patch['ocupadoPorNombre'] = null;
          patch['jornadaActivaId'] = null;
        }
        if (patch.isNotEmpty) {
          await _awaitWriteOfflineSafe(doc.reference.update(patch), updateLastFlag: false);
        }
      }
    } catch (_) {}
  }

  // ================= VIAJES Y GASTOS =================

  // Escucha en TIEMPO REAL los viajes activos del chofer en su empresa.
  // Filtra por idEmpresa + idChofer + status == 'En Ruta' (NO por idJornada) para que
  // viajes relevados o reasignados aparezcan inmediatamente en cabina del Chofer B (ARQ-002).
  Stream<List<TripModel>> watchActiveTrips() {
    if (currentEmpresaId.isEmpty || currentChoferId.isEmpty) {
      return Stream.value(const <TripModel>[]);
    }
    return _firestore
        .collection('viajes')
        .where('idEmpresa', isEqualTo: currentEmpresaId)
        .where('idChofer', isEqualTo: currentChoferId)
        .where('status', isEqualTo: 'En Ruta')
        .snapshots(includeMetadataChanges: true)
        .map((snapshot) {
      _recordSnapshotMetadata(snapshot.metadata);
      return snapshot.docs.map((doc) => TripModel.fromMap(doc.data(), doc.id)).toList();
    });
  }

  // Escucha en TIEMPO REAL los viajes programados desde Despacho Central asignados al chofer
  // Reutiliza exactamente el mismo índice (idEmpresa, idChofer, status) sin requerir índices compuestos nuevos
  Stream<List<TripModel>> watchScheduledTrips() {
    if (currentEmpresaId.isEmpty || currentChoferId.isEmpty) {
      return Stream.value(const <TripModel>[]);
    }
    return _firestore
        .collection('viajes')
        .where('idEmpresa', isEqualTo: currentEmpresaId)
        .where('idChofer', isEqualTo: currentChoferId)
        .where('status', isEqualTo: 'Programado')
        .snapshots()
        .map((snapshot) {
      final list = snapshot.docs
          .map((doc) => TripModel.fromMap(doc.data(), doc.id))
          .where((t) => t.idEmpresa.isEmpty || t.idEmpresa == currentEmpresaId)
          .toList();
      list.sort((a, b) {
        final dateA = a.fechaProgramada ?? a.startDate;
        final dateB = b.fechaProgramada ?? b.startDate;
        return dateA.compareTo(dateB);
      });
      return list;
    });
  }

  /// Vincula un viaje `'Programado'` desde Despacho Central a la jornada activa y lo pasa a `'En Ruta'`
  /// dentro de una transacción Firestore estricta (`tx.get` antes de cualquier `tx.set`/`tx.update`) (`B08A`).
  ///
  /// - Valida existencia, pertenencia a `idEmpresa` y `status == 'Programado'`.
  ///   Si el viaje ya fue `'Cancelado'` o activado desde Web (`'En Ruta'`), aborta con [StateError]
  ///   sin sobreescribir el documento ni crear jornadas huérfanas ni ocupar vehículos.
  /// - Si se entrega [shiftToCreate], crea la jornada y marca ocupación de tracto/rampla
  ///   atómicamente dentro de la misma transacción.
  Future<void> iniciarViajeProgramado({
    required String tripId,
    required String idJornada,
    String? vehicleId,
    String? patenteRemolque,
    ShiftModel? shiftToCreate,
    String? driverName,
    String? trailerPlate,
  }) async {
    _lastWriteWasQueuedOffline = false;
    final tripRef = _firestore.collection('viajes').doc(tripId);
    final effectiveJornadaId =
        (shiftToCreate != null && shiftToCreate.id.trim().isNotEmpty)
            ? shiftToCreate.id.trim()
            : idJornada;
    final shiftRef =
        shiftToCreate != null ? _firestore.collection('jornadas').doc(shiftToCreate.id) : null;

    DocumentReference<Map<String, dynamic>>? tractorRef;
    DocumentReference<Map<String, dynamic>>? trailerRef;
    String preVehicleKey = (vehicleId ?? '').trim();
    String preEmpresa = shiftToCreate?.idEmpresa.trim() ?? currentEmpresaId;
    bool preTripLikelyValid = false;
    try {
      final preTripSnap = await _getDocWithCacheFallback(tripRef);
      final preTripData = preTripSnap.data();
      if (preTripData != null) {
        final tEmp = (preTripData['idEmpresa'] ?? '').toString().trim();
        if (tEmp.isNotEmpty) preEmpresa = tEmp;
        if (preVehicleKey.isEmpty) {
          preVehicleKey = (shiftToCreate?.patenteCamion ?? '').trim();
        }
        if (preVehicleKey.isEmpty) {
          preVehicleKey = (preTripData['vehicleId'] ?? '').toString().trim();
        }
        preTripLikelyValid = (preTripData['status'] ?? '').toString() == 'Programado' &&
            (currentEmpresaId.isEmpty || tEmp == currentEmpresaId);
      }
    } catch (_) {}

    if (preVehicleKey.isEmpty && shiftToCreate != null) {
      preVehicleKey = shiftToCreate.patenteCamion.trim();
    }

    if (preVehicleKey.isNotEmpty && preEmpresa.isNotEmpty) {
      try {
        tractorRef = await _resolveVehicleRef(preVehicleKey, preEmpresa);
      } catch (_) {}
    }
    if (shiftToCreate != null) {
      final cleanTrailer = (trailerPlate ?? '').trim();
      if (cleanTrailer.isNotEmpty) {
        try {
          final resolvedTrailer = await _resolveVehicleRef(cleanTrailer, preEmpresa);
          if (resolvedTrailer != null && resolvedTrailer.path != tractorRef?.path) {
            trailerRef = resolvedTrailer;
          }
        } catch (_) {}
      }
    }

    // Candado 2 pre-check en DB cuando el viaje es candidato válido a activación
    if (preTripLikelyValid && tractorRef != null && preEmpresa.isNotEmpty) {
      try {
        final preTractorSnap = await _getDocWithCacheFallback(tractorRef);
        if (preTractorSnap.exists && preTractorSnap.data() != null) {
          final preTractorVeh = VehicleModel.fromMap(preTractorSnap.data()!, preTractorSnap.id);
          if (preTractorVeh.isUnidadMotorizadaActiva) {
            await _assertNoActiveTripConflict(
              vehicle: preTractorVeh,
              empresaId: preEmpresa,
              excludingTripId: tripId,
            );
            if (shiftToCreate != null) {
              await _assertNoActiveShiftConflict(
                vehicle: preTractorVeh,
                empresaId: preEmpresa,
                excludingShiftId: shiftToCreate.id,
              );
            }
          }
        }
      } catch (e) {
        if (!_isOfflineNetworkError(e)) rethrow;
      }
    }

    final now = DateTime.now();
    final startIso = TripModel.serializeStartDate(now);
    final canonicalHito = TripMilestone.enRutaOrigen.persistedValue;
    final effectiveDriverName = (driverName ?? currentUser?.nombre ?? '').trim();
    final safeDriverName =
        effectiveDriverName.isNotEmpty ? effectiveDriverName : 'Otro conductor';

    try {
      await _firestore.runTransaction<void>((tx) async {
        // ── FASE 1: TODAS las lecturas (tx.get) ANTES de cualquier escritura ──
        final tripSnap = await tx.get(tripRef);
        final shiftSnap = shiftRef != null ? await tx.get(shiftRef) : null;
        final tractorSnap = tractorRef != null ? await tx.get(tractorRef) : null;
        final trailerSnap = trailerRef != null ? await tx.get(trailerRef) : null;

        // ── FASE 2: Validaciones estrictas antes de escribir ──
        if (!tripSnap.exists || tripSnap.data() == null) {
          throw StateError('El viaje programado no existe o fue eliminado.');
        }
        final data = tripSnap.data()!;
        final tripEmpresa = (data['idEmpresa'] ?? '').toString().trim();
        if (currentEmpresaId.isNotEmpty && tripEmpresa != currentEmpresaId) {
          throw StateError('El viaje no pertenece a la empresa activa.');
        }
        final currentStatus = (data['status'] ?? '').toString();
        if (currentStatus != 'Programado') {
          throw StateError(
            'El viaje ya no está Programado (estado actual: "$currentStatus"). No puede iniciarse nuevamente.',
          );
        }
        final tripChofer = (data['idChofer'] ?? '').toString().trim();
        if (currentChoferId.isNotEmpty &&
            tripChofer.isNotEmpty &&
            tripChofer != currentChoferId) {
          throw StateError(
            'Este servicio ya fue reasignado a otro conductor y no puede iniciarse desde tu cuenta.',
          );
        }
        if (data['requiereConfirmacionCambio'] == true) {
          final resumen = (data['ultimoCambioResumen'] ?? '').toString().trim();
          throw StateError(
            resumen.isNotEmpty
                ? 'Debes confirmar primero el cambio de Despacho Central antes de iniciar ($resumen).'
                : 'Debes confirmar primero el cambio de Despacho Central antes de iniciar este servicio.',
          );
        }

        // Candados 1, 2 y 3 (Bloque 3B): exigir unidad motorizada registrada y activa + exclusividad 1 a 1
        final effectivePlateKey = (vehicleId != null && vehicleId.trim().isNotEmpty)
            ? vehicleId.trim()
            : ((data['vehicleId'] ?? '').toString().trim().isNotEmpty
                ? (data['vehicleId'] ?? '').toString().trim()
                : (shiftToCreate?.patenteCamion ?? '').trim());
        final tractorData = (tractorSnap != null && tractorSnap.exists) ? tractorSnap.data() : null;
        final tractorVeh = (tractorData != null &&
                (tripEmpresa.isEmpty || (tractorData['idEmpresa'] ?? '').toString().trim() == tripEmpresa))
            ? VehicleModel.fromMap(tractorData, tractorSnap!.id)
            : null;
        final activeTractor = AntiFraudGuardService.assertActiveMotorizedVehicle(
          vehicle: tractorVeh,
          rawPlateOrId: effectivePlateKey,
          contextLabel: 'activación de viaje programado',
        );
        if (activeTractor.viajeActivoId != null &&
            activeTractor.viajeActivoId!.trim().isNotEmpty &&
            activeTractor.viajeActivoId != tripId) {
          throw AntiFraudViolationException(
            code: AntiFraudCode.activeTripConflict,
            message:
                'La unidad ${activeTractor.patente} ya tiene un viaje En Ruta activo (${activeTractor.viajeActivoId}). '
                'Cierra o anula el viaje en curso antes de activar otro servicio.',
            details: {
              'patente': activeTractor.patente,
              'conflictingTripId': activeTractor.viajeActivoId,
            },
          );
        }
        if (shiftToCreate != null &&
            activeTractor.jornadaActivaId != null &&
            activeTractor.jornadaActivaId!.trim().isNotEmpty &&
            activeTractor.jornadaActivaId != shiftToCreate.id) {
          throw AntiFraudViolationException(
            code: AntiFraudCode.activeShiftConflict,
            message:
                'La unidad ${activeTractor.patente} ya tiene una jornada activa (${activeTractor.jornadaActivaId}). '
                'Debe cerrarse la jornada en curso antes de abrir un nuevo turno.',
            details: {
              'patente': activeTractor.patente,
              'conflictingShiftId': activeTractor.jornadaActivaId,
            },
          );
        }

        // Construir participantesUids deduplicado incluyendo idChofer
        final participants = <String>[];
        final seenParticipants = <String>{};
        final rawParticipants = data['participantesUids'];
        if (rawParticipants is List) {
          for (final p in rawParticipants) {
            final clean = p?.toString().trim() ?? '';
            if (clean.isNotEmpty && seenParticipants.add(clean)) {
              participants.add(clean);
            }
          }
        }
        final effectiveChoferUid =
            tripChofer.isNotEmpty ? tripChofer : currentChoferId.trim();
        if (effectiveChoferUid.isNotEmpty && seenParticipants.add(effectiveChoferUid)) {
          participants.add(effectiveChoferUid);
        }

        final updates = <String, dynamic>{
          'idJornada': effectiveJornadaId,
          'status': 'En Ruta',
          'hitoActual': canonicalHito,
          'startDate': startIso,
          'startedAtServer': FieldValue.serverTimestamp(),
          'participantesUids': participants,
          'vehicleDocId': tractorRef!.id,
          'hitos': FieldValue.arrayUnion([
            {
              'nombre': canonicalHito,
              'timestamp': startIso,
              'origen': 'cabina_activacion_despacho',
            }
          ]),
          'updatedAt': FieldValue.serverTimestamp(),
        };

        // Sincronizar tramos[0] -> 'en_ruta' si el despacho tiene tramos configurados
        final rawTramos = data['tramos'];
        if (rawTramos is List && rawTramos.isNotEmpty) {
          final tramosList = rawTramos
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList();
          if (tramosList.isNotEmpty) {
            updates['tramos'] = syncTramosForMilestone(
              tramosList,
              TripMilestone.enRutaOrigen,
              startIso,
            );
          }
        }

        if (vehicleId != null && vehicleId.trim().isNotEmpty) {
          updates['vehicleId'] = vehicleId.trim().toUpperCase();
        }
        if (patenteRemolque != null && patenteRemolque.trim().isNotEmpty) {
          updates['patenteRemolque'] = patenteRemolque.trim().toUpperCase();
        }

        // ── FASE 3: TODAS las escrituras DESPUÉS de todas las lecturas ──
        final tractorPatch = <String, dynamic>{
          ..._buildVehicleHistoryStampPatch(
            existingData: tractorData,
            activityDate: now,
            isMotorized: true,
            activeTripId: tripId,
          ),
        };
        if (shiftToCreate != null && shiftRef != null && !(shiftSnap?.exists ?? false)) {
          final shiftMap = shiftToCreate.toMap();
          shiftMap['vehicleDocId'] = tractorRef.id;
          tx.set(shiftRef, shiftMap);
          final existingOdo = (tractorData?['currentOdometer'] as num?)?.toDouble() ?? 0.0;
          tractorPatch['ocupadoPorUid'] = shiftToCreate.idChofer;
          tractorPatch['ocupadoPorNombre'] = safeDriverName;
          tractorPatch['jornadaActivaId'] = shiftToCreate.id;
          if (shiftToCreate.startOdometer.toDouble() >= existingOdo) {
            tractorPatch['currentOdometer'] = shiftToCreate.startOdometer.toDouble();
          }
          if (trailerRef != null && (trailerSnap?.exists ?? false)) {
            tx.update(trailerRef, {
              'ocupadoPorUid': shiftToCreate.idChofer,
              'ocupadoPorNombre': safeDriverName,
              'jornadaActivaId': shiftToCreate.id,
              'tieneHistorialOperativo': true,
            });
          }
        }
        tx.update(tractorRef, tractorPatch);
        tx.update(tripRef, updates);
      }).timeout(_transactionTimeout);
    } catch (e) {
      if (_isOfflineNetworkError(e)) {
        throw const OfflineTransactionRequiredException(
          'Sin conexión a internet para activar el servicio programado de forma segura (se requiere verificar que no haya sido anulado o iniciado desde Web). Reintenta al recuperar señal.',
        );
      }
      rethrow;
    }
  }

  /// Inicia un viaje `'Programado'` directamente desde el panel Web (`Programado` → `En Ruta`),
  /// diseñado para el Modo Chofer Pasivo o asistencia remota de administración (`ARQ-007` / `B07A`).
  /// Ejecuta una transacción estricta (todas las lecturas antes de cualquier escritura),
  /// valida `status == 'Programado'` y chofer laboralmente activo, fija `startDate` ISO-8601 local,
  /// `startedAtServer`, `hitoActual`, `participantesUids`, sincroniza `tramos` y registra `auditoria`.
  Future<void> iniciarViajeDesdeWeb({
    required String tripId,
    required String adminUid,
    String? adminNombre,
    DateTime? startDate,
    String? vehicleId,
    String? patenteRemolque,
    double? odometroInicial,
  }) async {
    final tripRef = _firestore.collection('viajes').doc(tripId);
    final preSnap = await tripRef.get();
    final preData = preSnap.data();
    final preChoferId = (preData?['idChofer'] ?? '').toString().trim();
    final preEmpresa = (preData?['idEmpresa'] ?? currentEmpresaId).toString().trim();
    final preVehicleKey = (vehicleId != null && vehicleId.trim().isNotEmpty)
        ? vehicleId.trim()
        : (preData?['vehicleId'] ?? '').toString().trim();
    final driverRef = preChoferId.isNotEmpty
        ? _firestore.collection('usuarios').doc(preChoferId)
        : null;
    final tractorRef = (preVehicleKey.isNotEmpty && preEmpresa.isNotEmpty)
        ? await _resolveVehicleRef(preVehicleKey, preEmpresa)
        : null;

    if (preData != null &&
        (preData['status'] ?? '').toString() == 'Programado' &&
        (currentEmpresaId.isEmpty || preEmpresa == currentEmpresaId) &&
        tractorRef != null) {
      final preVehSnap = await _getDocWithCacheFallback(tractorRef);
      if (preVehSnap.exists && preVehSnap.data() != null) {
        final preVeh = VehicleModel.fromMap(preVehSnap.data()!, preVehSnap.id);
        if (preVeh.isUnidadMotorizadaActiva) {
          await _assertNoActiveTripConflict(
            vehicle: preVeh,
            empresaId: preEmpresa,
            excludingTripId: tripId,
          );
        }
      }
    }

    final auditId = const Uuid().v4();
    final auditRef = _firestore.collection('auditoria').doc(auditId);
    final effectiveStart = startDate ?? DateTime.now();
    final startIso = TripModel.serializeStartDate(effectiveStart);
    final canonicalHito = TripMilestone.enRutaOrigen.persistedValue;

    String? recalcEmpresa;

    await _firestore.runTransaction<void>((tx) async {
      // TODAS las lecturas (tx.get) ANTES de cualquier escritura
      final tripSnap = await tx.get(tripRef);
      final driverSnap = driverRef != null ? await tx.get(driverRef) : null;
      final tractorSnap = tractorRef != null ? await tx.get(tractorRef) : null;

      if (!tripSnap.exists || tripSnap.data() == null) {
        throw StateError('El viaje no existe y no puede iniciarse.');
      }
      final data = tripSnap.data()!;
      final tripEmpresa = (data['idEmpresa'] ?? '').toString().trim();
      if (currentEmpresaId.isNotEmpty && tripEmpresa != currentEmpresaId) {
        throw StateError('El viaje no pertenece a la empresa activa.');
      }
      final currentStatus = (data['status'] ?? '').toString();
      if (currentStatus != 'Programado') {
        throw StateError(
          'Solo se pueden iniciar viajes en estado Programado (estado actual: "$currentStatus").',
        );
      }

      if (driverSnap != null && driverSnap.exists && driverSnap.data() != null) {
        final dData = driverSnap.data()!;
        final activo = dData['activo'] is bool ? dData['activo'] as bool : true;
        final estado = (dData['estadoLaboral'] as String?)?.trim().toLowerCase() ?? 'activo';
        if (!activo || (estado.isNotEmpty && estado != 'activo')) {
          throw StateError(
            'El conductor asignado no está habilitado laboralmente (${!activo ? 'cuenta inactiva' : estado}).',
          );
        }
      }

      // Candados 1, 2 y 3 (Bloque 3B)
      final effectivePlateKey = (vehicleId != null && vehicleId.trim().isNotEmpty)
          ? vehicleId.trim()
          : (data['vehicleId'] ?? '').toString().trim();
      final tractorData = (tractorSnap != null && tractorSnap.exists) ? tractorSnap.data() : null;
      final tractorVeh = (tractorData != null &&
              (tripEmpresa.isEmpty || (tractorData['idEmpresa'] ?? '').toString().trim() == tripEmpresa))
          ? VehicleModel.fromMap(tractorData, tractorSnap!.id)
          : null;
      final activeTractor = AntiFraudGuardService.assertActiveMotorizedVehicle(
        vehicle: tractorVeh,
        rawPlateOrId: effectivePlateKey,
        contextLabel: 'inicio de viaje desde Web',
      );
      if (activeTractor.viajeActivoId != null &&
          activeTractor.viajeActivoId!.trim().isNotEmpty &&
          activeTractor.viajeActivoId != tripId) {
        throw AntiFraudViolationException(
          code: AntiFraudCode.activeTripConflict,
          message:
              'La unidad ${activeTractor.patente} ya tiene un viaje En Ruta activo (${activeTractor.viajeActivoId}). '
              'Cierra o anula el viaje en curso antes de iniciar otro servicio.',
          details: {
            'patente': activeTractor.patente,
            'conflictingTripId': activeTractor.viajeActivoId,
          },
        );
      }

      final idChofer = (data['idChofer'] ?? '').toString().trim();
      final participants = <String>{};
      final rawParticipants = data['participantesUids'];
      if (rawParticipants is List) {
        for (final p in rawParticipants) {
          final s = p?.toString().trim() ?? '';
          if (s.isNotEmpty) participants.add(s);
        }
      }
      if (idChofer.isNotEmpty) participants.add(idChofer);

      final existingJornada = (data['idJornada'] ?? '').toString().trim();
      final updates = <String, dynamic>{
        'status': 'En Ruta',
        'hitoActual': canonicalHito,
        'startDate': startIso,
        'startedAtServer': FieldValue.serverTimestamp(),
        'participantesUids': participants.toList(),
        'idJornada': existingJornada.isNotEmpty ? existingJornada : 'WEB_ADMIN',
        'vehicleDocId': tractorRef!.id,
        'hitos': FieldValue.arrayUnion([
          {
            'nombre': canonicalHito,
            'timestamp': startIso,
            'origen': 'web_admin_inicio',
            'adminUid': adminUid,
          }
        ]),
        'updatedAt': FieldValue.serverTimestamp(),
      };

      final rawTramos = data['tramos'];
      if (rawTramos is List && rawTramos.isNotEmpty) {
        final tramosList = rawTramos
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList();
        if (tramosList.isNotEmpty) {
          updates['tramos'] = syncTramosForMilestone(
            tramosList,
            TripMilestone.enRutaOrigen,
            startIso,
          );
        }
      }

      if (vehicleId != null && vehicleId.trim().isNotEmpty) {
        updates['vehicleId'] = vehicleId.trim().toUpperCase();
      }
      if (patenteRemolque != null && patenteRemolque.trim().isNotEmpty) {
        updates['patenteRemolque'] = patenteRemolque.trim().toUpperCase();
      }
      if (odometroInicial != null && odometroInicial.isFinite && odometroInicial > 0) {
        updates['odometroInicioTramo'] = odometroInicial;
      }

      // ESCRITURAS después de todas las lecturas
      tx.update(
        tractorRef,
        _buildVehicleHistoryStampPatch(
          existingData: tractorData,
          activityDate: effectiveStart,
          isMotorized: true,
          activeTripId: tripId,
        ),
      );
      tx.update(tripRef, updates);

      final auditEmpresa = tripEmpresa.isNotEmpty ? tripEmpresa : currentEmpresaId;
      recalcEmpresa = auditEmpresa;
      final log = AuditLogModel(
        id: auditId,
        idUsuario: adminUid,
        nombreUsuario: (adminNombre != null && adminNombre.trim().isNotEmpty)
            ? adminNombre.trim()
            : (currentUser?.nombre ?? 'Administrador'),
        idEmpresa: auditEmpresa,
        accion: 'INICIO_VIAJE_WEB',
        coleccion: 'viajes',
        documentoId: tripId,
        detalles: {
          'startDate': startIso,
          'idChofer': idChofer,
          'hitoActual': canonicalHito,
        },
        fecha: effectiveStart,
      );
      final auditPayload = log.toMap();
      auditPayload['fecha'] = FieldValue.serverTimestamp();
      tx.set(auditRef, auditPayload);
    });

    if (recalcEmpresa != null && recalcEmpresa!.isNotEmpty) {
      await _queueHistoricalRecalcIfNeeded(recalcEmpresa!, effectiveStart);
    }
  }

  /// Actualiza el hito operativo de un viaje `'En Ruta'` desde el panel Web (`ARQ-007`),
  /// sincronizando `tramos[].estado` y registrando auditoría atómica.
  Future<void> actualizarHitoDesdeWeb({
    required String tripId,
    required TripMilestone milestone,
    required String adminUid,
    String? adminNombre,
  }) async {
    if (milestone == TripMilestone.finalizado ||
        milestone == TripMilestone.cancelado ||
        milestone == TripMilestone.borrador ||
        milestone == TripMilestone.asignado) {
      throw ArgumentError(
        'El hito "${milestone.persistedValue}" no corresponde a un avance en ruta. Usa el flujo de cierre o anulación.',
      );
    }

    final tripRef = _firestore.collection('viajes').doc(tripId);
    final auditId = const Uuid().v4();
    final auditRef = _firestore.collection('auditoria').doc(auditId);
    final now = DateTime.now();
    final nowIso = TripModel.serializeStartDate(now);
    final canonicalHito = milestone.persistedValue;

    await _firestore.runTransaction<void>((tx) async {
      // TODAS las lecturas (tx.get) ANTES de cualquier escritura
      final tripSnap = await tx.get(tripRef);
      if (!tripSnap.exists || tripSnap.data() == null) {
        throw StateError('El viaje no existe.');
      }
      final data = tripSnap.data()!;
      final tripEmpresa = (data['idEmpresa'] ?? '').toString().trim();
      if (currentEmpresaId.isNotEmpty && tripEmpresa != currentEmpresaId) {
        throw StateError('El viaje no pertenece a la empresa activa.');
      }
      final currentStatus = (data['status'] ?? '').toString();
      if (currentStatus != 'En Ruta') {
        throw StateError(
          'Solo se pueden actualizar hitos en viajes En Ruta (estado actual: "$currentStatus").',
        );
      }

      final updates = <String, dynamic>{
        'hitoActual': canonicalHito,
        'hitos': FieldValue.arrayUnion([
          {
            'nombre': canonicalHito,
            'timestamp': nowIso,
            'origen': 'web_admin_hito',
            'adminUid': adminUid,
          }
        ]),
        'updatedAt': FieldValue.serverTimestamp(),
      };

      final rawTramos = data['tramos'];
      if (rawTramos is List && rawTramos.isNotEmpty) {
        final tramosList = rawTramos
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList();
        if (tramosList.isNotEmpty) {
          updates['tramos'] = syncTramosForMilestone(tramosList, milestone, nowIso);
        }
      }

      tx.update(tripRef, updates);

      final auditEmpresa = tripEmpresa.isNotEmpty ? tripEmpresa : currentEmpresaId;
      final log = AuditLogModel(
        id: auditId,
        idUsuario: adminUid,
        nombreUsuario: (adminNombre != null && adminNombre.trim().isNotEmpty)
            ? adminNombre.trim()
            : (currentUser?.nombre ?? 'Administrador'),
        idEmpresa: auditEmpresa,
        accion: 'ACTUALIZACION_HITO_WEB',
        coleccion: 'viajes',
        documentoId: tripId,
        detalles: {'hitoActual': canonicalHito},
        fecha: now,
      );
      final auditPayload = log.toMap();
      auditPayload['fecha'] = FieldValue.serverTimestamp();
      tx.set(auditRef, auditPayload);
    });
  }

  // Escucha en TIEMPO REAL todos los viajes de una jornada específica del chofer
  Stream<List<TripModel>> watchShiftTrips(String shiftId) {
    if (currentEmpresaId.isEmpty || currentChoferId.isEmpty) {
      return Stream.value(const <TripModel>[]);
    }
    return _firestore
        .collection('viajes')
        .where('idEmpresa', isEqualTo: currentEmpresaId)
        .where('idChofer', isEqualTo: currentChoferId)
        .where('idJornada', isEqualTo: shiftId)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) => TripModel.fromMap(doc.data(), doc.id)).toList();
    });
  }

  /// Obtiene los viajes de un conductor específico en el mes indicado fusionando
  /// y deduplicando por `trip.id`:
  /// 1) `idEmpresa == emp && idChofer == targetUid` (preserva 100% de viajes legacy).
  /// 2) `idEmpresa == emp && participantesUids arrayContains targetUid` (recupera relevos Tramo A).
  Future<List<TripModel>> getDriverTripsForMonth({
    required String idEmpresa,
    required String idChofer,
    required DateTime month,
  }) async {
    if (idEmpresa.isEmpty || idChofer.isEmpty) return const [];
    final monthStart = TripModel.serializeStartDate(DateTime(month.year, month.month, 1));
    final monthEnd = TripModel.serializeStartDate(DateTime(month.year, month.month + 1, 1));

    final results = await Future.wait([
      _firestore
          .collection('viajes')
          .where('idEmpresa', isEqualTo: idEmpresa)
          .where('idChofer', isEqualTo: idChofer)
          .where('startDate', isGreaterThanOrEqualTo: monthStart)
          .where('startDate', isLessThan: monthEnd)
          .orderBy('startDate', descending: true)
          .get(),
      _firestore
          .collection('viajes')
          .where('idEmpresa', isEqualTo: idEmpresa)
          .where('participantesUids', arrayContains: idChofer)
          .where('startDate', isGreaterThanOrEqualTo: monthStart)
          .where('startDate', isLessThan: monthEnd)
          .orderBy('startDate', descending: true)
          .get(),
    ]);

    final byId = <String, TripModel>{};
    for (final snap in results) {
      for (final d in snap.docs) {
        byId[d.id] = TripModel.fromMap(d.data(), d.id);
      }
    }
    final merged = byId.values.toList()
      ..sort((a, b) => b.startDate.compareTo(a.startDate));
    return merged;
  }

  /// Obtiene viajes recientes de los últimos [days] días (máx. [limit]) para baseline de tarifas.
  /// Para choferes (no ADMIN/SUPER_ADMIN) filtra estrictamente por `idChofer == currentChoferId`.
  Future<List<TripModel>> getRecentTripsForBaseline({
    int days = 90,
    int limit = 200,
  }) async {
    if (currentEmpresaId.isEmpty) return const [];
    final isAdmin = currentUser?.rol == 'ADMIN' || currentUser?.rol == 'SUPER_ADMIN';
    if (!isAdmin && currentChoferId.isEmpty) return const [];

    final cutoffIso = DateTime.now().subtract(Duration(days: days)).toIso8601String();
    Query<Map<String, dynamic>> query = _firestore
        .collection('viajes')
        .where('idEmpresa', isEqualTo: currentEmpresaId);
    if (!isAdmin) {
      query = query.where('idChofer', isEqualTo: currentChoferId);
    }
    final snap = await query
        .where('startDate', isGreaterThanOrEqualTo: cutoffIso)
        .orderBy('startDate', descending: true)
        .limit(limit)
        .get();
    return snap.docs.map((d) => TripModel.fromMap(d.data(), d.id)).toList();
  }

  /// Obtiene los destinos más frecuentes visitados por el chofer
  Future<List<String>> getFrequentDestinations({int limit = 5}) async {
    try {
      final snap = await _getQueryWithCacheFallback(
        _firestore
            .collection('viajes')
            .where('idEmpresa', isEqualTo: currentEmpresaId)
            .where('idChofer', isEqualTo: currentChoferId),
      );

      final countMap = <String, int>{};
      for (final doc in snap.docs) {
        final data = doc.data();
        final dest = (data['puntoDescarga'] ?? data['destination'] ?? '').toString().trim();
        if (dest.isNotEmpty && dest != 'Retiro Anticipado' && dest != 'Mantenimiento') {
          countMap[dest] = (countMap[dest] ?? 0) + 1;
        }
      }

      if (countMap.isEmpty) return [];

      final sorted = countMap.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));

      return sorted.take(limit).map((e) => e.key).toList();
    } catch (_) {
      return [];
    }
  }

  /// Agrega una parada intermedia a un viaje activo en ruta y reestructura los tramos
  Future<void> addIntermediateStopToActiveTrip({
    required String tripId,
    required String stopName,
    required TripModel currentTrip,
  }) async {
    final sanitizedStop = SecurityUtils.sanitizeText(stopName);
    if (sanitizedStop.isEmpty) return;

    final existingStops = List<String>.from(currentTrip.paradasIntermedias ?? []);
    existingStops.add(sanitizedStop);

    // Reconstruir tramos si el viaje es operativo
    List<Map<String, dynamic>>? newTramos;
    if (currentTrip.isOperativo) {
      final finalDest = currentTrip.puntoDescarga ?? currentTrip.destination;
      final freshLegs = RouteMissionService.buildMissionLegs(
        origin: currentTrip.origin,
        client: currentTrip.client,
        puntoDescarga: finalDest,
        paradasIntermedias: existingStops,
        tipoOperacion: currentTrip.tipoOperacion,
      );

      // Si ya existían tramos, preservar el estado completado de los que ya pasaron
      if (currentTrip.tramos != null && currentTrip.tramos!.isNotEmpty) {
        final oldTramos = currentTrip.tramos!;
        newTramos = [];
        for (int i = 0; i < freshLegs.length; i++) {
          final leg = Map<String, dynamic>.from(freshLegs[i]);
          if (i < oldTramos.length && oldTramos[i]['estado'] == 'completado') {
            leg['estado'] = 'completado';
            leg['horaInicio'] = oldTramos[i]['horaInicio'];
            leg['horaFin'] = oldTramos[i]['horaFin'];
            leg['kmGps'] = oldTramos[i]['kmGps'];
          }
          newTramos.add(leg);
        }
        // Asegurar que al menos un tramo no completado quede 'en_ruta'
        final hasActive = newTramos.any((t) => t['estado'] == 'en_ruta');
        if (!hasActive) {
          final firstPending = newTramos.indexWhere((t) => t['estado'] == 'pendiente');
          if (firstPending >= 0) {
            newTramos[firstPending]['estado'] = 'en_ruta';
            newTramos[firstPending]['horaInicio'] = DateTime.now().toIso8601String();
          }
        }
      } else {
        newTramos = freshLegs;
      }
    }

    final stopGeocerca = RouteMissionService.findGeofenceForClient(sanitizedStop) ??
        RouteMissionService.findGeofenceForDestination(sanitizedStop);
    final stopEvent = <String, dynamic>{
      'nombre': 'Parada agregada: $sanitizedStop',
      'tipo': 'parada_agregada',
      'timestamp': DateTime.now().toIso8601String(),
      'geocerca': ?stopGeocerca,
    };

    final updates = <String, dynamic>{
      'paradasIntermedias': existingStops,
      // Preserva `hitoActual` sin sobrescribirlo con texto libre (ARQ-004)
      'hitos': FieldValue.arrayUnion([stopEvent]),
    };
    if (newTramos != null) {
      updates['tramos'] = newTramos;
    }

    _lastWriteWasQueuedOffline = false;
    await _awaitWriteOfflineSafe(
      _firestore.collection('viajes').doc(tripId).update(updates),
    );

    await _logAction(
      accion: 'AGREGAR_PARADA_INTERMEDIA',
      coleccion: 'viajes',
      documentoId: tripId,
      detalles: {'stop': sanitizedStop, 'totalStops': existingStops.length},
    );
  }

  /// Obtiene los viajes operativos realizados del chofer en el rango calendario EXACTO
  /// `[start 00:00:00.000, end 23:59:59.999]` (sin desfase `±1 día` e inmune a DST — `CNT-015`, `CNT-018`).
  /// Sin `Source.server` forzado (`PRF-025` / hallazgo B07B #2): responde fluidamente desde caché offline.
  Future<List<TripModel>> getTripsByDateRange(DateTime start, DateTime end) async {
    final startDay = DateTime(start.year, start.month, start.day);
    final endDay = DateTime(end.year, end.month, end.day);
    if (endDay.isBefore(startDay)) {
      return const [];
    }
    final rangeStart = DateTime(startDay.year, startDay.month, startDay.day, 0, 0, 0, 0);
    final rangeEndExclusive = DateTime(endDay.year, endDay.month, endDay.day + 1, 0, 0, 0, 0);

    final snapshot = await _getQueryWithCacheFallback(
      _firestore
          .collection('viajes')
          .where('idEmpresa', isEqualTo: currentEmpresaId)
          .where('idChofer', isEqualTo: currentChoferId),
    );

    final trips = snapshot.docs.map((doc) => TripModel.fromMap(doc.data(), doc.id)).toList();

    return trips.where((t) {
      return t.isRealizadoOperativo &&
          !t.startDate.isBefore(rangeStart) &&
          t.startDate.isBefore(rangeEndExclusive);
    }).toList();
  }

  /// Obtiene datos del tenant (`empresas/{idEmpresa}`) para encabezados PDF (Razón Social y RUT — `CNT-019`).
  Future<CompanyModel?> getCompany([String? idEmpresaOverride]) async {
    final targetId = (idEmpresaOverride != null && idEmpresaOverride.trim().isNotEmpty)
        ? idEmpresaOverride.trim()
        : currentEmpresaId;
    if (targetId.isEmpty) return null;
    try {
      final doc = await _getDocWithCacheFallback(
        _firestore.collection('empresas').doc(targetId),
      );
      if (!doc.exists || doc.data() == null) return null;
      return CompanyModel.fromMap(doc.data()!, doc.id);
    } catch (_) {
      return null;
    }
  }

  // Escucha en TIEMPO REAL los gastos recientes
  Stream<List<ExpenseModel>> watchRecentExpenses() {
    return _firestore
        .collection('gastos')
        .where('idEmpresa', isEqualTo: currentEmpresaId)
        .where('idChofer', isEqualTo: currentChoferId)
        .orderBy('date', descending: true)
        .limit(50)
        .snapshots()
        .map((snapshot) {
      _recordSnapshotMetadata(snapshot.metadata);
      return snapshot.docs.map((doc) => ExpenseModel.fromMap(doc.data(), doc.id)).toList();
    });
  }

  /// Obtiene de forma puntual (`.get()`) cargas parciales de combustible del chofer/vehículo
  /// desde [sinceDate] (o últimos 60 días si es `null`), acotadas a [limit] documentos.
  /// Usa el índice existente `gastos (idEmpresa ASC, idChofer ASC, date DESC)` y filtra vehículo/tipo en memoria
  /// respetando `isOwner()`. Para camiones compartidos entre varios choferes, `recordFuelExpense` acumula
  /// además atómicamente los litros parciales en `vehiculos.litrosParcialesAcumulados` / `litrosParcialesAuxiliarAcumulados`.
  Future<List<ExpenseModel>> getPartialFuelExpensesSince({
    required String vehicleId,
    String? driverUid,
    String? idEmpresaOverride,
    String? vehiclePlate,
    DateTime? sinceDate,
    String destinoCombustible = 'CAMION',
    int limit = 30,
  }) async {
    final effectiveEmpresa = (idEmpresaOverride != null && idEmpresaOverride.trim().isNotEmpty)
        ? idEmpresaOverride.trim()
        : currentEmpresaId;
    final effectiveDriverUid = (driverUid ?? currentChoferId).trim();
    if (effectiveEmpresa.isEmpty || effectiveDriverUid.isEmpty) return const [];
    final effectiveSince =
        sinceDate ?? DateTime.now().subtract(const Duration(days: 60));
    final sinceIso = effectiveSince.toIso8601String();
    final targetDestino = destinoCombustible.trim().toUpperCase();
    final normTargetPlate = TmsBackbone.normalizePlate(vehiclePlate);

    final snapshot = await _getQueryWithCacheFallback(
      _firestore
          .collection('gastos')
          .where('idEmpresa', isEqualTo: effectiveEmpresa)
          .where('idChofer', isEqualTo: effectiveDriverUid)
          .where('date', isGreaterThan: sinceIso)
          .orderBy('date', descending: true)
          .limit(limit),
    );

    return snapshot.docs
        .map((doc) => ExpenseModel.fromMap(doc.data(), doc.id))
        .where((exp) {
          if (exp.type.trim().toLowerCase() != 'combustible') return false;
          if (exp.isFullTank) return false;
          final expDest = (exp.destinoCombustible ?? 'CAMION').trim().toUpperCase();
          if (expDest != targetDestino) return false;
          if (!exp.date.isAfter(effectiveSince)) return false;

          final matchId = exp.vehicleId == vehicleId;
          final matchPlate = vehiclePlate != null &&
              vehiclePlate.isNotEmpty &&
              (exp.vehicleId == vehiclePlate ||
                  (normTargetPlate.isNotEmpty &&
                      TmsBackbone.normalizePlate(exp.vehicleId) == normTargetPlate));
          return matchId || matchPlate;
        })
        .toList();
  }

  /// Registra una carga de combustible (parcial o Full Tank, `CAMION` o `AUXILIAR`) de forma atómica
  /// con actualización estrictamente separada del estanque correspondiente en `vehiculos` (`CNT-033`, `CNT-034`, `CNT-035`).
  ///
  /// - Cargas parciales (`!isFullTank`) acumulan litros en `litrosParcialesAcumulados` (tracto) o
  ///   `litrosParcialesAuxiliarAcumulados` (auxiliar) sin reiniciar `ultimoLlenadoKm`/`ultimoLlenadoHorometroAuxiliar`.
  /// - Cargas Full Tank (`isFullTank`) suman las parciales acumuladas (incluso de otros conductores en camiones
  ///   compartidos, sin leer `gastos` ajenos), calculan `km/L` (tracto) o `L/h` (auxiliar), protegen contra
  ///   odómetro/horómetro regresivo (`delta <= 0`) y reinician el acumulador parcial a `0.0`.
  /// - Solo escribe claves presentes en la allowlist `vehiculos.update` de `firestore.rules`.
  Future<FuelFillRecordResult> recordFuelExpense({
    required ExpenseModel expense,
    required VehicleModel targetVehicle,
    bool isAdminOverride = false,
    String? adminUid,
    String? adminNombre,
  }) async {
    if (!expense.amount.isFinite || expense.amount <= 0) {
      throw ArgumentError('El monto del gasto debe ser mayor a 0.');
    }
    final litros = expense.litros;
    if (litros == null || !litros.isFinite || litros <= 0) {
      throw ArgumentError('Los litros cargados deben ser mayores a 0.');
    }
    if (litros > 2000) {
      throw ArgumentError('Los litros cargados ($litros L) superan el tope máximo permitido (2.000 L).');
    }

    final rawDestino = (expense.destinoCombustible ?? '').trim().toUpperCase();
    final isAux = rawDestino == 'AUXILIAR' ||
        (rawDestino.isEmpty && targetVehicle.isSemirremolque);
    // Candado 1 (Bloque 3B): un semirremolque jamás carga combustible de tracción ni combustible sin equipo auxiliar
    AntiFraudGuardService.assertExpenseAllowedForVehicle(
      expense: expense.copyWith(
        type: 'Combustible',
        destinoCombustible: isAux ? 'AUXILIAR' : 'CAMION',
      ),
      vehicle: targetVehicle,
    );

    final tankCapRaw = isAux
        ? (targetVehicle.capacidadEstanqueAuxiliar ?? 200.0)
        : targetVehicle.capacidadEstanqueLitros;
    final tankCap = (tankCapRaw.isFinite && tankCapRaw > 0) ? tankCapRaw : (isAux ? 200.0 : 600.0);
    final maxAllowedLitros = tankCap * 1.05;
    if (litros > maxAllowedLitros) {
      throw ArgumentError(
        'Los litros ingresados (${litros.toStringAsFixed(1)} L) superan la capacidad máxima permitida del estanque '
        '(${maxAllowedLitros.toStringAsFixed(0)} L, 105% de ${tankCap.toStringAsFixed(0)} L).',
      );
    }

    final effectiveEmpresa =
        expense.idEmpresa.trim().isNotEmpty ? expense.idEmpresa.trim() : currentEmpresaId;
    if (effectiveEmpresa.isEmpty) {
      throw ArgumentError('idEmpresa es obligatorio para registrar una carga de combustible.');
    }

    final effectiveAdminUid = (adminUid != null && adminUid.trim().isNotEmpty)
        ? adminUid.trim()
        : (expense.creadoPorAdminUid ?? currentChoferId);

    final effectiveTipoDoc = (expense.tipoDocumento != null &&
            ExpenseModel.tiposDocumentoValidos.contains(expense.tipoDocumento))
        ? expense.tipoDocumento!
        : (expense.isExento ? ExpenseModel.docFacturaExenta : ExpenseModel.docFacturaAfecta);
    final effectiveIsExento = ExpenseModel.isExentoForTipoDocumento(effectiveTipoDoc);

    final String effectiveRegimen;
    if (isAux) {
      effectiveRegimen = ExpenseModel.regimenAuxiliarGenset;
    } else if (expense.regimenCombustible != null &&
        ExpenseModel.regimenesCombustibleValidos.contains(expense.regimenCombustible) &&
        expense.regimenCombustible != ExpenseModel.regimenAuxiliarGenset) {
      effectiveRegimen = expense.regimenCombustible!;
    } else {
      effectiveRegimen = ExpenseModel.isLightVehicleForIepd(targetVehicle)
          ? ExpenseModel.regimenVehiculoLiviano
          : ExpenseModel.regimenCamion;
    }

    final vehicleRef = await _resolveVehicleRef(
      targetVehicle.id.isNotEmpty ? targetVehicle.id : targetVehicle.patente,
      effectiveEmpresa,
    );

    // Respaldo de cargas parciales propias legacy (solo si el acumulador del vehículo aún está en 0.0)
    double legacyOwnPartials = 0.0;
    if (expense.isFullTank) {
      try {
        final sinceDate = isAux
            ? targetVehicle.ultimoLlenadoFechaAuxiliar
            : targetVehicle.ultimoLlenadoFecha;
        final lookupDriverUid =
            expense.idChofer.trim().isNotEmpty ? expense.idChofer.trim() : (isAdminOverride ? '' : currentChoferId);
        if (sinceDate != null && lookupDriverUid.isNotEmpty) {
          final ownPartials = await getPartialFuelExpensesSince(
            vehicleId: targetVehicle.id,
            idEmpresaOverride: effectiveEmpresa,
            driverUid: lookupDriverUid,
            vehiclePlate: targetVehicle.patente,
            sinceDate: sinceDate,
            destinoCombustible: isAux ? 'AUXILIAR' : 'CAMION',
            limit: 30,
          );
          for (final p in ownPartials) {
            if (p.litros != null && p.litros!.isFinite && p.litros! > 0) {
              legacyOwnPartials += p.litros!;
            }
          }
        }
      } catch (_) {}
    }

    final effectiveExpenseId = expense.id.trim().isNotEmpty
        ? expense.id.trim()
        : 'EXP-${DateTime.now().millisecondsSinceEpoch}-${const Uuid().v4().substring(0, 6)}';
    final expenseRef = _firestore.collection('gastos').doc(effectiveExpenseId);
    final auditId = const Uuid().v4();
    final auditRef = _firestore.collection('auditoria').doc(auditId);

    late ExpenseModel persistedExpense;
    double? calcRendimiento;
    double? calcDelta;
    double appliedPartials = 0.0;
    double? calcCompDiffPct;
    bool vehUpdated = false;
    String? warningMsg;

    Map<String, dynamic> buildFuelMutation(VehicleModel liveVeh) {
      calcRendimiento = null;
      calcDelta = null;
      appliedPartials = 0.0;
      calcCompDiffPct = null;
      warningMsg = null;

      final vehiclePatch = <String, dynamic>{
        'tieneHistorialOperativo': true,
      };

      if (isAux) {
        final horo = expense.horometroAtFill;
        final prevUltHoro = liveVeh.effectiveUltimoLlenadoHorometroAuxiliar;
        final prevCurHoro = liveVeh.horometroActualAuxiliar;

        if (horo != null && (!horo.isFinite || horo < 0)) {
          throw ArgumentError('El horómetro del equipo auxiliar debe ser un número mayor o igual a 0.');
        }

        if (horo != null && prevCurHoro != null && horo < prevCurHoro) {
          warningMsg =
              'El horómetro ingresado (${horo.toStringAsFixed(1)} h) es menor al actual (${prevCurHoro.toStringAsFixed(1)} h); se guardó el gasto sin retroceder el horómetro.';
        } else if (horo != null) {
          vehiclePatch['horometroActualAuxiliar'] = horo;
        }

        if (!expense.isFullTank) {
          final currentAcc = liveVeh.litrosParcialesAuxiliarAcumulados.isFinite &&
                  liveVeh.litrosParcialesAuxiliarAcumulados > 0
              ? liveVeh.litrosParcialesAuxiliarAcumulados
              : 0.0;
          vehiclePatch['litrosParcialesAuxiliarAcumulados'] =
              double.parse((currentAcc + litros).toStringAsFixed(2));
        } else {
          final accAux = liveVeh.litrosParcialesAuxiliarAcumulados.isFinite &&
                  liveVeh.litrosParcialesAuxiliarAcumulados > 0
              ? liveVeh.litrosParcialesAuxiliarAcumulados
              : legacyOwnPartials;
          appliedPartials = accAux;
          final totalLiters = accAux + litros;

          if (horo != null && prevUltHoro != null) {
            final deltaHoras = horo - prevUltHoro;
            if (deltaHoras > 0 && deltaHoras.isFinite && totalLiters > 0) {
              final rawLph = totalLiters / deltaHoras;
              if (rawLph.isFinite && rawLph > 0) {
                calcDelta = double.parse(deltaHoras.toStringAsFixed(2));
                calcRendimiento = double.parse(rawLph.toStringAsFixed(2));
              }
            } else {
              warningMsg =
                  'Horómetro sin avance respecto al último Full Tank auxiliar (${prevUltHoro.toStringAsFixed(1)} h); gasto guardado sin recalcular L/h.';
            }
          }

          vehiclePatch['tanqueAuxiliarCalibrado'] = true;
          vehiclePatch['ultimoLlenadoFechaAuxiliar'] = expense.date.toIso8601String();
          if (horo != null && (prevUltHoro == null || horo >= prevUltHoro)) {
            vehiclePatch['ultimoLlenadoHorometroAuxiliar'] = horo;
            vehiclePatch['ultimoLlenadoHorometroAux'] = horo;
          }
          if (calcRendimiento != null && calcRendimiento! > 0 && calcRendimiento!.isFinite) {
            vehiclePatch['ultimoRendimientoAuxiliarLph'] = calcRendimiento;
          }
          vehiclePatch['litrosParcialesAuxiliarAcumulados'] = 0.0;
        }
      } else {
        // Estanque principal del tracto (`CAMION`)
        final odo = expense.odometerAtFill;
        final prevUltKm = liveVeh.ultimoLlenadoKm;
        final prevCurOdo = liveVeh.currentOdometer;

        if (odo != null && (!odo.isFinite || odo < 0)) {
          throw ArgumentError('El odómetro debe ser un número mayor o igual a 0.');
        }

        if (odo != null && odo < prevCurOdo) {
          warningMsg =
              'El odómetro ingresado (${odo.toStringAsFixed(0)} km) es menor al actual (${prevCurOdo.toStringAsFixed(0)} km); se guardó el gasto sin retroceder el odómetro.';
        } else if (odo != null) {
          vehiclePatch['currentOdometer'] = odo;
        }

        if (!expense.isFullTank) {
          final currentAcc = liveVeh.litrosParcialesAcumulados.isFinite &&
                  liveVeh.litrosParcialesAcumulados > 0
              ? liveVeh.litrosParcialesAcumulados
              : 0.0;
          vehiclePatch['litrosParcialesAcumulados'] =
              double.parse((currentAcc + litros).toStringAsFixed(2));
        } else {
          final accMain = liveVeh.litrosParcialesAcumulados.isFinite &&
                  liveVeh.litrosParcialesAcumulados > 0
              ? liveVeh.litrosParcialesAcumulados
              : legacyOwnPartials;
          appliedPartials = accMain;
          final totalLiters = accMain + litros;

          double? factorCorr;
          if (odo != null && prevUltKm != null) {
            final deltaKm = odo - prevUltKm;
            if (deltaKm > 0 && deltaKm.isFinite && totalLiters > 0) {
              final rawKmL = deltaKm / totalLiters;
              if (rawKmL.isFinite && rawKmL > 0) {
                calcDelta = double.parse(deltaKm.toStringAsFixed(1));
                calcRendimiento = double.parse(rawKmL.toStringAsFixed(2));
                final compL100 = expense.onboardComputerL100km;
                if (compL100 != null && compL100.isFinite && compL100 > 0) {
                  final compKmL = 100.0 / compL100;
                  calcCompDiffPct = double.parse(
                    (((calcRendimiento! - compKmL) / compKmL) * 100.0).toStringAsFixed(1),
                  );
                  factorCorr = double.parse((calcRendimiento! / compKmL).toStringAsFixed(3));
                }
              }
            } else {
              warningMsg =
                  'Odómetro sin avance respecto al último Full Tank (${prevUltKm.toStringAsFixed(0)} km); gasto guardado sin recalcular rendimiento.';
            }
          }

          vehiclePatch['tanqueCalibrado'] = true;
          vehiclePatch['ultimoLlenadoFecha'] = expense.date.toIso8601String();
          if (odo != null && (prevUltKm == null || odo >= prevUltKm)) {
            vehiclePatch['ultimoLlenadoKm'] = odo;
          }
          if (calcRendimiento != null && calcRendimiento! > 0 && calcRendimiento!.isFinite) {
            vehiclePatch['ultimoRendimientoReal'] = calcRendimiento;
          }
          if (expense.onboardComputerL100km != null &&
              expense.onboardComputerL100km!.isFinite &&
              expense.onboardComputerL100km! > 0) {
            vehiclePatch['ultimoComputadorAbordoL100km'] = expense.onboardComputerL100km;
          }
          if (factorCorr != null && factorCorr.isFinite && factorCorr > 0) {
            vehiclePatch['factorCorreccionComputador'] = factorCorr;
          }
          vehiclePatch['litrosParcialesAcumulados'] = 0.0;
        }
      }

      persistedExpense = expense.copyWith(
        id: effectiveExpenseId,
        idEmpresa: effectiveEmpresa,
        type: 'Combustible',
        vehicleId: (expense.vehicleId != null && expense.vehicleId!.trim().isNotEmpty)
            ? expense.vehicleId!.trim()
            : (liveVeh.patente.trim().isNotEmpty ? liveVeh.patente.trim() : liveVeh.id),
        vehicleDocId: (expense.vehicleDocId != null && expense.vehicleDocId!.trim().isNotEmpty)
            ? expense.vehicleDocId!.trim()
            : liveVeh.id,
        destinoCombustible: isAux ? 'AUXILIAR' : 'CAMION',
        tipoDocumento: effectiveTipoDoc,
        isExento: effectiveIsExento,
        regimenCombustible: effectiveRegimen,
        kmRecorridosTramo: calcDelta ?? expense.kmRecorridosTramo,
        rendimientoTramo: calcRendimiento ?? expense.rendimientoTramo,
        litrosCargasIntermedias: appliedPartials > 0 ? appliedPartials : expense.litrosCargasIntermedias,
        variacionComputadorPct: calcCompDiffPct ?? expense.variacionComputadorPct,
        creadoDesdeWeb: isAdminOverride ? true : expense.creadoDesdeWeb,
        creadoPorAdminUid: isAdminOverride ? effectiveAdminUid : expense.creadoPorAdminUid,
      );

      return vehiclePatch;
    }

    _lastWriteWasQueuedOffline = false;
    try {
      await _firestore.runTransaction<void>((tx) async {
        // TODAS las lecturas (tx.get) ANTES de cualquier escritura
        final existingExpSnap = await tx.get(expenseRef);
        final vehSnap = vehicleRef != null ? await tx.get(vehicleRef) : null;

        if (existingExpSnap.exists) {
          throw StateError('Esta carga de combustible ya fue registrada ($effectiveExpenseId).');
        }

        final liveVeh = (vehSnap != null && vehSnap.exists && vehSnap.data() != null)
            ? VehicleModel.fromMap(vehSnap.data()!, vehSnap.id)
            : targetVehicle;

        AntiFraudGuardService.assertExpenseAllowedForVehicle(
          expense: expense.copyWith(
            type: 'Combustible',
            destinoCombustible: isAux ? 'AUXILIAR' : 'CAMION',
          ),
          vehicle: liveVeh,
        );

        final vehiclePatch = buildFuelMutation(liveVeh);

        // TODAS las escrituras DESPUÉS de todas las lecturas
        tx.set(expenseRef, persistedExpense.toMap());

        if (vehicleRef != null && (vehSnap?.exists ?? false) && vehiclePatch.isNotEmpty) {
          tx.update(vehicleRef, vehiclePatch);
          vehUpdated = true;
        }

        if (isAdminOverride) {
          final log = AuditLogModel(
            id: auditId,
            idUsuario: effectiveAdminUid.isNotEmpty ? effectiveAdminUid : 'admin',
            nombreUsuario: (adminNombre != null && adminNombre.trim().isNotEmpty)
                ? adminNombre.trim()
                : (currentUser?.nombre ?? 'Administrador'),
            idEmpresa: effectiveEmpresa,
            accion: 'REGISTRO_COMBUSTIBLE_WEB',
            coleccion: 'gastos',
            documentoId: effectiveExpenseId,
            detalles: {
              'vehicleId': liveVeh.id,
              'patente': liveVeh.patente,
              'idChofer': persistedExpense.idChofer,
              'destinoCombustible': persistedExpense.destinoCombustible,
              'regimenCombustible': persistedExpense.regimenCombustible,
              'tipoDocumento': persistedExpense.tipoDocumento,
              'litros': litros,
              'amount': persistedExpense.amount,
              'isFullTank': persistedExpense.isFullTank,
              'rendimientoTramo': ?calcRendimiento,
              'tripId': ?persistedExpense.tripId,
            },
            fecha: DateTime.now(),
          );
          final auditPayload = log.toMap();
          auditPayload['fecha'] = FieldValue.serverTimestamp();
          tx.set(auditRef, auditPayload);
        }
      }).timeout(_transactionTimeout);
    } catch (e) {
      if (!isAdminOverride && _isOfflineNetworkError(e)) {
        // Respaldo offline-first en cabina (`PRF-025`): WriteBatch atómico en caché local sin perder la carga
        final vehiclePatch = buildFuelMutation(targetVehicle);
        final batch = _firestore.batch();
        batch.set(expenseRef, persistedExpense.toMap());
        if (vehicleRef != null && vehiclePatch.isNotEmpty) {
          batch.update(vehicleRef, vehiclePatch);
          vehUpdated = true;
        }
        await _awaitWriteOfflineSafe(batch.commit());
        _markWriteQueuedOffline();
      } else {
        rethrow;
      }
    }

    await _queueHistoricalRecalcIfNeeded(
      persistedExpense.idEmpresa,
      persistedExpense.date,
    );

    return FuelFillRecordResult(
      expense: persistedExpense,
      rendimientoTramo: calcRendimiento,
      kmRecorridosTramo: calcDelta,
      litrosIntermediosAplicados: appliedPartials,
      variacionComputadorPct: calcCompDiffPct,
      vehicleUpdated: vehUpdated,
      warningMessage: warningMsg,
    );
  }

  /// Consulta los gastos de peaje del propio chofer en la ventana del viaje usando el índice
  /// desplegado `gastos (idEmpresa ASC, idChofer ASC, date DESC)` (compatible con `isOwner()`).
  Future<List<ExpenseModel>> getDriverTollsForTrip({
    required String idEmpresa,
    required String idChofer,
    required DateTime since,
    String? tripId,
    String? idJornada,
    int limit = 50,
  }) async {
    if (idEmpresa.isEmpty || idChofer.isEmpty) return const [];
    final lowerIso = since.subtract(const Duration(days: 1)).toIso8601String();
    final snap = await _getQueryWithCacheFallback(
      _firestore
          .collection('gastos')
          .where('idEmpresa', isEqualTo: idEmpresa)
          .where('idChofer', isEqualTo: idChofer)
          .where('date', isGreaterThanOrEqualTo: lowerIso)
          .orderBy('date', descending: true)
          .limit(limit),
    );

    return snap.docs
        .map((d) => ExpenseModel.fromMap(d.data(), d.id))
        .where((e) {
          if (e.type.trim().toLowerCase() != 'peaje') return false;
          if (tripId != null && tripId.trim().isNotEmpty) {
            if (e.tripId == tripId) return true;
            // Incluir peajes manuales de la misma jornada registrados sin tripId dentro de la ventana del viaje
            if ((e.tripId == null || e.tripId!.trim().isEmpty) &&
                idJornada != null &&
                idJornada.trim().isNotEmpty &&
                e.idJornada == idJornada &&
                !e.date.isBefore(since.subtract(const Duration(minutes: 15)))) {
              return true;
            }
            return false;
          }
          if (idJornada != null && idJornada.trim().isNotEmpty) {
            return e.idJornada == idJornada;
          }
          return true;
        })
        .toList();
  }

  /// Determina si [candidate] coincide con un peaje ya persistido en [existingTolls] (`CNT-036`),
  /// respetando pasadas de ida y vuelta por la misma plaza separadas por `> 20 min` o con distinto sentido.
  static ExpenseModel? findDuplicateToll({
    required ExpenseModel candidate,
    required List<ExpenseModel> existingTolls,
    String? sentido,
    bool isGpsPass = false,
    Set<String> alreadyMatchedIds = const {},
  }) {
    final candFp = candidate.peajeFingerprint?.trim() ?? '';
    final candNorm = ExpenseModel.normalizePeajeName(candidate.description);
    final candSentido = ExpenseModel.normalizePeajeSentido(sentido);
    final candAmt = candidate.amount.round();

    String extractSentidoFromFp(String? fp) {
      if (fp == null || fp.isEmpty) return '';
      final match = RegExp(r'\|dir:([^|]+)').firstMatch(fp);
      return match?.group(1) ?? '';
    }

    bool isGpsFp(String? fp) => fp != null && fp.contains('|b20:');

    for (final existing in existingTolls) {
      if (alreadyMatchedIds.contains(existing.id)) continue;
      if (existing.type.trim().toLowerCase() != 'peaje') continue;

      final existFp = existing.peajeFingerprint?.trim() ?? '';
      if (candFp.isNotEmpty && existFp.isNotEmpty && candFp == existFp) {
        return existing;
      }

      // Verificar alcance compatible (mismo tripId, o uno de ellos sin tripId en la misma jornada)
      final candTrip = candidate.tripId?.trim() ?? '';
      final existTrip = existing.tripId?.trim() ?? '';
      if (candTrip.isNotEmpty && existTrip.isNotEmpty && candTrip != existTrip) {
        continue;
      }

      final existSentido = extractSentidoFromFp(existFp);
      // Si ambos especifican sentidos distintos (ej. norte_a_sur vs sur_a_norte), son pasadas ida/vuelta distintas
      if (candSentido.isNotEmpty && existSentido.isNotEmpty && candSentido != existSentido) {
        continue;
      }

      final diffMin = candidate.date.difference(existing.date).inMinutes.abs();
      final bothGps = isGpsPass && isGpsFp(existFp);
      // En dos pasadas GPS por la misma plaza con > 20 min de separación (ida y vuelta), permitir ambas
      if (bothGps && diffMin > 20) {
        continue;
      }

      final existNorm = ExpenseModel.normalizePeajeName(existing.description);
      final samePlaza = candNorm.isNotEmpty &&
          existNorm.isNotEmpty &&
          (candNorm == existNorm ||
              candNorm.contains(existNorm) ||
              existNorm.contains(candNorm));

      if (samePlaza) {
        // Si ambos son manuales en el mismo viaje y están separados > 20 min con monto distinto, permitir;
        // si tienen mismo monto o ventana <= 20 min, o uno es manual y otro GPS de cierre, es duplicado.
        if (!isGpsPass && !isGpsFp(existFp) && diffMin > 20 && candAmt != existing.amount.round()) {
          continue;
        }
        return existing;
      }

      // Respaldo: si uno de los dos se registró de forma genérica ("Peaje") en el mismo viaje con monto idéntico
      final sameTripStrict = candTrip.isNotEmpty && candTrip == existTrip;
      final oneGeneric = candNorm.isEmpty || existNorm.isEmpty;
      if (sameTripStrict && oneGeneric && candAmt > 0 && candAmt == existing.amount.round()) {
        return existing;
      }
    }

    return null;
  }

  /// Consulta peajes de la empresa en la ventana de un viaje (solo para flujo Admin Web),
  /// reutilizando el índice compuesto ya desplegado `gastos (idEmpresa ASC, date ASC)` (0 índices nuevos).
  Future<List<ExpenseModel>> _getCompanyTollsForTripWindow({
    required String idEmpresa,
    required DateTime anchorDate,
    DateTime? secondaryDate,
    String? tripId,
    String? idJornada,
    int limit = 200,
  }) async {
    if (idEmpresa.isEmpty) return const [];
    final earliest = (secondaryDate != null && secondaryDate.isBefore(anchorDate))
        ? secondaryDate
        : anchorDate;
    final latest = (secondaryDate != null && secondaryDate.isAfter(anchorDate))
        ? secondaryDate
        : anchorDate;
    final lowerIso = earliest.subtract(const Duration(days: 2)).toIso8601String();
    final upperIso = latest.add(const Duration(days: 3)).toIso8601String();

    final snap = await _firestore
        .collection('gastos')
        .where('idEmpresa', isEqualTo: idEmpresa)
        .where('date', isGreaterThanOrEqualTo: lowerIso)
        .where('date', isLessThanOrEqualTo: upperIso)
        .limit(limit)
        .get();

    final cleanTripId = tripId?.trim() ?? '';
    final cleanJornada = idJornada?.trim() ?? '';

    return snap.docs
        .map((d) => ExpenseModel.fromMap(d.data(), d.id))
        .where((e) {
          if (e.type.trim().toLowerCase() != 'peaje') return false;
          if (cleanTripId.isNotEmpty) {
            if (e.tripId == cleanTripId) return true;
            if ((e.tripId == null || e.tripId!.trim().isEmpty) &&
                cleanJornada.isNotEmpty &&
                e.idJornada == cleanJornada &&
                !e.date.isBefore(earliest.subtract(const Duration(minutes: 15)))) {
              return true;
            }
            return false;
          }
          if (cleanJornada.isNotEmpty) {
            return e.idJornada == cleanJornada;
          }
          return true;
        })
        .toList();
  }

  /// Guarda un gasto de peaje verificando previamente que no exista un duplicado en el viaje/jornada (`CNT-036`),
  /// preservando estrictamente `isExento: true`, `tipoDocumento: 'COMPROBANTE_PEAJE'` y `amount > 0`.
  /// En modo Admin Web (`isAdminOverride: true`) verifica duplicados a nivel empresa en la ventana del viaje,
  /// registra `creadoDesdeWeb: true` + `creadoPorAdminUid` + `auditoria` atómica con `FieldValue.serverTimestamp()`.
  Future<TollSaveResult> addTollExpenseIfNotDuplicate({
    required ExpenseModel expense,
    String? sentido,
    bool isGpsPass = false,
    DateTime? tripStartDate,
    bool isAdminOverride = false,
    String? adminUid,
    String? adminNombre,
  }) async {
    if (!expense.amount.isFinite || expense.amount <= 0) {
      throw ArgumentError('El monto del peaje debe ser mayor a 0.');
    }

    final effectiveEmpresa =
        expense.idEmpresa.trim().isNotEmpty ? expense.idEmpresa.trim() : currentEmpresaId;
    if (effectiveEmpresa.isEmpty) {
      throw ArgumentError('idEmpresa es obligatorio para registrar un peaje.');
    }
    final effectiveChofer =
        expense.idChofer.trim().isNotEmpty ? expense.idChofer.trim() : (isAdminOverride ? '' : currentChoferId);
    final effectiveAdminUid = (adminUid != null && adminUid.trim().isNotEmpty)
        ? adminUid.trim()
        : (expense.creadoPorAdminUid ?? currentChoferId);
    final effectiveId = expense.id.trim().isNotEmpty
        ? expense.id.trim()
        : 'EXP-PEAJE-${DateTime.now().millisecondsSinceEpoch}-${const Uuid().v4().substring(0, 6)}';

    final fingerprint = (expense.peajeFingerprint != null && expense.peajeFingerprint!.trim().isNotEmpty)
        ? expense.peajeFingerprint!.trim()
        : ExpenseModel.buildPeajeFingerprint(
            tripId: expense.tripId,
            idJornada: expense.idJornada,
            plazaOrDescription: expense.description,
            sentido: sentido,
            passTime: expense.date,
            amount: expense.amount,
            includeTimeBucket: isGpsPass,
          );

    final normalizedToll = expense.copyWith(
      id: effectiveId,
      idEmpresa: effectiveEmpresa,
      idChofer: effectiveChofer,
      type: 'Peaje',
      isExento: true,
      tipoDocumento: ExpenseModel.docComprobantePeaje,
      peajeFingerprint: fingerprint,
      creadoDesdeWeb: isAdminOverride ? true : expense.creadoDesdeWeb,
      creadoPorAdminUid: isAdminOverride ? effectiveAdminUid : expense.creadoPorAdminUid,
    );

    final existingTolls = isAdminOverride
        ? await _getCompanyTollsForTripWindow(
            idEmpresa: effectiveEmpresa,
            anchorDate: tripStartDate ?? normalizedToll.date,
            secondaryDate: normalizedToll.date,
            tripId: normalizedToll.tripId,
            idJornada: normalizedToll.idJornada,
          )
        : await getDriverTollsForTrip(
            idEmpresa: effectiveEmpresa,
            idChofer: effectiveChofer,
            since: tripStartDate ?? normalizedToll.date,
            tripId: normalizedToll.tripId,
            idJornada: normalizedToll.idJornada,
          );

    final duplicate = findDuplicateToll(
      candidate: normalizedToll,
      existingTolls: existingTolls,
      sentido: sentido,
      isGpsPass: isGpsPass,
    );

    if (duplicate != null) {
      return TollSaveResult(
        saved: false,
        duplicateOfId: duplicate.id,
        message: TollSaveResult.duplicateNotice,
      );
    }

    // Candado 1 (Bloque 3B): impedir peajes propios en semirremolques y marcar historial en unidad
    DocumentReference<Map<String, dynamic>>? tollVehRef;
    final rawTollVehKey = (normalizedToll.vehicleId ?? '').trim();
    if (rawTollVehKey.isNotEmpty) {
      try {
        tollVehRef = await _resolveVehicleRef(rawTollVehKey, effectiveEmpresa);
        final vehSnap = tollVehRef != null ? await _getDocWithCacheFallback(tollVehRef) : null;
        final vehModel = (vehSnap != null && vehSnap.exists && vehSnap.data() != null)
            ? VehicleModel.fromMap(vehSnap.data()!, vehSnap.id)
            : null;
        if (vehModel != null) {
          AntiFraudGuardService.assertExpenseAllowedForVehicle(
            expense: normalizedToll,
            vehicle: vehModel,
          );
        }
      } catch (e) {
        if (!_isOfflineNetworkError(e)) rethrow;
      }
    }

    if (!isAdminOverride) {
      await addExpense(normalizedToll);
    } else {
      final tollRef = _firestore.collection('gastos').doc(normalizedToll.id);
      final auditId = const Uuid().v4();
      final auditRef = _firestore.collection('auditoria').doc(auditId);

      await _firestore.runTransaction<void>((tx) async {
        // TODAS las lecturas (tx.get) ANTES de cualquier escritura
        final existingSnap = await tx.get(tollRef);
        final vehSnap = tollVehRef != null ? await tx.get(tollVehRef) : null;
        if (existingSnap.exists) {
          throw StateError('Este gasto de peaje ya fue registrado (${normalizedToll.id}).');
        }

        tx.set(tollRef, normalizedToll.toMap());
        if (tollVehRef != null && (vehSnap?.exists ?? false)) {
          tx.update(tollVehRef, {'tieneHistorialOperativo': true});
        }
        final log = AuditLogModel(
          id: auditId,
          idUsuario: effectiveAdminUid.isNotEmpty ? effectiveAdminUid : 'admin',
          nombreUsuario: (adminNombre != null && adminNombre.trim().isNotEmpty)
              ? adminNombre.trim()
              : (currentUser?.nombre ?? 'Administrador'),
          idEmpresa: effectiveEmpresa,
          accion: 'REGISTRO_PEAJE_WEB',
          coleccion: 'gastos',
          documentoId: normalizedToll.id,
          detalles: {
            'amount': normalizedToll.amount,
            'idChofer': normalizedToll.idChofer,
            'vehicleId': normalizedToll.vehicleId,
            'tripId': normalizedToll.tripId,
            'peajeFingerprint': normalizedToll.peajeFingerprint,
            'tipoDocumento': ExpenseModel.docComprobantePeaje,
            'isExento': true,
          },
          fecha: DateTime.now(),
        );
        final auditPayload = log.toMap();
        auditPayload['fecha'] = FieldValue.serverTimestamp();
        tx.set(auditRef, auditPayload);
      });

      await _queueHistoricalRecalcIfNeeded(
        normalizedToll.idEmpresa,
        normalizedToll.date,
      );
    }

    return TollSaveResult(
      saved: true,
      expense: normalizedToll,
      message: 'Peaje registrado exitosamente',
    );
  }

  // Guarda un gasto directamente en Firestore con patrón offline-first (`PRF-025`)
  Future<void> addExpense(ExpenseModel expense) async {
    _lastWriteWasQueuedOffline = false;
    // CNT-003: defensa en profundidad para que todo peaje persista exento + COMPROBANTE_PEAJE
    final normalizedExpense = expense.type.trim().toLowerCase() == 'peaje'
        ? expense.copyWith(
            isExento: true,
            tipoDocumento: ExpenseModel.docComprobantePeaje,
          )
        : expense;

    // Candado 1 (Bloque 3B): impedir gastos propios de ruta/combustible tracción en semirremolques
    DocumentReference<Map<String, dynamic>>? expVehRef;
    final rawVehKey = (normalizedExpense.vehicleDocId ?? '').trim().isNotEmpty
        ? normalizedExpense.vehicleDocId!.trim()
        : (normalizedExpense.vehicleId ?? '').trim();
    final effectiveEmp = normalizedExpense.idEmpresa.trim().isNotEmpty
        ? normalizedExpense.idEmpresa.trim()
        : currentEmpresaId;
    if (rawVehKey.isNotEmpty && effectiveEmp.isNotEmpty) {
      try {
        expVehRef = await _resolveVehicleRef(rawVehKey, effectiveEmp);
        final vehSnap = expVehRef != null ? await _getDocWithCacheFallback(expVehRef) : null;
        final vehModel = (vehSnap != null && vehSnap.exists && vehSnap.data() != null)
            ? VehicleModel.fromMap(vehSnap.data()!, vehSnap.id)
            : null;
        if (vehModel != null) {
          AntiFraudGuardService.assertExpenseAllowedForVehicle(
            expense: normalizedExpense,
            vehicle: vehModel,
          );
        }
      } catch (e) {
        if (!_isOfflineNetworkError(e)) rethrow;
      }
    }

    final expenseToPersist = (expVehRef != null &&
            (normalizedExpense.vehicleDocId == null ||
                normalizedExpense.vehicleDocId!.trim().isEmpty))
        ? normalizedExpense.copyWith(vehicleDocId: expVehRef.id)
        : normalizedExpense;

    await _awaitWriteOfflineSafe(
      _firestore
          .collection('gastos')
          .doc(expenseToPersist.id)
          .set(expenseToPersist.toMap()),
    );
    if (expVehRef != null) {
      try {
        await _awaitWriteOfflineSafe(
          expVehRef.update({'tieneHistorialOperativo': true}),
          updateLastFlag: false,
        );
      } catch (_) {}
    }
    await _queueHistoricalRecalcIfNeeded(
      normalizedExpense.idEmpresa,
      normalizedExpense.date,
    );
  }

  /// Verifica que el conductor asignado esté laboralmente activo (`CNT-017`).
  /// Si el documento `usuarios/{driverUid}` existe y tiene `activo == false` o `estadoLaboral != 'activo'`,
  /// bloquea la asignación con [StateError]. Omite borradores/cancelados o `driverUid` vacío.
  Future<void> _assertDriverLaborallyActive(String driverUid, {String? status}) async {
    final cleanUid = driverUid.trim();
    if (cleanUid.isEmpty) return;
    if (status == 'Borrador' || status == 'Cancelado') return;
    final snap = await _getDocWithCacheFallback(_firestore.collection('usuarios').doc(cleanUid));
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

  // Inicia un nuevo viaje con hito canónico de TripMilestone (nunca 'Inicio') y soporte offline-first (`PRF-025`)
  Future<void> startTrip(TripModel trip) async {
    _lastWriteWasQueuedOffline = false;
    ContainerValidator.assertValidIfPresent(trip.containerNumber);
    try {
      await _assertDriverLaborallyActive(trip.idChofer, status: trip.status);
    } catch (e) {
      if (!_isOfflineNetworkError(e)) rethrow;
    }

    final effectiveEmpresa =
        trip.idEmpresa.trim().isNotEmpty ? trip.idEmpresa.trim() : currentEmpresaId;
    final bool enforcesVehicle =
        trip.status != 'Borrador' && trip.status != 'Cancelado';
    ({DocumentReference<Map<String, dynamic>> ref, VehicleModel vehicle})? resolvedVehicle;
    if (enforcesVehicle) {
      try {
        resolvedVehicle = await _resolveAndAssertActiveMotorized(
          plateOrId: trip.vehicleId,
          empresaId: effectiveEmpresa,
          contextLabel: 'inicio de viaje',
        );
        if (trip.status == 'En Ruta') {
          await _assertNoActiveTripConflict(
            vehicle: resolvedVehicle.vehicle,
            empresaId: effectiveEmpresa,
            excludingTripId: trip.id,
          );
        }
      } catch (e) {
        if (!_isOfflineNetworkError(e)) rethrow;
      }
    }

    final initialMilestone = (trip.hitoActual == null || trip.hitoActual!.trim().isEmpty)
        ? switch (trip.status) {
            'Borrador' => TripMilestone.borrador,
            'Programado' => TripMilestone.asignado,
            'Finalizado' || 'Pendiente_Aprobacion' => TripMilestone.finalizado,
            'Cancelado' => TripMilestone.cancelado,
            _ => TripMilestone.enRutaOrigen,
          }
        : TripMilestone.fromRaw(trip.hitoActual);
    final initialParticipants = trip.participantesUids.isNotEmpty
        ? trip.participantesUids.toSet().toList()
        : (trip.idChofer.trim().isNotEmpty ? <String>[trip.idChofer.trim()] : const <String>[]);
    // Sanitizar campos de texto
    final sanitizedTrip = trip.copyWith(
      origin: SecurityUtils.sanitizeText(trip.origin),
      destination: SecurityUtils.sanitizeText(trip.destination),
      comments: SecurityUtils.sanitizeText(trip.comments),
      hitoActual: initialMilestone.persistedValue,
      participantesUids: initialParticipants,
    );
    final payload = sanitizedTrip.toMap();
    payload['startedAtServer'] = FieldValue.serverTimestamp();
    if (resolvedVehicle != null) {
      payload['vehicleDocId'] = resolvedVehicle.ref.id;
    }
    await _awaitWriteOfflineSafe(
      _firestore.collection('viajes').doc(sanitizedTrip.id).set(payload),
    );
    if (resolvedVehicle != null) {
      try {
        final vehSnap = await _getDocWithCacheFallback(resolvedVehicle.ref);
        await _awaitWriteOfflineSafe(
          resolvedVehicle.ref.update(
            _buildVehicleHistoryStampPatch(
              existingData: vehSnap.data(),
              activityDate: sanitizedTrip.startDate,
              isMotorized: true,
              activeTripId: sanitizedTrip.status == 'En Ruta' ? sanitizedTrip.id : null,
            ),
          ),
          updateLastFlag: false,
        );
      } catch (_) {}
    }
    await _lockTripTrailerIfChanged(sanitizedTrip);
    await _queueHistoricalRecalcIfNeeded(sanitizedTrip.idEmpresa, sanitizedTrip.startDate);
  }

  /// Bloqueo cross-chofer de semirremolque cuando un viaje manual (o activo) asigna una
  /// rampla distinta a la registrada al iniciar la jornada activa.
  /// Respeta aislamiento por `idEmpresa` y escribe solo campos allowlist de `vehiculos.update`.
  Future<void> _lockTripTrailerIfChanged(TripModel trip) async {
    if (trip.status != 'En Ruta') return;
    final empresaId = trip.idEmpresa.trim();
    final driverUid = trip.idChofer.trim();
    final normTripTrailer = TmsBackbone.normalizePlate(trip.patenteRemolque);
    if (empresaId.isEmpty || driverUid.isEmpty || normTripTrailer.isEmpty) return;

    try {
      final shiftId = trip.idJornada.trim();
      if (shiftId.isNotEmpty) {
        final shiftSnap = await _getDocWithCacheFallback(
          _firestore.collection('jornadas').doc(shiftId),
        );
        final shiftData = shiftSnap.data();
        if (shiftData != null &&
            (shiftData['idEmpresa'] ?? '').toString().trim() == empresaId) {
          final shiftTrailer = TmsBackbone.normalizePlate(
            shiftData['patenteRemolque'] as String?,
          );
          if (shiftTrailer.isNotEmpty && shiftTrailer == normTripTrailer) {
            return; // Ya cubierta por la ocupación de jornada activa
          }
        }
      }

      final trailerRef = await _resolveVehicleRef(trip.patenteRemolque, empresaId);
      if (trailerRef == null) return;
      final trailerSnap = await _getDocWithCacheFallback(trailerRef);
      final trailerData = trailerSnap.data();
      if (!trailerSnap.exists || trailerData == null) return;
      if ((trailerData['idEmpresa'] ?? '').toString().trim() != empresaId) return;

      var driverName = (currentUser?.nombre ?? '').trim();
      if (driverName.isEmpty) {
        final userSnap = await _getDocWithCacheFallback(
          _firestore.collection('usuarios').doc(driverUid),
        );
        driverName = (userSnap.data()?['nombre'] ?? '').toString().trim();
      }
      final safeDriverName = driverName.isNotEmpty ? driverName : 'Otro conductor';
      final effectiveRef = shiftId.isNotEmpty ? shiftId : 'trip:${trip.id}';

      await _awaitWriteOfflineSafe(
        trailerRef.update({
          'ocupadoPorUid': driverUid,
          'ocupadoPorNombre': safeDriverName.length > 120
              ? safeDriverName.substring(0, 120)
              : safeDriverName,
          'jornadaActivaId': effectiveRef.length > 120
              ? effectiveRef.substring(0, 120)
              : effectiveRef,
        }),
        updateLastFlag: false,
      );
    } catch (_) {}
  }

  /// Libera el semirremolque ocupado temporalmente por un viaje cuando difiere de la rampla
  /// principal de la jornada abierta (o cuando la jornada ya no está abierta).
  Future<void> _releaseTripTrailerIfTemporary({
    required String idEmpresa,
    required String driverUid,
    required String idJornada,
    required String trailerPlate,
  }) async {
    final empresaId = idEmpresa.trim();
    final uid = driverUid.trim();
    final normTrailer = TmsBackbone.normalizePlate(trailerPlate);
    if (empresaId.isEmpty || uid.isEmpty || normTrailer.isEmpty) return;

    try {
      final shiftId = idJornada.trim();
      if (shiftId.isNotEmpty) {
        final shiftSnap = await _getDocWithCacheFallback(
          _firestore.collection('jornadas').doc(shiftId),
        );
        final shiftData = shiftSnap.data();
        if (shiftData != null &&
            (shiftData['idEmpresa'] ?? '').toString().trim() == empresaId &&
            (shiftData['status'] ?? '').toString().trim() == 'Abierta') {
          final shiftTrailer = TmsBackbone.normalizePlate(
            shiftData['patenteRemolque'] as String?,
          );
          if (shiftTrailer.isNotEmpty && shiftTrailer == normTrailer) {
            return; // Pertenece a la jornada abierta; se libera al cerrar jornada
          }
        }
      }

      final trailerRef = await _resolveVehicleRef(trailerPlate, empresaId);
      if (trailerRef == null) return;
      final trailerSnap = await _getDocWithCacheFallback(trailerRef);
      final trailerData = trailerSnap.data();
      if (!trailerSnap.exists || trailerData == null) return;
      if ((trailerData['idEmpresa'] ?? '').toString().trim() != empresaId) return;

      final currentOccupant = (trailerData['ocupadoPorUid'] ?? '').toString().trim();
      if (currentOccupant != uid) return;

      await _awaitWriteOfflineSafe(
        trailerRef.update({
          'ocupadoPorUid': null,
          'ocupadoPorNombre': null,
          'jornadaActivaId': null,
        }),
        updateLastFlag: false,
      );
    } catch (_) {}
  }

  /// Registra un viaje retroactivo (`CNT-016`):
  /// - Chofer (no admin): guarda en `'Pendiente_Aprobacion'`, `odometerApplied: false`,
  ///   `origenRegistro: 'retro_chofer'`, sin tocar el odómetro del vehículo.
  /// - Admin/SuperAdmin: guarda en `'Finalizado'` y aplica el odómetro de forma
  ///   transaccional e idempotente (`odometerApplied: true`).
  Future<void> registerRetroTrip({
    required TripModel trip,
    required bool isAdmin,
    required String registradoPor,
  }) async {
    ContainerValidator.assertValidIfPresent(trip.containerNumber);
    final effectiveEmpresa =
        trip.idEmpresa.trim().isNotEmpty ? trip.idEmpresa.trim() : currentEmpresaId;
    // Candados 1 y 3 (Bloque 3B): todo viaje retroactivo exige unidad motorizada registrada y activa
    final resolvedVehicle = await _resolveAndAssertActiveMotorized(
      plateOrId: trip.vehicleId,
      empresaId: effectiveEmpresa,
      contextLabel: 'registro de viaje retroactivo',
    );
    final cleanChofer = trip.idChofer.trim();
    final participants = trip.participantesUids.isNotEmpty
        ? trip.participantesUids.toSet().toList()
        : (cleanChofer.isNotEmpty ? <String>[cleanChofer] : const <String>[]);

    final sanitized = trip.copyWith(
      origin: SecurityUtils.sanitizeText(trip.origin),
      destination: SecurityUtils.sanitizeText(trip.destination),
      client: SecurityUtils.sanitizeText(trip.client),
      mandante: SecurityUtils.sanitizeText(trip.mandante),
      comments: SecurityUtils.sanitizeText(trip.comments),
      status: isAdmin ? 'Finalizado' : 'Pendiente_Aprobacion',
      hitoActual: TripMilestone.finalizado.persistedValue,
      origenRegistro: isAdmin ? 'retro_admin' : 'retro_chofer',
      participantesUids: participants,
      odometerApplied: false,
      odometerKmApplied: null,
    );

    final tripRef = _firestore.collection('viajes').doc(sanitized.id);

    if (!isAdmin) {
      final payload = sanitized.toMap();
      payload['vehicleDocId'] = resolvedVehicle.ref.id;
      payload['registradoPor'] = registradoPor;
      payload['registradoEnServer'] = FieldValue.serverTimestamp();
      payload['startedAtServer'] = FieldValue.serverTimestamp();
      await tripRef.set(payload);
      return;
    }

    final totalKm = sanitized.totalKm ?? 0.0;
    final vehicleRef = resolvedVehicle.ref;

    await _firestore.runTransaction<void>((tx) async {
      // TODAS las lecturas antes de cualquier escritura
      final vehicleSnap = await tx.get(vehicleRef);

      final payload = sanitized.toMap();
      payload['vehicleDocId'] = vehicleRef.id;
      payload['registradoPor'] = registradoPor;
      payload['registradoEnServer'] = FieldValue.serverTimestamp();
      payload['startedAtServer'] = FieldValue.serverTimestamp();

      if (vehicleSnap.exists) {
        final vehPatch = _buildVehicleHistoryStampPatch(
          existingData: vehicleSnap.data(),
          activityDate: sanitized.endDate ?? sanitized.startDate,
          isMotorized: true,
        );
        if (totalKm > 0) {
          payload['odometerApplied'] = true;
          payload['odometerKmApplied'] = totalKm;
          vehPatch['currentOdometer'] = FieldValue.increment(totalKm);
        }
        tx.update(vehicleRef, vehPatch);
      }
      tx.set(tripRef, payload);
    });

    if (totalKm > 0) {
      await _checkExcessiveDailyKmSignal(
        empresaId: effectiveEmpresa,
        plate: resolvedVehicle.vehicle.patente,
        candidateKm: totalKm,
        referenceTime: sanitized.endDate ?? sanitized.startDate,
        candidateTripId: sanitized.id,
      );
    }

    await _queueHistoricalRecalcIfNeeded(sanitized.idEmpresa, sanitized.startDate);
  }

  Future<void> _queueHistoricalRecalcIfNeeded(String idEmpresa, DateTime recordDate) async {
    if (idEmpresa.isEmpty) return;
    try {
      await _awaitWriteOfflineSafe(
        _cierreService.queueRecalculation(idEmpresa, recordDate),
        updateLastFlag: false,
      );
    } catch (_) {}
  }

  Future<DocumentReference<Map<String, dynamic>>?> _resolveVehicleRef(
    String? vehicleKey,
    String empresaId,
  ) async {
    if (vehicleKey == null || vehicleKey.isEmpty) return null;

    final directRef = _firestore.collection('vehiculos').doc(vehicleKey);
    final directSnap = await _getDocWithCacheFallback(directRef);
    if (directSnap.exists) return directRef;

    if (empresaId.isEmpty) return null;
    final byPlate = await _getQueryWithCacheFallback(
      _firestore
          .collection('vehiculos')
          .where('idEmpresa', isEqualTo: empresaId)
          .where('patente', isEqualTo: vehicleKey)
          .limit(1),
    );
    if (byPlate.docs.isNotEmpty) return byPlate.docs.first.reference;

    final normalizedKey = vehicleKey.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '').toUpperCase();
    final allEmpresa = await _getQueryWithCacheFallback(
      _firestore
          .collection('vehiculos')
          .where('idEmpresa', isEqualTo: empresaId),
    );
    for (final doc in allEmpresa.docs) {
      final plate = (doc.data()['patente'] as String? ?? '')
          .replaceAll(RegExp(r'[^a-zA-Z0-9]'), '')
          .toUpperCase();
      if (plate == normalizedKey) return doc.reference;
    }
    return null;
  }

  // ─── Helpers Antifraude Bloque 3B (TripRepository) ─────────────────────────

  Future<({DocumentReference<Map<String, dynamic>> ref, VehicleModel vehicle})>
      _resolveAndAssertActiveMotorized({
    required String? plateOrId,
    required String empresaId,
    required String contextLabel,
  }) async {
    final raw = (plateOrId ?? '').trim();
    if (raw.isEmpty) {
      AntiFraudGuardService.assertActiveMotorizedVehicle(
        vehicle: null,
        rawPlateOrId: raw,
        contextLabel: contextLabel,
      );
    }
    final effEmp = empresaId.trim().isNotEmpty ? empresaId.trim() : currentEmpresaId;
    final ref = await _resolveVehicleRef(raw, effEmp);
    VehicleModel? resolved;
    if (ref != null) {
      final snap = await _getDocWithCacheFallback(ref);
      final data = snap.data();
      if (snap.exists &&
          data != null &&
          (effEmp.isEmpty || (data['idEmpresa'] ?? '').toString().trim() == effEmp)) {
        resolved = VehicleModel.fromMap(data, snap.id);
      }
    }
    final valid = AntiFraudGuardService.assertActiveMotorizedVehicle(
      vehicle: resolved,
      rawPlateOrId: raw,
      contextLabel: contextLabel,
    );
    return (ref: ref!, vehicle: valid);
  }

  Map<String, dynamic> _buildVehicleHistoryStampPatch({
    required Map<String, dynamic>? existingData,
    required DateTime activityDate,
    required bool isMotorized,
    String? activeTripId,
    bool clearActiveTrip = false,
  }) {
    final patch = <String, dynamic>{
      'tieneHistorialOperativo': true,
    };
    if (isMotorized) {
      final existingLock = existingData != null
          ? TmsBackbone.parseNullableDate(existingData['cupoBloqueadoHasta'])
          : null;
      final mergedLock = AntiFraudGuardService.mergeMonthlyQuotaLock(
        existingLock,
        activityDate,
      );
      patch['cupoBloqueadoHasta'] = Timestamp.fromDate(mergedLock);
      final newMonth = AntiFraudGuardService.formatOperatedMonth(activityDate);
      final prevMonth = (existingData?['ultimoMesOperado'] as String?)?.trim() ?? '';
      patch['ultimoMesOperado'] =
          prevMonth.compareTo(newMonth) > 0 ? prevMonth : newMonth;
    }
    if (clearActiveTrip) {
      patch['viajeActivoId'] = null;
    } else if (activeTripId != null && activeTripId.trim().isNotEmpty) {
      patch['viajeActivoId'] = activeTripId.trim();
    }
    return patch;
  }

  Future<void> _assertNoActiveShiftConflict({
    required VehicleModel vehicle,
    required String empresaId,
    String? excludingShiftId,
  }) async {
    final activeId = (vehicle.jornadaActivaId ?? '').trim();
    if (activeId.isNotEmpty && activeId != excludingShiftId) {
      throw AntiFraudViolationException(
        code: AntiFraudCode.activeShiftConflict,
        message:
            'La unidad ${vehicle.patente} ya tiene una jornada activa ($activeId). '
            'Debe cerrarse la jornada en curso antes de abrir un nuevo turno.',
        details: {
          'patente': vehicle.patente,
          'conflictingShiftId': activeId,
          if (vehicle.ocupadoPorUid != null) 'conflictingDriverId': vehicle.ocupadoPorUid,
        },
      );
    }

    if (empresaId.isEmpty) return;
    final isAdmin = currentUser?.rol == 'ADMIN' || currentUser?.rol == 'SUPER_ADMIN';
    Query<Map<String, dynamic>> query = _firestore
        .collection('jornadas')
        .where('idEmpresa', isEqualTo: empresaId)
        .where('status', isEqualTo: 'Activa');
    if (!isAdmin && currentChoferId.isNotEmpty) {
      query = query.where('idChofer', isEqualTo: currentChoferId);
    }
    final snap = await _getQueryWithCacheFallback(query.limit(40));
    final activeShifts = snap.docs
        .map((d) => ShiftModel.fromMap(d.data(), d.id))
        .toList();
    AntiFraudGuardService.assertNoActiveShiftConflict(
      vehicle: vehicle,
      activeShifts: activeShifts,
      excludingShiftId: excludingShiftId,
    );
  }

  Future<void> _assertNoActiveTripConflict({
    required VehicleModel vehicle,
    required String empresaId,
    String? excludingTripId,
  }) async {
    final activeTripId = (vehicle.viajeActivoId ?? '').trim();
    if (activeTripId.isNotEmpty && activeTripId != excludingTripId) {
      throw AntiFraudViolationException(
        code: AntiFraudCode.activeTripConflict,
        message:
            'La unidad ${vehicle.patente} ya tiene un viaje En Ruta activo ($activeTripId). '
            'Cierra o anula el viaje en curso antes de activar otro servicio.',
        details: {
          'patente': vehicle.patente,
          'conflictingTripId': activeTripId,
        },
      );
    }

    if (empresaId.isEmpty) return;
    final isAdmin = currentUser?.rol == 'ADMIN' || currentUser?.rol == 'SUPER_ADMIN';
    Query<Map<String, dynamic>> query = _firestore
        .collection('viajes')
        .where('idEmpresa', isEqualTo: empresaId)
        .where('status', isEqualTo: 'En Ruta');
    if (!isAdmin && currentChoferId.isNotEmpty) {
      query = query.where('idChofer', isEqualTo: currentChoferId);
    }
    final snap = await _getQueryWithCacheFallback(query.limit(50));
    final activeTrips = snap.docs
        .map((d) => TripModel.fromMap(d.data(), d.id))
        .toList();
    AntiFraudGuardService.assertNoActiveTripConflict(
      vehicle: vehicle,
      activeTrips: activeTrips,
      excludingTripId: excludingTripId,
    );
  }

  Future<void> _assertNoMotorizedOverlapInDb({
    required TripModel candidate,
    required String empresaId,
  }) async {
    if (empresaId.isEmpty) return;
    final win = AntiFraudGuardService.resolveTripTimeWindow(candidate);
    final windowLower = TripModel.serializeStartDate(
      win.start.subtract(const Duration(hours: 24)),
    );
    final windowUpper = TripModel.serializeStartDate(
      win.end.add(const Duration(hours: 24)),
    );
    final snap = await _firestore
        .collection('viajes')
        .where('idEmpresa', isEqualTo: empresaId)
        .where('startDate', isGreaterThanOrEqualTo: windowLower)
        .where('startDate', isLessThanOrEqualTo: windowUpper)
        .limit(120)
        .get();
    final existing = snap.docs
        .map((d) => TripModel.fromMap(d.data(), d.id))
        .toList();
    AntiFraudGuardService.assertNoMotorizedScheduleOverlap(
      candidate: candidate,
      existingTrips: existing,
    );
  }

  Future<void> _checkExcessiveDailyKmSignal({
    required String empresaId,
    required String plate,
    required double candidateKm,
    required DateTime referenceTime,
    String? candidateTripId,
  }) async {
    if (empresaId.isEmpty || plate.trim().isEmpty || !candidateKm.isFinite || candidateKm <= 0) {
      return;
    }
    try {
      final isDriver = currentUser?.rol == 'CHOFER';
      final lowerIso = TripModel.serializeStartDate(
        referenceTime.subtract(const Duration(hours: 36)),
      );
      Query<Map<String, dynamic>> query = _firestore
          .collection('viajes')
          .where('idEmpresa', isEqualTo: empresaId);
      if (isDriver && currentChoferId.isNotEmpty) {
        query = query.where('idChofer', isEqualTo: currentChoferId);
      }
      final snap = await _getQueryWithCacheFallback(
        query.where('startDate', isGreaterThanOrEqualTo: lowerIso).limit(80),
      );
      final recent = snap.docs
          .map((d) => TripModel.fromMap(d.data(), d.id))
          .toList();
      final signal = AntiFraudGuardService.evaluateExcessiveDailyKmSignal(
        plate: plate,
        candidateKm: candidateKm,
        referenceTime: referenceTime,
        recentTenantTrips: recent,
        candidateTripId: candidateTripId,
      );
      if (signal != null) {
        final signalId = const Uuid().v4();
        final actorUid = currentUser?.uid ?? currentChoferId;
        await _firestore
            .collection(AntiFraudSignalType.collectionName)
            .doc(signalId)
            .set(
              signal.toSignalDocument(
                id: signalId,
                idEmpresa: empresaId,
                actorUid: actorUid.trim().isNotEmpty ? actorUid.trim() : 'SYSTEM',
                actorNombre: currentUser?.nombre ?? 'Cabina',
                createdAtValue: FieldValue.serverTimestamp(),
              ),
            );
      }
    } catch (_) {}
  }

  /// Sincroniza `tramos[].estado` (`'pendiente'` / `'en_ruta'` / `'completado'`)
  /// con el [TripMilestone] actual sin perder timestamps previos (`ARQ-004`).
  static List<Map<String, dynamic>> syncTramosForMilestone(
    List<Map<String, dynamic>> tramos,
    TripMilestone milestone,
    String nowIso,
  ) {
    if (tramos.isEmpty) return tramos;
    final updated = tramos.map((t) => Map<String, dynamic>.from(t)).toList();

    switch (milestone) {
      case TripMilestone.enDestinoDescarga:
      case TripMilestone.retornoBase:
      case TripMilestone.finalizado:
        for (final leg in updated) {
          leg['estado'] = 'completado';
          leg['horaFin'] ??= nowIso;
        }
        return updated;

      case TripMilestone.enRutaDestino:
        for (int i = 0; i < updated.length; i++) {
          if (i < updated.length - 1) {
            updated[i]['estado'] = 'completado';
            updated[i]['horaFin'] ??= nowIso;
          } else {
            updated[i]['estado'] = 'en_ruta';
            updated[i]['horaInicio'] ??= nowIso;
          }
        }
        return updated;

      case TripMilestone.enRutaOrigen:
      case TripMilestone.enFaenaCarga:
        var activatedOne = false;
        for (int i = 0; i < updated.length; i++) {
          if (updated[i]['estado'] == 'completado') continue;
          if (!activatedOne) {
            updated[i]['estado'] = 'en_ruta';
            updated[i]['horaInicio'] ??= nowIso;
            activatedOne = true;
          } else {
            updated[i]['estado'] = 'pendiente';
          }
        }
        return updated;

      case TripMilestone.borrador:
      case TripMilestone.asignado:
        for (final leg in updated) {
          if (leg['estado'] != 'completado') {
            leg['estado'] = 'pendiente';
          }
        }
        return updated;

      case TripMilestone.cancelado:
        return updated;
    }
  }

  Future<void> _commitTripClosure({
    required String tripId,
    required Map<String, dynamic> tripUpdates,
    double? totalKm,
    double? kmTramoB,
    String? vehicleId,
    DateTime? effectiveEndDate,
    bool isAdminOverride = false,
    bool allowFromProgramado = false,
  }) async {
    final tripRef = _firestore.collection('viajes').doc(tripId);
    DocumentReference<Map<String, dynamic>>? vehicleRef;

    final hasKmInput = (totalKm != null && totalKm > 0) || (kmTramoB != null && kmTramoB > 0);
    String resolvedPlateForSignal = (vehicleId ?? '').trim();
    {
      final preSnap = await _getDocWithCacheFallback(tripRef);
      final preData = preSnap.data();

      String? targetVehicleKey = vehicleId;
      String empresaId = currentEmpresaId;
      if (preData != null) {
        targetVehicleKey ??= preData['vehicleId'] as String?;
        if (empresaId.isEmpty) {
          empresaId = preData['idEmpresa'] as String? ?? '';
        }
      }
      if (resolvedPlateForSignal.isEmpty && targetVehicleKey != null) {
        resolvedPlateForSignal = targetVehicleKey.trim();
      }
      vehicleRef = await _resolveVehicleRef(targetVehicleKey, empresaId);
    }

    // TODO(B11): replicar guarda odometerApplied == true y status === 'Finalizado' en onTripFinished (functions/index.js)
    String? recalcEmpresaId;
    DateTime? recalcStartDate;
    DateTime? closedEndDate;
    double closedKmForSignal = (totalKm != null && totalKm > 0) ? totalKm : (kmTramoB ?? 0.0);
    String? closedTripTrailer;
    String? closedTripJornada;
    String? closedTripChofer;

    try {
      await _firestore.runTransaction<void>((tx) async {
      // TODAS las lecturas (tx.get) antes de cualquier escritura (tx.update / tx.set)
      final tripSnap = await tx.get(tripRef);
      final vehicleSnap = vehicleRef != null ? await tx.get(vehicleRef) : null;

      if (!tripSnap.exists || tripSnap.data() == null) {
        throw StateError('El viaje no existe o fue eliminado.');
      }
      final existingTripData = tripSnap.data()!;
      final tripEmpresa = (existingTripData['idEmpresa'] ?? '').toString();
      if (currentEmpresaId.isNotEmpty && tripEmpresa != currentEmpresaId) {
        throw StateError('El viaje no pertenece a la empresa activa.');
      }

      final currentStatus = (existingTripData['status'] ?? '').toString();
      final bool isAllowedStartState = currentStatus == 'En Ruta' ||
          (isAdminOverride && allowFromProgramado && currentStatus == 'Programado');
      if (!isAllowedStartState) {
        throw StateError(
          'No se puede cerrar el viaje porque su estado actual es "$currentStatus" '
          '(${(isAdminOverride && allowFromProgramado) ? 'debe estar En Ruta o Programado' : 'debe estar En Ruta'}).',
        );
      }

      final tripChofer = (existingTripData['idChofer'] ?? '').toString();
      if (!isAdminOverride && currentChoferId.isNotEmpty && tripChofer != currentChoferId) {
        throw StateError(
          'Este viaje ya no está asignado a tu cuenta (fue reasignado o relevado a otro conductor).',
        );
      }

      final DateTime startDt = tripUpdates['startDate'] != null
          ? TmsBackbone.parseDate(tripUpdates['startDate'])
          : TmsBackbone.parseDate(existingTripData['startDate']);
      final DateTime closureEndDt = effectiveEndDate ??
          (tripUpdates['endDate'] != null
              ? TmsBackbone.parseDate(tripUpdates['endDate'])
              : DateTime.now());
      if (closureEndDt.isBefore(startDt)) {
        throw ArgumentError(
          'La fecha de término del viaje no puede ser anterior a la fecha de inicio.',
        );
      }

      final nowIso = TripModel.serializeStartDate(closureEndDt);
      final finalTripUpdates = Map<String, dynamic>.from(tripUpdates);
      finalTripUpdates['endDate'] = nowIso;
      finalTripUpdates['hitoActual'] ??= TripMilestone.finalizado.persistedValue;
      finalTripUpdates['updatedAt'] = FieldValue.serverTimestamp();

      // Garantizar participantesUids con idChofer si se cierra directo desde Programado
      if (tripChofer.trim().isNotEmpty) {
        final rawPart = existingTripData['participantesUids'];
        final participants = <String>{
          if (rawPart is List)
            ...rawPart.map((e) => e?.toString().trim() ?? '').where((s) => s.isNotEmpty),
          tripChofer.trim(),
        };
        finalTripUpdates['participantesUids'] = participants.toList();
      }

      // Sincronización estricta value ↔ tarifaFlete (`CNT-028`) y recálculo de comisión (`CNT-013`)
      final double existingVal = (existingTripData['value'] as num?)?.toDouble() ?? 0.0;
      final double? existingTarifa = (existingTripData['tarifaFlete'] as num?)?.toDouble();
      final double effectiveVal = finalTripUpdates.containsKey('value')
          ? ((finalTripUpdates['value'] as num?)?.toDouble() ?? 0.0)
          : (existingVal > 0 ? existingVal : (existingTarifa ?? 0.0));
      if (finalTripUpdates.containsKey('value') ||
          finalTripUpdates.containsKey('tarifaFlete') ||
          existingVal != effectiveVal ||
          existingTarifa != effectiveVal) {
        finalTripUpdates['value'] = effectiveVal;
        finalTripUpdates['tarifaFlete'] = effectiveVal;
      }

      if (!finalTripUpdates.containsKey('comisionMontoCalculado') &&
          (finalTripUpdates.containsKey('value') ||
              finalTripUpdates.containsKey('extraCostos') ||
              finalTripUpdates.containsKey('sobreEstadia'))) {
        final String comTipo =
            (finalTripUpdates['comisionTipoAplicado'] ?? existingTripData['comisionTipoAplicado'] ?? '')
                .toString();
        final double? comPct =
            ((finalTripUpdates['comisionPorcentajeAplicado'] ??
                        existingTripData['comisionPorcentajeAplicado']) as num?)
                ?.toDouble();
        if ((comTipo == 'porcentaje_conductor' || comTipo == 'porcentaje_empresa') &&
            comPct != null &&
            comPct >= 0) {
          final double newExtra =
              ((finalTripUpdates['extraCostos'] ?? existingTripData['extraCostos']) as num?)
                      ?.toDouble() ??
                  0.0;
          final double newEstadia =
              ((finalTripUpdates['sobreEstadia'] ?? existingTripData['sobreEstadia']) as num?)
                      ?.toDouble() ??
                  0.0;
          final double newBase = effectiveVal + newExtra + newEstadia;
          finalTripUpdates['comisionMontoCalculado'] =
              double.parse((newBase * (comPct / 100.0)).toStringAsFixed(0));
        } else if (comTipo == 'sin_comision') {
          finalTripUpdates['comisionMontoCalculado'] = 0.0;
        }
      }

      final rawTramos = existingTripData['tramos'];
      if (rawTramos is List && rawTramos.isNotEmpty) {
        final tramosList = rawTramos
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList();
        if (tramosList.isNotEmpty) {
          finalTripUpdates['tramos'] = syncTramosForMilestone(
            tramosList,
            TripMilestone.finalizado,
            nowIso,
          );
        }
      }

      double kmToApply = (totalKm != null && totalKm > 0) ? totalKm : 0.0;

      final rawRelays = (existingTripData['tramosRelevo'] as List?)
          ?.whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();

      if (rawRelays != null && rawRelays.isNotEmpty) {
        double kmTramoA = 0.0;
        for (final leg in rawRelays) {
          if (leg['estadoTramo'] == 'cerrado_relevo') {
            kmTramoA += (leg['kmRecorridos'] as num?)?.toDouble() ?? 0.0;
          }
        }
        final double effectiveKmTramoB;
        final double effectiveTotalKm;
        if (kmTramoB != null) {
          effectiveKmTramoB = kmTramoB > 0 ? kmTramoB : 0.0;
          effectiveTotalKm = kmTramoA + effectiveKmTramoB;
          finalTripUpdates['totalKm'] = effectiveTotalKm;
        } else {
          effectiveTotalKm = (totalKm != null && totalKm > 0) ? totalKm : kmTramoA;
          effectiveKmTramoB =
              (effectiveTotalKm - kmTramoA) > 0 ? (effectiveTotalKm - kmTramoA) : 0.0;
        }
        kmToApply = effectiveKmTramoB;

        // CNT-013: usar snapshot de comisión recalculado si cambió la tarifa al cierre
        final double? comisionSnapshot =
            ((finalTripUpdates['comisionMontoCalculado'] ?? existingTripData['comisionMontoCalculado'])
                    as num?)
                ?.toDouble();

        bool hasOpenB = false;
        final updatedRelays = rawRelays.map((leg) {
          final copy = Map<String, dynamic>.from(leg);
          if (copy['estadoTramo'] == 'en_curso_relevo') {
            hasOpenB = true;
            copy['kmRecorridos'] = effectiveKmTramoB;
            copy['estadoTramo'] = 'cerrado_destino';
            copy['fechaCierre'] = nowIso;
          }
          return copy;
        }).toList();

        if (!hasOpenB) {
          updatedRelays.add({
            'conductorId': existingTripData['idChofer'] ?? '',
            'patenteTracto': existingTripData['vehicleId'] ?? '',
            'kmRecorridos': effectiveKmTramoB,
            'estadoTramo': 'cerrado_destino',
            'fechaCierre': nowIso,
          });
        }

        // Normalizar proporciones contra suma real de tramos (garantiza suma <= 1.0, nunca > 100%)
        final double sumLegsKm = updatedRelays.fold<double>(
          0.0,
          (acc, leg) {
            final v = (leg['kmRecorridos'] as num?)?.toDouble() ?? 0.0;
            return acc + (v > 0 ? v : 0.0);
          },
        );
        for (final leg in updatedRelays) {
          final kmLeg = ((leg['kmRecorridos'] as num?)?.toDouble() ?? 0.0).clamp(0.0, double.infinity);
          final double prop = sumLegsKm > 0
              ? (kmLeg / sumLegsKm).clamp(0.0, 1.0)
              : (1.0 / updatedRelays.length);
          leg['proporcionKm'] = double.parse(prop.toStringAsFixed(4));
          if (comisionSnapshot != null) {
            leg['comisionProporcional'] =
                double.parse((comisionSnapshot * prop).toStringAsFixed(0));
          } else {
            leg.remove('comisionProporcional');
          }
        }
        finalTripUpdates['tramosRelevo'] = updatedRelays;
      }

      final alreadyApplied = existingTripData['odometerApplied'] == true;
      if (vehicleRef != null && (vehicleSnap?.exists ?? false)) {
        final vehData = vehicleSnap!.data();
        final vehIsSemi = VehicleModel.fromMap(vehData ?? const {}, vehicleSnap.id).isSemirremolque;
        final shouldClearActiveTrip =
            (vehData?['viajeActivoId'] ?? '').toString().trim() == tripId;
        final vehPatch = _buildVehicleHistoryStampPatch(
          existingData: vehData,
          activityDate: closureEndDt,
          isMotorized: !vehIsSemi,
          clearActiveTrip: shouldClearActiveTrip,
        );
        if (!alreadyApplied && hasKmInput) {
          finalTripUpdates['odometerApplied'] = true;
          finalTripUpdates['odometerKmApplied'] = kmToApply;
          if (kmToApply > 0) {
            vehPatch['currentOdometer'] = FieldValue.increment(kmToApply);
          }
        }
        tx.update(vehicleRef, vehPatch);
      }

      tx.update(tripRef, finalTripUpdates);

      recalcEmpresaId = tripEmpresa.isNotEmpty ? tripEmpresa : currentEmpresaId;
      recalcStartDate = startDt;
      closedEndDate = closureEndDt;
      closedKmForSignal =
          ((finalTripUpdates['totalKm'] as num?)?.toDouble()) ?? closedKmForSignal;
      closedTripTrailer = (existingTripData['patenteRemolque'] ?? '').toString().trim();
      closedTripJornada = (existingTripData['idJornada'] ?? '').toString().trim();
      closedTripChofer = tripChofer.trim();
    }).timeout(_transactionTimeout);
    } catch (e) {
      if (_isOfflineNetworkError(e)) {
        throw const OfflineTransactionRequiredException(
          'Sin conexión a internet para validar y cerrar el viaje de forma segura (se verifica que no haya sido anulado ni relevado). Tus datos permanecen en el formulario; reintenta al recuperar señal.',
        );
      }
      rethrow;
    }

    if (recalcEmpresaId != null &&
        resolvedPlateForSignal.isNotEmpty &&
        closedKmForSignal > 0) {
      await _checkExcessiveDailyKmSignal(
        empresaId: recalcEmpresaId!,
        plate: resolvedPlateForSignal,
        candidateKm: closedKmForSignal,
        referenceTime: closedEndDate ?? DateTime.now(),
        candidateTripId: tripId,
      );
    }

    try {
      if (recalcEmpresaId != null &&
          closedTripTrailer != null &&
          closedTripTrailer!.isNotEmpty &&
          closedTripChofer != null &&
          closedTripChofer!.isNotEmpty) {
        await _releaseTripTrailerIfTemporary(
          idEmpresa: recalcEmpresaId!,
          driverUid: closedTripChofer!,
          idJornada: closedTripJornada ?? '',
          trailerPlate: closedTripTrailer!,
        );
      }
    } catch (_) {}

    try {
      if (recalcEmpresaId != null && recalcStartDate != null) {
        await _queueHistoricalRecalcIfNeeded(recalcEmpresaId!, recalcStartDate!);
      }
    } catch (_) {}
  }

  // Finaliza un viaje con guía/contenedor/OS y actualiza atómicamente el odómetro del vehículo (Spark Plan).
  // Reutilizado tanto por Cabina APK como por `WebFinalizeTripDialog` (`isAdminOverride: true`, `cerradoDesdeWeb: true`).
  Future<void> endTripWithGuide(
    String tripId,
    String? guideNumber, {
    double? totalKm,
    double? kmTramoB,
    String? containerNumber,
    String? osNumber,
    String? billingType,
    DateTime? endDate,
    DateTime? startDate,
    double? value,
    double? extraCostos,
    double? sobreEstadia,
    String? comments,
    String? comisionTipoAplicado,
    double? comisionPorcentajeAplicado,
    double? comisionMontoCalculado,
    String? vehicleId,
    bool isAdminOverride = false,
    bool cerradoDesdeWeb = false,
    String? cerradoPorAdminUid,
    bool allowFromProgramado = false,
  }) async {
    final sanitizedGuide = guideNumber != null ? SecurityUtils.sanitizeText(guideNumber.trim()) : null;
    final sanitizedContainer =
        containerNumber != null ? SecurityUtils.sanitizeText(containerNumber.trim()).toUpperCase() : null;
    ContainerValidator.assertValidIfPresent(sanitizedContainer);
    final sanitizedOs = osNumber != null ? SecurityUtils.sanitizeText(osNumber.trim()) : null;
    final sanitizedComments = comments != null ? SecurityUtils.sanitizeText(comments.trim()) : null;

    if (value != null && (!value.isFinite || value < 0)) {
      throw ArgumentError('La tarifa neta del viaje debe ser mayor o igual a \$0.');
    }
    if (extraCostos != null && (!extraCostos.isFinite || extraCostos < 0)) {
      throw ArgumentError('Los costos extra deben ser mayores o iguales a \$0.');
    }
    if (sobreEstadia != null && (!sobreEstadia.isFinite || sobreEstadia < 0)) {
      throw ArgumentError('La sobreestadía debe ser mayor o igual a \$0.');
    }
    if (totalKm != null && (!totalKm.isFinite || totalKm < 0)) {
      throw ArgumentError('Los kilómetros totales deben ser mayores o iguales a 0.');
    }
    if (kmTramoB != null && (!kmTramoB.isFinite || kmTramoB < 0)) {
      throw ArgumentError('Los kilómetros del Tramo B deben ser mayores o iguales a 0.');
    }

    final effectiveEnd = endDate ?? DateTime.now();
    final effectiveEndIso = TripModel.serializeStartDate(effectiveEnd);
    final effectiveAdminUid = (cerradoPorAdminUid != null && cerradoPorAdminUid.trim().isNotEmpty)
        ? cerradoPorAdminUid.trim()
        : (cerradoDesdeWeb ? currentChoferId : null);

    final updates = <String, dynamic>{
      'status': 'Finalizado',
      'hitoActual': TripMilestone.finalizado.persistedValue,
      'endDate': effectiveEndIso,
      'hitos': FieldValue.arrayUnion([
        {
          'nombre': TripMilestone.finalizado.persistedValue,
          'timestamp': effectiveEndIso,
          'origen': cerradoDesdeWeb ? 'web_admin_cierre' : 'cabina_cierre',
          if (effectiveAdminUid != null && effectiveAdminUid.isNotEmpty)
            'adminUid': effectiveAdminUid,
        }
      ]),
    };

    if (startDate != null) {
      updates['startDate'] = TripModel.serializeStartDate(startDate);
    }
    if (sanitizedGuide != null && sanitizedGuide.isNotEmpty) {
      updates['guideNumber'] = sanitizedGuide;
    }
    if (sanitizedContainer != null && sanitizedContainer.isNotEmpty) {
      updates['containerNumber'] = ContainerValidator.clean(sanitizedContainer);
    }
    if (sanitizedOs != null) {
      updates['osNumber'] = sanitizedOs.isEmpty ? null : sanitizedOs;
    }
    if (billingType != null && TripModel.billingTypesValidos.contains(billingType)) {
      updates['billingType'] = billingType;
    }
    if (totalKm != null) {
      updates['totalKm'] = totalKm;
    }
    if (vehicleId != null && vehicleId.trim().isNotEmpty) {
      updates['vehicleId'] = vehicleId.trim().toUpperCase();
    }
    if (value != null) {
      updates['value'] = value;
      updates['tarifaFlete'] = value;
    }
    if (extraCostos != null) {
      updates['extraCostos'] = extraCostos;
    }
    if (sobreEstadia != null) {
      updates['sobreEstadia'] = sobreEstadia;
    }
    if (sanitizedComments != null) {
      updates['comments'] = sanitizedComments;
    }
    if (comisionTipoAplicado != null && comisionTipoAplicado.trim().isNotEmpty) {
      updates['comisionTipoAplicado'] = comisionTipoAplicado.trim();
    }
    if (comisionPorcentajeAplicado != null && comisionPorcentajeAplicado.isFinite) {
      updates['comisionPorcentajeAplicado'] = comisionPorcentajeAplicado;
    }
    if (comisionMontoCalculado != null && comisionMontoCalculado.isFinite) {
      updates['comisionMontoCalculado'] = comisionMontoCalculado;
    }
    if (cerradoDesdeWeb) {
      updates['cerradoDesdeWeb'] = true;
      if (effectiveAdminUid != null && effectiveAdminUid.isNotEmpty) {
        updates['cerradoPorAdminUid'] = effectiveAdminUid;
      }
    }

    await _commitTripClosure(
      tripId: tripId,
      tripUpdates: updates,
      totalKm: totalKm,
      kmTramoB: kmTramoB,
      vehicleId: vehicleId,
      effectiveEndDate: effectiveEnd,
      isAdminOverride: isAdminOverride,
      allowFromProgramado: allowFromProgramado,
    );

    await _logAction(
      accion: cerradoDesdeWeb ? 'CIERRE_VIAJE_WEB' : 'CIERRE_VIAJE',
      coleccion: 'viajes',
      documentoId: tripId,
      detalles: {
        'guideNumber': sanitizedGuide,
        if (sanitizedOs != null && sanitizedOs.isNotEmpty) 'osNumber': sanitizedOs,
        'totalKm': totalKm,
        'kmTramoB': ?kmTramoB,
        'endDate': effectiveEndIso,
        if (isAdminOverride) 'isAdminOverride': true,
        if (cerradoDesdeWeb) 'cerradoDesdeWeb': true,
        if (effectiveAdminUid != null && effectiveAdminUid.isNotEmpty)
          'cerradoPorAdminUid': effectiveAdminUid,
      },
    );
  }

  /// Permite al conductor o administrador actualizar guía y kilómetros de un viaje.
  /// Bloquea edición en viajes inmutables (`Liquidada`, `Facturada`, `Pagada`, `Cancelado`) (`CNT-020`).
  Future<void> updateTripDetails(
    String tripId, {
    double? totalKm,
    String? guideNumber,
    bool isAdminOverride = false,
  }) async {
    final docRef = _firestore.collection('viajes').doc(tripId);
    final preSnap = await docRef.get();
    final preData = preSnap.data();
    if (preData != null) {
      final status = (preData['status'] ?? '').toString();
      final bool isLockedStatus = TripModel.estadosInmutables.contains(status) ||
          status == 'Cancelado';
      if (isLockedStatus) {
        throw StateError(
          'Viaje bloqueado por liquidación/facturación o anulación ($status). No puede modificarse.',
        );
      }
      final bool isDriverUser =
          !isAdminOverride && currentUser != null && currentUser!.rol == 'CHOFER';
      if (isDriverUser && status == 'Pendiente_Aprobacion') {
        throw StateError(
          'Viaje pendiente de aprobación por administración. No puede modificarse desde cabina.',
        );
      }
    }

    final sanitizedGuide = guideNumber != null ? SecurityUtils.sanitizeText(guideNumber) : null;
    final updates = <String, dynamic>{};
    if (sanitizedGuide != null) updates['guideNumber'] = sanitizedGuide;
    if (totalKm != null) {
      updates['totalKm'] = totalKm;
      // Trazabilidad: registrar quién y cuándo modificó los KM
      updates['kmEditadoPor'] = currentChoferId;
      updates['kmEditadoEn'] = DateTime.now().toIso8601String();
    }
    if (updates.isEmpty) return;

    await docRef.update(updates);

    try {
      if (preData != null) {
        final empId = preData['idEmpresa']?.toString() ?? currentEmpresaId;
        final startDt = TmsBackbone.parseDate(preData['startDate']);
        await _queueHistoricalRecalcIfNeeded(empId, startDt);
      }
    } catch (_) {}

    await _logAction(
      accion: 'EDICION_VIAJE_KM_GUIA',
      coleccion: 'viajes',
      documentoId: tripId,
      detalles: updates,
    );
  }

  /// Formatea fecha corta `dd/MM HH:mm` sin depender de inicialización de locale.
  static String _fmtShortDateTime(DateTime dt) {
    final local = dt.isUtc ? dt.toLocal() : dt;
    final d = local.day.toString().padLeft(2, '0');
    final m = local.month.toString().padLeft(2, '0');
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '$d/$m $hh:$mm';
  }

  static String _labelTipoOperacion(String raw) {
    switch (TripModel.normalizeTipoOperacion(raw)) {
      case TripModel.opExportacion:
        return 'Exportación';
      case TripModel.opCargaGeneral:
        return 'Carga General';
      default:
        return 'Importación';
    }
  }

  /// Edición en vivo completa de un servicio despachado o activo desde Despacho Central.
  /// Genera `ultimoCambioResumen` legible (`ARQ-012`) y marca `requiereConfirmacionCambio: true`
  /// cuando existen cambios operativos críticos sobre un servicio `'Programado'` o `'En Ruta'` con conductor asignado.
  Future<void> editarDespachoEnVivo({
    required String tripId,
    String? tipoOperacion,
    DateTime? fechaProgramada,
    String? origin,
    String? client,
    String? destination,
    List<String>? paradasIntermedias,
    String? idChofer,
    String? driverName,
    String? vehicleId,
    String? patenteRemolque,
    double? tarifaFlete,
    double? pesoCargaTon,
    String? pesoTipo,
    String? tipoContenedor,
    bool? incluyeGenset,
    String? containerNumber,
    String? guideNumber,
    String? osNumber,
    String? billingType,
    String? comments,
    String? comisionTipoAplicado,
    double? comisionPorcentajeAplicado,
    double? comisionMontoCalculado,
    bool marcarConfirmacionCambio = true,
  }) async {
    final docSnap = await _firestore.collection('viajes').doc(tripId).get();
    final existingTrip = (docSnap.exists && docSnap.data() != null)
        ? TripModel.fromMap(docSnap.data()!, docSnap.id)
        : null;
    if (existingTrip != null && existingTrip.isBloqueadoPorLiquidacion) {
      throw StateError(
        'Viaje bloqueado por liquidación/facturación (${existingTrip.status}). No puede editarse.',
      );
    }

    final effectiveTipoOp = TripModel.normalizeTipoOperacion(
      (tipoOperacion != null && tipoOperacion.trim().isNotEmpty)
          ? tipoOperacion.trim()
          : (existingTrip?.tipoOperacion ?? TripModel.opImportacion),
    );
    final bool isContainerOp = effectiveTipoOp != TripModel.opCargaGeneral;

    if (isContainerOp && containerNumber != null && containerNumber.trim().isNotEmpty) {
      ContainerValidator.assertValidIfPresent(containerNumber);
    }
    if (idChofer != null && idChofer.trim().isNotEmpty) {
      await _assertDriverLaborallyActive(idChofer.trim(), status: existingTrip?.status);
    }

    final updates = <String, dynamic>{};
    final changeParts = <String>[];

    if (tipoOperacion != null && tipoOperacion.trim().isNotEmpty) {
      updates['tipoOperacion'] = effectiveTipoOp;
      updates['cargoType'] = isContainerOp ? 'completo' : 'suelta';
      if (!isContainerOp) {
        updates['containerNumber'] = null;
        updates['tipoContenedor'] = null;
        updates['incluyeGenset'] = false;
        updates['pesoTipo'] = 'neto';
      }
      if (existingTrip == null ||
          TripModel.normalizeTipoOperacion(existingTrip.tipoOperacion) != effectiveTipoOp) {
        final prevLabel = existingTrip != null ? _labelTipoOperacion(existingTrip.tipoOperacion) : null;
        final nextLabel = _labelTipoOperacion(effectiveTipoOp);
        changeParts.add(prevLabel != null ? 'Operación: $prevLabel → $nextLabel' : 'Operación: $nextLabel');
      }
    }
    if (fechaProgramada != null) {
      updates['fechaProgramada'] = TripModel.serializeStartDate(fechaProgramada);
      updates['startDate'] = TripModel.serializeStartDate(fechaProgramada);
      final prevDate = existingTrip?.fechaProgramada ?? existingTrip?.startDate;
      if (prevDate == null || _fmtShortDateTime(prevDate) != _fmtShortDateTime(fechaProgramada)) {
        changeParts.add(
          prevDate != null
              ? 'Horario: ${_fmtShortDateTime(prevDate)} → ${_fmtShortDateTime(fechaProgramada)}'
              : 'Horario: ${_fmtShortDateTime(fechaProgramada)}',
        );
      }
    }
    if (origin != null && origin.trim().isNotEmpty) {
      final cleanOrigin = SecurityUtils.sanitizeText(origin.trim());
      updates['origin'] = cleanOrigin;
      final prevOrigin = (existingTrip?.origin ?? '').trim();
      if (existingTrip == null || prevOrigin.toLowerCase() != cleanOrigin.toLowerCase()) {
        changeParts.add(
          prevOrigin.isNotEmpty ? 'Origen: $prevOrigin → $cleanOrigin' : 'Origen: $cleanOrigin',
        );
      }
    }
    if (client != null && client.trim().isNotEmpty) {
      final cleanClient = SecurityUtils.sanitizeText(client.trim());
      updates['client'] = cleanClient;
      final prevClient = (existingTrip?.client ?? '').trim();
      if (existingTrip == null || prevClient.toLowerCase() != cleanClient.toLowerCase()) {
        changeParts.add(
          prevClient.isNotEmpty ? 'Cliente: $prevClient → $cleanClient' : 'Cliente: $cleanClient',
        );
      }
    }
    if (destination != null && destination.trim().isNotEmpty) {
      final cleanDest = SecurityUtils.sanitizeText(destination.trim());
      updates['destination'] = cleanDest;
      updates['puntoDescarga'] = cleanDest;
      final prevDest = (existingTrip?.puntoDescarga ?? existingTrip?.destination ?? '').trim();
      if (existingTrip == null || prevDest.toLowerCase() != cleanDest.toLowerCase()) {
        changeParts.add(
          prevDest.isNotEmpty
              ? 'Destino actualizado: $prevDest → $cleanDest'
              : 'Destino actualizado: $cleanDest',
        );
      }
    }
    if (paradasIntermedias != null) {
      final cleanParadas = paradasIntermedias
          .map((s) => SecurityUtils.sanitizeText(s.trim()))
          .where((s) => s.isNotEmpty)
          .toList();
      updates['paradasIntermedias'] = cleanParadas;
      final prevParadas = (existingTrip?.paradasIntermedias ?? const <String>[])
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      if (prevParadas.join('|').toLowerCase() != cleanParadas.join('|').toLowerCase()) {
        changeParts.add(
          cleanParadas.isEmpty
              ? 'Paradas intermedias eliminadas'
              : 'Paradas: ${cleanParadas.join(', ')}',
        );
      }
    }

    // Sincronizar la lista persistida `tramos` cuando cambia la ruta/destino o tipoOperacion desde Web
    final routeFieldsChanged = updates.containsKey('origin') ||
        updates.containsKey('client') ||
        updates.containsKey('destination') ||
        updates.containsKey('puntoDescarga') ||
        updates.containsKey('paradasIntermedias') ||
        updates.containsKey('tipoOperacion');
    if (routeFieldsChanged) {
      if (existingTrip != null) {
        final mergedOrigin = (updates['origin'] as String?) ?? existingTrip.origin;
        final mergedClient = (updates['client'] as String?) ?? existingTrip.client;
        final mergedDest = (updates['puntoDescarga'] as String?) ??
            (updates['destination'] as String?) ??
            existingTrip.puntoDescarga ??
            existingTrip.destination;
        final mergedParadas = (updates['paradasIntermedias'] as List<String>?) ??
            (existingTrip.paradasIntermedias ?? const <String>[]);

        final freshLegs = RouteMissionService.buildMissionLegs(
          origin: mergedOrigin,
          client: mergedClient,
          puntoDescarga: mergedDest,
          paradasIntermedias: mergedParadas,
          tipoOperacion: effectiveTipoOp,
        );

        final oldTramos = existingTrip.tramos;
        if (oldTramos != null && oldTramos.isNotEmpty) {
          final rebuilt = <Map<String, dynamic>>[];
          for (int i = 0; i < freshLegs.length; i++) {
            final leg = Map<String, dynamic>.from(freshLegs[i]);
            if (i < oldTramos.length && oldTramos[i]['estado'] == 'completado') {
              leg['estado'] = 'completado';
              leg['horaInicio'] = oldTramos[i]['horaInicio'];
              leg['horaFin'] = oldTramos[i]['horaFin'];
              leg['kmGps'] = oldTramos[i]['kmGps'];
            }
            rebuilt.add(leg);
          }
          if (!rebuilt.any((t) => t['estado'] == 'en_ruta')) {
            final firstPending = rebuilt.indexWhere((t) => t['estado'] == 'pendiente');
            if (firstPending != -1) {
              rebuilt[firstPending]['estado'] = 'en_ruta';
              rebuilt[firstPending]['horaInicio'] ??= DateTime.now().toIso8601String();
            }
          }
          updates['tramos'] = rebuilt;
        } else if (freshLegs.isNotEmpty) {
          updates['tramos'] = freshLegs;
        }
      }
    }
    if (idChofer != null) {
      final cleanChofer = idChofer.trim();
      updates['idChofer'] = cleanChofer;
      if (existingTrip != null &&
          (existingTrip.status == 'Programado' || existingTrip.status == 'Borrador')) {
        updates['participantesUids'] = cleanChofer.isEmpty ? <String>[] : <String>[cleanChofer];
      }
      final prevChofer = (existingTrip?.idChofer ?? '').trim();
      if (cleanChofer.isNotEmpty && prevChofer != cleanChofer) {
        final drvLabel = (driverName != null && driverName.trim().isNotEmpty)
            ? SecurityUtils.sanitizeText(driverName.trim())
            : cleanChofer;
        changeParts.add('Conductor: $drvLabel');
      }
    }
    if (driverName != null && driverName.trim().isNotEmpty) {
      updates['driverName'] = SecurityUtils.sanitizeText(driverName.trim());
    }
    if (vehicleId != null && vehicleId.trim().isNotEmpty) {
      final cleanVeh = vehicleId.trim().toUpperCase();
      final editStatus = existingTrip?.status ?? 'Programado';
      if (editStatus != 'Borrador' && editStatus != 'Cancelado') {
        final effEmp = (existingTrip?.idEmpresa.isNotEmpty ?? false)
            ? existingTrip!.idEmpresa
            : currentEmpresaId;
        final resolved = await _resolveAndAssertActiveMotorized(
          plateOrId: cleanVeh,
          empresaId: effEmp,
          contextLabel: 'edición de despacho en vivo',
        );
        updates['vehicleDocId'] = resolved.ref.id;
      }
      updates['vehicleId'] = cleanVeh;
      final prevVeh = (existingTrip?.vehicleId ?? '').trim().toUpperCase();
      if (existingTrip == null || prevVeh != cleanVeh) {
        changeParts.add(prevVeh.isNotEmpty ? 'Tracto: $prevVeh → $cleanVeh' : 'Tracto: $cleanVeh');
      }
    }
    if (patenteRemolque != null) {
      final cleanRem = patenteRemolque.trim().isEmpty ? null : patenteRemolque.trim().toUpperCase();
      updates['patenteRemolque'] = cleanRem;
      final prevRem = (existingTrip?.patenteRemolque ?? '').trim().toUpperCase();
      final nextRemStr = cleanRem ?? '';
      if (existingTrip == null ? nextRemStr.isNotEmpty : prevRem != nextRemStr) {
        changeParts.add(
          'Rampla: ${prevRem.isEmpty ? "Sin asignar" : prevRem} → ${nextRemStr.isEmpty ? "Sin asignar" : nextRemStr}',
        );
      }
    }
    if (tarifaFlete != null) {
      updates['tarifaFlete'] = tarifaFlete;
      updates['value'] = tarifaFlete;
    }
    if (pesoCargaTon != null) {
      updates['pesoCargaTon'] = pesoCargaTon > 0 ? pesoCargaTon : null;
    }
    if (pesoTipo != null && pesoTipo.trim().isNotEmpty) {
      updates['pesoTipo'] =
          (isContainerOp && pesoTipo.trim().toLowerCase() == 'vgm') ? 'vgm' : 'neto';
    }
    if (tipoContenedor != null) {
      updates['tipoContenedor'] =
          (!isContainerOp || tipoContenedor.trim().isEmpty) ? null : tipoContenedor.trim();
    }
    if (incluyeGenset != null) {
      updates['incluyeGenset'] = isContainerOp ? incluyeGenset : false;
    }
    if (containerNumber != null) {
      if (!isContainerOp) {
        updates['containerNumber'] = null;
      } else {
        final cleanCont = SecurityUtils.sanitizeText(containerNumber.trim()).toUpperCase();
        ContainerValidator.assertValidIfPresent(cleanCont);
        final formattedCont = cleanCont.isEmpty ? null : ContainerValidator.clean(cleanCont);
        updates['containerNumber'] = formattedCont;
        final prevCont = (existingTrip?.containerNumber ?? '').trim().toUpperCase();
        final nextCont = formattedCont ?? '';
        if (existingTrip == null ? nextCont.isNotEmpty : prevCont != nextCont) {
          changeParts.add(
            nextCont.isEmpty ? 'Contenedor eliminado' : 'Contenedor: $nextCont',
          );
        }
      }
    }
    if (guideNumber != null) {
      final cleanGuide = SecurityUtils.sanitizeText(guideNumber.trim());
      updates['guideNumber'] = cleanGuide.isEmpty ? null : cleanGuide;
      final prevGuide = (existingTrip?.guideNumber ?? '').trim();
      if (existingTrip == null ? cleanGuide.isNotEmpty : prevGuide != cleanGuide) {
        changeParts.add(cleanGuide.isEmpty ? 'Guía eliminada' : 'Guía: $cleanGuide');
      }
    }
    if (osNumber != null) {
      final cleanOs = SecurityUtils.sanitizeText(osNumber.trim());
      updates['osNumber'] = cleanOs.isEmpty ? null : cleanOs;
      final prevOs = (existingTrip?.osNumber ?? '').trim();
      if (existingTrip == null ? cleanOs.isNotEmpty : prevOs != cleanOs) {
        changeParts.add(cleanOs.isEmpty ? 'OS eliminada' : 'OS: $cleanOs');
      }
    }
    if (billingType != null && TripModel.billingTypesValidos.contains(billingType)) {
      updates['billingType'] = billingType;
    }
    if (comments != null) {
      final cleanComments = SecurityUtils.sanitizeText(comments.trim());
      updates['comments'] = cleanComments;
      final prevComments = (existingTrip?.comments ?? '').trim();
      if (existingTrip == null ? cleanComments.isNotEmpty : prevComments != cleanComments) {
        changeParts.add(
          cleanComments.isEmpty ? 'Instrucciones eliminadas' : 'Instrucciones: $cleanComments',
        );
      }
    }
    if (comisionTipoAplicado != null) {
      updates['comisionTipoAplicado'] = comisionTipoAplicado;
    }
    if (comisionPorcentajeAplicado != null) {
      updates['comisionPorcentajeAplicado'] = comisionPorcentajeAplicado;
    }
    if (comisionMontoCalculado != null) {
      updates['comisionMontoCalculado'] = comisionMontoCalculado;
    }

    final effectiveDriverId = idChofer != null
        ? idChofer.trim()
        : (existingTrip?.idChofer ?? '').trim();
    final effectiveStatus = existingTrip?.status ?? 'Programado';
    final bool isActiveOrScheduled =
        effectiveStatus == 'Programado' || effectiveStatus == 'En Ruta';

    if (effectiveDriverId.isEmpty) {
      // ARQ-005: al desasignar chofer no dejar confirmación colgada
      updates['requiereConfirmacionCambio'] = false;
      updates['ultimoCambioResumen'] = null;
    } else if (marcarConfirmacionCambio && isActiveOrScheduled && changeParts.isNotEmpty) {
      final rawSummary = SecurityUtils.sanitizeText(changeParts.join(' · '));
      final boundedSummary =
          rawSummary.length > 480 ? '${rawSummary.substring(0, 477)}...' : rawSummary;
      updates['ultimoCambioResumen'] = boundedSummary;
      updates['requiereConfirmacionCambio'] = true;
      updates['cambioConfirmadoAt'] = null;
    }
    if (updates.isEmpty) return;

    // Candado 7 (Bloque 3B): verificar no-solapamiento horario si cambia tracto o fecha programada
    if (existingTrip != null &&
        existingTrip.status != 'Borrador' &&
        existingTrip.status != 'Cancelado' &&
        (updates.containsKey('vehicleId') || updates.containsKey('fechaProgramada'))) {
      final effEmp =
          existingTrip.idEmpresa.isNotEmpty ? existingTrip.idEmpresa : currentEmpresaId;
      final candidateTrip = existingTrip.copyWith(
        vehicleId: (updates['vehicleId'] as String?) ?? existingTrip.vehicleId,
        fechaProgramada: fechaProgramada ?? existingTrip.fechaProgramada,
        startDate: fechaProgramada ?? existingTrip.startDate,
      );
      await _assertNoMotorizedOverlapInDb(
        candidate: candidateTrip,
        empresaId: effEmp,
      );
    }

    updates['updatedAt'] = FieldValue.serverTimestamp();
    await _firestore.collection('viajes').doc(tripId).update(updates);
    await _logAction(
      accion: 'EDICION_DESPACHO_VIVO',
      coleccion: 'viajes',
      documentoId: tripId,
      detalles: updates,
    );

    // CNT-008: disparar recálculo histórico (cubriendo tanto el mes previo como el nuevo si cambió fecha)
    final recalcEmpresa = (existingTrip?.idEmpresa.isNotEmpty ?? false)
        ? existingTrip!.idEmpresa
        : currentEmpresaId;
    final DateTime? prevStart = existingTrip?.startDate;
    final DateTime? nextStart = fechaProgramada ?? prevStart;
    DateTime? earliest;
    if (prevStart != null && nextStart != null) {
      earliest = prevStart.isBefore(nextStart) ? prevStart : nextStart;
    } else {
      earliest = prevStart ?? nextStart;
    }
    if (earliest != null) {
      await _queueHistoricalRecalcIfNeeded(recalcEmpresa, earliest);
    }
  }

  /// Anula un servicio programado o activo desde Despacho Central,
  /// retirándolo automáticamente de la cola `Programado` del conductor en cabina.
  Future<void> anularDespacho(String tripId, {required String motivo}) async {
    final cleanMotivo = SecurityUtils.sanitizeText(motivo.trim());
    if (cleanMotivo.length < 5) {
      throw ArgumentError('El motivo de cancelación debe tener al menos 5 caracteres.');
    }

    final tripRef = _firestore.collection('viajes').doc(tripId);
    final preSnap = await tripRef.get();
    final preData = preSnap.data();
    final preEmp = (preData?['idEmpresa'] ?? currentEmpresaId).toString().trim();
    final preVehKey = (preData?['vehicleId'] ?? '').toString().trim();
    final vehicleRef = (preVehKey.isNotEmpty && preEmp.isNotEmpty)
        ? await _resolveVehicleRef(preVehKey, preEmp)
        : null;
    String auditEmpresa = currentEmpresaId;
    DateTime? recalcStartDate;

    await _firestore.runTransaction<void>((tx) async {
      final snap = await tx.get(tripRef);
      final vehSnap = vehicleRef != null ? await tx.get(vehicleRef) : null;
      if (!snap.exists || snap.data() == null) {
        throw StateError('El viaje no existe y no puede anularse.');
      }
      final data = snap.data()!;
      final status = (data['status'] ?? '').toString();
      if (TripModel.estadosInmutables.contains(status)) {
        throw StateError(
          'Viaje bloqueado por liquidación/facturación ($status). No puede anularse.',
        );
      }
      auditEmpresa = (data['idEmpresa'] ?? currentEmpresaId).toString();
      recalcStartDate = TmsBackbone.parseNullableDate(data['startDate']);

      if (vehicleRef != null &&
          (vehSnap?.exists ?? false) &&
          (vehSnap!.data()?['viajeActivoId'] ?? '').toString().trim() == tripId) {
        tx.update(vehicleRef, {'viajeActivoId': null});
      }

      tx.update(tripRef, {
        'status': 'Cancelado',
        'hitoActual': TripMilestone.cancelado.persistedValue,
        'requiereConfirmacionCambio': false,
        'canceladoAt': FieldValue.serverTimestamp(),
        'canceladoPor': currentChoferId,
        'motivoCancelacion': cleanMotivo,
      });
    });

    await _logAction(
      accion: 'ANULACION_DESPACHO',
      coleccion: 'viajes',
      documentoId: tripId,
      detalles: {
        'motivoCancelacion': cleanMotivo,
        'idEmpresa': auditEmpresa,
      },
    );

    if (recalcStartDate != null) {
      await _queueHistoricalRecalcIfNeeded(auditEmpresa, recalcStartDate!);
    }
  }

  /// Registra un relevo en ruta (Conductor A -> Conductor B) de forma transaccional,
  /// preservando hitos, actualizando `participantesUids` y acreditando `kmTramoA` al Tracto A.
  Future<void> registrarRelevoViaje({
    required String tripId,
    required String conductorAId,
    required String conductorANombre,
    required String patenteTractoA,
    required double kmTramoA,
    required String conductorBId,
    required String conductorBNombre,
    required String patenteTractoB,
    String? motivo,
  }) async {
    if (kmTramoA < 0 || !kmTramoA.isFinite) {
      throw ArgumentError('Los kilómetros del Tramo A deben ser mayores o iguales a 0.');
    }
    if (conductorBId.trim().isEmpty) {
      throw ArgumentError('Debe especificar el conductor de relevo (Conductor B).');
    }
    await _assertDriverLaborallyActive(conductorBId.trim());

    final tripRef = _firestore.collection('viajes').doc(tripId);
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
    final empresaId = (preData['idEmpresa'] ?? currentEmpresaId).toString();

    String? activeShiftBId;
    if (empresaId.isNotEmpty) {
      final shiftSnap = await _firestore
          .collection('jornadas')
          .where('idEmpresa', isEqualTo: empresaId)
          .where('idChofer', isEqualTo: conductorBId.trim())
          .where('status', isEqualTo: 'Activa')
          .limit(1)
          .get();
      if (shiftSnap.docs.isNotEmpty) {
        activeShiftBId = shiftSnap.docs.first.id;
      }
    }

    final resolvedB = await _resolveAndAssertActiveMotorized(
      plateOrId: patenteTractoB.trim(),
      empresaId: empresaId,
      contextLabel: 'relevo en ruta (Tracto B)',
    );
    await _assertNoActiveTripConflict(
      vehicle: resolvedB.vehicle,
      empresaId: empresaId,
      excludingTripId: tripId,
    );

    final vehicleARef = patenteTractoA.trim().isNotEmpty
        ? await _resolveVehicleRef(patenteTractoA.trim(), empresaId)
        : null;
    final vehicleBRef = resolvedB.ref;
    final bool sameVehicleDoc =
        vehicleARef != null && vehicleARef.path == vehicleBRef.path;

    DateTime? recalcStartDate;

    await _firestore.runTransaction<void>((tx) async {
      // TODAS las lecturas (tx.get) antes de cualquier escritura
      final tripSnap = await tx.get(tripRef);
      final vehicleASnap = vehicleARef != null ? await tx.get(vehicleARef) : null;
      final vehicleBSnap = sameVehicleDoc ? vehicleASnap : await tx.get(vehicleBRef);

      if (!tripSnap.exists || tripSnap.data() == null) {
        throw StateError('El viaje no existe y no puede relevarse.');
      }
      final data = tripSnap.data()!;
      final tripEmpresa = (data['idEmpresa'] ?? '').toString();
      if (currentEmpresaId.isNotEmpty && tripEmpresa != currentEmpresaId) {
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
      recalcStartDate = TmsBackbone.parseNullableDate(data['startDate']);

      final existingRelays = ((data['tramosRelevo'] as List?) ?? const [])
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .where((m) => m['estadoTramo'] != 'en_curso_relevo')
          .toList();

      final nowDt = DateTime.now();
      final nowIso = TripModel.serializeStartDate(nowDt);
      final applyOdoA = kmTramoA > 0 && vehicleARef != null && (vehicleASnap?.exists ?? false);
      final cleanMotivo = motivo != null ? SecurityUtils.sanitizeText(motivo.trim()) : null;

      existingRelays.add({
        'conductorId': conductorAId.trim(),
        'conductorNombre': SecurityUtils.sanitizeText(conductorANombre.trim()),
        'patenteTracto': patenteTractoA.trim().toUpperCase(),
        'kmRecorridos': kmTramoA,
        'estadoTramo': 'cerrado_relevo',
        'fechaRelevo': nowIso,
        'odometerApplied': applyOdoA,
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
      final currentDriverId = (data['idChofer'] ?? '').toString().trim();
      if (currentDriverId.isNotEmpty) participants.add(currentDriverId);
      if (conductorAId.trim().isNotEmpty) participants.add(conductorAId.trim());
      participants.add(conductorBId.trim());

      if (sameVehicleDoc && (vehicleASnap?.exists ?? false)) {
        final patch = _buildVehicleHistoryStampPatch(
          existingData: vehicleASnap!.data(),
          activityDate: nowDt,
          isMotorized: true,
          activeTripId: tripId,
        );
        if (applyOdoA) {
          patch['currentOdometer'] = FieldValue.increment(kmTramoA);
        }
        tx.update(vehicleARef, patch);
      } else {
        if (vehicleARef != null && (vehicleASnap?.exists ?? false)) {
          final aData = vehicleASnap!.data();
          final shouldClearA = (aData?['viajeActivoId'] ?? '').toString().trim() == tripId;
          final patchA = _buildVehicleHistoryStampPatch(
            existingData: aData,
            activityDate: nowDt,
            isMotorized: true,
            clearActiveTrip: shouldClearA,
          );
          if (applyOdoA) {
            patchA['currentOdometer'] = FieldValue.increment(kmTramoA);
          }
          tx.update(vehicleARef, patchA);
        }
        if (vehicleBSnap?.exists ?? false) {
          tx.update(
            vehicleBRef,
            _buildVehicleHistoryStampPatch(
              existingData: vehicleBSnap!.data(),
              activityDate: nowDt,
              isMotorized: true,
              activeTripId: tripId,
            ),
          );
        }
      }

      tx.update(tripRef, {
        'idChofer': conductorBId.trim(),
        'driverName': SecurityUtils.sanitizeText(conductorBNombre.trim()),
        'vehicleId': patenteTractoB.trim().toUpperCase(),
        'vehicleDocId': vehicleBRef.id,
        'idJornada': activeShiftBId ?? '',
        'relevoInicioAt': nowIso,
        'tramosRelevo': existingRelays,
        'participantesUids': participants.toList(),
        'requiereConfirmacionCambio': true,
        'cambioConfirmadoAt': null,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });

    await _logAction(
      accion: 'RELEVO_EN_RUTA',
      coleccion: 'viajes',
      documentoId: tripId,
      detalles: {
        'conductorAId': conductorAId.trim(),
        'kmTramoA': kmTramoA,
        'conductorBId': conductorBId.trim(),
        'patenteTractoB': patenteTractoB.trim().toUpperCase(),
        if (motivo != null && motivo.trim().isNotEmpty) 'motivo': motivo.trim(),
      },
    );

    if (recalcStartDate != null) {
      await _queueHistoricalRecalcIfNeeded(empresaId, recalcStartDate!);
    }
  }

  // Registra un cambio de hito operativo canónico (TripMilestone), sincroniza tramos[].estado
  // y contabiliza los KM reales del Tramo 1 al avanzar a "En Ruta a Destino".
  // Offline-first (`PRF-025`): nunca bloquea la cabina en zonas sin cobertura 4G.
  Future<void> registrarHito(
    String tripId,
    String nombreHito, {
    String? geocerca,
    double? currentOdometerKm,
    double? currentLat,
    double? currentLng,
  }) async {
    _lastWriteWasQueuedOffline = false;
    final milestone = TripMilestone.fromRaw(nombreHito);
    final canonicalHito = milestone.persistedValue;
    final nowIso = DateTime.now().toIso8601String();

    final nuevoHito = <String, dynamic>{
      'nombre': canonicalHito,
      if (nombreHito.trim().isNotEmpty && nombreHito.trim() != canonicalHito)
        'detalle': SecurityUtils.sanitizeText(nombreHito.trim()),
      'timestamp': nowIso,
    };
    if (geocerca != null) {
      nuevoHito['geocerca'] = geocerca;
    }

    final updates = <String, dynamic>{
      'hitoActual': canonicalHito,
      'hitos': FieldValue.arrayUnion([nuevoHito]),
    };

    try {
      final docSnap = await _getDocWithCacheFallback(
        _firestore.collection('viajes').doc(tripId),
      );
      final data = docSnap.data();
      if (data != null) {
        final rawTramos = data['tramos'];
        if (rawTramos is List && rawTramos.isNotEmpty) {
          final tramosList = rawTramos
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList();
          if (tramosList.isNotEmpty) {
            updates['tramos'] = syncTramosForMilestone(tramosList, milestone, nowIso);
          }
        }

        if (milestone == TripMilestone.enRutaDestino) {
          final odoInicio = (data['odometroInicioTramo'] as num?)?.toDouble();
          final latInicio = (data['latInicioTramo'] as num?)?.toDouble();
          final lngInicio = (data['lngInicioTramo'] as num?)?.toDouble();

          final odoDelta = (currentOdometerKm != null && odoInicio != null && currentOdometerKm > odoInicio)
              ? (currentOdometerKm - odoInicio)
              : 0.0;
          final gpsDelta = (currentLat != null &&
                  currentLng != null &&
                  latInicio != null &&
                  lngInicio != null &&
                  currentLat != 0 &&
                  currentLng != 0)
              ? (Geolocator.distanceBetween(latInicio, lngInicio, currentLat, currentLng) / 1000.0)
              : 0.0;

          final kmTramo1 = double.parse(math.max(odoDelta, gpsDelta).toStringAsFixed(1));
          updates['kmTramo1'] = kmTramo1;
        }
      }
    } catch (_) {}

    if (milestone == TripMilestone.enRutaDestino) {
      if (currentOdometerKm != null && currentOdometerKm > 0) {
        updates['odometroInicioTramo'] = currentOdometerKm;
      }
      if (currentLat != null && currentLng != null && currentLat != 0 && currentLng != 0) {
        updates['latInicioTramo'] = currentLat;
        updates['lngInicioTramo'] = currentLng;
      }
    }

    await _awaitWriteOfflineSafe(
      _firestore.collection('viajes').doc(tripId).update(updates),
    );
  }

  /// Confirma en Firestore que el conductor recibió las modificaciones realizadas desde Despacho Central.
  Future<void> confirmarCambioDespacho(String tripId) async {
    _lastWriteWasQueuedOffline = false;
    await _awaitWriteOfflineSafe(
      _firestore.collection('viajes').doc(tripId).update({
        'requiereConfirmacionCambio': false,
        'cambioConfirmadoAt': FieldValue.serverTimestamp(),
      }),
    );
  }

  /// Guarda el contenedor ISO 6346 y la guía de despacho capturados en cabina para flujos de exportación.
  Future<void> actualizarContenedorYGuiaExportacion({
    required String tripId,
    required String containerNumber,
    required String guideNumber,
  }) async {
    _lastWriteWasQueuedOffline = false;
    final cleanContainer = SecurityUtils.sanitizeText(containerNumber).toUpperCase();
    ContainerValidator.assertValidIfPresent(cleanContainer);
    final cleanGuide = SecurityUtils.sanitizeText(guideNumber);
    await _awaitWriteOfflineSafe(
      _firestore.collection('viajes').doc(tripId).update({
        'containerNumber': cleanContainer,
        'guideNumber': cleanGuide,
      }),
    );
  }

  /// Consulta segura de patentes ocupadas (tractocamiones y semirremolques) por otros conductores.
  /// Lee los campos ligeros de ocupación (`ocupadoPorUid`, `ocupadoPorNombre`) directamente desde `vehiculos`
  /// (legible por `isSameEmpresa()` para `CHOFER` sin consultar jamás `usuarios` ni `jornadas`/`viajes` ajenos).
  /// Para `ADMIN`/`SUPER_ADMIN`, combina además jornadas/viajes activos legacy.
  Future<Map<String, String>> getOccupiedTractorPlates({
    required String excludeDriverId,
  }) async {
    if (currentEmpresaId.isEmpty) return const {};

    final occupied = <String, String>{};
    try {
      final vehSnap = await _getQueryWithCacheFallback(
        _firestore
            .collection('vehiculos')
            .where('idEmpresa', isEqualTo: currentEmpresaId),
      );
      for (final doc in vehSnap.docs) {
        final d = doc.data();
        final occUid = (d['ocupadoPorUid'] ?? '').toString().trim();
        final plate = (d['patente'] ?? '').toString().trim().toUpperCase();
        if (plate.isNotEmpty && occUid.isNotEmpty && occUid != excludeDriverId) {
          final occName = (d['ocupadoPorNombre'] ?? '').toString().trim();
          occupied[plate] = occName.isNotEmpty ? occName : 'otro conductor';
        }
      }
    } catch (_) {}

    final isAdmin = currentUser?.rol == 'ADMIN' || currentUser?.rol == 'SUPER_ADMIN';
    if (!isAdmin) return occupied;

    try {
      final results = await Future.wait([
        _firestore
            .collection('jornadas')
            .where('idEmpresa', isEqualTo: currentEmpresaId)
            .where('status', isEqualTo: 'Activa')
            .limit(60)
            .get(),
        _firestore
            .collection('viajes')
            .where('idEmpresa', isEqualTo: currentEmpresaId)
            .where('status', isEqualTo: 'En Ruta')
            .limit(60)
            .get(),
      ]);

      for (final doc in results[0].docs) {
        final d = doc.data();
        final choferId = (d['idChofer'] ?? '').toString();
        final plate = (d['patenteCamion'] ?? '').toString().trim().toUpperCase();
        if (plate.isNotEmpty && choferId != excludeDriverId && !occupied.containsKey(plate)) {
          occupied[plate] = 'otro conductor';
        }
      }

      for (final doc in results[1].docs) {
        final d = doc.data();
        final choferId = (d['idChofer'] ?? '').toString();
        final plate = (d['vehicleId'] ?? '').toString().trim().toUpperCase();
        final trailerPlate = (d['patenteRemolque'] ?? '').toString().trim().toUpperCase();
        final driverName = (d['driverName'] ?? '').toString().trim();
        if (choferId != excludeDriverId) {
          if (plate.isNotEmpty &&
              (!occupied.containsKey(plate) ||
                  (occupied[plate] == 'otro conductor' && driverName.isNotEmpty))) {
            occupied[plate] = driverName.isNotEmpty ? driverName : 'otro conductor';
          }
          if (trailerPlate.isNotEmpty &&
              (!occupied.containsKey(trailerPlate) ||
                  (occupied[trailerPlate] == 'otro conductor' && driverName.isNotEmpty))) {
            occupied[trailerPlate] = driverName.isNotEmpty ? driverName : 'otro conductor';
          }
        }
      }
    } catch (_) {}
    return occupied;
  }

  // ================= VEHÍCULOS Y CONFIGURACIÓN =================

  /// Escucha en tiempo real la lista de camiones registrados para esta empresa.
  Stream<List<VehicleModel>> watchVehicles() {
    if (currentEmpresaId.isEmpty) return Stream.value(const <VehicleModel>[]);
    return _firestore
        .collection('vehiculos')
        .where('idEmpresa', isEqualTo: currentEmpresaId)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs
          .map((doc) => VehicleModel.fromMap(doc.data(), doc.id))
          .toList();
    });
  }

  /// Actualiza datos operativos/combustible de un vehículo desde cabina sin depender de AdminRepository.
  Future<void> updateVehicle(VehicleModel vehicle) async {
    if (vehicle.id.isEmpty || currentEmpresaId.isEmpty) return;
    _lastWriteWasQueuedOffline = false;
    await _awaitWriteOfflineSafe(
      _firestore.collection('vehiculos').doc(vehicle.id).update(vehicle.toMap()),
    );
  }

  /// Escucha la configuración operacional de la empresa del usuario actual.
  Stream<CompanyConfigModel?> watchCompanyConfig() {
    if (currentEmpresaId.isEmpty) return Stream.value(null);
    return _firestore
        .collection('configuraciones_empresa')
        .doc(currentEmpresaId)
        .snapshots()
        .map((doc) => doc.exists && doc.data() != null
            ? CompanyConfigModel.fromMap(doc.data()!, doc.id)
            : CompanyConfigModel(idEmpresa: currentEmpresaId));
  }

  // ================= VIÁTICOS =================

  /// Guarda una rendición de viáticos en Firestore con estado 'pendiente'.
  /// Exige `fechaFin >= fechaInicio` (`CNT-018`). Offline-first (`PRF-025`).
  Future<void> saveViatico(ViaticoModel viatico) async {
    _lastWriteWasQueuedOffline = false;
    final startDay = DateTime(viatico.fechaInicio.year, viatico.fechaInicio.month, viatico.fechaInicio.day);
    final endDay = DateTime(viatico.fechaFin.year, viatico.fechaFin.month, viatico.fechaFin.day);
    if (endDay.isBefore(startDay)) {
      throw ArgumentError('La fecha de término de la rendición no puede ser anterior a la fecha de inicio.');
    }
    await _awaitWriteOfflineSafe(
      _firestore.collection('viaticos').doc(viatico.id).set(viatico.toMap()),
    );
  }

  /// Elimina una rendición de viáticos pendiente de Firestore. Offline-first (`PRF-025`).
  Future<void> deleteViatico(String viaticoId) async {
    _lastWriteWasQueuedOffline = false;
    await _awaitWriteOfflineSafe(
      _firestore.collection('viaticos').doc(viaticoId).delete(),
    );
  }

  /// Confirma digitalmente la recepción de un viático pagado en EFECTIVO (`VE-AAAA-NNNN`)
  /// desde la APK del beneficiario exacto (`ENTREGADO_POR_CONFIRMAR -> CONFIRMADO_APK`)
  /// dejando trazabilidad inmutable en `auditoria` (Bloque 2B · 2.4).
  /// Bloquea suplantación cruzada (`idChofer != currentChoferId`).
  Future<void> confirmCashViaticoReceiptApk({
    required String viaticoId,
  }) async {
    final cleanId = viaticoId.trim();
    if (cleanId.isEmpty || currentChoferId.isEmpty || currentEmpresaId.isEmpty) {
      throw ArgumentError('Sesión de conductor o viaticoId inválido.');
    }
    _lastWriteWasQueuedOffline = false;

    final viaticoRef = _firestore.collection('viaticos').doc(cleanId);
    final snap = await viaticoRef.get();
    if (!snap.exists || snap.data() == null) {
      throw StateError('El comprobante de viático $cleanId no existe.');
    }
    final data = snap.data()!;
    if ((data['idEmpresa'] ?? '').toString().trim() != currentEmpresaId) {
      throw StateError('Acceso denegado: aislamiento multi-tenant.');
    }
    if ((data['idChofer'] ?? '').toString().trim() != currentChoferId) {
      throw StateError('Solo el conductor beneficiario puede confirmar la recepción de este efectivo.');
    }
    if (data['estado'] != 'pagado' || data['metodoPago'] != PaymentRecord.metodoEfectivo) {
      throw StateError('Este viático no corresponde a un pago en efectivo pendiente de confirmación.');
    }
    if (data['estadoConformidad'] != PaymentRecord.conformidadEntregadoPorConfirmar) {
      throw StateError('La recepción de este vale en efectivo ya fue confirmada.');
    }

    final auditLog = AuditLogModel(
      id: const Uuid().v4(),
      idUsuario: currentChoferId,
      nombreUsuario: currentUser?.nombre ?? 'Conductor',
      idEmpresa: currentEmpresaId,
      accion: 'CONFIRMACION_APK_VALE_EFECTIVO',
      coleccion: 'viaticos',
      documentoId: cleanId,
      detalles: {
        'folioEfectivo': data['folioEfectivo'],
        'hashVerificacion': data['hashVerificacion'],
        'montoTotal': data['montoTotal'],
      },
      fecha: DateTime.now(),
    );
    final auditPayload = auditLog.toMap();
    auditPayload['fecha'] = FieldValue.serverTimestamp();

    final batch = _firestore.batch();
    // Exactamente los 3 campos autorizados en `canBeneficiaryConfirmCashViatico` (`firestore.rules`)
    batch.update(viaticoRef, {
      'estadoConformidad': PaymentRecord.conformidadConfirmadoApk,
      'confirmadoPor': currentChoferId,
      'confirmadoAt': FieldValue.serverTimestamp(),
    });
    batch.set(_firestore.collection('auditoria').doc(auditLog.id), auditPayload);
    await _awaitWriteOfflineSafe(batch.commit());
  }

  /// Consolidación Spark-Ready determinista del último ciclo cerrado del propio conductor (`2.3`).
  /// - 0 Cloud Functions, 0 lecturas de viajes si el período ya existe en [existingViaticos].
  /// - Salta períodos sin saldo (`\$0`).
  Future<ViaticoModel?> consolidateOwnAutoViaticoIfDue({
    required UserModel driver,
    required CompanyConfigModel config,
    required List<ViaticoModel> existingViaticos,
    DateTime? now,
  }) async {
    final refNow = now ?? DateTime.now();
    if (driver.uid != currentChoferId || driver.idEmpresa != currentEmpresaId) {
      return null;
    }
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
    for (final existing in existingViaticos) {
      if (existing.id == docId) return null;
      final sB = DateTime(existing.fechaInicio.year, existing.fechaInicio.month, existing.fechaInicio.day);
      final eB = DateTime(existing.fechaFin.year, existing.fechaFin.month, existing.fechaFin.day);
      if (!closedCycle.start.isAfter(eB) && !closedCycle.end.isBefore(sB)) {
        return null;
      }
    }

    final trips = await getTripsByDateRange(closedCycle.start, closedCycle.end);
    final candidate = ViaticoAutomationService.buildClosedCycleCandidate(
      driver: driver,
      config: config,
      cycleTrips: trips,
      existingDriverViaticos: existingViaticos,
      now: refNow,
    );
    if (candidate == null) return null;

    final viaticoRef = _firestore.collection('viaticos').doc(candidate.id);
    final existingSnap = await viaticoRef.get();
    if (existingSnap.exists) return null;

    await _awaitWriteOfflineSafe(viaticoRef.set(candidate.toMap()));
    return candidate;
  }


  /// Escucha en tiempo real las rendiciones del chofer para pintar el calendario.
  Stream<List<ViaticoModel>> watchViaticos() {
    return _firestore
        .collection('viaticos')
        .where('idChofer', isEqualTo: currentChoferId)
        .where('idEmpresa', isEqualTo: currentEmpresaId)
        .orderBy('creadoEn', descending: true)
        .snapshots()
        .map((snap) => snap.docs
            .map((doc) => ViaticoModel.fromMap(doc.data(), doc.id))
            .toList());
  }

  /// Obtiene un viaje puntual por ID validando pertenencia a la empresa activa (`ARQ-015`).
  Future<TripModel?> getTripById(String tripId) async {
    final id = tripId.trim();
    final emp = currentEmpresaId.trim();
    if (id.isEmpty || emp.isEmpty) return null;
    final snap = await _firestore.collection('viajes').doc(id).get();
    if (!snap.exists || snap.data() == null) return null;
    final trip = TripModel.fromMap(snap.data()!, snap.id);
    if (trip.idEmpresa.trim() != emp) return null;
    return trip;
  }

  // ================= INCIDENCIAS =================

  Future<void> reportIncidencia(IncidenciaModel incidencia) async {
    _lastWriteWasQueuedOffline = false;
    final sanitized = incidencia.copyWith(
      descripcion: SecurityUtils.sanitizeText(incidencia.descripcion),
    );
    await _awaitWriteOfflineSafe(
      _firestore.collection('incidencias').doc(sanitized.id).set(sanitized.toMap()),
    );

    await _logAction(
      accion: 'REPORTE_INCIDENCIA',
      coleccion: 'incidencias',
      documentoId: sanitized.id,
      detalles: {'tipo': sanitized.tipo},
    );
  }

  // ================= AUXILIARES DE SEGURIDAD =================

  Future<void> _logAction({
    required String accion,
    required String coleccion,
    required String documentoId,
    required Map<String, dynamic> detalles,
  }) async {
    try {
      final log = AuditLogModel(
        id: const Uuid().v4(),
        idUsuario: currentChoferId,
        nombreUsuario: currentUser?.nombre ?? 'Desconocido',
        idEmpresa: currentEmpresaId,
        accion: accion,
        coleccion: coleccion,
        documentoId: documentoId,
        detalles: detalles,
        fecha: DateTime.now(),
      );

      final payload = log.toMap();
      payload['fecha'] = FieldValue.serverTimestamp();
      await _awaitWriteOfflineSafe(
        _firestore.collection('auditoria').doc(log.id).set(payload),
        updateLastFlag: false,
      );
    } catch (e) {
      // Fallo silencioso de auditoría para no bloquear la operación principal
      AppLogger.e('Error al guardar log de auditoría', e);
    }
  }
}
