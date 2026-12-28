import 'dart:async';

import 'package:aithra/src/chat/chat_titler.dart';
import 'package:aithra/src/engine/engine_service.dart';
import 'package:aithra/src/models/catalog.dart';
import 'package:aithra/src/platform/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_replies.dart';

/// An engine whose generations stream [reply] and finish when [finish] is
/// called; cancelling the running request ends it, as the native engine
/// does.
class FakeEngine extends NativeBridge with FakeReplies {
  FakeEngine._(this._events)
    : super(channel: const MethodChannel('fake'), events: _events.stream);
  factory FakeEngine() => FakeEngine._(StreamController.broadcast());

  final StreamController<Object?> _events;
  String reply = '';
  int cancels = 0;
  final List<int> started = [];
  final List<double> temperatures = [];
  Completer<Map<String, Object?>>? _running;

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
    if (away) throw PlatformException(code: 'away');
    loads++;
    return {
      'contextSize': 4096,
      'loadMs': 1.0,
      'peakRssMb': 1.0,
      'peakOwnedMb': 1.0,
      'cacheWrittenMb': 0.0,
    };
  }

  int loads = 0;

  /// Whether native code knows that the user has left.
  bool away = false;

  /// Native code frees the model.
  void freed() => _events.add({'type': 'engine', 'kind': 'unloaded'});

  @override
  Future<({List<int>? counts, int? overhead})> countTokens(
    List<EngineTurn> turns,
  ) async => (counts: const <int>[], overhead: 0);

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
  }) {
    started.add(requestId);
    temperatures.add(temperature);
    _events.add({'type': 'token', 'requestId': requestId, 'text': reply});
    return (_running = Completer()).future;
  }

  void finish({bool cancelled = false}) => _running?.complete({
    'toolCalls': const <Object?>[],
    'unreadableCalls': const <Object?>[],
    'cancelled': cancelled,
    'stopped': false,
  });

  @override
  Future<void> unload() async {}

  final List<int> cancelledIds = [];

  void setVisible(bool visible) =>
      _events.add({'type': 'visibility', 'visible': visible});

  void setReplyingAnywhere(bool replying) =>
      _events.add({'type': 'replying', 'replying': replying});

  void stopFromNotification() => _events.add({'type': 'reply', 'kind': 'stop'});

  @override
  Future<void> cancel(int requestId) async {
    cancels++;
    cancelledIds.add(requestId);
    // Like EngineHost: only the request named, and only once it is running.
    if (started.isNotEmpty && started.last == requestId) {
      finish(cancelled: true);
    }
  }
}

ModelSpec get _spec => catalog.first;
BackendOption get _cpu => BackendOption.byId('cpu');

