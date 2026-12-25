import 'package:intl/intl.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../data/repositories/admin_repository.dart';
import '../providers/admin_provider.dart';
import '../../../auth/domain/models/invitation_model.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../domain/models/company_config_model.dart';
import '../../domain/services/fleet_quota_service.dart';
import '../../domain/services/viatico_automation_service.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/core/utils/number_utils.dart';
import 'package:bitacora/core/utils/rut_validator.dart';
import 'commission_rule_banner.dart';

class ConductoresView extends ConsumerStatefulWidget {
  const ConductoresView({super.key});

  @override
  ConsumerState<ConductoresView> createState() => _ConductoresViewState();
}

class _ConductoresViewState extends ConsumerState<ConductoresView> {
  bool _isListView = false;
  UserModel? _selectedChofer;
  bool _isGeneratingCode = false;
  String? _lastGeneratedCode;
  final Set<String> _togglingAdminUids = <String>{};

  @override
  Widget build(BuildContext context) {
    final choferesAsync = ref.watch(choferesProvider);
    final configAsync = ref.watch(companyConfigProvider);
    final vehiclesAsync = ref.watch(adminVehiclesProvider);
    final tractocamiones = (vehiclesAsync.value ?? const <VehicleModel>[])
        .where((v) => v.isTractocamion)
        .toList();
    final isMobile = MediaQuery.of(context).size.width < 900;

    return Padding(
      padding: EdgeInsets.all(isMobile ? 16 : 24),
      child: isMobile 
        ? _buildMobileLayout(choferesAsync, configAsync, tractocamiones)
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── LISTA DE CONDUCTORES ──────────────────────────────────────────
              Expanded(
                flex: 4,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildHeader(isMobile),
                    SizedBox(height: 24),
                    _buildToggleAndConfig(configAsync, isMobile),
                    _buildAdminDualDriverSection(),
                    _buildPendingInvitationsSection(),
                    SizedBox(height: 20),
                    Expanded(
                      child: choferesAsync.when(
                        loading: () => Center(child: CircularProgressIndicator(color: context.palette.textPrimary)),
                        error: (e, s) => Text('Error: $e'),
                        data: (choferes) => choferes.isEmpty
                          ? _buildEmptyDriversState(configAsync.value, tractocamiones)
                          : (_isListView
                              ? _buildListView(choferes)
                              : _buildGridView(choferes, isMobile)),
                      ),
                    ),
                  ],
                ),
              ),
              
