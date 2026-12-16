import 'package:flutter/services.dart';

class NumberUtils {
  static final RegExp _pureDigitsRegex = RegExp(r'^\d+$');
  static final RegExp _clThousandsDotRegex = RegExp(r'^[1-9]\d{0,2}(\.\d{3})+$');
  static final RegExp _enThousandsCommaRegex = RegExp(r'^[1-9]\d{0,2}(,\d{3})+$');
  static final RegExp _singleClThousandsRegex = RegExp(r'^[1-9]\d{0,2}\.\d{3}$');
  static final RegExp _twoDecimalDigitsRegex = RegExp(r'^\d{1,2}$');
  static final RegExp _onlyNumericTokensRegex = RegExp(r'^[0-9.,]+$');

  static ({bool isNegative, String body})? _stripPrefixAndSign(
    String? raw, {
    required bool allowNegative,
  }) {
    if (raw == null) return null;
    var cleaned = raw
        .replaceAll(RegExp(r'CLP', caseSensitive: false), '')
        .replaceAll('\$', '')
        .replaceAll(RegExp(r'[\s\u00A0]+'), '')
        .trim();
    if (cleaned.isEmpty) return null;

    var isNegative = false;
    if (cleaned.startsWith('-')) {
      if (!allowNegative) return null;
      isNegative = true;
      cleaned = cleaned.substring(1);
    } else if (cleaned.startsWith('+')) {
      cleaned = cleaned.substring(1);
    }

    if (cleaned.isEmpty || !_onlyNumericTokensRegex.hasMatch(cleaned)) {
      return null;
    }
    return (isNegative: isNegative, body: cleaned);
  }

  /// Parsea un monto entero en pesos chilenos (CLP) u odómetro entero de forma estricta:
  /// - Limpia espacios, `$` y `CLP`.
  /// - Respeta el signo `-` solo si [allowNegative] es `true` (jamás convierte `"-5000"` en `5000`).
  /// - Acepta enteros puros (`"150000"`) o con agrupación de miles chilena válida (`"150.000"`, `"1.200.000"`).
  /// - Opcionalmente acepta coma decimal `,d{1,2}` redondeada con `.round()`.
  /// - Rechaza formatos ambiguos/rotos devolviendo `null` (jamás devuelve `150` por `"150.000"` ni `125` por `"12.5"`).
  static int? parseClpInt(String? raw, {bool allowNegative = false}) {
    final parsed = _stripPrefixAndSign(raw, allowNegative: allowNegative);
    if (parsed == null) return null;

    final body = parsed.body;
    final commaParts = body.split(',');
    if (commaParts.length > 2) return null;

    final intPart = commaParts[0];
    final fracPart = commaParts.length == 2 ? commaParts[1] : null;

    if (fracPart != null && !_twoDecimalDigitsRegex.hasMatch(fracPart)) {
      return null;
    }

    final bool validIntPart =
        _pureDigitsRegex.hasMatch(intPart) || _clThousandsDotRegex.hasMatch(intPart);
    if (!validIntPart) return null;

    final normalizedInt = intPart.replaceAll('.', '');
    if (fracPart == null) {
      final intVal = int.tryParse(normalizedInt);
      if (intVal == null) return null;
      if (intVal == 0) return 0;
      return parsed.isNegative ? -intVal : intVal;
    }

    final doubleVal = double.tryParse('$normalizedInt.$fracPart');
    if (doubleVal == null) return null;
    final signed = parsed.isNegative ? -doubleVal : doubleVal;
    final rounded = signed.round();
    return rounded == 0 ? 0 : rounded;
  }

