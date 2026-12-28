/// Marks a property the app fills in when it settles a call (the id of the
/// reminder the user named). The model and the user are never shown it.
const String settledKey = 'settled';

/// The properties of [schema] a caller fills in.
Map<String, Map<String, Object?>> askedProperties(
  Map<String, Object?> schema,
) => {
  for (final MapEntry(:key, :value) in (schema['properties']! as Map).entries)
    if ((value as Map)[settledKey] != true)
      key as String: value.cast<String, Object?>(),
};

/// [schema] as the form a reply is held to: every property is written, so
/// none is left out by oversight, and one that may be missing is null when
/// the user did not say it.
Map<String, Object?> writtenInFull(Map<String, Object?> schema) {
  final required = [...?(schema['required'] as List?)?.cast<String>()];
  final asked = askedProperties(schema);
  return {
    'type': 'object',
    'properties': {
      for (final MapEntry(:key, :value) in asked.entries)
        key: required.contains(key)
            ? _form(value)
            : {
                'anyOf': [
                  _form(value),
                  {'type': 'null'},
                ],
              },
    },
    'required': [...asked.keys],
    'additionalProperties': false,
  };
}

/// One property of [writtenInFull]. The formats are the ones [_value] reads.
Map<String, Object?> _form(Map<String, Object?> p) => switch (p['type']) {
  'object' => writtenInFull(p),
  'array' => {
    'type': 'array',
    'items': _form((p['items']! as Map).cast()),
    'minItems': 1,
  },
  final type => {
    'type': type,
    'enum': ?p['enum'],
    'minimum': ?p['minimum'],
    'maximum': ?p['maximum'],
    'pattern': ?switch (p['format']) {
      'date' => r'^([0-9]{4}-)?[0-9]{2}-[0-9]{2}$',
      'local-time' => r'^([01][0-9]|2[0-3]):[0-5][0-9]$',
      'duration' =>
        r'^P([0-9]+D|([0-9]+D)?T([0-9]+H([0-9]+M)?([0-9]+S)?|[0-9]+M([0-9]+S)?|[0-9]+S))$',
      _ => null,
    },
  },
};

/// Checks [args] against [schema], the JSON Schema subset tools use (see
/// `Tool.inputSchema`). Returns null when valid, else a message for the
/// model that names what to fix. Nothing is filled in or coerced except an
/// integral number given for an integer.
String? checkArguments(
  String tool,
  Map<String, Object?> schema,
  Object? args,
  Map<String, Object?> out,
) {
  final props = (schema['properties']! as Map).cast<String, Object?>();
  final required = [...?(schema['required'] as List?)?.cast<String>()];
  // A call with no arguments object means none, which only a tool that
  // needs none can accept.
  if (args == null && required.isEmpty) args = const <String, Object?>{};
  if (args is! Map) return 'The arguments of $tool must be a JSON object.';
  final given = Map<String, Object?>.from(args);
  for (final key in given.keys) {
    if (!props.containsKey(key)) {
      return '$tool has no argument "$key". Arguments: '
          '${props.isEmpty ? 'none' : askedProperties(schema).keys.join(', ')}.';
    }
  }
  for (final name in props.keys) {
    final v = given[name];
    if (v == null) {
      if (required.contains(name)) return '$tool needs the argument "$name".';
      continue;
    }
    final error = _value(name, (props[name]! as Map).cast(), v, out);
    if (error != null) return '$tool: $error';
  }
  return null;
}

String? _value(
  String name,
  Map<String, Object?> p,
  Object? v,
  Map<String, Object?> out,
) {
  String bad(String what) => '"$name" must be $what.';
  final options = (p['enum'] as List?)?.cast<String>();
  switch (p['type']) {
    case 'string':
      if (v is! String || v.trim().isEmpty) return bad('a non-empty string');
      if (options != null && !options.contains(v)) {
        return bad('one of ${options.join(', ')}');
      }
      switch (p['format']) {
        case 'date' when dateOf(v, DateTime.now()) == null:
          return bad('a date like 03-05, or 2027-03-05 with the year');
        case 'local-time' when timeOfDay(v) == null:
          return bad('a 24-hour time like 07:30 or 19:00');
        case 'duration' when durationSeconds(v) == null:
          return bad('an ISO 8601 duration like PT10M or PT1H30M');
      }
      out[name] = v;
    case 'integer':
      if (v is! num || v != v.truncate()) return bad('an integer');
      final n = v.truncate();
      final range = _range(name, p, n);
      if (range != null) return range;
      out[name] = n;
    case 'number':
      if (v is! num) return bad('a number');
      final range = _range(name, p, v);
      if (range != null) return range;
      out[name] = v;
    case 'boolean':
      if (v is! bool) return bad('true or false');
      out[name] = v;
    case 'array':
      final items = (p['items']! as Map).cast<String, Object?>();
      if (items['type'] == 'object') {
        if (v is! List || v.isEmpty || v.any((e) => e is! Map)) {
          return bad('a non-empty list of objects');
        }
        final list = <Map<String, Object?>>[];
        for (final (i, e) in v.indexed) {
          final item = <String, Object?>{};
          final error = checkArguments('$name[$i]', items, e, item);
          if (error != null) return error;
          list.add(item);
        }
        out[name] = list;
        return null;
      }
      if (v is! List || v.isEmpty || v.any((e) => e is! String)) {
        return bad('a non-empty list of strings');
      }
      final itemOptions = (items['enum'] as List?)?.cast<String>();
      if (itemOptions != null && v.any((e) => !itemOptions.contains(e))) {
        return bad('a list of ${itemOptions.join(', ')}');
      }
      out[name] = [for (final e in v) e as String];
    default:
      return 'the schema of "$name" has an unsupported type ${p['type']}.';
  }
  return null;
}

