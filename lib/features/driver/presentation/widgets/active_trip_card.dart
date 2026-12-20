import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../../../core/services/silent_navigator_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/route_live_monitor.dart';
import '../../../admin/domain/models/infraestructura_vial_model.dart';
import '../../../admin/domain/services/modogps_service.dart';
import '../../../trips/domain/models/trip_milestone.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/presentation/providers/trip_provider.dart';
import '../../domain/services/cabin_routing_service.dart';
import '../screens/cabin_navigator_screen.dart';
import 'modogps_status_pill.dart';

/// Tarjeta unificada de viaje activo en cabina (Tema Claro/Oscuro, SafeArea y 0 overflows).
class ActiveTripCard extends ConsumerWidget {
  final TripModel trip;
  final String targetPlate;
  final AsyncValue<SingleVehicleGpsState> gpsStatusAsync;
  final Widget Function(BuildContext context, TripModel trip) buildPendingChangeBanner;
  final void Function(BuildContext context, TripModel trip) onPendingChangeBlocked;
  final Future<void> Function(BuildContext context, TripModel trip, String targetPlate)
      onShowEndTripDialog;
  final void Function(BuildContext context, TripModel trip) onShowChangeHitoModal;
  final Future<void> Function(
    BuildContext context,
    TripModel trip, {
    Future<void> Function()? onSavedContinue,
  }) onShowExportContainerGuideDialog;
  final Future<void> Function(BuildContext context, TripModel trip, String targetPlate)
      onShowMoreTripActions;
  final String Function(String? currentHito) resolveNextHitoLabel;

  const ActiveTripCard({
    super.key,
    required this.trip,
    required this.targetPlate,
    required this.gpsStatusAsync,
    required this.buildPendingChangeBanner,
    required this.onPendingChangeBlocked,
    required this.onShowEndTripDialog,
    required this.onShowChangeHitoModal,
    required this.onShowExportContainerGuideDialog,
    required this.onShowMoreTripActions,
    required this.resolveNextHitoLabel,
  });

  /// Etiqueta de acción protagonista inequívoca basada en el hito real actual y la ruta.
  ({String ctaLabel, IconData ctaIcon, bool isFinishAction, TripMilestone? targetMilestone})
      _resolveNextMilestoneAction(
    TripModel trip,
    GpsUnit? gpsUnit,
  ) {
    final currentMilestone = TripMilestone.fromRaw(trip.hitoActual);
    final isInitialStage = currentMilestone == TripMilestone.asignado ||
        currentMilestone == TripMilestone.enRutaOrigen;
    final alreadyInsideLoadingPlant = isInitialStage &&
        CabinMissionSegments.geofenceMatchesTarget(gpsUnit?.currentGeofence, trip.client);

    final plantLabel = CabinMissionSegments.formatGeofenceLabel(
      trip.client.trim().isNotEmpty ? trip.client : trip.origin,
    ).toUpperCase();
    final destLabel = CabinMissionSegments.formatGeofenceLabel(
      CabinMissionSegments.resolveFinalDestination(
        destination: trip.destination,
        puntoDescarga: trip.puntoDescarga,
      ),
    ).toUpperCase();

    if (currentMilestone.shouldHighlightFinish) {
      return (
        ctaLabel: 'FINALIZAR VIAJE',
        ctaIcon: Icons.check_circle_rounded,
        isFinishAction: true,
        targetMilestone: null,
      );
    }

    if (alreadyInsideLoadingPlant) {
      return (
        ctaLabel: 'CONFIRMAR: LLEGUÉ A $plantLabel',
        ctaIcon: Icons.location_on_rounded,
        isFinishAction: false,
        targetMilestone: TripMilestone.enFaenaCarga,
      );
    }

    switch (currentMilestone) {
      case TripMilestone.asignado:
        return (
          ctaLabel: 'AVANZAR: SALÍ HACIA $plantLabel',
          ctaIcon: Icons.play_arrow_rounded,
          isFinishAction: false,
          targetMilestone: TripMilestone.enRutaOrigen,
        );
      case TripMilestone.enRutaOrigen:
        return (
          ctaLabel: 'AVANZAR: LLEGUÉ A $plantLabel',
          ctaIcon: Icons.flag_rounded,
          isFinishAction: false,
          targetMilestone: TripMilestone.enFaenaCarga,
        );
      case TripMilestone.enFaenaCarga:
        return (
          ctaLabel: 'AVANZAR: SALÍ HACIA $destLabel',
          ctaIcon: Icons.local_shipping_rounded,
          isFinishAction: false,
          targetMilestone: TripMilestone.enRutaDestino,
        );
      case TripMilestone.enRutaDestino:
        return (
          ctaLabel: 'AVANZAR: LLEGUÉ A $destLabel',
          ctaIcon: Icons.where_to_vote_rounded,
          isFinishAction: false,
          targetMilestone: TripMilestone.enDestinoDescarga,
        );
      default:
        final next = currentMilestone.next ?? TripMilestone.enFaenaCarga;
        return (
          ctaLabel: 'AVANZAR: ${next.label.toUpperCase()}',
          ctaIcon: Icons.fast_forward_rounded,
          isFinishAction: false,
          targetMilestone: next,
        );
    }
  }

