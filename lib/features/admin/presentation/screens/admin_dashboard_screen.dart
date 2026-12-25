import 'dart:async';
import '../widgets/fleet_announcements_admin_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/driver_efficiency_matrix_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/features/admin/presentation/widgets/kpi_dashboard_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/monthly_reports_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/viaticos_admin_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/flota_admin_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/ziyu_conciliation_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/liquidaciones_admin_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/remuneraciones_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/cxp_flujo_caja_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/analytics_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/conductores_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/config_admin_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/control_tower_view.dart';
import 'package:bitacora/features/admin/presentation/views/dispatch_central_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/mantenimiento_admin_view.dart';
import 'package:bitacora/features/admin/presentation/widgets/fuel_performance_view.dart';
import 'package:bitacora/features/admin/presentation/screens/cotizador_screen.dart';
import 'package:bitacora/features/admin/presentation/widgets/clientes_tarifario_view.dart';
import 'package:bitacora/features/admin/data/repositories/admin_repository.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/admin/domain/services/cierre_mensual_service.dart';
import 'package:intl/intl.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:bitacora/core/auth/admin_cabin_access_policy.dart';
import 'package:bitacora/core/constants/app_branding.dart';
import 'package:bitacora/core/theme/app_theme.dart';

class AdminDashboardScreen extends ConsumerStatefulWidget {
  const AdminDashboardScreen({super.key});

  @override
  ConsumerState<AdminDashboardScreen> createState() => _AdminDashboardScreenState();
}

