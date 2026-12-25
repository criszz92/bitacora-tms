import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/chilean_financial_calculator.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../../core/widgets/heirlog_date_picker.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../../trips/domain/services/container_validator.dart';
import '../../../trips/presentation/providers/trip_provider.dart';
import '../../domain/models/company_config_model.dart';
import '../../domain/services/modogps_service.dart';
import 'admin_responsive_header.dart';

/// Resultado puro de la evaluación de ventana temporal GPS (`B07A`).
/// Previene consultas abiertas contra Wialon cuando `endDate == null` o el intervalo supera [GpsTelemetryWindowGuard.maxSafeWindow].
class GpsTelemetryWindowEvaluation {
  final bool canQueryGps;
  final bool canApplyGpsKm;
  final String? warningMessage;
  final Duration? duration;

  const GpsTelemetryWindowEvaluation({
    required this.canQueryGps,
    required this.canApplyGpsKm,
    this.warningMessage,
    this.duration,
  });
}

/// Guarda pura y testeable de ventana temporal de telemetría GPS (`B07A`).
class GpsTelemetryWindowGuard {
  static const Duration maxSafeWindow = Duration(hours: 72);

  static GpsTelemetryWindowEvaluation evaluate({
    required DateTime startDate,
    required DateTime? endDate,
    Duration maxWindow = maxSafeWindow,
  }) {
    if (endDate == null) {
      return const GpsTelemetryWindowEvaluation(
        canQueryGps: false,
        canApplyGpsKm: false,
        warningMessage:
            'Viaje sin fecha de cierre — define hora de término para consultar telemetría acotada.',
      );
    }
    if (endDate.isBefore(startDate)) {
      return const GpsTelemetryWindowEvaluation(
        canQueryGps: false,
        canApplyGpsKm: false,
        warningMessage:
            'La hora de término no puede ser anterior al inicio — ajusta el intervalo para consultar telemetría.',
      );
    }
    final duration = endDate.difference(startDate);
    if (duration > maxWindow) {
      return GpsTelemetryWindowEvaluation(
        canQueryGps: false,
        canApplyGpsKm: false,
        duration: duration,
        warningMessage:
            'Intervalo GPS supera el máximo seguro (${duration.inHours} h > ${maxWindow.inHours} h) — acota fecha de inicio/término para evitar aplicar kilómetros acumulados de varios días.',
      );
    }
    return GpsTelemetryWindowEvaluation(
      canQueryGps: true,
      canApplyGpsKm: true,
      duration: duration,
    );
  }
}

/// Diálogo modular de cierre de viajes 100% Web (`ARQ-007`, `ARQ-010`, `ARQ-015` Boy Scout).
/// Reutiliza `TripRepository.endTripWithGuide(..., isAdminOverride: true, cerradoDesdeWeb: true)`
/// garantizando atomicidad de odómetro, validación ISO 6346, sincronización `value` ↔ `tarifaFlete`,
/// recálculo de comisión y trazabilidad en `auditoria`.
class WebFinalizeTripDialog extends ConsumerStatefulWidget {
  final TripModel trip;
  final List<VehicleModel> vehicles;
  final List<UserModel> drivers;
  final CompanyConfigModel? config;
  final bool allowFromProgramado;

  const WebFinalizeTripDialog({
    super.key,
    required this.trip,
    required this.vehicles,
    required this.drivers,
    this.config,
    this.allowFromProgramado = false,
  });

  /// Abre el diálogo y retorna `true` si el viaje fue finalizado con éxito.
  static Future<bool?> show({
    required BuildContext context,
    required TripModel trip,
    required List<VehicleModel> vehicles,
    required List<UserModel> drivers,
    CompanyConfigModel? config,
    bool allowFromProgramado = false,
  }) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => WebFinalizeTripDialog(
        trip: trip,
        vehicles: vehicles,
        drivers: drivers,
        config: config,
        allowFromProgramado: allowFromProgramado,
      ),
    );
  }

  @override
  ConsumerState<WebFinalizeTripDialog> createState() => _WebFinalizeTripDialogState();
}

