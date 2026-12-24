import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/core/utils/number_utils.dart';
import 'package:bitacora/core/utils/rut_validator.dart';
import 'admin_responsive_header.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../trips/domain/models/vehicle_spec_catalog.dart';
import '../../../trips/presentation/widgets/axle_schematic_widget.dart';
import '../../domain/models/client_tariff_model.dart';
import '../providers/admin_provider.dart';

class ClientesTarifarioView extends ConsumerStatefulWidget {
  const ClientesTarifarioView({super.key});

  @override
  ConsumerState<ClientesTarifarioView> createState() => _ClientesTarifarioViewState();
}

class _ClientesTarifarioViewState extends ConsumerState<ClientesTarifarioView> {
  final _searchCtrl = TextEditingController();
  final _razonSocialCtrl = TextEditingController();
  final _rutCtrl = TextEditingController();
  final _contactoNombreCtrl = TextEditingController();
  final _contactoTelefonoCtrl = TextEditingController();
  final _geocercasCtrl = TextEditingController();
  final _plazoPagoCtrl = TextEditingController();
  final _horasLibresCtrl = TextEditingController(text: '2.0');
  final _valorHoraCtrl = TextEditingController(text: '0');

  String _searchQuery = '';
  String? _selectedClientId;
  bool _isCreatingNew = false;
  bool _aplicaSobreestadia = false;
  List<ContractedRouteTariff> _tramos = [];
  bool _isSaving = false;

  final _clp = NumberFormat('#,##0', 'es_CL');

  @override
  void dispose() {
    _searchCtrl.dispose();
    _razonSocialCtrl.dispose();
    _rutCtrl.dispose();
    _contactoNombreCtrl.dispose();
    _contactoTelefonoCtrl.dispose();
    _geocercasCtrl.dispose();
    _plazoPagoCtrl.dispose();
    _horasLibresCtrl.dispose();
    _valorHoraCtrl.dispose();
    super.dispose();
  }

  void _selectClient(ClientTariffModel c) {
    setState(() {
      _selectedClientId = c.id;
      _isCreatingNew = false;
      _razonSocialCtrl.text = c.razonSocial;
      _rutCtrl.text = c.rut;
      _contactoNombreCtrl.text = c.contactoNombre;
      _contactoTelefonoCtrl.text = c.contactoTelefono;
      _geocercasCtrl.text = c.geocercasAsociadas.join(', ');
      _plazoPagoCtrl.text = c.plazoPagoDias != null ? '${c.plazoPagoDias}' : '';
      _aplicaSobreestadia = c.aplicaSobreestadia;
      _horasLibresCtrl.text = (c.horasLibresEspera ?? c.horasLibresSobreestadia).toDouble().toStringAsFixed(1);
      _valorHoraCtrl.text = (c.tarifaSobreestadiaHora ?? c.valorHoraSobreestadia).toDouble().toStringAsFixed(0);
      _tramos = List<ContractedRouteTariff>.from(c.tramosContratados);
    });
  }

  void _startNewClient() {
    setState(() {
      _selectedClientId = null;
      _isCreatingNew = true;
      _razonSocialCtrl.clear();
      _rutCtrl.clear();
      _contactoNombreCtrl.clear();
      _contactoTelefonoCtrl.clear();
      _geocercasCtrl.clear();
      _plazoPagoCtrl.clear();
      _aplicaSobreestadia = false;
      _horasLibresCtrl.text = '2.0';
      _valorHoraCtrl.text = '0';
      _tramos = [];
    });
  }

  Future<void> _saveClient(String idEmpresa) async {
    final razon = _razonSocialCtrl.text.trim();
    if (razon.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Ingresa la Razón Social del cliente.'), backgroundColor: Colors.orange),
      );
      return;
    }

