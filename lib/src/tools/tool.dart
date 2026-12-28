import 'dart:convert';

import 'schema.dart';

/// Whether running a tool changes anything outside Aithra. Read-only tools
/// have no side effects; the rest change the phone or hand work to an app.
enum ToolRisk { readOnly, confirm }

/// How far Aithra could see an action through, so a card never claims more
/// than Android reported.
enum OutcomeKind {
  /// Aithra did it and Android confirmed it (an event id came back, the
  /// volume was set).
  completed,

  /// Another app accepted a complete request that it carries out itself;
  /// Android reports nothing back (AlarmClock intents return no result).
  handedOff,

  /// Another app opened a draft the user finishes there (dialer, message
  /// compose, the calendar's new-event screen).
  awaitingUser,

  /// A read-only answer.
  read,
}

/// An installed app, as PackageManager names it.
class AppRef {
  const AppRef(this.package, this.label);

  factory AppRef.fromJson(Map<String, Object?> j) =>
      AppRef(j['package']! as String, j['label']! as String);

  final String package;
  final String label;

  Map<String, Object?> toJson() => {'package': package, 'label': label};

  @override
  bool operator ==(Object other) =>
      other is AppRef && other.package == package && other.label == label;

  @override
  int get hashCode => Object.hash(package, label);
}

/// Where a result can be seen: an activity in [app].
class ViewSpec {
  const ViewSpec(this.intent, this.app);

  factory ViewSpec.fromJson(Map<String, Object?> j) => ViewSpec(
    Map<String, Object?>.from(j['intent']! as Map),
    AppRef.fromJson(Map<String, Object?>.from(j['app']! as Map)),
  );

  /// A `tool.intent` spec (see ToolIntents.kt).
  final Map<String, Object?> intent;
  final AppRef app;

  Map<String, Object?> toJson() => {'intent': intent, 'app': app.toJson()};
}

/// How to reverse a completed action exactly.
sealed class UndoSpec {
  const UndoSpec();

  static UndoSpec fromJson(Map<String, Object?> j) => switch (j['kind']) {
    'device' => DeviceUndo(
      j['op']! as String,
      Map<String, Object?>.from(j['args']! as Map),
    ),
    'provider' => ProviderUndo(
      j['package']! as String,
      j['tool']! as String,
      Map<String, Object?>.from(j['arguments']! as Map),
    ),
    final kind => throw FormatException('Unknown undo kind $kind'),
  };

  Map<String, Object?> toJson();
}

/// A device operation that puts back what the action changed (the volume
/// level, the torch, Do Not Disturb, a calendar event Aithra added).
class DeviceUndo extends UndoSpec {
  const DeviceUndo(this.op, this.args);
  final String op;
  final Map<String, Object?> args;

  @override
  Map<String, Object?> toJson() => {'kind': 'device', 'op': op, 'args': args};
}

/// A call to the provider app's own undo tool (`_meta.card.undo`).
class ProviderUndo extends UndoSpec {
  const ProviderUndo(this.package, this.tool, this.arguments);
  final String package;
  final String tool;
  final Map<String, Object?> arguments;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'provider',
    'package': package,
    'tool': tool,
    'arguments': arguments,
  };
}

/// The one thing that would let a failed action work.
sealed class Fix {
  const Fix(this.label);

  static Fix fromJson(Map<String, Object?> j) => switch (j['kind']) {
    'intent' => IntentFix(
      j['label']! as String,
      Map<String, Object?>.from(j['intent']! as Map),
    ),
    'permission' => PermissionFix(
      j['label']! as String,
      j['permission']! as String,
    ),
    'app' => TurnOnFix(j['label']! as String, j['app']! as String),
    final kind => throw FormatException('Unknown fix kind $kind'),
  };

  /// The button's words, verb first.
  final String label;

  Map<String, Object?> toJson();
}

/// Opens a screen where the user allows what is missing.
class IntentFix extends Fix {
  const IntentFix(super.label, this.intent);
  final Map<String, Object?> intent;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'intent',
    'label': label,
    'intent': intent,
  };
}

/// Asks for a runtime permission (or opens Aithra's app settings when
/// Android no longer asks).
class PermissionFix extends Fix {
  const PermissionFix(super.label, this.permission);
  final String permission;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'permission',
    'label': label,
    'permission': permission,
  };
}

/// Opens the linked app's page, for an app the user switched off.
class TurnOnFix extends Fix {
  const TurnOnFix(super.label, this.app);
  final String app;

  @override
  Map<String, Object?> toJson() => {'kind': 'app', 'label': label, 'app': app};
}

