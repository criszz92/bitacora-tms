import 'package:flutter/material.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../../trips/domain/models/vehicle_spec_catalog.dart';
import '../../../trips/domain/services/container_validator.dart';

/// Opción evaluada de unidad motorizada para el selector inteligente en cabina.
class SmartUnitOption {
  final VehicleModel vehicle;
  final bool isHabitual;
  final bool isAvailable;
  final bool isInOwnShift;
  final String? blockReason;

  const SmartUnitOption({
    required this.vehicle,
    required this.isHabitual,
    required this.isAvailable,
    this.isInOwnShift = false,
    this.blockReason,
  });
}

/// Lógica pura (sin dependencias de Firestore/UI) para ordenar tractocamiones,
/// priorizar ramplas y validar contenedores ISO 6346 en cabina.
class SmartUnitSelectorLogic {
  static String normalizePlate(String? plate) =>
      (plate ?? '').trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

  static bool _isOccupiedBySelf(VehicleModel vehicle, String? currentDriverUid) {
    final occUid = (vehicle.ocupadoPorUid ?? '').trim();
    final selfUid = (currentDriverUid ?? '').trim();
    return occUid.isNotEmpty && selfUid.isNotEmpty && occUid == selfUid;
  }

  static String? _resolveOccupancyDriver({
    required VehicleModel vehicle,
    required Map<String, String> normOccupied,
    String? currentDriverUid,
  }) {
    final normPlate = normalizePlate(vehicle.patente);
    final occUid = (vehicle.ocupadoPorUid ?? '').trim();
    final selfUid = (currentDriverUid ?? '').trim();
    // Cero auto-bloqueo: si la unidad está marcada en uso por el mismo UID del chofer logueado,
    // jamás debe bloquearse aunque exista una entrada residual en normOccupied.
    if (occUid.isNotEmpty && selfUid.isNotEmpty && occUid == selfUid) {
      return null;
    }
    if (occUid.isNotEmpty && (selfUid.isEmpty || occUid != selfUid)) {
      final occName = (vehicle.ocupadoPorNombre ?? '').trim();
      return occName.isNotEmpty ? occName : 'otro conductor';
    }
    if (normOccupied.containsKey(normPlate)) {
      final driverName = normOccupied[normPlate]!.trim();
      return driverName.isNotEmpty ? driverName : 'otro conductor';
    }
    return null;
  }

  /// Ordena los motorizados (`tipoUnidad == 'tractocamion'`) estrictamente así:
  /// 1) `habitualPlate` en Posición #1 (disponible o bloqueada con su motivo).
  /// 2) Resto de motorizados con `estadoOperativo == 'disponible'` y sin otro turno/viaje activo.
  /// 3) Unidades en taller, fuera de servicio u ocupadas por otro conductor (bloqueadas).
  /// Lee ocupación tanto de los campos ligeros de `VehicleModel` (`ocupadoPorUid`, `ocupadoPorNombre`)
  /// como del mapa auxiliar [occupiedPlatesByDriver], sin leer jamás `usuarios`/`jornadas` ajenas.
  static List<SmartUnitOption> sortMotorizedUnits({
    required List<VehicleModel> vehicles,
    required String? habitualPlate,
    Map<String, String> occupiedPlatesByDriver = const {},
    String? currentDriverUid,
  }) {
    final normHabitual = normalizePlate(habitualPlate);
    final normOccupied = <String, String>{};
    for (final entry in occupiedPlatesByDriver.entries) {
      final k = normalizePlate(entry.key);
      if (k.isNotEmpty) normOccupied[k] = entry.value;
    }

    final options = <SmartUnitOption>[];
    for (final v in vehicles) {
      if (!v.isTractocamion) continue;
      final normPlate = normalizePlate(v.patente);
      final isHabitual = normHabitual.isNotEmpty && normPlate == normHabitual;

      String? blockReason;
      if (v.estadoOperativo == 'en_taller') {
        blockReason = 'En taller';
      } else if (v.estadoOperativo == 'fuera_servicio') {
        blockReason = 'Fuera de servicio';
      } else {
        final occupiedBy = _resolveOccupancyDriver(
          vehicle: v,
          normOccupied: normOccupied,
          currentDriverUid: currentDriverUid,
        );
        if (occupiedBy != null) {
          blockReason = 'En uso por $occupiedBy';
        }
      }

      final inOwnShift = _isOccupiedBySelf(v, currentDriverUid);
      options.add(
        SmartUnitOption(
          vehicle: v,
          isHabitual: isHabitual,
          isAvailable: blockReason == null,
          isInOwnShift: blockReason == null && inOwnShift,
          blockReason: blockReason,
        ),
      );
    }

    options.sort((a, b) {
      if (a.isHabitual != b.isHabitual) return a.isHabitual ? -1 : 1;
      if (a.isAvailable != b.isAvailable) return a.isAvailable ? -1 : 1;
      return a.vehicle.patente.compareTo(b.vehicle.patente);
    });

    return options;
  }

