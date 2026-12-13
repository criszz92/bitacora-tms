import 'package:bitacora/features/driver/domain/services/cabin_routing_service.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('FIX 6B - CabinMissionSegments (Fuente única Dashboard + Navegador)', () {
    test('refleja el nuevo destino editado desde Web aunque trip.tramos antiguo tenga otro destino', () {
      final tripAfterWebEdit = TripModel(
        id: 'trip-1',
        idEmpresa: 'emp-1',
        idChofer: 'driver-1',
        idJornada: 'shift-1',
        origin: 'BASE',
        client: 'FIORDO AUSTRAL',
        mandante: 'FIORDO AUSTRAL',
        destination: 'FULL LOGISTIC',
        puntoDescarga: 'FULL LOGISTIC',
        cargoType: 'completo',
        billingType: 'flete',
        comments: '',
        value: 180000,
        startDate: DateTime(2026, 12, 10, 8, 0),
        status: 'En Ruta',
        hitoActual: 'En Ruta a Origen',
        tramos: [
          {
            'tipo': 'posicionamiento_vacio',
            'destino': 'FIORDO AUSTRAL',
            'estado': 'en_ruta',
          },
          {
            'tipo': 'cargado',
            'destino': 'PUERTO CORONEL', // dato obsoleto pre-edición
            'estado': 'pendiente',
          },
        ],
      );

      final segments = CabinMissionSegments.buildFromTrip(tripAfterWebEdit);
      expect(segments.length, 2);
      expect(segments[0].badgeLabel, 'T1: Vacío');
      expect(segments[0].destino, 'FIORDO AUSTRAL');
      expect(segments[0].isCurrent, isTrue);

      expect(segments[1].badgeLabel, 'T2: Cargado');
      expect(segments[1].destino, 'FULL LOGISTIC');
      expect(segments[1].isCurrent, isFalse);

      // La firma de ruta también cambia al editar el destino desde Web
      final beforeEdit = TripModel(
        id: 'trip-1',
        idEmpresa: 'emp-1',
        idChofer: 'driver-1',
        idJornada: 'shift-1',
        origin: 'BASE',
        client: 'FIORDO AUSTRAL',
        mandante: 'FIORDO AUSTRAL',
        destination: 'PUERTO CORONEL',
        cargoType: 'completo',
        billingType: 'flete',
        comments: '',
        value: 180000,
        startDate: DateTime(2026, 12, 10, 8, 0),
        status: 'En Ruta',
      );
      expect(
        CabinMissionSegments.routeSignatureFromTrip(tripAfterWebEdit),
        isNot(equals(CabinMissionSegments.routeSignatureFromTrip(beforeEdit))),
      );
    });

    test('formatea nombres de geocerca legibles y detecta coincidencia con planta de carga', () {
      expect(
        CabinMissionSegments.formatGeofenceLabel('FIORDO_AUSTRAL_SUCURSAL'),
        'FIORDO AUSTRAL SUCURSAL',
      );
      expect(
        CabinMissionSegments.geofenceMatchesTarget('FIORDO_AUSTRAL_SUCURSAL', 'FIORDO AUSTRAL'),
        isTrue,
      );
      expect(
        CabinMissionSegments.geofenceMatchesTarget('PUERTO_CORONEL', 'FIORDO AUSTRAL'),
        isFalse,
      );
      expect(CabinMissionSegments.normalizeHitoLabel(null), 'En Ruta a Origen');
      expect(
        CabinMissionSegments.normalizeHitoLabel('En Planta / Carga'),
        'En Faena (Carga / Retiro)',
      );
    });
  });
}