  Future<void> _executeAdvanceMilestone(
    BuildContext context,
    WidgetRef ref,
    TripModel trip,
    String targetPlate,
    TripMilestone targetMilestone,
  ) async {
    final colors = context.heirlogColors;
    try {
      final repo = ref.read(tripRepositoryProvider);
      final gpsUnit = ref.read(singleVehicleGpsProvider(targetPlate)).value;
      await repo.registrarHito(
        trip.id,
        targetMilestone.persistedValue,
        currentOdometerKm: gpsUnit?.hardwareMileageKm,
        currentLat: gpsUnit?.position.latitude,
        currentLng: gpsUnit?.position.longitude,
      );
      if (context.mounted) {
        final queuedOffline = repo.lastWriteWasQueuedOffline;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              queuedOffline
                  ? 'Hito "${targetMilestone.label}" guardado offline — se sincronizará al volver la señal'
                  : '✓ Hito avanzado a: "${targetMilestone.label}"',
              style: queuedOffline
                  ? TextStyle(color: colors.onAccent, fontWeight: FontWeight.bold)
                  : null,
            ),
            duration: const Duration(seconds: 3),
            backgroundColor: queuedOffline ? colors.accent : colors.success,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('No se pudo registrar el hito: $e'),
            backgroundColor: colors.danger,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.heirlogColors;
    final pendingArrival = ref.watch(pendingArrivalProvider);
    final gpsUnit = gpsStatusAsync.value?.unit;
    final currentMilestone = TripMilestone.fromRaw(trip.hitoActual);
    final missionSegments = CabinMissionSegments.buildFromTrip(trip);
    final destDisplay = CabinMissionSegments.resolveFinalDestination(
      destination: trip.destination,
      puntoDescarga: trip.puntoDescarga,
    );
    final needsExportDocs = trip.tipoOperacion == 'exportacion' &&
        ((trip.containerNumber ?? '').trim().isEmpty ||
            (trip.guideNumber ?? '').trim().isEmpty);

    final isDark = AppTheme.isDark(context);
    final isDirectNoCargoTrip = !trip.isOperativo;

    // Origen visual del viaje (Despacho Central vs Manual Comercial vs Sin Ganancia)
    late final String originBadgeLabel;
    late final IconData originBadgeIcon;
    late final Color originBadgeColor;
    late final Color originBadgeBg;

    if (isDirectNoCargoTrip) {
      originBadgeLabel = trip.isRetiroAnticipado
          ? 'SIN GANANCIA · RETIRO'
          : 'SIN GANANCIA · TALLER';
      originBadgeIcon = trip.isRetiroAnticipado
          ? Icons.inventory_2_outlined
          : Icons.build_circle_outlined;
      originBadgeColor = colors.neutralBadge;
      originBadgeBg = colors.neutralBadgeSoft;
    } else if (trip.origenRegistro == 'web_despacho') {
      originBadgeLabel = 'DESPACHO CENTRAL';
      originBadgeIcon = Icons.hub_outlined;
      originBadgeColor = colors.accentDeep;
      originBadgeBg = colors.accentSoft;
    } else {
      originBadgeLabel = 'MANUAL · COMERCIAL';
      originBadgeIcon = Icons.edit_road_rounded;
      originBadgeColor = colors.manualBadge;
      originBadgeBg = colors.manualBadgeSoft;
    }

    final nextAction = _resolveNextMilestoneAction(trip, gpsUnit);
    final showExportStrip = !isDirectNoCargoTrip && needsExportDocs;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(15.0),
      decoration: BoxDecoration(
        color: colors.cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border, width: 1.0),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.28 : 0.05),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ═══════════════════════════════════════════════════════════════
          // ZONA 1: CABECERA EN 1 SOLA FILA
          // Badge de origen (izq) + Píldora en vivo ModoGPS (der), sin bordes pesados
          // ═══════════════════════════════════════════════════════════════
          Row(
            children: [
              Flexible(
                flex: 5,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                      decoration: BoxDecoration(
                        color: originBadgeBg,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(originBadgeIcon, size: 12.5, color: originBadgeColor),
                          const SizedBox(width: 5),
                          Text(
                            originBadgeLabel,
                            style: TextStyle(
                              color: originBadgeColor,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.4,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                flex: 6,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: ModoGpsStatusPill(gpsStatusAsync: gpsStatusAsync),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Alertas operativas críticas (confirmación de cambio / llegada geocerca / monitor ruta)
          if (trip.requiereConfirmacionCambio) buildPendingChangeBanner(context, trip),

          if (pendingArrival != null && pendingArrival.tripId == trip.id)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colors.successSoft,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: colors.success, width: 1.4),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.check_circle, color: colors.success, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '¡Llegada Detectada: ${pendingArrival.destino}!',
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontWeight: FontWeight.bold,
                            fontSize: 13.5,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: colors.success.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          'GEOCERCA GPS',
                          style: TextStyle(
                            color: colors.success,
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    'Ingreso a ${pendingArrival.geocerca ?? pendingArrival.destino} (${DateFormat('HH:mm').format(pendingArrival.detectedAt)}). Confirma para registrar hora real.',
                    style: TextStyle(color: colors.textSecondary, fontSize: 11.5),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: colors.success,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      icon: const Icon(Icons.done_all, size: 17),
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          'CONFIRMAR LLEGADA A ${pendingArrival.destino.toUpperCase()}',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                        ),
                      ),
                      onPressed: () async {
                        await ref.read(silentNavigatorServiceProvider).confirmLegArrival(
                              trip: trip,
                              tramoId: pendingArrival.tramoId,
                            );
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('✓ Llegada a ${pendingArrival.destino} confirmada'),
                              backgroundColor: colors.success,
                            ),
                          );
                        }
                      },
                    ),
                  ),
                ],
              ),
            ),

          Builder(
            builder: (ctx) {
              final monitorState =
                  ref.watch(routeMonitorStreamProvider(targetPlate)).value ?? RouteMonitorState();
              if (monitorState.activeAlerts.isEmpty && monitorState.passedTolls.isEmpty) {
                return const SizedBox.shrink();
              }

              return Column(
                children: [
                  ...monitorState.activeAlerts.take(2).map((alert) {
                    final isRomana = alert.tipo == TipoPuntoInfraestructura.romana;
                    final isRestriccion = alert.tipo == TipoPuntoInfraestructura.restriccion;
                    final alertColor = isRomana
                        ? colors.warning
                        : (isRestriccion ? colors.danger : colors.info);
                    final alertBg = isRomana
                        ? colors.warningSoft
                        : (isRestriccion ? colors.dangerSoft : colors.infoSoft);

                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                      decoration: BoxDecoration(
                        color: alertBg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: alertColor.withValues(alpha: 0.55), width: 1.1),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            isRomana ? Icons.balance : (isRestriccion ? Icons.block : Icons.toll),
                            color: alertColor,
                            size: 18,
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  alert.title,
                                  style: TextStyle(
                                    color: alertColor,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12,
                                  ),
                                ),
                                Text(
                                  alert.message,
                                  style: TextStyle(color: colors.textSecondary, fontSize: 11),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
                  if (monitorState.passedTolls.isNotEmpty)
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                      decoration: BoxDecoration(
                        color: colors.successSoft,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: colors.success.withValues(alpha: 0.4)),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.toll_outlined, color: colors.success, size: 15),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              'Peajes cruzados: ${monitorState.passedTolls.length} · Est. \$${monitorState.estimatedTollsTotal.toInt()}',
                              style: TextStyle(
                                color: colors.success,
                                fontWeight: FontWeight.bold,
                                fontSize: 11.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),

          // ═══════════════════════════════════════════════════════════════
          // ZONA 2: STEPPER DE RUTA HORIZONTAL (3 nodos comercial / 2 nodos directo)
          // ═══════════════════════════════════════════════════════════════
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            decoration: BoxDecoration(
              color: colors.surfaceElevated,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: colors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _buildHorizontalRouteNode(
                        context,
                        icon: Icons.radio_button_checked_rounded,
                        color: colors.success,
                        roleLabel: 'Origen',
                        placeName: trip.origin,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 10, left: 4, right: 4),
                      child: Icon(Icons.arrow_forward_rounded, size: 15, color: colors.textMuted),
                    ),
                    if (!isDirectNoCargoTrip && trip.client.trim().isNotEmpty) ...[
                      Expanded(
                        child: _buildHorizontalRouteNode(
                          context,
                          icon: Icons.factory_outlined,
                          color: currentMilestone.isInTramoT2
                              ? colors.success
                              : (currentMilestone.isInFaena ? colors.accentDeep : colors.info),
                          roleLabel: 'Faena',
                          placeName: trip.client,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: 10, left: 4, right: 4),
                        child: Icon(Icons.arrow_forward_rounded, size: 15, color: colors.textMuted),
                      ),
                    ],
                    Expanded(
                      child: _buildHorizontalRouteNode(
                        context,
                        icon: Icons.location_on_rounded,
                        color:
                            currentMilestone.shouldHighlightFinish ? colors.success : colors.danger,
                        roleLabel: 'Destino',
                        placeName: destDisplay,
                      ),
                    ),
                  ],
                ),
                if (trip.paradasIntermedias != null && trip.paradasIntermedias!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: trip.paradasIntermedias!
                        .map(
                          (stop) => Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                            decoration: BoxDecoration(
                              color: colors.warningSoft,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'Parada: $stop',
                              style: TextStyle(
                                color: colors.warning,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ],
              ],
            ),
          ),

          // Tramos T1 / T2: solo para viajes comerciales con carga (2 tarjetas limpias lado a lado)
          if (!isDirectNoCargoTrip && missionSegments.isNotEmpty) ...[
            const SizedBox(height: 9),
            Row(
              children: [
                for (int i = 0; i < missionSegments.length; i++) ...[
                  Expanded(
                    child: Builder(
                      builder: (_) {
                        final seg = missionSegments[i];
                        final segColor = seg.isDone
                            ? colors.success
                            : (seg.isCurrent ? colors.info : colors.textMuted);
                        final segBg = seg.isDone
                            ? colors.successSoft
                            : (seg.isCurrent ? colors.infoSoft : colors.inputFill);
                        final stageText = seg.isDone
                            ? 'Completado'
                            : (seg.isCurrent ? 'En curso' : 'Pendiente');

                        return Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          decoration: BoxDecoration(
                            color: segBg,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  seg.isDone
                                      ? Icons.check_circle_rounded
                                      : (seg.isCurrent
                                          ? Icons.play_circle_filled_rounded
                                          : Icons.radio_button_unchecked_rounded),
                                  size: 14,
                                  color: segColor,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  '${seg.badgeLabel} · $stageText',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: seg.isCurrent || seg.isDone
                                        ? segColor
                                        : colors.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  if (i < missionSegments.length - 1) const SizedBox(width: 8),
                ],
              ],
            ),
          ],

          // ═══════════════════════════════════════════════════════════════
          // ZONA 3: REQUISITO CONTEXTUAL COMPACTO / METADATOS (Contenedor, Guía, Rampla)
          // ═══════════════════════════════════════════════════════════════
          if (showExportStrip) ...[
            const SizedBox(height: 9),
            InkWell(
              onTap: () => onShowExportContainerGuideDialog(context, trip),
              borderRadius: BorderRadius.circular(10),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: colors.warningSoft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: colors.warning.withValues(alpha: 0.45), width: 0.9),
                ),
                child: Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, color: colors.warning, size: 16),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Requisito: Ingresar Contenedor ISO y Guía al salir de faena',
                        style: TextStyle(
                          color: colors.warning,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          height: 1.25,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Icon(Icons.chevron_right_rounded, color: colors.warning, size: 17),
                  ],
                ),
              ),
            ),
          ],

          if ((trip.patenteRemolque != null && trip.patenteRemolque!.trim().isNotEmpty) ||
              (!isDirectNoCargoTrip &&
                  ((trip.containerNumber != null && trip.containerNumber!.trim().isNotEmpty) ||
                      (trip.guideNumber != null && trip.guideNumber!.trim().isNotEmpty)))) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if (trip.patenteRemolque != null && trip.patenteRemolque!.trim().isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                    decoration: BoxDecoration(
                      color: colors.inputFill,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.rv_hookup_rounded, size: 12, color: colors.textSecondary),
                        const SizedBox(width: 4),
                        Text(
                          'Rampla ${trip.patenteRemolque!.trim().toUpperCase()}',
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (!isDirectNoCargoTrip &&
                    trip.containerNumber != null &&
                    trip.containerNumber!.trim().isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                    decoration: BoxDecoration(
                      color: colors.inputFill,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.inventory_2_outlined, size: 12, color: colors.accentDeep),
                        const SizedBox(width: 4),
                        Text(
                          trip.containerNumber!.trim(),
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (!isDirectNoCargoTrip &&
                    trip.guideNumber != null &&
                    trip.guideNumber!.trim().isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                    decoration: BoxDecoration(
                      color: colors.inputFill,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.receipt_long_outlined, size: 12, color: colors.textSecondary),
                        const SizedBox(width: 4),
                        Text(
                          'Guía ${trip.guideNumber!.trim()}',
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ],

          // ═══════════════════════════════════════════════════════════════
          // ZONA 4: ACCIÓN PRINCIPAL "TERMINAR VIAJE" SIEMPRE VISIBLE
          // + Respaldo manual compacto de hitos + Barra secundaria limpia
          // ═══════════════════════════════════════════════════════════════
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor:
                    currentMilestone.shouldHighlightFinish ? colors.success : colors.accent,
                foregroundColor:
                    currentMilestone.shouldHighlightFinish ? Colors.white : colors.onAccent,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                elevation: 0,
              ),
              onPressed: () async {
                final liveTrip = ref.read(activeTripProvider(trip.id)) ?? trip;
                if (liveTrip.requiereConfirmacionCambio) {
                  onPendingChangeBlocked(context, liveTrip);
                  return;
                }
                await onShowEndTripDialog(context, liveTrip, targetPlate);
              },
              icon: const Icon(Icons.check_circle_rounded, size: 19),
              label: const FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  'TERMINAR VIAJE',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
            ),
          ),

          // Control secundario compacto de respaldo manual de hitos (solo viajes comerciales / con hitos)
          if (!isDirectNoCargoTrip) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: colors.surfaceElevated,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: colors.border),
              ),
              child: Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: InkWell(
                      onTap: () {
                        if (trip.requiereConfirmacionCambio) {
                          onPendingChangeBlocked(context, trip);
                          return;
                        }
                        onShowChangeHitoModal(context, trip);
                      },
                      borderRadius: BorderRadius.circular(6),
                      child: Row(
                        children: [
                          Icon(Icons.flag_outlined, size: 13.5, color: colors.textMuted),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              'Hito: ${currentMilestone.label}',
                              style: TextStyle(
                                color: colors.textSecondary,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (!nextAction.isFinishAction && nextAction.targetMilestone != null) ...[
                    const SizedBox(width: 8),
                    Flexible(
                      flex: 2,
                      child: InkWell(
                        onTap: () async {
                          final liveTrip = ref.read(activeTripProvider(trip.id)) ?? trip;
                          if (liveTrip.requiereConfirmacionCambio) {
                            onPendingChangeBlocked(context, liveTrip);
                            return;
                          }
                          final targetMilestone = nextAction.targetMilestone;
                          if (targetMilestone == null) return;

                          final liveNeedsDocs = liveTrip.tipoOperacion == 'exportacion' &&
                              ((liveTrip.containerNumber ?? '').trim().isEmpty ||
                                  (liveTrip.guideNumber ?? '').trim().isEmpty);
                          if (targetMilestone == TripMilestone.enRutaDestino && liveNeedsDocs) {
                            await onShowExportContainerGuideDialog(
                              context,
                              liveTrip,
                              onSavedContinue: () => _executeAdvanceMilestone(
                                context,
                                ref,
                                liveTrip,
                                targetPlate,
                                targetMilestone,
                              ),
                            );
                            return;
                          }

                          await _executeAdvanceMilestone(
                            context,
                            ref,
                            liveTrip,
                            targetPlate,
                            targetMilestone,
                          );
                        },
                        borderRadius: BorderRadius.circular(8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: colors.accentSoft,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'Avanzar hito',
                                  style: TextStyle(
                                    color: colors.accentDeep,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(width: 2),
                                Icon(Icons.chevron_right_rounded,
                                    size: 15, color: colors.accentDeep),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 9),

          // Barra secundaria inferior limpia (Navegar · [Contenedor / Guía si aplica] · Gastos / Más)
          Row(
            children: [
              Expanded(
                child: _buildQuickTripActionButton(
                  context,
                  icon: Icons.navigation_outlined,
                  label: 'Navegar',
                  accentColor: colors.accentDeep,
                  onTap: () {
                    if (trip.requiereConfirmacionCambio) {
                      onPendingChangeBlocked(context, trip);
                      return;
                    }
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => CabinNavigatorScreen(
                          tripId: trip.id,
                          idEmpresa: trip.idEmpresa,
                          vehicleId: trip.vehicleId ?? targetPlate,
                          originName: trip.origin,
                          clientName: trip.client,
                          destinationName: destDisplay,
                          waypoints: (trip.paradasIntermedias ?? const <String>[])
                              .map((s) => s.trim())
                              .where((s) => s.isNotEmpty)
                              .map((s) => CabinWaypoint(name: s))
                              .toList(),
                          initialStatusLabel:
                              CabinMissionSegments.normalizeHitoLabel(trip.hitoActual),
                          onAdvanceMilestone: () async {
                            final liveTrip = ref.read(activeTripProvider(trip.id)) ?? trip;
                            final dynamicNext = resolveNextHitoLabel(liveTrip.hitoActual);
                            final liveGps = ref.read(singleVehicleGpsProvider(targetPlate)).value;
                            await ref.read(tripRepositoryProvider).registrarHito(
                                  liveTrip.id,
                                  dynamicNext,
                                  currentOdometerKm: liveGps?.hardwareMileageKm,
                                  currentLat: liveGps?.position.latitude,
                                  currentLng: liveGps?.position.longitude,
                                );
                          },
                        ),
                      ),
                    );
                  },
                ),
              ),
              if (!isDirectNoCargoTrip) ...[
                const SizedBox(width: 7),
                Expanded(
                  child: _buildQuickTripActionButton(
                    context,
                    icon: Icons.inventory_2_outlined,
                    label: 'Contenedor / Guía',
                    accentColor: needsExportDocs ? colors.warning : colors.textPrimary,
                    showBadgeDot: needsExportDocs,
                    onTap: () => onShowExportContainerGuideDialog(context, trip),
                  ),
                ),
              ],
              const SizedBox(width: 7),
              Expanded(
                child: _buildQuickTripActionButton(
                  context,
                  icon: Icons.receipt_long_outlined,
                  label: 'Gastos / Más',
                  accentColor: colors.info,
                  onTap: () => onShowMoreTripActions(context, trip, targetPlate),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildHorizontalRouteNode(
    BuildContext context, {
    required IconData icon,
    required Color color,
    required String roleLabel,
    required String placeName,
  }) {
    final colors = context.heirlogColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13.5, color: color),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                roleLabel,
                style: TextStyle(
                  color: colors.textMuted,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        const SizedBox(height: 3),
        Text(
          placeName,
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 12,
            fontWeight: FontWeight.w700,
            height: 1.2,
          ),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }

  Widget _buildQuickTripActionButton(
    BuildContext context, {
    required IconData icon,
    required String label,
    required Color accentColor,
    required VoidCallback onTap,
    bool showBadgeDot = false,
  }) {
    final colors = context.heirlogColors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(11),
      child: Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        decoration: BoxDecoration(
          color: colors.surfaceElevated,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(
            color: showBadgeDot ? accentColor.withValues(alpha: 0.65) : colors.border,
          ),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  Icon(icon, size: 15, color: accentColor),
                  if (showBadgeDot)
                    Positioned(
                      right: -3,
                      top: -3,
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: colors.warning,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

