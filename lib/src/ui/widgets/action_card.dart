import 'dart:async';

import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';

import '../../tools/tool.dart';
import '../../tools/tool_kit.dart';
import '../../tools/tool_run.dart';
import '../aithra_type.dart';
import 'action_edit_sheet.dart';
import 'app_glyph.dart';

/// What a card can do with its run. A control left null is not offered
/// where the card shows (the assist sheet edits and retries nothing).
class RunControls {
  const RunControls({
    required this.confirm,
    required this.cancel,
    this.retry,
    this.undo,
    this.edit,
    this.choose,
  });

  final VoidCallback confirm;

  /// Declines a proposal, or stops a running provider call.
  final VoidCallback cancel;
  final VoidCallback? retry;

  /// Reverses a done action; the reason it could not be, if so.
  final Future<String?> Function()? undo;

  /// Changes a proposal's arguments; the reason they cannot run, if so.
  final Future<String?> Function(Map<String, Object?> args)? edit;

  /// Settles a proposal that waits on the user's pick, and runs it.
  final Future<void> Function(Choice choice)? choose;
}

/// What cards need from the app: icons and names of the apps that act,
/// and opening results and fixes.
class ActionsHost {
  const ActionsHost(this.kit, {this.openLinkedApp});

  final ToolKit kit;

  /// Opens a linked app's page (a fix that turns it on); null where Linked
  /// apps cannot open.
  final void Function(String appId)? openLinkedApp;

  Future<void> open(Map<String, Object?> intent) => kit.open(intent);

  /// Acts on [fix]. A permission Android no longer asks for is changed in
  /// Aithra's app settings.
  Future<void> fix(Fix fix) async {
    switch (fix) {
      case IntentFix(:final intent):
        await kit.open(intent);
      case PermissionFix(:final permission):
        if (!await kit.env.permission(permission)) {
          await kit.open(appSettings);
        }
      case TurnOnFix(:final app):
        openLinkedApp?.call(app);
    }
  }

  bool canFix(Fix fix) => fix is! TurnOnFix || openLinkedApp != null;
}

/// Aithra's page in Android settings, where its permissions are changed.
const appSettings = {
  'action': 'android.settings.APPLICATION_DETAILS_SETTINGS',
  'uri': 'package:dev.abdullah.aithra',
};

/// The tool calls of a reply, each with its controls: a card per action,
/// and a quiet line per read-only answer.
class ActionCards extends StatelessWidget {
  const ActionCards({
    required this.runs,
    required this.host,
    this.compact = false,
    super.key,
  });

  final List<(ToolRun, RunControls)> runs;
  final ActionsHost host;

  /// One line and at most one button per action (assist sheet, voice).
  final bool compact;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (run, controls) in runs)
        if (nothingCameOf(run))
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Text(
              'Nothing was done on your phone',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          )
        else if (run.state != RunState.rejected || run.failure != null)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: compact
                ? CompactActionCard(run: run, controls: controls, host: host)
                : isReadLine(run)
                ? ReadLine(run: run, host: host)
                : ActionCard(run: run, controls: controls, host: host),
          ),
    ],
  );
}

/// Whether [run] is a request that led to no call. The model tells why in
/// words, which can say that it was done, so the app says that it was not.
bool nothingCameOf(ToolRun run) =>
    run.state == RunState.rejected &&
    run.failure == null &&
    run.handoff != null;

/// A read-only answer the model goes on to tell in words: one quiet line.
bool isReadLine(ToolRun run) =>
    run.risk == ToolRisk.readOnly &&
    (run.state == RunState.running ||
        (run.state == RunState.done && run.outcome!.kind == OutcomeKind.read));

/// The app shown at the top of a run's card: the one that did the work,
/// else the one behind its linked app.
class RunApp extends StatelessWidget {
  const RunApp({
    required this.run,
    required this.host,
    required this.size,
    this.showName = true,
    super.key,
  });

  final ToolRun run;
  final ActionsHost host;
  final double size;
  final bool showName;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    final known = run.outcome?.handler;
    Widget row(AppRef? app) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppGlyph(
          kit: host.kit,
          app: app,
          fallback: appIconFor(run.app),
          size: size,
        ),
        if (showName) ...[
          const SizedBox(width: AppSpacing.sm),
          Flexible(
            child: Text(
              app?.label ?? host.kit.titleFor(run.app),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AithraType.caption.copyWith(
                color: c.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ],
    );
    if (known != null) return row(known);
    return FutureBuilder<AppRef?>(
      future: host.kit.handlerFor(run.app),
      builder: (context, snap) => row(snap.data),
    );
  }
}

/// What a run's card says: its headline and detail in the run's state.
({String headline, String? detail}) runWords(ToolRun run) =>
    switch (run.state) {
      RunState.pending => (headline: run.title, detail: run.summary),
      RunState.running => (
        headline: run.title,
        detail: run.status ?? run.summary,
      ),
      RunState.done => (
        headline: run.outcome!.headline,
        detail: run.outcome!.detail,
      ),
      RunState.undone => (headline: run.outcome!.headline, detail: 'Undone'),
      RunState.failed || RunState.rejected => (
        headline: run.failure!.headline,
        detail: run.summary.isEmpty ? null : run.summary,
      ),
      RunState.declined => (headline: run.title, detail: 'Cancelled'),
      RunState.skipped => (headline: run.title, detail: 'Not confirmed'),
    };

/// The small mark at a card's top right that says how the run stands.
class RunStateGlyph extends StatelessWidget {
  const RunStateGlyph({required this.run, required this.size, super.key});

