import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/features/admin/domain/models/client_tariff_model.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/models/infraestructura_vial_model.dart';
import 'package:bitacora/features/admin/domain/services/dispatch_availability_service.dart';
import 'package:bitacora/features/admin/domain/services/dispatch_toll_estimator_service.dart';
import 'package:bitacora/features/admin/domain/services/modogps_service.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/admin/presentation/views/dispatch_central_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/dispatch_route_tariff_selector.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/features/trips/domain/models/shift_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_spec_catalog.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

UserModel _adminUser(String empId) => UserModel(
      uid: 'adm-b4',
      idEmpresa: empId,
      email: 'admin@heirlog.cl',
      nombre: 'Despachador Web',
      rol: 'ADMIN',
      activo: true,
      estadoLaboral: 'activo',
    );

UserModel _driverUser({
  required String uid,
  required String empId,
  required String nombre,
  String tipoComision = 'porcentaje_empresa',
  double? porcentajeComisionPersonalizado,
  String? patenteAsignada,
}) =>
    UserModel(
      uid: uid,
      idEmpresa: empId,
      email: '$uid@heirlog.cl',
      nombre: nombre,
      rol: 'CHOFER',
      activo: true,
      estadoLaboral: 'activo',
      sueldoBase: 550000,
      tipoComision: tipoComision,
      porcentajeComisionPersonalizado: porcentajeComisionPersonalizado,
      patenteAsignada: patenteAsignada,
    );

CompanyConfigModel _config(String empId) => CompanyConfigModel(
      idEmpresa: empId,
      porcentajeComision: 10.0,
      valorUTM: 68000.0,
      precioDieselNeto: 900.0,
      porcentajeRecuperacionIepd: 80.0,
      margenObjetivoCotizacion: 25.0,
      maintenanceRules: const [
        {'name': 'Neumáticos y Mantención', 'cost': 1500000, 'km': 10000}, // $150/km
      ],
    );

Widget _buildDispatchHarness({
  required FakeFirebaseFirestore fakeDb,
  required String empId,
  required List<VehicleModel> vehicles,
  required List<UserModel> drivers,
  required List<ClientTariffModel> clients,
  required CompanyConfigModel config,
  List<TripModel> trips = const [],
  List<ShiftModel> shifts = const [],
  double width = 1600,
  double height = 1400,
}) {
  return ProviderScope(
    overrides: [
      adminFirestoreProvider.overrideWithValue(fakeDb),
      modoGpsServiceProvider.overrideWithValue(ModoGpsService(firestore: fakeDb)),
      currentUserProfileProvider.overrideWith((ref) => Stream.value(_adminUser(empId))),
      adminVehiclesProvider.overrideWith((ref) => Stream.value(vehicles)),
      choferesProvider.overrideWith((ref) => Stream.value(drivers)),
      companyConfigProvider.overrideWith((ref) => Stream.value(config)),
      companyClientsProvider(empId).overrideWith((ref) => Stream.value(clients)),
      dispatchShiftsProvider(empId).overrideWith((ref) => Stream.value(shifts)),
      dispatchTripsProvider(empId).overrideWith((ref) => Stream.value(trips)),
    ],
    child: MaterialApp(
      theme: AppTheme.lightTheme,
      home: Scaffold(
        body: SizedBox(
          width: width,
          height: height,
          child: const DispatchCentralView(),
        ),
      ),
    ),
  );
}

