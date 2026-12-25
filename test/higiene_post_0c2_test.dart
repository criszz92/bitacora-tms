import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/models/ziyu_models.dart';
import 'package:bitacora/features/admin/domain/services/cuenta_corriente_service.dart';
import 'package:bitacora/features/admin/domain/services/ziyu_service.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/admin/presentation/widgets/conductores_view.dart';
import 'package:bitacora/features/auth/domain/models/company_model.dart';
import 'package:bitacora/features/auth/domain/models/invitation_model.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/presentation/screens/expense_form_screen.dart';

void main() {
  const empId = 'transportes_inostroza_WLWS';
  const vehDocId = 'transportes_inostroza_WLWS_JHBZ64';

  group('Higiene 0C-2 (1) — Invitaciones ADMIN excluidas de Gestión de Conductores', () {
    test('filterForDriverManagement conserva CHOFER y legacy sin rol, y excluye rol ADMIN', () {
      final now = DateTime(2026, 12, 25, 10, 0);
      final future = now.add(const Duration(hours: 48));

      final choferInv = InvitationModel.fromMap({
        'codigo': 'BIT-CHOF-0001-AAAA',
        'idEmpresa': empId,
        'rol': 'CHOFER',
        'usada': false,
        'revocada': false,
        'creadaEn': now.toIso8601String(),
        'expiresAt': future.toIso8601String(),
      }, 'BIT-CHOF-0001-AAAA');

      final legacySinRol = InvitationModel.fromMap({
        'codigo': 'BIT-LEGC-0002-BBBB',
        'idEmpresa': empId,
        'usada': false,
        'revocada': false,
        'creadaEn': now.toIso8601String(),
        'expiresAt': future.toIso8601String(),
      }, 'BIT-LEGC-0002-BBBB');

      final adminInv = InvitationModel.fromMap({
        'codigo': 'BIT-ADMN-0003-CCCC',
        'idEmpresa': empId,
        'rol': 'ADMIN',
        'usada': false,
        'revocada': false,
        'creadaEn': now.toIso8601String(),
        'expiresAt': future.toIso8601String(),
      }, 'BIT-ADMN-0003-CCCC');

      final adminLowerInv = InvitationModel.fromMap({
        'codigo': 'BIT-ADMN-0004-DDDD',
        'idEmpresa': empId,
        'rol': ' admin ',
        'usada': false,
        'revocada': false,
        'creadaEn': now.toIso8601String(),
        'expiresAt': future.toIso8601String(),
      }, 'BIT-ADMN-0004-DDDD');

      final filtered = InvitationModel.filterForDriverManagement([
        choferInv,
        legacySinRol,
        adminInv,
        adminLowerInv,
      ]);

      expect(filtered.map((e) => e.codigo), ['BIT-CHOF-0001-AAAA', 'BIT-LEGC-0002-BBBB']);
      expect(legacySinRol.isChoferInvitation, isTrue);
      expect(adminInv.isAdminInvitation, isTrue);
      expect(adminLowerInv.isAdminInvitation, isTrue);
    });

    testWidgets(
      'ConductoresView excluye invitaciones ADMIN tanto del listado como del banner "Cupo de conductores"',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final now = DateTime.now();
        final future = now.add(const Duration(hours: 48));

        final company = CompanyModel(
          id: empId,
          nombre: 'Transportes Inostroza SpA',
          idAdmin: 'super_1',
          creadaEn: now,
          maxCamiones: 2,
          maxChoferes: 5,
        );

        final driver1 = UserModel(
          uid: 'chofer_1',
          nombre: 'Juan Pérez',
          email: 'juan@inostroza.cl',
          rol: 'CHOFER',
          idEmpresa: empId,
          activo: true,
        );

        final mixedInvitations = <InvitationModel>[
          InvitationModel(
            id: 'BIT-CHOF-1111-AAAA',
            codigo: 'BIT-CHOF-1111-AAAA',
            idEmpresa: empId,
            rol: 'CHOFER',
            usada: false,
            creadaEn: now,
            expiresAt: future,
          ),
          InvitationModel.fromMap({
            'codigo': 'BIT-LEGC-2222-BBBB',
            'idEmpresa': empId,
            'usada': false,
            'creadaEn': now.toIso8601String(),
            'expiresAt': future.toIso8601String(),
          }, 'BIT-LEGC-2222-BBBB'),
          InvitationModel(
            id: 'BIT-ADMN-9999-XXXX',
            codigo: 'BIT-ADMN-9999-XXXX',
            idEmpresa: empId,
            rol: 'ADMIN',
            usada: false,
            creadaEn: now,
            expiresAt: future,
          ),
          InvitationModel(
            id: 'BIT-ADMN-8888-YYYY',
            codigo: 'BIT-ADMN-8888-YYYY',
            idEmpresa: empId,
            rol: 'ADMIN',
            usada: false,
            creadaEn: now,
            expiresAt: future,
          ),
        ];

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              currentCompanyProvider.overrideWith((ref) => Stream.value(company)),
              choferesProvider.overrideWith((ref) => Stream.value([driver1])),
              companyConfigProvider.overrideWith(
                (ref) => Stream.value(CompanyConfigModel(idEmpresa: empId)),
              ),
              adminVehiclesProvider.overrideWith((ref) => Stream.value(const <VehicleModel>[])),
              // Inyectamos lista cruda mezclada para verificar defensa en profundidad de ConductoresView
              companyInvitationsProvider.overrideWith((ref) => Stream.value(mixedInvitations)),
            ],
            child: MaterialApp(
              theme: AppTheme.darkTheme,
              home: const Scaffold(body: ConductoresView()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Banner "Cupo de conductores": 1 activo + 2 invitaciones (CHOFER + legacy), JAMÁS 4
        expect(find.textContaining('1 activos + 2 invitaciones / 5 permitidos'), findsOneWidget);

        // Sección "Invitaciones pendientes (2)": muestra solo códigos de chofer, nunca los ADMIN
        expect(find.text('Invitaciones pendientes (2)'), findsOneWidget);
        expect(find.text('BIT-CHOF-1111-AAAA'), findsOneWidget);
        expect(find.text('BIT-LEGC-2222-BBBB'), findsOneWidget);
        expect(find.text('BIT-ADMN-9999-XXXX'), findsNothing);
        expect(find.text('BIT-ADMN-8888-YYYY'), findsNothing);
      },
    );
  });

  group('Higiene 0C-2 (2) — Rentabilidad por Patente y Gastos Móviles', () {
    final activeTruck = VehicleModel(
      id: vehDocId,
      patente: 'JHBZ64',
      idEmpresa: empId,
      tipoUnidad: 'tractocamion',
      estadoOperativo: 'disponible',
    );

    test('agrupa en una sola unidad gastos con vehicleId=docId (v1.1.28+39), patente y formato con guiones', () {
      final trip = TripModel(
        id: 'viaje_dic_1',
        idEmpresa: empId,
        idChofer: 'chofer_1',
        idJornada: 'jor_1',
        origin: 'San Vicente',
        destination: 'Coronel',
        status: 'Finalizado',
        startDate: DateTime(2026, 12, 24, 7, 0),
        cargoType: 'completo',
        client: 'Mandante A',
        mandante: 'Mandante A',
        value: 500000,
        billingType: 'OS',
        vehicleId: 'JHBZ64',
        vehicleDocId: vehDocId,
        comments: '',
        comisionMontoCalculado: 50000,
      );

      final gastos = <ExpenseModel>[
        // Gasto Web / backfill con patente directa
        ExpenseModel(
          id: 'g_patente',
          idEmpresa: empId,
          idChofer: 'chofer_1',
          idJornada: 'jor_1',
          tripId: 'viaje_dic_1',
          amount: 100000,
          type: 'Combustible',
          litros: 100,
          date: DateTime(2026, 12, 24, 9, 0),
          description: 'Copec',
          status: 'Pagado',
          vehicleId: 'JHBZ64',
          vehicleDocId: vehDocId,
        ),
        // Gasto móvil actual v1.1.28+39 guardado con vehicleId = docId canónico
        ExpenseModel(
          id: 'g_docid_v128',
          idEmpresa: empId,
          idChofer: 'chofer_1',
          idJornada: 'jor_1',
          tripId: 'viaje_dic_1',
          amount: 25000,
          type: 'Peaje',
          date: DateTime(2026, 12, 24, 10, 0),
          description: 'Peaje Troncal',
          status: 'Pendiente',
          vehicleId: vehDocId,
        ),
        // Gasto con patente con guiones
        ExpenseModel(
          id: 'g_guiones',
          idEmpresa: empId,
          idChofer: 'chofer_1',
          idJornada: 'jor_1',
          tripId: 'viaje_dic_1',
          amount: 15000,
          type: 'Mantenimiento',
          date: DateTime(2026, 12, 24, 11, 0),
          description: 'Parche',
          status: 'Pendiente',
          vehicleId: 'JH-BZ-64',
        ),
      ];

      final rentWithFleet = CuentaCorrienteService.calcularRentabilidadReal(
        movimientos: const [],
        viajes: [trip],
        gastos: gastos,
        viaticos: const [],
        vehicles: [activeTruck],
      );

      expect(rentWithFleet.porPatente, hasLength(1));
      expect(rentWithFleet.porPatente.first.clave, 'JHBZ64');
      expect(rentWithFleet.porPatente.first.ingresosNetos, 500000.0);
      // 100k combustible + 25k peaje + 15k mant + 50k comisión = 190k
      expect(rentWithFleet.porPatente.first.costosDirectosTotales, 190000.0);
      expect(rentWithFleet.porPatente.first.margenNeto, 310000.0);

      // Incluso sin catálogo de flota en memoria, el fallback canónico `${idEmpresa}_${PATENTE}` unifica la patente
      final rentWithoutFleet = CuentaCorrienteService.calcularRentabilidadReal(
        movimientos: const [],
        viajes: [trip],
        gastos: gastos,
        viaticos: const [],
      );
      expect(rentWithoutFleet.porPatente, hasLength(1));
      expect(rentWithoutFleet.porPatente.first.clave, 'JHBZ64');
      expect(rentWithoutFleet.porPatente.first.costosDirectosTotales, 190000.0);
    });

    test('ExpenseFuelGuardLogic + ExpenseModel guardan patente en vehicleId y docId en vehicleDocId', () {
      final identity = ExpenseFuelGuardLogic.resolveExpenseVehicleIdentity(
        selectedVehicle: activeTruck,
        fallbackPlate: 'JH-BZ-64',
      );
      expect(identity.vehicleId, 'JHBZ64');
      expect(identity.vehicleDocId, vehDocId);

      final expense = ExpenseModel(
        id: 'EXP-1',
        idEmpresa: empId,
        idChofer: 'chofer_1',
        idJornada: 'jor_1',
        amount: 12000,
        type: 'Peaje',
        date: DateTime(2026, 12, 25, 8, 30),
        description: 'Peaje Ruta 160',
        status: 'Pendiente',
        vehicleId: identity.vehicleId,
        vehicleDocId: identity.vehicleDocId,
      );

      final serialized = expense.toMap();
      expect(serialized['vehicleId'], 'JHBZ64');
      expect(serialized['vehicleDocId'], vehDocId);

      final roundTripped = ExpenseModel.fromMap(serialized, 'EXP-1');
      expect(roundTripped.vehicleId, 'JHBZ64');
      expect(roundTripped.vehicleDocId, vehDocId);
    });
  });

  group('Higiene 0C-2 (3) — Ajuste preventivo Conciliación Ziyu y TripModel.vehicleDocId', () {
    final activeTruck = VehicleModel(
      id: vehDocId,
      patente: 'JHBZ64',
      idEmpresa: empId,
      tipoUnidad: 'tractocamion',
      estadoOperativo: 'disponible',
    );

    test('TripModel serializa y deserializa vehicleDocId de forma aditiva', () {
      final trip = TripModel(
        id: 't_docid',
        idEmpresa: empId,
        idChofer: 'chofer_1',
        idJornada: 'jor_1',
        origin: 'Puerto',
        destination: 'Planta',
        status: 'Finalizado',
        startDate: DateTime(2026, 12, 24, 8, 0),
        cargoType: 'completo',
        client: 'Cliente X',
        mandante: 'Cliente X',
        value: 150000,
        billingType: 'OS',
        vehicleId: 'JHBZ64',
        vehicleDocId: vehDocId,
        comments: '',
      );

      final map = trip.toMap();
      expect(map['vehicleDocId'], vehDocId);
      final parsed = TripModel.fromMap(map, 't_docid');
      expect(parsed.vehicleDocId, vehDocId);
      expect(parsed.copyWith(clearVehicleDocId: true).vehicleDocId, isNull);
    });

    test('ZiyuService.reconcile usa vehicleDocId como fallback válido sin relajar Candado 3', () {
      final tripWithDocFallback = TripModel(
        id: 'trip_fallback_ok',
        idEmpresa: empId,
        idChofer: 'chofer_1',
        idJornada: 'jor_1',
        origin: 'San Vicente',
        destination: 'Coronel',
        status: 'Finalizado',
        startDate: DateTime(2026, 12, 24, 9, 0),
        cargoType: 'completo',
        containerNumber: 'TTNU8767384',
        osNumber: '115332',
        client: 'Medlog',
        mandante: 'Medlog',
        value: 150794,
        billingType: 'OS',
        vehicleId: 'VEH-1787795991810',
        vehicleDocId: vehDocId,
        comments: '',
      );

      final ziyu = ZiyuRecord(
        rowIndex: 2,
        osNumber: '115332',
        containerNumber: 'TTNU8767384',
        value: 150794,
        date: DateTime(2026, 12, 24),
        vehiclePlate: 'JHBZ64',
        rawData: 'row',
      );

      final results = ZiyuService.reconcile(
        ziyuRecords: [ziyu],
        bitacoraTrips: [tripWithDocFallback],
        vehicles: [activeTruck],
        enforceRegisteredMotorized: true,
      );

      expect(results, hasLength(1));
      expect(results.first.status, ReconciliationStatus.matched);
      expect(results.first.tripModel?.id, 'trip_fallback_ok');
    });

    test('ZiyuService.reconcile mantiene bloqueo estricto para ID legacy huérfano con diagnóstico claro', () {
      final orphanLegacyTrip = TripModel(
        id: 'trip_legacy_orphan',
        idEmpresa: empId,
        idChofer: 'chofer_1',
        idJornada: 'jor_1',
        origin: 'San Vicente',
        destination: 'Coronel',
        status: 'Finalizado',
        startDate: DateTime(2026, 12, 24, 9, 0),
        cargoType: 'completo',
        osNumber: '115999',
        client: 'Medlog',
        mandante: 'Medlog',
        value: 180000,
        billingType: 'OS',
        vehicleId: 'VEH-1777439735562',
        comments: '',
      );

      final unknownPlateTrip = TripModel(
        id: 'trip_unknown_plate',
        idEmpresa: empId,
        idChofer: 'chofer_1',
        idJornada: 'jor_1',
        origin: 'San Vicente',
        destination: 'Coronel',
        status: 'Finalizado',
        startDate: DateTime(2026, 12, 24, 10, 0),
        cargoType: 'completo',
        osNumber: '116000',
        client: 'Medlog',
        mandante: 'Medlog',
        value: 190000,
        billingType: 'OS',
        vehicleId: 'ZZZZ99',
        comments: '',
      );

      final results = ZiyuService.reconcile(
        ziyuRecords: const [],
        bitacoraTrips: [orphanLegacyTrip, unknownPlateTrip],
        vehicles: [activeTruck],
        enforceRegisteredMotorized: true,
      );

      final legacyRes = results.firstWhere((r) => r.tripModel?.id == 'trip_legacy_orphan');
      expect(legacyRes.status, ReconciliationStatus.unregisteredVehicle);
      expect(legacyRes.blockReason, contains('ID legacy huérfano'));
      expect(legacyRes.blockReason, contains('VEH-1777439735562'));

      final unknownRes = results.firstWhere((r) => r.tripModel?.id == 'trip_unknown_plate');
      expect(unknownRes.status, ReconciliationStatus.unregisteredVehicle);
      expect(unknownRes.blockReason, contains('ZZZZ99'));
      expect(unknownRes.blockReason, isNot(contains('ID legacy huérfano')));
    });

    test('firestore.indexes.json mantiene exactamente 24 índices (0 índices nuevos)', () {
      final raw = File('firestore.indexes.json').readAsStringSync();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final indexes = decoded['indexes'] as List<dynamic>;
      expect(indexes, hasLength(24));
    });
  });
}
