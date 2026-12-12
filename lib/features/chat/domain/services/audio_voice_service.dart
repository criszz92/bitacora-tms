import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import '../../../../core/utils/app_logger.dart';

final audioVoiceServiceProvider = Provider<AudioVoiceService>((ref) {
  return AudioVoiceService();
});

class AudioVoiceService {
  final AudioRecorder _audioRecorder = AudioRecorder();
  final AudioPlayer _audioPlayer = AudioPlayer();

  bool _isRecording = false;
  String? _currentRecordingPath;
  DateTime? _recordingStartTime;

  bool get isRecording => _isRecording;
  AudioPlayer get player => _audioPlayer;

  /// Inicia la grabación del audio en AAC/M4A a 16kbps (Opus/Voice quality - ~15KB por 10s)
  Future<bool> startRecording() async {
    try {
      if (kIsWeb) return false;

      final hasPermission = await _audioRecorder.hasPermission();
      if (!hasPermission) {
        AppLogger.d('Permiso de micrófono denegado');
        return false;
      }

      final tempDir = await getTemporaryDirectory();
      final filePath = '${tempDir.path}/PTT_${DateTime.now().millisecondsSinceEpoch}.m4a';

      // Configuración de máxima compresión de voz para respetar Plan Spark ($0)
      const config = RecordConfig(
        encoder: AudioEncoder.aacLc,
        bitRate: 16000, // 16 kbps mono (Ultra liviano)
        sampleRate: 16000,
        numChannels: 1,
      );

      await _audioRecorder.start(config, path: filePath);
      _isRecording = true;
      _currentRecordingPath = filePath;
      _recordingStartTime = DateTime.now();
      return true;
    } catch (e) {
      AppLogger.e('Error al iniciar grabación', e);
      _isRecording = false;
      return false;
    }
  }

  /// Detiene la grabación y retorna el archivo y su duración
  Future<({File? file, int durationSec})> stopRecording() async {
    try {
      if (!_isRecording) return (file: null, durationSec: 0);

      final path = await _audioRecorder.stop();
      _isRecording = false;

      final duration = _recordingStartTime != null
          ? DateTime.now().difference(_recordingStartTime!).inSeconds
          : 0;

      if (path != null && duration >= 1) {
        final file = File(path);
        if (await file.exists()) {
          return (file: file, durationSec: duration);
        }
      }
      return (file: null, durationSec: 0);
    } catch (e) {
      AppLogger.e('Error al detener grabación', e);
      _isRecording = false;
      return (file: null, durationSec: 0);
    }
  }

  /// Cancela la grabación descartando el archivo temporal
  Future<void> cancelRecording() async {
    try {
      if (_isRecording) {
        await _audioRecorder.stop();
        _isRecording = false;
      }
      if (_currentRecordingPath != null) {
        final file = File(_currentRecordingPath!);
        if (await file.exists()) {
          await file.delete();
        }
      }
    } catch (_) {}
  }

  /// Reproduce un audio, ya sea URL remota o Base64 directo
  Future<void> playAudio(String audioSource) async {
    try {
      await _audioPlayer.stop();

      if (audioSource.startsWith('http://') || audioSource.startsWith('https://')) {
        await _audioPlayer.setUrl(audioSource);
      } else {
        // Reproducir desde Base64 decodificando a archivo temporal local
        final bytes = base64Decode(audioSource);
        final tempDir = await getTemporaryDirectory();
        final tempFile = File('${tempDir.path}/playback_${DateTime.now().millisecondsSinceEpoch}.m4a');
        await tempFile.writeAsBytes(bytes);
        await _audioPlayer.setFilePath(tempFile.path);
      }

      await _audioPlayer.play();
    } catch (e) {
      AppLogger.e('Error reproduciendo audio', e);
    }
  }

  /// Borra archivos temporales `PTT_*.m4a` y `playback_*.m4a` al cerrar sesión (`SEC-015`).
  static Future<void> clearTempAudioFiles() async {
    if (kIsWeb) return;
    try {
      final tempDir = await getTemporaryDirectory();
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
    try {
      await _audioPlayer.stop();
    } catch (_) {}
  }

  void dispose() {
    _audioRecorder.dispose();
    _audioPlayer.dispose();
  }
}
