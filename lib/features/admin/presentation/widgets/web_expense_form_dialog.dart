import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../../core/widgets/heirlog_date_picker.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../../trips/presentation/providers/trip_provider.dart';
import '../providers/admin_provider.dart';
import 'admin_responsive_header.dart';

/// Diálogo modular para registrar y editar gastos / cargas de diésel 100% desde Web
/// (`ARQ-009`, `ARQ-015` Boy Scout, `CNT-003`, `CNT-005`, `CNT-033..036`).
///
/// Características clave:
/// - Selector de conductor incluyendo choferes pasivos (`SOLO WEB`) y opción explícita
///   "Sin conductor / Gasto general empresa" (nunca hardcodea `'ADMIN'` silenciosamente).
/// - Selector de unidad con soporte de tractos, camiones rígidos Y semirremolques/Genset.
/// - Campos tributarios obligatorios (`tipoDocumento`, `regimenCombustible`, `iepdFactura`, `customIva`).
/// - Sección Combustible & Estanque Digital (`destinoCombustible`, `litros <= cap * 1.05`,
///   `isFullTank`, `odometerAtFill` / `horometroAtFill`) delegando en `TripRepository.recordFuelExpense`.
/// - Peajes siempre exentos (`COMPROBANTE_PEAJE`) con deduplicación si hay viaje vinculado.
/// - Vinculación opcional a viaje comparando vehículo con `TmsBackbone.matchesVehicle`.
class WebExpenseFormDialog extends ConsumerStatefulWidget {
  final List<VehicleModel> vehicles;
  final List<UserModel> drivers;
  final List<TripModel> trips;
  final ExpenseModel? existingExpense;
  final String? initialType;
  final String? initialVehicleId;
  final String? initialDestinoCombustible;
  final DateTime? initialDate;

  const WebExpenseFormDialog({
    super.key,
    required this.vehicles,
    required this.drivers,
    required this.trips,
    this.existingExpense,
    this.initialType,
    this.initialVehicleId,
    this.initialDestinoCombustible,
    this.initialDate,
  });

  /// Abre el diálogo en modo creación o edición. Retorna `true` si hubo guardado o eliminación.
  static Future<bool?> show({
    required BuildContext context,
    required List<VehicleModel> vehicles,
    required List<UserModel> drivers,
    required List<TripModel> trips,
    ExpenseModel? existingExpense,
    String? initialType,
    String? initialVehicleId,
    String? initialDestinoCombustible,
    DateTime? initialDate,
  }) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => WebExpenseFormDialog(
        vehicles: vehicles,
        drivers: drivers,
        trips: trips,
        existingExpense: existingExpense,
        initialType: initialType,
        initialVehicleId: initialVehicleId,
        initialDestinoCombustible: initialDestinoCombustible,
        initialDate: initialDate,
      ),
    );
  }

  @override
  ConsumerState<WebExpenseFormDialog> createState() => _WebExpenseFormDialogState();
}

class _WebExpenseFormDialogState extends ConsumerState<WebExpenseFormDialog> {
  static const List<String> _baseCategories = [
    'Combustible',
    'Peaje',
    'Mantención',
    'Mantenimiento / Taller',
    'Repuesto / Insumo',
    'Seguro',
    'Arriendo',
    'Sueldo',
    'Compra Activo / Camión',
    'Otros',
  ];

  final _formKey = GlobalKey<FormState>();
  final _montoCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final _litrosCtrl = TextEditingController();
  final _odometerCtrl = TextEditingController();
  final _horometroCtrl = TextEditingController();
  final _computerL100Ctrl = TextEditingController();
  final _iepdFacturaCtrl = TextEditingController();
  final _customIvaCtrl = TextEditingController();

  late List<String> _categories;
  late List<UserModel> _sortedDrivers;
  late List<VehicleModel> _sortedVehicles;

  late DateTime _selectedDate;
  late String _type;
  late String _tipoDocumento;
  late String _regimenCombustible;
  late String _destinoCombustible;
  bool _isFullTank = false;
  String? _selectedVehicleId;
  String _selectedDriverId = ''; // '' = Sin conductor / Gasto general empresa
  String? _selectedTripId;
  bool _driverManuallySelected = false;
  bool _isSubmitting = false;
  String? _pendingDocId;

  bool get _isEditMode => widget.existingExpense != null;
  bool get _isPeaje => _type.trim().toLowerCase() == 'peaje';
  bool get _isSueldo => ExpenseModel.isSueldoCategory(_type);
  bool get _isCombustible => _type.trim().toLowerCase() == 'combustible';
  bool get _isAuxDestino => _destinoCombustible == 'AUXILIAR';

  VehicleModel? get _selectedVehicle {
    if (_selectedVehicleId == null || _selectedVehicleId!.isEmpty) return null;
    return _sortedVehicles.where((v) => v.id == _selectedVehicleId).firstOrNull;
  }

  List<VehicleModel> get _selectableVehicles {
    if (!_isCombustible) return _sortedVehicles;
    return _sortedVehicles.where((v) {
      if (v.isTractocamion || v.tieneEquipoAuxiliar) return true;
      if (_selectedVehicleId != null && v.id == _selectedVehicleId) return true;
      return false;
    }).toList();
  }

  List<TripModel> get _matchingTrips {
    final selVeh = _selectedVehicle;
    final list = widget.trips.where((t) {
      if (selVeh == null) return true;
      return TmsBackbone.matchesVehicle(t.vehicleId, selVeh) ||
          TmsBackbone.matchesVehicle(t.patenteRemolque, selVeh);
    }).toList()
      ..sort((a, b) => b.startDate.compareTo(a.startDate));
    return list;
  }

