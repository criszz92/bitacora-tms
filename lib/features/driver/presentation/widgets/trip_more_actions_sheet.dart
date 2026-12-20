import 'package:flutter/material.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../trips/domain/models/trip_model.dart';

/// Hoja modal inferior con acciones secundarias y registro de gastos del viaje activo.
Future<void> showTripMoreActionsSheet({
  required BuildContext context,
  required TripModel trip,
  required VoidCallback onRegisterToll,
  required VoidCallback onRegisterFuel,
  required VoidCallback onRegisterOtherExpense,
  required VoidCallback onShowGpsComparison,
  required VoidCallback onManageMilestones,
  required VoidCallback onFinishTrip,
}) async {
  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: context.heirlogColors.cardBg,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) {
      final colors = ctx.heirlogColors;
      return SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            18,
            12,
            18,
            MediaQuery.viewPaddingOf(ctx).bottom + 16,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: colors.borderStrong,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Gastos y Acciones del Viaje',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 16.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${trip.origin} → ${trip.puntoDescarga ?? trip.destination}',
                style: TextStyle(color: colors.textSecondary, fontSize: 12),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 14),
              _TripActionOptionTile(
                icon: Icons.toll_rounded,
                color: colors.accentDeep,
                title: 'Registrar Peaje',
                subtitle: 'Asocia el comprobante de peaje a este viaje.',
                onTap: () {
                  Navigator.pop(ctx);
                  onRegisterToll();
                },
              ),
              const SizedBox(height: 8),
              _TripActionOptionTile(
                icon: Icons.local_gas_station_rounded,
                color: colors.info,
                title: 'Registrar Combustible',
                subtitle: 'Carga de litros, odómetro y factura de estación.',
                onTap: () {
                  Navigator.pop(ctx);
                  onRegisterFuel();
                },
              ),
              const SizedBox(height: 8),
              _TripActionOptionTile(
                icon: Icons.receipt_long_rounded,
                color: colors.success,
                title: 'Otros Gastos Operativos',
                subtitle: 'Estacionamiento, vulcanización, romana u otros.',
                onTap: () {
                  Navigator.pop(ctx);
                  onRegisterOtherExpense();
                },
              ),
              const SizedBox(height: 8),
              _TripActionOptionTile(
                icon: Icons.satellite_alt_rounded,
                color: colors.manualBadge,
                title: 'Comparativa ModoGPS del Tramo',
                subtitle: 'Revisa kilómetros GPS, velocidades y geocercas detectadas.',
                onTap: () {
                  Navigator.pop(ctx);
                  onShowGpsComparison();
                },
              ),
              const SizedBox(height: 8),
              _TripActionOptionTile(
                icon: Icons.alt_route_rounded,
                color: colors.neutralBadge,
                title: 'Hitos y Paradas Intermedias',
                subtitle: 'Cambiar etapa manual o agregar una parada imprevista.',
                onTap: () {
                  Navigator.pop(ctx);
                  onManageMilestones();
                },
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: colors.success,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: () {
                    Navigator.pop(ctx);
                    onFinishTrip();
                  },
                  icon: const Icon(Icons.check_circle_rounded, size: 18),
                  label: const Text(
                    'FINALIZAR VIAJE',
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _TripActionOptionTile extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _TripActionOptionTile({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.heirlogColors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: colors.surfaceElevated,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withValues(alpha: 0.4), width: 1),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: color, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    style: TextStyle(color: colors.textSecondary, fontSize: 11.5),
                  ),
                ],
              ),
            ),
            Icon(Icons.arrow_forward_ios, color: colors.textMuted, size: 14),
          ],
        ),
      ),
    );
  }
}

