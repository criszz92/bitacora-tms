import 'dart:convert';
import 'package:spreadsheet_decoder/spreadsheet_decoder.dart';
import 'package:csv/csv.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../models/ziyu_models.dart';
import 'antifraud_guard_service.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';

/// Resultado enriquecido del parseo de archivos Ziyu / Proformas (`CNT-027`).
class ZiyuParseReport {
  final List<ZiyuRecord> records;
  final int skippedRejectedRows;
  final int skippedEmptyOrInvalidRows;
  final String? detectedValueHeader;

  const ZiyuParseReport({
    required this.records,
    this.skippedRejectedRows = 0,
    this.skippedEmptyOrInvalidRows = 0,
    this.detectedValueHeader,
  });
}

/// Servicio central de conciliación Ziyu (`CNT-027`, `CNT-028`, `PRF-018`, `PRF-023`).
///
/// Nota compuerta pre-venta (`SEC-022`/`PRF-028`): el parseo PDF opcional utiliza
/// `syncfusion_flutter_pdf`; antes de comercialización SaaS a terceros debe verificarse
/// elegibilidad de Syncfusion Community License o reemplazar el extractor PDF.
class ZiyuService {
  // ─── Expresiones regulares pre-compiladas (`PRF-023`) ───────────────────────
  static final RegExp _isoContainerInTextRegex =
      RegExp(r'\b([A-Z]{4})[\s-]?([0-9]{6})[\s-]?([0-9])\b');
  static final RegExp _osInPdfRegex = RegExp(r'\b(O[ST][0-9]{5,8})\b', caseSensitive: false);
  static final RegExp _pdfValueRegex =
      RegExp(r'(?<!\d)(-?\s*\$?\s*\d{1,3}(?:\.\d{3})+(?:,\d{1,2})?|-?\s*\$?\s*\d{4,}(?:,\d{1,2})?)(?!\d)');
  static final RegExp _pdfGuideRegex = RegExp(r'\b([0-9]{6,10})\b');
  static final RegExp _spacesRegex = RegExp(r'\s+');
  static final RegExp _dateSplitRegex = RegExp(r'[/\-.]');
  static final Map<String, RegExp> _shortKeywordRegexCache = <String, RegExp>{};

  static String normalizeKey(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    return ZiyuRecord.normalize(raw);
  }

  static String normalizeHeaderText(String raw) {
    var s = raw.trim().toLowerCase();
    const accents = {
      'á': 'a',
      'é': 'e',
      'í': 'i',
      'ó': 'o',
      'ú': 'u',
      'ü': 'u',
      'ñ': 'n',
      '°': ' ',
      'º': ' ',
    };
    accents.forEach((k, v) => s = s.replaceAll(k, v));
    return s.replaceAll(_spacesRegex, ' ').trim();
  }

  /// Normaliza una llave de guía/OS eliminando prefijos frecuentes (`GUIA`, `OS`, `G` seguido de dígitos),
  /// preservando intactos los contenedores ISO 6346 de 11 caracteres (jamás mutila `'G'` en `GESU...` — `CNT-027`).
  static String normalizeGuideOrOsKey(String? raw) =>
      ZiyuRecord.normalizeGuideOrOsKey(raw);

  /// Comparación estricta anti falsos positivos (`CNT-027`, `B07A`).
  static bool isStrictSmartMatch(String a, String b) =>
      ZiyuRecord.isStrictSmartMatch(a, b);

  /// Indica si un estado reportado por Ziyu corresponde a una fila rechazada/anulada que no debe liquidarse (`CNT-027`).
  static bool isRejectedZiyuStatus(String? rawStatus) {
    if (rawStatus == null || rawStatus.trim().isEmpty) return false;
    final norm = normalizeHeaderText(rawStatus);
    const rejectedTokens = [
      'rechaz',
      'no aprobad',
      'anulad',
      'cancelad',
      'denegad',
      'invalid',
      'descartad',
      'objetad',
    ];
    return rejectedTokens.any((tok) => norm.contains(tok));
  }

  /// Parsea un monto monetario Ziyu en formato chileno preservando signos negativos (`-$150.000`, `($150.000)`) (`CNT-027`).
  static double? parseZiyuMoney(dynamic raw) {
    if (raw == null) return null;
    if (raw is num) {
      final d = raw.toDouble();
      return d.isFinite ? d : null;
    }
    var text = raw.toString().trim();
    if (text.isEmpty || text == '-' || text.toLowerCase() == 'n/a') return null;

    bool negativeByParens = false;
    if (text.startsWith('(') && text.endsWith(')')) {
      negativeByParens = true;
      text = text.substring(1, text.length - 1).trim();
    }

    // Normalizar orden de signo y símbolo de moneda (`$-150.000` -> `-$150.000`)
    text = text.replaceAll('\$-', '-\$').replaceAll('CLP-', '-CLP');
    final parsed = NumberUtils.parseClDecimal(text, allowNegative: true);
    if (parsed == null || !parsed.isFinite) return null;
    if (negativeByParens && parsed > 0) return -parsed;
    return parsed == 0.0 ? 0.0 : parsed;
  }

