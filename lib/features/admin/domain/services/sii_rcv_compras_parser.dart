import 'dart:convert';
import 'dart:typed_data';

import '../../../../core/utils/number_utils.dart';
import '../models/cuenta_por_pagar_model.dart';
import 'cuenta_corriente_service.dart';
import 'sii_dte_csv_parser.dart';

/// Fila normalizada del Registro de Compras del SII (`RCV_COMPRAS`).
class SiiRcvCompraRow {
  final int? nro;
  final int tipoDte;
  final String tipoCompra;
  final String rutProveedor;
  final String razonSocial;
  final String folio;
  final DateTime fechaDocto;
  final DateTime? fechaRecepcion;
  final String? periodoContableOverride;
  final int montoExento;
  final int montoNeto;
  final int montoIvaRecuperable;
  final int montoIvaNoRecuperable;
  final String? codigoOtroImpuesto;
  final int otrosImpuestos;
  final int montoTotal;

  const SiiRcvCompraRow({
    this.nro,
    required this.tipoDte,
    this.tipoCompra = 'Del Giro',
    required this.rutProveedor,
    required this.razonSocial,
    required this.folio,
    required this.fechaDocto,
    this.fechaRecepcion,
    this.periodoContableOverride,
    this.montoExento = 0,
    required this.montoNeto,
    required this.montoIvaRecuperable,
    this.montoIvaNoRecuperable = 0,
    this.codigoOtroImpuesto,
    this.otrosImpuestos = 0,
    required this.montoTotal,
  });

  bool get esNotaCredito => TipoDteCompra.isNotaCredito(tipoDte);
  int get sign => esNotaCredito ? -1 : 1;

  /// Período tributario RCV (`YYYY-MM`): prioriza el período explícito del archivo SII (`_YYYYMM_`)
  /// o el mes activo seleccionado en la UI, y solo recurre a `fechaDocto` como último fallback.
  String get periodoContable {
    final override = periodoContableOverride?.trim() ?? '';
    if (override.isNotEmpty) return override;
    return CuentaCorrienteService.formatPeriodo(fechaDocto);
  }

  String get dedupKey => CuentaPorPagarModel.buildDedupKey(
        tipoDte: tipoDte,
        rutEmisor: rutProveedor,
        folio: folio,
      );

  String get categoriaSugerida => CategoriaCompraCxp.inferirCategoria(
        razonSocial,
        tipoCompra: tipoCompra,
        codigoOtroImpuesto: codigoOtroImpuesto,
      );

  SiiRcvCompraRow copyWith({
    int? tipoDte,
    String? periodoContableOverride,
  }) {
    return SiiRcvCompraRow(
      nro: nro,
      tipoDte: tipoDte ?? this.tipoDte,
      tipoCompra: tipoCompra,
      rutProveedor: rutProveedor,
      razonSocial: razonSocial,
      folio: folio,
      fechaDocto: fechaDocto,
      fechaRecepcion: fechaRecepcion,
      periodoContableOverride: periodoContableOverride ?? this.periodoContableOverride,
      montoExento: montoExento,
      montoNeto: montoNeto,
      montoIvaRecuperable: montoIvaRecuperable,
      montoIvaNoRecuperable: montoIvaNoRecuperable,
      codigoOtroImpuesto: codigoOtroImpuesto,
      otrosImpuestos: otrosImpuestos,
      montoTotal: montoTotal,
    );
  }

