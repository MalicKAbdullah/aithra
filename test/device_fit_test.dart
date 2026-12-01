import 'package:aithra/src/models/catalog.dart';
import 'package:aithra/src/models/device_fit.dart';
import 'package:aithra/src/models/import_candidate.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('model recommendation follows the memory free on the phone', () {
    test('a phone with 6 GB free gets Gemma 4 E4B, one with 3.5 GB E2B', () {
      expect(recommendFor(6 * 1024).id, 'gemma4-e4b');
      expect(recommendFor((3.5 * 1024).round()).id, 'gemma4-e2b');
    });

    test('the weights and the cache both count', () {
      final e4b = catalog.firstWhere((m) => m.id == 'gemma4-e4b');
      final fits = (residentBytes(e4b)! / (1024 * 1024)).ceil();
      expect(recommendFor(fits).id, 'gemma4-e4b');
      expect(recommendFor(fits - 1).id, 'gemma4-e2b');
    });

    test(
      'a phone with nothing to spare still gets the smallest chat model',
      () {
        expect(recommendFor(1024).id, 'gemma4-e2b');
      },
    );
  });

  group('imported context is sized to the file and the free memory', () {
    test('a model that fits keeps its trained context', () {
      expect(
        importContext(
          trainedTokens: 8192,
          kvBytesPerToken: 57344,
          fileBytes: 2 << 30,
          availRamMb: 6 * 1024,
        ),
        8192,
      );
    });

    test('a long trained context is cut to what free memory carries', () {
      final c = importContext(
        trainedTokens: 131072,
        kvBytesPerToken: 114688,
        fileBytes: 4 << 30,
        availRamMb: 6 * 1024,
      );
      expect(c, lessThan(131072));
      expect(c % contextStep, 0);
      expect(c, greaterThanOrEqualTo(contextStep));
    });

    test('with no cache cost in the header the trained size stands', () {
      expect(
        importContext(
          trainedTokens: 32768,
          kvBytesPerToken: null,
          fileBytes: 1 << 30,
          availRamMb: 4 * 1024,
        ),
        32768,
      );
    });
  });

  group('picked files', () {
    Map<String, Object?> picked(int size, {String? error}) => {
      'name': 'model.gguf',
      'size': size,
      'error': error,
      'gguf': {
        'name': 'Qwen2.5 7B Instruct',
        'contextLength': 32768,
        'kvBytesPerToken': 57344,
        'quant': 'Q4_K_M',
        'sizeLabel': '7.6B',
      },
    };

    test('a file over 55% of RAM warns but is not blocked', () {
      final c = ImportCandidate.from(picked(5 << 30), 8 * 1024, 4 * 1024);
      expect(c.warning, isNotNull);
      expect(c.error, isNull);
    });

    test('a file within RAM has no warning and shows its details', () {
      final c = ImportCandidate.from(picked(2 << 30), 12 * 1024, 8 * 1024);
      expect(c.warning, isNull);
      expect(c.name, 'Qwen2.5 7B Instruct');
      expect(c.details, contains('7.6B · Q4_K_M'));
    });

    test('an error from the inspection is carried, not overridden', () {
      final c = ImportCandidate.from(
        picked(1 << 30, error: 'This file has no chat format'),
        12 * 1024,
        8 * 1024,
      );
      expect(c.error, contains('no chat format'));
    });
  });

  test('imported models take the sampling of their architecture', () {
    final spec = ModelSpec.imported(
      'imported/q.gguf',
      1,
      meta: {'architecture': 'qwen2', 'contextLength': 8192},
      availRamMb: 8 * 1024,
    );
    expect(spec.sampling.topK, Sampling.qwen.topK);
    expect(spec.contextTokens, 8192);
  });

  group('LiteRT-LM bundles describe themselves', () {
    const facts = ModelFacts(
      maxContextTokens: 32768,
      dynamicContext: true,
      thinks: true,
      sampling: Sampling(temperature: 1, topK: 64, topP: 0.95),
    );

    test('a catalog model keeps its chosen window up to what the file '
        'supports, and takes thinking and sampling from the file', () {
      final spec = catalog.first.withFacts(facts);
      expect(spec.contextTokens, 8192);
      expect(spec.thinks, isTrue);
      expect(spec.fixedContext, isFalse);
      final small = catalog.first.withFacts(
        const ModelFacts(
          maxContextTokens: 4096,
          dynamicContext: true,
          thinks: false,
          sampling: null,
        ),
      );
      expect(small.contextTokens, 4096);
      expect(small.thinks, isFalse);
    });

    test(
      'a compiled context is the file\'s own, never asked of the engine',
      () {
        final spec = catalog.first.withFacts(
          const ModelFacts(
            maxContextTokens: 4096,
            dynamicContext: false,
            thinks: false,
            sampling: null,
          ),
        );
        expect(spec.fixedContext, isTrue);
        expect(spec.contextTokens, 4096);
      },
    );

    test('an imported bundle uses the context its file states', () {
      final spec = ModelSpec.imported('imported/x.litertlm', 1, facts: facts);
      expect(spec.contextTokens, 32768);
      expect(spec.thinks, isTrue);
    });
  });
}
