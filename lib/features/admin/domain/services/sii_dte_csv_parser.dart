import 'dart:convert';
import 'dart:typed_data';

import '../../../../core/utils/number_utils.dart';
import '../models/cuenta_corriente_model.dart';
import 'cuenta_corriente_service.dart';

/// Fila parseada de un archivo oficial CSV del SII (`DTE_EMITIDOS` 15 cols o `RCV_VENTA` 42 cols).
class SiiDteEmitidoRow {
  final int? nro;
  final int tipoDte;
  final String rutReceptor;
  final String nombreEmpresa;
  final String folio;
  final DateTime fechaDocto;
  final int totReparos;
  final int montoNeto;
  final int montoExento;
  final int montoIva;
  final int montoTotal;
  final DateTime? fechaRecep;
  final DateTime? fechaAcuseRecibo;
  final DateTime? fechaReclamo;
  final String? periodoContableOverride;
  final String? folioReferencia;
  final String evento;
  final String? codigoOtroImpto;
  final int valorOtroImpto;
  final String? tasaOtroImpto;

  const SiiDteEmitidoRow({
    this.nro,
    this.tipoDte = 33,
    required this.rutReceptor,
    required this.nombreEmpresa,
    required this.folio,
    required this.fechaDocto,
    this.totReparos = 0,
    required this.montoNeto,
    this.montoExento = 0,
    required this.montoIva,
    required this.montoTotal,
    this.fechaRecep,
    this.fechaAcuseRecibo,
    this.fechaReclamo,
    this.periodoContableOverride,
    this.folioReferencia,
    required this.evento,
    this.codigoOtroImpto,
    this.valorOtroImpto = 0,
    this.tasaOtroImpto,
  });

  String get _eventoNorm => evento.trim().toLowerCase();

  bool get esReclamado =>
      fechaReclamo != null || _eventoNorm.contains('reclam');

  bool get esAcuseRecibo =>
      !esReclamado &&
      (fechaAcuseRecibo != null ||
          (_eventoNorm.contains('acuse') && _eventoNorm.contains('recibo')));

  bool get esSinEvento => !esAcuseRecibo && !esReclamado;

  String get periodoContable {
    final override = periodoContableOverride?.trim() ?? '';
    if (override.isNotEmpty) return override;
    return CuentaCorrienteService.formatPeriodo(fechaDocto);
  }

  String get tipoMovimientoCuentaCorriente {
    return switch (tipoDte) {
      61 => TipoMovimientoCuentaCorriente.notaCredito,
      56 => TipoMovimientoCuentaCorriente.notaDebito,
      _ => TipoMovimientoCuentaCorriente.facturaEmitida,
    };
  }

  SiiDteEmitidoRow copyWith({
    int? tipoDte,
    String? periodoContableOverride,
  }) {
    return SiiDteEmitidoRow(
      nro: nro,
      tipoDte: tipoDte ?? this.tipoDte,
      rutReceptor: rutReceptor,
      nombreEmpresa: nombreEmpresa,
      folio: folio,
      fechaDocto: fechaDocto,
      totReparos: totReparos,
      montoNeto: montoNeto,
      montoExento: montoExento,
      montoIva: montoIva,
      montoTotal: montoTotal,
      fechaRecep: fechaRecep,
      fechaAcuseRecibo: fechaAcuseRecibo,
      fechaReclamo: fechaReclamo,
      periodoContableOverride: periodoContableOverride ?? this.periodoContableOverride,
      folioReferencia: folioReferencia,
      evento: evento,
      codigoOtroImpto: codigoOtroImpto,
      valorOtroImpto: valorOtroImpto,
      tasaOtroImpto: tasaOtroImpto,
    );
  }
}

/// Resultado estructurado del parseo de CSV SII de Ventas (`DTE_EMITIDOS` 15 cols o `RCV_VENTA` 42 cols).
class SiiDteVentaParseResult {
  static const String formatoLegacy15 = 'LEGACY_15';
  static const String formatoRcvVenta42 = 'RCV_VENTA_42';

  static const String origenColumnaCsv = 'COLUMNA_CSV';
  static const String origenNombreArchivo = 'NOMBRE_ARCHIVO';
  static const String origenSelectorManual = 'SELECTOR_MANUAL';

  final List<SiiDteEmitidoRow> rows;
  final List<String> warnings;
  final String formatoDetectado;
  final bool tieneColumnaTipoDoc;
  final int? tipoDteDetectado;
  final String tipoDteOrigen;
  final bool requiereSelectorTipoDte;
  final String? periodoContableAsignado;
  final bool esArchivoComprasEquivocado;

  const SiiDteVentaParseResult({
    required this.rows,
    required this.warnings,
    required this.formatoDetectado,
    required this.tieneColumnaTipoDoc,
    required this.tipoDteDetectado,
    required this.tipoDteOrigen,
    required this.requiereSelectorTipoDte,
    required this.periodoContableAsignado,
    this.esArchivoComprasEquivocado = false,
  });

  List<SiiDteEmitidoRow> rowsWithTipoDte(int tipoDte) {
    if (tieneColumnaTipoDoc) return rows;
    return rows.map((r) => r.copyWith(tipoDte: tipoDte)).toList();
  }
}

