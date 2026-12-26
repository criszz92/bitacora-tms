import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/pdf_generator.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../data/repositories/mantenimiento_repository.dart';
import '../../domain/models/incidencia_model.dart';
import '../../domain/models/mantenimiento_model.dart';
import '../../domain/services/mantenimiento_engine_service.dart';
import '../../domain/services/payment_duplicate_checker.dart';
import '../providers/admin_provider.dart';
import 'admin_responsive_header.dart';
import 'payment_tray_filter_bar.dart';
import 'registrar_pago_modal.dart';

/// Franja compacta de multi-contadores preventivos (`vehiculos/{id}.planPreventivo`) para Tracto o Rampla.
/// Opera 100% en memoria (`0` lecturas Firestore extra) y no menciona odómetro ni aceite en ramplas.
class VehiclePreventiveCountersStrip extends StatelessWidget {
  final VehicleModel vehicle;
  final List<PreventiveComponentStatus> statuses;
  final VoidCallback? onManageTires;

  const VehiclePreventiveCountersStrip({
    super.key,
    required this.vehicle,
    required this.statuses,
    this.onManageTires,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final tires = MantenimientoEngineService.readTires(vehicle);

    return Container(
      key: Key('plan_preventivo_strip_${vehicle.patente}'),
      width: double.infinity,
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: p.bgSurfaceElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                vehicle.isSemirremolque
                    ? 'PLAN PREVENTIVO RAMPLA (5 COMPONENTES)'
                    : 'PLAN PREVENTIVO TRACTO (5 COMPONENTES)',
                style: TextStyle(
                  color: p.textMuted,
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.9,
                ),
              ),
              if (onManageTires != null)
                TextButton.icon(
                  key: Key('btn_tires_${vehicle.patente}'),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: onManageTires,
                  icon: Icon(Icons.tire_repair_outlined, size: 14, color: p.accentText),
                  label: Text(
                    'Neumáticos (${tires.length})',
                    style: TextStyle(
                      color: p.accentText,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: statuses.map((s) {
              final Color c = switch (s.severity) {
                PreventiveCounterSeverity.vencido => Colors.redAccent,
                PreventiveCounterSeverity.critico => Colors.orangeAccent,
                PreventiveCounterSeverity.proximo => Colors.amber,
                PreventiveCounterSeverity.alDia => p.successText,
                PreventiveCounterSeverity.sinConfigurar => p.textMuted,
              };
              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: c.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.withValues(alpha: 0.35)),
                ),
                child: Text(
                  '${s.spec.label}: ${s.summaryLabel}',
                  style: TextStyle(color: c, fontSize: 10.5, fontWeight: FontWeight.w700),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }
}

/// Diálogo reutilizable para crear una Orden de Trabajo (desde cero o promovida desde un Reporte de Chofer).
Future<MantenimientoModel?> showCreateOrPromoteWorkOrderDialog(
  BuildContext context,
  WidgetRef ref, {
  required List<VehicleModel> vehicles,
  IncidenciaModel? origenIncidencia,
  VehicleModel? initialVehicle,
}) async {
  final user = ref.read(currentUserProfileProvider).value;
  if (user == null || vehicles.isEmpty) return null;

  VehicleModel selectedVehicle = initialVehicle ??
      (origenIncidencia != null
          ? (vehicles
                  .where((v) =>
                      v.id == origenIncidencia.vehicleId ||
                      v.patente.toUpperCase() == origenIncidencia.vehiclePatente.toUpperCase())
                  .firstOrNull ??
              vehicles.first)
          : vehicles.first);

  String tipo = origenIncidencia != null
      ? TipoIntervencionMantenimiento.correctiva
      : TipoIntervencionMantenimiento.preventiva;
  String estadoOt = origenIncidencia != null
      ? EstadoOrdenTrabajo.enTaller
      : EstadoOrdenTrabajo.pendiente;
  String modalidad = ModalidadTallerMantenimiento.externo;
  bool enviarACxp = false;

  final descCtrl = TextEditingController(text: origenIncidencia?.descripcion ?? '');
  final proveedorCtrl = TextEditingController(text: origenIncidencia?.tallerProveedor ?? '');
  final rutProvCtrl = TextEditingController();
  final folioCtrl = TextEditingController(text: origenIncidencia?.numeroFactura ?? '');
  final manoObraCtrl = TextEditingController(text: '0');
  final repuestoNombreCtrl = TextEditingController();
  final repuestoCostoCtrl = TextEditingController();
  final odoCtrl = TextEditingController(
    text: selectedVehicle.isSemirremolque
        ? ''
        : selectedVehicle.currentOdometer.round().toString(),
  );
  final selectedComponents = <String>{};
  final repuestos = <RepuestoMantenimientoItem>[];
  final formKey = GlobalKey<FormState>();

  final created = await showDialog<MantenimientoModel>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) {
        final p = ctx.palette;
        final specs = MantenimientoEngineService.specsForVehicle(selectedVehicle);
        final costoRep = repuestos.fold<double>(0.0, (s, r) => s + r.subtotal);
        final manoObra = NumberUtils.parseClpInt(manoObraCtrl.text)?.toDouble() ?? 0.0;
        final totalEst = costoRep + manoObra;

        return AlertDialog(
          key: const Key('create_ot_dialog'),
          backgroundColor: p.bgSurfaceElevated,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(
            origenIncidencia != null
                ? 'Promover Reporte a Orden de Trabajo'
                : 'Nueva Orden de Trabajo / Hoja de Vida',
            style: TextStyle(color: p.textPrimary, fontSize: 16, fontWeight: FontWeight.bold),
          ),
          content: SizedBox(
            width: adminResponsiveDialogWidth(ctx, 540),
            child: SingleChildScrollView(
              child: Form(
                key: formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DropdownButtonFormField<String>(
                      key: const Key('ot_vehicle_dropdown'),
                      initialValue: selectedVehicle.id,
                      isExpanded: true,
                      dropdownColor: p.bgSurface,
                      style: TextStyle(color: p.textPrimary, fontSize: 13),
                      decoration: InputDecoration(
                        labelText: 'Unidad (Tracto / Rampla) *',
                        filled: true,
                        fillColor: p.bgSurface,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      items: vehicles
                          .map((v) => DropdownMenuItem(
                                value: v.id,
                                child: Text(
                                  '${v.patente} · ${v.isSemirremolque ? 'RAMPLA' : 'TRACTO'}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ))
                          .toList(),
                      onChanged: (id) {
                        if (id == null) return;
                        final v = vehicles.firstWhere((u) => u.id == id);
                        setDialogState(() {
                          selectedVehicle = v;
                          selectedComponents.clear();
                          odoCtrl.text = v.isSemirremolque ? '' : v.currentOdometer.round().toString();
                        });
                      },
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            initialValue: tipo,
                            isExpanded: true,
                            dropdownColor: p.bgSurface,
                            style: TextStyle(color: p.textPrimary, fontSize: 13),
                            decoration: InputDecoration(
                              labelText: 'Tipo *',
                              filled: true,
                              fillColor: p.bgSurface,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            items: TipoIntervencionMantenimiento.all
                                .map((t) => DropdownMenuItem(
                                      value: t,
                                      child: Text(TipoIntervencionMantenimiento.label(t)),
                                    ))
                                .toList(),
                            onChanged: (v) {
                              if (v != null) setDialogState(() => tipo = v);
                            },
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            key: const Key('ot_estado_dropdown'),
                            initialValue: estadoOt,
                            isExpanded: true,
                            dropdownColor: p.bgSurface,
                            style: TextStyle(color: p.textPrimary, fontSize: 13),
                            decoration: InputDecoration(
                              labelText: 'Estado OT *',
                              filled: true,
                              fillColor: p.bgSurface,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            items: EstadoOrdenTrabajo.all
                                .map((e) => DropdownMenuItem(
                                      value: e,
                                      child: Text(EstadoOrdenTrabajo.label(e)),
                                    ))
                                .toList(),
                            onChanged: (v) {
                              if (v != null) setDialogState(() => estadoOt = v);
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            initialValue: modalidad,
                            isExpanded: true,
                            dropdownColor: p.bgSurface,
                            style: TextStyle(color: p.textPrimary, fontSize: 13),
                            decoration: InputDecoration(
                              labelText: 'Taller *',
                              filled: true,
                              fillColor: p.bgSurface,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            items: ModalidadTallerMantenimiento.all
                                .map((m) => DropdownMenuItem(
                                      value: m,
                                      child: Text(ModalidadTallerMantenimiento.label(m)),
                                    ))
                                .toList(),
                            onChanged: (v) {
                              if (v != null) setDialogState(() => modalidad = v);
                            },
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextFormField(
                            controller: odoCtrl,
                            keyboardType: TextInputType.number,
                            style: TextStyle(color: p.textPrimary, fontSize: 13),
                            decoration: InputDecoration(
                              labelText: selectedVehicle.isSemirremolque
                                  ? 'KM heredados (opc.)'
                                  : 'Odómetro (km)',
                              filled: true,
                              fillColor: p.bgSurface,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (modalidad == ModalidadTallerMantenimiento.externo) ...[
                      const SizedBox(height: 10),
                      TextFormField(
                        controller: proveedorCtrl,
                        style: TextStyle(color: p.textPrimary, fontSize: 13),
                        decoration: InputDecoration(
                          labelText: 'Taller / Proveedor externo',
                          filled: true,
                          fillColor: p.bgSurface,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: rutProvCtrl,
                              style: TextStyle(color: p.textPrimary, fontSize: 13),
                              decoration: InputDecoration(
                                labelText: 'RUT Proveedor (opc.)',
                                filled: true,
                                fillColor: p.bgSurface,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextFormField(
                              controller: folioCtrl,
                              style: TextStyle(color: p.textPrimary, fontSize: 13),
                              decoration: InputDecoration(
                                labelText: 'N° Factura / OT',
                                filled: true,
                                fillColor: p.bgSurface,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 10),
                    TextFormField(
                      key: const Key('ot_descripcion_field'),
                      controller: descCtrl,
                      maxLines: 2,
                      style: TextStyle(color: p.textPrimary, fontSize: 13),
                      decoration: InputDecoration(
                        labelText: 'Descripción / Trabajo a realizar *',
                        filled: true,
                        fillColor: p.bgSurface,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      validator: (v) =>
                          (v == null || v.trim().length < 3) ? 'Ingresa una descripción' : null,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Componentes atendidos (resetea Plan Preventivo al cerrar):',
                      style: TextStyle(color: p.textSecondary, fontSize: 11.5, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: specs.map((s) {
                        final sel = selectedComponents.contains(s.key);
                        return FilterChip(
                          label: Text(s.label, style: const TextStyle(fontSize: 11)),
                          selected: sel,
                          onSelected: (v) => setDialogState(() {
                            if (v) {
                              selectedComponents.add(s.key);
                            } else {
                              selectedComponents.remove(s.key);
                            }
                          }),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: manoObraCtrl,
                      keyboardType: TextInputType.number,
                      style: TextStyle(color: p.textPrimary, fontSize: 13),
                      decoration: InputDecoration(
                        labelText: 'Mano de obra / Servicio (\$ CLP)',
                        filled: true,
                        fillColor: p.bgSurface,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: TextFormField(
                            controller: repuestoNombreCtrl,
                            style: TextStyle(color: p.textPrimary, fontSize: 12.5),
                            decoration: InputDecoration(
                              labelText: 'Repuesto (ej. Filtro diésel)',
                              isDense: true,
                              filled: true,
                              fillColor: p.bgSurface,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: TextFormField(
                            controller: repuestoCostoCtrl,
                            keyboardType: TextInputType.number,
                            style: TextStyle(color: p.textPrimary, fontSize: 12.5),
                            decoration: InputDecoration(
                              labelText: '\$ Costo',
                              isDense: true,
                              filled: true,
                              fillColor: p.bgSurface,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Agregar repuesto',
                          onPressed: () {
                            final nom = repuestoNombreCtrl.text.trim();
                            final cost = NumberUtils.parseClpInt(repuestoCostoCtrl.text)?.toDouble() ?? 0.0;
                            if (nom.isEmpty || cost <= 0) return;
                            setDialogState(() {
                              repuestos.add(RepuestoMantenimientoItem(nombre: nom, costoUnitario: cost));
                              repuestoNombreCtrl.clear();
                              repuestoCostoCtrl.clear();
                            });
                          },
                          icon: Icon(Icons.add_circle_outline, color: p.accentText),
                        ),
                      ],
                    ),
                    if (repuestos.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      ...repuestos.asMap().entries.map((e) => Padding(
                            padding: const EdgeInsets.only(bottom: 3),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '• ${e.value.nombre} (${NumberUtils.formatClp(e.value.subtotal)})',
                                    style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                                  ),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(Icons.close, size: 14, color: Colors.redAccent),
                                  onPressed: () => setDialogState(() => repuestos.removeAt(e.key)),
                                ),
                              ],
                            ),
                          )),
                    ],
                    const SizedBox(height: 8),
                    Text(
                      'Costo Total Estimado: ${NumberUtils.formatClp(totalEst)}',
                      style: TextStyle(color: p.successText, fontWeight: FontWeight.w800, fontSize: 13),
                    ),
                    if (estadoOt == EstadoOrdenTrabajo.cerrada && totalEst > 0) ...[
                      const SizedBox(height: 6),
                      CheckboxListTile(
                        value: enviarACxp,
                        onChanged: (v) => setDialogState(() => enviarACxp = v ?? false),
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: Text(
                          'Crear obligación pendiente en Cuentas por Pagar (CxP)',
                          style: TextStyle(color: p.textPrimary, fontSize: 12),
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
              child: Text('Cancelar', style: TextStyle(color: p.textSecondary)),
            ),
            ElevatedButton(
              key: const Key('ot_save_btn'),
              style: ElevatedButton.styleFrom(
                backgroundColor: p.accent,
                foregroundColor: AppTheme.isDark(ctx) ? Colors.black : Colors.white,
              ),
              onPressed: () async {
                if (!formKey.currentState!.validate()) return;
                final odo = NumberUtils.parseClpInt(odoCtrl.text)?.toDouble();
                final otModel = MantenimientoModel(
                  id: '',
                  idEmpresa: user.idEmpresa,
                  vehicleId: selectedVehicle.patente,
                  vehicleDocId: selectedVehicle.id,
                  esSemirremolque: selectedVehicle.isSemirremolque,
                  tipoIntervencion: tipo,
                  estadoOt: estadoOt,
                  modalidadTaller: modalidad,
                  proveedorTaller: proveedorCtrl.text.trim().isEmpty ? null : proveedorCtrl.text.trim(),
                  rutProveedorTaller: rutProvCtrl.text.trim().isEmpty ? null : rutProvCtrl.text.trim(),
                  folioFacturaTaller: folioCtrl.text.trim().isEmpty ? null : folioCtrl.text.trim(),
                  componentesAtendidos: selectedComponents.toList(),
                  descripcion: descCtrl.text.trim(),
                  repuestos: repuestos,
                  costoManoObra: manoObra,
                  costoRepuestos: costoRep,
                  costoNeto: (totalEst / 1.19).roundToDouble(),
                  costoTotal: totalEst,
                  odometroRegistro: odo,
                  fechaIntervencion: DateTime.now(),
                  origenIncidenciaId: origenIncidencia?.id,
                  creadoPor: user.uid,
                  creadoAt: DateTime.now(),
                );
                try {
                  final saved = await ref.read(mantenimientoRepositoryProvider).crearOrdenTrabajo(
                        ot: otModel,
                        vehicle: selectedVehicle,
                        adminUid: user.uid,
                        adminNombre: user.nombre,
                        origenIncidenciaId: origenIncidencia?.id,
                        enviarACxp: enviarACxp,
                      );
                  if (ctx.mounted) Navigator.pop(ctx, saved);
                } catch (e) {
                  if (ctx.mounted) {
                    ScaffoldMessenger.of(ctx).showSnackBar(
                      SnackBar(content: Text('Error creando OT: $e'), backgroundColor: Colors.redAccent),
                    );
                  }
                }
              },
              child: const Text('Guardar OT', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    ),
  );

  descCtrl.dispose();
  proveedorCtrl.dispose();
  rutProvCtrl.dispose();
  folioCtrl.dispose();
  manoObraCtrl.dispose();
  repuestoNombreCtrl.dispose();
  repuestoCostoCtrl.dispose();
  odoCtrl.dispose();

  return created;
}

/// Diálogo liviano para gestionar Neumáticos por Eje de una unidad (`vehiculos/{id}.planPreventivo['neumaticos']`).
Future<void> showTireAxleDialog(
  BuildContext context,
  WidgetRef ref, {
  required VehicleModel vehicle,
}) async {
  final user = ref.read(currentUserProfileProvider).value;
  if (user == null) return;

  final positions = MantenimientoEngineService.tirePositionsForVehicle(vehicle);
  String selectedPos = positions.first;
  String estadoCiclo = TirePositionRecord.estadoNuevo;
  final marcaCtrl = TextEditingController();
  final kmCtrl = TextEditingController(
    text: vehicle.isSemirremolque ? '0' : vehicle.currentOdometer.round().toString(),
  );
  final recauchajesCtrl = TextEditingController(text: '0');
  final motivoBajaCtrl = TextEditingController();

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) {
        final p = ctx.palette;
        final currentTires = MantenimientoEngineService.readTires(vehicle);

        return AlertDialog(
          key: const Key('tire_axle_dialog'),
          backgroundColor: p.bgSurfaceElevated,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(
            'Neumáticos por Eje · ${vehicle.patente}',
            style: TextStyle(color: p.textPrimary, fontSize: 16, fontWeight: FontWeight.bold),
          ),
          content: SizedBox(
            width: adminResponsiveDialogWidth(ctx, 500),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (currentTires.isNotEmpty) ...[
                    Text(
                      'Posiciones registradas (${currentTires.length}):',
                      style: TextStyle(color: p.textSecondary, fontSize: 11.5, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    ...currentTires.map((t) => Container(
                          margin: const EdgeInsets.only(bottom: 6),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                          decoration: BoxDecoration(
                            color: p.bgSurface,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: p.borderSubtle),
                          ),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: p.accentSoft,
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: Text(
                                  t.posicion,
                                  style: TextStyle(
                                    color: p.accentText,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '${t.marcaMedida} · ${t.estadoCiclo} · Recauchajes: ${t.recauchajesCount}',
                                  style: TextStyle(color: p.textPrimary, fontSize: 11.5),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        )),
                    Divider(height: 18, color: p.borderSubtle),
                  ],
                  Text(
                    'Registrar / actualizar posición:',
                    style: TextStyle(color: p.textSecondary, fontSize: 11.5, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: selectedPos,
                          isExpanded: true,
                          dropdownColor: p.bgSurface,
                          style: TextStyle(color: p.textPrimary, fontSize: 13),
                          decoration: InputDecoration(
                            labelText: 'Posición eje',
                            filled: true,
                            fillColor: p.bgSurface,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          items: positions
                              .map((pos) => DropdownMenuItem(value: pos, child: Text(pos)))
                              .toList(),
                          onChanged: (v) {
                            if (v != null) setDialogState(() => selectedPos = v);
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: estadoCiclo,
                          isExpanded: true,
                          dropdownColor: p.bgSurface,
                          style: TextStyle(color: p.textPrimary, fontSize: 13),
                          decoration: InputDecoration(
                            labelText: 'Estado ciclo',
                            filled: true,
                            fillColor: p.bgSurface,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          items: TirePositionRecord.estadosValidos
                              .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                              .toList(),
                          onChanged: (v) {
                            if (v != null) setDialogState(() => estadoCiclo = v);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    key: const Key('tire_marca_field'),
                    controller: marcaCtrl,
                    style: TextStyle(color: p.textPrimary, fontSize: 13),
                    decoration: InputDecoration(
                      labelText: 'Marca y medida (ej. Bridgestone 295/80R22.5) *',
                      filled: true,
                      fillColor: p.bgSurface,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: kmCtrl,
                          keyboardType: TextInputType.number,
                          style: TextStyle(color: p.textPrimary, fontSize: 13),
                          decoration: InputDecoration(
                            labelText: 'KM postura',
                            filled: true,
                            fillColor: p.bgSurface,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: recauchajesCtrl,
                          keyboardType: TextInputType.number,
                          style: TextStyle(color: p.textPrimary, fontSize: 13),
                          decoration: InputDecoration(
                            labelText: 'Recauchajes',
                            filled: true,
                            fillColor: p.bgSurface,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (estadoCiclo == TirePositionRecord.estadoBaja) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: motivoBajaCtrl,
                      style: TextStyle(color: p.textPrimary, fontSize: 13),
                      decoration: InputDecoration(
                        labelText: 'Motivo de baja',
                        filled: true,
                        fillColor: p.bgSurface,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Cerrar', style: TextStyle(color: p.textSecondary)),
            ),
            ElevatedButton(
              key: const Key('tire_save_btn'),
              style: ElevatedButton.styleFrom(
                backgroundColor: p.accent,
                foregroundColor: AppTheme.isDark(ctx) ? Colors.black : Colors.white,
              ),
              onPressed: () async {
                if (marcaCtrl.text.trim().isEmpty) return;
                final tire = TirePositionRecord(
                  posicion: selectedPos,
                  marcaMedida: marcaCtrl.text.trim(),
                  fechaPostura: DateTime.now(),
                  kmPostura: NumberUtils.parseClpInt(kmCtrl.text)?.toDouble() ?? 0.0,
                  estadoCiclo: estadoCiclo,
                  recauchajesCount: NumberUtils.parseClpInt(recauchajesCtrl.text) ?? 0,
                  motivoBaja: motivoBajaCtrl.text.trim().isEmpty ? null : motivoBajaCtrl.text.trim(),
                );
                final nextPlan = MantenimientoEngineService.upsertTireInPlan(
                  vehicle.planPreventivo,
                  tire,
                );
                await ref.read(mantenimientoRepositoryProvider).actualizarPlanPreventivoYNeumaticos(
                      vehicle: vehicle,
                      planPreventivo: nextPlan,
                      adminUid: user.uid,
                      adminNombre: user.nombre,
                    );
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Guardar Neumático', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    ),
  );

  marcaCtrl.dispose();
  kmCtrl.dispose();
  recauchajesCtrl.dispose();
  motivoBajaCtrl.dispose();
}

/// Tab 1 de Mantenimiento 2.0: Hoja de Vida (Bitácora) y Órdenes de Trabajo (0 listeners en tiempo real).
class MantenimientoHojaVidaTab extends ConsumerStatefulWidget {
  const MantenimientoHojaVidaTab({super.key});

  @override
  ConsumerState<MantenimientoHojaVidaTab> createState() => _MantenimientoHojaVidaTabState();
}

class _MantenimientoHojaVidaTabState extends ConsumerState<MantenimientoHojaVidaTab> {
  bool _isLoading = false;
  String? _loadedEmp;
  String? _error;
  List<MantenimientoModel> _items = const [];

  String _estadoFilter = 'TODOS';
  String? _selectedVehicleDocId;
  int? _selectedYear;
  int? _loadedYear;

  Future<void> _loadOnce(String idEmpresa, {bool force = false, int? year}) async {
    final emp = idEmpresa.trim();
    if (emp.isEmpty) return;
    final targetYear = year ?? _selectedYear;
    if (!force && _loadedEmp == emp && _loadedYear == targetYear && !_isLoading) return;

    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final store = ref.read(adminSessionStoreProvider);
      final cached = force ? null : store.getCachedMantenimientos(year: targetYear);
      final list = cached ??
          await ref.read(mantenimientoRepositoryProvider).fetchMantenimientos(
                idEmpresa: emp,
                year: targetYear,
              );
      if (cached == null) store.cacheMantenimientos(list, year: targetYear);
      if (!mounted) return;
      setState(() {
        _items = list;
        _loadedEmp = emp;
        _loadedYear = targetYear;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Error cargando Hoja de Vida: $e';
        _isLoading = false;
      });
    }
  }

  Future<void> _closeWorkOrder(MantenimientoModel ot, VehicleModel? vehicle) async {
    final user = ref.read(currentUserProfileProvider).value;
    if (user == null || vehicle == null) return;

    final diagCtrl = TextEditingController(text: ot.diagnostico ?? '');
    final totalCtrl = TextEditingController(
      text: ot.costoTotal > 0 ? ot.costoTotal.round().toString() : '0',
    );
    final odoCtrl = TextEditingController(
      text: ot.odometroRegistro?.round().toString() ??
          (vehicle.isSemirremolque ? '' : vehicle.currentOdometer.round().toString()),
    );
    bool enviarACxp = ot.cxpDocId == null && ot.modalidadTaller == ModalidadTallerMantenimiento.externo;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: ctx.palette.bgSurfaceElevated,
          title: Text('Cerrar OT · ${ot.vehicleId}', style: TextStyle(color: ctx.palette.textPrimary)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: diagCtrl,
                  maxLines: 2,
                  style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
                  decoration: const InputDecoration(labelText: 'Diagnóstico / Trabajo realizado'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: totalCtrl,
                  keyboardType: TextInputType.number,
                  style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
                  decoration: const InputDecoration(labelText: 'Costo Final Total (\$ CLP)'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: odoCtrl,
                  keyboardType: TextInputType.number,
                  style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13),
                  decoration: InputDecoration(
                    labelText: vehicle.isSemirremolque ? 'KM heredados' : 'Odómetro al cierre (km)',
                  ),
                ),
                if (ot.cxpDocId == null) ...[
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    value: enviarACxp,
                    onChanged: (v) => setD(() => enviarACxp = v ?? false),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(
                      'Enviar factura/costo a Cuentas por Pagar (CxP)',
                      style: TextStyle(color: ctx.palette.textPrimary, fontSize: 12),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Cerrar OT y Liberar Unidad'),
            ),
          ],
        ),
      ),
    );
    if (ok == true && mounted) {
      final total = NumberUtils.parseClpInt(totalCtrl.text)?.toDouble() ?? ot.costoTotal;
      final odo = NumberUtils.parseClpInt(odoCtrl.text)?.toDouble();
      await ref.read(mantenimientoRepositoryProvider).transicionarEstadoOt(
            ot: ot,
            vehicle: vehicle,
            nuevoEstado: EstadoOrdenTrabajo.cerrada,
            adminUid: user.uid,
            adminNombre: user.nombre,
            diagnosticoFinal: diagCtrl.text.trim(),
            costoFinalTotal: total,
            odometroCierre: odo,
            enviarACxp: enviarACxp,
          );
      await _loadOnce(user.idEmpresa, force: true);
    }
    diagCtrl.dispose();
    totalCtrl.dispose();
    odoCtrl.dispose();
  }

  Future<void> _payWorkOrder(MantenimientoModel ot) async {
    final user = ref.read(currentUserProfileProvider).value;
    if (user == null) return;
    final store = ref.read(adminSessionStoreProvider);

    final res = await RegistrarPagoModal.show(
      context: context,
      title: 'Registrar Pago Mantenimiento',
      subtitle: '${ot.vehicleId} · ${TipoIntervencionMantenimiento.label(ot.tipoIntervencion)}',
      beneficiaryLabel: ot.proveedorTaller ?? 'Taller ${ot.vehicleId}',
      amount: ot.costoTotal,
      actorUid: user.uid,
      onCheckDuplicate: (banco, numeroOp) async => PaymentDuplicateChecker.findDuplicates(
        idEmpresa: ot.idEmpresa,
        bancoOrigen: banco,
        numeroOperacion: numeroOp,
        viaticos: store.cachedSessionViaticos,
        expenses: store.cachedSessionExpenses,
        liquidaciones: store.cachedSessionLiquidaciones,
        cuentasPorPagar: store.cachedSessionCuentasPorPagar,
        excludeDocId: ot.id,
      ),
    );
    if (res == null || !mounted) return;
    await ref.read(mantenimientoRepositoryProvider).registrarPagoMantenimiento(
          ot: ot,
          payment: res.payment,
          adminUid: user.uid,
          adminNombre: user.nombre,
        );
    await _loadOnce(user.idEmpresa, force: true);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final user = ref.watch(currentUserProfileProvider).value;
    final idEmpresa = (user?.idEmpresa ?? '').trim();
    final vehicles = ref.watch(adminVehiclesProvider).value ?? const <VehicleModel>[];
    final isNarrow = MediaQuery.sizeOf(context).width < 900;

    if (idEmpresa.isNotEmpty && _loadedEmp != idEmpresa && !_isLoading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadOnce(idEmpresa);
      });
    }

    final filtered = _items.where((m) {
      if (_estadoFilter != 'TODOS' && m.estadoOt != _estadoFilter) return false;
      if (_selectedVehicleDocId != null && m.vehicleDocId != _selectedVehicleDocId) return false;
      return true;
    }).toList();

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: isNarrow ? 16 : 40, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final e in const ['TODOS', 'PENDIENTE', 'EN_TALLER', 'CERRADA'])
                    ChoiceChip(
                      label: Text(
                        e == 'TODOS' ? 'Todas (${_items.length})' : EstadoOrdenTrabajo.label(e),
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      selected: _estadoFilter == e,
                      onSelected: (_) => setState(() => _estadoFilter = e),
                    ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    key: const Key('btn_pdf_hoja_vida_mantenimiento'),
                    onPressed: () async {
                      try {
                        final selectedVehicle = _selectedVehicleDocId == null
                            ? null
                            : vehicles
                                .where((v) => v.id == _selectedVehicleDocId)
                                .firstOrNull;
                        final config = ref.read(companyConfigProvider).value;
                        final company = ref.read(currentCompanyProvider).value;
                        final bytes =
                            await PdfGenerator.generateMantenimientoHojaVidaPdf(
                          vehicle: selectedVehicle,
                          mantenimientos: filtered,
                          config: config,
                          company: company,
                        );
                        final fname = selectedVehicle != null
                            ? 'Hoja_de_Vida_${selectedVehicle.patente}.pdf'
                            : 'Bitacora_Mantenimiento_Flota.pdf';
                        await Printing.sharePdf(bytes: bytes, filename: fname);
                      } catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('Error generando PDF Hoja de Vida: $e'),
                              backgroundColor: Colors.redAccent,
                            ),
                          );
                        }
                      }
                    },
                    icon: const Icon(Icons.picture_as_pdf_outlined, size: 17),
                    label: const Text('PDF Hoja de Vida'),
                  ),
                  ElevatedButton.icon(
                    key: const Key('btn_nueva_ot_mantenimiento'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: p.accent,
                      foregroundColor:
                          AppTheme.isDark(context) ? Colors.black : Colors.white,
                    ),
                    onPressed: vehicles.isEmpty
                        ? null
                        : () async {
                            final created = await showCreateOrPromoteWorkOrderDialog(
                              context,
                              ref,
                              vehicles: vehicles,
                            );
                            if (created != null && mounted) {
                              await _loadOnce(idEmpresa, force: true);
                            }
                          },
                    icon: const Icon(Icons.add_rounded, size: 17),
                    label: const Text(
                      'Nueva OT / Bitácora',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ],
          ),
          if (vehicles.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                SizedBox(
                  width: isNarrow ? double.infinity : 280,
                  child: DropdownButtonFormField<String?>(
                    initialValue: vehicles.any((v) => v.id == _selectedVehicleDocId)
                        ? _selectedVehicleDocId
                        : null,
                    isExpanded: true,
                    dropdownColor: p.bgSurface,
                    style: TextStyle(color: p.textPrimary, fontSize: 12.5),
                    decoration: InputDecoration(
                      labelText: 'Filtrar por unidad',
                      isDense: true,
                      filled: true,
                      fillColor: p.bgSurface,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    items: [
                      const DropdownMenuItem<String?>(value: null, child: Text('Toda la flota')),
                      ...vehicles.map((v) => DropdownMenuItem<String?>(
                            value: v.id,
                            child: Text('${v.patente} (${v.isSemirremolque ? 'Rampla' : 'Tracto'})'),
                          )),
                    ],
                    onChanged: (v) => setState(() => _selectedVehicleDocId = v),
                  ),
                ),
                SizedBox(
                  width: isNarrow ? double.infinity : 180,
                  child: DropdownButtonFormField<int?>(
                    key: const Key('mantenimiento_year_filter'),
                    initialValue: _selectedYear,
                    isExpanded: true,
                    dropdownColor: p.bgSurface,
                    style: TextStyle(color: p.textPrimary, fontSize: 12.5),
                    decoration: InputDecoration(
                      labelText: 'Año (acotado Spark)',
                      isDense: true,
                      filled: true,
                      fillColor: p.bgSurface,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    items: [
                      const DropdownMenuItem<int?>(value: null, child: Text('Todos los años')),
                      for (int y = DateTime.now().year; y >= 2023; y--)
                        DropdownMenuItem<int?>(value: y, child: Text('Año $y')),
                    ],
                    onChanged: (y) {
                      setState(() => _selectedYear = y);
                      _loadOnce(idEmpresa, force: false, year: y);
                    },
                  ),
                ),
              ],
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
          ],
          const SizedBox(height: 12),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : filtered.isEmpty
                    ? Center(
                        child: Text(
                          'No hay órdenes de trabajo o registros en la Hoja de Vida.',
                          style: TextStyle(color: p.textSecondary),
                          textAlign: TextAlign.center,
                        ),
                      )
                    : ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (ctx, i) {
                          final ot = filtered[i];
                          final vehicle =
                              vehicles.where((v) => v.id == ot.vehicleDocId).firstOrNull;
                          final estadoColor = ot.isEnTaller
                              ? Colors.orangeAccent
                              : (ot.isCerrada ? p.successText : Colors.amber);

                          return Container(
                            key: Key('ot_card_${ot.id}'),
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: p.bgSurface,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: p.borderSubtle),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(
                                      ot.vehicleId,
                                      style: TextStyle(
                                        color: p.textPrimary,
                                        fontWeight: FontWeight.w800,
                                        fontSize: 14,
                                      ),
                                    ),
                                    _pill(TipoIntervencionMantenimiento.label(ot.tipoIntervencion), p.infoText),
                                    _pill(EstadoOrdenTrabajo.label(ot.estadoOt), estadoColor),
                                    _pill(ModalidadTallerMantenimiento.label(ot.modalidadTaller), p.textSecondary),
                                    if (ot.cxpDocId != null) _pill('CxP ✓', p.accentText),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  ot.descripcion,
                                  style: TextStyle(color: p.textPrimary, fontSize: 13),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  [
                                    DateFormat('dd/MM/yyyy').format(ot.fechaIntervencion),
                                    if (ot.proveedorTaller != null) ot.proveedorTaller!,
                                    if (ot.odometroRegistro != null)
                                      '${ot.odometroRegistro!.round()} km',
                                    'Costo: ${NumberUtils.formatClp(ot.costoTotal)}',
                                  ].join(' · '),
                                  style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                                ),
                                const SizedBox(height: 10),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    if (ot.isPendiente && vehicle != null)
                                      OutlinedButton(
                                        onPressed: () async {
                                          await ref
                                              .read(mantenimientoRepositoryProvider)
                                              .transicionarEstadoOt(
                                                ot: ot,
                                                vehicle: vehicle,
                                                nuevoEstado: EstadoOrdenTrabajo.enTaller,
                                                adminUid: user!.uid,
                                                adminNombre: user.nombre,
                                              );
                                          await _loadOnce(idEmpresa, force: true);
                                        },
                                        child: const Text('Ingresar a Taller'),
                                      ),
                                    if (!ot.isCerrada && vehicle != null)
                                      ElevatedButton(
                                        onPressed: () => _closeWorkOrder(ot, vehicle),
                                        child: const Text('Cerrar OT'),
                                      ),
                                    if (ot.costoTotal > 0 && !ot.isPagado)
                                      OutlinedButton.icon(
                                        key: Key('ot_pay_btn_${ot.id}'),
                                        onPressed: () => _payWorkOrder(ot),
                                        icon: const Icon(Icons.payments_outlined, size: 15),
                                        label: const Text('Registrar Pago'),
                                      )
                                    else if (ot.isPagado)
                                      PaymentRowSummaryBadge(
                                        payment: ot.payment,
                                        alignment: CrossAxisAlignment.start,
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }

  Widget _pill(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(label, style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.w800)),
    );
  }
}

/// Tab 3 de Mantenimiento 2.0: KPIs `$/km` + `% Preventivo vs. Correctivo` en memoria (`$0`) y Neumáticos por Eje.
class MantenimientoKpisNeumaticosTab extends ConsumerStatefulWidget {
  const MantenimientoKpisNeumaticosTab({super.key});

  @override
  ConsumerState<MantenimientoKpisNeumaticosTab> createState() =>
      _MantenimientoKpisNeumaticosTabState();
}

class _MantenimientoKpisNeumaticosTabState extends ConsumerState<MantenimientoKpisNeumaticosTab> {
  bool _loading = false;
  String? _loadedEmp;
  List<MantenimientoModel> _mantenimientos = const [];

  Future<void> _ensureLoaded(String idEmpresa) async {
    final emp = idEmpresa.trim();
    if (emp.isEmpty || _loadedEmp == emp || _loading) return;
    setState(() => _loading = true);
    try {
      final store = ref.read(adminSessionStoreProvider);
      final cached = store.getCachedMantenimientos();
      final list = cached ??
          await ref.read(mantenimientoRepositoryProvider).fetchMantenimientos(idEmpresa: emp);
      if (cached == null) store.cacheMantenimientos(list);
      if (!mounted) return;
      setState(() {
        _mantenimientos = list;
        _loadedEmp = emp;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final user = ref.watch(currentUserProfileProvider).value;
    final idEmpresa = (user?.idEmpresa ?? '').trim();
    final vehicles = ref.watch(adminVehiclesProvider).value ?? const <VehicleModel>[];
    final sessionTrips = ref.read(adminSessionStoreProvider).cachedSessionTrips;
    final isNarrow = MediaQuery.sizeOf(context).width < 900;

    if (idEmpresa.isNotEmpty && _loadedEmp != idEmpresa && !_loading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _ensureLoaded(idEmpresa);
      });
    }

    final kpi = MantenimientoEngineService.computeKpis(
      idEmpresa: idEmpresa,
      vehicles: vehicles,
      mantenimientos: _mantenimientos,
      trips: sessionTrips,
    );

    final cards = [
      _kpiCard(
        context,
        'Costo Mantenimiento',
        NumberUtils.formatClp(kpi.costoTotalFlota),
        '${kpi.totalIntervenciones} intervención(es)',
        p.accentText,
      ),
      _kpiCard(
        context,
        'Costo Promedio \$/km',
        kpi.kmTotalesFlota > 0
            ? '${NumberUtils.formatClp(kpi.costoPromedioPorKm)}/km'
            : 'Sin km',
        '${kpi.kmTotalesFlota.round()} km en sesión',
        p.infoText,
      ),
      _kpiCard(
        context,
        'Preventivo vs Correctivo',
        '${kpi.pctPreventivo.toStringAsFixed(0)}% / ${kpi.pctCorrectivo.toStringAsFixed(0)}%',
        'Prev: ${kpi.preventivasCount} · Corr: ${kpi.correctivasCount}',
        kpi.pctPreventivo >= 60 ? p.successText : Colors.amber,
      ),
      _kpiCard(
        context,
        'OTs Abiertas / En Taller',
        '${kpi.otsAbiertasCount} / ${kpi.unidadesEnTallerCount}',
        'Unidades inmovilizadas',
        kpi.unidadesEnTallerCount > 0 ? Colors.orangeAccent : p.successText,
      ),
    ];

    return ListView(
      key: const Key('mantenimiento_kpis_tab'),
      padding: EdgeInsets.symmetric(horizontal: isNarrow ? 16 : 40, vertical: 16),
      children: [
        LayoutBuilder(
          builder: (ctx, c) {
            final cols = c.maxWidth < 900 ? 2 : 4;
            const gap = 10.0;
            final w = ((c.maxWidth - gap * (cols - 1)) / cols).clamp(130.0, 500.0);
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: cards.map((card) => SizedBox(width: w, child: card)).toList(),
            );
          },
        ),
        const SizedBox(height: 18),
        Text(
          'Desglose \$/km y Control de Neumáticos por Unidad',
          style: TextStyle(color: p.textPrimary, fontSize: 15, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 10),
        ...vehicles.map((v) {
          final uKpi = kpi.porUnidad.where((u) => u.vehicleDocId == v.id).firstOrNull;
          final tires = MantenimientoEngineService.readTires(v);
          return Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: p.bgSurface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: p.borderSubtle),
            ),
            child: Wrap(
              spacing: 12,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${v.patente} · ${v.isSemirremolque ? 'RAMPLA' : 'TRACTO'}',
                      style: TextStyle(color: p.textPrimary, fontWeight: FontWeight.w800),
                    ),
                    Text(
                      'Costo: ${NumberUtils.formatClp(uKpi?.costoTotal ?? 0)} · '
                      '${(uKpi?.kmOperados ?? 0) > 0 ? '${NumberUtils.formatClp(uKpi!.costoPorKm)}/km' : '0 km'} · '
                      'Neumáticos registrados: ${tires.length}',
                      style: TextStyle(color: p.textSecondary, fontSize: 12),
                    ),
                  ],
                ),
                OutlinedButton.icon(
                  onPressed: () => showTireAxleDialog(context, ref, vehicle: v),
                  icon: const Icon(Icons.tire_repair_outlined, size: 15),
                  label: const Text('Gestionar Neumáticos', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
          );
        }),
      ],
    );
  }

  Widget _kpiCard(
    BuildContext context,
    String title,
    String value,
    String subtitle,
    Color accent,
  ) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.bgSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(color: p.textSecondary, fontSize: 11.5, fontWeight: FontWeight.w600),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: TextStyle(color: accent, fontSize: 18, fontWeight: FontWeight.w900),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: TextStyle(color: p.textMuted, fontSize: 11),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}
