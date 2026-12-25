import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/core/utils/chilean_financial_calculator.dart';
import 'package:bitacora/features/admin/domain/models/client_tariff_model.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/models/infraestructura_vial_model.dart';
import 'package:bitacora/features/admin/domain/services/dispatch_availability_service.dart';
import 'package:bitacora/features/admin/domain/services/dispatch_pricing_service.dart';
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

    testWidgets('selector enriquecido filtra tramos y al elegir autocompleta ruta, paradas, KM decimales, peajes, tarifa y paneles en vivo', (tester) async {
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

      // Panel derecho Monitoreo y Corredor de Ruta actualizado al instante con decimales
      expect(find.byKey(const Key('corridor_km_summary_text')), findsOneWidget);
      expect(find.text('KM Est.: 274,2 km'), findsOneWidget);
      expect(find.text('Peajes: \$14.500'), findsOneWidget);

      // Rentabilidad Proyectada refleja Ingreso Flete de $167.100 (desplazar ListView central si queda bajo el pliegue)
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
  // 2. MOTOR DE SUGERENCIA DE VALOR (PARIDAD COTIZADOR + ALERTA + 1 CLIC)
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4.2 — Motor de Sugerencia de Valor (API-First + Paridad Cotizador)', () {
    test('mantiene paridad matemática 100% con ChileanFinancialCalculator.calculateTripQuote', () {
      final config = _config(empId);
      final driver = _driverUser(
        uid: 'drv-1',
        empId: empId,
        nombre: 'Pedro López',
        tipoComision: 'porcentaje_personalizado',
        porcentajeComisionPersonalizado: 8.5,
      );
      final vehicle = VehicleModel(
        id: 'veh-1',
        idEmpresa: empId,
        patente: 'BBCC12',
        rendimientoKmPorLitro: 2.8,
        costoMantenimientoPorKm: 120.0,
      );
      final refDate = DateTime(2026, 6, 15);

      // A) Paridad en modo Despacho Central (margen de contribución directo: diasViaje = 0)
      final quoteDirect = ChileanFinancialCalculator.calculateTripQuote(
        driver: driver,
        vehicle: vehicle,
        config: config,
        kmPosicionamiento: 0,
        kmRuta: 274.2,
        tarifaPropuesta: 260000,
        precioDieselNeto: 910,
        peajes: 14500,
        viaticoManual: 0,
        diasViaje: 0,
        margenObjetivo: 25.0,
        customUtmValue: 68000,
        periodDate: refDate,
      );
      final dispatchDirect = DispatchPricingService.calculate(
        config: config,
        selectedVehicle: vehicle,
        fleetVehicles: [vehicle],
        selectedDriver: driver,
        kmEstimados: 274.2,
        peajesEstimados: 14500,
        precioDieselNeto: 910,
        tarifaIngresada: 260000,
        margenObjetivoPct: 25.0,
        customUtmValue: 68000,
        periodDate: refDate,
      );

      expect(dispatchDirect.dieselEfectivo, closeTo(quoteDirect['costoEfectivoCombustible']!, 0.01));
      expect(dispatchDirect.desgasteFlota, closeTo(quoteDirect['mantenimiento']!, 0.01));
      expect(dispatchDirect.comisionChofer, closeTo(quoteDirect['comision']!, 0.01));
      expect(dispatchDirect.costoDirectoTotal, closeTo(quoteDirect['costoNetoTotal']!, 0.01));
      expect(dispatchDirect.margenNeto, closeTo(quoteDirect['utilidadNeta']!, 0.01));
      expect(dispatchDirect.tarifaSugeridaPorCostos, closeTo(quoteDirect['tarifaMinimaSugerida']!, 0.01));
      expect(dispatchDirect.tarifaSugerida, closeTo(quoteDirect['tarifaMinimaSugerida']!, 0.01));
      expect(dispatchDirect.margenPctEnSugerida, closeTo(25.0, 0.01));

      // B) Paridad completa con Cotizador incluyendo diasViaje = 1 y viático
      final quoteFull = ChileanFinancialCalculator.calculateTripQuote(
        driver: driver,
        vehicle: vehicle,
        config: config,
        kmPosicionamiento: 0,
        kmRuta: 274.2,
        tarifaPropuesta: 320000,
        precioDieselNeto: 910,
        peajes: 14500,
        viaticoManual: 20000,
        diasViaje: 1,
        margenObjetivo: 25.0,
        customUtmValue: 68000,
        periodDate: refDate,
      );
      final dispatchFull = DispatchPricingService.calculate(
        config: config,
        selectedVehicle: vehicle,
        fleetVehicles: [vehicle],
        selectedDriver: driver,
        kmEstimados: 274.2,
        peajesEstimados: 14500,
        precioDieselNeto: 910,
        tarifaIngresada: 320000,
        margenObjetivoPct: 25.0,
        viaticoManual: 20000,
        diasViaje: 1,
        customUtmValue: 68000,
        periodDate: refDate,
      );

      expect(dispatchFull.costoFijoChofer, closeTo(quoteFull['costoFijoChofer']!, 0.01));
      expect(dispatchFull.costoDirectoTotal, closeTo(quoteFull['costoNetoTotal']!, 0.01));
      expect(dispatchFull.tarifaSugeridaPorCostos, closeTo(quoteFull['tarifaMinimaSugerida']!, 0.01));
    });

    test('usa promedio de flota motorizada activa cuando no se ha elegido unidad (excluyendo semirremolques y bajas)', () {
      final config = _config(empId);
      final tractoA = VehicleModel(
        id: 'v-a',
        idEmpresa: empId,
        patente: 'TRAC01',
        rendimientoKmPorLitro: 2.0,
        costoMantenimientoPorKm: 100.0,
      );
      final rigidoB = VehicleModel(
        id: 'v-b',
        idEmpresa: empId,
        patente: 'RIGI02',
        subtipoVehiculo: 'Camión Rígido',
        rendimientoKmPorLitro: 4.0,
        costoMantenimientoPorKm: 60.0,
      );
      final ramplaIgnorada = VehicleModel(
        id: 'r-1',
        idEmpresa: empId,
        patente: 'RAMP01',
        tipoUnidad: 'semirremolque',
        rendimientoKmPorLitro: 12.0,
        costoMantenimientoPorKm: 10.0,
      );
      final unidadBajaIgnorada = VehicleModel(
        id: 'v-old',
        idEmpresa: empId,
        patente: 'OLD999',
        estadoCicloVida: 'BAJA',
        rendimientoKmPorLitro: 10.0,
        costoMantenimientoPorKm: 10.0,
      );

      final res = DispatchPricingService.calculate(
        config: config,
        selectedVehicle: null,
        fleetVehicles: [tractoA, rigidoB, ramplaIgnorada, unidadBajaIgnorada],
        selectedDriver: null,
        kmEstimados: 300.0,
        peajesEstimados: 15000.0,
        tarifaIngresada: 0.0,
      );

      expect(res.usaPromedioFlota, isTrue);
      // Promedio solo de tractoA (2.0) y rigidoB (4.0) => 3.0 km/L; desgaste (100+60)/2 => 80 $/km
      expect(res.rendimientoKmPorLitro, closeTo(3.0, 0.001));
      expect(res.costoMantenimientoPorKm, closeTo(80.0, 0.001));
      expect(res.desgasteFlota, closeTo(24000.0, 0.01));
      expect(res.hasSuggestion, isTrue);
    });

    test('detecta referencia complementaria histórica/tarifario y levanta alerta cuando la tarifa queda bajo equilibrio', () {
      final config = _config(empId);
      final histTrip = TripModel(
        id: 't-hist-1',
        idEmpresa: empId,
        idChofer: 'drv-1',
        idJornada: 'j-1',
        origin: 'PUERTO CORONEL',
        client: 'FORSAC CHILLAN',
        mandante: 'MEDLOG',
        destination: 'PUERTO CORONEL',
        status: 'Finalizado',
        startDate: DateTime(2026, 6, 1),
        cargoType: 'completo',
        value: 245000,
        billingType: 'OS',
        comments: '',
      );

      final resNegativo = DispatchPricingService.calculate(
        config: config,
        selectedVehicle: VehicleModel(
          id: 'v-1',
          idEmpresa: empId,
          patente: 'TRAC01',
          rendimientoKmPorLitro: 2.5,
          costoMantenimientoPorKm: 120.0,
        ),
        fleetVehicles: const [],
        kmEstimados: 274.2,
        peajesEstimados: 14500.0,
        tarifaIngresada: 100000.0, // Muy bajo el costo directo (~$148k)
        historicalTrips: [histTrip],
        mandante: 'MEDLOG',
        origin: 'PUERTO CORONEL',
        clientPlanta: 'FORSAC CHILLAN',
        destination: 'PUERTO CORONEL',
      );

      expect(resNegativo.alertLevel, DispatchMarginAlertLevel.negative);
      expect(resNegativo.hasNegativeMargin, isTrue);
      expect(resNegativo.isBelowBreakEven, isTrue);
      expect(resNegativo.alertMessage, contains('Bajo punto de equilibrio'));
      expect(resNegativo.reference, isNotNull);
      expect(resNegativo.reference!.source, 'Histórico');
      expect(resNegativo.reference!.amount, 245000.0);

      // Si tarifa aplicada es igual a tarifaSugerida, no hay alerta
      final resOk = DispatchPricingService.calculate(
        config: config,
        selectedVehicle: VehicleModel(
          id: 'v-1',
          idEmpresa: empId,
          patente: 'TRAC01',
          rendimientoKmPorLitro: 2.5,
          costoMantenimientoPorKm: 120.0,
        ),
        fleetVehicles: const [],
        kmEstimados: 274.2,
        peajesEstimados: 14500.0,
        tarifaIngresada: resNegativo.tarifaSugerida,
      );
      expect(resOk.alertLevel, DispatchMarginAlertLevel.none);
      expect(resOk.isHealthyMargin, isTrue);
      expect(resOk.margenPorcentaje, closeTo(25.0, 0.1));
    });

    testWidgets('muestra alerta de margen negativo, nunca sobrescribe tarifa manual y "Aplicar sugerido" la aplica en 1 clic', (tester) async {
      tester.view.physicalSize = const Size(1600, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeDb = FakeFirebaseFirestore();
      final vehicle = VehicleModel(
        id: 'v-1',
        idEmpresa: empId,
        patente: 'ABCD12',
        rendimientoKmPorLitro: 2.5,
        costoMantenimientoPorKm: 120.0,
      );

      await tester.pumpWidget(
        _buildDispatchHarness(
          fakeDb: fakeDb,
          empId: empId,
          vehicles: [vehicle],
          drivers: [_driverUser(uid: 'drv-1', empId: empId, nombre: 'Juan Pérez')],
          clients: const [],
          config: _config(empId),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Ingresar tarifa manual baja ($100.000) y KM decimales (274,2)
      final tarifaField = find.widgetWithText(TextField, 'Tarifa Flete (\$) *');
      final kmField = find.widgetWithText(TextField, 'KM Estimados');
      final peajesField = find.widgetWithText(TextField, 'Peajes Est. (\$)');

      await tester.enterText(tarifaField, '100000');
      await tester.enterText(kmField, '274,2');
      await tester.enterText(peajesField, '14500');
      await tester.pumpAndSettle();

      // Jamás sobrescribe la tarifa manual ingresada al cambiar KM o peajes
      expect(tester.widget<TextField>(tarifaField).controller!.text, '100000');

      // Muestra panel de sugerencia + alerta de margen negativo / bajo equilibrio
      expect(find.byKey(const Key('dispatch_tariff_suggestion_panel')), findsOneWidget);
      expect(find.byKey(const Key('dispatch_suggested_tariff_text')), findsOneWidget);
      expect(find.byKey(const Key('dispatch_margin_alert_banner')), findsOneWidget);
      expect(find.textContaining('Bajo punto de equilibrio'), findsOneWidget);

      // Al modificar peajes nuevamente, sigue sin pisar la tarifa manual
      await tester.enterText(peajesField, '20000');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(tarifaField).controller!.text, '100000');

      // 2) Presionar "Aplicar sugerido" (1 clic) -> aplica sugerencia exacta y desaparece la alerta
      final expected = DispatchPricingService.calculate(
        config: _config(empId),
        selectedVehicle: null,
        fleetVehicles: [vehicle],
        kmEstimados: 274.2,
        peajesEstimados: 20000.0,
        precioDieselNeto: 900.0,
        tarifaIngresada: 100000.0,
      );

      final applyBtn = find.byKey(const Key('dispatch_apply_suggested_tariff_btn'));
      await tester.ensureVisible(applyBtn);
      await tester.tap(applyBtn);
      await tester.pumpAndSettle();

      expect(
        tester.widget<TextField>(tarifaField).controller!.text,
        expected.tarifaSugeridaClp.toString(),
      );
      expect(find.byKey(const Key('dispatch_margin_alert_banner')), findsNothing);
      final marginWidget = tester.widget<Text>(
        find.byKey(const Key('dispatch_profitability_margin_text')),
      );
      expect(marginWidget.data, contains('(25.0%)'));
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 3. ESTIMACIÓN DE PEAJES + CORREDOR + RENTABILIDAD EN VIVO
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4.3 — Estimación de peajes desde infraestructura vial y paridad Web', () {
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

      // Edición manual libre de peajes actualiza Rentabilidad Proyectada al instante sin romperse
      await tester.enterText(find.widgetWithText(TextField, 'Tarifa Flete (\$) *'), '300000');
      await tester.enterText(peajesField, '18000');
      await tester.pumpAndSettle();

      expect(tester.widget<TextField>(peajesField).controller!.text, '18000');
      expect(find.text('Peajes: \$18.000'), findsOneWidget);
      // En Rentabilidad Proyectada refleja -$18.000 en Peajes
      expect(find.text('-\$18.000'), findsOneWidget);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 4. ALINEACIÓN BLOQUE 3B: UNIDAD MOTORIZADA * (SUBTIPOS + 0 SEMIRREMOLQUES)
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4.4 — Unidad Motorizada * y filtrado estricto (Bloque 3B)', () {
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
