import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/chilean_holidays.dart';
import '../../../trips/domain/models/viatico_model.dart';

/// Modal interactivo de calendario mensual con guía cromática para viáticos:
/// 🟢 Verde Esmeralda: Días ya Cobrados y Pagados.
/// 🟡 Ámbar: Días con Rendición Pendiente de Aprobación.
/// 🔵 Azul / Ámbar Brillante: Rango en selección actual.
/// ⚪ Días libres / disponibles para selección.
class ViaticosCalendarPickerModal extends StatefulWidget {
  final List<ViaticoModel> existingViaticos;
  final DateTimeRange? initialRange;
  final DateTime? initialMonth;

  const ViaticosCalendarPickerModal({
    super.key,
    required this.existingViaticos,
    this.initialRange,
    this.initialMonth,
  });

  static Future<DateTimeRange?> show({
    required BuildContext context,
    required List<ViaticoModel> existingViaticos,
    DateTimeRange? initialRange,
  }) {
    return showModalBottomSheet<DateTimeRange>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => ViaticosCalendarPickerModal(
        existingViaticos: existingViaticos,
        initialRange: initialRange,
      ),
    );
  }

  @override
  State<ViaticosCalendarPickerModal> createState() => _ViaticosCalendarPickerModalState();
}

class _ViaticosCalendarPickerModalState extends State<ViaticosCalendarPickerModal> {
  late DateTime _currentMonth;
  DateTime? _rangeStart;
  DateTime? _rangeEnd;
  String? _selectionWarning;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final anchor = widget.initialMonth ?? widget.initialRange?.start ?? now;
    _currentMonth = DateTime(anchor.year, anchor.month, 1);
    if (widget.initialRange != null) {
      _rangeStart = DateUtils.dateOnly(widget.initialRange!.start);
      _rangeEnd = DateUtils.dateOnly(widget.initialRange!.end);
    }
  }

  ViaticoModel? _findViaticoForDay(DateTime day) {
    final d = DateUtils.dateOnly(day);
    for (final v in widget.existingViaticos) {
      final s = DateUtils.dateOnly(v.fechaInicio);
      final e = DateUtils.dateOnly(v.fechaFin);
      if (!d.isBefore(s) && !d.isAfter(e)) {
        return v;
      }
    }
    return null;
  }


  void _onDayTapped(DateTime day) {
    final d = DateUtils.dateOnly(day);
    final today = DateUtils.dateOnly(DateTime.now());

    if (d.isAfter(today)) {
      setState(() {
        _selectionWarning = 'No puedes seleccionar fechas futuras.';
      });
      return;
    }

    final viatico = _findViaticoForDay(d);
    if (viatico != null) {
      setState(() {
        final estado = viatico.isPagado ? 'PAGADO' : 'PENDIENTE DE PAGO';
        _selectionWarning = 'El día ${DateFormat('dd/MM/yyyy').format(d)} ya está $estado.';
      });
      return;
    }

    setState(() {
      _selectionWarning = null;

      // Si no hay rango iniciado o ya teníamos un rango completo, empezamos uno nuevo
      if (_rangeStart == null || (_rangeStart != null && _rangeEnd != null)) {
        _rangeStart = d;
        _rangeEnd = null;
      } else {
        // Teníamos solo inicio, ahora seleccionamos el fin
        DateTime start = _rangeStart!;
        DateTime end = d;

        if (end.isBefore(start)) {
          final temp = start;
          start = end;
          end = temp;
        }

        // Validar que en medio del rango no haya días ya cobrados o pendientes (inmune a DST — CNT-018)
        bool hasConflict = false;
        DateTime cur = DateTime(start.year, start.month, start.day);
        final endDay = DateTime(end.year, end.month, end.day);
        while (!cur.isAfter(endDay)) {
          final conflict = _findViaticoForDay(cur);
          if (conflict != null) {
            hasConflict = true;
            break;
          }
          cur = DateTime(cur.year, cur.month, cur.day + 1);
        }

        if (hasConflict) {
          _selectionWarning = 'El rango contiene días ya cobrados o en proceso de aprobación.';
          _rangeStart = d;
          _rangeEnd = null;
        } else {
          _rangeStart = start;
          _rangeEnd = end;
        }
      }
    });
  }

  void _confirmSelection() {
    if (_rangeStart == null) return;
    final end = _rangeEnd ?? _rangeStart!;
    Navigator.of(context).pop(DateTimeRange(start: _rangeStart!, end: end));
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.heirlogColors;
    final monthName = DateFormat('MMMM yyyy', 'es_CL').format(_currentMonth);
    final daysInMonth = DateUtils.getDaysInMonth(_currentMonth.year, _currentMonth.month);
    final firstDayOffset = (DateTime(_currentMonth.year, _currentMonth.month, 1).weekday - 1); // 0 = Lunes
    final bottomPad = MediaQuery.viewPaddingOf(context).bottom + 16;

    return Container(
      decoration: BoxDecoration(
        color: colors.cardBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border.all(color: colors.border, width: 1),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(20, 14, 20, bottomPad),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Píldora superior de arrastre
              Center(
                child: Container(
                  width: 44,
                  height: 4,
                  decoration: BoxDecoration(
                    color: colors.borderStrong,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // Cabecera: Título y Navegación de mes
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Guía Visual de Viáticos',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: colors.textPrimary,
                            letterSpacing: 0.3,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          monthName[0].toUpperCase() + monthName.substring(1),
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: colors.accentDeep,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: Icon(Icons.chevron_left_rounded, color: colors.textPrimary),
                        onPressed: () {
                          setState(() {
                            _currentMonth = DateTime(_currentMonth.year, _currentMonth.month - 1, 1);
                          });
                        },
                      ),
                      IconButton(
                        icon: Icon(Icons.chevron_right_rounded, color: colors.textPrimary),
                        onPressed: () {
                          final next = DateTime(_currentMonth.year, _currentMonth.month + 1, 1);
                          final now = DateTime.now();
                          if (!next.isAfter(DateTime(now.year, now.month + 1, 1))) {
                            setState(() => _currentMonth = next);
                          }
                        },
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Leyenda explicativa en badges (adaptable en pantallas angostas)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: colors.surfaceElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: colors.border),
                ),
                child: Wrap(
                  alignment: WrapAlignment.spaceAround,
                  spacing: 10,
                  runSpacing: 6,
                  children: [
                    _LegendIndicator(
                      color: colors.success,
                      label: 'Pagado',
                    ),
                    _LegendIndicator(
                      color: colors.accent,
                      label: 'Pendiente',
                    ),
                    _LegendIndicator(
                      color: colors.info,
                      label: 'Seleccionado',
                    ),
                    _LegendIndicator(
                      color: colors.textMuted,
                      label: 'Disponible',
                    ),
                    _LegendIndicator(
                      color: colors.danger,
                      label: 'Feriado',
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // Encabezado de Días de la semana (Lun, Mar, Mié...)
              const Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  _WeekDayLabel('L'),
                  _WeekDayLabel('M'),
                  _WeekDayLabel('M'),
                  _WeekDayLabel('J'),
                  _WeekDayLabel('V'),
                  _WeekDayLabel('S'),
                  _WeekDayLabel('D'),
                ],
              ),
              const SizedBox(height: 8),

              // Matriz de Días del Mes
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: firstDayOffset + daysInMonth,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 7,
                  mainAxisSpacing: 6,
                  crossAxisSpacing: 6,
                  childAspectRatio: 1.15,
                ),
                itemBuilder: (context, index) {
                  if (index < firstDayOffset) {
                    return const SizedBox.shrink();
                  }
                  final dayNumber = index - firstDayOffset + 1;
                  final dayDate = DateTime(_currentMonth.year, _currentMonth.month, dayNumber);
                  final viatico = _findViaticoForDay(dayDate);
                  final today = DateUtils.dateOnly(DateTime.now());
                  final isFuture = dayDate.isAfter(today);

                  final isStart = _rangeStart != null && DateUtils.isSameDay(dayDate, _rangeStart);
                  final isEnd = _rangeEnd != null && DateUtils.isSameDay(dayDate, _rangeEnd);
                  final inSelectedRange = _rangeStart != null &&
                      _rangeEnd != null &&
                      !dayDate.isBefore(_rangeStart!) &&
                      !dayDate.isAfter(_rangeEnd!);

                  Color bgColor = Colors.transparent;
                  Color textColor = colors.textPrimary;
                  Border? border;

                  if (viatico != null) {
                    if (viatico.isPagado) {
                      bgColor = colors.successSoft;
                      border = Border.all(color: colors.success, width: 1.2);
                      textColor = colors.success;
                    } else {
                      bgColor = colors.accentSoft;
                      border = Border.all(color: colors.accent, width: 1.2);
                      textColor = colors.accentDeep;
                    }
                  } else if (isStart || isEnd || inSelectedRange) {
                    bgColor = colors.info.withValues(alpha: 0.22);
                    border = Border.all(color: colors.info, width: 1.5);
                    textColor = colors.info;
                  } else if (isFuture) {
                    textColor = colors.textMuted.withValues(alpha: 0.45);
                  } else {
                    bgColor = colors.surfaceElevated;
                    border = Border.all(color: colors.border, width: 0.8);
                  }

                  final holiday = ChileanHolidays.getFeriadoInfo(dayDate);
                  final dayKey = ChileanHolidays.dateKey(dayDate);

                  final cell = InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => _onDayTapped(dayDate),
                    child: Container(
                      decoration: BoxDecoration(
                        color: bgColor,
                        borderRadius: BorderRadius.circular(8),
                        border: border,
                      ),
                      alignment: Alignment.center,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            '$dayNumber',
                            style: TextStyle(
                              fontWeight: (isStart || isEnd || viatico != null) ? FontWeight.bold : FontWeight.w500,
                              color: textColor,
                              fontSize: 13,
                              height: 1.05,
                            ),
                          ),
                          if (holiday != null) ...[
                            const SizedBox(height: 2),
                            Container(
                              key: Key('viaticos_holiday_dot_$dayKey'),
                              width: 4.5,
                              height: 4.5,
                              decoration: BoxDecoration(
                                color: colors.danger,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );

                  if (holiday == null) return cell;
                  return Tooltip(
                    message: '${holiday.name}${holiday.irrenunciable ? ' (Irrenunciable)' : ' (Feriado Chile)'}',
                    child: cell,
                  );
                },
              ),

              if (_selectionWarning != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: colors.dangerSoft,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: colors.danger.withValues(alpha: 0.45), width: 0.8),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline_rounded, size: 16, color: colors.danger),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _selectionWarning!,
                          style: TextStyle(color: colors.danger, fontSize: 11.5, fontWeight: FontWeight.bold),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 20),

              // Resumen de Selección y Botón de Confirmación
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Rango Elegido:', style: TextStyle(color: colors.textMuted, fontSize: 11)),
                        const SizedBox(height: 2),
                        Text(
                          _rangeStart == null
                              ? 'Ninguno'
                              : (_rangeEnd == null
                                  ? DateFormat('dd/MM/yyyy').format(_rangeStart!)
                                  : '${DateFormat('dd/MM').format(_rangeStart!)} al ${DateFormat('dd/MM/yy').format(_rangeEnd!)}'),
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _rangeStart != null ? colors.accent : colors.inputFill,
                      foregroundColor: _rangeStart != null ? colors.onAccent : colors.textMuted,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    ),
                    onPressed: _rangeStart == null ? null : _confirmSelection,
                    child: const Text('CONFIRMAR', style: TextStyle(fontWeight: FontWeight.bold, letterSpacing: 0.8)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WeekDayLabel extends StatelessWidget {
  final String label;
  const _WeekDayLabel(this.label);

  @override
  Widget build(BuildContext context) {
    final colors = context.heirlogColors;
    return SizedBox(
      width: 24,
      child: Text(
        label,
        textAlign: TextAlign.center,
        style: TextStyle(color: colors.textMuted, fontSize: 11, fontWeight: FontWeight.bold),
      ),
    );
  }
}

class _LegendIndicator extends StatelessWidget {
  final Color color;
  final String label;

  const _LegendIndicator({required this.color, required this.label});

  @override
  Widget build(BuildContext context) {
    final colors = context.heirlogColors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: TextStyle(color: colors.textSecondary, fontSize: 11, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}

