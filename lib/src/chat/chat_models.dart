import 'dart:convert';

import '../engine/run_metrics.dart';
import 'markdown.dart';

class ConversationInfo {
  const ConversationInfo({
    required this.id,
    required this.title,
    required this.created,
    required this.updated,
    required this.pinned,
    required this.summary,
    required this.summarizedUpto,
    required this.draft,
    required this.scroll,
    required this.messageCount,
    required this.preview,
    required this.previewFromUser,
    required this.private,
    required this.direct,
    required this.searchLibrary,
  });

  factory ConversationInfo.fromMap(Map<String, Object?> m) => ConversationInfo(
    id: m['id']! as String,
    title: m['title']! as String,
    created: DateTime.fromMillisecondsSinceEpoch(m['created']! as int),
    updated: DateTime.fromMillisecondsSinceEpoch(m['updated']! as int),
    pinned: m['pinned']! as bool,
    summary: m['summary'] as String?,
    summarizedUpto: m['summarizedUpto']! as int,
    draft: m['draft'] as String?,
    scroll: (m['scroll']! as num).toDouble(),
    messageCount: m['messageCount']! as int,
    preview: switch (m['preview'] as String?) {
      final p? => plainPreview(p),
      null => null,
    },
    previewFromUser: m['previewRole'] == 'user',
    private: m['private']! as bool,
    direct: m['direct']! as bool,
    searchLibrary: m['searchLibrary']! as bool,
  );

  final String id;
  final String title;
  final DateTime created;
  final DateTime updated;
  final bool pinned;

  /// Summary of messages with seq < [summarizedUpto], replacing them in the
  /// prompt once the conversation outgrows the model's context.
  final String? summary;
  final int summarizedUpto;
  final String? draft;

  /// Scroll offset to restore when the chat is reopened.
  final double scroll;
  final int messageCount;

  /// The latest message as one line of plain text; null for an empty chat.
  final String? preview;
  final bool previewFromUser;

  /// A private chat: no long-term memory is read into it or learned from
  /// it, nothing is recalled into it, and it is never recalled elsewhere.
  final bool private;

  /// Direct mode: frank answers without the cautious defaults (see
  /// [PromptTier] texts in prompts.dart).
  final bool direct;

  /// Replies also search the user's library folders.
  final bool searchLibrary;

  ConversationInfo copyWith({
    String? title,
    bool? pinned,
    DateTime? updated,
    bool? private,
    bool? direct,
    bool? searchLibrary,
  }) => ConversationInfo(
    id: id,
    title: title ?? this.title,
    created: created,
    updated: updated ?? this.updated,
    pinned: pinned ?? this.pinned,
    summary: summary,
    summarizedUpto: summarizedUpto,
    draft: draft,
    scroll: scroll,
    messageCount: messageCount,
    preview: preview,
    previewFromUser: previewFromUser,
    private: private ?? this.private,
    direct: direct ?? this.direct,
    searchLibrary: searchLibrary ?? this.searchLibrary,
  );
}

enum Role {
  user,
  model;

  static Role parse(String s) => s == 'user' ? user : model;
}

class ChatMessage {
  ChatMessage({
    required this.id,
    required this.seq,
    required this.role,
    required this.content,
    required this.imageIds,
    required this.created,
    this.stats,
    this.tokens,
    this.tokensModel,
    this.version = 0,
    this.versionCount = 1,
  });

  factory ChatMessage.fromMap(Map<String, Object?> m) => ChatMessage(
    id: m['id']! as int,
    seq: m['seq']! as int,
    role: Role.parse(m['role']! as String),
    content: m['content']! as String,
    imageIds: [for (final i in m['images']! as List) i as String],
    created: DateTime.fromMillisecondsSinceEpoch(m['created']! as int),
    stats: m['stats'] == null
        ? null
        : RunMetrics.fromMap(
            Map<String, Object?>.from(jsonDecode(m['stats']! as String) as Map),
          ),
    tokens: m['tokens'] as int?,
    tokensModel: m['tokensModel'] as String?,
    version: m['version']! as int,
    versionCount: m['versionCount']! as int,
  );

  ChatMessage withStats(RunMetrics stats) => ChatMessage(
    id: id,
    seq: seq,
    role: role,
    content: content,
    imageIds: imageIds,
    created: created,
    stats: stats,
    tokens: tokens,
    tokensModel: tokensModel,
    version: version,
    versionCount: versionCount,
  );

  final int id;
  final int seq;
  final Role role;
  final String content;
  final List<String> imageIds;
  final DateTime created;
  final RunMetrics? stats;

  /// Exact prompt tokens of this message under [tokensModel]'s tokenizer,
  /// cached in the database; null until counted.
  final int? tokens;
  final String? tokensModel;

  /// Which of this reply's regenerated versions it is, by [MessageVersion.ord].
  final int version;

  /// How many versions the reply has, this one included; more than one
  /// after a regenerate (see ChatSession.messageVersions).
  final int versionCount;
}

/// One version of a regenerated reply.
class MessageVersion {
  const MessageVersion({
    required this.ord,
    required this.content,
    required this.stats,
    required this.created,
    required this.current,
  });

  factory MessageVersion.fromMap(Map<String, Object?> m) => MessageVersion(
    ord: m['ord']! as int,
    content: m['content']! as String,
    stats: m['stats'] == null
        ? null
        : RunMetrics.fromMap(
            Map<String, Object?>.from(jsonDecode(m['stats']! as String) as Map),
          ),
    created: DateTime.fromMillisecondsSinceEpoch(m['created']! as int),
    current: m['current']! as bool,
  );

  /// Its place in the order the versions were written, from 0.
  final int ord;
  final String content;
  final RunMetrics? stats;
  final DateTime created;

  /// Whether this is the version the chat shows.
  final bool current;
}

/// Title for a new chat: the first line of its first message, shortened.
String titleFrom(String text) {
  final line = text.trim().split('\n').first.trim();
  if (line.isEmpty) return 'Image';
  return line.length <= 48 ? line : '${line.substring(0, 47).trimRight()}…';
}

/// Where a chat sits in the drawer: pinned chats on top, then by when it
/// was last active.
enum ChatGroup {
  pinned('Pinned'),
  today('Today'),
  yesterday('Yesterday'),
  week('Previous 7 days'),
  older('Older');

  const ChatGroup(this.label);
  final String label;

  static ChatGroup of(ConversationInfo c, DateTime now) {
    if (c.pinned) return pinned;
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(c.updated.year, c.updated.month, c.updated.day);
    final days = today.difference(day).inDays;
    if (days <= 0) return ChatGroup.today;
    if (days == 1) return yesterday;
    if (days <= 7) return week;
    return older;
  }
}

const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// A short date for the chat list: "14:05" today, "Yesterday", the weekday
/// within the last week, "4 Nov" this year, "4 Nov 2025" before that.
String friendlyDate(DateTime t, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(t.year, t.month, t.day);
  final days = today.difference(day).inDays;
  if (days <= 0) {
    return '${t.hour.toString().padLeft(2, '0')}:'
        '${t.minute.toString().padLeft(2, '0')}';
  }
  if (days == 1) return 'Yesterday';
  if (days < 7) return _weekdays[t.weekday - 1];
  final date = '${t.day} ${_months[t.month - 1]}';
  return t.year == now.year ? date : '$date ${t.year}';
}