  @override
  void initState() {
    super.initState();
    final existing = widget.existingExpense;

    // 1. Categorías
    final catSet = <String>{..._baseCategories};
    if (existing != null && existing.type.trim().isNotEmpty) {
      catSet.add(existing.type);
    }
    if (widget.initialType != null && widget.initialType!.trim().isNotEmpty) {
      catSet.add(widget.initialType!);
    }
    _categories = catSet.toList();

    // 2. Vehículos ordenados (Tractos/Camiones primero, luego Auxiliares/Genset, luego Semirremolques)
    _sortedVehicles = List<VehicleModel>.from(widget.vehicles)
      ..sort((a, b) {
        int rank(VehicleModel v) {
          if (v.isTractocamion) return 0;
          if (v.tieneEquipoAuxiliar) return 1;
          return 2;
        }

        final rCmp = rank(a).compareTo(rank(b));
        if (rCmp != 0) return rCmp;
        return a.patente.toLowerCase().compareTo(b.patente.toLowerCase());
      });

    // 3. Conductores (activos primero, pasivos destacados; incluir conductor previo si estamos editando)
    final existingDriverId = (existing?.idChofer ?? '').trim();
    _sortedDrivers = widget.drivers.where((d) {
      if (d.isActiveAccount) return true;
      return existingDriverId.isNotEmpty && d.uid == existingDriverId;
    }).toList()
      ..sort((a, b) {
        if (a.isActiveAccount != b.isActiveAccount) {
          return a.isActiveAccount ? -1 : 1;
        }
        if (a.isChoferPasivo != b.isChoferPasivo) {
          return a.isChoferPasivo ? -1 : 1;
        }
        return a.nombre.toLowerCase().compareTo(b.nombre.toLowerCase());
      });

    // 4. Estado inicial
    _selectedDate = existing?.date ?? widget.initialDate ?? DateTime.now();
    _type = existing?.type ?? widget.initialType ?? 'Otros';
    _tipoDocumento = existing != null
        ? existing.effectiveTipoDocumento
        : ExpenseModel.defaultTipoDocumentoForCategory(_type);

    final rawVehRef = existing?.vehicleId ?? widget.initialVehicleId;
    if (rawVehRef != null && rawVehRef.trim().isNotEmpty) {
      final matched = _sortedVehicles
          .where((v) => TmsBackbone.matchesVehicle(rawVehRef, v))
          .firstOrNull;
      _selectedVehicleId = matched?.id;
    }

    // Destino combustible & régimen
    final initVeh = _selectedVehicle;
    final rawDestino = (existing?.destinoCombustible ?? widget.initialDestinoCombustible ?? '')
        .trim()
        .toUpperCase();
    if (initVeh != null && initVeh.isSemirremolque) {
      _destinoCombustible = 'AUXILIAR';
    } else if (rawDestino == 'AUXILIAR' && (initVeh == null || initVeh.tieneEquipoAuxiliar)) {
      _destinoCombustible = 'AUXILIAR';
    } else {
      _destinoCombustible = 'CAMION';
    }

    if (existing != null) {
      _regimenCombustible = existing.effectiveRegimenCombustible;
    } else {
      _regimenCombustible = _suggestRegimenCombustible(initVeh, _destinoCombustible);
    }

    _isFullTank = existing?.isFullTank ?? false;

    // Conductor inicial
    if (existing != null) {
      final hasDriver = _sortedDrivers.any((d) => d.uid == existingDriverId);
      _selectedDriverId = hasDriver ? existingDriverId : '';
      _driverManuallySelected = true;
    } else {
      _selectedDriverId = '';
      if (initVeh != null && (_isCombustible || _isPeaje)) {
        _autoSuggestDriverForVehicle(initVeh);
      }
    }

    // Viaje inicial
    if (existing?.tripId != null &&
        existing!.tripId!.trim().isNotEmpty &&
        widget.trips.any((t) => t.id == existing.tripId)) {
      _selectedTripId = existing.tripId;
    }

    // Controladores de texto
    if (existing != null) {
      _montoCtrl.text = existing.amount > 0 ? existing.amount.toStringAsFixed(0) : '';
      _descCtrl.text = existing.description;
      if (existing.litros != null && existing.litros! > 0) {
        _litrosCtrl.text = _formatDecimalForInput(existing.litros!);
      }
      if (existing.odometerAtFill != null) {
        _odometerCtrl.text = existing.odometerAtFill!.toStringAsFixed(0);
      }
      if (existing.horometroAtFill != null) {
        _horometroCtrl.text = _formatDecimalForInput(existing.horometroAtFill!);
      }
      if (existing.onboardComputerL100km != null) {
        _computerL100Ctrl.text = _formatDecimalForInput(existing.onboardComputerL100km!);
      }
      if (existing.iepdFactura != null) {
        _iepdFacturaCtrl.text = existing.iepdFactura!.toStringAsFixed(0);
      }
      if (existing.customIva != null) {
        _customIvaCtrl.text = existing.customIva!.toStringAsFixed(0);
      }
    } else if (_isCombustible && initVeh != null) {
      _prefillMeterFromVehicle(initVeh, overwrite: true);
    }
  }

  @override
  void dispose() {
    _montoCtrl.dispose();
    _descCtrl.dispose();
    _litrosCtrl.dispose();
    _odometerCtrl.dispose();
    _horometroCtrl.dispose();
    _computerL100Ctrl.dispose();
    _iepdFacturaCtrl.dispose();
    _customIvaCtrl.dispose();
    super.dispose();
  }

  String _formatDecimalForInput(double value) {
    if (value == value.roundToDouble()) return value.toStringAsFixed(0);
    return value.toStringAsFixed(1);
  }

  String _suggestRegimenCombustible(VehicleModel? veh, String destino) {
    if (destino == 'AUXILIAR' || (veh != null && veh.isSemirremolque)) {
      return ExpenseModel.regimenAuxiliarGenset;
    }
    if (ExpenseModel.isLightVehicleForIepd(veh)) {
      return ExpenseModel.regimenVehiculoLiviano;
    }
    return ExpenseModel.regimenCamion;
  }

  void _autoSuggestDriverForVehicle(VehicleModel? veh) {
    if (_driverManuallySelected || veh == null) return;
    final assigned = _sortedDrivers
        .where((d) =>
            d.isActiveAccount &&
            d.patenteAsignada != null &&
            d.patenteAsignada!.trim().isNotEmpty &&
            TmsBackbone.matchesVehicle(d.patenteAsignada, veh))
        .firstOrNull;
    if (assigned != null) {
      _selectedDriverId = assigned.uid;
    }
  }

  void _prefillMeterFromVehicle(VehicleModel? veh, {bool overwrite = false}) {
    if (veh == null) return;
    if (_isAuxDestino) {
      if ((overwrite || _horometroCtrl.text.trim().isEmpty) &&
          veh.horometroActualAuxiliar != null &&
          veh.horometroActualAuxiliar! > 0) {
        _horometroCtrl.text = _formatDecimalForInput(veh.horometroActualAuxiliar!);
      }
    } else {
      if ((overwrite || _odometerCtrl.text.trim().isEmpty) && veh.currentOdometer > 0) {
        _odometerCtrl.text = veh.currentOdometer.toStringAsFixed(0);
      }
    }
  }

