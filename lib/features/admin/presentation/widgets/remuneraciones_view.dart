import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';
import '../providers/admin_provider.dart';
import '../../domain/models/company_config_model.dart';
import '../../../auth/domain/models/company_model.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/viatico_model.dart';
import '../../../../core/utils/chilean_financial_calculator.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/pdf_generator.dart';
import '../../../../core/utils/tms_backbone.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'admin_responsive_header.dart';

class RemuneracionesView extends ConsumerStatefulWidget {
  const RemuneracionesView({super.key});

  /// Calcula para Pre-Liquidación (`CNT-015` / `B07B`) los viáticos efectivamente pagados en [currentMonth]
  /// (incluyendo comprobantes creados y pagados 100% Web) y el saldo informativo pendiente por cobrar,
  /// descontando todos los viajes/días ya cubiertos por comprobantes `'pagado'`.
  static ({
    double totalViaticosPagados,
    double saldoViaticosPendiente,
    List<TripModel> uncoveredTrips,
  }) computeDriverViaticosForMonth({
    required UserModel driver,
    required DateTime currentMonth,
    required List<TripModel> monthlyTrips,
    required List<ViaticoModel> allViaticos,
    required CompanyConfigModel config,
  }) {
    final allPaidViaticosDriver = allViaticos
        .where((v) => v.idChofer == driver.uid && v.isPagado)
        .toList();
    final paidInMonth = allPaidViaticosDriver.where((v) {
      final dateToCompare = v.fechaPago ?? v.creadoEn;
      return dateToCompare.month == currentMonth.month &&
          dateToCompare.year == currentMonth.year;
    }).toList();
    final totalViaticosPagados =
        paidInMonth.fold<double>(0.0, (sum, v) => sum + (v.montoTotal ?? 0.0));

    final uncoveredTrips = monthlyTrips.where((t) {
      if (!t.isRealizadoOperativo) return false;
      if (t.idChofer != driver.uid) return false;
      return !allPaidViaticosDriver.any((v) => v.coversTrip(t.id, t.startDate));
    }).toList();

    final saldoViaticosPendiente = TmsBackbone.calculateTripsViaticos(
      trips: uncoveredTrips,
      driver: driver,
      config: config,
    ).total;

    return (
      totalViaticosPagados: totalViaticosPagados,
      saldoViaticosPendiente: saldoViaticosPendiente,
      uncoveredTrips: uncoveredTrips,
    );
  }

  @override
  ConsumerState<RemuneracionesView> createState() => _RemuneracionesViewState();
}