  /// Convierte esta fila en un [CuentaPorPagarModel] listo para persistencia atómica en el tenant.
  CuentaPorPagarModel toCuentaPorPagar({
    required String idEmpresa,
    required String creadoPor,
    DateTime? creadoAt,
    int plazoVencimientoDiasDefault = 30,
  }) {
    final now = creadoAt ?? DateTime.now();
    return CuentaPorPagarModel(
      id: CuentaPorPagarModel.buildDeterministicDocId(
        idEmpresa: idEmpresa,
        tipoDte: tipoDte,
        rutEmisor: rutProveedor,
        folio: folio,
      ),
      idEmpresa: idEmpresa.trim(),
      origen: CuentaPorPagarModel.origenRcvCompras,
      tipoDte: tipoDte,
      tipoCompra: tipoCompra.trim().isEmpty ? 'Del Giro' : tipoCompra.trim(),
      rutEmisor: rutProveedor,
      razonSocialEmisor: razonSocial.trim(),
      folio: folio.trim(),
      fechaDocumento: fechaDocto,
      fechaRecepcion: fechaRecepcion,
      fechaVencimiento: esNotaCredito
          ? fechaDocto
          : fechaDocto.add(Duration(days: plazoVencimientoDiasDefault)),
      periodoContable: periodoContable,
      categoria: categoriaSugerida,
      montoExento: montoExento.abs().toDouble(),
      montoNeto: montoNeto.abs().toDouble(),
      montoIvaRecuperable: montoIvaRecuperable.abs().toDouble(),
      montoIvaNoRecuperable: montoIvaNoRecuperable.abs().toDouble(),
      otrosImpuestos: otrosImpuestos.abs().toDouble(),
      montoTotal: montoTotal.abs().toDouble(),
      estado: EstadoCuentaPorPagar.pendiente,
      creadoPor: creadoPor.trim(),
      creadoAt: now,
    );
  }
}

/// Metadatos extraídos del nombre de archivo oficial del SII
/// (`RCV_COMPRA_REGISTRO_<RUT>_<YYYYMM>_<TIPODTE>.csv`).
class SiiRcvFileNameMeta {
  final int? tipoDte;
  final String? periodoContable;

  const SiiRcvFileNameMeta({this.tipoDte, this.periodoContable});
}

/// Resultado estructurado del parseo de un CSV `RCV_COMPRAS` del SII (consolidado o por tipo DTE).
class SiiRcvParseResult {
  static const String origenColumnaCsv = 'COLUMNA_CSV';
  static const String origenNombreArchivo = 'NOMBRE_ARCHIVO';
  static const String origenSelectorManual = 'SELECTOR_MANUAL';

  static const String periodoOrigenArchivo = 'NOMBRE_ARCHIVO';
  static const String periodoOrigenMesActivo = 'MES_ACTIVO';
  static const String periodoOrigenFechaDocto = 'FECHA_DOCTO';

  final List<SiiRcvCompraRow> rows;
  final List<String> warnings;
  final bool tieneColumnaTipoDoc;
  final int? tipoDteDetectado;
  final String tipoDteOrigen;
  final bool requiereSelectorTipoDte;
  final String? periodoContableAsignado;
  final String periodoOrigen;
  final bool esArchivoVentasEquivocado;

  const SiiRcvParseResult({
    required this.rows,
    required this.warnings,
    required this.tieneColumnaTipoDoc,
    required this.tipoDteDetectado,
    required this.tipoDteOrigen,
    required this.requiereSelectorTipoDte,
    required this.periodoContableAsignado,
    required this.periodoOrigen,
    this.esArchivoVentasEquivocado = false,
  });

  /// Reemplaza el `tipoDte` en todas las filas en memoria (útil para el selector manual de la vista previa).
  List<SiiRcvCompraRow> rowsWithTipoDte(int tipoDte) {
    if (tieneColumnaTipoDoc) return rows;
    return rows.map((r) => r.copyWith(tipoDte: tipoDte)).toList();
  }
}

/// Resultado de evaluación de duplicidad por folio + RUT emisor + tipo DTE dentro del tenant.
class RcvCompraDiagnosticoItem {
  final SiiRcvCompraRow row;
  final String? existingDocId;
  final String motivo;

  const RcvCompraDiagnosticoItem({
    required this.row,
    this.existingDocId,
    required this.motivo,
  });
}

