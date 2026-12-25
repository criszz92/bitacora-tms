import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/admin_provider.dart';
import 'package:intl/intl.dart';
import '../../../../core/theme/app_theme.dart';
import 'admin_responsive_header.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../trips/domain/models/trip_milestone.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../../trips/domain/services/container_validator.dart';
import '../../../trips/presentation/providers/trip_provider.dart';
import '../../domain/models/recurring_expense_model.dart';
import '../../domain/models/company_config_model.dart';
import '../../domain/models/infraestructura_vial_model.dart';
import '../../data/repositories/infraestructura_repository.dart';
import '../../../../core/utils/chilean_financial_calculator.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../../core/widgets/heirlog_date_picker.dart';
import '../../domain/services/modogps_service.dart';
import '../../domain/services/payment_duplicate_checker.dart';
import '../../domain/services/tax_indicator_service.dart';
import '../../domain/services/trip_toll_audit_service.dart';
import '../../../trips/domain/services/route_tariff_baseline_service.dart';
import 'edit_trip_tolls_section.dart';
import 'payment_tray_filter_bar.dart';
import 'registrar_pago_modal.dart';
import 'web_expense_form_dialog.dart';
import 'web_finalize_trip_dialog.dart';

class KpiDashboardView extends ConsumerWidget {
  const KpiDashboardView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final kpiAsync = ref.watch(kpiProvider);
    final tripsAsync = ref.watch(monthlyTripsProvider);
    final expensesAsync = ref.watch(monthlyExpensesProvider);
    final vehiclesAsync = ref.watch(adminVehiclesProvider);
    final selectedVehicleId = ref.watch(selectedVehicleProvider);
    final configAsync = ref.watch(companyConfigProvider);
    final config = configAsync.value;
    final selectedMonth = ref.watch(selectedMonthProvider);
    final monthKey = "${selectedMonth.year}-${selectedMonth.month.toString().padLeft(2, '0')}";
    final utmUsed = config?.getUtmForMonth(monthKey) ?? 65000.0;
    final allVehicles = vehiclesAsync.value ?? [];
    final vehicles = allVehicles.where((v) => v.isTractocamion).toList();
    
    final summaryAsync = ref.watch(financialSummaryProvider);
    final summary = summaryAsync.value ?? {};
    final dieselUsed = summary['precioDieselNeto'] ?? config?.precioDieselNeto ?? CompanyConfigModel.defaultSeedPrecioDieselNeto;
    final taxHealth = ref.watch(taxIndicatorsHealthProvider).value;

    // Normalización bidireccional (ID interno vs Patente física)
    final selectedVehicleObj = vehicles.where((v) => v.id == selectedVehicleId || v.patente == selectedVehicleId).firstOrNull;
    final targetPlate = selectedVehicleObj?.patente;
    final targetId = selectedVehicleObj?.id ?? selectedVehicleId;