/// Hallazgo de un folio listo para conciliar o ya registrado en el libro auxiliar.
class SiiHallazgoFolio {
  final SiiDteEmitidoRow row;
  final bool yaExisteEnLibro;
  final String? movimientoExistenteId;
  final String detalle;

  const SiiHallazgoFolio({
    required this.row,
    required this.yaExisteEnLibro,
    this.movimientoExistenteId,
    required this.detalle,
  });
}

/// Alerta roja tributaria para folios `Reclamado` (con evaluación de IVA en Riesgo y duplicidad).
class SiiAlertaIvaRiesgo {
  final SiiDteEmitidoRow row;
  final bool tieneNcAnuladora;
  final String? folioNcAnuladora;
  final int ivaEnRiesgo;
  final bool esPosibleDuplicado;
  final String? folioDuplicadoDe;
  final String mensaje;

  const SiiAlertaIvaRiesgo({
    required this.row,
    required this.tieneNcAnuladora,
    this.folioNcAnuladora,
    required this.ivaEnRiesgo,
    required this.esPosibleDuplicado,
    this.folioDuplicadoDe,
    required this.mensaje,
  });
}

/// Semáforo legal de 8 días corridos (Ley 19.983) para folios sin Acuse Recibo ni Reclamado.
class SiiSemaforoLey19983 {
  static const int plazoLegalDias = 8;

  final SiiDteEmitidoRow row;
  final int diasTranscurridos;
  final int diasRestantes;
  final bool aceptacionTacitaCumplida;
  final String nivel; // VERDE | AMARILLO | INFO
  final String resumen;

  const SiiSemaforoLey19983({
    required this.row,
    required this.diasTranscurridos,
    required this.diasRestantes,
    required this.aceptacionTacitaCumplida,
    required this.nivel,
    required this.resumen,
  });
}

/// Resultado integral del diagnóstico tributario sobre un lote CSV del SII.
class DiagnosticoSiiLote {
  final List<SiiDteEmitidoRow> filasParseadas;
  final List<SiiHallazgoFolio> listosParaImportar;
  final List<SiiHallazgoFolio> yaRegistrados;
  final List<SiiAlertaIvaRiesgo> alertasReclamados;
  final List<SiiSemaforoLey19983> semaforoLey19983;
  final List<SiiDteEmitidoRow> otrosMandantesOmitidos;
  final List<String> advertenciasParseo;

  const DiagnosticoSiiLote({
    required this.filasParseadas,
    required this.listosParaImportar,
    required this.yaRegistrados,
    required this.alertasReclamados,
    required this.semaforoLey19983,
    this.otrosMandantesOmitidos = const [],
    required this.advertenciasParseo,
  });

  int get totalIvaEnRiesgo =>
      alertasReclamados.fold<int>(0, (acc, a) => acc + a.ivaEnRiesgo);

  int get totalBrutoListos =>
      listosParaImportar.fold<int>(0, (acc, f) => acc + f.row.montoTotal);

  int get totalNetoListos =>
      listosParaImportar.fold<int>(0, (acc, f) => acc + f.row.montoNeto);

  bool get tieneAlertasRojas =>
      alertasReclamados.any((a) => !a.tieneNcAnuladora && a.ivaEnRiesgo > 0);
}

/// Parser puro en Dart para CSV oficiales del SII (`DTE_EMITIDOS`) y motor de diagnóstico tributario.
/// Sin dependencias de Firestore ni datos hardcodeados de empresas/RUTs.
class SiiDteCsvParser {
  /// Decodifica bytes de un CSV del SII tolerando UTF-8 (con o sin BOM) y Latin-1 (ISO-8859-1).
  static String decodeBytes(Uint8List bytes) {
    try {
      return utf8.decode(bytes, allowMalformed: false);
    } catch (_) {
      return latin1.decode(bytes);
    }
  }

  /// Normaliza un RUT chileno quitando puntos/espacios y dejando dígito verificador en mayúscula.
  /// Ej: `76.123.456-k` -> `76123456-K`.
  static String normalizarRut(String raw) {
    final cleaned = raw
        .replaceAll('.', '')
        .replaceAll(' ', '')
        .replaceAll('\u00A0', '')
        .trim()
        .toUpperCase();
    if (cleaned.isEmpty) return '';
    if (!cleaned.contains('-') && cleaned.length >= 2) {
      return '${cleaned.substring(0, cleaned.length - 1)}-${cleaned.substring(cleaned.length - 1)}';
    }
    return cleaned;
  }

  static String _normFolio(String raw) => raw.trim().toUpperCase();

  /// Parsea fechas en formato oficial SII `DD/MM/YYYY` (o `DD-MM-YYYY` / `YYYY-MM-DD`, opcional con hora).
  static DateTime? parseFechaSii(String raw) {
    final cleaned = raw.trim();
    if (cleaned.isEmpty) return null;

    // Tomar solo la porción de fecha si viene con hora ("15/04/2026 10:30:00")
    final datePart = cleaned.split(RegExp(r'[\sT]+')).first;

    final dmy = RegExp(r'^(\d{1,2})[/-](\d{1,2})[/-](\d{4})$').firstMatch(datePart);
    if (dmy != null) {
      final day = int.tryParse(dmy.group(1)!);
      final month = int.tryParse(dmy.group(2)!);
      final year = int.tryParse(dmy.group(3)!);
      if (day != null && month != null && year != null && month >= 1 && month <= 12 && day >= 1 && day <= 31) {
        return DateTime(year, month, day);
      }
    }

    final ymd = RegExp(r'^(\d{4})[/-](\d{1,2})[/-](\d{1,2})$').firstMatch(datePart);
    if (ymd != null) {
      final year = int.tryParse(ymd.group(1)!);
      final month = int.tryParse(ymd.group(2)!);
      final day = int.tryParse(ymd.group(3)!);
      if (day != null && month != null && year != null && month >= 1 && month <= 12 && day >= 1 && day <= 31) {
        return DateTime(year, month, day);
      }
    }

    return null;
  }

