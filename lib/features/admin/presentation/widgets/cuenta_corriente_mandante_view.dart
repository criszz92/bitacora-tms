import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/core/utils/file_downloader.dart';
import 'package:bitacora/core/utils/number_utils.dart';
import '../../../../core/widgets/heirlog_date_picker.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/trip_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../../trips/domain/models/viatico_model.dart';
import '../../data/repositories/cuenta_corriente_repository.dart';
import '../../domain/models/client_tariff_model.dart';
import '../../domain/models/cuenta_corriente_model.dart';
import '../../domain/services/bank_payroll_parser.dart';
import '../../domain/services/cuenta_corriente_service.dart';
import '../../domain/services/reliquidacion_viajes_service.dart';
import '../../domain/services/sii_dte_csv_parser.dart';
import '../providers/admin_provider.dart';

/// Vista Web "Cuenta Corriente por Mandante" (Fase 1 - Bloque 1A).
/// Consultas bajo demanda acotadas por `idEmpresa` + `clienteId` (Spark-First, sin listeners globales).
class CuentaCorrienteMandanteView extends ConsumerStatefulWidget {
  /// Hook opcional inyectable para pruebas de carga CSV SII sin FilePicker nativo.
  final Future<({String name, Uint8List bytes})?> Function()? onPickSiiFile;

  const CuentaCorrienteMandanteView({super.key, this.onPickSiiFile});

  @override
  ConsumerState<CuentaCorrienteMandanteView> createState() =>
      _CuentaCorrienteMandanteViewState();
}

