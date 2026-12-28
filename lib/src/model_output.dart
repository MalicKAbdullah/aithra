import 'dart:convert';

/// The JSON object in a model reply, or null. Model output is untrusted:
/// small models wrap JSON in prose or code fences, stop mid-object when
/// their token cap is hit, or answer something else entirely, so anything
/// that is not one well-formed object is rejected.
Map<String, Object?>? jsonObjectIn(String raw) {
  for (
    var start = raw.indexOf('{');
    start >= 0;
    start = raw.indexOf('{', start + 1)
  ) {
    final end = _closing(raw, start);
    if (end == null) continue;
    try {
      final v = jsonDecode(raw.substring(start, end + 1));
      if (v is Map<String, Object?>) return v;
    } on FormatException {
      // Not JSON from here; an object may start further in, as in the
      // {{"a": 1}} that Gemma 4 can write.
    }
  }
  return null;
}

/// Where the brace opened at [start] closes, outside strings.
int? _closing(String s, int start) {
  var depth = 0;
  var quoted = false;
  for (var i = start; i < s.length; i++) {
    switch (s[i]) {
      case r'\' when quoted:
        i++;
      case '"':
        quoted = !quoted;
      case '{' when !quoted:
        depth++;
      case '}' when !quoted:
        if (--depth == 0) return i;
    }
  }
  return null;
}

/// [s] on one line with runs of whitespace collapsed; null when it holds
/// control characters other than whitespace.
String? oneLine(String s) {
  if (RegExp(r'[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]').hasMatch(s)) {
    return null;
  }
  return s.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// [s] cut to at most [max] characters.
String clipChars(String s, int max) =>
    s.length <= max ? s : '${s.substring(0, max).trimRight()}…';
