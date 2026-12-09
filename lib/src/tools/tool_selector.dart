import 'tool.dart';

/// What the model is given of the tools it may call this turn.
class ToolSelection {
  const ToolSelection(this.offered, this.named, this.tokens);

  /// Tools declared in full.
  final List<Tool> offered;

  /// Tools named in the catalog line, most related first: the model can
  /// call them by name and is told their arguments if it gets them wrong.
  final List<String> named;

  /// What the declarations and the catalog line measure together.
  final int tokens;

  bool get everything => named.isEmpty;
}

/// The line that names tools not declared this turn; empty for none.
String catalogLine(List<String> named) => named.isEmpty
    ? ''
    : 'More tools you can call by name (you will be told their arguments): '
          '${named.join(', ')}.';

/// Picks the declarations for one turn from [ranked] (every allowed tool,
/// most related to the request first) so that they fit [budget] tokens,
/// as [measure] counts a prompt's tool part with the loaded model's
/// tokenizer.
///
/// When everything fits, everything is offered. Otherwise declarations are
/// added in rank order while the measured total fits, by each tool's own
/// cost ([unit]), and the rest are named in the catalog line as far as it
/// fits. No count of tools is fixed: the model's real room decides. Null
/// when not even one name fits.
Future<ToolSelection?> selectTools({
  required List<Tool> ranked,
  required int budget,
  required Future<int> Function(List<Tool> offered, List<String> named) measure,
  required Future<List<int>> Function(List<Tool> tools) unit,
}) async {
  final all = await measure(ranked, const []);
  if (all <= budget) return ToolSelection(ranked, const [], all);

  final names = [for (final t in ranked) t.name];
  final costs = await unit(ranked);
  // The bare frame with every name listed: what offering nothing costs.
  var used = await measure(const [], names);
  final offered = <Tool>[];
  for (final (i, t) in ranked.indexed) {
    if (used + costs[i] > budget) continue;
    offered.add(t);
    used += costs[i];
  }
  List<String> rest() => [
    for (final t in ranked)
      if (!offered.contains(t)) t.name,
  ];

  // The per-tool costs are an estimate of the whole; the whole is
  // measured, and the least related declarations give way until it fits.
  var named = rest();
  var total = await measure(offered, named);
  while (total > budget && offered.isNotEmpty) {
    offered.removeLast();
    named = rest();
    total = await measure(offered, named);
  }
  while (total > budget && named.isNotEmpty) {
    named.removeLast();
    total = await measure(offered, named);
  }
  if (offered.isEmpty && named.isEmpty) return null;
  return ToolSelection(offered, named, total);
}

/// [tools] ordered by [scores] (higher is more related), ties in their
/// given order; [pinned] go first whatever they score.
List<Tool> rankTools(
  List<Tool> tools,
  Map<String, double> scores, {
  Set<String> pinned = const {},
}) {
  final indexed = tools.indexed.toList()
    ..sort((a, b) {
      final pa = pinned.contains(a.$2.name), pb = pinned.contains(b.$2.name);
      if (pa != pb) return pa ? -1 : 1;
      final sa = scores[a.$2.name], sb = scores[b.$2.name];
      if (sa != null && sb != null && sa != sb) return sb.compareTo(sa);
      return a.$1.compareTo(b.$1);
    });
  return [for (final e in indexed) e.$2];
}
