import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../../features/admin/domain/models/company_config_model.dart';
import '../../features/auth/domain/models/company_model.dart';

/// Íconos vectoriales puros (`pw.SvgImage`) para la Suite PDF Corporativa HEIRLOG.
/// Evita emojis Unicode y garantiza nitidez vectorial con peso ~0 KB en el APK.
enum HeirlogPdfIcon {
  checkCircle,
  briefcase,
  user,
  truck,
  cash,
  document,
  wrench,
  calendar,
  alert,
}

/// Par clave-valor para cajas de metadatos corporativas.
class HeirlogPdfMetaField {
  final String label;
  final String value;
  final bool boldValue;
  final PdfColor? valueColor;

  const HeirlogPdfMetaField({
    required this.label,
    required this.value,
    this.boldValue = true,
    this.valueColor,
  });
}

/// Tarjeta KPI para grillas 2×2 o filas horizontales.
class HeirlogPdfKpiItem {
  final String label;
  final String value;
  final HeirlogPdfIcon icon;
  final PdfColor? accentColor;
  final PdfColor? softBgColor;
  final String? footnote;

  const HeirlogPdfKpiItem({
    required this.label,
    required this.value,
    required this.icon,
    this.accentColor,
    this.softBgColor,
    this.footnote,
  });
}

/// Ítem para gráfico nativo de barras horizontales (ej. Desglose por Cliente/Unidad).
class HeirlogPdfBarItem {
  final String label;
  final double value;
  final String valueLabel;
  final String? secondaryLabel;

  const HeirlogPdfBarItem({
    required this.label,
    required this.value,
    required this.valueLabel,
    this.secondaryLabel,
  });
}

/// Línea resumen con guía punteada (`Concepto ................... $1.234.567`).
class HeirlogPdfSummaryLine {
  final String label;
  final String value;
  final bool isBold;
  final bool isSubItem;
  final PdfColor? valueColor;
  final bool dividerAbove;

  const HeirlogPdfSummaryLine({
    required this.label,
    required this.value,
    this.isBold = false,
    this.isSubItem = false,
    this.valueColor,
    this.dividerAbove = false,
  });
}

/// Kit corporativo unificado de generación PDF de HEIRLOG TMS (Bloque `2E-2`).
///
/// Estándar visual listo para impresión sobre papel blanco:
/// - Tipografía carbón (`#181A1F` / `#374151`), bordes finos gris claro (`#E5E7EB`).
/// - Acento corporativo naranjo HEIRLOG (`#EA580C` / `#F97316`).
/// - Banda destacada de totales en verde esmeralda (`#059669` / `#ECFDF5`).
/// - 100% sanitizado a Latin-1 compatible con Helvetica (cero emojis y cero glifos rotos).
/// - Formato horario obligatorio 24 horas (`DD/MM/YYYY HH:mm`) y datos multi-tenant dinámicos.
class HeirlogPdfKit {
  HeirlogPdfKit._();

  // ── Paleta corporativa de impresión (fondo blanco) ─────────────────────────
  static const PdfColor charcoal = PdfColor.fromInt(0xFF181A1F);
  static const PdfColor textPrimary = PdfColor.fromInt(0xFF1F2937);
  static const PdfColor textSecondary = PdfColor.fromInt(0xFF4B5563);
  static const PdfColor textMuted = PdfColor.fromInt(0xFF6B7280);
  static const PdfColor borderLight = PdfColor.fromInt(0xFFE5E7EB);
  static const PdfColor borderMedium = PdfColor.fromInt(0xFFD1D5DB);
  static const PdfColor surfaceSoft = PdfColor.fromInt(0xFFF9FAFB);
  static const PdfColor surfaceAlt = PdfColor.fromInt(0xFFF3F4F6);

  static const PdfColor orange = PdfColor.fromInt(0xFFEA580C);
  static const PdfColor orangeBright = PdfColor.fromInt(0xFFF97316);
  static const PdfColor orangeSoft = PdfColor.fromInt(0xFFFFF7ED);
  static const PdfColor orangeBorder = PdfColor.fromInt(0xFFFED7AA);

  static const PdfColor emerald = PdfColor.fromInt(0xFF059669);
  static const PdfColor emeraldSoft = PdfColor.fromInt(0xFFECFDF5);
  static const PdfColor emeraldBorder = PdfColor.fromInt(0xFFA7F3D0);

  static const PdfColor amber = PdfColor.fromInt(0xFFB45309);
  static const PdfColor amberSoft = PdfColor.fromInt(0xFFFFFBEB);
  static const PdfColor amberBorder = PdfColor.fromInt(0xFFFDE68A);

  static const PdfColor danger = PdfColor.fromInt(0xFFDC2626);
  static const PdfColor dangerSoft = PdfColor.fromInt(0xFFFEF2F2);
  static const PdfColor dangerBorder = PdfColor.fromInt(0xFFFECACA);

  static const PdfColor info = PdfColor.fromInt(0xFF0369A1);
  static const PdfColor infoSoft = PdfColor.fromInt(0xFFF0F9FF);

