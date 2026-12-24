import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/driver/presentation/widgets/smart_unit_selector.dart';
import 'package:bitacora/features/trips/data/repositories/trip_repository.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';

VehicleModel _buildUnit({
  required String id,
  required String patente,
  String tipoUnidad = 'tractocamion',
  String estadoOperativo = 'disponible',
  String? tractoVinculadoPatente,
  String? subtipoRampla,
  String? ocupadoPorUid,
  String? ocupadoPorNombre,
  String? jornadaActivaId,
}) {
  return VehicleModel(
    id: id,
    idEmpresa: 'emp-test',
    patente: patente,
    marca: 'MarcaTest',
    modelo: 'ModeloTest',
    anio: 2024,
    tipoUnidad: tipoUnidad,
    estadoOperativo: estadoOperativo,
    tractoVinculadoPatente: tractoVinculadoPatente,
    subtipoRampla: subtipoRampla,
    ocupadoPorUid: ocupadoPorUid,
    ocupadoPorNombre: ocupadoPorNombre,
    jornadaActivaId: jornadaActivaId,
  );
}

void main() {
  group('SmartUnitSelectorLogic - Validación ISO 6346', () {
    test('acepta contenedor ISO 6346 válido (4 letras + 7 dígitos y dígito verificador correcto)', () {
      expect(SmartUnitSelectorLogic.validateExportContainer('MSMU3836691'), isNull);
      expect(SmartUnitSelectorLogic.validateExportContainer('msmu383669-1'), isNull);
    });

    test('rechaza vacío, longitud inválida, prefijo incorrecto y dígito verificador erróneo', () {
      expect(SmartUnitSelectorLogic.validateExportContainer(''), isNotNull);
      expect(SmartUnitSelectorLogic.validateExportContainer('MSMU123'), isNotNull);
      expect(SmartUnitSelectorLogic.validateExportContainer('MSMX3836691'), isNotNull);
      expect(SmartUnitSelectorLogic.validateExportContainer('MSMU3836699'), isNotNull);
    });
  });

  group('SmartUnitSelectorLogic - Ordenamiento de Unidades Motorizadas', () {
    test('coloca unidad habitual #1, luego disponibles y al final bloqueadas con motivo exacto', () {
      final vehicles = [
        _buildUnit(id: '1', patente: 'CCDD33', estadoOperativo: 'disponible'),
        _buildUnit(id: '2', patente: 'AABB11', estadoOperativo: 'en_taller'),
        _buildUnit(id: '3', patente: 'EEFF55', estadoOperativo: 'disponible'),
        _buildUnit(id: '4', patente: 'GGHH77', estadoOperativo: 'disponible'),
        _buildUnit(id: '5', patente: 'RAMP01', tipoUnidad: 'semirremolque'),
      ];

      final options = SmartUnitSelectorLogic.sortMotorizedUnits(
        vehicles: vehicles,
        habitualPlate: 'EEFF55',
        occupiedPlatesByDriver: {'GGHH77': 'Carlos Soto'},
      );

      // Excluye semirremolques
      expect(options.length, 4);

      // #1 Unidad habitual (disponible)
      expect(options[0].vehicle.patente, 'EEFF55');
      expect(options[0].isHabitual, isTrue);
      expect(options[0].isAvailable, isTrue);

      // #2 Resto de disponibles
      expect(options[1].vehicle.patente, 'CCDD33');
      expect(options[1].isAvailable, isTrue);

      // #3 Bloqueadas (en taller / en ruta con otro conductor)
      final blocked = options.sublist(2);
      expect(blocked.every((o) => !o.isAvailable), isTrue);
      final taller = blocked.firstWhere((o) => o.vehicle.patente == 'AABB11');
      expect(taller.blockReason, 'En taller');
      final enRuta = blocked.firstWhere((o) => o.vehicle.patente == 'GGHH77');
      expect(enRuta.blockReason, 'En uso por Carlos Soto');

      // Regla B05B: selección 100% manual (nunca auto-asigna tracto por defecto)
      expect(SmartUnitSelectorLogic.pickDefaultTractor(options), isNull);
    });

    test('si unidad habitual está en taller aparece #1 bloqueada y no se preselecciona', () {
      final vehicles = [
        _buildUnit(id: '1', patente: 'TTAA10', estadoOperativo: 'en_taller'),
        _buildUnit(id: '2', patente: 'TTBB20', estadoOperativo: 'disponible'),
      ];

      final options = SmartUnitSelectorLogic.sortMotorizedUnits(
        vehicles: vehicles,
        habitualPlate: 'TTAA10',
      );

      expect(options.first.vehicle.patente, 'TTAA10');
      expect(options.first.isHabitual, isTrue);
      expect(options.first.isAvailable, isFalse);
      expect(options.first.blockReason, 'En taller');
      expect(SmartUnitSelectorLogic.pickDefaultTractor(options), isNull);
    });
  });

  group('SmartUnitSelectorLogic - Prioridad de Semirremolques', () {
    test('prioriza rampla vinculada al tracto, luego Pool / Relevos y excluye taller', () {
      final vehicles = [
        _buildUnit(
          id: 'r1',
          patente: 'RM-OTRO',
          tipoUnidad: 'semirremolque',
          tractoVinculadoPatente: 'OTRO99',
          subtipoRampla: 'Plana',
        ),
        _buildUnit(
          id: 'r2',
          patente: 'RM-POOL',
          tipoUnidad: 'semirremolque',
          tractoVinculadoPatente: null,
          subtipoRampla: 'Portacontenedor',
        ),
        _buildUnit(
          id: 'r3',
          patente: 'RM-LINK',
          tipoUnidad: 'semirremolque',
          tractoVinculadoPatente: 'TTBB20',
          subtipoRampla: 'Portacontenedor',
        ),
        _buildUnit(
          id: 'r4',
          patente: 'RM-TALL',
          tipoUnidad: 'semirremolque',
          estadoOperativo: 'en_taller',
        ),
      ];

      final sorted = SmartUnitSelectorLogic.sortTrailersForTractor(
        vehicles: vehicles,
        selectedTractorPlate: 'TTBB20',
      );

      expect(sorted.map((e) => e.patente).toList(), ['RM-LINK', 'RM-POOL', 'RM-OTRO']);
    });
  });

  group('SmartUnitSelectorLogic - Cero auto-bloqueo y bloqueo cross-conductor', () {
    test('Conductor A no se auto-bloquea su propio tracto/semirremolque y sí bloquea al Conductor B', () {
      final vehicles = [
        _buildUnit(
          id: 't1',
          patente: 'JH-BZ-64',
          tipoUnidad: 'tractocamion',
          ocupadoPorUid: 'uid-conductor-a',
          ocupadoPorNombre: 'Conductor A',
          jornadaActivaId: 'JOR-A',
        ),
        _buildUnit(
          id: 'r1',
          patente: 'JA-45-88',
          tipoUnidad: 'semirremolque',
          tractoVinculadoPatente: 'JH-BZ-64',
          ocupadoPorUid: 'uid-conductor-a',
          ocupadoPorNombre: 'Conductor A',
          jornadaActivaId: 'JOR-A',
        ),
      ];

      // Vista del Conductor A (incluso si llegara una entrada residual en occupiedPlatesByDriver)
      final tractorsForA = SmartUnitSelectorLogic.sortMotorizedUnits(
        vehicles: vehicles,
        habitualPlate: 'JH-BZ-64',
        occupiedPlatesByDriver: {'JH-BZ-64': 'Conductor A'},
        currentDriverUid: 'uid-conductor-a',
      );
      expect(tractorsForA.single.isAvailable, isTrue);
      expect(tractorsForA.single.isInOwnShift, isTrue);
      expect(tractorsForA.single.blockReason, isNull);

      final trailersForA = SmartUnitSelectorLogic.sortTrailerOptions(
        vehicles: vehicles,
        selectedTractorPlate: 'JH-BZ-64',
        occupiedPlatesByDriver: {'JA-45-88': 'Conductor A'},
        currentDriverUid: 'uid-conductor-a',
      );
      expect(trailersForA.single.isAvailable, isTrue);
      expect(trailersForA.single.isInOwnShift, isTrue);
      expect(trailersForA.single.blockReason, isNull);

      // Vista del Conductor B: ambos deben aparecer bloqueados en rojo por Conductor A
      final tractorsForB = SmartUnitSelectorLogic.sortMotorizedUnits(
        vehicles: vehicles,
        habitualPlate: null,
        currentDriverUid: 'uid-conductor-b',
      );
      expect(tractorsForB.single.isAvailable, isFalse);
      expect(tractorsForB.single.isInOwnShift, isFalse);
      expect(tractorsForB.single.blockReason, 'En uso por Conductor A');

      final trailersForB = SmartUnitSelectorLogic.sortTrailerOptions(
        vehicles: vehicles,
        selectedTractorPlate: null,
        currentDriverUid: 'uid-conductor-b',
      );
      expect(trailersForB.single.isAvailable, isFalse);
      expect(trailersForB.single.isInOwnShift, isFalse);
      expect(trailersForB.single.blockReason, 'En uso por Conductor A');
    });

    test('AdminRepository.deleteTrip libera ocupación huérfana de tracto y rampla al eliminar viaje activo', () async {
      final db = FakeFirebaseFirestore();
      final repo = AdminRepository(db: db);

      await db.collection('vehiculos').doc('v-tracto').set({
        'idEmpresa': 'emp-1',
        'patente': 'JH-BZ-64',
        'ocupadoPorUid': 'uid-a',
        'ocupadoPorNombre': 'Conductor A',
        'jornadaActivaId': 'JOR-CERRADA',
      });
      await db.collection('vehiculos').doc('v-rampla').set({
        'idEmpresa': 'emp-1',
        'patente': 'JA-45-88',
        'ocupadoPorUid': 'uid-a',
        'ocupadoPorNombre': 'Conductor A',
        'jornadaActivaId': 'JOR-CERRADA',
      });
      await db.collection('jornadas').doc('JOR-CERRADA').set({
        'idEmpresa': 'emp-1',
        'idChofer': 'uid-a',
        'patenteCamion': 'JH-BZ-64',
        'status': 'Cerrada',
      });
      await db.collection('viajes').doc('TRIP-DEL').set({
        'idEmpresa': 'emp-1',
        'idChofer': 'uid-a',
        'idJornada': 'JOR-CERRADA',
        'vehicleId': 'JH-BZ-64',
        'patenteRemolque': 'JA-45-88',
        'status': 'En Ruta',
        'startDate': DateTime(2026, 12, 19, 10, 0).toIso8601String(),
      });

      await repo.deleteTrip('TRIP-DEL');

      final tractoAfter = await db.collection('vehiculos').doc('v-tracto').get();
      final ramplaAfter = await db.collection('vehiculos').doc('v-rampla').get();
      expect(tractoAfter.data()!['ocupadoPorUid'], isNull);
      expect(tractoAfter.data()!['jornadaActivaId'], isNull);
      expect(ramplaAfter.data()!['ocupadoPorUid'], isNull);
      expect(ramplaAfter.data()!['jornadaActivaId'], isNull);
    });

    test(
      'TripRepository bloquea cross-chofer nueva rampla en viaje manual y la libera al cerrar sin soltar rampla de jornada',
      () async {
        final db = FakeFirebaseFirestore();
        final driverA = UserModel(
          uid: 'uid-a',
          email: 'a@test.cl',
          nombre: 'Conductor A',
          rol: 'CHOFER',
          idEmpresa: 'emp-1',
          activo: true,
        );
        final repo = TripRepository(
          firestore: db,
          currentUser: driverA,
        );

        await db.collection('usuarios').doc('uid-a').set(driverA.toMap());
        await db.collection('vehiculos').doc('v-tracto-a').set({
          'idEmpresa': 'emp-1',
          'patente': 'JH-BZ-64',
          'tipoUnidad': 'tractocamion',
          'estadoOperativo': 'disponible',
        });
        await db.collection('jornadas').doc('JOR-A').set({
          'idEmpresa': 'emp-1',
          'idChofer': 'uid-a',
          'patenteCamion': 'JH-BZ-64',
          'patenteRemolque': 'JA-45-88',
          'status': 'Abierta',
        });
        await db.collection('vehiculos').doc('v-rampla-jornada').set({
          'idEmpresa': 'emp-1',
          'patente': 'JA-45-88',
          'tipoUnidad': 'semirremolque',
          'estadoOperativo': 'disponible',
          'ocupadoPorUid': 'uid-a',
          'ocupadoPorNombre': 'Conductor A',
          'jornadaActivaId': 'JOR-A',
        });
        await db.collection('vehiculos').doc('v-rampla-cambio').set({
          'idEmpresa': 'emp-1',
          'patente': 'RB-99-11',
          'tipoUnidad': 'semirremolque',
          'estadoOperativo': 'disponible',
        });
        // Misma patente en otra empresa: nunca debe tocarse (aislamiento multi-tenant)
        await db.collection('vehiculos').doc('v-rampla-otro-tenant').set({
          'idEmpresa': 'emp-otra',
          'patente': 'RB-99-11',
          'tipoUnidad': 'semirremolque',
          'estadoOperativo': 'disponible',
        });

        final manualTrip = TripModel(
          id: 'TRIP-RAMPLA-SWAP',
          idEmpresa: 'emp-1',
          idChofer: 'uid-a',
          idJornada: 'JOR-A',
          origin: 'San Vicente',
          destination: 'Coronel',
          client: 'Cliente Demo',
          mandante: 'Mandante Demo',
          comments: '',
          vehicleId: 'JH-BZ-64',
          patenteRemolque: 'RB-99-11',
          status: 'En Ruta',
          startDate: DateTime(2026, 12, 20, 8, 0),
          cargoType: 'completo',
          billingType: 'OS',
          value: 0,
        );

        await repo.startTrip(manualTrip);

        final swapDuring =
            (await db.collection('vehiculos').doc('v-rampla-cambio').get()).data()!;
        expect(swapDuring['ocupadoPorUid'], 'uid-a');
        expect(swapDuring['ocupadoPorNombre'], 'Conductor A');
        expect(swapDuring['jornadaActivaId'], 'JOR-A');

        // Aislamiento multi-tenant intacto
        final otherTenantDuring =
            (await db.collection('vehiculos').doc('v-rampla-otro-tenant').get()).data()!;
        expect(otherTenantDuring['ocupadoPorUid'], isNull);

        // Cero auto-bloqueo para Conductor A y bloqueo activo para Conductor B
        final swapModelDuring = _buildUnit(
          id: 'v-rampla-cambio',
          patente: 'RB-99-11',
          tipoUnidad: 'semirremolque',
          ocupadoPorUid: swapDuring['ocupadoPorUid'] as String?,
          ocupadoPorNombre: swapDuring['ocupadoPorNombre'] as String?,
          jornadaActivaId: swapDuring['jornadaActivaId'] as String?,
        );
        final forDriverA = SmartUnitSelectorLogic.sortTrailerOptions(
          vehicles: [swapModelDuring],
          selectedTractorPlate: 'JH-BZ-64',
          currentDriverUid: 'uid-a',
        );
        expect(forDriverA.single.isAvailable, isTrue);
        expect(forDriverA.single.isInOwnShift, isTrue);

        final forDriverB = SmartUnitSelectorLogic.sortTrailerOptions(
          vehicles: [swapModelDuring],
          selectedTractorPlate: null,
          currentDriverUid: 'uid-b',
        );
        expect(forDriverB.single.isAvailable, isFalse);
        expect(forDriverB.single.blockReason, 'En uso por Conductor A');

        // Al finalizar el viaje se libera RB-99-11 pero se mantiene JA-45-88 (rampla de jornada)
        await repo.endTripWithGuide(
          'TRIP-RAMPLA-SWAP',
          'GD-1234',
          endDate: DateTime(2026, 12, 20, 11, 30),
        );

        final swapAfter =
            (await db.collection('vehiculos').doc('v-rampla-cambio').get()).data()!;
        expect(swapAfter['ocupadoPorUid'], isNull);
        expect(swapAfter['ocupadoPorNombre'], isNull);
        expect(swapAfter['jornadaActivaId'], isNull);

        final shiftTrailerAfter =
            (await db.collection('vehiculos').doc('v-rampla-jornada').get()).data()!;
        expect(shiftTrailerAfter['ocupadoPorUid'], 'uid-a');
        expect(shiftTrailerAfter['jornadaActivaId'], 'JOR-A');
      },
    );
  });
}