    bool matchesVehicle(String? entityVehicleId) {
      if (selectedVehicleId == null) return true;
      if (entityVehicleId == null || entityVehicleId.isEmpty) return false;
      return entityVehicleId == targetId || 
             (targetPlate != null && entityVehicleId.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '').toUpperCase() == targetPlate.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '').toUpperCase());
    }

    final trips = (tripsAsync.value ?? []).where((t) => matchesVehicle(t.vehicleId)).toList();
    final expenses = (expensesAsync.value ?? []).where((e) => matchesVehicle(e.vehicleId)).toList();
    final allMonthlyTrips = tripsAsync.value ?? [];

    final screenWidth = MediaQuery.sizeOf(context).width;
    final horizontalPadding = screenWidth < 600 ? 14.0 : (screenWidth < 1100 ? 20.0 : 40.0);
    return SafeArea(
      top: false,
      bottom: true,
      child: SingleChildScrollView(
      padding: EdgeInsets.all(horizontalPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildHeader(context, ref, vehicles, allVehicles, allMonthlyTrips),
          const SizedBox(height: 32),
          kpiAsync.when(
            loading: () => _buildKpiShimmerSkeleton(context),
            error: (e, s) => Text('Error cargando KPIs: $e', style: const TextStyle(color: Colors.red)),
            data: (kpi) => Column(
              children: [
                _buildOperationalKpis(context, kpi),
                const SizedBox(height: 24),
                _buildTaxAnalysisPanel(
                  context,
                  kpi,
                  utmUsed,
                  dieselUsed,
                  config,
                  selectedMonth,
                  taxHealth,
                ),
              ],
            ),
          ),
          const SizedBox(height: 40),
          _buildOperationalAuditAlerts(trips, vehicles),
          _buildPendingRetroTripsSection(context, ref, trips, vehicles),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'Viajes del Mes',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: AppTheme.primaryText(context)),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Text('${trips.length} registros', style: TextStyle(color: AppTheme.secondaryText(context), fontSize: 12)),
            ],
          ),
          const SizedBox(height: 16),
          tripsAsync.when(
            loading: () => _buildListShimmerSkeleton(context),
            error: (e, s) => Text('Error: $e', style: const TextStyle(color: Colors.red)),
            data: (_) => trips.isEmpty
                ? _emptyState('No hay viajes registrados.')
                : _buildTripsList(trips, context, ref, vehicles),
          ),
          const SizedBox(height: 48),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'Gastos del Mes',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: AppTheme.primaryText(context)),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Text('${expenses.length} registros', style: TextStyle(color: AppTheme.secondaryText(context), fontSize: 12)),
            ],
          ),
          const SizedBox(height: 16),
          expensesAsync.when(
            loading: () => _buildListShimmerSkeleton(context),
            error: (e, s) => Text('Error: $e', style: const TextStyle(color: Colors.red)),
            data: (_) => expenses.isEmpty
                ? _emptyState('No hay gastos registrados.')
                : _buildExpensesList(expenses, allMonthlyTrips, context, ref, allVehicles),
          ),
        ],
      ),
    ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    WidgetRef ref,
    List<VehicleModel> vehicles,
    List<VehicleModel> allVehicles,
    List<TripModel> allMonthlyTrips,
  ) {
    final months = ['', 'Enero', 'Febrero', 'Marzo', 'Abril', 'Mayo', 'Junio',
                    'Julio', 'Agosto', 'Septiembre', 'Octubre', 'Noviembre', 'Diciembre'];
    final selected = ref.watch(selectedMonthProvider);
    final now = DateTime.now();
    final isCurrentMonth = selected.year == now.year && selected.month == now.month;

    final dark = AppTheme.isDark(context);
    final secondaryBg = dark ? AppColors.surfaceElevated : AppLightColors.surfaceElevated;
    final secondaryBorder = dark ? AppColors.surfaceBorder : AppLightColors.surfaceBorder;
    final secondaryFg = AppTheme.primaryText(context);

    return AdminResponsiveHeader(
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Dashboard Ejecutivo',
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.bold,
              color: AppTheme.primaryText(context),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            'Módulo de Análisis Tributario F29 Activo',
            style: TextStyle(
              color: dark ? AppColors.primary : AppLightColors.primary,
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
      actions: [
        ElevatedButton.icon(
          onPressed: () => _showAddTripDialog(context, ref, vehicles),
          icon: const Icon(Icons.add_rounded, size: 18),
          label: const Text('Registrar Viaje', style: TextStyle(fontWeight: FontWeight.w700)),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: context.palette.bgCanvas,
            elevation: 0,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          ),
        ),
        ElevatedButton.icon(
          onPressed: () {
            final initialDate = isCurrentMonth
                ? now
                : DateTime(selected.year, selected.month, 1);
            WebExpenseFormDialog.show(
              context: context,
              vehicles: allVehicles,
              drivers: ref.read(choferesProvider).value ?? const [],
              trips: allMonthlyTrips,
              initialVehicleId: ref.read(selectedVehicleProvider),
              initialDate: initialDate,
            );
          },
          icon: const Icon(Icons.receipt_long_outlined, size: 17),
          label: const Text('Registrar Gasto', style: TextStyle(fontWeight: FontWeight.w600)),
          style: ElevatedButton.styleFrom(
            backgroundColor: secondaryBg,
            foregroundColor: secondaryFg,
            elevation: 0,
            side: BorderSide(color: secondaryBorder),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          ),
        ),
        // ─── BOTÓN APLICAR GASTOS FIJOS ───────────────────────────
        Builder(
          builder: (context) {
            final config = ref.watch(companyConfigProvider).value;
            final gastosFijos = config?.gastosRecurrentes.where((g) => g.activo).toList() ?? [];
            final yaAplicados = ref.watch(gastosFijosAplicadosProvider);

            if (gastosFijos.isEmpty) return const SizedBox.shrink();

            return ElevatedButton.icon(
              onPressed: yaAplicados ? null : () => _showApplyRecurringExpensesDialog(context, ref, gastosFijos, vehicles),
              icon: Icon(yaAplicados ? Icons.check_circle_outline : Icons.repeat, size: 17),
              label: Text(
                yaAplicados ? 'Gastos Fijos ✓' : 'Aplicar Gastos Fijos',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: secondaryBg,
                foregroundColor: yaAplicados ? AppColors.success : secondaryFg,
                disabledBackgroundColor: secondaryBg.withValues(alpha: 0.7),
                disabledForegroundColor: AppColors.success.withValues(alpha: 0.85),
                elevation: 0,
                side: BorderSide(color: yaAplicados ? AppColors.success.withValues(alpha: 0.35) : secondaryBorder),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              ),
            );
          },
        ),
        _buildThemeToggle(context),
        _buildVehicleSelector(context, ref, vehicles),
        _buildMonthSelector(context, ref, selected, isCurrentMonth, months),
      ],
    );
  }

  Widget _buildThemeToggle(BuildContext context) {
    final dark = AppTheme.isDark(context);
    return InkWell(
      onTap: () => AppTheme.themeNotifier.toggle(),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: dark ? AppColors.surfaceElevated : AppLightColors.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppTheme.panelBorder(context)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              dark ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
              size: 16,
              color: dark ? AppColors.primary : AppLightColors.primary,
            ),
            const SizedBox(width: 6),
            Text(
              dark ? 'Modo Claro' : 'Modo Oscuro',
              style: TextStyle(
                color: AppTheme.primaryText(context),
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOperationalKpis(BuildContext context, KpiData kpi) {
    final cardsData = [
      ('Viajes', '${kpi.totalViajes}', Icons.local_shipping_outlined, Colors.blue),
      ('Ingreso Neto', _fmt(kpi.totalIngresosNetos), Icons.trending_up, Colors.green),
      ('Gasto Bruto', _fmt(kpi.totalGastosBrutos), Icons.trending_down, Colors.orange),
      ('Costo Personal', _fmt(kpi.totalPersonal), Icons.people_outline, Colors.purple),
      (
        'Margen Neto Empresa',
        '${kpi.margenOperacional.toStringAsFixed(1)}%',
        Icons.pie_chart_outline,
        kpi.margenOperacional >= 0 ? AppColors.success : AppColors.error,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth;
        if (maxW >= 960) {
          return Row(
            children: [
              for (int i = 0; i < cardsData.length; i++) ...[
                if (i > 0) const SizedBox(width: 12),
                Expanded(
                  child: _miniKpiCard(
                    context,
                    cardsData[i].$1,
                    cardsData[i].$2,
                    cardsData[i].$3,
                    cardsData[i].$4,
                  ),
                ),
              ],
            ],
          );
        }

        const double spacing = 10;
        final int cols = maxW < 320 ? 1 : 2;
        final double itemWidth = cols == 1 ? maxW : (maxW - spacing) / 2;

        return Wrap(
          key: const Key('kpi_operational_responsive_grid'),
          spacing: spacing,
          runSpacing: spacing,
          children: [
            for (int i = 0; i < cardsData.length; i++)
              SizedBox(
                width: (cols == 2 && i == cardsData.length - 1 && cardsData.length.isOdd)
                    ? maxW
                    : itemWidth,
                child: _miniKpiCard(
                  context,
                  cardsData[i].$1,
                  cardsData[i].$2,
                  cardsData[i].$3,
                  cardsData[i].$4,
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildTaxAnalysisPanel(
    BuildContext context,
    KpiData kpi,
    double utmUsed,
    double dieselUsed,
    CompanyConfigModel? config,
    DateTime selectedMonth,
    TaxIndicatorsHealth? taxHealth,
  ) {
    final dark = AppTheme.isDark(context);
    final innerBg = dark ? context.palette.borderSubtle.withValues(alpha: 0.45) : AppLightColors.surfaceElevated.withValues(alpha: 0.65);
    final innerBorder = AppTheme.panelBorder(context);
    final dividerColor = dark ? context.palette.borderSubtle : AppLightColors.surfaceBorder;
    final bool ley19764SinConfig = config == null || config.ley19764SinConfigurar;
    final double iepdPct = config?.resolveLey19764Percentage(selectedMonth) ?? 0.0;

    return LayoutBuilder(
      builder: (context, panelConstraints) {
        final isNarrowPanel = panelConstraints.maxWidth < 900;
        final isStackedBlocks = panelConstraints.maxWidth < 1024;
        final isCompactMaint = panelConstraints.maxWidth < 720;

        final badges = <Widget>[
          _infoBadge('Diesel Neto: \$${dieselUsed.toStringAsFixed(0)}', Colors.blueAccent),
          _infoBadge('UTM Mes: ${_fmt(utmUsed)}', Colors.orange),
          _infoBadge(
            ley19764SinConfig
                ? 'Ley 19.764 sin configurar (0%)'
                : 'IEPD Ley 19.764: ${iepdPct % 1 == 0 ? iepdPct.toStringAsFixed(0) : iepdPct.toStringAsFixed(1)}%',
            ley19764SinConfig ? Colors.amber : AppColors.success,
          ),
        ];

        final block1 = Container(
          padding: EdgeInsets.all(isNarrowPanel ? 16 : 20),
          decoration: BoxDecoration(
            color: innerBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: innerBorder),
          ),
          child: _taxSubSection(
            context: context,
            title: '1. RESULTADO OPERATIVO (P&L NETO)',
            items: [
              _taxRow(context, 'Facturación Fletes (Neto)', kpi.totalIngresosNetos, isBold: true),
              _taxRow(context, '(-) Gastos Operativos (Netos)', -kpi.gastosNetos, isNegative: true),
              if (kpi.totalPeajesExentos > 0)
                Padding(
                  padding: const EdgeInsets.only(left: 12, bottom: 4),
                  child: Text('• Incluye Peajes Exentos: ${_fmt(kpi.totalPeajesExentos)}',
                      style: TextStyle(color: AppTheme.secondaryText(context), fontSize: 10, fontFeatures: const [FontFeature.tabularFigures()])),
                ),
              _taxRow(context, '(-) Costos de Personal (Haberes+SIS)', -kpi.totalPersonal, isNegative: true),
              Divider(color: dividerColor, height: 20),
              _taxRow(context, 'MARGEN NETO EMPRESA (POST FIJOS Y NÓMINA)', kpi.resultadoOperacional,
                  isBold: true, customColor: kpi.resultadoOperacional >= 0 ? AppColors.success : AppColors.error),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerRight,
                child: _percentageBadge(kpi.margenOperacional, label: 'Margen Neto Empresa'),
              ),
            ],
          ),
        );

        final block2 = Container(
          padding: EdgeInsets.all(isNarrowPanel ? 16 : 20),
          decoration: BoxDecoration(
            color: innerBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: innerBorder),
          ),
          child: _taxSubSection(
            context: context,
            title: '2. RADIOGRAFÍA TRIBUTARIA F29',
            items: [
              _taxRow(context, 'IVA Débito Fiscal (19%)', kpi.ivaDebito),
              _taxRow(context, '(-) IVA Crédito (Compras/Diésel)', -kpi.ivaCredito, isNegative: true),
              _taxRow(context, '(-) Beneficio Ley 19.764', -kpi.recuperacionDiesel, isNegative: true, isHighlight: true),
              if (kpi.remanenteAnterior > 0)
                _taxRow(context, '(-) Remanente IVA Anterior', -kpi.remanenteAnterior, isNegative: true, isHighlight: true),
              _taxRow(context, '(+) PPM Obligatorio (${(config?.tasaPPM ?? 1.5).toStringAsFixed(1)}%)', kpi.ppmObligatorio, isHighlight: true),
              Divider(color: dividerColor, height: 20),
              if (kpi.nuevoRemanenteFavor > 0) ...[
                _taxRow(context, 'IVA NETO A PAGAR', 0.0, isBold: true, customColor: AppColors.success),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          '⭐ Remanente a Favor Mes Sig:',
                          style: TextStyle(color: dark ? context.palette.infoText : const Color(0xFF0284C7), fontSize: 11, fontWeight: FontWeight.bold),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(_fmt(kpi.nuevoRemanenteFavor),
                          style: TextStyle(
                            color: dark ? context.palette.infoText : const Color(0xFF0284C7),
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          )),
                    ],
                  ),
                ),
              ] else ...[
                _taxRow(context, 'IVA NETO A PAGAR', kpi.ivaNetoPagar, isBold: true, customColor: Colors.orangeAccent),
              ],
              _taxRow(context, 'TOTAL A PAGAR F29 (DÍA 20)', kpi.totalF29Pagar,
                  isBold: true, customColor: kpi.totalF29Pagar > 0 ? Colors.orange : AppColors.success),
            ],
          ),
        );

        final block3 = Container(
          padding: EdgeInsets.all(isNarrowPanel ? 16 : 20),
          decoration: BoxDecoration(
            color: innerBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: innerBorder),
          ),
          child: Column(
            children: [
              _taxSubSection(
                context: context,
                title: '3. CAJA BANCARIA ("EN BOLSILLO")',
                items: [
                  _taxRow(context, 'Cobrado Clientes (Bruto)', kpi.ingresosBrutos),
                  _taxRow(context, '(-) Gastos Desembolsados', -kpi.totalGastosBrutos, isNegative: true),
                  _taxRow(context, '(-) Sueldos y Leyes Sociales', -kpi.totalPersonal, isNegative: true),
                  _taxRow(context, '(-) Cargo F29 día 20', -kpi.totalF29Pagar, isNegative: true),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
                      decoration: BoxDecoration(
                        color: kpi.flujoCajaReal >= 0
                            ? AppColors.success.withValues(alpha: 0.08)
                            : AppColors.error.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: kpi.flujoCajaReal >= 0
                              ? AppColors.success.withValues(alpha: 0.25)
                              : AppColors.error.withValues(alpha: 0.25),
                        ),
                      ),
                      child: Column(
                        children: [
                          Text('DISP. CON IVA',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: dark ? context.palette.infoText : const Color(0xFF0284C7), fontSize: 9, fontWeight: FontWeight.bold)),
                          const SizedBox(height: 4),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(_fmt(kpi.flujoCajaReal),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    color: kpi.flujoCajaReal >= 0 ? AppTheme.primaryText(context) : AppColors.error,
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                    fontFeatures: const [FontFeature.tabularFigures()])),
                          ),
                          const SizedBox(height: 6),
                          _percentageBadge(kpi.margenNetoCaja, label: 'Margen'),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
                      decoration: BoxDecoration(
                        color: kpi.flujoCajaSinIva >= 0
                            ? AppColors.primary.withValues(alpha: 0.08)
                            : AppColors.error.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: kpi.flujoCajaSinIva >= 0
                              ? AppColors.primary.withValues(alpha: 0.25)
                              : AppColors.error.withValues(alpha: 0.25),
                        ),
                      ),
                      child: Column(
                        children: [
                          Text('DISP. SIN IVA',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: dark ? context.palette.accentText : AppLightColors.primary, fontSize: 9, fontWeight: FontWeight.bold)),
                          const SizedBox(height: 4),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(_fmt(kpi.flujoCajaSinIva),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    color: kpi.flujoCajaSinIva >= 0 ? AppTheme.primaryText(context) : AppColors.error,
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                    fontFeatures: const [FontFeature.tabularFigures()])),
                          ),
                          const SizedBox(height: 6),
                          _percentageBadge(kpi.margenCajaSinIva, label: 'Margen Sin IVA'),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );

        final maintBadge = Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: kpi.saldoFondoMantenimiento >= 0
                ? context.palette.successText.withValues(alpha: 0.1)
                : Colors.orangeAccent.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: kpi.saldoFondoMantenimiento >= 0 ? context.palette.successText : Colors.orangeAccent,
              width: 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                kpi.saldoFondoMantenimiento >= 0 ? Icons.check_circle_outline : Icons.warning_amber_rounded,
                color: kpi.saldoFondoMantenimiento >= 0 ? context.palette.successText : Colors.orangeAccent,
                size: 16,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  (kpi.saldoFondoMantenimiento >= 0 ? 'Fondo Reserva: +' : 'Sobregasto Taller: ') +
                      _fmt(kpi.saldoFondoMantenimiento),
                  style: TextStyle(
                    color: kpi.saldoFondoMantenimiento >= 0 ? context.palette.successText : Colors.orangeAccent,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        );

        return Container(
          padding: EdgeInsets.all(isNarrowPanel ? 16 : 28),
          decoration: AppTheme.panelDecoration(context, radius: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (isNarrowPanel)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Padding(
                          padding: EdgeInsets.only(top: 2),
                          child: Icon(Icons.account_balance_outlined, color: AppColors.success, size: 20),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Análisis Financiero, F29 & Fuente de Verdad',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: AppTheme.primaryText(context),
                            ),
                            softWrap: true,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(spacing: 8, runSpacing: 6, children: badges),
                  ],
                )
              else
                Row(
                  children: [
                    const Icon(Icons.account_balance_outlined, color: AppColors.success, size: 22),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Análisis Financiero, F29 & Fuente de Verdad',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: AppTheme.primaryText(context)),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Wrap(spacing: 8, runSpacing: 6, children: badges),
                  ],
                ),
              const SizedBox(height: 12),
              // Banner obligatorio Decisión #1 (`CNT-019`)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.amber.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.amber.withValues(alpha: 0.45)),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.info_outline_rounded, color: Colors.amber, size: 17),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        ChileanFinancialCalculator.borradorTributarioBanner,
                        style: TextStyle(color: Colors.amber, fontSize: 11.5, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
              ),
              if (taxHealth != null && (taxHealth.isStale || taxHealth.isFallback)) ...[
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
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
                              'Indicadores UF/UTM desactualizados o en modo respaldo — verificar antes de declarar F29.',
                          style: const TextStyle(color: Colors.amber, fontSize: 12, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 20),

              // ─── 3 BLOQUES EJECUTIVOS CONEXOS ───
              if (isStackedBlocks)
                Column(
                  children: [
                    block1,
                    const SizedBox(height: 14),
                    block2,
                    const SizedBox(height: 14),
                    block3,
                  ],
                )
              else
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 3, child: block1),
                    const SizedBox(width: 20),
                    Expanded(flex: 3, child: block2),
                    const SizedBox(width: 20),
                    Expanded(flex: 3, child: block3),
                  ],
                ),

              const SizedBox(height: 20),

              // ─── BLOQUE 4: COMPARADOR DE MANTENIMIENTO: TEÓRICO SEGÚN KM vs. FACTURAS TALLER ───
              Container(
                padding: EdgeInsets.symmetric(horizontal: isNarrowPanel ? 14 : 20, vertical: 14),
                decoration: BoxDecoration(
                  color: context.palette.borderSubtle.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: context.palette.borderSubtle.withValues(alpha: 0.45)),
                ),
                child: isCompactMaint
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.build_circle_outlined, color: context.palette.accentText, size: 22),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'CONTROL DE MANTENIMIENTO: TEÓRICO vs. TALLER',
                                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: context.palette.textPrimary),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'Desgaste KM: ${_fmt(kpi.mantenimientoTeoricoKm)} · Taller real: ${_fmt(kpi.mantenimientoRealEjecutado)}',
                                      style: const TextStyle(color: Colors.grey, fontSize: 11),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          maintBadge,
                        ],
                      )
                    : Row(
                        children: [
                          Icon(Icons.build_circle_outlined, color: context.palette.accentText, size: 26),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('CONTROL DE MANTENIMIENTO: DESGASTE TEÓRICO vs. GASTO EJECUTADO EN TALLER',
                                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: context.palette.textPrimary)),
                                const SizedBox(height: 4),
                                Text(
                                  'Desgaste presupuestado por KM recorridos: ${_fmt(kpi.mantenimientoTeoricoKm)}  |  Facturas reales pagadas en taller: ${_fmt(kpi.mantenimientoRealEjecutado)}',
                                  style: const TextStyle(color: Colors.grey, fontSize: 11),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          maintBadge,
                        ],
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  // --- WIDGETS AUXILIARES ---

  Widget _miniKpiCard(BuildContext context, String label, String value, IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: AppTheme.panelDecoration(context, radius: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(icon, color: color.withValues(alpha: 0.75), size: 14),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    color: AppTheme.secondaryText(context),
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                  ),
                  maxLines: 2,
                  softWrap: true,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              style: TextStyle(
                color: AppTheme.primaryText(context),
                fontSize: 17,
                fontWeight: FontWeight.bold,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _percentageBadge(double value, {String? label}) {
    final isPositive = value >= 0;
    final color = isPositive ? AppColors.success : AppColors.error;
    final formatted = '${isPositive ? '+' : ''}${value.toStringAsFixed(1)}%';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        label != null ? '$label: $formatted' : formatted,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: color,
          fontSize: 10.5,
          fontWeight: FontWeight.bold,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }

  Widget _buildKpiShimmerSkeleton(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 960;
        return Column(
          children: [
            if (isWide)
              Row(
                children: List.generate(
                  5,
                  (i) => Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(right: i < 4 ? 12 : 0),
                      child: const _DashboardShimmerBox(height: 78, radius: 14),
                    ),
                  ),
                ),
              )
            else
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: List.generate(
                  4,
                  (_) => SizedBox(
                    width: (constraints.maxWidth - 10) / 2,
                    child: const _DashboardShimmerBox(height: 74, radius: 14),
                  ),
                ),
              ),
            const SizedBox(height: 24),
            const _DashboardShimmerBox(height: 260, radius: 16),
          ],
        );
      },
    );
  }

  Widget _buildListShimmerSkeleton(BuildContext context) {
    return Column(
      children: List.generate(
        3,
        (i) => const Padding(
          padding: EdgeInsets.only(bottom: 10),
          child: _DashboardShimmerBox(height: 54, radius: 12),
        ),
      ),
    );
  }

  Widget _taxSubSection({required BuildContext context, required String title, required List<Widget> items}) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              color: AppTheme.secondaryText(context),
              fontSize: 10,
              fontWeight: FontWeight.bold,
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(height: 16),
          ...items,
        ],
      );

  Widget _taxRow(BuildContext context, String label, double value, {bool isNegative = false, bool isHighlight = false, bool isBold = false, Color? customColor}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
      Expanded(
        child: Text(
          label,
          style: TextStyle(
            color: isHighlight ? Colors.orange : AppTheme.secondaryText(context),
            fontSize: 12,
            fontWeight: isBold ? FontWeight.bold : FontWeight.normal,
          ),
          overflow: TextOverflow.ellipsis,
        ),
      ),
      const SizedBox(width: 8),
      Text(
        _fmt(value),
        style: TextStyle(
          color: customColor ?? (isNegative ? AppColors.error : AppTheme.primaryText(context)),
          fontSize: 13,
          fontWeight: isBold ? FontWeight.bold : FontWeight.w500,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    ]),
  );

  Widget _infoBadge(String text, Color color) => Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4), decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(6), border: Border.all(color: color.withValues(alpha: 0.25))), child: Text(text, style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.bold, fontFeatures: const [FontFeature.tabularFigures()])));

  Widget _buildVehicleSelector(BuildContext context, WidgetRef ref, List<VehicleModel> vehicles) {
    final dark = AppTheme.isDark(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: AppTheme.panelDecoration(context, radius: 10),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String?>(
          value: ref.watch(selectedVehicleProvider),
          dropdownColor: dark ? AppColors.surfaceElevated : AppLightColors.surface,
          icon: Padding(
            padding: const EdgeInsets.only(left: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.local_shipping, color: dark ? AppColors.primary : AppLightColors.primary, size: 16),
                const SizedBox(width: 4),
                Icon(Icons.keyboard_arrow_down_rounded, color: AppTheme.secondaryText(context), size: 18),
              ],
            ),
          ),
          hint: Text('Toda la Flota', style: TextStyle(color: AppTheme.primaryText(context), fontSize: 13)),
          items: [
            DropdownMenuItem(
              value: null,
              child: Text(
                'Toda la Flota',
                style: TextStyle(color: AppTheme.primaryText(context), fontWeight: FontWeight.bold, fontSize: 13),
              ),
            ),
            ...vehicles.map(
              (v) => DropdownMenuItem(
                value: v.id,
                child: Text(v.patente, style: TextStyle(color: AppTheme.primaryText(context), fontSize: 13)),
              ),
            ),
          ],
          onChanged: (val) => ref.read(selectedVehicleProvider.notifier).setVehicle(val),
        ),
      ),
    );
  }

  Widget _buildMonthSelector(BuildContext context, WidgetRef ref, DateTime selected, bool isCurrentMonth, List<String> months) {
    final dark = AppTheme.isDark(context);
    return Container(
      decoration: AppTheme.panelDecoration(context, radius: 10),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(icon: Icon(Icons.chevron_left, color: AppTheme.secondaryText(context), size: 18), onPressed: () => ref.read(selectedMonthProvider.notifier).setMonth(DateTime(selected.year, selected.month - 1, 1))),
          Text('${months[selected.month]} ${selected.year}', style: TextStyle(color: AppTheme.primaryText(context), fontWeight: FontWeight.bold, fontSize: 13)),
          IconButton(icon: Icon(Icons.chevron_right, color: isCurrentMonth ? (dark ? context.palette.textMuted : Colors.black26) : AppTheme.secondaryText(context), size: 18), onPressed: isCurrentMonth ? null : () => ref.read(selectedMonthProvider.notifier).setMonth(DateTime(selected.year, selected.month + 1, 1))),
        ],
      ),
    );
  }

  // --- BANDEJA COMPACTA DE RETRO-VIAJES PENDIENTES DE APROBACIÓN (CNT-016) ---

  Widget _buildPendingRetroTripsSection(
    BuildContext context,
    WidgetRef ref,
    List<TripModel> trips,
    List<VehicleModel> vehicles,
  ) {
    final pending = trips.where((t) => t.status == 'Pendiente_Aprobacion').toList();
    if (pending.isEmpty) return const SizedBox.shrink();

    final choferes = ref.watch(choferesProvider).value ?? const [];
    final driverNames = {for (final c in choferes) c.uid: c.nombre};
    final currentUser = ref.read(currentUserProfileProvider).value;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 28),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.amber.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.amber.withValues(alpha: 0.45), width: 1.2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.pending_actions_rounded, color: Colors.amber, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Viajes Retroactivos Pendientes de Aprobación (${pending.length})',
                  style: TextStyle(
                    color: AppTheme.primaryText(context),
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Estos viajes fueron registrados retroactivamente por conductores y no impactan KPIs, F29 ni odómetros hasta ser aprobados.',
            style: TextStyle(color: AppTheme.secondaryText(context), fontSize: 12),
          ),
          const SizedBox(height: 12),
          ...pending.map((trip) {
            final driverName = driverNames[trip.idChofer] ?? 'Conductor';
            final plate = trip.vehicleId ?? 'S/P';
            return Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: AppTheme.panelDecoration(context, radius: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${DateFormat('dd/MM/yyyy').format(trip.startDate)} · ${trip.displayRoute3Steps}',
                          style: TextStyle(
                            color: AppTheme.primaryText(context),
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '$driverName · $plate · ${(trip.totalKm ?? 0).toStringAsFixed(0)} km · ${_fmt(trip.value)}'
                          '${trip.comments.isNotEmpty ? ' · ${trip.comments}' : ''}',
                          style: TextStyle(color: AppTheme.secondaryText(context), fontSize: 11.5),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.redAccent,
                      backgroundColor: Colors.redAccent.withValues(alpha: 0.12),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    onPressed: () => _showRejectRetroTripDialog(
                      context: context,
                      ref: ref,
                      trip: trip,
                      adminUid: currentUser?.uid ?? '',
                      adminNombre: currentUser?.nombre,
                    ),
                    icon: const Icon(Icons.close_rounded, size: 15),
                    label: const Text('Rechazar', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF059669),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    onPressed: () async {
                      try {
                        await ref.read(adminRepositoryProvider).aprobarRetroViaje(
                              tripId: trip.id,
                              adminUid: currentUser?.uid ?? '',
                              adminNombre: currentUser?.nombre,
                              idEmpresa: trip.idEmpresa,
                            );
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('✓ Viaje retroactivo aprobado y odómetro actualizado.'),
                              backgroundColor: Color(0xFF059669),
                            ),
                          );
                        }
                      } catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Error al aprobar viaje: $e'), backgroundColor: Colors.red),
                          );
                        }
                      }
                    },
                    icon: const Icon(Icons.check_rounded, size: 15),
                    label: const Text('Aprobar', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Future<void> _showRejectRetroTripDialog({
    required BuildContext context,
    required WidgetRef ref,
    required TripModel trip,
    required String adminUid,
    String? adminNombre,
  }) async {
    final motivoCtrl = TextEditingController();
    final formKey = GlobalKey<FormState>();
    final motivo = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ctx.palette.bgSurface,
        title: Text(
          'Rechazar Viaje Retroactivo',
          style: TextStyle(color: ctx.palette.textPrimary, fontWeight: FontWeight.bold),
        ),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${trip.origin} → ${trip.destination} (${DateFormat('dd/MM/yyyy').format(trip.startDate)})',
                style: TextStyle(color: ctx.palette.textSecondary, fontSize: 12.5),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: motivoCtrl,
                maxLines: 2,
                style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
                decoration: InputDecoration(
                  labelText: 'Motivo del rechazo *',
                  hintText: 'Ej: Servicio duplicado o sin respaldo de guía',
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
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent, foregroundColor: Colors.white),
            onPressed: () {
              if (!formKey.currentState!.validate()) return;
              Navigator.pop(ctx, motivoCtrl.text.trim());
            },
            child: const Text('Confirmar Rechazo'),
          ),
        ],
      ),
    );
    motivoCtrl.dispose();
    if (motivo == null || motivo.length < 5) return;
    try {
      await ref.read(adminRepositoryProvider).rechazarRetroViaje(
            tripId: trip.id,
            adminUid: adminUid,
            motivo: motivo,
            adminNombre: adminNombre,
            idEmpresa: trip.idEmpresa,
          );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Viaje retroactivo rechazado (Cancelado sin afectar odómetro).'),
            backgroundColor: Colors.orange,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al rechazar viaje: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  // --- LISTAS Y DIÁLOGOS DE MÁXIMA ESTABILIDAD Y SEGURIDAD NUMÉRICA ---

  Widget _buildTripsList(List<TripModel> trips, BuildContext context, WidgetRef ref, List<VehicleModel> vehicles) {
    final baseline = ref.watch(routeTariffBaselineProvider).value ?? const {};
    final drivers = ref.watch(choferesProvider).value ?? const [];
    final config = ref.watch(companyConfigProvider).value;
    final currentUser = ref.read(currentUserProfileProvider).value;

    return Column(children: trips.map<Widget>((t) {
      final vehicle = vehicles.firstWhere(
        (v) => v.id == t.vehicleId || v.patente == t.vehicleId, 
        orElse: () => VehicleModel(id: '', patente: t.vehicleId ?? 'S/P', idEmpresa: '')
      );
      final anomaly = baseline.evaluateTariff(
        origin: t.origin,
        client: t.client,
        destination: t.destination,
        enteredValue: t.value,
      );
      final isProgramado = t.status == 'Programado';
      final isEnRuta = t.status == 'En Ruta';
      final idLabel = (t.osNumber != null && t.osNumber!.isNotEmpty)
          ? 'OS: ${t.osNumber}'
          : ((t.containerNumber != null && t.containerNumber!.isNotEmpty)
              ? t.containerNumber!
              : (t.guideNumber ?? 'S/ID'));

      final isCompactRow = MediaQuery.sizeOf(context).width < 680;
      final totalAmountText = _fmt(t.value + (t.extraCostos ?? 0) + (t.sobreEstadia ?? 0));

      Widget buildActions() {
        if (t.isBloqueadoPorLiquidacion || (!isProgramado && !isEnRuta)) {
          return const SizedBox.shrink();
        }
        return Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (isProgramado)
              TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: Colors.blueAccent,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () async {
                  try {
                    await ref.read(tripRepositoryProvider).iniciarViajeDesdeWeb(
                          tripId: t.id,
                          adminUid: currentUser?.uid ?? '',
                          adminNombre: currentUser?.nombre,
                        );
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Viaje iniciado en ruta desde Web.'),
                          backgroundColor: Color(0xFF059669),
                        ),
                      );
                    }
                  } catch (e) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Error al iniciar viaje: $e'), backgroundColor: Colors.redAccent),
                      );
                    }
                  }
                },
                icon: const Icon(Icons.play_arrow_rounded, size: 15),
                label: const Text('Iniciar', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
              ),
            if (isEnRuta)
              PopupMenuButton<TripMilestone>(
                tooltip: 'Actualizar hito desde Web',
                onSelected: (m) async {
                  try {
                    await ref.read(tripRepositoryProvider).actualizarHitoDesdeWeb(
                          tripId: t.id,
                          milestone: m,
                          adminUid: currentUser?.uid ?? '',
                          adminNombre: currentUser?.nombre,
                        );
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('Hito actualizado: ${m.label}'),
                          backgroundColor: const Color(0xFF059669),
                        ),
                      );
                    }
                  } catch (e) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Error al actualizar hito: $e'), backgroundColor: Colors.redAccent),
                      );
                    }
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: TripMilestone.enRutaOrigen, child: Text('En Ruta a Origen')),
                  PopupMenuItem(value: TripMilestone.enFaenaCarga, child: Text('En Faena (Carga / Retiro)')),
                  PopupMenuItem(value: TripMilestone.enRutaDestino, child: Text('En Ruta a Destino')),
                  PopupMenuItem(value: TripMilestone.enDestinoDescarga, child: Text('Llegada a Destino (Descarga)')),
                  PopupMenuItem(value: TripMilestone.retornoBase, child: Text('Retorno a Base / Cierre')),
                ],
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Icon(Icons.flag_outlined, size: 16, color: Colors.blueAccent),
                ),
              ),
            TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: const Color(0xFF059669),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () async {
                final closed = await WebFinalizeTripDialog.show(
                  context: context,
                  trip: t,
                  vehicles: vehicles,
                  drivers: drivers,
                  config: config,
                  allowFromProgramado: isProgramado,
                );
                if (closed == true && context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('✓ Viaje finalizado desde Web y odómetro actualizado.'),
                      backgroundColor: Color(0xFF059669),
                    ),
                  );
                }
              },
              icon: const Icon(Icons.task_alt_rounded, size: 14),
              label: const Text('Finalizar', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
            ),
          ],
        );
      }

      return InkWell(
        onTap: () => _showEditTripDialog(context, ref, t, vehicles),
        child: Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: AppTheme.panelDecoration(context, radius: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Container(width: 8, height: 8, decoration: BoxDecoration(color: t.billingType == 'OS' ? context.palette.textMuted : Colors.orange, shape: BoxShape.circle)),
                const SizedBox(width: 10),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text(t.displayRoute3Steps, style: const TextStyle(fontWeight: FontWeight.w500, fontSize: 13), overflow: TextOverflow.ellipsis)),
                    if (t.isBloqueadoPorLiquidacion) ...[
                      const SizedBox(width: 6),
                      Tooltip(
                        message: 'Viaje bloqueado por liquidación/facturación (${t.status})',
                        child: const Icon(Icons.lock_outline, size: 13, color: Colors.amber),
                      ),
                    ],
                    if (!isCompactRow) ...[
                      if (isProgramado) ...[
                        const SizedBox(width: 6),
                        _infoBadge('Programado', Colors.blueAccent),
                      ] else if (isEnRuta) ...[
                        const SizedBox(width: 6),
                        _infoBadge('En Ruta', Colors.amber),
                      ] else if (t.status == 'Pendiente_Aprobacion') ...[
                        const SizedBox(width: 6),
                        _infoBadge('Pend. Aprob.', Colors.amber),
                      ] else if (t.status == 'Cancelado') ...[
                        const SizedBox(width: 6),
                        _infoBadge('Cancelado', Colors.redAccent),
                      ],
                    ],
                    const SizedBox(width: 6),
                    Text(vehicle.patente, style: TextStyle(color: context.palette.textMuted, fontSize: 10))
                  ]),
                  Row(children: [
                    Expanded(
                      child: Text(
                        '[${DateFormat('dd/MM').format(t.startDate)}] ${t.client} | $idLabel'
                        '${t.osNumber != null && t.containerNumber != null && t.containerNumber!.isNotEmpty ? ' · ${t.containerNumber}' : ''}',
                        style: const TextStyle(color: Colors.grey, fontSize: 11),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (anomaly.isAnomaly) ...[
                      const SizedBox(width: 6),
                      Tooltip(
                        message: anomaly.reason,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: anomaly.isCritical
                                ? Colors.redAccent.withValues(alpha: 0.15)
                                : Colors.amber.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: anomaly.isCritical
                                  ? Colors.redAccent
                                  : Colors.amber,
                              width: 0.8
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.warning_amber_rounded,
                                size: 11,
                                color: anomaly.isCritical
                                    ? Colors.redAccent
                                    : Colors.amber
                              ),
                              const SizedBox(width: 3),
                              Text(
                                anomaly.isCritical ? 'Tarifa Anómala' : 'Revisar Tarifa',
                                style: TextStyle(
                                  fontSize: 9,
                                  fontWeight: FontWeight.bold,
                                  color: anomaly.isCritical
                                      ? Colors.redAccent
                                      : Colors.amber
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ]),
                ])),
                if (!isCompactRow && !t.isBloqueadoPorLiquidacion && (isProgramado || isEnRuta)) ...[
                  const SizedBox(width: 8),
                  buildActions(),
                ],
                const SizedBox(width: 8),
                Text(
                  totalAmountText,
                  style: TextStyle(
                    color: context.palette.textPrimary,
                    fontWeight: FontWeight.bold,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ]),
              if (isCompactRow && (!t.isBloqueadoPorLiquidacion && (isProgramado || isEnRuta) || isProgramado || isEnRuta || t.status == 'Pendiente_Aprobacion' || t.status == 'Cancelado')) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (isProgramado) _infoBadge('Programado', Colors.blueAccent),
                    if (isEnRuta) _infoBadge('En Ruta', Colors.amber),
                    if (t.status == 'Pendiente_Aprobacion') _infoBadge('Pend. Aprob.', Colors.amber),
                    if (t.status == 'Cancelado') _infoBadge('Cancelado', Colors.redAccent),
                    buildActions(),
                  ],
                ),
              ],
            ],
          ),
        ),
      );
    }).toList());
  }

  Widget _buildExpensesList(List<ExpenseModel> expenses, List<TripModel> trips, BuildContext context, WidgetRef ref, List<VehicleModel> vehicles) {
    return _ExpensesPaymentTray(
      expenses: expenses,
      trips: trips,
      vehicles: vehicles,
      formatAmount: _fmt,
    );
  }

  void _showAddTripDialog(BuildContext context, WidgetRef ref, List<VehicleModel> vehicles) {
    final originCtrl = TextEditingController();
    final destCtrl = TextEditingController();
    final clientCtrl = TextEditingController();
    final valueCtrl = TextEditingController();
    final extraCtrl = TextEditingController();
    final sobreEstadiaCtrl = TextEditingController();
    final osCtrl = TextEditingController();
    final containerCtrl = TextEditingController();
    final guideCtrl = TextEditingController();
    final kmCtrl = TextEditingController();

    final dashboardMonth = ref.read(selectedMonthProvider);
    final now = DateTime.now();
    DateTime selectedStartDate = (dashboardMonth.year == now.year && dashboardMonth.month == now.month)
        ? now
        : DateTime(dashboardMonth.year, dashboardMonth.month, 1, 8, 0);
    DateTime selectedEndDate = selectedStartDate.add(const Duration(hours: 2));

    String? selectedVehicle;
    String? selectedDriverId;
    String billingType = TripModel.billingTypeOs;
    String tipoOperacion = 'importacion';
    bool isSubmitting = false;
    final drivers = ref.read(choferesProvider).value ?? [];
    final config = ref.read(companyConfigProvider).value;
    final dtFmt = DateFormat('dd/MM/yyyy HH:mm');

    showDialog(context: context, builder: (ctx) => Dialog(
      backgroundColor: context.palette.bgSurface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Container(
        width: adminResponsiveDialogWidth(ctx, 500),
        constraints: const BoxConstraints(maxHeight: 800),
        padding: const EdgeInsets.all(24),
        child: StatefulBuilder(builder: (context, setDialogState) {
          final rawCont = containerCtrl.text.trim();
          final contErr = rawCont.isNotEmpty ? ContainerValidator.validate(rawCont) : null;
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                Text('Registrar Viaje Realizado (Web)', style: TextStyle(color: context.palette.textPrimary, fontSize: 21, fontWeight: FontWeight.bold)),
              ]),
              const SizedBox(height: 18),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: InkWell(
                              onTap: () async {
                                final d = await showHeirlogDatePicker(context: context, initialDate: selectedStartDate, firstDate: DateTime(2020), lastDate: DateTime(2100));
                                if (d == null || !context.mounted) return;
                                final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(selectedStartDate));
                                if (!context.mounted) return;
                                if (t != null) {
                                  setDialogState(() {
                                    selectedStartDate = DateTime(d.year, d.month, d.day, t.hour, t.minute);
                                    if (selectedEndDate.isBefore(selectedStartDate)) {
                                      selectedEndDate = selectedStartDate.add(const Duration(hours: 2));
                                    }
                                  });
                                }
                              },
                              child: Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: context.palette.borderSubtle.withValues(alpha: 0.45),
                                  border: Border.all(color: context.palette.borderSubtle),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text('Inicio *', style: TextStyle(color: Colors.grey, fontSize: 10)),
                                    const SizedBox(height: 3),
                                    Text(dtFmt.format(selectedStartDate), style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 12.5)),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: InkWell(
                              onTap: () async {
                                final d = await showHeirlogDatePicker(context: context, initialDate: selectedEndDate, firstDate: DateTime(2020), lastDate: DateTime(2100));
                                if (d == null || !context.mounted) return;
                                final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(selectedEndDate));
                                if (!context.mounted) return;
                                if (t != null) {
                                  setDialogState(() {
                                    selectedEndDate = DateTime(d.year, d.month, d.day, t.hour, t.minute);
                                  });
                                }
                              },
                              child: Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: context.palette.borderSubtle.withValues(alpha: 0.45),
                                  border: Border.all(color: selectedEndDate.isBefore(selectedStartDate) ? Colors.redAccent : context.palette.borderSubtle),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text('Término Real *', style: TextStyle(color: Colors.grey, fontSize: 10)),
                                    const SizedBox(height: 3),
                                    Text(dtFmt.format(selectedEndDate), style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 12.5)),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      DropdownButtonFormField<String>(
                        initialValue: selectedDriverId,
                        isExpanded: true,
                        dropdownColor: context.palette.bgSurface,
                        style: TextStyle(color: context.palette.textPrimary),
                        decoration: const InputDecoration(labelText: 'Chofer (Requerido)', labelStyle: TextStyle(color: Colors.grey)),
                        items: drivers.map((d) => DropdownMenuItem(
                          value: d.uid,
                          child: Text(
                            '${d.nombre}${d.isChoferPasivo ? ' [SOLO WEB]' : ''}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        )).toList(),
                        onChanged: (val) => setDialogState(() => selectedDriverId = val),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(
                            child: DropdownButtonFormField<String>(
                              initialValue: billingType,
                              dropdownColor: context.palette.bgSurface,
                              style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
                              decoration: const InputDecoration(labelText: 'Facturación', labelStyle: TextStyle(color: Colors.grey)),
                              items: const [
                                DropdownMenuItem(value: TripModel.billingTypeOs, child: Text('OS (Ziyu)')),
                                DropdownMenuItem(value: TripModel.billingTypeOt, child: Text('OT')),
                                DropdownMenuItem(value: TripModel.billingTypeDirecto, child: Text('Directo')),
                              ],
                              onChanged: (val) {
                                if (val != null) setDialogState(() => billingType = val);
                              },
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: DropdownButtonFormField<String>(
                              initialValue: tipoOperacion,
                              dropdownColor: context.palette.bgSurface,
                              style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
                              decoration: const InputDecoration(labelText: 'Operación', labelStyle: TextStyle(color: Colors.grey)),
                              items: const [
                                DropdownMenuItem(value: 'importacion', child: Text('Importación')),
                                DropdownMenuItem(value: 'exportacion', child: Text('Exportación')),
                                DropdownMenuItem(value: 'carga_general', child: Text('Carga General')),
                              ],
                              onChanged: (val) {
                                if (val != null) setDialogState(() => tipoOperacion = val);
                              },
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      _buildField(originCtrl, 'Origen'),
                      const SizedBox(height: 14),
                      _buildField(destCtrl, 'Destino'),
                      const SizedBox(height: 14),
                      _buildField(clientCtrl, 'Cliente'),
                      const SizedBox(height: 14),
                      _buildNumericField(valueCtrl, 'Tarifa Flete Neto (\$)'),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(child: _buildNumericField(extraCtrl, 'Extra Costos (\$)')),
                          const SizedBox(width: 10),
                          Expanded(child: _buildNumericField(sobreEstadiaCtrl, 'Sobre Estadía (\$)')),
                        ],
                      ),
                      const SizedBox(height: 14),
                      DropdownButtonFormField<String>(
                        initialValue: selectedVehicle,
                        dropdownColor: context.palette.bgSurface,
                        style: TextStyle(color: context.palette.textPrimary),
                        decoration: const InputDecoration(labelText: 'Vehículo', labelStyle: TextStyle(color: Colors.grey)),
                        items: [
                          const DropdownMenuItem(value: null, child: Text('No asignado')),
                          ...vehicles.map((v) => DropdownMenuItem(value: v.id, child: Text(v.patente))),
                        ],
                        onChanged: (val) => setDialogState(() => selectedVehicle = val),
                      ),
                      const SizedBox(height: 14),
                      _buildField(osCtrl, 'N° OS (Medlog / Ziyu)'),
                      const SizedBox(height: 14),
                      TextField(
                        controller: containerCtrl,
                        textCapitalization: TextCapitalization.characters,
                        style: TextStyle(color: context.palette.textPrimary, fontSize: 14),
                        decoration: InputDecoration(
                          labelText: 'N° Contenedor ISO 6346',
                          labelStyle: const TextStyle(color: Colors.grey, fontSize: 13),
                          errorText: contErr,
                          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: context.palette.textMuted)),
                          focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: context.palette.textPrimary, width: 2)),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                        ),
                        onChanged: (_) => setDialogState(() {}),
                      ),
                      const SizedBox(height: 14),
                      _buildField(guideCtrl, 'N° Guía'),
                      const SizedBox(height: 14),
                      _buildNumericField(kmCtrl, 'Kilómetros Recorridos'),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 22),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                TextButton(
                  onPressed: isSubmitting ? null : () => Navigator.pop(ctx),
                  child: const Text('Cancelar', style: TextStyle(color: Colors.grey)),
                ),
                const SizedBox(width: 12),
                ElevatedButton(
                  onPressed: (isSubmitting || contErr != null)
                      ? null
                      : () async {
                          if (selectedDriverId == null) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Selecciona un conductor.'), backgroundColor: Colors.orange),
                            );
                            return;
                          }
                          if (selectedEndDate.isBefore(selectedStartDate)) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('La fecha de término no puede ser anterior al inicio.'), backgroundColor: Colors.redAccent),
                            );
                            return;
                          }
                          final profile = ref.read(currentUserProfileProvider).value;
                          final idEmpresa = (profile?.idEmpresa ?? '').trim();
                          if (idEmpresa.isEmpty) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('No se pudo identificar tu empresa. Recarga la sesión e intenta nuevamente.'),
                                backgroundColor: Colors.redAccent,
                              ),
                            );
                            return;
                          }
                          setDialogState(() => isSubmitting = true);
                          try {
                            final parsedTarifa = NumberUtils.parseClpInt(valueCtrl.text)?.toDouble() ?? 0.0;
                            final parsedExtra = NumberUtils.parseClpInt(extraCtrl.text)?.toDouble() ?? 0.0;
                            final parsedEstadia = NumberUtils.parseClpInt(sobreEstadiaCtrl.text)?.toDouble() ?? 0.0;
                            final driver = drivers.where((d) => d.uid == selectedDriverId).firstOrNull;
                            final safeConfig = config ?? CompanyConfigModel(idEmpresa: idEmpresa);

                            final String comTipo;
                            final double? comPct;
                            if (driver?.tipoComision == 'sin_comision') {
                              comTipo = 'sin_comision';
                              comPct = 0.0;
                            } else if (driver?.tipoComision == 'porcentaje_personalizado' &&
                                driver?.porcentajeComisionPersonalizado != null) {
                              comTipo = 'porcentaje_conductor';
                              comPct = driver!.porcentajeComisionPersonalizado!;
                            } else {
                              comTipo = 'porcentaje_empresa';
                              comPct = safeConfig.porcentajeComision;
                            }
                            final comMonto = comTipo == 'sin_comision'
                                ? 0.0
                                : double.parse(((parsedTarifa + parsedExtra + parsedEstadia) * (comPct / 100.0)).toStringAsFixed(0));

                            final newTrip = TripModel(
                              id: '',
                              idEmpresa: idEmpresa,
                              idChofer: selectedDriverId!,
                              idJornada: 'WEB_ADMIN',
                              startDate: selectedStartDate,
                              endDate: selectedEndDate,
                              origin: originCtrl.text,
                              destination: destCtrl.text,
                              puntoDescarga: destCtrl.text,
                              status: 'Finalizado',
                              cargoType: tipoOperacion == 'carga_general' ? 'suelta' : 'completo',
                              tipoOperacion: tipoOperacion,
                              client: clientCtrl.text,
                              mandante: clientCtrl.text,
                              value: parsedTarifa,
                              tarifaFlete: parsedTarifa,
                              billingType: billingType,
                              osNumber: osCtrl.text.trim().isNotEmpty ? osCtrl.text.trim() : null,
                              extraCostos: parsedExtra,
                              sobreEstadia: parsedEstadia,
                              containerNumber: rawCont.isNotEmpty ? ContainerValidator.clean(rawCont) : null,
                              guideNumber: guideCtrl.text.trim().isNotEmpty ? guideCtrl.text.trim() : null,
                              vehicleId: selectedVehicle,
                              totalKm: NumberUtils.parseClDecimal(kmCtrl.text) ?? 0.0,
                              comisionTipoAplicado: comTipo,
                              comisionPorcentajeAplicado: comPct,
                              comisionMontoCalculado: comMonto,
                              comments: 'Registrado manualmente por ADMIN',
                            );
                            await ref.read(adminRepositoryProvider).createFinalizedWebTrip(
                                  trip: newTrip,
                                  adminUid: profile?.uid ?? 'admin',
                                  adminNombre: profile?.nombre,
                                );
                            if (ctx.mounted) Navigator.pop(ctx);
                          } catch (e) {
                            if (context.mounted) {
                              setDialogState(() => isSubmitting = false);
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Error al guardar viaje: $e'), backgroundColor: Colors.redAccent),
                              );
                            }
                          }
                        },
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.white, foregroundColor: Colors.black, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)), padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 16)),
                  child: Text(isSubmitting ? 'Guardando...' : 'Guardar', style: const TextStyle(fontWeight: FontWeight.bold)),
                ),
              ]),
            ],
          );
        }),
      ),
    )).whenComplete(() {
      originCtrl.dispose();
      destCtrl.dispose();
      clientCtrl.dispose();
      valueCtrl.dispose();
      extraCtrl.dispose();
      sobreEstadiaCtrl.dispose();
      osCtrl.dispose();
      containerCtrl.dispose();
      guideCtrl.dispose();
      kmCtrl.dispose();
    });
  }

  @visibleForTesting
  void openEditTripDialogForTest(
    BuildContext context,
    WidgetRef ref,
    TripModel trip,
    List<VehicleModel> vehicles, {
    GpsHistoricalTrip? gpsOverride,
    List<PuntoInfraestructuraModel>? tollPlazasOverride,
  }) {
    _showEditTripDialog(
      context,
      ref,
      trip,
      vehicles,
      gpsOverride: gpsOverride,
      tollPlazasOverride: tollPlazasOverride,
    );
  }

  void _showEditTripDialog(
    BuildContext context,
    WidgetRef ref,
    dynamic t,
    List<VehicleModel> vehicles, {
    GpsHistoricalTrip? gpsOverride,
    List<PuntoInfraestructuraModel>? tollPlazasOverride,
  }) {
    final originCtrl = TextEditingController(text: (t.origin ?? "").toString());
    final destCtrl = TextEditingController(text: (t.destination ?? "").toString());
    final clientCtrl = TextEditingController(text: (t.client ?? "").toString());
    final valueCtrl = TextEditingController(text: (t.value ?? 0).toStringAsFixed(0));
    final extraCtrl = TextEditingController(text: (t.extraCostos ?? 0).toStringAsFixed(0));
    final sobreEstadiaCtrl = TextEditingController(text: (t.sobreEstadia ?? 0).toStringAsFixed(0));
    final osCtrl = TextEditingController(text: (t is TripModel ? (t.osNumber ?? '') : '').toString());
    final containerCtrl = TextEditingController(text: (t.containerNumber ?? "").toString());
    final guideCtrl = TextEditingController(text: (t.guideNumber ?? "").toString());
    final kmCtrl = TextEditingController(text: (t.totalKm ?? 0).toStringAsFixed(1));
    final matchedVehicle = TmsBackbone.findVehicle(t.vehicleId, vehicles) ??
        (t is TripModel ? TmsBackbone.findVehicle(t.vehicleDocId, vehicles) : null);
    String? selectedVehicle = matchedVehicle?.id;
    String selectedBillingType = (t is TripModel && TripModel.billingTypesValidos.contains(t.billingType))
        ? t.billingType
        : TripModel.billingTypeOs;

    final targetPlate = matchedVehicle?.patente ?? t.vehicleId ?? '';
    final modoGps = ref.read(modoGpsServiceProvider);
    final DateTime startTime = t.startDate;
    DateTime? selectedEndDate = t.endDate;
    final timeFmt = DateFormat('dd/MM HH:mm');
    final expenses = ref.read(monthlyExpensesProvider).value ?? [];
    final config = ref.read(companyConfigProvider).value;
    final drivers = ref.read(choferesProvider).value ?? const [];
    final rendimientoVigente = TmsBackbone.resolveVehicleEfficiency(matchedVehicle);
    final precioDieselNeto = TmsBackbone.resolveDieselNetoPrice(
      refDate: startTime,
      vehicleIdOrPlate: targetPlate,
      vehicles: vehicles,
      fuelExpenses: expenses,
      config: config,
    );

    // Bloque 4C (0 lecturas Firestore extra): reutiliza `monthlyExpensesProvider` ya en memoria
    // y el catálogo de peajes de sesión (si ya fue cargado por Despacho o Torre de Control).
    final initialTripTolls =
        TripTollAuditService.filterRegisteredTollsForTrip(expenses, t.id.toString());
    final double initialRegisteredTolls =
        initialTripTolls.fold<double>(0.0, (sum, e) => sum + e.amount);
    final peajesCtrl = TextEditingController(text: initialRegisteredTolls.toStringAsFixed(0));
    List<PuntoInfraestructuraModel> loadedTollPlazas =
        tollPlazasOverride ?? TripTollAuditService.sessionCachedTollPlazas;
    List<GpsDetectedTollPass> queuedGpsPasses = const [];
    bool isLoadingTollCatalog = false;
    final bool isTripLocked = t is TripModel && t.isBloqueadoPorLiquidacion;

    // B07A: Guarda segura de ventana GPS — JAMÁS consultar días acumulados si endDate == null o > 72 h
    GpsTelemetryWindowEvaluation gpsWindow = GpsTelemetryWindowGuard.evaluate(
      startDate: startTime,
      endDate: selectedEndDate,
    );
    Future<GpsHistoricalTrip?> gpsHistoryFuture = gpsOverride != null
        ? Future.value(gpsOverride)
        : ((targetPlate.isEmpty || !gpsWindow.canQueryGps)
            ? Future.value(null)
            : modoGps.fetchTripInterval(
                plate: targetPlate,
                startTime: startTime,
                endTime: selectedEndDate!,
                idEmpresa: t.idEmpresa,
              ));

    Future<void>? routeCompleted;
    showDialog(context: context, builder: (ctx) {
      routeCompleted ??= ModalRoute.of(ctx)?.completed;
      return Dialog(
      backgroundColor: context.palette.bgSurface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Container(
        width: adminResponsiveDialogWidth(ctx, 950),
        constraints: const BoxConstraints(maxHeight: 780),
        padding: EdgeInsets.all(24),
        child: StatefulBuilder(builder: (context, setDialogState) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Row(
                children: [
                  Container(
                    padding: EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.blueAccent.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.edit_note, color: Colors.blueAccent, size: 22),
                  ),
                  SizedBox(width: 12),
                  Text('Editar Viaje', style: TextStyle(color: context.palette.textPrimary, fontSize: 22, fontWeight: FontWeight.bold)),
                  if (t is TripModel && t.isBloqueadoPorLiquidacion) ...[
                    const SizedBox(width: 10),
                    Tooltip(
                      message: 'Viaje bloqueado por liquidación/facturación',
                      child: _infoBadge('Bloqueado (${t.status})', Colors.amber),
                    ),
                  ],
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (t is TripModel &&
                      !t.isBloqueadoPorLiquidacion &&
                      (t.status == 'Programado' || t.status == 'En Ruta')) ...[
                    TextButton.icon(
                      onPressed: () async {
                        Navigator.pop(ctx);
                        await WebFinalizeTripDialog.show(
                          context: context,
                          trip: t,
                          vehicles: vehicles,
                          drivers: drivers,
                          config: config,
                          allowFromProgramado: t.status == 'Programado',
                        );
                      },
                      icon: const Icon(Icons.task_alt_rounded, size: 16, color: Color(0xFF059669)),
                      label: const Text(
                        'Finalizar Web',
                        style: TextStyle(color: Color(0xFF059669), fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                  if (t is TripModel && t.status != 'Cancelado')
                    Tooltip(
                      message: t.isBloqueadoPorLiquidacion
                          ? 'Viaje bloqueado por liquidación/facturación'
                          : 'Anular servicio con motivo obligatorio',
                      child: TextButton(
                        onPressed: t.isBloqueadoPorLiquidacion
                            ? null
                            : () async {
                                final motivoCtrl = TextEditingController();
                                final formKey = GlobalKey<FormState>();
                                final motivo = await showDialog<String>(
                                  context: context,
                                  builder: (c2) => AlertDialog(
                                    backgroundColor: c2.palette.bgSurface,
                                    title: Text('Anular Viaje', style: TextStyle(color: c2.palette.textPrimary, fontWeight: FontWeight.bold)),
                                    content: Form(
                                      key: formKey,
                                      child: TextFormField(
                                        controller: motivoCtrl,
                                        maxLines: 2,
                                        style: TextStyle(color: c2.palette.textPrimary, fontSize: 13),
                                        decoration: InputDecoration(
                                          labelText: 'Motivo de cancelación *',
                                          hintText: 'Ej: Servicio suspendido por mandante',
                                          filled: true,
                                          fillColor: c2.palette.bgSurfaceElevated,
                                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                                        ),
                                        validator: (v) => (v == null || v.trim().length < 5)
                                            ? 'Ingresa un motivo de al menos 5 caracteres.'
                                            : null,
                                      ),
                                    ),
                                    actions: [
                                      TextButton(onPressed: () => Navigator.pop(c2), child: const Text('Cancelar')),
                                      ElevatedButton(
                                        style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent, foregroundColor: Colors.white),
                                        onPressed: () {
                                          if (!formKey.currentState!.validate()) return;
                                          Navigator.pop(c2, motivoCtrl.text.trim());
                                        },
                                        child: const Text('Confirmar Anulación'),
                                      ),
                                    ],
                                  ),
                                );
                                motivoCtrl.dispose();
                                if (motivo == null || motivo.length < 5) return;
                                try {
                                  final curUser = ref.read(currentUserProfileProvider).value;
                                  await ref.read(adminRepositoryProvider).anularDespacho(
                                        tripId: t.id,
                                        motivo: motivo,
                                        adminUid: curUser?.uid ?? '',
                                        adminNombre: curUser?.nombre,
                                        idEmpresa: t.idEmpresa,
                                      );
                                  if (ctx.mounted) Navigator.pop(ctx);
                                } catch (e) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(content: Text('No se pudo anular: $e'), backgroundColor: Colors.redAccent),
                                    );
                                  }
                                }
                              },
                        child: Text(
                          'Anular',
                          style: TextStyle(
                            color: t.isBloqueadoPorLiquidacion ? Colors.grey : Colors.orangeAccent,
                          ),
                        ),
                      ),
                    ),
                  Tooltip(
                    message: (t is TripModel && t.isBloqueadoPorLiquidacion)
                        ? 'Viaje bloqueado por liquidación/facturación'
                        : 'Eliminar viaje',
                    child: TextButton(
                      onPressed: (t is TripModel && t.isBloqueadoPorLiquidacion)
                          ? null
                          : () async {
                              final confirm = await _showDeleteConfirm(context, 'viaje');
                              if (confirm) {
                                try {
                                  await ref.read(adminRepositoryProvider).deleteTrip(t.id);
                                  if (ctx.mounted) Navigator.pop(ctx);
                                } catch (e) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(content: Text('No se pudo eliminar: $e'), backgroundColor: Colors.redAccent),
                                    );
                                  }
                                }
                              }
                            },
                      child: Text(
                        'Eliminar',
                        style: TextStyle(
                          color: (t is TripModel && t.isBloqueadoPorLiquidacion)
                              ? Colors.grey
                              : Colors.redAccent,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ]),
            SizedBox(height: 20),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ── COLUMNA IZQUIERDA: FORMULARIO COMERCIAL ──
                  Expanded(
                    flex: 5,
                    child: SingleChildScrollView(
                      padding: EdgeInsets.only(right: 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('DATOS DEL VIAJE', style: TextStyle(color: context.palette.textSecondary, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1)),
                          const SizedBox(height: 12),
                          _buildField(originCtrl, 'Origen'),
                          const SizedBox(height: 14),
                          _buildField(destCtrl, 'Destino'),
                          const SizedBox(height: 14),
                          _buildField(clientCtrl, 'Cliente'),
                          const SizedBox(height: 14),
                          _buildNumericField(valueCtrl, 'Valor Base (\$)'),
                          Builder(builder: (_) {
                            final baseline = ref.read(routeTariffBaselineProvider).value ?? const {};
                            final anomaly = baseline.evaluateTariff(
                              origin: originCtrl.text,
                              client: clientCtrl.text,
                              destination: destCtrl.text,
                              enteredValue: NumberUtils.parseClpInt(valueCtrl.text)?.toDouble() ?? 0,
                            );
                            final suggested = baseline.getSuggestedTariff(
                              origin: originCtrl.text,
                              client: clientCtrl.text,
                              destination: destCtrl.text,
                            );
                            if (anomaly.isAnomaly) {
                              return Padding(
                                padding: const EdgeInsets.only(top: 4, bottom: 8),
                                child: Text(
                                  anomaly.reason,
                                  style: TextStyle(
                                    color: anomaly.isCritical ? Colors.redAccent : Colors.amber,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              );
                            }
                            if (suggested != null) {
                              return Padding(
                                padding: const EdgeInsets.only(top: 4, bottom: 8),
                                child: Text(
                                  '✓ En rango histórico (Promedio: ${_fmt(suggested)})',
                                  style: TextStyle(color: context.palette.successText, fontSize: 11),
                                ),
                              );
                            }
                            return const SizedBox.shrink();
                          }),
                          SizedBox(height: 14),
                          _buildNumericField(extraCtrl, 'Extra Costos (\$)'),
                          SizedBox(height: 14),
                          _buildNumericField(sobreEstadiaCtrl, 'Sobre Estadía (\$)'),
                          const SizedBox(height: 14),
                          TextField(
                            key: const Key('edit_trip_peajes_field'),
                            controller: peajesCtrl,
                            enabled: !isTripLocked,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            inputFormatters: [DecimalTextInputFormatter()],
                            onChanged: (_) => setDialogState(() {
                              queuedGpsPasses = const [];
                            }),
                            style: TextStyle(color: context.palette.textPrimary, fontSize: 14),
                            decoration: InputDecoration(
                              labelText: 'Peajes del Viaje (\$ · Exento)',
                              labelStyle: const TextStyle(color: Colors.grey, fontSize: 13),
                              prefixIcon: Icon(
                                Icons.toll_rounded,
                                size: 18,
                                color: isTripLocked ? Colors.grey : context.palette.infoText,
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: BorderSide(color: context.palette.textMuted),
                              ),
                              disabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: BorderSide(color: context.palette.borderSubtle),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: BorderSide(color: context.palette.textPrimary, width: 2),
                              ),
                              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                            ),
                          ),
                          Builder(builder: (_) {
                            final parsedPeajes =
                                NumberUtils.parseClpInt(peajesCtrl.text)?.toDouble() ?? 0.0;
                            final delta = (parsedPeajes - initialRegisteredTolls).round();
                            final hasDelta = delta != 0 || queuedGpsPasses.isNotEmpty;
                            final deltaSign = delta > 0 ? '+' : '';
                            return Padding(
                              padding: const EdgeInsets.only(top: 5, left: 4),
                              child: Text(
                                hasDelta
                                    ? 'Registrados: ${_fmt(initialRegisteredTolls)} · Ajuste al guardar: $deltaSign${_fmt(delta.toDouble())} (Exento IVA · no altera Ziyu)'
                                    : 'Costo operativo exento IVA (${initialTripTolls.length} reg.) · no altera tarifa Ziyu',
                                style: TextStyle(
                                  color: hasDelta ? Colors.amber : context.palette.textMuted,
                                  fontSize: 10.5,
                                  fontWeight: hasDelta ? FontWeight.w600 : FontWeight.normal,
                                ),
                              ),
                            );
                          }),
                          SizedBox(height: 14),
                          Row(children: [
                            Icon(Icons.local_shipping, color: context.palette.textPrimary, size: 20),
                            SizedBox(width: 12),
                            Expanded(child: DropdownButtonFormField<String>(initialValue: selectedVehicle, dropdownColor: context.palette.bgSurface, style: TextStyle(color: context.palette.textPrimary), decoration: InputDecoration(labelText: 'Vehículo', labelStyle: TextStyle(color: Colors.grey, fontSize: 12), border: UnderlineInputBorder(borderSide: BorderSide(color: context.palette.textMuted))), items: [DropdownMenuItem(value: null, child: Text('No asignado')), ...vehicles.map((v) => DropdownMenuItem(value: v.id, child: Text(v.patente)))], onChanged: (val) => setDialogState(() => selectedVehicle = val))),
                          ]),
                          const SizedBox(height: 14),
                          Row(
                            children: [
                              Expanded(
                                flex: 3,
                                child: _buildField(osCtrl, 'N° OS (Medlog / Ziyu)'),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                flex: 2,
                                child: DropdownButtonFormField<String>(
                                  initialValue: selectedBillingType,
                                  isExpanded: true,
                                  dropdownColor: context.palette.bgSurface,
                                  style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
                                  decoration: const InputDecoration(
                                    labelText: 'Facturación',
                                    labelStyle: TextStyle(color: Colors.grey, fontSize: 12),
                                  ),
                                  items: const [
                                    DropdownMenuItem(value: TripModel.billingTypeOs, child: Text('OS (Ziyu)', overflow: TextOverflow.ellipsis)),
                                    DropdownMenuItem(value: TripModel.billingTypeOt, child: Text('OT', overflow: TextOverflow.ellipsis)),
                                    DropdownMenuItem(value: TripModel.billingTypeDirecto, child: Text('Directo', overflow: TextOverflow.ellipsis)),
                                  ],
                                  onChanged: (val) {
                                    if (val != null) setDialogState(() => selectedBillingType = val);
                                  },
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          _buildField(containerCtrl, 'N° Contenedor ISO 6346'),
                          const SizedBox(height: 14),
                          _buildField(guideCtrl, 'N° Guía'),
                          const SizedBox(height: 14),
                          InkWell(
                            onTap: () async {
                              final base = selectedEndDate ?? startTime;
                              final d = await showHeirlogDatePicker(
                                context: context,
                                initialDate: base,
                                firstDate: DateTime(2020),
                                lastDate: DateTime(2100),
                              );
                              if (d == null || !context.mounted) return;
                              final pickedTime = await showTimePicker(
                                context: context,
                                initialTime: TimeOfDay.fromDateTime(base),
                              );
                              if (!context.mounted || pickedTime == null) return;
                              setDialogState(() {
                                selectedEndDate = DateTime(d.year, d.month, d.day, pickedTime.hour, pickedTime.minute);
                                gpsWindow = GpsTelemetryWindowGuard.evaluate(
                                  startDate: startTime,
                                  endDate: selectedEndDate,
                                );
                                gpsHistoryFuture = (targetPlate.isEmpty || !gpsWindow.canQueryGps)
                                    ? Future.value(null)
                                    : modoGps.fetchTripInterval(
                                        plate: targetPlate,
                                        startTime: startTime,
                                        endTime: selectedEndDate!,
                                        idEmpresa: t.idEmpresa,
                                      );
                              });
                            },
                            child: Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                              decoration: BoxDecoration(
                                color: context.palette.borderSubtle.withValues(alpha: 0.45),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: gpsWindow.canQueryGps
                                      ? context.palette.borderSubtle
                                      : Colors.amber.withValues(alpha: 0.65),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.event_available_outlined,
                                    size: 16,
                                    color: gpsWindow.canQueryGps ? Colors.blueAccent : Colors.amber,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        const Text('Fecha / Hora de Término (para GPS acotado)', style: TextStyle(color: Colors.grey, fontSize: 10)),
                                        Text(
                                          selectedEndDate != null
                                              ? DateFormat('dd/MM/yyyy HH:mm').format(selectedEndDate!)
                                              : 'Sin fecha de cierre — tocar para definir',
                                          style: TextStyle(
                                            color: selectedEndDate != null ? context.palette.textPrimary : Colors.amber,
                                            fontWeight: FontWeight.bold,
                                            fontSize: 12.5,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),
                          _buildNumericField(kmCtrl, 'Kilómetros Recorridos'),
                        ],
                      ),
                    ),
                  ),

                  // ── SEPARADOR VERTICAL ──
                  VerticalDivider(color: context.palette.borderSubtle, width: 24),

                  // ── COLUMNA DERECHA: RESUMEN GPS, HITOS Y ESTIMACIÓN DE COMBUSTIBLE ──
                  Expanded(
                    flex: 6,
                    child: Container(
                      padding: EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: context.palette.borderSubtle.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: context.palette.borderSubtle),
                      ),
                      child: FutureBuilder<GpsHistoricalTrip?>(
                        future: gpsHistoryFuture,
                        builder: (context, snapshot) {
                          if (snapshot.connectionState == ConnectionState.waiting) {
                            return Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  CircularProgressIndicator(color: Colors.blueAccent),
                                  SizedBox(height: 14),
                                  Text('Cargando telemetría e hitos de ModoGPS...', style: TextStyle(color: context.palette.textSecondary, fontSize: 12)),
                                ],
                              ),
                            );
                          }

                          final hTrip = snapshot.data;
                          final currentSelectedVehicle = selectedVehicle != null
                              ? TmsBackbone.findVehicle(selectedVehicle, vehicles)
                              : matchedVehicle;
                          final double kmCalculados = hTrip?.totalDistanceKm ?? t.totalKm ?? 0.0;
                          final int idleMin = hTrip?.idleMinutes ?? 0;
                          final double ralentiLh = currentSelectedVehicle?.consumoRalentiLitrosHora ?? 2.0;
                          final double idleLts = (idleMin / 60.0) * ralentiLh;
                          final double litrosRuta = kmCalculados > 0 ? (kmCalculados / rendimientoVigente) : 0.0;
                          final double litrosEstimados = litrosRuta + idleLts;
                          final double costoCombustibleEstimado = litrosEstimados * precioDieselNeto;

                          final tollSummary = (t is TripModel)
                              ? TripTollAuditService.buildAuditSummary(
                                  trip: t,
                                  monthlyExpenses: expenses,
                                  gpsTrip: hTrip,
                                  tollPlazas: loadedTollPlazas,
                                  vehicle: currentSelectedVehicle,
                                )
                              : TripTollSummary.empty;
                          final double displayedTollCost =
                              NumberUtils.parseClpInt(peajesCtrl.text)?.toDouble() ??
                                  tollSummary.registeredTotal;
                          final bool hasPendingTollChange =
                              (displayedTollCost - initialRegisteredTolls).abs() >= 1.0;

                          return SingleChildScrollView(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  alignment: WrapAlignment.spaceBetween,
                                  children: [
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(Icons.satellite_alt, color: Colors.blueAccent, size: 18),
                                        const SizedBox(width: 8),
                                        Flexible(
                                          child: Text(
                                            'TELEMETRÍA E HITOS DE RUTA',
                                            style: TextStyle(
                                              color: context.palette.textPrimary,
                                              fontSize: 12,
                                              fontWeight: FontWeight.bold,
                                              letterSpacing: 0.8,
                                            ),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: Colors.blue.withValues(alpha: 0.15),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        (hTrip?.journeyStart != null && hTrip?.journeyEnd != null)
                                            ? '${timeFmt.format(hTrip!.journeyStart!.determinedStartTime)} - ${timeFmt.format(hTrip.journeyEnd!.determinedEndTime)}'
                                            : (selectedEndDate != null
                                                ? '${timeFmt.format(startTime)} - ${timeFmt.format(selectedEndDate!)}'
                                                : '${timeFmt.format(startTime)} - Sin cierre'),
                                        style: TextStyle(
                                          color: gpsWindow.canQueryGps ? Colors.blueAccent : Colors.amber,
                                          fontSize: 11,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                SizedBox(height: 16),

                                // Métricas rápidas (4 tarjetas: Distancia GPS, Diesel + Ralentí, Costo Combustible y Costo Peajes)
                                LayoutBuilder(
                                  builder: (ctxCards, constraints) {
                                    final distCard = Container(
                                      padding: const EdgeInsets.all(10),
                                      decoration: BoxDecoration(
                                        color: context.palette.bgSurfaceElevated,
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(color: context.palette.borderSubtle),
                                      ),
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text('Distancia GPS', style: TextStyle(color: context.palette.textMuted, fontSize: 10), maxLines: 1, overflow: TextOverflow.ellipsis),
                                          const SizedBox(height: 4),
                                          Text('${kmCalculados.toStringAsFixed(1)} KM', style: TextStyle(color: context.palette.successText, fontSize: 14, fontWeight: FontWeight.bold), maxLines: 1, overflow: TextOverflow.ellipsis),
                                        ],
                                      ),
                                    );
                                    final dieselCard = Container(
                                      padding: const EdgeInsets.all(10),
                                      decoration: BoxDecoration(
                                        color: context.palette.bgSurfaceElevated,
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(color: context.palette.borderSubtle),
                                      ),
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text('Diesel + Ralentí', style: TextStyle(color: context.palette.textMuted, fontSize: 10), maxLines: 1, overflow: TextOverflow.ellipsis),
                                          const SizedBox(height: 4),
                                          Text('${litrosEstimados.toStringAsFixed(1)} Lts', style: TextStyle(color: context.palette.accentText, fontSize: 14, fontWeight: FontWeight.bold), maxLines: 1, overflow: TextOverflow.ellipsis),
                                          if (idleMin > 0)
                                            Text('+${idleLts.toStringAsFixed(1)} L (${idleMin}m ralentí)', style: TextStyle(color: context.palette.textMuted, fontSize: 9), maxLines: 1, overflow: TextOverflow.ellipsis),
                                        ],
                                      ),
                                    );
                                    final fuelCostCard = Container(
                                      padding: const EdgeInsets.all(10),
                                      decoration: BoxDecoration(
                                        color: context.palette.bgSurfaceElevated,
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(color: context.palette.borderSubtle),
                                      ),
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text('Costo Combustible', style: TextStyle(color: context.palette.textMuted, fontSize: 10), maxLines: 1, overflow: TextOverflow.ellipsis),
                                          const SizedBox(height: 4),
                                          Text(_fmt(costoCombustibleEstimado), style: TextStyle(color: context.palette.accentText, fontSize: 14, fontWeight: FontWeight.bold), maxLines: 1, overflow: TextOverflow.ellipsis),
                                        ],
                                      ),
                                    );
                                    final tollCard = EditTripTollKpiCard(
                                      key: const Key('edit_trip_toll_kpi_card'),
                                      displayedTollCost: displayedTollCost,
                                      summary: tollSummary,
                                      hasPendingManualChange: hasPendingTollChange,
                                      hasQueuedGpsApply: queuedGpsPasses.isNotEmpty,
                                    );

                                    if (constraints.maxWidth >= 430) {
                                      return Row(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Expanded(child: distCard),
                                          const SizedBox(width: 8),
                                          Expanded(child: dieselCard),
                                          const SizedBox(width: 8),
                                          Expanded(child: fuelCostCard),
                                          const SizedBox(width: 8),
                                          Expanded(child: tollCard),
                                        ],
                                      );
                                    }
                                    return Column(
                                      children: [
                                        Row(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Expanded(child: distCard),
                                            const SizedBox(width: 8),
                                            Expanded(child: dieselCard),
                                          ],
                                        ),
                                        const SizedBox(height: 8),
                                        Row(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Expanded(child: fuelCostCard),
                                            const SizedBox(width: 8),
                                            Expanded(child: tollCard),
                                          ],
                                        ),
                                      ],
                                    );
                                  },
                                ),
                                SizedBox(height: 16),

                                if (!gpsWindow.canQueryGps && gpsWindow.warningMessage != null) ...[
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(
                                      color: Colors.amber.withValues(alpha: 0.12),
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(color: Colors.amber.withValues(alpha: 0.5)),
                                    ),
                                    child: Row(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        const Icon(Icons.warning_amber_rounded, color: Colors.amber, size: 18),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            gpsWindow.warningMessage!,
                                            style: const TextStyle(
                                              color: Colors.amber,
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  SizedBox(
                                    width: double.infinity,
                                    child: ElevatedButton.icon(
                                      style: ElevatedButton.styleFrom(
                                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                      ),
                                      onPressed: null,
                                      icon: const Icon(Icons.auto_fix_high, size: 16),
                                      label: const Text(
                                        'Aplicar KM Calculados por GPS al Viaje',
                                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 16),
                                ] else if (gpsWindow.canApplyGpsKm &&
                                    hTrip != null &&
                                    (hTrip.totalDistanceKm > 0) &&
                                    (t.totalKm == null || (hTrip.totalDistanceKm - t.totalKm!).abs() > 0.5)) ...[
                                  SizedBox(
                                    width: double.infinity,
                                    child: ElevatedButton.icon(
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: context.palette.successText.withValues(alpha: 0.15),
                                        foregroundColor: context.palette.successText,
                                        side: BorderSide(color: context.palette.successText, width: 0.8),
                                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                      ),
                                      onPressed: () {
                                        setDialogState(() {
                                          kmCtrl.text = hTrip.totalDistanceKm.toStringAsFixed(1);
                                        });
                                      },
                                      icon: const Icon(Icons.auto_fix_high, size: 16),
                                      label: const Text('Aplicar KM Calculados por GPS al Viaje', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                                    ),
                                  ),
                                  const SizedBox(height: 16),
                                ],

                                // ── JORNADA INTELIGENTE DETECTADA POR MODOGPS ──
                                if (hTrip != null && (hTrip.journeyStart != null || hTrip.journeyEnd != null)) ...[
                                  Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      if (hTrip.journeyStart != null)
                                        Expanded(
                                          child: _buildDashboardJourneyStartCard(hTrip.journeyStart!, timeFmt),
                                        ),
                                      if (hTrip.journeyStart != null && hTrip.journeyEnd != null)
                                        SizedBox(width: 8),
                                      if (hTrip.journeyEnd != null)
                                        Expanded(
                                          child: _buildDashboardJourneyEndCard(hTrip.journeyEnd!, timeFmt),
                                        ),
                                    ],
                                  ),
                                  SizedBox(height: 16),
                                ],

                                // Lista de Hitos Operativos Registrados
                                Text('Hitos Registrados por Conductor:', style: TextStyle(color: context.palette.textSecondary, fontSize: 11, fontWeight: FontWeight.bold)),
                                const SizedBox(height: 8),
                                if (t.hitos == null || t.hitos!.isEmpty)
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(color: context.palette.bgSurfaceElevated, borderRadius: BorderRadius.circular(8), border: Border.all(color: context.palette.borderSubtle)),
                                    child: Text(
                                      t.hitoActual != null ? 'Hito actual: ${t.hitoActual}' : 'Sin hitos registrados manualmente aún.',
                                      style: TextStyle(color: context.palette.textMuted, fontSize: 11),
                                    ),
                                  )
                                else
                                  ...t.hitos!.map((h) => Container(
                                    margin: const EdgeInsets.only(bottom: 6),
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                    decoration: BoxDecoration(
                                      color: context.palette.bgSurfaceElevated,
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(color: context.palette.borderSubtle),
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(Icons.flag, size: 14, color: Colors.amber),
                                        SizedBox(width: 8),
                                        Expanded(child: Text(h['nombre']?.toString() ?? '', style: TextStyle(color: context.palette.textPrimary, fontSize: 12, fontWeight: FontWeight.bold))),
                                        Text(
                                          h['timestamp'] != null ? DateFormat('HH:mm').format(DateTime.parse(h['timestamp'])) : '',
                                          style: TextStyle(color: context.palette.textMuted, fontSize: 11),
                                        ),
                                      ],
                                    ),
                                  )),
                                SizedBox(height: 16),

                                // Detenciones en Geocercas de ModoGPS
                                Text('Permanencia en Geocercas GPS (Espera / Faena):', style: TextStyle(color: context.palette.textSecondary, fontSize: 11, fontWeight: FontWeight.bold)),
                                SizedBox(height: 8),
                                if (hTrip == null || hTrip.stays.isEmpty)
                                  Container(
                                    width: double.infinity,
                                    padding: EdgeInsets.all(10),
                                    decoration: BoxDecoration(color: Colors.black12, borderRadius: BorderRadius.circular(8)),
                                    child: Text('No se detectaron detenciones en geocercas registradas para este tramo.', style: TextStyle(color: context.palette.textMuted, fontSize: 11)),
                                  )
                                else
                                  ...hTrip.stays.map((stay) => Container(
                                    margin: EdgeInsets.only(bottom: 6),
                                    padding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                    decoration: BoxDecoration(
                                      color: Colors.blue.withValues(alpha: 0.08),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(color: Colors.blueAccent.withValues(alpha: 0.2)),
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(Icons.location_on, size: 14, color: Colors.blueAccent),
                                        SizedBox(width: 8),
                                        Expanded(child: Text(stay.geofenceName, style: TextStyle(color: context.palette.textPrimary, fontSize: 12, fontWeight: FontWeight.bold))),
                                        Text(
                                          '${timeFmt.format(stay.entryTime)} - ${timeFmt.format(stay.exitTime)} (${stay.durationMinutes} min)',
                                          style: const TextStyle(color: Colors.blueAccent, fontSize: 11, fontWeight: FontWeight.bold),
                                        ),
                                      ],
                                    ),
                                  )),
                                const SizedBox(height: 16),
                                // Bloque 4C: Desglose auditable de plazas de peaje (registradas + detectadas GPS)
                                EditTripTollsBreakdownSection(
                                  key: const Key('edit_trip_tolls_breakdown'),
                                  summary: tollSummary,
                                  isLocked: isTripLocked,
                                  hasQueuedGpsApply: queuedGpsPasses.isNotEmpty,
                                  canLoadGpsCatalogOnDemand:
                                      hTrip != null && hTrip.points.length >= 2 && loadedTollPlazas.isEmpty,
                                  isLoadingCatalog: isLoadingTollCatalog,
                                  onApplyGpsTolls: () {
                                    setDialogState(() {
                                      queuedGpsPasses = List<GpsDetectedTollPass>.from(
                                        tollSummary.gpsUnregisteredPasses,
                                      );
                                      peajesCtrl.text =
                                          tollSummary.combinedWithGpsTotal.toStringAsFixed(0);
                                    });
                                  },
                                  onLoadGpsCatalog: () async {
                                    setDialogState(() => isLoadingTollCatalog = true);
                                    try {
                                      final puntos =
                                          await ref.read(puntosInfraestructuraProvider.future);
                                      final peajes = puntos
                                          .where((p) =>
                                              p.activo && p.tipo == TipoPuntoInfraestructura.peaje)
                                          .toList();
                                      TripTollAuditService.seedSessionTollPlazas(peajes);
                                      if (ctx.mounted) {
                                        setDialogState(() {
                                          loadedTollPlazas = peajes;
                                          isLoadingTollCatalog = false;
                                        });
                                      }
                                    } catch (_) {
                                      if (ctx.mounted) {
                                        setDialogState(() => isLoadingTollCatalog = false);
                                      }
                                    }
                                  },
                                ),
                                if (t is TripModel && t.tramosRelevo != null && t.tramosRelevo!.isNotEmpty) ...[
                                  const SizedBox(height: 16),
                                  Text(
                                    'Historial de Relevos (${t.tramosRelevo!.length}):',
                                    style: TextStyle(
                                      color: context.palette.textSecondary,
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  ...(() {
                                    final sortedRelays = List<Map<String, dynamic>>.from(t.tramosRelevo!)
                                      ..sort((a, b) {
                                        final fa = (a['fechaRelevo'] ?? a['fechaCierre'] ?? '').toString();
                                        final fb = (b['fechaRelevo'] ?? b['fechaCierre'] ?? '').toString();
                                        return fa.compareTo(fb);
                                      });
                                    return sortedRelays.map((leg) {
                                      final driverName = (leg['conductorNombre'] ?? leg['conductorId'] ?? 'Conductor').toString();
                                      final plate = (leg['patenteTracto'] ?? 'S/P').toString();
                                      final km = (leg['kmRecorridos'] as num?)?.toDouble() ?? 0.0;
                                      final dt = TmsBackbone.parseNullableDate(leg['fechaRelevo'] ?? leg['fechaCierre']);
                                      final dateStr = dt != null ? timeFmt.format(dt) : '—';
                                      return Container(
                                        margin: const EdgeInsets.only(bottom: 6),
                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                        decoration: BoxDecoration(
                                          color: Colors.amber.withValues(alpha: 0.08),
                                          borderRadius: BorderRadius.circular(8),
                                          border: Border.all(color: Colors.amber.withValues(alpha: 0.25)),
                                        ),
                                        child: Row(
                                          children: [
                                            const Icon(Icons.swap_horiz_rounded, size: 14, color: Colors.amber),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                '$driverName · $plate',
                                                style: TextStyle(
                                                  color: context.palette.textPrimary,
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            Text(
                                              '${km.toStringAsFixed(1)} km · $dateStr',
                                              style: const TextStyle(color: Colors.amber, fontSize: 11, fontWeight: FontWeight.bold),
                                            ),
                                          ],
                                        ),
                                      );
                                    });
                                  })(),
                                ],
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar', style: TextStyle(color: Colors.grey))),
              const SizedBox(width: 12),
              Tooltip(
                message: (t is TripModel && t.isBloqueadoPorLiquidacion)
                    ? 'Viaje bloqueado por liquidación/facturación'
                    : '',
                child: ElevatedButton(
                  onPressed: (t is TripModel && t.isBloqueadoPorLiquidacion)
                      ? null
                      : () async {
                          try {
                            final parsedVal = NumberUtils.parseClpInt(valueCtrl.text)?.toDouble() ?? 0.0;
                            final cleanOs = osCtrl.text.trim();
                            final cleanCont = containerCtrl.text.trim();
                            if (cleanCont.isNotEmpty) {
                              ContainerValidator.assertValidIfPresent(cleanCont);
                            }
                            final map = (t as dynamic).toMap();
                            map['startDate'] = TripModel.serializeStartDate(t.startDate);
                            if (selectedEndDate != null) {
                              if (selectedEndDate!.isBefore(startTime)) {
                                throw ArgumentError('La fecha de término no puede ser anterior al inicio.');
                              }
                              map['endDate'] = TripModel.serializeStartDate(selectedEndDate!);
                            }
                            map['origin'] = originCtrl.text;
                            map['destination'] = destCtrl.text;
                            map['client'] = clientCtrl.text;
                            map['value'] = parsedVal;
                            map['tarifaFlete'] = parsedVal;
                            map['billingType'] = selectedBillingType;
                            map['osNumber'] = cleanOs.isEmpty ? null : cleanOs;
                            map['extraCostos'] = NumberUtils.parseClpInt(extraCtrl.text)?.toDouble() ?? 0.0;
                            map['sobreEstadia'] = NumberUtils.parseClpInt(sobreEstadiaCtrl.text)?.toDouble() ?? 0.0;
                            map['containerNumber'] = cleanCont.isEmpty ? null : ContainerValidator.clean(cleanCont);
                            map['guideNumber'] = guideCtrl.text.trim().isEmpty ? null : guideCtrl.text.trim();
                            final chosenVeh = selectedVehicle != null
                                ? TmsBackbone.findVehicle(selectedVehicle, vehicles)
                                : matchedVehicle;
                            map['vehicleId'] = chosenVeh?.patente ??
                                (t is TripModel ? t.vehicleId : selectedVehicle);
                            if (chosenVeh != null) {
                              map['vehicleDocId'] = chosenVeh.id;
                            } else if (t is TripModel &&
                                t.vehicleDocId != null &&
                                t.vehicleDocId!.isNotEmpty) {
                              map['vehicleDocId'] = t.vehicleDocId;
                            }
                            map['totalKm'] = NumberUtils.parseClDecimal(kmCtrl.text) ?? 0.0;
                            final adminRepo = ref.read(adminRepositoryProvider);
                            await adminRepo.updateTripMap(t.id, map);

                            // Bloque 4C: sincronizar peajes en `gastos` solo si hubo cambio manual o aplicación GPS
                            if (t is TripModel) {
                              final parsedPeajes =
                                  NumberUtils.parseClpInt(peajesCtrl.text)?.toDouble() ?? 0.0;
                              final bool needsTollSync =
                                  (parsedPeajes - initialRegisteredTolls).abs() >= 1.0 ||
                                      queuedGpsPasses.isNotEmpty;
                              if (needsTollSync) {
                                final curUser = ref.read(currentUserProfileProvider).value;
                                final syncedTrip = t.copyWith(
                                  endDate: selectedEndDate ?? t.endDate,
                                  vehicleId: chosenVeh?.patente ?? t.vehicleId,
                                  vehicleDocId: chosenVeh?.id ?? t.vehicleDocId,
                                );
                                await adminRepo.syncTripTolls(
                                  trip: syncedTrip,
                                  existingTripTolls: initialTripTolls,
                                  targetTotalClp: parsedPeajes,
                                  adminUid: curUser?.uid ?? '',
                                  adminNombre: curUser?.nombre,
                                  vehicle: chosenVeh,
                                  appliedGpsPasses: queuedGpsPasses,
                                );
                              }
                            }
                            if (ctx.mounted) Navigator.pop(ctx);
                          } catch (e) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Error al actualizar viaje: $e'), backgroundColor: Colors.redAccent),
                              );
                            }
                          }
                        },
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.white, foregroundColor: Colors.black, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)), padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16)),
                  child: const Text('Guardar', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ),
            ]),
          ],
        )),
      ),
    );
    }).whenComplete(() {
      void disposeControllers() {
        originCtrl.dispose();
        destCtrl.dispose();
        clientCtrl.dispose();
        valueCtrl.dispose();
        extraCtrl.dispose();
        sobreEstadiaCtrl.dispose();
        osCtrl.dispose();
        containerCtrl.dispose();
        guideCtrl.dispose();
        kmCtrl.dispose();
        peajesCtrl.dispose();
      }
      final done = routeCompleted;
      if (done != null) {
        done.whenComplete(disposeControllers);
      } else {
        disposeControllers();
      }
    });
  }

  void _showApplyRecurringExpensesDialog(BuildContext context, WidgetRef ref, List<RecurringExpenseModel> gastosFijos, List<VehicleModel> vehicles) {
    final months = ['', 'Enero', 'Febrero', 'Marzo', 'Abril', 'Mayo', 'Junio',
                    'Julio', 'Agosto', 'Septiembre', 'Octubre', 'Noviembre', 'Diciembre'];
    final selectedMonth = ref.read(selectedMonthProvider);
    final monthName = '${months[selectedMonth.month]} ${selectedMonth.year}';
    final total = gastosFijos.fold<double>(0, (sum, g) => sum + g.monto);
    bool isApplying = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => Dialog(
          backgroundColor: context.palette.bgSurface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          child: Container(
            width: adminResponsiveDialogWidth(ctx, 500),
            constraints: const BoxConstraints(maxHeight: 600),
            padding: EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.deepPurple.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(Icons.repeat, color: Colors.deepPurple, size: 24),
                    ),
                    SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Aplicar Gastos Fijos', style: TextStyle(color: context.palette.textPrimary, fontSize: 22, fontWeight: FontWeight.bold)),
                          Text(monthName, style: TextStyle(color: Colors.deepPurple, fontSize: 13, fontWeight: FontWeight.w500)),
                        ],
                      ),
                    ),
                  ],
                ),
                SizedBox(height: 8),
                Text(
                  'Los siguientes gastos se crearán como registros del mes seleccionado:',
                  style: TextStyle(color: context.palette.textMuted, fontSize: 12),
                ),
                const SizedBox(height: 20),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      children: gastosFijos.map((g) {
                        final vehicleName = g.vehicleId != null
                            ? vehicles.where((v) => v.id == g.vehicleId).firstOrNull?.patente ?? 'Vehículo'
                            : 'General';
                        return Container(
                          margin: EdgeInsets.only(bottom: 8),
                          padding: EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: context.palette.borderSubtle.withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: context.palette.borderSubtle.withValues(alpha: 0.45)),
                          ),
                          child: Row(
                            children: [
                              Container(
                                padding: EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: Colors.orange.withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Icon(Icons.receipt_long, color: Colors.orange, size: 18),
                              ),
                              SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(g.nombre, style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.w600, fontSize: 13)),
                                    SizedBox(height: 2),
                                    Row(
                                      children: [
                                        Container(
                                          padding: EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                          decoration: BoxDecoration(color: Colors.orange.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(3)),
                                          child: Text(g.tipo, style: TextStyle(color: Colors.orange, fontSize: 9, fontWeight: FontWeight.bold)),
                                        ),
                                        SizedBox(width: 8),
                                        Icon(g.vehicleId != null ? Icons.local_shipping : Icons.business, size: 11, color: context.palette.textMuted),
                                        SizedBox(width: 4),
                                        Text(vehicleName, style: TextStyle(color: context.palette.textMuted, fontSize: 11)),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              Text(_fmt(g.monto), style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 14)),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.deepPurple.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.deepPurple.withValues(alpha: 0.3)),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('${gastosFijos.length} gastos fijos', style: const TextStyle(color: Colors.deepPurple, fontWeight: FontWeight.w500, fontSize: 13)),
                      Text('Total: ${_fmt(total)}', style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 16)),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Cancelar', style: TextStyle(color: Colors.grey)),
                    ),
                    const SizedBox(width: 12),
                    ElevatedButton.icon(
                      onPressed: isApplying ? null : () async {
                        setDialogState(() => isApplying = true);
                        try {
                          final profile = ref.read(currentUserProfileProvider).value;
                          if (profile == null) {
                            setDialogState(() => isApplying = false);
                            return;
                          }
                          
                          final count = await ref.read(adminRepositoryProvider).applyRecurringExpenses(
                            idEmpresa: profile.idEmpresa,
                            adminUid: profile.uid,
                            month: selectedMonth,
                            gastosRecurrentes: gastosFijos,
                          );
                          
                          if (ctx.mounted) Navigator.pop(ctx);
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('✓ Se aplicaron $count gastos fijos para $monthName'),
                                backgroundColor: Colors.green,
                              ),
                            );
                          }
                        } catch (e) {
                          setDialogState(() => isApplying = false);
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red),
                            );
                          }
                        }
                      },
                      icon: isApplying
                          ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: context.palette.textPrimary))
                          : const Icon(Icons.check, size: 18),
                      label: Text(isApplying ? 'Aplicando...' : 'Confirmar y Aplicar'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.deepPurple,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildField(TextEditingController ctrl, String label) {
    return Builder(builder: (context) {

    return TextField(
      controller: ctrl,
      style: TextStyle(color: context.palette.textPrimary, fontSize: 14),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: TextStyle(color: Colors.grey, fontSize: 13),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: context.palette.textMuted)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: context.palette.textPrimary, width: 2)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      ),
    );
  
    });
  }

  Widget _buildNumericField(TextEditingController ctrl, String label) {
    return Builder(builder: (context) {

    return TextField(
      controller: ctrl,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [DecimalTextInputFormatter()],
      style: TextStyle(color: context.palette.textPrimary, fontSize: 14),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: TextStyle(color: Colors.grey, fontSize: 13),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: context.palette.textMuted)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: context.palette.textPrimary, width: 2)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      ),
    );
  
    });
  }

  Future<bool> _showDeleteConfirm(BuildContext context, String tipo) async {
    return await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(backgroundColor: context.palette.bgSurfaceElevated, title: Text('Eliminar $tipo', style: const TextStyle(color: Colors.redAccent)), content: Text('¿Estás seguro de eliminar este $tipo?'), actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')), ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent), onPressed: () => Navigator.pop(ctx, true), child: const Text('Eliminar'))])) ?? false;
  }

  String _fmt(double amount) { final isNeg = amount < 0; final abs = amount.abs(); final parts = abs.toStringAsFixed(0).split(''); final buf = StringBuffer(isNeg ? '-\$' : '\$'); for (int i = 0; i < parts.length; i++) { if (i > 0 && (parts.length - i) % 3 == 0) buf.write('.'); buf.write(parts[i]); } return buf.toString(); }

  Widget _buildOperationalAuditAlerts(List<TripModel> trips, List<VehicleModel> vehicles) {
    return Builder(builder: (context) {

    final zeroKmTrips = trips.where((t) => t.isRealizadoOperativo && (t.totalKm ?? 0) <= 0).toList();
    final lowEffVehicles = vehicles.where((v) {
      if (v.ultimoRendimientoReal == null || v.rendimientoKmPorLitro <= 0) return false;
      return (v.ultimoRendimientoReal! / v.rendimientoKmPorLitro) < 0.85;
    }).toList();

    if (zeroKmTrips.isEmpty && lowEffVehicles.isEmpty) {
      return const SizedBox.shrink();
    }

    return Container(
      margin: EdgeInsets.only(bottom: 20),
      padding: EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.palette.accentText.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: context.palette.accentText.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: context.palette.accentText, size: 18),
              SizedBox(width: 8),
              Text('AUDITORÍA OPERATIVA: DISCREPANCIAS DETECTADAS', style: TextStyle(color: context.palette.accentText, fontSize: 12, fontWeight: FontWeight.bold)),
            ],
          ),
          if (zeroKmTrips.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              '• ${zeroKmTrips.length} viaje(s) finalizado(s) con 0 KM registrados (afecta prorrateo de combustible y CPK).',
              style: TextStyle(color: context.palette.textSecondary, fontSize: 12),
            ),
          ],
          for (final v in lowEffVehicles) ...[
            const SizedBox(height: 4),
            Text(
              '• ${v.patente}: rendimiento real (${v.ultimoRendimientoReal!.toStringAsFixed(2)} km/L) cayó >15% bajo el esperado (${v.rendimientoKmPorLitro.toStringAsFixed(2)} km/L) — revisar posible fuga o exceso de ralentí.',
              style: const TextStyle(color: Colors.orangeAccent, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  
    });
  }

  Widget _emptyState(String message) => Builder(builder: (context) => Center(child: Column(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.inbox_outlined, size: 40, color: context.palette.borderSubtle), SizedBox(height: 12), Text(message, style: TextStyle(color: context.palette.textSecondary, fontSize: 12))])));

  Widget _buildDashboardJourneyStartCard(GpsJourneyStart start, DateFormat timeFmt) {
    return Builder(builder: (context) {

    final determinedTime = start.determinedStartTime;
    final timeStr = timeFmt.format(determinedTime);

    final String confidence;
    final Color confidenceColor;
    if (start.firstMotionTime != null && start.engineOnAtStart) {
      confidence = 'ALTA';
      confidenceColor = context.palette.successText;
    } else if (start.firstMotionTime != null) {
      confidence = 'MEDIA';
      confidenceColor = context.palette.accentText;
    } else {
      confidence = 'BAJA';
      confidenceColor = Colors.redAccent;
    }

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.palette.bgSurfaceElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: context.palette.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: Colors.blueAccent.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Icon(Icons.play_circle_fill, color: Colors.blueAccent, size: 13),
              ),
              SizedBox(width: 6),
              Expanded(
                child: Text(
                  'INICIO JORNADA',
                  style: TextStyle(color: context.palette.textPrimary, fontSize: 10, fontWeight: FontWeight.bold, letterSpacing: 0.6),
                ),
              ),
              Container(
                padding: EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: confidenceColor.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: confidenceColor.withValues(alpha: 0.4)),
                ),
                child: Text(
                  'CONF. $confidence',
                  style: TextStyle(color: confidenceColor, fontSize: 8, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                timeStr,
                style: TextStyle(
                  color: context.palette.textPrimary,
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  fontFamily: 'monospace',
                ),
              ),
              SizedBox(width: 6),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      start.firstMotionTime != null ? 'Primer movimiento' : 'Primer GPS',
                      style: TextStyle(color: context.palette.textMuted, fontSize: 9),
                    ),
                    if (start.startGeofenceName != null)
                      Text(
                        start.startGeofenceName!,
                        style: TextStyle(color: context.palette.infoText, fontSize: 9, fontWeight: FontWeight.bold),
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
            ],
          ),
          SizedBox(height: 6),
          Divider(color: context.palette.borderSubtle, height: 1),
          SizedBox(height: 6),
          _buildJourneyMiniRow(Icons.gps_fixed, '1er GPS:', timeFmt.format(start.firstGpsTime), context.palette.infoText),
          SizedBox(height: 3),
          _buildJourneyMiniRow(
            Icons.directions_car,
            'Movimiento:',
            start.firstMotionTime != null ? timeFmt.format(start.firstMotionTime!) : 'S/D',
            context.palette.successText,
          ),
          SizedBox(height: 3),
          _buildJourneyMiniRow(
            Icons.power,
            'Motor:',
            start.engineOnAtStart ? 'Encendido ✓' : 'Sin datos',
            start.engineOnAtStart ? context.palette.successText : context.palette.textMuted,
          ),
        ],
      ),
    );
  
    });
  }

  Widget _buildDashboardJourneyEndCard(GpsJourneyEnd end, DateFormat timeFmt) {
    return Builder(builder: (context) {

    final determinedTime = end.determinedEndTime;
    final timeStr = timeFmt.format(determinedTime);
    final dur = end.totalDuration;
    final durStr = dur.inHours > 0 ? '${dur.inHours}h ${dur.inMinutes % 60}m' : '${dur.inMinutes}m';

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.palette.bgSurfaceElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: context.palette.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: Colors.purpleAccent.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Icon(Icons.stop_circle, color: Colors.purpleAccent, size: 13),
              ),
              SizedBox(width: 6),
              Expanded(
                child: Text(
                  'TÉRMINO JORNADA',
                  style: TextStyle(color: context.palette.textPrimary, fontSize: 10, fontWeight: FontWeight.bold, letterSpacing: 0.6),
                ),
              ),
              Container(
                padding: EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.purpleAccent.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: Colors.purpleAccent.withValues(alpha: 0.4)),
                ),
                child: Text(
                  durStr,
                  style: TextStyle(color: Colors.purpleAccent, fontSize: 8, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                timeStr,
                style: TextStyle(
                  color: context.palette.textPrimary,
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  fontFamily: 'monospace',
                ),
              ),
              SizedBox(width: 6),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      end.isStopped ? 'Vehículo detenido' : 'En movimiento',
                      style: TextStyle(color: context.palette.textMuted, fontSize: 9),
                    ),
                    if (end.endGeofenceName != null)
                      Text(
                        end.endGeofenceName!,
                        style: TextStyle(color: Colors.purpleAccent, fontSize: 9, fontWeight: FontWeight.bold),
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
            ],
          ),
          SizedBox(height: 6),
          Divider(color: context.palette.borderSubtle, height: 1),
          const SizedBox(height: 6),
          _buildJourneyMiniRow(Icons.flag, 'Último GPS:', timeStr, Colors.purpleAccent),
          const SizedBox(height: 3),
          _buildJourneyMiniRow(
            Icons.pause_circle_outline,
            'Estado:',
            end.isStopped ? 'Detenido (0 km/h)' : '${end.lastSpeed.toStringAsFixed(0)} km/h',
            end.isStopped ? context.palette.successText : context.palette.accentText,
          ),
          SizedBox(height: 3),
          _buildJourneyMiniRow(Icons.timelapse, 'Duración:', durStr, context.palette.accentText),
        ],
      ),
    );
  
    });
  }

  Widget _buildJourneyMiniRow(IconData icon, String label, String value, Color valColor) {
    return Builder(builder: (context) {

    return Row(
      children: [
        Icon(icon, size: 10, color: context.palette.textMuted),
        SizedBox(width: 4),
        Text(label, style: TextStyle(color: context.palette.textMuted, fontSize: 9)),
        const SizedBox(width: 4),
        Expanded(
          child: Text(
            value,
            style: TextStyle(color: valColor, fontSize: 9, fontWeight: FontWeight.bold, fontFamily: 'monospace'),
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.right,
          ),
        ),
      ],
    );
  
    });
  }
}

