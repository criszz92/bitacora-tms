import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart' hide Path;
import '../../../../core/services/location_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/app_logger.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/road_infrastructure_detector.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../admin/data/repositories/infraestructura_repository.dart';
import '../../../admin/domain/models/infraestructura_vial_model.dart';
import '../../../admin/domain/services/modogps_service.dart';
import '../../../trips/data/repositories/trip_repository.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../../trips/domain/services/container_validator.dart';
import '../../../trips/domain/services/distance_service.dart';
import '../../../trips/presentation/providers/trip_provider.dart';

class DetectedTollPass {
  final String id;
  final PuntoInfraestructuraModel peaje;
  final DateTime passTime;
  final double distanceMeters;
  final bool isFromGps;
  bool isSelected;
  final bool isAlreadySaved;
  final TextEditingController amountController;

  DetectedTollPass({
    required this.id,
    required this.peaje,
    required this.passTime,
    required this.distanceMeters,
    this.isFromGps = true,
    this.isSelected = true,
    this.isAlreadySaved = false,
    required double initialAmount,
  }) : amountController = TextEditingController(
          text: initialAmount > 0 ? initialAmount.toInt().toString() : '0',
        );

  double get amount => NumberUtils.parseClpInt(amountController.text)?.toDouble() ?? 0.0;

  void dispose() {
    amountController.dispose();
  }
}

class EndTripDialog extends ConsumerStatefulWidget {
  final TripModel trip;
  final String targetPlate;

  const EndTripDialog({
    super.key,
    required this.trip,
    required this.targetPlate,
  });

  /// Resuelve la tarifa de peaje aplicable según `vehicle.categoriaPeaje` (`CNT-036`):
  /// - `'camion_2_ejes'` prioriza `tarifaCamionSimple`.
  /// - `'camion_mas_2_ejes'` (o sin vehículo) prioriza `tarifaCamionPesado`.
  static double resolveTarifaForVehicle(
    PuntoInfraestructuraModel peaje,
    VehicleModel? vehicle,
  ) {
    if (vehicle?.categoriaPeaje == 'camion_2_ejes') {
      return peaje.tarifaCamionSimple ?? peaje.tarifaCamionPesado ?? 0.0;
    }
    return peaje.tarifaCamionPesado ?? peaje.tarifaCamionSimple ?? 0.0;
  }

  @override
  ConsumerState<EndTripDialog> createState() => EndTripDialogState();
}

class EndTripDialogState extends ConsumerState<EndTripDialog> {
  late final TextEditingController _guideCtrl;
  late final TextEditingController _kmCtrl;
  late final TextEditingController _containerCtrl;
  final _formKey = GlobalKey<FormState>();

  bool _isLoadingGps = true;
  bool _isLoadingTolls = true;
  double? _gpsKm;
  double? _suggestedTheoreticalKm;
  bool _isFinalizing = false;
  String? _offlineRetryMessage;

  List<DetectedTollPass> _detectedTolls = [];
  List<PuntoInfraestructuraModel> _allAvailablePeajes = [];
  List<ExpenseModel> _existingTripTolls = [];

  VehicleModel? _resolveCurrentVehicle() {
    final vehicles = ref.read(vehiclesProvider).value ?? const <VehicleModel>[];
    final targetKey = widget.trip.vehicleId ?? widget.targetPlate;
    return vehicles
        .where((v) => v.isTractocamion && TmsBackbone.matchesVehicle(targetKey, v))
        .firstOrNull;
  }

  bool get _isRelayedTrip =>
      widget.trip.relevoInicioAt != null ||
      (widget.trip.tramosRelevo != null && widget.trip.tramosRelevo!.isNotEmpty);

  DateTime get _effectiveIntervalStart {
    if (widget.trip.relevoInicioAt != null) {
      return widget.trip.relevoInicioAt!;
    }
    final relays = widget.trip.tramosRelevo;
    if (relays != null && relays.isNotEmpty) {
      final activeLeg = relays.where((m) => m['estadoTramo'] == 'en_curso_relevo').firstOrNull;
      final candidate = activeLeg ?? relays.last;
      final parsed = TmsBackbone.parseNullableDate(candidate['fechaRelevo']);
      if (parsed != null) return parsed;
    }
    return widget.trip.startDate;
  }

  double get _kmTramoA {
    final relays = widget.trip.tramosRelevo;
    if (relays == null || relays.isEmpty) return 0.0;
    double sum = 0.0;
    for (final leg in relays) {
      if (leg['estadoTramo'] == 'cerrado_relevo') {
        sum += (leg['kmRecorridos'] as num?)?.toDouble() ?? 0.0;
      }
    }
    return sum;
  }

  bool get _isCargaGeneralTrip =>
      widget.trip.tipoOperacion == TripModel.opCargaGeneral ||
      widget.trip.isMantenimiento;

  bool get _isExportacionOperativa =>
      widget.trip.tipoOperacion == TripModel.opExportacion &&
      widget.trip.isOperativo;

  bool get _requiresGuideOnClose => widget.trip.isOperativo;

