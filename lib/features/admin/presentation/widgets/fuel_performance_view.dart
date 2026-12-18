import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/admin/domain/services/fuel_performance_service.dart';
import 'package:bitacora/core/utils/number_utils.dart';
import 'package:bitacora/core/utils/tms_backbone.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'admin_responsive_header.dart';
import 'web_expense_form_dialog.dart';

class FuelPerformanceView extends ConsumerStatefulWidget {
  const FuelPerformanceView({super.key});

  @override
  ConsumerState<FuelPerformanceView> createState() => _FuelPerformanceViewState();
}

class _FuelPerformanceViewState extends ConsumerState<FuelPerformanceView> {
  String? _selectedVehicleId; // null = Flota Completa

  Future<void> _openFuelLoadDialog(
    List<VehicleModel> allVehicles, {
    String? vehicleId,
    String? destinoCombustible,
  }) async {
    final drivers = ref.read(choferesProvider).value ?? const [];
    final trips = ref.read(monthlyTripsProvider).value ?? const [];
    await WebExpenseFormDialog.show(
      context: context,
      vehicles: allVehicles,
      drivers: drivers,
      trips: trips,
      initialType: 'Combustible',
      initialVehicleId: vehicleId,
      initialDestinoCombustible: destinoCombustible,
    );
  }

  @override
  Widget build(BuildContext context) {
    final vehiclesAsync = ref.watch(adminVehiclesProvider);
    final expensesAsync = ref.watch(recentFuelExpensesProvider);
    final configAsync = ref.watch(companyConfigProvider);

    final allVehicles = vehiclesAsync.value ?? [];
    final vehicles = allVehicles.where((v) => v.isTractocamion).toList();
    final auxUnits = allVehicles.where((v) => v.tieneEquipoAuxiliar).toList();
    final allExpenses = expensesAsync.value ?? [];
    final config = configAsync.value;
    final dieselPrice = TmsBackbone.resolveDieselNetoPrice(
      refDate: DateTime.now(),
      vehicleIdOrPlate: _selectedVehicleId,
      vehicles: vehicles,
      fuelExpenses: allExpenses,
      config: config,
    );

    return Scaffold(
      backgroundColor: context.palette.bgSurfaceElevated,
      body: Padding(
        padding: EdgeInsets.all(MediaQuery.sizeOf(context).width < 1100 ? 20.0 : 32.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // HEADER & SELECTOR DE UNIDAD / FLOTA
            AdminResponsiveHeader(
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.local_gas_station, color: context.palette.successText, size: 28),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Rendimiento & Estanque Digital',
                          style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold, color: context.palette.textPrimary),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Monitoreo quirúrgico de combustible, autonomía y equipos de refrigeración auxiliar.',
                    style: TextStyle(color: Colors.grey, fontSize: 13),
                  ),
                ],
              ),
              actions: [
                ElevatedButton.icon(
                  onPressed: () => _openFuelLoadDialog(
                    allVehicles,
                    vehicleId: _selectedVehicleId,
                  ),
                  icon: const Icon(Icons.local_gas_station_rounded, size: 17),
                  label: const Text(
                    'Registrar Carga Diésel',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: context.palette.successText,
                    foregroundColor: Colors.black,
                    elevation: 0,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  ),
                ),
                // Selector Unidad vs Flota
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                  decoration: BoxDecoration(
                    color: context.palette.bgSurfaceElevated,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: context.palette.borderSubtle),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String?>(
                      value: vehicles.any((v) => v.id == _selectedVehicleId) ? _selectedVehicleId : null,
                      dropdownColor: context.palette.bgSurfaceElevated,
                      hint: Text('🌟 Toda la Flota (Consolidado)', style: TextStyle(color: context.palette.textPrimary)),
                      items: [
                        DropdownMenuItem<String?>(
                          value: null,
                          child: Text(
                            '🌟 Toda la Flota (Consolidado)',
                            style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold),
                          ),
                        ),
                        ...vehicles.map(
                          (v) => DropdownMenuItem<String?>(
                            value: v.id,
                            child: Text(
                              '${v.patente} · ${v.marca ?? ''} ${v.modelo ?? ''}',
                              style: TextStyle(color: context.palette.textPrimary),
                            ),
                          ),
                        ),
                      ],
                      onChanged: (val) {
                        setState(() => _selectedVehicleId = val);
                      },
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 28),