  /// Regla operacional estricta (`B05B`): NUNCA auto-seleccionar un camión al chofer.
  /// La selección del tractocamión debe ser siempre 100% manual para evitar asignar la unidad equivocada.
  static VehicleModel? pickDefaultTractor(List<SmartUnitOption> options) {
    return null;
  }

  /// Evalúa y ordena TODOS los semirremolques/ramplas incluyendo estado operativo y ocupación cross-chofer (`CNT-036`):
  /// 1) Disponibles vinculados al tracto seleccionado (`tractoVinculadoPatente`).
  /// 2) Disponibles en Pool / Relevos (sin vinculación fija).
  /// 3) Otras ramplas disponibles.
  /// 4) Ramplas en taller, fuera de servicio u ocupadas por otro conductor (`isAvailable == false`).
  static List<SmartUnitOption> sortTrailerOptions({
    required List<VehicleModel> vehicles,
    required String? selectedTractorPlate,
    Map<String, String> occupiedPlatesByDriver = const {},
    String? currentDriverUid,
  }) {
    final normTractor = normalizePlate(selectedTractorPlate);
    final normOccupied = <String, String>{};
    for (final entry in occupiedPlatesByDriver.entries) {
      final k = normalizePlate(entry.key);
      if (k.isNotEmpty) normOccupied[k] = entry.value;
    }

    int linkRank(VehicleModel t) {
      final linked = normalizePlate(t.tractoVinculadoPatente);
      if (normTractor.isNotEmpty && linked == normTractor) return 0;
      if (linked.isEmpty) return 1;
      return 2;
    }

    final options = <SmartUnitOption>[];
    for (final t in vehicles) {
      if (!t.isSemirremolque) continue;
      String? blockReason;
      if (t.estadoOperativo == 'en_taller') {
        blockReason = 'En taller';
      } else if (t.estadoOperativo == 'fuera_servicio') {
        blockReason = 'Fuera de servicio';
      } else {
        final occupiedBy = _resolveOccupancyDriver(
          vehicle: t,
          normOccupied: normOccupied,
          currentDriverUid: currentDriverUid,
        );
        if (occupiedBy != null) {
          blockReason = 'En uso por $occupiedBy';
        }
      }
      final linked = normalizePlate(t.tractoVinculadoPatente);
      final inOwnShift = _isOccupiedBySelf(t, currentDriverUid);
      options.add(
        SmartUnitOption(
          vehicle: t,
          isHabitual: normTractor.isNotEmpty && linked == normTractor,
          isAvailable: blockReason == null,
          isInOwnShift: blockReason == null && inOwnShift,
          blockReason: blockReason,
        ),
      );
    }

    options.sort((a, b) {
      if (a.isAvailable != b.isAvailable) return a.isAvailable ? -1 : 1;
      final ra = linkRank(a.vehicle);
      final rb = linkRank(b.vehicle);
      if (ra != rb) return ra.compareTo(rb);
      return a.vehicle.patente.compareTo(b.vehicle.patente);
    });

    return options;
  }

  /// Prioriza ramplas disponibles (`tipoUnidad == 'semirremolque'` y no ocupadas por otro conductor — `CNT-036`):
  /// 1) Vinculada al tracto seleccionado (`tractoVinculadoPatente`).
  /// 2) Pool / Relevos (sin vinculación fija).
  /// 3) Otras ramplas disponibles.
  static List<VehicleModel> sortTrailersForTractor({
    required List<VehicleModel> vehicles,
    required String? selectedTractorPlate,
    Map<String, String> occupiedPlatesByDriver = const {},
    String? currentDriverUid,
  }) {
    return sortTrailerOptions(
      vehicles: vehicles,
      selectedTractorPlate: selectedTractorPlate,
      occupiedPlatesByDriver: occupiedPlatesByDriver,
      currentDriverUid: currentDriverUid,
    ).where((o) => o.isAvailable).map((o) => o.vehicle).toList();
  }

  /// Valida formato ISO 6346 obligatorio (`4 letras + 7 dígitos` + dígito verificador).
  static String? validateExportContainer(String? input) {
    return ContainerValidator.validateRequired(input);
  }
}

