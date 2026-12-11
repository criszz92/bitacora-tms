import 'package:bitacora/features/admin/presentation/providers/dispatch_draft_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('DispatchDraftState y DispatchDraftNotifier', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('(a) serialización toJson / fromJson con paradas intermedias y campos opcionales', () {
      const original = DispatchDraftState(
        tipoOperacion: 'exportacion',
        selectedClientId: 'cli-1',
        selectedTariffId: 'tramo-2',
        origin: 'PUERTO SAN VICENTE',
        client: 'PLANTA CHILLAN',
        destination: 'PUERTO CORONEL',
        intermediateStops: ['PARADA A', 'PARADA B'],
        containerNumber: 'MSCU1234567',
        guideNumber: 'G-9876',
        tarifaFlete: '245000',
        pesoCargaTon: '24.5',
        fechaProgramadaIso: '2026-12-10T14:30:00.000',
        hasCustomDate: true,
        selectedDriverId: 'drv-9',
        selectedTractorPlate: 'ABCD12',
        selectedTrailerPlate: 'XY9876',
        kmEstimados: '198',
        kmSource: 'Ruta Vial (OSRM)',
        manualKmCoordsKey: 'k1',
        peajesEstimados: '14500',
        precioDiesel: '910',
        horasFrioGenset: '4.5',
      );

      final restored = DispatchDraftState.fromJson(original.toJson());
      expect(restored.tipoOperacion, 'exportacion');
      expect(restored.selectedClientId, 'cli-1');
      expect(restored.selectedTariffId, 'tramo-2');
      expect(restored.origin, 'PUERTO SAN VICENTE');
      expect(restored.client, 'PLANTA CHILLAN');
      expect(restored.destination, 'PUERTO CORONEL');
      expect(restored.intermediateStops, ['PARADA A', 'PARADA B']);
      expect(restored.containerNumber, 'MSCU1234567');
      expect(restored.guideNumber, 'G-9876');
      expect(restored.tarifaFlete, '245000');
      expect(restored.pesoCargaTon, '24.5');
      expect(restored.fechaProgramadaIso, '2026-12-10T14:30:00.000');
      expect(restored.hasCustomDate, isTrue);
      expect(restored.selectedDriverId, 'drv-9');
      expect(restored.selectedTractorPlate, 'ABCD12');
      expect(restored.selectedTrailerPlate, 'XY9876');
      expect(restored.kmEstimados, '198');
      expect(restored.kmSource, 'Ruta Vial (OSRM)');
      expect(restored.manualKmCoordsKey, 'k1');
      expect(restored.peajesEstimados, '14500');
      expect(restored.precioDiesel, '910');
      expect(restored.horasFrioGenset, '4.5');

      // Tolerancia a nulos y claves faltantes
      final fromPartial = DispatchDraftState.fromJson({'tipoOperacion': 'invalido'});
      expect(fromPartial.tipoOperacion, 'importacion');
      expect(fromPartial.intermediateStops, isEmpty);
      expect(fromPartial.hasUserData, isFalse);
    });

    test('(b) hasUserData devuelve false en estado vacío y true con cualquier dato real', () {
      const empty = DispatchDraftState();
      expect(empty.hasUserData, isFalse);

      expect(empty.copyWith(origin: 'BASE').hasUserData, isTrue);
      expect(empty.copyWith(tipoOperacion: 'carga_general').hasUserData, isTrue);
      expect(empty.copyWith(intermediateStops: ['  ', 'PLANTA SUR']).hasUserData, isTrue);
      expect(empty.copyWith(intermediateStops: ['  ']).hasUserData, isFalse);
      expect(empty.copyWith(hasCustomDate: true).hasUserData, isTrue);
      expect(empty.copyWith(precioDiesel: '950').hasUserData, isTrue);
    });

    test('(c) updateDraft persiste localmente y clearDraft() reinicia memoria y storage', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(dispatchDraftProvider.notifier);
      const draft = DispatchDraftState(
        client: 'CLIENTE DEMO',
        destination: 'PUERTO SVTI',
        tarifaFlete: '180000',
        intermediateStops: ['BODEGA NORTE'],
      );

      notifier.updateDraft(draft, idEmpresa: 'emp-1', uid: 'user-1');
      expect(container.read(dispatchDraftProvider).hasUserData, isTrue);
      expect(container.read(dispatchDraftProvider).client, 'CLIENTE DEMO');

      // Flush inmediato y verificación de hidratación en un contenedor nuevo (simula F5)
      notifier.flushPendingSave();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final freshContainer = ProviderContainer();
      addTearDown(freshContainer.dispose);
      final hydrated = await freshContainer
          .read(dispatchDraftProvider.notifier)
          .ensureHydrated(idEmpresa: 'emp-1', uid: 'user-1');
      expect(hydrated.hasUserData, isTrue);
      expect(hydrated.client, 'CLIENTE DEMO');
      expect(hydrated.destination, 'PUERTO SVTI');
      expect(hydrated.intermediateStops, ['BODEGA NORTE']);

      // clearDraft() limpia memoria y clave en SharedPreferences
      await freshContainer
          .read(dispatchDraftProvider.notifier)
          .clearDraft(idEmpresa: 'emp-1', uid: 'user-1');
      expect(freshContainer.read(dispatchDraftProvider).hasUserData, isFalse);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(DispatchDraftNotifier.storageKeyFor('emp-1', 'user-1')), isNull);
    });
  });
}

