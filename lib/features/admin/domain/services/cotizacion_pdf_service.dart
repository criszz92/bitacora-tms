import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../../core/utils/app_logger.dart';
import '../../../../core/utils/heirlog_pdf_kit.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../auth/domain/models/company_model.dart';
import '../models/company_config_model.dart';
import '../models/cotizacion_model.dart';

class CotizacionPdfService {
  /// Genera la **Cotización / Proforma de Servicio de Transporte**
  /// unificada sobre [HeirlogPdfKit] (`2E-2`), usando datos 100% dinámicos del tenant.
  static Future<Uint8List> generarProformaPdf({
    required CotizacionModel cotizacion,
    required CompanyConfigModel config,
    CompanyModel? company,
  }) async {
    final pdf = pw.Document();
    final tenantName = HeirlogPdfKit.resolveTenantName(config, company);
    final tenantRut = HeirlogPdfKit.resolveTenantRut(config, company);

    // Intentar cargar logo propio del tenant si existe (fallback automático al vector HEIRLOG)
    pw.MemoryImage? logoImage;
    try {
      if (config.emisorLogoBase64.isNotEmpty) {
        String base64String = config.emisorLogoBase64;
        if (base64String.contains(',')) {
          base64String = base64String.split(',').last;
        }
        base64String = base64String.replaceAll(RegExp(r'\s+'), '');
        final decodedBytes = base64Decode(base64String);
        if (decodedBytes.isNotEmpty) {
          logoImage = pw.MemoryImage(decodedBytes);
        }
      }
    } catch (e) {
      AppLogger.e('Error decodificando logo en PDF', e);
    }

    final dateStr = HeirlogPdfKit.formatDate(cotizacion.createdAt);
    final folioStr = cotizacion.numeroCotizacion.trim().isNotEmpty
        ? cotizacion.numeroCotizacion.trim()
        : 'S/N';

    final tarifaNeta = cotizacion.tarifaPropuesta;
    final iva = tarifaNeta * 0.19;
    final total = tarifaNeta + iva;

    final emisorContacto = <String>[
      if (config.emisorGiro.trim().isNotEmpty) 'Giro: ${config.emisorGiro.trim()}',
      if (config.emisorDireccion.trim().isNotEmpty) config.emisorDireccion.trim(),
      if (config.emisorTelefono.trim().isNotEmpty) 'Tel: ${config.emisorTelefono.trim()}',
      if (config.emisorEmail.trim().isNotEmpty) config.emisorEmail.trim(),
    ].join(' · ');

    final rutaStr =
        '${cotizacion.origen} -> ${cotizacion.destino}${cotizacion.idaYVuelta ? ' (Ida y vuelta)' : ''}';

    final metaRows = <List<HeirlogPdfMetaField>>[
      [
        HeirlogPdfMetaField(label: 'EMISOR', value: tenantName),
        HeirlogPdfMetaField(label: 'RUT', value: tenantRut),
      ],
      if (emisorContacto.isNotEmpty)
        [
          HeirlogPdfMetaField(
            label: 'ANTECEDENTES',
            value: emisorContacto,
            boldValue: false,
          ),
        ],
      if (cotizacion.clienteNombre.trim().isNotEmpty ||
          cotizacion.clienteRut.trim().isNotEmpty)
        [
          HeirlogPdfMetaField(
            label: 'CLIENTE',
            value: cotizacion.clienteNombre.trim().isNotEmpty
                ? cotizacion.clienteNombre.trim()
                : 'Por definir',
          ),
          HeirlogPdfMetaField(
            label: 'RUT CLIENTE',
            value: cotizacion.clienteRut.trim().isNotEmpty
                ? cotizacion.clienteRut.trim()
                : 'Sin RUT',
          ),
        ],
    ];

    final ribbonFields = <HeirlogPdfMetaField>[
      HeirlogPdfMetaField(label: 'Fecha Emisión', value: dateStr),
      HeirlogPdfMetaField(label: 'Validez', value: '15 días corridos'),
      if (cotizacion.clienteContacto.trim().isNotEmpty)
        HeirlogPdfMetaField(
          label: 'Contacto Cliente',
          value: cotizacion.clienteContacto.trim(),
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
          extraTag: 'Cotización $folioStr',
        ),
        build: (pw.Context context) => [
          HeirlogPdfKit.header(
            title: 'Cotización de Servicio de Transporte',
            subtitle: 'Propuesta Comercial de Flete y Operación de Ruta',
            brandSubtitle: 'TMS · COMERCIAL',
            customTenantLogo: logoImage,
            badgeLabel: 'COTIZACIÓN N°',
            badgeValue: folioStr,
            badgeStatus: dateStr,
          ),

          HeirlogPdfKit.metadataBox(
            rows: metaRows,
            ribbonFields: ribbonFields,
          ),

          pw.SizedBox(height: 12),

          HeirlogPdfKit.totalHighlightBanner(
            label: 'Total Cotización (IVA Incluido)',
            amountText: NumberUtils.formatClp(total),
            subtitle:
                'Tarifa Neta ${NumberUtils.formatClp(tarifaNeta)} + IVA (19%) ${NumberUtils.formatClp(iva)}',
          ),

          pw.SizedBox(height: 14),

          HeirlogPdfKit.sectionTitle('Detalle del Servicio Cotizado'),
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.all(10),
            decoration: pw.BoxDecoration(
              color: HeirlogPdfKit.surfaceSoft,
              border: pw.Border.all(color: HeirlogPdfKit.borderLight),
              borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
            ),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                HeirlogPdfKit.vectorIcon(
                  HeirlogPdfIcon.truck,
                  size: 16,
                  color: HeirlogPdfKit.orange,
                ),
                pw.SizedBox(width: 8),
                pw.Expanded(
                  child: pw.Text(
                    HeirlogPdfKit.sanitize('Ruta: $rutaStr'),
                    style: pw.TextStyle(
                      fontSize: 9.5,
                      fontWeight: pw.FontWeight.bold,
                      color: HeirlogPdfKit.charcoal,
                    ),
                  ),
                ),
              ],
            ),
          ),

