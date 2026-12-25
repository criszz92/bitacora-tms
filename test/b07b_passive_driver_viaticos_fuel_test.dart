import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bitacora/core/utils/chilean_financial_calculator.dart';
import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/services/cierre_mensual_service.dart';
import 'package:bitacora/features/admin/presentation/widgets/remuneraciones_view.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/trips/data/repositories/trip_repository.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/domain/models/viatico_model.dart';

const _empId = 'emp-b07b';
const _adminUid = 'admin-web-1';
const _passiveUid = 'pasivo_emp_b07b_001';

UserModel _passiveDriver({
  String uid = _passiveUid,
  String idEmpresa = _empId,
  double montoViaticoLocal = 20000.0,
  double montoViaticoLargo = 30000.0,
}) =>
    UserModel(
      uid: uid,
      idEmpresa: idEmpresa,
      email: 'pasivo@empresa.cl',
      nombre: 'Carlos Soto (Pasivo)',
      rol: 'CHOFER',
      modoOperacion: UserModel.modoPasivoWeb,
      patenteAsignada: 'TRAC-64',
      sueldoBase: 550000,
      montoViaticoLocal: montoViaticoLocal,
      montoViaticoLargo: montoViaticoLargo,
      activo: true,
      estadoLaboral: 'activo',
    );

CompanyConfigModel _companyConfig() => CompanyConfigModel(
      idEmpresa: _empId,
      umbralKilometrosViatico: 100,
      tipoViatico: 'POR_JORNADA',
    );

TripModel _makeTrip({
  required String id,
  required DateTime startDate,
  DateTime? endDate,
  String idChofer = _passiveUid,
  String status = 'Finalizado',
  String vehicleId = 'TRAC-64',
  String? patenteRemolque,
  double value = 300000,
  double totalKm = 50,
  List<String> participantesUids = const [],
}) =>
    TripModel(
      id: id,
      idEmpresa: _empId,
      idChofer: idChofer,
      idJornada: 'WEB_ADMIN',
      origin: 'PUERTO SAN VICENTE',
      destination: 'CHILLAN',
      puntoDescarga: 'CHILLAN',
      status: status,
      startDate: startDate,
      endDate: endDate ?? startDate.add(const Duration(hours: 3)),
      cargoType: 'completo',
      tipoOperacion: 'importacion',
      client: 'CLIENTE B07B',
      mandante: 'MANDANTE B07B',
      value: value,
      tarifaFlete: value,
      totalKm: totalKm,
      billingType: 'OS',
      vehicleId: vehicleId,
      patenteRemolque: patenteRemolque,
      comments: '',
      participantesUids: participantesUids.isNotEmpty ? participantesUids : [idChofer],
    );

Future<void> _seedDriver(FakeFirebaseFirestore db, UserModel driver) async {
  await db.collection('usuarios').doc(driver.uid).set(driver.toMap());
}

Future<void> _seedTrip(FakeFirebaseFirestore db, TripModel trip) async {
  await db.collection('viajes').doc(trip.id).set(trip.toMap());
}

