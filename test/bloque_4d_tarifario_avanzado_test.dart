import 'dart:convert';
import 'dart:io';

import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/features/admin/domain/models/client_tariff_model.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/services/modogps_service.dart';
import 'package:bitacora/features/admin/domain/services/route_tariff_capture_service.dart';
import 'package:bitacora/features/admin/domain/services/tariff_commercial_rules_service.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/admin/presentation/views/dispatch_central_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/clientes_tarifario_view.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/shift_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

UserModel _adminUser(String empId) => UserModel(
      uid: 'adm-4d',
      idEmpresa: empId,
      email: 'admin@heirlog.cl',
      nombre: 'Admin 4D',
      rol: 'ADMIN',
      activo: true,
      estadoLaboral: 'activo',
    );

TripModel _trip({
  required String id,
  required String empId,
  required String mandante,
  required String client,
  required String origin,
  required String destination,
  String? puntoDescarga,
  String tipoOperacion = TripModel.opImportacion,
  String status = 'Finalizado',
  double value = 350000,
  double? totalKm,
  DateTime? startDate,
  List<String>? paradasIntermedias,
}) =>
    TripModel(
      id: id,
      idEmpresa: empId,
      idChofer: 'ch-1',
      idJornada: 'jor-1',
      origin: origin,
      destination: destination,
      puntoDescarga: puntoDescarga ?? destination,
      status: status,
      startDate: startDate ?? DateTime(2026, 12, 10, 8, 0),
      cargoType: 'completo',
      client: client,
      mandante: mandante,
      value: value,
      tarifaFlete: value,
      billingType: TripModel.billingTypeOs,
      comments: '',
      totalKm: totalKm,
      tipoOperacion: tipoOperacion,
      paradasIntermedias: paradasIntermedias,
    );

ExpenseModel _tollExpense({
  required String id,
  required String empId,
  required String tripId,
  required double amount,
  String plaza = 'Peaje Chivilingo',
}) =>
    ExpenseModel(
      id: id,
      idEmpresa: empId,
      idChofer: 'ch-1',
      idJornada: 'jor-1',
      tripId: tripId,
      amount: amount,
      type: 'Peaje',
      date: DateTime(2026, 12, 10, 10, 0),
      description: 'Peaje: $plaza',
      status: 'Pagado',
      isExento: true,
      tipoDocumento: ExpenseModel.docComprobantePeaje,
    );