  /// Códigos DTE de Ventas oficiales soportados en Cuenta Corriente por Mandante.
  static const List<int> validSiiVentaDteCodes = [33, 34, 56, 61];

  static String _normHeader(String raw) {
    var s = raw.trim().toLowerCase();
    const acc = {
      'á': 'a',
      'é': 'e',
      'í': 'i',
      'ó': 'o',
      'ú': 'u',
      'ü': 'u',
      'ñ': 'n',
    };
    acc.forEach((k, v) => s = s.replaceAll(k, v));
    s = s.replaceAll(RegExp(r'[^a-z0-9\s]'), ' ');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return s;
  }

  /// Extrae código DTE (`33`, `34`, `56`, `61`) y período tributario (`YYYY-MM`) desde el nombre
  /// oficial del archivo SII (ej. `RCV_VENTA_12067172-3_202612_33.csv`).
  static ({int? tipoDte, String? periodoContable}) extractMetadataFromFileName(String? fileName) {
    final raw = fileName?.trim() ?? '';
    if (raw.isEmpty) return (tipoDte: null, periodoContable: null);

    final baseName = raw.split(RegExp(r'[/\\]')).last;
    var stem = baseName.replaceFirst(RegExp(r'\.(csv|txt)$', caseSensitive: false), '');
    stem = stem.replaceFirst(RegExp(r'\s*\(\d+\)\s*$'), '').trim();

    String? periodo;
    final perMatch =
        RegExp(r'(?:^|[_-])((?:19|20)\d{2})(0[1-9]|1[0-2])(?:$|[_-])').firstMatch(stem);
    if (perMatch != null) {
      periodo = '${perMatch.group(1)}-${perMatch.group(2)}';
    }

    int? tipoDte;
    final strictDteMatch =
        RegExp(r'_(?:19|20)\d{2}(?:0[1-9]|1[0-2])_(33|34|56|61)(?:$|[_\s-])').firstMatch(stem);
    if (strictDteMatch != null) {
      tipoDte = int.tryParse(strictDteMatch.group(1)!);
    } else {
      final trailingDteMatch = RegExp(r'[_-](33|34|56|61)$').firstMatch(stem);
      if (trailingDteMatch != null) {
        tipoDte = int.tryParse(trailingDteMatch.group(1)!);
      }
    }

    return (
      tipoDte: tipoDte != null && validSiiVentaDteCodes.contains(tipoDte) ? tipoDte : null,
      periodoContable: periodo,
    );
  }

  static bool _looksLikeRcvCompra({String? fileName, List<String>? headerCols}) {
    final baseName = (fileName ?? '').trim().split(RegExp(r'[/\\]')).last.toUpperCase();
    if (baseName.contains('RCV_COMPRA') && !baseName.contains('RCV_VENTA')) {
      return true;
    }
    if (headerCols != null && headerCols.length >= 4) {
      final norm = headerCols.map(_normHeader).toList();
      final hasCompraSignals =
          norm.any((h) => h.contains('tipo compra') || h.contains('rut proveedor'));
      final hasVentaSignals = norm.any(
        (h) => h.contains('tipo venta') || h.contains('rut cliente') || h.contains('rut receptor'),
      );
      if (hasCompraSignals && !hasVentaSignals) return true;
    }
    return false;
  }

  static int _parseMontoSii(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 0;
    final parsed = NumberUtils.parseClpInt(trimmed, allowNegative: true);
    if (parsed != null) return parsed;
    final dec = NumberUtils.parseClDecimal(trimmed, allowNegative: true);
    if (dec != null) return dec.round();
    final fallbackDigits = trimmed.replaceAll('.', '').replaceAll('\$', '').replaceAll(' ', '');
    return int.tryParse(fallbackDigits) ?? 0;
  }

  static List<String> _splitSemicolonLine(String line) {
    final result = <String>[];
    final buffer = StringBuffer();
    bool inQuotes = false;

    for (int i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
          buffer.write('"');
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (ch == ';' && !inQuotes) {
        result.add(buffer.toString().trim());
        buffer.clear();
      } else {
        buffer.write(ch);
      }
    }
    result.add(buffer.toString().trim());
    return result;
  }

  static bool _isRcvVentaHeader(List<String> cols) {
    if (cols.length < 8) return false;
    final norm = cols.map(_normHeader).toList();
    final hasVentaSignal = norm.any(
      (h) =>
          h.contains('tipo venta') ||
          h.contains('rut cliente') ||
          h.contains('fecha acuse') ||
          h.contains('fecha reclamo'),
    );
    final hasCore = norm.any((h) => h == 'folio' || h.startsWith('folio ')) &&
        norm.any((h) => h.contains('fecha docto') || h.contains('fecha documento'));
    return hasVentaSignal && hasCore;
  }

