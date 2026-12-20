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

/// Paleta cromática para Modo Claro Ejecutivo (Luz de día / Alta legibilidad bajo sol)
class AppLightColors {
  static const Color background = Color(0xFFF4F6F8);
  static const Color sidebar = Color(0xFFEFF2F6);
  static const Color surface = Color(0xFFFFFFFF);
  static const Color surfaceBorder = Color(0xFFE2E8F0);
  static const Color surfaceElevated = Color(0xFFF8FAFC);
  static const Color primary = Color(0xFFD97706); // Ámbar profundo legible bajo sol
  static const Color primaryDeep = Color(0xFFB45309); // Ámbar tostado WCAG AA+
  static const Color success = Color(0xFF059669); // Verde operativo
  static const Color danger = Color(0xFFDC2626);
  static const Color info = Color(0xFF0284C7);
  static const Color indigo = Color(0xFF4F46E5);
  static const Color textPrimary = Color(0xFF0F172A);
  static const Color textSecondary = Color(0xFF475569);
  static const Color textMuted = Color(0xFF64748B);
}

/// Extensión centralizada `ThemeExtension<HeirlogColors>` compartida entre Web y APK.
/// Garantiza contraste alto tanto en cabina nocturna (Oscuro) como bajo sol directo (Claro).
@immutable
class HeirlogColors extends ThemeExtension<HeirlogColors> {
  final Color scaffoldBg;
  final Color cardBg;
  final Color surfaceElevated;
  final Color inputFill;
  final Color border;
  final Color borderStrong;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color accent;
  final Color accentDeep;
  final Color accentSoft;
  final Color onAccent;
  final Color success;
  final Color successSoft;
  final Color warning;
  final Color warningSoft;
  final Color danger;
  final Color dangerSoft;
  final Color info;
  final Color infoSoft;
  final Color manualBadge;
  final Color manualBadgeSoft;
  final Color neutralBadge;
  final Color neutralBadgeSoft;

  const HeirlogColors({
    required this.scaffoldBg,
    required this.cardBg,
    required this.surfaceElevated,
    required this.inputFill,
    required this.border,
    required this.borderStrong,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.accent,
    required this.accentDeep,
    required this.accentSoft,
    required this.onAccent,
    required this.success,
    required this.successSoft,
    required this.warning,
    required this.warningSoft,
    required this.danger,
    required this.dangerSoft,
    required this.info,
    required this.infoSoft,
    required this.manualBadge,
    required this.manualBadgeSoft,
    required this.neutralBadge,
    required this.neutralBadgeSoft,
  });

  static const HeirlogColors dark = HeirlogColors(
    scaffoldBg: Color(0xFF090A0D),
    cardBg: Color(0xFF12151B),
    surfaceElevated: Color(0xFF1A1E27),
    inputFill: Color(0xFF161A22),
    border: Color(0xFF1F242E),
    borderStrong: Color(0xFF2D3443),
    textPrimary: Color(0xFFF8FAFC),
    textSecondary: Color(0xFF94A3B8),
    textMuted: Color(0xFF64748B),
    accent: Color(0xFFF59E0B),
    accentDeep: Color(0xFFFBBF24),
    accentSoft: Color(0x26F59E0B),
    onAccent: Color(0xFF090A0D),
    success: Color(0xFF34D399),
    successSoft: Color(0x1F10B981),
    warning: Color(0xFFFBBF24),
    warningSoft: Color(0x26F59E0B),
    danger: Color(0xFFF87171),
    dangerSoft: Color(0x1FEF4444),
    info: Color(0xFF38BDF8),
    infoSoft: Color(0x1F38BDF8),
    manualBadge: Color(0xFF818CF8),
    manualBadgeSoft: Color(0x246366F1),
    neutralBadge: Color(0xFF22D3EE),
    neutralBadgeSoft: Color(0x1F06B6D4),
  );

