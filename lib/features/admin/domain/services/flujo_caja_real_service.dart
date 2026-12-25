import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/viatico_model.dart';
import '../models/cuenta_corriente_model.dart';
import '../models/cuenta_por_pagar_model.dart';

/// Bucket semanal de proyección de liquidez dentro del mes (`2.5`).
class FlujoCajaSemanalBucket {
  final int semanaNumero; // 1..5
  final String rangoLabel; // Ej: '01–07'
  final double entradasCobradas;
  final double entradasPorCobrar;
  final double salidasPagadas;
  final double salidasPorPagar;

  const FlujoCajaSemanalBucket({
    required this.semanaNumero,
    required this.rangoLabel,
    required this.entradasCobradas,
    required this.entradasPorCobrar,
    required this.salidasPagadas,
    required this.salidasPorPagar,
  });

  double get flujoRealNeto => entradasCobradas - salidasPagadas;
  double get flujoProyectadoNeto =>
      (entradasCobradas + entradasPorCobrar) - (salidasPagadas + salidasPorPagar);
}

/// Fotografía consolidada de **Flujo de Caja Real (CxC vs. CxP)** e **IVA Neto Estimado** (Bloque 2C · 2.5).
class FlujoCajaRealSnapshot {
  static const String disclaimerTributario =
      'Borrador referencial de gestión interna — validar con tu contador antes de declarar F29 en el SII.';

  final String periodoContable; // YYYY-MM

  // ── Entradas (CxC) ────────────────────────────────────────────────────────
  final double cxcFacturadoBruto;
  final double cxcCobradoReal;
  final double cxcPorCobrar;

  // ── Salidas (CxP RCV/Manual + Viáticos + Remuneraciones + Otros Gastos) ──
  final double cxpProveedoresTotal;
  final double cxpProveedoresPagado;
  final double cxpProveedoresPorPagar;

  final double viaticosPagados;
  final double viaticosPorPagar;

  final double remuneracionesPagadas;
  final double otrosGastosPagados;
  final double otrosGastosPorPagar;

  // ── IVA Neto Estimado (Débito CxC − Crédito CxP RCV − Remanente) ─────────
  final double ivaDebitoEstimado;
  final double ivaCreditoEstimado;
  final double remanenteAnteriorAplicado;
  final double ivaNetoAPagarEstimado;
  final double remanenteProyectadoSiguienteMes;

  // ── Liquidez semanal dentro del mes ───────────────────────────────────────
  final List<FlujoCajaSemanalBucket> semanas;

  const FlujoCajaRealSnapshot({
    required this.periodoContable,
    required this.cxcFacturadoBruto,
    required this.cxcCobradoReal,
    required this.cxcPorCobrar,
    required this.cxpProveedoresTotal,
    required this.cxpProveedoresPagado,
    required this.cxpProveedoresPorPagar,
    required this.viaticosPagados,
    required this.viaticosPorPagar,
    required this.remuneracionesPagadas,
    required this.otrosGastosPagados,
    required this.otrosGastosPorPagar,
    required this.ivaDebitoEstimado,
    required this.ivaCreditoEstimado,
    required this.remanenteAnteriorAplicado,
    required this.ivaNetoAPagarEstimado,
    required this.remanenteProyectadoSiguienteMes,
    required this.semanas,
  });

  double get totalEgresosPagados =>
      cxpProveedoresPagado + viaticosPagados + remuneracionesPagadas + otrosGastosPagados;

  double get totalObligacionesPorPagar =>
      cxpProveedoresPorPagar + viaticosPorPagar + otrosGastosPorPagar;

  /// Flujo de Caja Real del período (`Entradas efectivamente cobradas − Egresos efectivamente pagados`).
  double get flujoCajaRealNeto => cxcCobradoReal - totalEgresosPagados;

  /// Balance de liquidez pendiente (`CxC por cobrar − CxP/Viáticos por pagar`).
  double get liquidezPendienteNeta => cxcPorCobrar - totalObligacionesPorPagar;

  /// Resultado proyectado integral del mes si se cobra y paga el 100% del período.
  double get flujoProyectadoTotal =>
      (cxcCobradoReal + cxcPorCobrar) - (totalEgresosPagados + totalObligacionesPorPagar);
}

/// Motor puro y determinista de **Flujo de Caja Real (CxC vs. CxP)** e **IVA Neto Estimado** (`2.5`).
/// Sin dependencias de Firestore ni UI; aísla estrictamente por [idEmpresa] y [periodoContable].
class FlujoCajaRealService {
  const FlujoCajaRealService._();

  static String formatPeriodo(DateTime dt) =>
      '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}';

