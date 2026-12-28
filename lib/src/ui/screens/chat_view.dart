import 'dart:async';
import '../../assistant.dart';

import 'package:core_theme/core_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../chat/chat_models.dart';
import '../../chat/chat_session.dart';
import '../../chat/context_builder.dart';
import '../../docs/documents.dart';
import '../../memory/profile.dart';
import '../../quick_actions.dart';
import '../../services.dart';
import '../aithra_type.dart';
import '../widgets/composer.dart';
import '../widgets/file_chip.dart';
import '../widgets/composer_attach.dart';
import '../widgets/library_toggle.dart';
import '../widgets/find_bar.dart';
import '../widgets/greeting.dart';
import '../widgets/markdown_view.dart' show CitationScope;
import '../widgets/message_actions.dart';
import '../widgets/message_bubble.dart';
import '../widgets/perf_hud.dart';
import '../widgets/prompt_shortcut_chips.dart';
import '../widgets/reveal.dart';
import '../widgets/session_actions.dart';
import '../widgets/speed_line.dart';
import 'memories_screen.dart';
import 'models_screen.dart';

/// One chat on the home screen: its messages, the reply in progress and the
/// composer. The session it shows belongs to ChatSessions, so leaving this
/// view never stops a reply; the view only keeps the composer draft and the
/// scroll position.
class ChatView extends StatefulWidget {
  const ChatView({required this.session, super.key});

  final ChatSession session;

  @override
  State<ChatView> createState() => _ChatViewState();
}

class _ChatViewState extends State<ChatView> {
  final _scroll = ScrollController();
  final _composer = ComposerController();
  final _greetedAt = DateTime.now();
  final _reveal = RevealController();
  Timer? _draftTimer;
  late final QuickActions _quickActions;

  /// The user message being rewritten in the composer.
  ChatMessage? _editing;

  /// The user message whose actions are showing, by seq.
  int? _actionsFor;

  ChatSession get _session => widget.session;

  late final Assistant _assistant;

  void _prepareOpening() => unawaited(_session.prepareOpening());

  @override
  void initState() {
    super.initState();
    _session
      ..show()
      ..addListener(_takeReveal)
      ..addListener(_preparePhotos);
    _session.finding.addListener(_findToggled);
    _composer.text.text = _session.conversation?.draft ?? '';
    _composer.text.addListener(_onDraftChanged);
    _composer.summarise = _summarise;
    _composer.compare = _compare;
    _composer.docs.addListener(_prepareDocs);
    _composer.images.addListener(_preparePhotos);
    _session.incoming.addListener(_takeIncoming);
    _takeIncoming();
    _scroll.addListener(() {
      // Reversed list: extentAfter is the distance to the oldest loaded message.
      if (_scroll.position.extentAfter < 800) _session.loadMore();
    });
    _quickActions = context.services.quickActions..addListener(_onQuickAction);
    // A new chat's opening is processed while the user writes its first
    // message (ChatSession.prepareOpening).
    _assistant = context.services.assistant..warm.addListener(_prepareOpening);
    WidgetsBinding.instance.addPostFrameCallback((_) => _prepareOpening());
    WidgetsBinding.instance.addPostFrameCallback((_) => _onQuickAction());
    // A session still held for its reply already has its messages and the
    // reader's place in them is the newest end.
    if (_session.messages.isEmpty) {
      _session.loadMore().then((_) {
        if (mounted) _preparePhotos();
        final offset = _session.conversation?.scroll ?? 0;
        if (offset > 0 && _scroll.hasClients) {
          _scroll.jumpTo(offset.clamp(0, _scroll.position.maxScrollExtent));
        }
        _takeReveal();
      });
    } else {
      _takeReveal();
    }
  }

  /// Has the model come with the part that reads photos while this chat
  /// shows one or is about to be sent one.
  void _preparePhotos() {
    if (_composer.images.value.isEmpty && !_session.showsPhotos) {
      _assistant.photoChats.remove(this);
    } else if (_assistant.photoChats.add(this)) {
      _assistant.warmUp();
    }
  }

  /// Starts reading and indexing each document as it lands in the
  /// composer, so it is ready by the time the question is.
  void _prepareDocs() {
    final preparer = context.services.preparer;
    for (final d in _composer.docs.value) {
      preparer.prepare(d);
    }
  }

