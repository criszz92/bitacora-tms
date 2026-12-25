import 'package:flutter/material.dart';
import '../theme/app_theme.dart';
import '../utils/chilean_holidays.dart';

/// Cabeceras oficiales de semana en Chile: Lunes a Domingo (`L M M J V S D`).
const List<String> kHeirlogWeekdayHeaders = <String>[
  'L',
  'M',
  'M',
  'J',
  'V',
  'S',
  'D',
];

const List<String> _kWeekdayShortNames = <String>[
  'Lun',
  'Mar',
  'Mié',
  'Jue',
  'Vie',
  'Sáb',
  'Dom',
];

const List<String> _kMonthNames = <String>[
  'Enero',
  'Febrero',
  'Marzo',
  'Abril',
  'Mayo',
  'Junio',
  'Julio',
  'Agosto',
  'Septiembre',
  'Octubre',
  'Noviembre',
  'Diciembre',
];

const List<String> _kMonthShortNames = <String>[
  'Ene',
  'Feb',
  'Mar',
  'Abr',
  'May',
  'Jun',
  'Jul',
  'Ago',
  'Sep',
  'Oct',
  'Nov',
  'Dic',
];

enum HeirlogDatePickerMode { single, range }

/// Formatea una fecha calendario al estándar chileno `DD/MM/YYYY`.
String formatChileanDate(DateTime date) =>
    '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year.toString().padLeft(4, '0')}';

/// Formatea una fecha con día abreviado en español chileno (ej. `Vie 18/09/2026`).
String formatChileanDateWithWeekday(DateTime date) =>
    '${_kWeekdayShortNames[date.weekday - 1]} ${formatChileanDate(date)}';

DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

DateTime _clampDate(DateTime value, DateTime minDate, DateTime maxDate) {
  final v = _dateOnly(value);
  if (v.isBefore(minDate)) return minDate;
  if (v.isAfter(maxDate)) return maxDate;
  return v;
}

HeirlogColors _resolveHeirlogColors(BuildContext context) {
  final ext = Theme.of(context).extension<HeirlogColors>();
  if (ext != null) return ext;
  return Theme.of(context).brightness == Brightness.dark
      ? HeirlogColors.dark
      : HeirlogColors.light;
}

/// Selector de fecha único unificado de HEIRLOG TMS (Web + APK):
/// - Semana estricta de **Lunes a Domingo** (`L M M J V S D`).
/// - Localización completa en español de Chile (`DD/MM/YYYY`, cero textos en inglés).
/// - Resalta visualmente todos los feriados oficiales de Chile ([ChileanHolidays])
///   con su nombre legal como guía visual, manteniéndolos **100% seleccionables**
///   para operación continua en ruta.
Future<DateTime?> showHeirlogDatePicker({
  required BuildContext context,
  required DateTime initialDate,
  required DateTime firstDate,
  required DateTime lastDate,
  String? helpText,
  String? confirmText,
  String? cancelText,
  DateTime? currentDate,
}) {
  return showDialog<DateTime>(
    context: context,
    builder: (ctx) => HeirlogDatePickerDialog(
      mode: HeirlogDatePickerMode.single,
      initialDate: initialDate,
      firstDate: firstDate,
      lastDate: lastDate,
      helpText: helpText,
      confirmText: confirmText,
      cancelText: cancelText,
      currentDate: currentDate,
    ),
  );
}

/// Selector de rango de fechas unificado de HEIRLOG TMS (Web + APK):
/// - Semana estricta de **Lunes a Domingo** (`L M M J V S D`).
/// - Destaca feriados oficiales de Chile manteniendo selección habilitada.
/// - Responsive en escritorio y móvil `390×844` sin `RenderFlex overflow`.
Future<DateTimeRange?> showHeirlogDateRangePicker({
  required BuildContext context,
  required DateTime firstDate,
  required DateTime lastDate,
  DateTimeRange? initialDateRange,
  String? helpText,
  String? confirmText,
  String? cancelText,
  DateTime? currentDate,
}) {
  return showDialog<DateTimeRange>(
    context: context,
    builder: (ctx) => HeirlogDatePickerDialog(
      mode: HeirlogDatePickerMode.range,
      initialDate: initialDateRange?.start ?? currentDate ?? DateTime.now(),
      initialDateRange: initialDateRange,
      firstDate: firstDate,
      lastDate: lastDate,
      helpText: helpText,
      confirmText: confirmText,
      cancelText: cancelText,
      currentDate: currentDate,
    ),
  );
}

