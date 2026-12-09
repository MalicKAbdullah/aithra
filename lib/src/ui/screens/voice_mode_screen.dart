import 'dart:async';
import 'dart:math' as math;

import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../chat/chat_models.dart';
import '../../chat/chat_session.dart';
import '../../services.dart';
import '../../tools/plan.dart';
import '../../tools/tool_run.dart';
import '../../voice/read_aloud.dart';
import '../../voice/sentence_splitter.dart';
import '../../voice/speech_service.dart';
import '../aithra_type.dart';
import '../widgets/session_actions.dart';
import '../widgets/speech_notice.dart';
import '../widgets/voice_orb.dart';

enum VoicePhase { listening, thinking, speaking, paused }

/// Hands-free conversation: listen → answer → speak → listen again. Speaking
/// starts with the first complete sentence while the rest still generates.
/// Tapping the orb interrupts and listens again.
class VoiceModeScreen extends StatefulWidget {
  const VoiceModeScreen({super.key});

  @override
  State<VoiceModeScreen> createState() => _VoiceModeScreenState();
}

class _VoiceModeScreenState extends State<VoiceModeScreen> {
  late final Services _s;
  late final ChatSession _session;
  StreamSubscription<String>? _finals;
  StreamSubscription<Object?>? _bargeIn;
  VoicePhase _phase = VoicePhase.paused;
  String _heard = '';
  String _reply = '';
  ReplyReader? _reader;
  bool _closing = false;
  bool _modelInstalled = false;

  @override
  void initState() {
    super.initState();
    _s = context.services;
    _session = _s.sessions.detached()..spoken = true;
    _session.streaming.addListener(_onReplyText);
    _s.speech.addListener(_onSpeech);
    _finals = _s.speech.finals.listen(_onHeard);
    _bargeIn = _s.native.eventsOf('bargein').listen((_) {
      if (_phase == VoicePhase.speaking) _interrupt();
    });
    _s.assistant.warmUp();
    _listen();
  }

  @override
  void dispose() {
    _closing = true;
    _finals?.cancel();
    _bargeIn?.cancel();
    unawaited(_s.native.stopBargeIn());
    _s.speech.removeListener(_onSpeech);
    _session.streaming.removeListener(_onReplyText);
    _s.speech.cancel();
    _s.readAloud.stop();
    _session.dispose();
    super.dispose();
  }

  Future<void> _listen() async {
    unawaited(_s.native.stopBargeIn());
    if (_closing) return;
    setState(() {
      _phase = VoicePhase.listening;
      _heard = '';
    });
    if (!await _s.speech.start(continuous: false)) {
      setState(() => _phase = VoicePhase.paused);
    }
  }

  void _onSpeech() {
    if (!mounted) return;
    final installed = _s.speech.download.phase == DownloadPhase.done;
    if (installed && !_modelInstalled && _phase == VoicePhase.paused) {
      // The model the user asked for just arrived: carry on listening.
      _modelInstalled = installed;
      unawaited(_listen());
      return;
    }
    _modelInstalled = installed;
    if (_phase == VoicePhase.listening) {
      if (_s.speech.partial.isNotEmpty) _heard = _s.speech.partial;
      if (!_s.speech.listening && _s.speech.errorCode != null) {
        _phase = VoicePhase.paused;
      } else if (!_s.speech.listening && _heard.isEmpty) {
        // Silence: keep listening.
        unawaited(_listen());
        return;
      }
    }
    setState(() {});
  }

  Future<void> _onHeard(String text) async {
    if (_phase != VoicePhase.listening || text.trim().isEmpty) return;
    setState(() {
      _heard = text;
      _reply = '';
      _phase = VoicePhase.thinking;
    });
    final reader = _reader = _s.readAloud.follow(_session);
    await _session.send(text, const []);
    // Interrupted: the tap that stopped this reply listens again itself.
    if (!identical(_reader, reader)) return;
    _reader = null;
    final full = _session.lastReply;
    reader.finish(full);
    if (mounted) setState(() => _reply = full);
    await reader.done;
    if (_session.error case final error?) {
      await _s.readAloud.read(_session, error);
    }
    if (mounted && !_closing && _phase != VoicePhase.listening) await _listen();
  }

  void _onReplyText() {
    final text = _session.streaming.value;
    final reader = _reader;
    if (reader == null) return;
    reader.add(text);
    setState(() {
      if (reader.started && _phase == VoicePhase.thinking) {
        _phase = VoicePhase.speaking;
        unawaited(_s.native.startBargeIn(language: _s.speech.language));
      }
      _reply = text;
    });
  }

  Future<void> _interrupt() async {
    HapticFeedback.mediumImpact();
    unawaited(_s.native.stopBargeIn());
    switch (_phase) {
      case VoicePhase.thinking:
      case VoicePhase.speaking:
        _reader = null;
        await _s.readAloud.stop();
        await _session.stop();
        await _listen();
      case VoicePhase.listening:
        await _s.speech.stop();
      case VoicePhase.paused:
        await _listen();
    }
  }

