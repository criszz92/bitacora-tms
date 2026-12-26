import 'dart:convert';

import '../../../../core/utils/number_utils.dart';
import '../models/cuenta_corriente_model.dart';
import 'cuenta_corriente_service.dart';
import 'sii_dte_csv_parser.dart';

/// Línea individual de un aviso de pago / nómina bancaria.
class BankPaymentLine {
  final String folioOperacion;
  final String bancoDestino;
  final String folioDte;
  final String formaPago;
  final int montoAbonado;

  const BankPaymentLine({
    required this.folioOperacion,
    required this.bancoDestino,
    required this.folioDte,
    required this.formaPago,
    required this.montoAbonado,
  });
}

/// Aviso de pago bancario parseado por un [BankPayrollAdapter].
class BankPaymentNotice {
  final String bankCode;
  final String bankName;
  final DateTime fechaPago;
  final int montoTotalAbonado;
  final String? clienteOrdenante;
  final List<BankPaymentLine> lineas;
  final List<String> advertencias;

  const BankPaymentNotice({
    required this.bankCode,
    required this.bankName,
    required this.fechaPago,
    required this.montoTotalAbonado,
    this.clienteOrdenante,
    required this.lineas,
    this.advertencias = const [],
  });
}

/// Interfaz extensible de adaptadores bancarios (v1: BCI; extensible a Santander, Banco de Chile, BancoEstado).
abstract class BankPayrollAdapter {
  String get bankCode;
  String get bankName;

  bool canParse(String rawContent);
  BankPaymentNotice parse(String rawContent);
}

/// Adaptador v1 para avisos de pago de Banco BCI (`pagos@bci.cl` en texto pegado, `.txt` o `.csv`).
class BciPaymentNoticeAdapter implements BankPayrollAdapter {
  const BciPaymentNoticeAdapter();

  @override
  String get bankCode => 'BCI';

  @override
  String get bankName => 'Banco BCI';

  static final RegExp _fechaEtiquetadaRegex = RegExp(
    r'(?:fecha(?:\s+de)?\s+(?:pago|abono|operaci[oó]n)|fecha)\s*[:\-]?\s*(\d{1,2}[/-]\d{1,2}[/-]\d{4})',
    caseSensitive: false,
  );
  static final RegExp _fechaGenericaRegex = RegExp(r'\b(\d{1,2}/\d{1,2}/\d{4})\b');
  static final RegExp _montoTotalRegex = RegExp(
    r'(?:monto\s+total(?:\s+abonado|\s+pagado)?|total\s+(?:abonado|pagado|n[oó]mina))\s*[:\-]?\s*\$?\s*([0-9][0-9.,\s]*)',
    caseSensitive: false,
  );
  static final RegExp _clienteEtiquetadoRegex = RegExp(
    r'(?:cliente(?:\s+ordenante)?|ordenante|raz[oó]n\s+social|empresa\s+pagadora|pagador)\s*[:\-]\s*(.+)',
    caseSensitive: false,
  );
  static final RegExp _clienteFraseRegex = RegExp(
    r'(?:cliente|empresa)\s+([A-ZÁÉÍÓÚÑ0-9][A-ZÁÉÍÓÚÑ0-9\s.,&\-]{2,80}?)\s+(?:ha\s+realizado|le\s+ha\s+efectuado|informa)',
    caseSensitive: false,
  );

  @override
  bool canParse(String rawContent) {
    final lower = rawContent.toLowerCase();
    return lower.contains('bci') ||
        (lower.contains('banco destino') && lower.contains('documento')) ||
        RegExp(r'\b\d{10,14}\b').hasMatch(rawContent);
  }