class _DashboardShimmerBox extends StatefulWidget {
  final double height;
  final double radius;

  const _DashboardShimmerBox({required this.height, required this.radius});

  @override
  State<_DashboardShimmerBox> createState() => _DashboardShimmerBoxState();
}

class _DashboardShimmerBoxState extends State<_DashboardShimmerBox> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = AppTheme.isDark(context);
    final baseColor = dark ? context.palette.bgSurface : AppLightColors.surface;
    final highlightColor = dark ? AppColors.surfaceElevated : AppLightColors.surfaceElevated;

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        return Container(
          height: widget.height,
          decoration: BoxDecoration(
            color: Color.lerp(baseColor, highlightColor, _controller.value),
            borderRadius: BorderRadius.circular(widget.radius),
            border: Border.all(color: AppTheme.panelBorder(context)),
          ),
        );
      },
    );
  }
}

/// Bandeja uniforme de Gastos del Mes (Bloque 2A): filtros locales en memoria (0 lecturas extra)
/// y pago trazable vía [RegistrarPagoModal] preservando `vehicleId` + `vehicleDocId`.
class _ExpensesPaymentTray extends ConsumerStatefulWidget {
  final List<ExpenseModel> expenses;
  final List<TripModel> trips;
  final List<VehicleModel> vehicles;
  final String Function(double) formatAmount;