String? _range(String name, Map<String, Object?> p, num v) {
  final min = p['minimum'] as num?, max = p['maximum'] as num?;
  if (min != null && v < min) return '"$name" must be at least $min.';
  if (max != null && v > max) return '"$name" must be at most $max.';
  return null;
}

const _weekdays = [
  'monday',
  'tuesday',
  'wednesday',
  'thursday',
  'friday',
  'saturday',
  'sunday',
];

/// The days a call can name by a word, so the model passes on the day it was
/// told and [dayOf] works out the date.
const List<String> dayWords = ['today', 'tomorrow', ..._weekdays];

/// The date one of [dayWords] is, seen from [now]. A weekday is the next one
/// after today.
DateTime dayOf(String word, DateTime now) {
  final ahead = switch (dayWords.indexOf(word)) {
    0 => 0,
    1 => 1,
    final i => (i - 1 - now.weekday - 1) % 7 + 1,
  };
  return DateTime(now.year, now.month, now.day + ahead);
}

/// The date a `date` argument is, seen from [now]: without a year, the next
/// time it comes. One of [dayWords] means the same here as in a day field.
/// Null when it is no date.
DateTime? dateOf(String date, DateTime now) {
  if (dayWords.contains(date)) return dayOf(date, now);
  if (localDate(date) case final d?) return d;
  if (localDate('${now.year}-$date') case final d?) {
    if (!d.isBefore(DateTime(now.year, now.month, now.day))) return d;
  }
  // 29 February comes only in some years, at most eight apart.
  for (var y = now.year + 1; y <= now.year + 8; y++) {
    if (localDate('$y-$date') case final d?) return d;
  }
  return null;
}

/// A date as YYYY-MM-DD, at the start of that day locally.
DateTime? localDate(String s) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(s.trim());
  if (m == null) return null;
  final (y, mo, d) = (int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  final t = DateTime(y, mo, d);
  return t.year == y && t.month == mo && t.day == d ? t : null;
}

/// A 24-hour time of day as HH:MM: (hour, minute).
(int, int)? timeOfDay(String s) {
  final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(s.trim());
  if (m == null) return null;
  final h = int.parse(m[1]!), min = int.parse(m[2]!);
  return h < 24 && min < 60 ? (h, min) : null;
}

/// The seconds of an ISO 8601 duration of days, hours, minutes and seconds
/// (P1DT2H, PT10M, PT1H30M, PT90S); null for any other form or a length of
/// zero. Years and months are left out: their length depends on the date.
int? durationSeconds(String s) {
  final m = RegExp(
    r'^P(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$',
  ).firstMatch(s.trim().toUpperCase());
  if (m == null || s.trim().toUpperCase().endsWith('T')) return null;
  int part(int i) => m[i] == null ? 0 : int.parse(m[i]!);
  final total = part(1) * 86400 + part(2) * 3600 + part(3) * 60 + part(4);
  return total > 0 ? total : null;
}

/// The tool [name] with arguments [schema] as a one-line signature, for
/// prompts that are plain text.
String signature(String name, Map<String, Object?> schema) {
  final props = askedProperties(schema);
  final required = (schema['required']! as List).cast<String>();
  String type(Map p) {
    final options = (p['enum'] as List?)?.cast<String>();
    if (options != null) return options.join('|');
    switch (p['format']) {
      case 'date':
        return 'MM-DD or YYYY-MM-DD';
      case 'local-time':
        return 'HH:MM';
      case 'duration':
        return 'ISO 8601 duration';
    }
    if (p['type'] == 'array') {
      final items = p['items']! as Map;
      if (items['type'] == 'object') {
        final fields = (items['properties']! as Map).cast<String, Map>();
        return 'list of {${[for (final f in fields.entries) '${f.key}: ${type(f.value)}'].join(', ')}}';
      }
      final options = (items['enum'] as List?)?.join('|');
      return 'list of ${options ?? 'strings'}';
    }
    return '${p['type']}';
  }

  final args = [
    for (final e in props.entries)
      '${e.key}${required.contains(e.key) ? '' : '?'}: ${type(e.value)}',
  ];
  return '$name(${args.join(', ')})';
}
