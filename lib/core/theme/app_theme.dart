import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Paleta cromática de alta precisión para estética de instrumentación automotriz pesada (Obsidian Cab)
class AppColors {
  // Fondos y Superficies (Obsidian Cab)
  static const Color background = Color(0xFF090A0D);
  static const Color backgroundSecondary = Color(0xFF12151B);
  static const Color surface = Color(0xFF12151B);
  static const Color surfaceBorder = Color(0xFF1F242E);
  static const Color surfaceElevated = Color(0xFF1E232D);
  static const Color surfaceGlass = Color(0xA612151B);

  // Acentos Ámbar e Industrial
  static const Color primary = Color(0xFFF59E0B); // Ámbar industrial vibrante
  static const Color primaryWarm = Color(0xFFFB923C); // Naranja cálido
  static const Color primaryDark = Color(0xFFD97706); // Ámbar profundo
  static const Color primaryAccent = Color(0xFFEA580C); // Naranja quemado

  // Textos y Jerarquía
  static const Color textPrimary = Color(0xFFF8FAFC); // Blanco hueso
  static const Color textSecondary = Color(0xFF94A3B8); // Gris plata
  static const Color textMuted = Color(0xFF64748B); // Gris pizarra

  // Estados Semánticos
  static const Color success = Color(0xFF10B981); // Verde esmeralda
  static const Color warning = Color(0xFFF59E0B); // Ámbar
  static const Color error = Color(0xFFEF4444); // Rojo coral
  static const Color info = Color(0xFF38BDF8); // Azul cian
}

/// Paleta cromática para Modo Claro Ejecutivo (Warm Stone Mate)
class AppLightColors {
  static const Color background = Color(0xFFE5E8EE);
  static const Color sidebar = Color(0xFFDBE0E8);
  static const Color surface = Color(0xFFF3F5F8);
  static const Color surfaceBorder = Color(0xFFC8D0DC);
  static const Color surfaceElevated = Color(0xFFE8ECF2);
  static const Color primary = Color(0xFFB45309); // Ámbar tostado oscuro (WCAG AA+)
  static const Color textPrimary = Color(0xFF0F172A);
  static const Color textSecondary = Color(0xFF334155);
  static const Color textMuted = Color(0xFF475569);
}

/// Extensión semántica de tema accesible vía `context.palette`
@immutable
class AppSemanticPalette extends ThemeExtension<AppSemanticPalette> {
  final Color bgCanvas;
  final Color bgSidebar;
  final Color bgSurface;
  final Color bgSurfaceElevated;
  final Color borderSubtle;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color accent;
  final Color accentText;
  final Color accentSoft;
  final Color successText;
  final Color successSoft;
  final Color dangerText;
  final Color dangerSoft;
  final Color infoText;
  final Color infoSoft;

  const AppSemanticPalette({
    required this.bgCanvas,
    required this.bgSidebar,
    required this.bgSurface,
    required this.bgSurfaceElevated,
    required this.borderSubtle,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.accent,
    required this.accentText,
    required this.accentSoft,
    required this.successText,
    required this.successSoft,
    required this.dangerText,
    required this.dangerSoft,
    required this.infoText,
    required this.infoSoft,
  });

  static const AppSemanticPalette dark = AppSemanticPalette(
    bgCanvas: Color(0xFF090A0D),
    bgSidebar: Color(0xFF0D0F13),
    bgSurface: Color(0xFF12151B),
    bgSurfaceElevated: Color(0xFF1A1E27),
    borderSubtle: Color(0xFF1F242E),
    textPrimary: Color(0xFFF8FAFC),
    textSecondary: Color(0xFF94A3B8),
    textMuted: Color(0xFF64748B),
    accent: Color(0xFFF59E0B),
    accentText: Color(0xFFFBBF24),
    accentSoft: Color(0x26F59E0B),
    successText: Color(0xFF34D399),
    successSoft: Color(0x1F10B981),
    dangerText: Color(0xFFF87171),
    dangerSoft: Color(0x1FEF4444),
    infoText: Color(0xFF60A5FA),
    infoSoft: Color(0x1F3B82F6),
  );

