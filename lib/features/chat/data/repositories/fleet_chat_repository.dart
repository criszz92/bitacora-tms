import 'dart:convert';
import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../domain/models/fleet_message_model.dart';
import '../../domain/services/audio_voice_service.dart';

final fleetChatRepositoryProvider = Provider<FleetChatRepository>((ref) {
  return FleetChatRepository(
    firestore: FirebaseFirestore.instance,
  );
});

/// Stream acotado con `.autoDispose` (`PRF-004`): al salir del chat cierra el listener
/// de inmediato y limita la lectura a los últimos 40 mensajes para proteger el Plan Spark ($0).
final fleetMessagesStreamProvider = StreamProvider.autoDispose
    .family<List<FleetMessageModel>, ({String companyId, String channelType})>((ref, params) {
  final repo = ref.watch(fleetChatRepositoryProvider);
  return repo.watchMessages(params.companyId, params.channelType);
});

class FleetChatRepository {
  /// Límite de mensajes por canal en tiempo real (`PRF-004`).
  static const int defaultMessageLimit = 40;

  /// Throttle por defecto para evitar escrituras repetidas de `chatLastReadAt`.
  static const Duration defaultReadThrottle = Duration(seconds: 10);

  final FirebaseFirestore _firestore;
  final Map<String, DateTime> _lastWrittenReadAtByUser = {};
  final Map<String, DateTime> _lastWriteWallClockByUser = {};

  FleetChatRepository({
    required FirebaseFirestore firestore,
  }) : _firestore = firestore;

  CollectionReference<Map<String, dynamic>> _messagesRef(String companyId) {
    return _firestore.collection('empresas').doc(companyId).collection('mensajes');
  }