  static bool _isLegacyHeaderLine(List<String> cols) {
    if (cols.length < 4) return false;
    final joined = cols.take(6).map(_normHeader).join(' ');
    return joined.contains('rut receptor') ||
        joined.contains('fecha docto') ||
        (joined.contains('folio') && joined.contains('nro'));
  }

  static Map<String, int> _buildRcvVentaColumnMap(List<String>? headerCols) {
    if (headerCols == null) {
      // Layout estándar oficial SII RCV_VENTA (42 columnas, sin Tipo Doc)
      return const {
        'nro': 0,
        'tipoVenta': 1,
        'rutReceptor': 2,
        'nombreEmpresa': 3,
        'folio': 4,
        'fechaDocto': 5,
        'fechaRecep': 6,
        'fechaAcuse': 7,
        'fechaReclamo': 8,
        'montoExento': 9,
        'montoNeto': 10,
        'montoIva': 11,
        'montoTotal': 12,
      };
    }

    final map = <String, int>{};
    for (int i = 0; i < headerCols.length; i++) {
      final h = _normHeader(headerCols[i]);
      if (h.isEmpty) continue;
      if (h == 'nro' || h == 'n') {
        map.putIfAbsent('nro', () => i);
      } else if ((h.contains('tipo doc') || h.contains('tipo dte')) && !h.contains('referencia')) {
        map.putIfAbsent('tipoDoc', () => i);
      } else if (h.contains('tipo venta')) {
        map.putIfAbsent('tipoVenta', () => i);
      } else if (h.contains('rut cliente') || h.contains('rut receptor')) {
        map.putIfAbsent('rutReceptor', () => i);
      } else if (h.contains('razon social') || h.contains('nombre empresa')) {
        map.putIfAbsent('nombreEmpresa', () => i);
      } else if ((h == 'folio' || h.startsWith('folio ')) && !h.contains('referencia')) {
        map.putIfAbsent('folio', () => i);
      } else if (h.contains('folio') && h.contains('referencia')) {
        map.putIfAbsent('folioReferencia', () => i);
      } else if (h.contains('fecha docto') || h.contains('fecha documento')) {
        map.putIfAbsent('fechaDocto', () => i);
      } else if (h.contains('fecha recep')) {
        map.putIfAbsent('fechaRecep', () => i);
      } else if (h.contains('fecha acuse')) {
        map.putIfAbsent('fechaAcuse', () => i);
      } else if (h.contains('fecha reclamo')) {
        map.putIfAbsent('fechaReclamo', () => i);
      } else if (h == 'monto exento' || h == 'exento') {
        map.putIfAbsent('montoExento', () => i);
      } else if (h == 'monto neto' || h == 'neto') {
        map.putIfAbsent('montoNeto', () => i);
      } else if (h == 'monto iva' || h == 'iva') {
        map.putIfAbsent('montoIva', () => i);
      } else if (h == 'monto total' || h == 'total') {
        map.putIfAbsent('montoTotal', () => i);
      } else if (h.contains('codigo otro imp')) {
        map.putIfAbsent('codigoOtroImpto', () => i);
      } else if (h.contains('valor otro imp')) {
        map.putIfAbsent('valorOtroImpto', () => i);
      } else if (h.contains('tasa otro imp')) {
        map.putIfAbsent('tasaOtroImpto', () => i);
      }
    }
    return map;
  }

  static bool _hasSiiDateOrFlag(String raw, DateTime? parsedDate) {
    if (parsedDate != null) return true;
    final clean = raw.trim();
    return clean.isNotEmpty && clean != '-' && clean != '0';
  }