class _AdminDashboardScreenState extends ConsumerState<AdminDashboardScreen> {
  int _selectedIndex = 0;
  bool _railExpanded = false;
  String? _cierreCheckedEmpresaId;
  bool _anchorDialogVisible = false;
  bool _runningStartupRecalc = false;
  String? _appVersionLabel;
  StreamSubscription<CierreRecalcStatus>? _cierreStatusSub;
  final ScrollController _sidebarScrollController = ScrollController();
  final ScrollController _drawerScrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _cierreStatusSub = CierreMensualService.statusStream.listen((event) {
      if (!mounted) return;
      final user = ref.read(currentUserProfileProvider).value;
      if (user == null || event.idEmpresa != user.idEmpresa) return;

      if (!event.success) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              event.lockBusy
                  ? 'Recálculo de cierres en espera: otro dispositivo está actualizando el período. Se reintentará automáticamente.'
                  : 'Error recalculando cierres mensuales: ${event.error ?? "Error desconocido"}',
            ),
            backgroundColor: Colors.orange.shade800,
          ),
        );
        return;
      }

      if (event.updatedCount > 0 && !_runningStartupRecalc) {
        ref.invalidate(financialSummaryProvider);
        ref.invalidate(trendProvider);
        ref.invalidate(unclosedCarryoverProvider);
        ref.invalidate(threeMonthsWindowProvider);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '✓ Cierres mensuales actualizados (${event.updatedCount} mes(es)).',
            ),
            backgroundColor: Colors.green,
          ),
        );
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(activeAdminTabIndexProvider.notifier).setTab(_selectedIndex);
      _runCierreStartupFlow();
    });
    unawaited(_loadAppVersion());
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
      // Mantiene pie de página limpio sin versión si PackageInfo no está disponible en entorno de test.
    }
  }

  @override
  void dispose() {
    _cierreStatusSub?.cancel();
    _sidebarScrollController.dispose();
    _drawerScrollController.dispose();
    super.dispose();
  }

  Future<void> _runCierreStartupFlow() async {
    if (!mounted) return;
    final user = ref.read(currentUserProfileProvider).value;
    if (user == null || user.idEmpresa.isEmpty) return;
    if (_cierreCheckedEmpresaId == user.idEmpresa) return;
    _cierreCheckedEmpresaId = user.idEmpresa;

    final service = ref.read(cierreMensualServiceProvider);
    try {
      _runningStartupRecalc = true;
      final retried = await service.processPendingRecalculation(user.idEmpresa);
      _runningStartupRecalc = false;
      if (retried > 0 && mounted) {
        AdminCacheSyncBus.notify(
          idEmpresa: user.idEmpresa,
          topics: const {AdminCacheTopic.cierres},
        );
        ref.invalidate(financialSummaryProvider);
        ref.invalidate(trendProvider);
        ref.invalidate(unclosedCarryoverProvider);
        ref.invalidate(threeMonthsWindowProvider);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('✓ Cierres mensuales recalculados ($retried mes(es) actualizados).'),
            backgroundColor: Colors.green,
          ),
        );
      }

      final bootstrap = await service.ensureBootstrapped(user.idEmpresa);
      if (bootstrap.needsAnchorPrompt && mounted && !_anchorDialogVisible) {
        await _showBlockingAnchorModal(user.idEmpresa, bootstrap.initialRemanente);
      } else if (bootstrap.migratedCount > 0 && mounted) {
        AdminCacheSyncBus.notify(
          idEmpresa: user.idEmpresa,
          topics: const {AdminCacheTopic.cierres},
        );
        ref.invalidate(financialSummaryProvider);
        ref.invalidate(trendProvider);
        ref.invalidate(unclosedCarryoverProvider);
        ref.invalidate(threeMonthsWindowProvider);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Aviso en cierres mensuales: $e'),
            backgroundColor: Colors.orange.shade800,
          ),
        );
      }
    }
  }

  Future<void> _showBlockingAnchorModal(String idEmpresa, double initialRemanente) async {
    _anchorDialogVisible = true;
    final fmtRemanente = NumberFormat.currency(locale: 'es_CL', symbol: '\$', decimalDigits: 0).format(initialRemanente);
    final controller = TextEditingController();
    String? errorMsg;
    bool isSubmitting = false;

    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => PopScope(
          canPop: false,
          child: StatefulBuilder(
            builder: (ctx, setDialogState) => AlertDialog(
              backgroundColor: context.palette.bgSurface,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              title: Row(
                children: [
                  Icon(Icons.lock_clock, color: Colors.orange),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Mes-Ancla del Remanente Inicial',
                      style: TextStyle(color: context.palette.textPrimary, fontSize: 17, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Tu empresa tiene un Remanente IVA Crédito Acumulado inicial de $fmtRemanente, pero aún no se ha indicado a qué mes (YYYY-MM) corresponde.',
                    style: TextStyle(color: context.palette.textSecondary, fontSize: 13),
                  ),
                  SizedBox(height: 10),
                  Text(
                    'Para blindar la contabilidad SII sin recalcular meses anteriores ni asumir fechas incorrectas, ingresa el mes-ancla exacto (ej: 2026-10).',
                    style: TextStyle(color: context.palette.textMuted, fontSize: 12),
                  ),
                  SizedBox(height: 16),
                  TextField(
                    controller: controller,
                    style: TextStyle(color: context.palette.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'Mes-Ancla (YYYY-MM) *',
                      hintText: 'Ej: 2026-10',
                      errorText: errorMsg,
                      filled: true,
                      fillColor: Colors.black26,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                ],
              ),
              actions: [
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.orange,
                    foregroundColor: Colors.black,
                  ),
                  onPressed: isSubmitting
                      ? null
                      : () async {
                          final raw = controller.text.trim();
                          if (!CierreMensualService.isValidMonthKey(raw)) {
                            setDialogState(() => errorMsg = 'Formato inválido. Usa YYYY-MM (ej: 2026-10).');
                            return;
                          }
                          setDialogState(() {
                            errorMsg = null;
                            isSubmitting = true;
                          });
                          try {
                            final res = await ref
                                .read(cierreMensualServiceProvider)
                                .ensureBootstrapped(idEmpresa, anchorMonthOverride: raw);
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              ref.invalidate(financialSummaryProvider);
                              ref.invalidate(trendProvider);
                              ref.invalidate(unclosedCarryoverProvider);
                              ref.invalidate(threeMonthsWindowProvider);
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    '✓ Cierres migrados desde $raw (${res.migratedCount} mes(es)).',
                                  ),
                                  backgroundColor: Colors.green,
                                ),
                              );
                            }
                          } catch (e) {
                            if (ctx.mounted) {
                              setDialogState(() {
                                isSubmitting = false;
                                errorMsg = 'Error al migrar: $e';
                              });
                            }
                          }
                        },
                  child: isSubmitting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black),
                        )
                      : const Text('Confirmar y Migrar', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            ),
          ),
        ),
      );
    } finally {
      controller.dispose();
      _anchorDialogVisible = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    // Mantener activo el monitor de visibilidad/inactividad Web mientras el panel esté montado.
    ref.watch(webIdleMonitorProvider);

    final userProfile = ref.watch(currentUserProfileProvider).value;
    if (userProfile != null &&
        userProfile.idEmpresa.isNotEmpty &&
        _cierreCheckedEmpresaId != userProfile.idEmpresa) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _runCierreStartupFlow());
    }

    // Badge acotado de pendientes para el ítem de viáticos (sin suscripción al historial completo)
    final pendientesCount = ref.watch(pendingViaticosCountProvider).value ?? 0;
    // Alertas de documentos de flota próximos a vencer (30 días)
    final vehiclesAsync = ref.watch(adminVehiclesProvider);
    final vehicles = vehiclesAsync.value ?? [];
    final expiringAlerts = vehicles
        .expand((v) => v.getExpiringDocuments(30).map((d) => (vehicle: v, doc: d)))
        .toList();

    const moduleTitles = [
      'Dashboard',
      'Despacho Central',
      'Torre de Control',
      'Avisos Masivos',
      'Clientes & Tarifario',
      'Cotizador',
      'Ziyu / Proformas',
      'Viáticos',
      'Flota',
      'Conductores',
      'Mantenimiento',
      'Liquidaciones',
      'Remuneraciones',
      'CxP & Flujo de Caja',
      'Rendimiento & Diésel',
      'Analítica',
      'Matriz Eficiencia',
      'Informes Mensuales',
      'Configuración',
    ];
    final currentTitle = moduleTitles[_selectedIndex.clamp(0, moduleTitles.length - 1)];
    final canSwitchToCabin = AdminCabinAccessPolicy.canSwitchBetweenCabinAndAdmin(userProfile);

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) =>
          ref.read(webIdleMonitorProvider.notifier).recordUserActivity(),
      onPointerSignal: (_) =>
          ref.read(webIdleMonitorProvider.notifier).recordUserActivity(),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final viewportWidth = constraints.maxWidth.isFinite && constraints.maxWidth > 0
              ? constraints.maxWidth
              : MediaQuery.sizeOf(context).width;
          final tier = AdminCabinAccessPolicy.resolveLayoutTier(viewportWidth);
          final isMobile = tier == AdminLayoutTier.mobile;
          final isNotebook = tier == AdminLayoutTier.notebook;

          return Scaffold(
            appBar: isMobile
                ? AppBar(
                    toolbarHeight: 50,
                    backgroundColor: context.palette.bgSidebar,
                    foregroundColor: context.palette.textPrimary,
                    surfaceTintColor: Colors.transparent,
                    elevation: 0,
                    bottom: PreferredSize(
                      preferredSize: const Size.fromHeight(1),
                      child: Divider(height: 1, color: context.palette.borderSubtle),
                    ),
                    title: Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: Image.asset(
                            AppBranding.iconAsset,
                            width: 24,
                            height: 24,
                            errorBuilder: (_, _, _) => Icon(
                              Icons.local_shipping,
                              size: 20,
                              color: context.palette.accentText,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            currentTitle,
                            style: TextStyle(
                              color: context.palette.textPrimary,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    actions: [
                      if (canSwitchToCabin)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: TextButton.icon(
                            key: const Key('admin_appbar_switch_to_cabin_btn'),
                            style: TextButton.styleFrom(
                              foregroundColor: context.palette.accentText,
                              backgroundColor: context.palette.accentSoft,
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
                            ),
                            onPressed: () => context.go('/driver'),
                            icon: const Icon(Icons.local_shipping_outlined, size: 15),
                            label: const Text(
                              'Cabina',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                    ],
                  )
                : null,
            drawer: isMobile
                ? Drawer(
                    backgroundColor: context.palette.bgSidebar,
                    child: SafeArea(
                      top: true,
                      bottom: true,
                      child: _buildSidebar(
                        pendientesCount,
                        isDrawer: true,
                        canSwitchToCabin: canSwitchToCabin,
                      ),
                    ),
                  )
                : null,
            body: SafeArea(
              top: !isMobile,
              bottom: true,
              child: Row(
                children: [
                  if (tier == AdminLayoutTier.desktop)
                    _buildSidebar(
                      pendientesCount,
                      canSwitchToCabin: canSwitchToCabin,
                    )
                  else if (isNotebook)
                    _buildNotebookRail(
                      pendientesCount,
                      canSwitchToCabin: canSwitchToCabin,
                    ),
                  Expanded(
                    child: Column(
                      children: [
                        if (expiringAlerts.isNotEmpty)
                          _FleetDocumentAlertBanner(
                            alerts: expiringAlerts,
                            compact: isMobile,
                          ),
                        Expanded(child: _buildMainContent()),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  List<(IconData, String, int)> _navItems(int pendientesCount) => [
        (Icons.dashboard_outlined, 'Dashboard', 0),
        (Icons.hub_outlined, 'Despacho Central', 0),
        (Icons.satellite_alt_outlined, 'Torre de Control', 0),
        (Icons.notifications_active_outlined, 'Avisos Masivos', 0),
        (Icons.business_center_outlined, 'Clientes & Tarifario', 0),
        (Icons.calculate_outlined, 'Cotizador', 0),
        (Icons.cloud_sync_outlined, 'Ziyu / Proformas', 0),
        (Icons.receipt_long_outlined, 'Viáticos', pendientesCount),
        (Icons.local_shipping_outlined, 'Flota', 0),
        (Icons.group_outlined, 'Conductores', 0),
        (Icons.build_circle_outlined, 'Mantenimiento', 0),
        (Icons.receipt_outlined, 'Liquidaciones', 0),
        (Icons.payments_outlined, 'Remuneraciones', 0),
        (Icons.account_balance_wallet_outlined, 'CxP & Flujo de Caja', 0),
        (Icons.local_gas_station, 'Rendimiento & Diésel', 0),
        (Icons.analytics_outlined, 'Analítica', 0),
        (Icons.leaderboard_outlined, 'Matriz Eficiencia', 0),
        (Icons.assessment_outlined, 'Informes Mensuales', 0),
        (Icons.settings_outlined, 'Configuración', 0),
      ];

  Widget _buildNotebookRail(
    int pendientesCount, {
    required bool canSwitchToCabin,
  }) {
    final items = _navItems(pendientesCount);
    return Container(
      decoration: BoxDecoration(
        color: context.palette.bgSidebar,
        border: Border(right: BorderSide(color: context.palette.borderSubtle)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          return SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: IntrinsicHeight(
                child: NavigationRail(
                  key: const Key('admin_notebook_navigation_rail'),
                  backgroundColor: context.palette.bgSidebar,
                  extended: _railExpanded,
                  minWidth: 68,
                  minExtendedWidth: 224,
                  selectedIndex: _selectedIndex.clamp(0, items.length - 1),
                  indicatorColor: context.palette.accentSoft,
                  selectedIconTheme: IconThemeData(color: context.palette.textPrimary, size: 20),
                  unselectedIconTheme: IconThemeData(color: context.palette.textSecondary, size: 20),
                  selectedLabelTextStyle: TextStyle(
                    color: context.palette.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.bold,
                  ),
                  unselectedLabelTextStyle: TextStyle(
                    color: context.palette.textSecondary,
                    fontSize: 12.5,
                  ),
                  onDestinationSelected: (index) {
                    setState(() => _selectedIndex = index);
                    ref.read(activeAdminTabIndexProvider.notifier).setTab(index);
                  },
                  leading: Padding(
                    padding: const EdgeInsets.only(top: 10, bottom: 8),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Image.asset(
                            AppBranding.iconAsset,
                            width: 28,
                            height: 28,
                            errorBuilder: (_, _, _) => Icon(
                              Icons.local_shipping,
                              size: 22,
                              color: context.palette.accentText,
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        IconButton(
                          key: const Key('admin_rail_toggle_btn'),
                          tooltip: _railExpanded ? 'Colapsar menú' : 'Expandir menú',
                          onPressed: () => setState(() => _railExpanded = !_railExpanded),
                          icon: Icon(
                            _railExpanded ? Icons.chevron_left_rounded : Icons.chevron_right_rounded,
                            color: context.palette.textSecondary,
                            size: 20,
                          ),
                        ),
                      ],
                    ),
                  ),
                  destinations: items.map((item) {
                    final iconWidget = item.$3 > 0
                        ? Badge(
                            label: Text('${item.$3}'),
                            backgroundColor: Colors.amber.shade700,
                            textColor: Colors.black,
                            child: Icon(item.$1),
                          )
                        : Icon(item.$1);
                    return NavigationRailDestination(
                      icon: Tooltip(message: item.$2, child: iconWidget),
                      selectedIcon: iconWidget,
                      label: Text(item.$2, overflow: TextOverflow.ellipsis),
                    );
                  }).toList(),
                  trailing: Padding(
                    padding: const EdgeInsets.only(top: 10, bottom: 14),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (canSwitchToCabin)
                          Tooltip(
                            message: 'Ir a Cabina',
                            child: _railExpanded
                                ? Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 10),
                                    child: OutlinedButton.icon(
                                      key: const Key('admin_switch_to_cabin_btn'),
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: context.palette.accentText,
                                        side: BorderSide(
                                          color: context.palette.accent.withValues(alpha: 0.55),
                                        ),
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(10),
                                        ),
                                      ),
                                      onPressed: () => context.go('/driver'),
                                      icon: const Icon(Icons.local_shipping_outlined, size: 17),
                                      label: const Text(
                                        'Ir a Cabina',
                                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                                      ),
                                    ),
                                  )
                                : IconButton(
                                    key: const Key('admin_switch_to_cabin_btn'),
                                    onPressed: () => context.go('/driver'),
                                    icon: Icon(
                                      Icons.local_shipping_outlined,
                                      color: context.palette.accentText,
                                      size: 21,
                                    ),
                                  ),
                          ),
                        const SizedBox(height: 6),
                        Tooltip(
                          message: 'Cerrar Sesión',
                          child: IconButton(
                            onPressed: () async {
                              await ref.read(authServiceProvider).signOut();
                              if (context.mounted) context.go('/login');
                            },
                            icon: const Icon(Icons.logout, color: Colors.redAccent, size: 20),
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
      ),
    );
  }

  Widget _buildSidebar(
    int pendientesCount, {
    bool isDrawer = false,
    required bool canSwitchToCabin,
  }) {
    final items = _navItems(pendientesCount);

    final scrollController = isDrawer ? _drawerScrollController : _sidebarScrollController;

    return Container(
      width: isDrawer ? null : 240,
      color: context.palette.bgSidebar,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isDrawer)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.asset(
                      AppBranding.iconAsset,
                      width: 28,
                      height: 28,
                      errorBuilder: (_, _, _) => Icon(
                        Icons.local_shipping,
                        size: 22,
                        color: context.palette.accentText,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    AppBranding.appShortName,
                    style: TextStyle(
                      color: context.palette.textPrimary,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.0,
                      fontSize: 14,
                    ),
                  ),
                ],
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 6),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.asset(
                      AppBranding.iconAsset,
                      width: 32,
                      height: 32,
                      errorBuilder: (_, _, _) => Icon(
                        Icons.local_shipping,
                        size: 24,
                        color: context.palette.accentText,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          AppBranding.appShortName,
                          style: TextStyle(
                            color: context.palette.textPrimary,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1.2,
                            fontSize: 15,
                          ),
                        ),
                        Text(
                          'TMS · OPERACIONES',
                          style: TextStyle(
                            color: context.palette.accentText,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.8,
                            fontSize: 9.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(20, isDrawer ? 8 : 24, 20, 10),
            child: const Text(
              'NAVEGACIÓN',
              style: TextStyle(
                color: Colors.grey,
                fontSize: 11,
                fontWeight: FontWeight.bold,
                letterSpacing: 1.2,
              ),
            ),
          ),
          Expanded(
            child: Scrollbar(
              controller: scrollController,
              thumbVisibility: true,
              child: ListView.builder(
                controller: scrollController,
                padding: const EdgeInsets.only(right: 4, bottom: 8),
                itemCount: items.length,
                itemBuilder: (context, index) {
                final item = items[index];
                final isSelected = _selectedIndex == index;

                return Padding(
                  padding: EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                  child: ListTile(
                    dense: true,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    selected: isSelected,
                    selectedTileColor: context.palette.accentSoft,
                    leading: Icon(
                      item.$1,
                      size: 20,
                      color: isSelected ? context.palette.textPrimary : context.palette.textSecondary,
                    ),
                    title: Text(
                      item.$2,
                      style: TextStyle(
                        fontSize: 13,
                        color: isSelected ? context.palette.textPrimary : context.palette.textSecondary,
                        fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                      ),
                    ),
                    trailing: item.$3 > 0
                        ? Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.amber.shade700,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '${item.$3}',
                              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.black),
                            ),
                          )
                        : null,
                    onTap: () {
                      setState(() => _selectedIndex = index);
                      ref.read(activeAdminTabIndexProvider.notifier).setTab(index);
                      if (isDrawer) Navigator.pop(context);
                    },
                  ),
                );
              },
              ),
            ),
          ),
          Divider(color: context.palette.borderSubtle, height: 1),
          if (canSwitchToCabin)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 2),
              child: ListTile(
                key: const Key('admin_switch_to_cabin_btn'),
                dense: true,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                  side: BorderSide(color: context.palette.accent.withValues(alpha: 0.45)),
                ),
                tileColor: context.palette.accentSoft,
                leading: Icon(Icons.local_shipping_outlined, size: 20, color: context.palette.accentText),
                title: Text(
                  'Ir a Cabina',
                  style: TextStyle(
                    fontSize: 13,
                    color: context.palette.accentText,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                subtitle: Text(
                  'Vista operativa móvil',
                  style: TextStyle(fontSize: 10.5, color: context.palette.textSecondary),
                ),
                onTap: () {
                  if (isDrawer) Navigator.pop(context);
                  context.go('/driver');
                },
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: ListTile(
              dense: true,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              leading: const Icon(Icons.logout, size: 20, color: Colors.redAccent),
              title: const Text('Cerrar Sesión',
                  style: TextStyle(fontSize: 13, color: Colors.redAccent, fontWeight: FontWeight.bold)),
              onTap: () async {
                await ref.read(authServiceProvider).signOut();
                if (mounted) context.go('/login');
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: Text(
              '${AppBranding.appName}${_appVersionLabel != null ? ' $_appVersionLabel' : ''}\n${AppBranding.adminFooterSubtitle}',
              style: TextStyle(color: context.palette.textMuted, fontSize: 10, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }

  void _handleOpenControlTower() {
    final targetPlate = ref.read(selectedControlTowerPlateProvider);
    setState(() => _selectedIndex = kAdminTabControlTower);
    ref.read(activeAdminTabIndexProvider.notifier).setTab(kAdminTabControlTower);
    if (targetPlate != null && targetPlate.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref.read(selectedControlTowerPlateProvider.notifier).state = null;
        Future.delayed(const Duration(milliseconds: 350), () {
          if (!mounted || _selectedIndex != 2) return;
          ref.read(selectedControlTowerPlateProvider.notifier).state = targetPlate;
        });
      });
    }
  }

  Widget _buildMainContent() {
    return _buildActiveView(_selectedIndex.clamp(0, 18));
  }

  Widget _buildActiveView(int index) {
    switch (index) {
      case 0:
        return const KpiDashboardView();
      case 1:
        return DispatchCentralView(
          onOpenControlTower: _handleOpenControlTower,
        );
      case 2:
        return const ControlTowerView();
      case 3:
        return const FleetAnnouncementsAdminView();
      case 4:
        return const ClientesTarifarioView();
      case 5:
        return const CotizadorScreen();
      case 6:
        return const ZiyuConciliationView();
      case 7:
        return const ViaticosAdminView();
      case 8:
        return const FlotaAdminView();
      case 9:
        return const ConductoresView();
      case 10:
        return const MantenimientoAdminView();
      case 11:
        return const LiquidacionesAdminView();
      case 12:
        return const RemuneracionesView();
      case 13:
        return const CxpFlujoCajaView();
      case 14:
        return const FuelPerformanceView();
      case 15:
        return const AnalyticsView();
      case 16:
        return const DriverEfficiencyMatrixView();
      case 17:
        return const MonthlyReportsView();
      case 18:
        return const ConfigAdminView();
      default:
        return const KpiDashboardView();
    }
  }
}

// ─── Banner de alertas de documentos de flota ─────────────────────────────────

class _FleetDocumentAlertBanner extends StatelessWidget {
  final List<({dynamic vehicle, Map<String, dynamic> doc})> alerts;
  final bool compact;
  const _FleetDocumentAlertBanner({required this.alerts, this.compact = false});

  @override
  Widget build(BuildContext context) {
    // Si hay alguno crítico (<= 1 día), banner rojo; si no, naranja
    final hasCritical = alerts.any((a) => a.doc['esCritico'] == true);
    final bgColor = hasCritical ? const Color(0xFF3B1010) : const Color(0xFF332005);
    final borderColor = hasCritical ? Colors.redAccent.shade700 : Colors.amber.shade700;
    final iconColor = hasCritical ? Colors.redAccent : context.palette.accentText;

    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 20, vertical: compact ? 8 : 10),
      decoration: BoxDecoration(
        color: bgColor,
        border: Border(bottom: BorderSide(color: borderColor, width: 1.5)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(Icons.warning_amber_rounded, color: iconColor, size: compact ? 18 : 22),
          ),
          SizedBox(width: compact ? 8 : 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                RichText(
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  text: TextSpan(
                    style: TextStyle(fontSize: compact ? 11.5 : 12, color: context.palette.textPrimary),
                    children: [
                      TextSpan(
                        text: '⚠ DOCUMENTOS DE FLOTA: ',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: iconColor,
                        ),
                      ),
                      TextSpan(
                        text: '${alerts.length} documento(s) por vencer en los próximos 30 días.',
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  alerts.take(3).map((a) {
                    final dias = a.doc['diasRestantes'] as int;
                    final plazo = dias < 0
                        ? '¡VENCIDO hace ${-dias}d!'
                        : dias == 0
                            ? '¡Vence HOY!'
                            : 'vence en ${dias}d';
                    return '${a.vehicle.patente}: ${a.doc['nombre']} ($plazo)';
                  }).join('  ·  ') + (alerts.length > 3 ? '  ·  ...' : ''),
                  style: TextStyle(fontSize: 11, color: context.palette.textSecondary),
                  maxLines: compact ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