  /// Fills the composer with what was shared from another app.
  void _takeIncoming() {
    final item = _session.incoming.value;
    if (item == null) return;
    _session.incoming.value = null;
    if (item.text.isNotEmpty) {
      _composer.text.text = item.text;
      _composer.shared.value = true;
    }
    _composer.images.value = [
      ..._composer.images.value,
      for (final jpeg in item.images) PendingImage(jpeg),
    ];
    _composer.docs.value = [..._composer.docs.value, ...item.documents];
  }

  /// Sends [docs] with a request for their summary, which the summarizer
  /// posts as the reply.
  Future<void> _summarise(List<DocInfo> docs) async {
    final summarizer = context.services.summarizer;
    _composer.clear();
    await _session.send(
      docs.length == 1
          ? 'Summarise ${docs.single.name}'
          : 'Summarise these documents',
      const [],
      docs: docs,
      reply: false,
    );
    final sent = _session.messages.firstOrNull;
    for (final d in _session.attachments[sent?.id] ?? const <DocInfo>[]) {
      unawaited(summarizer.summarize(d));
    }
  }

  /// Sends [docs] with a request to compare them; each gets its share of
  /// the passages the answer reads.
  Future<void> _compare(List<DocInfo> docs) async {
    _composer.clear();
    final sending = _session.send(
      'Compare these documents',
      const [],
      docs: docs,
      compare: true,
    );
    _readReplyAloud();
    await sending;
  }

  /// "Ask about a photo" opened this new chat to pick the photo in it.
  void _onQuickAction() {
    final s = context.services;
    if (!mounted || !identical(s.sessions.current, _session)) return;
    if (s.quickActions.takePhotoRequest()) {
      showAttachMenu(context, _composer);
    }
  }

  /// Shows the message a search asked for (see [ChatSession.reveal]).
  void _takeReveal() {
    final seq = _session.takeReveal();
    if (seq != null) unawaited(_show(seq));
  }

