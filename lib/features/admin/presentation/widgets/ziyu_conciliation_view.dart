import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import '../../domain/models/ziyu_models.dart';
import '../../domain/services/antifraud_guard_service.dart';
import '../../domain/services/ziyu_service.dart';
import '../../domain/models/liquidacion_model.dart';
import '../providers/admin_provider.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../../trips/domain/services/container_validator.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/core/utils/file_downloader.dart';
import 'package:bitacora/core/utils/number_utils.dart';
import 'package:bitacora/core/utils/tms_backbone.dart';
import 'admin_responsive_header.dart';
import 'cuenta_corriente_mandante_view.dart';

class ZiyuConciliationView extends ConsumerStatefulWidget {
  static const int maxZiyuFileBytes = 5 * 1024 * 1024; // 5 MB (SEC-028)
  static const int maxZiyuRows = 2000; // 2.000 filas máximo (SEC-028)

  const ZiyuConciliationView({super.key});

  @override
  ConsumerState<ZiyuConciliationView> createState() => _ZiyuConciliationViewState();
}

class _ZiyuConciliationViewState extends ConsumerState<ZiyuConciliationView> {
  final _referenciaController = TextEditingController();
  final Set<String> _approvedWarningTripIds = <String>{};
  int _activeTab = 0; // 0 = Conciliación Ziyu / Proformas, 1 = Cuenta Corriente por Mandante

