import 'package:cloud_firestore/cloud_firestore.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../../core/utils/chilean_financial_calculator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:intl/intl.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/features/trips/domain/models/trip_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/auth/domain/models/user_model.dart';
import 'package:bitacora/features/trips/presentation/providers/trip_provider.dart';
import 'package:bitacora/core/utils/number_utils.dart';
import 'package:bitacora/core/utils/pdf_generator.dart';
import 'package:printing/printing.dart';
import 'package:bitacora/core/theme/app_theme.dart';
class MonthlySummaryScreen extends ConsumerStatefulWidget {
  final String? userId; // Si es null, usa el usuario actual (Conductor)
  
  const MonthlySummaryScreen({super.key, this.userId});

  @override
  ConsumerState<MonthlySummaryScreen> createState() => _MonthlySummaryScreenState();
}

class _MonthlySummaryScreenState extends ConsumerState<MonthlySummaryScreen> {
  DateTime _selectedMonth = DateTime(DateTime.now().year, DateTime.now().month, 1);
  Future<List<TripModel>>? _monthlyTripsFuture;
  String? _monthlyTripsKey;
  Future<UserModel?>? _targetDriverFuture;
  String? _targetDriverUid;

  @override
  void initState() {
    super.initState();
    final currentUser = ref.read(currentUserProfileProvider).value;
    if (currentUser != null && currentUser.idEmpresa.isNotEmpty) {
      final isAdmin = currentUser.rol == 'ADMIN' || currentUser.rol == 'SUPER_ADMIN';
      final targetUid = isAdmin ? (widget.userId ?? currentUser.uid) : currentUser.uid;
      _getOrCreateMonthlyTripsFuture(currentUser.idEmpresa, targetUid);
    }
  }

  Future<UserModel?> _getOrCreateTargetDriverFuture(UserModel currentUser, String targetUid) {
    if (targetUid == currentUser.uid) {
      return Future.value(currentUser);
    }
    if (_targetDriverFuture == null || _targetDriverUid != targetUid) {
      _targetDriverUid = targetUid;
      _targetDriverFuture = FirebaseFirestore.instance
          .collection('usuarios')
          .doc(targetUid)
          .get()
          .then((doc) {
        if (!doc.exists || doc.data() == null) return null;
        final loaded = UserModel.fromMap(doc.data()!, doc.id);
        if (loaded.idEmpresa != currentUser.idEmpresa) return null;
        return loaded;
      });
    }
    return _targetDriverFuture!;
  }

  Future<List<TripModel>> _getOrCreateMonthlyTripsFuture(String idEmpresa, String targetUid) {
    final key = '$idEmpresa|$targetUid|${_selectedMonth.year}-${_selectedMonth.month}';
    if (_monthlyTripsFuture == null || _monthlyTripsKey != key) {
      _monthlyTripsKey = key;
      // Doble consulta fusionada y deduplicada por trip.id (idChofer + participantesUids arrayContains)
      _monthlyTripsFuture = (idEmpresa.isEmpty || targetUid.isEmpty)
          ? Future.value(const <TripModel>[])
          : ref.read(tripRepositoryProvider).getDriverTripsForMonth(
                idEmpresa: idEmpresa,
                idChofer: targetUid,
                month: _selectedMonth,
              );
    }
    return _monthlyTripsFuture!;
  }

  void _invalidateMonthlyTripsFuture() {
    _monthlyTripsFuture = null;
    _monthlyTripsKey = null;
  }