  Future<void> _show(int seq) async {
    await _session.loadThrough(seq);
    // The loaded page is laid out before the list can scroll into it.
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) await _reveal.reveal(seq, _scroll);
  }

  void _findToggled() {
    if (!_session.finding.value) _reveal.clear();
  }

  void _onDraftChanged() {
    if (_composer.text.text.isNotEmpty) _session.onWriting();
    _draftTimer?.cancel();
    _draftTimer = Timer(
      const Duration(milliseconds: 600),
      () => _session.saveDraft(_composer.text.text),
    );
  }

  @override
  void dispose() {
    _assistant.photoChats.remove(this);
    _assistant.warm.removeListener(_prepareOpening);
    _quickActions.removeListener(_onQuickAction);
    _session
      ..removeListener(_takeReveal)
      ..removeListener(_preparePhotos);
    _session.finding.removeListener(_findToggled);
    _reveal.dispose();
    _draftTimer?.cancel();
    _session.incoming.removeListener(_takeIncoming);
    if (_session.conversation != null) {
      _session.saveDraft(_composer.text.text);
      if (_scroll.hasClients) _session.saveScroll(_scroll.offset);
    }
    _composer.dispose();
    _scroll.dispose();
    _session.hide();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _composer.text.text;
    final images = List.of(_composer.images.value);
    final docs = List.of(_composer.docs.value);
    if (text.trim().isEmpty && images.isEmpty && docs.isEmpty) return;
    _composer.clear();
    if (_scroll.hasClients && _scroll.offset > 0) {
      unawaited(
        _scroll.animateTo(
          0,
          duration: AppMotion.base,
          curve: AppMotion.emphasized,
        ),
      );
    }
    final sending = _session.send(text, images, docs: docs);
    _readReplyAloud();
    await sending;
  }

  void _readReplyAloud() {
    final s = context.services;
    if (s.settings.speakReplies) s.readAloud.followReply(_session);
  }

  /// Puts [m] in the composer; sending replaces it and everything after.
  void _edit(ChatMessage m) {
    _composer.text.text = m.content;
    _composer.editing = true;
    _composer.focus.requestFocus();
    setState(() {
      _editing = m;
      _actionsFor = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.services;
    return Stack(
      children: [
        Column(
          children: [
            ValueListenableBuilder(
              valueListenable: _session.finding,
              builder: (context, open, _) => open
                  ? FindBar(session: _session, onShow: _show)
                  : const SizedBox.shrink(),
            ),
            Expanded(
              child: ListenableBuilder(
                listenable: _session,
                builder: (context, _) => _messagesList(context),
              ),
            ),
            _ActivityLine(_session.activity),
            RepaintBoundary(
              child: ListenableBuilder(
                listenable: Listenable.merge([_session, s.assistant]),
                builder: (context, _) => Composer(
                  controller: _composer,
                  speech: s.speech,
                  busy: _session.busy,
                  direct: _session.direct,
                  header: LibraryToggle(session: _session),
                  onSend: () {
                    final editing = _editing;
                    if (_composer.editing && editing != null) {
                      final text = _composer.text.text;
                      _composer.clear();
                      _editing = null;
                      _session.edit(editing, text);
                      _readReplyAloud();
                    } else {
                      _send();
                    }
                  },
                  onStop: _session.stop,
                  onFocus: () {
                    s.assistant.warmUp();
                    s.assistant.holdEmbedder();
                  },
                  onBlur: s.assistant.unholdEmbedder,
                ),
              ),
            ),
          ],
        ),
        const PerfHud(),
      ],
    );
  }

  Widget _messagesList(BuildContext context) {
    final messages = _session.messages;
    final hasError = _session.error != null;
    final busy = _session.busy;
    if (messages.isEmpty && !busy && !hasError) {
      return _session.conversation == null
          ? Greeting(
              now: _greetedAt,
              below: PromptShortcutChips(
                onPick: (p) {
                  _composer.setText(p.prompt);
                  _composer.focus.requestFocus();
                },
              ),
            )
          : const SizedBox.shrink();
    }
    final newest = messages.firstOrNull;
    // A reply is saved under the next seq of its chat (the store appends at
    // its highest seq + 1), so the reply in progress takes the key it will
    // have once saved and keeps its element, laid-out text and all.
    final streamingSeq = newest != null && newest.seq >= 0
        ? newest.seq + 1
        : null;
    // The newest item has a sliver of its own (see SliverKeepReadingPlace);
    // the rest follow in a lazy list.
    final older = busy ? messages : messages.skip(1).toList();
    final index = {for (final (i, m) in older.indexed) ValueKey(m.seq): i};
    return SelectionArea(
      child: CustomScrollView(
        controller: _scroll,
        reverse: true,
        slivers: [
          if (hasError) SliverToBoxAdapter(child: _errorRow(context)),
          if (busy || newest != null)
            SliverKeepReadingPlace(
              child: Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: busy
                    ? RevealAnchor(
                        key: streamingSeq == null
                            ? const ValueKey('reply')
                            : ValueKey(streamingSeq),
                        controller: _reveal,
                        seq: streamingSeq ?? -1,
                        child: ModelTurn(session: _session),
                      )
                    : _item(newest!, newest),
              ),
            ),
          SliverPadding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            sliver: SliverList.builder(
              itemCount: older.length,
              findChildIndexCallback: (key) => index[key],
              itemBuilder: (context, i) => _item(older[i], newest),
            ),
          ),
        ],
      ),
    );
  }

  /// A saved message, anchored for search (see [RevealController]) under
  /// its seq; the reply in progress is anchored the same way, so it keeps
  /// its element once saved.
  Widget _item(ChatMessage m, ChatMessage? newest) => RevealAnchor(
    key: ValueKey(m.seq),
    controller: _reveal,
    seq: m.seq,
    child: _message(m, newest),
  );

  Widget _message(ChatMessage m, ChatMessage? newest) {
    final busy = _session.busy;
    if (m.role == Role.user) {
      return MessageBubble(
        message: m,
        onTap: () =>
            setState(() => _actionsFor = _actionsFor == m.seq ? null : m.seq),
        footer: [
          if (_session.attachments[m.id] case final files?)
            MessageFiles(docs: files),
          if (m.versionCount > 1)
            Align(
              alignment: Alignment.centerRight,
              child: VersionPager(message: m, session: _session),
            ),
          if (_actionsFor == m.seq)
            UserActions(
              message: m,
              session: _session,
              onEdit: busy ? null : () => _edit(m),
            ),
        ],
      );
    }
    final notice = _session.notices[m.seq];
    final sources = _session.sources[m.id];
    final turn = ModelTurn(
      session: _session,
      message: m,
      footer: [
        if (_session.actions.containsKey(m.id))
          SessionActions(session: _session, message: m),
        if (_session.thoughts[m.id] case final thought?) _ThoughtsRow(thought),
        if (_session.sources[m.id] case final sources?)
          SourcesRow(sources: sources),
        if (m.content.isNotEmpty || identical(m, newest)) ...[
          if (m.stats case final stats?) SpeedLine(stats),
          ReplyActions(
            message: m,
            session: _session,
            canRegenerate: identical(m, newest),
            reader: context.services.readAloud,
          ),
        ],
        if (_session.canContinue(m))
          _ContinueRow(onContinue: _session.continueReply),
        if (_session.memoryUpdates[m.seq] case final updates?)
          _MemoryHint(
            updates: updates,
            onUndone: () =>
                setState(() => _session.memoryUpdates.remove(m.seq)),
          ),
        if (notice != null) _NoticeRow(notice),
      ],
    );
    final changed = _modeChange(m);
    final shown = sources == null
        ? turn
        : CitationScope(
            open: {
              for (final src in sources) ...{
                passageHeader(
                  _session.tagName[src.docId] ?? src.name,
                  src.page,
                ): () =>
                    showSource(context, src),
                passageHeader(_session.tagName[src.docId] ?? src.name, 0): () =>
                    showSource(context, src),
              },
            },
            child: turn,
          );
    return changed == null
        ? shown
        : Column(
            children: [
              _ModeDivider(direct: changed),
              shown,
            ],
          );
  }

  /// Whether Direct mode was switched on (true) or off (false) between the
  /// reply before [m] and [m]; null when it was not.
  bool? _modeChange(ChatMessage m) {
    final now = m.stats?.direct;
    if (now == null) return null;
    final list = _session.messages;
    final older = list
        .skip(list.indexOf(m) + 1)
        .where((x) => x.role == Role.model && x.stats?.direct != null)
        .firstOrNull;
    final before = older?.stats!.direct ?? false;
    return before == now ? null : now;
  }

  Widget _errorRow(BuildContext context) {
    final c = SuiteColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.gutter,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, color: c.negative, size: 20),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              _session.error!,
              style: AithraType.bodySmall.copyWith(color: c.negative),
            ),
          ),
          switch (_session.errorAction) {
            ErrorAction.openModels => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const ModelsScreen()),
              ),
              child: const Text('Open Models'),
            ),
            ErrorAction.actOnPhone => TextButton(
              onPressed: () {
                _assistant.settings.update((x) => x.actionsEnabled = true);
                unawaited(_session.retry());
              },
              child: const Text('Turn on'),
            ),
            null => TextButton(
              onPressed: _session.retry,
              child: const Text('Retry'),
            ),
          },
        ],
      ),
    );
  }
}

