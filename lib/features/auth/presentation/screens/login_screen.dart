import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/constants/app_branding.dart';
import '../../../../core/theme/app_theme.dart';
import '../providers/auth_provider.dart';

/// Longitud mínima exigida exclusivamente en registro de nuevas cuentas (`SEC-017`).
const int kMinRegistrationPasswordLength = 10;

/// Valida la política mínima de contraseña para el flujo de registro (no se aplica en login).
String? validateRegistrationPassword(String password) {
  if (password.length < kMinRegistrationPasswordLength) {
    return 'La contraseña debe tener al menos $kMinRegistrationPasswordLength caracteres.';
  }
  return null;
}

/// Mapea excepciones de Firebase Auth / Firestore a mensajes genéricos amigables en español,
/// sin filtrar códigos internos (`email-already-in-use`, stacktraces) que permitan enumeración (`SEC-017`, `SEC-033`).
String mapAuthErrorMessage(Object error, {required bool isLogin}) {
  if (error is FirebaseAuthException) {
    switch (error.code) {
      case 'network-request-failed':
        return 'Sin conexión a internet. Verifica tu red e intenta nuevamente.';
      case 'too-many-requests':
        return 'Demasiados intentos. Espera unos minutos e intenta nuevamente.';
      case 'user-disabled':
        return 'Esta cuenta se encuentra deshabilitada. Contacta a tu administrador.';
      case 'weak-password':
        return 'La contraseña es muy débil. Usa al menos $kMinRegistrationPasswordLength caracteres.';
      case 'invalid-email':
        return isLogin
            ? 'Correo o contraseña incorrectos. Verifica tus datos e intenta nuevamente.'
            : 'No se pudo completar el registro. Verifica tus datos o intenta recuperar tu contraseña.';
      case 'email-already-in-use':
        // Respuesta genérica anti-enumeración de correos
        return 'No se pudo completar el registro. Verifica tus datos o intenta recuperar tu contraseña.';
      case 'user-not-found':
      case 'wrong-password':
      case 'invalid-credential':
        return 'Correo o contraseña incorrectos. Verifica tus datos e intenta nuevamente.';
      default:
        return isLogin
            ? 'No se pudo iniciar sesión. Verifica tus credenciales e intenta nuevamente.'
            : 'No se pudo completar el registro. Verifica tus datos e intenta nuevamente.';
    }
  }
  return isLogin
      ? 'No se pudo iniciar sesión. Verifica tus datos e intenta nuevamente.'
      : 'No se pudo completar el registro. Intenta nuevamente más tarde.';
}

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _emailCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  bool _isLoading = false;

  bool _isLogin = true;

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final email = _emailCtrl.text.trim();
    final password = _passCtrl.text;

    if (email.isEmpty || !email.contains('@')) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Ingresa un correo electrónico válido.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    if (password.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Ingresa tu contraseña.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    if (!_isLogin) {
      final passError = validateRegistrationPassword(password);
      if (passError != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(passError), backgroundColor: Colors.red),
        );
        return;
      }
    }

    setState(() => _isLoading = true);
    try {
      if (_isLogin) {
        await ref.read(authServiceProvider).signInWithEmail(email, password);
      } else {
        await ref.read(authServiceProvider).signUpWithEmail(email, password);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Cuenta creada. Te enviamos un correo para verificar tu dirección; revisa tu bandeja de entrada.',
              ),
              backgroundColor: Color(0xFF2E7D32),
              duration: Duration(seconds: 5),
            ),
          );
        }
      }
      // El router escuchará el cambio de estado y nos llevará al Dashboard o a crear perfil
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(mapAuthErrorMessage(e, isLogin: _isLogin)),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _showPasswordResetDialog() async {
    final resetEmailCtrl = TextEditingController(text: _emailCtrl.text.trim());
    bool sending = false;

    await showDialog<void>(
      context: context,
      builder: (dialogCtx) {
        final isDark = AppTheme.isDark(dialogCtx);
        final palette = dialogCtx.palette;
        return StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            backgroundColor: isDark ? const Color(0xFF1E1E1E) : palette.bgSurface,
            title: Text(
              'Restablecer contraseña',
              style: TextStyle(color: palette.textPrimary, fontWeight: FontWeight.bold),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Ingresa el correo asociado a tu cuenta para enviarte un enlace de recuperación.',
                  style: TextStyle(color: palette.textSecondary, fontSize: 13),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: resetEmailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  style: TextStyle(color: palette.textPrimary),
                  decoration: InputDecoration(
                    hintText: 'correo@empresa.cl',
                    filled: true,
                    fillColor: isDark ? const Color(0xFF121212) : palette.bgSurfaceElevated,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: isDark ? BorderSide.none : BorderSide(color: palette.borderSubtle),
                    ),
                    prefixIcon: Icon(Icons.email_outlined, color: palette.textSecondary),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: sending ? null : () => Navigator.pop(dialogCtx),
                child: Text('Cancelar', style: TextStyle(color: palette.textSecondary)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: isDark ? Colors.white : palette.accent,
                  foregroundColor: isDark ? Colors.black : Colors.white,
                ),
                onPressed: sending
                    ? null
                    : () async {
                        final targetEmail = resetEmailCtrl.text.trim();
                        if (targetEmail.isEmpty || !targetEmail.contains('@')) {
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Ingresa un correo electrónico válido.'),
                                backgroundColor: Colors.red,
                              ),
                            );
                          }
                          return;
                        }
                        setDialogState(() => sending = true);
                        try {
                          await ref
                              .read(authServiceProvider)
                              .sendPasswordResetEmail(targetEmail);
                        } catch (_) {
                          // Respuesta genérica deliberada para impedir enumeración de correos
                        }
                        if (dialogCtx.mounted) Navigator.pop(dialogCtx);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Si el correo está registrado, recibirás un enlace para restablecer tu contraseña.',
                              ),
                              backgroundColor: Color(0xFF2E7D32),
                              duration: Duration(seconds: 5),
                            ),
                          );
                        }
                      },
                child: sending
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: isDark ? Colors.black : Colors.white,
                        ),
                      )
                    : const Text('ENVIAR ENLACE', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        );
      },
    );
    resetEmailCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = AppTheme.isDark(context);
    final palette = context.palette;
    final fieldFillColor = isDark ? const Color(0xFF1E1E1E) : palette.bgSurface;
    final fieldBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: isDark ? BorderSide.none : BorderSide(color: palette.borderSubtle),
    );

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24.0),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(Icons.local_shipping, size: 80, color: palette.textPrimary),
                  const SizedBox(height: 24),
                  Text(
                    AppBranding.appName,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 2,
                      color: palette.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Acceso a Conductores y Administración',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: palette.textSecondary),
                  ),
                  const SizedBox(height: 48),
                  TextField(
                    controller: _emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    style: TextStyle(color: palette.textPrimary),
                    decoration: InputDecoration(
                      hintText: 'Correo Electrónico',
                      filled: true,
                      fillColor: fieldFillColor,
                      border: fieldBorder,
                      enabledBorder: fieldBorder,
                      prefixIcon: Icon(Icons.email, color: palette.textSecondary),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _passCtrl,
                    obscureText: true,
                    style: TextStyle(color: palette.textPrimary),
                    decoration: InputDecoration(
                      hintText: _isLogin
                          ? 'Contraseña'
                          : 'Contraseña (mín. $kMinRegistrationPasswordLength caracteres)',
                      filled: true,
                      fillColor: fieldFillColor,
                      border: fieldBorder,
                      enabledBorder: fieldBorder,
                      prefixIcon: Icon(Icons.lock, color: palette.textSecondary),
                    ),
                  ),
                  if (_isLogin) ...[
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: _isLoading ? null : _showPasswordResetDialog,
                        child: Text(
                          '¿Olvidaste tu contraseña?',
                          style: TextStyle(color: palette.textSecondary, fontSize: 13),
                        ),
                      ),
                    ),
                  ] else
                    const SizedBox(height: 24),
                  const SizedBox(height: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 56),
                    child: ElevatedButton(
                      onPressed: _isLoading ? null : _submit,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isDark ? const Color(0xFFFFFFFF) : palette.accent,
                        foregroundColor: isDark ? Colors.black : Colors.white,
                      ),
                      child: _isLoading
                          ? CircularProgressIndicator(
                              color: isDark ? Colors.black : Colors.white,
                            )
                          : Text(
                              _isLogin ? 'INICIAR SESIÓN' : 'CREAR CUENTA',
                              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextButton(
                    onPressed: _isLoading ? null : () => setState(() => _isLogin = !_isLogin),
                    child: Text(
                      _isLogin ? '¿No tienes cuenta? Regístrate aquí' : '¿Ya tienes cuenta? Inicia sesión',
                      style: TextStyle(color: palette.textSecondary),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
