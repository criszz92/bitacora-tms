/// Metadata de un feriado legal oficial de Chile.
class ChileanHolidayInfo {
  final DateTime date;
  final String name;
  final bool irrenunciable;

  const ChileanHolidayInfo({
    required this.date,
    required this.name,
    this.irrenunciable = false,
  });
}

/// Utilidad oficial para cálculo dinámico de feriados y días hábiles comerciales en Chile (`CNT-018`).
/// Regla estricta: Lunes a Sábado, excluyendo Domingos y Feriados legales nacionales de Chile.
/// Toda aritmética de fechas calendario usa `DateTime(y, m, d + 1)` (inmune a cambios de hora DST).
class ChileanHolidays {
  static final Map<int, Set<String>> _cacheByYear = {};
  static final Map<int, Map<String, ChileanHolidayInfo>> _infoCacheByYear = {};

  /// Formatea fecha calendario como `YYYY-MM-DD`.
  static String dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  /// Calcula el Domingo de Pascua (algoritmo gregoriano anónimo / Computus) para cualquier [year].
  static DateTime computeEasterSunday(int year) {
    final int a = year % 19;
    final int b = year ~/ 100;
    final int c = year % 100;
    final int d = b ~/ 4;
    final int e = b % 4;
    final int f = (b + 8) ~/ 25;
    final int g = (b - f + 1) ~/ 3;
    final int h = (19 * a + b - d - g + 15) % 30;
    final int i = c ~/ 4;
    final int k = c % 4;
    final int l = (32 + 2 * e + 2 * i - h - k) % 7;
    final int m = (a + 11 * h + 22 * l) ~/ 451;
    final int month = (h + l - 7 * m + 114) ~/ 31;
    final int day = ((h + l - 7 * m + 114) % 31) + 1;
    return DateTime(year, month, day);
  }

  /// Aplica la regla de lunes trasladables (Ley N° 19.668: San Pedro y San Pablo / Encuentro de Dos Mundos):
  /// - Martes, Miércoles o Jueves → lunes inmediatamente anterior.
  /// - Viernes → lunes inmediatamente siguiente.
  /// - Lunes, Sábado o Domingo → se mantiene en la misma fecha.
  static DateTime _applyLey19668(DateTime baseDate) {
    switch (baseDate.weekday) {
      case DateTime.tuesday:
        return DateTime(baseDate.year, baseDate.month, baseDate.day - 1);
      case DateTime.wednesday:
        return DateTime(baseDate.year, baseDate.month, baseDate.day - 2);
      case DateTime.thursday:
        return DateTime(baseDate.year, baseDate.month, baseDate.day - 3);
      case DateTime.friday:
        return DateTime(baseDate.year, baseDate.month, baseDate.day + 3);
      default:
        return baseDate;
    }
  }

  /// Aplica la regla del Día de las Iglesias Evangélicas (Ley N° 20.299, 31 de octubre):
  /// - Si cae martes → se traslada al viernes inmediatamente anterior (27 oct).
  /// - Si cae miércoles → se traslada al viernes inmediatamente siguiente (2 nov).
  static DateTime _applyIglesiasEvangelicas(int year) {
    final oct31 = DateTime(year, 10, 31);
    if (oct31.weekday == DateTime.tuesday) {
      return DateTime(year, 10, 27);
    }
    if (oct31.weekday == DateTime.wednesday) {
      return DateTime(year, 11, 2);
    }
    return oct31;
  }

  /// Día Nacional de los Pueblos Indígenas (Ley N° 21.357, solsticio de invierno austral en Chile).
  static DateTime _computePueblosIndigenas(int year) {
    // Tabla astronómica exacta (hora local Chile CLT UTC-4) 2024..2035 y patrón de ciclo bisiesto
    const june20Years = {2024, 2025, 2028, 2029, 2032, 2033};
    const june21Years = {2026, 2027, 2030, 2031, 2034, 2035};
    if (june20Years.contains(year)) return DateTime(year, 6, 20);
    if (june21Years.contains(year)) return DateTime(year, 6, 21);
    final mod4 = year % 4;
    return DateTime(year, 6, (mod4 == 0 || mod4 == 1) ? 20 : 21);
  }

