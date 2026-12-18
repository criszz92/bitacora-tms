import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../data/repositories/admin_repository.dart';
import '../../domain/services/tenant_excel_importer_service.dart';
import '../providers/admin_provider.dart';
import 'admin_responsive_header.dart';

/// Diálogo Web de Carga Inicial por Tenant (`HEIRLOG_TMS_Plantilla_Carga_Inicial_v1.xlsx`).
///
/// Estética carbón + ámbar. Opera exclusivamente sobre el `idEmpresa` del Admin autenticado,
/// valida `<= 2 MB` y `<= 500` filas totales (`SEC-028`), muestra semáforo de resultados por
/// módulo, separa conductores `APP MÓVIL` que requieren invitación y persiste en chunks `<= 450`.
class TenantExcelImporterDialog extends ConsumerStatefulWidget {
  const TenantExcelImporterDialog({super.key});

  @override
  ConsumerState<TenantExcelImporterDialog> createState() =>
      _TenantExcelImporterDialogState();
}

class _TenantExcelImporterDialogState
    extends ConsumerState<TenantExcelImporterDialog> {
  bool _isParsing = false;
  bool _isSubmitting = false;
  String? _fileName;
  int? _fileSizeBytes;
  TenantExcelImportPlan? _plan;
  TenantExcelCommitResult? _commitResult;
  String? _submitError;

  Future<void> _pickAndParseExcel() async {
    if (_isParsing || _isSubmitting) return;
    final user = ref.read(currentUserProfileProvider).value;
    if (user == null || user.idEmpresa.trim().isEmpty) return;

    setState(() {
      _isParsing = true;
      _submitError = null;
      _commitResult = null;
    });

    try {
      final picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['xlsx'],
        allowMultiple: false,
        withData: true,
      );
      if (picked == null || picked.files.isEmpty) return;

      final file = picked.files.first;
      final bytes = file.bytes;
      if (bytes == null) {
        if (!mounted) return;
        setState(() {
          _fileName = file.name;
          _fileSizeBytes = null;
          _plan = TenantExcelImportPlan(
            idEmpresa: user.idEmpresa,
            fatalError:
                'No se pudieron leer los bytes del archivo seleccionado. Intenta nuevamente.',
          );
        });
        return;
      }

      final parsedPlan = TenantExcelImporterService.parseWorkbook(
        bytes,
        idEmpresa: user.idEmpresa,
      );

      if (!mounted) return;
      setState(() {
        _fileName = file.name;
        _fileSizeBytes = bytes.length;
        _plan = parsedPlan;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _plan = TenantExcelImportPlan(
          idEmpresa: user.idEmpresa,
          fatalError: 'Error inesperado al leer el archivo Excel: $e',
        );
      });
    } finally {
      if (mounted) setState(() => _isParsing = false);
    }
  }

  Future<void> _commitValidRecords() async {
    if (_isSubmitting || _isParsing) return;
    final plan = _plan;
    final user = ref.read(currentUserProfileProvider).value;
    if (plan == null || !plan.hasImportableRecords || user == null) return;

    setState(() {
      _isSubmitting = true;
      _submitError = null;
    });

    try {
      final result = await ref.read(adminRepositoryProvider).commitTenantExcelImport(
            idEmpresa: user.idEmpresa,
            adminUid: user.uid,
            adminNombre: user.nombre,
            plan: plan,
            fileName: _fileName,
          );
      if (!mounted) return;
      setState(() => _commitResult = result);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '✓ Carga inicial aplicada: ${result.vehiclesWritten} vehículos, '
            '${result.passiveDriversWritten} choferes Solo Web, '
            '${result.clientsWritten} clientes y ${result.recurringExpensesWritten} gastos fijos.',
          ),
          backgroundColor: const Color(0xFF10B981),
          duration: const Duration(seconds: 5),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _submitError = 'No se pudo guardar la importación: $e');
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final user = ref.watch(currentUserProfileProvider).value;
    final isAdmin = user != null && (user.rol == 'ADMIN' || user.isSuperAdmin);

    if (!isAdmin || user.idEmpresa.trim().isEmpty) {
      return AlertDialog(
        backgroundColor: p.bgSurface,
        title: Text(
          'Acceso restringido',
          style: TextStyle(color: p.textPrimary, fontWeight: FontWeight.bold),
        ),
        content: Text(
          'Solo un Administrador autenticado con empresa activa puede importar la carga inicial.',
          style: TextStyle(color: p.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cerrar'),
          ),
        ],
      );
    }

    final plan = _plan;
    final canImport = !_isSubmitting &&
        !_isParsing &&
        _commitResult == null &&
        plan != null &&
        plan.hasImportableRecords;

    return Dialog(
      backgroundColor: p.bgSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: p.borderSubtle),
      ),
      child: Container(
        width: adminResponsiveDialogWidth(context, 860),
        constraints: const BoxConstraints(maxHeight: 720),
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Cabecera carbón + ámbar ──
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: p.accentSoft,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: p.accent.withValues(alpha: 0.4)),
                  ),
                  child: Icon(Icons.table_view_rounded, color: p.accent, size: 24),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'IMPORTADOR CARGA INICIAL (EXCEL .XLSX)',
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.4,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Plantilla HEIRLOG TMS (1_EMPRESA a 5_GASTOS_FIJOS) · Máx. 2 MB y 500 filas totales',
                        style: TextStyle(color: p.textSecondary, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Cerrar',
                  onPressed: _isSubmitting ? null : () => Navigator.of(context).pop(),
                  icon: Icon(Icons.close, color: p.textMuted),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // ── Barra selector archivo ──
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: p.bgSurfaceElevated,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: p.borderSubtle),
              ),
              child: Wrap(
                spacing: 12,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  ElevatedButton.icon(
                    onPressed: (_isParsing || _isSubmitting) ? null : _pickAndParseExcel,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: p.accent,
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    icon: _isParsing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black),
                          )
                        : const Icon(Icons.upload_file_rounded, size: 18),
                    label: Text(
                      _fileName == null ? 'Seleccionar plantilla .xlsx' : 'Cambiar archivo .xlsx',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  if (_fileName != null)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.description_outlined, size: 16, color: p.accentText),
                        const SizedBox(width: 6),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 320),
                          child: Text(
                            _fileName!,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: p.textPrimary,
                              fontWeight: FontWeight.w600,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                        if (_fileSizeBytes != null) ...[
                          const SizedBox(width: 8),
                          Text(
                            '(${(_fileSizeBytes! / 1024).toStringAsFixed(1)} KB'
                            '${plan != null ? ' · ${plan.totalRowsScanned}/${TenantExcelImporterService.maxTotalRows} filas' : ''})',
                            style: TextStyle(color: p.textMuted, fontSize: 11.5),
                          ),
                        ],
                      ],
                    )
                  else
                    Text(
                      'La fila 4 de ejemplo y las hojas de portada/catálogos se omiten automáticamente.',
                      style: TextStyle(color: p.textMuted, fontSize: 12),
                    ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // ── Cuerpo scrollable de vista previa / semáforo ──
            Expanded(
              child: _buildBody(context, plan),
            ),

            if (_submitError != null) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: p.dangerSoft,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: p.dangerText.withValues(alpha: 0.45)),
                ),
                child: Text(
                  _submitError!,
                  style: TextStyle(color: p.dangerText, fontSize: 12.5),
                ),
              ),
            ],

            const SizedBox(height: 14),
            Divider(color: p.borderSubtle, height: 1),
            const SizedBox(height: 14),

            // ── Footer de acciones ──
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: _isSubmitting ? null : () => Navigator.of(context).pop(),
                  child: Text(
                    _commitResult != null ? 'Cerrar' : 'Cancelar',
                    style: TextStyle(color: p.textSecondary),
                  ),
                ),
                const SizedBox(width: 12),
                if (_commitResult == null)
                  ElevatedButton.icon(
                    onPressed: canImport ? _commitValidRecords : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: p.accent,
                      foregroundColor: Colors.black,
                      disabledBackgroundColor: p.borderSubtle,
                      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    icon: _isSubmitting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black),
                          )
                        : const Icon(Icons.cloud_upload_rounded, size: 18),
                    label: Text(
                      _isSubmitting
                          ? 'Importando...'
                          : 'Importar Registros Válidos'
                              '${plan != null && plan.totalValidRecords > 0 ? ' (${plan.totalValidRecords})' : ''}',
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context, TenantExcelImportPlan? plan) {
    final p = context.palette;

    if (plan == null) {
      return Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 500),
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: p.bgSurfaceElevated,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: p.borderSubtle),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.file_present_outlined, size: 42, color: p.accent),
              const SizedBox(height: 12),
              Text(
                'Sube tu archivo HEIRLOG_TMS_Plantilla_Carga_Inicial_v1.xlsx',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: p.textPrimary,
                  fontWeight: FontWeight.bold,
                  fontSize: 14.5,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Validaremos RUTs (Módulo 11), patentes sin duplicados, configuración MOP, tarifario por cliente y gastos fijos antes de escribir en tu empresa. Re-subir el archivo actualiza sin duplicar.',
                textAlign: TextAlign.center,
                style: TextStyle(color: p.textSecondary, fontSize: 12.5, height: 1.45),
              ),
            ],
          ),
        ),
      );
    }

    if (plan.hasFatalError) {
      return Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 520),
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: p.dangerSoft,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: p.dangerText.withValues(alpha: 0.5)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.error_outline, color: p.dangerText, size: 24),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'No se puede procesar este archivo',
                      style: TextStyle(
                        color: p.dangerText,
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      plan.fatalError!,
                      style: TextStyle(color: p.textPrimary, fontSize: 12.5, height: 1.4),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_commitResult != null) ...[
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 14),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: p.successSoft,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: p.successText.withValues(alpha: 0.45)),
              ),
              child: Row(
                children: [
                  Icon(Icons.check_circle_outline, color: p.successText, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Importación completada en ${_commitResult!.batchesExecuted} lote(s) seguro(s). '
                      'Total escritos: ${_commitResult!.totalRecordsWritten} registro(s).',
                      style: TextStyle(
                        color: p.successText,
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],

          // ── Semáforo resumen global ──
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _summaryChip(
                context,
                icon: Icons.check_circle_rounded,
                label: 'Válidos a importar',
                value: '${plan.totalValidRecords}',
                color: p.successText,
                bg: p.successSoft,
              ),
              _summaryChip(
                context,
                icon: Icons.error_outline_rounded,
                label: 'Filas con error',
                value: '${plan.errors.length}',
                color: plan.errors.isEmpty ? p.textMuted : p.dangerText,
                bg: plan.errors.isEmpty ? p.bgSurfaceElevated : p.dangerSoft,
              ),
              _summaryChip(
                context,
                icon: Icons.mail_outline_rounded,
                label: 'Choferes App (requieren invitación)',
                value: '${plan.requierenInvitacion.length}',
                color: plan.requierenInvitacion.isEmpty ? p.textMuted : p.accentText,
                bg: plan.requierenInvitacion.isEmpty ? p.bgSurfaceElevated : p.accentSoft,
              ),
            ],
          ),
          const SizedBox(height: 16),

          // ── Resumen por módulo ──
          Text(
            'RESUMEN POR MÓDULO',
            style: TextStyle(
              color: p.textMuted,
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
            ),
          ),
          const SizedBox(height: 8),
          _moduleTile(
            context,
            icon: Icons.business_outlined,
            title: '1_EMPRESA — Datos y Parámetros Fiscales',
            subtitle: plan.hasCompanyPatch
                ? '${plan.empresaPatch!.populatedFieldsCount} campo(s) válidos detectados para actualizar empresa y configuración.'
                : 'Sin cambios detectados en hoja 1_EMPRESA.',
            validCount: plan.hasCompanyPatch ? 1 : 0,
            errorCount: plan.errorsForSheet(TenantExcelImporterService.sheetEmpresa).length,
          ),
          _moduleTile(
            context,
            icon: Icons.local_shipping_outlined,
            title: '2_FLOTA — Tractos y Semirremolques',
            subtitle:
                '${plan.ownVehiclesCount} propia(s) · ${plan.thirdPartyVehiclesCount} tercerizado(s)/fletero(s) (sin contaminar estanque propio).',
            validCount: plan.vehicles.length,
            errorCount: plan.errorsForSheet(TenantExcelImporterService.sheetFlota).length,
          ),
          _moduleTile(
            context,
            icon: Icons.badge_outlined,
            title: '3_CONDUCTORES — Choferes Solo Web / App Móvil',
            subtitle:
                '${plan.passiveDrivers.length} Solo Web listo(s) para importar · ${plan.requierenInvitacion.length} App Móvil (requieren invitación).',
            validCount: plan.passiveDrivers.length,
            errorCount: plan.errorsForSheet(TenantExcelImporterService.sheetConductores).length,
          ),
          _moduleTile(
            context,
            icon: Icons.route_outlined,
            title: '4_CLIENTES_TARIFARIO — Clientes y Rutas Contratadas',
            subtitle:
                '${plan.clients.length} cliente(s) agrupados con ${plan.totalTariffRoutes} tramo(s) tarifados.',
            validCount: plan.clients.length,
            errorCount: plan.errorsForSheet(TenantExcelImporterService.sheetClientes).length,
          ),
          _moduleTile(
            context,
            icon: Icons.repeat_outlined,
            title: '5_GASTOS_FIJOS — Gastos Mensuales Recurrentes',
            subtitle:
                '${plan.recurringExpenses.length} gasto(s) fijo(s) normalizados según documento tributario.',
            validCount: plan.recurringExpenses.length,
            errorCount: plan.errorsForSheet(TenantExcelImporterService.sheetGastosFijos).length,
          ),

          // ── Conductores APP MÓVIL que requieren invitación ──
          if (plan.requierenInvitacion.isNotEmpty) ...[
            const SizedBox(height: 14),
            Container(
              decoration: BoxDecoration(
                color: p.accentSoft,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: p.accent.withValues(alpha: 0.45)),
              ),
              child: ExpansionTile(
                initiallyExpanded: true,
                iconColor: p.accentText,
                collapsedIconColor: p.accentText,
                leading: Icon(Icons.smartphone_outlined, color: p.accentText),
                title: Text(
                  'Conductores APP MÓVIL requieren invitación (${plan.requierenInvitacion.length})',
                  style: TextStyle(
                    color: p.accentText,
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                ),
                subtitle: Text(
                  'No se crean cuentas Firebase Auth falsas. Envía sus códigos desde la pestaña Conductores.',
                  style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                ),
                children: plan.requierenInvitacion.map((cand) {
                  return ListTile(
                    dense: true,
                    leading: Text(
                      'F${cand.fila}',
                      style: TextStyle(
                        color: p.accentText,
                        fontWeight: FontWeight.bold,
                        fontSize: 11,
                      ),
                    ),
                    title: Text(
                      '${cand.nombre} · ${cand.rut}',
                      style: TextStyle(color: p.textPrimary, fontSize: 12.5, fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      '${cand.email}${cand.patenteHabitual != null ? ' · Patente ${cand.patenteHabitual}' : ''}',
                      style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                    ),
                  );
                }).toList(),
              ),
            ),
          ],

          // ── Detalle desplegable de errores por fila ──
          if (plan.errors.isNotEmpty) ...[
            const SizedBox(height: 14),
            Container(
              decoration: BoxDecoration(
                color: p.dangerSoft,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: p.dangerText.withValues(alpha: 0.45)),
              ),
              child: ExpansionTile(
                initiallyExpanded: true,
                iconColor: p.dangerText,
                collapsedIconColor: p.dangerText,
                leading: Icon(Icons.warning_amber_rounded, color: p.dangerText),
                title: Text(
                  'Errores de validación detectados (${plan.errors.length}) — omitidos del lote',
                  style: TextStyle(
                    color: p.dangerText,
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                ),
                subtitle: Text(
                  'Los registros válidos restantes pueden importarse con seguridad.',
                  style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                ),
                children: plan.errors.map((err) {
                  return ListTile(
                    dense: true,
                    leading: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                      decoration: BoxDecoration(
                        color: p.dangerText.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '${err.hoja} · F${err.fila}',
                        style: TextStyle(
                          color: p.dangerText,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    title: Text(
                      err.motivo,
                      style: TextStyle(color: p.textPrimary, fontSize: 12),
                    ),
                  );
                }).toList(),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _summaryChip(
    BuildContext context, {
    required IconData icon,
    required String label,
    required String value,
    required Color color,
    required Color bg,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Text(
            '$value ',
            style: TextStyle(color: color, fontWeight: FontWeight.w900, fontSize: 14),
          ),
          Text(
            label,
            style: TextStyle(color: context.palette.textSecondary, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _moduleTile(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required int validCount,
    required int errorCount,
  }) {
    final p = context.palette;
    final Color indicatorColor = errorCount > 0
        ? (validCount > 0 ? p.accentText : p.dangerText)
        : (validCount > 0 ? p.successText : p.textMuted);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: p.bgSurfaceElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.borderSubtle),
      ),
      child: Row(
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(color: indicatorColor, shape: BoxShape.circle),
          ),
          const SizedBox(width: 12),
          Icon(icon, size: 18, color: p.accent),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: p.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                ),
              ],
            ),
          ),
          if (validCount > 0)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: p.successSoft,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '$validCount OK',
                style: TextStyle(color: p.successText, fontSize: 11, fontWeight: FontWeight.bold),
              ),
            ),
          if (errorCount > 0) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: p.dangerSoft,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '$errorCount err',
                style: TextStyle(color: p.dangerText, fontSize: 11, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

