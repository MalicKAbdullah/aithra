import 'dart:async';

import 'package:core_lock/core_lock.dart';
import 'package:core_star/core_star.dart';
import 'package:core_theme/core_theme.dart';
import 'package:core_update/core_update.dart';
import 'package:flutter/material.dart';

import 'assistant.dart';
import 'chat/chat_session.dart';
import 'chat/chat_sessions.dart';
import 'chat/chat_store.dart';
import 'chat/reply_queue.dart';
import 'data/settings_store.dart';
import 'docs/doc_preparer.dart';
import 'docs/doc_summarizer.dart';
import 'engine/engine_service.dart';
import 'library/library_indexer.dart';
import 'memory/memory_keeper.dart';
import 'memory/memory_store.dart';
import 'memory/recall_index.dart';
import 'models/catalog.dart';
import 'models/model_manager.dart';
import 'models/model_switch.dart';
import 'platform/native.dart';
import 'tools/tool_kit.dart';
import 'updates.dart';
import 'share/inbox.dart';
import 'quick_actions.dart';
import 'voice/read_aloud.dart';
import 'voice/speech_service.dart';
import 'voice/tts_service.dart';

/// Where the app lock keeps its state; the app and the Ask sheet share it.
const String lockKey = 'aithra_app_lock_enabled';

/// Everything the screens use, created once in main().
class Services {
  Services({
    required this.native,
    required this.engine,
    required this.models,
    required this.settings,
    required this.memories,
    required this.recall,
    required this.chats,
    required this.assistant,
    required this.keeper,
    required this.lock,
    required this.appearance,
    required this.speech,
    required this.tts,
  });

  final NativeBridge native;
  final EngineService engine;
  final ModelManager models;
  final SettingsStore settings;
  final MemoryStore memories;
  final RecallIndex recall;
  final ChatStore chats;
  final Assistant assistant;
  final MemoryKeeper keeper;
  final LockController lock;
  final AppearanceController appearance;
  final SpeechService speech;
  final TtsService tts;

  final navigatorKey = GlobalKey<NavigatorState>();
  final messengerKey = GlobalKey<ScaffoldMessengerState>();

  late final DocSummarizer summarizer = DocSummarizer(
    native: native,
    assistant: assistant,
    onPosted: (convId) {
      unawaited(chats.upsert(convId));
      sessions.reloadShown(convId);
    },
  );

  /// Reads and indexes documents as soon as they are attached.
  late final DocPreparer preparer = DocPreparer(
    native: native,
    assistant: assistant,
  );

  /// Keeps the library folders' index current.
  late final LibraryIndexer library = LibraryIndexer(
    native: native,
    assistant: assistant,
    preparer: preparer,
  );

  late final Inbox inbox = Inbox(
    native: native,
    sessions: sessions,
    store: chats,
    navigator: navigatorKey,
    messenger: messengerKey,
  );

  /// The tools the model can call, from the providers the user enabled.
  late final ToolKit tools = ToolKit(
    native,
    settings,
    embedder: () => models.pathOf(embeddingModel),
  );

  /// The change to a newer file of the model on the phone.
  late final ModelSwitch modelSwitch = ModelSwitch(
    models: models,
    assistant: assistant,
    settings: settings,
  );

  /// The newer release of Aithra on GitHub, if there is one.
  late final UpdateWatcher updates = UpdateWatcher(
    service: GithubUpdateService(owner: 'MalicKAbdullah', repo: 'aithra'),
    settings: settings,
  );

  /// The quiet request for a GitHub star.
  late final StarPrompt star = StarPrompt(
    const StarProject(
      appName: 'Aithra',
      owner: 'MalicKAbdullah',
      repo: 'aithra',
    ),
  );

  /// Launcher shortcuts and the Quick Settings tile.
  late final QuickActions quickActions = QuickActions(native);

  /// Reading replies aloud, for every screen that does.
  late final ReadAloud readAloud = ReadAloud(
    tts: tts,
    native: native,
    settings: settings,
  );

  /// The chat on screen and every chat still replying; one reply runs on
  /// the engine at a time.
  late final ChatSessions sessions = () {
    final queue = ReplyQueue();
    return ChatSessions(
      store: chats,
      create: (conversation) => ChatSession(
        native: native,
        assistant: assistant,
        store: chats,
        keeper: keeper,
        recall: recall,
        queue: queue,
        tools: tools,
        conversation: conversation,
      ),
    );
  }();
}

class ServicesScope extends InheritedWidget {
  const ServicesScope({
    required this.services,
    required super.child,
    super.key,
  });

  final Services services;

  static Services of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ServicesScope>()!.services;

  @override
  bool updateShouldNotify(ServicesScope oldWidget) => false;
}

extension ServicesX on BuildContext {
  Services get services => ServicesScope.of(this);
}
