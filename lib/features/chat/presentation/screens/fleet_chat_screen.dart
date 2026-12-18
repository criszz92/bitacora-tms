import 'dart:async';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:just_audio/just_audio.dart';
import '../../../../core/services/push_notification_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../data/repositories/fleet_chat_repository.dart';
import '../../domain/models/fleet_message_model.dart';
import '../../domain/services/audio_voice_service.dart';

class FleetChatScreen extends ConsumerStatefulWidget {
  const FleetChatScreen({super.key});

  @override
  ConsumerState<FleetChatScreen> createState() => _FleetChatScreenState();
}

class _FleetChatScreenState extends ConsumerState<FleetChatScreen> with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final TextEditingController _textController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  bool _isPressingMic = false;
  bool _isStartingRecording = false;
  bool _isHoldingMic = false;
  bool _autoStopTriggered = false;
  int _recordSeconds = 0;
  Timer? _recordTimer;

  // PRF-004: comparar por `msg.id` (nunca por el string Base64 de 80 KB en cada rebuild)
  String? _currentlyPlayingMessageId;
  StreamSubscription<PlayerState>? _playerSub;
  DateTime? _lastQueuedReadAt;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);

    // Suscribir al tópico de avisos masivos de la empresa
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final user = ref.read(currentUserProfileProvider).value;
      if (user?.idEmpresa != null && user!.idEmpresa.isNotEmpty) {
        PushNotificationService.subscribeToCompanyAnnouncements(user.idEmpresa);
      }
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    _textController.dispose();
    _scrollController.dispose();
    _recordTimer?.cancel();
    _playerSub?.cancel();
    // PRF-004: detener audio y cancelar grabación activa al salir de la pantalla
    try {
      final voiceService = ref.read(audioVoiceServiceProvider);
      unawaited(voiceService.stopAudio());
      if (voiceService.isRecording) {
        unawaited(voiceService.cancelRecording());
      }
    } catch (_) {}
    super.dispose();
  }

  void _startRecordTimer(String companyId, UserModel? user) {
    _recordSeconds = 0;
    _recordTimer?.cancel();
    _recordTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      final nextSec = _recordSeconds + 1;
      if (nextSec >= AudioVoiceService.maxDurationSeconds) {
        setState(() => _recordSeconds = AudioVoiceService.maxDurationSeconds);
        timer.cancel();
        unawaited(_finalizeAutoStoppedRecording(companyId, user));
      } else {
        setState(() => _recordSeconds = nextSec);
      }
    });
  }

  void _stopRecordTimer() {
    _recordTimer?.cancel();
    _recordTimer = null;
  }

  Future<void> _finalizeAutoStoppedRecording(String companyId, UserModel? user) async {
    if (_autoStopTriggered) return;
    _autoStopTriggered = true;
    _isPressingMic = false;
    _stopRecordTimer();
    if (mounted) {
      setState(() => _isHoldingMic = false);
    }

    final voiceService = ref.read(audioVoiceServiceProvider);
    try {
      final result = await voiceService.stopRecording();
      if (result.file != null && result.durationSec >= 1) {
        await ref.read(fleetChatRepositoryProvider).sendAudioMessage(
              companyId: companyId,
              senderId: user?.uid ?? '',
              senderName: user?.nombre ?? 'Conductor',
              senderRole: user?.rol ?? 'DRIVER',
              patente: user?.patenteAsignada,
              audioFile: result.file!,
              durationSec: result.durationSec,
            );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Límite máximo de 30 s alcanzado. Audio PTT enviado.'),
              backgroundColor: Colors.green,
              duration: Duration(seconds: 3),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('No se pudo enviar el audio PTT: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  /// Actualiza `usuarios/{uid}.chatLastReadAt` (con throttle y sin mutar `readBy` en mensajes `PRF-004`).
  void _scheduleChatLastReadSync({
    required UserModel? user,
    required List<FleetMessageModel> messages,
  }) {
    if (user == null || user.uid.isEmpty || messages.isEmpty) return;
    final latestIncoming = FleetChatRepository.findLatestIncomingTimestamp(
      messages,
      currentUserId: user.uid,
    );
    if (latestIncoming == null) return;

    final known = user.chatLastReadAt;
    if (known != null && !latestIncoming.isAfter(known)) return;
    if (_lastQueuedReadAt != null && !latestIncoming.isAfter(_lastQueuedReadAt!)) return;

    _lastQueuedReadAt = latestIncoming;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        ref.read(fleetChatRepositoryProvider).updateChatLastReadAt(
              userId: user.uid,
              latestMessageAt: latestIncoming,
              currentChatLastReadAt: user.chatLastReadAt,
            ),
      );
    });
  }

  String _formatCountdown(int elapsedSeconds) {
    final remaining = (AudioVoiceService.maxDurationSeconds - elapsedSeconds)
        .clamp(0, AudioVoiceService.maxDurationSeconds);
    return '00:${remaining.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final userAsync = ref.watch(currentUserProfileProvider);
    final user = userAsync.value;
    final companyId = user?.idEmpresa ?? '';

    final announcements = companyId.isEmpty
        ? const <FleetMessageModel>[]
        : (ref.watch(
              fleetMessagesStreamProvider((companyId: companyId, channelType: 'announcements')),
            ).value ??
            const <FleetMessageModel>[]);
    final fleetMsgs = companyId.isEmpty
        ? const <FleetMessageModel>[]
        : (ref.watch(
              fleetMessagesStreamProvider((companyId: companyId, channelType: 'fleet_chat')),
            ).value ??
            const <FleetMessageModel>[]);

    final unreadAnnouncements = FleetChatRepository.countUnreadMessages(
      messages: announcements,
      currentUserId: user?.uid ?? '',
      chatLastReadAt: user?.chatLastReadAt,
    );
    final unreadFleet = FleetChatRepository.countUnreadMessages(
      messages: fleetMsgs,
      currentUserId: user?.uid ?? '',
      chatLastReadAt: user?.chatLastReadAt,
    );

    return Scaffold(
      backgroundColor: const Color(0xFF0F1216),
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Canal de Flota',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
            ),
            Text(
              user?.idEmpresa != null && user!.idEmpresa.isNotEmpty
                  ? 'Flota: ${user.idEmpresa.toUpperCase()}'
                  : 'Sin Empresa Asignada',
              style: const TextStyle(fontSize: 12, color: Colors.white70),
            ),
          ],
        ),
        backgroundColor: const Color(0xFF161A22),
        elevation: 0,
        bottom: TabBar(
          controller: _tabController,
          indicatorColor: AppColors.primary,
          indicatorWeight: 3,
          labelColor: AppColors.primary,
          unselectedLabelColor: Colors.white60,
          labelStyle: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
          tabs: [
            Tab(
              icon: const Icon(Icons.campaign_rounded),
              text: unreadAnnouncements > 0
                  ? 'Avisos ($unreadAnnouncements)'
                  : 'Avisos Oficiales',
            ),
            Tab(
              icon: const Icon(Icons.radio_rounded),
              text: unreadFleet > 0
                  ? 'Canal Radial ($unreadFleet)'
                  : 'Canal Radial Flota',
            ),
          ],
        ),
      ),
      body: companyId.isEmpty
          ? const Center(
              child: Text(
                'Debes tener una empresa asignada para acceder al canal.',
                style: TextStyle(color: Colors.white70),
              ),
            )
          : TabBarView(
              controller: _tabController,
              children: [
                _buildAnnouncementsTab(companyId, user),
                _buildFleetChatTab(companyId, user),
              ],
            ),
    );
  }

  // ================= PESTAÑA 1: AVISOS OFICIALES =================
  Widget _buildAnnouncementsTab(String companyId, UserModel? user) {
    final currentUserId = user?.uid ?? '';
    final messagesAsync = ref.watch(
      fleetMessagesStreamProvider((companyId: companyId, channelType: 'announcements')),
    );

    return messagesAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('Error: $e', style: const TextStyle(color: Colors.red))),
      data: (messages) {
        if (messages.isEmpty) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.notifications_none_rounded, size: 64, color: Colors.white.withValues(alpha: 0.3)),
                const SizedBox(height: 12),
                const Text(
                  'No hay avisos oficiales recientes.',
                  style: TextStyle(color: Colors.white60, fontSize: 15),
                ),
              ],
            ),
          );
        }

        // PRF-004: actualizar únicamente usuarios/{uid}.chatLastReadAt (0 escrituras readBy sobre mensajes)
        _scheduleChatLastReadSync(user: user, messages: messages);

        return ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: messages.length,
          itemBuilder: (context, index) {
            final msg = messages[index];
            final isRead = FleetChatRepository.isMessageRead(
              message: msg,
              currentUserId: currentUserId,
              chatLastReadAt: user?.chatLastReadAt,
            );

            return Container(
              margin: const EdgeInsets.only(bottom: 14),
              decoration: BoxDecoration(
                color: msg.isUrgent
                    ? const Color(0xFF2A1515)
                    : const Color(0xFF161A22),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: msg.isUrgent
                      ? Colors.redAccent.withValues(alpha: 0.8)
                      : AppColors.primary.withValues(alpha: 0.4),
                  width: msg.isUrgent ? 2 : 1,
                ),
                boxShadow: [
                  BoxInsets.allShadow(
                    msg.isUrgent
                        ? Colors.redAccent.withValues(alpha: 0.15)
                        : Colors.black.withValues(alpha: 0.3),
                  ),
                ],
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: msg.isUrgent ? Colors.redAccent : AppColors.primary,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            msg.isUrgent ? Icons.warning_rounded : Icons.campaign_rounded,
                            size: 20,
                            color: Colors.black,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                msg.isUrgent ? 'AVISO URGENTE • ADMINISTRACIÓN' : 'COMUNICADO OFICIAL',
                                style: TextStyle(
                                  color: msg.isUrgent ? Colors.redAccent : AppColors.primary,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                  letterSpacing: 0.8,
                                ),
                              ),
                              Text(
                                '${msg.senderName} (${msg.senderRole})',
                                style: const TextStyle(color: Colors.white70, fontSize: 13),
                              ),
                            ],
                          ),
                        ),
                        Text(
                          DateFormat('HH:mm - dd/MM').format(msg.createdAt),
                          style: const TextStyle(color: Colors.white38, fontSize: 11),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      msg.content,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Icon(
                          isRead ? Icons.done_all_rounded : Icons.mark_chat_unread_rounded,
                          size: 16,
                          color: isRead ? Colors.tealAccent : Colors.orangeAccent,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          isRead ? 'Confirmado leído' : 'Nuevo aviso',
                          style: TextStyle(
                            fontSize: 12,
                            color: isRead ? Colors.tealAccent : Colors.orangeAccent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  // ================= PESTAÑA 2: CANAL RADIAL FLOTA =================
  Widget _buildFleetChatTab(String companyId, UserModel? user) {
    final messagesAsync = ref.watch(
      fleetMessagesStreamProvider((companyId: companyId, channelType: 'fleet_chat')),
    );

    return Column(
      children: [
        // Botones de estado rápido (1 toque)
        _buildQuickStatusRow(companyId, user),

        // Lista de mensajes
        Expanded(
          child: messagesAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Center(child: Text('Error: $e', style: const TextStyle(color: Colors.red))),
            data: (messages) {
              if (messages.isEmpty) {
                return Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.radio_rounded, size: 60, color: Colors.white.withValues(alpha: 0.3)),
                      const SizedBox(height: 12),
                      const Text(
                        'Canal libre. Mantén presionado el micrófono para hablar (máx. 30 s).',
                        style: TextStyle(color: Colors.white60, fontSize: 14),
                      ),
                    ],
                  ),
                );
              }

              _scheduleChatLastReadSync(user: user, messages: messages);

              return ListView.builder(
                controller: _scrollController,
                reverse: true, // Estilo chat: los nuevos abajo
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                itemCount: messages.length,
                itemBuilder: (context, index) {
                  final msg = messages[index];
                  final isMe = msg.senderId == (user?.uid ?? '');
                  return _buildMessageBubble(msg, isMe);
                },
              );
            },
          ),
        ),

        // Barra inferior: Push-to-Talk y entrada de texto
        _buildBottomInputBar(companyId, user),
      ],
    );
  }

  Widget _buildQuickStatusRow(String companyId, UserModel? user) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
      color: const Color(0xFF13171D),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _quickStatusChip('🚧 Taco en Ruta', companyId, user),
            const SizedBox(width: 8),
            _quickStatusChip('👮 Control Pesaje / Carabineros', companyId, user),
            const SizedBox(width: 8),
            _quickStatusChip('⏳ En Fila de Puerto', companyId, user),
            const SizedBox(width: 8),
            _quickStatusChip('🟢 Ruta Despejada', companyId, user),
          ],
        ),
      ),
    );
  }

  Widget _quickStatusChip(String label, String companyId, UserModel? user) {
    return ActionChip(
      backgroundColor: const Color(0xFF1E242E),
      side: const BorderSide(color: Colors.white12),
      label: Text(label, style: const TextStyle(fontSize: 12, color: Colors.white)),
      onPressed: () {
        unawaited(
          ref.read(fleetChatRepositoryProvider).sendTextMessage(
                companyId: companyId,
                channelType: 'fleet_chat',
                senderId: user?.uid ?? '',
                senderName: user?.nombre ?? 'Conductor',
                senderRole: user?.rol ?? 'DRIVER',
                patente: user?.patenteAsignada,
                content: label,
                type: MessageType.quickStatus,
              ),
        );
      },
    );
  }

  Widget _buildMessageBubble(FleetMessageModel msg, bool isMe) {
    final voiceService = ref.watch(audioVoiceServiceProvider);
    final isPlaying = _currentlyPlayingMessageId == msg.id;

    return Align(
      alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.82,
        ),
        decoration: BoxDecoration(
          color: isMe
              ? const Color(0xFF1E3A5F)
              : const Color(0xFF1A1F27),
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(isMe ? 16 : 4),
            bottomRight: Radius.circular(isMe ? 4 : 16),
          ),
          border: Border.all(
            color: isMe ? Colors.blueAccent.withValues(alpha: 0.5) : Colors.white12,
          ),
        ),
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Cabecera identificadora: [NOMBRE] • [PATENTE] • [HORA]
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              children: [
                Text(
                  msg.senderName,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                    color: isMe ? Colors.lightBlueAccent : AppColors.primary,
                  ),
                ),
                if (msg.patente != null && msg.patente!.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.black45,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Colors.orangeAccent.withValues(alpha: 0.4)),
                    ),
                    child: Text(
                      msg.patente!,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: Colors.orangeAccent,
                      ),
                    ),
                  ),
                Text(
                  DateFormat('HH:mm').format(msg.createdAt),
                  style: const TextStyle(fontSize: 10, color: Colors.white38),
                ),
              ],
            ),
            const SizedBox(height: 6),

            // Contenido según el tipo
            if (msg.type == MessageType.audio) ...[
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: Icon(
                      isPlaying ? Icons.stop_circle_rounded : Icons.play_circle_fill_rounded,
                      color: AppColors.primary,
                      size: 38,
                    ),
                    onPressed: () async {
                      if (isPlaying) {
                        await voiceService.stopAudio();
                        if (mounted) setState(() => _currentlyPlayingMessageId = null);
                      } else {
                        setState(() => _currentlyPlayingMessageId = msg.id);
                        await _playerSub?.cancel();
                        try {
                          await voiceService.playAudio(msg.content);
                          if (!mounted) {
                            unawaited(voiceService.stopAudio());
                            return;
                          }
                          _playerSub = voiceService.player.playerStateStream.listen((state) {
                            if (state.processingState == ProcessingState.completed) {
                              if (mounted) setState(() => _currentlyPlayingMessageId = null);
                            }
                          });
                        } catch (e) {
                          if (mounted) {
                            setState(() => _currentlyPlayingMessageId = null);
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('No se pudo reproducir el audio: $e'),
                                backgroundColor: Colors.red,
                              ),
                            );
                          }
                        }
                      }
                    },
                  ),
                  const SizedBox(width: 6),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '📻 Mensaje de Voz PTT',
                        style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: Colors.white),
                      ),
                      Text(
                        '${msg.audioDurationSec ?? 0}s • 16kbps AAC',
                        style: const TextStyle(fontSize: 11, color: Colors.white60),
                      ),
                    ],
                  ),
                ],
              ),
            ] else ...[
              Text(
                msg.content,
                style: const TextStyle(color: Colors.white, fontSize: 14, height: 1.3),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildBottomInputBar(String companyId, UserModel? user) {
    final voiceService = ref.read(audioVoiceServiceProvider);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      color: const Color(0xFF161A22),
      child: SafeArea(
        child: Row(
          children: [
            // Botón Micrófono PTT (Push to Talk) con verificación real de permiso y corte 30 s (`ARQ-013`, `PRF-004`)
            GestureDetector(
              onLongPressStart: (_) async {
                if (kIsWeb) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('La grabación de voz PTT solo está disponible en la app móvil Android.'),
                        backgroundColor: Colors.orange,
                      ),
                    );
                  }
                  return;
                }
                if (_isStartingRecording || _isHoldingMic) return;

                _isPressingMic = true;
                _isStartingRecording = true;
                _autoStopTriggered = false;

                final started = await voiceService.startRecording(
                  onMaxDurationReached: () {
                    unawaited(_finalizeAutoStoppedRecording(companyId, user));
                  },
                );
                _isStartingRecording = false;

                if (!mounted) {
                  if (started) unawaited(voiceService.cancelRecording());
                  return;
                }

                if (!started) {
                  _isPressingMic = false;
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('No se pudo grabar: verifica el permiso de micrófono en Android.'),
                      backgroundColor: Colors.orange,
                    ),
                  );
                  return;
                }

                // Si el conductor soltó el dedo mientras se pedía el permiso, cancelar de inmediato (cero grabación fantasma)
                if (!_isPressingMic) {
                  await voiceService.cancelRecording();
                  return;
                }

                if (!mounted) return;
                setState(() {
                  _isHoldingMic = true;
                  _recordSeconds = 0;
                });
                _startRecordTimer(companyId, user);
              },
              onLongPressEnd: (_) async {
                _isPressingMic = false;
                if (_autoStopTriggered) return;
                if (!_isHoldingMic) {
                  if (!_isStartingRecording && voiceService.isRecording) {
                    await voiceService.cancelRecording();
                  }
                  return;
                }
                if (!mounted) return;
                setState(() => _isHoldingMic = false);
                _stopRecordTimer();
                try {
                  final result = await voiceService.stopRecording();
                  if (result.file != null && result.durationSec >= 1) {
                    await ref.read(fleetChatRepositoryProvider).sendAudioMessage(
                          companyId: companyId,
                          senderId: user?.uid ?? '',
                          senderName: user?.nombre ?? 'Conductor',
                          senderRole: user?.rol ?? 'DRIVER',
                          patente: user?.patenteAsignada,
                          audioFile: result.file!,
                          durationSec: result.durationSec,
                        );
                  } else if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Mantén presionado al menos 1 segundo para enviar voz PTT.'),
                        duration: Duration(seconds: 2),
                      ),
                    );
                  }
                } catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('Error al enviar audio PTT: $e'),
                        backgroundColor: Colors.red,
                      ),
                    );
                  }
                }
              },
              onLongPressCancel: () async {
                _isPressingMic = false;
                if (_autoStopTriggered) return;
                if (mounted && _isHoldingMic) {
                  setState(() => _isHoldingMic = false);
                }
                _stopRecordTimer();
                await voiceService.cancelRecording();
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: _isHoldingMic ? Colors.redAccent : AppColors.primary,
                  shape: BoxShape.circle,
                  boxShadow: _isHoldingMic
                      ? [BoxShadow(color: Colors.redAccent.withValues(alpha: 0.6), blurRadius: 16)]
                      : [],
                ),
                child: Icon(
                  _isHoldingMic ? Icons.mic : Icons.mic_none_rounded,
                  color: Colors.black,
                  size: 24,
                ),
              ),
            ),
            const SizedBox(width: 10),

            // Si está grabando, muestra contador regresivo claro hasta 00:30
            if (_isHoldingMic)
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  decoration: BoxDecoration(
                    color: Colors.redAccent.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: Colors.redAccent.withValues(alpha: 0.4)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.fiber_manual_record, color: Colors.redAccent, size: 16),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'PTT ${_recordSeconds}s / 30s · Restan ${_formatCountdown(_recordSeconds)} (suelta para enviar)',
                          style: const TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold, fontSize: 12.5),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else
              // Campo de texto tradicional
              Expanded(
                child: TextField(
                  controller: _textController,
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                  decoration: InputDecoration(
                    hintText: 'Escribe un mensaje a la flota...',
                    hintStyle: const TextStyle(color: Colors.white38),
                    filled: true,
                    fillColor: const Color(0xFF1E242E),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  ),
                ),
              ),

            if (!_isHoldingMic) ...[
              const SizedBox(width: 8),
              IconButton(
                icon: const Icon(Icons.send_rounded, color: AppColors.primary),
                onPressed: () {
                  final text = _textController.text.trim();
                  if (text.isEmpty) return;

                  unawaited(
                    ref.read(fleetChatRepositoryProvider).sendTextMessage(
                          companyId: companyId,
                          channelType: 'fleet_chat',
                          senderId: user?.uid ?? '',
                          senderName: user?.nombre ?? 'Conductor',
                          senderRole: user?.rol ?? 'DRIVER',
                          patente: user?.patenteAsignada,
                          content: text,
                        ),
                  );

                  _textController.clear();
                },
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class BoxInsets {
  static BoxShadow allShadow(Color color) {
    return BoxShadow(color: color, blurRadius: 10, offset: const Offset(0, 4));
  }
}