  @override
  BankPaymentNotice parse(String rawContent) {
    final cleaned = rawContent.replaceFirst('\uFEFF', '');
    final lines = const LineSplitter().convert(cleaned);
    final advertencias = <String>[];

    DateTime? fechaPago;
    int? montoTotalDetectado;
    String? clienteOrdenante;
    final parsedLines = <BankPaymentLine>[];

    // 1) Extracción de encabezado (fecha, monto total, cliente ordenante)
    final fechaMatch = _fechaEtiquetadaRegex.firstMatch(cleaned) ??
        _fechaGenericaRegex.firstMatch(cleaned);
    if (fechaMatch != null) {
      fechaPago = SiiDteCsvParser.parseFechaSii(fechaMatch.group(1)!);
    }

    final totalMatch = _montoTotalRegex.firstMatch(cleaned);
    if (totalMatch != null) {
      montoTotalDetectado = NumberUtils.parseClpInt(totalMatch.group(1));
    }

    final cliMatch = _clienteEtiquetadoRegex.firstMatch(cleaned);
    if (cliMatch != null) {
      final candidate = cliMatch.group(1)!.trim();
      if (candidate.isNotEmpty) clienteOrdenante = candidate;
    } else {
      final fraseMatch = _clienteFraseRegex.firstMatch(cleaned);
      if (fraseMatch != null) {
        final candidate = fraseMatch.group(1)!.trim();
        if (candidate.isNotEmpty) clienteOrdenante = candidate;
      }
    }

    // 2) Extracción de filas de detalle:
    // Folio | Banco Destino | Número de Documento | Forma de Pago | Monto
    for (int i = 0; i < lines.length; i++) {
      final rawLine = lines[i].trim();
      if (rawLine.isEmpty) continue;
      if (_isTableHeader(rawLine)) continue;

      final detail = _tryParseDetailLine(rawLine);
      if (detail != null) {
        parsedLines.add(detail);
      }
    }

    // 3) Fallback para pegado vertical (cuando el navegador copia cada celda en una línea)
    if (parsedLines.isEmpty) {
      parsedLines.addAll(_tryParseVerticalBlocks(lines));
    }

    if (parsedLines.isEmpty) {
      advertencias.add(
        'No se detectaron líneas de detalle con el formato Folio | Banco Destino | N° Documento | Forma de Pago | Monto.',
      );
    }

    final sumaLineas = parsedLines.fold<int>(0, (acc, l) => acc + l.montoAbonado);
    if (montoTotalDetectado != null &&
        parsedLines.isNotEmpty &&
        montoTotalDetectado != sumaLineas) {
      advertencias.add(
        'El monto total del encabezado (${NumberUtils.formatClp(montoTotalDetectado)}) difiere de la suma de líneas (${NumberUtils.formatClp(sumaLineas)}).',
      );
    }

    return BankPaymentNotice(
      bankCode: bankCode,
      bankName: bankName,
      fechaPago: fechaPago ?? DateTime.now(),
      montoTotalAbonado: montoTotalDetectado ?? sumaLineas,
      clienteOrdenante: clienteOrdenante,
      lineas: parsedLines,
      advertencias: advertencias,
    );
  }

  static bool _isTableHeader(String line) {
    final lower = line.toLowerCase();
    return lower.contains('banco destino') &&
        (lower.contains('documento') || lower.contains('folio'));
  }

