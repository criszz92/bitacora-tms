import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:ota_update/ota_update.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/app_branding.dart';
import '../utils/app_logger.dart';

/// Información de actualización remota verificada (`SEC-013`).
class AppUpdateInfo {
  final int latestBuildNumber;
  final String latestVersionName;
  final String apkUrl;
  final String releaseNotes;
  final bool mandatory;
  final String? sha256;
  final String? packageId;

  const AppUpdateInfo({
    required this.latestBuildNumber,
    required this.latestVersionName,
    required this.apkUrl,
    required this.releaseNotes,
    this.mandatory = false,
    this.sha256,
    this.packageId,
  });
}

/// Estado de progreso de descarga OTA.
class UpdateProgress {
  final OtaStatus status;
  final String progress; // "0" a "100"
  final String? detailText;

  const UpdateProgress({
    required this.status,
    required this.progress,
    this.detailText,
  });
}

/// Servicio que gestiona la verificación criptográfica e instalación OTA del APK en Android.
class AppUpdateService {
  static const String _collection = 'app_version';
  static const String _docId = 'android_driver';
  static const String _prefKeyPostponedBuild = 'postponed_update_build';
  static const String _prefKeyPostponedDate = 'postponed_update_date';
  static const String _prefKeyLastCheckMs = 'last_update_check_ms';
  static const Duration checkTtl = Duration(hours: 6);

  static final RegExp _sha256HexPattern = RegExp(r'^[0-9a-f]{64}$');
  static final RegExp _ipv4LiteralPattern = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');

  static bool _isChecking = false;
  static bool _isDialogOpen = false;
  static bool _promptShownInSession = false;

  /// Caché en memoria de hashes verificados por URL para que diálogos que
  /// invocan `executeOtaUpdate(url)` sin parámetro explícito reciban el SHA-256 verificado.
  static final Map<String, String> _verifiedSha256ByUrl = <String, String>{};

