import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/number_utils.dart';
import '../../domain/services/trip_toll_audit_service.dart';

/// Cuarta tarjeta de cabecera en `TELEMETRÍA E HITOS DE RUTA` (`Editar Viaje` · Bloque 4C).
/// Muestra en vivo el costo total de peajes sincronizado con el campo editable izquierdo
/// y su procedencia (registrados, detectados por GPS o ajuste manual).
class EditTripTollKpiCard extends StatelessWidget {
  final double displayedTollCost;
  final TripTollSummary summary;
  final bool hasPendingManualChange;
  final bool hasQueuedGpsApply;

  const EditTripTollKpiCard({
    super.key,
    required this.displayedTollCost,
    required this.summary,
    this.hasPendingManualChange = false,
    this.hasQueuedGpsApply = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final Color valueColor = hasPendingManualChange || hasQueuedGpsApply
        ? Colors.amber
        : (displayedTollCost > 0 ? p.infoText : p.textSecondary);

    String subtitle;
    if (hasQueuedGpsApply) {
      subtitle = 'GPS aplicado (al guardar)';
    } else if (hasPendingManualChange) {
      subtitle = 'Ajuste manual (al guardar)';
    } else if (summary.registeredCount > 0 && summary.gpsDetectedOnlyCount > 0) {
      subtitle =
          '${summary.registeredCount} reg. · +${summary.gpsDetectedOnlyCount} GPS';
    } else if (summary.registeredCount > 0) {
      subtitle =
          '${summary.registeredCount} ${summary.registeredCount == 1 ? 'plaza reg.' : 'plazas reg.'}';
    } else if (summary.gpsDetectedOnlyCount > 0) {
      subtitle = '+${summary.gpsDetectedOnlyCount} GPS sin reg.';
    } else {
      subtitle = 'Exento IVA';
    }

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: p.bgSurfaceElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: (hasPendingManualChange || hasQueuedGpsApply)
              ? Colors.amber.withValues(alpha: 0.55)
              : p.borderSubtle,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Costo Peajes',
            style: TextStyle(color: p.textMuted, fontSize: 10),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 4),
          Text(
            NumberUtils.formatClp(displayedTollCost.round()),
            style: TextStyle(
              color: valueColor,
              fontSize: 14,
              fontWeight: FontWeight.bold,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          Text(
            subtitle,
            style: TextStyle(color: p.textMuted, fontSize: 9),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

/// Desglose auditable de plazas de peaje detectadas/registradas debajo de
/// `Permanencia en Geocercas GPS` en el modal **Editar Viaje** (Bloque 4C).
class EditTripTollsBreakdownSection extends StatelessWidget {
  final TripTollSummary summary;
  final bool isLocked;
  final bool hasQueuedGpsApply;
  final bool canLoadGpsCatalogOnDemand;
  final bool isLoadingCatalog;
  final VoidCallback? onApplyGpsTolls;
  final VoidCallback? onLoadGpsCatalog;

  const EditTripTollsBreakdownSection({
    super.key,
    required this.summary,
    required this.isLocked,
    this.hasQueuedGpsApply = false,
    this.canLoadGpsCatalogOnDemand = false,
    this.isLoadingCatalog = false,
    this.onApplyGpsTolls,
    this.onLoadGpsCatalog,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final timeFmt = DateFormat('dd/MM HH:mm');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Plazas de Peaje del Viaje (Auditable · Exento IVA):',
                style: TextStyle(
                  color: p.textSecondary,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            if (canLoadGpsCatalogOnDemand && onLoadGpsCatalog != null)
              TextButton.icon(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: isLoadingCatalog ? null : onLoadGpsCatalog,
                icon: isLoadingCatalog
                    ? const SizedBox(
                        width: 11,
                        height: 11,
                        child: CircularProgressIndicator(strokeWidth: 1.8),
                      )
                    : const Icon(Icons.radar_rounded, size: 13),
                label: Text(
                  isLoadingCatalog ? 'Cruzando...' : 'Cruzar catálogo GPS',
                  style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (!summary.hasAnyTolls)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.black12,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              'Sin plazas de peaje registradas ni detectadas por GPS para este tramo.',
              style: TextStyle(color: p.textMuted, fontSize: 11),
            ),
          )
        else ...[
          ...summary.items.map((item) {
            final bool isReg = item.isRegistered;
            final Color accent = isReg
                ? (item.isManualAdjustment ? Colors.amber : p.successText)
                : Colors.orangeAccent;
            final String badgeLabel = isReg
                ? (item.isManualAdjustment ? 'Ajuste Web' : 'Registrado')
                : (hasQueuedGpsApply ? 'GPS por guardar' : 'Detectado GPS');

            return Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: accent.withValues(alpha: 0.25)),
              ),
              child: Row(
                children: [
                  Icon(
                    isReg ? Icons.receipt_long_rounded : Icons.toll_rounded,
                    size: 14,
                    color: accent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                item.plazaName,
                                style: TextStyle(
                                  color: p.textPrimary,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: accent.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                badgeLabel,
                                style: TextStyle(
                                  color: accent,
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${timeFmt.format(item.timestamp)}'
                          '${item.sentido != null && item.sentido!.trim().isNotEmpty ? ' · ${item.sentido}' : ''}'
                          '${item.distanceMeters != null ? ' · ${item.distanceMeters!.toStringAsFixed(0)} m eje vial' : ''}',
                          style: TextStyle(color: p.textMuted, fontSize: 10.5),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    NumberUtils.formatClp(item.amount.round()),
                    style: TextStyle(
                      color: accent,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            );
          }),
          if (summary.gpsDetectedOnlyCount > 0 &&
              !isLocked &&
              onApplyGpsTolls != null) ...[
            const SizedBox(height: 4),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.orangeAccent,
                  side: BorderSide(
                    color: Colors.orangeAccent.withValues(alpha: 0.55),
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
                ),
                onPressed: hasQueuedGpsApply ? null : onApplyGpsTolls,
                icon: Icon(
                  hasQueuedGpsApply
                      ? Icons.check_circle_outline_rounded
                      : Icons.add_road_rounded,
                  size: 15,
                ),
                label: Text(
                  hasQueuedGpsApply
                      ? 'Peajes GPS aplicados al monto (+${NumberUtils.formatClp(summary.gpsUnregisteredTotal.round())}) — pulsa Guardar'
                      : 'Aplicar ${summary.gpsDetectedOnlyCount} peaje(s) GPS al costo (+${NumberUtils.formatClp(summary.gpsUnregisteredTotal.round())})',
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ],
        ],
      ],
    );
  }
}

