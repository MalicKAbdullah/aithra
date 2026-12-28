// Aithra's real reply path on this computer: the app's own ChatSession,
// Assistant, prompt building and tools, over a method channel answered here.
// The model runs in eval/engine.py, the phone is eval/phone.dart and the chat
// store is in memory.
//
// Nothing here names a class that differs between releases, so the same file
// measures an older version checked out beside this one (see eval/compare.sh);
// what does differ is in eval/app.dart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:aithra/src/data/vault.dart';
import 'package:aithra/src/platform/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'phone.dart';
import 'recall.dart';

/// Where the model, its runtime and the results are, from the environment
/// eval/run.sh sets.
class HostConfig {
  HostConfig._(this._env);
  factory HostConfig.read() => HostConfig._(Platform.environment);

  final Map<String, String> _env;

  String _need(String name) =>
      _env[name] ??
      (throw StateError('$name is not set; run this through eval/run.sh'));

  String get python => _need('AITHRA_EVAL_PYTHON');
  String get engine => _need('AITHRA_EVAL_ENGINE');
  String get model => _need('AITHRA_EVAL_MODEL');
  String get backend => _need('AITHRA_EVAL_BACKEND');
  String get cache => _need('AITHRA_EVAL_CACHE');
  String get out => _need('AITHRA_EVAL_OUT');
  String get label => _need('AITHRA_EVAL_LABEL');

  /// The context the file loads with on the owner's phone.
  int get context => int.parse(_need('AITHRA_EVAL_CONTEXT'));
  int get seed => int.parse(_need('AITHRA_EVAL_SEED'));

  /// The embedding model, when recall and ranking are to have one.
  String? get embedder => _env['AITHRA_EVAL_EMBEDDER'];
}

/// Encrypted settings, in memory.
class MemoryVault extends Vault {
  MemoryVault(this.docs) : super('/dev/null', Uint8List(32));
  final Map<String, Object?> docs;

  @override
  Future<Object?> read(String name) async => docs[name];

  @override
  Future<void> write(String name, Object? value) async =>
      docs[name] = jsonDecode(jsonEncode(value));
}

/// The model process (eval/engine.py), one request at a time.
class HostEngine {
  HostEngine._(this._process, this._onToken);

  static Future<HostEngine> start(
    HostConfig config,
    void Function(int requestId, String text) onToken,
  ) async {
    final trace = '${config.out}/${config.label}.trace.jsonl';
    final process = await Process.start(config.python, [
      '-I',
      config.engine,
      trace,
      '${config.seed}',
    ]);
    final engine = HostEngine._(process, onToken);
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(engine._line);
    final log = File('${config.out}/${config.label}.engine.log').openWrite();
    unawaited(process.stderr.pipe(log));
    unawaited(process.exitCode.then(engine._exited));
    return engine;
  }

  final Process _process;
  final void Function(int, String) _onToken;
  final Map<int, Completer<Map<String, Object?>>> _waiting = {};
  int _next = 1;

  /// How many requests were made so far.
  int get asked => _next - 1;

  /// Names the case being run in the trace.
  String tag = '';

  void _line(String line) {
    final m = Map<String, Object?>.from(jsonDecode(line) as Map);
    switch (m['event']) {
      case 'token':
        _onToken(m['requestId']! as int, m['text']! as String);
      case 'result':
        _waiting
            .remove(m['id'])!
            .complete(Map<String, Object?>.from(m['value']! as Map));
      case 'error':
        _waiting
            .remove(m['id'])!
            .completeError(
              PlatformException(
                code: 'engine',
                message: m['message']! as String,
              ),
            );
    }
  }

  void _exited(int code) {
    for (final w in _waiting.values) {
      w.completeError(StateError('The model process ended with code $code'));
    }
    _waiting.clear();
  }

