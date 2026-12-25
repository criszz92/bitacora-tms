import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import '../providers/admin_provider.dart';
import '../../domain/models/liquidacion_model.dart';
import '../../domain/services/payment_duplicate_checker.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/core/utils/number_utils.dart';
import 'package:bitacora/core/utils/pdf_generator.dart';
import 'admin_responsive_header.dart';
import 'payment_tray_filter_bar.dart';
import 'registrar_pago_modal.dart';

class LiquidacionesAdminView extends ConsumerStatefulWidget {
  const LiquidacionesAdminView({super.key});

  @override
  ConsumerState<LiquidacionesAdminView> createState() => _LiquidacionesAdminViewState();
}

class _LiquidacionesAdminViewState extends ConsumerState<LiquidacionesAdminView> {
  final _facturaController = TextEditingController();
  final _ncController = TextEditingController();
  final _motivoAnulacionController = TextEditingController();
  bool _isSubmitting = false;
  PaymentTrayStatusFilter _statusFilter = PaymentTrayStatusFilter.todos;
  String _searchQuery = '';

  @override
  void dispose() {
    _facturaController.dispose();
    _ncController.dispose();
    _motivoAnulacionController.dispose();
    super.dispose();
  }

  String _formatSignedClp(double value) {
    final rounded = value.round();
    if (rounded == 0) return '\$0';
    if (rounded > 0) return '+${NumberUtils.formatClp(rounded)}';
    return NumberUtils.formatClp(rounded);
  }