  @override
  void initState() {
    super.initState();
    _guideCtrl = TextEditingController(text: widget.trip.guideNumber ?? '');
    _containerCtrl = TextEditingController(
      text: _isCargaGeneralTrip ? '' : (widget.trip.containerNumber ?? ''),
    );
    _kmCtrl = TextEditingController(
      text: (!_isRelayedTrip && widget.trip.totalKm != null && widget.trip.totalKm! > 0)
          ? widget.trip.totalKm!.toStringAsFixed(1)
          : '',
    );
    _queryGpsAndTolls();
  }

  @override
  void dispose() {
    _guideCtrl.dispose();
    _kmCtrl.dispose();
    _containerCtrl.dispose();
    for (final t in _detectedTolls) {
      t.dispose();
    }
    super.dispose();
  }

  double get _totalValidatedTolls {
    double total = 0.0;
    for (final toll in _detectedTolls) {
      if (toll.isSelected && !toll.isAlreadySaved) {
        total += toll.amount;
      }
    }
    return total;
  }

  Future<void> _queryGpsAndTolls() async {
    if (!mounted) return;
    setState(() {
      _isLoadingGps = true;
      _isLoadingTolls = true;
    });

    try {
      final modoGps = ref.read(modoGpsServiceProvider);
      final activeShift = ref.read(activeShiftProvider).value;
      final endTime = widget.trip.endDate ?? DateTime.now();
      final startTime = _effectiveIntervalStart;

      // 1. Cargar catálogo universal de peajes (con timeout corto offline-safe)
      try {
        final infraRepo = ref.read(infraestructuraRepositoryProvider);
        final puntos = await infraRepo
            .getPuntos(soloActivos: true)
            .timeout(const Duration(seconds: 4));
        _allAvailablePeajes = puntos.where((p) => p.tipo == TipoPuntoInfraestructura.peaje).toList();
      } catch (e) {
        AppLogger.e('[Peajes] Error cargando catálogo de peajes', e);
      }

      // 2. Cargar peajes existentes del propio chofer para este viaje usando el índice compuesto
      //    `gastos (idEmpresa ASC, idChofer ASC, date DESC)` compatible con rules (isOwner + isSameEmpresa).
      List<ExpenseModel> existingTolls = const [];
      try {
        final targetEmpresa =
            widget.trip.idEmpresa.isNotEmpty ? widget.trip.idEmpresa : (activeShift?.idEmpresa ?? '');
        final targetChofer = widget.trip.idChofer;
        if (targetEmpresa.isNotEmpty && targetChofer.isNotEmpty) {
          existingTolls = await ref
              .read(tripRepositoryProvider)
              .getDriverTollsForTrip(
                idEmpresa: targetEmpresa,
                idChofer: targetChofer,
                since: widget.trip.startDate,
                tripId: widget.trip.id,
                idJornada: widget.trip.idJornada,
              )
              .timeout(const Duration(seconds: 4));
        }
      } catch (e) {
        AppLogger.e('[Peajes] Error consultando gastos existentes', e);
      }
      _existingTripTolls = existingTolls;
      final matchedVehicle = _resolveCurrentVehicle();

      // 3. Consultar intervalo GPS con timeout estricto de 6 s (`PRF-025`) y fallback automático a tabla/manual
      final resolvedEmpresa =
          widget.trip.idEmpresa.isNotEmpty ? widget.trip.idEmpresa : activeShift?.idEmpresa;
      final hTrip = await modoGps
          .fetchTripInterval(
            plate: widget.targetPlate,
            startTime: startTime,
            endTime: endTime,
            idEmpresa: resolvedEmpresa,
          )
          .timeout(const Duration(seconds: 6), onTimeout: () => null);

      if (hTrip != null && hTrip.totalDistanceKm > 0) {
        _gpsKm = hTrip.totalDistanceKm;
        _kmCtrl.text = _gpsKm!.toStringAsFixed(1);
      } else {
        final distSvc = ref.read(distanceServiceProvider);
        final theoretical = distSvc.lookupKm(widget.trip.client, widget.trip.destination);
        if (theoretical != null) {
          _suggestedTheoreticalKm = theoretical;
          if (_kmCtrl.text.isEmpty) {
            _kmCtrl.text = theoretical.toStringAsFixed(0);
          }
        }
      }

      // 4. Cruzar puntos de ruta GPS con catálogo de peajes
      if (hTrip != null && hTrip.points.isNotEmpty && _allAvailablePeajes.isNotEmpty) {
        const distanceCalc = Distance();
        final detected = <DetectedTollPass>[];

        // Lista de candidatos potenciales con distancia y punto exacto de cruce
        final candidatePasses = <DetectedTollPass>[];

        for (final peaje in _allAvailablePeajes) {
          final peajeLatLng = LatLng(peaje.lat, peaje.lng);

          // Radio adaptativo:
          // Peajes Laterales: radio estricto de 18m para no atrapar el camión que viaja por la autopista central
          // Peajes Troncales: radio de 45m para cubrir las pistas de la calzada
          final maxRadius = RoadInfrastructureDetector.getOptimalDetectionRadius(
            tipoCode: peaje.tipo.code,
            subtipo: peaje.subtipo,
            radioConfigurado: peaje.radioMetros,
          );

          DateTime? lastDetectionTime;
          double minDistanceInPass = double.infinity;
          DateTime bestPointTime = peaje.createdAt;

          for (int ptIdx = 0; ptIdx < hTrip.points.length; ptIdx++) {
            final pt = hTrip.points[ptIdx];
            final distM = ptIdx > 0
                ? RoadInfrastructureDetector.calculateDistanceToSegmentMeters(
                    peajeLatLng,
                    hTrip.points[ptIdx - 1].position,
                    pt.position,
                  )
                : distanceCalc.as(LengthUnit.Meter, peajeLatLng, pt.position);

            if (distM <= maxRadius) {
              // Calcular rumbo del camión evitando jitter si el punto anterior está muy cerca (< 15m)
              double? ptBearing;
              for (int back = ptIdx - 1; back >= 0; back--) {
                final prevPt = hTrip.points[back];
                if (RoadInfrastructureDetector.calculateDistanceMeters(prevPt.position, pt.position) >= 15.0) {
                  ptBearing = RoadInfrastructureDetector.calculateBearing(prevPt.position, pt.position);
                  break;
                }
              }
              if (ptBearing == null && ptIdx < hTrip.points.length - 1) {
                for (int fwd = ptIdx + 1; fwd < hTrip.points.length; fwd++) {
                  final nextPt = hTrip.points[fwd];
                  if (RoadInfrastructureDetector.calculateDistanceMeters(pt.position, nextPt.position) >= 15.0) {
                    ptBearing = RoadInfrastructureDetector.calculateBearing(pt.position, nextPt.position);
                    break;
                  }
                }
              }

              // Validar concordancia de sentido (Norte a Sur vs Sur a Norte, etc.)
              if (!RoadInfrastructureDetector.matchesDirection(truckHeading: ptBearing, sentidoPunto: peaje.sentido)) {
                continue;
              }

              if (lastDetectionTime == null || pt.timestamp.difference(lastDetectionTime).inMinutes.abs() > 20) {
                if (lastDetectionTime != null && minDistanceInPass < double.infinity) {
                  final defaultAmount = EndTripDialog.resolveTarifaForVehicle(peaje, matchedVehicle);
                  candidatePasses.add(DetectedTollPass(
                    id: 'pass-${peaje.id}-${bestPointTime.millisecondsSinceEpoch}',
                    peaje: peaje,
                    passTime: bestPointTime,
                    distanceMeters: minDistanceInPass,
                    isAlreadySaved: false,
                    isSelected: true,
                    initialAmount: defaultAmount,
                  ));
                }
                lastDetectionTime = pt.timestamp;
                minDistanceInPass = distM;
                bestPointTime = pt.timestamp;
              } else {
                if (distM < minDistanceInPass) {
                  minDistanceInPass = distM;
                  bestPointTime = pt.timestamp;
                }
              }
            }
          }

          if (lastDetectionTime != null && minDistanceInPass < double.infinity) {
            final defaultAmount = EndTripDialog.resolveTarifaForVehicle(peaje, matchedVehicle);
            candidatePasses.add(DetectedTollPass(
              id: 'pass-${peaje.id}-${bestPointTime.millisecondsSinceEpoch}',
              peaje: peaje,
              passTime: bestPointTime,
              distanceMeters: minDistanceInPass,
              isAlreadySaved: false,
              isSelected: true,
              initialAmount: defaultAmount,
            ));
          }
        }

        // DESEMPATE DE CASILLAS PARALELAS (Nearest Gate Competition):
        // Si dos casetas de peaje (ej. Cabrero Norte vs Sur, o Puente Industrial) fueron detectadas
        // en una misma ventana de tiempo (< 3 minutos), nos quedamos con la que tuvo menor distancia física
        // al camión (la pista exacta por la que circulaba).
        candidatePasses.sort((a, b) => a.passTime.compareTo(b.passTime));

        for (final cand in candidatePasses) {
          final conflictingIdx = detected.indexWhere((existing) {
            final diffSec = cand.passTime.difference(existing.passTime).inSeconds.abs();
            return diffSec < 180; // Misma ventana de paso
          });

          if (conflictingIdx >= 0) {
            final existing = detected[conflictingIdx];
            // Si el nuevo candidato está físicamente más cerca de la calzada que el anterior, lo reemplaza
            if (cand.distanceMeters < existing.distanceMeters) {
              detected[conflictingIdx] = cand;
            }
          } else {
            detected.add(cand);
          }
        }

        detected.sort((a, b) => a.passTime.compareTo(b.passTime));

        // Deduplicación 1-a-1 contra peajes ya guardados (permite ida y vuelta > 20 min / distinto sentido
        // y evita duplicar un peaje manual registrado previamente durante el mismo viaje — CNT-036).
        final matchedExistingIds = <String>{};
        final reconciled = <DetectedTollPass>[];
        for (final pass in detected) {
          final fp = ExpenseModel.buildPeajeFingerprint(
            tripId: widget.trip.id,
            idJornada: widget.trip.idJornada,
            plazaOrDescription: pass.peaje.nombre,
            sentido: pass.peaje.sentido,
            passTime: pass.passTime,
            amount: pass.amount,
            includeTimeBucket: true,
          );
          final probe = ExpenseModel(
            id: pass.id,
            idEmpresa: widget.trip.idEmpresa,
            idChofer: widget.trip.idChofer,
            idJornada: widget.trip.idJornada,
            tripId: widget.trip.id,
            amount: pass.amount,
            type: 'Peaje',
            date: pass.passTime,
            description: 'Peaje: ${pass.peaje.nombre}',
            status: 'Pendiente',
            isExento: true,
            tipoDocumento: ExpenseModel.docComprobantePeaje,
            peajeFingerprint: fp,
          );
          final dup = TripRepository.findDuplicateToll(
            candidate: probe,
            existingTolls: existingTolls,
            sentido: pass.peaje.sentido,
            isGpsPass: true,
            alreadyMatchedIds: matchedExistingIds,
          );
          if (dup != null) {
            matchedExistingIds.add(dup.id);
            final savedPass = DetectedTollPass(
              id: pass.id,
              peaje: pass.peaje,
              passTime: pass.passTime,
              distanceMeters: pass.distanceMeters,
              isFromGps: pass.isFromGps,
              isAlreadySaved: true,
              isSelected: false,
              initialAmount: pass.amount,
            );
            pass.dispose();
            reconciled.add(savedPass);
          } else {
            reconciled.add(pass);
          }
        }

        for (final t in _detectedTolls) {
          t.dispose();
        }
        _detectedTolls = reconciled;
      }
    } catch (e) {
      AppLogger.e('[FinalizarViaje] Error en telemetría o peajes', e);
      final distSvc = ref.read(distanceServiceProvider);
      final theoretical = distSvc.lookupKm(widget.trip.client, widget.trip.destination);
      if (theoretical != null && _kmCtrl.text.isEmpty) {
        _suggestedTheoreticalKm = theoretical;
        _kmCtrl.text = theoretical.toStringAsFixed(0);
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoadingGps = false;
          _isLoadingTolls = false;
        });
      }
    }
  }

  void _showAddManualTollDialog() {
    final nameCtrl = TextEditingController();
    final amountCtrl = TextEditingController();
    PuntoInfraestructuraModel? selectedFromCatalog;

    showDialog(
      context: context,
      builder: (ctx) {
        final colors = ctx.heirlogColors;
        return StatefulBuilder(
          builder: (ctx, setDlgState) => AlertDialog(
            backgroundColor: colors.cardBg,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: colors.border),
            ),
            title: Row(
              children: [
                Icon(Icons.add_road, color: colors.accent, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Agregar Peaje al Viaje',
                    style: TextStyle(color: colors.textPrimary, fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Seleccionar del Catálogo de Peajes:', style: TextStyle(color: colors.textSecondary, fontSize: 12)),
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: colors.inputFill,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: colors.border),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<PuntoInfraestructuraModel?>(
                        isExpanded: true,
                        dropdownColor: colors.cardBg,
                        value: selectedFromCatalog,
                        hint: Text('Elegir peaje registrado...', style: TextStyle(color: colors.textMuted, fontSize: 13)),
                        items: [
                          DropdownMenuItem(
                            value: null,
                            child: Text('Otro (Ingreso manual libre)', style: TextStyle(color: colors.info, fontSize: 13)),
                          ),
                          ..._allAvailablePeajes.map((p) => DropdownMenuItem(
                                value: p,
                                child: Text(
                                  '${p.nombre} (${p.ruta})',
                                  style: TextStyle(color: colors.textPrimary, fontSize: 13),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              )),
                        ],
                        onChanged: (val) {
                          setDlgState(() {
                            selectedFromCatalog = val;
                            if (val != null) {
                              nameCtrl.text = val.nombre;
                              final rate = EndTripDialog.resolveTarifaForVehicle(val, _resolveCurrentVehicle());
                              if (rate > 0) amountCtrl.text = rate.toInt().toString();
                            }
                          });
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: nameCtrl,
                    style: TextStyle(color: colors.textPrimary, fontSize: 13),
                    decoration: InputDecoration(
                      labelText: 'Nombre del Peaje',
                      labelStyle: TextStyle(color: colors.textSecondary, fontSize: 12),
                      filled: true,
                      fillColor: colors.inputFill,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: colors.border)),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: amountCtrl,
                    keyboardType: TextInputType.number,
                    style: TextStyle(color: colors.textPrimary, fontSize: 14, fontWeight: FontWeight.bold),
                    decoration: InputDecoration(
                      labelText: 'Monto a Rendir (\$)',
                      labelStyle: TextStyle(color: colors.textSecondary, fontSize: 12),
                      prefixText: '\$ ',
                      prefixStyle: TextStyle(color: colors.accentDeep),
                      filled: true,
                      fillColor: colors.inputFill,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: colors.border)),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text('Cancelar', style: TextStyle(color: colors.textSecondary)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: colors.accent, foregroundColor: colors.onAccent),
              onPressed: () {
                final name = nameCtrl.text.trim();
                final amount = NumberUtils.parseClpInt(amountCtrl.text)?.toDouble() ?? 0.0;
                if (name.isEmpty) return;

                final model = selectedFromCatalog ??
                    PuntoInfraestructuraModel(
                      id: 'manual-${DateTime.now().millisecondsSinceEpoch}',
                      nombre: name,
                      tipo: TipoPuntoInfraestructura.peaje,
                      subtipo: 'Manual',
                      ruta: '',
                      lat: 0.0,
                      lng: 0.0,
                      radioMetros: 0,
                      sentido: 'Bidireccional',
                      creadoPor: 'CONDUCTOR',
                      createdAt: DateTime.now(),
                    );

                final now = DateTime.now();
                final probe = ExpenseModel(
                  id: 'manual-${now.millisecondsSinceEpoch}',
                  idEmpresa: widget.trip.idEmpresa,
                  idChofer: widget.trip.idChofer,
                  idJornada: widget.trip.idJornada,
                  tripId: widget.trip.id,
                  amount: amount,
                  type: 'Peaje',
                  date: now,
                  description: 'Peaje: $name',
                  status: 'Pendiente',
                  isExento: true,
                  tipoDocumento: ExpenseModel.docComprobantePeaje,
                );
                final dup = TripRepository.findDuplicateToll(
                  candidate: probe,
                  existingTolls: _existingTripTolls,
                  sentido: model.sentido,
                  isGpsPass: false,
                );
                if (dup != null) {
                  Navigator.pop(ctx);
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(TollSaveResult.duplicateNotice),
                      backgroundColor: Colors.amber,
                    ),
                  );
                  return;
                }

                final newPass = DetectedTollPass(
                  id: 'manual-${now.millisecondsSinceEpoch}',
                  peaje: model,
                  passTime: now,
                  distanceMeters: 0,
                  isFromGps: false,
                  isSelected: true,
                  initialAmount: amount,
                );

                setState(() {
                  _detectedTolls.add(newPass);
                });

                Navigator.pop(ctx);
              },
              child: const Text('AGREGAR', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      );
      },
    ).whenComplete(() {
      nameCtrl.dispose();
      amountCtrl.dispose();
    });
  }

  Widget _buildTollsSection() {
    final currencyFmt = NumberFormat.currency(locale: 'es_CL', symbol: '\$', decimalDigits: 0);
    final colors = context.heirlogColors;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                Icon(Icons.toll_outlined, size: 16, color: colors.accentDeep),
                const SizedBox(width: 6),
                Text(
                  'Peajes en Ruta',
                  style: TextStyle(color: colors.textPrimary, fontSize: 13, fontWeight: FontWeight.bold),
                ),
                if (_detectedTolls.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(
                      color: colors.accentSoft,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '${_detectedTolls.length}',
                      style: TextStyle(color: colors.accentDeep, fontSize: 11, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ],
            ),
            if (_isLoadingTolls)
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2, color: colors.accent),
              ),
          ],
        ),
        const SizedBox(height: 6),

        if (_isLoadingTolls)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: colors.warningSoft,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: colors.warning.withValues(alpha: 0.3)),
            ),
            child: Row(
              children: [
                Icon(Icons.search, size: 14, color: colors.warning),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Identificando pasadas por peajes...',
                    style: TextStyle(color: colors.warning, fontSize: 11),
                  ),
                ),
              ],
            ),
          )
        else if (_detectedTolls.isEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: colors.surfaceElevated,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: colors.border),
            ),
            child: Row(
              children: [
                Icon(Icons.toll_outlined, size: 16, color: colors.textMuted),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Sin pasadas por peajes detectadas en este tramo.',
                    style: TextStyle(color: colors.textSecondary, fontSize: 11),
                  ),
                ),
                InkWell(
                  onTap: _showAddManualTollDialog,
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.add, size: 14, color: colors.accentDeep),
                        const SizedBox(width: 2),
                        Text('Agregar', style: TextStyle(color: colors.accentDeep, fontSize: 11, fontWeight: FontWeight.bold)),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          )
        else ...[
          ..._detectedTolls.map((toll) {
            return Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: toll.isAlreadySaved
                    ? colors.successSoft
                    : (toll.isSelected ? colors.surfaceElevated : colors.inputFill),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: toll.isAlreadySaved
                      ? colors.success.withValues(alpha: 0.4)
                      : (toll.isSelected ? colors.accent.withValues(alpha: 0.45) : colors.border),
                ),
              ),
              child: Row(
                children: [
                  if (toll.isAlreadySaved)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Icon(Icons.check_circle, size: 18, color: colors.success),
                    )
                  else
                    SizedBox(
                      width: 28,
                      height: 28,
                      child: Checkbox(
                        value: toll.isSelected,
                        activeColor: colors.accent,
                        checkColor: colors.onAccent,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                        visualDensity: VisualDensity.compact,
                        onChanged: (val) {
                          setState(() {
                            toll.isSelected = val ?? false;
                          });
                        },
                      ),
                    ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                toll.peaje.nombre,
                                style: TextStyle(
                                  color: toll.isSelected ? colors.textPrimary : colors.textMuted,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  decoration: toll.isSelected ? null : TextDecoration.lineThrough,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (toll.isAlreadySaved)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                decoration: BoxDecoration(
                                  color: colors.successSoft,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text('Ya registrado', style: TextStyle(color: colors.success, fontSize: 9.5, fontWeight: FontWeight.bold)),
                              ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          toll.isAlreadySaved
                              ? TollSaveResult.duplicateNotice
                              : (toll.isFromGps
                                  ? '${toll.peaje.ruta.isNotEmpty ? "${toll.peaje.ruta} • " : ""}🛰️ ${DateFormat('HH:mm').format(toll.passTime)} hrs (~${toll.distanceMeters.toStringAsFixed(0)}m)'
                                  : '${toll.peaje.ruta.isNotEmpty ? "${toll.peaje.ruta} • " : ""}✍️ Agregado manual'),
                          style: TextStyle(
                            color: toll.isAlreadySaved ? colors.success : colors.textSecondary,
                            fontSize: 10.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 82,
                    child: TextFormField(
                      controller: toll.amountController,
                      enabled: toll.isSelected && !toll.isAlreadySaved,
                      keyboardType: TextInputType.number,
                      style: TextStyle(
                        color: toll.isSelected ? colors.accentDeep : colors.textMuted,
                        fontSize: 12.5,
                        fontWeight: FontWeight.bold,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        prefixText: '\$ ',
                        prefixStyle: TextStyle(color: colors.textSecondary, fontSize: 11),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                        filled: true,
                        fillColor: colors.inputFill,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide(color: colors.border)),
                        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide(color: colors.accent)),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  if (!toll.isFromGps && !toll.isAlreadySaved)
                    IconButton(
                      icon: Icon(Icons.close, size: 16, color: colors.danger),
                      padding: const EdgeInsets.only(left: 4),
                      constraints: const BoxConstraints(),
                      tooltip: 'Quitar',
                      onPressed: () {
                        setState(() {
                          toll.dispose();
                          _detectedTolls.remove(toll);
                        });
                      },
                    ),
                ],
              ),
            );
          }),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              InkWell(
                onTap: _showAddManualTollDialog,
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
                  child: Row(
                    children: [
                      Icon(Icons.add_circle_outline, size: 14, color: colors.accentDeep),
                      const SizedBox(width: 4),
                      Text('Agregar otro peaje', style: TextStyle(color: colors.accentDeep, fontSize: 11, fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
              ),
              Text(
                'Total: ${currencyFmt.format(_totalValidatedTolls)}',
                style: TextStyle(color: colors.accentDeep, fontWeight: FontWeight.bold, fontSize: 12),
              ),
            ],
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final timeFmt = DateFormat('HH:mm');
    final startTimeStr = timeFmt.format(_effectiveIntervalStart);
    final endTimeStr = timeFmt.format(DateTime.now());
    final colors = context.heirlogColors;

    return AlertDialog(
      backgroundColor: colors.cardBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.border),
      ),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: colors.successSoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.check_circle_outline, color: colors.success, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text('Finalizar Viaje', style: TextStyle(fontWeight: FontWeight.bold, color: colors.textPrimary, fontSize: 18)),
          ),
        ],
      ),
      content: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: colors.surfaceElevated,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: colors.border),
                ),
                child: Row(
                  children: [
                    Icon(Icons.route, size: 14, color: colors.textSecondary),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${widget.trip.origin} ➔ ${widget.trip.destination}',
                        style: TextStyle(color: colors.textPrimary, fontSize: 12, fontWeight: FontWeight.bold),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              if (_offlineRetryMessage != null) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: colors.warningSoft,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: colors.warning.withValues(alpha: 0.65)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.cloud_off_rounded, size: 16, color: colors.warning),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _offlineRetryMessage!,
                          style: TextStyle(
                            color: colors.warning,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            height: 1.3,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
              ],

              if (widget.trip.isBloqueadoPorLiquidacion ||
                  widget.trip.status == 'Cancelado') ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: colors.dangerSoft,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: colors.danger.withValues(alpha: 0.45)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.lock_outline, size: 16, color: colors.danger),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Viaje bloqueado por liquidación/facturación o cancelación. No se puede modificar ni cerrar desde cabina.',
                          style: TextStyle(
                            color: colors.danger,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
              ],

              if (_isRelayedTrip) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: colors.warningSoft,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: colors.warning.withValues(alpha: 0.45)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.swap_horiz_rounded, size: 16, color: colors.warning),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Tramo de relevo (Tramo B): se registran únicamente los KM recorridos desde el relevo ($startTimeStr hrs).',
                          style: TextStyle(
                            color: colors.warning,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
              ],

              // Banner de recomendación GPS
              if (_isLoadingGps)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: colors.infoSoft,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: colors.info.withValues(alpha: 0.35)),
                  ),
                  child: Row(
                    children: [
                      SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: colors.info)),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Consultando KM reales y peajes capturados por GPS...',
                          style: TextStyle(color: colors.info, fontSize: 11.5),
                        ),
                      ),
                    ],
                  ),
                )
              else if (_gpsKm != null && _gpsKm! > 0)
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: colors.successSoft,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: colors.success.withValues(alpha: 0.5)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.satellite_alt, color: colors.success, size: 22),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '🛰️ GPS Detectó: ${_gpsKm!.toStringAsFixed(1)} KM reales',
                              style: TextStyle(color: colors.success, fontWeight: FontWeight.bold, fontSize: 13),
                            ),
                            Text(
                              'Tramo: $startTimeStr ➔ $endTimeStr (${widget.targetPlate})',
                              style: TextStyle(color: colors.textSecondary, fontSize: 11),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: Icon(Icons.refresh, size: 18, color: colors.success),
                        tooltip: 'Recalcular GPS',
                        onPressed: _queryGpsAndTolls,
                      ),
                    ],
                  ),
                )
              else if (_suggestedTheoreticalKm != null)
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: colors.manualBadgeSoft,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: colors.manualBadge.withValues(alpha: 0.4)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.auto_awesome, color: colors.manualBadge, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'KM sugerido por tabla: ${_suggestedTheoreticalKm!.toStringAsFixed(0)} KM',
                          style: TextStyle(color: colors.manualBadge, fontSize: 11, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                )
              else
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: colors.warningSoft,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: colors.warning.withValues(alpha: 0.35)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline, color: colors.warning, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Sin señal GPS en este tramo. Ingrese los KM manualmente.',
                          style: TextStyle(color: colors.warning, fontSize: 11),
                        ),
                      ),
                      IconButton(
                        icon: Icon(Icons.refresh, size: 16, color: colors.warning),
                        onPressed: _queryGpsAndTolls,
                      ),
                    ],
                  ),
                ),

              const SizedBox(height: 14),

              // SECCIÓN DE PEAJES DETECTADOS / VALIDACIÓN
              _buildTollsSection(),

              const SizedBox(height: 16),
              // ARQ-011: Ocultar totalmente Contenedor en Carga General; exigirlo en Exportación
              if (!_isCargaGeneralTrip &&
                  (widget.trip.containerNumber == null ||
                      widget.trip.containerNumber!.trim().isEmpty ||
                      widget.trip.tipoMovimiento == 'retiro_anticipado')) ...[
                TextFormField(
                  controller: _containerCtrl,
                  textCapitalization: TextCapitalization.characters,
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold),
                  decoration: InputDecoration(
                    labelText: _isExportacionOperativa
                        ? 'Nº Contenedor ISO 6346 *'
                        : 'Nº Contenedor Asignado (opcional)',
                    labelStyle: TextStyle(color: colors.info, fontSize: 13),
                    hintText: 'Ej: MSMU3836691',
                    hintStyle: TextStyle(color: colors.textMuted),
                    prefixIcon: Icon(Icons.inventory_2_outlined, color: colors.info, size: 20),
                    filled: true,
                    fillColor: colors.inputFill,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: colors.border)),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: colors.border)),
                  ),
                  validator: (val) => _isExportacionOperativa
                      ? ContainerValidator.validateRequired(val)
                      : ContainerValidator.validate(val),
                ),
                const SizedBox(height: 14),
              ],
              TextFormField(
                controller: _guideCtrl,
                keyboardType: TextInputType.text,
                style: TextStyle(color: colors.textPrimary),
                decoration: InputDecoration(
                  labelText: _requiresGuideOnClose
                      ? (_isCargaGeneralTrip ? 'Nº Guía / Documento *' : 'Nº Guía de Despacho *')
                      : 'Nº Guía de Despacho (opcional)',
                  labelStyle: TextStyle(color: colors.textSecondary, fontSize: 13),
                  hintText: 'Ej: 12345',
                  hintStyle: TextStyle(color: colors.textMuted),
                  filled: true,
                  fillColor: colors.inputFill,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: colors.border)),
                  enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: colors.border)),
                ),
                validator: (val) {
                  if (_requiresGuideOnClose && (val == null || val.trim().isEmpty)) {
                    return 'Ingresa el N° de guía de despacho para cerrar el viaje';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _kmCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                style: TextStyle(color: colors.textPrimary, fontSize: 16, fontWeight: FontWeight.bold),
                decoration: InputDecoration(
                  labelText: _isRelayedTrip
                      ? 'Kilómetros del Tramo B (Relevo)'
                      : 'Kilómetros recorridos',
                  labelStyle: TextStyle(color: colors.textSecondary, fontSize: 13),
                  suffixText: 'KM',
                  suffixStyle: TextStyle(color: colors.success, fontWeight: FontWeight.bold),
                  filled: true,
                  fillColor: _gpsKm != null ? colors.successSoft : colors.inputFill,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: _gpsKm != null ? colors.success : colors.border, width: 1),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: _gpsKm != null ? colors.success : colors.border, width: 1),
                  ),
                ),
                validator: (val) {
                  if (val == null || val.trim().isEmpty) {
                    return 'Ingresa los kilómetros recorridos';
                  }
                  final parsed = NumberUtils.parseClDecimal(val);
                  if (parsed == null || parsed < 0) {
                    return 'Ingresa un valor numérico válido';
                  }
                  return null;
                },
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isFinalizing ? null : () => Navigator.pop(context),
          child: Text('Cancelar', style: TextStyle(color: colors.textSecondary)),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: colors.accent,
            foregroundColor: colors.onAccent,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          onPressed: (_isFinalizing ||
                  widget.trip.isBloqueadoPorLiquidacion ||
                  widget.trip.status == 'Cancelado')
              ? null
              : () async {
                  if (!_formKey.currentState!.validate()) return;
                  final messenger = ScaffoldMessenger.of(context);
                  final nav = Navigator.of(context);

                  setState(() {
                    _isFinalizing = true;
                    _offlineRetryMessage = null;
                  });

                  final parsedKm = NumberUtils.parseClDecimal(_kmCtrl.text) ?? 0.0;
                  final activeShift = ref.read(activeShiftProvider).value;
                  final repo = ref.read(tripRepositoryProvider);

                  try {
                    // Flush no bloqueante de puntos GPS pendientes en background antes de cerrar
                    unawaited(LocationService.flushPendingPoints());

                    // 1. Finalizar viaje y registrar odómetro / guía
                    final isRelay = _isRelayedTrip;
                    final kmTramoA = isRelay ? _kmTramoA : 0.0;
                    await repo.endTripWithGuide(
                      widget.trip.id,
                      _guideCtrl.text.trim(),
                      totalKm: isRelay ? (kmTramoA + parsedKm) : parsedKm,
                      kmTramoB: isRelay ? parsedKm : null,
                      containerNumber: (!_isCargaGeneralTrip && _containerCtrl.text.trim().isNotEmpty)
                          ? ContainerValidator.clean(_containerCtrl.text)
                          : null,
                      vehicleId: widget.trip.vehicleId ?? widget.targetPlate,
                    );

                    // 2. Guardar y conciliar los peajes seleccionados en /gastos (con deduplicación CNT-036)
                    int savedTollsCount = 0;
                    int skippedDuplicatesCount = 0;
                    double totalTollsAmount = 0.0;
                    bool anyTollQueuedOffline = false;

                    for (final toll in _detectedTolls) {
                      if (!toll.isSelected || toll.isAlreadySaved) continue;
                      final tollAmount = toll.amount;
                      if (tollAmount <= 0) continue;

                      final bucket20m = toll.passTime.millisecondsSinceEpoch ~/ (20 * 60 * 1000);
                      final normDir = ExpenseModel.normalizePeajeSentido(toll.peaje.sentido);
                      final dirSuffix = normDir.isNotEmpty ? '-$normDir' : '';
                      final expenseId = 'EXP-TOLL-${widget.trip.id}-${toll.peaje.id}$dirSuffix-$bucket20m';
                      final fingerprint = ExpenseModel.buildPeajeFingerprint(
                        tripId: widget.trip.id,
                        idJornada: widget.trip.idJornada,
                        plazaOrDescription: toll.peaje.nombre,
                        sentido: toll.peaje.sentido,
                        passTime: toll.passTime,
                        amount: tollAmount,
                        includeTimeBucket: toll.isFromGps,
                      );
                      final expense = ExpenseModel(
                        id: expenseId,
                        idEmpresa: activeShift?.idEmpresa ?? widget.trip.idEmpresa,
                        idChofer: widget.trip.idChofer,
                        idJornada: widget.trip.idJornada,
                        tripId: widget.trip.id,
                        amount: tollAmount,
                        type: 'Peaje',
                        litros: null,
                        date: toll.passTime,
                        description: 'Peaje: ${toll.peaje.nombre}${toll.peaje.ruta.isNotEmpty ? ' (${toll.peaje.ruta})' : ''}',
                        status: 'Pendiente',
                        vehicleId: widget.trip.vehicleId ?? widget.targetPlate,
                        isExento: true,
                        tipoDocumento: ExpenseModel.docComprobantePeaje,
                        peajeFingerprint: fingerprint,
                      );

                      final tollResult = await repo.addTollExpenseIfNotDuplicate(
                            expense: expense,
                            sentido: toll.peaje.sentido,
                            isGpsPass: toll.isFromGps,
                            tripStartDate: widget.trip.startDate,
                          );
                      if (repo.lastWriteWasQueuedOffline) {
                        anyTollQueuedOffline = true;
                      }
                      if (tollResult.saved) {
                        savedTollsCount++;
                        totalTollsAmount += tollAmount;
                      } else {
                        skippedDuplicatesCount++;
                      }
                    }

                    nav.pop();

                    final currencyFmt = NumberFormat.currency(locale: 'es_CL', symbol: '\$', decimalDigits: 0);
                    final tollsMsg = savedTollsCount > 0
                        ? ' • $savedTollsCount peajes conciliados (${currencyFmt.format(totalTollsAmount)})'
                        : '';
                    final dupMsg = skippedDuplicatesCount > 0
                        ? ' • $skippedDuplicatesCount peaje(s) ya registrado(s) omitido(s)'
                        : '';
                    final offlineMsg = anyTollQueuedOffline ? ' • Peajes encolados offline' : '';

                    messenger.showSnackBar(
                      SnackBar(
                        content: Text('✓ Viaje cerrado: ${parsedKm.toStringAsFixed(1)} KM$tollsMsg$dupMsg$offlineMsg'),
                        backgroundColor: Colors.green,
                        duration: const Duration(seconds: 4),
                      ),
                    );
                  } on OfflineTransactionRequiredException catch (e) {
                    // Preservar 100% de los datos ingresados en el formulario sin cerrar ni perder información
                    if (mounted) {
                      setState(() {
                        _isFinalizing = false;
                        _offlineRetryMessage = e.message;
                      });
                    }
                  } catch (e) {
                    if (mounted) {
                      setState(() => _isFinalizing = false);
                      messenger.showSnackBar(
                        SnackBar(content: Text('Error al finalizar viaje: $e'), backgroundColor: Colors.red),
                      );
                    }
                  }
                },
          child: _isFinalizing
              ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: colors.onAccent))
              : const Text('FINALIZAR', style: TextStyle(fontWeight: FontWeight.bold)),
        ),
      ],
    );
  }
}

// ================= DIÁLOGO DE CIERRE Y CONCILIACIÓN DE JORNADA =================