  Future<Map<String, Object?>> ask(String op, Map<String, Object?> args) {
    final id = _next++;
    final done = _waiting[id] = Completer();
    _process.stdin.writeln(
      jsonEncode({...args, 'op': op, 'id': id, 'tag': tag}),
    );
    return done.future;
  }

  Future<void> close() async {
    await _process.stdin.close();
    await _process.exitCode;
  }
}

/// A document already read into passages.
class HostDocument {
  const HostDocument(this.id, this.name, this.pages);
  final String id;
  final String name;

  /// Each page's passages.
  final List<List<String>> pages;

  int get chars => pages.expand((p) => p).fold(0, (n, p) => n + p.length);

  Map<String, Object?> row({String? convId, int? msgId}) => {
    'id': id,
    'convId': convId,
    'msgId': msgId,
    'name': name,
    'mime': 'application/pdf',
    'pages': pages.length,
    'paged': true,
    'chars': chars,
    'unreadPages': 0,
    'unreadablePages': 0,
  };
}

/// Answers the app's channel calls: engine calls go to the model process,
/// `tool.*` to the fake phone, `db.*` and `doc.*` to maps held here.
class HostNative {
  HostNative(this.config) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, _handle);
  }

  static const channel = MethodChannel('aithra/eval');

  final HostConfig config;
  final StreamController<Object?> events = StreamController.broadcast();
  late final HostEngine engine;
  FakePhone phone = FakePhone();

  final Map<String, Map<String, Object?>> conversations = {};
  final Map<String, List<Map<String, Object?>>> messages = {};
  final Map<String, Uint8List> images = {};
  final Map<String, HostDocument> documents = {};
  final Map<int, (String, List<String>)> attached = {};
  final Map<int, List<String>> actions = {};
  int _nextId = 1;

  Future<void> start() async {
    engine = await HostEngine.start(
      config,
      (id, text) =>
          events.add({'type': 'token', 'requestId': id, 'text': text}),
    );
  }

  /// Forgets every chat and gives the phone back its first state.
  void reset() {
    conversations.clear();
    messages.clear();
    images.clear();
    documents.clear();
    attached.clear();
    actions.clear();
    phone = FakePhone();
  }

  Future<Object?> _handle(MethodCall call) async {
    if (call.method == 'db.updateConversation') {
      final fields = (call.arguments as Map)['fields']! as Map;
      conversations[(call.arguments as Map)['id']]!.addAll(
        Map<String, Object?>.from(fields),
      );
      return null;
    }
    final a = switch (call.arguments) {
      final Map m => Map<String, Object?>.from(m),
      _ => const <String, Object?>{},
    };
    return switch (call.method) {
      'engine.load' => _load(a),
      'engine.unload' => engine.ask('unload', const {}),
      'engine.generate' => _generate(a),
      'engine.prepare' => engine.ask('prepare', _withImages(a)),
      // LiteRT-LM has no tokenizer on Android, and the app must cope there.
      'engine.countTokens' => {'counts': null, 'overhead': null},
      'engine.cancel' => null,
      'app.visible' => true,
      'app.replying' => false,
      'device.info' => {
        'totalRamMb': 7680,
        'gpu': 'Mali-G715',
        'availRamMb': 3500,
        'runtimeVersions': {'litertlm': 'host', 'llamacpp': 'host'},
      },
      'storage.info' => {'freeBytes': 1 << 34},
      'file.list' => _files(),
      'embed.texts' => _embed(a),
      'db.recall' => _recall(a),
      'db.vectorStatus' => {'indexed': 0, 'total': 0},
      'db.indexVectors' => 0,
      'db.conversations' => [
        for (final id in conversations.keys.toList().reversed) _row(id),
      ].skip(a['offset']! as int).take(a['limit']! as int).toList(),
      'db.conversation' =>
        conversations.containsKey(a['id']) ? _row(a['id']! as String) : null,
      'db.createConversation' => _create(a),
      'db.addMessage' => _add(a),
      'db.updateMessage' => _update(a),
      'db.setStats' => _setStats(a),
      'db.messages' => [
        for (final m in messages[a['convId']]!.reversed)
          if ((m['seq']! as int) < (a['beforeSeq']! as int)) m,
      ].take(a['limit']! as int).toList(),
      'db.messageRange' => [
        for (final m in messages[a['convId']]!)
          if ((m['seq']! as int) >= (a['fromSeq']! as int) &&
              (m['seq']! as int) < (a['toSeq']! as int))
            m,
      ],
      'db.putImage' => images[a['id']! as String] = a['jpeg']! as Uint8List,
      'db.image' => images[a['id']],
      'db.actions' => [
        for (final m in messages[a['convId']]!)
          for (final (i, d) in (actions[m['id']] ?? const []).indexed)
            {'msgId': m['id'], 'ord': i, 'data': d},
      ],
      'db.putActions' => actions[a['msgId']! as int] = [
        for (final c in a['calls']! as List) c as String,
      ],
      'db.updateAction' =>
        actions[a['msgId']]![a['ord']! as int] = a['data']! as String,
      'doc.ofConversation' => [
        for (final MapEntry(:key, value: (conv, ids)) in attached.entries)
          if (conv == a['convId'])
            for (final id in ids) documents[id]!.row(convId: conv, msgId: key),
      ],
      'doc.attach' => _attach(a),
      'doc.pages' => [
        for (final (i, page) in documents[a['id']]!.pages.indexed)
          {'page': i + 1, 'text': page.join('\n\n')},
      ],
      'doc.passagesInOrder' => _passages(a['ids']! as List),
      'tool.device' => phone.device(
        a['op']! as String,
        Map<String, Object?>.from(a['args']! as Map),
      ),
      'tool.intent' => phone.intent(
        Map<String, Object?>.from(a['spec']! as Map),
      ),
      'tool.apps' => evalApps,
      'tool.permission' || 'tool.granted' => true,
      // Everything else reports nothing: no provider apps, no citations,
      // no scanned pages.
      'tool.providers' ||
      'tool.providerPackages' ||
      'doc.citations' ||
      'doc.search' ||
      'doc.unreadPages' ||
      'doc.unprepared' ||
      'doc.pendingSummaries' ||
      'db.recentActions' ||
      'download.query' => const <Object?>[],
      _ => null,
    };
  }

  Future<Map<String, Object?>> _load(Map<String, Object?> a) async {
    final r = await engine.ask('load', {
      'path': config.model,
      'backend': config.backend,
      'threads': a['threads'],
      'vision': a['vision'],
      'maxTokens': a['maxTokens'],
      'contextSize': a['contextSize'],
      'cacheDir': config.cache,
    });
    return {...r, 'peakRssMb': 1.0, 'peakOwnedMb': 1.0, 'cacheWrittenMb': 0.0};
  }

  Future<Map<String, Object?>> _generate(Map<String, Object?> a) =>
      engine.ask('generate', _withImages(a));

  /// [a] with each turn's pictures as the model process reads them.
  Map<String, Object?> _withImages(Map<String, Object?> a) => {
    ...a,
    'turns': [
      for (final t in a['turns']! as List)
        {
          ...Map<String, Object?>.from(t as Map),
          'images': [
            for (final bytes in t['images'] as List? ?? const [])
              base64Encode(bytes as Uint8List),
            for (final id in t['imageIds'] as List? ?? const [])
              base64Encode(images[id]!),
          ],
        },
    ],
  };

  late final HostRecall recall = HostRecall(_vectors);

  Future<List<Map<String, Object?>>> _recall(Map<String, Object?> a) {
    final conv = a['convId']! as String;
    final mine = {for (final m in messages[conv]!) m['id']};
    return recall.recall(
      a['query']! as String,
      all: [
        for (final MapEntry(:key, :value) in messages.entries)
          for (final m in value) {...m, 'convId': key},
      ],
      candidate: (m) => mine.contains(m['id'])
          ? (m['seq']! as int) < (a['foldedUpto']! as int)
          : a['others']! as bool,
    );
  }

  Future<List<Float32List>> _embed(Map<String, Object?> a) => _vectors([
    for (final t in a['texts']! as List) t as String,
  ], query: a['query']! as bool);

  Future<List<Float32List>> _vectors(
    List<String> texts, {
    required bool query,
  }) async {
    final r = await engine.ask('embed', {
      'path': config.embedder,
      'texts': texts,
      'query': query,
    });
    return [
      for (final v in r['vectors']! as List)
        Float32List.fromList([
          for (final x in v as List) (x as num).toDouble(),
        ]),
    ];
  }

  List<Map<String, Object?>> _files() => [
    {
      'path': config.model,
      'name': modelName,
      'size': modelBytes,
      'info': {
        'maxContextTokens': config.context,
        'dynamicContext': true,
        'drafts': false,
        'kvTokens': 32003,
        'kvBytesPerToken': 6 * 1024,
        'thinks': true,
        'sampler': null,
      },
    },
    if (config.embedder case final path?)
      {
        'path': path,
        'name': 'embeddinggemma-300M-Q8_0.gguf',
        'size': File(path).lengthSync(),
      },
  ];

  /// The size and name the catalog expects of the chat model, whatever file
  /// is run.
  int modelBytes = 0;
  String modelName = '';

  Map<String, Object?> _row(String id) {
    final list = messages[id]!;
    return {
      ...conversations[id]!,
      'messageCount': list.length,
      'preview': list.isEmpty ? null : list.last['content'],
      'previewRole': list.isEmpty ? null : list.last['role'],
    };
  }

  Object? _create(Map<String, Object?> a) {
    final id = a['id']! as String;
    conversations[id] = {
      'id': id,
      'title': a['title'],
      'created': a['now'],
      'updated': a['now'],
      'pinned': false,
      'summary': null,
      'summarizedUpto': 0,
      'draft': null,
      'scroll': 0.0,
      'private': a['private'],
      'direct': a['direct'],
      'searchLibrary': a['searchLibrary'] ?? false,
    };
    messages[id] = [];
    return null;
  }

  Object? _attach(Map<String, Object?> a) {
    attached[a['msgId']! as int] = (
      a['convId']! as String,
      [for (final id in a['ids']! as List) id as String],
    );
    return null;
  }

  Map<String, Object?> _add(Map<String, Object?> a) {
    final list = messages[a['convId']]!;
    final seq = list.fold(-1, (n, m) => math.max(n, m['seq']! as int)) + 1;
    final id = _nextId++;
    list.add({
      'id': id,
      'seq': seq,
      'role': a['role'],
      'content': a['content'],
      'images': a['images'],
      'created': a['now'],
      'stats': a['stats'],
      'version': 0,
      'versionCount': 1,
    });
    return {'id': id, 'seq': seq, 'version': 0, 'versionCount': 1};
  }

  Object? _setStats(Map<String, Object?> a) {
    for (final m in messages.values.expand((l) => l)) {
      if (m['id'] == a['id']) m['stats'] = a['stats'];
    }
    return null;
  }

  Object? _update(Map<String, Object?> a) {
    for (final m in messages.values.expand((l) => l)) {
      if (m['id'] == a['id']) {
        m['content'] = a['content'];
        m['stats'] = a['stats'];
      }
    }
    return null;
  }

  List<Map<String, Object?>> _passages(List<Object?> ids) {
    final out = <Map<String, Object?>>[];
    for (final id in ids) {
      var ord = 0;
      for (final (page, passages) in documents[id]!.pages.indexed) {
        for (final text in passages) {
          out.add({
            'docId': id,
            'ord': ord++,
            'page': page + 1,
            'text': text,
            'score': null,
          });
        }
      }
    }
    return out;
  }

  NativeBridge bridge() =>
      NativeBridge(channel: channel, events: events.stream);
}
