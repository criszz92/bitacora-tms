import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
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
import 'package:flutter/foundation.dart' show kIsWeb;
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

  String? _keepAliveShiftId;
  String? _keepAlivePlate;
  String _appVersionLabel = AppBranding.appShortName;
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
      final snap = await FirebaseFirestore.instance.collection('viajes').doc(tripId).get();
      if (!mounted || !snap.exists || snap.data() == null) return;
      final trip = TripModel.fromMap(snap.data()!, snap.id);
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

    final bool pending = syncState.hasPendingSync;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: const Color(0xFF141820),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: const Color(0xFFF59E0B).withValues(alpha: pending ? 0.72 : 0.45),
          width: 1.0,
        ),
      ),
      child: Row(
        children: [
          Icon(
            pending ? Icons.cloud_upload_outlined : Icons.cloud_off_rounded,
            color: const Color(0xFFF59E0B),
            size: 16,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              pending
                  ? 'Sin señal · Tus hitos y gastos se sincronizarán automáticamente al recuperar cobertura'
                  : 'Modo sin señal · Trabajando con datos en caché local',
              style: const TextStyle(
                color: Color(0xFFFDE68A),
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
    return Column(
      children: cancelledTrips.map((trip) {
        final motivo = (trip.motivoCancelacion ?? '').trim();
        return Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFF450A0A).withValues(alpha: 0.92),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.redAccent.withValues(alpha: 0.8), width: 1.4),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.cancel_rounded, color: Colors.redAccent, size: 20),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'SERVICIO ANULADO',
                      style: TextStyle(
                        color: Colors.redAccent,
                        fontWeight: FontWeight.w900,
                        fontSize: 13.5,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white,
                      backgroundColor: Colors.redAccent.withValues(alpha: 0.25),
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
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                motivo.isNotEmpty
                    ? 'Motivo: $motivo'
                    : 'Este servicio fue anulado desde Despacho Central.',
                style: const TextStyle(color: Colors.white70, fontSize: 12),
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
    if (_keepAliveShiftId == shift.id && _keepAlivePlate == shift.patenteCamion) {
      return;
    }
    _keepAliveShiftId = shift.id;
    _keepAlivePlate = shift.patenteCamion;
    LocationService.startKeepAlive(
      title: AppBranding.driverKeepAliveTitle,
      content: 'Camión: ${shift.patenteCamion} • Monitoreo Activo',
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
      } else if (previous?.value != null || _keepAliveShiftId != null) {
        _keepAliveShiftId = null;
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

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.background.withValues(alpha: 0.85),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: Row(
          children: [
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: hasActiveShift ? AppColors.success : AppColors.warning,
                boxShadow: [
                  BoxShadow(
                    color: (hasActiveShift ? AppColors.success : AppColors.warning).withValues(alpha: 0.6),
                    blurRadius: 6,
                    spreadRadius: 1.5,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            const Text(
              AppBranding.driverAppBarTitle,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 18,
                letterSpacing: 0.3,
                color: AppColors.textPrimary,
              ),
            ),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: (hasActiveShift ? AppColors.success : AppColors.textMuted).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: (hasActiveShift ? AppColors.success : AppColors.textMuted).withValues(alpha: 0.3),
                  width: 0.8,
                ),
              ),
              child: Text(
                hasActiveShift ? 'EN JORNADA' : 'CERRADA',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.6,
                  color: hasActiveShift ? AppColors.success : AppColors.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
      drawer: _buildDriverDrawer(context, ref),
      body: Stack(
        children: [
          // Resplandor ambiental de cabina / instrumentación pesada (glow radial ámbar sutil al 6%)
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0.0, -0.2),
                  radius: 0.85,
                  colors: [
                    AppColors.primary.withValues(alpha: 0.06),
                    AppColors.backgroundSecondary.withValues(alpha: 0.4),
                    AppColors.background,
                  ],
                  stops: const [0.0, 0.55, 1.0],
                ),
              ),
            ),
          ),
          SafeArea(
            child: activeShiftAsync.when(
              data: (shift) {
                if (shift == null) {
                  return _buildNoShiftView(context, ref);
                }
                return _buildDashboardContent(context, ref, shiftTripsAsync, shift);
              },
              loading: () => const Center(child: CircularProgressIndicator(color: AppColors.primary)),
              error: (err, stack) => Center(
                child: Text('Error al cargar jornada: $err', style: const TextStyle(color: AppColors.error)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ================= PANTALLA DE BLOQUEO =================
  Widget _buildNoShiftView(BuildContext context, WidgetRef ref) {
    final scheduledTrips = ref.watch(scheduledTripsProvider).value ?? const <TripModel>[];
    final activeTrips = ref.watch(activeTripsProvider).value ?? const <TripModel>[];
    final cancelledAlerts = _collectVisibleCancelledTrips(const <TripModel>[]);
    return SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 20.0, vertical: 18.0),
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
              padding: const EdgeInsets.symmetric(horizontal: 26.0, vertical: 34.0),
              borderRadius: BorderRadius.circular(14),
              backgroundColor: const Color(0xFF13161D),
              backgroundOpacity: 0.96,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Emblema estilizado con halo ámbar
                  Container(
                    width: 86,
                    height: 86,
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: AppColors.primary.withValues(alpha: 0.35),
                        width: 1.5,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.primary.withValues(alpha: 0.18),
                          blurRadius: 18,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                    child: const Icon(
                      Icons.lock_clock_outlined,
                      size: 44,
                      color: AppColors.primary,
                    ),
                  ),
                  const SizedBox(height: 24),
                  const Text(
                    'Jornada Cerrada',
                    style: TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Para registrar viajes o gastos en ruta, debes iniciar tu día de trabajo indicando el camión y el kilometraje. (Puedes rendir viáticos desde el menú lateral.)',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 14,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 32),
                  Container(
                    width: double.infinity,
                    height: 56,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      gradient: const LinearGradient(
                        colors: [AppColors.primary, AppColors.primaryAccent],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.primary.withValues(alpha: 0.30),
                          blurRadius: 16,
                          offset: const Offset(0, 5),
                        ),
                      ],
                    ),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () => _showSmartStartShiftSheet(context, ref),
                        child: const Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.play_arrow_rounded, size: 28, color: AppColors.background),
                            SizedBox(width: 8),
                            Text(
                              'INICIAR JORNADA',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 1.0,
                                color: AppColors.background,
                              ),
                            ),
                          ],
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
    final isConfirming = _confirmingChangeTripIds.contains(trip.id);
    final summary = (trip.ultimoCambioResumen ?? '').trim();
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF3B1D06).withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.primary, width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.notifications_active_rounded, color: AppColors.primary, size: 18),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Despacho Central actualizó este servicio',
                  style: TextStyle(
                    color: Colors.white,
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
                color: Colors.black.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.primary.withValues(alpha: 0.45)),
              ),
              child: Text(
                summary,
                style: const TextStyle(
                  color: Color(0xFFFDE68A),
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  height: 1.35,
                ),
              ),
            )
          else
            const Text(
              'Se modificaron datos del viaje (horario, ruta, unidad o relevo). Revisa el detalle y confirma recepción.',
              style: TextStyle(color: Colors.white70, fontSize: 11.5, height: 1.35),
            ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.black,
                disabledBackgroundColor: AppColors.primary.withValues(alpha: 0.45),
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
                                    ? const TextStyle(color: Colors.black, fontWeight: FontWeight.bold)
                                    : null,
                              ),
                              backgroundColor: queued ? const Color(0xFFF59E0B) : Colors.green,
                            ),
                          );
                        }
                      } catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('Error al confirmar cambio: $e'),
                              backgroundColor: Colors.red,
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
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black),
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
    final summary = (trip.ultimoCambioResumen ?? '').trim();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          summary.isNotEmpty
              ? 'Confirma primero el cambio de Despacho Central antes de continuar: $summary'
              : 'Confirma primero el cambio de Despacho Central antes de continuar.',
          style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w700),
        ),
        backgroundColor: const Color(0xFFF59E0B),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  Widget _buildScheduledTripsQueueSection({
    required BuildContext context,
    required WidgetRef ref,
    required List<TripModel> trips,
    required ShiftModel? activeShift,
  }) {
    final sorted = ScheduledTripsQueueLogic.sortChronologically(trips);
    final isClosed = activeShift == null;
    final sectionTitle = isClosed
        ? 'Servicios Programados (${sorted.length})'
        : 'Servicios Programados (En Cola · ${sorted.length})';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.schedule_send_rounded, color: AppColors.primary, size: 18),
            const SizedBox(width: 8),
            Text(
              sectionTitle,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: AppColors.textPrimary,
                letterSpacing: 0.2,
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
              color: const Color(0xFF151923),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: AppColors.primary.withValues(alpha: 0.45),
                width: 1.2,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: AppColors.primary.withValues(alpha: 0.5)),
                      ),
                      child: const Text(
                        'DESPACHO CENTRAL',
                        style: TextStyle(
                          color: AppColors.primary,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.6,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        opLabel,
                        style: const TextStyle(color: Colors.white70, fontSize: 10, fontWeight: FontWeight.w600),
                      ),
                    ),
                    const Spacer(),
                    Text(
                      dateLabel,
                      style: const TextStyle(
                        color: AppColors.primary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  routeText,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    const Icon(Icons.local_shipping_outlined, size: 14, color: Colors.white60),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        unitText,
                        style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600),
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
                          ? Colors.white12
                          : AppColors.primary,
                      foregroundColor: trip.requiereConfirmacionCambio
                          ? Colors.white54
                          : const Color(0xFF090A0D),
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
                        : () async {
                      if (isClosed) {
                        await _showSmartStartShiftSheet(context, ref, tripToActivate: trip);
                      } else {
                        try {
                          await ref.read(tripRepositoryProvider).iniciarViajeProgramado(
                                tripId: trip.id,
                                idJornada: activeShift.id,
                                vehicleId: activeShift.patenteCamion,
                                patenteRemolque: trip.patenteRemolque,
                              );
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('✓ Servicio iniciado y activado en Viajes de la Jornada'),
                                backgroundColor: Colors.green,
                              ),
                            );
                          }
                        } on OfflineTransactionRequiredException catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  e.message,
                                  style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w600),
                                ),
                                backgroundColor: const Color(0xFFF59E0B),
                                duration: const Duration(seconds: 4),
                              ),
                            );
                          }
                        } catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Error al iniciar viaje: $e'), backgroundColor: Colors.red),
                            );
                          }
                        }
                      }
                    },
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
    required IconData icon,
    required Color iconColor,
    required String title,
    String? subtitle,
    required VoidCallback onTap,
    Color? titleColor,
  }) {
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
          color: titleColor ?? AppColors.textPrimary,
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: subtitle != null
          ? Text(
              subtitle,
              style: const TextStyle(color: AppColors.textMuted, fontSize: 11),
            )
          : null,
      onTap: onTap,
    );
  }

  Widget _buildDrawerSectionHeader(String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 6),
      child: Text(
        label,
        style: const TextStyle(
          color: AppColors.textMuted,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.2,
        ),
      ),
    );
  }

  Widget _buildDriverDrawer(BuildContext context, WidgetRef ref) {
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
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: ClipRRect(
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xFF11141B).withValues(alpha: 0.96),
            border: Border(
              right: BorderSide(
                color: Colors.white.withValues(alpha: 0.08),
                width: 1,
              ),
            ),
          ),
          child: SafeArea(
              child: ListView(
                padding: EdgeInsets.zero,
                children: [
                  // Cabecera de Perfil con anillo degradado en ámbar
                  Container(
                    padding: const EdgeInsets.fromLTRB(18, 20, 18, 18),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          AppColors.primary.withValues(alpha: 0.08),
                          AppColors.surfaceElevated.withValues(alpha: 0.6),
                        ],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      border: Border(
                        bottom: BorderSide(
                          color: Colors.white.withValues(alpha: 0.08),
                          width: 1,
                        ),
                      ),
                    ),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(2.5),
                          decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: LinearGradient(
                              colors: [AppColors.primary, AppColors.primaryAccent],
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                            ),
                          ),
                          child: CircleAvatar(
                            backgroundColor: AppColors.surfaceElevated,
                            radius: 24,
                            child: Text(
                              initial,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 20,
                                color: AppColors.primary,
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
                                style: const TextStyle(
                                  color: AppColors.textPrimary,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 3),
                              Text(
                                unitSubtitle,
                                style: TextStyle(
                                  color: hasActiveUnit ? AppColors.primary : AppColors.textSecondary,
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

                  // SECCIÓN: OPERACIÓN EN RUTA
                  _buildDrawerSectionHeader('OPERACIÓN EN RUTA'),
                  _buildDrawerItem(
                    icon: Icons.local_gas_station_rounded,
                    iconColor: AppColors.warning,
                    title: 'Carga de Combustible',
                    onTap: () {
                      context.pop();
                      _openExpenseGuarded(context, ref, 'Combustible');
                    },
                  ),
                  _buildDrawerItem(
                    icon: Icons.add_road_rounded,
                    iconColor: AppColors.info,
                    title: 'Peajes',
                    onTap: () {
                      context.pop();
                      _openExpenseGuarded(context, ref, 'Peaje');
                    },
                  ),
                  _buildDrawerItem(
                    icon: Icons.receipt_long_rounded,
                    iconColor: AppColors.primaryWarm,
                    title: 'Rendición de Viáticos',
                    onTap: () {
                      context.pop();
                      context.push('/viaticos-request');
                    },
                  ),

                  Divider(color: Colors.white.withValues(alpha: 0.06), height: 20),

                  // SECCIÓN: GESTIÓN Y FLOTA
                  _buildDrawerSectionHeader('GESTIÓN Y FLOTA'),
                  _buildDrawerItem(
                    icon: Icons.radio_rounded,
                    iconColor: AppColors.primary,
                    title: 'Canal de Flota (PTT)',
                    subtitle: 'Avisos oficiales y radio de choferes',
                    onTap: () {
                      context.pop();
                      context.push('/fleet-chat');
                    },
                  ),
                  _buildDrawerItem(
                    icon: Icons.badge_outlined,
                    iconColor: AppColors.primary,
                    title: 'Mi Perfil & Ficha',
                    subtitle: 'Licencia, documentos y puntaje',
                    onTap: () {
                      context.pop();
                      context.push('/driver-profile');
                    },
                  ),
                  _buildDrawerItem(
                    icon: Icons.analytics_outlined,
                    iconColor: const Color(0xFF60A5FA),
                    title: 'Resumen del Mes',
                    subtitle: 'Viajes, viáticos y comisiones',
                    onTap: () {
                      context.pop();
                      context.push('/monthly-summary');
                    },
                  ),
                  _buildDrawerItem(
                    icon: Icons.build_circle_outlined,
                    iconColor: AppColors.primaryWarm,
                    title: 'Salud del Camión',
                    subtitle: 'Mantenimiento y documentos',
                    onTap: () {
                      context.pop();
                      _showVehicleMaintenanceDialog(context, ref);
                    },
                  ),
                  _buildDrawerItem(
                    icon: Icons.history_rounded,
                    iconColor: AppColors.textSecondary,
                    title: 'Agregar Viaje Pasado',
                    subtitle: 'Olvidé registrar un viaje',
                    onTap: () {
                      context.pop();
                      context.push('/retro-trip');
                    },
                  ),

                  Divider(color: Colors.white.withValues(alpha: 0.06), height: 20),

                  // SECCIÓN: SISTEMA
                  _buildDrawerSectionHeader('SISTEMA'),
                  _buildDrawerItem(
                    icon: Icons.notifications_active_rounded,
                    iconColor: AppColors.primary,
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
                                ? (result.isWeb ? Colors.blueAccent : const Color(0xFF2E7D32))
                                : Colors.amber.shade900,
                            duration: Duration(seconds: result.isWeb ? 7 : 4),
                            action: result.isWeb
                                ? SnackBarAction(
                                    label: 'DESCARGAR APK',
                                    textColor: Colors.amberAccent,
                                    onPressed: () => unawaited(_openVerifiedOfficialApk()),
                                  )
                                : null,
                          ),
                        );
                      }
                    },
                  ),
                  _buildDrawerItem(
                    icon: Icons.system_update_alt_rounded,
                    iconColor: AppColors.success,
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
                            const SnackBar(
                              content: Text('✅ Tienes la última versión instalada.'),
                              backgroundColor: AppColors.success,
                            ),
                          );
                        }
                      }
                    },
                  ),

                  if (isAdmin) ...[
                    Divider(color: Colors.white.withValues(alpha: 0.06), height: 20),
                    _buildDrawerSectionHeader('ADMINISTRACIÓN'),
                    _buildDrawerItem(
                      icon: Icons.admin_panel_settings_outlined,
                      iconColor: AppColors.primary,
                      title: 'Volver a Administración',
                      titleColor: AppColors.primary,
                      onTap: () {
                        context.pop();
                        context.go('/admin');
                      },
                    ),
                  ],

                   const SizedBox(height: 16),
                  // Tarjeta informativa de plataforma
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14.0),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: kIsWeb ? Colors.blue.withValues(alpha: 0.08) : Colors.green.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: kIsWeb ? Colors.blueAccent.withValues(alpha: 0.25) : Colors.greenAccent.withValues(alpha: 0.25),
                          width: 0.8,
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
                                color: kIsWeb ? Colors.blueAccent : Colors.greenAccent,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  kIsWeb ? 'Acceso Web / PWA' : 'APK Nativa Android',
                                  style: TextStyle(
                                    color: kIsWeb ? Colors.blueAccent : Colors.greenAccent,
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.08),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  _appVersionLabel,
                                  style: const TextStyle(color: Colors.white70, fontSize: 10, fontWeight: FontWeight.bold),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            kIsWeb
                                ? 'Estás conectado desde el navegador. Para habilitar GPS continuo en segundo plano y alertas con altavoz, instala la APK.'
                                : 'Instalación nativa con motor GPS en segundo plano y alertas prioritarias activas.',
                            style: const TextStyle(color: Colors.white54, fontSize: 11),
                          ),
                          if (kIsWeb) ...[
                            const SizedBox(height: 8),
                            InkWell(
                              onTap: () => unawaited(_openVerifiedOfficialApk()),
                              child: const Row(
                                children: [
                                  Icon(Icons.download_for_offline_rounded, size: 14, color: Colors.amberAccent),
                                  SizedBox(width: 6),
                                  Text(
                                    'Descargar APK Nativo Oficial ➔',
                                    style: TextStyle(color: Colors.amberAccent, fontSize: 11, fontWeight: FontWeight.bold, decoration: TextDecoration.underline),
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
                        color: AppColors.error.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: AppColors.error.withValues(alpha: 0.30),
                          width: 0.8,
                        ),
                      ),
                      child: ListTile(
                        dense: true,
                        leading: const Icon(Icons.logout_rounded, color: AppColors.error),
                        title: const Text(
                          'Cerrar Sesión',
                          style: TextStyle(
                            color: AppColors.error,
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
                  const SizedBox(height: 12),
                ],
              ),
            ),
          ),
        ),
      );
  }

  // ================= DASHBOARD REAL MÓVIL =================
  Widget _buildDashboardContent(BuildContext context, WidgetRef ref, AsyncValue<List<TripModel>> shiftTripsAsync, ShiftModel shift) {
    final activeTrips = ref.watch(activeTripsProvider).value ?? const <TripModel>[];
    final shiftTripsList = shiftTripsAsync.value ?? const <TripModel>[];
    final cancelledAlerts = _collectVisibleCancelledTrips(shiftTripsList);
    // Fusión deduplicada: garantiza que un viaje relevado/reasignado 'En Ruta' aparezca de inmediato
    // en cabina del Chofer B aunque su idJornada original fuera distinto (ARQ-002).
    final mergedById = <String, TripModel>{
      for (final t in shiftTripsList) t.id: t,
      for (final t in activeTrips) t.id: t,
    };
    final mergedTrips = mergedById.values.toList();

    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildOfflineSyncBanner(ref),
          _buildExpirationBanner(ref),
          _buildCancelledAlertsBanner(cancelledAlerts),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Tus Registros',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                      letterSpacing: 0.2,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      const Icon(Icons.directions_bus_rounded, size: 13, color: AppColors.primary),
                      const SizedBox(width: 4),
                      Text(
                        'Camión asignado: ${shift.patenteCamion}',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.textSecondary),
                      ),
                    ],
                  ),
                ],
              ),
              InkWell(
                onTap: () {
                  final allShiftTrips = shiftTripsAsync.value ?? const <TripModel>[];
                  final activeTrips = ref.read(activeTripsProvider).value ?? const <TripModel>[];
                  final completed = allShiftTrips
                      .where((t) =>
                          t.status != 'En Ruta' &&
                          t.status != 'Cancelado' &&
                          t.status != 'Programado')
                      .toList();
                  final openById = <String, TripModel>{};
                  for (final t in allShiftTrips) {
                    if (t.status == 'En Ruta') openById[t.id] = t;
                  }
                  for (final t in activeTrips) {
                    if (t.status == 'En Ruta') openById[t.id] = t;
                  }
                  _showEndShiftDialog(
                    context,
                    ref,
                    shift,
                    completedTrips: completed,
                    openTrips: openById.values.toList(),
                  );
                },
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: AppColors.error.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppColors.error.withValues(alpha: 0.4), width: 0.8),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.stop_circle_rounded, color: AppColors.error, size: 18),
                      SizedBox(width: 6),
                      Text(
                        'Cerrar Jornada',
                        style: TextStyle(color: AppColors.error, fontSize: 11, fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          shiftTripsAsync.when(
            data: (trips) {
              final activeCount = trips.where((t) => t.status == 'En Ruta').length;
              final double totalKmJornada = trips.fold(
                0.0,
                (acc, t) => acc + (t.totalKm ?? ((t.kmTramo1 ?? 0.0) + (t.kmTramo2 ?? 0.0))),
              );
              return GlassContainer(
                borderRadius: BorderRadius.circular(14),
                backgroundColor: const Color(0xFF13161D),
                backgroundOpacity: 0.96,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(
                  children: [
                    Icon(
                      Icons.local_shipping_rounded,
                      size: 16,
                      color: activeCount > 0 ? AppColors.success : AppColors.textMuted,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '$activeCount',
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: AppColors.textPrimary),
                    ),
                    const SizedBox(width: 4),
                    Text(activeCount == 1 ? 'Activo' : 'Activos', style: const TextStyle(color: AppColors.textSecondary, fontSize: 11)),
                    const SizedBox(width: 12),
                    Container(width: 1, height: 16, color: Colors.white12),
                    const SizedBox(width: 12),
                    const Icon(Icons.route_rounded, size: 16, color: AppColors.primary),
                    const SizedBox(width: 6),
                    Text(
                      '${totalKmJornada.toStringAsFixed(0)} KM',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                        color: AppColors.textPrimary,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(width: 4),
                    const Text('Jornada', style: TextStyle(color: AppColors.textSecondary, fontSize: 11)),
                    const Spacer(),
                    InkWell(
                      onTap: () => _showReportIncidentDialog(context, ref, shift),
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: AppColors.error.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: AppColors.error.withValues(alpha: 0.35), width: 0.8),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.report_problem_outlined, size: 13, color: AppColors.error),
                            SizedBox(width: 4),
                            Text('Incidencia', style: TextStyle(color: AppColors.error, fontSize: 11, fontWeight: FontWeight.bold)),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
            loading: () => Container(height: 38, decoration: BoxDecoration(color: Colors.white10, borderRadius: BorderRadius.circular(12))),
            error: (err, stack) => const SizedBox.shrink(),
          ),
          const SizedBox(height: 14),
          Builder(
            builder: (ctx) {
              final scheduled = ref.watch(scheduledTripsProvider).value ?? const <TripModel>[];
              if (scheduled.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _buildScheduledTripsQueueSection(
                  context: context,
                  ref: ref,
                  trips: scheduled,
                  activeShift: shift,
                ),
              );
            },
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Viajes de la Jornada',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                  letterSpacing: 0.2,
                ),
              ),
              shiftTripsAsync.maybeWhen(
                data: (trips) {
                  final hasActive = trips.any((t) => t.status == 'En Ruta');
                  if (!hasActive) return const SizedBox.shrink();
                  return TextButton.icon(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () => _showStartMovementOptions(context, ref),
                    icon: const Icon(Icons.add_rounded, size: 16, color: AppColors.primary),
                    label: const Text('Nuevo Movimiento', style: TextStyle(color: AppColors.primary, fontSize: 12, fontWeight: FontWeight.bold)),
                  );
                },
                orElse: () => const SizedBox.shrink(),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: shiftTripsAsync.when(
              data: (_) {
                final visibleTrips = mergedTrips.where((t) => t.status != 'Cancelado').toList();
                if (visibleTrips.isEmpty) {
                  return const Center(
                    child: Text('No hay viajes registrados en esta jornada', style: TextStyle(color: AppColors.textSecondary)),
                  );
                }
                final sorted = List<TripModel>.from(visibleTrips)..sort((a, b) {
                  if (a.status == 'En Ruta' && b.status != 'En Ruta') return -1;
                  if (a.status != 'En Ruta' && b.status == 'En Ruta') return 1;
                  return b.startDate.compareTo(a.startDate);
                });
                return ListView.builder(
                  itemCount: sorted.length,
                  itemBuilder: (context, index) {
                    final item = sorted[index];
                    return _buildTripCard(
                      context,
                      ref,
                      item,
                      (item.vehicleId?.isNotEmpty == true) ? item.vehicleId! : shift.patenteCamion,
                    );
                  },
                );
              },
              loading: () => const Center(child: CircularProgressIndicator(color: AppColors.primary)),
              error: (error, _) => Center(child: Text('Error: $error', style: const TextStyle(color: AppColors.error))),
            ),
          ),
          // Botón inferior: solo se muestra destacado si NO hay viaje activo para no tapar la pantalla
          shiftTripsAsync.maybeWhen(
            data: (trips) {
              final hasActive = trips.any((t) => t.status == 'En Ruta');
              if (hasActive) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: const EdgeInsets.only(top: 8.0),
                child: SizedBox(
                  height: 52,
                  width: double.infinity,
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      gradient: const LinearGradient(
                        colors: [AppColors.primary, AppColors.primaryAccent],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.primary.withValues(alpha: 0.25),
                          blurRadius: 14,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () => _showStartMovementOptions(context, ref),
                        child: const Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.add_box_rounded, color: AppColors.background, size: 22),
                            SizedBox(width: 8),
                            Text(
                              'INICIAR NUEVA ACTIVIDAD',
                              style: TextStyle(
                                color: AppColors.background,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.6,
                                fontSize: 15,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
            orElse: () => const SizedBox.shrink(),
          ),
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
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF161A22),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Row(
            children: [
              Icon(Icons.lock_clock_outlined, color: AppColors.primary),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Inicia tu jornada primero',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16),
                ),
              ),
            ],
          ),
          content: const Text(
            'Para iniciar un movimiento en vivo debes abrir tu jornada laboral y seleccionar una unidad real disponible de tu empresa.',
            style: TextStyle(color: Colors.white70, fontSize: 13.5, height: 1.4),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancelar', style: TextStyle(color: Colors.white60)),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.black,
              ),
              onPressed: () {
                Navigator.pop(ctx);
                _showSmartStartShiftSheet(context, ref);
              },
              icon: const Icon(Icons.play_arrow_rounded, size: 18),
              label: const Text('Iniciar Jornada', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      );
      return;
    }

    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E222B),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Selecciona el Tipo de Movimiento',
                style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              const Text(
                'Elige si inicias un servicio comercial o un desplazamiento sin ganancias.',
                style: TextStyle(color: Colors.white60, fontSize: 13),
              ),
              const SizedBox(height: 20),
              _buildMovementOptionTile(
                ctx,
                icon: Icons.local_shipping,
                color: Colors.greenAccent,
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
                color: Colors.amberAccent,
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
                color: Colors.cyanAccent,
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
      ),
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
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFF161A22),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withValues(alpha: 0.3), width: 1),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: color, size: 24),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 3),
                  Text(subtitle, style: const TextStyle(color: Colors.white60, fontSize: 11)),
                ],
              ),
            ),
            const Icon(Icons.arrow_forward_ios, color: Colors.white24, size: 14),
          ],
        ),
      ),
    );
  }

  // ================= ALERTAS DE DOCUMENTACIÓN =================

  Widget _buildExpirationBanner(WidgetRef ref) {
    final vehicleAsync = ref.watch(currentVehicleProvider);
    
    return vehicleAsync.when(
      data: (vehicle) {
        if (vehicle == null || !vehicle.hasExpiringDocs) return const SizedBox.shrink();
        
        final expiring = vehicle.getExpiringDocuments(7);
        final hasCritical = expiring.any((d) => d['esCritico'] as bool);
        
        return Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 16),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: hasCritical ? Colors.redAccent.withValues(alpha: 0.1) : Colors.orangeAccent.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: hasCritical ? Colors.redAccent : Colors.orangeAccent, width: 0.5),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(hasCritical ? Icons.error_outline : Icons.warning_amber_rounded, 
                       color: hasCritical ? Colors.redAccent : Colors.orangeAccent, size: 20),
                  const SizedBox(width: 12),
                  const Text('ALERTA DE DOCUMENTACIÓN', 
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, letterSpacing: 0.5)),
                ],
              ),
              const SizedBox(height: 8),
              ...expiring.map((doc) => Padding(
                padding: const EdgeInsets.only(left: 32, bottom: 4),
                child: Text(
                  '${doc['nombre']}: vence en ${doc['diasRestantes']} días (${DateFormat('dd/MM').format(doc['fecha'])})',
                  style: TextStyle(color: hasCritical ? Colors.redAccent : Colors.orangeAccent, fontSize: 12),
                ),
              )),
              const SizedBox(height: 8),
              const Text('Favor dar aviso manual a jefatura lo antes posible.', 
                style: TextStyle(color: Colors.white60, fontSize: 11, fontStyle: FontStyle.italic)),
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
          const SnackBar(
            content: Text('Inicia tu jornada laboral para consultar la salud y mantenciones de tu camión.'),
            backgroundColor: Color(0xFFD97706),
          ),
        );
      }
      return;
    }

    // Fetch vehicles from repository instead of relying on an uninitialized provider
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
    
    final v = vehicle; // Safe non-nullable reference for the closure

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A1A),
        title: Text('Estado: ${v.patente}', style: const TextStyle(color: Colors.white)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildInfoRow('Kilometraje Actual', '${NumberFormat('#,###').format(v.currentOdometer)} km'),
            _buildInfoRow('Próximo Servicio', '${NumberFormat('#,###').format(nextService)} km'),
            const Divider(color: Colors.white10, height: 24),
            _buildInfoRow('Mantenimiento', remaining > 0 ? '${NumberFormat('#,###').format(remaining)} km restantes' : 'VENCIDO', color: remaining > 500 ? Colors.greenAccent : Colors.redAccent),
            const Divider(color: Colors.white10, height: 24),
            _buildDateRow('Revisión Técnica', v.rtExpirationDate),
            _buildDateRow('SOAP', v.soapExpirationDate),
            _buildDateRow('Permiso Circulación', v.permisoExpirationDate),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cerrar')),
        ],
      ),
    );
  }

  void _showReportIncidentDialog(BuildContext context, WidgetRef ref, ShiftModel shift) {
    final user = ref.read(currentUserProfileProvider).value;
    final descCtrl = TextEditingController();
    String? selectedType;
    final types = ['Mecánica', 'Neumáticos', 'Documentos', 'Otros'];

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          backgroundColor: const Color(0xFF1A1A1A),
          title: const Text('Reportar Incidencia', style: TextStyle(color: Colors.white)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                dropdownColor: const Color(0xFF1A1A1A),
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(labelText: 'Tipo de Problema', labelStyle: TextStyle(color: Colors.grey)),
                items: types.map((t) => DropdownMenuItem(value: t, child: Text(t))).toList(),
                onChanged: (v) => setState(() => selectedType = v),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: descCtrl,
                maxLines: 3,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(
                  labelText: 'Descripción breve',
                  labelStyle: TextStyle(color: Colors.grey),
                  filled: true,
                  fillColor: Colors.black26,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
            ElevatedButton(
              onPressed: selectedType == null ? null : () async {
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
                  if (context.mounted) {
                    Navigator.pop(context);
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Reporte enviado correctamente')));
                  }
                } catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error al enviar: $e'), backgroundColor: Colors.red));
                  }
                }
              },
              child: const Text('Enviar Reporte'),
            ),
          ],
        ),
      ),
    ).whenComplete(descCtrl.dispose);
  }

  // ================= AUXILIARES =================
  Widget _buildInfoRow(String label, String value, {Color? color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(color: Colors.grey, fontSize: 13)),
          Text(value, style: TextStyle(color: color ?? Colors.white, fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  Widget _buildDateRow(String label, DateTime? date) {
    final isExpired = date != null && date.isBefore(DateTime.now());
    return _buildInfoRow(label, date != null ? DateFormat('dd/MM/yyyy').format(date) : 'No cargado', color: isExpired ? Colors.redAccent : null);
  }



  Widget _buildTripCard(BuildContext context, WidgetRef ref, TripModel trip, String defaultPlate) {
    final isEnRuta = trip.status == 'En Ruta';
    final targetPlate = trip.vehicleId ?? defaultPlate;

    if (isEnRuta) {
      // PRF-003: suscribir telemetría Wialon únicamente en viajes 'En Ruta' (jamás en tarjetas completadas)
      final gpsUnitAsync = ref.watch(singleVehicleGpsProvider(targetPlate));
      ref.watch(silentNavigatorObserverProvider(targetPlate));
      return _buildActiveTripCard(context, ref, trip, targetPlate, gpsUnitAsync);
    } else {
      return _buildCompletedTripCard(context, ref, trip, targetPlate);
    }
  }

  Widget _buildActiveTripCard(
    BuildContext context,
    WidgetRef ref,
    TripModel trip,
    String targetPlate,
    AsyncValue<GpsUnit?> gpsUnitAsync,
  ) {
    final nextHito = _getNextHito(trip.hitoActual);
    final pendingArrival = ref.watch(pendingArrivalProvider);

    return GlassContainer(
      isActive: true,
      margin: const EdgeInsets.only(bottom: 12),
      borderRadius: BorderRadius.circular(14),
      backgroundColor: const Color(0xFF13161D),
      backgroundOpacity: 0.96,
      padding: const EdgeInsets.all(14.0),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header del viaje activo
            Row(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: trip.isRetiroAnticipado 
                        ? const Color(0xFFFBBF24) 
                        : (trip.isMantenimiento ? const Color(0xFF38BDF8) : const Color(0xFF22C55E)),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 7),
                Text(
                  trip.isRetiroAnticipado
                      ? 'RETIRO ANTICIPADO'
                      : (trip.isMantenimiento ? 'MANTENIMIENTO' : 'VIAJE EN CURSO'),
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: trip.isRetiroAnticipado 
                        ? const Color(0xFFFBBF24) 
                        : (trip.isMantenimiento ? const Color(0xFF38BDF8) : const Color(0xFF4ADE80)),
                    fontSize: 12,
                    letterSpacing: 0.8,
                  ),
                ),
                if (!trip.isOperativo) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                    decoration: BoxDecoration(
                      color: Colors.amber.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: Colors.amber.withValues(alpha: 0.4), width: 0.8),
                    ),
                    child: const Text('SIN GANANCIAS', style: TextStyle(color: Colors.amberAccent, fontSize: 9, fontWeight: FontWeight.bold)),
                  ),
                ],
                const Spacer(),
                if (trip.containerNumber != null && trip.containerNumber!.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.inventory_2, size: 12, color: Colors.white70),
                        const SizedBox(width: 4),
                        Text(
                          trip.containerNumber!,
                          style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                  )
                else if (trip.guideNumber != null && trip.guideNumber!.isNotEmpty)
                  Text('Guía: ${trip.guideNumber}', style: const TextStyle(color: Colors.white70, fontSize: 11)),
                const SizedBox(width: 8),
                Text(
                  DateFormat('HH:mm').format(trip.startDate),
                  style: const TextStyle(color: Colors.white38, fontSize: 11),
                ),
              ],
            ),
            const SizedBox(height: 10),

            // ── BADGES DE DESPACHO CENTRAL Y RAMPLA ASIGNADA ──
            if (trip.origenRegistro == 'web_despacho' ||
                (trip.patenteRemolque != null && trip.patenteRemolque!.trim().isNotEmpty)) ...[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (trip.origenRegistro == 'web_despacho')
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: AppColors.primary.withValues(alpha: 0.55)),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.hub_outlined, size: 12, color: AppColors.primary),
                          SizedBox(width: 4),
                          Text(
                            'DESPACHO CENTRAL',
                            style: TextStyle(
                              color: AppColors.primary,
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.6,
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (trip.patenteRemolque != null && trip.patenteRemolque!.trim().isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.rv_hookup_rounded, size: 12, color: Colors.white70),
                          const SizedBox(width: 4),
                          Text(
                            'Rampla: ${trip.patenteRemolque!.trim().toUpperCase()}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
            ],

            // ── CONFIRMACIÓN ACTIVA DE CAMBIOS DESDE DESPACHO CENTRAL (`ARQ-012`) ──
            if (trip.requiereConfirmacionCambio) _buildPendingChangeBanner(context, trip),

            // ── BANNER FLUJO EXPORTACIÓN (CONTENEDOR ISO 6346 + GUÍA) ──
            if (trip.tipoOperacion == 'exportacion' &&
                ((trip.containerNumber ?? '').trim().isEmpty ||
                    (trip.guideNumber ?? '').trim().isEmpty)) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.primary.withValues(alpha: 0.6), width: 1.2),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.inventory_2_outlined, color: AppColors.primary, size: 20),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Completar Contenedor y Guía (Exportación)',
                            style: TextStyle(
                              color: AppColors.primary,
                              fontWeight: FontWeight.w800,
                              fontSize: 12,
                            ),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'Registra el contenedor ISO 6346 y N° de Guía antes de cerrar el tramo a puerto.',
                            style: TextStyle(color: Colors.white70, fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                      onPressed: () => _showExportContainerGuideDialog(context, ref, trip),
                      child: const Text('Ingresar', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5)),
                    ),
                  ],
                ),
              ),
            ],

            // ── ALERTA PROACTIVA DE LLEGADA DETECTADA POR GEOCERCA ──
            if (pendingArrival != null && pendingArrival.tripId == trip.id) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFF0F5132).withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.greenAccent, width: 1.5),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.greenAccent.withValues(alpha: 0.2),
                      blurRadius: 10,
                      spreadRadius: 1,
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.check_circle, color: Colors.greenAccent, size: 22),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '¡Llegada Detectada: ${pendingArrival.destino}!',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.greenAccent.withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Text('GEOCERCA GPS', style: TextStyle(color: Colors.greenAccent, fontSize: 9, fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'El camión ingresó a ${pendingArrival.geocerca ?? pendingArrival.destino} a las ${DateFormat('HH:mm').format(pendingArrival.detectedAt)}. Confirma para registrar tu hora real y avanzar al siguiente tramo.',
                      style: const TextStyle(color: Colors.white70, fontSize: 11.5),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.greenAccent,
                          foregroundColor: Colors.black,
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        icon: const Icon(Icons.done_all, size: 18),
                        label: Text(
                          'CONFIRMAR LLEGADA A ${pendingArrival.destino.toUpperCase()}',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                        ),
                        onPressed: () async {
                          await ref.read(silentNavigatorServiceProvider).confirmLegArrival(
                                trip: trip,
                                tramoId: pendingArrival.tramoId,
                              );
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('✓ Llegada a ${pendingArrival.destino} confirmada exitosamente'),
                                backgroundColor: const Color(0xFF1E3A8A),
                              ),
                            );
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ],

            // ── TRAMOS DE RUTA (FUENTE ÚNICA COMPARTIDA CON NAVEGADOR) ──
            Builder(
              builder: (ctx) {
                final missionSegments = CabinMissionSegments.buildFromTrip(trip);
                if (missionSegments.isEmpty) return const SizedBox.shrink();
                final activeIdx = missionSegments.indexWhere((s) => s.isCurrent);
                final displayTramoNum = activeIdx >= 0 ? activeIdx + 1 : missionSegments.length;

                return Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F172A).withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.cyanAccent.withValues(alpha: 0.3)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.alt_route, color: Colors.cyanAccent, size: 16),
                          const SizedBox(width: 6),
                          const Expanded(
                            child: Text(
                              'Tramos de Ruta',
                              style: TextStyle(color: Colors.cyanAccent, fontWeight: FontWeight.bold, fontSize: 12),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Tramo $displayTramoNum de ${missionSegments.length}',
                            style: const TextStyle(color: Colors.white54, fontSize: 10.5, fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          for (int i = 0; i < missionSegments.length; i++) ...[
                            Expanded(
                              child: Builder(
                                builder: (_) {
                                  final seg = missionSegments[i];
                                  final color = seg.isDone
                                      ? Colors.greenAccent
                                      : (seg.isCurrent ? Colors.cyanAccent : Colors.white24);

                                  return Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: color.withValues(alpha: 0.12),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(color: color.withValues(alpha: 0.5)),
                                    ),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Icon(
                                              seg.isDone
                                                  ? Icons.check_circle
                                                  : (seg.isCurrent ? Icons.play_arrow : Icons.radio_button_unchecked),
                                              size: 12,
                                              color: color,
                                            ),
                                            const SizedBox(width: 4),
                                            Expanded(
                                              child: Text(
                                                seg.badgeLabel,
                                                style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: color),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          CabinMissionSegments.formatGeofenceLabel(seg.destino),
                                          style: const TextStyle(fontSize: 11, color: Colors.white, fontWeight: FontWeight.w600),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              ),
                            ),
                            if (i < missionSegments.length - 1)
                              const Padding(
                                padding: EdgeInsets.symmetric(horizontal: 4.0),
                                child: Icon(Icons.arrow_forward_ios, size: 10, color: Colors.white24),
                              ),
                          ],
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),

            // ── MONITOREO DE RUTA EN VIVO (Alertas de Romanas, Restricciones y Peajes) ──
            Builder(
              builder: (ctx) {
                final monitorState = ref.watch(routeMonitorStreamProvider(targetPlate)).value ?? RouteMonitorState();
                if (monitorState.activeAlerts.isEmpty && monitorState.passedTolls.isEmpty) {
                  return const SizedBox.shrink();
                }

                return Column(
                  children: [
                    // Alertas activas prioritarias (Romanas o Restricciones Horarias)
                    ...monitorState.activeAlerts.take(2).map((alert) {
                      final isRomana = alert.tipo == TipoPuntoInfraestructura.romana;
                      final isRestriccion = alert.tipo == TipoPuntoInfraestructura.restriccion;
                      final alertColor = isRomana ? Colors.amberAccent : (isRestriccion ? Colors.redAccent : Colors.cyanAccent);

                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: alertColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: alertColor.withValues(alpha: 0.6), width: 1.2),
                        ),
                        child: Row(
                          children: [
                            Icon(isRomana ? Icons.balance : (isRestriccion ? Icons.block : Icons.toll), color: alertColor, size: 20),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(alert.title, style: TextStyle(color: alertColor, fontWeight: FontWeight.bold, fontSize: 12)),
                                  Text(alert.message, style: const TextStyle(color: Colors.white70, fontSize: 11)),
                                ],
                              ),
                            ),
                          ],
                        ),
                      );
                    }),

                    // Acumulador de peajes detectados en vivo en ruta
                    if (monitorState.passedTolls.isNotEmpty)
                      Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: Colors.teal.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.tealAccent.withValues(alpha: 0.4)),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.toll_outlined, color: Colors.tealAccent, size: 16),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Peajes cruzados: ${monitorState.passedTolls.length} • Estimado: \$${monitorState.estimatedTollsTotal.toInt()}',
                                style: const TextStyle(color: Colors.tealAccent, fontWeight: FontWeight.bold, fontSize: 11.5),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                );
              },
            ),

            // Telemetría GPS en vivo / Geocerca detectada (Píldora compacta con punto pulsante)
            gpsUnitAsync.when(
              data: (unit) {
                if (unit == null) {
                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0xFF13161D),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _PulsingStatusDot(color: Colors.white54),
                        SizedBox(width: 6),
                        Text('Sincronizando con ModoGPS...', style: TextStyle(color: Colors.white54, fontSize: 11)),
                      ],
                    ),
                  );
                }

                final inGeofence = unit.currentGeofence != null && unit.currentGeofence!.isNotEmpty;
                final readableGeofence = inGeofence
                    ? CabinMissionSegments.formatGeofenceLabel(unit.currentGeofence!)
                    : '';
                final isIdle = unit.isRalenti;

                final Color pillColor;
                final String? geofencePart;
                final String engineStatusPart;
                if (isIdle) {
                  pillColor = Colors.amberAccent;
                  geofencePart = inGeofence ? 'En $readableGeofence' : null;
                  engineStatusPart = inGeofence
                      ? 'Motor en Ralentí'
                      : 'Motor Encendido Detenido • Ralentí (0 km/h)';
                } else if (inGeofence) {
                  pillColor = Colors.greenAccent;
                  geofencePart = 'En $readableGeofence';
                  engineStatusPart = unit.isEngineOff ? 'Motor Apagado' : 'Motor Encendido';
                } else {
                  pillColor = const Color(0xFF93C5FD);
                  geofencePart = null;
                  engineStatusPart = unit.speed > 2.0
                      ? 'GPS Conectado • En Ruta (${unit.speed.toStringAsFixed(0)} km/h)'
                      : 'GPS Conectado • Detenido (Motor Apagado)';
                }

                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: pillColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: pillColor.withValues(alpha: 0.35), width: 0.9),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _PulsingStatusDot(color: pillColor),
                      const SizedBox(width: 8),
                      if (geofencePart != null) ...[
                        Expanded(
                          child: Text(
                            geofencePart,
                            style: TextStyle(color: pillColor, fontSize: 11.5, fontWeight: FontWeight.bold),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '• $engineStatusPart',
                          style: TextStyle(color: pillColor, fontSize: 11.5, fontWeight: FontWeight.w700),
                          maxLines: 1,
                          softWrap: false,
                        ),
                      ] else
                        Flexible(
                          child: Text(
                            engineStatusPart,
                            style: TextStyle(color: pillColor, fontSize: 11.5, fontWeight: FontWeight.bold),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                  ),
                );
              },
              loading: () => const SizedBox.shrink(),
              error: (_, _) => const SizedBox.shrink(),
            ),
            const SizedBox(height: 10),

            // Trazado de Ruta Completa: Origen ➔ Cliente/Planta ➔ Puerto/Depósito
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.black26,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white10),
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      const Icon(Icons.radio_button_checked, size: 14, color: Colors.greenAccent),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          trip.origin,
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.white),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(left: 6.5, top: 2, bottom: 2),
                    child: Row(
                      children: [
                        Container(width: 1.5, height: 16, color: Colors.white24),
                        const SizedBox(width: 14),
                        const Icon(Icons.business_outlined, size: 12, color: Colors.cyanAccent),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            'Carga: ${trip.client}',
                            style: const TextStyle(color: Colors.cyanAccent, fontSize: 11.5, fontWeight: FontWeight.bold),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (trip.paradasIntermedias != null && trip.paradasIntermedias!.isNotEmpty)
                    for (final stop in trip.paradasIntermedias!)
                      Padding(
                        padding: const EdgeInsets.only(left: 6.5, top: 2, bottom: 2),
                        child: Row(
                          children: [
                            Container(width: 1.5, height: 16, color: Colors.white24),
                            const SizedBox(width: 14),
                            const Icon(Icons.alt_route, size: 12, color: Colors.amberAccent),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                'Parada: $stop',
                                style: const TextStyle(color: Colors.amberAccent, fontSize: 11),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                  Row(
                    children: [
                      const Icon(Icons.location_on, size: 14, color: Colors.redAccent),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          trip.puntoDescarga ?? trip.destination,
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.white),
                          maxLines: 2,
                          softWrap: true,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),

            // Hito Operativo Actual y Avance Rápido (1 solo toque)
            Builder(
              builder: (context) {
                final currentMilestone = TripMilestone.fromRaw(trip.hitoActual);
                final normalizedHito = currentMilestone.label;
                final isInitialStage = currentMilestone == TripMilestone.asignado ||
                    currentMilestone == TripMilestone.enRutaOrigen;
                final gpsUnitNow = gpsUnitAsync.value;
                final alreadyInsideLoadingPlant = isInitialStage &&
                    CabinMissionSegments.geofenceMatchesTarget(gpsUnitNow?.currentGeofence, trip.client);
                final effectiveNextHito = alreadyInsideLoadingPlant
                    ? TripMilestone.enFaenaCarga.persistedValue
                    : nextHito;

                return Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.04),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.flag_rounded, size: 15, color: Colors.amber),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Hito: $normalizedHito',
                              style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (trip.hitos != null && trip.hitos!.isNotEmpty)
                            Text('${trip.hitos!.length} reg.', style: const TextStyle(color: Colors.white38, fontSize: 10)),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFFF59E0B),
                                foregroundColor: Colors.black,
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                elevation: 0,
                              ),
                              onPressed: () async {
                                final liveTrip = ref.read(activeTripProvider(trip.id)) ?? trip;
                                if (liveTrip.requiereConfirmacionCambio) {
                                  _showPendingChangeBlockedSnack(context, liveTrip);
                                  return;
                                }
                                final dynamicNext = alreadyInsideLoadingPlant
                                    ? TripMilestone.enFaenaCarga.persistedValue
                                    : _getNextHito(liveTrip.hitoActual);
                                try {
                                  final repo = ref.read(tripRepositoryProvider);
                                  await repo.registrarHito(liveTrip.id, dynamicNext);
                                  if (context.mounted) {
                                    final queuedOffline = repo.lastWriteWasQueuedOffline;
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          queuedOffline
                                              ? 'Hito "$dynamicNext" guardado offline — se sincronizará al volver la señal'
                                              : '✓ Hito avanzado a: "$dynamicNext"',
                                          style: queuedOffline
                                              ? const TextStyle(color: Colors.black, fontWeight: FontWeight.bold)
                                              : null,
                                        ),
                                        duration: const Duration(seconds: 3),
                                        backgroundColor: queuedOffline
                                            ? const Color(0xFFF59E0B)
                                            : const Color(0xFF1E3A8A),
                                      ),
                                    );
                                  }
                                } catch (e) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(content: Text('No se pudo registrar el hito: $e'), backgroundColor: Colors.red),
                                    );
                                  }
                                }
                              },
                              icon: Icon(
                                alreadyInsideLoadingPlant
                                    ? Icons.location_on_rounded
                                    : Icons.fast_forward_rounded,
                                size: 15,
                              ),
                              label: Text(
                                alreadyInsideLoadingPlant
                                    ? 'Confirmar: ${TripMilestone.enFaenaCarga.label}'
                                    : 'Avanzar: $effectiveNextHito',
                                style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          IconButton(
                            style: IconButton.styleFrom(
                              backgroundColor: Colors.white.withValues(alpha: 0.08),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                              padding: const EdgeInsets.all(8),
                              minimumSize: const Size(36, 36),
                            ),
                            icon: const Icon(Icons.more_horiz, size: 18, color: Colors.white70),
                            tooltip: 'Ver lista completa de hitos',
                            onPressed: () {
                              if (trip.requiereConfirmacionCambio) {
                                _showPendingChangeBlockedSnack(context, trip);
                                return;
                              }
                              _showChangeHitoModal(context, ref, trip);
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        '🤖 ModoGPS detecta paradas automáticamente por satélite.',
                        style: TextStyle(color: Colors.white38, fontSize: 9.5),
                      ),
                    ],
                  ),
                );
              },
            ),
            const SizedBox(height: 12),

            // Botones de Acción: FINALIZAR VIAJE + Trazado GPS
            SizedBox(
              height: 48,
              child: Row(
                children: [
                  Expanded(
                    child: Builder(
                      builder: (context) {
                        final isAtDestination =
                            TripMilestone.fromRaw(trip.hitoActual).shouldHighlightFinish;
                        return Container(
                          height: 48,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            color: isAtDestination ? null : const Color(0xFF161B22),
                            gradient: isAtDestination
                                ? const LinearGradient(
                                    colors: [Color(0xFFFFFFFF), Color(0xFFE2E8F0)],
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                  )
                                : null,
                            border: isAtDestination
                                ? null
                                : Border.all(color: Colors.white.withValues(alpha: 0.16)),
                            boxShadow: isAtDestination
                                ? [
                                    BoxShadow(
                                      color: Colors.white.withValues(alpha: 0.14),
                                      blurRadius: 10,
                                      offset: const Offset(0, 3),
                                    ),
                                  ]
                                : null,
                          ),
                          child: ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.transparent,
                              shadowColor: Colors.transparent,
                              foregroundColor: isAtDestination ? Colors.black : Colors.white70,
                              minimumSize: const Size.fromHeight(48),
                              padding: const EdgeInsets.symmetric(horizontal: 6),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                              elevation: 0,
                            ),
                            onPressed: () {
                              if (trip.requiereConfirmacionCambio) {
                                _showPendingChangeBlockedSnack(context, trip);
                                return;
                              }
                              _showEndTripDialog(context, ref, trip, targetPlate);
                            },
                            icon: Icon(
                              Icons.check_circle,
                              color: isAtDestination ? Colors.black : Colors.white70,
                              size: 16,
                            ),
                            label: const Text(
                              'Finalizar',
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.amberAccent,
                        side: BorderSide(color: Colors.amberAccent.withValues(alpha: 0.45)),
                        minimumSize: const Size.fromHeight(48),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: () {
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
                              destinationName: CabinMissionSegments.resolveFinalDestination(
                                destination: trip.destination,
                                puntoDescarga: trip.puntoDescarga,
                              ),
                              waypoints: (trip.paradasIntermedias ?? const <String>[])
                                  .map((s) => s.trim())
                                  .where((s) => s.isNotEmpty)
                                  .map((s) => CabinWaypoint(name: s))
                                  .toList(),
                              initialStatusLabel: CabinMissionSegments.normalizeHitoLabel(trip.hitoActual),
                              onAdvanceMilestone: () async {
                                final liveTrip = ref.read(activeTripProvider(trip.id)) ?? trip;
                                final dynamicNext = _getNextHito(liveTrip.hitoActual);
                                final gpsUnit = ref.read(singleVehicleGpsProvider(targetPlate)).value;
                                await ref.read(tripRepositoryProvider).registrarHito(
                                      liveTrip.id,
                                      dynamicNext,
                                      currentOdometerKm: gpsUnit?.hardwareMileageKm,
                                      currentLat: gpsUnit?.position.latitude,
                                      currentLng: gpsUnit?.position.longitude,
                                    );
                              },
                            ),
                          ),
                        );
                      },
                      icon: const Icon(Icons.navigation_outlined, size: 16),
                      label: const Text(
                        'Navegar',
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.lightBlueAccent,
                        side: BorderSide(color: Colors.blueAccent.withValues(alpha: 0.4)),
                        minimumSize: const Size.fromHeight(48),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: () => _showTripGpsComparisonDialog(context, ref, trip, targetPlate),
                      icon: const Icon(Icons.satellite_alt_outlined, size: 16),
                      label: const Text(
                        'GPS',
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
    );
  }

  Widget _buildCompletedTripCard(BuildContext context, WidgetRef ref, TripModel trip, String targetPlate) {
    return GlassContainer(
      margin: const EdgeInsets.only(bottom: 12),
      borderRadius: BorderRadius.circular(14),
      backgroundColor: const Color(0xFF13161D),
      backgroundOpacity: 0.96,
      padding: const EdgeInsets.all(14.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                trip.isRetiroAnticipado
                    ? 'RETIRO ANTICIPADO'
                    : (trip.isMantenimiento ? 'MANTENIMIENTO' : 'VIAJE COMPLETADO'),
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: trip.isRetiroAnticipado
                      ? AppColors.primary
                      : (trip.isMantenimiento ? AppColors.info : AppColors.textSecondary),
                  fontSize: 12,
                  letterSpacing: 0.5,
                ),
              ),
              Row(
                children: [
                  if (!trip.isOperativo)
                    Container(
                      margin: const EdgeInsets.only(right: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.white10,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Text('SIN GANANCIAS', style: TextStyle(color: AppColors.textMuted, fontSize: 9, fontWeight: FontWeight.bold)),
                    ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: AppColors.success.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.success.withValues(alpha: 0.3), width: 0.8),
                    ),
                    child: Text(
                      trip.status,
                      style: const TextStyle(color: AppColors.success, fontSize: 11, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ],
          ),
          const Divider(height: 16, color: Colors.white12),
          _buildRouteRow(Icons.my_location, 'Origen', trip.origin),
          const SizedBox(height: 8),
          _buildRouteRow(Icons.location_on, 'Destino', trip.destination),
          const SizedBox(height: 10),
          Row(
            children: [
              const Icon(Icons.inventory_2, size: 14, color: AppColors.textMuted),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  trip.containerNumber != null && trip.containerNumber!.isNotEmpty
                      ? trip.containerNumber!
                      : (trip.guideNumber != null && trip.guideNumber!.isNotEmpty
                          ? 'Guía: ${trip.guideNumber}'
                          : 'Carga Suelta'),
                  style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (trip.totalKm != null) ...[
                const Icon(Icons.route_rounded, size: 14, color: AppColors.primary),
                const SizedBox(width: 4),
                Text(
                  '${trip.totalKm!.toStringAsFixed(1)} KM',
                  style: const TextStyle(
                    color: AppColors.primary,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    fontFeatures: [FontFeature.tabularFigures()],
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
                  foregroundColor: AppColors.textSecondary,
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.15)),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                ),
                onPressed: () => _showEditTripDriverDialog(context, ref, trip),
                icon: const Icon(Icons.edit, size: 15),
                label: const Text('EDITAR KM / GUÍA', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
              ),
            ),
          ] else ...[
            const SizedBox(height: 8),
            Row(
              children: [
                const Icon(Icons.lock_outline, size: 13, color: Colors.amber),
                const SizedBox(width: 6),
                Text(
                  'Edición KM/Guía bloqueada (${trip.status})',
                  style: const TextStyle(color: Colors.amber, fontSize: 11, fontWeight: FontWeight.w600),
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
      backgroundColor: const Color(0xFF1E222B),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2)),
                    ),
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    'Hito Operativo de Ruta',
                    style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 4),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.blueAccent.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.blueAccent.withValues(alpha: 0.3)),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.info_outline, size: 14, color: Colors.lightBlueAccent),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'ModoGPS detecta paradas y geocercas satelitalmente sin necesidad de ingreso manual.',
                            style: TextStyle(color: Colors.lightBlueAccent, fontSize: 10.5),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    'ETAPAS PRINCIPALES (RECOMENDADO):',
                    style: TextStyle(color: Colors.white60, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 0.5),
                  ),
                  const SizedBox(height: 6),
                  ...macroHitos.map((item) {
                    final milestone = item['milestone'] as TripMilestone;
                    final isSelected = currentMilestone == milestone;
                    return ListTile(
                      dense: true,
                      leading: Icon(item['icon'] as IconData, color: isSelected ? Colors.greenAccent : Colors.white70),
                      title: Text(
                        item['nombre'] as String,
                        style: TextStyle(
                          color: isSelected ? Colors.greenAccent : Colors.white,
                          fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                          fontSize: 13,
                        ),
                      ),
                      subtitle: Text(
                        item['desc'] as String,
                        style: const TextStyle(color: Colors.white38, fontSize: 10),
                      ),
                      trailing: isSelected ? const Icon(Icons.check_circle, color: Colors.greenAccent, size: 18) : null,
                      onTap: () async {
                        Navigator.pop(ctx);
                        try {
                          final repo = ref.read(tripRepositoryProvider);
                          await repo.registrarHito(trip.id, milestone.persistedValue);
                          if (context.mounted && repo.lastWriteWasQueuedOffline) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  TripRepository.offlineSavedNotice,
                                  style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
                                ),
                                backgroundColor: Color(0xFFF59E0B),
                              ),
                            );
                          }
                        } catch (_) {}
                      },
                    );
                  }),
                  const Divider(color: Colors.white12, height: 20),
                  const Text(
                    'HITOS ESPECÍFICOS DE PUERTO / FAENA:',
                    style: TextStyle(color: Colors.white38, fontSize: 10, fontWeight: FontWeight.bold, letterSpacing: 0.5),
                  ),
                  const SizedBox(height: 4),
                  ...hitosDetallados.map((item) {
                    final milestone = item['milestone'] as TripMilestone;
                    final isSelected = currentMilestone == milestone;
                    return ListTile(
                      dense: true,
                      leading: Icon(item['icon'] as IconData, size: 18, color: isSelected ? Colors.amber : Colors.white60),
                      title: Text(
                        item['nombre'] as String,
                        style: TextStyle(color: isSelected ? Colors.amber : Colors.white70, fontSize: 12),
                      ),
                      trailing: isSelected ? const Icon(Icons.check_circle, color: Colors.amber, size: 16) : null,
                      onTap: () async {
                        Navigator.pop(ctx);
                        try {
                          final repo = ref.read(tripRepositoryProvider);
                          await repo.registrarHito(trip.id, milestone.persistedValue);
                          if (context.mounted && repo.lastWriteWasQueuedOffline) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  TripRepository.offlineSavedNotice,
                                  style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
                                ),
                                backgroundColor: Color(0xFFF59E0B),
                              ),
                            );
                          }
                        } catch (_) {}
                      },
                    );
                  }),
                  const Divider(color: Colors.white12, height: 24),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF13161C),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.blueAccent.withValues(alpha: 0.3)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Row(
                          children: [
                            Icon(Icons.alt_route, size: 16, color: Colors.blueAccent),
                            SizedBox(width: 8),
                            Text(
                              'Gestión de Ruta en Curso',
                              style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          '¿Hubo un cambio de planes o desvío imprevisto? Puedes agregar una parada intermedia y la misión satelital se reestructurará en tiempo real.',
                          style: TextStyle(color: Colors.white60, fontSize: 11),
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF2563EB),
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
              return AlertDialog(
                backgroundColor: const Color(0xFF1E222B),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                title: const Row(
                  children: [
                    Icon(Icons.alt_route, color: Colors.blueAccent),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Agregar Parada Intermedia',
                        style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
                content: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Ingresa el punto o faena que visitarás antes de llegar al destino final. La misión satelital actualizará los tramos.',
                        style: TextStyle(color: Colors.white70, fontSize: 12),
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
                            style: const TextStyle(color: Colors.white),
                            onChanged: (val) {
                              if (stopCtrl.text != val) {
                                stopCtrl.value = innerCtrl.value;
                              }
                            },
                            decoration: InputDecoration(
                              labelText: 'Punto / Planta / Romana',
                              labelStyle: const TextStyle(color: Colors.white60),
                              hintText: 'Ej: FORSAC, ORIZON, BASE...',
                              hintStyle: const TextStyle(color: Colors.white24),
                              filled: true,
                              fillColor: const Color(0xFF13161C),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: BorderSide.none,
                              ),
                              prefixIcon: const Icon(Icons.add_location, color: Colors.blueAccent),
                            ),
                          );
                        },
                      ),
                    if (trip.paradasIntermedias != null && trip.paradasIntermedias!.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      const Text(
                        'Paradas actuales ya registradas:',
                        style: TextStyle(color: Colors.white38, fontSize: 10, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 4),
                      ...trip.paradasIntermedias!.map(
                        (p) => Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2.0),
                          child: Row(
                            children: [
                              const Icon(Icons.check, size: 12, color: Colors.greenAccent),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text(p, style: const TextStyle(color: Colors.white60, fontSize: 11)),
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
                  child: const Text('CANCELAR', style: TextStyle(color: Colors.white60)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF2563EB),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  onPressed: isSaving
                      ? null
                      : () async {
                          final stopText = stopCtrl.text.trim();
                          if (stopText.isEmpty) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Por favor escribe o selecciona un punto'),
                                backgroundColor: Colors.orange,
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
                                  backgroundColor: const Color(0xFF2E7D32),
                                ),
                              );
                            }
                          } catch (e) {
                            if (dialogCtx.mounted) setDialogState(() => isSaving = false);
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red),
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
    final startTime = trip.startDate;
    final endTime = trip.endDate ?? DateTime.now();
    final timeFmt = DateFormat('HH:mm');

    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF161B22),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.blueAccent.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.satellite_alt, color: Colors.blueAccent, size: 20),
            ),
            const SizedBox(width: 12),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Comparativa GPS de Tramo', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
                  Text('Cruce exacto fecha y hora con ModoGPS', style: TextStyle(color: Colors.white54, fontSize: 11)),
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
          ),
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const SizedBox(
                height: 180,
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(color: Colors.blueAccent),
                      SizedBox(height: 16),
                      Text('Consultando recorrido exacto en ModoGPS...', style: TextStyle(color: Colors.white70, fontSize: 12)),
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
                      const Icon(Icons.info_outline, color: Colors.orangeAccent, size: 36),
                      const SizedBox(height: 10),
                      Text(
                        'No se encontraron puntos GPS para este rango horario (${timeFmt.format(startTime)} - ${timeFmt.format(endTime)}).',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white70, fontSize: 12),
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
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.black38,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.access_time, size: 16, color: Colors.blueAccent),
                        const SizedBox(width: 8),
                        Text(
                          '${timeFmt.format(startTime)} ➔ ${timeFmt.format(endTime)}',
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
                        ),
                        const Spacer(),
                        Text('Placa: ${hTrip.plate}', style: const TextStyle(color: Colors.white60, fontSize: 12)),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  Row(
                    children: [
                      Expanded(
                        child: _buildMetricTile(
                          'KM GPS',
                          '${hTrip.totalDistanceKm.toStringAsFixed(1)} KM',
                          Icons.straighten,
                          Colors.greenAccent,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _buildMetricTile(
                          'KM Registrados',
                          trip.totalKm != null ? '${trip.totalKm!.toStringAsFixed(1)} KM' : 'Sin reg.',
                          Icons.route,
                          Colors.purpleAccent,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: _buildMetricTile(
                          'Vel. Promedio',
                          '${hTrip.avgSpeed.toStringAsFixed(0)} km/h',
                          Icons.speed,
                          Colors.blueAccent,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _buildMetricTile(
                          'Vel. Máxima',
                          '${hTrip.maxSpeed.toStringAsFixed(0)} km/h',
                          Icons.trending_up,
                          Colors.orangeAccent,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  const Text(
                    'Hitos y Geocercas Detectadas:',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  if (hTrip.stays.isEmpty)
                    const Text('No se registraron paradas dentro de geocercas en este intervalo.', style: TextStyle(color: Colors.white38, fontSize: 11))
                  else
                    ...hTrip.stays.map((stay) => Padding(
                      padding: const EdgeInsets.only(bottom: 6.0),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.white12),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.location_on, size: 14, color: Colors.greenAccent),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(stay.geofenceName, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12)),
                            ),
                            Text(
                              '${timeFmt.format(stay.entryTime)} - ${timeFmt.format(stay.exitTime)} (${stay.durationMinutes}m)',
                              style: const TextStyle(color: Colors.white60, fontSize: 11),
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
            child: const Text('Cerrar', style: TextStyle(color: Colors.white70)),
          ),
        ],
      ),
    );
  }

  Widget _buildMetricTile(String label, String value, IconData icon, Color color) {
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
                Text(label, style: const TextStyle(color: Colors.white60, fontSize: 10)),
                Text(value, style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 12)),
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
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF1E1E1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Editar Kilometraje / Guía', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white)),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${trip.origin} → ${trip.destination}', style: const TextStyle(color: Colors.grey, fontSize: 13)),
              if (trip.origenRegistro == 'web_despacho') ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppColors.primary.withValues(alpha: 0.35)),
                  ),
                  child: const Text(
                    'Servicio gestionado por Despacho Central: ruta, cliente y tarifa están bloqueados en cabina.',
                    style: TextStyle(color: AppColors.primary, fontSize: 11.5),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              TextFormField(
                controller: guideCtrl,
                keyboardType: TextInputType.text,
                style: const TextStyle(color: Colors.white),
                decoration: InputDecoration(
                  labelText: 'Nº Guía de Despacho',
                  filled: true,
                  fillColor: Colors.black26,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: kmCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                style: const TextStyle(color: Colors.white),
                decoration: InputDecoration(
                  labelText: 'Kilómetros aprox. recorridos',
                  suffixText: 'KM',
                  suffixStyle: const TextStyle(color: Colors.white70),
                  filled: true,
                  fillColor: Colors.black26,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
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
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFFFFFFF), foregroundColor: Colors.black),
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
                    SnackBar(content: Text('No se pudo actualizar: $e'), backgroundColor: Colors.redAccent),
                  );
                }
                return;
              }

              if (ctx.mounted) Navigator.pop(ctx);

              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('✓ Kilometraje actualizado a ${parsedKm.toStringAsFixed(1)} KM'),
                    backgroundColor: Colors.green,
                  ),
                );
              }
            },
            child: const Text('GUARDAR', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    } finally {
      guideCtrl.dispose();
      kmCtrl.dispose();
    }
  }

  Future<void> _showExportContainerGuideDialog(
    BuildContext context,
    WidgetRef ref,
    TripModel trip,
  ) async {
    final containerCtrl = TextEditingController(text: trip.containerNumber ?? '');
    final guideCtrl = TextEditingController(text: trip.guideNumber ?? '');
    final formKey = GlobalKey<FormState>();

    try {
      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF161A22),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.inventory_2_outlined, color: AppColors.primary),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Contenedor y Guía (Exportación)',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15.5),
              ),
            ),
          ],
        ),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFormField(
                controller: containerCtrl,
                textCapitalization: TextCapitalization.characters,
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                decoration: InputDecoration(
                  labelText: 'N° Contenedor (ISO 6346)',
                  hintText: 'Ej: MSKU8492014',
                  labelStyle: const TextStyle(color: Colors.white70),
                  hintStyle: const TextStyle(color: Colors.white38),
                  filled: true,
                  fillColor: Colors.black26,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                ),
                validator: SmartUnitSelectorLogic.validateExportContainer,
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: guideCtrl,
                keyboardType: TextInputType.text,
                style: const TextStyle(color: Colors.white),
                decoration: InputDecoration(
                  labelText: 'N° Guía de Despacho',
                  hintText: 'Ej: 145890',
                  labelStyle: const TextStyle(color: Colors.white70),
                  hintStyle: const TextStyle(color: Colors.white38),
                  filled: true,
                  fillColor: Colors.black26,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                ),
                validator: (val) => (val == null || val.trim().isEmpty) ? 'Ingresa el N° de Guía' : null,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar', style: TextStyle(color: Colors.white60)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.black,
            ),
            onPressed: () async {
              if (!formKey.currentState!.validate()) return;
              final formatted = ContainerValidator.format(containerCtrl.text);
              await ref.read(tripRepositoryProvider).actualizarContenedorYGuiaExportacion(
                tripId: trip.id,
                containerNumber: formatted,
                guideNumber: guideCtrl.text.trim(),
              );
              if (ctx.mounted) Navigator.pop(ctx);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('✓ Contenedor $formatted y guía guardados'),
                    backgroundColor: Colors.green,
                  ),
                );
              }
            },
            child: const Text('GUARDAR', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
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
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF161A22),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Row(
            children: [
              Icon(Icons.lock_clock_outlined, color: AppColors.primary),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Jornada cerrada',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16),
                ),
              ),
            ],
          ),
          content: const Text(
            'Jornada cerrada: debes iniciar tu jornada laboral antes de registrar combustible, peajes o gastos operativos (incluso si vas a cargar petróleo).',
            style: TextStyle(color: Colors.white70, fontSize: 13.5, height: 1.4),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancelar', style: TextStyle(color: Colors.white60)),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.black,
              ),
              onPressed: () {
                Navigator.pop(ctx);
                _showSmartStartShiftSheet(context, ref);
              },
              icon: const Icon(Icons.play_arrow_rounded, size: 18),
              label: const Text('Iniciar Jornada', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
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
        const SnackBar(content: Text('No se pudo cargar tu perfil de empresa.'), backgroundColor: Colors.red),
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
      backgroundColor: const Color(0xFF13161D),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => ConstrainedBox(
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
                            color: Colors.white24,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      const Text(
                        'Iniciar Jornada Laboral',
                        style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 3),
                      const Text(
                        'Confirma el tractocamión real asignado hoy y tu odómetro inicial.',
                        style: TextStyle(color: Colors.white60, fontSize: 12.5),
                      ),
                      if (tripToActivate != null) ...[
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: AppColors.primary.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: AppColors.primary.withValues(alpha: 0.45)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'SERVICIO A ACTIVAR · ${_formatTipoOperacionLabel(tripToActivate.tipoOperacion).toUpperCase()}',
                                style: const TextStyle(
                                  color: AppColors.primary,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.5,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                tripToActivate.displayRoute3Steps,
                                style: const TextStyle(
                                  color: Colors.white,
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
                                    style: const TextStyle(color: Colors.white70, fontSize: 11),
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
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                          decoration: InputDecoration(
                            labelText: 'Odómetro Inicial (KM)',
                            labelStyle: const TextStyle(color: Colors.white70),
                            filled: true,
                            fillColor: const Color(0xFF161A22),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
                            ),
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
                // Pie fijo con SafeArea y botón destacado despejado de la barra Android
                SafeArea(
                  top: false,
                  child: Container(
                    padding: EdgeInsets.fromLTRB(
                      20,
                      12,
                      20,
                      MediaQuery.of(ctx).viewInsets.bottom + 20,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF13161D),
                      border: Border(
                        top: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
                      ),
                    ),
                    child: SizedBox(
                      width: double.infinity,
                      height: 54,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFFF59E0B),
                          foregroundColor: const Color(0xFF090A0D),
                          disabledBackgroundColor: Colors.white12,
                          disabledForegroundColor: Colors.white38,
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
                                    // Si el viaje ya fue Cancelado o activado desde Web, aborta sin dejar jornada huérfana ni vehículo ocupado.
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
                                        const SnackBar(
                                          content: Text(
                                            'Jornada iniciada offline — se sincronizará al volver la señal',
                                            style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
                                          ),
                                          backgroundColor: Color(0xFFF59E0B),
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
                                          style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w600),
                                        ),
                                        backgroundColor: const Color(0xFFF59E0B),
                                      ),
                                    );
                                  }
                                } catch (e) {
                                  if (ctx.mounted) {
                                    ScaffoldMessenger.of(ctx).showSnackBar(
                                      SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red),
                                    );
                                  }
                                } finally {
                                  if (ctx.mounted) setModalState(() => saving = false);
                                }
                              },
                        icon: saving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black),
                              )
                            : const Icon(Icons.play_arrow_rounded, size: 22),
                        label: Text(
                          selectedTractor == null ? 'SELECCIONA UNA UNIDAD' : 'INICIAR JORNADA',
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.8,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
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

  Widget _buildRouteRow(IconData icon, String label, String value) {
    return Row(
      children: [
        Icon(icon, size: 16, color: AppColors.primary),
        const SizedBox(width: 8),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: const TextStyle(fontSize: 10, color: AppColors.textMuted, fontWeight: FontWeight.w600)),
            Text(value, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.textPrimary)),
          ],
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