  static BankPaymentLine? _tryParseDetailLine(String rawLine) {
    List<String> cols;
    if (rawLine.contains('\t')) {
      cols = rawLine.split('\t').map((c) => c.trim()).where((c) => c.isNotEmpty).toList();
    } else if (rawLine.contains(';')) {
      cols = rawLine.split(';').map((c) => c.trim()).where((c) => c.isNotEmpty).toList();
    } else if (rawLine.contains('|')) {
      cols = rawLine.split('|').map((c) => c.trim()).where((c) => c.isNotEmpty).toList();
    } else {
      cols = rawLine.split(RegExp(r'\s{2,}')).map((c) => c.trim()).where((c) => c.isNotEmpty).toList();
    }

    if (cols.length >= 5) {
      final folioOp = cols[0].replaceAll(RegExp(r'[^0-9A-Za-z\-]'), '');
      final banco = cols[1];
      final folioDte = _extractFolioDte(cols[2]);
      final formaPago = cols[3];
      final monto = NumberUtils.parseClpInt(cols[4]);

      if (_isValidFolioOperacion(folioOp) &&
          folioDte.isNotEmpty &&
          monto != null &&
          monto > 0) {
        return BankPaymentLine(
          folioOperacion: folioOp,
          bancoDestino: banco,
          folioDte: folioDte,
          formaPago: formaPago,
          montoAbonado: monto,
        );
      }
    }

    // Fallback regex para línea con espacios simples:
    // Ej: "000012345678 BANCO CHILE 14137 Transferencia $ 1.190.000"
    final singleSpaceRegex = RegExp(
      r'^(\d{8,16})\s+([A-Za-zÁÉÍÓÚÑáéíóúñ.\-\s]{3,40}?)\s+(\d{1,10})\s+([A-Za-zÁÉÍÓÚÑáéíóúñ.\-\s]{3,40}?)\s+\$?\s*([0-9][0-9.]{2,15})$',
    );
    final m = singleSpaceRegex.firstMatch(rawLine);
    if (m != null) {
      final monto = NumberUtils.parseClpInt(m.group(5));
      if (monto != null && monto > 0) {
        return BankPaymentLine(
          folioOperacion: m.group(1)!.trim(),
          bancoDestino: m.group(2)!.trim(),
          folioDte: m.group(3)!.trim(),
          formaPago: m.group(4)!.trim(),
          montoAbonado: monto,
        );
      }
    }

    return null;
  }

  static List<BankPaymentLine> _tryParseVerticalBlocks(List<String> rawLines) {
    final nonEmpty = rawLines.map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    final results = <BankPaymentLine>[];
    for (int i = 0; i + 4 < nonEmpty.length; i++) {
      final c0 = nonEmpty[i];
      if (!RegExp(r'^\d{10,16}$').hasMatch(c0)) continue;
      final c1 = nonEmpty[i + 1];
      final c2 = _extractFolioDte(nonEmpty[i + 2]);
      final c3 = nonEmpty[i + 3];
      final monto = NumberUtils.parseClpInt(nonEmpty[i + 4]);
      if (c2.isNotEmpty && monto != null && monto > 0) {
        results.add(
          BankPaymentLine(
            folioOperacion: c0,
            bancoDestino: c1,
            folioDte: c2,
            formaPago: c3,
            montoAbonado: monto,
          ),
        );
        i += 4;
      }
    }
    return results;
  }

  static bool _isValidFolioOperacion(String folioOp) =>
      RegExp(r'^\d{6,16}$').hasMatch(folioOp);

  static String _extractFolioDte(String raw) {
    final cleaned = raw.trim().replaceFirst(RegExp(r'^(?:FAC|FACT|DTE|N°|NRO|#)\s*[:.\-]?\s*', caseSensitive: false), '');
    final digits = RegExp(r'\d+').firstMatch(cleaned);
    return digits?.group(0) ?? cleaned;
  }
}

/// Clasificación resultante para cada línea de una nómina bancaria al cruzarla con Cuenta Corriente.
enum TipoResultadoConciliacionLinea {
  pagoExacto,
  compensacionNcDetectada,
  pagoParcialEnDisputa,
  folioNoEncontrado,
}

extension TipoResultadoConciliacionLineaX on TipoResultadoConciliacionLinea {
  String get code {
    switch (this) {
      case TipoResultadoConciliacionLinea.pagoExacto:
        return 'PAGO_EXACTO';
      case TipoResultadoConciliacionLinea.compensacionNcDetectada:
        return 'COMPENSACION_NC_DETECTADA';
      case TipoResultadoConciliacionLinea.pagoParcialEnDisputa:
        return 'PAGO_PARCIAL_EN_DISPUTA';
      case TipoResultadoConciliacionLinea.folioNoEncontrado:
        return 'FOLIO_NO_ENCONTRADO';
    }
  }

