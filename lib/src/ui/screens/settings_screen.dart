import 'package:core_lock/core_lock.dart';
import 'package:core_star/core_star.dart';
import 'package:core_theme/core_theme.dart';
import 'package:core_ui/core_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services.dart';
import '../../voice/speech_service.dart';
import '../aithra_type.dart';
import '../widgets/direct_intro.dart';
import '../widgets/section_label.dart';
import '../widgets/update_tiles.dart';
import 'custom_instructions_screen.dart';
import 'library_screen.dart';
import 'linked_apps_screen.dart';
import 'memories_screen.dart';
import 'models_screen.dart';
import 'performance_screen.dart';
import 'prompt_shortcuts_screen.dart';
import 'read_aloud_screen.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  /// Separators start at the row text: 16 padding + 36 badge + 14 gap.
  static const double _indent = 66;

  void _push(BuildContext context, Widget screen) => Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => screen));

  Future<void> _toggleDirect(BuildContext context, bool on) async {
    final s = context.services;
    if (on && !await confirmDirectMode(context)) return;
    await s.settings.update((x) => x.directDefault = on);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.services;
    final c = SuiteColors.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.gutter,
          0,
          AppSpacing.gutter,
          AppSpacing.xxl,
        ),
        children: [
          const SectionLabel('Assistant', first: true),
          RowGroup(
            separatorIndent: _indent,
            children: [
              ListenableBuilder(
                listenable: s.assistant,
                builder: (context, _) {
                  final m = s.assistant.activeModel;
                  final b = m == null ? null : s.assistant.backendFor(m);
                  return SettingsTile(
                    icon: Icons.memory_rounded,
                    title: 'Models',
                    subtitle: m == null
                        ? 'No model downloaded'
                        : '${m.name}${b == null ? '' : ' · ${b.label}'}',
                    onTap: () => _push(context, const ModelsScreen()),
                  );
                },
              ),
              ListenableBuilder(
                listenable: s.settings,
                builder: (context, _) {
                  final about = s.settings.aboutUser;
                  final style = s.settings.replyStyle;
                  return SettingsTile(
                    icon: Icons.tune_rounded,
                    title: 'Custom instructions',
                    subtitle: about.isEmpty && style.isEmpty
                        ? 'Tell Aithra about you and how to respond'
                        : oneLinePreview(about.isEmpty ? style : about),
                    onTap: () =>
                        _push(context, const CustomInstructionsScreen()),
                  );
                },
              ),
              ListenableBuilder(
                listenable: s.settings,
                builder: (context, _) => SettingsTile(
                  icon: Icons.chat_bubble_outline_rounded,
                  title: 'Direct mode for new chats',
                  subtitle: s.settings.directDefault
                      ? 'Frank answers without warnings or disclaimers'
                      : 'Off · you can turn it on in any chat',
                  onTap: () =>
                      _toggleDirect(context, !s.settings.directDefault),
                  trailing: Switch(
                    value: s.settings.directDefault,
                    onChanged: (v) => _toggleDirect(context, v),
                  ),
                ),
              ),
            ],
          ),
          const SectionLabel('Memory'),
          RowGroup(
            separatorIndent: _indent,
            children: [
              ListenableBuilder(
                listenable: Listenable.merge([s.memories, s.settings]),
                builder: (context, _) => SettingsTile(
                  icon: Icons.auto_awesome_outlined,
                  title: 'Memory',
                  subtitle: !s.settings.memoryEnabled
                      ? 'Off'
                      : s.memories.tidyReport != null
                      ? 'Aithra tidied your memory · Review'
                      : 'On · ${s.memories.count} saved on this phone',
                  onTap: () => _push(context, const MemoriesScreen()),
                ),
              ),
            ],
          ),
          const SectionLabel('Actions'),
          RowGroup(
            separatorIndent: _indent,
            children: [
              ListenableBuilder(
                listenable: s.settings,
                builder: (context, _) => SettingsTile(
                  icon: Icons.touch_app_outlined,
                  title: 'Act on your phone',
                  subtitle: s.settings.actionsEnabled
                      ? 'Set alarms, add events, open apps and more'
                      : 'Off · Aithra only answers',
                  onTap: () => s.settings.update(
                    (x) => x.actionsEnabled = !x.actionsEnabled,
                  ),
                  trailing: Switch(
                    value: s.settings.actionsEnabled,
                    onChanged: (v) =>
                        s.settings.update((x) => x.actionsEnabled = v),
                  ),
                ),
              ),
              ListenableBuilder(
                listenable: s.settings,
                builder: (context, _) => SettingsTile(
                  icon: Icons.apps_outlined,
                  title: 'Linked apps',
                  subtitle: s.settings.autoRun
                      ? 'Clock, Calendar, Phone and more · Auto'
                      : 'Clock, Calendar, Phone and more · Ask first',
                  onTap: () => _push(context, const LinkedAppsScreen()),
                ),
              ),
              const _AssistantSetting(),
            ],
          ),
          const SectionLabel('Library'),
          RowGroup(
            separatorIndent: _indent,
            children: [
              ListenableBuilder(
                listenable: s.library,
                builder: (context, _) => SettingsTile(
                  icon: Icons.folder_copy_outlined,
                  title: 'Library',
                  subtitle: s.library.folderCount == 0
                      ? 'Let Aithra answer from your folders of documents'
                      : '${s.library.folderCount} '
                            '${s.library.folderCount == 1 ? 'folder' : 'folders'}'
                            '${s.library.running ? ' · Indexing' : ''}',
                  onTap: () => _push(context, const LibraryScreen()),
                ),
              ),
            ],
          ),
          const SectionLabel('Shortcuts'),
          RowGroup(
            separatorIndent: _indent,
            children: [
              ListenableBuilder(
                listenable: s.settings,
                builder: (context, _) => SettingsTile(
                  icon: Icons.bolt_rounded,
                  title: 'Prompt shortcuts',
                  subtitle: s.settings.promptShortcuts.isEmpty
                      ? 'None'
                      : oneLinePreview(
                          s.settings.promptShortcuts
                              .map((p) => p.label)
                              .join(', '),
                        ),
                  onTap: () => _push(context, const PromptShortcutsScreen()),
                ),
              ),
            ],
          ),
          const SectionLabel('Voice'),
          RowGroup(
            separatorIndent: _indent,
            children: [
              const _VoiceStatus(),
              ListenableBuilder(
                listenable: s.settings,
                builder: (context, _) => SettingsTile(
                  icon: Icons.volume_up_outlined,
                  title: 'Read aloud',
                  subtitle: s.settings.speakReplies
                      ? 'Every reply is read aloud'
                      : 'Language, voice and speed',
                  onTap: () => _push(context, const ReadAloudScreen()),
                ),
              ),
              ListenableBuilder(
                listenable: s.settings,
                builder: (context, _) => SettingsTile(
                  icon: Icons.subtitles_outlined,
                  title: 'Show transcript in voice mode',
                  subtitle: s.settings.voiceTranscript
                      ? 'Your words and the reply appear above the orb'
                      : 'Only the orb; replies are spoken',
                  onTap: () => s.settings.update(
                    (x) => x.voiceTranscript = !x.voiceTranscript,
                  ),
                  trailing: Switch(
                    value: s.settings.voiceTranscript,
                    onChanged: (v) =>
                        s.settings.update((x) => x.voiceTranscript = v),
                  ),
                ),
              ),
            ],
          ),
          const SectionLabel('Replies'),
          RowGroup(
            separatorIndent: _indent,
            children: [
              ListenableBuilder(
                listenable: s.settings,
                builder: (context, _) => SettingsTile(
                  icon: Icons.speed_rounded,
                  title: 'Show speed under replies',
                  subtitle: 'Tokens per second and time to first word',
                  onTap: () =>
                      s.settings.update((x) => x.showSpeed = !x.showSpeed),
                  trailing: Switch(
                    value: s.settings.showSpeed,
                    onChanged: (v) => s.settings.update((x) => x.showSpeed = v),
                  ),
                ),
              ),
            ],
          ),
          const SectionLabel('Appearance and privacy'),
          RowGroup(
            separatorIndent: _indent,
            children: [AppearanceSetting(controller: s.appearance)],
          ),
          const SizedBox(height: AppSpacing.md),
          AppLockSettings(controller: s.lock),
          const SectionLabel('Updates'),
          UpdateTiles(
            updates: s.updates,
            settings: s.settings,
            separatorIndent: _indent,
          ),
          const SectionLabel('Advanced'),
          RowGroup(
            separatorIndent: _indent,
            children: [
              SettingsTile(
                icon: Icons.speed_rounded,
                title: 'Performance',
                subtitle: 'Speed test results and diagnostics',
                onTap: () => _push(context, const PerformanceScreen()),
              ),
              StarTile(prompt: s.star),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            'Aithra runs its model on this phone. It connects to the internet '
            'only to download model files from Hugging Face and, unless you '
            'switch it off above, to ask GitHub whether a newer version '
            'exists, which sends nothing about you. Chats, photos '
            'and memories are encrypted with a key kept in Android Keystore, '
            'and are never backed up to the cloud.',
            style: AithraType.bodySmall.copyWith(color: c.textTertiary),
          ),
        ],
      ),
    );
  }
}