/// Diálogo interactivo de calendario chileno compartido entre [showHeirlogDatePicker]
/// y [showHeirlogDateRangePicker].
class HeirlogDatePickerDialog extends StatefulWidget {
  final HeirlogDatePickerMode mode;
  final DateTime initialDate;
  final DateTimeRange? initialDateRange;
  final DateTime firstDate;
  final DateTime lastDate;
  final String? helpText;
  final String? confirmText;
  final String? cancelText;
  final DateTime? currentDate;

  const HeirlogDatePickerDialog({
    super.key,
    this.mode = HeirlogDatePickerMode.single,
    required this.initialDate,
    this.initialDateRange,
    required this.firstDate,
    required this.lastDate,
    this.helpText,
    this.confirmText,
    this.cancelText,
    this.currentDate,
  });

  @override
  State<HeirlogDatePickerDialog> createState() => _HeirlogDatePickerDialogState();
}

class _HeirlogDatePickerDialogState extends State<HeirlogDatePickerDialog> {
  late final DateTime _firstDay;
  late final DateTime _lastDay;
  late final DateTime _today;
  late DateTime _displayedMonth;

  DateTime? _selectedSingle;
  DateTime? _rangeStart;
  DateTime? _rangeEnd;
  bool _showingYearPicker = false;

  bool get _isRange => widget.mode == HeirlogDatePickerMode.range;

  @override
  void initState() {
    super.initState();
    final rawFirst = _dateOnly(widget.firstDate);
    final rawLast = _dateOnly(widget.lastDate);
    _firstDay = rawFirst.isAfter(rawLast) ? rawLast : rawFirst;
    _lastDay = rawLast.isBefore(rawFirst) ? rawFirst : rawLast;
    _today = _dateOnly(widget.currentDate ?? DateTime.now());

    if (_isRange) {
      if (widget.initialDateRange != null) {
        final s = _clampDate(widget.initialDateRange!.start, _firstDay, _lastDay);
        final e = _clampDate(widget.initialDateRange!.end, _firstDay, _lastDay);
        if (e.isBefore(s)) {
          _rangeStart = e;
          _rangeEnd = s;
        } else {
          _rangeStart = s;
          _rangeEnd = e;
        }
        _displayedMonth = DateTime(_rangeStart!.year, _rangeStart!.month, 1);
      } else {
        final anchor = _clampDate(widget.initialDate, _firstDay, _lastDay);
        _rangeStart = anchor;
        _rangeEnd = anchor;
        _displayedMonth = DateTime(anchor.year, anchor.month, 1);
      }
    } else {
      _selectedSingle = _clampDate(widget.initialDate, _firstDay, _lastDay);
      _displayedMonth = DateTime(_selectedSingle!.year, _selectedSingle!.month, 1);
    }
  }

  bool _isOutOfRange(DateTime day) =>
      day.isBefore(_firstDay) || day.isAfter(_lastDay);

  bool get _canGoPrevMonth {
    final prevMonthEnd = DateTime(_displayedMonth.year, _displayedMonth.month, 0);
    return !prevMonthEnd.isBefore(_firstDay);
  }

  bool get _canGoNextMonth {
    final nextMonthStart =
        DateTime(_displayedMonth.year, _displayedMonth.month + 1, 1);
    return !nextMonthStart.isAfter(_lastDay);
  }

  bool get _canJumpToToday => !_isOutOfRange(_today);

  void _goPrevMonth() {
    if (!_canGoPrevMonth) return;
    setState(() {
      _displayedMonth = DateTime(_displayedMonth.year, _displayedMonth.month - 1, 1);
    });
  }

  void _goNextMonth() {
    if (!_canGoNextMonth) return;
    setState(() {
      _displayedMonth = DateTime(_displayedMonth.year, _displayedMonth.month + 1, 1);
    });
  }

  void _jumpToToday() {
    if (!_canJumpToToday) return;
    setState(() {
      _showingYearPicker = false;
      _displayedMonth = DateTime(_today.year, _today.month, 1);
      if (_isRange) {
        _rangeStart = _today;
        _rangeEnd = _today;
      } else {
        _selectedSingle = _today;
      }
    });
  }

