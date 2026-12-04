import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:intl/intl.dart';
import '../models/trip_model.dart';
import '../../../auth/domain/models/user_model.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import '../../../../core/utils/tms_backbone.dart';

class PdfService {
  static Future<void> generateAndShareViaticosPdf(
    UserModel user, 
    DateTime start, 
    DateTime end, 
    List<TripModel> trips,
    CompanyConfigModel config,
  ) async {
    final pdf = pw.Document();
    final currency = NumberFormat.currency(locale: 'es_CL', symbol: '\$', decimalDigits: 0);
    
    // Preparar datos desde la Fuente de Verdad única (respeta isOperativo y config.tipoViatico)
    final operativoTrips = trips.where((t) => t.isOperativo).toList();
    final viaticoCalc = TmsBackbone.calculateTripsViaticos(
      trips: trips,
      driver: user,
      config: config,
    );
    final double total = viaticoCalc.total;
    final Set<String> activeDays = {
      for (final t in operativoTrips)
        '${t.startDate.year}-${t.startDate.month}-${t.startDate.day}',
    };
    
    final periodStr = '${start.day}/${start.month}/${start.year} al ${end.day}/${end.month}/${end.year}';

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.all(40),
        build: (pw.Context context) {
          return [
            // HEADER
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text('HEIRLOG-TMS', style: pw.TextStyle(fontSize: 24, fontWeight: pw.FontWeight.bold)),
                    pw.Text('Rendición de Viáticos', style: const pw.TextStyle(fontSize: 14, color: PdfColors.grey700)),
                  ],
                ),
                pw.Container(
                  padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: pw.BoxDecoration(
                    color: PdfColors.grey200,
                    borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
                  ),
                  child: pw.Text('Período: $periodStr', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
                ),
              ],
            ),
            pw.SizedBox(height: 30),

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
                        pw.Text('Conductor: ${user.nombre}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
                        pw.SizedBox(height: 4),
                        pw.Text('Empresa ID: ${user.idEmpresa}'),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            pw.SizedBox(height: 30),

            // RESUMEN KPI
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                _buildKpiCard('Total Viajes', '${operativoTrips.length}'),
                _buildKpiCard('Total Días Rendidos', '${activeDays.length}'),
                _buildKpiCard('Total a Pagar', currency.format(total), color: PdfColors.green100),
              ],
            ),
            pw.SizedBox(height: 30),

            // DETALLE DE VIAJES
            pw.Text('Detalle de Viajes Realizados', style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold)),
            pw.SizedBox(height: 10),
            if (trips.isEmpty)
               pw.Text('No hay viajes registrados en este periodo.', style: const pw.TextStyle(fontSize: 14))
            else
                pw.TableHelper.fromTextArray(
                  context: context,
                  headers: ['Fecha', 'Ruta / Misión', 'Cliente / Faena', 'Patente', 'KM', 'Tipo', 'Monto Asignado'],
                  headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9),
                  cellStyle: const pw.TextStyle(fontSize: 8.5),
                  cellAlignment: pw.Alignment.centerLeft,
                  columnWidths: {
                    0: const pw.FixedColumnWidth(55),  // Fecha
                    1: const pw.FlexColumnWidth(2.5),  // Ruta / Misión (Inicio -> Fin)
                    2: const pw.FlexColumnWidth(2.0),  // Cliente / Faena
                    3: const pw.FixedColumnWidth(50),  // Patente
                    4: const pw.FixedColumnWidth(42),  // KM
                    5: const pw.FixedColumnWidth(40),  // Tipo (Local/Largo)
                    6: const pw.FixedColumnWidth(65),  // Monto Asignado
                  },
                  data: () {
                    final List<List<String>> rows = [];
                    final Map<String, bool> dayHasPaid = {};

                    // Asegurarnos de que los viajes estén ordenados cronológicamente
                    final sortedTrips = List<TripModel>.from(trips)
                      ..sort((a, b) => a.startDate.compareTo(b.startDate));

                    for (var t in sortedTrips) {
                      final km = t.totalKm ?? 0.0;
                      final isLong = km >= config.umbralKilometrosViatico;
                      final dayKey = '${t.startDate.year}-${t.startDate.month}-${t.startDate.day}';
                      String montoStr = '';

                      if (!t.isOperativo) {
                        montoStr = 'No operativo (\$0)';
                      } else if (config.tipoViatico == 'POR_VIAJE') {
                        montoStr = currency.format(viaticoCalc.perTrip[t.id] ?? 0.0);
                      } else {
                        if (dayHasPaid.containsKey(dayKey)) {
                          montoStr = 'Incluido en Jornada';
                        } else {
                          final dayOpCount = sortedTrips.where((tri) =>
                              tri.isOperativo &&
                              '${tri.startDate.year}-${tri.startDate.month}-${tri.startDate.day}' == dayKey).length;
                          final montoDia = (viaticoCalc.perTrip[t.id] ?? 0.0) * (dayOpCount > 0 ? dayOpCount : 1);
                          montoStr = currency.format(montoDia);
                          dayHasPaid[dayKey] = true;
                        }
                      }

                      // Armado de Ruta completa de 3 puntos (INICIO -> CLIENTE -> DESTINO)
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
                        '${km.toStringAsFixed(0)} KM',
                        isLong ? 'Largo' : 'Local',
                        montoStr
                      ]);
                    }
                    return rows;
                  }(),
                ),
            
            pw.SizedBox(height: 30),
            
            pw.Center(
               child: pw.Text('Documento generado automáticamente por HEIRLOG-TMS (powered by Bitácora)', style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700))
            )
          ];
        },
      ),
    );

    final bytes = await pdf.save();
    
    await Printing.sharePdf(
        bytes: bytes, 
        filename: 'Rendicion_Viaticos_${user.nombre.replaceAll(' ', '_')}.pdf'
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