  /// Parsea un número decimal en formato chileno o internacional de forma estricta:
  /// - Respeta el signo `-` solo si [allowNegative] es `true`.
  /// - Si hay `.` y `,`, el último separador es el decimal y el anterior debe ser agrupación válida de miles
  ///   (`"1.234,56"` -> `1234.56`, `"1,234.56"` -> `1234.56`).
  /// - Si solo hay `,` única, es separador decimal (`"10,58"` -> `10.58`, `"120,5"` -> `120.5`).
  /// - Si hay múltiples `.` o `,`, valida agrupación de miles (`"1.200.000"` -> `1200000.0`).
  /// - Si hay un único `.`: si cumple `^[1-9]\d{0,2}\.\d{3}$` (`"1.200"`, `"150.000"`) es separador
  ///   de miles chileno; en otro caso válido (`"120.5"`, `"10.58"`, `"950.5"`, `"0.125"`) es decimal.
  static double? parseClDecimal(String? raw, {bool allowNegative = false}) {
    final parsed = _stripPrefixAndSign(raw, allowNegative: allowNegative);
    if (parsed == null) return null;

    final body = parsed.body;
    final dotCount = '.'.allMatches(body).length;
    final commaCount = ','.allMatches(body).length;

    double? value;
    if (dotCount == 0 && commaCount == 0) {
      if (!_pureDigitsRegex.hasMatch(body)) return null;
      value = double.tryParse(body);
    } else if (dotCount > 0 && commaCount > 0) {
      final lastDot = body.lastIndexOf('.');
      final lastComma = body.lastIndexOf(',');
      if (lastComma > lastDot) {
        if (commaCount != 1) return null;
        final parts = body.split(',');
        final intPart = parts[0];
        final fracPart = parts[1];
        if (!_clThousandsDotRegex.hasMatch(intPart) || !_pureDigitsRegex.hasMatch(fracPart)) {
          return null;
        }
        value = double.tryParse('${intPart.replaceAll('.', '')}.$fracPart');
      } else {
        if (dotCount != 1) return null;
        final parts = body.split('.');
        final intPart = parts[0];
        final fracPart = parts[1];
        if (!_enThousandsCommaRegex.hasMatch(intPart) || !_pureDigitsRegex.hasMatch(fracPart)) {
          return null;
        }
        value = double.tryParse('${intPart.replaceAll(',', '')}.$fracPart');
      }
    } else if (commaCount > 0) {
      if (commaCount == 1) {
        final parts = body.split(',');
        if (!_pureDigitsRegex.hasMatch(parts[0]) || !_pureDigitsRegex.hasMatch(parts[1])) {
          return null;
        }
        value = double.tryParse('${parts[0]}.${parts[1]}');
      } else {
        if (!_enThousandsCommaRegex.hasMatch(body)) return null;
        value = double.tryParse(body.replaceAll(',', ''));
      }
    } else {
      if (dotCount > 1) {
        if (!_clThousandsDotRegex.hasMatch(body)) return null;
        value = double.tryParse(body.replaceAll('.', ''));
      } else {
        final parts = body.split('.');
        if (!_pureDigitsRegex.hasMatch(parts[0]) || !_pureDigitsRegex.hasMatch(parts[1])) {
          return null;
        }
        if (_singleClThousandsRegex.hasMatch(body)) {
          value = double.tryParse(body.replaceAll('.', ''));
        } else {
          value = double.tryParse(body);
        }
      }
    }

    if (value == null) return null;
    if (value == 0.0) return 0.0;
    return parsed.isNegative ? -value : value;
  }

  /// Delega en [parseClDecimal] respetando el signo negativo solo si [allowNegative] es `true`.
  static double? tryParseDouble(String? input, {bool allowNegative = false}) {
    return parseClDecimal(input, allowNegative: allowNegative);
  }

  /// Formatea un número como moneda chilena con puntos de miles (ej: 1.500.000).
  /// Normaliza `-0` / `-0.0` para jamás imprimir `-$0` (`CNT-011`).
  static String formatCurrency(num? value) {
    if (value == null || value.isNaN || value.isInfinite) return '0';
    final rawRounded = value.round();
    final intValue = rawRounded == 0 ? 0 : rawRounded;
    final str = intValue.abs().toString();
    final buffer = StringBuffer();
    for (int i = 0; i < str.length; i++) {
      if (i > 0 && (str.length - i) % 3 == 0) {
        buffer.write('.');
      }
      buffer.write(str[i]);
    }
    return (intValue < 0 ? '-' : '') + buffer.toString();
  }