            // CONTENIDO PRINCIPAL
            Expanded(
              child: (_selectedVehicleId == null || !vehicles.any((v) => v.id == _selectedVehicleId))
                  ? _buildFleetSummaryView(allVehicles, vehicles, auxUnits, allExpenses, dieselPrice)
                  : _buildSingleVehicleView(
                      allVehicles,
                      vehicles.firstWhere((v) => v.id == _selectedVehicleId, orElse: () => vehicles.first),
                      allExpenses,
                      dieselPrice,
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// VISTA 1: TODA LA FLOTA CONSOLIDADA
  Widget _buildFleetSummaryView(
    List<VehicleModel> allVehicles,
    List<VehicleModel> vehicles,
    List<VehicleModel> auxUnits,
    List<ExpenseModel> allExpenses,
    double dieselPrice,
  ) {
    final summary = FuelPerformanceService.calculateFleetSummary(
      vehicles: vehicles,
      allExpenses: allExpenses,
      currentDieselNeto: dieselPrice,
    );

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // TARJETAS KPIS SUPERIORES
          Row(
            children: [
              _buildKpiCard(
                title: 'PETRÓLEO EN ESTANQUES',
                value: '\$ ${NumberUtils.formatCurrency(summary.totalMoneyInTanksClp)}',
                subtitle: '${summary.totalFleetCurrentLitros.toStringAsFixed(0)} Litros activos en la calle',
                icon: Icons.savings_outlined,
                color: context.palette.successText,
              ),
              const SizedBox(width: 16),
              _buildKpiCard(
                title: 'NIVEL PROMEDIO FLOTA',
                value: '${summary.fleetAveragePercentage.toStringAsFixed(1)}%',
                subtitle: '${summary.calibratedVehicles}/${summary.totalVehicles} calibradas · Cap: ${summary.totalFleetCapacityLitros.toStringAsFixed(0)} Lts',
                icon: Icons.speed,
                color: summary.fleetAveragePercentage < 30 ? Colors.redAccent : context.palette.infoText,
              ),
              const SizedBox(width: 16),
              _buildKpiCard(
                title: 'DÉFICIT PARA 100% FLOTA',
                value: '\$ ${NumberUtils.formatCurrency(summary.moneyNeededToFullClp)}',
                subtitle: 'Faltan ${summary.litersToFullFleet.toStringAsFixed(0)} Lts para llenar todo',
                icon: Icons.local_gas_station,
                color: Colors.orangeAccent,
              ),
              const SizedBox(width: 16),
              _buildKpiCard(
                title: 'ALERTAS DE RESERVA',
                value: '${summary.lowFuelAlertsCount}',
                subtitle: summary.lowFuelAlertsCount > 0 ? 'Unidades en zona de riesgo' : 'Flota con combustible óptimo',
                icon: Icons.warning_amber_rounded,
                color: summary.lowFuelAlertsCount > 0 ? Colors.redAccent : Colors.grey,
              ),
            ],
          ),
          SizedBox(height: 28),

          // TABLA RESUMEN POR CAMIÓN
          Container(
            padding: EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: context.palette.bgSurfaceElevated,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: context.palette.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Estado del Estanque Principal por Unidad Motorizada',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: context.palette.textPrimary),
                ),
                SizedBox(height: 16),
                ListView.separated(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: vehicles.length,
                  separatorBuilder: (context, index) => Divider(color: context.palette.borderSubtle),
                  itemBuilder: (ctx, i) {
                    final v = vehicles[i];
                    final vExpenses = allExpenses.where((e) => TmsBackbone.matchesVehicle(e.vehicleId, v)).toList();
                    final tank = FuelPerformanceService.calculateVehicleTankState(
                      vehicle: v,
                      vehicleExpenses: vExpenses,
                      currentOdometer: v.currentOdometer,
                      currentDieselNeto: dieselPrice,
                    );

                    return InkWell(
                      onTap: () => setState(() => _selectedVehicleId = v.id),
                      borderRadius: BorderRadius.circular(10),
                      child: Padding(
                        padding: EdgeInsets.symmetric(vertical: 12.0, horizontal: 8.0),
                        child: Row(
                          children: [
                            Container(
                              padding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              decoration: BoxDecoration(
                                color: context.palette.borderSubtle,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                v.patente,
                                style: TextStyle(fontWeight: FontWeight.bold, color: context.palette.textPrimary, fontSize: 14),
                              ),
                            ),
                            const SizedBox(width: 16),
                            Expanded(
                              flex: 2,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('${v.marca ?? ''} ${v.modelo ?? ''}', style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.w500)),
                                  Text(
                                    v.tieneEquipoAuxiliar
                                        ? '❄️ Aux: ${v.identificadorAuxiliar ?? 'Thermo'} | Ralentí: ${v.consumoRalentiLitrosHora.toStringAsFixed(1)} L/h'
                                        : 'Ralentí: ${v.consumoRalentiLitrosHora.toStringAsFixed(1)} L/h (Alerta >${v.maxMinutosRalentiAlerta}m)',
                                    style: const TextStyle(fontSize: 11, color: Colors.grey),
                                  ),
                                ],
                              ),
                            ),
                            Expanded(
                              flex: 3,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(
                                        tank.isCalibrated
                                            ? '${tank.currentLitros.toStringAsFixed(0)} / ${tank.capacityLitros.toStringAsFixed(0)} Lts'
                                            : 'Requiere Calibración',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.bold,
                                          color: tank.isCalibrated ? context.palette.textPrimary : context.palette.accentText,
                                        ),
                                      ),
                                      if (tank.isCalibrated)
                                        Text('${tank.percentage.toStringAsFixed(0)}%', style: TextStyle(fontSize: 12, color: Colors.grey)),
                                    ],
                                  ),
                                  SizedBox(height: 6),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(4),
                                    child: LinearProgressIndicator(
                                      value: tank.isCalibrated ? (tank.percentage / 100.0).clamp(0.0, 1.0) : 0.05,
                                      backgroundColor: context.palette.borderSubtle,
                                      valueColor: AlwaysStoppedAnimation<Color>(
                                        !tank.isCalibrated
                                            ? Colors.orangeAccent
                                            : tank.percentage < 25
                                                ? Colors.redAccent
                                                : tank.percentage < 50
                                                    ? Colors.amber
                                                    : context.palette.successText,
                                      ),
                                      minHeight: 8,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 24),
                            Expanded(
                              flex: 2,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(
                                    tank.isCalibrated ? '~${tank.estimatedAutonomyKm.toStringAsFixed(0)} KM' : '--',
                                    style: TextStyle(fontWeight: FontWeight.bold, color: context.palette.infoText, fontSize: 15),
                                  ),
                                  Text('Autonomía Est.', style: TextStyle(fontSize: 11, color: Colors.grey)),
                                ],
                              ),
                            ),
                            SizedBox(width: 16),
                            Icon(Icons.chevron_right, color: context.palette.textMuted),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),

          if (auxUnits.isNotEmpty) ...[
            const SizedBox(height: 24),
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: context.palette.bgSurfaceElevated,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: context.palette.borderSubtle),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.ac_unit, color: context.palette.infoText, size: 20),
                          const SizedBox(width: 8),
                          Text(
                            'Equipos Auxiliares (Genset / Frío)',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: context.palette.textPrimary,
                            ),
                          ),
                        ],
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _openFuelLoadDialog(
                          allVehicles,
                          vehicleId: auxUnits.first.id,
                          destinoCombustible: 'AUXILIAR',
                        ),
                        icon: Icon(Icons.local_gas_station_rounded, size: 15, color: context.palette.infoText),
                        label: Text(
                          'Cargar Diésel Auxiliar',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: context.palette.infoText),
                        ),
                        style: OutlinedButton.styleFrom(
                          side: BorderSide(color: context.palette.infoText.withValues(alpha: 0.45)),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Estanques independientes medidos por horómetro (sin afectar KPIs del estanque principal).',
                    style: TextStyle(color: context.palette.textMuted, fontSize: 12),
                  ),
                  const SizedBox(height: 16),
                  ListView.separated(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: auxUnits.length,
                    separatorBuilder: (context, index) => Divider(color: context.palette.borderSubtle),
                    itemBuilder: (ctx, i) {
                      final u = auxUnits[i];
                      final uExpenses = allExpenses
                          .where((e) => TmsBackbone.matchesVehicle(e.vehicleId, u))
                          .toList();
                      final aux = FuelPerformanceService.calculateAuxiliaryTankMetrics(
                        vehicle: u,
                        vehicleExpenses: uExpenses,
                      );
                      final pctNorm = aux.isCalibrated ? (aux.percentage / 100.0).clamp(0.0, 1.0) : 0.05;
                      final barColor = !aux.isCalibrated
                          ? Colors.orangeAccent
                          : (aux.lowFuelAlert ? Colors.redAccent : context.palette.infoText);

                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10.0, horizontal: 6.0),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              decoration: BoxDecoration(
                                color: context.palette.infoSoft,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: context.palette.infoText.withValues(alpha: 0.35)),
                              ),
                              child: Text(
                                u.patente,
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: context.palette.infoText,
                                  fontSize: 13.5,
                                ),
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              flex: 2,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${u.isSemirremolque ? (u.subtipoRampla ?? 'Rampla') : u.subtipoVehiculo} · ${u.tipoEquipoAuxiliar ?? u.identificadorAuxiliar ?? 'Auxiliar'}',
                                    style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.w600, fontSize: 13),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Consumo: ${aux.effectiveLph.toStringAsFixed(1)} L/h${aux.lastRealLph != null ? ' (Real: ${aux.lastRealLph!.toStringAsFixed(1)} L/h)' : ''} · Horómetro: ${u.horometroActualAuxiliar != null ? '${u.horometroActualAuxiliar!.toStringAsFixed(1)} h' : 'Sin registro'}',
                                    style: TextStyle(fontSize: 11.5, color: context.palette.textSecondary),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 16),
                            Expanded(
                              flex: 3,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(
                                        aux.isCalibrated
                                            ? '${aux.currentLitros.toStringAsFixed(0)} / ${aux.capacityLitros.toStringAsFixed(0)} Lts'
                                            : 'Requiere Calibración (Full Tank)',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.bold,
                                          color: aux.isCalibrated
                                              ? context.palette.textPrimary
                                              : context.palette.accentText,
                                        ),
                                      ),
                                      if (aux.isCalibrated)
                                        Text(
                                          '${aux.percentage.toStringAsFixed(0)}%',
                                          style: TextStyle(fontSize: 12, color: context.palette.textSecondary),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(6),
                                    child: LinearProgressIndicator(
                                      value: pctNorm,
                                      minHeight: 8,
                                      backgroundColor: context.palette.borderSubtle,
                                      valueColor: AlwaysStoppedAnimation<Color>(barColor),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 24),
                            Expanded(
                              flex: 2,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(
                                    aux.isCalibrated ? '~${aux.autonomyHours.toStringAsFixed(0)} h' : '--',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: barColor,
                                      fontSize: 15,
                                    ),
                                  ),
                                  Text(
                                    !aux.isCalibrated
                                        ? 'Sin calibrar'
                                        : (aux.lowFuelAlert ? 'Reserva baja' : 'Autonomía Est.'),
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: aux.lowFuelAlert ? Colors.redAccent : Colors.grey,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            Tooltip(
                              message: 'Registrar carga diésel para ${u.patente} (Auxiliar)',
                              child: OutlinedButton.icon(
                                onPressed: () => _openFuelLoadDialog(
                                  allVehicles,
                                  vehicleId: u.id,
                                  destinoCombustible: 'AUXILIAR',
                                ),
                                icon: Icon(Icons.add_circle_outline, size: 14, color: context.palette.infoText),
                                label: Text('Cargar', style: TextStyle(fontSize: 11, color: context.palette.infoText)),
                                style: OutlinedButton.styleFrom(
                                  side: BorderSide(color: context.palette.infoText.withValues(alpha: 0.4)),
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  minimumSize: Size.zero,
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// VISTA 2: DETALLE QUIRÚRGICO DE UN CAMIÓN ESPECÍFICO
  Widget _buildSingleVehicleView(
    List<VehicleModel> allVehicles,
    VehicleModel vehicle,
    List<ExpenseModel> allExpenses,
    double dieselPrice,
  ) {
    final vExpenses = allExpenses.where((e) => TmsBackbone.matchesVehicle(e.vehicleId, vehicle)).toList();
    final tank = FuelPerformanceService.calculateVehicleTankState(
      vehicle: vehicle,
      vehicleExpenses: vExpenses,
      currentOdometer: vehicle.currentOdometer,
      currentDieselNeto: dieselPrice,
    );

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ESTANQUE DIGITAL PRINCIPAL
              Expanded(
                flex: 3,
                child: Container(
                  padding: EdgeInsets.all(28),
                  decoration: BoxDecoration(
                    color: context.palette.bgSurfaceElevated,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: context.palette.borderSubtle),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 12,
                        runSpacing: 10,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.local_shipping, color: context.palette.textPrimary, size: 24),
                              const SizedBox(width: 10),
                              Text(
                                'Estanque Camión (${vehicle.patente})',
                                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: context.palette.textPrimary),
                              ),
                            ],
                          ),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Container(
                                padding: EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  color: tank.isCalibrated ? Colors.green.withValues(alpha: 0.2) : Colors.orange.withValues(alpha: 0.2),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  tank.isCalibrated ? 'CALIBRADO AL TOPE' : 'PENDIENTE CALIBRACIÓN',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                    color: tank.isCalibrated ? context.palette.successText : Colors.orangeAccent,
                                  ),
                                ),
                              ),
                              ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: context.palette.successText,
                                  foregroundColor: AppTheme.isDark(context) ? Colors.black : Colors.white,
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                ),
                                icon: const Icon(Icons.local_gas_station_rounded, size: 14),
                                label: const Text('Cargar Diésel', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                                onPressed: () => _openFuelLoadDialog(
                                  allVehicles,
                                  vehicleId: vehicle.id,
                                  destinoCombustible: 'CAMION',
                                ),
                              ),
                              ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: context.palette.bgSurfaceElevated,
                                  foregroundColor: context.palette.textPrimary,
                                  side: BorderSide(color: context.palette.borderSubtle),
                                  padding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                ),
                                icon: Icon(Icons.tune, size: 14, color: context.palette.successText),
                                label: Text(tank.isCalibrated ? 'Re-calibrar' : 'Calibrar Estanque', style: const TextStyle(fontSize: 11)),
                                onPressed: () => _showCalibrationDialog(context, vehicle),
                              ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 28),

                      // MEDIDOR DIGITAL DE NIVEL
                      Center(
                        child: Column(
                          children: [
                            Text(
                              tank.isCalibrated ? '${tank.currentLitros.toStringAsFixed(0)} L' : '--',
                              style: TextStyle(
                                fontSize: 52,
                                fontWeight: FontWeight.w900,
                                color: tank.percentage < 25 ? context.palette.dangerText : context.palette.textPrimary,
                              ),
                            ),
                            Text(
                              tank.isCalibrated
                                  ? 'de ${tank.capacityLitros.toStringAsFixed(0)} Litros (${tank.percentage.toStringAsFixed(0)}%)'
                                  : 'Capacidad nominal: ${tank.capacityLitros.toStringAsFixed(0)} Litros',
                              style: TextStyle(fontSize: 14, color: Colors.grey),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(height: 24),

                      // BARRA DE NIVEL
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: LinearProgressIndicator(
                          value: tank.isCalibrated ? (tank.percentage / 100.0).clamp(0.0, 1.0) : 0.05,
                          backgroundColor: context.palette.borderSubtle,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            !tank.isCalibrated
                                ? Colors.orangeAccent
                                : tank.percentage < 25
                                    ? Colors.redAccent
                                    : tank.percentage < 50
                                        ? Colors.amber
                                        : context.palette.successText,
                          ),
                          minHeight: 16,
                        ),
                      ),
                      const SizedBox(height: 28),

                      // SUB-MÉTRICAS
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceAround,
                        children: [
                          _buildSubMetric('Autonomía Estimada', '~${tank.estimatedAutonomyKm.toStringAsFixed(0)} KM', context.palette.infoText),
                          _buildSubMetric(
                            'Rendimiento Efectivo',
                            '${tank.rendimientoEfectivo.toStringAsFixed(2)} km/L (Base: ${tank.expectedRendimiento.toStringAsFixed(2)})',
                            context.palette.textPrimary,
                          ),
                          _buildSubMetric('Consumo Ralentí', '${vehicle.consumoRalentiLitrosHora.toStringAsFixed(1)} L/h (Max ${vehicle.maxMinutosRalentiAlerta}m)', Colors.orangeAccent),
                          _buildSubMetric('Dinero en Estanque', '\$ ${NumberUtils.formatCurrency(tank.fuelValueClp)}', context.palette.successText),
                        ],
                      ),
                    ],
                  ),
                ),
              ),

              // ESTANQUE AUXILIAR (THERMO KING / GENSET) SI CORRESPONDE
              if (vehicle.tieneEquipoAuxiliar) ...[
                SizedBox(width: 20),
                Expanded(
                  flex: 2,
                  child: Container(
                    padding: EdgeInsets.all(28),
                    decoration: BoxDecoration(
                      color: context.palette.bgSurfaceElevated,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: context.palette.infoText.withValues(alpha: 0.3)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.ac_unit, color: context.palette.infoText, size: 24),
                            SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                vehicle.identificadorAuxiliar ?? 'Thermo King / Reefer',
                                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: context.palette.textPrimary),
                              ),
                            ),
                            OutlinedButton.icon(
                              onPressed: () => _openFuelLoadDialog(
                                allVehicles,
                                vehicleId: vehicle.id,
                                destinoCombustible: 'AUXILIAR',
                              ),
                              icon: Icon(Icons.local_gas_station_rounded, size: 14, color: context.palette.infoText),
                              label: Text('Cargar Aux', style: TextStyle(fontSize: 11, color: context.palette.infoText)),
                              style: OutlinedButton.styleFrom(
                                side: BorderSide(color: context.palette.infoText.withValues(alpha: 0.45)),
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                minimumSize: Size.zero,
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 28),
                        Center(
                          child: Column(
                            children: [
                              Text(
                                tank.auxIsCalibrated ? '${tank.auxCurrentLitros.toStringAsFixed(0)} L' : '--',
                                style: TextStyle(
                                  fontSize: 52,
                                  fontWeight: FontWeight.w900,
                                  color: tank.auxIsCalibrated ? context.palette.infoText : Colors.orangeAccent,
                                ),
                              ),
                              Text(
                                tank.auxIsCalibrated
                                    ? 'de ${tank.auxCapacityLitros.toStringAsFixed(0)} Litros (${tank.auxPercentage.toStringAsFixed(0)}%)'
                                    : 'Requiere Calibración Auxiliar (Full Tank)',
                                style: TextStyle(fontSize: 14, color: Colors.grey),
                              ),
                            ],
                          ),
                        ),
                        SizedBox(height: 24),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: LinearProgressIndicator(
                            value: tank.auxIsCalibrated ? (tank.auxPercentage / 100.0).clamp(0.0, 1.0) : 0.05,
                            backgroundColor: context.palette.borderSubtle,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              tank.auxIsCalibrated ? context.palette.infoText : Colors.orangeAccent,
                            ),
                            minHeight: 16,
                          ),
                        ),
                        const SizedBox(height: 28),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceAround,
                          children: [
                            _buildSubMetric(
                              'Autonomía Frío',
                              tank.auxIsCalibrated ? '~${tank.auxAutonomyHours.toStringAsFixed(1)} Horas' : '--',
                              context.palette.infoText,
                            ),
                            _buildSubMetric(
                              tank.auxLastRealLph != null ? 'Consumo Real (L/h)' : 'Consumo Teórico',
                              '${(tank.auxLastRealLph ?? vehicle.consumoHoraAuxiliar).toStringAsFixed(1)} L/h',
                              context.palette.textPrimary,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
          SizedBox(height: 28),

          // AUDITORÍA DE RENDIMIENTO: REAL VS COMPUTADOR A BORDO VS BASE
          Container(
            padding: EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: context.palette.bgSurfaceElevated,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: context.palette.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.query_stats, color: context.palette.successText, size: 22),
                            SizedBox(width: 10),
                            Text(
                              'Auditoría de Rendimiento: Real vs Computador a Bordo',
                              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: context.palette.textPrimary),
                            ),
                          ],
                        ),
                        SizedBox(height: 4),
                        Text(
                          'Contraste empírico (Full-to-Full) contra el computador de abordo (CAN Bus) y el parámetro base del camión.',
                          style: TextStyle(color: Colors.grey, fontSize: 12),
                        ),
                      ],
                    ),
                    if (tank.factorCorreccion != null)
                      Container(
                        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: context.palette.infoText.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: context.palette.infoText.withValues(alpha: 0.4)),
                        ),
                        child: Text(
                          'Factor de Calibración Tablero: ${tank.factorCorreccion!.toStringAsFixed(3)}x',
                          style: TextStyle(color: context.palette.infoText, fontWeight: FontWeight.bold, fontSize: 12),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 20),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // TILE 1: PARÁMETRO BASE
                    Expanded(
                      child: _buildComparisonTile(
                        title: '1. Parámetro Base Unidad',
                        kmPerLiter: '${vehicle.rendimientoKmPorLitro.toStringAsFixed(2)} km/L',
                        l100km: vehicle.rendimientoKmPorLitro > 0
                            ? '(${(100.0 / vehicle.rendimientoKmPorLitro).toStringAsFixed(1)} L/100km)'
                            : '(0.0 L/100km)',
                        subtitle: 'Valor teórico configurado para costeo y autonomía estimada.',
                        icon: Icons.tune,
                        accentColor: context.palette.textSecondary,
                      ),
                    ),
                    const SizedBox(width: 16),

                    // TILE 2: RENDIMIENTO REAL MEDIDO (FULL-TO-FULL)
                    Expanded(
                      child: _buildComparisonTile(
                        title: '2. Rendimiento Real Medido',
                        kmPerLiter: tank.lastRealRendimiento != null
                            ? '${tank.lastRealRendimiento!.toStringAsFixed(2)} km/L'
                            : 'Pendiente',
                        l100km: tank.lastRealL100km != null
                            ? '(${tank.lastRealL100km!.toStringAsFixed(1)} L/100km)'
                            : '(2do Full Tank)',
                        subtitle: tank.lastRealRendimiento != null
                            ? 'Calculado empíricamente por odómetro y litros en surtidor.'
                            : 'Requiere dos cargas Full Tank consecutivas para triangulación exacta.',
                        icon: Icons.verified,
                        accentColor: tank.lastRealRendimiento != null ? context.palette.successText : Colors.orangeAccent,
                        extraBadge: tank.lastRealRendimiento != null
                            ? Container(
                                padding: EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                decoration: BoxDecoration(
                                  color: context.palette.successText.withValues(alpha: 0.2),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text('EMPÍRICO', style: TextStyle(color: context.palette.successText, fontSize: 10, fontWeight: FontWeight.bold)),
                              )
                            : null,
                        actionButton: (tank.lastRealRendimiento != null &&
                                (tank.lastRealRendimiento! - vehicle.rendimientoKmPorLitro).abs() > 0.05)
                            ? SizedBox(
                                width: double.infinity,
                                child: ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: context.palette.successText,
                                    foregroundColor: Colors.black,
                                    padding: const EdgeInsets.symmetric(vertical: 8),
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                  ),
                                  icon: const Icon(Icons.sync_alt, size: 16),
                                  label: Text(
                                    'Aplicar ${tank.lastRealRendimiento!.toStringAsFixed(2)} km/L como Base',
                                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 11),
                                  ),
                                  onPressed: () => _applyNewBaseRendimiento(vehicle, tank.lastRealRendimiento!),
                                ),
                              )
                            : null,
                      ),
                    ),
                    const SizedBox(width: 16),

                    // TILE 3: COMPUTADOR A BORDO
                    Expanded(
                      child: _buildComparisonTile(
                        title: '3. Computador a Bordo (CAN)',
                        kmPerLiter: tank.onboardComputerKmPorLitro != null
                            ? '${tank.onboardComputerKmPorLitro!.toStringAsFixed(2)} km/L'
                            : 'Sin registro',
                        l100km: tank.onboardComputerL100km != null
                            ? '(${tank.onboardComputerL100km!.toStringAsFixed(1)} L/100km)'
                            : '-- L/100km',
                        subtitle: tank.onboardComputerL100km != null
                            ? 'Lectura ingresada directamente del computador de viaje del camión.'
                            : 'Se puede ingresar desde Web o APK al registrar combustible.',
                        icon: Icons.speed,
                        accentColor: context.palette.infoText,
                        extraBadge: tank.computerDifferencePct != null
                            ? Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                decoration: BoxDecoration(
                                  color: (tank.computerDifferencePct!.abs() <= 5.0
                                          ? Colors.green
                                          : Colors.amber)
                                      .withValues(alpha: 0.2),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  '${tank.computerDifferencePct! > 0 ? "+" : ""}${tank.computerDifferencePct!.toStringAsFixed(1)}% vs Real',
                                  style: TextStyle(
                                    color: tank.computerDifferencePct!.abs() <= 5.0 ? context.palette.successText : context.palette.accentText,
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              )
                            : null,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          SizedBox(height: 28),

          // HISTORIAL DE CARGAS DE ESTA UNIDAD
          Container(
            padding: EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: context.palette.bgSurfaceElevated,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: context.palette.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Historial de Cargas & Rendimiento Real Registrado',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: context.palette.textPrimary),
                ),
                const SizedBox(height: 16),
                if (vExpenses.where((e) => e.type.toLowerCase() == 'combustible').isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24.0),
                    child: Center(
                      child: Text('No hay cargas de combustible registradas para este vehículo.', style: TextStyle(color: Colors.grey)),
                    ),
                  )
                else
                  DataTable(
                    columns: const [
                      DataColumn(label: Text('Fecha', style: TextStyle(color: Colors.grey))),
                      DataColumn(label: Text('Destino', style: TextStyle(color: Colors.grey))),
                      DataColumn(label: Text('Litros', style: TextStyle(color: Colors.grey))),
                      DataColumn(label: Text('Monto Bruto', style: TextStyle(color: Colors.grey))),
                      DataColumn(label: Text('Odómetro / Horas', style: TextStyle(color: Colors.grey))),
                      DataColumn(label: Text('Tipo Carga', style: TextStyle(color: Colors.grey))),
                      DataColumn(label: Text('Rendimiento Tramo', style: TextStyle(color: Colors.grey))),
                    ],
                    rows: vExpenses.where((e) => e.type.toLowerCase() == 'combustible').map((exp) {
                      return DataRow(
                        cells: [
                          DataCell(Text('${exp.date.day}/${exp.date.month}/${exp.date.year}')),
                          DataCell(Text(exp.destinoCombustible == 'AUXILIAR' ? '❄️ Auxiliar' : '🚛 Camión')),
                          DataCell(Text('${exp.litros?.toStringAsFixed(1) ?? '--'} L')),
                          DataCell(Text('\$ ${NumberUtils.formatCurrency(exp.amount)}')),
                          DataCell(Text(exp.destinoCombustible == 'AUXILIAR'
                              ? '${exp.horometroAtFill?.toStringAsFixed(1) ?? '--'} hrs'
                              : '${exp.odometerAtFill?.toStringAsFixed(0) ?? '--'} km')),
                          DataCell(
                            Container(
                              padding: EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: exp.isFullTank ? Colors.green.withValues(alpha: 0.2) : context.palette.borderSubtle,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                exp.isFullTank ? 'FULL TANK' : 'Parcial',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                  color: exp.isFullTank ? context.palette.successText : Colors.grey,
                                ),
                              ),
                            ),
                          ),
                          DataCell(
                            exp.rendimientoTramo != null
                                ? Text(
                                    exp.destinoCombustible?.trim().toUpperCase() == 'AUXILIAR'
                                        ? '${exp.rendimientoTramo!.toStringAsFixed(2)} L/h'
                                        : '${exp.rendimientoTramo!.toStringAsFixed(2)} km/L',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: exp.destinoCombustible?.trim().toUpperCase() == 'AUXILIAR'
                                          ? context.palette.infoText
                                          : context.palette.successText,
                                    ),
                                  )
                                : const Text('--', style: TextStyle(color: Colors.grey)),
                          ),
                        ],
                      );
                    }).toList(),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildKpiCard({
    required String title,
    required String value,
    required String subtitle,
    required IconData icon,
    required Color color,
  }) {
    return Expanded(
      child: Container(
        padding: EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: context.palette.bgSurfaceElevated,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: context.palette.borderSubtle),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(title, style: TextStyle(color: Colors.grey, fontSize: 11, fontWeight: FontWeight.bold)),
                Icon(icon, color: color, size: 20),
              ],
            ),
            SizedBox(height: 12),
            Text(value, style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: context.palette.textPrimary)),
            SizedBox(height: 4),
            Text(subtitle, style: TextStyle(fontSize: 11, color: context.palette.textMuted)),
          ],
        ),
      ),
    );
  }

  Widget _buildSubMetric(String label, String value, Color color) {
    return Builder(builder: (context) {

    return Column(
      children: [
        Text(value, style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: color)),
        const SizedBox(height: 2),
        Text(label, style: const TextStyle(fontSize: 12, color: Colors.grey)),
      ],
    );
  
    });
  }

  Widget _buildComparisonTile({
    required String title,
    required String kmPerLiter,
    required String l100km,
    required String subtitle,
    required IconData icon,
    required Color accentColor,
    Widget? extraBadge,
    Widget? actionButton,
  }) {
    return Container(
      padding: EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: context.palette.bgSidebar,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accentColor.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: accentColor, size: 20),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: context.palette.textSecondary),
                ),
              ),
              ?extraBadge,
            ],
          ),
          SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                kmPerLiter,
                style: TextStyle(fontSize: 26, fontWeight: FontWeight.w900, color: accentColor),
              ),
              SizedBox(width: 8),
              Text(
                l100km,
                style: TextStyle(fontSize: 13, color: Colors.grey, fontWeight: FontWeight.w500),
              ),
            ],
          ),
          SizedBox(height: 8),
          Text(
            subtitle,
            style: TextStyle(fontSize: 12, color: context.palette.textMuted),
          ),
          if (actionButton != null) ...[
            const SizedBox(height: 16),
            actionButton,
          ],
        ],
      ),
    );
  }

  Future<void> _applyNewBaseRendimiento(VehicleModel vehicle, double newKmPerLiter) async {
    final updatedVehicle = vehicle.copyWith(
      rendimientoKmPorLitro: double.parse(newKmPerLiter.toStringAsFixed(2)),
    );
    await ref.read(adminRepositoryProvider).updateVehicle(updatedVehicle);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Rendimiento base de ${vehicle.patente} actualizado a ${newKmPerLiter.toStringAsFixed(2)} km/L (${(100.0 / newKmPerLiter).toStringAsFixed(1)} L/100km)',
          ),
          backgroundColor: Colors.green,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _showCalibrationDialog(BuildContext context, VehicleModel vehicle) async {
    final odoController = TextEditingController(
      text: vehicle.currentOdometer > 0 ? vehicle.currentOdometer.toStringAsFixed(0) : '',
    );
    final capacityController = TextEditingController(
      text: vehicle.capacidadEstanqueLitros.toStringAsFixed(0),
    );
    final computerController = TextEditingController(
      text: vehicle.ultimoComputadorAbordoL100km != null
          ? vehicle.ultimoComputadorAbordoL100km!.toStringAsFixed(1)
          : '',
    );
    bool fullTank = true;

    try {
      await showDialog(
        context: context,
        builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: context.palette.bgSurfaceElevated,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(
            children: [
              Icon(Icons.tune, color: context.palette.successText),
              const SizedBox(width: 10),
              Text(
                'Calibración de Estanque (${vehicle.patente})',
                style: TextStyle(color: context.palette.textPrimary, fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          content: SizedBox(
            width: adminResponsiveDialogWidth(ctx, 450),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Establece el punto cero del estanque digital al llenar el estanque al 100%. A partir de este momento, cada kilómetro recorrido descontará combustible con precisión.',
                    style: TextStyle(color: Colors.grey, fontSize: 13),
                  ),
                  SizedBox(height: 20),

                  Text('Odómetro Actual Tablero (KM)', style: TextStyle(color: context.palette.textSecondary, fontSize: 13, fontWeight: FontWeight.bold)),
                  SizedBox(height: 6),
                  TextFormField(
                    controller: odoController,
                    keyboardType: TextInputType.number,
                    style: TextStyle(color: context.palette.textPrimary, fontSize: 18, fontWeight: FontWeight.bold),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: context.palette.bgSurfaceElevated,
                      suffixText: 'KM',
                      suffixStyle: TextStyle(color: context.palette.textMuted),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                    ),
                  ),
                  SizedBox(height: 16),

                  Text('Capacidad del Estanque (Litros)', style: TextStyle(color: context.palette.textSecondary, fontSize: 13, fontWeight: FontWeight.bold)),
                  SizedBox(height: 6),
                  TextFormField(
                    controller: capacityController,
                    keyboardType: TextInputType.number,
                    style: TextStyle(color: context.palette.textPrimary, fontSize: 18, fontWeight: FontWeight.bold),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: context.palette.bgSurfaceElevated,
                      suffixText: 'L',
                      suffixStyle: TextStyle(color: context.palette.textMuted),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                    ),
                  ),
                  SizedBox(height: 16),

                  Text('Lectura Computador a Bordo (L/100km) (Opcional)', style: TextStyle(color: context.palette.textSecondary, fontSize: 13, fontWeight: FontWeight.bold)),
                  SizedBox(height: 6),
                  TextFormField(
                    controller: computerController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    style: TextStyle(color: context.palette.infoText, fontSize: 18, fontWeight: FontWeight.bold),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: context.palette.bgSurfaceElevated,
                      hintText: 'Ej: 34.1',
                      hintStyle: TextStyle(color: context.palette.textMuted),
                      suffixText: 'L/100km',
                      suffixStyle: TextStyle(color: context.palette.infoText),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                    ),
                  ),
                  SizedBox(height: 16),

                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('Estanque lleno al 100% ahora', style: TextStyle(color: context.palette.textPrimary, fontSize: 14)),
                    subtitle: Text('Marca el estanque como completamente lleno para iniciar el cálculo Full-to-Full', style: TextStyle(color: Colors.grey, fontSize: 12)),
                    value: fullTank,
                    activeThumbColor: context.palette.successText,
                    onChanged: (val) => setDialogState(() => fullTank = val),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text('Cancelar', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: context.palette.successText,
                foregroundColor: AppTheme.isDark(ctx) ? Colors.black : Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: () async {
                final odo = NumberUtils.parseClpInt(odoController.text)?.toDouble() ?? vehicle.currentOdometer;
                final cap = NumberUtils.parseClDecimal(capacityController.text) ?? vehicle.capacidadEstanqueLitros;
                final comp = NumberUtils.parseClDecimal(computerController.text);

                final updatedVehicle = vehicle.copyWith(
                  currentOdometer: odo > 0 ? odo : vehicle.currentOdometer,
                  capacidadEstanqueLitros: cap > 0 ? cap : vehicle.capacidadEstanqueLitros,
                  tanqueCalibrado: fullTank ? true : vehicle.tanqueCalibrado,
                  ultimoLlenadoKm: fullTank ? odo : vehicle.ultimoLlenadoKm,
                  ultimoLlenadoFecha: fullTank ? DateTime.now() : vehicle.ultimoLlenadoFecha,
                  litrosParcialesAcumulados: fullTank ? 0.0 : vehicle.litrosParcialesAcumulados,
                  ultimoComputadorAbordoL100km: comp ?? vehicle.ultimoComputadorAbordoL100km,
                );

                await ref.read(adminRepositoryProvider).updateVehicle(updatedVehicle);
                if (ctx.mounted) {
                  Navigator.of(ctx).pop();
                }
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Estanque de ${vehicle.patente} calibrado exitosamente'),
                      backgroundColor: Colors.green,
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                }
              },
              child: const Text('Guardar Calibración', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
    } finally {
      odoController.dispose();
      capacityController.dispose();
      computerController.dispose();
    }
  }
}

