import '../../../../core/utils/file_downloader.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../../trips/domain/models/viatico_model.dart';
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

  /// Construye ID determinista aislado por tenant (`idEmpresa`) para asientos `COMPENSACION_NC`,
  /// evitando colisiones cross-tenant y caracteres inválidos (`/`) en rutas de Firestore.
  static String buildCompensacionDocId({
    required String idEmpresa,
    required String folioFactura,
    required String folioNc,
  }) {
    final emp = idEmpresa.trim().replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
    final fac = folioFactura.trim().replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
    final nc = folioNc.trim().replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
    return 'comp_${emp}_${fac}_$nc';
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
            buildCompensacionDocId(
              idEmpresa: factura.idEmpresa,
              folioFactura: factura.folioDte,
              folioNc: matchNc.notaCredito.folioDte,
            ),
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

  /// Fusiona dos listas de movimientos sin duplicar por `id` (usado para inyectar
  /// contexto cross-mes de Notas de Crédito abiertas al conciliar con filtro mensual activo).
  static List<MovimientoCuentaCorriente> fusionarMovimientosSinDuplicados(
    List<MovimientoCuentaCorriente> base,
    List<MovimientoCuentaCorriente> complemento,
  ) {
    final map = <String, MovimientoCuentaCorriente>{};
    for (final m in complemento) {
      map[m.id] = m;
    }
    for (final m in base) {
      map[m.id] = m;
    }
    final merged = map.values.toList();
    merged.sort((a, b) => b.fechaDocumento.compareTo(a.fechaDocumento));
    return merged;
  }

  /// Calcula el Aging (Antigüedad de Saldos) en 4 buckets y separa explícitamente
  /// los documentos en estado `CEDIDA_FACTORING` fuera de la cartera morosa.
  static ResumenAgingFactoring calcularAgingYFactoring({
    required List<MovimientoCuentaCorriente> movimientos,
    int? plazoPagoDiasDefault,
    DateTime? fechaReferencia,
  }) {
    final refNow = fechaReferencia ?? DateTime.now();
    final refDate = DateTime(refNow.year, refNow.month, refNow.day);

    // NC directas aplicadas a facturas aún pendientes
    final Map<String, double> ncPorFolio = {};
    for (final m in movimientos) {
      if (m.tipoMovimiento == TipoMovimientoCuentaCorriente.notaCredito) {
        final refKey = _normFolio(m.folioReferencia);
        if (refKey.isNotEmpty) {
          ncPorFolio[refKey] = (ncPorFolio[refKey] ?? 0.0) + m.montoTotal;
        }
      }
    }

    double porVencerMonto = 0.0;
    int porVencerCount = 0;
    double v1a15Monto = 0.0;
    int v1a15Count = 0;
    double v16a30Monto = 0.0;
    int v16a30Count = 0;
    double vMas30Monto = 0.0;
    int vMas30Count = 0;
    double factoringMonto = 0.0;
    int factoringCount = 0;

    for (final m in movimientos) {
      final esCargo = m.tipoMovimiento == TipoMovimientoCuentaCorriente.facturaEmitida ||
          m.tipoMovimiento == TipoMovimientoCuentaCorriente.notaDebito;
      if (!esCargo) continue;

      if (m.estadoDocumento == EstadoDocumentoCuentaCorriente.cedidaFactoring) {
        factoringMonto += m.montoTotal;
        factoringCount++;
        continue;
      }

      if (m.estadoDocumento != EstadoDocumentoCuentaCorriente.pendiente &&
          m.estadoDocumento != EstadoDocumentoCuentaCorriente.pagoParcialEnDisputa) {
        continue;
      }

      final ncDirecta = m.tipoMovimiento == TipoMovimientoCuentaCorriente.facturaEmitida
          ? (ncPorFolio[_normFolio(m.folioDte)] ?? 0.0)
          : 0.0;
      final saldoPendiente =
          (m.montoTotal - m.montoAbonado - ncDirecta).clamp(0.0, double.infinity);
      if (saldoPendiente <= 0) continue;

      final vencRaw = m.fechaVencimiento ??
          (plazoPagoDiasDefault != null && plazoPagoDiasDefault > 0
              ? m.fechaDocumento.add(Duration(days: plazoPagoDiasDefault))
              : m.fechaDocumento);
      final vencDate = DateTime(vencRaw.year, vencRaw.month, vencRaw.day);
      final diasMora = refDate.difference(vencDate).inDays;

      if (diasMora <= 0) {
        porVencerMonto += saldoPendiente;
        porVencerCount++;
      } else if (diasMora <= 15) {
        v1a15Monto += saldoPendiente;
        v1a15Count++;
      } else if (diasMora <= 30) {
        v16a30Monto += saldoPendiente;
        v16a30Count++;
      } else {
        vMas30Monto += saldoPendiente;
        vMas30Count++;
      }
    }

    return ResumenAgingFactoring(
      porVencerMonto: porVencerMonto,
      porVencerCount: porVencerCount,
      vencida1a15Monto: v1a15Monto,
      vencida1a15Count: v1a15Count,
      vencida16a30Monto: v16a30Monto,
      vencida16a30Count: v16a30Count,
      vencidaMas30Monto: vMas30Monto,
      vencidaMas30Count: vMas30Count,
      totalCedidoFactoringMonto: factoringMonto,
      totalCedidoFactoringCount: factoringCount,
    );
  }

  /// Normaliza una referencia de vehículo (`patente`, `vehicleId` o `vehicleDocId` tipo
  /// `${idEmpresa}_${PATENTE}`) a una patente canónica única para agrupar Rentabilidad
  /// sin fragmentar gastos móviles/web de una misma unidad.
  static String normalizeRentabilidadPatente(
    String? rawVehicleId, {
    String? vehicleDocId,
    List<VehicleModel> vehicles = const [],
  }) {
    final trimmedId = (rawVehicleId ?? '').trim();
    final trimmedDocId = (vehicleDocId ?? '').trim();

    if (vehicles.isNotEmpty) {
      final matched = TmsBackbone.findVehicle(trimmedId, vehicles) ??
          TmsBackbone.findVehicle(trimmedDocId, vehicles);
      if (matched != null && matched.patente.trim().isNotEmpty) {
        final normPlate = TmsBackbone.normalizePlate(matched.patente);
        if (normPlate.isNotEmpty) return normPlate;
      }
    }

    final candidate = trimmedId.isNotEmpty ? trimmedId : trimmedDocId;
    if (candidate.isEmpty) return 'SIN PATENTE';

    // Fallback seguro para IDs canónicos `${idEmpresa}_${PATENTE}` cuando la unidad no
    // está en la lista en memoria (ej. unidad archivada o llamada sin catálogo de flota).
    if (candidate.contains('_')) {
      final suffix = TmsBackbone.normalizePlate(candidate.split('_').last);
      if (suffix.length >= 5 && suffix.length <= 8 && !suffix.startsWith('VEH')) {
        return suffix;
      }
    }

    final norm = TmsBackbone.normalizePlate(candidate);
    return norm.isEmpty ? 'SIN PATENTE' : norm;
  }

  /// Calcula Rentabilidad Real por Patente y por Cliente cruzando ingresos netos
  /// (descontando Notas de Crédito y Descuentos Comerciales) contra costos directos
  /// (combustible, peajes, viáticos, comisiones y mantenimiento).
  static ResumenRentabilidadReal calcularRentabilidadReal({
    required List<MovimientoCuentaCorriente> movimientos,
    required List<TripModel> viajes,
    required List<ExpenseModel> gastos,
    required List<ViaticoModel> viaticos,
    List<VehicleModel> vehicles = const [],
  }) {
    final Map<String, _RentAcc> accCliente = {};
    final Map<String, _RentAcc> accPatente = {};

    _RentAcc getCliente(String raw) {
      final key = raw.trim().isEmpty ? 'SIN CLIENTE' : raw.trim();
      return accCliente.putIfAbsent(key, () => _RentAcc(key));
    }

    _RentAcc getPatente(String? raw, {String? docId}) {
      final key = normalizeRentabilidadPatente(
        raw,
        vehicleDocId: docId,
        vehicles: vehicles,
      );
      return accPatente.putIfAbsent(key, () => _RentAcc(key));
    }

    // 1) Ingresos netos por cliente desde Cuenta Corriente (facturado neto + ND - NC - descuentos)
    final Map<String, double> brutoFacturadoPorClienteKey = {};
    final Map<String, double> ajustesNegativosPorClienteKey = {};

    for (final m in movimientos) {
      final cli = getCliente(m.clienteNombre.isNotEmpty ? m.clienteNombre : m.clienteId);
      final normCli = cli.clave.toUpperCase();
      switch (m.tipoMovimiento) {
        case TipoMovimientoCuentaCorriente.facturaEmitida:
        case TipoMovimientoCuentaCorriente.notaDebito:
          cli.ingresosNetos += m.montoNeto;
          brutoFacturadoPorClienteKey[normCli] =
              (brutoFacturadoPorClienteKey[normCli] ?? 0.0) + m.montoNeto;
          break;
        case TipoMovimientoCuentaCorriente.notaCredito:
        case TipoMovimientoCuentaCorriente.descuentoComercial:
          cli.ingresosNetos -= m.montoNeto;
          ajustesNegativosPorClienteKey[normCli] =
              (ajustesNegativosPorClienteKey[normCli] ?? 0.0) + m.montoNeto;
          break;
        default:
          break;
      }
    }

    // Factor neto por cliente para prorratear NC/descuentos a nivel de patente
    double factorNetoCliente(String rawCliente) {
      final norm = rawCliente.trim().toUpperCase();
      final fact = brutoFacturadoPorClienteKey[norm] ?? 0.0;
      if (fact <= 0) return 1.0;
      final neg = ajustesNegativosPorClienteKey[norm] ?? 0.0;
      return ((fact - neg) / fact).clamp(0.0, 1.0);
    }

    // 2) Viajes realizados operativos: ingresos netos por patente + comisiones por patente/cliente
    final Map<String, TripModel> tripsById = {};
    final List<TripModel> viajesOperativos = [];
    for (final t in viajes) {
      tripsById[t.id] = t;
      if (!t.isRealizadoOperativo) continue;
      viajesOperativos.add(t);

      final clienteName = t.mandante.trim().isNotEmpty ? t.mandante.trim() : t.client.trim();
      final factor = factorNetoCliente(clienteName);
      final ingresoNetoViaje = t.totalFacturableNeto * factor;

      final pat = getPatente(t.vehicleId, docId: t.vehicleDocId);
      pat.ingresosNetos += ingresoNetoViaje;

      // Si el cliente no tuvo movimientos en Cuenta Corriente, usar ingreso neto de viajes
      final cli = getCliente(clienteName);
      if (!brutoFacturadoPorClienteKey.containsKey(cli.clave.toUpperCase())) {
        cli.ingresosNetos += t.totalFacturableNeto;
      }

      final comision = t.comisionMontoCalculado ?? 0.0;
      if (comision > 0) {
        pat.costoComisiones += comision;
        cli.costoComisiones += comision;
      }
    }

    // 3) Gastos directos (combustible, peajes, mantenimiento, otros)
    for (final g in gastos) {
      if (g.amount <= 0) continue;
      final tipoLower = g.type.trim().toLowerCase();
      final trip = g.tripId != null ? tripsById[g.tripId!] : null;
      final patKey = (g.vehicleId ?? '').trim().isNotEmpty
          ? g.vehicleId!
          : (trip?.vehicleId ?? '');
      final patDocId = (g.vehicleDocId ?? '').trim().isNotEmpty
          ? g.vehicleDocId
          : trip?.vehicleDocId;

      final pat = getPatente(patKey, docId: patDocId);
      _addExpenseToAcc(pat, tipoLower, g.amount);

      if (trip != null) {
        final clienteName =
            trip.mandante.trim().isNotEmpty ? trip.mandante.trim() : trip.client.trim();
        final cli = getCliente(clienteName);
        _addExpenseToAcc(cli, tipoLower, g.amount);
      }
    }

    // 4) Viáticos asignados a los viajes cubiertos del conductor (prorrateo equitativo)
    for (final v in viaticos) {
      final monto = v.montoTotal ?? 0.0;
      if (monto <= 0) continue;

      final covered = viajesOperativos
          .where((t) => t.idChofer == v.idChofer && v.coversTrip(t.id, t.startDate))
          .toList();

      if (covered.isEmpty) continue;
      final cuota = monto / covered.length;
      for (final t in covered) {
        final pat = getPatente(t.vehicleId, docId: t.vehicleDocId);
        pat.costoViaticos += cuota;

        final clienteName =
            t.mandante.trim().isNotEmpty ? t.mandante.trim() : t.client.trim();
        final cli = getCliente(clienteName);
        cli.costoViaticos += cuota;
      }
    }

    final porPatente = accPatente.values.map((a) => a.toItem()).toList()
      ..sort((a, b) => b.margenNeto.compareTo(a.margenNeto));
    final porCliente = accCliente.values.map((a) => a.toItem()).toList()
      ..sort((a, b) => b.margenNeto.compareTo(a.margenNeto));

    final totalIngresos =
        porCliente.fold<double>(0.0, (acc, item) => acc + item.ingresosNetos);
    final totalCostos =
        porPatente.fold<double>(0.0, (acc, item) => acc + item.costosDirectosTotales);
    final margenTotal = totalIngresos - totalCostos;
    final margenPct = totalIngresos > 0 ? (margenTotal / totalIngresos) * 100.0 : 0.0;

    return ResumenRentabilidadReal(
      porPatente: porPatente,
      porCliente: porCliente,
      totalIngresosNetos: totalIngresos,
      totalCostosDirectos: totalCostos,
      margenTotal: margenTotal,
      margenTotalPct: margenPct,
    );
  }

  static void _addExpenseToAcc(_RentAcc acc, String tipoLower, double amount) {
    if (tipoLower.contains('combust') || tipoLower.contains('diesel') || tipoLower.contains('diésel') || tipoLower.contains('petroleo')) {
      acc.costoCombustible += amount;
    } else if (tipoLower.contains('peaje') || tipoLower.contains('tag')) {
      acc.costoPeajes += amount;
    } else if (tipoLower.contains('manten') || tipoLower.contains('taller') || tipoLower.contains('neumat') || tipoLower.contains('repuest')) {
      acc.costoMantenimiento += amount;
    } else if (tipoLower.contains('viat')) {
      acc.costoViaticos += amount;
    } else {
      acc.otrosCostosDirectos += amount;
    }
  }

  /// Genera el contenido CSV del **Paquete Mensual para Contador** (separado por `;`,
  /// con BOM UTF-8 `\uFEFF` para abrir directamente en Excel Chile sin caracteres corruptos).
  static String generarCsvPaqueteContador({
    required String periodo,
    required String clienteNombre,
    required List<MovimientoCuentaCorriente> movimientos,
    bool estadoCerrado = false,
  }) {
    String esc(String v) {
      final clean = v.replaceAll('\r', ' ').replaceAll('\n', ' ').trim();
      if (clean.contains(';') || clean.contains('"')) {
        return '"${clean.replaceAll('"', '""')}"';
      }
      return clean;
    }

    String fmtDate(DateTime d) =>
        '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

    double ventasNetas = 0.0;
    double ivaDebito = 0.0;
    double notasCreditoBruto = 0.0;
    double abonosBancarios = 0.0;
    double compensacionesNc = 0.0;
    double descuentosComerciales = 0.0;
    double factoringTotal = 0.0;

    for (final m in movimientos) {
      switch (m.tipoMovimiento) {
        case TipoMovimientoCuentaCorriente.facturaEmitida:
        case TipoMovimientoCuentaCorriente.notaDebito:
          ventasNetas += m.montoNeto;
          ivaDebito += m.montoIva;
          if (m.estadoDocumento == EstadoDocumentoCuentaCorriente.cedidaFactoring) {
            factoringTotal += m.montoTotal;
          }
          break;
        case TipoMovimientoCuentaCorriente.notaCredito:
          notasCreditoBruto += m.montoTotal;
          break;
        case TipoMovimientoCuentaCorriente.abonoBancario:
          abonosBancarios += m.montoTotal;
          break;
        case TipoMovimientoCuentaCorriente.compensacionNc:
          compensacionesNc += m.montoTotal;
          break;
        case TipoMovimientoCuentaCorriente.descuentoComercial:
          descuentosComerciales += m.montoTotal;
          break;
        case TipoMovimientoCuentaCorriente.cesionFactoring:
          factoringTotal += m.montoTotal;
          break;
      }
    }

    final resumen = calcularResumenMandante(
      movimientos,
      clienteNombre: clienteNombre,
    );

    final buf = StringBuffer();
    buf.writeln('PAQUETE MENSUAL PARA CONTADOR — HEIRLOG TMS');
    buf.writeln('Periodo;${esc(periodo)}');
    buf.writeln('Mandante;${esc(clienteNombre)}');
    buf.writeln('Estado Periodo;${estadoCerrado ? 'PERIODO_CERRADO' : 'ABIERTO'}');
    buf.writeln('');
    buf.writeln('RESUMEN EJECUTIVO;MONTO CLP');
    buf.writeln('Ventas Netas;${ventasNetas.round()}');
    buf.writeln('IVA Debito (19%);${ivaDebito.round()}');
    buf.writeln('Notas de Credito (Bruto);${notasCreditoBruto.round()}');
    buf.writeln('Abonos Bancarios;${abonosBancarios.round()}');
    buf.writeln('Compensaciones NC;${compensacionesNc.round()}');
    buf.writeln('Descuentos Comerciales;${descuentosComerciales.round()}');
    buf.writeln('Factoring Cedido;${factoringTotal.round()}');
    buf.writeln('Saldo Final Neto por Cobrar;${resumen.saldoNetoPorCobrar.round()}');
    buf.writeln('');
    buf.writeln(
      'Fecha;Periodo;Tipo Movimiento;Folio DTE;Folio Ref.;Ref. LIQ/OT;N Operacion;Monto Neto;IVA 19%;Total Bruto;Monto Abonado;Estado;Motivo',
    );

    final sorted = List<MovimientoCuentaCorriente>.from(movimientos)
      ..sort((a, b) => a.fechaDocumento.compareTo(b.fechaDocumento));

    for (final m in sorted) {
      buf.writeln([
        fmtDate(m.fechaDocumento),
        esc(m.periodoContable),
        esc(m.tipoMovimiento),
        esc(m.folioDte),
        esc(m.folioReferencia ?? ''),
        esc(m.referenciaOperativa ?? ''),
        esc(m.numeroOperacion ?? ''),
        m.montoNeto.round().toString(),
        m.montoIva.round().toString(),
        m.montoTotal.round().toString(),
        m.montoAbonado.round().toString(),
        esc(m.estadoDocumento),
        esc(m.motivo ?? ''),
      ].join(';'));
    }

    return ensureCsvUtf8Bom(buf.toString());
  }
}

