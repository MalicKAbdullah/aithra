import 'package:core_theme/core_theme.dart';
import 'package:core_ui/core_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../assistant.dart';
import '../../chat/chat_session.dart';
import '../../models/download_state.dart';
import '../../services.dart';
import '../aithra_type.dart';
import '../widgets/chat_drawer.dart';
import '../widgets/direct_intro.dart';
import '../widgets/home_star_card.dart';
import '../widgets/quick_action_handler.dart';
import '../widgets/update_card.dart';
import 'chat_view.dart';
import 'models_screen.dart';
import 'voice_mode_screen.dart';

/// The app's home: always a chat, a new one at launch, with every other
/// chat in the drawer. Which chat shows is ChatSessions.current, so a chat
/// can be opened from anywhere (the drawer, voice mode).
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.services;
    return QuickActionHandler(
      child: ListenableBuilder(
        listenable: s.sessions,
        builder: (context, _) {
          final session = s.sessions.current;
          return Scaffold(
            drawer: const ChatDrawer(),
            drawerEdgeDragWidth: 32,
            appBar: AppBar(
              titleSpacing: 0,
              leading: Builder(
                builder: (context) => IconButton(
                  tooltip: 'Chats',
                  icon: const Icon(Icons.menu_rounded),
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    Scaffold.of(context).openDrawer();
                  },
                ),
              ),
              title: _Title(session),
              actions: [
                IconButton(
                  tooltip: 'Voice mode',
                  icon: const Icon(Icons.graphic_eq_rounded),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const VoiceModeScreen(),
                    ),
                  ),
                ),
                ListenableBuilder(
                  listenable: session,
                  builder: (context, _) => session.conversation == null
                      ? const SizedBox.shrink()
                      : IconButton(
                          tooltip: 'New chat',
                          icon: const Icon(Icons.edit_square),
                          onPressed: () {
                            HapticFeedback.selectionClick();
                            s.sessions.startNew();
                          },
                        ),
                ),
                _ChatMenu(session),
              ],
            ),
            body: Column(
              children: [
                const _StatusBanner(),
                UpdateCard(updates: s.updates),
                HomeStarCard(
                  prompt: s.star,
                  session: session,
                  assistant: s.assistant,
                  updates: s.updates,
                ),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: AppMotion.fast,
                    switchInCurve: AppMotion.standard,
                    switchOutCurve: AppMotion.standard,
                    child: ChatView(key: ObjectKey(session), session: session),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// The open chat's title over the model that answers.
class _Title extends StatelessWidget {
  const _Title(this.session);

  final ChatSession session;

  @override
  Widget build(BuildContext context) {
    final s = context.services;
    final c = SuiteColors.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([session, s.chats, s.assistant]),
      builder: (context, _) {
        final id = session.conversation?.id;
        final title = id == null
            ? 'Aithra'
            : s.chats.items.where((x) => x.id == id).firstOrNull?.title ??
                  session.conversation!.title;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AithraType.chatTitle.copyWith(color: c.textPrimary),
            ),
            const SizedBox(height: 1),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (session.direct) ...const [DirectPill(), SizedBox(width: 6)],
                Flexible(
                  child: Text(
                    session.private
                        ? 'Private · ${_modelLine(s)}'
                        : _modelLine(s),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AithraType.caption.copyWith(color: c.textTertiary),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  static String _modelLine(Services s) {
    final m = s.assistant.activeModel;
    if (m == null) return 'No model';
    final b = s.assistant.backendFor(m);
    return b == null ? m.name : '${m.name} · ${b.label}';
  }
}

/// The chat on screen: find, export, private, and once it has been saved,
/// rename and delete.
class _ChatMenu extends StatelessWidget {
  const _ChatMenu(this.session);

  final ChatSession session;

  @override
  Widget build(BuildContext context) {
    final s = context.services;
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final conv = session.conversation;
        return PopupMenuButton<String>(
          onSelected: (action) async {
            switch (action) {
              case 'private':
                await session.setPrivate(!session.private);
              case 'direct':
                if (session.direct || await confirmDirectMode(context)) {
                  await session.setDirect(!session.direct);
                }
              case 'act':
                s.settings.update((x) => x.actionsEnabled = !x.actionsEnabled);
                // An empty chat's prompt opens differently now.
                await session.prepareOpening();
              case 'find':
                session.finding.value = true;
              case 'markdown' || 'pdf':
                await session.export(pdf: action == 'pdf');
              case 'rename' || 'delete':
                // Only offered for a saved chat.
                final saved = conv!;
                final title =
                    s.chats.items
                        .where((x) => x.id == saved.id)
                        .firstOrNull
                        ?.title ??
                    saved.title;
                if (action == 'rename') {
                  final renamed = await renameDialog(context, title);
                  if (renamed != null && renamed.isNotEmpty) {
                    await s.chats.rename(saved.id, renamed);
                  }
                } else if (await confirmDelete(context, title)) {
                  await s.sessions.delete(saved.id);
                }
            }
          },
          itemBuilder: (_) => [
            CheckedPopupMenuItem(
              value: 'direct',
              checked: session.direct,
              child: const Text('Direct mode'),
            ),
            CheckedPopupMenuItem(
              value: 'private',
              checked: session.private,
              child: const Text('Private chat'),
            ),
            CheckedPopupMenuItem(
              value: 'act',
              checked: s.settings.actionsEnabled,
              child: const Text('Act on your phone'),
            ),
            if (conv != null) ...const [
              PopupMenuItem(value: 'find', child: Text('Find in chat')),
              PopupMenuItem(value: 'pdf', child: Text('Export as PDF')),
              PopupMenuItem(
                value: 'markdown',
                child: Text('Export as Markdown'),
              ),
              PopupMenuItem(value: 'rename', child: Text('Rename')),
              PopupMenuItem(value: 'delete', child: Text('Delete chat')),
            ],
          ],
        );
      },
    );
  }
}

/// What stands between the user and a reply: no model, a download, or tuning;
/// otherwise a newer file of the model, until its offer has been opened.
class _StatusBanner extends StatelessWidget {
  const _StatusBanner();

  @override
  Widget build(BuildContext context) {
    final s = context.services;
    return ListenableBuilder(
      listenable: Listenable.merge([s.models, s.assistant, s.modelSwitch]),
      builder: (context, _) {
        if (!s.models.loaded) return const SizedBox.shrink();
        final tuning = s.assistant.calibrating;
        Widget banner(
          String title,
          String message, {
          VoidCallback? onTap,
          String? action,
        }) => Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.gutter,
            0,
            AppSpacing.gutter,
            AppSpacing.sm,
          ),
          child: AppBanner(
            title: title,
            message: message,
            actionLabel: action,
            onAction: onTap,
          ),
        );
        void openModels() => Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => const ModelsScreen()));
        if (tuning != null) {
          return banner(
            'Tuning for your phone',
            tuning.givesWay
                ? 'Testing ${tuning.label}. You can chat meanwhile. ${CalibrationStatus.ifLeft}'
                : 'Testing ${tuning.label} (${tuning.done + 1} of ${tuning.total}). Chats work once this finishes. ${CalibrationStatus.ifLeft}',
          );
        }
        if (s.modelSwitch.unseen) {
          return banner(
            s.modelSwitch.repairs
                ? '${s.modelSwitch.to!.name} needs another file here'
                : 'A faster ${s.modelSwitch.to!.name} is ready',
            s.modelSwitch.repairs
                ? 'The one you have does not run on this phone.'
                : 'It takes the place of the one you have.',
            onTap: openModels,
            action: 'See',
          );
        }
        if (s.assistant.activeModel != null) return const SizedBox.shrink();
        final suggested = s.assistant.recommended;
        if (suggested == null) return const SizedBox.shrink();
        final download = s.models.availability(suggested);
        if (download is Downloading) {
          final pct = ((download.fraction ?? 0) * 100).round();
          return banner(
            'Downloading ${suggested.name}',
            download.waitingReason ?? '$pct% · you can leave the app',
            onTap: openModels,
            action: 'Details',
          );
        }
        return banner(
          'No model yet',
          'Download one to start chatting.',
          onTap: openModels,
          action: 'Models',
        );
      },
    );
  }
}