void main() {
  group('chat titles from model output', () {
    test('accepts a short title and collapses whitespace', () {
      expect(
        ChatTitler.parse('{"title": " Packing  for the Lakes "}'),
        'Packing for the Lakes',
      );
    });

    test('rejects missing, empty or overlong titles', () {
      expect(ChatTitler.parse('Packing for the Lakes'), isNull);
      expect(ChatTitler.parse('{"title": ""}'), isNull);
      expect(
        ChatTitler.parse('{"title": "one two three four five six seven"}'),
        isNull,
      );
    });
  });

  group('background work is deterministic', () {
    test(
      'a background generation is greedy unless it asks otherwise',
      () async {
        final native = FakeEngine();
        final engine = EngineService(native);
        await engine.ensureLoaded(_spec, '/m', _cpu);
        final result = engine.backgroundRun().generate(const [], maxTokens: 8);
        await Future<void>.delayed(Duration.zero);
        native.finish();
        await result;
        // A fresh seed per conversation makes any sampling run to run
        // different; the memory gate and the rewrites must not be.
        expect(native.temperatures, [0.0]);
      },
    );
  });

  group('background generations', () {
    late FakeEngine native;
    late EngineService engine;

    setUp(() async {
      native = FakeEngine()..reply = '{"add": []}';
      engine = EngineService(native);
      await engine.ensureLoaded(_spec, '/m', _cpu);
    });

    test('return the full reply once the engine is free', () async {
      final result = engine.backgroundRun().generate(const [], maxTokens: 8);
      await pumpEventQueue();
      native.finish();
      expect(await result, '{"add": []}');
    });

    test('never load a model themselves, and run once one is loaded', () async {
      await engine.release();
      final loads = native.loads;
      final result = engine.backgroundRun().generate(const [], maxTokens: 8);
      await pumpEventQueue();
      expect(native.started, isEmpty);
      expect(native.loads, loads);
      await engine.ensureLoaded(_spec, '/m', _cpu);
      await pumpEventQueue();
      native.finish();
      expect(await result, '{"add": []}');
    });

    test('what the user left behind runs with the model loaded for their '
        'return', () async {
      final run = engine.backgroundRun();
      native.setVisible(false);
      native.freed();
      await pumpEventQueue();
      final title = run.generate(const [], maxTokens: 8);
      final counts = engine.countTokens(const []);
      await pumpEventQueue();
      expect(native.started, isEmpty);
      native.setVisible(true);
      await pumpEventQueue();
      expect(native.started, isEmpty);
      await engine.ensureLoaded(_spec, '/m', _cpu);
      await pumpEventQueue();
      native.finish();
      expect(await title, '{"add": []}');
      expect((await counts).counts, isEmpty);
    });

    test('nothing is loaded while the user is away', () async {
      native.setVisible(false);
      native.freed();
      await pumpEventQueue();
      final loads = native.loads;
      final load = engine.ensureLoaded(_spec, '/m', _cpu);
      await pumpEventQueue();
      expect(native.loads, loads);
      native.setVisible(true);
      await load;
      expect(native.loads, loads + 1);
    });

    test('a load refused because the user had just left is asked for again '
        'when they return', () async {
      await engine.release();
      native.away = true;
      final load = engine.ensureLoaded(_spec, '/m', _cpu);
      native.setVisible(false);
      await pumpEventQueue();
      expect(engine.status, EngineStatus.idle);
      native
        ..away = false
        ..setVisible(true);
      expect(await load, isNotNull);
    });

    test(
      'a job the user started goes on while they are away, until its Stop',
      () async {
        late final JobHold job;
        job = engine.holdJob(onStop: () => job.end());
        expect(native.jobs, hasLength(1));
        final part = engine.backgroundRun(job: true).generate(const []);
        final other = engine.backgroundRun().generate(const []);
        await pumpEventQueue();
        native.setVisible(false);
        await pumpEventQueue();
        expect(native.cancels, 0);
        native.finish();
        expect(await part, '{"add": []}');
        await pumpEventQueue();
        expect(native.started, hasLength(1), reason: 'housekeeping waits');

        final next = engine.backgroundRun(job: true).generate(const []);
        await pumpEventQueue();
        expect(native.started, hasLength(2));
        native.stopFromNotification();
        await pumpEventQueue();
        expect(native.jobs, isEmpty);
        expect(native.cancels, 1);

        native.setVisible(true);
        await pumpEventQueue();
        native.finish();
        await pumpEventQueue();
        native.finish();
        expect(await other, isNotNull);
        expect(await next, isNotNull);
      },
    );

    test('a running one is cancelled when the user sends', () async {
      final background = engine.backgroundRun().generate(
        const [],
        maxTokens: 8,
      );
      await pumpEventQueue();
      expect(native.started, hasLength(1));
      final reply = engine.generate(const [], maxTokens: 8);
      reply.text.listen((_) {});
      expect(await background, isNull);
      expect(native.cancels, 1);
      await pumpEventQueue();
      expect(native.started, hasLength(2));
      native.finish();
      await reply.done;
    });

    test('a queued one is dropped without running', () async {
      final first = engine.generate(const [], maxTokens: 8);
      first.text.listen((_) {});
      final background = engine.backgroundRun().generate(
        const [],
        maxTokens: 8,
      );
      engine.preemptBackground();
      await pumpEventQueue();
      native.finish();
      await first.done;
      expect(await background, isNull);
      expect(native.started, hasLength(1));
    });

    test('one preemption ends every later step of the run', () async {
      final run = engine.backgroundRun();
      final first = run.generate(const [], maxTokens: 8);
      await pumpEventQueue();
      native.finish();
      expect(await first, isNotNull);
      final reply = engine.generate(const [], maxTokens: 8);
      reply.text.listen((_) {});
      await pumpEventQueue();
      native.finish();
      await reply.done;
      expect(await run.generate(const [], maxTokens: 8), isNull);
      expect(await run.step(() async => 1), isNull);
      expect(native.started, hasLength(2));
    });

    test('leaving the app interrupts a running one, which starts over '
        'once the app is back', () async {
      final result = engine.backgroundRun().generate(const [], maxTokens: 8);
      await pumpEventQueue();
      expect(native.started, hasLength(1));
      native.setVisible(false);
      await pumpEventQueue();
      expect(native.cancelledIds, [native.started.single]);
      expect(native.started, hasLength(1));
      native.setVisible(true);
      await pumpEventQueue();
      expect(native.started, hasLength(2));
      native.finish();
      expect(await result, '{"add": []}');
    });

    test('none runs while a reply is held, and every run begun before the '
        'reply ends', () async {
      final before = engine.backgroundRun();
      final hold = engine.holdReply(onStop: () {});
      var ran = false;
      final during = engine.backgroundRun().step(() async => ran = true);
      final stale = before.step(() async => true);
      await pumpEventQueue();
      expect(ran, isFalse);
      hold.end();
      expect(await during, isTrue);
      expect(await stale, isNull);
      expect(native.begun, hasLength(1));
      expect(native.ended.single.$3, isNull);
    });

    test("the Ask sheet's reply interrupts the app's housekeeping, which "
        'starts over once that reply ends', () async {
      final result = engine.backgroundRun().generate(const [], maxTokens: 8);
      await pumpEventQueue();
      expect(native.started, hasLength(1));
      native.setReplyingAnywhere(true);
      await pumpEventQueue();
      expect(native.cancelledIds, [native.started.single]);
      expect(native.started, hasLength(1));
      native.setReplyingAnywhere(false);
      await pumpEventQueue();
      expect(native.started, hasLength(2));
      native.finish();
      expect(await result, '{"add": []}');
    });

    test("the notification's Stop stops every held reply", () async {
      var stops = 0;
      engine.holdReply(onStop: () => stops++);
      engine.holdReply(onStop: () => stops++);
      native.stopFromNotification();
      await pumpEventQueue();
      expect(stops, 2);
    });
  });
  group('stopping a reply', () {
    late FakeEngine native;
    late EngineService engine;

    setUp(() async {
      native = FakeEngine()..reply = 'hi';
      engine = EngineService(native);
      await engine.ensureLoaded(_spec, '/m', _cpu);
    });

    test('a reply stopped while queued never reaches the engine', () async {
      final first = engine.generate(const [], maxTokens: 8);
      first.text.listen((_) {});
      final second = engine.generate(const [], maxTokens: 8);
      second.text.listen((_) {});
      await pumpEventQueue();
      await second.cancel();
      native.finish();
      await first.done;
      await second.done;
      expect(second.cancelled, isTrue);
      expect(native.started, hasLength(1));
    });

    test('the stop names the request it is for', () async {
      final reply = engine.generate(const [], maxTokens: 8);
      reply.text.listen((_) {});
      await pumpEventQueue();
      await reply.cancel();
      await reply.done;
      expect(native.cancelledIds, [native.started.single]);
      expect(reply.cancelled, isTrue);
    });

    test('a reply that ran to the end is not cancelled', () async {
      final reply = engine.generate(const [], maxTokens: 8);
      reply.text.listen((_) {});
      await pumpEventQueue();
      native.finish();
      await reply.done;
      expect(reply.cancelled, isFalse);
    });
  });
}
