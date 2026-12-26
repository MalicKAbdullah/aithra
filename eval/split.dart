/// Which half of the eval each case is in: `dev`, looked at while the app is
/// changed, or `held`, only ever scored. Within each category the cases are
/// ordered by the FNV-1a hash of their key, a fixed order nobody chose, and
/// dealt out in turn, so both halves have the same mix.
Map<String, String> halves(
  List<(String id, String category, String key)> cases,
) {
  final byCategory = <String, List<(String, int)>>{};
  for (final (id, category, key) in cases) {
    (byCategory[category] ??= []).add((id, _fnv(key)));
  }
  return {
    for (final list in byCategory.values)
      for (final (i, (id, _))
          in (list..sort((a, b) => a.$2.compareTo(b.$2))).indexed)
        id: i.isEven ? 'dev' : 'held',
  };
}

int _fnv(String s) {
  var h = 0x811c9dc5;
  for (final c in s.codeUnits) {
    h = ((h ^ c) * 0x01000193) & 0xffffffff;
  }
  return h;
}
