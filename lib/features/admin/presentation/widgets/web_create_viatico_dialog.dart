import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import '../../../../core/models/payment_record.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/chilean_holidays.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../../core/widgets/heirlog_date_picker.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/viatico_model.dart';
import '../../data/repositories/admin_repository.dart';
import '../../domain/models/company_config_model.dart';
import '../../domain/services/payment_duplicate_checker.dart';
import '../providers/admin_provider.dart';
import 'admin_responsive_header.dart';
import 'registrar_pago_modal.dart';

/// Diálogo modular para crear rendiciones de viáticos 100% desde Web (`ARQ-008`, `ARQ-015` Boy Scout).
/// Soporta choferes pasivos (`SOLO WEB`) y con APK (`APP MÓVIL`), reutiliza `getTripsForViatico`
/// y `TmsBackbone.calculateTripsViaticos` sin desfase `±1 día`, bloquea traslapes y `$0`,
/// y permite registrar como `Pendiente` o `Pagado` congelando `montoTotal`, `diasPagados`, `tripIds`
/// y `fechaPago` (`Timestamp`) para cuadratura exacta en `RemuneracionesView`.
class WebCreateViaticoDialog extends ConsumerStatefulWidget {
  final List<UserModel> drivers;
  final List<ViaticoModel> existingViaticos;
  final CompanyConfigModel? config;
  final String? initialDriverId;

  const WebCreateViaticoDialog({
    super.key,
    required this.drivers,
    required this.existingViaticos,
    this.config,
    this.initialDriverId,
  });

  /// Abre el diálogo y retorna el [ViaticoModel] creado si se confirmó con éxito.
  static Future<ViaticoModel?> show({
    required BuildContext context,
    required List<UserModel> drivers,
    required List<ViaticoModel> existingViaticos,
    CompanyConfigModel? config,
    String? initialDriverId,
  }) {
    return showDialog<ViaticoModel>(
      context: context,
      barrierDismissible: false,
      builder: (_) => WebCreateViaticoDialog(
        drivers: drivers,
        existingViaticos: existingViaticos,
        config: config,
        initialDriverId: initialDriverId,
      ),
    );
  }

  @override
  ConsumerState<WebCreateViaticoDialog> createState() => _WebCreateViaticoDialogState();
}

class _WebCreateViaticoDialogState extends ConsumerState<WebCreateViaticoDialog> {
  final _formKey = GlobalKey<FormState>();
  final _manualAmountCtrl = TextEditingController();
  final _motivoAjusteCtrl = TextEditingController();

  late List<UserModel> _sortedDrivers;
  String? _selectedDriverId;
  late DateTime _startDate;
  late DateTime _endDate;
  late DateTime _fechaPago;

  bool _marcarPagado = true;
  bool _usarAjusteManual = false;
  bool _isLoadingTrips = false;
  bool _isSubmitting = false;
  String? _tripsError;
  List<TripModel> _previewTrips = const [];
  int _loadVersion = 0;
  String? _pendingDocId;

  UserModel? get _selectedDriver =>
      _sortedDrivers.where((d) => d.uid == _selectedDriverId).firstOrNull;

