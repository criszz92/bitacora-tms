import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/pdf_generator.dart';
import '../../../../core/widgets/heirlog_date_picker.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../data/repositories/cuenta_por_pagar_repository.dart';
import '../../domain/models/cuenta_corriente_model.dart';
import '../../domain/models/cuenta_por_pagar_model.dart';
import '../../domain/services/flujo_caja_real_service.dart';
import '../../domain/services/payment_duplicate_checker.dart';
import '../../domain/services/sii_dte_csv_parser.dart';
import '../../domain/services/sii_rcv_compras_parser.dart';
import '../providers/admin_provider.dart';
import 'admin_responsive_header.dart';
import 'payment_tray_filter_bar.dart';
import 'registrar_pago_modal.dart';

/// Vista Web **Cuentas por Pagar (`RCV_COMPRAS`) & Flujo de Caja Real (CxC vs. CxP)** (Fase 2 · Bloque 2C).
///
/// Disciplina Spark estricta:
/// - 0 listeners en tiempo real; carga bajo demanda `.get()` vía [CuentaPorPagarRepository] + caché [AdminSessionStore].
/// - 0 índices compuestos nuevos (solo consultas por igualdad `idEmpresa` + `periodoContable`).
/// - Responsivo en `< 900 px` con `SafeArea(bottom: true)` y sin `RenderFlex overflow`.
class CxpFlujoCajaView extends ConsumerStatefulWidget {
  /// Hook opcional inyectable para pruebas de carga de archivo RCV_COMPRAS sin FilePicker nativo.
  final Future<({String name, Uint8List bytes})?> Function()? onPickRcvFile;

  const CxpFlujoCajaView({super.key, this.onPickRcvFile});

  @override
  ConsumerState<CxpFlujoCajaView> createState() => _CxpFlujoCajaViewState();
}

class _CxpFlujoCajaViewState extends ConsumerState<CxpFlujoCajaView> {
  int _activeTab = 0; // 0: Cuentas por Pagar | 1: Flujo de Caja Real & IVA Estimado
  late DateTime _selectedMonth;

  bool _isLoading = false;
  String? _error;
  String? _loadedKey;

  List<CuentaPorPagarModel> _cxpList = const [];
  List<MovimientoCuentaCorriente> _cxcPeriodoList = const [];
  List<ExpenseModel> _gastosPeriodoList = const [];

  // Filtros de bandeja CxP (100% en memoria sobre datos cargados)
  PaymentTrayStatusFilter _statusFilter = PaymentTrayStatusFilter.todos;
  String? _selectedProviderRut;
  String? _selectedCategoria;
  String _searchQuery = '';

  final _dateFmt = DateFormat('dd/MM/yyyy');

  @override
  void initState() {
    super.initState();
    final current = ref.read(selectedMonthProvider);
    _selectedMonth = DateTime(current.year, current.month, 1);
  }

  String get _periodoContable => FlujoCajaRealService.formatPeriodo(_selectedMonth);

