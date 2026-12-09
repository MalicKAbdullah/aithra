import 'tool.dart';

/// What the model is given of the tools it may call this turn.
class ToolSelection {
  const ToolSelection(this.offered, this.named, this.tokens);

  /// Tools declared in full.
  final List<Tool> offered;

  /// Tools named in the catalog line, in the registry's order: the model
  /// can call them by name and is told their arguments if it gets them
  /// wrong.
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

/// Picks the declarations for one turn so that they fit [budget] tokens,
/// as [measure] counts a prompt's tool part with the loaded model's
/// tokenizer.
///
/// What is declared, and the catalog line, sit at the start of the prompt,
/// where the engine keeps what it processed only while that prefix is
/// byte for byte the same. So both are written in [canonical] order (the
/// registry's), never in order of relevance, and the set stays as it was
/// while it can:
///
/// - When everything fits, everything is offered.
/// - Otherwise the tools declared last turn of this conversation ([keep])
///   are declared again when they still fit and hold the tool most related
///   to this request ([ranked] puts it first after the [pinned] ones).
/// - Otherwise the most related tool joins them, and declarations are
///   chosen in the order pinned, most related, last turn's, the rest by
///   rank, while the measured total fits by each tool's own cost
///   ([unit]); last turn's give way only to make room. The rest are named
///   in the catalog line as far as it fits.
///
/// No count of tools is fixed: the model's real room decides. Null when not
/// even one name fits.
Future<ToolSelection?> selectTools({
  required List<Tool> canonical,
  required List<Tool> ranked,
  required int budget,
  required Future<int> Function(List<Tool> offered, List<String> named) measure,
  required Future<List<int>> Function(List<Tool> tools) unit,
  Set<String> keep = const {},
  Set<String> pinned = const {},
}) async {
  final all = await measure(canonical, const []);
  if (all <= budget) return ToolSelection(canonical, const [], all);

  List<Tool> inOrder(Iterable<Tool> tools) {
    final set = tools.toSet();
    return [
      for (final t in canonical)
        if (set.contains(t)) t,
    ];
  }

  List<String> namesOf(Iterable<Tool> tools) => [
    for (final t in inOrder(tools)) t.name,
  ];

  final top = ranked.where((t) => !pinned.contains(t.name)).firstOrNull;
  if (keep.isNotEmpty && top != null && keep.contains(top.name)) {
    final offered = [
      for (final t in canonical)
        if (keep.contains(t.name)) t,
    ];
    final named = namesOf(canonical.where((t) => !keep.contains(t.name)));
    final total = await measure(offered, named);
    if (total <= budget) return ToolSelection(offered, named, total);
  }

  final order = [
    for (final t in ranked)
      if (pinned.contains(t.name)) t,
    ?top,
    for (final t in ranked)
      if (keep.contains(t.name) && t != top && !pinned.contains(t.name)) t,
    for (final t in ranked)
      if (!keep.contains(t.name) && t != top && !pinned.contains(t.name)) t,
  ];
  final costs = await unit(order);
  // The bare frame with every name listed: what offering nothing costs.
  var used = await measure(const [], namesOf(order));
  final chosen = <Tool>[];
  for (final (i, t) in order.indexed) {
    if (used + costs[i] > budget) continue;
    chosen.add(t);
    used += costs[i];
  }
  List<Tool> rest() => [
    for (final t in order)
      if (!chosen.contains(t)) t,
  ];

  // The per-tool costs are an estimate of the whole; the whole is
  // measured, and the last chosen declarations give way until it fits,
  // then the last names.
  var named = rest();
  var total = await measure(inOrder(chosen), namesOf(named));
  while (total > budget && chosen.isNotEmpty) {
    chosen.removeLast();
    named = rest();
    total = await measure(inOrder(chosen), namesOf(named));
  }
  while (total > budget && named.isNotEmpty) {
    named.removeLast();
    total = await measure(inOrder(chosen), namesOf(named));
  }
  if (chosen.isEmpty && named.isEmpty) return null;
  return ToolSelection(inOrder(chosen), namesOf(named), total);
}

/// [tools] ordered by [scores] (higher is more related), ties and
/// unscored tools in their given order; [pinned] go first whatever they
/// score.
List<Tool> rankTools(
  List<Tool> tools,
  Map<String, double> scores, {
  Set<String> pinned = const {},
}) {
  final indexed = tools.indexed.toList()
    ..sort((a, b) {
      final pa = pinned.contains(a.$2.name), pb = pinned.contains(b.$2.name);
      if (pa != pb) return pa ? -1 : 1;
      // Scored tools come before unscored ones, so the order is total and
      // the sort well defined.
      final sa = scores[a.$2.name], sb = scores[b.$2.name];
      if ((sa == null) != (sb == null)) return sa == null ? 1 : -1;
      if (sa != null && sb != null && sa != sb) return sb.compareTo(sa);
      return a.$1.compareTo(b.$1);
    });
  return [for (final e in indexed) e.$2];
}
