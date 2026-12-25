import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../../core/models/payment_record.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/widgets/heirlog_date_picker.dart';

/// Pestañas uniformes de estado para todas las bandejas de pago (Fase 2 · Bloque 2A · 2.2).
enum PaymentTrayStatusFilter {
  pendientes,
  pagados,
  todos,
}

/// Presets de fecha combinables sobre consultas ya acotadas en memoria (`0` lecturas extra).
enum PaymentTrayDatePreset {
  todos,
  esteMes,
  mesAnterior,
  rangoPersonalizado,
}

/// Opción normalizada de beneficiario / conductor / proveedor para el filtro uniforme.
class PaymentTrayBeneficiaryOption {
  final String id;
  final String label;
  final String? roleBadge;

  const PaymentTrayBeneficiaryOption({
    required this.id,
    required this.label,
    this.roleBadge,
  });

  String get displayLabel =>
      (roleBadge != null && roleBadge!.trim().isNotEmpty && roleBadge != 'CONDUCTOR')
          ? '$label · $roleBadge'
          : label;
}

/// Helper determinista de evaluación de fecha contra [PaymentTrayDatePreset] y rango opcional.
bool matchesPaymentTrayDateFilter(
  DateTime itemDate, {
  required PaymentTrayDatePreset preset,
  DateTimeRange? customRange,
  DateTime? now,
}) {
  final refNow = now ?? DateTime.now();
  switch (preset) {
    case PaymentTrayDatePreset.todos:
      return true;
    case PaymentTrayDatePreset.esteMes:
      return itemDate.year == refNow.year && itemDate.month == refNow.month;
    case PaymentTrayDatePreset.mesAnterior:
      final prev = DateTime(refNow.year, refNow.month - 1, 1);
      return itemDate.year == prev.year && itemDate.month == prev.month;
    case PaymentTrayDatePreset.rangoPersonalizado:
      if (customRange == null) return true;
      final d = DateTime(itemDate.year, itemDate.month, itemDate.day);
      final s = DateTime(customRange.start.year, customRange.start.month, customRange.start.day);
      final e = DateTime(customRange.end.year, customRange.end.month, customRange.end.day);
      return !d.isBefore(s) && !d.isAfter(e);
  }
}

/// Barra uniforme de filtros, pestañas con contador y cinta de totales en vivo (Fase 2 · Bloque 2A · 2.2).
///
/// Opera 100% sobre datos ya cargados en memoria por `AdminSessionStore` (`0` lecturas extra, `0` índices nuevos).
class PaymentTrayFilterBar extends StatelessWidget {
  final PaymentTrayStatusFilter selectedStatus;
  final ValueChanged<PaymentTrayStatusFilter> onStatusChanged;

  final int pendingCount;
  final int paidCount;
  final int totalCount;

  final double totalPorPagar;
  final double totalPagadoEnFiltro;

  final String searchQuery;
  final ValueChanged<String> onSearchChanged;
  final String searchHint;

  final List<PaymentTrayBeneficiaryOption> beneficiaries;
  final String? selectedBeneficiaryId;
  final ValueChanged<String?>? onBeneficiaryChanged;
  final String beneficiaryFilterLabel;

  final bool showDateFilter;
  final PaymentTrayDatePreset datePreset;
  final DateTimeRange? customDateRange;
  final ValueChanged<PaymentTrayDatePreset>? onDatePresetChanged;
  final ValueChanged<DateTimeRange?>? onCustomDateRangeChanged;

  final bool compact;

  const PaymentTrayFilterBar({
    super.key,
    required this.selectedStatus,
    required this.onStatusChanged,
    required this.pendingCount,
    required this.paidCount,
    required this.totalCount,
    required this.totalPorPagar,
    required this.totalPagadoEnFiltro,
    required this.searchQuery,
    required this.onSearchChanged,
    this.searchHint = 'Buscar nombre, folio o N° de operación...',
    this.beneficiaries = const [],
    this.selectedBeneficiaryId,
    this.onBeneficiaryChanged,
    this.beneficiaryFilterLabel = 'Conductor / Beneficiario',
    this.showDateFilter = true,
    this.datePreset = PaymentTrayDatePreset.todos,
    this.customDateRange,
    this.onDatePresetChanged,
    this.onCustomDateRangeChanged,
    this.compact = false,
  });

