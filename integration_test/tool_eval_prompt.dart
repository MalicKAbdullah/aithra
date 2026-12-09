// How the eval builds a user turn and treats a call that waits for the
// user's choice, exactly as a chat does (see ChatSession).
import 'package:aithra/src/chat/context_builder.dart';
import 'package:aithra/src/platform/native.dart';
import 'package:aithra/src/tools/tool_run.dart';

/// The user's message as the prompt carries it, with the moment it is
/// sent.
EngineTurn userTurn(String text, DateTime now) =>
    EngineTurn('user', text, const [], nowNote(now));

/// Whether [run] waits for the user to pick between matches.
bool waitsForChoice(ToolRun run) => run.choices.isNotEmpty;