  /// Formatea un monto en pesos chilenos (`$1.500.000` / `-$1.500`) evaluando el signo
  /// **después** de redondear con `.round()`, evitando `-$0` (`CNT-011`).
  static String formatClp(num? value, {bool includeSymbol = true}) {
    if (value == null || value.isNaN || value.isInfinite) {
      return includeSymbol ? '\$0' : '0';
    }
    final rawRounded = value.round();
    final intValue = rawRounded == 0 ? 0 : rawRounded;
    final absFormatted = formatCurrency(intValue.abs());
    final prefix = includeSymbol ? '\$' : '';
    return intValue < 0 ? '-$prefix$absFormatted' : '$prefix$absFormatted';
  }

  /// Formatea un entero CLP seguro para CSV `es_CL` usando `.round()` sin `.0` ni `-0` (`CNT-011`).
  static String formatCsvInt(num? value) {
    if (value == null || value.isNaN || value.isInfinite) return '0';
    final rounded = value.round();
    return (rounded == 0 ? 0 : rounded).toString();
  }

  /// Formatea un decimal en convención `es_CL` (coma decimal `,`) para CSV (`CNT-011`).
  static String formatCsvDecimal(num? value, {int decimals = 1}) {
    if (value == null || value.isNaN || value.isInfinite) {
      return decimals > 0 ? '0,${'0' * decimals}' : '0';
    }
    final factor = _pow10(decimals);
    final rounded = (value * factor).round() / factor;
    final normalized = rounded == 0 ? 0.0 : rounded;
    return normalized.toStringAsFixed(decimals).replaceAll('.', ',');
  }

  static double _pow10(int exp) {
    double res = 1.0;
    for (int i = 0; i < exp; i++) {
      res *= 10.0;
    }
    return res;
  }

  /// Neutraliza ataques de CSV Formula Injection (`SEC-021`) y aplica escape RFC-4180 para CSV `;`:
  /// - Si el texto (ignorando espacios iniciales) comienza con `=`, `+`, `-`, `@`, `\t` o `\r`,
  ///   antepone comilla simple `'`.
  /// - Escapa comillas dobles (`"` → `""`) y envuelve en comillas dobles si contiene `;`, `,`, `"`,
  ///   `\n`, `\r` o cuando [alwaysQuote] es `true`.
  static String sanitizeCsvCell(String? raw, {bool alwaysQuote = false}) {
    if (raw == null) return alwaysQuote ? '""' : '';
    final String value = raw;
    final String trimmedSpaces = value.replaceFirst(RegExp(r'^ +'), '');
    final bool formulaRisk = value.isNotEmpty &&
        (value.startsWith('\t') ||
            value.startsWith('\r') ||
            trimmedSpaces.startsWith('=') ||
            trimmedSpaces.startsWith('+') ||
            trimmedSpaces.startsWith('-') ||
            trimmedSpaces.startsWith('@') ||
            trimmedSpaces.startsWith('\t') ||
            trimmedSpaces.startsWith('\r'));

    final String safe = formulaRisk ? "'$value" : value;
    final bool needsQuotes = alwaysQuote ||
        safe.contains(';') ||
        safe.contains(',') ||
        safe.contains('"') ||
        safe.contains('\n') ||
        safe.contains('\r');

    if (!needsQuotes) return safe;
    return '"${safe.replaceAll('"', '""')}"';
  }
}

/// Permite ingresar dígitos, puntos de miles chilenos (`.`) y una coma decimal (`,`),
/// preservando ambos caracteres para su parseo estricto en [NumberUtils].
class DecimalTextInputFormatter extends TextInputFormatter {
  final bool allowNegative;

  const DecimalTextInputFormatter({this.allowNegative = false});

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final text = newValue.text;
    if (text.isEmpty) return newValue;
    final allowed = allowNegative
        ? RegExp(r'^-?[0-9.,]*$')
        : RegExp(r'^[0-9.,]*$');
    if (!allowed.hasMatch(text)) return oldValue;
    if (','.allMatches(text).length > 1) return oldValue;
    if (text.contains('..') ||
        text.contains(',,') ||
        text.contains('.,') ||
        text.contains(',.')) {
      return oldValue;
    }
    return newValue;
  }
}
