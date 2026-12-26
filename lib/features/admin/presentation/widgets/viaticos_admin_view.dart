import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';
import '../providers/admin_provider.dart';
import '../../domain/services/payment_duplicate_checker.dart';
import '../../../trips/domain/models/viatico_model.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/presentation/providers/trip_provider.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../../core/models/payment_record.dart';
import '../../../../core/utils/chilean_holidays.dart';
import '../../../../core/utils/pdf_generator.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../../core/utils/app_logger.dart';
import '../../../../core/utils/number_utils.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'admin_responsive_header.dart';
import 'payment_tray_filter_bar.dart';
import 'registrar_pago_modal.dart';
import 'web_create_viatico_dialog.dart';

/// Vista del Admin para gestionar rendiciones de viáticos con barra uniforme `2A`
/// y registro de pago transversal vía [RegistrarPagoModal].
class ViaticosAdminView extends ConsumerStatefulWidget {
  const ViaticosAdminView({super.key});

  @override
  ConsumerState<ViaticosAdminView> createState() => _ViaticosAdminViewState();
}

class _ViaticosAdminViewState extends ConsumerState<ViaticosAdminView> {
  PaymentTrayStatusFilter _statusFilter = PaymentTrayStatusFilter.todos;
  String? _selectedDriverId;
  PaymentTrayDatePreset _datePreset = PaymentTrayDatePreset.todos;
  DateTimeRange? _customDateRange;
  String _searchQuery = '';
  bool _isConsolidatingCycles = false;

  @override
  Widget build(BuildContext context) {
    final viaticosAsync = ref.watch(adminViaticosProvider);
    final choferes = ref.watch(choferesProvider).value ?? const <UserModel>[];
    ref.watch(companyConfigProvider);

    return Padding(
      padding: EdgeInsets.all(MediaQuery.sizeOf(context).width < 1100 ? 20 : 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AdminResponsiveHeader(
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Bandeja de Viáticos',
                  style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.bold,
                    color: context.palette.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Gestiona las rendiciones enviadas por tus conductores o registra viáticos 100% Web para choferes SOLO WEB / APP MÓVIL.',
                  style: TextStyle(color: Colors.grey, fontSize: 14),
                ),
              ],
            ),
            actions: [
              OutlinedButton.icon(
                key: const Key('btn_consolidar_ciclos_pasivos'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: context.palette.textPrimary,
                  side: BorderSide(color: context.palette.borderSubtle),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: _isConsolidatingCycles
                    ? null
                    : () => _consolidateClosedAutoCyclesOnDemand(
                          context,
                          ref,
                          choferes: choferes,
                          existingViaticos: viaticosAsync.value ?? const [],
                        ),
                icon: _isConsolidatingCycles
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.autorenew_rounded, size: 18),
                label: Text(
                  _isConsolidatingCycles ? 'Consolidando...' : 'Consolidar ciclos cerrados',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF8B5CF6),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () => _openCreateWebViatico(
                  context,
                  ref,
                  choferes: choferes,
                  existingViaticos: viaticosAsync.value ?? const [],
                ),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text(
                  'Nuevo Viático (Web)',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Expanded(
            child: viaticosAsync.when(
              loading: () => const Center(child: CircularProgressIndicator(color: Color(0xFFFFFFFF))),
              error: (e, s) => Center(child: Text('Error: $e', style: const TextStyle(color: Colors.red))),
              data: (viaticos) => viaticos.isEmpty
                  ? _buildEmpty(context, ref, choferes: choferes)
                  : _buildTray(context, ref, viaticos, choferes),
            ),
          ),
        ],
      ),
    );
  }

  /// Botón bajo demanda (0 lecturas en reposo al abrir la vista): consolida ciclos cerrados
  /// de conductores en modalidad automática (especialmente `SOLO WEB` / pasivos que no abren APK)
  /// reutilizando `AdminRepository.consolidateAutoViaticoForDriverIfDue`.
  Future<void> _consolidateClosedAutoCyclesOnDemand(
    BuildContext context,
    WidgetRef ref, {
    required List<UserModel> choferes,
    required List<ViaticoModel> existingViaticos,
  }) async {
    final autoDrivers = choferes
        .where((c) => c.isOperationalDriver && c.isAutomaticViaticoMode())
        .toList();
    if (autoDrivers.isEmpty) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No hay conductores con modalidad automática configurada.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }

