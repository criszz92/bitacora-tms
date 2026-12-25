import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/core/utils/number_utils.dart';
import '../../domain/models/client_tariff_model.dart';
import '../../domain/services/route_tariff_capture_service.dart';
import '../../domain/services/tariff_commercial_rules_service.dart';
import 'admin_responsive_header.dart';
import 'dispatch_route_tariff_selector.dart';

/// Formatea un número de condición comercial preservando decimales cuando corresponde (`2,5`, `15,5`)
/// y evitando `.0` en enteros (`2`, `25000`).
String formatCommercialConditionValue(double value, {required bool allowDecimal}) {
  if (!value.isFinite || value <= 0) return '0';
  if (!allowDecimal || (value - value.roundToDouble()).abs() < 1e-6) {
    return value.round().toString();
  }
  return value.toStringAsFixed(1).replaceAll('.', ',');
}

/// Parsea el valor de una condición comercial según el modo activo (`CLP` o `PORCENTAJE`).
double? parseCommercialConditionInput(String raw, {required bool isPorcentaje}) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return 0.0;
  if (isPorcentaje) {
    return NumberUtils.parseClDecimal(trimmed, allowNegative: false);
  }
  final clpInt = NumberUtils.parseClpInt(trimmed, allowNegative: false);
  if (clpInt != null) return clpInt.toDouble();
  return NumberUtils.parseClDecimal(trimmed, allowNegative: false);
}

/// Sección reutilizable para configurar **Sobre-estadía, Falso Posicionamiento y Falso Flete**
/// con interruptor único mutuamente excluyente (`$ CLP` vs `% del flete inicial`) y leyenda obligatoria.
///
/// Reutilizada en:
/// - Nivel Global (`ClientTariffModel` en `ClientesTarifarioView`).
/// - Override opcional desplegable por tramo (`ContractedRouteTariff` en modal de tramo).
class TariffCommercialConditionsFields extends StatelessWidget {
  final String keyPrefix;
  final String tipoCalculo;
  final ValueChanged<String> onTipoCalculoChanged;
  final TextEditingController horasLibresCtrl;
  final TextEditingController sobreEstadiaCtrl;
  final TextEditingController falsoPosicionamientoCtrl;
  final TextEditingController falsoFleteCtrl;
  final bool isTramoOverride;

  const TariffCommercialConditionsFields({
    super.key,
    required this.keyPrefix,
    required this.tipoCalculo,
    required this.onTipoCalculoChanged,
    required this.horasLibresCtrl,
    required this.sobreEstadiaCtrl,
    required this.falsoPosicionamientoCtrl,
    required this.falsoFleteCtrl,
    this.isTramoOverride = false,
  });

