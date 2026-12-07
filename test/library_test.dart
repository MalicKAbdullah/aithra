import 'package:aithra/src/docs/documents.dart';
import 'package:aithra/src/platform/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// A library whose search returns a fixed ranking, a page at a time.
class FakeLibrary extends NativeBridge {
  FakeLibrary(this.ranking)
    : super(channel: const MethodChannel('fake'), events: const Stream.empty());

  final List<Map<String, Object?>> ranking;
  final List<int> offsets = [];

  @override
  Future<List<Map<String, Object?>>> searchLibrary(
    String? modelPath,
    String query, {
    required int offset,
    required int limit,
  }) async {
    offsets.add(offset);
    return ranking.skip(offset).take(limit).toList();
  }
}

Map<String, Object?> row(String doc, String name, int page, String text) => {
  'docId': doc,
  'ord': page,
  'page': page,
  'text': text,
  'name': name,
  'paged': true,
};

/// One token per word.
Future<List<int>> words(List<String> texts) async => [
  for (final t in texts) t.split(RegExp(r'\s+')).length,
];

void main() {
  group('library passages in the prompt', () {
    test('are taken best first until the token budget is spent', () async {
      final native = FakeLibrary([
        row('a', 'lease.pdf', 2, 'rent is due on the first'),
        row('b', 'notes.txt', 0, 'call the landlord about rent'),
        row('c', 'menu.pdf', 1, 'soup of the day'),
      ]);
      final heading = (await words([documentBlock(const [])])).single;
      // The first two passages cost 9 and 6 words; the third 7 more.
      final r = (await readLibrary(
        native: native,
        attached: const [],
        question: 'when is rent due',
        budget: heading + 15,
        embedderPath: null,
        costs: words,
      ))!;
      expect(r.searched, isTrue);
      expect(r.whole, isFalse);
      expect([for (final p in r.cited) p.docId], unorderedEquals(['a', 'b']));
      expect(r.text, contains('[lease.pdf · p.2]\nrent is due on the first'));
      expect(r.text, isNot(contains('soup')));
    });

    test(
      'are paged from native code only as far as the budget reaches',
      () async {
        final native = FakeLibrary([
          for (var i = 0; i < 100; i++) row('d$i', 'f$i.pdf', 1, 'passage $i'),
        ]);
        final heading = (await words([documentBlock(const [])])).single;
        // Each passage costs 5 words: twenty fit, so the third page of
        // sixteen adds none and the ranking is not read further.
        final r = (await readLibrary(
          native: native,
          attached: const [],
          question: 'passage',
          budget: heading + 100,
          embedderPath: null,
          costs: words,
        ))!;
        expect(r.cited.length, 20);
        expect(native.offsets, [0, 16, 32]);
      },
    );

    test('a question without words searches nothing', () async {
      final native = FakeLibrary([row('a', 'a.pdf', 1, 'x')]);
      expect(
        await readLibrary(
          native: native,
          attached: const [],
          question: '  ',
          budget: 100,
          embedderPath: null,
          costs: words,
        ),
        isNull,
      );
      expect(native.offsets, isEmpty);
    });

    test('keep their tag names apart from the chat\'s own documents', () async {
      final native = FakeLibrary([row('lib', 'report.pdf', 4, 'revenue grew')]);
      const attached = DocInfo(
        id: 'att',
        name: 'report.pdf',
        mime: 'application/pdf',
        pages: 1,
        paged: true,
        chars: 10,
      );
      final r = (await readLibrary(
        native: native,
        attached: const [attached],
        question: 'revenue',
        budget: 100,
        embedderPath: null,
        costs: words,
      ))!;
      expect(r.names['lib'], 'report.pdf (2)');
      expect(r.tags.keys.single, '[report.pdf (2) · p.4]');
    });

    test(
      'merge with the attached documents and are cited by their tags',
      () async {
        final native = FakeLibrary([row('lib', 'handbook.pdf', 3, 'sign in')]);
        final library = (await readLibrary(
          native: native,
          attached: const [],
          question: 'sign in',
          budget: 100,
          embedderPath: null,
          costs: words,
        ))!;
        const own = DocumentContext(
          text: 'documents\n[a.pdf · p.1]\nhello',
          tokens: 4,
          tags: {'[a.pdf · p.1]': DocTag('att', 1)},
          cited: [],
          whole: true,
          searched: false,
        );
        final merged = own.withLibrary(library, 20);
        expect(merged.text, contains('[a.pdf · p.1]'));
        expect(merged.text, contains('[handbook.pdf · p.3]'));
        expect(merged.whole, isTrue);
        expect(merged.tokens, 20);
        final cited = merged.citedIn(
          'See [handbook.pdf · p.3] and [a.pdf · p.1].',
        );
        expect([for (final t in cited) t.docId], ['lib', 'att']);
        expect(cited.first.page, 3);
      },
    );
  });
}
