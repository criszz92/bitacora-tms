import 'package:flutter/material.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:bitacora/features/admin/domain/services/antifraud_guard_service.dart';
import 'package:bitacora/features/admin/domain/services/fleet_quota_service.dart';
import 'package:bitacora/features/admin/presentation/providers/admin_provider.dart';

import 'package:bitacora/features/auth/presentation/providers/auth_provider.dart';

import 'package:bitacora/features/trips/domain/models/vehicle_model.dart';
import 'package:bitacora/features/trips/domain/models/vehicle_spec_catalog.dart';
import 'package:bitacora/features/trips/presentation/widgets/axle_schematic_widget.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/core/utils/number_utils.dart';
import 'admin_responsive_header.dart';

/// Valida que una patente contenga únicamente caracteres seguros (`A-Z`, `0-9`, `-`)
/// sin separadores de ruta (`/`) antes de formar IDs de documento `${idEmpresa}_$pat` (`SEC-033`).
bool isValidVehiclePlateId(String raw) {
  final normalized = raw.trim().toUpperCase();
  if (normalized.isEmpty) return false;
  return RegExp(r'^[A-Z0-9-]+$').hasMatch(normalized);
}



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

  @override
  Widget build(BuildContext context) {
    final vehiclesAsync = ref.watch(adminVehiclesProvider);
    final user = ref.watch(currentUserProfileProvider).value;
    final company = ref.watch(currentCompanyProvider).value;
    final allVehicles = vehiclesAsync.value ?? const <VehicleModel>[];
    final tractocamiones = allVehicles.where((v) => v.isTractocamion).toList();
    final semirremolques = allVehicles.where((v) => v.isSemirremolque).toList();
    final quota = FleetQuotaService.evaluate(
      company: company,
      vehicles: allVehicles,
    );
    final isSuperAdmin = user?.isSuperAdmin ?? false;

    return Padding(
      padding: EdgeInsets.all(MediaQuery.sizeOf(context).width < 1100 ? 20 : 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AdminResponsiveHeader(
            title: Column(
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
            actions: [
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
                    : () {
                        if (quota.isSemirremolqueAtLimit && !isSuperAdmin) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                'Tope de semirremolques alcanzado (${quota.activeSemirremolquesCount}/${quota.maxSemirremolques}). '
                                'Marca una rampla como Fuera de Servicio o solicita ampliar tu plan.',
                              ),
                              backgroundColor: context.palette.dangerText,
                            ),
                          );
                          return;
                        }
                        _showSemirremolqueDialog(
                          context,
                          ref,
                          user.idEmpresa,
                          tractocamiones,
                          isSuperAdmin: isSuperAdmin,
                          adminUid: user.uid,
                          adminNombre: user.nombre,
                        );
                      },
                icon: Icon(
                  (quota.isSemirremolqueAtLimit && !isSuperAdmin)
                      ? Icons.lock_outline
                      : Icons.rv_hookup_outlined,
                  size: 18,
                ),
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
                onPressed: user == null
                    ? null
                    : () {
                        if (quota.isAtLimit && !isSuperAdmin) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                'Cupo contratado alcanzado (${quota.occupiedMotorizedSlots}/${quota.maxCamiones} vehículos motorizados). '
                                'Las unidades con actividad en el mes mantienen su cupo hasta el 1° del mes siguiente.',
                              ),
                              backgroundColor: context.palette.dangerText,
                            ),
                          );
                          return;
                        }
                        _showAddDialog(
                          context,
                          ref,
                          user.idEmpresa,
                          isSuperAdmin: isSuperAdmin,
                          adminUid: user.uid,
                          adminNombre: user.nombre,
                        );
                      },
                icon: Icon(
                  (quota.isAtLimit && !isSuperAdmin)
                      ? Icons.lock_outline
                      : Icons.local_shipping_outlined,
                  size: 18,
                ),
                label: Text(
                  (quota.isAtLimit && !isSuperAdmin)
                      ? 'Cupo Completo'
                      : '+ Agregar Vehículo',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          if (quota.hasLimit || quota.hasSemirremolqueLimit) ...[
            const SizedBox(height: 16),
            _buildQuotaBanner(context, quota),
          ],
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
        childAspectRatio: 1.02,
        crossAxisSpacing: 16,
        mainAxisSpacing: 16,
      ),
      itemCount: vehicles.length,
      itemBuilder: (ctx, i) => _buildVehicleCard(context, ref, vehicles[i], allVehicles),
    );
  }

  Widget _buildQuotaBanner(BuildContext context, FleetQuotaStatus quota) {
    final anyAtLimit = quota.isAtLimit || quota.isSemirremolqueAtLimit;
    final color = anyAtLimit
        ? context.palette.dangerText
        : context.palette.accentText;
    final bg = anyAtLimit
        ? context.palette.dangerSoft
        : context.palette.accentSoft;
    final border = anyAtLimit
        ? context.palette.dangerText.withValues(alpha: 0.45)
        : context.palette.accent.withValues(alpha: 0.4);
    final lockedNote = quota.lockedQuotaInactiveCount > 0
        ? ' (${quota.lockedQuotaInactiveCount} con bloqueo mensual)'
        : '';
    final semiPart = quota.hasSemirremolqueLimit
        ? ' · Semirremolques: ${quota.activeSemirremolquesCount}/${quota.maxSemirremolques}'
        : '';
    final label = quota.isAtLimit
        ? 'Cupo contratado completo: ${quota.occupiedMotorizedSlots}/${quota.maxCamiones} camiones activos$lockedNote. '
            'Las ramplas no consumen cupo motorizado$semiPart.'
        : (quota.hasLimit
            ? 'Cupo contratado: ${quota.occupiedMotorizedSlots}/${quota.maxCamiones} camiones activos$lockedNote '
                '(${quota.remainingSlots} disponibles)$semiPart.'
            : 'Semirremolques activos: ${quota.activeSemirremolquesCount}/${quota.maxSemirremolques}.');

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: border),
      ),
      child: Row(
        children: [
          Icon(
            anyAtLimit ? Icons.lock_outline : Icons.local_shipping_outlined,
            size: 18,
            color: color,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: color,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _toggleEstadoOperativo(WidgetRef ref, VehicleModel v) async {
    final user = ref.read(currentUserProfileProvider).value;
    final nextEstado = v.estadoOperativo == 'disponible' ? 'en_taller' : 'disponible';
    try {
      await ref.read(adminRepositoryProvider).updateVehicle(
            v.copyWith(estadoOperativo: nextEstado),
            isSuperAdmin: user?.isSuperAdmin ?? false,
            adminUid: user?.uid,
            adminNombre: user?.nombre,
          );
    } on FleetQuotaExceededException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.message),
          backgroundColor: context.palette.dangerText,
        ),
      );
    } on AntiFraudViolationException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.message),
          backgroundColor: context.palette.dangerText,
        ),
      );
    }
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
                    onPressed: () {
                      final currentUser = ref.read(currentUserProfileProvider).value;
                      final isSuper = currentUser?.isSuperAdmin ?? false;
                      if (v.isSemirremolque) {
                        _showSemirremolqueDialog(
                          context,
                          ref,
                          v.idEmpresa,
                          tractocamiones,
                          ramplaAEditar: v,
                          isSuperAdmin: isSuper,
                          adminUid: currentUser?.uid,
                          adminNombre: currentUser?.nombre,
                        );
                      } else {
                        _showAddDialog(
                          context,
                          ref,
                          v.idEmpresa,
                          vehiculoAEditar: v,
                          isSuperAdmin: isSuper,
                          adminUid: currentUser?.uid,
                          adminNombre: currentUser?.nombre,
                        );
                      }
                    },
                  ),
                  Builder(
                    builder: (btnCtx) {
                      final isSuper = ref.read(currentUserProfileProvider).value?.isSuperAdmin ?? false;
                      final deleteBlocked = v.tieneHistorialOperativo && !isSuper;
                      return IconButton(
                        icon: Icon(
                          deleteBlocked ? Icons.lock_outline : Icons.delete_outline,
                          color: deleteBlocked
                              ? context.palette.textMuted
                              : context.palette.dangerText,
                          size: 19,
                        ),
                        tooltip: deleteBlocked
                            ? 'Bloqueado: unidad con historial operativo (solo Fuera de Servicio o SUPER_ADMIN)'
                            : 'Eliminar',
                        onPressed: () => _confirmDelete(context, ref, v),
                      );
                    },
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
                if (v.tieneEquipoAuxiliar) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Icon(Icons.ac_unit, size: 14, color: context.palette.infoText),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Aux: ${v.tipoEquipoAuxiliar ?? v.identificadorAuxiliar ?? 'Genset / Frío'} (${v.capacidadEstanqueAuxiliar?.toStringAsFixed(0) ?? '200'} L · ${v.consumoHoraAuxiliar.toStringAsFixed(1)} L/h)',
                          style: TextStyle(color: context.palette.infoText, fontSize: 11.5, fontWeight: FontWeight.w600),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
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
              Builder(
                builder: (context) {
                  final specBadges = VehicleSpecCatalog.buildVehicleSpecBadges(v);
                  if (specBadges.isEmpty) return const SizedBox.shrink();
                  return Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Wrap(
                      spacing: 5,
                      runSpacing: 4,
                      children: specBadges
                          .map(
                            (b) => Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                              decoration: BoxDecoration(
                                color: context.palette.bgSurfaceElevated,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: context.palette.borderSubtle),
                              ),
                              child: Text(
                                b,
                                style: TextStyle(
                                  color: context.palette.textSecondary,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  );
                },
              ),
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
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  'Tocar para cambiar estado',
                  textAlign: TextAlign.end,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: context.palette.textMuted, fontSize: 10),
                ),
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
    bool isSuperAdmin = false,
    String? adminUid,
    String? adminNombre,
  }) async {
    final formKey = GlobalKey<FormState>();
    final existingSpecs = ramplaAEditar?.especificacionesTecnicas ?? const <String, dynamic>{};

    final patenteCtrl = TextEditingController(text: ramplaAEditar?.patente ?? '');
    bool patenteExtranjera = ramplaAEditar?.patenteExtranjera ?? false;
    final bool identityLocked =
        ramplaAEditar != null && !isSuperAdmin && ramplaAEditar.isIdentityLockedForAdmin();
    final anioCtrl = TextEditingController(text: ramplaAEditar?.anio?.toString() ?? '');
    final ejesCtrl = TextEditingController(text: ramplaAEditar?.cantidadEjes?.toString() ?? '');
    final capTonCtrl = TextEditingController(text: ramplaAEditar?.capacidadCargaTon?.toString() ?? '');
    final taraCtrl = TextEditingController(text: ramplaAEditar?.taraKg?.toStringAsFixed(0) ?? '');
    String? selectedSuspension = VehicleSpecCatalog.tiposSuspension.contains(ramplaAEditar?.tipoSuspension)
        ? ramplaAEditar!.tipoSuspension
        : null;
    final normalizedExistingMop = VehicleSpecCatalog.normalizeMopTrailerCode(
      existingSpecs['configuracionEjesMop']?.toString(),
    );
    String? selectedEjesMop = VehicleSpecCatalog.configuracionesEjesMop
            .containsKey(normalizedExistingMop)
        ? normalizedExistingMop
        : null;
    bool separacionEjesMayor240m = existingSpecs['separacionEjesMayor240m'] == true ||
        ((existingSpecs['separacionEjesM'] as num?)?.toDouble() ?? 0.0) > 2.40;
    bool habilitadoPeligrosas = ramplaAEditar?.habilitadoCargasPeligrosas ?? false;
    final clasePeligrosaCtrl = TextEditingController(text: ramplaAEditar?.claseCargaPeligrosa ?? '');

    String selectedSubtipo = VehicleSpecCatalog.normalizeRamplaSubtype(ramplaAEditar?.subtipoRampla);
    String selectedEstado = ramplaAEditar?.estadoOperativo ?? 'disponible';
    String? selectedTracto = ramplaAEditar?.tractoVinculadoPatente;
    if (selectedTracto != null && !tractocamiones.any((t) => t.patente == selectedTracto)) {
      selectedTracto = null;
    }

    // Específicos por subtipo de rampla
    final selectedContCaps = VehicleSpecCatalog.getContainerConfigs(existingSpecs).toSet();
    String enganchePortacont = VehicleSpecCatalog.enganchesPortacontenedor.contains(existingSpecs['tipoEnganche'])
        ? existingSpecs['tipoEnganche'].toString()
        : VehicleSpecCatalog.enganchesPortacontenedor.first;
    bool extensible = existingSpecs['extensible'] == true;
    bool soporteGenset = existingSpecs['soporteReeferGenset'] == true;
    bool ejeRetractil = existingSpecs['ejeRetractil'] == true;

    String tipoPiso = VehicleSpecCatalog.tiposPisoPlana.contains(existingSpecs['tipoPiso'])
        ? existingSpecs['tipoPiso'].toString()
        : VehicleSpecCatalog.tiposPisoPlana.first;
    String barandas = VehicleSpecCatalog.tiposBarandaPlana.contains(existingSpecs['barandas'])
        ? existingSpecs['barandas'].toString()
        : VehicleSpecCatalog.tiposBarandaPlana.first;
    final largoCtrl = TextEditingController(text: existingSpecs['largoM']?.toString() ?? '');
    bool pinasTwistLocks = existingSpecs['pinasTwistLocks'] == true;
    bool siderEncarpado = existingSpecs['siderEncarpado'] == true;
    final cargasPlanaSel = ((existingSpecs['cargasPermitidas'] as List?) ?? const [])
        .map((e) => e.toString())
        .where((e) => VehicleSpecCatalog.cargasPlana.contains(e))
        .toSet();

    final palletsCtrl = TextEditingController(text: existingSpecs['capacidadPallets']?.toString() ?? '');
    final m3Ctrl = TextEditingController(text: existingSpecs['capacidadM3']?.toString() ?? '');
    String tipoPuerta = VehicleSpecCatalog.tiposPuertaFurgon.contains(existingSpecs['tipoPuerta'])
        ? existingSpecs['tipoPuerta'].toString()
        : VehicleSpecCatalog.tiposPuertaFurgon.first;
    bool rampaHidraulica = existingSpecs['rampaHidraulica'] == true;

    final tempMinCtrl = TextEditingController(text: existingSpecs['tempMinC']?.toString() ?? '');
    final tempMaxCtrl = TextEditingController(text: existingSpecs['tempMaxC']?.toString() ?? '');
    bool equipoFrioPropio = existingSpecs['equipoFrioPropio'] == true;
    bool biTemperatura = existingSpecs['biTemperatura'] == true;

    // Equipo auxiliar (Genset / Frío) en semirremolque
    final auxIdCtrl = TextEditingController(text: ramplaAEditar?.identificadorAuxiliar ?? '');
    final auxCapCtrl = TextEditingController(
      text: (ramplaAEditar?.capacidadEstanqueAuxiliar ?? 200.0).toStringAsFixed(0),
    );
    final auxConsumoCtrl = TextEditingController(
      text: (ramplaAEditar?.consumoHoraAuxiliar ?? 2.5).toString(),
    );
    final auxHorometroCtrl = TextEditingController(
      text: ramplaAEditar?.horometroActualAuxiliar?.toStringAsFixed(1) ?? '',
    );
    final auxUltHorometroCtrl = TextEditingController(
      text: ramplaAEditar?.ultimoLlenadoHorometroAux?.toStringAsFixed(1) ?? '',
    );

    String tipoDescargaTolva = VehicleSpecCatalog.tiposDescargaTolva.contains(existingSpecs['tipoDescarga'])
        ? existingSpecs['tipoDescarga'].toString()
        : VehicleSpecCatalog.tiposDescargaTolva.first;
    String materialTolva = VehicleSpecCatalog.materialesTolva.contains(existingSpecs['material'])
        ? existingSpecs['material'].toString()
        : VehicleSpecCatalog.materialesTolva.first;
    String carpaTolva = VehicleSpecCatalog.carpasTolva.contains(existingSpecs['carpa'])
        ? existingSpecs['carpa'].toString()
        : VehicleSpecCatalog.carpasTolva.first;
    final cargasTolvaSel = ((existingSpecs['cargasPermitidas'] as List?) ?? const [])
        .map((e) => e.toString())
        .where((e) => VehicleSpecCatalog.cargasTolva.contains(e))
        .toSet();

    final litrosEstanqueCtrl = TextEditingController(text: existingSpecs['capacidadLitros']?.toString() ?? '');
    final compartimentosCtrl = TextEditingController(text: existingSpecs['compartimentos']?.toString() ?? '');
    String tipoCargaEstanque = VehicleSpecCatalog.tiposCargaEstanque.contains(existingSpecs['tipoCarga'])
        ? existingSpecs['tipoCarga'].toString()
        : VehicleSpecCatalog.tiposCargaEstanque.first;
    String sistemaDescargaEstanque =
        VehicleSpecCatalog.sistemasDescargaEstanque.contains(existingSpecs['sistemaDescarga'])
            ? existingSpecs['sistemaDescarga'].toString()
            : VehicleSpecCatalog.sistemasDescargaEstanque.first;

    String configCamaBaja = VehicleSpecCatalog.configuracionesCamaBaja.contains(existingSpecs['configuracionCamaBaja'])
        ? existingSpecs['configuracionCamaBaja'].toString()
        : VehicleSpecCatalog.configuracionesCamaBaja.first;
    final largoCamaCtrl = TextEditingController(text: existingSpecs['largoCamaM']?.toString() ?? '');
    final anchoCamaCtrl = TextEditingController(text: existingSpecs['anchoM']?.toString() ?? '');
    bool ejeDireccionable = existingSpecs['ejeDireccionable'] == true;

    final atrilesCtrl = TextEditingController(text: existingSpecs['cantidadAtriles']?.toString() ?? '');
    String largoTroza = VehicleSpecCatalog.largosTrozaForestal.contains(existingSpecs['largoTroza'])
        ? existingSpecs['largoTroza'].toString()
        : VehicleSpecCatalog.largosTrozaForestal.first;
    bool gruaAutocargable = existingSpecs['gruaAutocargable'] == true;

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
            width: adminResponsiveDialogWidth(ctx, 520),
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: _dialogField(
                            patenteCtrl,
                            'Patente Semirremolque *',
                            TextCapitalization.characters,
                            true,
                            readOnly: identityLocked,
                            helperText: identityLocked
                                ? 'Bloqueada por historial o >24h (solo SUPER_ADMIN)'
                                : null,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _compactDropdown<String>(
                            ctx,
                            label: 'Subtipo de Rampla',
                            value: selectedSubtipo,
                            items: VehicleSpecCatalog.subtiposRampla
                                .map((s) => DropdownMenuItem(value: s, child: Text(s, overflow: TextOverflow.ellipsis)))
                                .toList(),
                            onChanged: (v) {
                              if (v != null) setDialogState(() => selectedSubtipo = v);
                            },
                          ),
                        ),
                      ],
                    ),
                    if (!identityLocked)
                      _compactSwitch(
                        ctx,
                        'Patente extranjera (fuera de formato chileno de 6 caracteres)',
                        patenteExtranjera,
                        (v) => setDialogState(() => patenteExtranjera = v),
                      ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: _dialogField(anioCtrl, 'Año', TextCapitalization.none, false, inputType: TextInputType.number),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _compactDropdown<String>(
                            ctx,
                            label: 'Estado Operativo',
                            value: selectedEstado,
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
                    const SizedBox(height: 10),
                    _compactDropdown<String?>(
                      ctx,
                      label: 'Tractocamión Vinculado (opcional)',
                      value: selectedTracto,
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
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(9),
                        decoration: BoxDecoration(
                          color: ctx.palette.infoSoft,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: ctx.palette.infoText.withValues(alpha: 0.35)),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.info_outline, size: 15, color: ctx.palette.infoText),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Quedará disponible como Pool / Relevos (sin vinculación fija)',
                                style: TextStyle(color: ctx.palette.infoText, fontSize: 11.5),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    _sectionLabel(ctx, 'FICHA TÉCNICA TRANSVERSAL'),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: _dialogField(ejesCtrl, 'Ejes', TextCapitalization.none, false, inputType: TextInputType.number),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _dialogField(capTonCtrl, 'Capacidad (Ton)', TextCapitalization.none, false,
                              inputType: const TextInputType.numberWithOptions(decimal: true)),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _dialogField(taraCtrl, 'Tara (Kg)', TextCapitalization.none, false, inputType: TextInputType.number),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    _compactDropdown<String?>(
                      ctx,
                      label: 'Tipo de Suspensión',
                      value: selectedSuspension,
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('No especificada')),
                        ...VehicleSpecCatalog.tiposSuspension
                            .map((s) => DropdownMenuItem<String?>(value: s, child: Text(s))),
                      ],
                      onChanged: (v) => setDialogState(() => selectedSuspension = v),
                    ),
                    const SizedBox(height: 10),
                    _compactDropdown<String?>(
                      ctx,
                      label: 'Configuración de Ejes (MOP)',
                      value: selectedEjesMop,
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('Sin definir')),
                        ...VehicleSpecCatalog.configuracionesEjesMop.entries.map(
                          (e) => DropdownMenuItem<String?>(
                            value: e.key,
                            child: Row(
                              children: [
                                TrailerAxleSchematic(mopCode: e.key, compact: true),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(e.value, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                      onChanged: (v) => setDialogState(() {
                        selectedEjesMop = v;
                        final syncedAxles = VehicleSpecCatalog.axlesForMopTrailer(v);
                        if (syncedAxles != null) {
                          ejesCtrl.text = syncedAxles.toString();
                        }
                      }),
                    ),
                    if (selectedEjesMop != null) ...[
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: ctx.palette.bgSurfaceElevated,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: ctx.palette.borderSubtle),
                        ),
                        child: Row(
                          children: [
                            TrailerAxleSchematic(mopCode: selectedEjesMop, compact: false),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Guía Visual MOP · $selectedEjesMop',
                                    style: TextStyle(
                                      color: ctx.palette.textPrimary,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    VehicleSpecCatalog.configuracionesEjesMop[selectedEjesMop] ?? '',
                                    style: TextStyle(color: ctx.palette.textSecondary, fontSize: 11),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Doble barra = Rodado doble · Perno rey a la izq.',
                                    style: TextStyle(color: ctx.palette.textMuted, fontSize: 10),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (selectedEjesMop == 'RD_2RD' || selectedEjesMop == 'RD_RD') ...[
                        const SizedBox(height: 6),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: Text(
                            'Separación entre ejes > 2,40 m acreditada (D.S. 158)',
                            style: TextStyle(
                              color: ctx.palette.textPrimary,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: Text(
                            selectedEjesMop == 'RD_2RD'
                                ? 'Obligatorio para tope 29 t (11+18 t); sin acreditar aplica tope conservador 25 t.'
                                : 'Requerido para 22 t (11+11 t); sin acreditar aplica tope conservador 18 t.',
                            style: TextStyle(color: ctx.palette.textSecondary, fontSize: 10.5),
                          ),
                          value: separacionEjesMayor240m,
                          activeThumbColor: ctx.palette.accent,
                          onChanged: (v) => setDialogState(() => separacionEjesMayor240m = v),
                        ),
                      ],
                    ],
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: Text('Habilitado Cargas Peligrosas',
                          style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13, fontWeight: FontWeight.w600)),
                      value: habilitadoPeligrosas,
                      activeThumbColor: ctx.palette.accent,
                      onChanged: (v) => setDialogState(() => habilitadoPeligrosas = v),
                    ),
                    if (habilitadoPeligrosas) ...[
                      _dialogField(clasePeligrosaCtrl, 'Clase / Permiso (Ej: Clase 3 - Inflamables)',
                          TextCapitalization.sentences, false),
                      const SizedBox(height: 8),
                    ],
                    const SizedBox(height: 10),
                    _sectionLabel(ctx, 'ESPECIFICACIONES: ${selectedSubtipo.toUpperCase()}'),
                    const SizedBox(height: 8),
                    if (selectedSubtipo == 'Portacontenedor') ...[
                      Text('Capacidades de Contenedor', style: TextStyle(color: ctx.palette.textSecondary, fontSize: 12)),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: VehicleSpecCatalog.configuracionesContenedor.map((c) {
                          final sel = selectedContCaps.contains(c);
                          return FilterChip(
                            label: Text(c, style: const TextStyle(fontSize: 11.5)),
                            selected: sel,
                            selectedColor: ctx.palette.accentSoft,
                            onSelected: (v) => setDialogState(() {
                              if (v) {
                                selectedContCaps.add(c);
                              } else {
                                selectedContCaps.remove(c);
                              }
                            }),
                          );
                        }).toList(),
                      ),
                      if (selectedContCaps.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        ContainerLoadSchematic(configurations: selectedContCaps.toList()),
                      ],
                      const SizedBox(height: 10),
                      _compactDropdown<String>(
                        ctx,
                        label: 'Tipo de Enganche',
                        value: enganchePortacont,
                        items: VehicleSpecCatalog.enganchesPortacontenedor
                            .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                            .toList(),
                        onChanged: (v) => setDialogState(() => enganchePortacont = v!),
                      ),
                      _compactSwitch(ctx, 'Extensible', extensible, (v) => setDialogState(() => extensible = v)),
                      _compactSwitch(ctx, 'Soporte Reefer / Genset', soporteGenset,
                          (v) => setDialogState(() => soporteGenset = v)),
                      if (soporteGenset) ...[
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: ctx.palette.bgSurfaceElevated,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: ctx.palette.infoText.withValues(alpha: 0.35)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(Icons.ac_unit, size: 15, color: ctx.palette.infoText),
                                  const SizedBox(width: 6),
                                  Text(
                                    'Equipo Auxiliar · Genset / Portacontenedor',
                                    style: TextStyle(color: ctx.palette.infoText, fontSize: 11.5, fontWeight: FontWeight.w700),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              _dialogField(auxIdCtrl, 'Código / N° Serie Genset', TextCapitalization.characters, false),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: _dialogField(auxCapCtrl, 'Estanque Aux (Lts)', TextCapitalization.none, false,
                                        inputType: TextInputType.number),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: _dialogField(auxConsumoCtrl, 'Consumo (L/h)', TextCapitalization.none, false,
                                        inputType: const TextInputType.numberWithOptions(decimal: true)),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: _dialogField(auxHorometroCtrl, 'Horómetro Actual (h)', TextCapitalization.none, false,
                                        inputType: const TextInputType.numberWithOptions(decimal: true)),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: _dialogField(auxUltHorometroCtrl, 'Horómetro Últ. Llenado', TextCapitalization.none, false,
                                        inputType: const TextInputType.numberWithOptions(decimal: true)),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                      _compactSwitch(ctx, 'Eje Retráctil', ejeRetractil, (v) => setDialogState(() => ejeRetractil = v)),
                    ] else if (selectedSubtipo == 'Plana / Abierta') ...[
                      Row(
                        children: [
                          Expanded(
                            child: _compactDropdown<String>(
                              ctx,
                              label: 'Tipo de Piso',
                              value: tipoPiso,
                              items: VehicleSpecCatalog.tiposPisoPlana
                                  .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                                  .toList(),
                              onChanged: (v) => setDialogState(() => tipoPiso = v!),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _compactDropdown<String>(
                              ctx,
                              label: 'Barandas',
                              value: barandas,
                              items: VehicleSpecCatalog.tiposBarandaPlana
                                  .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                                  .toList(),
                              onChanged: (v) => setDialogState(() => barandas = v!),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      _dialogField(largoCtrl, 'Largo útil (m)', TextCapitalization.none, false,
                          inputType: const TextInputType.numberWithOptions(decimal: true)),
                      _compactSwitch(ctx, 'Piñas / Twist-locks', pinasTwistLocks,
                          (v) => setDialogState(() => pinasTwistLocks = v)),
                      _compactSwitch(ctx, 'Sider / Encarpado', siderEncarpado,
                          (v) => setDialogState(() => siderEncarpado = v)),
                      const SizedBox(height: 6),
                      Text('Cargas Permitidas', style: TextStyle(color: ctx.palette.textSecondary, fontSize: 12)),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: VehicleSpecCatalog.cargasPlana.map((c) {
                          final sel = cargasPlanaSel.contains(c);
                          return FilterChip(
                            label: Text(c, style: const TextStyle(fontSize: 11.5)),
                            selected: sel,
                            selectedColor: ctx.palette.accentSoft,
                            onSelected: (v) => setDialogState(() {
                              if (v) {
                                cargasPlanaSel.add(c);
                              } else {
                                cargasPlanaSel.remove(c);
                              }
                            }),
                          );
                        }).toList(),
                      ),
                      if (pinasTwistLocks || cargasPlanaSel.contains('Contenedores')) ...[
                        const SizedBox(height: 12),
                        Text(
                          'Configuraciones de Contenedor (Plana con Piñas)',
                          style: TextStyle(
                            color: ctx.palette.accentText,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: VehicleSpecCatalog.configuracionesContenedor.map((c) {
                            final sel = selectedContCaps.contains(c);
                            return FilterChip(
                              label: Text(c, style: const TextStyle(fontSize: 11.5)),
                              selected: sel,
                              selectedColor: ctx.palette.accentSoft,
                              onSelected: (v) => setDialogState(() {
                                if (v) {
                                  selectedContCaps.add(c);
                                } else {
                                  selectedContCaps.remove(c);
                                }
                              }),
                            );
                          }).toList(),
                        ),
                        if (selectedContCaps.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          ContainerLoadSchematic(configurations: selectedContCaps.toList()),
                        ],
                      ],
                    ] else if (selectedSubtipo == VehicleSpecCatalog.subtipoRamplaFurgon) ...[
                      Row(
                        children: [
                          Expanded(
                              child: _dialogField(palletsCtrl, 'Pallets', TextCapitalization.none, false,
                                  inputType: TextInputType.number)),
                          const SizedBox(width: 8),
                          Expanded(
                              child: _dialogField(m3Ctrl, 'Volumen (m³)', TextCapitalization.none, false,
                                  inputType: const TextInputType.numberWithOptions(decimal: true))),
                          const SizedBox(width: 8),
                          Expanded(
                              child: _dialogField(largoCtrl, 'Largo (m)', TextCapitalization.none, false,
                                  inputType: const TextInputType.numberWithOptions(decimal: true))),
                        ],
                      ),
                      const SizedBox(height: 10),
                      _compactDropdown<String>(
                        ctx,
                        label: 'Tipo de Puerta',
                        value: tipoPuerta,
                        items: VehicleSpecCatalog.tiposPuertaFurgon
                            .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                            .toList(),
                        onChanged: (v) => setDialogState(() => tipoPuerta = v!),
                      ),
                      _compactSwitch(ctx, 'Rampa Hidráulica', rampaHidraulica,
                          (v) => setDialogState(() => rampaHidraulica = v)),
                    ] else if (selectedSubtipo == 'Frigorífico / Reefer') ...[
                      Row(
                        children: [
                          Expanded(
                              child: _dialogField(palletsCtrl, 'Pallets', TextCapitalization.none, false,
                                  inputType: TextInputType.number)),
                          const SizedBox(width: 8),
                          Expanded(
                              child: _dialogField(m3Ctrl, 'Volumen (m³)', TextCapitalization.none, false,
                                  inputType: const TextInputType.numberWithOptions(decimal: true))),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                              child: _dialogField(tempMinCtrl, 'Temp. Mín (°C)', TextCapitalization.none, false,
                                  inputType: const TextInputType.numberWithOptions(decimal: true, signed: true))),
                          const SizedBox(width: 8),
                          Expanded(
                              child: _dialogField(tempMaxCtrl, 'Temp. Máx (°C)', TextCapitalization.none, false,
                                  inputType: const TextInputType.numberWithOptions(decimal: true, signed: true))),
                        ],
                      ),
                      _compactSwitch(ctx, 'Equipo Frío Propio', equipoFrioPropio,
                          (v) => setDialogState(() => equipoFrioPropio = v)),
                      if (equipoFrioPropio) ...[
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: ctx.palette.bgSurfaceElevated,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: ctx.palette.infoText.withValues(alpha: 0.35)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(Icons.ac_unit, size: 15, color: ctx.palette.infoText),
                                  const SizedBox(width: 6),
                                  Text(
                                    'Equipo Auxiliar · Equipo Frío / Reefer',
                                    style: TextStyle(color: ctx.palette.infoText, fontSize: 11.5, fontWeight: FontWeight.w700),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              _dialogField(auxIdCtrl, 'Código / N° Serie Equipo Frío', TextCapitalization.characters, false),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: _dialogField(auxCapCtrl, 'Estanque Aux (Lts)', TextCapitalization.none, false,
                                        inputType: TextInputType.number),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: _dialogField(auxConsumoCtrl, 'Consumo (L/h)', TextCapitalization.none, false,
                                        inputType: const TextInputType.numberWithOptions(decimal: true)),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: _dialogField(auxHorometroCtrl, 'Horómetro Actual (h)', TextCapitalization.none, false,
                                        inputType: const TextInputType.numberWithOptions(decimal: true)),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: _dialogField(auxUltHorometroCtrl, 'Horómetro Últ. Llenado', TextCapitalization.none, false,
                                        inputType: const TextInputType.numberWithOptions(decimal: true)),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                      _compactSwitch(ctx, 'Bi-Temperatura', biTemperatura,
                          (v) => setDialogState(() => biTemperatura = v)),
                      _compactSwitch(ctx, 'Rampa Hidráulica', rampaHidraulica,
                          (v) => setDialogState(() => rampaHidraulica = v)),
                    ] else if (selectedSubtipo == 'Tolva / Batea') ...[
                      Row(
                        children: [
                          Expanded(
                              child: _dialogField(m3Ctrl, 'Capacidad (m³)', TextCapitalization.none, false,
                                  inputType: const TextInputType.numberWithOptions(decimal: true))),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _compactDropdown<String>(
                              ctx,
                              label: 'Descarga',
                              value: tipoDescargaTolva,
                              items: VehicleSpecCatalog.tiposDescargaTolva
                                  .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                                  .toList(),
                              onChanged: (v) => setDialogState(() => tipoDescargaTolva = v!),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: _compactDropdown<String>(
                              ctx,
                              label: 'Material',
                              value: materialTolva,
                              items: VehicleSpecCatalog.materialesTolva
                                  .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                                  .toList(),
                              onChanged: (v) => setDialogState(() => materialTolva = v!),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _compactDropdown<String>(
                              ctx,
                              label: 'Carpa',
                              value: carpaTolva,
                              items: VehicleSpecCatalog.carpasTolva
                                  .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                                  .toList(),
                              onChanged: (v) => setDialogState(() => carpaTolva = v!),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text('Cargas Permitidas', style: TextStyle(color: ctx.palette.textSecondary, fontSize: 12)),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: VehicleSpecCatalog.cargasTolva.map((c) {
                          final sel = cargasTolvaSel.contains(c);
                          return FilterChip(
                            label: Text(c, style: const TextStyle(fontSize: 11.5)),
                            selected: sel,
                            selectedColor: ctx.palette.accentSoft,
                            onSelected: (v) => setDialogState(() {
                              if (v) {
                                cargasTolvaSel.add(c);
                              } else {
                                cargasTolvaSel.remove(c);
                              }
                            }),
                          );
                        }).toList(),
                      ),
                    ] else if (selectedSubtipo == 'Estanque / Cisterna') ...[
                      Row(
                        children: [
                          Expanded(
                              child: _dialogField(litrosEstanqueCtrl, 'Capacidad (Litros)', TextCapitalization.none,
                                  false,
                                  inputType: TextInputType.number)),
                          const SizedBox(width: 8),
                          Expanded(
                              child: _dialogField(compartimentosCtrl, 'N° Compartimentos', TextCapitalization.none,
                                  false,
                                  inputType: TextInputType.number)),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: _compactDropdown<String>(
                              ctx,
                              label: 'Tipo de Carga',
                              value: tipoCargaEstanque,
                              items: VehicleSpecCatalog.tiposCargaEstanque
                                  .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                                  .toList(),
                              onChanged: (v) => setDialogState(() => tipoCargaEstanque = v!),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _compactDropdown<String>(
                              ctx,
                              label: 'Sistema Descarga',
                              value: sistemaDescargaEstanque,
                              items: VehicleSpecCatalog.sistemasDescargaEstanque
                                  .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                                  .toList(),
                              onChanged: (v) => setDialogState(() => sistemaDescargaEstanque = v!),
                            ),
                          ),
                        ],
                      ),
                    ] else if (selectedSubtipo == 'Cama Baja / Lowboy') ...[
                      _compactDropdown<String>(
                        ctx,
                        label: 'Configuración',
                        value: configCamaBaja,
                        items: VehicleSpecCatalog.configuracionesCamaBaja
                            .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                            .toList(),
                        onChanged: (v) => setDialogState(() => configCamaBaja = v!),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                              child: _dialogField(largoCamaCtrl, 'Largo Cama (m)', TextCapitalization.none, false,
                                  inputType: const TextInputType.numberWithOptions(decimal: true))),
                          const SizedBox(width: 8),
                          Expanded(
                              child: _dialogField(anchoCamaCtrl, 'Ancho (m)', TextCapitalization.none, false,
                                  inputType: const TextInputType.numberWithOptions(decimal: true))),
                        ],
                      ),
                      _compactSwitch(ctx, 'Eje Direccionable', ejeDireccionable,
                          (v) => setDialogState(() => ejeDireccionable = v)),
                    ] else if (selectedSubtipo == 'Forestal / Atrilera') ...[
                      Row(
                        children: [
                          Expanded(
                              child: _dialogField(atrilesCtrl, 'Cantidad de Atriles', TextCapitalization.none, false,
                                  inputType: TextInputType.number)),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _compactDropdown<String>(
                              ctx,
                              label: 'Largo de Troza',
                              value: largoTroza,
                              items: VehicleSpecCatalog.largosTrozaForestal
                                  .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                                  .toList(),
                              onChanged: (v) => setDialogState(() => largoTroza = v!),
                            ),
                          ),
                        ],
                      ),
                      _compactSwitch(ctx, 'Grúa Autocargable', gruaAutocargable,
                          (v) => setDialogState(() => gruaAutocargable = v)),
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
                final plateCheck = AntiFraudGuardService.validatePlate(
                  patenteCtrl.text,
                  patenteExtranjera: patenteExtranjera,
                );
                if (idEmpresa.trim().isEmpty || !plateCheck.isValid) {
                  if (ctx.mounted) {
                    ScaffoldMessenger.of(ctx).showSnackBar(
                      SnackBar(
                        content: Text(
                          plateCheck.errorMessage ??
                              'Patente inválida. Usa 6 caracteres alfanuméricos chilenos (ej: ABCD12).',
                        ),
                        backgroundColor: Colors.redAccent,
                      ),
                    );
                  }
                  return;
                }
                final pat = plateCheck.normalizedPlate;
                final anio = NumberUtils.parseClpInt(anioCtrl.text);
                final ejes = NumberUtils.parseClpInt(ejesCtrl.text);
                final capTon = NumberUtils.parseClDecimal(capTonCtrl.text);
                final tara = NumberUtils.parseClDecimal(taraCtrl.text);

                final specs = <String, dynamic>{};
                if (selectedEjesMop != null) {
                  specs['configuracionEjesMop'] = selectedEjesMop;
                  if (selectedEjesMop == 'RD_2RD' || selectedEjesMop == 'RD_RD') {
                    specs['separacionEjesMayor240m'] = separacionEjesMayor240m;
                  }
                }
                if (selectedSubtipo == 'Portacontenedor') {
                  specs['capacidadesContenedor'] = selectedContCaps.toList();
                  specs['configuracionesContenedor'] = selectedContCaps.toList();
                  specs['tipoEnganche'] = enganchePortacont;
                  specs['extensible'] = extensible;
                  specs['soporteReeferGenset'] = soporteGenset;
                  specs['ejeRetractil'] = ejeRetractil;
                } else if (selectedSubtipo == 'Plana / Abierta') {
                  specs['tipoPiso'] = tipoPiso;
                  specs['barandas'] = barandas;
                  final parsedLargo = NumberUtils.parseClDecimal(largoCtrl.text);
                  if (parsedLargo != null) {
                    specs['largoM'] = parsedLargo;
                  }
                  specs['pinasTwistLocks'] = pinasTwistLocks;
                  specs['siderEncarpado'] = siderEncarpado;
                  specs['cargasPermitidas'] = cargasPlanaSel.toList();
                  if (pinasTwistLocks || cargasPlanaSel.contains('Contenedores')) {
                    specs['configuracionesContenedor'] = selectedContCaps.toList();
                    specs['capacidadesContenedor'] = selectedContCaps.toList();
                  } else {
                    specs.remove('configuracionesContenedor');
                    specs.remove('capacidadesContenedor');
                  }
                } else if (selectedSubtipo == VehicleSpecCatalog.subtipoRamplaFurgon) {
                  final parsedPallets = NumberUtils.parseClpInt(palletsCtrl.text);
                  if (parsedPallets != null) {
                    specs['capacidadPallets'] = parsedPallets;
                  }
                  final parsedM3 = NumberUtils.parseClDecimal(m3Ctrl.text);
                  if (parsedM3 != null) {
                    specs['capacidadM3'] = parsedM3;
                  }
                  final parsedLargo = NumberUtils.parseClDecimal(largoCtrl.text);
                  if (parsedLargo != null) {
                    specs['largoM'] = parsedLargo;
                  }
                  specs['tipoPuerta'] = tipoPuerta;
                  specs['rampaHidraulica'] = rampaHidraulica;
                } else if (selectedSubtipo == 'Frigorífico / Reefer') {
                  final parsedPallets = NumberUtils.parseClpInt(palletsCtrl.text);
                  if (parsedPallets != null) {
                    specs['capacidadPallets'] = parsedPallets;
                  }
                  final parsedM3 = NumberUtils.parseClDecimal(m3Ctrl.text);
                  if (parsedM3 != null) {
                    specs['capacidadM3'] = parsedM3;
                  }
                  final parsedTempMin = NumberUtils.parseClDecimal(tempMinCtrl.text, allowNegative: true);
                  if (parsedTempMin != null) {
                    specs['tempMinC'] = parsedTempMin;
                  }
                  final parsedTempMax = NumberUtils.parseClDecimal(tempMaxCtrl.text, allowNegative: true);
                  if (parsedTempMax != null) {
                    specs['tempMaxC'] = parsedTempMax;
                  }
                  specs['equipoFrioPropio'] = equipoFrioPropio;
                  specs['biTemperatura'] = biTemperatura;
                  specs['rampaHidraulica'] = rampaHidraulica;
                } else if (selectedSubtipo == 'Tolva / Batea') {
                  final parsedM3 = NumberUtils.parseClDecimal(m3Ctrl.text);
                  if (parsedM3 != null) {
                    specs['capacidadM3'] = parsedM3;
                  }
                  specs['tipoDescarga'] = tipoDescargaTolva;
                  specs['material'] = materialTolva;
                  specs['carpa'] = carpaTolva;
                  specs['cargasPermitidas'] = cargasTolvaSel.toList();
                } else if (selectedSubtipo == 'Estanque / Cisterna') {
                  final parsedLitros = NumberUtils.parseClDecimal(litrosEstanqueCtrl.text);
                  if (parsedLitros != null) {
                    specs['capacidadLitros'] = parsedLitros;
                  }
                  final parsedComp = NumberUtils.parseClpInt(compartimentosCtrl.text);
                  if (parsedComp != null) {
                    specs['compartimentos'] = parsedComp;
                  }
                  specs['tipoCarga'] = tipoCargaEstanque;
                  specs['sistemaDescarga'] = sistemaDescargaEstanque;
                } else if (selectedSubtipo == 'Cama Baja / Lowboy') {
                  specs['configuracionCamaBaja'] = configCamaBaja;
                  final parsedLargoCama = NumberUtils.parseClDecimal(largoCamaCtrl.text);
                  if (parsedLargoCama != null) {
                    specs['largoCamaM'] = parsedLargoCama;
                  }
                  final parsedAnchoCama = NumberUtils.parseClDecimal(anchoCamaCtrl.text);
                  if (parsedAnchoCama != null) {
                    specs['anchoM'] = parsedAnchoCama;
                  }
                  specs['ejeDireccionable'] = ejeDireccionable;
                } else if (selectedSubtipo == 'Forestal / Atrilera') {
                  final parsedAtriles = NumberUtils.parseClpInt(atrilesCtrl.text);
                  if (parsedAtriles != null) {
                    specs['cantidadAtriles'] = parsedAtriles;
                  }
                  specs['largoTroza'] = largoTroza;
                  specs['gruaAutocargable'] = gruaAutocargable;
                }

                final bool ramplaTieneAux = (selectedSubtipo == 'Portacontenedor' && soporteGenset) ||
                    (selectedSubtipo == 'Frigorífico / Reefer' && equipoFrioPropio);
                final String? ramplaTipoAux = ramplaTieneAux
                    ? (selectedSubtipo == 'Portacontenedor'
                        ? 'Genset / Portacontenedor'
                        : 'Equipo Frío / Reefer')
                    : null;
                final double? ramplaCapAux =
                    ramplaTieneAux ? (NumberUtils.parseClDecimal(auxCapCtrl.text) ?? 200.0) : null;
                final double ramplaConsumoAux =
                    ramplaTieneAux ? (NumberUtils.parseClDecimal(auxConsumoCtrl.text) ?? 2.5) : 2.5;
                final double? ramplaHorometro =
                    ramplaTieneAux ? NumberUtils.parseClDecimal(auxHorometroCtrl.text) : null;
                final double? ramplaUltHorometro =
                    ramplaTieneAux ? NumberUtils.parseClDecimal(auxUltHorometroCtrl.text) : null;

                final model = ramplaAEditar == null
                    ? VehicleModel(
                        id: AntiFraudGuardService.buildTenantVehicleDocId(idEmpresa, pat),
                        idEmpresa: idEmpresa,
                        patente: pat,
                        patenteExtranjera: patenteExtranjera,
                        creadoEn: DateTime.now(),
                        anio: anio,
                        tipoUnidad: 'semirremolque',
                        subtipoRampla: selectedSubtipo,
                        tractoVinculadoPatente: selectedTracto,
                        estadoOperativo: selectedEstado,
                        tieneEquipoAuxiliar: ramplaTieneAux,
                        tipoEquipoAuxiliar: ramplaTipoAux,
                        identificadorAuxiliar:
                            ramplaTieneAux && auxIdCtrl.text.trim().isNotEmpty ? auxIdCtrl.text.trim() : null,
                        capacidadEstanqueAuxiliar: ramplaCapAux,
                        consumoHoraAuxiliar: ramplaConsumoAux,
                        horometroActualAuxiliar: ramplaHorometro,
                        ultimoLlenadoHorometroAux: ramplaUltHorometro,
                        ultimoLlenadoHorometroAuxiliar: ramplaUltHorometro,
                        tanqueAuxiliarCalibrado: ramplaUltHorometro != null,
                        ultimoLlenadoFechaAuxiliar: ramplaUltHorometro != null ? DateTime.now() : null,
                        cantidadEjes: ejes,
                        capacidadCargaTon: capTon,
                        taraKg: tara,
                        tipoSuspension: selectedSuspension,
                        habilitadoCargasPeligrosas: habilitadoPeligrosas,
                        claseCargaPeligrosa: habilitadoPeligrosas ? clasePeligrosaCtrl.text.trim() : null,
                        especificacionesTecnicas: specs,
                      )
                    : ramplaAEditar.copyWith(
                        patente: identityLocked ? ramplaAEditar.patente : pat,
                        patenteExtranjera: identityLocked
                            ? ramplaAEditar.patenteExtranjera
                            : patenteExtranjera,
                        anio: anio,
                        tipoUnidad: 'semirremolque',
                        subtipoRampla: selectedSubtipo,
                        tractoVinculadoPatente: selectedTracto,
                        clearTractoVinculado: selectedTracto == null,
                        estadoOperativo: selectedEstado,
                        tieneEquipoAuxiliar: ramplaTieneAux,
                        tipoEquipoAuxiliar: ramplaTipoAux,
                        identificadorAuxiliar:
                            ramplaTieneAux && auxIdCtrl.text.trim().isNotEmpty ? auxIdCtrl.text.trim() : null,
                        capacidadEstanqueAuxiliar: ramplaCapAux,
                        consumoHoraAuxiliar: ramplaConsumoAux,
                        horometroActualAuxiliar: ramplaHorometro,
                        ultimoLlenadoHorometroAux: ramplaUltHorometro,
                        ultimoLlenadoHorometroAuxiliar: ramplaUltHorometro,
                        tanqueAuxiliarCalibrado:
                            ramplaUltHorometro != null ? true : ramplaAEditar.tanqueAuxiliarCalibrado,
                        cantidadEjes: ejes,
                        capacidadCargaTon: capTon,
                        taraKg: tara,
                        tipoSuspension: selectedSuspension,
                        habilitadoCargasPeligrosas: habilitadoPeligrosas,
                        claseCargaPeligrosa: habilitadoPeligrosas ? clasePeligrosaCtrl.text.trim() : null,
                        especificacionesTecnicas: specs,
                      );

                try {
                  if (ramplaAEditar == null) {
                    await ref.read(adminRepositoryProvider).addVehicle(
                          model,
                          isSuperAdmin: isSuperAdmin,
                        );
                  } else {
                    await ref.read(adminRepositoryProvider).updateVehicle(
                          model,
                          isSuperAdmin: isSuperAdmin,
                          adminUid: adminUid,
                          adminNombre: adminNombre,
                        );
                  }
                  if (ctx.mounted) Navigator.pop(ctx);
                } on FleetQuotaExceededException catch (e) {
                  if (!ctx.mounted) return;
                  ScaffoldMessenger.of(ctx).showSnackBar(
                    SnackBar(content: Text(e.message), backgroundColor: Colors.redAccent),
                  );
                } on AntiFraudViolationException catch (e) {
                  if (!ctx.mounted) return;
                  ScaffoldMessenger.of(ctx).showSnackBar(
                    SnackBar(content: Text(e.message), backgroundColor: Colors.redAccent),
                  );
                }
              },
              child: const Text('Guardar'),
            ),
          ],
        ),
      ),
    );

    for (final c in [
      patenteCtrl,
      anioCtrl,
      ejesCtrl,
      capTonCtrl,
      taraCtrl,
      clasePeligrosaCtrl,
      largoCtrl,
      palletsCtrl,
      m3Ctrl,
      tempMinCtrl,
      tempMaxCtrl,
      auxIdCtrl,
      auxCapCtrl,
      auxConsumoCtrl,
      auxHorometroCtrl,
      auxUltHorometroCtrl,
      litrosEstanqueCtrl,
      compartimentosCtrl,
      largoCamaCtrl,
      anchoCamaCtrl,
      atrilesCtrl,
    ]) {
      c.dispose();
    }
  }

  Widget _sectionLabel(BuildContext context, String text) {
    return Text(
      text,
      style: TextStyle(
        color: context.palette.textMuted,
        fontSize: 10.5,
        fontWeight: FontWeight.bold,
        letterSpacing: 1.1,
      ),
    );
  }

  Widget _compactDropdown<T>(
    BuildContext context, {
    required String label,
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) {
    return DropdownButtonFormField<T>(
      initialValue: value,
      dropdownColor: context.palette.bgSurface,
      style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: TextStyle(color: context.palette.textSecondary, fontSize: 12),
        filled: true,
        fillColor: context.palette.bgSurfaceElevated,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
        isDense: true,
      ),
      items: items,
      onChanged: onChanged,
    );
  }

  Widget _compactSwitch(BuildContext context, String title, bool value, ValueChanged<bool> onChanged) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(title, style: TextStyle(color: context.palette.textPrimary, fontSize: 12.5)),
      value: value,
      activeThumbColor: context.palette.accent,
      onChanged: onChanged,
    );
  }



  Future<void> _showAddDialog(
    BuildContext context,
    WidgetRef ref,
    String idEmpresa, {
    VehicleModel? vehiculoAEditar,
    bool isSuperAdmin = false,
    String? adminUid,
    String? adminNombre,
  }) async {

    final patenteCtrl = TextEditingController(text: vehiculoAEditar?.patente);
    bool patenteExtranjera = vehiculoAEditar?.patenteExtranjera ?? false;
    final bool identityLocked =
        vehiculoAEditar != null && !isSuperAdmin && vehiculoAEditar.isIdentityLockedForAdmin();
    final bool monthlyQuotaLocked =
        vehiculoAEditar != null && !isSuperAdmin && vehiculoAEditar.hasMonthlyQuotaLock();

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
    String selectedEstadoOperativo = const ['disponible', 'en_taller', 'fuera_servicio']
            .contains(vehiculoAEditar?.estadoOperativo)
        ? vehiculoAEditar!.estadoOperativo
        : 'disponible';
    final existingSpecs = vehiculoAEditar?.especificacionesTecnicas ?? const <String, dynamic>{};
    String selectedSubtipoVehiculo = VehicleSpecCatalog.subtiposMotorizado.contains(vehiculoAEditar?.subtipoVehiculo)
        ? vehiculoAEditar!.subtipoVehiculo
        : VehicleSpecCatalog.subtiposMotorizado.first;
    final ejesCtrl = TextEditingController(text: vehiculoAEditar?.cantidadEjes?.toString() ?? '');
    final capTonCtrl = TextEditingController(text: vehiculoAEditar?.capacidadCargaTon?.toString() ?? '');
    final taraCtrl = TextEditingController(text: vehiculoAEditar?.taraKg?.toStringAsFixed(0) ?? '');
    String? selectedSuspension = VehicleSpecCatalog.tiposSuspension.contains(vehiculoAEditar?.tipoSuspension)
        ? vehiculoAEditar!.tipoSuspension
        : null;
    bool habilitadoPeligrosas = vehiculoAEditar?.habilitadoCargasPeligrosas ?? false;
    final clasePeligrosaCtrl = TextEditingController(text: vehiculoAEditar?.claseCargaPeligrosa ?? '');

    String? selectedTraccion =
        VehicleSpecCatalog.configuracionesTraccion.contains(vehiculoAEditar?.configuracionTraccion)
            ? vehiculoAEditar!.configuracionTraccion
            : null;
    String selectedRodadoApoyo = VehicleSpecCatalog.rodadosEjeApoyo.contains(existingSpecs['rodadoEjeApoyo'])
        ? existingSpecs['rodadoEjeApoyo'].toString()
        : VehicleSpecCatalog.rodadosEjeApoyo.first;
    String engancheTracto = VehicleSpecCatalog.enganchesTracto.contains(existingSpecs['tipoEnganche'])
        ? existingSpecs['tipoEnganche'].toString()
        : VehicleSpecCatalog.enganchesTracto.first;
    bool tomaFuerzaPto = existingSpecs['tomaFuerzaPto'] == true;
    bool kitHidraulico = existingSpecs['kitHidraulico'] == true;
    bool ejeRetractil = existingSpecs['ejeRetractil'] == true;

    String carroceriaRigido = VehicleSpecCatalog.carroceriasRigido.contains(existingSpecs['carroceria'])
        ? existingSpecs['carroceria'].toString()
        : VehicleSpecCatalog.carroceriasRigido.first;
    final largoUtilCtrl = TextEditingController(text: existingSpecs['largoUtilM']?.toString() ?? '');
    final capM3Ctrl = TextEditingController(text: existingSpecs['capacidadM3']?.toString() ?? '');
    final capPalletsCtrl = TextEditingController(text: existingSpecs['capacidadPallets']?.toString() ?? '');
    String engancheRigido = VehicleSpecCatalog.enganchesRigido.contains(existingSpecs['engancheTrasero'])
        ? existingSpecs['engancheTrasero'].toString()
        : VehicleSpecCatalog.enganchesRigido.first;
    bool rampaHidraulica = existingSpecs['rampaHidraulica'] == true;

    String usoVan = VehicleSpecCatalog.usosVanCarga.contains(existingSpecs['usoVan'])
        ? existingSpecs['usoVan'].toString()
        : VehicleSpecCatalog.usosVanCarga.first;
    final vanTempMinCtrl = TextEditingController(text: existingSpecs['tempMinC']?.toString() ?? '');
    final vanTempMaxCtrl = TextEditingController(text: existingSpecs['tempMaxC']?.toString() ?? '');

    final asientosCtrl = TextEditingController(text: existingSpecs['cantidadAsientos']?.toString() ?? '');
    bool aireAcondicionado = existingSpecs['aireAcondicionado'] == true;
    bool estandarMinero = existingSpecs['estandarMinero'] == true;
    bool tieneBano = existingSpecs['bano'] == true;

    bool traccion4x4 = existingSpecs['traccion4x4'] == true;
    bool habilitadaEscolta = existingSpecs['habilitadaEscolta'] == true;

    final formKey = GlobalKey<FormState>();



    await showDialog(

      context: context,

      builder: (ctx) => AlertDialog(

        backgroundColor: context.palette.bgSurfaceElevated,

        title: Text(

          vehiculoAEditar == null ? 'Agregar Vehículo Motorizado' : 'Editar Vehículo Motorizado',

          style: const TextStyle(fontWeight: FontWeight.bold),

        ),

        content: SizedBox(

          width: adminResponsiveDialogWidth(ctx, 480),

          child: StatefulBuilder(

            builder: (context, setState) {

              return Form(

                key: formKey,

                child: SingleChildScrollView(

                  child: Column(

                    mainAxisSize: MainAxisSize.min,

                    crossAxisAlignment: CrossAxisAlignment.start,

                    children: [
                      _compactDropdown<String>(
                        context,
                        label: 'Subtipo de Vehículo Motorizado *',
                        value: selectedSubtipoVehiculo,
                        items: VehicleSpecCatalog.subtiposMotorizado
                            .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                            .toList(),
                        onChanged: (v) {
                          if (v != null) setState(() => selectedSubtipoVehiculo = v);
                        },
                      ),
                      const SizedBox(height: 12),
                      _compactDropdown<String>(
                        context,
                        label: 'Estado Operativo',
                        value: selectedEstadoOperativo,
                        items: [
                          const DropdownMenuItem(value: 'disponible', child: Text('Disponible')),
                          const DropdownMenuItem(value: 'en_taller', child: Text('En Taller')),
                          DropdownMenuItem(
                            value: 'fuera_servicio',
                            child: Text(
                              monthlyQuotaLocked
                                  ? 'Fuera de Servicio (cupo bloqueado este mes)'
                                  : 'Fuera de Servicio (libera cupo)',
                            ),
                          ),
                        ],
                        onChanged: (v) {
                          if (v != null) setState(() => selectedEstadoOperativo = v);
                        },
                      ),
                      const SizedBox(height: 12),
                      _dialogField(
                        patenteCtrl,
                        'Patente *',
                        TextCapitalization.characters,
                        true,
                        readOnly: identityLocked,
                        helperText: identityLocked
                            ? 'Bloqueada tras historial operativo o >24h (solo SUPER_ADMIN)'
                            : null,
                      ),
                      if (!identityLocked)
                        _compactSwitch(
                          context,
                          'Patente extranjera (fuera de formato chileno de 6 caracteres)',
                          patenteExtranjera,
                          (v) => setState(() => patenteExtranjera = v),
                        ),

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

                      // SECCIÓN EQUIPO DE FRÍO AUXILIAR (Solo Camión Rígido Frigorífico o Van Refrigerado/Congelado; nunca Tractocamión)
                      if (((selectedSubtipoVehiculo == 'Camión Rígido' ||
                                  selectedSubtipoVehiculo == 'Camión 3/4') &&
                              carroceriaRigido == 'Frigorífico') ||
                          (selectedSubtipoVehiculo == 'Furgón / Van Carga' &&
                              (usoVan == 'Refrigerado' || usoVan == 'Congelado')))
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
                      const SizedBox(height: 14),
                      _sectionLabel(context, 'FICHA TÉCNICA TRANSVERSAL'),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: _dialogField(ejesCtrl, 'Ejes', TextCapitalization.none, false,
                                inputType: TextInputType.number),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _dialogField(capTonCtrl, 'Capacidad (Ton)', TextCapitalization.none, false,
                                inputType: const TextInputType.numberWithOptions(decimal: true)),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _dialogField(taraCtrl, 'Tara (Kg)', TextCapitalization.none, false,
                                inputType: TextInputType.number),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      _compactDropdown<String?>(
                        context,
                        label: 'Tipo de Suspensión',
                        value: selectedSuspension,
                        items: [
                          const DropdownMenuItem<String?>(value: null, child: Text('No especificada')),
                          ...VehicleSpecCatalog.tiposSuspension
                              .map((s) => DropdownMenuItem<String?>(value: s, child: Text(s))),
                        ],
                        onChanged: (v) => setState(() => selectedSuspension = v),
                      ),
                      _compactSwitch(context, 'Habilitado Cargas Peligrosas', habilitadoPeligrosas,
                          (v) => setState(() => habilitadoPeligrosas = v)),
                      if (habilitadoPeligrosas) ...[
                        _dialogField(clasePeligrosaCtrl, 'Clase / Permiso', TextCapitalization.sentences, false),
                        const SizedBox(height: 8),
                      ],
                      const SizedBox(height: 10),
                      _sectionLabel(context, 'ESPECIFICACIONES: ${selectedSubtipoVehiculo.toUpperCase()}'),
                      const SizedBox(height: 8),
                      if (selectedSubtipoVehiculo == 'Tractocamión') ...[
                        Row(
                          children: [
                            Expanded(
                              child: _compactDropdown<String?>(
                                context,
                                label: 'Tracción',
                                value: selectedTraccion,
                                items: [
                                  const DropdownMenuItem<String?>(value: null, child: Text('Sin definir')),
                                  ...VehicleSpecCatalog.configuracionesTraccion.map(
                                    (s) => DropdownMenuItem<String?>(
                                      value: s,
                                      child: Row(
                                        children: [
                                          TractorAxleSchematic(traccion: s, compact: true),
                                          const SizedBox(width: 8),
                                          Text(s),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                                onChanged: (v) => setState(() {
                                  selectedTraccion = v;
                                  final synced = VehicleSpecCatalog.axlesForTraction(v);
                                  if (synced != null) {
                                    ejesCtrl.text = synced.toString();
                                  }
                                }),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _compactDropdown<String>(
                                context,
                                label: 'Tipo de Enganche',
                                value: engancheTracto,
                                items: VehicleSpecCatalog.enganchesTracto
                                    .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                                    .toList(),
                                onChanged: (v) => setState(() => engancheTracto = v!),
                              ),
                            ),
                          ],
                        ),
                        if (selectedTraccion == '6x2') ...[
                          const SizedBox(height: 10),
                          _compactDropdown<String>(
                            context,
                            label: 'Rodado Eje de Apoyo',
                            value: selectedRodadoApoyo,
                            items: VehicleSpecCatalog.rodadosEjeApoyo
                                .map(
                                  (s) => DropdownMenuItem(
                                    value: s,
                                    child: Row(
                                      children: [
                                        TractorAxleSchematic(traccion: '6x2', rodadoEjeApoyo: s, compact: true),
                                        const SizedBox(width: 8),
                                        Expanded(child: Text(s, overflow: TextOverflow.ellipsis)),
                                      ],
                                    ),
                                  ),
                                )
                                .toList(),
                            onChanged: (v) {
                              if (v != null) setState(() => selectedRodadoApoyo = v);
                            },
                          ),
                        ],
                        if (selectedTraccion != null) ...[
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: context.palette.bgSurfaceElevated,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: context.palette.borderSubtle),
                            ),
                            child: Row(
                              children: [
                                TractorAxleSchematic(
                                  traccion: selectedTraccion,
                                  rodadoEjeApoyo: selectedTraccion == '6x2' ? selectedRodadoApoyo : null,
                                  compact: false,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Guía Visual de Ejes · $selectedTraccion',
                                        style: TextStyle(
                                          color: context.palette.textPrimary,
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        'Ámbar = Eje tractor · Doble barra = Rodado doble',
                                        style: TextStyle(color: context.palette.textSecondary, fontSize: 10.5),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        _compactSwitch(context, 'Toma de Fuerza (PTO)', tomaFuerzaPto,
                            (v) => setState(() => tomaFuerzaPto = v)),
                        _compactSwitch(context, 'Kit Hidráulico', kitHidraulico,
                            (v) => setState(() => kitHidraulico = v)),
                        _compactSwitch(context, 'Eje Retráctil', ejeRetractil,
                            (v) => setState(() => ejeRetractil = v)),
                      ] else if (selectedSubtipoVehiculo == 'Camión Rígido' ||
                          selectedSubtipoVehiculo == 'Camión 3/4') ...[
                        Row(
                          children: [
                            Expanded(
                              child: _compactDropdown<String?>(
                                context,
                                label: 'Tracción',
                                value: selectedTraccion,
                                items: [
                                  const DropdownMenuItem<String?>(value: null, child: Text('Sin definir')),
                                  ...VehicleSpecCatalog.configuracionesTraccion.map(
                                    (s) => DropdownMenuItem<String?>(
                                      value: s,
                                      child: Row(
                                        children: [
                                          TractorAxleSchematic(traccion: s, compact: true),
                                          const SizedBox(width: 8),
                                          Text(s),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                                onChanged: (v) => setState(() {
                                  selectedTraccion = v;
                                  final synced = VehicleSpecCatalog.axlesForTraction(v);
                                  if (synced != null) {
                                    ejesCtrl.text = synced.toString();
                                  }
                                }),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _compactDropdown<String>(
                                context,
                                label: 'Carrocería',
                                value: carroceriaRigido,
                                items: VehicleSpecCatalog.carroceriasRigido
                                    .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                                    .toList(),
                                onChanged: (v) => setState(() => carroceriaRigido = v!),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        if (selectedTraccion != null) ...[
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: context.palette.bgSurfaceElevated,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: context.palette.borderSubtle),
                            ),
                            child: Row(
                              children: [
                                TractorAxleSchematic(
                                  traccion: selectedTraccion,
                                  rodadoEjeApoyo: selectedTraccion == '6x2' ? selectedRodadoApoyo : null,
                                  compact: false,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        selectedTraccion == '8x4'
                                            ? 'Guía Visual de Ejes · 8x4 (PBV Máx MOP 32 t · 2RS 14t + 2RD 18t)'
                                            : 'Guía Visual de Ejes · $selectedTraccion',
                                        style: TextStyle(
                                          color: context.palette.textPrimary,
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        'Ámbar = Eje tractor · Doble barra = Rodado doble',
                                        style: TextStyle(color: context.palette.textSecondary, fontSize: 10.5),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                        ],
                        Row(
                          children: [
                            Expanded(
                                child: _dialogField(largoUtilCtrl, 'Largo útil (m)', TextCapitalization.none, false,
                                    inputType: const TextInputType.numberWithOptions(decimal: true))),
                            const SizedBox(width: 8),
                            Expanded(
                                child: _dialogField(capM3Ctrl, 'Volumen (m³)', TextCapitalization.none, false,
                                    inputType: const TextInputType.numberWithOptions(decimal: true))),
                            const SizedBox(width: 8),
                            Expanded(
                                child: _dialogField(capPalletsCtrl, 'Pallets', TextCapitalization.none, false,
                                    inputType: TextInputType.number)),
                          ],
                        ),
                        const SizedBox(height: 10),
                        _compactDropdown<String>(
                          context,
                          label: 'Enganche Trasero',
                          value: engancheRigido,
                          items: VehicleSpecCatalog.enganchesRigido
                              .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                              .toList(),
                          onChanged: (v) => setState(() => engancheRigido = v!),
                        ),
                        _compactSwitch(context, 'Rampa Hidráulica', rampaHidraulica,
                            (v) => setState(() => rampaHidraulica = v)),
                      ] else if (selectedSubtipoVehiculo == 'Furgón / Van Carga') ...[
                        _compactDropdown<String>(
                          context,
                          label: 'Uso',
                          value: usoVan,
                          items: VehicleSpecCatalog.usosVanCarga
                              .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                              .toList(),
                          onChanged: (v) => setState(() => usoVan = v!),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                                child: _dialogField(capM3Ctrl, 'Volumen (m³)', TextCapitalization.none, false,
                                    inputType: const TextInputType.numberWithOptions(decimal: true))),
                            const SizedBox(width: 8),
                            Expanded(
                                child: _dialogField(capPalletsCtrl, 'Pallets', TextCapitalization.none, false,
                                    inputType: TextInputType.number)),
                          ],
                        ),
                        if (usoVan != 'Carga Seca') ...[
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                  child: _dialogField(vanTempMinCtrl, 'Temp. Mín (°C)', TextCapitalization.none, false,
                                      inputType: const TextInputType.numberWithOptions(decimal: true, signed: true))),
                              const SizedBox(width: 8),
                              Expanded(
                                  child: _dialogField(vanTempMaxCtrl, 'Temp. Máx (°C)', TextCapitalization.none, false,
                                      inputType: const TextInputType.numberWithOptions(decimal: true, signed: true))),
                            ],
                          ),
                        ],
                        _compactSwitch(context, 'Rampa Hidráulica', rampaHidraulica,
                            (v) => setState(() => rampaHidraulica = v)),
                      ] else if (selectedSubtipoVehiculo == 'Transporte de Pasajeros') ...[
                        _dialogField(asientosCtrl, 'Cantidad de Asientos', TextCapitalization.none, false,
                            inputType: TextInputType.number),
                        _compactSwitch(context, 'Aire Acondicionado', aireAcondicionado,
                            (v) => setState(() => aireAcondicionado = v)),
                        _compactSwitch(context, 'Estándar Minero / Faena', estandarMinero,
                            (v) => setState(() => estandarMinero = v)),
                        _compactSwitch(context, 'Baño', tieneBano, (v) => setState(() => tieneBano = v)),
                      ] else if (selectedSubtipoVehiculo == 'Camioneta / Escolta') ...[
                        _compactSwitch(context, 'Tracción 4x4', traccion4x4, (v) => setState(() => traccion4x4 = v)),
                        _compactSwitch(context, 'Estándar Minero', estandarMinero,
                            (v) => setState(() => estandarMinero = v)),
                        _compactSwitch(context, 'Habilitada Escolta', habilitadaEscolta,
                            (v) => setState(() => habilitadaEscolta = v)),
                      ],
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

              final plateCheck = AntiFraudGuardService.validatePlate(
                patenteCtrl.text,
                patenteExtranjera: patenteExtranjera,
              );
              if (!plateCheck.isValid) {
                if (ctx.mounted) {
                  ScaffoldMessenger.of(ctx).showSnackBar(
                    SnackBar(
                      content: Text(plateCheck.errorMessage ?? 'Patente inválida.'),
                      backgroundColor: Colors.redAccent,
                    ),
                  );
                }
                return;
              }
              final normalizedPlate = plateCheck.normalizedPlate;

              final capEstanque = NumberUtils.parseClDecimal(estanqueCtrl.text) ?? 600.0;

              final rendKm = NumberUtils.parseClDecimal(rendimientoCtrl.text) ?? 2.5;

              final ralentiConsumo = NumberUtils.parseClDecimal(ralentiConsumoCtrl.text) ?? 2.0;

              final ralentiAlerta = NumberUtils.parseClpInt(ralentiAlertaCtrl.text) ?? 20;

              final bool allowMotorAux =
                  ((selectedSubtipoVehiculo == 'Camión Rígido' ||
                          selectedSubtipoVehiculo == 'Camión 3/4') &&
                      carroceriaRigido == 'Frigorífico') ||
                  (selectedSubtipoVehiculo == 'Furgón / Van Carga' &&
                      (usoVan == 'Refrigerado' || usoVan == 'Congelado'));
              final bool effectiveTieneAux = allowMotorAux && tieneAuxiliar;

              final capAux = effectiveTieneAux ? NumberUtils.parseClDecimal(capAuxiliarCtrl.text) : null;

              final consumoAux = effectiveTieneAux ? (NumberUtils.parseClDecimal(consumoAuxCtrl.text) ?? 2.5) : 2.5;



              final costoMaint = NumberUtils.parseClDecimal(costoMantenimientoCtrl.text);
              final ejes = NumberUtils.parseClpInt(ejesCtrl.text);
              final capTon = NumberUtils.parseClDecimal(capTonCtrl.text);
              final tara = NumberUtils.parseClDecimal(taraCtrl.text);

              final motorSpecs = <String, dynamic>{};
              if (selectedSubtipoVehiculo == 'Tractocamión') {
                motorSpecs['tipoEnganche'] = engancheTracto;
                if (selectedTraccion == '6x2') {
                  motorSpecs['rodadoEjeApoyo'] = selectedRodadoApoyo;
                }
                motorSpecs['tomaFuerzaPto'] = tomaFuerzaPto;
                motorSpecs['kitHidraulico'] = kitHidraulico;
                motorSpecs['ejeRetractil'] = ejeRetractil;
              } else if (selectedSubtipoVehiculo == 'Camión Rígido' ||
                  selectedSubtipoVehiculo == 'Camión 3/4') {
                motorSpecs['carroceria'] = carroceriaRigido;
                final parsedLargoUtil = NumberUtils.parseClDecimal(largoUtilCtrl.text);
                if (parsedLargoUtil != null) {
                  motorSpecs['largoUtilM'] = parsedLargoUtil;
                }
                final parsedCapM3 = NumberUtils.parseClDecimal(capM3Ctrl.text);
                if (parsedCapM3 != null) {
                  motorSpecs['capacidadM3'] = parsedCapM3;
                }
                final parsedCapPallets = NumberUtils.parseClpInt(capPalletsCtrl.text);
                if (parsedCapPallets != null) {
                  motorSpecs['capacidadPallets'] = parsedCapPallets;
                }
                motorSpecs['engancheTrasero'] = engancheRigido;
                motorSpecs['rampaHidraulica'] = rampaHidraulica;
              } else if (selectedSubtipoVehiculo == 'Furgón / Van Carga') {
                motorSpecs['usoVan'] = usoVan;
                final parsedCapM3 = NumberUtils.parseClDecimal(capM3Ctrl.text);
                if (parsedCapM3 != null) {
                  motorSpecs['capacidadM3'] = parsedCapM3;
                }
                final parsedCapPallets = NumberUtils.parseClpInt(capPalletsCtrl.text);
                if (parsedCapPallets != null) {
                  motorSpecs['capacidadPallets'] = parsedCapPallets;
                }
                motorSpecs['rampaHidraulica'] = rampaHidraulica;
                if (usoVan != 'Carga Seca') {
                  final parsedVanMin = NumberUtils.parseClDecimal(vanTempMinCtrl.text, allowNegative: true);
                  if (parsedVanMin != null) {
                    motorSpecs['tempMinC'] = parsedVanMin;
                  }
                  final parsedVanMax = NumberUtils.parseClDecimal(vanTempMaxCtrl.text, allowNegative: true);
                  if (parsedVanMax != null) {
                    motorSpecs['tempMaxC'] = parsedVanMax;
                  }
                }
              } else if (selectedSubtipoVehiculo == 'Transporte de Pasajeros') {
                final parsedAsientos = NumberUtils.parseClpInt(asientosCtrl.text);
                if (parsedAsientos != null) {
                  motorSpecs['cantidadAsientos'] = parsedAsientos;
                }
                motorSpecs['aireAcondicionado'] = aireAcondicionado;
                motorSpecs['estandarMinero'] = estandarMinero;
                motorSpecs['bano'] = tieneBano;
              } else if (selectedSubtipoVehiculo == 'Camioneta / Escolta') {
                motorSpecs['traccion4x4'] = traccion4x4;
                motorSpecs['estandarMinero'] = estandarMinero;
                motorSpecs['habilitadaEscolta'] = habilitadaEscolta;
              }

              final vehicle = vehiculoAEditar == null
                  ? VehicleModel(
                      id: AntiFraudGuardService.buildTenantVehicleDocId(idEmpresa, normalizedPlate),
                      idEmpresa: idEmpresa,
                      patente: normalizedPlate,
                      patenteExtranjera: patenteExtranjera,
                      creadoEn: DateTime.now(),
                      marca: marcaCtrl.text.trim().isEmpty ? null : marcaCtrl.text.trim(),
                      modelo: modeloCtrl.text.trim().isEmpty ? null : modeloCtrl.text.trim(),
                      anio: NumberUtils.parseClpInt(anioCtrl.text),
                      categoriaPeaje: selectedCategoria,
                      rendimientoKmPorLitro: rendKm,
                      costoMantenimientoPorKm: costoMaint,
                      capacidadEstanqueLitros: capEstanque,
                      tieneEquipoAuxiliar: effectiveTieneAux,
                      tipoEquipoAuxiliar: effectiveTieneAux ? 'Thermo King / Reefer' : null,
                      identificadorAuxiliar: effectiveTieneAux ? idAuxiliarCtrl.text.trim() : null,
                      capacidadEstanqueAuxiliar: capAux,
                      consumoHoraAuxiliar: consumoAux,
                      consumoRalentiLitrosHora: ralentiConsumo,
                      maxMinutosRalentiAlerta: ralentiAlerta,
                      subtipoVehiculo: selectedSubtipoVehiculo,
                      cantidadEjes: ejes,
                      configuracionTraccion: selectedTraccion,
                      capacidadCargaTon: capTon,
                      taraKg: tara,
                      tipoSuspension: selectedSuspension,
                      estadoOperativo: selectedEstadoOperativo,
                      habilitadoCargasPeligrosas: habilitadoPeligrosas,
                      claseCargaPeligrosa: habilitadoPeligrosas ? clasePeligrosaCtrl.text.trim() : null,
                      especificacionesTecnicas: motorSpecs,
                    )
                  : vehiculoAEditar.copyWith(
                      patente: identityLocked ? vehiculoAEditar.patente : normalizedPlate,
                      patenteExtranjera: identityLocked
                          ? vehiculoAEditar.patenteExtranjera
                          : patenteExtranjera,
                      marca: marcaCtrl.text.trim().isEmpty ? null : marcaCtrl.text.trim(),
                      modelo: modeloCtrl.text.trim().isEmpty ? null : modeloCtrl.text.trim(),
                      anio: NumberUtils.parseClpInt(anioCtrl.text),
                      categoriaPeaje: selectedCategoria,
                      rendimientoKmPorLitro: rendKm,
                      costoMantenimientoPorKm: costoMaint,
                      capacidadEstanqueLitros: capEstanque,
                      tieneEquipoAuxiliar: effectiveTieneAux,
                      tipoEquipoAuxiliar: effectiveTieneAux ? 'Thermo King / Reefer' : null,
                      identificadorAuxiliar: effectiveTieneAux ? idAuxiliarCtrl.text.trim() : null,
                      capacidadEstanqueAuxiliar: effectiveTieneAux ? (capAux ?? vehiculoAEditar.capacidadEstanqueAuxiliar) : null,
                      consumoHoraAuxiliar: consumoAux,
                      consumoRalentiLitrosHora: ralentiConsumo,
                      maxMinutosRalentiAlerta: ralentiAlerta,
                      subtipoVehiculo: selectedSubtipoVehiculo,
                      cantidadEjes: ejes,
                      configuracionTraccion: selectedTraccion,
                      capacidadCargaTon: capTon,
                      taraKg: tara,
                      tipoSuspension: selectedSuspension,
                      estadoOperativo: selectedEstadoOperativo,
                      habilitadoCargasPeligrosas: habilitadoPeligrosas,
                      claseCargaPeligrosa: habilitadoPeligrosas ? clasePeligrosaCtrl.text.trim() : null,
                      especificacionesTecnicas: motorSpecs,
                    );



              try {
                if (vehiculoAEditar == null) {
                  await ref.read(adminRepositoryProvider).addVehicle(
                        vehicle,
                        isSuperAdmin: isSuperAdmin,
                      );
                } else {
                  await ref.read(adminRepositoryProvider).updateVehicle(
                        vehicle,
                        isSuperAdmin: isSuperAdmin,
                        adminUid: adminUid,
                        adminNombre: adminNombre,
                      );
                }
                if (ctx.mounted) Navigator.pop(ctx);
              } on FleetQuotaExceededException catch (e) {
                if (!ctx.mounted) return;
                ScaffoldMessenger.of(ctx).showSnackBar(
                  SnackBar(
                    content: Text(e.message),
                    backgroundColor: context.palette.dangerText,
                  ),
                );
              } on AntiFraudViolationException catch (e) {
                if (!ctx.mounted) return;
                ScaffoldMessenger.of(ctx).showSnackBar(
                  SnackBar(
                    content: Text(e.message),
                    backgroundColor: context.palette.dangerText,
                  ),
                );
              }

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
    ejesCtrl.dispose();
    capTonCtrl.dispose();
    taraCtrl.dispose();
    clasePeligrosaCtrl.dispose();
    largoUtilCtrl.dispose();
    capM3Ctrl.dispose();
    capPalletsCtrl.dispose();
    vanTempMinCtrl.dispose();
    vanTempMaxCtrl.dispose();
    asientosCtrl.dispose();
  }



  Widget _dialogField(
    TextEditingController ctrl, String label,
    TextCapitalization cap, bool required, {
    TextInputType? inputType,
    bool readOnly = false,
    String? helperText,
  }) {
    return Builder(
      builder: (context) => TextFormField(
        controller: ctrl,
        readOnly: readOnly,
        textCapitalization: cap,
        keyboardType: inputType,
        style: TextStyle(
          color: readOnly ? context.palette.textMuted : context.palette.textPrimary,
        ),
        decoration: InputDecoration(
          labelText: label,
          helperText: helperText,
          helperMaxLines: 2,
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
    final user = ref.read(currentUserProfileProvider).value;
    final isSuperAdmin = user?.isSuperAdmin ?? false;
    if (v.tieneHistorialOperativo && !isSuperAdmin) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'No puedes eliminar ${v.patente} porque tiene historial operativo. '
            'Márcalo como Fuera de Servicio o solicita baja a soporte.',
          ),
          backgroundColor: context.palette.dangerText,
        ),
      );
      return;
    }

    showDialog(

      context: context,

      builder: (ctx) => AlertDialog(

        backgroundColor: context.palette.bgSurfaceElevated,

        title: const Text('Eliminar Vehículo'),

        content: Text('¿Seguro que deseas eliminar la unidad ${v.patente}?'),

        actions: [

          TextButton(

            onPressed: () => Navigator.pop(ctx),

            child: const Text('Cancelar', style: TextStyle(color: Colors.grey)),

          ),

          ElevatedButton(

            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),

            onPressed: () async {
              try {
                await ref.read(adminRepositoryProvider).deleteVehicle(
                      v.id,
                      idEmpresa: v.idEmpresa,
                      isSuperAdmin: isSuperAdmin,
                      adminUid: user?.uid,
                      adminNombre: user?.nombre,
                    );
                if (ctx.mounted) Navigator.pop(ctx);
              } on AntiFraudViolationException catch (e) {
                if (ctx.mounted) Navigator.pop(ctx);
                if (!mounted) return;
                ScaffoldMessenger.of(this.context).showSnackBar(
                  SnackBar(
                    content: Text(e.message),
                    backgroundColor: this.context.palette.dangerText,
                  ),
                );
              } catch (e) {
                if (ctx.mounted) Navigator.pop(ctx);
                if (!mounted) return;
                ScaffoldMessenger.of(this.context).showSnackBar(
                  SnackBar(
                    content: Text('No se pudo eliminar: $e'),
                    backgroundColor: this.context.palette.dangerText,
                  ),
                );
              }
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

