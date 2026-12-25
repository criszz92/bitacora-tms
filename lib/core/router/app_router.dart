import '../theme/app_theme.dart';
import '../../features/driver/presentation/screens/driver_profile_screen.dart';
import '../../features/chat/presentation/screens/fleet_chat_screen.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../features/driver/presentation/screens/driver_dashboard_screen.dart';
import '../../features/admin/presentation/screens/admin_dashboard_screen.dart';
import '../../features/trips/presentation/screens/expense_form_screen.dart';
import '../../features/trips/presentation/screens/trip_form_screen.dart';
import '../../features/trips/presentation/screens/retro_trip_form_screen.dart';
import '../../features/driver/presentation/screens/viaticos_request_screen.dart';
import '../../features/auth/presentation/screens/login_screen.dart';
import '../../features/auth/presentation/screens/register_profile_screen.dart';
import '../../features/driver/presentation/screens/monthly_summary_screen.dart';
import '../../features/auth/domain/models/user_model.dart';
import '../../features/auth/presentation/providers/auth_provider.dart';

typedef _RouterNavKey = ({
  bool authLoading,
  String? uid,
  bool profileLoading,
  bool profileError,
  bool profileExists,
  String? idEmpresa,
  String? rol,
  bool isActiveAccount,
});

_RouterNavKey _buildRouterNavKey(
  AsyncValue<User?> authState,
  AsyncValue<UserModel?> userProfileAsync,
) {
  final profile = userProfileAsync.value;
  return (
    authLoading: authState.isLoading,
    uid: authState.value?.uid,
    profileLoading: userProfileAsync.isLoading,
    profileError: userProfileAsync.hasError,
    profileExists: profile != null,
    idEmpresa: profile?.idEmpresa,
    rol: profile?.rol,
    isActiveAccount: profile?.isActiveAccount ?? true,
  );
}

class _RouterRefreshNotifier extends ChangeNotifier {
  _RouterNavKey _lastKey;

  _RouterRefreshNotifier(this._lastKey);

  void updateIfChanged(_RouterNavKey nextKey) {
    if (nextKey == _lastKey) return;
    _lastKey = nextKey;
    notifyListeners();
  }
}

