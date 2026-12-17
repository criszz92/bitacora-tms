import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import '../../../../core/utils/app_logger.dart';

final audioVoiceServiceProvider = Provider<AudioVoiceService>((ref) {
  final service = AudioVoiceService();
  ref.onDispose(service.dispose);
  return service;
});

class AudioVoiceService {
  /// Límite estricto de duración PTT (`PRF-004`).
  static const Duration maxDuration = Duration(seconds: 30);
  static const int maxDurationSeconds = 30;

  /// Tope estricto del payload Base64 (`<= 100 KB`) para proteger Plan Spark y límite 1 MiB (`PRF-004`).
  static const int maxBase64Bytes = 100 * 1024;

  /// Buckets de Firebase Storage autorizados del proyecto (`SEC-023`).
  static const Set<String> defaultAllowedStorageBuckets = {
    'bitacora-tms.firebasestorage.app',
    'bitacora-tms.appspot.com',
  };

  AudioRecorder? _audioRecorder;
  AudioPlayer? _audioPlayer;
  StreamSubscription<PlayerState>? _playbackCompleteSub;
  Timer? _maxDurationTimer;

  final Future<Directory> Function() _tempDirProvider;
  final Set<String> _allowedBuckets;
  final bool _forceWebMode;

  bool _isRecording = false;
  bool _disposed = false;
  String? _currentRecordingPath;
  String? _activePlaybackFilePath;
  DateTime? _recordingStartTime;
  ({File? file, int durationSec})? _autoStoppedResult;

  AudioVoiceService({
    AudioRecorder? recorder,
    AudioPlayer? player,
    Future<Directory> Function()? tempDirProvider,
    Set<String>? allowedStorageBuckets,
    bool? forceWebMode,
  })  : _audioRecorder = recorder,
        _audioPlayer = player,
        _tempDirProvider = tempDirProvider ?? getTemporaryDirectory,
        _allowedBuckets = allowedStorageBuckets ?? defaultAllowedStorageBuckets,
        _forceWebMode = forceWebMode ?? kIsWeb;

  bool get isRecording => _isRecording;
  bool get isDisposed => _disposed;
  String? get activePlaybackFilePath => _activePlaybackFilePath;

  AudioRecorder get _recorder => _audioRecorder ??= AudioRecorder();
  AudioPlayer get player => _audioPlayer ??= AudioPlayer();

