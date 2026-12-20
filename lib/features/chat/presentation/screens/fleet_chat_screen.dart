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

    final colors = context.heirlogColors;

    return Scaffold(
      backgroundColor: colors.scaffoldBg,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Canal de Flota',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: colors.textPrimary),
            ),
            Text(
              user?.idEmpresa != null && user!.idEmpresa.isNotEmpty
                  ? 'Flota: ${user.idEmpresa.toUpperCase()}'
                  : 'Sin Empresa Asignada',
              style: TextStyle(fontSize: 12, color: colors.textSecondary),
            ),
          ],
        ),
        backgroundColor: colors.cardBg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        bottom: TabBar(
          controller: _tabController,
          indicatorColor: colors.accent,
          indicatorWeight: 3,
          labelColor: colors.accentDeep,
          unselectedLabelColor: colors.textSecondary,
          labelStyle: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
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
          ? Center(
              child: Text(
                'Debes tener una empresa asignada para acceder al canal.',
                style: TextStyle(color: colors.textSecondary),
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
    final colors = context.heirlogColors;
    final currentUserId = user?.uid ?? '';
    final messagesAsync = ref.watch(
      fleetMessagesStreamProvider((companyId: companyId, channelType: 'announcements')),
    );

    return messagesAsync.when(
      loading: () => Center(child: CircularProgressIndicator(color: colors.accent)),
      error: (e, _) => Center(child: Text('Error: $e', style: TextStyle(color: colors.danger))),
      data: (messages) {
        if (messages.isEmpty) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.notifications_none_rounded, size: 64, color: colors.textMuted),
                const SizedBox(height: 12),
                Text(
                  'No hay avisos oficiales recientes.',
                  style: TextStyle(color: colors.textSecondary, fontSize: 15),
                ),
              ],
            ),
          );
        }

        // PRF-004: actualizar únicamente usuarios/{uid}.chatLastReadAt (0 escrituras readBy sobre mensajes)
        _scheduleChatLastReadSync(user: user, messages: messages);

        return ListView.builder(
          padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.viewPaddingOf(context).bottom + 16),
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
                color: msg.isUrgent ? colors.dangerSoft : colors.cardBg,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: msg.isUrgent
                      ? colors.danger.withValues(alpha: 0.75)
                      : colors.accent.withValues(alpha: 0.45),
                  width: msg.isUrgent ? 1.8 : 1,
                ),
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
                            color: msg.isUrgent ? colors.danger : colors.accent,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            msg.isUrgent ? Icons.warning_rounded : Icons.campaign_rounded,
                            size: 20,
                            color: msg.isUrgent ? Colors.white : colors.onAccent,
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
                                  color: msg.isUrgent ? colors.danger : colors.accentDeep,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                  letterSpacing: 0.6,
                                ),
                              ),
                              Text(
                                '${msg.senderName} (${msg.senderRole})',
                                style: TextStyle(color: colors.textSecondary, fontSize: 13),
                              ),
                            ],
                          ),
                        ),
                        Text(
                          DateFormat('HH:mm - dd/MM').format(msg.createdAt),
                          style: TextStyle(color: colors.textMuted, fontSize: 11),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      msg.content,
                      style: TextStyle(
                        color: colors.textPrimary,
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
                          color: isRead ? colors.success : colors.warning,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          isRead ? 'Confirmado leído' : 'Nuevo aviso',
                          style: TextStyle(
                            fontSize: 12,
                            color: isRead ? colors.success : colors.warning,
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
    final colors = context.heirlogColors;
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
            loading: () => Center(child: CircularProgressIndicator(color: colors.accent)),
            error: (e, _) => Center(child: Text('Error: $e', style: TextStyle(color: colors.danger))),
            data: (messages) {
              if (messages.isEmpty) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.radio_rounded, size: 60, color: colors.textMuted),
                        const SizedBox(height: 12),
                        Text(
                          'Canal libre. Mantén presionado el micrófono para hablar (máx. 30 s).',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: colors.textSecondary, fontSize: 14),
                        ),
                      ],
                    ),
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
    final colors = context.heirlogColors;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
      decoration: BoxDecoration(
        color: colors.surfaceElevated,
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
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
    final colors = context.heirlogColors;
    return ActionChip(
      backgroundColor: colors.cardBg,
      side: BorderSide(color: colors.border),
      label: Text(label, style: TextStyle(fontSize: 12, color: colors.textPrimary)),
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
    final colors = context.heirlogColors;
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
          color: isMe ? colors.infoSoft : colors.cardBg,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(isMe ? 16 : 4),
            bottomRight: Radius.circular(isMe ? 4 : 16),
          ),
          border: Border.all(
            color: isMe ? colors.info.withValues(alpha: 0.45) : colors.border,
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
                    color: isMe ? colors.info : colors.accentDeep,
                  ),
                ),
                if (msg.patente != null && msg.patente!.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: colors.accentSoft,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: colors.accent.withValues(alpha: 0.45)),
                    ),
                    child: Text(
                      msg.patente!,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: colors.accentDeep,
                      ),
                    ),
                  ),
                Text(
                  DateFormat('HH:mm').format(msg.createdAt),
                  style: TextStyle(fontSize: 10, color: colors.textMuted),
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
                      color: colors.accent,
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
                      Text(
                        '📻 Mensaje de Voz PTT',
                        style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: colors.textPrimary),
                      ),
                      Text(
                        '${msg.audioDurationSec ?? 0}s • 16kbps AAC',
                        style: TextStyle(fontSize: 11, color: colors.textSecondary),
                      ),
                    ],
                  ),
                ],
              ),
            ] else ...[
              Text(
                msg.content,
                style: TextStyle(color: colors.textPrimary, fontSize: 14, height: 1.3),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildBottomInputBar(String companyId, UserModel? user) {
    final colors = context.heirlogColors;
    final voiceService = ref.read(audioVoiceServiceProvider);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: colors.cardBg,
        border: Border(top: BorderSide(color: colors.border)),
      ),
      child: SafeArea(
        top: false,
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
                  color: _isHoldingMic ? colors.danger : colors.accent,
                  shape: BoxShape.circle,
                  boxShadow: _isHoldingMic
                      ? [BoxShadow(color: colors.danger.withValues(alpha: 0.55), blurRadius: 16)]
                      : [],
                ),
                child: Icon(
                  _isHoldingMic ? Icons.mic : Icons.mic_none_rounded,
                  color: _isHoldingMic ? Colors.white : colors.onAccent,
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
                    color: colors.dangerSoft,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: colors.danger.withValues(alpha: 0.45)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.fiber_manual_record, color: colors.danger, size: 16),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'PTT ${_recordSeconds}s / 30s · Restan ${_formatCountdown(_recordSeconds)} (suelta para enviar)',
                          style: TextStyle(color: colors.danger, fontWeight: FontWeight.bold, fontSize: 12.5),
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
                  style: TextStyle(color: colors.textPrimary, fontSize: 14),
                  decoration: InputDecoration(
                    hintText: 'Escribe un mensaje a la flota...',
                    hintStyle: TextStyle(color: colors.textMuted),
                    filled: true,
                    fillColor: colors.inputFill,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide(color: colors.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide(color: colors.border),
                    ),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  ),
                ),
              ),

            if (!_isHoldingMic) ...[
              const SizedBox(width: 8),
              IconButton(
                icon: Icon(Icons.send_rounded, color: colors.accent),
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