  /// Parsea CSV oficial SII de Ventas soportando tanto el formato legado de **15 columnas**
  /// (`DTE_EMITIDOS`) como el formato oficial **`RCV_VENTA` de 42 columnas** (+ `;` final de 43 celdas).
  static SiiDteVentaParseResult parse(
    String rawCsv, {
    String? fileName,
    int? fallbackTipoDte,
    String? periodoContableFallback,
  }) {
    final cleaned = rawCsv.replaceFirst('\uFEFF', '');
    final lines = const LineSplitter().convert(cleaned);
    final nonEmptyLines = lines.where((l) => l.trim().isNotEmpty).toList();

    if (nonEmptyLines.isEmpty) {
      return const SiiDteVentaParseResult(
        rows: <SiiDteEmitidoRow>[],
        warnings: ['El archivo CSV está vacío.'],
        formatoDetectado: SiiDteVentaParseResult.formatoLegacy15,
        tieneColumnaTipoDoc: false,
        tipoDteDetectado: 33,
        tipoDteOrigen: SiiDteVentaParseResult.origenSelectorManual,
        requiereSelectorTipoDte: false,
        periodoContableAsignado: null,
      );
    }

    final firstCols = _splitSemicolonLine(nonEmptyLines.first);
    if (_looksLikeRcvCompra(fileName: fileName, headerCols: firstCols)) {
      return const SiiDteVentaParseResult(
        rows: <SiiDteEmitidoRow>[],
        warnings: [
          'Este archivo corresponde a un Registro de Compras (RCV_COMPRA) del SII. Impórtalo en CxP & Flujo de Caja, no en Cuenta Corriente por Mandante (CxC).',
        ],
        formatoDetectado: SiiDteVentaParseResult.formatoRcvVenta42,
        tieneColumnaTipoDoc: false,
        tipoDteDetectado: null,
        tipoDteOrigen: SiiDteVentaParseResult.origenSelectorManual,
        requiereSelectorTipoDte: false,
        periodoContableAsignado: null,
        esArchivoComprasEquivocado: true,
      );
    }

    final fileMeta = extractMetadataFromFileName(fileName);
    final cleanPeriodoFallback = periodoContableFallback?.trim() ?? '';
    final String? effectivePeriodoOverride = fileMeta.periodoContable ??
        (cleanPeriodoFallback.isNotEmpty ? cleanPeriodoFallback : null);

    bool isRcvVenta42 = false;
    Map<String, int>? rcvColMap;
    bool headerResolved = false;

    final rows = <SiiDteEmitidoRow>[];
    final warnings = <String>[];

    bool tieneColumnaTipoDoc = false;
    int? resolvedDefaultTipoDte;
    String tipoDteOrigen = SiiDteVentaParseResult.origenSelectorManual;
    bool requiereSelectorTipoDte = false;

    void finalizeMeta() {
      tieneColumnaTipoDoc = isRcvVenta42 && (rcvColMap?.containsKey('tipoDoc') ?? false);
      if (tieneColumnaTipoDoc) {
        tipoDteOrigen = SiiDteVentaParseResult.origenColumnaCsv;
        requiereSelectorTipoDte = false;
        resolvedDefaultTipoDte = fileMeta.tipoDte ?? fallbackTipoDte ?? 33;
      } else if (fileMeta.tipoDte != null) {
        tipoDteOrigen = SiiDteVentaParseResult.origenNombreArchivo;
        requiereSelectorTipoDte = false;
        resolvedDefaultTipoDte = fileMeta.tipoDte;
      } else {
        tipoDteOrigen = SiiDteVentaParseResult.origenSelectorManual;
        requiereSelectorTipoDte = true;
        resolvedDefaultTipoDte = fallbackTipoDte ?? 33;
      }
    }

    for (int i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;

      final cols = _splitSemicolonLine(line);

      if (!headerResolved) {
        if (_isRcvVentaHeader(cols)) {
          isRcvVenta42 = true;
          rcvColMap = _buildRcvVentaColumnMap(cols);
          headerResolved = true;
          finalizeMeta();
          continue;
        }
        if (_isLegacyHeaderLine(cols)) {
          isRcvVenta42 = false;
          headerResolved = true;
          finalizeMeta();
          continue;
        }
        // Sin encabezado explícito: distinguir RCV_VENTA (42 cols) vs legado 15 cols
        isRcvVenta42 = cols.length >= 25;
        if (isRcvVenta42) {
          rcvColMap = _buildRcvVentaColumnMap(null);
        }
        headerResolved = true;
        finalizeMeta();
      } else if (_isRcvVentaHeader(cols) || _isLegacyHeaderLine(cols)) {
        continue;
      }

      if (isRcvVenta42) {
        String read(String key) {
          final idx = rcvColMap![key];
          if (idx == null || idx < 0 || idx >= cols.length) return '';
          return cols[idx].trim();
        }

        final rawTipo = read('tipoDoc');
        final parsedTipoCol = rawTipo.isEmpty
            ? null
            : int.tryParse(rawTipo.replaceAll(RegExp(r'[^0-9]'), ''));
        final tipoDte = parsedTipoCol ?? (resolvedDefaultTipoDte ?? 33);

        final folio = read('folio');
        final fechaDocto = parseFechaSii(read('fechaDocto'));
        if (folio.isEmpty || fechaDocto == null) {
          warnings.add(
            'Línea ${i + 1} omitida: folio o Fecha Docto inválidos ("$folio" / "${read('fechaDocto')}").',
          );
          continue;
        }

        final rawReclamo = read('fechaReclamo');
        final fechaReclamo = parseFechaSii(rawReclamo);
        final hasReclamo = _hasSiiDateOrFlag(rawReclamo, fechaReclamo);

        final rawAcuse = read('fechaAcuse');
        final fechaAcuse = parseFechaSii(rawAcuse);
        final hasAcuse = _hasSiiDateOrFlag(rawAcuse, fechaAcuse);

        final evento = hasReclamo
            ? 'Reclamado'
            : (hasAcuse ? 'Acuse Recibo' : '');

        final montoExento = _parseMontoSii(read('montoExento'));
        final montoNeto = _parseMontoSii(read('montoNeto'));
        final montoIva = _parseMontoSii(read('montoIva'));
        final rawTotal = _parseMontoSii(read('montoTotal'));
        final montoTotal = rawTotal != 0 ? rawTotal : (montoExento + montoNeto + montoIva);

        final rawFolioRef = read('folioReferencia');
        final folioRefClean = (rawFolioRef.isEmpty || rawFolioRef == '0') ? null : rawFolioRef;

        rows.add(
          SiiDteEmitidoRow(
            nro: int.tryParse(read('nro')),
            tipoDte: tipoDte,
            rutReceptor: normalizarRut(read('rutReceptor')),
            nombreEmpresa: read('nombreEmpresa'),
            folio: folio,
            fechaDocto: fechaDocto,
            montoNeto: montoNeto,
            montoExento: montoExento,
            montoIva: montoIva,
            montoTotal: montoTotal,
            fechaRecep: parseFechaSii(read('fechaRecep')),
            fechaAcuseRecibo: fechaAcuse,
            fechaReclamo: fechaReclamo,
            periodoContableOverride: effectivePeriodoOverride,
            folioReferencia: folioRefClean,
            evento: evento,
            codigoOtroImpto: read('codigoOtroImpto').isEmpty ? null : read('codigoOtroImpto'),
            valorOtroImpto: _parseMontoSii(read('valorOtroImpto')),
            tasaOtroImpto: read('tasaOtroImpto').isEmpty ? null : read('tasaOtroImpto'),
          ),
        );
        continue;
      }

      // ── Formato legado oficial SII DTE_EMITIDOS (15 columnas) ──
      if (cols.length < 10) {
        warnings.add('Línea ${i + 1} omitida: se esperaban al menos 10 columnas separadas por ";".');
        continue;
      }

      String col(int idx) => idx < cols.length ? cols[idx].trim() : '';

      final folio = col(3);
      final fechaDocto = parseFechaSii(col(4));
      if (folio.isEmpty || fechaDocto == null) {
        warnings.add('Línea ${i + 1} omitida: folio o Fecha Docto. inválidos ("$folio" / "${col(4)}").');
        continue;
      }

      rows.add(
        SiiDteEmitidoRow(
          nro: int.tryParse(col(0)),
          tipoDte: resolvedDefaultTipoDte ?? 33,
          rutReceptor: normalizarRut(col(1)),
          nombreEmpresa: col(2),
          folio: folio,
          fechaDocto: fechaDocto,
          totReparos: _parseMontoSii(col(5)),
          montoNeto: _parseMontoSii(col(6)),
          montoExento: _parseMontoSii(col(7)),
          montoIva: _parseMontoSii(col(8)),
          montoTotal: _parseMontoSii(col(9)),
          fechaRecep: parseFechaSii(col(10)),
          periodoContableOverride: effectivePeriodoOverride,
          evento: col(11),
          codigoOtroImpto: col(12).isEmpty ? null : col(12),
          valorOtroImpto: _parseMontoSii(col(13)),
          tasaOtroImpto: col(14).isEmpty ? null : col(14),
        ),
      );
    }

    int? detectedDteSummary = resolvedDefaultTipoDte;
    if (tieneColumnaTipoDoc && rows.isNotEmpty) {
      final unique = rows.map((r) => r.tipoDte).toSet();
      detectedDteSummary = unique.length == 1 ? unique.first : null;
    }

    final periodoAsignado = effectivePeriodoOverride ??
        (rows.isNotEmpty ? rows.first.periodoContable : null);

    return SiiDteVentaParseResult(
      rows: rows,
      warnings: warnings,
      formatoDetectado: isRcvVenta42
          ? SiiDteVentaParseResult.formatoRcvVenta42
          : SiiDteVentaParseResult.formatoLegacy15,
      tieneColumnaTipoDoc: tieneColumnaTipoDoc,
      tipoDteDetectado: detectedDteSummary,
      tipoDteOrigen: tipoDteOrigen,
      requiereSelectorTipoDte: requiereSelectorTipoDte,
      periodoContableAsignado: periodoAsignado,
    );
  }