  Future<void> _pickCustomRange(BuildContext context) async {
    final now = DateTime.now();
    final initial = customDateRange ??
        DateTimeRange(
          start: DateTime(now.year, now.month, 1),
          end: DateTime(now.year, now.month, now.day),
        );
    final picked = await showHeirlogDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
      initialDateRange: initial,
    );
    if (picked != null) {
      onDatePresetChanged?.call(PaymentTrayDatePreset.rangoPersonalizado);
      onCustomDateRangeChanged?.call(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final rangeFmt = DateFormat('dd/MM/yy');

    return Container(
      key: const Key('payment_tray_filter_bar'),
      width: double.infinity,
      padding: EdgeInsets.all(compact ? 12 : 14),
      decoration: BoxDecoration(
        color: p.bgSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 1) Pestañas con contador + Cinta de totales en vivo
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _statusChip(
                    context,
                    key: const Key('tray_tab_pendientes'),
                    label: 'Pendientes',
                    count: pendingCount,
                    selected: selectedStatus == PaymentTrayStatusFilter.pendientes,
                    color: Colors.amber,
                    onTap: () => onStatusChanged(PaymentTrayStatusFilter.pendientes),
                  ),
                  _statusChip(
                    context,
                    key: const Key('tray_tab_pagados'),
                    label: 'Pagados',
                    count: paidCount,
                    selected: selectedStatus == PaymentTrayStatusFilter.pagados,
                    color: p.successText,
                    onTap: () => onStatusChanged(PaymentTrayStatusFilter.pagados),
                  ),
                  _statusChip(
                    context,
                    key: const Key('tray_tab_todos'),
                    label: 'Todos',
                    count: totalCount,
                    selected: selectedStatus == PaymentTrayStatusFilter.todos,
                    color: p.accentText,
                    onTap: () => onStatusChanged(PaymentTrayStatusFilter.todos),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _totalPill(
                    context,
                    key: const Key('tray_total_por_pagar'),
                    label: 'Total por pagar',
                    amount: totalPorPagar,
                    color: Colors.amber,
                  ),
                  _totalPill(
                    context,
                    key: const Key('tray_total_pagado'),
                    label: 'Total pagado en el filtro',
                    amount: totalPagadoEnFiltro,
                    color: p.successText,
                  ),
                ],
              ),
            ],
          ),
          SizedBox(height: compact ? 10 : 12),

          // 2) Filtros combinables (Beneficiario · Período · Buscador N° operación)
          LayoutBuilder(
            builder: (context, constraints) {
              final narrow = constraints.maxWidth < 680;
              final searchField = _SearchInputBox(
                value: searchQuery,
                hint: searchHint,
                onChanged: onSearchChanged,
              );

              final beneficiaryDropdown = (onBeneficiaryChanged != null && beneficiaries.isNotEmpty)
                  ? DropdownButtonFormField<String?>(
                      key: const Key('tray_beneficiary_dropdown'),
                      initialValue: beneficiaries.any((b) => b.id == selectedBeneficiaryId)
                          ? selectedBeneficiaryId
                          : null,
                      isExpanded: true,
                      dropdownColor: p.bgSurfaceElevated,
                      style: TextStyle(color: p.textPrimary, fontSize: 12.5),
                      decoration: InputDecoration(
                        labelText: beneficiaryFilterLabel,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                        filled: true,
                        fillColor: p.bgSurfaceElevated,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide(color: p.borderSubtle),
                        ),
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('Todos', overflow: TextOverflow.ellipsis),
                        ),
                        ...beneficiaries.map((b) => DropdownMenuItem<String?>(
                              value: b.id,
                              child: Text(b.displayLabel, overflow: TextOverflow.ellipsis),
                            )),
                      ],
                      onChanged: onBeneficiaryChanged,
                    )
                  : null;

