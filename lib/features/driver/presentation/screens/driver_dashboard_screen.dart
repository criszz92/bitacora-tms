import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../widgets/end_trip_dialog.dart';
import '../widgets/end_shift_dialog.dart';
import '../widgets/smart_unit_selector.dart';
import '../../../trips/domain/services/container_validator.dart';
import 'cabin_navigator_screen.dart';
import '../../domain/services/cabin_routing_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../trips/data/repositories/trip_repository.dart';
import '../../../trips/presentation/providers/trip_provider.dart';
import '../../../admin/domain/models/company_config_model.dart';
import '../../../trips/domain/models/trip_milestone.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/shift_model.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../../admin/domain/models/incidencia_model.dart';
import 'package:uuid/uuid.dart';
import 'package:intl/intl.dart';
import '../../../admin/domain/services/modogps_service.dart';
import '../../../admin/domain/models/infraestructura_vial_model.dart';
import '../../../../core/utils/route_live_monitor.dart';
import '../../../../core/services/silent_navigator_service.dart';
import '../../../../core/services/app_update_service.dart';
import '../../../../core/widgets/app_update_dialog.dart';
import '../../../../core/services/push_notification_service.dart';
import '../../../../core/services/location_service.dart';
import '../../../trips/domain/services/fuzzy_search_service.dart';
import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../../core/constants/app_branding.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/glass_container.dart';

/// Lógica pura para ordenamiento cronológico y detección de nuevos despachos sin falsos positivos iniciales.
class ScheduledTripsQueueLogic {
  static List<TripModel> sortChronologically(List<TripModel> trips) {
    final copy = List<TripModel>.from(trips);
    copy.sort((a, b) {
      final dateA = a.fechaProgramada ?? a.startDate;
      final dateB = b.fechaProgramada ?? b.startDate;
      return dateA.compareTo(dateB);
    });
    return copy;
  }

  /// Detecta viajes recién asignados o con `requiereConfirmacionCambio == true`.
  /// En la carga inicial (`!hasInitialized`) solo registra los IDs existentes sin disparar alertas.
  static ({
    List<TripModel> toNotify,
    Set<String> updatedKnownIds,
    Set<String> updatedNotifiedChangeIds,
  }) detectNewOrChangedDispatches({
    required List<TripModel> currentTrips,
    required Set<String> knownIds,
    required Set<String> notifiedChangeIds,
    required bool hasInitialized,
  }) {
    final nextKnown = Set<String>.from(knownIds);
    final nextChangeNotified = Set<String>.from(notifiedChangeIds);
    final toNotify = <TripModel>[];

    if (!hasInitialized) {
      for (final t in currentTrips) {
        nextKnown.add(t.id);
        if (t.requiereConfirmacionCambio) {
          nextChangeNotified.add(t.id);
        }
      }
      return (
        toNotify: const <TripModel>[],
        updatedKnownIds: nextKnown,
        updatedNotifiedChangeIds: nextChangeNotified,
      );
    }

    for (final t in currentTrips) {
      final isNew = !nextKnown.contains(t.id);
      final isNewChange = t.requiereConfirmacionCambio && !nextChangeNotified.contains(t.id);
      if (isNew || isNewChange) {
        toNotify.add(t);
      }
      nextKnown.add(t.id);
      if (t.requiereConfirmacionCambio) {
        nextChangeNotified.add(t.id);
      } else {
        nextChangeNotified.remove(t.id);
      }
    }

    return (
      toNotify: toNotify,
      updatedKnownIds: nextKnown,
      updatedNotifiedChangeIds: nextChangeNotified,
    );
  }
}

class DriverDashboardScreen extends ConsumerStatefulWidget {
  const DriverDashboardScreen({super.key});

  @override
  ConsumerState<DriverDashboardScreen> createState() => _DriverDashboardScreenState();
}

class _DriverDashboardScreenState extends ConsumerState<DriverDashboardScreen> {
  // ARQ-013: Estado por instancia (sin `static`) para evitar fugas entre conductores en teléfonos compartidos
  final Set<String> _notifiedChangeTripIds = <String>{};
  bool _scheduledTripsInitialized = false;
  Set<String> _knownScheduledTripIds = <String>{};
  Set<String> _notifiedScheduledChangeIds = <String>{};
  final Set<String> _confirmingChangeTripIds = <String>{};

  String _keepAliveShiftId = '';
  String? _keepAlivePlate;
  String _appVersionLabel = AppBranding.appShortName;
  bool _completedTodayExpanded = false;
  final Set<String> _dismissedCancelledTripIds = <String>{};
  final Map<String, TripModel> _detectedCancelledTrips = <String, TripModel>{};
  final Set<String> _checkedDisappearedTripIds = <String>{};
  final Set<String> _reportedAutoDocKeys = <String>{};

  Future<void> _checkIfDisappearedTripWasCancelled(String tripId) async {
    if (tripId.isEmpty ||
        _dismissedCancelledTripIds.contains(tripId) ||
        _checkedDisappearedTripIds.contains(tripId)) {
      return;
    }
    _checkedDisappearedTripIds.add(tripId);
    try {
      final trip = await ref.read(tripRepositoryProvider).getTripById(tripId);
      if (!mounted || trip == null) return;
      if (trip.status == 'Cancelado' && !_dismissedCancelledTripIds.contains(trip.id)) {
        setState(() {
          _detectedCancelledTrips[trip.id] = trip;
        });
      }
    } catch (_) {
      // Si el viaje fue reasignado y no aplica lectura por isOwner(), ignorar silenciosamente
    }
  }

  List<TripModel> _collectVisibleCancelledTrips(List<TripModel> shiftTrips) {
    final byId = <String, TripModel>{};
    for (final t in shiftTrips) {
      if (t.status == 'Cancelado' && !_dismissedCancelledTripIds.contains(t.id)) {
        byId[t.id] = t;
      }
    }
    for (final entry in _detectedCancelledTrips.entries) {
      if (!_dismissedCancelledTripIds.contains(entry.key)) {
        byId[entry.key] = entry.value;
      }
    }
    return byId.values.toList();
  }

