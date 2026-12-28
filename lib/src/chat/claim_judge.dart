import '../memory/memory_curator.dart';
import '../model_output.dart';
import '../platform/native.dart';

/// Asks the model whether a reply that ran no action says that one was done.
///
/// Only replies stored without a verdict are judged (RunMetrics.claimsAction):
/// they come from a version of Aithra that never told the model whether it
/// could act, and it then often wrote "Alarm set" when nothing was.
abstract final class ClaimJudge {
  static List<EngineTurn> prompt(
    String asked,
    String reply, {
    required int contextTokens,
  }) => [
    EngineTurn(
      'user',
      "Does the assistant's reply say that it did something on the phone, "
          'such as setting an alarm, timer or reminder, calling, texting, '
          'opening an app or switching something on?\n'
          'Answer true only when the reply says that the assistant did it, is '
          'doing it or will do it. Answer false when the reply tells the user '
          'to do it, explains how, refuses, asks, offers, or only writes or '
          'tells something.\n'
          'Reply with JSON only: {"did": true} or {"did": false}\n\n'
          'User:\n"""\n${clipToContext(asked, contextTokens)}\n"""\n\n'
          'Reply:\n"""\n${clipToContext(reply, contextTokens)}\n"""',
    ),
  ];

  /// The verdict in [raw]. An answer that is none counts as a claim: the note
  /// it brings costs less than an alarm that never rings.
  static bool parse(String raw) => jsonObjectIn(raw)?['did'] != false;
}