  const _ExpensesPaymentTray({
    required this.expenses,
    required this.trips,
    required this.vehicles,
    required this.formatAmount,
  });

  @override
  ConsumerState<_ExpensesPaymentTray> createState() => _ExpensesPaymentTrayState();
}

class _ExpensesPaymentTrayState extends ConsumerState<_ExpensesPaymentTray> {
  PaymentTrayStatusFilter _statusFilter = PaymentTrayStatusFilter.todos;
  String _searchQuery = '';
  bool _isSubmitting = false;

  Future<void> _registrarPagoGasto(ExpenseModel expense) async {
    if (_isSubmitting) return;
    final actor = ref.read(currentUserProfileProvider).value;
    final store = ref.read(adminSessionStoreProvider);

    final result = await RegistrarPagoModal.show(
      context: context,
      title: 'Registrar Pago de Gasto',
      subtitle:
          '${expense.type}${expense.vehicleId != null && expense.vehicleId!.isNotEmpty ? ' · ${expense.vehicleId}' : ''}',
      beneficiaryLabel:
          expense.description.trim().isNotEmpty ? expense.description.trim() : expense.type,
      amount: expense.amount,
      initialDate: expense.date,
      initialPayment: expense.payment,
      actorUid: actor?.uid ?? 'admin',
      onCheckDuplicate: (banco, numeroOp) async => PaymentDuplicateChecker.findDuplicates(
        idEmpresa: expense.idEmpresa,
        bancoOrigen: banco,
        numeroOperacion: numeroOp,
        viaticos: store.cachedSessionViaticos,
        expenses: store.cachedSessionExpenses,
        liquidaciones: store.cachedSessionLiquidaciones,
        cuentasPorPagar: store.cachedSessionCuentasPorPagar,
        excludeDocId: expense.id,
      ),
    );
    if (result == null || !mounted) return;

    setState(() => _isSubmitting = true);
    try {
      await ref.read(adminRepositoryProvider).markExpensePaid(
            expense,
            payment: result.payment,
            adminUid: actor?.uid,
            adminNombre: actor?.nombre,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('✓ Gasto pagado (${result.payment.compactSummaryLine()}).'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error al registrar pago de gasto: $e'), backgroundColor: Colors.redAccent),
      );
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = _searchQuery.trim().toLowerCase();
    final searched = widget.expenses.where((e) {
      if (q.isEmpty) return true;
      final haystack = [
        e.description,
        e.type,
        e.vehicleId ?? '',
        e.payment?.numeroOperacion ?? '',
        e.payment?.bancoOrigen ?? '',
        e.payment?.observacionPago ?? '',
      ].join(' ').toLowerCase();
      return haystack.contains(q);
    }).toList();

    final pendingList = searched.where((e) => !e.isPaidExpense).toList();
    final paidList = searched.where((e) => e.isPaidExpense).toList();
    final visible = switch (_statusFilter) {
      PaymentTrayStatusFilter.pendientes => pendingList,
      PaymentTrayStatusFilter.pagados => paidList,
      PaymentTrayStatusFilter.todos => searched,
    };

    final totalPorPagar = pendingList.fold<double>(0.0, (sum, e) => sum + e.amount);
    final totalPagado = paidList.fold<double>(0.0, (sum, e) => sum + e.amount);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PaymentTrayFilterBar(
          compact: true,
          showDateFilter: false,
          selectedStatus: _statusFilter,
          onStatusChanged: (s) => setState(() => _statusFilter = s),
          pendingCount: pendingList.length,
          paidCount: paidList.length,
          totalCount: searched.length,
          totalPorPagar: totalPorPagar,
          totalPagadoEnFiltro: totalPagado,
          searchQuery: _searchQuery,
          onSearchChanged: (v) => setState(() => _searchQuery = v),
          searchHint: 'Buscar gasto, patente o N° de operación...',
        ),
        const SizedBox(height: 10),
        if (visible.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 18),
            child: Center(
              child: Text(
                'Sin gastos para el filtro actual.',
                style: TextStyle(color: Colors.grey, fontSize: 12),
              ),
            ),
          )
        else
          ...visible.map((e) {
            String? linkedRoute;
            if (e.tripId != null && e.tripId!.isNotEmpty) {
              try {
                final trip = widget.trips.firstWhere((t) => t.id == e.tripId);
                linkedRoute = trip.displayRoute3Steps;
              } catch (_) {
                linkedRoute = 'Viaje no encontrado';
              }
            }

            return InkWell(
              onTap: () => WebExpenseFormDialog.show(
                context: context,
                vehicles: widget.vehicles,
                drivers: ref.read(choferesProvider).value ?? const [],
                trips: widget.trips,
                existingExpense: e,
              ),
              child: Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                decoration: AppTheme.panelDecoration(context, radius: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          e.type.toLowerCase() == 'combustible'
                              ? Icons.local_gas_station
                              : Icons.receipt_long,
                          color: Colors.orange,
                          size: 16,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                e.description.isEmpty ? 'Gasto sin descripción' : e.description,
                                style: const TextStyle(fontSize: 13),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              Wrap(
                                spacing: 6,
                                runSpacing: 2,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(e.type, style: const TextStyle(color: Colors.grey, fontSize: 11)),
                                  if (e.creadoDesdeWeb)
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                      decoration: BoxDecoration(
                                        color: Colors.deepPurpleAccent.withValues(alpha: 0.16),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: const Text(
                                        'WEB',
                                        style: TextStyle(
                                          color: Colors.deepPurpleAccent,
                                          fontSize: 9,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  if (linkedRoute != null)
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(Icons.link, size: 10, color: Colors.orange),
                                        const SizedBox(width: 3),
                                        Text(
                                          linkedRoute,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: Colors.orange,
                                            fontSize: 10,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ],
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          widget.formatAmount(e.amount),
                          style: const TextStyle(color: Colors.orange, fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Align(
                      alignment: Alignment.centerRight,
                      child: e.isPaidExpense
                          ? PaymentRowSummaryBadge(
                              payment: e.payment,
                              fallbackPaidDate: e.payment?.fechaPago ?? e.date,
                            )
                          : OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                foregroundColor: context.palette.successText,
                                side: BorderSide(
                                  color: context.palette.successText.withValues(alpha: 0.45),
                                ),
                              ),
                              onPressed: _isSubmitting ? null : () => _registrarPagoGasto(e),
                              icon: const Icon(Icons.payments_outlined, size: 13),
                              label: const Text('Registrar Pago', style: TextStyle(fontSize: 11)),
                            ),
                    ),
                  ],
                ),
              ),
            );
          }),
      ],
    );
  }
}