  String get label {
    switch (this) {
      case TipoResultadoConciliacionLinea.pagoExacto:
        return 'Pago Exacto';
      case TipoResultadoConciliacionLinea.compensacionNcDetectada:
        return 'Compensación NC Detectada';
      case TipoResultadoConciliacionLinea.pagoParcialEnDisputa:
        return 'Pago Parcial en Disputa';
      case TipoResultadoConciliacionLinea.folioNoEncontrado:
        return 'Folio No Encontrado';
    }
  }
}

/// Resultado de conciliación para una línea individual del aviso bancario.
class ResultadoConciliacionLinea {
  final BankPaymentLine lineaBanco;
  final TipoResultadoConciliacionLinea clasificacion;
  final MovimientoCuentaCorriente? facturaMatched;
  final String? nuevoEstadoFactura;
  final double montoFacturadoBruto;
  final double montoAbonado;
  final double diferencia;
  final MovimientoCuentaCorriente? asientoAbonoPropuesto;
  final MovimientoCuentaCorriente? asientoCompensacionPropuesto;
  final CreditoAbiertoNc? creditoNcAplicado;
  final String detalle;

  const ResultadoConciliacionLinea({
    required this.lineaBanco,
    required this.clasificacion,
    this.facturaMatched,
    this.nuevoEstadoFactura,
    required this.montoFacturadoBruto,
    required this.montoAbonado,
    required this.diferencia,
    this.asientoAbonoPropuesto,
    this.asientoCompensacionPropuesto,
    this.creditoNcAplicado,
    required this.detalle,
  });
}

/// Resultado global de conciliar una nómina bancaria multi-factura contra Cuenta Corriente.
class ResultadoConciliacionNomina {
  final BankPaymentNotice nomina;
  final List<ResultadoConciliacionLinea> resultados;
  final ResumenCuentaCorrienteMandante resumenProyectado;

  const ResultadoConciliacionNomina({
    required this.nomina,
    required this.resultados,
    required this.resumenProyectado,
  });

  List<ResultadoConciliacionLinea> get lineasEnDisputa => resultados
      .where((r) => r.clasificacion == TipoResultadoConciliacionLinea.pagoParcialEnDisputa)
      .toList();

  List<ResultadoConciliacionLinea> get lineasAplicables => resultados
      .where((r) => r.clasificacion != TipoResultadoConciliacionLinea.folioNoEncontrado)
      .toList();

  bool get tieneDisputas => lineasEnDisputa.isNotEmpty;

  int get countPagosExactos => resultados
      .where((r) => r.clasificacion == TipoResultadoConciliacionLinea.pagoExacto)
      .length;

  int get countCompensacionesNc => resultados
      .where((r) => r.clasificacion == TipoResultadoConciliacionLinea.compensacionNcDetectada)
      .length;

  int get countEnDisputa => lineasEnDisputa.length;

  int get countNoEncontrados => resultados
      .where((r) => r.clasificacion == TipoResultadoConciliacionLinea.folioNoEncontrado)
      .length;
}

/// Borrador formal de reclamo por diferencias de pago sin Nota de Crédito que las cubra.
class BorradorReclamoBancario {
  final String asunto;
  final String cuerpo;
  final int totalFacturado;
  final int totalAbonado;
  final int saldoPendienteTotal;
  final int cantidadFacturasEnDisputa;

  const BorradorReclamoBancario({
    required this.asunto,
    required this.cuerpo,
    required this.totalFacturado,
    required this.totalAbonado,
    required this.saldoPendienteTotal,
    required this.cantidadFacturasEnDisputa,
  });

  String get textoCompleto => 'Asunto: $asunto\n\n$cuerpo';
}

/// Motor puro de Conciliación Bancaria Multi-Factura + Generador de Borrador de Reclamo.
class ConciliacionBancariaService {
  static String _normFolio(String raw) => raw.trim().toUpperCase();

  static String _sanitizeIdSegment(String raw) =>
      raw.trim().replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');

