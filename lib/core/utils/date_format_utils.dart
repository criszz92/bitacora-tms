import 'package:intl/intl.dart';

/// Helpers centralizados de fecha y hora en formato chileno (`es_CL`)
/// y reloj obligatorio de **24 horas** (`HH:mm`, cero AM/PM) en toda la plataforma.
class DateFormatUtils {
  DateFormatUtils._();

  static const String defaultLocale = 'es_CL';

  static final DateFormat time24h = DateFormat('HH:mm', defaultLocale);
  static final DateFormat dateOnly = DateFormat('dd/MM/yyyy', defaultLocale);
  static final DateFormat dateTime24h =
      DateFormat('dd/MM/yyyy HH:mm', defaultLocale);

  static String formatTime24h(DateTime dateTime) =>
      time24h.format(dateTime.toLocal());

  static String formatDate(DateTime dateTime) =>
      dateOnly.format(dateTime.toLocal());

  static String formatDateTime24h(DateTime dateTime) =>
      dateTime24h.format(dateTime.toLocal());
}

