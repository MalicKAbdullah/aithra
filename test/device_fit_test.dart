import 'package:aithra/src/models/catalog.dart';
import 'package:aithra/src/models/device_fit.dart';
import 'package:aithra/src/models/import_candidate.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('model recommendation follows the phone memory', () {
    test('a 12 GB phone gets Gemma 4 E4B, an 8 GB phone E2B', () {
      expect(recommendFor(12 * 1024).id, 'gemma4-e4b');
      expect(recommendFor(8 * 1024).id, 'gemma4-e2b');
    });

    test('a phone too small for any still gets the smallest chat model', () {
      expect(recommendFor(3 * 1024).id, 'gemma4-e2b');
    });
  });

  group('imported context is sized to the file and the phone', () {
    test('a model that fits keeps its trained context', () {
      expect(
        importContext(
          trainedTokens: 8192,
          kvBytesPerToken: 57344,
          fileBytes: 2 << 30,
          ramMb: 12 * 1024,
        ),
        8192,
      );
    });

    test('a long trained context is cut to what memory carries', () {
      final c = importContext(
        trainedTokens: 131072,
        kvBytesPerToken: 114688,
        fileBytes: 4 << 30,
        ramMb: 8 * 1024,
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
          ramMb: 8 * 1024,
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
      final c = ImportCandidate.from(picked(5 << 30), 8 * 1024);
      expect(c.warning, isNotNull);
      expect(c.error, isNull);
    });

    test('a file within RAM has no warning and shows its details', () {
      final c = ImportCandidate.from(picked(2 << 30), 12 * 1024);
      expect(c.warning, isNull);
      expect(c.name, 'Qwen2.5 7B Instruct');
      expect(c.details, contains('7.6B · Q4_K_M'));
    });

    test('an error from the inspection is carried, not overridden', () {
      final c = ImportCandidate.from(
        picked(1 << 30, error: 'This file has no chat format'),
        12 * 1024,
      );
      expect(c.error, contains('no chat format'));
    });
  });

  test('imported models take the sampling of their architecture', () {
    final spec = ModelSpec.imported(
      'imported/q.gguf',
      1,
      meta: {'architecture': 'qwen2', 'contextLength': 8192},
      ramMb: 12 * 1024,
    );
    expect(spec.sampling.topK, Sampling.qwen.topK);
    expect(spec.contextTokens, 8192);
  });
}
