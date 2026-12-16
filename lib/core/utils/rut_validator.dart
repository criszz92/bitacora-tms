/// Validador y normalizador de RUT chileno según algoritmo Módulo 11 (`CNT-031`).
class RutValidator {
  static final RegExp _digitsOnly = RegExp(r'^\d+$');
  static final RegExp _validDvChar = RegExp(r'^[0-9K]$');

  /// Elimina puntos, espacios y guiones y convierte a mayúsculas.
  /// No elimina letras inválidas para que [isValid] pueda rechazarlas explícitamente.
  static String clean(String raw) {
    return raw.replaceAll(RegExp(r'[\.\-\s]+'), '').toUpperCase();
  }

  /// Calcula el dígito verificador chileno (Módulo 11) para [bodyDigits].
  /// Serie cíclica `2, 3, 4, 5, 6, 7` de derecha a izquierda; `11 → '0'`, `10 → 'K'`.
  /// Retorna `null` si [bodyDigits] está vacío o contiene caracteres no numéricos.
  static String? computeDv(String bodyDigits) {
    final digits = bodyDigits.replaceAll(RegExp(r'[\.\s]+'), '');
    if (digits.isEmpty || !_digitsOnly.hasMatch(digits)) {
      return null;
    }

    int sum = 0;
    int multiplier = 2;
    for (int i = digits.length - 1; i >= 0; i--) {
      final digit = digits.codeUnitAt(i) - 48;
      sum += digit * multiplier;
      multiplier = multiplier == 7 ? 2 : multiplier + 1;
    }

    final remainder = 11 - (sum % 11);
    if (remainder == 11) return '0';
    if (remainder == 10) return 'K';
    return remainder.toString();
  }

  /// Valida un RUT chileno:
  /// - Rechaza `null`, vacío, cuerpos no numéricos o `< 1.000.000` (o `> 999.999.999`).
  /// - Verifica coincidencia exacta del dígito verificador Módulo 11.
  static bool isValid(String? raw) {
    if (raw == null) return false;
    final cleaned = clean(raw);
    if (cleaned.length < 8 || cleaned.length > 10) return false;

    final body = cleaned.substring(0, cleaned.length - 1);
    final dv = cleaned.substring(cleaned.length - 1);

    if (!_digitsOnly.hasMatch(body) || !_validDvChar.hasMatch(dv)) {
      return false;
    }

    final bodyInt = int.tryParse(body);
    if (bodyInt == null || bodyInt < 1000000) {
      return false;
    }

    final expectedDv = computeDv(bodyInt.toString());
    return expectedDv != null && expectedDv == dv;
  }

  /// Formatea un RUT para visualización estándar (`XX.XXX.XXX-D` o `X.XXX.XXX-D`).
  /// Si la entrada no tiene estructura mínima de cuerpo + DV, retorna el texto recortado.
  static String format(String raw) {
    final cleaned = clean(raw);
    if (cleaned.length < 2) return raw.trim();

    final body = cleaned.substring(0, cleaned.length - 1);
    final dv = cleaned.substring(cleaned.length - 1);
    if (!_digitsOnly.hasMatch(body) || !_validDvChar.hasMatch(dv)) {
      return raw.trim();
    }

    final normalizedBody = body.replaceFirst(RegExp(r'^0+(?=\d)'), '');
    final buffer = StringBuffer();
    for (int i = 0; i < normalizedBody.length; i++) {
      if (i > 0 && (normalizedBody.length - i) % 3 == 0) {
        buffer.write('.');
      }
      buffer.write(normalizedBody[i]);
    }
    return '${buffer.toString()}-$dv';
  }

  /// Normaliza un RUT a formato canónico sin puntos y DV en mayúscula (`XXXXXXXX-D`).
  /// Ideal para almacenamiento consistente o comparación unívoca.
  static String canonical(String raw) {
    final cleaned = clean(raw);
    if (cleaned.length < 2) return raw.trim();

    final body = cleaned.substring(0, cleaned.length - 1);
    final dv = cleaned.substring(cleaned.length - 1);
    if (!_digitsOnly.hasMatch(body) || !_validDvChar.hasMatch(dv)) {
      return raw.trim();
    }

    final normalizedBody = body.replaceFirst(RegExp(r'^0+(?=\d)'), '');
    return '$normalizedBody-$dv';
  }

  /// Validador listo para `TextFormField.validator`.
  /// Cuando [required] es `false`, permite cadena vacía, pero jamás acepta un RUT ingresado inválido.
  static String? validateField(String? raw, {bool required = false}) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) {
      return required ? 'Ingresa un RUT válido (ej: 76.543.210-3)' : null;
    }
    if (!isValid(trimmed)) {
      return 'RUT inválido (verifica el dígito verificador)';
    }
    return null;
  }
}

