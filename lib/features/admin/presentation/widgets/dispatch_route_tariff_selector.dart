import 'package:flutter/material.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import '../../../../core/utils/number_utils.dart';
import '../../domain/models/client_tariff_model.dart';
import 'admin_responsive_header.dart';

/// Utilidades puras y testeables para formatear y filtrar tramos contratados en Despacho Central.
class DispatchTramoDisplayFormatter {
  static String normalizeForSearch(String raw) {
    return raw
        .trim()
        .toLowerCase()
        .replaceAll('á', 'a')
        .replaceAll('à', 'a')
        .replaceAll('ä', 'a')
        .replaceAll('é', 'e')
        .replaceAll('è', 'e')
        .replaceAll('ë', 'e')
        .replaceAll('í', 'i')
        .replaceAll('ì', 'i')
        .replaceAll('ï', 'i')
        .replaceAll('ó', 'o')
        .replaceAll('ò', 'o')
        .replaceAll('ö', 'o')
        .replaceAll('ú', 'u')
        .replaceAll('ù', 'u')
        .replaceAll('ü', 'u')
        .replaceAll('ñ', 'n')
        .replaceAll(RegExp(r'\s+'), ' ');
  }

  /// Etiqueta legible de modalidad operativa (`Importación`, `Exportación`, `Carga General`).
  static String operationLabel(String tipoOperacion) {
    switch (tipoOperacion.trim().toLowerCase()) {
      case 'importacion':
        return 'Importación';
      case 'exportacion':
        return 'Exportación';
      case 'carga_general':
      default:
        return 'Carga General';
    }
  }

  /// Construye la descripción completa y sin cortes de la ruta del tramo:
  /// - En `importacion`: `Origen / Retiro → Cliente / Planta (→ Paradas)` + `Depósito Devolución: <destino>`
  /// - En `exportacion` / `carga_general`: `Origen → Cliente / Planta → Paradas → Destino` (preservando ida y vuelta `A → B → A`).
  static String buildFullRouteSummary(ContractedRouteTariff tramo) {
    final op = tramo.tipoOperacion.trim().toLowerCase();
    final origen = tramo.origen.trim();
    final planta = tramo.clientePlanta.trim();
    final destino = tramo.destino.trim();
    final paradas = tramo.paradasIntermedias
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();

    List<String> dedupeAdjacent(List<String> raw) {
      final result = <String>[];
      for (final item in raw) {
        final clean = item.trim();
        if (clean.isEmpty) continue;
        if (result.isEmpty ||
            normalizeForSearch(result.last) != normalizeForSearch(clean)) {
          result.add(clean);
        }
      }
      return result;
    }

    if (op == 'importacion') {
      final mainLegs = dedupeAdjacent([origen, planta, ...paradas]);
      if (mainLegs.isNotEmpty && destino.isNotEmpty) {
        return '${mainLegs.join(' → ')} · Depósito Devolución: $destino';
      }
      if (destino.isNotEmpty) {
        return 'Depósito Devolución: $destino';
      }
      return mainLegs.isNotEmpty ? mainLegs.join(' → ') : 'Ruta por definir';
    }

    final allNodes = dedupeAdjacent([origen, planta, ...paradas, destino]);
    return allNodes.isNotEmpty ? allNodes.join(' → ') : 'Ruta por definir';
  }

  /// Formatea KM con decimales reales chilenos (ej. `274,2 km`). Retorna `null` si no aplica.
  static String? formatKmLabel(double? km) {
    final formatted = ContractedRouteTariff.formatKmEstimados(km);
    if (formatted.isEmpty) return null;
    return '$formatted km';
  }

  /// Formatea Peajes Estimados en CLP (ej. `Peajes Est.: $14.500`). Retorna `null` si es `<= 0`.
  static String? formatTollsLabel(double peajes) {
    if (!peajes.isFinite || peajes <= 0) return null;
    return 'Peajes Est.: ${NumberUtils.formatClp(peajes)}';
  }

  /// Formatea Tarifa Pactada en CLP (ej. `$167.100`).
  static String formatTariffClp(double tarifa) {
    return NumberUtils.formatClp(tarifa);
  }

  /// Evalúa coincidencia textual sin tildes por nombre, modalidad, origen, planta, paradas o destino.
  static bool matchesSearch(ContractedRouteTariff tramo, String query) {
    final q = normalizeForSearch(query);
    if (q.isEmpty) return true;
    final haystack = normalizeForSearch([
      tramo.nombreTramo,
      operationLabel(tramo.tipoOperacion),
      tramo.origen,
      tramo.clientePlanta,
      tramo.destino,
      ...tramo.paradasIntermedias,
    ].join(' '));
    final tokens = q.split(' ').where((t) => t.isNotEmpty);
    for (final token in tokens) {
      if (!haystack.contains(token)) return false;
    }
    return true;
  }
}

