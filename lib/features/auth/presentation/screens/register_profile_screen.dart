import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/constants/app_branding.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../admin/domain/services/fleet_quota_service.dart';
import '../../data/repositories/auth_repository.dart';
import '../../domain/models/invitation_model.dart';
import '../providers/auth_provider.dart';

/// Pantalla de activación de perfil por código de invitación (Puerta Cerrada — Opción 1, Bloque 3C).
///
/// El registro público libre de empresas está deshabilitado: solo permite canjear
/// un código de invitación de 1 uso emitido para una empresa ya aprovisionada por
/// `SUPER_ADMIN`, soportando tanto el rol `ADMIN` (administrador inicial/adicional)
/// como el rol `CHOFER` (conductores de cabina).
class RegisterProfileScreen extends ConsumerStatefulWidget {
  const RegisterProfileScreen({super.key});

  @override
  ConsumerState<RegisterProfileScreen> createState() =>
      _RegisterProfileScreenState();
}

class _RegisterProfileScreenState extends ConsumerState<RegisterProfileScreen> {
  final _nombreCtrl = TextEditingController();
  final _codigoCtrl = TextEditingController();
  final _formKey = GlobalKey<FormState>();

  bool _isSubmitting = false;
  String? _errorMessage;
  bool _codigoValidado = false;
  InvitationModel? _validatedInvitation;
  String? _empresaDisplayName; // nombre amigable (nunca idEmpresa crudo)

  @override
  void dispose() {
    _nombreCtrl.dispose();
    _codigoCtrl.dispose();
    super.dispose();
  }

  // ─── Paso 1: Validar código de invitación (CHOFER o ADMIN) ────────────────

