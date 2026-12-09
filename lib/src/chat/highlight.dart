/// A small single-pass syntax highlighter for code blocks in replies. It
/// knows comments, strings, numbers and the keywords of common languages,
/// which is enough colour to read code at a glance without a grammar per
/// language. Half-written input (an unclosed string while streaming) is
/// fine: the token simply runs to the end.
enum TokenKind { plain, keyword, string, comment, number }

class CodeToken {
  const CodeToken(this.text, this.kind);
  final String text;
  final TokenKind kind;

  @override
  bool operator ==(Object other) =>
      other is CodeToken && other.text == text && other.kind == kind;

  @override
  int get hashCode => Object.hash(text, kind);

  @override
  String toString() => '${kind.name}("$text")';
}

const _hashComment = {
  'python', 'py', 'sh', 'bash', 'shell', 'zsh', 'console', 'ruby', 'rb', //
  'yaml', 'yml', 'toml', 'r', 'perl', 'dockerfile', 'makefile', 'ini',
  'conf', 'powershell', 'ps1', 'elixir', 'nim',
};

const _dashComment = {'sql', 'lua', 'haskell', 'hs'};

const _keywords = {
  // Shared by many languages.
  'if', 'else', 'for', 'while', 'do', 'return', 'break', 'continue', //
  'switch', 'case', 'default', 'try', 'catch', 'finally', 'throw', 'new',
  'class', 'import', 'from', 'as', 'in', 'is', 'not', 'and', 'or',
  'true', 'false', 'null', 'nil', 'this', 'self', 'super', 'static',
  'const', 'final', 'var', 'let', 'void', 'async', 'await', 'yield',
  'with', 'extends', 'implements', 'interface', 'enum', 'public',
  'private', 'protected', 'abstract', 'package', 'export',
  // Python
  'def', 'elif', 'lambda', 'pass', 'raise', 'except', 'global',
  'nonlocal', 'del', 'assert', 'True', 'False', 'None',
  // JS / TS
  'function', 'typeof', 'instanceof', 'undefined', 'of',
  // C family, Rust, Go, Kotlin, Swift
  'int', 'char', 'float', 'double', 'bool', 'long', 'struct', 'fn', 'mut',
  'impl', 'pub', 'func', 'defer', 'fun', 'guard', 'unsafe', 'trait',
  // Shell
  'then', 'fi', 'done', 'esac',
  // SQL, conventionally upper case
  'SELECT', 'FROM', 'WHERE', 'INSERT', 'UPDATE', 'DELETE', 'CREATE',
  'TABLE', 'INTO', 'VALUES', 'JOIN', 'ON', 'GROUP', 'BY', 'ORDER', 'AND',
  'OR', 'NOT', 'NULL', 'AS', 'LIMIT',
};