/// What a card shows of a finished action.
class Outcome {
  const Outcome(
    this.kind,
    this.headline, {
    this.detail,
    this.handler,
    this.view,
    this.undo,
  });

  factory Outcome.fromJson(Map<String, Object?> j) => Outcome(
    OutcomeKind.values.byName(j['kind']! as String),
    j['headline']! as String,
    detail: j['detail'] as String?,
    handler: switch (j['handler']) {
      final Map m => AppRef.fromJson(Map<String, Object?>.from(m)),
      _ => null,
    },
    view: switch (j['view']) {
      final Map m => ViewSpec.fromJson(Map<String, Object?>.from(m)),
      _ => null,
    },
    undo: switch (j['undo']) {
      final Map m => UndoSpec.fromJson(Map<String, Object?>.from(m)),
      _ => null,
    },
  );

  final OutcomeKind kind;

  /// What happened, verb first and short: "Timer set", "Event added".
  final String headline;
  final String? detail;

  /// The app that did the work, when another app did.
  final AppRef? handler;
  final ViewSpec? view;
  final UndoSpec? undo;

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'headline': headline,
    'detail': ?detail,
    'handler': ?handler?.toJson(),
    'view': ?view?.toJson(),
    'undo': ?undo?.toJson(),
  };
}

/// What a card shows of a failed action.
class Failure {
  const Failure(this.headline, {this.fix, this.retry = false});

  factory Failure.fromJson(Map<String, Object?> j) => Failure(
    j['headline']! as String,
    fix: switch (j['fix']) {
      final Map m => Fix.fromJson(Map<String, Object?>.from(m)),
      _ => null,
    },
    retry: j['retry']! as bool,
  );

  /// The cause in plain words.
  final String headline;
  final Fix? fix;

  /// Whether running it again can work (after [fix], or a passing problem).
  final bool retry;

  Map<String, Object?> toJson() => {
    'headline': headline,
    'fix': ?fix?.toJson(),
    'retry': retry,
  };
}

/// What a tool gives back: [text] for the model, and for the card an
/// [outcome] or a [failure].
class ToolResult {
  const ToolResult.ok(this.text, Outcome this.outcome)
    : ok = true,
      failure = null;
  const ToolResult.failed(this.text, Failure this.failure)
    : ok = false,
      outcome = null;

  final bool ok;
  final String text;
  final Outcome? outcome;
  final Failure? failure;
}

/// What Android did with an activity a tool started.
sealed class Launch {
  const Launch();
}

class Launched extends Launch {
  const Launched(this.handler);

  /// The app that took it; null when Android asked the user to choose
  /// (a share sheet, or no default app).
  final AppRef? handler;
}

/// No app on the phone handles the intent.
class NoHandler extends Launch {
  const NoHandler();
}

/// Android refused to start it.
class Refused extends Launch {
  const Refused(this.message);
  final String message;
}

/// What a device operation reported: [text] for the model, [data] the
/// facts it observed (a previous value, an id), [problem] a code naming why
/// it failed.
class DeviceReply {
  const DeviceReply(this.ok, this.text, {this.data = const {}, this.problem});

  factory DeviceReply.fromMap(Map<String, Object?> m) => DeviceReply(
    m['ok']! as bool,
    m['text']! as String,
    data: Map<String, Object?>.from(m['data']! as Map),
    problem: m['problem'] as String?,
  );

  final bool ok;
  final String text;
  final Map<String, Object?> data;
  final String? problem;
}

/// A running provider call's progress (MCP `notifications/progress`).
class Progress {
  const Progress(this.progress, {this.total, this.message});
  final num progress;
  final num? total;
  final String? message;
}

/// What a tool may use to act: the phone, through the native bridge.
abstract class ToolEnv {
  /// Starts the activity [intent] describes (see `tool.intent` in
  /// ToolIntents.kt).
  Future<Launch> startIntent(Map<String, Object?> intent);

  /// The app that would take [intent], without starting it; null when none
  /// would, or Android would ask the user to choose.
  Future<AppRef?> resolve(Map<String, Object?> intent);

  /// Runs a device operation implemented natively (see DeviceOps.kt).
  Future<DeviceReply> device(String op, Map<String, Object?> args);

  /// Calls [tool] of the installed provider app [package] with JSON
  /// [arguments] (see docs/tools.md); its progress reaches [onProgress].
  /// The answer is the provider's raw `tools/call` result as JSON.
  Future<String> callProvider(
    String package,
    String tool,
    Map<String, Object?> arguments, {
    required void Function(Progress) onProgress,
  });

