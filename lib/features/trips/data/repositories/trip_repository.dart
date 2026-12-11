import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:uuid/uuid.dart';
import '../../domain/models/trip_model.dart';
import '../../domain/models/expense_model.dart';
import '../../domain/models/shift_model.dart';
import '../../domain/models/vehicle_model.dart';
import '../../domain/models/viatico_model.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../admin/domain/models/service_request_model.dart';
import '../../../admin/domain/models/incidencia_model.dart';
import '../../../../core/models/audit_log_model.dart';
import '../../../../core/utils/security_utils.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../admin/domain/services/cierre_mensual_service.dart';
import '../../domain/services/route_mission_service.dart';

class TripRepository {
  final FirebaseFirestore _firestore;
  final UserModel? currentUser;
  final CierreMensualService _cierreService;

  TripRepository({
    FirebaseFirestore? firestore,
    this.currentUser,
    CierreMensualService? cierreService,
  })  : _firestore = firestore ?? FirebaseFirestore.instance,
        _cierreService = cierreService ?? CierreMensualService(firestore: firestore);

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
        .snapshots()
        .map((snapshot) {
      if (snapshot.docs.isEmpty) return null;
      final doc = snapshot.docs.first;
      return ShiftModel.fromMap(doc.data(), doc.id);
    });
  }

  Future<void> startShift(ShiftModel shift) async {
    await _firestore.collection('jornadas').doc(shift.id).set(shift.toMap());

    // Actualizar el odómetro actual del vehículo
    try {
      final snap = await _firestore.collection('vehiculos')
          .where('idEmpresa', isEqualTo: shift.idEmpresa)
          .where('patente', isEqualTo: shift.patenteCamion)
          .limit(1)
          .get();
      if (snap.docs.isNotEmpty) {
        await snap.docs.first.reference.update({'currentOdometer': shift.startOdometer.toDouble()});
      }
    } catch (_) {}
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
    final updateData = <String, dynamic>{
      'endTime': DateTime.now().toIso8601String(),
      'endOdometer': endOdometer,
      'status': 'Cerrada',
    };
    if (tripsKm != null) updateData['tripsKm'] = tripsKm;
    if (totalGpsKm != null) updateData['totalGpsKm'] = totalGpsKm;
    if (unregisteredKm != null) updateData['unregisteredKm'] = unregisteredKm;
    if (unregisteredReason != null) updateData['unregisteredReason'] = unregisteredReason;
    if (odometerVariationPercent != null) updateData['odometerVariationPercent'] = odometerVariationPercent;

    await _firestore.collection('jornadas').doc(shiftId).update(updateData);

    // Actualizar el odómetro actual del vehículo al cerrar la jornada
    try {
      final shiftSnap = await _firestore.collection('jornadas').doc(shiftId).get();
      if (shiftSnap.exists) {
        final shiftMap = shiftSnap.data()!;
        final snap = await _firestore.collection('vehiculos')
            .where('idEmpresa', isEqualTo: shiftMap['idEmpresa'])
            .where('patente', isEqualTo: shiftMap['patenteCamion'])
            .limit(1)
            .get();
        if (snap.docs.isNotEmpty) {
          await snap.docs.first.reference.update({'currentOdometer': endOdometer.toDouble()});
        }
      }
    } catch (_) {}

    final auditDetails = <String, dynamic>{'endOdometer': endOdometer};
    if (tripsKm != null) auditDetails['tripsKm'] = tripsKm;
    if (totalGpsKm != null) auditDetails['totalGpsKm'] = totalGpsKm;
    if (unregisteredKm != null) auditDetails['unregisteredKm'] = unregisteredKm;
    if (odometerVariationPercent != null) auditDetails['odometerVariationPercent'] = odometerVariationPercent;

    await _logAction(
      accion: 'CIERRE_JORNADA',
      coleccion: 'jornadas',
      documentoId: shiftId,
      detalles: auditDetails,
    );
  }

  // ================= VIAJES Y GASTOS =================

  // Escucha en TIEMPO REAL los viajes activos del chofer en su empresa
  Stream<List<TripModel>> watchActiveTrips() {
    return _firestore
        .collection('viajes')
        .where('idEmpresa', isEqualTo: currentEmpresaId)
        .where('idChofer', isEqualTo: currentChoferId)
        .where('status', isEqualTo: 'En Ruta')
        .snapshots()
        .map((snapshot) {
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

  /// Vincula un viaje programado desde Despacho Central a la jornada activa y lo pasa a 'En Ruta'.
  Future<void> iniciarViajeProgramado({
    required String tripId,
    required String idJornada,
    String? vehicleId,
    String? patenteRemolque,
  }) async {
    final updates = <String, dynamic>{
      'idJornada': idJornada,
      'status': 'En Ruta',
      'hitoActual': 'En Ruta a Origen',
      'startDate': FieldValue.serverTimestamp(),
      'hitos': FieldValue.arrayUnion([
        {
          'nombre': 'En Ruta a Origen',
          'timestamp': DateTime.now().toIso8601String(),
          'origen': 'cabina_activacion_despacho',
        }
      ]),
    };
    if (vehicleId != null && vehicleId.trim().isNotEmpty) {
      updates['vehicleId'] = vehicleId.trim().toUpperCase();
    }
    if (patenteRemolque != null && patenteRemolque.trim().isNotEmpty) {
      updates['patenteRemolque'] = patenteRemolque.trim().toUpperCase();
    }
    await _firestore.collection('viajes').doc(tripId).update(updates);
  }

  // Escucha en TIEMPO REAL todos los viajes de una jornada específica
  Stream<List<TripModel>> watchShiftTrips(String shiftId) {
    return _firestore
        .collection('viajes')
        .where('idEmpresa', isEqualTo: currentEmpresaId)
        .where('idJornada', isEqualTo: shiftId)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) => TripModel.fromMap(doc.data(), doc.id)).toList();
    });
  }

  /// Obtiene los destinos más frecuentes visitados por el chofer
  Future<List<String>> getFrequentDestinations({int limit = 5}) async {
    try {
      final snap = await _firestore
          .collection('viajes')
          .where('idEmpresa', isEqualTo: currentEmpresaId)
          .where('idChofer', isEqualTo: currentChoferId)
          .get(const GetOptions(source: Source.serverAndCache));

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

    final updates = <String, dynamic>{
      'paradasIntermedias': existingStops,
    };
    if (newTramos != null) {
      updates['tramos'] = newTramos;
    }

    await _firestore.collection('viajes').doc(tripId).update(updates);

    await registrarHito(
      tripId,
      'Parada agregada: $sanitizedStop',
      geocerca: RouteMissionService.findGeofenceForClient(sanitizedStop) ??
          RouteMissionService.findGeofenceForDestination(sanitizedStop),
    );

    await _logAction(
      accion: 'AGREGAR_PARADA_INTERMEDIA',
      coleccion: 'viajes',
      documentoId: tripId,
      detalles: {'stop': sanitizedStop, 'totalStops': existingStops.length},
    );
  }

  // Obtiene los viajes de un chofer en un rango de fechas para rendición de viáticos
  Future<List<TripModel>> getTripsByDateRange(DateTime start, DateTime end) async {
    final snapshot = await _firestore
        .collection('viajes')
        .where('idEmpresa', isEqualTo: currentEmpresaId)
        .where('idChofer', isEqualTo: currentChoferId)
        .get(const GetOptions(source: Source.server));

    final trips = snapshot.docs.map((doc) => TripModel.fromMap(doc.data(), doc.id)).toList();
    
    // Filtrado local para evitar requerir Composite Indexes en Firestore tempranamente
    return trips.where((t) {
      return t.startDate.isAfter(start.subtract(const Duration(days: 1))) && 
             t.startDate.isBefore(end.add(const Duration(days: 1)));
    }).toList();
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
      return snapshot.docs.map((doc) => ExpenseModel.fromMap(doc.data(), doc.id)).toList();
    });
  }

  // Guarda un gasto directamente en Firestore
  Future<void> addExpense(ExpenseModel expense) async {
    await _firestore.collection('gastos').doc(expense.id).set(expense.toMap());
    await _queueHistoricalRecalcIfNeeded(expense.idEmpresa, expense.date);
  }

  // Inicia un nuevo viaje (siempre parte en hito inicial 'Inicio', nunca en 'En Faena')
  Future<void> startTrip(TripModel trip) async {
    final initialHito = (trip.hitoActual == null || trip.hitoActual!.trim().isEmpty)
        ? 'Inicio'
        : trip.hitoActual!;
    // Sanitizar campos de texto
    final sanitizedTrip = trip.copyWith(
      origin: SecurityUtils.sanitizeText(trip.origin),
      destination: SecurityUtils.sanitizeText(trip.destination),
      comments: SecurityUtils.sanitizeText(trip.comments),
      hitoActual: initialHito,
    );
    await _firestore.collection('viajes').doc(sanitizedTrip.id).set(sanitizedTrip.toMap());
    await _queueHistoricalRecalcIfNeeded(sanitizedTrip.idEmpresa, sanitizedTrip.startDate);
  }

  Future<void> _queueHistoricalRecalcIfNeeded(String idEmpresa, DateTime recordDate) async {
    if (idEmpresa.isEmpty) return;
    final now = DateTime.now();
    final startOfCurrentMonth = DateTime(now.year, now.month, 1);
    if (recordDate.isBefore(startOfCurrentMonth)) {
      await _cierreService.queueRecalculation(idEmpresa, recordDate);
    }
  }

  Future<DocumentReference<Map<String, dynamic>>?> _resolveVehicleRef(
    String? vehicleKey,
    String empresaId,
  ) async {
    if (vehicleKey == null || vehicleKey.isEmpty) return null;

    final directRef = _firestore.collection('vehiculos').doc(vehicleKey);
    final directSnap = await directRef.get();
    if (directSnap.exists) return directRef;

    if (empresaId.isEmpty) return null;
    final byPlate = await _firestore
        .collection('vehiculos')
        .where('idEmpresa', isEqualTo: empresaId)
        .where('patente', isEqualTo: vehicleKey)
        .limit(1)
        .get();
    if (byPlate.docs.isNotEmpty) return byPlate.docs.first.reference;

    final normalizedKey = vehicleKey.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '').toUpperCase();
    final allEmpresa = await _firestore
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

  Future<void> _commitTripClosure({
    required String tripId,
    required Map<String, dynamic> tripUpdates,
    double? totalKm,
    String? vehicleId,
  }) async {
    final tripRef = _firestore.collection('viajes').doc(tripId);
    DocumentReference<Map<String, dynamic>>? vehicleRef;
    Map<String, dynamic>? existingTripData;

    if (totalKm != null && totalKm > 0) {
      final tripSnap = await tripRef.get();
      existingTripData = tripSnap.data();

      String? targetVehicleKey = vehicleId;
      String empresaId = currentEmpresaId;
      if (existingTripData != null) {
        targetVehicleKey ??= existingTripData['vehicleId'] as String?;
        if (empresaId.isEmpty) {
          empresaId = existingTripData['idEmpresa'] as String? ?? '';
        }
      }

      vehicleRef = await _resolveVehicleRef(targetVehicleKey, empresaId);
    }

    final finalTripUpdates = Map<String, dynamic>.from(tripUpdates);
    if (existingTripData != null && totalKm != null && totalKm > 0) {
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
        final kmTramoB = (totalKm - kmTramoA) > 0 ? (totalKm - kmTramoA) : 0.0;
        final comisionTotal = (existingTripData['comisionMontoCalculado'] as num?)?.toDouble() ?? 0.0;

        bool hasOpenB = false;
        final updatedRelays = rawRelays.map((leg) {
          final copy = Map<String, dynamic>.from(leg);
          if (copy['estadoTramo'] == 'en_curso_relevo') {
            hasOpenB = true;
            copy['kmRecorridos'] = kmTramoB;
            copy['estadoTramo'] = 'cerrado_destino';
            copy['fechaCierre'] = DateTime.now().toIso8601String();
          }
          final kmLeg = (copy['kmRecorridos'] as num?)?.toDouble() ?? 0.0;
          final prop = totalKm > 0 ? (kmLeg / totalKm) : 0.0;
          copy['proporcionKm'] = double.parse(prop.toStringAsFixed(4));
          copy['comisionProporcional'] = double.parse((comisionTotal * prop).toStringAsFixed(0));
          return copy;
        }).toList();

        if (!hasOpenB) {
          final propB = totalKm > 0 ? (kmTramoB / totalKm) : 0.0;
          updatedRelays.add({
            'conductorId': existingTripData['idChofer'] ?? '',
            'patenteTracto': existingTripData['vehicleId'] ?? '',
            'kmRecorridos': kmTramoB,
            'estadoTramo': 'cerrado_destino',
            'proporcionKm': double.parse(propB.toStringAsFixed(4)),
            'comisionProporcional': double.parse((comisionTotal * propB).toStringAsFixed(0)),
            'fechaCierre': DateTime.now().toIso8601String(),
          });
        }
        finalTripUpdates['tramosRelevo'] = updatedRelays;
      }
    }

    final batch = _firestore.batch();
    batch.update(tripRef, finalTripUpdates);
    if (vehicleRef != null && totalKm != null && totalKm > 0) {
      batch.update(vehicleRef, {
        'currentOdometer': FieldValue.increment(totalKm),
      });
    }
    await batch.commit();

    try {
      final tripSnap = await tripRef.get();
      final data = tripSnap.data();
      if (data != null) {
        final empId = data['idEmpresa']?.toString() ?? currentEmpresaId;
        final startDt = TmsBackbone.parseDate(data['startDate']);
        await _queueHistoricalRecalcIfNeeded(empId, startDt);
      }
    } catch (_) {}
  }

  // Finaliza un viaje en ruta y actualiza atómicamente el odómetro del vehículo (Spark Plan)
  Future<void> endTrip(String tripId, {double? totalKm, String? vehicleId}) async {
    await _commitTripClosure(
      tripId: tripId,
      tripUpdates: {
        'status': 'Finalizado',
        'endDate': DateTime.now().toIso8601String(),
        ...(totalKm != null ? {'totalKm': totalKm} : {}),
      },
      totalKm: totalKm,
      vehicleId: vehicleId,
    );
  }

  // Finaliza un viaje con guía/contenedor y actualiza atómicamente el odómetro del vehículo (Spark Plan)
  Future<void> endTripWithGuide(
    String tripId,
    String? guideNumber, {
    double? totalKm,
    String? containerNumber,
    String? vehicleId,
  }) async {
    final sanitizedGuide = guideNumber != null ? SecurityUtils.sanitizeText(guideNumber) : null;
    final sanitizedContainer = containerNumber != null ? SecurityUtils.sanitizeText(containerNumber) : null;

    await _commitTripClosure(
      tripId: tripId,
      tripUpdates: {
        'status': 'Finalizado',
        'endDate': DateTime.now().toIso8601String(),
        ...(sanitizedGuide != null && sanitizedGuide.isNotEmpty ? {'guideNumber': sanitizedGuide} : {}),
        ...(sanitizedContainer != null && sanitizedContainer.isNotEmpty ? {'containerNumber': sanitizedContainer} : {}),
        ...(totalKm != null ? {'totalKm': totalKm} : {}),
      },
      totalKm: totalKm,
      vehicleId: vehicleId,
    );

    await _logAction(
      accion: 'CIERRE_VIAJE',
      coleccion: 'viajes',
      documentoId: tripId,
      detalles: {
        'guideNumber': sanitizedGuide,
        'totalKm': totalKm,
      },
    );
  }

  // Permite al conductor o administrador actualizar guía y kilómetros estimados de un viaje
  Future<void> updateTripDetails(String tripId, {double? totalKm, String? guideNumber}) async {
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

    await _firestore.collection('viajes').doc(tripId).update(updates);

    try {
      final snap = await _firestore.collection('viajes').doc(tripId).get();
      final data = snap.data();
      if (data != null) {
        final empId = data['idEmpresa']?.toString() ?? currentEmpresaId;
        final startDt = TmsBackbone.parseDate(data['startDate']);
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

  /// Edición en vivo completa de un servicio despachado o activo desde Despacho Central.
  /// Marca `requiereConfirmacionCambio: true` siempre que el servicio esté asignado a un conductor.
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
    String? containerNumber,
    String? guideNumber,
    String? comisionTipoAplicado,
    double? comisionPorcentajeAplicado,
    double? comisionMontoCalculado,
    bool marcarConfirmacionCambio = true,
  }) async {
    final updates = <String, dynamic>{};
    if (tipoOperacion != null && tipoOperacion.trim().isNotEmpty) {
      updates['tipoOperacion'] = tipoOperacion.trim();
      updates['cargoType'] = tipoOperacion.trim() == 'carga_general' ? 'suelta' : 'completo';
    }
    if (fechaProgramada != null) {
      updates['fechaProgramada'] = fechaProgramada.toIso8601String();
      updates['startDate'] = fechaProgramada.toIso8601String();
    }
    if (origin != null && origin.trim().isNotEmpty) {
      updates['origin'] = SecurityUtils.sanitizeText(origin.trim());
    }
    if (client != null && client.trim().isNotEmpty) {
      updates['client'] = SecurityUtils.sanitizeText(client.trim());
    }
    if (destination != null && destination.trim().isNotEmpty) {
      final cleanDest = SecurityUtils.sanitizeText(destination.trim());
      updates['destination'] = cleanDest;
      updates['puntoDescarga'] = cleanDest;
    }
    if (paradasIntermedias != null) {
      updates['paradasIntermedias'] = paradasIntermedias
          .map((s) => SecurityUtils.sanitizeText(s.trim()))
          .where((s) => s.isNotEmpty)
          .toList();
    }

    // Sincronizar la lista persistida `tramos` cuando cambia la ruta/destino desde Web
    final routeFieldsChanged = updates.containsKey('origin') ||
        updates.containsKey('client') ||
        updates.containsKey('destination') ||
        updates.containsKey('puntoDescarga') ||
        updates.containsKey('paradasIntermedias');
    if (routeFieldsChanged) {
      final docSnap = await _firestore.collection('viajes').doc(tripId).get();
      if (docSnap.exists && docSnap.data() != null) {
        final existingTrip = TripModel.fromMap(docSnap.data()!, docSnap.id);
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
      updates['idChofer'] = idChofer.trim();
    }
    if (driverName != null && driverName.trim().isNotEmpty) {
      updates['driverName'] = SecurityUtils.sanitizeText(driverName.trim());
    }
    if (vehicleId != null && vehicleId.trim().isNotEmpty) {
      updates['vehicleId'] = vehicleId.trim().toUpperCase();
    }
    if (patenteRemolque != null) {
      updates['patenteRemolque'] =
          patenteRemolque.trim().isEmpty ? null : patenteRemolque.trim().toUpperCase();
    }
    if (tarifaFlete != null) {
      updates['tarifaFlete'] = tarifaFlete;
      updates['value'] = tarifaFlete;
    }
    if (pesoCargaTon != null) {
      updates['pesoCargaTon'] = pesoCargaTon > 0 ? pesoCargaTon : null;
    }
    if (containerNumber != null) {
      final cleanCont = SecurityUtils.sanitizeText(containerNumber.trim()).toUpperCase();
      updates['containerNumber'] = cleanCont.isEmpty ? null : cleanCont;
    }
    if (guideNumber != null) {
      final cleanGuide = SecurityUtils.sanitizeText(guideNumber.trim());
      updates['guideNumber'] = cleanGuide.isEmpty ? null : cleanGuide;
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

    final hasAssignedDriver = (idChofer ?? '').trim().isNotEmpty;
    if (marcarConfirmacionCambio && (idChofer == null || hasAssignedDriver)) {
      updates['requiereConfirmacionCambio'] = true;
      updates['cambioConfirmadoAt'] = null;
    }
    if (updates.isEmpty) return;

    await _firestore.collection('viajes').doc(tripId).update(updates);
    await _logAction(
      accion: 'EDICION_DESPACHO_VIVO',
      coleccion: 'viajes',
      documentoId: tripId,
      detalles: updates,
    );
  }

  /// Anula un servicio programado o activo desde Despacho Central,
  /// retirándolo automáticamente de la cola `Programado` del conductor en cabina.
  Future<void> anularDespacho(String tripId, {String? motivo}) async {
    final updates = <String, dynamic>{
      'status': 'Cancelado',
      'hitoActual': 'Cancelado',
      'requiereConfirmacionCambio': false,
      'canceladoAt': FieldValue.serverTimestamp(),
      if (motivo != null && motivo.trim().isNotEmpty)
        'motivoCancelacion': SecurityUtils.sanitizeText(motivo.trim()),
    };
    await _firestore.collection('viajes').doc(tripId).update(updates);

    await _logAction(
      accion: 'ANULACION_DESPACHO',
      coleccion: 'viajes',
      documentoId: tripId,
      detalles: {
        if (motivo != null && motivo.trim().isNotEmpty) 'motivo': motivo.trim(),
      },
    );
  }

  /// Registra un relevo en ruta (Conductor A -> Conductor B) preservando hitos y geocercas.
  Future<void> registrarRelevoViaje({
    required String tripId,
    required String conductorAId,
    required String conductorANombre,
    required String patenteTractoA,
    required double kmTramoA,
    required String conductorBId,
    required String conductorBNombre,
    required String patenteTractoB,
  }) async {
    final tripRef = _firestore.collection('viajes').doc(tripId);
    final snap = await tripRef.get();
    final data = snap.data() ?? {};

    final existingRelays = ((data['tramosRelevo'] as List?) ?? const [])
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .where((m) => m['estadoTramo'] != 'en_curso_relevo')
        .toList();

    final nowIso = DateTime.now().toIso8601String();
    existingRelays.add({
      'conductorId': conductorAId,
      'conductorNombre': conductorANombre,
      'patenteTracto': patenteTractoA.trim().toUpperCase(),
      'kmRecorridos': kmTramoA,
      'estadoTramo': 'cerrado_relevo',
      'fechaRelevo': nowIso,
    });
    existingRelays.add({
      'conductorId': conductorBId,
      'conductorNombre': conductorBNombre,
      'patenteTracto': patenteTractoB.trim().toUpperCase(),
      'kmRecorridos': 0.0,
      'estadoTramo': 'en_curso_relevo',
      'fechaRelevo': nowIso,
    });

    await tripRef.update({
      'idChofer': conductorBId,
      'vehicleId': patenteTractoB.trim().toUpperCase(),
      'tramosRelevo': existingRelays,
      'requiereConfirmacionCambio': true,
      'cambioConfirmadoAt': null,
    });

    await _logAction(
      accion: 'RELEVO_EN_RUTA',
      coleccion: 'viajes',
      documentoId: tripId,
      detalles: {
        'conductorAId': conductorAId,
        'kmTramoA': kmTramoA,
        'conductorBId': conductorBId,
        'patenteTractoB': patenteTractoB,
      },
    );
  }

  // Registra un cambio de hito operativo en el viaje (ej: "En Antepuerto", "En Cliente", etc.)
  // y contabiliza los KM reales del Tramo 1 al avanzar a "En Ruta a Destino".
  Future<void> registrarHito(
    String tripId,
    String nombreHito, {
    String? geocerca,
    double? currentOdometerKm,
    double? currentLat,
    double? currentLng,
  }) async {
    final nuevoHito = <String, dynamic>{
      'nombre': nombreHito,
      'timestamp': DateTime.now().toIso8601String(),
    };
    if (geocerca != null) {
      nuevoHito['geocerca'] = geocerca;
    }

    final updates = <String, dynamic>{
      'hitoActual': nombreHito,
      'hitos': FieldValue.arrayUnion([nuevoHito]),
    };

    if (nombreHito.toLowerCase().contains('ruta a destino')) {
      try {
        final docSnap = await _firestore.collection('viajes').doc(tripId).get();
        final data = docSnap.data();
        if (data != null) {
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
      } catch (_) {}

      if (currentOdometerKm != null && currentOdometerKm > 0) {
        updates['odometroInicioTramo'] = currentOdometerKm;
      }
      if (currentLat != null && currentLng != null && currentLat != 0 && currentLng != 0) {
        updates['latInicioTramo'] = currentLat;
        updates['lngInicioTramo'] = currentLng;
      }
    }

    await _firestore.collection('viajes').doc(tripId).update(updates);
  }

  /// Confirma en Firestore que el conductor recibió las modificaciones realizadas desde Despacho Central.
  Future<void> confirmarCambioDespacho(String tripId) async {
    await _firestore.collection('viajes').doc(tripId).update({
      'requiereConfirmacionCambio': false,
      'cambioConfirmadoAt': FieldValue.serverTimestamp(),
    });
  }

  /// Guarda el contenedor ISO 6346 y la guía de despacho capturados en cabina para flujos de exportación.
  Future<void> actualizarContenedorYGuiaExportacion({
    required String tripId,
    required String containerNumber,
    required String guideNumber,
  }) async {
    final cleanContainer = SecurityUtils.sanitizeText(containerNumber).toUpperCase();
    final cleanGuide = SecurityUtils.sanitizeText(guideNumber);
    await _firestore.collection('viajes').doc(tripId).update({
      'containerNumber': cleanContainer,
      'guideNumber': cleanGuide,
    });
  }

  /// Consulta segura (sin índices compuestos nuevos) de patentes ocupadas actualmente
  /// por otros conductores en jornadas activas o viajes en curso dentro de la misma empresa.
  Future<Map<String, String>> getOccupiedTractorPlates({
    required String excludeDriverId,
  }) async {
    if (currentEmpresaId.isEmpty) return const {};
    final occupied = <String, String>{};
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
        _firestore
            .collection('usuarios')
            .where('idEmpresa', isEqualTo: currentEmpresaId)
            .limit(100)
            .get(),
      ]);

      final driverNames = <String, String>{};
      for (final doc in results[2].docs) {
        final nombre = (doc.data()['nombre'] ?? '').toString().trim();
        if (nombre.isNotEmpty) driverNames[doc.id] = nombre;
      }

      for (final doc in results[0].docs) {
        final d = doc.data();
        final choferId = (d['idChofer'] ?? '').toString();
        final plate = (d['patenteCamion'] ?? '').toString().trim().toUpperCase();
        if (plate.isNotEmpty && choferId != excludeDriverId) {
          occupied[plate] = driverNames[choferId] ?? 'otro conductor';
        }
      }

      for (final doc in results[1].docs) {
        final d = doc.data();
        final choferId = (d['idChofer'] ?? '').toString();
        final plate = (d['vehicleId'] ?? '').toString().trim().toUpperCase();
        if (plate.isNotEmpty && choferId != excludeDriverId && !occupied.containsKey(plate)) {
          occupied[plate] = driverNames[choferId] ?? 'otro conductor';
        }
      }
    } catch (_) {}
    return occupied;
  }

  // ================= VEHÍCULOS =================

  /// Escucha en tiempo real la lista de camiones registrados para esta empresa.
  Stream<List<VehicleModel>> watchVehicles() {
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

  /// Registra un nuevo camión en la empresa.
  Future<void> addVehicle(VehicleModel vehicle) async {
    await _firestore.collection('vehiculos').doc(vehicle.id).set(vehicle.toMap());
  }

  /// Elimina un camión de la empresa.
  Future<void> deleteVehicle(String vehicleId) async {
    await _firestore.collection('vehiculos').doc(vehicleId).delete();
  }

  // ================= VIÁTICOS =================

  /// Guarda una rendición de viáticos en Firestore con estado 'pendiente'.
  Future<void> saveViatico(ViaticoModel viatico) async {
    await _firestore.collection('viaticos').doc(viatico.id).set(viatico.toMap());
  }

  /// Elimina una rendición de viáticos pendiente de Firestore.
  Future<void> deleteViatico(String viaticoId) async {
    await _firestore.collection('viaticos').doc(viaticoId).delete();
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

  // ================= INCIDENCIAS =================

  Future<void> reportIncidencia(IncidenciaModel incidencia) async {
    final sanitized = incidencia.copyWith(
      descripcion: SecurityUtils.sanitizeText(incidencia.descripcion),
    );
    await _firestore.collection('incidencias').doc(sanitized.id).set(sanitized.toMap());

    await _logAction(
      accion: 'REPORTE_INCIDENCIA',
      coleccion: 'incidencias',
      documentoId: sanitized.id,
      detalles: {'tipo': sanitized.tipo},
    );
  }

  // ================= ASIGNACIONES INTELIGENTES =================
  
  /// Escucha solicitudes asignadas a este chofer específico dentro de su empresa
  Stream<List<ServiceRequest>> watchAssignedRequests() {
    if (currentEmpresaId.isEmpty || currentChoferId.isEmpty) {
      return Stream.value([]);
    }
    return _firestore
        .collection('service_requests')
        .where('idEmpresa', isEqualTo: currentEmpresaId)
        .where('assignedTo', isEqualTo: currentChoferId)
        .where('status', isEqualTo: 'assigned')
        .snapshots()
        .map((snap) => snap.docs.map((doc) => ServiceRequest.fromFirestore(doc)).toList());
  }

  Future<void> updateServiceRequestStatus(String requestId, String status) async {
    await _firestore.collection('service_requests').doc(requestId).update({'status': status});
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

      await _firestore.collection('auditoria').doc(log.id).set(log.toMap());
    } catch (e) {
      // Fallo silencioso de auditoría para no bloquear la operación principal
      debugPrint('Error al guardar log de auditoría: $e');
    }
  }
}
