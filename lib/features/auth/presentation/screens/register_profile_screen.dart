import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/constants/app_branding.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/rut_validator.dart';
import '../../data/repositories/auth_repository.dart';
import '../../domain/models/invitation_model.dart';
import '../providers/auth_provider.dart';

/// Pantalla de registro de perfil. Se muestra cuando un usuario tiene cuenta en
/// Firebase Auth pero aún no tiene documento en Firestore.
///
/// Flujos disponibles:
///   - ADMIN: Crea su empresa, elige nombre y nombre de empresa. El sistema
///            genera el idEmpresa automáticamente (sin campo libre).
///   - CHOFER: Ingresa un Código de Invitación generado por el admin. El sistema
///             valida el código y vincula al chofer a la empresa correspondiente.
class RegisterProfileScreen extends ConsumerStatefulWidget {
  const RegisterProfileScreen({super.key});

  @override
  ConsumerState<RegisterProfileScreen> createState() =>
      _RegisterProfileScreenState();
}

// ─── Estado de la pantalla ────────────────────────────────────────────────────
enum _RegistrationFlow { choosingRole, adminFlow, choferFlow }

class _RegisterProfileScreenState
    extends ConsumerState<RegisterProfileScreen> {
  _RegistrationFlow _flow = _RegistrationFlow.choosingRole;

  final _nombreCtrl = TextEditingController();
  final _empresaCtrl = TextEditingController();
  final _rutEmpresaCtrl = TextEditingController();
  final _giroCtrl = TextEditingController();
  final _direccionCtrl = TextEditingController();
  final _codigoCtrl = TextEditingController();
  final _formKey = GlobalKey<FormState>();

  String _tipoOperacion = 'Contenedores / Puerto';
  bool _isSubmitting = false;
  String? _errorMessage;
  bool _codigoValidado = false;
  InvitationModel? _validatedInvitation;
  String? _empresaDisplayName; // nombre amigable (nunca idEmpresa crudo)

  @override
  void dispose() {
    _nombreCtrl.dispose();
    _empresaCtrl.dispose();
    _rutEmpresaCtrl.dispose();
    _giroCtrl.dispose();
    _direccionCtrl.dispose();
    _codigoCtrl.dispose();
    super.dispose();
  }

  // ─── FLUJO ADMIN ─────────────────────────────────────────────────────────────

  Future<void> _crearPerfilAdmin() async {
    if (_isSubmitting) return;
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });

    try {
      final authUser = ref.read(authStateProvider).value;
      if (authUser == null) {
        throw StateError('No hay sesión activa.');
      }

      final rawRutEmpresa = _rutEmpresaCtrl.text.trim();
      final formattedRutEmpresa =
          rawRutEmpresa.isEmpty ? null : RutValidator.format(rawRutEmpresa);
      if (formattedRutEmpresa != null) {
        _rutEmpresaCtrl.text = formattedRutEmpresa;
      }

      // Lote único atómico: empresas/{id} + usuarios/{uid} + configuraciones_empresa/{id}
      await ref.read(authRepositoryProvider).createAdminProfile(
            authUser: authUser,
            nombre: _nombreCtrl.text.trim(),
            nombreEmpresa: _empresaCtrl.text.trim(),
            rutEmpresa: formattedRutEmpresa,
            giro: _giroCtrl.text.trim().isEmpty ? null : _giroCtrl.text.trim(),
            direccion: _direccionCtrl.text.trim().isEmpty
                ? null
                : _direccionCtrl.text.trim(),
            tipoOperacion: _tipoOperacion,
          );
      // El StreamProvider de Firestore detecta el nuevo documento y el router
      // redirige automáticamente al panel correspondiente.
    } on ArgumentError catch (e) {
      if (mounted) {
        setState(() => _errorMessage = e.message?.toString() ?? 'Revisa los datos ingresados.');
      }
    } on StateError catch (e) {
      if (mounted) {
        setState(() => _errorMessage = e.message);
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _errorMessage =
              'No pudimos crear tu empresa en este momento. Verifica tu conexión e intenta nuevamente.',
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  // ─── FLUJO CHOFER — Paso 1: Validar código ────────────────────────────────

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
        final friendlyName = await repo.getCompanyDisplayName(invitation.idEmpresa);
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

  // ─── FLUJO CHOFER — Paso 2: Crear perfil ─────────────────────────────────

  Future<void> _crearPerfilChofer() async {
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
          await repo.validateInvitationCode(normalizeInvitationCode(_codigoCtrl.text));

      if (invitation == null) {
        if (mounted) {
          setState(
            () => _errorMessage =
                'El código ya fue utilizado o expiró. Pide uno nuevo al administrador.',
          );
        }
        return;
      }

      await repo.createChoferProfile(
        authUser: authUser,
        nombre: _nombreCtrl.text.trim(),
        invitation: invitation,
      );
      // El router detecta el nuevo perfil y redirige a /driver automáticamente.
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
              'No se pudo completar el registro. Verifica el código o solicita uno nuevo.',
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  // ─────────────────────────────────────────────────────────────────────────────
  // BUILD
  // ─────────────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final authUser = ref.watch(authStateProvider).value;
    final colors = context.heirlogColors;

    return Scaffold(
      backgroundColor: colors.scaffoldBg,
      appBar: AppBar(
        title: const Text('Configurar Perfil',
            style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: Colors.transparent,
        elevation: 0,
        automaticallyImplyLeading: _flow != _RegistrationFlow.choosingRole,
        leading: _flow != _RegistrationFlow.choosingRole
            ? IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: () => setState(() {
                  _flow = _RegistrationFlow.choosingRole;
                  _errorMessage = null;
                  _codigoValidado = false;
                  _validatedInvitation = null;
                  _empresaDisplayName = null;
                }),
              )
            : null,
        actions: [
          IconButton(
            icon: const Icon(Icons.logout),
            tooltip: 'Salir',
            onPressed: () => ref.read(authServiceProvider).signOut(),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 300),
                child: switch (_flow) {
                  _RegistrationFlow.choosingRole => _buildRoleChooser(authUser?.email),
                  _RegistrationFlow.adminFlow => _buildAdminForm(),
                  _RegistrationFlow.choferFlow => _buildChoferForm(),
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ─── Vista 1: Elegir rol ─────────────────────────────────────────────────

  Widget _buildRoleChooser(String? email) {
    final colors = context.heirlogColors;
    return Column(
      key: const ValueKey('chooser'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.shield_outlined, size: 72, color: colors.accent),
        const SizedBox(height: 20),
        Text(
          'Bienvenido a ${AppBranding.appName}',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: colors.textPrimary),
        ),
        const SizedBox(height: 8),
        Text(
          email ?? '',
          textAlign: TextAlign.center,
          style: TextStyle(color: colors.textSecondary, fontSize: 14),
        ),
        const SizedBox(height: 12),
        Text(
          'Tu cuenta está activa. Ahora dinos cómo usarás el sistema:',
          textAlign: TextAlign.center,
          style: TextStyle(color: colors.textSecondary, fontSize: 14, height: 1.5),
        ),
        const SizedBox(height: 32),

        // Tarjeta ADMIN
        _buildRoleCard(
          icon: Icons.admin_panel_settings_outlined,
          color: colors.info,
          title: 'Soy Administrador',
          subtitle: 'Tengo una empresa de transporte y quiero gestionar mi flota, conductores, despachos y finanzas.',
          onTap: () => setState(() { _flow = _RegistrationFlow.adminFlow; _errorMessage = null; }),
        ),
        const SizedBox(height: 16),

        // Tarjeta CHOFER
        _buildRoleCard(
          icon: Icons.local_shipping_outlined,
          color: colors.accent,
          title: 'Soy Conductor',
          subtitle: 'Tengo un código de invitación de mi empleador y quiero registrar mis viajes y gastos.',
          onTap: () => setState(() { _flow = _RegistrationFlow.choferFlow; _errorMessage = null; }),
        ),
      ],
    );
  }

  Widget _buildRoleCard({
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    final colors = context.heirlogColors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: colors.cardBg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: color.withValues(alpha: 0.4), width: 1.5),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 30, color: color),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: colors.textPrimary)),
                  const SizedBox(height: 4),
                  Text(subtitle,
                      style: TextStyle(
                          color: colors.textSecondary, fontSize: 13, height: 1.4)),
                ],
              ),
            ),
            Icon(Icons.arrow_forward_ios, size: 16, color: color),
          ],
        ),
      ),
    );
  }

  // ─── Vista 2: Formulario ADMIN ────────────────────────────────────────────

  Widget _buildAdminForm() {
    final colors = context.heirlogColors;
    return Form(
      key: _formKey,
      child: Column(
        key: const ValueKey('admin'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Icon(Icons.admin_panel_settings, size: 60, color: colors.accent),
          const SizedBox(height: 16),
          Text('Crear Empresa',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: colors.textPrimary)),
          const SizedBox(height: 8),
          Text(
            'Serás el administrador principal. Luego podrás invitar a tus conductores.',
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.textSecondary, fontSize: 13, height: 1.5),
          ),
          const SizedBox(height: 28),
          _buildTextField(
            controller: _nombreCtrl,
            label: 'Tu nombre completo',
            icon: Icons.person_outline,
            textCap: TextCapitalization.words,
          ),
          const SizedBox(height: 16),
          _buildTextField(
            controller: _empresaCtrl,
            label: 'Nombre de tu empresa',
            icon: Icons.business_outlined,
            hint: 'Ej: Transportes Inostroza SpA',
            textCap: TextCapitalization.words,
          ),
          const SizedBox(height: 16),
          Focus(
            onFocusChange: (hasFocus) {
              if (!hasFocus &&
                  _rutEmpresaCtrl.text.trim().isNotEmpty &&
                  RutValidator.isValid(_rutEmpresaCtrl.text)) {
                _rutEmpresaCtrl.text = RutValidator.format(_rutEmpresaCtrl.text);
              }
            },
            child: TextFormField(
              controller: _rutEmpresaCtrl,
              textCapitalization: TextCapitalization.characters,
              autovalidateMode: AutovalidateMode.onUserInteraction,
              style: TextStyle(color: colors.textPrimary),
              decoration: InputDecoration(
                labelText: 'RUT de tu empresa (opcional)',
                hintText: 'Ej: 76.543.210-3',
                filled: true,
                fillColor: colors.cardBg,
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: colors.border)),
                enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: colors.border)),
                prefixIcon: Icon(Icons.badge_outlined, color: colors.textSecondary),
              ),
              validator: (v) => RutValidator.validateField(v, required: false),
            ),
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _giroCtrl,
            textCapitalization: TextCapitalization.sentences,
            style: TextStyle(color: colors.textPrimary),
            decoration: InputDecoration(
              labelText: 'Giro comercial (opcional)',
              hintText: 'Ej: Transporte de carga por carretera',
              filled: true,
              fillColor: colors.cardBg,
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: colors.border)),
              enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: colors.border)),
              prefixIcon: Icon(Icons.work_outline, color: colors.textSecondary),
            ),
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _direccionCtrl,
            textCapitalization: TextCapitalization.sentences,
            style: TextStyle(color: colors.textPrimary),
            decoration: InputDecoration(
              labelText: 'Dirección / Ciudad base (opcional)',
              hintText: 'Ej: Av. Argentina 1200, Valparaíso',
              filled: true,
              fillColor: colors.cardBg,
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: colors.border)),
              enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: colors.border)),
              prefixIcon: Icon(Icons.location_on_outlined, color: colors.textSecondary),
            ),
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            initialValue: _tipoOperacion,
            dropdownColor: colors.cardBg,
            style: TextStyle(color: colors.textPrimary, fontSize: 14),
            decoration: InputDecoration(
              labelText: 'Tipo de operación principal',
              filled: true,
              fillColor: colors.cardBg,
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: colors.border)),
              enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: colors.border)),
              prefixIcon: Icon(Icons.local_shipping_outlined, color: colors.textSecondary),
            ),
            items: const [
              DropdownMenuItem(
                value: 'Contenedores / Puerto',
                child: Text('Contenedores / Puerto'),
              ),
              DropdownMenuItem(
                value: 'Carga General',
                child: Text('Carga General'),
              ),
              DropdownMenuItem(
                value: 'Mixto (Contenedores + Carga General)',
                child: Text('Mixto (Contenedores + Carga General)'),
              ),
              DropdownMenuItem(
                value: 'Forestal / Minería / Áridos',
                child: Text('Forestal / Minería / Áridos'),
              ),
            ],
            onChanged: (v) {
              if (v != null) setState(() => _tipoOperacion = v);
            },
          ),
          const SizedBox(height: 8),
          Text(
            '💡 Se creará tu empresa y su configuración fiscal inicial chilena en una sola operación.',
            style: TextStyle(color: colors.textSecondary, fontSize: 12),
          ),
          if (_errorMessage != null) ...[
            const SizedBox(height: 16),
            _buildErrorBox(_errorMessage!),
          ],
          const SizedBox(height: 28),
          _buildPrimaryButton(
            label: 'CREAR MI EMPRESA',
            icon: Icons.rocket_launch,
            onPressed: _crearPerfilAdmin,
          ),
        ],
      ),
    );
  }

  // ─── Vista 3: Formulario CHOFER ───────────────────────────────────────────

  Widget _buildChoferForm() {
    final colors = context.heirlogColors;
    return Form(
      key: _formKey,
      child: Column(
        key: const ValueKey('chofer'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Icon(Icons.local_shipping, size: 60, color: colors.accent),
          const SizedBox(height: 16),
          Text('Registro de Conductor',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: colors.textPrimary)),
          const SizedBox(height: 28),

          _buildTextField(
            controller: _nombreCtrl,
            label: 'Tu nombre completo',
            icon: Icons.person_outline,
            textCap: TextCapitalization.words,
          ),
          const SizedBox(height: 16),

          // Campo código de invitación con botón de validar inline
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  controller: _codigoCtrl,
                  textCapitalization: TextCapitalization.characters,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: _codigoValidado ? colors.success : colors.textPrimary,
                    letterSpacing: 1.5,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Código de Invitación',
                    hintText: 'BIT-XXXX-XXXX-XXXX',
                    filled: true,
                    fillColor: colors.cardBg,
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: colors.border)),
                    enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: colors.border)),
                    prefixIcon: Icon(
                      _codigoValidado ? Icons.check_circle : Icons.qr_code,
                      color: _codigoValidado ? colors.success : colors.textSecondary,
                    ),
                    suffixIcon: _codigoValidado
                        ? Icon(Icons.verified, color: colors.success)
                        : null,
                  ),
                  enabled: !_codigoValidado,
                  validator: (v) => v == null || v.isEmpty ? 'Ingresa el código' : null,
                ),
              ),
              if (!_codigoValidado) ...[
                const SizedBox(width: 8),
                SizedBox(
                  height: 56,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: colors.cardBg,
                      foregroundColor: colors.accentDeep,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                      side: BorderSide(color: colors.accent),
                    ),
                    onPressed: _isSubmitting ? null : _validarCodigo,
                    child: _isSubmitting
                        ? SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: colors.accent),
                          )
                        : const Text('VALIDAR'),
                  ),
                ),
              ],
            ],
          ),

          if (_codigoValidado) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: colors.successSoft,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: colors.success.withValues(alpha: 0.45)),
              ),
              child: Row(
                children: [
                  Icon(Icons.verified_user_outlined, size: 16, color: colors.success),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _empresaDisplayName != null
                          ? 'Invitación confirmada · $_empresaDisplayName'
                          : 'Código de invitación verificado · Listo para vincularte a tu empresa',
                      style: TextStyle(
                          color: colors.success, fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          ],

          if (_errorMessage != null) ...[
            const SizedBox(height: 16),
            _buildErrorBox(_errorMessage!),
          ],

          const SizedBox(height: 28),

          if (_codigoValidado)
            _buildPrimaryButton(
              label: 'UNIRME A LA EMPRESA',
              icon: Icons.how_to_reg,
              onPressed: _crearPerfilChofer,
            )
          else
            Text(
              'Valida tu código primero para continuar.',
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.textSecondary, fontSize: 13),
            ),
        ],
      ),
    );
  }

  // ─── Widgets de apoyo ─────────────────────────────────────────────────────

  Widget _buildTextField({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    String? hint,
    TextCapitalization textCap = TextCapitalization.none,
  }) {
    final colors = context.heirlogColors;
    return TextFormField(
      controller: controller,
      textCapitalization: textCap,
      style: TextStyle(color: colors.textPrimary),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        filled: true,
        fillColor: colors.cardBg,
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: colors.border)),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: colors.border)),
        prefixIcon: Icon(icon, color: colors.textSecondary),
      ),
      validator: (v) => v == null || v.trim().isEmpty ? 'Este campo es obligatorio' : null,
    );
  }

  Widget _buildPrimaryButton({
    required String label,
    required IconData icon,
    required VoidCallback onPressed,
  }) {
    final colors = context.heirlogColors;
    return SizedBox(
      height: 56,
      child: ElevatedButton.icon(
        style: ElevatedButton.styleFrom(
          backgroundColor: colors.accent,
          foregroundColor: colors.onAccent,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
        onPressed: _isSubmitting ? null : onPressed,
        icon: _isSubmitting
            ? SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: colors.onAccent,
                ),
              )
            : Icon(icon),
        label: Text(label,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
      ),
    );
  }

  Widget _buildErrorBox(String message) {
    final colors = context.heirlogColors;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.dangerSoft,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.danger.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline, color: colors.danger, size: 18),
          const SizedBox(width: 8),
          Expanded(
              child: Text(message,
                  style: TextStyle(color: colors.danger, fontSize: 13))),
        ],
      ),
    );
  }
}
