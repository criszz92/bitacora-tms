import 'package:flutter/material.dart';
import 'package:bitacora/core/theme/app_theme.dart';

/// Tarjeta informativa compacta estilo Warm Stone que explica la cascada
/// unificada de comisiones (3 niveles) y la protección histórica de viajes.
class CommissionRuleBanner extends StatelessWidget {
  final double? globalCompanyPercentage;

  const CommissionRuleBanner({
    super.key,
    this.globalCompanyPercentage,
  });

  @override
  Widget build(BuildContext context) {
    final pctLabel = globalCompanyPercentage != null
        ? '${globalCompanyPercentage!.toStringAsFixed(globalCompanyPercentage! % 1 == 0 ? 0 : 1)}%'
        : 'Global';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.palette.bgSurfaceElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: context.palette.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.info_outline, size: 15, color: context.palette.accentText),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Prioridad de Comisión (Cascada 3 Niveles)',
                  style: TextStyle(
                    color: context.palette.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _stepPill(context, '1° Monto Fijo en Tramo'),
              Icon(Icons.arrow_forward, size: 12, color: context.palette.textMuted),
              _stepPill(context, '2° % Individual Conductor'),
              Icon(Icons.arrow_forward, size: 12, color: context.palette.textMuted),
              _stepPill(context, '3° % Global Empresa ($pctLabel)'),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Los viajes ya despachados conservan la regla aplicada en su fecha.',
            style: TextStyle(
              color: context.palette.textSecondary,
              fontSize: 11,
              fontStyle: FontStyle.italic,
            ),
          ),
        ],
      ),
    );
  }

  Widget _stepPill(BuildContext context, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: context.palette.accentSoft,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: context.palette.accentText,
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