  /// Wrapper retrocompatible que devuelve únicamente `({rows, warnings})`.
  static ({List<SiiDteEmitidoRow> rows, List<String> warnings}) parseCsv(
    String rawCsv, {
    String? fileName,
    int? fallbackTipoDte,
    String? periodoContableFallback,
  }) {
    final result = parse(
      rawCsv,
      fileName: fileName,
      fallbackTipoDte: fallbackTipoDte,
      periodoContableFallback: periodoContableFallback,
    );
    return (rows: result.rows, warnings: result.warnings);
  }

  /// Ejecuta el diagnóstico tributario completo sobre el CSV del SII cruzado contra
  /// los movimientos existentes del mandante en Cuenta Corriente.
  static DiagnosticoSiiLote diagnosticarCsv({
    required String rawCsv,
    required List<MovimientoCuentaCorriente> movimientosExistentes,
    DateTime? fechaReferencia,
    String? fileName,
    int? fallbackTipoDte,
    String? periodoContableFallback,
    String? rutMandanteEsperado,
  }) {
    final parsed = parse(
      rawCsv,
      fileName: fileName,
      fallbackTipoDte: fallbackTipoDte,
      periodoContableFallback: periodoContableFallback,
    );
    return diagnosticarLote(
      filas: parsed.rows,
      movimientosExistentes: movimientosExistentes,
      fechaReferencia: fechaReferencia,
      advertenciasIniciales: parsed.warnings,
      rutMandanteEsperado: rutMandanteEsperado,
    );
  }