void main() {
  const empId = 'emp-bloque4d';

  setUpAll(() async {
    await initializeDateFormatting('es_CL', null);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 1. MODELOS ADITIVOS, RETROCOMPATIBILIDAD Y TOPE DE KEYS EN FIRESTORE RULES
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4D.1 — Modelos aditivos y retrocompatibilidad', () {
    test('ClientTariffModel legacy resuelve effectiveGlobalConditions y toMap <= 25 keys', () {
      final legacy = ClientTariffModel.fromMap({
        'idEmpresa': empId,
        'razonSocial': 'CMPC Celulosa',
        'aplicaSobreestadia': true,
        'horasLibresSobreestadia': 3.5,
        'valorHoraSobreestadia': 28000,
        'plazoPagoDias': 30,
      }, 'cli-legacy');

      final cond = legacy.effectiveGlobalConditions;
      expect(cond.isClp, isTrue);
      expect(cond.horasLibresSobreEstadia, 3.5);
      expect(cond.sobreEstadiaValor, 28000);
      expect(cond.falsoPosicionamientoValor, 0);
      expect(cond.falsoFleteValor, 0);

      final modern = legacy.copyWith(
        condicionesComerciales: const TariffCommercialConditions(
          tipoCalculo: TariffCommercialConditions.modoPorcentaje,
          horasLibresSobreEstadia: 2.0,
          sobreEstadiaValor: 10.0,
          falsoPosicionamientoValor: 35.0,
          falsoFleteValor: 50.0,
        ),
      );
      final map = modern.toMap();
      // firestore.rules exige `request.resource.data.keys().size() <= 25`
      expect(map.keys.length, lessThanOrEqualTo(15));
      expect(map.keys.length, lessThanOrEqualTo(25));

      final roundTrip = ClientTariffModel.fromMap(map, 'cli-legacy');
      expect(roundTrip.condicionesComerciales, modern.condicionesComerciales);
      expect(roundTrip.effectiveGlobalConditions.isPorcentaje, isTrue);
      expect(roundTrip.effectiveGlobalConditions.falsoFleteValor, 50.0);
    });

    test('ContractedRouteTariff preserva paradasIntermedias y condicionesComercialesOverride', () {
      const tramo = ContractedRouteTariff(
        id: 'tr-1',
        nombreTramo: 'Coronel → Chillán',
        origen: 'Puerto Coronel',
        clientePlanta: 'Forsac Chillán',
        destino: 'Depósito San Vicente',
        paradasIntermedias: ['Romana Cabrero', 'Bodega Los Ángeles'],
        tipoOperacion: 'importacion',
        tarifaFlete: 380000,
        peajesEstimados: 16400,
        kmEstimados: 274.2,
        condicionesComercialesOverride: TariffCommercialConditions(
          tipoCalculo: TariffCommercialConditions.modoPorcentaje,
          horasLibresSobreEstadia: 1.5,
          sobreEstadiaValor: 8.0,
          falsoPosicionamientoValor: 40.0,
          falsoFleteValor: 60.0,
        ),
      );

      final roundTrip = ContractedRouteTariff.fromMap(tramo.toMap());
      expect(roundTrip.paradasIntermedias, ['Romana Cabrero', 'Bodega Los Ángeles']);
      expect(roundTrip.kmEstimados, 274.2);
      expect(roundTrip.condicionesComercialesOverride?.isPorcentaje, isTrue);
      expect(roundTrip.condicionesComercialesOverride?.falsoPosicionamientoValor, 40.0);

      final cleared = roundTrip.copyWith(clearCondicionesComercialesOverride: true);
      expect(cleared.condicionesComercialesOverride, isNull);
      expect(cleared.toMap().containsKey('condicionesComercialesOverride'), isFalse);
      expect(cleared.paradasIntermedias, ['Romana Cabrero', 'Bodega Los Ángeles']);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 2. REGLAS COMERCIALES: HERENCIA SIN DOBLE COBRO, FALSOS Y ANTI DOBLE %
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4D.2 — TariffCommercialRulesService (Global vs. Tramo sin doble %)', () {
    const clientGlobalClp = ClientTariffModel(
      id: 'cli-1',
      idEmpresa: empId,
      razonSocial: 'Medlog Chile',
      aplicaSobreestadia: true,
      horasLibresSobreestadia: 2.0,
      valorHoraSobreestadia: 25000,
      condicionesComerciales: TariffCommercialConditions(
        tipoCalculo: TariffCommercialConditions.modoClp,
        horasLibresSobreEstadia: 2.0,
        sobreEstadiaValor: 25000,
        falsoPosicionamientoValor: 90000,
        falsoFleteValor: 150000,
      ),
    );

    const tramoConOverridePct = ContractedRouteTariff(
      id: 'tr-ov',
      nombreTramo: 'Coronel → Planta Sur',
      origen: 'Puerto Coronel',
      clientePlanta: 'Planta Sur',
      destino: 'San Vicente',
      tarifaFlete: 400000,
      peajesEstimados: 22000, // Jamás entra en la base de %
      condicionesComercialesOverride: TariffCommercialConditions(
        tipoCalculo: TariffCommercialConditions.modoPorcentaje,
        horasLibresSobreEstadia: 3.0,
        sobreEstadiaValor: 5.0, // 5% de 400.000 = $20.000/h
        falsoPosicionamientoValor: 30.0, // 30% de 400.000 = $120.000 (reemplaza flete)
        falsoFleteValor: 50.0, // 50% de 400.000 = $200.000 (reemplaza flete)
      ),
    );

    const tramoSinOverride = ContractedRouteTariff(
      id: 'tr-inherit',
      nombreTramo: 'Coronel → Planta Norte',
      origen: 'Puerto Coronel',
      clientePlanta: 'Planta Norte',
      destino: 'San Vicente',
      tarifaFlete: 400000,
    );

    test('Sin override de tramo hereda regla global CLP sin distorsión', () {
      final resolved = TariffCommercialRulesService.resolveEffectiveConditions(
        client: clientGlobalClp,
        tramo: tramoSinOverride,
      );
      expect(resolved.isTramoOverride, isFalse);

      final se = TariffCommercialRulesService.calculateSobreEstadia(
        tarifaFleteBase: 400000,
        horasEsperaTotales: 5.0,
        client: clientGlobalClp,
        tramo: tramoSinOverride,
      );
      expect(se.horasLibres, 2.0);
      expect(se.horasFacturables, 3.0);
      expect(se.montoPorHoraClp, 25000);
      expect(se.totalClp, 75000);

      // Falso Posicionamiento reemplaza el flete normal (90.000, jamás 400.000 + 90.000)
      final finalFp = TariffCommercialRulesService.calculateFinalNetFreight(
        tarifaFleteBase: 400000,
        scenario: CommercialTariffScenario.falsoPosicionamiento,
        client: clientGlobalClp,
        tramo: tramoSinOverride,
      );
      expect(finalFp, 90000);
    });

    test('Override del tramo reemplaza por completo la regla global (jamás suma) y aplica % una sola vez sobre Tarifa Flete base', () {
      final resolved = TariffCommercialRulesService.resolveEffectiveConditions(
        client: clientGlobalClp,
        tramo: tramoConOverridePct,
      );
      expect(resolved.isTramoOverride, isTrue);
      expect(resolved.conditions.isPorcentaje, isTrue);

      // 5h totales - 3h libres del override = 2h facturables * (5% de 400.000 = 20.000) = 40.000
      // Jamás suma los $25.000/h globales ni incluye los $22.000 de peajes en la base del %.
      final se = TariffCommercialRulesService.calculateSobreEstadia(
        tarifaFleteBase: tramoConOverridePct.tarifaFlete,
        horasEsperaTotales: 5.0,
        client: clientGlobalClp,
        tramo: tramoConOverridePct,
      );
      expect(se.isTramoOverride, isTrue);
      expect(se.horasLibres, 3.0);
      expect(se.horasFacturables, 2.0);
      expect(se.montoPorHoraClp, 20000);
      expect(se.totalClp, 40000);

      // Falso Posicionamiento: 30% de 400.000 = 120.000 (reemplaza 400.000, NO suma $90.000 global ni $400.000)
      final fp = TariffCommercialRulesService.calculateFalsoPosicionamiento(
        tarifaFleteBase: tramoConOverridePct.tarifaFlete,
        client: clientGlobalClp,
        tramo: tramoConOverridePct,
      );
      expect(fp.replacesBaseFreight, isTrue);
      expect(fp.tarifaReemplazoClp, 120000);

      // Falso Flete: 50% de 400.000 = 200.000 (reemplaza 400.000)
      final finalFf = TariffCommercialRulesService.calculateFinalNetFreight(
        tarifaFleteBase: tramoConOverridePct.tarifaFlete,
        scenario: CommercialTariffScenario.falsoFlete,
        client: clientGlobalClp,
        tramo: tramoConOverridePct,
        horasEsperaTotales: 8.0, // en falso flete no suma sobre-estadía ni flete normal
      );
      expect(finalFf, 200000);

      // Normal con sobre-estadía: 400.000 + 40.000 = 440.000
      final finalNormal = TariffCommercialRulesService.calculateFinalNetFreight(
        tarifaFleteBase: tramoConOverridePct.tarifaFlete,
        scenario: CommercialTariffScenario.normal,
        client: clientGlobalClp,
        tramo: tramoConOverridePct,
        horasEsperaTotales: 5.0,
      );
      expect(finalNormal, 440000);

      expect(
        TariffCommercialRulesService.validateConditionValue(
          parsedValue: 120,
          isPorcentaje: true,
          fieldLabel: 'Falso Flete',
        ),
        isNotNull,
      );
      expect(
        TariffCommercialRulesService.mandatorySinglePercentLegend.toLowerCase(),
        contains('reemplazan'),
      );
      expect(
        TariffCommercialRulesService.mandatorySinglePercentLegend.toLowerCase(),
        contains('tarifa flete base'),
      );
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 3. CAPTURADOR DE TRAMOS (CLAVE COMPUESTA + ANTI-DUPLICADOS + PEAJES AUDIT)
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4D.3 — RouteTariffCaptureService (reutilizando TripTollAuditService)', () {
    test('Agrupa por Mandante+Operación+Origen+Planta+Destino, omite duplicados y calcula tarifa reciente + KM/peajes reales', () {
      const existingClient = ClientTariffModel(
        id: 'cli-medlog',
        idEmpresa: empId,
        razonSocial: 'Medlog Chile',
        tramosContratados: [
          ContractedRouteTariff(
            id: 'tr-dup',
            nombreTramo: 'Ya catalogado',
            origen: 'Puerto Coronel',
            clientePlanta: 'Planta A',
            destino: 'San Vicente',
            tipoOperacion: 'importacion',
            tarifaFlete: 300000,
          ),
        ],
      );

      final trips = [
        // Duplicado exacto (con tildes/mayúsculas distintas) -> debe omitirse
        _trip(
          id: 't-dup',
          empId: empId,
          mandante: 'MEDLOG CHILE',
          client: 'Planta A',
          origin: 'PUERTO CORONEL',
          destination: 'San Vicente',
          tipoOperacion: TripModel.opImportacion,
          value: 310000,
          totalKm: 120.0,
          startDate: DateTime(2026, 12, 12),
        ),
        // Grupo nuevo (2 viajes) -> tarifa más reciente 420.000, KM prom (274.0 + 274.4)/2 = 274.2, peajes prom (12000 + 16000)/2 = 14000
        _trip(
          id: 't-new-1',
          empId: empId,
          mandante: 'Medlog Chile',
          client: 'Forsac Chillán',
          origin: 'Puerto Coronel',
          destination: 'Depósito Lirquén',
          tipoOperacion: TripModel.opImportacion,
          value: 390000,
          totalKm: 274.0,
          startDate: DateTime(2026, 12, 2),
        ),
        _trip(
          id: 't-new-2',
          empId: empId,
          mandante: 'Medlog Chile',
          client: 'Forsac Chillan',
          origin: 'Puerto Coronel',
          destination: 'Deposito Lirquen',
          tipoOperacion: TripModel.opImportacion,
          value: 420000,
          totalKm: 274.4,
          startDate: DateTime(2026, 12, 15),
          paradasIntermedias: ['Romana Cabrero'],
        ),
        // Viaje en borrador (NO realizado) -> debe excluirse
        _trip(
          id: 't-draft',
          empId: empId,
          mandante: 'Cliente Nuevo',
          client: 'Planta X',
          origin: 'Talcahuano',
          destination: 'Temuco',
          status: 'Borrador',
          value: 500000,
          totalKm: 300.0,
        ),
      ];

      final expenses = [
        _tollExpense(id: 'e1', empId: empId, tripId: 't-new-1', amount: 7000, plaza: 'Agua Amarilla'),
        _tollExpense(id: 'e2', empId: empId, tripId: 't-new-1', amount: 5000, plaza: 'Chivilingo'),
        _tollExpense(id: 'e3', empId: empId, tripId: 't-new-2', amount: 16000, plaza: 'Troncal Sur'),
        // Gasto combustible NO peaje -> ignorado por TripTollAuditService
        ExpenseModel(
          id: 'e-fuel',
          idEmpresa: empId,
          idChofer: 'ch-1',
          idJornada: 'jor-1',
          tripId: 't-new-2',
          amount: 120000,
          type: 'Combustible',
          date: DateTime(2026, 12, 15),
          description: 'Copec',
          status: 'Pagado',
        ),
      ];

      final res = RouteTariffCaptureService.extractCandidateRoutes(
        historicalTrips: trips,
        expenses: expenses,
        existingClients: const [existingClient],
      );

      expect(res.analyzedTripsCount, 3);
      expect(res.skippedDuplicatesCount, 1);
      expect(res.candidates.length, 1);

      final cand = res.candidates.first;
      expect(cand.matchedClientId, 'cli-medlog');
      expect(cand.tripCount, 2);
      expect(cand.tarifaMasReciente, 420000);
      expect(cand.promedioKmReal, 274.2);
      expect(cand.kmSampleCount, 2);
      expect(cand.promedioPeajesReal, 14000);
      expect(cand.tollSampleCount, 2);
      expect(cand.paradasIntermedias, ['Romana Cabrero']);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 4. WIDGET TESTS: CLIENTES & TARIFARIO (GLOBAL + TRAMO + CAPTURADOR)
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4D.4 — Widget tests ClientesTarifarioView', () {
    testWidgets('Edita condiciones globales %, paradasIntermedias y override de tramo, y captura desde historial (0 lecturas extra)', (tester) async {
      tester.view.physicalSize = const Size(1500, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final fakeDb = FakeFirebaseFirestore();
      const initialClient = ClientTariffModel(
        id: 'cli-medlog',
        idEmpresa: empId,
        razonSocial: 'Medlog Chile',
        tramosContratados: [],
      );
      await fakeDb.collection('clientes').doc('cli-medlog').set(initialClient.toMap());

      final historicalTrips = [
        _trip(
          id: 'trip-hist-1',
          empId: empId,
          mandante: 'Medlog Chile',
          client: 'Planta Mulchén',
          origin: 'Puerto Coronel',
          destination: 'San Vicente',
          tipoOperacion: TripModel.opImportacion,
          value: 410000,
          totalKm: 285.6,
          startDate: DateTime(2026, 12, 18),
        ),
      ];
      final historicalExpenses = [
        _tollExpense(id: 'toll-hist-1', empId: empId, tripId: 'trip-hist-1', amount: 15400),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            adminFirestoreProvider.overrideWithValue(fakeDb),
            currentUserProfileProvider.overrideWith((ref) => Stream.value(_adminUser(empId))),
            companyClientsProvider(empId).overrideWith((ref) => Stream.value(const [initialClient])),
            monthlyTripsProvider.overrideWith((ref) => Stream.value(historicalTrips)),
            monthlyExpensesProvider.overrideWith((ref) => Stream.value(historicalExpenses)),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  // Simula sesión activa de Panel Web donde Dashboard ya cargó el mes en memoria
                  ref.watch(monthlyTripsProvider);
                  ref.watch(monthlyExpensesProvider);
                  return const ClientesTarifarioView();
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Seleccionar cliente y validar leyenda obligatoria + modo % global
      await tester.tap(find.text('Medlog Chile').first);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('global_conditions_rules_legend')), findsOneWidget);
      await tester.tap(find.byKey(const Key('global_conditions_mode_pct')));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('global_conditions_sobre_estadia_field')), '10');
      await tester.enterText(find.byKey(const Key('global_conditions_falso_pos_field')), '35');
      await tester.enterText(find.byKey(const Key('global_conditions_falso_flete_field')), '50');
      await tester.pumpAndSettle();

      // 2) Agregar tramo con paradasIntermedias + Override en modo %
      await tester.ensureVisible(find.byKey(const Key('add_tramo_btn')));
      await tester.tap(find.byKey(const Key('add_tramo_btn')));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('tramo_nombre_field')), 'Coronel → Chillán');
      await tester.enterText(find.byKey(const Key('tramo_destino_field')), 'San Vicente');
      await tester.enterText(find.byKey(const Key('tramo_tarifa_field')), '380000');
      await tester.enterText(find.byKey(const Key('tramo_km_field')), '274,2');

      // Agregar parada intermedia
      await tester.enterText(find.byKey(const Key('tramo_parada_input')), 'Romana Cabrero');
      await tester.tap(find.byKey(const Key('tramo_add_parada_btn')));
      await tester.pumpAndSettle();
      expect(find.text('1. Romana Cabrero'), findsOneWidget);

      // Desplegar Override opcional y activar switch + modo %
      final overrideTile = find.byKey(const Key('tramo_override_expansion'));
      await tester.ensureVisible(overrideTile);
      await tester.tap(overrideTile);
      await tester.pumpAndSettle();

      final overrideSwitch = find.byKey(const Key('tramo_override_switch'));
      await tester.ensureVisible(overrideSwitch);
      await tester.tap(overrideSwitch);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('tramo_override_rules_legend')), findsOneWidget);
      final overrideModePct = find.byKey(const Key('tramo_override_mode_pct'));
      await tester.ensureVisible(overrideModePct);
      await tester.pumpAndSettle();
      await tester.tap(overrideModePct);
      await tester.pumpAndSettle();
      final overrideFfField = find.byKey(const Key('tramo_override_falso_flete_field'));
      await tester.ensureVisible(overrideFfField);
      await tester.enterText(overrideFfField, '60');
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('apply_tramo_btn')));
      await tester.pumpAndSettle();

      expect(find.text('+1 parada'), findsOneWidget);
      expect(find.text('Override Condiciones (%)'), findsOneWidget);

      // Guardar cliente y verificar persistencia en FakeFirestore
      await tester.tap(find.byKey(const Key('save_client_tariff_btn')));
      await tester.pumpAndSettle();

      final savedDoc = await fakeDb.collection('clientes').doc('cli-medlog').get();
      final savedData = savedDoc.data()!;
      expect(savedData['condicionesComerciales']['tipoCalculo'], 'PORCENTAJE');
      expect(savedData['condicionesComerciales']['falsoFleteValor'], 50.0);
      // En modo %, el campo legacy CLP `valorHoraSobreestadia` queda en 0 para no confundir % con $
      expect(savedData['valorHoraSobreestadia'], 0.0);
      final savedTramos = (savedData['tramosContratados'] as List);
      expect(savedTramos.length, 1);
      expect(savedTramos.first['paradasIntermedias'], ['Romana Cabrero']);
      expect(savedTramos.first['kmEstimados'], 274.2);
      expect(savedTramos.first['condicionesComercialesOverride']['falsoFleteValor'], 60.0);

      // 3) Capturador de tramos desde historial (en memoria, 0 lecturas extra)
      await tester.tap(find.byKey(const Key('clientes_capturar_tramos_btn')));
      await tester.pumpAndSettle();

      expect(find.textContaining('Capturador de Tramos desde Historial'), findsOneWidget);
      expect(find.textContaining('Puerto Coronel → Planta Mulchén → San Vicente'), findsOneWidget);
      expect(find.textContaining('285,6 km'), findsOneWidget);
      expect(find.textContaining('\$15.400'), findsOneWidget);

      await tester.tap(find.byKey(const Key('capture_import_selected_btn')));
      await tester.pumpAndSettle();

      final updatedDoc = await fakeDb.collection('clientes').doc('cli-medlog').get();
      final tramosAfterCapture = (updatedDoc.data()!['tramosContratados'] as List);
      expect(
        tramosAfterCapture.any((t) => (t as Map)['clientePlanta'] == 'Planta Mulchén'),
        isTrue,
      );
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 5. WIDGET TEST: CASILLA "GUARDAR COMO TRAMO EN TARIFARIO" EN DESPACHO
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4D.5 — DispatchCentralView casilla Guardar como tramo en Tarifario', () {
    testWidgets('Cataloga tramo manual en Tarifario al guardar borrador cuando la casilla está marcada', (tester) async {
      tester.view.physicalSize = const Size(1600, 2200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final fakeDb = FakeFirebaseFirestore();
      const client = ClientTariffModel(
        id: 'cli-desp',
        idEmpresa: empId,
        razonSocial: 'Cliente Manual SA',
        tramosContratados: [],
      );
      await fakeDb.collection('clientes').doc('cli-desp').set(client.toMap());

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            adminFirestoreProvider.overrideWithValue(fakeDb),
            modoGpsServiceProvider.overrideWithValue(ModoGpsService(firestore: fakeDb)),
            currentUserProfileProvider.overrideWith((ref) => Stream.value(_adminUser(empId))),
            adminVehiclesProvider.overrideWith((ref) => Stream.value(const <VehicleModel>[])),
            choferesProvider.overrideWith((ref) => Stream.value(const <UserModel>[])),
            companyConfigProvider.overrideWith(
              (ref) => Stream.value(
                CompanyConfigModel(
                  idEmpresa: empId,
                  porcentajeComision: 10.0,
                  valorUTM: 68000.0,
                  precioDieselNeto: 900.0,
                  porcentajeRecuperacionIepd: 80.0,
                  margenObjetivoCotizacion: 25.0,
                ),
              ),
            ),
            companyClientsProvider(empId).overrideWith((ref) => Stream.value(const [client])),
            dispatchShiftsProvider(empId).overrideWith((ref) => Stream.value(const <ShiftModel>[])),
            dispatchTripsProvider(empId).overrideWith((ref) => Stream.value(const <TripModel>[])),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const Scaffold(
              body: SizedBox(width: 1600, height: 2200, child: DispatchCentralView()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Llenar origen, planta (coincide con Cliente Manual SA), destino y tarifa
      await tester.enterText(
        find.widgetWithText(TextField, 'Puerto / Retiro Cargado'),
        'Puerto Coronel',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Cliente / Planta Descarga *'),
        'Cliente Manual SA',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Depósito Devolución Vacío *'),
        'San Vicente',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Tarifa Flete (\$) *'),
        '365000',
      );
      await tester.pumpAndSettle();

      // Casilla visible en modo ingreso manual (sin tramo seleccionado)
      final checkboxFinder = find.byKey(const Key('dispatch_save_manual_tramo_checkbox'));
      await tester.ensureVisible(checkboxFinder);
      expect(checkboxFinder, findsOneWidget);
      await tester.tap(checkboxFinder);
      await tester.pumpAndSettle();

      // Guardar Borrador -> debe despachar borrador Y catalogar el tramo en Cliente Manual SA
      final draftBtn = find.text('Guardar Borrador');
      await tester.ensureVisible(draftBtn);
      await tester.tap(draftBtn);
      await tester.pumpAndSettle();

      final clientDoc = await fakeDb.collection('clientes').doc('cli-desp').get();
      final tramos = (clientDoc.data()!['tramosContratados'] as List);
      expect(tramos.length, 1);
      expect(tramos.first['origen'], 'Puerto Coronel');
      expect(tramos.first['clientePlanta'], 'Cliente Manual SA');
      expect(tramos.first['destino'], 'San Vicente');
      expect(tramos.first['tarifaFlete'], 365000.0);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 6. GUARDIA ESTÁTICA SPARK: 24 ÍNDICES EXACTOS EN firestore.indexes.json
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 4D.6 — Disciplina Spark (24 índices intactos)', () {
    test('firestore.indexes.json mantiene exactamente 24 índices compuestos', () {
      final raw = File('firestore.indexes.json').readAsStringSync();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final indexes = decoded['indexes'] as List;
      expect(indexes.length, 24);
    });
  });
}
