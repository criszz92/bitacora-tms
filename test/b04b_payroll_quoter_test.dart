import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bitacora/core/utils/chilean_financial_calculator.dart';
import 'package:bitacora/core/utils/chilean_holidays.dart';
import 'package:bitacora/core/utils/file_downloader.dart';
import 'package:bitacora/core/utils/number_utils.dart';
import 'package:bitacora/core/utils/pdf_generator.dart';
import 'package:bitacora/core/utils/tms_backbone.dart';
import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/models/cotizacion_model.dart';
import 'package:bitacora/features/admin/domain/models/incidencia_model.dart';
import 'package:bitacora/features/admin/presentation/widgets/monthly_report_exporter.dart';
import 'package:bitacora/features/auth/domain/models/company_model.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/trips/data/repositories/trip_repository.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/domain/models/viatico_model.dart';
import 'package:bitacora/features/trips/domain/services/pdf_service.dart';

void main() {
  const empId = 'emp-b04b';

  setUpAll(() async {
    await initializeDateFormatting('es_CL', null);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  UserModel makeDriver({
    String uid = 'drv-1',
    String nombre = 'Juan Pérez',
    String rut = '15.123.456-9',
    double sueldoBase = 550000,
    String tipoContrato = 'Indefinido',
    String baseImponible = 'Total',
    String tipoComision = 'porcentaje_empresa',
    double? porcentajeComisionPersonalizado,
    double tasaAFP = 10.58,
    double tasaSalud = 7.0,
    bool empresaAsumeLeyes = false,
  }) {
    return UserModel(
      uid: uid,
      email: '$uid@test.cl',
      nombre: nombre,
      rol: 'CHOFER',
      idEmpresa: empId,
      rut: rut,
      sueldoBase: sueldoBase,
      tipoContrato: tipoContrato,
      baseImponible: baseImponible,
      tipoComision: tipoComision,
      porcentajeComisionPersonalizado: porcentajeComisionPersonalizado,
      tasaAFP: tasaAFP,
      tasaSalud: tasaSalud,
      empresaAsumeLeyes: empresaAsumeLeyes,
    );
  }

  CompanyConfigModel makeConfig({
    double porcentajeComision = 10.0,
    double utm = 68000.0,
    double precioDieselNeto = 840.0,
    double tasaSIS = 1.54,
    double tasaMutual = 0.93,
    int diasLaboralesMes = 22,
    double umbralKilometrosViatico = 350.0,
    String tipoViatico = 'POR_JORNADA',
    double? porcentajeRecuperacionIepd = 80.0,
    String emisorRazonSocial = 'TRANSPORTES HEIRLOG SPA',
    String emisorRut = '76.543.210-3',
  }) {
    return CompanyConfigModel(
      idEmpresa: empId,
      porcentajeComision: porcentajeComision,
      valorUTM: utm,
      precioDieselNeto: precioDieselNeto,
      tasaSIS: tasaSIS,
      tasaMutual: tasaMutual,
      diasLaboralesMes: diasLaboralesMes,
      umbralKilometrosViatico: umbralKilometrosViatico,
      tipoViatico: tipoViatico,
      porcentajeRecuperacionIepd: porcentajeRecuperacionIepd,
      emisorRazonSocial: emisorRazonSocial,
      emisorRut: emisorRut,
    );
  }

  CompanyModel makeCompany() {
    return CompanyModel(
      id: empId,
      nombre: 'TRANSPORTES DEMO LIMITADA',
      idAdmin: 'adm-1',
      creadaEn: DateTime(2025, 1, 1),
      rut: '76.543.212-K',
    );
  }

  VehicleModel makeVehicle({
    String id = 'veh-1',
    String patente = 'ABCD-12',
    double rendimientoKmPorLitro = 3.0,
    double? costoMantenimientoPorKm = 150.0,
  }) {
    return VehicleModel(
      id: id,
      idEmpresa: empId,
      patente: patente,
      marca: 'Volvo',
      modelo: 'FH 500',
      anio: 2023,
      subtipoVehiculo: 'Tractocamión',
      rendimientoKmPorLitro: rendimientoKmPorLitro,
      costoMantenimientoPorKm: costoMantenimientoPorKm,
    );
  }

  TripModel makeTrip({
    String id = 'trip-1',
    String idChofer = 'drv-1',
    String? vehicleId = 'ABCD-12',
    String status = 'Finalizado',
    double value = 1000000.0,
    double? extraCostos,
    double? sobreEstadia,
    double? totalKm = 400.0,
    DateTime? startDate,
    DateTime? endDate,
    String client = 'Cliente Demo',
    String origin = 'Santiago',
    String destination = 'Valparaíso',
    String? guideNumber = 'G-100',
    List<Map<String, dynamic>>? tramosRelevo,
    double? comisionMontoCalculado,
  }) {
    final start = startDate ?? DateTime(2026, 5, 10, 8, 0);
    return TripModel(
      id: id,
      idEmpresa: empId,
      idChofer: idChofer,
      idJornada: 'jor-1',
      vehicleId: vehicleId,
      origin: origin,
      destination: destination,
      client: client,
      mandante: client,
      cargoType: 'Carga General',
      billingType: 'Por Viaje',
      comments: '',
      value: value,
      extraCostos: extraCostos,
      sobreEstadia: sobreEstadia,
      totalKm: totalKm,
      status: status,
      startDate: start,
      endDate: endDate ?? start.add(const Duration(hours: 6)),
      guideNumber: guideNumber,
      tramosRelevo: tramosRelevo,
      comisionMontoCalculado: comisionMontoCalculado,
    );
  }

  // ─── 1. CNT-012 & CNT-019: Pre-Liquidación v1, Base Legal, AFC Plazo Fijo y Rótulos ───
  group('1. CNT-012 / CNT-019 — Pre-Liquidación v1, AFC Plazo Fijo y Tenant PDF', () {
    test('modo legacy "Imponer sobre Sueldo Base" migra a base imponible legal (Total)', () {
      expect(CompanyConfigModel.isLegacySueldoBaseMode('Sueldo Base'), isTrue);
      expect(CompanyConfigModel.isLegacySueldoBaseMode('Imponer sobre Sueldo Base'), isTrue);
      expect(
        CompanyConfigModel.sanitizeBaseImponible('Imponer sobre Sueldo Base'),
        CompanyConfigModel.baseImponibleLegal,
      );

      final parsedConfig = CompanyConfigModel.fromMap({
        'idEmpresa': empId,
        'baseImponible': 'Imponer sobre Sueldo Base',
        'modoBaseImponible': 'Sueldo Base',
      }, empId);
      expect(parsedConfig.extras['baseImponible'], CompanyConfigModel.baseImponibleLegal);
      expect(parsedConfig.extras['modoBaseImponible'], CompanyConfigModel.baseImponibleLegal);

      final driverLegacy = makeDriver(
        sueldoBase: 550000,
        baseImponible: 'Imponer sobre Sueldo Base',
        tipoContrato: 'Indefinido',
      );
      final config = makeConfig(porcentajeComision: 10.0);
      final trips = [makeTrip(value: 2000000)]; // comisión = 200.000

      final payslip = ChileanFinancialCalculator.calculateDriverPayslip(
        driver: driverLegacy,
        config: config,
        monthlyTrips: trips,
        periodDate: DateTime(2026, 5, 1),
      );

      expect(payslip['Base Imponible Migrada'], isTrue);
      expect(payslip['Base Imponible Tipo'], CompanyConfigModel.baseImponibleLegal);

      final totalImponible = payslip['Total Imponible'] as double;
      final baseUsada = payslip['Base Imponible Usada'] as double;
      final comisiones = payslip['Comisiones'] as double;
      expect(comisiones, closeTo(200000.0, 0.01));
      expect(baseUsada, closeTo(totalImponible, 0.01));
      expect(baseUsada, greaterThan(driverLegacy.sueldoBase!));

      // Verifica desglose fijo/variable y rótulo obligatorio Decisión #1
      expect(payslip['Documento Rotulo'], ChileanFinancialCalculator.preLiquidacionBanner);
      expect(
        payslip['Documento Rotulo'].toString(),
        contains('PRE-LIQUIDACIÓN / ESTIMADOR DE COSTO LABORAL'),
      );
      expect(payslip['Imponible Fijo'], closeTo(driverLegacy.sueldoBase!, 0.01));
      expect(
        payslip['Imponible Variable'],
        closeTo(comisiones + (payslip['Gratificación Legal'] as double), 0.01),
      );
      expect(
        (payslip['Descuentos Sobre Fijo'] as double) +
            (payslip['Descuentos Sobre Variable'] as double),
        closeTo(payslip['Descuentos Legales'] as double, 0.01),
      );
    });

    test('AFC trabajador es 0% en Plazo Fijo (empleador 3.0%) y 0.6% en Indefinido (empleador 2.4%)', () {
      final config = makeConfig(porcentajeComision: 10.0);
      final trips = [makeTrip(value: 1000000)]; // comisión = 100.000

      final plazoFijoDriver = makeDriver(tipoContrato: 'Plazo Fijo');
      final indefinidoDriver = makeDriver(tipoContrato: 'Indefinido');

      final payslipPF = ChileanFinancialCalculator.calculateDriverPayslip(
        driver: plazoFijoDriver,
        config: config,
        monthlyTrips: trips,
        periodDate: DateTime(2026, 5, 1),
      );
      final payslipInd = ChileanFinancialCalculator.calculateDriverPayslip(
        driver: indefinidoDriver,
        config: config,
        monthlyTrips: trips,
        periodDate: DateTime(2026, 5, 1),
      );

      expect(payslipPF['Es Plazo Fijo'], isTrue);
      expect(payslipPF['Tasa AFC Trabajador (%)'], 0.0);
      expect(payslipPF['Seguro Cesantía (Trabajador)'], 0.0);
      expect(payslipPF['Tasa AFC Empleador (%)'], 3.0);

      expect(payslipInd['Es Plazo Fijo'], isFalse);
      expect(payslipInd['Tasa AFC Trabajador (%)'], 0.6);
      expect(
        payslipInd['Seguro Cesantía (Trabajador)'] as double,
        closeTo((payslipInd['Total Imponible'] as double) * 0.006, 0.01),
      );
      expect(payslipInd['Tasa AFC Empleador (%)'], 2.4);

      // Costo empleador mensual también refleja 3.0% vs 2.4% (+0.6% de diferencia)
      final employerCostPF = ChileanFinancialCalculator.calculateMonthlyEmployerCost(
        driver: plazoFijoDriver,
        config: config,
        monthlyTrips: trips,
        periodDate: DateTime(2026, 5, 1),
      );
      final employerCostInd = ChileanFinancialCalculator.calculateMonthlyEmployerCost(
        driver: indefinidoDriver,
        config: config,
        monthlyTrips: trips,
        periodDate: DateTime(2026, 5, 1),
      );
      final totalImp = payslipPF['Total Imponible'] as double;
      expect(employerCostPF - employerCostInd, closeTo(totalImp * 0.006, 0.5));
    });

    test('PDF de Pre-Liquidación y Comprobante de Viáticos generan bytes %PDF- válidos con tenant real', () async {
      final driver = makeDriver(tipoContrato: 'Plazo Fijo');
      final config = makeConfig(emisorRazonSocial: '', emisorRut: '');
      final company = makeCompany();
      final trips = [makeTrip(value: 800000, totalKm: 420)];

      final payslip = ChileanFinancialCalculator.calculateDriverPayslip(
        driver: driver,
        config: config,
        monthlyTrips: trips,
        viaticosYaPagados: 20000,
        viaticosPendientes: 10000,
        colacion: 40000,
        movilizacion: 30000,
        periodDate: DateTime(2026, 5, 1),
      );

      final preLiqPdf = await PdfGenerator.generateLiquidacionSueldo(
        driver: driver,
        payslipData: payslip,
        period: DateTime(2026, 5, 1),
        config: config,
        company: company,
      );
      expect(preLiqPdf.length, greaterThan(500));
      expect(String.fromCharCodes(preLiqPdf.sublist(0, 5)), '%PDF-');

      final viaticosPdf = await PdfService.buildViaticosPdfBytes(
        user: driver,
        start: DateTime(2026, 5, 1),
        end: DateTime(2026, 5, 15),
        trips: trips,
        config: config,
        company: company,
        montoTotalCongelado: 20000,
        fechaPago: DateTime(2026, 5, 16),
      );
      expect(viaticosPdf.length, greaterThan(500));
      expect(String.fromCharCodes(viaticosPdf.sublist(0, 5)), '%PDF-');
    });
  });

  // ─── 2. CNT-013: Prorrateo único resolveDriverTripShare Web↔APK y actualización tarifa ───
  group('2. CNT-013 — resolveDriverTripShare, isRealizadoOperativo y recálculo de comisión', () {
    test('relevo 60/40 retorna 0.6 para Chofer A, 0.4 para Chofer B (suma <= 1.0) y 0.0 para tercero', () {
      final relayTrip = makeTrip(
        idChofer: 'drv-B',
        totalKm: 500,
        value: 1000000,
        tramosRelevo: [
          {'conductorId': 'drv-A', 'kmRecorridos': 300.0, 'estadoTramo': 'cerrado_relevo'},
          {'conductorId': 'drv-B', 'kmRecorridos': 200.0, 'estadoTramo': 'cerrado_relevo'},
        ],
      );

      final shareA = ChileanFinancialCalculator.resolveDriverTripShare(relayTrip, 'drv-A');
      final shareB = ChileanFinancialCalculator.resolveDriverTripShare(relayTrip, 'drv-B');
      final shareC = ChileanFinancialCalculator.resolveDriverTripShare(relayTrip, 'drv-C');

      expect(shareA, closeTo(0.6, 1e-6));
      expect(shareB, closeTo(0.4, 1e-6));
      expect(shareC, 0.0);
      expect(shareA + shareB + shareC, lessThanOrEqualTo(1.0 + 1e-9));

      // Comisión exacta por conductor usando la función unificada
      final config = makeConfig(porcentajeComision: 10.0);
      final drvA = makeDriver(uid: 'drv-A');
      final drvB = makeDriver(uid: 'drv-B');
      final commA = ChileanFinancialCalculator.resolveTripCommissionForDriver(
        trip: relayTrip,
        driver: drvA,
        config: config,
      );
      final commB = ChileanFinancialCalculator.resolveTripCommissionForDriver(
        trip: relayTrip,
        driver: drvB,
        config: config,
      );
      expect(commA, closeTo(60000.0, 0.01));
      expect(commB, closeTo(40000.0, 0.01));
      expect(commA + commB, closeTo(100000.0, 0.01));
    });

    test('relevo con km = 0 prorratea equitativamente 1/N y viajes Cancelado/Programado dan comisión 0', () {
      final zeroKmRelay = makeTrip(
        idChofer: 'drv-B',
        totalKm: 0,
        tramosRelevo: [
          {'conductorId': 'drv-A', 'kmRecorridos': 0.0},
          {'conductorId': 'drv-B', 'kmRecorridos': 0.0},
        ],
      );
      expect(ChileanFinancialCalculator.resolveDriverTripShare(zeroKmRelay, 'drv-A'), closeTo(0.5, 1e-6));
      expect(ChileanFinancialCalculator.resolveDriverTripShare(zeroKmRelay, 'drv-B'), closeTo(0.5, 1e-6));

      final config = makeConfig(porcentajeComision: 10.0);
      final drv = makeDriver(uid: 'drv-1');

      for (final nonRealizedStatus in ['Cancelado', 'Programado', 'En Ruta', 'Pendiente_Aprobacion']) {
        final t = makeTrip(idChofer: 'drv-1', status: nonRealizedStatus, value: 1500000);
        expect(
          ChileanFinancialCalculator.resolveTripCommissionForDriver(
            trip: t,
            driver: drv,
            config: config,
          ),
          0.0,
          reason: 'Estado $nonRealizedStatus no debe generar comisión',
        );
      }
    });

    test('AdminRepository.updateTripMap recalcula comisionMontoCalculado porcentual al editar tarifa/extras', () async {
      final fakeDb = FakeFirebaseFirestore();
      final repo = AdminRepository(db: fakeDb);

      await fakeDb.collection('viajes').doc('t-comm').set({
        'idEmpresa': empId,
        'idChofer': 'drv-1',
        'origin': 'A',
        'destination': 'B',
        'client': 'C',
        'value': 1000000.0,
        'tarifaFlete': 1000000.0,
        'extraCostos': 0.0,
        'sobreEstadia': 0.0,
        'status': 'Finalizado',
        'startDate': DateTime(2026, 5, 10).toIso8601String(),
        'comisionTipoAplicado': 'porcentaje_empresa',
        'comisionPorcentajeAplicado': 10.0,
        'comisionMontoCalculado': 100000.0,
      });

      await repo.updateTripMap('t-comm', {
        'value': 1200000.0,
        'extraCostos': 100000.0,
        'sobreEstadia': 50000.0,
      });

      final updated = (await fakeDb.collection('viajes').doc('t-comm').get()).data()!;
      expect(updated['tarifaFlete'], 1200000.0);
      expect(updated['comisionMontoCalculado'], closeTo(135000.0, 0.01));
    });
  });

  // ─── 3. CNT-015 & CNT-018: DST, Feriados Dinámicos, Viáticos +X/-X sin doble pago ───
  group('3. CNT-015 / CNT-018 — DST Chile, Feriados Dinámicos 2027/2028 y Viáticos +X/-X', () {
    test('iteración calendario cruzando cambios de hora DST Chile (abril y septiembre) no salta ni duplica días', () {
      // Abril (cambio a horario invierno, día de 25 horas en Chile)
      final aprilDays = ChileanHolidays.getCalendarDaysInclusive(
        DateTime(2026, 4, 3),
        DateTime(2026, 4, 6),
      );
      expect(aprilDays.length, 4);
      expect(aprilDays.map((d) => d.day).toList(), [3, 4, 5, 6]);
      expect(
        ChileanHolidays.calendarDaysCountInclusive(DateTime(2026, 4, 3), DateTime(2026, 4, 6)),
        4,
      );

      // Septiembre (cambio a horario verano, día de 23 horas en Chile)
      final septDays = ChileanHolidays.getCalendarDaysInclusive(
        DateTime(2026, 9, 4),
        DateTime(2026, 9, 7),
      );
      expect(septDays.length, 4);
      expect(septDays.map((d) => d.day).toList(), [4, 5, 6, 7]);
      expect(
        ChileanHolidays.calendarDaysCountInclusive(DateTime(2026, 9, 4), DateTime(2026, 9, 7)),
        4,
      );
    });

    test('feriados dinámicos 2027 y 2028 devuelven fechas válidas (Pascua, 18/19 sep, Ley 19.668 y 20.299)', () {
      // 2027: Pascua = 28 marzo -> Viernes Santo 26 mar, Sábado Santo 27 mar
      // 18 sep 2027 = sábado -> 17 sep 2027 es feriado adicional (Ley 20.215/20.983) + 18 y 19 sep
      expect(ChileanHolidays.isFeriado(DateTime(2027, 3, 26)), isTrue);
      expect(ChileanHolidays.isFeriado(DateTime(2027, 3, 27)), isTrue);
      expect(ChileanHolidays.isFeriado(DateTime(2027, 9, 17)), isTrue);
      expect(ChileanHolidays.isFeriado(DateTime(2027, 9, 18)), isTrue);
      expect(ChileanHolidays.isFeriado(DateTime(2027, 9, 19)), isTrue);
      // San Pedro 29 jun 2027 (martes) -> lunes 28 jun 2027
      expect(ChileanHolidays.isFeriado(DateTime(2027, 6, 28)), isTrue);

      // 2028: Pascua = 16 abril -> Viernes Santo 14 abr, Sábado Santo 15 abr
      expect(ChileanHolidays.isFeriado(DateTime(2028, 4, 14)), isTrue);
      expect(ChileanHolidays.isFeriado(DateTime(2028, 4, 15)), isTrue);
      expect(ChileanHolidays.isFeriado(DateTime(2028, 9, 18)), isTrue);
      expect(ChileanHolidays.isFeriado(DateTime(2028, 9, 19)), isTrue);
      // San Pedro 29 jun 2028 (jueves) -> lunes 26 jun 2028 (Ley 19.668)
      expect(ChileanHolidays.isFeriado(DateTime(2028, 6, 26)), isTrue);
      // Iglesias Evangélicas 31 oct 2028 (martes) -> viernes 27 oct 2028 (Ley 20.299)
      expect(ChileanHolidays.isFeriado(DateTime(2028, 10, 27)), isTrue);
      expect(ChileanHolidays.isFeriado(DateTime(2028, 10, 31)), isFalse);
    });

    test('guarda endDate < startDate rechaza rango invertido y no genera bucle infinito', () async {
      final start = DateTime(2026, 5, 20);
      final end = DateTime(2026, 5, 10);

      expect(ChileanHolidays.getCalendarDaysInclusive(start, end), isEmpty);
      expect(ChileanHolidays.calendarDaysCountInclusive(start, end), 0);
      expect(ChileanHolidays.getDiasDetenidosHabiles(start, end), 0);

      // En calculateRouteProfitability no cuelga con viaje de fechas invertidas
      final invertedTrip = makeTrip(startDate: start, endDate: end);
      final routes = ChileanFinancialCalculator.calculateRouteProfitability(
        allTrips: [invertedTrip],
        allExpenses: const [],
        allDrivers: [makeDriver()],
        vehicles: [makeVehicle()],
        config: makeConfig(),
      );
      expect(routes, hasLength(1));

      // En TripRepository.saveViatico rechaza con ArgumentError
      final fakeDb = FakeFirebaseFirestore();
      final tripRepo = TripRepository(firestore: fakeDb, currentUser: makeDriver());
      final badViatico = ViaticoModel(
        id: 'v-bad',
        idChofer: 'drv-1',
        idEmpresa: empId,
        fechaInicio: start,
        fechaFin: end,
        estado: 'pendiente',
        creadoEn: DateTime.now(),
      );
      await expectLater(tripRepo.saveViatico(badViatico), throwsArgumentError);

      // En AdminRepository.getTripsForViatico retorna vacío sin error
      final adminRepo = AdminRepository(db: fakeDb);
      expect(await adminRepo.getTripsForViatico(empId, 'drv-1', start, end), isEmpty);
    });

    test('Pre-Liquidación suma (+X) y descuenta (-X) viáticos pagados (impacto \$0 en líquido) y reporta saldo pendiente aparte', () {
      final driver = makeDriver(sueldoBase: 600000);
      final config = makeConfig(porcentajeComision: 10.0);
      final trips = [makeTrip(value: 1000000, totalKm: 400)];

      final sinViaticos = ChileanFinancialCalculator.calculateDriverPayslip(
        driver: driver,
        config: config,
        monthlyTrips: trips,
        viaticosYaPagados: 0,
        viaticosPendientes: 0,
        periodDate: DateTime(2026, 5, 1),
      );
      final conViaticos = ChileanFinancialCalculator.calculateDriverPayslip(
        driver: driver,
        config: config,
        monthlyTrips: trips,
        viaticosYaPagados: 60000,
        viaticosPendientes: 25000,
        periodDate: DateTime(2026, 5, 1),
      );

      expect(conViaticos['Viáticos pagados en el período'], 60000.0);
      expect(conViaticos['Viáticos ya transferidos'], 60000.0);
      expect(conViaticos['Saldo Viáticos Pendiente'], 25000.0);
      // Impacto neto en Sueldo Líquido a transferir = $0 exacto
      expect(
        conViaticos['Sueldo Líquido'] as double,
        closeTo(sinViaticos['Sueldo Líquido'] as double, 0.001),
      );
    });

    test('getTripsForViatico usa rango exacto sin desfase ±1 día y markViaticoPaid congela montoTotal/diasPagados/tripIds', () async {
      final fakeDb = FakeFirebaseFirestore();
      final repo = AdminRepository(db: fakeDb);

      // Viaje día anterior al inicio (NO debe entrar)
      await fakeDb.collection('viajes').doc('t-prev').set({
        'idEmpresa': empId,
        'idChofer': 'drv-1',
        'origin': 'A',
        'destination': 'B',
        'client': 'C',
        'value': 100000,
        'status': 'Finalizado',
        'startDate': DateTime(2026, 5, 4, 23, 59).toIso8601String(),
      });
      // Viaje dentro del rango exacto (SÍ debe entrar)
      await fakeDb.collection('viajes').doc('t-in').set({
        'idEmpresa': empId,
        'idChofer': 'drv-1',
        'origin': 'A',
        'destination': 'B',
        'client': 'C',
        'value': 200000,
        'status': 'Finalizado',
        'startDate': DateTime(2026, 5, 10, 23, 30).toIso8601String(),
      });
      // Viaje cancelado dentro del rango (NO debe entrar por isRealizadoOperativo)
      await fakeDb.collection('viajes').doc('t-cancel').set({
        'idEmpresa': empId,
        'idChofer': 'drv-1',
        'origin': 'A',
        'destination': 'B',
        'client': 'C',
        'value': 200000,
        'status': 'Cancelado',
        'startDate': DateTime(2026, 5, 7, 10, 0).toIso8601String(),
      });
      // Viaje día siguiente al fin (NO debe entrar)
      await fakeDb.collection('viajes').doc('t-next').set({
        'idEmpresa': empId,
        'idChofer': 'drv-1',
        'origin': 'A',
        'destination': 'B',
        'client': 'C',
        'value': 300000,
        'status': 'Finalizado',
        'startDate': DateTime(2026, 5, 11, 0, 0).toIso8601String(),
      });

      final matched = await repo.getTripsForViatico(
        empId,
        'drv-1',
        DateTime(2026, 5, 5),
        DateTime(2026, 5, 10),
      );
      expect(matched.map((t) => t.id).toList(), ['t-in']);

      // Crear viático pendiente y marcarlo pagado congelando campos
      await fakeDb.collection('viaticos').doc('v-1').set(
            ViaticoModel(
              id: 'v-1',
              idChofer: 'drv-1',
              idEmpresa: empId,
              fechaInicio: DateTime(2026, 5, 5),
              fechaFin: DateTime(2026, 5, 10),
              estado: 'pendiente',
              creadoEn: DateTime(2026, 5, 10),
            ).toMap(),
          );

      await repo.markViaticoPaid('v-1', 20000.0, diasPagados: 1, tripIds: const ['t-in']);
      final snap = await fakeDb.collection('viaticos').doc('v-1').get();
      final data = snap.data()!;
      expect(data['estado'], 'pagado');
      expect(data['montoTotal'], 20000.0);
      expect(data['diasPagados'], 1);
      expect(data['tripIds'], ['t-in']);
      expect(data['fechaPago'], isNotNull);
      // Margen seguro respecto al límite <= 15 de firestore.rules
      expect(data.keys.length, lessThanOrEqualTo(10));

      // Intentar pagar de nuevo un comprobante ya pagado no altera el monto congelado
      await repo.markViaticoPaid('v-1', 999999.0, diasPagados: 99, tripIds: const ['other']);
      final snapAfter = await fakeDb.collection('viaticos').doc('v-1').get();
      expect(snapAfter.data()!['montoTotal'], 20000.0);
      expect(snapAfter.data()!['diasPagados'], 1);
    });
  });

  // ─── 4. CNT-009 & CNT-021: Cotizador (Diésel Art. 15, IVA separado, Tarifa Mínima, CPK) ───
  group('4. CNT-009 / CNT-021 — Cotizador cuadrado, Art. 15 D.L. 825, Tarifa Mínima y CPK', () {
    test('resolveFuelBaseNetPricePerLiter resta IEPD antes de dividir por 1.19 (preserva CNT-041)', () {
      const utm = 68000.0;
      const litros = 100.0;
      const precioBomba = 1100.0;
      final fuelExp = ExpenseModel(
        id: 'fuel-1',
        idEmpresa: empId,
        idChofer: 'drv-1',
        idJornada: 'jor-1',
        amount: precioBomba * litros, // 110.000
        type: 'Combustible',
        litros: litros,
        date: DateTime(2026, 5, 10),
        description: 'Copec',
        status: 'Aprobado',
        tipoDocumento: ExpenseModel.docFacturaAfecta,
      );
      const iepdPorLitro = 1.5 * utm / 1000.0; // 102.0
      final expectedBaseNeto = (precioBomba - iepdPorLitro) / 1.19;

      final actual = TmsBackbone.resolveFuelBaseNetPricePerLiter(
        fuelExp,
        utmValue: utm,
      );
      expect(actual, closeTo(expectedBaseNeto, 1e-6));
    });

    test('calculateTripQuote cuadra costoNetoTotal + utilidadNeta == tarifaNeta, tarifaMinima y CPK', () {
      final config = makeConfig(porcentajeComision: 10.0, utm: 68000.0, porcentajeRecuperacionIepd: 80.0);
      final driver = makeDriver(sueldoBase: 550000);
      final vehicle = makeVehicle(rendimientoKmPorLitro: 3.0, costoMantenimientoPorKm: 150.0);

      final fuelExp = ExpenseModel(
        id: 'fuel-ref',
        idEmpresa: empId,
        idChofer: 'drv-1',
        idJornada: 'jor-1',
        amount: 110000.0,
        type: 'Combustible',
        litros: 100.0,
        date: DateTime(2026, 5, 10),
        description: 'Copec',
        status: 'Aprobado',
        tipoDocumento: ExpenseModel.docFacturaAfecta,
      );
      final dieselBaseNeto = TmsBackbone.resolveFuelBaseNetPricePerLiter(
        fuelExp,
        utmValue: 68000.0,
      );

      final quote = ChileanFinancialCalculator.calculateTripQuote(
        driver: driver,
        vehicle: vehicle,
        config: config,
        kmPosicionamiento: 50,
        kmRuta: 250,
        tarifaPropuesta: 900000,
        precioDieselNeto: dieselBaseNeto,
        peajes: 35000,
        viaticoManual: 20000,
        diasViaje: 1,
        margenObjetivo: 25.0,
        customUtmValue: 68000.0,
        periodDate: DateTime(2026, 5, 10),
      );

      // Cuadratura neta exacta (IVA NO contaminando la utilidad operacional)
      expect(
        quote['costoNetoTotal']! + quote['utilidadNeta']!,
        closeTo(900000.0, 0.01),
      );
      expect(quote['ivaDebito'], closeTo(900000.0 * 0.19, 0.01));
      expect(
        quote['ivaNetoTraslacion'],
        closeTo(quote['ivaDebito']! - quote['creditoIvaCombustible']!, 0.01),
      );

      // Tarifa mínima sugerida = costoSinComision / (1 - m - c)
      final expectedMinTariff = quote['costoSinComision']! / (1.0 - 0.25 - 0.10);
      expect(quote['tarifaMinimaInviable'], 0.0);
      expect(quote['tarifaMinimaSugerida'], closeTo(expectedMinTariff, 0.01));

      // CPK = costoNetoTotal / kmTotal (separado de tarifaPorKm)
      expect(quote['kmTotal'], 300.0);
      expect(quote['cpk'], closeTo(quote['costoNetoTotal']! / 300.0, 1e-6));
      expect(quote['tarifaPorKm'], closeTo(900000.0 / 300.0, 1e-6));
      expect(quote['cpk'], isNot(closeTo(quote['tarifaPorKm']!, 1.0)));

      // Guarda m + c >= 1.0 no produce división por cero, NaN, Infinity ni negativo
      final inviable = ChileanFinancialCalculator.calculateTripQuote(
        driver: driver,
        vehicle: vehicle,
        config: config,
        kmPosicionamiento: 0,
        kmRuta: 300,
        tarifaPropuesta: 500000,
        precioDieselNeto: dieselBaseNeto,
        peajes: 10000,
        viaticoManual: 10000,
        diasViaje: 1,
        margenObjetivo: 92.0, // 92% + 10% comisión = 102% >= 100%
        customUtmValue: 68000.0,
        periodDate: DateTime(2026, 5, 10),
      );
      expect(inviable['tarifaMinimaInviable'], 1.0);
      expect(inviable['tarifaMinimaSugerida'], 0.0);
      expect(inviable['tarifaMinimaSugerida']!.isFinite, isTrue);

      // CotizacionModel.fromMap preserva 'cpk' sin leer 'tarifaPorKm'
      final cot = CotizacionModel.fromMap({
        'idEmpresa': empId,
        'origen': 'Stgo',
        'destino': 'Valpo',
        'kmTotal': 300,
        'tarifaPropuesta': 900000,
        'costoTotalReal': 600000,
        'margenNetoReal': 300000,
        'margenPorcentaje': 33.3,
        'tarifaPorKm': 3000,
        'cpk': 2000,
      }, 'cot-1');
      expect(cot.cpk, 2000.0);
    });
  });

  // ─── 5. CNT-011 & SEC-021: Redondeo sin -$0, sanitizeCsvCell y BOM UTF-8 ───
  group('5. CNT-011 / SEC-021 — Formato CLP sin -\$0, Anti-Inyección CSV y BOM UTF-8', () {
    test('formatClp y formatCurrency jamás imprimen -\$0 ni -0', () {
      expect(NumberUtils.formatClp(-0.2), '\$0');
      expect(NumberUtils.formatClp(-0.49), '\$0');
      expect(NumberUtils.formatClp(-0.0), '\$0');
      expect(NumberUtils.formatClp(-0.5), '-\$1');
      expect(NumberUtils.formatClp(1500000.4), '\$1.500.000');
      expect(NumberUtils.formatCurrency(-0.2), '0');
      expect(NumberUtils.formatCsvInt(-0.2), '0');
      expect(NumberUtils.formatCsvDecimal(-0.001, decimals: 1), '0,0');
    });

    test('sanitizeCsvCell neutraliza fórmulas =, +, -, @, tab y CR (SEC-021)', () {
      expect(NumberUtils.sanitizeCsvCell('=1+1'), "'=1+1");
      expect(NumberUtils.sanitizeCsvCell('+CMD|\' /C calc\'!A0'), "'+CMD|' /C calc'!A0");
      expect(NumberUtils.sanitizeCsvCell('-2+3'), "'-2+3");
      expect(NumberUtils.sanitizeCsvCell('@SUM(A1:A5)'), "'@SUM(A1:A5)");
      expect(NumberUtils.sanitizeCsvCell('   =HYPERLINK("http://evil")'), '"\'   =HYPERLINK(""http://evil"")"');
      expect(NumberUtils.sanitizeCsvCell('\t=1+1'), "'\t=1+1");
      expect(NumberUtils.sanitizeCsvCell('Cliente; "S.A."'), '"Cliente; ""S.A."""');
      expect(NumberUtils.sanitizeCsvCell('Transporte Normal'), 'Transporte Normal');
    });

    test('buildMonthlyReportCsv comienza con BOM UTF-8, usa ; y sanitiza celdas maliciosas', () {
      final config = makeConfig();
      final company = makeCompany();
      final evilTrip = makeTrip(
        id: 't-evil',
        client: '=1+1',
        origin: '+CMD',
        destination: '-2+3',
        guideNumber: '@SUM(A1)',
        value: 150000.6,
        totalKm: 123.45,
      );
      final cancelledTrip = makeTrip(
        id: 't-cancelled',
        status: 'Cancelado',
        client: 'NoDebeAparecer',
      );

      final csv = MonthlyReportExporter.buildMonthlyReportCsv(
        selectedMonth: DateTime(2026, 5, 1),
        config: config,
        summary: {
          'totalIngresos': 150001.0,
          'totalGastos': 50000.0,
          'gastosNetos': 42017.0,
          'costosPersonal': 20000.0,
          'utilidadNeta': 87984.0,
          'margenNetoPorcentaje': 58.66,
          'impuestoF29Estimado': 15000.0,
          'totalKmFlota': 123.45,
        },
        monthlyTrips: [evilTrip, cancelledTrip],
        monthlyExpenses: const [],
        vehicles: [makeVehicle()],
        incidencias: const [],
        drivers: [makeDriver()],
        routeStats: const [],
        vehicleStats: const [],
        company: company,
      );

      expect(csv.startsWith('\uFEFF'), isTrue);
      expect(encodeCsvWithBom('A;B').sublist(0, 3), [0xEF, 0xBB, 0xBF]);
      expect(csv, contains("'=1+1"));
      expect(csv, contains("'+CMD"));
      expect(csv, contains("'-2+3"));
      expect(csv, contains("'@SUM(A1)"));
      expect(csv, contains(';150001;')); // redondeo .round() entero sin .0
      expect(csv, contains(';123,5;')); // decimal chileno con coma
      expect(csv, isNot(contains('NoDebeAparecer'))); // excluye Cancelado
    });
  });

  // ─── 6. CNT-024, CNT-022, CNT-023 & CNT-020: PDF MultiPage sin crash, Prorrateo, Neto y Bloqueo KM ───
  group('6. CNT-024 / CNT-022 / CNT-023 / CNT-020 — PDF MultiPage, Prorrateo, Neto y Bloqueo KM', () {
    test('buildMonthlyReportPdfBytes con h["f29Empresa"] == null y 60 viajes genera PDF válido sin excepción', () async {
      final config = makeConfig();
      final company = makeCompany();
      final drivers = [makeDriver()];
      final vehicles = [makeVehicle()];
      final trips = List.generate(
        60,
        (i) => makeTrip(
          id: 't-$i',
          startDate: DateTime(2026, 5, (i % 28) + 1, 8, 0),
          value: 500000.0 + i * 1000,
          totalKm: 220.0,
          guideNumber: 'G-${1000 + i}',
        ),
      );

      final summary = ChileanFinancialCalculator.calculateCompanySummary(
        allDrivers: drivers,
        monthlyTrips: trips,
        directExpenses: const [],
        config: config,
        vehicles: vehicles,
        periodDate: DateTime(2026, 5, 1),
      );

      final bytes = await MonthlyReportExporter.buildMonthlyReportPdfBytes(
        selectedMonth: DateTime(2026, 5, 1),
        config: config,
        summary: summary,
        monthlyTrips: trips,
        monthlyExpenses: const [],
        vehicles: vehicles,
        incidencias: [
          IncidenciaModel(
            id: 'inc-1',
            idEmpresa: empId,
            vehicleId: 'veh-1',
            vehiclePatente: 'ABCD-12',
            idChofer: 'drv-1',
            choferNombre: 'Juan Pérez',
            tipo: 'Mecánica',
            descripcion: 'Mantención preventiva',
            fecha: DateTime(2026, 5, 4),
            fechaIngresoTaller: DateTime(2026, 5, 4),
            fechaResolucion: DateTime(2026, 5, 5),
            estado: 'Solucionado',
          ),
        ],
        drivers: drivers,
        routeStats: [
          {
            'ruta': 'Santiago -> Valparaíso',
            'frecuencia': 60,
            'ingreso': 31770000.0,
            'costo': 18000000.0,
            'margen': 13770000.0,
            'rentabilidad': 43.3,
          },
        ],
        vehicleStats: [
          {
            'patente': 'ABCD-12',
            'modelo': 'Volvo FH 500',
            'viajes': 60,
            'km': 13200.0,
            'litros': 4400.0,
            'rendimiento': 3.0,
            'diasTaller': 2,
            'tasaDisponibilidad': 91.0,
            'gastoTallerReal': 450000.0,
            'desgasteTeorico': 1980000.0,
          },
        ],
        // Simula historial con f29Empresa y f29 en null (causa del crash CNT-024)
        history3Months: [
          {
            'mes': 'Marzo',
            'ingresos': 10000000.0,
            'egresos': 7000000.0,
            'utilidad': 3000000.0,
            'f29Empresa': null,
            'f29': null,
          },
          {
            'mes': 'Abril',
            'ingresos': 12000000.0,
            'egresos': 8000000.0,
            'utilidad': 4000000.0,
          },
        ],
        company: company,
        selectedVehiclePatente: 'ABCD-12',
      );

      expect(bytes.length, greaterThan(1500));
      expect(String.fromCharCodes(bytes.sublist(0, 5)), '%PDF-');
    });

    test('computeDriverProrationForVehicle prorratea nómina por vehículo y mantenimiento usa base NETA (CNT-022 / CNT-023)', () {
      final drv = makeDriver(uid: 'drv-1', sueldoBase: 600000);
      final config = makeConfig(porcentajeComision: 0.0);
      final vehA = makeVehicle(id: 'veh-a', patente: 'VEH-A');
      final trips = [
        makeTrip(id: 't1', vehicleId: 'VEH-A', totalKm: 300),
        makeTrip(id: 't2', vehicleId: 'VEH-B', totalKm: 300),
        makeTrip(id: 't3', vehicleId: 'VEH-B', totalKm: 300),
        makeTrip(id: 't4', vehicleId: 'VEH-B', totalKm: 300),
      ];

      final weightsA = ChileanFinancialCalculator.computeDriverProrationForVehicle(
        vehicle: vehA,
        allDrivers: [drv],
        allCompanyMonthlyTrips: trips,
      );
      expect(weightsA['drv-1'], closeTo(0.25, 1e-6));

      // Mantenimiento con FACTURA_AFECTA $119.000 bruto -> costo real mantenimiento = $100.000 neto
      final maintExpense = ExpenseModel(
        id: 'exp-m1',
        idEmpresa: empId,
        idChofer: 'drv-1',
        idJornada: 'jor-1',
        amount: 119000.0,
        type: 'Mantenimiento',
        date: DateTime(2026, 5, 10),
        description: 'Cambio de filtros',
        status: 'Aprobado',
        vehicleId: 'VEH-A',
        tipoDocumento: ExpenseModel.docFacturaAfecta,
      );

      final summary = ChileanFinancialCalculator.calculateCompanySummary(
        allDrivers: [drv],
        monthlyTrips: [trips.first],
        directExpenses: [maintExpense],
        config: config,
        periodDate: DateTime(2026, 5, 1),
        driverProrationWeights: weightsA,
      );
      expect(summary['mantenimientoRealEjecutado'], closeTo(100000.0, 1.0));
      expect(summary['totalViajes'], 1.0);
    });

    test('TripRepository.updateTripDetails bloquea edición de KM/Guía en viajes liquidados, facturados, pagados o cancelados (CNT-020)', () async {
      final fakeDb = FakeFirebaseFirestore();
      final driver = makeDriver(uid: 'drv-1');
      final repo = TripRepository(firestore: fakeDb, currentUser: driver);

      for (final lockedStatus in ['Liquidada', 'Facturada', 'Pagada', 'Cancelado', 'Pendiente_Aprobacion']) {
        final docId = 'trip-$lockedStatus';
        await fakeDb.collection('viajes').doc(docId).set({
          'idEmpresa': empId,
          'idChofer': 'drv-1',
          'origin': 'A',
          'destination': 'B',
          'client': 'C',
          'value': 500000,
          'totalKm': 200.0,
          'status': lockedStatus,
          'startDate': DateTime(2026, 5, 10).toIso8601String(),
        });

        await expectLater(
          repo.updateTripDetails(docId, totalKm: 999.0, guideNumber: 'HACK-1'),
          throwsStateError,
          reason: 'Estado $lockedStatus debe rechazar modificación por chofer',
        );
      }

      // En estado Finalizado (no liquidado aún), el update sí es permitido
      await fakeDb.collection('viajes').doc('trip-open').set({
        'idEmpresa': empId,
        'idChofer': 'drv-1',
        'origin': 'A',
        'destination': 'B',
        'client': 'C',
        'value': 500000,
        'totalKm': 200.0,
        'status': 'Finalizado',
        'startDate': DateTime(2026, 5, 10).toIso8601String(),
      });
      await repo.updateTripDetails('trip-open', totalKm: 215.5, guideNumber: 'G-215');
      final openSnap = await fakeDb.collection('viajes').doc('trip-open').get();
      expect(openSnap.data()!['totalKm'], 215.5);
      expect(openSnap.data()!['guideNumber'], 'G-215');
    });
  });
}
