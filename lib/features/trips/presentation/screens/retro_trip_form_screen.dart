import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../providers/trip_provider.dart';
import '../../domain/models/trip_milestone.dart';
import '../../domain/models/trip_model.dart';
import '../../domain/models/vehicle_model.dart';
import '../../domain/services/fuzzy_search_service.dart';
import '../../domain/services/container_validator.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../../core/widgets/heirlog_date_picker.dart';

/// Pantalla para registrar un viaje que el conductor olvidó ingresar en su momento.
/// No requiere jornada activa y permite seleccionar la fecha manualmente.
class RetroTripFormScreen extends ConsumerStatefulWidget {
  const RetroTripFormScreen({super.key});

  @override
  ConsumerState<RetroTripFormScreen> createState() => _RetroTripFormScreenState();
}

class _RetroTripFormScreenState extends ConsumerState<RetroTripFormScreen> {
  final _formKey = GlobalKey<FormState>();

  final _originCtrl = TextEditingController();
  final _destCtrl = TextEditingController();
  final _containerCtrl = TextEditingController();
  final _guideCtrl = TextEditingController();
  final _clientCtrl = TextEditingController();
  final _mandanteCtrl = TextEditingController();
  final _valueCtrl = TextEditingController();
  final _kmCtrl = TextEditingController();
  final _patenteCtrl = TextEditingController();
  final _motivoCtrl = TextEditingController();

  VehicleModel? _selectedVehicle;
  DateTime _selectedDate = DateTime.now();
  bool _isZiyu = true;
  bool _isLoading = false;
  String? _containerError;

  @override
  void initState() {
    super.initState();
    _containerCtrl.addListener(() {
      final raw = ContainerValidator.clean(_containerCtrl.text);
      if (raw.length == 11) {
        setState(() => _containerError = ContainerValidator.validate(_containerCtrl.text));
      } else if (raw.isEmpty) {
        setState(() => _containerError = null);
      }
    });
  }