              // ── PANEL DE EDICIÓN (DETALLE) ────────────────────────────────────
              if (_selectedChofer != null) ...[
                const SizedBox(width: 40),
                Expanded(
                  flex: 3,
                  child: _buildEditPanel(_selectedChofer!, configAsync.value, tractocamiones),
                ),
              ],
            ],
          ),
    );
  }

  Widget _buildMobileLayout(
    AsyncValue<List<UserModel>> choferesAsync,
    AsyncValue<CompanyConfigModel?> configAsync,
    List<VehicleModel> tractocamiones,
  ) {
    if (_selectedChofer != null) {
      return _buildEditPanel(_selectedChofer!, configAsync.value, tractocamiones);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildHeader(true),
        SizedBox(height: 20),
        _buildToggleAndConfig(configAsync, true),
        _buildAdminDualDriverSection(),
        _buildPendingInvitationsSection(),
        SizedBox(height: 16),
        Expanded(
          child: choferesAsync.when(
            loading: () => Center(child: CircularProgressIndicator(color: context.palette.textPrimary)),
            error: (e, s) => Text('Error: $e'),
            data: (choferes) => choferes.isEmpty
              ? _buildEmptyDriversState(configAsync.value, tractocamiones)
              : (_isListView
                  ? _buildListView(choferes)
                  : _buildGridView(choferes, true)),
          ),
        ),
      ],
    );
  }

  Widget _buildHeader(bool isMobile) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(isMobile ? 'Conductores' : 'Gestión de Conductores',
            style: TextStyle(fontSize: isMobile ? 22 : 28, fontWeight: FontWeight.bold, color: context.palette.textPrimary)),
        const SizedBox(height: 4),
        const Text('Administra perfiles, licencias y pagos.',
            style: TextStyle(color: Colors.grey, fontSize: 13)),
        _buildDriverQuotaBanner(),
        if (_lastGeneratedCode != null) _buildCodeBanner(),
      ],
    );
  }

  Widget _buildDriverQuotaBanner() {
    final company = ref.watch(currentCompanyProvider).value;
    final maxChoferes = company?.effectiveMaxChoferes;
    if (maxChoferes == null) return const SizedBox.shrink();

    final choferes = ref.watch(choferesProvider).value ?? const <UserModel>[];
    final invitations = InvitationModel.filterForDriverManagement(
      ref.watch(companyInvitationsProvider).value ?? const <InvitationModel>[],
    );
    final activeDrivers = choferes.where((c) => c.isOperationalDriver).length;
    final pendingInvites =
        invitations.where((i) => i.isChoferInvitation && i.isValidForRedemption()).length;
    final used = activeDrivers + pendingInvites;
    final atLimit = used >= maxChoferes;
    final color = atLimit ? context.palette.dangerText : context.palette.infoText;
    final bg = atLimit ? context.palette.dangerSoft : context.palette.infoSoft;

    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(atLimit ? Icons.lock_outline : Icons.group_outlined, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              atLimit
                  ? 'Cupo de conductores completo: $activeDrivers activos'
                      '${pendingInvites > 0 ? ' + $pendingInvites invitaciones' : ''} / $maxChoferes permitidos.'
                  : 'Cupo de conductores: $activeDrivers activos'
                      '${pendingInvites > 0 ? ' + $pendingInvites invitaciones' : ''} / $maxChoferes permitidos.',
              style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCodeBanner() {
    return Container(
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.green.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.green.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          const Icon(Icons.qr_code, color: Colors.green),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(
                  'Código de invitación: $_lastGeneratedCode',
                  style: TextStyle(
                    color: context.palette.textPrimary,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 2),
                const Text(
                  'Válido por 48 horas · Uso único',
                  style: TextStyle(color: Colors.grey, fontSize: 11),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Copiar código',
            icon: const Icon(Icons.copy_rounded, size: 18, color: Colors.green),
            onPressed: () {
              final code = _lastGeneratedCode;
              if (code == null) return;
              Clipboard.setData(ClipboardData(text: code));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Código copiado al portapapeles')),
              );
            },
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 16, color: Colors.grey),
            onPressed: () => setState(() => _lastGeneratedCode = null),
          ),
        ],
      ),
    );
  }

  /// Panel de Perfil Dual Seguro (Bloque 4F): permite habilitar/deshabilitar cuentas
  /// `ADMIN`/`SUPER_ADMIN` del tenant como conductores operativos respetando jerarquía y cupo.
  /// Sirve desde `companyAdminsProvider` (misma lectura `.get()` de `AdminSessionStore`, 0 lecturas extra).
  Widget _buildAdminDualDriverSection() {
    final admins = (ref.watch(companyAdminsProvider).value ?? const <UserModel>[])
        .where((a) => a.isActiveAccount)
        .toList();
    if (admins.isEmpty) return const SizedBox.shrink();

    final currentUser = ref.watch(currentUserProfileProvider).value;
    final company = ref.watch(currentCompanyProvider).value;
    final choferes = ref.watch(choferesProvider).value ?? const <UserModel>[];
    final invitations = InvitationModel.filterForDriverManagement(
      ref.watch(companyInvitationsProvider).value ?? const <InvitationModel>[],
    );
    final maxChoferes = company?.effectiveMaxChoferes;
    final activeDrivers = choferes.where((c) => c.isOperationalDriver).length;
    final pendingInvites =
        invitations.where((i) => i.isChoferInvitation && i.isValidForRedemption()).length;
    final quotaUsed = activeDrivers + pendingInvites;

    return Container(
      key: const Key('admin_dual_driver_panel'),
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.palette.bgSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: context.palette.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.admin_panel_settings_outlined, size: 16, color: context.palette.accentText),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Administradores en Modo Conductor (Perfil Dual)',
                  style: TextStyle(
                    color: context.palette.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Habilitar un administrador como conductor consume 1 cupo operativo sin modificar su rol ni privilegios.',
            style: TextStyle(color: context.palette.textSecondary, fontSize: 11),
          ),
          const SizedBox(height: 8),
          ...admins.map((adm) {
            final isBusy = _togglingAdminUids.contains(adm.uid);
            final canManageTarget =
                currentUser != null &&
                currentUser.isAdminRole &&
                (!adm.isSuperAdmin || currentUser.isSuperAdmin);
            final quotaFullForNew =
                !adm.esConductorActivo && maxChoferes != null && quotaUsed >= maxChoferes;
            final canToggle = !isBusy && canManageTarget && !quotaFullForNew;

            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              adm.nombre,
                              style: TextStyle(
                                color: context.palette.textPrimary,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            _roleTypeBadge(adm, badgeKey: Key('admin_panel_role_badge_${adm.uid}')),
                          ],
                        ),
                        if (!canManageTarget)
                          Text(
                            'Bloqueado: solo un SUPER_ADMIN puede gestionar este perfil.',
                            style: TextStyle(color: context.palette.textMuted, fontSize: 10.5),
                          )
                        else if (quotaFullForNew)
                          Text(
                            'Cupo de conductores lleno ($quotaUsed/$maxChoferes).',
                            style: TextStyle(color: context.palette.dangerText, fontSize: 10.5),
                          ),
                      ],
                    ),
                  ),
                  if (isBusy)
                    const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else
                    Switch(
                      key: Key('toggle_admin_driver_${adm.uid}'),
                      value: adm.esConductorActivo,
                      activeThumbColor: context.palette.accent,
                      onChanged: canToggle
                          ? (nextVal) => _toggleAdminAsDriver(adm, nextVal)
                          : null,
                    ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Future<void> _toggleAdminAsDriver(UserModel targetAdmin, bool enable) async {
    final actor = ref.read(currentUserProfileProvider).value;
    if (actor == null || !actor.isAdminRole) return;
    setState(() => _togglingAdminUids.add(targetAdmin.uid));
    try {
      final updated = await ref.read(adminRepositoryProvider).setAdminOperationalDriverStatus(
            idEmpresa: targetAdmin.idEmpresa,
            targetUid: targetAdmin.uid,
            enable: enable,
            actor: actor,
          );
      if (!mounted) return;
      setState(() {
        if (!enable && _selectedChofer?.uid == targetAdmin.uid) {
          _selectedChofer = null;
        } else if (enable && _selectedChofer?.uid == targetAdmin.uid) {
          _selectedChofer = updated;
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            enable
                ? '${targetAdmin.nombre} habilitado como ${updated.operationalRoleBadgeLabel} (1 cupo asignado).'
                : '${targetAdmin.nombre} deshabilitado como conductor (cupo liberado; cuenta admin intacta).',
          ),
          backgroundColor: const Color(0xFF059669),
        ),
      );
    } on FleetQuotaExceededException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message), backgroundColor: Colors.red),
        );
      }
    } on SubscriptionReadOnlyException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message), backgroundColor: Colors.red),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('No se pudo actualizar modo conductor: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _togglingAdminUids.remove(targetAdmin.uid));
      }
    }
  }

  Widget _buildPendingInvitationsSection() {
    final invitationsAsync = ref.watch(companyInvitationsProvider);
    final pending = InvitationModel.filterForDriverManagement(
      invitationsAsync.value ?? const <InvitationModel>[],
    ).where((inv) => inv.isChoferInvitation && inv.isValidForRedemption()).toList();
    if (pending.isEmpty) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.palette.bgSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: context.palette.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.vpn_key_outlined, size: 15, color: Colors.amber),
              const SizedBox(width: 8),
              Text(
                'Invitaciones pendientes (${pending.length})',
                style: TextStyle(
                  color: context.palette.textPrimary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 130),
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: pending.length,
              separatorBuilder: (_, _) => Divider(
                height: 1,
                color: context.palette.borderSubtle,
              ),
              itemBuilder: (context, index) {
                final inv = pending[index];
                final expText = inv.expiresAt != null
                    ? 'Vence ${DateFormat('dd/MM HH:mm').format(inv.expiresAt!)}'
                    : 'Sin vencimiento (legacy)';
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SelectableText(
                              inv.codigo,
                              style: TextStyle(
                                color: context.palette.textPrimary,
                                fontWeight: FontWeight.w700,
                                fontSize: 12.5,
                                letterSpacing: 0.8,
                              ),
                            ),
                            Text(
                              expText,
                              style: const TextStyle(color: Colors.grey, fontSize: 11),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Copiar código',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.copy_rounded, size: 16, color: Colors.grey),
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: inv.codigo));
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Código copiado')),
                          );
                        },
                      ),
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.redAccent,
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () => _revocarCodigo(inv),
                        icon: const Icon(Icons.block, size: 15),
                        label: const Text('Revocar', style: TextStyle(fontSize: 12)),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToggleAndConfig(AsyncValue<CompanyConfigModel?> configAsync, bool isMobile) {
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        // Toggle Vista
        Container(
          decoration: BoxDecoration(
            color: context.palette.bgSurface,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _viewToggleButton(Icons.grid_view, !_isListView, () => setState(() => _isListView = false)),
              _viewToggleButton(Icons.list, _isListView, () => setState(() => _isListView = true)),
            ],
          ),
        ),
        
        // Botón Alta Directa Chofer Pasivo (Solo Web — ARQ-008)
        ElevatedButton.icon(
          onPressed: () => _showCreatePassiveDriverDialog(
            configAsync.value,
            (ref.read(adminVehiclesProvider).value ?? const <VehicleModel>[])
                .where((v) => v.isTractocamion)
                .toList(),
          ),
          icon: const Icon(Icons.desktop_windows_outlined, size: 17),
          label: const Text('Nuevo Conductor (Solo Web)', style: TextStyle(fontWeight: FontWeight.w700)),
          style: ElevatedButton.styleFrom(
            backgroundColor: context.palette.accent,
            foregroundColor: Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF090A0D)
                : Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),

        // Botón Generar Código (APK Móvil)
        TextButton.icon(
          onPressed: _isGeneratingCode ? null : _generarCodigo,
          icon: _isGeneratingCode 
            ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.person_add_alt_1_outlined, size: 18),
          label: const Text('Invitar (App Móvil)'),
          style: TextButton.styleFrom(foregroundColor: context.palette.textSecondary),
        ),
      ],
    );
  }

  Widget _viewToggleButton(IconData icon, bool active, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: active ? context.palette.borderSubtle : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, color: active ? Colors.white : Colors.grey, size: 18),
      ),
    );
  }

  // ── ESTADO VACÍO (ARQ-018) ────────────────────────────────────────────────

  Widget _buildEmptyDriversState(
    CompanyConfigModel? config,
    List<VehicleModel> tractocamiones,
  ) {
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 460),
        padding: const EdgeInsets.all(28),
        decoration: BoxDecoration(
          color: context.palette.bgSurface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: context.palette.borderSubtle),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.badge_outlined, size: 42, color: context.palette.accent),
            const SizedBox(height: 14),
            Text(
              'Aún no tienes conductores registrados',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: context.palette.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Puedes crear un conductor Solo Web en segundos para despachar desde oficina, o generar un código de invitación para la app móvil.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: context.palette.textSecondary,
                fontSize: 12.5,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 18),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              children: [
                ElevatedButton.icon(
                  onPressed: () => _showCreatePassiveDriverDialog(config, tractocamiones),
                  icon: const Icon(Icons.desktop_windows_outlined, size: 17),
                  label: const Text('Crear Conductor (Solo Web)'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: context.palette.accent,
                    foregroundColor: Colors.black,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _isGeneratingCode ? null : _generarCodigo,
                  icon: const Icon(Icons.vpn_key_outlined, size: 17),
                  label: const Text('Generar Invitación App'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ── VISTAS DE LISTA Y GRILLA ──────────────────────────────────────────────

  Widget _buildGridView(List<UserModel> choferes, bool isMobile) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final availWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.of(context).size.width;
        int columns = 2;
        double ratio = 2.6;

        if (availWidth < 560) {
          columns = 1;
          ratio = 3.2;
        } else if (availWidth < 1020) {
          columns = 2;
          ratio = 2.4;
        } else {
          columns = 3;
          ratio = 2.8;
        }

        return GridView.builder(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            childAspectRatio: ratio,
            crossAxisSpacing: 16,
            mainAxisSpacing: 16,
          ),
          itemCount: choferes.length,
          itemBuilder: (context, index) => _choferCard(choferes[index], isMobile),
        );
      },
    );
  }

  Widget _buildListView(List<UserModel> choferes) {
    return Container(
      decoration: BoxDecoration(
        color: context.palette.bgSurface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: ListView.separated(
        itemCount: choferes.length,
        separatorBuilder: (_, index) => Divider(color: context.palette.borderSubtle, height: 1),
        itemBuilder: (context, index) => _choferListTile(choferes[index]),
      ),
    );
  }

  Widget _choferCard(UserModel c, bool isMobile) {
    final isSelected = _selectedChofer?.uid == c.uid;
    return InkWell(
      onTap: () => setState(() => _selectedChofer = c),
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: EdgeInsets.all(isMobile ? 12 : 16),
        decoration: BoxDecoration(
          color: context.palette.bgSurface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: isSelected ? Colors.white : context.palette.borderSubtle, width: isSelected ? 2 : 1),
        ),
        child: Row(
          children: [
            CircleAvatar(
              radius: isMobile ? 18 : 22,
              backgroundColor: context.palette.borderSubtle.withValues(alpha: 0.45),
              child: Icon(Icons.person, color: context.palette.textPrimary, size: isMobile ? 18 : 22),
            ),
            SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(c.nombre, 
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: isMobile ? 13 : 14)),
                  Text(c.rut ?? 'Sin RUT', style: const TextStyle(color: Colors.grey, fontSize: 11)),
                  const SizedBox(height: 2),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      _roleTypeBadge(c),
                      _modeBadge(c),
                      if (!c.activo) _inactiveBadge(),
                      if (c.estadoLaboral != 'activo') _absenceBadge(c),
                      if (c.patenteAsignada != null && c.patenteAsignada!.trim().isNotEmpty)
                        _unitBadge(c.patenteAsignada!.trim()),
                      ...(c.licencias ?? []).take(2).map((l) => _licenseBadge(l)),
                      if (c.fechaVencimientoLicencia != null) _docExpiryIndicator(c.fechaVencimientoLicencia, 'Lic'),
                      if (c.fechaVencimientoCedula != null) _docExpiryIndicator(c.fechaVencimientoCedula, 'CI'),
                    ],
                  ),
                ],
              ),
            ),
            IconButton(
              icon: const Icon(Icons.analytics_outlined, color: Colors.blueAccent, size: 20),
              tooltip: 'Ver Resumen Mensual',
              onPressed: () => context.push('/monthly-summary?userId=${c.uid}'),
            ),
            Icon(Icons.chevron_right, color: context.palette.textMuted, size: 16),
          ],
        ),
      ),
    );
  }

  Widget _choferListTile(UserModel c) {
    final isSelected = _selectedChofer?.uid == c.uid;
    return ListTile(
      onTap: () => setState(() => _selectedChofer = c),
      selected: isSelected,
      selectedTileColor: context.palette.borderSubtle.withValues(alpha: 0.45),
      leading: Icon(Icons.person_outline, color: Colors.grey),
      title: Text(c.nombre, style: TextStyle(color: context.palette.textPrimary)),
      subtitle: Text(c.rut ?? 'Sin RUT', style: const TextStyle(fontSize: 12)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: _roleTypeBadge(c),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: _modeBadge(c),
          ),
          if (!c.activo)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: _inactiveBadge(),
            ),
          if (c.estadoLaboral != 'activo')
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: _absenceBadge(c),
            ),
          if (c.patenteAsignada != null && c.patenteAsignada!.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: _unitBadge(c.patenteAsignada!.trim()),
            ),
          ...(c.licencias ?? []).take(2).map((l) => Padding(
            padding: const EdgeInsets.only(right: 4),
            child: _licenseBadge(l),
          )),
          IconButton(
            icon: const Icon(Icons.analytics_outlined, color: Colors.blueAccent, size: 18),
            onPressed: () => context.push('/monthly-summary?userId=${c.uid}'),
          ),
          Icon(Icons.chevron_right, size: 16, color: context.palette.textMuted),
        ],
      ),
    );
  }

  
  Widget _docExpiryIndicator(DateTime? date, String label) {
    if (date == null) return const SizedBox.shrink();
    final now = DateTime.now();
    final diff = date.difference(now).inDays;
    final Color color;
    final String statusText;
    if (diff < 0) {
      color = Colors.redAccent;
      statusText = 'VENCIDO';
    } else if (diff <= 30) {
      color = const Color(0xFFF59E0B);
      statusText = 'Vence en ${diff}d';
    } else {
      color = const Color(0xFF10B981);
      statusText = 'Vigente';
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.5), width: 0.5),
      ),
      child: Text('$label: $statusText', style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.bold)),
    );
  }

  Widget _licenseBadge(String label) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(color: context.palette.borderSubtle, borderRadius: BorderRadius.circular(4)),
      child: Text(label, style: TextStyle(color: context.palette.textPrimary, fontSize: 9, fontWeight: FontWeight.bold)),
    );
  }

  /// Insignia inequívoca que diferencia `CONDUCTOR` vs. `ADMIN · CONDUCTOR` vs. `SUPER_ADMIN · CONDUCTOR`.
  Widget _roleTypeBadge(UserModel c, {Key? badgeKey}) {
    final label = c.operationalRoleBadgeLabel;
    final Color color;
    final IconData icon;
    if (c.isSuperAdmin) {
      color = const Color(0xFF9333EA);
      icon = Icons.verified_user_outlined;
    } else if (c.rol == 'ADMIN') {
      color = const Color(0xFFD97706);
      icon = Icons.admin_panel_settings_outlined;
    } else {
      color = const Color(0xFF0284C7);
      icon = Icons.badge_outlined;
    }
    return Container(
      key: badgeKey ?? Key('driver_role_badge_${c.uid}'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.50), width: 0.7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 10, color: color),
          const SizedBox(width: 3),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }

  Widget _modeBadge(UserModel c) {
    final isPassive = c.isChoferPasivo;
    final Color color = isPassive ? const Color(0xFF8B5CF6) : const Color(0xFF10B981);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.45), width: 0.6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isPassive ? Icons.desktop_windows_outlined : Icons.smartphone_outlined,
            size: 10,
            color: color,
          ),
          const SizedBox(width: 3),
          Flexible(
            child: Text(
              isPassive ? 'SOLO WEB' : 'APP MÓVIL',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }

  Widget _inactiveBadge() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: context.palette.dangerSoft,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: context.palette.dangerText.withValues(alpha: 0.45), width: 0.6),
      ),
      child: Text(
        'INACTIVO',
        style: TextStyle(color: context.palette.dangerText, fontSize: 9, fontWeight: FontWeight.w800),
      ),
    );
  }

  Widget _unitBadge(String patente) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: context.palette.infoSoft,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: context.palette.infoText.withValues(alpha: 0.4), width: 0.5),
      ),
      child: Text(
        patente,
        style: TextStyle(color: context.palette.infoText, fontSize: 9, fontWeight: FontWeight.bold),
      ),
    );
  }

  Widget _absenceBadge(UserModel c) {
    final label = switch (c.estadoLaboral) {
      'vacaciones' => 'Vacaciones',
      'licencia_medica' => 'Licencia Médica',
      'permiso' => 'Permiso',
      _ => c.estadoLaboral,
    };
    final color = c.estadoLaboral == 'licencia_medica'
        ? context.palette.dangerText
        : context.palette.accentText;
    final bg = c.estadoLaboral == 'licencia_medica'
        ? context.palette.dangerSoft
        : context.palette.accentSoft;
    final range = (c.ausenciaDesde != null && c.ausenciaHasta != null)
        ? ' (${DateFormat('dd/MM').format(c.ausenciaDesde!)}-${DateFormat('dd/MM').format(c.ausenciaHasta!)})'
        : '';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.45), width: 0.5),
      ),
      child: Text(
        '$label$range',
        style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.bold),
      ),
    );
  }

  // ── PANEL DE EDICIÓN ──────────────────────────────────────────────────────

  Widget _buildEditPanel(
    UserModel chofer,
    CompanyConfigModel? config,
    List<VehicleModel> tractocamiones,
  ) {
    return Container(
      decoration: BoxDecoration(
        color: context.palette.bgSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.palette.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.all(24),
            child: Row(
              children: [
                Icon(Icons.edit_note, color: context.palette.textPrimary),
                SizedBox(width: 12),
                Text('Editar Perfil', style: TextStyle(color: context.palette.textPrimary, fontSize: 18, fontWeight: FontWeight.bold)),
                const Spacer(),
                IconButton(icon: Icon(Icons.close, color: Colors.grey), onPressed: () => setState(() => _selectedChofer = null)),
              ],
            ),
          ),
          Divider(color: context.palette.borderSubtle, height: 1),
          Expanded(
            child: _DriverEditForm(
              key: ValueKey(chofer.uid),
              chofer: chofer,
              currentUser: ref.watch(currentUserProfileProvider).value,
              config: config,
              tractocamiones: tractocamiones,
              onUpdateViaticoModality: (nuevaModalidad, programar) async {
                final actor = ref.read(currentUserProfileProvider).value;
                if (actor == null) return null;
                try {
                  final updatedUser = await ref
                      .read(adminRepositoryProvider)
                      .updateDriverViaticoModality(
                        idEmpresa: chofer.idEmpresa,
                        targetUid: chofer.uid,
                        nuevaModalidad: nuevaModalidad,
                        actor: actor,
                        programarDesdeSiguienteCiclo: programar,
                      );
                  if (mounted) {
                    setState(() => _selectedChofer = updatedUser);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          updatedUser.modalidadViaticoPendiente != null &&
                                  updatedUser.modalidadVigenteDesde != null
                              ? 'Modalidad ${updatedUser.modalidadViaticoPendiente} programada desde ${DateFormat('dd/MM/yyyy').format(updatedUser.modalidadVigenteDesde!)}.'
                              : 'Modalidad de viáticos actualizada a ${updatedUser.modalidadViatico}.',
                        ),
                        backgroundColor: Colors.green,
                      ),
                    );
                  }
                  return updatedUser;
                } catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Error al actualizar modalidad: $e'), backgroundColor: Colors.red),
                    );
                  }
                  return null;
                }
              },
              onSaved: (updated) async {
                try {
                  final actor = ref.read(currentUserProfileProvider).value;
                  await ref
                      .read(adminRepositoryProvider)
                      .updateChoferProfile(updated, actor: actor);
                  if (mounted) {
                    setState(() => _selectedChofer = updated);
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Perfil actualizado con éxito'), backgroundColor: Colors.green));
                  }
                } on FleetQuotaExceededException catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(e.message), backgroundColor: Colors.red));
                  }
                } on SubscriptionReadOnlyException catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(e.message), backgroundColor: Colors.red));
                  }
                } catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Error al guardar: $e'), backgroundColor: Colors.red));
                  }
                }
              },
            ),
          ),
        ],
      ),
    );
  }

  // ── ACCIONES ──────────────────────────────────────────────────────────────

  Future<void> _showCreatePassiveDriverDialog(
    CompanyConfigModel? config,
    List<VehicleModel> tractocamiones,
  ) async {
    final adminUser = ref.read(currentUserProfileProvider).value;
    if (adminUser == null || adminUser.idEmpresa.isEmpty) return;

    final formKey = GlobalKey<FormState>();
    final nombreCtrl = TextEditingController();
    final rutCtrl = TextEditingController();
    final emailCtrl = TextEditingController();
    final sueldoCtrl = TextEditingController(
      text: (config?.sueldoMinimo ?? 539000).toInt().toString(),
    );
    final viaticoLocalCtrl = TextEditingController(text: '6500');
    final viaticoLargoCtrl = TextEditingController(text: '10000');
    final comisionCustomCtrl = TextEditingController();
    final selectedLicenses = <String>[];
    String? patenteAsignada;
    String tipoContrato = 'Indefinido';
    String tipoComision = 'empresa';
    bool isSubmitting = false;

    final created = await showDialog<UserModel>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDlgState) => AlertDialog(
          backgroundColor: ctx.palette.bgSurface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFF8B5CF6).withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.desktop_windows_outlined, color: Color(0xFF8B5CF6), size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Nuevo Conductor (Solo Web)',
                      style: TextStyle(
                        color: ctx.palette.textPrimary,
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      'Sin cuenta APK ni invitación · Operación 100% gestionada desde oficina',
                      style: TextStyle(color: ctx.palette.textSecondary, fontSize: 11.5),
                    ),
                  ],
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 520,
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFormField(
                      controller: nombreCtrl,
                      autofocus: true,
                      style: TextStyle(color: ctx.palette.textPrimary, fontSize: 14),
                      decoration: InputDecoration(
                        labelText: 'Nombre Completo *',
                        prefixIcon: const Icon(Icons.person_outline, size: 19),
                        filled: true,
                        fillColor: ctx.palette.bgSurfaceElevated,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      validator: (v) {
                        if (v == null || v.trim().length < 2) {
                          return 'Ingresa el nombre completo del conductor.';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: Focus(
                            onFocusChange: (hasFocus) {
                              if (!hasFocus &&
                                  rutCtrl.text.trim().isNotEmpty &&
                                  RutValidator.isValid(rutCtrl.text)) {
                                rutCtrl.text = RutValidator.format(rutCtrl.text);
                              }
                            },
                            child: TextFormField(
                              controller: rutCtrl,
                              style: TextStyle(color: ctx.palette.textPrimary, fontSize: 14),
                              decoration: InputDecoration(
                                labelText: 'RUT (ej: 15.123.456-9)',
                                prefixIcon: const Icon(Icons.badge_outlined, size: 19),
                                filled: true,
                                fillColor: ctx.palette.bgSurfaceElevated,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                              autovalidateMode: AutovalidateMode.onUserInteraction,
                              validator: (v) => RutValidator.validateField(v, required: false),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextFormField(
                            controller: emailCtrl,
                            style: TextStyle(color: ctx.palette.textPrimary, fontSize: 14),
                            keyboardType: TextInputType.emailAddress,
                            decoration: InputDecoration(
                              labelText: 'Email (opcional)',
                              prefixIcon: const Icon(Icons.email_outlined, size: 19),
                              filled: true,
                              fillColor: ctx.palette.bgSurfaceElevated,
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
                          child: DropdownButtonFormField<String?>(
                            initialValue: patenteAsignada,
                            isExpanded: true,
                            dropdownColor: ctx.palette.bgSurface,
                            style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13.5),
                            decoration: InputDecoration(
                              labelText: 'Tractocamión Habitual',
                              prefixIcon: const Icon(Icons.local_shipping_outlined, size: 19),
                              filled: true,
                              fillColor: ctx.palette.bgSurfaceElevated,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            items: [
                              const DropdownMenuItem<String?>(
                                value: null,
                                child: Text('Sin unidad fija'),
                              ),
                              ...tractocamiones.map((v) => DropdownMenuItem<String?>(
                                    value: v.patente,
                                    child: Text(v.patente, overflow: TextOverflow.ellipsis),
                                  )),
                            ],
                            onChanged: (v) => setDlgState(() => patenteAsignada = v),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            initialValue: tipoContrato,
                            dropdownColor: ctx.palette.bgSurface,
                            style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13.5),
                            decoration: InputDecoration(
                              labelText: 'Tipo de Contrato',
                              prefixIcon: const Icon(Icons.description_outlined, size: 19),
                              filled: true,
                              fillColor: ctx.palette.bgSurfaceElevated,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            items: const [
                              DropdownMenuItem(value: 'Indefinido', child: Text('Indefinido')),
                              DropdownMenuItem(value: 'Plazo Fijo', child: Text('Plazo Fijo')),
                            ],
                            onChanged: (v) {
                              if (v != null) setDlgState(() => tipoContrato = v);
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            controller: sueldoCtrl,
                            keyboardType: TextInputType.number,
                            style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13.5),
                            decoration: InputDecoration(
                              labelText: 'Sueldo Base (\$)',
                              filled: true,
                              fillColor: ctx.palette.bgSurfaceElevated,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextFormField(
                            controller: viaticoLocalCtrl,
                            keyboardType: TextInputType.number,
                            style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13.5),
                            decoration: InputDecoration(
                              labelText: 'Viático Local (\$)',
                              filled: true,
                              fillColor: ctx.palette.bgSurfaceElevated,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextFormField(
                            controller: viaticoLargoCtrl,
                            keyboardType: TextInputType.number,
                            style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13.5),
                            decoration: InputDecoration(
                              labelText: 'Viático Largo (\$)',
                              filled: true,
                              fillColor: ctx.palette.bgSurfaceElevated,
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
                          child: DropdownButtonFormField<String>(
                            initialValue: tipoComision,
                            isExpanded: true,
                            dropdownColor: ctx.palette.bgSurface,
                            style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13.5),
                            decoration: InputDecoration(
                              labelText: 'Regla de Comisión',
                              filled: true,
                              fillColor: ctx.palette.bgSurfaceElevated,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            items: const [
                              DropdownMenuItem(value: 'empresa', child: Text('Heredar regla empresa')),
                              DropdownMenuItem(value: 'porcentaje_personalizado', child: Text('% Personalizado')),
                              DropdownMenuItem(value: 'sin_comision', child: Text('Sin comisión (Sueldo fijo)')),
                            ],
                            onChanged: (v) {
                              if (v != null) setDlgState(() => tipoComision = v);
                            },
                          ),
                        ),
                        if (tipoComision == 'porcentaje_personalizado') ...[
                          const SizedBox(width: 12),
                          SizedBox(
                            width: 130,
                            child: TextFormField(
                              controller: comisionCustomCtrl,
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              style: TextStyle(color: ctx.palette.textPrimary, fontSize: 13.5),
                              decoration: InputDecoration(
                                labelText: 'Comisión (%)',
                                filled: true,
                                fillColor: ctx.palette.bgSurfaceElevated,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                              validator: (v) {
                                if (tipoComision != 'porcentaje_personalizado') return null;
                                final parsed = NumberUtils.parseClDecimal(v ?? '');
                                if (parsed == null || parsed < 0 || parsed > 100) {
                                  return '0 - 100%';
                                }
                                return null;
                              },
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text('Licencias', style: TextStyle(color: ctx.palette.textSecondary, fontSize: 12)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: ['A2', 'A4', 'A5', 'B', 'D'].map((l) {
                        final active = selectedLicenses.contains(l);
                        return FilterChip(
                          label: Text(l, style: const TextStyle(fontSize: 11.5)),
                          selected: active,
                          onSelected: (sel) => setDlgState(() {
                            if (sel) {
                              selectedLicenses.add(l);
                            } else {
                              selectedLicenses.remove(l);
                            }
                          }),
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: isSubmitting ? null : () => Navigator.pop(ctx),
              child: const Text('Cancelar'),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF8B5CF6),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: isSubmitting
                  ? null
                  : () async {
                      if (!formKey.currentState!.validate()) return;
                      setDlgState(() => isSubmitting = true);
                      try {
                        final driver = await ref.read(adminRepositoryProvider).createPassiveDriver(
                              idEmpresa: adminUser.idEmpresa,
                              nombre: nombreCtrl.text.trim(),
                              rut: rutCtrl.text.trim().isEmpty ? null : rutCtrl.text.trim(),
                              email: emailCtrl.text.trim(),
                              licencias: selectedLicenses,
                              patenteAsignada: patenteAsignada,
                              sueldoBase: NumberUtils.parseClpInt(sueldoCtrl.text)?.toDouble(),
                              tipoContrato: tipoContrato,
                              montoViaticoLocal:
                                  NumberUtils.parseClpInt(viaticoLocalCtrl.text)?.toDouble(),
                              montoViaticoLargo:
                                  NumberUtils.parseClpInt(viaticoLargoCtrl.text)?.toDouble(),
                              tipoComision: tipoComision,
                              porcentajeComisionPersonalizado:
                                  tipoComision == 'porcentaje_personalizado'
                                      ? NumberUtils.parseClDecimal(comisionCustomCtrl.text)
                                      : null,
                              adminUid: adminUser.uid,
                              adminNombre: adminUser.nombre,
                            );
                        if (ctx.mounted) Navigator.pop(ctx, driver);
                      } on FleetQuotaExceededException catch (e) {
                        if (ctx.mounted) {
                          setDlgState(() => isSubmitting = false);
                          ScaffoldMessenger.of(ctx).showSnackBar(
                            SnackBar(
                              content: Text(e.message),
                              backgroundColor: Colors.red,
                            ),
                          );
                        }
                      } catch (e) {
                        if (ctx.mounted) {
                          setDlgState(() => isSubmitting = false);
                          ScaffoldMessenger.of(ctx).showSnackBar(
                            SnackBar(
                              content: Text('No se pudo crear el conductor: $e'),
                              backgroundColor: Colors.red,
                            ),
                          );
                        }
                      }
                    },
              icon: isSubmitting
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.person_add_alt_1_rounded, size: 17),
              label: Text(
                isSubmitting ? 'Creando...' : 'Crear Conductor Pasivo',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      ),
    );

    nombreCtrl.dispose();
    rutCtrl.dispose();
    emailCtrl.dispose();
    sueldoCtrl.dispose();
    viaticoLocalCtrl.dispose();
    viaticoLargoCtrl.dispose();
    comisionCustomCtrl.dispose();

    if (created != null && mounted) {
      setState(() => _selectedChofer = created);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Conductor "${created.nombre}" creado en Modo Pasivo (Solo Web).'),
          backgroundColor: Colors.green,
        ),
      );
    }
  }

  Future<void> _generarCodigo() async {
    final user = ref.read(currentUserProfileProvider).value;
    if (user == null || user.idEmpresa.isEmpty) return;
    setState(() => _isGeneratingCode = true);
    try {
      final code = await ref
          .read(authRepositoryProvider)
          .generateInvitationCode(
            user.idEmpresa,
            creadoPor: user.uid,
          );
      AdminCacheSyncBus.notify(
        idEmpresa: user.idEmpresa,
        topics: const {AdminCacheTopic.invitaciones},
      );
      if (mounted) setState(() => _lastGeneratedCode = code);
    } on FleetQuotaExceededException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.message),
            backgroundColor: Colors.red,
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No se pudo generar el código de invitación.'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isGeneratingCode = false);
    }
  }

  Future<void> _revocarCodigo(InvitationModel inv) async {
    try {
      await ref.read(authRepositoryProvider).revokeInvitationCode(inv.id);
      AdminCacheSyncBus.notify(
        idEmpresa: inv.idEmpresa,
        topics: const {AdminCacheTopic.invitaciones},
      );
      if (mounted) {
        if (_lastGeneratedCode == inv.codigo) {
          setState(() => _lastGeneratedCode = null);
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Invitación ${inv.codigo} revocada.')),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No se pudo revocar la invitación.'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }
}

// ── FORMULARIO DE EDICIÓN DE CONDUCTOR ─────────────────────────────────────

class _DriverEditForm extends StatefulWidget {
  final UserModel chofer;
  final UserModel? currentUser;
  final CompanyConfigModel? config;
  final List<VehicleModel> tractocamiones;
  final Function(UserModel) onSaved;
  final Future<UserModel?> Function(String nuevaModalidad, bool programarDesdeSiguienteCiclo)?
      onUpdateViaticoModality;

  const _DriverEditForm({
    required this.chofer,
    this.currentUser,
    this.config,
    required this.tractocamiones,
    required this.onSaved,
    this.onUpdateViaticoModality,
    super.key,
  });

  @override
  State<_DriverEditForm> createState() => _DriverEditFormState();
}

class _DriverEditFormState extends State<_DriverEditForm> {
  final _formKey = GlobalKey<FormState>();
  late TextEditingController _nombreController;
  late TextEditingController _emailController;
  late TextEditingController _rutController;
  late TextEditingController _sueldoController;
  late TextEditingController _viaticoLocalController;
  late TextEditingController _viaticoLargoController;
  late List<String> _selectedLicenses;
  late String _tipoContrato;
  late bool _empresaAsumeLeyes;
  late TextEditingController _tasaAFPController;
  late TextEditingController _tasaSaludController;
  DateTime? _fechaVencimientoLicencia;
  DateTime? _fechaVencimientoCedula;
  String? _patenteAsignada;
  late String _estadoLaboral;
  DateTime? _ausenciaDesde;
  DateTime? _ausenciaHasta;
  late TextEditingController _motivoAusenciaController;
  late String _tipoComision;
  late TextEditingController _comisionPersonalizadaController;
  late String _modoOperacion;
  late bool _activo;
  late String _modalidadViatico;
  String? _modalidadViaticoPendiente;
  DateTime? _modalidadVigenteDesde;
  late String _selectedTargetModalidad;
  bool _programarDesdeSiguienteCiclo = true;
  bool _isUpdatingModality = false;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    final c = widget.chofer;
    _nombreController = TextEditingController(text: c.nombre);
    _emailController = TextEditingController(text: c.email);
    _rutController = TextEditingController(text: c.rut);
    _modoOperacion = c.modoOperacion;
    _activo = c.activo;
    _modalidadViatico = c.modalidadViatico;
    _modalidadViaticoPendiente = c.modalidadViaticoPendiente;
    _modalidadVigenteDesde = c.modalidadVigenteDesde;
    _selectedTargetModalidad = c.modalidadViaticoPendiente ?? c.effectiveModalidadViatico();
    _fechaVencimientoLicencia = c.fechaVencimientoLicencia;
    _fechaVencimientoCedula = c.fechaVencimientoCedula;
    _patenteAsignada = c.patenteAsignada?.trim().isNotEmpty == true ? c.patenteAsignada!.trim() : null;
    if (_patenteAsignada != null && !widget.tractocamiones.any((v) => v.patente == _patenteAsignada)) {
      _patenteAsignada = null;
    }
    _estadoLaboral = const ['activo', 'vacaciones', 'licencia_medica', 'permiso'].contains(c.estadoLaboral)
        ? c.estadoLaboral
        : 'activo';
    _ausenciaDesde = c.ausenciaDesde;
    _ausenciaHasta = c.ausenciaHasta;
    _motivoAusenciaController = TextEditingController(text: c.motivoAusencia ?? '');
    _tipoComision = const ['empresa', 'porcentaje_personalizado', 'sin_comision'].contains(c.tipoComision)
        ? c.tipoComision
        : 'empresa';
    _comisionPersonalizadaController = TextEditingController(
      text: c.porcentajeComisionPersonalizado != null
          ? c.porcentajeComisionPersonalizado.toString()
          : '',
    );
    _sueldoController = TextEditingController(text: (c.sueldoBase ?? widget.config?.sueldoMinimo ?? 539000).toInt().toString());
    _viaticoLocalController = TextEditingController(text: (c.montoViaticoLocal ?? 6500).toInt().toString());
    _viaticoLargoController = TextEditingController(text: (c.montoViaticoLargo ?? 10000).toInt().toString());
    _selectedLicenses = List<String>.from(c.licencias ?? []);
    _tipoContrato = c.tipoContrato ?? 'Indefinido';
    _empresaAsumeLeyes = c.empresaAsumeLeyes ?? false;
    _tasaAFPController = TextEditingController(text: c.tasaAFP?.toString() ?? '10.58');
    _tasaSaludController = TextEditingController(text: c.tasaSalud?.toString() ?? '7.0');
  }

  @override
  void dispose() {
    _nombreController.dispose();
    _emailController.dispose();
    _rutController.dispose();
    _sueldoController.dispose();
    _viaticoLocalController.dispose();
    _viaticoLargoController.dispose();
    _tasaAFPController.dispose();
    _tasaSaludController.dispose();
    _motivoAusenciaController.dispose();
    _comisionPersonalizadaController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isPassive = _modoOperacion == UserModel.modoPasivoWeb;
    final isDualAdmin = widget.chofer.isAdminRole;
    final isLockedByHierarchy =
        widget.chofer.isSuperAdmin && !(widget.currentUser?.isSuperAdmin ?? false);
    return Form(
      key: _formKey,
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          if (isDualAdmin) ...[
            Container(
              key: const Key('dual_admin_edit_banner'),
              margin: const EdgeInsets.only(bottom: 16),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: context.palette.accentSoft,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: context.palette.accent.withValues(alpha: 0.45)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.shield_outlined, size: 18, color: context.palette.accentText),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Perfil Dual · ${widget.chofer.operationalRoleBadgeLabel}',
                          style: TextStyle(
                            color: context.palette.accentText,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          isLockedByHierarchy
                              ? 'Solo un SUPER_ADMIN puede editar este perfil. Vista en solo lectura.'
                              : 'Aquí editas únicamente datos operativos (licencias, camión habitual, viáticos, comisión y remuneraciones). El rol y la cuenta administrativa están protegidos.',
                          style: TextStyle(
                            color: context.palette.textSecondary,
                            fontSize: 11.5,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
          _section('MODO DE OPERACIÓN Y CUENTA'),
          DropdownButtonFormField<String>(
            initialValue: _modoOperacion,
            isExpanded: true,
            dropdownColor: context.palette.bgSurface,
            style: TextStyle(color: context.palette.textPrimary, fontSize: 13.5),
            decoration: _fieldDeco(
              'Modo Operativo',
              isPassive ? Icons.desktop_windows_outlined : Icons.smartphone_outlined,
            ),
            items: const [
              DropdownMenuItem(
                value: UserModel.modoActivoApk,
                child: Text(
                  'APP MÓVIL (Conductor usa APK en cabina)',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              DropdownMenuItem(
                value: UserModel.modoPasivoWeb,
                child: Text(
                  'SOLO WEB (Modo Pasivo · gestionado desde oficina)',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
            onChanged: isLockedByHierarchy
                ? null
                : (val) {
                    if (val != null) setState(() => _modoOperacion = val);
                  },
          ),
          if (isPassive) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFF8B5CF6).withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFF8B5CF6).withValues(alpha: 0.35)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.info_outline, size: 16, color: Color(0xFF8B5CF6)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      widget.chofer.authUid == null
                          ? 'Conductor sin cuenta Firebase Auth. Puedes despachar, iniciar y cerrar sus viajes 100% desde Web. Si decide usar la APK más adelante, genera una invitación.'
                          : 'Conductor en modo Solo Web (cuenta Auth vinculada disponible si vuelve a usar la APK).',
                      style: TextStyle(color: context.palette.textSecondary, fontSize: 11.5, height: 1.35),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (!isDualAdmin) ...[
            const SizedBox(height: 8),
            SwitchListTile(
              key: const Key('driver_active_account_switch'),
              title: Text(
                'Conductor Habilitado (Cuenta Activa)',
                style: TextStyle(color: context.palette.textPrimary, fontSize: 13, fontWeight: FontWeight.bold),
              ),
              subtitle: Text(
                _activo
                    ? 'Habilitado para recibir despachos y operar.'
                    : 'Desactivado (baja): bloqueado en Despacho Central sin borrar su historial contable.',
                style: const TextStyle(color: Colors.grey, fontSize: 11),
              ),
              value: _activo,
              onChanged: (val) => setState(() => _activo = val),
              activeThumbColor: Colors.black,
              activeTrackColor: Colors.white,
              inactiveThumbColor: Colors.redAccent,
              inactiveTrackColor: context.palette.borderSubtle,
              contentPadding: EdgeInsets.zero,
            ),
          ],
          const SizedBox(height: 20),
          _section('DATOS PERSONALES'),
          TextFormField(
            controller: _nombreController,
            style: TextStyle(color: context.palette.textPrimary, fontSize: 14),
            decoration: _fieldDeco('Nombre Completo *', Icons.person_outline),
            validator: (v) => (v == null || v.trim().length < 2)
                ? 'El nombre completo es obligatorio.'
                : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _emailController,
            readOnly: isDualAdmin || (!isPassive && widget.chofer.email.trim().isNotEmpty),
            style: TextStyle(
              color: (isDualAdmin || (!isPassive && widget.chofer.email.trim().isNotEmpty))
                  ? context.palette.textMuted
                  : context.palette.textPrimary,
              fontSize: 14,
            ),
            decoration: _fieldDeco(
              isDualAdmin
                  ? 'Email cuenta administrativa (protegido)'
                  : (isPassive ? 'Email (opcional)' : 'Email de cuenta APK'),
              Icons.email_outlined,
            ),
            keyboardType: TextInputType.emailAddress,
          ),
          const SizedBox(height: 12),
          Focus(
            onFocusChange: (hasFocus) {
              if (!hasFocus && _rutController.text.trim().isNotEmpty && RutValidator.isValid(_rutController.text)) {
                _rutController.text = RutValidator.format(_rutController.text);
              }
            },
            child: TextFormField(
              controller: _rutController,
              style: TextStyle(color: context.palette.textPrimary, fontSize: 14),
              decoration: _fieldDeco('RUT (ej: 15.123.456-9)', Icons.badge_outlined),
              keyboardType: TextInputType.text,
              autovalidateMode: AutovalidateMode.onUserInteraction,
              validator: (v) => RutValidator.validateField(v, required: false),
            ),
          ),
          const SizedBox(height: 16),
          const Text('Licencias de Conducir', style: TextStyle(color: Colors.grey, fontSize: 12)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: ['A1', 'A2', 'A3', 'A4', 'A5', 'B', 'C', 'D', 'E', 'F'].map((l) {
              final active = _selectedLicenses.contains(l);
              return FilterChip(
                label: Text(l, style: TextStyle(fontSize: 12, color: active ? Colors.black : Colors.white)),
                selected: active,
                onSelected: (val) {
                  setState(() {
                    if (val) {
                      _selectedLicenses.add(l);
                    } else {
                      _selectedLicenses.remove(l);
                    }
                  });
                },
                selectedColor: Colors.white,
                backgroundColor: context.palette.borderSubtle,
                checkmarkColor: Colors.black,
              );
            }).toList(),
          ),
          
          const SizedBox(height: 32),
          
          const SizedBox(height: 16),
          const Text('Vencimiento de Documentación', style: TextStyle(color: Colors.grey, fontSize: 12)),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _datePickerTile(
                  title: 'Licencia Conducir',
                  date: _fechaVencimientoLicencia,
                  onPick: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _fechaVencimientoLicencia ?? DateTime.now().add(const Duration(days: 365)),
                      firstDate: DateTime(2020),
                      lastDate: DateTime(2040),
                      builder: (ctx, child) => Theme(
                        data: Theme.of(ctx).copyWith(
                          colorScheme: Theme.of(ctx).colorScheme.copyWith(
                                primary: ctx.palette.accent,
                                surface: ctx.palette.bgSurface,
                              ),
                        ),
                        child: child!,
                      ),
                    );
                    if (!mounted) return;
                    if (picked != null) setState(() => _fechaVencimientoLicencia = picked);
                  },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _datePickerTile(
                  title: 'Cédula de Identidad',
                  date: _fechaVencimientoCedula,
                  onPick: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _fechaVencimientoCedula ?? DateTime.now().add(const Duration(days: 365)),
                      firstDate: DateTime(2020),
                      lastDate: DateTime(2040),
                      builder: (ctx, child) => Theme(
                        data: Theme.of(ctx).copyWith(
                          colorScheme: Theme.of(ctx).colorScheme.copyWith(
                                primary: ctx.palette.accent,
                                surface: ctx.palette.bgSurface,
                              ),
                        ),
                        child: child!,
                      ),
                    );
                    if (!mounted) return;
                    if (picked != null) setState(() => _fechaVencimientoCedula = picked);
                  },
                ),
              ),
            ],
          ),

          const SizedBox(height: 24),
          _section('UNIDAD HABITUAL ASIGNADA'),
          DropdownButtonFormField<String?>(
            initialValue: _patenteAsignada,
            dropdownColor: context.palette.bgSurface,
            style: TextStyle(color: context.palette.textPrimary),
            decoration: _fieldDeco('Tractocamión Asignado', Icons.local_shipping_outlined),
            items: [
              const DropdownMenuItem<String?>(
                value: null,
                child: Text('Sin unidad fija asignada'),
              ),
              ...widget.tractocamiones.map((v) {
                final details = [v.marca, v.modelo].whereType<String>().where((s) => s.trim().isNotEmpty).join(' ');
                final label = details.isNotEmpty ? '$details · ${v.patente}' : v.patente;
                return DropdownMenuItem<String?>(
                  value: v.patente,
                  child: Text(label, overflow: TextOverflow.ellipsis),
                );
              }),
            ],
            onChanged: (val) => setState(() => _patenteAsignada = val),
          ),

          const SizedBox(height: 24),
          _section('ESTADO OPERATIVO Y AUSENCIAS'),
          DropdownButtonFormField<String>(
            initialValue: _estadoLaboral,
            dropdownColor: context.palette.bgSurface,
            style: TextStyle(color: context.palette.textPrimary),
            decoration: _fieldDeco('Estado Laboral', Icons.event_available_outlined),
            items: const [
              DropdownMenuItem(value: 'activo', child: Text('Activo')),
              DropdownMenuItem(value: 'vacaciones', child: Text('Vacaciones')),
              DropdownMenuItem(value: 'licencia_medica', child: Text('Licencia Médica')),
              DropdownMenuItem(value: 'permiso', child: Text('Permiso')),
            ],
            onChanged: (val) {
              if (val == null) return;
              setState(() {
                _estadoLaboral = val;
                if (val == 'activo') {
                  _ausenciaDesde = null;
                  _ausenciaHasta = null;
                  _motivoAusenciaController.clear();
                }
              });
            },
          ),
          if (_estadoLaboral != 'activo') ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _datePickerTile(
                    title: 'Ausencia Desde *',
                    date: _ausenciaDesde,
                    onPick: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: _ausenciaDesde ?? DateTime.now(),
                        firstDate: DateTime(2020),
                        lastDate: DateTime(2040),
                      );
                      if (!mounted) return;
                      if (picked != null) setState(() => _ausenciaDesde = picked);
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _datePickerTile(
                    title: 'Ausencia Hasta *',
                    date: _ausenciaHasta,
                    onPick: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: _ausenciaHasta ?? _ausenciaDesde ?? DateTime.now().add(const Duration(days: 7)),
                        firstDate: DateTime(2020),
                        lastDate: DateTime(2040),
                      );
                      if (!mounted) return;
                      if (picked != null) setState(() => _ausenciaHasta = picked);
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _input(
              'Observación / Motivo (opcional)',
              _motivoAusenciaController,
              Icons.notes_outlined,
              keyboardType: TextInputType.text,
            ),
          ],

          const SizedBox(height: 24),
          _section('ESQUEMA DE COMISIÓN'),
          DropdownButtonFormField<String>(
            initialValue: _tipoComision,
            dropdownColor: context.palette.bgSurface,
            style: TextStyle(color: context.palette.textPrimary),
            decoration: _fieldDeco('Regla de Comisión', Icons.percent_outlined),
            items: const [
              DropdownMenuItem(value: 'empresa', child: Text('Heredar regla de empresa')),
              DropdownMenuItem(value: 'porcentaje_personalizado', child: Text('% Personalizado')),
              DropdownMenuItem(value: 'sin_comision', child: Text('Sin comisión - Sueldo fijo')),
            ],
            onChanged: (val) {
              if (val == null) return;
              setState(() {
                _tipoComision = val;
                if (val != 'porcentaje_personalizado') {
                  _comisionPersonalizadaController.clear();
                }
              });
            },
          ),
          if (_tipoComision == 'porcentaje_personalizado') ...[
            const SizedBox(height: 12),
            TextFormField(
              controller: _comisionPersonalizadaController,
              style: TextStyle(color: context.palette.textPrimary, fontSize: 14),
              decoration: _fieldDeco('Porcentaje Personalizado (%)', Icons.tune_outlined),
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              onChanged: (_) => setState(() {}),
            ),
          ],
          const SizedBox(height: 10),
          Builder(
            builder: (context) {
              final globalPct = widget.config?.porcentajeComision ?? 0.0;
              final customPct = NumberUtils.parseClDecimal(_comisionPersonalizadaController.text);
              final preview = switch (_tipoComision) {
                'sin_comision' => 'Regla activa hoy: 0% (Sin comisión · Sueldo fijo)',
                'porcentaje_personalizado' =>
                  'Regla activa hoy: ${customPct != null ? '${customPct.toStringAsFixed(customPct % 1 == 0 ? 0 : 1)}%' : '—'} (Personalizado del conductor)',
                _ => 'Regla activa hoy: ${globalPct.toStringAsFixed(globalPct % 1 == 0 ? 0 : 1)}% (Heredado de empresa)',
              };
              return Text(
                preview,
                style: TextStyle(
                  color: context.palette.accentText,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              );
            },
          ),
          const SizedBox(height: 10),
          CommissionRuleBanner(globalCompanyPercentage: widget.config?.porcentajeComision),

          const SizedBox(height: 24),
          _section('CONFIGURACIÓN DE VIÁTICOS'),
          _input(r'Monto Local ($)', _viaticoLocalController, Icons.location_on_outlined),
          SizedBox(height: 16),
          _input(r'Monto Largo ($)', _viaticoLargoController, Icons.map_outlined),
          const SizedBox(height: 18),
          Container(
            key: const Key('driver_viatico_modality_section'),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: context.palette.bgSurfaceElevated,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: context.palette.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.autorenew_rounded, size: 17, color: context.palette.accentText),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Modalidad de Viáticos (Doble Candado)',
                        style: TextStyle(
                          color: context.palette.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: context.palette.accentSoft,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        _modalidadViatico,
                        style: TextStyle(
                          color: context.palette.accentText,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Gobierno exclusivo ADMIN/SUPER_ADMIN. En modalidades automáticas la APK bloquea solicitudes manuales y consolida automáticamente al cierre de ciclo.',
                  style: TextStyle(color: context.palette.textSecondary, fontSize: 11.5, height: 1.35),
                ),
                if (_modalidadViaticoPendiente != null && _modalidadVigenteDesde != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    key: const Key('driver_viatico_modality_pending_banner'),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                    decoration: BoxDecoration(
                      color: Colors.amber.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.amber.withValues(alpha: 0.5)),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.schedule_rounded, size: 15, color: Colors.amber),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Cambio programado a $_modalidadViaticoPendiente desde el ${DateFormat('dd/MM/yyyy').format(_modalidadVigenteDesde!)}.',
                            style: TextStyle(
                              color: context.palette.textPrimary,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: const Key('driver_viatico_modality_dropdown'),
                  initialValue: _selectedTargetModalidad,
                  isExpanded: true,
                  dropdownColor: context.palette.bgSurface,
                  style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
                  decoration: _fieldDeco('Periodicidad', Icons.event_repeat_outlined),
                  items: UserModel.modalidadesViaticoValidas
                      .map((m) => DropdownMenuItem<String>(
                            value: m,
                            child: Text(
                              UserModel.modalidadesViaticoLabels[m] ?? m,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ))
                      .toList(),
                  onChanged: (isLockedByHierarchy || _isUpdatingModality)
                      ? null
                      : (val) {
                          if (val != null) setState(() => _selectedTargetModalidad = val);
                        },
                ),
                const SizedBox(height: 8),
                CheckboxListTile(
                  key: const Key('driver_viatico_modality_schedule_checkbox'),
                  value: _programarDesdeSiguienteCiclo,
                  onChanged: (isLockedByHierarchy || _isUpdatingModality)
                      ? null
                      : (val) => setState(() => _programarDesdeSiguienteCiclo = val ?? true),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(
                    'Aplicar desde el próximo ciclo (${DateFormat('dd/MM/yyyy').format(ViaticoAutomationService.resolveNextCycleStart(currentModalidad: _modalidadViatico, targetModalidad: _selectedTargetModalidad, now: DateTime.now()))})',
                    style: TextStyle(color: context.palette.textPrimary, fontSize: 12),
                  ),
                ),
                if (widget.onUpdateViaticoModality != null) ...[
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      key: const Key('driver_viatico_modality_apply_btn'),
                      onPressed: (isLockedByHierarchy || _isUpdatingModality)
                          ? null
                          : () async {
                              setState(() => _isUpdatingModality = true);
                              try {
                                final updated = await widget.onUpdateViaticoModality!(
                                  _selectedTargetModalidad,
                                  _programarDesdeSiguienteCiclo,
                                );
                                if (updated != null && mounted) {
                                  setState(() {
                                    _modalidadViatico = updated.modalidadViatico;
                                    _modalidadViaticoPendiente = updated.modalidadViaticoPendiente;
                                    _modalidadVigenteDesde = updated.modalidadVigenteDesde;
                                  });
                                }
                              } finally {
                                if (mounted) setState(() => _isUpdatingModality = false);
                              }
                            },
                      icon: _isUpdatingModality
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.verified_outlined, size: 16),
                      label: Text(
                        _isUpdatingModality ? 'Aplicando...' : 'Aplicar Modalidad con Auditoría',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          
          SizedBox(height: 32),
          _section('REMUNERACIONES Y DESCUENTOS'),
          _input(r'Sueldo Base ($)', _sueldoController, Icons.money),
          SizedBox(height: 16),
          DropdownButtonFormField<String>(
            initialValue: _tipoContrato,
            dropdownColor: context.palette.bgSurface,
            style: TextStyle(color: context.palette.textPrimary),
            decoration: _fieldDeco('Tipo de Contrato', Icons.description_outlined),
            items: ['Indefinido', 'Plazo Fijo'].map((t) => DropdownMenuItem(value: t, child: Text(t))).toList(),
            onChanged: (val) => setState(() => _tipoContrato = val!),
          ),
          SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.blueAccent.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.blueAccent.withValues(alpha: 0.3)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.verified_user_outlined, color: Colors.lightBlueAccent, size: 18),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Base imponible legal (Art. 41/42 CT): Total Imponible (Sueldo Base + Comisiones + Gratificación Legal). '
                    'En contratos a Plazo Fijo el AFC trabajador es 0% (3,0% cargo empleador).',
                    style: TextStyle(color: context.palette.textSecondary, fontSize: 11.5, height: 1.35),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: 16),
          Row(
            children: [
              Expanded(child: _input('Tasa AFP (%)', _tasaAFPController, Icons.account_balance_outlined)),
              SizedBox(width: 16),
              Expanded(child: _input('Tasa Salud (%)', _tasaSaludController, Icons.medical_services_outlined)),
            ],
          ),
          SizedBox(height: 16),
          SwitchListTile(
            title: Text('Empresa asume Descuentos Legales', style: TextStyle(color: context.palette.textPrimary, fontSize: 13, fontWeight: FontWeight.bold)),
            subtitle: Text('Sueldo Líquido Pactado (El Costo Empresa sumará AFP/Salud).', style: TextStyle(color: Colors.grey, fontSize: 11)),
            value: _empresaAsumeLeyes,
            onChanged: (val) => setState(() => _empresaAsumeLeyes = val),
            activeThumbColor: Colors.black,
            activeTrackColor: Colors.white,
            inactiveThumbColor: Colors.grey,
            inactiveTrackColor: context.palette.borderSubtle,
            contentPadding: EdgeInsets.zero,
          ),
          
          const SizedBox(height: 40),
          ElevatedButton(
            key: const Key('driver_edit_save_btn'),
            onPressed: (_isSaving || isLockedByHierarchy) ? null : _save,
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: Colors.black,
              minimumSize: const Size(double.infinity, 50),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            child: _isSaving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black),
                  )
                : Text(
                    isLockedByHierarchy ? 'Solo SUPER_ADMIN puede editar' : 'Guardar Cambios',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
          ),
        ],
      ),
    );
  }

  Future<void> _save() async {
    if (_isSaving) return;
    if (_formKey.currentState!.validate()) {
      if (_estadoLaboral != 'activo') {
        if (_ausenciaDesde == null || _ausenciaHasta == null) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Debes seleccionar fechas Desde y Hasta para registrar una ausencia.'),
              backgroundColor: Colors.orange,
            ),
          );
          return;
        }
        if (_ausenciaHasta!.isBefore(_ausenciaDesde!)) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('La fecha Hasta no puede ser anterior a la fecha Desde.'),
              backgroundColor: Colors.orange,
            ),
          );
          return;
        }
      }

      final rawRut = _rutController.text.trim();
      final formattedRut = rawRut.isEmpty ? '' : RutValidator.format(rawRut);
      if (formattedRut != _rutController.text) {
        _rutController.text = formattedRut;
      }

      final isDualAdmin = widget.chofer.isAdminRole;
      final effectiveActivo = isDualAdmin ? widget.chofer.activo : _activo;
      final effectiveEstadoLaboral = isDualAdmin
          ? _estadoLaboral
          : (effectiveActivo ? _estadoLaboral : 'desvinculado');

      final updated = UserModel(
        uid: widget.chofer.uid,
        idEmpresa: widget.chofer.idEmpresa,
        email: isDualAdmin ? widget.chofer.email : _emailController.text.trim().toLowerCase(),
        nombre: _nombreController.text.trim(),
        rol: widget.chofer.rol,
        rut: formattedRut.isEmpty ? null : formattedRut,
        licencias: _selectedLicenses,
        sueldoBase: NumberUtils.parseClpInt(_sueldoController.text)?.toDouble(),
        tipoContrato: _tipoContrato,
        montoViaticoLocal: NumberUtils.parseClpInt(_viaticoLocalController.text)?.toDouble(),
        montoViaticoLargo: NumberUtils.parseClpInt(_viaticoLargoController.text)?.toDouble(),
        tasaAFP: NumberUtils.parseClDecimal(_tasaAFPController.text),
        tasaSalud: NumberUtils.parseClDecimal(_tasaSaludController.text),
        // CNT-012: siempre base imponible legal y cotizaciones obligatorias activas
        baseImponible: CompanyConfigModel.baseImponibleLegal,
        empresaAsumeLeyes: _empresaAsumeLeyes,
        configuracionPagos: const {
          'Gratificación': true,
          'Seguro Cesantía': true,
          'SIS': true,
          'Mutual': true,
          'AFP': true,
          'Salud': true,
        },
        patenteAsignada: _patenteAsignada,
        fcmToken: widget.chofer.fcmToken,
        fechaVencimientoLicencia: _fechaVencimientoLicencia,
        fechaVencimientoCedula: _fechaVencimientoCedula,
        fotoPerfilUrl: widget.chofer.fotoPerfilUrl,
        estadoLaboral: effectiveEstadoLaboral,
        ausenciaDesde: (effectiveActivo && _estadoLaboral != 'activo') ? _ausenciaDesde : null,
        ausenciaHasta: (effectiveActivo && _estadoLaboral != 'activo') ? _ausenciaHasta : null,
        motivoAusencia: (!effectiveActivo || _estadoLaboral == 'activo')
            ? null
            : (_motivoAusenciaController.text.trim().isEmpty ? null : _motivoAusenciaController.text.trim()),
        tipoComision: _tipoComision,
        porcentajeComisionPersonalizado: _tipoComision == 'porcentaje_personalizado'
            ? NumberUtils.parseClDecimal(_comisionPersonalizadaController.text)
            : null,
        activo: effectiveActivo,
        isSuperAdminFlag: widget.chofer.isSuperAdminFlag,
        esConductorActivo: widget.chofer.esConductorActivo,
        modalidadViatico: _modalidadViatico,
        modalidadViaticoPendiente: _modalidadViaticoPendiente,
        modalidadVigenteDesde: _modalidadVigenteDesde,
        modoOperacion: _modoOperacion,
        authUid: widget.chofer.authUid,
      );
      setState(() => _isSaving = true);
      try {
        await Future.sync(() => widget.onSaved(updated));
      } finally {
        if (mounted) setState(() => _isSaving = false);
      }
    }
  }

  
  Widget _datePickerTile({required String title, required DateTime? date, required VoidCallback onPick}) {
    final formatted = date != null ? DateFormat('dd/MM/yyyy').format(date) : 'Sin asignar';
    final isExpired = date != null && date.isBefore(DateTime.now());
    return InkWell(
      onTap: onPick,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: context.palette.borderSubtle.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: isExpired ? Colors.redAccent.withValues(alpha: 0.5) : context.palette.borderSubtle),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(color: Colors.grey, fontSize: 10)),
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(Icons.calendar_today, size: 14, color: isExpired ? Colors.redAccent : const Color(0xFFF59E0B)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    formatted,
                    style: TextStyle(
                      color: isExpired ? Colors.redAccent : Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _section(String title) {
    return Padding(
      padding: EdgeInsets.only(bottom: 16),
      child: Text(title, style: TextStyle(color: context.palette.textMuted, fontSize: 10, fontWeight: FontWeight.bold, letterSpacing: 1.2)),
    );
  }

  Widget _input(String label, TextEditingController controller, IconData icon, {TextInputType keyboardType = TextInputType.number}) {
    return TextFormField(
      controller: controller,
      style: TextStyle(color: context.palette.textPrimary, fontSize: 14),
      decoration: _fieldDeco(label, icon),
      keyboardType: keyboardType,
    );
  }

  InputDecoration _fieldDeco(String label, IconData icon) {
    return InputDecoration(
      labelText: label,
      labelStyle: TextStyle(color: Colors.grey),
      prefixIcon: Icon(icon, color: context.palette.textMuted, size: 20),
      enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: context.palette.borderSubtle)),
      focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: context.palette.textPrimary)),
    );
  }
}
