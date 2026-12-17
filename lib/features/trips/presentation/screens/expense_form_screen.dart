import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:bitacora/features/trips/data/repositories/trip_repository.dart';
import 'package:bitacora/features/trips/presentation/providers/trip_provider.dart';
import 'package:bitacora/features/trips/domain/models/expense_model.dart';
import 'package:bitacora/features/trips/domain/models/shift_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/core/utils/number_utils.dart';
import 'package:bitacora/core/theme/app_theme.dart';

/// Lógica pura de bloqueo fail-closed y detección de estanque auxiliar en cabina.
class ExpenseFuelGuardLogic {
  static String _norm(String? p) =>
      (p ?? '').trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

  /// Impide registrar gastos operativos si no hay jornada abierta (salvo edición histórica).
  static bool canRegisterOperationalExpense({
    required ShiftModel? activeShift,
    bool isEditingHistorical = false,
  }) {
    return isEditingHistorical || activeShift != null;
  }

  /// Determina si existe una unidad activa (rampla o rígido/van frigorífico) con equipo auxiliar/Genset.
  /// Un tractocamión nunca expone estanque auxiliar propio.
  static VehicleModel? resolveActiveAuxiliaryUnit({
    required List<VehicleModel> vehicles,
    required VehicleModel? activeTractor,
    String? activeTrailerPlate,
  }) {
    final normTrailer = _norm(activeTrailerPlate);
    if (normTrailer.isNotEmpty) {
      final trailer = vehicles
          .where((v) => v.isSemirremolque && _norm(v.patente) == normTrailer)
          .firstOrNull;
      if (trailer != null && trailer.tieneEquipoAuxiliar) {
        return trailer;
      }
    }

    if (activeTractor != null) {
      final normTractor = _norm(activeTractor.patente);
      if (normTractor.isNotEmpty) {
        final linkedTrailer = vehicles
            .where((v) =>
                v.isSemirremolque &&
                _norm(v.tractoVinculadoPatente) == normTractor &&
                v.tieneEquipoAuxiliar)
            .firstOrNull;
        if (linkedTrailer != null) return linkedTrailer;
      }

      if (activeTractor.tieneEquipoAuxiliar &&
          activeTractor.subtipoVehiculo != 'Tractocamión') {
        return activeTractor;
      }
    }

    return null;
  }
}

class ExpenseFormScreen extends ConsumerStatefulWidget {
  final String? initialType;
  const ExpenseFormScreen({super.key, this.initialType});

  @override
  ConsumerState<ExpenseFormScreen> createState() => _ExpenseFormScreenState();
}