  void _onDayTapped(DateTime day) {
    if (_isOutOfRange(day)) return;
    setState(() {
      _showingYearPicker = false;
      if (_isRange) {
        if (_rangeStart == null || _rangeEnd != null) {
          _rangeStart = day;
          _rangeEnd = null;
        } else {
          if (day.isBefore(_rangeStart!)) {
            _rangeEnd = _rangeStart;
            _rangeStart = day;
          } else {
            _rangeEnd = day;
          }
        }
      } else {
        _selectedSingle = day;
      }
    });
  }

  void _onSelectYear(int year) {
    var targetMonth = DateTime(year, _displayedMonth.month, 1);
    final minMonth = DateTime(_firstDay.year, _firstDay.month, 1);
    final maxMonth = DateTime(_lastDay.year, _lastDay.month, 1);
    if (targetMonth.isBefore(minMonth)) targetMonth = minMonth;
    if (targetMonth.isAfter(maxMonth)) targetMonth = maxMonth;
    setState(() {
      _displayedMonth = targetMonth;
      _showingYearPicker = false;
    });
  }

  void _confirm() {
    if (_isRange) {
      if (_rangeStart == null) return;
      final start = _rangeStart!;
      final end = _rangeEnd ?? start;
      Navigator.of(context).pop(DateTimeRange(start: start, end: end));
    } else {
      if (_selectedSingle == null) return;
      Navigator.of(context).pop(_selectedSingle!);
    }
  }

  List<ChileanHolidayInfo> _holidaysInSelectedRange() {
    if (!_isRange || _rangeStart == null) return const [];
    final end = _rangeEnd ?? _rangeStart!;
    final days = ChileanHolidays.getCalendarDaysInclusive(_rangeStart!, end);
    final found = <ChileanHolidayInfo>[];
    for (final d in days) {
      final info = ChileanHolidays.getFeriadoInfo(d);
      if (info != null) found.add(info);
    }
    return found;
  }

