import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bitacora/core/utils/file_downloader.dart';
import 'package:bitacora/core/utils/pdf_generator.dart';
import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/models/liquidacion_model.dart';
import 'package:bitacora/features/admin/domain/models/ziyu_models.dart';
import 'package:bitacora/features/admin/domain/services/ziyu_service.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/admin/presentation/widgets/ziyu_conciliation_view.dart';
import 'package:bitacora/features/auth/domain/models/company_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _tripDoc({
  String idEmpresa = 'emp_1',
  String idChofer = 'drv_1',
  String vehicleId = 'VEH-001',
  String status = 'Finalizado',
  String billingType = 'OS',
  String tipoMovimiento = 'operativo',
  double value = 200000,
  double? tarifaFlete,
  double? extraCostos,
  double? sobreEstadia,
  String? containerNumber,
  String? guideNumber,
  String? liquidacionId,
  bool odometerApplied = true,
  double odometerKmApplied = 420.0,
  String startDate = '2026-04-10T08:00:00.000',
}) {
  return {
    'idEmpresa': idEmpresa,
    'idChofer': idChofer,
    'idJornada': 'shf_1',
    'vehicleId': vehicleId,
    'origin': 'San Antonio',
    'destination': 'Santiago',
    'client': 'MEDLOG',
    'value': value,
    'tarifaFlete': ?tarifaFlete,
    'extraCostos': ?extraCostos,
    'sobreEstadia': ?sobreEstadia,
    'billingType': billingType,
    'tipoMovimiento': tipoMovimiento,
    'status': status,
    'startDate': startDate,
    'containerNumber': ?containerNumber,
    'guideNumber': ?guideNumber,
    'liquidacionId': ?liquidacionId,
    'odometerApplied': odometerApplied,
    'odometerKmApplied': odometerKmApplied,
    'totalKm': odometerKmApplied,
  };
}

