import 'dart:typed_data';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../../domain/models/company_config_model.dart';
import '../../domain/models/incidencia_model.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../../auth/domain/models/company_model.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../../core/utils/chilean_financial_calculator.dart';
import '../../../../core/utils/chilean_holidays.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/file_downloader.dart';

class MonthlyReportExporter {
  /// Construye los bytes del PDF Ejecutivo Multipágina del Mes (`CNT-019`, `CNT-022`, `CNT-023`, `CNT-024`).
  ///
  /// - Usa `pw.MultiPage` en todas las secciones para tolerar meses con decenas/cientos de viajes sin overflow.
  /// - Protege `h['f29Empresa']` / `h['f29']` ante `null` (repara crash `CNT-024`).
  /// - Homologa la comparativa histórica en base 100% NETA (`gastosNetos + costosPersonal` — `CNT-023`).
  /// - Estampa Razón Social/RUT del tenant y rótulo `BORRADOR TRIBUTARIO REFERENCIAL` (`CNT-019`).
  static Future<Uint8List> buildMonthlyReportPdfBytes({
    required DateTime selectedMonth,
    required CompanyConfigModel config,
    required Map<String, double> summary,
    required List<TripModel> monthlyTrips,
    required List<ExpenseModel> monthlyExpenses,
    required List<VehicleModel> vehicles,
    required List<IncidenciaModel> incidencias,
    required List<UserModel> drivers,
    required List<Map<String, dynamic>> routeStats,
    required List<Map<String, dynamic>> vehicleStats,
    required List<Map<String, dynamic>> history3Months,
    CompanyModel? company,
    String? selectedVehiclePatente,
  }) async {
    final pdf = pw.Document();
    final monthName = DateFormat('MMMM yyyy', 'es_CL').format(selectedMonth).toUpperCase();
    final tenantName = config.resolveEmisorRazonSocial(company);
    final tenantRut = config.resolveEmisorRut(company);
    final realizedTrips = monthlyTrips.where((t) => t.isRealizadoOperativo).toList();
    final totalViajes = (summary['totalViajes'] ?? realizedTrips.length.toDouble()).round();

    final monthStart = DateTime(selectedMonth.year, selectedMonth.month, 1);
    final monthLastDay = DateTime(selectedMonth.year, selectedMonth.month + 1, 0);

    final monthIncidencias = incidencias.where((i) {
      final start = DateTime(
        (i.fechaIngresoTaller ?? i.fecha).year,
        (i.fechaIngresoTaller ?? i.fecha).month,
        (i.fechaIngresoTaller ?? i.fecha).day,
      );
      final endRaw = i.fechaResolucion ?? DateTime.now();
      final end = DateTime(endRaw.year, endRaw.month, endRaw.day);
      return !start.isAfter(monthLastDay) && !end.isBefore(monthStart);
    }).toList();

    double safeNum(dynamic v) => (v is num) ? v.toDouble() : 0.0;
    final driverById = {for (final d in drivers) d.uid: d.nombre};

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        footer: (context) => pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(
              'Página ${context.pageNumber} de ${context.pagesCount} | $tenantName (RUT $tenantRut)',
              style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey600),
            ),
            pw.Text(
              'Generado el ${DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now())}',
              style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey600),
            ),
          ],
        ),
        build: (context) => [
          // BANNER OBLIGATORIO DECISIÓN #1 (`CNT-019`)
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: pw.BoxDecoration(
              color: PdfColors.amber50,
              borderRadius: pw.BorderRadius.circular(4),
              border: pw.Border.all(color: PdfColors.amber700),
            ),
            child: pw.Text(
              ChileanFinancialCalculator.borradorTributarioBanner.replaceAll('—', '-'),
              style: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold, color: PdfColors.amber900),
              textAlign: pw.TextAlign.center,
            ),
          ),
          pw.SizedBox(height: 10),

          // Encabezado con Razón Social y RUT reales del tenant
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
                      style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold, color: PdfColors.orange800),
                    ),
                    pw.Text(
                      'INFORME FINANCIERO & OPERACIONAL MENSUAL${selectedVehiclePatente != null ? ' · FILTRO UNIDAD: $selectedVehiclePatente' : ''}',
                      style: pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold, color: PdfColors.black),
                    ),
                    pw.Text(
                      'RUT: $tenantRut${config.emisorGiro.isNotEmpty ? ' | Giro: ${config.emisorGiro}' : ''}',
                      style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
                    ),
                  ],
                ),
              ),
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: pw.BoxDecoration(
                  color: PdfColors.orange50,
                  borderRadius: pw.BorderRadius.circular(6),
                  border: pw.Border.all(color: PdfColors.orange300),
                ),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text('PERIODO REFERENCIAL', style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey700)),
                    pw.Text(monthName, style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: PdfColors.orange900)),
                  ],
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 10),
          pw.Divider(color: PdfColors.grey400, thickness: 1),
          pw.SizedBox(height: 10),

          // Tarjetas Superiores de Métricas
          pw.Row(
            children: [
              _buildPdfCard('Viajes Realizados', '$totalViajes', PdfColors.blue50),
              pw.SizedBox(width: 8),
              _buildPdfCard('KM Flota', '${NumberUtils.formatCurrency(summary['totalKmFlota'] ?? 0)} KM', PdfColors.purple50),
              pw.SizedBox(width: 8),
              _buildPdfCard('Margen Neto Empresa', '${(summary['margenOperacional'] ?? 0).toStringAsFixed(1)}%', PdfColors.green50),
              pw.SizedBox(width: 8),
              _buildPdfCard('Disp. Libre Caja', NumberUtils.formatClp(summary['flujoCajaReal'] ?? 0), PdfColors.amber50),
            ],
          ),
          pw.SizedBox(height: 14),

          // Tablas de los 3 Bloques
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              // Bloque 1: Operación Pura (Base Neta)
              pw.Expanded(
                child: pw.Container(
                  padding: const pw.EdgeInsets.all(10),
                  decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.grey300), borderRadius: pw.BorderRadius.circular(6)),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text('1. RESULTADO OPERATIVO (P&L NETO)', style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: PdfColors.blue900)),
                      pw.SizedBox(height: 6),
                      _pdfRow('Facturación Neta:', NumberUtils.formatClp(summary['ingresosNetos'] ?? 0)),
                      _pdfRow('(-) Gastos Op. Netos:', NumberUtils.formatClp(-(summary['gastosNetos'] ?? 0))),
                      _pdfRow('(-) Costos de Personal:', NumberUtils.formatClp(-(summary['costosPersonal'] ?? 0))),
                      pw.Divider(color: PdfColors.grey300),
                      _pdfRow('MARGEN NETO EMPRESA:', NumberUtils.formatClp(summary['resultadoOperacional'] ?? 0), isBold: true),
                    ],
                  ),
                ),
              ),
              pw.SizedBox(width: 8),

              // Bloque 2: Radiografía F29 (Borrador)
              pw.Expanded(
                child: pw.Container(
                  padding: const pw.EdgeInsets.all(10),
                  decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.grey300), borderRadius: pw.BorderRadius.circular(6)),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text('2. BORRADOR F29 (REFERENCIAL)', style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: PdfColors.orange900)),
                      pw.SizedBox(height: 6),
                      _pdfRow('IVA Débito (19%):', NumberUtils.formatClp(summary['ivaDebito'] ?? 0)),
                      _pdfRow('(-) IVA Crédito:', NumberUtils.formatClp(-(summary['ivaCredito'] ?? 0))),
                      _pdfRow('(-) IEPD Recuperable:', NumberUtils.formatClp(-(summary['recuperacionDiesel'] ?? 0))),
                      if ((summary['remanenteAnterior'] ?? 0) > 0)
                        _pdfRow('(-) Remanente Ant.:', NumberUtils.formatClp(-(summary['remanenteAnterior'] ?? 0))),
                      _pdfRow('(+) PPM Obligatorio:', NumberUtils.formatClp(summary['ppmObligatorio'] ?? 0)),
                      pw.Divider(color: PdfColors.grey300),
                      _pdfRow('F29 EST. A PAGAR:', NumberUtils.formatClp(summary['totalF29Pagar'] ?? 0), isBold: true),
                      if ((summary['nuevoRemanenteFavor'] ?? 0) > 0)
                        _pdfRow('Remanente Mes Sig.:', NumberUtils.formatClp(summary['nuevoRemanenteFavor'] ?? 0), isBold: true),
                    ],
                  ),
                ),
              ),
              pw.SizedBox(width: 8),

              // Bloque 3: Caja Bancaria
              pw.Expanded(
                child: pw.Container(
                  padding: const pw.EdgeInsets.all(10),
                  decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.grey300), borderRadius: pw.BorderRadius.circular(6)),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text('3. CONCILIACIÓN DE CAJA REAL', style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: PdfColors.green900)),
                      pw.SizedBox(height: 6),
                      _pdfRow('Cobrado Bruto:', NumberUtils.formatClp(summary['ingresosBrutos'] ?? 0)),
                      _pdfRow('(-) Desembolsos Brutos:', NumberUtils.formatClp(-(summary['gastosBrutos'] ?? 0))),
                      _pdfRow('(-) Sueldos / Leyes:', NumberUtils.formatClp(-(summary['costosPersonal'] ?? 0))),
                      _pdfRow('(-) F29 estimado:', NumberUtils.formatClp(-(summary['totalF29Pagar'] ?? 0))),
                      pw.Divider(color: PdfColors.grey300),
                      _pdfRow('DISP. CON IVA:', NumberUtils.formatClp(summary['flujoCajaReal'] ?? 0), isBold: true),
                      _pdfRow('DISP. SIN IVA:', NumberUtils.formatClp(summary['flujoCajaSinIva'] ?? 0), isBold: true),
                    ],
                  ),
                ),
              ),
            ],
          ),

          pw.SizedBox(height: 16),

          // Comparativa Trimestral Histórica (Base 100% NETA + fix null-safe f29Empresa — CNT-023 / CNT-024)
          if (history3Months.isNotEmpty) ...[
            pw.Text('COMPARATIVA HISTÓRICA RECIENTE (BASE NETA HOMOGÉNEA)', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
            pw.SizedBox(height: 6),
            pw.TableHelper.fromTextArray(
              headers: ['Mes', 'Viajes', 'Facturación Neta', 'Costos Op. Netos', 'Margen Neto Empresa', 'F29 Empresa', 'Caja Libre'],
              data: history3Months.map((h) {
                final costosOpNetos = safeNum(h['gastosNetos']) + safeNum(h['costosPersonal']);
                final f29Val = safeNum(h['f29Empresa'] ?? h['f29']);
                return [
                  (h['mesLabel'] ?? '-').toString(),
                  '${h['viajes'] ?? 0}',
                  NumberUtils.formatClp(safeNum(h['ingresosNetos'])),
                  NumberUtils.formatClp(costosOpNetos),
                  NumberUtils.formatClp(safeNum(h['resultadoOperacional'])),
                  NumberUtils.formatClp(f29Val),
                  NumberUtils.formatClp(safeNum(h['flujoCajaReal'])),
                ];
              }).toList(),
              headerStyle: pw.TextStyle(fontSize: 7.5, fontWeight: pw.FontWeight.bold, color: PdfColors.white),
              headerDecoration: const pw.BoxDecoration(color: PdfColors.blueGrey800),
              cellStyle: const pw.TextStyle(fontSize: 7),
              cellAlignment: pw.Alignment.centerLeft,
              cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
            ),
            pw.SizedBox(height: 16),
          ],

          // Radiografía por Unidad (fluye automáticamente en MultiPage)
          if (vehicleStats.isNotEmpty) ...[
            pw.Text('RADIOGRAFÍA POR UNIDAD / CAMIÓN (DISPONIBILIDAD Y COSTO NETO)', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold, color: PdfColors.orange800)),
            pw.SizedBox(height: 6),
            pw.TableHelper.fromTextArray(
              headers: ['Patente', 'KM Recorridos', 'Viajes', 'Litros', 'Rend. Km/L', 'Días Taller', 'Disp. Flota %', 'Taller Neto', 'Desgaste Teórico'],
              data: vehicleStats.map((v) => [
                (v['patente'] ?? '-').toString(),
                '${NumberUtils.formatCurrency(safeNum(v['km']))} KM',
                '${v['viajes'] ?? 0}',
                '${safeNum(v['litros']).toStringAsFixed(0)} L',
                safeNum(v['rendimiento']).toStringAsFixed(2),
                '${v['diasTaller'] ?? 0} días',
                '${safeNum(v['tasaDisponibilidad']).toStringAsFixed(1)}%',
                NumberUtils.formatClp(safeNum(v['gastoTallerReal'])),
                NumberUtils.formatClp(safeNum(v['desgasteTeorico'])),
              ]).toList(),
              headerStyle: pw.TextStyle(fontSize: 7.5, fontWeight: pw.FontWeight.bold, color: PdfColors.white),
              headerDecoration: const pw.BoxDecoration(color: PdfColors.orange900),
              cellStyle: const pw.TextStyle(fontSize: 7),
              cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
            ),
            pw.SizedBox(height: 16),
          ],

          // Matriz de Rentabilidad por Ruta
          if (routeStats.isNotEmpty) ...[
            pw.Text('MATRIZ DE RENTABILIDAD POR RUTA (MARGEN OP. RUTA - SIN GASTOS GRALES. EMPRESA)', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold, color: PdfColors.blueGrey900)),
            pw.SizedBox(height: 6),
            pw.TableHelper.fromTextArray(
              headers: ['Ruta (Origen -> Destino)', 'Vueltas', 'Facturación Neta', 'Costo Ruta (Neto)', 'Margen Op. Ruta', 'Rentabilidad %'],
              data: routeStats.map((r) => [
                (r['ruta'] ?? '-').toString(),
                '${r['frecuencia'] ?? 0}',
                NumberUtils.formatClp(safeNum(r['ingreso'])),
                NumberUtils.formatClp(safeNum(r['costo'])),
                NumberUtils.formatClp(safeNum(r['margen'])),
                '${safeNum(r['rentabilidad']).toStringAsFixed(1)}%',
              ]).toList(),
              headerStyle: pw.TextStyle(fontSize: 7.5, fontWeight: pw.FontWeight.bold, color: PdfColors.white),
              headerDecoration: const pw.BoxDecoration(color: PdfColors.blueGrey800),
              cellStyle: const pw.TextStyle(fontSize: 7),
              cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
            ),
            pw.SizedBox(height: 16),
          ],

          // Incidencias y Mantenciones en Taller
          if (monthIncidencias.isNotEmpty) ...[
            pw.Text('INCIDENCIAS Y MANTENCIONES EN TALLER DEL PERÍODO', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold, color: PdfColors.red900)),
            pw.SizedBox(height: 6),
            pw.TableHelper.fromTextArray(
              headers: ['Fecha', 'Patente', 'Tipo', 'Descripción / Trabajo', 'Proveedor Taller', 'Días Mes', 'Costo'],
              data: monthIncidencias.map((i) {
                final dias = ChileanHolidays.getDiasDetenidosHabiles(
                  i.fechaIngresoTaller ?? i.fecha,
                  i.fechaResolucion,
                  clampStart: monthStart,
                  clampEnd: monthLastDay,
                );
                return [
                  DateFormat('dd/MM/yyyy').format(i.fecha),
                  i.vehiclePatente,
                  i.tipo,
                  i.descripcion,
                  i.tallerProveedor ?? 'N/A',
                  '$dias días',
                  i.costoReparacion != null ? NumberUtils.formatClp(i.costoReparacion) : 'Sin costo',
                ];
              }).toList(),
              headerStyle: pw.TextStyle(fontSize: 7.5, fontWeight: pw.FontWeight.bold, color: PdfColors.white),
              headerDecoration: const pw.BoxDecoration(color: PdfColors.red900),
              cellStyle: const pw.TextStyle(fontSize: 7),
              cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
            ),
            pw.SizedBox(height: 16),
          ],

          // Anexo de Viajes Realizados (paginado seguro vía MultiPage — CNT-024)
          if (realizedTrips.isNotEmpty) ...[
            pw.Text('DETALLE DE VIAJES REALIZADOS (${realizedTrips.length})', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold, color: PdfColors.blue900)),
            pw.SizedBox(height: 6),
            pw.TableHelper.fromTextArray(
              headers: ['Fecha', 'Origen -> Destino', 'Cliente', 'Patente', 'Conductor', 'KM', 'Neto'],
              data: realizedTrips.map((t) {
                final total = t.value + (t.extraCostos ?? 0) + (t.sobreEstadia ?? 0);
                return [
                  DateFormat('dd/MM/yyyy').format(t.startDate),
                  '${t.origin} -> ${t.destination}',
                  t.client.isEmpty ? 'Sin cliente' : t.client,
                  t.vehicleId ?? 'N/A',
                  driverById[t.idChofer] ?? 'Chofer',
                  '${(t.totalKm ?? 0).round()}',
                  NumberUtils.formatClp(total),
                ];
              }).toList(),
              headerStyle: pw.TextStyle(fontSize: 7.5, fontWeight: pw.FontWeight.bold, color: PdfColors.white),
              headerDecoration: const pw.BoxDecoration(color: PdfColors.blue900),
              cellStyle: const pw.TextStyle(fontSize: 6.8),
              cellPadding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 2.5),
            ),
          ],
        ],
      ),
    );

    return pdf.save();
  }

  /// Genera y descarga el PDF Ejecutivo Oficial Multipágina del Mes
  static Future<void> exportMonthlyReportPdf({
    required DateTime selectedMonth,
    required CompanyConfigModel config,
    required Map<String, double> summary,
    required List<TripModel> monthlyTrips,
    required List<ExpenseModel> monthlyExpenses,
    required List<VehicleModel> vehicles,
    required List<IncidenciaModel> incidencias,
    required List<UserModel> drivers,
    required List<Map<String, dynamic>> routeStats,
    required List<Map<String, dynamic>> vehicleStats,
    required List<Map<String, dynamic>> history3Months,
    CompanyModel? company,
    String? selectedVehiclePatente,
  }) async {
    final bytes = await buildMonthlyReportPdfBytes(
      selectedMonth: selectedMonth,
      config: config,
      summary: summary,
      monthlyTrips: monthlyTrips,
      monthlyExpenses: monthlyExpenses,
      vehicles: vehicles,
      incidencias: incidencias,
      drivers: drivers,
      routeStats: routeStats,
      vehicleStats: vehicleStats,
      history3Months: history3Months,
      company: company,
      selectedVehiclePatente: selectedVehiclePatente,
    );

    await Printing.layoutPdf(
      onLayout: (PdfPageFormat format) async => bytes,
      name: 'Informe_Mensual_${selectedMonth.year}_${selectedMonth.month}.pdf',
    );
  }

  /// Construye el contenido CSV `es_CL` con BOM UTF-8 (`\uFEFF`), redondeo `.round()` y sanitización
  /// anti-CSV Formula Injection (`CNT-011`, `CNT-024`, `SEC-021`).
  static String buildMonthlyReportCsv({
    required DateTime selectedMonth,
    required CompanyConfigModel config,
    required Map<String, double> summary,
    required List<TripModel> monthlyTrips,
    required List<ExpenseModel> monthlyExpenses,
    required List<VehicleModel> vehicles,
    required List<IncidenciaModel> incidencias,
    required List<UserModel> drivers,
    required List<Map<String, dynamic>> routeStats,
    required List<Map<String, dynamic>> vehicleStats,
    CompanyModel? company,
    String? selectedVehiclePatente,
  }) {
    String txt(String? v) => NumberUtils.sanitizeCsvCell(v);
    String clp(num? v) => NumberUtils.formatCsvInt(v);
    String dec(num? v, {int decimals = 1}) => NumberUtils.formatCsvDecimal(v, decimals: decimals);

    final tenantName = config.resolveEmisorRazonSocial(company);
    final tenantRut = config.resolveEmisorRut(company);
    final periodLabel = DateFormat('MMMM yyyy', 'es_CL').format(selectedMonth).toUpperCase();
    final realizedTrips = monthlyTrips.where((t) => t.isRealizadoOperativo).toList();
    final driverById = {for (final d in drivers) d.uid: d.nombre};

    final sb = StringBuffer();
    sb.write('\uFEFF');

    sb.writeln('${txt(ChileanFinancialCalculator.borradorTributarioBanner)};Periodo:;${txt(periodLabel)}');
    sb.writeln('Empresa:;${txt(tenantName)};RUT:;${txt(tenantRut)}${selectedVehiclePatente != null ? ';Filtro Unidad:;${txt(selectedVehiclePatente)}' : ''}');
    sb.writeln('');

    // BLOQUE FINANCIERO (redondeo .round() consistente con PDF — CNT-011)
    sb.writeln('=== RESUMEN FINANCIERO (P&L NETO Y BORRADOR F29) ===');
    sb.writeln('Concepto;Monto (CLP);Notas');
    sb.writeln('Facturación Neta Fletes;${clp(summary['ingresosNetos'])};Ingreso operacional puro (viajes realizados)');
    sb.writeln('(-) Gastos Operacionales Netos;${clp(-(summary['gastosNetos'] ?? 0))};Combustible y otros netos + peajes');
    sb.writeln('(-) Costos de Personal (Haberes+Leyes);${clp(-(summary['costosPersonal'] ?? 0))};Sueldos e imposiciones');
    sb.writeln('MARGEN NETO EMPRESA (EBITDA);${clp(summary['resultadoOperacional'])};Margen %: ${dec(summary['margenOperacional'])}%');
    sb.writeln('IVA Débito Fiscal (19%);${clp(summary['ivaDebito'])};IVA ventas');
    sb.writeln('(-) IVA Crédito Compras;${clp(-(summary['ivaCredito'] ?? 0))};IVA facturas afectas');
    sb.writeln('(-) Recuperación IEPD Diésel;${clp(-(summary['recuperacionDiesel'] ?? 0))};Ley 19.764 / Auxiliar Genset');
    sb.writeln('(-) Remanente IVA Anterior;${clp(-(summary['remanenteAnterior'] ?? 0))};Saldo a favor anterior reajustado UTM');
    sb.writeln('(+) PPM Obligatorio;${clp(summary['ppmObligatorio'])};Pago provisional');
    sb.writeln('TOTAL ESTIMADO A PAGAR F29 (DÍA 20);${clp(summary['totalF29Pagar'])};Borrador referencial validar con contador');
    sb.writeln('Remanente a Favor Mes Siguiente;${clp(summary['nuevoRemanenteFavor'])};Pasa al próximo mes en UTM');
    sb.writeln('Disponible Caja Banco (CON IVA);${clp(summary['flujoCajaReal'])};Flujo de caja con IVA');
    sb.writeln('Disponible Caja Banco (SIN IVA);${clp(summary['flujoCajaSinIva'])};Operación neta post-PPM');
    sb.writeln('');

    // TABLA POR CAMIÓN
    sb.writeln('=== RADIOGRAFÍA DE LA FLOTA Y DÍAS DETENIDO ===');
    sb.writeln('Patente;Marca;KM Recorridos;Viajes;Litros Diésel;Km/Litro;Días Taller (Lun-Sáb);Tasa Disponibilidad %;Gasto Real Taller (Neto);Desgaste Teórico');
    for (final v in vehicleStats) {
      sb.writeln([
        txt(v['patente']?.toString()),
        txt(v['marca']?.toString()),
        dec(v['km'] as num?, decimals: 1),
        clp(v['viajes'] as num?),
        dec(v['litros'] as num?, decimals: 1),
        dec(v['rendimiento'] as num?, decimals: 2),
        clp(v['diasTaller'] as num?),
        '${dec(v['tasaDisponibilidad'] as num?, decimals: 1)}%',
        clp(v['gastoTallerReal'] as num?),
        clp(v['desgasteTeorico'] as num?),
      ].join(';'));
    }
    sb.writeln('');

    // TABLA DE RUTAS
    sb.writeln('=== MATRIZ DE RENTABILIDAD POR RUTA (MARGEN OP. RUTA) ===');
    sb.writeln('Ruta;Frecuencia;Ingreso Neto;Costo Ruta (Neto);Margen Op. Ruta;Rentabilidad %');
    for (final r in routeStats) {
      sb.writeln([
        txt(r['ruta']?.toString()),
        clp(r['frecuencia'] as num?),
        clp(r['ingreso'] as num?),
        clp(r['costo'] as num?),
        clp(r['margen'] as num?),
        '${dec(r['rentabilidad'] as num?, decimals: 1)}%',
      ].join(';'));
    }
    sb.writeln('');

    // LISTADO DE VIAJES DETALLADOS (estrictamente isRealizadoOperativo para cuadrar con Facturación Neta — CNT-024)
    sb.writeln('=== DETALLE DE VIAJES REALIZADOS DEL MES ===');
    sb.writeln('ID;Fecha;Origen;Destino;Patente;Conductor;Cliente;Guía;KM;Valor Neto;Extras;Sobre-estadía;Total');
    for (final t in realizedTrips) {
      final total = t.value + (t.extraCostos ?? 0) + (t.sobreEstadia ?? 0);
      sb.writeln([
        txt(t.id),
        DateFormat('dd/MM/yyyy').format(t.startDate),
        txt(t.origin),
        txt(t.destination),
        txt(t.vehicleId ?? 'N/A'),
        txt(driverById[t.idChofer] ?? 'Chofer'),
        txt(t.client),
        txt(t.guideNumber ?? ''),
        dec(t.totalKm ?? 0, decimals: 1),
        clp(t.value),
        clp(t.extraCostos ?? 0),
        clp(t.sobreEstadia ?? 0),
        clp(total),
      ].join(';'));
    }

    return ensureCsvUtf8Bom(sb.toString());
  }

  /// Exporta el archivo estructurado para Microsoft Excel / Google Sheets en formato CSV delimitado por punto y coma
  static void exportMonthlyReportExcel({
    required DateTime selectedMonth,
    required CompanyConfigModel config,
    required Map<String, double> summary,
    required List<TripModel> monthlyTrips,
    required List<ExpenseModel> monthlyExpenses,
    required List<VehicleModel> vehicles,
    required List<IncidenciaModel> incidencias,
    required List<UserModel> drivers,
    required List<Map<String, dynamic>> routeStats,
    required List<Map<String, dynamic>> vehicleStats,
    CompanyModel? company,
    String? selectedVehiclePatente,
  }) {
    final csv = buildMonthlyReportCsv(
      selectedMonth: selectedMonth,
      config: config,
      summary: summary,
      monthlyTrips: monthlyTrips,
      monthlyExpenses: monthlyExpenses,
      vehicles: vehicles,
      incidencias: incidencias,
      drivers: drivers,
      routeStats: routeStats,
      vehicleStats: vehicleStats,
      company: company,
      selectedVehiclePatente: selectedVehiclePatente,
    );

    downloadCsvFile(
      'Informe_Mensual_${selectedMonth.year}_${selectedMonth.month}.csv',
      csv,
    );
  }

  static pw.Widget _buildPdfCard(String title, String val, PdfColor bg) {
    return pw.Expanded(
      child: pw.Container(
        padding: const pw.EdgeInsets.all(8),
        decoration: pw.BoxDecoration(color: bg, borderRadius: pw.BorderRadius.circular(6)),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(title, style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey700)),
            pw.SizedBox(height: 2),
            pw.Text(val, style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
          ],
        ),
      ),
    );
  }

  static pw.Widget _pdfRow(String label, String value, {bool isBold = false}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Expanded(
            child: pw.Text(label, style: pw.TextStyle(fontSize: 7.5, fontWeight: isBold ? pw.FontWeight.bold : pw.FontWeight.normal)),
          ),
          pw.Text(value, style: pw.TextStyle(fontSize: 7.5, fontWeight: isBold ? pw.FontWeight.bold : pw.FontWeight.normal)),
        ],
      ),
    );
  }
}
