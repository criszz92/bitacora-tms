import 'dart:convert';
import 'package:http/http.dart' as http;

final Map<String, String> _memoryOAuthState = <String, String>{};

Future<Map<String, dynamic>> callWialon(String url) async {
  final res = await http.get(Uri.parse(url));
  if (res.statusCode == 200) {
    final decoded = jsonDecode(utf8.decode(res.bodyBytes));
    if (decoded is Map<String, dynamic>) {
      return decoded;
    }
  }
  throw Exception('Error en respuesta Wialon (${res.statusCode})');
}

/// Persiste el token anti-CSRF `state` de OAuth en memoria en plataformas no-Web (`SEC-018`).
void saveOAuthSessionState(String key, String value) {
  _memoryOAuthState[key] = value;
}

/// Lee y elimina el token anti-CSRF `state` en plataformas no-Web (`SEC-018`).
String? consumeOAuthSessionState(String key) {
  return _memoryOAuthState.remove(key);
}

/// No-op en plataformas no-Web (en Web limpia query/fragment con `history.replaceState`).
void clearCurrentBrowserUrlQueryAndFragment() {}
