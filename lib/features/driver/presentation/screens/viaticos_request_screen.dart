import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../trips/data/repositories/trip_repository.dart';
import '../../../trips/domain/models/viatico_model.dart';
import '../../../trips/domain/services/pdf_service.dart';
import '../../../trips/presentation/providers/trip_provider.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/features/admin/domain/models/company_config_model.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import '../../../../core/utils/chilean_holidays.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../widgets/viaticos_calendar_picker_modal.dart';

class ViaticosRequestScreen extends ConsumerStatefulWidget {
  const ViaticosRequestScreen({super.key});

  @override
  ConsumerState<ViaticosRequestScreen> createState() =>
      _ViaticosRequestScreenState();
}

class _ViaticosRequestScreenState extends ConsumerState<ViaticosRequestScreen> {
  DateTimeRange? _selectedRange;
  bool _isGenerating = false;

  // ─── Selección de fechas ────────────────────────────────────────────────────

  Future<void> _selectDateRange() async {
    final existingViaticos = ref.read(viaticosProvider).value ?? [];
    final range = await ViaticosCalendarPickerModal.show(
      context: context,
      existingViaticos: existingViaticos,
      initialRange: _selectedRange,
    );
    if (!mounted) return;
    if (range != null) setState(() => _selectedRange = range);
  }

  // ─── Generar PDF y guardar en Firestore ────────────────────────────────────