  /// Parsea fechas en múltiples formatos chilenos/ISO y seriales numéricos de Excel sin crashear.
  static DateTime? parseZiyuDate(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateTime) return raw;
    if (raw is num) {
      // Número serial Excel (días desde 1899-12-30)
      final serial = raw.toInt();
      if (serial >= 20000 && serial <= 80000) {
        return DateTime(1899, 12, 30).add(Duration(days: serial));
      }
      return null;
    }

    final text = raw.toString().trim();
    if (text.isEmpty) return null;

    final iso = DateTime.tryParse(text);
    if (iso != null) return iso;

    final datePart = text.split(_spacesRegex).first;
    final parts = datePart.split(_dateSplitRegex);
    if (parts.length == 3) {
      final p0 = int.tryParse(parts[0]);
      final p1 = int.tryParse(parts[1]);
      final p2 = int.tryParse(parts[2]);
      if (p0 != null && p1 != null && p2 != null) {
        int year;
        int month;
        int day;
        if (parts[0].length == 4) {
          year = p0;
          month = p1;
          day = p2;
        } else {
          day = p0;
          month = p1;
          year = p2 < 100 ? (2000 + p2) : p2;
        }
        if (year >= 2000 && year <= 2100 && month >= 1 && month <= 12 && day >= 1 && day <= 31) {
          return DateTime(year, month, day);
        }
      }
    }
    return null;
  }

  /// Parsea un archivo (Excel `.xlsx`, CSV o PDF) y retorna la lista de registros Ziyu aprobados.
  static List<ZiyuRecord> parseFile(List<int> bytes, String fileName) {
    return parseFileWithReport(bytes, fileName).records;
  }

  /// Parsea un archivo (Excel `.xlsx`, CSV o PDF) y retorna registros + conteo de filas rechazadas/omitidas.
  static ZiyuParseReport parseFileWithReport(List<int> bytes, String fileName) {
    final name = fileName.trim().toLowerCase();
    if (name.endsWith('.xls')) {
      throw Exception(
        'Formato binario .xls no soportado. Guarda o exporta el archivo desde Excel como .xlsx o .csv.',
      );
    }
    if (name.endsWith('.csv')) {
      return _parseCsv(bytes);
    } else if (name.endsWith('.pdf')) {
      return _parsePdf(bytes);
    } else if (name.endsWith('.xlsx') || name.endsWith('.ods')) {
      return _parseExcel(bytes);
    } else {
      throw Exception('Formato no soportado ($fileName). Usa archivos .xlsx, .csv o .pdf.');
    }
  }

  // ─── Parseo de Excel ────────────────────────────────────────────────────────

  static ZiyuParseReport _parseExcel(List<int> bytes) {
    final decoder = SpreadsheetDecoder.decodeBytes(bytes);

    for (final sheetName in decoder.tables.keys) {
      final table = decoder.tables[sheetName];
      if (table == null || table.rows.isEmpty) continue;

      final headerIdx = _findHeaderRowIndex(table.rows);
      if (headerIdx < 0) continue;

      return _processRows(table.rows, headerIdx);
    }

    throw Exception(
      'No se detectaron columnas compatibles en el Excel. Asegura encabezados como "Contenedor", "Guía", "OS" o "Valor Neto".',
    );
  }

  // ─── Parseo de CSV ──────────────────────────────────────────────────────────

  static ZiyuParseReport _parseCsv(List<int> bytes) {
    var csvString = utf8.decode(bytes, allowMalformed: true);
    if (csvString.startsWith('\uFEFF')) {
      csvString = csvString.substring(1);
    }
    csvString = csvString.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

    final delimiter = _detectCsvDelimiter(csvString);
    final rows = CsvToListConverter(
      fieldDelimiter: delimiter,
      eol: '\n',
      shouldParseNumbers: false,
    ).convert(csvString);

    final headerIdx = _findHeaderRowIndex(rows);
    if (headerIdx < 0) {
      throw Exception(
        'No se detectaron columnas compatibles en el CSV. Asegura encabezados como "Contenedor", "Guía", "OS" o "Valor Neto".',
      );
    }
    return _processRows(rows, headerIdx);
  }

  static String _detectCsvDelimiter(String content) {
    final sampleLines = const LineSplitter()
        .convert(content)
        .where((l) => l.trim().isNotEmpty)
        .take(10)
        .toList();
    if (sampleLines.isEmpty) return ';';

    int countFor(String sep) => sampleLines.fold<int>(
          0,
          (acc, line) => acc + sep.allMatches(line).length,
        );

    final semi = countFor(';');
    final comma = countFor(',');
    final tab = countFor('\t');

    if (semi >= comma && semi >= tab && semi > 0) return ';';
    if (comma >= semi && comma >= tab && comma > 0) return ',';
    if (tab > 0) return '\t';
    return ';';
  }

  static ZiyuParseReport _processRows(List<List<dynamic>> rows, int headerIdx) {
    final headerRow = rows[headerIdx];
    final detected = _detectColumns(headerRow);
    final colMap = detected.colMap;

    final records = <ZiyuRecord>[];
    int skippedRejected = 0;
    int skippedEmptyOrInvalid = 0;

    for (int i = headerIdx + 1; i < rows.length; i++) {
      final row = rows[i];
      if (_isEmptyRow(row)) {
        skippedEmptyOrInvalid++;
        continue;
      }

      final parsed = _parseRow(row, colMap, i + 1);
      if (parsed.rejectedByStatus) {
        skippedRejected++;
        continue;
      }
      if (parsed.record == null) {
        skippedEmptyOrInvalid++;
        continue;
      }
      records.add(parsed.record!);
    }

    if (records.isEmpty && skippedRejected == 0) {
      throw Exception(
        'No se detectaron registros conciliables en el archivo. Verifica las columnas de Contenedor, Guía u OS.',
      );
    }

    return ZiyuParseReport(
      records: records,
      skippedRejectedRows: skippedRejected,
      skippedEmptyOrInvalidRows: skippedEmptyOrInvalid,
      detectedValueHeader: detected.valueHeader,
    );
  }

  // ─── Parseo de PDF (con PdfDocument protegido en try/finally — PRF-018) ────

  static ZiyuParseReport _parsePdf(List<int> bytes) {
    PdfDocument? document;
    try {
      document = PdfDocument(inputBytes: bytes);
      final String text = PdfTextExtractor(document).extractText();

      final records = <ZiyuRecord>[];
      final lines = text.split('\n');

      String? osNumber;
      for (final line in lines.take(25)) {
        final match = _osInPdfRegex.firstMatch(line);
        if (match != null) {
          osNumber = match.group(1)?.toUpperCase();
          break;
        }
      }

      final containerMap = <String, double?>{};
      final orderedContainers = <String>[];
      bool inTarifaSection = false;

      for (int i = 0; i < lines.length; i++) {
        final line = lines[i];
        final upperLine = line.toUpperCase();

        if (upperLine.contains('DETALLE DE TARIFA') ||
            upperLine.contains('VALORES') ||
            upperLine.contains('TARIFA')) {
          inTarifaSection = true;
        }

        // CNT-027: Detecta contenedores con o sin guión/espacio (ej: MSMU383669-1 -> MSMU3836691)
        final cMatch = _isoContainerInTextRegex.firstMatch(line);
        if (cMatch != null) {
          final container = '${cMatch.group(1)}${cMatch.group(2)}${cMatch.group(3)}';
          if (!orderedContainers.contains(container)) {
            orderedContainers.add(container);
          }

          if (inTarifaSection || _pdfValueRegex.hasMatch(line)) {
            final val = _extractLastPdfValue(line);
            if (val != null) {
              containerMap[container] = val;
            }
          }
        }
      }

      if (containerMap.isEmpty || containerMap.values.every((v) => v == null)) {
        _fallbackExtractPdfValues(lines, orderedContainers, containerMap);
      }

      for (int i = 0; i < orderedContainers.length; i++) {
        final container = orderedContainers[i];
        records.add(ZiyuRecord(
          rowIndex: i + 1,
          osNumber: osNumber,
          containerNumber: container,
          value: containerMap[container],
          rawData:
              'PDF | OS: ${osNumber ?? 'S/N'} | Contenedor: $container | Valor detectado: ${containerMap[container] ?? 'N/A'}',
        ));
      }

      if (records.isEmpty) {
        final guides = _pdfGuideRegex.allMatches(text).map((m) => m.group(1)!).toSet();
        int idx = 1;
        for (final guide in guides) {
          records.add(ZiyuRecord(
            rowIndex: idx++,
            osNumber: osNumber,
            guideNumber: guide,
            rawData: 'PDF | OS: ${osNumber ?? 'S/N'} | Guía: $guide',
          ));
        }
      }

      if (records.isEmpty) {
        throw Exception('No se detectaron identificadores (contenedores o guías) legibles en el PDF.');
      }

      return ZiyuParseReport(records: records);
    } catch (e) {
      throw Exception('Error al leer el PDF: $e');
    } finally {
      document?.dispose();
    }
  }

  static double? _extractLastPdfValue(String line) {
    final matches = _pdfValueRegex.allMatches(line).toList();
    if (matches.isEmpty) return null;
    final lastMatchStr = matches.last.group(1);
    return parseZiyuMoney(lastMatchStr);
  }

  static void _fallbackExtractPdfValues(
    List<String> lines,
    List<String> containers,
    Map<String, double?> containerMap,
  ) {
    bool inTarifaSection = false;
    int valueIndex = 0;

    for (final line in lines) {
      final upperLine = line.toUpperCase();
      if (upperLine.contains('DETALLE DE TARIFA') || upperLine.contains('VALORES')) {
        inTarifaSection = true;
        continue;
      }

      if (inTarifaSection) {
        final val = _extractLastPdfValue(line);
        if (val != null && val != 0) {
          if (valueIndex < containers.length) {
            final container = containers[valueIndex];
            if (containerMap[container] == null) {
              containerMap[container] = val;
              valueIndex++;
            }
          }
        }
      }
    }
  }

  // ─── Detección de Encabezados y Columnas (`CNT-027`) ────────────────────────

  static int _findHeaderRowIndex(List<List<dynamic>> rows) {
    const keywords = [
      'contenedor', 'container', 'cntr', 'equipo',
      'os', 'nro os', 'orden',
      'guia', 'bl', 'documento',
      'origen', 'retiro',
      'destino', 'entrega',
      'cliente', 'mandante', 'empresa', 'razon', 'rut',
      'valor', 'monto', 'precio', 'tarifa', 'neto', 'total', 'flete',
      'fecha', 'date', 'servicio', 'creacion',
      'patente', 'camion', 'placa', 'vehiculo', 'tracto',
      'estado', 'status', 'aprobacion',
    ];

    int bestIdx = -1;
    int maxScore = 0;
    final limit = rows.length < 100 ? rows.length : 100;

    for (int r = 0; r < limit; r++) {
      final row = rows[r];
      int score = 0;
      for (final cell in row) {
        if (cell == null) continue;
        final text = normalizeHeaderText(cell.toString());
        if (text.isEmpty || text.length > 45) continue;
        if (_matches(text, keywords)) {
          score++;
        }
      }
      if (score > maxScore) {
        maxScore = score;
        bestIdx = r;
      }
    }

    return maxScore >= 2 ? bestIdx : -1;
  }

  static ({Map<String, int> colMap, String? valueHeader}) _detectColumns(List<dynamic> headerRow) {
    final colMap = <String, int>{};
    int bestValuePriority = 0;
    String? bestValueHeader;

    for (int i = 0; i < headerRow.length; i++) {
      final cell = headerRow[i];
      if (cell == null) continue;
      final rawText = cell.toString().trim();
      final text = normalizeHeaderText(rawText);
      if (text.isEmpty) continue;

      if (!colMap.containsKey('container') &&
          _matches(text, ['contenedor', 'container', 'cntr', 'equipo'])) {
        colMap['container'] = i;
      } else if (!colMap.containsKey('os') &&
          _matches(text, ['nro os', 'n os', 'orden servicio', 'orden de servicio', 'orden', 'os'])) {
        colMap['os'] = i;
      } else if (!colMap.containsKey('guide') &&
          _matches(text, ['n guia', 'nro guia', 'guia', 'bl', 'documento'])) {
        colMap['guide'] = i;
      } else if (!colMap.containsKey('origin') &&
          _matches(text, ['origen', 'puerto origen', 'from', 'retiro'])) {
        colMap['origin'] = i;
      } else if (!colMap.containsKey('destination') &&
          _matches(text, ['destino', 'puerto destino', 'to', 'entrega'])) {
        colMap['destination'] = i;
      } else if (!colMap.containsKey('client') &&
          _matches(text, ['cliente', 'mandante', 'empresa', 'razon', 'rut'])) {
        colMap['client'] = i;
      } else if (!colMap.containsKey('status') &&
          _matches(text, ['estado', 'status', 'aprobacion', 'validacion', 'situacion'])) {
        colMap['status'] = i;
      } else if (!colMap.containsKey('date') &&
          _matches(text, ['fecha', 'date', 'dia', 'creacion'])) {
        colMap['date'] = i;
      } else if (!colMap.containsKey('plate') &&
          _matches(text, ['patente', 'camion', 'placa', 'vehiculo', 'vehicle', 'tracto'])) {
        colMap['plate'] = i;
      } else {
        // CNT-027: Priorizar estrictamente columna Neto sobre Total (jamás sobrescribir Neto con Total c/IVA)
        final isTaxOnly = _matches(text, ['iva', 'impuesto']) &&
            !text.contains('total') &&
            !text.contains('neto');
        if (isTaxOnly) continue;

        final isBrutoOrConIva = text.contains('bruto') || text.contains('con iva') || text.contains('c/iva');
        int priority = 0;
        if (text.contains('neto') || text.contains('neta')) {
          priority = 3;
        } else if (!isBrutoOrConIva &&
            !text.contains('total') &&
            _matches(text, ['tarifa', 'flete', 'valor', 'monto', 'precio', 'amount'])) {
          priority = 2;
        } else if (_matches(text, ['total', 'subtotal', 'valor', 'monto', 'precio', 'tarifa'])) {
          priority = 1;
        }

        if (priority > bestValuePriority) {
          bestValuePriority = priority;
          colMap['value'] = i;
          bestValueHeader = rawText;
        }
      }
    }

    return (colMap: colMap, valueHeader: bestValueHeader);
  }

  static bool _matches(String text, List<String> keywords) {
    for (final k in keywords) {
      if (k.length <= 3) {
        final regex = _shortKeywordRegexCache.putIfAbsent(k, () => RegExp(r'\b' + k + r'\b'));
        if (regex.hasMatch(text)) return true;
      } else if (text.contains(k)) {
        return true;
      }
    }
    return false;
  }

  static ({ZiyuRecord? record, bool rejectedByStatus}) _parseRow(
    List<dynamic> row,
    Map<String, int> colMap,
    int rowIndex,
  ) {
    dynamic getRaw(String key) {
      final idx = colMap[key];
      if (idx == null || idx >= row.length) return null;
      return row[idx];
    }

    String? getCell(String key) {
      final raw = getRaw(key);
      if (raw == null) return null;
      final s = raw.toString().trim();
      return s.isEmpty ? null : s;
    }

    // CNT-027: Filtrar filas con Estado 'Rechazada' / 'No aprobada' / 'Anulada'
    final statusStr = getCell('status');
    if (isRejectedZiyuStatus(statusStr)) {
      return (record: null, rejectedByStatus: true);
    }

    final rawData = row.map((c) => c?.toString() ?? '').join(' | ');

    final container = getCell('container');
    final os = getCell('os');
    final guide = getCell('guide');
    if (container == null && os == null && guide == null) {
      return (record: null, rejectedByStatus: false);
    }

    // Evitar tomar una fila de "TOTAL GENERAL" del Excel como un registro más
    final joinedId = normalizeHeaderText('${container ?? ''} ${os ?? ''} ${guide ?? ''}');
    if (joinedId == 'total' || joinedId == 'subtotal' || joinedId == 'total general') {
      return (record: null, rejectedByStatus: false);
    }

    final double? value = parseZiyuMoney(getRaw('value'));
    final DateTime? date = parseZiyuDate(getRaw('date'));

    return (
      record: ZiyuRecord(
        rowIndex: rowIndex,
        osNumber: os,
        containerNumber: container,
        guideNumber: guide,
        origin: getCell('origin'),
        destination: getCell('destination'),
        client: getCell('client'),
        value: value,
        date: date,
        vehiclePlate: getCell('plate'),
        rawData: rawData,
      ),
      rejectedByStatus: false,
    );
  }

  static bool _isEmptyRow(List<dynamic> row) =>
      row.every((c) => c == null || c.toString().trim().isEmpty);

  // ─── Motor de Conciliación Indexado O(N + M) (`CNT-027`, `CNT-028`, `PRF-023`) ──

  static List<ReconciliationResult> reconcile({
    required List<ZiyuRecord> ziyuRecords,
    required List<TripModel> bitacoraTrips,
    List<VehicleModel> vehicles = const [],
    bool? enforceRegisteredMotorized,
  }) {
    final results = <ReconciliationResult>[];
    final checkFleetRegistry = enforceRegisteredMotorized ?? vehicles.isNotEmpty;

    final activeMotorizedPlates = vehicles
        .where((v) => v.isUnidadMotorizadaActiva)
        .map((v) => AntiFraudGuardService.normalizePlate(v.patente))
        .where((p) => p.isNotEmpty)
        .toSet();

    // Candado 3 (Bloque 3B): Rechazar explícitamente registros Ziyu con patente fuera de
    // las unidades motorizadas activas del tenant antes del cruce.
    final List<ZiyuRecord> eligibleZiyuRecords;
    if (checkFleetRegistry) {
      final filtered = AntiFraudGuardService.filterZiyuRecordsForRegisteredMotorized(
        records: ziyuRecords,
        vehicles: vehicles,
      );
      eligibleZiyuRecords = filtered.allowedRecords;
      for (final blocked in filtered.rejectedRecords) {
        final rawPlate = AntiFraudGuardService.normalizePlate(blocked.vehiclePlate);
        String key = blocked.containerNumber ?? '';
        if (key.isEmpty) key = blocked.guideNumber ?? '';
        if (key.isEmpty) key = blocked.osNumber ?? '';
        if (key.isEmpty) key = 'Fila ${blocked.rowIndex}';
        results.add(
          ReconciliationResult(
            status: ReconciliationStatus.unregisteredVehicle,
            ziyuRecord: blocked,
            matchKey: key,
            blockReason:
                'Patente $rawPlate no registrada como unidad motorizada activa en la flota del tenant.',
          ),
        );
      }
    } else {
      eligibleZiyuRecords = ziyuRecords;
    }

    // Solo viajes operativos OS en estado 'Finalizado' y aún no liquidados (excluye Cancelado/Borrador/Programado/Bloqueados)
    final allOsBitacoraTrips = bitacoraTrips
        .where((t) =>
            t.isRealizadoOperativo &&
            t.billingType == 'OS' &&
            t.status == 'Finalizado' &&
            !t.isBloqueadoPorLiquidacion &&
            (t.liquidacionId == null || t.liquidacionId!.trim().isEmpty) &&
            t.totalFacturableNeto > 0)
        .toList();

    // Resolver patente real de cada viaje vía TmsBackbone.findVehicle (`CNT-027`, con fallback a vehicleDocId)
    // y filtrar viajes con patente no registrada / rampla / inactiva (Candado 3, sin relajar).
    final orphanLegacyVehRegex = RegExp(r'^VEH\d+$');
    final osBitacoraTrips = <TripModel>[];
    final resolvedPlateByTripId = <String, String>{};
    for (final trip in allOsBitacoraTrips) {
      final vehicle = vehicles.isNotEmpty
          ? (TmsBackbone.findVehicle(trip.vehicleId, vehicles) ??
              TmsBackbone.findVehicle(trip.vehicleDocId, vehicles))
          : null;
      final rawVehicleRef = (trip.vehicleId ?? '').trim().isNotEmpty
          ? trip.vehicleId!.trim()
          : (trip.vehicleDocId ?? '').trim();
      final resolvedPlate = TmsBackbone.normalizePlate(
        vehicle?.patente ?? rawVehicleRef,
      );
      if (checkFleetRegistry) {
        final isRegisteredActive = (vehicle != null && vehicle.isUnidadMotorizadaActiva) ||
            (resolvedPlate.isNotEmpty && activeMotorizedPlates.contains(resolvedPlate));
        if (!isRegisteredActive) {
          String orphanKey = (trip.osNumber ?? '').trim();
          if (orphanKey.isEmpty) orphanKey = (trip.containerNumber ?? '').trim();
          if (orphanKey.isEmpty) orphanKey = (trip.guideNumber ?? '').trim();
          if (orphanKey.isEmpty) orphanKey = trip.id;
          final isOrphanLegacyId = orphanLegacyVehRegex.hasMatch(resolvedPlate);
          final blockReason = isOrphanLegacyId
              ? 'Viaje ${trip.id} bloqueado: ID legacy huérfano '
                  '"${rawVehicleRef.isEmpty ? resolvedPlate : rawVehicleRef}" sin unidad asociada en flota activa '
                  '(requiere backfill a patente canónica).'
              : 'Viaje ${trip.id} bloqueado: patente "${resolvedPlate.isEmpty ? 'SIN PATENTE' : resolvedPlate}" '
                  'no corresponde a una unidad motorizada activa registrada.';
          results.add(
            ReconciliationResult(
              status: ReconciliationStatus.unregisteredVehicle,
              tripModel: trip,
              matchKey: orphanKey,
              blockReason: blockReason,
            ),
          );
          continue;
        }
      }
      osBitacoraTrips.add(trip);
      resolvedPlateByTripId[trip.id] = resolvedPlate;
    }

    // Indexación O(M) por OS dedicada (Prioridad #1 `ARQ-010`/`B07A`), contenedor exacto y guía/booking (`PRF-023`)
    final byOs = <String, List<TripModel>>{};
    final byContainer = <String, List<TripModel>>{};
    final byGuide = <String, List<TripModel>>{};

    for (final trip in osBitacoraTrips) {
      final osExact = normalizeKey(trip.osNumber);
      final osNorm = normalizeGuideOrOsKey(trip.osNumber);
      if (osExact.isNotEmpty) {
        byOs.putIfAbsent(osExact, () => <TripModel>[]).add(trip);
      }
      if (osNorm.isNotEmpty && osNorm != osExact) {
        byOs.putIfAbsent(osNorm, () => <TripModel>[]).add(trip);
      }
      final cKey = normalizeKey(trip.containerNumber);
      if (cKey.isNotEmpty) {
        byContainer.putIfAbsent(cKey, () => <TripModel>[]).add(trip);
      }
      final gExact = normalizeKey(trip.guideNumber);
      final gNorm = normalizeGuideOrOsKey(trip.guideNumber);
      if (gExact.isNotEmpty) {
        byGuide.putIfAbsent(gExact, () => <TripModel>[]).add(trip);
      }
      if (gNorm.isNotEmpty && gNorm != gExact) {
        byGuide.putIfAbsent(gNorm, () => <TripModel>[]).add(trip);
      }
      final bNorm = normalizeGuideOrOsKey(trip.bookingNumber);
      if (bNorm.isNotEmpty) {
        byGuide.putIfAbsent(bNorm, () => <TripModel>[]).add(trip);
      }
    }

    final matchedTripIds = <String>{};

    TripModel? pickBestCandidate(
      List<TripModel>? bucket,
      ZiyuRecord ziyu,
      String ziyuKey,
      String Function(TripModel) tripKeySelector,
    ) {
      if (bucket == null || bucket.isEmpty) return null;
      final available = bucket
          .where((t) =>
              !matchedTripIds.contains(t.id) &&
              isStrictSmartMatch(ziyuKey, tripKeySelector(t)))
          .toList();
      if (available.isEmpty) return null;
      if (available.length == 1) return available.first;

      final ziyuPlate = TmsBackbone.normalizePlate(ziyu.vehiclePlate);
      final ziyuOrigin = normalizeHeaderText(ziyu.origin ?? '');
      final ziyuDest = normalizeHeaderText(ziyu.destination ?? '');

      int scoreTrip(TripModel t) {
        int score = 0;
        if (ziyu.date != null) {
          final daysDiff = DateTime(t.startDate.year, t.startDate.month, t.startDate.day)
              .difference(DateTime(ziyu.date!.year, ziyu.date!.month, ziyu.date!.day))
              .inDays
              .abs();
          if (daysDiff == 0) {
            score += 100;
          } else if (daysDiff <= 1) {
            score += 55;
          } else if (daysDiff <= 3) {
            score += 20;
          }
        }
        final tripPlate = resolvedPlateByTripId[t.id] ?? '';
        if (ziyuPlate.isNotEmpty && tripPlate.isNotEmpty && ziyuPlate == tripPlate) {
          score += 40;
        }
        if (ziyuOrigin.isNotEmpty && normalizeHeaderText(t.origin).contains(ziyuOrigin)) {
          score += 15;
        }
        if (ziyuDest.isNotEmpty &&
            normalizeHeaderText(t.puntoDescarga ?? t.destination).contains(ziyuDest)) {
          score += 15;
        }
        if (ziyu.value != null && (t.totalFacturableNeto - ziyu.value!).abs() < 1.0) {
          score += 30;
        }
        return score;
      }

      available.sort((a, b) {
        final sDiff = scoreTrip(b).compareTo(scoreTrip(a));
        if (sDiff != 0) return sDiff;
        if (ziyu.value != null) {
          final vDiffA = (a.totalFacturableNeto - ziyu.value!).abs();
          final vDiffB = (b.totalFacturableNeto - ziyu.value!).abs();
          return vDiffA.compareTo(vDiffB);
        }
        return a.startDate.compareTo(b.startDate);
      });

      return available.first;
    }

    for (final ziyu in eligibleZiyuRecords) {
      TripModel? match;
      String matchKey = '';

      final zCont = ziyu.containerNumber ?? '';
      final zContKey = normalizeKey(zCont);
      final zGuide = ziyu.guideNumber ?? '';
      final zGuideExact = normalizeKey(zGuide);
      final zGuideNorm = normalizeGuideOrOsKey(zGuide);
      final zOs = ziyu.osNumber ?? '';
      final zOsExact = normalizeKey(zOs);
      final zOsNorm = normalizeGuideOrOsKey(zOs);

      // 1. PRIORIDAD #1 DETERMINÍSTICA: Match directo por OS dedicada (`TripModel.osNumber` ↔ `ZiyuRecord.osNumber`)
      if (zOsExact.isNotEmpty || zOsNorm.isNotEmpty) {
        final osBucket = <TripModel>[];
        final seenInBucket = <String>{};
        for (final candidate in [
          ...?byOs[zOsExact],
          if (zOsNorm != zOsExact) ...?byOs[zOsNorm],
        ]) {
          if (seenInBucket.add(candidate.id)) {
            osBucket.add(candidate);
          }
        }
        match = pickBestCandidate(
          osBucket,
          ziyu,
          zOs,
          (t) => t.osNumber ?? '',
        );
        if (match != null) matchKey = 'OS: $zOs';
      }

      // 2. MATCH exacto por Contenedor
      if (match == null && zContKey.isNotEmpty) {
        match = pickBestCandidate(
          byContainer[zContKey],
          ziyu,
          zCont,
          (t) => t.containerNumber ?? '',
        );
        if (match != null) matchKey = 'Contenedor: $zCont';
      }

      // 3. MATCH por Guía
      if (match == null && zGuideNorm.isNotEmpty) {
        final bucket = byGuide[zGuideExact] ?? byGuide[zGuideNorm];
        match = pickBestCandidate(bucket, ziyu, zGuide, (t) => t.guideNumber ?? t.bookingNumber ?? '');
        if (match != null) matchKey = 'Guía: $zGuide';
      }

      // 4. SMART MATCH: Contenedor Ziyu -> Guía App
      if (match == null && zContKey.isNotEmpty) {
        final bucket = byGuide[zContKey] ?? byGuide[normalizeGuideOrOsKey(zCont)];
        match = pickBestCandidate(bucket, ziyu, zCont, (t) => t.guideNumber ?? '');
        if (match != null) matchKey = 'Smart (Contenedor → Guía): $zCont';
      }

      // 5. SMART MATCH: Guía Ziyu -> Contenedor App
      if (match == null && zGuideExact.isNotEmpty) {
        match = pickBestCandidate(
          byContainer[zGuideExact],
          ziyu,
          zGuide,
          (t) => t.containerNumber ?? '',
        );
        if (match != null) matchKey = 'Smart (Guía → Contenedor): $zGuide';
      }

      // 6. SMART MATCH: OS Ziyu -> Guía / Contenedor App
      if (match == null && zOsNorm.isNotEmpty) {
        final gBucket = byGuide[zOsExact] ?? byGuide[zOsNorm];
        match = pickBestCandidate(gBucket, ziyu, zOs, (t) => t.guideNumber ?? t.bookingNumber ?? '');
        if (match != null) {
          matchKey = 'Smart (OS → Guía): $zOs';
        } else if (zOsExact.isNotEmpty) {
          match = pickBestCandidate(
            byContainer[zOsExact],
            ziyu,
            zOs,
            (t) => t.containerNumber ?? '',
          );
          if (match != null) matchKey = 'Smart (OS → Contenedor): $zOs';
        }
      }

      if (match != null) {
        matchedTripIds.add(match.id);
        final bitacoraNeto = match.totalFacturableNeto; // Incluye extraCostos + sobreEstadia (CNT-027)
        final ziyuVal = ziyu.value;
        // CNT-028: Convención diferencia = ziyu - bitacora (negativo = Ziyu paga menos = pérdida roja)
        final diferencia = ziyuVal != null ? (ziyuVal - bitacoraNeto) : null;

        final ziyuPlateNorm = TmsBackbone.normalizePlate(ziyu.vehiclePlate);
        final tripPlateNorm = resolvedPlateByTripId[match.id] ?? '';
        final plateMismatch =
            ziyuPlateNorm.isNotEmpty && tripPlateNorm.isNotEmpty && ziyuPlateNorm != tripPlateNorm;

        results.add(ReconciliationResult(
          status: plateMismatch ? ReconciliationStatus.warningPlate : ReconciliationStatus.matched,
          ziyuRecord: ziyu,
          tripModel: match,
          matchKey: matchKey,
          diferencia: diferencia,
        ));
      } else {
        String orphanKey = ziyu.containerNumber ?? '';
        if (orphanKey.isEmpty) orphanKey = ziyu.guideNumber ?? '';
        if (orphanKey.isEmpty) orphanKey = ziyu.osNumber ?? '';
        if (orphanKey.isEmpty) orphanKey = 'Fila ${ziyu.rowIndex}';

        results.add(ReconciliationResult(
          status: ReconciliationStatus.onlyInZiyu,
          ziyuRecord: ziyu,
          matchKey: orphanKey,
        ));
      }
    }

    for (final trip in osBitacoraTrips) {
      if (!matchedTripIds.contains(trip.id)) {
        String orphanKey = (trip.osNumber ?? '').trim();
        if (orphanKey.isEmpty) orphanKey = (trip.containerNumber ?? '').trim();
        if (orphanKey.isEmpty) orphanKey = (trip.guideNumber ?? '').trim();
        if (orphanKey.isEmpty) orphanKey = 'Sin ID';

        results.add(ReconciliationResult(
          status: ReconciliationStatus.onlyInBitacora,
          tripModel: trip,
          matchKey: orphanKey,
        ));
      }
    }

    results.sort((a, b) => a.status.index.compareTo(b.status.index));
    return results;
  }

  /// Resumen completo incluyendo `warningPlate` y `withDiscrepancy` (`CNT-027`).
  static Map<String, int> summarize(List<ReconciliationResult> results) {
    return {
      'total': results.length,
      'matched': results.where((r) => r.status == ReconciliationStatus.matched).length,
      'warningPlate': results.where((r) => r.status == ReconciliationStatus.warningPlate).length,
      'withDiscrepancy': results
          .where((r) =>
              (r.status == ReconciliationStatus.matched ||
                  r.status == ReconciliationStatus.warningPlate) &&
              r.diferencia != null &&
              r.diferencia!.round() != 0)
          .length,
      'onlyZiyu': results.where((r) => r.status == ReconciliationStatus.onlyInZiyu).length,
      'onlyBitacora': results.where((r) => r.status == ReconciliationStatus.onlyInBitacora).length,
      'unregisteredVehicle':
          results.where((r) => r.status == ReconciliationStatus.unregisteredVehicle).length,
    };
  }

  /// Extrae la lista única ordenada de patentes rechazadas por no estar registradas como motorizadas activas.
  static List<String> extractUnregisteredPlates(List<ReconciliationResult> results) {
    final plates = <String>{};
    for (final r in results) {
      if (r.status != ReconciliationStatus.unregisteredVehicle) continue;
      final zPlate = AntiFraudGuardService.normalizePlate(r.ziyuRecord?.vehiclePlate);
      if (zPlate.isNotEmpty) plates.add(zPlate);
      if (r.tripModel is TripModel) {
        final tPlate = AntiFraudGuardService.normalizePlate((r.tripModel as TripModel).vehicleId);
        if (tPlate.isNotEmpty) plates.add(tPlate);
      }
    }
    return plates.toList()..sort();
  }

  /// Construye un CSV de conciliación/discrepancias `es_CL` (`;`) con sanitización anti Formula Injection (`SEC-021`, `CNT-011`).
  static String buildDiscrepanciesCsv(List<ReconciliationResult> results) {
    final buffer = StringBuffer();
    buffer.writeln(
      'Estado;Clave;OS Ziyu;Contenedor;Patente Ziyu;Patente Bitacora;Valor Ziyu Neto;Valor Bitacora Neto;Diferencia (Ziyu - Bitacora)',
    );
    for (final r in results) {
      final trip = r.tripModel is TripModel ? r.tripModel as TripModel : null;
      final ziyu = r.ziyuRecord;
      final ziyuVal = ziyu?.value;
      final bitVal = trip?.totalFacturableNeto;
      final diffVal = r.diferencia;

      final cols = [
        NumberUtils.sanitizeCsvCell(r.statusLabel),
        NumberUtils.sanitizeCsvCell(r.matchKey),
        NumberUtils.sanitizeCsvCell(ziyu?.osNumber ?? trip?.osNumber ?? ''),
        NumberUtils.sanitizeCsvCell(ziyu?.containerNumber ?? trip?.containerNumber ?? ''),
        NumberUtils.sanitizeCsvCell(ziyu?.vehiclePlate ?? ''),
        NumberUtils.sanitizeCsvCell(trip?.vehicleId ?? ''),
        ziyuVal != null ? NumberUtils.formatCsvInt(ziyuVal) : '',
        bitVal != null ? NumberUtils.formatCsvInt(bitVal) : '',
        diffVal != null ? NumberUtils.formatCsvInt(diffVal) : '',
      ];
      buffer.writeln(cols.join(';'));
    }
    return buffer.toString();
  }
}