/// Whether Aithra is the phone's digital assistant, and the way to the
/// system picker (long-press power or a corner swipe opens it).
class _AssistantSetting extends StatefulWidget {
  const _AssistantSetting();

  @override
  State<_AssistantSetting> createState() => _AssistantSettingState();
}

class _AssistantSettingState extends State<_AssistantSetting>
    with WidgetsBindingObserver {
  late Future<bool> _isDefault = context.services.native.assistIsDefault();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Back from the system picker.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      setState(() => _isDefault = context.services.native.assistIsDefault());
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _isDefault,
    builder: (context, snap) => SettingsTile(
      icon: Icons.assistant_outlined,
      title: 'Default assistant',
      subtitle: snap.data == true
          ? 'Aithra is your assistant: long-press power or swipe from a '
                'corner to ask about the screen'
          : 'Make Aithra the assistant that opens on long-press power or a '
                'corner swipe, and can read the screen you ask from. '
                'Everything stays on this phone.',
      onTap: context.services.native.assistOpenSettings,
    ),
  );
}

/// [text] on one line, for a settings subtitle.
String oneLinePreview(String text) =>
    text.replaceAll(RegExp(r'\s+'), ' ').trim();

class _VoiceStatus extends StatefulWidget {
  const _VoiceStatus();

