import 'dart:async';
import 'create_incidencia_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/admin_provider.dart';
import '../../domain/services/mantenimiento_engine_service.dart';
import '../../domain/services/trailer_maintenance_evaluator.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../domain/models/incidencia_model.dart';
import 'package:intl/intl.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/core/utils/number_utils.dart';
import '../../../../core/widgets/heirlog_date_picker.dart';
import 'mantenimiento_2d_tabs.dart';

class MantenimientoAdminView extends ConsumerWidget {
  const MantenimientoAdminView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isNarrow = MediaQuery.sizeOf(context).width < 900;
    final hPad = isNarrow ? 16.0 : 40.0;
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: PreferredSize(
          preferredSize: Size.fromHeight(isNarrow ? 104 : 120),
          child: Padding(
            padding: EdgeInsets.fromLTRB(hPad, isNarrow ? 16 : 40, hPad, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Gestión de Flota y Mantenimiento',
                  style: TextStyle(
                    fontSize: isNarrow ? 20 : 24,
                    fontWeight: FontWeight.bold,
                    color: context.palette.textPrimary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                SizedBox(height: isNarrow ? 10 : 16),
                TabBar(
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  dividerColor: Colors.transparent,
                  indicatorColor: context.palette.accent,
                  labelColor: context.palette.textPrimary,
                  unselectedLabelColor: context.palette.textMuted,
                  tabs: [
                    const Tab(
                      child: Row(
                        children: [
                          Icon(Icons.local_shipping_outlined, size: 18),
                          SizedBox(width: 8),
                          Text('Estado de Flota'),
                        ],
                      ),
                    ),
                    const Tab(
                      key: Key('maint_tab_hoja_vida'),
                      child: Row(
                        children: [
                          Icon(Icons.assignment_outlined, size: 18),
                          SizedBox(width: 8),
                          Text('Hoja de Vida y OTs'),
                        ],
                      ),
                    ),
                    Tab(
                      child: Row(
                        children: [
                          const Icon(Icons.notification_important_outlined, size: 18),
                          const SizedBox(width: 8),
                          const Text('Reportes de Choferes'),
                          const SizedBox(width: 8),
                          _buildBadge(ref),
                        ],
                      ),
                    ),
                    const Tab(
                      key: Key('maint_tab_kpis'),
                      child: Row(
                        children: [
                          Icon(Icons.analytics_outlined, size: 18),
                          SizedBox(width: 8),
                          Text('KPIs y Neumáticos'),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        body: const SafeArea(
          top: false,
          bottom: true,
          child: TabBarView(
            children: [
              _FleetStatusTab(),
              MantenimientoHojaVidaTab(),
              _IncidenciasTab(),
              MantenimientoKpisNeumaticosTab(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBadge(WidgetRef ref) {
    final incidenciasAsync = ref.watch(adminIncidenciasProvider);
    final count = incidenciasAsync.value?.where((i) => i.estado == 'Pendiente').length ?? 0;
    
    if (count == 0) return const SizedBox.shrink();
    
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.redAccent,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        '$count',
        style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold),
      ),
    );
  }
}

class _FleetStatusTab extends ConsumerStatefulWidget {
  const _FleetStatusTab();

  @override
  ConsumerState<_FleetStatusTab> createState() => _FleetStatusTabState();
}

class _FleetStatusTabState extends ConsumerState<_FleetStatusTab> {
  String _unitFilter = 'todos'; // 'todos' | 'tractocamion' | 'semirremolque'

  @override
  Widget build(BuildContext context) {
    final vehiclesAsync = ref.watch(adminVehiclesProvider);
    final isNarrow = MediaQuery.sizeOf(context).width < 900;

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: isNarrow ? 16 : 40, vertical: isNarrow ? 14 : 20),
      child: vehiclesAsync.when(
        loading: () => Center(child: CircularProgressIndicator(color: context.palette.textPrimary)),
        error: (e, s) => Center(child: Text('Error: $e', style: const TextStyle(color: Colors.red))),
        data: (vehicles) => _buildFleetList(context, ref, vehicles),
      ),
    );
  }

  Widget _buildFleetList(BuildContext context, WidgetRef ref, List<VehicleModel> vehicles) {
    if (vehicles.isEmpty) {
      return const Center(
        child: Text('No hay vehículos registrados', style: TextStyle(color: Colors.grey)),
      );
    }

    final filtered = switch (_unitFilter) {
      'tractocamion' => vehicles.where((v) => v.isTractocamion).toList(),
      'semirremolque' => vehicles.where((v) => v.isSemirremolque).toList(),
      _ => vehicles,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              label: Text('Todos (${vehicles.length})'),
              selected: _unitFilter == 'todos',
              selectedColor: context.palette.accentSoft,
              onSelected: (_) => setState(() => _unitFilter = 'todos'),
            ),
            ChoiceChip(
              label: Text('Camiones (${vehicles.where((v) => v.isTractocamion).length})'),
              selected: _unitFilter == 'tractocamion',
              selectedColor: context.palette.accentSoft,
              onSelected: (_) => setState(() => _unitFilter = 'tractocamion'),
            ),
            ChoiceChip(
              label: Text('Semirremolques (${vehicles.where((v) => v.isSemirremolque).length})'),
              selected: _unitFilter == 'semirremolque',
              selectedColor: context.palette.infoSoft,
              onSelected: (_) => setState(() => _unitFilter = 'semirremolque'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Expanded(
          child: filtered.isEmpty
              ? const Center(
                  child: Text('No hay unidades para este filtro', style: TextStyle(color: Colors.grey)),
                )
              : ListView.separated(
                  itemCount: filtered.length,
                  separatorBuilder: (context, index) => const SizedBox(height: 16),
                  itemBuilder: (context, index) => _buildVehicleCard(context, ref, filtered[index]),
                ),
        ),
      ],
    );
  }

  Widget _buildVehicleCard(BuildContext context, WidgetRef ref, VehicleModel vehicle) {
    if (vehicle.isSemirremolque) {
      final sessionTrips = ref.read(adminSessionStoreProvider).cachedSessionTrips;
      return _buildTrailerCard(context, ref, vehicle, sessionTrips);
    }

    final isNarrow = MediaQuery.sizeOf(context).width < 700;
    final nextService = vehicle.nextOilChangeKm ?? 0.0;
    final lastService = vehicle.lastServiceOdometer ?? 0.0;
    final remaining = nextService - vehicle.currentOdometer;

    // Determinar estado según km restantes
    Color statusColor;
    String statusLabel;
    IconData statusIcon;
    if (nextService == 0) {
      statusColor = Colors.grey;
      statusLabel = 'Sin configurar';
      statusIcon = Icons.help_outline;
    } else if (remaining > 2000) {
      statusColor = context.palette.successText;
      statusLabel = 'Óptimo';
      statusIcon = Icons.check_circle_outline;
    } else if (remaining > 1000) {
      statusColor = context.palette.infoText;
      statusLabel = 'Planificar';
      statusIcon = Icons.schedule;
    } else if (remaining > 500) {
      statusColor = Colors.yellowAccent;
      statusLabel = 'Próximo';
      statusIcon = Icons.warning_amber_outlined;
    } else if (remaining > 0) {
      statusColor = Colors.orangeAccent;
      statusLabel = 'Crítico';
      statusIcon = Icons.priority_high;
    } else {
      statusColor = Colors.redAccent;
      statusLabel = 'Vencido';
      statusIcon = Icons.error_outline;
    }

    // Calcular progreso CORRECTO sobre el intervalo real de servicio (fallback 15.000 km)
    const double intervalKm = 15000.0;
    final double baseKm = (lastService > 0 && nextService > lastService)
        ? lastService
        : (nextService > 0 ? (nextService - intervalKm) : 0.0);
    final double denom = nextService - baseKm;
    final double progressValue = (nextService > 0 && denom > 0)
        ? ((vehicle.currentOdometer - baseKm) / denom).clamp(0.0, 1.0)
        : 0.0;

    final Color progressColor;
    if (progressValue < 0.70) {
      progressColor = context.palette.successText;
    } else if (progressValue <= 0.90) {
      progressColor = context.palette.accentText;
    } else {
      progressColor = Colors.redAccent;
    }

    return AnimatedContainer(
      key: Key('maintenance_tractor_card_${vehicle.patente}'),
      duration: const Duration(milliseconds: 300),
      padding: EdgeInsets.all(isNarrow ? 14 : 20),
      decoration: BoxDecoration(
        color: context.palette.bgSurface,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(
          color: nextService > 0 && remaining <= 500
              ? statusColor.withValues(alpha: 0.4)
              : context.palette.borderSubtle.withValues(alpha: 0.45),
          width: nextService > 0 && remaining <= 500 ? 1.5 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Fila superior: icono, patente, modelo, badge de estado ──
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: EdgeInsets.all(isNarrow ? 10 : 12),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.local_shipping, color: statusColor, size: isNarrow ? 20 : 24),
              ),
              SizedBox(width: isNarrow ? 12 : 16),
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
                          vehicle.patente,
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: context.palette.textPrimary),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: context.palette.accentSoft,
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            'TRACTO',
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w800,
                              color: context.palette.accentText,
                            ),
                          ),
                        ),
                      ],
                    ),
                    Text(
                      '${vehicle.marca ?? ''} ${vehicle.modelo ?? ''}'.trim().isEmpty
                          ? 'Vehículo sin datos'
                          : '${vehicle.marca ?? ''} ${vehicle.modelo ?? ''}'.trim(),
                      style: TextStyle(fontSize: 12, color: Colors.grey[500]),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              if (!isNarrow) ...[
                // KM actuales
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      '${NumberFormat('#,###').format(vehicle.currentOdometer)} km',
                      style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 14),
                    ),
                    const Text('odómetro actual', style: TextStyle(color: Colors.grey, fontSize: 10)),
                  ],
                ),
                const SizedBox(width: 16),
                // Badge de estado
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: statusColor.withValues(alpha: 0.3)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(statusIcon, size: 12, color: statusColor),
                      const SizedBox(width: 4),
                      Text(statusLabel, style: TextStyle(color: statusColor, fontWeight: FontWeight.bold, fontSize: 11)),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
              ],
              IconButton(
                icon: const Icon(Icons.edit_note, color: Colors.grey),
                tooltip: 'Gestionar mantenimiento',
                onPressed: () => _showEditMaintenanceDialog(context, ref, vehicle),
              ),
            ],
          ),
          if (isNarrow) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '${NumberFormat('#,###').format(vehicle.currentOdometer)} km · odómetro actual',
                  style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.w700, fontSize: 12.5),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: statusColor.withValues(alpha: 0.3)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(statusIcon, size: 12, color: statusColor),
                      const SizedBox(width: 4),
                      Text(statusLabel, style: TextStyle(color: statusColor, fontWeight: FontWeight.bold, fontSize: 11)),
                    ],
                  ),
                ),
              ],
            ),
          ],

          // ── Barra de progreso con zonas de color ──
          const SizedBox(height: 16),
          if (nextService > 0) ...[
            SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 8,
                runSpacing: 2,
                children: [
                  Text(
                    'Progreso hacia próximo cambio de aceite',
                    style: TextStyle(fontSize: 11, color: Colors.grey[600]),
                  ),
                  Text(
                    remaining > 0
                        ? '${NumberFormat('#,###').format(remaining.round())} km restantes'
                        : 'Cambio vencido por ${NumberFormat('#,###').format(remaining.abs().round())} km',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: remaining > 0 ? statusColor : Colors.redAccent,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            _buildProgressBar(progressValue, progressColor),
            const SizedBox(height: 4),
            // Etiquetas de referencia bajo la barra
            SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 8,
                runSpacing: 2,
                children: [
                  Text(
                    '${NumberFormat('#,###').format(baseKm.toInt())} km (último)',
                    style: TextStyle(fontSize: 10, color: context.palette.textMuted),
                  ),
                  Text(
                    '${NumberFormat('#,###').format(nextService.toInt())} km (objetivo)',
                    style: TextStyle(fontSize: 10, color: context.palette.textMuted),
                  ),
                ],
              ),
            ),
          ] else
            Container(
              padding: EdgeInsets.symmetric(vertical: 10, horizontal: 14),
              decoration: BoxDecoration(
                color: context.palette.borderSubtle.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline, size: 14, color: Colors.grey[600]),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Configura el próximo cambio de aceite para ver el indicador de progreso',
                      style: TextStyle(fontSize: 11, color: Colors.grey[600]),
                    ),
                  ),
                ],
              ),
            ),
          VehiclePreventiveCountersStrip(
            vehicle: vehicle,
            statuses: MantenimientoEngineService.evaluatePreventiveCounters(vehicle),
            onManageTires: () => showTireAxleDialog(context, ref, vehicle: vehicle),
          ),
        ],
      ),
    );
  }

  /// Tarjeta diferenciada para Semirremolques / Ramplas (`Sección 8.4.7`, 0 lecturas extra):
  /// - Oculta odómetro propio y "próximo cambio de aceite" (no aplican a equipo sin motor).
  /// - Muestra estado documental vigente (`Rev. Técnica`, `SOAP`, `Permiso Circ.`), estado operativo,
  ///   horómetro auxiliar (si tiene Genset/Frío) y KM heredados de viajes en sesión.
  Widget _buildTrailerCard(
    BuildContext context,
    WidgetRef ref,
    VehicleModel trailer,
    List<TripModel> sessionTrips,
  ) {
    final isNarrow = MediaQuery.sizeOf(context).width < 700;
    final snap = TrailerMaintenanceEvaluator.evaluate(trailer, sessionTrips: sessionTrips);

    final (Color statusColor, IconData statusIcon) = switch (snap.severity) {
      TrailerInspectionSeverity.vencido => (Colors.redAccent, Icons.error_outline),
      TrailerInspectionSeverity.critico => (Colors.orangeAccent, Icons.priority_high),
      TrailerInspectionSeverity.proximo => (Colors.amber, Icons.warning_amber_outlined),
      TrailerInspectionSeverity.alDia => (context.palette.successText, Icons.verified_outlined),
      TrailerInspectionSeverity.sinConfigurar => (Colors.grey, Icons.help_outline),
    };

    final opLabel = switch (trailer.estadoOperativo.trim().toLowerCase()) {
      'en_taller' => 'En Taller',
      'fuera_servicio' => 'Fuera de Servicio',
      _ => 'Disponible',
    };

    return AnimatedContainer(
      key: Key('maintenance_trailer_card_${trailer.patente}'),
      duration: const Duration(milliseconds: 300),
      padding: EdgeInsets.all(isNarrow ? 14 : 20),
      decoration: BoxDecoration(
        color: context.palette.bgSurface,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(
          color: (snap.severity == TrailerInspectionSeverity.vencido ||
                  snap.severity == TrailerInspectionSeverity.critico)
              ? statusColor.withValues(alpha: 0.45)
              : context.palette.borderSubtle.withValues(alpha: 0.45),
          width: (snap.severity == TrailerInspectionSeverity.vencido ||
                  snap.severity == TrailerInspectionSeverity.critico)
              ? 1.5
              : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: EdgeInsets.all(isNarrow ? 10 : 12),
                decoration: BoxDecoration(
                  color: context.palette.infoSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.rv_hookup_outlined, color: context.palette.infoText, size: isNarrow ? 20 : 24),
              ),
              SizedBox(width: isNarrow ? 12 : 16),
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
                          trailer.patente,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: context.palette.textPrimary,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: context.palette.infoSoft,
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            'RAMPLA',
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w800,
                              color: context.palette.infoText,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: context.palette.bgSurfaceElevated,
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(color: context.palette.borderSubtle),
                          ),
                          child: Text(
                            opLabel,
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                              color: context.palette.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        trailer.subtipoRampla ?? 'Semirremolque',
                        if ((trailer.tractoVinculadoPatente ?? '').trim().isNotEmpty)
                          'Tracto habitual: ${trailer.tractoVinculadoPatente}'
                        else
                          'Pool libre',
                      ].join(' · '),
                      style: TextStyle(fontSize: 12, color: Colors.grey[500]),
                    ),
                    if (trailer.tieneEquipoAuxiliar)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          '❄️ ${trailer.tipoEquipoAuxiliar ?? 'Auxiliar'} · Horómetro: ${trailer.horometroActualAuxiliar != null ? '${trailer.horometroActualAuxiliar!.toStringAsFixed(1)} h' : 'Sin registro'}',
                          style: TextStyle(fontSize: 11, color: context.palette.infoText, fontWeight: FontWeight.w600),
                        ),
                      ),
                  ],
                ),
              ),
              if (!isNarrow) ...[
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: statusColor.withValues(alpha: 0.35)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(statusIcon, size: 13, color: statusColor),
                      const SizedBox(width: 5),
                      Text(
                        snap.statusLabel,
                        style: TextStyle(color: statusColor, fontWeight: FontWeight.bold, fontSize: 11),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
              ],
              IconButton(
                icon: const Icon(Icons.edit_note, color: Colors.grey),
                tooltip: 'Gestionar documentación e inspección de rampla',
                onPressed: () => _showEditMaintenanceDialog(context, ref, trailer),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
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
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'Inspección y Documentación de Rampla',
                      style: TextStyle(
                        color: context.palette.textPrimary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (isNarrow)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                        decoration: BoxDecoration(
                          color: statusColor.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: statusColor.withValues(alpha: 0.35)),
                        ),
                        child: Text(
                          snap.statusLabel,
                          style: TextStyle(color: statusColor, fontWeight: FontWeight.bold, fontSize: 10.5),
                        ),
                      ),
                    if (snap.coupledTripsInSession > 0)
                      Text(
                        '· ${snap.coupledTripsInSession} viajes acoplados (${NumberFormat('#,##0.0', 'es_CL').format(snap.inheritedKmInSession)} km heredados en sesión)',
                        style: TextStyle(color: context.palette.infoText, fontSize: 11, fontWeight: FontWeight.w600),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: snap.documents.map((doc) {
                    final Color chipColor;
                    final String detail;
                    if (!doc.isConfigured) {
                      chipColor = Colors.grey;
                      detail = 'Sin fecha';
                    } else if (doc.isExpired) {
                      chipColor = Colors.redAccent;
                      detail = 'Vencido (${-doc.diasRestantes!}d)';
                    } else if (doc.isCritical) {
                      chipColor = Colors.orangeAccent;
                      detail = doc.diasRestantes == 0
                          ? 'Vence HOY'
                          : '${doc.diasRestantes}d (${DateFormat('dd/MM').format(doc.fechaVencimiento!)})';
                    } else if (doc.isExpiringSoon) {
                      chipColor = Colors.amber;
                      detail = '${doc.diasRestantes}d (${DateFormat('dd/MM').format(doc.fechaVencimiento!)})';
                    } else {
                      chipColor = context.palette.successText;
                      detail = DateFormat('dd/MM/yyyy').format(doc.fechaVencimiento!);
                    }
                    return Container(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                      decoration: BoxDecoration(
                        color: chipColor.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: chipColor.withValues(alpha: 0.35)),
                      ),
                      child: Text(
                        '${doc.nombre}: $detail',
                        style: TextStyle(
                          color: chipColor,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
          VehiclePreventiveCountersStrip(
            vehicle: trailer,
            statuses: MantenimientoEngineService.evaluatePreventiveCounters(
              trailer,
              sessionTrips: sessionTrips,
            ),
            onManageTires: () => showTireAxleDialog(context, ref, vehicle: trailer),
          ),
        ],
      ),
    );
  }

  /// Barra de progreso con gradiente de colores que refleja las zonas de alerta.
  Widget _buildProgressBar(double progress, Color currentColor) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return Stack(
          children: [
            // Fondo de la barra
            Container(
              height: 10,
              decoration: BoxDecoration(
                color: context.palette.borderSubtle.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(5),
              ),
            ),
            // Marcas de zona (lineas sutiles en 50%, 75%, 90%)
            Positioned(
              left: width * 0.5,
              top: 0,
              child: Container(width: 1, height: 10, color: context.palette.borderSubtle.withValues(alpha: 0.45)),
            ),
            Positioned(
              left: width * 0.75,
              top: 0,
              child: Container(width: 1, height: 10, color: context.palette.borderSubtle.withValues(alpha: 0.45)),
            ),
            Positioned(
              left: width * 0.9,
              top: 0,
              child: Container(width: 1, height: 10, color: context.palette.borderSubtle.withValues(alpha: 0.45)),
            ),
            // Barra de progreso proporcional según zona (Verde <70%, Ámbar 70-90%, Rojo >90%)
            AnimatedContainer(
              duration: const Duration(milliseconds: 500),
              curve: Curves.easeOut,
              height: 10,
              width: width * progress,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(5),
                color: currentColor,
                boxShadow: [
                  BoxShadow(color: currentColor.withValues(alpha: 0.45), blurRadius: 6, spreadRadius: 0),
                ],
              ),
            ),
            // Indicador de posición actual (puntero)
            if (progress > 0.02 && progress < 0.98)
              Positioned(
                left: (width * progress) - 4,
                top: -2,
                child: Container(
                  width: 8,
                  height: 14,
                  decoration: BoxDecoration(
                    color: currentColor,
                    borderRadius: BorderRadius.circular(3),
                    boxShadow: [BoxShadow(color: currentColor.withValues(alpha: 0.6), blurRadius: 4)],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  void _showEditMaintenanceDialog(BuildContext context, WidgetRef ref, VehicleModel vehicle) async {
    double currentOdToUse = vehicle.currentOdometer;

    // Semirremolques no tienen odómetro ni cambio de aceite: evitar lectura innecesaria a `jornadas`.
    if (!vehicle.isSemirremolque) {
      unawaited(
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (_) => const Center(child: CircularProgressIndicator(color: Colors.orange)),
        ),
      );

      final latestOdometer = await ref
          .read(adminRepositoryProvider)
          .getLatestOdometerForVehicle(vehicle.idEmpresa, vehicle.patente);
      currentOdToUse = latestOdometer ?? vehicle.currentOdometer;

      if (!context.mounted) return;
      Navigator.of(context).pop();
    }

    final lastServiceCtrl = TextEditingController(text: (vehicle.lastServiceOdometer ?? vehicle.currentOdometer).toStringAsFixed(0));
    final odometerCtrl = TextEditingController(text: currentOdToUse.toStringAsFixed(0));
    final previousInterval = (vehicle.nextOilChangeKm != null && vehicle.lastServiceOdometer != null)
        ? (vehicle.nextOilChangeKm! - vehicle.lastServiceOdometer!).toStringAsFixed(0)
        : '15000';
    final intervalCtrl = TextEditingController(text: previousInterval);

    DateTime? rtDate = vehicle.rtExpirationDate;
    DateTime? soapDate = vehicle.soapExpirationDate;
    DateTime? permisoDate = vehicle.permisoExpirationDate;

    unawaited(
      showDialog(
        context: context,
        builder: (context) => StatefulBuilder(
        builder: (context, setState) {
          final lastService = NumberUtils.parseClpInt(lastServiceCtrl.text)?.toDouble() ??
              (vehicle.lastServiceOdometer ?? vehicle.currentOdometer);
          final interval = NumberUtils.parseClpInt(intervalCtrl.text)?.toDouble() ?? 15000;
          final calculatedNextKm = lastService + interval;

          return AlertDialog(
            backgroundColor: context.palette.bgSurface,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Row(
              children: [
                Icon(
                  vehicle.isSemirremolque ? Icons.rv_hookup_outlined : Icons.build_circle_outlined,
                  color: vehicle.isSemirremolque ? context.palette.infoText : Colors.orange,
                  size: 22,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    vehicle.isSemirremolque
                        ? 'Documentación Rampla: ${vehicle.patente}'
                        : 'Mantenimiento: ${vehicle.patente}',
                    style: TextStyle(color: context.palette.textPrimary, fontSize: 16),
                  ),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!vehicle.isSemirremolque) ...[
                    // ── Sección cambio de aceite ──
                    const Text(
                      'CAMBIO DE ACEITE',
                      style: TextStyle(color: Colors.orange, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1.5),
                    ),
                    const SizedBox(height: 12),
                    _buildField('Último Cambio de Aceite (km)', lastServiceCtrl, Icons.history,
                      onChanged: (_) => setState(() {})),
                    const SizedBox(height: 12),
                    _buildField('Kilometraje Actual (Chofer)', odometerCtrl, Icons.speed,
                      onChanged: (_) => setState(() {})),
                    const SizedBox(height: 12),
                    _buildField('Kilómetros para próximo cambio', intervalCtrl, Icons.loop,
                      hint: 'Ej: 15000',
                      onChanged: (_) => setState(() {})),
                    const SizedBox(height: 12),
                    // Vista previa del cálculo automático
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Colors.orange.withValues(alpha: 0.05),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.orange.withValues(alpha: 0.2)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.auto_fix_high, color: Colors.orange, size: 16),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text('Próximo cambio calculado automáticamente:', style: TextStyle(color: Colors.grey, fontSize: 11)),
                                const SizedBox(height: 4),
                                Text(
                                  '${NumberFormat('#,###').format(calculatedNextKm.round())} km',
                                  style: const TextStyle(color: Colors.orange, fontWeight: FontWeight.bold, fontSize: 16),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    Divider(color: context.palette.borderSubtle),
                    const SizedBox(height: 16),
                  ],
                  // ── Sección documentación ──
                  Text(
                    vehicle.isSemirremolque
                        ? 'DOCUMENTACIÓN E INSPECCIÓN DE RAMPLA'
                        : 'DOCUMENTACIÓN DEL VEHÍCULO',
                    style: const TextStyle(color: Colors.grey, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1.5),
                  ),
                  const SizedBox(height: 12),
                  _buildDatePicker(context, 'Vencimiento Rev. Técnica', rtDate, (d) => setState(() => rtDate = d)),
                  _buildDatePicker(context, 'Vencimiento SOAP', soapDate, (d) => setState(() => soapDate = d)),
                  _buildDatePicker(context, 'Vencimiento Permiso Circ.', permisoDate, (d) => setState(() => permisoDate = d)),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancelar', style: TextStyle(color: Colors.grey)),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.orange,
                  foregroundColor: Colors.black,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () async {
                  final VehicleModel updated;
                  if (vehicle.isSemirremolque) {
                    updated = vehicle.copyWith(
                      rtExpirationDate: rtDate,
                      soapExpirationDate: soapDate,
                      permisoExpirationDate: permisoDate,
                    );
                  } else {
                    final newLastService = NumberUtils.parseClpInt(lastServiceCtrl.text)?.toDouble() ??
                        (vehicle.lastServiceOdometer ?? currentOdToUse);
                    final newCurrent = NumberUtils.parseClpInt(odometerCtrl.text)?.toDouble() ?? currentOdToUse;
                    final newInterval = NumberUtils.parseClpInt(intervalCtrl.text)?.toDouble() ?? 15000;
                    final newNextKm = newLastService + newInterval;
                    updated = vehicle.copyWith(
                      currentOdometer: newCurrent,
                      nextOilChangeKm: newNextKm,
                      lastServiceOdometer: newLastService,
                      rtExpirationDate: rtDate,
                      soapExpirationDate: soapDate,
                      permisoExpirationDate: permisoDate,
                    );
                  }
                  await ref.read(adminRepositoryProvider).updateVehicle(updated);
                  if (context.mounted) Navigator.pop(context);
                },
                icon: const Icon(Icons.save_outlined, size: 16),
                label: const Text('Guardar', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          );
        },
      ),
      ).whenComplete(() {
        lastServiceCtrl.dispose();
        odometerCtrl.dispose();
        intervalCtrl.dispose();
      }),
    );
  }

  Widget _buildField(String label, TextEditingController ctrl, IconData icon,
      {String? hint, void Function(String)? onChanged}) {
    return Builder(
      builder: (context) => TextField(
        controller: ctrl,
        keyboardType: TextInputType.number,
        style: TextStyle(color: context.palette.textPrimary),
        onChanged: onChanged,
        decoration: InputDecoration(
          labelText: label,
          labelStyle: TextStyle(color: context.palette.textSecondary, fontSize: 13),
          hintText: hint,
          hintStyle: TextStyle(color: context.palette.textMuted),
          prefixIcon: Icon(icon, size: 18, color: context.palette.textSecondary),
          filled: true,
          fillColor: context.palette.bgSurfaceElevated,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: context.palette.borderSubtle)),
          focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: context.palette.accent)),
        ),
      ),
    );
  }

  Widget _buildDatePicker(BuildContext context, String label, DateTime? date, Function(DateTime) onPick) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(label, style: TextStyle(color: Colors.grey, fontSize: 13)),
      subtitle: Text(
        date != null ? DateFormat('dd/MM/yyyy').format(date) : 'No configurado',
        style: TextStyle(color: date != null ? context.palette.textPrimary : context.palette.textMuted),
      ),
      trailing: const Icon(Icons.calendar_month, color: Colors.grey, size: 18),
      onTap: () async {
        final picked = await showHeirlogDatePicker(
          context: context,
          initialDate: date ?? DateTime.now(),
          firstDate: DateTime(2020),
          lastDate: DateTime(2032),
        );
        if (picked != null) onPick(picked);
      },
    );
  }
}

