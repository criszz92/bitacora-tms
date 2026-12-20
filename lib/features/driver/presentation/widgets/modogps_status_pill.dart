import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../admin/domain/services/modogps_service.dart';
import '../../domain/services/cabin_routing_service.dart';

/// Píldora diagnóstica en vivo de ModoGPS para cabina
/// (evita congelamiento eterno en "Sincronizando...").
class ModoGpsStatusPill extends StatelessWidget {
  final AsyncValue<SingleVehicleGpsState> gpsStatusAsync;

  const ModoGpsStatusPill({
    super.key,
    required this.gpsStatusAsync,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.heirlogColors;

    final state = gpsStatusAsync.when(
      data: (s) => s,
      loading: () => const SingleVehicleGpsState.syncing(),
      error: (_, _) => const SingleVehicleGpsState(
        status: GpsTelemetryStatus.noSignal,
        message: 'Sin señal ModoGPS',
      ),
    );

    late final Color pillColor;
    late final Color pillBg;
    late final String label;
    bool pulsing = false;

    switch (state.status) {
      case GpsTelemetryStatus.syncing:
        pillColor = colors.textMuted;
        pillBg = colors.surfaceElevated;
        label = 'Sincronizando GPS...';
        pulsing = true;
        break;
      case GpsTelemetryStatus.inactive:
        pillColor = colors.textMuted;
        pillBg = colors.surfaceElevated;
        label = state.message ?? 'ModoGPS inactivo';
        break;
      case GpsTelemetryStatus.noSignal:
        pillColor = colors.warning;
        pillBg = colors.warningSoft;
        label = state.message ?? 'Sin señal ModoGPS';
        break;
      case GpsTelemetryStatus.connected:
        final unit = state.unit;
        if (unit == null) {
          pillColor = colors.warning;
          pillBg = colors.warningSoft;
          label = 'Sin señal ModoGPS';
        } else {
          final inGeofence =
              unit.currentGeofence != null && unit.currentGeofence!.trim().isNotEmpty;
          final geo = inGeofence
              ? CabinMissionSegments.formatGeofenceLabel(unit.currentGeofence!)
              : '';
          final minsSinceUpdate = DateTime.now().difference(unit.lastUpdate).inMinutes;
          final stoppedSuffix = minsSinceUpdate >= 1 ? '$minsSinceUpdate min' : '0 km/h';

          if (unit.speed >= 2.0) {
            pillColor = colors.success;
            pillBg = colors.successSoft;
            label = 'En tránsito · ${unit.speed.toStringAsFixed(0)} km/h';
            pulsing = true;
          } else if (unit.isRalenti) {
            pillColor = colors.accentDeep;
            pillBg = colors.accentSoft;
            label = inGeofence ? 'En $geo · Ralentí' : 'Ralentí · $stoppedSuffix';
            pulsing = true;
          } else {
            pillColor = colors.info;
            pillBg = colors.infoSoft;
            label = inGeofence ? 'En $geo · Detenido' : 'Detenido · $stoppedSuffix';
            pulsing = true;
          }
        }
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: pillBg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (pulsing)
            _PulsingStatusDot(color: pillColor)
          else
            Icon(
              state.status == GpsTelemetryStatus.inactive
                  ? Icons.gps_off_rounded
                  : Icons.signal_wifi_off_rounded,
              size: 11,
              color: pillColor,
            ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                color: pillColor,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

class _PulsingStatusDot extends StatefulWidget {
  final Color color;

  const _PulsingStatusDot({required this.color});

  @override
  State<_PulsingStatusDot> createState() => _PulsingStatusDotState();
}

class _PulsingStatusDotState extends State<_PulsingStatusDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        return Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: widget.color,
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: widget.color.withValues(alpha: 0.3 + (_ctrl.value * 0.5)),
                blurRadius: 4 + (_ctrl.value * 4),
                spreadRadius: _ctrl.value * 1.2,
              ),
            ],
          ),
        );
      },
    );
  }
}