class _CuentaCorrienteMandanteViewState
    extends ConsumerState<CuentaCorrienteMandanteView> {
  String? _selectedClientId;
  int? _selectedYear;
  int? _selectedMonth;
  int _activeTab = 0; // 0: Libro Auxiliar | 1: Rentabilidad Real | 2: Re-liquidación Viajes
  bool _isLoading = false;
  bool _isLoadingAnalytics = false;
  String? _error;
  List<MovimientoCuentaCorriente> _movimientos = const [];
  List<MovimientoCuentaCorriente> _movimientosConContextoNc = const [];
  Set<String> _periodosCerrados = const {};
  List<TripModel> _viajesPeriodo = const [];
  List<ExpenseModel> _gastosPeriodo = const [];
  List<ViaticoModel> _viaticosPeriodo = const [];

  final _dateFmt = DateFormat('dd/MM/yyyy');

  String? get _selectedPeriodoContable {
    if (_selectedYear == null || _selectedMonth == null) return null;
    return '${_selectedYear!.toString().padLeft(4, '0')}-${_selectedMonth!.toString().padLeft(2, '0')}';
  }

  ({DateTime start, DateTime end, String label}) _resolveAnalyticsRange() {
    final now = DateTime.now();
    final year = _selectedYear ?? now.year;
    if (_selectedMonth != null) {
      final start = DateTime(year, _selectedMonth!, 1);
      final end = DateTime(year, _selectedMonth! + 1, 1);
      return (
        start: start,
        end: end,
        label: '${year.toString().padLeft(4, '0')}-${_selectedMonth!.toString().padLeft(2, '0')}',
      );
    }
    return (
      start: DateTime(year, 1, 1),
      end: DateTime(year + 1, 1, 1),
      label: '$year',
    );
  }

  Future<void> _loadMandanteData({
    required String idEmpresa,
    required String clienteId,
  }) async {
    if (idEmpresa.trim().isEmpty || clienteId.trim().isEmpty) return;
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final repo = ref.read(cuentaCorrienteRepositoryProvider);
      final hasFilter = _selectedPeriodoContable != null || _selectedYear != null;
      final futures = <Future<dynamic>>[
        repo.fetchMovimientosMandante(
          idEmpresa: idEmpresa,
          clienteId: clienteId,
          periodoContable: _selectedPeriodoContable,
          anio: _selectedYear,
          limit: 200,
        ),
        repo.fetchPeriodosCerrados(idEmpresa),
        if (hasFilter)
          repo.fetchContextoCreditosNcCrossMes(
            idEmpresa: idEmpresa,
            clienteId: clienteId,
          ),
      ];
      final results = await Future.wait(futures);
      if (!mounted) return;
      final movs = results[0] as List<MovimientoCuentaCorriente>;
      final cerrados = results[1] as Set<String>;
      final crossNc = hasFilter
          ? results[2] as List<MovimientoCuentaCorriente>
          : const <MovimientoCuentaCorriente>[];
      setState(() {
        _movimientos = movs;
        _movimientosConContextoNc = hasFilter
            ? CuentaCorrienteService.fusionarMovimientosSinDuplicados(movs, crossNc)
            : movs;
        _periodosCerrados = cerrados;
        _isLoading = false;
      });
      if (_activeTab != 0) {
        await _loadAnalyticsData(idEmpresa: idEmpresa);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudo cargar la cuenta corriente: $e';
        _isLoading = false;
      });
    }
  }

  Future<void> _loadAnalyticsData({required String idEmpresa}) async {
    if (idEmpresa.trim().isEmpty) return;
    setState(() => _isLoadingAnalytics = true);
    try {
      final range = _resolveAnalyticsRange();
      final repo = ref.read(cuentaCorrienteRepositoryProvider);
      final results = await Future.wait([
        repo.fetchViajesPeriodo(idEmpresa: idEmpresa, start: range.start, end: range.end),
        repo.fetchGastosPeriodo(idEmpresa: idEmpresa, start: range.start, end: range.end),
        repo.fetchViaticosPeriodo(idEmpresa: idEmpresa, start: range.start, end: range.end),
      ]);
      if (!mounted) return;
      setState(() {
        _viajesPeriodo = results[0] as List<TripModel>;
        _gastosPeriodo = results[1] as List<ExpenseModel>;
        _viaticosPeriodo = results[2] as List<ViaticoModel>;
        _isLoadingAnalytics = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudieron cargar datos operativos del período: $e';
        _isLoadingAnalytics = false;
      });
    }
  }

  Future<void> _openRegisterModal({
    required String idEmpresa,
    required ClientTariffModel client,
    required String userUid,
  }) async {
    final folioCtrl = TextEditingController();
    final folioRefCtrl = TextEditingController();
    final refOpCtrl = TextEditingController();
    final netoCtrl = TextEditingController();
    final ivaCtrl = TextEditingController(text: '0');
    final totalCtrl = TextEditingController();
    final numOpCtrl = TextEditingController();
    final motivoCtrl = TextEditingController();

    String tipo = TipoMovimientoCuentaCorriente.facturaEmitida;
    DateTime fechaDoc = DateTime.now();
    DateTime? fechaVenc = client.plazoPagoDias != null && client.plazoPagoDias! > 0
        ? fechaDoc.add(Duration(days: client.plazoPagoDias!))
        : null;
    bool isSubmitting = false;
    String? formError;

    const selectableTipos = [
      TipoMovimientoCuentaCorriente.facturaEmitida,
      TipoMovimientoCuentaCorriente.notaCredito,
      TipoMovimientoCuentaCorriente.notaDebito,
      TipoMovimientoCuentaCorriente.abonoBancario,
      TipoMovimientoCuentaCorriente.descuentoComercial,
      TipoMovimientoCuentaCorriente.cesionFactoring,
    ];

    void syncFromNeto(String raw, StateSetter setDlgState) {
      final parsed = NumberUtils.parseClpInt(raw)?.toDouble() ?? 0.0;
      final calc = CuentaCorrienteService.calcularDesdeNeto(parsed);
      setDlgState(() {
        ivaCtrl.text = calc.iva.round().toString();
        totalCtrl.text = calc.total.round().toString();
      });
    }

    void syncFromBruto(String raw, StateSetter setDlgState) {
      final parsed = NumberUtils.parseClpInt(raw)?.toDouble() ?? 0.0;
      final calc = CuentaCorrienteService.calcularDesdeBruto(parsed);
      setDlgState(() {
        netoCtrl.text = calc.neto.round().toString();
        ivaCtrl.text = calc.iva.round().toString();
      });
    }

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final colors = ctx.heirlogColors;
          final periodo = CuentaCorrienteService.formatPeriodo(fechaDoc);
          final isClosedPeriod = _periodosCerrados.contains(periodo);

          return AlertDialog(
            backgroundColor: colors.cardBg,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Text(
              'Registrar Movimiento · ${client.razonSocial}',
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
            ),
            content: SizedBox(
              width: 520,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DropdownButtonFormField<String>(
                      initialValue: tipo,
                      dropdownColor: colors.cardBg,
                      style: TextStyle(color: colors.textPrimary, fontSize: 13),
                      decoration: InputDecoration(
                        labelText: 'Tipo de Movimiento',
                        labelStyle: TextStyle(color: colors.textSecondary),
                        filled: true,
                        fillColor: colors.inputFill,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      items: selectableTipos
                          .map((t) => DropdownMenuItem(
                                value: t,
                                child: Text(TipoMovimientoCuentaCorriente.label(t)),
                              ))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setDlgState(() => tipo = v);
                      },
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: folioCtrl,
                            style: TextStyle(color: colors.textPrimary, fontSize: 13),
                            decoration: InputDecoration(
                              labelText: 'Folio DTE / Documento',
                              hintText: 'Ej: 14137',
                              labelStyle: TextStyle(color: colors.textSecondary),
                              filled: true,
                              fillColor: colors.inputFill,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: folioRefCtrl,
                            style: TextStyle(color: colors.textPrimary, fontSize: 13),
                            decoration: InputDecoration(
                              labelText: tipo == TipoMovimientoCuentaCorriente.notaCredito
                                  ? 'Folio Factura Ref. *'
                                  : 'Folio Referencia (opc.)',
                              hintText: 'Ej: 14137',
                              labelStyle: TextStyle(color: colors.textSecondary),
                              filled: true,
                              fillColor: colors.inputFill,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: refOpCtrl,
                            style: TextStyle(color: colors.textPrimary, fontSize: 13),
                            decoration: InputDecoration(
                              labelText: 'Referencia LIQ / OT',
                              hintText: 'Ej: LIQ-042 / OT-889',
                              labelStyle: TextStyle(color: colors.textSecondary),
                              filled: true,
                              fillColor: colors.inputFill,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: numOpCtrl,
                            style: TextStyle(color: colors.textPrimary, fontSize: 13),
                            decoration: InputDecoration(
                              labelText: 'N° Operación Bancaria',
                              hintText: 'Opcional',
                              labelStyle: TextStyle(color: colors.textSecondary),
                              filled: true,
                              fillColor: colors.inputFill,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: netoCtrl,
                            keyboardType: TextInputType.number,
                            style: TextStyle(color: colors.textPrimary, fontSize: 13),
                            decoration: InputDecoration(
                              labelText: 'Monto Neto (\$)',
                              labelStyle: TextStyle(color: colors.textSecondary),
                              filled: true,
                              fillColor: colors.inputFill,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            onChanged: (v) => syncFromNeto(v, setDlgState),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: ivaCtrl,
                            readOnly: true,
                            style: TextStyle(color: colors.textSecondary, fontSize: 13),
                            decoration: InputDecoration(
                              labelText: 'IVA 19% (\$)',
                              labelStyle: TextStyle(color: colors.textSecondary),
                              filled: true,
                              fillColor: colors.surfaceElevated,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: totalCtrl,
                            keyboardType: TextInputType.number,
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                            decoration: InputDecoration(
                              labelText: 'Total Bruto (\$)',
                              labelStyle: TextStyle(color: colors.textSecondary),
                              filled: true,
                              fillColor: colors.inputFill,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            onChanged: (v) => syncFromBruto(v, setDlgState),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              final picked = await showHeirlogDatePicker(
                                context: ctx,
                                initialDate: fechaDoc,
                                firstDate: DateTime(2020),
                                lastDate: DateTime(2035),
                              );
                              if (picked != null) {
                                setDlgState(() {
                                  fechaDoc = picked;
                                  if (client.plazoPagoDias != null && client.plazoPagoDias! > 0) {
                                    fechaVenc = picked.add(Duration(days: client.plazoPagoDias!));
                                  }
                                });
                              }
                            },
                            icon: const Icon(Icons.calendar_today_outlined, size: 15),
                            label: Text('Fecha Doc: ${_dateFmt.format(fechaDoc)}'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              final picked = await showHeirlogDatePicker(
                                context: ctx,
                                initialDate: fechaVenc ?? fechaDoc,
                                firstDate: DateTime(2020),
                                lastDate: DateTime(2035),
                              );
                              if (picked != null) {
                                setDlgState(() => fechaVenc = picked);
                              }
                            },
                            icon: const Icon(Icons.event_available_outlined, size: 15),
                            label: Text(
                              fechaVenc != null
                                  ? 'Vence: ${_dateFmt.format(fechaVenc!)}'
                                  : 'Vencimiento (opc.)',
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: motivoCtrl,
                      maxLines: 2,
                      style: TextStyle(color: colors.textPrimary, fontSize: 13),
                      decoration: InputDecoration(
                        labelText: tipo == TipoMovimientoCuentaCorriente.descuentoComercial
                            ? 'Motivo del Descuento *'
                            : 'Observación / Motivo (opc.)',
                        labelStyle: TextStyle(color: colors.textSecondary),
                        filled: true,
                        fillColor: colors.inputFill,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                    if (isClosedPeriod) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: colors.dangerSoft,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: colors.danger.withValues(alpha: 0.5)),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.lock_outline, color: colors.danger, size: 18),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'El período $periodo está en PERIODO_CERRADO y no admite nuevos movimientos.',
                                style: TextStyle(
                                  color: colors.danger,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (formError != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        formError!,
                        style: TextStyle(
                          color: colors.danger,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: isSubmitting ? null : () => Navigator.pop(ctx, false),
                child: Text('Cancelar', style: TextStyle(color: colors.textSecondary)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.accent,
                  foregroundColor: colors.onAccent,
                ),
                onPressed: (isSubmitting || isClosedPeriod)
                    ? null
                    : () async {
                        final neto = NumberUtils.parseClpInt(netoCtrl.text)?.toDouble() ?? 0.0;
                        final iva = NumberUtils.parseClpInt(ivaCtrl.text)?.toDouble() ?? 0.0;
                        final total = NumberUtils.parseClpInt(totalCtrl.text)?.toDouble() ?? 0.0;
                        final estadoInicial = tipo == TipoMovimientoCuentaCorriente.cesionFactoring
                            ? EstadoDocumentoCuentaCorriente.cedidaFactoring
                            : EstadoDocumentoCuentaCorriente.pendiente;

                        final mov = MovimientoCuentaCorriente(
                          id: const Uuid().v4(),
                          idEmpresa: idEmpresa,
                          clienteId: client.id,
                          clienteNombre: client.razonSocial,
                          tipoMovimiento: tipo,
                          folioDte: folioCtrl.text.trim(),
                          folioReferencia: folioRefCtrl.text.trim().isEmpty
                              ? null
                              : folioRefCtrl.text.trim(),
                          referenciaOperativa: refOpCtrl.text.trim().isEmpty
                              ? null
                              : refOpCtrl.text.trim(),
                          montoNeto: neto,
                          montoIva: iva,
                          montoTotal: total,
                          fechaDocumento: fechaDoc,
                          fechaVencimiento: fechaVenc,
                          numeroOperacion: numOpCtrl.text.trim().isEmpty
                              ? null
                              : numOpCtrl.text.trim(),
                          motivo: motivoCtrl.text.trim().isEmpty ? null : motivoCtrl.text.trim(),
                          periodoContable: periodo,
                          estadoDocumento: estadoInicial,
                          creadoPor: userUid,
                          creadoAt: DateTime.now(),
                        );

                        setDlgState(() {
                          isSubmitting = true;
                          formError = null;
                        });
                        try {
                          await ref.read(cuentaCorrienteRepositoryProvider).registrarMovimiento(mov);
                          if (ctx.mounted) Navigator.pop(ctx, true);
                        } catch (e) {
                          setDlgState(() {
                            isSubmitting = false;
                            formError = e.toString();
                          });
                        }
                      },
                child: isSubmitting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Registrar Movimiento', style: TextStyle(fontWeight: FontWeight.w800)),
              ),
            ],
          );
        },
      ),
    );

    folioCtrl.dispose();
    folioRefCtrl.dispose();
    refOpCtrl.dispose();
    netoCtrl.dispose();
    ivaCtrl.dispose();
    totalCtrl.dispose();
    numOpCtrl.dispose();
    motivoCtrl.dispose();

    if (saved == true && mounted) {
      await _loadMandanteData(idEmpresa: idEmpresa, clienteId: client.id);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Movimiento registrado en Cuenta Corriente.'),
            backgroundColor: context.heirlogColors.success,
          ),
        );
      }
    }
  }

  static String _ventaDteLabel(int tipoDte) {
    return switch (tipoDte) {
      33 => '33 - Factura Electrónica',
      34 => '34 - Factura Exenta',
      56 => '56 - Nota de Débito',
      61 => '61 - Nota de Crédito',
      _ => 'DTE $tipoDte',
    };
  }

  Future<void> _openImportSiiDialog({
    required String idEmpresa,
    required ClientTariffModel client,
    required String userUid,
  }) async {
    SiiDteVentaParseResult? parseResult;
    DiagnosticoSiiLote? diagnostico;
    String? fileName;
    int selectedTipoDte = 33;
    String? dialogError;
    bool isImporting = false;

    void recomputeDiagnostico(StateSetter setDlgState) {
      final parsed = parseResult;
      if (parsed == null || parsed.esArchivoComprasEquivocado) {
        setDlgState(() => diagnostico = null);
        return;
      }
      final activeRows = parsed.tieneColumnaTipoDoc
          ? parsed.rows
          : parsed.rowsWithTipoDte(selectedTipoDte);
      final result = SiiDteCsvParser.diagnosticarLote(
        filas: activeRows,
        movimientosExistentes: _movimientos,
        advertenciasIniciales: parsed.warnings,
        rutMandanteEsperado: client.rut,
      );
      setDlgState(() {
        diagnostico = result;
        dialogError = null;
      });
    }

    void analyzeCsv(String raw, StateSetter setDlgState, {String? fileNameOverride}) {
      if (raw.trim().isEmpty) {
        setDlgState(() {
          parseResult = null;
          diagnostico = null;
          dialogError = null;
        });
        return;
      }
      final parsed = SiiDteCsvParser.parse(
        raw,
        fileName: fileNameOverride ?? fileName,
        periodoContableFallback: _selectedPeriodoContable,
      );
      if (parsed.esArchivoComprasEquivocado) {
        setDlgState(() {
          parseResult = parsed;
          diagnostico = null;
          dialogError = parsed.warnings.isNotEmpty
              ? parsed.warnings.first
              : 'Este archivo corresponde a un Registro de Compras (RCV_COMPRA) del SII. Impórtalo en CxP & Flujo de Caja.';
        });
        return;
      }
      parseResult = parsed;
      selectedTipoDte = parsed.tipoDteDetectado ?? 33;
      recomputeDiagnostico(setDlgState);
    }

    final importedCount = await showDialog<int>(
      context: context,
      builder: (ctx) => _SiiDialogControllerScope(
        builder: (ctx, csvCtrl) => StatefulBuilder(
          builder: (ctx, setDlgState) {
          final colors = ctx.heirlogColors;
          final listos = diagnostico?.listosParaImportar ?? const <SiiHallazgoFolio>[];
          final periodosBloqueados = listos
              .map((h) => h.row.periodoContable)
              .where((p) => _periodosCerrados.contains(p))
              .toSet();
          final hasClosedPeriod = periodosBloqueados.isNotEmpty;
          final isRcv42 = parseResult?.formatoDetectado == SiiDteVentaParseResult.formatoRcvVenta42;

          return AlertDialog(
            key: const Key('sii_cxc_import_dialog'),
            backgroundColor: colors.cardBg,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Row(
              children: [
                Icon(Icons.upload_file_outlined, color: colors.accent, size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Importar CSV SII (DTE Emitidos) · ${client.razonSocial}',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 15.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 720,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        OutlinedButton.icon(
                          key: const Key('sii_cxc_pick_file_btn'),
                          onPressed: isImporting
                              ? null
                              : () async {
                                  try {
                                    String pickedName;
                                    Uint8List? bytes;
                                    if (widget.onPickSiiFile != null) {
                                      final injected = await widget.onPickSiiFile!();
                                      if (injected == null) return;
                                      pickedName = injected.name;
                                      bytes = injected.bytes;
                                    } else {
                                      final picked = await FilePicker.pickFiles(
                                        type: FileType.custom,
                                        allowedExtensions: ['csv', 'txt'],
                                        withData: true,
                                      );
                                      if (picked == null || picked.files.isEmpty) return;
                                      final file = picked.files.first;
                                      pickedName = file.name;
                                      bytes = file.bytes;
                                    }
                                    if (bytes == null || bytes.isEmpty) {
                                      setDlgState(() {
                                        dialogError = 'No se pudo leer el contenido del archivo.';
                                      });
                                      return;
                                    }
                                    final decoded = SiiDteCsvParser.decodeBytes(bytes);
                                    csvCtrl.text = decoded;
                                    fileName = pickedName;
                                    analyzeCsv(decoded, setDlgState, fileNameOverride: pickedName);
                                  } catch (e) {
                                    setDlgState(() => dialogError = 'Error al cargar archivo: $e');
                                  }
                                },
                          icon: const Icon(Icons.folder_open_outlined, size: 17),
                          label: Text(fileName ?? 'Cargar archivo CSV SII'),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Formato oficial SII separado por ";" (15 y 42 columnas · RCV Ventas SII). También puedes pegar el CSV abajo.',
                            style: TextStyle(color: colors.textMuted, fontSize: 11.5),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      key: const Key('sii_cxc_csv_textfield'),
                      controller: csvCtrl,
                      maxLines: 5,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 11.5,
                        fontFamily: 'monospace',
                      ),
                      decoration: InputDecoration(
                        labelText: 'Contenido CSV SII (DTE Emitidos / RCV Ventas)',
                        hintText: 'Nro;Tipo Venta;Rut cliente;Razon Social;Folio;Fecha Docto;...',
                        labelStyle: TextStyle(color: colors.textSecondary),
                        filled: true,
                        fillColor: colors.inputFill,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      onChanged: (v) {
                        fileName = null;
                        analyzeCsv(v, setDlgState);
                      },
                    ),
                    if (parseResult != null && !parseResult!.esArchivoComprasEquivocado) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            key: const Key('sii_cxc_dte_chip'),
                            child: _buildMiniPill(
                              colors,
                              label:
                                  '${isRcv42 ? 'RCV Ventas (42 cols)' : 'DTE Emitidos (15 cols)'} · ${_ventaDteLabel(selectedTipoDte)}',
                              fg: colors.accent,
                              bg: colors.surfaceElevated,
                            ),
                          ),
                          if (parseResult!.periodoContableAsignado != null)
                            Container(
                              key: const Key('sii_cxc_periodo_chip'),
                              child: _buildMiniPill(
                                colors,
                                label: 'Período: ${parseResult!.periodoContableAsignado}',
                                fg: colors.info,
                                bg: colors.infoSoft,
                              ),
                            ),
                        ],
                      ),
                      if (parseResult!.requiereSelectorTipoDte) ...[
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          decoration: BoxDecoration(
                            color: colors.warningSoft,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: colors.warning.withValues(alpha: 0.45)),
                          ),
                          child: Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                'Tipo DTE del CSV (sin código en archivo ni columna Tipo Doc):',
                                style: TextStyle(
                                  color: colors.textPrimary,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              SizedBox(
                                width: 220,
                                child: DropdownButtonFormField<int>(
                                  key: const Key('sii_cxc_tipo_dte_dropdown'),
                                  initialValue: selectedTipoDte,
                                  isExpanded: true,
                                  isDense: true,
                                  dropdownColor: colors.cardBg,
                                  style: TextStyle(color: colors.textPrimary, fontSize: 12),
                                  decoration: InputDecoration(
                                    filled: true,
                                    fillColor: colors.inputFill,
                                    contentPadding:
                                        const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                  ),
                                  items: SiiDteCsvParser.validSiiVentaDteCodes
                                      .map((code) => DropdownMenuItem<int>(
                                            value: code,
                                            child: Text(_ventaDteLabel(code)),
                                          ))
                                      .toList(),
                                  onChanged: (val) {
                                    if (val != null) {
                                      selectedTipoDte = val;
                                      recomputeDiagnostico(setDlgState);
                                    }
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                    if (diagnostico != null) ...[
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          _buildMiniPill(
                            colors,
                            label: 'Listos (Acuse Recibo): ${diagnostico!.listosParaImportar.length}',
                            fg: colors.success,
                            bg: colors.successSoft,
                          ),
                          _buildMiniPill(
                            colors,
                            label: 'Ya registrados: ${diagnostico!.yaRegistrados.length}',
                            fg: colors.info,
                            bg: colors.infoSoft,
                          ),
                          _buildMiniPill(
                            colors,
                            label:
                                'IVA en Riesgo: ${NumberUtils.formatClp(diagnostico!.totalIvaEnRiesgo)}',
                            fg: diagnostico!.totalIvaEnRiesgo > 0 ? colors.danger : colors.textMuted,
                            bg: diagnostico!.totalIvaEnRiesgo > 0
                                ? colors.dangerSoft
                                : colors.surfaceElevated,
                          ),
                          _buildMiniPill(
                            colors,
                            label: 'Semáforo 8d (Ley 19.983): ${diagnostico!.semaforoLey19983.length}',
                            fg: colors.warning,
                            bg: colors.warningSoft,
                          ),
                          if (diagnostico!.otrosMandantesOmitidos.isNotEmpty)
                            Container(
                              key: const Key('sii_otros_mandantes_chip'),
                              child: _buildMiniPill(
                                colors,
                                label:
                                    'Otros mandantes omitidos: ${diagnostico!.otrosMandantesOmitidos.length}',
                                fg: colors.textSecondary,
                                bg: colors.surfaceElevated,
                              ),
                            ),
                        ],
                      ),
                      if (diagnostico!.alertasReclamados.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: colors.dangerSoft,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: colors.danger.withValues(alpha: 0.6)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(Icons.report_problem_outlined, color: colors.danger, size: 18),
                                  const SizedBox(width: 6),
                                  Text(
                                    'Alertas Tributarias — Folios Reclamados / IVA en Riesgo',
                                    style: TextStyle(
                                      color: colors.danger,
                                      fontWeight: FontWeight.w800,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              ...diagnostico!.alertasReclamados.map(
                                (a) => Padding(
                                  padding: const EdgeInsets.only(top: 3),
                                  child: Text(
                                    '• ${a.mensaje}',
                                    style: TextStyle(color: colors.textPrimary, fontSize: 12),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (diagnostico!.semaforoLey19983.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: colors.warningSoft,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: colors.warning.withValues(alpha: 0.5)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Semáforo Ley 19.983 (8 días corridos sin Acuse Recibo)',
                                style: TextStyle(
                                  color: colors.warning,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 12.5,
                                ),
                              ),
                              const SizedBox(height: 6),
                              ...diagnostico!.semaforoLey19983.map(
                                (s) => Padding(
                                  padding: const EdgeInsets.only(top: 3),
                                  child: Text(
                                    '• [${s.nivel}] ${s.resumen}',
                                    style: TextStyle(color: colors.textPrimary, fontSize: 12),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (listos.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text(
                          'Vista previa de documentos a crear (${listos.length} · Total Bruto: ${NumberUtils.formatClp(diagnostico!.totalBrutoListos)})',
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Container(
                          constraints: const BoxConstraints(maxHeight: 190),
                          decoration: BoxDecoration(
                            color: colors.surfaceElevated,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: colors.border),
                          ),
                          child: ListView.separated(
                            shrinkWrap: true,
                            itemCount: listos.length,
                            separatorBuilder: (_, _) => Divider(height: 1, color: colors.border),
                            itemBuilder: (_, idx) {
                              final row = listos[idx].row;
                              return ListTile(
                                dense: true,
                                title: Text(
                                  '[DTE ${row.tipoDte}] Folio #${row.folio} · ${_dateFmt.format(row.fechaDocto)} (${row.periodoContable})',
                                  style: TextStyle(
                                    color: colors.textPrimary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                subtitle: Text(
                                  'Neto ${NumberUtils.formatClp(row.montoNeto)} · IVA ${NumberUtils.formatClp(row.montoIva)}',
                                  style: TextStyle(color: colors.textSecondary, fontSize: 11),
                                ),
                                trailing: Text(
                                  NumberUtils.formatClp(row.montoTotal),
                                  style: TextStyle(
                                    color: colors.textPrimary,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 12.5,
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                      if (hasClosedPeriod) ...[
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: colors.dangerSoft,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: colors.danger.withValues(alpha: 0.5)),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.lock_outline, color: colors.danger, size: 18),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Importación bloqueada: el período ${periodosBloqueados.join(", ")} se encuentra en PERIODO_CERRADO.',
                                  style: TextStyle(
                                    color: colors.danger,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                    if (dialogError != null) ...[
                      const SizedBox(height: 10),
                      Container(
                        key: const Key('sii_cxc_dialog_error'),
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: colors.dangerSoft,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: colors.danger.withValues(alpha: 0.5)),
                        ),
                        child: Text(
                          dialogError!,
                          style: TextStyle(
                            color: colors.danger,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: isImporting ? null : () => Navigator.pop(ctx),
                child: Text('Cerrar', style: TextStyle(color: colors.textSecondary)),
              ),
              ElevatedButton.icon(
                key: const Key('sii_cxc_confirm_import_btn'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.accent,
                  foregroundColor: colors.onAccent,
                ),
                onPressed: (isImporting || listos.isEmpty || hasClosedPeriod)
                    ? null
                    : () async {
                        setDlgState(() {
                          isImporting = true;
                          dialogError = null;
                        });
                        try {
                          const uuid = Uuid();
                          final movs = SiiDteCsvParser.construirMovimientosParaImportar(
                            listos: listos,
                            idEmpresa: idEmpresa,
                            clienteId: client.id,
                            clienteNombre: client.razonSocial,
                            creadoPor: userUid,
                            plazoPagoDias: client.plazoPagoDias,
                            idBuilder: (_) => uuid.v4(),
                          );
                          final count = await ref
                              .read(cuentaCorrienteRepositoryProvider)
                              .importarMovimientosSii(movs);
                          if (ctx.mounted) Navigator.pop(ctx, count);
                        } catch (e) {
                          setDlgState(() {
                            isImporting = false;
                            dialogError = e.toString();
                          });
                        }
                      },
                icon: isImporting
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.check_circle_outline, size: 17),
                label: Text(
                  'Confirmar e Importar (${listos.length})',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            ],
          );
          },
        ),
      ),
    );

    if (importedCount != null && importedCount > 0 && mounted) {
      await _loadMandanteData(idEmpresa: idEmpresa, clienteId: client.id);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('$importedCount documento(s) SII importado(s) en Cuenta Corriente.'),
            backgroundColor: context.heirlogColors.success,
          ),
        );
      }
    }
  }

  Future<void> _openConciliarBciDialog({
    required String idEmpresa,
    required ClientTariffModel client,
    required String userUid,
  }) async {
    const adapter = BciPaymentNoticeAdapter();
    ResultadoConciliacionNomina? resultado;
    String? dialogError;
    bool isApplying = false;

    void analyzeNotice(String raw, StateSetter setDlgState) {
      if (raw.trim().isEmpty) {
        setDlgState(() {
          resultado = null;
          dialogError = null;
        });
        return;
      }
      final notice = adapter.parse(raw);
      final conciliacion = ConciliacionBancariaService.conciliarNomina(
        nomina: notice,
        movimientosMandante: _movimientosConContextoNc,
        idEmpresa: idEmpresa,
        clienteId: client.id,
        clienteNombre: client.razonSocial,
        creadoPor: userUid,
      );
      setDlgState(() {
        resultado = conciliacion;
        dialogError = null;
      });
    }

    final appliedCount = await showDialog<int>(
      context: context,
      builder: (ctx) => _SiiDialogControllerScope(
        builder: (ctx, textCtrl) => StatefulBuilder(
          builder: (ctx, setDlgState) {
            final colors = ctx.heirlogColors;
            final res = resultado;
            final aplicables = res?.lineasAplicables ?? const <ResultadoConciliacionLinea>[];

            final periodosAfectados = <String>{};
            if (res != null) {
              periodosAfectados.add(CuentaCorrienteService.formatPeriodo(res.nomina.fechaPago));
              for (final item in aplicables) {
                if (item.facturaMatched != null) {
                  periodosAfectados.add(item.facturaMatched!.periodoContable);
                }
              }
            }
            final periodosBloqueados =
                periodosAfectados.where((p) => _periodosCerrados.contains(p)).toSet();
            final hasClosedPeriod = periodosBloqueados.isNotEmpty;

            return AlertDialog(
              key: const Key('bci_dialog'),
              backgroundColor: colors.cardBg,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Row(
              children: [
                Icon(Icons.account_balance_outlined, color: colors.accent, size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Conciliar Nómina Banco BCI · ${client.razonSocial}',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 15.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 780,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        OutlinedButton.icon(
                          onPressed: isApplying
                              ? null
                              : () async {
                                  try {
                                    final picked = await FilePicker.pickFiles(
                                      type: FileType.custom,
                                      allowedExtensions: ['txt', 'csv'],
                                      withData: true,
                                    );
                                    if (picked == null || picked.files.isEmpty) return;
                                    final bytes = picked.files.first.bytes;
                                    if (bytes == null) return;
                                    final decoded = SiiDteCsvParser.decodeBytes(bytes);
                                    textCtrl.text = decoded;
                                    analyzeNotice(decoded, setDlgState);
                                  } catch (e) {
                                    setDlgState(() => dialogError = 'Error al leer archivo: $e');
                                  }
                                },
                          icon: const Icon(Icons.attach_file, size: 17),
                          label: const Text('Cargar .txt / .csv'),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Pega el correo completo de pagos@bci.cl o carga un archivo para conciliar y detectar compensaciones NC automáticamente.',
                            style: TextStyle(color: colors.textMuted, fontSize: 11.5),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      key: const Key('bci_notice_textfield'),
                      controller: textCtrl,
                      maxLines: 6,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 11.5,
                        fontFamily: 'monospace',
                      ),
                      decoration: InputDecoration(
                        labelText: 'Texto del Aviso de Pago Banco BCI',
                        hintText:
                            'Fecha de Pago: 15/04/2026\nFolio | Banco Destino | Número de Documento | Forma de Pago | Monto',
                        labelStyle: TextStyle(color: colors.textSecondary),
                        filled: true,
                        fillColor: colors.inputFill,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      onChanged: (v) => analyzeNotice(v, setDlgState),
                    ),
                    if (res != null) ...[
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          _buildMiniPill(
                            colors,
                            label: 'Fecha Pago: ${_dateFmt.format(res.nomina.fechaPago)}',
                            fg: colors.info,
                            bg: colors.infoSoft,
                          ),
                          _buildMiniPill(
                            colors,
                            label: 'Exactos: ${res.countPagosExactos}',
                            fg: colors.success,
                            bg: colors.successSoft,
                          ),
                          _buildMiniPill(
                            colors,
                            label: 'Compensación NC: ${res.countCompensacionesNc}',
                            fg: colors.accent,
                            bg: colors.accentSoft,
                          ),
                          _buildMiniPill(
                            colors,
                            label: 'En Disputa: ${res.countEnDisputa}',
                            fg: res.countEnDisputa > 0 ? colors.danger : colors.textMuted,
                            bg: res.countEnDisputa > 0
                                ? colors.dangerSoft
                                : colors.surfaceElevated,
                          ),
                          if (res.countNoEncontrados > 0)
                            _buildMiniPill(
                              colors,
                              label: 'No encontrados: ${res.countNoEncontrados}',
                              fg: colors.warning,
                              bg: colors.warningSoft,
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Saldo a favor NC proyectado tras aplicar: ${NumberUtils.formatClp(res.resumenProyectado.saldoFavorMandante.round())}',
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (res.resultados.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Container(
                          constraints: const BoxConstraints(maxHeight: 240),
                          decoration: BoxDecoration(
                            color: colors.surfaceElevated,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: colors.border),
                          ),
                          child: SingleChildScrollView(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: DataTable(
                                headingRowHeight: 36,
                                dataRowMinHeight: 36,
                                dataRowMaxHeight: 48,
                                columns: [
                                  DataColumn(label: Text('Folio DTE', style: TextStyle(color: colors.textSecondary, fontSize: 11.5, fontWeight: FontWeight.bold))),
                                  DataColumn(label: Text('Op. Banco', style: TextStyle(color: colors.textSecondary, fontSize: 11.5, fontWeight: FontWeight.bold))),
                                  DataColumn(numeric: true, label: Text('Facturado', style: TextStyle(color: colors.textSecondary, fontSize: 11.5, fontWeight: FontWeight.bold))),
                                  DataColumn(numeric: true, label: Text('Abonado', style: TextStyle(color: colors.textSecondary, fontSize: 11.5, fontWeight: FontWeight.bold))),
                                  DataColumn(numeric: true, label: Text('Diferencia', style: TextStyle(color: colors.textSecondary, fontSize: 11.5, fontWeight: FontWeight.bold))),
                                  DataColumn(label: Text('Clasificación', style: TextStyle(color: colors.textSecondary, fontSize: 11.5, fontWeight: FontWeight.bold))),
                                ],
                                rows: res.resultados.map((r) {
                                  late final Color badgeFg;
                                  late final Color badgeBg;
                                  switch (r.clasificacion) {
                                    case TipoResultadoConciliacionLinea.pagoExacto:
                                      badgeFg = colors.success;
                                      badgeBg = colors.successSoft;
                                      break;
                                    case TipoResultadoConciliacionLinea.compensacionNcDetectada:
                                      badgeFg = colors.accent;
                                      badgeBg = colors.accentSoft;
                                      break;
                                    case TipoResultadoConciliacionLinea.pagoParcialEnDisputa:
                                      badgeFg = colors.danger;
                                      badgeBg = colors.dangerSoft;
                                      break;
                                    case TipoResultadoConciliacionLinea.folioNoEncontrado:
                                      badgeFg = colors.warning;
                                      badgeBg = colors.warningSoft;
                                      break;
                                  }

                                  return DataRow(
                                    cells: [
                                      DataCell(Text('#${r.lineaBanco.folioDte}', style: TextStyle(color: colors.textPrimary, fontSize: 12, fontWeight: FontWeight.w700))),
                                      DataCell(Text(r.lineaBanco.folioOperacion, style: TextStyle(color: colors.textSecondary, fontSize: 11.5))),
                                      DataCell(Text(NumberUtils.formatClp(r.montoFacturadoBruto.round()), style: TextStyle(color: colors.textPrimary, fontSize: 12))),
                                      DataCell(Text(NumberUtils.formatClp(r.montoAbonado.round()), style: TextStyle(color: colors.textPrimary, fontSize: 12, fontWeight: FontWeight.w700))),
                                      DataCell(
                                        Text(
                                          NumberUtils.formatClp(r.diferencia.round()),
                                          style: TextStyle(
                                            color: r.diferencia > 0 ? colors.danger : colors.textSecondary,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                      DataCell(
                                        _buildMiniPill(
                                          colors,
                                          label: r.clasificacion ==
                                                  TipoResultadoConciliacionLinea
                                                      .compensacionNcDetectada
                                              ? 'Comp. NC #${r.asientoCompensacionPropuesto?.folioReferencia ?? ''}'
                                              : r.clasificacion.label,
                                          fg: badgeFg,
                                          bg: badgeBg,
                                        ),
                                      ),
                                    ],
                                  );
                                }).toList(),
                              ),
                            ),
                          ),
                        ),
                      ],
                      if (res.tieneDisputas) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: colors.dangerSoft,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: colors.danger.withValues(alpha: 0.5)),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.mail_outline, color: colors.danger, size: 18),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Se detectaron ${res.countEnDisputa} factura(s) con diferencia sin NC que la cubra.',
                                  style: TextStyle(
                                    color: colors.textPrimary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              OutlinedButton.icon(
                                onPressed: () async {
                                  final borrador = ConciliacionBancariaService.generarBorradorReclamo(
                                    clienteNombre: client.razonSocial,
                                    fechaNomina: res.nomina.fechaPago,
                                    lineasEnDisputa: res.lineasEnDisputa,
                                    bancoNombre: res.nomina.bankName,
                                  );
                                  await Clipboard.setData(
                                    ClipboardData(text: borrador.textoCompleto),
                                  );
                                  if (mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          'Borrador de reclamo copiado (${NumberUtils.formatClp(borrador.saldoPendienteTotal)} pendiente).',
                                        ),
                                        backgroundColor: colors.info,
                                      ),
                                    );
                                  }
                                },
                                icon: const Icon(Icons.copy_all_outlined, size: 16),
                                label: const Text('Copiar Borrador de Reclamo'),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (hasClosedPeriod) ...[
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: colors.dangerSoft,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: colors.danger.withValues(alpha: 0.5)),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.lock_outline, color: colors.danger, size: 18),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Conciliación bloqueada: el período ${periodosBloqueados.join(", ")} está en PERIODO_CERRADO.',
                                  style: TextStyle(
                                    color: colors.danger,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                    if (dialogError != null) ...[
                      const SizedBox(height: 10),
                      Container(
                        key: const Key('bci_dialog_error'),
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: colors.dangerSoft,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: colors.danger.withValues(alpha: 0.55)),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.error_outline, color: colors.danger, size: 18),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                dialogError!,
                                style: TextStyle(
                                  color: colors.danger,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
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
            actions: [
              TextButton(
                onPressed: isApplying ? null : () => Navigator.pop(ctx),
                child: Text('Cerrar', style: TextStyle(color: colors.textSecondary)),
              ),
              ElevatedButton.icon(
                key: const Key('bci_confirm_apply_btn'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.accent,
                  foregroundColor: colors.onAccent,
                ),
                onPressed: (isApplying || res == null || aplicables.isEmpty || hasClosedPeriod)
                    ? null
                    : () async {
                        setDlgState(() {
                          isApplying = true;
                          dialogError = null;
                        });
                        try {
                          final applied = await ref
                              .read(cuentaCorrienteRepositoryProvider)
                              .aplicarConciliacionNomina(
                                conciliacion: res,
                                idEmpresa: idEmpresa,
                                updatedBy: userUid,
                              );
                          if (ctx.mounted) Navigator.pop(ctx, applied);
                        } catch (e) {
                          setDlgState(() {
                            isApplying = false;
                            dialogError = e.toString();
                          });
                        }
                      },
                icon: isApplying
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.done_all_outlined, size: 17),
                label: Text(
                  'Confirmar y Aplicar Lote (${aplicables.length})',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            ],
          );
          },
        ),
      ),
    );

    if (appliedCount != null && appliedCount > 0 && mounted) {
      await _loadMandanteData(idEmpresa: idEmpresa, clienteId: client.id);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Nómina BCI conciliada: $appliedCount factura(s) actualizada(s).'),
            backgroundColor: context.heirlogColors.success,
          ),
        );
      }
    }
  }

  Future<void> _aplicarCompensacionFila({
    required MovimientoCuentaCorriente factura,
    required ResultadoImputacionMixta resultado,
    required String idEmpresa,
    required String clienteId,
    required String userUid,
  }) async {
    try {
      await ref.read(cuentaCorrienteRepositoryProvider).aplicarCompensacionNcEnUnClic(
            factura: factura,
            resultado: resultado,
            updatedBy: userUid,
          );
      if (!mounted) return;
      await _loadMandanteData(idEmpresa: idEmpresa, clienteId: clienteId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Compensación NC #${resultado.asientoCompensacionPropuesto?.folioReferencia ?? ''} aplicada a Factura #${factura.folioDte}.',
            ),
            backgroundColor: context.heirlogColors.success,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('No se pudo aplicar compensación: $e'),
          backgroundColor: context.heirlogColors.danger,
        ),
      );
    }
  }

  Future<void> _copiarReclamoFila({
    required MovimientoCuentaCorriente factura,
    required String clienteNombre,
  }) async {
    final diferencia = (factura.montoTotal - factura.montoAbonado).clamp(0.0, double.infinity);
    final linea = ResultadoConciliacionLinea(
      lineaBanco: BankPaymentLine(
        folioOperacion: factura.numeroOperacion ?? 'S/N',
        bancoDestino: 'Banco',
        folioDte: factura.folioDte,
        formaPago: 'Transferencia',
        montoAbonado: factura.montoAbonado.round(),
      ),
      clasificacion: TipoResultadoConciliacionLinea.pagoParcialEnDisputa,
      facturaMatched: factura,
      montoFacturadoBruto: factura.montoTotal,
      montoAbonado: factura.montoAbonado,
      diferencia: diferencia,
      detalle: 'Diferencia pendiente en Factura #${factura.folioDte}',
    );
    final borrador = ConciliacionBancariaService.generarBorradorReclamo(
      clienteNombre: clienteNombre,
      fechaNomina: factura.updatedAt ?? factura.fechaDocumento,
      lineasEnDisputa: [linea],
    );
    await Clipboard.setData(ClipboardData(text: borrador.textoCompleto));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Borrador de reclamo copiado para Factura #${factura.folioDte} (${NumberUtils.formatClp(diferencia.round())}).',
          ),
          backgroundColor: context.heirlogColors.info,
        ),
      );
    }
  }

  Future<void> _confirmarCerrarPeriodo({
    required String idEmpresa,
    required String clienteId,
    required String periodo,
    required String userUid,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final colors = ctx.heirlogColors;
        return AlertDialog(
          backgroundColor: colors.cardBg,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(
            children: [
              Icon(Icons.lock_outline, color: colors.danger, size: 22),
              const SizedBox(width: 8),
              Text(
                'Cerrar Período Contable $periodo',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 460,
            child: Text(
              'Al confirmar, el período $periodo pasará a estado inmutable PERIODO_CERRADO en Firestore '
              '(cierres_contables/${idEmpresa}_$periodo).\n\n'
              'No se podrán registrar nuevos movimientos, importar CSV SII ni modificar conciliaciones '
              'sobre este mes. ¿Deseas congelar el período ahora?',
              style: TextStyle(color: colors.textPrimary, fontSize: 13),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('Cancelar', style: TextStyle(color: colors.textSecondary)),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: colors.danger,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.lock, size: 16),
              label: const Text('Confirmar Cierre Inmutable', style: TextStyle(fontWeight: FontWeight.w800)),
            ),
          ],
        );
      },
    );

    if (confirmed != true || !mounted) return;
    try {
      await ref.read(cuentaCorrienteRepositoryProvider).cerrarPeriodoContable(
            idEmpresa: idEmpresa,
            periodo: periodo,
            cerradoPor: userUid,
          );
      if (!mounted) return;
      await _loadMandanteData(idEmpresa: idEmpresa, clienteId: clienteId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Período $periodo congelado en estado PERIODO_CERRADO.'),
            backgroundColor: context.heirlogColors.success,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('No se pudo cerrar el período: $e'),
          backgroundColor: context.heirlogColors.danger,
        ),
      );
    }
  }

  void _exportarPaqueteContador({
    required ClientTariffModel client,
  }) {
    final periodoLabel = _selectedPeriodoContable ??
        (_selectedYear != null ? '${_selectedYear!}' : 'HISTORICO');
    final isClosed = _selectedPeriodoContable != null &&
        _periodosCerrados.contains(_selectedPeriodoContable);
    final csv = CuentaCorrienteService.generarCsvPaqueteContador(
      periodo: periodoLabel,
      clienteNombre: client.razonSocial,
      movimientos: _movimientos,
      estadoCerrado: isClosed,
    );
    final slug = client.razonSocial
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    downloadCsvFile('paquete_contador_${periodoLabel}_$slug.csv', csv);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Paquete Contador ($periodoLabel) generado para Excel Chile (UTF-8 BOM).'),
        backgroundColor: context.heirlogColors.info,
      ),
    );
  }

  Future<void> _openReversarViajeNcDialog({
    required TripModel trip,
    required String idEmpresa,
  }) async {
    final ncCtrl = TextEditingController();
    final motivoCtrl = TextEditingController();
    String? dlgError;
    bool saving = false;

    final updated = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final colors = ctx.heirlogColors;
          return AlertDialog(
            backgroundColor: colors.cardBg,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Text(
              'Reversar Liquidación por NC · ${trip.containerNumber ?? trip.guideNumber ?? trip.id}',
              style: TextStyle(color: colors.textPrimary, fontSize: 15, fontWeight: FontWeight.w800),
            ),
            content: SizedBox(
              width: 440,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: ncCtrl,
                    style: TextStyle(color: colors.textPrimary, fontSize: 13),
                    decoration: InputDecoration(
                      labelText: 'Folio Nota de Crédito *',
                      hintText: 'Ej: 401',
                      labelStyle: TextStyle(color: colors.textSecondary),
                      filled: true,
                      fillColor: colors.inputFill,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: motivoCtrl,
                    style: TextStyle(color: colors.textPrimary, fontSize: 13),
                    decoration: InputDecoration(
                      labelText: 'Motivo (opcional)',
                      hintText: 'Ej: Refacturación por cambio de tarifa',
                      labelStyle: TextStyle(color: colors.textSecondary),
                      filled: true,
                      fillColor: colors.inputFill,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                  if (dlgError != null) ...[
                    const SizedBox(height: 8),
                    Text(dlgError!, style: TextStyle(color: colors.danger, fontSize: 12)),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(ctx, false),
                child: Text('Cancelar', style: TextStyle(color: colors.textSecondary)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.warning,
                  foregroundColor: Colors.black,
                ),
                onPressed: saving
                    ? null
                    : () async {
                        setDlgState(() {
                          saving = true;
                          dlgError = null;
                        });
                        try {
                          final reversed = ReliquidacionViajesService.reversarPorNotaCredito(
                            trip: trip,
                            folioNc: ncCtrl.text.trim(),
                            motivo: motivoCtrl.text.trim(),
                          );
                          await ref.read(cuentaCorrienteRepositoryProvider).persistirReliquidacionViaje(
                                updatedTrip: reversed,
                                idEmpresa: idEmpresa,
                              );
                          if (ctx.mounted) Navigator.pop(ctx, true);
                        } catch (e) {
                          setDlgState(() {
                            saving = false;
                            dlgError = e.toString();
                          });
                        }
                      },
                child: const Text('Reversar (REVERSADA_NC)', style: TextStyle(fontWeight: FontWeight.w800)),
              ),
            ],
          );
        },
      ),
    );

    ncCtrl.dispose();
    motivoCtrl.dispose();
    if (updated == true && mounted) {
      await _loadAnalyticsData(idEmpresa: idEmpresa);
    }
  }

  Future<void> _openReliquidarViajeDialog({
    required TripModel trip,
    required String idEmpresa,
  }) async {
    final liqCtrl = TextEditingController();
    final folioCtrl = TextEditingController();
    String? dlgError;
    bool saving = false;

    final updated = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final colors = ctx.heirlogColors;
          return AlertDialog(
            backgroundColor: colors.cardBg,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Text(
              'Re-liquidar Viaje · ${trip.containerNumber ?? trip.guideNumber ?? trip.id}',
              style: TextStyle(color: colors.textPrimary, fontSize: 15, fontWeight: FontWeight.w800),
            ),
            content: SizedBox(
              width: 440,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: liqCtrl,
                    style: TextStyle(color: colors.textPrimary, fontSize: 13),
                    decoration: InputDecoration(
                      labelText: 'ID Nueva Liquidación *',
                      hintText: 'Ej: LIQ-2026-088',
                      labelStyle: TextStyle(color: colors.textSecondary),
                      filled: true,
                      fillColor: colors.inputFill,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: folioCtrl,
                    style: TextStyle(color: colors.textPrimary, fontSize: 13),
                    decoration: InputDecoration(
                      labelText: 'Nuevo Folio DTE',
                      hintText: 'Ej: 14250',
                      labelStyle: TextStyle(color: colors.textSecondary),
                      filled: true,
                      fillColor: colors.inputFill,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                  if (dlgError != null) ...[
                    const SizedBox(height: 8),
                    Text(dlgError!, style: TextStyle(color: colors.danger, fontSize: 12)),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(ctx, false),
                child: Text('Cancelar', style: TextStyle(color: colors.textSecondary)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.accent,
                  foregroundColor: colors.onAccent,
                ),
                onPressed: saving
                    ? null
                    : () async {
                        setDlgState(() {
                          saving = true;
                          dlgError = null;
                        });
                        try {
                          final reliquidated = ReliquidacionViajesService.asociarLiquidacionActiva(
                            trip: trip,
                            liquidacionId: liqCtrl.text.trim(),
                            folioDte: folioCtrl.text.trim(),
                            motivo: 'Re-liquidación tras NC',
                          );
                          await ref.read(cuentaCorrienteRepositoryProvider).persistirReliquidacionViaje(
                                updatedTrip: reliquidated,
                                idEmpresa: idEmpresa,
                              );
                          if (ctx.mounted) Navigator.pop(ctx, true);
                        } catch (e) {
                          setDlgState(() {
                            saving = false;
                            dlgError = e.toString();
                          });
                        }
                      },
                child: const Text('Asociar Liquidación ACTIVA', style: TextStyle(fontWeight: FontWeight.w800)),
              ),
            ],
          );
        },
      ),
    );

    liqCtrl.dispose();
    folioCtrl.dispose();
    if (updated == true && mounted) {
      await _loadAnalyticsData(idEmpresa: idEmpresa);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.heirlogColors;
    final userProfile = ref.watch(currentUserProfileProvider).value;
    final idEmpresa = (userProfile?.idEmpresa ?? '').trim();
    final clientsAsync = ref.watch(companyClientsProvider(idEmpresa));

    return clientsAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(
        child: Text('Error cargando mandantes: $e', style: TextStyle(color: colors.danger)),
      ),
      data: (clients) {
        if (clients.isEmpty) {
          return Center(
            child: Text(
              'Aún no hay mandantes registrados en Clientes & Tarifario.',
              style: TextStyle(color: colors.textSecondary, fontSize: 14),
            ),
          );
        }

        final selectedClient = clients.firstWhere(
          (c) => c.id == _selectedClientId,
          orElse: () => clients.first,
        );

        if (_selectedClientId != selectedClient.id) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            setState(() => _selectedClientId = selectedClient.id);
            _loadMandanteData(idEmpresa: idEmpresa, clienteId: selectedClient.id);
          });
        }

        final resumen = CuentaCorrienteService.calcularResumenMandante(
          _movimientosConContextoNc,
          clienteId: selectedClient.id,
          clienteNombre: selectedClient.razonSocial,
        );
        final aging = CuentaCorrienteService.calcularAgingYFactoring(
          movimientos: _movimientos,
          plazoPagoDiasDefault: selectedClient.plazoPagoDias,
        );
        final isSelectedPeriodClosed = _selectedPeriodoContable != null &&
            _periodosCerrados.contains(_selectedPeriodoContable);
        final canClosePeriod =
            (userProfile?.rol == 'ADMIN' || (userProfile?.isSuperAdmin ?? false)) &&
                _selectedPeriodoContable != null;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Barra superior: Selector de Mandante + Filtro Año/Período + Botones
            Wrap(
              spacing: 10,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 280,
                  child: DropdownButtonFormField<String>(
                    initialValue: selectedClient.id,
                    isExpanded: true,
                    dropdownColor: colors.cardBg,
                    style: TextStyle(color: colors.textPrimary, fontSize: 13.5),
                    decoration: InputDecoration(
                      labelText: 'Mandante',
                      labelStyle: TextStyle(color: colors.textSecondary),
                      filled: true,
                      fillColor: colors.inputFill,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: colors.border),
                      ),
                    ),
                    items: clients
                        .map((c) => DropdownMenuItem(
                              value: c.id,
                              child: Text(
                                c.plazoPagoDias != null
                                    ? '${c.razonSocial} (${c.plazoPagoDias}d)'
                                    : c.razonSocial,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ))
                        .toList(),
                    onChanged: (val) {
                      if (val == null) return;
                      setState(() => _selectedClientId = val);
                      _loadMandanteData(idEmpresa: idEmpresa, clienteId: val);
                    },
                  ),
                ),
                SizedBox(
                  width: 118,
                  child: DropdownButtonFormField<int?>(
                    initialValue: _selectedYear,
                    isExpanded: true,
                    dropdownColor: colors.cardBg,
                    style: TextStyle(color: colors.textPrimary, fontSize: 13),
                    decoration: InputDecoration(
                      labelText: 'Año',
                      labelStyle: TextStyle(color: colors.textSecondary),
                      filled: true,
                      fillColor: colors.inputFill,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: colors.border),
                      ),
                    ),
                    items: [
                      const DropdownMenuItem<int?>(value: null, child: Text('Todos')),
                      ...List.generate(4, (i) => DateTime.now().year - i).map(
                        (y) => DropdownMenuItem<int?>(value: y, child: Text('$y')),
                      ),
                    ],
                    onChanged: (val) {
                      setState(() {
                        _selectedYear = val;
                        if (val == null) _selectedMonth = null;
                      });
                      _loadMandanteData(idEmpresa: idEmpresa, clienteId: selectedClient.id);
                    },
                  ),
                ),
                SizedBox(
                  width: 130,
                  child: DropdownButtonFormField<int?>(
                    initialValue: _selectedMonth,
                    isExpanded: true,
                    dropdownColor: colors.cardBg,
                    style: TextStyle(color: colors.textPrimary, fontSize: 13),
                    decoration: InputDecoration(
                      labelText: 'Período',
                      labelStyle: TextStyle(color: colors.textSecondary),
                      filled: true,
                      fillColor: colors.inputFill,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: colors.border),
                      ),
                    ),
                    items: [
                      const DropdownMenuItem<int?>(value: null, child: Text('Todo el año')),
                      ...List.generate(12, (i) => i + 1).map(
                        (m) => DropdownMenuItem<int?>(
                          value: m,
                          child: Text(m.toString().padLeft(2, '0')),
                        ),
                      ),
                    ],
                    onChanged: _selectedYear == null
                        ? null
                        : (val) {
                            setState(() => _selectedMonth = val);
                            _loadMandanteData(
                              idEmpresa: idEmpresa,
                              clienteId: selectedClient.id,
                            );
                          },
                  ),
                ),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: colors.accent,
                    foregroundColor: colors.onAccent,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: isSelectedPeriodClosed
                      ? null
                      : () => _openRegisterModal(
                            idEmpresa: idEmpresa,
                            client: selectedClient,
                            userUid: userProfile?.uid ?? '',
                          ),
                  icon: const Icon(Icons.add_circle_outline, size: 17),
                  label: const Text('Registrar', style: TextStyle(fontWeight: FontWeight.w800)),
                ),
                OutlinedButton.icon(
                  key: const Key('btn_importar_sii_cxc'),
                  onPressed: (_isLoading || isSelectedPeriodClosed)
                      ? null
                      : () => _openImportSiiDialog(
                            idEmpresa: idEmpresa,
                            client: selectedClient,
                            userUid: userProfile?.uid ?? '',
                          ),
                  icon: const Icon(Icons.upload_file_outlined, size: 17),
                  label: const Text('Importar CSV SII'),
                ),
                OutlinedButton.icon(
                  key: const Key('btn_conciliar_bci'),
                  onPressed: (_isLoading || isSelectedPeriodClosed)
                      ? null
                      : () => _openConciliarBciDialog(
                            idEmpresa: idEmpresa,
                            client: selectedClient,
                            userUid: userProfile?.uid ?? '',
                          ),
                  icon: const Icon(Icons.account_balance_outlined, size: 17),
                  label: const Text('Conciliar Nómina BCI'),
                ),
                OutlinedButton.icon(
                  onPressed: _isLoading
                      ? null
                      : () => _exportarPaqueteContador(client: selectedClient),
                  icon: const Icon(Icons.download_outlined, size: 17),
                  label: const Text('Paquete Contador (CSV)'),
                ),
                if (canClosePeriod && !isSelectedPeriodClosed)
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: colors.danger,
                      side: BorderSide(color: colors.danger.withValues(alpha: 0.6)),
                    ),
                    onPressed: _isLoading
                        ? null
                        : () => _confirmarCerrarPeriodo(
                              idEmpresa: idEmpresa,
                              clienteId: selectedClient.id,
                              periodo: _selectedPeriodoContable!,
                              userUid: userProfile?.uid ?? '',
                            ),
                    icon: const Icon(Icons.lock_outline, size: 16),
                    label: Text('Cerrar Período ${_selectedPeriodoContable!}'),
                  ),
                if (isSelectedPeriodClosed)
                  _buildMiniPill(
                    colors,
                    label: 'PERÍODO CERRADO (${_selectedPeriodoContable!})',
                    fg: colors.danger,
                    bg: colors.dangerSoft,
                  ),
                OutlinedButton.icon(
                  onPressed: _isLoading
                      ? null
                      : () => _loadMandanteData(
                            idEmpresa: idEmpresa,
                            clienteId: selectedClient.id,
                          ),
                  icon: const Icon(Icons.refresh, size: 17),
                  label: const Text('Actualizar'),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // Sub-pestañas del módulo financiero Fase 1
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ChoiceChip(
                  label: const Text('Libro Auxiliar (CxC)'),
                  selected: _activeTab == 0,
                  onSelected: (_) => setState(() => _activeTab = 0),
                ),
                ChoiceChip(
                  label: const Text('Rentabilidad Real'),
                  selected: _activeTab == 1,
                  onSelected: (_) {
                    setState(() => _activeTab = 1);
                    _loadAnalyticsData(idEmpresa: idEmpresa);
                  },
                ),
                ChoiceChip(
                  label: const Text('Re-liquidación Viajes'),
                  selected: _activeTab == 2,
                  onSelected: (_) {
                    setState(() => _activeTab = 2);
                    _loadAnalyticsData(idEmpresa: idEmpresa);
                  },
                ),
              ],
            ),
            const SizedBox(height: 12),

            if (_activeTab == 1)
              Expanded(child: _buildRentabilidadRealView(colors))
            else if (_activeTab == 2)
              Expanded(
                child: _buildReliquidacionViajesView(
                  colors,
                  idEmpresa: idEmpresa,
                  selectedClientName: selectedClient.razonSocial,
                ),
              )
            else ...[

            // 3 Tarjetas KPI
            LayoutBuilder(
              builder: (context, constraints) {
                final isCompact = constraints.maxWidth < 760;
                final cards = [
                  _buildKpiCard(
                    colors,
                    title: 'Por Cobrar Bruto',
                    amount: resumen.saldoPorCobrarBruto,
                    subtitle: 'Facturado bruto: ${NumberUtils.formatClp(resumen.totalFacturadoBruto.round())}',
                    accent: colors.info,
                    bg: colors.infoSoft,
                    icon: Icons.receipt_long_outlined,
                  ),
                  _buildKpiCard(
                    colors,
                    title: 'Saldo a Favor Mandante (NC)',
                    amount: resumen.saldoFavorMandante,
                    subtitle: resumen.creditosAbiertosNc.isEmpty
                        ? 'Sin créditos abiertos por NC'
                        : '${resumen.creditosAbiertosNc.length} NC abierta(s) por compensar',
                    accent: resumen.saldoFavorMandante > 0 ? colors.warning : colors.textMuted,
                    bg: resumen.saldoFavorMandante > 0 ? colors.warningSoft : colors.surfaceElevated,
                    icon: Icons.account_balance_wallet_outlined,
                  ),
                  _buildKpiCard(
                    colors,
                    title: 'Saldo Neto Real',
                    amount: resumen.saldoNetoPorCobrar,
                    subtitle: 'Por cobrar bruto menos créditos NC',
                    accent: resumen.saldoNetoPorCobrar >= 0 ? colors.success : colors.warning,
                    bg: resumen.saldoNetoPorCobrar >= 0 ? colors.successSoft : colors.warningSoft,
                    icon: Icons.balance_outlined,
                  ),
                ];

                if (isCompact) {
                  return Column(
                    children: cards
                        .map((c) => Padding(padding: const EdgeInsets.only(bottom: 10), child: c))
                        .toList(),
                  );
                }
                return Row(
                  children: [
                    Expanded(child: cards[0]),
                    const SizedBox(width: 12),
                    Expanded(child: cards[1]),
                    const SizedBox(width: 12),
                    Expanded(child: cards[2]),
                  ],
                );
              },
            ),

            // Banner de alerta preventiva cuando existan NC abiertas sobre facturas pagadas
            if (resumen.tieneAlertaCompensacion) ...[
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: colors.warningSoft,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: colors.warning.withValues(alpha: 0.6), width: 1.2),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.warning_amber_rounded, color: colors.warning, size: 20),
                        const SizedBox(width: 8),
                        Text(
                          'Alerta Preventiva de Compensación (NC sobre Factura Pagada)',
                          style: TextStyle(
                            color: colors.warning,
                            fontWeight: FontWeight.w800,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ...resumen.alertasCompensacionPendiente.map(
                      (msg) => Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          '• $msg',
                          style: TextStyle(color: colors.textPrimary, fontSize: 12.5),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: colors.danger, fontSize: 12.5)),
            ],

            const SizedBox(height: 12),

            // Bloque visual de Aging (Antigüedad de Saldos) + Factoring
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _buildAgingChip(
                  colors,
                  title: 'Por vencer',
                  amount: aging.porVencerMonto,
                  count: aging.porVencerCount,
                  fg: colors.success,
                  bg: colors.successSoft,
                ),
                _buildAgingChip(
                  colors,
                  title: 'Vencida 1–15d',
                  amount: aging.vencida1a15Monto,
                  count: aging.vencida1a15Count,
                  fg: colors.warning,
                  bg: colors.warningSoft,
                ),
                _buildAgingChip(
                  colors,
                  title: 'Vencida 16–30d',
                  amount: aging.vencida16a30Monto,
                  count: aging.vencida16a30Count,
                  fg: colors.danger,
                  bg: colors.dangerSoft,
                ),
                _buildAgingChip(
                  colors,
                  title: 'Vencida +30d',
                  amount: aging.vencidaMas30Monto,
                  count: aging.vencidaMas30Count,
                  fg: colors.danger,
                  bg: colors.dangerSoft,
                ),
                _buildAgingChip(
                  colors,
                  title: 'Cedido a Factoring',
                  amount: aging.totalCedidoFactoringMonto,
                  count: aging.totalCedidoFactoringCount,
                  fg: colors.info,
                  bg: colors.infoSoft,
                ),
              ],
            ),

            const SizedBox(height: 12),

            // Tabla de movimientos (Neto, IVA 19%, Total Bruto, Ref LIQ/OT, Folio, Estado)
            Expanded(
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: colors.cardBg,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: colors.border),
                ),
                child: _isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : _movimientos.isEmpty
                        ? Center(
                            child: Text(
                              'Sin movimientos registrados para ${selectedClient.razonSocial}.',
                              style: TextStyle(color: colors.textSecondary, fontSize: 13.5),
                            ),
                          )
                        : SingleChildScrollView(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: DataTable(
                                headingRowColor: WidgetStateProperty.all(colors.surfaceElevated),
                                columns: [
                                  DataColumn(label: Text('Fecha / Per.', style: TextStyle(color: colors.textSecondary, fontWeight: FontWeight.bold))),
                                  DataColumn(label: Text('Tipo', style: TextStyle(color: colors.textSecondary, fontWeight: FontWeight.bold))),
                                  DataColumn(label: Text('Folio DTE', style: TextStyle(color: colors.textSecondary, fontWeight: FontWeight.bold))),
                                  DataColumn(label: Text('Ref. LIQ/OT', style: TextStyle(color: colors.textSecondary, fontWeight: FontWeight.bold))),
                                  DataColumn(numeric: true, label: Text('Neto', style: TextStyle(color: colors.textSecondary, fontWeight: FontWeight.bold))),
                                  DataColumn(numeric: true, label: Text('IVA 19%', style: TextStyle(color: colors.textSecondary, fontWeight: FontWeight.bold))),
                                  DataColumn(numeric: true, label: Text('Total Bruto', style: TextStyle(color: colors.textSecondary, fontWeight: FontWeight.bold))),
                                  DataColumn(label: Text('Estado', style: TextStyle(color: colors.textSecondary, fontWeight: FontWeight.bold))),
                                  DataColumn(label: Text('Acciones', style: TextStyle(color: colors.textSecondary, fontWeight: FontWeight.bold))),
                                ],
                                rows: _movimientos.map((m) {
                                  final folioText = m.folioReferencia != null
                                      ? '#${m.folioDte} (Ref #${m.folioReferencia})'
                                      : (m.folioDte.isNotEmpty ? '#${m.folioDte}' : '—');
                                  final isFacturaAbierta =
                                      m.tipoMovimiento == TipoMovimientoCuentaCorriente.facturaEmitida &&
                                          (m.estadoDocumento == EstadoDocumentoCuentaCorriente.pendiente ||
                                              m.estadoDocumento ==
                                                  EstadoDocumentoCuentaCorriente.pagoParcialEnDisputa);
                                  final evalComp = isFacturaAbierta
                                      ? CuentaCorrienteService.evaluarImputacionMixta(
                                          factura: m,
                                          montoAbonado: m.montoAbonado,
                                          movimientosMandante: _movimientosConContextoNc,
                                          creadoPor: userProfile?.uid ?? '',
                                        )
                                      : null;
                                  final periodoCerrado =
                                      _periodosCerrados.contains(m.periodoContable);

                                  return DataRow(
                                    cells: [
                                      DataCell(
                                        Text(
                                          '${_dateFmt.format(m.fechaDocumento)} · ${m.periodoContable}',
                                          style: TextStyle(color: colors.textPrimary, fontSize: 12),
                                        ),
                                      ),
                                      DataCell(
                                        Text(
                                          TipoMovimientoCuentaCorriente.label(m.tipoMovimiento),
                                          style: TextStyle(
                                            color: colors.textPrimary,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      DataCell(Text(folioText, style: TextStyle(color: colors.textPrimary, fontSize: 12))),
                                      DataCell(Text(m.referenciaOperativa ?? '—', style: TextStyle(color: colors.textSecondary, fontSize: 12))),
                                      DataCell(Text(NumberUtils.formatClp(m.montoNeto.round()), style: TextStyle(color: colors.textPrimary, fontSize: 12))),
                                      DataCell(Text(NumberUtils.formatClp(m.montoIva.round()), style: TextStyle(color: colors.textSecondary, fontSize: 12))),
                                      DataCell(
                                        Text(
                                          NumberUtils.formatClp(m.montoTotal.round()),
                                          style: TextStyle(
                                            color: colors.textPrimary,
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                      DataCell(_buildEstadoBadge(colors, m.estadoDocumento)),
                                      DataCell(
                                        evalComp != null && evalComp.calzaConNc
                                            ? TextButton.icon(
                                                onPressed: periodoCerrado
                                                    ? null
                                                    : () => _aplicarCompensacionFila(
                                                          factura: m,
                                                          resultado: evalComp,
                                                          idEmpresa: idEmpresa,
                                                          clienteId: selectedClient.id,
                                                          userUid: userProfile?.uid ?? '',
                                                        ),
                                                icon: Icon(
                                                  Icons.swap_horiz,
                                                  size: 15,
                                                  color: periodoCerrado
                                                      ? colors.textMuted
                                                      : colors.accent,
                                                ),
                                                label: Text(
                                                  'Compensar NC',
                                                  style: TextStyle(
                                                    color: periodoCerrado
                                                        ? colors.textMuted
                                                        : colors.accent,
                                                    fontSize: 11.5,
                                                    fontWeight: FontWeight.w800,
                                                  ),
                                                ),
                                              )
                                            : (m.estadoDocumento ==
                                                    EstadoDocumentoCuentaCorriente
                                                        .pagoParcialEnDisputa
                                                ? TextButton.icon(
                                                    onPressed: () => _copiarReclamoFila(
                                                      factura: m,
                                                      clienteNombre: selectedClient.razonSocial,
                                                    ),
                                                    icon: Icon(
                                                      Icons.copy_all_outlined,
                                                      size: 15,
                                                      color: colors.danger,
                                                    ),
                                                    label: Text(
                                                      'Reclamo',
                                                      style: TextStyle(
                                                        color: colors.danger,
                                                        fontSize: 11.5,
                                                        fontWeight: FontWeight.w700,
                                                      ),
                                                    ),
                                                  )
                                                : Text(
                                                    '—',
                                                    style: TextStyle(color: colors.textMuted),
                                                  )),
                                      ),
                                    ],
                                  );
                                }).toList(),
                              ),
                            ),
                          ),
              ),
            ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildAgingChip(
    HeirlogColors colors, {
    required String title,
    required double amount,
    required int count,
    required Color fg,
    required Color bg,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: fg.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$title: ',
            style: TextStyle(color: fg, fontSize: 11.5, fontWeight: FontWeight.w700),
          ),
          Text(
            NumberUtils.formatClp(amount.round()),
            style: TextStyle(color: colors.textPrimary, fontSize: 12, fontWeight: FontWeight.w900),
          ),
          Text(
            ' ($count)',
            style: TextStyle(color: colors.textSecondary, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildRentabilidadRealView(HeirlogColors colors) {
    if (_isLoadingAnalytics) {
      return const Center(child: CircularProgressIndicator());
    }
    final range = _resolveAnalyticsRange();
    final fleetVehicles =
        ref.watch(adminVehiclesProvider).value ?? const <VehicleModel>[];
    final rent = CuentaCorrienteService.calcularRentabilidadReal(
      movimientos: _movimientos,
      viajes: _viajesPeriodo,
      gastos: _gastosPeriodo,
      viaticos: _viaticosPeriodo,
      vehicles: fleetVehicles,
    );

    Widget buildTable(String title, List<RentabilidadItem> items) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: colors.cardBg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: colors.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            if (items.isEmpty)
              Text(
                'Sin datos para el período ${range.label}.',
                style: TextStyle(color: colors.textSecondary, fontSize: 12),
              )
            else
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(
                  headingRowHeight: 34,
                  dataRowMinHeight: 34,
                  dataRowMaxHeight: 42,
                  columns: [
                    DataColumn(label: Text('Unidad / Cliente', style: TextStyle(color: colors.textSecondary, fontSize: 11.5, fontWeight: FontWeight.bold))),
                    DataColumn(numeric: true, label: Text('Ingresos Netos', style: TextStyle(color: colors.textSecondary, fontSize: 11.5, fontWeight: FontWeight.bold))),
                    DataColumn(numeric: true, label: Text('Costos Directos', style: TextStyle(color: colors.textSecondary, fontSize: 11.5, fontWeight: FontWeight.bold))),
                    DataColumn(numeric: true, label: Text('Margen (\$)', style: TextStyle(color: colors.textSecondary, fontSize: 11.5, fontWeight: FontWeight.bold))),
                    DataColumn(numeric: true, label: Text('Margen (%)', style: TextStyle(color: colors.textSecondary, fontSize: 11.5, fontWeight: FontWeight.bold))),
                  ],
                  rows: items.map((item) {
                    final positive = item.margenNeto >= 0;
                    return DataRow(
                      cells: [
                        DataCell(Text(item.clave, style: TextStyle(color: colors.textPrimary, fontSize: 12, fontWeight: FontWeight.w700))),
                        DataCell(Text(NumberUtils.formatClp(item.ingresosNetos.round()), style: TextStyle(color: colors.textPrimary, fontSize: 12))),
                        DataCell(Text(NumberUtils.formatClp(item.costosDirectosTotales.round()), style: TextStyle(color: colors.textSecondary, fontSize: 12))),
                        DataCell(
                          Text(
                            NumberUtils.formatClp(item.margenNeto.round()),
                            style: TextStyle(
                              color: positive ? colors.success : colors.danger,
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        DataCell(
                          Text(
                            '${item.margenPct.toStringAsFixed(1)}%',
                            style: TextStyle(
                              color: positive ? colors.success : colors.danger,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    );
                  }).toList(),
                ),
              ),
          ],
        ),
      );
    }

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              _buildMiniPill(
                colors,
                label: 'Período: ${range.label}',
                fg: colors.info,
                bg: colors.infoSoft,
              ),
              _buildMiniPill(
                colors,
                label: 'Ingresos Netos: ${NumberUtils.formatClp(rent.totalIngresosNetos.round())}',
                fg: colors.textPrimary,
                bg: colors.surfaceElevated,
              ),
              _buildMiniPill(
                colors,
                label: 'Costos Directos: ${NumberUtils.formatClp(rent.totalCostosDirectos.round())}',
                fg: colors.warning,
                bg: colors.warningSoft,
              ),
              _buildMiniPill(
                colors,
                label:
                    'Margen Real: ${NumberUtils.formatClp(rent.margenTotal.round())} (${rent.margenTotalPct.toStringAsFixed(1)}%)',
                fg: rent.margenTotal >= 0 ? colors.success : colors.danger,
                bg: rent.margenTotal >= 0 ? colors.successSoft : colors.dangerSoft,
              ),
            ],
          ),
          const SizedBox(height: 12),
          buildTable('Rentabilidad Real por Patente', rent.porPatente),
          const SizedBox(height: 12),
          buildTable('Rentabilidad Real por Cliente', rent.porCliente),
        ],
      ),
    );
  }

  Widget _buildReliquidacionViajesView(
    HeirlogColors colors, {
    required String idEmpresa,
    required String selectedClientName,
  }) {
    if (_isLoadingAnalytics) {
      return const Center(child: CircularProgressIndicator());
    }
    final range = _resolveAnalyticsRange();
    final saldoRefacturar =
        ReliquidacionViajesService.calcularSaldoPorRefacturar(_viajesPeriodo);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            _buildMiniPill(
              colors,
              label: 'Viajes período ${range.label}: ${_viajesPeriodo.length}',
              fg: colors.info,
              bg: colors.infoSoft,
            ),
            _buildMiniPill(
              colors,
              label:
                  'Por Refacturar tras NC: ${saldoRefacturar.cantidadViajesPorRefacturar} viaje(s) · ${NumberUtils.formatClp(saldoRefacturar.montoNetoPorRefacturar.round())}',
              fg: saldoRefacturar.cantidadViajesPorRefacturar > 0
                  ? colors.warning
                  : colors.success,
              bg: saldoRefacturar.cantidadViajesPorRefacturar > 0
                  ? colors.warningSoft
                  : colors.successSoft,
            ),
          ],
        ),
        const SizedBox(height: 10),
        Expanded(
          child: Container(
            width: double.infinity,
            decoration: BoxDecoration(
              color: colors.cardBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: colors.border),
            ),
            child: _viajesPeriodo.isEmpty
                ? Center(
                    child: Text(
                      'Sin viajes registrados en el período ${range.label} para $selectedClientName.',
                      style: TextStyle(color: colors.textSecondary, fontSize: 13),
                    ),
                  )
                : ListView.separated(
                    itemCount: _viajesPeriodo.length,
                    separatorBuilder: (_, _) => Divider(height: 1, color: colors.border),
                    itemBuilder: (_, idx) {
                      final trip = _viajesPeriodo[idx];
                      final historial = ReliquidacionViajesService.leerHistorial(trip);
                      final activa = ReliquidacionViajesService.obtenerEntradaActiva(trip);
                      final resumenHist = historial.isEmpty
                          ? 'Sin liquidación registrada'
                          : historial
                              .map((h) =>
                                  '${h.liquidacionId}${h.folioDte.isNotEmpty ? ' (DTE #${h.folioDte})' : ''} [${h.estado}]')
                              .join(' → ');

                      return ListTile(
                        dense: true,
                        title: Text(
                          '${_dateFmt.format(trip.startDate)} · ${trip.vehicleId ?? 'S/P'} · ${trip.containerNumber ?? trip.guideNumber ?? trip.id} · ${NumberUtils.formatClp(trip.totalFacturableNeto.round())} neto',
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        subtitle: Text(
                          '${trip.mandante.isNotEmpty ? trip.mandante : trip.client} · Historial: $resumenHist',
                          style: TextStyle(color: colors.textSecondary, fontSize: 11.5),
                        ),
                        trailing: Wrap(
                          spacing: 6,
                          children: [
                            if (activa != null)
                              TextButton.icon(
                                onPressed: () => _openReversarViajeNcDialog(
                                  trip: trip,
                                  idEmpresa: idEmpresa,
                                ),
                                icon: Icon(Icons.undo, size: 15, color: colors.warning),
                                label: Text(
                                  'Reversar NC',
                                  style: TextStyle(
                                    color: colors.warning,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              )
                            else
                              TextButton.icon(
                                onPressed: () => _openReliquidarViajeDialog(
                                  trip: trip,
                                  idEmpresa: idEmpresa,
                                ),
                                icon: Icon(Icons.receipt_long_outlined, size: 15, color: colors.accent),
                                label: Text(
                                  'Re-liquidar',
                                  style: TextStyle(
                                    color: colors.accent,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildKpiCard(
    HeirlogColors colors, {
    required String title,
    required double amount,
    required String subtitle,
    required Color accent,
    required Color bg,
    required IconData icon,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10)),
            child: Icon(icon, color: accent, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  NumberUtils.formatClp(amount.round()),
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 19,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(color: colors.textMuted, fontSize: 11),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMiniPill(
    HeirlogColors colors, {
    required String label,
    required Color fg,
    required Color bg,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: fg,
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _buildEstadoBadge(HeirlogColors colors, String estado) {
    late final Color fg;
    late final Color bg;
    switch (estado) {
      case EstadoDocumentoCuentaCorriente.pagada:
      case EstadoDocumentoCuentaCorriente.pagadaConCompensacionNc:
        fg = colors.success;
        bg = colors.successSoft;
        break;
      case EstadoDocumentoCuentaCorriente.pagoParcialEnDisputa:
        fg = colors.danger;
        bg = colors.dangerSoft;
        break;
      case EstadoDocumentoCuentaCorriente.reversadaNc:
      case EstadoDocumentoCuentaCorriente.cedidaFactoring:
        fg = colors.info;
        bg = colors.infoSoft;
        break;
      default:
        fg = colors.warning;
        bg = colors.warningSoft;
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8)),
      child: Text(
        EstadoDocumentoCuentaCorriente.label(estado),
        style: TextStyle(color: fg, fontSize: 11, fontWeight: FontWeight.w700),
      ),
    );
  }
}

/// Propietario seguro del [TextEditingController] del diálogo SII para que se libere
/// exactamente al desmontarse la ruta (evita `used after being disposed` durante el cierre).
class _SiiDialogControllerScope extends StatefulWidget {
  final Widget Function(BuildContext context, TextEditingController controller) builder;
  const _SiiDialogControllerScope({required this.builder});

  @override
  State<_SiiDialogControllerScope> createState() => _SiiDialogControllerScopeState();
}

class _SiiDialogControllerScopeState extends State<_SiiDialogControllerScope> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _controller);
}

