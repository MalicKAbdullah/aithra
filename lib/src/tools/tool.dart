/// Whether running a tool changes anything outside Aithra. Confirmation
/// tools wait for the user's tap on a card; read-only tools run at once.
enum ToolRisk { readOnly, confirm }

/// What a tool gives back to the model.
class ToolResult {
  const ToolResult.ok(this.text) : ok = true;
  const ToolResult.failed(this.text) : ok = false;

  final bool ok;
  final String text;
}

/// What a tool may use to act: the phone, through [platform].
abstract class ToolEnv {
  /// Starts an activity described by [intent] (see `tool.intent` in
  /// ToolIntents.kt).
  Future<ToolResult> startIntent(Map<String, Object?> intent);

  /// Runs a device operation implemented natively (see DeviceOps.kt).
  Future<ToolResult> device(String op, Map<String, Object?> args);

  /// Calls [tool] of the installed provider app [package] with JSON
  /// [arguments] (see docs/tools.md).
  Future<ToolResult> callProvider(
    String package,
    String tool,
    Map<String, Object?> arguments,
  );

  /// Asks for the runtime [permission] if the user has not decided yet;
  /// whether it is granted.
  Future<bool> permission(String permission);

  DateTime now();
}

/// A capability the model can call. Implement it in one file and list it
/// in a [ToolProvider]; the prompt, the schema, validation, the
/// confirmation card and the result round-trip are generic.
abstract class Tool {
  const Tool();

  /// Unique across providers; letters, digits and underscores.
  String get name;
  String get description;

  /// A JSON Schema of the arguments: an object whose properties are
  /// `string` (optionally with `enum` or `format: local-datetime`),
  /// `integer`, `number`, `boolean` or `array` of strings.
  Map<String, Object?> get inputSchema;

  ToolRisk get risk;

  /// The card's heading, such as "Set an alarm".
  String get title;

  /// What the tool does, in one short sentence to the user (Settings →
  /// Actions); [description] is written for the model.
  String get blurb;

  /// The Android runtime permission asked for at the tool's first use, or
  /// null.
  String? get permission => null;

  /// What will happen, in a sentence, from validated arguments.
  String summary(Map<String, Object?> args);

  /// Runs the tool with arguments already checked against [inputSchema].
  Future<ToolResult> run(ToolEnv env, Map<String, Object?> args);

  Map<String, Object?> declaration() => {
    'name': name,
    'description': description,
    'parameters': inputSchema,
  };
}

/// A group of tools the user switches on and off together (Settings →
/// Actions lists providers and their tools).
abstract class ToolProvider {
  const ToolProvider();

  /// Stable id, stored in settings.
  String get id;
  String get title;
  String get description;

  /// Whether the provider ships with Aithra. Third-party providers are off
  /// until the user enables them.
  bool get builtIn;

  List<Tool> get tools;
}

/// Builds an object schema from [properties] (each a property schema).
Map<String, Object?> objectSchema(
  Map<String, Map<String, Object?>> properties, {
  List<String> required = const [],
}) => {'type': 'object', 'properties': properties, 'required': required};

Map<String, Object?> stringProp(String description, {List<String>? options}) =>
    {'type': 'string', 'description': description, 'enum': ?options};

Map<String, Object?> dateTimeProp(String description) => {
  'type': 'string',
  'format': 'local-datetime',
  'description': '$description Local time as YYYY-MM-DDTHH:MM.',
};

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

String dayAndTime(DateTime t) =>
    '${t.year}-${two(t.month)}-${two(t.day)} ${clock(t)}';

/// The local time of a validated `local-datetime` argument.
DateTime localTime(Object? v) => DateTime.parse(v! as String);
