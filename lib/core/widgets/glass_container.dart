import 'dart:ui';
import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

/// Contenedor estilizado con efecto Glassmorphism e instrumentación automotriz pesada.
/// Adapta superficie, borde y sombra dinámicamente según `Theme.of(context).brightness` (`ARQ-014`),
/// y omite `BackdropFilter` cuando `blur <= 0`, `enableBlur == false` o la opacidad efectiva
/// es alta (`>= 0.85`) para evitar saturación GPU en listas y teléfonos móviles (`PRF-022`).
class GlassContainer extends StatelessWidget {
  final Widget child;
  final double? width;
  final double? height;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final BorderRadius? borderRadius;
  final double blur;
  final Color? backgroundColor;
  final double backgroundOpacity;
  final bool isActive;
  final VoidCallback? onTap;
  final double borderWidth;
  final List<BoxShadow>? customShadows;
  final bool enableBlur;
  final bool isolateRepaint;

  /// Umbral a partir del cual el desenfoque detrás del contenedor es imperceptible
  /// y solo desperdicia presupuesto GPU (`PRF-022`).
  static const double opaqueBlurCutoff = 0.85;

  const GlassContainer({
    super.key,
    required this.child,
    this.width,
    this.height,
    this.padding,
    this.margin,
    this.borderRadius,
    this.blur = 14.0,
    this.backgroundColor,
    this.backgroundOpacity = 0.65,
    this.isActive = false,
    this.onTap,
    this.borderWidth = 1.0,
    this.customShadows,
    this.enableBlur = true,
    this.isolateRepaint = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final palette = context.palette;
    final effectiveRadius = borderRadius ?? BorderRadius.circular(20.0);

    // En Modo Claro usamos una superficie limpia y legible cuando no se forzó color custom;
    // en Modo Oscuro preservamos exactamente la estética carbón/vidrio Obsidian Cab.
    final baseSurface = backgroundColor ?? (isDark ? AppColors.surface : palette.bgSurface);
    final double rawOpacity = isActive
        ? (isDark ? (backgroundOpacity > 0.75 ? backgroundOpacity : 0.75) : 0.98)
        : (backgroundColor == null && !isDark
            ? backgroundOpacity.clamp(0.92, 1.0)
            : backgroundOpacity.clamp(0.0, 1.0));
    final effectiveBgColor = baseSurface.withValues(alpha: rawOpacity);

    // Gradiente del borde: reflejo de luz superior en Dark, trazo pizarra limpio en Light,
    // o resplandor ámbar cuando está activo.
    final borderGradient = isActive
        ? LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: isDark
                ? [
                    AppColors.primary.withValues(alpha: 0.55),
                    AppColors.primaryWarm.withValues(alpha: 0.20),
                  ]
                : [
                    palette.accent.withValues(alpha: 0.70),
                    palette.accent.withValues(alpha: 0.28),
                  ],
          )
        : LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: isDark
                ? [
                    Colors.white.withValues(alpha: 0.14),
                    Colors.white.withValues(alpha: 0.03),
                  ]
                : [
                    palette.borderSubtle,
                    palette.borderSubtle.withValues(alpha: 0.65),
                  ],
          );

    final shadows = customShadows ??
        [
          if (isActive)
            BoxShadow(
              color: (isDark ? AppColors.primary : palette.accent)
                  .withValues(alpha: isDark ? 0.16 : 0.12),
              blurRadius: isDark ? 18 : 12,
              spreadRadius: isDark ? 1 : 0,
              offset: const Offset(0, 4),
            )
          else
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.07),
              blurRadius: isDark ? 12 : 10,
              offset: Offset(0, isDark ? 6 : 3),
            ),
        ];

    Widget content = Container(
      width: width,
      height: height,
      padding: padding,
      child: child,
    );

    if (onTap != null) {
      content = Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: effectiveRadius,
          onTap: onTap,
          child: content,
        ),
      );
    }

    Widget paintedBody = CustomPaint(
      foregroundPainter: _GlassBorderPainter(
        borderRadius: effectiveRadius,
        borderWidth: borderWidth,
        gradient: borderGradient,
      ),
      child: Container(
        color: effectiveBgColor,
        child: content,
      ),
    );

    // PRF-022: Omitir BackdropFilter cuando blur <= 0, enableBlur == false o la superficie ya es opaca (>= 0.85)
    final bool shouldApplyBlur = enableBlur && blur > 0 && rawOpacity < opaqueBlurCutoff;
    if (shouldApplyBlur) {
      final safeSigma = blur.clamp(0.0, 12.0);
      paintedBody = BackdropFilter(
        filter: ImageFilter.blur(sigmaX: safeSigma, sigmaY: safeSigma),
        child: paintedBody,
      );
    }

    Widget result = Container(
      margin: margin,
      decoration: BoxDecoration(
        borderRadius: effectiveRadius,
        boxShadow: shadows,
      ),
      child: ClipRRect(
        borderRadius: effectiveRadius,
        child: paintedBody,
      ),
    );

    if (isolateRepaint) {
      result = RepaintBoundary(child: result);
    }

    return result;
  }
}

class _GlassBorderPainter extends CustomPainter {
  final BorderRadius borderRadius;
  final double borderWidth;
  final Gradient gradient;

  _GlassBorderPainter({
    required this.borderRadius,
    required this.borderWidth,
    required this.gradient,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (borderWidth <= 0) return;
    final rect = Offset.zero & size;
    final rrect = borderRadius.toRRect(rect).deflate(borderWidth / 2);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = borderWidth
      ..shader = gradient.createShader(rect);
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(covariant _GlassBorderPainter oldDelegate) {
    return oldDelegate.borderRadius != borderRadius ||
        oldDelegate.borderWidth != borderWidth ||
        oldDelegate.gradient != gradient;
  }
}
