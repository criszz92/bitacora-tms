import 'package:flutter_test/flutter_test.dart';
import 'package:bitacora/features/driver/presentation/screens/driver_dashboard_screen.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';

TripModel _scheduledTrip({
  required String id,
  required DateTime fechaProgramada,
  bool requiereConfirmacionCambio = false,
}) {
  return TripModel(
    id: id,
    idEmpresa: 'emp-1',
    idChofer: 'drv-1',
    idJornada: '',
    origin: 'Puerto Coronel',
    destination: 'Puerto San Vicente',
    status: 'Programado',
    startDate: fechaProgramada,
    fechaProgramada: fechaProgramada,
    cargoType: 'completo',
    client: 'Forsac Chillán',
    mandante: 'Forsac',
    value: 250000,
    billingType: 'OS',
    comments: '',
    origenRegistro: 'web_despacho',
    tipoOperacion: 'importacion',
    requiereConfirmacionCambio: requiereConfirmacionCambio,
  );
}

void main() {
  group('Bloque 5A - ScheduledTripsQueueLogic', () {
    test('ordena viajes programados cronológicamente (más próximos primero)', () {
      final tLate = _scheduledTrip(id: 't3', fechaProgramada: DateTime(2026, 12, 10, 14, 0));
      final tEarly = _scheduledTrip(id: 't1', fechaProgramada: DateTime(2026, 12, 10, 8, 30));
      final tMid = _scheduledTrip(id: 't2', fechaProgramada: DateTime(2026, 12, 10, 11, 0));

      final sorted = ScheduledTripsQueueLogic.sortChronologically([tLate, tEarly, tMid]);
      expect(sorted.map((t) => t.id).toList(), ['t1', 't2', 't3']);
    });

    test('no dispara falsos positivos en carga inicial y notifica nuevos IDs o cambios posteriores', () {
      final t1 = _scheduledTrip(id: 't1', fechaProgramada: DateTime(2026, 12, 10, 8, 0));

      // 1) Carga inicial: registra t1 sin notificar
      final initRes = ScheduledTripsQueueLogic.detectNewOrChangedDispatches(
        currentTrips: [t1],
        knownIds: const {},
        notifiedChangeIds: const {},
        hasInitialized: false,
      );
      expect(initRes.toNotify, isEmpty);
      expect(initRes.updatedKnownIds, contains('t1'));

      // 2) Llega nuevo despacho t2 desde Web: notifica solo t2
      final t2 = _scheduledTrip(id: 't2', fechaProgramada: DateTime(2026, 12, 10, 11, 0));
      final secondRes = ScheduledTripsQueueLogic.detectNewOrChangedDispatches(
        currentTrips: [t1, t2],
        knownIds: initRes.updatedKnownIds,
        notifiedChangeIds: initRes.updatedNotifiedChangeIds,
        hasInitialized: true,
      );
      expect(secondRes.toNotify.map((t) => t.id).toList(), ['t2']);

      // 3) Re-emisión idéntica sin cambios: no vuelve a notificar
      final repeatRes = ScheduledTripsQueueLogic.detectNewOrChangedDispatches(
        currentTrips: [t1, t2],
        knownIds: secondRes.updatedKnownIds,
        notifiedChangeIds: secondRes.updatedNotifiedChangeIds,
        hasInitialized: true,
      );
      expect(repeatRes.toNotify, isEmpty);

      // 4) Despacho Central edita t1 marcando requiereConfirmacionCambio = true: notifica t1
      final t1Edited = _scheduledTrip(
        id: 't1',
        fechaProgramada: DateTime(2026, 12, 10, 9, 0),
        requiereConfirmacionCambio: true,
      );
      final changeRes = ScheduledTripsQueueLogic.detectNewOrChangedDispatches(
        currentTrips: [t1Edited, t2],
        knownIds: repeatRes.updatedKnownIds,
        notifiedChangeIds: repeatRes.updatedNotifiedChangeIds,
        hasInitialized: true,
      );
      expect(changeRes.toNotify.map((t) => t.id).toList(), ['t1']);
    });
  });
}

