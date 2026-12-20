import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/core/utils/number_utils.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../data/repositories/cuenta_corriente_repository.dart';
import '../../domain/models/client_tariff_model.dart';
import '../../domain/models/cuenta_corriente_model.dart';
import '../../domain/services/cuenta_corriente_service.dart';
import '../providers/admin_provider.dart';

/// Vista Web "Cuenta Corriente por Mandante" (Fase 1 - Bloque 1A).
/// Consultas bajo demanda acotadas por `idEmpresa` + `clienteId` (Spark-First, sin listeners globales).
class CuentaCorrienteMandanteView extends ConsumerStatefulWidget {
  const CuentaCorrienteMandanteView({super.key});

  @override
  ConsumerState<CuentaCorrienteMandanteView> createState() =>
      _CuentaCorrienteMandanteViewState();
}

class _CuentaCorrienteMandanteViewState
    extends ConsumerState<CuentaCorrienteMandanteView> {
  String? _selectedClientId;
  bool _isLoading = false;
  String? _error;
  List<MovimientoCuentaCorriente> _movimientos = const [];
  Set<String> _periodosCerrados = const {};

  final _dateFmt = DateFormat('dd/MM/yyyy');

  Future<void> _loadMandanteData({
    required String idEmpresa,
    required String clienteId,
  }) async {
    if (idEmpresa.trim().isEmpty || clienteId.trim().isEmpty) return;
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final repo = ref.read(cuentaCorrienteRepositoryProvider);
      final results = await Future.wait([
        repo.fetchMovimientosMandante(
          idEmpresa: idEmpresa,
          clienteId: clienteId,
          limit: 200,
        ),
        repo.fetchPeriodosCerrados(idEmpresa),
      ]);
      if (!mounted) return;
      setState(() {
        _movimientos = results[0] as List<MovimientoCuentaCorriente>;
        _periodosCerrados = results[1] as Set<String>;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudo cargar la cuenta corriente: $e';
        _isLoading = false;
      });
    }
  }

  Future<void> _openRegisterModal({
    required String idEmpresa,
    required ClientTariffModel client,
    required String userUid,
  }) async {
    final folioCtrl = TextEditingController();
    final folioRefCtrl = TextEditingController();
    final refOpCtrl = TextEditingController();
    final netoCtrl = TextEditingController();
    final ivaCtrl = TextEditingController(text: '0');
    final totalCtrl = TextEditingController();
    final numOpCtrl = TextEditingController();
    final motivoCtrl = TextEditingController();

    String tipo = TipoMovimientoCuentaCorriente.facturaEmitida;
    DateTime fechaDoc = DateTime.now();
    DateTime? fechaVenc = client.plazoPagoDias != null && client.plazoPagoDias! > 0
        ? fechaDoc.add(Duration(days: client.plazoPagoDias!))
        : null;
    bool isSubmitting = false;
    String? formError;

    const selectableTipos = [
      TipoMovimientoCuentaCorriente.facturaEmitida,
      TipoMovimientoCuentaCorriente.notaCredito,
      TipoMovimientoCuentaCorriente.notaDebito,
      TipoMovimientoCuentaCorriente.abonoBancario,
      TipoMovimientoCuentaCorriente.descuentoComercial,
      TipoMovimientoCuentaCorriente.cesionFactoring,
    ];

    void syncFromNeto(String raw, StateSetter setDlgState) {
      final parsed = NumberUtils.parseClpInt(raw)?.toDouble() ?? 0.0;
      final calc = CuentaCorrienteService.calcularDesdeNeto(parsed);
      setDlgState(() {
        ivaCtrl.text = calc.iva.round().toString();
        totalCtrl.text = calc.total.round().toString();
      });
    }

    void syncFromBruto(String raw, StateSetter setDlgState) {
      final parsed = NumberUtils.parseClpInt(raw)?.toDouble() ?? 0.0;
      final calc = CuentaCorrienteService.calcularDesdeBruto(parsed);
      setDlgState(() {
        netoCtrl.text = calc.neto.round().toString();
        ivaCtrl.text = calc.iva.round().toString();
      });
    }

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final colors = ctx.heirlogColors;
          final periodo = CuentaCorrienteService.formatPeriodo(fechaDoc);
          final isClosedPeriod = _periodosCerrados.contains(periodo);

          return AlertDialog(
            backgroundColor: colors.cardBg,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Text(
              'Registrar Movimiento · ${client.razonSocial}',
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
            ),
            content: SizedBox(
              width: 520,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DropdownButtonFormField<String>(
                      initialValue: tipo,
                      dropdownColor: colors.cardBg,
                      style: TextStyle(color: colors.textPrimary, fontSize: 13),
                      decoration: InputDecoration(
                        labelText: 'Tipo de Movimiento',
                        labelStyle: TextStyle(color: colors.textSecondary),
                        filled: true,
                        fillColor: colors.inputFill,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      items: selectableTipos
                          .map((t) => DropdownMenuItem(
                                value: t,
                                child: Text(TipoMovimientoCuentaCorriente.label(t)),
                              ))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setDlgState(() => tipo = v);
                      },
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: folioCtrl,
                            style: TextStyle(color: colors.textPrimary, fontSize: 13),
                            decoration: InputDecoration(
                              labelText: 'Folio DTE / Documento',
                              hintText: 'Ej: 14137',
                              labelStyle: TextStyle(color: colors.textSecondary),
                              filled: true,
                              fillColor: colors.inputFill,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: folioRefCtrl,
                            style: TextStyle(color: colors.textPrimary, fontSize: 13),
                            decoration: InputDecoration(
                              labelText: tipo == TipoMovimientoCuentaCorriente.notaCredito
                                  ? 'Folio Factura Ref. *'
                                  : 'Folio Referencia (opc.)',
                              hintText: 'Ej: 14137',
                              labelStyle: TextStyle(color: colors.textSecondary),
                              filled: true,
                              fillColor: colors.inputFill,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: refOpCtrl,
                            style: TextStyle(color: colors.textPrimary, fontSize: 13),
                            decoration: InputDecoration(
                              labelText: 'Referencia LIQ / OT',
                              hintText: 'Ej: LIQ-042 / OT-889',
                              labelStyle: TextStyle(color: colors.textSecondary),
                              filled: true,
                              fillColor: colors.inputFill,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: numOpCtrl,
                            style: TextStyle(color: colors.textPrimary, fontSize: 13),
                            decoration: InputDecoration(
                              labelText: 'N° Operación Bancaria',
                              hintText: 'Opcional',
                              labelStyle: TextStyle(color: colors.textSecondary),
                              filled: true,
                              fillColor: colors.inputFill,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: netoCtrl,
                            keyboardType: TextInputType.number,
                            style: TextStyle(color: colors.textPrimary, fontSize: 13),
                            decoration: InputDecoration(
                              labelText: 'Monto Neto (\$)',
                              labelStyle: TextStyle(color: colors.textSecondary),
                              filled: true,
                              fillColor: colors.inputFill,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            onChanged: (v) => syncFromNeto(v, setDlgState),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: ivaCtrl,
                            readOnly: true,
                            style: TextStyle(color: colors.textSecondary, fontSize: 13),
                            decoration: InputDecoration(
                              labelText: 'IVA 19% (\$)',
                              labelStyle: TextStyle(color: colors.textSecondary),
                              filled: true,
                              fillColor: colors.surfaceElevated,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: totalCtrl,
                            keyboardType: TextInputType.number,
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                            decoration: InputDecoration(
                              labelText: 'Total Bruto (\$)',
                              labelStyle: TextStyle(color: colors.textSecondary),
                              filled: true,
                              fillColor: colors.inputFill,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            onChanged: (v) => syncFromBruto(v, setDlgState),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              final picked = await showDatePicker(
                                context: ctx,
                                initialDate: fechaDoc,
                                firstDate: DateTime(2020),
                                lastDate: DateTime(2035),
                              );
                              if (picked != null) {
                                setDlgState(() {
                                  fechaDoc = picked;
                                  if (client.plazoPagoDias != null && client.plazoPagoDias! > 0) {
                                    fechaVenc = picked.add(Duration(days: client.plazoPagoDias!));
                                  }
                                });
                              }
                            },
                            icon: const Icon(Icons.calendar_today_outlined, size: 15),
                            label: Text('Fecha Doc: ${_dateFmt.format(fechaDoc)}'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              final picked = await showDatePicker(
                                context: ctx,
                                initialDate: fechaVenc ?? fechaDoc,
                                firstDate: DateTime(2020),
                                lastDate: DateTime(2035),
                              );
                              if (picked != null) {
                                setDlgState(() => fechaVenc = picked);
                              }
                            },
                            icon: const Icon(Icons.event_available_outlined, size: 15),
                            label: Text(
                              fechaVenc != null
                                  ? 'Vence: ${_dateFmt.format(fechaVenc!)}'
                                  : 'Vencimiento (opc.)',
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: motivoCtrl,
                      maxLines: 2,
                      style: TextStyle(color: colors.textPrimary, fontSize: 13),
                      decoration: InputDecoration(
                        labelText: tipo == TipoMovimientoCuentaCorriente.descuentoComercial
                            ? 'Motivo del Descuento *'
                            : 'Observación / Motivo (opc.)',
                        labelStyle: TextStyle(color: colors.textSecondary),
                        filled: true,
                        fillColor: colors.inputFill,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                    if (isClosedPeriod) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: colors.dangerSoft,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: colors.danger.withValues(alpha: 0.5)),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.lock_outline, color: colors.danger, size: 18),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'El período $periodo está en PERIODO_CERRADO y no admite nuevos movimientos.',
                                style: TextStyle(
                                  color: colors.danger,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (formError != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        formError!,
                        style: TextStyle(
                          color: colors.danger,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: isSubmitting ? null : () => Navigator.pop(ctx, false),
                child: Text('Cancelar', style: TextStyle(color: colors.textSecondary)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.accent,
                  foregroundColor: colors.onAccent,
                ),
                onPressed: (isSubmitting || isClosedPeriod)
                    ? null
                    : () async {
                        final neto = NumberUtils.parseClpInt(netoCtrl.text)?.toDouble() ?? 0.0;
                        final iva = NumberUtils.parseClpInt(ivaCtrl.text)?.toDouble() ?? 0.0;
                        final total = NumberUtils.parseClpInt(totalCtrl.text)?.toDouble() ?? 0.0;
                        final estadoInicial = tipo == TipoMovimientoCuentaCorriente.cesionFactoring
                            ? EstadoDocumentoCuentaCorriente.cedidaFactoring
                            : EstadoDocumentoCuentaCorriente.pendiente;

                        final mov = MovimientoCuentaCorriente(
                          id: const Uuid().v4(),
                          idEmpresa: idEmpresa,
                          clienteId: client.id,
                          clienteNombre: client.razonSocial,
                          tipoMovimiento: tipo,
                          folioDte: folioCtrl.text.trim(),
                          folioReferencia: folioRefCtrl.text.trim().isEmpty
                              ? null
                              : folioRefCtrl.text.trim(),
                          referenciaOperativa: refOpCtrl.text.trim().isEmpty
                              ? null
                              : refOpCtrl.text.trim(),
                          montoNeto: neto,
                          montoIva: iva,
                          montoTotal: total,
                          fechaDocumento: fechaDoc,
                          fechaVencimiento: fechaVenc,
                          numeroOperacion: numOpCtrl.text.trim().isEmpty
                              ? null
                              : numOpCtrl.text.trim(),
                          motivo: motivoCtrl.text.trim().isEmpty ? null : motivoCtrl.text.trim(),
                          periodoContable: periodo,
                          estadoDocumento: estadoInicial,
                          creadoPor: userUid,
                          creadoAt: DateTime.now(),
                        );

                        setDlgState(() {
                          isSubmitting = true;
                          formError = null;
                        });
                        try {
                          await ref.read(cuentaCorrienteRepositoryProvider).registrarMovimiento(mov);
                          if (ctx.mounted) Navigator.pop(ctx, true);
                        } catch (e) {
                          setDlgState(() {
                            isSubmitting = false;
                            formError = e.toString();
                          });
                        }
                      },
                child: isSubmitting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Registrar Movimiento', style: TextStyle(fontWeight: FontWeight.w800)),
              ),
            ],
          );
        },
      ),
    );

    folioCtrl.dispose();
    folioRefCtrl.dispose();
    refOpCtrl.dispose();
    netoCtrl.dispose();
    ivaCtrl.dispose();
    totalCtrl.dispose();
    numOpCtrl.dispose();
    motivoCtrl.dispose();

    if (saved == true && mounted) {
      await _loadMandanteData(idEmpresa: idEmpresa, clienteId: client.id);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Movimiento registrado en Cuenta Corriente.'),
            backgroundColor: context.heirlogColors.success,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.heirlogColors;
    final userProfile = ref.watch(currentUserProfileProvider).value;
    final idEmpresa = (userProfile?.idEmpresa ?? '').trim();
    final clientsAsync = ref.watch(companyClientsProvider(idEmpresa));

    return clientsAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(
        child: Text('Error cargando mandantes: $e', style: TextStyle(color: colors.danger)),
      ),
      data: (clients) {
        if (clients.isEmpty) {
          return Center(
            child: Text(
              'Aún no hay mandantes registrados en Clientes & Tarifario.',
              style: TextStyle(color: colors.textSecondary, fontSize: 14),
            ),
          );
        }

        final selectedClient = clients.firstWhere(
          (c) => c.id == _selectedClientId,
          orElse: () => clients.first,
        );

        if (_selectedClientId != selectedClient.id) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            setState(() => _selectedClientId = selectedClient.id);
            _loadMandanteData(idEmpresa: idEmpresa, clienteId: selectedClient.id);
          });
        }

        final resumen = CuentaCorrienteService.calcularResumenMandante(
          _movimientos,
          clienteId: selectedClient.id,
          clienteNombre: selectedClient.razonSocial,
        );

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Barra superior: Selector de Mandante + Botones
            Wrap(
              spacing: 12,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 320,
                  child: DropdownButtonFormField<String>(
                    initialValue: selectedClient.id,
                    dropdownColor: colors.cardBg,
                    style: TextStyle(color: colors.textPrimary, fontSize: 13.5),
                    decoration: InputDecoration(
                      labelText: 'Mandante',
                      labelStyle: TextStyle(color: colors.textSecondary),
                      filled: true,
                      fillColor: colors.inputFill,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: colors.border),
                      ),
                    ),
                    items: clients
                        .map((c) => DropdownMenuItem(
                              value: c.id,
                              child: Text(
                                c.plazoPagoDias != null
                                    ? '${c.razonSocial} (${c.plazoPagoDias}d)'
                                    : c.razonSocial,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ))
                        .toList(),
                    onChanged: (val) {
                      if (val == null) return;
                      setState(() => _selectedClientId = val);
                      _loadMandanteData(idEmpresa: idEmpresa, clienteId: val);
                    },
                  ),
                ),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: colors.accent,
                    foregroundColor: colors.onAccent,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: () => _openRegisterModal(
                    idEmpresa: idEmpresa,
                    client: selectedClient,
                    userUid: userProfile?.uid ?? '',
                  ),
                  icon: const Icon(Icons.add_circle_outline, size: 18),
                  label: const Text('Registrar Movimiento', style: TextStyle(fontWeight: FontWeight.w800)),
                ),
                OutlinedButton.icon(
                  onPressed: _isLoading
                      ? null
                      : () => _loadMandanteData(
                            idEmpresa: idEmpresa,
                            clienteId: selectedClient.id,
                          ),
                  icon: const Icon(Icons.refresh, size: 17),
                  label: const Text('Actualizar'),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // 3 Tarjetas KPI
            LayoutBuilder(
              builder: (context, constraints) {
                final isCompact = constraints.maxWidth < 760;
                final cards = [
                  _buildKpiCard(
                    colors,
                    title: 'Por Cobrar Bruto',
                    amount: resumen.saldoPorCobrarBruto,
                    subtitle: 'Facturado bruto: ${NumberUtils.formatClp(resumen.totalFacturadoBruto.round())}',
                    accent: colors.info,
                    bg: colors.infoSoft,
                    icon: Icons.receipt_long_outlined,
                  ),
                  _buildKpiCard(
                    colors,
                    title: 'Saldo a Favor Mandante (NC)',
                    amount: resumen.saldoFavorMandante,
                    subtitle: resumen.creditosAbiertosNc.isEmpty
                        ? 'Sin créditos abiertos por NC'
                        : '${resumen.creditosAbiertosNc.length} NC abierta(s) por compensar',
                    accent: resumen.saldoFavorMandante > 0 ? colors.warning : colors.textMuted,
                    bg: resumen.saldoFavorMandante > 0 ? colors.warningSoft : colors.surfaceElevated,
                    icon: Icons.account_balance_wallet_outlined,
                  ),
                  _buildKpiCard(
                    colors,
                    title: 'Saldo Neto Real',
                    amount: resumen.saldoNetoPorCobrar,
                    subtitle: 'Por cobrar bruto menos créditos NC',
                    accent: resumen.saldoNetoPorCobrar >= 0 ? colors.success : colors.warning,
                    bg: resumen.saldoNetoPorCobrar >= 0 ? colors.successSoft : colors.warningSoft,
                    icon: Icons.balance_outlined,
                  ),
                ];

                if (isCompact) {
                  return Column(
                    children: cards
                        .map((c) => Padding(padding: const EdgeInsets.only(bottom: 10), child: c))
                        .toList(),
                  );
                }
                return Row(
                  children: [
                    Expanded(child: cards[0]),
                    const SizedBox(width: 12),
                    Expanded(child: cards[1]),
                    const SizedBox(width: 12),
                    Expanded(child: cards[2]),
                  ],
                );
              },
            ),

            // Banner de alerta preventiva cuando existan NC abiertas sobre facturas pagadas
            if (resumen.tieneAlertaCompensacion) ...[
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: colors.warningSoft,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: colors.warning.withValues(alpha: 0.6), width: 1.2),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.warning_amber_rounded, color: colors.warning, size: 20),
                        const SizedBox(width: 8),
                        Text(
                          'Alerta Preventiva de Compensación (NC sobre Factura Pagada)',
                          style: TextStyle(
                            color: colors.warning,
                            fontWeight: FontWeight.w800,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ...resumen.alertasCompensacionPendiente.map(
                      (msg) => Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          '• $msg',
                          style: TextStyle(color: colors.textPrimary, fontSize: 12.5),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: colors.danger, fontSize: 12.5)),
            ],

            const SizedBox(height: 16),

            // Tabla de movimientos (Neto, IVA 19%, Total Bruto, Ref LIQ/OT, Folio, Estado)
            Expanded(
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: colors.cardBg,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: colors.border),
                ),
                child: _isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : _movimientos.isEmpty
                        ? Center(
                            child: Text(
                              'Sin movimientos registrados para ${selectedClient.razonSocial}.',
                              style: TextStyle(color: colors.textSecondary, fontSize: 13.5),
                            ),
                          )
                        : SingleChildScrollView(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: DataTable(
                                headingRowColor: WidgetStateProperty.all(colors.surfaceElevated),
                                columns: [
                                  DataColumn(label: Text('Fecha / Per.', style: TextStyle(color: colors.textSecondary, fontWeight: FontWeight.bold))),
                                  DataColumn(label: Text('Tipo', style: TextStyle(color: colors.textSecondary, fontWeight: FontWeight.bold))),
                                  DataColumn(label: Text('Folio DTE', style: TextStyle(color: colors.textSecondary, fontWeight: FontWeight.bold))),
                                  DataColumn(label: Text('Ref. LIQ/OT', style: TextStyle(color: colors.textSecondary, fontWeight: FontWeight.bold))),
                                  DataColumn(numeric: true, label: Text('Neto', style: TextStyle(color: colors.textSecondary, fontWeight: FontWeight.bold))),
                                  DataColumn(numeric: true, label: Text('IVA 19%', style: TextStyle(color: colors.textSecondary, fontWeight: FontWeight.bold))),
                                  DataColumn(numeric: true, label: Text('Total Bruto', style: TextStyle(color: colors.textSecondary, fontWeight: FontWeight.bold))),
                                  DataColumn(label: Text('Estado', style: TextStyle(color: colors.textSecondary, fontWeight: FontWeight.bold))),
                                ],
                                rows: _movimientos.map((m) {
                                  final folioText = m.folioReferencia != null
                                      ? '#${m.folioDte} (Ref #${m.folioReferencia})'
                                      : (m.folioDte.isNotEmpty ? '#${m.folioDte}' : '—');
                                  return DataRow(
                                    cells: [
                                      DataCell(
                                        Text(
                                          '${_dateFmt.format(m.fechaDocumento)} · ${m.periodoContable}',
                                          style: TextStyle(color: colors.textPrimary, fontSize: 12),
                                        ),
                                      ),
                                      DataCell(
                                        Text(
                                          TipoMovimientoCuentaCorriente.label(m.tipoMovimiento),
                                          style: TextStyle(
                                            color: colors.textPrimary,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      DataCell(Text(folioText, style: TextStyle(color: colors.textPrimary, fontSize: 12))),
                                      DataCell(Text(m.referenciaOperativa ?? '—', style: TextStyle(color: colors.textSecondary, fontSize: 12))),
                                      DataCell(Text(NumberUtils.formatClp(m.montoNeto.round()), style: TextStyle(color: colors.textPrimary, fontSize: 12))),
                                      DataCell(Text(NumberUtils.formatClp(m.montoIva.round()), style: TextStyle(color: colors.textSecondary, fontSize: 12))),
                                      DataCell(
                                        Text(
                                          NumberUtils.formatClp(m.montoTotal.round()),
                                          style: TextStyle(
                                            color: colors.textPrimary,
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                      DataCell(_buildEstadoBadge(colors, m.estadoDocumento)),
                                    ],
                                  );
                                }).toList(),
                              ),
                            ),
                          ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildKpiCard(
    HeirlogColors colors, {
    required String title,
    required double amount,
    required String subtitle,
    required Color accent,
    required Color bg,
    required IconData icon,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10)),
            child: Icon(icon, color: accent, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  NumberUtils.formatClp(amount.round()),
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 19,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(color: colors.textMuted, fontSize: 11),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEstadoBadge(HeirlogColors colors, String estado) {
    late final Color fg;
    late final Color bg;
    switch (estado) {
      case EstadoDocumentoCuentaCorriente.pagada:
      case EstadoDocumentoCuentaCorriente.pagadaConCompensacionNc:
        fg = colors.success;
        bg = colors.successSoft;
        break;
      case EstadoDocumentoCuentaCorriente.pagoParcialEnDisputa:
        fg = colors.danger;
        bg = colors.dangerSoft;
        break;
      case EstadoDocumentoCuentaCorriente.reversadaNc:
      case EstadoDocumentoCuentaCorriente.cedidaFactoring:
        fg = colors.info;
        bg = colors.infoSoft;
        break;
      default:
        fg = colors.warning;
        bg = colors.warningSoft;
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8)),
      child: Text(
        EstadoDocumentoCuentaCorriente.label(estado),
        style: TextStyle(color: fg, fontSize: 11, fontWeight: FontWeight.w700),
      ),
    );
  }
}

