import 'dart:typed_data';
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:intl/intl.dart';
import '../../features/admin/domain/models/company_config_model.dart';
import '../../features/admin/domain/models/liquidacion_model.dart';
import '../../features/auth/domain/models/company_model.dart';
import '../../features/auth/domain/models/user_model.dart';
import '../../features/trips/domain/models/trip_model.dart';
import '../constants/app_branding.dart';
import '../models/payment_record.dart';
import 'chilean_financial_calculator.dart';
import 'number_utils.dart';

class PdfGenerator {
  static pw.MemoryImage? _cachedLogo;
  static bool _logoLoadAttempted = false;

  static Future<pw.MemoryImage?> _tryLoadBrandLogo() async {
    if (_logoLoadAttempted) return _cachedLogo;
    _logoLoadAttempted = true;
    try {
      final data = await rootBundle.load(AppBranding.iconAsset);
      _cachedLogo = pw.MemoryImage(data.buffer.asUint8List());
    } catch (_) {
      _cachedLogo = null;
    }
    return _cachedLogo;
  }

  static String _resolveTenantName(CompanyConfigModel? config, CompanyModel? company) {
    if (config != null) return config.resolveEmisorRazonSocial(company);
    if (company != null && company.nombre.trim().isNotEmpty) return company.nombre.trim();
    return 'Empresa sin razón social configurada';
  }

  static String _resolveTenantRut(CompanyConfigModel? config, CompanyModel? company) {
    if (config != null) return config.resolveEmisorRut(company);
    if (company?.rut != null && company!.rut!.trim().isNotEmpty) return company.rut!.trim();
    return 'RUT no configurado';
  }