  /// Ejecuta el diagnóstico tributario sobre filas ya parseadas del SII.
  ///
  /// Si [rutMandanteEsperado] viene informado, las filas pertenecientes a otro RUT cliente
  /// se separan en `otrosMandantesOmitidos` para evitar contaminación cruzada entre mandantes.
  static DiagnosticoSiiLote diagnosticarLote({
    required List<SiiDteEmitidoRow> filas,
    required List<MovimientoCuentaCorriente> movimientosExistentes,
    DateTime? fechaReferencia,
    List<String> advertenciasIniciales = const [],
    String? rutMandanteEsperado,
  }) {
    final refNow = fechaReferencia ?? DateTime.now();
    final refDate = DateTime(refNow.year, refNow.month, refNow.day);
    final expectedRut = normalizarRut(rutMandanteEsperado ?? '');

    final filasDelMandante = <SiiDteEmitidoRow>[];
    final otrosMandantesOmitidos = <SiiDteEmitidoRow>[];
    for (final row in filas) {
      if (expectedRut.isNotEmpty &&
          row.rutReceptor.isNotEmpty &&
          row.rutReceptor != expectedRut) {
        otrosMandantesOmitidos.add(row);
      } else {
        filasDelMandante.add(row);
      }
    }

    // Índice de documentos ya existentes en el tenant/mandante por (tipoMovimiento|folioNorm)
    final Map<String, MovimientoCuentaCorriente> existentesPorClave = {};
    // Índice de Notas de Crédito existentes por folioReferencia normalizado
    final Map<String, MovimientoCuentaCorriente> ncPorFolioReferencia = {};
    // Índice de firma (fecha + montoTotal) para detectar posibles duplicados de facturación
    final Map<String, String> folioPorFirmaExistente = {};

    for (final m in movimientosExistentes) {
      final folioKey = _normFolio(m.folioDte);
      if (folioKey.isNotEmpty &&
          (m.tipoMovimiento == TipoMovimientoCuentaCorriente.facturaEmitida ||
              m.tipoMovimiento == TipoMovimientoCuentaCorriente.notaDebito ||
              m.tipoMovimiento == TipoMovimientoCuentaCorriente.notaCredito)) {
        existentesPorClave['${m.tipoMovimiento}|$folioKey'] = m;
        if (m.tipoMovimiento == TipoMovimientoCuentaCorriente.facturaEmitida) {
          final firma = _firmaDuplicado(m.fechaDocumento, m.montoTotal.round());
          folioPorFirmaExistente.putIfAbsent(firma, () => m.folioDte);
        }
      }
      if (m.tipoMovimiento == TipoMovimientoCuentaCorriente.notaCredito) {
        final refKey = _normFolio(m.folioReferencia ?? '');
        if (refKey.isNotEmpty) {
          ncPorFolioReferencia[refKey] = m;
        }
      }
    }

    // Firmas dentro del mismo lote SII para folios con Acuse Recibo o vigentes (no reclamados)
    final Map<String, String> folioVigentePorFirmaLote = {};
    for (final row in filasDelMandante) {
      if (!row.esReclamado) {
        final firma = _firmaDuplicado(row.fechaDocto, row.montoTotal);
        folioVigentePorFirmaLote.putIfAbsent(firma, () => row.folio);
      }
    }

    final listosParaImportar = <SiiHallazgoFolio>[];
    final yaRegistrados = <SiiHallazgoFolio>[];
    final alertasReclamados = <SiiAlertaIvaRiesgo>[];
    final semaforoLey19983 = <SiiSemaforoLey19983>[];
    final advertencias = List<String>.from(advertenciasIniciales);
    final foliosProcesadosEnLote = <String>{};

    for (final row in filasDelMandante) {
      final folioKey = _normFolio(row.folio);
      final tipoMov = row.tipoMovimientoCuentaCorriente;
      final docKey = '$tipoMov|$folioKey';

      if (row.esReclamado) {
        final ncAsociada = ncPorFolioReferencia[folioKey];
        final tieneNc = ncAsociada != null;
        final ivaEnRiesgo = tieneNc ? 0 : row.montoIva;

        final firma = _firmaDuplicado(row.fechaDocto, row.montoTotal);
        String? dupFolio;
        if (folioVigentePorFirmaLote.containsKey(firma) &&
            _normFolio(folioVigentePorFirmaLote[firma]!) != folioKey) {
          dupFolio = folioVigentePorFirmaLote[firma];
        } else if (folioPorFirmaExistente.containsKey(firma) &&
            _normFolio(folioPorFirmaExistente[firma]!) != folioKey) {
          dupFolio = folioPorFirmaExistente[firma];
        }

        final esDup = dupFolio != null;
        final ivaFmt = NumberUtils.formatClp(row.montoIva);
        final dupTexto = esDup ? ' (posible duplicado de Folio #$dupFolio)' : '';
        final mensaje = tieneNc
            ? 'Folio #${row.folio} Reclamado$dupTexto — cubierto por NC #${ncAsociada.folioDte}.'
            : 'IVA en Riesgo ($ivaFmt) en Folio #${row.folio} Reclamado$dupTexto — emitir Nota de Crédito anuladora antes del F29.';

        alertasReclamados.add(
          SiiAlertaIvaRiesgo(
            row: row,
            tieneNcAnuladora: tieneNc,
            folioNcAnuladora: ncAsociada?.folioDte,
            ivaEnRiesgo: ivaEnRiesgo,
            esPosibleDuplicado: esDup,
            folioDuplicadoDe: dupFolio,
            mensaje: mensaje,
          ),
        );
        continue;
      }

      if (row.esAcuseRecibo) {
        final existente = existentesPorClave[docKey];
        if (existente != null) {
          yaRegistrados.add(
            SiiHallazgoFolio(
              row: row,
              yaExisteEnLibro: true,
              movimientoExistenteId: existente.id,
              detalle: 'Folio #${row.folio} ya existe en Cuenta Corriente (omitido para evitar duplicado).',
            ),
          );
        } else if (foliosProcesadosEnLote.contains(docKey)) {
          advertencias.add('Folio #${row.folio} repetido dentro del mismo CSV SII (omitido duplicado).');
        } else {
          foliosProcesadosEnLote.add(docKey);
          listosParaImportar.add(
            SiiHallazgoFolio(
              row: row,
              yaExisteEnLibro: false,
              detalle: 'Acuse Recibo verificado — listo para registrar como $tipoMov.',
            ),
          );
        }
        continue;
      }

      // Sin Acuse Recibo ni Reclamado: Semáforo Ley 19.983 (8 días corridos desde Fecha Recepción / Fecha Docto)
      final baseDate = row.fechaRecep ?? row.fechaDocto;
      final docDate = DateTime(baseDate.year, baseDate.month, baseDate.day);
      final rawDiff = refDate.difference(docDate).inDays;
      final diasTranscurridos = rawDiff < 0 ? 0 : rawDiff;
      final diasRestantes =
          (SiiSemaforoLey19983.plazoLegalDias - diasTranscurridos).clamp(0, SiiSemaforoLey19983.plazoLegalDias);
      final cumplida = diasTranscurridos >= SiiSemaforoLey19983.plazoLegalDias;
      final nivel = cumplida
          ? 'VERDE'
          : (diasTranscurridos >= 5 ? 'AMARILLO' : 'INFO');
      final resumen = cumplida
          ? 'Folio #${row.folio}: $diasTranscurridos días corridos — Aceptación tácita Ley 19.983 cumplida.'
          : 'Folio #${row.folio}: $diasTranscurridos de 8 días corridos (restan $diasRestantes día(s) para aceptación tácita).';

      semaforoLey19983.add(
        SiiSemaforoLey19983(
          row: row,
          diasTranscurridos: diasTranscurridos,
          diasRestantes: diasRestantes,
          aceptacionTacitaCumplida: cumplida,
          nivel: nivel,
          resumen: resumen,
        ),
      );
    }

    return DiagnosticoSiiLote(
      filasParseadas: filas,
      listosParaImportar: listosParaImportar,
      yaRegistrados: yaRegistrados,
      alertasReclamados: alertasReclamados,
      semaforoLey19983: semaforoLey19983,
      otrosMandantesOmitidos: otrosMandantesOmitidos,
      advertenciasParseo: advertencias,
    );
  }