  final ToolRun run;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    final still = MediaQuery.disableAnimationsOf(context);
    final Widget glyph = switch (run.state) {
      RunState.running =>
        still
            ? Icon(Icons.more_horiz_rounded, size: size, color: c.accent)
            : SizedBox.square(
                dimension: size - 4,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: c.accent,
                ),
              ),
      RunState.done when run.outcome!.kind == OutcomeKind.awaitingUser => Icon(
        Icons.open_in_new_rounded,
        size: size,
        color: c.textSecondary,
      ),
      RunState.done => Icon(
        Icons.check_circle_rounded,
        size: size,
        color: c.positive,
      ),
      RunState.failed || RunState.rejected => Icon(
        Icons.error_outline_rounded,
        size: size,
        color: c.warning,
      ),
      RunState.undone => Icon(
        Icons.undo_rounded,
        size: size,
        color: c.textTertiary,
      ),
      RunState.pending ||
      RunState.declined ||
      RunState.skipped => SizedBox.square(dimension: size),
    };
    return SizedBox.square(
      dimension: size,
      child: Center(
        child: AnimatedSwitcher(
          duration: still ? Duration.zero : AppMotion.fast,
          switchInCurve: AppMotion.standard,
          child: KeyedSubtree(key: ValueKey(run.state), child: glyph),
        ),
      ),
    );
  }
}

/// Buttons in a card: the theme's, at the compact height a card affords.
final ButtonStyle _cardButton = ButtonStyle(
  minimumSize: const WidgetStatePropertyAll(Size(0, AppSpacing.buttonHeightSm)),
  padding: const WidgetStatePropertyAll(
    EdgeInsets.symmetric(horizontal: AppSpacing.md),
  ),
  visualDensity: VisualDensity.compact,
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
);

/// A button of a card: [primary] is the one thing asked of the user.
class CardButton extends StatelessWidget {
  const CardButton(this.label, this.onPressed, {this.kind, super.key});

  final String label;
  final VoidCallback onPressed;
  final CardButtonKind? kind;

  @override
  Widget build(BuildContext context) => switch (kind) {
    CardButtonKind.primary => FilledButton(
      style: _cardButton,
      onPressed: onPressed,
      child: Text(label),
    ),
    CardButtonKind.tonal => FilledButton.tonal(
      style: _cardButton,
      onPressed: onPressed,
      child: Text(label),
    ),
    null => TextButton(
      style: _cardButton,
      onPressed: onPressed,
      child: Text(label),
    ),
  };
}

enum CardButtonKind { primary, tonal }

/// The buttons a run offers in its state, at most two.
List<CardButton> runButtons(
  BuildContext context,
  ToolRun run,
  RunControls controls,
  ActionsHost host,
) {
  switch (run.state) {
    case RunState.pending when run.choices.isNotEmpty:
      // The choices themselves are the way forward; see [ChoiceList].
      return [CardButton('Cancel', controls.cancel)];
    case RunState.pending:
      return [
        CardButton(run.verb, controls.confirm, kind: CardButtonKind.primary),
        CardButton('Cancel', controls.cancel),
      ];
    case RunState.running:
      // Built-in actions end at once; a provider app may keep working.
      return [
        if (run.app?.startsWith('ext:') ?? false)
          CardButton('Stop', controls.cancel),
      ];
    case RunState.done:
      final outcome = run.outcome!;
      final undo = controls.undo;
      return [
        if (outcome.view case final view?)
          CardButton(
            'View in ${view.app.label}',
            () => unawaited(host.open(view.intent)),
            kind: CardButtonKind.tonal,
          ),
        if (outcome.undo != null && undo != null)
          CardButton('Undo', () => unawaited(_undo(context, undo))),
      ];
    case RunState.failed || RunState.rejected:
      final failure = run.failure!;
      final retry = controls.retry;
      return [
        if (failure.fix case final fix? when host.canFix(fix))
          CardButton(
            fix.label,
            () => unawaited(host.fix(fix)),
            kind: CardButtonKind.tonal,
          ),
        if (failure.retry && retry != null && run.state == RunState.failed)
          CardButton('Try again', retry),
      ];
    case RunState.declined || RunState.skipped || RunState.undone:
      return const [];
  }
}