/// Selector inteligente reutilizable para Cabina Conductor (Inicio de Jornada y Viaje Manual).
class SmartUnitSelector extends StatelessWidget {
  final List<VehicleModel> vehicles;
  final String? habitualPlate;
  final Map<String, String> occupiedPlatesByDriver;
  final String? currentDriverUid;
  final String? selectedTractorPlate;
  final String? selectedTrailerPlate;
  final bool showTrailerSelector;
  final void Function(VehicleModel? tractor, VehicleModel? trailer) onChanged;

  const SmartUnitSelector({
    super.key,
    required this.vehicles,
    required this.habitualPlate,
    this.occupiedPlatesByDriver = const {},
    this.currentDriverUid,
    required this.selectedTractorPlate,
    this.selectedTrailerPlate,
    this.showTrailerSelector = true,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.heirlogColors;
    final options = SmartUnitSelectorLogic.sortMotorizedUnits(
      vehicles: vehicles,
      habitualPlate: habitualPlate,
      occupiedPlatesByDriver: occupiedPlatesByDriver,
      currentDriverUid: currentDriverUid,
    );

    final normSelected = SmartUnitSelectorLogic.normalizePlate(selectedTractorPlate);
    final selectedTractor = options
        .where((o) =>
            o.isAvailable &&
            SmartUnitSelectorLogic.normalizePlate(o.vehicle.patente) == normSelected)
        .map((o) => o.vehicle)
        .firstOrNull;

    final trailerOptions = showTrailerSelector
        ? SmartUnitSelectorLogic.sortTrailerOptions(
            vehicles: vehicles,
            selectedTractorPlate: selectedTractor?.patente ?? selectedTractorPlate,
            occupiedPlatesByDriver: occupiedPlatesByDriver,
            currentDriverUid: currentDriverUid,
          )
        : const <SmartUnitOption>[];
    final availableTrailers = trailerOptions
        .where((o) => o.isAvailable)
        .map((o) => o.vehicle)
        .toList();

    final normTrailer = SmartUnitSelectorLogic.normalizePlate(selectedTrailerPlate);
    final selectedTrailer = availableTrailers
        .where((t) => SmartUnitSelectorLogic.normalizePlate(t.patente) == normTrailer)
        .firstOrNull;

    final availableCount = options.where((o) => o.isAvailable).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              child: Text(
                'UNIDAD MOTORIZADA',
                style: TextStyle(
                  color: colors.textMuted,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.0,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (options.length > 1)
              Flexible(
                child: Text(
                  'Cambiar unidad ($availableCount disponibles)',
                  style: TextStyle(
                    color: colors.accentDeep,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (options.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: colors.warningSoft,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: colors.warning.withValues(alpha: 0.45)),
            ),
            child: Text(
              'No hay tractocamiones registrados para tu empresa. Solicita al administrador cargar la flota.',
              style: TextStyle(color: colors.warning, fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          )
        else
          ...options.map((opt) {
            final v = opt.vehicle;
            final isSelected = normSelected.isNotEmpty &&
                SmartUnitSelectorLogic.normalizePlate(v.patente) == normSelected;
            final badges = VehicleSpecCatalog.buildVehicleSpecBadges(v);
            final brandModel = '${v.marca ?? ''} ${v.modelo ?? ''}'.trim();

            return Container(
              margin: const EdgeInsets.only(bottom: 8),
              decoration: BoxDecoration(
                color: isSelected
                    ? colors.accentSoft
                    : (opt.isAvailable ? colors.surfaceElevated : colors.inputFill),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: isSelected
                      ? colors.accent
                      : (opt.isAvailable
                          ? colors.border
                          : colors.danger.withValues(alpha: 0.35)),
                  width: isSelected ? 1.5 : 1,
                ),
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: opt.isAvailable
                    ? () {
                        // Al cambiar tracto, preseleccionamos su rampla vinculada si existe
                        final nextTrailers = SmartUnitSelectorLogic.sortTrailersForTractor(
                          vehicles: vehicles,
                          selectedTractorPlate: v.patente,
                          occupiedPlatesByDriver: occupiedPlatesByDriver,
                          currentDriverUid: currentDriverUid,
                        );
                        final linked = nextTrailers
                            .where((t) =>
                                SmartUnitSelectorLogic.normalizePlate(t.tractoVinculadoPatente) ==
                                SmartUnitSelectorLogic.normalizePlate(v.patente))
                            .firstOrNull;
                        onChanged(v, linked ?? selectedTrailer);
                      }
                    : null,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Icon(
                            opt.isAvailable
                                ? (isSelected ? Icons.radio_button_checked : Icons.radio_button_off)
                                : Icons.lock_outline_rounded,
                            size: 18,
                            color: opt.isAvailable
                                ? (isSelected ? colors.accent : colors.textMuted)
                                : colors.danger,
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? colors.accent
                                  : colors.inputFill,
                              borderRadius: BorderRadius.circular(6),
                              border: isSelected ? null : Border.all(color: colors.border),
                            ),
                            child: Text(
                              v.patente.toUpperCase(),
                              style: TextStyle(
                                color: isSelected
                                    ? colors.onAccent
                                    : (opt.isAvailable ? colors.textPrimary : colors.textMuted),
                                fontSize: 13,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 0.8,
                              ),
                            ),
                          ),
                          if (opt.isInOwnShift)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: colors.successSoft,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: colors.success.withValues(alpha: 0.45)),
                              ),
                              child: Text(
                                'Tu equipo en jornada',
                                style: TextStyle(
                                  color: colors.success,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          if (opt.isHabitual)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: colors.accentSoft,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: colors.accent.withValues(alpha: 0.5)),
                              ),
                              child: Text(
                                'Unidad habitual',
                                style: TextStyle(
                                  color: colors.accentDeep,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                        ],
                      ),
                      if (brandModel.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        Padding(
                          padding: const EdgeInsets.only(left: 26),
                          child: Text(
                            brandModel,
                            style: TextStyle(
                              color: opt.isAvailable ? colors.textSecondary : colors.textMuted,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                      if (!opt.isAvailable && opt.blockReason != null) ...[
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Icon(Icons.warning_amber_rounded, size: 13, color: colors.danger),
                            const SizedBox(width: 5),
                            Expanded(
                              child: Text(
                                'Bloqueada · ${opt.blockReason}',
                                style: TextStyle(
                                  color: colors.danger,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                      if (badges.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 5,
                          children: badges
                              .map(
                                (b) => Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                                  decoration: BoxDecoration(
                                    color: colors.inputFill,
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(color: colors.border),
                                  ),
                                  child: Text(
                                    b,
                                    style: TextStyle(
                                      color: colors.textSecondary,
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              )
                              .toList(),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          }),

        if (options.length == 1)
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 4),
            child: Text(
              '1 unidad motorizada registrada en la flota',
              style: TextStyle(color: colors.textMuted, fontSize: 11),
            ),
          ),

        // ── SELECTOR OPCIONAL DE SEMIRREMOLQUE / RAMPLA ──
        if (showTrailerSelector) ...[
          const SizedBox(height: 12),
          Text(
            'SEMIRREMOLQUE / RAMPLA (OPCIONAL)',
            style: TextStyle(
              color: colors.textMuted,
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.0,
            ),
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<String?>(
            isExpanded: true,
            initialValue: selectedTrailer?.patente,
            dropdownColor: colors.cardBg,
            style: TextStyle(color: colors.textPrimary, fontSize: 13),
            decoration: InputDecoration(
              filled: true,
              fillColor: colors.inputFill,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: colors.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: colors.border),
              ),
            ),
            items: [
              DropdownMenuItem<String?>(
                value: null,
                child: Text(
                  'Sin semirremolque (Solo tracto / Tránsito)',
                  style: TextStyle(color: colors.textSecondary),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              ...trailerOptions.map((opt) {
                final t = opt.vehicle;
                final linked = SmartUnitSelectorLogic.normalizePlate(t.tractoVinculadoPatente);
                final isLinked = normSelected.isNotEmpty && linked == normSelected;
                final tag = !opt.isAvailable
                    ? (opt.blockReason ?? 'No disponible')
                    : (opt.isInOwnShift
                        ? 'En tu turno'
                        : (isLinked
                            ? 'Vinculada'
                            : (linked.isEmpty ? 'Pool / Relevos' : 'De ${t.tractoVinculadoPatente}')));
                final sub = t.subtipoRampla ?? 'Rampla';
                return DropdownMenuItem<String?>(
                  value: opt.isAvailable ? t.patente : '__BLOCKED_${t.patente}',
                  enabled: opt.isAvailable,
                  child: Text(
                    '${t.patente} · $sub ($tag)',
                    style: TextStyle(
                      color: opt.isAvailable ? colors.textPrimary : colors.danger.withValues(alpha: 0.8),
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                );
              }),
            ],
            onChanged: (patente) {
              if (patente != null && patente.startsWith('__BLOCKED_')) return;
              final next = availableTrailers.where((t) => t.patente == patente).firstOrNull;
              onChanged(selectedTractor, next);
            },
          ),
          if (selectedTrailer != null) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 5,
              children: VehicleSpecCatalog.buildVehicleSpecBadges(selectedTrailer)
                  .map(
                    (b) => Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                      decoration: BoxDecoration(
                        color: colors.accentSoft,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: colors.accent.withValues(alpha: 0.35)),
                      ),
                      child: Text(
                        b,
                        style: TextStyle(
                          color: colors.accentDeep,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ],
        ],
      ],
    );
  }
}