/// Resumen de Antigüedad de Saldos (4 buckets) + Cartera Cedida a Factoring (Fase 1C).
class ResumenAgingFactoring {
  final double porVencerMonto;
  final int porVencerCount;
  final double vencida1a15Monto;
  final int vencida1a15Count;
  final double vencida16a30Monto;
  final int vencida16a30Count;
  final double vencidaMas30Monto;
  final int vencidaMas30Count;
  final double totalCedidoFactoringMonto;
  final int totalCedidoFactoringCount;

  const ResumenAgingFactoring({
    required this.porVencerMonto,
    required this.porVencerCount,
    required this.vencida1a15Monto,
    required this.vencida1a15Count,
    required this.vencida16a30Monto,
    required this.vencida16a30Count,
    required this.vencidaMas30Monto,
    required this.vencidaMas30Count,
    required this.totalCedidoFactoringMonto,
    required this.totalCedidoFactoringCount,
  });

  double get totalCarteraVencidaMonto =>
      vencida1a15Monto + vencida16a30Monto + vencidaMas30Monto;

  int get totalCarteraVencidaCount =>
      vencida1a15Count + vencida16a30Count + vencidaMas30Count;
}

/// Fila de rentabilidad real por patente o por cliente (Fase 1C).
class RentabilidadItem {
  final String clave;
  final double ingresosNetos;
  final double costoCombustible;
  final double costoPeajes;
  final double costoViaticos;
  final double costoComisiones;
  final double costoMantenimiento;
  final double otrosCostosDirectos;

