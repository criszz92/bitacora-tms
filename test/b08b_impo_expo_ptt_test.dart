import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bitacora/core/utils/route_live_monitor.dart';
import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/domain/models/infraestructura_vial_model.dart';
import 'package:bitacora/features/admin/domain/services/cierre_mensual_service.dart';
import 'package:bitacora/features/admin/presentation/providers/dispatch_draft_provider.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/chat/data/repositories/fleet_chat_repository.dart';
import 'package:bitacora/features/chat/domain/models/fleet_message_model.dart';
import 'package:bitacora/features/chat/domain/services/audio_voice_service.dart';
import 'package:bitacora/features/trips/data/repositories/trip_repository.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/services/route_mission_service.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TrackingCierreMensualService extends CierreMensualService {
  final List<({String idEmpresa, DateTime recordDate})> queuedCalls = [];

  _TrackingCierreMensualService({required super.firestore});

  @override
  Future<void> queueRecalculation(
    String idEmpresa,
    DateTime recordDate, {
    void Function(bool success, String? error)? onFinished,
  }) async {
    queuedCalls.add((idEmpresa: idEmpresa, recordDate: recordDate));
    onFinished?.call(true, null);
  }
}

void main() {
  // ───────────────────────────────────────────────────────────────────────────
  // 1. ARQ-011 — Unificación Impo / Expo / Carga General + createDispatchTrip + Draft
  // ───────────────────────────────────────────────────────────────────────────
  group('B08B-1 — ARQ-011: buildMissionLegs, createDispatchTrip y DispatchDraftNotifier', () {
    test('buildMissionLegs genera tramos exactos para exportacion, importacion y carga_general', () {
      // Exportación: Tramo 1 posicionamiento_vacio -> Tramo Final cargado
      final expoLegs = RouteMissionService.buildMissionLegs(
        origin: 'BASE CORONEL',
        client: 'FORSAC CHILLAN',
        puntoDescarga: 'PUERTO SAN VICENTE',
        tipoOperacion: TripModel.opExportacion,
      );
      expect(expoLegs.length, equals(2));
      expect(expoLegs.first['tipo'], equals('posicionamiento_vacio'));
      expect(expoLegs.first['origen'], equals('BASE CORONEL'));
      expect(expoLegs.first['destino'], equals('FORSAC CHILLAN'));
      expect(expoLegs.last['tipo'], equals('cargado'));
      expect(expoLegs.last['origen'], equals('FORSAC CHILLAN'));
      expect(expoLegs.last['destino'], equals('PUERTO SAN VICENTE'));

      // Default retrocompatible cuando tipoOperacion == null
      final legacyLegs = RouteMissionService.buildMissionLegs(
        origin: 'BASE',
        client: 'PLANTA A',
        puntoDescarga: 'PUERTO CORONEL',
      );
      expect(legacyLegs.first['tipo'], equals('posicionamiento_vacio'));
      expect(legacyLegs.last['tipo'], equals('cargado'));

      // Importación: Tramo 1 cargado -> Tramo Final devolucion_vacio
      final impoLegs = RouteMissionService.buildMissionLegs(
        origin: 'PUERTO CORONEL',
        client: 'PLANTA CLIENTE',
        puntoDescarga: 'DEPOSITO MEDLOG',
        tipoOperacion: TripModel.opImportacion,
      );
      expect(impoLegs.length, equals(2));
      expect(impoLegs.first['tipo'], equals('cargado'));
      expect(impoLegs.first['origen'], equals('PUERTO CORONEL'));
      expect(impoLegs.first['destino'], equals('PLANTA CLIENTE'));
      expect(impoLegs.last['tipo'], equals('devolucion_vacio'));
      expect(impoLegs.last['origen'], equals('PLANTA CLIENTE'));
      expect(impoLegs.last['destino'], equals('DEPOSITO MEDLOG'));

      // Importación sin punto de devolución distinto -> no fabrica tramo devolucion_vacio
      final impoNoReturn = RouteMissionService.buildMissionLegs(
        origin: 'PUERTO CORONEL',
        client: 'PLANTA CLIENTE',
        puntoDescarga: '',
        tipoOperacion: TripModel.opImportacion,
      );
      expect(impoNoReturn.length, equals(1));
      expect(impoNoReturn.first['tipo'], equals('cargado'));

      // Carga General: sin posicionamiento_vacio ni devolucion_vacio
      final cgLegs = RouteMissionService.buildMissionLegs(
        origin: 'BODEGA CONCEPCION',
        client: 'CLIENTE SUR',
        puntoDescarga: 'BODEGA TEMUCO',
        tipoOperacion: TripModel.opCargaGeneral,
      );
      expect(cgLegs, isNotEmpty);
      expect(
        cgLegs.any((l) => l['tipo'] == 'posicionamiento_vacio' || l['tipo'] == 'devolucion_vacio'),
        isFalse,
      );
      expect(cgLegs.every((l) => l['tipo'] == 'cargado'), isTrue);

      // Carga General punto a punto (destino == cliente) -> 1 tramo directo cargado
      final cgDirect = RouteMissionService.buildMissionLegs(
        origin: 'BODEGA CONCEPCION',
        client: 'BODEGA TEMUCO',
        puntoDescarga: 'BODEGA TEMUCO',
        tipoOperacion: TripModel.opCargaGeneral,
      );
      expect(cgDirect.length, equals(1));
      expect(cgDirect.first['tipo'], equals('cargado'));
      expect(cgDirect.first['destino'], equals('BODEGA TEMUCO'));
    });

    test('AdminRepository.createDispatchTrip limpia contenedor oculto en carga_general, sincroniza tarifa, audita y dispara queueRecalculation', () async {
      final db = FakeFirebaseFirestore();
      final cierreTracker = _TrackingCierreMensualService(firestore: db);
      final adminRepo = AdminRepository(db: db, cierreService: cierreTracker);

      await db.collection('usuarios').doc('drv-1').set({
        'idEmpresa': 'emp-b08b',
        'nombre': 'Juan Chofer',
        'rol': 'CHOFER',
        'activo': true,
        'estadoLaboral': 'activo',
      });
      await db.collection('vehiculos').doc('emp-b08b_ABCD12').set({
        'idEmpresa': 'emp-b08b',
        'patente': 'ABCD12',
        'tipoUnidad': 'tractocamion',
        'estadoOperativo': 'disponible',
      });

      final retroDate = DateTime(2026, 10, 15, 9, 30);
      final tripInput = TripModel(
        id: 'trip-cg-1',
        idEmpresa: 'emp-b08b',
        idChofer: 'drv-1',
        idJornada: '',
        origin: 'BODEGA NORTE',
        destination: 'PLANTA SUR',
        puntoDescarga: 'PLANTA SUR',
        status: 'Programado',
        startDate: retroDate,
        cargoType: 'completo', // debe normalizarse a 'suelta'
        // Contenedor inválido oculto arrastrado de otra operación -> debe ser ignorado y limpiado
        containerNumber: 'INVALIDO999',
        tipoContenedor: "40' Reefer",
        incluyeGenset: true,
        pesoCargaTon: 18.0,
        pesoTipo: 'vgm',
        guideNumber: 'GD-5501',
        osNumber: 'OS-7788',
        client: 'PLANTA SUR',
        mandante: 'MANDANTE DEMO',
        value: 0, // desincronizado -> debe igualarse a tarifaFlete
        tarifaFlete: 295000,
        billingType: TripModel.billingTypeOs,
        vehicleId: 'abcd12',
        comments: '',
        origenRegistro: 'web_despacho',
        tipoOperacion: TripModel.opCargaGeneral,
      );

      final saved = await adminRepo.createDispatchTrip(
        trip: tripInput,
        adminUid: 'admin-1',
        adminNombre: 'Admin Test',
        driverName: 'Juan Chofer',
      );

      expect(saved.containerNumber, isNull);
      expect(saved.tipoContenedor, isNull);
      expect(saved.incluyeGenset, isNull);
      expect(saved.cargoType, equals('suelta'));
      expect(saved.pesoTipo, equals('neto'));
      expect(saved.value, equals(295000));
      expect(saved.tarifaFlete, equals(295000));
      expect(saved.tramos, isNotNull);
      expect(saved.tramos!.every((l) => l['tipo'] == 'cargado'), isTrue);

      final docSnap = await db.collection('viajes').doc('trip-cg-1').get();
      expect(docSnap.exists, isTrue);
      final data = docSnap.data()!;
      expect(data['containerNumber'], isNull);
      expect(data['tipoContenedor'], isNull);
      expect(data['incluyeGenset'], isNull);
      expect(data['value'], equals(295000));
      expect(data['tarifaFlete'], equals(295000));
      expect(data['startDate'], equals(TripModel.serializeStartDate(retroDate)));
      expect(data['osNumber'], equals('OS-7788'));

      // Auditoría registrada
      final audits = await db.collection('auditoria').get();
      expect(audits.docs.length, equals(1));
      expect(audits.docs.first.data()['accion'], equals('CREACION_DESPACHO_CENTRAL'));
      expect(audits.docs.first.data()['documentoId'], equals('trip-cg-1'));
      expect(audits.docs.first.data()['fecha'], isA<Timestamp>());

      // Recálculo retroactivo encolado
      expect(cierreTracker.queuedCalls.length, equals(1));
      expect(cierreTracker.queuedCalls.first.idEmpresa, equals('emp-b08b'));
      expect(cierreTracker.queuedCalls.first.recordDate, equals(retroDate));
    });

    test('AdminRepository.createDispatchTrip rechaza idEmpresa vacío y contenedor ISO inválido en importacion', () async {
      final db = FakeFirebaseFirestore();
      final adminRepo = AdminRepository(db: db);

      final noCompanyTrip = TripModel(
        id: 't-no-emp',
        idEmpresa: '',
        idChofer: 'drv-1',
        idJornada: '',
        origin: 'A',
        destination: 'B',
        status: 'Programado',
        startDate: DateTime(2026, 12, 10),
        cargoType: 'suelta',
        guideNumber: 'G-1',
        client: 'C',
        mandante: 'M',
        value: 100000,
        billingType: 'OS',
        comments: '',
        tipoOperacion: TripModel.opCargaGeneral,
      );
      await expectLater(
        () => adminRepo.createDispatchTrip(trip: noCompanyTrip, adminUid: 'adm-1'),
        throwsArgumentError,
      );

      final badImpoTrip = TripModel(
        id: 't-bad-impo',
        idEmpresa: 'emp-1',
        idChofer: 'drv-1',
        idJornada: '',
        origin: 'PUERTO CORONEL',
        destination: 'DEPOSITO',
        status: 'Programado',
        startDate: DateTime(2026, 12, 10),
        cargoType: 'completo',
        containerNumber: 'BAD1234',
        guideNumber: 'G-1',
        client: 'PLANTA',
        mandante: 'M',
        value: 150000,
        billingType: 'OS',
        comments: '',
        tipoOperacion: TripModel.opImportacion,
      );
      await expectLater(
        () => adminRepo.createDispatchTrip(trip: badImpoTrip, adminUid: 'adm-1'),
        throwsArgumentError,
      );
    });

    test('DispatchDraftNotifier persiste y restaura osNumber, billingType, pesoTipo, tipoContenedor, incluyeGenset, documentosPendientes y tipoOperacion', () async {
      SharedPreferences.setMockInitialValues({});
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(dispatchDraftProvider.notifier);
      const draft = DispatchDraftState(
        tipoOperacion: TripModel.opExportacion,
        origin: 'BASE CORONEL',
        client: 'FORSAC',
        destination: 'PUERTO SVTI',
        osNumber: 'OS-2026-991',
        billingType: TripModel.billingTypeOt,
        pesoTipo: 'vgm',
        tipoContenedor: "40' Reefer",
        incluyeGenset: true,
        documentosPendientes: true,
        tarifaFlete: '320000',
      );

      notifier.updateDraft(draft, idEmpresa: 'emp-draft', uid: 'admin-draft');
      notifier.flushPendingSave();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final freshContainer = ProviderContainer();
      addTearDown(freshContainer.dispose);
      final restored = await freshContainer
          .read(dispatchDraftProvider.notifier)
          .ensureHydrated(idEmpresa: 'emp-draft', uid: 'admin-draft');

      expect(restored.hasUserData, isTrue);
      expect(restored.tipoOperacion, equals(TripModel.opExportacion));
      expect(restored.osNumber, equals('OS-2026-991'));
      expect(restored.billingType, equals(TripModel.billingTypeOt));
      expect(restored.pesoTipo, equals('vgm'));
      expect(restored.tipoContenedor, equals("40' Reefer"));
      expect(restored.incluyeGenset, isTrue);
      expect(restored.documentosPendientes, isTrue);

      // Verificar que hasUserData detecta cada uno de los campos nuevos aisladamente
      expect(const DispatchDraftState(osNumber: 'OS-1').hasUserData, isTrue);
      expect(const DispatchDraftState(billingType: 'Directo').hasUserData, isTrue);
      expect(const DispatchDraftState(pesoTipo: 'vgm').hasUserData, isTrue);
      expect(const DispatchDraftState(tipoContenedor: "20' Dry").hasUserData, isTrue);
      expect(const DispatchDraftState(incluyeGenset: true).hasUserData, isTrue);
      expect(const DispatchDraftState(documentosPendientes: true).hasUserData, isTrue);
    });
  });

  // ───────────────────────────────────────────────────────────────────────────
  // 2. ARQ-012 — Confirmación de Edición en Vivo (ultimoCambioResumen)
  // ───────────────────────────────────────────────────────────────────────────
  group('B08B-2 — ARQ-012: editarDespachoEnVivo, ultimoCambioResumen y confirmarCambioDespacho', () {
    test('editarDespachoEnVivo escribe ultimoCambioResumen y requiereConfirmacionCambio=true; confirmarCambioDespacho limpia la bandera y desbloquea inicio', () async {
      final db = FakeFirebaseFirestore();
      final driver = UserModel(
        uid: 'drv-live',
        idEmpresa: 'emp-live',
        email: 'drv@emp.cl',
        nombre: 'Pedro Ruta',
        rol: 'CHOFER',
      );
      await db.collection('usuarios').doc(driver.uid).set(driver.toMap());
      await db.collection('vehiculos').doc('emp-live_TRAC01').set({
        'idEmpresa': 'emp-live',
        'patente': 'TRAC01',
        'tipoUnidad': 'tractocamion',
        'estadoOperativo': 'disponible',
      });

      final tripRepo = TripRepository(firestore: db, currentUser: driver);
      final initialTrip = TripModel(
        id: 'trip-live-1',
        idEmpresa: 'emp-live',
        idChofer: driver.uid,
        idJornada: '',
        origin: 'PUERTO CORONEL',
        client: 'PLANTA A',
        destination: 'DEPOSITO A',
        puntoDescarga: 'DEPOSITO A',
        status: 'Programado',
        startDate: DateTime(2026, 12, 16, 10, 0),
        cargoType: 'completo',
        containerNumber: 'MSMU3836691',
        guideNumber: '1001',
        osNumber: 'OS-100',
        mandante: 'PLANTA A',
        value: 200000,
        tarifaFlete: 200000,
        billingType: 'OS',
        vehicleId: 'TRAC01',
        comments: '',
        tipoOperacion: TripModel.opImportacion,
      );
      await db.collection('viajes').doc(initialTrip.id).set(initialTrip.toMap());

      // Admin edita destino, guía y OS en vivo
      await tripRepo.editarDespachoEnVivo(
        tripId: initialTrip.id,
        destination: 'DEPOSITO B',
        guideNumber: '12345',
        osNumber: 'OS-999',
        patenteRemolque: 'RAMP88',
      );

      final afterEditSnap = await db.collection('viajes').doc(initialTrip.id).get();
      final afterEdit = TripModel.fromMap(afterEditSnap.data()!, afterEditSnap.id);

      expect(afterEdit.requiereConfirmacionCambio, isTrue);
      expect(afterEdit.cambioConfirmadoAt, isNull);
      expect(afterEdit.ultimoCambioResumen, isNotNull);
      expect(afterEdit.ultimoCambioResumen, contains('Destino actualizado: DEPOSITO A → DEPOSITO B'));
      expect(afterEdit.ultimoCambioResumen, contains('Guía: 12345'));
      expect(afterEdit.ultimoCambioResumen, contains('OS: OS-999'));
      expect(afterEdit.ultimoCambioResumen, contains('Rampla: Sin asignar → RAMP88'));
      // Los tramos de importación se reconstruyen manteniendo tipo `devolucion_vacio`
      expect(afterEdit.tramos, isNotNull);
      expect(afterEdit.tramos!.first['tipo'], equals('cargado'));
      expect(afterEdit.tramos!.last['tipo'], equals('devolucion_vacio'));
      expect(afterEdit.tramos!.last['destino'], equals('DEPOSITO B'));

      // Intentar iniciar servicio 'Programado' sin confirmar cambio -> bloqueado
      await expectLater(
        () => tripRepo.iniciarViajeProgramado(
          tripId: initialTrip.id,
          idJornada: 'JOR-1',
          vehicleId: 'TRAC01',
        ),
        throwsStateError,
      );

      // Conductor confirma recepción del cambio
      await tripRepo.confirmarCambioDespacho(initialTrip.id);
      final afterConfirmSnap = await db.collection('viajes').doc(initialTrip.id).get();
      final afterConfirm = TripModel.fromMap(afterConfirmSnap.data()!, afterConfirmSnap.id);
      expect(afterConfirm.requiereConfirmacionCambio, isFalse);
      expect(afterConfirm.cambioConfirmadoAt, isNotNull);

      // Ahora sí puede iniciar el viaje programado
      await tripRepo.iniciarViajeProgramado(
        tripId: initialTrip.id,
        idJornada: 'JOR-1',
        vehicleId: 'TRAC01',
      );
      final startedSnap = await db.collection('viajes').doc(initialTrip.id).get();
      expect(startedSnap.data()!['status'], equals('En Ruta'));
    });

    test('editarDespachoEnVivo limpia requiereConfirmacionCambio al desasignar conductor', () async {
      final db = FakeFirebaseFirestore();
      final driver = UserModel(
        uid: 'drv-unassign',
        idEmpresa: 'emp-live',
        email: 'u@emp.cl',
        nombre: 'Chofer',
        rol: 'CHOFER',
      );
      final tripRepo = TripRepository(firestore: db, currentUser: driver);
      await db.collection('viajes').doc('t-unassign').set({
        'idEmpresa': 'emp-live',
        'idChofer': driver.uid,
        'idJornada': '',
        'origin': 'A',
        'client': 'B',
        'destination': 'C',
        'status': 'Programado',
        'startDate': TripModel.serializeStartDate(DateTime(2026, 12, 16)),
        'value': 100000,
        'billingType': 'OS',
        'comments': '',
        'requiereConfirmacionCambio': true,
        'ultimoCambioResumen': 'Cambio anterior',
      });

      await tripRepo.editarDespachoEnVivo(
        tripId: 't-unassign',
        idChofer: '',
      );

      final snap = await db.collection('viajes').doc('t-unassign').get();
      expect(snap.data()!['requiereConfirmacionCambio'], isFalse);
      expect(snap.data()!['ultimoCambioResumen'], isNull);
    });
  });

  // ───────────────────────────────────────────────────────────────────────────
  // 3. ARQ-013 / PRF-006 — RouteLiveMonitorEngine (bounding-box, fuentes separadas, dispose)
  // ───────────────────────────────────────────────────────────────────────────
  group('B08B-3 — ARQ-013 / PRF-006: RouteLiveMonitorEngine', () {
    PuntoInfraestructuraModel makePoint({
      required String id,
      required String nombre,
      required TipoPuntoInfraestructura tipo,
      required double lat,
      required double lng,
      String sentido = 'Ambos',
      double radioMetros = 150,
      double? tarifaPesado,
    }) {
      return PuntoInfraestructuraModel(
        id: id,
        nombre: nombre,
        tipo: tipo,
        lat: lat,
        lng: lng,
        sentido: sentido,
        radioMetros: radioMetros,
        ruta: 'Ruta 5 Sur',
        tarifaCamionPesado: tarifaPesado,
        activo: true,
        creadoPor: 'test',
        createdAt: DateTime(2026, 12, 1),
      );
    }

    test('aplica pre-filtro bounding-box descartando puntos lejanos antes de Haversine y detecta punto cercano', () {
      final notifications = <String>[];
      final engine = RouteLiveMonitorEngine(
        notifier: ({required id, required title, required body}) {
          notifications.add('$title | $body');
        },
      );

      // Camión cerca de Concepción (-36.82, -73.05)
      const truckPos = LatLng(-36.8200, -73.0500);
      final now = DateTime(2026, 12, 16, 10, 0, 0);

      final puntos = [
        // 3 puntos muy lejanos (Santiago, Temuco, Puerto Montt) -> descartados por bounding-box O(1)
        makePoint(id: 'far-scl', nombre: 'Romana Santiago', tipo: TipoPuntoInfraestructura.romana, lat: -33.45, lng: -70.66),
        makePoint(id: 'far-tco', nombre: 'Peaje Temuco', tipo: TipoPuntoInfraestructura.peaje, lat: -38.73, lng: -72.59),
        makePoint(id: 'far-pmc', nombre: 'Peaje Pto Montt', tipo: TipoPuntoInfraestructura.peaje, lat: -41.47, lng: -72.94),
        // 1 punto cercano (~1.1 km al sur -> dentro de 0.05° y dentro de umbral 2.5 km de romana)
        makePoint(id: 'near-romana', nombre: 'Romana Talcahuano', tipo: TipoPuntoInfraestructura.romana, lat: -36.8300, lng: -73.0500),
      ];

      final eval = engine.evaluatePosition(
        truckPos: truckPos,
        truckHeading: 180.0,
        now: now,
        puntos: puntos,
        source: RoutePositionSource.phone,
      );

      expect(eval.boundingBoxSkipped, equals(3));
      expect(eval.haversineEvaluated, equals(1));
      expect(eval.emitted, isTrue);
      expect(eval.newAlerts.length, equals(1));
      expect(eval.newAlerts.first.puntoId, equals('near-romana'));
      expect(notifications.length, equals(1));

      // Segundo tick sin cambios relevantes (ya notificada hace <20 min) -> NO emite estado redundante
      final eval2 = engine.evaluatePosition(
        truckPos: const LatLng(-36.8210, -73.0500),
        truckHeading: 180.0,
        now: now.add(const Duration(seconds: 10)),
        puntos: puntos,
        source: RoutePositionSource.phone,
      );
      expect(eval2.throttled, isFalse);
      expect(eval2.emitted, isFalse);
      expect(eval2.boundingBoxSkipped, equals(3));
      expect(eval2.haversineEvaluated, equals(1));

      engine.dispose();
    });

    test('separa previousPhonePos y previousSatPos y limpia suscripciones/estado en dispose()', () async {
      final engine = RouteLiveMonitorEngine(
        notifier: ({required id, required title, required body}) {},
      );
      final dummyCtrl = StreamController<int>();
      bool subCancelled = false;
      dummyCtrl.onCancel = () {
        subCancelled = true;
      };
      engine.attachSubscription(dummyCtrl.stream.listen((_) {}));

      const phonePos = LatLng(-36.80, -73.05);
      const satPos = LatLng(-36.95, -73.15);
      final now = DateTime(2026, 12, 16, 12, 0);

      engine.evaluatePosition(
        truckPos: phonePos,
        truckHeading: 90,
        now: now,
        puntos: const [],
        source: RoutePositionSource.phone,
      );
      engine.evaluatePosition(
        truckPos: satPos,
        truckHeading: 90,
        now: now,
        puntos: const [],
        source: RoutePositionSource.satellite,
      );

      expect(engine.previousPhonePos, equals(phonePos));
      expect(engine.previousSatPos, equals(satPos));

      await engine.dispose();
      expect(engine.isDisposed, isTrue);
      expect(subCancelled, isTrue);
      expect(engine.previousPhonePos, isNull);
      expect(engine.previousSatPos, isNull);

      // Ticks tardíos tras dispose son ignorados de forma segura
      final lateEval = engine.evaluatePosition(
        truckPos: phonePos,
        truckHeading: 0,
        now: now.add(const Duration(seconds: 15)),
        puntos: const [],
        source: RoutePositionSource.phone,
      );
      expect(lateEval.emitted, isFalse);
      await dummyCtrl.close();
    });
  });

  // ───────────────────────────────────────────────────────────────────────────
  // 4. PRF-004 / SEC-023 — AudioVoiceService + FleetChatRepository + UserModel
  // ───────────────────────────────────────────────────────────────────────────
  group('B08B-4 — PRF-004 / SEC-023: AudioVoiceService y FleetChatRepository Spark-Safe', () {
    test('AudioVoiceService bloquea http://, hosts fuera de allowlist y buckets ajenos (SEC-023)', () async {
      final service = AudioVoiceService();
      addTearDown(service.dispose);

      // URLs prohibidas
      const blockedUrls = [
        'http://firebasestorage.googleapis.com/v0/b/bitacora-tms.firebasestorage.app/o/ptt.m4a',
        'http://evil.example.com/audio.m4a',
        'https://evil.example.com/audio.m4a',
        'https://169.254.169.254/latest/meta-data',
        'https://firebasestorage.googleapis.com/v0/b/otro-proyecto.appspot.com/o/audio.m4a',
        'https://storage.googleapis.com/otro-bucket/audio.m4a',
        'https://user:pass@firebasestorage.googleapis.com/v0/b/bitacora-tms.firebasestorage.app/o/a.m4a',
        'file:///etc/passwd',
      ];
      for (final bad in blockedUrls) {
        expect(AudioVoiceService.isAllowedRemoteAudioUrl(bad), isFalse, reason: 'Debió rechazar: $bad');
        await expectLater(() => service.playAudio(bad), throwsArgumentError);
      }

      // URLs autorizadas (HTTPS + bucket del proyecto)
      const allowedUrls = [
        'https://firebasestorage.googleapis.com/v0/b/bitacora-tms.firebasestorage.app/o/empresas%2Femp1%2Fptt.m4a?alt=media',
        'https://firebasestorage.googleapis.com/v0/b/bitacora-tms.appspot.com/o/ptt.m4a?alt=media',
        'https://storage.googleapis.com/bitacora-tms.firebasestorage.app/empresas/emp1/ptt.m4a',
      ];
      for (final ok in allowedUrls) {
        expect(AudioVoiceService.isAllowedRemoteAudioUrl(ok), isTrue, reason: 'Debió permitir: $ok');
      }
    });

    test('AudioVoiceService valida <= 30 s, <= 100 KB Base64, borra temporales PTT/playback y se dispone en provider', () async {
      final tempDir = await Directory.systemTemp.createTemp('b08b_ptt_test_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final service = AudioVoiceService(tempDirProvider: () async => tempDir);
      addTearDown(service.dispose);

      // 1) Archivo válido (12 KB raw -> ~16 KB Base64 <= 100 KB, 12 s <= 30 s) -> retorna Base64 y borra temporal
      final okFile = File('${tempDir.path}/PTT_ok.m4a');
      await okFile.writeAsBytes(Uint8List.fromList(List<int>.filled(12 * 1024, 65)));
      expect(await okFile.exists(), isTrue);

      final encoded = await service.encodeAndValidateAudioFile(okFile, durationSec: 12);
      expect(encoded.length, lessThanOrEqualTo(AudioVoiceService.maxBase64Bytes));
      expect(await okFile.exists(), isFalse, reason: 'Debe borrar PTT_*.m4a tras codificar');

      // 2) Archivo > 100 KB en Base64 (80 KB raw -> ~109 KB Base64) -> rechaza y borra temporal
      final bigFile = File('${tempDir.path}/PTT_big.m4a');
      await bigFile.writeAsBytes(Uint8List.fromList(List<int>.filled(80 * 1024, 66)));
      await expectLater(
        () => service.encodeAndValidateAudioFile(bigFile, durationSec: 25),
        throwsArgumentError,
      );
      expect(await bigFile.exists(), isFalse, reason: 'Debe borrar PTT_*.m4a incluso si excede 100 KB');

      // 3) Duración > 30 s -> rechaza y borra temporal
      final longFile = File('${tempDir.path}/PTT_long.m4a');
      await longFile.writeAsBytes(Uint8List.fromList(List<int>.filled(2048, 67)));
      await expectLater(
        () => service.encodeAndValidateAudioFile(longFile, durationSec: 31),
        throwsArgumentError,
      );
      expect(await longFile.exists(), isFalse);

      // 4) clearTempAudioFiles borra huérfanos PTT_*.m4a y playback_*.m4a respetando otros archivos
      final orphanPtt = File('${tempDir.path}/PTT_orphan.m4a')..writeAsBytesSync([1, 2, 3]);
      final orphanPlay = File('${tempDir.path}/playback_orphan.m4a')..writeAsBytesSync([4, 5, 6]);
      final keepOther = File('${tempDir.path}/keep_me.txt')..writeAsStringSync('ok');

      await AudioVoiceService.clearTempAudioFiles(tempDirProvider: () async => tempDir);
      expect(await orphanPtt.exists(), isFalse);
      expect(await orphanPlay.exists(), isFalse);
      expect(await keepOther.exists(), isTrue);

      // 5) Provider registra ref.onDispose(service.dispose)
      final container = ProviderContainer();
      final providedService = container.read(audioVoiceServiceProvider);
      expect(providedService.isDisposed, isFalse);
      container.dispose();
      expect(providedService.isDisposed, isTrue);
    });

    test('FleetChatRepository rechaza audio > 100 KB o > 30 s, escribe solo chatLastReadAt (0 mutaciones readBy) y calcula no leídos', () async {
      final db = FakeFirebaseFirestore();
      final repo = FleetChatRepository(firestore: db);
      final tempDir = await Directory.systemTemp.createTemp('b08b_chat_repo_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      // Confirmar comportamiento real de `.autoDispose`: al cerrar el listener se cancela el stream de inmediato
      final provider = fleetMessagesStreamProvider((companyId: 'emp-chat', channelType: 'fleet_chat'));
      expect(provider.isAutoDispose, isTrue);
      final chatContainer = ProviderContainer(
        overrides: [
          fleetChatRepositoryProvider.overrideWithValue(repo),
        ],
      );
      addTearDown(chatContainer.dispose);
      final sub = chatContainer.listen(provider, (_, _) {});
      expect(chatContainer.exists(provider), isTrue);
      sub.close();
      await Future<void>.delayed(Duration.zero);
      expect(chatContainer.exists(provider), isFalse);

      // 1) Audio > 30 s rechazado y borrado
      final tooLongFile = File('${tempDir.path}/PTT_35s.m4a')
        ..writeAsBytesSync(Uint8List.fromList(List<int>.filled(1024, 1)));
      await expectLater(
        () => repo.sendAudioMessage(
          companyId: 'emp-chat',
          senderId: 'drv-1',
          senderName: 'Chofer 1',
          senderRole: 'CHOFER',
          audioFile: tooLongFile,
          durationSec: 35,
        ),
        throwsArgumentError,
      );
      expect(await tooLongFile.exists(), isFalse);

      // 2) Audio > 100 KB Base64 rechazado y borrado
      final tooBigFile = File('${tempDir.path}/PTT_huge.m4a')
        ..writeAsBytesSync(Uint8List.fromList(List<int>.filled(78 * 1024, 2)));
      await expectLater(
        () => repo.sendAudioMessage(
          companyId: 'emp-chat',
          senderId: 'drv-1',
          senderName: 'Chofer 1',
          senderRole: 'CHOFER',
          audioFile: tooBigFile,
          durationSec: 20,
        ),
        throwsArgumentError,
      );
      expect(await tooBigFile.exists(), isFalse);

      // 3) Audio válido (10 KB raw -> ~13.3 KB Base64, 10 s) se guarda con readBy vacío
      final validFile = File('${tempDir.path}/PTT_valid.m4a')
        ..writeAsBytesSync(Uint8List.fromList(List<int>.filled(10 * 1024, 3)));
      await repo.sendAudioMessage(
        companyId: 'emp-chat',
        senderId: 'drv-1',
        senderName: 'Chofer 1',
        senderRole: 'CHOFER',
        patente: 'ABCD12',
        audioFile: validFile,
        durationSec: 10,
      );
      expect(await validFile.exists(), isFalse);

      final msgSnap = await db.collection('empresas').doc('emp-chat').collection('mensajes').get();
      expect(msgSnap.docs.length, equals(1));
      expect(msgSnap.docs.first.data()['readBy'], isEmpty);
      expect(msgSnap.docs.first.data()['audioDurationSec'], equals(10));

      // 4) Migración readBy -> usuarios/{uid}.chatLastReadAt (0 mutaciones sobre mensajes)
      final drv2 = UserModel(
        uid: 'drv-2',
        idEmpresa: 'emp-chat',
        email: 'drv2@emp.cl',
        nombre: 'Chofer 2',
        rol: 'CHOFER',
      );
      await db.collection('usuarios').doc(drv2.uid).set(drv2.toMap());

      final t1 = DateTime(2026, 12, 16, 10, 0, 0);
      final t2 = DateTime(2026, 12, 16, 10, 5, 0);
      final t3 = DateTime(2026, 12, 16, 10, 10, 0);
      final messages = [
        FleetMessageModel(
          id: 'm1',
          companyId: 'emp-chat',
          channelType: 'announcements',
          senderId: 'admin-1',
          senderName: 'Admin',
          senderRole: 'ADMIN',
          type: MessageType.broadcast,
          content: 'Aviso 1',
          createdAt: t1,
        ),
        FleetMessageModel(
          id: 'm2',
          companyId: 'emp-chat',
          channelType: 'announcements',
          senderId: 'drv-2', // mensaje propio -> nunca cuenta como no leído
          senderName: 'Chofer 2',
          senderRole: 'CHOFER',
          type: MessageType.text,
          content: 'Recibido',
          createdAt: t2,
        ),
        FleetMessageModel(
          id: 'm3',
          companyId: 'emp-chat',
          channelType: 'announcements',
          senderId: 'admin-1',
          senderName: 'Admin',
          senderRole: 'ADMIN',
          type: MessageType.broadcast,
          content: 'Aviso 2',
          createdAt: t3,
        ),
      ];

      // Antes de leer (chatLastReadAt == null): 2 no leídos (excluye el propio m2)
      expect(
        FleetChatRepository.countUnreadMessages(
          messages: messages,
          currentUserId: drv2.uid,
          chatLastReadAt: null,
        ),
        equals(2),
      );

      // Marcar lectura hasta t1 -> queda 1 no leído (m3) y SOLO se escribe usuarios/drv-2.chatLastReadAt
      final wrote1 = await repo.updateChatLastReadAt(
        userId: drv2.uid,
        latestMessageAt: t1,
        currentChatLastReadAt: null,
        nowOverride: DateTime(2026, 12, 16, 10, 1, 0),
      );
      expect(wrote1, isTrue);

      final userDoc1 = await db.collection('usuarios').doc(drv2.uid).get();
      final parsedUser1 = UserModel.fromMap(userDoc1.data()!, userDoc1.id);
      expect(parsedUser1.chatLastReadAt, equals(t1));
      expect(parsedUser1 == drv2, isFalse);
      expect(parsedUser1.hashCode, isNot(equals(drv2.hashCode)));

      expect(
        FleetChatRepository.countUnreadMessages(
          messages: messages,
          currentUserId: drv2.uid,
          chatLastReadAt: parsedUser1.chatLastReadAt,
        ),
        equals(1),
      );

      // Throttle: intento 2 segundos después se omite
      final wroteThrottled = await repo.updateChatLastReadAt(
        userId: drv2.uid,
        latestMessageAt: t3,
        currentChatLastReadAt: parsedUser1.chatLastReadAt,
        nowOverride: DateTime(2026, 12, 16, 10, 1, 2),
      );
      expect(wroteThrottled, isFalse);

      // Pasado el throttle (>10 s): actualiza a t3 -> 0 no leídos y 0 mutaciones en `mensajes`
      final wrote2 = await repo.updateChatLastReadAt(
        userId: drv2.uid,
        latestMessageAt: t3,
        currentChatLastReadAt: parsedUser1.chatLastReadAt,
        nowOverride: DateTime(2026, 12, 16, 10, 1, 20),
      );
      expect(wrote2, isTrue);

      final userDoc2 = await db.collection('usuarios').doc(drv2.uid).get();
      final parsedUser2 = UserModel.fromMap(userDoc2.data()!, userDoc2.id);
      expect(parsedUser2.chatLastReadAt, equals(t3));
      expect(
        FleetChatRepository.countUnreadMessages(
          messages: messages,
          currentUserId: drv2.uid,
          chatLastReadAt: parsedUser2.chatLastReadAt,
        ),
        equals(0),
      );

      // Verificar 0 escrituras de readBy sobre la colección mensajes
      final msgAfter = await db.collection('empresas').doc('emp-chat').collection('mensajes').get();
      expect(msgAfter.docs.first.data()['readBy'], isEmpty);
    });
  });

  // ───────────────────────────────────────────────────────────────────────────
  // 5. firestore.rules y firestore.indexes.json
  // ───────────────────────────────────────────────────────────────────────────
  group('B08B-5 — firestore.rules (chatLastReadAt, mensajes <= 150 KB, márgenes >= 5) e índices intactos', () {
    test('verifica allowlist CHOFER con chatLastReadAt, límites de mensajes, viajes y 0 cambios en firestore.indexes.json', () {
      final rules = File('firestore.rules').readAsStringSync();

      // 1) Bloque usuarios
      final usrStart = rules.indexOf('match /usuarios/{userId}');
      final usrEnd = rules.indexOf('match /empresas/{empresaId}', usrStart);
      expect(usrStart, greaterThan(-1));
      expect(usrEnd, greaterThan(usrStart));
      final usrBlock = rules.substring(usrStart, usrEnd);

      expect(usrBlock, contains('request.resource.data.keys().size() <= 40'));
      expect(usrBlock, contains('request.resource.data.keys().size() <= 50'));
      expect(usrBlock, contains("'chatLastReadAt'"));
      expect(usrBlock, contains('request.resource.data.chatLastReadAt is timestamp'));
      expect(usrBlock, contains("!('isSuperAdmin' in request.resource.data)"));

      // Conteo real de llaves de UserModel con chatLastReadAt incluido
      final fullUser = UserModel(
        uid: 'u-full',
        idEmpresa: 'emp-b08b',
        email: 'chofer@emp.cl',
        nombre: 'Chofer Completo',
        rol: 'CHOFER',
        rut: '15.123.456-9',
        licencias: const ['A5'],
        sueldoBase: 600000,
        tipoContrato: 'Indefinido',
        montoViaticoLocal: 6500,
        montoViaticoLargo: 10000,
        tasaAFP: 10.58,
        tasaSalud: 7.0,
        baseImponible: 'Total',
        empresaAsumeLeyes: false,
        configuracionPagos: const {'AFP': true},
        patenteAsignada: 'TRAC64',
        fcmToken: 'tok',
        fechaVencimientoLicencia: DateTime(2028, 1, 1),
        fechaVencimientoCedula: DateTime(2028, 1, 1),
        fotoPerfilUrl: 'https://example.com/a.jpg',
        estadoLaboral: 'activo',
        ausenciaDesde: DateTime(2026, 1, 1),
        ausenciaHasta: DateTime(2026, 1, 2),
        motivoAusencia: 'n/a',
        tipoComision: 'porcentaje_personalizado',
        porcentajeComisionPersonalizado: 12.0,
        activo: true,
        modoOperacion: UserModel.modoPasivoWeb,
        authUid: 'auth-1',
        chatLastReadAt: DateTime(2026, 12, 16, 10, 0),
      );
      final maxUserCreateKeys = fullUser.toMap().length + 2; // + createdAt + creadoPorAdminUid
      final maxUserUpdateKeys = fullUser.toMap().length + 10; // + fcm/meta runtime
      expect(40 - maxUserCreateKeys, greaterThanOrEqualTo(5));
      expect(50 - maxUserUpdateKeys, greaterThanOrEqualTo(5));

      // 2) Bloque mensajes (`empresas/{empresaId}/mensajes/{mensajeId}`)
      final msgStart = rules.indexOf('match /mensajes/{mensajeId}');
      final msgEnd = rules.indexOf('match /invitaciones/{docId}', msgStart);
      expect(msgStart, greaterThan(-1));
      expect(msgEnd, greaterThan(msgStart));
      final msgBlock = rules.substring(msgStart, msgEnd);

      expect(msgBlock, contains('request.resource.data.keys().size() <= 20'));
      expect(msgBlock, contains("validString(request.resource.data, 'content', 150000)"));
      expect(msgBlock, contains('request.resource.data.audioDurationSec <= 30'));
      expect(msgBlock, isNot(contains("affectedKeys().hasOnly(['readBy'])")));

      final fullMsg = FleetMessageModel(
        id: 'm-1',
        companyId: 'emp-b08b',
        channelType: 'fleet_chat',
        senderId: 'drv-1',
        senderName: 'Chofer',
        senderRole: 'CHOFER',
        patente: 'ABCD12',
        activeDestination: 'PUERTO CORONEL',
        type: MessageType.audio,
        content: 'AAAA',
        audioDurationSec: 15,
        isUrgent: false,
        readBy: const [],
        createdAt: DateTime(2026, 12, 16),
      );
      final maxMsgKeys = fullMsg.toFirestore().length;
      expect(maxMsgKeys, equals(13));
      expect(20 - maxMsgKeys, greaterThanOrEqualTo(5));

      // 3) Bloque viajes con ultimoCambioResumen (incluye helpers validViajeBounds / canCreateViaje / canUpdateViaje)
      final trpStart = rules.indexOf('function validViajeBounds(d)');
      final trpEnd = rules.indexOf('match /puntos/{puntoId}', trpStart);
      expect(trpStart, greaterThan(-1));
      expect(trpEnd, greaterThan(trpStart));
      final trpBlock = rules.substring(trpStart, trpEnd);

      expect(trpBlock, contains('match /viajes/{docId}'));
      expect(trpBlock, contains('canCreateViaje(userData())'));
      expect(trpBlock, contains('canUpdateViaje(userData())'));
      expect(trpBlock, contains('d.keys().size() <= 85'));
      expect(trpBlock, contains("validOptionalString(d, 'ultimoCambioResumen', 500)"));
      expect(trpBlock, contains("'ultimoCambioResumen'"));

      final fullTrip = TripModel(
        id: 'tr-b08b',
        idEmpresa: 'emp-b08b',
        idChofer: 'drv-1',
        idJornada: 'JOR-1',
        origin: 'A',
        destination: 'B',
        status: 'Finalizado',
        startDate: DateTime(2026, 12, 10, 8, 0),
        endDate: DateTime(2026, 12, 10, 14, 0),
        cargoType: 'completo',
        containerNumber: 'MSMU3836691',
        bookingNumber: 'BK-1',
        guideNumber: 'G-1',
        client: 'CLI',
        mandante: 'MAND',
        value: 350000,
        billingType: 'OS',
        totalKm: 250,
        vehicleId: 'TRAC64',
        comments: 'ok',
        extraCostos: 10000,
        sobreEstadia: 20000,
        kmEditadoPor: 'adm-1',
        kmEditadoEn: DateTime(2026, 12, 10, 15, 0),
        hitoActual: 'Finalizado',
        hitos: const [{'nombre': 'Finalizado'}],
        puntoDescarga: 'B',
        geocercaCarga: 'GEO_A',
        geocercaDescarga: 'GEO_B',
        tramos: const [{'estado': 'completado'}],
        paradasIntermedias: const ['P1'],
        odometroInicioTramo: 100000,
        latInicioTramo: -36.7,
        lngInicioTramo: -73.1,
        kmTramo1: 120,
        kmTramo2: 130,
        comisionTipoAplicado: 'porcentaje_empresa',
        comisionPorcentajeAplicado: 10,
        comisionMontoCalculado: 35000,
        origenRegistro: 'web_despacho',
        tipoOperacion: 'importacion',
        fechaProgramada: DateTime(2026, 12, 10, 8, 0),
        tarifaFlete: 350000,
        patenteRemolque: 'RAMP33',
        requiereConfirmacionCambio: false,
        cambioConfirmadoAt: DateTime(2026, 12, 10, 8, 5),
        ultimoCambioResumen: 'Destino actualizado: A → B',
        tramosRelevo: const [{'conductorId': 'drv-1'}],
        participantesUids: const ['drv-1'],
        relevoInicioAt: DateTime(2026, 12, 10, 11, 0),
        motivoCancelacion: 'n/a',
        pesoCargaTon: 28.5,
        pesoTipo: 'neto',
        tipoContenedor: "40' Reefer",
        incluyeGenset: true,
        odometerApplied: true,
        odometerKmApplied: 250,
        liquidacionId: 'emp-b08b_LIQ-2026-001',
        osNumber: 'OS-998877',
        cerradoDesdeWeb: true,
        cerradoPorAdminUid: 'admin-1',
      );
      final maxTripKeys = fullTrip.toMap().length + 10; // 61 + 10 = 71 <= 85 (margen 14)
      expect(fullTrip.toMap().length, equals(61));
      expect(85 - maxTripKeys, greaterThanOrEqualTo(5));

      // 4) firestore.indexes.json intacto (24 índices)
      final indexesJson =
          jsonDecode(File('firestore.indexes.json').readAsStringSync()) as Map<String, dynamic>;
      expect((indexesJson['indexes'] as List).length, equals(24));
    });
  });
}