bool _isIdentStart(int c) =>
    (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F;

bool _isIdent(int c) => _isIdentStart(c) || (c >= 0x30 && c <= 0x39);

bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

List<CodeToken> highlight(String code, String language) =>
    _highlight(code, language, from: 0, tokens: [], plain: '');

/// Highlights code that grows by appending: a fence still streaming. Each
/// call scans from the last line start the scan reached between tokens,
/// since nothing before it can change, so a frame costs about the last
/// line rather than the whole block. Equal to [highlight] of the same code.
class IncrementalHighlight {
  String _language = '';

  /// The code up to [_resume], a line start reached between tokens.
  String _settled = '';
  int _resume = 0;

  /// The tokens before [_resume], and the plain text right before it that
  /// a following plain run joins.
  List<CodeToken> _done = const [];
  String _plain = '';

  /// The settled part of the last [of]: the tokens of the whole lines
  /// before the line still being written, without the line break that ends
  /// them. The same list object until another line settles.
  List<CodeToken> get settledLines => _settledLines;
  List<CodeToken> _settledLines = const [];

  /// The tokens after [settledLines] in the last [of]: the line being
  /// written.
  List<CodeToken> get lastLine => _lastLine;
  List<CodeToken> _lastLine = const [];

  List<CodeToken> of(String code, String language) {
    if (language != _language || !code.startsWith(_settled)) {
      _language = language;
      _settled = '';
      _resume = 0;
      _done = const [];
      _plain = '';
      _settledLines = const [];
    }
    final tokens = [..._done];
    var mark = (at: _resume, count: _done.length, plain: _plain);
    _highlight(
      code,
      language,
      from: _resume,
      tokens: tokens,
      plain: _plain,
      lineStart: (at, count, plain) =>
          mark = (at: at, count: count, plain: plain),
    );
    if (mark.at > _resume) {
      _resume = mark.at;
      _settled = code.substring(0, mark.at);
      _done = tokens.sublist(0, mark.count);
      _plain = mark.plain;
      // A line start follows a line break, which is always plain text and
      // so still pending there.
      final rest = _plain.substring(0, _plain.length - 1);
      _settledLines = [
        ..._done,
        if (rest.isNotEmpty) CodeToken(rest, TokenKind.plain),
      ];
    }
    // The first token after the settled ones is the pending plain text,
    // joined by any plain text that follows it.
    final after = tokens.sublist(_done.length);
    if (_plain.isNotEmpty) {
      final first = after.first.text.substring(_plain.length);
      if (first.isEmpty) {
        after.removeAt(0);
      } else {
        after[0] = CodeToken(first, TokenKind.plain);
      }
    }
    _lastLine = after;
    return tokens;
  }
}

/// Scans [code] from [from], which must be a position the scan reaches
/// between tokens, adding to [tokens] with [plain] as the plain text
/// pending before [from]. [lineStart] hears of every line start after
/// [from] that the scan reaches between tokens: the position, how many
/// tokens are final there and the plain text still pending.
List<CodeToken> _highlight(
  String code,
  String language, {
  required int from,
  required List<CodeToken> tokens,
  required String plain,
  void Function(int at, int count, String plain)? lineStart,
}) {
  final lang = language.toLowerCase();
  final known = lang.isNotEmpty;
  final hash = _hashComment.contains(lang) || !known;
  final slash = !_hashComment.contains(lang) && !_dashComment.contains(lang);
  final dash = _dashComment.contains(lang);

  final pending = StringBuffer(plain);
  void flushPlain() {
    if (pending.isNotEmpty) {
      tokens.add(CodeToken(pending.toString(), TokenKind.plain));
      pending.clear();
    }
  }

  void add(int start, int end, TokenKind kind) {
    flushPlain();
    tokens.add(CodeToken(code.substring(start, end), kind));
  }

  int lineEnd(int from) {
    final n = code.indexOf('\n', from);
    return n < 0 ? code.length : n;
  }

  var i = from;
  final n = code.length;
  while (i < n) {
    if (lineStart != null && i > from && code.codeUnitAt(i - 1) == 0x0A) {
      lineStart(i, tokens.length, pending.toString());
    }
    final c = code.codeUnitAt(i);
    final next = i + 1 < n ? code.codeUnitAt(i + 1) : 0;
    // Comments. An unknown language treats `#` as a comment only where a
    // shell or Python comment could start, so `#include` and CSS colours
    // survive.
    final hashHere =
        c == 0x23 &&
        hash &&
        (known ||
            i == 0 ||
            code.codeUnitAt(i - 1) == 0x20 ||
            code.codeUnitAt(i - 1) == 0x0A);
    if (hashHere ||
        (slash && c == 0x2F && next == 0x2F) ||
        (dash && c == 0x2D && next == 0x2D)) {
      final end = lineEnd(i);
      add(i, end, TokenKind.comment);
      i = end;
      continue;
    }
    if (slash && c == 0x2F && next == 0x2A) {
      final close = code.indexOf('*/', i + 2);
      final end = close < 0 ? n : close + 2;
      add(i, end, TokenKind.comment);
      i = end;
      continue;
    }
    // Strings: ', ", ` with backslash escapes, never across a line except
    // for backticks (template literals).
    if (c == 0x22 || c == 0x27 || c == 0x60) {
      var j = i + 1;
      while (j < n) {
        final d = code.codeUnitAt(j);
        if (d == 0x5C) {
          j += 2;
          continue;
        }
        if (d == c) {
          j++;
          break;
        }
        if (d == 0x0A && c != 0x60) break;
        j++;
      }
      if (j > n) j = n;
      add(i, j, TokenKind.string);
      i = j;
      continue;
    }
    if (_isDigit(c) && (i == 0 || !_isIdent(code.codeUnitAt(i - 1)))) {
      var j = i + 1;
      while (j < n &&
          (_isIdent(code.codeUnitAt(j)) || code.codeUnitAt(j) == 0x2E)) {
        j++;
      }
      add(i, j, TokenKind.number);
      i = j;
      continue;
    }
    if (_isIdentStart(c)) {
      var j = i + 1;
      while (j < n && _isIdent(code.codeUnitAt(j))) {
        j++;
      }
      final word = code.substring(i, j);
      if (_keywords.contains(word)) {
        add(i, j, TokenKind.keyword);
      } else {
        pending.write(word);
      }
      i = j;
      continue;
    }
    pending.writeCharCode(c);
    i++;
  }
  flushPlain();
  return tokens;
}
