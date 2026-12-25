import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/core/utils/number_utils.dart';
import 'package:bitacora/core/utils/rut_validator.dart';
import 'admin_responsive_header.dart';
import 'dispatch_route_tariff_selector.dart';
import 'tariff_commercial_conditions_section.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_spec_catalog.dart';
import '../../../trips/presentation/widgets/axle_schematic_widget.dart';
import '../../domain/models/client_tariff_model.dart';
import '../../domain/services/route_tariff_capture_service.dart';
import '../../domain/services/tariff_commercial_rules_service.dart';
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
  final _horasLibresCtrl = TextEditingController(text: '2');
  final _valorHoraCtrl = TextEditingController(text: '0');
  final _falsoPosCtrl = TextEditingController(text: '0');
  final _falsoFleteCtrl = TextEditingController(text: '0');

  String _searchQuery = '';
  String? _selectedClientId;
  bool _isCreatingNew = false;
  String _globalTipoCalculo = TariffCommercialConditions.modoClp;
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
    _falsoPosCtrl.dispose();
    _falsoFleteCtrl.dispose();
    super.dispose();
  }

  void _selectClient(ClientTariffModel c) {
    final cond = c.effectiveGlobalConditions;
    setState(() {
      _selectedClientId = c.id;
      _isCreatingNew = false;
      _razonSocialCtrl.text = c.razonSocial;
      _rutCtrl.text = c.rut;
      _contactoNombreCtrl.text = c.contactoNombre;
      _contactoTelefonoCtrl.text = c.contactoTelefono;
      _geocercasCtrl.text = c.geocercasAsociadas.join(', ');
      _plazoPagoCtrl.text = c.plazoPagoDias != null ? '${c.plazoPagoDias}' : '';
      _globalTipoCalculo = cond.tipoCalculo;
      _horasLibresCtrl.text = formatCommercialConditionValue(
        cond.horasLibresSobreEstadia,
        allowDecimal: true,
      );
      _valorHoraCtrl.text = formatCommercialConditionValue(
        cond.sobreEstadiaValor,
        allowDecimal: cond.isPorcentaje,
      );
      _falsoPosCtrl.text = formatCommercialConditionValue(
        cond.falsoPosicionamientoValor,
        allowDecimal: cond.isPorcentaje,
      );
      _falsoFleteCtrl.text = formatCommercialConditionValue(
        cond.falsoFleteValor,
        allowDecimal: cond.isPorcentaje,
      );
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
      _globalTipoCalculo = TariffCommercialConditions.modoClp;
      _horasLibresCtrl.text = '2';
      _valorHoraCtrl.text = '0';
      _falsoPosCtrl.text = '0';
      _falsoFleteCtrl.text = '0';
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

    final isPct = _globalTipoCalculo == TariffCommercialConditions.modoPorcentaje;
    final parsedHorasLibres =
        NumberUtils.parseClDecimal(_horasLibresCtrl.text, allowNegative: false) ?? 2.0;
    final parsedSobreEstadia = parseCommercialConditionInput(_valorHoraCtrl.text, isPorcentaje: isPct);
    final parsedFalsoPos = parseCommercialConditionInput(_falsoPosCtrl.text, isPorcentaje: isPct);
    final parsedFalsoFlete = parseCommercialConditionInput(_falsoFleteCtrl.text, isPorcentaje: isPct);

    final condErrors = [
      if (parsedSobreEstadia == null) 'Sobre-estadía inválida',
      if (parsedFalsoPos == null) 'Falso Posicionamiento inválido',
      if (parsedFalsoFlete == null) 'Falso Flete inválido',
      TariffCommercialRulesService.validateConditionValue(
        parsedValue: parsedSobreEstadia,
        isPorcentaje: isPct,
        fieldLabel: 'Sobre-estadía',
      ),
      TariffCommercialRulesService.validateConditionValue(
        parsedValue: parsedFalsoPos,
        isPorcentaje: isPct,
        fieldLabel: 'Falso Posicionamiento',
      ),
      TariffCommercialRulesService.validateConditionValue(
        parsedValue: parsedFalsoFlete,
        isPorcentaje: isPct,
        fieldLabel: 'Falso Flete',
      ),
    ].whereType<String>().toList();

    if (condErrors.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(condErrors.first), backgroundColor: Colors.orange),
      );
      return;
    }

    final condiciones = TariffCommercialConditions(
      tipoCalculo: _globalTipoCalculo,
      horasLibresSobreEstadia: parsedHorasLibres,
      sobreEstadiaValor: parsedSobreEstadia ?? 0.0,
      falsoPosicionamientoValor: parsedFalsoPos ?? 0.0,
      falsoFleteValor: parsedFalsoFlete ?? 0.0,
    );
    final double legacyValorHoraClp = condiciones.isClp ? condiciones.sobreEstadiaValor : 0.0;
    final bool aplicaSobreestadia = condiciones.sobreEstadiaValor > 0;

    setState(() => _isSaving = true);
    try {
      final docId = _selectedClientId ?? const Uuid().v4();
      final geocercas = _geocercasCtrl.text
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      final parsedPlazo = int.tryParse(_plazoPagoCtrl.text.trim());

      final model = ClientTariffModel(
        id: docId,
        idEmpresa: idEmpresa,
        razonSocial: razon,
        rut: formattedRut,
        contactoNombre: _contactoNombreCtrl.text.trim(),
        contactoTelefono: _contactoTelefonoCtrl.text.trim(),
        geocercasAsociadas: geocercas,
        aplicaSobreestadia: aplicaSobreestadia,
        horasLibresSobreestadia: parsedHorasLibres,
        valorHoraSobreestadia: legacyValorHoraClp,
        plazoPagoDias: (parsedPlazo != null && parsedPlazo > 0) ? parsedPlazo : null,
        horasLibresEspera: parsedHorasLibres,
        tarifaSobreestadiaHora: legacyValorHoraClp,
        condicionesComerciales: condiciones,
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

  /// Abre la bandeja anti-duplicados del **Capturador de Tramos** operando 100% en memoria
  /// sobre `AdminSessionStore` + providers ya cargados (`0` lecturas Firestore extra).
  Future<void> _openRouteCaptureTray({
    required String idEmpresa,
    required List<ClientTariffModel> allClients,
    ClientTariffModel? activeClient,
  }) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final store = ref.read(adminSessionStoreProvider);

    final tripsById = <String, TripModel>{
      for (final t in store.cachedSessionTrips) t.id: t,
    };
    if (container.exists(monthlyTripsProvider)) {
      for (final t in container.read(monthlyTripsProvider).value ?? const <TripModel>[]) {
        tripsById[t.id] = t;
      }
    }

    final expensesById = <String, ExpenseModel>{
      for (final e in store.cachedSessionExpenses) e.id: e,
    };
    if (container.exists(monthlyExpensesProvider)) {
      for (final e in container.read(monthlyExpensesProvider).value ?? const <ExpenseModel>[]) {
        expensesById[e.id] = e;
      }
    }

    final historicalTrips = tripsById.values.toList(growable: false);
    final expenses = expensesById.values.toList(growable: false);

    final allAnalysis = RouteTariffCaptureService.extractCandidateRoutes(
      historicalTrips: historicalTrips,
      expenses: expenses,
      existingClients: allClients,
    );
    final activeAnalysis = activeClient != null
        ? RouteTariffCaptureService.extractCandidateRoutes(
            historicalTrips: historicalTrips,
            expenses: expenses,
            existingClients: allClients,
            filterClient: activeClient,
          )
        : null;

    if (!mounted) return;
    final selected = await showDialog<List<CapturedRouteCandidate>>(
      context: context,
      builder: (_) => RouteCaptureTrayDialog(
        allClientsAnalysis: allAnalysis,
        activeClientAnalysis: activeAnalysis,
        activeClient: activeClient,
      ),
    );

    if (selected == null || selected.isEmpty || !mounted) return;

    setState(() => _isSaving = true);
    try {
      final clientsById = <String, ClientTariffModel>{
        for (final c in allClients) c.id: c,
      };
      final newClientsByNormName = <String, ClientTariffModel>{};
      final touchedClientIds = <String>{};
      int importedCount = 0;
      int skippedLimitOrDup = 0;

      for (final cand in selected) {
        final newTramo = cand.toContractedRouteTariff(id: const Uuid().v4());

        ClientTariffModel? target;
        if (cand.matchedClientId != null && clientsById.containsKey(cand.matchedClientId)) {
          target = clientsById[cand.matchedClientId];
        } else {
          final existingMatch = RouteTariffCaptureService.findMatchingClient(
            existingClients: clientsById.values.toList(),
            mandanteOrClient: cand.mandante,
          );
          if (existingMatch != null) {
            target = existingMatch;
          } else {
            final normName = RouteTariffCaptureService.normalizeSegment(cand.mandante);
            target = newClientsByNormName.putIfAbsent(
              normName,
              () {
                final created = ClientTariffModel(
                  id: const Uuid().v4(),
                  idEmpresa: idEmpresa,
                  razonSocial: cand.mandante,
                  tramosContratados: const [],
                );
                clientsById[created.id] = created;
                return created;
              },
            );
          }
        }

        if (target == null) continue;
        if (RouteTariffCaptureService.isDuplicateTramo(newTramo, target.tramosContratados) ||
            target.tramosContratados.length >= 200) {
          skippedLimitOrDup++;
          continue;
        }

        final updated = target.copyWith(
          tramosContratados: [...target.tramosContratados, newTramo],
        );
        clientsById[updated.id] = updated;
        final normName = RouteTariffCaptureService.normalizeSegment(updated.razonSocial);
        if (newClientsByNormName.containsKey(normName)) {
          newClientsByNormName[normName] = updated;
        }
        touchedClientIds.add(updated.id);
        importedCount++;
      }

      final repo = ref.read(adminRepositoryProvider);
      for (final cid in touchedClientIds) {
        final model = clientsById[cid];
        if (model != null) {
          await repo.saveClientTariff(model);
        }
      }

      if (mounted) {
        if (_selectedClientId != null && clientsById.containsKey(_selectedClientId)) {
          setState(() {
            _tramos = List<ContractedRouteTariff>.from(
              clientsById[_selectedClientId]!.tramosContratados,
            );
          });
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              skippedLimitOrDup > 0
                  ? 'Importados $importedCount tramos al Tarifario ($skippedLimitOrDup omitidos por duplicado/límite).'
                  : 'Importados $importedCount ${importedCount == 1 ? 'tramo' : 'tramos'} al Tarifario.',
            ),
            backgroundColor: const Color(0xFF059669),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error importando tramos: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _showTramoDialog({ContractedRouteTariff? existing, int? index}) async {
    final result = await showDialog<ContractedRouteTariff>(
      context: context,
      builder: (_) => _TramoEditorDialog(existing: existing),
    );
    if (result == null || !mounted) return;
    setState(() {
      if (index != null) {
        _tramos[index] = result;
      } else {
        _tramos.add(result);
      }
    });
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

          final activeClient = (!_isCreatingNew && _selectedClientId != null)
              ? allClients.where((c) => c.id == _selectedClientId).firstOrNull
              : null;

          final leftPanel = _buildLeftList(context, user.idEmpresa, allClients, filtered, activeClient);
          final rightPanel = _buildRightEditor(context, user.idEmpresa, allClients, activeClient);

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

  Widget _buildLeftList(
    BuildContext context,
    String idEmpresa,
    List<ClientTariffModel> allClients,
    List<ClientTariffModel> clients,
    ClientTariffModel? activeClient,
  ) {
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
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'Clientes & Tarifario',
                      style: TextStyle(
                        color: context.palette.textPrimary,
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        OutlinedButton.icon(
                          key: const Key('clientes_capturar_tramos_btn'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: context.palette.accentText,
                            side: BorderSide(color: context.palette.accent.withValues(alpha: 0.65)),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          onPressed: _isSaving
                              ? null
                              : () => _openRouteCaptureTray(
                                    idEmpresa: idEmpresa,
                                    allClients: allClients,
                                    activeClient: activeClient,
                                  ),
                          icon: const Icon(Icons.auto_fix_high_outlined, size: 15),
                          label: const Text('Capturar', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold)),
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
                        'Sin clientes registrados en tu empresa.\nPulsa "+ Nuevo Cliente" o "Capturar" para iniciar.',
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
                      final cond = c.effectiveGlobalConditions;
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
                                  if (c.aplicaSobreestadia || cond.hasAnyConfiguredCharge)
                                    _miniBadge(
                                      context,
                                      cond.isPorcentaje ? 'Condiciones (%)' : 'Condiciones (\$)',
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

  Widget _buildRightEditor(
    BuildContext context,
    String idEmpresa,
    List<ClientTariffModel> allClients,
    ClientTariffModel? activeClient,
  ) {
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
                'Administra datos comerciales, sobre-estadías, falsos y tarifas por tramo.',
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
            child: Wrap(
              spacing: 12,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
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
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!_isCreatingNew && _selectedClientId != null)
                      TextButton.icon(
                        onPressed: () => _deleteClient(_selectedClientId!, _razonSocialCtrl.text.trim()),
                        icon: Icon(Icons.delete_outline, size: 17, color: context.palette.dangerText),
                        label: Text('Eliminar', style: TextStyle(color: context.palette.dangerText)),
                      ),
                    const SizedBox(width: 8),
                    ElevatedButton.icon(
                      key: const Key('save_client_tariff_btn'),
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
                      Text(
                        'CONDICIONES COMERCIALES GLOBALES (SOBRE-ESTADÍA Y FALSOS)',
                        style: TextStyle(
                          color: context.palette.textMuted,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.9,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Aplican por defecto a todos los tramos del cliente, salvo que un tramo defina un override propio.',
                        style: TextStyle(color: context.palette.textSecondary, fontSize: 12),
                      ),
                      const SizedBox(height: 12),
                      _field(
                        context,
                        _plazoPagoCtrl,
                        'Plazo Pago Pactado (días, ej: 15 / 30 / 45)',
                        required: false,
                        isNumber: true,
                      ),
                      const SizedBox(height: 14),
                      TariffCommercialConditionsFields(
                        keyPrefix: 'global_conditions',
                        tipoCalculo: _globalTipoCalculo,
                        onTipoCalculoChanged: (next) => setState(() => _globalTipoCalculo = next),
                        horasLibresCtrl: _horasLibresCtrl,
                        sobreEstadiaCtrl: _valorHoraCtrl,
                        falsoPosicionamientoCtrl: _falsoPosCtrl,
                        falsoFleteCtrl: _falsoFleteCtrl,
                        isTramoOverride: false,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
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
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        OutlinedButton.icon(
                          key: const Key('cliente_capturar_tramos_btn'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: context.palette.textSecondary,
                            side: BorderSide(color: context.palette.borderSubtle),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          onPressed: _isSaving
                              ? null
                              : () => _openRouteCaptureTray(
                                    idEmpresa: idEmpresa,
                                    allClients: allClients,
                                    activeClient: activeClient,
                                  ),
                          icon: const Icon(Icons.auto_fix_high_outlined, size: 15),
                          label: const Text('Capturar del Historial', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                        ),
                        OutlinedButton.icon(
                          key: const Key('add_tramo_btn'),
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
                    final opLabel = DispatchTramoDisplayFormatter.operationLabel(t.tipoOperacion);
                    final routeSummary = DispatchTramoDisplayFormatter.buildFullRouteSummary(t);
                    final overrideCond = t.condicionesComercialesOverride;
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
                                    if (t.paradasIntermedias.isNotEmpty)
                                      _miniBadge(
                                        context,
                                        '+${t.paradasIntermedias.length} ${t.paradasIntermedias.length == 1 ? 'parada' : 'paradas'}',
                                        context.palette.bgSurface,
                                        context.palette.textSecondary,
                                      ),
                                    if (overrideCond != null)
                                      _miniBadge(
                                        context,
                                        overrideCond.isPorcentaje
                                            ? 'Override Condiciones (%)'
                                            : 'Override Condiciones (\$)',
                                        context.palette.accentSoft,
                                        context.palette.accentText,
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  routeSummary,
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
                            key: Key('edit_tramo_btn_$i'),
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

/// Modal autónomo para crear/editar un `ContractedRouteTariff` con:
/// - `paradasIntermedias` editables (sin perder paradas existentes al editar).
/// - Override opcional desplegable de Sobre-estadías y Falsos (reemplaza sin sumar).
/// - Manejo seguro del ciclo de vida de controladores en `State.dispose()`.
class _TramoEditorDialog extends StatefulWidget {
  final ContractedRouteTariff? existing;

  const _TramoEditorDialog({this.existing});

  @override
  State<_TramoEditorDialog> createState() => _TramoEditorDialogState();
}

class _TramoEditorDialogState extends State<_TramoEditorDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nombreCtrl;
  late final TextEditingController _origenCtrl;
  late final TextEditingController _plantaCtrl;
  late final TextEditingController _destinoCtrl;
  late final TextEditingController _nuevaParadaCtrl;
  late final TextEditingController _tarifaCtrl;
  late final TextEditingController _comisionCtrl;
  late final TextEditingController _peajesCtrl;
  late final TextEditingController _kmEstimadosCtrl;
  late final TextEditingController _overrideHorasLibresCtrl;
  late final TextEditingController _overrideSobreEstadiaCtrl;
  late final TextEditingController _overrideFalsoPosCtrl;
  late final TextEditingController _overrideFalsoFleteCtrl;

  late String _tipoOperacion;
  late List<String> _paradasIntermedias;
  String? _traccionReq;
  String? _subtipoRamplaReq;
  String? _ejesRamplaReq;
  String? _capContenedorReq;

  late bool _hasCommercialOverride;
  late String _overrideTipoCalculo;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _nombreCtrl = TextEditingController(text: existing?.nombreTramo ?? '');
    _origenCtrl = TextEditingController(text: existing?.origen ?? '');
    _plantaCtrl = TextEditingController(text: existing?.clientePlanta ?? '');
    _destinoCtrl = TextEditingController(text: existing?.destino ?? '');
    _nuevaParadaCtrl = TextEditingController();
    _tarifaCtrl = TextEditingController(
      text: existing != null && existing.tarifaFlete > 0 ? existing.tarifaFlete.toStringAsFixed(0) : '',
    );
    _comisionCtrl = TextEditingController(
      text: existing != null && existing.comisionConductor > 0
          ? existing.comisionConductor.toStringAsFixed(0)
          : '',
    );
    _peajesCtrl = TextEditingController(
      text: existing != null && existing.peajesEstimados > 0
          ? existing.peajesEstimados.toStringAsFixed(0)
          : '',
    );
    _kmEstimadosCtrl = TextEditingController(
      text: ContractedRouteTariff.formatKmEstimados(existing?.kmEstimados),
    );

    _tipoOperacion = existing?.tipoOperacion ?? 'carga_general';
    _paradasIntermedias = List<String>.from(existing?.paradasIntermedias ?? const <String>[]);
    _traccionReq = VehicleSpecCatalog.traccionesRequeridas.contains(existing?.traccionRequerida)
        ? existing!.traccionRequerida
        : null;
    _subtipoRamplaReq = VehicleSpecCatalog.subtiposRampla.contains(existing?.subtipoRamplaRequerido)
        ? existing!.subtipoRamplaRequerido
        : null;
    _ejesRamplaReq = VehicleSpecCatalog.configuracionesEjesMop.containsKey(existing?.ejesRamplaRequeridos)
        ? existing!.ejesRamplaRequeridos
        : null;
    _capContenedorReq =
        VehicleSpecCatalog.configuracionesContenedor.contains(existing?.capacidadContenedorRequerida)
            ? existing!.capacidadContenedorRequerida
            : null;

    final ov = existing?.condicionesComercialesOverride;
    _hasCommercialOverride = ov != null;
    _overrideTipoCalculo = ov?.tipoCalculo ?? TariffCommercialConditions.modoClp;
    _overrideHorasLibresCtrl = TextEditingController(
      text: formatCommercialConditionValue(ov?.horasLibresSobreEstadia ?? 2.0, allowDecimal: true),
    );
    _overrideSobreEstadiaCtrl = TextEditingController(
      text: formatCommercialConditionValue(
        ov?.sobreEstadiaValor ?? 0.0,
        allowDecimal: ov?.isPorcentaje ?? false,
      ),
    );
    _overrideFalsoPosCtrl = TextEditingController(
      text: formatCommercialConditionValue(
        ov?.falsoPosicionamientoValor ?? 0.0,
        allowDecimal: ov?.isPorcentaje ?? false,
      ),
    );
    _overrideFalsoFleteCtrl = TextEditingController(
      text: formatCommercialConditionValue(
        ov?.falsoFleteValor ?? 0.0,
        allowDecimal: ov?.isPorcentaje ?? false,
      ),
    );
  }

  @override
  void dispose() {
    _nombreCtrl.dispose();
    _origenCtrl.dispose();
    _plantaCtrl.dispose();
    _destinoCtrl.dispose();
    _nuevaParadaCtrl.dispose();
    _tarifaCtrl.dispose();
    _comisionCtrl.dispose();
    _peajesCtrl.dispose();
    _kmEstimadosCtrl.dispose();
    _overrideHorasLibresCtrl.dispose();
    _overrideSobreEstadiaCtrl.dispose();
    _overrideFalsoPosCtrl.dispose();
    _overrideFalsoFleteCtrl.dispose();
    super.dispose();
  }

  void _addParadaIntermedia() {
    final text = _nuevaParadaCtrl.text.trim();
    if (text.isEmpty) return;
    setState(() {
      _paradasIntermedias.add(text);
      _nuevaParadaCtrl.clear();
    });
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
    Key? fieldKey,
  }) {
    return TextFormField(
      key: fieldKey,
      controller: ctrl,
      keyboardType: isNumber ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.text,
      style: TextStyle(color: context.palette.textPrimary, fontSize: 13.5),
      decoration: _inputDeco(context, label),
      validator: required ? (v) => v == null || v.trim().isEmpty ? 'Requerido' : null : null,
    );
  }

  void _apply() {
    // Si el usuario escribió una parada intermedia pero olvidó pulsar "+", incorporarla automáticamente.
    final pendingStop = _nuevaParadaCtrl.text.trim();
    if (pendingStop.isNotEmpty) {
      _paradasIntermedias.add(pendingStop);
      _nuevaParadaCtrl.clear();
    }

    if (!_formKey.currentState!.validate()) return;

    TariffCommercialConditions? overrideCond;
    if (_hasCommercialOverride) {
      final isPct = _overrideTipoCalculo == TariffCommercialConditions.modoPorcentaje;
      final horas = NumberUtils.parseClDecimal(_overrideHorasLibresCtrl.text, allowNegative: false) ?? 2.0;
      final se = parseCommercialConditionInput(_overrideSobreEstadiaCtrl.text, isPorcentaje: isPct) ?? 0.0;
      final fp = parseCommercialConditionInput(_overrideFalsoPosCtrl.text, isPorcentaje: isPct) ?? 0.0;
      final ff = parseCommercialConditionInput(_overrideFalsoFleteCtrl.text, isPorcentaje: isPct) ?? 0.0;
      overrideCond = TariffCommercialConditions(
        tipoCalculo: _overrideTipoCalculo,
        horasLibresSobreEstadia: horas,
        sobreEstadiaValor: se,
        falsoPosicionamientoValor: fp,
        falsoFleteValor: ff,
      );
    }

    final tarifaFlete = NumberUtils.parseClpInt(_tarifaCtrl.text, allowNegative: false)?.toDouble() ??
        NumberUtils.parseClDecimal(_tarifaCtrl.text, allowNegative: false) ??
        0.0;
    final comisionConductor = NumberUtils.parseClpInt(_comisionCtrl.text, allowNegative: false)?.toDouble() ??
        NumberUtils.parseClDecimal(_comisionCtrl.text, allowNegative: false) ??
        0.0;
    final peajesEstimados = NumberUtils.parseClpInt(_peajesCtrl.text, allowNegative: false)?.toDouble() ??
        NumberUtils.parseClDecimal(_peajesCtrl.text, allowNegative: false) ??
        0.0;

    final tramo = ContractedRouteTariff(
      id: widget.existing?.id ?? const Uuid().v4(),
      nombreTramo: _nombreCtrl.text.trim(),
      origen: _origenCtrl.text.trim(),
      clientePlanta: _plantaCtrl.text.trim(),
      destino: _destinoCtrl.text.trim(),
      paradasIntermedias: _paradasIntermedias
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      tipoOperacion: _tipoOperacion,
      tarifaFlete: tarifaFlete,
      comisionConductor: comisionConductor,
      peajesEstimados: peajesEstimados,
      kmEstimados: ContractedRouteTariff.parseKmEstimados(_kmEstimadosCtrl.text),
      traccionRequerida: _traccionReq,
      subtipoRamplaRequerido: _subtipoRamplaReq,
      ejesRamplaRequeridos: _ejesRamplaReq,
      capacidadContenedorRequerida: _capContenedorReq,
      condicionesComercialesOverride: overrideCond,
    );
    Navigator.pop(context, tramo);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: context.palette.bgSurface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Text(
        widget.existing == null ? 'Nuevo Tramo Contratado' : 'Editar Tramo Contratado',
        style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold),
      ),
      content: SizedBox(
        width: adminResponsiveDialogWidth(context, 560),
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _field(context, _nombreCtrl, 'Nombre del Tramo *', required: true, fieldKey: const Key('tramo_nombre_field')),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: _tipoOperacion,
                  dropdownColor: context.palette.bgSurface,
                  style: TextStyle(color: context.palette.textPrimary),
                  decoration: _inputDeco(context, 'Tipo de Operación'),
                  items: const [
                    DropdownMenuItem(value: 'importacion', child: Text('Importación')),
                    DropdownMenuItem(value: 'exportacion', child: Text('Exportación')),
                    DropdownMenuItem(value: 'carga_general', child: Text('Carga General')),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _tipoOperacion = v);
                  },
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(child: _field(context, _origenCtrl, 'Origen', required: false)),
                    const SizedBox(width: 10),
                    Expanded(child: _field(context, _plantaCtrl, 'Cliente / Planta', required: false)),
                  ],
                ),
                const SizedBox(height: 12),
                _field(context, _destinoCtrl, 'Destino Final *', required: true, fieldKey: const Key('tramo_destino_field')),
                const SizedBox(height: 12),

                // Paradas intermedias editables (Bloque 4D)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: context.palette.bgSurfaceElevated,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: context.palette.borderSubtle),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Paradas Intermedias (Opcional)',
                        style: TextStyle(
                          color: context.palette.textPrimary,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (_paradasIntermedias.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (int i = 0; i < _paradasIntermedias.length; i++)
                              InputChip(
                                key: Key('tramo_parada_chip_$i'),
                                label: Text(
                                  '${i + 1}. ${_paradasIntermedias[i]}',
                                  style: TextStyle(color: context.palette.textPrimary, fontSize: 11.5),
                                ),
                                backgroundColor: context.palette.bgSurface,
                                deleteIconColor: context.palette.dangerText,
                                onDeleted: () => setState(() => _paradasIntermedias.removeAt(i)),
                              ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              key: const Key('tramo_parada_input'),
                              controller: _nuevaParadaCtrl,
                              style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
                              decoration: _inputDeco(context, 'Agregar parada intermedia (ej: Romana / Bodega)...'),
                              onSubmitted: (_) => _addParadaIntermedia(),
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            key: const Key('tramo_add_parada_btn'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: context.palette.accentText,
                              side: BorderSide(color: context.palette.accent),
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            onPressed: _addParadaIntermedia,
                            icon: const Icon(Icons.add_location_alt_outlined, size: 15),
                            label: const Text('Agregar', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 12),
                AdminResponsiveFormRow(
                  children: [
                    _field(
                      context,
                      _tarifaCtrl,
                      'Tarifa Flete (\$)',
                      required: true,
                      isNumber: true,
                      fieldKey: const Key('tramo_tarifa_field'),
                    ),
                    _field(
                      context,
                      _peajesCtrl,
                      'Peajes Est. (\$)',
                      required: false,
                      isNumber: true,
                    ),
                    TextFormField(
                      key: const Key('tramo_km_field'),
                      controller: _kmEstimadosCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: const [DecimalTextInputFormatter()],
                      style: TextStyle(color: context.palette.textPrimary, fontSize: 13.5),
                      decoration: _inputDeco(context, 'KM Estimados (Total)'),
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
                  controller: _comisionCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  style: TextStyle(color: context.palette.textPrimary, fontSize: 13.5),
                  decoration: _inputDeco(context, 'Comisión Fija Tramo (\$) — Opcional').copyWith(
                    helperText:
                        'Déjalo vacío para aplicar el % del conductor o empresa. Si ingresas un monto, reemplaza cualquier %.',
                    helperMaxLines: 2,
                    helperStyle: TextStyle(color: context.palette.textSecondary, fontSize: 11),
                  ),
                ),
                const SizedBox(height: 12),

                // Override opcional desplegable de Sobre-estadías y Falsos (Bloque 4D)
                Theme(
                  data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    key: const Key('tramo_override_expansion'),
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: const EdgeInsets.only(top: 6, bottom: 4),
                    initiallyExpanded: _hasCommercialOverride,
                    title: Text(
                      'Sobre-estadías y Falsos del Tramo (Override opcional)',
                      style: TextStyle(
                        color: context.palette.textPrimary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    subtitle: Text(
                      _hasCommercialOverride
                          ? 'Reglas propias activas — reemplazan las condiciones globales del cliente.'
                          : 'Hereda las condiciones globales del cliente.',
                      style: TextStyle(color: context.palette.textSecondary, fontSize: 11),
                    ),
                    children: [
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: context.palette.bgSurfaceElevated,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: _hasCommercialOverride
                                ? context.palette.accent.withValues(alpha: 0.65)
                                : context.palette.borderSubtle,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SwitchListTile(
                              key: const Key('tramo_override_switch'),
                              contentPadding: EdgeInsets.zero,
                              dense: true,
                              title: Text(
                                'Activar reglas propias para este tramo',
                                style: TextStyle(
                                  color: context.palette.textPrimary,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              subtitle: Text(
                                'Reemplaza por completo la regla global del cliente (jamás se suman).',
                                style: TextStyle(color: context.palette.textSecondary, fontSize: 11),
                              ),
                              value: _hasCommercialOverride,
                              activeThumbColor: context.palette.accent,
                              onChanged: (v) => setState(() => _hasCommercialOverride = v),
                            ),
                            if (_hasCommercialOverride) ...[
                              const SizedBox(height: 8),
                              TariffCommercialConditionsFields(
                                keyPrefix: 'tramo_override',
                                tipoCalculo: _overrideTipoCalculo,
                                onTipoCalculoChanged: (next) => setState(() => _overrideTipoCalculo = next),
                                horasLibresCtrl: _overrideHorasLibresCtrl,
                                sobreEstadiaCtrl: _overrideSobreEstadiaCtrl,
                                falsoPosicionamientoCtrl: _overrideFalsoPosCtrl,
                                falsoFleteCtrl: _overrideFalsoFleteCtrl,
                                isTramoOverride: true,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 6),
                Theme(
                  data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: const EdgeInsets.only(top: 8),
                    initiallyExpanded: _traccionReq != null ||
                        _subtipoRamplaReq != null ||
                        _ejesRamplaReq != null ||
                        _capContenedorReq != null,
                    title: Text(
                      'Requisitos de Equipo del Cliente (Opcional)',
                      style: TextStyle(
                        color: context.palette.textPrimary,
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
                              initialValue: _traccionReq,
                              dropdownColor: context.palette.bgSurface,
                              style: TextStyle(color: context.palette.textPrimary, fontSize: 12.5),
                              decoration: _inputDeco(context, 'Tracción Requerida'),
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
                              onChanged: (v) => setState(() => _traccionReq = v),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: DropdownButtonFormField<String?>(
                              isExpanded: true,
                              initialValue: _subtipoRamplaReq,
                              dropdownColor: context.palette.bgSurface,
                              style: TextStyle(color: context.palette.textPrimary, fontSize: 12.5),
                              decoration: _inputDeco(context, 'Tipo de Rampla'),
                              items: [
                                const DropdownMenuItem<String?>(value: null, child: Text('Cualquiera')),
                                ...VehicleSpecCatalog.subtiposRampla.map(
                                  (s) => DropdownMenuItem<String?>(
                                    value: s,
                                    child: Text(s, overflow: TextOverflow.ellipsis),
                                  ),
                                ),
                              ],
                              onChanged: (v) => setState(() => _subtipoRamplaReq = v),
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
                              initialValue: _ejesRamplaReq,
                              dropdownColor: context.palette.bgSurface,
                              style: TextStyle(color: context.palette.textPrimary, fontSize: 12.5),
                              decoration: _inputDeco(context, 'Ejes Rampla (MOP)'),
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
                              onChanged: (v) => setState(() => _ejesRamplaReq = v),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: DropdownButtonFormField<String?>(
                              isExpanded: true,
                              initialValue: _capContenedorReq,
                              dropdownColor: context.palette.bgSurface,
                              style: TextStyle(color: context.palette.textPrimary, fontSize: 12.5),
                              decoration: _inputDeco(context, 'Capacidad Contenedor'),
                              items: [
                                const DropdownMenuItem<String?>(value: null, child: Text('Cualquiera')),
                                ...VehicleSpecCatalog.configuracionesContenedor
                                    .map((s) => DropdownMenuItem<String?>(value: s, child: Text(s))),
                              ],
                              onChanged: (v) => setState(() => _capContenedorReq = v),
                            ),
                          ),
                        ],
                      ),
                      if (_traccionReq != null || _ejesRamplaReq != null || _capContenedorReq != null) ...[
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: context.palette.bgSurfaceElevated,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: context.palette.borderSubtle),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Vista Previa de Requisitos',
                                style: TextStyle(
                                  color: context.palette.textPrimary,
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
                                  if (_traccionReq != null)
                                    Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        TractorAxleSchematic(
                                          traccion: _traccionReq!.contains('4x2')
                                              ? '4x2'
                                              : (_traccionReq!.contains('Solo 6x4') ? '6x4' : '6x2'),
                                          compact: true,
                                        ),
                                        const SizedBox(height: 2),
                                        Text(_traccionReq!,
                                            style: TextStyle(color: context.palette.textSecondary, fontSize: 10)),
                                      ],
                                    ),
                                  if (_ejesRamplaReq != null)
                                    Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        TrailerAxleSchematic(mopCode: _ejesRamplaReq, compact: true),
                                        const SizedBox(height: 2),
                                        Text(
                                          VehicleSpecCatalog.configuracionesEjesMopShort[_ejesRamplaReq] ??
                                              _ejesRamplaReq!,
                                          style: TextStyle(color: context.palette.textSecondary, fontSize: 10),
                                        ),
                                      ],
                                    ),
                                  if (_capContenedorReq != null)
                                    ContainerLoadSchematic(configurations: [_capContenedorReq!]),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Despacho Central advertirá (sin bloquear) si la unidad asignada no cumple estos requisitos.',
                                style: TextStyle(color: context.palette.textMuted, fontSize: 10),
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
          onPressed: () => Navigator.pop(context),
          child: Text('Cancelar', style: TextStyle(color: context.palette.textSecondary)),
        ),
        ElevatedButton(
          key: const Key('apply_tramo_btn'),
          style: ElevatedButton.styleFrom(
            backgroundColor: context.palette.accent,
            foregroundColor: Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF090A0D)
                : Colors.white,
          ),
          onPressed: _apply,
          child: const Text('Aplicar Tramo'),
        ),
      ],
    );
  }
}