final appRouterProvider = Provider<GoRouter>((ref) {
  final refreshNotifier = _RouterRefreshNotifier(
    _buildRouterNavKey(
      ref.read(authStateProvider),
      ref.read(currentUserProfileProvider),
    ),
  );

  void syncNavigationKey() {
    refreshNotifier.updateIfChanged(
      _buildRouterNavKey(
        ref.read(authStateProvider),
        ref.read(currentUserProfileProvider),
      ),
    );
  }

  ref.listen<AsyncValue<User?>>(authStateProvider, (_, _) {
    syncNavigationKey();
  });
  ref.listen<AsyncValue<UserModel?>>(currentUserProfileProvider, (_, _) {
    syncNavigationKey();
  });

  final router = GoRouter(
    initialLocation: '/login',
    refreshListenable: refreshNotifier,
    redirect: (context, state) {
      final authState = ref.read(authStateProvider);
      final userProfileAsync = ref.read(currentUserProfileProvider);
      final isAuth = authState.value != null;
      final isLoggingIn = state.matchedLocation == '/login';

      // 1. Si Firebase Auth está cargando, esperamos.
      if (authState.isLoading) return null;

      // 2. Si no hay sesión y trata de ir a cualquier lado, va a login.
      if (!isAuth && !isLoggingIn) return '/login';

      // 3. Si hay sesión iniciada, evaluamos el ROL.
      if (isAuth) {
        // Esperamos a que el perfil se descargue de Firestore
        if (userProfileAsync.isLoading) return null;

        // SEC-017 / ARQ-006: ante error de red o lectura, NUNCA redirigir a /register-profile
        if (userProfileAsync.hasError) {
          return state.matchedLocation == '/profile-error'
              ? null
              : '/profile-error';
        }

        final user = userProfileAsync.value;
        final isRegisteringProfile = state.matchedLocation == '/register-profile';
        final hasCompleteProfile =
            user != null && user.idEmpresa.trim().isNotEmpty;

        // Si está autenticado pero NO tiene documento completo con idEmpresa en Firestore
        if (!hasCompleteProfile) {
          if (!isRegisteringProfile) return '/register-profile';
          return null; // Si ya está en la pantalla de registro, lo dejamos ahí
        }

        final isAccountDisabledRoute = state.matchedLocation == '/account-disabled';

        // SEC-004: bloquear acceso en cliente a cuentas desactivadas o desvinculadas
        if (!user.isActiveAccount) {
          return isAccountDisabledRoute ? null : '/account-disabled';
        }

        // Si TIENE perfil completo y activo pero intenta ir a /register-profile, /profile-error o /account-disabled
        if (isRegisteringProfile ||
            state.matchedLocation == '/profile-error' ||
            isAccountDisabledRoute) {
          return (user.rol == 'ADMIN' || user.rol == 'SUPER_ADMIN' || user.isSuperAdmin)
              ? (kIsWeb ? '/admin' : '/driver')
              : '/driver';
        }

        final isDriverPath = state.matchedLocation.startsWith('/driver') || 
                             state.matchedLocation.startsWith('/add-expense') || 
                             state.matchedLocation == '/add-trip' || 
                             state.matchedLocation == '/retro-trip' || 
                             state.matchedLocation == '/viaticos-request' || 
                             state.matchedLocation == '/monthly-summary' ||
                             state.matchedLocation == '/fleet-chat';
        final isAdminPath = state.matchedLocation.startsWith('/admin');

        // REGLAS ESTRICTAS DE ROL
        if (user.rol == 'ADMIN' || user.rol == 'SUPER_ADMIN' || user.isSuperAdmin) {
          // El Admin (Dueño de camión) tiene acceso total a ambos mundos.
          if (!isAdminPath && !isDriverPath) {
            // Si está en la Web (Computador), lo enviamos al Dashboard Administrativo.
            // Si está en la APK (Celular), lo enviamos directo al Dashboard de Chofer.
            return kIsWeb ? '/admin' : '/driver';
          }
        } else {
          // El Chofer NUNCA puede entrar a rutas de admin
          if (!isDriverPath) return '/driver';
        }
      }

      return null;
    },
    routes: [
      GoRoute(
        path: '/login',
        builder: (context, state) => const LoginScreen(),
      ),
      GoRoute(
        path: '/register-profile',
        builder: (context, state) => const RegisterProfileScreen(),
      ),
      GoRoute(
        path: '/profile-error',
        builder: (context, state) => const _ProfileLoadErrorScreen(),
      ),
      GoRoute(
        path: '/account-disabled',
        builder: (context, state) => const _AccountDisabledScreen(),
      ),
      GoRoute(
        path: '/driver',
        builder: (context, state) => const DriverDashboardScreen(),
      ),
      GoRoute(
        path: '/admin',
        builder: (context, state) => const AdminDashboardScreen(),
      ),
      GoRoute(
        path: '/add-expense',
        builder: (context, state) {
          final type = state.uri.queryParameters['type'];
          return ExpenseFormScreen(initialType: type);
        },
      ),
      GoRoute(
        path: '/viaticos-request',
        builder: (context, state) => const ViaticosRequestScreen(),
      ),
      GoRoute(
        path: '/add-trip',
        builder: (context, state) {
          final tipo = state.uri.queryParameters['tipo'] ?? 'operativo';
          return TripFormScreen(
            initialTipoMovimiento: tipo,
          );
        },
      ),
      GoRoute(
        path: '/retro-trip',
        builder: (context, state) => const RetroTripFormScreen(),
      ),
      GoRoute(
        path: '/fleet-chat',
        builder: (context, state) => const FleetChatScreen(),
      ),
      GoRoute(
        path: '/driver-profile',
        builder: (context, state) => const DriverProfileScreen(),
      ),
      GoRoute(
        path: '/monthly-summary',
        builder: (context, state) {
          final currentUser = ref.read(currentUserProfileProvider).value;
          final isAdmin =
              currentUser?.rol == 'ADMIN' || currentUser?.rol == 'SUPER_ADMIN';
          final queryUserId = state.uri.queryParameters['userId'];
          final effectiveUserId = isAdmin ? queryUserId : currentUser?.uid;
          return MonthlySummaryScreen(userId: effectiveUserId);
        },
      ),
    ],
  );

  ref.onDispose(() {
    router.dispose();
    refreshNotifier.dispose();
  });

  return router;
});

/// Pantalla de recuperación ante errores de red/lectura del perfil (`SEC-017`, `ARQ-006`).
class _ProfileLoadErrorScreen extends ConsumerWidget {
  const _ProfileLoadErrorScreen();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.heirlogColors;
    return Scaffold(
      backgroundColor: colors.scaffoldBg,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.wifi_off_rounded,
                    size: 64,
                    color: colors.accent,
                  ),
                  const SizedBox(height: 20),
                  Text(
                    'No pudimos cargar tu perfil',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                      color: colors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Verifica tu conexión a internet e intenta nuevamente. Tu cuenta sigue intacta.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: colors.textSecondary, fontSize: 14, height: 1.45),
                  ),
                  const SizedBox(height: 28),
                  SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: colors.accent,
                        foregroundColor: colors.onAccent,
                      ),
                      onPressed: () {
                        ref.invalidate(currentUserProfileProvider);
                      },
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text(
                        'REINTENTAR',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextButton.icon(
                    onPressed: () async {
                      await ref.read(authServiceProvider).signOut();
                    },
                    icon: Icon(Icons.logout_rounded, color: colors.danger),
                    label: Text(
                      'Cerrar sesión',
                      style: TextStyle(color: colors.danger),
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

/// Pantalla de bloqueo visual para cuentas desactivadas o desvinculadas (`SEC-004`).
class _AccountDisabledScreen extends ConsumerWidget {
  const _AccountDisabledScreen();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.heirlogColors;
    return Scaffold(
      backgroundColor: colors.scaffoldBg,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.block_rounded,
                    size: 64,
                    color: colors.danger,
                  ),
                  const SizedBox(height: 20),
                  Text(
                    'Cuenta desactivada',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                      color: colors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Tu cuenta se encuentra desactivada. Contacta al administrador de tu empresa.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: colors.textSecondary, fontSize: 14, height: 1.45),
                  ),
                  const SizedBox(height: 28),
                  SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: colors.danger,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () async {
                        await ref.read(authServiceProvider).signOut();
                      },
                      icon: const Icon(Icons.logout_rounded),
                      label: const Text(
                        'Cerrar sesión',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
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