(Color fg, Color bg) _operationBadgeColors(BuildContext context, String tipoOp) {
  switch (tipoOp.trim().toLowerCase()) {
    case 'importacion':
      return (context.palette.infoText, context.palette.infoSoft);
    case 'exportacion':
      return (context.palette.accentText, context.palette.accentSoft);
    case 'carga_general':
    default:
      return (context.palette.successText, context.palette.successSoft);
  }
}

/// Selector enriquecido y buscable de `Tramo Contratado` para Despacho Central Web.
/// Colapsado muestra un resumen compacto en 1-2 líneas; al abrir despliega cada tramo completo
/// sin cortes: nombre, modalidad, ruta completa (`Origen → Planta → Depósito Devolución` + paradas),
/// KM con decimales reales, Peajes Estimados y Tarifa Pactada en CLP.
class DispatchRouteTariffSelector extends StatelessWidget {
  final ClientTariffModel? client;
  final ContractedRouteTariff? selectedTramo;
  final ValueChanged<ContractedRouteTariff> onSelected;
  final VoidCallback? onCleared;
  final Color cardBg;
  final Color cardBorder;
  final Color titleColor;

  const DispatchRouteTariffSelector({
    super.key,
    required this.client,
    required this.selectedTramo,
    required this.onSelected,
    this.onCleared,
    required this.cardBg,
    required this.cardBorder,
    required this.titleColor,
  });

