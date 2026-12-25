import 'dart:convert';
import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:bitacora/core/models/payment_record.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/core/utils/pdf_generator.dart';
import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/services/viatico_automation_service.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/admin/presentation/widgets/conductores_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/payment_tray_filter_bar.dart';
import 'package:bitacora/features/admin/presentation/widgets/registrar_pago_modal.dart';
import 'package:bitacora/features/admin/presentation/widgets/web_create_viatico_dialog.dart';
import 'package:bitacora/features/auth/domain/models/company_model.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/features/driver/presentation/screens/viaticos_request_screen.dart';
import 'package:bitacora/features/trips/data/repositories/trip_repository.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/viatico_model.dart';
import 'package:bitacora/features/trips/presentation/providers/trip_provider.dart';

void main() {
  setUpAll(() async {
    await initializeDateFormatting('es_CL', null);
  });

  group('Bloque 2B — Modelos y Motor ViaticoAutomationService', () {
    test('UserModel resuelve modalidad efectiva con transición programada y omite campos default en legacy', () {
      final legacy = UserModel.fromMap({
        'idEmpresa': 'emp_1',
        'email': 'c@e.cl',
        'nombre': 'Chofer Legacy',
        'rol': 'CHOFER',
      }, 'drv_legacy');
      expect(legacy.modalidadViatico, UserModel.modalidadViaticoManual);
      expect(legacy.isAutomaticViaticoMode(), isFalse);
      expect(legacy.toMap().containsKey('modalidadViatico'), isFalse);

      final scheduled = legacy.copyWith(
        modalidadViatico: UserModel.modalidadViaticoManual,
        modalidadViaticoPendiente: UserModel.modalidadViaticoQuincenal,
        modalidadVigenteDesde: DateTime(2026, 12, 16),
      );
      expect(
        scheduled.effectiveModalidadViatico(now: DateTime(2026, 12, 15)),
        UserModel.modalidadViaticoManual,
      );
      expect(
        scheduled.effectiveModalidadViatico(now: DateTime(2026, 12, 16)),
        UserModel.modalidadViaticoQuincenal,
      );
      expect(scheduled.isAutomaticViaticoMode(now: DateTime(2026, 12, 16)), isTrue);
      expect(scheduled.toMap()['modalidadViaticoPendiente'], 'QUINCENAL');
      expect(scheduled.toMap()['modalidadVigenteDesde'], isA<Timestamp>());
    });

    test('ViaticoAutomationService resuelve ciclos SEMANAL, QUINCENAL y MENSUAL + ID determinista y omisión de \$0', () {
      final wed = DateTime(2026, 12, 16); // Miércoles 16 Dic 2026
      final sem = ViaticoAutomationService.resolveCurrentCycle(UserModel.modalidadViaticoSemanal, wed)!;
      expect(sem.start, DateTime(2026, 12, 14)); // Lunes
      expect(sem.end, DateTime(2026, 12, 20)); // Domingo
      expect(sem.nextCutoffDate, DateTime(2026, 12, 21));

      final quin = ViaticoAutomationService.resolveCurrentCycle(UserModel.modalidadViaticoQuincenal, wed)!;
      expect(quin.start, DateTime(2026, 12, 16));
      expect(quin.end, DateTime(2026, 12, 31));
      expect(quin.nextCutoffDate, DateTime(2027, 1, 1));

      final closedQuin = ViaticoAutomationService.resolveLastClosedCycle(UserModel.modalidadViaticoQuincenal, wed)!;
      expect(closedQuin.start, DateTime(2026, 12, 1));
      expect(closedQuin.end, DateTime(2026, 12, 15));

      final men = ViaticoAutomationService.resolveLastClosedCycle(UserModel.modalidadViaticoMensual, wed)!;
      expect(men.start, DateTime(2026, 11, 1));
      expect(men.end, DateTime(2026, 11, 30));

      final dualAdminDriver = UserModel(
        uid: 'adm_drv_1',
        idEmpresa: 'emp_2b',
        email: 'adm@e.cl',
        nombre: 'Admin Conductor',
        rol: 'ADMIN',
        esConductorActivo: true,
        modalidadViatico: UserModel.modalidadViaticoQuincenal,
        montoViaticoLocal: 8000,
        montoViaticoLargo: 12000,
      );
      final config = CompanyConfigModel(idEmpresa: 'emp_2b');

      // Sin viajes -> saldo $0 -> no genera solicitud
      expect(
        ViaticoAutomationService.buildClosedCycleCandidate(
          driver: dualAdminDriver,
          config: config,
          cycleTrips: const [],
          existingDriverViaticos: const [],
          now: wed,
        ),
        isNull,
      );

      final trip = TripModel(
        id: 'T-1',
        idEmpresa: 'emp_2b',
        idChofer: 'adm_drv_1',
        idJornada: 'J-1',
        vehicleId: 'TRCK71',
        origin: 'Santiago',
        destination: 'Valparaíso',
        client: 'Cliente A',
        mandante: 'Mandante A',
        cargoType: 'Contenedor',
        billingType: 'Flete',
        comments: '',
        startDate: DateTime(2026, 12, 5, 8, 0),
        endDate: DateTime(2026, 12, 5, 14, 0),
        status: 'Finalizado',
        totalKm: 130,
        value: 250000,
      );

      final candidate = ViaticoAutomationService.buildClosedCycleCandidate(
        driver: dualAdminDriver,
        config: config,
        cycleTrips: [trip],
        existingDriverViaticos: const [],
        now: wed,
      );
      expect(candidate, isNotNull);
      expect(candidate!.id, 'auto_emp_2b_adm_drv_1_20261201_20261215');
      expect(candidate.isAutoConsolidated, isTrue);
      expect(candidate.montoTotal, greaterThan(0));

      // Idempotencia: si ya existe el auto_ doc -> null
      expect(
        ViaticoAutomationService.buildClosedCycleCandidate(
          driver: dualAdminDriver,
          config: config,
          cycleTrips: [trip],
          existingDriverViaticos: [candidate],
          now: wed,
        ),
        isNull,
      );
    });

    test('PaymentRecord formatea VE-AAAA-NNNN y calcula hash SHA-256 determinista + Vale de Caja PDF válido', () async {
      expect(PaymentRecord.formatCashVoucherFolio(2026, 1), 'VE-2026-0001');
      expect(PaymentRecord.formatCashVoucherFolio(2026, 42), 'VE-2026-0042');

      final h1 = PaymentRecord.computeVerificationHash(
        folioEfectivo: 'VE-2026-0001',
        idEmpresa: 'emp_1',
        receptorUid: 'drv_1',
        monto: 45000,
        fechaPago: DateTime(2026, 12, 20),
      );
      final h2 = PaymentRecord.computeVerificationHash(
        folioEfectivo: 've-2026-0001',
        idEmpresa: 'emp_1',
        receptorUid: 'drv_1',
        monto: 45000,
        fechaPago: DateTime(2026, 12, 20),
      );
      expect(h1, equals(h2));
      expect(h1.length, 16);

      final p = PaymentRecord(
        estadoPago: PaymentRecord.estadoPagado,
        fechaPago: DateTime(2026, 12, 20),
        metodoPago: PaymentRecord.metodoEfectivo,
        folioEfectivo: 'VE-2026-0001',
        estadoConformidad: PaymentRecord.conformidadEntregadoPorConfirmar,
        hashVerificacion: h1,
      );
      expect(p.isCashPayment, isTrue);
      expect(p.isPendingCashConfirmation, isTrue);
      expect(p.conformityBadgeLabel, 'Por confirmar recepción');
      expect(p.compactSummaryLine(), contains('VE-2026-0001'));

      final pdfBytes = await PdfGenerator.generateValeCajaEfectivoPdf(
        folioEfectivo: 'VE-2026-0001',
        monto: 45000,
        concepto: 'Viático 01/12/2026 al 15/12/2026',
        fechaPago: DateTime(2026, 12, 20),
        pagadorNombre: 'Admin Empresa',
        receptorNombre: 'Juan Pérez',
        receptorRut: '12.345.678-9',
        hashVerificacion: h1,
        estadoConformidad: PaymentRecord.conformidadEntregadoPorConfirmar,
        company: CompanyModel(id: 'emp_1', nombre: 'Transportes Demo', rut: '76.543.210-K', idAdmin: 'adm_1', creadaEn: DateTime(2026, 1, 1)),
      );
      expect(pdfBytes.length, greaterThan(500));
      // Encabezado estándar %PDF-
      expect(utf8.decode(pdfBytes.sublist(0, 5)), '%PDF-');
    });
  });

  group('Bloque 2B — Repositorios (FakeFirebaseFirestore): Correlativo VE-AAAA-NNNN, Doble Conformidad y Modalidad', () {
    late FakeFirebaseFirestore fakeDb;
    late AdminRepository adminRepo;

    final adminActor = UserModel(
      uid: 'admin_1',
      idEmpresa: 'emp_2b',
      email: 'admin@emp.cl',
      nombre: 'Admin 2B',
      rol: 'ADMIN',
      activo: true,
    );
    final superActor = UserModel(
      uid: 'super_1',
      idEmpresa: 'emp_2b',
      email: 'super@heirlog.cl',
      nombre: 'Super Admin',
      rol: 'SUPER_ADMIN',
      isSuperAdminFlag: true,
      esConductorActivo: true,
      activo: true,
    );
    final chofer1 = UserModel(
      uid: 'drv_1',
      idEmpresa: 'emp_2b',
      email: 'drv1@emp.cl',
      nombre: 'Chofer Uno',
      rol: 'CHOFER',
      activo: true,
      montoViaticoLocal: 7000,
      montoViaticoLargo: 12000,
    );
    final chofer2 = UserModel(
      uid: 'drv_2',
      idEmpresa: 'emp_2b',
      email: 'drv2@emp.cl',
      nombre: 'Chofer Dos',
      rol: 'CHOFER',
      activo: true,
    );

    setUp(() async {
      fakeDb = FakeFirebaseFirestore();
      adminRepo = AdminRepository(db: fakeDb);
      await fakeDb.collection('empresas').doc('emp_2b').set({
        'nombre': 'Transportes 2B',
        'idAdmin': 'admin_1',
        'creadaEn': DateTime(2026, 1, 1).toIso8601String(),
        'activo': true,
        'estadoSuscripcion': 'activa',
      });
      await fakeDb.collection('usuarios').doc(adminActor.uid).set(adminActor.toMap());
      await fakeDb.collection('usuarios').doc(superActor.uid).set({
        ...superActor.toMap(),
        'isSuperAdmin': true,
      });
      await fakeDb.collection('usuarios').doc(chofer1.uid).set(chofer1.toMap());
      await fakeDb.collection('usuarios').doc(chofer2.uid).set(chofer2.toMap());
    });

    test('updateDriverViaticoModality aplica auditoría, programa ciclo y respeta jerarquía ADMIN vs SUPER_ADMIN', () async {
      // CHOFER bloqueado
      await expectLater(
        () => adminRepo.updateDriverViaticoModality(
          idEmpresa: 'emp_2b',
          targetUid: chofer1.uid,
          nuevaModalidad: UserModel.modalidadViaticoQuincenal,
          actor: chofer1,
        ),
        throwsStateError,
      );

      // ADMIN bloqueado sobre SUPER_ADMIN dual
      await expectLater(
        () => adminRepo.updateDriverViaticoModality(
          idEmpresa: 'emp_2b',
          targetUid: superActor.uid,
          nuevaModalidad: UserModel.modalidadViaticoSemanal,
          actor: adminActor,
        ),
        throwsStateError,
      );

      // ADMIN programa QUINCENAL sobre chofer1
      final updated = await adminRepo.updateDriverViaticoModality(
        idEmpresa: 'emp_2b',
        targetUid: chofer1.uid,
        nuevaModalidad: UserModel.modalidadViaticoQuincenal,
        actor: adminActor,
        programarDesdeSiguienteCiclo: true,
        now: DateTime(2026, 12, 10),
      );
      expect(updated.modalidadViatico, UserModel.modalidadViaticoManual);
      expect(updated.modalidadViaticoPendiente, UserModel.modalidadViaticoQuincenal);
      expect(updated.modalidadVigenteDesde, DateTime(2026, 12, 16));

      final audits = await fakeDb
          .collection('auditoria')
          .where('accion', isEqualTo: 'CAMBIO_MODALIDAD_VIATICO')
          .get();
      expect(audits.docs.length, 1);
      expect(audits.docs.first.data()['documentoId'], chofer1.uid);
    });

    test('markViaticoPaid + createViatico en EFECTIVO emiten folios correlativos VE-2026-0001 y VE-2026-0002', () async {
      await fakeDb.collection('viaticos').doc('viat_cash_1').set({
        'idEmpresa': 'emp_2b',
        'idChofer': chofer1.uid,
        'fechaInicio': DateTime(2026, 12, 1).toIso8601String(),
        'fechaFin': DateTime(2026, 12, 5).toIso8601String(),
        'estado': 'pendiente',
        'creadoEn': DateTime(2026, 12, 6).toIso8601String(),
        'montoTotal': 35000,
      });

      final pay1 = await adminRepo.markViaticoPaid(
        'viat_cash_1',
        35000,
        payment: PaymentRecord(
          estadoPago: PaymentRecord.estadoPagado,
          fechaPago: DateTime(2026, 12, 10),
          metodoPago: PaymentRecord.metodoEfectivo,
          pagadoPor: adminActor.uid,
        ),
        adminNombre: adminActor.nombre,
      );
      expect(pay1?.folioEfectivo, 'VE-2026-0001');
      expect(pay1?.estadoConformidad, PaymentRecord.conformidadEntregadoPorConfirmar);
      expect(pay1?.hashVerificacion, isNotNull);

      final created2 = await adminRepo.createViatico(
        idEmpresa: 'emp_2b',
        idChofer: chofer1.uid,
        startDate: DateTime(2026, 12, 11),
        endDate: DateTime(2026, 12, 12),
        adminUid: adminActor.uid,
        adminNombre: adminActor.nombre,
        marcarPagado: true,
        fechaPago: DateTime(2026, 12, 13),
        montoManualOverride: 18000,
        motivoAjuste: 'Viático extraordinario ruta puerto',
        payment: PaymentRecord(
          estadoPago: PaymentRecord.estadoPagado,
          fechaPago: DateTime(2026, 12, 13),
          metodoPago: PaymentRecord.metodoEfectivo,
          pagadoPor: adminActor.uid,
        ),
      );
      expect(created2.payment?.folioEfectivo, 'VE-2026-0002');
      expect(created2.payment?.estadoConformidad, PaymentRecord.conformidadEntregadoPorConfirmar);

      final counterSnap = await fakeDb.collection('contadores').doc('vales_efectivo_emp_2b_2026').get();
      expect(counterSnap.data()?['seq'], 2);
    });

    test('TripRepository.confirmCashViaticoReceiptApk bloquea suplantación y confirma beneficiario con auditoría', () async {
      await fakeDb.collection('viaticos').doc('viat_cash_apk').set({
        'idEmpresa': 'emp_2b',
        'idChofer': chofer1.uid,
        'fechaInicio': DateTime(2026, 12, 1).toIso8601String(),
        'fechaFin': DateTime(2026, 12, 3).toIso8601String(),
        'estado': 'pagado',
        'creadoEn': DateTime(2026, 12, 4).toIso8601String(),
        'montoTotal': 21000,
        'estadoPago': 'PAGADO',
        'metodoPago': 'EFECTIVO',
        'folioEfectivo': 'VE-2026-0010',
        'estadoConformidad': 'ENTREGADO_POR_CONFIRMAR',
        'hashVerificacion': 'ABCD1234ABCD1234',
      });

      // Otro conductor intenta suplantar -> lanza StateError
      final impostorRepo = TripRepository(firestore: fakeDb, currentUser: chofer2);
      await expectLater(
        () => impostorRepo.confirmCashViaticoReceiptApk(viaticoId: 'viat_cash_apk'),
        throwsStateError,
      );

      // Beneficiario exacto confirma -> CONFIRMADO_APK + auditoría inmutable
      final ownerRepo = TripRepository(firestore: fakeDb, currentUser: chofer1);
      await ownerRepo.confirmCashViaticoReceiptApk(viaticoId: 'viat_cash_apk');

      final snap = await fakeDb.collection('viaticos').doc('viat_cash_apk').get();
      expect(snap.data()?['estadoConformidad'], PaymentRecord.conformidadConfirmadoApk);
      expect(snap.data()?['confirmadoPor'], chofer1.uid);
      expect(snap.data()?['confirmadoAt'], isNotNull);

      final audits = await fakeDb
          .collection('auditoria')
          .where('accion', isEqualTo: 'CONFIRMACION_APK_VALE_EFECTIVO')
          .get();
      expect(audits.docs.length, 1);
      expect(audits.docs.first.data()['documentoId'], 'viat_cash_apk');

      // Reconfirmar falla
      await expectLater(
        () => ownerRepo.confirmCashViaticoReceiptApk(viaticoId: 'viat_cash_apk'),
        throwsStateError,
      );
    });

    test('confirmCashViaticoPhysicalContingency exige motivo >= 5 chars y registra CONFIRMADO_FISICO + auditoría', () async {
      await fakeDb.collection('viaticos').doc('viat_cash_fis').set({
        'idEmpresa': 'emp_2b',
        'idChofer': chofer1.uid,
        'fechaInicio': DateTime(2026, 12, 1).toIso8601String(),
        'fechaFin': DateTime(2026, 12, 2).toIso8601String(),
        'estado': 'pagado',
        'creadoEn': DateTime(2026, 12, 3).toIso8601String(),
        'montoTotal': 15000,
        'estadoPago': 'PAGADO',
        'metodoPago': 'EFECTIVO',
        'folioEfectivo': 'VE-2026-0011',
        'estadoConformidad': 'ENTREGADO_POR_CONFIRMAR',
        'hashVerificacion': '1234ABCD1234ABCD',
      });

      await expectLater(
        () => adminRepo.confirmCashViaticoPhysicalContingency(
          viaticoId: 'viat_cash_fis',
          idEmpresa: 'emp_2b',
          motivoContingencia: 'no',
          actor: adminActor,
        ),
        throwsArgumentError,
      );

      await adminRepo.confirmCashViaticoPhysicalContingency(
        viaticoId: 'viat_cash_fis',
        idEmpresa: 'emp_2b',
        motivoContingencia: 'Teléfono extraviado — Vale físico firmado',
        actor: adminActor,
      );

      final snap = await fakeDb.collection('viaticos').doc('viat_cash_fis').get();
      expect(snap.data()?['estadoConformidad'], PaymentRecord.conformidadConfirmadoFisico);
      expect(snap.data()?['confirmadoPor'], adminActor.uid);
      expect(snap.data()?['motivoContingencia'], contains('Teléfono extraviado'));

      final audits = await fakeDb
          .collection('auditoria')
          .where('accion', isEqualTo: 'CONFIRMACION_FISICA_VALE_EFECTIVO')
          .get();
      expect(audits.docs.length, 1);
    });
  });

  group('Bloque 2B — Widgets (Doble Candado APK, Confirmación Efectivo, Modalidad y Deuda Técnica 2A)', () {
    testWidgets('ViaticosRequestScreen desmonta calendario manual bajo modalidad QUINCENAL y muestra botón Confirmar Recepción en efectivo', (tester) async {
      final fakeDb = FakeFirebaseFirestore();
      final autoUser = UserModel(
        uid: 'drv_auto',
        idEmpresa: 'emp_w',
        email: 'auto@e.cl',
        nombre: 'Conductor Auto',
        rol: 'CHOFER',
        activo: true,
        modalidadViatico: UserModel.modalidadViaticoQuincenal,
      );
      final pendingCashViatico = ViaticoModel(
        id: 'auto_emp_w_drv_auto_20261201_20261215',
        idChofer: 'drv_auto',
        idEmpresa: 'emp_w',
        fechaInicio: DateTime(2026, 12, 1),
        fechaFin: DateTime(2026, 12, 15),
        estado: 'pagado',
        creadoEn: DateTime(2026, 12, 16),
        montoTotal: 55000,
        fechaPago: DateTime(2026, 12, 17),
        payment: PaymentRecord(
          estadoPago: PaymentRecord.estadoPagado,
          fechaPago: DateTime(2026, 12, 17),
          metodoPago: PaymentRecord.metodoEfectivo,
          folioEfectivo: 'VE-2026-0099',
          estadoConformidad: PaymentRecord.conformidadEntregadoPorConfirmar,
          hashVerificacion: 'AABBCCDD11223344',
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUserProfileProvider.overrideWith((ref) => Stream.value(autoUser)),
            driverCompanyConfigProvider.overrideWith((ref) => Stream.value(CompanyConfigModel(idEmpresa: 'emp_w'))),
            viaticosProvider.overrideWith((ref) => Stream.value([pendingCashViatico])),
            cabinSyncStatusProvider.overrideWith((ref) => Stream.value(const CabinSyncSnapshot())),
            tripRepositoryProvider.overrideWithValue(TripRepository(firestore: fakeDb, currentUser: autoUser)),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const ViaticosRequestScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Doble Candado UI: panel automático presente, selector manual y botón de envío desmontados
      expect(find.byKey(const Key('viatico_auto_panel')), findsOneWidget);
      expect(find.byKey(const Key('viatico_manual_date_selector')), findsNothing);
      expect(find.byKey(const Key('viatico_manual_submit_btn')), findsNothing);

      // Doble Conformidad Efectivo: folio y botón Confirmar Recepción visibles
      expect(find.byKey(Key('confirm_cash_viatico_${pendingCashViatico.id}')), findsOneWidget);
      expect(find.textContaining('VE-2026-0099'), findsWidgets);
    });

    testWidgets('RegistrarPagoModal muestra aviso Doble Conformidad al elegir EFECTIVO y PaymentRowSummaryBadge muestra píldora', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: Column(
              children: [
                PaymentRowSummaryBadge(
                  payment: PaymentRecord(
                    estadoPago: PaymentRecord.estadoPagado,
                    fechaPago: DateTime(2026, 12, 20),
                    metodoPago: PaymentRecord.metodoEfectivo,
                    folioEfectivo: 'VE-2026-0007',
                    estadoConformidad: PaymentRecord.conformidadEntregadoPorConfirmar,
                  ),
                ),
                Builder(
                  builder: (ctx) => ElevatedButton(
                    onPressed: () => RegistrarPagoModal.show(
                      context: ctx,
                      title: 'Pagar Viático',
                      amount: 30000,
                      actorUid: 'adm_1',
                    ),
                    child: const Text('Abrir Modal'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('payment_conformity_badge')), findsOneWidget);
      expect(find.text('Por confirmar recepción'), findsOneWidget);

      await tester.tap(find.text('Abrir Modal'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('pago_efectivo_doble_conformidad_notice')), findsNothing);
      await tester.tap(find.byKey(const Key('pago_metodo_EFECTIVO')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('pago_efectivo_doble_conformidad_notice')), findsOneWidget);
    });

    testWidgets('Deuda Técnica 2A: WebCreateViaticoDialog marcado como Pagado abre RegistrarPagoModal antes de guardar', (tester) async {
      tester.view.physicalSize = const Size(1440, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final fakeDb = FakeFirebaseFirestore();
      final adminRepo = AdminRepository(db: fakeDb);
      final adminUser = UserModel(
        uid: 'admin_w',
        idEmpresa: 'emp_w',
        email: 'adm@w.cl',
        nombre: 'Admin Web',
        rol: 'ADMIN',
        activo: true,
      );
      final drv = UserModel(
        uid: 'drv_w',
        idEmpresa: 'emp_w',
        email: 'drv@w.cl',
        nombre: 'Chofer Web',
        rol: 'CHOFER',
        activo: true,
        montoViaticoLocal: 8000,
      );
      await fakeDb.collection('empresas').doc('emp_w').set({
        'nombre': 'Emp W',
        'idAdmin': 'admin_w',
        'creadaEn': DateTime(2026, 1, 1).toIso8601String(),
        'activo': true,
        'estadoSuscripcion': 'activa',
      });
      await fakeDb.collection('usuarios').doc(drv.uid).set(drv.toMap());

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUserProfileProvider.overrideWith((ref) => Stream.value(adminUser)),
            adminRepositoryProvider.overrideWithValue(adminRepo),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: Scaffold(
              body: WebCreateViaticoDialog(
                drivers: [drv],
                existingViaticos: const [],
                config: CompanyConfigModel(idEmpresa: 'emp_w'),
                initialDriverId: drv.uid,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Activar ajuste manual (no hay viajes en fakeDb) para habilitar el botón de registro pagado
      final manualSwitch = find.textContaining('Ajustar monto manualmente');
      await tester.ensureVisible(manualSwitch);
      await tester.tap(manualSwitch);
      await tester.pumpAndSettle();

      final textFields = find.byType(TextFormField);
      await tester.enterText(textFields.at(0), '24000');
      await tester.enterText(textFields.at(1), 'Viático manual de verificación');
      await tester.pumpAndSettle();

      final submitBtn = find.textContaining('Registrar y Marcar Pagado');
      await tester.ensureVisible(submitBtn);
      await tester.tap(submitBtn);
      await tester.pumpAndSettle();

      // Verifica que abrió RegistrarPagoModal en lugar de guardar sin medio de pago/folio
      expect(find.byKey(const Key('registrar_pago_modal')), findsOneWidget);
    });

    testWidgets('ConductoresView expone sección Modalidad de Viáticos (Doble Candado) en ficha del conductor', (tester) async {
      tester.view.physicalSize = const Size(1440, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final fakeDb = FakeFirebaseFirestore();
      final adminUser = UserModel(
        uid: 'admin_c',
        idEmpresa: 'emp_c',
        email: 'adm@c.cl',
        nombre: 'Admin C',
        rol: 'ADMIN',
        activo: true,
      );
      final drv = UserModel(
        uid: 'drv_c',
        idEmpresa: 'emp_c',
        email: 'drv@c.cl',
        nombre: 'Conductor Modalidad',
        rol: 'CHOFER',
        activo: true,
        modalidadViatico: UserModel.modalidadViaticoQuincenal,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUserProfileProvider.overrideWith((ref) => Stream.value(adminUser)),
            adminRepositoryProvider.overrideWithValue(AdminRepository(db: fakeDb)),
            choferesProvider.overrideWith((ref) => Stream.value([drv])),
            companyAdminsProvider.overrideWith((ref) => Stream.value([adminUser])),
            companyConfigProvider.overrideWith((ref) => Stream.value(CompanyConfigModel(idEmpresa: 'emp_c'))),
            adminVehiclesProvider.overrideWith((ref) => Stream.value(const [])),
            companyInvitationsProvider.overrideWith((ref) => Stream.value(const [])),
            currentCompanyProvider.overrideWith((ref) => Stream.value(CompanyModel(
              id: 'emp_c',
              nombre: 'Emp C',
              idAdmin: 'admin_c',
              creadaEn: DateTime(2026, 1, 1),
            ))),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const Scaffold(body: ConductoresView()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final drvCard = find.text('Conductor Modalidad');
      await tester.ensureVisible(drvCard);
      await tester.tap(drvCard);
      await tester.pumpAndSettle();

      final formScrollable = find.descendant(
        of: find.byType(Form),
        matching: find.byType(Scrollable),
      );
      final modSection = find.byKey(const Key('driver_viatico_modality_section'));
      await tester.scrollUntilVisible(modSection, 250, scrollable: formScrollable.first);
      expect(modSection, findsOneWidget);
      expect(find.byKey(const Key('driver_viatico_modality_apply_btn')), findsOneWidget);
    });
  });

  group('Bloque 2B — Guardas estáticas Spark (24 índices, 0 Storage, 0 snapshots, reglas 2B)', () {
    test('firestore.indexes.json mantiene exactamente 24 índices compuestos (0 índices nuevos)', () {
      final raw = File('firestore.indexes.json').readAsStringSync();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final indexes = decoded['indexes'] as List<dynamic>;
      expect(indexes.length, 24);
    });

    test('Archivos nuevos/modificados 2B no introducen Firebase Storage ni nuevos listeners .snapshots()', () {
      final serviceSrc = File('lib/features/admin/domain/services/viatico_automation_service.dart').readAsStringSync();
      final dialogSrc = File('lib/features/admin/presentation/widgets/web_create_viatico_dialog.dart').readAsStringSync();
      final apkSrc = File('lib/features/driver/presentation/screens/viaticos_request_screen.dart').readAsStringSync();
      for (final src in [serviceSrc, dialogSrc, apkSrc]) {
        expect(src, isNot(contains('firebase_storage')));
        expect(src, isNot(contains('FirebaseStorage')));
        expect(src, isNot(contains('.snapshots(')));
      }
    });

    test('firestore.rules aplica Doble Candado 2B, confirmación beneficiario, vales_efectivo y requireStrict=true', () {
      final rules = File('firestore.rules').readAsStringSync();
      expect(rules, contains('function validModalidadViaticoFields(d)'));
      expect(rules, contains('function effectiveUserViaticoModality(u)'));
      expect(rules, contains('function canBeneficiaryConfirmCashViatico(u, emp, r, d)'));
      expect(rules, contains("startsWithPrefix(docId, 'vales_efectivo_' + getUserEmpresa() + '_')"));
      expect(rules, contains("!startsWithPrefix(docId, 'auto_')"));
      expect(rules, contains("isAllowedOperationalVehicle(emp, d.get('vehicleDocId', ''), d.get('vehicleId', ''), true)"));
      expect(rules, contains("isAllowedOperationalVehicle(emp, d.get('vehicleDocId', ''), d.get('patenteCamion', ''), true)"));
    });
  });
}
