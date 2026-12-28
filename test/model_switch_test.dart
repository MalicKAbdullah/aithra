import 'dart:async';
import 'dart:convert';

import 'package:aithra/src/assistant.dart';
import 'package:aithra/src/calibration/correctness.dart';
import 'package:aithra/src/data/settings_store.dart';
import 'package:aithra/src/data/vault.dart';
import 'package:aithra/src/engine/engine_service.dart';
import 'package:aithra/src/models/catalog.dart';
import 'package:aithra/src/models/download_state.dart';
import 'package:aithra/src/models/model_manager.dart';
import 'package:aithra/src/models/model_switch.dart';
import 'package:aithra/src/platform/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_replies.dart';

final _old = catalog.firstWhere((m) => m.replacedBy != null);
final _new = catalog.firstWhere((m) => m.id == _old.replacedBy);
final _other = catalog.firstWhere((m) => m.id == _new.otherwise);

class _MemVault extends Vault {
  _MemVault() : super('/dev/null', Uint8List(32));
  final Map<String, Object?> docs = {};

  @override
  Future<Object?> read(String name) async => docs[name];

  @override
  Future<void> write(String name, Object? value) async =>
      docs[name] = jsonDecode(jsonEncode(value));
}

/// A phone's storage, downloads and engine, which outlive one run of the app.
class _Phone extends NativeBridge with FakeReplies {
  _Phone._(this._sink)
    : super(channel: const MethodChannel('fake'), events: _sink.stream);
  factory _Phone() => _Phone._(StreamController.broadcast());

  final StreamController<Object?> _sink;
  final vault = _MemVault();

  /// Complete files by name.
  final files = {_old.fileName: _old.sizeBytes};
  Map<String, Object?>? download;
  int free = 10 * 1000 * 1000 * 1000;

  /// What happened, in order: `load <file> <backend>`, `delete <file>`.
  final log = <String>[];

  /// What each file was last loaded with.
  final loads = <String, ({int? maxTokens, int contextSize, bool drafts})>{};

  /// Files that fail to load.
  Set<String> broken = {};
  String gpu = 'Mali-G715';

  /// Holds the new file's first load.
  Completer<void>? held;

  void downloaded() {
    final name = download!['fileName']! as String;
    files[name] = catalog.firstWhere((m) => m.fileName == name).sizeBytes;
    download = null;
  }

  @override
  Future<Map<String, Object?>> deviceInfo() async => {
    ...await super.deviceInfo(),
    'systemBuild': 'build 1',
    'gpu': gpu,
    'runtimeVersions': {'litertlm': '0.21.0', 'llamacpp': 'b11935'},
  };

  @override
  Future<bool> closedCleanly(DateTime since) async => true;

  @override
  Future<List<Map<String, Object?>>> listModelFiles() async => [
    for (final e in files.entries)
      {
        'path': '/models/${e.key}',
        'name': e.key,
        'size': e.value,
        'info': {
          // What the GPU file says of itself; the others say 4096 and that
          // they draft.
          'maxContextTokens': e.key == _new.fileName ? 8192 : 4096,
          'dynamicContext': true,
          'kvTokens': 32768,
          'kvBytesPerToken': 6144,
          'thinks': false,
          'drafts': e.key != _new.fileName,
        },
      },
  ];

  @override
  Future<List<Map<String, Object?>>> queryDownloads() async => [?download];

  @override
  Future<Map<String, Object?>> storageInfo() async => {'freeBytes': free};

  @override
  Future<int> startDownload({
    required String url,
    required String fileName,
    required String title,
    required int size,
    required String sha256,
  }) async {
    download = {
      'id': 1,
      'fileName': fileName,
      'status': DmStatus.running,
      'reason': 0,
      'downloaded': 10,
      'total': size,
    };
    return 1;
  }

  @override
  Future<void> removeDownload(int id) async => download = null;

  @override
  Future<void> deleteFile(String path) async {
    final name = path.split('/').last;
    files.remove(name);
    log.add('delete $name');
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
  }) async {
    final name = path.split('/').last;
    log.add('load $name $backend');
    loads[name] = (
      maxTokens: maxTokens,
      contextSize: contextSize,
      drafts: drafts,
    );
    if (broken.contains(name)) {
      throw PlatformException(code: 'engine', message: 'No memory');
    }
    if (name == _new.fileName) await held?.future;
    return {
      'contextSize': contextSize,
      'loadMs': 1.0,
      'peakRssMb': 1.0,
      'peakOwnedMb': 1.0,
      'cacheWrittenMb': 0.0,
    };
  }

  @override
  Future<void> unload() async {}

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
  }) async {
    _sink.add({
      'type': 'token',
      'requestId': requestId,
      'text': copyCodes.join('\n'),
    });
    return {
      'toolCalls': const <Object?>[],
      'unreadableCalls': const <Object?>[],
      'cancelled': false,
      'promptTokens': 500,
      'prefillMs': 1.0,
      'decodeTokens': 128,
      'decodeMs': 1.0,
      'peakRssMb': 1.0,
    };
  }
}