  /// Construye ID determinista aislado por tenant (`idEmpresa`) para asientos `ABONO_BANCARIO`,
  /// evitando colisiones cross-tenant y caracteres inválidos (`/`) en rutas de Firestore.
  static String buildAbonoDocId({
    required String idEmpresa,
    required String bankCode,
    required String folioOperacion,
    required String folioDte,
  }) {
    final emp = _sanitizeIdSegment(idEmpresa);
    final bank = _sanitizeIdSegment(bankCode).toLowerCase();
    final op = _sanitizeIdSegment(folioOperacion);
    final fol = _sanitizeIdSegment(folioDte);
    return 'abono_${emp}_${bank}_${op}_$fol';
  }

  /// Cruza todas las líneas del aviso bancario contra las facturas pendientes del mandante,
  /// reutilizando [CuentaCorrienteService.evaluarImputacionMixta] y evitando doble aplicación de una misma NC.
  static ResultadoConciliacionNomina conciliarNomina({
    required BankPaymentNotice nomina,
    required List<MovimientoCuentaCorriente> movimientosMandante,
    required String idEmpresa,
    required String clienteId,
    required String clienteNombre,
    required String creadoPor,
    double toleranciaPesos = 0.0,
  }) {
    // Copia de trabajo para proyectar el estado de cuenta corriente a medida que se imputan las líneas
    final workingMovs = List<MovimientoCuentaCorriente>.from(movimientosMandante);
    final resultados = <ResultadoConciliacionLinea>[];

    final periodoPago = CuentaCorrienteService.formatPeriodo(nomina.fechaPago);

    for (final linea in nomina.lineas) {
      final targetFolio = _normFolio(linea.folioDte);

      // Buscar factura pendiente (o en disputa) con ese folio
      final idx = workingMovs.indexWhere(
        (m) =>
            m.tipoMovimiento == TipoMovimientoCuentaCorriente.facturaEmitida &&
            _normFolio(m.folioDte) == targetFolio &&
            (m.estadoDocumento == EstadoDocumentoCuentaCorriente.pendiente ||
                m.estadoDocumento == EstadoDocumentoCuentaCorriente.pagoParcialEnDisputa),
      );

      if (idx == -1) {
        resultados.add(
          ResultadoConciliacionLinea(
            lineaBanco: linea,
            clasificacion: TipoResultadoConciliacionLinea.folioNoEncontrado,
            montoFacturadoBruto: 0.0,
            montoAbonado: linea.montoAbonado.toDouble(),
            diferencia: 0.0,
            detalle:
                'Folio #${linea.folioDte} no encontrado como factura pendiente en Cuenta Corriente (revisión manual).',
          ),
        );
        continue;
      }

      final factura = workingMovs[idx];
      final montoAbonoAcumulado = factura.montoAbonado + linea.montoAbonado.toDouble();
      final desgloseAbono = CuentaCorrienteService.calcularDesdeBruto(linea.montoAbonado.toDouble());

      final eval = CuentaCorrienteService.evaluarImputacionMixta(
        factura: factura,
        montoAbonado: montoAbonoAcumulado,
        movimientosMandante: workingMovs,
        creadoPor: creadoPor,
        fechaCompensacion: nomina.fechaPago,
        toleranciaPesos: toleranciaPesos,
      );

      final asientoAbono = MovimientoCuentaCorriente(
        id: buildAbonoDocId(
          idEmpresa: idEmpresa,
          bankCode: nomina.bankCode,
          folioOperacion: linea.folioOperacion,
          folioDte: factura.folioDte,
        ),
        idEmpresa: idEmpresa.trim(),
        clienteId: clienteId.trim(),
        clienteNombre: clienteNombre.trim(),
        tipoMovimiento: TipoMovimientoCuentaCorriente.abonoBancario,
        folioDte: factura.folioDte,
        folioReferencia: factura.folioDte,
        referenciaOperativa: factura.referenciaOperativa,
        montoNeto: desgloseAbono.neto,
        montoIva: desgloseAbono.iva,
        montoTotal: desgloseAbono.total,
        montoAbonado: desgloseAbono.total,
        fechaDocumento: nomina.fechaPago,
        numeroOperacion: linea.folioOperacion,
        motivo: 'Abono ${nomina.bankName} (${linea.formaPago}) · Op. ${linea.folioOperacion}',
        periodoContable: periodoPago,
        estadoDocumento: eval.nuevoEstadoFactura,
        creadoPor: creadoPor.trim(),
        creadoAt: nomina.fechaPago,
      );

      if (eval.diferencia <= 0) {
        workingMovs[idx] = factura.copyWith(
          estadoDocumento: EstadoDocumentoCuentaCorriente.pagada,
          montoAbonado: montoAbonoAcumulado,
        );
        workingMovs.add(asientoAbono);

        resultados.add(
          ResultadoConciliacionLinea(
            lineaBanco: linea,
            clasificacion: TipoResultadoConciliacionLinea.pagoExacto,
            facturaMatched: factura,
            nuevoEstadoFactura: EstadoDocumentoCuentaCorriente.pagada,
            montoFacturadoBruto: factura.montoTotal,
            montoAbonado: linea.montoAbonado.toDouble(),
            diferencia: 0.0,
            asientoAbonoPropuesto: asientoAbono,
            detalle: 'Pago exacto — cierra Factura #${factura.folioDte} en PAGADA.',
          ),
        );
      } else if (eval.calzaConNc && eval.asientoCompensacionPropuesto != null) {
        final comp = eval.asientoCompensacionPropuesto!;
        workingMovs[idx] = factura.copyWith(
          estadoDocumento: EstadoDocumentoCuentaCorriente.pagadaConCompensacionNc,
          montoAbonado: montoAbonoAcumulado,
          compensadoConFolio: comp.folioReferencia,
        );
        workingMovs.add(asientoAbono);
        workingMovs.add(comp);

        resultados.add(
          ResultadoConciliacionLinea(
            lineaBanco: linea,
            clasificacion: TipoResultadoConciliacionLinea.compensacionNcDetectada,
            facturaMatched: factura,
            nuevoEstadoFactura: EstadoDocumentoCuentaCorriente.pagadaConCompensacionNc,
            montoFacturadoBruto: factura.montoTotal,
            montoAbonado: linea.montoAbonado.toDouble(),
            diferencia: eval.diferencia,
            asientoAbonoPropuesto: asientoAbono,
            asientoCompensacionPropuesto: comp,
            creditoNcAplicado: eval.creditoNcAplicado,
            detalle:
                'Diferencia de ${NumberUtils.formatClp(eval.diferencia.round())} calza exacto con NC #${comp.folioReferencia} — propone cierre PAGADA_CON_COMPENSACION_NC.',
          ),
        );
      } else {
        workingMovs[idx] = factura.copyWith(
          estadoDocumento: EstadoDocumentoCuentaCorriente.pagoParcialEnDisputa,
          montoAbonado: montoAbonoAcumulado,
        );
        workingMovs.add(asientoAbono);

        resultados.add(
          ResultadoConciliacionLinea(
            lineaBanco: linea,
            clasificacion: TipoResultadoConciliacionLinea.pagoParcialEnDisputa,
            facturaMatched: factura,
            nuevoEstadoFactura: EstadoDocumentoCuentaCorriente.pagoParcialEnDisputa,
            montoFacturadoBruto: factura.montoTotal,
            montoAbonado: linea.montoAbonado.toDouble(),
            diferencia: eval.diferencia,
            asientoAbonoPropuesto: asientoAbono,
            detalle:
                'Pago parcial sin NC coincidente — saldo pendiente en disputa: ${NumberUtils.formatClp(eval.diferencia.round())}.',
          ),
        );
      }
    }

    final resumenProyectado = CuentaCorrienteService.calcularResumenMandante(
      workingMovs,
      clienteId: clienteId,
      clienteNombre: clienteNombre,
    );

    return ResultadoConciliacionNomina(
      nomina: nomina,
      resultados: resultados,
      resumenProyectado: resumenProyectado,
    );
  }