  InputDecoration _deco(BuildContext context, String label, {String? suffixText}) {
    return InputDecoration(
      labelText: label,
      suffixText: suffixText,
      labelStyle: TextStyle(color: context.palette.textSecondary, fontSize: 12),
      suffixStyle: TextStyle(
        color: context.palette.textMuted,
        fontSize: 12,
        fontWeight: FontWeight.w700,
      ),
      filled: true,
      fillColor: context.palette.bgSurface,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: context.palette.borderSubtle),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: context.palette.borderSubtle),
      ),
      isDense: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isPct = tipoCalculo == TariffCommercialConditions.modoPorcentaje;
    final String unitSuffix = isPct ? '%' : 'CLP';
    final String unitHint = isPct ? '% flete' : '\$ CLP';

    Widget modeChip({
      required Key chipKey,
      required String value,
      required String label,
      required IconData icon,
    }) {
      final selected = tipoCalculo == value;
      return InkWell(
        key: chipKey,
        borderRadius: BorderRadius.circular(9),
        onTap: () => onTipoCalculoChanged(value),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? context.palette.accentSoft : context.palette.bgSurface,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: selected ? context.palette.accent : context.palette.borderSubtle,
              width: selected ? 1.4 : 1.0,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 14,
                color: selected ? context.palette.accentText : context.palette.textSecondary,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  color: selected ? context.palette.accentText : context.palette.textSecondary,
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              'Base de cálculo:',
              style: TextStyle(
                color: context.palette.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
            modeChip(
              chipKey: Key('${keyPrefix}_mode_clp'),
              value: TariffCommercialConditions.modoClp,
              label: '\$ CLP',
              icon: Icons.attach_money_rounded,
            ),
            modeChip(
              chipKey: Key('${keyPrefix}_mode_pct'),
              value: TariffCommercialConditions.modoPorcentaje,
              label: '% del flete inicial',
              icon: Icons.percent_rounded,
            ),
          ],
        ),
        const SizedBox(height: 12),
        AdminResponsiveFormRow(
          children: [
            TextFormField(
              key: Key('${keyPrefix}_horas_libres_field'),
              controller: horasLibresCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: const [DecimalTextInputFormatter()],
              style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
              decoration: _deco(context, 'Horas libres espera (h)', suffixText: 'h'),
              validator: (v) {
                if (v == null || v.trim().isEmpty) return null;
                final parsed = NumberUtils.parseClDecimal(v, allowNegative: false);
                if (parsed == null) return 'Horas inválidas';
                return null;
              },
            ),
            TextFormField(
              key: Key('${keyPrefix}_sobre_estadia_field'),
              controller: sobreEstadiaCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: const [DecimalTextInputFormatter()],
              style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
              decoration: _deco(context, 'Sobre-estadía / hora ($unitHint)', suffixText: unitSuffix),
              validator: (v) {
                final parsed = parseCommercialConditionInput(v ?? '', isPorcentaje: isPct);
                if (parsed == null) return 'Valor inválido';
                return TariffCommercialRulesService.validateConditionValue(
                  parsedValue: parsed,
                  isPorcentaje: isPct,
                  fieldLabel: 'Sobre-estadía',
                );
              },
            ),
          ],
        ),
        const SizedBox(height: 10),
        AdminResponsiveFormRow(
          children: [
            TextFormField(
              key: Key('${keyPrefix}_falso_pos_field'),
              controller: falsoPosicionamientoCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: const [DecimalTextInputFormatter()],
              style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
              decoration: _deco(context, 'Falso Posicionamiento ($unitHint)', suffixText: unitSuffix),
              validator: (v) {
                final parsed = parseCommercialConditionInput(v ?? '', isPorcentaje: isPct);
                if (parsed == null) return 'Valor inválido';
                return TariffCommercialRulesService.validateConditionValue(
                  parsedValue: parsed,
                  isPorcentaje: isPct,
                  fieldLabel: 'Falso Posicionamiento',
                );
              },
            ),
            TextFormField(
              key: Key('${keyPrefix}_falso_flete_field'),
              controller: falsoFleteCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: const [DecimalTextInputFormatter()],
              style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
              decoration: _deco(context, 'Falso Flete ($unitHint)', suffixText: unitSuffix),
              validator: (v) {
                final parsed = parseCommercialConditionInput(v ?? '', isPorcentaje: isPct);
                if (parsed == null) return 'Valor inválido';
                return TariffCommercialRulesService.validateConditionValue(
                  parsedValue: parsed,
                  isPorcentaje: isPct,
                  fieldLabel: 'Falso Flete',
                );
              },
            ),
          ],
        ),
        const SizedBox(height: 10),
        Container(
          key: Key('${keyPrefix}_rules_legend'),
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: context.palette.infoSoft,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: context.palette.infoText.withValues(alpha: 0.35)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(Icons.info_outline_rounded, size: 15, color: context.palette.infoText),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      TariffCommercialRulesService.mandatorySinglePercentLegend,
                      style: TextStyle(
                        color: context.palette.infoText,
                        fontSize: 11.2,
                        height: 1.35,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (isTramoOverride) ...[
                      const SizedBox(height: 4),
                      Text(
                        TariffCommercialRulesService.overrideReplacementLegend,
                        style: TextStyle(
                          color: context.palette.accentText,
                          fontSize: 11.2,
                          height: 1.35,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Bandeja de aprobación anti-duplicados del **Capturador de Tramos** (Bloque 4D · Sección 8.4.4).
/// Opera 100% sobre datos ya cargados en memoria (`0` lecturas Firestore extra).
class RouteCaptureTrayDialog extends StatefulWidget {
  final RouteCaptureAnalysisResult allClientsAnalysis;
  final RouteCaptureAnalysisResult? activeClientAnalysis;
  final ClientTariffModel? activeClient;

  const RouteCaptureTrayDialog({
    super.key,
    required this.allClientsAnalysis,
    this.activeClientAnalysis,
    this.activeClient,
  });

  @override
  State<RouteCaptureTrayDialog> createState() => _RouteCaptureTrayDialogState();
}

class _RouteCaptureTrayDialogState extends State<RouteCaptureTrayDialog> {
  late bool _onlyActiveClient;
  final Set<String> _selectedKeys = <String>{};
  final _dateFmt = DateFormat('dd/MM/yyyy', 'es_CL');

  RouteCaptureAnalysisResult get _currentAnalysis =>
      (_onlyActiveClient && widget.activeClientAnalysis != null)
          ? widget.activeClientAnalysis!
          : widget.allClientsAnalysis;

  @override
  void initState() {
    super.initState();
    _onlyActiveClient = widget.activeClient != null &&
        widget.activeClientAnalysis != null &&
        widget.activeClientAnalysis!.candidates.isNotEmpty;
    _selectAllVisible();
  }

  void _selectAllVisible() {
    _selectedKeys
      ..clear()
      ..addAll(_currentAnalysis.candidates.map((c) => c.compositeKey));
  }

  @override
  Widget build(BuildContext context) {
    final analysis = _currentAnalysis;
    final candidates = analysis.candidates;
    final selectedCandidates =
        candidates.where((c) => _selectedKeys.contains(c.compositeKey)).toList();

    return Dialog(
      backgroundColor: context.palette.bgSurface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: adminResponsiveDialogWidth(context, 780),
          maxHeight: 650,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Cabecera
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
                    child: Icon(Icons.auto_fix_high_outlined, color: context.palette.accentText, size: 19),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Capturador de Tramos desde Historial',
                          style: TextStyle(
                            color: context.palette.textPrimary,
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          'Analizados ${analysis.analyzedTripsCount} viajes en sesión (0 lecturas extra) · '
                          '${candidates.length} nuevos · ${analysis.skippedDuplicatesCount} ya catalogados',
                          style: TextStyle(color: context.palette.textSecondary, fontSize: 12),
                        ),
                      ],
                    ),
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

            // Filtros y selección rápida
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (widget.activeClient != null && widget.activeClientAnalysis != null)
                    Wrap(
                      spacing: 6,
                      children: [
                        ChoiceChip(
                          key: const Key('capture_filter_all_clients'),
                          label: Text(
                            'Todos los mandantes (${widget.allClientsAnalysis.candidates.length})',
                            style: const TextStyle(fontSize: 11.5),
                          ),
                          selected: !_onlyActiveClient,
                          onSelected: (_) => setState(() {
                            _onlyActiveClient = false;
                            _selectAllVisible();
                          }),
                        ),
                        ChoiceChip(
                          key: const Key('capture_filter_active_client'),
                          label: Text(
                            'Solo ${widget.activeClient!.razonSocial} (${widget.activeClientAnalysis!.candidates.length})',
                            style: const TextStyle(fontSize: 11.5),
                          ),
                          selected: _onlyActiveClient,
                          onSelected: (_) => setState(() {
                            _onlyActiveClient = true;
                            _selectAllVisible();
                          }),
                        ),
                      ],
                    ),
                  if (candidates.isNotEmpty)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextButton(
                          onPressed: () => setState(_selectAllVisible),
                          child: const Text('Todos', style: TextStyle(fontSize: 12)),
                        ),
                        TextButton(
                          onPressed: () => setState(() => _selectedKeys.clear()),
                          child: const Text('Ninguno', style: TextStyle(fontSize: 12)),
                        ),
                      ],
                    ),
                ],
              ),
            ),

            // Lista de candidatos
            Flexible(
              child: candidates.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.fact_check_outlined, size: 42, color: context.palette.textMuted),
                          const SizedBox(height: 10),
                          Text(
                            analysis.analyzedTripsCount == 0
                                ? 'No hay viajes realizados cargados en memoria todavía.'
                                : 'Todos los tramos detectados ya están catalogados en el Tarifario.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: context.palette.textPrimary,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            analysis.analyzedTripsCount == 0
                                ? 'Visita Dashboard o Viajes para cargar un mes en sesión y vuelve a pulsar Capturar (0 lecturas extra).'
                                : 'Se omitieron ${analysis.skippedDuplicatesCount} combinaciones duplicadas.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: context.palette.textSecondary, fontSize: 12),
                          ),
                        ],
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                      itemCount: candidates.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (ctx, i) {
                        final c = candidates[i];
                        final checked = _selectedKeys.contains(c.compositeKey);
                        final opLabel = DispatchTramoDisplayFormatter.operationLabel(c.tipoOperacion);
                        final kmLabel = ContractedRouteTariff.formatKmEstimados(c.promedioKmReal);
                        return InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => setState(() {
                            if (checked) {
                              _selectedKeys.remove(c.compositeKey);
                            } else {
                              _selectedKeys.add(c.compositeKey);
                            }
                          }),
                          child: Container(
                            key: Key('capture_candidate_card_$i'),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: checked
                                  ? context.palette.accentSoft.withValues(alpha: 0.45)
                                  : context.palette.bgSurfaceElevated,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: checked ? context.palette.accent : context.palette.borderSubtle,
                              ),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Checkbox(
                                  value: checked,
                                  activeColor: context.palette.accent,
                                  onChanged: (v) => setState(() {
                                    if (v == true) {
                                      _selectedKeys.add(c.compositeKey);
                                    } else {
                                      _selectedKeys.remove(c.compositeKey);
                                    }
                                  }),
                                ),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Wrap(
                                        spacing: 6,
                                        runSpacing: 4,
                                        crossAxisAlignment: WrapCrossAlignment.center,
                                        children: [
                                          Text(
                                            c.suggestedNombreTramo,
                                            style: TextStyle(
                                              color: context.palette.textPrimary,
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
                                          _chip(ctx, opLabel, context.palette.infoSoft, context.palette.infoText),
                                          _chip(
                                            ctx,
                                            c.matchedClientName != null
                                                ? 'Mandante: ${c.matchedClientName}'
                                                : '+ Crear cliente: ${c.mandante}',
                                            c.matchedClientName != null
                                                ? context.palette.successSoft
                                                : context.palette.accentSoft,
                                            c.matchedClientName != null
                                                ? context.palette.successText
                                                : context.palette.accentText,
                                          ),
                                          if (c.paradasIntermedias.isNotEmpty)
                                            _chip(
                                              ctx,
                                              '+${c.paradasIntermedias.length} paradas',
                                              context.palette.bgSurface,
                                              context.palette.textSecondary,
                                            ),
                                        ],
                                      ),
                                      const SizedBox(height: 6),
                                      Wrap(
                                        spacing: 14,
                                        runSpacing: 4,
                                        children: [
                                          Text(
                                            'Tarifa reciente: ${NumberUtils.formatClp(c.tarifaMasReciente)}',
                                            style: TextStyle(
                                              color: context.palette.successText,
                                              fontWeight: FontWeight.w800,
                                              fontSize: 12.5,
                                              fontFeatures: const [FontFeature.tabularFigures()],
                                            ),
                                          ),
                                          Text(
                                            kmLabel.isNotEmpty
                                                ? 'KM prom.: $kmLabel km (${c.kmSampleCount})'
                                                : 'KM prom.: s/d',
                                            style: TextStyle(
                                              color: context.palette.infoText,
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600,
                                              fontFeatures: const [FontFeature.tabularFigures()],
                                            ),
                                          ),
                                          Text(
                                            c.promedioPeajesReal > 0
                                                ? 'Peajes prom.: ${NumberUtils.formatClp(c.promedioPeajesReal)} (${c.tollSampleCount})'
                                                : 'Peajes prom.: \$0',
                                            style: TextStyle(
                                              color: context.palette.accentText,
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600,
                                              fontFeatures: const [FontFeature.tabularFigures()],
                                            ),
                                          ),
                                          Text(
                                            '${c.tripCount} ${c.tripCount == 1 ? 'viaje' : 'viajes'} · últ. ${_dateFmt.format(c.ultimaFecha)}',
                                            style: TextStyle(
                                              color: context.palette.textMuted,
                                              fontSize: 11.5,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),

            Divider(height: 1, color: context.palette.borderSubtle),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 14),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text('Cancelar', style: TextStyle(color: context.palette.textSecondary)),
                  ),
                  const SizedBox(width: 10),
                  ElevatedButton.icon(
                    key: const Key('capture_import_selected_btn'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: context.palette.accent,
                      foregroundColor: Theme.of(context).brightness == Brightness.dark
                          ? const Color(0xFF090A0D)
                          : Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    onPressed: selectedCandidates.isEmpty
                        ? null
                        : () => Navigator.pop(context, selectedCandidates),
                    icon: const Icon(Icons.download_done_rounded, size: 17),
                    label: Text(
                      'Importar seleccionados (${selectedCandidates.length})',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _chip(BuildContext context, String label, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(6)),
      child: Text(label, style: TextStyle(color: fg, fontSize: 10.5, fontWeight: FontWeight.w700)),
    );
  }
}