  Future<void> _openPickerDialog(BuildContext context) async {
    final activeClient = client;
    if (activeClient == null || activeClient.tramosContratados.isEmpty) return;

    final result = await showDialog<_TramoPickerOutcome>(
      context: context,
      builder: (_) => _TramoPickerDialog(
        client: activeClient,
        selectedTramo: selectedTramo,
        allowClear: onCleared != null,
      ),
    );

    if (result == null) return;
    if (result.cleared) {
      onCleared?.call();
    } else if (result.tramo != null) {
      onSelected(result.tramo!);
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeClient = client;
    final tramos = activeClient?.tramosContratados ?? const <ContractedRouteTariff>[];
    final isEnabled = activeClient != null && tramos.isNotEmpty;
    final selected = selectedTramo;

    final String labelText = activeClient != null && tramos.isNotEmpty
        ? 'Tramo Contratado (${tramos.length})'
        : 'Tramo Contratado';

    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: InkWell(
        key: const Key('dispatch_tramo_selector_trigger'),
        borderRadius: BorderRadius.circular(10),
        onTap: isEnabled ? () => _openPickerDialog(context) : null,
        child: InputDecorator(
          isEmpty: false,
          decoration: InputDecoration(
            labelText: labelText,
            floatingLabelBehavior: FloatingLabelBehavior.always,
            labelStyle: TextStyle(color: context.palette.textSecondary, fontSize: 12.5, height: 1.25),
            floatingLabelStyle: TextStyle(color: context.palette.textSecondary, fontSize: 12.5, height: 1.25),
            filled: true,
            fillColor: context.palette.bgSurfaceElevated,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: cardBorder),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(
                color: selected != null ? const Color(0xFFD97706).withValues(alpha: 0.55) : cardBorder,
              ),
            ),
            isDense: false,
            contentPadding: const EdgeInsets.fromLTRB(12, 14, 12, 11),
          ),
          child: selected == null
            ? Row(
                children: [
                  Expanded(
                    child: Text(
                      activeClient == null
                          ? 'Selecciona un cliente para elegir tramo...'
                          : (tramos.isEmpty
                              ? 'Sin tramos contratados (ingreso manual)'
                              : 'Seleccionar tramo contratado...'),
                      style: TextStyle(
                        color: isEnabled ? context.palette.textSecondary : context.palette.textMuted,
                        fontSize: 13,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Icon(
                    Icons.unfold_more_rounded,
                    size: 18,
                    color: isEnabled ? context.palette.textSecondary : context.palette.textMuted,
                  ),
                ],
              )
            : Builder(
                builder: (ctx) {
                  final opLabel = DispatchTramoDisplayFormatter.operationLabel(selected.tipoOperacion);
                  final (opFg, opBg) = _operationBadgeColors(ctx, selected.tipoOperacion);
                  final kmText = DispatchTramoDisplayFormatter.formatKmLabel(selected.kmEstimados);
                  final tollText = DispatchTramoDisplayFormatter.formatTollsLabel(selected.peajesEstimados);
                  final routeSummary = DispatchTramoDisplayFormatter.buildFullRouteSummary(selected);

                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  selected.nombreTramo,
                                  style: TextStyle(
                                    color: titleColor,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                                  decoration: BoxDecoration(
                                    color: opBg,
                                    borderRadius: BorderRadius.circular(5),
                                  ),
                                  child: Text(
                                    opLabel,
                                    style: TextStyle(
                                      color: opFg,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                Text(
                                  DispatchTramoDisplayFormatter.formatTariffClp(selected.tarifaFlete),
                                  style: TextStyle(
                                    color: ctx.palette.successText,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w800,
                                    fontFeatures: const [FontFeature.tabularFigures()],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(
                              [
                                routeSummary,
                                ?kmText,
                                ?tollText,
                              ].join(' · '),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: ctx.palette.textSecondary,
                                fontSize: 11.2,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (onCleared != null)
                        IconButton(
                          tooltip: 'Limpiar tramo (ingreso manual)',
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                          onPressed: onCleared,
                          icon: Icon(Icons.close_rounded, size: 16, color: ctx.palette.textMuted),
                        ),
                      Icon(Icons.unfold_more_rounded, size: 18, color: ctx.palette.textSecondary),
                    ],
                  );
                },
              ),
        ),
      ),
    );
  }
}

class _TramoPickerDialog extends StatefulWidget {
  final ClientTariffModel client;
  final ContractedRouteTariff? selectedTramo;
  final bool allowClear;

  const _TramoPickerDialog({
    required this.client,
    required this.selectedTramo,
    required this.allowClear,
  });

  @override
  State<_TramoPickerDialog> createState() => _TramoPickerDialogState();
}

class _TramoPickerDialogState extends State<_TramoPickerDialog> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  String _opFilter = 'todos';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Widget _metaPill(
    BuildContext context, {
    required IconData icon,
    required String text,
    required Color fg,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: context.palette.bgSurface,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: context.palette.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: fg),
          const SizedBox(width: 4),
          Text(
            text,
            style: TextStyle(
              color: fg,
              fontSize: 11,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tramos = widget.client.tramosContratados;
    final distinctOps = tramos.map((t) => t.tipoOperacion.trim().toLowerCase()).toSet();
    final filtered = tramos.where((t) {
      if (_opFilter != 'todos' && t.tipoOperacion.trim().toLowerCase() != _opFilter) {
        return false;
      }
      return DispatchTramoDisplayFormatter.matchesSearch(t, _query);
    }).toList();

    return Dialog(
      backgroundColor: context.palette.bgSurface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: adminResponsiveDialogWidth(context, 720),
          maxHeight: 620,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header editorial
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: context.palette.accentSoft,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.alt_route_rounded, color: context.palette.accentText, size: 19),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Seleccionar Tramo Contratado',
                          style: TextStyle(
                            color: context.palette.textPrimary,
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          '${widget.client.razonSocial} · ${tramos.length} ${tramos.length == 1 ? 'tramo disponible' : 'tramos disponibles'}',
                          style: TextStyle(color: context.palette.textSecondary, fontSize: 12),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  if (widget.selectedTramo != null && widget.allowClear)
                    TextButton.icon(
                      onPressed: () => Navigator.pop(context, const _TramoPickerOutcome.cleared()),
                      icon: const Icon(Icons.edit_off_outlined, size: 15),
                      label: const Text('Ingreso manual', style: TextStyle(fontSize: 12)),
                    ),
                  IconButton(
                    tooltip: 'Cerrar',
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close, color: context.palette.textMuted),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: context.palette.borderSubtle),

            // Buscador rápido + filtros de modalidad
            if (tramos.length >= 2)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      key: const Key('dispatch_tramo_search_field'),
                      controller: _searchCtrl,
                      style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
                      decoration: InputDecoration(
                        hintText: 'Filtrar por tramo, modalidad, origen, planta, depósito o parada...',
                        hintStyle: TextStyle(color: context.palette.textMuted, fontSize: 12.5),
                        prefixIcon: Icon(Icons.search, size: 18, color: context.palette.textMuted),
                        suffixIcon: _query.isNotEmpty
                            ? IconButton(
                                icon: Icon(Icons.clear, size: 16, color: context.palette.textMuted),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() => _query = '');
                                },
                              )
                            : null,
                        filled: true,
                        fillColor: context.palette.bgSurfaceElevated,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide(color: context.palette.borderSubtle),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide(color: context.palette.borderSubtle),
                        ),
                        isDense: true,
                      ),
                      onChanged: (v) => setState(() => _query = v),
                    ),
                    if (distinctOps.length > 1) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final opt in const [
                            ('todos', 'Todos'),
                            ('importacion', 'Importación'),
                            ('exportacion', 'Exportación'),
                            ('carga_general', 'Carga General'),
                          ])
                            if (opt.$1 == 'todos' || distinctOps.contains(opt.$1))
                              ChoiceChip(
                                label: Text(opt.$2, style: const TextStyle(fontSize: 11)),
                                selected: _opFilter == opt.$1,
                                selectedColor: context.palette.accentSoft,
                                backgroundColor: context.palette.bgSurfaceElevated,
                                side: BorderSide(
                                  color: _opFilter == opt.$1
                                      ? const Color(0xFFD97706)
                                      : context.palette.borderSubtle,
                                ),
                                visualDensity: VisualDensity.compact,
                                onSelected: (_) => setState(() => _opFilter = opt.$1),
                              ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),

            // Lista enriquecida sin cortes
            Flexible(
              child: filtered.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(28),
                      child: Center(
                        child: Text(
                          'No se encontraron tramos que coincidan con "$_query".',
                          style: TextStyle(color: context.palette.textMuted, fontSize: 13),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  : SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (int i = 0; i < filtered.length; i++) ...[
                            if (i > 0) const SizedBox(height: 8),
                            _buildTramoOptionCard(context, filtered[i]),
                          ],
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTramoOptionCard(BuildContext context, ContractedRouteTariff t) {
    final isSelected = widget.selectedTramo?.id == t.id;
    final opLabel = DispatchTramoDisplayFormatter.operationLabel(t.tipoOperacion);
    final (opFg, opBg) = _operationBadgeColors(context, t.tipoOperacion);
    final routeText = DispatchTramoDisplayFormatter.buildFullRouteSummary(t);
    final kmText = DispatchTramoDisplayFormatter.formatKmLabel(t.kmEstimados);
    final tollText = DispatchTramoDisplayFormatter.formatTollsLabel(t.peajesEstimados);
    final tariffText = DispatchTramoDisplayFormatter.formatTariffClp(t.tarifaFlete);

    return InkWell(
      key: Key('tramo_option_${t.id}'),
      borderRadius: BorderRadius.circular(12),
      onTap: () => Navigator.pop(context, _TramoPickerOutcome.selected(t)),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: isSelected ? context.palette.accentSoft : context.palette.bgSurfaceElevated,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? const Color(0xFFD97706) : context.palette.borderSubtle,
            width: isSelected ? 1.6 : 1.0,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (isSelected)
                        Icon(
                          Icons.check_circle_rounded,
                          size: 16,
                          color: context.palette.accentText,
                        ),
                      Text(
                        t.nombreTramo.trim().isNotEmpty ? t.nombreTramo.trim() : 'Tramo sin nombre',
                        style: TextStyle(
                          color: context.palette.textPrimary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: opBg,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          opLabel,
                          style: TextStyle(
                            color: opFg,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      tariffText,
                      style: TextStyle(
                        color: context.palette.successText,
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    Text(
                      'Tarifa Pactada',
                      style: TextStyle(
                        color: context.palette.textMuted,
                        fontSize: 9.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(
                    Icons.route_outlined,
                    size: 14,
                    color: context.palette.textMuted,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    routeText,
                    style: TextStyle(
                      color: context.palette.textSecondary,
                      fontSize: 12.2,
                      height: 1.35,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 9),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (kmText != null)
                  _metaPill(
                    context,
                    icon: Icons.straighten_outlined,
                    text: kmText,
                    fg: context.palette.textPrimary,
                  ),
                if (tollText != null)
                  _metaPill(
                    context,
                    icon: Icons.toll_outlined,
                    text: tollText,
                    fg: context.palette.accentText,
                  ),
                if (t.comisionConductor > 0)
                  _metaPill(
                    context,
                    icon: Icons.payments_outlined,
                    text: 'Com. Fija: ${NumberUtils.formatClp(t.comisionConductor)}',
                    fg: context.palette.textSecondary,
                  ),
                if (t.traccionRequerida != null)
                  _metaPill(
                    context,
                    icon: Icons.local_shipping_outlined,
                    text: 'Tracción ${t.traccionRequerida}',
                    fg: context.palette.textSecondary,
                  ),
                if (t.capacidadContenedorRequerida != null)
                  _metaPill(
                    context,
                    icon: Icons.inventory_2_outlined,
                    text: t.capacidadContenedorRequerida!,
                    fg: context.palette.textSecondary,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _TramoPickerOutcome {
  final ContractedRouteTariff? tramo;
  final bool cleared;

  const _TramoPickerOutcome.selected(this.tramo) : cleared = false;
  const _TramoPickerOutcome.cleared()
      : tramo = null,
        cleared = true;
}