  static Future<Uint8List> generateLiquidacionPdf({
    required LiquidacionModel liquidacion,
    CompanyConfigModel? config,
    CompanyModel? company,
  }) async {
    final pdf = pw.Document();
    final brandLogo = await _tryLoadBrandLogo();
    final tenantName = _resolveTenantName(config, company);
    final tenantRut = _resolveTenantRut(config, company);
    final neto = liquidacion.effectiveMontoNeto;
    final iva = liquidacion.effectiveMontoIva;
    final bruto = neto + iva;
    final ivaPct = (liquidacion.effectiveTasaIva * 100).toStringAsFixed(0);
    final dateFmt = DateFormat('dd/MM/yyyy HH:mm');
    final dateOnlyFmt = DateFormat('dd/MM/yyyy');

    String formatSignedClp(double v) {
      final rounded = v.round();
      if (rounded == 0) return '\$0';
      if (rounded > 0) return '+${NumberUtils.formatClp(rounded)}';
      return NumberUtils.formatClp(rounded);
    }

    final detalle = liquidacion.detalleCruce ?? const <Map<String, dynamic>>[];
    final tableRows = <List<String>>[];
    if (detalle.isNotEmpty) {
      for (int i = 0; i < detalle.length; i++) {
        final item = detalle[i];
        final ziyuVal = (item['ziyuValue'] as num?)?.toDouble() ?? 0.0;
        final bitVal = (item['bitacoraValue'] as num?)?.toDouble() ?? 0.0;
        final diffVal = (item['diferencia'] as num?)?.toDouble() ?? (ziyuVal - bitVal);
        tableRows.add([
          '${i + 1}',
          (item['os'] ?? item['tripId'] ?? '-').toString(),
          (item['contenedor'] ?? '-').toString(),
          NumberUtils.formatClp(ziyuVal),
          NumberUtils.formatClp(bitVal),
          formatSignedClp(diffVal),
        ]);
      }
    } else {
      for (int i = 0; i < liquidacion.tripIds.length; i++) {
        tableRows.add([
          '${i + 1}',
          liquidacion.tripIds[i],
          '-',
          '-',
          '-',
          '\$0',
        ]);
      }
    }

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        footer: (context) => pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(
              'Página ${context.pageNumber} de ${context.pagesCount} | $tenantName (RUT $tenantRut)',
              style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey600),
            ),
            pw.Text(
              'Folio ${liquidacion.displayFolio} · Emitido ${dateFmt.format(DateTime.now())} · ${AppBranding.pdfBrandFooter}',
              style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey600),
            ),
          ],
        ),
        build: (context) => [
          // ENCABEZADO TENANT REAL + FOLIO
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              if (brandLogo != null) ...[
                pw.Container(
                  width: 38,
                  height: 38,
                  margin: const pw.EdgeInsets.only(right: 10),
                  child: pw.Image(brandLogo),
                ),
              ],
              pw.Expanded(
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      tenantName,
                      style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold),
                    ),
                    pw.SizedBox(height: 2),
                    pw.Text(
                      'RUT Emisor: $tenantRut',
                      style: const pw.TextStyle(fontSize: 9.5, color: PdfColors.grey700),
                    ),
                    pw.Text(
                      'Respaldo de Liquidación y Conciliación de Servicios',
                      style: const pw.TextStyle(fontSize: 9.5, color: PdfColors.grey700),
                    ),
                  ],
                ),
              ),
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: pw.BoxDecoration(
                  color: PdfColors.grey200,
                  border: pw.Border.all(color: PdfColors.grey500),
                  borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
                ),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text(
                      liquidacion.displayFolio,
                      style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 12),
                    ),
                    pw.SizedBox(height: 2),
                    pw.Text(
                      'Estado: ${liquidacion.estado.toUpperCase()}',
                      style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5),
                    ),
                  ],
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 14),

          // METADATOS DE LIQUIDACIÓN / FACTURA / NC
          pw.Container(
            padding: const pw.EdgeInsets.all(10),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: PdfColors.grey400),
              borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
            ),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        'Referencia / OS: ${liquidacion.referencia ?? liquidacion.displayFolio}',
                        style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9.5),
                      ),
                      pw.SizedBox(height: 3),
                      pw.Text(
                        'Fecha Emisión: ${dateFmt.format(liquidacion.fechaCreacion)}',
                        style: const pw.TextStyle(fontSize: 9),
                      ),
                      pw.SizedBox(height: 3),
                      pw.Text(
                        'Viajes Consolidados: ${liquidacion.viajesCount}',
                        style: const pw.TextStyle(fontSize: 9),
                      ),
                    ],
                  ),
                ),
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        'Factura SII: ${liquidacion.nroFactura ?? 'Pendiente de emisión'}',
                        style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9.5),
                      ),
                      if (liquidacion.fechaPago != null) ...[
                        pw.SizedBox(height: 3),
                        pw.Text(
                          'Fecha Pago: ${dateOnlyFmt.format(liquidacion.fechaPago!)}',
                          style: const pw.TextStyle(fontSize: 9),
                        ),
                      ],
                      if (liquidacion.folioNotaCredito != null) ...[
                        pw.SizedBox(height: 3),
                        pw.Text(
                          'Nota de Crédito (DTE 61): N° ${liquidacion.folioNotaCredito}',
                          style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: PdfColors.red800),
                        ),
                      ],
                      if (liquidacion.motivoAnulacion != null) ...[
                        pw.SizedBox(height: 3),
                        pw.Text(
                          'Motivo Anulación: ${liquidacion.motivoAnulacion}',
                          style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.red800),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 14),

          // TABLA MULTIPÁGINA DE VIAJES CONCILIADOS
          pw.Text(
            'Detalle de Viajes Conciliados (Base Neta)',
            style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold),
          ),
          pw.SizedBox(height: 6),
          pw.TableHelper.fromTextArray(
            context: context,
            headers: const ['#', 'OS / Ref.', 'Contenedor', 'Valor Ziyu', 'Valor TMS', 'Dif. (Ziyu-TMS)'],
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5),
            headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
            cellStyle: const pw.TextStyle(fontSize: 8),
            cellAlignments: {
              0: pw.Alignment.center,
              1: pw.Alignment.centerLeft,
              2: pw.Alignment.centerLeft,
              3: pw.Alignment.centerRight,
              4: pw.Alignment.centerRight,
              5: pw.Alignment.centerRight,
            },
            columnWidths: {
              0: const pw.FixedColumnWidth(26),
              1: const pw.FlexColumnWidth(2.0),
              2: const pw.FlexColumnWidth(1.8),
              3: const pw.FixedColumnWidth(72),
              4: const pw.FixedColumnWidth(72),
              5: const pw.FixedColumnWidth(72),
            },
            data: tableRows,
          ),
          pw.SizedBox(height: 16),

          // RESUMEN CUADRADO NETO + IVA = TOTAL BRUTO
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Container(
              width: 240,
              padding: const pw.EdgeInsets.all(10),
              decoration: pw.BoxDecoration(
                color: PdfColors.grey100,
                border: pw.Border.all(color: PdfColors.grey600),
                borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
              ),
              child: pw.Column(
                children: [
                  _buildRow('Monto Neto', neto, showZero: true),
                  _buildRow('IVA ($ivaPct%)', iva, showZero: true),
                  pw.Divider(color: PdfColors.black),
                  _buildRow('TOTAL BRUTO', bruto, isBold: true, showZero: true),
                ],
              ),
            ),
          ),
        ],
      ),
    );

    return pdf.save();
  }

  static Future<Uint8List> generateLiquidacionSueldo({
    required UserModel driver,
    required Map<String, dynamic> payslipData,
    required DateTime period,
    CompanyConfigModel? config,
    CompanyModel? company,
  }) async {
    final pdf = pw.Document();

    double numVal(String key) => (payslipData[key] as num?)?.toDouble() ?? 0.0;

    final sueldoBase = numVal('Sueldo Base');
    final comisiones = numVal('Comisiones');
    final gratificacion = numVal('Gratificación Legal');
    final totalImponible = numVal('Total Imponible');
    final colacion = numVal('Colación (No Imponible)');
    final movilizacion = numVal('Movilización (No Imponible)');
    final viaticosPagados = payslipData.containsKey('Viáticos pagados en el período')
        ? numVal('Viáticos pagados en el período')
        : numVal('Viáticos (No Imponible)');
    final totalHaberes = numVal('Total Haberes');

    final afp = numVal('AFP');
    final tasaAfp = (payslipData['Tasa AFP (%)'] as num?)?.toDouble() ?? (driver.tasaAFP ?? 10.58);
    final salud = numVal('Salud');
    final tasaSalud = (payslipData['Tasa Salud (%)'] as num?)?.toDouble() ?? (driver.tasaSalud ?? 7.0);
    final cesantia = numVal('Seguro Cesantía (Trabajador)');
    final esPlazoFijo = payslipData['Es Plazo Fijo'] == true ||
        ChileanFinancialCalculator.isPlazoFijoContract(driver.tipoContrato);
    final tasaAfc = (payslipData['Tasa AFC Trabajador (%)'] as num?)?.toDouble() ??
        (esPlazoFijo ? 0.0 : 0.6);
    final descuentosSobreFijo = numVal('Descuentos Sobre Fijo');
    final descuentosSobreVariable = numVal('Descuentos Sobre Variable');
    final viaticosTransferidos = numVal('Viáticos ya transferidos');
    final leyesAsumidas = numVal('Leyes Asumidas Empleador');
    final totalDescuentos = numVal('Total Descuentos');
    final liquido = numVal('Sueldo Líquido');
    final saldoPendiente = numVal('Saldo Viáticos Pendiente');

    final monthStr = DateFormat('MMMM yyyy', 'es_CL').format(period).toUpperCase();
    final tenantName = _resolveTenantName(config, company);
    final tenantRut = _resolveTenantRut(config, company);

    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(36),
        build: (pw.Context context) {
          return pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              // BANNER OBLIGATORIO DECISIÓN #1 (`CNT-019`)
              pw.Container(
                width: double.infinity,
                padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: pw.BoxDecoration(
                  color: PdfColors.amber50,
                  border: pw.Border.all(color: PdfColors.amber700),
                  borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
                ),
                child: pw.Text(
                  ChileanFinancialCalculator.preLiquidacionBanner.replaceAll('—', '-'),
                  style: pw.TextStyle(
                    fontSize: 8.5,
                    fontWeight: pw.FontWeight.bold,
                    color: PdfColors.amber900,
                  ),
                  textAlign: pw.TextAlign.center,
                ),
              ),
              pw.SizedBox(height: 14),

              // HEADER CON RAZÓN SOCIAL Y RUT REAL DEL TENANT
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text(
                          tenantName,
                          style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold),
                        ),
                        pw.SizedBox(height: 2),
                        pw.Text(
                          'RUT Empleador: $tenantRut',
                          style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700),
                        ),
                        pw.Text(
                          'Pre-Liquidación / Estimador de Costo Laboral (Uso Interno)',
                          style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700),
                        ),
                      ],
                    ),
                  ),
                  pw.Container(
                    padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: const pw.BoxDecoration(
                      color: PdfColors.grey200,
                      borderRadius: pw.BorderRadius.all(pw.Radius.circular(4)),
                    ),
                    child: pw.Text('Período: $monthStr', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10)),
                  ),
                ],
              ),
              pw.SizedBox(height: 16),

              // EMPLOYEE INFO
              pw.Container(
                padding: const pw.EdgeInsets.all(10),
                decoration: pw.BoxDecoration(
                  border: pw.Border.all(color: PdfColors.grey400),
                  borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
                ),
                child: pw.Row(
                  children: [
                    pw.Expanded(
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Text('Trabajador: ${driver.nombre}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10)),
                          pw.SizedBox(height: 3),
                          pw.Text('RUT: ${driver.rut ?? 'Sin RUT'}', style: const pw.TextStyle(fontSize: 9.5)),
                        ],
                      ),
                    ),
                    pw.Expanded(
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Text('Cargo: Conductor Profesional', style: const pw.TextStyle(fontSize: 9.5)),
                          pw.SizedBox(height: 3),
                          pw.Text(
                            'Contrato: ${driver.tipoContrato ?? 'Indefinido'} · Base Legal: Total Imponible',
                            style: const pw.TextStyle(fontSize: 9.5),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              pw.SizedBox(height: 16),

              // DETAILS TABLE
              pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  // HABERES
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Container(
                          width: double.infinity,
                          padding: const pw.EdgeInsets.symmetric(vertical: 5, horizontal: 8),
                          color: PdfColors.grey300,
                          child: pw.Text('HABERES', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10)),
                        ),
                        pw.SizedBox(height: 6),
                        _buildRow('Sueldo Base (Imponible Fijo)', sueldoBase, showZero: true),
                        _buildRow('Comisiones por Viajes (Variable)', comisiones, showZero: true),
                        _buildRow('Gratificación Legal', gratificacion, showZero: true),
                        pw.Divider(color: PdfColors.grey400),
                        _buildRow('Total Imponible (Base Legal)', totalImponible, isBold: true, showZero: true),
                        pw.SizedBox(height: 8),
                        _buildRow('Colación (No Imponible)', colacion),
                        _buildRow('Movilización (No Imponible)', movilizacion),
                        _buildRow('(+) Viáticos pagados en el período', viaticosPagados, showZero: true),
                        if (leyesAsumidas > 0)
                          _buildRow('(+) Leyes sociales asumidas empleador', leyesAsumidas),
                      ],
                    ),
                  ),
                  pw.SizedBox(width: 18),

                  // DESCUENTOS
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Container(
                          width: double.infinity,
                          padding: const pw.EdgeInsets.symmetric(vertical: 5, horizontal: 8),
                          color: PdfColors.grey300,
                          child: pw.Text('DESCUENTOS Y ANTICIPOS', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10)),
                        ),
                        pw.SizedBox(height: 6),
                        _buildRow('AFP (${tasaAfp.toStringAsFixed(2)}%)', afp, showZero: true),
                        _buildRow('Salud (${tasaSalud.toStringAsFixed(2)}%)', salud, showZero: true),
                        _buildRow(
                          esPlazoFijo
                              ? 'Seguro Cesantía (0% - Plazo Fijo)'
                              : 'Seguro Cesantía (${tasaAfc.toStringAsFixed(1)}%)',
                          cesantia,
                          showZero: true,
                        ),
                        if (descuentosSobreFijo > 0 || descuentosSobreVariable > 0) ...[
                          pw.SizedBox(height: 4),
                          pw.Text(
                            'Desglose base legal: Fijo ${NumberUtils.formatClp(descuentosSobreFijo)} · Variable ${NumberUtils.formatClp(descuentosSobreVariable)}',
                            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
                          ),
                        ],
                        pw.Divider(color: PdfColors.grey400),
                        _buildRow('(-) Viáticos ya transferidos', viaticosTransferidos, showZero: true),
                      ],
                    ),
                  ),
                ],
              ),
              pw.SizedBox(height: 14),
              pw.Divider(color: PdfColors.black, thickness: 1.2),
              pw.SizedBox(height: 6),

              // TOTALS
              pw.Row(
                children: [
                  pw.Expanded(
                    child: _buildRow(
                      'TOTAL HABERES',
                      totalHaberes + leyesAsumidas,
                      isBold: true,
                      showZero: true,
                    ),
                  ),
                  pw.SizedBox(width: 18),
                  pw.Expanded(
                    child: _buildRow(
                      'TOTAL DESCUENTOS',
                      totalDescuentos,
                      isBold: true,
                      showZero: true,
                    ),
                  ),
                ],
              ),

              pw.SizedBox(height: 18),
              pw.Align(
                alignment: pw.Alignment.centerRight,
                child: pw.Container(
                  padding: const pw.EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  decoration: pw.BoxDecoration(
                    color: PdfColors.grey200,
                    border: pw.Border.all(color: PdfColors.black),
                    borderRadius: const pw.BorderRadius.all(pw.Radius.circular(8)),
                  ),
                  child: pw.Row(
                    mainAxisSize: pw.MainAxisSize.min,
                    children: [
                      pw.Text('LÍQUIDO A TRANSFERIR (SUELDO): ', style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold)),
                      pw.SizedBox(width: 12),
                      pw.Text(NumberUtils.formatClp(liquido), style: pw.TextStyle(fontSize: 17, fontWeight: pw.FontWeight.bold)),
                    ],
                  ),
                ),
              ),
              pw.SizedBox(height: 12),

              // LÍNEA INFORMATIVA VIÁTICOS PENDIENTES (`CNT-015`)
              pw.Container(
                width: double.infinity,
                padding: const pw.EdgeInsets.all(8),
                decoration: pw.BoxDecoration(
                  color: PdfColors.grey100,
                  border: pw.Border.all(color: PdfColors.grey400),
                  borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
                ),
                child: pw.Text(
                  'Nota informativa (no suma ni resta al líquido): Saldo de viáticos pendiente por cobrar en próximo ciclo: ${NumberUtils.formatClp(saldoPendiente)}.',
                  style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey800),
                ),
              ),

              pw.Spacer(),

              // SIGNATURES
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
                children: [
                  pw.Column(
                    children: [
                      pw.Container(width: 160, height: 1, color: PdfColors.black),
                      pw.SizedBox(height: 6),
                      pw.Text(tenantName, style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold)),
                      pw.Text('RUT: $tenantRut', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
                    ],
                  ),
                  pw.Column(
                    children: [
                      pw.Container(width: 160, height: 1, color: PdfColors.black),
                      pw.SizedBox(height: 6),
                      pw.Text(driver.nombre, style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold)),
                      pw.Text('RUT: ${driver.rut ?? 'Sin RUT'} · Revisión interna', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
                    ],
                  ),
                ],
              ),
              pw.SizedBox(height: 10),
              pw.Center(
                child: pw.Text(
                  '$tenantName (RUT $tenantRut) · ${AppBranding.pdfBrandFooter}',
                  style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey600),
                ),
              ),
            ],
          );
        },
      ),
    );

    return pdf.save();
  }

  static pw.Widget _buildRow(
    String label,
    double amount, {
    bool isBold = false,
    bool showZero = false,
  }) {
    if (amount.round() == 0 && !isBold && !showZero) return pw.SizedBox();

    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 3),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Expanded(
            child: pw.Text(
              label,
              style: pw.TextStyle(fontSize: 9.5, fontWeight: isBold ? pw.FontWeight.bold : pw.FontWeight.normal),
            ),
          ),
          pw.SizedBox(width: 8),
          pw.Text(
            NumberUtils.formatClp(amount),
            style: pw.TextStyle(fontSize: 9.5, fontWeight: isBold ? pw.FontWeight.bold : pw.FontWeight.normal),
          ),
        ],
      ),
    );
  }

  static Future<Uint8List> generateDriverMonthlyReport({
    required UserModel driver,
    required DateTime period,
    required List<TripModel> trips,
    required double viaticos,
    required double comision,
    required double totalFacturacion,
    required int totalKm,
    required Map<String, double> facturacionPorCliente,
    CompanyConfigModel? config,
    CompanyModel? company,
  }) async {
    final pdf = pw.Document();
    final monthStr = DateFormat('MMMM yyyy', 'es_CL').format(period).toUpperCase();
    final tenantName = _resolveTenantName(config, company);
    final tenantRut = _resolveTenantRut(config, company);

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.all(36),
        build: (pw.Context context) {
          return [
            // HEADER
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(tenantName, style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold)),
                    pw.Text('RUT: $tenantRut · Reporte Mensual de Operaciones', style: const pw.TextStyle(fontSize: 11, color: PdfColors.grey700)),
                  ],
                ),
                pw.Container(
                  padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: const pw.BoxDecoration(
                    color: PdfColors.grey200,
                    borderRadius: pw.BorderRadius.all(pw.Radius.circular(4)),
                  ),
                  child: pw.Text('Período: $monthStr', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
                ),
              ],
            ),
            pw.SizedBox(height: 20),

            // CONDUCTOR INFO
            pw.Container(
              padding: const pw.EdgeInsets.all(12),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(color: PdfColors.grey400),
                borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
              ),
              child: pw.Row(
                children: [
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text('Conductor: ${driver.nombre}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
                        pw.SizedBox(height: 4),
                        pw.Text('RUT: ${driver.rut ?? 'Sin RUT'}'),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            pw.SizedBox(height: 20),

            // RESUMEN KPI
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                _buildKpiCard('Viajes Realizados', '${trips.where((t) => t.isRealizadoOperativo).length}'),
                _buildKpiCard('Total KM', '$totalKm km'),
                _buildKpiCard('Facturación Atribuible', NumberUtils.formatClp(totalFacturacion)),
              ],
            ),
            pw.SizedBox(height: 14),

            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                _buildKpiCard('Comisión Estimada', NumberUtils.formatClp(comision), color: PdfColors.orange100),
                _buildKpiCard('Viáticos Devengados', NumberUtils.formatClp(viaticos), color: PdfColors.green100),
              ],
            ),
            pw.SizedBox(height: 20),

            // DESGLOSE POR CLIENTE
            if (facturacionPorCliente.isNotEmpty) ...[
              pw.Text('Desglose por Cliente', style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
              pw.SizedBox(height: 8),
              pw.TableHelper.fromTextArray(
                context: context,
                headers: ['Cliente', 'Monto Facturado'],
                headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
                data: facturacionPorCliente.entries.map((e) => [e.key, NumberUtils.formatClp(e.value)]).toList(),
              ),
              pw.SizedBox(height: 20),
            ],

            // DETALLE DE VIAJES
            pw.Text('Detalle de Viajes', style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
            pw.SizedBox(height: 8),
            pw.TableHelper.fromTextArray(
              context: context,
              headers: ['Fecha', 'Guía', 'Destino', 'Contenedor', 'KM', 'Cliente', 'Tipo / Estado', 'Valor'],
              headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9.5),
              cellStyle: const pw.TextStyle(fontSize: 9),
              data: trips.map((t) {
                final isNoRevenue = !t.isRealizadoOperativo;
                final share = ChileanFinancialCalculator.resolveDriverTripShare(t, driver.uid);
                final tipoDesc = !t.isOperativo
                    ? (t.isRetiroAnticipado ? 'Retiro Anticipado' : (t.isMantenimiento ? 'Mantenimiento' : 'Traslado'))
                    : (isNoRevenue ? '${t.billingType} (${t.status})' : t.billingType);
                final kmDriver = ChileanFinancialCalculator.resolveDriverTripKm(t, driver.uid);
                final amount = isNoRevenue ? 0.0 : (t.value + (t.extraCostos ?? 0) + (t.sobreEstadia ?? 0)) * share;
                return [
                  '${t.startDate.day}/${t.startDate.month}/${t.startDate.year}',
                  t.guideNumber ?? '-',
                  t.destination,
                  t.containerNumber ?? '-',
                  '${kmDriver.round()}',
                  isNoRevenue && t.client.isEmpty ? 'Operación Interna' : t.client,
                  tipoDesc,
                  NumberUtils.formatClp(amount),
                ];
              }).toList(),
            ),
            pw.SizedBox(height: 20),

            pw.Center(
              child: pw.Text(
                '$tenantName · RUT $tenantRut · Reporte interno de operaciones · ${AppBranding.pdfBrandFooter}',
                style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700),
              ),
            ),
          ];
        },
      ),
    );

    return pdf.save();
  }

  /// Genera el **Vale de Caja / Comprobante de Pago en Efectivo (`VE-AAAA-NNNN`)** en formato 24h (`2.4`).
  /// Incluye sello digital cuando está `CONFIRMADO_APK` o bloque de firma/RUT y motivo cuando es contingencia física.
  static Future<Uint8List> generateValeCajaEfectivoPdf({
    required String folioEfectivo,
    required double monto,
    required String concepto,
    required DateTime fechaPago,
    required String pagadorNombre,
    required String receptorNombre,
    String? receptorRut,
    String? hashVerificacion,
    String? estadoConformidad,
    DateTime? confirmadoAt,
    String? motivoContingencia,
    String? observacion,
    CompanyConfigModel? config,
    CompanyModel? company,
  }) async {
    final pdf = pw.Document();
    final brandLogo = await _tryLoadBrandLogo();
    final tenantName = _resolveTenantName(config, company);
    final tenantRut = _resolveTenantRut(config, company);
    final dt24Fmt = DateFormat('dd/MM/yyyy HH:mm');
    final dateFmt = DateFormat('dd/MM/yyyy');

    final isApk = estadoConformidad == PaymentRecord.conformidadConfirmadoApk;
    final isFisico = estadoConformidad == PaymentRecord.conformidadConfirmadoFisico;
    final statusLabel = isApk
        ? 'CONFIRMADO DIGITALMENTE EN APK'
        : (isFisico ? 'CONFIRMADO POR CONTINGENCIA FISICA' : 'ENTREGADO - PENDIENTE DE CONFIRMACION');

    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(36),
        build: (pw.Context ctx) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Row(
                  children: [
                    if (brandLogo != null) ...[
                      pw.Image(brandLogo, width: 34, height: 34),
                      pw.SizedBox(width: 10),
                    ],
                    pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text(tenantName, style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
                        pw.Text('RUT: $tenantRut', style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700)),
                      ],
                    ),
                  ],
                ),
                pw.Container(
                  padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: pw.BoxDecoration(
                    border: pw.Border.all(color: PdfColors.grey800, width: 1.2),
                    borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
                  ),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.end,
                    children: [
                      pw.Text('VALE DE CAJA EFECTIVO', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold)),
                      pw.Text(folioEfectivo, style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
                    ],
                  ),
                ),
              ],
            ),
            pw.SizedBox(height: 18),
            pw.Container(
              width: double.infinity,
              padding: const pw.EdgeInsets.all(14),
              decoration: const pw.BoxDecoration(
                color: PdfColors.grey100,
                borderRadius: pw.BorderRadius.all(pw.Radius.circular(8)),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text('MONTO ENTREGADO EN EFECTIVO:', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
                      pw.Text(NumberUtils.formatClp(monto), style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold)),
                    ],
                  ),
                  pw.SizedBox(height: 8),
                  pw.Text('Concepto: $concepto', style: const pw.TextStyle(fontSize: 11)),
                  pw.SizedBox(height: 4),
                  pw.Text('Fecha de entrega: ${dateFmt.format(fechaPago)}', style: const pw.TextStyle(fontSize: 10.5)),
                  pw.SizedBox(height: 4),
                  pw.Text('Pagador (Empresa): $pagadorNombre', style: const pw.TextStyle(fontSize: 10.5)),
                  pw.SizedBox(height: 4),
                  pw.Text(
                    'Receptor (Beneficiario): $receptorNombre${receptorRut != null && receptorRut.trim().isNotEmpty ? ' · RUT $receptorRut' : ''}',
                    style: pw.TextStyle(fontSize: 10.5, fontWeight: pw.FontWeight.bold),
                  ),
                  if (observacion != null && observacion.trim().isNotEmpty) ...[
                    pw.SizedBox(height: 4),
                    pw.Text('Observación: ${observacion.trim()}', style: const pw.TextStyle(fontSize: 10)),
                  ],
                ],
              ),
            ),
            pw.SizedBox(height: 16),
            pw.Container(
              width: double.infinity,
              padding: const pw.EdgeInsets.all(12),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(color: PdfColors.grey500),
                borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text('ESTADO DE DOBLE CONFORMIDAD: $statusLabel',
                      style: pw.TextStyle(fontSize: 10.5, fontWeight: pw.FontWeight.bold)),
                  if (hashVerificacion != null && hashVerificacion.isNotEmpty) ...[
                    pw.SizedBox(height: 4),
                    pw.Text('Código de verificación (SHA-256): $hashVerificacion',
                        style: const pw.TextStyle(fontSize: 9.5, color: PdfColors.grey800)),
                  ],
                  if (confirmadoAt != null) ...[
                    pw.SizedBox(height: 4),
                    pw.Text('Confirmado el: ${dt24Fmt.format(confirmadoAt)}',
                        style: const pw.TextStyle(fontSize: 10)),
                  ],
                  if (motivoContingencia != null && motivoContingencia.trim().isNotEmpty) ...[
                    pw.SizedBox(height: 4),
                    pw.Text('Motivo contingencia física: ${motivoContingencia.trim()}',
                        style: const pw.TextStyle(fontSize: 10)),
                  ],
                ],
              ),
            ),
            pw.SizedBox(height: 42),
            if (!isApk)
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
                children: [
                  pw.Column(
                    children: [
                      pw.Container(width: 190, height: 1, color: PdfColors.grey700),
                      pw.SizedBox(height: 6),
                      pw.Text('Firma Pagador ($pagadorNombre)', style: const pw.TextStyle(fontSize: 9.5)),
                    ],
                  ),
                  pw.Column(
                    children: [
                      pw.Container(width: 190, height: 1, color: PdfColors.grey700),
                      pw.SizedBox(height: 6),
                      pw.Text('Firma y RUT Receptor ($receptorNombre)', style: const pw.TextStyle(fontSize: 9.5)),
                    ],
                  ),
                ],
              ),
            pw.Spacer(),
            pw.Center(
              child: pw.Text(
                '$tenantName · RUT $tenantRut · Folio $folioEfectivo · ${AppBranding.pdfBrandFooter}',
                style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey700),
              ),
            ),
          ],
        ),
      ),
    );

    return pdf.save();
  }

  static pw.Widget _buildKpiCard(String title, String value, {PdfColor color = PdfColors.grey200}) {
    return pw.Expanded(
      child: pw.Container(
        margin: const pw.EdgeInsets.symmetric(horizontal: 4),
        padding: const pw.EdgeInsets.all(12),
        decoration: pw.BoxDecoration(
          color: color,
          borderRadius: const pw.BorderRadius.all(pw.Radius.circular(8)),
        ),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(title, style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700)),
            pw.SizedBox(height: 4),
            pw.Text(value, style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
          ],
        ),
      ),
    );
  }
}
