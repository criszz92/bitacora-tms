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
  final int montoExento;
  final int montoNeto;
  final int montoIvaRecuperable;
  final int montoIvaNoRecuperable;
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
    this.montoExento = 0,
    required this.montoNeto,
    required this.montoIvaRecuperable,
    this.montoIvaNoRecuperable = 0,
    this.otrosImpuestos = 0,
    required this.montoTotal,
  });

  bool get esNotaCredito => TipoDteCompra.isNotaCredito(tipoDte);
  int get sign => esNotaCredito ? -1 : 1;

  String get periodoContable => CuentaCorrienteService.formatPeriodo(fechaDocto);

  String get dedupKey => CuentaPorPagarModel.buildDedupKey(
        tipoDte: tipoDte,
        rutEmisor: rutProveedor,
        folio: folio,
      );

  String get categoriaSugerida =>
      CategoriaCompraCxp.inferirCategoria(razonSocial, tipoCompra: tipoCompra);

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
/// - Soporta UTF-8 (con/sin BOM) y Latin-1 (ISO-8859-1) vía [SiiDteCsvParser.decodeBytes].
/// - Soporta separador `;` (estándar SII Chile) y `,`.
/// - Mapeo dinámico por encabezado (tolera variantes de columnas del portal SII).
/// - Deduplicación determinista por `(tipoDte, rutEmisorNorm, folioNorm)` aislada por `idEmpresa`.
class SiiRcvComprasParser {
  const SiiRcvComprasParser._();

  static String decodeBytes(Uint8List bytes) => SiiDteCsvParser.decodeBytes(bytes);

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
    final digits = cleaned.replaceAll('.', '').replaceAll('\$', '').replaceAll(' ', '');
    return int.tryParse(digits) ?? 0;
  }

  static bool _looksLikeHeader(List<String> cols) {
    if (cols.length < 5) return false;
    final joined = cols.map(_normHeader).join(' ');
    return (joined.contains('tipo doc') || joined.contains('tipo dte')) &&
        (joined.contains('rut proveedor') || joined.contains('rut emisor') || joined.contains('folio'));
  }

  /// Mapeo por índice estándar oficial SII `RCV_COMPRAS` cuando el archivo no trae encabezados
  /// o sobre encabezados detectados dinámicamente.
  static Map<String, int> _buildColumnMap(List<String>? headerCols) {
    if (headerCols == null) {
      // Layout estándar oficial SII RCV_COMPRAS (Registro de Compras)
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
        'valorOtroImpto': 25,
      };
    }

    final map = <String, int>{};
    for (int i = 0; i < headerCols.length; i++) {
      final h = _normHeader(headerCols[i]);
      if (h == 'nro' || h == 'n') {
        map.putIfAbsent('nro', () => i);
      } else if (h.contains('tipo doc') || h.contains('tipo dte')) {
        map.putIfAbsent('tipoDoc', () => i);
      } else if (h.contains('tipo compra')) {
        map.putIfAbsent('tipoCompra', () => i);
      } else if (h.contains('rut proveedor') || h.contains('rut emisor') || h == 'rut') {
        map.putIfAbsent('rutProveedor', () => i);
      } else if (h.contains('razon social') || h.contains('proveedor') || h.contains('nombre')) {
        if (!h.contains('rut')) map.putIfAbsent('razonSocial', () => i);
      } else if (h == 'folio' || h.startsWith('folio ')) {
        map.putIfAbsent('folio', () => i);
      } else if (h.contains('fecha docto') || h.contains('fecha documento') || h == 'fecha') {
        map.putIfAbsent('fechaDocto', () => i);
      } else if (h.contains('fecha recep')) {
        map.putIfAbsent('fechaRecepcion', () => i);
      } else if (h.contains('monto exento') || h == 'exento') {
        map.putIfAbsent('montoExento', () => i);
      } else if (h == 'monto neto' || h == 'neto') {
        map.putIfAbsent('montoNeto', () => i);
      } else if (h.contains('iva recuperable') || h == 'monto iva' || h == 'iva') {
        map.putIfAbsent('montoIvaRec', () => i);
      } else if (h.contains('iva no recuperable')) {
        map.putIfAbsent('montoIvaNoRec', () => i);
      } else if (h.contains('monto total') || h == 'total') {
        map.putIfAbsent('montoTotal', () => i);
      } else if (h.contains('valor otro') || h.contains('otros impuestos') || h.contains('impto sin derecho')) {
        map.putIfAbsent('valorOtroImpto', () => i);
      }
    }
    return map;
  }

  /// Parsea texto CSV `RCV_COMPRAS` del SII devolviendo filas válidas y advertencias detalladas.
  static ({List<SiiRcvCompraRow> rows, List<String> warnings}) parseCsv(String rawCsv) {
    final cleaned = rawCsv.replaceFirst('\uFEFF', '');
    final lines = const LineSplitter().convert(cleaned);

    final nonEmptyLines = lines.where((l) => l.trim().isNotEmpty).toList();
    if (nonEmptyLines.isEmpty) {
      return (rows: const <SiiRcvCompraRow>[], warnings: const ['El archivo CSV está vacío.']);
    }

    final delimiter = _detectDelimiter(nonEmptyLines.first);
    Map<String, int>? colMap;
    final rows = <SiiRcvCompraRow>[];
    final warnings = <String>[];

    for (int i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;

      final cols = _splitLine(line, delimiter);
      if (colMap == null && _looksLikeHeader(cols)) {
        colMap = _buildColumnMap(cols);
        continue;
      }
      colMap ??= _buildColumnMap(null);

      String read(String key) {
        final idx = colMap![key];
        if (idx == null || idx < 0 || idx >= cols.length) return '';
        return cols[idx].trim();
      }

      final rawTipo = read('tipoDoc');
      final tipoDte = int.tryParse(rawTipo.replaceAll(RegExp(r'[^0-9]'), ''));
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
      final otrosImp = _parseMonto(read('valorOtroImpto'));
      final rawTotal = _parseMonto(read('montoTotal'));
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
          montoExento: exento,
          montoNeto: neto,
          montoIvaRecuperable: ivaRec,
          montoIvaNoRecuperable: ivaNoRec,
          otrosImpuestos: otrosImp,
          montoTotal: total,
        ),
      );
    }

    return (rows: rows, warnings: warnings);
  }

  /// Ejecuta parseo + detección de duplicados por `(tipoDte, rutEmisor, folio)` aislada por [idEmpresa].
  static DiagnosticoRcvComprasLote diagnosticarCsv({
    required String rawCsv,
    required String idEmpresa,
    required Iterable<CuentaPorPagarModel> existentes,
  }) {
    final parsed = parseCsv(rawCsv);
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