  Future<void> _sendRequest() async {
    if (_selectedRange == null) return;
    setState(() => _isGenerating = true);

    try {
      final user = ref.read(currentUserProfileProvider).value;
      final config = ref.read(driverCompanyConfigProvider).value ?? CompanyConfigModel(idEmpresa: user?.idEmpresa ?? '');
      if (user == null) throw Exception('No hay usuario activo');

      final sA = DateUtils.dateOnly(_selectedRange!.start);
      final eA = DateUtils.dateOnly(_selectedRange!.end);
      if (eA.isBefore(sA)) {
        throw Exception('La fecha de término no puede ser anterior a la fecha de inicio.');
      }

      final existingViaticos = ref.read(viaticosProvider).value ?? [];
      for (final v in existingViaticos) {
        // Verificar superposición DST-safe: sA <= eB y eA >= sB (`CNT-018`)
        final sB = DateUtils.dateOnly(v.fechaInicio);
        final eB = DateUtils.dateOnly(v.fechaFin);

        if (!sA.isAfter(eB) && !eA.isBefore(sB)) {
          throw Exception('El rango seleccionado se superpone con la rendición del ${_fmtDate(v.fechaInicio)} al ${_fmtDate(v.fechaFin)}.\n\nPara corregir, debes eliminar esa rendición pendiente.');
        }
      }

      final trips = await ref.read(tripRepositoryProvider).getTripsByDateRange(
            sA,
            eA,
          );

      if (trips.isEmpty) {
        throw Exception('No hay viajes realizados en este rango de fechas.');
      }

      final company = await ref.read(tripRepositoryProvider).getCompany(user.idEmpresa);
      final viaticoCalc = TmsBackbone.calculateTripsViaticos(
        trips: trips,
        driver: user,
        config: config,
      );
      final tripIds = trips.where((t) => t.isRealizadoOperativo).map((t) => t.id).toSet().toList();
      final diasRendidos = trips
          .where((t) => t.isRealizadoOperativo)
          .map((t) => '${t.startDate.year}-${t.startDate.month}-${t.startDate.day}')
          .toSet()
          .length;

      // Genera y comparte el PDF con Razón Social/RUT del tenant y bloque de firma (`CNT-019`)
      await PdfService.generateAndShareViaticosPdf(
        user,
        sA,
        eA,
        trips,
        config,
        company: company,
        montoTotalCongelado: viaticoCalc.total,
      );

      // Guarda la rendición en Firestore con montoTotal estimado y tripIds (`CNT-015`)
      final viatico = ViaticoModel(
        id: 'VIAT-${DateTime.now().millisecondsSinceEpoch}',
        idChofer: user.uid,
        idEmpresa: user.idEmpresa,
        fechaInicio: sA,
        fechaFin: eA,
        estado: 'pendiente',
        creadoEn: DateTime.now(),
        montoTotal: viaticoCalc.total > 0 ? viaticoCalc.total.round().toDouble() : null,
        diasPagados: diasRendidos,
        tripIds: tripIds,
      );
      final repo = ref.read(tripRepositoryProvider);
      await repo.saveViatico(viatico);

      if (mounted) {
        final queuedOffline = repo.lastWriteWasQueuedOffline;
        final colors = context.heirlogColors;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              queuedOffline
                  ? '✓ PDF generado y rendición guardada offline — se sincronizará al volver la señal.'
                  : '✓ PDF generado y rendición registrada como pendiente de pago.',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: queuedOffline ? colors.onAccent : Colors.white,
              ),
            ),
            backgroundColor: queuedOffline ? colors.accent : colors.success,
            behavior: SnackBarBehavior.floating,
          ),
        );
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isGenerating = false);
    }
  }

  // ─── BUILD ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final viaticosAsync = ref.watch(viaticosProvider);
    final syncState = ref.watch(cabinSyncStatusProvider).value ?? const CabinSyncSnapshot();
    final colors = context.heirlogColors;

    return Scaffold(
      backgroundColor: colors.scaffoldBg,
      appBar: AppBar(
        title: Text('Rendición de Viáticos', style: TextStyle(fontWeight: FontWeight.w700, letterSpacing: 0.3, color: colors.textPrimary)),
        backgroundColor: colors.cardBg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      body: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ── Contenido scrollable ──────────────────────────────────────
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (syncState.showIndicator) ...[
                      Container(
                        margin: const EdgeInsets.only(bottom: 14),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                        decoration: BoxDecoration(
                          color: colors.warningSoft,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: colors.warning.withValues(alpha: 0.6),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              syncState.hasPendingSync
                                  ? Icons.cloud_upload_outlined
                                  : Icons.cloud_off_rounded,
                              color: colors.warning,
                              size: 16,
                            ),
                            const SizedBox(width: 9),
                            Expanded(
                              child: Text(
                                syncState.hasPendingSync
                                    ? 'Sin señal · Rendiciones pendientes se sincronizarán automáticamente al volver la cobertura'
                                    : 'Modo sin señal · Consultando viajes y viáticos guardados en caché local',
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
                    ],
                    Text(
                      'Selecciona los días trabajados. El sistema cruzará automáticamente con tus viajes completados en esas fechas.',
                      style: TextStyle(color: colors.textSecondary, fontSize: 14, height: 1.5),
                    ),
                    const SizedBox(height: 20),

                    // ── Leyenda de colores ──────────────────────────────────
                    viaticosAsync.when(
                      loading: () => const SizedBox.shrink(),
                      error: (e, s) => const SizedBox.shrink(),
                      data: (viaticos) => viaticos.isEmpty
                          ? const SizedBox.shrink()
                          : _buildLeyenda(),
                    ),

                    const SizedBox(height: 16),

                    // ── Selector de fechas ──────────────────────────────────
                    GestureDetector(
                      onTap: _selectDateRange,
                      child: Container(
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: colors.cardBg,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: _selectedRange != null
                                ? colors.accent
                                : colors.border,
                            width: _selectedRange != null ? 1.5 : 1,
                          ),
                        ),
                        child: Column(
                          children: [
                            Icon(Icons.date_range,
                                size: 52, color: colors.accent),
                            const SizedBox(height: 14),
                            Text(
                              _selectedRange == null
                                  ? 'Toca para seleccionar fechas'
                                  : '${_fmtDate(_selectedRange!.start)}  →  ${_fmtDate(_selectedRange!.end)}',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 16.5,
                                fontWeight: FontWeight.bold,
                                color: _selectedRange != null
                                    ? colors.textPrimary
                                    : colors.textSecondary,
                              ),
                            ),
                            if (_selectedRange != null) ...[
                              const SizedBox(height: 6),
                              Text(
                                '${ChileanHolidays.calendarDaysCountInclusive(_selectedRange!.start, _selectedRange!.end)} día(s) seleccionado(s)',
                                style: TextStyle(color: colors.textSecondary, fontSize: 13),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: 24),

                    // ── Historial de rendiciones (scrollable) ───────────────
                    viaticosAsync.when(
                      loading: () => Center(
                        child: CircularProgressIndicator(color: colors.accent),
                      ),
                      error: (e, s) => Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: colors.warningSoft,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: colors.warning.withValues(alpha: 0.5)),
                        ),
                        child: Text(
                          'No se pudo actualizar el historial en este momento. Puedes continuar usando tus viajes cacheados.',
                          style: TextStyle(color: colors.warning, fontSize: 12),
                        ),
                      ),
                      data: (viaticos) => viaticos.isEmpty
                          ? const SizedBox.shrink()
                          : _buildHistorial(viaticos),
                    ),
                  ],
                ),
              ),
            ),

            // ── Botón Compartir (fijo abajo con padding dinámico) ───────────
            Padding(
              padding: EdgeInsets.fromLTRB(
                20,
                8,
                20,
                MediaQuery.viewPaddingOf(context).bottom + 16,
              ),
              child: SizedBox(
                height: 56,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: colors.accent,
                    foregroundColor: colors.onAccent,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                  onPressed: (_selectedRange == null || _isGenerating)
                      ? null
                      : _sendRequest,
                  icon: _isGenerating
                      ? SizedBox(
                          width: 22, height: 22,
                          child: CircularProgressIndicator(
                              color: colors.onAccent, strokeWidth: 2.5),
                        )
                      : const Icon(Icons.share),
                  label: Text(
                    _isGenerating ? 'GENERANDO PDF...' : 'COMPARTIR RENDICIÓN',
                    style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.8),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ─── Leyenda de colores ────────────────────────────────────────────────────

  Widget _buildLeyenda() {
    final colors = context.heirlogColors;
    return Wrap(
      spacing: 14,
      runSpacing: 6,
      children: [
        _legendaItem(
          color: colors.accentSoft,
          border: colors.accent,
          label: 'Pendiente de pago',
        ),
        _legendaItem(
          color: colors.successSoft,
          border: colors.success,
          label: 'Pagado',
        ),
      ],
    );
  }

  Widget _legendaItem({required Color color, required Color border, required String label}) {
    final colors = context.heirlogColors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 16,
          height: 16,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: border, width: 1.5),
          ),
        ),
        const SizedBox(width: 6),
        Text(label, style: TextStyle(color: colors.textSecondary, fontSize: 12)),
      ],
    );
  }

  // ─── Historial de rendiciones ──────────────────────────────────────────────

  Widget _buildHistorial(List<ViaticoModel> viaticos) {
    final colors = context.heirlogColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('Rendiciones anteriores:',
            style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.bold,
                letterSpacing: 1)),
        const SizedBox(height: 8),
        ...viaticos.map((v) => _buildViaticoBadge(v)),
      ],
    );
  }

  Widget _buildViaticoBadge(ViaticoModel v) {
    final colors = context.heirlogColors;
    final isPendiente = v.isPendiente;
    final bgColor = isPendiente ? colors.accentSoft : colors.successSoft;
    final borderColor = isPendiente
        ? colors.accent.withValues(alpha: 0.45)
        : colors.success.withValues(alpha: 0.45);
    final accentColor = isPendiente ? colors.accentDeep : colors.success;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Row(
        children: [
          Icon(
            isPendiente ? Icons.access_time : Icons.check_circle_outline,
            size: 16,
            color: accentColor,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${_fmtDate(v.fechaInicio)} → ${_fmtDate(v.fechaFin)}',
                  style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.bold),
                  overflow: TextOverflow.ellipsis,
                ),
                if (!isPendiente) ...[
                  const SizedBox(height: 3),
                  Text(
                    [
                      if (v.montoTotal != null && v.montoTotal! > 0)
                        NumberUtils.formatClp(v.montoTotal),
                      if (v.payment != null)
                        v.payment!.compactSummaryLine(fallbackDate: v.fechaPago)
                      else if (v.fechaPago != null)
                        'Pagado ${_fmtDate(v.fechaPago!)}',
                    ].join(' · '),
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 1),
                  Text(
                    v.payment?.receiptStatusLabel ?? 'Sin comprobante adjunto',
                    style: TextStyle(
                      color: (v.payment?.hasReceipt ?? false)
                          ? colors.accentDeep
                          : colors.textSecondary,
                      fontSize: 10,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: accentColor,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              isPendiente ? 'Pendiente' : 'Pagado',
              style: TextStyle(
                  color: isPendiente ? colors.onAccent : Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.bold),
            ),
          ),
          const SizedBox(width: 4),
          // ── Menú de opciones ──
          PopupMenuButton<String>(
            icon: Icon(Icons.more_vert, color: colors.textSecondary, size: 20),
            color: colors.cardBg,
            onSelected: (val) {
              if (val == 'pdf') {
                _regenerarPdf(v);
              } else if (val == 'delete') {
                _eliminarRendicion(v);
              }
            },
            itemBuilder: (ctx) => [
              PopupMenuItem(
                value: 'pdf',
                child: Row(
                  children: [
                    Icon(Icons.picture_as_pdf, color: colors.textPrimary, size: 18),
                    const SizedBox(width: 8),
                    Text('Descargar PDF', style: TextStyle(color: colors.textPrimary, fontSize: 13)),
                  ],
                ),
              ),
              if (isPendiente)
                PopupMenuItem(
                  value: 'delete',
                  child: Row(
                    children: [
                      Icon(Icons.delete_outline, color: colors.danger, size: 18),
                      const SizedBox(width: 8),
                      Text('Eliminar Rendición', style: TextStyle(color: colors.danger, fontSize: 13)),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  // ─── Funciones de opciones ────────────────────────────────────────────────

  Future<void> _regenerarPdf(ViaticoModel v) async {
    setState(() => _isGenerating = true);
    try {
      final user = ref.read(currentUserProfileProvider).value;
      final config = ref.read(driverCompanyConfigProvider).value ?? CompanyConfigModel(idEmpresa: user?.idEmpresa ?? '');
      if (user == null) throw Exception('No hay usuario activo');

      final trips = await ref.read(tripRepositoryProvider).getTripsByDateRange(
            v.fechaInicio,
            v.fechaFin,
          );

      if (trips.isEmpty) {
         throw Exception('No se encontraron viajes para ese periodo.');
      }

      final company = await ref.read(tripRepositoryProvider).getCompany(user.idEmpresa);
      await PdfService.generateAndShareViaticosPdf(
        user,
        v.fechaInicio,
        v.fechaFin,
        trips,
        config,
        company: company,
        montoTotalCongelado: v.isPagado ? v.montoTotal : null,
        fechaPago: v.fechaPago,
      );

    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red));
      }
    } finally {
      if (mounted) setState(() => _isGenerating = false);
    }
  }

  Future<void> _eliminarRendicion(ViaticoModel v) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final colors = ctx.heirlogColors;
        return AlertDialog(
          backgroundColor: colors.cardBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: colors.border),
          ),
          title: Text('Eliminar Rendición', style: TextStyle(color: colors.textPrimary)),
          content: Text(
            '¿Estás seguro de que deseas eliminar esta rendición pendiente?\n\nAl eliminarla, los días y viajes quedarán liberados para que puedas incluirlos en una nueva rendición.',
            style: TextStyle(color: colors.textSecondary),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancelar', style: TextStyle(color: colors.textSecondary))),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: colors.danger, foregroundColor: Colors.white),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Eliminar'),
            ),
          ],
        );
      },
    );

    if (confirm == true) {
      try {
        await ref.read(tripRepositoryProvider).deleteViatico(v.id);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Rendición eliminada correctamente.'), backgroundColor: Colors.green));
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error al eliminar: $e'), backgroundColor: Colors.red));
        }
      }
    }
  }

  String _fmtDate(DateTime dt) =>
      '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}/${dt.year}';
}
