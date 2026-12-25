import 'dart:convert';
import 'dart:io';

import 'package:bitacora/core/models/payment_record.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/models/liquidacion_model.dart';
import 'package:bitacora/features/admin/domain/services/cierre_mensual_service.dart';
import 'package:bitacora/features/admin/domain/services/payment_duplicate_checker.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/admin/presentation/widgets/payment_tray_filter_bar.dart';
import 'package:bitacora/features/admin/presentation/widgets/registrar_pago_modal.dart';
import 'package:bitacora/features/admin/presentation/widgets/viaticos_admin_view.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/features/driver/presentation/screens/viaticos_request_screen.dart';
import 'package:bitacora/features/trips/data/repositories/trip_repository.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/viatico_model.dart';
import 'package:bitacora/features/trips/presentation/providers/trip_provider.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const empId = 'emp-bloque2a';

  setUpAll(() async {
    await initializeDateFormatting('es_CL', null);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 1. PaymentRecord + Control Anti-Duplicados por Tenant + Retrocompatibilidad
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 2A.1 — PaymentRecord, anti-duplicados y retrocompatibilidad aditiva', () {
    test('Normaliza numeroOperacion, genera clave anti-duplicado, resumen compacto 24h y reserva R2', () {
      expect(PaymentRecord.normalizeOperationNumber(' # 0012-345 '), '0012-345');
      expect(PaymentRecord.normalizeOperationNumber('   '), isNull);

      final key1 = PaymentRecord.buildDuplicateKey(
        bancoOrigen: 'Banco BCI',
        numeroOperacion: '# 998-877',
      );
      final key2 = PaymentRecord.buildDuplicateKey(
        bancoOrigen: 'bci',
        numeroOperacion: '998877',
      );
      expect(key1, isNotNull);
      expect(key1, equals(key2));

      final payment = PaymentRecord(
        estadoPago: PaymentRecord.estadoPagado,
        fechaPago: DateTime(2026, 12, 25),
        metodoPago: PaymentRecord.metodoTransferencia,
        bancoOrigen: 'Banco BCI',
        numeroOperacion: '# 998877',
        pagadoPor: 'admin_1',
        pagadoAt: DateTime(2026, 12, 25, 16, 30),
        observacionPago: 'Pago quincenal',
        comprobanteKey: 'emp-bloque2a/pagos/viat_1.webp',
        comprobanteMime: 'image/webp',
        comprobanteSizeKb: 84,
        comprobanteSubidoAt: DateTime(2026, 12, 25, 16, 31),
      );

      expect(payment.numeroOperacion, '998877');
      expect(payment.hasReceipt, isTrue);
      expect(payment.receiptStatusLabel, 'Comprobante adjunto');
      final compact = payment.compactSummaryLine();
      expect(compact, 'Transf. BCI · Op. #998877 · 25/12');
      expect(compact.toUpperCase(), isNot(contains('AM')));
      expect(compact.toUpperCase(), isNot(contains('PM')));

      final flat = payment.toFlatMap();
      final parsed = PaymentRecord.fromFlatMapOrNull(flat);
      expect(parsed, isNotNull);
      expect(parsed!.estadoPago, PaymentRecord.estadoPagado);
      expect(parsed.metodoPago, PaymentRecord.metodoTransferencia);
      expect(parsed.bancoOrigen, 'Banco BCI');
      expect(parsed.numeroOperacion, '998877');
      expect(parsed.comprobanteKey, 'emp-bloque2a/pagos/viat_1.webp');
      expect(parsed.comprobanteSizeKb, 84);

      // Documento legacy sin campos 2A retorna null
      expect(PaymentRecord.fromFlatMapOrNull({'estado': 'pagado', 'montoTotal': 25000}), isNull);

      // Helper determinista de período en PaymentTrayFilterBar
      final refNow = DateTime(2026, 12, 25);
      expect(
        matchesPaymentTrayDateFilter(DateTime(2026, 12, 10), preset: PaymentTrayDatePreset.esteMes, now: refNow),
        isTrue,
      );
      expect(
        matchesPaymentTrayDateFilter(DateTime(2026, 11, 20), preset: PaymentTrayDatePreset.esteMes, now: refNow),
        isFalse,
      );
      expect(
        matchesPaymentTrayDateFilter(DateTime(2026, 11, 20), preset: PaymentTrayDatePreset.mesAnterior, now: refNow),
        isTrue,
      );
      expect(
        matchesPaymentTrayDateFilter(
          DateTime(2026, 12, 15),
          preset: PaymentTrayDatePreset.rangoPersonalizado,
          customRange: DateTimeRange(start: DateTime(2026, 12, 10), end: DateTime(2026, 12, 20)),
          now: refNow,
        ),
        isTrue,
      );
    });

    test('PaymentDuplicateChecker detecta duplicados en el mismo tenant, ignora otros tenants y registros anulados', () {
      final paidViatico = ViaticoModel(
        id: 'V-1',
        idChofer: 'ch_1',
        idEmpresa: empId,
        fechaInicio: DateTime(2026, 12, 1),
        fechaFin: DateTime(2026, 12, 5),
        estado: 'pagado',
        creadoEn: DateTime(2026, 12, 6),
        montoTotal: 45000,
        payment: PaymentRecord(
          estadoPago: PaymentRecord.estadoPagado,
          metodoPago: PaymentRecord.metodoTransferencia,
          bancoOrigen: 'Banco Santander',
          numeroOperacion: 'ST-445566',
        ),
      );

      final otherTenantExpense = ExpenseModel(
        id: 'G-OTRO',
        idEmpresa: 'emp-otra',
        idChofer: 'ch_otro',
        idJornada: '',
        amount: 45000,
        type: 'Peaje',
        date: DateTime(2026, 12, 6),
        description: 'Gasto otra empresa',
        status: 'Pagado',
        payment: PaymentRecord(
          estadoPago: PaymentRecord.estadoPagado,
          metodoPago: PaymentRecord.metodoTransferencia,
          bancoOrigen: 'Santander',
          numeroOperacion: 'ST445566',
        ),
      );

      final annulledLiq = LiquidacionModel(
        id: 'LIQ-ANUL',
        idEmpresa: empId,
        montoTotal: 500000,
        viajesCount: 2,
        estado: LiquidacionModel.estadoAnulada,
        fechaCreacion: DateTime(2026, 12, 2),
        tripIds: const ['t1'],
        payment: PaymentRecord(
          estadoPago: PaymentRecord.estadoAnulado,
          metodoPago: PaymentRecord.metodoTransferencia,
          bancoOrigen: 'Santander',
          numeroOperacion: 'ST445566',
        ),
      );

      final matches = PaymentDuplicateChecker.findDuplicates(
        idEmpresa: empId,
        bancoOrigen: 'Santander',
        numeroOperacion: 'ST 445566',
        viaticos: [paidViatico],
        expenses: [otherTenantExpense],
        liquidaciones: [annulledLiq],
      );

      expect(matches.length, 1);
      expect(matches.first.module, 'Viático');
      expect(matches.first.docId, 'V-1');

      // Excluir el mismo docId no reporta falso duplicado
      final excluded = PaymentDuplicateChecker.findDuplicates(
        idEmpresa: empId,
        bancoOrigen: 'Santander',
        numeroOperacion: 'ST-445566',
        viaticos: [paidViatico],
        excludeDocId: 'V-1',
      );
      expect(excluded, isEmpty);
    });

    test('ViaticoModel, ExpenseModel y LiquidacionModel conservan retrocompatibilidad legacy y serializan 2A + vehicleDocId', () {
      final legacyExp = ExpenseModel.fromMap({
        'idEmpresa': empId,
        'idChofer': 'ch_1',
        'idJornada': 'j1',
        'amount': 35000,
        'type': 'Peaje',
        'date': '2026-12-10T10:00:00.000',
        'description': 'Peaje antiguo',
        'status': 'Pagado',
        'vehicleId': 'JHBZ64',
        'vehicleDocId': '${empId}_JHBZ64',
      }, 'exp-legacy');
      expect(legacyExp.isPaidExpense, isTrue);
      expect(legacyExp.payment, isNull);
      expect(legacyExp.vehicleDocId, '${empId}_JHBZ64');

      final paidExp = legacyExp.copyWith(
        payment: PaymentRecord(
          estadoPago: PaymentRecord.estadoPagado,
          metodoPago: PaymentRecord.metodoTransferencia,
          bancoOrigen: 'BCI',
          numeroOperacion: 'OP-1122',
          comprobanteKey: '$empId/pagos/exp.webp',
        ),
      );
      final expRt = ExpenseModel.fromMap(paidExp.toMap(), paidExp.id);
      expect(expRt.vehicleId, 'JHBZ64');
      expect(expRt.vehicleDocId, '${empId}_JHBZ64');
      expect(expRt.payment?.numeroOperacion, 'OP-1122');
      expect(expRt.payment?.comprobanteKey, '$empId/pagos/exp.webp');
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 2. PERSISTENCIA EN AdminRepository (Viáticos, Gastos, Remuneraciones, Liquidaciones)
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 2A.2 — Persistencia de pagos 2A en AdminRepository y compatibilidad Perfil Dual', () {
    test('markViaticoPaid, markExpensePaid (preservando vehicleDocId), recordPayrollPayment (ADMIN · CONDUCTOR) y markLiquidacionPaid', () async {
      final db = FakeFirebaseFirestore();
      await db.collection('empresas').doc(empId).set({
        'nombre': 'Flota 2A SpA',
        'activo': true,
        'estadoSuscripcion': 'activa',
      });
      await db.collection('configuraciones_empresa').doc(empId).set({
        'idEmpresa': empId,
        'tipoViatico': 'POR_JORNADA',
      });

      final dualAdminDriver = UserModel(
        uid: 'adm_dual_1',
        idEmpresa: empId,
        email: 'dual@2a.cl',
        nombre: 'Admin Piloto',
        rol: 'ADMIN',
        activo: true,
        estadoLaboral: 'activo',
        esConductorActivo: true,
        montoViaticoLocal: 8000,
        montoViaticoLargo: 14000,
      );
      await db.collection('usuarios').doc(dualAdminDriver.uid).set(dualAdminDriver.toMap());

      final repo = AdminRepository(db: db, cierreService: CierreMensualService(firestore: db));

      // 1) markViaticoPaid con PaymentRecord completo
      await db.collection('viaticos').doc('viat-2a').set({
        'idEmpresa': empId,
        'idChofer': dualAdminDriver.uid,
        'fechaInicio': '2026-12-01T00:00:00.000',
        'fechaFin': '2026-12-03T00:00:00.000',
        'estado': 'pendiente',
        'creadoEn': '2026-12-04T00:00:00.000',
      });
      final payViat = PaymentRecord(
        estadoPago: PaymentRecord.estadoPagado,
        fechaPago: DateTime(2026, 12, 5),
        metodoPago: PaymentRecord.metodoTransferencia,
        bancoOrigen: 'BCI',
        numeroOperacion: 'VIAT-9988',
        pagadoPor: 'admin_root',
        observacionPago: 'Transferencia semana 1',
      );
      await repo.markViaticoPaid('viat-2a', 32000, diasPagados: 3, tripIds: const ['t1'], payment: payViat);
      final viatData = (await db.collection('viaticos').doc('viat-2a').get()).data()!;
      expect(viatData['estado'], 'pagado');
      expect(viatData['estadoPago'], 'PAGADO');
      expect(viatData['metodoPago'], 'TRANSFERENCIA');
      expect(viatData['bancoOrigen'], 'BCI');
      expect(viatData['numeroOperacion'], 'VIAT-9988');
      expect(viatData['pagadoPor'], 'admin_root');

      // 2) markExpensePaid preserva vehicleId + vehicleDocId intactos
      final exp = ExpenseModel(
        id: 'exp-2a',
        idEmpresa: empId,
        idChofer: dualAdminDriver.uid,
        idJornada: 'jor-1',
        amount: 140000,
        type: 'Mantenimiento / Taller',
        date: DateTime(2026, 12, 10),
        description: 'Cambio filtros',
        status: 'Pendiente',
        vehicleId: 'JHBZ64',
        vehicleDocId: '${empId}_JHBZ64',
      );
      await db.collection('gastos').doc(exp.id).set(exp.toMap());
      await repo.markExpensePaid(
        exp,
        payment: PaymentRecord(
          estadoPago: PaymentRecord.estadoPagado,
          fechaPago: DateTime(2026, 12, 11),
          metodoPago: PaymentRecord.metodoTransferencia,
          bancoOrigen: 'Banco Santander',
          numeroOperacion: 'TAL-7744',
          pagadoPor: 'admin_root',
        ),
        adminUid: 'admin_root',
      );
      final expAfter = ExpenseModel.fromMap(
        (await db.collection('gastos').doc('exp-2a').get()).data()!,
        'exp-2a',
      );
      expect(expAfter.isPaidExpense, isTrue);
      expect(expAfter.vehicleId, 'JHBZ64');
      expect(expAfter.vehicleDocId, '${empId}_JHBZ64');
      expect(expAfter.payment?.numeroOperacion, 'TAL-7744');

      // 3) recordPayrollPayment acepta perfil dual ADMIN · CONDUCTOR y escribe 'Sueldo' SIN_DOC exento
      final payrollExp = await repo.recordPayrollPayment(
        idEmpresa: empId,
        driver: dualAdminDriver,
        periodMonth: DateTime(2026, 12, 1),
        amount: 1150000,
        payment: PaymentRecord(
          estadoPago: PaymentRecord.estadoPagado,
          fechaPago: DateTime(2026, 12, 28),
          metodoPago: PaymentRecord.metodoTransferencia,
          bancoOrigen: 'Banco de Chile',
          numeroOperacion: 'REM-202612-01',
          pagadoPor: 'admin_root',
        ),
        adminUid: 'admin_root',
      );
      expect(payrollExp.type, 'Sueldo');
      expect(payrollExp.tipoDocumento, ExpenseModel.docSinDoc);
      expect(payrollExp.isExento, isTrue);
      expect(payrollExp.isPaidExpense, isTrue);
      expect(payrollExp.payment?.numeroOperacion, 'REM-202612-01');

      // 4) markLiquidacionPaid persiste PaymentRecord y cierra viajes a Pagada
      await db.collection('viajes').doc('t-liq-1').set({
        'idEmpresa': empId,
        'status': 'Facturada',
      });
      await db.collection('liquidaciones').doc('LIQ-2A').set({
        'idEmpresa': empId,
        'numeroLiquidacion': 'LIQ-2026-010',
        'montoTotal': 400000,
        'montoNeto': 400000,
        'montoIva': 76000,
        'montoBruto': 476000,
        'viajesCount': 1,
        'estado': LiquidacionModel.estadoFacturada,
        'nroFactura': '5001',
        'tripIds': ['t-liq-1'],
      });
      await repo.markLiquidacionPaid(
        'LIQ-2A',
        const ['t-liq-1'],
        adminUid: 'admin_root',
        payment: PaymentRecord(
          estadoPago: PaymentRecord.estadoPagado,
          fechaPago: DateTime(2026, 12, 20),
          metodoPago: PaymentRecord.metodoTransferencia,
          bancoOrigen: 'BancoEstado',
          numeroOperacion: 'LIQ-5500',
          pagadoPor: 'admin_root',
        ),
      );
      final liqAfter = LiquidacionModel.fromMap(
        (await db.collection('liquidaciones').doc('LIQ-2A').get()).data()!,
        'LIQ-2A',
      );
      expect(liqAfter.isPagada, isTrue);
      expect(liqAfter.payment?.numeroOperacion, 'LIQ-5500');
      expect((await db.collection('viajes').doc('t-liq-1').get()).data()!['status'], 'Pagada');
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 3. WIDGETS: RegistrarPagoModal (anti-duplicados + R2) · ViaticosAdminView · APK
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 2A.3 — Widgets RegistrarPagoModal, Bandejas Uniformes y Autogestión APK', () {
    testWidgets('RegistrarPagoModal muestra reserva R2, detecta N° operación duplicado y exige confirmación explícita', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      RegistrarPagoResult? captured;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () async {
                    captured = await RegistrarPagoModal.show(
                      context: ctx,
                      title: 'Registrar Pago de Viático',
                      beneficiaryLabel: 'Admin Piloto',
                      beneficiaryBadge: 'ADMIN · CONDUCTOR',
                      amount: 45000,
                      actorUid: 'admin_1',
                      onCheckDuplicate: (banco, op) async {
                        if (op == 'DUP-999') {
                          return [
                            PaymentDuplicateMatch(
                              module: 'Viático',
                              docId: 'V-PREV',
                              summary: 'Viático 01/12–05/12',
                              amount: 45000,
                              bancoOrigen: banco,
                              numeroOperacion: op,
                            ),
                          ];
                        }
                        return const [];
                      },
                    );
                  },
                  child: const Text('Abrir'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('registrar_pago_modal')), findsOneWidget);
      expect(find.byKey(const Key('pago_r2_reserved_notice')), findsOneWidget);
      expect(find.text('ADMIN · CONDUCTOR'), findsOneWidget);

      // Ingresar N° de operación duplicado e intentar confirmar -> debe bloquear y mostrar alerta
      await tester.enterText(find.byKey(const Key('pago_numero_operacion_field')), '# dup-999');
      await tester.tap(find.byKey(const Key('pago_confirm_btn')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('pago_duplicate_warning')), findsOneWidget);
      expect(captured, isNull);

      // Confirmar explícitamente la alerta anti-duplicado y guardar
      final checkbox = find.byKey(const Key('pago_duplicate_confirm_checkbox'));
      await tester.ensureVisible(checkbox);
      await tester.tap(checkbox);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('pago_confirm_btn')));
      await tester.pumpAndSettle();

      expect(captured, isNotNull);
      expect(captured!.amount, 45000);
      expect(captured!.payment.estadoPago, PaymentRecord.estadoPagado);
      expect(captured!.payment.metodoPago, PaymentRecord.metodoTransferencia);
      expect(captured!.payment.numeroOperacion, 'DUP-999');
      expect(captured!.payment.pagadoPor, 'admin_1');
    });

    testWidgets('ViaticosAdminView renderiza PaymentTrayFilterBar (contadores, totales, filtro N° operación) y PaymentRowSummaryBadge', (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final dualDriver = UserModel(
        uid: 'adm_dual',
        idEmpresa: empId,
        email: 'dual@2a.cl',
        nombre: 'Carlos Piloto',
        rol: 'ADMIN',
        activo: true,
        esConductorActivo: true,
      );
      final regularDriver = UserModel(
        uid: 'ch_1',
        idEmpresa: empId,
        email: 'ch1@2a.cl',
        nombre: 'Juan Chofer',
        rol: 'CHOFER',
        activo: true,
      );

      final vPending = ViaticoModel(
        id: 'V-PEND',
        idChofer: regularDriver.uid,
        idEmpresa: empId,
        fechaInicio: DateTime(2026, 12, 10),
        fechaFin: DateTime(2026, 12, 12),
        estado: 'pendiente',
        creadoEn: DateTime(2026, 12, 13),
        montoTotal: 30000,
      );
      final vPaid = ViaticoModel(
        id: 'V-PAID',
        idChofer: dualDriver.uid,
        idEmpresa: empId,
        fechaInicio: DateTime(2026, 12, 1),
        fechaFin: DateTime(2026, 12, 5),
        estado: 'pagado',
        creadoEn: DateTime(2026, 12, 6),
        montoTotal: 65000,
        fechaPago: DateTime(2026, 12, 7),
        payment: PaymentRecord(
          estadoPago: PaymentRecord.estadoPagado,
          fechaPago: DateTime(2026, 12, 7),
          metodoPago: PaymentRecord.metodoTransferencia,
          bancoOrigen: 'BCI',
          numeroOperacion: 'OP-887766',
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            adminViaticosProvider.overrideWith((ref) => Stream.value([vPending, vPaid])),
            choferesProvider.overrideWith((ref) => Stream.value([regularDriver, dualDriver])),
            companyConfigProvider.overrideWith((ref) => Stream.value(CompanyConfigModel(idEmpresa: empId))),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const Scaffold(body: ViaticosAdminView()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('payment_tray_filter_bar')), findsOneWidget);
      expect(find.byKey(const Key('tray_total_por_pagar')), findsOneWidget);
      expect(find.byKey(const Key('tray_total_pagado')), findsOneWidget);
      expect(find.textContaining('30.000'), findsAtLeastNWidgets(1));
      expect(find.textContaining('65.000'), findsAtLeastNWidgets(1));
      expect(find.text('Transf. BCI · Op. #OP-887766 · 07/12'), findsOneWidget);
      expect(find.text('Sin comprobante adjunto'), findsOneWidget);
      expect(find.text('ADMIN · CONDUCTOR'), findsOneWidget);

      // Filtrar por N° de operación deja únicamente el viático pagado
      await tester.enterText(find.byKey(const Key('tray_search_field')), '887766');
      await tester.pumpAndSettle();
      expect(find.text('Conductor: Carlos Piloto'), findsOneWidget);
      expect(find.text('Conductor: Juan Chofer'), findsNothing);

      // Limpiar búsqueda y filtrar pestaña Pendientes
      await tester.enterText(find.byKey(const Key('tray_search_field')), '');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('tray_tab_pendientes')));
      await tester.pumpAndSettle();
      expect(find.text('Conductor: Juan Chofer'), findsOneWidget);
      expect(find.text('Conductor: Carlos Piloto'), findsNothing);
    });

    testWidgets('ViaticosRequestScreen (APK) muestra fecha, medio, N° de operación y estado de comprobante al beneficiario', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final driver = UserModel(
        uid: 'ch_apk',
        idEmpresa: empId,
        email: 'apk@2a.cl',
        nombre: 'Chofer APK',
        rol: 'CHOFER',
        activo: true,
      );
      final paidViatico = ViaticoModel(
        id: 'V-APK-1',
        idChofer: driver.uid,
        idEmpresa: empId,
        fechaInicio: DateTime(2026, 12, 1),
        fechaFin: DateTime(2026, 12, 4),
        estado: 'pagado',
        creadoEn: DateTime(2026, 12, 5),
        montoTotal: 42000,
        fechaPago: DateTime(2026, 12, 6),
        payment: PaymentRecord(
          estadoPago: PaymentRecord.estadoPagado,
          fechaPago: DateTime(2026, 12, 6),
          metodoPago: PaymentRecord.metodoTransferencia,
          bancoOrigen: 'BancoEstado',
          numeroOperacion: 'BE-771122',
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUserProfileProvider.overrideWith((ref) => Stream.value(driver)),
            driverCompanyConfigProvider.overrideWith((ref) => Stream.value(CompanyConfigModel(idEmpresa: empId))),
            viaticosProvider.overrideWith((ref) => Stream.value([paidViatico])),
            cabinSyncStatusProvider.overrideWith((ref) => Stream.value(const CabinSyncSnapshot())),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const ViaticosRequestScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Transf. BancoEstado · Op. #BE-771122 · 06/12'), findsOneWidget);
      expect(find.text('Sin comprobante adjunto'), findsOneWidget);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 4. GUARDAS ESTÁTICAS: 24 ÍNDICES EXACTOS, 0 FIREBASE STORAGE, 0 .snapshots()
  // ═══════════════════════════════════════════════════════════════════════════
  group('Bloque 2A.4 — Guardas estáticas Spark, Índices y Reglas', () {
    test('firestore.indexes.json conserva exactamente 24 índices compuestos (0 índices nuevos)', () {
      final raw = File('firestore.indexes.json').readAsStringSync();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final indexes = decoded['indexes'] as List<dynamic>;
      expect(indexes.length, 24);
    });

    test('RegistrarPagoModal y PaymentTrayFilterBar no usan FirebaseStorage ni .snapshots()', () {
      final modalSrc = File('lib/features/admin/presentation/widgets/registrar_pago_modal.dart').readAsStringSync();
      final barSrc = File('lib/features/admin/presentation/widgets/payment_tray_filter_bar.dart').readAsStringSync();
      for (final src in [modalSrc, barSrc]) {
        expect(src, isNot(contains('firebase_storage')));
        expect(src, isNot(contains('FirebaseStorage')));
        expect(src, isNot(contains('.snapshots(')));
      }
    });

    test('firestore.rules aplica límites 2A, validPaymentBlock, hasNoAdminPaymentFields, retorno int -1 y requireStrict=true', () {
      final rules = File('firestore.rules').readAsStringSync();
      expect(rules, contains('function validPaymentBlock(d)'));
      expect(rules, contains('function hasNoAdminPaymentFields(d)'));
      expect(rules, contains('d.keys().size() <= 38'));
      expect(rules, contains('d.keys().size() <= 54'));
      expect(rules, contains('request.resource.data.keys().size() <= 51'));
      expect(rules, contains("isAllowedOperationalVehicle(emp, d.get('vehicleDocId', ''), d.get('vehicleId', ''), true)"));
      expect(rules, contains("isAllowedOperationalVehicle(emp, d.get('vehicleDocId', ''), d.get('patenteCamion', ''), true)"));
    });
  });
}