          pw.SizedBox(height: 14),

          HeirlogPdfKit.sectionTitle('Desglose Económico'),
          HeirlogPdfKit.dottedSummaryBox(
            lines: [
              HeirlogPdfSummaryLine(
                label: 'Servicio de transporte (Tarifa Neta)',
                value: NumberUtils.formatClp(tarifaNeta),
              ),
              HeirlogPdfSummaryLine(
                label: 'Impuesto al Valor Agregado (IVA 19%)',
                value: NumberUtils.formatClp(iva),
              ),
              HeirlogPdfSummaryLine(
                label: 'TOTAL COTIZACIÓN (BRUTO)',
                value: NumberUtils.formatClp(total),
                isBold: true,
                dividerAbove: true,
                valueColor: HeirlogPdfKit.emerald,
              ),
            ],
          ),

          pw.SizedBox(height: 14),

          HeirlogPdfKit.sectionTitle('Términos y Condiciones'),
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.all(10),
            decoration: pw.BoxDecoration(
              color: PdfColors.white,
              border: pw.Border.all(color: HeirlogPdfKit.borderLight),
              borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
            ),
            child: pw.Text(
              HeirlogPdfKit.sanitize(
                'Las eventuales sobreestadías, falsos fletes o cargos extraordinarios no contemplados '
                'en esta cotización se facturarán de forma adicional conforme a tarifario vigente. '
                'Para confirmar el servicio, favor responder con Orden de Compra o aceptación formal. '
                'Cotización válida por 15 días desde la fecha de emisión ($dateStr).',
              ),
              style: const pw.TextStyle(
                fontSize: 8.0,
                color: HeirlogPdfKit.textSecondary,
              ),
              textAlign: pw.TextAlign.justify,
            ),
          ),

          pw.SizedBox(height: 22),

          HeirlogPdfKit.signatureBlock(
            leftTitle: 'Aceptación Cliente / Orden de Compra',
            leftSubtitle: cotizacion.clienteNombre.trim().isNotEmpty
                ? cotizacion.clienteNombre.trim()
                : 'Cliente Mandante',
            leftFootnote: cotizacion.clienteRut.trim().isNotEmpty
                ? 'RUT: ${cotizacion.clienteRut.trim()}'
                : 'Nombre, Firma y Timbre',
            rightTitle: 'Emitido Por',
            rightSubtitle: tenantName,
            rightFootnote: 'RUT: $tenantRut',
          ),
        ],
      ),
    );

    return pdf.save();
  }
}
