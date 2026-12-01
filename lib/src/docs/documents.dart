import 'dart:math';

import '../chat/prompts.dart';
import '../platform/native.dart';

/// A document stored in the chat database (DocumentStore.kt): picked or
/// shared, then sent with a message.
class DocInfo {
  const DocInfo({
    required this.id,
    required this.name,
    required this.mime,
    required this.pages,
    required this.paged,
    required this.chars,
    this.convId,
    this.msgId,
    this.summary,
    this.summaryParts,
    this.unreadPages = 0,
    this.unreadablePages = 0,
  });

  factory DocInfo.fromMap(Map<String, Object?> m) => DocInfo(
    id: m['id']! as String,
    convId: m['convId'] as String?,
    msgId: m['msgId'] as int?,
    name: m['name']! as String,
    mime: m['mime']! as String,
    pages: m['pages']! as int,
    paged: m['paged']! as bool,
    chars: m['chars']! as int,
    summary: m['summary'] as String?,
    summaryParts: m['summaryParts'] as String?,
    unreadPages: m['unreadPages']! as int,
    unreadablePages: m['unreadablePages']! as int,
  );

  final String id;
  final String? convId;

  /// The message that sent it; null while it waits in the composer.
  final int? msgId;
  final String name;
  final String mime;
  final int pages;

  /// Whether [pages] are real pages (PDF); text and Word files are one.
  final bool paged;
  final int chars;
  final String? summary;

  /// A summary in progress (see DocSummarizer), kept so it can resume.
  final String? summaryParts;

  /// Scanned pages the vision model has yet to read.
  final int unreadPages;

  /// Scanned pages beyond what Aithra reads, or with nothing to read.
  final int unreadablePages;

  /// This document once sent in [convId] with message [msgId].
  DocInfo sentIn(String convId, int msgId) => DocInfo(
    id: id,
    convId: convId,
    msgId: msgId,
    name: name,
    mime: mime,
    pages: pages,
    paged: paged,
    chars: chars,
    summary: summary,
    summaryParts: summaryParts,
    unreadPages: unreadPages,
    unreadablePages: unreadablePages,
  );

  String get kind => switch (mime) {
    'application/pdf' => 'PDF',
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document' =>
      'Word',
    _ => 'Text',
  };

  /// "PDF · 12 pages", "Word · 3,400 characters".
  String get detail => paged
      ? '$kind · $pages ${pages == 1 ? 'page' : 'pages'}'
      : '$kind · ${_thousands(chars)} characters';
}

String _thousands(int n) =>
    n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');

/// A passage of a document, as retrieved for a prompt or cited under a
/// reply.
class Passage {
  const Passage({
    required this.docId,
    required this.ord,
    required this.page,
    required this.text,
  });

  factory Passage.fromMap(Map<String, Object?> m) => Passage(
    docId: m['docId']! as String,
    ord: m['ord']! as int,
    page: m['page']! as int,
    text: m['text']! as String,
  );

  final String docId;
  final int ord;

  /// 1-based PDF page; 0 for documents without pages.
  final int page;
  final String text;
}

/// One entry of the "Sources" row under a reply.
class Source {
  const Source({
    required this.docId,
    required this.ord,
    required this.page,
    required this.name,
  });

  factory Source.fromMap(Map<String, Object?> m) => Source(
    docId: m['docId']! as String,
    ord: m['ord']! as int,
    page: m['page']! as int,
    name: m['name']! as String,
  );

  final String docId;
  final int ord;
  final int page;
  final String name;

  /// "p.3", or the passage number for a document without pages.
  String get label => page > 0 ? 'p.$page' : 'part ${ord + 1}';
}

/// The name each of [docs] goes by in source tags: its own, or, when two
/// share a name, the name with its position among them ("scan.pdf (2)"), so
/// a tag never points at the wrong document.
Map<String, String> tagNames(List<DocInfo> docs) {
  final seen = <String, int>{};
  final total = <String, int>{};
  for (final d in docs) {
    total[d.name] = (total[d.name] ?? 0) + 1;
  }
  return {
    for (final d in docs)
      d.id: total[d.name]! == 1
          ? d.name
          : '${d.name} (${seen[d.name] = (seen[d.name] ?? 0) + 1})',
  };
}

/// The heading a passage carries in the prompt: "[report.pdf · p.3]".
String passageHeader(String name, int page) =>
    page > 0 ? '[$name · p.$page]' : '[$name]';

/// Where a source tag in a reply points: a page of a document, or (page 0)
/// a document without pages.
class DocTag {
  const DocTag(this.docId, this.page);

  final String docId;
  final int page;
}

/// What the newest user message carries from the chat's documents.
class DocumentContext {
  const DocumentContext({
    required this.text,
    required this.tokens,
    required this.tags,
    required this.cited,
    required this.whole,
    required this.searched,
  });

  /// The block the newest turn carries as its context.
  final String text;
  final int tokens;

  /// Every source tag the block contains, by its text ("[lease.pdf · p.2]"),
  /// so the tags a reply cites can be found in it exactly.
  final Map<String, DocTag> tags;

  /// The passages given when they were chosen by search; empty when
  /// [whole].
  final List<Passage> cited;

  /// Every page fit, so the model read the documents in full.
  final bool whole;

  /// Passages were chosen by search; false when they are the opening
  /// passages because the embedding model is not on the phone and the
  /// question has no words to match.
  final bool searched;