  static const HeirlogColors light = HeirlogColors(
    scaffoldBg: Color(0xFFF4F6F8),
    cardBg: Color(0xFFFFFFFF),
    surfaceElevated: Color(0xFFF8FAFC),
    inputFill: Color(0xFFF1F5F9),
    border: Color(0xFFE2E8F0),
    borderStrong: Color(0xFFCBD5E1),
    textPrimary: Color(0xFF0F172A),
    textSecondary: Color(0xFF475569),
    textMuted: Color(0xFF64748B),
    accent: Color(0xFFD97706),
    accentDeep: Color(0xFFB45309),
    accentSoft: Color(0x1AD97706),
    onAccent: Color(0xFFFFFFFF),
    success: Color(0xFF059669),
    successSoft: Color(0x17059669),
    warning: Color(0xFFB45309),
    warningSoft: Color(0x1AD97706),
    danger: Color(0xFFDC2626),
    dangerSoft: Color(0x14DC2626),
    info: Color(0xFF0284C7),
    infoSoft: Color(0x140284C7),
    manualBadge: Color(0xFF4F46E5),
    manualBadgeSoft: Color(0x144F46E5),
    neutralBadge: Color(0xFF0E7490),
    neutralBadgeSoft: Color(0x140E7490),
  );

  @override
  HeirlogColors copyWith({
    Color? scaffoldBg,
    Color? cardBg,
    Color? surfaceElevated,
    Color? inputFill,
    Color? border,
    Color? borderStrong,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? accent,
    Color? accentDeep,
    Color? accentSoft,
    Color? onAccent,
    Color? success,
    Color? successSoft,
    Color? warning,
    Color? warningSoft,
    Color? danger,
    Color? dangerSoft,
    Color? info,
    Color? infoSoft,
    Color? manualBadge,
    Color? manualBadgeSoft,
    Color? neutralBadge,
    Color? neutralBadgeSoft,
  }) {
    return HeirlogColors(
      scaffoldBg: scaffoldBg ?? this.scaffoldBg,
      cardBg: cardBg ?? this.cardBg,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      inputFill: inputFill ?? this.inputFill,
      border: border ?? this.border,
      borderStrong: borderStrong ?? this.borderStrong,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      accent: accent ?? this.accent,
      accentDeep: accentDeep ?? this.accentDeep,
      accentSoft: accentSoft ?? this.accentSoft,
      onAccent: onAccent ?? this.onAccent,
      success: success ?? this.success,
      successSoft: successSoft ?? this.successSoft,
      warning: warning ?? this.warning,
      warningSoft: warningSoft ?? this.warningSoft,
      danger: danger ?? this.danger,
      dangerSoft: dangerSoft ?? this.dangerSoft,
      info: info ?? this.info,
      infoSoft: infoSoft ?? this.infoSoft,
      manualBadge: manualBadge ?? this.manualBadge,
      manualBadgeSoft: manualBadgeSoft ?? this.manualBadgeSoft,
      neutralBadge: neutralBadge ?? this.neutralBadge,
      neutralBadgeSoft: neutralBadgeSoft ?? this.neutralBadgeSoft,
    );
  }

