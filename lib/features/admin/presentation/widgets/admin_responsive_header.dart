import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Devuelve un ancho seguro para diálogos/modales en notebooks y tablets,
/// evitando desbordamientos horizontales en viewports estrechos.
double adminResponsiveDialogWidth(BuildContext context, double maxWidth) {
  return math.min(MediaQuery.sizeOf(context).width * 0.94, maxWidth);
}

/// Encabezado responsivo reutilizable para vistas del Panel Admin Web.
///
/// En anchos `< breakpoint` (por defecto `1100 px`), apila el título a todo
/// ancho arriba y ubica las acciones debajo dentro de un `Wrap` para evitar
/// encabezados aplastados letra por letra en notebooks (900–1366 px).
class AdminResponsiveHeader extends StatelessWidget {
  final Widget title;
  final List<Widget> actions;
  final double breakpoint;
  final double spacing;
  final double runSpacing;

  const AdminResponsiveHeader({
    super.key,
    required this.title,
    this.actions = const [],
    this.breakpoint = 1100,
    this.spacing = 8,
    this.runSpacing = 8,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < breakpoint;
        if (isCompact) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: double.infinity, child: title),
              if (actions.isNotEmpty) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: spacing,
                  runSpacing: runSpacing,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: actions,
                ),
              ],
            ],
          );
        }

        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(child: title),
            if (actions.isNotEmpty) ...[
              const SizedBox(width: 16),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: constraints.maxWidth * 0.68,
                ),
                child: Wrap(
                  spacing: spacing,
                  runSpacing: runSpacing,
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: actions,
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Fila adaptable de inputs para formularios y modales del Panel Admin.
///
/// En anchos `>= breakpoint` (por defecto `720 px`), distribuye todos los
/// hijos en una sola fila con `Expanded`. En anchos menores, los acomoda en
/// un `Wrap` con máximo 2 columnas (o 1 columna bajo `480 px`).
class AdminResponsiveFormRow extends StatelessWidget {
  final List<Widget> children;
  final double breakpoint;
  final double spacing;
  final double runSpacing;
  final int compactColumns;

  const AdminResponsiveFormRow({
    super.key,
    required this.children,
    this.breakpoint = 720,
    this.spacing = 10,
    this.runSpacing = 10,
    this.compactColumns = 2,
  });

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    if (children.length == 1) return children.first;

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= breakpoint) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (int i = 0; i < children.length; i++) ...[
                if (i > 0) SizedBox(width: spacing),
                Expanded(child: children[i]),
              ],
            ],
          );
        }

        final cols = constraints.maxWidth < 480
            ? 1
            : math.min(compactColumns, children.length);
        final itemWidth =
            math.max(0.0, (constraints.maxWidth - spacing * (cols - 1)) / cols);

        return Wrap(
          spacing: spacing,
          runSpacing: runSpacing,
          children: [
            for (final child in children)
              SizedBox(width: itemWidth, child: child),
          ],
        );
      },
    );
  }
}

