// Renders every action card state, the plan checklist, the compact cards
// and the Linked apps screens inside the real app, in light then dark, for
// screenshots. Each page logs `GALLERY <name>` and holds while a host
// script captures the screen (adb screencap). Run on an emulator only: it
// acts on nothing, but it switches the app's appearance and restores it.
import 'dart:async';

import 'package:aithra/main.dart' as app;
import 'package:aithra/src/services.dart';
import 'package:aithra/src/tools/plan.dart';
import 'package:aithra/src/tools/tool.dart';
import 'package:aithra/src/tools/tool_run.dart';
import 'package:aithra/src/ui/screens/linked_app_screen.dart';
import 'package:aithra/src/ui/screens/linked_apps_screen.dart';
import 'package:aithra/src/ui/widgets/action_card.dart';
import 'package:aithra/src/ui/widgets/plan_card.dart';
import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';

const _hold = Duration(seconds: 4);

ToolRun _run(
  String name,
  String app,
  String title,
  String verb,
  String summary,
  RunState state, {
  Outcome? outcome,
  Failure? failure,
  String? status,
  ToolRisk risk = ToolRisk.confirm,
  Map<String, Object?> arguments = const {},
  List<Choice> choices = const [],
}) {
  final run = ToolRun(
    choices: choices,
    name: name,
    arguments: arguments,
    app: app,
    title: title,
    verb: verb,
    summary: summary,
    risk: risk,
    state: state,
    outcome: outcome,
    failure: failure,
  );
  return status == null ? run : run.running(status);
}

const _clock = AppRef('com.google.android.deskclock', 'Clock');
const _calendar = AppRef('com.google.android.calendar', 'Calendar');
const _dialer = AppRef('com.google.android.dialer', 'Phone');
const _messages = AppRef('com.google.android.apps.messaging', 'Messages');