  /// Opens this conversation as a chat, where it carries on in writing.
  void _continueInChat() {
    final conversation = _session.conversation;
    if (conversation != null) _s.sessions.open(conversation);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    final speech = _s.speech;
    final label = switch (_phase) {
      VoicePhase.listening => 'Listening',
      VoicePhase.thinking => 'Thinking',
      VoicePhase.speaking => 'Speaking · tap to stop',
      VoicePhase.paused => 'Tap to talk',
    };
    final mood = switch (_phase) {
      VoicePhase.listening => OrbMood.listening,
      VoicePhase.thinking => OrbMood.thinking,
      VoicePhase.speaking => OrbMood.speaking,
      VoicePhase.paused => OrbMood.idle,
    };
    final modelNotice = speech.modelNotice;
    final notice = modelNotice != null
        ? null
        : speech.errorCode != null && _phase == VoicePhase.paused
        ? speechErrorMessage(speech.errorCode!)
        : null;
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) {
            const bar = 56.0;
            final orb = math.min(260.0, box.maxWidth * 0.66);
            // The orb's centre sits on the screen's vertical middle; the
            // transcript fills the space above it and never reaches it.
            final half = (box.maxHeight - orb) / 2;
            return Column(
              children: [
                SizedBox(
                  height: bar,
                  child: Row(
                    children: [
                      const SizedBox(width: AppSpacing.xs),
                      IconButton(
                        tooltip: 'Close voice mode',
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  height: math.max(0, half - bar),
                  child: _s.settings.voiceTranscript
                      ? _Transcript(heard: _heard, reply: _reply)
                      : null,
                ),
                GestureDetector(
                  onTap: _interrupt,
                  child: Semantics(
                    button: true,
                    label: label,
                    child: VoiceOrb(
                      mood: mood,
                      level: speech.level,
                      words: _s.tts.words,
                      size: orb,
                    ),
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.gutter,
                    ),
                    child: Column(
                      children: [
                        const SizedBox(height: AppSpacing.xs),
                        AnimatedSwitcher(
                          duration: AppMotion.fast,
                          child: Text(
                            label,
                            key: ValueKey(label),
                            style: AithraType.label.copyWith(
                              color: c.textSecondary,
                            ),
                          ),
                        ),
                        if (modelNotice != null) ...[
                          const SizedBox(height: AppSpacing.sm),
                          SpeechNoticeView(speech: speech, notice: modelNotice),
                        ] else if (notice != null) ...[
                          const SizedBox(height: AppSpacing.sm),
                          Text(
                            notice,
                            textAlign: TextAlign.center,
                            style: AithraType.bodySmall.copyWith(
                              color: c.negative,
                            ),
                          ),
                          if (speech.micBlocked)
                            TextButton(
                              onPressed: speech.openAppSettings,
                              child: const Text('Open Settings'),
                            ),
                        ],
                        const Spacer(),
                        // The newest request's actions, compact: an action
                        // in Ask first waits for a tap here.
                        ListenableBuilder(
                          listenable: _session,
                          builder: (context, _) {
                            final newest = _session.messages.firstOrNull;
                            if (newest == null || newest.role != Role.model) {
                              return const SizedBox.shrink();
                            }
                            final chain = _session.chainOf(newest);
                            final acted = [
                              for (final m in chain)
                                if (_session.actions.containsKey(m.id)) m,
                            ];
                            if (acted.isEmpty) return const SizedBox.shrink();
                            final plan = planOf([
                              for (final m in chain)
                                _session.actions[m.id] ?? const <ToolRun>[],
                            ]);
                            return SessionActions(
                              session: _session,
                              message: plan == null
                                  ? acted.last
                                  : chain[plan.anchor],
                              compact: true,
                            );
                          },
                        ),
                        TextButton.icon(
                          onPressed: _continueInChat,
                          icon: const Icon(Icons.keyboard_rounded, size: 18),
                          label: Text(
                            _session.conversation == null
                                ? 'Type instead'
                                : 'Continue in chat',
                          ),
                          style: TextButton.styleFrom(
                            foregroundColor: c.textSecondary,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// What was heard and the reply so far, newest at the bottom, fading out at
/// the top edge as it scrolls.
class _Transcript extends StatelessWidget {
  const _Transcript({required this.heard, required this.reply});

  final String heard;
  final String reply;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    return Stack(
      children: [
        Positioned.fill(
          child: SingleChildScrollView(
            reverse: true,
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.gutter,
              AppSpacing.lg,
              AppSpacing.gutter,
              AppSpacing.lg,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (heard.isNotEmpty)
                  Text(
                    heard,
                    textAlign: TextAlign.center,
                    style: AithraType.title.copyWith(
                      color: c.textSecondary,
                      fontSize: 16,
                    ),
                  ),
                if (heard.isNotEmpty && reply.isNotEmpty)
                  const SizedBox(height: AppSpacing.md),
                if (reply.isNotEmpty)
                  Text(
                    speakable(reply),
                    textAlign: TextAlign.center,
                    style: AithraType.body.copyWith(
                      color: c.textPrimary,
                      fontSize: 17,
                      height: 1.5,
                    ),
                  ),
              ],
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: AppSpacing.xxl,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [c.background, c.background.withValues(alpha: 0)],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
