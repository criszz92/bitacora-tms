import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../../../../core/auth/admin_cabin_access_policy.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../../core/widgets/heirlog_date_picker.dart';
import '../../../admin/data/repositories/admin_repository.dart';
import '../../../admin/domain/models/client_tariff_model.dart';
import '../../../admin/domain/models/company_config_model.dart';
import '../../../admin/domain/services/dispatch_availability_service.dart';
import '../../../admin/domain/services/modogps_service.dart';
import '../../../admin/presentation/providers/admin_provider.dart';
import '../../../admin/presentation/widgets/dispatch_route_tariff_selector.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../chat/data/repositories/fleet_chat_repository.dart';
import '../../../chat/domain/models/fleet_message_model.dart';
import '../../../trips/domain/models/trip_milestone.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../../trips/domain/models/vehicle_spec_catalog.dart';
import '../../../trips/domain/services/container_validator.dart';

Widget _buildUnauthorizedCabinModuleScaffold(BuildContext context, String title) {
  return Scaffold(
    appBar: AppBar(title: Text(title)),
    body: const SafeArea(
      child: Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Acceso restringido exclusivamente a perfiles ADMIN y SUPER_ADMIN.',
            textAlign: TextAlign.center,
          ),
        ),
      ),
    ),
  );
}

// ═════════════════════════════════════════════════════════════════════════════
// 1. DESPACHAR SERVICIO (FORMULARIO VERTICAL ÁGIL MÓVIL — 100% .get() BAJO DEMANDA)
// ═════════════════════════════════════════════════════════════════════════════

class CabinQuickDispatchScreen extends ConsumerStatefulWidget {
  const CabinQuickDispatchScreen({super.key});

  @override
  ConsumerState<CabinQuickDispatchScreen> createState() => _CabinQuickDispatchScreenState();
}

class _CabinQuickDispatchScreenState extends ConsumerState<CabinQuickDispatchScreen> {
  final _formKey = GlobalKey<FormState>();
  final _originCtrl = TextEditingController();
  final _clientPlantaCtrl = TextEditingController();
  final _destinationCtrl = TextEditingController();
  final _tarifaCtrl = TextEditingController();
  final _containerCtrl = TextEditingController();
  final _guideCtrl = TextEditingController();
  final _osNumberCtrl = TextEditingController();

  bool _isLoading = true;
  bool _isSubmitting = false;
  String? _loadError;
  String? _loadedForEmpresa;

  List<VehicleModel> _vehicles = const [];
  List<UserModel> _drivers = const [];
  List<ClientTariffModel> _clients = const [];
  CompanyConfigModel? _config;

