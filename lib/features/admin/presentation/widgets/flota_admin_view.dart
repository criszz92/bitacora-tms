import 'package:flutter/material.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';

import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';

import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';

import 'package:bitacora/core/theme/app_theme.dart';



/// Vista de gestión de flota para el Admin.
/// Permite administrar tractocamiones y semirremolques/ramplas, vinculaciones,
/// estados operativos, capacidad de estanques y equipos auxiliares.
class FlotaAdminView extends ConsumerStatefulWidget {
  const FlotaAdminView({super.key});

  @override
  ConsumerState<FlotaAdminView> createState() => _FlotaAdminViewState();
}

class _FlotaAdminViewState extends ConsumerState<FlotaAdminView> {
  String _filtroTipo = 'todos'; // 'todos' | 'tractocamion' | 'semirremolque'

  static const List<String> _subtiposRampla = [
    'Portacontenedor',
    'Plana',
    'Furgón',
    'Frigorífico',
    'Tolva',
  ];

  @override
  Widget build(BuildContext context) {
    final vehiclesAsync = ref.watch(adminVehiclesProvider);
    final user = ref.watch(currentUserProfileProvider).value;
    final allVehicles = vehiclesAsync.value ?? const <VehicleModel>[];
    final tractocamiones = allVehicles.where((v) => v.isTractocamion).toList();
    final semirremolques = allVehicles.where((v) => v.isSemirremolque).toList();

    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 16,
            runSpacing: 12,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Gestión de Flota',
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                      color: context.palette.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Tractocamiones, semirremolques/ramplas, vinculaciones y estado operativo.',
                    style: TextStyle(color: context.palette.textSecondary, fontSize: 13),
                  ),
                ],
              ),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: context.palette.textPrimary,
                      backgroundColor: context.palette.bgSurface,
                      side: BorderSide(color: context.palette.borderSubtle),
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    onPressed: user == null
                        ? null
                        : () => _showSemirremolqueDialog(
                              context,
                              ref,
                              user.idEmpresa,
                              tractocamiones,
                            ),
                    icon: const Icon(Icons.rv_hookup_outlined, size: 18),
                    label: const Text(
                      '+ Agregar Semirremolque',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: context.palette.accent,
                      foregroundColor: Theme.of(context).brightness == Brightness.dark
                          ? const Color(0xFF090A0D)
                          : Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    onPressed: user == null ? null : () => _showAddDialog(context, ref, user.idEmpresa),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Agregar Camión', style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 20),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _filterChip('Todos (${allVehicles.length})', 'todos'),
              _filterChip('Tractocamiones (${tractocamiones.length})', 'tractocamion'),
              _filterChip('Semirremolques (${semirremolques.length})', 'semirremolque'),
            ],
          ),
          const SizedBox(height: 24),
          Expanded(
            child: vehiclesAsync.when(
              loading: () => Center(child: CircularProgressIndicator(color: context.palette.accent)),
              error: (e, s) => Center(child: Text('Error: $e', style: TextStyle(color: context.palette.dangerText))),
              data: (vehicles) {
                final filtered = switch (_filtroTipo) {
                  'tractocamion' => vehicles.where((v) => v.isTractocamion).toList(),
                  'semirremolque' => vehicles.where((v) => v.isSemirremolque).toList(),
                  _ => vehicles,
                };
                if (filtered.isEmpty) return _buildEmpty();
                return _buildGrid(context, ref, filtered, vehicles);
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _filterChip(String label, String value) {
    final active = _filtroTipo == value;
    return ChoiceChip(
      label: Text(
        label,
        style: TextStyle(
          color: active ? context.palette.accentText : context.palette.textSecondary,
          fontWeight: active ? FontWeight.bold : FontWeight.w500,
          fontSize: 12,
        ),
      ),
      selected: active,
      selectedColor: context.palette.accentSoft,
      backgroundColor: context.palette.bgSurface,
      side: BorderSide(color: active ? context.palette.accent : context.palette.borderSubtle),
      onSelected: (_) => setState(() => _filtroTipo = value),
    );
  }

  Widget _buildGrid(
    BuildContext context,
    WidgetRef ref,
    List<VehicleModel> vehicles,
    List<VehicleModel> allVehicles,
  ) {
    return GridView.builder(
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 400,
        childAspectRatio: 1.15,
        crossAxisSpacing: 16,
        mainAxisSpacing: 16,
      ),
      itemCount: vehicles.length,
      itemBuilder: (ctx, i) => _buildVehicleCard(context, ref, vehicles[i], allVehicles),
    );
  }

  Future<void> _toggleEstadoOperativo(WidgetRef ref, VehicleModel v) async {
    final nextEstado = v.estadoOperativo == 'disponible' ? 'en_taller' : 'disponible';
    await ref.read(adminRepositoryProvider).updateVehicle(v.copyWith(estadoOperativo: nextEstado));
  }

  Widget _buildVehicleCard(
    BuildContext context,
    WidgetRef ref,
    VehicleModel v,
    List<VehicleModel> allVehicles,
  ) {
    final tractocamiones = allVehicles.where((x) => x.isTractocamion).toList();
    final ramplasVinculadas = v.isTractocamion
        ? allVehicles
            .where((r) => r.isSemirremolque && r.tractoVinculadoPatente?.toUpperCase() == v.patente.toUpperCase())
            .toList()
        : const <VehicleModel>[];

    final isDisponible = v.estadoOperativo == 'disponible';
    final isTaller = v.estadoOperativo == 'en_taller';
    final statusColor = isDisponible
        ? context.palette.successText
        : (isTaller ? context.palette.accentText : context.palette.dangerText);
    final statusBg = isDisponible
        ? context.palette.successSoft
        : (isTaller ? context.palette.accentSoft : context.palette.dangerSoft);
    final statusLabel = isDisponible
        ? 'Disponible'
        : (isTaller ? 'En Taller' : 'Fuera de Servicio');

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: context.palette.bgSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.palette.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: context.palette.bgSurfaceElevated,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: context.palette.borderSubtle),
                    ),
                    child: Text(
                      v.patente,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.5,
                        color: context.palette.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: v.isSemirremolque ? context.palette.infoSoft : context.palette.accentSoft,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      v.isSemirremolque ? 'RAMPLA' : 'TRACTO',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: v.isSemirremolque ? context.palette.infoText : context.palette.accentText,
                      ),
                    ),
                  ),
                ],
              ),
              Row(
                children: [
                  IconButton(
                    icon: Icon(Icons.edit_outlined, color: context.palette.textSecondary, size: 19),
                    tooltip: v.isSemirremolque ? 'Editar semirremolque' : 'Editar unidad y estanque',
                    onPressed: () => v.isSemirremolque
                        ? _showSemirremolqueDialog(context, ref, v.idEmpresa, tractocamiones, ramplaAEditar: v)
                        : _showAddDialog(context, ref, v.idEmpresa, vehiculoAEditar: v),
                  ),
                  IconButton(
                    icon: Icon(Icons.delete_outline, color: context.palette.dangerText, size: 19),
                    tooltip: 'Eliminar',
                    onPressed: () => _confirmDelete(context, ref, v),
                  ),
                ],
              ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (v.isSemirremolque) ...[
                Text(
                  [v.subtipoRampla ?? 'Semirremolque', if (v.anio != null) '${v.anio}'].join(' · '),
                  style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 14),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(
                      v.tractoVinculadoPatente != null ? Icons.link : Icons.swap_horiz,
                      size: 15,
                      color: v.tractoVinculadoPatente != null
                          ? context.palette.infoText
                          : context.palette.textMuted,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        v.tractoVinculadoPatente != null
                            ? 'Vinculado a: ${v.tractoVinculadoPatente}'
                            : 'Pool / Relevos (sin vinculación fija)',
                        style: TextStyle(
                          color: v.tractoVinculadoPatente != null
                              ? context.palette.infoText
                              : context.palette.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ] else ...[
                if (v.marca != null || v.modelo != null || v.anio != null)
                  Text(
                    [v.marca, v.modelo, if (v.anio != null) v.anio.toString()]
                        .whereType<String>()
                        .join(' '),
                    style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 14),
                  )
                else
                  Text('Sin detalles registrados', style: TextStyle(color: context.palette.textMuted, fontSize: 13)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(Icons.local_gas_station, size: 14, color: context.palette.successText),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Estanque: ${v.capacidadEstanqueLitros.toStringAsFixed(0)} Lts (${v.rendimientoKmPorLitro} km/L)',
                        style: TextStyle(color: context.palette.textSecondary, fontSize: 12),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Icon(Icons.timer_outlined, size: 14, color: context.palette.accentText),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Ralentí: ${v.consumoRalentiLitrosHora.toStringAsFixed(1)} L/h (Alerta >${v.maxMinutosRalentiAlerta} min)',
                        style: TextStyle(color: context.palette.accentText, fontSize: 11.5),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                if (ramplasVinculadas.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Icon(Icons.rv_hookup_outlined, size: 14, color: context.palette.infoText),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Rampla: ${ramplasVinculadas.map((r) => '${r.patente} (${r.subtipoRampla ?? 'Rampla'})').join(', ')}',
                          style: TextStyle(color: context.palette.infoText, fontSize: 11.5, fontWeight: FontWeight.w600),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
                if (v.tieneEquipoAuxiliar) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Icon(Icons.ac_unit, size: 14, color: context.palette.infoText),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Auxiliar: ${v.identificadorAuxiliar ?? 'Thermo'} (${v.capacidadEstanqueAuxiliar?.toStringAsFixed(0) ?? '200'} Lts)',
                          style: TextStyle(color: context.palette.infoText, fontSize: 11.5),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ],
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => _toggleEstadoOperativo(ref, v),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: statusBg,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: statusColor.withValues(alpha: 0.4)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isDisponible ? Icons.check_circle_outline : Icons.build_circle_outlined,
                        size: 13,
                        color: statusColor,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        statusLabel,
                        style: TextStyle(color: statusColor, fontSize: 11, fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                ),
              ),
              Text(
                'Tocar para cambiar estado',
                style: TextStyle(color: context.palette.textMuted, fontSize: 10),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _showSemirremolqueDialog(
    BuildContext context,
    WidgetRef ref,
    String idEmpresa,
    List<VehicleModel> tractocamiones, {
    VehicleModel? ramplaAEditar,
  }) async {
    final formKey = GlobalKey<FormState>();
    final patenteCtrl = TextEditingController(text: ramplaAEditar?.patente ?? '');
    final anioCtrl = TextEditingController(text: ramplaAEditar?.anio?.toString() ?? '');
    String selectedSubtipo = _subtiposRampla.contains(ramplaAEditar?.subtipoRampla)
        ? ramplaAEditar!.subtipoRampla!
        : _subtiposRampla.first;
    String selectedEstado = ramplaAEditar?.estadoOperativo ?? 'disponible';
    String? selectedTracto = ramplaAEditar?.tractoVinculadoPatente;
    if (selectedTracto != null && !tractocamiones.any((t) => t.patente == selectedTracto)) {
      selectedTracto = null;
    }

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: ctx.palette.bgSurface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(
            ramplaAEditar == null ? 'Agregar Semirremolque / Rampla' : 'Editar Semirremolque',
            style: TextStyle(color: ctx.palette.textPrimary, fontWeight: FontWeight.bold),
          ),
          content: SizedBox(
            width: 440,
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _dialogField(patenteCtrl, 'Patente Semirremolque *', TextCapitalization.characters, true),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: selectedSubtipo,
                      dropdownColor: ctx.palette.bgSurface,
                      style: TextStyle(color: ctx.palette.textPrimary),
                      decoration: InputDecoration(
                        labelText: 'Subtipo de Rampla',
                        labelStyle: TextStyle(color: ctx.palette.textSecondary),
                        filled: true,
                        fillColor: ctx.palette.bgSurfaceElevated,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                        isDense: true,
                      ),
                      items: _subtiposRampla
                          .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setDialogState(() => selectedSubtipo = v);
                      },
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: _dialogField(
                            anioCtrl,
                            'Año',
                            TextCapitalization.none,
                            false,
                            inputType: TextInputType.number,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            initialValue: selectedEstado,
                            dropdownColor: ctx.palette.bgSurface,
                            style: TextStyle(color: ctx.palette.textPrimary),
                            decoration: InputDecoration(
                              labelText: 'Estado Operativo',
                              labelStyle: TextStyle(color: ctx.palette.textSecondary),
                              filled: true,
                              fillColor: ctx.palette.bgSurfaceElevated,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                              isDense: true,
                            ),
                            items: const [
                              DropdownMenuItem(value: 'disponible', child: Text('Disponible')),
                              DropdownMenuItem(value: 'en_taller', child: Text('En Taller')),
                              DropdownMenuItem(value: 'fuera_servicio', child: Text('Fuera de Servicio')),
                            ],
                            onChanged: (v) {
                              if (v != null) setDialogState(() => selectedEstado = v);
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String?>(
                      initialValue: selectedTracto,
                      dropdownColor: ctx.palette.bgSurface,
                      style: TextStyle(color: ctx.palette.textPrimary),
                      decoration: InputDecoration(
                        labelText: 'Tractocamión Vinculado (opcional)',
                        labelStyle: TextStyle(color: ctx.palette.textSecondary),
                        filled: true,
                        fillColor: ctx.palette.bgSurfaceElevated,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                        isDense: true,
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('Sin vinculación fija (Pool / Relevos)'),
                        ),
                        ...tractocamiones.map(
                          (t) => DropdownMenuItem<String?>(
                            value: t.patente,
                            child: Text(t.displayName, overflow: TextOverflow.ellipsis),
                          ),
                        ),
                      ],
                      onChanged: (v) => setDialogState(() => selectedTracto = v),
                    ),
                    if (selectedTracto == null) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: ctx.palette.infoSoft,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: ctx.palette.infoText.withValues(alpha: 0.35)),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.info_outline, size: 16, color: ctx.palette.infoText),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Quedará disponible como Pool / Relevos (sin vinculación fija)',
                                style: TextStyle(color: ctx.palette.infoText, fontSize: 12),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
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
              onPressed: () async {
                if (!formKey.currentState!.validate()) return;
                final pat = patenteCtrl.text.trim().toUpperCase();
                final anio = int.tryParse(anioCtrl.text.trim());
                final model = ramplaAEditar == null
                    ? VehicleModel(
                        id: '${idEmpresa}_$pat',
                        idEmpresa: idEmpresa,
                        patente: pat,
                        anio: anio,
                        tipoUnidad: 'semirremolque',
                        subtipoRampla: selectedSubtipo,
                        tractoVinculadoPatente: selectedTracto,
                        estadoOperativo: selectedEstado,
                      )
                    : ramplaAEditar.copyWith(
                        patente: pat,
                        anio: anio,
                        tipoUnidad: 'semirremolque',
                        subtipoRampla: selectedSubtipo,
                        tractoVinculadoPatente: selectedTracto,
                        clearTractoVinculado: selectedTracto == null,
                        estadoOperativo: selectedEstado,
                      );

                if (ramplaAEditar == null) {
                  await ref.read(adminRepositoryProvider).addVehicle(model);
                } else {
                  await ref.read(adminRepositoryProvider).updateVehicle(model);
                }
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Guardar'),
            ),
          ],
        ),
      ),
    );

    patenteCtrl.dispose();
    anioCtrl.dispose();
  }



  Future<void> _showAddDialog(BuildContext context, WidgetRef ref, String idEmpresa, {VehicleModel? vehiculoAEditar}) async {

    final patenteCtrl = TextEditingController(text: vehiculoAEditar?.patente);

    final marcaCtrl = TextEditingController(text: vehiculoAEditar?.marca);

    final modeloCtrl = TextEditingController(text: vehiculoAEditar?.modelo);

    final anioCtrl = TextEditingController(text: vehiculoAEditar?.anio?.toString());

    final estanqueCtrl = TextEditingController(text: (vehiculoAEditar?.capacidadEstanqueLitros ?? 600.0).toStringAsFixed(0));

    final rendimientoCtrl = TextEditingController(text: (vehiculoAEditar?.rendimientoKmPorLitro ?? 2.5).toStringAsFixed(1));

    final costoMantenimientoCtrl = TextEditingController(

      text: vehiculoAEditar?.costoMantenimientoPorKm != null ? vehiculoAEditar!.costoMantenimientoPorKm!.toStringAsFixed(0) : '',

    );

    final ralentiConsumoCtrl = TextEditingController(text: (vehiculoAEditar?.consumoRalentiLitrosHora ?? 2.0).toStringAsFixed(1));

    final ralentiAlertaCtrl = TextEditingController(text: (vehiculoAEditar?.maxMinutosRalentiAlerta ?? 20).toString());

    

    // Auxiliar

    bool tieneAuxiliar = vehiculoAEditar?.tieneEquipoAuxiliar ?? false;

    final idAuxiliarCtrl = TextEditingController(text: vehiculoAEditar?.identificadorAuxiliar ?? 'THERMO-01');

    final capAuxiliarCtrl = TextEditingController(text: (vehiculoAEditar?.capacidadEstanqueAuxiliar ?? 200.0).toStringAsFixed(0));

    final consumoAuxCtrl = TextEditingController(text: (vehiculoAEditar?.consumoHoraAuxiliar ?? 2.5).toStringAsFixed(1));



    String selectedCategoria = vehiculoAEditar?.categoriaPeaje ?? 'camion_mas_2_ejes';

    final formKey = GlobalKey<FormState>();



    await showDialog(

      context: context,

      builder: (ctx) => AlertDialog(

        backgroundColor: context.palette.bgSurfaceElevated,

        title: Text(

          vehiculoAEditar == null ? 'Agregar Camión & Estanque' : 'Editar Camión & Estanque',

          style: const TextStyle(fontWeight: FontWeight.bold),

        ),

        content: SizedBox(

          width: 440,

          child: StatefulBuilder(

            builder: (context, setState) {

              return Form(

                key: formKey,

                child: SingleChildScrollView(

                  child: Column(

                    mainAxisSize: MainAxisSize.min,

                    crossAxisAlignment: CrossAxisAlignment.start,

                    children: [

                      _dialogField(patenteCtrl, 'Patente *', TextCapitalization.characters, true),

                      const SizedBox(height: 12),

                      Row(

                        children: [

                          Expanded(child: _dialogField(marcaCtrl, 'Marca', TextCapitalization.words, false)),

                          const SizedBox(width: 10),

                          Expanded(child: _dialogField(modeloCtrl, 'Modelo', TextCapitalization.words, false)),

                        ],

                      ),

                      const SizedBox(height: 12),

                      Row(

                        children: [

                          Expanded(

                            child: _dialogField(anioCtrl, 'Año', TextCapitalization.none, false, inputType: TextInputType.number),

                          ),

                          const SizedBox(width: 10),

                          Expanded(

                            child: DropdownButtonFormField<String>(

                              initialValue: selectedCategoria,

                              decoration: InputDecoration(

                                labelText: 'Categoría Ejes',

                                filled: true,

                                fillColor: context.palette.bgSurfaceElevated,

                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),

                                isDense: true,

                              ),

                              dropdownColor: context.palette.bgSurface,

                              items: const [

                                DropdownMenuItem(value: 'camion_2_ejes', child: Text('2 ejes')),

                                DropdownMenuItem(value: 'camion_mas_2_ejes', child: Text('+2 ejes')),

                              ],

                              onChanged: (v) {

                                if (v != null) setState(() => selectedCategoria = v);

                              },

                            ),

                          ),

                        ],

                      ),

                      SizedBox(height: 16),

                      Text('Estanque Principal del Camión', style: TextStyle(fontWeight: FontWeight.bold, color: context.palette.successText, fontSize: 13)),

                      SizedBox(height: 8),

                      Row(

                        children: [

                          Expanded(

                            child: _dialogField(estanqueCtrl, 'Capacidad Estanque (Lts)', TextCapitalization.none, true, inputType: TextInputType.number),

                          ),

                          SizedBox(width: 10),

                          Expanded(

                            child: _dialogField(rendimientoCtrl, 'Rendimiento (km/L)', TextCapitalization.none, true, inputType: const TextInputType.numberWithOptions(decimal: true)),

                          ),

                        ],

                      ),

                      SizedBox(height: 12),

                      _dialogField(

                        costoMantenimientoCtrl,

                        'Costo Desgaste (\$ / KM) - Opcional',

                        TextCapitalization.none,

                        false,

                        inputType: TextInputType.number,

                      ),

                      Padding(

                        padding: EdgeInsets.only(left: 4, top: 2),

                        child: Text(

                          'Dejar vacío para usar la regla global de la empresa (CLP por km). Si se especifica, tendrá prioridad en el cotizador y provisión.',

                          style: TextStyle(color: Colors.grey, fontSize: 10),

                        ),

                      ),

                      SizedBox(height: 16),

                      Text('Consumo en Ralentí & Cuidado de Turbo', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.orangeAccent, fontSize: 13)),

                      SizedBox(height: 8),

                      Row(

                        children: [

                          Expanded(

                            child: _dialogField(ralentiConsumoCtrl, 'Consumo Ralentí (Lts/Hr)', TextCapitalization.none, true, inputType: const TextInputType.numberWithOptions(decimal: true)),

                          ),

                          SizedBox(width: 10),

                          Expanded(

                            child: _dialogField(ralentiAlertaCtrl, 'Alerta Ralentí Excesivo (Min)', TextCapitalization.none, true, inputType: TextInputType.number),

                          ),

                        ],

                      ),

                      SizedBox(height: 16),

                      // SECCIÓN EQUIPO DE FRÍO AUXILIAR

                      Container(

                        padding: const EdgeInsets.all(12),

                        decoration: BoxDecoration(

                          color: context.palette.borderSubtle.withValues(alpha: 0.45),

                          borderRadius: BorderRadius.circular(10),

                          border: Border.all(color: context.palette.borderSubtle),

                        ),

                        child: Column(

                          crossAxisAlignment: CrossAxisAlignment.start,

                          children: [

                            Row(

                              mainAxisAlignment: MainAxisAlignment.spaceBetween,

                              children: [

                                Row(

                                  children: [

                                    Icon(Icons.ac_unit, color: context.palette.infoText, size: 18),

                                    SizedBox(width: 8),

                                    Text('Equipo de Frío / Auxiliar', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),

                                  ],

                                ),

                                Switch(

                                  value: tieneAuxiliar,

                                  activeThumbColor: context.palette.infoText,

                                  onChanged: (val) => setState(() => tieneAuxiliar = val),

                                ),

                              ],

                            ),

                            if (tieneAuxiliar) ...[

                              const SizedBox(height: 10),

                              _dialogField(idAuxiliarCtrl, 'Código / N° Serie (ej: GEN-04)', TextCapitalization.characters, false),

                              const SizedBox(height: 10),

                              Row(

                                children: [

                                  Expanded(

                                    child: _dialogField(capAuxiliarCtrl, 'Capacidad (Lts)', TextCapitalization.none, false, inputType: TextInputType.number),

                                  ),

                                  const SizedBox(width: 10),

                                  Expanded(

                                    child: _dialogField(consumoAuxCtrl, 'Consumo (Lts/Hr)', TextCapitalization.none, false, inputType: const TextInputType.numberWithOptions(decimal: true)),

                                  ),

                                ],

                              ),

                            ],

                          ],

                        ),

                      ),

                    ],

                  ),

                ),

              );

            },

          ),

        ),

        actions: [

          TextButton(

            onPressed: () => Navigator.pop(ctx),

            child: const Text('Cancelar', style: TextStyle(color: Colors.grey)),

          ),

          ElevatedButton(

            style: ElevatedButton.styleFrom(

              backgroundColor: const Color(0xFFFFFFFF),

              foregroundColor: Colors.black,

            ),

            onPressed: () async {

              if (!formKey.currentState!.validate()) return;

              final capEstanque = double.tryParse(estanqueCtrl.text.trim()) ?? 600.0;

              final rendKm = double.tryParse(rendimientoCtrl.text.trim()) ?? 2.5;

              final ralentiConsumo = double.tryParse(ralentiConsumoCtrl.text.trim()) ?? 2.0;

              final ralentiAlerta = int.tryParse(ralentiAlertaCtrl.text.trim()) ?? 20;

              final capAux = tieneAuxiliar ? double.tryParse(capAuxiliarCtrl.text.trim()) : null;

              final consumoAux = tieneAuxiliar ? (double.tryParse(consumoAuxCtrl.text.trim()) ?? 2.5) : 2.5;



              final costoMaint = double.tryParse(costoMantenimientoCtrl.text.trim());



              final vehicle = vehiculoAEditar == null

                  ? VehicleModel(

                      id: 'VEH-${DateTime.now().millisecondsSinceEpoch}',

                      idEmpresa: idEmpresa,

                      patente: patenteCtrl.text.trim().toUpperCase(),

                      marca: marcaCtrl.text.trim().isEmpty ? null : marcaCtrl.text.trim(),

                      modelo: modeloCtrl.text.trim().isEmpty ? null : modeloCtrl.text.trim(),

                      anio: int.tryParse(anioCtrl.text.trim()),

                      categoriaPeaje: selectedCategoria,

                      rendimientoKmPorLitro: rendKm,

                      costoMantenimientoPorKm: costoMaint,

                      capacidadEstanqueLitros: capEstanque,

                      tieneEquipoAuxiliar: tieneAuxiliar,

                      tipoEquipoAuxiliar: tieneAuxiliar ? 'Thermo King / Reefer' : null,

                      identificadorAuxiliar: tieneAuxiliar ? idAuxiliarCtrl.text.trim() : null,

                      capacidadEstanqueAuxiliar: capAux,

                      consumoHoraAuxiliar: consumoAux,

                      consumoRalentiLitrosHora: ralentiConsumo,

                      maxMinutosRalentiAlerta: ralentiAlerta,

                    )

                  : vehiculoAEditar.copyWith(

                      patente: patenteCtrl.text.trim().toUpperCase(),

                      marca: marcaCtrl.text.trim().isEmpty ? null : marcaCtrl.text.trim(),

                      modelo: modeloCtrl.text.trim().isEmpty ? null : modeloCtrl.text.trim(),

                      anio: int.tryParse(anioCtrl.text.trim()),

                      categoriaPeaje: selectedCategoria,

                      rendimientoKmPorLitro: rendKm,

                      costoMantenimientoPorKm: costoMaint,

                      capacidadEstanqueLitros: capEstanque,

                      tieneEquipoAuxiliar: tieneAuxiliar,

                      tipoEquipoAuxiliar: tieneAuxiliar ? 'Thermo King / Reefer' : vehiculoAEditar.tipoEquipoAuxiliar,

                      identificadorAuxiliar: tieneAuxiliar ? idAuxiliarCtrl.text.trim() : vehiculoAEditar.identificadorAuxiliar,

                      capacidadEstanqueAuxiliar: capAux ?? vehiculoAEditar.capacidadEstanqueAuxiliar,

                      consumoHoraAuxiliar: consumoAux,

                      consumoRalentiLitrosHora: ralentiConsumo,

                      maxMinutosRalentiAlerta: ralentiAlerta,

                    );



              if (vehiculoAEditar == null) {

                await ref.read(adminRepositoryProvider).addVehicle(vehicle);

              } else {

                await ref.read(adminRepositoryProvider).updateVehicle(vehicle);

              }

              if (ctx.mounted) Navigator.pop(ctx);

            },

            child: const Text('Guardar'),

          ),

        ],

      ),

    );



    patenteCtrl.dispose();

    marcaCtrl.dispose();

    modeloCtrl.dispose();

    anioCtrl.dispose();

    estanqueCtrl.dispose();

    rendimientoCtrl.dispose();

    ralentiConsumoCtrl.dispose();

    ralentiAlertaCtrl.dispose();

    idAuxiliarCtrl.dispose();

    capAuxiliarCtrl.dispose();

    consumoAuxCtrl.dispose();

    costoMantenimientoCtrl.dispose();

  }



  Widget _dialogField(
    TextEditingController ctrl, String label,
    TextCapitalization cap, bool required, {
    TextInputType? inputType,
  }) {
    return Builder(
      builder: (context) => TextFormField(
        controller: ctrl,
        textCapitalization: cap,
        keyboardType: inputType,
        style: TextStyle(color: context.palette.textPrimary),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: TextStyle(color: context.palette.textSecondary),
          filled: true,
          fillColor: context.palette.bgSurfaceElevated,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
          isDense: true,
        ),
        validator: required ? (v) => v == null || v.trim().isEmpty ? 'Requerido' : null : null,
      ),
    );
  }



  void _confirmDelete(BuildContext context, WidgetRef ref, VehicleModel v) {

    showDialog(

      context: context,

      builder: (ctx) => AlertDialog(

        backgroundColor: context.palette.bgSurfaceElevated,

        title: const Text('Eliminar Vehículo'),

        content: Text('¿Seguro que deseas eliminar el camión ${v.patente}?'),

        actions: [

          TextButton(

            onPressed: () => Navigator.pop(ctx),

            child: const Text('Cancelar', style: TextStyle(color: Colors.grey)),

          ),

          ElevatedButton(

            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),

            onPressed: () async {

              await ref.read(adminRepositoryProvider).deleteVehicle(v.id);

              if (ctx.mounted) Navigator.pop(ctx);

            },

            child: const Text('Eliminar'),

          ),

        ],

      ),

    );

  }



  Widget _buildEmpty() {

    return const Center(

      child: Column(

        mainAxisSize: MainAxisSize.min,

        children: [

          Icon(Icons.local_shipping_outlined, size: 64, color: Colors.grey),

          SizedBox(height: 16),

          Text('No hay camiones registrados', style: TextStyle(color: Colors.grey, fontSize: 16)),

          SizedBox(height: 8),

          Text('Agrega tu primer camión con el botón superior.', style: TextStyle(color: Colors.grey, fontSize: 13)),

        ],

      ),

    );

  }

}

