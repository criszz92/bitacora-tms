import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/features/admin/data/repositories/cuenta_corriente_repository.dart';
import 'package:bitacora/features/admin/domain/models/client_tariff_model.dart';
import 'package:bitacora/features/admin/domain/models/cuenta_corriente_model.dart';
import 'package:bitacora/features/admin/domain/services/bank_payroll_parser.dart';
import 'package:bitacora/features/admin/domain/services/cuenta_corriente_service.dart';
import 'package:bitacora/features/admin/domain/services/sii_dte_csv_parser.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/admin/presentation/widgets/cuenta_corriente_mandante_view.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';

void main() {
  setUpAll(() async {
    await initializeDateFormatting('es_CL', null);
  });
  const empId = 'emp_test_anon';
  const cliId = 'cli_mandante_alfa';
  const cliNombre = 'Logística Pacífico Sur SpA';
  const adminUid = 'admin_uid_01';

  MovimientoCuentaCorriente buildFactura({
    required String id,
    required String folio,
    required double totalBruto,
    required DateTime fecha,
    String estado = EstadoDocumentoCuentaCorriente.pendiente,
    double montoAbonado = 0.0,
  }) {
    final d = CuentaCorrienteService.calcularDesdeBruto(totalBruto);
    return MovimientoCuentaCorriente(
      id: id,
      idEmpresa: empId,
      clienteId: cliId,
      clienteNombre: cliNombre,
      tipoMovimiento: TipoMovimientoCuentaCorriente.facturaEmitida,
      folioDte: folio,
      montoNeto: d.neto,
      montoIva: d.iva,
      montoTotal: d.total,
      montoAbonado: montoAbonado,
      fechaDocumento: fecha,
      periodoContable: CuentaCorrienteService.formatPeriodo(fecha),
      estadoDocumento: estado,
      creadoPor: adminUid,
      creadoAt: fecha,
    );
  }

  MovimientoCuentaCorriente buildNc({
    required String id,
    required String folioNc,
    required String folioFacturaRef,
    required double totalBruto,
    required DateTime fecha,
  }) {
    final d = CuentaCorrienteService.calcularDesdeBruto(totalBruto);
    return MovimientoCuentaCorriente(
      id: id,
      idEmpresa: empId,
      clienteId: cliId,
      clienteNombre: cliNombre,
      tipoMovimiento: TipoMovimientoCuentaCorriente.notaCredito,
      folioDte: folioNc,
      folioReferencia: folioFacturaRef,
      montoNeto: d.neto,
      montoIva: d.iva,
      montoTotal: d.total,
      fechaDocumento: fecha,
      periodoContable: CuentaCorrienteService.formatPeriodo(fecha),
      estadoDocumento: EstadoDocumentoCuentaCorriente.pendiente,
      creadoPor: adminUid,
      creadoAt: fecha,
    );
  }

  group('SiiDteCsvParser — CSV oficial SII (15 columnas) y diagnóstico tributario', () {
    test('parsea 4 Acuse Recibo, detecta Reclamado duplicado con IVA en riesgo, evita duplicados y calcula semáforo Ley 19.983', () {
      const csvSii = '\uFEFF'
          'Nro.;RUT Receptor;Nombre Empresa;Folio;Fecha Docto.;Tot. Reparos;Monto Neto;Monto Exento;Monto IVA;Monto Total;Fecha Recep.;Evento;Codigo Otro Impto;Valor Otro Impto;Tasa Otro Impto\r\n'
          '1;76.111.222-k;Logística Pacífico Sur SpA;9001;02/04/2026;0;1.000.000;0;190.000;1.190.000;03/04/2026;Acuse Recibo;;0;\r\n'
          '2;76.111.222-K;Logística Pacífico Sur SpA;9002;03/04/2026;0;800.000;0;152.000;952.000;04/04/2026;Acuse Recibo;;0;\r\n'
          '3;76.111.222-K;Logística Pacífico Sur SpA;9003;04/04/2026;0;500.000;0;95.000;595.000;05/04/2026;Acuse Recibo;;0;\r\n'
          '4;76.111.222-K;Logística Pacífico Sur SpA;9004;05/04/2026;0;600.000;0;114.000;714.000;06/04/2026;Acuse Recibo;;0;\r\n'
          '5;76.111.222-K;Logística Pacífico Sur SpA;9005;05/04/2026;0;600.000;0;114.000;714.000;06/04/2026;Reclamado;;0;\r\n'
          '6;76.111.222-K;Logística Pacífico Sur SpA;9006;10/04/2026;0;400.000;0;76.000;476.000;;;0;\r\n';

      // Simulamos que el folio 9001 ya existía previamente en Cuenta Corriente
      final existentes = [
        buildFactura(
          id: 'mov_9001',
          folio: '9001',
          totalBruto: 1190000,
          fecha: DateTime(2026, 4, 2),
        ),
      ];

      final diag = SiiDteCsvParser.diagnosticarCsv(
        rawCsv: csvSii,
        movimientosExistentes: existentes,
        fechaReferencia: DateTime(2026, 4, 15), // 5 días después del 10/04/2026
      );

      expect(diag.filasParseadas.length, 6);
      expect(diag.filasParseadas.first.rutReceptor, '76111222-K');

      // 4 Acuse Recibo: 1 ya registrado (9001) + 3 listos para importar (9002, 9003, 9004)
      expect(diag.yaRegistrados.length, 1);
      expect(diag.yaRegistrados.first.row.folio, '9001');
      expect(diag.listosParaImportar.length, 3);
      expect(
        diag.listosParaImportar.map((e) => e.row.folio).toList(),
        ['9002', '9003', '9004'],
      );
      expect(diag.totalBrutoListos, 952000 + 595000 + 714000);

      // 1 Folio Reclamado (9005) duplicado de 9004 (mismo monto y fecha) sin NC -> IVA en Riesgo = $114.000
      expect(diag.alertasReclamados.length, 1);
      final alerta = diag.alertasReclamados.first;
      expect(alerta.row.folio, '9005');
      expect(alerta.tieneNcAnuladora, isFalse);
      expect(alerta.ivaEnRiesgo, 114000);
      expect(alerta.esPosibleDuplicado, isTrue);
      expect(alerta.folioDuplicadoDe, '9004');
      expect(diag.totalIvaEnRiesgo, 114000);
      expect(diag.tieneAlertasRojas, isTrue);

      // 1 Folio sin acuse (9006, 10/04/2026 vs ref 15/04/2026 -> 5 días transcurridos, 3 restantes)
      expect(diag.semaforoLey19983.length, 1);
      final sem = diag.semaforoLey19983.first;
      expect(sem.row.folio, '9006');
      expect(sem.diasTranscurridos, 5);
      expect(sem.diasRestantes, 3);
      expect(sem.aceptacionTacitaCumplida, isFalse);
      expect(sem.nivel, 'AMARILLO');
    });

    test('tolera codificación Latin-1 (ISO-8859-1) y extingue IVA en riesgo si ya existe NC anuladora', () {
      const latin1Text =
          'Nro.;RUT Receptor;Nombre Empresa;Folio;Fecha Docto.;Tot. Reparos;Monto Neto;Monto Exento;Monto IVA;Monto Total;Fecha Recep.;Evento;Codigo Otro Impto;Valor Otro Impto;Tasa Otro Impto\n'
          '1;77.222.333-4;Transportes Ñuble Ltda.;9010;01/04/2026;0;300.000;0;57.000;357.000;02/04/2026;Reclamado;;0;\n';
      final bytes = Uint8List.fromList(latin1.encode(latin1Text));
      final decoded = SiiDteCsvParser.decodeBytes(bytes);

      final diag = SiiDteCsvParser.diagnosticarCsv(
        rawCsv: decoded,
        movimientosExistentes: [
          buildNc(
            id: 'nc_9010',
            folioNc: '301',
            folioFacturaRef: '9010',
            totalBruto: 357000,
            fecha: DateTime(2026, 4, 3),
          ),
        ],
        fechaReferencia: DateTime(2026, 4, 15),
      );

      expect(diag.filasParseadas.first.nombreEmpresa, 'Transportes Ñuble Ltda.');
      expect(diag.alertasReclamados.length, 1);
      expect(diag.alertasReclamados.first.tieneNcAnuladora, isTrue);
      expect(diag.alertasReclamados.first.ivaEnRiesgo, 0);
      expect(diag.tieneAlertasRojas, isFalse);
    });

    test('soporta RCV_VENTA oficial SII de 42 columnas + ";" final (43 celdas): Acuse, Reclamo (IVA riesgo), Semáforo 8d (Fecha Recepcion), filtro por RUT mandante y guarda inversa RCV_COMPRA', () {
      const rcvVenta42Header =
          'Nro;Tipo Venta;Rut cliente;Razon Social;Folio;Fecha Docto;Fecha Recepcion;Fecha Acuse Recibo;Fecha Reclamo;Monto Exento;Monto Neto;Monto IVA;Monto total;IVA Retenido Total;IVA Retenido Parcial;IVA no retenido;IVA propio;IVA Terceros;RUT Emisor Liquid. Factura;Neto Comision Liquid. Factura;Exento Comision Liquid. Factura;IVA Comision Liquid. Factura;IVA fuera de plazo;Tipo Docto. Referencia;Folio Docto. Referencia;Num. Ident. Receptor Extranjero;Nacionalidad Receptor Extranjero;Credito empresa constructora;Impto. Zona Franca (Ley 18211);Garantia Dep. Envases;Indicador Venta sin Costo;Indicador Servicio Periodico;Monto No facturable;Total Monto Periodo;Venta Pasajes Transporte Nacional;Venta Pasajes Transporte Internacional;Numero Interno;Codigo Sucursal;NCE o NDE sobre Fact. de Compra;Codigo Otro Impuesto;Valor Otro Impuesto;Tasa Otro Impuesto';
      const tail29 =
          ';0;0;0;0;0;;0;0;0;0;0;;;;;0;0;0;0;0;0;0;0;0;;;0;;0;;'; // 29 cols restantes + ";" final = 43 celdas

      final rcvVenta42Csv = [
        rcvVenta42Header,
        // 1) Aceptada con Fecha Acuse Recibo y Fecha Docto 30/11/2026 -> periodoContable 2026-12 por archivo
        '1;Del Giro;76.999.111-k;MEDLOG TRUCKS CHILE SPA;701;30/11/2026;01/12/2026 09:00:00;02/12/2026 11:00:00;;0;500000;95000;595000$tail29',
        // 2) Reclamada con Fecha Reclamo -> IVA en Riesgo $76.000 (jamás importada como aceptada)
        '2;Del Giro;76.999.111-K;MEDLOG TRUCKS CHILE SPA;702;05/12/2026;05/12/2026 10:00:00;;07/12/2026 15:20:00;0;400000;76000;476000$tail29',
        // 3) Sin Acuse ni Reclamo -> Semáforo Ley 19.983 evaluado desde Fecha Recepcion (11/12/2026)
        '3;Del Giro;76.999.111-K;MEDLOG TRUCKS CHILE SPA;703;10/12/2026;11/12/2026 08:00:00;;;0;200000;38000;238000$tail29',
        // 4) Otro mandante distinto (MEDLOG CHILE S.A) -> omitido en otrosMandantesOmitidos
        '4;Del Giro;96.888.777-1;MEDLOG CHILE S.A;704;04/12/2026;04/12/2026 09:00:00;04/12/2026 14:00:00;;0;900000;171000;1071000$tail29',
      ].join('\n');

      final parsed = SiiDteCsvParser.parse(
        rcvVenta42Csv,
        fileName: 'RCV_VENTA_12067172-3_202612_33.csv',
      );
      expect(parsed.warnings, isEmpty);
      expect(parsed.formatoDetectado, SiiDteVentaParseResult.formatoRcvVenta42);
      expect(parsed.tipoDteDetectado, 33);
      expect(parsed.requiereSelectorTipoDte, isFalse);
      expect(parsed.periodoContableAsignado, '2026-12');
      expect(parsed.rows.length, 4);
      expect(parsed.rows.first.periodoContable, '2026-12');

      final diag = SiiDteCsvParser.diagnosticarLote(
        filas: parsed.rows,
        movimientosExistentes: const [],
        fechaReferencia: DateTime(2026, 12, 16), // 5 días desde Fecha Recepcion 11/12/2026
        rutMandanteEsperado: '76.999.111-K',
      );

      expect(diag.listosParaImportar.length, 1);
      expect(diag.listosParaImportar.first.row.folio, '701');
      expect(diag.listosParaImportar.first.row.periodoContable, '2026-12');

      expect(diag.alertasReclamados.length, 1);
      expect(diag.alertasReclamados.first.row.folio, '702');
      expect(diag.totalIvaEnRiesgo, 76000);
      expect(diag.tieneAlertasRojas, isTrue);

      expect(diag.semaforoLey19983.length, 1);
      expect(diag.semaforoLey19983.first.row.folio, '703');
      expect(diag.semaforoLey19983.first.diasTranscurridos, 5); // desde 11/12/2026
      expect(diag.semaforoLey19983.first.diasRestantes, 3);
      expect(diag.semaforoLey19983.first.nivel, 'AMARILLO');

      expect(diag.otrosMandantesOmitidos.length, 1);
      expect(diag.otrosMandantesOmitidos.first.folio, '704');
      expect(diag.otrosMandantesOmitidos.first.nombreEmpresa, 'MEDLOG CHILE S.A');

      // Guarda inversa: RCV_COMPRA subido en CxC
      const rcvCompraCsv =
          'Nro;Tipo Compra;RUT Proveedor;Razon Social;Folio;Fecha Docto;Fecha Recepcion;Fecha Acuse;Monto Exento;Monto Neto;Monto IVA Recuperable;Monto Iva No Recuperable;Codigo IVA No Rec.;Monto Total\n'
          '1;Del Giro;99.520.000-7;COPEC S.A.;987;05/12/2026;05/12/2026;;0;100000;19000;0;;119000;\n';
      final wrongCompras = SiiDteCsvParser.parse(
        rcvCompraCsv,
        fileName: 'RCV_COMPRA_REGISTRO_12067172-3_202612_33.csv',
      );
      expect(wrongCompras.rows, isEmpty);
      expect(wrongCompras.esArchivoComprasEquivocado, isTrue);
      expect(wrongCompras.warnings.first, contains('CxP & Flujo de Caja'));
    });

    testWidgets('CuentaCorrienteMandanteView importa RCV_VENTA 42 cols con chip Otros mandantes omitidos, selector DTE manual al pegar y guarda inversa RCV_COMPRA', (tester) async {
      tester.view.physicalSize = const Size(1440, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const rcvVenta42Header =
          'Nro;Tipo Venta;Rut cliente;Razon Social;Folio;Fecha Docto;Fecha Recepcion;Fecha Acuse Recibo;Fecha Reclamo;Monto Exento;Monto Neto;Monto IVA;Monto total;IVA Retenido Total;IVA Retenido Parcial;IVA no retenido;IVA propio;IVA Terceros;RUT Emisor Liquid. Factura;Neto Comision Liquid. Factura;Exento Comision Liquid. Factura;IVA Comision Liquid. Factura;IVA fuera de plazo;Tipo Docto. Referencia;Folio Docto. Referencia;Num. Ident. Receptor Extranjero;Nacionalidad Receptor Extranjero;Credito empresa constructora;Impto. Zona Franca (Ley 18211);Garantia Dep. Envases;Indicador Venta sin Costo;Indicador Servicio Periodico;Monto No facturable;Total Monto Periodo;Venta Pasajes Transporte Nacional;Venta Pasajes Transporte Internacional;Numero Interno;Codigo Sucursal;NCE o NDE sobre Fact. de Compra;Codigo Otro Impuesto;Valor Otro Impuesto;Tasa Otro Impuesto';
      const tail29 = ';0;0;0;0;0;;0;0;0;0;0;;;;;0;0;0;0;0;0;0;0;0;;;0;;0;;';

      final rcvVenta42Csv = [
        rcvVenta42Header,
        '1;Del Giro;76.999.111-K;MEDLOG TRUCKS CHILE SPA;701;30/11/2026;01/12/2026 09:00:00;02/12/2026 11:00:00;;0;500000;95000;595000$tail29',
        '2;Del Giro;76.999.111-K;MEDLOG TRUCKS CHILE SPA;702;05/12/2026;05/12/2026 10:00:00;;07/12/2026 15:20:00;0;400000;76000;476000$tail29',
        '3;Del Giro;96.888.777-1;MEDLOG CHILE S.A;704;04/12/2026;04/12/2026 09:00:00;04/12/2026 14:00:00;;0;900000;171000;1071000$tail29',
      ].join('\n');

      final fakeDb = FakeFirebaseFirestore();
      final adminUser = UserModel(
        uid: adminUid,
        idEmpresa: empId,
        email: 'adm@cxc.cl',
        nombre: 'Admin CxC',
        rol: 'ADMIN',
        activo: true,
      );
      const mandante = ClientTariffModel(
        id: 'cli_medlog_trucks',
        idEmpresa: empId,
        razonSocial: 'MEDLOG TRUCKS CHILE SPA',
        rut: '76.999.111-K',
        plazoPagoDias: 30,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            adminFirestoreProvider.overrideWithValue(fakeDb),
            cuentaCorrienteRepositoryProvider
                .overrideWithValue(CuentaCorrienteRepository(db: fakeDb)),
            currentUserProfileProvider.overrideWith((ref) => Stream.value(adminUser)),
            companyClientsProvider(empId).overrideWith((ref) => Stream.value([mandante])),
            adminVehiclesProvider.overrideWith((ref) => Stream.value(const [])),
            choferesProvider.overrideWith((ref) => Stream.value(const [])),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: Scaffold(
              body: CuentaCorrienteMandanteView(
                onPickSiiFile: () async => (
                  name: 'RCV_VENTA_12067172-3_202612_33.csv',
                  bytes: Uint8List.fromList(utf8.encode(rcvVenta42Csv)),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Abrir modal Importar CSV SII
      await tester.tap(find.byKey(const Key('btn_importar_sii_cxc')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('sii_cxc_import_dialog')), findsOneWidget);
      expect(find.textContaining('15 y 42 columnas'), findsOneWidget);

      // Caso 1: Cargar archivo oficial RCV_VENTA_12067172-3_202612_33.csv
      await tester.tap(find.byKey(const Key('sii_cxc_pick_file_btn')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('sii_cxc_dte_chip')), findsOneWidget);
      expect(find.byKey(const Key('sii_cxc_periodo_chip')), findsOneWidget);
      expect(find.byKey(const Key('sii_cxc_tipo_dte_dropdown')), findsNothing);
      expect(find.byKey(const Key('sii_otros_mandantes_chip')), findsOneWidget);
      expect(find.textContaining('Otros mandantes omitidos: 1'), findsOneWidget);
      expect(find.textContaining('Listos (Acuse Recibo): 1'), findsOneWidget);
      expect(find.textContaining('76.000'), findsWidgets);

      // Caso 2: Pegar manualmente RCV_COMPRA -> guarda inversa en español
      const rcvCompraCsv =
          'Nro;Tipo Compra;RUT Proveedor;Razon Social;Folio;Fecha Docto;Fecha Recepcion;Fecha Acuse;Monto Exento;Monto Neto;Monto IVA Recuperable;Monto Iva No Recuperable;Codigo IVA No Rec.;Monto Total\n'
          '1;Del Giro;99.520.000-7;COPEC S.A.;987;05/12/2026;05/12/2026;;0;100000;19000;0;;119000;\n';
      await tester.enterText(find.byKey(const Key('sii_cxc_csv_textfield')), rcvCompraCsv);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sii_cxc_dialog_error')), findsOneWidget);
      expect(find.textContaining('CxP & Flujo de Caja'), findsOneWidget);

      // Caso 3: Pegar manualmente RCV_VENTA sin fileName -> aparece selector compacto Tipo DTE (default 33)
      await tester.enterText(find.byKey(const Key('sii_cxc_csv_textfield')), rcvVenta42Csv);
      await tester.pumpAndSettle();
      final dteDropdown = find.byKey(const Key('sii_cxc_tipo_dte_dropdown'));
      expect(dteDropdown, findsOneWidget);
      expect(find.textContaining('33 - Factura Electrónica'), findsWidgets);

      // Cambiar a 61 - Nota de Crédito en memoria y confirmar importación
      await tester.tap(dteDropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('61 - Nota de Crédito').last);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('sii_cxc_confirm_import_btn')));
      await tester.pumpAndSettle();

      final saved = await fakeDb.collection('movimientos_cuenta_corriente').get();
      expect(saved.docs.length, 1);
      expect(saved.docs.first.data()['folioDte'], '701');
      expect(saved.docs.first.data()['tipoMovimiento'], TipoMovimientoCuentaCorriente.notaCredito);
    });
  });

  group('BciPaymentNoticeAdapter & ConciliacionBancariaService', () {
    test('concilia nómina BCI de 4 líneas (3 exactas + 1 parcial compensada peso a peso con NC abierta -> saldo a favor \$0)', () {
      const avisoBci = '''
Estimado Cliente:
Informamos a usted que el cliente Ordenante: Logística Pacífico Sur SpA ha efectuado un pago a su favor.
Fecha de Pago: 20/04/2026
Monto Total Abonado: \$ 3.100.000

Folio\tBanco Destino\tNúmero de Documento\tForma de Pago\tMonto
000020260401\tBANCO ESTADO\t9001\tTransferencia Electrónica\t\$ 1.190.000
000020260402\tBANCO ESTADO\t9002\tTransferencia Electrónica\t\$ 952.000
000020260403\tBANCO ESTADO\t9003\tTransferencia Electrónica\t\$ 595.000
000020260404\tBANCO ESTADO\t9004\tTransferencia Electrónica\t\$ 363.000
''';

      const adapter = BciPaymentNoticeAdapter();
      expect(adapter.canParse(avisoBci), isTrue);

      final nomina = adapter.parse(avisoBci);
      expect(nomina.bankCode, 'BCI');
      expect(nomina.fechaPago, DateTime(2026, 4, 20));
      expect(nomina.montoTotalAbonado, 3100000);
      expect(nomina.clienteOrdenante, contains('Logística Pacífico Sur SpA'));
      expect(nomina.lineas.length, 4);

      // Estado previo en Cuenta Corriente:
      // - Factura #8990 ya PAGADA ($351.000) con Nota de Crédito #401 por $351.000 -> Crédito abierto a favor del mandante = $351.000
      // - Facturas pendientes: #9001 ($1.190.000), #9002 ($952.000), #9003 ($595.000), #9004 ($714.000)
      // - En nómina #9004 llega por $363.000 -> diferencia = $714.000 - $363.000 = $351.000 (calza peso a peso con NC #401)
      final movs = [
        buildFactura(
          id: 'fac_8990',
          folio: '8990',
          totalBruto: 351000,
          fecha: DateTime(2026, 3, 15),
          estado: EstadoDocumentoCuentaCorriente.pagada,
          montoAbonado: 351000,
        ),
        buildNc(
          id: 'nc_401',
          folioNc: '401',
          folioFacturaRef: '8990',
          totalBruto: 351000,
          fecha: DateTime(2026, 3, 25),
        ),
        buildFactura(id: 'fac_9001', folio: '9001', totalBruto: 1190000, fecha: DateTime(2026, 4, 2)),
        buildFactura(id: 'fac_9002', folio: '9002', totalBruto: 952000, fecha: DateTime(2026, 4, 3)),
        buildFactura(id: 'fac_9003', folio: '9003', totalBruto: 595000, fecha: DateTime(2026, 4, 4)),
        buildFactura(id: 'fac_9004', folio: '9004', totalBruto: 714000, fecha: DateTime(2026, 4, 5)),
      ];

      final resumenPrevio = CuentaCorrienteService.calcularResumenMandante(
        movs,
        clienteId: cliId,
        clienteNombre: cliNombre,
      );
      expect(resumenPrevio.saldoFavorMandante, 351000.0);

      final res = ConciliacionBancariaService.conciliarNomina(
        nomina: nomina,
        movimientosMandante: movs,
        idEmpresa: empId,
        clienteId: cliId,
        clienteNombre: cliNombre,
        creadoPor: adminUid,
      );

      expect(res.countPagosExactos, 3);
      expect(res.countCompensacionesNc, 1);
      expect(res.countEnDisputa, 0);
      expect(res.tieneDisputas, isFalse);

      final linea4 = res.resultados[3];
      expect(linea4.clasificacion, TipoResultadoConciliacionLinea.compensacionNcDetectada);
      expect(linea4.nuevoEstadoFactura, EstadoDocumentoCuentaCorriente.pagadaConCompensacionNc);
      expect(linea4.diferencia, 351000.0);
      expect(linea4.asientoCompensacionPropuesto, isNotNull);
      expect(linea4.asientoCompensacionPropuesto!.tipoMovimiento, TipoMovimientoCuentaCorriente.compensacionNc);
      expect(linea4.asientoCompensacionPropuesto!.folioReferencia, '401');

      // Saldo a favor del mandante extinguido a $0 tras aplicar la compensación
      expect(res.resumenProyectado.saldoFavorMandante, 0.0);
      expect(res.resumenProyectado.saldoPorCobrarBruto, 0.0);
    });

    test('clasifica diferencia sin NC como PAGO_PARCIAL_EN_DISPUTA y genera borrador de reclamo con totales exactos', () {
      const avisoDisputa = '''
Aviso de Pago Banco BCI
Fecha de Pago: 22/04/2026
Cliente: Logística Pacífico Sur SpA
Monto Total: \$ 1.500.000

000020260410;BANCO CHILE;9101;Transferencia Electrónica;1.000.000
000020260411;BANCO CHILE;9102;Transferencia Electrónica;500.000
000020260412;BANCO CHILE;9999;Transferencia Electrónica;250.000
''';

      const adapter = BciPaymentNoticeAdapter();
      final nomina = adapter.parse(avisoDisputa);
      expect(nomina.lineas.length, 3);

      // Sin NC abierta:
      // - #9101 facturada por $1.190.000, pagada $1.000.000 -> diferencia $190.000
      // - #9102 facturada por $714.000, pagada $500.000 -> diferencia $214.000
      // - #9999 no existe en Cuenta Corriente -> FOLIO_NO_ENCONTRADO (sin abortar el lote)
      final movs = [
        buildFactura(id: 'fac_9101', folio: '9101', totalBruto: 1190000, fecha: DateTime(2026, 4, 8)),
        buildFactura(id: 'fac_9102', folio: '9102', totalBruto: 714000, fecha: DateTime(2026, 4, 9)),
      ];

      final res = ConciliacionBancariaService.conciliarNomina(
        nomina: nomina,
        movimientosMandante: movs,
        idEmpresa: empId,
        clienteId: cliId,
        clienteNombre: cliNombre,
        creadoPor: adminUid,
      );

      expect(res.countEnDisputa, 2);
      expect(res.countNoEncontrados, 1);
      expect(res.tieneDisputas, isTrue);

      final borrador = ConciliacionBancariaService.generarBorradorReclamo(
        clienteNombre: cliNombre,
        fechaNomina: nomina.fechaPago,
        lineasEnDisputa: res.lineasEnDisputa,
        bancoNombre: nomina.bankName,
      );

      expect(borrador.cantidadFacturasEnDisputa, 2);
      expect(borrador.totalFacturado, 1190000 + 714000); // 1.904.000
      expect(borrador.totalAbonado, 1000000 + 500000); // 1.500.000
      expect(borrador.saldoPendienteTotal, 190000 + 214000); // 404.000
      expect(borrador.asunto, contains('22/04/2026'));
      expect(borrador.asunto, contains('#9101'));
      expect(borrador.asunto, contains('#9102'));
      expect(borrador.cuerpo, contains('Folio DTE | Facturado | Pagado | Diferencia'));
      expect(borrador.cuerpo, contains('\$1.904.000'));
      expect(borrador.cuerpo, contains('\$1.500.000'));
      expect(borrador.cuerpo, contains('\$404.000'));
    });

    test('IDs deterministas multi-tenant (abono/comp) aíslan por idEmpresa y pre-flight BCI detecta operación 407247068200 duplicada en otro mandante (MEDLOG TRUCK vs MEDLOG TRUCKS CHILE SPA)', () async {
      // 1) IDs deterministas incluyen idEmpresa y sanitizan caracteres inválidos
      final idEmpA = ConciliacionBancariaService.buildAbonoDocId(
        idEmpresa: 'emp_a',
        bankCode: 'BCI',
        folioOperacion: '407247068200',
        folioDte: '701/A',
      );
      final idEmpB = ConciliacionBancariaService.buildAbonoDocId(
        idEmpresa: 'emp_b',
        bankCode: 'BCI',
        folioOperacion: '407247068200',
        folioDte: '701/A',
      );
      expect(idEmpA, 'abono_emp_a_bci_407247068200_701A');
      expect(idEmpB, 'abono_emp_b_bci_407247068200_701A');
      expect(idEmpA, isNot(equals(idEmpB)));

      final compA = CuentaCorrienteService.buildCompensacionDocId(
        idEmpresa: 'emp_a',
        folioFactura: '701',
        folioNc: '12',
      );
      final compB = CuentaCorrienteService.buildCompensacionDocId(
        idEmpresa: 'emp_b',
        folioFactura: '701',
        folioNc: '12',
      );
      expect(compA, 'comp_emp_a_701_12');
      expect(compB, 'comp_emp_b_701_12');

      // 2) Simulación real: abono legacy abono_bci_407247068200_701 ya existe bajo "MEDLOG TRUCK"
      final fakeDb = FakeFirebaseFirestore();
      final repo = CuentaCorrienteRepository(db: fakeDb);

      await fakeDb.collection('movimientos_cuenta_corriente').doc('abono_bci_407247068200_701').set({
        'idEmpresa': empId,
        'clienteId': 'cli_medlog_old',
        'clienteNombre': 'MEDLOG TRUCK',
        'tipoMovimiento': TipoMovimientoCuentaCorriente.abonoBancario,
        'folioDte': '701',
        'folioReferencia': '701',
        'montoNeto': 500000.0,
        'montoIva': 95000.0,
        'montoTotal': 595000.0,
        'montoAbonado': 595000.0,
        'fechaDocumento': DateTime(2026, 12, 18).toIso8601String(),
        'numeroOperacion': '407247068200',
        'motivo': 'Abono Banco BCI · Op. 407247068200',
        'periodoContable': '2026-12',
        'estadoDocumento': EstadoDocumentoCuentaCorriente.pagada,
        'creadoPor': adminUid,
        'creadoAt': DateTime(2026, 12, 18).toIso8601String(),
      });

      final fac701Spa = buildFactura(
        id: 'fac_spa_701',
        folio: '701',
        totalBruto: 595000,
        fecha: DateTime(2026, 12, 1),
      ).copyWith(clienteId: 'cli_medlog_spa', clienteNombre: 'MEDLOG TRUCKS CHILE SPA');
      final fac702Spa = buildFactura(
        id: 'fac_spa_702',
        folio: '702',
        totalBruto: 476000,
        fecha: DateTime(2026, 12, 2),
      ).copyWith(clienteId: 'cli_medlog_spa', clienteNombre: 'MEDLOG TRUCKS CHILE SPA');

      await fakeDb.collection('movimientos_cuenta_corriente').doc(fac701Spa.id).set(fac701Spa.toMap());
      await fakeDb.collection('movimientos_cuenta_corriente').doc(fac702Spa.id).set(fac702Spa.toMap());

      const avisoColision = '''
Aviso de Pago Banco BCI
Fecha de Pago: 20/12/2026
Cliente: MEDLOG TRUCKS CHILE SPA

407247068200;BANCO ESTADO;701;Transferencia Electrónica;595.000
407247068200;BANCO ESTADO;702;Transferencia Electrónica;476.000
''';
      final nomina = const BciPaymentNoticeAdapter().parse(avisoColision);
      final conciliacion = ConciliacionBancariaService.conciliarNomina(
        nomina: nomina,
        movimientosMandante: [fac701Spa, fac702Spa],
        idEmpresa: empId,
        clienteId: 'cli_medlog_spa',
        clienteNombre: 'MEDLOG TRUCKS CHILE SPA',
        creadoPor: adminUid,
      );

      // Pre-flight rechaza con mensaje claro mencionando MEDLOG TRUCK y 0 escrituras parciales
      await expectLater(
        () => repo.aplicarConciliacionNomina(
          conciliacion: conciliacion,
          idEmpresa: empId,
          updatedBy: adminUid,
        ),
        throwsA(
          isA<ConciliacionBancariaDuplicadaException>()
              .having((e) => e.enOtroMandante, 'enOtroMandante', isTrue)
              .having((e) => e.mandanteExistente, 'mandanteExistente', 'MEDLOG TRUCK')
              .having((e) => e.message, 'message', contains('407247068200')),
        ),
      );
      // Ninguna factura del lote quedó modificada parcialmente
      final fac702After =
          await fakeDb.collection('movimientos_cuenta_corriente').doc(fac702Spa.id).get();
      expect(fac702After.data()?['estadoDocumento'], EstadoDocumentoCuentaCorriente.pendiente);

      // 3) Otro tenant (emp_b) con la misma operación 407247068200 y folio 701 SÍ aplica limpio sin colisión
      final fac701EmpB = MovimientoCuentaCorriente(
        id: 'fac_emp_b_701',
        idEmpresa: 'emp_b',
        clienteId: 'cli_b',
        clienteNombre: 'Mandante B',
        tipoMovimiento: TipoMovimientoCuentaCorriente.facturaEmitida,
        folioDte: '701',
        montoNeto: 500000,
        montoIva: 95000,
        montoTotal: 595000,
        fechaDocumento: DateTime(2026, 12, 1),
        periodoContable: '2026-12',
        estadoDocumento: EstadoDocumentoCuentaCorriente.pendiente,
        creadoPor: 'admin_b',
        creadoAt: DateTime(2026, 12, 1),
      );
      await fakeDb
          .collection('movimientos_cuenta_corriente')
          .doc(fac701EmpB.id)
          .set(fac701EmpB.toMap());
      final concEmpB = ConciliacionBancariaService.conciliarNomina(
        nomina: const BciPaymentNoticeAdapter().parse(
          'Fecha de Pago: 20/12/2026\n407247068200;BANCO ESTADO;701;Transferencia;595.000\n',
        ),
        movimientosMandante: [fac701EmpB],
        idEmpresa: 'emp_b',
        clienteId: 'cli_b',
        clienteNombre: 'Mandante B',
        creadoPor: 'admin_b',
      );
      final appliedB = await repo.aplicarConciliacionNomina(
        conciliacion: concEmpB,
        idEmpresa: 'emp_b',
        updatedBy: 'admin_b',
      );
      expect(appliedB, 1);
      final abonoBDoc = await fakeDb
          .collection('movimientos_cuenta_corriente')
          .doc('abono_emp_b_bci_407247068200_701')
          .get();
      expect(abonoBDoc.exists, isTrue);
    });

    testWidgets('CuentaCorrienteMandanteView BCI: muestra error claro si op 407247068200 ya existe en MEDLOG TRUCK y aplica lote limpio sin crash de TextEditingController al cerrar', (tester) async {
      tester.view.physicalSize = const Size(1440, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final fakeDb = FakeFirebaseFirestore();
      final adminUser = UserModel(
        uid: adminUid,
        idEmpresa: empId,
        email: 'adm@bci.cl',
        nombre: 'Admin BCI',
        rol: 'ADMIN',
        activo: true,
      );
      const mandanteSpa = ClientTariffModel(
        id: 'cli_medlog_spa',
        idEmpresa: empId,
        razonSocial: 'MEDLOG TRUCKS CHILE SPA',
        rut: '76.999.111-K',
        plazoPagoDias: 30,
      );

      // Sembrar 2 facturas pendientes en MEDLOG TRUCKS CHILE SPA + abono previo en MEDLOG TRUCK con op 407247068200
      final fac701 = buildFactura(
        id: 'fac_ui_701',
        folio: '701',
        totalBruto: 595000,
        fecha: DateTime(2026, 12, 1),
      ).copyWith(clienteId: mandanteSpa.id, clienteNombre: mandanteSpa.razonSocial);
      final fac702 = buildFactura(
        id: 'fac_ui_702',
        folio: '702',
        totalBruto: 476000,
        fecha: DateTime(2026, 12, 2),
      ).copyWith(clienteId: mandanteSpa.id, clienteNombre: mandanteSpa.razonSocial);
      await fakeDb.collection('movimientos_cuenta_corriente').doc(fac701.id).set(fac701.toMap());
      await fakeDb.collection('movimientos_cuenta_corriente').doc(fac702.id).set(fac702.toMap());
      await fakeDb.collection('movimientos_cuenta_corriente').doc('abono_bci_407247068200_701').set({
        'idEmpresa': empId,
        'clienteId': 'cli_medlog_old',
        'clienteNombre': 'MEDLOG TRUCK',
        'tipoMovimiento': TipoMovimientoCuentaCorriente.abonoBancario,
        'folioDte': '701',
        'folioReferencia': '701',
        'montoNeto': 500000.0,
        'montoIva': 95000.0,
        'montoTotal': 595000.0,
        'montoAbonado': 595000.0,
        'fechaDocumento': DateTime(2026, 12, 18).toIso8601String(),
        'numeroOperacion': '407247068200',
        'motivo': 'Abono Banco BCI · Op. 407247068200',
        'periodoContable': '2026-12',
        'estadoDocumento': EstadoDocumentoCuentaCorriente.pagada,
        'creadoPor': adminUid,
        'creadoAt': DateTime(2026, 12, 18).toIso8601String(),
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            adminFirestoreProvider.overrideWithValue(fakeDb),
            cuentaCorrienteRepositoryProvider
                .overrideWithValue(CuentaCorrienteRepository(db: fakeDb)),
            currentUserProfileProvider.overrideWith((ref) => Stream.value(adminUser)),
            companyClientsProvider(empId).overrideWith((ref) => Stream.value([mandanteSpa])),
            adminVehiclesProvider.overrideWith((ref) => Stream.value(const [])),
            choferesProvider.overrideWith((ref) => Stream.value(const [])),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const Scaffold(body: CuentaCorrienteMandanteView()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('btn_conciliar_bci')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('bci_dialog')), findsOneWidget);

      // 1) Pegar nómina con operación duplicada 407247068200 -> bloquea con mensaje claro (sin permission-denied)
      await tester.enterText(
        find.byKey(const Key('bci_notice_textfield')),
        'Fecha de Pago: 20/12/2026\n407247068200;BANCO ESTADO;701;Transferencia;595.000\n407247068200;BANCO ESTADO;702;Transferencia;476.000\n',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('bci_confirm_apply_btn')));
      await tester.pumpAndSettle();

      final errBox = find.byKey(const Key('bci_dialog_error'));
      expect(errBox, findsOneWidget);
      expect(
        find.descendant(of: errBox, matching: find.textContaining('"MEDLOG TRUCK"')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: errBox, matching: find.textContaining('407247068200')),
        findsOneWidget,
      );

      // 2) Pegar nómina con operación nueva limpia 407247069999 -> aplica lote (2) y cierra sin crash de TextEditingController
      await tester.enterText(
        find.byKey(const Key('bci_notice_textfield')),
        'Fecha de Pago: 20/12/2026\n407247069999;BANCO ESTADO;701;Transferencia;595.000\n407247069999;BANCO ESTADO;702;Transferencia;476.000\n',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('bci_confirm_apply_btn')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('bci_dialog')), findsNothing);
      final fac701After = await fakeDb.collection('movimientos_cuenta_corriente').doc(fac701.id).get();
      final fac702After = await fakeDb.collection('movimientos_cuenta_corriente').doc(fac702.id).get();
      expect(fac701After.data()?['estadoDocumento'], EstadoDocumentoCuentaCorriente.pagada);
      expect(fac702After.data()?['estadoDocumento'], EstadoDocumentoCuentaCorriente.pagada);
    });
  });
}

