import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:bitacora/core/utils/chilean_financial_calculator.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/services/cierre_mensual_service.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';

void main() {
  const empId = 'emp-test';

  Future<void> seedEmpresa({
    required FakeFirebaseFirestore db,
    double remanenteInicial = 1000000.0,
    String? periodoInicioRemanente = '2026-09',
  }) async {
    final config = CompanyConfigModel(
      idEmpresa: empId,
      valorUTM: 66000,
      tasaPPM: 1.5,
      porcentajeRecuperacionIepd: 80.0,
      remanenteCreditoFiscalAcumulado: remanenteInicial,
      periodoInicioRemanente: periodoInicioRemanente,
      cierresMigrados: false,
    );
    await db.collection('configuraciones_empresa').doc(empId).set(config.toMap());
  }

  Future<void> seedTrip(FakeFirebaseFirestore db, String id, DateTime date, double value) async {
    final trip = TripModel(
      id: id,
      idEmpresa: empId,
      idChofer: 'driver-1',
      idJornada: 'J-1',
      origin: 'Santiago',
      destination: 'San Antonio',
      client: 'Cliente Test',
      cargoType: 'Contenedor',
      value: value,
      billingType: 'OS',
      mandante: 'Cliente Test',
      comments: '',
      status: 'Finalizado',
      startDate: date,
      totalKm: 120,
    );
    await db.collection('viajes').doc(id).set(trip.toMap());
  }

  Future<void> seedExpense(FakeFirebaseFirestore db, String id, DateTime date, double amount) async {
    final exp = ExpenseModel(
      id: id,
      idEmpresa: empId,
      idChofer: 'driver-1',
      idJornada: 'J-1',
      amount: amount,
      type: 'Mantenimiento / Taller',
      date: date,
      description: 'Repuestos',
      status: 'Pagado',
      isExento: false,
    );
    await db.collection('gastos').doc(id).set(exp.toMap());
  }

  group('CierreMensualService', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('(a) bootstrapping desde mes-ancla con 3 meses históricos', () async {
      final db = FakeFirebaseFirestore();
      await seedEmpresa(db: db, remanenteInicial: 500000.0, periodoInicioRemanente: '2026-09');
      await seedTrip(db, 'T-09', DateTime(2026, 9, 10), 1000000); // IVA deb = 190.000 -> rem = 310.000
      await seedTrip(db, 'T-10', DateTime(2026, 10, 10), 1000000); // IVA deb = 190.000 -> rem = 120.000
      await seedTrip(db, 'T-11', DateTime(2026, 11, 10), 1000000); // IVA deb = 190.000 -> rem = 0, F29 IVA = 70.000

      // Fecha actual simulada en Diciembre 2026
      final service = CierreMensualService(
        firestore: db,
        nowProvider: () => DateTime(2026, 12, 5),
      );

      final res = await service.ensureBootstrapped(empId);
      expect(res.needsAnchorPrompt, isFalse);
      expect(res.migratedCount, equals(3));

      final cierres = await service.getCierresMap(empId);
      expect(cierres.keys.toSet(), equals({'2026-09', '2026-10', '2026-11'}));
      // Art. 27 D.L. 825 (CNT-007): el remanente se convierte a UTM (2 dec.) y se reajusta al mes siguiente
      expect(cierres['2026-09']!.remanenteAnterior, closeTo(500000.0, 0.01));
      expect(cierres['2026-09']!.nuevoRemanenteFavor, closeTo(310000.0, 0.01));
      expect(cierres['2026-09']!.remanenteUtm, closeTo(4.70, 0.001)); // 310.000 / 66.000 = 4.70 UTM
      expect(cierres['2026-10']!.remanenteAnterior, closeTo(310200.0, 0.01)); // 4.70 * 66.000
      expect(cierres['2026-10']!.nuevoRemanenteFavor, closeTo(120200.0, 0.01));
      expect(cierres['2026-10']!.remanenteUtm, closeTo(1.82, 0.001)); // 120.200 / 66.000 = 1.82 UTM
      expect(cierres['2026-11']!.remanenteAnterior, closeTo(120120.0, 0.01)); // 1.82 * 66.000
      expect(cierres['2026-11']!.nuevoRemanenteFavor, closeTo(0.0, 0.01));
    });

    test('(b) cascada al editar viaje de mes anterior actualizando el remanente siguiente', () async {
      final db = FakeFirebaseFirestore();
      await seedEmpresa(db: db, remanenteInicial: 600000.0, periodoInicioRemanente: '2026-09');
      await seedTrip(db, 'T-09', DateTime(2026, 9, 10), 1000000);
      await seedTrip(db, 'T-10', DateTime(2026, 10, 10), 1000000);
      await seedTrip(db, 'T-11', DateTime(2026, 11, 10), 1000000);

      final service = CierreMensualService(
        firestore: db,
        nowProvider: () => DateTime(2026, 12, 5),
      );
      await service.ensureBootstrapped(empId);

      // Editamos el viaje de Octubre 2026 (sube de 1.000.000 a 2.000.000 -> IVA deb sube +190.000)
      await db.collection('viajes').doc('T-10').update({'value': 2000000});
      await service.queueRecalculation(empId, DateTime(2026, 10, 10));
      await service.processPendingRecalculation(empId);

      final cierres = await service.getCierresMap(empId);
      // Septiembre intacto (600.000 - 190.000 = 410.000 -> 6.21 UTM)
      expect(cierres['2026-09']!.nuevoRemanenteFavor, closeTo(410000.0, 0.01));
      expect(cierres['2026-09']!.remanenteUtm, closeTo(6.21, 0.001));
      // Octubre recalculado con remanente reajustado (6.21 * 66.000 = 409.860 - 380.000 = 29.860 -> 0.45 UTM)
      expect(cierres['2026-10']!.nuevoRemanenteFavor, closeTo(29860.0, 0.01));
      expect(cierres['2026-10']!.remanenteUtm, closeTo(0.45, 0.001));
      // Noviembre recalculado en cascada: 0.45 * 66.000 = 29.700
      expect(cierres['2026-11']!.remanenteAnterior, closeTo(29700.0, 0.01));
    });

    test('(c) idempotencia al ejecutar bootstrapping dos veces', () async {
      final db = FakeFirebaseFirestore();
      await seedEmpresa(db: db, remanenteInicial: 500000.0, periodoInicioRemanente: '2026-09');
      await seedTrip(db, 'T-09', DateTime(2026, 9, 10), 1000000);
      await seedTrip(db, 'T-10', DateTime(2026, 10, 10), 1000000);
      await seedTrip(db, 'T-11', DateTime(2026, 11, 10), 1000000);

      final service = CierreMensualService(
        firestore: db,
        nowProvider: () => DateTime(2026, 12, 5),
      );
      final firstRun = await service.ensureBootstrapped(empId);
      final cierresAfterFirst = await service.getCierresMap(empId);

      final secondRun = await service.ensureBootstrapped(empId);
      final cierresAfterSecond = await service.getCierresMap(empId);

      expect(firstRun.migratedCount, equals(3));
      expect(secondRun.alreadyMigrated, isTrue);
      expect(secondRun.migratedCount, equals(0));
      expect(cierresAfterSecond['2026-11']!.remanenteAnterior,
          equals(cierresAfterFirst['2026-11']!.remanenteAnterior));
      expect(cierresAfterSecond['2026-11']!.nuevoRemanenteFavor,
          equals(cierresAfterFirst['2026-11']!.nuevoRemanenteFavor));
    });

    test('(d) edición de gasto de hace 3 meses actualiza en cadena todos los meses intermedios hasta el actual', () async {
      final db = FakeFirebaseFirestore();
      await seedEmpresa(db: db, remanenteInicial: 100000.0, periodoInicioRemanente: '2026-09');
      await seedTrip(db, 'T-09', DateTime(2026, 9, 10), 1000000);  // IVA deb 190.000
      await seedExpense(db, 'E-09', DateTime(2026, 9, 12), 119000); // IVA cred 19.000
      await seedTrip(db, 'T-10', DateTime(2026, 10, 10), 500000);  // IVA deb 95.000
      await seedTrip(db, 'T-11', DateTime(2026, 11, 10), 500000);  // IVA deb 95.000

      final service = CierreMensualService(
        firestore: db,
        nowProvider: () => DateTime(2026, 12, 5),
      );
      await service.ensureBootstrapped(empId);

      // Editamos el gasto de Septiembre (hace 3 meses desde Dic 2026): sube de $119.000 a $1.190.000 (IVA créd = 190.000)
      await db.collection('gastos').doc('E-09').update({'amount': 1190000});
      await service.queueRecalculation(empId, DateTime(2026, 9, 12));
      await service.processPendingRecalculation(empId);

      final cierres = await service.getCierresMap(empId);
      // Sep: 100.000 + 190.000 - 190.000 = 100.000 nuevoRemanenteFavor -> 1.52 UTM
      expect(cierres['2026-09']!.nuevoRemanenteFavor, closeTo(100000.0, 0.01));
      expect(cierres['2026-09']!.remanenteUtm, closeTo(1.52, 0.001));
      // Oct: remAnt = 1.52 * 66.000 = 100.320, IVA deb = 95.000 -> nuevoRem = 5.320 -> 0.08 UTM
      expect(cierres['2026-10']!.remanenteAnterior, closeTo(100320.0, 0.01));
      expect(cierres['2026-10']!.nuevoRemanenteFavor, closeTo(5320.0, 0.01));
      expect(cierres['2026-10']!.remanenteUtm, closeTo(0.08, 0.001));
      // Nov (último mes cerrado previo a Dic): remAnt = 0.08 * 66.000 = 5.280, IVA deb = 95.000 -> nuevoRem = 0
      expect(cierres['2026-11']!.remanenteAnterior, closeTo(5280.0, 0.01));
      expect(cierres['2026-11']!.nuevoRemanenteFavor, closeTo(0.0, 0.01));
      // Lock limpiado al terminar y sin meses huérfanos
      expect(cierres.keys.toSet(), equals({'2026-09', '2026-10', '2026-11'}));
      final lockSnap = await db.collection(CierreMensualService.lockCollection).doc(empId).get();
      expect(lockSnap.exists, isFalse);
    });

    test('(verificación Noviembre 2026) preserva cifras tributarias SII exactas', () {
      // Escenario Noviembre 2026:
      // Ingresos Netos = 4.799.121 -> IVA Débito = 911.833, PPM (1.5%) = 71.987
      // Combustible + gastos afectos tales que IVA Crédito = 328.962 y Beneficio Ley 19.764 (80%) = 123.403
      // Remanente Anterior = 3.117.834 -> Balance = 911.833 - 328.962 - 123.403 - 3.117.834 = -2.658.366
      const utmNov2026 = 69000.0;
      // iepdTotal necesario para beneficio 123.403 al 80% = 154.253.75 -> litros = 154253.75 / (1.5 * 69000 / 1000) = 1490.3744
      const litros = 123403.0 / (0.80 * (1.5 * utmNov2026 / 1000.0));
      const iepd = litros * (1.5 * utmNov2026 / 1000.0);
      // baseBrutaAfecta tal que IVA Crédito = 328.962 -> baseBrutaAfecta = 328962 / 0.19 * 1.19
      const baseBrutaAfecta = (328962.0 / 0.19) * 1.19;
      const montoBrutoCombustible = baseBrutaAfecta + iepd;

      final config = CompanyConfigModel(
        idEmpresa: empId,
        valorUTM: utmNov2026,
        tasaPPM: 1.5,
        porcentajeRecuperacionIepd: 80.0,
        remanenteCreditoFiscalAcumulado: 3117834.0,
      );

      final summary = ChileanFinancialCalculator.calculateCompanySummary(
        allDrivers: const [],
        monthlyTrips: [
          TripModel(
            id: 'T-NOV',
            idEmpresa: empId,
            idChofer: 'driver-1',
            idJornada: 'J-NOV',
            origin: 'Base',
            destination: 'Puerto',
            client: 'Mandante',
            cargoType: 'Contenedor',
            value: 911833.0 / 0.19,
            billingType: 'OS',
            mandante: 'Mandante',
            comments: '',
            status: 'Finalizado',
            startDate: DateTime(2026, 11, 15),
            totalKm: 400,
          ),
        ],
        directExpenses: [
          ExpenseModel(
            id: 'E-NOV',
            idEmpresa: empId,
            idChofer: 'driver-1',
            idJornada: 'J-NOV',
            amount: montoBrutoCombustible,
            type: 'Combustible',
            litros: litros,
            date: DateTime(2026, 11, 15),
            description: 'Diésel Noviembre',
            status: 'Pagado',
            isExento: false,
          ),
        ],
        config: config,
        customUtmValue: utmNov2026,
        customRemanenteAnterior: 3117834.0,
      );

      expect(summary['ivaDebito']!.round(), equals(911833));
      expect(summary['ivaCredito']!.round(), equals(328962));
      expect(summary['recuperacionDiesel']!.round(), equals(123403));
      expect(summary['remanenteAnterior']!.round(), equals(3117834));
      expect(summary['totalF29Pagar']!.round(), equals(71987));
      expect(summary['nuevoRemanenteFavor']!.round(), equals(2658366));
    });

    test('(e) heartbeat de lock renueva updatedAt a los 25 s y cancela el timer en finally', () {
      fakeAsync((async) {
        final db = FakeFirebaseFirestore();
        final service = CierreMensualService(
          firestore: db,
          nowProvider: () => clock.now(),
        );
        final lockRef = db
            .collection(CierreMensualService.lockCollection)
            .doc(CierreMensualService.lockDocIdFor(empId));

        String? initialUpdatedAt;
        String? renewedUpdatedAt;
        bool completed = false;

        service.runWithLockForTest<void>(
          idEmpresa: empId,
          action: (_) async {
            final snapInit = await lockRef.get();
            initialUpdatedAt = snapInit.data()?['updatedAt']?.toString();
            await Future.delayed(const Duration(seconds: 35));
          },
        ).then((_) => completed = true);

        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 30));
        async.flushMicrotasks();

        expect(completed, isFalse);
        expect(async.pendingTimers.isNotEmpty, isTrue);

        lockRef.get().then((snap) {
          renewedUpdatedAt = snap.data()?['updatedAt']?.toString();
        });
        async.flushMicrotasks();

        expect(initialUpdatedAt, isNotNull);
        expect(renewedUpdatedAt, isNotNull);
        expect(
          DateTime.parse(renewedUpdatedAt!).isAfter(DateTime.parse(initialUpdatedAt!)),
          isTrue,
        );

        async.elapse(const Duration(seconds: 10));
        async.flushMicrotasks();

        expect(completed, isTrue);
        expect(async.pendingTimers, isEmpty);

        bool lockExistsAfter = true;
        lockRef.get().then((snap) => lockExistsAfter = snap.exists);
        async.flushMicrotasks();
        expect(lockExistsAfter, isFalse);
      });
    });

    test('(f) lock fail-closed: expiresAt null o corrupto se trata como bloqueo vigente', () async {
      final db = FakeFirebaseFirestore();
      final service = CierreMensualService(
        firestore: db,
        nowProvider: () => DateTime(2026, 12, 1, 10, 0),
      );
      await db
          .collection(CierreMensualService.lockCollection)
          .doc(CierreMensualService.lockDocIdFor(empId))
          .set({
        'idEmpresa': empId,
        'lockOwnerId': 'otro-dispositivo',
        'expiresAt': null,
      });

      await expectLater(
        service.runWithLockForTest<void>(
          idEmpresa: empId,
          action: (_) async {},
        ),
        throwsA(isA<CierreLockBusyException>()),
      );
    });

    test('(g) contención de lock conserva cola en SharedPreferences y emite lockBusy en statusStream', () async {
      SharedPreferences.setMockInitialValues({
        CierreMensualService.pendingPrefsKey(empId): '2026-10',
      });
      final db = FakeFirebaseFirestore();
      await seedEmpresa(db: db);
      final now = DateTime(2026, 12, 1, 10, 0);
      await db
          .collection(CierreMensualService.lockCollection)
          .doc(CierreMensualService.lockDocIdFor(empId))
          .set({
        'idEmpresa': empId,
        'lockOwnerId': 'otro-admin',
        'expiresAt': now.add(const Duration(seconds: 45)).toIso8601String(),
      });

      final service = CierreMensualService(
        firestore: db,
        nowProvider: () => now,
      );
      final events = <CierreRecalcStatus>[];
      final sub = CierreMensualService.statusStream.listen(events.add);

      bool? callbackSuccess;
      String? callbackError;
      final count = await service.processPendingRecalculation(
        empId,
        onFinished: (success, error) {
          callbackSuccess = success;
          callbackError = error;
        },
      );
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();

      expect(count, equals(0));
      expect(callbackSuccess, isFalse);
      expect(callbackError, contains('Lock de cierres mensuales ocupado'));

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(CierreMensualService.pendingPrefsKey(empId)), equals('2026-10'));
      expect(events.any((e) => e.idEmpresa == empId && !e.success && e.lockBusy), isTrue);
    });
  });
}