class _WebFinalizeTripDialogState extends ConsumerState<WebFinalizeTripDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _kmCtrl;
  late final TextEditingController _osCtrl;
  late final TextEditingController _guideCtrl;
  late final TextEditingController _containerCtrl;
  late final TextEditingController _valueCtrl;
  late final TextEditingController _extraCtrl;
  late final TextEditingController _sobreEstadiaCtrl;
  late final TextEditingController _notesCtrl;

  late DateTime _startDate;
  late DateTime _endDate;
  late String _billingType;
  String? _selectedPlate;
  bool _isFetchingGps = false;
  bool _isSubmitting = false;
  String? _gpsInfoMessage;
  bool _gpsInfoIsError = false;

  bool get _hasRelay =>
      widget.trip.tramosRelevo != null && widget.trip.tramosRelevo!.isNotEmpty;

  bool get _isLockedTrip =>
      widget.trip.isBloqueadoPorLiquidacion ||
      widget.trip.status == 'Finalizado' ||
      widget.trip.status == 'Cancelado';

  UserModel? get _assignedDriver =>
      widget.drivers.where((d) => d.uid == widget.trip.idChofer).firstOrNull;

  @override
  void initState() {
    super.initState();
    final t = widget.trip;
    _startDate = t.startDate;
    final now = DateTime.now();
    _endDate = t.endDate ?? (now.isAfter(_startDate) ? now : _startDate);
    _billingType = TripModel.billingTypesValidos.contains(t.billingType)
        ? t.billingType
        : TripModel.billingTypeOs;

    final matchedVeh = TmsBackbone.findVehicle(t.vehicleId, widget.vehicles);
    _selectedPlate = matchedVeh?.patente ??
        (t.vehicleId != null && t.vehicleId!.trim().isNotEmpty ? t.vehicleId!.trim().toUpperCase() : null);

    _kmCtrl = TextEditingController(
      text: (t.totalKm != null && t.totalKm! > 0) ? t.totalKm!.toStringAsFixed(1) : '',
    );
    _osCtrl = TextEditingController(text: t.osNumber ?? '');
    _guideCtrl = TextEditingController(text: t.guideNumber ?? '');
    _containerCtrl = TextEditingController(text: t.containerNumber ?? '');
    _valueCtrl = TextEditingController(
      text: t.effectiveTarifaFlete > 0 ? t.effectiveTarifaFlete.round().toString() : '',
    );
    _extraCtrl = TextEditingController(
      text: (t.extraCostos != null && t.extraCostos! > 0) ? t.extraCostos!.round().toString() : '',
    );
    _sobreEstadiaCtrl = TextEditingController(
      text: (t.sobreEstadia != null && t.sobreEstadia! > 0)
          ? t.sobreEstadia!.round().toString()
          : '',
    );
    _notesCtrl = TextEditingController(text: t.comments);
  }

  @override
  void dispose() {
    _kmCtrl.dispose();
    _osCtrl.dispose();
    _guideCtrl.dispose();
    _containerCtrl.dispose();
    _valueCtrl.dispose();
    _extraCtrl.dispose();
    _sobreEstadiaCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDateTime({required bool isStart}) async {
    final initial = isStart ? _startDate : _endDate;
    final date = await showHeirlogDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (time == null || !mounted) return;
    setState(() {
      final picked = DateTime(date.year, date.month, date.day, time.hour, time.minute);
      if (isStart) {
        _startDate = picked;
      } else {
        _endDate = picked;
      }
      _gpsInfoMessage = null;
    });
  }

  Future<void> _fetchKmFromModoGps() async {
    if (_isFetchingGps || _isSubmitting) return;
    final plate = (_selectedPlate ?? widget.trip.vehicleId ?? '').trim();
    if (plate.isEmpty) {
      setState(() {
        _gpsInfoMessage = 'El viaje no tiene patente asignada para consultar ModoGPS.';
        _gpsInfoIsError = true;
      });
      return;
    }

    final gpsStart = (_hasRelay && widget.trip.relevoInicioAt != null)
        ? widget.trip.relevoInicioAt!
        : _startDate;
    final windowEval = GpsTelemetryWindowGuard.evaluate(
      startDate: gpsStart,
      endDate: _endDate,
    );
    if (!windowEval.canQueryGps) {
      setState(() {
        _gpsInfoMessage = windowEval.warningMessage;
        _gpsInfoIsError = true;
      });
      return;
    }

    setState(() {
      _isFetchingGps = true;
      _gpsInfoMessage = null;
      _gpsInfoIsError = false;
    });

    try {
      final result = await ref.read(modoGpsServiceProvider).fetchTripInterval(
            plate: plate,
            startTime: gpsStart,
            endTime: _endDate,
            idEmpresa: widget.trip.idEmpresa,
          );
      if (!mounted) return;
      if (result == null || result.totalDistanceKm <= 0) {
        setState(() {
          _gpsInfoMessage = 'ModoGPS no reportó recorrido para $plate en el intervalo indicado.';
          _gpsInfoIsError = true;
        });
      } else {
        setState(() {
          _kmCtrl.text = result.totalDistanceKm.toStringAsFixed(1);
          _gpsInfoMessage =
              '✓ Sugerencia ModoGPS ($plate): ${result.totalDistanceKm.toStringAsFixed(1)} km '
              '(${DateFormat('dd/MM HH:mm').format(gpsStart)} → ${DateFormat('dd/MM HH:mm').format(_endDate)}).';
          _gpsInfoIsError = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _gpsInfoMessage = 'Error consultando ModoGPS: $e';
        _gpsInfoIsError = true;
      });
    } finally {
      if (mounted) setState(() => _isFetchingGps = false);
    }
  }

  ({String tipo, double? porcentaje, double monto}) _previewCommission({
    required double tarifa,
    required double extra,
    required double sobreEstadia,
  }) {
    final trip = widget.trip;
    final driver = _assignedDriver;
    final safeConfig = widget.config ?? CompanyConfigModel(idEmpresa: trip.idEmpresa);
    final bool isFixedTramo =
        trip.comisionTipoAplicado == 'fijo_tramo' && (trip.comisionMontoCalculado ?? 0) > 0;
    final double? fixedTramoAmount = isFixedTramo ? trip.comisionMontoCalculado : null;

    final previewTrip = trip.copyWith(
      status: 'Finalizado',
      value: tarifa,
      tarifaFlete: tarifa,
      extraCostos: extra,
      sobreEstadia: sobreEstadia,
      // Limpiar snapshot previo cuando es porcentual para que recalcule sobre los valores editados
      comisionMontoCalculado: isFixedTramo ? fixedTramoAmount : null,
    );

    if (isFixedTramo) {
      return (tipo: 'fijo_tramo', porcentaje: null, monto: fixedTramoAmount!);
    }
    if (driver?.tipoComision == 'sin_comision' || trip.comisionTipoAplicado == 'sin_comision') {
      return (tipo: 'sin_comision', porcentaje: 0.0, monto: 0.0);
    }
    if (driver?.tipoComision == 'porcentaje_personalizado' &&
        driver?.porcentajeComisionPersonalizado != null) {
      final p = driver!.porcentajeComisionPersonalizado!;
      final monto = double.parse(((tarifa + extra + sobreEstadia) * (p / 100.0)).toStringAsFixed(0));
      return (tipo: 'porcentaje_conductor', porcentaje: p, monto: monto);
    }
    final pct = safeConfig.porcentajeComision;
    final monto = ChileanFinancialCalculator.resolveTripCommission(
      trip: previewTrip,
      config: safeConfig,
      driver: driver,
      includeUnfinishedPreview: true,
    );
    return (tipo: 'porcentaje_empresa', porcentaje: pct, monto: monto);
  }

  Future<void> _submit() async {
    if (_isSubmitting || _isLockedTrip) return;
    if (!_formKey.currentState!.validate()) return;

    if (_endDate.isBefore(_startDate)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('La fecha/hora de término no puede ser anterior al inicio del viaje.'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    final rawCont = _containerCtrl.text.trim();
    if (rawCont.isNotEmpty) {
      final isoErr = ContainerValidator.validate(rawCont);
      if (isoErr != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Contenedor ISO 6346 inválido: $isoErr'),
            backgroundColor: Colors.redAccent,
          ),
        );
        return;
      }
    }

    final parsedKm = _kmCtrl.text.trim().isEmpty
        ? 0.0
        : (NumberUtils.parseClDecimal(_kmCtrl.text) ?? -1.0);
    if (parsedKm < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Ingresa un kilometraje válido mayor o igual a 0.'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    final parsedValue = _valueCtrl.text.trim().isEmpty
        ? widget.trip.effectiveTarifaFlete
        : (NumberUtils.parseClpInt(_valueCtrl.text)?.toDouble() ?? -1.0);
    if (parsedValue < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Ingresa una tarifa neta válida mayor o igual a \$0.'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    final parsedExtra = _extraCtrl.text.trim().isEmpty
        ? 0.0
        : (NumberUtils.parseClpInt(_extraCtrl.text)?.toDouble() ?? 0.0);
    final parsedEstadia = _sobreEstadiaCtrl.text.trim().isEmpty
        ? 0.0
        : (NumberUtils.parseClpInt(_sobreEstadiaCtrl.text)?.toDouble() ?? 0.0);

    final com = _previewCommission(
      tarifa: parsedValue,
      extra: parsedExtra,
      sobreEstadia: parsedEstadia,
    );

    final adminUser = ref.read(currentUserProfileProvider).value;
    if (adminUser == null || adminUser.uid.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Sesión de administrador no disponible. Recarga la página.'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    setState(() => _isSubmitting = true);
    try {
      await ref.read(tripRepositoryProvider).endTripWithGuide(
            widget.trip.id,
            _guideCtrl.text.trim().isNotEmpty ? _guideCtrl.text.trim() : null,
            totalKm: _hasRelay ? null : parsedKm,
            kmTramoB: _hasRelay ? parsedKm : null,
            containerNumber: rawCont.isNotEmpty ? ContainerValidator.clean(rawCont) : null,
            osNumber: _osCtrl.text.trim(),
            billingType: _billingType,
            startDate: widget.trip.status == 'Programado' ? _startDate : null,
            endDate: _endDate,
            value: parsedValue,
            extraCostos: parsedExtra,
            sobreEstadia: parsedEstadia,
            comments: _notesCtrl.text.trim(),
            comisionTipoAplicado: com.tipo,
            comisionPorcentajeAplicado: com.porcentaje,
            comisionMontoCalculado: com.monto,
            vehicleId: _selectedPlate ?? widget.trip.vehicleId,
            isAdminOverride: true,
            cerradoDesdeWeb: true,
            cerradoPorAdminUid: adminUser.uid,
            allowFromProgramado: widget.allowFromProgramado,
          );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => _isSubmitting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('No se pudo finalizar el viaje: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final driver = _assignedDriver;
    final isPassive = driver?.isChoferPasivo ?? false;
    final dtFmt = DateFormat('dd/MM/yyyy · HH:mm');
    final gpsStart = (_hasRelay && widget.trip.relevoInicioAt != null)
        ? widget.trip.relevoInicioAt!
        : _startDate;
    final windowEval = GpsTelemetryWindowGuard.evaluate(
      startDate: gpsStart,
      endDate: _endDate,
    );

    final previewTarifa = NumberUtils.parseClpInt(_valueCtrl.text)?.toDouble() ??
        widget.trip.effectiveTarifaFlete;
    final previewExtra = NumberUtils.parseClpInt(_extraCtrl.text)?.toDouble() ?? 0.0;
    final previewEstadia = NumberUtils.parseClpInt(_sobreEstadiaCtrl.text)?.toDouble() ?? 0.0;
    final totalNeto = previewTarifa + previewExtra + previewEstadia;
    final comPreview = _previewCommission(
      tarifa: previewTarifa,
      extra: previewExtra,
      sobreEstadia: previewEstadia,
    );

    final rawCont = _containerCtrl.text.trim();
    final contErr = rawCont.isNotEmpty ? ContainerValidator.validate(rawCont) : null;
    final contHelper = (rawCont.isNotEmpty && contErr == null)
        ? '✓ ISO 6346: ${ContainerValidator.format(rawCont)}'
        : null;

    return Dialog(
      backgroundColor: p.bgSurface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: Container(
        width: adminResponsiveDialogWidth(context, 620),
        constraints: const BoxConstraints(maxHeight: 820),
        padding: const EdgeInsets.all(24),
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Header ──
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF059669).withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(Icons.task_alt_rounded, color: Color(0xFF059669), size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Finalizar Viaje desde Web',
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          widget.trip.displayRoute3Steps,
                          style: TextStyle(color: p.textSecondary, fontSize: 12),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: _isSubmitting ? null : () => Navigator.pop(context, false),
                    icon: const Icon(Icons.close, color: Colors.grey),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              // ── Context chips ──
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _chip(
                    icon: Icons.person_outline,
                    label: driver?.nombre ?? 'Conductor',
                    color: p.textPrimary,
                    bg: p.bgSurfaceElevated,
                  ),
                  _chip(
                    icon: isPassive ? Icons.desktop_windows_outlined : Icons.smartphone_outlined,
                    label: isPassive ? 'SOLO WEB' : 'APP MÓVIL',
                    color: isPassive ? const Color(0xFF8B5CF6) : const Color(0xFF10B981),
                    bg: (isPassive ? const Color(0xFF8B5CF6) : const Color(0xFF10B981))
                        .withValues(alpha: 0.14),
                  ),
                  if (_selectedPlate != null)
                    _chip(
                      icon: Icons.local_shipping_outlined,
                      label: _selectedPlate!,
                      color: p.infoText,
                      bg: p.infoSoft,
                    ),
                  _chip(
                    icon: Icons.flag_outlined,
                    label: 'Estado: ${widget.trip.status}',
                    color: p.accentText,
                    bg: p.accentSoft,
                  ),
                ],
              ),

              if (_isLockedTrip) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: p.dangerSoft,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: p.dangerText.withValues(alpha: 0.4)),
                  ),
                  child: Text(
                    'Este viaje está en estado "${widget.trip.status}" y no puede volver a cerrarse.',
                    style: TextStyle(color: p.dangerText, fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
              ],

              if (_hasRelay) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: p.accentSoft,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: p.accentText.withValues(alpha: 0.35)),
                  ),
                  child: Text(
                    'Viaje con relevo activo: los kilómetros ingresados se imputarán al Tramo B '
                    '(${widget.trip.relevoInicioAt != null ? 'desde ${dtFmt.format(widget.trip.relevoInicioAt!)}' : 'segundo tracto'}) '
                    'y el odómetro del Tracto B sumará únicamente kmTramoB.',
                    style: TextStyle(color: p.accentText, fontSize: 11.5, fontWeight: FontWeight.w600),
                  ),
                ),
              ],

              const SizedBox(height: 14),
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // ── Fechas Inicio / Término ──
                      Row(
                        children: [
                          Expanded(
                            child: InkWell(
                              onTap: (widget.trip.status == 'Programado' && !_isSubmitting)
                                  ? () => _pickDateTime(isStart: true)
                                  : null,
                              borderRadius: BorderRadius.circular(10),
                              child: InputDecorator(
                                decoration: _deco(
                                  context,
                                  widget.trip.status == 'Programado'
                                      ? 'Inicio Viaje (editable)'
                                      : 'Inicio Viaje',
                                  icon: Icons.play_arrow_outlined,
                                ),
                                child: Text(
                                  dtFmt.format(_startDate),
                                  style: TextStyle(
                                    color: p.textPrimary,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: InkWell(
                              onTap: _isSubmitting ? null : () => _pickDateTime(isStart: false),
                              borderRadius: BorderRadius.circular(10),
                              child: InputDecorator(
                                decoration: _deco(
                                  context,
                                  'Fecha y Hora de Término *',
                                  icon: Icons.event_available_outlined,
                                ),
                                child: Text(
                                  dtFmt.format(_endDate),
                                  style: TextStyle(
                                    color: _endDate.isBefore(_startDate)
                                        ? p.dangerText
                                        : p.textPrimary,
                                    fontSize: 13,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),

                      // ── Kilometraje + Botón ModoGPS acotado ──
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: _kmCtrl,
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              inputFormatters: [DecimalTextInputFormatter()],
                              style: TextStyle(color: p.textPrimary, fontSize: 14),
                              decoration: _deco(
                                context,
                                _hasRelay ? 'KM Tramo B (Relevo) *' : 'Kilómetros Recorridos *',
                                icon: Icons.speed_outlined,
                              ),
                              validator: (v) {
                                final raw = v?.trim() ?? '';
                                if (raw.isEmpty) return 'Ingresa KM (puede ser 0)';
                                final parsed = NumberUtils.parseClDecimal(raw);
                                if (parsed == null || parsed < 0) return 'KM inválido';
                                return null;
                              },
                            ),
                          ),
                          const SizedBox(width: 10),
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Tooltip(
                              message: windowEval.canQueryGps
                                  ? 'Consultar distancia GPS en el intervalo acotado'
                                  : (windowEval.warningMessage ?? 'Intervalo GPS inválido'),
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: p.infoText,
                                  side: BorderSide(color: p.infoText.withValues(alpha: 0.45)),
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 15),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                onPressed: (_isFetchingGps || _isSubmitting || !windowEval.canQueryGps)
                                    ? null
                                    : _fetchKmFromModoGps,
                                icon: _isFetchingGps
                                    ? const SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      )
                                    : const Icon(Icons.satellite_alt_outlined, size: 16),
                                label: Text(
                                  _isFetchingGps ? 'Consultando...' : 'Traer KM ModoGPS',
                                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (!windowEval.canQueryGps && windowEval.warningMessage != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          '⚠ ${windowEval.warningMessage!}',
                          style: const TextStyle(color: Colors.amber, fontSize: 11.5),
                        ),
                      ],
                      if (_gpsInfoMessage != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          _gpsInfoMessage!,
                          style: TextStyle(
                            color: _gpsInfoIsError ? Colors.orangeAccent : p.successText,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],

                      const SizedBox(height: 12),
                      // ── Documentos: OS, Facturación, Guía, Contenedor ──
                      Row(
                        children: [
                          Expanded(
                            flex: 3,
                            child: TextFormField(
                              controller: _osCtrl,
                              textCapitalization: TextCapitalization.characters,
                              style: TextStyle(color: p.textPrimary, fontSize: 13.5),
                              decoration: _deco(
                                context,
                                'N° OS (Medlog / Ziyu)',
                                hint: 'Ej: OS-998877',
                                icon: Icons.tag_rounded,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            flex: 2,
                            child: DropdownButtonFormField<String>(
                              initialValue: _billingType,
                              dropdownColor: p.bgSurface,
                              style: TextStyle(color: p.textPrimary, fontSize: 13.5),
                              decoration: _deco(context, 'Facturación'),
                              items: const [
                                DropdownMenuItem(value: TripModel.billingTypeOs, child: Text('OS (Ziyu)')),
                                DropdownMenuItem(value: TripModel.billingTypeOt, child: Text('OT')),
                                DropdownMenuItem(value: TripModel.billingTypeDirecto, child: Text('Directo')),
                              ],
                              onChanged: (v) {
                                if (v != null) setState(() => _billingType = v);
                              },
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: _guideCtrl,
                              style: TextStyle(color: p.textPrimary, fontSize: 13.5),
                              decoration: _deco(
                                context,
                                'N° Guía de Despacho',
                                icon: Icons.receipt_outlined,
                              ),
                            ),
                          ),
                          if (widget.trip.tipoOperacion != 'carga_general') ...[
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextFormField(
                                controller: _containerCtrl,
                                textCapitalization: TextCapitalization.characters,
                                style: TextStyle(color: p.textPrimary, fontSize: 13.5),
                                decoration: _deco(
                                  context,
                                  'Contenedor ISO 6346',
                                  hint: 'MSMU3836691',
                                  icon: Icons.inventory_2_outlined,
                                ).copyWith(
                                  errorText: contErr,
                                  helperText: contHelper,
                                  helperStyle: const TextStyle(color: Color(0xFF059669), fontSize: 10.5),
                                ),
                                onChanged: (_) => setState(() {}),
                              ),
                            ),
                          ],
                        ],
                      ),

                      const SizedBox(height: 12),
                      // ── Comercial: Tarifa, Extras, Sobreestadía ──
                      Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: _valueCtrl,
                              keyboardType: TextInputType.number,
                              inputFormatters: [DecimalTextInputFormatter()],
                              style: TextStyle(color: p.textPrimary, fontSize: 13.5),
                              decoration: _deco(context, 'Tarifa Flete Neto (\$)'),
                              onChanged: (_) => setState(() {}),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextFormField(
                              controller: _extraCtrl,
                              keyboardType: TextInputType.number,
                              inputFormatters: [DecimalTextInputFormatter()],
                              style: TextStyle(color: p.textPrimary, fontSize: 13.5),
                              decoration: _deco(context, 'Extra Costos (\$)'),
                              onChanged: (_) => setState(() {}),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextFormField(
                              controller: _sobreEstadiaCtrl,
                              keyboardType: TextInputType.number,
                              inputFormatters: [DecimalTextInputFormatter()],
                              style: TextStyle(color: p.textPrimary, fontSize: 13.5),
                              decoration: _deco(context, 'Sobreestadía (\$)'),
                              onChanged: (_) => setState(() {}),
                            ),
                          ),
                        ],
                      ),

                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _notesCtrl,
                        maxLines: 2,
                        style: TextStyle(color: p.textPrimary, fontSize: 13),
                        decoration: _deco(
                          context,
                          'Notas / Observaciones de cierre (opcional)',
                          icon: Icons.notes_outlined,
                        ),
                      ),

                      const SizedBox(height: 14),
                      // ── Resumen Financiero y Comisión ──
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: p.bgSurfaceElevated,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: p.borderSubtle),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Total Facturable Neto',
                                  style: TextStyle(color: p.textMuted, fontSize: 11),
                                ),
                                Text(
                                  NumberUtils.formatClp(totalNeto),
                                  style: TextStyle(
                                    color: p.textPrimary,
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text(
                                  'Comisión (${comPreview.tipo}${comPreview.porcentaje != null ? ' · ${comPreview.porcentaje!.toStringAsFixed(0)}%' : ''})',
                                  style: TextStyle(color: p.textMuted, fontSize: 11),
                                ),
                                Text(
                                  NumberUtils.formatClp(comPreview.monto),
                                  style: TextStyle(
                                    color: p.successText,
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _isSubmitting ? null : () => Navigator.pop(context, false),
                    child: const Text('Cancelar'),
                  ),
                  const SizedBox(width: 10),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF059669),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    onPressed: (_isSubmitting || _isLockedTrip || contErr != null) ? null : _submit,
                    icon: _isSubmitting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.check_circle_outline_rounded, size: 18),
                    label: Text(
                      _isSubmitting ? 'Finalizando...' : 'Confirmar Cierre Web',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip({
    required IconData icon,
    required String label,
    required Color color,
    required Color bg,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(6)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Text(label, style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }

  InputDecoration _deco(BuildContext context, String label, {String? hint, IconData? icon}) {
    final p = context.palette;
    return InputDecoration(
      labelText: label,
      hintText: hint,
      labelStyle: TextStyle(color: p.textSecondary, fontSize: 12),
      prefixIcon: icon != null ? Icon(icon, size: 17, color: p.textMuted) : null,
      filled: true,
      fillColor: p.bgSurfaceElevated,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: p.borderSubtle),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: p.borderSubtle),
      ),
    );
  }
}

