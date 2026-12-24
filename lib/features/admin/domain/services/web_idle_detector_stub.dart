/// Implementación stub (no-Web: Android, iOS, desktop, tests VM).
bool isWebDocumentHidden() => false;

/// No-op en plataformas no-Web; retorna un callback de limpieza vacío.
void Function() attachWebIdleDomListeners({
  required void Function(bool isHidden) onVisibilityChanged,
  required void Function() onUserActivity,
}) {
  return () {};
}