/// One run of the app on [phone].
class _App {
  _App._(this.phone, this.settings, this.models, this.assistant, this.change);

  static Future<_App> open(_Phone phone) async {
    final settings = SettingsStore(phone.vault);
    await settings.load();
    final engine = EngineService(phone);
    final models = ModelManager(phone, runsLlama: true);
    final assistant = Assistant(
      engine: engine,
      models: models,
      settings: settings,
    );
    final app = _App._(
      phone,
      settings,
      models,
      assistant,
      ModelSwitch(models: models, assistant: assistant, settings: settings),
    );
    await app.settle();
    return app;
  }

  final _Phone phone;
  final SettingsStore settings;
  final ModelManager models;
  final Assistant assistant;
  final ModelSwitch change;

  Future<void> settle() async {
    // The files can be read before the phone's GPU is known.
    await models.refresh();
    await models.loadDevice();
    await Future<void>.delayed(const Duration(milliseconds: 60));
  }

  void close() {
    change.dispose();
    assistant.dispose();
    models.dispose();
  }
}

void main() {
  // Flutter reports what a listener throws and goes on.
  final reported = <Object>[];
  final report = FlutterError.onError;
  setUp(() {
    reported.clear();
    FlutterError.onError = (details) => reported.add(details.exception);
  });
  tearDown(() {
    FlutterError.onError = report;
    expect(reported, isEmpty);
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  test('the new file never shares the start of its name with the old one, '
      'whose cache is deleted by it', () {
    final stem = _old.fileName.replaceAll('.litertlm', '');
    expect(_new.fileName, isNot(startsWith(stem)));
  });

  test('a file that loses digits at reduced precision is never offered '
      'it', () {
    expect(_old.backends.map((b) => b.id), ['gpu_fp32', 'cpu']);
  });

  group('the GPU file loads the way its speed and memory were measured', () {
    Future<({int? maxTokens, int contextSize, bool drafts})> loaded() async {
      final phone = _Phone()
        ..files.clear()
        ..files[_new.fileName] = _new.sizeBytes;
      final app = await _App.open(phone);
      addTearDown(app.close);
      await app.settle();
      return phone.loads[_new.fileName]!;
    }

    test('it drafts, though the file does not say that it can', () async {
      expect((await loaded()).drafts, isTrue);
    });

    test('with 4,096 tokens, not the 8,192 the file names', () async {
      final load = await loaded();
      expect(load.maxTokens, 4096);
      expect(load.contextSize, 4096);
    });
  });

  test('nothing is downloaded until the user agrees', () async {
    final phone = _Phone();
    final app = await _App.open(phone);
    addTearDown(app.close);
    expect(app.change.stage, isA<SwitchOffered>());
    expect(app.change.unseen, isTrue);
    expect(phone.download, isNull);
    await app.change.markSeen();
    expect(app.change.unseen, isFalse);
    expect(app.change.stage, isA<SwitchOffered>());
    expect(app.assistant.activeModel!.id, _old.id);
  });

  test('the app starts with only the new file', () async {
    final phone = _Phone()
      ..files.clear()
      ..files[_new.fileName] = _new.sizeBytes;
    final app = await _App.open(phone);
    addTearDown(app.close);
    expect(app.change.stage, isNull);
    expect(phone.files.keys, [_new.fileName]);
  });

  test('the space it needs counts what the engine keeps beside it', () async {
    final phone = _Phone()..free = _new.sizeBytes;
    final app = await _App.open(phone);
    addTearDown(app.close);
    final offer = app.change.stage! as SwitchOffered;
    expect(offer.neededBytes, _new.sizeBytes + _new.cacheBytes);
    expect(offer.missingBytes, _new.cacheBytes);
  });

  test('the old file answers until the new one has passed its checks, and '
      'is then deleted', () async {
    final phone = _Phone();
    final app = await _App.open(phone);
    addTearDown(app.close);
    await app.change.start();
    await app.settle();
    expect(app.change.stage, isA<SwitchDownloading>());
    expect(app.assistant.activeModel!.id, _old.id);

    phone.held = Completer();
    phone.downloaded();
    await app.settle();
    expect(app.change.stage, isA<SwitchChecking>());
    expect(app.assistant.activeModel!.id, _old.id);
    expect(phone.files, contains(_old.fileName));

    phone.log.clear();
    phone.held!.complete();
    await app.settle();
    await app.settle();
    expect(app.assistant.activeModel!.id, _new.id);
    expect(phone.files.keys, [_new.fileName]);
    expect(phone.log, contains('delete ${_old.fileName}'));
    // It is in use before the engine loads again, so the old is not loaded.
    expect(
      phone.log.where((l) => l.startsWith('load ${_old.fileName}')),
      isEmpty,
    );
    expect(app.settings.switchingTo, isNull);
    expect(app.change.stage, isNull);
  });

  test('a change interrupted by the app closing goes on at its next '
      'start', () async {
    final phone = _Phone();
    final first = await _App.open(phone);
    await first.change.start();
    await first.settle();
    first.close();
    phone.downloaded();

    final app = await _App.open(phone);
    addTearDown(app.close);
    await app.settle();
    expect(app.assistant.activeModel!.id, _new.id);
    expect(phone.files.keys, [_new.fileName]);
  });

  test('a reply in progress is not interrupted by the checks', () async {
    final phone = _Phone();
    final app = await _App.open(phone);
    addTearDown(app.close);
    await app.change.start();
    final hold = app.assistant.engine.holdReply(onStop: () {});
    phone
      ..log.clear()
      ..downloaded();
    await app.settle();
    expect(phone.log, isEmpty);
    hold.end();
    await app.settle();
    await app.settle();
    expect(app.assistant.activeModel!.id, _new.id);
  });

  test('where the GPU file writes nonsense, the other file is offered from '
      'the start', () async {
    final phone = _Phone()..gpu = 'PowerVR D-Series DXT-48-1536';
    final app = await _App.open(phone);
    addTearDown(app.close);
    expect(app.change.to!.id, _other.id);
    await app.change.start();
    phone.downloaded();
    await app.settle();
    await app.settle();
    expect(phone.files.keys, [_other.fileName]);
    expect(app.change.stage, isNull);
  });

  test('a new file that fails its check is deleted, the old one stays and '
      'the other file is offered', () async {
    final phone = _Phone()..broken = {_new.fileName};
    final app = await _App.open(phone);
    addTearDown(app.close);
    await app.change.start();
    phone.downloaded();
    await app.settle();
    await app.settle();
    expect(phone.files.keys, [_old.fileName]);
    expect(app.assistant.activeModel!.id, _old.id);
    expect(app.change.to!.id, _other.id);
    expect(app.change.stage, isA<SwitchOffered>());
    expect(phone.download, isNull);
  });

  test('a first download that fails its check is replaced by the other '
      'file, once the user agrees', () async {
    final phone = _Phone()
      ..broken = {_new.fileName}
      ..files.clear()
      ..files[_new.fileName] = _new.sizeBytes;
    final app = await _App.open(phone);
    addTearDown(app.close);
    // It is tuned as soon as it is there.
    await app.settle();
    expect(app.assistant.recommended!.id, _other.id);
    expect(app.change.repairs, isTrue);
    expect(app.change.stage, isA<SwitchOffered>());

    await app.change.start();
    phone.downloaded();
    await app.settle();
    await app.settle();
    expect(phone.files.keys, [_other.fileName]);
    expect(app.assistant.activeModel!.id, _other.id);
    expect(app.change.stage, isNull);
  });

  test('when no new file runs here, both are deleted and the old one '
      'stays', () async {
    final phone = _Phone()..broken = {_new.fileName, _other.fileName};
    final app = await _App.open(phone);
    addTearDown(app.close);
    for (var i = 0; i < 2; i++) {
      await app.change.start();
      phone.downloaded();
      await app.settle();
      await app.settle();
    }
    expect(phone.files.keys, [_old.fileName]);
    expect(app.assistant.activeModel!.id, _old.id);
    expect(
      app.change.stage,
      isA<SwitchImpossible>().having((s) => s.reason, 'reason', 'No memory'),
    );
  });

  test('cancelling the download keeps the old file and the offer', () async {
    final phone = _Phone();
    final app = await _App.open(phone);
    addTearDown(app.close);
    await app.change.start();
    await app.change.cancel();
    await app.settle();
    expect(app.change.stage, isA<SwitchOffered>());
    expect(app.settings.switchingTo, isNull);
  });
}
