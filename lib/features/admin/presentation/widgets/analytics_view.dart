import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fl_chart/fl_chart.dart';
import '../providers/admin_provider.dart';
import 'package:intl/intl.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'admin_responsive_header.dart';


class AnalyticsView extends ConsumerWidget {
  const AnalyticsView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SingleChildScrollView(
      padding: EdgeInsets.all(MediaQuery.sizeOf(context).width < 1100 ? 20 : 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildHeader(ref),
          SizedBox(height: 32),
          
          // ── TENDENCIA DE INGRESOS VS GASTOS ─────────────────────────
          _sectionTitle('Tendencia Histórica 6 Meses (Base Neta: Ingresos vs Costos Op. + Nómina)'),
          SizedBox(height: 20),
          _buildTrendChart(ref),
          
          SizedBox(height: 48),
          
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── DISTRIBUCIÓN DE GASTOS ──────────────────────────────
              Expanded(
                flex: 4,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _sectionTitle('Distribución de Gastos'),
                    SizedBox(height: 20),
                    _buildExpensePie(ref),
                  ],
                ),
              ),
              SizedBox(width: 40),
              // ── TOP CLIENTES ────────────────────────────────────────
              Expanded(
                flex: 6,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _sectionTitle('Top 5 Clientes (Ingresos)'),
                    SizedBox(height: 20),
                    _buildTopClientsBar(ref),
                  ],
                ),
              ),
            ],
          ),
          
          SizedBox(height: 48),

          // ── ASISTENTE DE OPERACIONES (IA) ──────────────────────────
          _sectionTitle('Asistente de Operaciones IA'),
          SizedBox(height: 8),
          Text('Análisis estratégico basado en Groq Llama 3', 
            style: TextStyle(color: context.palette.textMuted, fontSize: 12)),
          SizedBox(height: 20),
          
          _buildAIAssistant(ref),
          
          SizedBox(height: 48),

          // ── INTELIGENCIA DE RUTAS (FUSIÓN) ──────────────────────────
          _sectionTitle('Inteligencia de Rutas y Rentabilidad'),
          SizedBox(height: 8),
          Text('Ranking de Margen Operacional de Ruta (base neta con combustible, peajes, chofer y provisión de desgaste; excluye gastos generales de empresa).', 
              style: TextStyle(color: context.palette.textMuted, fontSize: 11)),
          const SizedBox(height: 20),
          _buildRouteIntelligenceTable(ref),
          
          const SizedBox(height: 100), // Espacio final para scroll cómodo
        ],
      ),
    );
  }

  Widget _buildHeader(WidgetRef ref) {
    return Builder(builder: (context) {

    final months = ['', 'Enero', 'Febrero', 'Marzo', 'Abril', 'Mayo', 'Junio',
                    'Julio', 'Agosto', 'Septiembre', 'Octubre', 'Noviembre', 'Diciembre'];
    final selected = ref.watch(selectedMonthProvider);
    final now = DateTime.now();
    final isCurrentMonth = selected.year == now.year && selected.month == now.month;

    return AdminResponsiveHeader(
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Analítica Financiera',
            style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: context.palette.textPrimary),
          ),
          const SizedBox(height: 2),
          const Text(
            'Análisis detallado para toma de decisiones',
            style: TextStyle(color: Colors.grey, fontSize: 14),
          ),
        ],
      ),
      actions: [
        Container(
          decoration: BoxDecoration(
            color: context.palette.bgSurface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: context.palette.borderSubtle),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: const Icon(Icons.chevron_left, color: Colors.grey),
                onPressed: () {
                  ref.read(selectedMonthProvider.notifier).setMonth(
                      DateTime(selected.year, selected.month - 1, 1));
                },
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  '${months[selected.month]} ${selected.year}',
                  style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 14),
                ),
              ),
              IconButton(
                icon: Icon(Icons.chevron_right,
                    color: isCurrentMonth ? context.palette.textMuted : Colors.grey),
                onPressed: isCurrentMonth
                    ? null
                    : () {
                        ref.read(selectedMonthProvider.notifier).setMonth(
                            DateTime(selected.year, selected.month + 1, 1));
                      },
              ),
            ],
          ),
        ),
      ],
    );
  
    });
  }

  Widget _sectionTitle(String title) {
    return Builder(
      builder: (context) => Text(
        title.toUpperCase(),
        style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, letterSpacing: 1.2, color: context.palette.textMuted),
      ),
    );
  }

  // ── ASISTENTE DE OPERACIONES IA ───────────────────────────────────────────

  Widget _buildAIAssistant(WidgetRef ref) {
    return Builder(builder: (context) {
    final aiResult = ref.watch(aiAnalysisResultProvider);
    final routeData = ref.watch(routeProfitabilityProvider).value ?? [];

    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(30),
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
              Container(
                padding: EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.blueAccent.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.auto_awesome, color: Colors.blueAccent, size: 20),
              ),
              SizedBox(width: 16),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Asistente de Operaciones IA', 
                    style: TextStyle(color: context.palette.textPrimary, fontSize: 16, fontWeight: FontWeight.bold)),
                  Text('Análisis estratégico basado en Groq Llama 3', 
                    style: TextStyle(color: context.palette.textMuted, fontSize: 11)),
                ],
              ),
              const Spacer(),
              if (aiResult.value == null && !aiResult.isLoading)
                ElevatedButton.icon(
                  onPressed: routeData.isEmpty ? null : () => ref.read(aiAnalysisResultProvider.notifier).runAnalysis(routeData),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: context.palette.accent,
                    foregroundColor: const Color(0xFF090A0D),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  icon: Icon(Icons.psychology_outlined, size: 18),
                  label: Text('GENERAR ANÁLISIS DEL MES', style: TextStyle(fontWeight: FontWeight.bold)),
                )
              else if (aiResult.value != null)
                TextButton.icon(
                  onPressed: () => ref.read(aiAnalysisResultProvider.notifier).clear(),
                  icon: Icon(Icons.refresh, size: 16, color: context.palette.textMuted),
                  label: Text('Limpiar Análisis', style: TextStyle(color: context.palette.textMuted, fontSize: 12)),
                ),
            ],
          ),
          
          if (aiResult.isLoading)
            Padding(
              padding: EdgeInsets.only(top: 30),
              child: Center(
                child: Column(
                  children: [
                    const CircularProgressIndicator(color: Colors.blueAccent),
                    SizedBox(height: 16),
                    Text('Analizando rentabilidad y buscando oportunidades...', 
                      style: TextStyle(color: context.palette.textMuted, fontSize: 12)),
                  ],
                ),
              ),
            ),
            
          if (aiResult.value != null)
            Padding(
              padding: EdgeInsets.only(top: 24),
              child: Container(
                padding: EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: context.palette.bgSurfaceElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: context.palette.borderSubtle),
                ),
                child: SelectableText(
                  aiResult.value!,
                  style: TextStyle(color: context.palette.textPrimary, fontSize: 13, height: 1.6, letterSpacing: 0.3),
                ),
              ),
            ),
            
          if (aiResult.hasError)
            Padding(
              padding: const EdgeInsets.only(top: 20),
              child: Text('Error: ${aiResult.error}', style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
            ),
        ],
      ),
    );
    });
  }

  String _formatCompactClp(double value) {
    final absVal = value.abs();
    final sign = value < 0 ? '-' : '';
    if (absVal >= 1000000) {
      final m = (absVal / 1000000).toStringAsFixed(1).replaceAll('.', ',');
      return '$sign\$${m}M';
    }
    if (absVal >= 1000) {
      return '$sign\$${(absVal / 1000).round()}K';
    }
    return '$sign\$${absVal.round()}';
  }

  // ── GRÁFICO DE TENDENCIA ──────────────────────────────────────────────────

  Widget _buildTrendChart(WidgetRef ref) {
    return Builder(builder: (context) {

    final trendAsync = ref.watch(trendProvider);

    return trendAsync.when(
      loading: () => _chartPlaceholder(180, true),
      error: (e, s) => Text('Error: $e'),
      data: (data) {
        if (data.isEmpty) return _chartPlaceholder(180, false);

        final maxY = data.fold<double>(0.0, (acc, p) {
          final hi = p.ingresos > p.gastos ? p.ingresos : p.gastos;
          return hi > acc ? hi : acc;
        });
        final dynamicInterval = maxY > 0
            ? ((maxY / 5.0).clamp(500000.0, double.infinity) / 500000.0).ceil() * 500000.0
            : 500000.0;

        return Container(
          height: 300,
          padding: EdgeInsets.fromLTRB(20, 32, 32, 12),
          decoration: BoxDecoration(
            color: context.palette.bgSurface,
            borderRadius: BorderRadius.circular(16),
          ),
          child: LineChart(
            LineChartData(
              gridData: FlGridData(
                show: true,
                drawVerticalLine: false,
                horizontalInterval: dynamicInterval,
              ),
              lineTouchData: LineTouchData(
                touchTooltipData: LineTouchTooltipData(
                  getTooltipColor: (_) => context.palette.bgSurfaceElevated,
                  getTooltipItems: (touchedSpots) {
                    return touchedSpots.map((spot) {
                      final idx = spot.x.toInt().clamp(0, data.length - 1);
                      final isIngresos = spot.barIndex == 0;
                      final label = isIngresos ? 'Ingresos Netos' : 'Costos Op. Netos (+Nómina)';
                      final formatted = NumberFormat.currency(
                        locale: 'es_CL',
                        symbol: r'$',
                        decimalDigits: 0,
                      ).format(spot.y);
                      return LineTooltipItem(
                        '${data[idx].label} • $label\n$formatted',
                        TextStyle(
                          color: isIngresos ? Colors.white : Colors.orangeAccent,
                          fontWeight: FontWeight.bold,
                          fontSize: 11,
                        ),
                      );
                    }).toList();
                  },
                ),
              ),
              titlesData: FlTitlesData(
                rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    interval: 1,
                    reservedSize: 28,
                    getTitlesWidget: (val, meta) {
                      if (val % 1 != 0) return const SizedBox.shrink();
                      final idx = val.toInt();
                      if (idx < 0 || idx >= data.length) return const SizedBox.shrink();
                      return Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text(
                          data[idx].label,
                          style: TextStyle(color: context.palette.textSecondary, fontSize: 11, fontWeight: FontWeight.w500),
                        ),
                      );
                    },
                  ),
                ),
                leftTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 60,
                    getTitlesWidget: (val, meta) {
                      if (val == 0) return const SizedBox();
                      return Text('${(val/1000000).toStringAsFixed(1)}M', style: const TextStyle(color: Colors.grey, fontSize: 10));
                    },
                  ),
                ),
              ),
              borderData: FlBorderData(show: false),
              lineBarsData: [
                LineChartBarData(
                  isCurved: true,
                  color: context.palette.textPrimary,
                  barWidth: 4,
                  dotData: const FlDotData(show: false),
                  belowBarData: BarAreaData(
                    show: true,
                    color: context.palette.textPrimary.withValues(alpha: 0.06),
                  ),
                  spots: data.asMap().entries.map((e) => FlSpot(e.key.toDouble(), e.value.ingresos)).toList(),
                ),
                LineChartBarData(
                  isCurved: true,
                  color: Colors.orange,
                  barWidth: 2,
                  dotData: const FlDotData(show: false),
                  spots: data.asMap().entries.map((e) => FlSpot(e.key.toDouble(), e.value.gastos)).toList(),
                ),
              ],
            ),
          ),
        );
      },
    );
  
    });
  }

  // ── DISTRIBUCIÓN DE GASTOS ───────────────────────────────────────────────

  Widget _buildExpensePie(WidgetRef ref) {
    return Builder(builder: (context) {

    final breakdownAsync = ref.watch(expenseBreakdownProvider);

    return breakdownAsync.when(
      loading: () => _chartPlaceholder(250, true),
      error: (e, s) => Text('Error: $e'),
      data: (data) {
        if (data.isEmpty) return _chartPlaceholder(250, false, msg: 'Sin gastos este mes');

        final colors = [context.palette.textPrimary, context.palette.accent, context.palette.infoText, context.palette.successText, Colors.purpleAccent];
        int colorIdx = 0;

        return Container(
          height: 350,
          padding: EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: context.palette.bgSurface,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            children: [
              Expanded(
                child: PieChart(
                  PieChartData(
                    sectionsSpace: 4,
                    centerSpaceRadius: 50,
                    sections: data.entries.map((e) {
                      final color = colors[colorIdx % colors.length];
                      colorIdx++;
                      return PieChartSectionData(
                        color: color,
                        value: e.value,
                        title: '',
                        radius: 30,
                      );
                    }).toList(),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              ...data.entries.map((e) {
                final color = colors[data.keys.toList().indexOf(e.key) % colors.length];
                return Padding(
                  padding: EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Container(width: 10, height: 10, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
                      SizedBox(width: 8),
                      Expanded(child: Text(e.key, style: TextStyle(color: context.palette.textSecondary, fontSize: 12))),
                      Text(NumberFormat.currency(symbol: r'$', decimalDigits: 0).format(e.value), 
                          style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 12)),
                    ],
                  ),
                );
              }),
            ],
          ),
        );
      },
    );
  
    });
  }

  // ── TOP CLIENTES ─────────────────────────────────────────────────────────

  Widget _buildTopClientsBar(WidgetRef ref) {
    return Builder(builder: (context) {

    final clientsAsync = ref.watch(topClientsProvider);

    return clientsAsync.when(
      loading: () => _chartPlaceholder(350, true),
      error: (e, s) => Text('Error: $e'),
      data: (data) {
        if (data.isEmpty) return _chartPlaceholder(350, false);
        final topData = data.take(5).toList();
        double maxClientVal = 0;
        for (final entry in topData) {
          if (entry.value > maxClientVal) maxClientVal = entry.value;
        }
        final double chartMaxY = maxClientVal > 0 ? maxClientVal * 1.22 : 100.0;

        return Container(
          height: 350,
          padding: EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: context.palette.bgSurface,
            borderRadius: BorderRadius.circular(16),
          ),
          child: BarChart(
            BarChartData(
              maxY: chartMaxY,
              gridData: const FlGridData(show: false),
              barTouchData: BarTouchData(
                touchTooltipData: BarTouchTooltipData(
                  getTooltipColor: (_) => context.palette.bgSurfaceElevated,
                  getTooltipItem: (group, groupIndex, rod, rodIndex) {
                    final idx = group.x.clamp(0, topData.length - 1);
                    final formatted = NumberFormat.currency(
                      locale: 'es_CL',
                      symbol: r'$',
                      decimalDigits: 0,
                    ).format(topData[idx].value);
                    return BarTooltipItem(
                      '${topData[idx].key}\n$formatted',
                      TextStyle(color: context.palette.accentText, fontWeight: FontWeight.bold, fontSize: 11),
                    );
                  },
                ),
              ),
              titlesData: FlTitlesData(
                rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                leftTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                topTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 26,
                    interval: 1,
                    getTitlesWidget: (val, meta) {
                      if (val % 1 != 0) return const SizedBox.shrink();
                      final idx = val.toInt();
                      if (idx < 0 || idx >= topData.length) return const SizedBox.shrink();
                      return Padding(
                        padding: EdgeInsets.only(bottom: 6),
                        child: Text(
                          _formatCompactClp(topData[idx].value),
                          style: TextStyle(
                            color: context.palette.accentText,
                            fontSize: 10.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      );
                    },
                  ),
                ),
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    interval: 1,
                    reservedSize: 28,
                    getTitlesWidget: (val, meta) {
                      if (val % 1 != 0) return const SizedBox.shrink();
                      final idx = val.toInt();
                      if (idx < 0 || idx >= topData.length) return const SizedBox.shrink();
                      return Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text(
                          topData[idx].key.split(' ').first,
                          style: TextStyle(color: context.palette.textSecondary, fontSize: 10),
                          overflow: TextOverflow.ellipsis,
                        ),
                      );
                    },
                  ),
                ),
              ),
              borderData: FlBorderData(show: false),
              barGroups: topData.asMap().entries.map((e) {
                return BarChartGroupData(
                  x: e.key,
                  barRods: [
                    BarChartRodData(
                      toY: e.value.value,
                      color: context.palette.textPrimary,
                      width: 22,
                      borderRadius: BorderRadius.circular(4),
                      backDrawRodData: BackgroundBarChartRodData(
                        show: true,
                        toY: chartMaxY,
                        color: context.palette.borderSubtle,
                      ),
                    ),
                  ],
                );
              }).toList(),
            ),
          ),
        );
      },
    );
  
    });
  }

  // ── INTELIGENCIA DE RUTAS (FUSIÓN MAESTRA) ───────────────────────────────

  Widget _buildRouteIntelligenceTable(WidgetRef ref) {
    return Builder(builder: (context) {

    final profitAsync = ref.watch(routeProfitabilityProvider);

    return profitAsync.when(
      loading: () => _chartPlaceholder(300, true),
      error: (e, s) => Text('Error: $e'),
      data: (data) {
        if (data.isEmpty) return _chartPlaceholder(300, false, msg: 'Sin datos operacionales registrados');

        return Container(
          width: double.infinity,
          decoration: BoxDecoration(
            color: context.palette.bgSurface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: context.palette.borderSubtle),
          ),
          child: Column(
            children: [
              Padding(
                padding: EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                child: Row(
                  children: [
                    Expanded(flex: 3, child: Text('RUTA / ORIGEN-DESTINO', style: TextStyle(color: Colors.grey, fontSize: 11, fontWeight: FontWeight.bold))),
                    Expanded(flex: 1, child: Text('VJS', style: TextStyle(color: Colors.grey, fontSize: 11, fontWeight: FontWeight.bold), textAlign: TextAlign.center)),
                    Expanded(flex: 1, child: Text('KM TOT', style: TextStyle(color: Colors.grey, fontSize: 11, fontWeight: FontWeight.bold), textAlign: TextAlign.center)),
                    Expanded(flex: 2, child: Text('CPK', style: TextStyle(color: Colors.grey, fontSize: 11, fontWeight: FontWeight.bold), textAlign: TextAlign.right)),
                    Expanded(flex: 2, child: Text('MARGEN RUTA (SIN GRALES.)', style: TextStyle(color: Colors.grey, fontSize: 10.5, fontWeight: FontWeight.bold), textAlign: TextAlign.right)),
                    Expanded(flex: 1, child: Text('%', style: TextStyle(color: Colors.grey, fontSize: 11, fontWeight: FontWeight.bold), textAlign: TextAlign.right)),
                  ],
                ),
              ),
              Divider(color: context.palette.borderSubtle, height: 1),
              ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: data.length,
                separatorBuilder: (context, index) => Divider(color: context.palette.borderSubtle, height: 1),
                itemBuilder: (context, index) {
                  final route = data[index];
                  final isPositive = route.netMargin > 0;
                  // CPK = Cost per KM (TODOS los costos operacionales / KM Totales)
                  final totalCosts = route.totalFuelCost + route.totalTolls + route.totalViaticos + route.totalPersonal + route.totalMaintenance;
                  final cpk = route.totalKm > 0 ? totalCosts / route.totalKm : 0.0;
                  
                  return Padding(
                    padding: EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                    child: Row(
                      children: [
                        Expanded(flex: 3, child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(route.route, style: TextStyle(color: context.palette.textPrimary, fontSize: 13, fontWeight: FontWeight.bold)),
                            const SizedBox(height: 4),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                'ING: ${NumberFormat.compactCurrency(symbol: r'$', decimalDigits: 0).format(route.totalIncome)} | '
                                'COMB: ${NumberFormat.compactCurrency(symbol: r'$', decimalDigits: 0).format(route.totalFuelCost)} | '
                                'PEAJE: ${NumberFormat.compactCurrency(symbol: r'$', decimalDigits: 0).format(route.totalTolls)} | '
                                'VIAT: ${NumberFormat.compactCurrency(symbol: r'$', decimalDigits: 0).format(route.totalViaticos)} | '
                                'PERS: ${NumberFormat.compactCurrency(symbol: r'$', decimalDigits: 0).format(route.totalPersonal)} | '
                                'MANT: ${NumberFormat.compactCurrency(symbol: r'$', decimalDigits: 0).format(route.totalMaintenance)}',
                                style: TextStyle(color: context.palette.textSecondary, fontSize: 10),
                              ),
                            ),
                          ],
                        )),
                        Expanded(flex: 1, child: Text(route.tripCount.toString(), style: TextStyle(color: context.palette.textSecondary, fontSize: 13), textAlign: TextAlign.center)),
                        Expanded(flex: 1, child: Text(NumberFormat('#,###').format(route.totalKm), style: TextStyle(color: context.palette.textSecondary, fontSize: 12), textAlign: TextAlign.center)),
                        Expanded(flex: 2, child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(NumberFormat.currency(symbol: r'$', decimalDigits: 0).format(cpk), 
                                style: TextStyle(color: Colors.orangeAccent, fontSize: 12, fontWeight: FontWeight.bold)),
                            Text('por KM', style: TextStyle(color: context.palette.textSecondary, fontSize: 9)),
                          ],
                        )),
                        Expanded(flex: 2, child: Text(NumberFormat.currency(symbol: r'$', decimalDigits: 0).format(route.netMargin), 
                            style: TextStyle(color: isPositive ? context.palette.successText : Colors.redAccent, fontSize: 13, fontWeight: FontWeight.bold), textAlign: TextAlign.right)),
                        Expanded(flex: 1, child: Container(
                          padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: (isPositive ? context.palette.successText : Colors.redAccent).withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text('${route.marginPercentage.toStringAsFixed(1)}%', 
                              style: TextStyle(color: isPositive ? context.palette.successText : Colors.redAccent, fontSize: 10, fontWeight: FontWeight.bold), textAlign: TextAlign.right),
                        )),
                      ],
                    ),
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  
    });
  }

  Widget _chartPlaceholder(double height, bool isLoading, {String msg = 'Cargando datos...'}) {
    return Builder(builder: (context) {

    return Container(
      height: height,
      width: double.infinity,
      decoration: BoxDecoration(
        color: context.palette.bgSurface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Center(
        child: isLoading 
          ? CircularProgressIndicator(color: context.palette.textPrimary)
          : Text(msg, style: TextStyle(color: context.palette.textMuted)),
      ),
    );
  
    });
  }
}