  @override
  Widget build(BuildContext context) {
    final colors = _resolveHeirlogColors(context);
    final screenSize = MediaQuery.sizeOf(context);
    final isNarrow = screenSize.width < 520;
    final monthLabel =
        '${_kMonthNames[_displayedMonth.month - 1]} ${_displayedMonth.year}';
    final monthHolidays = ChileanHolidays.getFeriadosInMonth(
      _displayedMonth.year,
      _displayedMonth.month,
    );

    final String headerTitle = widget.helpText?.trim().isNotEmpty == true
        ? widget.helpText!.trim()
        : (_isRange ? 'Seleccionar rango de fechas' : 'Seleccionar fecha');

    final String selectionSummary;
    if (_isRange) {
      if (_rangeStart == null) {
        selectionSummary = 'Elige inicio y término';
      } else if (_rangeEnd == null) {
        selectionSummary = '${formatChileanDate(_rangeStart!)} · elige término';
      } else {
        selectionSummary =
            '${formatChileanDate(_rangeStart!)} – ${formatChileanDate(_rangeEnd!)}';
      }
    } else {
      selectionSummary = _selectedSingle != null
          ? formatChileanDateWithWeekday(_selectedSingle!)
          : 'Sin fecha';
    }

    return Dialog(
      backgroundColor: colors.cardBg,
      surfaceTintColor: Colors.transparent,
      insetPadding: EdgeInsets.symmetric(
        horizontal: isNarrow ? 12 : 24,
        vertical: isNarrow ? 14 : 24,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: colors.borderStrong),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 392,
          maxHeight: screenSize.height * 0.90,
        ),
        child: SafeArea(
          top: false,
          bottom: false,
          child: SingleChildScrollView(
            padding: EdgeInsets.all(isNarrow ? 14 : 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ── Cabecera: título, fecha seleccionada en DD/MM/YYYY y botón Hoy ──
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            headerTitle.toUpperCase(),
                            style: TextStyle(
                              color: colors.textMuted,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.9,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            selectionSummary,
                            key: const Key('heirlog_picker_summary'),
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: isNarrow ? 17 : 19,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_canJumpToToday) ...[
                      const SizedBox(width: 8),
                      TextButton(
                        key: const Key('heirlog_picker_today_btn'),
                        style: TextButton.styleFrom(
                          backgroundColor: colors.accentSoft,
                          foregroundColor: colors.accentDeep,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        onPressed: _jumpToToday,
                        child: const Text(
                          'Hoy',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),

                Divider(height: 20, color: colors.border),

                // ── Barra de navegación de Mes / Selector de Año ──
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        key: const Key('heirlog_picker_month_year'),
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => setState(
                          () => _showingYearPicker = !_showingYearPicker,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 6,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  monthLabel,
                                  style: TextStyle(
                                    color: colors.textPrimary,
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                _showingYearPicker
                                    ? Icons.arrow_drop_up_rounded
                                    : Icons.arrow_drop_down_rounded,
                                color: colors.accentDeep,
                                size: 22,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (!_showingYearPicker) ...[
                      IconButton(
                        key: const Key('heirlog_picker_prev_month'),
                        tooltip: 'Mes anterior',
                        visualDensity: VisualDensity.compact,
                        onPressed: _canGoPrevMonth ? _goPrevMonth : null,
                        icon: Icon(
                          Icons.chevron_left_rounded,
                          color: _canGoPrevMonth
                              ? colors.textPrimary
                              : colors.textMuted.withValues(alpha: 0.35),
                        ),
                      ),
                      IconButton(
                        key: const Key('heirlog_picker_next_month'),
                        tooltip: 'Mes siguiente',
                        visualDensity: VisualDensity.compact,
                        onPressed: _canGoNextMonth ? _goNextMonth : null,
                        icon: Icon(
                          Icons.chevron_right_rounded,
                          color: _canGoNextMonth
                              ? colors.textPrimary
                              : colors.textMuted.withValues(alpha: 0.35),
                        ),
                      ),
                    ],
                  ],
                ),

                const SizedBox(height: 8),

                // ── Cuerpo: Selector de año o grilla mensual L→D ──
                if (_showingYearPicker)
                  _buildYearGrid(colors)
                else ...[
                  // Cabecera semanal estricta: Lunes → Domingo
                  Row(
                    key: const Key('heirlog_picker_weekdays_row'),
                    children: List<Widget>.generate(7, (idx) {
                      final isSunday = idx == 6;
                      return Expanded(
                        child: Center(
                          child: Text(
                            kHeirlogWeekdayHeaders[idx],
                            key: Key('heirlog_weekday_$idx'),
                            style: TextStyle(
                              color: isSunday
                                  ? colors.danger.withValues(alpha: 0.85)
                                  : colors.textMuted,
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      );
                    }),
                  ),
                  const SizedBox(height: 6),
                  _buildMonthGrid(colors, isNarrow),
                ],

                const SizedBox(height: 12),

                // ── Guía visual de Feriados de Chile (siempre seleccionables) ──
                _buildHolidayGuidance(colors, monthHolidays),

                const SizedBox(height: 10),

                // ── Leyenda cromática compacta (responsive con Wrap) ──
                Wrap(
                  spacing: 12,
                  runSpacing: 6,
                  children: [
                    _LegendDot(
                      color: colors.danger,
                      label: 'Feriado Chile (seleccionable)',
                      textColor: colors.textSecondary,
                    ),
                    _LegendDot(
                      color: colors.accent,
                      label: 'Seleccionado',
                      textColor: colors.textSecondary,
                    ),
                    _LegendDot(
                      color: colors.accent,
                      outlined: true,
                      label: 'Hoy',
                      textColor: colors.textSecondary,
                    ),
                  ],
                ),

                const SizedBox(height: 14),

                // ── Acciones en español ──
                Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    TextButton(
                      key: const Key('heirlog_picker_cancel'),
                      onPressed: () => Navigator.of(context).pop(null),
                      child: Text(
                        widget.cancelText ?? 'Cancelar',
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    ElevatedButton(
                      key: const Key('heirlog_picker_confirm'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: colors.accent,
                        foregroundColor: colors.onAccent,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 10,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      onPressed: (_isRange
                              ? _rangeStart != null
                              : _selectedSingle != null)
                          ? _confirm
                          : null,
                      child: Text(
                        widget.confirmText ?? 'Aceptar',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildYearGrid(HeirlogColors colors) {
    final totalYears = (_lastDay.year - _firstDay.year) + 1;
    final years = List<int>.generate(totalYears, (i) => _firstDay.year + i);

    return SizedBox(
      height: 224,
      child: GridView.builder(
        key: const Key('heirlog_picker_year_grid'),
        itemCount: years.length,
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 4,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          childAspectRatio: 2.1,
        ),
        itemBuilder: (context, idx) {
          final year = years[idx];
          final isCurrent = year == _displayedMonth.year;
          return InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => _onSelectYear(year),
            child: Container(
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: isCurrent ? colors.accent : colors.surfaceElevated,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: isCurrent ? colors.accent : colors.border,
                ),
              ),
              child: Text(
                '$year',
                style: TextStyle(
                  color: isCurrent ? colors.onAccent : colors.textPrimary,
                  fontSize: 13,
                  fontWeight: isCurrent ? FontWeight.w800 : FontWeight.w600,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildMonthGrid(HeirlogColors colors, bool isNarrow) {
    final year = _displayedMonth.year;
    final month = _displayedMonth.month;
    final daysInMonth = DateUtils.getDaysInMonth(year, month);
    // Offset estricto Chile: Lunes = 0, Martes = 1, ..., Domingo = 6
    final firstDayOffset = DateTime(year, month, 1).weekday - 1;
    final totalSlots = firstDayOffset + daysInMonth;
    final rowCount = (totalSlots / 7).ceil();
    final cellHeight = isNarrow ? 38.0 : 40.0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: List<Widget>.generate(rowCount, (row) {
        return Padding(
          padding: EdgeInsets.only(bottom: row == rowCount - 1 ? 0 : 4),
          child: Row(
            children: List<Widget>.generate(7, (col) {
              final slotIndex = row * 7 + col;
              if (slotIndex < firstDayOffset ||
                  slotIndex >= firstDayOffset + daysInMonth) {
                return Expanded(child: SizedBox(height: cellHeight));
              }

              final dayNum = slotIndex - firstDayOffset + 1;
              final dayDate = DateTime(year, month, dayNum);
              final dayKey = ChileanHolidays.dateKey(dayDate);
              final holiday = ChileanHolidays.getFeriadoInfo(dayDate);
              final isDisabled = _isOutOfRange(dayDate);
              final isToday = DateUtils.isSameDay(dayDate, _today);
              final isSunday = dayDate.weekday == DateTime.sunday;

              final bool isSelectedEndpoint;
              final bool isInRange;
              if (_isRange) {
                final isStart = _rangeStart != null &&
                    DateUtils.isSameDay(dayDate, _rangeStart);
                final isEnd = _rangeEnd != null &&
                    DateUtils.isSameDay(dayDate, _rangeEnd);
                isSelectedEndpoint = isStart || isEnd;
                isInRange = _rangeStart != null &&
                    _rangeEnd != null &&
                    !dayDate.isBefore(_rangeStart!) &&
                    !dayDate.isAfter(_rangeEnd!);
              } else {
                isSelectedEndpoint = _selectedSingle != null &&
                    DateUtils.isSameDay(dayDate, _selectedSingle);
                isInRange = false;
              }

              Color bgColor = Colors.transparent;
              Color textColor = colors.textPrimary;
              Border? border;
              FontWeight fontWeight = FontWeight.w500;

              if (isDisabled) {
                textColor = colors.textMuted.withValues(alpha: 0.35);
                if (holiday != null) {
                  bgColor = colors.dangerSoft.withValues(alpha: 0.45);
                }
              } else if (isSelectedEndpoint) {
                bgColor = colors.accent;
                textColor = colors.onAccent;
                fontWeight = FontWeight.w800;
                if (holiday != null) {
                  border = Border.all(color: colors.danger, width: 1.8);
                }
              } else if (isInRange) {
                bgColor = colors.accentSoft;
                textColor = holiday != null ? colors.danger : colors.textPrimary;
                fontWeight = FontWeight.w700;
                if (holiday != null) {
                  border = Border.all(
                    color: colors.danger.withValues(alpha: 0.65),
                    width: 1.1,
                  );
                }
              } else if (holiday != null) {
                bgColor = colors.dangerSoft;
                textColor = colors.danger;
                fontWeight = FontWeight.w800;
                border = Border.all(
                  color: colors.danger.withValues(alpha: 0.70),
                  width: 1.2,
                );
              } else if (isToday) {
                bgColor = colors.surfaceElevated;
                textColor = colors.accentDeep;
                fontWeight = FontWeight.w800;
                border = Border.all(color: colors.accent, width: 1.3);
              } else if (isSunday) {
                textColor = colors.danger.withValues(alpha: 0.80);
                fontWeight = FontWeight.w600;
              }

              final tooltipMsg = holiday != null
                  ? '${formatChileanDate(dayDate)} · ${holiday.name}'
                      '${holiday.irrenunciable ? ' (Irrenunciable)' : ''}'
                  : formatChileanDate(dayDate);

              return Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Tooltip(
                    message: tooltipMsg,
                    child: InkWell(
                      key: Key('heirlog_day_$dayKey'),
                      borderRadius: BorderRadius.circular(9),
                      onTap: isDisabled ? null : () => _onDayTapped(dayDate),
                      child: Container(
                        height: cellHeight,
                        decoration: BoxDecoration(
                          color: bgColor,
                          borderRadius: BorderRadius.circular(9),
                          border: border,
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              '$dayNum',
                              style: TextStyle(
                                color: textColor,
                                fontSize: 13,
                                fontWeight: fontWeight,
                                height: 1.05,
                              ),
                            ),
                            if (holiday != null) ...[
                              const SizedBox(height: 2),
                              Container(
                                key: Key('heirlog_holiday_dot_$dayKey'),
                                width: 4.5,
                                height: 4.5,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: isSelectedEndpoint
                                      ? colors.onAccent
                                      : colors.danger,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
        );
      }),
    );
  }

  Widget _buildHolidayGuidance(
    HeirlogColors colors,
    List<ChileanHolidayInfo> monthHolidays,
  ) {
    if (_isRange) {
      final inRange = _holidaysInSelectedRange();
      if (inRange.isNotEmpty) {
        final preview = inRange
            .take(3)
            .map(
              (h) =>
                  '${h.date.day.toString().padLeft(2, '0')}/${h.date.month.toString().padLeft(2, '0')} ${h.name}',
            )
            .join(' · ');
        final extra = inRange.length > 3 ? ' (+${inRange.length - 3})' : '';
        return _HolidayBannerCard(
          colors: colors,
          title: 'Feriado(s) en rango (${inRange.length}): $preview$extra',
          subtitle: 'Fechas feriadas habilitadas para operación en ruta.',
        );
      }
    } else if (_selectedSingle != null) {
      final selectedHoliday = ChileanHolidays.getFeriadoInfo(_selectedSingle!);
      if (selectedHoliday != null) {
        return _HolidayBannerCard(
          colors: colors,
          title:
              'Feriado Chile · ${formatChileanDate(selectedHoliday.date)} · ${selectedHoliday.name}',
          subtitle: selectedHoliday.irrenunciable
              ? 'Feriado legal irrenunciable · Seleccionable para operación en ruta.'
              : 'Feriado legal nacional · Seleccionable para operación en ruta.',
          irrenunciable: selectedHoliday.irrenunciable,
        );
      }
    }

    if (monthHolidays.isEmpty) {
      return const SizedBox.shrink();
    }

    // Guía visual de feriados presentes en el mes visible (tap para seleccionar si está en rango)
    return Container(
      key: const Key('heirlog_month_holidays_strip'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: colors.surfaceElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'FERIADOS DEL MES (SELECCIONABLES)',
            style: TextStyle(
              color: colors.danger,
              fontSize: 9.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.7,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: monthHolidays.map((h) {
              final disabled = _isOutOfRange(h.date);
              final label =
                  '${h.date.day} ${_kMonthShortNames[h.date.month - 1]} · ${h.name}';
              return InkWell(
                borderRadius: BorderRadius.circular(7),
                onTap: disabled ? null : () => _onDayTapped(h.date),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                  decoration: BoxDecoration(
                    color: colors.dangerSoft,
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(
                      color: colors.danger.withValues(alpha: 0.40),
                    ),
                  ),
                  child: Text(
                    label,
                    style: TextStyle(
                      color: disabled
                          ? colors.textMuted
                          : colors.danger,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }
}

class _HolidayBannerCard extends StatelessWidget {
  final HeirlogColors colors;
  final String title;
  final String subtitle;
  final bool irrenunciable;

  const _HolidayBannerCard({
    required this.colors,
    required this.title,
    required this.subtitle,
    this.irrenunciable = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('heirlog_holiday_banner'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: colors.dangerSoft,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.danger.withValues(alpha: 0.55)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.flag_rounded, color: colors.danger, size: 17),
          const SizedBox(width: 8),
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
                      title,
                      style: TextStyle(
                        color: colors.danger,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (irrenunciable)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: colors.danger,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          'IRRENUNCIABLE',
                          style: TextStyle(
                            color: colors.cardBg,
                            fontSize: 8.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.4,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 10.5,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  final Color color;
  final String label;
  final Color textColor;
  final bool outlined;

  const _LegendDot({
    required this.color,
    required this.label,
    required this.textColor,
    this.outlined = false,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: outlined ? Colors.transparent : color,
            border: outlined ? Border.all(color: color, width: 1.5) : null,
          ),
        ),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            label,
            style: TextStyle(
              color: textColor,
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}
