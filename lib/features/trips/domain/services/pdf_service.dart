import 'dart:typed_data';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../models/trip_model.dart';
import '../../../auth/domain/models/company_model.dart';
import '../../../auth/domain/models/user_model.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import '../../../../core/utils/heirlog_pdf_kit.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/tms_backbone.dart';

class PdfService {
  /// Genera los bytes del **PDF 01 — Comprobante de Rendición de Viáticos**
  /// unificado sobre [HeirlogPdfKit] con datos dinámicos multi-tenant y bloque
  /// formal de firma/RUT/fecha (`CNT-019`, `CNT-020`, `2E-2`).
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

    // Fuente de Verdad única (estrictamente isRealizadoOperativo)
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

    // En modo POR_JORNADA, determinar viaje principal del día (priorizando viaje Largo si existe — CNT-020)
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

    final tenantName = HeirlogPdfKit.resolveTenantName(config, company);
    final tenantRut = HeirlogPdfKit.resolveTenantRut(config, company);
    final periodStr =
        '${HeirlogPdfKit.formatDate(start)} al ${HeirlogPdfKit.formatDate(end)}';
    final fechaRecepcionStr = fechaPago != null
        ? HeirlogPdfKit.formatDate(fechaPago)
        : '____ / ____ / ________';
    final modalidadStr =
        config.tipoViatico == 'POR_VIAJE' ? 'Por Viaje' : 'Por Jornada Diaria';

    final sortedTrips = List<TripModel>.from(trips)
      ..sort((a, b) => a.startDate.compareTo(b.startDate));

    final tableRows = <List<String>>[];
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
          montoStr = 'Incluido Jornada';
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

      tableRows.add([
        HeirlogPdfKit.formatDate(t.startDate),
        rutaStr,
        clientClean.isNotEmpty ? clientClean : 'General',
        t.vehicleId ?? 'S/P',
        '${km.round()} KM',
        isLong ? 'Largo' : 'Local',
        montoStr,
      ]);
    }

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        footer: (context) => HeirlogPdfKit.footer(
          context,
          tenantName: tenantName,
          tenantRut: tenantRut,
        ),
        build: (pw.Context context) {
          return [
            HeirlogPdfKit.header(
              title: 'Comprobante de Rendición de Viáticos',
              subtitle: '(Art. 41 inc. 2° CT - No Imponible)',
              brandSubtitle: 'TMS · CABINA',
            ),

            HeirlogPdfKit.metadataBox(
              rows: [
                [
                  HeirlogPdfMetaField(label: 'EMPLEADOR', value: tenantName),
                  HeirlogPdfMetaField(label: 'RUT', value: tenantRut),
                ],
                [
                  HeirlogPdfMetaField(label: 'CONDUCTOR', value: user.nombre),
                  HeirlogPdfMetaField(
                    label: 'RUT',
                    value: user.rut ?? 'Sin RUT registrado',
                  ),
                ],
              ],
              ribbonFields: [
                HeirlogPdfMetaField(label: 'PERÍODO', value: periodStr),
                HeirlogPdfMetaField(
                  label: 'Días Rendidos',
                  value: '${activeDays.length}',
                ),
                HeirlogPdfMetaField(
                  label: 'Viajes',
                  value: '${operativoTrips.length}',
                ),
                HeirlogPdfMetaField(label: 'Modalidad', value: modalidadStr),
              ],
            ),

            pw.SizedBox(height: 12),

            HeirlogPdfKit.totalHighlightBanner(
              label: 'Total Viáticos Rendidos',
              amountText: NumberUtils.formatClp(total),
              subtitle:
                  'Art. 41 inc. 2° CT - Asignación No Imponible · Recepción: $fechaRecepcionStr',
            ),

            pw.SizedBox(height: 14),

            HeirlogPdfKit.sectionTitle('Detalle de Viajes Realizados'),

            if (tableRows.isEmpty)
              pw.Container(
                width: double.infinity,
                padding: const pw.EdgeInsets.all(12),
                decoration: pw.BoxDecoration(
                  color: HeirlogPdfKit.surfaceSoft,
                  border: pw.Border.all(color: HeirlogPdfKit.borderLight),
                  borderRadius: const pw.BorderRadius.all(pw.Radius.circular(5)),
                ),
                child: pw.Text(
                  HeirlogPdfKit.sanitize(
                    'No hay viajes registrados en este período.',
                  ),
                  style: const pw.TextStyle(
                    fontSize: 8.5,
                    color: HeirlogPdfKit.textSecondary,
                  ),
                ),
              )
            else
              HeirlogPdfKit.cleanTable(
                context: context,
                headers: const [
                  'Fecha',
                  'Ruta / Misión',
                  'Cliente',
                  'Patente',
                  'KM',
                  'Tipo',
                  'Monto',
                ],
                rows: tableRows,
                cellFontSize: 7.0,
                headerFontSize: 7.4,
                columnWidths: const {
                  0: pw.FixedColumnWidth(48),
                  1: pw.FlexColumnWidth(2.6),
                  2: pw.FlexColumnWidth(1.4),
                  3: pw.FixedColumnWidth(44),
                  4: pw.FixedColumnWidth(38),
                  5: pw.FixedColumnWidth(34),
                  6: pw.FixedColumnWidth(58),
                },
                cellAlignments: const {
                  0: pw.Alignment.centerLeft,
                  1: pw.Alignment.centerLeft,
                  2: pw.Alignment.centerLeft,
                  3: pw.Alignment.center,
                  4: pw.Alignment.centerRight,
                  5: pw.Alignment.center,
                  6: pw.Alignment.centerRight,
                },
              ),

            pw.SizedBox(height: 20),

            HeirlogPdfKit.signatureBlock(
              declaration:
                  'RECIBÍ CONFORME EL MONTO TOTAL DE ${NumberUtils.formatClp(total)}',
              leftTitle: 'Firma Conductor (Recibí Conforme)',
              leftSubtitle: user.nombre,
              leftFootnote:
                  'RUT: ${user.rut ?? '____________________'} · Fecha: $fechaRecepcionStr',
              rightTitle: 'Firma Empleador',
              rightSubtitle: tenantName,
              rightFootnote: 'RUT: $tenantRut',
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
}