  String _tipoOperacion = TripModel.opImportacion;
  String? _selectedClientId;
  ContractedRouteTariff? _selectedTramo;
  String? _selectedDriverId;
  String? _selectedTractorPlate;
  String? _selectedTrailerPlate;
  bool _documentosPendientes = false;
  DateTime _fechaProgramada = DateTime.now();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final user = ref.read(currentUserProfileProvider).value;
      if (user != null) {
        unawaited(_loadCatalogsOnce(userOverride: user));
      }
    });
  }

  @override
  void dispose() {
    _originCtrl.dispose();
    _clientPlantaCtrl.dispose();
    _destinationCtrl.dispose();
    _tarifaCtrl.dispose();
    _containerCtrl.dispose();
    _guideCtrl.dispose();
    _osNumberCtrl.dispose();
    super.dispose();
  }

  /// Carga estrictamente bajo demanda vía `.get()` acotado (0 `.snapshots()`, 0 lecturas al abrir Cabina).
  Future<void> _loadCatalogsOnce({UserModel? userOverride}) async {
    final user = userOverride ?? ref.read(currentUserProfileProvider).value;
    if (!AdminCabinAccessPolicy.canAccessCabinOperationalModules(user)) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }
    final empId = user!.idEmpresa.trim();
    if (empId.isEmpty) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }
    _loadedForEmpresa = empId;

    setState(() {
      _isLoading = true;
      _loadError = null;
    });

    try {
      final repo = ref.read(adminRepositoryProvider);
      final results = await Future.wait<dynamic>([
        repo.getVehiclesOnce(empId),
        repo.getChoferesOnce(empId),
        repo.getClientTariffsOnce(empId),
        repo.getCompanyConfigOnce(empId),
      ]);

      if (!mounted) return;
      final vehicles = (results[0] as List<VehicleModel>);
      final drivers = (results[1] as List<UserModel>)
          .where(DispatchAvailabilityService.isDriverLaborallyActive)
          .toList()
        ..sort((a, b) => a.nombre.toLowerCase().compareTo(b.nombre.toLowerCase()));
      final clients = (results[2] as List<ClientTariffModel>);
      final config = results[3] as CompanyConfigModel?;

      setState(() {
        _vehicles = vehicles;
        _drivers = drivers;
        _clients = clients;
        _config = config;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _loadError = 'No se pudieron cargar los catálogos: $e';
      });
    }
  }

  void _applyTramo(ClientTariffModel client, ContractedRouteTariff tramo) {
    setState(() {
      _selectedClientId = client.id;
      _selectedTramo = tramo;
      _tipoOperacion = tramo.tipoOperacion;
      _originCtrl.text = tramo.origen;
      _clientPlantaCtrl.text =
          tramo.clientePlanta.trim().isNotEmpty ? tramo.clientePlanta : client.razonSocial;
      _destinationCtrl.text = tramo.destino;
      _tarifaCtrl.text = tramo.tarifaFlete > 0 ? tramo.tarifaFlete.round().toString() : '';
    });
  }

  Future<void> _pickScheduleDateTime() async {
    final pickedDate = await showHeirlogDatePicker(
      context: context,
      initialDate: _fechaProgramada,
      firstDate: DateTime.now().subtract(const Duration(days: 7)),
      lastDate: DateTime.now().add(const Duration(days: 90)),
    );
    if (pickedDate == null || !mounted) return;

    final pickedTime = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_fechaProgramada),
      builder: (ctx, child) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: true),
        child: child ?? const SizedBox.shrink(),
      ),
    );
    if (pickedTime == null || !mounted) return;

    setState(() {
      _fechaProgramada = DateTime(
        pickedDate.year,
        pickedDate.month,
        pickedDate.day,
        pickedTime.hour,
        pickedTime.minute,
      );
    });
  }

  Future<void> _submitQuickDispatch() async {
    if (!_formKey.currentState!.validate()) return;

    final user = ref.read(currentUserProfileProvider).value;
    if (!AdminCabinAccessPolicy.canAccessCabinOperationalModules(user)) return;

    final driver = _drivers.where((d) => d.uid == _selectedDriverId).firstOrNull;
    if (driver == null || (_selectedTractorPlate ?? '').trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Selecciona explícitamente un conductor y una unidad motorizada.'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    final isContainerOp = _tipoOperacion != TripModel.opCargaGeneral;
    final rawCont = isContainerOp ? _containerCtrl.text.trim() : '';
    if (isContainerOp && rawCont.isNotEmpty) {
      final isoErr = ContainerValidator.validate(rawCont);
      if (isoErr != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Contenedor ISO 6346 inválido: $isoErr'), backgroundColor: Colors.red),
        );
        return;
      }
    }

    final tarifa = NumberUtils.parseClpInt(_tarifaCtrl.text)?.toDouble() ?? 0.0;
    final selectedClient = _clients.where((c) => c.id == _selectedClientId).firstOrNull;
    final selectedVehicle =
        _vehicles.where((v) => v.patente == _selectedTractorPlate).firstOrNull;
    final selectedTrailer =
        _vehicles.where((v) => v.patente == _selectedTrailerPlate).firstOrNull;
    final blockInTaller = _config?.bloquearDespachoEnTaller ?? true;
    final tractorInTaller =
        selectedVehicle != null && selectedVehicle.estadoOperativo.trim().toLowerCase() != 'disponible';
    final trailerInTaller =
        selectedTrailer != null && selectedTrailer.estadoOperativo.trim().toLowerCase() != 'disponible';
    if (blockInTaller && (tractorInTaller || trailerInTaller)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            tractorInTaller
                ? 'Unidad ${selectedVehicle.patente} bloqueada: figura EN TALLER.'
                : 'Rampla ${selectedTrailer!.patente} bloqueada: figura EN TALLER.',
          ),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    // Cálculo de comisión estampada (fijo tramo > % chofer > % empresa)
    String comTipo = 'sin_comision';
    double comPct = 0.0;
    double comMonto = 0.0;
    if (_selectedTramo != null && _selectedTramo!.comisionConductor > 0) {
      comTipo = 'fijo_tramo';
      comMonto = _selectedTramo!.comisionConductor;
    } else if (driver.tipoComision == 'porcentaje_personalizado' &&
        (driver.porcentajeComisionPersonalizado ?? 0) > 0) {
      comTipo = 'porcentaje_conductor';
      comPct = driver.porcentajeComisionPersonalizado!;
      comMonto = (tarifa * comPct / 100.0).roundToDouble();
    } else if ((_config?.porcentajeComision ?? 0) > 0) {
      comTipo = 'porcentaje_empresa';
      comPct = _config!.porcentajeComision;
      comMonto = (tarifa * comPct / 100.0).roundToDouble();
    }

    setState(() => _isSubmitting = true);
    try {
      final trip = TripModel(
        id: const Uuid().v4(),
        idEmpresa: user!.idEmpresa.trim(),
        idChofer: driver.uid,
        idJornada: '',
        origin: _originCtrl.text.trim().isNotEmpty ? _originCtrl.text.trim() : 'BASE',
        destination: _destinationCtrl.text.trim(),
        puntoDescarga: _destinationCtrl.text.trim(),
        status: 'Programado',
        startDate: _fechaProgramada,
        cargoType: isContainerOp ? 'completo' : 'suelta',
        containerNumber:
            (isContainerOp && rawCont.isNotEmpty) ? ContainerValidator.clean(rawCont) : null,
        guideNumber: _guideCtrl.text.trim().isNotEmpty ? _guideCtrl.text.trim() : null,
        osNumber: _osNumberCtrl.text.trim().isNotEmpty ? _osNumberCtrl.text.trim() : null,
        client: _clientPlantaCtrl.text.trim(),
        mandante: selectedClient?.razonSocial ?? _clientPlantaCtrl.text.trim(),
        value: tarifa,
        tarifaFlete: tarifa,
        billingType: TripModel.billingTypeOs,
        comments: '',
        vehicleId: selectedVehicle?.patente ?? _selectedTractorPlate,
        vehicleDocId: selectedVehicle?.id,
        patenteRemolque: _selectedTrailerPlate,
        hitoActual: TripMilestone.asignado.persistedValue,
        paradasIntermedias: _selectedTramo?.paradasIntermedias.isNotEmpty == true
            ? _selectedTramo!.paradasIntermedias
            : null,
        origenRegistro: 'web_despacho',
        tipoOperacion: _tipoOperacion,
        fechaProgramada: _fechaProgramada,
        comisionTipoAplicado: comTipo,
        comisionPorcentajeAplicado: comPct,
        comisionMontoCalculado: comMonto,
        participantesUids: <String>[driver.uid],
      );

      // Escribe en `viajes` disparando la Cloud Function FCM `onViajeAsignadoPush`
      await ref.read(adminRepositoryProvider).createDispatchTrip(
            trip: trip,
            adminUid: user.uid,
            adminNombre: user.nombre,
            driverName: driver.nombre,
            documentosPendientes: _documentosPendientes,
          );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Servicio asignado y enviado a ${driver.nombre} (${trip.vehicleId}).'),
          backgroundColor: const Color(0xFF059669),
        ),
      );
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al despachar servicio: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  InputDecoration _deco(BuildContext context, String label) {
    return InputDecoration(
      labelText: label,
      labelStyle: TextStyle(color: context.palette.textSecondary, fontSize: 12.5),
      filled: true,
      fillColor: context.palette.bgSurfaceElevated,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: context.palette.borderSubtle),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: context.palette.borderSubtle),
      ),
      isDense: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final userAsync = ref.watch(currentUserProfileProvider);
    final user = userAsync.value;
    if (userAsync.isLoading && user == null) {
      return Scaffold(
        backgroundColor: context.palette.bgCanvas,
        body: Center(child: CircularProgressIndicator(color: context.palette.accent)),
      );
    }
    if (!AdminCabinAccessPolicy.canAccessCabinOperationalModules(user)) {
      return _buildUnauthorizedCabinModuleScaffold(context, 'Despachar Servicio');
    }
    if (user != null && _loadedForEmpresa != user.idEmpresa.trim()) {
      _loadedForEmpresa = user.idEmpresa.trim();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_loadCatalogsOnce(userOverride: user));
      });
    }

    final tractors = _vehicles.where((v) => v.isUnidadMotorizadaActiva).toList()
      ..sort((a, b) => a.patente.compareTo(b.patente));
    final trailers = _vehicles.where((v) => v.isSemirremolqueActivo).toList()
      ..sort((a, b) => a.patente.compareTo(b.patente));
    final blockInTaller = _config?.bloquearDespachoEnTaller ?? true;
    final selectedTractorObj = tractors.where((v) => v.patente == _selectedTractorPlate).firstOrNull;
    final selectedTrailerObj = trailers.where((v) => v.patente == _selectedTrailerPlate).firstOrNull;
    final anySelectedInTaller =
        (selectedTractorObj != null && selectedTractorObj.estadoOperativo.trim().toLowerCase() != 'disponible') ||
        (selectedTrailerObj != null && selectedTrailerObj.estadoOperativo.trim().toLowerCase() != 'disponible');
    final selectedClient = _clients.where((c) => c.id == _selectedClientId).firstOrNull;
    final isContainerOp = _tipoOperacion != TripModel.opCargaGeneral;

    return Scaffold(
      backgroundColor: context.palette.bgCanvas,
      appBar: AppBar(
        backgroundColor: context.palette.bgSidebar,
        foregroundColor: context.palette.textPrimary,
        title: const Text('Despachar Servicio', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        actions: [
          IconButton(
            tooltip: 'Recargar catálogos',
            onPressed: _isLoading ? null : _loadCatalogsOnce,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: true,
        child: _isLoading
            ? Center(child: CircularProgressIndicator(color: context.palette.accent))
            : _loadError != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_loadError!, textAlign: TextAlign.center, style: TextStyle(color: context.palette.dangerText)),
                          const SizedBox(height: 12),
                          ElevatedButton.icon(
                            onPressed: _loadCatalogsOnce,
                            icon: const Icon(Icons.refresh),
                            label: const Text('Reintentar'),
                          ),
                        ],
                      ),
                    ),
                  )
                : Form(
                    key: _formKey,
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final opt in const [
                              (TripModel.opImportacion, 'Importación'),
                              (TripModel.opExportacion, 'Exportación'),
                              (TripModel.opCargaGeneral, 'Carga General'),
                            ])
                              ChoiceChip(
                                label: Text(opt.$2, style: const TextStyle(fontSize: 12)),
                                selected: _tipoOperacion == opt.$1,
                                selectedColor: context.palette.accentSoft,
                                onSelected: (_) => setState(() => _tipoOperacion = opt.$1),
                              ),
                          ],
                        ),
                        const SizedBox(height: 14),

                        // Cliente y tramo opcional
                        DropdownButtonFormField<String?>(
                          key: const Key('quick_dispatch_client_dd'),
                          isExpanded: true,
                          initialValue: _clients.any((c) => c.id == _selectedClientId) ? _selectedClientId : null,
                          dropdownColor: context.palette.bgSurface,
                          style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
                          decoration: _deco(context, 'Cliente (Tarifario opcional)'),
                          items: [
                            const DropdownMenuItem<String?>(value: null, child: Text('Ingreso manual')),
                            ..._clients.map(
                              (c) => DropdownMenuItem<String?>(
                                value: c.id,
                                child: Text(c.razonSocial, overflow: TextOverflow.ellipsis),
                              ),
                            ),
                          ],
                          onChanged: (v) {
                            setState(() {
                              _selectedClientId = v;
                              _selectedTramo = null;
                              final cli = _clients.where((c) => c.id == v).firstOrNull;
                              if (cli != null && _clientPlantaCtrl.text.trim().isEmpty) {
                                _clientPlantaCtrl.text = cli.razonSocial;
                              }
                            });
                          },
                        ),
                        if (selectedClient != null && selectedClient.tramosContratados.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          DispatchRouteTariffSelector(
                            client: selectedClient,
                            selectedTramo: _selectedTramo,
                            onSelected: (t) => _applyTramo(selectedClient, t),
                            onCleared: _selectedTramo != null ? () => setState(() => _selectedTramo = null) : null,
                            cardBg: context.palette.bgSurface,
                            cardBorder: context.palette.borderSubtle,
                            titleColor: context.palette.textPrimary,
                          ),
                        ],
                        const SizedBox(height: 14),

                        // Selección manual explícita de Conductor, Unidad y Rampla
                        DropdownButtonFormField<String?>(
                          key: const Key('quick_dispatch_driver_dd'),
                          isExpanded: true,
                          initialValue: _drivers.any((d) => d.uid == _selectedDriverId) ? _selectedDriverId : null,
                          dropdownColor: context.palette.bgSurface,
                          style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
                          decoration: _deco(context, 'Conductor *'),
                          items: _drivers
                              .map(
                                (d) => DropdownMenuItem<String?>(
                                  value: d.uid,
                                  child: Text(
                                    d.isDualAdminDriver
                                        ? '${d.nombre} · ${d.operationalRoleBadgeLabel}'
                                        : d.nombre,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              )
                              .toList(),
                          validator: (v) => (v == null || v.isEmpty) ? 'Selecciona un conductor' : null,
                          onChanged: (v) => setState(() => _selectedDriverId = v),
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String?>(
                          key: const Key('quick_dispatch_tractor_dd'),
                          isExpanded: true,
                          initialValue: tractors.any((v) => v.patente == _selectedTractorPlate)
                              ? _selectedTractorPlate
                              : null,
                          dropdownColor: context.palette.bgSurface,
                          style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
                          decoration: _deco(context, 'Unidad Motorizada *'),
                          items: tractors
                              .map(
                                (v) {
                                  final inTaller = v.estadoOperativo.trim().toLowerCase() != 'disponible';
                                  final blocked = inTaller && blockInTaller;
                                  return DropdownMenuItem<String?>(
                                    value: v.patente,
                                    enabled: !blocked,
                                    child: Text(
                                      '${v.patente} · ${VehicleSpecCatalog.shortMotorizedSubtypeLabel(v.subtipoVehiculo)}${inTaller ? ' [En Taller]' : ''}',
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: inTaller
                                            ? (blocked ? context.palette.textMuted : Colors.orangeAccent)
                                            : context.palette.textPrimary,
                                      ),
                                    ),
                                  );
                                },
                              )
                              .toList(),
                          validator: (v) => (v == null || v.isEmpty) ? 'Selecciona una unidad' : null,
                          onChanged: (v) => setState(() => _selectedTractorPlate = v),
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String?>(
                          key: const Key('quick_dispatch_trailer_dd'),
                          isExpanded: true,
                          initialValue: trailers.any((v) => v.patente == _selectedTrailerPlate)
                              ? _selectedTrailerPlate
                              : null,
                          dropdownColor: context.palette.bgSurface,
                          style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
                          decoration: _deco(context, 'Semirremolque / Rampla (Opcional)'),
                          items: [
                            const DropdownMenuItem<String?>(value: null, child: Text('Sin rampla')),
                            ...trailers.map(
                              (r) {
                                final inTaller = r.estadoOperativo.trim().toLowerCase() != 'disponible';
                                final blocked = inTaller && blockInTaller;
                                return DropdownMenuItem<String?>(
                                  value: r.patente,
                                  enabled: !blocked,
                                  child: Text(
                                    '${r.patente}${r.subtipoRampla != null ? ' · ${r.subtipoRampla}' : ''}${inTaller ? ' [En Taller]' : ''}',
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: inTaller
                                          ? (blocked ? context.palette.textMuted : Colors.orangeAccent)
                                          : context.palette.textPrimary,
                                    ),
                                  ),
                                );
                              },
                            ),
                          ],
                          onChanged: (v) => setState(() => _selectedTrailerPlate = v),
                        ),
                        if (anySelectedInTaller) ...[
                          const SizedBox(height: 10),
                          Container(
                            key: const Key('quick_dispatch_taller_warning'),
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: Colors.orange.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: Colors.orange.withValues(alpha: 0.6)),
                            ),
                            child: Row(
                              children: [
                                const Icon(Icons.build_circle_outlined, color: Colors.orange, size: 18),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    blockInTaller
                                        ? 'Unidad en taller: despacho bloqueado por política de mantenimiento.'
                                        : 'Alerta Mantenimiento: la unidad seleccionada figura EN TALLER (bloqueo desactivado).',
                                    style: TextStyle(
                                      color: context.palette.textPrimary,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 14),

                        // Ruta y tarifa
                        TextFormField(
                          controller: _originCtrl,
                          style: TextStyle(color: context.palette.textPrimary, fontSize: 13.5),
                          decoration: _deco(context, 'Origen / Retiro'),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _clientPlantaCtrl,
                          style: TextStyle(color: context.palette.textPrimary, fontSize: 13.5),
                          decoration: _deco(context, 'Cliente / Planta *'),
                          validator: (v) => (v == null || v.trim().isEmpty) ? 'Requerido' : null,
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _destinationCtrl,
                          style: TextStyle(color: context.palette.textPrimary, fontSize: 13.5),
                          decoration: _deco(context, 'Destino Final *'),
                          validator: (v) => (v == null || v.trim().isEmpty) ? 'Requerido' : null,
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _tarifaCtrl,
                          keyboardType: TextInputType.number,
                          style: TextStyle(color: context.palette.textPrimary, fontSize: 13.5),
                          decoration: _deco(context, 'Tarifa Flete (\$) *'),
                          validator: (v) {
                            final parsed = NumberUtils.parseClpInt(v);
                            if (parsed == null || parsed <= 0) return 'Ingresa tarifa válida';
                            return null;
                          },
                        ),
                        const SizedBox(height: 12),

                        if (isContainerOp) ...[
                          TextFormField(
                            controller: _containerCtrl,
                            textCapitalization: TextCapitalization.characters,
                            style: TextStyle(color: context.palette.textPrimary, fontSize: 13.5),
                            decoration: _deco(context, 'Contenedor ISO 6346 (Opcional)'),
                          ),
                          const SizedBox(height: 12),
                        ],
                        Row(
                          children: [
                            Expanded(
                              child: TextFormField(
                                controller: _guideCtrl,
                                style: TextStyle(color: context.palette.textPrimary, fontSize: 13.5),
                                decoration: _deco(context, 'N° Guía (Opcional)'),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextFormField(
                                controller: _osNumberCtrl,
                                style: TextStyle(color: context.palette.textPrimary, fontSize: 13.5),
                                decoration: _deco(context, 'N° OS / OT (Opcional)'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        CheckboxListTile(
                          key: const Key('quick_dispatch_docs_pending_cb'),
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          controlAffinity: ListTileControlAffinity.leading,
                          activeColor: const Color(0xFFD97706),
                          title: Text(
                            'Documentos pendientes (completar en cabina)',
                            style: TextStyle(
                              color: context.palette.textPrimary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          value: _documentosPendientes,
                          onChanged: (v) => setState(() => _documentosPendientes = v ?? false),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: context.palette.textPrimary,
                            side: BorderSide(color: context.palette.borderSubtle),
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          onPressed: _pickScheduleDateTime,
                          icon: const Icon(Icons.schedule_rounded, size: 17),
                          label: Text(
                            'Programado: ${DateFormat('dd/MM/yyyy HH:mm').format(_fechaProgramada)} (24h)',
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(height: 20),
                        SizedBox(
                          height: 48,
                          child: ElevatedButton.icon(
                            key: const Key('quick_dispatch_submit_btn'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFFD97706),
                              foregroundColor: Colors.white,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                            onPressed: _isSubmitting ? null : _submitQuickDispatch,
                            icon: _isSubmitting
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                  )
                                : const Icon(Icons.send_rounded, size: 18),
                            label: const Text(
                              'Asignar y Enviar a Cabina',
                              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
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

// ═════════════════════════════════════════════════════════════════════════════
// 2. TORRE DE CONTROL RÁPIDA (100% .get() BAJO DEMANDA — 0 TIMERS, 0 SNAPSHOTS)
// ═════════════════════════════════════════════════════════════════════════════

class CabinQuickControlTowerScreen extends ConsumerStatefulWidget {
  const CabinQuickControlTowerScreen({super.key});

  @override
  ConsumerState<CabinQuickControlTowerScreen> createState() => _CabinQuickControlTowerScreenState();
}

class _CabinQuickControlTowerScreenState extends ConsumerState<CabinQuickControlTowerScreen> {
  final _searchCtrl = TextEditingController();
  bool _isLoading = true;
  String? _error;
  String? _loadedForEmpresa;
  DateTime? _lastUpdatedAt;

  List<VehicleModel> _tractors = const [];
  Map<String, UserModel> _driversByUid = const {};
  List<TripModel> _activeTrips = const [];
  Map<String, GpsUnit> _gpsByPlate = const {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final user = ref.read(currentUserProfileProvider).value;
      if (user != null) {
        unawaited(_refreshSnapshotOnce(userOverride: user));
      }
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  /// Snapshot único bajo demanda (`.get()` + 1-shot HTTP GPS con timeout <= 8s, 0 timers/polling).
  Future<void> _refreshSnapshotOnce({UserModel? userOverride}) async {
    final user = userOverride ?? ref.read(currentUserProfileProvider).value;
    if (!AdminCabinAccessPolicy.canAccessCabinOperationalModules(user)) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }
    final empId = user!.idEmpresa.trim();
    if (empId.isEmpty) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }
    _loadedForEmpresa = empId;

    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final repo = ref.read(adminRepositoryProvider);
      final now = DateTime.now();
      final monthStart = DateTime(now.year, now.month, 1);

      final results = await Future.wait<dynamic>([
        repo.getVehiclesOnce(empId),
        repo.getChoferesOnce(empId),
        repo.getMonthlyTripsRecords(empId, monthStart),
      ]);

      // Consulta GPS opcional 1-shot con timeout estricto (jamás bloquea la pantalla)
      final gpsMap = <String, GpsUnit>{};
      try {
        final gpsUnits = await ref
            .read(modoGpsServiceProvider)
            .fetchFleetData(idEmpresa: empId)
            .timeout(const Duration(seconds: 8));
        for (final u in gpsUnits) {
          final norm = TmsBackbone.normalizePlate(u.plate);
          if (norm.isNotEmpty) gpsMap[norm] = u;
        }
      } catch (_) {
        // Sin telemetría satelital configurada: mostrar operación Firestore normalmente.
      }

      if (!mounted) return;
      final vehicles = (results[0] as List<VehicleModel>)
          .where((v) => v.isUnidadMotorizadaActiva)
          .toList()
        ..sort((a, b) => a.patente.compareTo(b.patente));
      final drivers = results[1] as List<UserModel>;
      final tripRecords = results[2] as List<TimestampRecord<TripModel>>;
      final activeTrips = tripRecords
          .map((r) => r.model)
          .where((t) => t.status == 'En Ruta' || t.status == 'Programado')
          .toList();

      setState(() {
        _tractors = vehicles;
        _driversByUid = {for (final d in drivers) d.uid: d};
        _activeTrips = activeTrips;
        _gpsByPlate = gpsMap;
        _lastUpdatedAt = DateTime.now();
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = 'Error cargando Torre de Control: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final userAsync = ref.watch(currentUserProfileProvider);
    final user = userAsync.value;
    if (userAsync.isLoading && user == null) {
      return Scaffold(
        backgroundColor: context.palette.bgCanvas,
        body: Center(child: CircularProgressIndicator(color: context.palette.accent)),
      );
    }
    if (!AdminCabinAccessPolicy.canAccessCabinOperationalModules(user)) {
      return _buildUnauthorizedCabinModuleScaffold(context, 'Torre de Control rápida');
    }
    if (user != null && _loadedForEmpresa != user.idEmpresa.trim()) {
      _loadedForEmpresa = user.idEmpresa.trim();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_refreshSnapshotOnce(userOverride: user));
      });
    }

    final q = _searchCtrl.text.trim().toLowerCase();
    final filtered = q.isEmpty
        ? _tractors
        : _tractors.where((v) {
            final plate = v.patente.toLowerCase();
            final driver = (v.ocupadoPorNombre ?? '').toLowerCase();
            return plate.contains(q) || driver.contains(q);
          }).toList();

    final enRutaCount = _activeTrips.where((t) => t.status == 'En Ruta').length;
    final programadosCount = _activeTrips.where((t) => t.status == 'Programado').length;
    final enTallerCount = _tractors.where((v) => v.estadoOperativo == 'en_taller').length;

    return Scaffold(
      backgroundColor: context.palette.bgCanvas,
      appBar: AppBar(
        backgroundColor: context.palette.bgSidebar,
        foregroundColor: context.palette.textPrimary,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Torre de Control rápida', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800)),
            if (_lastUpdatedAt != null)
              Text(
                'Actualizado ${DateFormat('HH:mm').format(_lastUpdatedAt!)} · bajo demanda',
                style: TextStyle(color: context.palette.textMuted, fontSize: 10.5),
              ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Actualizar estado',
            onPressed: _isLoading ? null : _refreshSnapshotOnce,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: true,
        child: _isLoading
            ? Center(child: CircularProgressIndicator(color: context.palette.accent))
            : _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: context.palette.dangerText)),
                          const SizedBox(height: 12),
                          ElevatedButton.icon(
                            onPressed: _refreshSnapshotOnce,
                            icon: const Icon(Icons.refresh),
                            label: const Text('Reintentar'),
                          ),
                        ],
                      ),
                    ),
                  )
                : Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                        child: Column(
                          children: [
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                _pill(context, 'Flota: ${_tractors.length}', context.palette.bgSurfaceElevated, context.palette.textPrimary),
                                _pill(context, 'En Ruta: $enRutaCount', context.palette.successSoft, context.palette.successText),
                                _pill(context, 'Programados: $programadosCount', context.palette.infoSoft, context.palette.infoText),
                                if (enTallerCount > 0)
                                  _pill(context, 'Taller: $enTallerCount', context.palette.dangerSoft, context.palette.dangerText),
                              ],
                            ),
                            const SizedBox(height: 10),
                            TextField(
                              controller: _searchCtrl,
                              onChanged: (_) => setState(() {}),
                              style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
                              decoration: InputDecoration(
                                hintText: 'Buscar patente o conductor...',
                                hintStyle: TextStyle(color: context.palette.textMuted, fontSize: 12),
                                prefixIcon: Icon(Icons.search, size: 18, color: context.palette.textMuted),
                                filled: true,
                                fillColor: context.palette.bgSurfaceElevated,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                                isDense: true,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: filtered.isEmpty
                            ? Center(
                                child: Text(
                                  'Sin unidades para mostrar.',
                                  style: TextStyle(color: context.palette.textMuted),
                                ),
                              )
                            : ListView.separated(
                                padding: const EdgeInsets.fromLTRB(16, 6, 16, 20),
                                itemCount: filtered.length,
                                separatorBuilder: (_, _) => const SizedBox(height: 10),
                                itemBuilder: (ctx, i) {
                                  final v = filtered[i];
                                  final normPlate = TmsBackbone.normalizePlate(v.patente);
                                  final unitTrips = _activeTrips
                                      .where((t) => TmsBackbone.normalizePlate(t.vehicleId) == normPlate)
                                      .toList();
                                  final inRoute = unitTrips.where((t) => t.status == 'En Ruta').firstOrNull;
                                  final scheduled = unitTrips.where((t) => t.status == 'Programado').firstOrNull;
                                  final activeTrip = inRoute ?? scheduled;
                                  final gps = _gpsByPlate[normPlate];
                                  final driverName = activeTrip != null
                                      ? (_driversByUid[activeTrip.idChofer]?.nombre ?? v.ocupadoPorNombre ?? 'Conductor')
                                      : (v.ocupadoPorNombre ?? 'Sin conductor en jornada');

                                  final String statusText;
                                  final Color badgeBg;
                                  final Color badgeFg;
                                  if (v.estadoOperativo == 'en_taller') {
                                    statusText = 'En Taller';
                                    badgeBg = context.palette.dangerSoft;
                                    badgeFg = context.palette.dangerText;
                                  } else if (inRoute != null) {
                                    statusText = 'En Ruta';
                                    badgeBg = context.palette.successSoft;
                                    badgeFg = context.palette.successText;
                                  } else if (scheduled != null) {
                                    statusText = 'Programado';
                                    badgeBg = context.palette.infoSoft;
                                    badgeFg = context.palette.infoText;
                                  } else {
                                    statusText = 'Disponible';
                                    badgeBg = context.palette.bgSurfaceElevated;
                                    badgeFg = context.palette.textSecondary;
                                  }

                                  return Container(
                                    padding: const EdgeInsets.all(14),
                                    decoration: BoxDecoration(
                                      color: context.palette.bgSurface,
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(color: context.palette.borderSubtle),
                                    ),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                '${v.patente} · ${VehicleSpecCatalog.shortMotorizedSubtypeLabel(v.subtipoVehiculo)}',
                                                style: TextStyle(
                                                  color: context.palette.textPrimary,
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            _pill(ctx, statusText, badgeBg, badgeFg),
                                          ],
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          driverName,
                                          style: TextStyle(color: context.palette.textSecondary, fontSize: 12),
                                        ),
                                        if (activeTrip != null) ...[
                                          const SizedBox(height: 6),
                                          Text(
                                            activeTrip.displayRoute3Steps,
                                            style: TextStyle(
                                              color: context.palette.textPrimary,
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          if ((activeTrip.hitoActual ?? '').isNotEmpty)
                                            Text(
                                              'Hito: ${activeTrip.hitoActual} · ${DateFormat('HH:mm').format(activeTrip.fechaProgramada ?? activeTrip.startDate)}',
                                              style: TextStyle(color: context.palette.infoText, fontSize: 11.5),
                                            ),
                                        ],
                                        if (gps != null) ...[
                                          const SizedBox(height: 6),
                                          Text(
                                            'GPS: ${gps.speed.toStringAsFixed(0)} km/h · ${gps.isIgnitionOn == true ? 'Motor ON' : 'Detenido'}'
                                            '${(gps.currentGeofence ?? '').isNotEmpty ? ' · ${gps.currentGeofence}' : ''}'
                                            ' · ${DateFormat('HH:mm').format(gps.lastUpdate)}',
                                            style: TextStyle(color: context.palette.accentText, fontSize: 11.5, fontWeight: FontWeight.w600),
                                          ),
                                        ],
                                      ],
                                    ),
                                  );
                                },
                              ),
                      ),
                    ],
                  ),
      ),
    );
  }

  Widget _pill(BuildContext context, String label, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8)),
      child: Text(label, style: TextStyle(color: fg, fontSize: 11, fontWeight: FontWeight.w700)),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// 3. AVISOS MASIVOS (100% .get() BAJO DEMANDA — DISPARA FCM onAvisoMasivoPush)
// ═════════════════════════════════════════════════════════════════════════════

class CabinQuickAnnouncementsScreen extends ConsumerStatefulWidget {
  const CabinQuickAnnouncementsScreen({super.key});

  @override
  ConsumerState<CabinQuickAnnouncementsScreen> createState() => _CabinQuickAnnouncementsScreenState();
}

class _CabinQuickAnnouncementsScreenState extends ConsumerState<CabinQuickAnnouncementsScreen> {
  final _msgCtrl = TextEditingController();
  bool _isUrgent = false;
  bool _isLoading = true;
  bool _isSending = false;
  String? _error;
  String? _loadedForEmpresa;
  List<FleetMessageModel> _messages = const [];
  int _totalDrivers = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final user = ref.read(currentUserProfileProvider).value;
      if (user != null) {
        unawaited(_loadAnnouncementsOnce(userOverride: user));
      }
    });
  }

  @override
  void dispose() {
    _msgCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadAnnouncementsOnce({UserModel? userOverride}) async {
    final user = userOverride ?? ref.read(currentUserProfileProvider).value;
    if (!AdminCabinAccessPolicy.canAccessCabinOperationalModules(user)) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }
    final empId = user!.idEmpresa.trim();
    if (empId.isEmpty) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }
    _loadedForEmpresa = empId;

    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final repo = ref.read(adminRepositoryProvider);
      final results = await Future.wait<dynamic>([
        repo.getFleetAnnouncementsOnce(empId, limit: 25),
        repo.getChoferesOnce(empId),
      ]);
      if (!mounted) return;
      setState(() {
        _messages = results[0] as List<FleetMessageModel>;
        _totalDrivers = (results[1] as List<UserModel>).length;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = 'No se pudieron cargar los avisos: $e';
      });
    }
  }

  Future<void> _sendBroadcast() async {
    final text = _msgCtrl.text.trim();
    if (text.isEmpty) return;

    final user = ref.read(currentUserProfileProvider).value;
    if (!AdminCabinAccessPolicy.canAccessCabinOperationalModules(user)) return;

    setState(() => _isSending = true);
    try {
      await ref.read(fleetChatRepositoryProvider).sendTextMessage(
            companyId: user!.idEmpresa.trim(),
            channelType: 'announcements',
            senderId: user.uid,
            senderName: user.nombre.isNotEmpty ? user.nombre : 'Administrador',
            senderRole: 'ADMIN',
            content: text,
            type: MessageType.broadcast,
            isUrgent: _isUrgent,
          );
      AdminCacheSyncBus.notify(
        idEmpresa: user.idEmpresa.trim(),
        topics: const {AdminCacheTopic.anuncios},
      );
      if (!mounted) return;
      _msgCtrl.clear();
      setState(() => _isUrgent = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Comunicado masivo enviado a la flota.'),
          backgroundColor: Color(0xFF059669),
        ),
      );
      await _loadAnnouncementsOnce();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al enviar aviso: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final userAsync = ref.watch(currentUserProfileProvider);
    final user = userAsync.value;
    if (userAsync.isLoading && user == null) {
      return Scaffold(
        backgroundColor: context.palette.bgCanvas,
        body: Center(child: CircularProgressIndicator(color: context.palette.accent)),
      );
    }
    if (!AdminCabinAccessPolicy.canAccessCabinOperationalModules(user)) {
      return _buildUnauthorizedCabinModuleScaffold(context, 'Avisos Masivos');
    }
    if (user != null && _loadedForEmpresa != user.idEmpresa.trim()) {
      _loadedForEmpresa = user.idEmpresa.trim();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_loadAnnouncementsOnce(userOverride: user));
      });
    }

    return Scaffold(
      backgroundColor: context.palette.bgCanvas,
      appBar: AppBar(
        backgroundColor: context.palette.bgSidebar,
        foregroundColor: context.palette.textPrimary,
        title: const Text('Avisos Masivos', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        actions: [
          IconButton(
            tooltip: 'Actualizar avisos',
            onPressed: _isLoading ? null : _loadAnnouncementsOnce,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: true,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: context.palette.bgSurface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: context.palette.borderSubtle),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Emitir comunicado oficial',
                    style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.w800, fontSize: 14),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    key: const Key('quick_announcement_input'),
                    controller: _msgCtrl,
                    maxLines: 3,
                    style: TextStyle(color: context.palette.textPrimary, fontSize: 13.5),
                    decoration: InputDecoration(
                      hintText: 'Escribe el aviso para todos los conductores...',
                      hintStyle: TextStyle(color: context.palette.textMuted, fontSize: 12.5),
                      filled: true,
                      fillColor: context.palette.bgSurfaceElevated,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                    ),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: Text(
                      'Marcar como Urgente',
                      style: TextStyle(color: context.palette.textPrimary, fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                    value: _isUrgent,
                    activeThumbColor: Colors.redAccent,
                    onChanged: (v) => setState(() => _isUrgent = v),
                  ),
                  const SizedBox(height: 6),
                  SizedBox(
                    width: double.infinity,
                    height: 44,
                    child: ElevatedButton.icon(
                      key: const Key('quick_announcement_send_btn'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _isUrgent ? Colors.redAccent : const Color(0xFFD97706),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      onPressed: _isSending ? null : _sendBroadcast,
                      icon: _isSending
                          ? const SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                            )
                          : const Icon(Icons.campaign_rounded, size: 18),
                      label: const Text('Enviar Aviso a la Flota', style: TextStyle(fontWeight: FontWeight.bold)),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            Text(
              'COMUNICADOS RECIENTES (${_messages.length})',
              style: TextStyle(
                color: context.palette.textMuted,
                fontSize: 11,
                fontWeight: FontWeight.bold,
                letterSpacing: 1.0,
              ),
            ),
            const SizedBox(height: 10),
            if (_isLoading)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator(color: context.palette.accent)),
              )
            else if (_error != null)
              Text(_error!, style: TextStyle(color: context.palette.dangerText))
            else if (_messages.isEmpty)
              Padding(
                padding: const EdgeInsets.all(20),
                child: Center(
                  child: Text(
                    'Aún no se han enviado comunicados masivos.',
                    style: TextStyle(color: context.palette.textMuted, fontSize: 13),
                  ),
                ),
              )
            else
              ..._messages.map(
                (m) => Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: context.palette.bgSurface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: m.isUrgent
                          ? Colors.redAccent.withValues(alpha: 0.55)
                          : context.palette.borderSubtle,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (m.isUrgent) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.redAccent.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: const Text(
                                'URGENTE',
                                style: TextStyle(color: Colors.redAccent, fontSize: 10, fontWeight: FontWeight.w800),
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          Expanded(
                            child: Text(
                              m.senderName,
                              style: TextStyle(color: context.palette.textPrimary, fontSize: 12.5, fontWeight: FontWeight.w700),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            DateFormat('dd/MM HH:mm').format(m.createdAt),
                            style: TextStyle(color: context.palette.textMuted, fontSize: 11),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        m.content,
                        style: TextStyle(color: context.palette.textSecondary, fontSize: 13, height: 1.35),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Leído por ${m.readBy.length}${_totalDrivers > 0 ? ' / $_totalDrivers' : ''} conductores',
                        style: TextStyle(color: context.palette.infoText, fontSize: 11, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