  /// Asks for the runtime [permission] if the user has not decided yet;
  /// whether it is granted.
  Future<bool> permission(String permission);

  /// Whether [permission] is granted, without asking.
  Future<bool> granted(String permission);

  /// The labels of the phone's launchable apps.
  Future<List<String>> appLabels();

  /// Those of [candidates] the embedding model finds related to [query],
  /// most related first; empty when nothing is, or no embedding model is
  /// downloaded.
  Future<List<String>> related(String query, List<String> candidates);

  DateTime now();
}

/// How a run started, and where it reports what it is doing.
class RunContext {
  const RunContext({required this.tapped, required this.status});

  /// The user tapped the card's verb (Ask first). False when the run
  /// started on its own (Auto, or a read-only tool).
  final bool tapped;

  /// A short line for the card while the run works ("Asking Ledgerly…").
  final void Function(String status) status;
}

/// A capability the model can call. Implement it in one file and list it
/// in a [ToolProvider]; the prompt, the schema, validation, the card, the
/// mode (Auto / Ask first / Off) and the result round-trip are generic.
abstract class Tool {
  const Tool();

  /// Unique across providers; letters, digits and underscores.
  String get name;

  /// One sentence for the model.
  String get description;

  /// A JSON Schema of the arguments: an object whose properties are
  /// `string` (optionally with `enum`, or `format` `date`, `local-time` or
  /// `duration`),
  /// `integer`, `number`, `boolean`, or `array` of strings or of objects
  /// with such properties.
  Map<String, Object?> get inputSchema;

  ToolRisk get risk;

  /// The proposal's heading, verb first: "Start a timer".
  String get title;

  /// The button that runs it: "Start timer".
  String verb(Map<String, Object?> args);

  /// What the tool does, in one short sentence for people (Linked apps);
  /// [description] is written for the model.
  String get blurb;

  /// The runtime permission the tool cannot work without, asked for at its
  /// first use; null when it needs none.
  String? get permission => null;

  /// The arguments as the card's detail line, never raw JSON.
  String summary(Map<String, Object?> args);

  /// Runs the tool with arguments already checked against [inputSchema]
  /// (and [resolve]).
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> args,
    RunContext context,
  );

  /// Checks what the schema cannot (an app name against the installed
  /// apps, a contact name against the contacts): the arguments to run
  /// with, why the call cannot run, or the matches the user picks from.
  Future<Resolution> resolve(ToolEnv env, Map<String, Object?> args) async =>
      Resolved(args);

  Map<String, Object?> declaration() => {
    'name': name,
    'description': description,
    'parameters': {...inputSchema, 'properties': askedProperties(inputSchema)},
  };
}

/// The declarations of [tools] as the JSON a runtime with native tool
/// calling takes.
String declarationsJson(List<Tool> tools) =>
    jsonEncode([for (final t in tools) t.declaration()]);

/// What [Tool.resolve] settled about a call.
sealed class Resolution {
  const Resolution();
}

/// The call runs with [args].
class Resolved extends Resolution {
  const Resolved(this.args);
  final Map<String, Object?> args;
}

/// The call cannot run; [error] tells the model why.
class Unresolved extends Resolution {
  const Unresolved(this.error, {this.card, this.failure});
  final String error;

  /// What the card says when the call cannot be put right, such as the
  /// question for what is missing.
  final String? card;

  /// Set when the phone cannot do what was asked, however the call is
  /// written. A card then tells the user, and the model neither tries again
  /// nor adds words: told that an alarm was refused, Gemma 4 says it is set.
  final Failure? failure;
}

/// The call names something several things on the phone match (two
/// contacts called Sam), or one thing only loosely: the user picks one of
/// [choices] on the card, and the model hears [modelText] meanwhile.
class Ambiguous extends Resolution {
  const Ambiguous(this.named, this.choices, this.modelText);

  /// The user's words that match more than one thing. The card shows them:
  /// the call has no summary before it is settled.
  final String named;
  final List<Choice> choices;
  final String modelText;
}

/// One match the user can pick: its name, a detail that tells it apart,
/// and the arguments the call runs with when picked.
class Choice {
  const Choice(this.label, this.args, {this.detail});

  factory Choice.fromJson(Map<String, Object?> j) => Choice(
    j['label']! as String,
    Map<String, Object?>.from(j['args']! as Map),
    detail: j['detail'] as String?,
  );

  final String label;
  final String? detail;
  final Map<String, Object?> args;

  Map<String, Object?> toJson() => {
    'label': label,
    'detail': ?detail,
    'args': args,
  };
}