  /// Valida si una URL remota cumple `SEC-023` (estrictamente `https://` y host/bucket Firebase Storage autorizado).
  static bool isAllowedRemoteAudioUrl(
    String rawUrl, {
    Set<String> allowedBuckets = defaultAllowedStorageBuckets,
  }) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || !uri.hasAuthority) return false;
    if (uri.scheme.toLowerCase() != 'https') return false;
    if (uri.userInfo.isNotEmpty) return false;

    final host = uri.host.toLowerCase();
    final path = uri.path;
    final normalizedBuckets = allowedBuckets.map((b) => b.toLowerCase()).toSet();

    if (host == 'firebasestorage.googleapis.com') {
      // Formato oficial Firebase Storage: /v0/b/<bucket>/o/...
      for (final bucket in normalizedBuckets) {
        if (path.toLowerCase().startsWith('/v0/b/$bucket/o/')) {
          return true;
        }
      }
      return false;
    }

    if (host == 'storage.googleapis.com') {
      // Formato directo GCS: /<bucket>/...
      for (final bucket in normalizedBuckets) {
        if (path.toLowerCase().startsWith('/$bucket/')) {
          return true;
        }
      }
      return false;
    }

    // Host directo del bucket configurado (p.ej. <bucket>.firebasestorage.app)
    if (normalizedBuckets.contains(host) && path.length > 1) {
      return true;
    }

    return false;
  }

  /// Lanza [ArgumentError] si [rawUrl] intenta `http://` o apunta a un host no autorizado (`SEC-023`).
  static void assertAllowedRemoteAudioUrl(
    String rawUrl, {
    Set<String> allowedBuckets = defaultAllowedStorageBuckets,
  }) {
    if (!isAllowedRemoteAudioUrl(rawUrl, allowedBuckets: allowedBuckets)) {
      throw ArgumentError(
        'URL de audio rechazada por seguridad (SEC-023): solo se permite HTTPS desde el bucket autorizado de Firebase Storage.',
      );
    }
  }

  /// Detecta si [source] representa una URL con esquema (`http://`, `https://`, `file://`, etc.).
  static bool _looksLikeUrl(String source) {
    final trimmed = source.trim().toLowerCase();
    return trimmed.contains('://') ||
        trimmed.startsWith('http:') ||
        trimmed.startsWith('https:') ||
        trimmed.startsWith('file:') ||
        trimmed.startsWith('ftp:');
  }

  /// Valida duración (`1..30 s`) y tamaño máximo del payload Base64 (`<= 100 KB`) (`PRF-004`).
  static void validateAudioPayload({
    required String base64Payload,
    required int durationSec,
  }) {
    if (durationSec < 1 || durationSec > maxDurationSeconds) {
      throw ArgumentError(
        'Duración de audio PTT fuera de rango ($durationSec s). El máximo permitido es $maxDurationSeconds segundos.',
      );
    }
    if (base64Payload.isEmpty) {
      throw ArgumentError('El audio PTT está vacío.');
    }
    if (base64Payload.length > maxBase64Bytes) {
      final kb = (base64Payload.length / 1024.0).toStringAsFixed(1);
      throw ArgumentError(
        'El audio PTT pesa $kb KB y excede el máximo permitido de 100 KB (límite Spark).',
      );
    }
  }

  /// Codifica un archivo temporal de audio a Base64, valida duración/tamaño (`<= 30 s`, `<= 100 KB`)
  /// y elimina inmediatamente el archivo temporal en un bloque `finally` (`PRF-004`).
  Future<String> encodeAndValidateAudioFile(
    File audioFile, {
    required int durationSec,
    bool deleteAfterEncode = true,
  }) async {
    try {
      if (durationSec < 1 || durationSec > maxDurationSeconds) {
        throw ArgumentError(
          'Duración de audio PTT fuera de rango ($durationSec s). El máximo permitido es $maxDurationSeconds segundos.',
        );
      }
      final bytes = await audioFile.readAsBytes();
      final base64Audio = base64Encode(bytes);
      validateAudioPayload(
        base64Payload: base64Audio,
        durationSec: durationSec,
      );
      return base64Audio;
    } finally {
      if (deleteAfterEncode) {
        await deleteTempFile(audioFile);
      }
    }
  }

  /// Elimina de forma segura un archivo temporal local (ignorado en Web o si ya no existe).
  static Future<void> deleteTempFile(File? file) async {
    if (kIsWeb || file == null) return;
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  Future<void> _deleteTempPath(String? path) async {
    if (_forceWebMode || path == null || path.isEmpty) return;
    try {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  /// Inicia la grabación del audio en AAC-LC a 16 kbps mono con corte automático estricto a 30 s (`PRF-004`).
  Future<bool> startRecording({
    VoidCallback? onMaxDurationReached,
  }) async {
    try {
      if (_disposed || _forceWebMode) return false;
      if (_isRecording) return false;

      _autoStoppedResult = null;
      final hasPermission = await _recorder.hasPermission();
      if (!hasPermission) {
        AppLogger.d('Permiso de micrófono denegado');
        return false;
      }

      final tempDir = await _tempDirProvider();
      final filePath = '${tempDir.path}/PTT_${DateTime.now().millisecondsSinceEpoch}.m4a';

      // Configuración de máxima compresión de voz para respetar Plan Spark ($0):
      // AAC-LC 16 kbps mono 16 kHz -> 30 s ≈ 60-84 KB en Base64 (<= 100 KB).
      const config = RecordConfig(
        encoder: AudioEncoder.aacLc,
        bitRate: 16000,
        sampleRate: 16000,
        numChannels: 1,
      );

      await _recorder.start(config, path: filePath);
      _isRecording = true;
      _currentRecordingPath = filePath;
      _recordingStartTime = DateTime.now();

      _maxDurationTimer?.cancel();
      _maxDurationTimer = Timer(maxDuration, () {
        unawaited(_handleAutoMaxDurationReached(onMaxDurationReached));
      });
      return true;
    } catch (e) {
      AppLogger.e('Error al iniciar grabación', e);
      _maxDurationTimer?.cancel();
      _maxDurationTimer = null;
      _isRecording = false;
      final stalePath = _currentRecordingPath;
      _currentRecordingPath = null;
      await _deleteTempPath(stalePath);
      return false;
    }
  }

  Future<void> _handleAutoMaxDurationReached(VoidCallback? onMaxDurationReached) async {
    if (!_isRecording || _disposed) return;
    final res = await stopRecording();
    _autoStoppedResult = res;
    onMaxDurationReached?.call();
  }

  /// Consume el resultado si la grabación fue detenida automáticamente al alcanzar los 30 s.
  ({File? file, int durationSec})? takeAutoStoppedResult() {
    final res = _autoStoppedResult;
    _autoStoppedResult = null;
    return res;
  }

  /// Detiene la grabación, valida duración (`1..30 s`) y tamaño (`<= 100 KB` Base64) y
  /// borra de inmediato cualquier archivo temporal inválido o `< 1 s` (`PRF-004`).
  Future<({File? file, int durationSec})> stopRecording() async {
    _maxDurationTimer?.cancel();
    _maxDurationTimer = null;

    if (!_isRecording) {
      final cached = takeAutoStoppedResult();
      return cached ?? (file: null, durationSec: 0);
    }

    final fallbackPath = _currentRecordingPath;
    _isRecording = false;
    _currentRecordingPath = null;

    try {
      final path = await _recorder.stop() ?? fallbackPath;
      final rawDuration = _recordingStartTime != null
          ? DateTime.now().difference(_recordingStartTime!).inSeconds
          : 0;
      _recordingStartTime = null;
      final duration = rawDuration.clamp(0, maxDurationSeconds);

      if (path == null || path.isEmpty) {
        return (file: null, durationSec: 0);
      }

      if (duration < 1) {
        // PRF-004: borrar inmediatamente PTT_*.m4a si la grabación fue < 1 s
        await _deleteTempPath(path);
        return (file: null, durationSec: 0);
      }

      final file = File(path);
      if (!await file.exists()) {
        return (file: null, durationSec: 0);
      }

      // Validación temprana de tamaño Base64 <= 100 KB (evita arrastrar archivos sobredimensionados)
      final rawBytesLen = await file.length();
      final estimatedBase64Len = ((rawBytesLen + 2) ~/ 3) * 4;
      if (estimatedBase64Len > maxBase64Bytes) {
        await _deleteTempPath(path);
        throw ArgumentError(
          'El audio grabado supera el límite máximo de 100 KB en Base64 (máx. $maxDurationSeconds s).',
        );
      }

      return (file: file, durationSec: duration);
    } catch (e) {
      if (e is ArgumentError) rethrow;
      AppLogger.e('Error al detener grabación', e);
      await _deleteTempPath(fallbackPath);
      return (file: null, durationSec: 0);
    }
  }

  /// Cancela la grabación descartando y eliminando inmediatamente el archivo temporal `PTT_*.m4a`.
  Future<void> cancelRecording() async {
    _maxDurationTimer?.cancel();
    _maxDurationTimer = null;
    _autoStoppedResult = null;
    _recordingStartTime = null;

    final pathToClean = _currentRecordingPath;
    _currentRecordingPath = null;

    try {
      if (_isRecording) {
        _isRecording = false;
        final stoppedPath = await _recorder.stop();
        if (stoppedPath != null && stoppedPath != pathToClean) {
          await _deleteTempPath(stoppedPath);
        }
      }
    } catch (_) {
      _isRecording = false;
    } finally {
      await _deleteTempPath(pathToClean);
    }
  }

  /// Reproduce un audio desde URL HTTPS autorizada (`SEC-023`) o payload Base64 decodificado localmente.
  /// Limpia siempre el archivo temporal `playback_*.m4a` previo y al finalizar la reproducción (`PRF-004`).
  Future<void> playAudio(String audioSource) async {
    final trimmed = audioSource.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Fuente de audio vacía.');
    }

    if (_looksLikeUrl(trimmed)) {
      // SEC-023: Bloquear http:// y cualquier host fuera de la allowlist Firebase Storage ANTES de tocar el player
      assertAllowedRemoteAudioUrl(trimmed, allowedBuckets: _allowedBuckets);
      await _stopAndCleanPlayback();
      await player.setUrl(trimmed);
      await player.play();
      return;
    }

    if (_forceWebMode) {
      throw UnsupportedError('La reproducción de audio Base64 local requiere la app móvil.');
    }

    // Decodificación Base64 segura con limpieza garantizada del temporal `playback_*.m4a`
    Uint8List bytes;
    try {
      bytes = base64Decode(trimmed);
    } catch (e) {
      throw ArgumentError('El contenido de audio Base64 es inválido.');
    }

    await _stopAndCleanPlayback();

    final tempDir = await _tempDirProvider();
    final tempPath = '${tempDir.path}/playback_${DateTime.now().millisecondsSinceEpoch}.m4a';
    final tempFile = File(tempPath);
    try {
      await tempFile.writeAsBytes(bytes, flush: true);
      _activePlaybackFilePath = tempPath;

      await _playbackCompleteSub?.cancel();
      _playbackCompleteSub = player.playerStateStream.listen((state) {
        if (state.processingState == ProcessingState.completed) {
          unawaited(_cleanActivePlaybackFile());
        }
      });

      await player.setFilePath(tempPath);
      await player.play();
    } catch (e) {
      await _cleanActivePlaybackFile();
      AppLogger.e('Error reproduciendo audio', e);
      rethrow;
    }
  }

  Future<void> _cleanActivePlaybackFile() async {
    final path = _activePlaybackFilePath;
    _activePlaybackFilePath = null;
    await _deleteTempPath(path);
  }

  Future<void> _stopAndCleanPlayback() async {
    try {
      if (_audioPlayer != null) {
        await _audioPlayer!.stop();
      }
    } catch (_) {}
    await _cleanActivePlaybackFile();
  }

  /// Borra archivos temporales `PTT_*.m4a` y `playback_*.m4a` al cerrar sesión (`SEC-015`, `PRF-004`).
  static Future<void> clearTempAudioFiles({
    Future<Directory> Function()? tempDirProvider,
  }) async {
    if (kIsWeb && tempDirProvider == null) return;
    try {
      final tempDir = await (tempDirProvider ?? getTemporaryDirectory)();
      if (!await tempDir.exists()) return;
      await for (final entity in tempDir.list()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.isNotEmpty
            ? entity.uri.pathSegments.last
            : '';
        if (name.endsWith('.m4a') &&
            (name.startsWith('PTT_') || name.startsWith('playback_'))) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (e) {
      AppLogger.e('Error limpiando archivos temporales de audio', e);
    }
  }

  Future<void> stopAudio() async {
    await _stopAndCleanPlayback();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _maxDurationTimer?.cancel();
    _maxDurationTimer = null;
    unawaited(_playbackCompleteSub?.cancel() ?? Future.value());
    _playbackCompleteSub = null;

    final recPath = _currentRecordingPath;
    _currentRecordingPath = null;
    final playPath = _activePlaybackFilePath;
    _activePlaybackFilePath = null;
    final cachedFile = _autoStoppedResult?.file;
    _autoStoppedResult = null;

    unawaited(_deleteTempPath(recPath));
    unawaited(_deleteTempPath(playPath));
    if (cachedFile != null) {
      unawaited(deleteTempFile(cachedFile));
    }

    try {
      _audioRecorder?.dispose();
    } catch (_) {}
    try {
      _audioPlayer?.dispose();
    } catch (_) {}
  }
}