  @override
  void dispose() {
    _referenciaController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _cargarViajesPendientes());
  }

  String _formatSignedClp(double value) {
    final rounded = value.round();
    if (rounded == 0) return '\$0';
    if (rounded > 0) return '+${NumberUtils.formatClp(rounded)}';
    return NumberUtils.formatClp(rounded);
  }

  List<ReconciliationResult> _eligibleForLiquidation(ZiyuConciliationState state) {
    final results = state.results ?? const <ReconciliationResult>[];
    return results.where((r) {
      final trip = r.tripModel is TripModel ? r.tripModel as TripModel : null;
      if (trip == null || trip.isBloqueadoPorLiquidacion) return false;
      if (r.status == ReconciliationStatus.matched) return true;
      if (r.status == ReconciliationStatus.warningPlate &&
          _approvedWarningTripIds.contains(trip.id)) {
        return true;
      }
      return false;
    }).toList();
  }

  Future<void> _cargarViajesPendientes() async {
    final userProfile = ref.read(currentUserProfileProvider).value;
    if (userProfile == null || !mounted) return;

    try {
      final bitacoraTrips = await ref
          .read(adminRepositoryProvider)
          .getTripsForConciliation(userProfile.idEmpresa);
      if (!mounted) return;

      final vehicles = ref.read(adminVehiclesProvider).value ?? const <VehicleModel>[];
      final state = ref.read(ziyuConciliationProvider);
      if (state.results == null) {
        final results = ZiyuService.reconcile(
          ziyuRecords: const [],
          bitacoraTrips: bitacoraTrips,
          vehicles: vehicles,
        );
        // CNT-027: pasar fileName: null (jamás '') para que el uploader siga visible al abrir
        ref.read(ziyuConciliationProvider.notifier).setResults(
              null,
              results,
              ZiyuService.summarize(results),
              ziyuRecords: const [],
            );
      }
    } catch (_) {}
  }

  Future<void> _pickExcelFile() async {
    // CNT-028: restringir a ['xlsx', 'csv', 'pdf'] (sin .xls binario no soportado)
    final FilePickerResult? result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['xlsx', 'csv', 'pdf'],
      withData: true,
    );
    if (!mounted || result == null) return;

    final fileName = result.files.single.name;
    final notifier = ref.read(ziyuConciliationProvider.notifier);
    notifier.setProcessing(true);

    try {
      final bytes = result.files.single.bytes;
      if (bytes == null) throw Exception('No se pudo leer el archivo (bytes null).');
      if (bytes.length > ZiyuConciliationView.maxZiyuFileBytes) {
        throw Exception('El archivo supera el límite máximo permitido de 5 MB.');
      }

      if (fileName.toLowerCase().endsWith('.csv')) {
        final csvLines = const LineSplitter()
            .convert(utf8.decode(bytes, allowMalformed: true))
            .where((line) => line.trim().isNotEmpty)
            .length;
        final dataRows = csvLines > 0 ? csvLines - 1 : 0;
        if (dataRows > ZiyuConciliationView.maxZiyuRows) {
          throw Exception(
            'El archivo CSV contiene $dataRows filas y supera el máximo permitido de ${ZiyuConciliationView.maxZiyuRows} filas.',
          );
        }
      }

      final report = ZiyuService.parseFileWithReport(bytes, fileName);
      if (report.records.length > ZiyuConciliationView.maxZiyuRows) {
        throw Exception(
          'El archivo contiene ${report.records.length} registros y supera el máximo permitido de ${ZiyuConciliationView.maxZiyuRows} filas.',
        );
      }

      final userProfile = ref.read(currentUserProfileProvider).value;
      if (userProfile == null) throw Exception('Usuario no cargado');

      final bitacoraTrips = await ref
          .read(adminRepositoryProvider)
          .getTripsForConciliation(userProfile.idEmpresa);
      if (!mounted) return;

      final vehicles = ref.read(adminVehiclesProvider).value ?? const <VehicleModel>[];
      final results = ZiyuService.reconcile(
        ziyuRecords: report.records,
        bitacoraTrips: bitacoraTrips,
        vehicles: vehicles,
        enforceRegisteredMotorized: true,
      );

      final unregisteredPlates = ZiyuService.extractUnregisteredPlates(results);
      final unregisteredCount = results
          .where((r) => r.status == ReconciliationStatus.unregisteredVehicle)
          .length;
      final signal = AntiFraudGuardService.evaluateRepeatedUnregisteredPlatesSignal(
        idEmpresa: userProfile.idEmpresa,
        source: 'ziyu_proforma:$fileName',
        rejectedPlates: unregisteredPlates,
        rejectedRowCount: unregisteredCount,
      );
      if (signal != null) {
        unawaited(
          ref.read(adminRepositoryProvider).recordAntiFraudSignal(
                idEmpresa: userProfile.idEmpresa,
                signal: signal,
                actorUid: userProfile.uid,
                actorNombre: userProfile.nombre,
              ),
        );
      }

      setState(() => _approvedWarningTripIds.clear());
      notifier.setResults(
        fileName,
        results,
        ZiyuService.summarize(results),
        skippedRejectedCount: report.skippedRejectedRows,
        ziyuRecords: report.records,
      );

      if (unregisteredCount > 0 && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Bloqueo antifraude: $unregisteredCount registro(s) omitidos por patente no registrada/inactiva en Flota '
              '(${unregisteredPlates.take(8).join(', ')}).',
            ),
            backgroundColor: Colors.redAccent,
            duration: const Duration(seconds: 6),
          ),
        );
      } else if (report.skippedRejectedRows > 0 && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Se omitieron automáticamente ${report.skippedRejectedRows} fila(s) con estado Rechazada / No aprobada en Ziyu.',
            ),
            backgroundColor: Colors.orange,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ref.read(ziyuConciliationProvider.notifier).setProcessing(false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error procesando archivo: $e'), backgroundColor: Colors.red),
      );
    }
  }

  Future<void> _ajustarTarifaViaje(ReconciliationResult r) async {
    final trip = r.tripModel is TripModel ? r.tripModel as TripModel : null;
    final ziyuVal = r.ziyuRecord?.value;
    if (trip == null || ziyuVal == null || ziyuVal <= 0) return;

    if (trip.isBloqueadoPorLiquidacion || trip.status != 'Finalizado') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Este viaje está bloqueado por liquidación/facturación y no puede modificarse.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    final confirmar = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.palette.bgSurfaceElevated,
        title: Text('Ajustar Tarifa Neta en Bitácora', style: TextStyle(color: context.palette.textPrimary)),
        content: Text(
          '¿Actualizar la tarifa neta del viaje ${r.matchKey} de ${NumberUtils.formatClp(trip.totalFacturableNeto)} '
          'a ${NumberUtils.formatClp(ziyuVal)} (valor Ziyu) antes de liquidar?',
          style: const TextStyle(color: Colors.grey, fontSize: 13),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar', style: TextStyle(color: Colors.grey))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.isDark(ctx) ? Colors.white : ctx.palette.accent,
              foregroundColor: AppTheme.isDark(ctx) ? Colors.black : Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Actualizar Tarifa', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirmar != true || !mounted) return;
    try {
      await ref.read(adminRepositoryProvider).updateTripMap(trip.id, {
        'value': ziyuVal,
        'tarifaFlete': ziyuVal,
      });
      if (!mounted) return;
      final state = ref.read(ziyuConciliationProvider);
      if (state.results != null) {
        final updatedTrip = trip.copyWith(value: ziyuVal, tarifaFlete: ziyuVal);
        final nextResults = state.results!.map((item) {
          if (item.tripModel is TripModel && (item.tripModel as TripModel).id == trip.id) {
            final newDiff = item.ziyuRecord?.value != null
                ? (item.ziyuRecord!.value! - updatedTrip.totalFacturableNeto)
                : null;
            return ReconciliationResult(
              status: item.status,
              ziyuRecord: item.ziyuRecord,
              tripModel: updatedTrip,
              matchKey: item.matchKey,
              diferencia: newDiff,
            );
          }
          return item;
        }).toList();
        ref.read(ziyuConciliationProvider.notifier).setResults(
              state.fileName,
              nextResults,
              ZiyuService.summarize(nextResults),
              skippedRejectedCount: state.skippedRejectedCount,
            );
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Tarifa actualizada en Bitácora'), backgroundColor: Colors.green),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error al actualizar tarifa: $e'), backgroundColor: Colors.red),
      );
    }
  }

  /// Permite vincular/corregir el N° de OS (desfase 24-72 h), guía, contenedor o billingType
  /// directamente desde una fila de Conciliación Ziyu y re-ejecutar el cruce por `byOs` #1 (`ARQ-010`).
  Future<void> _vincularOsViaje(TripModel trip) async {
    if (trip.isBloqueadoPorLiquidacion || trip.status != 'Finalizado') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Este viaje está bloqueado por liquidación/facturación y no puede modificarse.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    final state = ref.read(ziyuConciliationProvider);
    final suggestedOsList = (state.results ?? const <ReconciliationResult>[])
        .where((item) =>
            item.status == ReconciliationStatus.onlyInZiyu &&
            item.ziyuRecord?.osNumber != null &&
            item.ziyuRecord!.osNumber!.trim().isNotEmpty)
        .map((item) => item.ziyuRecord!.osNumber!.trim())
        .toSet()
        .take(8)
        .toList();

    final osCtrl = TextEditingController(text: trip.osNumber ?? '');
    final containerCtrl = TextEditingController(text: trip.containerNumber ?? '');
    final guideCtrl = TextEditingController(text: trip.guideNumber ?? '');
    String billingType = TripModel.billingTypesValidos.contains(trip.billingType)
        ? trip.billingType
        : TripModel.billingTypeOs;
    bool saving = false;

    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDlgState) {
          final rawCont = containerCtrl.text.trim();
          final contErr = rawCont.isNotEmpty ? ContainerValidator.validate(rawCont) : null;
          return AlertDialog(
            backgroundColor: ctx.palette.bgSurface,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Text(
              'Vincular OS / Documentos del Viaje',
              style: TextStyle(color: ctx.palette.textPrimary, fontSize: 16.5, fontWeight: FontWeight.bold),
            ),
            content: SizedBox(
              width: 440,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '[${DateFormat('dd/MM/yyyy').format(trip.startDate)}] ${trip.displayRoute3Steps}',
                      style: TextStyle(color: ctx.palette.textSecondary, fontSize: 12),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: osCtrl,
                      autofocus: true,
                      textCapitalization: TextCapitalization.characters,
                      style: TextStyle(color: ctx.palette.textPrimary, fontSize: 14),
                      decoration: InputDecoration(
                        labelText: 'N° OS (Medlog / Ziyu)',
                        hintText: 'Ej: OS-998877',
                        prefixIcon: const Icon(Icons.tag_rounded, size: 18),
                        filled: true,
                        fillColor: ctx.palette.bgSurfaceElevated,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                    if (suggestedOsList.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        'OS pendientes detectadas en archivo Ziyu:',
                        style: TextStyle(color: ctx.palette.textMuted, fontSize: 11),
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: suggestedOsList
                            .map(
                              (osCode) => ActionChip(
                                label: Text(osCode, style: const TextStyle(fontSize: 11)),
                                visualDensity: VisualDensity.compact,
                                onPressed: () => setDlgState(() => osCtrl.text = osCode),
                              ),
                            )
                            .toList(),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: containerCtrl,
                            textCapitalization: TextCapitalization.characters,
                            style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13.5),
                            decoration: InputDecoration(
                              labelText: 'Contenedor ISO 6346',
                              errorText: contErr,
                              filled: true,
                              fillColor: ctx.palette.bgSurfaceElevated,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            onChanged: (_) => setDlgState(() {}),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: guideCtrl,
                            style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13.5),
                            decoration: InputDecoration(
                              labelText: 'N° Guía',
                              filled: true,
                              fillColor: ctx.palette.bgSurfaceElevated,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: billingType,
                      dropdownColor: ctx.palette.bgSurface,
                      style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13.5),
                      decoration: InputDecoration(
                        labelText: 'Tipo Facturación',
                        filled: true,
                        fillColor: ctx.palette.bgSurfaceElevated,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      items: const [
                        DropdownMenuItem(value: TripModel.billingTypeOs, child: Text('OS (Conciliable Ziyu)')),
                        DropdownMenuItem(value: TripModel.billingTypeOt, child: Text('OT (Orden de Trabajo)')),
                        DropdownMenuItem(value: TripModel.billingTypeDirecto, child: Text('Directo')),
                      ],
                      onChanged: (v) {
                        if (v != null) setDlgState(() => billingType = v);
                      },
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(ctx, false),
                child: const Text('Cancelar'),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.isDark(ctx) ? Colors.white : ctx.palette.accent,
                  foregroundColor: AppTheme.isDark(ctx) ? Colors.black : Colors.white,
                ),
                onPressed: (saving || contErr != null)
                    ? null
                    : () async {
                        setDlgState(() => saving = true);
                        try {
                          final cleanOs = osCtrl.text.trim();
                          final cleanCont = containerCtrl.text.trim();
                          final cleanGuide = guideCtrl.text.trim();
                          await ref.read(adminRepositoryProvider).updateTripMap(trip.id, {
                            'osNumber': cleanOs.isEmpty ? null : cleanOs,
                            'containerNumber': cleanCont.isEmpty ? null : ContainerValidator.clean(cleanCont),
                            'guideNumber': cleanGuide.isEmpty ? null : cleanGuide,
                            'billingType': billingType,
                          });
                          if (ctx.mounted) Navigator.pop(ctx, true);
                        } catch (e) {
                          if (ctx.mounted) {
                            setDlgState(() => saving = false);
                            ScaffoldMessenger.of(ctx).showSnackBar(
                              SnackBar(content: Text('Error al vincular OS: $e'), backgroundColor: Colors.red),
                            );
                          }
                        }
                      },
                child: Text(saving ? 'Guardando...' : 'Guardar y Reconciliar', style: const TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          );
        },
      ),
    );

    osCtrl.dispose();
    containerCtrl.dispose();
    guideCtrl.dispose();

    if (saved != true || !mounted) return;
    final userProfile = ref.read(currentUserProfileProvider).value;
    if (userProfile == null) return;

    try {
      final refreshedTrips = await ref
          .read(adminRepositoryProvider)
          .getTripsForConciliation(userProfile.idEmpresa);
      if (!mounted) return;
      final vehicles = ref.read(adminVehiclesProvider).value ?? const <VehicleModel>[];
      final currentState = ref.read(ziyuConciliationProvider);
      final nextResults = ZiyuService.reconcile(
        ziyuRecords: currentState.ziyuRecords,
        bitacoraTrips: refreshedTrips,
        vehicles: vehicles,
        enforceRegisteredMotorized: true,
      );
      ref.read(ziyuConciliationProvider.notifier).setResults(
            currentState.fileName,
            nextResults,
            ZiyuService.summarize(nextResults),
            skippedRejectedCount: currentState.skippedRejectedCount,
            ziyuRecords: currentState.ziyuRecords,
          );
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('OS y documentos actualizados · Conciliación recalculada.'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al recalcular conciliación: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _generarLiquidacion() async {
    final state = ref.read(ziyuConciliationProvider);
    if (state.isProcessing) return;

    final eligibleResults = _eligibleForLiquidation(state);
    if (eligibleResults.isEmpty) return;

    final firstMatch = eligibleResults.firstWhere(
      (r) => r.ziyuRecord?.osNumber != null && r.ziyuRecord!.osNumber!.trim().isNotEmpty,
      orElse: () => eligibleResults.first,
    );
    _referenciaController.text =
        firstMatch.ziyuRecord?.osNumber ?? 'Liq ${DateTime.now().day}/${DateTime.now().month}';

    final config = ref.read(companyConfigProvider).value;
    final ivaRate = config?.resolveFiscalParamsForDate(DateTime.now()).ivaRate ?? 0.19;
    final previewNeto = eligibleResults.fold<double>(0.0, (sum, r) {
      final trip = r.tripModel as TripModel;
      return sum + trip.totalFacturableNeto;
    });
    final previewIva = (previewNeto * ivaRate).roundToDouble();
    final previewBruto = previewNeto + previewIva;

    final referencia = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.palette.bgSurfaceElevated,
        title: Text('Confirmar Liquidación Atómica', style: TextStyle(color: context.palette.textPrimary)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Se consolidarán ${eligibleResults.length} viaje(s) verificados directamente en Firestore '
              '(Neto ${NumberUtils.formatClp(previewNeto)} + IVA ${(ivaRate * 100).toStringAsFixed(0)}% ${NumberUtils.formatClp(previewIva)} = Total Bruto ${NumberUtils.formatClp(previewBruto)}).',
              style: const TextStyle(color: Colors.grey, fontSize: 12.5),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _referenciaController,
              autofocus: true,
              style: TextStyle(color: context.palette.textPrimary),
              decoration: InputDecoration(
                labelText: 'Referencia / Nº OS',
                labelStyle: const TextStyle(color: Colors.grey),
                filled: true,
                fillColor: context.palette.bgSurfaceElevated,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar', style: TextStyle(color: Colors.grey))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFFFFFFF)),
            onPressed: () => Navigator.pop(ctx, _referenciaController.text.trim()),
            child: const Text('Generar', style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (referencia == null || referencia.isEmpty || !mounted) return;

    ref.read(ziyuConciliationProvider.notifier).setProcessing(true);

    try {
      final userProfile = ref.read(currentUserProfileProvider).value;
      if (userProfile == null) throw Exception('Usuario no cargado');

      final vehicles = ref.read(adminVehiclesProvider).value ?? const <VehicleModel>[];
      final tripIds = eligibleResults.map((r) => (r.tripModel as TripModel).id).toList();

      final detalleCruce = eligibleResults.map((r) {
        final trip = r.tripModel as TripModel;
        final bitNeto = trip.totalFacturableNeto;
        // CNT-027: jamás liquidar en $0 si ziyuRecord.value vino null; respaldar con valor neto de Bitácora
        final ziyuVal = r.ziyuRecord?.value ?? bitNeto;
        final resolvedVeh = TmsBackbone.findVehicle(trip.vehicleId, vehicles);
        return {
          'tripId': trip.id,
          'vehicleId': resolvedVeh?.id ?? trip.vehicleId,
          'vehiclePlate': resolvedVeh?.patente ?? trip.vehicleId,
          'os': r.ziyuRecord?.osNumber ?? trip.osNumber ?? r.matchKey,
          'bitacoraValue': bitNeto,
          'ziyuValue': ziyuVal,
          'diferencia': ziyuVal - bitNeto,
          'contenedor': r.ziyuRecord?.containerNumber ?? trip.containerNumber,
          if (r.status == ReconciliationStatus.warningPlate) 'plateOverrideApproved': true,
        };
      }).toList();

      final liq = LiquidacionModel(
        id: '',
        idEmpresa: userProfile.idEmpresa,
        montoTotal: previewBruto,
        montoNeto: previewNeto,
        montoIva: previewIva,
        montoBruto: previewBruto,
        tasaIvaAplicada: ivaRate,
        viajesCount: tripIds.length,
        estado: LiquidacionModel.estadoPendiente,
        referencia: referencia,
        fechaCreacion: DateTime.now(),
        tripIds: tripIds,
        detalleCruce: detalleCruce,
      );

      final created = await ref.read(adminRepositoryProvider).createLiquidacion(
            liq,
            adminUid: userProfile.uid,
            adminNombre: userProfile.nombre,
            ivaRate: ivaRate,
          );

      if (!mounted) return;
      setState(() => _approvedWarningTripIds.clear());
      ref.read(ziyuConciliationProvider.notifier).clear();
      await _cargarViajesPendientes();

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Liquidación ${created.displayFolio} generada con éxito (${NumberUtils.formatClp(created.effectiveMontoBruto)} bruto).',
          ),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ref.read(ziyuConciliationProvider.notifier).setProcessing(false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red),
      );
    }
  }

  void _exportarDiscrepanciasCsv(ZiyuConciliationState state) {
    final results = state.results;
    if (results == null || results.isEmpty) return;
    final csv = ZiyuService.buildDiscrepanciesCsv(results);
    final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
    downloadCsvFile('conciliacion_ziyu_$stamp.csv', csv);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(ziyuConciliationProvider);

    return Padding(
      padding: EdgeInsets.all(MediaQuery.sizeOf(context).width < 1100 ? 20.0 : 40.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AdminResponsiveHeader(
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Conciliación Ziyu / Proformas',
                  style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: context.palette.textPrimary),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Sube el Excel, CSV o Proforma PDF y el sistema cruzará la base neta contra los viajes finalizados.',
                  style: TextStyle(color: Colors.grey, fontSize: 14),
                ),
              ],
            ),
            actions: [
              if (state.results != null && state.results!.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: () => _exportarDiscrepanciasCsv(state),
                  icon: const Icon(Icons.download_outlined, size: 18),
                  label: const Text('Exportar CSV'),
                ),
              if (state.results != null)
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: context.palette.accent,
                    foregroundColor: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFF090A0D)
                        : Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  ),
                  onPressed: () {
                    setState(() => _approvedWarningTripIds.clear());
                    ref.read(ziyuConciliationProvider.notifier).clear();
                  },
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('Nueva Conciliación', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                label: const Text('Conciliación Ziyu / Proformas'),
                selected: _activeTab == 0,
                onSelected: (_) => setState(() => _activeTab = 0),
              ),
              ChoiceChip(
                label: const Text('Cuenta Corriente por Mandante'),
                selected: _activeTab == 1,
                onSelected: (_) => setState(() => _activeTab = 1),
              ),
            ],
          ),
          const SizedBox(height: 18),

          if (_activeTab == 1)
            const Expanded(child: CuentaCorrienteMandanteView())
          else if (state.results == null)
            _buildUploader(state)
          else if (state.fileName == null && state.results != null)
            Expanded(
              child: Column(
                children: [
                  _buildUploader(state),
                  const SizedBox(height: 20),
                  Expanded(child: _buildResultsDashboard(state)),
                ],
              ),
            )
          else
            Expanded(child: _buildResultsDashboard(state)),
        ],
      ),
    );
  }

  Widget _buildUploader(ZiyuConciliationState state) {
    return InkWell(
      onTap: state.isProcessing ? null : _pickExcelFile,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        height: 200,
        width: double.infinity,
        decoration: BoxDecoration(
          color: context.palette.bgSurface,
          border: Border.all(color: const Color(0xFFE0E0E0).withValues(alpha: 0.5), width: 2),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (state.isProcessing)
              Column(
                children: [
                  const CircularProgressIndicator(color: Color(0xFFE0E0E0)),
                  const SizedBox(height: 20),
                  Text(
                    'Analizando y cruzando datos en base neta...',
                    style: TextStyle(fontSize: 16, color: context.palette.textPrimary),
                  ),
                ],
              )
            else ...[
              const Icon(Icons.analytics_outlined, size: 58, color: Color(0xFFE0E0E0)),
              const SizedBox(height: 14),
              Text(
                state.fileName ?? 'Haz clic para seleccionar reporte (.xlsx, .csv, .pdf)',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                  color: context.palette.textPrimary,
                ),
              ),
              if (state.fileName == null) ...[
                const SizedBox(height: 6),
                const Text(
                  'Prioriza columna Valor Neto, filtra Rechazadas y respeta notas de crédito negativas (máx. 5 MB / 2.000 filas).',
                  style: TextStyle(color: Colors.grey, fontSize: 12.5),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildResultsDashboard(ZiyuConciliationState state) {
    final summary = state.summary!;
    final eligible = _eligibleForLiquidation(state);
    final warningCount = summary['warningPlate'] ?? 0;
    final unregisteredCount = summary['unregisteredVehicle'] ?? 0;
    final unregisteredPlates = ZiyuService.extractUnregisteredPlates(state.results ?? const []);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _summaryCard('Total Procesados', (summary['total'] ?? 0).toString(), Icons.list_alt, Colors.blue),
            const SizedBox(width: 12),
            _summaryCard('Conciliados', (summary['matched'] ?? 0).toString(), Icons.check_circle_outline, context.palette.successText),
            const SizedBox(width: 12),
            _summaryCard('Alerta Patente', warningCount.toString(), Icons.local_shipping_outlined, Colors.amber),
            const SizedBox(width: 12),
            _summaryCard('Solo en Ziyu', (summary['onlyZiyu'] ?? 0).toString(), Icons.warning_amber_rounded, Colors.orange),
            const SizedBox(width: 12),
            _summaryCard('Solo en Bitácora', (summary['onlyBitacora'] ?? 0).toString(), Icons.help_outline, Colors.redAccent),
          ],
        ),
        if (unregisteredCount > 0) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: context.palette.dangerSoft,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: context.palette.dangerText.withValues(alpha: 0.45)),
            ),
            child: Row(
              children: [
                Icon(Icons.gpp_bad_outlined, color: context.palette.dangerText, size: 18),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Patentes bloqueadas ($unregisteredCount fila(s) excluidas de Liquidación): '
                    '${unregisteredPlates.join(', ')}. Registra las unidades motorizadas activas en Flota para conciliarlas.',
                    style: TextStyle(
                      color: context.palette.dangerText,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (state.skippedRejectedCount > 0) ...[
          const SizedBox(height: 10),
          Text(
            'Nota: ${state.skippedRejectedCount} fila(s) rechazadas/no aprobadas en Ziyu fueron excluidas del cruce.',
            style: const TextStyle(color: Colors.orange, fontSize: 12, fontWeight: FontWeight.w600),
          ),
        ],
        const SizedBox(height: 18),

        if (eligible.isNotEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFFFFFFF),
                foregroundColor: Colors.black,
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
              ),
              onPressed: state.isProcessing ? null : _generarLiquidacion,
              icon: state.isProcessing
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.black, strokeWidth: 2))
                  : const Icon(Icons.receipt_long),
              label: Text(
                'Generar Liquidación (${eligible.length} viajes${_approvedWarningTripIds.isNotEmpty ? ' · incl. ${_approvedWarningTripIds.length} override' : ''})',
              ),
            ),
          ),

        const SizedBox(height: 16),
        Text(
          'Detalle de Conciliación (Diferencia = Ziyu − Bitácora)',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: context.palette.textPrimary),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: ListView.builder(
            itemCount: state.results!.length,
            itemBuilder: (context, index) => _buildResultRow(state.results![index]),
          ),
        ),
      ],
    );
  }

  Widget _summaryCard(String title, String value, IconData icon, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: context.palette.bgSurface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: color, size: 18),
                const SizedBox(width: 6),
                Expanded(child: Text(title, style: const TextStyle(color: Colors.grey, fontSize: 11.5), overflow: TextOverflow.ellipsis)),
              ],
            ),
            const SizedBox(height: 10),
            Text(value, style: TextStyle(color: color, fontSize: 22, fontWeight: FontWeight.bold)),
          ],
        ),
      ),
    );
  }

  Widget _buildResultRow(ReconciliationResult r) {
    final p = context.palette;
    final trip = r.tripModel is TripModel ? r.tripModel as TripModel : null;
    final vehicles = ref.read(adminVehiclesProvider).value ?? const <VehicleModel>[];
    final resolvedVeh = trip != null ? TmsBackbone.findVehicle(trip.vehicleId, vehicles) : null;
    final tripPlateLabel = resolvedVeh?.patente ?? trip?.vehicleId ?? '-';
    final isOverrideApproved = trip != null && _approvedWarningTripIds.contains(trip.id);

    final Color accentColor;
    final Color badgeBg;
    switch (r.status) {
      case ReconciliationStatus.matched:
        accentColor = p.successText;
        badgeBg = p.successSoft;
        break;
      case ReconciliationStatus.warningPlate:
      case ReconciliationStatus.onlyInZiyu:
        accentColor = p.accentText;
        badgeBg = p.accentSoft;
        break;
      case ReconciliationStatus.onlyInBitacora:
      case ReconciliationStatus.unregisteredVehicle:
        accentColor = p.dangerText;
        badgeBg = p.dangerSoft;
        break;
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.bgSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isOverrideApproved ? p.successText.withValues(alpha: 0.6) : p.borderSubtle,
        ),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(color: badgeBg, borderRadius: BorderRadius.circular(8)),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(r.statusIcon),
                const SizedBox(width: 6),
                Text(
                  isOverrideApproved ? 'Patente Aprobada' : r.statusLabel,
                  style: TextStyle(color: isOverrideApproved ? p.successText : accentColor, fontSize: 11, fontWeight: FontWeight.bold),
                ),
              ],
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 10,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('Clave: ${r.matchKey}', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5, color: p.textPrimary)),
                    if (r.status == ReconciliationStatus.warningPlate)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.orange.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          'PATENTE: ${r.ziyuRecord?.vehiclePlate ?? '-'} (Ziyu) vs $tripPlateLabel (App)',
                          style: const TextStyle(color: Colors.orange, fontSize: 10, fontWeight: FontWeight.bold),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                if (r.status == ReconciliationStatus.unregisteredVehicle &&
                    r.blockReason != null &&
                    r.blockReason!.isNotEmpty)
                  Text(
                    r.blockReason!,
                    style: TextStyle(
                      color: p.dangerText,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                if (r.ziyuRecord != null)
                  Text(
                    'Ziyu: [${r.ziyuRecord!.date != null ? DateFormat('dd/MM').format(r.ziyuRecord!.date!) : '-'}] '
                    '${r.ziyuRecord!.origin ?? ''} → ${r.ziyuRecord!.destination ?? ''} | '
                    '${r.ziyuRecord!.value != null ? NumberUtils.formatClp(r.ziyuRecord!.value!) : 'Sin valor'}',
                    style: const TextStyle(color: Colors.grey, fontSize: 12),
                  ),
                if (trip != null)
                  Text(
                    'Bitácora: [${DateFormat('dd/MM').format(trip.startDate)}] ${trip.displayRoute3Steps}'
                    '${trip.osNumber != null ? ' | OS: ${trip.osNumber}' : ''} | '
                    '${NumberUtils.formatClp(trip.totalFacturableNeto)} neto',
                    style: const TextStyle(color: Colors.grey, fontSize: 12),
                  ),
              ],
            ),
          ),
          if (trip != null &&
              !trip.isBloqueadoPorLiquidacion &&
              trip.status == 'Finalizado' &&
              (r.status == ReconciliationStatus.onlyInBitacora || trip.osNumber == null)) ...[
            const SizedBox(width: 8),
            TextButton.icon(
              onPressed: () => _vincularOsViaje(trip),
              icon: Icon(Icons.link_rounded, size: 15, color: p.infoText),
              label: Text(
                trip.osNumber != null ? 'Editar OS' : 'Vincular OS',
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold, color: p.infoText),
              ),
            ),
          ],
          if (r.status == ReconciliationStatus.warningPlate && trip != null) ...[
            const SizedBox(width: 8),
            TextButton.icon(
              onPressed: () {
                setState(() {
                  if (isOverrideApproved) {
                    _approvedWarningTripIds.remove(trip.id);
                  } else {
                    _approvedWarningTripIds.add(trip.id);
                  }
                });
              },
              icon: Icon(
                isOverrideApproved ? Icons.undo : Icons.verified_outlined,
                size: 15,
                color: isOverrideApproved ? Colors.grey : p.successText,
              ),
              label: Text(
                isOverrideApproved ? 'Quitar' : 'Aprobar patente',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.bold,
                  color: isOverrideApproved ? Colors.grey : p.successText,
                ),
              ),
            ),
          ],
          if (r.diferencia != null && r.diferencia!.round() != 0) ...[
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                const Text('Dif. (Ziyu − Bit.)', style: TextStyle(color: Colors.grey, fontSize: 10)),
                Text(
                  _formatSignedClp(r.diferencia!),
                  style: TextStyle(
                    // CNT-028: negativo (Ziyu paga menos) = rojo; positivo = verde (legible en claro y oscuro)
                    color: r.diferencia! < 0 ? p.dangerText : p.successText,
                    fontWeight: FontWeight.bold,
                    fontSize: 13.5,
                  ),
                ),
                if (trip != null &&
                    !trip.isBloqueadoPorLiquidacion &&
                    trip.status == 'Finalizado' &&
                    r.ziyuRecord?.value != null &&
                    r.ziyuRecord!.value! > 0)
                  TextButton(
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(0, 22),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () => _ajustarTarifaViaje(r),
                    child: Text(
                      'Igualar tarifa',
                      style: TextStyle(fontSize: 10.5, color: p.infoText, fontWeight: FontWeight.w600),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