  @override
  HeirlogColors lerp(ThemeExtension<HeirlogColors>? other, double t) {
    if (other is! HeirlogColors) return this;
    return HeirlogColors(
      scaffoldBg: Color.lerp(scaffoldBg, other.scaffoldBg, t)!,
      cardBg: Color.lerp(cardBg, other.cardBg, t)!,
      surfaceElevated: Color.lerp(surfaceElevated, other.surfaceElevated, t)!,
      inputFill: Color.lerp(inputFill, other.inputFill, t)!,
      border: Color.lerp(border, other.border, t)!,
      borderStrong: Color.lerp(borderStrong, other.borderStrong, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentDeep: Color.lerp(accentDeep, other.accentDeep, t)!,
      accentSoft: Color.lerp(accentSoft, other.accentSoft, t)!,
      onAccent: Color.lerp(onAccent, other.onAccent, t)!,
      success: Color.lerp(success, other.success, t)!,
      successSoft: Color.lerp(successSoft, other.successSoft, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      warningSoft: Color.lerp(warningSoft, other.warningSoft, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      dangerSoft: Color.lerp(dangerSoft, other.dangerSoft, t)!,
      info: Color.lerp(info, other.info, t)!,
      infoSoft: Color.lerp(infoSoft, other.infoSoft, t)!,
      manualBadge: Color.lerp(manualBadge, other.manualBadge, t)!,
      manualBadgeSoft: Color.lerp(manualBadgeSoft, other.manualBadgeSoft, t)!,
      neutralBadge: Color.lerp(neutralBadge, other.neutralBadge, t)!,
      neutralBadgeSoft: Color.lerp(neutralBadgeSoft, other.neutralBadgeSoft, t)!,
    );
  }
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
    bgCanvas: Color(0xFFF4F6F8),
    bgSidebar: Color(0xFFEFF2F6),
    bgSurface: Color(0xFFFFFFFF),
    bgSurfaceElevated: Color(0xFFF8FAFC),
    borderSubtle: Color(0xFFE2E8F0),
    textPrimary: Color(0xFF0F172A),
    textSecondary: Color(0xFF475569),
    textMuted: Color(0xFF64748B),
    accent: Color(0xFFD97706),
    accentText: Color(0xFFB45309),
    accentSoft: Color(0x1AD97706),
    successText: Color(0xFF047857),
    successSoft: Color(0x17059669),
    dangerText: Color(0xFFDC2626),
    dangerSoft: Color(0x14DC2626),
    infoText: Color(0xFF0369A1),
    infoSoft: Color(0x140284C7),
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

  HeirlogColors get heirlogColors {
    final ext = Theme.of(this).extension<HeirlogColors>();
    if (ext != null) return ext;
    return Theme.of(this).brightness == Brightness.dark
        ? HeirlogColors.dark
        : HeirlogColors.light;
  }
}

/// Notificador persistente para alternar entre Modo Claro, Modo Oscuro y Automático (Sistema).
class ThemeModeNotifier extends ValueNotifier<ThemeMode> {
  static const String _prefsKey = 'heirlog_theme_mode';

  ThemeModeNotifier() : super(ThemeMode.dark);

  static String serialize(ThemeMode mode) {
    switch (mode) {
      case ThemeMode.light:
        return 'light';
      case ThemeMode.system:
        return 'system';
      case ThemeMode.dark:
        return 'dark';
    }
  }

  static ThemeMode parse(String? raw) {
    switch (raw) {
      case 'light':
        return ThemeMode.light;
      case 'system':
        return ThemeMode.system;
      default:
        return ThemeMode.dark;
    }
  }

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      value = parse(prefs.getString(_prefsKey));
    } catch (_) {}
  }

  Future<void> setMode(ThemeMode mode) async {
    if (value == mode) return;
    value = mode;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, serialize(mode));
    } catch (_) {}
  }

  Future<void> toggle() async {
    final next = value == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    await setMode(next);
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
      extensions: const [AppSemanticPalette.dark, HeirlogColors.dark],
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
      canvasColor: AppColors.surface,
      cardColor: AppColors.surface,
      dividerColor: AppColors.surfaceBorder,
      dividerTheme: const DividerThemeData(
        color: AppColors.surfaceBorder,
        thickness: 1,
      ),
      drawerTheme: const DrawerThemeData(
        backgroundColor: Color(0xFF11141B),
        surfaceTintColor: Colors.transparent,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: AppColors.surface,
        modalBackgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: AppColors.surfaceBorder),
        ),
        titleTextStyle: const TextStyle(
          color: AppColors.textPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
        contentTextStyle: const TextStyle(
          color: AppColors.textSecondary,
          fontSize: 14,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: const Color(0xFF161A22),
        labelStyle: const TextStyle(color: AppColors.textSecondary, fontSize: 13),
        hintStyle: const TextStyle(color: AppColors.textMuted, fontSize: 13),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: AppColors.surfaceBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: AppColors.surfaceBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: AppColors.primary, width: 1.5),
        ),
      ),
      dropdownMenuTheme: const DropdownMenuThemeData(
        textStyle: TextStyle(color: AppColors.textPrimary, fontSize: 13),
        menuStyle: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(AppColors.surface),
          surfaceTintColor: WidgetStatePropertyAll(Colors.transparent),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: AppColors.surfaceElevated,
        contentTextStyle: const TextStyle(color: AppColors.textPrimary, fontSize: 13),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: AppColors.surfaceElevated,
        selectedColor: AppColors.primary.withValues(alpha: 0.2),
        disabledColor: AppColors.surfaceElevated.withValues(alpha: 0.5),
        labelStyle: const TextStyle(color: AppColors.textPrimary, fontSize: 12, fontWeight: FontWeight.w600),
        secondaryLabelStyle: const TextStyle(color: AppColors.primary, fontSize: 12, fontWeight: FontWeight.w700),
        side: const BorderSide(color: AppColors.surfaceBorder),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: AppColors.background,
        surfaceTintColor: Colors.transparent,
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
      extensions: const [AppSemanticPalette.light, HeirlogColors.light],
      colorScheme: const ColorScheme.light(
        primary: AppLightColors.primary,
        secondary: AppLightColors.primaryDeep,
        surface: AppLightColors.surface,
        error: AppLightColors.danger,
        onPrimary: Colors.white,
        onSecondary: Colors.white,
        onSurface: AppLightColors.textPrimary,
      ),
      scaffoldBackgroundColor: AppLightColors.background,
      canvasColor: AppLightColors.surface,
      cardColor: AppLightColors.surface,
      dividerColor: AppLightColors.surfaceBorder,
      dividerTheme: const DividerThemeData(
        color: AppLightColors.surfaceBorder,
        thickness: 1,
      ),
      drawerTheme: const DrawerThemeData(
        backgroundColor: AppLightColors.surface,
        surfaceTintColor: Colors.transparent,
      ),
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
        secondaryLabelStyle: const TextStyle(color: AppLightColors.primaryDeep, fontSize: 12, fontWeight: FontWeight.w700),
        side: const BorderSide(color: AppLightColors.surfaceBorder),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: AppLightColors.textPrimary,
        contentTextStyle: const TextStyle(color: Colors.white, fontSize: 13),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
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
        modalBackgroundColor: AppLightColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppLightColors.primaryDeep,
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
      dialogTheme: DialogThemeData(
        backgroundColor: AppLightColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: AppLightColors.surfaceBorder),
        ),
        titleTextStyle: const TextStyle(
          color: AppLightColors.textPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
        contentTextStyle: const TextStyle(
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
        fillColor: const Color(0xFFF1F5F9),
        labelStyle: const TextStyle(color: AppLightColors.textSecondary, fontSize: 13),
        hintStyle: const TextStyle(color: AppLightColors.textMuted, fontSize: 13),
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
        backgroundColor: AppLightColors.surface,
        surfaceTintColor: Colors.transparent,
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

/// Selector compacto y persistente de apariencia (`Claro`, `Oscuro`, `Sistema`)
/// reutilizable en el menú lateral y la ficha de perfil de la APK.
class HeirlogThemeModeSelector extends StatelessWidget {
  final bool compact;

  const HeirlogThemeModeSelector({super.key, this.compact = false});

  @override
  Widget build(BuildContext context) {
    final colors = context.heirlogColors;
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: AppTheme.themeNotifier,
      builder: (context, currentMode, _) {
        return Container(
          padding: EdgeInsets.all(compact ? 4 : 6),
          decoration: BoxDecoration(
            color: colors.inputFill,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.border),
          ),
          child: Row(
            children: [
              _ThemeOptionPill(
                label: 'Claro',
                icon: Icons.light_mode_rounded,
                selected: currentMode == ThemeMode.light,
                compact: compact,
                onTap: () => AppTheme.themeNotifier.setMode(ThemeMode.light),
              ),
              const SizedBox(width: 4),
              _ThemeOptionPill(
                label: 'Oscuro',
                icon: Icons.dark_mode_rounded,
                selected: currentMode == ThemeMode.dark,
                compact: compact,
                onTap: () => AppTheme.themeNotifier.setMode(ThemeMode.dark),
              ),
              const SizedBox(width: 4),
              _ThemeOptionPill(
                label: 'Sistema',
                icon: Icons.brightness_auto_rounded,
                selected: currentMode == ThemeMode.system,
                compact: compact,
                onTap: () => AppTheme.themeNotifier.setMode(ThemeMode.system),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ThemeOptionPill extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final bool compact;
  final VoidCallback onTap;

  const _ThemeOptionPill({
    required this.label,
    required this.icon,
    required this.selected,
    required this.compact,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.heirlogColors;
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 6 : 8,
            vertical: compact ? 7 : 9,
          ),
          decoration: BoxDecoration(
            color: selected ? colors.accent : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: compact ? 14 : 15,
                  color: selected ? colors.onAccent : colors.textSecondary,
                ),
                const SizedBox(width: 4),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: compact ? 11 : 12,
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    color: selected ? colors.onAccent : colors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
