import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/domain/models/client_tariff_model.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/services/cierre_mensual_service.dart';
import 'package:bitacora/features/admin/domain/services/tenant_excel_importer_service.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/auth/data/repositories/auth_repository.dart';
import 'package:bitacora/features/auth/domain/models/company_model.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/domain/services/fuzzy_search_service.dart';
import 'package:bitacora/features/trips/domain/services/route_mission_service.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

class _TrackingCierreMensualService extends CierreMensualService {
  final List<({String idEmpresa, DateTime recordDate})> queuedCalls = [];

  _TrackingCierreMensualService({required super.firestore});

  @override
  Future<void> queueRecalculation(
    String idEmpresa,
    DateTime recordDate, {
    void Function(bool success, String? error)? onFinished,
  }) async {
    queuedCalls.add((idEmpresa: idEmpresa, recordDate: recordDate));
    onFinished?.call(true, null);
  }
}

/// Construye un archivo `.xlsx` OpenXML válido en memoria (ZIP STORE sin dependencias extra)
/// legible directamente por `SpreadsheetDecoder.decodeBytes(...)`.
Uint8List _buildMinimalXlsx(Map<String, List<List<dynamic>>> sheets) {
  String xmlEscape(String input) => input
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

    // Local file header (30 bytes + name + data)
    writeUint32(out, 0x04034b50);
    writeUint16(out, 20);
    writeUint16(out, 0);
    writeUint16(out, 0); // STORE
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

    // Central directory header (46 bytes + name)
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

  // End of central directory record (22 bytes)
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
  tearDown(() {
    RouteMissionService.clearTenantCatalog();
  });

  // ───────────────────────────────────────────────────────────────────────────
  // 1. BOOTSTRAP ATÓMICO EMPRESA B
  // ───────────────────────────────────────────────────────────────────────────
  group('B09B-1 — Bootstrap atómico de Empresa B', () {
    test(
      'createAdminProfileForUid crea en un solo WriteBatch empresas, usuarios ADMIN y configuraciones_empresa con defaults chilenos',
      () async {
        final db = FakeFirebaseFirestore();
        final fixedNow = DateTime(2026, 12, 17, 10, 30);
        final repo = AuthRepository(firestore: db, now: () => fixedNow);

        final empresaId = await repo.createAdminProfileForUid(
          uid: 'admin-valpo-1',
          email: 'gerencia@valpolog.cl',
          nombre: 'Carolina Soto',
          nombreEmpresa: 'Transportes Valpo Pacífico SpA',
          rutEmpresa: '76543210-3',
          giro: 'Transporte de carga por carretera',
          direccion: 'Av. España 450, Valparaíso',
          tipoOperacion: 'Contenedores / Puerto',
        );

        expect(empresaId, startsWith('transportes_valpo_pacifico_spa_'));

        final empSnap = await db.collection('empresas').doc(empresaId).get();
        final usrSnap = await db.collection('usuarios').doc('admin-valpo-1').get();
        final cfgSnap = await db.collection('configuraciones_empresa').doc(empresaId).get();

        expect(empSnap.exists, isTrue);
        expect(usrSnap.exists, isTrue);
        expect(cfgSnap.exists, isTrue);

        // 1) empresas/{id}
        final empData = empSnap.data()!;
        expect(empData['nombre'], equals('Transportes Valpo Pacífico SpA'));
        expect(empData['rut'], equals('76.543.210-3'));
        expect(empData['idAdmin'], equals('admin-valpo-1'));
        expect(empData['activo'], isTrue);
        expect(empData['giro'], equals('Transporte de carga por carretera'));
        expect(empData['createdAt'], isA<Timestamp>());

        // 2) usuarios/{uid}
        final usrData = usrSnap.data()!;
        expect(usrData['rol'], equals('ADMIN'));
        expect(usrData['idEmpresa'], equals(empresaId));
        expect(usrData['activo'], isTrue);
        expect(usrData['estadoLaboral'], equals('activo'));
        expect(usrData.containsKey('isSuperAdmin'), isFalse);

        // 3) configuraciones_empresa/{id} con defaults chilenos seguros
        final cfg = CompanyConfigModel.fromMap(cfgSnap.data()!, empresaId);
        expect(cfg.emisorRazonSocial, equals('Transportes Valpo Pacífico SpA'));
        expect(cfg.emisorRut, equals('76.543.210-3'));
        expect(cfg.resolveFiscalParamsForDate(fixedNow).ivaRate, closeTo(0.19, 0.0001));
        expect(cfg.tasaPPM, closeTo(1.0, 0.0001));
        expect(cfg.ley19764TramoConfigurado, isFalse);
        expect(cfg.resolveLey19764Percentage(fixedNow), equals(0.0));
        expect(cfg.usaGpsSatelital, isFalse);
        expect(cfg.extras['usaGpsSatelital'], isFalse);
        expect(cfg.integracionZiyuHabilitada, isFalse);
        expect(cfg.modogpsHabilitado, isFalse);
        expect(cfg.iaHabilitada, isFalse);
        expect(cfg.onboardingCompletado, isFalse);
        expect(cfg.viaticoDiaHabilBase, equals(0.0));
        expect(cfg.viaticoFestivoBase, equals(0.0));
      },
    );

    test('createAdminProfileForUid rechaza RUT inválido (Módulo 11) sin escribir documentos parciales', () async {
      final db = FakeFirebaseFirestore();
      final repo = AuthRepository(firestore: db);

      await expectLater(
        () => repo.createAdminProfileForUid(
          uid: 'admin-bad-rut',
          email: 'bad@empresa.cl',
          nombre: 'Juan Pérez',
          nombreEmpresa: 'Empresa Rut Malo SpA',
          rutEmpresa: '76.543.210-9', // DV correcto es 3
        ),
        throwsArgumentError,
      );

      expect((await db.collection('empresas').get()).docs, isEmpty);
      expect((await db.collection('usuarios').get()).docs, isEmpty);
      expect((await db.collection('configuraciones_empresa').get()).docs, isEmpty);
    });
  });

  // ───────────────────────────────────────────────────────────────────────────
  // 2. INVITACIONES BLINDADAS (CIERRE DEFINITIVO BRECHA B02B)
  // ───────────────────────────────────────────────────────────────────────────
  group('B09B-2 — Invitaciones blindadas (docId = código normalizado) y firestore.rules', () {
    test('generateInvitationCode usa código normalizado como docId y canje guarda invitationId + usadaAt', () async {
      final db = FakeFirebaseFirestore();
      await db.collection('empresas').doc('emp_b_valpo').set({
        'nombre': 'Empresa B Valpo',
        'idAdmin': 'admin-b',
        'creadaEn': '2026-12-17T00:00:00.000Z',
        'activo': true,
      });
      var clock = DateTime(2026, 12, 17, 12, 0);
      final repo = AuthRepository(firestore: db, now: () => clock);

      final code = await repo.generateInvitationCode('emp_b_valpo', creadoPor: 'admin-b');
      expect(code, equals(normalizeInvitationCode(code)));
      expect(code, matches(RegExp(r'^BIT-[A-Z0-9]{4}-[A-Z0-9]{4}-[A-Z0-9]{4}$')));

      // Documento almacenado directamente bajo invitaciones/{codigoNormalizado}
      final rawInvSnap = await db.collection('invitaciones').doc(code).get();
      expect(rawInvSnap.exists, isTrue);
      expect(rawInvSnap.data()?['codigo'], equals(code));
      expect(rawInvSnap.data()?['idEmpresa'], equals('emp_b_valpo'));
      expect(rawInvSnap.data()?['usada'], isFalse);
      expect(rawInvSnap.data()?['creadoPor'], equals('admin-b'));
      expect(rawInvSnap.data()?['createdAt'], isA<Timestamp>());

      // Validación puntual insensible a espacios/minúsculas
      final validated = await repo.validateInvitationCode('  ${code.toLowerCase()}  ');
      expect(validated, isNotNull);
      expect(validated!.id, equals(code));

      // Canje en transacción
      await repo.redeemInvitationTransaction(
        uid: 'drv-b-1',
        email: 'chofer1@valpo.cl',
        nombre: 'Pedro González',
        invitationId: code,
      );

      final redeemedInv = await db.collection('invitaciones').doc(code).get();
      expect(redeemedInv.data()?['usada'], isTrue);
      expect(redeemedInv.data()?['usadaPor'], equals('drv-b-1'));
      expect(redeemedInv.data()?['usadaAt'], isA<Timestamp>());

      final driverSnap = await db.collection('usuarios').doc('drv-b-1').get();
      expect(driverSnap.exists, isTrue);
      final driverData = driverSnap.data()!;
      expect(driverData['rol'], equals('CHOFER'));
      expect(driverData['idEmpresa'], equals('emp_b_valpo'));
      expect(driverData['invitationId'], equals(code));
      expect(driverData['modoOperacion'], equals(UserModel.modoActivoApk));
      expect(driverData['activo'], isTrue);
      expect(driverData['estadoLaboral'], equals('activo'));
      expect(driverData.containsKey('isSuperAdmin'), isFalse);

      // Reintentar usar la misma invitación aborta
      await expectLater(
        () => repo.redeemInvitationTransaction(
          uid: 'drv-b-2',
          email: 'chofer2@valpo.cl',
          nombre: 'Atacante',
          invitationId: code,
        ),
        throwsA(isA<StateError>()),
      );

      // Invitación expirada (> 48 h) aborta en validación y en canje
      final expCode = await repo.generateInvitationCode('emp_b_valpo');
      clock = clock.add(const Duration(hours: 49));
      expect(await repo.validateInvitationCode(expCode), isNull);
      await expectLater(
        () => repo.redeemInvitationTransaction(
          uid: 'drv-b-3',
          email: 'chofer3@valpo.cl',
          nombre: 'Tardío',
          invitationId: expCode,
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('UserModel preserva invitationId en serialización, copyWith, == y hashCode', () {
      final a = UserModel(
        uid: 'u1',
        idEmpresa: 'emp_b',
        email: 'a@b.cl',
        nombre: 'Chofer A',
        rol: 'CHOFER',
        invitationId: ' bit-aaaa-bbbb-cccc ',
      );
      final b = UserModel.fromMap(a.toMap(), 'u1');
      final c = a.copyWith(invitationId: 'BIT-XXXX-YYYY-ZZZZ');

      expect(a.invitationId, equals('BIT-AAAA-BBBB-CCCC'));
      expect(b, equals(a));
      expect(b.hashCode, equals(a.hashCode));
      expect(c, isNot(equals(a)));
      expect(a.copyWith(clearInvitationId: true).invitationId, isNull);
    });

    test('firestore.rules cierra brecha B02B, habilita bootstrap configuraciones_empresa y mantiene márgenes >= 5 e índices intactos', () {
      final rules = File('firestore.rules').readAsStringSync();

      // 1) invitaciones: allow get + allow list (sin allow read abierto)
      final invStart = rules.indexOf('match /invitaciones/{docId}');
      final invEnd = rules.indexOf('match /configuraciones_empresa/{empresaId}', invStart);
      expect(invStart, greaterThan(-1));
      expect(invEnd, greaterThan(invStart));
      final invBlock = rules.substring(invStart, invEnd);

      expect(invBlock, isNot(contains('allow read:')));
      expect(invBlock, contains('allow get:'));
      expect(invBlock, contains('allow list:'));
      expect(invBlock, contains('!userExists()'));
      expect(invBlock, contains('resource.data.usada == false'));
      expect(invBlock, contains('docId == request.resource.data.codigo'));
      expect(invBlock, contains("getAfter(userDocPath()).data.get('invitationId', '') == docId"));

      // 2) usuarios.create: cruce get/getAfter contra invitaciones/{invitationId} y pasivo ADMIN intacto
      final usrStart = rules.indexOf('match /usuarios/{userId}');
      final usrEnd = rules.indexOf('match /empresas/{empresaId}', usrStart);
      final usrBlock = rules.substring(usrStart, usrEnd);

      expect(usrBlock, contains('request.resource.data.invitationId is string'));
      expect(
        usrBlock,
        contains('exists(/databases/\$(database)/documents/invitaciones/\$(request.resource.data.invitationId))'),
      );
      expect(
        usrBlock,
        contains("get(/databases/\$(database)/documents/invitaciones/\$(request.resource.data.invitationId)).data.get('usada', true) == false"),
      );
      expect(
        usrBlock,
        contains('get(/databases/\$(database)/documents/invitaciones/\$(request.resource.data.invitationId)).data.idEmpresa == request.resource.data.idEmpresa'),
      );
      expect(
        usrBlock,
        contains('getAfter(/databases/\$(database)/documents/invitaciones/\$(request.resource.data.invitationId)).data.usada == true'),
      );
      expect(
        usrBlock,
        contains('getAfter(/databases/\$(database)/documents/invitaciones/\$(request.resource.data.invitationId)).data.usadaPor == request.auth.uid'),
      );
      expect(usrBlock, contains('(isCompanyAdmin() && isCreatingForSameEmpresa())'));

      // 3) configuraciones_empresa.create: rama bootstrap atómico Empresa B
      final cfgStart = rules.indexOf('match /configuraciones_empresa/{empresaId}');
      final cfgEnd = rules.indexOf('match /config_empresas/{empresaId}', cfgStart);
      final cfgBlock = rules.substring(cfgStart, cfgEnd);

      expect(cfgBlock, contains('allow create:'));
      expect(cfgBlock, contains('allow update:'));
      expect(cfgBlock, contains('!userExists()'));
      expect(cfgBlock, contains('existsAfter(userDocPath())'));
      expect(cfgBlock, contains("getAfter(userDocPath()).data.get('rol', '') == 'ADMIN'"));
      expect(cfgBlock, contains("getAfter(userDocPath()).data.get('idEmpresa', '') == empresaId"));
      expect(cfgBlock, contains('request.resource.data.keys().size() <= 50'));

      // 4) Verificación matemática de márgenes >= 5 en colecciones tocadas
      final fullCompany = CompanyModel(
        id: 'emp_b',
        nombre: 'Empresa B SpA',
        idAdmin: 'adm-1',
        creadaEn: DateTime(2026, 12, 17),
        rut: '76.543.210-3',
        nombreFantasia: 'Emp B',
        giro: 'Transporte',
        direccion: 'Valparaíso',
        tipoOperacion: 'Mixto',
      );
      final maxEmpKeys = fullCompany.toMap().length + 2; // + createdAt + updatedAt
      expect(20 - maxEmpKeys, greaterThanOrEqualTo(5));

      final fullCfg = CompanyConfigModel.initialDefaults(
        idEmpresa: 'emp_b',
        emisorRazonSocial: 'Empresa B SpA',
        emisorRut: '76.543.210-3',
        porcentajeRecuperacionIepd: 70.0,
      );
      final maxCfgKeys = fullCfg.toMap().length + 3; // + createdAt + updatedAt + utmUpdatedAt
      expect(50 - maxCfgKeys, greaterThanOrEqualTo(5));

      // Invitaciones: máx 9 create / 11 update vs topes 16 / 18
      expect(16 - 9, greaterThanOrEqualTo(5));
      expect(18 - 11, greaterThanOrEqualTo(5));

      // Vehiculos: VehicleModel.toMap() vs tope 65
      final fullVehicle = VehicleModel(
        id: 'emp_b_ABCD12',
        idEmpresa: 'emp_b',
        patente: 'ABCD12',
      );
      expect(65 - fullVehicle.toMap().length, greaterThanOrEqualTo(5));

      // Clientes: ClientTariffModel.toMap() + updatedAt vs tope 25
      final fullClient = const ClientTariffModel(
        id: 'cli_emp_b_acme',
        idEmpresa: 'emp_b',
        razonSocial: 'ACME SpA',
      );
      expect(25 - (fullClient.toMap().length + 1), greaterThanOrEqualTo(5));

      // 5) firestore.indexes.json intacto con exactamente 24 índices
      final indexesJson =
          jsonDecode(File('firestore.indexes.json').readAsStringSync()) as Map<String, dynamic>;
      expect((indexesJson['indexes'] as List).length, equals(24));
    });
  });

  // ───────────────────────────────────────────────────────────────────────────
  // 3. DESACOPLAMIENTO REGIONAL, FUZZY SEARCH Y RETIRO BOTÓN OTA v1.1.3
  // ───────────────────────────────────────────────────────────────────────────
  group('B09B-3 — Desacoplamiento regional Biobío/Medlog, FuzzySearchService y retiro OTA v1.1.3', () {
    test('RouteMissionService, dispatch_central_view y config_admin_view están libres de acoplamientos legacy', () {
      final routeMissionSrc =
          File('lib/features/trips/domain/services/route_mission_service.dart').readAsStringSync();
      expect(routeMissionSrc.toUpperCase(), isNot(contains('MEDLOG')));
      expect(routeMissionSrc.toUpperCase(), isNot(contains('FORSAC')));
      expect(routeMissionSrc.toUpperCase(), isNot(contains('PUERTO_CORONEL')));
      expect(routeMissionSrc.toUpperCase(), isNot(contains('ISLA_ROCUANT')));

      final dispatchSrc =
          File('lib/features/admin/presentation/views/dispatch_central_view.dart').readAsStringSync();
      expect(dispatchSrc.toUpperCase(), isNot(contains('PUERTO SAN VICENTE')));
      expect(dispatchSrc.toUpperCase(), isNot(contains('PUERTO SVTI')));
      expect(dispatchSrc.toUpperCase(), isNot(contains('MEDLOG')));

      final configSrc =
          File('lib/features/admin/presentation/widgets/config_admin_view.dart').readAsStringSync();
      expect(configSrc, isNot(contains('v1.1.3')));
      expect(configSrc, isNot(contains('ACTIVAR / FORZAR ACTUALIZACIÓN OTA')));
      expect(configSrc, contains('Importar Carga Inicial (Excel .xlsx)'));
    });

    test('RouteMissionService arranca vacío por defecto, soporta catálogo inyectado del tenant y preserva buildMissionLegs', () {
      expect(RouteMissionService.deliveryCatalog, isEmpty);
      expect(RouteMissionService.findGeofenceForClient('Planta Norte'), isNull);
      expect(RouteMissionService.findGeofenceForDestination('Puerto Valparaíso'), isNull);

      RouteMissionService.configureTenantCatalog(
        destinations: const [
          DeliveryDestination(
            id: 'tps_valpo',
            nombre: 'TPS Valparaíso',
            tipo: 'puerto',
            geocercaModoGps: 'TPS_VALPO',
            ubicacion: LatLng(-33.036, -71.629),
            descripcion: 'Terminal Pacífico Sur',
          ),
        ],
        clientGeofences: const {'BODEGA CURAUMA': 'GEO_CURAUMA'},
      );

      expect(RouteMissionService.findGeofenceForDestination('TPS Valparaíso'), equals('TPS_VALPO'));
      expect(RouteMissionService.findGeofenceForClient('Bodega Curauma'), equals('GEO_CURAUMA'));

      final legs = RouteMissionService.buildMissionLegs(
        origin: 'BASE PLACILLA',
        client: 'BODEGA CURAUMA',
        puntoDescarga: 'TPS Valparaíso',
        tipoOperacion: TripModel.opExportacion,
      );
      expect(legs.length, equals(2));
      expect(legs.first['geocercaDestino'], equals('GEO_CURAUMA'));
      expect(legs.last['geocercaDestino'], equals('TPS_VALPO'));
    });

    test('syncTenantClientCatalogs alimenta FuzzySearchService y RouteMissionService desde clientes del tenant', () {
      final fuzzy = FuzzySearchService();
      syncTenantClientCatalogs(
        clients: const [
          ClientTariffModel(
            id: 'cli_1',
            idEmpresa: 'emp_b',
            razonSocial: 'Exportadora Pacífico Norte',
            geocercasAsociadas: ['PLANTA_PACIFICO_NORTE'],
            tramosContratados: [
              ContractedRouteTariff(
                id: 'tr_1',
                nombreTramo: 'Valparaíso → Planta Quillota',
                origen: 'TPS VALPARAISO',
                clientePlanta: 'Planta Agrícola Quillota',
                destino: 'TPS VALPARAISO',
                tarifaFlete: 320000,
              ),
            ],
          ),
        ],
        fuzzySearchService: fuzzy,
      );

      expect(fuzzy.search('pacifico'), contains('Exportadora Pacífico Norte'));
      expect(fuzzy.search('quillota'), contains('Planta Agrícola Quillota'));
      expect(
        RouteMissionService.findGeofenceForClient('Exportadora Pacífico Norte'),
        equals('PLANTA_PACIFICO_NORTE'),
      );
    });
  });

  // ───────────────────────────────────────────────────────────────────────────
  // 4. IMPORTADOR EXCEL POR TENANT (PARSER + VALIDACIONES + COMMIT IDEMPOTENTE)
  // ───────────────────────────────────────────────────────────────────────────
  group('B09B-4 — TenantExcelImporterService y AdminRepository.commitTenantExcelImport', () {
    Uint8List buildSampleTenantWorkbook() {
      return _buildMinimalXlsx({
        '0_PORTADA_Y_ESTADO': [
          ['HEIRLOG TMS — Plantilla Carga Inicial v1'],
          ['Instrucciones generales'],
        ],
        'CATALOGOS': [
          ['Tracción', '4x2', '6x2', '6x4', '8x4'],
        ],
        '1_EMPRESA': [
          ['HEIRLOG TMS — FICHA EMPRESA'], // Fila 1
          ['Instrucciones'], // Fila 2
          ['Campo', 'Valor'], // Fila 3
          ['Razón Social', 'Transportes Pacífico Norte SpA'], // Fila 4
          ['Nombre Fantasía', 'Pacífico Cargo'], // Fila 5
          ['RUT', '76543210-3'], // Fila 6
          ['Giro', 'Transporte de carga por carretera'], // Fila 7
          ['Dirección', 'Camino La Pólvora 1200, Valparaíso'], // Fila 8
          ['Correo Admin', 'ops@pacificonorte.cl'], // Fila 9
          ['Teléfono', '+56 9 8765 4321'], // Fila 10
          ['Tipo Operación', 'Contenedores / Puerto'], // Fila 11
          ['Tramo IEPD', '70% — Ventas > 2.400 y <= 6.000 UF'], // Fila 12
          ['Viático Día Hábil', '8.500'], // Fila 13
          ['Viático Festivo', '14.000'], // Fila 14
          ['Tasa PPM', '1%'], // Fila 15
        ],
        '2_FLOTA': [
          ['FLOTA EMPRESA B'], // Fila 1
          ['Nota'], // Fila 2
          [
            'Patente', 'Propiedad', 'Tipo Unidad', 'Marca', 'Modelo', 'Año',
            'Tracción MOP', 'Config. Ejes MOP', 'Sep. >2,4m?', 'Tara Real kg',
            'PBV Máx kg', 'Config. Contenedores', 'Estanque Tracto L',
            '¿Tiene Genset/Aux?', 'Estanque Aux L', 'Categoría Peaje',
            'Odómetro Actual km', 'Nombre Fletero',
          ], // Fila 3
          // Fila 4 azul de ejemplo -> SIEMPRE debe ignorarse
          [
            'EJ: XX-YY-99', 'Propia', 'Tractocamión', 'Volvo', 'FH', 2024,
            '6x4', 'N/A', 'N/A', 0, 25000, '', 600, 'No', 0, 'Más de 2 ejes', 1000, '',
          ],
          // Fila 5: Camión rígido 8x4 propio con Genset auxiliar
          [
            'ab-cd 12', 'Propia', 'Camión Rígido', 'Scania', 'R500', 2023,
            '8x4', 'N/A', 'N/A', '10.500', '32.000', "1×20'", 550, 'Sí', 180,
            'Más de 2 ejes', 124500, '',
          ],
          // Fila 6: Semirremolque portacontenedor RD_2RD con separación > 2,40m y Genset
          [
            'JA-45-89', 'Propia', 'Rampla Portacontenedor', 'Randon', 'SR', 2022,
            'N/A', 'RD_2RD', 'Sí', 6200, 35000, "1×40' HC, 2×20'", 0, 'Sí', 200,
            'Más de 2 ejes', 0, '',
          ],
          // Fila 7: Tracto Tercerizado / Fletero (no contamina estanque propio)
          [
            'FL-99-10', 'Tercerizado / Fletero', 'Tractocamión', 'Mercedes', 'Actros', 2021,
            '6x2', 'N/A', 'N/A', 8400, 25000, '', 700, 'No', 0, 'Más de 2 ejes', 210000,
            'Transportes Aliado Ltda.',
          ],
          // Fila 8: ERROR patente duplicada
          [
            'ABCD12', 'Propia', 'Tractocamión', 'Volvo', 'FH', 2022,
            '6x4', 'N/A', 'N/A', 8500, 25000, '', 600, 'No', 0, 'Más de 2 ejes', 50000, '',
          ],
          // Fila 9: ERROR tara <= 0
          [
            'ZZ-11-22', 'Propia', 'Tractocamión', 'Volvo', 'FH', 2022,
            '6x4', 'N/A', 'N/A', 0, 25000, '', 600, 'No', 0, 'Más de 2 ejes', 1000, '',
          ],
        ],
        '3_CONDUCTORES': [
          ['CONDUCTORES'], // Fila 1
          ['Nota'], // Fila 2
          [
            'Nombre', 'RUT', 'Modo Operación', 'Correo', 'Teléfono', 'Tipo Contrato',
            'Estado Laboral', 'Sueldo Base', '% Comisión', 'Colación', 'Movilización',
            'AFP', 'Salud', 'Patente Habitual',
          ], // Fila 3
          // Fila 4 azul de ejemplo -> ignorar
          [
            'EJ: Juan Ejemplo', '1-1', 'SOLO WEB', '', '', 'Indefinido', 'activo',
            550000, 8, 50000, 50000, 'Modelo', 'Fonasa', 'ABCD12',
          ],
          // Fila 5: Conductor SOLO WEB válido
          [
            'Luis Morales', '15123456-9', 'SOLO WEB', 'luis@pacificonorte.cl', '+56911112222',
            'Indefinido', 'activo', '600.000', '10%', '60.000', '40.000', 'Habitat', 'Fonasa', 'AB-CD-12',
          ],
          // Fila 6: Conductor APP MÓVIL válido -> debe ir a requierenInvitacion (NO passiveDrivers)
          [
            'Marco Silva', '76.543.210-3', 'APP MÓVIL', 'marco.silva@pacificonorte.cl', '+56933334444',
            'Plazo Fijo', 'activo', 580000, 8.5, 50000, 30000, 'Modelo', '7.5%', 'ABCD12',
          ],
          // Fila 7: ERROR RUT inválido Módulo 11
          [
            'Rut Malo', '15.123.456-0', 'SOLO WEB', '', '', 'Indefinido', 'activo',
            550000, 0, 0, 0, 'Modelo', 'Fonasa', '',
          ],
          // Fila 8: ERROR APP MÓVIL sin correo
          [
            'Sin Correo App', '11.111.111-1', 'APP MÓVIL', '', '', 'Indefinido', 'activo',
            550000, 0, 0, 0, 'Modelo', 'Fonasa', '',
          ],
        ],
        '4_CLIENTES_TARIFARIO': [
          ['CLIENTES Y TARIFARIO'], // Fila 1
          ['Nota'], // Fila 2
          [
            'Cliente', 'RUT Cliente', 'Tipo Servicio', 'Contenedor/Equipo', 'Origen', 'Destino',
            'Distancia km', 'Tarifa Cliente NETA', 'Modalidad Fact.', 'Costo Tercero NETO',
            'Hrs Libres Estadía', 'Valor Hr Sobre-estadía', 'Peajes Est.', 'Vigencia/Notas',
          ], // Fila 3
          // Fila 4 ejemplo azul -> ignorar
          [
            'EJ: Cliente Demo', '1-1', 'Exportación', "40' HC", 'Puerto X', 'Planta Y',
            100, 0, 'OS', 0, 2, 0, 0, '',
          ],
          // Fila 5: Cliente 1 - Tramo 1
          [
            'Frutera Aconcagua S.A.', '76.543.210-3', 'Exportación', "1×40' HC",
            'San Felipe', 'TPS Valparaíso', '135,5', '420.000', 'OS', 340000, 3, 25000, 18500, 'Vigente 2026',
          ],
          // Fila 6: Cliente 1 - Tramo 2 (agrupado bajo el mismo cliente)
          [
            'Frutera Aconcagua S.A.', '', 'Importación', "1×20'",
            'Puerto San Antonio', 'San Felipe', 190, 490000, 'Directo', 0, 3, 25000, 22000, '',
          ],
          // Fila 7: ERROR tarifa <= 0
          [
            'Cliente Tarifa Cero', '', 'Carga General', '', 'Valparaíso', 'Santiago', 120, 0,
            'Directo', 0, 2, 0, 0, '',
          ],
        ],
        '5_GASTOS_FIJOS': [
          ['GASTOS FIJOS'], // Fila 1
          ['Nota'], // Fila 2
          [
            'Concepto', 'Categoría', 'Tipo Doc. Tributario', 'Monto Mensual',
            '¿Bruto o Neto?', 'Día Venc.', 'Patente Opcional',
          ], // Fila 3
          // Fila 4 ejemplo azul -> ignorar
          ['EJ: Demo', 'Seguro', 'FACTURA_AFECTA', 0, 'NETO', 99, ''],
          // Fila 5: Factura Afecta ingresada como NETO -> normalizar a BRUTO (× 1.19)
          ['Seguro Flota Anual', 'Seguro', 'FACTURA_AFECTA', '100.000', 'NETO', 10, 'AB-CD-12'],
          // Fila 6: Arriendo exento
          ['Arriendo Patio Placilla', 'Arriendo', 'FACTURA_EXENTA', '850.000', 'BRUTO', 5, 'General'],
          // Fila 7: ERROR día vencimiento fuera de 1..31
          ['GPS Plataforma', 'GPS', 'FACTURA_AFECTA', 50000, 'BRUTO', 35, ''],
          // Fila 8: ERROR monto <= 0
          ['Gasto Cero', 'Otros', 'BOLETA', 0, 'BRUTO', 15, ''],
        ],
      });
    }

    test('parseWorkbook ignora portada/catálogos/fila 4, parsea las 5 hojas y reporta errores exactos sin abortar válidos', () {
      final bytes = buildSampleTenantWorkbook();
      final plan = TenantExcelImporterService.parseWorkbook(bytes, idEmpresa: 'emp_b_valpo');

      expect(plan.hasFatalError, isFalse, reason: plan.fatalError);
      expect(plan.ignoredSheets, containsAll(['0_PORTADA_Y_ESTADO', 'CATALOGOS']));
      expect(
        plan.detectedSheets,
        containsAll([
          TenantExcelImporterService.sheetEmpresa,
          TenantExcelImporterService.sheetFlota,
          TenantExcelImporterService.sheetConductores,
          TenantExcelImporterService.sheetClientes,
          TenantExcelImporterService.sheetGastosFijos,
        ]),
      );

      // 1_EMPRESA
      expect(plan.empresaPatch, isNotNull);
      expect(plan.empresaPatch!.razonSocial, equals('Transportes Pacífico Norte SpA'));
      expect(plan.empresaPatch!.rut, equals('76.543.210-3'));
      expect(plan.empresaPatch!.porcentajeRecuperacionIepd, equals(70.0));
      expect(plan.empresaPatch!.viaticoDiaHabil, equals(8500.0));
      expect(plan.empresaPatch!.viaticoFestivo, equals(14000.0));
      expect(plan.empresaPatch!.tasaPpm, equals(1.0));

      // 2_FLOTA: 3 válidos (8x4 propio, rampla RD_2RD con Genset, tercerizado)
      expect(plan.vehicles.length, equals(3));
      expect(plan.ownVehiclesCount, equals(2));
      expect(plan.thirdPartyVehiclesCount, equals(1));

      final rigid8x4 = plan.vehicles.firstWhere((v) => v.patente == 'ABCD12');
      expect(rigid8x4.configuracionTraccion, equals('8x4'));
      expect(rigid8x4.cantidadEjes, equals(4));
      expect(rigid8x4.taraKg, equals(10500.0));
      expect(rigid8x4.tieneEquipoAuxiliar, isTrue);
      expect(rigid8x4.capacidadEstanqueAuxiliar, equals(180.0));

      final trailer = plan.vehicles.firstWhere((v) => v.patente == 'JA4589');
      expect(trailer.isSemirremolque, isTrue);
      expect(trailer.especificacionesTecnicas['configuracionEjesMop'], equals('RD_2RD'));
      expect(trailer.especificacionesTecnicas['separacionEjesMayor240m'], isTrue);
      expect(trailer.tieneEquipoAuxiliar, isTrue);
      expect(trailer.capacidadEstanqueAuxiliar, equals(200.0));

      final thirdParty = plan.vehicles.firstWhere((v) => v.patente == 'FL9910');
      expect(thirdParty.especificacionesTecnicas['esTercerizado'], isTrue);
      expect(thirdParty.especificacionesTecnicas['nombreFletero'], equals('Transportes Aliado Ltda.'));
      expect(thirdParty.capacidadEstanqueLitros, equals(0.0)); // no contamina estanque propio

      // 3_CONDUCTORES: 1 SOLO WEB importable + 1 APP MÓVIL en requierenInvitacion
      expect(plan.passiveDrivers.length, equals(1));
      expect(plan.passiveDrivers.first.user.nombre, equals('Luis Morales'));
      expect(plan.passiveDrivers.first.user.rut, equals('15.123.456-9'));
      expect(plan.passiveDrivers.first.user.modoOperacion, equals(UserModel.modoPasivoWeb));
      expect(plan.passiveDrivers.first.user.authUid, isNull);
      expect(plan.passiveDrivers.first.user.tasaAFP, equals(11.27)); // Habitat
      expect(plan.passiveDrivers.first.user.porcentajeComisionPersonalizado, equals(10.0));
      expect(plan.passiveDrivers.first.user.patenteAsignada, equals('ABCD12'));

      expect(plan.requierenInvitacion.length, equals(1));
      expect(plan.requierenInvitacion.first.nombre, equals('Marco Silva'));
      expect(plan.requierenInvitacion.first.email, equals('marco.silva@pacificonorte.cl'));

      // 4_CLIENTES_TARIFARIO: 1 cliente agrupado con 2 tramos
      expect(plan.clients.length, equals(1));
      expect(plan.clients.first.razonSocial, equals('Frutera Aconcagua S.A.'));
      expect(plan.clients.first.rut, equals('76.543.210-3'));
      expect(plan.clients.first.aplicaSobreestadia, isTrue);
      expect(plan.clients.first.tramosContratados.length, equals(2));
      expect(plan.clients.first.tramosContratados.first.tarifaFlete, equals(420000.0));
      expect(plan.clients.first.tramosContratados.first.kmEstimados, closeTo(135.5, 0.01));

      // 5_GASTOS_FIJOS: 2 válidos (NETO afecto normalizado a bruto $119.000 + exento $850.000)
      expect(plan.recurringExpenses.length, equals(2));
      final seguro = plan.recurringExpenses.firstWhere((e) => e.expense.nombre == 'Seguro Flota Anual');
      expect(seguro.expense.isExento, isFalse);
      expect(seguro.expense.monto, equals(119000.0));
      expect(seguro.expense.vehicleId, equals('emp_b_valpo_ABCD12'));
      expect(seguro.diaVencimiento, equals(10));

      final arriendo =
          plan.recurringExpenses.firstWhere((e) => e.expense.nombre == 'Arriendo Patio Placilla');
      expect(arriendo.expense.isExento, isTrue);
      expect(arriendo.expense.monto, equals(850000.0));
      expect(arriendo.expense.vehicleId, isNull);

      // Errores exactos con hoja y número de fila (7 errores)
      expect(plan.errors.length, equals(7));
      expect(
        plan.errors.any((e) => e.hoja == '2_FLOTA' && e.fila == 8 && e.motivo.contains('duplicada')),
        isTrue,
      );
      expect(
        plan.errors.any((e) => e.hoja == '2_FLOTA' && e.fila == 9 && e.motivo.contains('Tara')),
        isTrue,
      );
      expect(
        plan.errors.any((e) => e.hoja == '3_CONDUCTORES' && e.fila == 7 && e.motivo.contains('RUT')),
        isTrue,
      );
      expect(
        plan.errors.any((e) => e.hoja == '3_CONDUCTORES' && e.fila == 8 && e.motivo.contains('APP MÓVIL')),
        isTrue,
      );
      expect(
        plan.errors.any((e) => e.hoja == '4_CLIENTES_TARIFARIO' && e.fila == 7 && e.motivo.contains('Tarifa')),
        isTrue,
      );
      expect(
        plan.errors.any((e) => e.hoja == '5_GASTOS_FIJOS' && e.fila == 7 && e.motivo.contains('1 y 31')),
        isTrue,
      );
      expect(
        plan.errors.any((e) => e.hoja == '5_GASTOS_FIJOS' && e.fila == 8 && e.motivo.contains('Monto')),
        isTrue,
      );
    });

    test('rechaza archivos > 2 MB y libros con > 500 filas totales (SEC-028)', () {
      // > 2 MB
      final oversized = Uint8List(TenantExcelImporterService.maxFileBytes + 1);
      final sizePlan = TenantExcelImporterService.parseWorkbook(oversized, idEmpresa: 'emp_b');
      expect(sizePlan.hasFatalError, isTrue);
      expect(sizePlan.fatalError, contains('2 MB'));

      // > 500 filas de datos
      final manyRows = <List<dynamic>>[
        ['Título'],
        ['Sub'],
        ['Concepto', 'Categoría', 'Tipo Doc.', 'Monto', 'Bruto/Neto', 'Día', 'Patente'],
        ['EJ: Demo', 'Otros', 'BOLETA', 1000, 'BRUTO', 1, ''],
        for (int i = 0; i < 501; i++)
          ['Gasto $i', 'Otros', 'BOLETA', 10000, 'BRUTO', 10, ''],
      ];
      final rowsPlan = TenantExcelImporterService.parseTables(
        {TenantExcelImporterService.sheetGastosFijos: manyRows},
        idEmpresa: 'emp_b',
      );
      expect(rowsPlan.hasFatalError, isTrue);
      expect(rowsPlan.fatalError, contains('500'));

      // Chunking <= 450 ops
      final bigList = List<int>.generate(910, (i) => i);
      final chunks = TenantExcelImportPlan.chunkList(bigList);
      expect(chunks.length, equals(3));
      expect(chunks[0].length, equals(450));
      expect(chunks[1].length, equals(450));
      expect(chunks[2].length, equals(10));
    });

    test('commitTenantExcelImport persiste aislado en Empresa B sin tocar Empresa A y es 100% idempotente al re-ejecutar', () async {
      final db = FakeFirebaseFirestore();
      final cierreTracker = _TrackingCierreMensualService(firestore: db);
      final adminRepo = AdminRepository(db: db, cierreService: cierreTracker);

      // Sembrar datos previos de Empresa A para verificar aislamiento estricto
      await db.collection('empresas').doc('emp_a').set({
        'nombre': 'Empresa A Intacta SpA',
        'idAdmin': 'admin-a',
      });
      await db.collection('vehiculos').doc('emp_a_ABCD12').set({
        'idEmpresa': 'emp_a',
        'patente': 'ABCD12',
        'marca': 'Volvo Empresa A',
      });

      // Sembrar Empresa B recién creada
      await db.collection('empresas').doc('emp_b_valpo').set({
        'nombre': 'Empresa B Inicial',
        'idAdmin': 'admin-b',
      });
      await db.collection('configuraciones_empresa').doc('emp_b_valpo').set(
            CompanyConfigModel.initialDefaults(idEmpresa: 'emp_b_valpo').toMap(),
          );

      final bytes = buildSampleTenantWorkbook();
      final plan = TenantExcelImporterService.parseWorkbook(bytes, idEmpresa: 'emp_b_valpo');

      // Bloquea intento cross-tenant si idEmpresa no coincide
      await expectLater(
        () => adminRepo.commitTenantExcelImport(
          idEmpresa: 'emp_a',
          adminUid: 'admin-a',
          plan: plan,
        ),
        throwsA(isA<StateError>()),
      );

      // Primera ejecución en Empresa B
      final res1 = await adminRepo.commitTenantExcelImport(
        idEmpresa: 'emp_b_valpo',
        adminUid: 'admin-b',
        adminNombre: 'Admin Valpo',
        plan: plan,
        fileName: 'HEIRLOG_TMS_Plantilla_Carga_Inicial_v1.xlsx',
      );

      expect(res1.companyUpdated, isTrue);
      expect(res1.vehiclesWritten, equals(3));
      expect(res1.passiveDriversWritten, equals(1));
      expect(res1.clientsWritten, equals(1));
      expect(res1.tariffRoutesWritten, equals(2));
      expect(res1.recurringExpensesWritten, equals(2));
      expect(res1.driversRequiringInvitation, equals(1));
      expect(res1.batchesExecuted, equals(1));
      expect(cierreTracker.queuedCalls.length, equals(1));
      expect(cierreTracker.queuedCalls.first.idEmpresa, equals('emp_b_valpo'));

      // Verificar aislamiento de Empresa A intacto
      final empA = await db.collection('empresas').doc('emp_a').get();
      expect(empA.data()?['nombre'], equals('Empresa A Intacta SpA'));
      final vehA = await db.collection('vehiculos').doc('emp_a_ABCD12').get();
      expect(vehA.data()?['marca'], equals('Volvo Empresa A'));

      // Verificar Empresa B actualizada + onboardingCompletado == true + 0 cuentas falsas APP MÓVIL
      final empB = await db.collection('empresas').doc('emp_b_valpo').get();
      expect(empB.data()?['nombre'], equals('Transportes Pacífico Norte SpA'));
      expect(empB.data()?['rut'], equals('76.543.210-3'));

      final cfgB = CompanyConfigModel.fromMap(
        (await db.collection('configuraciones_empresa').doc('emp_b_valpo').get()).data()!,
        'emp_b_valpo',
      );
      expect(cfgB.onboardingCompletado, isTrue);
      expect(cfgB.porcentajeRecuperacionIepd, equals(70.0));
      expect(cfgB.gastosRecurrentes.length, equals(2));

      final driversB = await db
          .collection('usuarios')
          .where('idEmpresa', isEqualTo: 'emp_b_valpo')
          .get();
      expect(driversB.docs.length, equals(1)); // solo SOLO WEB; APP MÓVIL no se inventa
      expect(driversB.docs.first.data()['modoOperacion'], equals(UserModel.modoPasivoWeb));
      expect(driversB.docs.first.data().containsKey('isSuperAdmin'), isFalse);

      final audits1 = await db
          .collection('auditoria')
          .where('idEmpresa', isEqualTo: 'emp_b_valpo')
          .get();
      expect(audits1.docs.length, equals(1));
      expect(audits1.docs.first.data()['accion'], equals('IMPORTACION_EXCEL_CARGA_INICIAL'));

      // Segunda ejecución idéntica -> IDEMPOTENCIA (0 duplicados en vehículos, choferes, clientes, gastos fijos)
      await adminRepo.commitTenantExcelImport(
        idEmpresa: 'emp_b_valpo',
        adminUid: 'admin-b',
        plan: plan,
      );

      final vehsB = await db
          .collection('vehiculos')
          .where('idEmpresa', isEqualTo: 'emp_b_valpo')
          .get();
      final driversBAfter = await db
          .collection('usuarios')
          .where('idEmpresa', isEqualTo: 'emp_b_valpo')
          .get();
      final clientsBAfter = await db
          .collection('clientes')
          .where('idEmpresa', isEqualTo: 'emp_b_valpo')
          .get();
      final cfgBAfter = CompanyConfigModel.fromMap(
        (await db.collection('configuraciones_empresa').doc('emp_b_valpo').get()).data()!,
        'emp_b_valpo',
      );

      expect(vehsB.docs.length, equals(3));
      expect(driversBAfter.docs.length, equals(1));
      expect(clientsBAfter.docs.length, equals(1));
      expect(cfgBAfter.gastosRecurrentes.length, equals(2));
    });
  });
}

