import 'package:flutter/foundation.dart';

/// Logger centralizado seguro para release (`SEC-025`).
///
/// - En builds `release`/`profile` (`kDebugMode == false`) no emite salida alguna.
/// - Incluso en modo debug, redacta automáticamente parámetros sensibles en URLs
///   y payloads (`token=`, `access_token=`, `sid=`, `eid=`, `Bearer ...`).
class AppLogger {
  AppLogger._();

  static final RegExp _urlSecretParamPattern = RegExp(
    r'([?&](?:access_token|token|sid|eid|api_key|key)=)([^&\s]+)',
    caseSensitive: false,
  );

  static final RegExp _jsonTokenPattern = RegExp(
    r'((?:"|%22)(?:access_token|token|sid|eid)(?:"|%22)\s*(?::|%3A)\s*(?:"|%22))([^"%&}\s]+)((?:"|%22))',
    caseSensitive: false,
  );

  static final RegExp _bearerPattern = RegExp(
    r'(Bearer\s+)([A-Za-z0-9._\-+/=]+)',
    caseSensitive: false,
  );

  /// Redacta tokens, session IDs y credenciales en URLs o mensajes de log.
  static String redactSensitive(String input) {
    if (input.isEmpty) return input;
    var sanitized = input.replaceAllMapped(
      _urlSecretParamPattern,
      (m) => '${m.group(1)}[REDACTED]',
    );
    sanitized = sanitized.replaceAllMapped(
      _jsonTokenPattern,
      (m) => '${m.group(1)}[REDACTED]${m.group(3)}',
    );
    sanitized = sanitized.replaceAllMapped(
      _bearerPattern,
      (m) => '${m.group(1)}[REDACTED]',
    );
    return sanitized;
  }

  /// Log de diagnóstico (exclusivamente en `kDebugMode`).
  static void d(String message) {
    if (!kDebugMode) return;
    debugPrint(redactSensitive(message));
  }

  /// Log de error controlado (exclusivamente en `kDebugMode`).
  static void e(String message, [Object? error]) {
    if (!kDebugMode) return;
    final cleanMsg = redactSensitive(message);
    if (error == null) {
      debugPrint('[ERROR] $cleanMsg');
    } else {
      debugPrint('[ERROR] $cleanMsg (${redactSensitive(error.toString())})');
    }
  }
}

