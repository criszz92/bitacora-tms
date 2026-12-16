import 'dart:async';
import 'dart:convert';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bitacora/core/models/fiscal_parameters_model.dart';
import 'package:bitacora/core/utils/chilean_financial_calculator.dart';
import 'package:bitacora/core/utils/rut_validator.dart';
import 'package:bitacora/core/utils/tms_backbone.dart';
import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/models/recurring_expense_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/admin/domain/services/cierre_mensual_service.dart';
import 'package:bitacora/features/admin/domain/services/tax_indicator_service.dart';
import 'package:bitacora/features/auth/domain/models/company_model.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';

void main() {
  const empId = 'emp-b04a';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // ─── 1. RutValidator (CNT-031) ──────────────────────────────────────────────
  group('1. RutValidator (CNT-031)', () {
    test('acepta los RUTs válidos requeridos (DV numérico, K y 0) y rechaza inválidos', () {
      // Válidos obligatorios
      expect(RutValidator.isValid('76.543.210-3'), isTrue);
      expect(RutValidator.isValid('15.123.456-9'), isTrue);
      expect(RutValidator.isValid('76.543.212-K'), isTrue);
      expect(RutValidator.isValid('76.543.212-k'), isTrue);
      expect(RutValidator.isValid('76543212k'), isTrue);
      expect(RutValidator.isValid('76.543.217-0'), isTrue);

      // Dígito verificador erróneo
      expect(RutValidator.isValid('76.543.210-4'), isFalse);
      expect(RutValidator.isValid('15.123.456-0'), isFalse);
      expect(RutValidator.isValid('76.543.212-0'), isFalse);
      expect(RutValidator.isValid('76.543.217-K'), isFalse);

      // Vacío, null, letras o cuerpo < 1.000.000
      expect(RutValidator.isValid(null), isFalse);
      expect(RutValidator.isValid(''), isFalse);
      expect(RutValidator.isValid('   '), isFalse);
      expect(RutValidator.isValid('ABC.DEF.GHI-K'), isFalse);
      expect(RutValidator.isValid('12.34A.567-8'), isFalse);
      expect(RutValidator.isValid('999.999-9'), isFalse);
    });

    test('format(), canonical(), clean() y validateField() operan consistentemente', () {
      expect(RutValidator.clean(' 76.543.212-k '), equals('76543212K'));
      expect(RutValidator.computeDv('76543210'), equals('3'));
      expect(RutValidator.computeDv('15123456'), equals('9'));
      expect(RutValidator.computeDv('76543212'), equals('K'));
      expect(RutValidator.computeDv('76543217'), equals('0'));

      expect(RutValidator.format('76543212k'), equals('76.543.212-K'));
      expect(RutValidator.format('7.654.321-0'), equals('7.654.321-0'));
      expect(RutValidator.canonical('76.543.212-k'), equals('76543212-K'));
      expect(RutValidator.canonical('15.123.456-9'), equals('15123456-9'));

      expect(RutValidator.validateField('', required: false), isNull);
      expect(RutValidator.validateField('', required: true), isNotNull);
      expect(RutValidator.validateField('76.543.210-4', required: false), isNotNull);
      expect(RutValidator.validateField('76.543.210-3', required: true), isNull);
    });

    test('CompanyModel serializa y preserva el campo rut opcional', () {
      final comp = CompanyModel(
        id: empId,
        nombre: 'Transportes Demo SpA',
        idAdmin: 'admin-1',
        creadaEn: DateTime(2026, 1, 1),
        rut: '76.543.210-3',
      );
      final map = comp.toMap();
      expect(map['rut'], equals('76.543.210-3'));
      final restored = CompanyModel.fromMap(map, empId);
      expect(restored.rut, equals('76.543.210-3'));
      expect(restored.copyWith(rut: '76.543.212-K').rut, equals('76.543.212-K'));
    });
  });

  // ─── 2. FiscalParametersCatalog.resolveForDate (CNT-037) ───────────────────
  group('2. FiscalParametersCatalog.resolveForDate (CNT-037)', () {
    test('selecciona la vigencia correcta según la fecha y todas las semillas llevan etiqueta obligatoria', () {
      final catalog = FiscalParametersCatalog.defaultSeed();
      expect(catalog.vigencias.length, greaterThanOrEqualTo(3));

      // Todas las semillas y tramos deben incluir [VERIFICAR CON CONTADOR / SII / DT / PREVIRED]
      expect(catalog.notaVerificacion, contains(kFiscalVerificationTag));
      for (final set in catalog.vigencias) {
        expect(set.notaVerificacion, contains(kFiscalVerificationTag));
        expect(set.tramosLey19764, isNotEmpty);
        for (final bracket in set.tramosLey19764) {
          expect(bracket.etiqueta, contains(kFiscalVerificationTag));
        }
      }

      // Fecha anterior a la vigencia más antigua -> devuelve la vigencia más antigua ordenada
      final beforeAll = catalog.resolveForDate(DateTime(2024, 6, 15));
      expect(beforeAll.vigenciaDesdeKey, equals('2026-01-01'));

      // Fecha en el borde exacto de una vigencia -> devuelve esa vigencia
      final exactMay = catalog.resolveForDate(DateTime(2026, 5, 1));
      expect(exactMay.vigenciaDesdeKey, equals('2026-05-01'));

      // Fecha intermedia entre mayo y agosto -> sigue vigente la de mayo
      final midJune = catalog.resolveForDate(DateTime(2026, 6, 20));
      expect(midJune.vigenciaDesdeKey, equals('2026-05-01'));

      // Fecha en septiembre -> aplica vigencia de agosto
      final sep = catalog.resolveForDate(DateTime(2026, 9, 10));
      expect(sep.vigenciaDesdeKey, equals('2026-08-01'));

      // Fecha en 2027 -> aplica vigencia 2027-01-01
      final nextYear = catalog.resolveForDate(DateTime(2027, 3, 15));
      expect(nextYear.vigenciaDesdeKey, equals('2027-01-01'));
    });

    test('CompanyConfigModel persiste parametrosFiscales bajo un único campo anidado retrocompatible', () {
      final customCatalog = FiscalParametersCatalog.defaultSeed(
        selectedLey19764TramoId: 'tramo_52_5',
      );
      final config = CompanyConfigModel(
        idEmpresa: empId,
        porcentajeRecuperacionIepd: 52.5,
        ley19764TramoConfigurado: true,
        parametrosFiscales: customCatalog,
      );
      final map = config.toMap();
      expect(map.containsKey('parametrosFiscales'), isTrue);
      expect(map['parametrosFiscales'], isA<Map<String, dynamic>>());

      final restored = CompanyConfigModel.fromMap(map, empId);
      expect(restored.parametrosFiscales, isNotNull);
      expect(
        restored.parametrosFiscales!.selectedLey19764TramoId,
        equals('tramo_52_5'),
      );
      expect(
        restored.resolveLey19764Percentage(DateTime(2026, 9, 1)),
        closeTo(52.5, 0.001),
      );
    });
  });

  // ─── 3. TaxIndicatorService (CNT-037) ───────────────────────────────────────
  group('3. TaxIndicatorService (CNT-037)', () {
    test('devuelve fallback marcando isStale e isFallback sin lanzar excepción ante error HTTP 500 o timeout', () async {
      final failingClient = MockClient((request) async {
        if (request.url.path.contains('/uf')) {
          throw TimeoutException('Simulated timeout > 6s');
        }
        return http.Response('Internal Server Error', 500);
      });

      final service = TaxIndicatorService(
        client: failingClient,
        nowProvider: () => DateTime(2026, 10, 15, 12, 0),
      );

      final ufRes = await service.fetchCurrentUf();
      expect(ufRes.value, equals(TaxIndicatorService.defaultSeedUf));
      expect(ufRes.isStale, isTrue);
      expect(ufRes.isFallback, isTrue);
      expect(ufRes.staleWarningMessage, isNotNull);
      expect(ufRes.staleWarningMessage!, contains(kFiscalVerificationTag));
      expect(service.isStale, isTrue);
      expect(service.isFallback, isTrue);

      final utmRes = await service.fetchUtmYearlyHistoryWithStatus(2026);
      expect(utmRes.value, isEmpty);
      expect(utmRes.isStale, isTrue);
      expect(utmRes.isFallback, isTrue);
      expect(utmRes.staleWarningMessage, isNotNull);
      expect(utmRes.staleWarningMessage!, contains(kFiscalVerificationTag));
    });

    test('usa caché persistida en SharedPreferences cuando la API cae después de una carga exitosa', () async {
      final okClient = MockClient((request) async {
        if (request.url.path.contains('/uf')) {
          return http.Response(
            jsonEncode({
              'serie': [
                {'fecha': '2026-10-15T03:00:00.000Z', 'valor': 39123.45},
              ],
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'serie': [
              {'fecha': '2026-10-01T03:00:00.000Z', 'valor': 69888.0},
            ],
          }),
          200,
        );
      });

      final t0 = DateTime(2026, 10, 15, 10, 0);
      final liveService = TaxIndicatorService(
        client: okClient,
        nowProvider: () => t0,
      );

      final liveUf = await liveService.fetchCurrentUf();
      expect(liveUf.value, closeTo(39123.45, 0.01));
      expect(liveUf.isStale, isFalse);
      expect(liveUf.isFallback, isFalse);
      expect(liveUf.lastUpdatedAt, equals(t0));

      final liveUtm = await liveService.fetchUtmYearlyHistoryWithStatus(2026);
      expect(liveUtm.value['2026-10'], equals(69888.0));
      expect(liveUtm.isStale, isFalse);
      expect(liveUtm.isFallback, isFalse);

      // Ahora simulamos caída de red >24h después con una nueva instancia (lee SharedPreferences)
      final offlineClient = MockClient((_) async => http.Response('Down', 503));
      final offlineService = TaxIndicatorService(
        client: offlineClient,
        nowProvider: () => t0.add(const Duration(hours: 30)),
      );

      final cachedUf = await offlineService.fetchCurrentUf();
      expect(cachedUf.value, closeTo(39123.45, 0.01));
      expect(cachedUf.isStale, isTrue);
      expect(cachedUf.isFallback, isTrue);
      expect(cachedUf.lastUpdatedAt, equals(t0));
      expect(cachedUf.staleWarningMessage, isNotNull);

      final cachedUtm = await offlineService.fetchUtmYearlyHistoryWithStatus(2026);
      expect(cachedUtm.value['2026-10'], equals(69888.0));
      expect(cachedUtm.isStale, isTrue);
      expect(cachedUtm.isFallback, isTrue);
    });
  });

  // ─── 4. tipoDocumento e IVA crédito estricto (CNT-003) ──────────────────────
  group('4. tipoDocumento, IVA crédito estricto y peajes exentos (CNT-003)', () {
    ExpenseModel makeExpense({
      required String type,
      String? tipoDocumento,
      bool isExento = false,
      double amount = 119000.0,
      double? litros,
    }) {
      return ExpenseModel(
        id: 'exp-1',
        idEmpresa: empId,
        idChofer: 'drv-1',
        idJornada: 'J-1',
        amount: amount,
        type: type,
        date: DateTime(2026, 9, 10),
        description: 'Gasto test',
        status: 'Pagado',
        isExento: isExento,
        tipoDocumento: tipoDocumento,
        litros: litros,
      );
    }

    test('solo FACTURA_AFECTA genera IVA crédito; BOLETA, FACTURA_EXENTA, COMPROBANTE_PEAJE y SIN_DOC retornan IVA = 0', () {
      const nonCreditDocs = [
        ExpenseModel.docBoleta,
        ExpenseModel.docFacturaExenta,
        ExpenseModel.docComprobantePeaje,
        ExpenseModel.docSinDoc,
      ];

      for (final doc in nonCreditDocs) {
        final exp = makeExpense(
          type: 'Mantención',
          tipoDocumento: doc,
          isExento: false, // incluso si alguien dejó isExento=false, tipoDocumento manda
        );
        final bd = TmsBackbone.calculateExpenseTaxBreakdown(
          expense: exp,
          utmValue: 69000,
          pctRecupIepd: 80,
        );
        expect(bd.ivaCredito, equals(0.0), reason: 'IVA debe ser 0 para $doc');
        expect(bd.recuperacionDiesel, equals(0.0), reason: 'IEPD debe ser 0 para $doc');
        expect(bd.netoOperativo, closeTo(119000.0, 0.01));
      }

      // FACTURA_AFECTA sí genera IVA crédito
      final facturaAfecta = makeExpense(
        type: 'Mantención',
        tipoDocumento: ExpenseModel.docFacturaAfecta,
        isExento: false,
      );
      final bdAfecta = TmsBackbone.calculateExpenseTaxBreakdown(
        expense: facturaAfecta,
        utmValue: 69000,
        pctRecupIepd: 80,
      );
      expect(bdAfecta.ivaCredito, closeTo(19000.0, 0.01));
      expect(bdAfecta.netoOperativo, closeTo(100000.0, 0.01));
    });

    test('default de categoría Seguro es afecto (FACTURA_AFECTA, isExento: false) y Peaje siempre es exento', () {
      expect(
        ExpenseModel.defaultTipoDocumentoForCategory('Seguro'),
        equals(ExpenseModel.docFacturaAfecta),
      );
      expect(
        ExpenseModel.defaultTipoDocumentoForCategory('Peaje'),
        equals(ExpenseModel.docComprobantePeaje),
      );

      // Gasto histórico de Seguro sin isExento ni tipoDocumento -> afecto
      final legacySeguro = ExpenseModel.fromMap({
        'idEmpresa': empId,
        'idChofer': 'drv-1',
        'idJornada': 'J-1',
        'amount': 119000,
        'type': 'Seguro',
        'date': DateTime(2026, 9, 10).toIso8601String(),
        'description': 'Prima anual camión',
      }, 'seg-1');
      expect(legacySeguro.isExento, isFalse);
      expect(legacySeguro.effectiveTipoDocumento, equals(ExpenseModel.docFacturaAfecta));
      final bdSeguro = TmsBackbone.calculateExpenseTaxBreakdown(
        expense: legacySeguro,
        utmValue: 69000,
        pctRecupIepd: 80,
      );
      expect(bdSeguro.ivaCredito, closeTo(19000.0, 0.01));

      // RecurringExpenseModel para Seguro -> afecto por defecto
      final recSeguro = RecurringExpenseModel(
        id: 'rec-seg',
        nombre: 'Seguro Flota',
        tipo: 'Seguro',
        monto: 238000,
      );
      expect(recSeguro.isExento, isFalse);
      expect(recSeguro.effectiveTipoDocumento, equals(ExpenseModel.docFacturaAfecta));

      // Peaje aunque traiga tipoDocumento o isExento erróneos -> siempre COMPROBANTE_PEAJE e IVA = 0
      final peaje = makeExpense(
        type: 'Peaje',
        tipoDocumento: ExpenseModel.docFacturaAfecta,
        isExento: false,
        amount: 15000,
      );
      expect(peaje.effectiveTipoDocumento, equals(ExpenseModel.docComprobantePeaje));
      final bdPeaje = TmsBackbone.calculateExpenseTaxBreakdown(
        expense: peaje,
        utmValue: 69000,
        pctRecupIepd: 80,
      );
      expect(bdPeaje.ivaCredito, equals(0.0));
      expect(bdPeaje.netoOperativo, equals(15000.0));
    });
  });

  // ─── 5. Ley 19.764: tramos y eliminación de fallback 80% (CNT-004) ──────────
  group('5. Tramos Ley 19.764 y cero fallback forzado a 80% (CNT-004)', () {
    const double utm = 69000.0;
    const double litros = 1000.0; // IEPD base = 1.5 * 69000 = 103.500
    const double expectedIepdTotal = 1.5 * utm; // 103.500
    const double montoBruto = 1000000.0;

    final fuelExpense = ExpenseModel(
      id: 'fuel-1',
      idEmpresa: empId,
      idChofer: 'drv-1',
      idJornada: 'J-1',
      amount: montoBruto,
      type: 'Combustible',
      litros: litros,
      date: DateTime(2026, 9, 15),
      description: 'Diésel ruta',
      status: 'Pagado',
      isExento: false,
      tipoDocumento: ExpenseModel.docFacturaAfecta,
      regimenCombustible: ExpenseModel.regimenCamion,
    );

    test('aplica exactamente cada tramo configurado (0 / 31 / 52.5 / 70 / 80%)', () {
      const brackets = <double>[0.0, 31.0, 52.5, 70.0, 80.0];
      for (final pct in brackets) {
        final config = CompanyConfigModel(
          idEmpresa: empId,
          valorUTM: utm,
          porcentajeRecuperacionIepd: pct,
          ley19764TramoConfigurado: true,
        );

        final summary = ChileanFinancialCalculator.calculateCompanySummary(
          allDrivers: const [],
          monthlyTrips: const [],
          directExpenses: [fuelExpense],
          config: config,
          customUtmValue: utm,
          periodDate: DateTime(2026, 9, 15),
        );

        expect(
          summary['recuperacionDiesel'],
          closeTo(expectedIepdTotal * (pct / 100.0), 0.01),
          reason: 'Tramo Ley 19.764 $pct% debe recuperar exactamente $pct% del IEPD',
        );
        expect(summary['ley19764SinConfigurar'], equals(0.0));
      }
    });

    test('NO hace fallback forzado a 80% cuando falta tramo configurado (aplica 0% conservador + advertencia)', () {
      // Simula empresa nueva o sin porcentajeRecuperacionIepd configurado en Firestore
      final unconfiguredFromMap = CompanyConfigModel.fromMap({
        'valorUTM': utm,
        'tasaPPM': 1.5,
      }, empId);

      expect(unconfiguredFromMap.ley19764TramoConfigurado, isFalse);
      expect(unconfiguredFromMap.ley19764SinConfigurar, isTrue);
      expect(unconfiguredFromMap.ley19764WarningMessage, isNotNull);
      expect(
        unconfiguredFromMap.resolveLey19764Percentage(DateTime(2026, 9, 15)),
        equals(0.0),
      );

      final summary = ChileanFinancialCalculator.calculateCompanySummary(
        allDrivers: const [],
        monthlyTrips: const [],
        directExpenses: [fuelExpense],
        config: unconfiguredFromMap,
        customUtmValue: utm,
        periodDate: DateTime(2026, 9, 15),
      );

      expect(summary['recuperacionDiesel'], equals(0.0));
      expect(summary['ley19764SinConfigurar'], equals(1.0));
    });
  });

  // ─── 6. Regímenes diésel (CNT-005) y preservación CNT-041 ──────────────────
  group('6. Regímenes de combustible (CNT-005) y preservación CNT-041', () {
    const double utm = 69000.0;
    const double litros = 200.0; // iepd = 200 * (1.5 * 69000 / 1000) = 20.700
    const double iepdEstimado = litros * (1.5 * utm / 1000.0); // 20.700
    const double amount = 258700.0; // (258700 - 20700) = 238000 -> neto afecto = 200000, IVA = 38000

    ExpenseModel makeFuel({
      String? regimenCombustible,
      String? destinoCombustible,
      double? iepdFactura,
      double? customIva,
      String tipoDocumento = ExpenseModel.docFacturaAfecta,
    }) {
      return ExpenseModel(
        id: 'fuel-reg',
        idEmpresa: empId,
        idChofer: 'drv-1',
        idJornada: 'J-1',
        amount: amount,
        type: 'Combustible',
        litros: litros,
        date: DateTime(2026, 9, 20),
        description: 'Carga diésel',
        status: 'Pagado',
        isExento: false,
        tipoDocumento: tipoDocumento,
        regimenCombustible: regimenCombustible,
        destinoCombustible: destinoCombustible,
        iepdFactura: iepdFactura,
        customIva: customIva,
      );
    }

    test('separa CAMION_PBV_GE_3860 (tramo), AUXILIAR_GENSET (100%) y VEHICULO_LIVIANO_LT_3860 (0%) y preserva CNT-041', () {
      // 1) CAMION_PBV_GE_3860 con tramo 52.5%
      final camionBd = TmsBackbone.calculateExpenseTaxBreakdown(
        expense: makeFuel(regimenCombustible: ExpenseModel.regimenCamion),
        utmValue: utm,
        pctRecupIepd: 52.5,
      );
      // CNT-041: se resta IEPD (20.700) ANTES de dividir por 1.19 -> baseBrutaAfecta = 238.000 -> IVA = 38.000
      expect(camionBd.iepdTotal, closeTo(iepdEstimado, 0.01));
      expect(camionBd.ivaCredito, closeTo(38000.0, 0.01));
      expect(camionBd.recuperacionDiesel, closeTo(iepdEstimado * 0.525, 0.01));
      expect(camionBd.recuperacionLey19764, closeTo(iepdEstimado * 0.525, 0.01));
      expect(camionBd.recuperacionAuxiliarGenset, equals(0.0));
      expect(camionBd.iepdNoRecuperable, closeTo(iepdEstimado * 0.475, 0.01));
      expect(camionBd.netoOperativo, closeTo(200000.0 + iepdEstimado * 0.475, 0.01));

      // 2) AUXILIAR_GENSET recupera 100% IEPD sin importar que el tramo de carretera sea 31% (o 0%)
      final gensetBd = TmsBackbone.calculateExpenseTaxBreakdown(
        expense: makeFuel(regimenCombustible: ExpenseModel.regimenAuxiliarGenset),
        utmValue: utm,
        pctRecupIepd: 31.0,
      );
      expect(gensetBd.iepdTotal, closeTo(iepdEstimado, 0.01));
      expect(gensetBd.ivaCredito, closeTo(38000.0, 0.01));
      expect(gensetBd.recuperacionDiesel, closeTo(iepdEstimado, 0.01));
      expect(gensetBd.recuperacionAuxiliarGenset, closeTo(iepdEstimado, 0.01));
      expect(gensetBd.recuperacionLey19764, equals(0.0));
      expect(gensetBd.iepdNoRecuperable, closeTo(0.0, 0.01));

      // 3) VEHICULO_LIVIANO_LT_3860 recupera 0% IEPD
      final livianoBd = TmsBackbone.calculateExpenseTaxBreakdown(
        expense: makeFuel(regimenCombustible: ExpenseModel.regimenVehiculoLiviano),
        utmValue: utm,
        pctRecupIepd: 80.0,
      );
      expect(livianoBd.iepdTotal, closeTo(iepdEstimado, 0.01));
      expect(livianoBd.recuperacionDiesel, equals(0.0));
      expect(livianoBd.iepdNoRecuperable, closeTo(iepdEstimado, 0.01));
      expect(livianoBd.ivaCredito, closeTo(38000.0, 0.01));
    });

    test('iepdFactura y customIva sobreescriben la estimación automática y retrocompatibilidad resuelve AUXILIAR / PBV', () {
      // Override explícito con montos reales de factura (iepdFactura = 18.000, customIva = 38.431)
      final overrideBd = TmsBackbone.calculateExpenseTaxBreakdown(
        expense: makeFuel(
          regimenCombustible: ExpenseModel.regimenCamion,
          iepdFactura: 18000.0,
          customIva: 38431.0,
        ),
        utmValue: utm,
        pctRecupIepd: 70.0,
      );
      expect(overrideBd.iepdTotal, equals(18000.0));
      expect(overrideBd.ivaCredito, equals(38431.0));
      expect(overrideBd.recuperacionDiesel, closeTo(18000.0 * 0.70, 0.01));
      expect(overrideBd.iepdNoRecuperable, closeTo(18000.0 * 0.30, 0.01));

      // Retrocompatibilidad histórico sin regimenCombustible:
      // destinoCombustible == 'AUXILIAR' -> AUXILIAR_GENSET
      final legacyAux = makeFuel(destinoCombustible: 'AUXILIAR');
      expect(legacyAux.effectiveRegimenCombustible, equals(ExpenseModel.regimenAuxiliarGenset));

      // Sin destino ni vehículo -> CAMION_PBV_GE_3860
      final legacyCamion = makeFuel();
      expect(legacyCamion.effectiveRegimenCombustible, equals(ExpenseModel.regimenCamion));

      // Vehículo liviano (camioneta / PBV < 3.860 kg) -> VEHICULO_LIVIANO_LT_3860
      final camioneta = VehicleModel(
        id: 'veh-camioneta',
        idEmpresa: empId,
        patente: 'ABCD12',
        marca: 'Toyota',
        modelo: 'Hilux',
        subtipoVehiculo: 'Camioneta',
        taraKg: 1900.0,
        capacidadCargaTon: 1.0,
      );
      expect(
        legacyCamion.resolveRegimenCombustible(vehicle: camioneta),
        equals(ExpenseModel.regimenVehiculoLiviano),
      );
    });
  });

  // ─── 7. Remanente de crédito fiscal en UTM (CNT-007) ───────────────────────
  group('7. Remanente de crédito fiscal en UTM Art. 27 D.L. 825 (CNT-007)', () {
    test('convierte remanente a UTM en mes 1, lo reajusta con UTM mayor en mes 2 y encadena > 6 meses (8 meses continuos)', () async {
      final db = FakeFirebaseFirestore();

      // UTM creciente durante 8 meses continuos (2026-01 a 2026-08)
      final utmHistory = <String, double>{
        '2026-01': 65000.0,
        '2026-02': 66000.0,
        '2026-03': 66500.0,
        '2026-04': 67000.0,
        '2026-05': 67500.0,
        '2026-06': 68000.0,
        '2026-07': 68500.0,
        '2026-08': 69000.0,
      };

      final config = CompanyConfigModel(
        idEmpresa: empId,
        valorUTM: 69000.0,
        utmHistory: utmHistory,
        tasaPPM: 1.5,
        porcentajeRecuperacionIepd: 80.0,
        ley19764TramoConfigurado: true,
        remanenteCreditoFiscalAcumulado: 1000000.0,
        periodoInicioRemanente: '2026-01',
        cierresMigrados: false,
      );
      await db.collection('configuraciones_empresa').doc(empId).set(config.toMap());

      // Cada mes de Ene..Ago tiene 1 viaje neto de $500.000 -> IVA débito = $95.000
      for (int m = 1; m <= 8; m++) {
        final trip = TripModel(
          id: 'T-0$m',
          idEmpresa: empId,
          idChofer: 'drv-1',
          idJornada: 'J-0$m',
          origin: 'Santiago',
          destination: 'Valparaíso',
          client: 'Cliente UTM',
          cargoType: 'Contenedor',
          value: 500000.0,
          billingType: 'OS',
          mandante: 'Cliente UTM',
          comments: '',
          status: 'Finalizado',
          startDate: DateTime(2026, m, 10),
          totalKm: 120,
        );
        await db.collection('viajes').doc(trip.id).set(trip.toMap());
      }

      // Fecha simulada: Septiembre 2026 -> 8 meses cerrados (2026-01 .. 2026-08)
      final service = CierreMensualService(
        firestore: db,
        nowProvider: () => DateTime(2026, 9, 5),
      );
      final res = await service.ensureBootstrapped(empId);
      expect(res.migratedCount, equals(8));

      final cierres = await service.getCierresMap(empId);
      expect(cierres.length, equals(8));

      // Verificación exacta Mes 1 (2026-01): 1.000.000 - 95.000 = 905.000
      // remanenteUtm = (905.000 / 65.000 * 100).round() / 100 = 13.92 UTM
      final c01 = cierres['2026-01']!;
      expect(c01.nuevoRemanenteFavor, closeTo(905000.0, 0.01));
      expect(c01.utmAplicada, equals(65000.0));
      expect(c01.remanenteUtm, closeTo(13.92, 0.001));

      // Verificación exacta Mes 2 (2026-02) con UTM mayor (66.000):
      // remanenteAnteriorReajustadoClp = (13.92 * 66.000).round() = 918.720 (¡SUBIÓ por reajuste UTM!)
      final c02 = cierres['2026-02']!;
      expect(c02.remanenteAnteriorUtm, closeTo(13.92, 0.001));
      expect(c02.remanenteAnteriorReajustadoClp, closeTo(918720.0, 0.01));
      expect(c02.remanenteAnterior, closeTo(918720.0, 0.01));
      expect(c02.remanenteAnterior, greaterThan(c01.nuevoRemanenteFavor));

      // Verificación de encadenamiento continuo más allá de 6 meses (Mes 7 y Mes 8)
      double prevUtm = c01.remanenteUtm!;
      for (int m = 2; m <= 8; m++) {
        final key = '2026-${m.toString().padLeft(2, '0')}';
        final c = cierres[key]!;
        final utmMes = utmHistory[key]!;
        final expectedReajustado = (prevUtm * utmMes).round().toDouble();
        expect(c.remanenteAnteriorUtm, closeTo(prevUtm, 0.001), reason: 'Mes $key');
        expect(c.remanenteAnterior, closeTo(expectedReajustado, 0.01), reason: 'Mes $key');
        expect(c.remanenteSinReajusteUtm, isFalse, reason: 'Mes $key');
        prevUtm = c.remanenteUtm!;
      }

      // Mes 8 (2026-08) conserva remanente positivo encadenado > 6 meses sin truncarse
      expect(cierres['2026-08']!.nuevoRemanenteFavor, greaterThan(0.0));
      expect(cierres['2026-08']!.remanenteUtm, greaterThan(0.0));
    });

    test('cierre legacy sin remanenteUtm degrada con bandera remanenteSinReajusteUtm: true', () {
      final legacyCierre = CierreMensualModel(
        idEmpresa: empId,
        monthKey: '2025-12',
        ivaDebito: 0,
        ivaCredito: 0,
        recuperacionIepd: 0,
        remanenteAnterior: 0,
        nuevoRemanenteFavor: 250000.0,
        ppm: 0,
        updatedAt: DateTime(2026, 1, 1),
        // remanenteUtm: null (documento legacy)
      );

      final resolved = CierreMensualService.resolveCarryoverFromCierre(legacyCierre, 69000.0);
      expect(resolved.remanenteClp, equals(250000.0));
      expect(resolved.remanenteUtm, isNull);
      expect(resolved.sinReajusteUtm, isTrue);
    });
  });

  // ─── 8. CierreMensualService bloqueo inmutable, auditoría y snapshots (CNT-008) ──
  group('8. CierreMensualService bloqueo inmutable, auditoría y snapshots (CNT-008)', () {
    test('mes bloqueado no se sobrescribe al recalcular, conserva snapshots y encadena remanenteUtm; unlockMonth exige motivo >= 5 y audita', () async {
      final db = FakeFirebaseFirestore();
      final config = CompanyConfigModel(
        idEmpresa: empId,
        valorUTM: 68000.0,
        utmHistory: const {
          '2026-09': 68000.0,
          '2026-10': 69000.0,
        },
        tasaPPM: 1.5,
        porcentajeRecuperacionIepd: 80.0,
        ley19764TramoConfigurado: true,
        remanenteCreditoFiscalAcumulado: 500000.0,
        periodoInicioRemanente: '2026-09',
        cierresMigrados: false,
      );
      await db.collection('configuraciones_empresa').doc(empId).set(config.toMap());

      final driver = UserModel(
        uid: 'drv-1',
        email: 'chofer@demo.cl',
        nombre: 'Juan Chofer',
        rol: 'CHOFER',
        idEmpresa: empId,
        sueldoBase: 600000.0,
      );
      await db.collection('usuarios').doc(driver.uid).set(driver.toMap());

      await db.collection('viajes').doc('T-09').set(TripModel(
        id: 'T-09',
        idEmpresa: empId,
        idChofer: 'drv-1',
        idJornada: 'J-09',
        origin: 'Santiago',
        destination: 'San Antonio',
        client: 'Cliente A',
        cargoType: 'Contenedor',
        value: 1000000.0, // IVA débito = 190.000 -> rem = 310.000 -> 4.56 UTM
        billingType: 'OS',
        mandante: 'Cliente A',
        comments: '',
        status: 'Finalizado',
        startDate: DateTime(2026, 9, 10),
        totalKm: 120,
      ).toMap());

      await db.collection('viajes').doc('T-10').set(TripModel(
        id: 'T-10',
        idEmpresa: empId,
        idChofer: 'drv-1',
        idJornada: 'J-10',
        origin: 'Santiago',
        destination: 'San Antonio',
        client: 'Cliente A',
        cargoType: 'Contenedor',
        value: 1000000.0,
        billingType: 'OS',
        mandante: 'Cliente A',
        comments: '',
        status: 'Finalizado',
        startDate: DateTime(2026, 10, 10),
        totalKm: 120,
      ).toMap());

      final service = CierreMensualService(
        firestore: db,
        nowProvider: () => DateTime(2026, 11, 5),
      );
      await service.ensureBootstrapped(empId);

      // Bloquear 2026-09
      final lockedSep = await service.lockMonth(
        idEmpresa: empId,
        yearMonth: '2026-09',
        adminUid: 'admin-1',
        adminNombre: 'Admin Contador',
      );
      expect(lockedSep.locked, isTrue);
      expect(lockedSep.lockedBy, equals('admin-1'));
      expect(lockedSep.taxParamsSnapshot, isNotNull);
      expect(lockedSep.taxParamsSnapshot!['utmAplicada'], equals(68000.0));
      expect(lockedSep.nominaSnapshot, isNotNull);
      expect(lockedSep.nominaSnapshot!['choferesCount'], equals(1));

      final sepRemBefore = lockedSep.nuevoRemanenteFavor;
      final sepUtmBefore = lockedSep.remanenteUtm!;

      // Modificamos T-09 (en mes bloqueado) y T-10 (en mes abierto) y disparamos recálculo desde Sep
      await db.collection('viajes').doc('T-09').update({'value': 5000000.0});
      await db.collection('viajes').doc('T-10').update({'value': 2000000.0});
      await service.queueRecalculation(empId, DateTime(2026, 9, 10));
      await service.processPendingRecalculation(empId);

      final cierresAfter = await service.getCierresMap(empId);
      // Septiembre BLOQUEADO NO se sobrescribe
      expect(cierresAfter['2026-09']!.locked, isTrue);
      expect(cierresAfter['2026-09']!.ingresosNetos, closeTo(1000000.0, 0.01));
      expect(cierresAfter['2026-09']!.nuevoRemanenteFavor, closeTo(sepRemBefore, 0.01));
      expect(cierresAfter['2026-09']!.remanenteUtm, closeTo(sepUtmBefore, 0.001));

      // Octubre ABIERTO SÍ se recalcula encadenando el remanenteUtm intacto de Septiembre
      final expectedOctCarry = (sepUtmBefore * 69000.0).round().toDouble();
      expect(cierresAfter['2026-10']!.ingresosNetos, closeTo(2000000.0, 0.01));
      expect(cierresAfter['2026-10']!.remanenteAnterior, closeTo(expectedOctCarry, 0.01));

      // unlockMonth rechaza motivo < 5 caracteres
      await expectLater(
        service.unlockMonth(
          idEmpresa: empId,
          yearMonth: '2026-09',
          adminUid: 'admin-1',
          motivo: 'abc',
        ),
        throwsArgumentError,
      );

      // unlockMonth con motivo válido desbloquea y registra en auditoria
      await service.unlockMonth(
        idEmpresa: empId,
        yearMonth: '2026-09',
        adminUid: 'admin-1',
        motivo: 'Rectificatoria F29 solicitada por contador',
        adminNombre: 'Admin Contador',
      );

      final sepUnlocked = await service.getCierre(empId, '2026-09');
      expect(sepUnlocked, isNotNull);
      expect(sepUnlocked!.locked, isFalse);

      final auditSnap = await db
          .collection('auditoria')
          .where('idEmpresa', isEqualTo: empId)
          .where('accion', isEqualTo: 'REAPERTURA_CIERRE_MENSUAL')
          .get();
      expect(auditSnap.docs.length, equals(1));
      expect(
        auditSnap.docs.first.data()['detalles']['motivo'],
        contains('Rectificatoria F29'),
      );
    });
  });

  // ─── 9. applyRecurringExpenses idempotente (CNT-008 + CNT-003) ─────────────
  group('9. applyRecurringExpenses transaccional e idempotente (CNT-008)', () {
    test('invocarla dos veces para el mismo mes crea cada gasto recurrente exactamente 1 vez respetando isExento', () async {
      final db = FakeFirebaseFirestore();
      await db.collection('configuraciones_empresa').doc(empId).set(
        CompanyConfigModel(idEmpresa: empId).toMap(),
      );

      final repo = AdminRepository(db: db);
      final templates = [
        RecurringExpenseModel(
          id: 'rec-seguro',
          nombre: 'Seguro Flota',
          tipo: 'Seguro',
          monto: 238000.0,
          activo: true,
          // default isExento: false -> FACTURA_AFECTA
        ),
        RecurringExpenseModel(
          id: 'rec-arriendo',
          nombre: 'Arriendo Patio',
          tipo: 'Arriendo',
          monto: 450000.0,
          activo: true,
          // default isExento: true -> FACTURA_EXENTA
        ),
        RecurringExpenseModel(
          id: 'rec-inactivo',
          nombre: 'GPS Antiguo',
          tipo: 'GPS',
          monto: 15000.0,
          activo: false,
        ),
      ];

      final targetMonth = DateTime(2026, 10, 18);

      // Primera ejecución
      final createdFirst = await repo.applyRecurringExpenses(
        idEmpresa: empId,
        adminUid: 'admin-1',
        month: targetMonth,
        gastosRecurrentes: templates,
      );
      expect(createdFirst, equals(2));

      // Segunda ejecución para el mismo mes -> 0 duplicados
      final createdSecond = await repo.applyRecurringExpenses(
        idEmpresa: empId,
        adminUid: 'admin-1',
        month: DateTime(2026, 10, 25),
        gastosRecurrentes: templates,
      );
      expect(createdSecond, equals(0));

      final gastosSnap = await db
          .collection('gastos')
          .where('idEmpresa', isEqualTo: empId)
          .get();
      expect(gastosSnap.docs.length, equals(2));

      final seguroDocId = AdminRepository.recurringExpenseDocId(empId, '2026-10', 'rec-seguro');
      final arriendoDocId = AdminRepository.recurringExpenseDocId(empId, '2026-10', 'rec-arriendo');
      expect(seguroDocId, equals('rec_${empId}_2026-10_rec-seguro'));
      expect(arriendoDocId, equals('rec_${empId}_2026-10_rec-arriendo'));

      final seguroDoc = await db.collection('gastos').doc(seguroDocId).get();
      final arriendoDoc = await db.collection('gastos').doc(arriendoDocId).get();
      expect(seguroDoc.exists, isTrue);
      expect(arriendoDoc.exists, isTrue);

      final seguroExp = ExpenseModel.fromMap(seguroDoc.data()!, seguroDoc.id);
      final arriendoExp = ExpenseModel.fromMap(arriendoDoc.data()!, arriendoDoc.id);

      expect(seguroExp.isExento, isFalse);
      expect(seguroExp.tipoDocumento, equals(ExpenseModel.docFacturaAfecta));
      expect(seguroExp.date, equals(DateTime(2026, 10, 1)));

      expect(arriendoExp.isExento, isTrue);
      expect(arriendoExp.tipoDocumento, equals(ExpenseModel.docFacturaExenta));
      expect(arriendoExp.date, equals(DateTime(2026, 10, 1)));
    });
  });
}
