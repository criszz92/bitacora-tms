import 'dart:io';
import '../../../../core/utils/tms_backbone.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../trips/presentation/providers/trip_provider.dart';
import '../../../../core/theme/app_theme.dart';

class DriverProfileScreen extends ConsumerStatefulWidget {
  const DriverProfileScreen({super.key});

  @override
  ConsumerState<DriverProfileScreen> createState() => _DriverProfileScreenState();
}

class _DriverProfileScreenState extends ConsumerState<DriverProfileScreen> {
  String? _localPhotoPath;
  
  @override
  void initState() {
    super.initState();
    _loadLocalProfilePhoto();
  }

  Future<void> _loadLocalProfilePhoto() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final user = ref.read(currentUserProfileProvider).value;
    if (user != null) {
      final savedPath = prefs.getString('driver_photo_${user.uid}');
      if (mounted) {
        setState(() => _localPhotoPath = savedPath);
      }
    }
  }

  // TODO(Fase 3): Migrar audios PTT Base64 y fotos de SharedPreferences a Firebase Storage
  Future<void> _pickProfilePhoto() async {
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.image,
        allowMultiple: false,
      );

      if (result != null && result.files.single.path != null) {
        if (!mounted) return;
        final path = result.files.single.path!;
        final user = ref.read(currentUserProfileProvider).value;
        if (user != null) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('driver_photo_${user.uid}', path);
        }
        if (mounted) {
          setState(() => _localPhotoPath = path);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              backgroundColor: Color(0xFF10B981),
              content: Text('Foto de perfil actualizada correctamente'),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: Colors.redAccent,
            content: Text('Error al seleccionar imagen: $e'),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final userAsync = ref.watch(currentUserProfileProvider);
    final roadMasterAsync = ref.watch(driverRoadMasterBundleProvider);
    final user = userAsync.value;
    final colors = context.heirlogColors;

    return Scaffold(
      backgroundColor: colors.scaffoldBg,
      appBar: AppBar(
        backgroundColor: colors.cardBg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: Text(
          'FICHA DEL CONDUCTOR',
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 14,
            fontWeight: FontWeight.w900,
            letterSpacing: 1.8,
          ),
        ),
        centerTitle: true,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new, color: colors.textSecondary, size: 18),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: SafeArea(
        top: false,
        child: userAsync.hasError && user == null
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.cloud_off_rounded, color: colors.danger, size: 42),
                    const SizedBox(height: 12),
                    Text(
                      'No se pudo cargar tu ficha de conductor.',
                      style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 12),
                    ElevatedButton.icon(
                      onPressed: () => ref.invalidate(currentUserProfileProvider),
                      icon: const Icon(Icons.refresh),
                      label: const Text('Reintentar'),
                    ),
                  ],
                ),
              )
            : user == null
                ? Center(child: CircularProgressIndicator(color: colors.accent))
                : SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(
                      20,
                      16,
                      20,
                      MediaQuery.viewPaddingOf(context).bottom + 24,
                    ),
                    physics: const BouncingScrollPhysics(),
                    child: Column(
                      children: [
                        _buildHeaderAvatar(user),
                        const SizedBox(height: 20),
                        _buildThemeCard(),
                        const SizedBox(height: 16),
                        _buildDocumentAlertsBanner(user),
                        const SizedBox(height: 16),
                        _buildInfoCard(user),
                        const SizedBox(height: 16),
                        _buildRoadMasterScoreCard(user, roadMasterAsync),
                      ],
                    ),
                  ),
      ),
    );
  }

  Widget _buildThemeCard() {
    final colors = context.heirlogColors;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: colors.accentSoft,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(Icons.contrast_rounded, color: colors.accentDeep, size: 18),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'APARIENCIA DE CABINA',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.9,
                      ),
                    ),
                    Text(
                      'Claro para día soleado · Oscuro para noche',
                      style: TextStyle(color: colors.textSecondary, fontSize: 11),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const HeirlogThemeModeSelector(),
        ],
      ),
    );
  }

  // ── 1. AVATAR & IDENTIFICACIÓN ──────────────────────────────────────────────

  Widget _buildHeaderAvatar(UserModel user) {
    final colors = context.heirlogColors;
    ImageProvider? imageProvider;
    if (_localPhotoPath != null && File(_localPhotoPath!).existsSync()) {
      imageProvider = FileImage(File(_localPhotoPath!));
    } else if (user.fotoPerfilUrl != null && user.fotoPerfilUrl!.isNotEmpty) {
      imageProvider = NetworkImage(user.fotoPerfilUrl!);
    }

    return Column(
      children: [
        Stack(
          alignment: Alignment.bottomRight,
          children: [
            Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  colors: [colors.accent, colors.accentDeep, colors.surfaceElevated],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                boxShadow: [
                  BoxShadow(
                    color: colors.accent.withValues(alpha: 0.25),
                    blurRadius: 16,
                    spreadRadius: 1,
                  ),
                ],
              ),
              child: CircleAvatar(
                radius: 54,
                backgroundColor: colors.cardBg,
                backgroundImage: imageProvider,
                child: imageProvider == null
                    ? Icon(Icons.person, size: 58, color: colors.textMuted)
                    : null,
              ),
            ),
            GestureDetector(
              onTap: _pickProfilePhoto,
              child: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: colors.accent,
                  shape: BoxShape.circle,
                  border: Border.all(color: colors.scaffoldBg, width: 2),
                ),
                child: Icon(Icons.camera_alt, color: colors.onAccent, size: 16),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Text(
          user.nombre.toUpperCase(),
          textAlign: TextAlign.center,
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 18,
            fontWeight: FontWeight.w900,
            letterSpacing: 1.1,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          user.rut ?? 'RUT No Registrado',
          style: TextStyle(
            color: colors.textSecondary,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: colors.surfaceElevated,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: colors.border),
          ),
          child: Text(
            'EMPRESA: ${user.idEmpresa.toUpperCase()}',
            style: TextStyle(
              color: colors.textMuted,
              fontSize: 10,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.2,
            ),
          ),
        ),
      ],
    );
  }

  // ── 2. ALERTAS PREVENTIVAS DE DOCUMENTACIÓN ─────────────────────────────────

  Widget _buildDocumentAlertsBanner(UserModel user) {
    final colors = context.heirlogColors;
    final licAlert = _evaluateDocDate(user.fechaVencimientoLicencia, 'Licencia de Conducir', colors);
    final ciAlert = _evaluateDocDate(user.fechaVencimientoCedula, 'Cédula de Identidad', colors);

    final alerts = [licAlert, ciAlert].where((a) => a != null).cast<_DocStatus>().toList();

    if (alerts.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: colors.successSoft,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: colors.success.withValues(alpha: 0.4)),
        ),
        child: Row(
          children: [
            Icon(Icons.verified_user_outlined, color: colors.success, size: 18),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Documentación legal al día y verificada.',
                style: TextStyle(color: colors.success, fontSize: 11.5, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      children: alerts.map((alert) {
        return Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: alert.color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: alert.color.withValues(alpha: 0.45)),
          ),
          child: Row(
            children: [
              Icon(alert.icon, color: alert.color, size: 20),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      alert.title.toUpperCase(),
                      style: TextStyle(
                        color: alert.color,
                        fontSize: 11,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      alert.message,
                      style: TextStyle(color: colors.textSecondary, fontSize: 11),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      }).toList(),
    );
  }

  _DocStatus? _evaluateDocDate(DateTime? date, String docName, HeirlogColors colors) {
    if (date == null) return null;
    final now = DateTime.now();
    final diff = date.difference(now).inDays;
    final formatted = DateFormat('dd/MM/yyyy').format(date);

    if (diff < 0) {
      return _DocStatus(
        title: '$docName Vencida',
        message: 'Expiró el $formatted. Notifica de urgencia a administración.',
        color: colors.danger,
        icon: Icons.dangerous_outlined,
      );
    } else if (diff <= 30) {
      return _DocStatus(
        title: 'Atención: $docName por vencer',
        message: 'Vence en $diff días ($formatted). Gestiona la renovación preventiva.',
        color: colors.warning,
        icon: Icons.warning_amber_rounded,
      );
    }
    return null;
  }

  // ── 3. DATOS DE OPERACIÓN (TARJETA ESPACIOSA Y CLARA) ───────────────────────────

  Widget _buildInfoCard(UserModel user) {
    final colors = context.heirlogColors;
    final licText = (user.licencias != null && user.licencias!.isNotEmpty)
        ? user.licencias!.join(', ')
        : 'No Registrada';

    final fLic = user.fechaVencimientoLicencia != null
        ? DateFormat('dd/MM/yyyy').format(user.fechaVencimientoLicencia!)
        : 'Sin fecha asignada';

    final fCI = user.fechaVencimientoCedula != null
        ? DateFormat('dd/MM/yyyy').format(user.fechaVencimientoCedula!)
        : 'Sin fecha asignada';

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colors.cardBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: colors.accentSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.badge_outlined, color: colors.accentDeep, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'DATOS DE HABILITACIÓN',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 13,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.0,
                      ),
                    ),
                    Text(
                      'Registro oficial del conductor',
                      style: TextStyle(color: colors.textSecondary, fontSize: 11),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: colors.surfaceElevated,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: colors.border),
                ),
                child: Text(
                  'OFICIAL',
                  style: TextStyle(color: colors.textMuted, fontSize: 9, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          _infoRow('Clase de Licencia', licText, Icons.drive_eta_outlined, colors.accent),
          Divider(color: colors.border, height: 24),
          _infoRow('Vencimiento Licencia', fLic, Icons.calendar_month_outlined, colors.info),
          Divider(color: colors.border, height: 24),
          _infoRow('Vencimiento Cédula', fCI, Icons.credit_card_outlined, colors.manualBadge),
          Divider(color: colors.border, height: 24),
          _infoRow('Tracto Habitual', user.patenteAsignada ?? 'Por asignar', Icons.local_shipping_outlined, colors.warning),
          Divider(color: colors.border, height: 24),
          _infoRow('Tipo de Contrato', user.tipoContrato ?? 'Indefinido', Icons.description_outlined, colors.success),
        ],
      ),
    );
  }

  Widget _infoRow(String label, String value, IconData icon, Color iconColor) {
    final colors = context.heirlogColors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: iconColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, size: 18, color: iconColor),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              label,
              style: TextStyle(color: colors.textSecondary, fontSize: 13, fontWeight: FontWeight.w500),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.bold,
                letterSpacing: 0.2,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  // ── 4. ROAD MASTER SCORE (AMPLIO Y LEGIBLE) ───────────────────────────────

  Widget _buildRoadMasterScoreCard(UserModel user, AsyncValue<DriverRoadMasterBundle> bundleAsync) {
    final colors = context.heirlogColors;
    if (bundleAsync.isLoading && !bundleAsync.hasValue) {
      return Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: colors.cardBg,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: colors.border),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: colors.accent),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Calculando historial operacional del mes...',
                style: TextStyle(color: colors.textSecondary, fontSize: 12),
              ),
            ),
          ],
        ),
      );
    }

    if (bundleAsync.hasError && !bundleAsync.hasValue) {
      return Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: colors.cardBg,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: colors.danger.withValues(alpha: 0.4)),
        ),
        child: Row(
          children: [
            Icon(Icons.cloud_off_rounded, color: colors.danger, size: 22),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'No se pudo cargar tu Road Master Score.',
                style: TextStyle(color: colors.textSecondary, fontSize: 12),
              ),
            ),
            TextButton(
              onPressed: () => ref.invalidate(driverRoadMasterBundleProvider),
              child: const Text('Reintentar'),
            ),
          ],
        ),
      );
    }

    final bundle = bundleAsync.value ??
        const DriverRoadMasterBundle(
          trips: [],
          shifts: [],
          fuelExpenses: [],
          vehicles: [],
          incidencias: [],
        );
    final now = DateTime.now();
    final periodoInicio = DateTime(now.year, now.month, 1);
    final periodoFin = DateTime(now.year, now.month + 1, 0, 23, 59, 59);

    bool inPeriod(DateTime dt) => !dt.isBefore(periodoInicio) && !dt.isAfter(periodoFin);
    final finishedPeriodTrips = bundle.trips
        .where((t) =>
            t.idChofer == user.uid &&
            t.isRealizadoOperativo &&
            inPeriod(t.startDate))
        .toList();

    if (finishedPeriodTrips.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: colors.cardBg,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: colors.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 10,
              runSpacing: 8,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: colors.surfaceElevated,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        Icons.workspace_premium_outlined,
                        color: colors.textMuted,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'ROAD MASTER SCORE',
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1.0,
                          ),
                        ),
                        Text(
                          'Desempeño y cuidado operacional',
                          style: TextStyle(color: colors.textSecondary, fontSize: 11),
                        ),
                      ],
                    ),
                  ],
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: colors.surfaceElevated,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: colors.border),
                  ),
                  child: Text(
                    'Sin historial suficiente',
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontWeight: FontWeight.w700,
                      fontSize: 11,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colors.surfaceElevated,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: colors.border),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline_rounded, color: colors.textMuted, size: 18),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Aún no registras viajes operativos finalizados este mes. Tu puntaje Road Master aparecerá automáticamente al completar tu primer viaje del período.',
                      style: TextStyle(color: colors.textSecondary, fontSize: 12, height: 1.4),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final int totalScore = TmsBackbone.calculateRoadMasterScore(
      idChofer: user.uid,
      periodoInicio: periodoInicio,
      periodoFin: periodoFin,
      trips: bundle.trips,
      shifts: bundle.shifts,
      fuelExpenses: bundle.fuelExpenses,
      vehicles: bundle.vehicles,
      incidencias: bundle.incidencias,
    );
    final periodInc = bundle.incidencias
        .where((i) => i.idChofer == user.uid && inPeriod(i.fecha))
        .where((i) {
          final t = i.tipo.toLowerCase();
          return t.contains('mec') || t.contains('neum') || t.contains('prevent');
        })
        .length;
    final periodFullTanks = bundle.fuelExpenses
        .where((e) => e.idChofer == user.uid && e.isFullTank && (e.rendimientoTramo ?? 0) > 0 && inPeriod(e.date))
        .toList();
    final lowEffTanks = periodFullTanks.where((e) {
      final v = bundle.vehicles.where((veh) => TmsBackbone.matchesVehicle(e.vehicleId, veh)).firstOrNull;
      return v != null && v.rendimientoKmPorLitro > 0 && e.rendimientoTramo! < (0.85 * v.rendimientoKmPorLitro);
    }).length;
    final closedShifts = bundle.shifts
        .where((s) => s.idChofer == user.uid && s.status == 'Cerrada' && inPeriod(s.startTime))
        .toList();
    final badOdoShifts = closedShifts.where((s) => (s.odometerVariationPercent ?? 0.0).abs() > 10.0).length;
    final unregKmShifts = closedShifts
        .where((s) => (s.unregisteredKm ?? 0.0) > 50.0 && (s.unregisteredReason == null || s.unregisteredReason!.trim().isEmpty))
        .length;

    final int hitosScore = (40 - (periodInc * 5) + (finishedPeriodTrips.length >= 15 ? 5 : 0)).clamp(0, 40);
    final int combustibleScore = (30 - (lowEffTanks * 3)).clamp(0, 30);
    final int jornadaScore = (30 - (badOdoShifts * 4) - (unregKmShifts * 2)).clamp(0, 30);

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colors.cardBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colors.accent.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            runSpacing: 8,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: colors.accentSoft,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.workspace_premium_rounded, color: colors.accentDeep, size: 22),
                  ),
                  const SizedBox(width: 10),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'ROAD MASTER SCORE',
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.0,
                        ),
                      ),
                      Text(
                        'Desempeño y cuidado operacional',
                        style: TextStyle(color: colors.textSecondary, fontSize: 11),
                      ),
                    ],
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: colors.accentSoft,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: colors.accent),
                ),
                child: Text(
                  '$totalScore / 100 PTS',
                  style: TextStyle(
                    color: colors.accentDeep,
                    fontWeight: FontWeight.w900,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            'Calificación de consistencia y cuidado operacional en ruta basada en tus registros.',
            style: TextStyle(color: colors.textSecondary, fontSize: 12, height: 1.4),
          ),
          const SizedBox(height: 18),
          _scoreBar('Cumplimiento de Hitos en Ruta', hitosScore, 40, colors.success),
          const SizedBox(height: 16),
          _scoreBar('Calibración de Combustible (Km/L)', combustibleScore, 30, colors.accent),
          const SizedBox(height: 16),
          _scoreBar('Conciliación Odómetro de Jornada', jornadaScore, 30, colors.info),
        ],
      ),
    );
  }

  Widget _scoreBar(String label, int current, int max, Color barColor) {
    final colors = context.heirlogColors;
    final percent = (current / max).clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(color: colors.textPrimary, fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: barColor.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                '$current / $max pts',
                style: TextStyle(color: barColor, fontSize: 11, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: percent,
            minHeight: 8,
            backgroundColor: colors.border,
            valueColor: AlwaysStoppedAnimation<Color>(barColor),
          ),
        ),
      ],
    );
  }
}

class _DocStatus {
  final String title;
  final String message;
  final Color color;
  final IconData icon;

  _DocStatus({
    required this.title,
    required this.message,
    required this.color,
    required this.icon,
  });
}