/// One app Aithra acts through, with its tools; the user switches it on
/// and off and sets its mode in Linked apps.
abstract class ToolProvider {
  const ToolProvider();

  /// Stable id, stored in settings.
  String get id;

  /// The name shown when no installed app answers [handlerIntent].
  String get title;

  /// What its actions do, for the Linked apps row.
  String get description;

  /// Whether the provider ships with Aithra. Third-party providers are off
  /// until the user enables them.
  bool get builtIn;

  List<Tool> get tools;

  /// An intent the app behind these tools answers, so Linked apps shows
  /// that app's real name and icon; null for what Aithra does itself.
  Map<String, Object?>? get handlerIntent => null;

  /// Runtime permissions some of its tools use, for the app's page.
  List<String> get permissions => const [];

  /// Access some of its tools need that Android grants on a settings
  /// screen, for the app's page.
  List<SpecialAccess> get access => const [];
}

/// Access Android grants on one of its settings screens rather than in a
/// permission dialog (exact alarms, notification access, changing system
/// settings). Whether Aithra holds it is read with the `access` device
/// operation, by [what].
class SpecialAccess {
  const SpecialAccess(this.what, this.label, this.reason, this.settings);

  final String what;

  /// Android's name for it, as its settings screen shows it.
  final String label;

  /// What it lets Aithra do, for the app's page.
  final String reason;

  /// The screen where the user grants it.
  final Map<String, Object?> settings;
}

/// Those of [items] that the user's words [which] name: the ones called
/// exactly so, else those whose [text] holds the words or is held by them,
/// else those that share the most words with it ("the rent reminder" and
/// "Pay rent"). [sure] is false for the last: a shared word may be a mere
/// "the", so the user confirms such a match.
({List<T> items, bool sure}) namedBy<T>(
  String which,
  Iterable<T> items,
  String Function(T item) text,
) {
  final key = which.trim().toLowerCase();
  String of(T item) => text(item).trim().toLowerCase();
  final exact = [
    for (final i in items)
      if (of(i) == key) i,
  ];
  if (exact.isNotEmpty) return (items: exact, sure: true);
  final held = [
    for (final i in items)
      if (of(i).isNotEmpty && (of(i).contains(key) || key.contains(of(i)))) i,
  ];
  if (held.isNotEmpty) return (items: held, sure: true);

  Set<String> words(String s) =>
      s.split(_notWord).where((w) => w.isNotEmpty).toSet();
  final said = words(key);
  var most = 1;
  var closest = <T>[];
  for (final i in items) {
    final shared = words(of(i)).intersection(said).length;
    if (shared > most) {
      most = shared;
      closest = [i];
    } else if (shared == most) {
      closest.add(i);
    }
  }
  return (items: closest, sure: false);
}

final RegExp _notWord = RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true);

/// Builds an object schema from [properties] (each a property schema).
Map<String, Object?> objectSchema(
  Map<String, Map<String, Object?>> properties, {
  List<String> required = const [],
}) => {'type': 'object', 'properties': properties, 'required': required};

Map<String, Object?> stringProp(String description, {List<String>? options}) =>
    {'type': 'string', 'description': description, 'enum': ?options};

/// A day as the user said it: a word from a fixed list, or a date they
/// named. In one field, Gemma 4 works out the date of "next Monday" itself,
/// and gets it wrong. [prefix] tells several days of one call apart.
Map<String, Map<String, Object?>> dayProps(
  String description, [
  String prefix = '',
]) => {
  '${prefix}day': {
    'type': 'string',
    'format': 'day',
    'enum': dayWords,
    'description': '$description If they said today, tomorrow or a weekday.',
  },
  '${prefix}date': {
    'type': 'string',
    'format': 'date',
    'description':
        'Or the date, only if they named one like 5 March: MM-DD, or '
        'YYYY-MM-DD if they said the year.',
  },
};

/// The day the [dayProps] of [a] name; null when they name none. A date is
/// more exact than the weekday said with it.
DateTime? dayIn(Map<String, Object?> a, DateTime now, [String prefix = '']) =>
    switch ((a['${prefix}date'], a['${prefix}day'])) {
      (final String date, _) => dateOf(date, now),
      (_, final String word) => dayOf(word, now),
      _ => null,
    };

/// [a] with its day settled to [day], so a card that waits means the same
/// day tomorrow.
Map<String, Object?> withDay(
  Map<String, Object?> a,
  DateTime? day, [
  String prefix = '',
]) => {
  for (final MapEntry(:key, :value) in a.entries)
    if (key != '${prefix}day' && key != '${prefix}date') key: value,
  if (day != null) '${prefix}date': isoDay(day),
};