  static const AppSemanticPalette light = AppSemanticPalette(
    bgCanvas: Color(0xFFE5E8EE),
    bgSidebar: Color(0xFFDBE0E8),
    bgSurface: Color(0xFFF3F5F8),
    bgSurfaceElevated: Color(0xFFE8ECF2),
    borderSubtle: Color(0xFFC8D0DC),
    textPrimary: Color(0xFF0F172A),
    textSecondary: Color(0xFF334155),
    textMuted: Color(0xFF475569),
    accent: Color(0xFFB45309),
    accentText: Color(0xFFB45309),
    accentSoft: Color(0x1FB45309),
    successText: Color(0xFF166534),
    successSoft: Color(0x1A166534),
    dangerText: Color(0xFFB91C1C),
    dangerSoft: Color(0x1AB91C1C),
    infoText: Color(0xFF0369A1),
    infoSoft: Color(0x1A0369A1),
  );

  @override
  AppSemanticPalette copyWith({
    Color? bgCanvas,
    Color? bgSidebar,
    Color? bgSurface,
    Color? bgSurfaceElevated,
    Color? borderSubtle,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? accent,
    Color? accentText,
    Color? accentSoft,
    Color? successText,
    Color? successSoft,
    Color? dangerText,
    Color? dangerSoft,
    Color? infoText,
    Color? infoSoft,
  }) {
    return AppSemanticPalette(
      bgCanvas: bgCanvas ?? this.bgCanvas,
      bgSidebar: bgSidebar ?? this.bgSidebar,
      bgSurface: bgSurface ?? this.bgSurface,
      bgSurfaceElevated: bgSurfaceElevated ?? this.bgSurfaceElevated,
      borderSubtle: borderSubtle ?? this.borderSubtle,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      accent: accent ?? this.accent,
      accentText: accentText ?? this.accentText,
      accentSoft: accentSoft ?? this.accentSoft,
      successText: successText ?? this.successText,
      successSoft: successSoft ?? this.successSoft,
      dangerText: dangerText ?? this.dangerText,
      dangerSoft: dangerSoft ?? this.dangerSoft,
      infoText: infoText ?? this.infoText,
      infoSoft: infoSoft ?? this.infoSoft,
    );
  }

  @override
  AppSemanticPalette lerp(ThemeExtension<AppSemanticPalette>? other, double t) {
    if (other is! AppSemanticPalette) return this;
    return AppSemanticPalette(
      bgCanvas: Color.lerp(bgCanvas, other.bgCanvas, t)!,
      bgSidebar: Color.lerp(bgSidebar, other.bgSidebar, t)!,
      bgSurface: Color.lerp(bgSurface, other.bgSurface, t)!,
      bgSurfaceElevated: Color.lerp(bgSurfaceElevated, other.bgSurfaceElevated, t)!,
      borderSubtle: Color.lerp(borderSubtle, other.borderSubtle, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentText: Color.lerp(accentText, other.accentText, t)!,
      accentSoft: Color.lerp(accentSoft, other.accentSoft, t)!,
      successText: Color.lerp(successText, other.successText, t)!,
      successSoft: Color.lerp(successSoft, other.successSoft, t)!,
      dangerText: Color.lerp(dangerText, other.dangerText, t)!,
      dangerSoft: Color.lerp(dangerSoft, other.dangerSoft, t)!,
      infoText: Color.lerp(infoText, other.infoText, t)!,
      infoSoft: Color.lerp(infoSoft, other.infoSoft, t)!,
    );
  }
}

extension AppThemePaletteContext on BuildContext {
  AppSemanticPalette get palette {
    final ext = Theme.of(this).extension<AppSemanticPalette>();
    if (ext != null) return ext;
    return Theme.of(this).brightness == Brightness.dark
        ? AppSemanticPalette.dark
        : AppSemanticPalette.light;
  }
}

/// Notificador simple y persistente para alternar entre Modo Oscuro y Modo Claro.
class ThemeModeNotifier extends ValueNotifier<ThemeMode> {
  static const String _prefsKey = 'heirlog_theme_mode';