Future<void> _undo(
  BuildContext context,
  Future<String?> Function() undo,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final error = await undo();
  if (error != null) {
    messenger?.showSnackBar(SnackBar(content: Text('Couldn’t undo. $error')));
  }
}

/// One action in a chat: the app that acts, what will happen or happened,
/// and at most two buttons. A proposal opens its edit form on a tap.
class ActionCard extends StatelessWidget {
  const ActionCard({
    required this.run,
    required this.controls,
    required this.host,
    super.key,
  });

  final ToolRun run;
  final RunControls controls;
  final ActionsHost host;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    final words = runWords(run);
    final muted =
        run.state == RunState.declined ||
        run.state == RunState.skipped ||
        run.state == RunState.undone;
    final edit = controls.edit;
    final editable =
        run.state == RunState.pending && run.choices.isEmpty && edit != null;
    final buttons = runButtons(context, run, controls, host);
    return Material(
      color: c.surface,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: c.border),
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: editable
            ? () => unawaited(showActionEditSheet(context, run, edit))
            : null,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.smd),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: RunApp(run: run, host: host, size: 24),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  if (editable)
                    Icon(Icons.edit_outlined, size: 16, color: c.textTertiary)
                  else
                    RunStateGlyph(run: run, size: 18),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                words.headline,
                style: AithraType.title.copyWith(
                  color: muted ? c.textTertiary : c.textPrimary,
                ),
              ),
              if (words.detail case final detail?) ...[
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  detail,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: AithraType.bodySmall.copyWith(
                    color: muted ? c.textTertiary : c.textSecondary,
                  ),
                ),
              ],
              if (run.state == RunState.pending &&
                  run.choices.isNotEmpty &&
                  controls.choose != null) ...[
                const SizedBox(height: AppSpacing.sm),
                ChoiceList(run: run, choose: controls.choose!),
              ],
              if (buttons.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.smd),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: buttons,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A read-only answer as one quiet line: what was looked up, and what came
/// back.
class ReadLine extends StatelessWidget {
  const ReadLine({required this.run, required this.host, super.key});

  final ToolRun run;
  final ActionsHost host;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    final words = runWords(run);
    return Row(
      children: [
        RunApp(run: run, host: host, size: 18, showName: false),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: words.headline,
                  style: TextStyle(color: c.textSecondary),
                ),
                if (words.detail case final detail?)
                  TextSpan(
                    text: ' · $detail',
                    style: TextStyle(color: c.textTertiary),
                  ),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AithraType.caption,
          ),
        ),
        if (run.state == RunState.running) ...[
          const SizedBox(width: AppSpacing.sm),
          RunStateGlyph(run: run, size: 14),
        ],
      ],
    );
  }
}

/// An action as one line with at most one button, for the assist sheet and
/// voice mode: the proposal's verb, the result's View, or the failure's fix.
class CompactActionCard extends StatelessWidget {
  const CompactActionCard({
    required this.run,
    required this.controls,
    required this.host,
    super.key,
  });

  final ToolRun run;
  final RunControls controls;
  final ActionsHost host;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    final words = runWords(run);
    final button = runButtons(context, run, controls, host).firstOrNull;
    final choose = controls.choose;
    final choosing =
        run.state == RunState.pending &&
        run.choices.isNotEmpty &&
        choose != null;
    final decoration = BoxDecoration(
      color: c.surface,
      border: Border.all(color: c.border),
      borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
    );
    final row = Row(
      children: [
        RunApp(run: run, host: host, size: 24, showName: false),
        const SizedBox(width: AppSpacing.smd),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                words.headline,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AithraType.label.copyWith(color: c.textPrimary),
              ),
              if (words.detail case final detail?)
                Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AithraType.caption.copyWith(color: c.textSecondary),
                ),
            ],
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        button ?? RunStateGlyph(run: run, size: 18),
      ],
    );
    if (!choosing) {
      return Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.smd,
          vertical: AppSpacing.sm,
        ),
        decoration: decoration,
        child: row,
      );
    }
    return Container(
      padding: const EdgeInsets.all(AppSpacing.smd),
      decoration: decoration,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          row,
          ChoiceList(run: run, choose: choose),
        ],
      ),
    );
  }
}

/// The matches a proposal waits on, one row each: who or what, and the
/// detail that tells them apart. A tap settles the proposal and runs it.
class ChoiceList extends StatelessWidget {
  const ChoiceList({required this.run, required this.choose, super.key});

  final ToolRun run;
  final Future<void> Function(Choice choice) choose;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Which one?',
          style: AithraType.caption.copyWith(color: c.textTertiary),
        ),
        for (final choice in run.choices)
          InkWell(
            borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
            onTap: () => unawaited(choose(choice)),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          choice.label,
                          style: AithraType.label.copyWith(
                            color: c.textPrimary,
                          ),
                        ),
                        if (choice.detail case final detail?)
                          Text(
                            detail,
                            style: AithraType.caption.copyWith(
                              color: c.textSecondary,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: c.textTertiary,
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