    final rutError = RutValidator.validateField(_rutCtrl.text, required: false);
    if (rutError != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(rutError), backgroundColor: Colors.red),
      );
      return;
    }
    final formattedRut = _rutCtrl.text.trim().isEmpty ? '' : RutValidator.format(_rutCtrl.text);
    _rutCtrl.text = formattedRut;

    setState(() => _isSaving = true);
    try {
      final docId = _selectedClientId ?? const Uuid().v4();
      final geocercas = _geocercasCtrl.text
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      final parsedPlazo = int.tryParse(_plazoPagoCtrl.text.trim());
      final parsedHorasLibres =
          double.tryParse(_horasLibresCtrl.text.replaceAll(',', '.')) ?? 2.0;
      final parsedTarifaHora =
          double.tryParse(_valorHoraCtrl.text.replaceAll('.', '').replaceAll(',', '.')) ?? 0.0;
      final model = ClientTariffModel(
        id: docId,
        idEmpresa: idEmpresa,
        razonSocial: razon,
        rut: formattedRut,
        contactoNombre: _contactoNombreCtrl.text.trim(),
        contactoTelefono: _contactoTelefonoCtrl.text.trim(),
        geocercasAsociadas: geocercas,
        aplicaSobreestadia: _aplicaSobreestadia,
        horasLibresSobreestadia: parsedHorasLibres,
        valorHoraSobreestadia: parsedTarifaHora,
        plazoPagoDias: (parsedPlazo != null && parsedPlazo > 0) ? parsedPlazo : null,
        horasLibresEspera: parsedHorasLibres,
        tarifaSobreestadiaHora: parsedTarifaHora,
        tramosContratados: _tramos,
      );

      final savedId = await ref.read(adminRepositoryProvider).saveClientTariff(model);

      if (mounted) {
        setState(() {
          _selectedClientId = savedId;
          _isCreatingNew = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Cliente y tarifario guardados correctamente.'), backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al guardar cliente: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _deleteClient(String docId, String razonSocial) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ctx.palette.bgSurface,
        title: Text('Eliminar Cliente', style: TextStyle(color: ctx.palette.textPrimary)),
        content: Text(
          '¿Seguro que deseas eliminar a "$razonSocial" y sus tramos contratados?',
          style: TextStyle(color: ctx.palette.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancelar', style: TextStyle(color: ctx.palette.textSecondary)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: ctx.palette.dangerText,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );

    if (confirm != true) return;
    final idEmpresa = (ref.read(currentUserProfileProvider).value?.idEmpresa ?? '').trim();
    if (idEmpresa.isEmpty) return;
    await ref.read(adminRepositoryProvider).deleteClientTariff(
          idEmpresa: idEmpresa,
          clientId: docId,
        );
    if (mounted) {
      setState(() {
        _selectedClientId = null;
        _isCreatingNew = false;
      });
    }
  }

  Future<void> _showTramoDialog({ContractedRouteTariff? existing, int? index}) async {
    final formKey = GlobalKey<FormState>();
    final nombreCtrl = TextEditingController(text: existing?.nombreTramo ?? '');
    final origenCtrl = TextEditingController(text: existing?.origen ?? '');
    final plantaCtrl = TextEditingController(text: existing?.clientePlanta ?? '');
    final destinoCtrl = TextEditingController(text: existing?.destino ?? '');
    final tarifaCtrl = TextEditingController(text: existing != null ? existing.tarifaFlete.toStringAsFixed(0) : '');
    final comisionCtrl =
        TextEditingController(text: existing != null ? existing.comisionConductor.toStringAsFixed(0) : '');
    final peajesCtrl = TextEditingController(text: existing != null ? existing.peajesEstimados.toStringAsFixed(0) : '');
    final kmEstimadosCtrl = TextEditingController(
      text: ContractedRouteTariff.formatKmEstimados(existing?.kmEstimados),
    );
    String tipoOperacion = existing?.tipoOperacion ?? 'carga_general';
    String? traccionReq = VehicleSpecCatalog.traccionesRequeridas.contains(existing?.traccionRequerida)
        ? existing!.traccionRequerida
        : null;
    String? subtipoRamplaReq = VehicleSpecCatalog.subtiposRampla.contains(existing?.subtipoRamplaRequerido)
        ? existing!.subtipoRamplaRequerido
        : null;
    String? ejesRamplaReq = VehicleSpecCatalog.configuracionesEjesMop.containsKey(existing?.ejesRamplaRequeridos)
        ? existing!.ejesRamplaRequeridos
        : null;
    String? capContenedorReq =
        VehicleSpecCatalog.configuracionesContenedor.contains(existing?.capacidadContenedorRequerida)
            ? existing!.capacidadContenedorRequerida
            : null;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: ctx.palette.bgSurface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(
            existing == null ? 'Nuevo Tramo Contratado' : 'Editar Tramo Contratado',
            style: TextStyle(color: ctx.palette.textPrimary, fontWeight: FontWeight.bold),
          ),
          content: SizedBox(
            width: adminResponsiveDialogWidth(ctx, 520),
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _field(ctx, nombreCtrl, 'Nombre del Tramo *', required: true),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: tipoOperacion,
                      dropdownColor: ctx.palette.bgSurface,
                      style: TextStyle(color: ctx.palette.textPrimary),
                      decoration: _inputDeco(ctx, 'Tipo de Operación'),
                      items: const [
                        DropdownMenuItem(value: 'importacion', child: Text('Importación')),
                        DropdownMenuItem(value: 'exportacion', child: Text('Exportación')),
                        DropdownMenuItem(value: 'carga_general', child: Text('Carga General')),
                      ],
                      onChanged: (v) {
                        if (v != null) setDialogState(() => tipoOperacion = v);
                      },
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(child: _field(ctx, origenCtrl, 'Origen', required: false)),
                        const SizedBox(width: 10),
                        Expanded(child: _field(ctx, plantaCtrl, 'Cliente / Planta', required: false)),
                      ],
                    ),
                    const SizedBox(height: 12),
                    _field(ctx, destinoCtrl, 'Destino Final *', required: true),
                    const SizedBox(height: 12),
                    AdminResponsiveFormRow(
                      children: [
                        _field(
                          ctx,
                          tarifaCtrl,
                          'Tarifa Flete (\$)',
                          required: true,
                          isNumber: true,
                        ),
                        _field(
                          ctx,
                          peajesCtrl,
                          'Peajes Est. (\$)',
                          required: false,
                          isNumber: true,
                        ),
                        TextFormField(
                          controller: kmEstimadosCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          inputFormatters: const [DecimalTextInputFormatter()],
                          style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13.5),
                          decoration: _inputDeco(ctx, 'KM Estimados (Total)'),
                          validator: (v) {
                            if (v == null || v.trim().isEmpty) return null;
                            if (ContractedRouteTariff.parseKmEstimados(v) == null) {
                              return 'KM inválidos (ej: 274,2)';
                            }
                            return null;
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: comisionCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13.5),
                      decoration: _inputDeco(ctx, 'Comisión Fija Tramo (\$) — Opcional').copyWith(
                        helperText:
                            'Déjalo vacío para aplicar el % del conductor o empresa. Si ingresas un monto, reemplaza cualquier %.',
                        helperMaxLines: 2,
                        helperStyle: TextStyle(color: ctx.palette.textSecondary, fontSize: 11),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Theme(
                      data: Theme.of(ctx).copyWith(dividerColor: Colors.transparent),
                      child: ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        childrenPadding: const EdgeInsets.only(top: 8),
                        initiallyExpanded: traccionReq != null ||
                            subtipoRamplaReq != null ||
                            ejesRamplaReq != null ||
                            capContenedorReq != null,
                        title: Text(
                          'Requisitos de Equipo del Cliente (Opcional)',
                          style: TextStyle(
                            color: ctx.palette.textPrimary,
                            fontSize: 12.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: DropdownButtonFormField<String?>(
                                  isExpanded: true,
                                  initialValue: traccionReq,
                                  dropdownColor: ctx.palette.bgSurface,
                                  style: TextStyle(color: ctx.palette.textPrimary, fontSize: 12.5),
                                  decoration: _inputDeco(ctx, 'Tracción Requerida'),
                                  items: [
                                    const DropdownMenuItem<String?>(value: null, child: Text('Cualquiera')),
                                    ...VehicleSpecCatalog.traccionesRequeridas.map((s) {
                                      final code = s.contains('4x2') ? '4x2' : (s.contains('Solo 6x4') ? '6x4' : '6x2');
                                      return DropdownMenuItem<String?>(
                                        value: s,
                                        child: Row(
                                          children: [
                                            TractorAxleSchematic(traccion: code, compact: true),
                                            const SizedBox(width: 6),
                                            Expanded(child: Text(s, overflow: TextOverflow.ellipsis)),
                                          ],
                                        ),
                                      );
                                    }),
                                  ],
                                  onChanged: (v) => setDialogState(() => traccionReq = v),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: DropdownButtonFormField<String?>(
                                  isExpanded: true,
                                  initialValue: subtipoRamplaReq,
                                  dropdownColor: ctx.palette.bgSurface,
                                  style: TextStyle(color: ctx.palette.textPrimary, fontSize: 12.5),
                                  decoration: _inputDeco(ctx, 'Tipo de Rampla'),
                                  items: [
                                    const DropdownMenuItem<String?>(value: null, child: Text('Cualquiera')),
                                    ...VehicleSpecCatalog.subtiposRampla.map(
                                      (s) => DropdownMenuItem<String?>(
                                        value: s,
                                        child: Text(s, overflow: TextOverflow.ellipsis),
                                      ),
                                    ),
                                  ],
                                  onChanged: (v) => setDialogState(() => subtipoRamplaReq = v),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: DropdownButtonFormField<String?>(
                                  isExpanded: true,
                                  initialValue: ejesRamplaReq,
                                  dropdownColor: ctx.palette.bgSurface,
                                  style: TextStyle(color: ctx.palette.textPrimary, fontSize: 12.5),
                                  decoration: _inputDeco(ctx, 'Ejes Rampla (MOP)'),
                                  items: [
                                    const DropdownMenuItem<String?>(value: null, child: Text('Cualquiera')),
                                    ...VehicleSpecCatalog.configuracionesEjesMop.entries.map(
                                      (e) => DropdownMenuItem<String?>(
                                        value: e.key,
                                        child: Row(
                                          children: [
                                            TrailerAxleSchematic(mopCode: e.key, compact: true),
                                            const SizedBox(width: 6),
                                            Expanded(
                                              child: Text(
                                                VehicleSpecCatalog.configuracionesEjesMopShort[e.key] ?? e.key,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                  onChanged: (v) => setDialogState(() => ejesRamplaReq = v),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: DropdownButtonFormField<String?>(
                                  isExpanded: true,
                                  initialValue: capContenedorReq,
                                  dropdownColor: ctx.palette.bgSurface,
                                  style: TextStyle(color: ctx.palette.textPrimary, fontSize: 12.5),
                                  decoration: _inputDeco(ctx, 'Capacidad Contenedor'),
                                  items: [
                                    const DropdownMenuItem<String?>(value: null, child: Text('Cualquiera')),
                                    ...VehicleSpecCatalog.configuracionesContenedor
                                        .map((s) => DropdownMenuItem<String?>(value: s, child: Text(s))),
                                  ],
                                  onChanged: (v) => setDialogState(() => capContenedorReq = v),
                                ),
                              ),
                            ],
                          ),
                          if (traccionReq != null || ejesRamplaReq != null || capContenedorReq != null) ...[
                            const SizedBox(height: 10),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: ctx.palette.bgSurfaceElevated,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: ctx.palette.borderSubtle),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Vista Previa de Requisitos',
                                    style: TextStyle(
                                      color: ctx.palette.textPrimary,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 12,
                                    runSpacing: 8,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      if (traccionReq != null)
                                        Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            TractorAxleSchematic(
                                              traccion: traccionReq!.contains('4x2')
                                                  ? '4x2'
                                                  : (traccionReq!.contains('Solo 6x4') ? '6x4' : '6x2'),
                                              compact: true,
                                            ),
                                            const SizedBox(height: 2),
                                            Text(traccionReq!, style: TextStyle(color: ctx.palette.textSecondary, fontSize: 10)),
                                          ],
                                        ),
                                      if (ejesRamplaReq != null)
                                        Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            TrailerAxleSchematic(mopCode: ejesRamplaReq, compact: true),
                                            const SizedBox(height: 2),
                                            Text(
                                              VehicleSpecCatalog.configuracionesEjesMopShort[ejesRamplaReq] ?? ejesRamplaReq!,
                                              style: TextStyle(color: ctx.palette.textSecondary, fontSize: 10),
                                            ),
                                          ],
                                        ),
                                      if (capContenedorReq != null)
                                        ContainerLoadSchematic(configurations: [capContenedorReq!]),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'Despacho Central advertirá (sin bloquear) si la unidad asignada no cumple estos requisitos.',
                                    style: TextStyle(color: ctx.palette.textMuted, fontSize: 10),
                                  ),
                                ],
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
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Cancelar', style: TextStyle(color: ctx.palette.textSecondary)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: ctx.palette.accent,
                foregroundColor: Theme.of(ctx).brightness == Brightness.dark
                    ? const Color(0xFF090A0D)
                    : Colors.white,
              ),
              onPressed: () {
                if (!formKey.currentState!.validate()) return;
                final tramo = ContractedRouteTariff(
                  id: existing?.id ?? const Uuid().v4(),
                  nombreTramo: nombreCtrl.text.trim(),
                  origen: origenCtrl.text.trim(),
                  clientePlanta: plantaCtrl.text.trim(),
                  destino: destinoCtrl.text.trim(),
                  tipoOperacion: tipoOperacion,
                  tarifaFlete: double.tryParse(tarifaCtrl.text.replaceAll('.', '').replaceAll(',', '.')) ?? 0.0,
                  comisionConductor:
                      double.tryParse(comisionCtrl.text.replaceAll('.', '').replaceAll(',', '.')) ?? 0.0,
                  peajesEstimados: double.tryParse(peajesCtrl.text.replaceAll('.', '').replaceAll(',', '.')) ?? 0.0,
                  kmEstimados: ContractedRouteTariff.parseKmEstimados(kmEstimadosCtrl.text),
                  traccionRequerida: traccionReq,
                  subtipoRamplaRequerido: subtipoRamplaReq,
                  ejesRamplaRequeridos: ejesRamplaReq,
                  capacidadContenedorRequerida: capContenedorReq,
                );
                setState(() {
                  if (index != null) {
                    _tramos[index] = tramo;
                  } else {
                    _tramos.add(tramo);
                  }
                });
                Navigator.pop(ctx);
              },
              child: const Text('Aplicar Tramo'),
            ),
          ],
        ),
      ),
    );

    nombreCtrl.dispose();
    origenCtrl.dispose();
    plantaCtrl.dispose();
    destinoCtrl.dispose();
    tarifaCtrl.dispose();
    comisionCtrl.dispose();
    peajesCtrl.dispose();
    kmEstimadosCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProfileProvider).value;
    if (user == null || user.idEmpresa.isEmpty) {
      return Center(child: CircularProgressIndicator(color: context.palette.accent));
    }

    final isCompact = MediaQuery.of(context).size.width < 980;
    final clientsAsync = ref.watch(companyClientsProvider(user.idEmpresa));

    return Padding(
      padding: EdgeInsets.all(isCompact ? 16 : 28),
      child: clientsAsync.when(
        loading: () => Center(child: CircularProgressIndicator(color: context.palette.accent)),
        error: (error, _) => Center(
          child: Text(
            'Error cargando clientes: $error',
            style: TextStyle(color: context.palette.dangerText),
          ),
        ),
        data: (allClients) {
          final filtered = _searchQuery.isEmpty
              ? allClients
              : allClients.where((c) {
                  final q = _searchQuery.toLowerCase();
                  return c.razonSocial.toLowerCase().contains(q) ||
                      c.rut.toLowerCase().contains(q) ||
                      c.contactoNombre.toLowerCase().contains(q);
                }).toList();

          final leftPanel = _buildLeftList(context, filtered);
          final rightPanel = _buildRightEditor(context, user.idEmpresa);

          if (isCompact) {
            return Column(
              children: [
                Expanded(flex: 4, child: leftPanel),
                const SizedBox(height: 16),
                Expanded(flex: 6, child: rightPanel),
              ],
            );
          }

          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: 340, child: leftPanel),
              const SizedBox(width: 24),
              Expanded(child: rightPanel),
            ],
          );
        },
      ),
    );
  }

  Widget _buildLeftList(BuildContext context, List<ClientTariffModel> clients) {
    return Container(
      decoration: BoxDecoration(
        color: context.palette.bgSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.palette.borderSubtle),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Clientes & Tarifario',
                      style: TextStyle(
                        color: context.palette.textPrimary,
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: context.palette.accent,
                        foregroundColor: Theme.of(context).brightness == Brightness.dark
                            ? const Color(0xFF090A0D)
                            : Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      onPressed: _startNewClient,
                      icon: const Icon(Icons.add, size: 16),
                      label: const Text('Nuevo Cliente', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _searchCtrl,
                  onChanged: (v) => setState(() => _searchQuery = v.trim()),
                  style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
                  decoration: InputDecoration(
                    hintText: 'Buscar cliente, RUT o contacto...',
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
          Divider(color: context.palette.borderSubtle, height: 1),
          Expanded(
            child: clients.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'Sin clientes registrados en tu empresa.\nPulsa "+ Nuevo Cliente" para crear el primero.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: context.palette.textMuted, fontSize: 13),
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(10),
                    itemCount: clients.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (ctx, i) {
                      final c = clients[i];
                      final selected = c.id == _selectedClientId && !_isCreatingNew;
                      return InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => _selectClient(c),
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: selected ? context.palette.accentSoft : context.palette.bgSurfaceElevated,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: selected ? context.palette.accent : context.palette.borderSubtle,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                c.razonSocial,
                                style: TextStyle(
                                  color: context.palette.textPrimary,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (c.rut.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(c.rut, style: TextStyle(color: context.palette.textSecondary, fontSize: 11.5)),
                              ],
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                children: [
                                  _miniBadge(
                                    context,
                                    '${c.tramosContratados.length} tramos',
                                    context.palette.infoSoft,
                                    context.palette.infoText,
                                  ),
                                  if (c.aplicaSobreestadia)
                                    _miniBadge(
                                      context,
                                      'Demurrage',
                                      context.palette.accentSoft,
                                      context.palette.accentText,
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildRightEditor(BuildContext context, String idEmpresa) {
    if (!_isCreatingNew && _selectedClientId == null) {
      return Container(
        decoration: BoxDecoration(
          color: context.palette.bgSurface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: context.palette.borderSubtle),
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.business_center_outlined, size: 52, color: context.palette.textMuted),
              const SizedBox(height: 12),
              Text(
                'Selecciona un cliente o crea uno nuevo',
                style: TextStyle(color: context.palette.textPrimary, fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Text(
                'Administra datos comerciales, reglas de sobreestadía y tarifas por tramo.',
                style: TextStyle(color: context.palette.textSecondary, fontSize: 13),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: context.palette.bgSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.palette.borderSubtle),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  _isCreatingNew ? 'Nuevo Cliente & Tarifario' : 'Ficha de Cliente & Tarifario',
                  style: TextStyle(
                    color: context.palette.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Row(
                  children: [
                    if (!_isCreatingNew && _selectedClientId != null)
                      TextButton.icon(
                        onPressed: () => _deleteClient(_selectedClientId!, _razonSocialCtrl.text.trim()),
                        icon: Icon(Icons.delete_outline, size: 17, color: context.palette.dangerText),
                        label: Text('Eliminar', style: TextStyle(color: context.palette.dangerText)),
                      ),
                    const SizedBox(width: 8),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: context.palette.accent,
                        foregroundColor: Theme.of(context).brightness == Brightness.dark
                            ? const Color(0xFF090A0D)
                            : Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      onPressed: _isSaving ? null : () => _saveClient(idEmpresa),
                      icon: _isSaving
                          ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.save_outlined, size: 17),
                      label: const Text('Guardar Cliente', style: TextStyle(fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Divider(color: context.palette.borderSubtle, height: 1),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Text(
                  'DATOS GENERALES',
                  style: TextStyle(
                    color: context.palette.textMuted,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1.1,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(flex: 3, child: _field(context, _razonSocialCtrl, 'Razón Social *', required: true)),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: Focus(
                        onFocusChange: (hasFocus) {
                          if (!hasFocus && _rutCtrl.text.trim().isNotEmpty && RutValidator.isValid(_rutCtrl.text)) {
                            _rutCtrl.text = RutValidator.format(_rutCtrl.text);
                          }
                        },
                        child: TextFormField(
                          controller: _rutCtrl,
                          keyboardType: TextInputType.text,
                          style: TextStyle(color: context.palette.textPrimary, fontSize: 13.5),
                          decoration: _inputDeco(context, 'RUT (ej: 76.543.210-3)'),
                          autovalidateMode: AutovalidateMode.onUserInteraction,
                          validator: (v) => RutValidator.validateField(v, required: false),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(child: _field(context, _contactoNombreCtrl, 'Nombre Contacto', required: false)),
                    const SizedBox(width: 12),
                    Expanded(child: _field(context, _contactoTelefonoCtrl, 'Teléfono Contacto', required: false)),
                  ],
                ),
                const SizedBox(height: 12),
                _field(
                  context,
                  _geocercasCtrl,
                  'Geocercas Asociadas (separadas por coma)',
                  required: false,
                ),
                const SizedBox(height: 22),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: context.palette.bgSurfaceElevated,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: context.palette.borderSubtle),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          'Aplica Sobreestadía (Demurrage)',
                          style: TextStyle(
                            color: context.palette.textPrimary,
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                          ),
                        ),
                        subtitle: Text(
                          'Define horas libres de espera en planta/puerto y valor neto por hora adicional.',
                          style: TextStyle(color: context.palette.textSecondary, fontSize: 12),
                        ),
                        value: _aplicaSobreestadia,
                        activeThumbColor: context.palette.accent,
                        onChanged: (v) => setState(() => _aplicaSobreestadia = v),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: _field(
                              context,
                              _plazoPagoCtrl,
                              'Plazo Pago Pactado (días, ej: 15 / 30 / 45)',
                              required: false,
                              isNumber: true,
                            ),
                          ),
                        ],
                      ),
                      if (_aplicaSobreestadia) ...[
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: _field(
                                context,
                                _horasLibresCtrl,
                                'Horas Libres Espera (h)',
                                required: false,
                                isNumber: true,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: _field(
                                context,
                                _valorHoraCtrl,
                                'Tarifa Sobreestadía / Hora Neto (\$)',
                                required: false,
                                isNumber: true,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'TRAMOS CONTRATADOS (${_tramos.length})',
                      style: TextStyle(
                        color: context.palette.textMuted,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 1.1,
                      ),
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: context.palette.accentText,
                        side: BorderSide(color: context.palette.accent),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      onPressed: () => _showTramoDialog(),
                      icon: const Icon(Icons.add_road_outlined, size: 16),
                      label: const Text('Agregar Tramo', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (_tramos.isEmpty)
                  Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: context.palette.bgSurfaceElevated,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: context.palette.borderSubtle),
                    ),
                    child: Center(
                      child: Text(
                        'Aún no hay tramos contratados para este cliente.',
                        style: TextStyle(color: context.palette.textMuted, fontSize: 13),
                      ),
                    ),
                  )
                else
                  ..._tramos.asMap().entries.map((entry) {
                    final i = entry.key;
                    final t = entry.value;
                    final opLabel = switch (t.tipoOperacion) {
                      'importacion' => 'Importación',
                      'exportacion' => 'Exportación',
                      _ => 'Carga General',
                    };
                    return Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: context.palette.bgSurfaceElevated,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: context.palette.borderSubtle),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(
                                      t.nombreTramo,
                                      style: TextStyle(
                                        color: context.palette.textPrimary,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 14,
                                      ),
                                    ),
                                    _miniBadge(context, opLabel, context.palette.infoSoft, context.palette.infoText),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  [
                                    if (t.origen.isNotEmpty) t.origen,
                                    if (t.clientePlanta.isNotEmpty) t.clientePlanta,
                                    t.destino,
                                  ].join(' → '),
                                  style: TextStyle(color: context.palette.textSecondary, fontSize: 12),
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 14,
                                  runSpacing: 4,
                                  children: [
                                    Text(
                                      'Tarifa: \$${_clp.format(t.tarifaFlete)}',
                                      style: TextStyle(
                                        color: context.palette.successText,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 12.5,
                                        fontFeatures: const [FontFeature.tabularFigures()],
                                      ),
                                    ),
                                    Text(
                                      'Comisión: \$${_clp.format(t.comisionConductor)}',
                                      style: TextStyle(
                                        color: context.palette.textPrimary,
                                        fontSize: 12,
                                        fontFeatures: const [FontFeature.tabularFigures()],
                                      ),
                                    ),
                                    Text(
                                      'Peajes est.: \$${_clp.format(t.peajesEstimados)}',
                                      style: TextStyle(
                                        color: context.palette.textSecondary,
                                        fontSize: 12,
                                        fontFeatures: const [FontFeature.tabularFigures()],
                                      ),
                                    ),
                                    if (t.kmEstimados != null && t.kmEstimados! > 0)
                                      Text(
                                        'KM est.: ${ContractedRouteTariff.formatKmEstimados(t.kmEstimados)} km',
                                        style: TextStyle(
                                          color: context.palette.infoText,
                                          fontWeight: FontWeight.w600,
                                          fontSize: 12,
                                          fontFeatures: const [FontFeature.tabularFigures()],
                                        ),
                                      ),
                                  ],
                                ),
                                if (t.traccionRequerida != null ||
                                    t.subtipoRamplaRequerido != null ||
                                    t.ejesRamplaRequeridos != null ||
                                    t.capacidadContenedorRequerida != null) ...[
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    children: [
                                      if (t.traccionRequerida != null)
                                        _miniBadge(context, 'Tracción: ${t.traccionRequerida}',
                                            context.palette.accentSoft, context.palette.accentText),
                                      if (t.subtipoRamplaRequerido != null)
                                        _miniBadge(context, t.subtipoRamplaRequerido!,
                                            context.palette.accentSoft, context.palette.accentText),
                                      if (t.ejesRamplaRequeridos != null)
                                        _miniBadge(
                                          context,
                                          'MOP: ${VehicleSpecCatalog.configuracionesEjesMopShort[t.ejesRamplaRequeridos] ?? t.ejesRamplaRequeridos}',
                                          context.palette.accentSoft,
                                          context.palette.accentText,
                                        ),
                                      if (t.capacidadContenedorRequerida != null)
                                        _miniBadge(context, 'Cont.: ${t.capacidadContenedorRequerida}',
                                            context.palette.accentSoft, context.palette.accentText),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                          IconButton(
                            icon: Icon(Icons.edit_outlined, size: 18, color: context.palette.textSecondary),
                            onPressed: () => _showTramoDialog(existing: t, index: i),
                          ),
                          IconButton(
                            icon: Icon(Icons.delete_outline, size: 18, color: context.palette.dangerText),
                            onPressed: () => setState(() => _tramos.removeAt(i)),
                          ),
                        ],
                      ),
                    );
                  }),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _miniBadge(BuildContext context, String text, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(6)),
      child: Text(text, style: TextStyle(color: fg, fontSize: 10.5, fontWeight: FontWeight.bold)),
    );
  }

  InputDecoration _inputDeco(BuildContext context, String label) {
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

  Widget _field(
    BuildContext context,
    TextEditingController ctrl,
    String label, {
    required bool required,
    bool isNumber = false,
  }) {
    return TextFormField(
      controller: ctrl,
      keyboardType: isNumber ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.text,
      style: TextStyle(color: context.palette.textPrimary, fontSize: 13.5),
      decoration: _inputDeco(context, label),
      validator: required ? (v) => v == null || v.trim().isEmpty ? 'Requerido' : null : null,
    );
  }
}