  @override
  void initState() {
    super.initState();
    _sortedDrivers = List<UserModel>.from(widget.drivers)
      ..sort((a, b) {
        if (a.isActiveAccount != b.isActiveAccount) {
          return a.isActiveAccount ? -1 : 1;
        }
        if (a.isChoferPasivo != b.isChoferPasivo) {
          return a.isChoferPasivo ? -1 : 1;
        }
        return a.nombre.toLowerCase().compareTo(b.nombre.toLowerCase());
      });

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    _endDate = today;
    _startDate = DateTime(today.year, today.month, today.day - 6);
    _fechaPago = today;

    if (widget.initialDriverId != null &&
        _sortedDrivers.any((d) => d.uid == widget.initialDriverId)) {
      _selectedDriverId = widget.initialDriverId;
    } else if (_sortedDrivers.isNotEmpty) {
      _selectedDriverId = _sortedDrivers.first.uid;
    }

    if (_selectedDriverId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadPreviewTrips();
      });
    }
  }

  @override
  void dispose() {
    _manualAmountCtrl.dispose();
    _motivoAjusteCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPreviewTrips() async {
    final driverId = _selectedDriverId;
    final profile = ref.read(currentUserProfileProvider).value;
    final idEmpresa = (profile?.idEmpresa ?? widget.config?.idEmpresa ?? '').trim();
    if (driverId == null || driverId.isEmpty || idEmpresa.isEmpty) {
      setState(() {
        _previewTrips = const [];
        _isLoadingTrips = false;
        _tripsError = null;
      });
      return;
    }
    if (_endDate.isBefore(_startDate)) {
      setState(() {
        _previewTrips = const [];
        _isLoadingTrips = false;
        _tripsError = null;
      });
      return;
    }

    final reqVersion = ++_loadVersion;
    setState(() {
      _isLoadingTrips = true;
      _tripsError = null;
    });

    try {
      final trips = await ref.read(adminRepositoryProvider).getTripsForViatico(
            idEmpresa,
            driverId,
            _startDate,
            _endDate,
          );
      if (!mounted || reqVersion != _loadVersion) return;
      setState(() {
        _previewTrips = trips;
        _isLoadingTrips = false;
      });
    } catch (e) {
      if (!mounted || reqVersion != _loadVersion) return;
      setState(() {
        _previewTrips = const [];
        _isLoadingTrips = false;
        _tripsError = 'Error consultando viajes del período: $e';
      });
    }
  }

  Future<void> _pickDate({required String target}) async {
    final initial = switch (target) {
      'start' => _startDate,
      'end' => _endDate,
      _ => _fechaPago,
    };
    final picked = await showHeirlogDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (picked == null || !mounted) return;
    final clean = DateTime(picked.year, picked.month, picked.day);
    setState(() {
      if (target == 'start') {
        _startDate = clean;
      } else if (target == 'end') {
        _endDate = clean;
      } else {
        _fechaPago = clean;
      }
    });
    if (target == 'start' || target == 'end') {
      await _loadPreviewTrips();
    }
  }

  Future<void> _submit({
    required double suggestedAmount,
    required ViaticoModel? overlap,
  }) async {
    if (_isSubmitting) return;
    if (!_formKey.currentState!.validate()) return;

    final driver = _selectedDriver;
    if (driver == null) {
      _showError('Selecciona un conductor.');
      return;
    }
    if (_endDate.isBefore(_startDate)) {
      _showError('La fecha de término no puede ser anterior a la fecha de inicio.');
      return;
    }
    if (overlap != null) {
      _showError('El período se traslapa con un comprobante ${overlap.estado} ya registrado.');
      return;
    }

    final profile = ref.read(currentUserProfileProvider).value;
    final idEmpresa = (profile?.idEmpresa ?? widget.config?.idEmpresa ?? '').trim();
    final adminUid = (profile?.uid ?? '').trim();
    if (idEmpresa.isEmpty || adminUid.isEmpty) {
      _showError('Sesión de administrador no disponible. Recarga la página.');
      return;
    }

    double? manualOverride;
    String? motivoAjuste;
    if (_usarAjusteManual) {
      final parsed = NumberUtils.parseClpInt(_manualAmountCtrl.text)?.toDouble() ?? 0.0;
      if (parsed <= 0) {
        _showError('El monto manual debe ser mayor a \$0.');
        return;
      }
      manualOverride = parsed;
      motivoAjuste = _motivoAjusteCtrl.text.trim();
      if ((parsed - suggestedAmount).abs() >= 1.0 && motivoAjuste.length < 5) {
        _showError('Ingresa un motivo justificado de al menos 5 caracteres para el ajuste manual.');
        return;
      }
    } else if (suggestedAmount <= 0) {
      _showError(
        'No se puede registrar un viático por \$0. Selecciona un rango con viajes realizados o activa un ajuste manual justificado.',
      );
      return;
    }

    final double amountForPayment = manualOverride ?? suggestedAmount;
    PaymentRecord? structuredPayment;
    DateTime? effectiveFechaPago = _marcarPagado ? _fechaPago : null;

    if (_marcarPagado) {
      final dtFmt = DateFormat('dd/MM/yyyy');
      final store = ref.read(adminSessionStoreProvider);
      final pagoResult = await RegistrarPagoModal.show(
        context: context,
        title: 'Completar Pago de Viático Web',
        subtitle:
            'Período ${dtFmt.format(_startDate)} al ${dtFmt.format(_endDate)} · ${driver.nombre}',
        beneficiaryLabel: driver.nombre,
        beneficiaryBadge: driver.operationalRoleBadgeLabel,
        amount: amountForPayment,
        initialDate: _fechaPago,
        actorUid: adminUid,
        onCheckDuplicate: (banco, numeroOp) async => PaymentDuplicateChecker.findDuplicates(
          idEmpresa: idEmpresa,
          bancoOrigen: banco,
          numeroOperacion: numeroOp,
          viaticos: store.cachedSessionViaticos,
          expenses: store.cachedSessionExpenses,
          liquidaciones: store.cachedSessionLiquidaciones,
          cuentasPorPagar: store.cachedSessionCuentasPorPagar,
        ),
      );
      if (!mounted || pagoResult == null) return;
      structuredPayment = pagoResult.payment;
      effectiveFechaPago = pagoResult.payment.fechaPago ?? _fechaPago;
    }

    setState(() {
      _isSubmitting = true;
      _pendingDocId ??=
          'VIAT-WEB-${DateTime.now().millisecondsSinceEpoch}-${const Uuid().v4().substring(0, 6)}';
    });

    try {
      final created = await ref.read(adminRepositoryProvider).createViatico(
            idEmpresa: idEmpresa,
            idChofer: driver.uid,
            startDate: _startDate,
            endDate: _endDate,
            adminUid: adminUid,
            adminNombre: profile?.nombre,
            marcarPagado: _marcarPagado,
            fechaPago: effectiveFechaPago,
            montoManualOverride: manualOverride,
            motivoAjuste: motivoAjuste,
            configOverride: widget.config,
            customDocId: _pendingDocId,
            payment: structuredPayment,
          );
      if (!mounted) return;
      _pendingDocId = null;
      Navigator.pop(context, created);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSubmitting = false);
      _showError('No se pudo registrar el viático: $e');
    }
  }

  void _showError(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: Colors.redAccent,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final dtFmt = DateFormat('dd/MM/yyyy');
    final driver = _selectedDriver;
    final profile = ref.watch(currentUserProfileProvider).value;
    final effectiveConfig = widget.config ??
        CompanyConfigModel(idEmpresa: profile?.idEmpresa ?? '');

    final isRangeInvalid = _endDate.isBefore(_startDate);
    final calendarDays = ChileanHolidays.calendarDaysCountInclusive(_startDate, _endDate);

    final realizedTrips = _previewTrips.where((t) => t.isRealizadoOperativo).toList();
    final calc = driver != null
        ? TmsBackbone.calculateTripsViaticos(
            trips: realizedTrips,
            driver: driver,
            config: effectiveConfig,
          )
        : (total: 0.0, perTrip: <String, double>{});
    final suggestedAmount = calc.total.round().toDouble();
    final diasOperativos = realizedTrips
        .map((t) => ChileanHolidays.dateKey(t.startDate))
        .toSet()
        .length;
    final tripIds = realizedTrips.map((t) => t.id).toSet().toList();

    final driverViaticos = driver == null
        ? const <ViaticoModel>[]
        : widget.existingViaticos.where((v) => v.idChofer == driver.uid).toList();
    final overlap = (!isRangeInvalid && driver != null)
        ? AdminRepository.findOverlappingViatico(
            startDate: _startDate,
            endDate: _endDate,
            existingDriverViaticos: driverViaticos,
            candidateTripIds: tripIds,
          )
        : null;

    final double effectiveAmount = _usarAjusteManual
        ? (NumberUtils.parseClpInt(_manualAmountCtrl.text)?.toDouble() ?? 0.0)
        : suggestedAmount;
    final bool canSubmit = !_isSubmitting &&
        !_isLoadingTrips &&
        driver != null &&
        !isRangeInvalid &&
        overlap == null &&
        effectiveAmount > 0;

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
                      color: const Color(0xFF8B5CF6).withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.receipt_long_rounded,
                      color: Color(0xFF8B5CF6),
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Nuevo Viático (100% Web)',
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Emite y opcionalmente paga viáticos para choferes SOLO WEB o APP MÓVIL.',
                          style: TextStyle(color: p.textSecondary, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: _isSubmitting ? null : () => Navigator.pop(context),
                    icon: const Icon(Icons.close, color: Colors.grey),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // ── Selector de Conductor ──
                      if (_sortedDrivers.isEmpty)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: p.dangerSoft,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: p.dangerText.withValues(alpha: 0.4)),
                          ),
                          child: Text(
                            'No hay conductores registrados en la empresa. Crea un conductor en la pestaña Conductores antes de emitir viáticos.',
                            style: TextStyle(color: p.dangerText, fontSize: 12.5),
                          ),
                        )
                      else
                        DropdownButtonFormField<String>(
                          key: ValueKey('viatico_driver_$_selectedDriverId'),
                          initialValue: _selectedDriverId,
                          isExpanded: true,
                          dropdownColor: p.bgSurfaceElevated,
                          style: TextStyle(color: p.textPrimary, fontSize: 13.5),
                          decoration: _deco(context, 'Conductor *', icon: Icons.person_outline),
                          items: _sortedDrivers.map((d) {
                            return DropdownMenuItem<String>(
                              value: d.uid,
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      '${d.nombre}${d.rut != null && d.rut!.isNotEmpty ? ' (${d.rut})' : ''}',
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  _modeBadge(d.isChoferPasivo),
                                ],
                              ),
                            );
                          }).toList(),
                          onChanged: _isSubmitting
                              ? null
                              : (val) {
                                  if (val == null || val == _selectedDriverId) return;
                                  setState(() {
                                    _selectedDriverId = val;
                                    _pendingDocId = null;
                                  });
                                  _loadPreviewTrips();
                                },
                          validator: (v) =>
                              (v == null || v.isEmpty) ? 'Selecciona un conductor' : null,
                        ),
                      const SizedBox(height: 14),

                      // ── Selector de Rango de Fechas ──
                      Row(
                        children: [
                          Expanded(
                            child: InkWell(
                              onTap: _isSubmitting ? null : () => _pickDate(target: 'start'),
                              borderRadius: BorderRadius.circular(10),
                              child: InputDecorator(
                                decoration: _deco(
                                  context,
                                  'Fecha Inicio *',
                                  icon: Icons.calendar_today_outlined,
                                ),
                                child: Text(
                                  dtFmt.format(_startDate),
                                  style: TextStyle(
                                    color: p.textPrimary,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13.5,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: InkWell(
                              onTap: _isSubmitting ? null : () => _pickDate(target: 'end'),
                              borderRadius: BorderRadius.circular(10),
                              child: InputDecorator(
                                decoration: _deco(
                                  context,
                                  'Fecha Término *',
                                  icon: Icons.event_available_outlined,
                                ),
                                child: Text(
                                  dtFmt.format(_endDate),
                                  style: TextStyle(
                                    color: isRangeInvalid ? p.dangerText : p.textPrimary,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13.5,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        isRangeInvalid
                            ? 'La fecha de término no puede ser anterior a la fecha de inicio.'
                            : 'Rango calendario exacto: $calendarDays día(s) inclusivos · Modo empresa: ${effectiveConfig.tipoViatico == 'POR_VIAJE' ? 'Por Viaje' : 'Por Jornada'} (Umbral largo: ${effectiveConfig.umbralKilometrosViatico.toStringAsFixed(0)} km).',
                        style: TextStyle(
                          color: isRangeInvalid ? p.dangerText : p.textMuted,
                          fontSize: 11.5,
                        ),
                      ),

                      // ── Alerta de traslape bloqueante ──
                      if (overlap != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: p.dangerSoft,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: p.dangerText.withValues(alpha: 0.45)),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.block_rounded, color: p.dangerText, size: 18),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Traslape detectado: el conductor ya tiene un comprobante '
                                  '${overlap.estado.toUpperCase()} del ${dtFmt.format(overlap.fechaInicio)} '
                                  'al ${dtFmt.format(overlap.fechaFin)}. Ajusta el rango para evitar doble pago.',
                                  style: TextStyle(
                                    color: p.dangerText,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],

                      const SizedBox(height: 14),

                      // ── Vista previa automática de viajes realizados ──
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: p.bgSurfaceElevated,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: p.borderSubtle),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Text(
                                    'Viajes Operativos Realizados (${realizedTrips.length})',
                                    style: TextStyle(
                                      color: p.textPrimary,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  '$diasOperativos día(s) con operación',
                                  style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            if (_isLoadingTrips)
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 14),
                                child: Center(
                                  child: SizedBox(
                                    width: 22,
                                    height: 22,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  ),
                                ),
                              )
                            else if (_tripsError != null)
                              Text(
                                _tripsError!,
                                style: TextStyle(color: p.dangerText, fontSize: 12),
                              )
                            else if (realizedTrips.isEmpty)
                              Text(
                                'No se encontraron viajes operativos realizados (Finalizado/Liquidada/Facturada/Pagada) para este conductor en el rango exacto.',
                                style: TextStyle(color: p.textMuted, fontSize: 12),
                              )
                            else
                              ConstrainedBox(
                                constraints: const BoxConstraints(maxHeight: 160),
                                child: ListView.separated(
                                  shrinkWrap: true,
                                  itemCount: realizedTrips.length,
                                  separatorBuilder: (_, _) =>
                                      Divider(color: p.borderSubtle, height: 10),
                                  itemBuilder: (_, idx) {
                                    final t = realizedTrips[idx];
                                    final vTrip = calc.perTrip[t.id] ?? 0.0;
                                    return Row(
                                      children: [
                                        Icon(Icons.local_shipping_outlined,
                                            size: 15, color: p.textMuted),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                '${t.origin} → ${t.destination}',
                                                style: TextStyle(
                                                  color: p.textPrimary,
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                              Text(
                                                '${dtFmt.format(t.startDate)} · ${(t.totalKm ?? 0).toStringAsFixed(1)} km · ${t.status}',
                                                style: TextStyle(
                                                  color: p.textMuted,
                                                  fontSize: 11,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          NumberUtils.formatClp(vTrip),
                                          style: TextStyle(
                                            color: p.successText,
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ],
                                    );
                                  },
                                ),
                              ),
                            const SizedBox(height: 10),
                            Divider(color: p.borderSubtle, height: 1),
                            const SizedBox(height: 10),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Monto sugerido automático',
                                      style: TextStyle(color: p.textSecondary, fontSize: 12),
                                    ),
                                    if (driver != null)
                                      Text(
                                        'Local: ${NumberUtils.formatClp(driver.montoViaticoLocal ?? 6500)} · '
                                        'Largo: ${NumberUtils.formatClp(driver.montoViaticoLargo ?? 10000)}',
                                        style: TextStyle(color: p.textMuted, fontSize: 10.5),
                                      ),
                                  ],
                                ),
                                Text(
                                  NumberUtils.formatClp(suggestedAmount),
                                  style: TextStyle(
                                    color: suggestedAmount > 0 ? p.successText : p.accentText,
                                    fontSize: 18,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),

                      // ── Ajuste manual opcional justificado ──
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: _usarAjusteManual,
                        onChanged: _isSubmitting
                            ? null
                            : (val) {
                                setState(() {
                                  _usarAjusteManual = val ?? false;
                                  if (_usarAjusteManual &&
                                      _manualAmountCtrl.text.trim().isEmpty &&
                                      suggestedAmount > 0) {
                                    _manualAmountCtrl.text = suggestedAmount.round().toString();
                                  }
                                });
                              },
                        title: Text(
                          'Ajustar monto manualmente (con motivo auditado)',
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (_usarAjusteManual) ...[
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              flex: 2,
                              child: TextFormField(
                                controller: _manualAmountCtrl,
                                keyboardType: TextInputType.number,
                                inputFormatters: [DecimalTextInputFormatter()],
                                style: TextStyle(color: p.textPrimary, fontSize: 14),
                                decoration: _deco(
                                  context,
                                  'Monto Viático CLP *',
                                  prefixText: '\$ ',
                                ),
                                onChanged: (_) => setState(() {}),
                                validator: (v) {
                                  if (!_usarAjusteManual) return null;
                                  final parsed = NumberUtils.parseClpInt(v ?? '');
                                  if (parsed == null || parsed <= 0) {
                                    return 'Monto > \$0';
                                  }
                                  return null;
                                },
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              flex: 3,
                              child: TextFormField(
                                controller: _motivoAjusteCtrl,
                                style: TextStyle(color: p.textPrimary, fontSize: 13),
                                decoration: _deco(
                                  context,
                                  'Motivo del ajuste *',
                                  hint: 'Ej: Pernoctación adicional en puerto',
                                ),
                                validator: (v) {
                                  if (!_usarAjusteManual) return null;
                                  final parsed =
                                      NumberUtils.parseClpInt(_manualAmountCtrl.text)?.toDouble() ??
                                          0.0;
                                  if ((parsed - suggestedAmount).abs() >= 1.0 &&
                                      (v == null || v.trim().length < 5)) {
                                    return 'Mínimo 5 caracteres';
                                  }
                                  return null;
                                },
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                      ],

                      // ── Modo: Pendiente vs Registrar y Marcar Pagado ──
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: _marcarPagado
                              ? p.successSoft
                              : p.bgSurfaceElevated,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: _marcarPagado
                                ? p.successText.withValues(alpha: 0.45)
                                : p.borderSubtle,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              value: _marcarPagado,
                              activeThumbColor: p.successText,
                              onChanged: _isSubmitting
                                  ? null
                                  : (val) => setState(() => _marcarPagado = val),
                              title: Text(
                                'Registrar y marcar como PAGADO ahora',
                                style: TextStyle(
                                  color: p.textPrimary,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13.5,
                                ),
                              ),
                              subtitle: Text(
                                _marcarPagado
                                    ? 'Al continuar abrirá RegistrarPagoModal para capturar medio de pago, banco/N° de operación o folio Efectivo VE-AAAA-NNNN.'
                                    : 'Se guardará en estado Pendiente para aprobar/pagar más adelante.',
                                style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                              ),
                            ),
                            if (_marcarPagado) ...[
                              const SizedBox(height: 8),
                              InkWell(
                                onTap: _isSubmitting ? null : () => _pickDate(target: 'pago'),
                                borderRadius: BorderRadius.circular(10),
                                child: InputDecorator(
                                  decoration: _deco(
                                    context,
                                    'Fecha de Pago / Transferencia *',
                                    icon: Icons.payments_outlined,
                                  ),
                                  child: Text(
                                    dtFmt.format(_fechaPago),
                                    style: TextStyle(
                                      color: p.textPrimary,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13.5,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 18),

              // ── Footer Actions ──
              SizedBox(
                width: double.infinity,
                child: Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    TextButton(
                      onPressed: _isSubmitting ? null : () => Navigator.pop(context),
                      child: const Text('Cancelar', style: TextStyle(color: Colors.grey)),
                    ),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _marcarPagado ? const Color(0xFF059669) : Colors.white,
                        foregroundColor: _marcarPagado ? Colors.white : Colors.black,
                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      onPressed: canSubmit
                          ? () => _submit(
                                suggestedAmount: suggestedAmount,
                                overlap: overlap,
                              )
                          : null,
                      icon: _isSubmitting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(
                              _marcarPagado ? Icons.check_circle_outline : Icons.save_outlined,
                              size: 18,
                            ),
                      label: Text(
                        _isSubmitting
                            ? 'Guardando...'
                            : (_marcarPagado
                                ? 'Registrar y Marcar Pagado (${NumberUtils.formatClp(effectiveAmount)})'
                                : 'Guardar como Pendiente (${NumberUtils.formatClp(effectiveAmount)})'),
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _modeBadge(bool isPassive) {
    final color = isPassive ? const Color(0xFF8B5CF6) : const Color(0xFF10B981);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Text(
        isPassive ? 'SOLO WEB' : 'APP MÓVIL',
        style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.bold),
      ),
    );
  }

  InputDecoration _deco(
    BuildContext context,
    String label, {
    String? hint,
    String? prefixText,
    IconData? icon,
  }) {
    final p = context.palette;
    return InputDecoration(
      labelText: label,
      hintText: hint,
      prefixText: prefixText,
      prefixIcon: icon != null ? Icon(icon, size: 17, color: p.textMuted) : null,
      labelStyle: TextStyle(color: p.textSecondary, fontSize: 12.5),
      filled: true,
      fillColor: p.bgSurfaceElevated,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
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