/// Diagnóstico consolidado de un archivo `RCV_COMPRAS` del SII antes de importar a Firestore.
class DiagnosticoRcvComprasLote {
  final List<SiiRcvCompraRow> filasParseadas;
  final List<SiiRcvCompraRow> listosParaImportar;
  final List<RcvCompraDiagnosticoItem> duplicadosEnLibro;
  final List<RcvCompraDiagnosticoItem> duplicadosEnArchivo;
  final List<String> advertenciasParseo;

  const DiagnosticoRcvComprasLote({
    required this.filasParseadas,
    required this.listosParaImportar,
    required this.duplicadosEnLibro,
    required this.duplicadosEnArchivo,
    required this.advertenciasParseo,
  });

  int get totalNetoListos =>
      listosParaImportar.fold<int>(0, (acc, r) => acc + (r.montoNeto.abs() * r.sign));

  int get totalIvaCreditoListos =>
      listosParaImportar.fold<int>(0, (acc, r) => acc + (r.montoIvaRecuperable.abs() * r.sign));

  int get totalBrutoListos =>
      listosParaImportar.fold<int>(0, (acc, r) => acc + (r.montoTotal.abs() * r.sign));

  int get countNotasCredito =>
      listosParaImportar.where((r) => r.esNotaCredito).length;

  int get totalDuplicados => duplicadosEnLibro.length + duplicadosEnArchivo.length;
}

/// Motor puro API-First para parsear, normalizar y deduplicar CSV oficial `RCV_COMPRAS` del SII.
///
/// - Soporta formato consolidado (con columna `Tipo Doc`) y formato detalle por tipo de documento
///   (`RCV_COMPRA_REGISTRO_<RUT>_<YYYYMM>_<TIPODTE>.csv`, 26 columnas sin `Tipo Doc`, con `;` final).
/// - Soporta UTF-8 (con/sin BOM) y Latin-1 (ISO-8859-1) vía [SiiDteCsvParser.decodeBytes].
/// - Soporta separador `;` (estándar SII Chile) y `,`.
/// - Deduplicación determinista por `(tipoDte, rutEmisorNorm, folioNorm)` aislada por `idEmpresa`.
class SiiRcvComprasParser {
  const SiiRcvComprasParser._();

  /// Códigos DTE oficiales válidos en archivos RCV de Compras del SII.
  static const List<int> validSiiDteCodes = [
    TipoDteCompra.facturaElectronica, // 33
    TipoDteCompra.facturaExenta, // 34
    TipoDteCompra.facturaCompra, // 46
    TipoDteCompra.notaDebito, // 56
    TipoDteCompra.notaCredito, // 61
  ];

  static String decodeBytes(Uint8List bytes) => SiiDteCsvParser.decodeBytes(bytes);

  /// Extrae código DTE (`33`, `34`, `46`, `56`, `61`) y período tributario (`YYYY-MM`)
  /// desde el nombre oficial SII (ej. `RCV_COMPRA_REGISTRO_12067172-3_202612_33.csv`).
  static SiiRcvFileNameMeta extractMetadataFromFileName(String? fileName) {
    final raw = fileName?.trim() ?? '';
    if (raw.isEmpty) return const SiiRcvFileNameMeta();

    // Quitar ruta si viene completa y extensión (.csv / .txt) + sufijo de copia de navegador " (1)"
    final baseName = raw.split(RegExp(r'[/\\]')).last;
    var stem = baseName.replaceFirst(RegExp(r'\.(csv|txt)$', caseSensitive: false), '');
    stem = stem.replaceFirst(RegExp(r'\s*\(\d+\)\s*$'), '').trim();

    String? periodo;
    final perMatch = RegExp(r'(?:^|[_-])((?:19|20)\d{2})(0[1-9]|1[0-2])(?:$|[_-])').firstMatch(stem);
    if (perMatch != null) {
      periodo = '${perMatch.group(1)}-${perMatch.group(2)}';
    }

    int? tipoDte;
    final strictDteMatch =
        RegExp(r'_(?:19|20)\d{2}(?:0[1-9]|1[0-2])_(33|34|46|56|61)(?:$|[_\s-])').firstMatch(stem);
    if (strictDteMatch != null) {
      tipoDte = int.tryParse(strictDteMatch.group(1)!);
    } else {
      final trailingDteMatch = RegExp(r'[_-](33|34|46|56|61)$').firstMatch(stem);
      if (trailingDteMatch != null) {
        tipoDte = int.tryParse(trailingDteMatch.group(1)!);
      }
    }

    return SiiRcvFileNameMeta(
      tipoDte: tipoDte != null && validSiiDteCodes.contains(tipoDte) ? tipoDte : null,
      periodoContable: periodo,
    );
  }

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