class _ExpenseFormScreenState extends ConsumerState<ExpenseFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _amountController = TextEditingController();
  final _litrosController = TextEditingController();
  final _odometerController = TextEditingController();
  final _horometroController = TextEditingController();
  final _onboardComputerController = TextEditingController();
  final _iepdFacturaController = TextEditingController();
  final _customIvaController = TextEditingController();
  final _descriptionController = TextEditingController();

  String _selectedType = 'Peaje';
  String _destinoCombustible = 'CAMION'; // 'CAMION' | 'AUXILIAR'
  String? _selectedTipoDocumento = ExpenseModel.docComprobantePeaje;
  String _regimenCombustible = ExpenseModel.regimenCamion;
  bool _isFullTank = false; // Evento de calibración / llenado a tope
  bool _isExento = true; // Por defecto Peaje es exento (COMPROBANTE_PEAJE)
  bool _isSubmitting = false; // Candado anti doble-tap (CNT-033)
  String? _pendingSubmissionId;
  bool _didPrefillOdometer = false;
  bool _didPrefillHorometro = false;

  final List<String> _expenseTypes = ['Peaje', 'Combustible', 'Mantenimiento / Taller', 'Repuesto / Insumo', 'Seguro', 'Otros'];

  bool get _isCombustible => _selectedType == 'Combustible';

  @override
  void initState() {
    super.initState();
    if (widget.initialType != null && _expenseTypes.contains(widget.initialType)) {
      _selectedType = widget.initialType!;
      _selectedTipoDocumento = ExpenseModel.defaultTipoDocumentoForCategory(_selectedType);
      _isExento = ExpenseModel.isExentoForTipoDocumento(_selectedTipoDocumento);
    }
  }

  @override
  void dispose() {
    _amountController.dispose();
    _litrosController.dispose();
    _odometerController.dispose();
    _horometroController.dispose();
    _onboardComputerController.dispose();
    _iepdFacturaController.dispose();
    _customIvaController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_isSubmitting) return;
    if (!_formKey.currentState!.validate()) return;

    final user = ref.read(currentUserProfileProvider).value;
    final shift = ref.read(activeShiftProvider).value;

    if (user == null || shift == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Error: No hay jornada activa para asociar este gasto.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    final amountValue = NumberUtils.parseClpInt(_amountController.text)?.toDouble() ?? 0.0;
    if (amountValue <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('El monto ingresado debe ser mayor a \$0.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    final allVehicles = ref.read(vehiclesProvider).value ?? [];
    final motorizedVehicles = allVehicles.where((v) => v.isTractocamion).toList();
    final matchedVehicle = motorizedVehicles.where((v) => v.patente == shift.patenteCamion).firstOrNull;
    final activeTrips = ref.read(activeTripsProvider).value ?? [];
    final activeTrip = activeTrips.isNotEmpty ? activeTrips.first : null;
    final activeTrailerPlate = activeTrip?.patenteRemolque;
    final auxUnit = ExpenseFuelGuardLogic.resolveActiveAuxiliaryUnit(
      vehicles: allVehicles,
      activeTractor: matchedVehicle,
      activeTrailerPlate: activeTrailerPlate,
    );
    final effectiveDestino = (_destinoCombustible == 'AUXILIAR' && auxUnit != null)
        ? 'AUXILIAR'
        : 'CAMION';
    final isAuxFuel = _isCombustible && effectiveDestino == 'AUXILIAR' && auxUnit != null;

    final litrosValue = _isCombustible ? NumberUtils.parseClDecimal(_litrosController.text) : null;
    final odoValue = (_isCombustible && effectiveDestino == 'CAMION')
        ? NumberUtils.parseClpInt(_odometerController.text)?.toDouble()
        : null;
    final horoValue = (_isCombustible && effectiveDestino == 'AUXILIAR')
        ? NumberUtils.parseClDecimal(_horometroController.text)
        : null;
    final computerL100km = (_isCombustible && effectiveDestino == 'CAMION')
        ? NumberUtils.parseClDecimal(_onboardComputerController.text)
        : null;

    final vehicleDocId = isAuxFuel ? auxUnit.id : (matchedVehicle?.id ?? shift.patenteCamion);
    final String effectiveTipoDoc = _selectedType == 'Peaje'
        ? ExpenseModel.docComprobantePeaje
        : (_selectedTipoDocumento ?? ExpenseModel.defaultTipoDocumentoForCategory(_selectedType));
    final bool effectiveIsExento = _selectedType == 'Peaje'
        ? true
        : ExpenseModel.isExentoForTipoDocumento(effectiveTipoDoc);
    final String? effectiveRegimen = _isCombustible
        ? (isAuxFuel
            ? ExpenseModel.regimenAuxiliarGenset
            : (_regimenCombustible == ExpenseModel.regimenAuxiliarGenset
                ? (ExpenseModel.isLightVehicleForIepd(matchedVehicle)
                    ? ExpenseModel.regimenVehiculoLiviano
                    : ExpenseModel.regimenCamion)
                : _regimenCombustible))
        : null;

    final double? parsedIepdFactura = (_isCombustible &&
            effectiveTipoDoc == ExpenseModel.docFacturaAfecta &&
            _iepdFacturaController.text.trim().isNotEmpty)
        ? NumberUtils.parseClpInt(_iepdFacturaController.text)?.toDouble() ??
            NumberUtils.parseClDecimal(_iepdFacturaController.text)
        : null;
    final double? parsedCustomIva = (effectiveTipoDoc == ExpenseModel.docFacturaAfecta &&
            _customIvaController.text.trim().isNotEmpty)
        ? NumberUtils.parseClpInt(_customIvaController.text)?.toDouble() ??
            NumberUtils.parseClDecimal(_customIvaController.text)
        : null;

    setState(() {
      _isSubmitting = true;
      _pendingSubmissionId ??= 'EXP-${DateTime.now().millisecondsSinceEpoch}';
    });

    try {
      final repo = ref.read(tripRepositoryProvider);
      final now = DateTime.now();
      final newExpense = ExpenseModel(
        id: _pendingSubmissionId!,
        idEmpresa: user.idEmpresa,
        idChofer: user.uid,
        idJornada: shift.id,
        tripId: activeTrip?.id,
        amount: amountValue,
        type: _selectedType,
        litros: litrosValue,
        date: now,
        description: _descriptionController.text.trim(),
        status: 'Pendiente',
        vehicleId: vehicleDocId,
        destinoCombustible: _isCombustible ? effectiveDestino : null,
        isFullTank: _isCombustible ? _isFullTank : false,
        odometerAtFill: odoValue,
        horometroAtFill: horoValue,
        onboardComputerL100km: computerL100km,
        isExento: effectiveIsExento,
        tipoDocumento: effectiveTipoDoc,
        regimenCombustible: effectiveRegimen,
        iepdFactura: parsedIepdFactura,
        customIva: parsedCustomIva,
      );

      String snackMsg = 'Gasto registrado exitosamente';
      Color snackColor = AppColors.primary;

      if (_isCombustible) {
        final targetVeh = isAuxFuel ? auxUnit : matchedVehicle;
        if (targetVeh != null) {
          final result = await repo.recordFuelExpense(
            expense: newExpense,
            targetVehicle: targetVeh,
          );
          if (result.rendimientoTramo != null) {
            if (isAuxFuel) {
              snackMsg = '¡Full Tank Auxiliar! Consumo real: ${result.rendimientoTramo!.toStringAsFixed(2)} L/h';
            } else {
              final l100 = (100.0 / result.rendimientoTramo!).toStringAsFixed(1);
              snackMsg =
                  '¡Full Tank! Rendimiento real: ${result.rendimientoTramo!.toStringAsFixed(2)} km/L ($l100 L/100km)';
              if (result.litrosIntermediosAplicados > 0) {
                snackMsg += ' (+${result.litrosIntermediosAplicados.toStringAsFixed(0)} L parciales)';
              }
              if (result.variacionComputadorPct != null) {
                final diff = result.variacionComputadorPct!;
                snackMsg += ' • Dif. tablero: ${diff > 0 ? "+$diff" : "$diff"}%';
              }
            }
          } else if (result.warningMessage != null) {
            snackMsg = result.warningMessage!;
            snackColor = Colors.amber;
          }
        } else {
          await repo.addExpense(newExpense);
        }
      } else if (_selectedType == 'Peaje') {
        final tollRes = await repo.addTollExpenseIfNotDuplicate(
          expense: newExpense,
          isGpsPass: false,
          tripStartDate: activeTrip?.startDate,
        );
        snackMsg = tollRes.message;
        if (!tollRes.saved) {
          snackColor = Colors.amber;
        }
      } else {
        await repo.addExpense(newExpense);
      }

      if (repo.lastWriteWasQueuedOffline) {
        snackMsg = '$snackMsg · ${TripRepository.offlineSavedNotice}';
        snackColor = const Color(0xFFF59E0B);
      }

      if (!mounted) return;
      _pendingSubmissionId = null;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            snackMsg,
            style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
          ),
          backgroundColor: snackColor,
          behavior: SnackBarBehavior.floating,
        ),
      );
      context.pop();
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSubmitting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Error al registrar gasto: $e'),
          backgroundColor: Colors.red,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final shift = ref.watch(activeShiftProvider).value;
    final allVehicles = ref.watch(vehiclesProvider).value ?? [];
    final motorizedVehicles = allVehicles.where((v) => v.isTractocamion).toList();
    final matchedVehicle = motorizedVehicles.where((v) => v.patente == shift?.patenteCamion).firstOrNull;
    final activeTrips = ref.watch(activeTripsProvider).value ?? [];
    final activeTrailerPlate = activeTrips.isNotEmpty ? activeTrips.first.patenteRemolque : null;
    final auxUnit = ExpenseFuelGuardLogic.resolveActiveAuxiliaryUnit(
      vehicles: allVehicles,
      activeTractor: matchedVehicle,
      activeTrailerPlate: activeTrailerPlate,
    );

    final effectiveDestino = (auxUnit == null && _destinoCombustible == 'AUXILIAR')
        ? 'CAMION'
        : _destinoCombustible;
    final bool isSelectedTankUncalibrated = effectiveDestino == 'AUXILIAR'
        ? (auxUnit != null && !auxUnit.tanqueAuxiliarCalibrado)
        : (matchedVehicle?.tanqueCalibrado == false);
    final double activeTankMaxLitros = effectiveDestino == 'AUXILIAR'
        ? (((auxUnit?.capacidadEstanqueAuxiliar ?? 200.0) > 0
                ? (auxUnit?.capacidadEstanqueAuxiliar ?? 200.0)
                : 200.0) *
            1.05)
        : (((matchedVehicle?.capacidadEstanqueLitros ?? 600.0) > 0
                ? (matchedVehicle?.capacidadEstanqueLitros ?? 600.0)
                : 600.0) *
            1.05);

    if (auxUnit == null && _destinoCombustible == 'AUXILIAR') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _destinoCombustible != 'AUXILIAR') return;
        setState(() {
          _destinoCombustible = 'CAMION';
          if (_regimenCombustible == ExpenseModel.regimenAuxiliarGenset) {
            _regimenCombustible = ExpenseModel.isLightVehicleForIepd(matchedVehicle)
                ? ExpenseModel.regimenVehiculoLiviano
                : ExpenseModel.regimenCamion;
          }
        });
      });
    }

    // Doble candado Fail-Closed: bloquear gastos operativos si la jornada está cerrada
    if (!ExpenseFuelGuardLogic.canRegisterOperationalExpense(activeShift: shift)) {
      return Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
          title: const Text('Registrar Gasto',
              style: TextStyle(fontWeight: FontWeight.w700, letterSpacing: 0.3, color: AppColors.textPrimary)),
          backgroundColor: AppColors.background.withValues(alpha: 0.85),
          surfaceTintColor: Colors.transparent,
          elevation: 0,
        ),
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(28.0),
              child: Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: const Color(0xFF161A22),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: AppColors.primary.withValues(alpha: 0.35)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.lock_clock_outlined, color: AppColors.primary, size: 48),
                    const SizedBox(height: 16),
                    const Text(
                      'Jornada Cerrada',
                      style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'Debes iniciar tu jornada laboral antes de registrar combustible, peajes o gastos operativos (incluso si vas a cargar petróleo).',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white70, fontSize: 13.5, height: 1.45),
                    ),
                    const SizedBox(height: 22),
                    SizedBox(
                      width: double.infinity,
                      height: 50,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          foregroundColor: Colors.black,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        onPressed: () => context.pop(),
                        icon: const Icon(Icons.arrow_back_rounded),
                        label: const Text('Volver para Iniciar Jornada',
                            style: TextStyle(fontWeight: FontWeight.w800)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    // Precargar odómetro y horómetro sugeridos fuera del frame de build (solo una vez)
    if (!_didPrefillOdometer &&
        _odometerController.text.isEmpty &&
        matchedVehicle != null &&
        matchedVehicle.currentOdometer > 0) {
      _didPrefillOdometer = true;
      final initOdo = matchedVehicle.currentOdometer.toStringAsFixed(0);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _odometerController.text.isEmpty) {
          _odometerController.text = initOdo;
        }
      });
    }
    if (!_didPrefillHorometro &&
        _horometroController.text.isEmpty &&
        auxUnit != null &&
        auxUnit.horometroActualAuxiliar != null &&
        auxUnit.horometroActualAuxiliar! > 0) {
      _didPrefillHorometro = true;
      final initHoro = auxUnit.horometroActualAuxiliar!.toStringAsFixed(1);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _horometroController.text.isEmpty) {
          _horometroController.text = initHoro;
        }
      });
    }

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Registrar Gasto', style: TextStyle(fontWeight: FontWeight.w700, letterSpacing: 0.3, color: AppColors.textPrimary)),
        backgroundColor: AppColors.background.withValues(alpha: 0.85),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      body: SafeArea(
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Tipo de Gasto',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.grey),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  decoration: BoxDecoration(
                    color: const Color(0xFF161A22),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _selectedType,
                      isExpanded: true,
                      dropdownColor: const Color(0xFF161A22),
                      items: _expenseTypes.map((String type) {
                        return DropdownMenuItem<String>(
                          value: type,
                          child: Text(type, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w500)),
                        );
                      }).toList(),
                      onChanged: (String? newValue) {
                        if (newValue != null) {
                          setState(() {
                            _selectedType = newValue;
                            // CNT-003: Peaje → COMPROBANTE_PEAJE (exento); Seguro/Combustible/etc. → FACTURA_AFECTA
                            _selectedTipoDocumento =
                                ExpenseModel.defaultTipoDocumentoForCategory(_selectedType);
                            _isExento =
                                ExpenseModel.isExentoForTipoDocumento(_selectedTipoDocumento);
                            if (_selectedType == 'Combustible') {
                              _regimenCombustible = _destinoCombustible == 'AUXILIAR'
                                  ? ExpenseModel.regimenAuxiliarGenset
                                  : (ExpenseModel.isLightVehicleForIepd(matchedVehicle)
                                      ? ExpenseModel.regimenVehiculoLiviano
                                      : ExpenseModel.regimenCamion);
                            }
                          });
                        }
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 16),

                // SELECTOR OBLIGATORIO DE TIPO DE DOCUMENTO TRIBUTARIO (CNT-003)
                const Text(
                  'Documento Tributario *',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.grey),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  key: ValueKey('tipo_doc_${_selectedType}_$_selectedTipoDocumento'),
                  initialValue: _selectedType == 'Peaje'
                      ? ExpenseModel.docComprobantePeaje
                      : _selectedTipoDocumento,
                  isExpanded: true,
                  dropdownColor: const Color(0xFF161A22),
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Colors.white),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: const Color(0xFF161A22),
                    prefixIcon: Icon(
                      _isExento ? Icons.receipt_long : Icons.verified,
                      color: _isExento ? Colors.amber : Colors.greenAccent,
                    ),
                    helperText: _selectedTipoDocumento == ExpenseModel.docFacturaAfecta
                        ? 'Solo la Factura Afecta recupera IVA crédito fiscal (19%) e IEPD.'
                        : 'Sin crédito fiscal IVA (100% costo puro — Art. 23 D.L. 825).',
                    helperMaxLines: 2,
                    helperStyle: const TextStyle(color: Colors.grey, fontSize: 11),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(
                        color: _isExento ? Colors.blueGrey : Colors.greenAccent.withValues(alpha: 0.5),
                      ),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(
                        color: _isExento ? Colors.blueGrey : Colors.greenAccent.withValues(alpha: 0.5),
                      ),
                    ),
                  ),
                  items: (_selectedType == 'Peaje'
                          ? const [ExpenseModel.docComprobantePeaje]
                          : ExpenseModel.tiposDocumentoValidos)
                      .map((doc) => DropdownMenuItem<String>(
                            value: doc,
                            child: Text(
                              ExpenseModel.tiposDocumentoLabels[doc] ?? doc,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ))
                      .toList(),
                  onChanged: _selectedType == 'Peaje'
                      ? null
                      : (val) {
                          setState(() {
                            _selectedTipoDocumento = val;
                            _isExento = ExpenseModel.isExentoForTipoDocumento(val);
                          });
                        },
                  validator: (val) {
                    if (val == null || val.isEmpty) {
                      return 'Selecciona el tipo de documento tributario';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 24),

                // SI ES COMBUSTIBLE: SELECCIÓN DE ESTANQUE DESTINO & FULL TANK
                if (_isCombustible) ...[
                  // Selector de Estanque (Solo si la rampla o rígido frigorífico activo tiene equipo auxiliar)
                  if (auxUnit != null) ...[
                    const Text(
                      'Estanque Destino',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Colors.grey),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: GestureDetector(
                            onTap: () => setState(() {
                              _destinoCombustible = 'CAMION';
                              _regimenCombustible =
                                  ExpenseModel.isLightVehicleForIepd(matchedVehicle)
                                      ? ExpenseModel.regimenVehiculoLiviano
                                      : ExpenseModel.regimenCamion;
                            }),
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
                              decoration: BoxDecoration(
                                color: _destinoCombustible == 'CAMION'
                                    ? AppColors.primary.withValues(alpha: 0.14)
                                    : const Color(0xFF161A22),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: _destinoCombustible == 'CAMION'
                                      ? AppColors.primary
                                      : Colors.white12,
                                  width: _destinoCombustible == 'CAMION' ? 2 : 1,
                                ),
                              ),
                              child: Column(
                                children: [
                                  Icon(
                                    Icons.local_shipping,
                                    color: _destinoCombustible == 'CAMION' ? AppColors.primary : Colors.grey,
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    'Estanque Principal\n(Tracto: ${matchedVehicle?.patente ?? shift!.patenteCamion})',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: _destinoCombustible == 'CAMION' ? Colors.white : Colors.grey,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: GestureDetector(
                            onTap: () => setState(() {
                              _destinoCombustible = 'AUXILIAR';
                              _regimenCombustible = ExpenseModel.regimenAuxiliarGenset;
                            }),
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
                              decoration: BoxDecoration(
                                color: _destinoCombustible == 'AUXILIAR'
                                    ? Colors.cyanAccent.withValues(alpha: 0.12)
                                    : const Color(0xFF161A22),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: _destinoCombustible == 'AUXILIAR'
                                      ? Colors.cyanAccent
                                      : Colors.white12,
                                  width: _destinoCombustible == 'AUXILIAR' ? 2 : 1,
                                ),
                              ),
                              child: Column(
                                children: [
                                  Icon(
                                    Icons.ac_unit,
                                    color: _destinoCombustible == 'AUXILIAR'
                                        ? Colors.cyanAccent
                                        : Colors.grey,
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    'Estanque Auxiliar / Genset\n(${auxUnit.patente})',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: _destinoCombustible == 'AUXILIAR'
                                          ? Colors.cyanAccent
                                          : Colors.grey,
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                  ],

                  // RÉGIMEN TRIBUTARIO DE COMBUSTIBLE (CNT-005)
                  const Text(
                    'Régimen Tributario Diésel',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Colors.grey),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    key: ValueKey('regimen_$_regimenCombustible'),
                    initialValue: _regimenCombustible,
                    isExpanded: true,
                    dropdownColor: const Color(0xFF161A22),
                    style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: Colors.white),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: const Color(0xFF161A22),
                      prefixIcon: const Icon(Icons.local_gas_station_outlined, color: Colors.cyanAccent),
                      helperText: 'Separa tracto (Ley 19.764), Genset (100% Ley 18.502) y livianos (0%).',
                      helperStyle: const TextStyle(color: Colors.grey, fontSize: 11),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: Colors.white12),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: Colors.white12),
                      ),
                    ),
                    items: ExpenseModel.regimenesCombustibleValidos
                        .map((reg) => DropdownMenuItem<String>(
                              value: reg,
                              child: Text(
                                ExpenseModel.regimenesCombustibleLabels[reg] ?? reg,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ))
                        .toList(),
                    onChanged: (val) {
                      if (val != null) {
                        setState(() => _regimenCombustible = val);
                      }
                    },
                  ),
                  const SizedBox(height: 20),

                  // SWITCH FULL TANK (LLENADO A TOPE / CALIBRACIÓN)
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: _isFullTank ? Colors.green.withValues(alpha: 0.12) : const Color(0xFF161A22),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: _isFullTank ? Colors.greenAccent : Colors.white12,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.local_gas_station,
                          color: _isFullTank ? Colors.greenAccent : Colors.grey,
                          size: 30,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                isSelectedTankUncalibrated
                                    ? (effectiveDestino == 'AUXILIAR'
                                        ? '⭐ Calibración Inicial Auxiliar (Full Tank)'
                                        : '⭐ Calibración Inicial (Lleno a Tope)')
                                    : (effectiveDestino == 'AUXILIAR'
                                        ? 'Estanque Auxiliar Lleno (Full Tank)'
                                        : 'Estanque Lleno (Full Tank)'),
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                isSelectedTankUncalibrated
                                    ? (effectiveDestino == 'AUXILIAR'
                                        ? 'Obligatorio para calibrar el estanque auxiliar (Genset/Frío) al 100%'
                                        : 'Obligatorio para calibrar el estanque digital al 100%')
                                    : (effectiveDestino == 'AUXILIAR'
                                        ? 'Calcula consumo real (L/h) y calibra el estanque auxiliar al 100%'
                                        : 'Calcula rendimiento real (km/L) y calibra el estanque al 100%'),
                                style: const TextStyle(fontSize: 12, color: Colors.grey),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          value: _isFullTank,
                          activeThumbColor: Colors.greenAccent,
                          onChanged: (val) {
                            setState(() => _isFullTank = val);
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                ],

                const Text(
                  'Monto Pagado',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.grey),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _amountController,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [DecimalTextInputFormatter()],
                  style: const TextStyle(fontSize: 32, fontWeight: FontWeight.bold, color: Color(0xFFFFFFFF)),
                  decoration: InputDecoration(
                    prefixText: '\$ ',
                    prefixStyle: const TextStyle(fontSize: 32, fontWeight: FontWeight.bold, color: Colors.white54),
                    filled: true,
                    fillColor: const Color(0xFF161A22),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: Color(0xFFFFFFFF), width: 2),
                    ),
                  ),
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return 'Por favor ingrese un monto';
                    }
                    final parsed = NumberUtils.parseClpInt(value);
                    if (parsed == null || parsed <= 0) {
                      return 'El monto debe ser mayor a \$0';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 24),

                if (_isCombustible) ...[
                  const Text(
                    'Litros Cargados',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.grey),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _litrosController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [DecimalTextInputFormatter()],
                    style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: Color(0xFFE0E0E0)),
                    decoration: InputDecoration(
                      suffixText: 'L',
                      suffixStyle: const TextStyle(fontSize: 20, color: Colors.white54),
                      hintText: 'Ej: 350.0',
                      hintStyle: const TextStyle(color: Colors.white30, fontSize: 20),
                      filled: true,
                      fillColor: const Color(0xFF161A22),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: Color(0xFFE0E0E0), width: 2),
                      ),
                    ),
                    validator: (value) {
                      if (_isCombustible && (value == null || value.trim().isEmpty)) {
                        return 'Ingrese litros';
                      }
                      if (value != null && value.trim().isNotEmpty) {
                        final parsed = NumberUtils.parseClDecimal(value);
                        if (parsed == null || parsed <= 0) {
                          return 'Los litros deben ser mayores a 0';
                        }
                        if (parsed > activeTankMaxLitros) {
                          return 'Supera capacidad máx. (${activeTankMaxLitros.toStringAsFixed(0)} L)';
                        }
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 24),

                  // Si carga en camión: Odómetro
                  if (_destinoCombustible == 'CAMION') ...[
                    const Text(
                      'Odómetro Tablero (KM)',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.grey),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _odometerController,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [DecimalTextInputFormatter()],
                      style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: Colors.white),
                      decoration: InputDecoration(
                        suffixText: 'KM',
                        suffixStyle: const TextStyle(fontSize: 16, color: Colors.white54),
                        hintText: 'Ej: 145200',
                        hintStyle: const TextStyle(color: Colors.white30, fontSize: 18),
                        filled: true,
                        fillColor: const Color(0xFF161A22),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none,
                        ),
                      ),
                      validator: (value) {
                        if (_isCombustible && effectiveDestino == 'CAMION') {
                          if (value == null || value.trim().isEmpty) {
                            return 'Ingrese el kilometraje del tablero';
                          }
                          final parsed = NumberUtils.parseClpInt(value);
                          if (parsed == null || parsed < 0) {
                            return 'Kilometraje inválido';
                          }
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 16),

                    // Entrada opcional de lectura de Computador a Bordo (Tablero CAN)
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFF161E2E),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFF38BDF8).withValues(alpha: 0.3)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.display_settings, color: Color(0xFF38BDF8), size: 18),
                              const SizedBox(width: 8),
                              const Text(
                                'Computador a Bordo (Tablero CAN)',
                                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.white),
                              ),
                              const Spacer(),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.white10,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: const Text('Opcional', style: TextStyle(color: Colors.white60, fontSize: 10)),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            'Ingresa el consumo promedio que marca el tablero (ej: 34.1 L/100km) para contrastar con la realidad.',
                            style: TextStyle(color: Colors.white70, fontSize: 11),
                          ),
                          const SizedBox(height: 10),
                          TextFormField(
                            controller: _onboardComputerController,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            inputFormatters: [DecimalTextInputFormatter()],
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.cyanAccent),
                            decoration: InputDecoration(
                              suffixText: 'L / 100 km',
                              suffixStyle: const TextStyle(fontSize: 14, color: Colors.white60),
                              hintText: 'Ej: 34.1',
                              hintStyle: const TextStyle(color: Colors.white30, fontSize: 16),
                              filled: true,
                              fillColor: const Color(0xFF0F172A),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                              isDense: true,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 24),
                  ],

                  // Si carga en generador auxiliar: Horómetro
                  if (_destinoCombustible == 'AUXILIAR') ...[
                    const Text(
                      'Horómetro Generador / Frío (Horas)',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.grey),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _horometroController,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [DecimalTextInputFormatter()],
                      style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: Colors.cyanAccent),
                      decoration: InputDecoration(
                        suffixText: 'Horas',
                        suffixStyle: const TextStyle(fontSize: 16, color: Colors.cyanAccent),
                        hintText: 'Ej: 3450.5',
                        hintStyle: const TextStyle(color: Colors.white30, fontSize: 18),
                        filled: true,
                        fillColor: const Color(0xFF161A22),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none,
                        ),
                      ),
                      validator: (value) {
                        if (_isCombustible && effectiveDestino == 'AUXILIAR') {
                          if (value == null || value.trim().isEmpty) {
                            return 'Ingrese las horas del horómetro';
                          }
                          final parsed = NumberUtils.parseClDecimal(value);
                          if (parsed == null || parsed < 0) {
                            return 'Horómetro inválido';
                          }
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 24),
                  ],
                ],

                if (_selectedTipoDocumento == ExpenseModel.docFacturaAfecta) ...[
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFF161A22),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.receipt_outlined, color: Colors.amber, size: 18),
                            const SizedBox(width: 8),
                            const Expanded(
                              child: Text(
                                'Montos Exactos de Factura (Opcional — MEPCO / SII)',
                                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5, color: Colors.white),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'Déjalos vacíos para calcular automáticamente. Si los ingresas, se priorizan sobre la estimación UTM.',
                          style: TextStyle(color: Colors.white60, fontSize: 11),
                        ),
                        const SizedBox(height: 12),
                        if (_isCombustible) ...[
                          TextFormField(
                            controller: _iepdFacturaController,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            inputFormatters: [DecimalTextInputFormatter()],
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white),
                            decoration: InputDecoration(
                              labelText: 'IEPD Exacto Factura (\$ opcional)',
                              prefixText: '\$ ',
                              filled: true,
                              fillColor: const Color(0xFF0F172A),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                              isDense: true,
                            ),
                            validator: (v) {
                              if (v == null || v.trim().isEmpty) return null;
                              final parsed = NumberUtils.parseClDecimal(v);
                              if (parsed == null || parsed < 0) return 'Monto IEPD inválido';
                              return null;
                            },
                          ),
                          const SizedBox(height: 10),
                        ],
                        TextFormField(
                          controller: _customIvaController,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          inputFormatters: [DecimalTextInputFormatter()],
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white),
                          decoration: InputDecoration(
                            labelText: 'IVA Exacto Factura (\$ opcional)',
                            prefixText: '\$ ',
                            filled: true,
                            fillColor: const Color(0xFF0F172A),
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                            isDense: true,
                          ),
                          validator: (v) {
                            if (v == null || v.trim().isEmpty) return null;
                            final parsed = NumberUtils.parseClDecimal(v);
                            if (parsed == null || parsed < 0) return 'Monto IVA inválido';
                            return null;
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                ],

                const Text(
                  'Descripción (Opcional)',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.grey),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _descriptionController,
                  maxLines: 2,
                  style: const TextStyle(fontSize: 16),
                  decoration: InputDecoration(
                    hintText: 'Ej: Copec Curicó / Carga completa',
                    hintStyle: const TextStyle(color: Colors.white30),
                    filled: true,
                    fillColor: const Color(0xFF161A22),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                const SizedBox(height: 32),

                SafeArea(
                  top: false,
                  child: Padding(
                    padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewPadding.bottom + 16),
                    child: SizedBox(
                      width: double.infinity,
                      height: 60,
                      child: ElevatedButton(
                        onPressed: _isSubmitting ? null : _submit,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          foregroundColor: Colors.black,
                          disabledBackgroundColor: AppColors.primary.withValues(alpha: 0.45),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                        ),
                        child: _isSubmitting
                            ? const SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.black),
                              )
                            : const Text(
                                'GUARDAR GASTO',
                                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900, letterSpacing: 1.2),
                              ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
