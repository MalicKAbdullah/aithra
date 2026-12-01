import 'package:aithra/src/docs/term_backfill.dart';
import 'package:aithra/src/platform/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _Native extends NativeBridge {
  _Native(this.documents);

  int documents;
  int calls = 0;

  @override
  Future<int> backfillPassageTerms() async {
    calls++;
    return documents > 0
        ? documents-- > 0
              ? 1
              : 0
        : 0;
  }
}

void main() {
  test('documents are added one call at a time until none is left, '
      'yielding between them', () async {
    final native = _Native(3);
    var ticks = 0;
    // Work that is waiting on the event loop gets its turn between steps.
    Future<void>(() async {
      for (var i = 0; i < 3; i++) {
        await Future<void>.delayed(Duration.zero);
        ticks++;
      }
    });
    expect(await backfillPassageTerms(native), 3);
    expect(native.calls, 4);
    expect(ticks, greaterThan(0));
  });

  test('nothing to do is one cheap call', () async {
    final native = _Native(0);
    expect(await backfillPassageTerms(native), 0);
    expect(native.calls, 1);
  });
}
