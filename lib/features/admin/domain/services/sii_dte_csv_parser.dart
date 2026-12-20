import 'dart:convert';
import 'dart:typed_data';

import '../../../../core/utils/number_utils.dart';
import '../models/cuenta_corriente_model.dart';
import 'cuenta_corriente_service.dart';

/// Fila parseada de un archivo oficial CSV `DTE_EMITIDOS` del SII (15 columnas separadas por `;`).
class SiiDteEmitidoRow {
  final int? nro;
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
  final String evento;
  final String? codigoOtroImpto;
  final int valorOtroImpto;
  final String? tasaOtroImpto;

  const SiiDteEmitidoRow({
    this.nro,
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
    required this.evento,
    this.codigoOtroImpto,
    this.valorOtroImpto = 0,
    this.tasaOtroImpto,
  });

  String get _eventoNorm => evento.trim().toLowerCase();

  bool get esAcuseRecibo =>
      _eventoNorm.contains('acuse') && _eventoNorm.contains('recibo');

  bool get esReclamado => _eventoNorm.contains('reclam');

  bool get esSinEvento => !esAcuseRecibo && !esReclamado;

  String get periodoContable => CuentaCorrienteService.formatPeriodo(fechaDocto);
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
  final List<String> advertenciasParseo;

  const DiagnosticoSiiLote({
    required this.filasParseadas,
    required this.listosParaImportar,
    required this.yaRegistrados,
    required this.alertasReclamados,
    required this.semaforoLey19983,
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

  static int _parseMontoSii(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 0;
    final parsed = NumberUtils.parseClpInt(trimmed, allowNegative: true);
    if (parsed != null) return parsed;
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

  static bool _isHeaderLine(List<String> cols) {
    if (cols.length < 4) return false;
    final joined = cols.take(6).join(' ').toLowerCase();
    return joined.contains('rut receptor') ||
        joined.contains('fecha docto') ||
        (joined.contains('folio') && joined.contains('nro'));
  }

  /// Parsea el texto de un CSV `DTE_EMITIDOS` del SII devolviendo filas y advertencias.
  static ({List<SiiDteEmitidoRow> rows, List<String> warnings}) parseCsv(String rawCsv) {
    final cleaned = rawCsv.replaceFirst('\uFEFF', '');
    final lines = const LineSplitter().convert(cleaned);

    final rows = <SiiDteEmitidoRow>[];
    final warnings = <String>[];

    for (int i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;

      final cols = _splitSemicolonLine(line);
      if (_isHeaderLine(cols)) continue;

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
          evento: col(11),
          codigoOtroImpto: col(12).isEmpty ? null : col(12),
          valorOtroImpto: _parseMontoSii(col(13)),
          tasaOtroImpto: col(14).isEmpty ? null : col(14),
        ),
      );
    }

    return (rows: rows, warnings: warnings);
  }

  /// Ejecuta el diagnóstico tributario completo sobre el CSV del SII cruzado contra
  /// los movimientos existentes del mandante en Cuenta Corriente.
  static DiagnosticoSiiLote diagnosticarCsv({
    required String rawCsv,
    required List<MovimientoCuentaCorriente> movimientosExistentes,
    DateTime? fechaReferencia,
  }) {
    final parsed = parseCsv(rawCsv);
    return diagnosticarLote(
      filas: parsed.rows,
      movimientosExistentes: movimientosExistentes,
      fechaReferencia: fechaReferencia,
      advertenciasIniciales: parsed.warnings,
    );
  }

  /// Ejecuta el diagnóstico tributario sobre filas ya parseadas del SII.
  static DiagnosticoSiiLote diagnosticarLote({
    required List<SiiDteEmitidoRow> filas,
    required List<MovimientoCuentaCorriente> movimientosExistentes,
    DateTime? fechaReferencia,
    List<String> advertenciasIniciales = const [],
  }) {
    final refNow = fechaReferencia ?? DateTime.now();
    final refDate = DateTime(refNow.year, refNow.month, refNow.day);

    // Índice de facturas ya existentes en el tenant/mandante por folio normalizado
    final Map<String, MovimientoCuentaCorriente> existentesPorFolio = {};
    // Índice de Notas de Crédito existentes por folioReferencia normalizado
    final Map<String, MovimientoCuentaCorriente> ncPorFolioReferencia = {};
    // Índice de firma (fecha + montoTotal) para detectar posibles duplicados de facturación
    final Map<String, String> folioPorFirmaExistente = {};

    for (final m in movimientosExistentes) {
      final folioKey = _normFolio(m.folioDte);
      if (m.tipoMovimiento == TipoMovimientoCuentaCorriente.facturaEmitida &&
          folioKey.isNotEmpty) {
        existentesPorFolio[folioKey] = m;
        final firma = _firmaDuplicado(m.fechaDocumento, m.montoTotal.round());
        folioPorFirmaExistente.putIfAbsent(firma, () => m.folioDte);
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
    for (final row in filas) {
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

    for (final row in filas) {
      final folioKey = _normFolio(row.folio);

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
        final existente = existentesPorFolio[folioKey];
        if (existente != null) {
          yaRegistrados.add(
            SiiHallazgoFolio(
              row: row,
              yaExisteEnLibro: true,
              movimientoExistenteId: existente.id,
              detalle: 'Folio #${row.folio} ya existe en Cuenta Corriente (omitido para evitar duplicado).',
            ),
          );
        } else if (foliosProcesadosEnLote.contains(folioKey)) {
          advertencias.add('Folio #${row.folio} repetido dentro del mismo CSV SII (omitido duplicado).');
        } else {
          foliosProcesadosEnLote.add(folioKey);
          listosParaImportar.add(
            SiiHallazgoFolio(
              row: row,
              yaExisteEnLibro: false,
              detalle: 'Acuse Recibo verificado — listo para registrar como FACTURA_EMITIDA.',
            ),
          );
        }
        continue;
      }

      // Sin Acuse Recibo ni Reclamado: Semáforo Ley 19.983 (8 días corridos)
      final docDate = DateTime(row.fechaDocto.year, row.fechaDocto.month, row.fechaDocto.day);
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
      advertenciasParseo: advertencias,
    );
  }

  /// Convierte los folios listos del diagnóstico SII en movimientos `FACTURA_EMITIDA`
  /// listos para persistir en `movimientos_cuenta_corriente`.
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
      final vencimiento = (plazoPagoDias != null && plazoPagoDias > 0)
          ? row.fechaDocto.add(Duration(days: plazoPagoDias))
          : null;
      return MovimientoCuentaCorriente(
        id: idBuilder?.call(row) ?? '',
        idEmpresa: idEmpresa.trim(),
        clienteId: clienteId.trim(),
        clienteNombre: clienteNombre.trim(),
        tipoMovimiento: TipoMovimientoCuentaCorriente.facturaEmitida,
        folioDte: row.folio.trim(),
        montoNeto: row.montoNeto.toDouble(),
        montoIva: row.montoIva.toDouble(),
        montoTotal: row.montoTotal.toDouble(),
        fechaDocumento: row.fechaDocto,
        fechaVencimiento: vencimiento,
        periodoContable: row.periodoContable,
        estadoDocumento: EstadoDocumentoCuentaCorriente.pendiente,
        motivo: 'Importado desde CSV SII (Acuse Recibo)',
        creadoPor: creadoPor.trim(),
        creadoAt: now,
      );
    }).toList();
  }

  static String _firmaDuplicado(DateTime fecha, int montoTotal) =>
      '${fecha.year}-${fecha.month.toString().padLeft(2, '0')}-${fecha.day.toString().padLeft(2, '0')}|$montoTotal';
}

