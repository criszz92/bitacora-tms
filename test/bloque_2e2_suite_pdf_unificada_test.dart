import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bitacora/core/models/payment_record.dart';
import 'package:bitacora/core/utils/chilean_financial_calculator.dart';
import 'package:bitacora/core/utils/heirlog_pdf_kit.dart';
import 'package:bitacora/core/utils/pdf_generator.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/admin/domain/models/cotizacion_model.dart';
import 'package:bitacora/features/admin/domain/models/incidencia_model.dart';
import 'package:bitacora/features/admin/domain/models/liquidacion_model.dart';
import 'package:bitacora/features/admin/domain/models/mantenimiento_model.dart';
import 'package:bitacora/features/admin/domain/services/cotizacion_pdf_service.dart';
import 'package:bitacora/features/admin/domain/services/mantenimiento_engine_service.dart';
import 'package:bitacora/features/admin/presentation/widgets/monthly_report_exporter.dart';
import 'package:bitacora/features/auth/domain/models/company_model.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/domain/services/pdf_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

String _extractPdfText(Uint8List bytes) {
  expect(bytes.length, greaterThan(600));
  expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
  final doc = sf.PdfDocument(inputBytes: bytes);
  try {
    return sf.PdfTextExtractor(doc)
        .extractText()
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  } finally {
    doc.dispose();
  }
}