  /// The tags in [reply], in the order they first appear. Tags are matched
  /// as the exact text the block gave the model.
  List<DocTag> citedIn(String reply) {
    final found = <(int, DocTag)>[];
    for (final e in tags.entries) {
      final at = reply.indexOf(e.key);
      if (at >= 0) found.add((at, e.value));
    }
    found.sort((a, b) => a.$1.compareTo(b.$1));
    return [for (final f in found) f.$2];
  }
}

/// The share of the context documents may take in one turn, beside the
/// system message (see systemBudget) and the reply.
int documentBudget(int contextTokens) => (contextTokens * 0.35).floor();

String documentBlock(
  List<({String header, String text})> parts, {
  bool compare = false,
}) {
  final b = StringBuffer(documentsIntro);
  if (compare) b.write('\n$compareIntro');
  b.writeln();
  for (final p in parts) {
    b
      ..writeln()
      ..writeln(p.header)
      ..writeln(p.text.trim());
  }
  return b.toString().trimRight();
}

/// Passages measured per round trip while filling a budget.
const int _costBatch = 16;

/// Chooses what of [docs] goes into the prompt for [question] within
/// [budget] tokens: every page when they all fit, otherwise the passages
/// that best answer the question (by meaning with the embedding model at
/// [embedderPath], and by the question's exact words), best first until the
/// budget is spent. With [compare], each document gets its turn in
/// rotation, so none is crowded out. [costs] measures several texts at
/// once.
Future<DocumentContext?> readDocuments({
  required NativeBridge native,
  required List<DocInfo> docs,
  required String question,
  required int budget,
  required String? embedderPath,
  required Future<List<int>> Function(List<String> texts) costs,
  bool compare = false,
}) async {
  if (docs.isEmpty || budget <= 0) return null;
  final names = tagNames(docs);
  final tagsOf = <String, DocTag>{};
  final pages = <({String header, String text})>[];
  for (final d in docs) {
    for (final p in await native.documentPages(d.id)) {
      final page = d.paged ? p['page']! as int : 0;
      final header = passageHeader(names[d.id]!, page);
      tagsOf[header] = DocTag(d.id, page);
      pages.add((header: header, text: p['text']! as String));
    }
  }
  if (pages.isEmpty) return null;
  final whole = documentBlock(pages, compare: compare);
  final wholeCost = (await costs([whole])).single;
  if (wholeCost <= budget) {
    return DocumentContext(
      text: whole,
      tokens: wholeCost,
      tags: tagsOf,
      cited: const [],
      whole: true,
      searched: false,
    );
  }
  final ids = [for (final d in docs) d.id];
  final searchable = question.trim().isNotEmpty;
  final found = searchable
      ? [
          for (final r in await native.searchDocuments(
            embedderPath,
            ids,
            question,
            perDocument: compare && docs.length > 1,
          ))
            Passage.fromMap(r),
        ]
      : <Passage>[];
  final searched = found.isNotEmpty;
  final candidates = searched
      ? (compare && docs.length > 1 ? _rotate(found, ids) : found)
      : [for (final r in await native.passagesInOrder(ids)) Passage.fromMap(r)];
  ({String header, String text}) part(Passage p) =>
      (header: passageHeader(names[p.docId]!, p.page), text: p.text);
  final header = (await costs([
    documentBlock(const [], compare: compare),
  ])).single;
  // Passages are taken best first by their real token cost until the budget
  // is spent: measured a few at a time, and no more once a batch adds none.
  final chosen = <Passage>[];
  var used = header;
  for (var at = 0; at < candidates.length; at += _costBatch) {
    final slice = candidates.sublist(
      at,
      min(at + _costBatch, candidates.length),
    );
    final each = await costs([
      for (final p in slice) documentBlock([part(p)], compare: compare),
    ]);
    var added = false;
    for (var i = 0; i < slice.length; i++) {
      // Each passage's own cost includes the block's heading once more.
      final cost = each[i] - header;
      if (used + cost > budget) continue;
      chosen.add(slice[i]);
      used += cost;
      added = true;
    }
    if (!added) break;
  }
  if (chosen.isEmpty) return null;
  final order = [for (final d in docs) d.id];
  chosen.sort(
    (a, b) => a.docId != b.docId
        ? order.indexOf(a.docId).compareTo(order.indexOf(b.docId))
        : a.ord.compareTo(b.ord),
  );
  final text = documentBlock([
    for (final p in chosen) part(p),
  ], compare: compare);
  return DocumentContext(
    text: text,
    tokens: (await costs([text])).single,
    tags: {
      for (final p in chosen)
        passageHeader(names[p.docId]!, p.page): DocTag(p.docId, p.page),
    },
    cited: chosen,
    whole: false,
    searched: searched,
  );
}

/// [passages] (best first within each document) interleaved by document, so
/// a budget spent from the front spends it evenly.
List<Passage> _rotate(List<Passage> passages, List<String> docOrder) {
  final byDoc = [
    for (final id in docOrder) passages.where((p) => p.docId == id).toList(),
  ];
  final out = <Passage>[];
  for (var i = 0; byDoc.any((l) => i < l.length); i++) {
    for (final l in byDoc) {
      if (i < l.length) out.add(l[i]);
    }
  }
  return out;
}

/// The instruction that has the vision model read a scanned page.
const String readPagePrompt =
    'Write out all the text on this page exactly as it appears, in reading '
    'order, keeping headings and lists. Reply with only the text, or with '
    'nothing if the page has no text.';