/// The reasoning behind a reply that was asked to think longer, collapsed.
class _ThoughtsRow extends StatelessWidget {
  const _ThoughtsRow(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: AppSpacing.gutter),
        dense: true,
        leading: Icon(
          Icons.psychology_outlined,
          size: 18,
          color: c.textTertiary,
        ),
        title: Text(
          'Thought it through',
          style: AithraType.caption.copyWith(color: c.textTertiary),
        ),
        childrenPadding: const EdgeInsets.fromLTRB(
          AppSpacing.gutter,
          0,
          AppSpacing.gutter,
          AppSpacing.sm,
        ),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            text.trim(),
            style: AithraType.bodySmall.copyWith(color: c.textSecondary),
          ),
        ],
      ),
    );
  }
}

/// A quiet divider where Direct mode was switched, so the history shows
/// which answers used which mode.
class _ModeDivider extends StatelessWidget {
  const _ModeDivider({required this.direct});

  final bool direct;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.gutter,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        children: [
          Expanded(child: Divider(color: c.border)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
            child: Text(
              direct ? 'Direct mode on' : 'Direct mode off',
              style: AithraType.caption.copyWith(color: c.textTertiary),
            ),
          ),
          Expanded(child: Divider(color: c.border)),
        ],
      ),
    );
  }
}

