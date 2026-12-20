import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bitacora/core/utils/chilean_financial_calculator.dart';
import 'package:bitacora/core/utils/tms_backbone.dart';
import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/domain/models/client_tariff_model.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/models/incidencia_model.dart';
import 'package:bitacora/features/admin/domain/models/infraestructura_vial_model.dart';
import 'package:bitacora/features/admin/domain/models/liquidacion_model.dart';
import 'package:bitacora/features/admin/domain/models/ziyu_models.dart';
import 'package:bitacora/features/admin/domain/services/cierre_mensual_service.dart';
import 'package:bitacora/features/admin/domain/services/dispatch_availability_service.dart';
import 'package:bitacora/features/admin/domain/services/modogps_service.dart';
import 'package:bitacora/features/admin/domain/services/tenant_excel_importer_service.dart';
import 'package:bitacora/features/admin/domain/services/ziyu_service.dart';
import 'package:bitacora/features/auth/data/repositories/auth_repository.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/features/driver/presentation/screens/driver_profile_screen.dart';
import 'package:bitacora/features/trips/data/repositories/trip_repository.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/shift_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_milestone.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/domain/services/container_validator.dart';
import 'package:bitacora/features/trips/domain/services/mop_compliance_service.dart';
import 'package:bitacora/features/trips/presentation/providers/trip_provider.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Construye un archivo `.xlsx` OOXML mínimo válido en memoria para probar el
/// importador real `TenantExcelImporterService.parseWorkbook` sin depender de
/// archivos externos en disco.
Uint8List _buildMinimalXlsx(Map<String, List<List<dynamic>>> sheets) {
  String xmlEscape(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  String colRef(int colIdx) {
    int n = colIdx + 1;
    final buf = StringBuffer();
    while (n > 0) {
      final rem = (n - 1) % 26;
      buf.writeCharCode(65 + rem);
      n = (n - 1) ~/ 26;
    }
    return buf.toString().split('').reversed.join();
  }

  final sheetEntries = sheets.entries.toList();
  final files = <String, Uint8List>{};
  final overrides = StringBuffer();
  final wbSheets = StringBuffer();
  final wbRels = StringBuffer();

  for (int idx = 0; idx < sheetEntries.length; idx++) {
    final sheetNum = idx + 1;
    final sheetName = sheetEntries[idx].key;
    final rows = sheetEntries[idx].value;

    overrides.write(
      '<Override PartName="/xl/worksheets/sheet$sheetNum.xml" '
      'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>',
    );
    wbSheets.write(
      '<sheet name="${xmlEscape(sheetName)}" sheetId="$sheetNum" r:id="rId$sheetNum"/>',
    );
    wbRels.write(
      '<Relationship Id="rId$sheetNum" '
      'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" '
      'Target="worksheets/sheet$sheetNum.xml"/>',
    );

    final ws = StringBuffer()
      ..write(
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>',
      );
    for (int r = 0; r < rows.length; r++) {
      final row = rows[r];
      final rowNum = r + 1;
      ws.write('<row r="$rowNum">');
      for (int c = 0; c < row.length; c++) {
        final val = row[c];
        if (val == null) continue;
        final ref = '${colRef(c)}$rowNum';
        if (val is num) {
          ws.write('<c r="$ref"><v>$val</v></c>');
        } else if (val is bool) {
          ws.write('<c r="$ref" t="b"><v>${val ? 1 : 0}</v></c>');
        } else {
          final str = val.toString();
          if (str.isEmpty) continue;
          ws.write('<c r="$ref" t="inlineStr"><is><t>${xmlEscape(str)}</t></is></c>');
        }
      }
      ws.write('</row>');
    }
    ws.write('</sheetData></worksheet>');
    files['xl/worksheets/sheet$sheetNum.xml'] = Uint8List.fromList(utf8.encode(ws.toString()));
  }

  files['[Content_Types].xml'] = Uint8List.fromList(utf8.encode(
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
    '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
    '<Default Extension="xml" ContentType="application/xml"/>'
    '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
    '${overrides.toString()}'
    '</Types>',
  ));
  files['_rels/.rels'] = Uint8List.fromList(utf8.encode(
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
    '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
    '</Relationships>',
  ));
  files['xl/workbook.xml'] = Uint8List.fromList(utf8.encode(
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
    'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
    '<sheets>${wbSheets.toString()}</sheets>'
    '</workbook>',
  ));
  files['xl/_rels/workbook.xml.rels'] = Uint8List.fromList(utf8.encode(
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
    '${wbRels.toString()}'
    '</Relationships>',
  ));

  return _encodeZipStore(files);
}

int _crc32(Uint8List data) {
  int crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc ^= byte;
    for (int i = 0; i < 8; i++) {
      if ((crc & 1) != 0) {
        crc = (crc >>> 1) ^ 0xEDB88320;
      } else {
        crc >>>= 1;
      }
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

Uint8List _encodeZipStore(Map<String, Uint8List> files) {
  final out = BytesBuilder(copy: false);
  final centralDir = BytesBuilder(copy: false);
  int offset = 0;

  void writeUint16(BytesBuilder b, int v) => b.add([v & 0xFF, (v >> 8) & 0xFF]);
  void writeUint32(BytesBuilder b, int v) => b.add([
        v & 0xFF,
        (v >> 8) & 0xFF,
        (v >> 16) & 0xFF,
        (v >> 24) & 0xFF,
      ]);

  for (final entry in files.entries) {
    final nameBytes = Uint8List.fromList(utf8.encode(entry.key));
    final data = entry.value;
    final crc = _crc32(data);
    final localOffset = offset;

    writeUint32(out, 0x04034b50);
    writeUint16(out, 20);
    writeUint16(out, 0);
    writeUint16(out, 0);
    writeUint16(out, 0);
    writeUint16(out, 0);
    writeUint32(out, crc);
    writeUint32(out, data.length);
    writeUint32(out, data.length);
    writeUint16(out, nameBytes.length);
    writeUint16(out, 0);
    out.add(nameBytes);
    out.add(data);
    offset += 30 + nameBytes.length + data.length;

    writeUint32(centralDir, 0x02014b50);
    writeUint16(centralDir, 20);
    writeUint16(centralDir, 20);
    writeUint16(centralDir, 0);
    writeUint16(centralDir, 0);
    writeUint16(centralDir, 0);
    writeUint16(centralDir, 0);
    writeUint32(centralDir, crc);
    writeUint32(centralDir, data.length);
    writeUint32(centralDir, data.length);
    writeUint16(centralDir, nameBytes.length);
    writeUint16(centralDir, 0);
    writeUint16(centralDir, 0);
    writeUint16(centralDir, 0);
    writeUint16(centralDir, 0);
    writeUint32(centralDir, 0);
    writeUint32(centralDir, localOffset);
    centralDir.add(nameBytes);
  }

  final cdBytes = centralDir.toBytes();
  final cdOffset = offset;
  out.add(cdBytes);

  writeUint32(out, 0x06054b50);
  writeUint16(out, 0);
  writeUint16(out, 0);
  writeUint16(out, files.length);
  writeUint16(out, files.length);
  writeUint32(out, cdBytes.length);
  writeUint32(out, cdOffset);
  writeUint16(out, 0);
  return out.toBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 1. CADENA E2E COMPLETA B03–B09B SOBRE EMPRESA B (AISLADA DE EMPRESA A)
  // ═══════════════════════════════════════════════════════════════════════════
  group('B10B-E2E — Cadena integral B03–B09B en Empresa B sin afectar Empresa A', () {
    test('Onboarding → Excel → Despacho MOP/25bis → Relevo A→B → Diésel Tracto/Genset → Cierre Web → Ziyu/LIQ → Viáticos/Nómina/F29', () async {
      final db = FakeFirebaseFirestore();
      final simulatedNow = DateTime(2026, 12, 5, 10, 0);
      final cierreSvc = CierreMensualService(
        firestore: db,
        nowProvider: () => simulatedNow,
      );
      addTearDown(cierreSvc.dispose);

      final authRepo = AuthRepository(firestore: db);
      final adminRepo = AdminRepository(db: db, cierreService: cierreSvc);

      // ── Sembrar Empresa A paralela (debe permanecer 100% intacta al final) ──
      const empA = 'empresa_a_intacta';
      await db.collection('empresas').doc(empA).set({
        'nombre': 'Transportes Empresa A SpA',
        'idAdmin': 'admin-a',
        'rut': '76.111.222-3',
      });
      await db.collection('configuraciones_empresa').doc(empA).set(
        CompanyConfigModel.initialDefaults(idEmpresa: empA, emisorRazonSocial: 'Empresa A SpA').toMap(),
      );
      await db.collection('vehiculos').doc('${empA}_AA1122').set(
        VehicleModel(
          id: '${empA}_AA1122',
          idEmpresa: empA,
          patente: 'AA-11-22',
          currentOdometer: 500000.0,
        ).toMap(),
      );
      await db.collection('viajes').doc('trip-emp-a-1').set({
        'idEmpresa': empA,
        'idChofer': 'driver-a',
        'status': 'Finalizado',
        'value': 999000.0,
        'startDate': DateTime(2026, 11, 10, 8, 0).toIso8601String(),
      });

      // ───────────────────────────────────────────────────────────────────────
      // PASO E2E 1 — ONBOARDING ATÓMICO + IMPORTACIÓN EXCEL EMPRESA B (B09B)
      // ───────────────────────────────────────────────────────────────────────
      const adminBUid = 'admin-b-uid';
      final empB = await authRepo.createAdminProfileForUid(
        uid: adminBUid,
        email: 'admin@valpocargo.cl',
        nombre: 'Camila Soto',
        nombreEmpresa: 'Transportes Valpo Cargo SpA',
        rutEmpresa: '76543210-3',
        giro: 'Transporte de carga por carretera',
        direccion: 'Camino La Pólvora 800, Valparaíso',
        tipoOperacion: 'Contenedores / Puerto',
      );

      final empBDoc = await db.collection('empresas').doc(empB).get();
      final adminBDoc = await db.collection('usuarios').doc(adminBUid).get();
      final cfgBDoc = await db.collection('configuraciones_empresa').doc(empB).get();
      expect(empBDoc.exists, isTrue);
      expect(adminBDoc.exists, isTrue);
      expect(adminBDoc.data()?['rol'], equals('ADMIN'));
      expect(adminBDoc.data()!.containsKey('isSuperAdmin'), isFalse);
      expect(cfgBDoc.exists, isTrue);

      final xlsxBytes = _buildMinimalXlsx({
        '1_EMPRESA': [
          ['HEIRLOG TMS — FICHA EMPRESA'],
          ['Instrucciones'],
          ['Campo', 'Valor'],
          ['Razón Social', 'Transportes Valpo Cargo SpA'],
          ['Nombre Fantasía', 'Valpo Cargo'],
          ['RUT', '76.543.210-3'],
          ['Giro', 'Transporte de carga por carretera'],
          ['Dirección', 'Camino La Pólvora 800, Valparaíso'],
          ['Correo Admin', 'admin@valpocargo.cl'],
          ['Teléfono', '+56 9 7777 8888'],
          ['Tipo Operación', 'Contenedores / Puerto'],
          ['Tramo IEPD', '70% — Ventas > 2.400 y <= 6.000 UF'],
          ['Viático Día Hábil', '20.000'],
          ['Viático Festivo', '30.000'],
          ['Tasa PPM', '1.5%'],
        ],
        '2_FLOTA': [
          ['FLOTA'],
          ['Nota'],
          [
            'Patente', 'Propiedad', 'Tipo Unidad', 'Marca', 'Modelo', 'Año',
            'Tracción MOP', 'Config. Ejes MOP', 'Sep. >2,4m?', 'Tara Real kg',
            'PBV Máx kg', 'Config. Contenedores', 'Estanque Tracto L',
            '¿Tiene Genset/Aux?', 'Estanque Aux L', 'Categoría Peaje',
            'Odómetro Actual km', 'Nombre Fletero',
          ],
          ['EJ: XX-YY-99', 'Propia', 'Tractocamión', 'Volvo', 'FH', 2024, '6x4', 'N/A', 'N/A', 0, 25000, '', 600, 'No', 0, 'Más de 2 ejes', 0, ''],
          // 1 Tracto 6x4 propio (odómetro inicial 100.000 km)
          ['BC-DF-12', 'Propia', 'Tractocamión', 'Scania', 'R500', 2024, '6x4', 'N/A', 'N/A', '8.500', '25.000', '', 600, 'No', 0, 'Más de 2 ejes', 100000, ''],
          // 1 Rampla portacontenedor con Genset auxiliar
          ['RM-PL-88', 'Propia', 'Rampla Portacontenedor', 'Randon', 'SR', 2023, 'N/A', '3RD', 'Sí', '6.200', '35.000', "1×40' HC", 0, 'Sí', 200, 'Más de 2 ejes', 0, ''],
        ],
        '3_CONDUCTORES': [
          ['CONDUCTORES'],
          ['Nota'],
          [
            'Nombre', 'RUT', 'Modo Operación', 'Correo', 'Teléfono', 'Tipo Contrato',
            'Estado Laboral', 'Sueldo Base', '% Comisión', 'Colación', 'Movilización',
            'AFP', 'Salud', 'Patente Habitual',
          ],
          ['EJ: Demo', '1-1', 'SOLO WEB', '', '', 'Indefinido', 'activo', 550000, 8, 0, 0, 'Modelo', 'Fonasa', ''],
          // 1 Chofer pasivo SOLO WEB
          ['Carlos Pasivo A', '15.123.456-9', 'SOLO WEB', 'carlos@valpocargo.cl', '+56911110000', 'Indefinido', 'activo', '600.000', '10%', '50.000', '30.000', 'Modelo', 'Fonasa', 'BC-DF-12'],
        ],
        '4_CLIENTES_TARIFARIO': [
          ['CLIENTES'],
          ['Nota'],
          [
            'Cliente', 'RUT Cliente', 'Tipo Servicio', 'Contenedor/Equipo', 'Origen', 'Destino',
            'Distancia km', 'Tarifa Cliente NETA', 'Modalidad Fact.', 'Costo Tercero NETO',
            'Hrs Libres Estadía', 'Valor Hr Sobre-estadía', 'Peajes Est.', 'Vigencia/Notas',
          ],
          ['EJ: Demo', '1-1', 'Importación', "40' HC", 'A', 'B', 100, 0, 'OS', 0, 2, 0, 0, ''],
          ['Importadora Pacífico Sur S.A.', '76.543.210-3', 'Importación', "1×40' HC", 'TPS Valparaíso', 'Bodega Santiago Poniente', 150, '500.000', 'OS', 0, 2, 25000, 18500, 'Vigente 2026'],
        ],
        '5_GASTOS_FIJOS': [
          ['GASTOS FIJOS'],
          ['Nota'],
          ['Concepto', 'Categoría', 'Tipo Doc. Tributario', 'Monto Mensual', '¿Bruto o Neto?', 'Día Venc.', 'Patente Opcional'],
          ['EJ: Demo', 'Seguro', 'FACTURA_AFECTA', 0, 'NETO', 99, ''],
          // 1 Gasto fijo afecto ($100.000 neto -> $119.000 bruto con $19.000 IVA crédito)
          ['Seguro Flota Mensual', 'Seguro', 'FACTURA_AFECTA', '100.000', 'NETO', 5, 'BC-DF-12'],
        ],
      });

      final importPlan = TenantExcelImporterService.parseWorkbook(xlsxBytes, idEmpresa: empB);
      expect(importPlan.hasFatalError, isFalse, reason: importPlan.fatalError);
      expect(importPlan.errors, isEmpty);

      final commitRes = await adminRepo.commitTenantExcelImport(
        idEmpresa: empB,
        adminUid: adminBUid,
        adminNombre: 'Camila Soto',
        plan: importPlan,
        fileName: 'carga_inicial_valpo.xlsx',
      );
      expect(commitRes.companyUpdated, isTrue);
      expect(commitRes.vehiclesWritten, equals(2));
      expect(commitRes.passiveDriversWritten, equals(1));
      expect(commitRes.clientsWritten, equals(1));
      expect(commitRes.tariffRoutesWritten, equals(1));
      expect(commitRes.recurringExpensesWritten, equals(1));

      // Recuperar entidades creadas en Empresa B
      final vehsBSnap = await db.collection('vehiculos').where('idEmpresa', isEqualTo: empB).get();
      final vehsB = vehsBSnap.docs.map((d) => VehicleModel.fromMap(d.data(), d.id)).toList();
      final tractorRaw = vehsB.firstWhere((v) => v.isTractocamion);
      final ramplaRaw = vehsB.firstWhere((v) => v.isSemirremolque);

      // Calibrar línea base inicial de estanques para poder medir rendimiento km/L y L/h exacto
      final tractor = tractorRaw.copyWith(
        tanqueCalibrado: true,
        ultimoLlenadoKm: 99880.0,
        ultimoLlenadoFecha: DateTime(2026, 11, 1, 8, 0),
        litrosParcialesAcumulados: 0.0,
      );
      await db.collection('vehiculos').doc(tractor.id).set(tractor.toMap(), SetOptions(merge: true));

      final rampla = ramplaRaw.copyWith(
        tieneEquipoAuxiliar: true,
        tipoEquipoAuxiliar: 'Genset',
        capacidadEstanqueAuxiliar: 200.0,
        horometroActualAuxiliar: 500.0,
        tanqueAuxiliarCalibrado: true,
        ultimoLlenadoHorometroAuxiliar: 500.0,
        ultimoLlenadoFechaAuxiliar: DateTime(2026, 11, 1, 8, 0),
        litrosParcialesAuxiliarAcumulados: 0.0,
      );
      await db.collection('vehiculos').doc(rampla.id).set(rampla.toMap(), SetOptions(merge: true));

      final driversBSnap = await db
          .collection('usuarios')
          .where('idEmpresa', isEqualTo: empB)
          .where('rol', isEqualTo: 'CHOFER')
          .get();
      final choferA = UserModel.fromMap(driversBSnap.docs.first.data(), driversBSnap.docs.first.id);
      expect(choferA.isChoferPasivo, isTrue);

      // Alta de Chofer B (pasivo) para ejecutar relevo A -> B
      final choferB = await adminRepo.createPassiveDriver(
        idEmpresa: empB,
        nombre: 'Roberto Relevo B',
        rut: '76.543.210-3',
        patenteAsignada: tractor.patente,
        sueldoBase: 600000,
        tipoContrato: 'Indefinido',
        adminUid: adminBUid,
        adminNombre: 'Camila Soto',
      );
      expect(choferB.isChoferPasivo, isTrue);

      final clientBSnap = await db.collection('clientes').where('idEmpresa', isEqualTo: empB).get();
      final clientB = ClientTariffModel.fromMap(clientBSnap.docs.first.data(), clientBSnap.docs.first.id);
      final tramoContratado = clientB.tramosContratados.first;

      // ───────────────────────────────────────────────────────────────────────
      // PASO E2E 2 — DESPACHO SIN OS + MOP D.S. 158 + ART. 25 BIS + INICIO WEB
      // ───────────────────────────────────────────────────────────────────────
      final mopEval = MopComplianceService.evaluate(
        tracto: tractor,
        rampla: rampla,
        pesoCargaTon: 22.0,
        pesoTipo: MopComplianceService.pesoTipoNeto,
        tipoContenedor: "40' HC",
        incluyeGenset: true,
        tramo: tramoContratado,
      );
      expect(mopEval.tieneSobrepeso, isFalse);
      expect(mopEval.cumpleMop, isTrue);
      expect(mopEval.pbvEstimadoTon, lessThanOrEqualTo(45.0));

      final tripStart = DateTime(2026, 11, 12, 8, 0);
      final availability = DispatchAvailabilityService.evaluateDrivers(
        drivers: [choferA, choferB],
        shifts: const <ShiftModel>[],
        fechaProgramada: tripStart,
        exigirArt25BisEstricto: true,
      );
      expect(availability.every((e) => !e.bloqueado), isTrue);

      final adminUser = UserModel.fromMap(adminBDoc.data()!, adminBUid);
      final tripRepoWeb = TripRepository(
        firestore: db,
        currentUser: adminUser,
        cierreService: cierreSvc,
      );

      final dispatchedDraft = TripModel(
        id: 'trip-e2e-b-1',
        idEmpresa: empB,
        idChofer: choferA.uid,
        idJornada: 'WEB_DESPACHO',
        origin: tramoContratado.origen,
        destination: tramoContratado.destino,
        client: clientB.razonSocial,
        mandante: clientB.razonSocial,
        cargoType: "Contenedor 40' HC",
        tipoOperacion: TripModel.opImportacion,
        value: tramoContratado.tarifaFlete,
        tarifaFlete: tramoContratado.tarifaFlete,
        billingType: TripModel.billingTypeOs,
        osNumber: null,
        comments: 'Despacho importación sin OS previa',
        status: 'Programado',
        startDate: tripStart,
        vehicleId: tractor.patente,
        patenteRemolque: rampla.patente,
        comisionTipoAplicado: 'porcentaje_empresa',
        comisionPorcentajeAplicado: 10.0,
        comisionMontoCalculado: 50000.0,
        participantesUids: [choferA.uid],
      );
      final dispatchedTrip = await adminRepo.createDispatchTrip(
        trip: dispatchedDraft,
        adminUid: adminBUid,
        adminNombre: adminUser.nombre,
        driverName: choferA.nombre,
        documentosPendientes: true,
      );

      await tripRepoWeb.iniciarViajeDesdeWeb(
        tripId: dispatchedTrip.id,
        adminUid: adminBUid,
        adminNombre: adminUser.nombre,
        startDate: tripStart,
      );
      final startedData = (await db.collection('viajes').doc(dispatchedTrip.id).get()).data()!;
      expect(startedData['status'], equals('En Ruta'));
      expect(startedData['osNumber'], isNull);
      expect(startedData['containerNumber'], isNull);

      // ───────────────────────────────────────────────────────────────────────
      // PASO E2E 3 — RELEVO EN RUTA A → B (B03B)
      // ───────────────────────────────────────────────────────────────────────
      const double kmTramoA = 120.0;
      const double kmTramoB = 180.0;
      await adminRepo.registrarRelevoViaje(
        tripId: dispatchedTrip.id,
        idEmpresa: empB,
        conductorAId: choferA.uid,
        conductorANombre: choferA.nombre,
        patenteTractoA: tractor.patente,
        kmTramoA: kmTramoA,
        conductorBId: choferB.uid,
        conductorBNombre: choferB.nombre,
        patenteTractoB: tractor.patente,
        adminUid: adminBUid,
        adminNombre: adminUser.nombre,
        motivo: 'Relevo en enlace Casablanca por límite de conducción',
      );

      final relayedData = (await db.collection('viajes').doc(dispatchedTrip.id).get()).data()!;
      expect(relayedData['idChofer'], equals(choferB.uid));
      expect(
        List<String>.from(relayedData['participantesUids'] as List),
        containsAll(<String>[choferA.uid, choferB.uid]),
      );
      expect((relayedData['ultimoCambioResumen'] ?? '').toString(), isNotEmpty);

      final tractorAfterRelay = VehicleModel.fromMap(
        (await db.collection('vehiculos').doc(tractor.id).get()).data()!,
        tractor.id,
      );
      expect(tractorAfterRelay.currentOdometer, closeTo(100120.0, 0.01));

      // ───────────────────────────────────────────────────────────────────────
      // PASO E2E 4 — ESTANQUE DIGITAL TRACTO + GENSET DESDE WEB (B05B / B07B)
      // ───────────────────────────────────────────────────────────────────────
      // 4a. Carga parcial tracto (40 L a 100.040 km) + Full Tank tracto (40 L a 100.120 km)
      //     Delta = 100.120 - 99.880 = 240 km, total litros = 80 L -> 3.00 km/L
      final partialTractorRes = await adminRepo.createWebExpense(
        expense: ExpenseModel(
          id: 'exp-b-tracto-partial',
          idEmpresa: empB,
          idChofer: choferA.uid,
          idJornada: 'WEB_ADMIN',
          amount: 44000,
          type: 'Combustible',
          litros: 40,
          date: DateTime(2026, 11, 12, 9, 30),
          description: 'Carga parcial tracto',
          status: 'Pagado',
          vehicleId: tractor.id,
          tripId: dispatchedTrip.id,
          destinoCombustible: 'CAMION',
          isFullTank: false,
          odometerAtFill: 100040,
          tipoDocumento: ExpenseModel.docFacturaAfecta,
          regimenCombustible: ExpenseModel.regimenCamion,
        ),
        adminUid: adminBUid,
        adminNombre: adminUser.nombre,
        targetVehicle: tractorAfterRelay,
        tripRepository: tripRepoWeb,
      );
      expect(partialTractorRes.saved, isTrue);

      final tractorAfterPartial = VehicleModel.fromMap(
        (await db.collection('vehiculos').doc(tractor.id).get()).data()!,
        tractor.id,
      );
      expect(tractorAfterPartial.litrosParcialesAcumulados, closeTo(40.0, 0.01));

      final fullTractorRes = await adminRepo.createWebExpense(
        expense: ExpenseModel(
          id: 'exp-b-tracto-full',
          idEmpresa: empB,
          idChofer: choferB.uid,
          idJornada: 'WEB_ADMIN',
          amount: 44000,
          type: 'Combustible',
          litros: 40,
          date: DateTime(2026, 11, 12, 11, 0),
          description: 'Full Tank tracto',
          status: 'Pagado',
          vehicleId: tractor.id,
          tripId: dispatchedTrip.id,
          destinoCombustible: 'CAMION',
          isFullTank: true,
          odometerAtFill: 100120,
          tipoDocumento: ExpenseModel.docFacturaAfecta,
          regimenCombustible: ExpenseModel.regimenCamion,
        ),
        adminUid: adminBUid,
        adminNombre: adminUser.nombre,
        targetVehicle: tractorAfterPartial,
        tripRepository: tripRepoWeb,
      );
      expect(fullTractorRes.saved, isTrue);
      expect(fullTractorRes.fuelResult?.rendimientoTramo, closeTo(3.0, 0.01));
      expect(fullTractorRes.expense?.regimenCombustible, equals(ExpenseModel.regimenCamion));

      // 4b. Carga Full Tank Genset en Rampla (50 L a horómetro 520 h -> delta 20 h -> 2.50 L/h)
      final fullGensetRes = await adminRepo.createWebExpense(
        expense: ExpenseModel(
          id: 'exp-b-genset-full',
          idEmpresa: empB,
          idChofer: choferB.uid,
          idJornada: 'WEB_ADMIN',
          amount: 55000,
          type: 'Combustible',
          litros: 50,
          date: DateTime(2026, 11, 12, 11, 30),
          description: 'Full Tank Genset',
          status: 'Pagado',
          vehicleId: rampla.id,
          tripId: dispatchedTrip.id,
          destinoCombustible: 'AUXILIAR',
          isFullTank: true,
          horometroAtFill: 520.0,
          tipoDocumento: ExpenseModel.docFacturaAfecta,
          regimenCombustible: ExpenseModel.regimenAuxiliarGenset,
        ),
        adminUid: adminBUid,
        adminNombre: adminUser.nombre,
        targetVehicle: rampla,
        tripRepository: tripRepoWeb,
      );
      expect(fullGensetRes.saved, isTrue);
      expect(fullGensetRes.fuelResult?.rendimientoTramo, closeTo(2.5, 0.01));
      expect(fullGensetRes.expense?.regimenCombustible, equals(ExpenseModel.regimenAuxiliarGenset));

      // Verificar separación estricta de estanques y acumuladores reseteados a 0.0
      final tractorAfterFuel = VehicleModel.fromMap(
        (await db.collection('vehiculos').doc(tractor.id).get()).data()!,
        tractor.id,
      );
      final ramplaAfterFuel = VehicleModel.fromMap(
        (await db.collection('vehiculos').doc(rampla.id).get()).data()!,
        rampla.id,
      );
      expect(tractorAfterFuel.litrosParcialesAcumulados, equals(0.0));
      expect(tractorAfterFuel.tanqueAuxiliarCalibrado, isFalse);
      expect(ramplaAfterFuel.litrosParcialesAuxiliarAcumulados, equals(0.0));
      expect(ramplaAfterFuel.ultimoRendimientoAuxiliarLph, closeTo(2.5, 0.01));
      expect(ramplaAfterFuel.tanqueCalibrado, isFalse);

      // Registrar además un peaje exento ($18.500) para validar exclusión de IVA Crédito en F29
      final tollRes = await adminRepo.createWebExpense(
        expense: ExpenseModel(
          id: 'exp-b-peaje-1',
          idEmpresa: empB,
          idChofer: choferB.uid,
          idJornada: 'WEB_ADMIN',
          amount: 18500,
          type: 'Peaje',
          date: DateTime(2026, 11, 12, 12, 0),
          description: 'Peaje Zapata Ruta 68',
          status: 'Pagado',
          vehicleId: tractor.id,
          tripId: dispatchedTrip.id,
          isExento: true,
          tipoDocumento: ExpenseModel.docComprobantePeaje,
        ),
        adminUid: adminBUid,
        adminNombre: adminUser.nombre,
        tripRepository: tripRepoWeb,
      );
      expect(tollRes.saved, isTrue);
      expect(tollRes.expense?.isExento, isTrue);

      // ───────────────────────────────────────────────────────────────────────
      // PASO E2E 5 — FINALIZACIÓN 100% WEB + ISO 6346 + ODÓMETRO 1× (B07A/B03A)
      // ───────────────────────────────────────────────────────────────────────
      const validContainer = 'MSMU3836691';
      expect(ContainerValidator.validate(validContainer), isNull);

      final tripEnd = DateTime(2026, 11, 12, 15, 30);
      await tripRepoWeb.endTripWithGuide(
        dispatchedTrip.id,
        'GUIA-VALPO-001',
        totalKm: kmTramoA + kmTramoB,
        kmTramoB: kmTramoB,
        vehicleId: tractor.patente,
        containerNumber: validContainer,
        endDate: tripEnd,
        value: 500000.0,
        isAdminOverride: true,
        cerradoDesdeWeb: true,
        cerradoPorAdminUid: adminBUid,
      );

      final closedTripRaw = (await db.collection('viajes').doc(dispatchedTrip.id).get()).data()!;
      final closedTrip = TripModel.fromMap(closedTripRaw, dispatchedTrip.id);
      expect(closedTrip.status, equals('Finalizado'));
      expect(closedTrip.hitoActual, equals(TripMilestone.finalizado.persistedValue));
      expect(closedTrip.containerNumber, equals(validContainer));
      expect(closedTrip.value, equals(500000.0));
      expect(closedTrip.tarifaFlete, equals(500000.0));
      expect(closedTrip.odometerApplied, isTrue);
      expect(closedTripRaw['startDate'], isA<String>());
      expect(closedTrip.isRealizadoOperativo, isTrue);

      // Odómetro total aplicado = exactamente 1 × (120 + 180) = 300 km desde 100.000 -> 100.300
      final tractorAfterClose = VehicleModel.fromMap(
        (await db.collection('vehiculos').doc(tractor.id).get()).data()!,
        tractor.id,
      );
      expect(tractorAfterClose.currentOdometer, closeTo(100000.0 + kmTramoA + kmTramoB, 0.01));

      // ───────────────────────────────────────────────────────────────────────
      // PASO E2E 6 — OS TARDÍA + CONCILIACIÓN ZIYU (byOs) + LIQUIDACIÓN ATÓMICA
      // ───────────────────────────────────────────────────────────────────────
      await adminRepo.updateTripMap(dispatchedTrip.id, {
        'osNumber': 'OS-VALPO-2026-77',
      });
      final tripWithOs = TripModel.fromMap(
        (await db.collection('viajes').doc(dispatchedTrip.id).get()).data()!,
        dispatchedTrip.id,
      );
      expect(tripWithOs.osNumber, equals('OS-VALPO-2026-77'));

      final ziyuRecord = ZiyuRecord(
        rowIndex: 2,
        osNumber: 'OS-VALPO-2026-77',
        date: tripStart,
        vehiclePlate: tractor.patente,
        value: 500000.0,
        containerNumber: validContainer,
        guideNumber: 'GUIA-DIFERENTE-EXT',
        origin: 'TPS Valparaíso',
        destination: 'Bodega Santiago Poniente',
        rawData: 'OS-VALPO-2026-77 | BC-DF-12 | 500000',
      );
      final reconcileResults = ZiyuService.reconcile(
        ziyuRecords: [ziyuRecord],
        bitacoraTrips: [tripWithOs],
        vehicles: [tractorAfterClose],
      );
      final matched = reconcileResults
          .where((r) => r.status == ReconciliationStatus.matched)
          .toList();
      expect(matched.length, equals(1));
      expect(matched.first.matchKey, equals('OS: OS-VALPO-2026-77'));
      expect((matched.first.tripModel as TripModel).id, equals(dispatchedTrip.id));

      final liqYear = DateTime.now().year;
      final liqCreated = await adminRepo.createLiquidacion(
        LiquidacionModel(
          id: '',
          idEmpresa: empB,
          montoTotal: 0,
          viajesCount: 1,
          estado: LiquidacionModel.estadoPendiente,
          referencia: 'Liquidación Noviembre Valpo Cargo',
          fechaCreacion: DateTime(2026, 11, 14),
          tripIds: [dispatchedTrip.id],
        ),
        adminUid: adminBUid,
        adminNombre: adminUser.nombre,
      );
      expect(liqCreated.numeroLiquidacion, equals('LIQ-$liqYear-001'));
      expect(liqCreated.montoNeto, closeTo(500000.0, 0.01));
      expect(liqCreated.montoIva, closeTo(95000.0, 0.01));
      expect(liqCreated.montoBruto, closeTo(595000.0, 0.01));

      final tripAfterLiq = TripModel.fromMap(
        (await db.collection('viajes').doc(dispatchedTrip.id).get()).data()!,
        dispatchedTrip.id,
      );
      expect(tripAfterLiq.status, equals('Liquidada'));
      expect(tripAfterLiq.liquidacionId, equals(liqCreated.id));

      // ───────────────────────────────────────────────────────────────────────
      // PASO E2E 7 — VIÁTICOS WEB + PRE-LIQUIDACIÓN + CIERRE MENSUAL F29 (UTM)
      // ───────────────────────────────────────────────────────────────────────
      final cfgB = CompanyConfigModel.fromMap(
        (await db.collection('configuraciones_empresa').doc(empB).get()).data()!,
        empB,
      );

      // 7a. Prorrateo de comisión por relevo A (120/300 = 0.40) + B (180/300 = 0.60) <= 1.0
      final shareA = ChileanFinancialCalculator.resolveDriverTripShare(tripAfterLiq, choferA.uid);
      final shareB = ChileanFinancialCalculator.resolveDriverTripShare(tripAfterLiq, choferB.uid);
      expect(shareA, closeTo(0.40, 0.001));
      expect(shareB, closeTo(0.60, 0.001));
      expect(shareA + shareB, lessThanOrEqualTo(1.0001));

      // 7b. Viático Web creado y pagado para chofer pasivo A
      final viaticoPagado = await adminRepo.createViatico(
        idEmpresa: empB,
        idChofer: choferA.uid,
        startDate: DateTime(2026, 11, 12),
        endDate: DateTime(2026, 11, 12),
        marcarPagado: true,
        fechaPago: DateTime(2026, 11, 13),
        configOverride: cfgB,
        adminUid: adminBUid,
        adminNombre: adminUser.nombre,
      );
      expect(viaticoPagado.estado, equals('pagado'));
      final viaticoMonto = viaticoPagado.montoTotal ?? 0.0;
      expect(viaticoMonto, greaterThan(0));

      // 7c. Pre-Liquidación: viático pagado (+X / -X) -> impacto neto $0 en Sueldo Líquido
      final payslipSinViatico = ChileanFinancialCalculator.calculateDriverPayslip(
        driver: choferA,
        config: cfgB,
        monthlyTrips: [tripAfterLiq],
        viaticosYaPagados: 0,
        viaticosPendientes: 0,
        periodDate: DateTime(2026, 11, 1),
      );
      final payslipConViatico = ChileanFinancialCalculator.calculateDriverPayslip(
        driver: choferA,
        config: cfgB,
        monthlyTrips: [tripAfterLiq],
        viaticosYaPagados: viaticoMonto,
        viaticosPendientes: 0,
        periodDate: DateTime(2026, 11, 1),
      );
      expect(payslipConViatico['Viáticos pagados en el período'], closeTo(viaticoMonto, 0.01));
      expect(payslipConViatico['Viáticos ya transferidos'], closeTo(viaticoMonto, 0.01));
      expect(payslipConViatico['Saldo Viáticos Pendiente'], closeTo(0.0, 0.01));
      expect(
        payslipConViatico['Sueldo Líquido'] as double,
        closeTo(payslipSinViatico['Sueldo Líquido'] as double, 0.01),
      );

      // 7d. Aplicar gasto fijo afecto recurrente de Noviembre + Cierre Mensual F29 con arrastre UTM
      final appliedRecurring = await adminRepo.applyRecurringExpenses(
        idEmpresa: empB,
        adminUid: adminBUid,
        month: DateTime(2026, 11, 1),
        gastosRecurrentes: cfgB.gastosRecurrentes,
      );
      expect(appliedRecurring, equals(1));

      // Configurar remanente inicial en 2026-10 con UTM 68.000 -> 2026-11 con UTM 69.500
      final cfgWithRemanente = cfgB.copyWith(
        valorUTM: 69500.0,
        utmHistory: const {'2026-10': 68000.0, '2026-11': 69500.0},
        remanenteCreditoFiscalAcumulado: 340000.0, // 5.00 UTM exactas en Oct
        periodoInicioRemanente: '2026-10',
      );
      await adminRepo.updateCompanyConfig(cfgWithRemanente);

      final bootRes = await cierreSvc.ensureBootstrapped(empB);
      expect(bootRes.migratedCount, greaterThanOrEqualTo(2));

      final cierresB = await cierreSvc.getCierresMap(empB);
      final cierreOct = cierresB['2026-10']!;
      final cierreNov = cierresB['2026-11']!;

      // En Oct: sin movimientos, remanente = 340.000 / 68.000 = 5.00 UTM
      expect(cierreOct.remanenteUtm, closeTo(5.0, 0.01));
      // En Nov: remanente reajustado = 5.00 * 69.500 = 347.500 CLP
      expect(cierreNov.remanenteAnterior, closeTo(347500.0, 1.0));
      // IVA Débito: 500.000 * 19% = 95.000
      expect(cierreNov.ingresosNetos, closeTo(500000.0, 0.01));
      expect(cierreNov.ivaDebito, closeTo(95000.0, 0.01));
      // IVA Crédito: combustible (tracto + genset con separación IEPD) + gasto fijo afecto ($19.000),
      // EXCLUYENDO peaje exento ($18.500 -> 0 IVA crédito).
      final expectedFuelCredit = TmsBackbone.calculateExpenseTaxBreakdown(
            expense: ExpenseModel(
              id: 'ref-t1',
              idEmpresa: empB,
              idChofer: choferA.uid,
              idJornada: 'W',
              amount: 44000,
              type: 'Combustible',
              litros: 40,
              date: tripStart,
              description: '',
              status: 'Pagado',
              tipoDocumento: ExpenseModel.docFacturaAfecta,
              regimenCombustible: ExpenseModel.regimenCamion,
            ),
            utmValue: 69500.0,
            pctRecupIepd: 70.0,
          ).ivaCredito +
          TmsBackbone.calculateExpenseTaxBreakdown(
            expense: ExpenseModel(
              id: 'ref-t2',
              idEmpresa: empB,
              idChofer: choferB.uid,
              idJornada: 'W',
              amount: 44000,
              type: 'Combustible',
              litros: 40,
              date: tripStart,
              description: '',
              status: 'Pagado',
              tipoDocumento: ExpenseModel.docFacturaAfecta,
              regimenCombustible: ExpenseModel.regimenCamion,
            ),
            utmValue: 69500.0,
            pctRecupIepd: 70.0,
          ).ivaCredito +
          TmsBackbone.calculateExpenseTaxBreakdown(
            expense: ExpenseModel(
              id: 'ref-gen',
              idEmpresa: empB,
              idChofer: choferB.uid,
              idJornada: 'W',
              amount: 55000,
              type: 'Combustible',
              litros: 50,
              date: tripStart,
              description: '',
              status: 'Pagado',
              tipoDocumento: ExpenseModel.docFacturaAfecta,
              regimenCombustible: ExpenseModel.regimenAuxiliarGenset,
            ),
            utmValue: 69500.0,
            pctRecupIepd: 70.0,
          ).ivaCredito;
      expect(cierreNov.ivaCredito, closeTo(expectedFuelCredit + 19000.0, 5.0));
      expect(cierreNov.recuperacionIepd, greaterThan(0));
      expect(cierreNov.nuevoRemanenteFavor, greaterThan(0));
      expect(cierreNov.remanenteUtm, greaterThan(0));

      // ───────────────────────────────────────────────────────────────────────
      // PASO E2E 8 — AISLAMIENTO TOTAL EMPRESA A (0 DOCUMENTOS CRUZADOS)
      // ───────────────────────────────────────────────────────────────────────
      final empAAfter = await db.collection('empresas').doc(empA).get();
      expect(empAAfter.data()?['nombre'], equals('Transportes Empresa A SpA'));
      final empAVehs = await db.collection('vehiculos').where('idEmpresa', isEqualTo: empA).get();
      expect(empAVehs.docs.length, equals(1));
      expect((empAVehs.docs.first.data()['currentOdometer'] as num).toDouble(), equals(500000.0));
      final empATrips = await db.collection('viajes').where('idEmpresa', isEqualTo: empA).get();
      expect(empATrips.docs.length, equals(1));
      expect(empATrips.docs.first.id, equals('trip-emp-a-1'));
      final empAGastos = await db.collection('gastos').where('idEmpresa', isEqualTo: empA).get();
      expect(empAGastos.docs, isEmpty);
      final empAViaticos = await db.collection('viaticos').where('idEmpresa', isEqualTo: empA).get();
      expect(empAViaticos.docs, isEmpty);
      final empALiqs = await db.collection('liquidaciones').where('idEmpresa', isEqualTo: empA).get();
      expect(empALiqs.docs, isEmpty);
      final empACierres = await db.collection('cierres_mensuales').where('idEmpresa', isEqualTo: empA).get();
      expect(empACierres.docs, isEmpty);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 2. VERIFICACIÓN FUNCIONAL DE LOS 5 PENDIENTES DE B10B (PASO 1)
  // ═══════════════════════════════════════════════════════════════════════════
  group('B10B — Verificación de unificación config_empresas, WriteBatch CSV, Repositorios UI y DriverProfile', () {
    test('ModoGpsService escribe en configuraciones_empresa (margen keys >= 5) y lee fallback legacy config_empresas sin borrar', () async {
      final db = FakeFirebaseFirestore();
      final service = ModoGpsService(firestore: db);
      addTearDown(service.dispose);

      // 1) Empresa legacy solo con token en config_empresas/{id} -> lectura fallback funciona sin borrar
      await db.collection('config_empresas').doc('emp_legacy').set({
        'modogps_token': 'legacyToken999',
      });
      final legacyRead = await service.resolveTokenForTesting(idEmpresa: 'emp_legacy');
      expect(legacyRead, equals('legacyToken999'));
      final legacyStillThere = await db.collection('config_empresas').doc('emp_legacy').get();
      expect(legacyStillThere.exists, isTrue);

      // 2) Guardar nuevo token escribe en configuraciones_empresa/{id} y prioriza sobre legacy
      await db.collection('configuraciones_empresa').doc('emp_legacy').set(
        CompanyConfigModel.initialDefaults(
          idEmpresa: 'emp_legacy',
          emisorRazonSocial: 'Legacy SpA',
          emisorRut: '76.543.210-3',
          porcentajeRecuperacionIepd: 70.0,
        ).toMap(),
      );
      await service.saveToken('unifiedTokenABC123', idEmpresa: 'emp_legacy');

      final unifiedDoc = await db.collection('configuraciones_empresa').doc('emp_legacy').get();
      expect(unifiedDoc.data()?['modogps_token'], equals('unifiedTokenABC123'));
      expect(unifiedDoc.data()?['modogps_updated_at'], isA<String>());
      // Margen estricto >= 5 frente al límite keys().size() <= 50 de firestore.rules
      expect(50 - unifiedDoc.data()!.keys.length, greaterThanOrEqualTo(5));

      final preferredRead = await service.resolveTokenForTesting(idEmpresa: 'emp_legacy');
      expect(preferredRead, equals('unifiedTokenABC123'));
      // Legacy doc intacto (sin borrado destructivo)
      final legacyUntouched = await db.collection('config_empresas').doc('emp_legacy').get();
      expect(legacyUntouched.data()?['modogps_token'], equals('legacyToken999'));
    });

    test('AdminRepository.guardarPuntosBatch divide 500 puntos en 2 WriteBatch <= 450 ops (PRF-013)', () async {
      final db = FakeFirebaseFirestore();
      final repo = AdminRepository(db: db);
      final now = DateTime(2026, 12, 17);

      final puntos = List.generate(
        500,
        (i) => PuntoInfraestructuraModel(
          id: '',
          nombre: 'Peaje Prueba $i',
          tipo: TipoPuntoInfraestructura.peaje,
          lat: -33.0 - (i * 0.001),
          lng: -71.5,
          creadoPor: 'SuperAdmin',
          createdAt: now,
          origenDato: 'csv_masivo',
        ),
      );

      final res = await repo.guardarPuntosBatch(puntos);
      expect(res.written, equals(500));
      expect(res.batches, equals(2));

      final savedSnap = await db.collection('infraestructura_vial').get();
      expect(savedSnap.docs.length, equals(500));
    });

    test('Métodos de repositorio UI (clientes, despacho, incidencias, getTripById) validan idEmpresa y aislamiento', () async {
      final db = FakeFirebaseFirestore();
      final cierreSvc = CierreMensualService(firestore: db);
      addTearDown(cierreSvc.dispose);
      final adminRepo = AdminRepository(db: db, cierreService: cierreSvc);

      // 1) saveClientTariff + deleteClientTariff con protección cross-tenant
      const client = ClientTariffModel(
        id: 'cli-emp-1',
        idEmpresa: 'emp-1',
        razonSocial: 'Cliente Uno SpA',
      );
      await adminRepo.saveClientTariff(client);
      await expectLater(
        () => adminRepo.deleteClientTariff(idEmpresa: 'emp-2', clientId: 'cli-emp-1'),
        throwsA(isA<StateError>()),
      );
      await adminRepo.deleteClientTariff(idEmpresa: 'emp-1', clientId: 'cli-emp-1');
      expect((await db.collection('clientes').doc('cli-emp-1').get()).exists, isFalse);

      // 2) getDispatchRouteSources filtra rutas_oficiales por idEmpresa
      await db.collection('rutas_oficiales').doc('emp-1_A__B').set({
        'idEmpresa': 'emp-1',
        'originName': 'ORIGEN 1',
        'destinationName': 'DESTINO 1',
      });
      await db.collection('rutas_oficiales').doc('emp-2_X__Y').set({
        'idEmpresa': 'emp-2',
        'originName': 'ORIGEN 2',
        'destinationName': 'DESTINO 2',
      });
      final sources = await adminRepo.getDispatchRouteSources('emp-1');
      expect(sources.officialRoutes.length, equals(1));
      expect(sources.officialRoutes.first['originName'], equals('ORIGEN 1'));

      // 3) createIncidenciaWithOptionalExpense guarda atómicamente incidencia + gasto si Solucionado con costo > 0
      final incId = await adminRepo.createIncidenciaWithOptionalExpense(
        incidencia: IncidenciaModel(
          id: '',
          idEmpresa: 'emp-1',
          vehicleId: 'veh-1',
          vehiclePatente: 'BC-DF-12',
          idChofer: 'admin-1',
          choferNombre: 'Admin',
          tipo: 'Mecánica',
          descripcion: 'Cambio de embrague',
          fecha: DateTime(2026, 11, 10),
          fechaResolucion: DateTime(2026, 11, 12),
          estado: 'Solucionado',
          costoReparacion: 350000,
          tallerProveedor: 'Taller Sur',
        ),
      );
      expect((await db.collection('incidencias').doc(incId).get()).exists, isTrue);
      final gastosInc = await db.collection('gastos').where('idEmpresa', isEqualTo: 'emp-1').get();
      expect(gastosInc.docs.length, equals(1));
      expect((gastosInc.docs.first.data()['amount'] as num).toDouble(), equals(350000.0));

      // 4) TripRepository.getTripById respeta aislamiento por empresa
      await db.collection('viajes').doc('t-emp-1').set(
        TripModel(
          id: 't-emp-1',
          idEmpresa: 'emp-1',
          idChofer: 'drv-1',
          idJornada: 'j-1',
          origin: 'Valpo',
          destination: 'Stgo',
          client: 'C',
          cargoType: 'Carga',
          value: 100000,
          billingType: 'OS',
          mandante: 'C',
          comments: '',
          status: 'Cancelado',
          startDate: DateTime(2026, 11, 15),
        ).toMap(),
      );
      final repoEmp1 = TripRepository(
        firestore: db,
        currentUser: UserModel(uid: 'drv-1', email: '', nombre: 'D1', rol: 'CHOFER', idEmpresa: 'emp-1'),
      );
      final repoEmp2 = TripRepository(
        firestore: db,
        currentUser: UserModel(uid: 'drv-2', email: '', nombre: 'D2', rol: 'CHOFER', idEmpresa: 'emp-2'),
      );
      expect((await repoEmp1.getTripById('t-emp-1'))?.status, equals('Cancelado'));
      expect(await repoEmp2.getTripById('t-emp-1'), isNull);
    });

    testWidgets('DriverProfileScreen muestra "Sin historial suficiente" con 0 viajes operativos y Road Master Score con >= 1 viaje', (tester) async {
      final driver = UserModel(
        uid: 'drv-zero',
        email: 'drv@test.cl',
        nombre: 'Juan Nuevo',
        rol: 'CHOFER',
        idEmpresa: 'emp-test',
      );

      // Caso A: 0 viajes operativos en el mes -> estado neutro "Sin historial suficiente" (jamás 100/100)
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            currentUserProfileProvider.overrideWith((ref) => Stream.value(driver)),
            driverRoadMasterBundleProvider.overrideWith(
              (ref) async => const DriverRoadMasterBundle(
                trips: [],
                shifts: [],
                fuelExpenses: [],
                vehicles: [],
                incidencias: [],
              ),
            ),
          ],
          child: const MaterialApp(home: DriverProfileScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Sin historial suficiente'), findsOneWidget);
      expect(find.text('100 / 100 PTS'), findsNothing);

      // Caso B: >= 1 viaje operativo finalizado en el mes actual -> muestra puntaje Road Master normal
      final now = DateTime.now();
      final oneTrip = TripModel(
        id: 't-now-1',
        idEmpresa: 'emp-test',
        idChofer: driver.uid,
        idJornada: 'j-1',
        origin: 'Valparaíso',
        destination: 'Santiago',
        client: 'Cliente',
        cargoType: 'Contenedor',
        value: 250000,
        billingType: 'OS',
        mandante: 'Cliente',
        comments: '',
        status: 'Finalizado',
        startDate: DateTime(now.year, now.month, now.day, 8, 0),
        totalKm: 150,
      );

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            currentUserProfileProvider.overrideWith((ref) => Stream.value(driver)),
            driverRoadMasterBundleProvider.overrideWith(
              (ref) async => DriverRoadMasterBundle(
                trips: [oneTrip],
                shifts: const [],
                fuelExpenses: const [],
                vehicles: const [],
                incidencias: const [],
              ),
            ),
          ],
          child: const MaterialApp(home: DriverProfileScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Sin historial suficiente'), findsNothing);
      expect(find.text('100 / 100 PTS'), findsOneWidget);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // 3. HIGIENE ESTÁTICA GLOBAL, REGLAS, ÍNDICES Y ZONA INTANGIBLE (B00–B10B)
  // ═══════════════════════════════════════════════════════════════════════════
  group('B10B — Verificación estática de higiene, reglas estrictas e integridad del repositorio', () {
    test('0 debugPrint/print fuera de app_logger.dart y 0 FirebaseFirestore.instance en las 4 vistas limpiadas', () {
      final libDir = Directory('lib');
      final forbiddenLogRegex = RegExp(r'\b(debugPrint|print)\s*\(');
      final offendingLogs = <String>[];

      for (final entity in libDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final normalizedPath = entity.path.replaceAll('\\', '/');
        if (normalizedPath.endsWith('lib/core/utils/app_logger.dart')) continue;
        final content = entity.readAsStringSync();
        if (forbiddenLogRegex.hasMatch(content)) {
          offendingLogs.add(normalizedPath);
        }
      }
      expect(offendingLogs, isEmpty, reason: 'Logs sin AppLogger encontrados en: $offendingLogs');

      const cleanedViews = [
        'lib/features/admin/presentation/views/dispatch_central_view.dart',
        'lib/features/admin/presentation/widgets/clientes_tarifario_view.dart',
        'lib/features/admin/presentation/widgets/create_incidencia_dialog.dart',
        'lib/features/driver/presentation/screens/driver_dashboard_screen.dart',
      ];
      for (final path in cleanedViews) {
        final src = File(path).readAsStringSync();
        expect(src, isNot(contains('FirebaseFirestore.instance.collection(')), reason: path);
        expect(src, isNot(contains('FirebaseFirestore.instance')), reason: path);
      }
    });

    test('0 archivos .jks/key.properties rastreados en Git, 24 índices intactos, servicios activos presentes y analysis_options endurecido', () {
      // 0 archivos .jks o key.properties rastreados en Git (permite key.properties local gitignored en máquina de compilación)
      final gitLsResult = Process.runSync('git', ['ls-files']);
      expect(gitLsResult.exitCode, equals(0));
      final trackedFiles = (gitLsResult.stdout as String)
          .split(RegExp(r'\r?\n'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty);
      final forbiddenSecrets = <String>[];
      for (final tracked in trackedFiles) {
        final norm = tracked.replaceAll('\\', '/');
        final lower = norm.toLowerCase();
        if (lower.endsWith('.jks') || lower.endsWith('/key.properties') || lower == 'key.properties') {
          forbiddenSecrets.add(norm);
        }
      }
      expect(forbiddenSecrets, isEmpty, reason: 'Secretos de firma rastreados en Git: $forbiddenSecrets');
      final gitignore = File('.gitignore').readAsStringSync();
      expect(gitignore, contains('android/key.properties'));
      expect(gitignore, contains('*.jks'));

      // firestore.indexes.json intacto con exactamente 24 índices
      final indexesJson = jsonDecode(File('firestore.indexes.json').readAsStringSync()) as Map<String, dynamic>;
      final indexes = indexesJson['indexes'] as List;
      expect(indexes.length, equals(24));

      // Servicios activos protegidos presentes
      expect(File('lib/features/driver/domain/services/route_intelligence_service.dart').existsSync(), isTrue);
      expect(File('lib/features/admin/presentation/widgets/route_comparator_widget.dart').existsSync(), isTrue);
      expect(File('lib/core/services/silent_navigator_service.dart').existsSync(), isTrue);

      // analysis_options.yaml con reglas activas
      final analysisOptions = File('analysis_options.yaml').readAsStringSync();
      expect(analysisOptions, contains('cancel_subscriptions: true'));
      expect(analysisOptions, contains('close_sinks: true'));
      expect(analysisOptions, contains('use_build_context_synchronously: true'));
      expect(analysisOptions, contains('avoid_print: true'));
      expect(analysisOptions, contains('unawaited_futures: true'));

      // firestore.rules soporta modogps_token en configuraciones_empresa y conserva lectura legacy en config_empresas
      final rules = File('firestore.rules').readAsStringSync();
      final cfgStart = rules.indexOf('match /configuraciones_empresa/{empresaId}');
      final cfgEnd = rules.indexOf('match /config_empresas/{empresaId}', cfgStart);
      final cfgBlock = rules.substring(cfgStart, cfgEnd);
      expect(cfgBlock, contains("'modogps_token'"));
      expect(cfgBlock, contains("'modogps_updated_at'"));
      expect(cfgBlock, contains('request.resource.data.keys().size() <= 50'));
    });
  });
}