  ThemeModeNotifier() : super(ThemeMode.dark);

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_prefsKey);
      if (saved == 'light') {
        value = ThemeMode.light;
      } else {
        value = ThemeMode.dark;
      }
    } catch (_) {}
  }

  Future<void> toggle() async {
    final next = value == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    value = next;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, next == ThemeMode.light ? 'light' : 'dark');
    } catch (_) {}
  }
}

class AppTheme {
  static final ThemeModeNotifier themeNotifier = ThemeModeNotifier();

  static bool isDark(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark;

  static Color panelBorder(BuildContext context) =>
      isDark(context) ? AppColors.surfaceBorder : AppLightColors.surfaceBorder;

  static Color primaryText(BuildContext context) =>
      isDark(context) ? AppColors.textPrimary : AppLightColors.textPrimary;

  static Color secondaryText(BuildContext context) =>
      isDark(context) ? AppColors.textSecondary : AppLightColors.textSecondary;

  static BoxDecoration panelDecoration(
    BuildContext context, {
    double radius = 14,
    Color? color,
    Color? borderColor,
  }) {
    final dark = isDark(context);
    return BoxDecoration(
      color: color ?? (dark ? AppColors.surface : AppLightColors.surface),
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(
        color: borderColor ?? (dark ? AppColors.surfaceBorder : AppLightColors.surfaceBorder),
        width: 1,
      ),
      boxShadow: dark
          ? null
          : [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.04),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
    );
  }

  static final ThemeData darkTheme = _buildDarkTheme();

  static ThemeData _buildDarkTheme() {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      extensions: const [AppSemanticPalette.dark],
      colorScheme: const ColorScheme.dark(
        primary: AppColors.primary,
        secondary: AppColors.primaryWarm,
        surface: AppColors.surface,
        error: AppColors.error,
        onPrimary: AppColors.background,
        onSecondary: AppColors.background,
        onSurface: AppColors.textPrimary,
      ),
      scaffoldBackgroundColor: AppColors.background,
      cardColor: AppColors.surface,
      dividerColor: AppColors.surfaceBorder,
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        iconTheme: IconThemeData(color: AppColors.textPrimary),
        titleTextStyle: TextStyle(
          color: AppColors.textPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
        ),
      ),
      cardTheme: CardThemeData(
        color: AppColors.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: AppColors.surfaceBorder, width: 1),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.primary,
          foregroundColor: AppColors.background,
          elevation: 2,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 16,
            letterSpacing: 0.5,
          ),
        ),
      ),
      textTheme: const TextTheme(
        titleLarge: TextStyle(
          color: AppColors.textPrimary,
          fontSize: 22,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
        ),
        titleMedium: TextStyle(
          color: AppColors.textPrimary,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
        bodyLarge: TextStyle(
          color: AppColors.textPrimary,
          fontSize: 14,
        ),
        bodyMedium: TextStyle(
          color: AppColors.textSecondary,
          fontSize: 13,
        ),
        labelSmall: TextStyle(
          color: AppColors.textMuted,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 1.0,
        ),
      ),
    );
  }

  static final ThemeData lightTheme = _buildLightTheme();

  static ThemeData _buildLightTheme() {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      extensions: const [AppSemanticPalette.light],
      colorScheme: const ColorScheme.light(
        primary: AppLightColors.primary,
        secondary: AppColors.primaryDark,
        surface: AppLightColors.surface,
        error: Color(0xFFB91C1C),
        onPrimary: Colors.white,
        onSecondary: Colors.white,
        onSurface: AppLightColors.textPrimary,
      ),
      scaffoldBackgroundColor: AppLightColors.background,
      canvasColor: AppLightColors.surface,
      cardColor: AppLightColors.surface,
      dividerColor: AppLightColors.surfaceBorder,
      iconTheme: const IconThemeData(color: AppLightColors.textPrimary),
      listTileTheme: const ListTileThemeData(
        textColor: AppLightColors.textPrimary,
        iconColor: AppLightColors.textSecondary,
      ),
      chipTheme: ChipThemeData(
        backgroundColor: AppLightColors.surfaceElevated,
        selectedColor: AppLightColors.primary.withValues(alpha: 0.16),
        disabledColor: AppLightColors.surfaceElevated.withValues(alpha: 0.6),
        labelStyle: const TextStyle(color: AppLightColors.textPrimary, fontSize: 12, fontWeight: FontWeight.w600),
        secondaryLabelStyle: const TextStyle(color: AppLightColors.primary, fontSize: 12, fontWeight: FontWeight.w700),
        side: const BorderSide(color: AppLightColors.surfaceBorder),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      tabBarTheme: const TabBarThemeData(
        labelColor: AppLightColors.textPrimary,
        unselectedLabelColor: AppLightColors.textMuted,
        indicatorColor: AppLightColors.primary,
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: AppLightColors.surface,
        surfaceTintColor: Colors.transparent,
        textStyle: const TextStyle(color: AppLightColors.textPrimary, fontSize: 13),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: AppLightColors.surfaceBorder),
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: AppLightColors.surface,
        surfaceTintColor: Colors.transparent,
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppLightColors.primary,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppLightColors.textPrimary,
          side: const BorderSide(color: AppLightColors.surfaceBorder),
        ),
      ),
      dataTableTheme: const DataTableThemeData(
        headingRowColor: WidgetStatePropertyAll(AppLightColors.surfaceElevated),
        headingTextStyle: TextStyle(
          color: AppLightColors.textPrimary,
          fontWeight: FontWeight.w700,
          fontSize: 12,
        ),
        dataTextStyle: TextStyle(
          color: AppLightColors.textPrimary,
          fontSize: 13,
        ),
      ),
      dialogTheme: const DialogThemeData(
        backgroundColor: AppLightColors.surface,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: TextStyle(
          color: AppLightColors.textPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
        contentTextStyle: TextStyle(
          color: AppLightColors.textSecondary,
          fontSize: 14,
        ),
      ),
      dropdownMenuTheme: const DropdownMenuThemeData(
        textStyle: TextStyle(color: AppLightColors.textPrimary, fontSize: 13),
        menuStyle: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(AppLightColors.surface),
          surfaceTintColor: WidgetStatePropertyAll(Colors.transparent),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppLightColors.surfaceElevated,
        labelStyle: const TextStyle(color: AppLightColors.textSecondary, fontSize: 13),
        hintStyle: const TextStyle(color: AppLightColors.textSecondary, fontSize: 13),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: AppLightColors.surfaceBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: AppLightColors.surfaceBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: AppLightColors.primary, width: 1.5),
        ),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        iconTheme: IconThemeData(color: AppLightColors.textPrimary),
        titleTextStyle: TextStyle(
          color: AppLightColors.textPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
        ),
      ),
      cardTheme: CardThemeData(
        color: AppLightColors.surface,
        elevation: 1,
        shadowColor: Colors.black.withValues(alpha: 0.04),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: AppLightColors.surfaceBorder, width: 1),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppLightColors.primary,
          foregroundColor: Colors.white,
          elevation: 1,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 16,
            letterSpacing: 0.5,
          ),
        ),
      ),
      textTheme: const TextTheme(
        titleLarge: TextStyle(
          color: AppLightColors.textPrimary,
          fontSize: 22,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
        ),
        titleMedium: TextStyle(
          color: AppLightColors.textPrimary,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
        bodyLarge: TextStyle(
          color: AppLightColors.textPrimary,
          fontSize: 14,
        ),
        bodyMedium: TextStyle(
          color: AppLightColors.textSecondary,
          fontSize: 13,
        ),
        labelSmall: TextStyle(
          color: AppLightColors.textMuted,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 1.0,
        ),
      ),
    );
  }
}