  void _onTypeChanged(String newType) {
    setState(() {
      _type = newType;
      _tipoDocumento = ExpenseModel.defaultTipoDocumentoForCategory(newType);
      final veh = _selectedVehicle;
      if (_isCombustible) {
        if (veh != null && veh.isSemirremolque && !veh.tieneEquipoAuxiliar) {
          _selectedVehicleId = null;
        }
        final activeVeh = _selectedVehicle;
        if (activeVeh != null && activeVeh.isSemirremolque) {
          _destinoCombustible = 'AUXILIAR';
        } else if (activeVeh != null && !activeVeh.tieneEquipoAuxiliar) {
          _destinoCombustible = 'CAMION';
        }
        _regimenCombustible = _suggestRegimenCombustible(activeVeh, _destinoCombustible);
        if (!_isEditMode && activeVeh != null) {
          _prefillMeterFromVehicle(activeVeh);
          _autoSuggestDriverForVehicle(activeVeh);
        }
      } else if (_isPeaje && !_isEditMode && veh != null) {
        _autoSuggestDriverForVehicle(veh);
      }
    });
  }

  void _onVehicleChanged(String? newVehicleId) {
    setState(() {
      _selectedVehicleId = newVehicleId;
      final veh = _selectedVehicle;

      if (veh != null) {
        if (veh.isSemirremolque) {
          _destinoCombustible = 'AUXILIAR';
        } else if (!veh.tieneEquipoAuxiliar) {
          _destinoCombustible = 'CAMION';
        }
        if (_isCombustible) {
          _regimenCombustible = _suggestRegimenCombustible(veh, _destinoCombustible);
          if (!_isEditMode) {
            _odometerCtrl.clear();
            _horometroCtrl.clear();
            _prefillMeterFromVehicle(veh, overwrite: true);
          }
        }
        if (!_isEditMode && (_isCombustible || _isPeaje)) {
          _autoSuggestDriverForVehicle(veh);
        }
      }

      // Validar si el viaje vinculado sigue correspondiendo a la unidad elegida
      if (_selectedTripId != null && !_matchingTrips.any((t) => t.id == _selectedTripId)) {
        _selectedTripId = null;
      }
    });
  }

  void _onDestinoChanged(String newDestino) {
    setState(() {
      _destinoCombustible = newDestino;
      final veh = _selectedVehicle;
      _regimenCombustible = _suggestRegimenCombustible(veh, newDestino);
      if (!_isEditMode && veh != null) {
        _prefillMeterFromVehicle(veh);
      }
    });
  }

  List<String> _allowedDocsForCurrentType() {
    if (_isPeaje) return const [ExpenseModel.docComprobantePeaje];
    if (_isSueldo) {
      return ExpenseModel.tiposDocumentoValidos
          .where((d) => d != ExpenseModel.docFacturaAfecta)
          .toList();
    }
    return ExpenseModel.tiposDocumentoValidos;
  }

  double _currentTankCapacity(VehicleModel veh) {
    if (_isAuxDestino) {
      return (veh.capacidadEstanqueAuxiliar != null && veh.capacidadEstanqueAuxiliar! > 0)
          ? veh.capacidadEstanqueAuxiliar!
          : 200.0;
    }
    return veh.capacidadEstanqueLitros > 0 ? veh.capacidadEstanqueLitros : 600.0;
  }

  String _vehicleLabel(VehicleModel v) {
    if (v.isSemirremolque) {
      final auxLabel = v.tieneEquipoAuxiliar
          ? ' · Aux/Genset (${v.identificadorAuxiliar ?? v.tipoEquipoAuxiliar ?? 'Frío'})'
          : ' · Semirremolque (${v.subtipoRampla ?? 'Rampla'})';
      return '${v.patente}$auxLabel';
    }
    final modelText = '${v.marca ?? ''} ${v.modelo ?? ''}'.trim();
    final auxSuffix = v.tieneEquipoAuxiliar
        ? ' · +Aux (${v.identificadorAuxiliar ?? v.tipoEquipoAuxiliar ?? 'Genset'})'
        : '';
    return '${v.patente} · ${v.subtipoVehiculo}${modelText.isNotEmpty ? ' ($modelText)' : ''}$auxSuffix';
  }

  Future<void> _pickDate() async {
    final picked = await showHeirlogDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (picked != null && mounted) {
      setState(() {
        _selectedDate = DateTime(
          picked.year,
          picked.month,
          picked.day,
          _selectedDate.hour,
          _selectedDate.minute,
        );
      });
    }
  }