  @override
  void dispose() {
    _originCtrl.dispose();
    _destCtrl.dispose();
    _containerCtrl.dispose();
    _guideCtrl.dispose();
    _clientCtrl.dispose();
    _mandanteCtrl.dispose();
    _valueCtrl.dispose();
    _kmCtrl.dispose();
    _patenteCtrl.dispose();
    _motivoCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showHeirlogDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime.now().subtract(const Duration(days: 30)),
      lastDate: DateTime.now(),
    );
    if (!mounted) return;
    if (picked != null) setState(() => _selectedDate = picked);
  }

  VehicleModel? _matchCompanyVehicle(String rawPlate, List<VehicleModel> vehicles) {
    final norm = TmsBackbone.normalizePlate(rawPlate);
    if (norm.isEmpty) return null;
    for (final v in vehicles) {
      if (TmsBackbone.normalizePlate(v.patente) == norm) {
        return v;
      }
    }
    return null;
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;

    final user = ref.read(currentUserProfileProvider).value;
    if (user == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Sin sesión activa.'), backgroundColor: Colors.red),
      );
      return;
    }

    final vehicles = (ref.read(vehiclesProvider).value ?? const <VehicleModel>[])
        .where((v) => v.isTractocamion)
        .toList();
    final matchedVehicle =
        _selectedVehicle ?? _matchCompanyVehicle(_patenteCtrl.text, vehicles);
    if (matchedVehicle == null ||
        TmsBackbone.normalizePlate(matchedVehicle.patente) !=
            TmsBackbone.normalizePlate(_patenteCtrl.text)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Debes seleccionar una patente válida registrada en la flota de tu empresa.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    setState(() => _isLoading = true);

    try {
      final isAdmin = user.rol == 'ADMIN' || user.rol == 'SUPER_ADMIN';
      final value = NumberUtils.parseClpInt(_valueCtrl.text)?.toDouble() ?? 0.0;
      final motivoText = _motivoCtrl.text.trim();
      final comments = motivoText.isNotEmpty
          ? 'Registro retroactivo: $motivoText'
          : 'Registro retroactivo';

      final newTrip = TripModel(
        id: 'RETRO-${DateTime.now().millisecondsSinceEpoch}',
        idEmpresa: user.idEmpresa,
        idChofer: user.uid,
        idJornada: 'RETROACTIVO',
        origin: _originCtrl.text.trim(),
        destination: _destCtrl.text.trim(),
        cargoType: 'completo',
        containerNumber: _containerCtrl.text.trim().isEmpty
            ? null
            : ContainerValidator.format(_containerCtrl.text),
        guideNumber: _guideCtrl.text.trim().isEmpty ? null : _guideCtrl.text.trim(),
        startDate: _selectedDate,
        endDate: _selectedDate,
        status: isAdmin ? 'Finalizado' : 'Pendiente_Aprobacion',
        hitoActual: TripMilestone.finalizado.persistedValue,
        client: _clientCtrl.text.trim(),
        mandante: _mandanteCtrl.text.trim(),
        value: value,
        billingType: _isZiyu ? 'OS' : 'OT',
        totalKm: NumberUtils.parseClDecimal(_kmCtrl.text),
        vehicleId: matchedVehicle.patente.trim().toUpperCase(),
        comments: comments,
        origenRegistro: isAdmin ? 'retro_admin' : 'retro_chofer',
        participantesUids: <String>[user.uid],
        odometerApplied: false,
      );

      await ref.read(tripRepositoryProvider).registerRetroTrip(
            trip: newTrip,
            isAdmin: isAdmin,
            registradoPor: user.uid,
          );

      if (mounted) {
        final colors = context.heirlogColors;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isAdmin
                  ? '✓ Viaje retroactivo registrado y cerrado correctamente'
                  : '✓ Viaje retroactivo enviado para aprobación del administrador',
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
            ),
            backgroundColor: colors.success,
          ),
        );
        context.pop();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString()), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.heirlogColors;
    return Scaffold(
      backgroundColor: colors.scaffoldBg,
      appBar: AppBar(
        title: Text('Viaje Retroactivo', style: TextStyle(fontWeight: FontWeight.bold, color: colors.textPrimary)),
        backgroundColor: colors.cardBg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      body: SafeArea(
        top: false,
        child: Form(
          key: _formKey,
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              20,
              14,
              20,
              MediaQuery.viewPaddingOf(context).bottom + 24,
            ),
            children: [

              // Banner informativo
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: colors.warningSoft,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: colors.warning.withValues(alpha: 0.45)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.history, color: colors.warning, size: 20),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Estás registrando un viaje de una fecha anterior. Selecciona la fecha exacta del servicio.',
                        style: TextStyle(color: colors.warning, fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 22),

              // ── FECHA DEL SERVICIO ──────────────────────────────────────────
              _sectionHeader('Fecha del Servicio', Icons.calendar_today_outlined),
              const SizedBox(height: 12),
              GestureDetector(
                onTap: _pickDate,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                  decoration: BoxDecoration(
                    color: colors.cardBg,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: colors.border),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.event, color: colors.accentDeep, size: 22),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          '${_selectedDate.day.toString().padLeft(2, '0')}/${_selectedDate.month.toString().padLeft(2, '0')}/${_selectedDate.year}',
                          style: TextStyle(color: colors.textPrimary, fontSize: 16, fontWeight: FontWeight.bold),
                        ),
                      ),
                      Icon(Icons.chevron_right, color: colors.textMuted),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 26),

              // ── VEHÍCULO ─────────────────────────────────────────────────────
              _sectionHeader('Vehículo', Icons.local_shipping_outlined),
              const SizedBox(height: 12),
              _buildVehicleSelector(),
              const SizedBox(height: 26),

              // ── TIPO DE SERVICIO ─────────────────────────────────────────────
              _sectionHeader('Tipo de Servicio', Icons.business_center_outlined),
              const SizedBox(height: 12),
              _buildZiyuToggle(),
              const SizedBox(height: 26),

              // ── RUTA ──────────────────────────────────────────────────────────
              _sectionHeader('Ruta', Icons.route_outlined),
              const SizedBox(height: 12),
              _buildFuzzyField(label: 'Origen', controller: _originCtrl, icon: Icons.my_location, isRequired: true),
              const SizedBox(height: 14),
              _buildFuzzyField(label: 'Destino', controller: _destCtrl, icon: Icons.location_on_outlined, isRequired: true),
              const SizedBox(height: 14),
              _buildTextField(
                controller: _kmCtrl,
                label: 'Kilómetros Recorridos',
                icon: Icons.speed_outlined,
                keyboardType: TextInputType.number,
              ),
              const SizedBox(height: 26),

              // ── DOCUMENTACIÓN ─────────────────────────────────────────────────
              _sectionHeader('Documentación', Icons.description_outlined),
              const SizedBox(height: 12),
              _buildContainerField(),
              const SizedBox(height: 14),
              _buildTextField(
                controller: _guideCtrl,
                label: 'Guía de Despacho',
                icon: Icons.receipt_long_outlined,
                keyboardType: TextInputType.number,
              ),
              const SizedBox(height: 26),

              // ── DATOS COMERCIALES ─────────────────────────────────────────────
              _sectionHeader('Datos Comerciales', Icons.attach_money),
              const SizedBox(height: 12),
              _buildFuzzyField(label: 'Cliente', controller: _clientCtrl, icon: Icons.business_outlined, isRequired: true),
              const SizedBox(height: 14),
              _buildFuzzyField(label: 'Mandante', controller: _mandanteCtrl, icon: Icons.account_tree_outlined, isRequired: true, alwaysPinMedlog: true),
              const SizedBox(height: 14),
              _buildValueField(),
              const SizedBox(height: 14),
              Builder(
                builder: (_) {
                  final user = ref.watch(currentUserProfileProvider).value;
                  final isAdmin = user?.rol == 'ADMIN' || user?.rol == 'SUPER_ADMIN';
                  return TextFormField(
                    controller: _motivoCtrl,
                    maxLines: 2,
                    style: TextStyle(color: colors.textPrimary),
                    decoration: InputDecoration(
                      labelText: isAdmin
                          ? 'Observaciones del registro (opcional)'
                          : 'Motivo del registro retroactivo *',
                      hintText: 'Ej: Sin cobertura al terminar el servicio en puerto',
                      filled: true,
                      fillColor: colors.cardBg,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: colors.border),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: colors.border),
                      ),
                      prefixIcon: Icon(Icons.notes_outlined, color: colors.textSecondary),
                    ),
                    validator: isAdmin
                        ? null
                        : (v) => (v == null || v.trim().length < 5)
                            ? 'Indica el motivo del registro retroactivo (mín. 5 caracteres)'
                            : null,
                  );
                },
              ),
              const SizedBox(height: 36),

              // ── BOTÓN GUARDAR ─────────────────────────────────────────────────
              SizedBox(
                height: 56,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: colors.accent,
                    foregroundColor: colors.onAccent,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  onPressed: _isLoading ? null : _submit,
                  icon: _isLoading
                      ? SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2.5, color: colors.onAccent),
                        )
                      : const Icon(Icons.save_rounded, size: 22),
                  label: Text(
                    _isLoading ? 'Guardando...' : 'GUARDAR VIAJE',
                    style: const TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.8,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildVehicleSelector() {
    final colors = context.heirlogColors;
    final vehicles = (ref.watch(vehiclesProvider).value ?? const <VehicleModel>[])
        .where((v) => v.isTractocamion)
        .toList();
    return Autocomplete<String>(
      initialValue: TextEditingValue(text: _patenteCtrl.text),
      optionsBuilder: (TextEditingValue textValue) {
        final query = TmsBackbone.normalizePlate(textValue.text);
        if (query.isEmpty) return vehicles.map((v) => v.patente);
        return vehicles
            .where((v) => TmsBackbone.normalizePlate(v.patente).contains(query))
            .map((v) => v.patente);
      },
      onSelected: (String selection) {
        final matched = _matchCompanyVehicle(selection, vehicles);
        setState(() {
          _selectedVehicle = matched;
          _patenteCtrl.text = matched?.patente ?? selection.trim().toUpperCase();
        });
      },
      fieldViewBuilder: (ctx, ctrl, focusNode, onEditingComplete) {
        if (ctrl.text != _patenteCtrl.text && !focusNode.hasFocus) {
          ctrl.text = _patenteCtrl.text;
        }
        return TextFormField(
          controller: ctrl,
          focusNode: focusNode,
          textCapitalization: TextCapitalization.characters,
          style: TextStyle(color: colors.textPrimary),
          onChanged: (val) {
            final normalized = val.trim().toUpperCase();
            final matched = _matchCompanyVehicle(normalized, vehicles);
            _patenteCtrl.text = matched?.patente ?? normalized;
            if (_selectedVehicle?.id != matched?.id) {
              setState(() => _selectedVehicle = matched);
            }
          },
          onEditingComplete: onEditingComplete,
          decoration: InputDecoration(
            labelText: 'Patente del Camión',
            hintText: 'Selecciona o escribe una patente de la flota',
            filled: true,
            fillColor: colors.cardBg,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: colors.border)),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: colors.border)),
            prefixIcon: Icon(Icons.local_shipping, color: colors.textSecondary),
            suffixIcon: _selectedVehicle != null
                ? Icon(Icons.check_circle, color: colors.success, size: 20)
                : null,
          ),
          validator: (v) {
            if (v == null || v.trim().isEmpty) return 'La patente es obligatoria';
            final matched = _matchCompanyVehicle(v, vehicles);
            if (matched == null) {
              return 'Selecciona una patente válida de la flota de la empresa';
            }
            return null;
          },
        );
      },
    );
  }

  Widget _buildZiyuToggle() {
    final colors = context.heirlogColors;
    final color = _isZiyu ? colors.info : colors.accentDeep;
    return GestureDetector(
      onTap: () => setState(() => _isZiyu = !_isZiyu),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: colors.cardBg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withValues(alpha: 0.5), width: 1.5),
        ),
        child: Row(
          children: [
            Icon(_isZiyu ? Icons.cloud_sync_outlined : Icons.edit_note, color: color, size: 26),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_isZiyu ? 'Viaje Ziyu (OS)' : 'Viaje Manual (OT)',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: colors.textPrimary)),
                  const SizedBox(height: 2),
                  Text(
                    _isZiyu
                        ? 'Aparecerá en la conciliación Ziyu automáticamente'
                        : 'No se espera en Ziyu — registrado como OT manual',
                    style: TextStyle(color: colors.textSecondary, fontSize: 12),
                  ),
                ],
              ),
            ),
            Switch(
              value: _isZiyu,
              onChanged: (val) => setState(() => _isZiyu = val),
              activeThumbColor: colors.info,
              inactiveThumbColor: colors.accent,
              inactiveTrackColor: colors.accentSoft,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFuzzyField({
    required String label,
    required TextEditingController controller,
    required IconData icon,
    required bool isRequired,
    bool alwaysPinMedlog = false,
  }) {
    const medlog = 'MEDLOG TRUCK';
    final colors = context.heirlogColors;
    return Autocomplete<String>(
      optionsBuilder: (TextEditingValue textValue) {
        final query = textValue.text.trim();
        if (alwaysPinMedlog) {
          if (query.isEmpty) return [medlog];
          final results = ref.read(fuzzySearchProvider).search(query);
          final rest = results.where((r) => r != medlog).toList();
          return [medlog, ...rest];
        }
        if (query.isEmpty) return const [];
        return ref.read(fuzzySearchProvider).search(query);
      },
      onSelected: (String selection) { controller.text = selection; },
      fieldViewBuilder: (ctx, innerCtrl, focusNode, onEditingComplete) {
        if (innerCtrl.text != controller.text && !focusNode.hasFocus) {
          innerCtrl.text = controller.text;
        }
        return TextFormField(
          controller: innerCtrl,
          focusNode: focusNode,
          textCapitalization: TextCapitalization.characters,
          style: TextStyle(color: colors.textPrimary),
          onChanged: (val) {
            if (controller.text != val) controller.text = val;
          },
          decoration: InputDecoration(
            labelText: label,
            filled: true,
            fillColor: colors.cardBg,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: colors.border)),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: colors.border)),
            prefixIcon: Icon(icon, color: colors.textSecondary),
          ),
          validator: isRequired ? (v) => (v == null || v.trim().isEmpty) ? 'Campo obligatorio' : null : null,
        );
      },
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    bool isRequired = false,
    TextCapitalization textCap = TextCapitalization.none,
    TextInputType? keyboardType,
  }) {
    final colors = context.heirlogColors;
    return TextFormField(
      controller: controller,
      textCapitalization: textCap,
      keyboardType: keyboardType,
      style: TextStyle(color: colors.textPrimary),
      decoration: InputDecoration(
        labelText: label,
        filled: true,
        fillColor: colors.cardBg,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: colors.border)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: colors.border)),
        prefixIcon: Icon(icon, color: colors.textSecondary),
        helperText: !isRequired ? 'Opcional' : null,
        helperStyle: TextStyle(color: colors.textMuted, fontSize: 11),
      ),
      validator: isRequired ? (v) => (v == null || v.trim().isEmpty) ? 'Campo obligatorio' : null : null,
    );
  }

  Widget _buildValueField() {
    final colors = context.heirlogColors;
    return TextFormField(
      controller: _valueCtrl,
      keyboardType: TextInputType.number,
      style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.w600),
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        _ThousandsSeparatorFormatter(),
      ],
      decoration: InputDecoration(
        labelText: 'Valor del Servicio',
        prefixText: '\$ ',
        hintText: '1.200.000',
        filled: true,
        fillColor: colors.cardBg,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: colors.border)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: colors.border)),
        prefixIcon: Icon(Icons.attach_money, color: colors.textPrimary),
      ),
      validator: (v) => (v == null || v.trim().isEmpty) ? 'El valor es obligatorio' : null,
    );
  }

  Widget _sectionHeader(String title, IconData icon) {
    final colors = context.heirlogColors;
    return Row(
      children: [
        Icon(icon, size: 14, color: colors.accentDeep),
        const SizedBox(width: 8),
        Text(title.toUpperCase(),
            style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, letterSpacing: 1.5, color: colors.textSecondary)),
        const SizedBox(width: 10),
        Expanded(child: Divider(color: colors.border)),
      ],
    );
  }

  // ─── Campo Contenedor ISO 6346 ─────────────────────────────────────────────

  Widget _buildContainerField() {
    final colors = context.heirlogColors;
    final raw = ContainerValidator.clean(_containerCtrl.text);
    final isComplete = raw.length == 11;
    final isValid = isComplete && _containerError == null;
    final isInvalid = isComplete && _containerError != null;

    Color borderColor = colors.border;
    Color iconColor = colors.textSecondary;
    IconData suffixIcon = Icons.inventory;

    if (isValid) {
      borderColor = colors.success;
      iconColor = colors.success;
      suffixIcon = Icons.check_circle_outline;
    } else if (isInvalid) {
      borderColor = colors.danger;
      iconColor = colors.danger;
      suffixIcon = Icons.error_outline;
    }

    return TextFormField(
      controller: _containerCtrl,
      textCapitalization: TextCapitalization.characters,
      maxLength: 11,
      inputFormatters: [
        FilteringTextInputFormatter.allow(RegExp(r'[a-zA-Z0-9]')),
        _UpperCaseFormatter(),
      ],
      style: TextStyle(
        color: isInvalid ? colors.danger : colors.textPrimary,
        letterSpacing: 1.5,
        fontWeight: FontWeight.bold,
      ),
      decoration: InputDecoration(
        labelText: 'Número de Contenedor (ISO 6346)',
        hintText: 'Ej: MSMU3836691',
        hintStyle: TextStyle(color: colors.textMuted, letterSpacing: 1),
        helperText: isValid
            ? '✓ Válido → ${ContainerValidator.format(_containerCtrl.text)}'
            : !isComplete
                ? '11 caracteres sin guión (${raw.length}/11)'
                : null,
        helperStyle: TextStyle(color: isValid ? colors.success : colors.textMuted, fontSize: 11),
        errorText: isInvalid ? _containerError : null,
        errorStyle: TextStyle(color: colors.danger, fontSize: 11),
        filled: true,
        fillColor: colors.cardBg,
        counterText: '',
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: borderColor, width: 1.5),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: borderColor, width: 1.5),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: isValid ? colors.success : colors.accent, width: 1.5),
        ),
        prefixIcon: Icon(Icons.inventory, color: iconColor),
        suffixIcon: isComplete ? Icon(suffixIcon, color: iconColor, size: 20) : null,
      ),
      validator: (_) => ContainerValidator.validate(_containerCtrl.text), // Opcional en retroactivo
    );
  }
}

class _ThousandsSeparatorFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    if (newValue.text.isEmpty) return newValue;
    final digits = newValue.text.replaceAll('.', '');
    if (!RegExp(r'^\d+$').hasMatch(digits)) return oldValue;
    final number = int.tryParse(digits);
    if (number == null) return oldValue;
    final formatted = _formatWithDots(number);
    return newValue.copyWith(text: formatted, selection: TextSelection.collapsed(offset: formatted.length));
  }

  String _formatWithDots(int number) {
    final s = number.toString();
    final buffer = StringBuffer();
    for (int i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) buffer.write('.');
      buffer.write(s[i]);
    }
    return buffer.toString();
  }
}

class _UpperCaseFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue old, TextEditingValue newVal) {
    return newVal.copyWith(text: newVal.text.toUpperCase());
  }
}