/// Under a reply that stopped because the model's memory filled: writes the
/// rest onto it.
class _ContinueRow extends StatelessWidget {
  const _ContinueRow({required this.onContinue});

  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.gutter,
        0,
        AppSpacing.gutter,
        AppSpacing.sm,
      ),
      child: Row(
        children: [
          Flexible(
            child: Text(
              'The reply filled the model\'s memory',
              style: AithraType.caption.copyWith(color: c.textTertiary),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          TextButton.icon(
            onPressed: onContinue,
            icon: const Icon(Icons.arrow_forward_rounded, size: 18),
            label: const Text('Continue'),
          ),
        ],
      ),
    );
  }
}

/// A quiet line under a reply after which Aithra updated the user's
/// profile; it fades in and never asks for anything. Tap to see what Aithra
/// remembers, or Undo to put the section back as it was.
class _MemoryHint extends StatelessWidget {
  const _MemoryHint({required this.updates, required this.onUndone});

  final List<MemoryUpdate> updates;
  final VoidCallback onUndone;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    final memories = context.services.memories;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: AppMotion.slow,
      curve: AppMotion.standard,
      builder: (context, t, child) => Opacity(opacity: t, child: child),
      child: InkWell(
        onTap: () => Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => const MemoriesScreen())),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.gutter,
            2,
            AppSpacing.gutter,
            AppSpacing.sm,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.auto_awesome_outlined,
                size: 14,
                color: c.textTertiary,
              ),
              const SizedBox(width: 6),
              Text(
                'Memory updated',
                style: AithraType.caption.copyWith(color: c.textTertiary),
              ),
              ListenableBuilder(
                listenable: memories,
                builder: (context, _) => updates.any(memories.canUndo)
                    ? TextButton(
                        onPressed: () async {
                          // Newest first: an older change to the same
                          // section can be undone once the newer one is.
                          for (final u in updates.reversed) {
                            await memories.undo(u);
                          }
                          onUndone();
                        },
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 40),
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm,
                          ),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          textStyle: AithraType.caption.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        child: const Text('Undo'),
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A quiet line under a reply saying something did not work for it; tap
/// for the details and what to do.
class _NoticeRow extends StatelessWidget {
  const _NoticeRow(this.notice);

  final ReplyNotice notice;

  Future<void> _details(BuildContext context) => showModalBottomSheet<void>(
    context: context,
    builder: (sheet) {
      final c = SuiteColors.of(sheet);
      final s = context.services;
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.gutter,
            AppSpacing.lg,
            AppSpacing.gutter,
            AppSpacing.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                notice.title,
                style: AithraType.h2.copyWith(color: c.textPrimary),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                notice.details,
                style: AithraType.body.copyWith(color: c.textSecondary),
              ),
              const SizedBox(height: AppSpacing.lg),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (notice.recall) ...[
                    TextButton(
                      onPressed: () {
                        Navigator.pop(sheet);
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const ModelsScreen(),
                          ),
                        );
                      },
                      child: const Text('Models'),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    FilledButton(
                      onPressed: () {
                        s.recall.retry();
                        Navigator.pop(sheet);
                      },
                      child: const Text('Try again'),
                    ),
                  ] else
                    FilledButton(
                      onPressed: () => Navigator.pop(sheet),
                      child: const Text('OK'),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    return InkWell(
      onTap: () => _details(context),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.gutter,
          2,
          AppSpacing.gutter,
          AppSpacing.sm,
        ),
        child: Row(
          children: [
            Icon(Icons.info_outline_rounded, size: 14, color: c.warning),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                '${notice.title} · tap for details',
                style: AithraType.caption.copyWith(color: c.textSecondary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// What the reply is doing before it streams, above the composer: "Reading
/// report.pdf, page 2 (2 of 5)".
class _ActivityLine extends StatelessWidget {
  const _ActivityLine(this.activity);

  final ValueListenable<String?> activity;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    return ValueListenableBuilder<String?>(
      valueListenable: activity,
      builder: (context, text, _) => AnimatedSize(
        duration: AppMotion.fast,
        curve: AppMotion.standard,
        child: text == null
            ? const SizedBox(width: double.infinity)
            : Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.gutter,
                  AppSpacing.xs,
                  AppSpacing.gutter,
                  AppSpacing.xs,
                ),
                child: Row(
                  children: [
                    SizedBox.square(
                      dimension: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: c.textTertiary,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        text,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AithraType.caption.copyWith(
                          color: c.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}