  static int _weekIndexForDay(int day) {
    if (day <= 7) return 0;
    if (day <= 14) return 1;
    if (day <= 21) return 2;
    if (day <= 28) return 3;
    return 4;
  }

  static FlujoCajaRealSnapshot compute({
    required String idEmpresa,
    required DateTime periodMonth,
    required Iterable<MovimientoCuentaCorriente> movimientosCxc,
    required Iterable<CuentaPorPagarModel> cuentasPorPagar,
    Iterable<ViaticoModel> viaticos = const [],
    Iterable<ExpenseModel> gastos = const [],
    double remanenteIvaMesAnterior = 0.0,
  }) {
    final cleanEmp = idEmpresa.trim();
    final periodo = formatPeriodo(periodMonth);
    final lastDayOfMonth = DateTime(periodMonth.year, periodMonth.month + 1, 0).day;

    final weekInPaid = List<double>.filled(5, 0.0);
    final weekInPending = List<double>.filled(5, 0.0);
    final weekOutPaid = List<double>.filled(5, 0.0);
    final weekOutPending = List<double>.filled(5, 0.0);

    // ── 1. CxC (Entradas + IVA Débito) ─────────────────────────────────────
    double cxcFacturadoBruto = 0.0;
    double cxcCobradoReal = 0.0;
    double cxcPorCobrar = 0.0;
    double ivaDebito = 0.0;

    final hasExplicitAbonos = movimientosCxc.any((m) =>
        m.idEmpresa.trim() == cleanEmp &&
        m.periodoContable == periodo &&
        m.tipoMovimiento == TipoMovimientoCuentaCorriente.abonoBancario);

    for (final m in movimientosCxc) {
      if (m.idEmpresa.trim() != cleanEmp) continue;
      if (m.periodoContable != periodo) continue;

      final tipo = m.tipoMovimiento;
      if (tipo == TipoMovimientoCuentaCorriente.facturaEmitida ||
          tipo == TipoMovimientoCuentaCorriente.notaDebito) {
        cxcFacturadoBruto += m.montoTotal;
        ivaDebito += m.montoIva;

        if (m.estadoDocumento == EstadoDocumentoCuentaCorriente.pagada ||
            m.estadoDocumento == EstadoDocumentoCuentaCorriente.pagadaConCompensacionNc) {
          if (!hasExplicitAbonos) {
            final paid = m.montoAbonado > 0 ? m.montoAbonado : m.montoTotal;
            cxcCobradoReal += paid;
            final w = _weekIndexForDay(m.fechaDocumento.day);
            weekInPaid[w] += paid;
          }
        } else if (m.estadoDocumento == EstadoDocumentoCuentaCorriente.pendiente ||
            m.estadoDocumento == EstadoDocumentoCuentaCorriente.pagoParcialEnDisputa) {
          final saldo = (m.montoTotal - m.montoAbonado).clamp(0.0, m.montoTotal);
          cxcPorCobrar += saldo;
          final refDt = m.fechaVencimiento ?? m.fechaDocumento;
          final w = _weekIndexForDay(
            (refDt.year == periodMonth.year && refDt.month == periodMonth.month)
                ? refDt.day
                : lastDayOfMonth,
          );
          weekInPending[w] += saldo;
        }
      } else if (tipo == TipoMovimientoCuentaCorriente.notaCredito) {
        cxcFacturadoBruto -= m.montoTotal;
        ivaDebito -= m.montoIva;
      } else if (tipo == TipoMovimientoCuentaCorriente.abonoBancario) {
        cxcCobradoReal += m.montoTotal;
        final w = _weekIndexForDay(m.fechaDocumento.day);
        weekInPaid[w] += m.montoTotal;
      }
    }

    // ── 2. CxP Proveedores (`RCV_COMPRAS` + Obligaciones/Leasing manuales) ──
    double cxpTotal = 0.0;
    double cxpPagado = 0.0;
    double cxpPorPagar = 0.0;
    double ivaCredito = 0.0;

    for (final c in cuentasPorPagar) {
      if (c.idEmpresa.trim() != cleanEmp) continue;
      if (c.periodoContable != periodo) continue;
      if (c.isAnulado) continue;

      cxpTotal += c.signedTotal;
      ivaCredito += c.signedIvaCredito;

      if (c.isPagado) {
        cxpPagado += c.signedTotal;
        final payDt = c.payment?.fechaPago ?? c.fechaDocumento;
        final w = _weekIndexForDay(
          (payDt.year == periodMonth.year && payDt.month == periodMonth.month)
              ? payDt.day
              : c.fechaDocumento.day,
        );
        weekOutPaid[w] += c.signedTotal;
      } else if (c.isPendiente) {
        cxpPorPagar += c.signedTotal;
        final dueDt = c.fechaVencimiento ?? c.fechaDocumento;
        final w = _weekIndexForDay(
          (dueDt.year == periodMonth.year && dueDt.month == periodMonth.month)
              ? dueDt.day
              : lastDayOfMonth,
        );
        weekOutPending[w] += c.signedTotal;
      }
    }

    // ── 3. Viáticos del período ────────────────────────────────────────────
    double viatPagados = 0.0;
    double viatPorPagar = 0.0;

    for (final v in viaticos) {
      if (v.idEmpresa.trim() != cleanEmp) continue;
      final refDt = v.isPagado ? (v.fechaPago ?? v.fechaFin) : v.fechaFin;
      if (formatPeriodo(refDt) != periodo) continue;
      final amt = v.montoTotal ?? 0.0;
      if (amt <= 0) continue;

      final w = _weekIndexForDay(refDt.day);
      if (v.isPagado) {
        viatPagados += amt;
        weekOutPaid[w] += amt;
      } else if (v.isPendiente) {
        viatPorPagar += amt;
        weekOutPending[w] += amt;
      }
    }

    // ── 4. Remuneraciones ('Sueldo') y otros gastos sin DTE en `gastos` ────
    double remPagadas = 0.0;
    double otrosPagados = 0.0;
    double otrosPorPagar = 0.0;

    for (final g in gastos) {
      if (g.idEmpresa.trim() != cleanEmp) continue;
      if (formatPeriodo(g.date) != periodo) continue;
      if (g.amount <= 0) continue;

      final isSueldo = ExpenseModel.isSueldoCategory(g.type);
      final isPaid = g.status.trim().toLowerCase() == 'pagado' ||
          (g.payment?.isPagado ?? false);
      final w = _weekIndexForDay(g.date.day);

      if (isSueldo) {
        if (isPaid) {
          remPagadas += g.amount;
          weekOutPaid[w] += g.amount;
        } else {
          otrosPorPagar += g.amount;
          weekOutPending[w] += g.amount;
        }
      } else if (g.tipoDocumento == ExpenseModel.docSinDoc ||
          g.tipoDocumento == ExpenseModel.docComprobantePeaje) {
        // Evita doble conteo contra facturas afectas ya importadas en RCV_COMPRAS:
        // suma a caja solo egresos menores/peajes/SIN_DOC que no vienen en el RCV SII.
        if (isPaid) {
          otrosPagados += g.amount;
          weekOutPaid[w] += g.amount;
        } else {
          otrosPorPagar += g.amount;
          weekOutPending[w] += g.amount;
        }
      }
    }

    // ── 5. IVA Neto Estimado (Débito − Crédito − Remanente) ───────────────
    final remAplicado = remanenteIvaMesAnterior > 0 ? remanenteIvaMesAnterior : 0.0;
    final balanceIva = ivaDebito - ivaCredito - remAplicado;
    final ivaAPagar = balanceIva > 0 ? balanceIva : 0.0;
    final remanenteSig = balanceIva < 0 ? -balanceIva : 0.0;

    // ── 6. Construcción de buckets semanales ──────────────────────────────
    final labels = [
      '01–07',
      '08–14',
      '15–21',
      '22–28',
      if (lastDayOfMonth > 28) '29–$lastDayOfMonth',
    ];
    final semanas = <FlujoCajaSemanalBucket>[
      for (int i = 0; i < labels.length; i++)
        FlujoCajaSemanalBucket(
          semanaNumero: i + 1,
          rangoLabel: labels[i],
          entradasCobradas: weekInPaid[i],
          entradasPorCobrar: weekInPending[i],
          salidasPagadas: weekOutPaid[i],
          salidasPorPagar: weekOutPending[i],
        ),
    ];

    return FlujoCajaRealSnapshot(
      periodoContable: periodo,
      cxcFacturadoBruto: cxcFacturadoBruto,
      cxcCobradoReal: cxcCobradoReal,
      cxcPorCobrar: cxcPorCobrar,
      cxpProveedoresTotal: cxpTotal,
      cxpProveedoresPagado: cxpPagado,
      cxpProveedoresPorPagar: cxpPorPagar,
      viaticosPagados: viatPagados,
      viaticosPorPagar: viatPorPagar,
      remuneracionesPagadas: remPagadas,
      otrosGastosPagados: otrosPagados,
      otrosGastosPorPagar: otrosPorPagar,
      ivaDebitoEstimado: ivaDebito,
      ivaCreditoEstimado: ivaCredito,
      remanenteAnteriorAplicado: remAplicado,
      ivaNetoAPagarEstimado: ivaAPagar,
      remanenteProyectadoSiguienteMes: remanenteSig,
      semanas: semanas,
    );
  }
}

