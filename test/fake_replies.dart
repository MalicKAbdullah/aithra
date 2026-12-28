import 'package:aithra/src/platform/native.dart';

/// The visibility and reply-hold channel calls of a fake [NativeBridge]:
/// the app starts on screen, and every begun and ended hold is recorded.
mixin FakeReplies on NativeBridge {
  /// A Pixel 8's memory and GPU.
  @override
  Future<Map<String, Object?>> deviceInfo() async => {
    'totalRamMb': 7680,
    'availRamMb': 3500,
    'gpu': 'Mali-G715',
  };

  final List<int> begun = [];

  /// Ended holds as (id, chat, ready title).
  final List<(int, String?, String?)> ended = [];

  @override
  Future<bool> appVisible() async => true;

  @override
  Future<bool> appReplying() async => false;

  @override
  Future<void> replyBegin(int id) async => begun.add(id);

  @override
  Future<void> replyEnd(int id, {String? convId, String? readyTitle}) async =>
      ended.add((id, convId, readyTitle));
}
