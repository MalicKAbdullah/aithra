// Aithra's services as main.dart wires them, over the host's channel. The one
// file of the eval that differs between releases (see checkout.sh).
import 'package:aithra/src/assistant.dart';
import 'package:aithra/src/chat/chat_session.dart';
import 'package:aithra/src/chat/chat_sessions.dart';
import 'package:aithra/src/chat/chat_store.dart';
import 'package:aithra/src/chat/reply_queue.dart';
import 'package:aithra/src/data/settings_store.dart';
import 'package:aithra/src/data/vault.dart';
import 'package:aithra/src/engine/engine_service.dart';
import 'package:aithra/src/memory/memory_keeper.dart';
import 'package:aithra/src/memory/memory_store.dart';
import 'package:aithra/src/memory/recall_index.dart';
import 'package:aithra/src/models/catalog.dart';
import 'package:aithra/src/models/model_manager.dart';
import 'package:aithra/src/platform/native.dart';
import 'package:aithra/src/tools/tool_kit.dart';
import 'package:aithra/src/tools/tool_run.dart';

/// The chats of an app started on [vault], with its [EngineService] to wait
/// for work after a reply.
Future<(ChatSessions, EngineService)> startApp(
  NativeBridge native,
  Vault vault,
) async {
  // Every reading moves on a little: photo and chat ids are made of the time.
  var readings = 0;
  DateTime clock() => DateTime(2026, 12, 8, 9, 0, 0, 0, readings++);
  final settings = SettingsStore(vault);
  await settings.load();
  final engine = EngineService(native);
  final models = ModelManager(native, runsLlama: true);
  await models.refresh();
  final recall = RecallIndex(native: native, engine: engine, models: models);
  final memories = MemoryStore(vault);
  await memories.load();
  final store = ChatStore(native, searchMessages: recall.search);
  final assistant = Assistant(
    engine: engine,
    models: models,
    settings: settings,
    tunes: false,
  );
  final keeper = MemoryKeeper(
    native: native,
    engine: engine,
    memories: memories,
    models: models,
    settings: settings,
  );
  final tools = ToolKit(
    native,
    settings,
    embedder: () => models.pathOf(embeddingModel),
    clock: clock,
  );
  final queue = ReplyQueue();
  // The warm-up of an opened app; stored chats are judged once it is done.
  await assistant.prepare();
  return (
    ChatSessions(
      store: store,
      create: (c) => ChatSession(
        native: native,
        assistant: assistant,
        store: store,
        keeper: keeper,
        recall: recall,
        queue: queue,
        tools: tools,
        conversation: c,
        clock: clock,
      ),
    ),
    engine,
  );
}

/// Taps the cards the user would: one that asks "is it this one?", and one
/// that waits only because its tool ran before. A card with several answers
/// is left: which one is right is not known.
Future<void> answerCards(ChatSession chat) async {
  for (final m in [...chat.messages]) {
    for (final (i, run) in (chat.actions[m.id] ?? const []).indexed) {
      if (run.state != RunState.pending || run.choices.length > 1) continue;
      if (run.choices case [final one]) {
        await chat.chooseAction(m, i, one);
      } else {
        await chat.resolveAction(m, i, run: true);
      }
      await chat.settled;
    }
  }
}