  static String _detectDelimiter(String firstNonEmptyLine) {
    final semicolons = ';'.allMatches(firstNonEmptyLine).length;
    final commas = ','.allMatches(firstNonEmptyLine).length;
    return semicolons >= commas ? ';' : ',';
  }

  static List<String> _splitLine(String line, String delimiter) {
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
      } else if (ch == delimiter && !inQuotes) {
        result.add(buffer.toString().trim());
        buffer.clear();
      } else {
        buffer.write(ch);
      }
    }
    result.add(buffer.toString().trim());
    return result;
  }

  static int _parseMonto(String raw) {
    final cleaned = raw.trim();
    if (cleaned.isEmpty) return 0;
    final parsed = NumberUtils.parseClpInt(cleaned, allowNegative: true);
    if (parsed != null) return parsed;
    final dec = NumberUtils.parseClDecimal(cleaned, allowNegative: true);
    if (dec != null) return dec.round();
    final digits = cleaned.replaceAll('.', '').replaceAll('\$', '').replaceAll(' ', '');
    return int.tryParse(digits) ?? 0;
  }

  /// Detecta si el archivo corresponde a un `RCV_VENTA` (DTE Emitidos / CxC) en vez de Compras (CxP).
  static bool _looksLikeRcvVenta({String? fileName, List<String>? headerCols}) {
    final baseName = (fileName ?? '').trim().split(RegExp(r'[/\\]')).last.toUpperCase();
    if (baseName.contains('RCV_VENTA') && !baseName.contains('RCV_COMPRA')) {
      return true;
    }
    if (headerCols != null && headerCols.length >= 4) {
      final norm = headerCols.map(_normHeader).toList();
      final hasVentaSignals = norm.any((h) => h.contains('tipo venta') || h.contains('rut cliente'));
      final hasCompraSignals =
          norm.any((h) => h.contains('tipo compra') || h.contains('rut proveedor'));
      if (hasVentaSignals && !hasCompraSignals) return true;
    }
    return false;
  }

  /// Reconoce la cabecera SII tanto en formato detalle (sin `Tipo Doc`: `RUT Proveedor` + `Folio`
  /// + `Fecha Docto` + `Monto Total`) como en formato consolidado (con `Tipo Doc`).
  static bool _looksLikeHeader(List<String> cols) {
    if (cols.length < 5) return false;
    final normalized = cols.map(_normHeader).toList();
    final hasRut = normalized.any(
      (h) => h.contains('rut proveedor') || h.contains('rut emisor') || h == 'rut',
    );
    final hasFolio = normalized.any((h) => h == 'folio' || h.startsWith('folio '));
    final hasFechaDocto = normalized.any(
      (h) => h.contains('fecha docto') || h.contains('fecha documento') || h == 'fecha',
    );
    final hasMontoTotal = normalized.any((h) => h.contains('monto total') || h == 'total');
    final hasTipoDoc = normalized.any((h) => h.contains('tipo doc') || h.contains('tipo dte'));

    if (hasRut && hasFolio && hasFechaDocto && hasMontoTotal) return true;
    return hasTipoDoc && (hasRut || hasFolio);
  }

  /// Mapeo dinámico sobre encabezados detectados o fallback posicional (consolidado o detalle 26 cols).
  static Map<String, int> _buildColumnMap(List<String>? headerCols, {List<String>? sampleDataCols}) {
    if (headerCols == null) {
      // Si no hay encabezados, detectar si col[1] es Tipo Doc numérico (consolidado) o Tipo Compra textual (detalle SII)
      final secondCol = (sampleDataCols != null && sampleDataCols.length > 1) ? sampleDataCols[1].trim() : '';
      final secondIsDte = validSiiDteCodes.contains(int.tryParse(secondCol));
      if (!secondIsDte) {
        // Layout oficial SII detalle por tipo DTE (26 columnas, sin Tipo Doc)
        return const {
          'nro': 0,
          'tipoCompra': 1,
          'rutProveedor': 2,
          'razonSocial': 3,
          'folio': 4,
          'fechaDocto': 5,
          'fechaRecepcion': 6,
          'montoExento': 8,
          'montoNeto': 9,
          'montoIvaRec': 10,
          'montoIvaNoRec': 11,
          'montoTotal': 13,
          'imptoSinDerecho': 17,
          'codigoOtroImpto': 23,
          'valorOtroImpto': 24,
        };
      }
      // Layout consolidado oficial SII RCV_COMPRAS (con Tipo Doc en col 1)
      return const {
        'nro': 0,
        'tipoDoc': 1,
        'tipoCompra': 2,
        'rutProveedor': 3,
        'razonSocial': 4,
        'folio': 5,
        'fechaDocto': 6,
        'fechaRecepcion': 7,
        'montoExento': 9,
        'montoNeto': 10,
        'montoIvaRec': 11,
        'montoIvaNoRec': 12,
        'montoTotal': 14,
        'imptoSinDerecho': 18,
        'codigoOtroImpto': 24,
        'valorOtroImpto': 25,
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
      } else if (h.contains('tipo compra')) {
        map.putIfAbsent('tipoCompra', () => i);
      } else if (h.contains('rut proveedor') || h.contains('rut emisor') || h == 'rut') {
        map.putIfAbsent('rutProveedor', () => i);
      } else if (h.contains('razon social') || h.contains('proveedor') || h.contains('nombre')) {
        if (!h.contains('rut')) map.putIfAbsent('razonSocial', () => i);
      } else if ((h == 'folio' || h.startsWith('folio ')) && !h.contains('referencia')) {
        map.putIfAbsent('folio', () => i);
      } else if (h.contains('fecha docto') || h.contains('fecha documento') || h == 'fecha') {
        map.putIfAbsent('fechaDocto', () => i);
      } else if (h.contains('fecha recep')) {
        map.putIfAbsent('fechaRecepcion', () => i);
      } else if (h.contains('monto exento') || h == 'exento') {
        map.putIfAbsent('montoExento', () => i);
      } else if (h == 'monto neto' || h == 'neto') {
        map.putIfAbsent('montoNeto', () => i);
      } else if (h.contains('iva no recuperable')) {
        map.putIfAbsent('montoIvaNoRec', () => i);
      } else if (h.contains('iva recuperable') || h == 'monto iva' || h == 'iva') {
        map.putIfAbsent('montoIvaRec', () => i);
      } else if (h.contains('monto total') || h == 'total') {
        map.putIfAbsent('montoTotal', () => i);
      } else if (h.contains('impto sin derecho') || h.contains('impuesto sin derecho')) {
        map.putIfAbsent('imptoSinDerecho', () => i);
      } else if (h.contains('codigo otro imp')) {
        map.putIfAbsent('codigoOtroImpto', () => i);
      } else if (h.contains('valor otro') || h.contains('otros impuestos')) {
        map.putIfAbsent('valorOtroImpto', () => i);
      }
    }
    return map;
  }

  /// Parsea texto CSV `RCV_COMPRAS` del SII soportando formato consolidado (con `Tipo Doc`) y
  /// formato detalle por tipo de documento (`RCV_COMPRA_REGISTRO_<RUT>_<YYYYMM>_<TIPODTE>.csv`).
  ///
  /// Prioridad para `periodoContable`:
  /// 1. Período `_YYYYMM_` del [fileName] oficial del SII.
  /// 2. [periodoContableFallback] (mes activo seleccionado en `CxpFlujoCajaView`).
  /// 3. Derivado de `Fecha Docto` (solo si no se entregó ninguno de los anteriores).
  static SiiRcvParseResult parse(
    String rawCsv, {
    String? fileName,
    int? fallbackTipoDte,
    String? periodoContableFallback,
  }) {
    final cleaned = rawCsv.replaceFirst('\uFEFF', '');
    final lines = const LineSplitter().convert(cleaned);

    final nonEmptyLines = lines.where((l) => l.trim().isNotEmpty).toList();
    if (nonEmptyLines.isEmpty) {
      return const SiiRcvParseResult(
        rows: <SiiRcvCompraRow>[],
        warnings: ['El archivo CSV está vacío.'],
        tieneColumnaTipoDoc: false,
        tipoDteDetectado: null,
        tipoDteOrigen: SiiRcvParseResult.origenSelectorManual,
        requiereSelectorTipoDte: false,
        periodoContableAsignado: null,
        periodoOrigen: SiiRcvParseResult.periodoOrigenFechaDocto,
      );
    }

    final delimiter = _detectDelimiter(nonEmptyLines.first);
    final firstCols = _splitLine(nonEmptyLines.first, delimiter);
    if (_looksLikeRcvVenta(fileName: fileName, headerCols: firstCols)) {
      return const SiiRcvParseResult(
        rows: <SiiRcvCompraRow>[],
        warnings: [
          'Este archivo corresponde a un Registro de Ventas (RCV_VENTA / DTE Emitidos) del SII. Impórtalo en Cuenta Corriente por Mandante (CxC), no en CxP & Flujo de Caja.',
        ],
        tieneColumnaTipoDoc: false,
        tipoDteDetectado: null,
        tipoDteOrigen: SiiRcvParseResult.origenSelectorManual,
        requiereSelectorTipoDte: false,
        periodoContableAsignado: null,
        periodoOrigen: SiiRcvParseResult.periodoOrigenFechaDocto,
        esArchivoVentasEquivocado: true,
      );
    }

    final fileMeta = extractMetadataFromFileName(fileName);
    final cleanPeriodoFallback = periodoContableFallback?.trim() ?? '';
    final String? effectivePeriodoOverride;
    final String periodoOrigen;
    if (fileMeta.periodoContable != null) {
      effectivePeriodoOverride = fileMeta.periodoContable;
      periodoOrigen = SiiRcvParseResult.periodoOrigenArchivo;
    } else if (cleanPeriodoFallback.isNotEmpty) {
      effectivePeriodoOverride = cleanPeriodoFallback;
      periodoOrigen = SiiRcvParseResult.periodoOrigenMesActivo;
    } else {
      effectivePeriodoOverride = null;
      periodoOrigen = SiiRcvParseResult.periodoOrigenFechaDocto;
    }

    Map<String, int>? colMap;
    final rows = <SiiRcvCompraRow>[];
    final warnings = <String>[];

    bool tieneColumnaTipoDoc = false;
    int? resolvedDefaultTipoDte;
    String tipoDteOrigen = SiiRcvParseResult.origenColumnaCsv;
    bool requiereSelectorTipoDte = false;

    void finalizeTipoDteResolution() {
      tieneColumnaTipoDoc = colMap!.containsKey('tipoDoc');
      if (tieneColumnaTipoDoc) {
        tipoDteOrigen = SiiRcvParseResult.origenColumnaCsv;
        requiereSelectorTipoDte = false;
        resolvedDefaultTipoDte = fileMeta.tipoDte ?? fallbackTipoDte;
      } else if (fileMeta.tipoDte != null) {
        tipoDteOrigen = SiiRcvParseResult.origenNombreArchivo;
        requiereSelectorTipoDte = false;
        resolvedDefaultTipoDte = fileMeta.tipoDte;
      } else {
        tipoDteOrigen = SiiRcvParseResult.origenSelectorManual;
        requiereSelectorTipoDte = true;
        resolvedDefaultTipoDte = fallbackTipoDte ?? TipoDteCompra.facturaElectronica;
      }
    }

    for (int i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;

      final cols = _splitLine(line, delimiter);
      if (colMap == null && _looksLikeHeader(cols)) {
        colMap = _buildColumnMap(cols);
        finalizeTipoDteResolution();
        continue;
      }
      if (colMap == null) {
        colMap = _buildColumnMap(null, sampleDataCols: cols);
        finalizeTipoDteResolution();
      }

      String read(String key) {
        final idx = colMap![key];
        if (idx == null || idx < 0 || idx >= cols.length) return '';
        return cols[idx].trim();
      }

      final rawTipo = read('tipoDoc');
      final parsedTipoCol = rawTipo.isEmpty
          ? null
          : int.tryParse(rawTipo.replaceAll(RegExp(r'[^0-9]'), ''));
      final tipoDte = parsedTipoCol ?? (!tieneColumnaTipoDoc ? resolvedDefaultTipoDte : null);
      final rut = SiiDteCsvParser.normalizarRut(read('rutProveedor'));
      final razon = read('razonSocial');
      final folio = read('folio');
      final fechaDocto = SiiDteCsvParser.parseFechaSii(read('fechaDocto'));

      if (tipoDte == null || rut.isEmpty || folio.isEmpty || fechaDocto == null) {
        warnings.add(
          'Línea ${i + 1} omitida: faltan datos obligatorios (Tipo DTE="$rawTipo", RUT="$rut", Folio="$folio", Fecha="${read('fechaDocto')}").',
        );
        continue;
      }

      final exento = _parseMonto(read('montoExento'));
      final neto = _parseMonto(read('montoNeto'));
      final ivaRec = _parseMonto(read('montoIvaRec'));
      final ivaNoRec = _parseMonto(read('montoIvaNoRec'));
      final valorOtroImpto = _parseMonto(read('valorOtroImpto'));
      final imptoSinDerecho = _parseMonto(read('imptoSinDerecho'));
      final codigoOtro = read('codigoOtroImpto');
      final rawTotal = _parseMonto(read('montoTotal'));

      // Evita doble conteo si el SII repite el impuesto específico en ambas columnas
      final int otrosImp;
      if (valorOtroImpto != 0 && imptoSinDerecho != 0) {
        final diff = rawTotal != 0 ? (rawTotal - (exento + neto + ivaRec + ivaNoRec)) : 0;
        otrosImp = (diff == valorOtroImpto + imptoSinDerecho)
            ? (valorOtroImpto + imptoSinDerecho)
            : valorOtroImpto;
      } else {
        otrosImp = valorOtroImpto != 0 ? valorOtroImpto : imptoSinDerecho;
      }

      // Respeta literalmente el Monto Total del SII (aceptando diferencias por IEPD / otros impuestos)
      final total = rawTotal != 0 ? rawTotal : (exento + neto + ivaRec + ivaNoRec + otrosImp);

      if (total == 0 && neto == 0 && exento == 0) {
        warnings.add('Línea ${i + 1} omitida: documento folio $folio con monto total \$0.');
        continue;
      }

      rows.add(
        SiiRcvCompraRow(
          nro: int.tryParse(read('nro')),
          tipoDte: tipoDte,
          tipoCompra: read('tipoCompra').isEmpty ? 'Del Giro' : read('tipoCompra'),
          rutProveedor: rut,
          razonSocial: razon.isEmpty ? 'Proveedor $rut' : razon,
          folio: folio,
          fechaDocto: fechaDocto,
          fechaRecepcion: SiiDteCsvParser.parseFechaSii(read('fechaRecepcion')),
          periodoContableOverride: effectivePeriodoOverride,
          montoExento: exento,
          montoNeto: neto,
          montoIvaRecuperable: ivaRec,
          montoIvaNoRecuperable: ivaNoRec,
          codigoOtroImpuesto: codigoOtro.isEmpty ? null : codigoOtro,
          otrosImpuestos: otrosImp,
          montoTotal: total,
        ),
      );
    }

    int? detectedDteSummary = resolvedDefaultTipoDte;
    if (tieneColumnaTipoDoc && rows.isNotEmpty) {
      final uniqueDtes = rows.map((r) => r.tipoDte).toSet();
      detectedDteSummary = uniqueDtes.length == 1 ? uniqueDtes.first : null;
    }

    final periodoAsignado = effectivePeriodoOverride ??
        (rows.isNotEmpty ? rows.first.periodoContable : null);

    return SiiRcvParseResult(
      rows: rows,
      warnings: warnings,
      tieneColumnaTipoDoc: tieneColumnaTipoDoc,
      tipoDteDetectado: detectedDteSummary,
      tipoDteOrigen: tipoDteOrigen,
      requiereSelectorTipoDte: requiereSelectorTipoDte,
      periodoContableAsignado: periodoAsignado,
      periodoOrigen: periodoOrigen,
    );
  }

  /// Wrapper retrocompatible que devuelve únicamente `({rows, warnings})`.
  static ({List<SiiRcvCompraRow> rows, List<String> warnings}) parseCsv(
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

  /// Ejecuta parseo + detección de duplicados por `(tipoDte, rutEmisor, folio)` aislada por [idEmpresa].
  static DiagnosticoRcvComprasLote diagnosticarCsv({
    required String rawCsv,
    required String idEmpresa,
    required Iterable<CuentaPorPagarModel> existentes,
    String? fileName,
    int? fallbackTipoDte,
    String? periodoContableFallback,
  }) {
    final parsed = parse(
      rawCsv,
      fileName: fileName,
      fallbackTipoDte: fallbackTipoDte,
      periodoContableFallback: periodoContableFallback,
    );
    return diagnosticarLote(
      filas: parsed.rows,
      idEmpresa: idEmpresa,
      existentes: existentes,
      advertenciasIniciales: parsed.warnings,
    );
  }

  static DiagnosticoRcvComprasLote diagnosticarLote({
    required List<SiiRcvCompraRow> filas,
    required String idEmpresa,
    required Iterable<CuentaPorPagarModel> existentes,
    List<String> advertenciasIniciales = const [],
  }) {
    final cleanEmp = idEmpresa.trim();
    final existingByKey = <String, CuentaPorPagarModel>{};
    for (final doc in existentes) {
      if (doc.idEmpresa.trim() != cleanEmp) continue;
      if (doc.isAnulado) continue;
      existingByKey[doc.dedupKey] = doc;
    }

    final seenInFile = <String>{};
    final listos = <SiiRcvCompraRow>[];
    final dupLibro = <RcvCompraDiagnosticoItem>[];
    final dupArchivo = <RcvCompraDiagnosticoItem>[];

    for (final row in filas) {
      final key = row.dedupKey;
      final existing = existingByKey[key];
      if (existing != null) {
        dupLibro.add(RcvCompraDiagnosticoItem(
          row: row,
          existingDocId: existing.id,
          motivo:
              'Ya existe en CxP (${TipoDteCompra.shortBadge(row.tipoDte)} #${row.folio} · ${row.rutProveedor})',
        ));
        continue;
      }
      if (!seenInFile.add(key)) {
        dupArchivo.add(RcvCompraDiagnosticoItem(
          row: row,
          motivo:
              'Duplicado dentro del mismo archivo CSV (${TipoDteCompra.shortBadge(row.tipoDte)} #${row.folio} · ${row.rutProveedor})',
        ));
        continue;
      }
      listos.add(row);
    }

    return DiagnosticoRcvComprasLote(
      filasParseadas: filas,
      listosParaImportar: listos,
      duplicadosEnLibro: dupLibro,
      duplicadosEnArchivo: dupArchivo,
      advertenciasParseo: advertenciasIniciales,
    );
  }
}

