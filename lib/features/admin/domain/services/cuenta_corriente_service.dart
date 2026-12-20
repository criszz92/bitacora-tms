import '../../../../core/utils/number_utils.dart';
import '../models/cuenta_corriente_model.dart';

/// Excepción lanzada al intentar registrar o alterar movimientos sobre un período cerrado.
class PeriodoContableCerradoException implements Exception {
  final String periodo;
  const PeriodoContableCerradoException(this.periodo);

  @override
  String toString() =>
      'El período contable $periodo se encuentra en estado PERIODO_CERRADO y no admite movimientos ni modificaciones.';
}

/// Crédito abierto a favor del mandante generado por una Nota de Crédito sobre factura ya pagada.
class CreditoAbiertoNc {
  final MovimientoCuentaCorriente notaCredito;
  final String folioFacturaPagada;
  final double montoOriginalBruto;
  final double montoCompensado;
  final double saldoDisponible;
  final String alertaCompensacionPendiente;

  const CreditoAbiertoNc({
    required this.notaCredito,
    required this.folioFacturaPagada,
    required this.montoOriginalBruto,
    required this.montoCompensado,
    required this.saldoDisponible,
    required this.alertaCompensacionPendiente,
  });
}

/// Resumen financiero auditable de la Cuenta Corriente de un mandante.
class ResumenCuentaCorrienteMandante {
  final String clienteId;
  final String clienteNombre;
  final double totalFacturadoBruto;
  final double totalAbonado;
  final double totalDescuentosComerciales;
  final double saldoPorCobrarBruto;
  final double saldoFavorMandante;
  final double saldoNetoPorCobrar;
  final List<CreditoAbiertoNc> creditosAbiertosNc;
  final List<String> alertasCompensacionPendiente;

  const ResumenCuentaCorrienteMandante({
    required this.clienteId,
    required this.clienteNombre,
    required this.totalFacturadoBruto,
    required this.totalAbonado,
    required this.totalDescuentosComerciales,
    required this.saldoPorCobrarBruto,
    required this.saldoFavorMandante,
    required this.saldoNetoPorCobrar,
    required this.creditosAbiertosNc,
    required this.alertasCompensacionPendiente,
  });

  bool get tieneAlertaCompensacion => alertasCompensacionPendiente.isNotEmpty;
}

/// Resultado de evaluar un abono parcial contra créditos abiertos por NC del mismo mandante.
class ResultadoImputacionMixta {
  final bool calzaConNc;
  final String nuevoEstadoFactura;
  final double montoFacturaBruto;
  final double montoAbonoRecibido;
  final double diferencia;
  final CreditoAbiertoNc? creditoNcAplicado;
  final MovimientoCuentaCorriente? asientoCompensacionPropuesto;

  const ResultadoImputacionMixta({
    required this.calzaConNc,
    required this.nuevoEstadoFactura,
    required this.montoFacturaBruto,
    required this.montoAbonoRecibido,
    required this.diferencia,
    this.creditoNcAplicado,
    this.asientoCompensacionPropuesto,
  });
}

/// Motor puro de Cuenta Corriente por Mandante (Neto vs. Bruto IVA 19%, NC y Conciliación).
/// 100% libre de dependencias de Firestore/UI para pruebas unitarias deterministas.
class CuentaCorrienteService {
  static const double tasaIvaChile = 0.19;
  static final RegExp _periodoRegex = RegExp(r'^\d{4}-(0[1-9]|1[0-2])$');

  /// Calcula IVA (19%) y Total Bruto a partir de un monto Neto en CLP (redondeo peso a peso).
  static ({double neto, double iva, double total}) calcularDesdeNeto(double montoNeto) {
    final neto = montoNeto.isFinite && montoNeto >= 0 ? montoNeto.roundToDouble() : 0.0;
    final iva = (neto * tasaIvaChile).roundToDouble();
    final total = neto + iva;
    return (neto: neto, iva: iva, total: total);
  }

  /// Calcula Neto e IVA (19%) a partir de un monto Total Bruto garantizando `neto + iva == total`.
  static ({double neto, double iva, double total}) calcularDesdeBruto(double montoTotal) {
    final total = montoTotal.isFinite && montoTotal >= 0 ? montoTotal.roundToDouble() : 0.0;
    final neto = (total / (1.0 + tasaIvaChile)).roundToDouble();
    final iva = total - neto;
    return (neto: neto, iva: iva, total: total);
  }