  Widget _buildOfflineSyncBanner(WidgetRef ref) {
    final syncState = ref.watch(cabinSyncStatusProvider).value ?? const CabinSyncSnapshot();
    if (!syncState.showIndicator) return const SizedBox.shrink();

    final colors = context.heirlogColors;
    final bool pending = syncState.hasPendingSync;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: colors.warningSoft,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: colors.warning.withValues(alpha: pending ? 0.72 : 0.45),
          width: 1.0,
        ),
      ),
      child: Row(
        children: [
          Icon(
            pending ? Icons.cloud_upload_outlined : Icons.cloud_off_rounded,
            color: colors.warning,
            size: 16,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              pending
                  ? 'Sin señal · Tus hitos y gastos se sincronizarán automáticamente al recuperar cobertura'
                  : 'Modo sin señal · Trabajando con datos en caché local',
              style: TextStyle(
                color: colors.warning,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCancelledAlertsBanner(List<TripModel> cancelledTrips) {
    if (cancelledTrips.isEmpty) return const SizedBox.shrink();
    final colors = context.heirlogColors;
    return Column(
      children: cancelledTrips.map((trip) {
        final motivo = (trip.motivoCancelacion ?? '').trim();
        return Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: colors.dangerSoft,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: colors.danger.withValues(alpha: 0.75), width: 1.3),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.cancel_rounded, color: colors.danger, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'SERVICIO ANULADO',
                      style: TextStyle(
                        color: colors.danger,
                        fontWeight: FontWeight.w900,
                        fontSize: 13.5,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white,
                      backgroundColor: colors.danger,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    onPressed: () {
                      setState(() {
                        _dismissedCancelledTripIds.add(trip.id);
                        _detectedCancelledTrips.remove(trip.id);
                      });
                    },
                    child: const Text(
                      'Entendido',
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '${trip.origin} ➔ ${trip.puntoDescarga ?? trip.destination}',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                motivo.isNotEmpty
                    ? 'Motivo: $motivo'
                    : 'Este servicio fue anulado desde Despacho Central.',
                style: TextStyle(color: colors.textSecondary, fontSize: 12),
              ),
            ],
          ),
        );
      }).toList(),
    );
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadAppVersion());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _runInitialDashboardChecks();
    });
  }

  Future<void> _loadAppVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      final ver = info.version.trim();
      if (ver.isNotEmpty) {
        setState(() => _appVersionLabel = 'v$ver');
      }
    } catch (_) {
      // Mantiene fallback de marca si PackageInfo no está disponible en test.
    }
  }

  Future<void> _openVerifiedOfficialApk() async {
    final release = await AppUpdateService.fetchLatestVerifiedRelease();
    if (!mounted) return;
    if (release == null || !AppUpdateService.isAllowedOtaUrl(release.apkUrl)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'No hay un APK oficial verificado publicado en este momento. Solicita el instalador a tu administrador.',
          ),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    await launchUrl(
      Uri.parse(release.apkUrl),
      mode: LaunchMode.externalApplication,
    );
  }

  Future<void> _runInitialDashboardChecks() async {
    if (!mounted) return;

    final currentShift = ref.read(activeShiftProvider).value;
    if (currentShift != null) {
      _ensureKeepAliveStarted(currentShift);
    }

    final update = await AppUpdateService.checkForUpdate();
    if (update != null && mounted) {
      await AppUpdateService.runGuardedDialog(
        () => AppUpdateDialog.show(context, update),
      );
    }
  }

  void _ensureKeepAliveStarted(ShiftModel shift) {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      return;
    }
    if (_keepAliveShiftId == shift.id && _keepAlivePlate == shift.patenteCamion) {
      return;
    }
    _keepAliveShiftId = shift.id;
    _keepAlivePlate = shift.patenteCamion;
    unawaited(
      LocationService.startKeepAlive(
        title: AppBranding.driverKeepAliveTitle,
        content: 'Camión: ${shift.patenteCamion} • Monitoreo Activo',
      ).catchError((_) {}),
    );
  }

  @override
  Widget build(BuildContext context) {
    // PRF-003: sincronizar modo GPS satelital (desactiva subidas redundantes a viajes/{id}/puntos cuando usa ModoGPS)
    ref.listen<AsyncValue<CompanyConfigModel?>>(driverCompanyConfigProvider, (previous, next) {
      final config = next.value;
      if (config == null) return;
      final usaSatelital = config.extras['usaGpsSatelital'] is bool
          ? config.extras['usaGpsSatelital'] as bool
          : true;
      unawaited(LocationService.setSatelliteGpsMode(usaSatelital));
    });

    // Mantener la app viva en segundo plano (Foreground Service) mientras haya una jornada activa
    ref.listen<AsyncValue<ShiftModel?>>(activeShiftProvider, (previous, next) {
      if (next.isLoading) return;
      final shift = next.value;
      if (shift != null) {
        _ensureKeepAliveStarted(shift);
      } else if (previous?.value != null || _keepAliveShiftId.isNotEmpty) {
        _keepAliveShiftId = '';
        _keepAlivePlate = null;
        LocationService.stopKeepAlive();
      }
    });

    // Detectar si un viaje activo desapareció (posible anulación en ruta ARQ-001) y alertar cambios en vivo (ARQ-012)
    ref.listen<AsyncValue<List<TripModel>>>(activeTripsProvider, (previous, next) {
      final prevList = previous?.value;
      final currList = next.value;
      if (currList != null) {
        bool shouldAlertChange = false;
        for (final t in currList) {
          if (t.requiereConfirmacionCambio && _notifiedChangeTripIds.add(t.id)) {
            shouldAlertChange = true;
          } else if (!t.requiereConfirmacionCambio) {
            _notifiedChangeTripIds.remove(t.id);
          }
        }
        if (shouldAlertChange) {
          SystemSound.play(SystemSoundType.alert);
          HapticFeedback.heavyImpact();
        }
      }
      if (prevList == null || currList == null) return;
      final currIds = currList.map((t) => t.id).toSet();
      for (final t in prevList) {
        if (!currIds.contains(t.id)) {
          unawaited(_checkIfDisappearedTripWasCancelled(t.id));
        }
      }
    });

    // Escuchar viajes programados desde Despacho Central (activo en Jornada Cerrada y Abierta)
    ref.listen<AsyncValue<List<TripModel>>>(scheduledTripsProvider, (previous, next) {
      final currentList = next.value;
      if (currentList == null) return;
      final prevList = previous?.value;
      if (prevList != null) {
        final currIds = currentList.map((t) => t.id).toSet();
        for (final t in prevList) {
          if (!currIds.contains(t.id)) {
            unawaited(_checkIfDisappearedTripWasCancelled(t.id));
          }
        }
      }
      final res = ScheduledTripsQueueLogic.detectNewOrChangedDispatches(
        currentTrips: currentList,
        knownIds: _knownScheduledTripIds,
        notifiedChangeIds: _notifiedScheduledChangeIds,
        hasInitialized: _scheduledTripsInitialized,
      );
      _scheduledTripsInitialized = true;
      _knownScheduledTripIds = res.updatedKnownIds;
      _notifiedScheduledChangeIds = res.updatedNotifiedChangeIds;

      for (final trip in res.toNotify) {
        final refDate = trip.fechaProgramada ?? trip.startDate;
        final hourStr = DateFormat('HH:mm').format(refDate);
        final routeParts = [
          if (trip.origin.trim().isNotEmpty) trip.origin.trim(),
          if (trip.client.trim().isNotEmpty) trip.client.trim(),
          if (trip.destination.trim().isNotEmpty) trip.destination.trim(),
        ];
        final detailLine = (trip.ultimoCambioResumen ?? '').trim();
        final body = detailLine.isNotEmpty
            ? '$detailLine · ${routeParts.join(' → ')} ($hourStr)'
            : '${routeParts.join(' → ')} · $hourStr';
        PushNotificationService.showCustomNotification(
          id: trip.id.hashCode,
          title: trip.requiereConfirmacionCambio
              ? 'Actualización de Servicio Programado'
              : 'Nuevo Servicio Programado',
          body: body,
        );
      }
    });

    // Listener top-level (fuera de when/data) y deduplicado para alertas de documentos críticos (CNT-036)
    ref.listen<AsyncValue<VehicleModel?>>(currentVehicleProvider, (previous, next) {
      final vehicle = next.value;
      final shift = ref.read(activeShiftProvider).value;
      if (vehicle == null || shift == null) return;
      final criticalDocs = vehicle.getExpiringDocuments(1);
      if (criticalDocs.isEmpty) return;
      for (final doc in criticalDocs) {
        final docName = doc['nombre'] as String;
        final days = doc['diasRestantes'] as int;
        final now = DateTime.now();
        final dayKey =
            '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
        final dedupKey = '${vehicle.id}:$docName:$dayKey';
        if (_reportedAutoDocKeys.add(dedupKey)) {
          _triggerAutoReport(ref, shift, vehicle, docName, days, deterministicId: 'AUTO-DOC-${vehicle.id}-${docName.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_')}-$dayKey');
        }
      }
    });

    final activeShiftAsync = ref.watch(activeShiftProvider);
    final shiftTripsAsync = ref.watch(currentShiftTripsProvider);
    final hasActiveShift = activeShiftAsync.value != null;
    final colors = context.heirlogColors;
    final isDark = AppTheme.isDark(context);

    return Scaffold(
      backgroundColor: colors.scaffoldBg,
      appBar: AppBar(
        backgroundColor: isDark ? colors.scaffoldBg.withValues(alpha: 0.92) : colors.cardBg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        titleSpacing: 4,
        bottom: isDark
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(1),
                child: Divider(height: 1, thickness: 1, color: colors.border),
              ),
        title: Row(
          children: [
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  AppBranding.driverAppBarTitle,
                  maxLines: 1,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 15.5,
                    letterSpacing: 0.1,
                    color: colors.textPrimary,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: hasActiveShift ? colors.successSoft : colors.inputFill,
                borderRadius: BorderRadius.circular(999),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  hasActiveShift ? 'EN JORNADA' : 'FUERA DE JORNADA',
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.4,
                    color: hasActiveShift ? colors.success : colors.textSecondary,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
        ),
      ),
      drawer: _buildDriverDrawer(context, ref),
      body: Stack(
        children: [
          if (isDark)
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0.0, -0.2),
                    radius: 0.85,
                    colors: [
                      colors.accent.withValues(alpha: 0.06),
                      colors.cardBg.withValues(alpha: 0.35),
                      colors.scaffoldBg,
                    ],
                    stops: const [0.0, 0.55, 1.0],
                  ),
                ),
              ),
            ),
          SafeArea(
            top: false,
            child: activeShiftAsync.when(
              data: (shift) {
                if (shift == null) {
                  return _buildNoShiftView(context, ref);
                }
                return _buildDashboardContent(context, ref, shiftTripsAsync, shift);
              },
              loading: () => Center(child: CircularProgressIndicator(color: colors.accent)),
              error: (err, stack) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text('Error al cargar jornada: $err', style: TextStyle(color: colors.danger)),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ================= PANTALLA DE BLOQUEO =================
  Widget _buildNoShiftView(BuildContext context, WidgetRef ref) {
    final colors = context.heirlogColors;
    final scheduledTrips = ref.watch(scheduledTripsProvider).value ?? const <TripModel>[];
    final activeTrips = ref.watch(activeTripsProvider).value ?? const <TripModel>[];
    final cancelledAlerts = _collectVisibleCancelledTrips(const <TripModel>[]);
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          18.0,
          16.0,
          18.0,
          MediaQuery.viewPaddingOf(context).bottom + 20,
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _buildOfflineSyncBanner(ref),
            if (cancelledAlerts.isNotEmpty) _buildCancelledAlertsBanner(cancelledAlerts),
            if (activeTrips.isNotEmpty) ...[
              ...activeTrips.map((t) => Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _buildTripCard(context, ref, t, t.vehicleId ?? ''),
                  )),
            ],
            if (scheduledTrips.isNotEmpty) ...[
              _buildScheduledTripsQueueSection(
                context: context,
                ref: ref,
                trips: scheduledTrips,
                activeShift: null,
              ),
              const SizedBox(height: 16),
            ],
            const SizedBox(height: 8),
            GlassContainer(
              padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 30.0),
              borderRadius: BorderRadius.circular(16),
              backgroundOpacity: 0.98,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 82,
                    height: 82,
                    decoration: BoxDecoration(
                      color: colors.accentSoft,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: colors.accent.withValues(alpha: 0.4),
                        width: 1.5,
                      ),
                    ),
                    child: Icon(
                      Icons.lock_clock_outlined,
                      size: 42,
                      color: colors.accent,
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    'Jornada Cerrada',
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.3,
                      color: colors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Para registrar viajes o gastos en ruta, debes iniciar tu día de trabajo indicando el camión y el kilometraje. (Puedes rendir viáticos desde el menú lateral.)',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 13.5,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 28),
                  SizedBox(
                    width: double.infinity,
                    height: 54,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: colors.accent,
                        foregroundColor: colors.onAccent,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      onPressed: () => _showSmartStartShiftSheet(context, ref),
                      icon: const Icon(Icons.play_arrow_rounded, size: 26),
                      label: const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          'INICIAR JORNADA',
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.8,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatTipoOperacionLabel(String tipo) {
    switch (tipo.trim().toLowerCase()) {
      case 'importacion':
        return 'Importación';
      case 'exportacion':
        return 'Exportación';
      default:
        return 'Carga General';
    }
  }

  /// Banner prominente con el detalle exacto (`ultimoCambioResumen`) y botón bloqueado anti doble-tap
  /// para confirmar modificaciones en vivo tanto en tarjetas `'Programado'` como `'En Ruta'` (`ARQ-012`).
  Widget _buildPendingChangeBanner(BuildContext context, TripModel trip) {
    final colors = context.heirlogColors;
    final isConfirming = _confirmingChangeTripIds.contains(trip.id);
    final summary = (trip.ultimoCambioResumen ?? '').trim();
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.warningSoft,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.accent, width: 1.4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.notifications_active_rounded, color: colors.accentDeep, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Despacho Central actualizó este servicio',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (summary.isNotEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: colors.cardBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: colors.accent.withValues(alpha: 0.45)),
              ),
              child: Text(
                summary,
                style: TextStyle(
                  color: colors.accentDeep,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  height: 1.35,
                ),
              ),
            )
          else
            Text(
              'Se modificaron datos del viaje (horario, ruta, unidad o relevo). Revisa el detalle y confirma recepción.',
              style: TextStyle(color: colors.textSecondary, fontSize: 11.5, height: 1.35),
            ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: colors.accent,
                foregroundColor: colors.onAccent,
                disabledBackgroundColor: colors.accent.withValues(alpha: 0.45),
                padding: const EdgeInsets.symmetric(vertical: 10),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: isConfirming
                  ? null
                  : () async {
                      setState(() => _confirmingChangeTripIds.add(trip.id));
                      try {
                        final repo = ref.read(tripRepositoryProvider);
                        await repo.confirmarCambioDespacho(trip.id);
                        _notifiedChangeTripIds.remove(trip.id);
                        if (context.mounted) {
                          final queued = repo.lastWriteWasQueuedOffline;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                queued
                                    ? 'Confirmación guardada offline — se sincronizará al volver la señal'
                                    : '✓ Cambio de Despacho Central confirmado',
                                style: queued
                                    ? TextStyle(color: colors.onAccent, fontWeight: FontWeight.bold)
                                    : null,
                              ),
                              backgroundColor: queued ? colors.accent : colors.success,
                            ),
                          );
                        }
                      } catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('Error al confirmar cambio: $e'),
                              backgroundColor: colors.danger,
                            ),
                          );
                        }
                      } finally {
                        if (mounted) {
                          setState(() => _confirmingChangeTripIds.remove(trip.id));
                        }
                      }
                    },
              icon: isConfirming
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: colors.onAccent),
                    )
                  : const Icon(Icons.check_circle_outline, size: 18),
              label: Text(
                isConfirming ? 'Confirmando...' : 'Confirmar Cambio Recibido',
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showPendingChangeBlockedSnack(BuildContext context, TripModel trip) {
    final colors = context.heirlogColors;
    final summary = (trip.ultimoCambioResumen ?? '').trim();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          summary.isNotEmpty
              ? 'Confirma primero el cambio de Despacho Central antes de continuar: $summary'
              : 'Confirma primero el cambio de Despacho Central antes de continuar.',
          style: TextStyle(color: colors.onAccent, fontWeight: FontWeight.w700),
        ),
        backgroundColor: colors.accent,
        duration: const Duration(seconds: 4),
      ),
    );
  }

  Future<void> _activateScheduledTrip(
    BuildContext context,
    WidgetRef ref,
    TripModel trip,
    ShiftModel? activeShift,
  ) async {
    final colors = context.heirlogColors;
    if (activeShift == null) {
      await _showSmartStartShiftSheet(context, ref, tripToActivate: trip);
      return;
    }
    try {
      await ref.read(tripRepositoryProvider).iniciarViajeProgramado(
            tripId: trip.id,
            idJornada: activeShift.id,
            vehicleId: activeShift.patenteCamion,
            patenteRemolque: trip.patenteRemolque,
          );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('✓ Servicio iniciado y activado en Viajes de la Jornada'),
            backgroundColor: colors.success,
          ),
        );
      }
    } on OfflineTransactionRequiredException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e.message,
              style: TextStyle(color: colors.onAccent, fontWeight: FontWeight.w600),
            ),
            backgroundColor: colors.accent,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al iniciar viaje: $e'), backgroundColor: colors.danger),
        );
      }
    }
  }

  /// Tarjeta resumida de "Próximo servicio" cuando ya hay un viaje activo (Modo Foco).
  Widget _buildUpcomingServiceCompactSection({
    required BuildContext context,
    required WidgetRef ref,
    required List<TripModel> trips,
    required ShiftModel activeShift,
  }) {
    final colors = context.heirlogColors;
    final sorted = ScheduledTripsQueueLogic.sortChronologically(trips);
    final nextTrip = sorted.first;
    final extraCount = sorted.length - 1;
    final schedDate = nextTrip.fechaProgramada ?? nextTrip.startDate;
    final dateLabel = DateFormat('dd/MM · HH:mm').format(schedDate);
    final opLabel = _formatTipoOperacionLabel(nextTrip.tipoOperacion);
    final routeText = [
      if (nextTrip.origin.trim().isNotEmpty) nextTrip.origin.trim(),
      if (nextTrip.client.trim().isNotEmpty) nextTrip.client.trim(),
      if ((nextTrip.puntoDescarga ?? nextTrip.destination).trim().isNotEmpty)
        (nextTrip.puntoDescarga ?? nextTrip.destination).trim(),
    ].join(' → ');

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 4, bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.accent.withValues(alpha: 0.45), width: 1.1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.schedule_send_rounded, color: colors.accentDeep, size: 16),
                  const SizedBox(width: 6),
                  Text(
                    'PRÓXIMO SERVICIO',
                    style: TextStyle(
                      color: colors.accentDeep,
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.6,
                    ),
                  ),
                  if (extraCount > 0) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: colors.accentSoft,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '+$extraCount en cola',
                        style: TextStyle(
                          color: colors.accentDeep,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              Text(
                '$opLabel · $dateLabel',
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            routeText,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w700,
              height: 1.3,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          if (nextTrip.requiereConfirmacionCambio) ...[
            const SizedBox(height: 10),
            _buildPendingChangeBanner(context, nextTrip),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Se activará al terminar tu viaje actual o al iniciarlo manualmente.',
                  style: TextStyle(color: colors.textMuted, fontSize: 11),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: colors.accentDeep,
                  side: BorderSide(color: colors.accent.withValues(alpha: 0.6)),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  minimumSize: const Size(0, 34),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
                onPressed: nextTrip.requiereConfirmacionCambio
                    ? () => _showPendingChangeBlockedSnack(context, nextTrip)
                    : () => _activateScheduledTrip(context, ref, nextTrip, activeShift),
                child: const Text('Iniciar', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildScheduledTripsQueueSection({
    required BuildContext context,
    required WidgetRef ref,
    required List<TripModel> trips,
    required ShiftModel? activeShift,
  }) {
    final colors = context.heirlogColors;
    final sorted = ScheduledTripsQueueLogic.sortChronologically(trips);
    final isClosed = activeShift == null;
    final sectionTitle = isClosed
        ? 'Servicios Programados (${sorted.length})'
        : 'Próximos Servicios (${sorted.length})';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.schedule_send_rounded, color: colors.accentDeep, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                sectionTitle,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: colors.textPrimary,
                  letterSpacing: 0.2,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        ...sorted.map((trip) {
          final schedDate = trip.fechaProgramada ?? trip.startDate;
          final dateLabel = DateFormat('dd/MM · HH:mm').format(schedDate);
          final opLabel = _formatTipoOperacionLabel(trip.tipoOperacion);
          final routeText = [
            if (trip.origin.trim().isNotEmpty) trip.origin.trim(),
            if (trip.client.trim().isNotEmpty) trip.client.trim(),
            if (trip.destination.trim().isNotEmpty) trip.destination.trim(),
          ].join(' → ');
          final unitParts = [
            if ((trip.vehicleId ?? '').trim().isNotEmpty) trip.vehicleId!.trim().toUpperCase(),
            if ((trip.patenteRemolque ?? '').trim().isNotEmpty) trip.patenteRemolque!.trim().toUpperCase(),
          ];
          final unitText = unitParts.isNotEmpty ? unitParts.join(' · ') : 'Unidad por confirmar';

          return Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: colors.cardBg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: colors.accent.withValues(alpha: 0.5),
                width: 1.2,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                      decoration: BoxDecoration(
                        color: colors.accentSoft,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: colors.accent.withValues(alpha: 0.5)),
                      ),
                      child: Text(
                        'DESPACHO CENTRAL',
                        style: TextStyle(
                          color: colors.accentDeep,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.6,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                      decoration: BoxDecoration(
                        color: colors.surfaceElevated,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: colors.border),
                      ),
                      child: Text(
                        opLabel,
                        style: TextStyle(color: colors.textSecondary, fontSize: 10, fontWeight: FontWeight.w600),
                      ),
                    ),
                    Text(
                      dateLabel,
                      style: TextStyle(
                        color: colors.accentDeep,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  routeText,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(Icons.local_shipping_outlined, size: 14, color: colors.textSecondary),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        unitText,
                        style: TextStyle(color: colors.textSecondary, fontSize: 12, fontWeight: FontWeight.w600),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                // ARQ-012: Banner obligatorio de confirmación de cambios en servicios 'Programado'
                if (trip.requiereConfirmacionCambio) _buildPendingChangeBanner(context, trip),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: trip.requiereConfirmacionCambio
                          ? colors.inputFill
                          : colors.accent,
                      foregroundColor: trip.requiereConfirmacionCambio
                          ? colors.textMuted
                          : colors.onAccent,
                      minimumSize: const Size(double.infinity, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      elevation: 0,
                      textStyle: const TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 13.5,
                        height: 1.15,
                      ),
                    ),
                    onPressed: trip.requiereConfirmacionCambio
                        ? () => _showPendingChangeBlockedSnack(context, trip)
                        : () => _activateScheduledTrip(context, ref, trip, activeShift),
                    icon: Icon(
                      trip.requiereConfirmacionCambio
                          ? Icons.lock_outline_rounded
                          : (isClosed ? Icons.play_circle_fill_rounded : Icons.play_arrow_rounded),
                      size: 18,
                    ),
                    label: Text(
                      trip.requiereConfirmacionCambio
                          ? 'Confirma el cambio antes de iniciar'
                          : (isClosed ? 'Iniciar Jornada y Tomar Servicio' : 'Comenzar Viaje'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 13.5,
                        height: 1.15,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        }),
      ],
    );
  }

  // ================= DRAWER (MENÚ LATERAL) =================
  Widget _buildDrawerItem({
    required BuildContext context,
    required IconData icon,
    required Color iconColor,
    required String title,
    String? subtitle,
    required VoidCallback onTap,
    Color? titleColor,
  }) {
    final colors = context.heirlogColors;
    return ListTile(
      dense: true,
      visualDensity: const VisualDensity(horizontal: 0, vertical: -1),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      leading: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: iconColor.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: iconColor.withValues(alpha: 0.25),
            width: 0.8,
          ),
        ),
        child: Icon(icon, size: 20, color: iconColor),
      ),
      title: Text(
        title,
        style: TextStyle(
          color: titleColor ?? colors.textPrimary,
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: subtitle != null
          ? Text(
              subtitle,
              style: TextStyle(color: colors.textMuted, fontSize: 11),
            )
          : null,
      onTap: onTap,
    );
  }

  Widget _buildDrawerSectionHeader(BuildContext context, String label) {
    final colors = context.heirlogColors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 6),
      child: Text(
        label,
        style: TextStyle(
          color: colors.textMuted,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.2,
        ),
      ),
    );
  }

  Widget _buildDriverDrawer(BuildContext context, WidgetRef ref) {
    final colors = context.heirlogColors;
    final user = ref.watch(currentUserProfileProvider).value;
    final activeShift = ref.watch(activeShiftProvider).value;
    final activeTrips = ref.watch(activeTripsProvider).value ?? const <TripModel>[];
    final vehicles = ref.watch(vehiclesProvider).value ?? const <VehicleModel>[];
    final isAdmin = user?.rol == 'ADMIN' || user?.isSuperAdmin == true;

    String displayName = 'Conductor';
    String initial = 'C';
    if (user != null && user.nombre.isNotEmpty) {
      final parts = user.nombre.trim().split(RegExp(r'\s+'));
      displayName = parts.length > 1 ? '${parts[0]} ${parts[1]}' : parts[0];
      initial = displayName[0].toUpperCase();
    }

    // Patente activa ÚNICAMENTE desde jornada abierta o viaje en curso (CERO hardcoding)
    final shiftPlate = activeShift?.patenteCamion.trim() ?? '';
    final tripPlate = activeTrips.isNotEmpty ? (activeTrips.first.vehicleId?.trim() ?? '') : '';
    final activePlate = shiftPlate.isNotEmpty ? shiftPlate : tripPlate;

    String unitSubtitle;
    bool hasActiveUnit = false;
    if (activePlate.isNotEmpty) {
      hasActiveUnit = true;
      final normActive = SmartUnitSelectorLogic.normalizePlate(activePlate);
      final matched = vehicles
          .where((v) => SmartUnitSelectorLogic.normalizePlate(v.patente) == normActive)
          .firstOrNull;
      final brandModel = matched != null
          ? '${matched.marca ?? ''} ${matched.modelo ?? ''}'.trim()
          : '';
      unitSubtitle = brandModel.isNotEmpty
          ? '$brandModel · ${activePlate.toUpperCase()}'
          : activePlate.toUpperCase();
    } else {
      unitSubtitle = 'Sin unidad asignada · Jornada cerrada';
    }

    return Drawer(
      backgroundColor: colors.cardBg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      child: Container(
        decoration: BoxDecoration(
          color: colors.cardBg,
          border: Border(
            right: BorderSide(color: colors.border, width: 1),
          ),
        ),
        child: SafeArea(
          child: ListView(
            padding: EdgeInsets.only(bottom: MediaQuery.viewPaddingOf(context).bottom + 12),
            children: [
              // Cabecera de Perfil
              Container(
                padding: const EdgeInsets.fromLTRB(18, 20, 18, 16),
                decoration: BoxDecoration(
                  color: colors.surfaceElevated,
                  border: Border(
                    bottom: BorderSide(color: colors.border, width: 1),
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(2.5),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: LinearGradient(
                          colors: [colors.accent, colors.accentDeep],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                      ),
                      child: CircleAvatar(
                        backgroundColor: colors.cardBg,
                        radius: 24,
                        child: Text(
                          initial,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 20,
                            color: colors.accentDeep,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            displayName,
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 3),
                          Text(
                            unitSubtitle,
                            style: TextStyle(
                              color: hasActiveUnit ? colors.accentDeep : colors.textSecondary,
                              fontSize: 12,
                              fontWeight: hasActiveUnit ? FontWeight.w600 : FontWeight.w500,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // SELECTOR DE APARIENCIA (CLARO / OSCURO / SISTEMA)
              _buildDrawerSectionHeader(context, 'APARIENCIA'),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                child: HeirlogThemeModeSelector(compact: true),
              ),

              // SECCIÓN: OPERACIÓN EN RUTA
              _buildDrawerSectionHeader(context, 'OPERACIÓN EN RUTA'),
              _buildDrawerItem(
                context: context,
                icon: Icons.local_gas_station_rounded,
                iconColor: colors.warning,
                title: 'Carga de Combustible',
                onTap: () {
                  context.pop();
                  _openExpenseGuarded(context, ref, 'Combustible');
                },
              ),
              _buildDrawerItem(
                context: context,
                icon: Icons.add_road_rounded,
                iconColor: colors.info,
                title: 'Peajes',
                onTap: () {
                  context.pop();
                  _openExpenseGuarded(context, ref, 'Peaje');
                },
              ),
              _buildDrawerItem(
                context: context,
                icon: Icons.receipt_long_rounded,
                iconColor: colors.accent,
                title: 'Rendición de Viáticos',
                onTap: () {
                  context.pop();
                  context.push('/viaticos-request');
                },
              ),

              Divider(color: colors.border, height: 18),

              // SECCIÓN: GESTIÓN Y FLOTA
              _buildDrawerSectionHeader(context, 'GESTIÓN Y FLOTA'),
              _buildDrawerItem(
                context: context,
                icon: Icons.radio_rounded,
                iconColor: colors.accentDeep,
                title: 'Canal de Flota (PTT)',
                subtitle: 'Avisos oficiales y radio de choferes',
                onTap: () {
                  context.pop();
                  context.push('/fleet-chat');
                },
              ),
              _buildDrawerItem(
                context: context,
                icon: Icons.badge_outlined,
                iconColor: colors.accent,
                title: 'Mi Perfil & Ficha',
                subtitle: 'Licencia, documentos y puntaje',
                onTap: () {
                  context.pop();
                  context.push('/driver-profile');
                },
              ),
              _buildDrawerItem(
                context: context,
                icon: Icons.analytics_outlined,
                iconColor: colors.info,
                title: 'Resumen del Mes',
                subtitle: 'Viajes, viáticos y comisiones',
                onTap: () {
                  context.pop();
                  context.push('/monthly-summary');
                },
              ),
              _buildDrawerItem(
                context: context,
                icon: Icons.build_circle_outlined,
                iconColor: colors.warning,
                title: 'Salud del Camión',
                subtitle: 'Mantenimiento y documentos',
                onTap: () {
                  context.pop();
                  _showVehicleMaintenanceDialog(context, ref);
                },
              ),
              _buildDrawerItem(
                context: context,
                icon: Icons.history_rounded,
                iconColor: colors.textSecondary,
                title: 'Agregar Viaje Pasado',
                subtitle: 'Olvidé registrar un viaje',
                onTap: () {
                  context.pop();
                  context.push('/retro-trip');
                },
              ),

              Divider(color: colors.border, height: 18),

              // SECCIÓN: SISTEMA
              _buildDrawerSectionHeader(context, 'SISTEMA'),
              _buildDrawerItem(
                context: context,
                icon: Icons.notifications_active_rounded,
                iconColor: colors.accent,
                title: 'Probar Alerta & Sonido',
                subtitle: 'Verificar altavoz y canal binaural',
                onTap: () async {
                  context.pop();
                  final result = await PushNotificationService.testAlertNotification();
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(result.message),
                        backgroundColor: result.success
                            ? (result.isWeb ? colors.info : colors.success)
                            : colors.warning,
                        duration: Duration(seconds: result.isWeb ? 7 : 4),
                        action: result.isWeb
                            ? SnackBarAction(
                                label: 'DESCARGAR APK',
                                textColor: Colors.white,
                                onPressed: () => unawaited(_openVerifiedOfficialApk()),
                              )
                            : null,
                      ),
                    );
                  }
                },
              ),
              _buildDrawerItem(
                context: context,
                icon: Icons.system_update_alt_rounded,
                iconColor: colors.success,
                title: 'Buscar Actualizaciones',
                subtitle: 'Verificar versión del sistema',
                onTap: () async {
                  context.pop();
                  final update = await AppUpdateService.checkForUpdate(
                    ignorePostponed: true,
                    force: true,
                  );
                  if (context.mounted) {
                    if (update != null) {
                      await AppUpdateService.runGuardedDialog(
                        () => AppUpdateDialog.show(context, update),
                        force: true,
                      );
                    } else {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: const Text('✅ Tienes la última versión instalada.'),
                          backgroundColor: colors.success,
                        ),
                      );
                    }
                  }
                },
              ),

              if (isAdmin) ...[
                Divider(color: colors.border, height: 18),
                _buildDrawerSectionHeader(context, 'ADMINISTRACIÓN'),
                _buildDrawerItem(
                  context: context,
                  icon: Icons.admin_panel_settings_outlined,
                  iconColor: colors.accentDeep,
                  title: 'Volver a Administración',
                  titleColor: colors.accentDeep,
                  onTap: () {
                    context.pop();
                    context.go('/admin');
                  },
                ),
              ],

              const SizedBox(height: 14),
              // Tarjeta informativa de plataforma
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14.0),
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: kIsWeb ? colors.infoSoft : colors.successSoft,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: (kIsWeb ? colors.info : colors.success).withValues(alpha: 0.35),
                      width: 0.9,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            kIsWeb ? Icons.language_rounded : Icons.android_rounded,
                            size: 16,
                            color: kIsWeb ? colors.info : colors.success,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              kIsWeb ? 'Acceso Web / PWA' : 'APK Nativa Android',
                              style: TextStyle(
                                color: kIsWeb ? colors.info : colors.success,
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: colors.cardBg,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: colors.border),
                            ),
                            child: Text(
                              _appVersionLabel,
                              style: TextStyle(color: colors.textSecondary, fontSize: 10, fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        kIsWeb
                            ? 'Estás conectado desde el navegador. Para habilitar GPS continuo en segundo plano y alertas con altavoz, instala la APK.'
                            : 'Instalación nativa con motor GPS en segundo plano y alertas prioritarias activas.',
                        style: TextStyle(color: colors.textSecondary, fontSize: 11),
                      ),
                      if (kIsWeb) ...[
                        const SizedBox(height: 8),
                        InkWell(
                          onTap: () => unawaited(_openVerifiedOfficialApk()),
                          child: Row(
                            children: [
                              Icon(Icons.download_for_offline_rounded, size: 14, color: colors.accentDeep),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  'Descargar APK Nativo Oficial ➔',
                                  style: TextStyle(
                                    color: colors.accentDeep,
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                    decoration: TextDecoration.underline,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14.0, vertical: 8.0),
                child: Container(
                  decoration: BoxDecoration(
                    color: colors.dangerSoft,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: colors.danger.withValues(alpha: 0.35),
                      width: 0.9,
                    ),
                  ),
                  child: ListTile(
                    dense: true,
                    leading: Icon(Icons.logout_rounded, color: colors.danger),
                    title: Text(
                      'Cerrar Sesión',
                      style: TextStyle(
                        color: colors.danger,
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                    onTap: () async {
                      context.pop();
                      await ref.read(authServiceProvider).signOut();
                      if (context.mounted) context.go('/login');
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ================= DASHBOARD REAL MÓVIL =================
  Widget _buildDashboardContent(
    BuildContext context,
    WidgetRef ref,
    AsyncValue<List<TripModel>> shiftTripsAsync,
    ShiftModel shift,
  ) {
    final colors = context.heirlogColors;
    final activeTrips = ref.watch(activeTripsProvider).value ?? const <TripModel>[];
    final scheduledTrips = ref.watch(scheduledTripsProvider).value ?? const <TripModel>[];
    final shiftTripsList = shiftTripsAsync.value ?? const <TripModel>[];
    final cancelledAlerts = _collectVisibleCancelledTrips(shiftTripsList);

    // Fusión deduplicada: garantiza que un viaje relevado/reasignado 'En Ruta' aparezca de inmediato
    // en cabina del Chofer B aunque su idJornada original fuera distinto (ARQ-002).
    final mergedById = <String, TripModel>{
      for (final t in shiftTripsList) t.id: t,
      for (final t in activeTrips) t.id: t,
    };
    final visibleTrips = mergedById.values.where((t) => t.status != 'Cancelado').toList();
    final inRouteTrips = visibleTrips.where((t) => t.status == 'En Ruta').toList()
      ..sort((a, b) => b.startDate.compareTo(a.startDate));
    final completedTrips = visibleTrips.where((t) => t.status != 'En Ruta').toList()
      ..sort((a, b) => b.startDate.compareTo(a.startDate));

    final activeCount = inRouteTrips.length;
    final hasActiveTrip = activeCount > 0;
    final double totalKmJornada = visibleTrips.fold(
      0.0,
      (acc, t) => acc + (t.totalKm ?? ((t.kmTramo1 ?? 0.0) + (t.kmTramo2 ?? 0.0))),
    );

    return ListView(
      padding: EdgeInsets.fromLTRB(
        16,
        12,
        16,
        MediaQuery.viewPaddingOf(context).bottom + 20,
      ),
      children: [
        _buildOfflineSyncBanner(ref),
        _buildExpirationBanner(ref),
        _buildCancelledAlertsBanner(cancelledAlerts),

        // Encabezado de jornada (adaptable sin overflow)
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Tus Registros',
                    style: TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w800,
                      color: colors.textPrimary,
                      letterSpacing: 0.2,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Icon(Icons.local_shipping_rounded, size: 13, color: colors.accentDeep),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          'Camión: ${shift.patenteCamion}',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: colors.textSecondary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            InkWell(
              onTap: () {
                final completedForClose = visibleTrips
                    .where((t) =>
                        t.status != 'En Ruta' &&
                        t.status != 'Cancelado' &&
                        t.status != 'Programado')
                    .toList();
                _showEndShiftDialog(
                  context,
                  ref,
                  shift,
                  completedTrips: completedForClose,
                  openTrips: inRouteTrips,
                );
              },
              borderRadius: BorderRadius.circular(10),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                decoration: BoxDecoration(
                  color: colors.dangerSoft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: colors.danger.withValues(alpha: 0.45), width: 0.9),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.stop_circle_rounded, color: colors.danger, size: 16),
                    const SizedBox(width: 5),
                    Text(
                      'Cerrar Jornada',
                      style: TextStyle(color: colors.danger, fontSize: 11.5, fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),

        // 3 píldoras independientes con fondo tintado suave directo sobre el fondo
        Row(
          children: [
            Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                decoration: BoxDecoration(
                  color: activeCount > 0 ? colors.successSoft : colors.inputFill,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.local_shipping_rounded,
                        size: 14.5,
                        color: activeCount > 0 ? colors.success : colors.textMuted,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '$activeCount ${activeCount == 1 ? 'Activo' : 'Activos'}',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 12,
                          color: activeCount > 0 ? colors.success : colors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                decoration: BoxDecoration(
                  color: colors.inputFill,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.route_rounded, size: 14.5, color: colors.textSecondary),
                      const SizedBox(width: 5),
                      Text(
                        '${totalKmJornada.toStringAsFixed(0)} KM Jornada',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 12,
                          color: colors.textPrimary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: InkWell(
                onTap: () => _showReportIncidentDialog(context, ref, shift),
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                  decoration: BoxDecoration(
                    color: colors.dangerSoft,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.report_problem_outlined, size: 14.5, color: colors.danger),
                        const SizedBox(width: 5),
                        Text(
                          'Incidencia',
                          style: TextStyle(
                            color: colors.danger,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),

        // Título sección + acceso rápido Nuevo Movimiento
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                hasActiveTrip ? 'Viaje Activo' : 'Viajes de la Jornada',
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w800,
                  color: colors.textPrimary,
                  letterSpacing: 0.2,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (hasActiveTrip)
              TextButton.icon(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () => _showStartMovementOptions(context, ref),
                icon: Icon(Icons.add_rounded, size: 16, color: colors.accentDeep),
                label: Text(
                  'Nuevo Movimiento',
                  style: TextStyle(
                    color: colors.accentDeep,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),

        // 1. VIAJE(S) ACTIVO(S) — Dominan la vista en Modo Foco
        if (shiftTripsAsync.isLoading && visibleTrips.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Center(child: CircularProgressIndicator(color: colors.accent)),
          )
        else if (shiftTripsAsync.hasError && visibleTrips.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Text('Error: ${shiftTripsAsync.error}', style: TextStyle(color: colors.danger)),
          )
        else if (hasActiveTrip) ...[
          for (final activeTrip in inRouteTrips)
            _buildTripCard(
              context,
              ref,
              activeTrip,
              (activeTrip.vehicleId?.isNotEmpty == true) ? activeTrip.vehicleId! : shift.patenteCamion,
            ),
        ] else ...[
          // Sin viaje activo: mostrar primero servicios programados listos para tomar
          if (scheduledTrips.isNotEmpty) ...[
            _buildScheduledTripsQueueSection(
              context: context,
              ref: ref,
              trips: scheduledTrips,
              activeShift: shift,
            ),
            const SizedBox(height: 8),
          ] else if (completedTrips.isEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 26),
              margin: const EdgeInsets.only(bottom: 14),
              decoration: BoxDecoration(
                color: colors.cardBg,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: colors.border),
              ),
              child: Column(
                children: [
                  Icon(Icons.local_shipping_outlined, size: 36, color: colors.textMuted),
                  const SizedBox(height: 10),
                  Text(
                    'Sin viajes activos en esta jornada',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Inicia una nueva actividad o espera asignación desde Despacho Central.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: colors.textSecondary, fontSize: 12),
                  ),
                ],
              ),
            ),

          // Botón protagonista para iniciar nueva actividad cuando no hay viaje en curso
          SizedBox(
            height: 54,
            width: double.infinity,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: colors.accent,
                foregroundColor: colors.onAccent,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              onPressed: () => _showStartMovementOptions(context, ref),
              icon: const Icon(Icons.add_box_rounded, size: 22),
              label: const FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  'INICIAR NUEVA ACTIVIDAD',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.6,
                    fontSize: 15,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
        ],

        // 2. PRÓXIMO SERVICIO (compacto debajo del viaje activo en Modo Foco)
        if (hasActiveTrip && scheduledTrips.isNotEmpty)
          _buildUpcomingServiceCompactSection(
            context: context,
            ref: ref,
            trips: scheduledTrips,
            activeShift: shift,
          ),

        // 3. COMPLETADOS HOY (sección plegable)
        if (completedTrips.isNotEmpty)
          _buildCompletedTodaySection(context, ref, completedTrips, shift, hasActiveTrip),
      ],
    );
  }

  Widget _buildCompletedTodaySection(
    BuildContext context,
    WidgetRef ref,
    List<TripModel> completedTrips,
    ShiftModel shift,
    bool hasActiveTrip,
  ) {
    final colors = context.heirlogColors;
    final isExpanded = !hasActiveTrip || _completedTodayExpanded;

    return Container(
      margin: const EdgeInsets.only(top: 4),
      decoration: BoxDecoration(
        color: colors.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: hasActiveTrip
                ? () => setState(() => _completedTodayExpanded = !_completedTodayExpanded)
                : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Icon(Icons.check_circle_outline_rounded, size: 17, color: colors.success),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Completados hoy (${completedTrips.length})',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (hasActiveTrip)
                    Icon(
                      isExpanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                      color: colors.textSecondary,
                      size: 20,
                    ),
                ],
              ),
            ),
          ),
          if (isExpanded) ...[
            Divider(height: 1, color: colors.border),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 10, 10, 2),
              child: Column(
                children: completedTrips
                    .map(
                      (item) => _buildCompletedTripCard(
                        context,
                        ref,
                        item,
                        (item.vehicleId?.isNotEmpty == true) ? item.vehicleId! : shift.patenteCamion,
                      ),
                    )
                    .toList(),
              ),
            ),
          ],
        ],
      ),
    );
  }

  void _showStartMovementOptions(BuildContext context, WidgetRef ref) {
    // Principio Fail-Closed: exigir jornada abierta o viaje asignado desde Web antes de crear movimiento en vivo
    final activeShift = ref.read(activeShiftProvider).value;
    final activeTrips = ref.read(activeTripsProvider).value ?? const <TripModel>[];
    if (activeShift == null && activeTrips.isEmpty) {
      showDialog(
        context: context,
        builder: (ctx) {
          final colors = ctx.heirlogColors;
          return AlertDialog(
            backgroundColor: colors.cardBg,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: colors.border),
            ),
            title: Row(
              children: [
                Icon(Icons.lock_clock_outlined, color: colors.accent),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Inicia tu jornada primero',
                    style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                ),
              ],
            ),
            content: Text(
              'Para iniciar un movimiento en vivo debes abrir tu jornada laboral y seleccionar una unidad real disponible de tu empresa.',
              style: TextStyle(color: colors.textSecondary, fontSize: 13.5, height: 1.4),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text('Cancelar', style: TextStyle(color: colors.textSecondary)),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.accent,
                  foregroundColor: colors.onAccent,
                ),
                onPressed: () {
                  Navigator.pop(ctx);
                  _showSmartStartShiftSheet(context, ref);
                },
                icon: const Icon(Icons.play_arrow_rounded, size: 18),
                label: const Text('Iniciar Jornada', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          );
        },
      );
      return;
    }

    showModalBottomSheet(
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
              20,
              14,
              20,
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
                  'Selecciona el Tipo de Movimiento',
                  style: TextStyle(color: colors.textPrimary, fontSize: 18, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 5),
                Text(
                  'Elige si inicias un servicio comercial o un desplazamiento sin ganancias.',
                  style: TextStyle(color: colors.textSecondary, fontSize: 13),
                ),
                const SizedBox(height: 18),
                _buildMovementOptionTile(
                  ctx,
                  icon: Icons.local_shipping,
                  color: colors.success,
                  title: 'Viaje Operativo (Comercial)',
                  subtitle: 'Flete con cliente y tarifa. Suma comisión y viáticos según corresponda.',
                  onTap: () {
                    Navigator.pop(ctx);
                    context.push('/add-trip?tipo=operativo');
                  },
                ),
                const SizedBox(height: 12),
                _buildMovementOptionTile(
                  ctx,
                  icon: Icons.inventory_2_outlined,
                  color: colors.accent,
                  title: 'Retiro Anticipado (Sin Ganancia)',
                  subtitle: 'Desplazamiento previo a faena o depósito. Registra KM y peajes sin comisión ni viático.',
                  onTap: () {
                    Navigator.pop(ctx);
                    context.push('/add-trip?tipo=retiro_anticipado');
                  },
                ),
                const SizedBox(height: 12),
                _buildMovementOptionTile(
                  ctx,
                  icon: Icons.build_circle_outlined,
                  color: colors.neutralBadge,
                  title: 'Traslado a Mantenimiento',
                  subtitle: 'Movimiento de camión a taller o revisión técnica. Sin ganancias (\$0).',
                  onTap: () {
                    Navigator.pop(ctx);
                    context.push('/add-trip?tipo=traslado_mantenimiento');
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildMovementOptionTile(
    BuildContext context, {
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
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
                  Text(title, style: TextStyle(color: colors.textPrimary, fontSize: 14, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 3),
                  Text(subtitle, style: TextStyle(color: colors.textSecondary, fontSize: 11.5)),
                ],
              ),
            ),
            Icon(Icons.arrow_forward_ios, color: colors.textMuted, size: 14),
          ],
        ),
      ),
    );
  }

  // ================= ALERTAS DE DOCUMENTACIÓN =================

  Widget _buildExpirationBanner(WidgetRef ref) {
    final colors = context.heirlogColors;
    final vehicleAsync = ref.watch(currentVehicleProvider);

    return vehicleAsync.when(
      data: (vehicle) {
        if (vehicle == null || !vehicle.hasExpiringDocs) return const SizedBox.shrink();

        final expiring = vehicle.getExpiringDocuments(7);
        final hasCritical = expiring.any((d) => d['esCritico'] as bool);
        final bannerColor = hasCritical ? colors.danger : colors.warning;

        return Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: hasCritical ? colors.dangerSoft : colors.warningSoft,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: bannerColor.withValues(alpha: 0.55), width: 1),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    hasCritical ? Icons.error_outline : Icons.warning_amber_rounded,
                    color: bannerColor,
                    size: 19,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'ALERTA DE DOCUMENTACIÓN',
                      style: TextStyle(
                        color: bannerColor,
                        fontWeight: FontWeight.bold,
                        fontSize: 12.5,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              ...expiring.map((doc) => Padding(
                    padding: const EdgeInsets.only(left: 29, bottom: 3),
                    child: Text(
                      '${doc['nombre']}: vence en ${doc['diasRestantes']} días (${DateFormat('dd/MM').format(doc['fecha'])})',
                      style: TextStyle(color: bannerColor, fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                  )),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 29),
                child: Text(
                  'Favor dar aviso manual a jefatura lo antes posible.',
                  style: TextStyle(color: colors.textSecondary, fontSize: 11, fontStyle: FontStyle.italic),
                ),
              ),
            ],
          ),
        );
      },
      loading: () => const SizedBox.shrink(),
      error: (_, _) => const SizedBox.shrink(),
    );
  }

  void _triggerAutoReport(
    WidgetRef ref,
    ShiftModel shift,
    VehicleModel vehicle,
    String docName,
    int days, {
    String? deterministicId,
  }) async {
    final user = ref.read(currentUserProfileProvider).value;
    if (user == null) return;

    final id = deterministicId ?? const Uuid().v4();
    final descripcion = 'SISTEMA: Alerta automática - El documento "$docName" ${days < 0 ? "ESTÁ VENCIDO" : (days == 0 ? "VENCE HOY" : "VENCE MAÑANA")}. '
                        'Favor gestionar renovación urgente.';

    final incidencia = IncidenciaModel(
      id: id,
      idEmpresa: shift.idEmpresa,
      idChofer: user.uid,
      choferNombre: user.nombre,
      vehicleId: vehicle.id,
      vehiclePatente: vehicle.patente,
      tipo: 'Documentos',
      descripcion: descripcion,
      fecha: DateTime.now(),
      estado: 'Pendiente',
    );

    await ref.read(tripRepositoryProvider).reportIncidencia(incidencia);
  }

  // ================= MANTENIMIENTO DIALOGS =================
  void _showVehicleMaintenanceDialog(BuildContext context, WidgetRef ref) async {
    final activeShift = ref.read(activeShiftProvider).value;
    if (activeShift == null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Inicia tu jornada laboral para consultar la salud y mantenciones de tu camión.'),
            backgroundColor: context.heirlogColors.accent,
          ),
        );
      }
      return;
    }

    final vehicles = ref.read(vehiclesProvider).value ??
        await ref.read(tripRepositoryProvider).watchVehicles().first;

    VehicleModel? vehicle;
    for (var v in vehicles) {
      if (v.patente == activeShift.patenteCamion) {
        vehicle = v;
        break;
      }
    }

    if (!context.mounted) return;

    if (vehicle == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se encontró información del camión')));
      return;
    }

    final nextService = vehicle.nextOilChangeKm ?? 0.0;
    final remaining = nextService - vehicle.currentOdometer;
    final v = vehicle;

    await showDialog(
      context: context,
      builder: (dialogCtx) {
        final colors = dialogCtx.heirlogColors;
        return AlertDialog(
          backgroundColor: colors.cardBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: colors.border),
          ),
          title: Text('Estado: ${v.patente}', style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildInfoRow(dialogCtx, 'Kilometraje Actual', '${NumberFormat('#,###').format(v.currentOdometer)} km'),
              _buildInfoRow(dialogCtx, 'Próximo Servicio', '${NumberFormat('#,###').format(nextService)} km'),
              Divider(color: colors.border, height: 22),
              _buildInfoRow(
                dialogCtx,
                'Mantenimiento',
                remaining > 0 ? '${NumberFormat('#,###').format(remaining)} km restantes' : 'VENCIDO',
                color: remaining > 500 ? colors.success : colors.danger,
              ),
              Divider(color: colors.border, height: 22),
              _buildDateRow(dialogCtx, 'Revisión Técnica', v.rtExpirationDate),
              _buildDateRow(dialogCtx, 'SOAP', v.soapExpirationDate),
              _buildDateRow(dialogCtx, 'Permiso Circulación', v.permisoExpirationDate),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogCtx), child: const Text('Cerrar')),
          ],
        );
      },
    );
  }

  void _showReportIncidentDialog(BuildContext context, WidgetRef ref, ShiftModel shift) {
    final user = ref.read(currentUserProfileProvider).value;
    final descCtrl = TextEditingController();
    String? selectedType;
    final types = ['Mecánica', 'Neumáticos', 'Documentos', 'Otros'];

    showDialog(
      context: context,
      builder: (dialogCtx) {
        final colors = dialogCtx.heirlogColors;
        return StatefulBuilder(
          builder: (ctx, setDlgState) => AlertDialog(
            backgroundColor: colors.cardBg,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: colors.border),
            ),
            title: Text('Reportar Incidencia', style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold)),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    dropdownColor: colors.cardBg,
                    style: TextStyle(color: colors.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'Tipo de Problema',
                      filled: true,
                      fillColor: colors.inputFill,
                    ),
                    items: types.map((t) => DropdownMenuItem(value: t, child: Text(t))).toList(),
                    onChanged: (v) => setDlgState(() => selectedType = v),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: descCtrl,
                    maxLines: 3,
                    style: TextStyle(color: colors.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'Descripción breve',
                      filled: true,
                      fillColor: colors.inputFill,
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx),
                child: Text('Cancelar', style: TextStyle(color: colors.textSecondary)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.accent,
                  foregroundColor: colors.onAccent,
                ),
                onPressed: selectedType == null
                    ? null
                    : () async {
                        final vehicles = ref.read(vehiclesProvider).value ?? [];
                        final matchedVehicle = vehicles.where((v) => v.patente == shift.patenteCamion).firstOrNull;
                        final vehicleDocId = matchedVehicle?.id ?? '';

                        final incidencia = IncidenciaModel(
                          id: const Uuid().v4(),
                          idEmpresa: shift.idEmpresa,
                          vehicleId: vehicleDocId,
                          vehiclePatente: shift.patenteCamion,
                          idChofer: shift.idChofer,
                          choferNombre: user?.nombre ?? 'Conductor',
                          tipo: selectedType!,
                          descripcion: descCtrl.text,
                          fecha: DateTime.now(),
                        );
                        try {
                          await ref.read(tripRepositoryProvider).reportIncidencia(incidencia);
                          if (dialogCtx.mounted) {
                            Navigator.pop(dialogCtx);
                          }
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Reporte enviado correctamente')),
                            );
                          }
                        } catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Error al enviar: $e'), backgroundColor: colors.danger),
                            );
                          }
                        }
                      },
                child: const Text('Enviar Reporte'),
              ),
            ],
          ),
        );
      },
    ).whenComplete(descCtrl.dispose);
  }

  // ================= AUXILIARES =================
  Widget _buildInfoRow(BuildContext context, String label, String value, {Color? color}) {
    final colors = context.heirlogColors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(child: Text(label, style: TextStyle(color: colors.textSecondary, fontSize: 13))),
          const SizedBox(width: 8),
          Text(value, style: TextStyle(color: color ?? colors.textPrimary, fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  Widget _buildDateRow(BuildContext context, String label, DateTime? date) {
    final colors = context.heirlogColors;
    final isExpired = date != null && date.isBefore(DateTime.now());
    return _buildInfoRow(
      context,
      label,
      date != null ? DateFormat('dd/MM/yyyy').format(date) : 'No cargado',
      color: isExpired ? colors.danger : null,
    );
  }



  Widget _buildTripCard(BuildContext context, WidgetRef ref, TripModel trip, String defaultPlate) {
    final isEnRuta = trip.status == 'En Ruta';
    final targetPlate = (trip.vehicleId != null && trip.vehicleId!.trim().isNotEmpty)
        ? trip.vehicleId!
        : defaultPlate;

    if (isEnRuta) {
      // PRF-003: suscribir telemetría Wialon únicamente en viajes 'En Ruta' (jamás en tarjetas completadas)
      // Usamos singleVehicleGpsStatusProvider para diagnóstico explícito sin quedarse en "Sincronizando..."
      final gpsStatusAsync = ref.watch(singleVehicleGpsStatusProvider(targetPlate));
      ref.watch(silentNavigatorObserverProvider(targetPlate));
      return _buildActiveTripCard(context, ref, trip, targetPlate, gpsStatusAsync);
    } else {
      return _buildCompletedTripCard(context, ref, trip, targetPlate);
    }
  }

  /// Píldora diagnóstica en vivo de ModoGPS (evita congelamiento eterno en "Sincronizando...").
  Widget _buildModoGpsStatusPill(
    BuildContext context,
    AsyncValue<SingleVehicleGpsState> gpsStatusAsync,
  ) {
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
          final inGeofence = unit.currentGeofence != null && unit.currentGeofence!.trim().isNotEmpty;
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

  Widget _buildActiveTripCard(
    BuildContext context,
    WidgetRef ref,
    TripModel trip,
    String targetPlate,
    AsyncValue<SingleVehicleGpsState> gpsStatusAsync,
  ) {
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
                    child: _buildModoGpsStatusPill(context, gpsStatusAsync),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Alertas operativas críticas (confirmación de cambio / llegada geocerca / monitor ruta)
          if (trip.requiereConfirmacionCambio) _buildPendingChangeBanner(context, trip),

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
              final monitorState = ref.watch(routeMonitorStreamProvider(targetPlate)).value ?? RouteMonitorState();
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
                                  style: TextStyle(color: alertColor, fontWeight: FontWeight.bold, fontSize: 12),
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
                              style: TextStyle(color: colors.success, fontWeight: FontWeight.bold, fontSize: 11.5),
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
                          roleLabel: 'Faena / Carga',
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
                        color: currentMilestone.shouldHighlightFinish ? colors.success : colors.danger,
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
              onTap: () => _showExportContainerGuideDialog(context, ref, trip),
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
                backgroundColor: currentMilestone.shouldHighlightFinish
                    ? colors.success
                    : colors.accent,
                foregroundColor: currentMilestone.shouldHighlightFinish
                    ? Colors.white
                    : colors.onAccent,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                elevation: 0,
              ),
              onPressed: () async {
                final liveTrip = ref.read(activeTripProvider(trip.id)) ?? trip;
                if (liveTrip.requiereConfirmacionCambio) {
                  _showPendingChangeBlockedSnack(context, liveTrip);
                  return;
                }
                await _showEndTripDialog(context, ref, liveTrip, targetPlate);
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
                          _showPendingChangeBlockedSnack(context, trip);
                          return;
                        }
                        _showChangeHitoModal(context, ref, trip);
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
                            _showPendingChangeBlockedSnack(context, liveTrip);
                            return;
                          }
                          final targetMilestone = nextAction.targetMilestone;
                          if (targetMilestone == null) return;

                          final liveNeedsDocs = liveTrip.tipoOperacion == 'exportacion' &&
                              ((liveTrip.containerNumber ?? '').trim().isEmpty ||
                                  (liveTrip.guideNumber ?? '').trim().isEmpty);
                          if (targetMilestone == TripMilestone.enRutaDestino && liveNeedsDocs) {
                            await _showExportContainerGuideDialog(
                              context,
                              ref,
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
                                Icon(Icons.chevron_right_rounded, size: 15, color: colors.accentDeep),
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
                      _showPendingChangeBlockedSnack(context, trip);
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
                          initialStatusLabel: CabinMissionSegments.normalizeHitoLabel(trip.hitoActual),
                          onAdvanceMilestone: () async {
                            final liveTrip = ref.read(activeTripProvider(trip.id)) ?? trip;
                            final dynamicNext = _getNextHito(liveTrip.hitoActual);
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
                    onTap: () => _showExportContainerGuideDialog(context, ref, trip),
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
                  onTap: () => _showMoreTripActionsSheet(context, ref, trip, targetPlate),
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

  Future<void> _showMoreTripActionsSheet(
    BuildContext context,
    WidgetRef ref,
    TripModel trip,
    String targetPlate,
  ) async {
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
                _buildMovementOptionTile(
                  ctx,
                  icon: Icons.toll_rounded,
                  color: colors.accentDeep,
                  title: 'Registrar Peaje',
                  subtitle: 'Asocia el comprobante de peaje a este viaje.',
                  onTap: () {
                    Navigator.pop(ctx);
                    _openExpenseGuarded(context, ref, 'Peaje');
                  },
                ),
                const SizedBox(height: 8),
                _buildMovementOptionTile(
                  ctx,
                  icon: Icons.local_gas_station_rounded,
                  color: colors.info,
                  title: 'Registrar Combustible',
                  subtitle: 'Carga de litros, odómetro y factura de estación.',
                  onTap: () {
                    Navigator.pop(ctx);
                    _openExpenseGuarded(context, ref, 'Combustible');
                  },
                ),
                const SizedBox(height: 8),
                _buildMovementOptionTile(
                  ctx,
                  icon: Icons.receipt_long_rounded,
                  color: colors.success,
                  title: 'Otros Gastos Operativos',
                  subtitle: 'Estacionamiento, vulcanización, romana u otros.',
                  onTap: () {
                    Navigator.pop(ctx);
                    _openExpenseGuarded(context, ref, 'Otros');
                  },
                ),
                const SizedBox(height: 8),
                _buildMovementOptionTile(
                  ctx,
                  icon: Icons.satellite_alt_rounded,
                  color: colors.manualBadge,
                  title: 'Comparativa ModoGPS del Tramo',
                  subtitle: 'Revisa kilómetros GPS, velocidades y geocercas detectadas.',
                  onTap: () {
                    Navigator.pop(ctx);
                    _showTripGpsComparisonDialog(context, ref, trip, targetPlate);
                  },
                ),
                const SizedBox(height: 8),
                _buildMovementOptionTile(
                  ctx,
                  icon: Icons.alt_route_rounded,
                  color: colors.neutralBadge,
                  title: 'Hitos y Paradas Intermedias',
                  subtitle: 'Cambiar etapa manual o agregar una parada imprevista.',
                  onTap: () {
                    Navigator.pop(ctx);
                    if (trip.requiereConfirmacionCambio) {
                      _showPendingChangeBlockedSnack(context, trip);
                      return;
                    }
                    _showChangeHitoModal(context, ref, trip);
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
                      if (trip.requiereConfirmacionCambio) {
                        _showPendingChangeBlockedSnack(context, trip);
                        return;
                      }
                      _showEndTripDialog(context, ref, trip, targetPlate);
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

  Widget _buildCompletedTripCard(BuildContext context, WidgetRef ref, TripModel trip, String targetPlate) {
    final colors = context.heirlogColors;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: colors.surfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 4,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                trip.isRetiroAnticipado
                    ? 'RETIRO ANTICIPADO'
                    : (trip.isMantenimiento ? 'MANTENIMIENTO' : 'VIAJE COMPLETADO'),
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: trip.isRetiroAnticipado
                      ? colors.accentDeep
                      : (trip.isMantenimiento ? colors.neutralBadge : colors.textSecondary),
                  fontSize: 11.5,
                  letterSpacing: 0.4,
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!trip.isOperativo)
                    Container(
                      margin: const EdgeInsets.only(right: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: colors.neutralBadgeSoft,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        'SIN GANANCIA',
                        style: TextStyle(
                          color: colors.neutralBadge,
                          fontSize: 9,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                    decoration: BoxDecoration(
                      color: colors.successSoft,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: colors.success.withValues(alpha: 0.35), width: 0.8),
                    ),
                    child: Text(
                      trip.status,
                      style: TextStyle(color: colors.success, fontSize: 10.5, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ],
          ),
          Divider(height: 16, color: colors.border),
          _buildRouteRow(context, Icons.my_location, 'Origen', trip.origin),
          const SizedBox(height: 6),
          _buildRouteRow(context, Icons.location_on, 'Destino', trip.puntoDescarga ?? trip.destination),
          const SizedBox(height: 9),
          Row(
            children: [
              Icon(Icons.inventory_2_outlined, size: 14, color: colors.textMuted),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  trip.containerNumber != null && trip.containerNumber!.isNotEmpty
                      ? trip.containerNumber!
                      : (trip.guideNumber != null && trip.guideNumber!.isNotEmpty
                          ? 'Guía: ${trip.guideNumber}'
                          : 'Carga Suelta'),
                  style: TextStyle(color: colors.textSecondary, fontSize: 12),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (trip.totalKm != null) ...[
                Icon(Icons.route_rounded, size: 14, color: colors.accentDeep),
                const SizedBox(width: 4),
                Text(
                  '${trip.totalKm!.toStringAsFixed(1)} KM',
                  style: TextStyle(
                    color: colors.accentDeep,
                    fontWeight: FontWeight.w700,
                    fontSize: 12.5,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ],
          ),
          if (!trip.isBloqueadoPorLiquidacion &&
              trip.status != 'Cancelado' &&
              trip.status != 'Pendiente_Aprobacion') ...[
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: colors.textSecondary,
                  side: BorderSide(color: colors.borderStrong),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                ),
                onPressed: () => _showEditTripDriverDialog(context, ref, trip),
                icon: const Icon(Icons.edit_outlined, size: 15),
                label: const Text('EDITAR KM / GUÍA', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
              ),
            ),
          ] else ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(Icons.lock_outline, size: 13, color: colors.warning),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Edición KM/Guía bloqueada (${trip.status})',
                    style: TextStyle(color: colors.warning, fontSize: 11, fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  String _getNextHito(String? current) {
    final currentMilestone = TripMilestone.fromRaw(current);
    return (currentMilestone.next ?? currentMilestone).persistedValue;
  }

  Future<void> _showChangeHitoModal(BuildContext context, WidgetRef ref, TripModel trip) async {
    final currentMilestone = TripMilestone.fromRaw(trip.hitoActual);
    final macroHitos = [
      {
        'milestone': TripMilestone.enRutaOrigen,
        'nombre': TripMilestone.enRutaOrigen.persistedValue,
        'icon': Icons.directions_bus_outlined,
        'desc': 'Traslado inicial hacia punto de retiro o faena',
      },
      {
        'milestone': TripMilestone.enFaenaCarga,
        'nombre': TripMilestone.enFaenaCarga.persistedValue,
        'icon': Icons.storefront_outlined,
        'desc': 'En cliente o terminal cargando o realizando faena',
      },
      {
        'milestone': TripMilestone.enRutaDestino,
        'nombre': TripMilestone.enRutaDestino.persistedValue,
        'icon': Icons.route_outlined,
        'desc': 'Viaje por carretera con carga hacia destino final',
      },
      {
        'milestone': TripMilestone.enDestinoDescarga,
        'nombre': TripMilestone.enDestinoDescarga.persistedValue,
        'icon': Icons.done_all_rounded,
        'desc': 'En planta de descarga o entrega de contenedor',
      },
      {
        'milestone': TripMilestone.retornoBase,
        'nombre': TripMilestone.retornoBase.persistedValue,
        'icon': Icons.home_rounded,
        'desc': 'Regreso a base o cierre del ciclo de viaje',
      },
    ];

    final hitosDetallados = [
      {'milestone': TripMilestone.asignado, 'nombre': 'En Base (Preparación)', 'icon': Icons.home_work_outlined},
      {'milestone': TripMilestone.enFaenaCarga, 'nombre': 'En Antepuerto (Espera / Stacking)', 'icon': Icons.hourglass_top_rounded},
      {'milestone': TripMilestone.enFaenaCarga, 'nombre': 'En Puerto / Depósito (Retiro de Vacío)', 'icon': Icons.archive_outlined},
      {'milestone': TripMilestone.enFaenaCarga, 'nombre': 'En Cliente 2 (Consolidación / Punto Adicional)', 'icon': Icons.add_business_outlined},
      {'milestone': TripMilestone.enDestinoDescarga, 'nombre': 'En Puerto / Depósito (Entrega de Contenedor)', 'icon': Icons.unarchive_outlined},
      {'milestone': TripMilestone.retornoBase, 'nombre': 'Retorno a Base / Cierre de Ciclo', 'icon': Icons.home_rounded},
    ];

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
              16,
              12,
              16,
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
                    decoration: BoxDecoration(color: colors.borderStrong, borderRadius: BorderRadius.circular(2)),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Hito Operativo de Ruta',
                  style: TextStyle(color: colors.textPrimary, fontSize: 16, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  decoration: BoxDecoration(
                    color: colors.infoSoft,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: colors.info.withValues(alpha: 0.35)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline, size: 14, color: colors.info),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'ModoGPS detecta paradas y geocercas satelitalmente sin necesidad de ingreso manual.',
                          style: TextStyle(color: colors.info, fontSize: 10.5),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'ETAPAS PRINCIPALES (RECOMENDADO):',
                  style: TextStyle(color: colors.textMuted, fontSize: 10.5, fontWeight: FontWeight.bold, letterSpacing: 0.5),
                ),
                const SizedBox(height: 6),
                ...macroHitos.map((item) {
                  final milestone = item['milestone'] as TripMilestone;
                  final isSelected = currentMilestone == milestone;
                  return ListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    leading: Icon(item['icon'] as IconData, color: isSelected ? colors.success : colors.textSecondary),
                    title: Text(
                      item['nombre'] as String,
                      style: TextStyle(
                        color: isSelected ? colors.success : colors.textPrimary,
                        fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                    subtitle: Text(
                      item['desc'] as String,
                      style: TextStyle(color: colors.textMuted, fontSize: 10.5),
                    ),
                    trailing: isSelected ? Icon(Icons.check_circle, color: colors.success, size: 18) : null,
                    onTap: () async {
                      Navigator.pop(ctx);
                      try {
                        final repo = ref.read(tripRepositoryProvider);
                        await repo.registrarHito(trip.id, milestone.persistedValue);
                        if (context.mounted && repo.lastWriteWasQueuedOffline) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                TripRepository.offlineSavedNotice,
                                style: TextStyle(color: colors.onAccent, fontWeight: FontWeight.bold),
                              ),
                              backgroundColor: colors.accent,
                            ),
                          );
                        }
                      } catch (_) {}
                    },
                  );
                }),
                Divider(color: colors.border, height: 20),
                Text(
                  'HITOS ESPECÍFICOS DE PUERTO / FAENA:',
                  style: TextStyle(color: colors.textMuted, fontSize: 10, fontWeight: FontWeight.bold, letterSpacing: 0.5),
                ),
                const SizedBox(height: 4),
                ...hitosDetallados.map((item) {
                  final milestone = item['milestone'] as TripMilestone;
                  final isSelected = currentMilestone == milestone;
                  return ListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    leading: Icon(item['icon'] as IconData, size: 18, color: isSelected ? colors.accentDeep : colors.textSecondary),
                    title: Text(
                      item['nombre'] as String,
                      style: TextStyle(color: isSelected ? colors.accentDeep : colors.textPrimary, fontSize: 12),
                    ),
                    trailing: isSelected ? Icon(Icons.check_circle, color: colors.accentDeep, size: 16) : null,
                    onTap: () async {
                      Navigator.pop(ctx);
                      try {
                        final repo = ref.read(tripRepositoryProvider);
                        await repo.registrarHito(trip.id, milestone.persistedValue);
                        if (context.mounted && repo.lastWriteWasQueuedOffline) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                TripRepository.offlineSavedNotice,
                                style: TextStyle(color: colors.onAccent, fontWeight: FontWeight.bold),
                              ),
                              backgroundColor: colors.accent,
                            ),
                          );
                        }
                      } catch (_) {}
                    },
                  );
                }),
                Divider(color: colors.border, height: 22),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colors.surfaceElevated,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: colors.info.withValues(alpha: 0.35)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.alt_route, size: 16, color: colors.info),
                          const SizedBox(width: 8),
                          Text(
                            'Gestión de Ruta en Curso',
                            style: TextStyle(color: colors.textPrimary, fontSize: 13, fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '¿Hubo un cambio de planes o desvío imprevisto? Puedes agregar una parada intermedia y la misión satelital se reestructurará en tiempo real.',
                        style: TextStyle(color: colors.textSecondary, fontSize: 11),
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: colors.info,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                          icon: const Icon(Icons.add_location_alt_outlined, size: 16),
                          label: const Text('AGREGAR PARADA INTERMEDIA', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                          onPressed: () {
                            Navigator.pop(ctx);
                            _showAddIntermediateStopDialog(context, ref, trip);
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _showAddIntermediateStopDialog(
    BuildContext context,
    WidgetRef ref,
    TripModel trip,
  ) async {
    final stopCtrl = TextEditingController();
    try {
      await showDialog(
        context: context,
        builder: (ctx) {
          bool isSaving = false;
          return StatefulBuilder(
            builder: (dialogCtx, setDialogState) {
              final colors = dialogCtx.heirlogColors;
              return AlertDialog(
                backgroundColor: colors.cardBg,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(color: colors.border),
                ),
                title: Row(
                  children: [
                    Icon(Icons.alt_route, color: colors.info),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Agregar Parada Intermedia',
                        style: TextStyle(color: colors.textPrimary, fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
                content: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Ingresa el punto o faena que visitarás antes de llegar al destino final. La misión satelital actualizará los tramos.',
                        style: TextStyle(color: colors.textSecondary, fontSize: 12),
                      ),
                      const SizedBox(height: 14),
                      Autocomplete<String>(
                        initialValue: stopCtrl.value,
                        optionsBuilder: (TextEditingValue textValue) {
                          final query = textValue.text.trim();
                          if (query.isEmpty) return const [];
                          return ref.read(fuzzySearchProvider).search(query);
                        },
                        onSelected: (String selection) {
                          stopCtrl.text = selection;
                        },
                        fieldViewBuilder: (fCtx, innerCtrl, focusNode, onEditingComplete) {
                          if (innerCtrl.text != stopCtrl.text && !focusNode.hasFocus) {
                            innerCtrl.value = stopCtrl.value;
                          }
                          return TextField(
                            controller: innerCtrl,
                            focusNode: focusNode,
                            textCapitalization: TextCapitalization.characters,
                            style: TextStyle(color: colors.textPrimary),
                            onChanged: (val) {
                              if (stopCtrl.text != val) {
                                stopCtrl.value = innerCtrl.value;
                              }
                            },
                            decoration: InputDecoration(
                              labelText: 'Punto / Planta / Romana',
                              hintText: 'Ej: FORSAC, ORIZON, BASE...',
                              filled: true,
                              fillColor: colors.inputFill,
                              prefixIcon: Icon(Icons.add_location, color: colors.info),
                            ),
                          );
                        },
                      ),
                      if (trip.paradasIntermedias != null && trip.paradasIntermedias!.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text(
                          'Paradas actuales ya registradas:',
                          style: TextStyle(color: colors.textMuted, fontSize: 10.5, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 4),
                        ...trip.paradasIntermedias!.map(
                          (p) => Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2.0),
                            child: Row(
                              children: [
                                Icon(Icons.check, size: 12, color: colors.success),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Text(p, style: TextStyle(color: colors.textSecondary, fontSize: 11.5)),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: isSaving ? null : () => Navigator.pop(dialogCtx),
                    child: Text('CANCELAR', style: TextStyle(color: colors.textSecondary)),
                  ),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: colors.info,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    onPressed: isSaving
                        ? null
                        : () async {
                            final stopText = stopCtrl.text.trim();
                            if (stopText.isEmpty) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: const Text('Por favor escribe o selecciona un punto'),
                                  backgroundColor: colors.warning,
                                ),
                              );
                              return;
                            }

                            setDialogState(() => isSaving = true);
                            try {
                              await ref.read(tripRepositoryProvider).addIntermediateStopToActiveTrip(
                                    tripId: trip.id,
                                    stopName: stopText,
                                    currentTrip: trip,
                                  );
                              if (dialogCtx.mounted) Navigator.pop(dialogCtx);
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('✓ Parada agregada: $stopText. Misión satelital reestructurada.'),
                                    backgroundColor: colors.success,
                                  ),
                                );
                              }
                            } catch (e) {
                              if (dialogCtx.mounted) setDialogState(() => isSaving = false);
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('Error: $e'), backgroundColor: colors.danger),
                                );
                              }
                            }
                          },
                    child: isSaving
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : const Text('AGREGAR Y REESTRUCTURAR', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11)),
                  ),
                ],
              );
            },
          );
        },
      );
    } finally {
      stopCtrl.dispose();
    }
  }

  Future<void> _showTripGpsComparisonDialog(
    BuildContext context,
    WidgetRef ref,
    TripModel trip,
    String plate,
  ) async {
    final modoGps = ref.read(modoGpsServiceProvider);
    final profileEmpresa = ref.read(currentUserProfileProvider).value?.idEmpresa ?? '';
    final effectiveEmpresa = trip.idEmpresa.trim().isNotEmpty ? trip.idEmpresa : profileEmpresa;
    final startTime = trip.startDate;
    final endTime = trip.endDate ?? DateTime.now();
    final timeFmt = DateFormat('HH:mm');

    await showDialog(
      context: context,
      builder: (ctx) {
        final colors = ctx.heirlogColors;
        return AlertDialog(
          backgroundColor: colors.cardBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: colors.border),
          ),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: colors.infoSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.satellite_alt, color: colors.info, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Comparativa GPS de Tramo',
                      style: TextStyle(color: colors.textPrimary, fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    Text(
                      'Cruce exacto fecha y hora con ModoGPS',
                      style: TextStyle(color: colors.textSecondary, fontSize: 11),
                    ),
                  ],
                ),
              ),
            ],
          ),
          content: FutureBuilder<GpsHistoricalTrip?>(
            future: modoGps.fetchTripInterval(
              plate: plate,
              startTime: startTime,
              endTime: endTime,
              idEmpresa: effectiveEmpresa.isNotEmpty ? effectiveEmpresa : null,
            ),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return SizedBox(
                  height: 170,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(color: colors.info),
                        const SizedBox(height: 16),
                        Text(
                          'Consultando recorrido exacto en ModoGPS...',
                          style: TextStyle(color: colors.textSecondary, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                );
              }

              if (snapshot.hasError || !snapshot.hasData || snapshot.data == null) {
                return SizedBox(
                  height: 140,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.info_outline, color: colors.warning, size: 36),
                        const SizedBox(height: 10),
                        Text(
                          'No se encontraron puntos GPS para este rango horario (${timeFmt.format(startTime)} - ${timeFmt.format(endTime)}).',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: colors.textSecondary, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                );
              }

              final hTrip = snapshot.data!;

              return SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(11),
                      decoration: BoxDecoration(
                        color: colors.surfaceElevated,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: colors.border),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.access_time, size: 16, color: colors.info),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '${timeFmt.format(startTime)} → ${timeFmt.format(endTime)}',
                              style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold, fontSize: 12.5),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text('Placa: ${hTrip.plate}', style: TextStyle(color: colors.textSecondary, fontSize: 11.5)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: _buildMetricTile(
                            ctx,
                            'KM GPS',
                            '${hTrip.totalDistanceKm.toStringAsFixed(1)} KM',
                            Icons.straighten,
                            colors.success,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _buildMetricTile(
                            ctx,
                            'KM Registrados',
                            trip.totalKm != null ? '${trip.totalKm!.toStringAsFixed(1)} KM' : 'Sin reg.',
                            Icons.route,
                            colors.manualBadge,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: _buildMetricTile(
                            ctx,
                            'Vel. Promedio',
                            '${hTrip.avgSpeed.toStringAsFixed(0)} km/h',
                            Icons.speed,
                            colors.info,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _buildMetricTile(
                            ctx,
                            'Vel. Máxima',
                            '${hTrip.maxSpeed.toStringAsFixed(0)} km/h',
                            Icons.trending_up,
                            colors.warning,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Hitos y Geocercas Detectadas:',
                      style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                    const SizedBox(height: 8),
                    if (hTrip.stays.isEmpty)
                      Text(
                        'No se registraron paradas dentro de geocercas en este intervalo.',
                        style: TextStyle(color: colors.textMuted, fontSize: 11),
                      )
                    else
                      ...hTrip.stays.map((stay) => Padding(
                            padding: const EdgeInsets.only(bottom: 6.0),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                              decoration: BoxDecoration(
                                color: colors.surfaceElevated,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: colors.border),
                              ),
                              child: Row(
                                children: [
                                  Icon(Icons.location_on, size: 14, color: colors.success),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      stay.geofenceName,
                                      style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold, fontSize: 12),
                                    ),
                                  ),
                                  Text(
                                    '${timeFmt.format(stay.entryTime)} - ${timeFmt.format(stay.exitTime)} (${stay.durationMinutes}m)',
                                    style: TextStyle(color: colors.textSecondary, fontSize: 11),
                                  ),
                                ],
                              ),
                            ),
                          )),
                  ],
                ),
              );
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text('Cerrar', style: TextStyle(color: colors.textSecondary)),
            ),
          ],
        );
      },
    );
  }

  Widget _buildMetricTile(BuildContext context, String label, String value, IconData icon, Color color) {
    final colors = context.heirlogColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: TextStyle(color: colors.textSecondary, fontSize: 10), overflow: TextOverflow.ellipsis),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(value, style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 12)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showEndTripDialog(BuildContext context, WidgetRef ref, TripModel trip, String targetPlate) async {
    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => EndTripDialog(trip: trip, targetPlate: targetPlate),
    );
  }

  Future<void> _showEditTripDriverDialog(BuildContext context, WidgetRef ref, TripModel trip) async {
    final guideCtrl = TextEditingController(text: trip.guideNumber ?? '');
    final kmCtrl = TextEditingController(
      text: (trip.totalKm != null && trip.totalKm! > 0) ? trip.totalKm!.toStringAsFixed(1) : '',
    );
    final formKey = GlobalKey<FormState>();

    try {
      await showDialog(
        context: context,
        builder: (ctx) {
          final colors = ctx.heirlogColors;
          return AlertDialog(
            backgroundColor: colors.cardBg,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: colors.border),
            ),
            title: Text(
              'Editar Kilometraje / Guía',
              style: TextStyle(fontWeight: FontWeight.bold, color: colors.textPrimary),
            ),
            content: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${trip.origin} → ${trip.destination}', style: TextStyle(color: colors.textSecondary, fontSize: 13)),
                    if (trip.origenRegistro == 'web_despacho') ...[
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: colors.accentSoft,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: colors.accent.withValues(alpha: 0.4)),
                        ),
                        child: Text(
                          'Servicio gestionado por Despacho Central: ruta, cliente y tarifa están bloqueados en cabina.',
                          style: TextStyle(color: colors.accentDeep, fontSize: 11.5),
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: guideCtrl,
                      keyboardType: TextInputType.text,
                      style: TextStyle(color: colors.textPrimary),
                      decoration: InputDecoration(
                        labelText: 'Nº Guía de Despacho',
                        filled: true,
                        fillColor: colors.inputFill,
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: kmCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      style: TextStyle(color: colors.textPrimary),
                      decoration: InputDecoration(
                        labelText: 'Kilómetros aprox. recorridos',
                        suffixText: 'KM',
                        filled: true,
                        fillColor: colors.inputFill,
                      ),
                      validator: (val) {
                        if (val == null || val.trim().isEmpty) {
                          return 'Ingresa los kilómetros aproximados';
                        }
                        final parsed = double.tryParse(val.replaceAll(',', '.').trim());
                        if (parsed == null || parsed < 0) {
                          return 'Ingresa un valor numérico válido';
                        }
                        return null;
                      },
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text('Cancelar', style: TextStyle(color: colors.textSecondary)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.accent,
                  foregroundColor: colors.onAccent,
                ),
                onPressed: () async {
                  if (!formKey.currentState!.validate()) return;

                  final parsedKm = double.tryParse(kmCtrl.text.replaceAll(',', '.').trim()) ?? 0.0;

                  try {
                    await ref.read(tripRepositoryProvider).updateTripDetails(
                      trip.id,
                      guideNumber: guideCtrl.text.trim(),
                      totalKm: parsedKm,
                    );
                  } catch (e) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('No se pudo actualizar: $e'), backgroundColor: colors.danger),
                      );
                    }
                    return;
                  }

                  if (ctx.mounted) Navigator.pop(ctx);

                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('✓ Kilometraje actualizado a ${parsedKm.toStringAsFixed(1)} KM'),
                        backgroundColor: colors.success,
                      ),
                    );
                  }
                },
                child: const Text('GUARDAR', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          );
        },
      );
    } finally {
      guideCtrl.dispose();
      kmCtrl.dispose();
    }
  }

  Future<void> _showExportContainerGuideDialog(
    BuildContext context,
    WidgetRef ref,
    TripModel trip, {
    Future<void> Function()? onSavedContinue,
  }) async {
    final containerCtrl = TextEditingController(text: trip.containerNumber ?? '');
    final guideCtrl = TextEditingController(text: trip.guideNumber ?? '');
    final formKey = GlobalKey<FormState>();
    final isExport = trip.tipoOperacion == 'exportacion';

    try {
      await showDialog(
        context: context,
        builder: (ctx) {
          final colors = ctx.heirlogColors;
          bool saving = false;
          return StatefulBuilder(
            builder: (dlgCtx, setDlgState) => AlertDialog(
              backgroundColor: colors.cardBg,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: colors.border),
              ),
              title: Row(
                children: [
                  Icon(Icons.inventory_2_outlined, color: colors.accentDeep),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      isExport ? 'Contenedor y Guía (Exportación)' : 'Contenedor y Guía',
                      style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold, fontSize: 15.5),
                    ),
                  ),
                ],
              ),
              content: Form(
                key: formKey,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (onSavedContinue != null) ...[
                        Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(9),
                          decoration: BoxDecoration(
                            color: colors.accentSoft,
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(color: colors.accent.withValues(alpha: 0.45)),
                          ),
                          child: Text(
                            'Completa ambos datos para registrar tu salida de faena hacia destino.',
                            style: TextStyle(color: colors.accentDeep, fontSize: 11.5, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                      TextFormField(
                        controller: containerCtrl,
                        textCapitalization: TextCapitalization.characters,
                        style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.w600),
                        decoration: InputDecoration(
                          labelText: isExport ? 'N° Contenedor (ISO 6346) *' : 'N° Contenedor (ISO 6346)',
                          hintText: 'Ej: MSKU8492014',
                          filled: true,
                          fillColor: colors.inputFill,
                        ),
                        validator: (val) {
                          final trimmed = (val ?? '').trim();
                          if (isExport) {
                            return SmartUnitSelectorLogic.validateExportContainer(trimmed);
                          }
                          if (trimmed.isEmpty) return null;
                          return SmartUnitSelectorLogic.validateExportContainer(trimmed);
                        },
                      ),
                      const SizedBox(height: 14),
                      TextFormField(
                        controller: guideCtrl,
                        keyboardType: TextInputType.text,
                        style: TextStyle(color: colors.textPrimary),
                        decoration: InputDecoration(
                          labelText: isExport ? 'N° Guía de Despacho *' : 'N° Guía de Despacho',
                          hintText: 'Ej: 145890',
                          filled: true,
                          fillColor: colors.inputFill,
                        ),
                        validator: (val) {
                          if (isExport && (val == null || val.trim().isEmpty)) {
                            return 'Ingresa el N° de Guía';
                          }
                          return null;
                        },
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: saving ? null : () => Navigator.pop(dlgCtx),
                  child: Text('Cancelar', style: TextStyle(color: colors.textSecondary)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: colors.accent,
                    foregroundColor: colors.onAccent,
                  ),
                  onPressed: saving
                      ? null
                      : () async {
                          if (!formKey.currentState!.validate()) return;
                          setDlgState(() => saving = true);
                          try {
                            final rawContainer = containerCtrl.text.trim();
                            final formatted = rawContainer.isNotEmpty
                                ? ContainerValidator.format(rawContainer)
                                : '';
                            await ref.read(tripRepositoryProvider).actualizarContenedorYGuiaExportacion(
                              tripId: trip.id,
                              containerNumber: formatted,
                              guideNumber: guideCtrl.text.trim(),
                            );
                            if (dlgCtx.mounted) Navigator.pop(dlgCtx);
                            if (onSavedContinue != null) {
                              await onSavedContinue();
                            } else if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    formatted.isNotEmpty
                                        ? '✓ Contenedor $formatted y guía guardados'
                                        : '✓ Guía guardada correctamente',
                                  ),
                                  backgroundColor: colors.success,
                                ),
                              );
                            }
                          } catch (e) {
                            if (dlgCtx.mounted) setDlgState(() => saving = false);
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Error al guardar: $e'), backgroundColor: colors.danger),
                              );
                            }
                          }
                        },
                  child: saving
                      ? SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2, color: colors.onAccent),
                        )
                      : Text(
                          onSavedContinue != null ? 'GUARDAR Y AVANZAR' : 'GUARDAR',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                ),
              ],
            ),
          );
        },
      );
    } finally {
      containerCtrl.dispose();
      guideCtrl.dispose();
    }
  }

  void _openExpenseGuarded(BuildContext context, WidgetRef ref, String type) {
    final activeShift = ref.read(activeShiftProvider).value;
    if (activeShift == null) {
      showDialog(
        context: context,
        builder: (ctx) {
          final colors = ctx.heirlogColors;
          return AlertDialog(
            backgroundColor: colors.cardBg,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: colors.border),
            ),
            title: Row(
              children: [
                Icon(Icons.lock_clock_outlined, color: colors.accentDeep),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Jornada cerrada',
                    style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                ),
              ],
            ),
            content: Text(
              'Jornada cerrada: debes iniciar tu jornada laboral antes de registrar combustible, peajes o gastos operativos (incluso si vas a cargar petróleo).',
              style: TextStyle(color: colors.textSecondary, fontSize: 13.5, height: 1.4),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text('Cancelar', style: TextStyle(color: colors.textSecondary)),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.accent,
                  foregroundColor: colors.onAccent,
                ),
                onPressed: () {
                  Navigator.pop(ctx);
                  _showSmartStartShiftSheet(context, ref);
                },
                icon: const Icon(Icons.play_arrow_rounded, size: 18),
                label: const Text('Iniciar Jornada', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          );
        },
      );
      return;
    }
    context.push('/add-expense?type=$type');
  }

  Future<void> _showSmartStartShiftSheet(
    BuildContext context,
    WidgetRef ref, {
    TripModel? tripToActivate,
  }) async {
    final user = ref.read(currentUserProfileProvider).value;
    if (user == null || user.idEmpresa.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('No se pudo cargar tu perfil de empresa.'),
          backgroundColor: context.heirlogColors.danger,
        ),
      );
      return;
    }

    final repo = ref.read(tripRepositoryProvider);
    List<VehicleModel> vehicles = ref.read(vehiclesProvider).value ?? const <VehicleModel>[];
    if (vehicles.isEmpty) {
      try {
        vehicles = await repo.watchVehicles().first.timeout(const Duration(seconds: 4));
      } catch (_) {}
    }
    Map<String, String> occupied = const {};
    try {
      occupied = await repo
          .getOccupiedTractorPlates(excludeDriverId: user.uid)
          .timeout(const Duration(seconds: 4), onTimeout: () => const <String, String>{});
    } catch (_) {}

    // Regla estricta B05B: JAMÁS auto-seleccionar un camión por defecto; la selección del tracto es 100% manual.
    VehicleModel? selectedTractor;
    VehicleModel? selectedTrailer;

    if (!context.mounted) return;
    final odoCtrl = TextEditingController();
    final formKey = GlobalKey<FormState>();
    bool saving = false;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: context.heirlogColors.cardBg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final colors = ctx.heirlogColors;
          return ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.88,
            ),
            child: Form(
              key: formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Encabezado compacto fijo
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Center(
                          child: Container(
                            width: 42,
                            height: 4,
                            decoration: BoxDecoration(
                              color: colors.borderStrong,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          'Iniciar Jornada Laboral',
                          style: TextStyle(color: colors.textPrimary, fontSize: 18, fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'Confirma el tractocamión real asignado hoy y tu odómetro inicial.',
                          style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
                        ),
                        if (tripToActivate != null) ...[
                          const SizedBox(height: 10),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: colors.accentSoft,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: colors.accent.withValues(alpha: 0.45)),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'SERVICIO A ACTIVAR · ${_formatTipoOperacionLabel(tripToActivate.tipoOperacion).toUpperCase()}',
                                  style: TextStyle(
                                    color: colors.accentDeep,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.5,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  tripToActivate.displayRoute3Steps,
                                  style: TextStyle(
                                    color: colors.textPrimary,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                if ((tripToActivate.vehicleId ?? '').trim().isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(
                                      'Unidad sugerida por despacho: ${tripToActivate.vehicleId!.trim().toUpperCase()}'
                                      '${(tripToActivate.patenteRemolque ?? '').trim().isNotEmpty ? ' · Rampla ${tripToActivate.patenteRemolque!.trim().toUpperCase()}' : ''}',
                                      style: TextStyle(color: colors.textSecondary, fontSize: 11),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  // Contenido desplazable
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SmartUnitSelector(
                            vehicles: vehicles,
                            habitualPlate: tripToActivate?.vehicleId ?? user.patenteAsignada,
                            occupiedPlatesByDriver: occupied,
                            currentDriverUid: user.uid,
                            selectedTractorPlate: selectedTractor?.patente,
                            selectedTrailerPlate: selectedTrailer?.patente,
                            onChanged: (tractor, trailer) {
                              setModalState(() {
                                selectedTractor = tractor;
                                selectedTrailer = trailer;
                                if (tractor != null && tractor.currentOdometer > 0) {
                                  odoCtrl.text = tractor.currentOdometer.round().toString();
                                }
                              });
                            },
                          ),
                          const SizedBox(height: 14),
                          TextFormField(
                            controller: odoCtrl,
                            keyboardType: TextInputType.number,
                            style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.w600),
                            decoration: InputDecoration(
                              labelText: 'Odómetro Inicial (KM)',
                              filled: true,
                              fillColor: colors.inputFill,
                            ),
                            validator: (val) {
                              final parsed = int.tryParse((val ?? '').replaceAll(RegExp(r'[^0-9]'), ''));
                              if (parsed == null || parsed < 0) {
                                return 'Ingresa el odómetro inicial';
                              }
                              return null;
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                  // Pie fijo con SafeArea y padding inferior dinámico (teclado + barra Android)
                  SafeArea(
                    top: false,
                    child: Container(
                      padding: EdgeInsets.fromLTRB(
                        20,
                        12,
                        20,
                        MediaQuery.viewInsetsOf(ctx).bottom + MediaQuery.viewPaddingOf(ctx).bottom + 16,
                      ),
                      decoration: BoxDecoration(
                        color: colors.cardBg,
                        border: Border(
                          top: BorderSide(color: colors.border),
                        ),
                      ),
                      child: SizedBox(
                        width: double.infinity,
                        height: 52,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: colors.accent,
                            foregroundColor: colors.onAccent,
                            disabledBackgroundColor: colors.surfaceElevated,
                            disabledForegroundColor: colors.textMuted,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                            elevation: 0,
                          ),
                          onPressed: saving || selectedTractor == null
                              ? null
                              : () async {
                                  if (!formKey.currentState!.validate()) return;
                                  setModalState(() => saving = true);
                                  try {
                                    final odo = int.tryParse(odoCtrl.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
                                    final shift = ShiftModel(
                                      id: 'JOR-${DateTime.now().millisecondsSinceEpoch}',
                                      idEmpresa: user.idEmpresa,
                                      idChofer: user.uid,
                                      patenteCamion: selectedTractor!.patente,
                                      startTime: DateTime.now(),
                                      startOdometer: odo,
                                      status: 'Activa',
                                    );
                                    if (tripToActivate != null) {
                                      // B08A Paso 3: transacción atómica única (crea jornada + activa viaje Programado)
                                      await repo.iniciarViajeProgramado(
                                        tripId: tripToActivate.id,
                                        idJornada: shift.id,
                                        vehicleId: selectedTractor!.patente,
                                        patenteRemolque: selectedTrailer?.patente ?? tripToActivate.patenteRemolque,
                                        shiftToCreate: shift,
                                        driverName: user.nombre,
                                        trailerPlate: selectedTrailer?.patente,
                                      );
                                    } else {
                                      await repo.startShift(
                                        shift,
                                        driverName: user.nombre,
                                        trailerPlate: selectedTrailer?.patente,
                                      );
                                      if (context.mounted && repo.lastWriteWasQueuedOffline) {
                                        ScaffoldMessenger.of(context).showSnackBar(
                                          SnackBar(
                                            content: Text(
                                              'Jornada iniciada offline — se sincronizará al volver la señal',
                                              style: TextStyle(color: colors.onAccent, fontWeight: FontWeight.bold),
                                            ),
                                            backgroundColor: colors.accent,
                                          ),
                                        );
                                      }
                                    }
                                    if (ctx.mounted) Navigator.pop(ctx);
                                  } on OfflineTransactionRequiredException catch (e) {
                                    if (ctx.mounted) {
                                      ScaffoldMessenger.of(ctx).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            e.message,
                                            style: TextStyle(color: colors.onAccent, fontWeight: FontWeight.w600),
                                          ),
                                          backgroundColor: colors.accent,
                                        ),
                                      );
                                    }
                                  } catch (e) {
                                    if (ctx.mounted) {
                                      ScaffoldMessenger.of(ctx).showSnackBar(
                                        SnackBar(content: Text('Error: $e'), backgroundColor: colors.danger),
                                      );
                                    }
                                  } finally {
                                    if (ctx.mounted) setModalState(() => saving = false);
                                  }
                                },
                          icon: saving
                              ? SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: colors.onAccent),
                                )
                              : const Icon(Icons.play_arrow_rounded, size: 22),
                          label: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              selectedTractor == null ? 'SELECCIONA UNA UNIDAD' : 'INICIAR JORNADA',
                              style: const TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 0.6,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ).whenComplete(odoCtrl.dispose);
  }

  Future<void> _showEndShiftDialog(
    BuildContext context,
    WidgetRef ref,
    ShiftModel shift, {
    List<TripModel>? completedTrips,
    List<TripModel>? openTrips,
  }) async {
    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => EndShiftDialog(
        shift: shift,
        completedTrips: completedTrips ?? const [],
        openTrips: openTrips ?? const [],
      ),
    );
  }

  Widget _buildRouteRow(BuildContext context, IconData icon, String label, String value) {
    final colors = context.heirlogColors;
    return Row(
      children: [
        Icon(icon, size: 15, color: colors.accentDeep),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: TextStyle(fontSize: 10, color: colors.textMuted, fontWeight: FontWeight.w600)),
              Text(
                value,
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: colors.textPrimary),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PulsingStatusDot extends StatefulWidget {
  final Color color;

  const _PulsingStatusDot({required this.color});

  @override
  State<_PulsingStatusDot> createState() => _PulsingStatusDotState();
}

class _PulsingStatusDotState extends State<_PulsingStatusDot> with SingleTickerProviderStateMixin {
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