  /// Escucha en tiempo real los últimos [limit] mensajes del canal seleccionado.
  Stream<List<FleetMessageModel>> watchMessages(
    String companyId,
    String channelType, {
    int limit = defaultMessageLimit,
  }) {
    if (companyId.trim().isEmpty) return Stream.value(const []);

    return _messagesRef(companyId.trim())
        .where('channelType', isEqualTo: channelType)
        .orderBy('createdAt', descending: true)
        .limit(limit)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) => FleetMessageModel.fromFirestore(doc)).toList();
    });
  }

  /// Envía un mensaje de texto o estado rápido sin mutar arreglos `readBy` O(N²).
  Future<void> sendTextMessage({
    required String companyId,
    required String channelType,
    required String senderId,
    required String senderName,
    required String senderRole,
    String? patente,
    String? activeDestination,
    required String content,
    MessageType type = MessageType.text,
    bool isUrgent = false,
  }) async {
    final cleanCompany = companyId.trim();
    if (cleanCompany.isEmpty) {
      throw ArgumentError('No se puede enviar un mensaje sin idEmpresa válido.');
    }
    final trimmedContent = content.trim();
    if (trimmedContent.isEmpty) {
      throw ArgumentError('El mensaje no puede estar vacío.');
    }
    if (trimmedContent.length > 2000) {
      throw ArgumentError('El mensaje supera el máximo permitido de 2000 caracteres.');
    }

    final message = FleetMessageModel(
      id: '',
      companyId: cleanCompany,
      channelType: channelType,
      senderId: senderId,
      senderName: senderName,
      senderRole: senderRole,
      patente: patente,
      activeDestination: activeDestination,
      type: type,
      content: trimmedContent,
      isUrgent: isUrgent,
      readBy: const [],
      createdAt: DateTime.now(),
    );

    await _messagesRef(cleanCompany).add(message.toFirestore());
  }

  /// Envía un audio PTT comprimido en Base64 validando estrictamente:
  /// - Duración entre `1` y `30` segundos (`AudioVoiceService.maxDurationSeconds`).
  /// - Tamaño Base64 `<= 100 KB` (`AudioVoiceService.maxBase64Bytes`).
  /// Elimina el archivo temporal `PTT_*.m4a` en un bloque `finally` tras codificar/fallar (`PRF-004`).
  Future<void> sendAudioMessage({
    required String companyId,
    required String senderId,
    required String senderName,
    required String senderRole,
    String? patente,
    String? activeDestination,
    required File audioFile,
    required int durationSec,
    bool deleteTempFile = true,
  }) async {
    final cleanCompany = companyId.trim();
    if (cleanCompany.isEmpty) {
      if (deleteTempFile) await AudioVoiceService.deleteTempFile(audioFile);
      throw ArgumentError('No se puede enviar un audio sin idEmpresa válido.');
    }

    String base64Audio;
    try {
      if (durationSec < 1 || durationSec > AudioVoiceService.maxDurationSeconds) {
        throw ArgumentError(
          'El audio PTT debe durar entre 1 y ${AudioVoiceService.maxDurationSeconds} segundos (recibido: $durationSec s).',
        );
      }
      final bytes = await audioFile.readAsBytes();
      base64Audio = base64Encode(bytes);
      AudioVoiceService.validateAudioPayload(
        base64Payload: base64Audio,
        durationSec: durationSec,
      );
    } finally {
      if (deleteTempFile) {
        await AudioVoiceService.deleteTempFile(audioFile);
      }
    }

    final message = FleetMessageModel(
      id: '',
      companyId: cleanCompany,
      channelType: 'fleet_chat',
      senderId: senderId,
      senderName: senderName,
      senderRole: senderRole,
      patente: patente,
      activeDestination: activeDestination,
      type: MessageType.audio,
      content: base64Audio,
      audioDurationSec: durationSec,
      readBy: const [],
      createdAt: DateTime.now(),
    );

    await _messagesRef(cleanCompany).add(message.toFirestore());
  }

  /// Actualiza el marcador único `usuarios/{userId}.chatLastReadAt` eliminando la tormenta O(N²)
  /// de escrituras `readBy` sobre los documentos de mensajes (`PRF-004`).
  /// Solo escribe si [latestMessageAt] es estrictamente posterior al último `chatLastReadAt` conocido
  /// y respeta un throttle mínimo [minThrottleInterval]. Retorna `true` si escribió en Firestore.
  Future<bool> updateChatLastReadAt({
    required String userId,
    required DateTime latestMessageAt,
    DateTime? currentChatLastReadAt,
    Duration minThrottleInterval = defaultReadThrottle,
    DateTime? nowOverride,
  }) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return false;

    final lastMemRead = _lastWrittenReadAtByUser[cleanUid];
    DateTime? effectiveKnown = currentChatLastReadAt;
    if (lastMemRead != null &&
        (effectiveKnown == null || lastMemRead.isAfter(effectiveKnown))) {
      effectiveKnown = lastMemRead;
    }

    if (effectiveKnown != null && !latestMessageAt.isAfter(effectiveKnown)) {
      return false;
    }

    final now = nowOverride ?? DateTime.now();
    final lastWriteWall = _lastWriteWallClockByUser[cleanUid];
    if (lastWriteWall != null &&
        minThrottleInterval > Duration.zero &&
        now.difference(lastWriteWall) < minThrottleInterval) {
      return false;
    }

    _lastWrittenReadAtByUser[cleanUid] = latestMessageAt;
    _lastWriteWallClockByUser[cleanUid] = now;

    try {
      await _firestore.collection('usuarios').doc(cleanUid).update({
        'chatLastReadAt': Timestamp.fromDate(latestMessageAt),
      });
      return true;
    } catch (_) {
      // Revertir caché en memoria si falló la actualización (p.ej. sin red o doc inexistente)
      if (effectiveKnown != null) {
        _lastWrittenReadAtByUser[cleanUid] = effectiveKnown;
      } else {
        _lastWrittenReadAtByUser.remove(cleanUid);
      }
      _lastWriteWallClockByUser.remove(cleanUid);
      return false;
    }
  }

  /// Determina en memoria si un mensaje ya fue leído por [currentUserId] usando `chatLastReadAt`
  /// (excluye mensajes propios y mantiene retrocompatibilidad con `readBy` cuando `chatLastReadAt == null`).
  static bool isMessageRead({
    required FleetMessageModel message,
    required String currentUserId,
    required DateTime? chatLastReadAt,
  }) {
    if (currentUserId.isNotEmpty && message.senderId == currentUserId) {
      return true;
    }
    if (chatLastReadAt != null) {
      return !message.createdAt.isAfter(chatLastReadAt);
    }
    return currentUserId.isNotEmpty && message.readBy.contains(currentUserId);
  }

  /// Calcula el contador de mensajes no leídos en memoria (`msg.createdAt > chatLastReadAt`),
  /// excluyendo siempre los mensajes enviados por el propio usuario (`PRF-004`).
  static int countUnreadMessages({
    required List<FleetMessageModel> messages,
    required String currentUserId,
    required DateTime? chatLastReadAt,
  }) {
    int count = 0;
    for (final msg in messages) {
      if (currentUserId.isNotEmpty && msg.senderId == currentUserId) continue;
      if (!isMessageRead(
        message: msg,
        currentUserId: currentUserId,
        chatLastReadAt: chatLastReadAt,
      )) {
        count++;
      }
    }
    return count;
  }

  /// Encuentra el timestamp más reciente entre los mensajes de terceros (o lista completa si no hay otros).
  static DateTime? findLatestIncomingTimestamp(
    List<FleetMessageModel> messages, {
    required String currentUserId,
  }) {
    DateTime? latest;
    for (final msg in messages) {
      if (currentUserId.isNotEmpty && msg.senderId == currentUserId) continue;
      if (latest == null || msg.createdAt.isAfter(latest)) {
        latest = msg.createdAt;
      }
    }
    return latest;
  }
}