class _RemuneracionesViewState extends ConsumerState<RemuneracionesView> {
  @override
  Widget build(BuildContext context) {
    final currentMonth = ref.watch(selectedMonthProvider);
    final driversAsync = ref.watch(choferesProvider);
    final configAsync = ref.watch(companyConfigProvider);
    final companyAsync = ref.watch(currentCompanyProvider);
    final tripsAsync = ref.watch(monthlyTripsProvider);
    final viaticosAsync = ref.watch(adminViaticosProvider);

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
                  'Pre-Liquidación / Estimador Laboral',
                  style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: context.palette.textPrimary),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Estimador interno de remuneraciones y costos de nómina mensual (v1).',
                  style: TextStyle(color: Colors.grey, fontSize: 13),
                ),
              ],
            ),
            actions: [
              _buildMonthSelector(ref),
            ],
          ),
          const SizedBox(height: 14),
          // Banner obligatorio Decisión #1 (`CNT-019`)
          Container(
            width: double.infinity,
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
                    ChileanFinancialCalculator.preLiquidacionBanner,
                    style: TextStyle(
                      color: Colors.amber,
                      fontSize: 11.5,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          Expanded(
            child: driversAsync.when(
              loading: () => Center(child: CircularProgressIndicator(color: context.palette.textPrimary)),
              error: (e, s) => Center(child: Text('Error: $e')),
              data: (drivers) {
                final config = configAsync.value;
                final company = companyAsync.value;
                final trips = tripsAsync.value ?? [];
                final viaticos = viaticosAsync.value ?? [];

                if (config == null) return const Center(child: Text('Cargando configuración...'));

                if (drivers.isEmpty) {
                  return const Center(child: Text('No hay conductores registrados.', style: TextStyle(color: Colors.grey)));
                }

                return ListView.builder(
                  itemCount: drivers.length,
                  itemBuilder: (ctx, i) {
                    final driver = drivers[i];

                    // CNT-015 / B07B: viáticos pagados (APK o 100% Web) y saldo pendiente descontando cubiertos
                    final viaticoSummary = RemuneracionesView.computeDriverViaticosForMonth(
                      driver: driver,
                      currentMonth: currentMonth,
                      monthlyTrips: trips,
                      allViaticos: viaticos,
                      config: config,
                    );

                    final payslip = ChileanFinancialCalculator.calculateDriverPayslip(
                      driver: driver,
                      config: config,
                      monthlyTrips: trips,
                      viaticosYaPagados: viaticoSummary.totalViaticosPagados,
                      viaticosPendientes: viaticoSummary.saldoViaticosPendiente,
                      periodDate: currentMonth,
                    );

                    return _buildDriverPayrollCard(
                      driver,
                      payslip,
                      currentMonth,
                      config: config,
                      company: company,
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMonthSelector(WidgetRef ref) {
    final currentMonth = ref.watch(selectedMonthProvider);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: context.palette.bgSurface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: context.palette.borderSubtle),
      ),
      child: DropdownButtonHideUnderline(
        child: Builder(
          builder: (context) {
            final selectedVal = DateTime(currentMonth.year, currentMonth.month);
            final monthsList = List.generate(
              6,
              (i) => DateTime(DateTime.now().year, DateTime.now().month - i, 1),
            );
            if (!monthsList.any((d) => d.year == selectedVal.year && d.month == selectedVal.month)) {
              monthsList.add(selectedVal);
            }
            return DropdownButton<DateTime>(
              value: selectedVal,
              dropdownColor: context.palette.bgSurfaceElevated,
              icon: const Icon(Icons.calendar_month, color: Colors.grey, size: 18),
              items: monthsList.map((date) {
                final dateStr = '${date.month}/${date.year}';
                return DropdownMenuItem(
                  value: date,
                  child: Text(dateStr, style: TextStyle(color: context.palette.textPrimary, fontSize: 13)),
                );
              }).toList(),
              onChanged: (val) {
                if (val != null) ref.read(selectedMonthProvider.notifier).setMonth(val);
              },
            );
          },
        ),
      ),
    );
  }

  Widget _buildDriverPayrollCard(
    UserModel driver,
    Map<String, dynamic> payslip,
    DateTime month, {
    required CompanyConfigModel config,
    required CompanyModel? company,
  }) {
    final double sueldoBase = (payslip['Sueldo Base'] as num?)?.toDouble() ?? 0.0;
    final double comisiones = (payslip['Comisiones'] as num?)?.toDouble() ?? 0.0;
    final double gratificacion = (payslip['Gratificación Legal'] as num?)?.toDouble() ?? 0.0;
    final double viaticosPagados = (payslip['Viáticos pagados en el período'] as num?)?.toDouble() ?? 0.0;
    final double viaticosTransferidos = (payslip['Viáticos ya transferidos'] as num?)?.toDouble() ?? 0.0;
    final double descuentosLegales = (payslip['Descuentos Legales'] as num?)?.toDouble() ?? 0.0;
    final double saldoPendiente = (payslip['Saldo Viáticos Pendiente'] as num?)?.toDouble() ?? 0.0;
    final bool esPlazoFijo = payslip['Es Plazo Fijo'] == true;

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: context.palette.bgSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.palette.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                backgroundColor: context.palette.bgSurfaceElevated,
                radius: 24,
                child: Icon(Icons.person, color: context.palette.textPrimary),
              ),
              const SizedBox(width: 18),
              Expanded(
                flex: 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(driver.nombre, style: TextStyle(color: context.palette.textPrimary, fontSize: 16, fontWeight: FontWeight.bold)),
                    Text(
                      '${driver.rut ?? 'Sin RUT'} · ${driver.tipoContrato ?? 'Indefinido'}${esPlazoFijo ? ' (AFC Trabajador 0%)' : ' (AFC 0,6%)'}',
                      style: const TextStyle(color: Colors.grey, fontSize: 12),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        if (driver.isChoferPasivo)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: const Color(0xFF8B5CF6).withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: const Text(
                              'SOLO WEB',
                              style: TextStyle(
                                color: Color(0xFF8B5CF6),
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        if (driver.empresaAsumeLeyes == true)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(color: Colors.green.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(4)),
                            child: const Text('SUELDO LÍQUIDO PACTADO', style: TextStyle(color: Colors.green, fontSize: 10, fontWeight: FontWeight.bold)),
                          ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(color: context.palette.infoSoft, borderRadius: BorderRadius.circular(4)),
                          child: Text('Base Legal: Total Imponible', style: TextStyle(color: context.palette.infoText, fontSize: 10, fontWeight: FontWeight.w600)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              Expanded(
                flex: 3,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    _statColumn('Total Haberes', (payslip['Total Haberes'] as num?)?.toDouble() ?? 0.0, context.palette.textPrimary),
                    _statColumn('Descuentos', (payslip['Total Descuentos'] as num?)?.toDouble() ?? 0.0, Colors.redAccent),
                    _statColumn('Líquido a Transferir', (payslip['Sueldo Líquido'] as num?)?.toDouble() ?? 0.0, Colors.green),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              ElevatedButton.icon(
                onPressed: () => _verLiquidacion(driver, payslip, month, config: config, company: company),
                icon: const Icon(Icons.receipt_long, size: 18),
                label: const Text('Ver Pre-Liquidación'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.isDark(context)
                      ? Colors.white.withValues(alpha: 0.1)
                      : context.palette.bgSurfaceElevated,
                  foregroundColor: context.palette.textPrimary,
                  side: BorderSide(color: context.palette.borderSubtle),
                  elevation: 0,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Divider(color: context.palette.borderSubtle, height: 1),
          const SizedBox(height: 10),
          Wrap(
            spacing: 16,
            runSpacing: 6,
            children: [
              _miniDetail('Sueldo Base', NumberUtils.formatClp(sueldoBase)),
              _miniDetail('Comisiones', NumberUtils.formatClp(comisiones)),
              _miniDetail('Gratificación', NumberUtils.formatClp(gratificacion)),
              _miniDetail('Desc. Legales', NumberUtils.formatClp(-descuentosLegales)),
              _miniDetail('(+) Viáticos pagados período', NumberUtils.formatClp(viaticosPagados)),
              _miniDetail('(-) Viáticos ya transferidos', NumberUtils.formatClp(-viaticosTransferidos)),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Saldo de viáticos pendiente por cobrar en próximo ciclo: ${NumberUtils.formatClp(saldoPendiente)} (informativo, no suma ni resta al líquido)',
            style: const TextStyle(color: Colors.amber, fontSize: 11, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  Widget _miniDetail(String label, String value) {
    return Text(
      '$label: $value',
      style: TextStyle(color: context.palette.textSecondary, fontSize: 11.5),
    );
  }

  Widget _statColumn(String label, double amount, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(label, style: const TextStyle(color: Colors.grey, fontSize: 11)),
        const SizedBox(height: 4),
        Text(NumberUtils.formatClp(amount), style: TextStyle(color: color, fontSize: 15, fontWeight: FontWeight.bold)),
      ],
    );
  }

  void _verLiquidacion(
    UserModel driver,
    Map<String, dynamic> payslip,
    DateTime month, {
    required CompanyConfigModel config,
    required CompanyModel? company,
  }) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.palette.bgSurfaceElevated,
        title: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('Pre-Liquidación (Uso Interno)', style: TextStyle(color: context.palette.textPrimary)),
            IconButton(icon: const Icon(Icons.close, color: Colors.grey), onPressed: () => Navigator.pop(ctx)),
          ],
        ),
        content: SizedBox(
          width: MediaQuery.of(context).size.width * 0.7,
          height: MediaQuery.of(context).size.height * 0.8,
          child: PdfPreview(
            build: (format) => PdfGenerator.generateLiquidacionSueldo(
              driver: driver,
              payslipData: payslip,
              period: month,
              config: config,
              company: company,
            ),
            allowPrinting: true,
            allowSharing: true,
            canChangeOrientation: false,
            canChangePageFormat: false,
          ),
        ),
      ),
    );
  }
}
