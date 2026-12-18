import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ota_update/ota_update.dart';
import '../services/app_update_service.dart';
import '../theme/app_theme.dart';
import '../utils/app_logger.dart';

/// Modal interactivo que muestra las novedades y la barra de descarga del APK
class AppUpdateDialog extends StatefulWidget {
  final AppUpdateInfo updateInfo;

  const AppUpdateDialog({super.key, required this.updateInfo});

  static Future<void> show(BuildContext context, AppUpdateInfo info) {
    return showDialog(
      context: context,
      barrierDismissible: !info.mandatory,
      builder: (ctx) => PopScope(
        canPop: !info.mandatory,
        child: AppUpdateDialog(updateInfo: info),
      ),
    );
  }

  @override
  State<AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends State<AppUpdateDialog> {
  StreamSubscription<UpdateProgress>? _otaSubscription;
  bool _isDownloading = false;
  double _progressValue = 0.0;
  String _statusText = 'Listo para actualizar';
  String? _errorMessage;

  @override
  void dispose() {
    _otaSubscription?.cancel();
    _otaSubscription = null;
    super.dispose();
  }

  void _startUpdate() {
    _otaSubscription?.cancel();
    setState(() {
      _isDownloading = true;
      _errorMessage = null;
      _statusText = 'Conectando con el servidor de descargas...';
    });

    _otaSubscription = AppUpdateService.executeOtaUpdate(widget.updateInfo.apkUrl).listen(
      (event) {
        if (!mounted) return;
        AppLogger.d('[OTA] Event status: ${event.status}, progress: ${event.progress}');
        switch (event.status) {
          case OtaStatus.DOWNLOADING:
            final pct = double.tryParse(event.progress) ?? 0.0;
            setState(() {
              _progressValue = (pct / 100.0).clamp(0.01, 1.0);
              _statusText = 'Descargando paquete oficial: ${pct.toStringAsFixed(0)}%';
            });
            break;
          case OtaStatus.INSTALLING:
            setState(() {
              _progressValue = 1.0;
              _statusText = '📦 Verificando paquete e iniciando instalador Android...';
            });
            break;
          case OtaStatus.INSTALLATION_DONE:
            setState(() {
              _progressValue = 1.0;
              _statusText = '✅ Actualización completada con éxito.';
            });
            break;
          case OtaStatus.ALREADY_RUNNING_ERROR:
            setState(() {
              _errorMessage = 'Ya hay una descarga en curso en tu dispositivo.';
              _isDownloading = false;
            });
            break;
          case OtaStatus.PERMISSION_NOT_GRANTED_ERROR:
            setState(() {
              _errorMessage = 'Permiso para instalar aplicaciones desconocido denegado en Ajustes de Android.';
              _isDownloading = false;
            });
            break;
          case OtaStatus.CANCELED:
            setState(() {
              _statusText = 'Actualización pausada.';
              _isDownloading = false;
            });
            break;
          case OtaStatus.INTERNAL_ERROR:
          case OtaStatus.DOWNLOAD_ERROR:
          case OtaStatus.CHECKSUM_ERROR:
          case OtaStatus.INSTALLATION_ERROR:
            setState(() {
              _errorMessage = 'Hubo una interrupción en la descarga (${event.status.name}). Pulsa "Reintentar Descarga".';
              _isDownloading = false;
            });
            break;
        }
      },
      onError: (err) {
        if (!mounted) return;
        setState(() {
          _errorMessage = 'Error de conexión al descargar la actualización.';
          _isDownloading = false;
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final isMandatory = widget.updateInfo.mandatory;
    final isDark = AppTheme.isDark(context);
    final palette = context.palette;
    final accentColor = isMandatory ? palette.dangerText : palette.accent;

    return AlertDialog(
      backgroundColor: isDark ? const Color(0xFF161B22) : palette.bgSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: palette.borderSubtle),
      ),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: accentColor.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              isMandatory ? Icons.warning_rounded : Icons.system_update_rounded,
              color: accentColor,
              size: 24,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isMandatory ? 'Actualización Crítica' : '¡Nueva Versión Disponible!',
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  'Versión ${widget.updateInfo.latestVersionName} (Build ${widget.updateInfo.latestBuildNumber})',
                  style: TextStyle(
                    color: isMandatory ? palette.dangerText : palette.infoText,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (isMandatory) ...[
                Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: palette.dangerSoft,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: palette.dangerText.withValues(alpha: 0.4)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline, color: palette.dangerText, size: 16),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Esta actualización contiene cambios obligatorios en cálculos o seguridad de ruta.',
                          style: TextStyle(
                            color: palette.dangerText,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              Text(
                'NOVEDADES & MEJORAS:',
                style: TextStyle(
                  color: palette.textMuted,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: palette.bgSurfaceElevated,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: palette.borderSubtle),
                ),
                child: Text(
                  widget.updateInfo.releaseNotes,
                  style: TextStyle(color: palette.textSecondary, fontSize: 12, height: 1.4),
                ),
              ),
              const SizedBox(height: 16),
              if (_isDownloading) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: _progressValue > 0 ? _progressValue : null,
                    backgroundColor: palette.borderSubtle,
                    color: palette.accent,
                    minHeight: 10,
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: palette.bgSurfaceElevated,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: palette.borderSubtle),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          _statusText,
                          style: TextStyle(color: palette.textSecondary, fontSize: 11),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (_progressValue > 0)
                        Text(
                          '${(_progressValue * 100).toInt()}%',
                          style: TextStyle(
                            color: palette.accentText,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                            fontFamily: 'monospace',
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              if (_errorMessage != null) ...[
                const SizedBox(height: 8),
                Text(
                  _errorMessage!,
                  style: TextStyle(color: palette.dangerText, fontSize: 11),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (!isMandatory && !_isDownloading)
          TextButton(
            onPressed: () async {
              await AppUpdateService.postponeUpdate(widget.updateInfo.latestBuildNumber);
              if (context.mounted) Navigator.of(context).pop();
            },
            child: Text('Más Tarde', style: TextStyle(color: palette.textSecondary)),
          ),
        ElevatedButton.icon(
          onPressed: _isDownloading ? null : _startUpdate,
          style: ElevatedButton.styleFrom(
            backgroundColor: palette.accent,
            foregroundColor: isDark ? Colors.black : Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          ),
          icon: _isDownloading
              ? SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    color: isDark ? Colors.black : Colors.white,
                    strokeWidth: 2,
                  ),
                )
              : const Icon(Icons.download, size: 18),
          label: Text(
            _isDownloading
                ? 'Descargando...'
                : (_errorMessage != null ? 'Reintentar Descarga' : 'Actualizar Ahora'),
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
          ),
        ),
      ],
    );
  }
}