void main() {
  final tenantCompany = CompanyModel(
    id: 'emp_patagonia_test',
    nombre: 'Transportes Patagónica Sur SpA',
    idAdmin: 'adm_patagonia',
    creadaEn: DateTime(2025, 1, 10),
    rut: '77.654.321-K',
  );

  final tenantConfig = CompanyConfigModel(
    idEmpresa: 'emp_patagonia_test',
    emisorRazonSocial: 'Transportes Patagónica Sur SpA',
    emisorRut: '77.654.321-K',
    emisorGiro: 'Transporte de carga por carretera',
    emisorDireccion: 'Av. Costanera 1450, Concepción',
    emisorTelefono: '+56 41 299 8877',
    emisorEmail: 'operaciones@patagonicasur.cl',
    tipoViatico: 'POR_JORNADA',
    umbralKilometrosViatico: 100.0,
  );

  final tenantCompanyB = CompanyModel(
    id: 'emp_norte_test',
    nombre: 'Logística Atacama Norte Ltda.',
    idAdmin: 'adm_norte',
    creadaEn: DateTime(2025, 2, 1),
    rut: '78.111.222-4',
  );

  final tenantConfigB = CompanyConfigModel(
    idEmpresa: 'emp_norte_test',
    emisorRazonSocial: 'Logística Atacama Norte Ltda.',
    emisorRut: '78.111.222-4',
  );

  final driver = UserModel(
    uid: 'drv_pdf_01',
    idEmpresa: 'emp_patagonia_test',
    email: 'chofer@patagonicasur.cl',
    nombre: 'José Peña Núñez',
    rut: '16.432.198-5',
    rol: 'CHOFER',
    activo: true,
    sueldoBase: 529000,
    tipoContrato: 'Indefinido',
  );

  final trips = <TripModel>[
    TripModel(
      id: 'T-001',
      idEmpresa: 'emp_patagonia_test',
      idChofer: driver.uid,
      idJornada: 'J-001',
      mandante: 'PTH Grupo Ambiental',
      cargoType: 'Contenedor 40 pies',
      comments: 'Retiro portuario — sin novedad 🚛',
      vehicleId: 'JHBZ64',
      vehicleDocId: 'emp_patagonia_test_JHBZ64',
      origin: 'Puerto Coronel — Muelle Norte',
      destination: 'Planta Ñuble → Chillán 🚛',
      client: 'PTH Grupo Ambiental',
      guideNumber: '221271',
      containerNumber: 'MSDU861554-7',
      billingType: 'OS',
      status: 'Finalizado',
      startDate: DateTime(2026, 11, 5, 8, 30),
      endDate: DateTime(2026, 11, 5, 16, 45),
      totalKm: 294,
      value: 865258,
    ),
    TripModel(
      id: 'T-002',
      idEmpresa: 'emp_patagonia_test',
      idChofer: driver.uid,
      idJornada: 'J-002',
      mandante: 'Forsac Chillán',
      cargoType: 'Contenedor 20 pies',
      comments: '',
      vehicleId: 'JHBZ64',
      vehicleDocId: 'emp_patagonia_test_JHBZ64',
      origin: 'Base Concepción',
      destination: 'Puerto San Vicente',
      client: 'Forsac Chillán',
      guideNumber: '66585',
      containerNumber: 'CRSU606714-2',
      billingType: 'OS',
      status: 'Finalizado',
      startDate: DateTime(2026, 11, 8, 9, 0),
      endDate: DateTime(2026, 11, 8, 13, 15),
      totalKm: 68,
      value: 365528,
    ),
  ];

  group('Bloque 2E-2 — Candado Helvetica Latin-1 (HeirlogPdfKit.sanitize)', () {
    test('Preserva tildes, ñ, °, \$ y elimina/traduce emojis, guiones largos y símbolos no Latin-1', () {
      const dirty =
          'Viaje 🚛 Puerto → Planta — “Ñuble” • Monto \$148.000 · Art. 41° ✅ ≤ 100 km…';
      final clean = HeirlogPdfKit.sanitize(dirty);

      expect(HeirlogPdfKit.isHelveticaSafe(clean), isTrue);
      expect(clean, contains('Ñuble'));
      expect(clean, contains('\$148.000'));
      expect(clean, contains('41°'));
      expect(clean, contains('->'));
      expect(clean, isNot(contains('—')));
      expect(clean, isNot(contains('🚛')));
      expect(clean, isNot(contains('✅')));
    });
  });

  group('Bloque 2E-2 — Suite PDF Corporativa Unificada (8 plantillas reales %PDF-)', () {
    test('PDF 01: Comprobante de Rendición de Viáticos (multi-tenant dinámico + tildes + emojis en datos)', () async {
      final bytesA = await PdfService.buildViaticosPdfBytes(
        user: driver,
        start: DateTime(2026, 11, 1),
        end: DateTime(2026, 11, 30),
        trips: trips,
        config: tenantConfig,
        company: tenantCompany,
        montoTotalCongelado: 148000,
        fechaPago: DateTime(2026, 12, 1),
      );
      final textA = _extractPdfText(bytesA);

      expect(textA, contains('COMPROBANTE DE RENDICIÓN DE VIÁTICOS'));
      expect(textA, contains('Art. 41 inc. 2° CT'));
      expect(textA, contains('Transportes Patagónica Sur SpA'));
      expect(textA, contains('77.654.321-K'));
      expect(textA, contains('José Peña Núñez'));
      expect(textA, contains('\$148.000'));
      expect(textA, contains('Generado por HEIRLOG TMS'));
      expect(textA, isNot(contains('Inostroza')));

      // Validar que otro tenant imprime su propia Razón Social y RUT dinámicos
      final bytesB = await PdfService.buildViaticosPdfBytes(
        user: driver,
        start: DateTime(2026, 11, 1),
        end: DateTime(2026, 11, 30),
        trips: trips,
        config: tenantConfigB,
        company: tenantCompanyB,
      );
      final textB = _extractPdfText(bytesB);
      expect(textB, contains('Logística Atacama Norte Ltda.'));
      expect(textB, contains('78.111.222-4'));
      expect(textB, isNot(contains('Transportes Patagónica Sur SpA')));
    });

    test('PDF 02: Reporte Mensual de Operaciones con gráfico de barras por cliente y tabla de guías', () async {
      final bytes = await PdfGenerator.generateDriverMonthlyReport(
        driver: driver,
        period: DateTime(2026, 11, 1),
        trips: trips,
        viaticos: 16500,
        comision: 123079,
        totalFacturacion: 1230786,
        totalKm: 362,
        facturacionPorCliente: const {
          'PTH Grupo Ambiental': 865258,
          'Forsac Chillán': 365528,
        },
        config: tenantConfig,
        company: tenantCompany,
      );
      final text = _extractPdfText(bytes);

      expect(text, contains('REPORTE MENSUAL DE OPERACIONES'));
      expect(text, contains('DESGLOSE DE OPERACIONES POR CLIENTE'));
      expect(text, contains('Transportes Patagónica Sur SpA'));
      expect(text, contains('77.654.321-K'));
      expect(text, contains('PTH Grupo Ambiental'));
      expect(text, contains('TOTAL SERVICIOS: \$1.230.786'));
      expect(text, contains('Generado por HEIRLOG TMS'));
    });

    test('PDF 03: Pre-Liquidación Mensual de Conductor con KPIs 2x2 y resumen guía punteada', () async {
      final payslip = ChileanFinancialCalculator.calculateDriverPayslip(
        driver: driver,
        config: tenantConfig,
        monthlyTrips: trips,
        viaticosYaPagados: 148000,
        viaticosPendientes: 18500,
        colacion: 40000,
        movilizacion: 30000,
        periodDate: DateTime(2026, 11, 1),
      );
      final bytes = await PdfGenerator.generateLiquidacionSueldo(
        driver: driver,
        payslipData: payslip,
        period: DateTime(2026, 11, 1),
        config: tenantConfig,
        company: tenantCompany,
      );
      final text = _extractPdfText(bytes);

      expect(text, contains('PRE-LIQUIDACIÓN MENSUAL DE CONDUCTOR'));
      expect(text, contains('Transportes Patagónica Sur SpA'));
      expect(text, contains('77.654.321-K'));
      expect(text, contains('José Peña Núñez'));
      expect(text, contains('LÍQUIDO A TRANSFERIR'));
      expect(text, contains('Saldo de viáticos pendiente'));
      expect(text, contains('Generado por HEIRLOG TMS'));
    });

    test('PDF 04: Respaldo de Liquidación y Conciliación de Servicios', () async {
      final liq = LiquidacionModel(
        id: 'LIQ-2026-0099',
        numeroLiquidacion: 'LIQ-2026-0099',
        idEmpresa: 'emp_patagonia_test',
        fechaCreacion: DateTime(2026, 11, 30, 18, 20),
        estado: 'Facturada',
        nroFactura: 'F-8842',
        referencia: 'PROFORMA NOV-2026',
        tripIds: const ['T-001', 'T-002'],
        montoNeto: 1230786,
        montoIva: 233849,
        montoBruto: 1464635,
        montoTotal: 1464635,
        viajesCount: 2,
        detalleCruce: const [
          {
            'os': 'OS-9910',
            'contenedor': 'MSDU861554-7',
            'ziyuValue': 865258,
            'bitacoraValue': 865258,
            'diferencia': 0,
          },
        ],
      );
      final bytes = await PdfGenerator.generateLiquidacionPdf(
        liquidacion: liq,
        config: tenantConfig,
        company: tenantCompany,
      );
      final text = _extractPdfText(bytes);

      expect(text, contains('RESPALDO DE LIQUIDACIÓN DE SERVICIOS'));
      expect(text, contains('LIQ-2026-0099'));
      expect(text, contains('Transportes Patagónica Sur SpA'));
      expect(text, contains('77.654.321-K'));
      expect(text, contains('\$1.464.635'));
    });

    test('PDF 05: Vale de Caja Efectivo VE-AAAA-NNNN (Confirmado APK y Contingencia Física)', () async {
      const hash = '9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08';

      final bytesApk = await PdfGenerator.generateValeCajaEfectivoPdf(
        folioEfectivo: 'VE-2026-0042',
        monto: 65000,
        concepto: 'Viáticos quincena — Ruta Ñuble 💵',
        fechaPago: DateTime(2026, 11, 20),
        pagadorNombre: 'Andrea Soto',
        receptorNombre: driver.nombre,
        receptorRut: driver.rut,
        hashVerificacion: hash,
        estadoConformidad: PaymentRecord.conformidadConfirmadoApk,
        confirmadoAt: DateTime(2026, 11, 20, 19, 45),
        config: tenantConfig,
        company: tenantCompany,
      );
      final textApk = _extractPdfText(bytesApk);

      expect(textApk, contains('VALE DE CAJA - PAGO EN EFECTIVO'));
      expect(textApk, contains('VE-2026-0042'));
      expect(textApk, contains('CONFIRMADO DIGITALMENTE EN APK'));
      expect(textApk, contains('19:45'));
      expect(textApk, contains('Transportes Patagónica Sur SpA'));

      final bytesFisico = await PdfGenerator.generateValeCajaEfectivoPdf(
        folioEfectivo: 'VE-2026-0043',
        monto: 40000,
        concepto: 'Anticipo peajes ruta',
        fechaPago: DateTime(2026, 11, 21),
        pagadorNombre: 'Andrea Soto',
        receptorNombre: driver.nombre,
        receptorRut: driver.rut,
        estadoConformidad: PaymentRecord.conformidadConfirmadoFisico,
        motivoContingencia: 'Conductor sin teléfono activo en planta',
        config: tenantConfig,
        company: tenantCompany,
      );
      final textFisico = _extractPdfText(bytesFisico);

      expect(textFisico, contains('VE-2026-0043'));
      expect(textFisico, contains('CONFIRMADO POR CONTINGENCIA FÍSICA'));
      expect(textFisico, contains('Firma y RUT Receptor'));
    });

    test('PDF 06: Informe Financiero y Operacional Mensual (Ejecutivo + Barras Rutas)', () async {
      final vehicle = VehicleModel(
        id: 'emp_patagonia_test_JHBZ64',
        idEmpresa: 'emp_patagonia_test',
        patente: 'JHBZ64',
        marca: 'Volvo',
        modelo: 'FH 540',
        tipoUnidad: 'tractocamion',
        currentOdometer: 185000,
      );
      final bytes = await MonthlyReportExporter.buildMonthlyReportPdfBytes(
        selectedMonth: DateTime(2026, 11, 1),
        config: tenantConfig,
        company: tenantCompany,
        summary: const {
          'totalViajes': 2,
          'totalKmFlota': 362,
          'ingresosNetos': 1230786,
          'ingresosBrutos': 1464635,
          'gastosNetos': 420000,
          'gastosBrutos': 499800,
          'costosPersonal': 350000,
          'resultadoOperacional': 460786,
          'margenOperacional': 37.4,
          'ivaDebito': 233849,
          'ivaCredito': 79800,
          'recuperacionDiesel': 25000,
          'ppmObligatorio': 18462,
          'totalF29Pagar': 147511,
          'flujoCajaReal': 467324,
          'flujoCajaSinIva': 313275,
        },
        monthlyTrips: trips,
        monthlyExpenses: const [],
        vehicles: [vehicle],
        incidencias: [
          IncidenciaModel(
            id: 'INC-1',
            idEmpresa: 'emp_patagonia_test',
            vehicleId: vehicle.id,
            vehiclePatente: 'JHBZ64',
            idChofer: driver.uid,
            choferNombre: driver.nombre,
            tipo: 'Frenos',
            descripcion: 'Revisión pastillas — eje trasero 🔧',
            fecha: DateTime(2026, 11, 12),
            estado: 'Solucionado',
            fechaIngresoTaller: DateTime(2026, 11, 12),
            fechaResolucion: DateTime(2026, 11, 13),
            costoReparacion: 180000,
          ),
        ],
        drivers: [driver],
        routeStats: const [
          {
            'ruta': 'Puerto Coronel -> Chillán',
            'frecuencia': 5,
            'ingreso': 865258,
            'costo': 310000,
            'margen': 555258,
            'rentabilidad': 64.2,
          },
        ],
        vehicleStats: const [
          {
            'patente': 'JHBZ64',
            'km': 362,
            'viajes': 2,
            'litros': 140,
            'rendimiento': 2.58,
            'diasTaller': 2,
            'tasaDisponibilidad': 92.3,
            'gastoTallerReal': 180000,
            'desgasteTeorico': 45000,
          },
        ],
        history3Months: const [
          {
            'mesLabel': 'NOV 2026',
            'viajes': 2,
            'ingresosNetos': 1230786,
            'gastosNetos': 420000,
            'costosPersonal': 350000,
            'resultadoOperacional': 460786,
            'f29Empresa': null, // verifica protección null-safe CNT-024
            'flujoCajaReal': 467324,
          },
        ],
      );
      final text = _extractPdfText(bytes);

      expect(text, contains('INFORME FINANCIERO Y OPERACIONAL MENSUAL'));
      expect(text, contains('Transportes Patagónica Sur SpA'));
      expect(text, contains('77.654.321-K'));
      expect(text, contains('PRINCIPALES RUTAS POR FACTURACIÓN NETA'));
      expect(text, contains('Generado por HEIRLOG TMS'));
    });

    test('PDF 07: Cotización / Proforma de Servicio de Transporte', () async {
      final cot = CotizacionModel(
        id: 'COT-1',
        idEmpresa: 'emp_patagonia_test',
        origen: 'Puerto Lirquén',
        destino: 'Planta Horcones — Arauco',
        vehicleId: 'emp_patagonia_test_JHBZ64',
        vehiclePatente: 'JHBZ64',
        idChofer: driver.uid,
        nombreChofer: driver.nombre,
        numeroCotizacion: 'COT-2026-088',
        clienteNombre: 'Forestal Arauco S.A.',
        clienteRut: '85.805.200-9',
        clienteContacto: 'María González',
        kmPosicionamiento: 20,
        kmRuta: 160,
        tarifaPropuesta: 450000,
        precioDieselNeto: 920,
        peajes: 24000,
        viaticoManual: 10000,
        diasViaje: 1,
        margenObjetivo: 30,
        kmTotal: 180,
        litrosConsumidos: 72,
        combustibleNeto: 66240,
        combustibleBruto: 78826,
        comision: 45000,
        mantenimiento: 25000,
        costoFijoChofer: 22000,
        creditoIvaCombustible: 12586,
        recuperacionLey19764: 9000,
        ivaDebito: 85500,
        costoTotalReal: 192240,
        margenNetoReal: 257760,
        margenPorcentaje: 57.3,
        cpk: 1068,
        tarifaMinimaSugerida: 274628,
        idaYVuelta: true,
        creadoPor: 'adm_patagonia',
        createdAt: DateTime(2026, 11, 18),
      );
      final bytes = await CotizacionPdfService.generarProformaPdf(
        cotizacion: cot,
        config: tenantConfig,
        company: tenantCompany,
      );
      final text = _extractPdfText(bytes);

      expect(text, contains('COTIZACIÓN DE SERVICIO DE TRANSPORTE'));
      expect(text, contains('COT-2026-088'));
      expect(text, contains('Transportes Patagónica Sur SpA'));
      expect(text, contains('77.654.321-K'));
      expect(text, contains('Forestal Arauco S.A.'));
      expect(text, contains('\$535.500'));
    });

    test('PDF 08: Hoja de Vida de Mantenimiento (Tracto con neumáticos y Rampla sin odómetro)', () async {
      final tracto = VehicleModel(
        id: 'emp_patagonia_test_JHBZ64',
        idEmpresa: 'emp_patagonia_test',
        patente: 'JHBZ64',
        marca: 'Volvo',
        modelo: 'FH 540',
        tipoUnidad: 'tractocamion',
        currentOdometer: 185400,
      );
      final rampla = VehicleModel(
        id: 'emp_patagonia_test_RM8822',
        idEmpresa: 'emp_patagonia_test',
        patente: 'RM8822',
        tipoUnidad: 'semirremolque',
        subtipoRampla: 'Portacontenedor',
      );
      final ot = MantenimientoModel(
        id: 'OT-2026-001',
        idEmpresa: 'emp_patagonia_test',
        vehicleId: 'JHBZ64',
        vehicleDocId: tracto.id,
        tipoIntervencion: TipoIntervencionMantenimiento.preventiva,
        estadoOt: EstadoOrdenTrabajo.cerrada,
        modalidadTaller: ModalidadTallerMantenimiento.externo,
        proveedorTaller: 'Taller Diésel Bío-Bío',
        descripcion: 'Cambio aceite 15W40 y filtros — 185.000 km 🔧',
        repuestos: const [
          RepuestoMantenimientoItem(
            nombre: 'Aceite 15W40 Sintético',
            cantidad: 1,
            costoUnitario: 210000,
          ),
        ],
        costoManoObra: 95000,
        costoRepuestos: 210000,
        costoNeto: 256303,
        costoTotal: 305000,
        odometroRegistro: 185000,
        fechaIntervencion: DateTime(2026, 11, 10),
        creadoPor: 'adm_1',
        creadoAt: DateTime(2026, 11, 10),
      );

      final bytesTracto = await PdfGenerator.generateMantenimientoHojaVidaPdf(
        vehicle: tracto,
        mantenimientos: [ot],
        config: tenantConfig,
        company: tenantCompany,
        tires: [
          TirePositionRecord(
            posicion: 'D1-I',
            marcaMedida: 'Michelin 295/80R22.5',
            estadoCiclo: TirePositionRecord.estadoNuevo,
            recauchajesCount: 0,
            fechaPostura: DateTime(2026, 10, 1),
          ),
        ],
      );
      final textTracto = _extractPdfText(bytesTracto);
      expect(textTracto, contains('HOJA DE VIDA DE MANTENIMIENTO - JHBZ64'));
      expect(textTracto, contains('Transportes Patagónica Sur SpA'));
      expect(textTracto, contains('77.654.321-K'));
      expect(textTracto, contains('Michelin 295/80R22.5'));
      expect(textTracto, contains('\$305.000'));

      final bytesRampla = await PdfGenerator.generateMantenimientoHojaVidaPdf(
        vehicle: rampla,
        mantenimientos: const [],
        config: tenantConfig,
        company: tenantCompany,
      );
      final textRampla = _extractPdfText(bytesRampla);
      expect(textRampla, contains('HOJA DE VIDA DE MANTENIMIENTO - RM8822'));
      expect(textRampla, contains('SEMIRREMOLQUE / RAMPLA'));
      expect(textRampla, isNot(contains('Odómetro Actual')));
    });
  });

  group('Bloque 2E-2 — Guardas estáticas Spark y Kit Unificado', () {
    test('Todos los generadores usan HeirlogPdfKit, 0 Storage/Firestore en kit y 24 índices exactos', () {
      const pdfFiles = [
        'lib/core/utils/pdf_generator.dart',
        'lib/features/trips/domain/services/pdf_service.dart',
        'lib/features/admin/domain/services/cotizacion_pdf_service.dart',
        'lib/features/admin/presentation/widgets/monthly_report_exporter.dart',
      ];
      for (final path in pdfFiles) {
        final src = File(path).readAsStringSync();
        expect(src, contains('heirlog_pdf_kit.dart'), reason: '$path debe usar HeirlogPdfKit');
      }

      final kitSrc = File('lib/core/utils/heirlog_pdf_kit.dart').readAsStringSync();
      expect(kitSrc, isNot(contains('cloud_firestore')));
      expect(kitSrc, isNot(contains('firebase_storage')));
      expect(kitSrc, isNot(contains('.snapshots(')));

      final indexesJson =
          jsonDecode(File('firestore.indexes.json').readAsStringSync()) as Map<String, dynamic>;
      final indexes = indexesJson['indexes'] as List<dynamic>;
      expect(indexes.length, 24);
    });
  });
}