  static const List<String> _monthNamesEs = <String>[
    'ENERO',
    'FEBRERO',
    'MARZO',
    'ABRIL',
    'MAYO',
    'JUNIO',
    'JULIO',
    'AGOSTO',
    'SEPTIEMBRE',
    'OCTUBRE',
    'NOVIEMBRE',
    'DICIEMBRE',
  ];

  /// Sanitiza cualquier cadena a Latin-1 (`<= 0xFF`) 100% compatible con Helvetica PDF:
  /// preserva tildes españolas (`áéíóúÁÉÍÓÚñÑüÜ`), `°`, `¿`, `¡`, `$`, `·` y convierte/elimina
  /// guiones largos (`—`, `–`), flechas (`→`), viñetas (`•`), comillas curvas y emojis.
  static String sanitize(String? input) {
    if (input == null || input.isEmpty) return '';
    final replaced = input
        .replaceAll('\u2014', '-') // em-dash —
        .replaceAll('\u2013', '-') // en-dash –
        .replaceAll('\u2212', '-') // minus −
        .replaceAll('\u2192', '->') // →
        .replaceAll('\u2190', '<-') // ←
        .replaceAll('\u2194', '<->') // ↔
        .replaceAll('\u2022', '\u00B7') // • -> ·
        .replaceAll('\u25CF', '\u00B7') // ● -> ·
        .replaceAll('\u25AA', '\u00B7') // ▪ -> ·
        .replaceAll('\u201C', '"') // “
        .replaceAll('\u201D', '"') // ”
        .replaceAll('\u2018', "'") // ‘
        .replaceAll('\u2019', "'") // ’
        .replaceAll('\u2026', '...') // …
        .replaceAll('\u2264', '<=') // ≤
        .replaceAll('\u2265', '>=') // ≥
        .replaceAll('\u2713', 'OK') // ✓
        .replaceAll('\u2714', 'OK') // ✔
        .replaceAll('\u20AC', 'EUR') // €
        .replaceAll('\u00A0', ' '); // NBSP -> space

    final sb = StringBuffer();
    for (final unit in replaced.runes) {
      if (unit == 0x0A || (unit >= 0x20 && unit <= 0x7E) || (unit >= 0xA0 && unit <= 0xFF)) {
        sb.writeCharCode(unit);
      }
    }
    return sb.toString();
  }

  /// Verifica si un texto sanitizado contiene únicamente caracteres válidos Latin-1 para Helvetica.
  static bool isHelveticaSafe(String text) {
    for (final unit in text.runes) {
      if (unit == 0x0A) continue;
      if (unit < 0x20 || (unit > 0x7E && unit < 0xA0) || unit > 0xFF) {
        return false;
      }
    }
    return true;
  }

  /// Resuelve dinámicamente la Razón Social del tenant sin hardcodear ninguna empresa.
  static String resolveTenantName(CompanyConfigModel? config, CompanyModel? company) {
    if (config != null) return sanitize(config.resolveEmisorRazonSocial(company));
    if (company != null && company.nombre.trim().isNotEmpty) {
      return sanitize(company.nombre.trim());
    }
    return 'Empresa sin razón social configurada';
  }

  /// Resuelve dinámicamente el RUT del tenant sin hardcodear ninguna empresa.
  static String resolveTenantRut(CompanyConfigModel? config, CompanyModel? company) {
    if (config != null) return sanitize(config.resolveEmisorRut(company));
    if (company?.rut != null && company!.rut!.trim().isNotEmpty) {
      return sanitize(company.rut!.trim());
    }
    return 'RUT no configurado';
  }

  /// Formatea fecha en estándar chileno `DD/MM/YYYY`.
  static String formatDate(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year.toString().padLeft(4, '0')}';

  /// Formatea fecha y hora estrictamente en formato 24h (`DD/MM/YYYY HH:mm`).
  static String formatDateTime24(DateTime d) =>
      DateFormat('dd/MM/yyyy HH:mm').format(d);

  /// Formatea mes y año en español sin depender de `initializeDateFormatting`.
  static String formatMonthYearEs(DateTime period) =>
      '${_monthNamesEs[(period.month - 1).clamp(0, 11)]} ${period.year}';

  // ── Activos SVG puros (Logo Opción 1 + Íconos vectoriales) ─────────────────

  /// Monograma oficial HEIRLOG Opción 1 (doble carril blanco + flecha ámbar sobre carbón `#181A1F`).
  static const String heirlogMonogramSvg = '''
<svg viewBox="0 0 64 64" xmlns="http://www.w3.org/2000/svg">
  <rect x="0" y="0" width="64" height="64" rx="14" fill="#181A1F"/>
  <rect x="12" y="12" width="6" height="40" rx="2" fill="#FFFFFF"/>
  <rect x="21" y="12" width="5" height="40" rx="2" fill="#FFFFFF"/>
  <rect x="38" y="12" width="5" height="40" rx="2" fill="#FFFFFF"/>
  <rect x="46" y="12" width="6" height="40" rx="2" fill="#FFFFFF"/>
  <path d="M18 35 H39 L39 27 L52 36 L39 45 L39 39 H18 Z" fill="#F97316"/>
</svg>
''';

