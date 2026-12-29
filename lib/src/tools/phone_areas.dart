import 'dart:convert';

import '../prompt_dates.dart';
import 'external_provider.dart';
import 'tool.dart';
import 'tool_registry.dart';
import 'tool_run.dart';

/// The one tool the chat model is given: it names a part of the phone and
/// says what is to be done there. The tools of that part reach only the
/// separate request that writes the call (ActionWriter), so a chat's prompt
/// stays short and the same from message to message.
const String phoneToolName = 'use_phone';

/// A part of the phone the chat model can hand a request to: the tools of
/// one or several linked apps, under one plain name.
class PhoneArea {
  const PhoneArea(this.id, this.covers, this.providers, {this.only});

  /// The value the model writes.
  final String id;

  /// What it is for, in a few words for the model.
  final String covers;

  /// The ids of the linked apps ([ToolProvider.id]) whose tools it holds.
  final List<String> providers;

  /// The names of the tools it holds, when not all of [providers]'.
  final Set<String>? only;

  bool holds(ToolProvider provider, Tool tool) =>
      providers.contains(provider.id) && (only?.contains(tool.name) ?? true);
}

/// The built-in parts, under the names the model itself uses for them: a
/// name it has to translate to is one it gets wrong.
const List<PhoneArea> builtInAreas = [
  PhoneArea(
    'alarm',
    'set, change, snooze or list alarms',
    ['clock'],
    only: {
      'set_alarm',
      'update_alarm',
      'cancel_alarm',
      'snooze_alarm',
      'list_alarms',
    },
  ),
  PhoneArea(
    'timer',
    'countdown timers',
    ['clock'],
    only: {'set_timer', 'cancel_timer', 'list_timers'},
  ),
  PhoneArea(
    'calendar',
    'what they have on a day or week, whether they are free, meetings and '
        'plans such as lunch with someone: look up, add, rename, move, delete',
    ['calendar'],
  ),
  PhoneArea('reminder', 'set, change, delete or list reminders', ['reminders']),
  PhoneArea('contacts', "look up a person's number or email, save a person", [
    'contacts',
  ]),
  PhoneArea('phone', 'calls', ['phone']),
  PhoneArea('messages', 'text or email someone', ['messages', 'email']),
  PhoneArea(
    'music',
    'the song playing now, its title and singer, play, pause, skip',
    ['media'],
  ),
  PhoneArea(
    'device',
    'volume, ringer, Do Not Disturb, flashlight, brightness, battery, '
        'storage, Wi-Fi, Bluetooth and other settings',
    ['device', 'dnd', 'settings'],
  ),
  PhoneArea('maps', 'places and directions', ['maps']),
  PhoneArea('camera', 'take a photo or video', ['camera']),
  PhoneArea('apps', "open an app, or an app's settings page", ['apps']),
  PhoneArea(
    'clipboard',
    'copy a text they give',
    ['share'],
    only: {'copy_to_clipboard'},
  ),
  PhoneArea(
    'share',
    'share a text without naming a person',
    ['share'],
    only: {'share_text'},
  ),
  PhoneArea('files', 'write a text to a file or note', ['files']),
  PhoneArea('calculator', 'work out one exact sum, not for a chart', ['info']),
];

/// The part a provider app is: under its own name, for what its tools do.
PhoneArea externalArea(ExternalProvider p) =>
    PhoneArea(p.label, [for (final t in p.tools) t.title].join(', '), [p.id]);

/// What a chat is told about the phone while the user lets Aithra act.
class PhoneOffer {
  PhoneOffer(this.registry, this.areas);

  final ToolRegistry registry;
  final List<PhoneArea> areas;

  /// The system prompt's words on acting.
  static const String note =
      'On the phone\n'
      'Answer in words by default. Call $phoneToolName when the message asks '
      'you to do something on this phone now, or to look up something that is '
      'on it ("Am I free on Monday?"). Never say that you cannot, or have no '
      'access: the tool will tell you. Talk, advice, how-tos, trips and plans '
      'to think up, texts they want written here and photos need no call. A '
      'chart or graph is never a call: draw it in the answer. One '
      'call for each thing asked. Say something was done only when the tool '
      'answered that it was.';

  /// The same while Aithra may not act. A model that is not told claims to
  /// have set the alarm it was asked for.
  static const String offNote =
      'You cannot do anything on the phone: set an alarm, timer or reminder, '
      'call, text, open an app or switch something on. Asked for any of it, '
      'say that you cannot, because acting on the phone is turned off in '
      'Settings. Never write as if it was done.';