void main() {
  const empId = 'emp-bloque4';

  setUpAll(() async {
    await initializeDateFormatting('es_CL', null);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 1. FORMATO Y SELECCIÓN COMPLETA DE TRAMOS (DECIMALES KM + AUTOCOMPLETADO)
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4.1 — Formato, búsqueda y selección completa de tramos', () {
    test('ContractedRouteTariff preserva paradasIntermedias aditivamente y retrocompatibilidad', () {
      final legacy = ContractedRouteTariff.fromMap({
        'id': 'tr-legacy',
        'nombreTramo': 'Coronel - Chillán',
        'origen': 'Puerto Coronel',
        'clientePlanta': 'Planta Chillán',
        'destino': 'Depósito Coronel',
        'tarifaFlete': 167100,
        'kmEstimados': 274.2,
      });
      expect(legacy.paradasIntermedias, isEmpty);
      expect(legacy.toMap().containsKey('paradasIntermedias'), isFalse);

      final withStops = legacy.copyWith(
        paradasIntermedias: const ['Romana Cabrero', 'Bodega Los Ángeles'],
      );
      final roundTrip = ContractedRouteTariff.fromMap(withStops.toMap());
      expect(roundTrip.paradasIntermedias, ['Romana Cabrero', 'Bodega Los Ángeles']);
      expect(roundTrip.kmEstimados, 274.2);
    });

    test('DispatchTramoDisplayFormatter formatea modalidad, ruta completa sin cortes, KM decimales y filtro sin tildes', () {
      const impo = ContractedRouteTariff(
        id: 'tr-1',
        nombreTramo: 'Coronel → Chillán (Impo 40 HC)',
        origen: 'Puerto Coronel',
        clientePlanta: 'Forsac Chillán',
        destino: 'Depósito DYCSA Coronel',
        paradasIntermedias: ['Romana Cabrero'],
        tipoOperacion: 'importacion',
        tarifaFlete: 167100,
        peajesEstimados: 14500,
        kmEstimados: 274.2,
      );

      expect(DispatchTramoDisplayFormatter.operationLabel(impo.tipoOperacion), 'Importación');
      expect(
        DispatchTramoDisplayFormatter.buildFullRouteSummary(impo),
        'Puerto Coronel → Forsac Chillán → Romana Cabrero · Depósito Devolución: Depósito DYCSA Coronel',
      );
      expect(DispatchTramoDisplayFormatter.formatKmLabel(impo.kmEstimados), '274,2 km');
      expect(DispatchTramoDisplayFormatter.formatTollsLabel(impo.peajesEstimados), 'Peajes Est.: \$14.500');
      expect(DispatchTramoDisplayFormatter.formatTariffClp(impo.tarifaFlete), '\$167.100');

      // Filtro sin tildes por planta, depósito, parada o modalidad
      expect(DispatchTramoDisplayFormatter.matchesSearch(impo, 'chillan dycsa'), isTrue);
      expect(DispatchTramoDisplayFormatter.matchesSearch(impo, 'importacion cabrero'), isTrue);
      expect(DispatchTramoDisplayFormatter.matchesSearch(impo, 'antofagasta'), isFalse);

      // Exportación y Carga General preservan ida y vuelta A -> B -> A
      const expo = ContractedRouteTariff(
        id: 'tr-2',
        nombreTramo: 'Retorno San Vicente',
        origen: 'Base Talcahuano',
        clientePlanta: 'Planta CMPC',
        destino: 'Puerto San Vicente',
        tipoOperacion: 'exportacion',
        tarifaFlete: 210000,
      );
      expect(DispatchTramoDisplayFormatter.operationLabel(expo.tipoOperacion), 'Exportación');
      expect(
        DispatchTramoDisplayFormatter.buildFullRouteSummary(expo),
        'Base Talcahuano → Planta CMPC → Puerto San Vicente',
      );
      expect(DispatchTramoDisplayFormatter.formatTollsLabel(expo.peajesEstimados), isNull);
    });

    testWidgets('selector enriquecido evita colisión de label, filtra tramos y autocompleta ruta, paradas, KM decimales, peajes y tarifa sin sugerencia estilo Cotizador', (tester) async {
      tester.view.physicalSize = const Size(1600, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeDb = FakeFirebaseFirestore();
      const tramo1 = ContractedRouteTariff(
        id: 'tr-coronel',
        nombreTramo: 'Puerto Coronel - Chillán',
        origen: 'PUERTO CORONEL',
        clientePlanta: 'FORSAC CHILLAN',
        destino: 'DEPOSITO CORONEL',
        paradasIntermedias: ['ROMANA CABRERO'],
        tipoOperacion: 'importacion',
        tarifaFlete: 167100,
        peajesEstimados: 14500,
        kmEstimados: 274.2,
      );
      const tramo2 = ContractedRouteTariff(
        id: 'tr-svti',
        nombreTramo: 'San Vicente - Los Ángeles',
        origen: 'PUERTO SAN VICENTE',
        clientePlanta: 'CMPC LOS ANGELES',
        destino: 'PUERTO SAN VICENTE',
        tipoOperacion: 'exportacion',
        tarifaFlete: 245000,
        peajesEstimados: 18200,
        kmEstimados: 218.5,
      );
      const client = ClientTariffModel(
        id: 'cli-medlog',
        idEmpresa: empId,
        razonSocial: 'MEDLOG CHILE',
        tramosContratados: [tramo1, tramo2],
      );

      final tracto = VehicleModel(
        id: 'v-1',
        idEmpresa: empId,
        patente: 'ABCD12',
        subtipoVehiculo: 'Tractocamión',
        rendimientoKmPorLitro: 3.0,
        costoMantenimientoPorKm: 100.0,
      );

      await tester.pumpWidget(
        _buildDispatchHarness(
          fakeDb: fakeDb,
          empId: empId,
          vehicles: [tracto],
          drivers: [_driverUser(uid: 'drv-1', empId: empId, nombre: 'Carlos Soto')],
          clients: const [client],
          config: _config(empId),
        ),
      );
      await tester.pumpAndSettle();

      // 0) Verifica que el InputDecorator del selector de tramo mantiene el label flotante arriba sin colisionar
      final tramoDecorator = tester.widget<InputDecorator>(
        find.descendant(
          of: find.byKey(const Key('dispatch_tramo_selector_trigger')),
          matching: find.byType(InputDecorator),
        ),
      );
      expect(tramoDecorator.isEmpty, isFalse);
      expect(tramoDecorator.decoration.floatingLabelBehavior, FloatingLabelBehavior.always);

      // 1) Seleccionar cliente
      await tester.tap(find.text('Ingreso manual'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('MEDLOG CHILE').last);
      await tester.pumpAndSettle();

      // 2) Abrir selector enriquecido de tramos
      await tester.tap(find.byKey(const Key('dispatch_tramo_selector_trigger')));
      await tester.pumpAndSettle();

      // Verifica visibilidad completa sin recortes: nombre, modalidad, ruta + depósito, KM decimal, peajes y tarifa
      expect(find.text('Puerto Coronel - Chillán'), findsOneWidget);
      expect(find.text('Importación'), findsWidgets);
      expect(
        find.text('PUERTO CORONEL → FORSAC CHILLAN → ROMANA CABRERO · Depósito Devolución: DEPOSITO CORONEL'),
        findsOneWidget,
      );
      expect(find.text('274,2 km'), findsOneWidget);
      expect(find.text('Peajes Est.: \$14.500'), findsOneWidget);
      expect(find.text('\$167.100'), findsOneWidget);
      expect(find.text('San Vicente - Los Ángeles'), findsOneWidget);

      // 3) Filtrar por buscador rápido
      await tester.enterText(find.byKey(const Key('dispatch_tramo_search_field')), 'chillan');
      await tester.pumpAndSettle();
      expect(find.text('Puerto Coronel - Chillán'), findsOneWidget);
      expect(find.text('San Vicente - Los Ángeles'), findsNothing);

      // 4) Seleccionar el tramo y verificar autocompletado completo + actualización inmediata de paneles
      await tester.tap(find.byKey(const Key('tramo_option_tr-coronel')));
      await tester.pumpAndSettle();

      expect(find.text('PUERTO CORONEL'), findsWidgets);
      expect(find.text('FORSAC CHILLAN'), findsWidgets);
      expect(find.text('DEPOSITO CORONEL'), findsWidgets);
      expect(find.text('ROMANA CABRERO'), findsWidgets);
      expect(find.text('274,2'), findsOneWidget);
      expect(find.text('14500'), findsOneWidget);
      expect(find.text('167100'), findsOneWidget);

      // Sin panel/botón de sugerencia estilo Cotizador en Despacho Central
      expect(find.text('Aplicar sugerido'), findsNothing);
      expect(find.textContaining('Sugerido:'), findsNothing);

      // Panel derecho Monitoreo y Corredor de Ruta actualizado al instante con decimales
      expect(find.byKey(const Key('corridor_km_summary_text')), findsOneWidget);
      expect(find.text('KM Est.: 274,2 km'), findsOneWidget);
      expect(find.text('Peajes: \$14.500'), findsOneWidget);

      // Rentabilidad Proyectada refleja Ingreso Flete de $167.100 sin reemplazos de tarifa
      final centerList = find.ancestor(
        of: find.text('Nueva Asignación de Servicio'),
        matching: find.byType(ListView),
      ).first;
      await tester.drag(centerList, const Offset(0, -450));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dispatch_profitability_card')), findsOneWidget);
      expect(find.text('\$167.100'), findsWidgets);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 2. ESTIMACIÓN DE PEAJES + CORREDOR + RENTABILIDAD EN VIVO
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4.2 — Estimación de peajes desde infraestructura vial y rentabilidad en vivo', () {
    test('estima plazas en corredor ida y vuelta, desempata casetas paralelas y diferencia camion_2_ejes vs camion_mas_2_ejes', () {
      final peajeBidireccional = PuntoInfraestructuraModel(
        id: 'pj-agua-amarilla',
        nombre: 'Peaje Agua Amarilla',
        tipo: TipoPuntoInfraestructura.peaje,
        subtipo: 'Troncal',
        ruta: 'Autopista del Itata',
        lat: -36.7000,
        lng: -72.6000,
        radioMetros: 60.0,
        sentido: 'Bidireccional',
        tarifaCamionSimple: 6800,
        tarifaCamionPesado: 14800,
        admiteTag: true,
        creadoPor: 'seed',
        createdAt: DateTime(2026, 1, 1),
      );
      final peajeSoloSur = PuntoInfraestructuraModel(
        id: 'pj-sur',
        nombre: 'Peaje Lateral Sur',
        tipo: TipoPuntoInfraestructura.peaje,
        subtipo: 'Lateral',
        ruta: 'Ruta 5',
        lat: -36.7005,
        lng: -72.6005,
        radioMetros: 30.0,
        sentido: 'Norte-Sur',
        tarifaCamionSimple: 2000,
        tarifaCamionPesado: 4000,
        creadoPor: 'seed',
        createdAt: DateTime(2026, 1, 1),
      );

      // Corredor vial ida y vuelta: (-36.80, -72.90) -> (-36.70, -72.60) -> (-36.60, -72.10) -> regreso
      const roadPolyline = [
        LatLng(-36.8000, -72.9000),
        LatLng(-36.7000, -72.6000), // pasa exacto por Agua Amarilla (ida)
        LatLng(-36.6000, -72.1000),
        LatLng(-36.7000, -72.6000), // pasa nuevamente (vuelta, > 40 km después)
        LatLng(-36.8000, -72.9000),
      ];

      // 1) Sin polilínea vial real -> 0 falsos positivos
      final noRoad = DispatchTollEstimatorService.estimateAlongCorridor(
        polyline: roadPolyline,
        tollPlazas: [peajeBidireccional, peajeSoloSur],
        isRealRoadPolyline: false,
      );
      expect(noRoad.hasTolls, isFalse);
      expect(noRoad.totalEstimado, 0.0);

      // 2) Camión > 2 ejes (Tractocamión): 2 pasos por Agua Amarilla = $29.600 (descarta lateral más lejano)
      final tracto = VehicleModel(
        id: 'v-pesado',
        idEmpresa: empId,
        patente: 'PESA01',
        categoriaPeaje: 'camion_mas_2_ejes',
      );
      final heavyEst = DispatchTollEstimatorService.estimateAlongCorridor(
        polyline: roadPolyline,
        tollPlazas: [peajeBidireccional, peajeSoloSur],
        vehicle: tracto,
        isRealRoadPolyline: true,
      );
      expect(heavyEst.passes.length, 2);
      expect(heavyEst.grouped.length, 1);
      expect(heavyEst.grouped.first.passCount, 2);
      expect(heavyEst.totalEstimado, 29600.0);

      // 3) Camión 2 ejes (Rígido / 3/4): aplica tarifaCamionSimple ($6.800 x 2 = $13.600)
      final rigido2Ejes = VehicleModel(
        id: 'v-simple',
        idEmpresa: empId,
        patente: 'RIGI02',
        subtipoVehiculo: 'Camión Rígido',
        categoriaPeaje: 'camion_2_ejes',
      );
      final lightEst = DispatchTollEstimatorService.estimateAlongCorridor(
        polyline: roadPolyline,
        tollPlazas: [peajeBidireccional],
        vehicle: rigido2Ejes,
        isRealRoadPolyline: true,
      );
      expect(lightEst.totalEstimado, 13600.0);
    });

    testWidgets('calcula peajes del corredor desde infraestructura_vial, muestra plazas en Monitoreo y actualiza Rentabilidad en vivo', (tester) async {
      tester.view.physicalSize = const Size(1600, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeDb = FakeFirebaseFirestore();
      // Ruta oficial con geometría real entre PUERTO CORONEL y FORSAC CHILLAN
      await fakeDb.collection('rutas_oficiales').doc('r-coronel-chillan').set({
        'idEmpresa': empId,
        'originName': 'PUERTO CORONEL',
        'destinationName': 'FORSAC CHILLAN',
        'distanceKm': 137.1,
        'durationMinutes': 125.0,
        'points': [
          {'lat': -37.0258, 'lng': -73.1492},
          {'lat': -36.7500, 'lng': -72.6000},
          {'lat': -36.5809, 'lng': -72.1023},
        ],
      });
      // Plaza de peaje activa sobre el corredor
      await fakeDb.collection('infraestructura_vial').doc('pj-agua-amarilla').set({
        'nombre': 'Peaje Agua Amarilla',
        'tipo': 'peaje',
        'subtipo': 'Troncal',
        'ruta': 'Autopista del Itata',
        'lat': -36.7500,
        'lng': -72.6000,
        'radioMetros': 60.0,
        'sentido': 'Bidireccional',
        'tarifaCamionSimple': 6800.0,
        'tarifaCamionPesado': 14800.0,
        'admiteTag': true,
        'activo': true,
        'creadoPor': 'seed',
        'createdAt': '2026-01-01T00:00:00.000Z',
      });

      final tracto = VehicleModel(
        id: 'v-1',
        idEmpresa: empId,
        patente: 'ABCD12',
        subtipoVehiculo: 'Tractocamión',
        categoriaPeaje: 'camion_mas_2_ejes',
        rendimientoKmPorLitro: 3.0,
        costoMantenimientoPorKm: 100.0,
      );

      await tester.pumpWidget(
        _buildDispatchHarness(
          fakeDb: fakeDb,
          empId: empId,
          vehicles: [tracto],
          drivers: [_driverUser(uid: 'drv-1', empId: empId, nombre: 'Luis Vega')],
          clients: const [],
          config: _config(empId),
        ),
      );
      await tester.pumpAndSettle();

      // Ingresar ruta ida y vuelta A -> B -> A usando la ruta oficial cargada
      await tester.enterText(find.widgetWithText(TextField, 'Puerto / Retiro Cargado'), 'PUERTO CORONEL');
      await tester.enterText(find.widgetWithText(TextField, 'Cliente / Planta Descarga *'), 'FORSAC CHILLAN');
      await tester.enterText(find.widgetWithText(TextField, 'Depósito Devolución Vacío *'), 'PUERTO CORONEL');
      await tester.pumpAndSettle();

      // Recalcular KM -> calcula 274,2 km (137.1 x 2), Tiempo Aprox. y detecta Peaje Agua Amarilla x2 = $29.600
      final recalcBtn = find.text('Recalcular KM');
      await tester.ensureVisible(recalcBtn);
      await tester.tap(recalcBtn);
      await tester.pumpAndSettle();

      final kmField = find.widgetWithText(TextField, 'KM Estimados');
      final peajesField = find.widgetWithText(TextField, 'Peajes Est. (\$)');
      expect(tester.widget<TextField>(kmField).controller!.text, '274,2');
      expect(tester.widget<TextField>(peajesField).controller!.text, '29600');

      // Panel Monitoreo y Corredor de Ruta muestra el resumen compacto de plazas de peaje detectadas
      expect(find.byKey(const Key('corridor_detected_tolls_panel')), findsOneWidget);
      expect(find.textContaining('Plazas de peaje detectadas (2)'), findsOneWidget);
      expect(find.textContaining('Peaje Agua Amarilla ×2 · \$29.600 · TAG'), findsOneWidget);

      // Edición manual libre de tarifa y peajes actualiza Rentabilidad Proyectada al instante
      await tester.enterText(find.widgetWithText(TextField, 'Tarifa Flete (\$) *'), '300000');
      await tester.enterText(peajesField, '18000');
      await tester.pumpAndSettle();

      expect(tester.widget<TextField>(peajesField).controller!.text, '18000');
      expect(find.text('Peajes: \$18.000'), findsOneWidget);
      expect(find.text('-\$18.000'), findsOneWidget);
      expect(find.text('Aplicar sugerido'), findsNothing);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 3. ALINEACIÓN BLOQUE 3B: UNIDAD MOTORIZADA * (SUBTIPOS + 0 SEMIRREMOLQUES)
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4.3 — Unidad Motorizada * y filtrado estricto (Bloque 3B)', () {
    test('DispatchAvailabilityService.evaluateFleet lista solo unidades motorizadas activas y excluye semirremolques y bajas', () {
      final vehicles = [
        VehicleModel(id: '1', idEmpresa: empId, patente: 'TRAC01', subtipoVehiculo: 'Tractocamión'),
        VehicleModel(id: '2', idEmpresa: empId, patente: 'RIGI02', subtipoVehiculo: 'Camión Rígido'),
        VehicleModel(id: '3', idEmpresa: empId, patente: 'TRES03', subtipoVehiculo: 'Camión 3/4'),
        VehicleModel(id: '4', idEmpresa: empId, patente: 'FURG04', subtipoVehiculo: 'Furgón / Van Carga'),
        VehicleModel(id: '5', idEmpresa: empId, patente: 'CAMI05', subtipoVehiculo: 'Camioneta / Escolta'),
        VehicleModel(id: '6', idEmpresa: empId, patente: 'RAMP99', tipoUnidad: 'semirremolque', subtipoRampla: 'Portacontenedor'),
        VehicleModel(id: '7', idEmpresa: empId, patente: 'BAJA88', subtipoVehiculo: 'Tractocamión', estadoCicloVida: 'BAJA'),
        VehicleModel(id: '8', idEmpresa: empId, patente: 'FUER77', subtipoVehiculo: 'Camión Rígido', estadoOperativo: 'fuera_servicio'),
      ];

      final fleet = DispatchAvailabilityService.evaluateFleet(
        vehicles: vehicles,
        trips: const [],
      );

      final plates = fleet.map((f) => f.vehicle.patente).toSet();
      expect(plates, {'TRAC01', 'RIGI02', 'TRES03', 'FURG04', 'CAMI05'});
      expect(plates.contains('RAMP99'), isFalse);
      expect(plates.contains('BAJA88'), isFalse);
      expect(plates.contains('FUER77'), isFalse);

      expect(VehicleSpecCatalog.shortMotorizedSubtypeLabel('Tractocamión'), 'Tracto');
      expect(VehicleSpecCatalog.shortMotorizedSubtypeLabel('Camión Rígido'), 'Rígido');
      expect(VehicleSpecCatalog.shortMotorizedSubtypeLabel('Camión 3/4'), '3/4');
      expect(VehicleSpecCatalog.shortMotorizedSubtypeLabel('Furgón / Van Carga'), 'Furgón');
      expect(VehicleSpecCatalog.shortMotorizedSubtypeLabel('Camioneta / Escolta'), 'Camioneta');
    });

    testWidgets('Despacho Central muestra "Unidad Motorizada *" con subtipos reales y jamás lista semirremolques ni bajas', (tester) async {
      tester.view.physicalSize = const Size(1600, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeDb = FakeFirebaseFirestore();
      final vehicles = [
        VehicleModel(id: '1', idEmpresa: empId, patente: 'TRAC01', subtipoVehiculo: 'Tractocamión'),
        VehicleModel(id: '2', idEmpresa: empId, patente: 'RIGI02', subtipoVehiculo: 'Camión Rígido'),
        VehicleModel(id: '3', idEmpresa: empId, patente: 'TRES03', subtipoVehiculo: 'Camión 3/4'),
        VehicleModel(id: '4', idEmpresa: empId, patente: 'FURG04', subtipoVehiculo: 'Furgón / Van Carga'),
        VehicleModel(id: '5', idEmpresa: empId, patente: 'CAMI05', subtipoVehiculo: 'Camioneta / Escolta'),
        VehicleModel(id: '6', idEmpresa: empId, patente: 'RAMP99', tipoUnidad: 'semirremolque', subtipoRampla: 'Portacontenedor'),
        VehicleModel(id: '7', idEmpresa: empId, patente: 'BAJA88', subtipoVehiculo: 'Tractocamión', estadoCicloVida: 'BAJA'),
      ];

      await tester.pumpWidget(
        _buildDispatchHarness(
          fakeDb: fakeDb,
          empId: empId,
          vehicles: vehicles,
          drivers: [_driverUser(uid: 'drv-1', empId: empId, nombre: 'Ana Rojas')],
          clients: const [],
          config: _config(empId),
        ),
      );
      await tester.pumpAndSettle();

      // Etiqueta actualizada a "Unidad Motorizada *"
      expect(find.text('Unidad Motorizada *'), findsOneWidget);
      expect(find.text('Unidad Asignada (Tracto) *'), findsNothing);

      // Abrir dropdown de Unidad Motorizada *
      final unitDropdown = find.byKey(const Key('tractor_dd_0'));
      await tester.ensureVisible(unitDropdown);
      await tester.tap(unitDropdown);
      await tester.pumpAndSettle();

      expect(find.text('TRAC01 · Tracto'), findsOneWidget);
      expect(find.text('RIGI02 · Rígido'), findsOneWidget);
      expect(find.text('TRES03 · 3/4'), findsOneWidget);
      expect(find.text('FURG04 · Furgón'), findsOneWidget);
      expect(find.text('CAMI05 · Camioneta'), findsOneWidget);

      // Jamás aparecen semirremolques ni unidades dadas de baja en Unidad Motorizada *
      expect(find.textContaining('RAMP99 ·'), findsNothing);
      expect(find.textContaining('BAJA88'), findsNothing);
    });
  });
}