  /// Convierte los folios listos del diagnóstico SII en movimientos auditables
  /// (`FACTURA_EMITIDA`, `NOTA_DEBITO` o `NOTA_CREDITO`) para `movimientos_cuenta_corriente`.
  static List<MovimientoCuentaCorriente> construirMovimientosParaImportar({
    required List<SiiHallazgoFolio> listos,
    required String idEmpresa,
    required String clienteId,
    required String clienteNombre,
    required String creadoPor,
    int? plazoPagoDias,
    String Function(SiiDteEmitidoRow row)? idBuilder,
    DateTime? creadoAt,
  }) {
    final now = creadoAt ?? DateTime.now();
    return listos.map((h) {
      final row = h.row;
      final tipoMov = row.tipoMovimientoCuentaCorriente;
      final vencimiento = (tipoMov != TipoMovimientoCuentaCorriente.notaCredito &&
              plazoPagoDias != null &&
              plazoPagoDias > 0)
          ? row.fechaDocto.add(Duration(days: plazoPagoDias))
          : null;
      final cleanFolioRef = (row.folioReferencia ?? '').trim();
      final effectiveFolioRef = tipoMov == TipoMovimientoCuentaCorriente.notaCredito
          ? (cleanFolioRef.isNotEmpty && cleanFolioRef != '0'
              ? cleanFolioRef
              : 'SII-NC-${row.folio.trim()}')
          : (cleanFolioRef.isNotEmpty && cleanFolioRef != '0' ? cleanFolioRef : null);

      return MovimientoCuentaCorriente(
        id: idBuilder?.call(row) ?? '',
        idEmpresa: idEmpresa.trim(),
        clienteId: clienteId.trim(),
        clienteNombre: clienteNombre.trim(),
        tipoMovimiento: tipoMov,
        folioDte: row.folio.trim(),
        folioReferencia: effectiveFolioRef,
        montoNeto: row.montoNeto.toDouble(),
        montoIva: row.montoIva.toDouble(),
        montoTotal: row.montoTotal.toDouble(),
        fechaDocumento: row.fechaDocto,
        fechaVencimiento: vencimiento,
        periodoContable: row.periodoContable,
        estadoDocumento: EstadoDocumentoCuentaCorriente.pendiente,
        motivo: 'Importado desde CSV SII (Acuse Recibo · DTE ${row.tipoDte})',
        creadoPor: creadoPor.trim(),
        creadoAt: now,
      );
    }).toList();
  }

  static String _firmaDuplicado(DateTime fecha, int montoTotal) =>
      '${fecha.year}-${fecha.month.toString().padLeft(2, '0')}-${fecha.day.toString().padLeft(2, '0')}|$montoTotal';
}

