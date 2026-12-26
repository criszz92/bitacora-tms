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
import '../../../../core/utils/heirlog_pdf_kit.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/file_downloader.dart';

class MonthlyReportExporter {
  /// Construye los bytes del **PDF 06 — Informe Financiero y Operacional Mensual**
  /// unificado sobre [HeirlogPdfKit] (`CNT-019`, `CNT-022`, `CNT-023`, `CNT-024`, `2E-2`).
  ///
  /// - Usa `pw.MultiPage` para tolerar meses con decenas/cientos de viajes sin overflow.
  /// - Protege `h['f29Empresa']` / `h['f29']` ante `null` (`CNT-024`).
  /// - Homologa comparativa histórica en base 100% NETA (`CNT-023`).
  /// - Estampa Razón Social/RUT dinámicos del tenant y rótulo `BORRADOR TRIBUTARIO REFERENCIAL`.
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
    final monthName = HeirlogPdfKit.formatMonthYearEs(selectedMonth);
    final tenantName = HeirlogPdfKit.resolveTenantName(config, company);
    final tenantRut = HeirlogPdfKit.resolveTenantRut(config, company);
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

    // Barras horizontales de principales rutas por facturación neta
    final topRouteBars = routeStats
        .where((r) => safeNum(r['ingreso']) > 0)
        .map(
          (r) => HeirlogPdfBarItem(
            label: (r['ruta'] ?? '-').toString(),
            value: safeNum(r['ingreso']),
            valueLabel: NumberUtils.formatClp(safeNum(r['ingreso'])),
            secondaryLabel: '${r['frecuencia'] ?? 0} vtas',
          ),
        )
        .toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(26),
        footer: (context) => HeirlogPdfKit.footer(
          context,
          tenantName: tenantName,
          tenantRut: tenantRut,
          extraTag: 'Informe $monthName',
        ),
        build: (context) => [
          HeirlogPdfKit.header(
            topNoticeBanner: ChileanFinancialCalculator.borradorTributarioBanner,
            title: 'Informe Financiero y Operacional Mensual',
            subtitle: selectedVehiclePatente != null
                ? 'RESUMEN EJECUTIVO · FILTRO UNIDAD: $selectedVehiclePatente · $monthName'
                : 'RESUMEN EJECUTIVO DE RESULTADO OPERATIVO, F29 Y FLOTA · $monthName',
            brandSubtitle: 'TMS · DIRECCIÓN',
            badgeLabel: 'PERÍODO REFERENCIAL',
            badgeValue: monthName,
          ),

          HeirlogPdfKit.metadataBox(
            rows: [
              [
                HeirlogPdfMetaField(label: 'EMPRESA', value: tenantName),
                HeirlogPdfMetaField(label: 'RUT', value: tenantRut),
              ],
              if (config.emisorGiro.trim().isNotEmpty ||
                  selectedVehiclePatente != null)
                [
                  HeirlogPdfMetaField(
                    label: 'GIRO',
                    value: config.emisorGiro.trim().isNotEmpty
                        ? config.emisorGiro.trim()
                        : 'Transporte de carga por carretera',
                    boldValue: false,
                  ),
                  HeirlogPdfMetaField(
                    label: 'ALCANCE',
                    value: selectedVehiclePatente != null
                        ? 'Unidad $selectedVehiclePatente'
                        : 'Flota Completa (${vehicles.length} uds.)',
                  ),
                ],
            ],
          ),

          pw.SizedBox(height: 12),

          // Tarjetas KPI 2x2 con íconos SVG puros
          HeirlogPdfKit.kpiGrid2x2([
            HeirlogPdfKpiItem(
              label: 'Viajes Realizados',
              value: '$totalViajes',
              icon: HeirlogPdfIcon.truck,
            ),
            HeirlogPdfKpiItem(
              label: 'Kilometraje Flota',
              value: '${NumberUtils.formatCurrency(summary['totalKmFlota'] ?? 0)} KM',
              icon: HeirlogPdfIcon.calendar,
            ),
            HeirlogPdfKpiItem(
              label: 'Margen Neto Empresa',
              value: '${(summary['margenOperacional'] ?? 0).toStringAsFixed(1)}%',
              icon: HeirlogPdfIcon.checkCircle,
              accentColor: HeirlogPdfKit.emerald,
              softBgColor: HeirlogPdfKit.emeraldSoft,
              footnote: NumberUtils.formatClp(summary['resultadoOperacional'] ?? 0),
            ),
            HeirlogPdfKpiItem(
              label: 'Disponible Libre Caja',
              value: NumberUtils.formatClp(summary['flujoCajaReal'] ?? 0),
              icon: HeirlogPdfIcon.cash,
              accentColor: HeirlogPdfKit.emerald,
              softBgColor: HeirlogPdfKit.emeraldSoft,
            ),
          ]),

          pw.SizedBox(height: 12),

          // 3 Bloques Financieros en tarjetas limpias sobre fondo blanco
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                child: _financialBlockCard(
                  title: '1. RESULTADO OPERATIVO (P&L NETO)',
                  accentColor: HeirlogPdfKit.info,
                  rows: [
                    ('Facturación Neta:', NumberUtils.formatClp(summary['ingresosNetos'] ?? 0), false),
                    ('(-) Gastos Op. Netos:', NumberUtils.formatClp(-(summary['gastosNetos'] ?? 0)), false),
                    ('(-) Costos de Personal:', NumberUtils.formatClp(-(summary['costosPersonal'] ?? 0)), false),
                    ('MARGEN NETO:', NumberUtils.formatClp(summary['resultadoOperacional'] ?? 0), true),
                  ],
                ),
              ),
              pw.SizedBox(width: 8),
              pw.Expanded(
                child: _financialBlockCard(
                  title: '2. BORRADOR F29 (REFERENCIAL)',
                  accentColor: HeirlogPdfKit.orange,
                  rows: [
                    ('IVA Débito (19%):', NumberUtils.formatClp(summary['ivaDebito'] ?? 0), false),
                    ('(-) IVA Crédito:', NumberUtils.formatClp(-(summary['ivaCredito'] ?? 0)), false),
                    ('(-) IEPD Recuperable:', NumberUtils.formatClp(-(summary['recuperacionDiesel'] ?? 0)), false),
                    if ((summary['remanenteAnterior'] ?? 0) > 0)
                      ('(-) Remanente Ant.:', NumberUtils.formatClp(-(summary['remanenteAnterior'] ?? 0)), false),
                    ('(+) PPM Obligatorio:', NumberUtils.formatClp(summary['ppmObligatorio'] ?? 0), false),
                    ('F29 EST. A PAGAR:', NumberUtils.formatClp(summary['totalF29Pagar'] ?? 0), true),
                    if ((summary['nuevoRemanenteFavor'] ?? 0) > 0)
                      ('Remanente Mes Sig.:', NumberUtils.formatClp(summary['nuevoRemanenteFavor'] ?? 0), true),
                  ],
                ),
              ),
              pw.SizedBox(width: 8),
              pw.Expanded(
                child: _financialBlockCard(
                  title: '3. CONCILIACIÓN DE CAJA REAL',
                  accentColor: HeirlogPdfKit.emerald,
                  rows: [
                    ('Cobrado Bruto:', NumberUtils.formatClp(summary['ingresosBrutos'] ?? 0), false),
                    ('(-) Desembolsos Brutos:', NumberUtils.formatClp(-(summary['gastosBrutos'] ?? 0)), false),
                    ('(-) Sueldos / Leyes:', NumberUtils.formatClp(-(summary['costosPersonal'] ?? 0)), false),
                    ('(-) F29 estimado:', NumberUtils.formatClp(-(summary['totalF29Pagar'] ?? 0)), false),
                    ('DISP. CON IVA:', NumberUtils.formatClp(summary['flujoCajaReal'] ?? 0), true),
                    ('DISP. SIN IVA:', NumberUtils.formatClp(summary['flujoCajaSinIva'] ?? 0), true),
                  ],
                ),
              ),
            ],
          ),

          if (topRouteBars.isNotEmpty) ...[
            pw.SizedBox(height: 12),
            HeirlogPdfKit.horizontalBarChart(
              title: 'Principales Rutas por Facturación Neta',
              items: topRouteBars,
              maxItems: 6,
            ),
          ],

          // Comparativa Trimestral Histórica (Base 100% NETA + fix null-safe f29Empresa — CNT-023 / CNT-024)
          if (history3Months.isNotEmpty) ...[
            pw.SizedBox(height: 14),
            HeirlogPdfKit.sectionTitle('Comparativa Histórica Reciente (Base Neta Homogénea)'),
            HeirlogPdfKit.cleanTable(
              context: context,
              headers: const [
                'Mes',
                'Viajes',
                'Facturación Neta',
                'Costos Op. Netos',
                'Margen Neto',
                'F29 Empresa',
                'Caja Libre',
              ],
              rows: history3Months.map((h) {
                final costosOpNetos =
                    safeNum(h['gastosNetos']) + safeNum(h['costosPersonal']);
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
              headerFontSize: 7.1,
              cellFontSize: 6.9,
              cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
              cellAlignments: const {
                0: pw.Alignment.centerLeft,
                1: pw.Alignment.centerRight,
                2: pw.Alignment.centerRight,
                3: pw.Alignment.centerRight,
                4: pw.Alignment.centerRight,
                5: pw.Alignment.centerRight,
                6: pw.Alignment.centerRight,
              },
            ),
          ],

          // Radiografía por Unidad
          if (vehicleStats.isNotEmpty) ...[
            pw.SizedBox(height: 14),
            HeirlogPdfKit.sectionTitle(
              'Radiografía por Unidad / Camión (Disponibilidad y Costo Neto)',
            ),
            HeirlogPdfKit.cleanTable(
              context: context,
              headers: const [
                'Patente',
                'KM',
                'Viajes',
                'Litros',
                'Km/L',
                'Días Taller',
                'Disp. %',
                'Taller Neto',
                'Desgaste',
              ],
              rows: vehicleStats
                  .map(
                    (v) => [
                      (v['patente'] ?? '-').toString(),
                      NumberUtils.formatCurrency(safeNum(v['km'])),
                      '${v['viajes'] ?? 0}',
                      '${safeNum(v['litros']).toStringAsFixed(0)} L',
                      safeNum(v['rendimiento']).toStringAsFixed(2),
                      '${v['diasTaller'] ?? 0} d',
                      '${safeNum(v['tasaDisponibilidad']).toStringAsFixed(1)}%',
                      NumberUtils.formatClp(safeNum(v['gastoTallerReal'])),
                      NumberUtils.formatClp(safeNum(v['desgasteTeorico'])),
                    ],
                  )
                  .toList(),
              headerFontSize: 6.9,
              cellFontSize: 6.7,
              cellPadding: const pw.EdgeInsets.symmetric(horizontal: 3.5, vertical: 3),
              cellAlignments: const {
                0: pw.Alignment.centerLeft,
                1: pw.Alignment.centerRight,
                2: pw.Alignment.centerRight,
                3: pw.Alignment.centerRight,
                4: pw.Alignment.centerRight,
                5: pw.Alignment.centerRight,
                6: pw.Alignment.centerRight,
                7: pw.Alignment.centerRight,
                8: pw.Alignment.centerRight,
              },
            ),
          ],

          // Matriz de Rentabilidad por Ruta
          if (routeStats.isNotEmpty) ...[
            pw.SizedBox(height: 14),
            HeirlogPdfKit.sectionTitle(
              'Matriz de Rentabilidad por Ruta (Margen Op. Ruta - Sin Gastos Grales.)',
            ),
            HeirlogPdfKit.cleanTable(
              context: context,
              headers: const [
                'Ruta (Origen -> Destino)',
                'Vueltas',
                'Facturación Neta',
                'Costo Ruta (Neto)',
                'Margen Op. Ruta',
                'Rentab. %',
              ],
              rows: routeStats
                  .map(
                    (r) => [
                      (r['ruta'] ?? '-').toString(),
                      '${r['frecuencia'] ?? 0}',
                      NumberUtils.formatClp(safeNum(r['ingreso'])),
                      NumberUtils.formatClp(safeNum(r['costo'])),
                      NumberUtils.formatClp(safeNum(r['margen'])),
                      '${safeNum(r['rentabilidad']).toStringAsFixed(1)}%',
                    ],
                  )
                  .toList(),
              headerFontSize: 7.1,
              cellFontSize: 6.9,
              cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
              cellAlignments: const {
                0: pw.Alignment.centerLeft,
                1: pw.Alignment.centerRight,
                2: pw.Alignment.centerRight,
                3: pw.Alignment.centerRight,
                4: pw.Alignment.centerRight,
                5: pw.Alignment.centerRight,
              },
            ),
          ],

          // Incidencias y Mantenciones en Taller
          if (monthIncidencias.isNotEmpty) ...[
            pw.SizedBox(height: 14),
            HeirlogPdfKit.sectionTitle('Incidencias y Mantenciones en Taller del Período'),
            HeirlogPdfKit.cleanTable(
              context: context,
              headers: const [
                'Fecha',
                'Patente',
                'Tipo',
                'Descripción / Trabajo',
                'Proveedor Taller',
                'Días Mes',
                'Costo',
              ],
              rows: monthIncidencias.map((i) {
                final dias = ChileanHolidays.getDiasDetenidosHabiles(
                  i.fechaIngresoTaller ?? i.fecha,
                  i.fechaResolucion,
                  clampStart: monthStart,
                  clampEnd: monthLastDay,
                );
                return [
                  HeirlogPdfKit.formatDate(i.fecha),
                  i.vehiclePatente,
                  i.tipo,
                  i.descripcion,
                  i.tallerProveedor ?? 'N/A',
                  '$dias días',
                  i.costoReparacion != null
                      ? NumberUtils.formatClp(i.costoReparacion)
                      : 'Sin costo',
                ];
              }).toList(),
              headerFontSize: 7.0,
              cellFontSize: 6.8,
              cellPadding: const pw.EdgeInsets.symmetric(horizontal: 3.5, vertical: 3),
              cellAlignments: const {
                0: pw.Alignment.centerLeft,
                1: pw.Alignment.center,
                2: pw.Alignment.center,
                3: pw.Alignment.centerLeft,
                4: pw.Alignment.centerLeft,
                5: pw.Alignment.centerRight,
                6: pw.Alignment.centerRight,
              },
            ),
          ],

          // Anexo de Viajes Realizados (paginado seguro vía MultiPage — CNT-024)
          if (realizedTrips.isNotEmpty) ...[
            pw.SizedBox(height: 14),
            HeirlogPdfKit.sectionTitle(
              'Detalle de Viajes Realizados (${realizedTrips.length})',
            ),
            HeirlogPdfKit.cleanTable(
              context: context,
              headers: const [
                'Fecha',
                'Origen -> Destino',
                'Cliente',
                'Patente',
                'Conductor',
                'KM',
                'Neto',
              ],
              rows: realizedTrips.map((t) {
                final total = t.value + (t.extraCostos ?? 0) + (t.sobreEstadia ?? 0);
                return [
                  HeirlogPdfKit.formatDate(t.startDate),
                  '${t.origin} -> ${t.destination}',
                  t.client.isEmpty ? 'Sin cliente' : t.client,
                  t.vehicleId ?? 'N/A',
                  driverById[t.idChofer] ?? 'Chofer',
                  '${(t.totalKm ?? 0).round()}',
                  NumberUtils.formatClp(total),
                ];
              }).toList(),
              headerFontSize: 7.0,
              cellFontSize: 6.6,
              cellPadding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 2.5),
              cellAlignments: const {
                0: pw.Alignment.centerLeft,
                1: pw.Alignment.centerLeft,
                2: pw.Alignment.centerLeft,
                3: pw.Alignment.center,
                4: pw.Alignment.centerLeft,
                5: pw.Alignment.centerRight,
                6: pw.Alignment.centerRight,
              },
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
    String dec(num? v, {int decimals = 1}) =>
        NumberUtils.formatCsvDecimal(v, decimals: decimals);

    final tenantName = config.resolveEmisorRazonSocial(company);
    final tenantRut = config.resolveEmisorRut(company);
    final periodLabel =
        DateFormat('MMMM yyyy', 'es_CL').format(selectedMonth).toUpperCase();
    final realizedTrips =
        monthlyTrips.where((t) => t.isRealizadoOperativo).toList();
    final driverById = {for (final d in drivers) d.uid: d.nombre};

    final sb = StringBuffer();
    sb.write('\uFEFF');

    sb.writeln(
      '${txt(ChileanFinancialCalculator.borradorTributarioBanner)};Periodo:;${txt(periodLabel)}',
    );
    sb.writeln(
      'Empresa:;${txt(tenantName)};RUT:;${txt(tenantRut)}${selectedVehiclePatente != null ? ';Filtro Unidad:;${txt(selectedVehiclePatente)}' : ''}',
    );
    sb.writeln('');

    // BLOQUE FINANCIERO (redondeo .round() consistente con PDF — CNT-011)
    sb.writeln('=== RESUMEN FINANCIERO (P&L NETO Y BORRADOR F29) ===');
    sb.writeln('Concepto;Monto (CLP);Notas');
    sb.writeln(
      'Facturación Neta Fletes;${clp(summary['ingresosNetos'])};Ingreso operacional puro (viajes realizados)',
    );
    sb.writeln(
      '(-) Gastos Operacionales Netos;${clp(-(summary['gastosNetos'] ?? 0))};Combustible y otros netos + peajes',
    );
    sb.writeln(
      '(-) Costos de Personal (Haberes+Leyes);${clp(-(summary['costosPersonal'] ?? 0))};Sueldos e imposiciones',
    );
    sb.writeln(
      'MARGEN NETO EMPRESA (EBITDA);${clp(summary['resultadoOperacional'])};Margen %: ${dec(summary['margenOperacional'])}%',
    );
    sb.writeln(
      'IVA Débito Fiscal (19%);${clp(summary['ivaDebito'])};IVA ventas',
    );
    sb.writeln(
      '(-) IVA Crédito Compras;${clp(-(summary['ivaCredito'] ?? 0))};IVA facturas afectas',
    );
    sb.writeln(
      '(-) Recuperación IEPD Diésel;${clp(-(summary['recuperacionDiesel'] ?? 0))};Ley 19.764 / Auxiliar Genset',
    );
    sb.writeln(
      '(-) Remanente IVA Anterior;${clp(-(summary['remanenteAnterior'] ?? 0))};Saldo a favor anterior reajustado UTM',
    );
    sb.writeln(
      '(+) PPM Obligatorio;${clp(summary['ppmObligatorio'])};Pago provisional',
    );
    sb.writeln(
      'TOTAL ESTIMADO A PAGAR F29 (DÍA 20);${clp(summary['totalF29Pagar'])};Borrador referencial validar con contador',
    );
    sb.writeln(
      'Remanente a Favor Mes Siguiente;${clp(summary['nuevoRemanenteFavor'])};Pasa al próximo mes en UTM',
    );
    sb.writeln(
      'Disponible Caja Banco (CON IVA);${clp(summary['flujoCajaReal'])};Flujo de caja con IVA',
    );
    sb.writeln(
      'Disponible Caja Banco (SIN IVA);${clp(summary['flujoCajaSinIva'])};Operación neta post-PPM',
    );
    sb.writeln('');

    // TABLA POR CAMIÓN
    sb.writeln('=== RADIOGRAFÍA DE LA FLOTA Y DÍAS DETENIDO ===');
    sb.writeln(
      'Patente;Marca;KM Recorridos;Viajes;Litros Diésel;Km/Litro;Días Taller (Lun-Sáb);Tasa Disponibilidad %;Gasto Real Taller (Neto);Desgaste Teórico',
    );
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

    // LISTADO DE VIAJES DETALLADOS (estrictamente isRealizadoOperativo — CNT-024)
    sb.writeln('=== DETALLE DE VIAJES REALIZADOS DEL MES ===');
    sb.writeln(
      'ID;Fecha;Origen;Destino;Patente;Conductor;Cliente;Guía;KM;Valor Neto;Extras;Sobre-estadía;Total',
    );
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

  static pw.Widget _financialBlockCard({
    required String title,
    required PdfColor accentColor,
    required List<(String, String, bool)> rows,
  }) {
    return pw.Container(
      padding: const pw.EdgeInsets.all(9),
      decoration: pw.BoxDecoration(
        color: PdfColors.white,
        border: pw.Border.all(color: HeirlogPdfKit.borderLight, width: 0.9),
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            HeirlogPdfKit.sanitize(title),
            style: pw.TextStyle(
              fontSize: 7.4,
              fontWeight: pw.FontWeight.bold,
              color: accentColor,
            ),
          ),
          pw.SizedBox(height: 5),
          pw.Container(height: 0.6, color: HeirlogPdfKit.borderLight),
          pw.SizedBox(height: 5),
          for (final row in rows)
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Expanded(
                    child: pw.Text(
                      HeirlogPdfKit.sanitize(row.$1),
                      style: pw.TextStyle(
                        fontSize: 7.2,
                        fontWeight:
                            row.$3 ? pw.FontWeight.bold : pw.FontWeight.normal,
                        color: row.$3
                            ? HeirlogPdfKit.charcoal
                            : HeirlogPdfKit.textSecondary,
                      ),
                    ),
                  ),
                  pw.SizedBox(width: 4),
                  pw.Text(
                    HeirlogPdfKit.sanitize(row.$2),
                    style: pw.TextStyle(
                      fontSize: 7.2,
                      fontWeight:
                          row.$3 ? pw.FontWeight.bold : pw.FontWeight.normal,
                      color: row.$3
                          ? HeirlogPdfKit.charcoal
                          : HeirlogPdfKit.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
