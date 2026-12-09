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
          '${props.isEmpty ? 'none' : props.keys.join(', ')}.';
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
        case 'local-datetime' when _local(v) == null:
          return bad('a local date and time like 2026-03-14T09:30');
        case 'local-date' when localDate(v) == null:
          return bad('a date like 2026-03-14');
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

/// A local date and time; a zone designator is not local and is rejected.
DateTime? _local(String s) {
  final t = DateTime.tryParse(s);
  if (t == null || t.isUtc || RegExp(r'(Z|[+-]\d\d:?\d\d)$').hasMatch(s)) {
    return null;
  }
  return t;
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