Future<void> _seedVehicle(FakeFirebaseFirestore db, VehicleModel vehicle) async {
  await db.collection('vehiculos').doc(vehicle.id).set(vehicle.toMap());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('B07B-1 — AdminRepository.createViatico 100% Web para Chofer Pasivo (ARQ-008, CNT-015/018)', () {
    test('calcula viajes realizados en rango exacto (sin ±1 día), excluye Cancelado/Programado y congela estado pagado', () async {
      final db = FakeFirebaseFirestore();
      final cierre = CierreMensualService(
        firestore: db,
        nowProvider: () => DateTime(2026, 12, 20),
      );
      addTearDown(cierre.dispose);
      final repo = AdminRepository(db: db, cierreService: cierre);
      final driver = _passiveDriver();
      final config = _companyConfig();
      await _seedDriver(db, driver);

      // Viaje fuera del rango (día anterior 23:55 -> NO debe entrar por eliminación de ±1 día)
      await _seedTrip(
        db,
        _makeTrip(id: 'trip-before', startDate: DateTime(2026, 10, 4, 23, 55)),
      );
      // Viaje válido dentro del rango (lunes 5 oct — local 50 km -> $20.000)
      await _seedTrip(
        db,
        _makeTrip(id: 'trip-ok-1', startDate: DateTime(2026, 10, 5, 8, 30), totalKm: 50),
      );
      // Viaje válido dentro del rango (martes 6 oct — local 50 km -> $20.000)
      await _seedTrip(
        db,
        _makeTrip(id: 'trip-ok-2', startDate: DateTime(2026, 10, 6, 14, 0), totalKm: 50),
      );
      // Viaje Cancelado dentro del rango -> DEBE excluirse
      await _seedTrip(
        db,
        _makeTrip(
          id: 'trip-cancel',
          startDate: DateTime(2026, 10, 7, 9, 0),
          status: 'Cancelado',
        ),
      );
      // Viaje Programado dentro del rango -> DEBE excluirse
      await _seedTrip(
        db,
        _makeTrip(
          id: 'trip-prog',
          startDate: DateTime(2026, 10, 8, 9, 0),
          status: 'Programado',
        ),
      );
      // Viaje fuera del rango (día siguiente 00:05 -> NO debe entrar)
      await _seedTrip(
        db,
        _makeTrip(id: 'trip-after', startDate: DateTime(2026, 10, 10, 0, 5)),
      );

      final fechaPago = DateTime(2026, 10, 12, 11, 30);
      final created = await repo.createViatico(
        idEmpresa: _empId,
        idChofer: driver.uid,
        startDate: DateTime(2026, 10, 5),
        endDate: DateTime(2026, 10, 9),
        marcarPagado: true,
        fechaPago: fechaPago,
        configOverride: config,
        adminUid: _adminUid,
        adminNombre: 'Admin Web',
      );

      expect(created.estado, 'pagado');
      expect(created.montoTotal, 40000.0);
      expect(created.diasPagados, 2);
      expect(created.tripIds, unorderedEquals(['trip-ok-1', 'trip-ok-2']));
      expect(created.creadoDesdeWeb, isTrue);
      expect(created.creadoPorAdminUid, _adminUid);

      // Verificar congelamiento directo en Firestore (incluye Timestamp en fechaPago y auditoría)
      final snap = await db.collection('viaticos').doc(created.id).get();
      expect(snap.exists, isTrue);
      final raw = snap.data()!;
      expect(raw['estado'], 'pagado');
      expect(raw['montoTotal'], 40000.0);
      expect(raw['diasPagados'], 2);
      expect(raw['tripIds'], unorderedEquals(['trip-ok-1', 'trip-ok-2']));
      expect(raw['fechaPago'], isA<Timestamp>());
      expect(raw['creadoDesdeWeb'], isTrue);
      expect(raw['creadoPorAdminUid'], _adminUid);
      expect(raw.keys.length, lessThanOrEqualTo(12));

      final audits = await db.collection('auditoria').get();
      expect(audits.docs.length, 1);
      expect(audits.docs.first.data()['accion'], 'CREACION_Y_PAGO_VIATICO_WEB');
      expect(audits.docs.first.data()['fecha'], isA<Timestamp>());
    });

    test('rechaza montoTotal <= 0, rechaza endDate < startDate y bloquea traslape contra viático existente', () async {
      final db = FakeFirebaseFirestore();
      final cierre = CierreMensualService(
        firestore: db,
        nowProvider: () => DateTime(2026, 12, 20),
      );
      addTearDown(cierre.dispose);
      final repo = AdminRepository(db: db, cierreService: cierre);
      final driver = _passiveDriver();
      final config = _companyConfig();
      await _seedDriver(db, driver);

      // 1. Rechaza endDate < startDate
      await expectLater(
        repo.createViatico(
          idEmpresa: _empId,
          idChofer: driver.uid,
          startDate: DateTime(2026, 10, 10),
          endDate: DateTime(2026, 10, 5),
          marcarPagado: true,
          configOverride: config,
          adminUid: _adminUid,
        ),
        throwsA(isA<ArgumentError>()),
      );

      // 2. Rechaza montoTotal <= 0 (sin viajes realizados en el rango y sin ajuste manual)
      await expectLater(
        repo.createViatico(
          idEmpresa: _empId,
          idChofer: driver.uid,
          startDate: DateTime(2026, 10, 1),
          endDate: DateTime(2026, 10, 3),
          marcarPagado: true,
          configOverride: config,
          adminUid: _adminUid,
        ),
        throwsA(isA<ArgumentError>()),
      );

      // 3. Crear viático pagado válido para 5..7 oct y luego intentar traslapar 7..9 oct
      await _seedTrip(db, _makeTrip(id: 'trip-oct-5', startDate: DateTime(2026, 10, 5, 9, 0)));
      await _seedTrip(db, _makeTrip(id: 'trip-oct-8', startDate: DateTime(2026, 10, 8, 9, 0)));

      final first = await repo.createViatico(
        idEmpresa: _empId,
        idChofer: driver.uid,
        startDate: DateTime(2026, 10, 5),
        endDate: DateTime(2026, 10, 7),
        marcarPagado: true,
        fechaPago: DateTime(2026, 10, 7),
        configOverride: config,
        adminUid: _adminUid,
      );
      expect(first.estado, 'pagado');

      // Intento traslapado (comparte 7 oct) debe bloquearse con StateError
      await expectLater(
        repo.createViatico(
          idEmpresa: _empId,
          idChofer: driver.uid,
          startDate: DateTime(2026, 10, 7),
          endDate: DateTime(2026, 10, 9),
          marcarPagado: false,
          configOverride: config,
          adminUid: _adminUid,
        ),
        throwsA(isA<StateError>()),
      );

      // Rango contiguo sin traslape (8..9 oct) en modo pendiente sí debe permitirse
      final second = await repo.createViatico(
        idEmpresa: _empId,
        idChofer: driver.uid,
        startDate: DateTime(2026, 10, 8),
        endDate: DateTime(2026, 10, 9),
        marcarPagado: false,
        configOverride: config,
        adminUid: _adminUid,
      );
      expect(second.estado, 'pendiente');
      expect(second.montoTotal, 20000.0);
      expect(second.fechaPago, isNull);
    });
  });

  group('B07B-2 — Cuadratura Pre-Liquidación (RemuneracionesView + ChileanFinancialCalculator)', () {
    test('viático Web pagado entra en (+X / -X) con impacto \$0 en Sueldo Líquido y rebaja Saldo Pendiente', () async {
      final db = FakeFirebaseFirestore();
      final cierre = CierreMensualService(
        firestore: db,
        nowProvider: () => DateTime(2026, 12, 20),
      );
      addTearDown(cierre.dispose);
      final repo = AdminRepository(db: db, cierreService: cierre);
      final driver = _passiveDriver(montoViaticoLocal: 20000, montoViaticoLargo: 30000);
      final config = _companyConfig();
      await _seedDriver(db, driver);

      final t1 = _makeTrip(id: 'trip-nov-1', startDate: DateTime(2026, 11, 2, 9, 0), totalKm: 50); // $20k
      final t2 = _makeTrip(id: 'trip-nov-2', startDate: DateTime(2026, 11, 3, 9, 0), totalKm: 50); // $20k
      final t3 = _makeTrip(id: 'trip-nov-3', startDate: DateTime(2026, 11, 16, 9, 0), totalKm: 50); // $20k (sin pagar)
      for (final t in [t1, t2, t3]) {
        await _seedTrip(db, t);
      }

      final paidWebViatico = await repo.createViatico(
        idEmpresa: _empId,
        idChofer: driver.uid,
        startDate: DateTime(2026, 11, 2),
        endDate: DateTime(2026, 11, 4),
        marcarPagado: true,
        fechaPago: DateTime(2026, 11, 10, 12, 0),
        configOverride: config,
        adminUid: _adminUid,
      );

      // Releer desde Firestore exactamente como lo hace adminViaticosProvider
      final storedSnap = await db.collection('viaticos').doc(paidWebViatico.id).get();
      final loadedViatico = ViaticoModel.fromMap(storedSnap.data()!, storedSnap.id);

      final period = DateTime(2026, 11, 1);
      final summary = RemuneracionesView.computeDriverViaticosForMonth(
        driver: driver,
        currentMonth: period,
        monthlyTrips: [t1, t2, t3],
        allViaticos: [loadedViatico],
        config: config,
      );

      expect(summary.totalViaticosPagados, 40000.0);
      expect(summary.saldoViaticosPendiente, 20000.0);
      expect(summary.uncoveredTrips.map((t) => t.id), ['trip-nov-3']);

      final payslipWithViatico = ChileanFinancialCalculator.calculateDriverPayslip(
        driver: driver,
        config: config,
        monthlyTrips: [t1, t2, t3],
        viaticosYaPagados: summary.totalViaticosPagados,
        viaticosPendientes: summary.saldoViaticosPendiente,
        periodDate: period,
      );
      final payslipZeroViatico = ChileanFinancialCalculator.calculateDriverPayslip(
        driver: driver,
        config: config,
        monthlyTrips: [t1, t2, t3],
        viaticosYaPagados: 0,
        viaticosPendientes: 60000,
        periodDate: period,
      );

      expect(payslipWithViatico['Viáticos pagados en el período'], 40000.0);
      expect(payslipWithViatico['Viáticos ya transferidos'], 40000.0);
      expect(payslipWithViatico['Saldo Viáticos Pendiente'], 20000.0);
      // Impacto neto en Sueldo Líquido por viáticos ya transferidos == $0
      expect(payslipWithViatico['Sueldo Líquido'], payslipZeroViatico['Sueldo Líquido']);
    });
  });

  group('B07B-3 — Diésel Web para Tracto (CAMION) con Estanque Digital vía recordFuelExpense', () {
    test('carga parcial acumula litrosParcialesAcumulados y Full Tank Web calibra km/L, reinicia acumulador y encola recálculo', () async {
      final db = FakeFirebaseFirestore();
      final cierre = CierreMensualService(
        firestore: db,
        nowProvider: () => DateTime(2026, 12, 20),
      );
      addTearDown(cierre.dispose);
      final tripRepo = TripRepository(firestore: db, cierreService: cierre);
      final adminRepo = AdminRepository(db: db, cierreService: cierre);

      final tractor = VehicleModel(
        id: 'veh-trac-64',
        idEmpresa: _empId,
        patente: 'TRAC-64',
        tipoUnidad: 'tractocamion',
        subtipoVehiculo: 'Tractocamión',
        capacidadEstanqueLitros: 600,
        currentOdometer: 100000,
        tanqueCalibrado: true,
        ultimoLlenadoKm: 100000,
        ultimoLlenadoFecha: DateTime(2026, 11, 1),
        litrosParcialesAcumulados: 0.0,
      );
      await _seedVehicle(db, tractor);

      // Rechazo > 105% de capacidad (600 * 1.05 = 630 L)
      await expectLater(
        adminRepo.createWebExpense(
          expense: ExpenseModel(
            id: 'exp-overcap',
            idEmpresa: _empId,
            idChofer: _passiveUid,
            idJornada: 'WEB_ADMIN',
            amount: 700000,
            type: 'Combustible',
            litros: 650,
            date: DateTime(2026, 11, 3),
            description: 'Sobre capacidad',
            status: 'Pagado',
            vehicleId: tractor.id,
            destinoCombustible: 'CAMION',
            tipoDocumento: ExpenseModel.docFacturaAfecta,
            regimenCombustible: ExpenseModel.regimenCamion,
          ),
          adminUid: _adminUid,
          targetVehicle: tractor,
          tripRepository: tripRepo,
        ),
        throwsA(isA<ArgumentError>()),
      );

      // 1. Carga PARCIAL Web: 100 L a 100.300 km
      final partialRes = await adminRepo.createWebExpense(
        expense: ExpenseModel(
          id: 'exp-fuel-partial',
          idEmpresa: _empId,
          idChofer: _passiveUid,
          idJornada: 'WEB_ADMIN',
          amount: 110000,
          type: 'Combustible',
          litros: 100,
          date: DateTime(2026, 11, 5),
          description: 'Carga parcial Copec',
          status: 'Pagado',
          vehicleId: tractor.id,
          destinoCombustible: 'CAMION',
          isFullTank: false,
          odometerAtFill: 100300,
          tipoDocumento: ExpenseModel.docFacturaAfecta,
          regimenCombustible: ExpenseModel.regimenCamion,
        ),
        adminUid: _adminUid,
        adminNombre: 'Admin Web',
        targetVehicle: tractor,
        tripRepository: tripRepo,
      );
      expect(partialRes.saved, isTrue);

      final vehAfterPartial = VehicleModel.fromMap(
        (await db.collection('vehiculos').doc(tractor.id).get()).data()!,
        tractor.id,
      );
      expect(vehAfterPartial.litrosParcialesAcumulados, 100.0);
      expect(vehAfterPartial.currentOdometer, 100300.0);

      // 2. Carga FULL TANK Web: 200 L a 100.900 km -> deltaKm = 900 km, totalLiters = 100 + 200 = 300 L -> 3.00 km/L
      final fullRes = await adminRepo.createWebExpense(
        expense: ExpenseModel(
          id: 'exp-fuel-full',
          idEmpresa: _empId,
          idChofer: _passiveUid,
          idJornada: 'WEB_ADMIN',
          amount: 220000,
          type: 'Combustible',
          litros: 200,
          date: DateTime(2026, 11, 10),
          description: 'Full Tank Ruta 5',
          status: 'Pagado',
          vehicleId: tractor.id,
          destinoCombustible: 'CAMION',
          isFullTank: true,
          odometerAtFill: 100900,
          tipoDocumento: ExpenseModel.docFacturaAfecta,
          regimenCombustible: ExpenseModel.regimenCamion,
        ),
        adminUid: _adminUid,
        adminNombre: 'Admin Web',
        targetVehicle: vehAfterPartial,
        tripRepository: tripRepo,
      );

      expect(fullRes.saved, isTrue);
      expect(fullRes.fuelResult?.rendimientoTramo, 3.0);
      expect(fullRes.fuelResult?.litrosIntermediosAplicados, 100.0);
      expect(fullRes.expense?.tipoDocumento, ExpenseModel.docFacturaAfecta);
      expect(fullRes.expense?.regimenCombustible, ExpenseModel.regimenCamion);
      expect(fullRes.expense?.creadoDesdeWeb, isTrue);
      expect(fullRes.expense?.creadoPorAdminUid, _adminUid);

      final vehAfterFull = VehicleModel.fromMap(
        (await db.collection('vehiculos').doc(tractor.id).get()).data()!,
        tractor.id,
      );
      expect(vehAfterFull.tanqueCalibrado, isTrue);
      expect(vehAfterFull.ultimoLlenadoKm, 100900.0);
      expect(vehAfterFull.ultimoRendimientoReal, 3.0);
      expect(vehAfterFull.litrosParcialesAcumulados, 0.0);
      expect(vehAfterFull.tanqueAuxiliarCalibrado, isFalse);

      // Auditoría + recálculo histórico encolado para 2026-11
      final audits = await db.collection('auditoria').get();
      expect(audits.docs.length, 2);
      expect(audits.docs.last.data()['accion'], 'REGISTRO_COMBUSTIBLE_WEB');
      expect(audits.docs.last.data()['fecha'], isA<Timestamp>());

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(CierreMensualService.pendingPrefsKey(_empId)), '2026-11');
    });
  });

  group('B07B-4 — Diésel Web para Semirremolque / Genset (AUXILIAR)', () {
    test('Full Tank Auxiliar actualiza L/h y horómetro sin tocar estanque principal, y protege contra deltaHoras <= 0', () async {
      final db = FakeFirebaseFirestore();
      final cierre = CierreMensualService(
        firestore: db,
        nowProvider: () => DateTime(2026, 12, 20),
      );
      addTearDown(cierre.dispose);
      final tripRepo = TripRepository(firestore: db, cierreService: cierre);
      final adminRepo = AdminRepository(db: db, cierreService: cierre);

      final gensetTrailer = VehicleModel(
        id: 'semi-gen-01',
        idEmpresa: _empId,
        patente: 'RMPL-88',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Frigorífico',
        tieneEquipoAuxiliar: true,
        tipoEquipoAuxiliar: 'Genset',
        identificadorAuxiliar: 'GEN-01',
        capacidadEstanqueAuxiliar: 200,
        consumoHoraAuxiliar: 3.0,
        horometroActualAuxiliar: 500.0,
        tanqueAuxiliarCalibrado: true,
        ultimoLlenadoHorometroAuxiliar: 500.0,
        ultimoLlenadoFechaAuxiliar: DateTime(2026, 11, 1),
        litrosParcialesAuxiliarAcumulados: 0.0,
        // Campos del tracto que JAMÁS deben tocarse
        tanqueCalibrado: false,
        ultimoLlenadoKm: null,
        litrosParcialesAcumulados: 42.0,
      );
      await _seedVehicle(db, gensetTrailer);

      // 1. Carga parcial auxiliar: 30 L a 510 hrs
      await adminRepo.createWebExpense(
        expense: ExpenseModel(
          id: 'exp-aux-partial',
          idEmpresa: _empId,
          idChofer: _passiveUid,
          idJornada: 'WEB_ADMIN',
          amount: 33000,
          type: 'Combustible',
          litros: 30,
          date: DateTime(2026, 11, 4),
          description: 'Parcial Genset',
          status: 'Pagado',
          vehicleId: gensetTrailer.id,
          destinoCombustible: 'AUXILIAR',
          isFullTank: false,
          horometroAtFill: 510.0,
          tipoDocumento: ExpenseModel.docFacturaAfecta,
        ),
        adminUid: _adminUid,
        targetVehicle: gensetTrailer,
        tripRepository: tripRepo,
      );

      final semiAfterPartial = VehicleModel.fromMap(
        (await db.collection('vehiculos').doc(gensetTrailer.id).get()).data()!,
        gensetTrailer.id,
      );
      expect(semiAfterPartial.litrosParcialesAuxiliarAcumulados, 30.0);
      expect(semiAfterPartial.litrosParcialesAcumulados, 42.0); // intacto

      // 2. Full Tank auxiliar: 50 L a 525 hrs -> deltaHoras = 25 h, totalLiters = 80 L -> 3.20 L/h
      final auxFullRes = await adminRepo.createWebExpense(
        expense: ExpenseModel(
          id: 'exp-aux-full',
          idEmpresa: _empId,
          idChofer: _passiveUid,
          idJornada: 'WEB_ADMIN',
          amount: 55000,
          type: 'Combustible',
          litros: 50,
          date: DateTime(2026, 11, 8),
          description: 'Full Tank Genset',
          status: 'Pagado',
          vehicleId: gensetTrailer.id,
          destinoCombustible: 'AUXILIAR',
          isFullTank: true,
          horometroAtFill: 525.0,
          tipoDocumento: ExpenseModel.docFacturaAfecta,
        ),
        adminUid: _adminUid,
        targetVehicle: semiAfterPartial,
        tripRepository: tripRepo,
      );

      expect(auxFullRes.saved, isTrue);
      expect(auxFullRes.expense?.destinoCombustible, 'AUXILIAR');
      expect(auxFullRes.expense?.regimenCombustible, ExpenseModel.regimenAuxiliarGenset);
      expect(auxFullRes.fuelResult?.rendimientoTramo, 3.2);

      final semiAfterFull = VehicleModel.fromMap(
        (await db.collection('vehiculos').doc(gensetTrailer.id).get()).data()!,
        gensetTrailer.id,
      );
      expect(semiAfterFull.tanqueAuxiliarCalibrado, isTrue);
      expect(semiAfterFull.ultimoLlenadoHorometroAuxiliar, 525.0);
      expect(semiAfterFull.ultimoRendimientoAuxiliarLph, 3.2);
      expect(semiAfterFull.litrosParcialesAuxiliarAcumulados, 0.0);
      // Estanque principal NO fue tocado
      expect(semiAfterFull.tanqueCalibrado, isFalse);
      expect(semiAfterFull.ultimoLlenadoKm, isNull);
      expect(semiAfterFull.litrosParcialesAcumulados, 42.0);

      // 3. Protección contra deltaHoras <= 0 (mismo horómetro 525.0 h)
      final zeroDeltaRes = await adminRepo.createWebExpense(
        expense: ExpenseModel(
          id: 'exp-aux-zero-delta',
          idEmpresa: _empId,
          idChofer: _passiveUid,
          idJornada: 'WEB_ADMIN',
          amount: 22000,
          type: 'Combustible',
          litros: 20,
          date: DateTime(2026, 11, 9),
          description: 'Full Tank sin avance horómetro',
          status: 'Pagado',
          vehicleId: gensetTrailer.id,
          destinoCombustible: 'AUXILIAR',
          isFullTank: true,
          horometroAtFill: 525.0,
          tipoDocumento: ExpenseModel.docFacturaAfecta,
        ),
        adminUid: _adminUid,
        targetVehicle: semiAfterFull,
        tripRepository: tripRepo,
      );

      expect(zeroDeltaRes.saved, isTrue);
      expect(zeroDeltaRes.isWarning, isTrue);
      expect(zeroDeltaRes.fuelResult?.rendimientoTramo, isNull);

      final semiAfterZero = VehicleModel.fromMap(
        (await db.collection('vehiculos').doc(gensetTrailer.id).get()).data()!,
        gensetTrailer.id,
      );
      expect(semiAfterZero.ultimoRendimientoAuxiliarLph, 3.2); // preservado
    });
  });

  group('B07B-5 — Peaje Web con tripId: exento obligatorio + deduplicación CNT-036', () {
    test('guarda isExento=true + COMPROBANTE_PEAJE y bloquea duplicado equivalente en el mismo viaje', () async {
      final db = FakeFirebaseFirestore();
      final cierre = CierreMensualService(
        firestore: db,
        nowProvider: () => DateTime(2026, 12, 20),
      );
      addTearDown(cierre.dispose);
      final tripRepo = TripRepository(firestore: db, cierreService: cierre);
      final adminRepo = AdminRepository(db: db, cierreService: cierre);
      final tripDate = DateTime(2026, 11, 12, 10, 0);
      await _seedVehicle(
        db,
        VehicleModel(id: 'veh-trac-64', idEmpresa: _empId, patente: 'TRAC-64'),
      );

      final firstRes = await adminRepo.createWebExpense(
        expense: ExpenseModel(
          id: 'exp-peaje-1',
          idEmpresa: _empId,
          idChofer: _passiveUid,
          idJornada: 'WEB_ADMIN',
          tripId: 'trip-peaje-1',
          amount: 14500,
          type: 'Peaje',
          date: tripDate,
          description: 'Peaje Troncal Quinta',
          status: 'Pagado',
          vehicleId: 'TRAC-64',
          // Intento deliberado erróneo de marcarlo afecto -> debe forzarse exento + COMPROBANTE_PEAJE
          isExento: false,
          tipoDocumento: ExpenseModel.docFacturaAfecta,
        ),
        adminUid: _adminUid,
        adminNombre: 'Admin Web',
        tripStartDate: tripDate,
        tripRepository: tripRepo,
      );

      expect(firstRes.saved, isTrue);
      expect(firstRes.expense?.isExento, isTrue);
      expect(firstRes.expense?.tipoDocumento, ExpenseModel.docComprobantePeaje);
      expect(firstRes.expense?.creadoDesdeWeb, isTrue);
      expect(firstRes.expense?.creadoPorAdminUid, _adminUid);

      // Segundo peaje equivalente en el mismo viaje (incluso sin chofer o con distinto formato de texto) -> bloqueado
      final dupRes = await adminRepo.createWebExpense(
        expense: ExpenseModel(
          id: 'exp-peaje-2',
          idEmpresa: _empId,
          idChofer: '',
          idJornada: 'WEB_ADMIN',
          tripId: 'trip-peaje-1',
          amount: 14500,
          type: 'Peaje',
          date: tripDate.add(const Duration(minutes: 5)),
          description: 'Plaza Quinta (Ruta 5 Sur)',
          status: 'Pagado',
          vehicleId: 'TRAC-64',
        ),
        adminUid: _adminUid,
        tripStartDate: tripDate,
        tripRepository: tripRepo,
      );

      expect(dupRes.saved, isFalse);
      expect(dupRes.isWarning, isTrue);

      final storedTolls = await db.collection('gastos').get();
      expect(storedTolls.docs.length, 1);
      expect(storedTolls.docs.first.data()['isExento'], isTrue);
      expect(storedTolls.docs.first.data()['tipoDocumento'], ExpenseModel.docComprobantePeaje);
    });
  });

  group('B07B-6 — Verificación firestore.rules (márgenes >= 5) y firestore.indexes.json (24 índices)', () {
    test('márgenes de keys().size() >= 5 en viaticos, gastos y vehiculos, CHOFER bloqueado en campos Web, y 24 índices intactos', () {
      final rules = File('firestore.rules').readAsStringSync();

      // 1. Conteo máximo real de claves tras B07B
      final maxWebViatico = ViaticoModel(
        id: 'v-max',
        idChofer: _passiveUid,
        idEmpresa: _empId,
        fechaInicio: DateTime(2026, 11, 1),
        fechaFin: DateTime(2026, 11, 5),
        estado: 'pagado',
        creadoEn: DateTime(2026, 11, 6),
        montoTotal: 60000,
        fechaPago: DateTime(2026, 11, 6),
        diasPagados: 3,
        tripIds: const ['t1', 't2'],
        creadoDesdeWeb: true,
        creadoPorAdminUid: _adminUid,
      ).toMap();
      expect(maxWebViatico.length, 12);

      final maxWebExpense = ExpenseModel(
        id: 'e-max',
        idEmpresa: _empId,
        idChofer: _passiveUid,
        idJornada: 'WEB_ADMIN',
        tripId: 't1',
        amount: 250000,
        type: 'Combustible',
        litros: 200,
        date: DateTime(2026, 11, 6),
        description: 'Full Tank',
        status: 'Pagado',
        vehicleId: 'veh-1',
        destinoCombustible: 'CAMION',
        isFullTank: true,
        odometerAtFill: 100500,
        horometroAtFill: 500,
        kmRecorridosTramo: 500,
        rendimientoTramo: 2.5,
        litrosCargasIntermedias: 50,
        onboardComputerL100km: 38.0,
        variacionComputadorPct: 2.0,
        isExento: false,
        customIva: 35000,
        tipoDocumento: ExpenseModel.docFacturaAfecta,
        regimenCombustible: ExpenseModel.regimenCamion,
        iepdFactura: 18000,
        peajeFingerprint: 'trip:t1|quinta',
        creadoDesdeWeb: true,
        creadoPorAdminUid: _adminUid,
      ).toMap();
      expect(maxWebExpense.length, 28);

      final maxVehicle = VehicleModel(
        id: 'veh-max',
        idEmpresa: _empId,
        patente: 'ABCD-12',
      ).toMap();
      expect(maxVehicle.length, 53);

      // 2. Extraer topes de firestore.rules y confirmar margen >= 5 (actualizados en Bloque 2A / 2B)
      final viaticosMatch = RegExp(
        r'function canCreateViatico\(docId\)[\s\S]*?d\.keys\(\)\.size\(\)\s*<=\s*(\d+)',
      ).firstMatch(rules);
      final gastosMatch = RegExp(
        r'function canCreateGasto\(\)[\s\S]*?d\.keys\(\)\.size\(\)\s*<=\s*(\d+)',
      ).firstMatch(rules);
      final vehiculosMatch = RegExp(
        r'match /vehiculos/\{docId\}[\s\S]*?request\.resource\.data\.keys\(\)\.size\(\)\s*<=\s*(\d+)',
      ).firstMatch(rules);

      expect(viaticosMatch, isNotNull);
      expect(gastosMatch, isNotNull);
      expect(vehiculosMatch, isNotNull);

      final viaticosCap = int.parse(viaticosMatch!.group(1)!);
      final gastosCap = int.parse(gastosMatch!.group(1)!);
      final vehiculosCap = int.parse(vehiculosMatch!.group(1)!);

      expect(viaticosCap, 38);
      expect(viaticosCap - maxWebViatico.length, greaterThanOrEqualTo(5));

      expect(gastosCap, 54);
      expect(gastosCap - maxWebExpense.length, greaterThanOrEqualTo(5));

      expect(vehiculosCap, 65);
      expect(vehiculosCap - maxVehicle.length, greaterThanOrEqualTo(5)); // 12 >= 5

      // 3. Confirmar validación de creadoPorAdminUid y bloqueo de CHOFER en viaticos y gastos
      final viaticosBlock = RegExp(r'function canCreateViatico\(docId\)[\s\S]*?match /vehiculos/\{docId\}')
          .firstMatch(rules)
          ?.group(0);
      expect(viaticosBlock, isNotNull);
      expect(viaticosBlock, contains("validOptionalString(d, 'creadoPorAdminUid', 128)"));
      expect(viaticosBlock, contains("!('creadoDesdeWeb' in d)"));

      final gastosBlock = RegExp(r'function canCreateGasto\(\)[\s\S]*?function canCreateJornada\(\)')
          .firstMatch(rules)
          ?.group(0);
      expect(gastosBlock, isNotNull);
      expect(gastosBlock, contains("validOptionalString(d, 'creadoPorAdminUid', 128)"));
      expect(gastosBlock, contains("!('creadoDesdeWeb' in d)"));

      // 4. Confirmar 24 índices intactos en firestore.indexes.json
      final indexesJson =
          jsonDecode(File('firestore.indexes.json').readAsStringSync()) as Map<String, dynamic>;
      final indexes = indexesJson['indexes'] as List<dynamic>;
      expect(indexes.length, 24);
    });
  });
}