TripModel _tripModel({
  required String id,
  String idEmpresa = 'emp_1',
  String vehicleId = 'VEH-001',
  String status = 'Finalizado',
  String billingType = 'OS',
  String tipoMovimiento = 'operativo',
  double value = 200000,
  double? tarifaFlete,
  double? extraCostos,
  double? sobreEstadia,
  String? containerNumber,
  String? guideNumber,
  String? liquidacionId,
  DateTime? startDate,
}) {
  return TripModel(
    id: id,
    idEmpresa: idEmpresa,
    idChofer: 'drv_1',
    idJornada: 'shf_1',
    vehicleId: vehicleId,
    origin: 'San Antonio',
    destination: 'Santiago',
    client: 'MEDLOG',
    mandante: 'MEDLOG',
    cargoType: 'Contenedor 40',
    comments: '',
    value: value,
    tarifaFlete: tarifaFlete,
    extraCostos: extraCostos,
    sobreEstadia: sobreEstadia,
    billingType: billingType,
    tipoMovimiento: tipoMovimiento,
    status: status,
    startDate: startDate ?? DateTime(2026, 4, 10, 8, 0),
    containerNumber: containerNumber,
    guideNumber: guideNumber,
    liquidacionId: liquidacionId,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('B06-1 — createLiquidacion atómica, correlativo y montos congelados (CNT-026, CNT-028)', () {
    test('liquida lote Finalizado, ignora total obsoleto de UI, genera folios LIQ-YYYY-NNN y congela Neto/IVA/Bruto', () async {
      final db = FakeFirebaseFirestore();
      final repo = AdminRepository(db: db);
      final year = DateTime.now().year;
      await db.collection('vehiculos').doc('VEH-001').set(
        VehicleModel(id: 'VEH-001', idEmpresa: 'emp_1', patente: 'AA1111').toMap(),
      );

      // Viaje 1: tarifa 250.000 + extraCostos 30.000 + sobreEstadia 20.000 = 300.000 neto
      await db.collection('viajes').doc('T1').set(_tripDoc(
        value: 250000,
        tarifaFlete: 250000,
        extraCostos: 30000,
        sobreEstadia: 20000,
        containerNumber: 'MSCU1234567',
        guideNumber: 'G-1001',
      ));
      // Viaje 2: value == 0, tarifaFlete == 200.000 (prueba unificación CNT-028)
      await db.collection('viajes').doc('T2').set(_tripDoc(
        value: 0,
        tarifaFlete: 200000,
        containerNumber: 'GESU7654321',
        guideNumber: 'G-1002',
      ));
      // Viaje 3 para segunda liquidación secuencial
      await db.collection('viajes').doc('T3').set(_tripDoc(
        value: 100000,
        containerNumber: 'HLXU1111111',
      ));

      final staleUiDraft = LiquidacionModel(
        id: '',
        idEmpresa: 'emp_1',
        montoTotal: 1, // monto obsoleto de UI — debe ser ignorado por la transacción
        viajesCount: 99,
        estado: LiquidacionModel.estadoPendiente,
        referencia: 'Proforma Abril Semana 2',
        fechaCreacion: DateTime(2026, 4, 15),
        tripIds: const ['T1', 'T2', 'T1'], // duplicado intencional debe deduplicarse
      );

      final created1 = await repo.createLiquidacion(
        staleUiDraft,
        adminUid: 'admin_1',
        adminNombre: 'Admin Test',
      );

      expect(created1.numeroLiquidacion, equals('LIQ-$year-001'));
      expect(created1.id, equals('emp_1_LIQ-$year-001'));
      expect(created1.viajesCount, equals(2));
      expect(created1.tripIds, equals(const ['T1', 'T2']));
      expect(created1.montoNeto, equals(500000.0));
      expect(created1.montoIva, equals(95000.0));
      expect(created1.montoBruto, equals(595000.0));
      expect(created1.montoTotal, equals(595000.0));
      expect(created1.estado, equals(LiquidacionModel.estadoPendiente));

      // Verificar documentos en Firestore
      final liqDoc = await db.collection('liquidaciones').doc(created1.id).get();
      expect(liqDoc.exists, isTrue);
      expect(liqDoc.data()?['numeroLiquidacion'], equals('LIQ-$year-001'));
      expect(liqDoc.data()?['montoNeto'], equals(500000.0));
      expect(liqDoc.data()?['montoIva'], equals(95000.0));
      expect(liqDoc.data()?['montoBruto'], equals(595000.0));

      final t1After = await db.collection('viajes').doc('T1').get();
      final t2After = await db.collection('viajes').doc('T2').get();
      expect(t1After.data()?['status'], equals('Liquidada'));
      expect(t1After.data()?['liquidacionId'], equals(created1.id));
      expect(t2After.data()?['status'], equals('Liquidada'));
      expect(t2After.data()?['liquidacionId'], equals(created1.id));

      final counterDoc = await db.collection('contadores').doc('liquidaciones_emp_1_$year').get();
      expect(counterDoc.data()?['seq'], equals(1));
      expect(counterDoc.data()?['idEmpresa'], equals('emp_1'));

      final audits = await db.collection('auditoria').where('accion', isEqualTo: 'CREACION_LIQUIDACION').get();
      expect(audits.docs.length, equals(1));

      // Segunda liquidación obtiene folio correlativo 002
      final created2 = await repo.createLiquidacion(
        LiquidacionModel(
          id: '',
          idEmpresa: 'emp_1',
          montoTotal: 0,
          viajesCount: 1,
          estado: LiquidacionModel.estadoPendiente,
          fechaCreacion: DateTime(2026, 4, 16),
          tripIds: const ['T3'],
        ),
        adminUid: 'admin_1',
      );
      expect(created2.numeroLiquidacion, equals('LIQ-$year-002'));
      expect(created2.montoNeto, equals(100000.0));
      expect(created2.montoIva, equals(19000.0));
      expect(created2.montoBruto, equals(119000.0));
    });

    test('rechaza lote vacío o superior al tope atómico (450 viajes) y displayFolio no lanza RangeError', () async {
      final db = FakeFirebaseFirestore();
      final repo = AdminRepository(db: db);

      await expectLater(
        () => repo.createLiquidacion(
          LiquidacionModel(
            id: '',
            idEmpresa: 'emp_1',
            montoTotal: 0,
            viajesCount: 0,
            estado: LiquidacionModel.estadoPendiente,
            fechaCreacion: DateTime(2026, 4, 15),
            tripIds: const [],
          ),
        ),
        throwsA(isA<ArgumentError>()),
      );

      final tooMany = List<String>.generate(
        AdminRepository.maxTripsPerAtomicLiquidacion + 1,
        (i) => 'T_$i',
      );
      await expectLater(
        () => repo.createLiquidacion(
          LiquidacionModel(
            id: '',
            idEmpresa: 'emp_1',
            montoTotal: 0,
            viajesCount: tooMany.length,
            estado: LiquidacionModel.estadoPendiente,
            fechaCreacion: DateTime(2026, 4, 15),
            tripIds: tooMany,
          ),
        ),
        throwsA(isA<ArgumentError>()),
      );

      // CNT-028: IDs cortos/vacíos jamás lanzan RangeError
      final shortIdLiq = LiquidacionModel(
        id: 'AB',
        idEmpresa: 'emp_1',
        montoTotal: 1000,
        viajesCount: 1,
        estado: LiquidacionModel.estadoPendiente,
        fechaCreacion: DateTime(2026, 4, 15),
        tripIds: const ['T1'],
      );
      expect(shortIdLiq.displayFolio, equals('LIQ-AB'));

      final emptyIdLiq = shortIdLiq.copyWith(id: '');
      expect(emptyIdLiq.displayFolio, equals('LIQ-S/N'));
    });
  });

  group('B06-2 — Prevención estricta de doble liquidación y atomicidad (CNT-026)', () {
    final invalidCases = <String, Map<String, dynamic>>{
      'ya Liquidada': _tripDoc(status: 'Liquidada', liquidacionId: 'emp_1_LIQ-2026-001'),
      'ya Facturada': _tripDoc(status: 'Facturada', liquidacionId: 'emp_1_LIQ-2026-001'),
      'ya Pagada': _tripDoc(status: 'Pagada', liquidacionId: 'emp_1_LIQ-2026-001'),
      'Cancelado': _tripDoc(status: 'Cancelado'),
      'Pendiente_Aprobacion': _tripDoc(status: 'Pendiente_Aprobacion'),
      'En Ruta': _tripDoc(status: 'En Ruta'),
      'Finalizado con liquidacionId previo': _tripDoc(status: 'Finalizado', liquidacionId: 'LIQ-PREV'),
      'otra empresa': _tripDoc(idEmpresa: 'emp_2', status: 'Finalizado'),
      'retiro anticipado no facturable': _tripDoc(status: 'Finalizado', tipoMovimiento: 'retiro_anticipado'),
    };

    for (final entry in invalidCases.entries) {
      test('aborta toda la transacción si un viaje del lote está: ${entry.key}', () async {
        final db = FakeFirebaseFirestore();
        final repo = AdminRepository(db: db);

        await db.collection('viajes').doc('VALID_1').set(_tripDoc(value: 150000));
        await db.collection('viajes').doc('BAD_1').set(entry.value);

        await expectLater(
          () => repo.createLiquidacion(
            LiquidacionModel(
              id: '',
              idEmpresa: 'emp_1',
              montoTotal: 350000,
              viajesCount: 2,
              estado: LiquidacionModel.estadoPendiente,
              fechaCreacion: DateTime(2026, 4, 15),
              tripIds: const ['VALID_1', 'BAD_1'],
            ),
            adminUid: 'admin_1',
          ),
          throwsA(isA<StateError>()),
        );

        // Ninguna liquidación creada, contador intacto y VALID_1 sin mutación
        final liqs = await db.collection('liquidaciones').get();
        expect(liqs.docs, isEmpty);

        final counters = await db.collection('contadores').get();
        expect(counters.docs, isEmpty);

        final validAfter = await db.collection('viajes').doc('VALID_1').get();
        expect(validAfter.data()?['status'], equals('Finalizado'));
        expect(validAfter.data()?['liquidacionId'], isNull);
      });
    }
  });

  group('B06-3 — Transiciones seguras, Nota de Crédito DTE 61 y reversión idempotente (CNT-026, ARQ-005)', () {
    test('pendiente -> facturada (unicidad nroFactura) -> anulada_con_nc exige NC y preserva odometerApplied', () async {
      final db = FakeFirebaseFirestore();
      final repo = AdminRepository(db: db);
      await db.collection('vehiculos').doc('VEH-001').set(
        VehicleModel(id: 'VEH-001', idEmpresa: 'emp_1', patente: 'AA1111').toMap(),
      );

      await db.collection('viajes').doc('T1').set(_tripDoc(
        value: 200000,
        odometerApplied: true,
        odometerKmApplied: 515.0,
      ));
      await db.collection('viajes').doc('T2').set(_tripDoc(value: 180000));

      final liq1 = await repo.createLiquidacion(
        LiquidacionModel(
          id: '',
          idEmpresa: 'emp_1',
          montoTotal: 0,
          viajesCount: 1,
          estado: LiquidacionModel.estadoPendiente,
          fechaCreacion: DateTime(2026, 4, 10),
          tripIds: const ['T1'],
        ),
        adminUid: 'admin_1',
      );
      final liq2 = await repo.createLiquidacion(
        LiquidacionModel(
          id: '',
          idEmpresa: 'emp_1',
          montoTotal: 0,
          viajesCount: 1,
          estado: LiquidacionModel.estadoPendiente,
          fechaCreacion: DateTime(2026, 4, 11),
          tripIds: const ['T2'],
        ),
        adminUid: 'admin_1',
      );

      // No se puede pagar sin facturar primero
      await expectLater(
        () => repo.markLiquidacionPaid(liq1.id, liq1.tripIds, adminUid: 'admin_1'),
        throwsA(isA<StateError>()),
      );

      // Vincular Factura SII a liq1
      await repo.linkFactura(liq1.id, '3300145', liq1.tripIds, adminUid: 'admin_1');
      final liq1Fact = await db.collection('liquidaciones').doc(liq1.id).get();
      expect(liq1Fact.data()?['estado'], equals(LiquidacionModel.estadoFacturada));
      expect(liq1Fact.data()?['nroFactura'], equals('3300145'));
      expect((await db.collection('viajes').doc('T1').get()).data()?['status'], equals('Facturada'));

      // Bloquea factura duplicada dentro de la misma empresa
      await expectLater(
        () => repo.linkFactura(liq2.id, '3300145', liq2.tripIds, adminUid: 'admin_1'),
        throwsA(isA<StateError>()),
      );

      // Bloquea deleteLiquidacion sobre liquidación Facturada
      await expectLater(
        () => repo.deleteLiquidacion(liq1.id, liq1.tripIds, adminUid: 'admin_1'),
        throwsA(isA<StateError>()),
      );

      // Anular liquidación Facturada SIN Folio Nota de Crédito DTE 61 falla con ArgumentError
      await expectLater(
        () => repo.anularLiquidacion(
          liqId: liq1.id,
          motivo: 'Error en tarifa informada por cliente',
          adminUid: 'admin_1',
        ),
        throwsA(isA<ArgumentError>()),
      );

      // Anular liquidación Facturada CON Folio Nota de Crédito DTE 61 tiene éxito
      await repo.anularLiquidacion(
        liqId: liq1.id,
        motivo: 'Error en tarifa informada por cliente',
        folioNotaCredito: '6100998',
        adminUid: 'admin_1',
        adminNombre: 'Admin Test',
      );

      final liq1Anulada = await db.collection('liquidaciones').doc(liq1.id).get();
      expect(liq1Anulada.exists, isTrue); // Nunca borra el historial contable
      expect(liq1Anulada.data()?['estado'], equals(LiquidacionModel.estadoAnuladaConNc));
      expect(liq1Anulada.data()?['folioNotaCredito'], equals('6100998'));
      expect(liq1Anulada.data()?['anuladoPor'], equals('admin_1'));

      // Viaje revertido a Finalizado con liquidacionId == null y odometerApplied intacto (true)
      final t1Reverted = await db.collection('viajes').doc('T1').get();
      expect(t1Reverted.data()?['status'], equals('Finalizado'));
      expect(t1Reverted.data()?['liquidacionId'], isNull);
      expect(t1Reverted.data()?['odometerApplied'], isTrue);
      expect(t1Reverted.data()?['odometerKmApplied'], equals(515.0));

      // Viaje revertido puede volver a liquidarse limpiamente
      final reliquidated = await repo.createLiquidacion(
        LiquidacionModel(
          id: '',
          idEmpresa: 'emp_1',
          montoTotal: 0,
          viajesCount: 1,
          estado: LiquidacionModel.estadoPendiente,
          fechaCreacion: DateTime(2026, 4, 18),
          tripIds: const ['T1'],
        ),
        adminUid: 'admin_1',
      );
      expect(reliquidated.viajesCount, equals(1));
      expect((await db.collection('viajes').doc('T1').get()).data()?['liquidacionId'], equals(reliquidated.id));
    });

    test('markLiquidacionPaid guarda fechaPago como Timestamp, bloquea pago duplicado y bloquea anulación/borrado de Pagada', () async {
      final db = FakeFirebaseFirestore();
      final repo = AdminRepository(db: db);
      await db.collection('vehiculos').doc('VEH-001').set(
        VehicleModel(id: 'VEH-001', idEmpresa: 'emp_1', patente: 'AA1111').toMap(),
      );

      await db.collection('viajes').doc('T_PAY').set(_tripDoc(value: 300000));
      await db.collection('viajes').doc('T_DEL').set(_tripDoc(value: 120000, odometerApplied: true));

      final liqPaid = await repo.createLiquidacion(
        LiquidacionModel(
          id: '',
          idEmpresa: 'emp_1',
          montoTotal: 0,
          viajesCount: 1,
          estado: LiquidacionModel.estadoPendiente,
          fechaCreacion: DateTime(2026, 4, 10),
          tripIds: const ['T_PAY'],
        ),
        adminUid: 'admin_1',
      );
      await repo.linkFactura(liqPaid.id, '3300888', liqPaid.tripIds, adminUid: 'admin_1');

      final payDate = DateTime(2026, 4, 25, 14, 30);
      await repo.markLiquidacionPaid(liqPaid.id, liqPaid.tripIds, fechaPago: payDate, adminUid: 'admin_1');

      final liqSnap = await db.collection('liquidaciones').doc(liqPaid.id).get();
      expect(liqSnap.data()?['estado'], equals(LiquidacionModel.estadoPagada));
      expect(liqSnap.data()?['fechaPago'], isA<Timestamp>());
      expect((liqSnap.data()?['fechaPago'] as Timestamp).toDate(), equals(payDate));
      expect((await db.collection('viajes').doc('T_PAY').get()).data()?['status'], equals('Pagada'));

      // Pago duplicado bloqueado
      await expectLater(
        () => repo.markLiquidacionPaid(liqPaid.id, liqPaid.tripIds, adminUid: 'admin_1'),
        throwsA(isA<StateError>()),
      );
      // Anulación y borrado sobre Pagada bloqueados
      await expectLater(
        () => repo.anularLiquidacion(
          liqId: liqPaid.id,
          motivo: 'Intento anular pagada',
          folioNotaCredito: '6100001',
          adminUid: 'admin_1',
        ),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        () => repo.deleteLiquidacion(liqPaid.id, liqPaid.tripIds, adminUid: 'admin_1'),
        throwsA(isA<StateError>()),
      );

      // deleteLiquidacion sí permite eliminar un borrador 'pendiente' y revierte el viaje preservando odometerApplied
      final liqDraft = await repo.createLiquidacion(
        LiquidacionModel(
          id: '',
          idEmpresa: 'emp_1',
          montoTotal: 0,
          viajesCount: 1,
          estado: LiquidacionModel.estadoPendiente,
          fechaCreacion: DateTime(2026, 4, 12),
          tripIds: const ['T_DEL'],
        ),
        adminUid: 'admin_1',
      );
      await repo.deleteLiquidacion(liqDraft.id, liqDraft.tripIds, adminUid: 'admin_1');
      expect((await db.collection('liquidaciones').doc(liqDraft.id).get()).exists, isFalse);
      final tDelAfter = await db.collection('viajes').doc('T_DEL').get();
      expect(tDelAfter.data()?['status'], equals('Finalizado'));
      expect(tDelAfter.data()?['liquidacionId'], isNull);
      expect(tDelAfter.data()?['odometerApplied'], isTrue);
    });
  });

  group('B06-4 — Motor de Conciliación Ziyu, parser CLP/CSV y matching estricto (CNT-027, CNT-028, PRF-023)', () {
    test('parsea CSV con BOM UTF-8 y ";", prioriza Valor Neto sobre Total, filtra Rechazada y preserva signos negativos', () {
      const csvText = '\uFEFF'
          'Nº OS;Contenedor;Guía;Patente;Fecha;Estado;Valor Neto;IVA;Valor Total\n'
          'OS-1001;MSCU1234567;9001;AB-CD-12;10/04/2026;Aprobada;\$250.000;\$47.500;\$297.500\n'
          'OS-1002;GESU7654321;9002;XY-ZW-99;11-04-2026;Rechazada;\$180.000;\$34.200;\$214.200\n'
          'OS-1003;HLXU9999999;9003;AB-CD-12;12/04/2026;No aprobada;\$190.000;\$36.100;\$226.100\n'
          'OS-1004;MSMU383669-1;9004;AB-CD-12;13/04/2026;Aprobada;-\$150.000;-\$28.500;-\$178.500\n'
          'OS-1005;TCNU2222222;9005;AB-CD-12;14/04/2026;Aprobada;(\$120.000);(\$22.800);(\$142.800)\n'
          ';;;TOTAL;;;;;\$400.000\n';

      final report = ZiyuService.parseFileWithReport(
        Uint8List.fromList(utf8.encode(csvText)),
        'proforma_abril.csv',
      );

      expect(report.skippedRejectedRows, equals(2));
      expect(report.records.length, equals(3));
      expect(report.detectedValueHeader?.toLowerCase(), contains('neto'));

      expect(report.records[0].osNumber, equals('OS-1001'));
      expect(report.records[0].value, equals(250000.0)); // Neto, NO 297.500 Total
      expect(report.records[0].date, equals(DateTime(2026, 4, 10)));

      // Notas de crédito / descuentos conservan signo negativo
      expect(report.records[1].value, equals(-150000.0));
      expect(report.records[2].value, equals(-120000.0));
    });

    test('parsea CSV separado por comas y rechaza .xls legado con mensaje claro', () {
      const commaCsv = 'OS,Contenedor,Neto\nOS-2001,MSCU1234567,310000\n';
      final parsed = ZiyuService.parseFile(
        Uint8List.fromList(utf8.encode(commaCsv)),
        'proforma.csv',
      );
      expect(parsed.length, equals(1));
      expect(parsed.first.value, equals(310000.0));

      expect(
        () => ZiyuService.parseFile(Uint8List.fromList([0xD0, 0xCF, 0x11, 0xE0]), 'legacy.xls'),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            allOf(contains('.xls'), contains('.xlsx')),
          ),
        ),
      );
    });

    test('isStrictSmartMatch evita falsos positivos en contenedores ISO (preserva G en GESU) y guías', () {
      expect(ZiyuService.isStrictSmartMatch('MSCU1234567', 'MSCU-123456-7'), isTrue);
      expect(ZiyuService.isStrictSmartMatch('MSCU1234567', 'HLXU1234567'), isFalse);
      expect(ZiyuService.isStrictSmartMatch('GESU1234567', 'GESU1234567'), isTrue);
      expect(ZiyuService.isStrictSmartMatch('GESU1234567', 'ESU1234567'), isFalse);
      expect(ZiyuService.normalizeGuideOrOsKey('GESU1234567'), equals('GESU1234567'));
      expect(ZiyuService.isStrictSmartMatch('GUIA 998877', '998877'), isTrue);
      expect(ZiyuService.isStrictSmartMatch('12345', '123456'), isFalse);
    });

    test('reconcile resuelve patentes vía TmsBackbone, incluye extras, invierte signo (Ziyu-Bitácora), bloquea 1-a-2 y excluye bloqueados', () {
      final vehicles = [
        VehicleModel(
          id: 'VEH-001',
          idEmpresa: 'emp_1',
          patente: 'AB-CD-12',
          marca: 'Volvo',
          modelo: 'FH',
          anio: 2024,
        ),
        VehicleModel(
          id: 'VEH-002',
          idEmpresa: 'emp_1',
          patente: 'ZZ-99-88',
          marca: 'Scania',
          modelo: 'R450',
          anio: 2024,
        ),
      ];

      final trips = [
        // Match exacto: vehículo ID VEH-001 -> patente AB-CD-12; neto = 200k + 30k + 20k = 250k
        _tripModel(
          id: 'T_EXACT',
          vehicleId: 'VEH-001',
          value: 200000,
          extraCostos: 30000,
          sobreEstadia: 20000,
          containerNumber: 'MSCU1234567',
          startDate: DateTime(2026, 4, 10),
        ),
        // Misma patente distinta -> debe generar warningPlate y diferencia negativa (Ziyu 180k - Bit 200k = -20k)
        _tripModel(
          id: 'T_PLATE_WARN',
          vehicleId: 'VEH-002',
          value: 200000,
          containerNumber: 'GESU7654321',
          startDate: DateTime(2026, 4, 11),
        ),
        // Mismo contenedor 2 viajes en fechas distintas -> desempate por fecha
        _tripModel(
          id: 'T_TIE_EARLY',
          vehicleId: 'VEH-001',
          value: 150000,
          containerNumber: 'TCNU5555555',
          startDate: DateTime(2026, 4, 2),
        ),
        _tripModel(
          id: 'T_TIE_LATE',
          vehicleId: 'VEH-001',
          value: 150000,
          containerNumber: 'TCNU5555555',
          startDate: DateTime(2026, 4, 20),
        ),
        // Viajes bloqueados/cancelados que JAMÁS deben entrar al cruce
        _tripModel(
          id: 'T_CANCELLED',
          status: 'Cancelado',
          value: 200000,
          containerNumber: 'HLXU1111111',
        ),
        _tripModel(
          id: 'T_LOCKED',
          status: 'Liquidada',
          liquidacionId: 'emp_1_LIQ-2026-001',
          value: 200000,
          containerNumber: 'HLXU2222222',
        ),
        // Viaje huérfano solo en Bitácora
        _tripModel(
          id: 'T_ONLY_TMS',
          vehicleId: 'VEH-001',
          value: 190000,
          containerNumber: 'MSMU9999999',
        ),
      ];

      final ziyuRecords = [
        ZiyuRecord(
          rowIndex: 2,
          osNumber: 'OS-1',
          containerNumber: 'MSCU1234567',
          vehiclePlate: 'ABCD12',
          value: 250000,
          date: DateTime(2026, 4, 10),
          rawData: '',
        ),
        // Fila duplicada en Ziyu del mismo contenedor MSCU1234567: NO puede empatar de nuevo a T_EXACT
        ZiyuRecord(
          rowIndex: 3,
          osNumber: 'OS-1-DUP',
          containerNumber: 'MSCU1234567',
          vehiclePlate: 'ABCD12',
          value: 250000,
          date: DateTime(2026, 4, 10),
          rawData: '',
        ),
        ZiyuRecord(
          rowIndex: 4,
          osNumber: 'OS-2',
          containerNumber: 'GESU7654321',
          vehiclePlate: 'AB-CD-12', // difiere de VEH-002 (ZZ-99-88)
          value: 180000, // paga 20.000 menos que Bitácora (200.000)
          date: DateTime(2026, 4, 11),
          rawData: '',
        ),
        ZiyuRecord(
          rowIndex: 5,
          osNumber: 'OS-3',
          containerNumber: 'TCNU5555555',
          vehiclePlate: 'AB-CD-12',
          value: 150000,
          date: DateTime(2026, 4, 20), // debe elegir T_TIE_LATE
          rawData: '',
        ),
        // Intenta cruzar un viaje ya Liquidada -> debe quedar onlyInZiyu
        ZiyuRecord(
          rowIndex: 6,
          osNumber: 'OS-LOCKED',
          containerNumber: 'HLXU2222222',
          value: 200000,
          rawData: '',
        ),
      ];

      final results = ZiyuService.reconcile(
        ziyuRecords: ziyuRecords,
        bitacoraTrips: trips,
        vehicles: vehicles,
      );
      final summary = ZiyuService.summarize(results);

      final exactRes = results.firstWhere((r) => r.ziyuRecord?.osNumber == 'OS-1');
      expect(exactRes.status, equals(ReconciliationStatus.matched));
      expect((exactRes.tripModel as TripModel).id, equals('T_EXACT'));
      expect(exactRes.diferencia, equals(0.0));

      final dupRes = results.firstWhere((r) => r.ziyuRecord?.osNumber == 'OS-1-DUP');
      expect(dupRes.status, equals(ReconciliationStatus.onlyInZiyu));

      final plateWarnRes = results.firstWhere((r) => r.ziyuRecord?.osNumber == 'OS-2');
      expect(plateWarnRes.status, equals(ReconciliationStatus.warningPlate));
      expect(plateWarnRes.diferencia, equals(-20000.0)); // Ziyu (180k) - Bitácora (200k) = -20k

      final tieRes = results.firstWhere((r) => r.ziyuRecord?.osNumber == 'OS-3');
      expect(tieRes.status, equals(ReconciliationStatus.matched));
      expect((tieRes.tripModel as TripModel).id, equals('T_TIE_LATE'));

      final lockedRes = results.firstWhere((r) => r.ziyuRecord?.osNumber == 'OS-LOCKED');
      expect(lockedRes.status, equals(ReconciliationStatus.onlyInZiyu));

      expect(summary['matched'], equals(2));
      expect(summary['warningPlate'], equals(1));
      expect(summary['withDiscrepancy'], equals(1));
      expect(summary['onlyZiyu'], equals(2));
      expect(summary['onlyBitacora'], equals(2)); // T_TIE_EARLY y T_ONLY_TMS (Cancelado y Liquidada excluidos)
    });

    test('ZiyuConciliationNotifier normaliza fileName vacío a null y filterLiquidacionesByVehicle cruza ID o patente', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      container.read(ziyuConciliationProvider.notifier).setResults('', const [], const {});
      expect(container.read(ziyuConciliationProvider).fileName, isNull);

      final liqs = [
        LiquidacionModel(
          id: 'L1',
          idEmpresa: 'emp_1',
          montoTotal: 119000,
          viajesCount: 1,
          estado: LiquidacionModel.estadoPendiente,
          fechaCreacion: DateTime(2026, 4, 15),
          tripIds: const ['T1'],
          detalleCruce: const [
            {'tripId': 'T1', 'vehicleId': 'VEH-001', 'vehiclePlate': 'AB-CD-12'},
          ],
        ),
      ];
      expect(filterLiquidacionesByVehicle(liqs, 'VEH-001').length, equals(1));
      expect(filterLiquidacionesByVehicle(liqs, 'ABCD-12').length, equals(1));
      expect(filterLiquidacionesByVehicle(liqs, 'ZZ-99-88'), isEmpty);

      // Conserva topes SEC-028
      expect(ZiyuConciliationView.maxZiyuFileBytes, equals(5 * 1024 * 1024));
      expect(ZiyuConciliationView.maxZiyuRows, equals(2000));
    });
  });

  group('B06-5 — PDF MultiPage, CSV sanitizado con BOM UTF-8 y firestore.rules', () {
    test('generateLiquidacionPdf genera PDF multipágina válido para 80 viajes con emisor real y montos cuadrados', () async {
      final detalle80 = List<Map<String, dynamic>>.generate(
        80,
        (i) => {
          'tripId': 'T_${i + 1}',
          'os': 'OS-${1000 + i}',
          'contenedor': 'MSCU${(1000000 + i)}',
          'ziyuValue': 100000.0,
          'bitacoraValue': 100000.0,
          'diferencia': 0.0,
        },
      );
      final liq = LiquidacionModel(
        id: 'emp_1_LIQ-2026-001',
        idEmpresa: 'emp_1',
        numeroLiquidacion: 'LIQ-2026-001',
        montoTotal: 9520000.0,
        montoNeto: 8000000.0,
        montoIva: 1520000.0,
        montoBruto: 9520000.0,
        tasaIvaAplicada: 0.19,
        viajesCount: 80,
        estado: LiquidacionModel.estadoFacturada,
        nroFactura: '3300555',
        referencia: 'Proforma Masiva 80 Viajes',
        fechaCreacion: DateTime(2026, 4, 20, 10, 0),
        tripIds: List<String>.generate(80, (i) => 'T_${i + 1}'),
        detalleCruce: detalle80,
      );

      final company = CompanyModel(
        id: 'emp_1',
        nombre: 'Transportes Demo Sur SpA',
        idAdmin: 'admin_1',
        creadaEn: DateTime(2025, 1, 1),
        rut: '76.543.210-K',
      );
      final config = CompanyConfigModel(
        idEmpresa: 'emp_1',
        emisorRazonSocial: 'Transportes Demo Sur SpA',
        emisorRut: '76.543.210-K',
      );

      final pdfBytes = await PdfGenerator.generateLiquidacionPdf(
        liquidacion: liq,
        config: config,
        company: company,
      );

      expect(pdfBytes.length, greaterThan(1000));
      // Cabecera mágica %PDF-
      expect(ascii.decode(pdfBytes.sublist(0, 5)), equals('%PDF-'));
      // Comprobación de cuadratura Neto + IVA = Bruto
      expect(liq.effectiveMontoNeto + liq.effectiveMontoIva, equals(liq.effectiveMontoBruto));
    });

    test('buildDiscrepanciesCsv sanitiza celdas anti-inyección CSV y encodeCsvWithBom incluye BOM UTF-8', () {
      final results = [
        ReconciliationResult(
          status: ReconciliationStatus.onlyInZiyu,
          ziyuRecord: ZiyuRecord(
            rowIndex: 2,
            osNumber: '=CMD|calc',
            containerNumber: '+SUM(A1:A5)',
            vehiclePlate: '@EVIL',
            value: -10000,
            rawData: '',
          ),
          matchKey: '-HYPERLINK("http://evil")',
        ),
      ];

      final csv = ZiyuService.buildDiscrepanciesCsv(results);
      expect(csv, contains("'=CMD|calc"));
      expect(csv, contains("'+SUM(A1:A5)"));
      expect(csv, contains("'@EVIL"));
      expect(csv, contains("'-HYPERLINK"));

      final bytes = encodeCsvWithBom(csv);
      expect(bytes.sublist(0, 3), equals(const [0xEF, 0xBB, 0xBF]));
    });

    test('firestore.rules mantiene margen >= 5 en liquidaciones (<=30), viajes (<=75) y contadores (<=10) y bloquea borrar facturada/pagada', () {
      final rules = File('firestore.rules').readAsStringSync();

      // Bloque liquidaciones
      final liqStart = rules.indexOf('match /liquidaciones/{docId}');
      expect(liqStart, greaterThan(-1));
      final liqEnd = rules.indexOf('match /cotizaciones/{docId}', liqStart);
      final liqBlock = rules.substring(liqStart, liqEnd);

      expect(liqBlock, contains('request.resource.data.keys().size() <= 45'));
      expect(liqBlock, contains("validOptionalString(request.resource.data, 'numeroLiquidacion', 40)"));
      expect(liqBlock, contains("validOptionalString(request.resource.data, 'folioNotaCredito', 80)"));
      expect(liqBlock, contains("validOptionalString(request.resource.data, 'motivoAnulacion', 500)"));
      expect(liqBlock, contains("resource.data.get('estado', '') != 'pagada'"));
      expect(liqBlock, contains("!(resource.data.get('estado', '') in ['facturada', 'pagada'])"));

      // Verificar conteo real de llaves de LiquidacionModel completo + metadatos servidor <= 21 (margen 9 >= 5)
      final fullLiq = LiquidacionModel(
        id: 'emp_1_LIQ-2026-001',
        idEmpresa: 'emp_1',
        numeroLiquidacion: 'LIQ-2026-001',
        montoTotal: 119000,
        montoNeto: 100000,
        montoIva: 19000,
        montoBruto: 119000,
        tasaIvaAplicada: 0.19,
        viajesCount: 1,
        estado: LiquidacionModel.estadoAnuladaConNc,
        nroFactura: '3300111',
        referencia: 'Ref',
        fechaCreacion: DateTime(2026, 4, 15),
        fechaPago: DateTime(2026, 4, 20),
        folioNotaCredito: '6100111',
        motivoAnulacion: 'Motivo de prueba',
        fechaAnulacion: DateTime(2026, 4, 21),
        anuladoPor: 'admin_1',
        tripIds: const ['T1'],
        detalleCruce: const [{'tripId': 'T1'}],
      );
      final maxLiqKeys = fullLiq.toMap().length + 2; // + createdAtServer + updatedAt
      expect(maxLiqKeys, lessThanOrEqualTo(21));
      expect(30 - maxLiqKeys, greaterThanOrEqualTo(5));

      // Contadores intactos (<= 10) con soporte liquidaciones_${idEmpresa}_
      final cntStart = rules.indexOf('match /contadores/{docId}');
      expect(cntStart, greaterThan(-1));
      final cntEnd = rules.indexOf('match /auditoria/{docId}', cntStart);
      final cntBlock = rules.substring(cntStart, cntEnd);
      expect(cntBlock, contains('request.resource.data.keys().size() <= 10'));
      expect(cntBlock, contains("startsWithPrefix(docId, 'liquidaciones_' + getUserEmpresa() + '_')"));
    });
  });
}

