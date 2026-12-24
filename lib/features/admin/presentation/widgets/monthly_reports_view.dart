import '../../../auth/domain/models/user_model.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../data/repositories/admin_repository.dart';
import '../providers/admin_provider.dart';
import '../../domain/services/cierre_mensual_service.dart';
import '../../domain/services/tax_indicator_service.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../domain/models/incidencia_model.dart';
import '../../domain/models/company_config_model.dart';
import '../../../../core/utils/chilean_holidays.dart';
import '../../../../core/utils/chilean_financial_calculator.dart';
import '../../../../core/utils/tms_backbone.dart';
import 'monthly_report_exporter.dart';
import 'create_incidencia_dialog.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'admin_responsive_header.dart';

class MonthlyReportsView extends ConsumerStatefulWidget {
  const MonthlyReportsView({super.key});

  @override
  ConsumerState<MonthlyReportsView> createState() => _MonthlyReportsViewState();
}

class _MonthlyReportsViewState extends ConsumerState<MonthlyReportsView> with SingleTickerProviderStateMixin {
  late TabController _tabController;
  bool _isLockActionRunning = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  String _fmt(num? val) => NumberFormat.currency(locale: 'es_CL', symbol: '\$', decimalDigits: 0).format(val ?? 0);

  @override
  Widget build(BuildContext context) {
    final selectedMonth = ref.watch(selectedMonthProvider);
    final configAsync = ref.watch(companyConfigProvider);
    final vehiclesAsync = ref.watch(adminVehiclesProvider);
    final tripsAsync = ref.watch(monthlyTripsProvider);
    final expensesAsync = ref.watch(monthlyExpensesProvider);
    final incidenciasAsync = ref.watch(adminIncidenciasProvider);
    final driversAsync = ref.watch(choferesProvider);
    final summaryAsync = ref.watch(financialSummaryProvider);

    final config = configAsync.value ?? CompanyConfigModel(idEmpresa: '');
    final vehicles = (vehiclesAsync.value ?? []).where((v) => v.isTractocamion).toList();
    final trips = tripsAsync.value ?? [];
    final expenses = expensesAsync.value ?? [];
    final incidencias = incidenciasAsync.value ?? [];
    final drivers = driversAsync.value ?? [];
    final summary = summaryAsync.value ?? {};

    final windowData = ref.watch(threeMonthsWindowProvider).value;
    final windowTrips = windowData?.trips ?? trips;
    final windowExpenses = windowData?.expenses ?? expenses;
    final double windowInitialRemanente = windowData?.initialRemanente ?? config.remanenteCreditoFiscalAcumulado;
    final Map<String, CierreMensualModel> windowCierres = windowData?.cierres ?? const {};
    final cierresMap = ref.watch(cierresMensualesProvider).value ?? windowCierres;
    final taxHealth = ref.watch(taxIndicatorsHealthProvider).value;
    final currentMonthKey = CierreMensualService.monthKeyFromDate(selectedMonth);
    final selectedCierre = cierresMap[currentMonthKey];

    final selectedVehicleId = ref.watch(selectedVehicleProvider);
    final VehicleModel? selectedVehicleObj = selectedVehicleId != null
        ? vehicles.where((v) => v.id == selectedVehicleId).firstOrNull
        : null;
    final String? filterVehicleId = selectedVehicleObj?.id;

    // Filtrado por unidad si se selecciona una específica (normalizado ID vs Patente)
    final filteredTrips = selectedVehicleObj == null
        ? trips
        : trips.where((t) => TmsBackbone.matchesVehicle(t.vehicleId, selectedVehicleObj)).toList();
    final filteredExpenses = selectedVehicleObj == null
        ? expenses
        : expenses.where((e) => TmsBackbone.matchesVehicle(e.vehicleId, selectedVehicleObj)).toList();

    // ─── CÁLCULO DE HISTORIAL DE 3 MESES PARA COMPARATIVAS ───
    final List<Map<String, dynamic>> history3Months = _calculate3MonthsHistory(
      selectedMonth,
      windowTrips,
      windowExpenses,
      drivers,
      vehicles,
      config,
      initialRemanente: windowInitialRemanente,
      cierres: windowCierres,
      selectedVehicleId: filterVehicleId,
    );

    final filteredVehicles = selectedVehicleObj == null
        ? vehicles
        : [selectedVehicleObj];
    final filteredIncidencias = selectedVehicleObj == null
        ? incidencias
        : incidencias.where((i) => TmsBackbone.matchesVehicle(
            i.vehicleId.isNotEmpty ? i.vehicleId : i.vehiclePatente,
            selectedVehicleObj,
          )).toList();

    // ─── CÁLCULO DE ESTADÍSTICAS POR UNIDAD (FLOTA) ───
    final List<Map<String, dynamic>> vehicleStats = _calculateVehicleStats(
      selectedMonth,
      filteredVehicles,
      filteredTrips,
      filteredExpenses,
      filteredIncidencias,
      config,
    );

    // ─── CÁLCULO DE MATRIZ DE RUTAS (Desde Columna Vertebral Única) ───
    final List<Map<String, dynamic>> routeStats = _calculateRouteStats(
      filteredTrips,
      filteredExpenses,
      drivers,
      vehicles,
      config,
      selectedMonth,
    );
    final company = ref.watch(currentCompanyProvider).value;

    final monthName = DateFormat('MMMM yyyy', 'es_CL').format(selectedMonth).toUpperCase();

    return Scaffold(
      backgroundColor: context.palette.bgSurfaceElevated,
      body: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: MediaQuery.sizeOf(context).width < 1100 ? 18 : 32,
          vertical: 20,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ─── ENCABEZADO SUPERIOR Y SELECTORES ───
            AdminResponsiveHeader(
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Informes & Auditoría Mensual',
                    style: TextStyle(color: context.palette.textPrimary, fontSize: 24, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Periodo: $monthName | Fuente de Verdad SII y Conciliación Bancaria',
                    style: const TextStyle(color: Colors.grey, fontSize: 13),
                  ),
                ],
              ),
              actions: [
                // Selector de Vehículo
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: context.palette.borderSubtle.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: context.palette.borderSubtle),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String?>(
                      value: filterVehicleId,
                      dropdownColor: context.palette.bgSurfaceElevated,
                      icon: Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.local_shipping, color: Colors.orange, size: 16),
                            const SizedBox(width: 4),
                            Icon(Icons.keyboard_arrow_down_rounded, color: context.palette.textSecondary, size: 18),
                          ],
                        ),
                      ),
                      items: [
                        DropdownMenuItem(
                          value: null,
                          child: Text(
                            'Toda la Flota',
                            style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 13),
                          ),
                        ),
                        ...vehicles.map(
                          (v) => DropdownMenuItem(
                            value: v.id,
                            child: Text(v.patente, style: TextStyle(color: context.palette.textPrimary, fontSize: 13)),
                          ),
                        ),
                      ],
                      onChanged: (val) => ref.read(selectedVehicleProvider.notifier).setVehicle(val),
                    ),
                  ),
                ),
                // Selector de Mes
                _buildMonthSelector(ref, selectedMonth),
                // Botón Exportar PDF
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.redAccent,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  icon: const Icon(Icons.picture_as_pdf, size: 18),
                  label: const Text('Exportar PDF', style: TextStyle(fontWeight: FontWeight.bold)),
                  onPressed: () => MonthlyReportExporter.exportMonthlyReportPdf(
                    selectedMonth: selectedMonth,
                    config: config,
                    summary: summary,
                    monthlyTrips: filteredTrips,
                    monthlyExpenses: filteredExpenses,
                    vehicles: filteredVehicles,
                    incidencias: filteredIncidencias,
                    drivers: drivers,
                    routeStats: routeStats,
                    vehicleStats: vehicleStats,
                    history3Months: history3Months,
                    company: company,
                    selectedVehiclePatente: selectedVehicleObj?.patente,
                  ),
                ),
                // Botón Exportar Excel
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  icon: const Icon(Icons.table_view, size: 18),
                  label: const Text('Exportar Excel', style: TextStyle(fontWeight: FontWeight.bold)),
                  onPressed: () => MonthlyReportExporter.exportMonthlyReportExcel(
                    selectedMonth: selectedMonth,
                    config: config,
                    summary: summary,
                    monthlyTrips: filteredTrips,
                    monthlyExpenses: filteredExpenses,
                    vehicles: filteredVehicles,
                    incidencias: filteredIncidencias,
                    drivers: drivers,
                    routeStats: routeStats,
                    vehicleStats: vehicleStats,
                    company: company,
                    selectedVehiclePatente: selectedVehicleObj?.patente,
                  ),
                ),
              ],
            ),

            SizedBox(height: 20),

            // ─── PESTAÑAS ───
            Container(
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: context.palette.borderSubtle)),
              ),
              child: TabBar(
                controller: _tabController,
                isScrollable: true,
                labelColor: Colors.orange,
                unselectedLabelColor: Colors.grey,
                indicatorColor: Colors.orange,
                indicatorWeight: 3,
                tabs: const [
                  Tab(icon: Icon(Icons.analytics_outlined), text: 'Resumen & Comparativa (3 Meses)'),
                  Tab(icon: Icon(Icons.local_shipping_outlined), text: 'Radiografía por Unidad'),
                  Tab(icon: Icon(Icons.route_outlined), text: 'Matriz de Rutas'),
                  Tab(icon: Icon(Icons.build_outlined), text: 'Incidencias & Taller'),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // ─── CONTENIDO DE PESTAÑAS ───
            Expanded(
              child: TabBarView(
                controller: _tabController,
                children: [
                  _buildTabResumenYComparativa(
                    summary,
                    history3Months,
                    selectedMonth: selectedMonth,
                    selectedCierre: selectedCierre,
                    config: config,
                    taxHealth: taxHealth,
                    isVehicleFiltered: filterVehicleId != null,
                  ),
                  _buildTabRadiografiaPorUnidad(vehicleStats),
                  _buildTabMatrizRutas(routeStats),
                  _buildTabIncidenciasYTaller(filteredIncidencias, selectedMonth, filteredVehicles),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ─── ACCIONES BLOQUEO / REAPERTURA CIERRE MENSUAL (CNT-008) ───

  Future<void> _handleLockMonth(DateTime selectedMonth) async {
    final user = ref.read(currentUserProfileProvider).value;
    if (user == null || user.idEmpresa.isEmpty) return;
    final monthKey = CierreMensualService.monthKeyFromDate(selectedMonth);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ctx.palette.bgSurface,
        title: Text(
          'Bloquear Cierre Mensual ($monthKey)',
          style: TextStyle(color: ctx.palette.textPrimary, fontWeight: FontWeight.bold),
        ),
        content: Text(
          'Al bloquear el período $monthKey se congelarán sus cifras tributarias, remanente UTM y snapshots de nómina/tasas. Los recálculos automáticos no sobrescribirán este mes salvo reapertura auditada con motivo.',
          style: TextStyle(color: ctx.palette.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.orange, foregroundColor: Colors.black),
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.lock_outline, size: 16),
            label: const Text('Confirmar Bloqueo', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isLockActionRunning = true);
    try {
      await ref.read(cierreMensualServiceProvider).lockMonth(
            idEmpresa: user.idEmpresa,
            yearMonth: monthKey,
            adminUid: user.uid,
            adminNombre: user.nombre,
          );
      AdminCacheSyncBus.notify(
        idEmpresa: user.idEmpresa,
        topics: const {AdminCacheTopic.cierres},
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('✓ Cierre $monthKey bloqueado con snapshots históricos y registro de auditoría.'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al bloquear cierre: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isLockActionRunning = false);
    }
  }

  Future<void> _handleUnlockMonth(DateTime selectedMonth) async {
    final user = ref.read(currentUserProfileProvider).value;
    if (user == null || user.idEmpresa.isEmpty) return;
    final monthKey = CierreMensualService.monthKeyFromDate(selectedMonth);
    final motivoCtrl = TextEditingController();
    final formKey = GlobalKey<FormState>();

    final motivo = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ctx.palette.bgSurface,
        title: Text(
          'Reabrir Cierre Mensual ($monthKey)',
          style: TextStyle(color: ctx.palette.textPrimary, fontWeight: FontWeight.bold),
        ),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'La reapertura quedará registrada permanentemente en la colección de auditoría.',
                style: TextStyle(color: ctx.palette.textSecondary, fontSize: 12.5),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: motivoCtrl,
                maxLines: 2,
                style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
                decoration: InputDecoration(
                  labelText: 'Motivo de reapertura *',
                  hintText: 'Ej: Rectificatoria F29 por factura recibida fuera de plazo',
                  filled: true,
                  fillColor: ctx.palette.bgSurfaceElevated,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
                validator: (v) {
                  if (v == null || v.trim().length < 5) {
                    return 'Ingresa un motivo de al menos 5 caracteres.';
                  }
                  return null;
                },
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent, foregroundColor: Colors.white),
            onPressed: () {
              if (!formKey.currentState!.validate()) return;
              Navigator.pop(ctx, motivoCtrl.text.trim());
            },
            icon: const Icon(Icons.lock_open_rounded, size: 16),
            label: const Text('Reabrir Mes', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    motivoCtrl.dispose();
    if (motivo == null || motivo.length < 5 || !mounted) return;

    setState(() => _isLockActionRunning = true);
    try {
      await ref.read(cierreMensualServiceProvider).unlockMonth(
            idEmpresa: user.idEmpresa,
            yearMonth: monthKey,
            adminUid: user.uid,
            motivo: motivo,
            adminNombre: user.nombre,
          );
      AdminCacheSyncBus.notify(
        idEmpresa: user.idEmpresa,
        topics: const {AdminCacheTopic.cierres},
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Cierre $monthKey reabierto y registrado en auditoría.'),
            backgroundColor: Colors.orange,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al reabrir cierre: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isLockActionRunning = false);
    }
  }

  // ─── PESTAÑA 1: RESUMEN Y COMPARATIVA TRIMESTRAL ───
  Widget _buildTabResumenYComparativa(
    Map<String, double> summary,
    List<Map<String, dynamic>> history, {
    required DateTime selectedMonth,
    required CierreMensualModel? selectedCierre,
    required CompanyConfigModel config,
    required TaxIndicatorsHealth? taxHealth,
    bool isVehicleFiltered = false,
  }) {
    final double f29EmpresaMes = history.isNotEmpty
        ? ((history.last['f29Empresa'] as num?)?.toDouble() ?? (summary['totalF29Pagar'] ?? 0.0))
        : (summary['totalF29Pagar'] ?? 0.0);
    final monthKey = CierreMensualService.monthKeyFromDate(selectedMonth);
    final utmMes = selectedCierre?.utmAplicada ?? config.getUtmForMonth(monthKey);
    final isLocked = selectedCierre?.locked == true;
    final remAnteriorClp = selectedCierre?.remanenteAnteriorReajustadoClp ??
        (summary['remanenteAnterior'] ?? 0.0);
    final remAnteriorUtm = selectedCierre?.remanenteAnteriorUtm ??
        (remAnteriorClp > 0 ? CierreMensualService.clpToUtm(remAnteriorClp, utmMes) : 0.0);
    final nuevoRemClp = selectedCierre?.nuevoRemanenteFavor ??
        (summary['nuevoRemanenteFavor'] ?? 0.0);
    final nuevoRemUtm = selectedCierre?.remanenteUtm ??
        (nuevoRemClp > 0 ? CierreMensualService.clpToUtm(nuevoRemClp, utmMes) : 0.0);

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (taxHealth != null && (taxHealth.isStale || taxHealth.isFallback)) ...[
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 14),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.amber.withValues(alpha: 0.45)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.warning_amber_rounded, color: Colors.amber, size: 18),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      taxHealth.staleWarningMessage ??
                          'Indicadores UF/UTM desactualizados o en respaldo — verificar antes de cerrar/declarar F29.',
                      style: const TextStyle(color: Colors.amber, fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          ],

          // Banner obligatorio Decisión #1 (`CNT-019`)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 14),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.amber.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.amber.withValues(alpha: 0.5)),
            ),
            child: const Row(
              children: [
                Icon(Icons.info_outline_rounded, color: Colors.amber, size: 18),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    ChileanFinancialCalculator.borradorTributarioBanner,
                    style: TextStyle(color: Colors.amber, fontSize: 11.5, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
          ),

          // Panel de Estado de Cierre Mensual + Remanente UTM (CNT-007, CNT-008)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 18),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: context.palette.bgSurface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isLocked
                    ? Colors.green.withValues(alpha: 0.5)
                    : context.palette.borderSubtle,
              ),
            ),
            child: Wrap(
              spacing: 16,
              runSpacing: 12,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: isLocked
                            ? Colors.green.withValues(alpha: 0.15)
                            : Colors.amber.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: isLocked ? Colors.greenAccent : Colors.amber,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            isLocked ? Icons.lock : Icons.lock_open_rounded,
                            size: 15,
                            color: isLocked ? Colors.greenAccent : Colors.amber,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            isLocked ? 'Cierre $monthKey: BLOQUEADO' : 'Cierre $monthKey: ABIERTO',
                            style: TextStyle(
                              color: isLocked ? Colors.greenAccent : Colors.amber,
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 14),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Remanente UTM (Art. 27 D.L. 825 · UTM ${_fmt(utmMes)})',
                          style: TextStyle(
                            color: context.palette.textPrimary,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Anterior: ${remAnteriorUtm.toStringAsFixed(2)} UTM (${_fmt(remAnteriorClp)})  ·  Mes siguiente: ${nuevoRemUtm.toStringAsFixed(2)} UTM (${_fmt(nuevoRemClp)})',
                          style: TextStyle(color: context.palette.textSecondary, fontSize: 11.5),
                        ),
                        if (selectedCierre?.remanenteSinReajusteUtm == true)
                          const Text(
                            '⚠ Cierre previo legacy sin remanenteUtm (arrastre CLP sin reajuste UTM).',
                            style: TextStyle(color: Colors.amber, fontSize: 11, fontWeight: FontWeight.w600),
                          ),
                      ],
                    ),
                  ],
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isLocked)
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.redAccent,
                          side: const BorderSide(color: Colors.redAccent),
                        ),
                        onPressed: _isLockActionRunning ? null : () => _handleUnlockMonth(selectedMonth),
                        icon: const Icon(Icons.lock_open_rounded, size: 16),
                        label: const Text('Reabrir Mes (Auditado)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                      )
                    else
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.orange,
                          foregroundColor: Colors.black,
                        ),
                        onPressed: _isLockActionRunning ? null : () => _handleLockMonth(selectedMonth),
                        icon: _isLockActionRunning
                            ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black))
                            : const Icon(Icons.lock_outline, size: 16),
                        label: const Text('Bloquear Mes', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                      ),
                  ],
                ),
              ],
            ),
          ),
          // Tarjetas Clave de Operación
          Row(
            children: [
              _metricCard('Facturación Neta', _fmt(summary['ingresosNetos']), Colors.blueAccent, Icons.receipt_long),
              const SizedBox(width: 14),
              _metricCard(
                'Gastos Operativos',
                _fmt(summary['gastosNetos']),
                Colors.orangeAccent,
                Icons.trending_down,
                subtitle: 'Personal: ${_fmt(summary['costosPersonal'])}',
              ),
              SizedBox(width: 14),
              _metricCard(
                'Margen Neto Empresa',
                _fmt(summary['resultadoOperacional']),
                context.palette.successText,
                Icons.check_circle_outline,
                subtitle: 'Después de fijos y nómina: ${(summary['margenOperacional'] ?? 0).toStringAsFixed(1)}%',
              ),
              const SizedBox(width: 14),
              _metricCard(
                isVehicleFiltered ? 'F29 Empresa (Global)' : 'F29 a Pagar (Día 20)',
                _fmt(f29EmpresaMes),
                Colors.purpleAccent,
                Icons.account_balance,
                subtitle: isVehicleFiltered
                    ? 'Impuesto consolidado flota'
                    : ((summary['nuevoRemanenteFavor'] ?? 0) > 0
                        ? 'Remanente mes sig: ${_fmt(summary['nuevoRemanenteFavor'])}'
                        : null),
              ),
              SizedBox(width: 14),
              _metricCard(
                isVehicleFiltered ? 'Flujo Unidad (Sin F29)' : 'Caja Libre (Con IVA)',
                _fmt(isVehicleFiltered ? summary['flujoCajaSinIva'] : summary['flujoCajaReal']),
                context.palette.infoText,
                Icons.savings_outlined,
                subtitle: isVehicleFiltered
                    ? 'Contribución neta post-PPM'
                    : 'Sin IVA: ${_fmt(summary['flujoCajaSinIva'])}',
              ),
            ],
          ),

          SizedBox(height: 24),

          // Gráfico / Tabla Comparativa de 3 Meses
          Container(
            padding: EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: context.palette.bgSurface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: context.palette.borderSubtle.withValues(alpha: 0.45)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Comparativa Trimestral de Rendimiento (Hasta 3 Meses)',
                        style: TextStyle(color: context.palette.textPrimary, fontSize: 16, fontWeight: FontWeight.bold)),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(color: Colors.orange.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(8)),
                      child: const Text('Tendencia Operativa', style: TextStyle(color: Colors.orange, fontSize: 11, fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // Visualizador en Barras Comparativas
                Row(
                  children: history.map((h) {
                    final isCurrent = h['isCurrent'] == true;
                    return Expanded(
                      child: Container(
                        margin: EdgeInsets.symmetric(horizontal: 8),
                        padding: EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: isCurrent ? Colors.orange.withValues(alpha: 0.08) : context.palette.bgSurfaceElevated,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: isCurrent ? Colors.orange : context.palette.borderSubtle),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(h['mesLabel'], style: TextStyle(color: isCurrent ? context.palette.accentText : context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 14)),
                                Text('${h['viajes']} viajes', style: TextStyle(color: Colors.grey, fontSize: 11)),
                              ],
                            ),
                            Divider(color: context.palette.borderSubtle, height: 16),
                            _dataRow('Facturación Neta:', _fmt(h['ingresosNetos'])),
                            _dataRow('Gastos Oper. Netos:', _fmt(h['gastosNetos'])),
                            _dataRow('Costos de Personal:', _fmt(h['costosPersonal'])),
                            _dataRow('Margen EBITDA:', _fmt(h['resultadoOperacional']), isBold: true, color: context.palette.successText),
                            Divider(color: context.palette.borderSubtle, height: 12),
                            _dataRow('F29 Empresa:', _fmt(h['f29Empresa']), color: Colors.purpleAccent),
                            _dataRow(
                              isVehicleFiltered ? 'Flujo Unidad (Sin F29):' : 'Caja Libre Empresa:',
                              _fmt(isVehicleFiltered ? h['flujoCajaSinIva'] : h['flujoCajaReal']),
                              isBold: true,
                              color: context.palette.infoText,
                            ),
                          ],
                        ),
                      ),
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

  // ─── PESTAÑA 2: RADIOGRAFÍA POR UNIDAD ───
  Widget _buildTabRadiografiaPorUnidad(List<Map<String, dynamic>> vehicleStats) {
    if (vehicleStats.isEmpty) {
      return const Center(child: Text('No hay vehículos registrados en la flota', style: TextStyle(color: Colors.grey)));
    }

    return ListView.separated(
      itemCount: vehicleStats.length,
      separatorBuilder: (ctx, i) => const SizedBox(height: 16),
      itemBuilder: (context, index) {
        final v = vehicleStats[index];
        final bool fondoPositivo = (v['saldoMantenimiento'] as double) >= 0;

        return Container(
          padding: EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: context.palette.bgSurface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: context.palette.borderSubtle.withValues(alpha: 0.45)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(color: Colors.orange.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(8)),
                        child: Text(v['patente'], style: const TextStyle(color: Colors.orange, fontWeight: FontWeight.bold, fontSize: 16)),
                      ),
                      const SizedBox(width: 12),
                      Text('${v['marca']} ${v['modelo']} (${v['anio']})', style: TextStyle(color: context.palette.textPrimary, fontSize: 14, fontWeight: FontWeight.bold)),
                    ],
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: (v['tasaDisponibilidad'] as double) >= 90 ? Colors.green.withValues(alpha: 0.1) : Colors.red.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Disponibilidad: ${(v['tasaDisponibilidad'] as double).toStringAsFixed(1)}%',
                      style: TextStyle(
                        color: (v['tasaDisponibilidad'] as double) >= 90 ? context.palette.successText : Colors.redAccent,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // Métricas de la Unidad
              Row(
                children: [
                  _subMetric('KM Recorridos', '${NumberFormat.decimalPattern('es_CL').format(v['km'])} KM'),
                  _subMetric('Viajes Mes', '${v['viajes']}'),
                  _subMetric('Diésel Cargado', '${(v['litros'] as double).toStringAsFixed(0)} Lts'),
                  _subMetric('Rendimiento', '${(v['rendimiento'] as double).toStringAsFixed(2)} Km/L'),
                  _subMetric('Días en Taller', '${v['diasTaller']} días (Lun-Sáb)'),
                  _subMetric('Facturas Taller Real', _fmt(v['gastoTallerReal'])),
                  _subMetric('Desgaste Presupuestado', _fmt(v['desgasteTeorico'])),
                  _subMetric(
                    fondoPositivo ? 'Reserva a Favor' : 'Sobregasto Taller',
                    _fmt((v['saldoMantenimiento'] as double).abs()),
                    color: fondoPositivo ? context.palette.successText : Colors.redAccent,
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  // ─── PESTAÑA 3: MATRIZ DE RUTAS ───
  Widget _buildTabMatrizRutas(List<Map<String, dynamic>> routeStats) {
    if (routeStats.isEmpty) {
      return const Center(child: Text('No hay rutas realizadas en el mes seleccionado', style: TextStyle(color: Colors.grey)));
    }

    return SingleChildScrollView(
      child: Container(
        padding: EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: context.palette.bgSurface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: context.palette.borderSubtle.withValues(alpha: 0.45)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Rentabilidad Desglosada por Trayecto y Frecuencia',
                style: TextStyle(color: context.palette.textPrimary, fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 16),
            Table(
              columnWidths: const {
                0: FlexColumnWidth(3),
                1: FlexColumnWidth(1),
                2: FlexColumnWidth(1.5),
                3: FlexColumnWidth(1.5),
                4: FlexColumnWidth(1.5),
                5: FlexColumnWidth(1.2),
              },
              children: [
                TableRow(
                  decoration: BoxDecoration(border: Border(bottom: BorderSide(color: context.palette.textMuted))),
                  children: [
                    _th('Ruta (Origen -> Destino)'),
                    _th('Vueltas'),
                    _th('Facturación Neta'),
                    _th('Costo Op. Ruta (Neto)'),
                    _th('Margen Op. Ruta (sin grales.)'),
                    _th('Rentabilidad Ruta %'),
                  ],
                ),
                ...routeStats.map((r) => TableRow(
                  decoration: BoxDecoration(border: Border(bottom: BorderSide(color: context.palette.borderSubtle))),
                  children: [
                    _td(r['ruta'], isBold: true),
                    _td('${r['frecuencia']}'),
                    _td(_fmt(r['ingreso'])),
                    _td(_fmt(r['costo'])),
                    _td(_fmt(r['margen']), color: (r['margen'] as double) >= 0 ? context.palette.successText : Colors.redAccent),
                    _td('${(r['rentabilidad'] as double).toStringAsFixed(1)}%',
                        color: (r['rentabilidad'] as double) >= 25 ? context.palette.successText : Colors.orangeAccent),
                  ],
                )),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ─── PESTAÑA 4: INCIDENCIAS Y TALLER ───
  Widget _buildTabIncidenciasYTaller(List<IncidenciaModel> incidencias, DateTime selectedMonth, List<VehicleModel> vehicles) {
    final monthStart = DateTime(selectedMonth.year, selectedMonth.month, 1);
    final monthLastDay = DateTime(selectedMonth.year, selectedMonth.month + 1, 0);
    final monthIncidencias = incidencias.where((i) {
      final start = DateTime(
        (i.fechaIngresoTaller ?? i.fecha).year,
        (i.fechaIngresoTaller ?? i.fecha).month,
        (i.fechaIngresoTaller ?? i.fecha).day,
      );
      final endRaw = i.fechaResolucion ?? DateTime.now();
      final end = DateTime(endRaw.year, endRaw.month, endRaw.day);
      return !start.isAfter(monthLastDay) && !end.isBefore(monthStart);
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('Registro de Incidencias y Días Detenido (${monthIncidencias.length})',
                style: TextStyle(color: context.palette.textPrimary, fontSize: 16, fontWeight: FontWeight.bold)),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.orange, foregroundColor: Colors.black),
              icon: const Icon(Icons.add, size: 16),
              label: const Text('Ingresar Mantención / Taller', style: TextStyle(fontWeight: FontWeight.bold)),
              onPressed: () => showCreateIncidenciaDialog(context, ref, vehicles),
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (monthIncidencias.isEmpty)
          const Expanded(child: Center(child: Text('No hay incidencias ni mantenciones reportadas en este mes', style: TextStyle(color: Colors.grey))))
        else
          Expanded(
            child: ListView.separated(
              itemCount: monthIncidencias.length,
              separatorBuilder: (ctx, i) => const SizedBox(height: 12),
              itemBuilder: (context, index) {
                final inc = monthIncidencias[index];
                final dias = ChileanHolidays.getDiasDetenidosHabiles(
                  inc.fechaIngresoTaller ?? inc.fecha,
                  inc.fechaResolucion,
                  clampStart: monthStart,
                  clampEnd: monthLastDay,
                );

                return Container(
                  padding: EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: context.palette.bgSurface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: context.palette.borderSubtle.withValues(alpha: 0.45)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: inc.estado == 'Solucionado' ? Colors.green.withValues(alpha: 0.1) : Colors.red.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(
                          inc.estado == 'Solucionado' ? Icons.check_circle_outline : Icons.build_circle_outlined,
                          color: inc.estado == 'Solucionado' ? context.palette.successText : Colors.redAccent,
                        ),
                      ),
                      SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Text(inc.vehiclePatente, style: TextStyle(color: Colors.orange, fontWeight: FontWeight.bold, fontSize: 14)),
                                SizedBox(width: 8),
                                Container(
                                  padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(color: context.palette.borderSubtle, borderRadius: BorderRadius.circular(4)),
                                  child: Text(inc.tipo, style: TextStyle(color: context.palette.textSecondary, fontSize: 10)),
                                ),
                                const SizedBox(width: 8),
                                Text('• ${DateFormat('dd/MM/yyyy').format(inc.fecha)}', style: TextStyle(color: Colors.grey, fontSize: 11)),
                              ],
                            ),
                            SizedBox(height: 4),
                            Text(inc.descripcion, style: TextStyle(color: context.palette.textPrimary, fontSize: 13)),
                            if (inc.tallerProveedor != null) ...[
                              const SizedBox(height: 2),
                              Text('Taller: ${inc.tallerProveedor} | Factura: ${inc.numeroFactura ?? "S/F"}', style: TextStyle(color: Colors.grey, fontSize: 11)),
                            ],
                          ],
                        ),
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Container(
                            padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(color: Colors.orange.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(6)),
                            child: Text('$dias días hábiles detenido', style: TextStyle(color: Colors.orangeAccent, fontSize: 11, fontWeight: FontWeight.bold)),
                          ),
                          SizedBox(height: 4),
                          Text(inc.costoReparacion != null ? _fmt(inc.costoReparacion) : 'Sin costo',
                              style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 13)),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  // ─── MÉTODOS AUXILIARES DE CÁLCULO VERÍDICO ───

  List<Map<String, dynamic>> _calculate3MonthsHistory(
    DateTime currentMonth,
    List<TripModel> windowTrips,
    List<ExpenseModel> windowExpenses,
    List<UserModel> drivers,
    List<VehicleModel> vehicles,
    CompanyConfigModel config, {
    double? initialRemanente,
    Map<String, CierreMensualModel> cierres = const {},
    String? selectedVehicleId,
  }) {
    final List<DateTime> months = [];
    for (int i = 2; i >= 0; i--) {
      months.add(DateTime(currentMonth.year, currentMonth.month - i, 1));
    }

    double remanenteArrastreClp = initialRemanente ?? config.remanenteCreditoFiscalAcumulado;
    double? remanenteArrastreUtm;
    bool isFirstInWindow = true;

    return months.map((m) {
      final mKey = "${m.year}-${m.month.toString().padLeft(2, '0')}";
      final mStart = DateTime(m.year, m.month, 1);
      final mEnd = DateTime(m.year, m.month + 1, 1);

      // CNT-018: corte exacto [mStart, mEnd) sin restar 1 segundo (evita capturar registros del mes anterior)
      final mCompanyTrips = windowTrips
          .where((t) => !t.startDate.isBefore(mStart) && t.startDate.isBefore(mEnd))
          .toList();
      final mCompanyExpenses = windowExpenses
          .where((e) => !e.date.isBefore(mStart) && e.date.isBefore(mEnd))
          .toList();

      final mUtm = config.getUtmForMonth(mKey);
      final mDiesel = config.dieselHistory[mKey] ?? config.precioDieselNeto;

      final double monthRemanentePrevio = isFirstInWindow
          ? remanenteArrastreClp
          : (remanenteArrastreUtm != null
              ? CierreMensualService.utmToClp(remanenteArrastreUtm!, mUtm)
              : remanenteArrastreClp);
      isFirstInWindow = false;

      final cierre = cierres[mKey];
      final Map<String, double> companySummary;
      if (cierre != null) {
        companySummary = {
          'ingresosNetos': cierre.ingresosNetos,
          'gastosNetos': cierre.gastosNetos,
          'costosPersonal': cierre.costosPersonal,
          'gastosBrutos': cierre.gastosBrutos,
          'resultadoOperacional': cierre.resultadoOperacional,
          'totalF29Pagar': cierre.totalF29Pagar,
          'flujoCajaReal': cierre.flujoCajaReal,
          'flujoCajaSinIva': cierre.flujoCajaSinIva,
          'nuevoRemanenteFavor': cierre.nuevoRemanenteFavor,
        };
        remanenteArrastreClp = cierre.nuevoRemanenteFavor;
        remanenteArrastreUtm = cierre.remanenteUtm;
      } else {
        companySummary = ChileanFinancialCalculator.calculateCompanySummary(
          allDrivers: drivers,
          monthlyTrips: mCompanyTrips,
          directExpenses: mCompanyExpenses,
          config: config,
          vehicles: vehicles,
          customUtmValue: mUtm,
          customDieselValue: mDiesel,
          customRemanenteAnterior: monthRemanentePrevio,
          periodDate: mStart,
        );
        final nuevoRem = companySummary['nuevoRemanenteFavor'] ?? 0.0;
        remanenteArrastreClp = nuevoRem;
        remanenteArrastreUtm =
            nuevoRem > 0 ? CierreMensualService.clpToUtm(nuevoRem, mUtm) : 0.0;
      }

      final double remanentePrevioMes = monthRemanentePrevio;

      final VehicleModel? selectedVehicleObj = selectedVehicleId != null
          ? TmsBackbone.findVehicle(selectedVehicleId, vehicles)
          : null;
      final bool isUnitFiltered = selectedVehicleObj != null;
      final mTrips = isUnitFiltered
          ? mCompanyTrips.where((t) => TmsBackbone.matchesVehicle(t.vehicleId, selectedVehicleObj)).toList()
          : mCompanyTrips;
      final mExpenses = isUnitFiltered
          ? mCompanyExpenses.where((e) => TmsBackbone.matchesVehicle(e.vehicleId, selectedVehicleObj)).toList()
          : mCompanyExpenses;

      final Map<String, double>? prorationWeights = isUnitFiltered
          ? ChileanFinancialCalculator.computeDriverProrationForVehicle(
              vehicle: selectedVehicleObj,
              allDrivers: drivers,
              allCompanyMonthlyTrips: mCompanyTrips,
            )
          : null;

      final mSummary = isUnitFiltered
          ? ChileanFinancialCalculator.calculateCompanySummary(
              allDrivers: drivers,
              monthlyTrips: mTrips,
              directExpenses: mExpenses,
              config: config,
              vehicles: [selectedVehicleObj],
              customUtmValue: mUtm,
              customDieselValue: mDiesel,
              customRemanenteAnterior: remanentePrevioMes,
              periodDate: mStart,
              driverProrationWeights: prorationWeights,
            )
          : companySummary;

      return {
        'mesLabel': DateFormat('MMM yyyy', 'es_CL').format(m).toUpperCase(),
        'isCurrent': m.year == currentMonth.year && m.month == currentMonth.month,
        'viajes': mTrips.where((t) => t.isRealizadoOperativo).length,
        'ingresosNetos': mSummary['ingresosNetos'] ?? 0.0,
        'gastosNetos': mSummary['gastosNetos'] ?? 0.0,
        'costosPersonal': mSummary['costosPersonal'] ?? 0.0,
        'gastosBrutos': mSummary['gastosBrutos'] ?? 0.0,
        'resultadoOperacional': mSummary['resultadoOperacional'] ?? 0.0,
        'f29Empresa': companySummary['totalF29Pagar'] ?? 0.0,
        'flujoCajaReal': mSummary['flujoCajaReal'] ?? 0.0,
        'flujoCajaSinIva': mSummary['flujoCajaSinIva'] ?? 0.0,
      };
    }).toList();
  }

  List<Map<String, dynamic>> _calculateVehicleStats(
    DateTime selectedMonth,
    List<VehicleModel> vehicles,
    List<TripModel> trips,
    List<ExpenseModel> expenses,
    List<IncidenciaModel> incidencias,
    CompanyConfigModel config,
  ) {
    final diasHabilesTotalesMes = ChileanHolidays.getDiasHabilesMes(selectedMonth.year, selectedMonth.month);
    final monthStart = DateTime(selectedMonth.year, selectedMonth.month, 1);
    final monthLastDay = DateTime(selectedMonth.year, selectedMonth.month + 1, 0);
    final monthKey = CierreMensualService.monthKeyFromDate(selectedMonth);
    final mUtm = config.getUtmForMonth(monthKey);
    final fiscalParams = config.resolveFiscalParamsForDate(selectedMonth);
    final pctRecup = config.resolveLey19764Ratio(selectedMonth);

    return vehicles.map((v) {
      final vTrips = trips
          .where((t) => TmsBackbone.matchesVehicle(t.vehicleId, v) && TripModel.estadosRealizados.contains(t.status))
          .toList();
      final vExpenses = expenses.where((e) => TmsBackbone.matchesVehicle(e.vehicleId, v)).toList();

      double km = 0;
      for (final t in vTrips) {
        km += (t.totalKm ?? 0);
      }

      double litros = 0;
      double gastoTallerReal = 0;
      for (final e in vExpenses) {
        final tLower = e.type.toLowerCase();
        if (tLower == 'combustible') {
          litros += (e.litros ?? 0);
        } else if (tLower.contains('manten') || tLower.contains('taller') || tLower.contains('repuesto')) {
          // CNT-023: sumar en base NETA homogénea con desgasteTeorico
          final tax = TmsBackbone.calculateExpenseTaxBreakdown(
            expense: e,
            utmValue: mUtm,
            pctRecupIepd: pctRecup,
            ivaRate: fiscalParams.ivaRate,
            iepdBaseUtmPorM3: fiscalParams.iepdBaseUtmPorM3,
            vehicle: v,
          );
          gastoTallerReal += tax.netoOperativo;
        }
      }

      // Rendimiento real vigente (entre estanques llenos o configurado del camión),
      // evitando dividir KM/LitrosComprados cuando el estanque aún conserva saldo.
      final rendimiento = TmsBackbone.resolveVehicleEfficiency(v);

      // CNT-018: intersectar [fechaIngresoTaller, fechaResolucion] contra [monthStart, monthLastDay]
      final vIncidencias = incidencias.where((i) {
        final idOrPlate = i.vehicleId.isNotEmpty ? i.vehicleId : i.vehiclePatente;
        if (!TmsBackbone.matchesVehicle(idOrPlate, v)) return false;
        final incStart = DateTime(
          (i.fechaIngresoTaller ?? i.fecha).year,
          (i.fechaIngresoTaller ?? i.fecha).month,
          (i.fechaIngresoTaller ?? i.fecha).day,
        );
        final endRaw = i.fechaResolucion ?? DateTime.now();
        final incEnd = DateTime(endRaw.year, endRaw.month, endRaw.day);
        return !incStart.isAfter(monthLastDay) && !incEnd.isBefore(monthStart);
      }).toList();

      int diasTaller = 0;
      for (final inc in vIncidencias) {
        diasTaller += ChileanHolidays.getDiasDetenidosHabiles(
          inc.fechaIngresoTaller ?? inc.fecha,
          inc.fechaResolucion,
          clampStart: monthStart,
          clampEnd: monthLastDay,
        );
      }

      final diasOperativos = (diasHabilesTotalesMes - diasTaller).clamp(0, diasHabilesTotalesMes);
      final tasaDisponibilidad = diasHabilesTotalesMes > 0 ? (diasOperativos / diasHabilesTotalesMes) * 100 : 100.0;

      final costoKm = TmsBackbone.resolveMaintenanceCostPerKm(v, config);
      final desgasteTeorico = km * costoKm;
      final saldoMantenimiento = desgasteTeorico - gastoTallerReal;

      return {
        'patente': v.patente,
        'marca': v.marca ?? 'Camión',
        'modelo': v.modelo ?? '',
        'anio': v.anio ?? '',
        'km': km,
        'viajes': vTrips.where((t) => t.isRealizadoOperativo).length,
        'litros': litros,
        'rendimiento': rendimiento,
        'diasTaller': diasTaller,
        'diasOperativos': diasOperativos,
        'tasaDisponibilidad': tasaDisponibilidad,
        'gastoTallerReal': gastoTallerReal,
        'desgasteTeorico': desgasteTeorico,
        'saldoMantenimiento': saldoMantenimiento,
      };
    }).toList();
  }

  List<Map<String, dynamic>> _calculateRouteStats(
    List<TripModel> trips,
    List<ExpenseModel> expenses,
    List<UserModel> drivers,
    List<VehicleModel> vehicles,
    CompanyConfigModel config,
    DateTime selectedMonth,
  ) {
    final profitability = ChileanFinancialCalculator.calculateRouteProfitability(
      allTrips: trips,
      allExpenses: expenses,
      allDrivers: drivers,
      config: config,
      vehicles: vehicles,
      periodDate: selectedMonth,
    );

    return profitability.map((r) {
      final costoDirecto = r.totalFuelCost + r.totalTolls + r.totalViaticos + r.totalPersonal + r.totalMaintenance;
      final margen = r.netMargin;
      final rentabilidad = r.totalIncome > 0 ? (margen / r.totalIncome) * 100 : 0.0;

      return {
        'ruta': r.route,
        'frecuencia': r.tripCount,
        'ingreso': r.totalIncome,
        'costo': costoDirecto,
        'margen': margen,
        'rentabilidad': rentabilidad,
      };
    }).toList();
  }

  Widget _buildMonthSelector(WidgetRef ref, DateTime selected) {
    final months = ['', 'Enero', 'Febrero', 'Marzo', 'Abril', 'Mayo', 'Junio', 'Julio', 'Agosto', 'Septiembre', 'Octubre', 'Noviembre', 'Diciembre'];
    final now = DateTime.now();
    final isCurrent = selected.year == now.year && selected.month == now.month;

    return Container(
      decoration: BoxDecoration(color: context.palette.bgSurfaceElevated, borderRadius: BorderRadius.circular(10), border: Border.all(color: context.palette.borderSubtle)),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.chevron_left, color: Colors.grey, size: 18),
            onPressed: () => ref.read(selectedMonthProvider.notifier).setMonth(DateTime(selected.year, selected.month - 1, 1)),
          ),
          Text('${months[selected.month]} ${selected.year}', style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 13)),
          IconButton(
            icon: Icon(Icons.chevron_right, color: isCurrent ? context.palette.textMuted : Colors.grey, size: 18),
            onPressed: isCurrent ? null : () => ref.read(selectedMonthProvider.notifier).setMonth(DateTime(selected.year, selected.month + 1, 1)),
          ),
        ],
      ),
    );
  }

  Widget _metricCard(String title, String val, Color color, IconData icon, {String? subtitle}) {
    return Builder(builder: (context) {

    return Expanded(
      child: Container(
        padding: EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: context.palette.bgSurface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withValues(alpha: 0.15)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: color, size: 16),
                SizedBox(width: 8),
                Text(title, style: TextStyle(color: Colors.grey, fontSize: 11)),
              ],
            ),
            SizedBox(height: 8),
            Text(val, style: TextStyle(color: context.palette.textPrimary, fontSize: 18, fontWeight: FontWeight.bold)),
            if (subtitle != null) ...[
              const SizedBox(height: 4),
              Text(subtitle, style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.bold)),
            ],
          ],
        ),
      ),
    );
  
    });
  }

  Widget _subMetric(String label, String value, {Color? color}) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(color: Colors.grey, fontSize: 10)),
          SizedBox(height: 2),
          Text(value, style: TextStyle(color: color ?? context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 12)),
        ],
      ),
    );
  }

  Widget _dataRow(String label, String val, {bool isBold = false, Color? color}) {
    return Builder(builder: (context) {

    return Padding(
      padding: EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: TextStyle(color: context.palette.textSecondary, fontSize: 11)),
          Text(val, style: TextStyle(color: color ?? context.palette.textPrimary, fontWeight: isBold ? FontWeight.bold : FontWeight.normal, fontSize: 11)),
        ],
      ),
    );
  
    });
  }

  Widget _th(String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
      child: Text(text, style: const TextStyle(color: Colors.grey, fontWeight: FontWeight.bold, fontSize: 12)),
    );
  }

  Widget _td(String text, {bool isBold = false, Color? color}) {
    return Builder(builder: (context) {

    return Padding(
      padding: EdgeInsets.symmetric(vertical: 10, horizontal: 8),
      child: Text(text, style: TextStyle(color: color ?? context.palette.textPrimary, fontWeight: isBold ? FontWeight.bold : FontWeight.normal, fontSize: 12)),
    );
  
    });
  }
}