              final dateDropdown = (showDateFilter && onDatePresetChanged != null)
                  ? DropdownButtonFormField<PaymentTrayDatePreset>(
                      key: const Key('tray_date_preset_dropdown'),
                      initialValue: datePreset,
                      isExpanded: true,
                      dropdownColor: p.bgSurfaceElevated,
                      style: TextStyle(color: p.textPrimary, fontSize: 12.5),
                      decoration: InputDecoration(
                        labelText: 'Período',
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                        filled: true,
                        fillColor: p.bgSurfaceElevated,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide(color: p.borderSubtle),
                        ),
                      ),
                      items: [
                        const DropdownMenuItem(
                          value: PaymentTrayDatePreset.todos,
                          child: Text('Todos los períodos', overflow: TextOverflow.ellipsis),
                        ),
                        const DropdownMenuItem(
                          value: PaymentTrayDatePreset.esteMes,
                          child: Text('Este mes', overflow: TextOverflow.ellipsis),
                        ),
                        const DropdownMenuItem(
                          value: PaymentTrayDatePreset.mesAnterior,
                          child: Text('Mes anterior', overflow: TextOverflow.ellipsis),
                        ),
                        DropdownMenuItem(
                          value: PaymentTrayDatePreset.rangoPersonalizado,
                          child: Text(
                            customDateRange != null
                                ? '${rangeFmt.format(customDateRange!.start)}–${rangeFmt.format(customDateRange!.end)}'
                                : 'Rango personalizado...',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                      onChanged: (next) {
                        if (next == null) return;
                        if (next == PaymentTrayDatePreset.rangoPersonalizado) {
                          _pickCustomRange(context);
                        } else {
                          onDatePresetChanged!(next);
                        }
                      },
                    )
                  : null;

              if (narrow) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    searchField,
                    if (beneficiaryDropdown != null) ...[
                      const SizedBox(height: 8),
                      beneficiaryDropdown,
                    ],
                    if (dateDropdown != null) ...[
                      const SizedBox(height: 8),
                      dateDropdown,
                    ],
                  ],
                );
              }

              return Row(
                children: [
                  Expanded(flex: 3, child: searchField),
                  if (beneficiaryDropdown != null) ...[
                    const SizedBox(width: 10),
                    Expanded(flex: 2, child: beneficiaryDropdown),
                  ],
                  if (dateDropdown != null) ...[
                    const SizedBox(width: 10),
                    Expanded(flex: 2, child: dateDropdown),
                  ],
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _statusChip(
    BuildContext context, {
    required Key key,
    required String label,
    required int count,
    required bool selected,
    required Color color,
    required VoidCallback onTap,
  }) {
    final p = context.palette;
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? color.withValues(alpha: 0.16) : p.bgSurfaceElevated,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? color.withValues(alpha: 0.7) : p.borderSubtle,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                color: selected ? color : p.textSecondary,
                fontSize: 12,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: selected ? color.withValues(alpha: 0.25) : p.borderSubtle,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '$count',
                style: TextStyle(
                  color: selected ? color : p.textPrimary,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _totalPill(
    BuildContext context, {
    required Key key,
    required String label,
    required double amount,
    required Color color,
  }) {
    return Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              '$label: ',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: context.palette.textSecondary, fontSize: 11),
            ),
          ),
          Text(
            NumberUtils.formatClp(amount),
            style: TextStyle(
              color: color,
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}

class _SearchInputBox extends StatefulWidget {
  final String value;
  final String hint;
  final ValueChanged<String> onChanged;

  const _SearchInputBox({
    required this.value,
    required this.hint,
    required this.onChanged,
  });

  @override
  State<_SearchInputBox> createState() => _SearchInputBoxState();
}

class _SearchInputBoxState extends State<_SearchInputBox> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.value);
  }

  @override
  void didUpdateWidget(covariant _SearchInputBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != _ctrl.text) {
      _ctrl.text = widget.value;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return TextField(
      key: const Key('tray_search_field'),
      controller: _ctrl,
      onChanged: widget.onChanged,
      style: TextStyle(color: p.textPrimary, fontSize: 12.5),
      decoration: InputDecoration(
        hintText: widget.hint,
        hintStyle: TextStyle(color: p.textMuted, fontSize: 12),
        prefixIcon: Icon(Icons.search_rounded, size: 17, color: p.textMuted),
        suffixIcon: widget.value.isNotEmpty
            ? IconButton(
                icon: Icon(Icons.close_rounded, size: 16, color: p.textMuted),
                onPressed: () {
                  _ctrl.clear();
                  widget.onChanged('');
                },
              )
            : null,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        filled: true,
        fillColor: p.bgSurfaceElevated,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: p.borderSubtle),
        ),
      ),
    );
  }
}

/// Resumen compacto por fila para cualquier egreso pagado (`2.2`):
/// `Pagado ✓` + línea secundaria (`Transf. BCI · Op. #XXXXXX · DD/MM`) + indicador de comprobante R2.
class PaymentRowSummaryBadge extends StatelessWidget {
  final PaymentRecord? payment;
  final DateTime? fallbackPaidDate;
  final CrossAxisAlignment alignment;

  const PaymentRowSummaryBadge({
    super.key,
    required this.payment,
    this.fallbackPaidDate,
    this.alignment = CrossAxisAlignment.end,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final summaryLine = payment != null
        ? payment!.compactSummaryLine(fallbackDate: fallbackPaidDate)
        : (fallbackPaidDate != null
            ? 'Pagado · ${DateFormat('dd/MM').format(fallbackPaidDate!)}'
            : 'Pago registrado');
    final hasReceipt = payment?.hasReceipt ?? false;
    final conformityLabel = payment?.conformityBadgeLabel;
    final Color conformityColor = (payment?.isPendingCashConfirmation ?? false)
        ? Colors.amber
        : ((payment?.isCashConfirmedApk ?? false) ? p.successText : p.infoText);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: alignment,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 4,
          alignment: alignment == CrossAxisAlignment.end
              ? WrapAlignment.end
              : WrapAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: p.successSoft,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: p.successText.withValues(alpha: 0.35)),
              ),
              child: Text(
                'Pagado ✓',
                style: TextStyle(
                  color: p.successText,
                  fontWeight: FontWeight.bold,
                  fontSize: 11.5,
                ),
              ),
            ),
            if (conformityLabel != null)
              Container(
                key: const Key('payment_conformity_badge'),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: conformityColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: conformityColor.withValues(alpha: 0.5)),
                ),
                child: Text(
                  conformityLabel,
                  style: TextStyle(
                    color: conformityColor,
                    fontWeight: FontWeight.w700,
                    fontSize: 10.5,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          summaryLine,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: p.textSecondary,
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 2),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              hasReceipt ? Icons.attach_file_rounded : Icons.description_outlined,
              size: 11,
              color: hasReceipt ? p.infoText : p.textMuted,
            ),
            const SizedBox(width: 3),
            Flexible(
              child: Text(
                hasReceipt ? 'Comprobante adjunto' : 'Sin comprobante adjunto',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: hasReceipt ? p.infoText : p.textMuted,
                  fontSize: 10,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