final _cards = <(String, List<ToolRun>)>[
  (
    'card_proposal_running',
    [
      _run(
        'set_alarm',
        'clock',
        'Set an alarm',
        'Set alarm',
        '06:45 · Gym',
        RunState.pending,
      ),
      _run(
        'add_event',
        'calendar',
        'Add an event',
        'Add event',
        'Dentist · Fri 11 Dec, 15:00',
        RunState.running,
        status: 'Adding to Calendar…',
      ),
    ],
  ),
  (
    'card_done',
    [
      _run(
        'set_alarm',
        'clock',
        'Set an alarm',
        'Set alarm',
        '06:45 · Gym',
        RunState.done,
        outcome: const Outcome(
          OutcomeKind.handedOff,
          'Alarm set in Clock',
          detail: '06:45 · Gym',
          handler: _clock,
          view: ViewSpec({
            'action': 'android.intent.action.SHOW_ALARMS',
          }, _clock),
        ),
      ),
      _run(
        'add_event',
        'calendar',
        'Add an event',
        'Add event',
        'Dentist',
        RunState.done,
        outcome: const Outcome(
          OutcomeKind.completed,
          'Event added',
          detail: 'Dentist · Fri 11 Dec, 15:00',
          handler: _calendar,
          view: ViewSpec({'action': 'android.intent.action.VIEW'}, _calendar),
          undo: DeviceUndo('calendar.delete', {'eventId': 1}),
        ),
      ),
    ],
  ),
  (
    'card_handoff_read',
    [
      _run(
        'phone_call',
        'phone',
        'Call',
        'Call',
        'Mom · +1 555 0100',
        RunState.done,
        outcome: const Outcome(
          OutcomeKind.awaitingUser,
          'Ready to call Mom',
          detail: '+1 555 0100 · Tap call in Phone',
          handler: _dialer,
        ),
      ),
      _run(
        'draft_text',
        'messages',
        'Text',
        'Send',
        'Sam',
        RunState.done,
        outcome: const Outcome(
          OutcomeKind.awaitingUser,
          'Message ready in Messages',
          detail: 'To Sam · I’m running 10 min late',
          handler: _messages,
        ),
      ),
      _run(
        'calculate',
        'info',
        'Calculate',
        'Calculate',
        '240*0.175',
        RunState.done,
        risk: ToolRisk.readOnly,
        outcome: const Outcome(OutcomeKind.read, '240*0.175 = 42'),
      ),
      _run(
        'find_events',
        'calendar',
        'Read calendar',
        'Read',
        'Today',
        RunState.done,
        risk: ToolRisk.readOnly,
        outcome: const Outcome(
          OutcomeKind.read,
          '3 events today',
          handler: _calendar,
        ),
      ),
    ],
  ),
  (
    'card_failed_undone',
    [
      _run(
        'do_not_disturb',
        'dnd',
        'Do Not Disturb',
        'Turn on',
        'Turn on',
        RunState.failed,
        failure: const Failure(
          'Aithra can’t change Do Not Disturb yet.',
          fix: IntentFix('Allow', {
            'action': 'android.settings.NOTIFICATION_POLICY_ACCESS_SETTINGS',
          }),
          retry: true,
        ),
      ),
      _run(
        'set_timer',
        'clock',
        'Start a timer',
        'Start timer',
        '10 min',
        RunState.rejected,
        failure: const Failure(
          'Clock is off',
          fix: TurnOnFix('Turn on', 'clock'),
        ),
      ),
      _run(
        'flashlight',
        'device',
        'Flashlight',
        'Turn on',
        'On',
        RunState.undone,
        outcome: const Outcome(OutcomeKind.completed, 'Flashlight on'),
      ),
      _run(
        'set_volume',
        'device',
        'Set volume',
        'Set volume',
        '30%',
        RunState.declined,
      ),
    ],
  ),
  (
    'card_new',
    [
      _run(
        'phone_call',
        'phone',
        'Call',
        'Call',
        'Sam',
        RunState.pending,
        choices: const [
          Choice('Sam Lee', {'to': 'Sam Lee'}, detail: '+1 555 0142 · mobile'),
          Choice(
            'Sam Patel',
            {'to': 'Sam Patel'},
            detail: '+1 555 0199 · work',
          ),
        ],
      ),
      _run(
        'update_alarm',
        'clock',
        'Change an alarm',
        'Change alarm',
        '07:00 → 08:00',
        RunState.done,
        outcome: const Outcome(
          OutcomeKind.handedOff,
          'Alarm moved in Clock',
          detail: '07:00 → 08:00 · gym · Mon–Fri',
          handler: _clock,
          view: ViewSpec({
            'action': 'android.intent.action.SHOW_ALARMS',
          }, _clock),
        ),
      ),
      _run(
        'set_reminder',
        'reminders',
        'Set a reminder',
        'Set reminder',
        'Call the bank · Tue 8 Dec, 16:00',
        RunState.done,
        outcome: const Outcome(
          OutcomeKind.completed,
          'Reminder set',
          detail: 'Call the bank · Tue 8 Dec, 16:00',
          undo: DeviceUndo('reminder.cancel', {'id': 'r3'}),
        ),
      ),
      _run(
        'update_event',
        'calendar',
        'Change an event',
        'Change event',
        'Dentist',
        RunState.done,
        outcome: const Outcome(
          OutcomeKind.completed,
          'Event changed',
          detail: 'Dentist · Fri 11 Dec, 16:00–17:00 · Main St Clinic',
          handler: _calendar,
          view: ViewSpec({'action': 'android.intent.action.VIEW'}, _calendar),
          undo: DeviceUndo('calendar.update', {'eventId': 14}),
        ),
      ),
      _run(
        'cancel_timer',
        'clock',
        'Stop a timer',
        'Stop timer',
        'pasta',
        RunState.done,
        outcome: const Outcome(
          OutcomeKind.awaitingUser,
          'Cancel it in Clock',
          detail: 'Android lets only the clock app cancel a running timer',
          handler: _clock,
        ),
      ),
      _run(
        'now_playing',
        'media',
        'What’s playing',
        'Check',
        'Now playing',
        RunState.done,
        risk: ToolRisk.readOnly,
        outcome: const Outcome(
          OutcomeKind.read,
          'Clair de Lune · Debussy',
          detail: 'Playing · YouTube Music · 1:12 of 5:02',
        ),
      ),
      _run(
        'set_brightness',
        'device',
        'Brightness',
        'Set brightness',
        '40%',
        RunState.failed,
        failure: const Failure(
          'Aithra isn’t allowed to change the brightness.',
          fix: IntentFix('Allow', {
            'action': 'android.settings.action.MANAGE_WRITE_SETTINGS',
          }),
          retry: true,
        ),
      ),
    ],
  ),
];