  /// Función pura que construye asunto y cuerpo de un borrador formal de reclamo
  /// listo para copiar al portapapeles con detalle factura por factura y totales exactos.
  static BorradorReclamoBancario generarBorradorReclamo({
    required String clienteNombre,
    required DateTime fechaNomina,
    required List<ResultadoConciliacionLinea> lineasEnDisputa,
    String bancoNombre = 'Banco BCI',
    String? referenciaNomina,
  }) {
    final fechaStr =
        '${fechaNomina.day.toString().padLeft(2, '0')}/${fechaNomina.month.toString().padLeft(2, '0')}/${fechaNomina.year}';

    final disputas = lineasEnDisputa
        .where((l) => l.clasificacion == TipoResultadoConciliacionLinea.pagoParcialEnDisputa)
        .toList();

    final totalFacturado =
        disputas.fold<int>(0, (acc, l) => acc + l.montoFacturadoBruto.round());
    final totalAbonado =
        disputas.fold<int>(0, (acc, l) => acc + l.montoAbonado.round());
    final saldoPendiente =
        disputas.fold<int>(0, (acc, l) => acc + l.diferencia.round());

    final foliosLista = disputas.map((d) => '#${d.lineaBanco.folioDte}').join(', ');
    final asunto =
        'Solicitud de Regularización por Diferencia en Nómina de Pago ($fechaStr) — $clienteNombre · Folio(s) $foliosLista';

    final buffer = StringBuffer();
    buffer.writeln('Estimado equipo de Tesorería / Pagos de $clienteNombre,');
    buffer.writeln();
    buffer.writeln(
      'Junto con saludar, acusamos recibo del aviso de pago emitido vía $bancoNombre con fecha $fechaStr'
      '${referenciaNomina != null && referenciaNomina.trim().isNotEmpty ? ' (Ref. ${referenciaNomina.trim()})' : ''}. '
      'Al conciliar el abono contra nuestros documentos tributarios aceptados y sin Notas de Crédito abiertas asociadas, '
      'detectamos la(s) siguiente(s) diferencia(s) pendiente(s) de regularización:',
    );
    buffer.writeln();
    buffer.writeln('Detalle por documento:');
    buffer.writeln('Folio DTE | Facturado | Pagado | Diferencia');
    buffer.writeln('--------------------------------------------------------');

    for (final d in disputas) {
      final factFmt = NumberUtils.formatClp(d.montoFacturadoBruto.round());
      final pagFmt = NumberUtils.formatClp(d.montoAbonado.round());
      final difFmt = NumberUtils.formatClp(d.diferencia.round());
      buffer.writeln(
        '#${d.lineaBanco.folioDte} | $factFmt | $pagFmt | $difFmt (Op. ${d.lineaBanco.folioOperacion})',
      );
    }

    buffer.writeln('--------------------------------------------------------');
    buffer.writeln('Resumen de Conciliación:');
    buffer.writeln('- Fecha de nómina: $fechaStr');
    buffer.writeln('- Monto total aceptado (Facturado): ${NumberUtils.formatClp(totalFacturado)}');
    buffer.writeln('- Monto abonado en nómina: ${NumberUtils.formatClp(totalAbonado)}');
    buffer.writeln('- Saldo pendiente exacto por regularizar: ${NumberUtils.formatClp(saldoPendiente)}');
    buffer.writeln();
    buffer.writeln(
      'Agradecemos revisar el detalle anterior e indicarnos la fecha de abono complementario o el respaldo '
      'documental correspondiente al descuento aplicado.',
    );
    buffer.writeln();
    buffer.writeln('Saludos cordiales,');
    buffer.writeln('Área de Cobranza y Facturación');

    return BorradorReclamoBancario(
      asunto: asunto,
      cuerpo: buffer.toString().trimRight(),
      totalFacturado: totalFacturado,
      totalAbonado: totalAbonado,
      saldoPendienteTotal: saldoPendiente,
      cantidadFacturasEnDisputa: disputas.length,
    );
  }
}

