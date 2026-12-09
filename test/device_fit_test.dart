import 'dart:convert';

import 'package:aithra/src/chat/context_builder.dart';
import 'package:aithra/src/chat/prompts.dart';
import 'package:aithra/src/models/catalog.dart';
import 'package:aithra/src/models/device_fit.dart';
import 'package:aithra/src/models/import_candidate.dart';
import 'package:aithra/src/tools/builtin_providers.dart';
import 'package:aithra/src/tools/modes.dart';
import 'package:aithra/src/tools/tool_registry.dart';
import 'package:aithra/src/tools/tool_selector.dart';
import 'package:flutter_test/flutter_test.dart';

import 'measured_costs.dart';

void main() {
  group('model recommendation follows the fit badge', () {
    const roomy = 16 * 1024;
    ModelSpec? pick(int free, {int total = roomy}) =>
        recommendFor(totalRamMb: total, availRamMb: free);

    test('a phone with 6 GB free gets Gemma 4 E4B, one with 3.5 GB E2B', () {
      expect(pick(6 * 1024)!.id, 'gemma4-e4b');
      expect(pick((3.5 * 1024).round())!.id, 'gemma4-e2b');
    });

    test('the weights and the cache both count', () {
      final e4b = catalog.firstWhere((m) => m.id == 'gemma4-e4b');
      final fits = (residentBytes(e4b) / (1024 * 1024)).ceil();
      expect(pick(fits)!.id, 'gemma4-e4b');
      expect(pick(fits - 1)!.id, 'gemma4-e2b');
    });

    test('with too little free, the model closest to fitting', () {
      expect(pick(1024)!.id, 'gemma4-e2b');
      // A Pixel 8 (7.4 GB) with 1 GB free: E4B is too big, E2B is tight.
      final pixel8 = pick(1024, total: 7578)!;
      expect(pixel8.id, 'gemma4-e2b');
      expect(fitFor(pixel8, totalRamMb: 7578, availRamMb: 1024), Fit.tight);
    });

    test('nothing is recommended when every model is too big', () {
      expect(pick(1024, total: 2048), isNull);
    });

    test('the recommendation is never badged too big', () {
      for (final total in [2048, 4096, 6144, 7578, 8192, 12288]) {
        for (final free in [512, 1024, 2048, 4096]) {
          final m = recommendFor(totalRamMb: total, availRamMb: free);
          if (m == null) continue;
          expect(
            fitFor(m, totalRamMb: total, availRamMb: free),
            isNot(Fit.tooBig),
          );
        }
      }
    });
  });

  test('every catalog model states what its cache costs', () {
    for (final m in catalog) {
      expect(m.kvBytesPerToken, isNotNull, reason: m.id);
    }
    expect(embeddingModel.kvBytesPerToken, isNotNull);
  });

  group('a context chosen at load is sized to the file and the RAM', () {
    test('a model that fits keeps its trained context', () {
      expect(
        deviceContext(
          trainedTokens: 8192,
          kvBytesPerToken: 57344,
          fileBytes: 2 << 30,
          totalRamMb: 8 * 1024,
        ),
        8192,
      );
    });

    test('a long trained context is cut to what the RAM carries', () {
      final c = deviceContext(
        trainedTokens: 131072,
        kvBytesPerToken: 114688,
        fileBytes: 4 << 30,
        totalRamMb: 8 * 1024,
      );
      expect(c, (4 << 30) ~/ 114688 - ((4 << 30) ~/ 114688) % contextStep);
    });

    test('weights that fill the RAM leave the file\'s size standing', () {
      expect(
        deviceContext(
          trainedTokens: 32768,
          kvBytesPerToken: 114688,
          fileBytes: 9 << 30,
          totalRamMb: 8 * 1024,
        ),
        32768,
      );
    });

    test('with no cache cost in the header the trained size stands', () {
      expect(
        deviceContext(
          trainedTokens: 32768,
          kvBytesPerToken: null,
          fileBytes: 1 << 30,
          totalRamMb: 4 * 1024,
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
      totalRamMb: 8 * 1024,
    );
    expect(spec.sampling.topK, Sampling.qwen.topK);
    expect(spec.contextTokens, 8192);
  });

  group('LiteRT-LM bundles describe themselves', () {
    const facts = ModelFacts(
      maxContextTokens: 4096,
      dynamicContext: true,
      thinks: true,
      sampling: Sampling(temperature: 1, topK: 64, topP: 0.95),
      kvCache: (tokens: 32003, bytesPerToken: 9216),
    );

    test('a context chosen at load starts at the size the engine picks, '
        'may grow to what the cache tensors hold, and thinking and sampling '
        'come from the file', () {
      final spec = catalog.first.withFacts(facts);
      expect(spec.contextTokens, 4096);
      expect(spec.contextLimit, 32003);
      expect(spec.kvBytesPerToken, 9216);
      expect(spec.thinks, isTrue);
      expect(spec.fixedContext, isFalse);
      expect(spec.withContext(20000).contextTokens, 20000);
      expect(spec.withContext(20000).contextLimit, 32003);
    });

    test('a file whose cache is not described loads with the size the '
        'engine picks for it', () {
      final spec = catalog.first.withFacts(
        const ModelFacts(
          maxContextTokens: 4096,
          dynamicContext: true,
          thinks: false,
          sampling: null,
        ),
      );
      expect(spec.contextTokens, 4096);
      expect(spec.contextLimit, isNull);
      expect(spec.kvBytesPerToken, catalog.first.kvBytesPerToken);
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
            kvCache: (tokens: 4096, bytesPerToken: 9216),
          ),
        );
        expect(spec.fixedContext, isTrue);
        expect(spec.contextTokens, 4096);
        expect(spec.contextLimit, 4096);
      },
    );

    test('an imported bundle takes its context and limit from its file', () {
      final spec = ModelSpec.imported('imported/x.litertlm', 1, facts: facts);
      expect(spec.contextTokens, 4096);
      expect(spec.contextLimit, 32003);
      expect(spec.kvBytesPerToken, 9216);
      expect(spec.thinks, isTrue);
    });
  });

  group('fit badge', () {
    ModelSpec byId(String id) => catalog.firstWhere((m) => m.id == id);

    test('comfortable when it fits the free memory, tight when only the '
        'total holds it, too big past the warning share of RAM', () {
      final e2b = byId('gemma4-e2b');
      expect(
        fitFor(e2b, totalRamMb: 12 * 1024, availRamMb: 8 * 1024),
        Fit.comfortable,
      );
      expect(
        fitFor(e2b, totalRamMb: 12 * 1024, availRamMb: 2 * 1024),
        Fit.tight,
      );
      expect(
        fitFor(e2b, totalRamMb: 4 * 1024, availRamMb: 3 * 1024),
        Fit.tooBig,
      );
    });

    test('an imported bundle that does not state its cache is judged by '
        'its file', () {
      final bundle = ModelSpec.imported(
        'x.litertlm',
        700 * 1024 * 1024,
        facts: const ModelFacts(
          maxContextTokens: 4096,
          dynamicContext: true,
          thinks: false,
          sampling: null,
        ),
      );
      expect(bundle.kvBytesPerToken, isNull);
      expect(residentBytes(bundle), bundle.sizeBytes);
      expect(
        fitFor(bundle, totalRamMb: 8 * 1024, availRamMb: 2 * 1024),
        Fit.comfortable,
      );
    });
  });

  group('catalog entries are pinned', () {
    test('unique ids, a commit in the URL, a SHA-256, a size', () {
      expect({for (final m in catalog) m.id}, hasLength(catalog.length));
      for (final m in [...catalog, embeddingModel]) {
        expect(m.url, matches(RegExp(r'/resolve/[0-9a-f]{40}/')), reason: m.id);
        expect(m.sha256, matches(RegExp(r'^[0-9a-f]{64}$')), reason: m.id);
        expect(m.url.endsWith(m.fileName), isTrue, reason: m.id);
        expect(m.sizeBytes, greaterThan(0), reason: m.id);
      }
    });
  });

  group('Gemma 4 E2B on a Pixel 8', () {
    // What the real bundle (gemma-4-E2B-it.litertlm, sha256 1819381…)
    // says: LiteRT-LM's ModelInfo reports a context chosen at load and 4096
    // as the size it loads with when asked for none (its LlmMetadata sets
    // no max_num_tokens); the decode signature's 30 int8 cache tensors are
    // [1, 1, 32003, 256 or 512] (keys) and [1, 1, 256 or 512, 32003]
    // (values): 32003 tokens at 9216 bytes each.
    const fileFacts = ModelFacts(
      maxContextTokens: 4096,
      dynamicContext: true,
      thinks: false,
      sampling: null,
      kvCache: (tokens: 32003, bytesPerToken: 9216),
    );
    final file = catalog
        .firstWhere((m) => m.id == 'gemma4-e2b')
        .withFacts(fileFacts);
    // The context the measured cost gives on a Pixel 8 (see
    // context_cost_test.dart).
    final e2b = file.withContext(
      emulatorCpu(
        budgetBytes: pixel8BudgetBytes,
      ).contextTokens(limit: file.contextLimit!),
    );

    test('loads with the size LiteRT-LM picks until this phone has '
        'measured what context costs, then with the largest that fits', () {
      expect(file.sizeBytes, 2588147712);
      expect(file.kvBytesPerToken, 9216);
      expect(file.fixedContext, isFalse);
      expect(file.contextTokens, 4096);
      expect(file.contextLimit, 32003);
      expect(e2b.contextTokens, 32000);
    });

    test('the full instructions and every tool fit, at one token a byte', () {
      final registry = ToolRegistry.of([
        const PlanProvider(),
        ...builtInProviders,
      ], mode: (_, _) => ActionMode.auto);
      // Tokenizers with byte fallback never make more tokens than bytes, so
      // this cost cannot be lower than the real one.
      int bytes(String text) => utf8.encode(text).length;
      final context = e2b.contextTokens;
      final system = buildSystemPrompt(
        SystemContext(now: DateTime(2026, 12, 8), canAct: true),
      );
      expect(bytes(system), lessThanOrEqualTo(systemBudget(context)));
      expect(
        bytes(registry.declarationsJson()),
        lessThanOrEqualTo(toolBudget(context, overhead: 0, message: 0)),
      );
    });

    test('the richest instructions are chosen at that context', () async {
      final tier = await chooseTier(
        SystemContext(now: DateTime(2026, 12, 8)),
        budget: systemBudget(e2b.contextTokens),
        cost: (t) async => utf8.encode(t).length,
      );
      expect(tier, PromptTier.full);
    });

    test('at the file default a short message still gets tools', () async {
      final registry = ToolRegistry.of([
        const PlanProvider(),
        ...builtInProviders,
      ], mode: (_, _) => ActionMode.auto);
      // The ratio Gemma 4 E2B showed on the emulator: 0.214 tokens a byte.
      int tokens(String text) => (utf8.encode(text).length * 0.214).ceil();
      final budget = toolBudget(
        fileFacts.maxContextTokens,
        overhead: 0,
        message: 0,
      );
      final s = (await selectTools(
        canonical: registry.tools,
        ranked: registry.tools,
        budget: budget,
        measure: (offered, named) async => tokens(
          '${registry.withOffered(offered).declarationsJson()}'
          '${catalogLine(named)}',
        ),
        unit: (tools) async => [
          for (final t in tools) tokens(jsonEncode(t.declaration())),
        ],
      ))!;
      // Part is declared and every other tool is named, within the room.
      expect(s.offered, isNotEmpty);
      expect(s.offered.length + s.named.length, registry.tools.length);
      expect(s.tokens, lessThanOrEqualTo(budget));
    });
  });
}