  Future<void> _confirmDelete() async {
    final existing = widget.existingExpense;
    if (existing == null || _isSubmitting) return;

    final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: context.palette.bgSurfaceElevated,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            title: Text(
              '¿Eliminar gasto?',
              style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold),
            ),
            content: Text(
              'Se eliminará permanentemente "${existing.description.isEmpty ? existing.type : existing.description}" '
              'por \$${NumberUtils.formatCurrency(existing.amount)}.',
              style: TextStyle(color: context.palette.textSecondary, fontSize: 13),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancelar'),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.redAccent,
                  foregroundColor: Colors.white,
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Eliminar'),
              ),
            ],
          ),
        ) ??
        false;

    if (!confirmed || !mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() => _isSubmitting = true);
    try {
      await ref.read(adminRepositoryProvider).deleteExpense(existing.id);
      if (!mounted) return;
      Navigator.pop(context, true);
      messenger?.showSnackBar(
        const SnackBar(
          content: Text('Gasto eliminado correctamente.'),
          backgroundColor: Colors.orange,
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() => _isSubmitting = false);
        messenger?.showSnackBar(
          SnackBar(
            content: Text('No se pudo eliminar el gasto: $e'),
            backgroundColor: Colors.redAccent,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _submit() async {
    if (_isSubmitting) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final messenger = ScaffoldMessenger.maybeOf(context);
    final profile = ref.read(currentUserProfileProvider).value;
    final idEmpresa = (profile?.idEmpresa ?? widget.existingExpense?.idEmpresa ?? '').trim();
    final adminUid = (profile?.uid ?? '').trim();
    final adminNombre = profile?.nombre;

    if (idEmpresa.isEmpty || adminUid.isEmpty) {
      messenger?.showSnackBar(
        const SnackBar(
          content: Text('No se pudo identificar tu sesión/empresa. Recarga e intenta nuevamente.'),
          backgroundColor: Colors.redAccent,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    final amountClp = NumberUtils.parseClpInt(_montoCtrl.text);
    if (amountClp == null || amountClp <= 0 || amountClp > 500000000) {
      messenger?.showSnackBar(
        const SnackBar(
          content: Text('Ingresa un monto válido mayor a \$0.'),
          backgroundColor: Colors.redAccent,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    final allowedDocs = _allowedDocsForCurrentType();
    final effectiveDoc = _isPeaje
        ? ExpenseModel.docComprobantePeaje
        : (allowedDocs.contains(_tipoDocumento) ? _tipoDocumento : allowedDocs.first);
    final effectiveExento =
        _isPeaje ? true : ExpenseModel.isExentoForTipoDocumento(effectiveDoc);

    final selVeh = _selectedVehicle;
    double? parsedLitros;
    double? parsedOdo;
    double? parsedHoro;
    double? parsedCompL100;
    String? effectiveDestino;
    String? effectiveRegimen;

    if (_isCombustible) {
      parsedLitros = NumberUtils.parseClDecimal(_litrosCtrl.text);
      if (parsedLitros == null || !parsedLitros.isFinite || parsedLitros <= 0) {
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Ingresa una cantidad válida de litros (> 0).'),
            backgroundColor: Colors.redAccent,
            behavior: SnackBarBehavior.floating,
          ),
        );
        return;
      }
      if (parsedLitros > 2000) {
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Los litros ingresados no pueden superar 2.000 L por carga.'),
            backgroundColor: Colors.redAccent,
            behavior: SnackBarBehavior.floating,
          ),
        );
        return;
      }
      if (selVeh != null) {
        final cap = _currentTankCapacity(selVeh);
        final maxAllowed = cap * 1.05;
        if (parsedLitros > maxAllowed) {
          messenger?.showSnackBar(
            SnackBar(
              content: Text(
                'Los litros (${parsedLitros.toStringAsFixed(1)} L) superan el 105% de la capacidad del estanque '
                '(${maxAllowed.toStringAsFixed(0)} L máx.).',
              ),
              backgroundColor: Colors.redAccent,
              behavior: SnackBarBehavior.floating,
            ),
          );
          return;
        }
      }

      effectiveDestino = (selVeh != null && selVeh.isSemirremolque)
          ? 'AUXILIAR'
          : _destinoCombustible;
      effectiveRegimen = effectiveDestino == 'AUXILIAR'
          ? ExpenseModel.regimenAuxiliarGenset
          : _regimenCombustible;

      if (effectiveDestino == 'AUXILIAR') {
        if (_horometroCtrl.text.trim().isNotEmpty) {
          parsedHoro = NumberUtils.parseClDecimal(_horometroCtrl.text);
          if (parsedHoro == null || !parsedHoro.isFinite || parsedHoro < 0) {
            messenger?.showSnackBar(
              const SnackBar(
                content: Text('Ingresa un horómetro válido (>= 0 horas).'),
                backgroundColor: Colors.redAccent,
                behavior: SnackBarBehavior.floating,
              ),
            );
            return;
          }
        }
      } else {
        if (_odometerCtrl.text.trim().isNotEmpty) {
          parsedOdo = NumberUtils.parseClpInt(_odometerCtrl.text)?.toDouble() ??
              NumberUtils.parseClDecimal(_odometerCtrl.text);
          if (parsedOdo == null || !parsedOdo.isFinite || parsedOdo < 0) {
            messenger?.showSnackBar(
              const SnackBar(
                content: Text('Ingresa un odómetro válido (>= 0 km).'),
                backgroundColor: Colors.redAccent,
                behavior: SnackBarBehavior.floating,
              ),
            );
            return;
          }
        }
        if (_computerL100Ctrl.text.trim().isNotEmpty) {
          parsedCompL100 = NumberUtils.parseClDecimal(_computerL100Ctrl.text);
          if (parsedCompL100 == null || !parsedCompL100.isFinite || parsedCompL100 <= 0) {
            messenger?.showSnackBar(
              const SnackBar(
                content: Text('La lectura del computador a bordo debe ser > 0 L/100km.'),
                backgroundColor: Colors.redAccent,
                behavior: SnackBarBehavior.floating,
              ),
            );
            return;
          }
        }
      }
    }

    final parsedIepd = (_isCombustible &&
            effectiveDoc == ExpenseModel.docFacturaAfecta &&
            _iepdFacturaCtrl.text.trim().isNotEmpty)
        ? (NumberUtils.parseClpInt(_iepdFacturaCtrl.text)?.toDouble() ??
            NumberUtils.parseClDecimal(_iepdFacturaCtrl.text))
        : null;
    final parsedIva = (effectiveDoc == ExpenseModel.docFacturaAfecta &&
            _customIvaCtrl.text.trim().isNotEmpty)
        ? (NumberUtils.parseClpInt(_customIvaCtrl.text)?.toDouble() ??
            NumberUtils.parseClDecimal(_customIvaCtrl.text))
        : null;

    final linkedTrip = _selectedTripId != null
        ? _matchingTrips.where((t) => t.id == _selectedTripId).firstOrNull
        : null;

    setState(() => _isSubmitting = true);

    try {
      final adminRepo = ref.read(adminRepositoryProvider);
      if (_isEditMode) {
        final existing = widget.existingExpense!;
        final updated = existing.copyWith(
          idChofer: _selectedDriverId,
          amount: amountClp.toDouble(),
          type: _type,
          description: _descCtrl.text.trim(),
          vehicleId: selVeh?.id,
          clearVehicleId: selVeh == null,
          tripId: _selectedTripId,
          clearTripId: _selectedTripId == null,
          litros: _isCombustible ? parsedLitros : null,
          date: _selectedDate,
          isExento: effectiveExento,
          tipoDocumento: effectiveDoc,
          regimenCombustible: _isCombustible ? effectiveRegimen : null,
          clearRegimenCombustible: !_isCombustible,
          destinoCombustible: _isCombustible ? effectiveDestino : existing.destinoCombustible,
          isFullTank: _isCombustible ? _isFullTank : false,
          odometerAtFill: (_isCombustible && effectiveDestino == 'CAMION') ? parsedOdo : null,
          horometroAtFill: (_isCombustible && effectiveDestino == 'AUXILIAR') ? parsedHoro : null,
          onboardComputerL100km:
              (_isCombustible && effectiveDestino == 'CAMION') ? parsedCompL100 : null,
          iepdFactura: parsedIepd,
          clearIepdFactura: parsedIepd == null,
          customIva: parsedIva,
          clearCustomIva: parsedIva == null,
        );
        await adminRepo.saveExpense(
          updated,
          adminUid: adminUid,
          adminNombre: adminNombre,
        );
        if (!mounted) return;
        Navigator.pop(context, true);
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Gasto actualizado correctamente.'),
            backgroundColor: Colors.green,
            behavior: SnackBarBehavior.floating,
          ),
        );
      } else {
        _pendingDocId ??=
            'EXP-WEB-${DateTime.now().millisecondsSinceEpoch}-${const Uuid().v4().substring(0, 6)}';
        final newExpense = ExpenseModel(
          id: _pendingDocId!,
          idEmpresa: idEmpresa,
          idChofer: _selectedDriverId,
          idJornada: 'WEB_ADMIN',
          tripId: _selectedTripId,
          amount: amountClp.toDouble(),
          type: _type,
          litros: parsedLitros,
          date: _selectedDate,
          description: _descCtrl.text.trim(),
          status: 'Pagado',
          vehicleId: selVeh?.id,
          destinoCombustible: _isCombustible ? effectiveDestino : 'CAMION',
          isFullTank: _isCombustible ? _isFullTank : false,
          odometerAtFill: parsedOdo,
          horometroAtFill: parsedHoro,
          onboardComputerL100km: parsedCompL100,
          isExento: effectiveExento,
          tipoDocumento: effectiveDoc,
          regimenCombustible: effectiveRegimen,
          iepdFactura: parsedIepd,
          customIva: parsedIva,
          creadoDesdeWeb: true,
          creadoPorAdminUid: adminUid,
        );

        final tripRepo = ref.read(tripRepositoryProvider);
        final res = await adminRepo.createWebExpense(
          expense: newExpense,
          adminUid: adminUid,
          adminNombre: adminNombre,
          targetVehicle: selVeh,
          tripStartDate: linkedTrip?.startDate,
          tripRepository: tripRepo,
        );

        if (!mounted) return;
        if (!res.saved) {
          // Peaje duplicado: mantener el diálogo abierto con aviso claro para que el admin decida
          setState(() {
            _isSubmitting = false;
            _pendingDocId = null;
          });
          messenger?.showSnackBar(
            SnackBar(
              content: Text(res.message),
              backgroundColor: Colors.amber.shade800,
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 5),
            ),
          );
          return;
        }

        Navigator.pop(context, true);
        messenger?.showSnackBar(
          SnackBar(
            content: Text(res.message),
            backgroundColor: res.isWarning ? Colors.amber.shade800 : Colors.green,
            behavior: SnackBarBehavior.floating,
            duration: Duration(seconds: res.isWarning ? 5 : 4),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSubmitting = false);
        messenger?.showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceFirst(RegExp(r'^(Invalid argument\(s\)|Bad state): '), '')),
            backgroundColor: Colors.redAccent,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final allowedDocs = _allowedDocsForCurrentType();
    final effectiveDoc =
        allowedDocs.contains(_tipoDocumento) ? _tipoDocumento : allowedDocs.first;
    final isExento = ExpenseModel.isExentoForTipoDocumento(effectiveDoc);
    final selVeh = _selectedVehicle;
    final selectableVehicles = _selectableVehicles;
    final matchingTrips = _matchingTrips;
    final dateFmt = DateFormat('dd/MM/yyyy');

    final canToggleDestino =
        _isCombustible && selVeh != null && selVeh.isTractocamion && selVeh.tieneEquipoAuxiliar;
    final lockedAux = _isCombustible && selVeh != null && selVeh.isSemirremolque;
    final selectedVehCap = selVeh != null ? _currentTankCapacity(selVeh) : null;
    final prevPartials = selVeh != null
        ? (_isAuxDestino ? selVeh.litrosParcialesAuxiliarAcumulados : selVeh.litrosParcialesAcumulados)
        : 0.0;
    final isTankCalibrated = selVeh != null
        ? (_isAuxDestino ? selVeh.tanqueAuxiliarCalibrado : selVeh.tanqueCalibrado)
        : false;

    return Dialog(
      backgroundColor: palette.bgSurface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Container(
        width: adminResponsiveDialogWidth(context, 560),
        constraints: const BoxConstraints(maxHeight: 820),
        padding: const EdgeInsets.all(24),
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // HEADER
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: (_isCombustible ? palette.successText : Colors.orange)
                          .withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      _isCombustible ? Icons.local_gas_station_rounded : Icons.receipt_long_rounded,
                      color: _isCombustible ? palette.successText : Colors.orange,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _isEditMode
                              ? 'Editar Gasto (Web)'
                              : (_isCombustible ? 'Registrar Carga de Diésel (Web)' : 'Registrar Gasto (Web)'),
                          style: TextStyle(
                            color: palette.textPrimary,
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _isCombustible
                              ? 'Actualiza Estanque Digital (Tracto km/L o Auxiliar L/h) y tributación F29.'
                              : 'Soporta choferes SOLO WEB, semirremolques y control tributario F29.',
                          style: TextStyle(color: palette.textMuted, fontSize: 11.5),
                        ),
                      ],
                    ),
                  ),
                  if (_isEditMode)
                    TextButton.icon(
                      onPressed: _isSubmitting ? null : _confirmDelete,
                      icon: const Icon(Icons.delete_outline, color: Colors.redAccent, size: 18),
                      label: const Text('Eliminar', style: TextStyle(color: Colors.redAccent)),
                    ),
                ],
              ),
              const SizedBox(height: 18),

              // CUERPO SCROLLEABLE
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 1. FECHA + CATEGORÍA
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            flex: 4,
                            child: InkWell(
                              onTap: _isSubmitting ? null : _pickDate,
                              borderRadius: BorderRadius.circular(12),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                                decoration: BoxDecoration(
                                  color: palette.borderSubtle.withValues(alpha: 0.35),
                                  border: Border.all(color: palette.borderSubtle),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Row(
                                  children: [
                                    const Icon(Icons.calendar_today, color: Colors.orange, size: 16),
                                    const SizedBox(width: 10),
                                    Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text('Fecha del Gasto',
                                            style: TextStyle(color: palette.textMuted, fontSize: 10)),
                                        Text(
                                          dateFmt.format(_selectedDate),
                                          style: TextStyle(
                                            color: palette.textPrimary,
                                            fontWeight: FontWeight.bold,
                                            fontSize: 13.5,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            flex: 5,
                            child: DropdownButtonFormField<String>(
                              key: ValueKey('web_exp_cat_$_type'),
                              initialValue: _type,
                              isExpanded: true,
                              dropdownColor: palette.bgSurface,
                              style: TextStyle(color: palette.textPrimary, fontSize: 13.5),
                              decoration: _inputDecoration('Categoría *'),
                              items: _categories
                                  .map((c) => DropdownMenuItem(
                                        value: c,
                                        child: Text(c, overflow: TextOverflow.ellipsis),
                                      ))
                                  .toList(),
                              onChanged: _isSubmitting
                                  ? null
                                  : (val) {
                                      if (val != null) _onTypeChanged(val);
                                    },
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),

                      // 2. UNIDAD / VEHÍCULO (TRACTOS, RÍGIDOS Y SEMIRREMOLQUES/GENSET)
                      DropdownButtonFormField<String?>(
                        key: ValueKey('web_exp_veh_${_type}_$_selectedVehicleId'),
                        initialValue: selectableVehicles.any((v) => v.id == _selectedVehicleId)
                            ? _selectedVehicleId
                            : null,
                        isExpanded: true,
                        dropdownColor: palette.bgSurface,
                        style: TextStyle(color: palette.textPrimary, fontSize: 13),
                        decoration: _inputDecoration(
                          _isCombustible
                              ? 'Unidad (Tracto / Camión / Auxiliar Genset)'
                              : 'Unidad / Vehículo (Opcional)',
                        ).copyWith(
                          helperText: (_isCombustible && selVeh == null)
                              ? 'Sin unidad seleccionada no se actualizará el Estanque Digital.'
                              : null,
                          helperStyle: const TextStyle(color: Colors.amber, fontSize: 11),
                        ),
                        items: [
                          DropdownMenuItem<String?>(
                            value: null,
                            child: Text(
                              _isCombustible
                                  ? 'General / Sin unidad (no calibra estanque)'
                                  : 'General empresa (sin unidad)',
                              style: TextStyle(color: palette.textSecondary),
                            ),
                          ),
                          ...selectableVehicles.map(
                            (v) => DropdownMenuItem<String?>(
                              value: v.id,
                              child: Row(
                                children: [
                                  Icon(
                                    v.isSemirremolque
                                        ? (v.tieneEquipoAuxiliar
                                            ? Icons.ac_unit_rounded
                                            : Icons.rv_hookup_rounded)
                                        : Icons.local_shipping_outlined,
                                    size: 16,
                                    color: v.isSemirremolque
                                        ? (v.tieneEquipoAuxiliar ? palette.infoText : Colors.grey)
                                        : palette.successText,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _vehicleLabel(v),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                        onChanged: _isSubmitting ? null : _onVehicleChanged,
                      ),
                      const SizedBox(height: 14),

                      // 3. CONDUCTOR (INCLUYE CHOFERES PASIVOS SOLO WEB Y OPCIÓN SIN CONDUCTOR)
                      DropdownButtonFormField<String>(
                        key: ValueKey('web_exp_drv_$_selectedDriverId'),
                        initialValue: _sortedDrivers.any((d) => d.uid == _selectedDriverId)
                            ? _selectedDriverId
                            : '',
                        isExpanded: true,
                        dropdownColor: palette.bgSurface,
                        style: TextStyle(color: palette.textPrimary, fontSize: 13),
                        decoration: _inputDecoration('Conductor asociado').copyWith(
                          helperText: _selectedDriverId.isEmpty
                              ? 'Se registrará como gasto general / de unidad sin imputar a un chofer.'
                              : null,
                          helperStyle: TextStyle(color: palette.textMuted, fontSize: 11),
                        ),
                        items: [
                          DropdownMenuItem<String>(
                            value: '',
                            child: Text(
                              'Sin conductor / Gasto general empresa',
                              style: TextStyle(color: palette.textSecondary),
                            ),
                          ),
                          ..._sortedDrivers.map(
                            (d) => DropdownMenuItem<String>(
                              value: d.uid,
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      d.nombre +
                                          (d.patenteAsignada != null &&
                                                  d.patenteAsignada!.trim().isNotEmpty
                                              ? ' (${d.patenteAsignada})'
                                              : ''),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  _buildDriverModeBadge(d),
                                ],
                              ),
                            ),
                          ),
                        ],
                        onChanged: _isSubmitting
                            ? null
                            : (val) {
                                setState(() {
                                  _selectedDriverId = val ?? '';
                                  _driverManuallySelected = true;
                                });
                              },
                      ),
                      const SizedBox(height: 14),

                      // 4. SECCIÓN COMBUSTIBLE & ESTANQUE DIGITAL (B05B)
                      if (_isCombustible) ...[
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: (_isAuxDestino ? palette.infoText : palette.successText)
                                .withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: (_isAuxDestino ? palette.infoText : palette.successText)
                                  .withValues(alpha: 0.35),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    _isAuxDestino
                                        ? Icons.ac_unit_rounded
                                        : Icons.local_gas_station_rounded,
                                    size: 18,
                                    color: _isAuxDestino ? palette.infoText : palette.successText,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Control de Diésel & Estanque Digital',
                                      style: TextStyle(
                                        color: palette.textPrimary,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 13.5,
                                      ),
                                    ),
                                  ),
                                  if (selVeh != null)
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: (isTankCalibrated ? Colors.green : Colors.orange)
                                            .withValues(alpha: 0.18),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        isTankCalibrated ? 'CALIBRADO' : 'SIN CALIBRAR',
                                        style: TextStyle(
                                          color: isTankCalibrated
                                              ? palette.successText
                                              : Colors.orangeAccent,
                                          fontSize: 10,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              if (_isEditMode) ...[
                                const SizedBox(height: 8),
                                Text(
                                  'Modo edición: actualiza el comprobante contable sin re-acumular contadores del estanque.',
                                  style: TextStyle(color: palette.textMuted, fontSize: 11),
                                ),
                              ],
                              const SizedBox(height: 12),

                              // DESTINO: CAMIÓN VS AUXILIAR / GENSET
                              if (canToggleDestino) ...[
                                Row(
                                  children: [
                                    Expanded(
                                      child: _buildDestinoChip(
                                        label: 'Tracto / Camión (km/L)',
                                        icon: Icons.local_shipping_outlined,
                                        selected: !_isAuxDestino,
                                        activeColor: palette.successText,
                                        onTap: _isSubmitting ? null : () => _onDestinoChanged('CAMION'),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: _buildDestinoChip(
                                        label: 'Auxiliar / Genset (L/h)',
                                        icon: Icons.ac_unit_rounded,
                                        selected: _isAuxDestino,
                                        activeColor: palette.infoText,
                                        onTap: _isSubmitting ? null : () => _onDestinoChanged('AUXILIAR'),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                              ] else if (lockedAux) ...[
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                  decoration: BoxDecoration(
                                    color: palette.infoText.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(Icons.ac_unit_rounded, size: 15, color: palette.infoText),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          'Destino bloqueado: Equipo Auxiliar / Genset (estanque independiente en L/h).',
                                          style: TextStyle(
                                            color: palette.infoText,
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 12),
                              ],

                              // LITROS + ODÓMETRO / HORÓMETRO
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: TextFormField(
                                      controller: _litrosCtrl,
                                      enabled: !_isSubmitting,
                                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                      style: TextStyle(color: palette.textPrimary, fontWeight: FontWeight.bold),
                                      decoration: _inputDecoration('Litros Reales *').copyWith(
                                        suffixText: 'L',
                                        helperText: selectedVehCap != null
                                            ? 'Máx ${(selectedVehCap * 1.05).toStringAsFixed(0)} L'
                                                '${prevPartials > 0 ? ' · Acum: ${prevPartials.toStringAsFixed(0)} L' : ''}'
                                            : 'Máx 2.000 L',
                                        helperStyle: TextStyle(color: palette.textMuted, fontSize: 10.5),
                                      ),
                                      validator: (v) {
                                        if (!_isCombustible) return null;
                                        final parsed = NumberUtils.parseClDecimal(v ?? '');
                                        if (parsed == null || parsed <= 0) return 'Litros > 0';
                                        if (parsed > 2000) return 'Máx 2.000 L';
                                        if (selectedVehCap != null && parsed > selectedVehCap * 1.05) {
                                          return 'Supera 105% (${(selectedVehCap * 1.05).toStringAsFixed(0)} L)';
                                        }
                                        return null;
                                      },
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: _isAuxDestino
                                        ? TextFormField(
                                            controller: _horometroCtrl,
                                            enabled: !_isSubmitting,
                                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                            style: TextStyle(color: palette.textPrimary, fontWeight: FontWeight.bold),
                                            decoration: _inputDecoration('Horómetro al Cargar').copyWith(
                                              suffixText: 'hrs',
                                              helperText: selVeh?.effectiveUltimoLlenadoHorometroAuxiliar != null
                                                  ? 'Últ. Full: ${selVeh!.effectiveUltimoLlenadoHorometroAuxiliar!.toStringAsFixed(1)} h'
                                                  : (selVeh?.horometroActualAuxiliar != null
                                                      ? 'Actual: ${selVeh!.horometroActualAuxiliar!.toStringAsFixed(1)} h'
                                                      : 'Opcional / Full Tank'),
                                              helperStyle: TextStyle(color: palette.textMuted, fontSize: 10.5),
                                            ),
                                          )
                                        : TextFormField(
                                            controller: _odometerCtrl,
                                            enabled: !_isSubmitting,
                                            keyboardType: TextInputType.number,
                                            style: TextStyle(color: palette.textPrimary, fontWeight: FontWeight.bold),
                                            decoration: _inputDecoration('Odómetro al Cargar').copyWith(
                                              suffixText: 'km',
                                              helperText: selVeh?.ultimoLlenadoKm != null
                                                  ? 'Últ. Full: ${selVeh!.ultimoLlenadoKm!.toStringAsFixed(0)} km'
                                                  : (selVeh != null && selVeh.currentOdometer > 0
                                                      ? 'Actual: ${selVeh.currentOdometer.toStringAsFixed(0)} km'
                                                      : 'Opcional / Full Tank'),
                                              helperStyle: TextStyle(color: palette.textMuted, fontSize: 10.5),
                                            ),
                                          ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),

                              // SWITCH FULL TANK
                              SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                dense: true,
                                value: _isFullTank,
                                activeThumbColor: _isAuxDestino ? palette.infoText : palette.successText,
                                title: Text(
                                  _isAuxDestino
                                      ? 'Estanque Auxiliar / Genset al 100% (Full Tank)'
                                      : 'Estanque Tracto al 100% (Full Tank)',
                                  style: TextStyle(
                                    color: palette.textPrimary,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: Text(
                                  _isAuxDestino
                                      ? (isTankCalibrated
                                          ? 'Cierra el ciclo auxiliar y calcula consumo real (L/h) con parciales acumulados.'
                                          : 'Calibra el punto cero del estanque auxiliar/Genset.')
                                      : (isTankCalibrated
                                          ? 'Cierra el ciclo Full-to-Full y calcula rendimiento real (km/L) con parciales.'
                                          : 'Calibra el punto cero del Estanque Digital del tracto.'),
                                  style: TextStyle(color: palette.textMuted, fontSize: 11),
                                ),
                                onChanged: _isSubmitting
                                    ? null
                                    : (val) => setState(() => _isFullTank = val),
                              ),

                              // LECTURA COMPUTADOR A BORDO (OPCIONAL SOLO TRACTO)
                              if (!_isAuxDestino) ...[
                                const SizedBox(height: 6),
                                TextFormField(
                                  controller: _computerL100Ctrl,
                                  enabled: !_isSubmitting,
                                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                  style: TextStyle(color: palette.textPrimary, fontSize: 13),
                                  decoration: _inputDecoration(
                                    'Computador a Bordo CAN Bus (L/100km — opcional)',
                                  ).copyWith(hintText: 'Ej: 34.5'),
                                ),
                              ],

                              const SizedBox(height: 12),
                              // RÉGIMEN TRIBUTARIO COMBUSTIBLE (CNT-005)
                              DropdownButtonFormField<String>(
                                key: ValueKey('web_exp_reg_${_destinoCombustible}_$_regimenCombustible'),
                                initialValue: _isAuxDestino
                                    ? ExpenseModel.regimenAuxiliarGenset
                                    : _regimenCombustible,
                                isExpanded: true,
                                dropdownColor: palette.bgSurface,
                                style: TextStyle(color: palette.textPrimary, fontSize: 12.5),
                                decoration: _inputDecoration('Régimen Tributario Diésel (CNT-005)'),
                                items: ExpenseModel.regimenesCombustibleValidos
                                    .map((r) => DropdownMenuItem(
                                          value: r,
                                          child: Text(
                                            ExpenseModel.regimenesCombustibleLabels[r] ?? r,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ))
                                    .toList(),
                                onChanged: (_isSubmitting || _isAuxDestino)
                                    ? null
                                    : (val) {
                                        if (val != null) {
                                          setState(() => _regimenCombustible = val);
                                        }
                                      },
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                      ],

                      // 5. DOCUMENTO TRIBUTARIO OBLIGATORIO (CNT-003)
                      DropdownButtonFormField<String>(
                        key: ValueKey('web_exp_doc_${_type}_$effectiveDoc'),
                        initialValue: effectiveDoc,
                        isExpanded: true,
                        dropdownColor: palette.bgSurface,
                        style: TextStyle(color: palette.textPrimary, fontSize: 13),
                        decoration: _inputDecoration('Documento Tributario *').copyWith(
                          helperText: _isPeaje
                              ? 'Peajes siempre exentos (COMPROBANTE_PEAJE · 0% IVA crédito).'
                              : (isExento
                                  ? 'Sin crédito fiscal IVA (100% costo puro — Art. 23 D.L. 825).'
                                  : 'Factura Afecta genera IVA Crédito Fiscal (19%) e IEPD si aplica.'),
                          helperStyle: TextStyle(
                            color: isExento ? Colors.amber : palette.successText,
                            fontSize: 11,
                          ),
                        ),
                        items: allowedDocs
                            .map((d) => DropdownMenuItem(
                                  value: d,
                                  child: Text(
                                    ExpenseModel.tiposDocumentoLabels[d] ?? d,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ))
                            .toList(),
                        onChanged: (_isSubmitting || _isPeaje)
                            ? null
                            : (val) {
                                if (val != null) setState(() => _tipoDocumento = val);
                              },
                      ),
                      const SizedBox(height: 14),

                      // 6. MONTO + DESCRIPCIÓN
                      TextFormField(
                        controller: _montoCtrl,
                        enabled: !_isSubmitting,
                        keyboardType: TextInputType.number,
                        style: TextStyle(
                          color: palette.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                        decoration: _inputDecoration('Monto Total Bruto (\$) *').copyWith(
                          prefixText: '\$ ',
                        ),
                        validator: (v) {
                          final amt = NumberUtils.parseClpInt(v ?? '');
                          if (amt == null || amt <= 0) return 'Ingresa un monto mayor a \$0';
                          if (amt > 500000000) return 'Supera el máximo permitido';
                          return null;
                        },
                      ),
                      const SizedBox(height: 14),

                      if (effectiveDoc == ExpenseModel.docFacturaAfecta) ...[
                        Row(
                          children: [
                            if (_isCombustible) ...[
                              Expanded(
                                child: TextFormField(
                                  controller: _iepdFacturaCtrl,
                                  enabled: !_isSubmitting,
                                  keyboardType: TextInputType.number,
                                  style: TextStyle(color: palette.textPrimary, fontSize: 13),
                                  decoration: _inputDecoration('IEPD Factura (\$ opc.)'),
                                ),
                              ),
                              const SizedBox(width: 12),
                            ],
                            Expanded(
                              child: TextFormField(
                                controller: _customIvaCtrl,
                                enabled: !_isSubmitting,
                                keyboardType: TextInputType.number,
                                style: TextStyle(color: palette.textPrimary, fontSize: 13),
                                decoration: _inputDecoration('IVA Exacto Factura (\$ opc.)'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                      ],

                      // 7. VINCULACIÓN OPCIONAL A VIAJE (COMPARACIÓN NORMALIZADA TmsBackbone.matchesVehicle)
                      DropdownButtonFormField<String?>(
                        key: ValueKey('web_exp_trip_${_selectedVehicleId}_$_selectedTripId'),
                        initialValue: matchingTrips.any((t) => t.id == _selectedTripId)
                            ? _selectedTripId
                            : null,
                        isExpanded: true,
                        dropdownColor: palette.bgSurface,
                        style: TextStyle(color: palette.textPrimary, fontSize: 12.5),
                        decoration: _inputDecoration('Vincular a Viaje del Mes (Opcional)').copyWith(
                          helperText: _isPeaje && _selectedTripId != null
                              ? 'Se verificará automáticamente que este peaje no esté duplicado en el viaje.'
                              : (selVeh != null
                                  ? 'Viajes filtrados para ${selVeh.patente} (${matchingTrips.length} encontrados).'
                                  : null),
                          helperStyle: TextStyle(
                            color: _isPeaje && _selectedTripId != null
                                ? Colors.orangeAccent
                                : palette.textMuted,
                            fontSize: 11,
                          ),
                        ),
                        items: [
                          DropdownMenuItem<String?>(
                            value: null,
                            child: Text(
                              'Sin viaje vinculado (gasto general / prorrateado)',
                              style: TextStyle(color: palette.textSecondary),
                            ),
                          ),
                          ...matchingTrips.map(
                            (t) => DropdownMenuItem<String?>(
                              value: t.id,
                              child: Text(
                                '${dateFmt.format(t.startDate)} · ${t.origin} → ${t.destination} '
                                '(${t.osNumber ?? t.guideNumber ?? t.vehicleId})',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ],
                        onChanged: _isSubmitting
                            ? null
                            : (val) {
                                setState(() {
                                  _selectedTripId = val;
                                  if (val != null) {
                                    final trip = matchingTrips
                                        .where((t) => t.id == val)
                                        .firstOrNull;
                                    if (trip != null) {
                                      _selectedDate = trip.startDate;
                                      if (!_isEditMode &&
                                          !_driverManuallySelected &&
                                          _sortedDrivers.any((d) => d.uid == trip.idChofer)) {
                                        _selectedDriverId = trip.idChofer;
                                      }
                                    }
                                  }
                                });
                              },
                      ),
                      const SizedBox(height: 14),

                      TextFormField(
                        controller: _descCtrl,
                        enabled: !_isSubmitting,
                        maxLength: 450,
                        style: TextStyle(color: palette.textPrimary, fontSize: 13.5),
                        decoration: _inputDecoration(
                          _isPeaje ? 'Plaza de Peaje / Descripción' : 'Descripción / Observación',
                        ).copyWith(
                          hintText: _isPeaje
                              ? 'Ej: Peaje Troncal Quinta / TAG Autopista'
                              : (_isCombustible
                                  ? 'Ej: Carga Copec Ruta 5 · Factura #12345'
                                  : 'Detalle del gasto'),
                          counterText: '',
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),

              // BOTONES DE ACCIÓN
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _isSubmitting ? null : () => Navigator.pop(context, false),
                    child: Text('Cancelar', style: TextStyle(color: palette.textMuted)),
                  ),
                  const SizedBox(width: 12),
                  ElevatedButton.icon(
                    onPressed: _isSubmitting ? null : _submit,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _isCombustible ? palette.successText : AppColors.primary,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
                    ),
                    icon: _isSubmitting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black),
                          )
                        : Icon(
                            _isEditMode ? Icons.save_rounded : Icons.check_circle_outline_rounded,
                            size: 18,
                          ),
                    label: Text(
                      _isSubmitting
                          ? 'Guardando...'
                          : (_isEditMode
                              ? 'Guardar Cambios'
                              : (_isCombustible ? 'Registrar Diésel' : 'Registrar Gasto')),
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

  InputDecoration _inputDecoration(String label) {
    final palette = context.palette;
    return InputDecoration(
      labelText: label,
      labelStyle: TextStyle(color: palette.textMuted, fontSize: 12.5),
      filled: true,
      fillColor: palette.borderSubtle.withValues(alpha: 0.28),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: palette.borderSubtle),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: palette.borderSubtle),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: AppColors.primary, width: 1.5),
      ),
    );
  }

  Widget _buildDriverModeBadge(UserModel d) {
    final isPasivo = d.isChoferPasivo;
    final color = isPasivo ? Colors.deepPurpleAccent : Colors.greenAccent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(
        isPasivo ? 'SOLO WEB' : 'APP MÓVIL',
        style: TextStyle(
          color: color,
          fontSize: 9.5,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  Widget _buildDestinoChip({
    required String label,
    required IconData icon,
    required bool selected,
    required Color activeColor,
    required VoidCallback? onTap,
  }) {
    final palette = context.palette;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: selected
              ? activeColor.withValues(alpha: 0.2)
              : palette.bgSurfaceElevated.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? activeColor : palette.borderSubtle,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 15, color: selected ? activeColor : palette.textMuted),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: selected ? activeColor : palette.textSecondary,
                  fontSize: 11.5,
                  fontWeight: selected ? FontWeight.bold : FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