class _IncidenciasTab extends ConsumerWidget {
  const _IncidenciasTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final incidenciasAsync = ref.watch(adminIncidenciasProvider);
    final vehicles = ref.watch(adminVehiclesProvider).value ?? [];
    final isNarrow = MediaQuery.sizeOf(context).width < 700;

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: isNarrow ? 16 : 40, vertical: isNarrow ? 14 : 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Control de Taller e Incidencias',
                style: TextStyle(
                  color: context.palette.textPrimary,
                  fontSize: isNarrow ? 16 : 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.orange,
                  foregroundColor: Colors.black,
                  padding: EdgeInsets.symmetric(horizontal: isNarrow ? 12 : 16, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Ingresar Mantención / Taller', style: TextStyle(fontWeight: FontWeight.bold)),
                onPressed: () => showCreateIncidenciaDialog(context, ref, vehicles),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Expanded(
            child: incidenciasAsync.when(
        loading: () => Center(child: CircularProgressIndicator(color: context.palette.textPrimary)),
        error: (e, s) => Center(child: Text('Error: $e', style: const TextStyle(color: Colors.red))),
        data: (incidencias) => _buildIncidenciasList(context, ref, incidencias),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildIncidenciasList(BuildContext context, WidgetRef ref, List<IncidenciaModel> incidencias) {
    if (incidencias.isEmpty) {
      return const Center(child: Text('No hay reportes de conductores', style: TextStyle(color: Colors.grey)));
    }

    return ListView.separated(
      itemCount: incidencias.length,
      separatorBuilder: (context, index) => const SizedBox(height: 16),
      itemBuilder: (context, index) => _buildIncidenciaCard(context, ref, incidencias[index]),
    );
  }

  Widget _buildIncidenciaCard(BuildContext context, WidgetRef ref, IncidenciaModel incidencia) {
    final color = incidencia.estado == 'Pendiente' ? Colors.redAccent : (incidencia.estado == 'En Taller' ? Colors.orangeAccent : context.palette.successText);
    final isNarrow = MediaQuery.sizeOf(context).width < 700;
    
    return Container(
      padding: EdgeInsets.all(isNarrow ? 14 : 20),
      decoration: BoxDecoration(
        color: context.palette.bgSurface,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: context.palette.borderSubtle.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(8)),
                    child: Text(incidencia.tipo, style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 12)),
                  ),
                  Text(incidencia.vehiclePatente, style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold)),
                ],
              ),
              Text(DateFormat('dd/MM HH:mm').format(incidencia.fecha), style: const TextStyle(color: Colors.grey, fontSize: 12)),
            ],
          ),
          const SizedBox(height: 12),
          Text(incidencia.descripcion, style: TextStyle(color: context.palette.textSecondary)),
          if (incidencia.fechaIngresoTaller != null || incidencia.fechaResolucion != null) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                if (incidencia.fechaIngresoTaller != null)
                  Text(
                    'Ingreso taller: ${DateFormat('dd/MM HH:mm').format(incidencia.fechaIngresoTaller!)}',
                    style: const TextStyle(color: Colors.orangeAccent, fontSize: 11),
                  ),
                if (incidencia.fechaResolucion != null)
                  Text(
                    'Resuelto: ${DateFormat('dd/MM HH:mm').format(incidencia.fechaResolucion!)}',
                    style: TextStyle(color: context.palette.successText, fontSize: 11),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.person_outline, color: Colors.grey[600], size: 14),
                  const SizedBox(width: 6),
                  Text(incidencia.choferNombre, style: TextStyle(color: Colors.grey[600], fontSize: 12)),
                ],
              ),
              _buildActionButtons(context, ref, incidencia),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildActionButtons(BuildContext context, WidgetRef ref, IncidenciaModel incidencia) {
    if (incidencia.estado == 'Solucionado') return Icon(Icons.check_circle, color: context.palette.successText, size: 20);
    final vehicles = ref.read(adminVehiclesProvider).value ?? const <VehicleModel>[];

    return Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        if (vehicles.isNotEmpty)
          TextButton.icon(
            key: Key('incidencia_promote_ot_${incidencia.id}'),
            onPressed: () async {
              final created = await showCreateOrPromoteWorkOrderDialog(
                context,
                ref,
                vehicles: vehicles,
                origenIncidencia: incidencia,
              );
              if (created != null && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('✓ Orden de Trabajo ${created.id} creada para ${created.vehicleId}.'),
                    backgroundColor: const Color(0xFF059669),
                  ),
                );
              }
            },
            icon: const Icon(Icons.assignment_add, size: 15),
            label: const Text('Crear OT', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
          ),
        if (incidencia.estado == 'Pendiente')
          TextButton(
            onPressed: () => ref.read(adminRepositoryProvider).updateIncidenciaEstado(incidencia.id, 'En Taller'),
            child: const Text('Mover a Taller', style: TextStyle(color: Colors.orangeAccent, fontSize: 12)),
          ),
        TextButton(
          onPressed: () => _showConvertToExpenseDialog(context, ref, incidencia),
          child: const Text('Convertir en Gasto', style: TextStyle(color: Colors.blueAccent, fontSize: 12)),
        ),
        TextButton(
          onPressed: () => ref.read(adminRepositoryProvider).updateIncidenciaEstado(incidencia.id, 'Solucionado'),
          child: const Text('Solucionado (Sin Gasto)', style: TextStyle(color: Colors.grey, fontSize: 12)),
        ),
      ],
    );
  }

  void _showConvertToExpenseDialog(BuildContext context, WidgetRef ref, IncidenciaModel incidencia) {
    final amountCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.palette.bgSurface,
        title: Text('Convertir Reporte a Gasto', style: TextStyle(color: context.palette.textPrimary)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Reporte: ${incidencia.descripcion}', style: TextStyle(color: Colors.grey, fontSize: 13)),
            SizedBox(height: 16),
            Text('Ingresa el monto gastado en esta reparación:', style: TextStyle(color: context.palette.textPrimary)),
            SizedBox(height: 12),
            TextField(
              controller: amountCtrl,
              keyboardType: TextInputType.number,
              style: TextStyle(color: context.palette.textPrimary),
              decoration: InputDecoration(
                labelText: 'Monto Total (\$)',
                labelStyle: const TextStyle(color: Colors.grey),
                filled: true,
                fillColor: context.palette.bgSurfaceElevated,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar', style: TextStyle(color: Colors.grey))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.blueAccent, foregroundColor: Colors.white),
            onPressed: () async {
              final amount = NumberUtils.parseClpInt(amountCtrl.text)?.toDouble();
              if (amount == null || amount <= 0) return;
              
              await ref.read(adminRepositoryProvider).convertIncidenciaToExpense(incidencia, amount);
              if (ctx.mounted) {
                Navigator.pop(ctx);
                ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('Gasto registrado y reporte solucionado'), backgroundColor: Colors.green));
              }
            },
            child: const Text('Confirmar y Guardar'),
          ),
        ],
      ),
    ).whenComplete(() {
      amountCtrl.dispose();
    });
  }
}