Map<String, Object?> timeProp(String description) => {
  'type': 'string',
  'format': 'local-time',
  'description': '$description 24-hour HH:MM.',
};

/// A length of time as ISO 8601 (PT10M). Gemma 4 writes it from "ten minutes"
/// or "an hour and a half" in any language, where separate fields for hours,
/// minutes and seconds make it convert between them, and get it wrong.
Map<String, Object?> durationProp(String description) => {
  'type': 'string',
  'format': 'duration',
  'description': '$description ISO 8601, like PT10M or PT1H30M.',
};

/// A moment said as a wait: from now, or from the time of something else
/// ("15 minutes after that one"). The model names both and never adds them.
/// [other] is the field for that something else.
Map<String, Map<String, Object?>> waitProps(String other) => {
  'in': durationProp('Or: how long from now, or after "$other".'),
  other: timeProp(
    'With "in", for "15 minutes later than that one": the time of that one. '
    'Leave out when it counts from now.',
  ),
};

/// The moment a wait counted from something else ends; null when the call has
/// none, or its wait counts from now. A `time` beside a wait is the time it
/// counts from too, as [other] is, unless the wait already ends then.
DateTime? waitAfter(
  Map<String, Object?> args,
  DateTime now, {
  required Object? other,
}) {
  if (args['in'] == null) return null;
  final wait = lengthOf(args['in']);
  final time = args['time'];
  if (other == null &&
      (time == null || wait.inHours >= 24 || time == clock(now.add(wait)))) {
    return null;
  }
  final base = momentOf(isoDay(now), other ?? time);
  final next = base.isAfter(now)
      ? base
      : DateTime(now.year, now.month, now.day + 1, base.hour, base.minute);
  return next.add(wait);
}

/// The length of a validated `duration` argument.
Duration lengthOf(Object? v) =>
    Duration(seconds: durationSeconds(v! as String)!);

Map<String, Object?> intProp(String description, {int? min, int? max}) => {
  'type': 'integer',
  'description': description,
  'minimum': ?min,
  'maximum': ?max,
};

Map<String, Object?> boolProp(String description) => {
  'type': 'boolean',
  'description': description,
};

Map<String, Object?> stringListProp(
  String description, {
  List<String>? options,
}) => {
  'type': 'array',
  'description': description,
  'items': {'type': 'string', 'enum': ?options},
};

String two(int v) => v.toString().padLeft(2, '0');

String clock(DateTime t) => '${two(t.hour)}:${two(t.minute)}';

/// The date of [t] as a `date` argument.
String isoDay(DateTime t) => '${t.year}-${two(t.month)}-${two(t.day)}';

String dayAndTime(DateTime t) => '${isoDay(t)} ${clock(t)}';

const _weekdayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _monthNames = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// A day as people read it on a card: "Fri 12 Dec".
String cardDay(DateTime t) =>
    '${_weekdayNames[t.weekday - 1]} ${t.day} ${_monthNames[t.month - 1]}';

/// "Fri 12 Dec · 15:00".
String cardDayTime(DateTime t) => '${cardDay(t)} · ${clock(t)}';

/// The moment a settled `date` and a `local-time` argument name together.
DateTime momentOf(Object? day, Object? time) {
  final date = localDate(day! as String)!;
  final (h, m) = timeOfDay(time! as String)!;
  return DateTime(date.year, date.month, date.day, h, m);
}

/// The result of an activity a tool started: [outcome] when an app took
/// it, else the failure Android reported. [model] says what happened for
/// the model, given the app that took it.
ToolResult launchResult(
  Launch launch, {
  required Outcome Function(AppRef? handler) outcome,
  required String Function(AppRef? handler) model,
}) => switch (launch) {
  Launched(:final handler) => ToolResult.ok(model(handler), outcome(handler)),
  _ => launchFailed(launch)!,
};

/// What Android reported for an activity that did not start; null when it
/// started.
ToolResult? launchFailed(Launch launch) => switch (launch) {
  Launched() => null,
  NoHandler() => const ToolResult.failed(
    'No app on this phone can do that.',
    Failure('No app on this phone can do this.'),
  ),
  Refused(:final message) => ToolResult.failed(
    'Android did not allow it: $message',
    const Failure('Android didn’t allow this.', retry: true),
  ),
};

/// "in Clock", or nothing when Android asked the user to choose an app.
String inApp(AppRef? app) => app == null ? '' : ' in ${app.label}';
