import 'dart:typed_data';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../models/trip_model.dart';
import '../../../auth/domain/models/company_model.dart';
import '../../../auth/domain/models/user_model.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import '../../../../core/constants/app_branding.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/tms_backbone.dart';

class PdfService {
  /// Genera los bytes del comprobante PDF de rendición de viáticos con datos reales del tenant
  /// y bloque formal de Nombre, RUT, Firma del Conductor y Fecha de Recepción (`CNT-019`, `CNT-020`).
  static Future<Uint8List> buildViaticosPdfBytes({
    required UserModel user,
    required DateTime start,
    required DateTime end,
    required List<TripModel> trips,
    required CompanyConfigModel config,
    CompanyModel? company,
    double? montoTotalCongelado,
    DateTime? fechaPago,
  }) async {
    final pdf = pw.Document();

    // Preparar datos desde la Fuente de Verdad única (estrictamente isRealizadoOperativo)
    final operativoTrips = trips.where((t) => t.isRealizadoOperativo).toList();
    final viaticoCalc = TmsBackbone.calculateTripsViaticos(
      trips: trips,
      driver: user,
      config: config,
    );
    final double total = (montoTotalCongelado != null && montoTotalCongelado > 0)
        ? montoTotalCongelado
        : viaticoCalc.total;
    final Set<String> activeDays = {
      for (final t in operativoTrips)
        '${t.startDate.year}-${t.startDate.month}-${t.startDate.day}',
    };

    // En modo POR_JORNADA, determinar qué viaje es el principal del día (priorizando viaje Largo si existe — CNT-020)
    final Map<String, String> dayPrimaryTripId = {};
    final Map<String, double> dayTotalMonto = {};
    if (config.tipoViatico != 'POR_VIAJE') {
      final Map<String, List<TripModel>> byDay = {};
      for (final t in operativoTrips) {
        final dayKey = '${t.startDate.year}-${t.startDate.month}-${t.startDate.day}';
        byDay.putIfAbsent(dayKey, () => []).add(t);
      }
      byDay.forEach((dayKey, dayTrips) {
        final sortedByKm = List<TripModel>.from(dayTrips)
          ..sort((a, b) => (b.totalKm ?? 0.0).compareTo(a.totalKm ?? 0.0));
        dayPrimaryTripId[dayKey] = sortedByKm.first.id;
        dayTotalMonto[dayKey] = dayTrips.fold<double>(
          0.0,
          (acc, t) => acc + (viaticoCalc.perTrip[t.id] ?? 0.0),
        );
      });
    }

    final tenantName = config.resolveEmisorRazonSocial(company);
    final tenantRut = config.resolveEmisorRut(company);
    final periodStr =
        '${start.day.toString().padLeft(2, '0')}/${start.month.toString().padLeft(2, '0')}/${start.year} al ${end.day.toString().padLeft(2, '0')}/${end.month.toString().padLeft(2, '0')}/${end.year}';
    final fechaRecepcionStr = fechaPago != null
        ? '${fechaPago.day.toString().padLeft(2, '0')}/${fechaPago.month.toString().padLeft(2, '0')}/${fechaPago.year}'
        : '____ / ____ / ________';

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.all(36),
        footer: (context) => pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(
              'Página ${context.pageNumber} de ${context.pagesCount} | $tenantName (RUT $tenantRut)',
              style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey600),
            ),
            pw.Text(
              AppBranding.pdfBrandFooter,
              style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey600),
            ),
          ],
        ),
        build: (pw.Context context) {
          return [
            // HEADER CON RAZÓN SOCIAL Y RUT REAL DEL TENANT (`CNT-019`)
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(tenantName, style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold)),
                    pw.Text('RUT Empleador: $tenantRut', style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700)),
                    pw.Text('Comprobante de Rendición de Viáticos (Art. 41 inc. 2° CT - No Imponible)',
                        style: const pw.TextStyle(fontSize: 11, color: PdfColors.grey700)),
                  ],
                ),
                pw.Container(
                  padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: const pw.BoxDecoration(
                    color: PdfColors.grey200,
                    borderRadius: pw.BorderRadius.all(pw.Radius.circular(4)),
                  ),
                  child: pw.Text('Período: $periodStr', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10)),
                ),
              ],
            ),
            pw.SizedBox(height: 18),

            // CONDUCTOR INFO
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
                        pw.Text('Conductor: ${user.nombre}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10.5)),
                        pw.SizedBox(height: 3),
                        pw.Text('RUT Conductor: ${user.rut ?? 'Sin RUT registrado'}', style: const pw.TextStyle(fontSize: 10)),
                      ],
                    ),
                  ),
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text('Modalidad Viático: ${config.tipoViatico == 'POR_VIAJE' ? 'Por Viaje' : 'Por Jornada Diaria'}', style: const pw.TextStyle(fontSize: 10)),
                        pw.SizedBox(height: 3),
                        pw.Text('Fecha de Pago / Recepción: $fechaRecepcionStr', style: const pw.TextStyle(fontSize: 10)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            pw.SizedBox(height: 18),

            // RESUMEN KPI
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                _buildKpiCard('Viajes Realizados', '${operativoTrips.length}'),
                _buildKpiCard('Días Rendidos', '${activeDays.length}'),
                _buildKpiCard('Total Viáticos', NumberUtils.formatClp(total), color: PdfColors.green100),
              ],
            ),
            pw.SizedBox(height: 18),

            // DETALLE DE VIAJES
            pw.Text('Detalle de Viajes Realizados', style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
            pw.SizedBox(height: 8),
            if (trips.isEmpty)
              pw.Text('No hay viajes registrados en este periodo.', style: const pw.TextStyle(fontSize: 12))
            else
              pw.TableHelper.fromTextArray(
                context: context,
                headers: ['Fecha', 'Ruta / Misión', 'Cliente / Faena', 'Patente', 'KM', 'Tipo', 'Monto Asignado'],
                headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9),
                cellStyle: const pw.TextStyle(fontSize: 8.5),
                cellAlignment: pw.Alignment.centerLeft,
                columnWidths: {
                  0: const pw.FixedColumnWidth(55),
                  1: const pw.FlexColumnWidth(2.5),
                  2: const pw.FlexColumnWidth(2.0),
                  3: const pw.FixedColumnWidth(50),
                  4: const pw.FixedColumnWidth(42),
                  5: const pw.FixedColumnWidth(45),
                  6: const pw.FixedColumnWidth(72),
                },
                data: () {
                  final List<List<String>> rows = [];
                  final sortedTrips = List<TripModel>.from(trips)
                    ..sort((a, b) => a.startDate.compareTo(b.startDate));

                  for (final t in sortedTrips) {
                    final km = t.totalKm ?? 0.0;
                    final isLong = km >= config.umbralKilometrosViatico;
                    final dayKey = '${t.startDate.year}-${t.startDate.month}-${t.startDate.day}';
                    String montoStr = '';

                    if (!t.isRealizadoOperativo) {
                      montoStr = !t.isOperativo ? 'No operativo (\$0)' : '${t.status} (\$0)';
                    } else if (config.tipoViatico == 'POR_VIAJE') {
                      montoStr = NumberUtils.formatClp(viaticoCalc.perTrip[t.id] ?? 0.0);
                    } else {
                      if (dayPrimaryTripId[dayKey] == t.id) {
                        montoStr = NumberUtils.formatClp(dayTotalMonto[dayKey] ?? 0.0);
                      } else {
                        montoStr = 'Incluido en Jornada';
                      }
                    }

                    final clientClean = t.client.trim();
                    final originClean = t.origin.trim();
                    final destClean = t.destination.trim();

                    String rutaStr = '$originClean -> $destClean';
                    if (clientClean.isNotEmpty &&
                        !clientClean.toLowerCase().contains('retiro') &&
                        !clientClean.toLowerCase().contains('mantenimiento') &&
                        clientClean != originClean &&
                        clientClean != destClean) {
                      rutaStr = '$originClean -> $clientClean -> $destClean';
                    }

                    rows.add([
                      '${t.startDate.day}/${t.startDate.month}/${t.startDate.year}',
                      rutaStr,
                      clientClean.isNotEmpty ? clientClean : 'General',
                      t.vehicleId ?? 'S/P',
                      '${km.round()} KM',
                      isLong ? 'Largo' : 'Local',
                      montoStr,
                    ]);
                  }
                  return rows;
                }(),
              ),

            pw.SizedBox(height: 28),

            // BLOQUE FORMAL DE NOMBRE, RUT, FIRMA Y FECHA DE RECEPCIÓN (`CNT-019`)
            pw.Container(
              padding: const pw.EdgeInsets.all(12),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(color: PdfColors.grey400),
                borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
              ),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
                crossAxisAlignment: pw.CrossAxisAlignment.end,
                children: [
                  pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text('Recibí conforme el monto total de ${NumberUtils.formatClp(total)} por concepto de viáticos.',
                          style: const pw.TextStyle(fontSize: 9)),
                      pw.SizedBox(height: 6),
                      pw.Text('Nombre Conductor: ${user.nombre}', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold)),
                      pw.Text('RUT Conductor: ${user.rut ?? '______________________'}', style: const pw.TextStyle(fontSize: 9)),
                      pw.Text('Fecha de Recepción: $fechaRecepcionStr', style: const pw.TextStyle(fontSize: 9)),
                    ],
                  ),
                  pw.Column(
                    children: [
                      pw.SizedBox(height: 24),
                      pw.Container(width: 170, height: 1, color: PdfColors.black),
                      pw.SizedBox(height: 5),
                      pw.Text('Firma del Conductor', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold)),
                      pw.Text('Recibí Conforme', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
                    ],
                  ),
                  pw.Column(
                    children: [
                      pw.SizedBox(height: 24),
                      pw.Container(width: 170, height: 1, color: PdfColors.black),
                      pw.SizedBox(height: 5),
                      pw.Text(tenantName, style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold)),
                      pw.Text('RUT: $tenantRut', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
                    ],
                  ),
                ],
              ),
            ),
          ];
        },
      ),
    );

    return pdf.save();
  }

  static Future<void> generateAndShareViaticosPdf(
    UserModel user,
    DateTime start,
    DateTime end,
    List<TripModel> trips,
    CompanyConfigModel config, {
    CompanyModel? company,
    double? montoTotalCongelado,
    DateTime? fechaPago,
  }) async {
    final bytes = await buildViaticosPdfBytes(
      user: user,
      start: start,
      end: end,
      trips: trips,
      config: config,
      company: company,
      montoTotalCongelado: montoTotalCongelado,
      fechaPago: fechaPago,
    );

    await Printing.sharePdf(
      bytes: bytes,
      filename: 'Rendicion_Viaticos_${user.nombre.replaceAll(' ', '_')}.pdf',
    );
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

