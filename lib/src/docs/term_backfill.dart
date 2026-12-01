import '../platform/native.dart';

/// Adds documents stored before the exact-term index existed to it, one
/// document at a time, yielding between steps so the app stays usable. It
/// resumes where it stopped (native code remembers which documents are in).
Future<int> backfillPassageTerms(NativeBridge native) async {
  var done = 0;
  while (await native.backfillPassageTerms() > 0) {
    done++;
    await Future<void>.delayed(Duration.zero);
  }
  return done;
}