  /// Formatea un DateTime como `YYYY-MM`.
  static String formatPeriodo(DateTime fecha) =>
      '${fecha.year.toString().padLeft(4, '0')}-${fecha.month.toString().padLeft(2, '0')}';

  static String _normFolio(String? raw) => (raw ?? '').trim().toUpperCase();

  /// Valida reglas de integridad contable y bloqueo por `PERIODO_CERRADO`.
  static void validarMovimiento(
    MovimientoCuentaCorriente mov, {
    Set<String> periodosCerrados = const {},
  }) {
    if (mov.idEmpresa.trim().isEmpty) {
      throw ArgumentError('idEmpresa es obligatorio.');
    }
    if (mov.clienteId.trim().isEmpty) {
      throw ArgumentError('clienteId es obligatorio.');
    }
    if (!TipoMovimientoCuentaCorriente.all.contains(mov.tipoMovimiento)) {
      throw ArgumentError('Tipo de movimiento inválido: ${mov.tipoMovimiento}');
    }
    if (!_periodoRegex.hasMatch(mov.periodoContable.trim())) {
      throw ArgumentError('periodoContable debe tener formato YYYY-MM.');
    }
    if (periodosCerrados.contains(mov.periodoContable.trim())) {
      throw PeriodoContableCerradoException(mov.periodoContable.trim());
    }
    if (!mov.montoTotal.isFinite || mov.montoTotal <= 0) {
      throw ArgumentError('El monto total bruto debe ser mayor a \$0.');
    }
    if (!mov.montoNeto.isFinite || mov.montoNeto < 0 || !mov.montoIva.isFinite || mov.montoIva < 0) {
      throw ArgumentError('Los montos Neto e IVA no pueden ser negativos.');
    }
    if ((mov.tipoMovimiento == TipoMovimientoCuentaCorriente.notaCredito ||
            mov.tipoMovimiento == TipoMovimientoCuentaCorriente.compensacionNc) &&
        (mov.folioReferencia ?? '').trim().isEmpty) {
      throw ArgumentError(
        'folioReferencia es obligatorio para ${mov.tipoMovimiento}.',
      );
    }
    if (mov.tipoMovimiento == TipoMovimientoCuentaCorriente.descuentoComercial &&
        (mov.motivo ?? '').trim().isEmpty) {
      throw ArgumentError('motivo es obligatorio para DESCUENTO_COMERCIAL.');
    }
  }