  @override
  Widget build(BuildContext context) {
    final currentUserAsync = ref.watch(currentUserProfileProvider);
    if (currentUserAsync.hasError && currentUserAsync.value == null) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off_rounded, color: AppColors.error, size: 42),
              const SizedBox(height: 12),
              Text(
                'No se pudo cargar tu perfil.',
                style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 12),
              ElevatedButton.icon(
                onPressed: () => ref.invalidate(currentUserProfileProvider),
                icon: const Icon(Icons.refresh),
                label: const Text('Reintentar'),
              ),
            ],
          ),
        ),
      );
    }
    final currentUser = currentUserAsync.value;
    if (currentUser == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final isAdmin = currentUser.rol == 'ADMIN' || currentUser.rol == 'SUPER_ADMIN';
    final targetUid = isAdmin && (widget.userId?.isNotEmpty ?? false)
        ? widget.userId!
        : currentUser.uid;

    // Necesitamos: Config de Empresa, Datos del Conductor (propio o 1 doc puntual para Admin), Vehículos y Viajes del Mes
    final configAsync = ref.watch(driverCompanyConfigProvider);
    final vehicles = ref.watch(vehiclesProvider).value ?? const <VehicleModel>[];
    final targetDriverFuture = _getOrCreateTargetDriverFuture(currentUser, targetUid);

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Resumen del Mes', style: TextStyle(fontWeight: FontWeight.w700, letterSpacing: 0.3, color: AppColors.textPrimary)),
        backgroundColor: AppColors.background.withValues(alpha: 0.85),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        actions: [
          IconButton(
            icon: const Icon(Icons.calendar_month),
            onPressed: () => _selectMonth(context),
          )
        ],
      ),
      body: configAsync.when(
        loading: () => const Center(child: CircularProgressIndicator(color: AppColors.primary)),
        error: (e, s) => const Center(
          child: Text('Error cargando configuración de empresa.', style: TextStyle(color: Colors.red)),
        ),
        data: (config) => FutureBuilder<UserModel?>(
          future: targetDriverFuture,
          builder: (context, driverSnap) {
            if (driverSnap.connectionState == ConnectionState.waiting && !driverSnap.hasData) {
              return const Center(child: CircularProgressIndicator(color: AppColors.primary));
            }
            if (driverSnap.hasError) {
              return const Center(
                child: Text('No se pudo cargar el perfil del conductor.', style: TextStyle(color: Colors.red)),
              );
            }
            final driver = driverSnap.data ??
                (targetUid == currentUser.uid
                    ? currentUser
                    : UserModel(uid: '', nombre: 'Desconocido', email: '', rol: 'CHOFER', idEmpresa: ''));
            final monthlyTripsFuture = _getOrCreateMonthlyTripsFuture(driver.idEmpresa, driver.uid);

            return FutureBuilder<List<TripModel>>(
              future: monthlyTripsFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting && !snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator(color: AppColors.primary));
                }
                if (snapshot.hasError) {
                  return const Center(
                    child: Text('Error al cargar los viajes del mes.', style: TextStyle(color: Colors.red)),
                  );
                }

                // Incluye viajes asignados al conductor (legacy y actuales) y relevos vía participantesUids / tramosRelevo
                final trips = (snapshot.data ?? const <TripModel>[]).where((t) {
                  if (t.idChofer == driver.uid) return true;
                  if (t.participantesUids.contains(driver.uid)) return true;
                  final relays = t.tramosRelevo;
                  if (relays == null || relays.isEmpty) return false;
                  return relays.any((leg) => leg['conductorId'] == driver.uid);
                }).toList();

                final effectiveConfig = config ?? CompanyConfigModel(idEmpresa: driver.idEmpresa);

                // Comisión y facturación unificadas Web↔APK vía resolveDriverTripShare (solo isRealizadoOperativo — CNT-013)
                double totalFacturacion = 0;
                double comision = 0;
                for (final t in trips) {
                  if (!t.isRealizadoOperativo) continue;
                  final share = ChileanFinancialCalculator.resolveDriverTripShare(t, driver.uid);
                  if (share > 0) {
                    totalFacturacion += TmsBackbone.tripCommissionableAmount(t) * share;
                    comision += ChileanFinancialCalculator.resolveTripCommissionForDriver(
                      trip: t,
                      config: effectiveConfig,
                      driver: driver,
                    );
                  }
                }

                final String comisionLabel;
                if (driver.tipoComision == 'sin_comision') {
                  comisionLabel = 'Comisión (Sueldo fijo)';
                } else if (driver.tipoComision == 'porcentaje_personalizado' &&
                    driver.porcentajeComisionPersonalizado != null) {
                  comisionLabel = 'Comisión (${driver.porcentajeComisionPersonalizado}%)';
                } else {
                  comisionLabel = 'Comisión (${effectiveConfig.porcentajeComision}%)';
                }

                // Viáticos: calculados desde Columna Vertebral Única (solo viajes realizados operativos)
                final driverOwnedTrips = trips.where((t) {
                  if (!t.isRealizadoOperativo) return false;
                  return t.idChofer == driver.uid || (t.tramosRelevo == null || t.tramosRelevo!.isEmpty);
                }).toList();
                final viaticoCalcResult = TmsBackbone.calculateTripsViaticos(
                  trips: driverOwnedTrips,
                  driver: driver,
                  config: effectiveConfig,
                );
                final viaticos = viaticoCalcResult.total;

                // En modo POR_JORNADA saber qué viaje principal muestra el monto diario (en POR_VIAJE cada viaje muestra su monto — CNT-020)
                final List<String> primaryTripIds = [];
                final Map<String, double> dayTotalViatico = {};
                if (effectiveConfig.tipoViatico == 'POR_VIAJE') {
                  primaryTripIds.addAll(driverOwnedTrips.map((t) => t.id));
                } else {
                  final Map<String, String> dayToPrimaryId = {};
                  final sortedTrips = List<TripModel>.from(driverOwnedTrips)
                    ..sort((a, b) => (b.totalKm ?? 0).compareTo(a.totalKm ?? 0));
                  for (final t in sortedTrips) {
                    final dayKey = "${t.startDate.year}-${t.startDate.month}-${t.startDate.day}";
                    if (!dayToPrimaryId.containsKey(dayKey)) {
                      dayToPrimaryId[dayKey] = t.id;
                    }
                    dayTotalViatico[dayKey] = (dayTotalViatico[dayKey] ?? 0.0) +
                        (viaticoCalcResult.perTrip[t.id] ?? 0.0);
                  }
                  primaryTripIds.addAll(dayToPrimaryId.values);
                }

                // KM atribuibles por conductor (sin duplicar 100% en relevos) y facturación cliente con extras/sobreestadía
                double totalKm = 0.0;
                final Map<String, double> facturacionPorCliente = {};
                for (final t in trips) {
                  if (TripModel.estadosRealizados.contains(t.status)) {
                    totalKm += ChileanFinancialCalculator.resolveDriverTripKm(t, driver.uid);
                  }
                  if (t.isRealizadoOperativo) {
                    final share = ChileanFinancialCalculator.resolveDriverTripShare(t, driver.uid);
                    final clientClean = t.client.trim();
                    if (share > 0 && clientClean.isNotEmpty) {
                      facturacionPorCliente[clientClean] =
                          (facturacionPorCliente[clientClean] ?? 0.0) +
                              (TmsBackbone.tripCommissionableAmount(t) * share);
                    }
                  }
                }
                final int totalKmRounded = totalKm.round();

                return SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildMonthHeader(),
                      const SizedBox(height: 24),
                      
                      // Tarjetas de Resumen
                      Row(
                        children: [
                          Expanded(child: _summaryCard('Viajes', '${trips.length}', Icons.local_shipping, Colors.blueAccent)),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _summaryCard(
                              'Total KM',
                              NumberFormat('#,##0', 'es_CL').format(totalKmRounded),
                              Icons.route,
                              Colors.purpleAccent,
                              unit: 'km',
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(child: _summaryCard('Viáticos', _fmt(viaticos), Icons.payments_outlined, Colors.greenAccent)),
                          const SizedBox(width: 12),
                          Expanded(child: _summaryCard(comisionLabel, _fmt(comision), Icons.trending_up, Colors.orangeAccent)),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _summaryCard(
                        'Facturación Camión',
                        _fmt(totalFacturacion),
                        Icons.monetization_on,
                        Colors.amber,
                        valueColor: const Color(0xFFFBBF24),
                        valueFontSize: 26,
                      ),
                      
                      if (facturacionPorCliente.isNotEmpty) ...[
                        const SizedBox(height: 24),
                        const Text('Desglose por Cliente', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.white)),
                        const SizedBox(height: 12),
                        Container(
                          decoration: BoxDecoration(
                            color: const Color(0xFF161A22),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: Colors.white10),
                          ),
                          child: Column(
                            children: [
                              for (int i = 0; i < facturacionPorCliente.entries.length; i++) ...[
                                if (i > 0) const Divider(height: 1, color: Colors.white10, indent: 16, endIndent: 16),
                                _clientBreakdownRow(
                                  facturacionPorCliente.entries.elementAt(i).key,
                                  facturacionPorCliente.entries.elementAt(i).value,
                                  i,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                      
                      const SizedBox(height: 32),
                      const Text('Detalle de Viajes', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.white)),
                      const SizedBox(height: 16),
                      
                      ...trips.map((t) {
                        final isPrimary = primaryTripIds.contains(t.id);
                        final dayKey = "${t.startDate.year}-${t.startDate.month}-${t.startDate.day}";
                        final double displayViatico = effectiveConfig.tipoViatico == 'POR_VIAJE'
                            ? (viaticoCalcResult.perTrip[t.id] ?? 0.0)
                            : (isPrimary ? (dayTotalViatico[dayKey] ?? 0.0) : 0.0);
                        return _tripItem(
                          t,
                          effectiveConfig,
                          driver,
                          vehicles: vehicles,
                          isPrimary: isPrimary,
                          viaticoDisplayAmount: displayViatico,
                        );
                      }),
                      
                      const SizedBox(height: 40),
                      
                      // Botones de Acción
                      Row(
                        children: [
                          Expanded(
                            child: SizedBox(
                              height: 55,
                              child: ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF25D366), // WhatsApp Green
                                  foregroundColor: Colors.white,
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                ),
                                onPressed: () => _shareViaWhatsApp(
                                  driver,
                                  trips,
                                  viaticos,
                                  comision,
                                  comisionLabel,
                                  totalFacturacion,
                                  effectiveConfig,
                                ),
                                icon: const Icon(Icons.share),
                                label: const Text('WhatsApp', style: TextStyle(fontWeight: FontWeight.bold)),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: SizedBox(
                              height: 55,
                              child: ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFFE0E0E0),
                                  foregroundColor: Colors.black,
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                ),
                                onPressed: () => _generateAndSharePdf(
                                  driver: driver,
                                  trips: trips,
                                  viaticos: viaticos,
                                  comision: comision,
                                  totalFacturacion: totalFacturacion,
                                  totalKm: totalKmRounded,
                                  facturacionPorCliente: facturacionPorCliente,
                                  config: effectiveConfig,
                                ),
                                icon: const Icon(Icons.picture_as_pdf),
                                label: const Text('Generar PDF', style: TextStyle(fontWeight: FontWeight.bold)),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                    ],
                  ),
                );
              }
            );
          },
        ),
      ),
    );
  }

  bool _isDriverEditLocked(TripModel t) {
    return t.isBloqueadoPorLiquidacion ||
        t.status == 'Cancelado' ||
        t.status == 'Pendiente_Aprobacion';
  }

  Widget _buildMonthHeader() {
    final months = ['', 'Enero', 'Febrero', 'Marzo', 'Abril', 'Mayo', 'Junio', 'Julio', 'Agosto', 'Septiembre', 'Octubre', 'Noviembre', 'Diciembre'];
    return InkWell(
      onTap: () => _selectMonth(context),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0xFF161A22),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white10),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('${months[_selectedMonth.month]} ${_selectedMonth.year}',
                 style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
            const Icon(Icons.calendar_month, color: AppColors.primary, size: 18),
          ],
        ),
      ),
    );
  }

  Widget _summaryCard(
    String title,
    String value,
    IconData icon,
    Color color, {
    String? unit,
    Color? valueColor,
    double valueFontSize = 22,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF161A22),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: color, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                value,
                style: TextStyle(
                  color: valueColor ?? Colors.white,
                  fontSize: valueFontSize,
                  fontWeight: FontWeight.bold,
                ),
              ),
              if (unit != null) ...[
                const SizedBox(width: 5),
                Text(
                  unit,
                  style: const TextStyle(
                    color: Colors.white54,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _clientBreakdownRow(String clientName, double amount, int index) {
    const palette = [
      Colors.blueAccent,
      Colors.purpleAccent,
      Colors.tealAccent,
      Colors.orangeAccent,
      Colors.pinkAccent,
      Colors.cyanAccent,
    ];
    final dotColor = palette[index % palette.length];
    final initial = clientName.trim().isNotEmpty ? clientName.trim()[0].toUpperCase() : '?';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              color: dotColor.withValues(alpha: 0.16),
              shape: BoxShape.circle,
              border: Border.all(color: dotColor.withValues(alpha: 0.45)),
            ),
            alignment: Alignment.center,
            child: Text(
              initial,
              style: TextStyle(
                color: dotColor,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              clientName,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 13,
                height: 1.25,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 12),
          Text(
            _fmt(amount),
            style: const TextStyle(
              color: Color(0xFF4ADE80),
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _tripItem(
    TripModel t,
    CompanyConfigModel config,
    UserModel driver, {
    required List<VehicleModel> vehicles,
    bool isPrimary = true,
    double viaticoDisplayAmount = 0.0,
  }) {
    final km = ChileanFinancialCalculator.resolveDriverTripKm(t, driver.uid);
    final isLong = (t.totalKm ?? 0) >= config.umbralKilometrosViatico;
    final isNoRevenue = !t.isRealizadoOperativo;
    final hasFreight = t.isRealizadoOperativo && t.value > 0;
    final isEditLocked = _isDriverEditLocked(t);
    final dateFormatted = DateFormat('EEE dd/MM', 'es_CL').format(t.startDate);

    // Resolución limpia de Patente usando la lista de vehículos ya observada en el padre (`PRF-011`)
    String displayPlate = '';
    if (t.vehicleId != null && t.vehicleId!.isNotEmpty) {
      final rawVid = t.vehicleId!.trim();
      final match = vehicles.where((v) => v.id == rawVid || v.patente.toUpperCase() == rawVid.toUpperCase()).firstOrNull;
      displayPlate = match != null ? match.patente : (rawVid.startsWith('VEH-') ? (driver.patenteAsignada ?? rawVid) : rawVid);
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: const Color(0xFF161A22),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: t.isRetiroAnticipado
              ? Colors.amber.withValues(alpha: 0.35)
              : (t.isMantenimiento
                  ? Colors.cyan.withValues(alpha: 0.35)
                  : (isPrimary ? Colors.white24 : Colors.white10)),
          width: 1.0,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.3),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _showTripDetailSheet(
          context,
          t,
          config,
          driver,
          isPrimary: isPrimary,
          viaticoDisplayAmount: viaticoDisplayAmount,
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 1. HEADER ROW: FECHA + BADGE TIPO + VIÁTICO
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.event_outlined, size: 12, color: Colors.white70),
                        const SizedBox(width: 4),
                        Text(
                          dateFormatted.toUpperCase(),
                          style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),

                  if (t.isRetiroAnticipado)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.amber.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: Colors.amber.withValues(alpha: 0.5), width: 0.8),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.inventory_2_outlined, size: 11, color: Colors.amberAccent),
                          SizedBox(width: 4),
                          Text('RETIRO VACÍO', style: TextStyle(color: Colors.amberAccent, fontSize: 10, fontWeight: FontWeight.bold)),
                        ],
                      ),
                    )
                  else if (t.isMantenimiento)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.cyan.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: Colors.cyan.withValues(alpha: 0.5), width: 0.8),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.build_circle_outlined, size: 11, color: Colors.cyanAccent),
                          SizedBox(width: 4),
                          Text('MANTENCIÓN', style: TextStyle(color: Colors.cyanAccent, fontSize: 10, fontWeight: FontWeight.bold)),
                        ],
                      ),
                    )
                  else
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.green.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: Colors.greenAccent.withValues(alpha: 0.35), width: 0.8),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.local_shipping_outlined, size: 11, color: Colors.greenAccent),
                          SizedBox(width: 4),
                          Text('OPERATIVO', style: TextStyle(color: Colors.greenAccent, fontSize: 10, fontWeight: FontWeight.bold)),
                        ],
                      ),
                    ),

                  const Spacer(),

                  if (isNoRevenue)
                    const Text('Sin Viático (\$0)', style: TextStyle(color: Colors.white38, fontSize: 11, fontStyle: FontStyle.italic))
                  else if (config.tipoViatico == 'POR_VIAJE' || isPrimary)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: Colors.green.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        'Viático: ${_fmt(viaticoDisplayAmount)}',
                        style: const TextStyle(color: Colors.greenAccent, fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                    )
                  else
                    const Text('Incluido en Jornada', style: TextStyle(color: Colors.white54, fontSize: 11, fontStyle: FontStyle.italic)),
                ],
              ),

              const SizedBox(height: 10),

              // 2. CLIENTE (SI APLICA)
              if (t.client.isNotEmpty && t.client.toUpperCase() != 'RETIRO ANTICIPADO' && t.client.toUpperCase() != 'MANTENIMIENTO') ...[
                Row(
                  children: [
                    const Icon(Icons.business_rounded, color: Colors.amber, size: 16),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        t.client.toUpperCase(),
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
              ],

              // 3. RUTA VISUAL CLARA
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.25),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('🟢 ', style: TextStyle(fontSize: 10)),
                        Expanded(
                          child: Text(
                            t.origin.trim().isNotEmpty ? t.origin.trim() : 'ORIGEN',
                            style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                    if (t.paradasIntermedias != null && t.paradasIntermedias!.isNotEmpty)
                      for (final p in t.paradasIntermedias!)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(' ↳ 🏢 ', style: TextStyle(fontSize: 10)),
                              Expanded(
                                child: Text(
                                  p.trim(),
                                  style: const TextStyle(color: Colors.amberAccent, fontSize: 12, fontWeight: FontWeight.w500),
                                ),
                              ),
                            ],
                          ),
                        ),
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('🏁 ', style: TextStyle(fontSize: 10)),
                          Expanded(
                            child: Text(
                              (t.puntoDescarga != null && t.puntoDescarga!.trim().isNotEmpty)
                                  ? t.puntoDescarga!.trim()
                                  : (t.destination.trim().isNotEmpty ? t.destination.trim() : 'DESTINO'),
                              style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 10),

              // 4. IDENTIFICADORES Y CHIPS
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (t.guideNumber != null && t.guideNumber!.isNotEmpty)
                    _buildChip(Icons.description_outlined, 'Guía: ${t.guideNumber}', Colors.white70),
                  if (t.containerNumber != null && t.containerNumber!.isNotEmpty)
                    _buildChip(Icons.crop_square_rounded, 'Cont: ${t.containerNumber}', Colors.cyanAccent),
                  if (t.bookingNumber != null && t.bookingNumber!.isNotEmpty)
                    _buildChip(Icons.bookmark_outline_rounded, 'Bkg: ${t.bookingNumber}', Colors.purpleAccent),
                  if (displayPlate.isNotEmpty)
                    _buildChip(Icons.local_shipping_outlined, displayPlate, Colors.orangeAccent),
                ],
              ),

              const SizedBox(height: 10),

              // 5. FOOTER: KILOMETRAJE + FLETE + BOTONES
              Divider(color: Colors.white.withValues(alpha: 0.08), height: 1),
              const SizedBox(height: 8),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: (isLong ? Colors.orange : Colors.blue).withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: (isLong ? Colors.orangeAccent : Colors.blueAccent).withValues(alpha: 0.4),
                        width: 0.8,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.route, size: 12, color: isLong ? Colors.orangeAccent : Colors.blueAccent),
                        const SizedBox(width: 4),
                        Text(
                          '${km.toStringAsFixed(1)} KM',
                          style: TextStyle(
                            color: isLong ? Colors.orangeAccent : Colors.blueAccent,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(width: 8),

                  if (hasFreight)
                    Text(
                      'Flete: ${_fmt(t.value)}',
                      style: const TextStyle(color: Colors.amberAccent, fontSize: 12, fontWeight: FontWeight.bold),
                    ),

                  const Spacer(),

                  if (isEditLocked)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.lock_outline, size: 13, color: Colors.amber),
                          SizedBox(width: 4),
                          Text('Bloqueado', style: TextStyle(color: Colors.amber, fontSize: 11, fontWeight: FontWeight.w600)),
                        ],
                      ),
                    )
                  else
                    InkWell(
                      onTap: () => _showEditTripDriverDialog(context, t),
                      borderRadius: BorderRadius.circular(6),
                      child: const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.edit_outlined, size: 14, color: Colors.white70),
                            SizedBox(width: 4),
                            Text('Editar', style: TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w600)),
                          ],
                        ),
                      ),
                    ),

                  const SizedBox(width: 6),
                  const Icon(Icons.arrow_forward_ios, size: 11, color: Colors.white38),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildChip(IconData icon, String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Colors.white12, width: 0.6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: color),
          const SizedBox(width: 4),
          Text(text, style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w500)),
        ],
      ),
    );
  }

  void _showTripDetailSheet(
    BuildContext context,
    TripModel t,
    CompanyConfigModel config,
    UserModel driver, {
    bool isPrimary = true,
    double viaticoDisplayAmount = 0.0,
  }) {
    final km = ChileanFinancialCalculator.resolveDriverTripKm(t, driver.uid);
    final isLong = (t.totalKm ?? 0) >= config.umbralKilometrosViatico;
    final isNoRevenue = !t.isRealizadoOperativo;
    final isEditLocked = _isDriverEditLocked(t);
    final dateStr = DateFormat('EEEE dd \'de\' MMMM, yyyy', 'es_CL').format(t.startDate);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        padding: const EdgeInsets.all(20),
        decoration: const BoxDecoration(
          color: Color(0xFF161A22),
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(top: BorderSide(color: Colors.white24, width: 1)),
        ),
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
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Ficha Detallada del Viaje', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white54),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              Text(dateStr[0].toUpperCase() + dateStr.substring(1), style: const TextStyle(color: Colors.white54, fontSize: 13)),
              const SizedBox(height: 16),

              _detailRow('Cliente / Mandante', t.client.isNotEmpty ? t.client : 'Sin cliente asignado', Icons.business_rounded, Colors.amber),
              _detailRow('Tipo Movimiento', t.isRetiroAnticipado ? 'Retiro Anticipado (Vacío)' : (t.isMantenimiento ? 'Mantenimiento / Taller' : 'Operativo (Flete Comercial)'), Icons.local_shipping_outlined, Colors.greenAccent),
              if (t.status.isNotEmpty)
                _detailRow('Estado Operativo', t.status, Icons.verified_outlined, Colors.blueAccent),

              const Divider(color: Colors.white12, height: 24),

              _detailRow('Nº Guía de Despacho', (t.guideNumber != null && t.guideNumber!.isNotEmpty) ? t.guideNumber! : 'Pendiente / No registrada', Icons.description_outlined, Colors.white70),
              if (t.containerNumber != null && t.containerNumber!.isNotEmpty)
                _detailRow('Contenedor (ISO 6346)', t.containerNumber!, Icons.crop_square_rounded, Colors.cyanAccent),
              if (t.bookingNumber != null && t.bookingNumber!.isNotEmpty)
                _detailRow('Booking', t.bookingNumber!, Icons.bookmark_border_rounded, Colors.purpleAccent),
              if (t.vehicleId != null && t.vehicleId!.isNotEmpty) ...[
                Builder(builder: (context) {
                  final vehicles = ref.read(vehiclesProvider).value ?? [];
                  final rawVid = t.vehicleId!.trim();
                  final match = vehicles.where((v) => v.id == rawVid || v.patente.toUpperCase() == rawVid.toUpperCase()).firstOrNull;
                  final plate = match != null ? '${match.patente} (${match.marca} ${match.modelo})' : (driver.patenteAsignada ?? rawVid);
                  return _detailRow('Patente Camión', plate, Icons.local_shipping_outlined, Colors.orangeAccent);
                }),
              ],

              const Divider(color: Colors.white12, height: 24),

              const Text('Ruta Registrada', style: TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.black26,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.white10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('🟢 Origen: ${t.origin.isNotEmpty ? t.origin : "Base/Casa"}', style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
                    if (t.paradasIntermedias != null && t.paradasIntermedias!.isNotEmpty)
                      for (final p in t.paradasIntermedias!)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text('  ↳ 🏢 Parada: $p', style: const TextStyle(color: Colors.amberAccent, fontSize: 13)),
                        ),
                    const SizedBox(height: 4),
                    Text('🏁 Destino / Descarga: ${(t.puntoDescarga != null && t.puntoDescarga!.isNotEmpty) ? t.puntoDescarga! : t.destination}', style: const TextStyle(color: Colors.greenAccent, fontSize: 13, fontWeight: FontWeight.w600)),
                  ],
                ),
              ),

              const Divider(color: Colors.white12, height: 24),

              Row(
                children: [
                  Expanded(
                    child: _detailMetricCard(
                      'Distancia',
                      '${km.toStringAsFixed(1)} KM',
                      isLong ? 'Ruta Larga (≥ ${config.umbralKilometrosViatico} KM)' : 'Ruta Local',
                      isLong ? Colors.orangeAccent : Colors.blueAccent,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _detailMetricCard(
                      'Viático Conductor',
                      isNoRevenue ? '\$0' : _fmt(viaticoDisplayAmount),
                      isNoRevenue
                          ? 'Sin viático comercial'
                          : (config.tipoViatico == 'POR_VIAJE'
                              ? 'Por viaje'
                              : (isPrimary ? 'Asignado a esta jornada' : 'Incluido en jornada')),
                      Colors.greenAccent,
                    ),
                  ),
                ],
              ),
              if (t.isRealizadoOperativo && t.value > 0) ...[
                const SizedBox(height: 12),
                _detailMetricCard(
                  'Valor Facturación Flete',
                  _fmt(t.value),
                  'Tarifa del servicio de transporte',
                  Colors.amberAccent,
                ),
              ],

              const SizedBox(height: 24),

              if (isEditLocked)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.amber.withValues(alpha: 0.4)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.lock_outline, color: Colors.amber, size: 18),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Edición de KM/Guía bloqueada (${t.status}).',
                          style: const TextStyle(color: Colors.amber, fontSize: 12, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                )
              else
                SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    icon: const Icon(Icons.edit, size: 18),
                    label: const Text('EDITAR KILOMETRAJE / GUÍA', style: TextStyle(fontWeight: FontWeight.bold)),
                    onPressed: () {
                      Navigator.pop(ctx);
                      _showEditTripDriverDialog(context, t);
                    },
                  ),
                ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
  }

  Widget _detailRow(String label, String value, IconData icon, Color iconColor) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: iconColor),
          const SizedBox(width: 10),
          Text('$label: ', style: const TextStyle(color: Colors.white54, fontSize: 13)),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  Widget _detailMetricCard(String title, String value, String subtitle, Color color) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(color: Colors.white54, fontSize: 11)),
          const SizedBox(height: 4),
          Text(value, style: TextStyle(color: color, fontSize: 18, fontWeight: FontWeight.bold)),
          const SizedBox(height: 2),
          Text(subtitle, style: const TextStyle(color: Colors.white38, fontSize: 10)),
        ],
      ),
    );
  }

  Future<void> _showEditTripDriverDialog(BuildContext context, TripModel trip) async {
    final guideCtrl = TextEditingController(text: trip.guideNumber ?? '');
    final kmCtrl = TextEditingController(
      text: (trip.totalKm != null && trip.totalKm! > 0) ? trip.totalKm!.toStringAsFixed(1) : '',
    );
    final formKey = GlobalKey<FormState>();

    try {
      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF161A22),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Editar Kilometraje / Guía', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white)),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(trip.displayRoute3Steps, style: const TextStyle(color: Colors.grey, fontSize: 13)),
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
                    SnackBar(content: Text('No se pudo editar: $e'), backgroundColor: Colors.redAccent),
                  );
                }
                return;
              }

              if (ctx.mounted) Navigator.pop(ctx);
              if (!mounted) return;
              setState(() {
                _invalidateMonthlyTripsFuture();
              }); // Refresca el resumen mensual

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

  String _fmt(double n) => NumberUtils.formatClp(n);

  Future<void> _selectMonth(BuildContext context) async {
    // Selector simple de mes/año (puedes mejorar esto con un picker especializado)
    final now = DateTime.now();
    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: _selectedMonth,
      firstDate: DateTime(2024),
      lastDate: now,
      helpText: 'Selecciona el mes',
    );
    if (!mounted) return;
    if (picked != null) {
      final nextMonth = DateTime(picked.year, picked.month, 1);
      if (nextMonth != _selectedMonth) {
        setState(() {
          _selectedMonth = nextMonth;
          _invalidateMonthlyTripsFuture();
        });
      }
    }
  }

  Future<void> _shareViaWhatsApp(
    UserModel driver,
    List<TripModel> trips,
    double viaticos,
    double comision,
    String comisionLabel,
    double facturacion,
    CompanyConfigModel config,
  ) async {
    final months = ['', 'Enero', 'Febrero', 'Marzo', 'Abril', 'Mayo', 'Junio', 'Julio', 'Agosto', 'Septiembre', 'Octubre', 'Noviembre', 'Diciembre'];
    final monthStr = '${months[_selectedMonth.month]} ${_selectedMonth.year}';
    final company = await ref.read(tripRepositoryProvider).getCompany(driver.idEmpresa);
    final tenantName = config.resolveEmisorRazonSocial(company);

    String message = '*RESUMEN MENSUAL - $tenantName*\n';
    message += '----------------------------------\n';
    message += '*Conductor:* ${driver.nombre}\n';
    message += '*Periodo:* $monthStr\n';
    message += '----------------------------------\n\n';
    message += '*RESUMEN OPERACIONAL:*\n';
    message += '• Viajes Realizados: ${trips.where((t) => t.isRealizadoOperativo).length}\n';
    message += '• Facturación Atribuible: ${_fmt(facturacion)}\n';
    message += '• Viáticos Acumulados: ${_fmt(viaticos)}\n';
    message += '• $comisionLabel: ${_fmt(comision)}\n';
    message += '----------------------------------\n\n';
    message += '*DETALLE DE VIAJES:*\n';

    for (final t in trips) {
      final km = ChileanFinancialCalculator.resolveDriverTripKm(t, driver.uid);
      message += '• ${t.startDate.day}/${t.startDate.month}: ${t.destination} (${km.round()} KM) - ${t.client}\n';
    }

    message += '\n_$tenantName · Resumen interno de operaciones_';

    final encodedMessage = Uri.encodeComponent(message);
    // Para WhatsApp web/app universal es mejor usar wa.me o api.whatsapp.com
    final url = 'https://api.whatsapp.com/send?text=$encodedMessage';
    
    try {
      if (await canLaunchUrl(Uri.parse(url))) {
        await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo abrir WhatsApp')));
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error al abrir WhatsApp: $e')));
      }
    }
  }

  Future<void> _generateAndSharePdf({
    required UserModel driver,
    required List<TripModel> trips,
    required double viaticos,
    required double comision,
    required double totalFacturacion,
    required int totalKm,
    required Map<String, double> facturacionPorCliente,
    required CompanyConfigModel config,
  }) async {
    try {
      final company = await ref.read(tripRepositoryProvider).getCompany(driver.idEmpresa);
      final bytes = await PdfGenerator.generateDriverMonthlyReport(
        driver: driver,
        period: _selectedMonth,
        trips: trips,
        viaticos: viaticos,
        comision: comision,
        totalFacturacion: totalFacturacion,
        totalKm: totalKm,
        facturacionPorCliente: facturacionPorCliente,
        config: config,
        company: company,
      );

      final monthStr = '${_selectedMonth.month}_${_selectedMonth.year}';
      final filename = 'Reporte_${driver.nombre.replaceAll(' ', '_')}_$monthStr.pdf';

      await Printing.sharePdf(bytes: bytes, filename: filename);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error generando PDF: $e')));
      }
    }
  }
}