  Future<void> _vincularFactura(LiquidacionModel liq) async {
    if (_isSubmitting) return;
    _facturaController.clear();
    String? errorMsg;

    final nroFactura = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          backgroundColor: context.palette.bgSurfaceElevated,
          title: Text('Vincular Factura SII', style: TextStyle(color: context.palette.textPrimary)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Ingresa el folio numérico de la Factura Electrónica SII para esta liquidación.',
                style: TextStyle(color: Colors.grey, fontSize: 13),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _facturaController,
                keyboardType: TextInputType.number,
                autofocus: true,
                style: TextStyle(color: context.palette.textPrimary),
                decoration: InputDecoration(
                  labelText: 'N° Factura SII',
                  hintText: 'Ej: 14137',
                  errorText: errorMsg,
                  labelStyle: const TextStyle(color: Colors.grey),
                  filled: true,
                  fillColor: context.palette.bgSurfaceElevated,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                ),
                onChanged: (_) {
                  if (errorMsg != null) setDlgState(() => errorMsg = null);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancelar', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFE0E0E0)),
              onPressed: () {
                final parsed = NumberUtils.parseClpInt(_facturaController.text);
                if (parsed == null || parsed <= 0) {
                  setDlgState(() => errorMsg = 'Ingresa un número de factura válido (> 0)');
                  return;
                }
                Navigator.pop(ctx, parsed.toString());
              },
              child: const Text('Vincular', style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );

    if (nroFactura == null || nroFactura.isEmpty || !mounted) return;
    setState(() => _isSubmitting = true);
    try {
      final user = ref.read(currentUserProfileProvider).value;
      await ref.read(adminRepositoryProvider).linkFactura(
            liq.id,
            nroFactura,
            liq.tripIds,
            adminUid: user?.uid,
            adminNombre: user?.nombre,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Factura SII N° $nroFactura vinculada correctamente'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error al vincular factura: $e'), backgroundColor: Colors.red),
      );
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Future<void> _marcarPagada(LiquidacionModel liq) async {
    if (_isSubmitting) return;
    final user = ref.read(currentUserProfileProvider).value;
    final store = ref.read(adminSessionStoreProvider);

    final result = await RegistrarPagoModal.show(
      context: context,
      title: 'Registrar Pago de Liquidación',
      subtitle:
          '${liq.displayFolio}${liq.nroFactura != null ? ' · Factura SII N° ${liq.nroFactura}' : ''} · ${liq.viajesCount} viajes',
      beneficiaryLabel: (liq.referencia != null && liq.referencia!.trim().isNotEmpty)
          ? liq.referencia!.trim()
          : liq.displayFolio,
      amount: liq.effectiveMontoBruto,
      actorUid: user?.uid ?? 'admin',
      onCheckDuplicate: (banco, numeroOp) async => PaymentDuplicateChecker.findDuplicates(
        idEmpresa: liq.idEmpresa,
        bancoOrigen: banco,
        numeroOperacion: numeroOp,
        viaticos: store.cachedSessionViaticos,
        expenses: store.cachedSessionExpenses,
        liquidaciones: store.cachedSessionLiquidaciones,
        cuentasPorPagar: store.cachedSessionCuentasPorPagar,
        excludeDocId: liq.id,
      ),
    );

    if (result == null || !mounted) return;
    setState(() => _isSubmitting = true);
    try {
      await ref.read(adminRepositoryProvider).markLiquidacionPaid(
            liq.id,
            liq.tripIds,
            fechaPago: result.payment.fechaPago,
            adminUid: user?.uid,
            adminNombre: user?.nombre,
            payment: result.payment,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Liquidación ${liq.displayFolio} pagada (${result.payment.compactSummaryLine()}).',
          ),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error al registrar pago: $e'), backgroundColor: Colors.red),
      );
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Future<void> _anularLiquidacion(LiquidacionModel liq) async {
    if (_isSubmitting || liq.isPagada || liq.isAnulada) return;
    final bool requiresNc = liq.isFacturada;
    _ncController.clear();
    _motivoAnulacionController.clear();
    String? errorMsg;

    final result = await showDialog<({String motivo, String? folioNc})>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          backgroundColor: context.palette.bgSurfaceElevated,
          title: Text(
            requiresNc ? 'Anular con Nota de Crédito (DTE 61)' : 'Anular Liquidación Pendiente',
            style: TextStyle(color: context.palette.textPrimary),
          ),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  requiresNc
                      ? 'Esta liquidación ya tiene Factura SII N° ${liq.nroFactura ?? '-'}. Conforme al Art. 57 D.L. 825, '
                          'no puede eliminarse: debe anularse registrando el folio de Nota de Crédito Electrónica (DTE 61) y motivo. '
                          'Los viajes volverán a estado Finalizado conservando su odómetro aplicado.'
                      : 'La liquidación quedará registrada como Anulada en auditoría y sus viajes volverán a estado Finalizado '
                          'disponibles para volver a conciliar.',
                  style: const TextStyle(color: Colors.grey, fontSize: 12.5),
                ),
                const SizedBox(height: 14),
                if (requiresNc) ...[
                  TextField(
                    controller: _ncController,
                    keyboardType: TextInputType.number,
                    style: TextStyle(color: context.palette.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'Folio Nota de Crédito SII (DTE 61) *',
                      hintText: 'Ej: 325',
                      labelStyle: const TextStyle(color: Colors.grey),
                      filled: true,
                      fillColor: context.palette.bgSurfaceElevated,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    onChanged: (_) {
                      if (errorMsg != null) setDlgState(() => errorMsg = null);
                    },
                  ),
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: _motivoAnulacionController,
                  maxLines: 2,
                  style: TextStyle(color: context.palette.textPrimary),
                  decoration: InputDecoration(
                    labelText: 'Motivo de anulación (mín. 5 caracteres) *',
                    hintText: 'Ej: Error de tarifa en proforma Ziyu / reemplazo de folio',
                    errorText: errorMsg,
                    labelStyle: const TextStyle(color: Colors.grey),
                    filled: true,
                    fillColor: context.palette.bgSurfaceElevated,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  onChanged: (_) {
                    if (errorMsg != null) setDlgState(() => errorMsg = null);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancelar', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent, foregroundColor: Colors.white),
              onPressed: () {
                final motivo = _motivoAnulacionController.text.trim();
                if (motivo.length < 5) {
                  setDlgState(() => errorMsg = 'Ingresa un motivo de al menos 5 caracteres');
                  return;
                }
                String? folioNc;
                if (requiresNc) {
                  final parsedNc = NumberUtils.parseClpInt(_ncController.text);
                  if (parsedNc == null || parsedNc <= 0) {
                    setDlgState(() => errorMsg = 'Ingresa un Folio de Nota de Crédito válido (> 0)');
                    return;
                  }
                  folioNc = parsedNc.toString();
                }
                Navigator.pop(ctx, (motivo: motivo, folioNc: folioNc));
              },
              child: Text(
                requiresNc ? 'Anular con NC' : 'Confirmar Anulación',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      ),
    );

    if (result == null || !mounted) return;
    setState(() => _isSubmitting = true);
    try {
      final user = ref.read(currentUserProfileProvider).value;
      await ref.read(adminRepositoryProvider).anularLiquidacion(
            liqId: liq.id,
            motivo: result.motivo,
            folioNotaCredito: result.folioNc,
            adminUid: user?.uid ?? 'admin',
            adminNombre: user?.nombre,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            requiresNc
                ? 'Liquidación anulada con Nota de Crédito N° ${result.folioNc}. Viajes revertidos a Finalizado.'
                : 'Liquidación anulada correctamente. Viajes revertidos a Finalizado.',
          ),
          backgroundColor: Colors.orange,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error al anular liquidación: $e'), backgroundColor: Colors.red),
      );
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Future<void> _exportarPdf(LiquidacionModel liq) async {
    if (_isSubmitting) return;
    setState(() => _isSubmitting = true);
    try {
      final config = ref.read(companyConfigProvider).value;
      final company = ref.read(currentCompanyProvider).value;
      final bytes = await PdfGenerator.generateLiquidacionPdf(
        liquidacion: liq,
        config: config,
        company: company,
      );
      await Printing.sharePdf(
        bytes: bytes,
        filename: '${liq.displayFolio.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')}.pdf',
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error generando PDF: $e'), backgroundColor: Colors.red),
      );
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.all(40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AdminResponsiveHeader(
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Liquidaciones Ziyu',
                  style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: context.palette.textPrimary),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Gestiona la facturación y cobranza de los viajes conciliados.',
                  style: TextStyle(color: Colors.grey, fontSize: 13),
                ),
                const SizedBox(height: 8),
                Consumer(
                  builder: (context, ref, _) {
                    final liqs = ref.watch(liquidacionesProvider).value ?? [];
                    return Text(
                      'Liquidaciones detectadas: ${liqs.length}',
                      style: TextStyle(color: context.palette.textMuted, fontSize: 10),
                    );
                  },
                ),
              ],
            ),
            actions: [
              _buildMonthSelector(ref),
              _buildVehicleSelector(ref),
            ],
          ),
          const SizedBox(height: 32),

          Expanded(
            child: ref.watch(liquidacionesProvider).when(
              loading: () => const Center(child: CircularProgressIndicator(color: Color(0xFFE0E0E0))),
              error: (e, s) => Center(child: Text('Error: $e', style: const TextStyle(color: Colors.red))),
              data: (liquidaciones) {
                if (liquidaciones.isEmpty) {
                  return const Center(child: Text('No hay liquidaciones generadas aún.', style: TextStyle(color: Colors.grey)));
                }

                final q = _searchQuery.trim().toLowerCase();
                final searched = liquidaciones.where((liq) {
                  if (q.isEmpty) return true;
                  final haystack = [
                    liq.displayFolio,
                    liq.referencia ?? '',
                    liq.nroFactura ?? '',
                    liq.payment?.numeroOperacion ?? '',
                    liq.payment?.bancoOrigen ?? '',
                    liq.payment?.observacionPago ?? '',
                  ].join(' ').toLowerCase();
                  return haystack.contains(q);
                }).toList();

                final pendientesList =
                    searched.where((l) => l.isPendiente || l.isFacturada).toList();
                final pagadasList = searched.where((l) => l.isPagada).toList();
                final visible = switch (_statusFilter) {
                  PaymentTrayStatusFilter.pendientes => pendientesList,
                  PaymentTrayStatusFilter.pagados => pagadasList,
                  PaymentTrayStatusFilter.todos => searched,
                };

                final totalPorPagar = pendientesList.fold<double>(
                  0.0,
                  (sum, l) => sum + l.effectiveMontoBruto,
                );
                final totalPagado = pagadasList.fold<double>(
                  0.0,
                  (sum, l) => sum + l.effectiveMontoBruto,
                );

                return Column(
                  children: [
                    PaymentTrayFilterBar(
                      selectedStatus: _statusFilter,
                      onStatusChanged: (s) => setState(() => _statusFilter = s),
                      pendingCount: pendientesList.length,
                      paidCount: pagadasList.length,
                      totalCount: searched.length,
                      totalPorPagar: totalPorPagar,
                      totalPagadoEnFiltro: totalPagado,
                      searchQuery: _searchQuery,
                      onSearchChanged: (v) => setState(() => _searchQuery = v),
                      searchHint: 'Buscar folio, referencia, N° factura o N° de operación...',
                      showDateFilter: false,
                    ),
                    const SizedBox(height: 16),
                    Expanded(
                      child: visible.isEmpty
                          ? const Center(
                              child: Text(
                                'Sin liquidaciones que coincidan con el filtro aplicado.',
                                style: TextStyle(color: Colors.grey),
                              ),
                            )
                          : ListView.builder(
                              itemCount: visible.length,
                              itemBuilder: (ctx, i) {
                                final liq = visible[i];
                                return InkWell(
                                  onTap: () => _showLiquidacionDetail(liq),
                                  borderRadius: BorderRadius.circular(16),
                                  child: _buildLiqCard(liq),
                                );
                              },
                            ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMonthSelector(WidgetRef ref) {
    final currentMonth = ref.watch(selectedMonthProvider);
    final normalizedSelected = DateTime(currentMonth.year, currentMonth.month, 1);
    final now = DateTime.now();
    // CNT-028: Soportar cualquier mes histórico (24 meses + inclusión garantizada del mes activo para evitar AssertionError)
    final months = <DateTime>[
      for (int i = 0; i < 24; i++) DateTime(now.year, now.month - i, 1),
    ];
    if (!months.any((m) => m.year == normalizedSelected.year && m.month == normalizedSelected.month)) {
      months.add(normalizedSelected);
      months.sort((a, b) => b.compareTo(a));
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: context.palette.bgSurface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: context.palette.borderSubtle),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<DateTime>(
          value: normalizedSelected,
          dropdownColor: context.palette.bgSurfaceElevated,
          icon: const Icon(Icons.calendar_month, color: Colors.grey, size: 18),
          items: months.map((date) {
            final dateStr = '${date.month.toString().padLeft(2, '0')}/${date.year}';
            return DropdownMenuItem<DateTime>(
              value: date,
              child: Text(dateStr, style: TextStyle(color: context.palette.textPrimary, fontSize: 13)),
            );
          }).toList(),
          onChanged: (val) {
            if (val != null) ref.read(selectedMonthProvider.notifier).setMonth(val);
          },
        ),
      ),
    );
  }

  Widget _buildVehicleSelector(WidgetRef ref) {
    final vehiclesAsync = ref.watch(adminVehiclesProvider);
    final selectedVehicleId = ref.watch(selectedVehicleProvider);
    final vehicles = (vehiclesAsync.value ?? []).where((v) => v.isTractocamion).toList();
    // CNT-028: Evitar AssertionError si selectedVehicleId ya no está presente en items
    final safeValue = (selectedVehicleId != null && vehicles.any((v) => v.id == selectedVehicleId))
        ? selectedVehicleId
        : null;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.orange.withValues(alpha: 0.5), width: 1.5),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String?>(
          value: safeValue,
          dropdownColor: context.palette.bgSurfaceElevated,
          icon: Padding(
            padding: const EdgeInsets.only(left: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.local_shipping, color: Colors.orange, size: 18),
                const SizedBox(width: 4),
                Icon(Icons.keyboard_arrow_down_rounded, color: context.palette.textSecondary, size: 18),
              ],
            ),
          ),
          hint: Text('Toda la Flota', style: TextStyle(color: context.palette.textPrimary, fontSize: 13)),
          items: [
            DropdownMenuItem(value: null, child: Text('Toda la Flota', style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold))),
            ...vehicles.map((v) => DropdownMenuItem(
              value: v.id,
              child: Text(v.patente, style: TextStyle(color: context.palette.textPrimary)),
            )),
          ],
          onChanged: (val) => ref.read(selectedVehicleProvider.notifier).setVehicle(val),
        ),
      ),
    );
  }

  void _showLiquidacionDetail(LiquidacionModel liq) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.palette.bgSurfaceElevated,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                'Auditoría ${liq.displayFolio}${liq.referencia != null ? ' · ${liq.referencia}' : ''}',
                style: TextStyle(color: context.palette.textPrimary),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            IconButton(
              tooltip: 'Descargar PDF',
              onPressed: _isSubmitting ? null : () => _exportarPdf(liq),
              icon: Icon(Icons.picture_as_pdf_outlined, color: context.palette.infoText),
            ),
            IconButton(onPressed: () => Navigator.pop(ctx), icon: const Icon(Icons.close, color: Colors.grey)),
          ],
        ),
        content: SizedBox(
          width: MediaQuery.of(context).size.width * 0.85,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Resumen Neto + IVA = Total Bruto
              Container(
                padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 16),
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: context.palette.bgSurface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: context.palette.borderSubtle),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    Text(
                      'Neto: ${NumberUtils.formatClp(liq.effectiveMontoNeto)}',
                      style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.w600, fontSize: 13),
                    ),
                    Text(
                      'IVA (${(liq.effectiveTasaIva * 100).toStringAsFixed(0)}%): ${NumberUtils.formatClp(liq.effectiveMontoIva)}',
                      style: TextStyle(color: context.palette.textSecondary, fontWeight: FontWeight.w600, fontSize: 13),
                    ),
                    Text(
                      'Total Bruto: ${NumberUtils.formatClp(liq.effectiveMontoBruto)}',
                      style: TextStyle(color: context.palette.successText, fontWeight: FontWeight.bold, fontSize: 14),
                    ),
                  ],
                ),
              ),
              // Encabezados de la pantalla dividida
              Container(
                padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
                decoration: BoxDecoration(color: context.palette.borderSubtle.withValues(alpha: 0.45), borderRadius: BorderRadius.circular(8)),
                child: Row(
                  children: [
                    const Expanded(flex: 2, child: Text('IDENTIFICACIÓN (OS/CNTR)', style: TextStyle(color: Colors.grey, fontWeight: FontWeight.bold, fontSize: 11))),
                    const Expanded(flex: 2, child: Text('VALOR ZIYU (NETO)', style: TextStyle(color: Colors.orange, fontWeight: FontWeight.bold, fontSize: 11))),
                    Expanded(flex: 2, child: Text('VALOR BITÁCORA (NETO)', style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 11))),
                    const Expanded(flex: 1, child: Text('DIF. (ZIYU - BIT.)', style: TextStyle(color: Colors.grey, fontWeight: FontWeight.bold, fontSize: 11))),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              if (liq.detalleCruce == null || liq.detalleCruce!.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(40.0),
                  child: Text('Esta liquidación no tiene detalle de auditoría (generada antes de la actualización).', style: TextStyle(color: Colors.grey)),
                )
              else
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: liq.detalleCruce!.length,
                    itemBuilder: (context, index) {
                      final item = liq.detalleCruce![index];
                      final ziyuVal = (item['ziyuValue'] as num?)?.toDouble() ?? 0.0;
                      final bitVal = (item['bitacoraValue'] as num?)?.toDouble() ?? 0.0;
                      // CNT-028: Convención diferencia = ziyu - bitacora (negativo = Ziyu paga menos = rojo)
                      final diff = (item['diferencia'] as num?)?.toDouble() ?? (ziyuVal - bitVal);

                      return Container(
                        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
                        decoration: BoxDecoration(
                          border: Border(bottom: BorderSide(color: context.palette.borderSubtle.withValues(alpha: 0.45))),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              flex: 2,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text((item['os'] ?? 'Sin OS').toString(), style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 13)),
                                  if (item['contenedor'] != null)
                                    Text(item['contenedor'].toString(), style: const TextStyle(color: Colors.grey, fontSize: 10)),
                                ],
                              ),
                            ),
                            Expanded(flex: 2, child: Text(NumberUtils.formatClp(ziyuVal), style: const TextStyle(color: Colors.orange, fontWeight: FontWeight.bold))),
                            Expanded(flex: 2, child: Text(NumberUtils.formatClp(bitVal), style: TextStyle(color: context.palette.textPrimary))),
                            Expanded(
                              flex: 1,
                              child: Text(
                                _formatSignedClp(diff),
                                style: TextStyle(
                                  color: diff == 0
                                      ? Colors.grey
                                      : (diff > 0 ? context.palette.successText : context.palette.dangerText),
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLiqCard(LiquidacionModel liq) {
    Color statusColor;
    IconData statusIcon;
    String statusText;

    switch (liq.estado) {
      case LiquidacionModel.estadoFacturada:
        statusColor = context.palette.infoText;
        statusIcon = Icons.receipt_long;
        statusText = 'FACTURADA';
        break;
      case LiquidacionModel.estadoPagada:
        statusColor = context.palette.successText;
        statusIcon = Icons.check_circle;
        statusText = 'PAGADA';
        break;
      case LiquidacionModel.estadoAnulada:
      case LiquidacionModel.estadoAnuladaConNc:
        statusColor = context.palette.dangerText;
        statusIcon = Icons.cancel_outlined;
        statusText = liq.estado == LiquidacionModel.estadoAnuladaConNc ? 'ANULADA (NC)' : 'ANULADA';
        break;
      case LiquidacionModel.estadoPendiente:
      default:
        statusColor = Colors.orange;
        statusIcon = Icons.pending_actions;
        statusText = 'PENDIENTE';
        break;
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: context.palette.bgSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: statusColor.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          // Icono Estado
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(statusIcon, color: statusColor, size: 32),
          ),
          const SizedBox(width: 24),

          // Datos Liquidación
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        liq.referencia != null && liq.referencia!.trim().isNotEmpty
                            ? '${liq.displayFolio} · ${liq.referencia}'
                            : liq.displayFolio,
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17, color: context.palette.textPrimary),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        statusText,
                        style: TextStyle(color: statusColor, fontSize: 10, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Fecha: ${DateFormat('dd/MM/yyyy HH:mm').format(liq.fechaCreacion)} · ${liq.viajesCount} viajes consolidados',
                  style: const TextStyle(color: Colors.grey, fontSize: 13),
                ),
                if (liq.nroFactura != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Factura SII: N° ${liq.nroFactura}',
                    style: TextStyle(color: context.palette.textPrimary, fontSize: 13, fontWeight: FontWeight.bold),
                  ),
                ],
                if (liq.folioNotaCredito != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Nota de Crédito (DTE 61): N° ${liq.folioNotaCredito}${liq.motivoAnulacion != null ? ' — ${liq.motivoAnulacion}' : ''}',
                    style: TextStyle(color: context.palette.dangerText, fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ] else if (liq.isAnulada && liq.motivoAnulacion != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Motivo anulación: ${liq.motivoAnulacion}',
                    style: TextStyle(color: context.palette.dangerText, fontSize: 12),
                  ),
                ],
              ],
            ),
          ),

          // Montos Neto + IVA = Bruto
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                'Neto ${NumberUtils.formatClp(liq.effectiveMontoNeto)} + IVA ${NumberUtils.formatClp(liq.effectiveMontoIva)}',
                style: const TextStyle(color: Colors.grey, fontSize: 11),
              ),
              const SizedBox(height: 2),
              Text(
                NumberUtils.formatClp(liq.effectiveMontoBruto),
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: context.palette.textPrimary),
              ),
            ],
          ),
          const SizedBox(width: 24),

          // Acciones por estado (CNT-026: jamás eliminar facturadas/pagadas)
          IconButton(
            onPressed: _isSubmitting ? null : () => _exportarPdf(liq),
            icon: Icon(Icons.picture_as_pdf_outlined, color: context.palette.textSecondary),
            tooltip: 'Exportar PDF',
          ),
          const SizedBox(width: 8),
          if (liq.isPendiente)
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: context.palette.infoSoft,
                foregroundColor: context.palette.infoText,
                side: BorderSide(color: context.palette.infoText.withValues(alpha: 0.45)),
                elevation: 0,
              ),
              onPressed: _isSubmitting ? null : () => _vincularFactura(liq),
              icon: const Icon(Icons.add_link),
              label: const Text('Facturar'),
            )
          else if (liq.isFacturada)
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: context.palette.successSoft,
                foregroundColor: context.palette.successText,
                side: BorderSide(color: context.palette.successText.withValues(alpha: 0.45)),
                textStyle: const TextStyle(fontWeight: FontWeight.bold),
                elevation: 0,
              ),
              onPressed: _isSubmitting ? null : () => _marcarPagada(liq),
              icon: const Icon(Icons.monetization_on_outlined),
              label: const Text('Registrar Pago'),
            )
          else if (liq.isPagada)
            PaymentRowSummaryBadge(
              payment: liq.payment,
              fallbackPaidDate: liq.fechaPago,
            ),

          if (liq.isPendiente || liq.isFacturada) ...[
            const SizedBox(width: 8),
            IconButton(
              onPressed: _isSubmitting ? null : () => _anularLiquidacion(liq),
              icon: Icon(
                liq.isFacturada ? Icons.assignment_return_outlined : Icons.cancel_outlined,
                color: Colors.redAccent,
              ),
              tooltip: liq.isFacturada
                  ? 'Anular con Nota de Crédito (DTE 61)'
                  : 'Anular Liquidación Pendiente',
            ),
          ],
        ],
      ),
    );
  }
}