  Future<void> _validarCodigo() async {
    if (_isSubmitting) return;
    final codigo = normalizeInvitationCode(_codigoCtrl.text);
    if (codigo.isEmpty) {
      setState(() => _errorMessage = 'Ingresa el código de invitación.');
      return;
    }
    _codigoCtrl.text = codigo;
    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });

    try {
      final repo = ref.read(authRepositoryProvider);
      final invitation = await repo.validateInvitationCode(codigo);

      if (invitation == null) {
        if (!mounted) return;
        setState(() {
          _codigoValidado = false;
          _validatedInvitation = null;
          _empresaDisplayName = null;
          _errorMessage = 'Código inválido, expirado o ya utilizado.';
        });
      } else {
        final friendlyName =
            await repo.getCompanyDisplayName(invitation.idEmpresa);
        if (!mounted) return;
        setState(() {
          _codigoValidado = true;
          _validatedInvitation = invitation;
          _empresaDisplayName = friendlyName;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _errorMessage =
              'No se pudo validar el código. Verifica tu conexión e intenta nuevamente.',
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  // ─── Paso 2: Canjear invitación atómicamente (ADMIN o CHOFER) ─────────────

  Future<void> _canjearInvitacion() async {
    if (_isSubmitting) return;
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });

    try {
      final authUser = ref.read(authStateProvider).value;
      if (authUser == null) throw StateError('No hay sesión activa.');

      final repo = ref.read(authRepositoryProvider);
      final invitation = _validatedInvitation ??
          await repo.validateInvitationCode(
            normalizeInvitationCode(_codigoCtrl.text),
          );

      if (invitation == null) {
        if (mounted) {
          setState(
            () => _errorMessage =
                'El código ya fue utilizado o expiró. Solicita un nuevo código.',
          );
        }
        return;
      }

      await repo.redeemInvitationTransaction(
        uid: authUser.uid,
        email: authUser.email ?? '',
        nombre: _nombreCtrl.text.trim(),
        invitationId: invitation.id,
      );
      // El router detecta el nuevo perfil (ADMIN o CHOFER) y redirige automáticamente.
    } on FleetQuotaExceededException catch (e) {
      if (mounted) {
        setState(() => _errorMessage = e.message);
      }
    } on SubscriptionReadOnlyException catch (e) {
      if (mounted) {
        setState(() => _errorMessage = e.message);
      }
    } on StateError catch (e) {
      if (mounted) {
        setState(() {
          _codigoValidado = false;
          _validatedInvitation = null;
          _empresaDisplayName = null;
          _errorMessage = e.message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _errorMessage =
              'No se pudo completar el registro. Verifica que el código siga vigente y el cupo de tu empresa esté disponible.',
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final authUser = ref.watch(authStateProvider).value;
    final colors = context.heirlogColors;
    final isAdminInvite = _validatedInvitation?.isAdminInvitation ?? false;

    return Scaffold(
      backgroundColor: colors.scaffoldBg,
      appBar: AppBar(
        title: const Text(
          'Canjear Invitación',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.transparent,
        elevation: 0,
        automaticallyImplyLeading: false,
        actions: [
          IconButton(
            icon: const Icon(Icons.logout),
            tooltip: 'Cerrar sesión',
            onPressed: () => ref.read(authServiceProvider).signOut(),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(18),
                        child: Image.asset(
                          AppBranding.iconAsset,
                          width: 72,
                          height: 72,
                          fit: BoxFit.contain,
                          errorBuilder: (_, _, _) => Icon(
                            Icons.vpn_key_rounded,
                            size: 64,
                            color: colors.accent,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      'Activa tu Cuenta en ${AppBranding.appName}',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Sesión iniciada como: ${authUser?.email ?? ""}',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'Ingresa el código de invitación de 1 uso entregado por tu empresa (Conductor) o por el equipo HEIRLOG (Administrador).',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 28),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: TextFormField(
                            controller: _codigoCtrl,
                            enabled: !_codigoValidado && !_isSubmitting,
                            textCapitalization: TextCapitalization.characters,
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 1.5,
                              fontSize: 15,
                            ),
                            decoration: _inputDecoration(
                              context: context,
                              label: 'Código de Invitación',
                              hint: 'BIT-XXXX-XXXX-XXXX',
                              icon: Icons.vpn_key_outlined,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        SizedBox(
                          height: 56,
                          child: ElevatedButton(
                            onPressed: (_isSubmitting || _codigoValidado)
                                ? null
                                : _validarCodigo,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _codigoValidado
                                  ? colors.success
                                  : colors.accent,
                              foregroundColor: colors.onAccent,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 18),
                            ),
                            child: _codigoValidado
                                ? const Icon(Icons.check_circle)
                                : const Text(
                                    'Validar',
                                    style:
                                        TextStyle(fontWeight: FontWeight.bold),
                                  ),
                          ),
                        ),
                      ],
                    ),
                    if (_codigoValidado && _validatedInvitation != null) ...[
                      const SizedBox(height: 16),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: colors.successSoft,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: colors.success.withValues(alpha: 0.45),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              isAdminInvite
                                  ? Icons.admin_panel_settings
                                  : Icons.local_shipping,
                              color: colors.success,
                              size: 24,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    isAdminInvite
                                        ? 'Invitación de Administrador verificada'
                                        : 'Invitación de Conductor verificada',
                                    style: TextStyle(
                                      color: colors.textPrimary,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 14,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    _empresaDisplayName != null
                                        ? 'Empresa: $_empresaDisplayName'
                                        : 'Empresa validada correctamente.',
                                    style: TextStyle(
                                      color: colors.textSecondary,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            TextButton(
                              onPressed: _isSubmitting
                                  ? null
                                  : () => setState(() {
                                        _codigoValidado = false;
                                        _validatedInvitation = null;
                                        _empresaDisplayName = null;
                                        _errorMessage = null;
                                      }),
                              child: const Text('Cambiar'),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),
                      TextFormField(
                        controller: _nombreCtrl,
                        textCapitalization: TextCapitalization.words,
                        style: TextStyle(color: colors.textPrimary),
                        decoration: _inputDecoration(
                          context: context,
                          label: 'Tu Nombre Completo',
                          hint: 'Ej: Juan Pérez González',
                          icon: Icons.person_outline,
                        ),
                        validator: (v) {
                          if (v == null || v.trim().length < 2) {
                            return 'Ingresa tu nombre completo (mín. 2 caracteres).';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 24),
                      SizedBox(
                        height: 54,
                        child: ElevatedButton.icon(
                          onPressed: _isSubmitting ? null : _canjearInvitacion,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: colors.accent,
                            foregroundColor: colors.onAccent,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          icon: _isSubmitting
                              ? SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: colors.onAccent,
                                  ),
                                )
                              : Icon(
                                  isAdminInvite
                                      ? Icons.verified_user
                                      : Icons.how_to_reg,
                                ),
                          label: Text(
                            _isSubmitting
                                ? 'ACTIVANDO PERFIL...'
                                : (isAdminInvite
                                    ? 'ACTIVAR CUENTA ADMINISTRADOR'
                                    : 'ACTIVAR CUENTA CONDUCTOR'),
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                    ],
                    if (_errorMessage != null) ...[
                      const SizedBox(height: 18),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: colors.dangerSoft,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: colors.danger.withValues(alpha: 0.45),
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.error_outline,
                                color: colors.danger, size: 20),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                _errorMessage!,
                                style: TextStyle(
                                  color: colors.textPrimary,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 28),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: colors.cardBg,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: colors.border),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.business_center_outlined,
                            color: colors.textSecondary,
                            size: 20,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Alta de nuevas empresas: el aprovisionamiento comercial de cuentas corporativas en ${AppBranding.appName} se realiza exclusivamente mediante activación de soporte.',
                              style: TextStyle(
                                color: colors.textSecondary,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  InputDecoration _inputDecoration({
    required BuildContext context,
    required String label,
    required String hint,
    required IconData icon,
  }) {
    final colors = context.heirlogColors;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: colors.border),
    );
    return InputDecoration(
      labelText: label,
      hintText: hint,
      labelStyle: TextStyle(color: colors.textSecondary),
      hintStyle: TextStyle(color: colors.textMuted),
      filled: true,
      fillColor: colors.cardBg,
      prefixIcon: Icon(icon, color: colors.textSecondary),
      border: border,
      enabledBorder: border,
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.accent, width: 1.5),
      ),
    );
  }
}
