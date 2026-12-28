import 'dart:async';
import 'dart:convert';

import 'package:aithra/src/chat/chat_folder.dart';
import 'package:aithra/src/chat/context_builder.dart';
import 'package:aithra/src/engine/engine_service.dart';
import 'package:aithra/src/models/catalog.dart';
import 'package:aithra/src/platform/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _context = 4096;
const _fixed = 900;

/// One stored chat, and a model whose note on messages is the codes in them.
class _Native extends NativeBridge {
  _Native() : super(channel: const MethodChannel('t'), events: _events.stream);

  static final _events = StreamController<Object?>.broadcast();

  final List<Map<String, Object?>> messages = [];
  String? summary;
  int summarizedUpto = 0;

  /// What the model was asked, and what the user does while it writes.
  final List<String> asked = [];
  void Function()? whileWriting;
  int folds = 0;

  void say(String user, String model) {
    for (final (role, text) in [('user', user), ('model', model)]) {
      messages.add({
        'id': messages.length + 1,
        'seq': messages.length,
        'role': role,
        'content': text,
        'images': const <String>[],
        'created': 0,
        'stats': null,
        'version': 0,
        'versionCount': 1,
      });
    }
  }

  @override
  Future<Map<String, Object?>?> dbConversation(String id) async => {
    'id': id,
    'title': 'Chat',
    'created': 0,
    'updated': 0,
    'pinned': false,
    'summary': summary,
    'summarizedUpto': summarizedUpto,
    'messageCount': messages.length,
    'draft': null,
    'scroll': 0.0,
    'private': false,
    'direct': false,
    'searchLibrary': false,
  };

  @override
  Future<List<Map<String, Object?>>> dbMessageRange(
    String convId,
    int from,
    int to,
  ) async => [
    for (final m in messages)
      if ((m['seq']! as int) >= from && (m['seq']! as int) < to) m,
  ];

  @override
  Future<void> dbUpdateConversation(
    String id,
    Map<String, Object?> fields,
  ) async {
    folds++;
    summary = fields['summary'] as String?;
    summarizedUpto = fields['summarizedUpto']! as int;
  }

  @override
  Future<Map<String, Object?>> load({
    required String runtime,
    required String path,
    required String backend,
    required int? threads,
    required bool vision,
    required int? maxTokens,
    required int contextSize,
    required bool drafts,
  }) async => {
    'contextSize': contextSize,
    'loadMs': 1.0,
    'peakRssMb': 1.0,
    'peakOwnedMb': 1.0,
    'cacheWrittenMb': 0.0,
  };

  @override
  Future<bool> appVisible() async => true;
  @override
  Future<bool> appReplying() async => false;
  @override
  Future<void> cancel(int requestId) async {}

  @override
  Future<Map<String, Object?>> generate({
    required int requestId,
    required List<EngineTurn> turns,
    required int? maxTokens,
    required double temperature,
    required int topK,
    required double topP,
    required bool ignoreEos,
    bool keepContext = false,
    bool reuse = true,
    bool background = false,
    bool thinking = false,
    bool holdOpening = false,
    String? tools,
    String? schema,
  }) async {
    final ask = turns.single.text;
    asked.add(ask);
    whileWriting?.call();
    final codes = RegExp(r'code\d+').allMatches(ask).map((m) => m[0]!);
    _events.add({
      'type': 'token',
      'requestId': requestId,
      'text': codes.isEmpty ? 'Small talk.' : codes.join(' '),
    });
    return {'cancelled': false};
  }
}

int _tokens(String text) => (utf8.encode(text).length * 0.3).ceil();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Native native;
  late EngineService engine;
  late ChatFolder folder;

  setUp(() async {
    native = _Native();
    engine = EngineService(native);
    folder = ChatFolder(native);
    await engine.ensureLoaded(
      catalog.first,
      '/models/m',
      catalog.first.backends.first,
    );
  });

  Future<void> afterReply({int? used}) => folder.run(
    convId: 'c',
    run: engine.backgroundRun(),
    used: used,
    fixed: _fixed,
    contextTokens: _context,
    costs: (texts) async => [for (final t in texts) _tokens(t)],
    told: (m) => m.content,
  );

  int unfolded() => native.messages
      .where((m) => (m['seq']! as int) >= native.summarizedUpto)
      .fold(0, (n, m) => n + _tokens(m['content']! as String));

  String filler(int i) => 'word$i ' * 45;

  test('a chat of 80 messages folds as it goes and loses no code', () async {
    for (var i = 0; i < 40; i++) {
      native.say('Note code$i. ${filler(i)}', 'Noted. ${filler(i)}');
      await afterReply();
      expect(
        _fixed + unfolded(),
        lessThanOrEqualTo(chatLimit(_context)),
        reason: 'after message ${native.messages.length}',
      );
      // Whatever is folded is in the notes, and what is not is in the
      // prompt word for word, from a message of the user on.
      final first = native.messages[native.summarizedUpto];
      expect(first['role'], 'user');
      final folded = native.summarizedUpto ~/ 2;
      expect(native.summary?.split(RegExp(r'\s+')) ?? const <String>[], [
        for (var c = 0; c < folded; c++) 'code$c',
      ]);
    }
    expect(native.folds, greaterThan(2));
  });

  test('the notes are written before the chat is full', () async {
    while (native.folds == 0) {
      native.say(filler(1), filler(2));
      final written = native.asked.length;
      await afterReply();
      if (native.folds == 0) continue;
      // The fold itself asked for the last stretch at most.
      expect(written, greaterThan(0));
      expect(native.asked.length - written, lessThanOrEqualTo(1));
    }
  });

  test('a message sent while a note is written loses nothing', () async {
    native.whileWriting = engine.preemptBackground;
    for (var i = 0; i < 12; i++) {
      native.say('Note code$i. ${filler(i)}', filler(i));
      await afterReply();
    }
    expect(native.asked, isNotEmpty);
    expect(native.summarizedUpto, 0);
    expect(native.summary, isNull);

    native.whileWriting = null;
    await afterReply();
    expect(native.summary, startsWith('code0 code1'));
    expect(_fixed + unfolded(), lessThanOrEqualTo(chatLimit(_context)));
  });

  test('notes on a message that was rewritten are not used', () async {
    native.say('Note code0. ${filler(0)}', filler(0));
    while (native.asked.isEmpty) {
      native.say(filler(1), filler(2));
      await afterReply();
    }
    expect(native.folds, 0);
    native.messages.first['content'] = 'Note code99. ${filler(0)}';
    folder.forget();
    while (native.folds == 0) {
      native.say(filler(1), filler(2));
      await afterReply();
    }
    expect(native.summary, contains('code99'));
    expect(native.summary, isNot(contains('code0')));
  });

  test('what earlier questions brought along makes a chat full too', () async {
    for (var i = 0; i < 8; i++) {
      native.say(filler(i), filler(i));
    }
    await afterReply(used: 1000);
    expect(native.folds, 0);
    await afterReply(used: _context - 100);
    expect(native.folds, 1);
  });
}
