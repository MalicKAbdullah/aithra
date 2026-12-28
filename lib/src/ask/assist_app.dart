import 'dart:async';

import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../platform/native.dart';
import '../ui/aithra_type.dart';
import '../ui/widgets/action_card.dart';
import '../ui/widgets/aithra_mark.dart';
import '../ui/widgets/markdown_view.dart';
import '../ui/widgets/message_bubble.dart';
import 'ask_app.dart';
import 'ask_controller.dart';
import 'assist_controller.dart';

/// The digital assistant sheet (long-press power or a corner swipe), over
/// the app the user was in.
Future<void> runAssist(NativeBridge native) async {
  final base = AskController(native, '', readOnly: true);
  final controller = AssistController(base, native);
  // The sheet opens before the system has handed over the screen; what
  // comes later is added as it arrives.
  controller.follow(native.assistUpdates);
  final results = await Future.wait([
    native.assistContext(),
    AppearanceController.load(),
  ]);
  final context = results[0] as ({String? screenText, Uint8List? screenshot});
  controller.receive({
    'screenText': ?context.screenText,
    'screenshot': ?context.screenshot,
  });
  runApp(
    AskApp(
      controller: base,
      appearance: results[1] as AppearanceController,
      sheet: (_) => AssistSheet(controller: controller),
    ),
  );
  await base.start();
}

/// The sheet: what Aithra can see of the screen, a question field, and the
/// conversation with its action cards.
class AssistSheet extends StatefulWidget {
  const AssistSheet({required this.controller, super.key});

  final AssistController controller;

  @override
  State<AssistSheet> createState() => _AssistSheetState();
}

class _AssistSheetState extends State<AssistSheet> {
  final _question = TextEditingController();

  AssistController get _c => widget.controller;

  @override
  void dispose() {
    _question.dispose();
    _c.dispose();
    super.dispose();
  }

  void _send([String? text]) {
    final q = text ?? _question.text;
    if (q.trim().isEmpty) return;
    _question.clear();
    unawaited(_c.ask(q));
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final c = SuiteColors.of(context);
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              onTap: _c.close,
              child: const ColoredBox(color: Color(0x66000000)),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight:
                      (media.size.height - media.viewInsets.bottom) * 0.9,
                  maxWidth: 640,
                ),
                child: ListenableBuilder(
                  listenable: Listenable.merge([_c, _c.base]),
                  builder: (context, _) => DecoratedBox(
                    decoration: BoxDecoration(
                      color: c.surface,
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(AppSpacing.radiusXl),
                      ),
                    ),
                    child: SafeArea(top: false, child: _body(context, c)),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, SuiteColors c) {
    final base = _c.base;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.gutter,
        AppSpacing.md,
        AppSpacing.gutter,
        AppSpacing.md,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const AithraMark(size: 26),
              const SizedBox(width: AppSpacing.sm),
              Text(
                'Ask Aithra',
                style: AithraType.title.copyWith(color: c.textPrimary),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Close',
                icon: Icon(Icons.close_rounded, color: c.textSecondary),
                onPressed: _c.close,
              ),
            ],
          ),
          if (base.blocker != null)
            AskBlocked(
              blocker: base.blocker!,
              onOpen: () => base.native.askOpenChat(),
            )
          // The model and settings are still loading.
          else if (!base.ready)
            const SizedBox(height: 96)
          else ...[
            _seeing(c),
            const SizedBox(height: AppSpacing.sm),
            Flexible(child: _conversation(c)),
            if (_c.error case final e?)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.sm),
                child: Text(
                  e,
                  style: AithraType.bodySmall.copyWith(color: c.negative),
                ),
              ),
            const SizedBox(height: AppSpacing.sm),
            if (_c.entries.isEmpty) _suggestions(),
            _field(c),
            if (_c.entries.isNotEmpty && !_c.busy)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: _c.continueInChat,
                  child: const Text('Continue in Aithra'),
                ),
              ),
          ],
        ],
      ),
    );
  }

  /// What Aithra was given about the screen, so the user knows.
  Widget _seeing(SuiteColors c) {
    final text = _c.screenText;
    final shot = _c.screenshotUsed;
    final parts = [
      if (text != null && text.trim().isNotEmpty) 'the text on your screen',
      if (shot == true) 'a screenshot',
    ];
    final message = parts.isEmpty
        ? 'Aithra could not read this screen. Ask anything.'
        : 'Aithra can see ${parts.join(' and ')}. It stays on this phone.'
              '${shot == false ? ' The model cannot read screenshots; choose one that understands images in Models.' : ''}';
    return Text(
      message,
      style: AithraType.bodySmall.copyWith(color: c.textSecondary),
    );
  }

  Widget _conversation(SuiteColors c) => ListView(
    shrinkWrap: true,
    children: [
      for (final e in _c.entries)
        switch (e) {
          AssistQuestion(:final text) => Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Align(
              alignment: Alignment.centerRight,
              child: Text(
                text,
                style: AithraType.body.copyWith(color: c.textPrimary),
              ),
            ),
          ),
          final AssistReply r => Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (r.text.isNotEmpty) MarkdownView(r.text),
                if (r.runs.isNotEmpty)
                  ActionCards(
                    runs: [
                      for (final (i, _) in r.runs.indexed)
                        (r.runs[i], _c.controls(r, i)),
                    ],
                    host: ActionsHost(_c.base.tools),
                    compact: true,
                  ),
              ],
            ),
          ),
        },
      if (_c.busy)
        ValueListenableBuilder(
          valueListenable: _c.answer,
          builder: (context, text, _) => Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: text.isEmpty
                ? switch (_c.doing) {
                    final doing? => DoingLine(doing),
                    null => const LinearProgressIndicator(),
                  }
                : MarkdownView(text),
          ),
        ),
    ],
  );

  Widget _suggestions() => Padding(
    padding: const EdgeInsets.only(bottom: AppSpacing.sm),
    child: Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: [
        for (final q in const [
          'Summarize what is on my screen.',
          'Explain this screen.',
        ])
          ActionChip(label: Text(q), onPressed: () => _send(q)),
      ],
    ),
  );

  Widget _field(SuiteColors c) => Container(
    decoration: BoxDecoration(
      color: c.surfaceAlt,
      borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
    ),
    child: Row(
      children: [
        Expanded(
          child: TextField(
            controller: _question,
            textInputAction: TextInputAction.send,
            onSubmitted: _send,
            decoration: const InputDecoration(
              hintText: 'Ask about this screen, or ask me to do something',
              border: InputBorder.none,
              contentPadding: EdgeInsets.all(AppSpacing.md),
            ),
          ),
        ),
        if (_c.busy)
          IconButton(
            tooltip: 'Stop',
            icon: const Icon(Icons.stop_rounded),
            onPressed: _c.stop,
          )
        else
          IconButton(
            tooltip: 'Ask',
            icon: const Icon(Icons.arrow_upward_rounded),
            onPressed: _send,
          ),
      ],
    ),
  );
}