  @override
  State<_VoiceStatus> createState() => _VoiceStatusState();
}

class _VoiceStatusState extends State<_VoiceStatus> {
  @override
  void initState() {
    super.initState();
    context.services.speech.checkStatus();
  }

  @override
  Widget build(BuildContext context) {
    final speech = context.services.speech;
    return ListenableBuilder(
      listenable: speech,
      builder: (context, _) {
        final onDevice = speech.onDeviceAvailable;
        final lang = speech.language ?? 'your language';
        final notice = speech.modelNotice;
        final subtitle = notice != null
            ? notice.text
            : onDevice == null
            ? 'Checking…'
            : !onDevice
            ? 'On-device recognition unavailable; using the system recognizer offline when possible'
            : switch (speech.model) {
                SpeechModel.checking || SpeechModel.unknown => 'Checking…',
                SpeechModel.installed =>
                  'On-device speech recognition ready · $lang',
                SpeechModel.pending =>
                  'Android is downloading the speech model for $lang',
                SpeechModel.missing =>
                  'Speech model for $lang is not downloaded · tap to download',
                SpeechModel.unsupported =>
                  'Android\'s on-device recognizer has no model for $lang',
              };
        final report = speech.report;
        return Column(
          children: [
            SettingsTile(
              icon: Icons.mic_none_rounded,
              title: 'Speech recognition',
              subtitle: subtitle,
              onTap:
                  speech.model == SpeechModel.missing && !speech.download.active
                  ? speech.downloadLanguage
                  : speech.openSettings,
            ),
            if (report != null)
              SettingsTile(
                icon: Icons.content_copy_rounded,
                title: 'Copy speech details',
                subtitle: 'Language sent: ${report.sent}',
                showChevron: false,
                onTap: () async {
                  await Clipboard.setData(
                    ClipboardData(text: report.toString()),
                  );
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Speech details copied')),
                    );
                  }
                },
              ),
          ],
        );
      },
    );
  }
}