  static String _iconSvg(HeirlogPdfIcon icon, String colorHex) {
    switch (icon) {
      case HeirlogPdfIcon.checkCircle:
        return '''
<svg viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg">
  <circle cx="12" cy="12" r="11" fill="$colorHex"/>
  <path d="M7 12.5 L10.3 15.8 L17.2 8.8" fill="none" stroke="#FFFFFF" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"/>
</svg>
''';
      case HeirlogPdfIcon.briefcase:
        return '''
<svg viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg">
  <rect x="3" y="7" width="18" height="13" rx="2.2" fill="none" stroke="$colorHex" stroke-width="2"/>
  <path d="M8 7 V5.2 C8 4.2 8.8 3.5 9.8 3.5 H14.2 C15.2 3.5 16 4.2 16 5.2 V7" fill="none" stroke="$colorHex" stroke-width="2"/>
  <line x1="3" y1="12.5" x2="21" y2="12.5" stroke="$colorHex" stroke-width="1.8"/>
</svg>
''';
      case HeirlogPdfIcon.user:
        return '''
<svg viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg">
  <circle cx="12" cy="8" r="4" fill="$colorHex"/>
  <path d="M4.5 20 C4.5 15.8 7.8 13.5 12 13.5 C16.2 13.5 19.5 15.8 19.5 20 Z" fill="$colorHex"/>
</svg>
''';
      case HeirlogPdfIcon.truck:
        return '''
<svg viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg">
  <rect x="2" y="6" width="13" height="10" rx="1.5" fill="none" stroke="$colorHex" stroke-width="2"/>
  <path d="M15 9 H19.2 L22 12.5 V16 H15 Z" fill="none" stroke="$colorHex" stroke-width="2" stroke-linejoin="round"/>
  <circle cx="7" cy="18" r="2.2" fill="$colorHex"/>
  <circle cx="18" cy="18" r="2.2" fill="$colorHex"/>
</svg>
''';
      case HeirlogPdfIcon.cash:
        return '''
<svg viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg">
  <rect x="2.5" y="6" width="19" height="12" rx="2" fill="none" stroke="$colorHex" stroke-width="2"/>
  <circle cx="12" cy="12" r="3" fill="$colorHex"/>
  <circle cx="6.2" cy="12" r="1" fill="$colorHex"/>
  <circle cx="17.8" cy="12" r="1" fill="$colorHex"/>
</svg>
''';
      case HeirlogPdfIcon.document:
        return '''
<svg viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg">
  <path d="M6 3 H14.5 L19 7.5 V21 H6 Z" fill="none" stroke="$colorHex" stroke-width="2" stroke-linejoin="round"/>
  <line x1="9" y1="12" x2="16" y2="12" stroke="$colorHex" stroke-width="1.8"/>
  <line x1="9" y1="16" x2="14" y2="16" stroke="$colorHex" stroke-width="1.8"/>
</svg>
''';
      case HeirlogPdfIcon.wrench:
        return '''
<svg viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg">
  <path d="M14.7 6.3 A4.5 4.5 0 0 0 9.4 12.1 L4.3 17.2 A1.8 1.8 0 0 0 6.8 19.7 L11.9 14.6 A4.5 4.5 0 0 0 17.7 9.3 L15.2 11.8 L12.2 8.8 Z" fill="none" stroke="$colorHex" stroke-width="2" stroke-linejoin="round"/>
</svg>
''';
      case HeirlogPdfIcon.calendar:
        return '''
<svg viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg">
  <rect x="3" y="5" width="18" height="16" rx="2" fill="none" stroke="$colorHex" stroke-width="2"/>
  <line x1="3" y1="10" x2="21" y2="10" stroke="$colorHex" stroke-width="2"/>
  <line x1="8" y1="3" x2="8" y2="7" stroke="$colorHex" stroke-width="2"/>
  <line x1="16" y1="3" x2="16" y2="7" stroke="$colorHex" stroke-width="2"/>
</svg>
''';
      case HeirlogPdfIcon.alert:
        return '''
<svg viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg">
  <polygon points="12,3 22,20 2,20" fill="none" stroke="$colorHex" stroke-width="2" stroke-linejoin="round"/>
  <line x1="12" y1="9.5" x2="12" y2="14.2" stroke="$colorHex" stroke-width="2.2"/>
  <circle cx="12" cy="17.2" r="1.2" fill="$colorHex"/>
</svg>
''';
    }
  }

