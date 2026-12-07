/// Reads JSON with the JSON5 conveniences small models habitually emit:
/// `//` and `/* */` comments, trailing commas, unquoted object keys and
/// single-quoted strings. Throws a [FormatException] naming the position of
/// anything else it cannot read.
Object? parseJson5(String source) {
  final p = _Json5(source);
  final v = p._value();
  p._skip();
  if (p.i < source.length) p._fail('Unexpected "${source[p.i]}"');
  return v;
}

class _Json5 {
  _Json5(this.s);

  final String s;
  int i = 0;

  Never _fail(String message) => throw FormatException(message, s, i);

  void _skip() {
    while (i < s.length) {
      final c = s[i];
      if (c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '﻿') {
        i++;
      } else if (s.startsWith('//', i)) {
        final end = s.indexOf('\n', i);
        i = end < 0 ? s.length : end;
      } else if (s.startsWith('/*', i)) {
        final end = s.indexOf('*/', i + 2);
        if (end < 0) _fail('Unclosed comment');
        i = end + 2;
      } else {
        return;
      }
    }
  }

  Object? _value() {
    _skip();
    if (i >= s.length) _fail('The spec ends too early');
    final c = s[i];
    if (c == '{') return _object();
    if (c == '[') return _array();
    if (c == '"' || c == "'") return _string();
    for (final (word, value) in const [
      ('true', true),
      ('false', false),
      ('null', null),
    ]) {
      if (s.startsWith(word, i)) {
        i += word.length;
        return value;
      }
    }
    final number = RegExp(
      r'[-+]?(\d+\.?\d*|\.\d+)([eE][-+]?\d+)?',
    ).matchAsPrefix(s, i);
    if (number == null) _fail('Unexpected "$c"');
    i = number.end;
    return num.parse(number[0]!.replaceFirst('+', ''));
  }

  Map<String, Object?> _object() {
    i++;
    final out = <String, Object?>{};
    while (true) {
      _skip();
      if (i < s.length && s[i] == '}') {
        i++;
        return out;
      }
      final key = _key();
      _skip();
      if (i >= s.length || s[i] != ':') _fail('Expected ":" after "$key"');
      i++;
      out[key] = _value();
      _skip();
      if (i < s.length && s[i] == ',') {
        i++;
      } else if (i < s.length && s[i] == '}') {
        i++;
        return out;
      } else {
        _fail('Expected "," or "}"');
      }
    }
  }

  String _key() {
    if (i < s.length && (s[i] == '"' || s[i] == "'")) return _string();
    final name = RegExp(r'[A-Za-z_$][A-Za-z_$0-9]*').matchAsPrefix(s, i);
    if (name == null) _fail('Expected a key');
    i = name.end;
    return name[0]!;
  }

  List<Object?> _array() {
    i++;
    final out = <Object?>[];
    while (true) {
      _skip();
      if (i < s.length && s[i] == ']') {
        i++;
        return out;
      }
      out.add(_value());
      _skip();
      if (i < s.length && s[i] == ',') {
        i++;
      } else if (i < s.length && s[i] == ']') {
        i++;
        return out;
      } else {
        _fail('Expected "," or "]"');
      }
    }
  }

  String _string() {
    final quote = s[i++];
    final b = StringBuffer();
    while (i < s.length) {
      final c = s[i++];
      if (c == quote) return b.toString();
      if (c != r'\') {
        b.write(c);
        continue;
      }
      if (i >= s.length) break;
      final e = s[i++];
      switch (e) {
        case 'n':
          b.write('\n');
        case 't':
          b.write('\t');
        case 'r':
          b.write('\r');
        case 'b':
          b.write('\b');
        case 'f':
          b.write('\f');
        case 'u':
          final hex = i + 4 <= s.length ? s.substring(i, i + 4) : '';
          final code = int.tryParse(hex, radix: 16);
          if (code == null) _fail('Bad \\u escape');
          b.writeCharCode(code);
          i += 4;
        default:
          b.write(e);
      }
    }
    _fail('Unclosed string');
  }
}
