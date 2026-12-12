import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart' show ValueNotifier, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../domain/models/user_model.dart';
import '../../data/repositories/auth_repository.dart';
import '../../../../core/services/push_notification_service.dart';
import '../../../../core/services/location_service.dart';
import '../../../admin/domain/services/modogps_service.dart';
import '../../../admin/presentation/providers/admin_provider.dart';
import '../../../admin/presentation/providers/cotizador_provider.dart';
import '../../../admin/presentation/providers/dispatch_draft_provider.dart';
import '../../../chat/domain/services/audio_voice_service.dart';
import '../../../trips/presentation/providers/trip_draft_provider.dart';

/// Contador global de época de sesión para reiniciar `ProviderScope` tras `signOut()` (`SEC-015`).
final ValueNotifier<int> appSessionEpoch = ValueNotifier<int>(0);

// ─── Firebase Auth state ──────────────────────────────────────────────────────

/// Escucha en tiempo real si hay un usuario conectado en FirebaseAuth.
final authStateProvider = StreamProvider<User?>((ref) {
  return FirebaseAuth.instance.authStateChanges();
});

/// Extrae el perfil real desde Firestore basado en el usuario conectado.
/// Aquí es donde se carga el vital 'idEmpresa' y el 'rol'.
final currentUserProfileProvider = StreamProvider<UserModel?>((ref) {
  final authUser = ref.watch(authStateProvider).value;

  if (authUser == null) {
    return Stream.value(null);
  }

  return FirebaseFirestore.instance
      .collection('usuarios')
      .doc(authUser.uid)
      .snapshots()
      .map((doc) {
    if (doc.exists && doc.data() != null) {
      return UserModel.fromMap(doc.data()!, doc.id);
    }
    return null;
  });
});

// ─── AuthService (Login / Logout) ────────────────────────────────────────────

final authServiceProvider = Provider<AuthService>((ref) {
  return AuthService(FirebaseAuth.instance, ref);
});

class AuthService {
  final FirebaseAuth _auth;
  final Ref _ref;

  AuthService(this._auth, this._ref);

  Future<void> signInWithEmail(String email, String password) async {
    await _auth.signInWithEmailAndPassword(email: email, password: password);
    await PushNotificationService.syncToken();
  }

  Future<UserCredential> signUpWithEmail(String email, String password) async {
    final cred = await _auth.createUserWithEmailAndPassword(
      email: email,
      password: password,
    );
    try {
      await cred.user?.sendEmailVerification();
    } catch (_) {
      // No bloquear el flujo de registro si falla el envío de correo de verificación
    }
    return cred;
  }

  Future<void> sendPasswordResetEmail(String email) async {
    await _auth.sendPasswordResetEmail(email: email.trim());
  }

  /// Cierre de sesión atómico multi-plataforma sin fugas cross-tenant (`SEC-015`, `ARQ-006`).
  Future<void> signOut() async {
    final currentUid = _auth.currentUser?.uid;
    final currentEmpresa =
        _ref.read(currentUserProfileProvider).value?.idEmpresa ?? '';

    // 1. Limpiar borradores (Dispatch solo en memoria para no tocar otros uids; Trip en memoria y disco)
    try {
      _ref.invalidate(dispatchDraftProvider);
    } catch (_) {}
    try {
      await _ref.read(tripDraftProvider.notifier).clearDraft();
    } catch (_) {}

    // 2. Resetear cachés en memoria de ModoGPS
    try {
      _ref.read(modoGpsServiceProvider).resetSession();
    } catch (_) {}

    // 3. Limpiar token FCM en Firestore ANTES de perder credenciales en `_auth.signOut()`
    try {
      await PushNotificationService.clearTokenFromFirestore(uid: currentUid);
    } catch (_) {}

    // 4. Limpieza exclusiva móvil (cada paso en try/catch individual para jamás abortar signOut)
    if (!kIsWeb) {
      try {
        await LocationService.stopTracking();
      } catch (_) {}
      try {
        await LocationService.stopKeepAlive();
      } catch (_) {}
      try {
        await LocationService.clearSessionPrefs();
      } catch (_) {}
      if (currentEmpresa.isNotEmpty) {
        try {
          await PushNotificationService.unsubscribeFromCompanyAnnouncements(
            currentEmpresa,
          );
        } catch (_) {}
      }
      try {
        await AudioVoiceService.clearTempAudioFiles();
      } catch (_) {}
    }

    // 5. Cerrar sesión en Firebase Auth
    await _auth.signOut();

    // 6. Invalidar explícitamente providers de sesión/tenant
    void safeInvalidate(void Function() fn) {
      try {
        fn();
      } catch (_) {}
    }

    safeInvalidate(() => _ref.invalidate(cotizadorFormProvider));
    safeInvalidate(() => _ref.invalidate(ziyuConciliationProvider));
    safeInvalidate(() => _ref.invalidate(operationalChatProvider));
    safeInvalidate(() => _ref.invalidate(aiAnalysisResultProvider));
    safeInvalidate(() => _ref.invalidate(modoGpsServiceProvider));
    safeInvalidate(() => _ref.invalidate(dispatchDraftProvider));
    safeInvalidate(() => _ref.invalidate(tripDraftProvider));
    safeInvalidate(() => _ref.invalidate(selectedMonthProvider));
    safeInvalidate(() => _ref.invalidate(selectedVehicleProvider));

    // Limpieza best-effort de caché local de Firestore (no bloqueante si hay streams aún cerrándose)
    try {
      await FirebaseFirestore.instance.clearPersistence();
    } catch (_) {}

    // Renovar ProviderScope en main.dart para garantizar estado 100% limpio
    appSessionEpoch.value++;
  }
}

// ─── AuthRepository (Onboarding / Invitaciones) ───────────────────────────────

/// Repositorio para las operaciones de registro y gestión de invitaciones.
final authRepositoryProvider = Provider<AuthRepository>((ref) {
  return AuthRepository();
});
