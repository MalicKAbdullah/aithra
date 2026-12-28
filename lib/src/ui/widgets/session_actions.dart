import 'dart:async';

import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';

import '../../chat/chat_models.dart';
import '../../chat/chat_session.dart';
import '../../services.dart';
import '../../tools/plan.dart';
import '../../tools/tool_run.dart';
import '../screens/linked_app_screen.dart';
import 'action_card.dart';
import 'plan_card.dart';

/// The actions of reply [message] in a chat: its cards, or the request's
/// plan as one checklist where it starts. Replies after the plan's start
/// show nothing of their own; their actions are steps of the plan.
class SessionActions extends StatelessWidget {
  const SessionActions({
    required this.session,
    required this.message,
    this.compact = false,
    super.key,
  });

  final ChatSession session;
  final ChatMessage message;
  final bool compact;

  RunControls _controls(ChatMessage m, int ord) => RunControls(
    confirm: () => unawaited(session.resolveAction(m, ord, run: true)),
    cancel: () => unawaited(session.resolveAction(m, ord, run: false)),
    retry: () => unawaited(session.retryAction(m, ord)),
    undo: () => session.undoAction(m, ord),
    edit: (args) => session.editAction(m, ord, args),
    choose: (choice) => session.chooseAction(m, ord, choice),
  );

  @override
  Widget build(BuildContext context) {
    final host = ActionsHost(
      context.services.tools,
      openLinkedApp: (id) => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => LinkedAppScreen(appId: id)),
      ),
    );
    final chain = session.chainOf(message);
    final runs = [
      for (final m in chain) session.actions[m.id] ?? const <ToolRun>[],
    ];
    final at = chain.indexWhere((m) => m.id == message.id);
    final plan = planOf(runs);
    if (plan != null && at >= plan.anchor) {
      if (at != plan.anchor) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: AppSpacing.sm),
        child: PlanCard(
          plan: plan,
          chain: runs,
          controls: (r, o) => _controls(chain[r], o),
          host: host,
          working: session.busy,
          compact: compact,
        ),
      );
    }
    final own = shownRuns(runs, at);
    if (own.isEmpty) return const SizedBox.shrink();
    return ActionCards(
      runs: [for (final (i, r) in own) (r, _controls(message, i))],
      host: host,
      compact: compact,
    );
  }
}

/// The runs of reply [at] in [chain] to show, each with its place in the
/// reply. That a request came to nothing is left out once a later reply to
/// the same message did call something: its card tells how that went.
List<(int, ToolRun)> shownRuns(List<List<ToolRun>> chain, int at) {
  final calledLater = chain
      .skip(at + 1)
      .any((runs) => runs.any((r) => !nothingCameOf(r)));
  return [
    for (final (i, r) in chain[at].indexed)
      if (!calledLater || !nothingCameOf(r)) (i, r),
  ];
}