  /// Valida que [url] use exclusivamente `https://`, pertenezca a la allowlist oficial
  /// de hosts y rutas del proyecto, y rechaza `http://`, IPs literales, credenciales embebidas,
  /// `file://`, `javascript:` y dominios arbitrarios (`SEC-013`).
  static bool isAllowedOtaUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty || RegExp(r'[\s\x00-\x1F\x7F]').hasMatch(trimmed)) {
      return false;
    }

    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.scheme.toLowerCase() != 'https') {
      return false;
    }
    if (uri.userInfo.isNotEmpty) return false;
    if (uri.hasPort && uri.port != 443) return false;

    final host = uri.host.toLowerCase();
    if (host.isEmpty) return false;

    // Bloquear direcciones IP literales (IPv4 / IPv6)
    if (_ipv4LiteralPattern.hasMatch(host) ||
        host.contains(':') ||
        InternetAddress.tryParse(host) != null) {
      return false;
    }

    if (!AppBranding.otaAllowedHosts.contains(host)) {
      return false;
    }

    final path = uri.path;
    if (path.isEmpty || path == '/' || path.contains('..')) {
      return false;
    }

    if (host == 'github.com') {
      final lowerPath = path.toLowerCase();
      return AppBranding.otaAllowedGithubPathPrefixes.any(
        (prefix) => lowerPath.startsWith(prefix),
      );
    }

    if (host == 'firebasestorage.googleapis.com') {
      final lowerPath = path.toLowerCase();
      return AppBranding.otaAllowedStorageBucketPrefixes.any(
        (prefix) => lowerPath.startsWith('/v0/b/$prefix'),
      );
    }

    if (host == 'storage.googleapis.com') {
      final lowerPath = path.toLowerCase();
      return AppBranding.otaAllowedStorageBucketPrefixes.any(
        (prefix) => lowerPath.startsWith('/$prefix'),
      );
    }

    // objects.githubusercontent.com / release-assets.githubusercontent.com
    return path.length > 1;
  }

  /// Normaliza un hash SHA-256 (trim + minúsculas) y retorna `null` si no cumple 64 hex chars.
  static String? normalizeSha256(String? rawSha256) {
    if (rawSha256 == null) return null;
    final normalized = rawSha256.trim().toLowerCase();
    if (!_sha256HexPattern.hasMatch(normalized)) return null;
    return normalized;
  }

  /// Indica si [rawSha256] tiene formato hexadecimal SHA-256 válido (64 caracteres hex).
  static bool isValidSha256Hex(String? rawSha256) => normalizeSha256(rawSha256) != null;

  /// Calcula el hash SHA-256 hexadecimal en minúsculas de [bytes].
  static String computeSha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

  /// Comparación en tiempo constante de dos hashes hexadecimales del mismo largo.
  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  /// Verifica criptográficamente que [bytes] coincidan exactamente con [expectedSha256]
  /// (insensible a mayúsculas y espacios externos; rechaza hashes vacíos o mal formados).
  static bool verifyApkSha256(List<int> bytes, String expectedSha256) {
    final normalizedExpected = normalizeSha256(expectedSha256);
    if (normalizedExpected == null) return false;
    final actual = computeSha256Hex(bytes);
    return _constantTimeEquals(actual, normalizedExpected);
  }

  /// Verifica un archivo APK ya descargado en disco en streaming sin cargarlo completo en RAM.
  /// Si el hash es inválido o no coincide, elimina el archivo del disco de inmediato (`deleteOnMismatch`).
  static Future<bool> verifyDownloadedApkFile(
    File file,
    String expectedSha256, {
    bool deleteOnMismatch = true,
  }) async {
    Future<void> safeDelete() async {
      if (!deleteOnMismatch) return;
      try {
        if (await file.exists()) {
          await file.delete();
        }
      } catch (e) {
        AppLogger.e('[AppUpdateService] No se pudo eliminar APK no verificado', e);
      }
    }

    final normalizedExpected = normalizeSha256(expectedSha256);
    if (normalizedExpected == null) {
      await safeDelete();
      return false;
    }

    try {
      if (!await file.exists()) return false;
      final digest = await sha256.bind(file.openRead()).first;
      final actual = digest.toString().toLowerCase();
      final matched = _constantTimeEquals(actual, normalizedExpected);
      if (!matched) {
        await safeDelete();
      }
      return matched;
    } catch (e) {
      AppLogger.e('[AppUpdateService] Error calculando SHA-256 de APK en disco', e);
      await safeDelete();
      return false;
    }
  }

  /// Helper puro para evaluar si se debe omitir la verificación automática
  /// por estar dentro de la ventana TTL de 6 horas.
  static bool shouldSkipCheck({
    required int? lastCheckEpochMs,
    required DateTime now,
    Duration ttl = checkTtl,
    bool force = false,
  }) {
    if (force || lastCheckEpochMs == null) return false;
    final lastCheck = DateTime.fromMillisecondsSinceEpoch(lastCheckEpochMs);
    final elapsed = now.difference(lastCheck);
    if (elapsed.isNegative) return false;
    return elapsed < ttl;
  }

  /// Ejecuta el diálogo de actualización evitando apilamiento si ya hay uno abierto
  /// o ya se mostró durante la sesión actual (salvo invocación manual con [force]).
  static Future<void> runGuardedDialog(
    Future<void> Function() showDialogFn, {
    bool force = false,
  }) async {
    if (_isDialogOpen) return;
    if (!force && _promptShownInSession) return;
    _isDialogOpen = true;
    _promptShownInSession = true;
    try {
      await showDialogFn();
    } finally {
      _isDialogOpen = false;
    }
  }

  @visibleForTesting
  static void resetSessionGuardsForTesting() {
    _isChecking = false;
    _isDialogOpen = false;
    _promptShownInSession = false;
    _verifiedSha256ByUrl.clear();
  }

  /// Parsea y valida un documento `app_version/android_driver` exigiendo HTTPS en allowlist,
  /// `sha256` obligatorio de 64 hex chars y `packageId` compatible (`cl.heirlog.tms`).
  @visibleForTesting
  static AppUpdateInfo? parseAndValidateRemoteRelease(Map<String, dynamic> data) {
    final latestBuild = (data['buildNumber'] as num?)?.toInt() ?? 0;
    final latestName = (data['versionName'] ?? data['version'])?.toString().trim() ?? '';
    final apkUrl = data['apkUrl']?.toString().trim() ?? '';
    final rawSha256 = data['sha256']?.toString();
    final packageId = data['packageId']?.toString().trim();
    final notes = data['releaseNotes']?.toString().trim();
    final mandatory = data['mandatory'] == true;

    if (latestBuild <= 0 || apkUrl.isEmpty) {
      return null;
    }
    if (!isAllowedOtaUrl(apkUrl)) {
      AppLogger.e('[AppUpdateService] URL OTA rechazada por política de allowlist HTTPS.');
      return null;
    }
    final normalizedSha256 = normalizeSha256(rawSha256);
    if (normalizedSha256 == null) {
      AppLogger.e('[AppUpdateService] Release OTA rechazada: falta sha256 válido (64 hex).');
      return null;
    }
    if (packageId != null &&
        packageId.isNotEmpty &&
        packageId != AppBranding.androidPackageId) {
      AppLogger.e('[AppUpdateService] Release OTA rechazada por packageId incompatible.');
      return null;
    }

    _verifiedSha256ByUrl[apkUrl] = normalizedSha256;

    return AppUpdateInfo(
      latestBuildNumber: latestBuild,
      latestVersionName: latestName.isNotEmpty ? latestName : '1.0.0',
      apkUrl: apkUrl,
      releaseNotes: (notes != null && notes.isNotEmpty)
          ? notes
          : 'Mejoras de estabilidad y rendimiento.',
      mandatory: mandatory,
      sha256: normalizedSha256,
      packageId: packageId ?? AppBranding.androidPackageId,
    );
  }

  /// Obtiene la última versión oficial verificada en Firestore (utilizado también desde Web
  /// para entregar el enlace oficial sin URLs hardcodeadas legacy).
  static Future<AppUpdateInfo?> fetchLatestVerifiedRelease({
    FirebaseFirestore? firestore,
  }) async {
    try {
      final db = firestore ?? FirebaseFirestore.instance;
      final snap = await db.collection(_collection).doc(_docId).get();
      if (!snap.exists || snap.data() == null) return null;
      return parseAndValidateRemoteRelease(snap.data()!);
    } catch (e) {
      AppLogger.e('[AppUpdateService] Error leyendo última release oficial', e);
      return null;
    }
  }

  /// Comprueba si existe una versión más nueva y verificada en Firestore.
  /// [ignorePostponed]: Si es true (ej: desde "Buscar Actualizaciones" manual), ignora si el chofer pulsó "Más Tarde".
  /// [force]: Si es true, omite el TTL de 6 horas y el guard de sesión ya mostrada.
  static Future<AppUpdateInfo?> checkForUpdate({
    bool ignorePostponed = false,
    bool force = false,
  }) async {
    // Solo aplica para Android nativo (guarda explícita iOS/Web)
    if (kIsWeb || !Platform.isAndroid) return null;
    if (_isChecking || _isDialogOpen) return null;
    if (!force && _promptShownInSession) return null;

    _isChecking = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now();
      final lastCheckMs = prefs.getInt(_prefKeyLastCheckMs);
      if (shouldSkipCheck(
        lastCheckEpochMs: lastCheckMs,
        now: now,
        force: force,
      )) {
        return null;
      }

      final snap = await FirebaseFirestore.instance.collection(_collection).doc(_docId).get();
      await prefs.setInt(_prefKeyLastCheckMs, now.millisecondsSinceEpoch);

      if (!snap.exists || snap.data() == null) return null;

      final verifiedRelease = parseAndValidateRemoteRelease(snap.data()!);
      if (verifiedRelease == null) return null;

      final packageInfo = await PackageInfo.fromPlatform();
      final currentBuild = int.tryParse(packageInfo.buildNumber) ?? 1;

      if (verifiedRelease.latestBuildNumber > currentBuild) {
        if (!verifiedRelease.mandatory && !ignorePostponed && !force) {
          final isPostponed = await _isUpdatePostponed(verifiedRelease.latestBuildNumber);
          if (isPostponed) {
            AppLogger.d('[AppUpdateService] Actualización no crítica pospuesta por el usuario.');
            return null;
          }
        }
        return verifiedRelease;
      }
    } catch (e) {
      AppLogger.e('[AppUpdateService] Error al verificar versión', e);
    } finally {
      _isChecking = false;
    }
    return null;
  }

  /// Guarda que el usuario pospuso la actualización durante el día.
  static Future<void> postponeUpdate(int buildNumber) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_prefKeyPostponedBuild, buildNumber);
    await prefs.setString(_prefKeyPostponedDate, DateTime.now().toIso8601String().substring(0, 10));
  }

  /// Verifica si el usuario ya pospuso esta versión en el mismo día.
  static Future<bool> _isUpdatePostponed(int buildNumber) async {
    final prefs = await SharedPreferences.getInstance();
    final savedBuild = prefs.getInt(_prefKeyPostponedBuild);
    final savedDate = prefs.getString(_prefKeyPostponedDate);
    final today = DateTime.now().toIso8601String().substring(0, 10);

    return savedBuild == buildNumber && savedDate == today;
  }

  /// Limpia del almacenamiento interno cualquier APK corrupto o rechazado tras fallo SHA-256.
  static Future<void> _cleanupCorruptedOtaFile(String filename) async {
    if (kIsWeb) return;
    try {
      final supportDir = await getApplicationSupportDirectory();
      final otaFile = File('${supportDir.path}${Platform.pathSeparator}ota_update${Platform.pathSeparator}$filename');
      if (await otaFile.exists()) {
        await otaFile.delete();
        AppLogger.d('[AppUpdateService] APK corrupto eliminado de disco tras fallo de verificación.');
      }
    } catch (e) {
      AppLogger.e('[AppUpdateService] Error limpiando APK corrupto', e);
    }
  }

  /// Inicia la descarga e instalación OTA del APK en Android con validación estricta
  /// de URL (HTTPS + allowlist) y verificación criptográfica SHA-256 obligatoria (`SEC-013`).
  static Stream<UpdateProgress> executeOtaUpdate(
    String apkUrl, {
    String? expectedSha256,
  }) async* {
    if (!isAllowedOtaUrl(apkUrl)) {
      AppLogger.e('[AppUpdateService] Descarga OTA bloqueada: URL fuera de allowlist HTTPS.');
      yield const UpdateProgress(
        status: OtaStatus.DOWNLOAD_ERROR,
        progress: '0',
        detailText:
            'Descarga bloqueada por seguridad: la URL no pertenece al canal HTTPS oficial de HEIRLOG TMS.',
      );
      return;
    }

    final resolvedSha256 = normalizeSha256(expectedSha256 ?? _verifiedSha256ByUrl[apkUrl.trim()]);
    if (resolvedSha256 == null) {
      AppLogger.e('[AppUpdateService] Descarga OTA bloqueada: falta hash SHA-256 oficial.');
      yield const UpdateProgress(
        status: OtaStatus.CHECKSUM_ERROR,
        progress: '0',
        detailText:
            'Actualización bloqueada: falta huella criptográfica SHA-256 oficial para validar el APK.',
      );
      return;
    }

    if (kIsWeb || !Platform.isAndroid) {
      yield const UpdateProgress(
        status: OtaStatus.INTERNAL_ERROR,
        progress: '0',
        detailText: 'La actualización OTA de APK está disponible exclusivamente en Android.',
      );
      return;
    }

    try {
      final stream = OtaUpdate().execute(
        apkUrl.trim(),
        destinationFilename: AppBranding.otaApkFilename,
        sha256checksum: resolvedSha256,
        usePackageInstaller: true,
      );
      await for (final event in stream) {
        if (event.status == OtaStatus.CHECKSUM_ERROR) {
          await _cleanupCorruptedOtaFile(AppBranding.otaApkFilename);
          yield const UpdateProgress(
            status: OtaStatus.CHECKSUM_ERROR,
            progress: '0',
            detailText:
                'El archivo descargado no coincide con el SHA-256 oficial y fue eliminado por seguridad.',
          );
          return;
        }
        if (event.status == OtaStatus.DOWNLOAD_ERROR) {
          await _cleanupCorruptedOtaFile(AppBranding.otaApkFilename);
        }
        yield UpdateProgress(
          status: event.status,
          progress: event.value ?? '0',
        );
      }
    } catch (e) {
      AppLogger.e('[AppUpdateService] Error durante descarga OTA', e);
      await _cleanupCorruptedOtaFile(AppBranding.otaApkFilename);
      yield const UpdateProgress(
        status: OtaStatus.INTERNAL_ERROR,
        progress: '0',
        detailText: 'No se pudo completar la descarga verificada del paquete.',
      );
    }
  }

  /// Publica o actualiza el registro de la versión oficial en Firestore (solo SUPER_ADMIN).
  /// Exige URL HTTPS oficial y hash `sha256` válido de 64 caracteres hexadecimales.
  static Future<void> publishAppVersion({
    required int buildNumber,
    required String versionName,
    required String apkUrl,
    required String releaseNotes,
    bool mandatory = false,
    String? sha256,
    String packageId = AppBranding.androidPackageId,
  }) async {
    if (!isAllowedOtaUrl(apkUrl)) {
      throw ArgumentError(
        'La URL del APK debe usar HTTPS y pertenecer a la allowlist oficial de HEIRLOG TMS.',
      );
    }
    final normalizedSha256 = normalizeSha256(sha256);
    if (normalizedSha256 == null) {
      throw ArgumentError(
        'Se requiere un hash SHA-256 válido (64 caracteres hexadecimales) para publicar una actualización OTA.',
      );
    }
    if (packageId.trim() != AppBranding.androidPackageId) {
      throw ArgumentError(
        'El packageId debe coincidir con ${AppBranding.androidPackageId}.',
      );
    }

    await FirebaseFirestore.instance.collection(_collection).doc(_docId).set({
      'buildNumber': buildNumber,
      'version': versionName,
      'versionName': versionName,
      'apkUrl': apkUrl.trim(),
      'sha256': normalizedSha256,
      'packageId': AppBranding.androidPackageId,
      'releaseNotes': releaseNotes,
      'mandatory': mandatory,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }
}
