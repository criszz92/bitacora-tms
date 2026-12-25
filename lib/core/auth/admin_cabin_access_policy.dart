import '../../features/auth/domain/models/user_model.dart';

/// Quiebres responsivos oficiales del Panel Web / Administración (`HEIRLOG_MASTER_BLUEPRINT.md` Sección 8.4.6).
enum AdminLayoutTier {
  /// Escritorio (`>= 1360 px`): sidebar completa y máximo espacio operativo.
  desktop,

  /// Notebook (`900 – 1359 px`): `NavigationRail` colapsable y vista en 2 columnas.
  notebook,

  /// Teléfono y Tablet vertical (`< 900 px`): Drawer hamburguesa, 1 columna y pestañas móviles.
  mobile,
}

/// Política pura y testeable de aislamiento de roles y quiebres responsivos (Bloque 4E).
///
/// Garantiza que:
/// - El switch bidireccional `Cabina ↔ Administración` y los módulos operativos del Drawer de Cabina
///   se renderizan y habilitan **exclusivamente** para `ADMIN` y `SUPER_ADMIN` activos.
/// - El rol `CHOFER` jamás ve ni puede acceder a estos controles.
class AdminCabinAccessPolicy {
  static const double desktopBreakpoint = 1360.0;
  static const double notebookBreakpoint = 900.0;

  static AdminLayoutTier resolveLayoutTier(double width) {
    if (width >= desktopBreakpoint) return AdminLayoutTier.desktop;
    if (width >= notebookBreakpoint) return AdminLayoutTier.notebook;
    return AdminLayoutTier.mobile;
  }

  static bool isAdminOrSuperAdmin(UserModel? user) {
    if (user == null || !user.isActiveAccount) return false;
    final rolNorm = user.rol.trim().toUpperCase();
    return rolNorm == 'ADMIN' || rolNorm == 'SUPER_ADMIN' || user.isSuperAdmin;
  }

  /// Habilita el switch bidireccional `Cabina ↔ Administración`.
  static bool canSwitchBetweenCabinAndAdmin(UserModel? user) =>
      isAdminOrSuperAdmin(user);

  /// Habilita los accesos operativos bajo demanda en el Drawer de Cabina
  /// (`Despachar Servicio`, `Torre de Control rápida`, `Avisos Masivos`).
  static bool canAccessCabinOperationalModules(UserModel? user) =>
      isAdminOrSuperAdmin(user);
}