  static String _colorToHex(PdfColor c) {
    final r = (c.red * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
    final g = (c.green * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
    final b = (c.blue * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
    return '#$r$g$b'.toUpperCase();
  }

  /// Renderiza un ícono vectorial SVG puro del kit.
  static pw.Widget vectorIcon(
    HeirlogPdfIcon icon, {
    double size = 16,
    PdfColor color = orange,
  }) {
    return pw.SvgImage(
      svg: _iconSvg(icon, _colorToHex(color)),
      width: size,
      height: size,
    );
  }

  /// Lockup oficial de marca HEIRLOG (`H` Opción 1 + `HEIRLOG` / `TMS · CABINA`).
  static pw.Widget brandLockup({
    String subtitle = 'TMS · GESTIÓN DE FLOTA',
    pw.MemoryImage? customTenantLogo,
    double iconSize = 28,
  }) {
    if (customTenantLogo != null) {
      return pw.Container(
        height: 40,
        constraints: const pw.BoxConstraints(maxWidth: 130),
        child: pw.Image(customTenantLogo, fit: pw.BoxFit.contain),
      );
    }
    return pw.Row(
      mainAxisSize: pw.MainAxisSize.min,
      crossAxisAlignment: pw.CrossAxisAlignment.center,
      children: [
        pw.SvgImage(svg: heirlogMonogramSvg, width: iconSize, height: iconSize),
        pw.SizedBox(width: 8),
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          mainAxisSize: pw.MainAxisSize.min,
          children: [
            pw.Text(
              'HEIRLOG',
              style: pw.TextStyle(
                fontSize: 13.5,
                fontWeight: pw.FontWeight.bold,
                color: charcoal,
                letterSpacing: 0.8,
              ),
            ),
            pw.Text(
              sanitize(subtitle),
              style: const pw.TextStyle(
                fontSize: 6.8,
                color: textMuted,
                letterSpacing: 0.7,
              ),
            ),
          ],
        ),
      ],
    );
  }

  // ── 1. Encabezado corporativo estándar ─────────────────────────────────────

  /// Encabezado corporativo unificado:
  /// - Logo `HEIRLOG TMS` centrado (o alineado con folio badge cuando se entrega [badgeTitle]).
  /// - Título principal en carbón negrita + subtítulo normativo/operativo.
  /// - Opcionalmente una franja superior de advertencia referencial ([topNoticeBanner]).
  static pw.Widget header({
    required String title,
    String? subtitle,
    String brandSubtitle = 'TMS · CABINA',
    pw.MemoryImage? customTenantLogo,
    String? badgeLabel,
    String? badgeValue,
    String? badgeStatus,
    PdfColor badgeColor = orange,
    String? topNoticeBanner,
  }) {
    final hasBadge = (badgeValue != null && badgeValue.trim().isNotEmpty);
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        if (topNoticeBanner != null && topNoticeBanner.trim().isNotEmpty) ...[
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: pw.BoxDecoration(
              color: amberSoft,
              border: pw.Border.all(color: amberBorder, width: 0.8),
              borderRadius: const pw.BorderRadius.all(pw.Radius.circular(5)),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.center,
              children: [
                vectorIcon(HeirlogPdfIcon.alert, size: 11, color: amber),
                pw.SizedBox(width: 6),
                pw.Flexible(
                  child: pw.Text(
                    sanitize(topNoticeBanner),
                    style: pw.TextStyle(
                      fontSize: 7.5,
                      fontWeight: pw.FontWeight.bold,
                      color: amber,
                    ),
                    textAlign: pw.TextAlign.center,
                  ),
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 10),
        ],
        if (hasBadge)
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            children: [
              brandLockup(
                subtitle: brandSubtitle,
                customTenantLogo: customTenantLogo,
              ),
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: pw.BoxDecoration(
                  color: surfaceSoft,
                  border: pw.Border.all(color: badgeColor, width: 1.0),
                  borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
                ),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    if (badgeLabel != null && badgeLabel.trim().isNotEmpty)
                      pw.Text(
                        sanitize(badgeLabel).toUpperCase(),
                        style: pw.TextStyle(
                          fontSize: 6.8,
                          fontWeight: pw.FontWeight.bold,
                          color: textMuted,
                          letterSpacing: 0.5,
                        ),
                      ),
                    pw.Text(
                      sanitize(badgeValue),
                      style: pw.TextStyle(
                        fontSize: 12,
                        fontWeight: pw.FontWeight.bold,
                        color: badgeColor,
                      ),
                    ),
                    if (badgeStatus != null && badgeStatus.trim().isNotEmpty)
                      pw.Text(
                        sanitize(badgeStatus).toUpperCase(),
                        style: pw.TextStyle(
                          fontSize: 7.2,
                          fontWeight: pw.FontWeight.bold,
                          color: textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          )
        else
          pw.Center(
            child: brandLockup(
              subtitle: brandSubtitle,
              customTenantLogo: customTenantLogo,
            ),
          ),
        pw.SizedBox(height: 10),
        pw.Center(
          child: pw.Text(
            sanitize(title).toUpperCase(),
            style: pw.TextStyle(
              fontSize: 13.5,
              fontWeight: pw.FontWeight.bold,
              color: charcoal,
              letterSpacing: 0.4,
            ),
            textAlign: pw.TextAlign.center,
          ),
        ),
        if (subtitle != null && subtitle.trim().isNotEmpty) ...[
          pw.SizedBox(height: 3),
          pw.Center(
            child: pw.Text(
              sanitize(subtitle),
              style: const pw.TextStyle(
                fontSize: 8.5,
                color: textSecondary,
              ),
              textAlign: pw.TextAlign.center,
            ),
          ),
        ],
        pw.SizedBox(height: 10),
        pw.Container(height: 1.5, color: orange),
        pw.SizedBox(height: 10),
      ],
    );
  }

  // ── 2. Caja de metadatos en 2 columnas + cinta resumen opcional ────────────

  /// Caja corporativa de metadatos sobre fondo suave con bordes `#E5E7EB`.
  /// - [rows]: filas de 2 columnas (izquierda / derecha) separadas por líneas finas.
  /// - [ribbonFields]: cinta inferior horizontal (ej. Período, Días Rendidos, Viajes, Modalidad).
  static pw.Widget metadataBox({
    required List<List<HeirlogPdfMetaField>> rows,
    List<HeirlogPdfMetaField> ribbonFields = const [],
  }) {
    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: pw.BoxDecoration(
        color: surfaceSoft,
        border: pw.Border.all(color: borderLight, width: 0.9),
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          for (int r = 0; r < rows.length; r++) ...[
            if (r > 0) ...[
              pw.SizedBox(height: 5),
              pw.Container(height: 0.5, color: borderLight),
              pw.SizedBox(height: 5),
            ],
            pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                for (int c = 0; c < rows[r].length; c++) ...[
                  if (c > 0) pw.SizedBox(width: 12),
                  pw.Expanded(
                    flex: c == 0 && rows[r].length == 2 ? 3 : 2,
                    child: pw.RichText(
                      text: pw.TextSpan(
                        children: [
                          pw.TextSpan(
                            text: '${sanitize(rows[r][c].label)}: ',
                            style: const pw.TextStyle(
                              fontSize: 8.3,
                              color: textMuted,
                            ),
                          ),
                          pw.TextSpan(
                            text: sanitize(rows[r][c].value),
                            style: pw.TextStyle(
                              fontSize: 8.6,
                              fontWeight: rows[r][c].boldValue
                                  ? pw.FontWeight.bold
                                  : pw.FontWeight.normal,
                              color: rows[r][c].valueColor ?? textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
          if (ribbonFields.isNotEmpty) ...[
            pw.SizedBox(height: 6),
            pw.Container(height: 0.6, color: borderLight),
            pw.SizedBox(height: 6),
            pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                for (int i = 0; i < ribbonFields.length; i++) ...[
                  if (i > 0) pw.SizedBox(width: 10),
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text(
                          sanitize(ribbonFields[i].label),
                          style: const pw.TextStyle(
                            fontSize: 7.2,
                            color: textMuted,
                          ),
                        ),
                        pw.SizedBox(height: 1.5),
                        pw.Text(
                          sanitize(ribbonFields[i].value),
                          style: pw.TextStyle(
                            fontSize: 8.6,
                            fontWeight: ribbonFields[i].boldValue
                                ? pw.FontWeight.bold
                                : pw.FontWeight.normal,
                            color: ribbonFields[i].valueColor ?? textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }

  // ── 3. Banda destacada de totales (Esmeralda) ──────────────────────────────

  /// Banda destacada en verde esmeralda suave con ícono vectorial de verificación
  /// y monto prominente (ej. `TOTAL VIÁTICOS RENDIDOS: $148.000`).
  static pw.Widget totalHighlightBanner({
    required String label,
    required String amountText,
    String? subtitle,
    HeirlogPdfIcon icon = HeirlogPdfIcon.checkCircle,
    PdfColor accentColor = emerald,
    PdfColor bgColor = emeraldSoft,
    PdfColor borderColor = emeraldBorder,
  }) {
    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: pw.BoxDecoration(
        color: bgColor,
        border: pw.Border.all(color: borderColor, width: 1.0),
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(7)),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.center,
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            children: [
              vectorIcon(icon, size: 15, color: accentColor),
              pw.SizedBox(width: 7),
              pw.Text(
                '${sanitize(label).toUpperCase()}: ',
                style: pw.TextStyle(
                  fontSize: 10.5,
                  fontWeight: pw.FontWeight.bold,
                  color: charcoal,
                ),
              ),
              pw.Text(
                sanitize(amountText),
                style: pw.TextStyle(
                  fontSize: 13.5,
                  fontWeight: pw.FontWeight.bold,
                  color: accentColor,
                ),
              ),
            ],
          ),
          if (subtitle != null && subtitle.trim().isNotEmpty) ...[
            pw.SizedBox(height: 2.5),
            pw.Text(
              sanitize(subtitle),
              style: const pw.TextStyle(fontSize: 7.5, color: textSecondary),
              textAlign: pw.TextAlign.center,
            ),
          ],
        ],
      ),
    );
  }

  // ── 4. Gráfico nativo de barras horizontales ───────────────────────────────

  /// Gráfico de barras horizontales nativo en naranjo corporativo para desglose por
  /// cliente o unidad mostrando monto `$ CLP` y métrica secundaria (`KM` / viajes).
  static pw.Widget horizontalBarChart({
    required String title,
    required List<HeirlogPdfBarItem> items,
    int maxItems = 8,
  }) {
    if (items.isEmpty) return pw.SizedBox();
    final visible = items.take(maxItems).toList();
    final maxVal = visible.fold<double>(
      0.0,
      (m, e) => e.value > m ? e.value : m,
    );
    final safeMax = maxVal > 0 ? maxVal : 1.0;

    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.all(11),
      decoration: pw.BoxDecoration(
        color: PdfColors.white,
        border: pw.Border.all(color: borderLight, width: 0.9),
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            sanitize(title).toUpperCase(),
            style: pw.TextStyle(
              fontSize: 8.3,
              fontWeight: pw.FontWeight.bold,
              color: charcoal,
              letterSpacing: 0.4,
            ),
          ),
          pw.SizedBox(height: 7),
          for (int i = 0; i < visible.length; i++) ...[
            if (i > 0) pw.SizedBox(height: 4.5),
            _buildBarRow(visible[i], safeMax),
          ],
        ],
      ),
    );
  }

  static pw.Widget _buildBarRow(HeirlogPdfBarItem item, double maxVal) {
    final ratio = (item.value / maxVal).clamp(0.04, 1.0);
    final barFlex = (ratio * 1000).round().clamp(40, 1000);
    final restFlex = (1000 - barFlex).clamp(0, 960);

    return pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.center,
      children: [
        pw.SizedBox(
          width: 122,
          child: pw.Text(
            sanitize(item.label),
            style: const pw.TextStyle(fontSize: 7.5, color: textPrimary),
            maxLines: 1,
            overflow: pw.TextOverflow.clip,
          ),
        ),
        pw.SizedBox(width: 8),
        pw.Expanded(
          child: pw.Row(
            children: [
              pw.Flexible(
                flex: barFlex,
                child: pw.Container(
                  height: 8.5,
                  decoration: const pw.BoxDecoration(
                    color: orangeBright,
                    borderRadius: pw.BorderRadius.all(pw.Radius.circular(2.5)),
                  ),
                ),
              ),
              if (restFlex > 0) pw.Spacer(flex: restFlex),
            ],
          ),
        ),
        pw.SizedBox(width: 8),
        pw.SizedBox(
          width: 68,
          child: pw.Text(
            sanitize(item.valueLabel),
            style: pw.TextStyle(
              fontSize: 7.8,
              fontWeight: pw.FontWeight.bold,
              color: charcoal,
            ),
            textAlign: pw.TextAlign.right,
          ),
        ),
        if (item.secondaryLabel != null && item.secondaryLabel!.trim().isNotEmpty) ...[
          pw.SizedBox(width: 8),
          pw.SizedBox(
            width: 50,
            child: pw.Text(
              sanitize(item.secondaryLabel!),
              style: const pw.TextStyle(fontSize: 7.3, color: textMuted),
              textAlign: pw.TextAlign.right,
            ),
          ),
        ],
      ],
    );
  }

  // ── 5. Tarjetas KPI 2×2 o fila + Lista resumen con líneas guía ─────────────

  /// Grilla 2×2 de tarjetas KPI livianas con íconos vectoriales puros.
  static pw.Widget kpiGrid2x2(List<HeirlogPdfKpiItem> items) {
    if (items.isEmpty) return pw.SizedBox();
    final rows = <pw.Widget>[];
    for (int i = 0; i < items.length; i += 2) {
      if (i > 0) rows.add(pw.SizedBox(height: 8));
      final left = items[i];
      final right = (i + 1 < items.length) ? items[i + 1] : null;
      rows.add(
        pw.Row(
          children: [
            pw.Expanded(child: _kpiCard(left)),
            pw.SizedBox(width: 10),
            pw.Expanded(child: right != null ? _kpiCard(right) : pw.SizedBox()),
          ],
        ),
      );
    }
    return pw.Column(children: rows);
  }

  /// Fila horizontal de tarjetas KPI compactas (ideal para 3–4 indicadores en ancho completo).
  static pw.Widget kpiRow(List<HeirlogPdfKpiItem> items) {
    if (items.isEmpty) return pw.SizedBox();
    return pw.Row(
      children: [
        for (int i = 0; i < items.length; i++) ...[
          if (i > 0) pw.SizedBox(width: 8),
          pw.Expanded(child: _kpiCard(items[i], compact: items.length >= 4)),
        ],
      ],
    );
  }

  static pw.Widget _kpiCard(HeirlogPdfKpiItem item, {bool compact = false}) {
    final accent = item.accentColor ?? orange;
    final softBg = item.softBgColor ?? orangeSoft;

    return pw.Container(
      padding: pw.EdgeInsets.symmetric(
        horizontal: compact ? 8 : 11,
        vertical: compact ? 8 : 10,
      ),
      decoration: pw.BoxDecoration(
        color: PdfColors.white,
        border: pw.Border.all(color: borderLight, width: 0.9),
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
      ),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          pw.Container(
            width: compact ? 24 : 28,
            height: compact ? 24 : 28,
            alignment: pw.Alignment.center,
            decoration: pw.BoxDecoration(
              color: softBg,
              borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
            ),
            child: vectorIcon(item.icon, size: compact ? 13 : 15, color: accent),
          ),
          pw.SizedBox(width: compact ? 7 : 9),
          pw.Expanded(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  sanitize(item.label).toUpperCase(),
                  style: pw.TextStyle(
                    fontSize: compact ? 6.5 : 7.0,
                    fontWeight: pw.FontWeight.bold,
                    color: textMuted,
                    letterSpacing: 0.3,
                  ),
                  maxLines: 1,
                  overflow: pw.TextOverflow.clip,
                ),
                pw.SizedBox(height: 2),
                pw.Text(
                  sanitize(item.value),
                  style: pw.TextStyle(
                    fontSize: compact ? 10.5 : 12.5,
                    fontWeight: pw.FontWeight.bold,
                    color: charcoal,
                  ),
                ),
                if (item.footnote != null && item.footnote!.trim().isNotEmpty) ...[
                  pw.SizedBox(height: 1),
                  pw.Text(
                    sanitize(item.footnote!),
                    style: const pw.TextStyle(fontSize: 6.5, color: textMuted),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Bloque de resumen con líneas guía punteadas (`Concepto ............... $1.234.567`).
  static pw.Widget dottedSummaryBox({
    String? title,
    required List<HeirlogPdfSummaryLine> lines,
  }) {
    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: pw.BoxDecoration(
        color: surfaceSoft,
        border: pw.Border.all(color: borderLight, width: 0.9),
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          if (title != null && title.trim().isNotEmpty) ...[
            pw.Text(
              sanitize(title).toUpperCase(),
              style: pw.TextStyle(
                fontSize: 8.2,
                fontWeight: pw.FontWeight.bold,
                color: charcoal,
                letterSpacing: 0.4,
              ),
            ),
            pw.SizedBox(height: 6),
          ],
          for (final line in lines) ...[
            if (line.dividerAbove) ...[
              pw.SizedBox(height: 4),
              pw.Container(height: 0.7, color: borderMedium),
              pw.SizedBox(height: 4),
            ],
            pw.Padding(
              padding: pw.EdgeInsets.only(
                left: line.isSubItem ? 10 : 0,
                top: 2,
                bottom: 2,
              ),
              child: pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.end,
                children: [
                  pw.Text(
                    sanitize(line.isSubItem ? '· ${line.label}' : line.label),
                    style: pw.TextStyle(
                      fontSize: line.isBold ? 8.8 : 8.2,
                      fontWeight: line.isBold ? pw.FontWeight.bold : pw.FontWeight.normal,
                      color: line.isBold ? charcoal : textPrimary,
                    ),
                  ),
                  pw.SizedBox(width: 6),
                  pw.Expanded(
                    child: pw.Container(
                      margin: const pw.EdgeInsets.only(bottom: 2),
                      decoration: const pw.BoxDecoration(
                        border: pw.Border(
                          bottom: pw.BorderSide(
                            color: borderMedium,
                            width: 0.6,
                            style: pw.BorderStyle.dotted,
                          ),
                        ),
                      ),
                    ),
                  ),
                  pw.SizedBox(width: 6),
                  pw.Text(
                    sanitize(line.value),
                    style: pw.TextStyle(
                      fontSize: line.isBold ? 9.0 : 8.3,
                      fontWeight: line.isBold ? pw.FontWeight.bold : pw.FontWeight.normal,
                      color: line.valueColor ?? (line.isBold ? charcoal : textPrimary),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ── 6. Título de sección, Tabla corporativa, Firmas y Pie de Página ────────

  static pw.Widget sectionTitle(String title, {PdfColor color = charcoal}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 5),
      child: pw.Row(
        children: [
          pw.Container(
            width: 3,
            height: 11,
            decoration: const pw.BoxDecoration(
              color: orange,
              borderRadius: pw.BorderRadius.all(pw.Radius.circular(1.5)),
            ),
          ),
          pw.SizedBox(width: 6),
          pw.Expanded(
            child: pw.Text(
              sanitize(title).toUpperCase(),
              style: pw.TextStyle(
                fontSize: 8.6,
                fontWeight: pw.FontWeight.bold,
                color: color,
                letterSpacing: 0.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Tabla limpia sobre fondo blanco con encabezados neutros, filas alternadas sutiles
  /// y sanitización automática a Helvetica Latin-1 en todas las celdas.
  static pw.Widget cleanTable({
    required pw.Context context,
    required List<String> headers,
    required List<List<String>> rows,
    Map<int, pw.TableColumnWidth>? columnWidths,
    Map<int, pw.Alignment>? cellAlignments,
    double headerFontSize = 7.6,
    double cellFontSize = 7.4,
    pw.EdgeInsets cellPadding = const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 4),
  }) {
    final safeHeaders = headers.map(sanitize).toList();
    final safeRows = rows
        .map((r) => r.map(sanitize).toList())
        .toList();

    return pw.TableHelper.fromTextArray(
      context: context,
      headers: safeHeaders,
      data: safeRows,
      headerStyle: pw.TextStyle(
        fontSize: headerFontSize,
        fontWeight: pw.FontWeight.bold,
        color: charcoal,
      ),
      headerDecoration: const pw.BoxDecoration(
        color: surfaceAlt,
        border: pw.Border(
          top: pw.BorderSide(color: borderMedium, width: 0.7),
          bottom: pw.BorderSide(color: borderMedium, width: 0.9),
        ),
      ),
      cellStyle: pw.TextStyle(
        fontSize: cellFontSize,
        color: textPrimary,
      ),
      oddRowDecoration: const pw.BoxDecoration(color: surfaceSoft),
      border: const pw.TableBorder(
        horizontalInside: pw.BorderSide(color: borderLight, width: 0.5),
        bottom: pw.BorderSide(color: borderMedium, width: 0.7),
      ),
      cellPadding: cellPadding,
      headerPadding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 5),
      columnWidths: columnWidths,
      cellAlignments: cellAlignments,
    );
  }

  /// Cinta inferior de totales de tabla (ej. `TOTAL KM: 2.778 KM | 20 VIAJES` ... `TOTAL SERVICIOS: $4.799.122`).
  static pw.Widget tableFooterBar({
    required String leftText,
    required String rightText,
  }) {
    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: pw.BoxDecoration(
        color: surfaceAlt,
        border: pw.Border.all(color: borderMedium, width: 0.7),
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(5)),
      ),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Expanded(
            child: pw.Text(
              sanitize(leftText),
              style: pw.TextStyle(
                fontSize: 8.2,
                fontWeight: pw.FontWeight.bold,
                color: textPrimary,
              ),
            ),
          ),
          pw.SizedBox(width: 10),
          pw.Text(
            sanitize(rightText),
            style: pw.TextStyle(
              fontSize: 8.6,
              fontWeight: pw.FontWeight.bold,
              color: charcoal,
            ),
          ),
        ],
      ),
    );
  }

  /// Bloque formal de dos cajas de firma al pie con leyenda opcional de recepción conforme.
  static pw.Widget signatureBlock({
    String? declaration,
    required String leftTitle,
    required String leftSubtitle,
    String? leftFootnote,
    required String rightTitle,
    required String rightSubtitle,
    String? rightFootnote,
  }) {
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        if (declaration != null && declaration.trim().isNotEmpty) ...[
          pw.Center(
            child: pw.Text(
              sanitize(declaration),
              style: pw.TextStyle(
                fontSize: 8.8,
                fontWeight: pw.FontWeight.bold,
                color: charcoal,
              ),
              textAlign: pw.TextAlign.center,
            ),
          ),
          pw.SizedBox(height: 10),
        ],
        pw.Row(
          children: [
            pw.Expanded(
              child: _signatureBox(
                title: leftTitle,
                subtitle: leftSubtitle,
                footnote: leftFootnote,
              ),
            ),
            pw.SizedBox(width: 16),
            pw.Expanded(
              child: _signatureBox(
                title: rightTitle,
                subtitle: rightSubtitle,
                footnote: rightFootnote,
              ),
            ),
          ],
        ),
      ],
    );
  }

  static pw.Widget _signatureBox({
    required String title,
    required String subtitle,
    String? footnote,
  }) {
    return pw.Container(
      padding: const pw.EdgeInsets.fromLTRB(12, 34, 12, 9),
      decoration: pw.BoxDecoration(
        color: PdfColors.white,
        border: pw.Border.all(color: borderLight, width: 0.9),
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
      ),
      child: pw.Column(
        children: [
          pw.Container(width: 155, height: 0.8, color: borderMedium),
          pw.SizedBox(height: 5),
          pw.Text(
            sanitize(title),
            style: const pw.TextStyle(fontSize: 7.5, color: textMuted),
            textAlign: pw.TextAlign.center,
          ),
          pw.SizedBox(height: 1.5),
          pw.Text(
            sanitize(subtitle),
            style: pw.TextStyle(
              fontSize: 8.4,
              fontWeight: pw.FontWeight.bold,
              color: charcoal,
            ),
            textAlign: pw.TextAlign.center,
          ),
          if (footnote != null && footnote.trim().isNotEmpty) ...[
            pw.SizedBox(height: 1.5),
            pw.Text(
              sanitize(footnote),
              style: const pw.TextStyle(fontSize: 7.2, color: textMuted),
              textAlign: pw.TextAlign.center,
            ),
          ],
        ],
      ),
    );
  }

  /// Pie de página corporativo uniforme en formato 24h (`DD/MM/YYYY HH:mm`).
  static pw.Widget footer(
    pw.Context context, {
    required String tenantName,
    required String tenantRut,
    String? extraTag,
    DateTime? generatedAt,
  }) {
    final ts = formatDateTime24(generatedAt ?? DateTime.now());
    final rightParts = <String>[
      if (extraTag != null && extraTag.trim().isNotEmpty) sanitize(extraTag),
      'Emitido $ts',
      'Generado por HEIRLOG TMS',
    ];
    return pw.Container(
      padding: const pw.EdgeInsets.only(top: 6),
      decoration: const pw.BoxDecoration(
        border: pw.Border(top: pw.BorderSide(color: borderLight, width: 0.7)),
      ),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Expanded(
            child: pw.Text(
              sanitize(
                'Página ${context.pageNumber} de ${context.pagesCount} · $tenantName (RUT $tenantRut)',
              ),
              style: const pw.TextStyle(fontSize: 7.0, color: textMuted),
            ),
          ),
          pw.SizedBox(width: 10),
          pw.Text(
            rightParts.join(' · '),
            style: const pw.TextStyle(fontSize: 7.0, color: textMuted),
          ),
        ],
      ),
    );
  }
}