  Future<void> _loadPeriodData({
    required String idEmpresa,
    bool force = false,
  }) async {
    final emp = idEmpresa.trim();
    if (emp.isEmpty) return;

    final periodo = _periodoContable;
    final loadKey = '$emp|$periodo';
    if (!force && _loadedKey == loadKey && !_isLoading) return;

    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final repo = ref.read(cuentaPorPagarRepositoryProvider);
      final store = ref.read(adminSessionStoreProvider);

      final cachedCxp = force ? null : store.getCachedCuentasPorPagarPeriodo(periodo);
      final results = await Future.wait([
        cachedCxp != null
            ? Future.value(cachedCxp)
            : repo.fetchCuentasPorPagar(idEmpresa: emp, periodoContable: periodo),
        repo.fetchMovimientosCxcPeriodo(idEmpresa: emp, periodoContable: periodo),
        // Obtiene gastos del `_selectedMonth` vía AdminSessionStore (sin mutar selectedMonthProvider
        // ni recargar monthlyTripsProvider, garantizando alineación exacta en meses históricos).
        store.getMonthlyExpenses(_selectedMonth),
      ]);

      final cxp = results[0] as List<CuentaPorPagarModel>;
      final cxc = results[1] as List<MovimientoCuentaCorriente>;
      final gastosMes = results[2] as List<ExpenseModel>;

      if (cachedCxp == null) {
        store.cacheCuentasPorPagarPeriodo(periodo, cxp);
      }

      if (!mounted) return;
      setState(() {
        _cxpList = cxp;
        _cxcPeriodoList = cxc;
        _gastosPeriodoList = gastosMes;
        _loadedKey = loadKey;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudieron cargar los datos financieros de $_periodoContable: $e';
        _isLoading = false;
      });
    }
  }

  void _shiftMonth(int delta, String idEmpresa) {
    setState(() {
      _selectedMonth = DateTime(_selectedMonth.year, _selectedMonth.month + delta, 1);
      _loadedKey = null;
      _selectedProviderRut = null;
    });
    _loadPeriodData(idEmpresa: idEmpresa, force: true);
  }

  Future<void> _importarRcvComprasCsv(String idEmpresa) async {
    final user = ref.read(currentUserProfileProvider).value;
    if (user == null || idEmpresa.trim().isEmpty) return;

    try {
      String fileName;
      Uint8List bytes;
      if (widget.onPickRcvFile != null) {
        final injected = await widget.onPickRcvFile!();
        if (injected == null) return;
        fileName = injected.name;
        bytes = injected.bytes;
      } else {
        final picked = await FilePicker.pickFiles(
          type: FileType.custom,
          allowedExtensions: const ['csv', 'txt'],
          withData: true,
        );
        if (picked == null || picked.files.isEmpty) return;
        final pickedBytes = picked.files.first.bytes;
        if (pickedBytes == null || pickedBytes.isEmpty) {
          _showSnack('No se pudieron leer los bytes del archivo seleccionado.', isError: true);
          return;
        }
        fileName = picked.files.first.name;
        bytes = pickedBytes;
      }

      if (bytes.isEmpty) {
        _showSnack('No se pudieron leer los bytes del archivo seleccionado.', isError: true);
        return;
      }

      final rawCsv = SiiRcvComprasParser.decodeBytes(bytes);
      final parsed = SiiRcvComprasParser.parse(
        rawCsv,
        fileName: fileName,
        periodoContableFallback: _periodoContable,
      );
      if (parsed.rows.isEmpty) {
        _showSnack(
          parsed.warnings.isNotEmpty
              ? parsed.warnings.first
              : 'No se encontraron filas válidas en el CSV RCV_COMPRAS.',
          isError: true,
        );
        return;
      }

      // Cargar documentos existentes de los períodos presentes en el CSV para deduplicación exacta
      final periodosEnCsv = parsed.rows.map((r) => r.periodoContable).toSet();
      final repo = ref.read(cuentaPorPagarRepositoryProvider);
      final existentes = <CuentaPorPagarModel>[..._cxpList];
      for (final per in periodosEnCsv) {
        if (per == _periodoContable) continue;
        final otherDocs = await repo.fetchCuentasPorPagar(
          idEmpresa: idEmpresa,
          periodoContable: per,
        );
        existentes.addAll(otherDocs);
      }

      if (!mounted) return;

      final confirmedDiag = await _showImportPreviewDialog(
        fileName: fileName,
        idEmpresa: idEmpresa,
        parsed: parsed,
        existentes: existentes,
      );
      if (confirmedDiag == null || confirmedDiag.listosParaImportar.isEmpty || !mounted) return;

      final models = confirmedDiag.listosParaImportar
          .map((r) => r.toCuentaPorPagar(
                idEmpresa: idEmpresa,
                creadoPor: user.uid,
              ))
          .toList();

      final count = await repo.importarLoteRcvCompras(
        idEmpresa: idEmpresa,
        items: models,
        adminUid: user.uid,
        adminNombre: user.nombre,
      );
      if (!mounted) return;

      // Si el CSV corresponde a otro período, cambiar al mes importado para mostrar de inmediato los docs
      final firstPeriod = models.first.periodoContable;
      if (firstPeriod != _periodoContable) {
        final parts = firstPeriod.split('-');
        if (parts.length == 2) {
          final y = int.tryParse(parts[0]);
          final m = int.tryParse(parts[1]);
          if (y != null && m != null) {
            setState(() {
              _selectedMonth = DateTime(y, m, 1);
              _loadedKey = null;
            });
          }
        }
      }

      await _loadPeriodData(idEmpresa: idEmpresa, force: true);
      _showSnack(
        '✓ Se importaron $count documento(s) desde RCV_COMPRAS (${confirmedDiag.totalDuplicados} duplicado(s) omitido(s)).',
      );
    } catch (e) {
      if (mounted) {
        _showSnack('Error al importar RCV_COMPRAS: $e', isError: true);
      }
    }
  }

  static String _selectorDteLabel(int tipoDte) {
    return switch (tipoDte) {
      TipoDteCompra.facturaElectronica => '33 - Factura Electrónica',
      TipoDteCompra.facturaExenta => '34 - Factura Exenta',
      TipoDteCompra.facturaCompra => '46 - Factura de Compra',
      TipoDteCompra.notaDebito => '56 - Nota de Débito',
      TipoDteCompra.notaCredito => '61 - Nota de Crédito',
      _ => TipoDteCompra.label(tipoDte),
    };
  }

  Future<DiagnosticoRcvComprasLote?> _showImportPreviewDialog({
    required String fileName,
    required String idEmpresa,
    required SiiRcvParseResult parsed,
    required List<CuentaPorPagarModel> existentes,
  }) {
    int selectedTipoDte = parsed.tipoDteDetectado ?? TipoDteCompra.facturaElectronica;

    return showDialog<DiagnosticoRcvComprasLote>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final p = ctx.palette;
          final activeRows = parsed.tieneColumnaTipoDoc
              ? parsed.rows
              : parsed.rowsWithTipoDte(selectedTipoDte);
          final diag = SiiRcvComprasParser.diagnosticarLote(
            filas: activeRows,
            idEmpresa: idEmpresa,
            existentes: existentes,
            advertenciasIniciales: parsed.warnings,
          );

          final String dteSummaryText;
          if (parsed.tieneColumnaTipoDoc) {
            final badges = activeRows.map((r) => TipoDteCompra.shortBadge(r.tipoDte)).toSet().toList()..sort();
            dteSummaryText = 'Tipo DTE: ${badges.join(', ')} (columna CSV)';
          } else if (parsed.tipoDteOrigen == SiiRcvParseResult.origenNombreArchivo) {
            dteSummaryText = 'Tipo DTE: ${_selectorDteLabel(selectedTipoDte)} (desde archivo)';
          } else {
            dteSummaryText = 'Tipo DTE: ${_selectorDteLabel(selectedTipoDte)} (manual)';
          }

          final periodoLabel = parsed.periodoContableAsignado ?? _periodoContable;
          final periodoSourceLabel = switch (parsed.periodoOrigen) {
            SiiRcvParseResult.periodoOrigenArchivo => 'desde archivo',
            SiiRcvParseResult.periodoOrigenMesActivo => 'mes activo',
            _ => 'fecha docto',
          };

          return AlertDialog(
            key: const Key('rcv_import_preview_dialog'),
            backgroundColor: p.bgSurfaceElevated,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Text(
              'Vista Previa · RCV_COMPRAS',
              style: TextStyle(color: p.textPrimary, fontWeight: FontWeight.bold, fontSize: 17),
            ),
            content: SizedBox(
              width: adminResponsiveDialogWidth(ctx, 560),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Archivo: $fileName',
                      style: TextStyle(color: p.textSecondary, fontSize: 12),
                    ),
                    const SizedBox(height: 10),
                    // Metadatos clave detectados (Tipo DTE y Período Contable asignado)
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        Container(
                          key: const Key('rcv_preview_dte_chip'),
                          child: _summaryChip(dteSummaryText, p.accentText),
                        ),
                        Container(
                          key: const Key('rcv_preview_periodo_chip'),
                          child: _summaryChip(
                            'Período contable: $periodoLabel ($periodoSourceLabel)',
                            p.infoText,
                          ),
                        ),
                      ],
                    ),
                    // Selector manual cuando el archivo fue renombrado sin columna Tipo Doc ni código en el nombre
                    if (parsed.requiereSelectorTipoDte) ...[
                      const SizedBox(height: 12),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.amber.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.amber.withValues(alpha: 0.55)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Este CSV no incluye columna "Tipo Doc" ni código DTE en el nombre de archivo. Confirma el Tipo DTE antes de importar:',
                              style: TextStyle(
                                color: p.textPrimary,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 8),
                            DropdownButtonFormField<int>(
                              key: const Key('rcv_import_tipo_dte_dropdown'),
                              initialValue: selectedTipoDte,
                              isExpanded: true,
                              dropdownColor: p.bgSurface,
                              style: TextStyle(color: p.textPrimary, fontSize: 13),
                              decoration: InputDecoration(
                                labelText: 'Tipo DTE del archivo',
                                filled: true,
                                fillColor: p.bgSurface,
                                isDense: true,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                              ),
                              items: SiiRcvComprasParser.validSiiDteCodes
                                  .map((code) => DropdownMenuItem<int>(
                                        value: code,
                                        child: Text(_selectorDteLabel(code)),
                                      ))
                                  .toList(),
                              onChanged: (val) {
                                if (val != null) {
                                  setDialogState(() => selectedTipoDte = val);
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _summaryChip(
                          'Listos: ${diag.listosParaImportar.length}',
                          p.successText,
                        ),
                        _summaryChip(
                          'Duplicados omitidos: ${diag.totalDuplicados}',
                          Colors.amber,
                        ),
                        if (diag.countNotasCredito > 0)
                          _summaryChip(
                            'Notas de Crédito (61): ${diag.countNotasCredito}',
                            p.infoText,
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: p.bgSurface,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: p.borderSubtle),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Totales netos a incorporar (descontando NC 61):',
                            style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Neto: ${NumberUtils.formatClp(diag.totalNetoListos)}  ·  IVA Crédito: ${NumberUtils.formatClp(diag.totalIvaCreditoListos)}  ·  Total: ${NumberUtils.formatClp(diag.totalBrutoListos)}',
                            style: TextStyle(
                              color: p.textPrimary,
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (diag.listosParaImportar.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        'Primeros documentos detectados:',
                        style: TextStyle(
                          color: p.textSecondary,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      ...diag.listosParaImportar.take(6).map((r) => Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Text(
                              '• [${TipoDteCompra.shortBadge(r.tipoDte)}] #${r.folio} · ${r.razonSocial} (${r.rutProveedor}) · ${r.esNotaCredito ? '-' : ''}${NumberUtils.formatClp(r.montoTotal.abs())}',
                              style: TextStyle(color: p.textPrimary, fontSize: 11.5),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          )),
                    ],
                    if (diag.advertenciasParseo.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(
                        'Advertencias (${diag.advertenciasParseo.length}): ${diag.advertenciasParseo.first}',
                        style: const TextStyle(color: Colors.amber, fontSize: 11),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text('Cancelar', style: TextStyle(color: p.textSecondary)),
              ),
              ElevatedButton.icon(
                key: const Key('rcv_import_confirm_btn'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: p.accent,
                  foregroundColor: AppTheme.isDark(ctx) ? Colors.black : Colors.white,
                ),
                onPressed: diag.listosParaImportar.isEmpty
                    ? null
                    : () => Navigator.pop(ctx, diag),
                icon: const Icon(Icons.upload_file_rounded, size: 17),
                label: Text(
                  'Importar ${diag.listosParaImportar.length} documento(s)',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _openManualCxpDialog(String idEmpresa) async {
    final user = ref.read(currentUserProfileProvider).value;
    if (user == null || idEmpresa.trim().isEmpty) return;

    final formKey = GlobalKey<FormState>();
    final razonCtrl = TextEditingController();
    final rutCtrl = TextEditingController();
    final folioCtrl = TextEditingController();
    final totalCtrl = TextEditingController();
    final ivaCtrl = TextEditingController(text: '0');
    final notasCtrl = TextEditingController();

    String categoria = CategoriaCompraCxp.leasingCuotas;
    DateTime fechaDoc = DateTime(_selectedMonth.year, _selectedMonth.month, DateTime.now().day.clamp(1, 28));
    DateTime fechaVenc = fechaDoc.add(const Duration(days: 30));

    final createdModel = await showDialog<CuentaPorPagarModel>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final p = ctx.palette;
          return AlertDialog(
            key: const Key('cxp_manual_dialog'),
            backgroundColor: p.bgSurfaceElevated,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Text(
              'Nueva Obligación CxP (Manual / Leasing)',
              style: TextStyle(color: p.textPrimary, fontWeight: FontWeight.bold, fontSize: 16),
            ),
            content: SizedBox(
              width: adminResponsiveDialogWidth(ctx, 480),
              child: SingleChildScrollView(
                child: Form(
                  key: formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextFormField(
                        key: const Key('cxp_manual_razon_field'),
                        controller: razonCtrl,
                        style: TextStyle(color: p.textPrimary, fontSize: 13),
                        decoration: InputDecoration(
                          labelText: 'Proveedor / Acreedor *',
                          filled: true,
                          fillColor: p.bgSurface,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        validator: (v) => (v == null || v.trim().length < 2)
                            ? 'Ingresa el proveedor o entidad'
                            : null,
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: rutCtrl,
                              style: TextStyle(color: p.textPrimary, fontSize: 13),
                              decoration: InputDecoration(
                                labelText: 'RUT Proveedor *',
                                hintText: '76.123.456-K',
                                filled: true,
                                fillColor: p.bgSurface,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                              validator: (v) =>
                                  (v == null || v.trim().length < 3) ? 'Requerido' : null,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextFormField(
                              controller: folioCtrl,
                              style: TextStyle(color: p.textPrimary, fontSize: 13),
                              decoration: InputDecoration(
                                labelText: 'Folio / N° Cuota *',
                                hintText: 'CUOTA-12',
                                filled: true,
                                fillColor: p.bgSurface,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                              validator: (v) =>
                                  (v == null || v.trim().isEmpty) ? 'Requerido' : null,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      DropdownButtonFormField<String>(
                        initialValue: categoria,
                        isExpanded: true,
                        dropdownColor: p.bgSurface,
                        style: TextStyle(color: p.textPrimary, fontSize: 13),
                        decoration: InputDecoration(
                          labelText: 'Categoría',
                          filled: true,
                          fillColor: p.bgSurface,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        items: CategoriaCompraCxp.all
                            .map((c) => DropdownMenuItem(
                                  value: c,
                                  child: Text(CategoriaCompraCxp.label(c)),
                                ))
                            .toList(),
                        onChanged: (val) {
                          if (val != null) setDialogState(() => categoria = val);
                        },
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              key: const Key('cxp_manual_total_field'),
                              controller: totalCtrl,
                              keyboardType: TextInputType.number,
                              style: TextStyle(color: p.textPrimary, fontSize: 13),
                              decoration: InputDecoration(
                                labelText: 'Monto Total (\$ CLP) *',
                                filled: true,
                                fillColor: p.bgSurface,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                              validator: (v) {
                                final val = NumberUtils.parseClpInt(v ?? '');
                                if (val == null || val <= 0) return 'Monto > \$0';
                                return null;
                              },
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextFormField(
                              controller: ivaCtrl,
                              keyboardType: TextInputType.number,
                              style: TextStyle(color: p.textPrimary, fontSize: 13),
                              decoration: InputDecoration(
                                labelText: 'IVA Recuperable (\$)',
                                filled: true,
                                fillColor: p.bgSurface,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () async {
                                final d = await showHeirlogDatePicker(
                                  context: ctx,
                                  initialDate: fechaDoc,
                                  firstDate: DateTime(2020),
                                  lastDate: DateTime(2100),
                                );
                                if (d != null) setDialogState(() => fechaDoc = d);
                              },
                              icon: const Icon(Icons.calendar_today_outlined, size: 14),
                              label: Text(
                                'Emisión: ${_dateFmt.format(fechaDoc)}',
                                style: const TextStyle(fontSize: 11.5),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () async {
                                final d = await showHeirlogDatePicker(
                                  context: ctx,
                                  initialDate: fechaVenc,
                                  firstDate: DateTime(2020),
                                  lastDate: DateTime(2100),
                                );
                                if (d != null) setDialogState(() => fechaVenc = d);
                              },
                              icon: const Icon(Icons.event_outlined, size: 14),
                              label: Text(
                                'Vence: ${_dateFmt.format(fechaVenc)}',
                                style: const TextStyle(fontSize: 11.5),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      TextFormField(
                        controller: notasCtrl,
                        maxLines: 2,
                        style: TextStyle(color: p.textPrimary, fontSize: 13),
                        decoration: InputDecoration(
                          labelText: 'Notas (opcional)',
                          filled: true,
                          fillColor: p.bgSurface,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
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
                child: Text('Cancelar', style: TextStyle(color: p.textSecondary)),
              ),
              ElevatedButton(
                key: const Key('cxp_manual_save_btn'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: p.accent,
                  foregroundColor: AppTheme.isDark(ctx) ? Colors.black : Colors.white,
                ),
                onPressed: () {
                  if (!formKey.currentState!.validate()) return;
                  final total = NumberUtils.parseClpInt(totalCtrl.text)!.toDouble();
                  final iva = (NumberUtils.parseClpInt(ivaCtrl.text) ?? 0).toDouble().clamp(0.0, total);
                  final neto = (total - iva).clamp(0.0, total);
                  Navigator.pop(
                    ctx,
                    CuentaPorPagarModel(
                      id: '',
                      idEmpresa: idEmpresa,
                      origen: CuentaPorPagarModel.origenManual,
                      tipoDte: TipoDteCompra.cuotaManualSinDte,
                      rutEmisor: SiiDteCsvParser.normalizarRut(rutCtrl.text),
                      razonSocialEmisor: razonCtrl.text.trim(),
                      folio: folioCtrl.text.trim(),
                      fechaDocumento: fechaDoc,
                      fechaVencimiento: fechaVenc,
                      periodoContable: FlujoCajaRealService.formatPeriodo(fechaDoc),
                      categoria: categoria,
                      montoNeto: neto,
                      montoIvaRecuperable: iva,
                      montoTotal: total,
                      estado: EstadoCuentaPorPagar.pendiente,
                      creadoPor: user.uid,
                      creadoAt: DateTime.now(),
                      notas: notasCtrl.text.trim().isEmpty ? null : notasCtrl.text.trim(),
                    ),
                  );
                },
                child: const Text('Guardar Obligación', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          );
        },
      ),
    );

    razonCtrl.dispose();
    rutCtrl.dispose();
    folioCtrl.dispose();
    totalCtrl.dispose();
    ivaCtrl.dispose();
    notasCtrl.dispose();

    if (createdModel == null || !mounted) return;
    try {
      await ref.read(cuentaPorPagarRepositoryProvider).registrarCuentaPorPagarManual(
            item: createdModel,
            adminUid: user.uid,
            adminNombre: user.nombre,
          );
      await _loadPeriodData(idEmpresa: idEmpresa, force: true);
      _showSnack('✓ Obligación CxP registrada (${createdModel.razonSocialEmisor}).');
    } catch (e) {
      if (mounted) _showSnack('Error al guardar obligación: $e', isError: true);
    }
  }

  Future<void> _pagarCxp(CuentaPorPagarModel item) async {
    final user = ref.read(currentUserProfileProvider).value;
    if (user == null) return;
    final store = ref.read(adminSessionStoreProvider);

    final result = await RegistrarPagoModal.show(
      context: context,
      title: 'Registrar Pago CxP',
      subtitle:
          '${TipoDteCompra.shortBadge(item.tipoDte)} #${item.folio} · ${CategoriaCompraCxp.label(item.categoria)}',
      beneficiaryLabel: item.razonSocialEmisor,
      beneficiaryBadge: item.rutEmisor,
      amount: item.montoTotal,
      actorUid: user.uid,
      onCheckDuplicate: (banco, numeroOp) async => PaymentDuplicateChecker.findDuplicates(
        idEmpresa: item.idEmpresa,
        bancoOrigen: banco,
        numeroOperacion: numeroOp,
        viaticos: store.cachedSessionViaticos,
        expenses: store.cachedSessionExpenses,
        liquidaciones: store.cachedSessionLiquidaciones,
        cuentasPorPagar: store.cachedSessionCuentasPorPagar,
        excludeDocId: item.id,
      ),
    );
    if (result == null || !mounted) return;

    try {
      final savedPayment = await ref.read(cuentaPorPagarRepositoryProvider).marcarCuentaPorPagarPagada(
            item: item,
            payment: result.payment,
            adminUid: user.uid,
            adminNombre: user.nombre,
          );
      await _loadPeriodData(idEmpresa: item.idEmpresa, force: true);
      final folioNote = savedPayment.folioEfectivo != null
          ? ' · Vale ${savedPayment.folioEfectivo}'
          : '';
      _showSnack('✓ Obligación CxP pagada (${savedPayment.compactSummaryLine()}$folioNote).');
    } catch (e) {
      if (mounted) _showSnack('Error al registrar pago CxP: $e', isError: true);
    }
  }

  Future<void> _exportValeCajaPdf(CuentaPorPagarModel item) async {
    final payment = item.payment;
    if (payment == null || payment.folioEfectivo == null) return;
    try {
      final actor = ref.read(currentUserProfileProvider).value;
      final config = ref.read(companyConfigProvider).value;
      final company = ref.read(currentCompanyProvider).value;
      final bytes = await PdfGenerator.generateValeCajaEfectivoPdf(
        folioEfectivo: payment.folioEfectivo!,
        monto: item.montoTotal,
        concepto:
            'Pago CxP ${TipoDteCompra.shortBadge(item.tipoDte)} #${item.folio} (${item.razonSocialEmisor})',
        fechaPago: payment.fechaPago ?? item.fechaDocumento,
        pagadorNombre: actor?.nombre ?? 'Administración',
        receptorNombre: item.razonSocialEmisor,
        receptorRut: item.rutEmisor,
        hashVerificacion: payment.hashVerificacion,
        estadoConformidad: payment.estadoConformidad,
        confirmadoAt: payment.confirmadoAt,
        motivoContingencia: payment.motivoContingencia,
        observacion: payment.observacionPago,
        config: config,
        company: company,
      );
      await Printing.sharePdf(bytes: bytes, filename: '${payment.folioEfectivo!}.pdf');
    } catch (e) {
      if (mounted) _showSnack('Error generando Vale PDF: $e', isError: true);
    }
  }

  Future<void> _anularCxp(CuentaPorPagarModel item) async {
    final user = ref.read(currentUserProfileProvider).value;
    if (user == null) return;
    final ctrl = TextEditingController();
    final motivo = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ctx.palette.bgSurfaceElevated,
        title: Text('Anular Obligación CxP', style: TextStyle(color: ctx.palette.textPrimary)),
        content: TextField(
          controller: ctrl,
          style: TextStyle(color: ctx.palette.textPrimary),
          decoration: const InputDecoration(
            labelText: 'Motivo de anulación (mín. 5 caracteres) *',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () {
              if (ctrl.text.trim().length >= 5) Navigator.pop(ctx, ctrl.text.trim());
            },
            child: const Text('Anular', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (motivo == null || !mounted) return;

    try {
      await ref.read(cuentaPorPagarRepositoryProvider).anularCuentaPorPagar(
            item: item,
            motivo: motivo,
            adminUid: user.uid,
            adminNombre: user.nombre,
          );
      await _loadPeriodData(idEmpresa: item.idEmpresa, force: true);
      _showSnack('✓ Obligación CxP anulada.');
    } catch (e) {
      if (mounted) _showSnack('Error al anular obligación: $e', isError: true);
    }
  }

  void _showSnack(String msg, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError ? Colors.redAccent : const Color(0xFF059669),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final user = ref.watch(currentUserProfileProvider).value;
    final idEmpresa = (user?.idEmpresa ?? '').trim();

    if (idEmpresa.isNotEmpty && _loadedKey != '$idEmpresa|$_periodoContable' && !_isLoading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadPeriodData(idEmpresa: idEmpresa);
      });
    }

    final width = MediaQuery.sizeOf(context).width;
    final isMobile = width < 900;
    final monthLabel = DateFormat('MMMM yyyy', 'es_CL').format(_selectedMonth);

    final headerAndTabs = <Widget>[
      AdminResponsiveHeader(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'CxP & Flujo de Caja Real',
              style: TextStyle(
                fontSize: isMobile ? 20 : 26,
                fontWeight: FontWeight.bold,
                color: p.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Libro espejo RCV_COMPRAS (SII), pagos a proveedores y liquidez real CxC vs. CxP.',
              style: TextStyle(color: p.textSecondary, fontSize: 13),
            ),
          ],
        ),
        actions: [
          // Selector de período YYYY-MM
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: p.bgSurface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: p.borderSubtle),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  key: const Key('cxp_prev_month_btn'),
                  visualDensity: VisualDensity.compact,
                  onPressed: idEmpresa.isEmpty ? null : () => _shiftMonth(-1, idEmpresa),
                  icon: Icon(Icons.chevron_left_rounded, color: p.textPrimary, size: 18),
                ),
                Text(
                  monthLabel.toUpperCase(),
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                IconButton(
                  key: const Key('cxp_next_month_btn'),
                  visualDensity: VisualDensity.compact,
                  onPressed: idEmpresa.isEmpty ? null : () => _shiftMonth(1, idEmpresa),
                  icon: Icon(Icons.chevron_right_rounded, color: p.textPrimary, size: 18),
                ),
              ],
            ),
          ),
          OutlinedButton.icon(
            key: const Key('btn_nueva_cxp_manual'),
            onPressed: idEmpresa.isEmpty ? null : () => _openManualCxpDialog(idEmpresa),
            icon: const Icon(Icons.add_rounded, size: 17),
            label: const Text('Obligación Manual'),
          ),
          ElevatedButton.icon(
            key: const Key('btn_importar_rcv_compras'),
            style: ElevatedButton.styleFrom(
              backgroundColor: p.accent,
              foregroundColor: AppTheme.isDark(context) ? Colors.black : Colors.white,
            ),
            onPressed: idEmpresa.isEmpty ? null : () => _importarRcvComprasCsv(idEmpresa),
            icon: const Icon(Icons.upload_file_rounded, size: 17),
            label: const Text(
              'Importar RCV_COMPRAS (CSV)',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
      const SizedBox(height: 14),

      // Sub-tabs: Bandeja CxP | Flujo de Caja Real & IVA Estimado
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          ChoiceChip(
            key: const Key('cxp_tab_bandeja'),
            label: Text('Cuentas por Pagar (${_cxpList.where((c) => !c.isAnulado).length})'),
            selected: _activeTab == 0,
            onSelected: (_) => setState(() => _activeTab = 0),
          ),
          ChoiceChip(
            key: const Key('cxp_tab_flujo_caja'),
            label: const Text('Flujo de Caja Real & IVA Estimado'),
            selected: _activeTab == 1,
            onSelected: (_) => setState(() => _activeTab = 1),
          ),
        ],
      ),
      const SizedBox(height: 14),

      if (_error != null)
        Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Colors.redAccent.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Colors.redAccent.withValues(alpha: 0.5)),
          ),
          child: Text(_error!, style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
        ),
    ];

    if (isMobile) {
      return SafeArea(
        top: false,
        bottom: true,
        child: ListView(
          padding: const EdgeInsets.all(14),
          children: [
            ...headerAndTabs,
            if (_isLoading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_activeTab == 0)
              _buildCxpTray(context, isMobile, shrinkWrap: true)
            else
              _buildFlujoCajaTab(context, idEmpresa, isMobile, shrinkWrap: true),
          ],
        ),
      );
    }

    return SafeArea(
      top: false,
      bottom: true,
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ...headerAndTabs,
            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : (_activeTab == 0
                      ? _buildCxpTray(context, isMobile, shrinkWrap: false)
                      : _buildFlujoCajaTab(context, idEmpresa, isMobile, shrinkWrap: false)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCxpTray(BuildContext context, bool isMobile, {bool shrinkWrap = false}) {
    final p = context.palette;
    final activeDocs = _cxpList.where((c) => !c.isAnulado).toList();
    final q = _searchQuery.trim().toLowerCase();

    final baseFiltered = activeDocs.where((c) {
      if (_selectedProviderRut != null && c.rutEmisor != _selectedProviderRut) return false;
      if (_selectedCategoria != null && c.categoria != _selectedCategoria) return false;
      if (q.isNotEmpty) {
        final haystack = [
          c.razonSocialEmisor,
          c.rutEmisor,
          c.folio,
          CategoriaCompraCxp.label(c.categoria),
          c.payment?.bancoOrigen ?? '',
          c.payment?.numeroOperacion ?? '',
          c.payment?.folioEfectivo ?? '',
        ].join(' ').toLowerCase();
        if (!haystack.contains(q)) return false;
      }
      return true;
    }).toList();

    final pendientes = baseFiltered.where((c) => c.isPendiente).toList();
    final pagados = baseFiltered.where((c) => c.isPagado).toList();

    final totalPorPagar = pendientes.fold<double>(0.0, (s, c) => s + c.signedTotal);
    final totalPagado = pagados.fold<double>(0.0, (s, c) => s + c.signedTotal);

    final visibleList = switch (_statusFilter) {
      PaymentTrayStatusFilter.pendientes => pendientes,
      PaymentTrayStatusFilter.pagados => pagados,
      PaymentTrayStatusFilter.todos => baseFiltered,
    };

    final providersMap = <String, String>{};
    for (final c in activeDocs) {
      providersMap.putIfAbsent(c.rutEmisor, () => c.razonSocialEmisor);
    }
    final beneficiaries = providersMap.entries
        .map((e) => PaymentTrayBeneficiaryOption(
              id: e.key,
              label: e.value,
              roleBadge: e.key,
            ))
        .toList()
      ..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));

    return Column(
      children: [
        PaymentTrayFilterBar(
          selectedStatus: _statusFilter,
          onStatusChanged: (s) => setState(() => _statusFilter = s),
          pendingCount: pendientes.length,
          paidCount: pagados.length,
          totalCount: baseFiltered.length,
          totalPorPagar: totalPorPagar,
          totalPagadoEnFiltro: totalPagado,
          searchQuery: _searchQuery,
          onSearchChanged: (v) => setState(() => _searchQuery = v),
          searchHint: 'Buscar proveedor, RUT, folio o N° de operación...',
          beneficiaries: beneficiaries,
          selectedBeneficiaryId: _selectedProviderRut,
          onBeneficiaryChanged: (rut) => setState(() => _selectedProviderRut = rut),
          beneficiaryFilterLabel: 'Proveedor',
          showDateFilter: false,
          compact: isMobile,
        ),
        const SizedBox(height: 10),

        // Filtro rápido de categoría
        SizedBox(
          height: 34,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              ChoiceChip(
                label: const Text('Todas', style: TextStyle(fontSize: 11.5)),
                selected: _selectedCategoria == null,
                onSelected: (_) => setState(() => _selectedCategoria = null),
              ),
              const SizedBox(width: 6),
              ...CategoriaCompraCxp.all.map((cat) => Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(CategoriaCompraCxp.label(cat), style: const TextStyle(fontSize: 11.5)),
                      selected: _selectedCategoria == cat,
                      onSelected: (_) => setState(
                        () => _selectedCategoria = _selectedCategoria == cat ? null : cat,
                      ),
                    ),
                  )),
            ],
          ),
        ),
        const SizedBox(height: 12),

        if (shrinkWrap)
          (visibleList.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.inventory_2_outlined, size: 42, color: p.textMuted),
                      const SizedBox(height: 8),
                      Text(
                        'No hay obligaciones CxP en $_periodoContable.',
                        style: TextStyle(color: p.textPrimary, fontWeight: FontWeight.w700),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Importa el CSV RCV_COMPRAS del SII o registra una obligación manual.',
                        style: TextStyle(color: p.textSecondary, fontSize: 12.5),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                )
              : Column(
                  children: visibleList
                      .map((item) => _buildCxpCard(context, item, isMobile))
                      .toList(),
                ))
        else
          Expanded(
            child: visibleList.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.inventory_2_outlined, size: 48, color: p.textMuted),
                          const SizedBox(height: 10),
                          Text(
                            'No hay obligaciones CxP en $_periodoContable.',
                            style: TextStyle(color: p.textPrimary, fontWeight: FontWeight.w700),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Importa el CSV RCV_COMPRAS del SII o registra una obligación manual (leasing, cuota o servicio).',
                            style: TextStyle(color: p.textSecondary, fontSize: 12.5),
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  )
                : ListView.builder(
                    itemCount: visibleList.length,
                    itemBuilder: (context, idx) => _buildCxpCard(context, visibleList[idx], isMobile),
                  ),
          ),
      ],
    );
  }

  Widget _buildCxpCard(BuildContext context, CuentaPorPagarModel item, bool isMobile) {
    final p = context.palette;
    final isNc = item.isNotaCredito;

    final infoColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: (isNc ? p.infoText : p.accentText).withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(5),
              ),
              child: Text(
                TipoDteCompra.shortBadge(item.tipoDte),
                style: TextStyle(
                  color: isNc ? p.infoText : p.accentText,
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            Text(
              'Folio #${item.folio}',
              style: TextStyle(color: p.textPrimary, fontWeight: FontWeight.w800, fontSize: 13.5),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: p.bgSurfaceElevated,
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: p.borderSubtle),
              ),
              child: Text(
                CategoriaCompraCxp.label(item.categoria),
                style: TextStyle(color: p.textSecondary, fontSize: 10, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '${item.razonSocialEmisor} · ${item.rutEmisor}',
          style: TextStyle(color: p.textPrimary, fontSize: 13, fontWeight: FontWeight.w600),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 3),
        Text(
          'Emisión ${_dateFmt.format(item.fechaDocumento)}'
          '${item.fechaVencimiento != null ? ' · Vence ${_dateFmt.format(item.fechaVencimiento!)}' : ''}'
          ' · Neto ${NumberUtils.formatClp(item.montoNeto)} · IVA Créd. ${NumberUtils.formatClp(item.montoIvaRecuperable)}',
          style: TextStyle(color: p.textSecondary, fontSize: 11.5),
        ),
      ],
    );

    final amountAndAction = Column(
      crossAxisAlignment: isMobile ? CrossAxisAlignment.start : CrossAxisAlignment.end,
      children: [
        Text(
          '${isNc ? '-' : ''}${NumberUtils.formatClp(item.montoTotal)}',
          style: TextStyle(
            color: isNc ? p.infoText : p.textPrimary,
            fontSize: 15.5,
            fontWeight: FontWeight.w900,
          ),
        ),
        const SizedBox(height: 6),
        if (item.isPendiente)
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              ElevatedButton.icon(
                key: Key('cxp_pay_btn_${item.id}'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.isDark(context) ? Colors.white : p.accent,
                  foregroundColor: AppTheme.isDark(context) ? Colors.black : Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => _pagarCxp(item),
                icon: const Icon(Icons.payments_outlined, size: 15),
                label: const Text('Registrar Pago', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold)),
              ),
              IconButton(
                tooltip: 'Anular obligación',
                visualDensity: VisualDensity.compact,
                onPressed: () => _anularCxp(item),
                icon: Icon(Icons.block_outlined, size: 17, color: p.textMuted),
              ),
            ],
          )
        else
          Column(
            crossAxisAlignment: isMobile ? CrossAxisAlignment.start : CrossAxisAlignment.end,
            children: [
              PaymentRowSummaryBadge(
                payment: item.payment,
                fallbackPaidDate: item.payment?.fechaPago,
                alignment: isMobile ? CrossAxisAlignment.start : CrossAxisAlignment.end,
              ),
              if (item.payment?.isCashPayment == true &&
                  item.payment?.folioEfectivo != null) ...[
                const SizedBox(height: 4),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () => _exportValeCajaPdf(item),
                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 13),
                  label: const Text('Vale PDF', style: TextStyle(fontSize: 10.5)),
                ),
              ],
            ],
          ),
      ],
    );

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.bgSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.borderSubtle),
      ),
      child: isMobile
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                infoColumn,
                const SizedBox(height: 10),
                Divider(height: 1, color: p.borderSubtle),
                const SizedBox(height: 10),
                amountAndAction,
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(child: infoColumn),
                const SizedBox(width: 14),
                amountAndAction,
              ],
            ),
    );
  }

  Widget _buildFlujoCajaTab(
    BuildContext context,
    String idEmpresa,
    bool isMobile, {
    bool shrinkWrap = false,
  }) {
    final p = context.palette;
    final viaticos = ref.watch(adminViaticosProvider).value ?? const [];
    final globalSelectedMonth = ref.watch(selectedMonthProvider);
    final isSameAsGlobalMonth = globalSelectedMonth.year == _selectedMonth.year &&
        globalSelectedMonth.month == _selectedMonth.month;
    final gastos = _gastosPeriodoList.isNotEmpty || !isSameAsGlobalMonth
        ? _gastosPeriodoList
        : (ref.watch(monthlyExpensesProvider).value ?? const <ExpenseModel>[]);
    final config = ref.watch(companyConfigProvider).value;

    final snap = FlujoCajaRealService.compute(
      idEmpresa: idEmpresa,
      periodMonth: _selectedMonth,
      movimientosCxc: _cxcPeriodoList,
      cuentasPorPagar: _cxpList,
      viaticos: viaticos,
      gastos: gastos,
      remanenteIvaMesAnterior: config?.remanenteCreditoFiscalAcumulado ?? 0.0,
    );

    final kpiCards = [
      _kpiCard(
        context,
        title: 'CxC Cobrado Real',
        value: NumberUtils.formatClp(snap.cxcCobradoReal),
        subtitle: 'Por cobrar: ${NumberUtils.formatClp(snap.cxcPorCobrar)}',
        accent: p.successText,
      ),
      _kpiCard(
        context,
        title: 'Egresos Pagados',
        value: NumberUtils.formatClp(snap.totalEgresosPagados),
        subtitle: 'Por pagar: ${NumberUtils.formatClp(snap.totalObligacionesPorPagar)}',
        accent: Colors.amber,
      ),
      _kpiCard(
        context,
        title: 'Flujo de Caja Real Neto',
        value: NumberUtils.formatClp(snap.flujoCajaRealNeto),
        subtitle: 'Proyectado mes: ${NumberUtils.formatClp(snap.flujoProyectadoTotal)}',
        accent: snap.flujoCajaRealNeto >= 0 ? p.successText : Colors.redAccent,
      ),
      _kpiCard(
        context,
        title: 'IVA Neto Estimado',
        value: snap.ivaNetoAPagarEstimado > 0
            ? NumberUtils.formatClp(snap.ivaNetoAPagarEstimado)
            : 'Rem. ${NumberUtils.formatClp(snap.remanenteProyectadoSiguienteMes)}',
        subtitle:
            'Débito ${NumberUtils.formatClp(snap.ivaDebitoEstimado)} − Créd. ${NumberUtils.formatClp(snap.ivaCreditoEstimado)}',
        accent: snap.ivaNetoAPagarEstimado > 0 ? Colors.orange : p.infoText,
      ),
    ];

    final children = <Widget>[
      // Leyenda tributaria obligatoria (borrador referencial)
        Container(
          key: const Key('iva_disclaimer_banner'),
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 14),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.amber.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.amber.withValues(alpha: 0.55)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.info_outline_rounded, color: Colors.amber, size: 18),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  FlujoCajaRealSnapshot.disclaimerTributario,
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
        ),

        // KPI Grid responsivo (2 columnas < 900px, 4 columnas escritorio)
        LayoutBuilder(
          builder: (context, constraints) {
            final cols = constraints.maxWidth < 900 ? 2 : 4;
            const spacing = 10.0;
            final cardWidth =
                ((constraints.maxWidth - (spacing * (cols - 1))) / cols).clamp(130.0, 500.0);
            return Wrap(
              spacing: spacing,
              runSpacing: spacing,
              children: kpiCards
                  .map((card) => SizedBox(width: cardWidth, child: card))
                  .toList(),
            );
          },
        ),
        const SizedBox(height: 16),

        // Proyección de Liquidez Semanal (Sem 1..5)
        Container(
          key: const Key('flujo_caja_semanal_section'),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: p.bgSurface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: p.borderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Liquidez Semanal (${snap.periodoContable})',
                style: TextStyle(color: p.textPrimary, fontSize: 14.5, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 10),
              ...snap.semanas.map((s) => Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: p.bgSurfaceElevated,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: p.borderSubtle),
                    ),
                    child: Wrap(
                      spacing: 14,
                      runSpacing: 6,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Sem ${s.semanaNumero} (${s.rangoLabel})',
                          style: TextStyle(
                            color: p.textPrimary,
                            fontWeight: FontWeight.w800,
                            fontSize: 12.5,
                          ),
                        ),
                        Text(
                          'Entradas: ${NumberUtils.formatClp(s.entradasCobradas + s.entradasPorCobrar)}',
                          style: TextStyle(color: p.successText, fontSize: 12),
                        ),
                        Text(
                          'Salidas: ${NumberUtils.formatClp(s.salidasPagadas + s.salidasPorPagar)}',
                          style: const TextStyle(color: Colors.amber, fontSize: 12),
                        ),
                        Text(
                          'Proyectado: ${NumberUtils.formatClp(s.flujoProyectadoNeto)}',
                          style: TextStyle(
                            color: s.flujoProyectadoNeto >= 0 ? p.successText : Colors.redAccent,
                            fontWeight: FontWeight.w800,
                            fontSize: 12.5,
                          ),
                        ),
                      ],
                    ),
                  )),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Desglose Obligaciones & IVA Borrador
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: p.bgSurface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: p.borderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Desglose Consolidado de Egresos e IVA Estimado',
                style: TextStyle(color: p.textPrimary, fontSize: 14.5, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 10),
              _breakdownRow(context, 'CxP Proveedores (RCV / Manual) — Pagado', snap.cxpProveedoresPagado),
              _breakdownRow(context, 'CxP Proveedores (RCV / Manual) — Por Pagar', snap.cxpProveedoresPorPagar),
              _breakdownRow(context, 'Viáticos — Pagados', snap.viaticosPagados),
              _breakdownRow(context, 'Viáticos — Por Pagar', snap.viaticosPorPagar),
              _breakdownRow(context, 'Remuneraciones (Nómina) — Pagadas', snap.remuneracionesPagadas),
              _breakdownRow(context, 'Otros Egresos sin DTE / Peajes — Pagados', snap.otrosGastosPagados),
              Divider(height: 20, color: p.borderSubtle),
              _breakdownRow(context, 'IVA Débito Estimado (CxC)', snap.ivaDebitoEstimado),
              _breakdownRow(context, 'IVA Crédito Estimado (RCV_COMPRAS)', snap.ivaCreditoEstimado),
              _breakdownRow(context, 'Remanente Anterior Aplicado', snap.remanenteAnteriorAplicado),
              _breakdownRow(
                context,
                snap.ivaNetoAPagarEstimado > 0
                    ? 'IVA Neto Estimado a Pagar (Referencial)'
                    : 'Remanente Proyectado Mes Siguiente (Referencial)',
                snap.ivaNetoAPagarEstimado > 0
                    ? snap.ivaNetoAPagarEstimado
                    : snap.remanenteProyectadoSiguienteMes,
                bold: true,
              ),
            ],
          ),
        ),
      ];

    if (shrinkWrap) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      );
    }
    return ListView(children: children);
  }

  Widget _kpiCard(
    BuildContext context, {
    required String title,
    required String value,
    required String subtitle,
    required Color accent,
  }) {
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
              style: TextStyle(color: accent, fontSize: 19, fontWeight: FontWeight.w900),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: TextStyle(color: p.textMuted, fontSize: 11),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _breakdownRow(BuildContext context, String label, double value, {bool bold = false}) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: bold ? p.textPrimary : p.textSecondary,
                fontSize: 12.5,
                fontWeight: bold ? FontWeight.w800 : FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            NumberUtils.formatClp(value),
            style: TextStyle(
              color: p.textPrimary,
              fontSize: 13,
              fontWeight: bold ? FontWeight.w900 : FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _summaryChip(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Text(
        label,
        style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w700),
      ),
    );
  }
}