  /// Calcula el estado de Cuenta Corriente de un mandante, detectando automáticamente
  /// créditos abiertos por Notas de Crédito emitidas sobre facturas ya pagadas.
  static ResumenCuentaCorrienteMandante calcularResumenMandante(
    List<MovimientoCuentaCorriente> movimientos, {
    String clienteId = '',
    String clienteNombre = '',
  }) {
    final scoped = clienteId.trim().isEmpty
        ? movimientos
        : movimientos.where((m) => m.clienteId == clienteId.trim()).toList();

    final effectiveClienteId =
        clienteId.trim().isNotEmpty ? clienteId.trim() : (scoped.isNotEmpty ? scoped.first.clienteId : '');
    final effectiveClienteNombre = clienteNombre.trim().isNotEmpty
        ? clienteNombre.trim()
        : (scoped.isNotEmpty ? scoped.first.clienteNombre : '');

    // Índice de facturas por folio normalizado para detectar NC sobre factura PAGADA
    final Map<String, MovimientoCuentaCorriente> facturasPorFolio = {};
    for (final m in scoped) {
      if (m.tipoMovimiento == TipoMovimientoCuentaCorriente.facturaEmitida &&
          _normFolio(m.folioDte).isNotEmpty) {
        facturasPorFolio[_normFolio(m.folioDte)] = m;
      }
    }

    // Suma de compensaciones aplicadas agrupadas por folio de NC referenciada
    final Map<String, double> compensadoPorNcFolio = {};
    for (final m in scoped) {
      if (m.tipoMovimiento == TipoMovimientoCuentaCorriente.compensacionNc) {
        final ref = _normFolio(m.folioReferencia);
        if (ref.isNotEmpty) {
          compensadoPorNcFolio[ref] = (compensadoPorNcFolio[ref] ?? 0.0) + m.montoTotal;
        }
      }
    }

    double totalFacturadoBruto = 0.0;
    double totalAbonado = 0.0;
    double totalDescuentos = 0.0;
    double saldoPorCobrarBruto = 0.0;

    // Registro de NC que reducen facturas aún pendientes (no pagadas)
    final Map<String, double> ncAplicadaAFacturaPendiente = {};
    final List<CreditoAbiertoNc> creditosAbiertos = [];

    for (final m in scoped) {
      if (m.tipoMovimiento == TipoMovimientoCuentaCorriente.notaCredito) {
        final refFolio = _normFolio(m.folioReferencia);
        final facturaRef = facturasPorFolio[refFolio];
        final facturaYaPagada = facturaRef != null &&
            (facturaRef.estadoDocumento == EstadoDocumentoCuentaCorriente.pagada ||
                facturaRef.estadoDocumento ==
                    EstadoDocumentoCuentaCorriente.pagadaConCompensacionNc);

        if (facturaYaPagada) {
          final ncFolioKey = _normFolio(m.folioDte);
          final compensado = compensadoPorNcFolio[ncFolioKey] ?? 0.0;
          final disponible = (m.montoTotal - compensado).clamp(0.0, double.infinity);
          if (disponible > 0.0) {
            final folioFacturaDisplay = facturaRef.folioDte.trim().isNotEmpty
                ? facturaRef.folioDte.trim()
                : m.folioReferencia!.trim();
            final montoFmt = NumberUtils.formatClp(disponible.round());
            creditosAbiertos.add(
              CreditoAbiertoNc(
                notaCredito: m,
                folioFacturaPagada: folioFacturaDisplay,
                montoOriginalBruto: m.montoTotal,
                montoCompensado: compensado,
                saldoDisponible: disponible,
                alertaCompensacionPendiente:
                    'Saldo a favor de $montoFmt por NC sobre Factura #$folioFacturaDisplay — se espera compensación automática en la próxima nómina',
              ),
            );
          }
        } else if (refFolio.isNotEmpty) {
          ncAplicadaAFacturaPendiente[refFolio] =
              (ncAplicadaAFacturaPendiente[refFolio] ?? 0.0) + m.montoTotal;
        }
      }
    }

    for (final m in scoped) {
      switch (m.tipoMovimiento) {
        case TipoMovimientoCuentaCorriente.facturaEmitida:
          totalFacturadoBruto += m.montoTotal;
          if (m.estadoDocumento == EstadoDocumentoCuentaCorriente.pendiente ||
              m.estadoDocumento == EstadoDocumentoCuentaCorriente.pagoParcialEnDisputa) {
            final ncDirecta = ncAplicadaAFacturaPendiente[_normFolio(m.folioDte)] ?? 0.0;
            final pendienteDoc =
                (m.montoTotal - m.montoAbonado - ncDirecta).clamp(0.0, double.infinity);
            saldoPorCobrarBruto += pendienteDoc;
          }
          break;
        case TipoMovimientoCuentaCorriente.notaDebito:
          totalFacturadoBruto += m.montoTotal;
          if (m.estadoDocumento == EstadoDocumentoCuentaCorriente.pendiente ||
              m.estadoDocumento == EstadoDocumentoCuentaCorriente.pagoParcialEnDisputa) {
            final pendienteDoc = (m.montoTotal - m.montoAbonado).clamp(0.0, double.infinity);
            saldoPorCobrarBruto += pendienteDoc;
          }
          break;
        case TipoMovimientoCuentaCorriente.abonoBancario:
          totalAbonado += m.montoTotal;
          break;
        case TipoMovimientoCuentaCorriente.descuentoComercial:
          totalDescuentos += m.montoTotal;
          break;
        default:
          break;
      }
    }

    // Si hay facturas marcadas PAGADA sin registro explícito de ABONO_BANCARIO,
    // reflejamos el monto abonado de documentos cerrados sin duplicar abonos ya registrados.
    if (totalAbonado == 0.0) {
      for (final m in scoped) {
        if ((m.tipoMovimiento == TipoMovimientoCuentaCorriente.facturaEmitida ||
                m.tipoMovimiento == TipoMovimientoCuentaCorriente.notaDebito) &&
            (m.estadoDocumento == EstadoDocumentoCuentaCorriente.pagada ||
                m.estadoDocumento == EstadoDocumentoCuentaCorriente.pagadaConCompensacionNc ||
                m.estadoDocumento == EstadoDocumentoCuentaCorriente.pagoParcialEnDisputa)) {
          totalAbonado += m.montoAbonado > 0 ? m.montoAbonado : m.montoTotal;
        }
      }
    }

    final saldoFavorMandante = creditosAbiertos.fold<double>(
      0.0,
      (acc, c) => acc + c.saldoDisponible,
    );
    final saldoPorCobrarAjustado =
        (saldoPorCobrarBruto - totalDescuentos).clamp(0.0, double.infinity);
    final saldoNetoPorCobrar = saldoPorCobrarAjustado - saldoFavorMandante;

    return ResumenCuentaCorrienteMandante(
      clienteId: effectiveClienteId,
      clienteNombre: effectiveClienteNombre,
      totalFacturadoBruto: totalFacturadoBruto,
      totalAbonado: totalAbonado,
      totalDescuentosComerciales: totalDescuentos,
      saldoPorCobrarBruto: saldoPorCobrarAjustado,
      saldoFavorMandante: saldoFavorMandante,
      saldoNetoPorCobrar: saldoNetoPorCobrar,
      creditosAbiertosNc: creditosAbiertos,
      alertasCompensacionPendiente:
          creditosAbiertos.map((c) => c.alertaCompensacionPendiente).toList(),
    );
  }

