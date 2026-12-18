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
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              queuedOffline
                  ? '✓ PDF generado y rendición guardada offline — se sincronizará al volver la señal.'
                  : '✓ PDF generado y rendición registrada como pendiente de pago.',
              style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.black),
            ),
            backgroundColor: queuedOffline ? const Color(0xFFF59E0B) : const Color(0xFFFFFFFF),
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

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Rendición de Viáticos', style: TextStyle(fontWeight: FontWeight.w700, letterSpacing: 0.3, color: AppColors.textPrimary)),
        backgroundColor: AppColors.background.withValues(alpha: 0.85),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── Contenido scrollable ──────────────────────────────────────
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (syncState.showIndicator) ...[
                    Container(
                      margin: const EdgeInsets.only(bottom: 14),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                      decoration: BoxDecoration(
                        color: const Color(0xFF141820),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: const Color(0xFFF59E0B).withValues(alpha: 0.65),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            syncState.hasPendingSync
                                ? Icons.cloud_upload_outlined
                                : Icons.cloud_off_rounded,
                            color: const Color(0xFFF59E0B),
                            size: 16,
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Text(
                              syncState.hasPendingSync
                                  ? 'Sin señal · Rendiciones pendientes se sincronizarán automáticamente al volver la cobertura'
                                  : 'Modo sin señal · Consultando viajes y viáticos guardados en caché local',
                              style: const TextStyle(
                                color: Color(0xFFFDE68A),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const Text(
                    'Selecciona los días trabajados. El sistema cruzará automáticamente con tus viajes completados en esas fechas.',
                    style: TextStyle(color: Colors.grey, fontSize: 14, height: 1.5),
                  ),
                  const SizedBox(height: 24),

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
                      padding: const EdgeInsets.all(28),
                      decoration: BoxDecoration(
                        color: const Color(0xFF161A22),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: _selectedRange != null
                              ? const Color(0xFFF59E0B)
                              : const Color(0xFFF59E0B).withValues(alpha: 0.3),
                          width: _selectedRange != null ? 1.5 : 1,
                        ),
                      ),
                      child: Column(
                        children: [
                          const Icon(Icons.date_range,
                              size: 56, color: Color(0xFFF59E0B)),
                          const SizedBox(height: 16),
                          Text(
                            _selectedRange == null
                                ? 'Toca para seleccionar fechas'
                                : '${_fmtDate(_selectedRange!.start)}  →  ${_fmtDate(_selectedRange!.end)}',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.bold,
                              color: _selectedRange != null
                                  ? Colors.white
                                  : Colors.grey,
                            ),
                          ),
                          if (_selectedRange != null) ...[
                            const SizedBox(height: 6),
                            Text(
                              '${ChileanHolidays.calendarDaysCountInclusive(_selectedRange!.start, _selectedRange!.end)} día(s) seleccionado(s)',
                              style: const TextStyle(color: Colors.grey, fontSize: 13),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),

                  const SizedBox(height: 24),

                  // ── Historial de rendiciones (scrollable) ───────────────
                  viaticosAsync.when(
                    loading: () => const Center(
                      child: CircularProgressIndicator(color: Color(0xFFF59E0B)),
                    ),
                    error: (e, s) => Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFF141820),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0xFFF59E0B).withValues(alpha: 0.5)),
                      ),
                      child: const Text(
                        'No se pudo actualizar el historial en este momento. Puedes continuar usando tus viajes cacheados.',
                        style: TextStyle(color: Color(0xFFFDE68A), fontSize: 12),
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

          // ── Botón Compartir (fijo abajo) ────────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
            child: SizedBox(
              height: 60,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFF59E0B),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                ),
                onPressed: (_selectedRange == null || _isGenerating)
                    ? null
                    : _sendRequest,
                icon: _isGenerating
                    ? const SizedBox(
                        width: 24, height: 24,
                        child: CircularProgressIndicator(
                            color: Colors.white, strokeWidth: 2.5),
                      )
                    : const Icon(Icons.share),
                label: Text(
                  _isGenerating ? 'GENERANDO PDF...' : 'COMPARTIR RENDICIÓN',
                  style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 1),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ─── Leyenda de colores ────────────────────────────────────────────────────

  Widget _buildLeyenda() {
    return Row(
      children: [
        _legendaItem(
          color: const Color(0xFF9E9E9E).withValues(alpha: 0.25),
          border: const Color(0xFF9E9E9E),
          label: 'Pendiente de pago',
        ),
        const SizedBox(width: 12),
        _legendaItem(
          color: const Color(0xFFFFFFFF).withValues(alpha: 0.2),
          border: const Color(0xFFFFFFFF),
          label: 'Pagado',
        ),
      ],
    );
  }

  Widget _legendaItem({required Color color, required Color border, required String label}) {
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
        Text(label, style: const TextStyle(color: Colors.grey, fontSize: 12)),
      ],
    );
  }

  // ─── Historial de rendiciones ──────────────────────────────────────────────

  Widget _buildHistorial(List<ViaticoModel> viaticos) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('Rendiciones anteriores:',
            style: TextStyle(
                color: Colors.grey,
                fontSize: 12,
                fontWeight: FontWeight.bold,
                letterSpacing: 1)),
        const SizedBox(height: 8),
        ...viaticos.map((v) => _buildViaticoBadge(v)),
      ],
    );
  }

  Widget _buildViaticoBadge(ViaticoModel v) {
    // Colores según estado (tenue y traslúcido, como acordado)
    final isPendiente = v.isPendiente;
    final bgColor = isPendiente
        ? const Color(0xFF9E9E9E).withValues(alpha: 0.12)
        : const Color(0xFFFFFFFF).withValues(alpha: 0.10);
    final borderColor = isPendiente
        ? const Color(0xFF9E9E9E).withValues(alpha: 0.5)
        : const Color(0xFFFFFFFF).withValues(alpha: 0.5);
    final textColor = isPendiente ? const Color(0xFF9E9E9E) : const Color(0xFFFFFFFF);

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
            color: textColor,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '${_fmtDate(v.fechaInicio)} → ${_fmtDate(v.fechaFin)}',
              style: TextStyle(
                  color: textColor,
                  fontSize: 13,
                  fontWeight: FontWeight.bold),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: borderColor,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              isPendiente ? 'Pendiente' : 'Pagado',
              style: TextStyle(
                  color: isPendiente ? Colors.black : Colors.black,
                  fontSize: 10,
                  fontWeight: FontWeight.bold),
            ),
          ),
          const SizedBox(width: 8),
          // ── Menú de opciones ──
          PopupMenuButton<String>(
            icon: Icon(Icons.more_vert, color: textColor, size: 20),
            color: const Color(0xFF161A22),
            onSelected: (val) {
              if (val == 'pdf') {
                _regenerarPdf(v);
              } else if (val == 'delete') {
                _eliminarRendicion(v);
              }
            },
            itemBuilder: (ctx) => [
              const PopupMenuItem(
                value: 'pdf',
                child: Row(
                  children: [
                    Icon(Icons.picture_as_pdf, color: Colors.white, size: 18),
                    SizedBox(width: 8),
                    Text('Descargar PDF', style: TextStyle(color: Colors.white, fontSize: 13)),
                  ],
                ),
              ),
              if (isPendiente)
                const PopupMenuItem(
                  value: 'delete',
                  child: Row(
                    children: [
                      Icon(Icons.delete_outline, color: Colors.redAccent, size: 18),
                      SizedBox(width: 8),
                      Text('Eliminar Rendición', style: TextStyle(color: Colors.redAccent, fontSize: 13)),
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
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF161A22),
        title: const Text('Eliminar Rendición', style: TextStyle(color: Colors.white)),
        content: const Text(
          '¿Estás seguro de que deseas eliminar esta rendición pendiente?\n\nAl eliminarla, los días y viajes quedarán liberados para que puedas incluirlos en una nueva rendición.',
          style: TextStyle(color: Colors.grey),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar', style: TextStyle(color: Colors.grey))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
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