ToolRun _planCall(List<String> status) => _run(
  PlanTool.toolName,
  'plan',
  'Plan',
  'Plan',
  '',
  RunState.done,
  risk: ToolRisk.readOnly,
  outcome: const Outcome(OutcomeKind.read, 'Plan'),
  arguments: {
    'steps': [
      for (final (i, step) in const [
        'Set a 10 minute timer',
        'Turn on Do Not Disturb',
        'Remind me to call Mom at 6',
      ].indexed)
        {'step': step, 'status': status[i]},
    ],
  },
);

/// A request of three steps: the first done, the second waiting for a tap.
final _plan = <List<ToolRun>>[
  [
    _planCall(['in_progress', 'pending', 'pending']),
    _run(
      'set_timer',
      'clock',
      'Start a timer',
      'Start timer',
      '10 min',
      RunState.done,
      outcome: const Outcome(
        OutcomeKind.handedOff,
        'Timer set in Clock',
        detail: '10 min',
        handler: _clock,
      ),
    ),
  ],
  [
    _planCall(['done', 'in_progress', 'pending']),
    _run(
      'do_not_disturb',
      'dnd',
      'Do Not Disturb',
      'Turn on',
      'Turn on',
      RunState.pending,
    ),
  ],
];

RunControls _noop(ToolRun _) => RunControls(
  confirm: () {},
  cancel: () {},
  retry: () {},
  undo: () async => null,
  edit: (_) async => null,
  choose: (_) async {},
);

class _Page extends StatelessWidget {
  const _Page({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title)),
    body: ListView(
      padding: const EdgeInsets.all(AppSpacing.gutter),
      children: [child],
    ),
  );
}

Future<void> main() async {
  await app.main();
  final services = await _services();
  final nav = services.navigatorKey.currentState!;
  final host = ActionsHost(services.tools, openLinkedApp: (_) {});
  final before = services.appearance.mode;

  Future<void> show(String name, Widget page) async {
    unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => page)));
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    debugPrint('GALLERY $name');
    await Future<void>.delayed(_hold);
    nav.pop();
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }

  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    await services.appearance.setMode(mode);
    final suffix = mode.name;
    for (final (name, runs) in _cards) {
      await show(
        '${name}_$suffix',
        _Page(
          title: 'Actions',
          child: ActionCards(
            runs: [for (final r in runs) (r, _noop(r))],
            host: host,
          ),
        ),
      );
    }
    await show(
      'plan_$suffix',
      _Page(
        title: 'Plan',
        child: PlanCard(
          plan: planOf(_plan)!,
          chain: _plan,
          controls: (r, o) => _noop(_plan[r][o]),
          host: host,
          working: true,
        ),
      ),
    );
    await show(
      'compact_$suffix',
      _Page(
        title: 'Assist sheet and voice',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ActionCards(
              runs: [
                for (final r in [
                  ..._cards[0].$2,
                  ..._cards[1].$2,
                  _cards[3].$2[0],
                  _cards[4].$2[0],
                ])
                  (r, _noop(r)),
              ],
              host: host,
              compact: true,
            ),
            const SizedBox(height: AppSpacing.md),
            PlanCard(
              plan: planOf(_plan)!,
              chain: _plan,
              controls: (r, o) => _noop(_plan[r][o]),
              host: host,
              working: true,
              compact: true,
            ),
          ],
        ),
      ),
    );
    await show('linked_apps_$suffix', const LinkedAppsScreen());
    await show(
      'linked_app_clock_$suffix',
      const LinkedAppScreen(appId: 'clock'),
    );
    await show(
      'linked_app_calendar_$suffix',
      const LinkedAppScreen(appId: 'calendar'),
    );
    for (final id in ['reminders', 'media', 'device']) {
      await show('linked_app_${id}_$suffix', LinkedAppScreen(appId: id));
    }
  }
  await services.appearance.setMode(before);
  debugPrint('GALLERY done');
}

Future<Services> _services() async {
  // main() builds the app; its navigator appears with the first frame.
  while (true) {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final key = _findKey();
    if (key != null) return key;
  }
}

Services? _findKey() {
  Services? found;
  void visit(Element e) {
    if (found != null) return;
    if (e.widget is ServicesScope) {
      found = (e.widget as ServicesScope).services;
      return;
    }
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  if (found?.navigatorKey.currentState == null) return null;
  return found;
}
