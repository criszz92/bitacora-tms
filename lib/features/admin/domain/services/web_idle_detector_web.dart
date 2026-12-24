import 'dart:js_interop';

@JS()
extension type _DomEventTarget(JSObject _) implements JSObject {
  external void addEventListener(JSString type, JSFunction listener);
  external void removeEventListener(JSString type, JSFunction listener);
}

@JS()
extension type _WebDocument(JSObject _) implements _DomEventTarget {
  external JSString get visibilityState;
}

@JS('document')
external _WebDocument get _document;

@JS('window')
external _DomEventTarget get _window;

/// Retorna `true` cuando la pestaña del navegador está oculta (`document.visibilityState == 'hidden'`).
bool isWebDocumentHidden() {
  try {
    return _document.visibilityState.toDart == 'hidden';
  } catch (_) {
    return false;
  }
}

/// Adjunta listeners DOM (`visibilitychange`, `focus`, `pageshow` y actividad del usuario)
/// usando `dart:js_interop` y retorna una función idempotente de limpieza.
void Function() attachWebIdleDomListeners({
  required void Function(bool isHidden) onVisibilityChanged,
  required void Function() onUserActivity,
}) {
  final visibilityListener = ((JSAny? _) {
    onVisibilityChanged(isWebDocumentHidden());
  }).toJS;

  final focusListener = ((JSAny? _) {
    final hidden = isWebDocumentHidden();
    onVisibilityChanged(hidden);
    if (!hidden) {
      onUserActivity();
    }
  }).toJS;

  final activityListener = ((JSAny? _) {
    onUserActivity();
  }).toJS;

  const activityEvents = <String>[
    'pointerdown',
    'keydown',
    'wheel',
    'touchstart',
    'pointermove',
  ];

  try {
    _document.addEventListener('visibilitychange'.toJS, visibilityListener);
    _window.addEventListener('focus'.toJS, focusListener);
    _window.addEventListener('pageshow'.toJS, focusListener);
    for (final evt in activityEvents) {
      _window.addEventListener(evt.toJS, activityListener);
    }
  } catch (_) {}

  var disposed = false;
  return () {
    if (disposed) return;
    disposed = true;
    try {
      _document.removeEventListener('visibilitychange'.toJS, visibilityListener);
    } catch (_) {}
    try {
      _window.removeEventListener('focus'.toJS, focusListener);
    } catch (_) {}
    try {
      _window.removeEventListener('pageshow'.toJS, focusListener);
    } catch (_) {}
    for (final evt in activityEvents) {
      try {
        _window.removeEventListener(evt.toJS, activityListener);
      } catch (_) {}
    }
  };
}