  const RentabilidadItem({
    required this.clave,
    required this.ingresosNetos,
    required this.costoCombustible,
    required this.costoPeajes,
    required this.costoViaticos,
    required this.costoComisiones,
    required this.costoMantenimiento,
    required this.otrosCostosDirectos,
  });

  double get costosDirectosTotales =>
      costoCombustible +
      costoPeajes +
      costoViaticos +
      costoComisiones +
      costoMantenimiento +
      otrosCostosDirectos;

  double get margenNeto => ingresosNetos - costosDirectosTotales;

  double get margenPct =>
      ingresosNetos > 0 ? (margenNeto / ingresosNetos) * 100.0 : 0.0;
}

/// Consolidado de Rentabilidad Real por Patente y por Cliente (Fase 1C).
class ResumenRentabilidadReal {
  final List<RentabilidadItem> porPatente;
  final List<RentabilidadItem> porCliente;
  final double totalIngresosNetos;
  final double totalCostosDirectos;
  final double margenTotal;
  final double margenTotalPct;

  const ResumenRentabilidadReal({
    required this.porPatente,
    required this.porCliente,
    required this.totalIngresosNetos,
    required this.totalCostosDirectos,
    required this.margenTotal,
    required this.margenTotalPct,
  });
}

class _RentAcc {
  final String clave;
  double ingresosNetos = 0.0;
  double costoCombustible = 0.0;
  double costoPeajes = 0.0;
  double costoViaticos = 0.0;
  double costoComisiones = 0.0;
  double costoMantenimiento = 0.0;
  double otrosCostosDirectos = 0.0;

  _RentAcc(this.clave);

  RentabilidadItem toItem() => RentabilidadItem(
        clave: clave,
        ingresosNetos: ingresosNetos,
        costoCombustible: costoCombustible,
        costoPeajes: costoPeajes,
        costoViaticos: costoViaticos,
        costoComisiones: costoComisiones,
        costoMantenimiento: costoMantenimiento,
        otrosCostosDirectos: otrosCostosDirectos,
      );
}