  /// Calcula dinámicamente los feriados nacionales oficiales de Chile con nombre legal
  /// para cualquier [year], indexados por `dateKey` (`YYYY-MM-DD`).
  static Map<String, ChileanHolidayInfo> getFeriadosMapForYear(int year) {
    return _infoCacheByYear.putIfAbsent(year, () {
      final easter = computeEasterSunday(year);
      final viernesSanto = DateTime(easter.year, easter.month, easter.day - 2);
      final sabadoSanto = DateTime(easter.year, easter.month, easter.day - 1);
      final sep18 = DateTime(year, 9, 18);
      final sep19 = DateTime(year, 9, 19);

      final items = <ChileanHolidayInfo>[
        ChileanHolidayInfo(
          date: DateTime(year, 1, 1),
          name: 'Año Nuevo',
          irrenunciable: true,
        ),
        ChileanHolidayInfo(date: viernesSanto, name: 'Viernes Santo'),
        ChileanHolidayInfo(date: sabadoSanto, name: 'Sábado Santo'),
        ChileanHolidayInfo(
          date: DateTime(year, 5, 1),
          name: 'Día Internacional del Trabajo',
          irrenunciable: true,
        ),
        ChileanHolidayInfo(
          date: DateTime(year, 5, 21),
          name: 'Día de las Glorias Navales',
        ),
        ChileanHolidayInfo(
          date: _computePueblosIndigenas(year),
          name: 'Día Nacional de los Pueblos Indígenas',
        ),
        ChileanHolidayInfo(
          date: _applyLey19668(DateTime(year, 6, 29)),
          name: 'San Pedro y San Pablo',
        ),
        ChileanHolidayInfo(
          date: DateTime(year, 7, 16),
          name: 'Día de la Virgen del Carmen',
        ),
        ChileanHolidayInfo(
          date: DateTime(year, 8, 15),
          name: 'Asunción de la Virgen',
        ),
        ChileanHolidayInfo(
          date: sep18,
          name: 'Independencia Nacional',
          irrenunciable: true,
        ),
        ChileanHolidayInfo(
          date: sep19,
          name: 'Día de las Glorias del Ejército',
          irrenunciable: true,
        ),
        ChileanHolidayInfo(
          date: _applyLey19668(DateTime(year, 10, 12)),
          name: 'Encuentro de Dos Mundos',
        ),
        ChileanHolidayInfo(
          date: _applyIglesiasEvangelicas(year),
          name: 'Día de las Iglesias Evangélicas',
        ),
        ChileanHolidayInfo(
          date: DateTime(year, 11, 1),
          name: 'Día de Todos los Santos',
        ),
        ChileanHolidayInfo(
          date: DateTime(year, 12, 8),
          name: 'Inmaculada Concepción',
        ),
        ChileanHolidayInfo(
          date: DateTime(year, 12, 25),
          name: 'Navidad',
          irrenunciable: true,
        ),
      ];

      // Ley 20.215 y Ley 20.983 (feriados adicionales de Fiestas Patrias)
      if (sep18.weekday == DateTime.tuesday ||
          sep18.weekday == DateTime.saturday) {
        items.add(
          ChileanHolidayInfo(
            date: DateTime(year, 9, 17),
            name: 'Feriado Adicional Fiestas Patrias',
          ),
        );
      }
      if (sep19.weekday == DateTime.thursday) {
        items.add(
          ChileanHolidayInfo(
            date: DateTime(year, 9, 20),
            name: 'Feriado Adicional Fiestas Patrias',
          ),
        );
      }

      return {for (final item in items) dateKey(item.date): item};
    });
  }

  /// Calcula dinámicamente los feriados nacionales oficiales de Chile para cualquier [year].
  /// Incluye siempre 18 y 19 de septiembre (irrenunciables) y feriados adicionales de Fiestas Patrias
  /// (Ley 20.215 / Ley 20.983: 17 o 20 de septiembre cuando corresponde).
  static Set<DateTime> getFeriadosForYear(int year) {
    return getFeriadosMapForYear(year).values.map((e) => e.date).toSet();
  }

  static Set<String> _holidayKeysForYear(int year) {
    return _cacheByYear.putIfAbsent(
      year,
      () => getFeriadosMapForYear(year).keys.toSet(),
    );
  }

