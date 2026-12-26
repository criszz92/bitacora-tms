import 'dart:typed_data';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../../features/admin/domain/models/company_config_model.dart';
import '../../features/admin/domain/models/liquidacion_model.dart';
import '../../features/admin/domain/models/mantenimiento_model.dart';
import '../../features/admin/domain/services/mantenimiento_engine_service.dart';
import '../../features/auth/domain/models/company_model.dart';
import '../../features/auth/domain/models/user_model.dart';
import '../../features/trips/domain/models/trip_model.dart';
import '../../features/trips/domain/models/vehicle_model.dart';
import '../models/payment_record.dart';
import 'chilean_financial_calculator.dart';
import 'heirlog_pdf_kit.dart';
import 'number_utils.dart';

/// Generador centralizado de la Suite PDF Corporativa de HEIRLOG TMS (`2E-2`).
///
/// Todos los documentos comparten [HeirlogPdfKit] (diseño limpio sobre fondo blanco,
/// acento naranjo HEIRLOG `#EA580C`, totales en esmeralda `#059669`, íconos SVG puros
/// y sanitización Latin-1 100% compatible con Helvetica).
class PdfGenerator {
  /// **PDF 04 — Respaldo de Liquidación y Conciliación de Servicios (Ziyu / Mandante).**
  static Future<Uint8List> generateLiquidacionPdf({
    required LiquidacionModel liquidacion,
    CompanyConfigModel? config,
    CompanyModel? company,
  }) async {
    final pdf = pw.Document();
    final tenantName = HeirlogPdfKit.resolveTenantName(config, company);
    final tenantRut = HeirlogPdfKit.resolveTenantRut(config, company);
    final neto = liquidacion.effectiveMontoNeto;
    final iva = liquidacion.effectiveMontoIva;
    final bruto = neto + iva;
    final ivaPct = (liquidacion.effectiveTasaIva * 100).toStringAsFixed(0);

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
        final diffVal =
            (item['diferencia'] as num?)?.toDouble() ?? (ziyuVal - bitVal);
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

    final metaRows = <List<HeirlogPdfMetaField>>[
      [
        HeirlogPdfMetaField(label: 'EMPLEADOR / EMISOR', value: tenantName),
        HeirlogPdfMetaField(label: 'RUT', value: tenantRut),
      ],
      [
        HeirlogPdfMetaField(
          label: 'REFERENCIA / OS',
          value: liquidacion.referencia ?? liquidacion.displayFolio,
        ),
        HeirlogPdfMetaField(
          label: 'FACTURA SII',
          value: liquidacion.nroFactura ?? 'Pendiente de emisión',
        ),
      ],
      if (liquidacion.folioNotaCredito != null ||
          liquidacion.motivoAnulacion != null)
        [
          HeirlogPdfMetaField(
            label: 'NOTA DE CRÉDITO (DTE 61)',
            value: liquidacion.folioNotaCredito != null
                ? 'N° ${liquidacion.folioNotaCredito}'
                : '-',
            valueColor: HeirlogPdfKit.danger,
          ),
          HeirlogPdfMetaField(
            label: 'MOTIVO ANULACIÓN',
            value: liquidacion.motivoAnulacion ?? '-',
            boldValue: false,
            valueColor: HeirlogPdfKit.danger,
          ),
        ],
    ];

    final ribbon = <HeirlogPdfMetaField>[
      HeirlogPdfMetaField(
        label: 'Fecha Emisión',
        value: HeirlogPdfKit.formatDateTime24(liquidacion.fechaCreacion),
      ),
      HeirlogPdfMetaField(
        label: 'Viajes Consolidados',
        value: '${liquidacion.viajesCount}',
      ),
      HeirlogPdfMetaField(
        label: 'Estado',
        value: liquidacion.estado.toUpperCase(),
      ),
      if (liquidacion.fechaPago != null)
        HeirlogPdfMetaField(
          label: 'Fecha Pago',
          value: HeirlogPdfKit.formatDate(liquidacion.fechaPago!),
        ),
    ];

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        footer: (context) => HeirlogPdfKit.footer(
          context,
          tenantName: tenantName,
          tenantRut: tenantRut,
          extraTag: 'Folio ${liquidacion.displayFolio}',
        ),
        build: (context) => [
          HeirlogPdfKit.header(
            title: 'Respaldo de Liquidación de Servicios',
            subtitle: 'Conciliación Operativa y Cuadratura Tributaria (Base Neta)',
            brandSubtitle: 'TMS · FACTURACIÓN',
            badgeLabel: 'FOLIO',
            badgeValue: liquidacion.displayFolio,
            badgeStatus: liquidacion.estado,
            badgeColor: liquidacion.estado.toLowerCase() == 'pagada'
                ? HeirlogPdfKit.emerald
                : HeirlogPdfKit.orange,
          ),

          HeirlogPdfKit.metadataBox(rows: metaRows, ribbonFields: ribbon),

          pw.SizedBox(height: 12),

          HeirlogPdfKit.totalHighlightBanner(
            label: 'Total Bruto Liquidación',
            amountText: NumberUtils.formatClp(bruto),
            subtitle:
                'Monto Neto ${NumberUtils.formatClp(neto)} + IVA ($ivaPct%) ${NumberUtils.formatClp(iva)}',
          ),

          pw.SizedBox(height: 14),

          HeirlogPdfKit.sectionTitle('Detalle de Viajes Conciliados (Base Neta)'),

          HeirlogPdfKit.cleanTable(
            context: context,
            headers: const [
              '#',
              'OS / Ref.',
              'Contenedor',
              'Valor Proforma',
              'Valor TMS',
              'Dif.',
            ],
            rows: tableRows,
            columnWidths: const {
              0: pw.FixedColumnWidth(24),
              1: pw.FlexColumnWidth(2.0),
              2: pw.FlexColumnWidth(1.8),
              3: pw.FixedColumnWidth(72),
              4: pw.FixedColumnWidth(72),
              5: pw.FixedColumnWidth(68),
            },
            cellAlignments: const {
              0: pw.Alignment.center,
              1: pw.Alignment.centerLeft,
              2: pw.Alignment.centerLeft,
              3: pw.Alignment.centerRight,
              4: pw.Alignment.centerRight,
              5: pw.Alignment.centerRight,
            },
          ),

          pw.SizedBox(height: 14),

          HeirlogPdfKit.dottedSummaryBox(
            title: 'Cuadratura Tributaria de Liquidación',
            lines: [
              HeirlogPdfSummaryLine(
                label: 'Monto Neto Servicios',
                value: NumberUtils.formatClp(neto),
              ),
              HeirlogPdfSummaryLine(
                label: 'IVA ($ivaPct%)',
                value: NumberUtils.formatClp(iva),
              ),
              HeirlogPdfSummaryLine(
                label: 'TOTAL BRUTO LIQUIDACIÓN',
                value: NumberUtils.formatClp(bruto),
                isBold: true,
                dividerAbove: true,
                valueColor: HeirlogPdfKit.emerald,
              ),
            ],
          ),
        ],
      ),
    );

    return pdf.save();
  }

  /// **PDF 03 — Pre-Liquidación Mensual de Conductor (Tarjetas KPI 2×2 + Lista Guía Punteada).**
  /// Mantiene rigor contable/laboral (`CNT-019`, `CNT-015`) con datos dinámicos multi-tenant.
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
    final tasaAfp =
        (payslipData['Tasa AFP (%)'] as num?)?.toDouble() ?? (driver.tasaAFP ?? 10.58);
    final salud = numVal('Salud');
    final tasaSalud =
        (payslipData['Tasa Salud (%)'] as num?)?.toDouble() ?? (driver.tasaSalud ?? 7.0);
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

    final monthStr = HeirlogPdfKit.formatMonthYearEs(period);
    final tenantName = HeirlogPdfKit.resolveTenantName(config, company);
    final tenantRut = HeirlogPdfKit.resolveTenantRut(config, company);

    final summaryLines = <HeirlogPdfSummaryLine>[
      HeirlogPdfSummaryLine(
        label: 'Sueldo Base (Imponible Fijo)',
        value: NumberUtils.formatClp(sueldoBase),
      ),
      HeirlogPdfSummaryLine(
        label: 'Comisiones por Viajes (Imponible Variable)',
        value: NumberUtils.formatClp(comisiones),
      ),
      HeirlogPdfSummaryLine(
        label: 'Gratificación Legal',
        value: NumberUtils.formatClp(gratificacion),
      ),
      HeirlogPdfSummaryLine(
        label: 'Total Imponible (Base Legal)',
        value: NumberUtils.formatClp(totalImponible),
        isBold: true,
        dividerAbove: true,
      ),
      if (colacion.round() != 0)
        HeirlogPdfSummaryLine(
          label: 'Colación (No Imponible)',
          value: NumberUtils.formatClp(colacion),
          isSubItem: true,
        ),
      if (movilizacion.round() != 0)
        HeirlogPdfSummaryLine(
          label: 'Movilización (No Imponible)',
          value: NumberUtils.formatClp(movilizacion),
          isSubItem: true,
        ),
      HeirlogPdfSummaryLine(
        label: '(+) Viáticos Art. 41 CT (No Imponibles)',
        value: NumberUtils.formatClp(viaticosPagados),
        isSubItem: true,
      ),
      if (leyesAsumidas.round() != 0)
        HeirlogPdfSummaryLine(
          label: '(+) Leyes Sociales Asumidas Empleador',
          value: NumberUtils.formatClp(leyesAsumidas),
          isSubItem: true,
        ),
      HeirlogPdfSummaryLine(
        label: 'TOTAL HABERES',
        value: NumberUtils.formatClp(totalHaberes + leyesAsumidas),
        isBold: true,
        dividerAbove: true,
      ),
      HeirlogPdfSummaryLine(
        label: '(-) AFP (${tasaAfp.toStringAsFixed(2)}%)',
        value: NumberUtils.formatClp(-afp),
        isSubItem: true,
      ),
      HeirlogPdfSummaryLine(
        label: '(-) Salud (${tasaSalud.toStringAsFixed(2)}%)',
        value: NumberUtils.formatClp(-salud),
        isSubItem: true,
      ),
      HeirlogPdfSummaryLine(
        label: esPlazoFijo
            ? '(-) Seguro Cesantía (0% - Plazo Fijo)'
            : '(-) Seguro Cesantía (${tasaAfc.toStringAsFixed(1)}%)',
        value: NumberUtils.formatClp(-cesantia),
        isSubItem: true,
      ),
      HeirlogPdfSummaryLine(
        label: '(-) Viáticos ya transferidos en el período',
        value: NumberUtils.formatClp(-viaticosTransferidos),
        isSubItem: true,
      ),
      HeirlogPdfSummaryLine(
        label: 'TOTAL DESCUENTOS Y ANTICIPOS',
        value: NumberUtils.formatClp(-totalDescuentos),
        isBold: true,
        dividerAbove: true,
      ),
      HeirlogPdfSummaryLine(
        label: 'LÍQUIDO A TRANSFERIR (SUELDO)',
        value: NumberUtils.formatClp(liquido),
        isBold: true,
        dividerAbove: true,
        valueColor: HeirlogPdfKit.emerald,
      ),
    ];

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        footer: (context) => HeirlogPdfKit.footer(
          context,
          tenantName: tenantName,
          tenantRut: tenantRut,
          extraTag: 'Pre-Liquidación $monthStr',
        ),
        build: (pw.Context context) => [
          HeirlogPdfKit.header(
            topNoticeBanner: ChileanFinancialCalculator.preLiquidacionBanner,
            title: 'Pre-Liquidación Mensual de Conductor',
            subtitle: 'REPORTE DE COMISIONES, HABERES Y DESCUENTOS · PERÍODO: $monthStr',
            brandSubtitle: 'TMS · CABINA',
          ),

          HeirlogPdfKit.metadataBox(
            rows: [
              [
                HeirlogPdfMetaField(label: 'CONDUCTOR', value: driver.nombre),
                HeirlogPdfMetaField(
                  label: 'RUT',
                  value: driver.rut ?? 'Sin RUT',
                ),
              ],
              [
                HeirlogPdfMetaField(label: 'EMPLEADOR', value: tenantName),
                HeirlogPdfMetaField(label: 'RUT', value: tenantRut),
              ],
            ],
            ribbonFields: [
              const HeirlogPdfMetaField(
                label: 'Cargo',
                value: 'Conductor Profesional',
              ),
              HeirlogPdfMetaField(
                label: 'Contrato',
                value: driver.tipoContrato ?? 'Indefinido',
              ),
              const HeirlogPdfMetaField(
                label: 'Base Legal',
                value: 'Total Imponible',
              ),
            ],
          ),

          pw.SizedBox(height: 12),

          // Tarjetas KPI 2x2 con íconos vectoriales puros
          HeirlogPdfKit.kpiGrid2x2([
            HeirlogPdfKpiItem(
              label: 'Total Imponible',
              value: NumberUtils.formatClp(totalImponible),
              icon: HeirlogPdfIcon.briefcase,
              accentColor: HeirlogPdfKit.orange,
              softBgColor: HeirlogPdfKit.orangeSoft,
            ),
            HeirlogPdfKpiItem(
              label: 'Comisión Conductor',
              value: NumberUtils.formatClp(comisiones),
              icon: HeirlogPdfIcon.user,
              accentColor: HeirlogPdfKit.orange,
              softBgColor: HeirlogPdfKit.orangeSoft,
            ),
            HeirlogPdfKpiItem(
              label: 'Viáticos del Período',
              value: NumberUtils.formatClp(viaticosPagados),
              icon: HeirlogPdfIcon.truck,
              accentColor: HeirlogPdfKit.orange,
              softBgColor: HeirlogPdfKit.orangeSoft,
            ),
            HeirlogPdfKpiItem(
              label: 'Líquido a Transferir',
              value: NumberUtils.formatClp(liquido),
              icon: HeirlogPdfIcon.cash,
              accentColor: HeirlogPdfKit.emerald,
              softBgColor: HeirlogPdfKit.emeraldSoft,
            ),
          ]),

          pw.SizedBox(height: 12),

          // Lista resumen alineada con líneas guía punteadas
          HeirlogPdfKit.dottedSummaryBox(
            title: 'Resumen de Haberes, Descuentos y Líquido',
            lines: summaryLines,
          ),

          if (descuentosSobreFijo > 0 || descuentosSobreVariable > 0) ...[
            pw.SizedBox(height: 6),
            pw.Text(
              HeirlogPdfKit.sanitize(
                'Desglose leyes sobre base legal: Fijo ${NumberUtils.formatClp(descuentosSobreFijo)} · Variable ${NumberUtils.formatClp(descuentosSobreVariable)}',
              ),
              style: const pw.TextStyle(
                fontSize: 7.5,
                color: HeirlogPdfKit.textMuted,
              ),
            ),
          ],

          pw.SizedBox(height: 10),

          // Nota informativa de saldo de viáticos pendientes (`CNT-015`)
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: pw.BoxDecoration(
              color: HeirlogPdfKit.surfaceSoft,
              border: pw.Border.all(color: HeirlogPdfKit.borderLight),
              borderRadius: const pw.BorderRadius.all(pw.Radius.circular(5)),
            ),
            child: pw.Text(
              HeirlogPdfKit.sanitize(
                'Nota informativa (no suma ni resta al líquido): Saldo de viáticos pendiente por cobrar en próximo ciclo: ${NumberUtils.formatClp(saldoPendiente)}. '
                'La presente pre-liquidación corresponde al cálculo interno referencial de comisiones, haberes y descuentos del período indicado.',
              ),
              style: const pw.TextStyle(
                fontSize: 7.6,
                color: HeirlogPdfKit.textSecondary,
              ),
            ),
          ),

          pw.SizedBox(height: 18),

          HeirlogPdfKit.signatureBlock(
            leftTitle: 'Firma Conductor (Revisión Interna)',
            leftSubtitle: driver.nombre,
            leftFootnote: 'RUT: ${driver.rut ?? 'Sin RUT'}',
            rightTitle: 'Firma Empleador',
            rightSubtitle: tenantName,
            rightFootnote: 'RUT: $tenantRut',
          ),
        ],
      ),
    );

    return pdf.save();
  }

  /// **PDF 02 — Reporte Mensual de Operaciones (Rendimiento, Kilometraje y Gráfico de Barras por Cliente).**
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
    final monthStr = HeirlogPdfKit.formatMonthYearEs(period);
    final tenantName = HeirlogPdfKit.resolveTenantName(config, company);
    final tenantRut = HeirlogPdfKit.resolveTenantRut(config, company);

    final realizedTrips = trips.where((t) => t.isRealizadoOperativo).toList();
    final patentesSet = <String>{
      for (final t in trips)
        if (t.vehicleId != null && t.vehicleId!.trim().isNotEmpty)
          t.vehicleId!.trim().toUpperCase(),
    };
    final patentesStr = patentesSet.isEmpty ? 'S/P' : patentesSet.join(' / ');

    // Calcular KM acumulados por cliente desde los viajes del período (0 lecturas extra)
    final kmPorCliente = <String, double>{};
    for (final t in realizedTrips) {
      final clientKey = t.client.trim().isEmpty ? 'Operación Interna' : t.client.trim();
      final kmDriver = ChileanFinancialCalculator.resolveDriverTripKm(t, driver.uid);
      kmPorCliente[clientKey] = (kmPorCliente[clientKey] ?? 0.0) + kmDriver;
    }

    // Ordenar desglose por cliente de mayor a menor para el gráfico de barras horizontales
    final sortedClients = facturacionPorCliente.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final barItems = sortedClients.map((e) {
      final km = kmPorCliente[e.key] ?? 0.0;
      return HeirlogPdfBarItem(
        label: e.key,
        value: e.value,
        valueLabel: NumberUtils.formatClp(e.value),
        secondaryLabel: km > 0 ? '${NumberUtils.formatCurrency(km)} KM' : null,
      );
    }).toList();

    final sortedTrips = List<TripModel>.from(trips)
      ..sort((a, b) => a.startDate.compareTo(b.startDate));

    final tripRows = sortedTrips.map((t) {
      final isNoRevenue = !t.isRealizadoOperativo;
      final share = ChileanFinancialCalculator.resolveDriverTripShare(t, driver.uid);
      final tipoDesc = !t.isOperativo
          ? (t.isRetiroAnticipado
              ? 'Retiro'
              : (t.isMantenimiento ? 'Taller' : 'Traslado'))
          : (isNoRevenue ? '${t.billingType} (${t.status})' : t.billingType);
      final kmDriver = ChileanFinancialCalculator.resolveDriverTripKm(t, driver.uid);
      final amount = isNoRevenue
          ? 0.0
          : (t.value + (t.extraCostos ?? 0) + (t.sobreEstadia ?? 0)) * share;
      return [
        HeirlogPdfKit.formatDate(t.startDate),
        t.guideNumber?.trim().isNotEmpty == true ? t.guideNumber!.trim() : '-',
        t.destination,
        t.containerNumber?.trim().isNotEmpty == true ? t.containerNumber!.trim() : '-',
        '${kmDriver.round()}',
        isNoRevenue && t.client.isEmpty ? 'Operación Interna' : t.client,
        tipoDesc,
        NumberUtils.formatClp(amount),
      ];
    }).toList();

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        footer: (context) => HeirlogPdfKit.footer(
          context,
          tenantName: tenantName,
          tenantRut: tenantRut,
          extraTag: 'Operaciones $monthStr',
        ),
        build: (pw.Context context) => [
          HeirlogPdfKit.header(
            title: 'Reporte Mensual de Operaciones',
            subtitle: 'CONTROL DE RENDIMIENTO Y KILOMETRAJE · PERÍODO: $monthStr',
            brandSubtitle: 'TMS · CABINA',
          ),

          HeirlogPdfKit.metadataBox(
            rows: [
              [
                HeirlogPdfMetaField(label: 'EMPLEADOR', value: tenantName),
                HeirlogPdfMetaField(label: 'RUT', value: tenantRut),
              ],
              [
                HeirlogPdfMetaField(label: 'CONDUCTOR', value: driver.nombre),
                HeirlogPdfMetaField(
                  label: 'RUT',
                  value: driver.rut ?? 'Sin RUT',
                ),
              ],
            ],
            ribbonFields: [
              HeirlogPdfMetaField(label: 'Patente(s)', value: patentesStr),
              HeirlogPdfMetaField(
                label: 'Total Viajes',
                value: '${realizedTrips.length}',
              ),
              HeirlogPdfMetaField(
                label: 'Kilometraje Total',
                value: '${NumberUtils.formatCurrency(totalKm)} KM',
              ),
              HeirlogPdfMetaField(
                label: 'Viáticos',
                value: NumberUtils.formatClp(viaticos),
              ),
              HeirlogPdfMetaField(
                label: 'Comisión Est.',
                value: NumberUtils.formatClp(comision),
              ),
            ],
          ),

          if (barItems.isNotEmpty) ...[
            pw.SizedBox(height: 12),
            HeirlogPdfKit.horizontalBarChart(
              title: 'Desglose de Operaciones por Cliente',
              items: barItems,
            ),
          ],

          pw.SizedBox(height: 14),

          HeirlogPdfKit.sectionTitle('Detalle de Viajes y Guías de Despacho'),

          if (tripRows.isEmpty)
            pw.Text(
              'No hay viajes registrados en el período seleccionado.',
              style: const pw.TextStyle(
                fontSize: 8.5,
                color: HeirlogPdfKit.textSecondary,
              ),
            )
          else
            HeirlogPdfKit.cleanTable(
              context: context,
              headers: const [
                'Fecha',
                'Guía',
                'Destino',
                'Contenedor',
                'KM',
                'Cliente',
                'Tipo',
                'Valor',
              ],
              rows: tripRows,
              headerFontSize: 7.2,
              cellFontSize: 6.8,
              cellPadding: const pw.EdgeInsets.symmetric(horizontal: 3.5, vertical: 3.5),
              columnWidths: const {
                0: pw.FixedColumnWidth(46),
                1: pw.FixedColumnWidth(40),
                2: pw.FlexColumnWidth(1.9),
                3: pw.FixedColumnWidth(58),
                4: pw.FixedColumnWidth(28),
                5: pw.FlexColumnWidth(1.4),
                6: pw.FixedColumnWidth(44),
                7: pw.FixedColumnWidth(56),
              },
              cellAlignments: const {
                0: pw.Alignment.centerLeft,
                1: pw.Alignment.centerLeft,
                2: pw.Alignment.centerLeft,
                3: pw.Alignment.centerLeft,
                4: pw.Alignment.centerRight,
                5: pw.Alignment.centerLeft,
                6: pw.Alignment.center,
                7: pw.Alignment.centerRight,
              },
            ),

          pw.SizedBox(height: 10),

          HeirlogPdfKit.tableFooterBar(
            leftText:
                'TOTAL KM: ${NumberUtils.formatCurrency(totalKm)} KM | ${realizedTrips.length} VIAJES',
            rightText: 'TOTAL SERVICIOS: ${NumberUtils.formatClp(totalFacturacion)}',
          ),
        ],
      ),
    );

    return pdf.save();
  }

  /// **PDF 05 — Vale de Caja / Comprobante de Pago en Efectivo (`VE-AAAA-NNNN`, 24h — `2.4`).**
  /// Incluye sello digital en verde esmeralda cuando está `CONFIRMADO_APK` o bloque formal
  /// de firmas y motivo cuando es contingencia física.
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
    final tenantName = HeirlogPdfKit.resolveTenantName(config, company);
    final tenantRut = HeirlogPdfKit.resolveTenantRut(config, company);

    final isApk = estadoConformidad == PaymentRecord.conformidadConfirmadoApk;
    final isFisico =
        estadoConformidad == PaymentRecord.conformidadConfirmadoFisico;
    final statusLabel = isApk
        ? 'CONFIRMADO DIGITALMENTE EN APK'
        : (isFisico
            ? 'CONFIRMADO POR CONTINGENCIA FÍSICA'
            : 'ENTREGADO - PENDIENTE DE CONFIRMACIÓN');
    final statusColor = isApk
        ? HeirlogPdfKit.emerald
        : (isFisico ? HeirlogPdfKit.amber : HeirlogPdfKit.orange);

    final metaRows = <List<HeirlogPdfMetaField>>[
      [
        HeirlogPdfMetaField(label: 'EMPLEADOR', value: tenantName),
        HeirlogPdfMetaField(label: 'RUT', value: tenantRut),
      ],
      [
        HeirlogPdfMetaField(label: 'RECEPTOR (BENEFICIARIO)', value: receptorNombre),
        HeirlogPdfMetaField(
          label: 'RUT RECEPTOR',
          value: receptorRut != null && receptorRut.trim().isNotEmpty
              ? receptorRut.trim()
              : 'Sin RUT registrado',
        ),
      ],
      [
        HeirlogPdfMetaField(label: 'PAGADOR (EMPRESA)', value: pagadorNombre),
        HeirlogPdfMetaField(
          label: 'FECHA DE ENTREGA',
          value: HeirlogPdfKit.formatDate(fechaPago),
        ),
      ],
      [
        HeirlogPdfMetaField(
          label: 'CONCEPTO',
          value: concepto,
          boldValue: false,
        ),
      ],
      if (observacion != null && observacion.trim().isNotEmpty)
        [
          HeirlogPdfMetaField(
            label: 'OBSERVACIÓN',
            value: observacion.trim(),
            boldValue: false,
          ),
        ],
    ];

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        footer: (context) => HeirlogPdfKit.footer(
          context,
          tenantName: tenantName,
          tenantRut: tenantRut,
          extraTag: 'Folio $folioEfectivo',
        ),
        build: (pw.Context ctx) => [
          HeirlogPdfKit.header(
            title: 'Vale de Caja - Pago en Efectivo',
            subtitle: 'Comprobante Trazable de Entrega de Dinero con Doble Conformidad',
            brandSubtitle: 'TMS · TESORERÍA',
            badgeLabel: 'VALE DE CAJA',
            badgeValue: folioEfectivo,
            badgeStatus: isApk
                ? 'CONFIRMADO APK'
                : (isFisico ? 'CONTINGENCIA FÍSICA' : 'POR CONFIRMAR'),
            badgeColor: statusColor,
          ),

          HeirlogPdfKit.totalHighlightBanner(
            label: 'Monto Entregado en Efectivo',
            amountText: NumberUtils.formatClp(monto),
            subtitle: 'Folio correlativo único $folioEfectivo · Fecha ${HeirlogPdfKit.formatDate(fechaPago)}',
            icon: HeirlogPdfIcon.cash,
          ),

          pw.SizedBox(height: 12),

          HeirlogPdfKit.metadataBox(rows: metaRows),

          pw.SizedBox(height: 14),

          HeirlogPdfKit.sectionTitle('Sello de Doble Conformidad'),
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.all(11),
            decoration: pw.BoxDecoration(
              color: isApk ? HeirlogPdfKit.emeraldSoft : HeirlogPdfKit.surfaceSoft,
              border: pw.Border.all(
                color: isApk ? HeirlogPdfKit.emeraldBorder : HeirlogPdfKit.borderMedium,
                width: 0.9,
              ),
              borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Row(
                  children: [
                    HeirlogPdfKit.vectorIcon(
                      isApk ? HeirlogPdfIcon.checkCircle : HeirlogPdfIcon.alert,
                      size: 14,
                      color: statusColor,
                    ),
                    pw.SizedBox(width: 7),
                    pw.Expanded(
                      child: pw.Text(
                        HeirlogPdfKit.sanitize(statusLabel),
                        style: pw.TextStyle(
                          fontSize: 9.2,
                          fontWeight: pw.FontWeight.bold,
                          color: statusColor,
                        ),
                      ),
                    ),
                  ],
                ),
                if (hashVerificacion != null && hashVerificacion.isNotEmpty) ...[
                  pw.SizedBox(height: 5),
                  pw.Text(
                    HeirlogPdfKit.sanitize(
                      'Código de verificación (SHA-256): $hashVerificacion',
                    ),
                    style: const pw.TextStyle(
                      fontSize: 8.0,
                      color: HeirlogPdfKit.textSecondary,
                    ),
                  ),
                ],
                if (confirmadoAt != null) ...[
                  pw.SizedBox(height: 3),
                  pw.Text(
                    HeirlogPdfKit.sanitize(
                      'Confirmado el: ${HeirlogPdfKit.formatDateTime24(confirmadoAt)}',
                    ),
                    style: const pw.TextStyle(
                      fontSize: 8.2,
                      color: HeirlogPdfKit.textPrimary,
                    ),
                  ),
                ],
                if (motivoContingencia != null &&
                    motivoContingencia.trim().isNotEmpty) ...[
                  pw.SizedBox(height: 3),
                  pw.Text(
                    HeirlogPdfKit.sanitize(
                      'Motivo contingencia física: ${motivoContingencia.trim()}',
                    ),
                    style: const pw.TextStyle(
                      fontSize: 8.2,
                      color: HeirlogPdfKit.textPrimary,
                    ),
                  ),
                ],
              ],
            ),
          ),

          if (!isApk) ...[
            pw.SizedBox(height: 22),
            HeirlogPdfKit.signatureBlock(
              declaration:
                  'RECIBÍ CONFORME EN EFECTIVO LA SUMA DE ${NumberUtils.formatClp(monto)}',
              leftTitle: 'Firma Pagador (Empresa)',
              leftSubtitle: pagadorNombre,
              leftFootnote: '$tenantName · RUT $tenantRut',
              rightTitle: 'Firma y RUT Receptor (Beneficiario)',
              rightSubtitle: receptorNombre,
              rightFootnote: receptorRut != null && receptorRut.trim().isNotEmpty
                  ? 'RUT: ${receptorRut.trim()}'
                  : 'RUT: ____________________',
            ),
          ],
        ],
      ),
    );

    return pdf.save();
  }

  /// **PDF 08 — Hoja de Vida / Bitácora de Mantenimiento de Flota Pesada (`2D` + `2E-2`).**
  /// Compatible con reporte de una unidad específica (Tracto o Rampla, respetando diferenciación
  /// sin mencionar odómetro en semirremolques) o bitácora consolidada de la flota.
  static Future<Uint8List> generateMantenimientoHojaVidaPdf({
    VehicleModel? vehicle,
    required List<MantenimientoModel> mantenimientos,
    CompanyConfigModel? config,
    CompanyModel? company,
    VehicleMaintenanceKpi? vehicleKpi,
    List<TirePositionRecord> tires = const [],
  }) async {
    final pdf = pw.Document();
    final tenantName = HeirlogPdfKit.resolveTenantName(config, company);
    final tenantRut = HeirlogPdfKit.resolveTenantRut(config, company);

    final sorted = List<MantenimientoModel>.from(mantenimientos)
      ..sort((a, b) => b.fechaIntervencion.compareTo(a.fechaIntervencion));

    final totalInversion = sorted.fold<double>(0.0, (s, m) => s + m.costoTotal);
    final prevCount = sorted
        .where((m) => m.tipoIntervencion == TipoIntervencionMantenimiento.preventiva)
        .length;
    final corrCount = sorted
        .where((m) => m.tipoIntervencion == TipoIntervencionMantenimiento.correctiva)
        .length;
    final pctPrev = sorted.isEmpty
        ? 0.0
        : (prevCount / sorted.length) * 100.0;

    // Desglose por tipo de intervención o patente para el gráfico de barras
    final byCategory = <String, double>{};
    for (final m in sorted) {
      final key = vehicle == null
          ? m.vehicleId
          : TipoIntervencionMantenimiento.label(m.tipoIntervencion);
      byCategory[key] = (byCategory[key] ?? 0.0) + m.costoTotal;
    }
    final barItems = (byCategory.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value)))
        .where((e) => e.value > 0)
        .map(
          (e) => HeirlogPdfBarItem(
            label: e.key,
            value: e.value,
            valueLabel: NumberUtils.formatClp(e.value),
          ),
        )
        .toList();

    final isRampla = vehicle?.isSemirremolque == true;
    final metaRows = <List<HeirlogPdfMetaField>>[
      [
        HeirlogPdfMetaField(label: 'EMPLEADOR / FLOTA', value: tenantName),
        HeirlogPdfMetaField(label: 'RUT', value: tenantRut),
      ],
      if (vehicle != null)
        [
          HeirlogPdfMetaField(
            label: 'UNIDAD',
            value: '${vehicle.patente} (${isRampla ? 'SEMIRREMOLQUE / RAMPLA' : 'TRACTOCAMIÓN'})',
          ),
          HeirlogPdfMetaField(
            label: 'ESTADO OPERATIVO',
            value: vehicle.estadoOperativo.toUpperCase(),
          ),
        ],
    ];

    final ribbon = <HeirlogPdfMetaField>[
      HeirlogPdfMetaField(
        label: 'Órdenes Registradas',
        value: '${sorted.length}',
      ),
      HeirlogPdfMetaField(
        label: 'Preventivas / Correctivas',
        value: '$prevCount / $corrCount',
      ),
      if (vehicle != null && !isRampla)
        HeirlogPdfMetaField(
          label: 'Odómetro Actual',
          value: '${NumberUtils.formatCurrency(vehicle.currentOdometer)} KM',
        ),
      if (vehicle != null && isRampla)
        HeirlogPdfMetaField(
          label: 'Subtipo Rampla',
          value: vehicle.subtipoRampla ?? 'Semirremolque',
        ),
      if (vehicleKpi != null && vehicleKpi.costoPorKm > 0)
        HeirlogPdfMetaField(
          label: 'Costo Operativo',
          value: '\$${vehicleKpi.costoPorKm.toStringAsFixed(0)} / km',
        ),
    ];

    final tableRows = sorted.map((m) {
      final repResumen = m.repuestos.isEmpty
          ? ''
          : ' [${m.repuestos.map((r) => r.nombre).take(2).join(', ')}]';
      final proveedor = m.modalidadTaller == ModalidadTallerMantenimiento.externo
          ? (m.proveedorTaller?.trim().isNotEmpty == true
              ? m.proveedorTaller!.trim()
              : 'Taller Externo')
          : 'Taller Propio';
      return [
        HeirlogPdfKit.formatDate(m.fechaIntervencion),
        m.vehicleId,
        TipoIntervencionMantenimiento.label(m.tipoIntervencion),
        EstadoOrdenTrabajo.label(m.estadoOt),
        proveedor,
        '${m.descripcion}$repResumen',
        NumberUtils.formatClp(m.costoTotal),
      ];
    }).toList();

    final effectiveTires = tires.isNotEmpty
        ? tires
        : (vehicle != null ? MantenimientoEngineService.readTires(vehicle) : const <TirePositionRecord>[]);

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        footer: (context) => HeirlogPdfKit.footer(
          context,
          tenantName: tenantName,
          tenantRut: tenantRut,
          extraTag: vehicle != null ? 'Hoja de Vida ${vehicle.patente}' : 'Mantenimiento Flota',
        ),
        build: (context) => [
          HeirlogPdfKit.header(
            title: vehicle != null
                ? 'Hoja de Vida de Mantenimiento - ${vehicle.patente}'
                : 'Bitácora de Mantenimiento de Flota',
            subtitle:
                'Historial Técnico de Intervenciones, Órdenes de Trabajo y Control de Costos',
            brandSubtitle: 'TMS · MANTENIMIENTO',
            badgeLabel: vehicle != null ? 'PATENTE' : 'REGISTROS',
            badgeValue: vehicle != null ? vehicle.patente : '${sorted.length} OTs',
            badgeStatus: vehicle != null
                ? (isRampla ? 'RAMPLA' : 'TRACTO')
                : 'FLOTA ACTIVA',
          ),

          HeirlogPdfKit.metadataBox(rows: metaRows, ribbonFields: ribbon),

          pw.SizedBox(height: 12),

          HeirlogPdfKit.kpiRow([
            HeirlogPdfKpiItem(
              label: 'Intervenciones',
              value: '${sorted.length}',
              icon: HeirlogPdfIcon.wrench,
            ),
            HeirlogPdfKpiItem(
              label: '% Preventivo',
              value: '${pctPrev.toStringAsFixed(1)}%',
              icon: HeirlogPdfIcon.checkCircle,
              accentColor: HeirlogPdfKit.emerald,
              softBgColor: HeirlogPdfKit.emeraldSoft,
            ),
            HeirlogPdfKpiItem(
              label: 'Inversión Total',
              value: NumberUtils.formatClp(totalInversion),
              icon: HeirlogPdfIcon.cash,
              accentColor: HeirlogPdfKit.emerald,
              softBgColor: HeirlogPdfKit.emeraldSoft,
            ),
          ]),

          if (barItems.isNotEmpty) ...[
            pw.SizedBox(height: 12),
            HeirlogPdfKit.horizontalBarChart(
              title: vehicle == null
                  ? 'Inversión Acumulada por Unidad'
                  : 'Inversión por Tipo de Intervención',
              items: barItems,
            ),
          ],

          pw.SizedBox(height: 14),

          HeirlogPdfKit.sectionTitle('Detalle de Órdenes de Trabajo y Bitácora'),

          if (tableRows.isEmpty)
            pw.Text(
              'Sin intervenciones registradas para la selección actual.',
              style: const pw.TextStyle(
                fontSize: 8.5,
                color: HeirlogPdfKit.textSecondary,
              ),
            )
          else
            HeirlogPdfKit.cleanTable(
              context: context,
              headers: const [
                'Fecha',
                'Unidad',
                'Tipo',
                'Estado',
                'Taller',
                'Trabajo / Repuestos',
                'Costo Total',
              ],
              rows: tableRows,
              cellFontSize: 7.0,
              headerFontSize: 7.4,
              columnWidths: const {
                0: pw.FixedColumnWidth(46),
                1: pw.FixedColumnWidth(46),
                2: pw.FixedColumnWidth(54),
                3: pw.FixedColumnWidth(50),
                4: pw.FlexColumnWidth(1.2),
                5: pw.FlexColumnWidth(2.4),
                6: pw.FixedColumnWidth(56),
              },
              cellAlignments: const {
                0: pw.Alignment.centerLeft,
                1: pw.Alignment.center,
                2: pw.Alignment.center,
                3: pw.Alignment.center,
                4: pw.Alignment.centerLeft,
                5: pw.Alignment.centerLeft,
                6: pw.Alignment.centerRight,
              },
            ),

          if (effectiveTires.isNotEmpty) ...[
            pw.SizedBox(height: 14),
            HeirlogPdfKit.sectionTitle('Control de Neumáticos por Eje'),
            HeirlogPdfKit.cleanTable(
              context: context,
              headers: const [
                'Posición',
                'Marca / Medida',
                'Estado Ciclo',
                'Recauchajes',
                'Fecha Postura',
              ],
              rows: effectiveTires
                  .map(
                    (t) => [
                      t.posicion,
                      t.marcaMedida,
                      t.estadoCiclo,
                      '${t.recauchajesCount}',
                      t.fechaPostura != null
                          ? HeirlogPdfKit.formatDate(t.fechaPostura!)
                          : '-',
                    ],
                  )
                  .toList(),
              cellAlignments: const {
                0: pw.Alignment.center,
                1: pw.Alignment.centerLeft,
                2: pw.Alignment.center,
                3: pw.Alignment.centerRight,
                4: pw.Alignment.center,
              },
            ),
          ],

          pw.SizedBox(height: 12),

          HeirlogPdfKit.tableFooterBar(
            leftText: 'TOTAL ÓRDENES: ${sorted.length} · PREVENTIVO: ${pctPrev.toStringAsFixed(1)}%',
            rightText: 'INVERSIÓN TOTAL: ${NumberUtils.formatClp(totalInversion)}',
          ),

          pw.SizedBox(height: 18),

          HeirlogPdfKit.signatureBlock(
            leftTitle: 'Responsable Mantenimiento / Flota',
            leftSubtitle: 'Control Técnico HEIRLOG',
            leftFootnote: 'Fecha: ${HeirlogPdfKit.formatDate(DateTime.now())}',
            rightTitle: 'Administración / Empleador',
            rightSubtitle: tenantName,
            rightFootnote: 'RUT: $tenantRut',
          ),
        ],
      ),
    );

    return pdf.save();
  }
}