  /// What is declared while Aithra may not act. The app answers this call
  /// itself, with the switch that turns acting on. Without it a request for a
  /// reminder became a call to remember, the only one there was, and the
  /// reply said that the reminder was set.
  static const Map<String, Object?> offDeclaration = {
    'name': phoneToolName,
    'description':
        'For a request to do something on the phone: a reminder, alarm, '
        'timer, event, call, message, app or setting. It is turned off, and '
        'the app tells the user. Not for questions, also about what you did '
        'earlier in this chat: answer those. Not for advice, texts or charts.',
    'parameters': {'type': 'object', 'properties': <String, Object?>{}},
  };

  /// Goes with a message in a chat that may hold a false claim: a reply that
  /// says something was set when nothing was, which the model repeats over
  /// what the opening says. What was really [done] is named, or the model
  /// takes that for wrong too. It goes only where it is needed, because it
  /// also draws the answers to ordinary messages towards the phone.
  static String reminder(List<ToolRun> done) => done.isEmpty
      ? '(Earlier replies that say something was set are wrong: never write '
            'that yourself. If this asks for something on the phone, call '
            '$phoneToolName.)'
      : '(Done earlier in this chat, and true: ${_named(done)}. Nothing else '
            'was, whatever another reply says: never write that yourself. If '
            'this asks for something on the phone, call $phoneToolName.)';

  /// [reminder] while Aithra may not act. It goes also where something was
  /// [done] and other replies followed or came before: the opening lists it
  /// too, but beside them its rule that Aithra cannot act makes the model
  /// deny it.
  static String offReminder(List<ToolRun> done) => done.isEmpty
      ? '(You cannot act on the phone now: say so if this asks for it. Earlier '
            'replies that say something was set are wrong.)'
      : '(Done earlier in this chat, and true: ${_named(done)}. Nothing else '
            'was, whatever another reply says. If this asks about it, answer '
            'from it. If this asks for something new on the phone, say you '
            'cannot act on it now.)';

  static String _named(List<ToolRun> done) =>
      done.map((r) => '${r.title}: ${r.summary}').join('; ');

  /// What goes with the newest message about the phone: the time, which its
  /// answers are read against, and the reminder in a chat that may hold a
  /// false claim ([mayHoldClaim]) or, while Aithra may not act, holds both
  /// an action in [done] that changed something and a reply that ran none
  /// ([repliedInWords]).
  static String beside(
    DateTime now, {
    required bool acting,
    required bool repliedInWords,
    required bool mayHoldClaim,
    required List<ToolRun> done,
  }) {
    final changed = [
      for (final r in done)
        if (r.risk != ToolRisk.readOnly) r,
    ];
    return [
      if (acting) clockNote(now),
      if (acting && mayHoldClaim) reminder(changed),
      if (!acting && (mayHoldClaim || repliedInWords && changed.isNotEmpty))
        offReminder(changed),
    ].join('\n');
  }

  late final Map<String, Object?> declaration = {
    'name': phoneToolName,
    'description':
        "Operate the user's phone, or read what is on it: alarms, timers, "
        'reminders, calendar, contacts, calls, messages, music, volume, '
        'flashlight, battery, storage, settings, maps, camera, apps, '
        'clipboard, sharing, files. Not for advice or ideas.',
    'parameters': objectSchema(
      {
        'part': stringProp(
          areas.map((a) => '${a.id}: ${a.covers}').join('; '),
          options: [for (final a in areas) a.id],
        ),
        'request': stringProp(
          "The user's request in their own words and language, with the "
          'details they gave and no others.',
        ),
      },
      required: ['part', 'request'],
    ),
  };

  /// The declarations a runtime with native tool calling takes.
  late final String declarations = jsonEncode([declaration]);

  PhoneArea? area(String id) {
    for (final a in areas) {
      if (a.id == id) return a;
    }
    return null;
  }

  /// The tools the user allows in [area].
  List<Tool> toolsOf(PhoneArea area) => [
    for (final t in registry.tools)
      if (area.holds(registry.providerOf(t.name)!, t)) t,
  ];
}

/// What the chat model handed over: [part] of the phone, and the [request]
/// in words.
class Handoff {
  const Handoff(this.part, this.request);

  factory Handoff.fromJson(Map<String, Object?> j) =>
      Handoff(j['part']! as String, j['request']! as String);

  final String part;
  final String request;

  Map<String, Object?> toJson() => {'part': part, 'request': request};

  @override
  bool operator ==(Object other) =>
      other is Handoff && other.part == part && other.request == request;

  @override
  int get hashCode => Object.hash(part, request);
}
