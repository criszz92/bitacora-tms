import 'dart:convert';
import 'dart:js_interop';

@JS('wialonJsonp')
external JSPromise<JSString> _wialonJsonp(JSString url);

@JS()
extension type _WebStorage(JSObject _) implements JSObject {
  external void setItem(JSString key, JSString value);
  external JSString? getItem(JSString key);
  external void removeItem(JSString key);
}

@JS()
extension type _WebHistory(JSObject _) implements JSObject {
  external void replaceState(JSAny? data, JSString unused, JSString url);
}

@JS()
extension type _WebLocation(JSObject _) implements JSObject {
  external JSString get pathname;
}

@JS('window.sessionStorage')
external _WebStorage get _sessionStorage;

@JS('window.history')
external _WebHistory get _history;

@JS('window.location')
external _WebLocation get _location;

Future<Map<String, dynamic>> callWialon(String url) async {
  final promise = _wialonJsonp(url.toJS);
  final jsStr = await promise.toDart;
  final decoded = jsonDecode(jsStr.toDart);
  if (decoded is Map<String, dynamic>) {
    return decoded;
  }
  throw Exception('Respuesta inesperada de Wialon');
}

/// Persiste el token anti-CSRF `state` de OAuth en `window.sessionStorage` (`SEC-018`).
void saveOAuthSessionState(String key, String value) {
  try {
    _sessionStorage.setItem(key.toJS, value.toJS);
  } catch (_) {}
}

/// Lee y consume atómicamente el token anti-CSRF `state` desde `window.sessionStorage` (`SEC-018`).
String? consumeOAuthSessionState(String key) {
  try {
    final stored = _sessionStorage.getItem(key.toJS)?.toDart;
    _sessionStorage.removeItem(key.toJS);
    return stored;
  } catch (_) {
    return null;
  }
}

/// Limpia query string y hash de la URL actual sin recargar la página (`SEC-018`).
void clearCurrentBrowserUrlQueryAndFragment() {
  try {
    final cleanPath = _location.pathname.toDart;
    _history.replaceState(null, ''.toJS, (cleanPath.isEmpty ? '/' : cleanPath).toJS);
  } catch (_) {}
}