  /// Helper de imputación mixta (prepara Bloque 1B):
  /// Evalúa un abono parcial sobre una factura contra los créditos abiertos por NC del mismo mandante.
  /// - Si `diferencia = montoTotal - montoAbonado` calza exacto con una NC abierta:
  ///   propone cierre `PAGADA_CON_COMPENSACION_NC` + asiento `COMPENSACION_NC` extinguiendo el saldo a favor.
  /// - Si no calza exacto: clasifica la factura como `PAGO_PARCIAL_EN_DISPUTA`.
  static ResultadoImputacionMixta evaluarImputacionMixta({
    required MovimientoCuentaCorriente factura,
    required double montoAbonado,
    required List<MovimientoCuentaCorriente> movimientosMandante,
    required String creadoPor,
    DateTime? fechaCompensacion,
    String? idAsientoPropuesto,
    double toleranciaPesos = 0.0,
  }) {
    final diferencia = (factura.montoTotal - montoAbonado).roundToDouble();
    if (diferencia <= 0) {
      return ResultadoImputacionMixta(
        calzaConNc: false,
        nuevoEstadoFactura: EstadoDocumentoCuentaCorriente.pagada,
        montoFacturaBruto: factura.montoTotal,
        montoAbonoRecibido: montoAbonado,
        diferencia: 0.0,
      );
    }

    final resumen = calcularResumenMandante(
      movimientosMandante,
      clienteId: factura.clienteId,
      clienteNombre: factura.clienteNombre,
    );

    CreditoAbiertoNc? matchNc;
    for (final credito in resumen.creditosAbiertosNc) {
      if ((credito.saldoDisponible - diferencia).abs() <= toleranciaPesos) {
        matchNc = credito;
        break;
      }
    }

    if (matchNc != null) {
      final fecha = fechaCompensacion ?? DateTime.now();
      final desglose = calcularDesdeBruto(diferencia);
      final asiento = MovimientoCuentaCorriente(
        id: idAsientoPropuesto ??
            'comp_${factura.folioDte}_${matchNc.notaCredito.folioDte}',
        idEmpresa: factura.idEmpresa,
        clienteId: factura.clienteId,
        clienteNombre: factura.clienteNombre,
        tipoMovimiento: TipoMovimientoCuentaCorriente.compensacionNc,
        folioDte: factura.folioDte,
        folioReferencia: matchNc.notaCredito.folioDte,
        referenciaOperativa: factura.referenciaOperativa,
        montoNeto: desglose.neto,
        montoIva: desglose.iva,
        montoTotal: desglose.total,
        fechaDocumento: fecha,
        periodoContable: formatPeriodo(fecha),
        estadoDocumento: EstadoDocumentoCuentaCorriente.pagadaConCompensacionNc,
        motivo:
            'Compensación automática NC #${matchNc.notaCredito.folioDte} contra Factura #${factura.folioDte}',
        creadoPor: creadoPor,
        creadoAt: fecha,
      );

      return ResultadoImputacionMixta(
        calzaConNc: true,
        nuevoEstadoFactura: EstadoDocumentoCuentaCorriente.pagadaConCompensacionNc,
        montoFacturaBruto: factura.montoTotal,
        montoAbonoRecibido: montoAbonado,
        diferencia: diferencia,
        creditoNcAplicado: matchNc,
        asientoCompensacionPropuesto: asiento,
      );
    }

    return ResultadoImputacionMixta(
      calzaConNc: false,
      nuevoEstadoFactura: EstadoDocumentoCuentaCorriente.pagoParcialEnDisputa,
      montoFacturaBruto: factura.montoTotal,
      montoAbonoRecibido: montoAbonado,
      diferencia: diferencia,
    );
  }
}