    setState(() => _isConsolidatingCycles = true);
    int createdCount = 0;
    try {
      final config = ref.read(companyConfigProvider).value ??
          await ref.read(companyConfigProvider.future);
      if (config == null) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Configuración de empresa no disponible para consolidar ciclos.'),
              backgroundColor: Colors.orange,
            ),
          );
        }
        return;
      }

      final repo = ref.read(adminRepositoryProvider);
      for (final driver in autoDrivers) {
        final driverViaticos =
            existingViaticos.where((v) => v.idChofer == driver.uid).toList();
        final created = await repo.consolidateAutoViaticoForDriverIfDue(
          driver: driver,
          config: config,
          existingDriverViaticos: driverViaticos,
        );
        if (created != null) createdCount++;
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              createdCount > 0
                  ? '✓ Se consolidaron $createdCount ciclo(s) cerrado(s) automático(s).'
                  : 'No hay ciclos cerrados pendientes por consolidar (o saldo \$0).',
            ),
            backgroundColor: createdCount > 0 ? const Color(0xFF059669) : null,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al consolidar ciclos cerrados: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isConsolidatingCycles = false);
    }
  }

  Future<void> _openCreateWebViatico(
    BuildContext context,
    WidgetRef ref, {
    required List<UserModel> choferes,
    required List<ViaticoModel> existingViaticos,
  }) async {
    final config = ref.read(companyConfigProvider).value;
    final created = await WebCreateViaticoDialog.show(
      context: context,
      drivers: choferes,
      existingViaticos: existingViaticos,
      config: config,
    );
    if (created != null && context.mounted) {
      final folioSuffix = created.payment?.folioEfectivo != null
          ? ' · Folio ${created.payment!.folioEfectivo}'
          : '';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            created.isPagado
                ? '✓ Viático Web registrado y pagado (${NumberUtils.formatClp(created.montoTotal)}$folioSuffix).'
                : '✓ Viático Web registrado como pendiente (${NumberUtils.formatClp(created.montoTotal)}).',
          ),
          backgroundColor: const Color(0xFF059669),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Widget _buildTray(
    BuildContext context,
    WidgetRef ref,
    List<ViaticoModel> viaticos,
    List<UserModel> choferes,
  ) {
    final driverById = {for (final c in choferes) c.uid: c};
    final q = _searchQuery.trim().toLowerCase();

    final baseFiltered = viaticos.where((v) {
      if (_selectedDriverId != null && v.idChofer != _selectedDriverId) return false;
      final refDate = v.isPagado ? (v.fechaPago ?? v.fechaFin) : v.fechaFin;
      if (!matchesPaymentTrayDateFilter(
        refDate,
        preset: _datePreset,
        customRange: _customDateRange,
      )) {
        return false;
      }
      if (q.isNotEmpty) {
        final driver = driverById[v.idChofer];
        final haystack = [
          driver?.nombre ?? '',
          driver?.rut ?? '',
          v.id,
          v.payment?.folioEfectivo ?? '',
          v.payment?.numeroOperacion ?? '',
          v.payment?.bancoOrigen ?? '',
          v.payment?.observacionPago ?? '',
        ].join(' ').toLowerCase();
        if (!haystack.contains(q)) return false;
      }
      return true;
    }).toList();

    final pendientes = baseFiltered.where((v) => v.isPendiente).toList();
    final pagados = baseFiltered.where((v) => v.isPagado).toList();

    final totalPorPagar =
        pendientes.fold<double>(0.0, (sum, v) => sum + (v.montoTotal ?? 0.0));
    final totalPagado =
        pagados.fold<double>(0.0, (sum, v) => sum + (v.montoTotal ?? 0.0));

    final showPendientes = _statusFilter == PaymentTrayStatusFilter.pendientes ||
        _statusFilter == PaymentTrayStatusFilter.todos;
    final showPagados = _statusFilter == PaymentTrayStatusFilter.pagados ||
        _statusFilter == PaymentTrayStatusFilter.todos;

    final beneficiaries = choferes
        .map((c) => PaymentTrayBeneficiaryOption(
              id: c.uid,
              label: c.nombre,
              roleBadge: c.operationalRoleBadgeLabel,
            ))
        .toList()
      ..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));

    return Column(
      children: [
        PaymentTrayFilterBar(
          selectedStatus: _statusFilter,
          onStatusChanged: (s) => setState(() => _statusFilter = s),
          pendingCount: pendientes.length,
          paidCount: pagados.length,
          totalCount: baseFiltered.length,
          totalPorPagar: totalPorPagar,
          totalPagadoEnFiltro: totalPagado,
          searchQuery: _searchQuery,
          onSearchChanged: (val) => setState(() => _searchQuery = val),
          searchHint: 'Buscar conductor, banco o N° de operación...',
          beneficiaries: beneficiaries,
          selectedBeneficiaryId: _selectedDriverId,
          onBeneficiaryChanged: (id) => setState(() => _selectedDriverId = id),
          beneficiaryFilterLabel: 'Conductor',
          datePreset: _datePreset,
          customDateRange: _customDateRange,
          onDatePresetChanged: (p) => setState(() => _datePreset = p),
          onCustomDateRangeChanged: (r) => setState(() => _customDateRange = r),
        ),
        const SizedBox(height: 16),
        Expanded(
          child: (showPendientes ? pendientes.length : 0) +
                      (showPagados ? pagados.length : 0) ==
                  0
              ? const Center(
                  child: Text(
                    'Sin rendiciones que coincidan con el filtro aplicado.',
                    style: TextStyle(color: Colors.grey),
                  ),
                )
              : ListView(
                  children: [
                    if (showPendientes && pendientes.isNotEmpty) ...[
                      _sectionHeader('PENDIENTES DE PAGO', pendientes.length, Colors.amber),
                      ...pendientes.map((v) => _buildViaticoCard(context, ref, v, choferes)),
                      const SizedBox(height: 24),
                    ],
                    if (showPagados && pagados.isNotEmpty) ...[
                      _sectionHeader('PAGADOS', pagados.length, context.palette.successText),
                      ...pagados.map((v) => _buildViaticoCard(context, ref, v, choferes)),
                    ],
                  ],
                ),
        ),
      ],
    );
  }

  Widget _sectionHeader(String title, int count, Color color) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Text(title,
              style: TextStyle(
                  fontSize: 11, fontWeight: FontWeight.bold,
                  letterSpacing: 1.5, color: color)),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text('$count', style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.bold)),
          ),
          const SizedBox(width: 8),
          Expanded(child: Divider(color: color.withValues(alpha: 0.3))),
        ],
      ),
    );
  }

  Widget _buildViaticoCard(
    BuildContext context,
    WidgetRef ref,
    ViaticoModel v,
    List<UserModel> choferes,
  ) {
    final isPendiente = v.isPendiente;
    final color = isPendiente ? const Color(0xFF9E9E9E) : const Color(0xFFFFFFFF);

    final shortId = v.idChofer.length >= 8 ? v.idChofer.substring(0, 8) : v.idChofer;
    final chofer = choferes.where((c) => c.uid == v.idChofer).firstOrNull;
    final choferName = chofer?.nombre ?? 'ID: $shortId';
    final isPassive = chofer?.isChoferPasivo ?? false;

    return InkWell(
      onTap: () => _showViaticoDetails(context, ref, v, choferName),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        margin: EdgeInsets.only(bottom: 10),
        padding: EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: context.palette.bgSurface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: Icon(
                isPendiente ? Icons.access_time : Icons.check_circle_outline,
                color: color, size: 22,
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        '${_fmtDate(v.fechaInicio)}  →  ${_fmtDate(v.fechaFin)}',
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                      if (v.isAutoConsolidated)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.teal.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: Colors.teal.withValues(alpha: 0.5)),
                          ),
                          child: const Text(
                            'AUTO',
                            style: TextStyle(
                              color: Colors.tealAccent,
                              fontSize: 9.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      if (v.creadoDesdeWeb)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.blueAccent.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: Colors.blueAccent.withValues(alpha: 0.45)),
                          ),
                          child: const Text(
                            'WEB',
                            style: TextStyle(
                              color: Colors.blueAccent,
                              fontSize: 9.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${ChileanHolidays.calendarDaysCountInclusive(v.fechaInicio, v.fechaFin)} día(s) · ${v.creadoDesdeWeb ? 'Registrado' : 'Enviado'} el ${_fmtDate(v.creadoEn)}${v.montoTotal != null && v.montoTotal! > 0 ? ' · ${NumberUtils.formatClp(v.montoTotal)}' : ''}',
                    style: const TextStyle(color: Colors.grey, fontSize: 12),
                  ),
                  const SizedBox(height: 3),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        'Conductor: $choferName',
                        style: const TextStyle(color: Colors.grey, fontSize: 11),
                      ),
                      if (chofer != null && chofer.isDualAdminDriver)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: context.palette.accentSoft,
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(
                              color: context.palette.accent.withValues(alpha: 0.45),
                            ),
                          ),
                          child: Text(
                            chofer.operationalRoleBadgeLabel,
                            style: TextStyle(
                              color: context.palette.accentText,
                              fontSize: 9.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      if (isPassive)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: const Color(0xFF8B5CF6).withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(
                              color: const Color(0xFF8B5CF6).withValues(alpha: 0.45),
                            ),
                          ),
                          child: const Text(
                            'SOLO WEB',
                            style: TextStyle(
                              color: Color(0xFF8B5CF6),
                              fontSize: 9.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            if (isPendiente)
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFFFFFFF),
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () => _marcarPagado(context, ref, v),
                icon: const Icon(Icons.payment, size: 16),
                label: const Text('Registrar Pago',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
              )
            else
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  PaymentRowSummaryBadge(
                    payment: v.payment,
                    fallbackPaidDate: v.fechaPago,
                  ),
                  if (v.payment?.isCashPayment == true &&
                      v.payment?.folioEfectivo != null) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      alignment: WrapAlignment.end,
                      children: [
                        OutlinedButton.icon(
                          key: Key('vale_caja_pdf_${v.id}'),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: () => _exportValeCajaPdf(context, ref, v, chofer),
                          icon: const Icon(Icons.picture_as_pdf_outlined, size: 13),
                          label: const Text('Vale PDF', style: TextStyle(fontSize: 10.5)),
                        ),
                        if (v.isPendingCashConfirmation)
                          ElevatedButton.icon(
                            key: Key('confirm_fisico_viatico_${v.id}'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.amber,
                              foregroundColor: Colors.black,
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () =>
                                _showPhysicalContingencyDialog(context, ref, v, choferName),
                            icon: const Icon(Icons.edit_document, size: 13),
                            label: const Text(
                              'Confirm. Física',
                              style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold),
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _showViaticoDetails(BuildContext context, WidgetRef ref, ViaticoModel v, String choferName) async {
    final config = ref.read(companyConfigProvider).value;
    final choferes = ref.read(choferesProvider).value ?? [];
    final chofer = choferes.firstWhere((c) => c.uid == v.idChofer, orElse: () => UserModel(uid: '', email: '', nombre: '', rol: '', idEmpresa: ''));

    // Memoizar el Future fuera de StatefulBuilder para evitar re-consultas en cada rebuild del diálogo (`PRF-011`)
    Future<List<TripModel>> loadTrips() => ref
        .read(adminRepositoryProvider)
        .getTripsForViatico(v.idEmpresa, v.idChofer, v.fechaInicio, v.fechaFin);
    Future<List<TripModel>> tripsFuture = loadTrips();

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: context.palette.bgSurfaceElevated,
          title: Text('Rendición: $choferName', style: TextStyle(color: context.palette.textPrimary, fontSize: 18)),
          content: SizedBox(
            width: adminResponsiveDialogWidth(ctx, 500),
            child: FutureBuilder<List<TripModel>>(
              future: tripsFuture,
              builder: (c, snap) {
                if (snap.connectionState == ConnectionState.waiting) {
                  return const SizedBox(height: 100, child: Center(child: CircularProgressIndicator(color: Color(0xFFFFFFFF))));
                }
                if (snap.hasError) {
                  return Text('Error: ${snap.error}', style: const TextStyle(color: Colors.red));
                }
                final trips = snap.data ?? [];
                if (trips.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.all(20),
                    child: Text('No se encontraron viajes en este periodo.', style: TextStyle(color: Colors.grey)),
                  );
                }

                // Calcular totales y lógica de viáticos desde la Fuente de Verdad única
                final viaticoCalcResult = config != null
                    ? TmsBackbone.calculateTripsViaticos(
                        trips: trips,
                        driver: chofer,
                        config: config,
                      )
                    : (total: 0.0, perTrip: <String, double>{});

                final double totalViatico = (v.isPagado && v.montoTotal != null && v.montoTotal! > 0)
                    ? v.montoTotal!
                    : viaticoCalcResult.total;
                final List<Map<String, dynamic>> processedTrips = [];

                for (final t in trips) {
                  final double viaticoCalc = viaticoCalcResult.perTrip[t.id] ?? 0.0;
                  final String viaticoLabel;
                  if (!t.isRealizadoOperativo) {
                    viaticoLabel = 'No operativo (\$0)';
                  } else if (config != null && config.tipoViatico == 'POR_JORNADA') {
                    viaticoLabel = '${NumberUtils.formatClp(viaticoCalc)} (prorr. jornada)';
                  } else {
                    viaticoLabel = NumberUtils.formatClp(viaticoCalc);
                  }

                  processedTrips.add({
                    'trip': t,
                    'viaticoCalc': viaticoCalc,
                    'viaticoLabel': viaticoLabel,
                  });
                }

                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Expanded(
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: processedTrips.length,
                        itemBuilder: (context, i) {
                          final data = processedTrips[i];
                          final TripModel t = data['trip'];
                          final String viaticoLabel = data['viaticoLabel'];

                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.local_shipping, color: Color(0xFFE0E0E0)),
                            title: Text('${t.origin} → ${t.destination}', style: TextStyle(color: context.palette.textPrimary, fontSize: 13)),
                            subtitle: Text('${_fmtDate(t.startDate)} · ${(t.totalKm ?? 0).toStringAsFixed(1)} KM · ${t.client.isEmpty ? 'Sin cliente' : t.client}', style: TextStyle(color: Colors.grey, fontSize: 11)),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text('Viático: $viaticoLabel', style: TextStyle(color: context.palette.successText, fontSize: 12, fontWeight: FontWeight.bold)),
                                SizedBox(width: 4),
                                IconButton(
                                  icon: Icon(
                                    t.isBloqueadoPorLiquidacion ? Icons.lock_outline : Icons.edit,
                                    size: 16,
                                    color: t.isBloqueadoPorLiquidacion ? Colors.amber : context.palette.textMuted,
                                  ),
                                  tooltip: t.isBloqueadoPorLiquidacion
                                      ? 'Viaje bloqueado por liquidación/facturación'
                                      : 'Editar KM y Guía',
                                  onPressed: t.isBloqueadoPorLiquidacion
                                      ? null
                                      : () => _showEditKmAdminDialog(context, ref, t, () {
                                            setDialogState(() {
                                              tripsFuture = loadTrips();
                                            });
                                          }),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  Divider(color: Colors.grey),
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: 8.0),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('Totales:', style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 16)),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              v.isPagado && v.montoTotal != null
                                  ? 'TOTAL CONGELADO (PAGADO): ${NumberUtils.formatClp(totalViatico)}'
                                  : 'TOTAL VIÁTICOS: ${NumberUtils.formatClp(totalViatico)}',
                              style: TextStyle(color: context.palette.successText, fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                          ],
                        )
                      ],
                    ),
                  )
                ],
              );
            },
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cerrar', style: TextStyle(color: Colors.grey))),
          if (v.isPendiente)
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                _eliminarRendicion(context, ref, v);
              },
              child: const Text('Eliminar', style: TextStyle(color: Colors.redAccent)),
            ),
          if (v.isPendiente)
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.isDark(ctx) ? const Color(0xFFFFFFFF) : ctx.palette.accent,
                foregroundColor: AppTheme.isDark(ctx) ? Colors.black : Colors.white,
              ),
              onPressed: () {
                Navigator.pop(ctx);
                _marcarPagado(context, ref, v);
              },
              child: const Text('Marcar Pagado'),
            ),
        ],
      ),
    ),
  );
}

  Future<void> _eliminarRendicion(BuildContext context, WidgetRef ref, ViaticoModel v) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.palette.bgSurfaceElevated,
        title: Text('Eliminar Rendición', style: TextStyle(color: context.palette.textPrimary)),
        content: const Text(
          '¿Estás seguro de que deseas eliminar esta rendición pendiente?\n\nAl eliminarla, el conductor podrá volver a solicitar viáticos para estos días.',
          style: TextStyle(color: Colors.grey),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar', style: TextStyle(color: Colors.grey))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      try {
        await ref.read(adminRepositoryProvider).deleteViatico(
          v.id,
          idEmpresa: v.idEmpresa,
        );
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Rendición eliminada.'), backgroundColor: Colors.green));
        }
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red));
        }
      }
    }
  }

  Future<void> _marcarPagado(BuildContext context, WidgetRef ref, ViaticoModel v) async {
    // 1. Pre-calcular y validar montoTotal + diasPagados + tripIds (`CNT-015` / `SEC-033`: jamás pagar en $0)
    double montoTotal;
    int diasPagados = 0;
    List<String> tripIds = const [];
    UserModel? chofer;
    try {
      final trips = await ref
          .read(adminRepositoryProvider)
          .getTripsForViatico(v.idEmpresa, v.idChofer, v.fechaInicio, v.fechaFin);
      final config = ref.read(companyConfigProvider).value;
      if (config == null) {
        throw StateError('Configuración de empresa no disponible');
      }
      final choferes = ref.read(choferesProvider).value ?? [];
      chofer = choferes.where((c) => c.uid == v.idChofer).firstOrNull;
      final driverForCalc = chofer ??
          UserModel(uid: v.idChofer, email: '', nombre: '', rol: 'CHOFER', idEmpresa: v.idEmpresa);

      final calc = TmsBackbone.calculateTripsViaticos(
        trips: trips,
        driver: driverForCalc,
        config: config,
      );
      final realized = trips.where((t) => t.isRealizadoOperativo).toList();
      tripIds = realized.map((t) => t.id).toSet().toList();
      diasPagados = realized.isNotEmpty
          ? realized
              .map((t) => '${t.startDate.year}-${t.startDate.month}-${t.startDate.day}')
              .toSet()
              .length
          : (v.diasPagados ?? ChileanHolidays.calendarDaysCountInclusive(v.fechaInicio, v.fechaFin));
      montoTotal = (v.creadoDesdeWeb && v.montoTotal != null && v.montoTotal! > 0)
          ? v.montoTotal!
          : calc.total;
    } catch (e) {
      AppLogger.e('Error calculando viático', e);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No se pudo calcular el monto del viático. No se marcó como pagado.'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
      return;
    }

    if (montoTotal <= 0) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('El monto calculado del viático es \$0. No se puede marcar como pagado.'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
      return;
    }
    if (!context.mounted) return;

    // 2. Abrir RegistrarPagoModal transversal (Bloque 2A) con control anti-duplicados sobre caché Spark
    final actor = ref.read(currentUserProfileProvider).value;
    final store = ref.read(adminSessionStoreProvider);
    final result = await RegistrarPagoModal.show(
      context: context,
      title: 'Registrar Pago de Viático',
      subtitle: 'Período ${_fmtDate(v.fechaInicio)} al ${_fmtDate(v.fechaFin)} · $diasPagados día(s)',
      beneficiaryLabel: chofer?.nombre ?? 'Conductor ${v.idChofer}',
      beneficiaryBadge: chofer?.operationalRoleBadgeLabel,
      amount: montoTotal,
      actorUid: actor?.uid ?? 'admin',
      onCheckDuplicate: (banco, numeroOp) async => PaymentDuplicateChecker.findDuplicates(
        idEmpresa: v.idEmpresa,
        bancoOrigen: banco,
        numeroOperacion: numeroOp,
        viaticos: store.cachedSessionViaticos,
        expenses: store.cachedSessionExpenses,
        liquidaciones: store.cachedSessionLiquidaciones,
        cuentasPorPagar: store.cachedSessionCuentasPorPagar,
        excludeDocId: v.id,
      ),
    );

    if (result == null || !context.mounted) return;

    try {
      final savedPayment = await ref.read(adminRepositoryProvider).markViaticoPaid(
            v.id,
            result.amount,
            diasPagados: diasPagados,
            tripIds: tripIds,
            payment: result.payment,
            adminNombre: actor?.nombre,
          );
      if (context.mounted) {
        final summary = (savedPayment ?? result.payment).compactSummaryLine();
        final cashNote = savedPayment?.folioEfectivo != null
            ? ' Folio ${savedPayment!.folioEfectivo} pendiente de confirmación en APK.'
            : ' El conductor verá el respaldo en APK.';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('✓ Viático pagado ($summary).$cashNote'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al registrar pago de viático: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  Widget _buildEmpty(
    BuildContext context,
    WidgetRef ref, {
    required List<UserModel> choferes,
  }) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.receipt_long_outlined, size: 72, color: Colors.grey.withValues(alpha: 0.3)),
          const SizedBox(height: 16),
          const Text('No hay rendiciones registradas.',
              style: TextStyle(color: Colors.grey, fontSize: 16)),
          const SizedBox(height: 8),
          const Text(
            'Las rendiciones aparecerán aquí cuando los conductores las envíen o cuando las registres desde Web.',
            style: TextStyle(color: Colors.grey, fontSize: 13),
          ),
          const SizedBox(height: 18),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF8B5CF6),
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: () => _openCreateWebViatico(
              context,
              ref,
              choferes: choferes,
              existingViaticos: const [],
            ),
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('Nuevo Viático (Web)', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  void _showEditKmAdminDialog(BuildContext context, WidgetRef ref, TripModel t, VoidCallback onUpdated) {
    final kmCtrl = TextEditingController(text: (t.totalKm ?? 0).toStringAsFixed(1));
    final guideCtrl = TextEditingController(text: t.guideNumber ?? '');
    final formKey = GlobalKey<FormState>();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ctx.palette.bgSurfaceElevated,
        title: Text('Editar Kilometraje / Guía', style: TextStyle(color: ctx.palette.textPrimary, fontWeight: FontWeight.bold)),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('${t.origin} → ${t.destination}', style: TextStyle(color: ctx.palette.textSecondary, fontSize: 13)),
              const SizedBox(height: 16),
              TextFormField(
                controller: guideCtrl,
                style: TextStyle(color: ctx.palette.textPrimary),
                decoration: InputDecoration(
                  labelText: 'Nº Guía',
                  filled: true,
                  fillColor: ctx.palette.bgSurface,
                ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: kmCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                style: TextStyle(color: ctx.palette.textPrimary),
                decoration: InputDecoration(
                  labelText: 'Kilómetros aprox.',
                  suffixText: 'KM',
                  filled: true,
                  fillColor: ctx.palette.bgSurface,
                ),
                validator: (v) {
                  if (v == null || NumberUtils.parseClDecimal(v) == null) {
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
            child: Text('Cancelar', style: TextStyle(color: ctx.palette.textSecondary)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.isDark(ctx) ? Colors.white : ctx.palette.accent,
              foregroundColor: AppTheme.isDark(ctx) ? Colors.black : Colors.white,
            ),
            onPressed: () async {
              if (!formKey.currentState!.validate()) return;
              final km = NumberUtils.parseClDecimal(kmCtrl.text) ?? 0.0;
              await ref.read(tripRepositoryProvider).updateTripDetails(
                t.id,
                totalKm: km,
                guideNumber: guideCtrl.text.trim(),
              );
              if (ctx.mounted) Navigator.pop(ctx);
              onUpdated();
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('✓ Viaje actualizado: ${km.toStringAsFixed(1)} KM'),
                    backgroundColor: Colors.green,
                  ),
                );
              }
            },
            child: const Text('Guardar', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    ).whenComplete(() {
      kmCtrl.dispose();
      guideCtrl.dispose();
    });
  }

  Future<void> _exportValeCajaPdf(
    BuildContext context,
    WidgetRef ref,
    ViaticoModel v,
    UserModel? chofer,
  ) async {
    final payment = v.payment;
    if (payment == null || payment.folioEfectivo == null) return;
    try {
      final actor = ref.read(currentUserProfileProvider).value;
      final config = ref.read(companyConfigProvider).value;
      final company = ref.read(currentCompanyProvider).value;
      final bytes = await PdfGenerator.generateValeCajaEfectivoPdf(
        folioEfectivo: payment.folioEfectivo!,
        monto: v.montoTotal ?? 0,
        concepto: 'Viático período ${_fmtDate(v.fechaInicio)} al ${_fmtDate(v.fechaFin)}',
        fechaPago: payment.fechaPago ?? v.fechaPago ?? DateTime.now(),
        pagadorNombre: actor?.nombre ?? 'Administración',
        receptorNombre: chofer?.nombre ?? 'Conductor ${v.idChofer}',
        receptorRut: chofer?.rut,
        hashVerificacion: payment.hashVerificacion,
        estadoConformidad: payment.estadoConformidad,
        confirmadoAt: payment.confirmadoAt,
        motivoContingencia: payment.motivoContingencia,
        observacion: payment.observacionPago,
        config: config,
        company: company,
      );
      await Printing.sharePdf(
        bytes: bytes,
        filename: '${payment.folioEfectivo!}.pdf',
      );
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al generar Vale de Caja PDF: $e'), backgroundColor: Colors.redAccent),
        );
      }
    }
  }

  Future<void> _showPhysicalContingencyDialog(
    BuildContext context,
    WidgetRef ref,
    ViaticoModel v,
    String choferName,
  ) async {
    String selectedPreset = PaymentRecord.motivosContingenciaFisica.first;
    final detailCtrl = TextEditingController();
    final formKey = GlobalKey<FormState>();

    final confirmedMotivo = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: ctx.palette.bgSurfaceElevated,
          title: Text(
            'Confirmación Física (${v.payment?.folioEfectivo ?? 'Efectivo'})',
            style: TextStyle(color: ctx.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 16),
          ),
          content: SizedBox(
            width: adminResponsiveDialogWidth(ctx, 460),
            child: Form(
              key: formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Contingencia presencial para $choferName (${NumberUtils.formatClp(v.montoTotal)}). '
                    'Asegúrate de contar con el Vale de Caja PDF firmado físicamente.',
                    style: TextStyle(color: ctx.palette.textSecondary, fontSize: 12.5, height: 1.35),
                  ),
                  const SizedBox(height: 14),
                  DropdownButtonFormField<String>(
                    initialValue: selectedPreset,
                    isExpanded: true,
                    dropdownColor: ctx.palette.bgSurface,
                    style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
                    decoration: InputDecoration(
                      labelText: 'Motivo de contingencia *',
                      filled: true,
                      fillColor: ctx.palette.bgSurface,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    items: PaymentRecord.motivosContingenciaFisica
                        .map((m) => DropdownMenuItem(value: m, child: Text(m, overflow: TextOverflow.ellipsis)))
                        .toList(),
                    onChanged: (val) {
                      if (val != null) setDialogState(() => selectedPreset = val);
                    },
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const Key('contingencia_fisica_detalle_field'),
                    controller: detailCtrl,
                    maxLines: 2,
                    maxLength: 200,
                    style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
                    decoration: InputDecoration(
                      labelText: 'Detalle adicional (opcional)',
                      hintText: 'Ej: Vale firmado en oficina central por recepción en mano',
                      filled: true,
                      fillColor: ctx.palette.bgSurface,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Cancelar', style: TextStyle(color: ctx.palette.textSecondary)),
            ),
            ElevatedButton(
              key: const Key('contingencia_fisica_confirm_btn'),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.amber, foregroundColor: Colors.black),
              onPressed: () {
                final extra = detailCtrl.text.trim();
                final combined = extra.isEmpty ? selectedPreset : '$selectedPreset — $extra';
                Navigator.pop(ctx, combined);
              },
              child: const Text('Confirmar Físicamente', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
    detailCtrl.dispose();

    if (confirmedMotivo == null || !context.mounted) return;
    final actor = ref.read(currentUserProfileProvider).value;
    if (actor == null) return;

    try {
      await ref.read(adminRepositoryProvider).confirmCashViaticoPhysicalContingency(
            viaticoId: v.id,
            idEmpresa: v.idEmpresa,
            motivoContingencia: confirmedMotivo,
            actor: actor,
          );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('✓ Vale ${v.payment?.folioEfectivo ?? ''} confirmado por contingencia física.'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al confirmar físicamente: $e'), backgroundColor: Colors.redAccent),
        );
      }
    }
  }

  String _fmtDate(DateTime dt) =>
      '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}/${dt.year}';
}