  /// Retorna la ficha legal del feriado chileno para [date], o `null` si no es feriado.
  static ChileanHolidayInfo? getFeriadoInfo(DateTime date) {
    return getFeriadosMapForYear(date.year)[dateKey(date)];
  }

  /// Retorna el nombre del feriado chileno para [date], o `null` si no es feriado.
  static String? getFeriadoNombre(DateTime date) => getFeriadoInfo(date)?.name;

  /// Lista cronológica de feriados oficiales de Chile presentes en `[year, month]`.
  static List<ChileanHolidayInfo> getFeriadosInMonth(int year, int month) {
    final list = getFeriadosMapForYear(year)
        .values
        .where((h) => h.date.month == month)
        .toList()
      ..sort((a, b) => a.date.day.compareTo(b.date.day));
    return list;
  }

  /// Verifica si una fecha dada es feriado oficial en Chile (dinámico para cualquier año).
  static bool isFeriado(DateTime date) {
    return _holidayKeysForYear(date.year).contains(dateKey(date));
  }

  /// Verifica si un día es hábil operativo en Chile para transporte (Lunes a Sábado, no feriado).
  static bool isDiaHabilTransporte(DateTime date) {
    if (date.weekday == DateTime.sunday) return false;
    return !isFeriado(date);
  }

  /// Genera todos los días calendario en `[start, end]` usando `DateTime(y, m, d + 1)`
  /// (100% inmune a cambios de hora DST en Chile). Retorna lista vacía si `end < start`.
  static List<DateTime> getCalendarDaysInclusive(DateTime start, DateTime end) {
    DateTime curr = DateTime(start.year, start.month, start.day);
    final limit = DateTime(end.year, end.month, end.day);
    if (limit.isBefore(curr)) return const [];

    final days = <DateTime>[];
    while (!curr.isAfter(limit)) {
      days.add(curr);
      curr = DateTime(curr.year, curr.month, curr.day + 1);
    }
    return days;
  }

  /// Cuenta los días calendario inclusivos entre [start] y [end] sin verse afectado por DST
  /// (días de 23h en septiembre o 25h en abril). Retorna `0` si `end < start`.
  static int calendarDaysCountInclusive(DateTime start, DateTime end) {
    final sUtc = DateTime.utc(start.year, start.month, start.day);
    final eUtc = DateTime.utc(end.year, end.month, end.day);
    if (eUtc.isBefore(sUtc)) return 0;
    return eUtc.difference(sUtc).inDays + 1;
  }

  /// Calcula los días hábiles de transporte (Lunes a Sábado sin feriados) en un mes completo.
  static int getDiasHabilesMes(int year, int month) {
    final daysInMonth = DateTime(year, month + 1, 0).day;
    int count = 0;
    for (int d = 1; d <= daysInMonth; d++) {
      if (isDiaHabilTransporte(DateTime(year, month, d))) {
        count++;
      }
    }
    return count;
  }

  /// Calcula los días hábiles detenidos entre dos fechas (inclusive),
  /// con opción de intersectar contra una ventana mensual `[clampStart, clampEnd]` (`CNT-018`).
  static int getDiasDetenidosHabiles(
    DateTime start,
    DateTime? end, {
    DateTime? clampStart,
    DateTime? clampEnd,
  }) {
    final actualEnd = end ?? DateTime.now();
    DateTime curr = DateTime(start.year, start.month, start.day);
    DateTime limit = DateTime(actualEnd.year, actualEnd.month, actualEnd.day);

    if (limit.isBefore(curr)) return 0;

    if (clampStart != null) {
      final cStart = DateTime(clampStart.year, clampStart.month, clampStart.day);
      if (curr.isBefore(cStart)) curr = cStart;
    }
    if (clampEnd != null) {
      final cEnd = DateTime(clampEnd.year, clampEnd.month, clampEnd.day);
      if (limit.isAfter(cEnd)) limit = cEnd;
    }

    if (curr.isAfter(limit)) return 0;

    int days = 0;
    while (!curr.isAfter(limit)) {
      if (isDiaHabilTransporte(curr)) {
        days++;
      }
      curr = DateTime(curr.year, curr.month, curr.day + 1);
    }
    return days;
  }
}

