import 'device_fit.dart';

/// Which inference runtime runs a model file.
enum Runtime {
  /// LiteRT-LM (`.litertlm`), Google's on-device runtime for Gemma.
  litertlm,

  /// llama.cpp (`.gguf`) on the CPU.
  llamacpp;

  static Runtime forFileName(String name) =>
      name.toLowerCase().endsWith('.gguf') ? llamacpp : litertlm;
}

/// One way of running a model: a runtime backend plus its settings.
class BackendOption {
  const BackendOption(
    this.id,
    this.label, {
    this.threads,
    this.fullPrecision = true,
  });

  /// Sent to native code: `cpu`, `cpu_gpu_photos`, `gpu`, `gpu_fp32`, `npu`,
  /// `tensor`, or `cpu4`/`cpu6` for llama.cpp.
  final String id;
  final String label;

  /// llama.cpp thread count; null for LiteRT-LM.
  final int? threads;

  /// Whether it computes in 32-bit floats. One that does not may lose digits
  /// once a prompt is long, on some chips (LiteRT-LM issue 4001).
  final bool fullPrecision;

  /// The id native code understands (llama.cpp's backends are all `cpu`).
  String get nativeId => threads == null ? id : 'cpu';

  static const cpu = BackendOption('cpu', 'CPU');

  /// [cpu] for text, with the GPU turning photos into what the model reads.
  /// A model tuned to run on [cpu] loads this way where PhotoCheck finds the
  /// GPU reads photos exactly and sooner; it is never a choice of its own.
  static const cpuGpuPhotos = BackendOption('cpu_gpu_photos', 'CPU');
  static const gpu = BackendOption('gpu', 'GPU', fullPrecision: false);
  static const gpuFp32 = BackendOption('gpu_fp32', 'GPU (FP32)');
  static const npu = BackendOption('npu', 'NPU', fullPrecision: false);
  static const tensor = BackendOption(
    'tensor',
    'Tensor NPU',
    fullPrecision: false,
  );
  static const cpu4 = BackendOption('cpu4', 'CPU · 4 threads', threads: 4);
  static const cpu6 = BackendOption('cpu6', 'CPU · 6 threads', threads: 6);

  static const all = [cpu, cpuGpuPhotos, gpu, gpuFp32, npu, tensor, cpu4, cpu6];

  static BackendOption byId(String id) => all.firstWhere((b) => b.id == id);
}

/// What a model is for.
enum ModelKind {
  /// Answers in chats.
  chat,

  /// Turns text into vectors for recall across chats.
  embedding,
}

/// How the next token is chosen, from the model's published defaults.
class Sampling {
  const Sampling({
    required this.temperature,
    required this.topK,
    required this.topP,
  }) : assert(topK > 0 && topP > 0 && topP <= 1, 'incomplete sampling');

  /// Google's published defaults for Gemma 3 and Gemma 4.
  static const gemma = Sampling(temperature: 1.0, topK: 64, topP: 0.95);

  /// Qwen's published defaults for its non-thinking mode.
  static const qwen = Sampling(temperature: 0.7, topK: 20, topP: 0.8);

  /// llama.cpp's own defaults, for a model whose family is not known.
  static const generic = Sampling(temperature: 0.8, topK: 40, topP: 0.95);

  final double temperature;
  final int topK;
  final double topP;

  /// The family's defaults for the `general.architecture` of a GGUF file.
  static Sampling forArchitecture(String? architecture) {
    final a = architecture ?? '';
    if (a.startsWith('gemma')) return gemma;
    if (a.startsWith('qwen')) return qwen;
    return generic;
  }
}

/// What a LiteRT-LM bundle says about itself (`ModelInfo.from`, and its
/// cache tensors: LiteRtKvCache.kt).
class ModelFacts {
  const ModelFacts({
    required this.maxContextTokens,
    required this.dynamicContext,
    required this.thinks,
    required this.drafts,
    required this.sampling,
    this.kvCache,
  });

  factory ModelFacts.fromMap(Map<String, Object?> m) => ModelFacts(
    maxContextTokens: m['maxContextTokens']! as int,
    dynamicContext: m['dynamicContext']! as bool,
    kvCache: switch ((m['kvTokens'], m['kvBytesPerToken'])) {
      (final int tokens, final int bytesPerToken) => (
        tokens: tokens,
        bytesPerToken: bytesPerToken,
      ),
      _ => null,
    },
    thinks: m['thinks']! as bool,
    drafts: m['drafts']! as bool,
    sampling: switch (m['sampler']) {
      final Map s => Sampling(
        temperature: (s['temperature']! as num).toDouble(),
        topK: s['topK']! as int,
        topP: (s['topP']! as num).toDouble(),
      ),
      _ => null,
    },
  );

  /// The compiled context of a file that is not [dynamicContext]; for one
  /// that is, the size LiteRT-LM loads it with when asked for none (its
  /// metadata's `max_num_tokens`, or the engine's 4096 when that is unset,
  /// as in Gemma 4 E2B's bundle), not a limit.
  final int maxContextTokens;

  /// The context is chosen at load (`maxNumTokens`), up to [kvCache]'s
  /// tokens.
  final bool dynamicContext;

  /// The language model's key and value cache as its tensors are built:
  /// the most tokens they hold (the engine accepts no larger size) and what
  /// one token costs across them. Null when the file does not describe it.
  final ({int tokens, int bytesPerToken})? kvCache;
  final bool thinks;

  /// The file declares a drafting model (see [ModelSpec.drafts]).
  final bool drafts;

  /// The sampler settings the file's makers recommend, when it says.
  final Sampling? sampling;
}

/// A model Aithra knows how to download and run.
class ModelSpec {
  const ModelSpec({
    required this.id,
    required this.name,
    required this.summary,
    required this.url,
    required this.fileName,
    required this.sha256,
    required this.sizeBytes,
    required this.runtime,
    required this.backends,
    required this.vision,
    required this.contextTokens,
    this.fixedContext = false,
    this.experimental = false,
    this.kind = ModelKind.chat,
    this.sampling = Sampling.gemma,
    this.thinks = false,
    this.drafts = false,
    this.kvBytesPerToken,
    this.cacheBytes = 0,
    this.replacedBy,
    this.otherwise,
    this.wrongOnGpus = const [],
  }) : assert(
         sha256 == null || kvBytesPerToken != null,
         'A catalog model states what its cache costs.',
       );

  final String id;
  final String name;
  final String summary;
  final String url;
  final String fileName;

  /// SHA-256 of the published file, checked when a download finishes;
  /// null for imported files.
  final String? sha256;
  final int sizeBytes;
  final Runtime runtime;

  /// Candidates tried by auto-calibration, in order.
  final List<BackendOption> backends;

  /// Accepts images.
  final bool vision;

  /// KV-cache size requested at load. A file with a compiled size replaces
  /// it once it is on the phone ([withFacts]); the size a file with a free
  /// one names is LiteRT-LM's choice, not a limit, and is not taken. A
  /// longer chat is folded to fit it (ChatFolder). Gemma 4 E2B
  /// and E4B keep a key and value per token only in their few
  /// global-attention layers (the sliding-window layers hold 512), about
  /// 6 KB a token for E2B and 16 KB for E4B at 16 bits, and a
  /// turn prefills only its new message once the chat's state is kept.
  final int contextTokens;

  /// What the engine keeps on storage beside the file after its first load
  /// (see EngineCache.kt), counted before a replacement is downloaded.
  final int cacheBytes;

  /// The catalog id of the file that takes this one's place. New users are
  /// offered only that one; whoever has this file keeps it until they accept
  /// the switch (ModelSwitch).
  final String? replacedBy;

  /// The catalog id of the file for phones this one does not run on: those
  /// with a GPU of [wrongOnGpus], and those where its tuning found no
  /// backend that answers correctly (PhoneFiles).
  final String? otherwise;

  /// GPU families, as their drivers name them, on which this file is known
  /// to write nonsense, so it is not downloaded there to find out.
  final List<String> wrongOnGpus;

  /// [contextTokens] is compiled into the file, so the engine is not asked
  /// for a size (LiteRT-LM's `isDynamicContext` is false for it).
  final bool fixedContext;
  final bool experimental;
  final ModelKind kind;
  final Sampling sampling;

  /// The model can reason before it answers (LiteRT-LM's `supportsThinking`,
  /// read from the file), offered as "Think longer".
  final bool thinks;

  /// The file holds a small model that proposes the next words, for the
  /// large one to check together. LiteRT-LM fails to load a file asked to
  /// draft without one. The file says so itself, except one built for GPUs
  /// alone, whose drafter is inside its weights and is stated here.
  final bool drafts;

  /// Bytes the key and value caches take per token: used to judge whether
  /// the model fits the phone's free memory. A LiteRT-LM file on the phone
  /// states its own (its cache tensors); before that, every catalog model
  /// states it, as layers × key-value heads × head size × 2 (key and value)
  /// × 2 bytes (the 16-bit cache llama.cpp allocates by default), from the
  /// model's published config; only layers with attention count (Qwen 3.5
  /// keeps a fixed-size state for its linear-attention layers). Null only for an
  /// imported file that does not say.
  final int? kvBytesPerToken;

  /// This model as the file on the phone describes it: the context it
  /// loads with, its recommended sampler settings and whether it can think.
  ModelSpec withFacts(ModelFacts f) => ModelSpec(
    id: id,
    name: name,
    summary: summary,
    url: url,
    fileName: fileName,
    sha256: sha256,
    sizeBytes: sizeBytes,
    runtime: runtime,
    backends: backends,
    vision: vision,
    contextTokens: f.dynamicContext ? contextTokens : f.maxContextTokens,
    fixedContext: !f.dynamicContext,
    experimental: experimental,
    kind: kind,
    sampling: f.sampling ?? sampling,
    thinks: f.thinks,
    drafts: drafts || f.drafts,
    // The file's own cache, once it is on the phone, over the published
    // config's.
    kvBytesPerToken: switch (f.kvCache) {
      (:final bytesPerToken, tokens: _) => bytesPerToken,
      null => kvBytesPerToken,
    },
    cacheBytes: cacheBytes,
    replacedBy: replacedBy,
    otherwise: otherwise,
    wrongOnGpus: wrongOnGpus,
  );

  /// A model the user imported from a file: run with the backends its
  /// runtime supports.
  factory ModelSpec.imported(
    String fileName,
    int size, {
    Map<String, Object?>? meta,
    ModelFacts? facts,
    int? totalRamMb,
  }) {
    final runtime = Runtime.forFileName(fileName);
    final title = meta?['name'] as String?;
    final detail = [
      ?meta?['sizeLabel'] as String?,
      ?meta?['quant'] as String?,
    ].join(' · ');
    return ModelSpec(
      id: 'file:$fileName',
      name: title ?? fileName.split('/').last,
      summary: detail.isEmpty
          ? 'Imported from a file'
          : '$detail · imported · text only',
      sampling:
          facts?.sampling ??
          Sampling.forArchitecture(meta?['architecture'] as String?),
      url: '',
      fileName: fileName,
      sha256: null,
      sizeBytes: size,
      runtime: runtime,
      backends: runtime == Runtime.llamacpp
          ? const [BackendOption.cpu4, BackendOption.cpu6]
          : const [BackendOption.gpu, BackendOption.gpuFp32, BackendOption.cpu],
      vision: false,
      contextTokens: switch ((runtime, meta?['contextLength'])) {
        // The trained size, held to what this phone's RAM carries
        // beside the weights.
        (Runtime.llamacpp, final int trained) => deviceContext(
          trainedTokens: trained,
          kvBytesPerToken: meta?['kvBytesPerToken'] as int?,
          fileBytes: size,
          totalRamMb: totalRamMb,
        ),
        _ => facts!.maxContextTokens,
      },
      kvBytesPerToken: switch (runtime) {
        Runtime.llamacpp => null,
        _ => facts!.kvCache?.bytesPerToken,
      },
      fixedContext: facts != null && !facts.dynamicContext,
      thinks: facts?.thinks ?? false,
      drafts: facts?.drafts ?? false,
    );
  }
}

const _hf = 'https://huggingface.co';

/// Models offered in the app, pinned to a repository commit so the bytes,
/// size and SHA-256 cannot change under a download. Sizes are the exact
/// Hugging Face file sizes, used to tell a finished file from a partial one.
const List<ModelSpec> catalog = [
  // The names of these two files must not begin with that of the file they
  // replace: the engine's cache of a deleted model is found by the start of
  // its name (EngineCache.kt).
  //
  // Built by Google for GPUs alone: it has no CPU part.
  ModelSpec(
    id: 'gemma4-e2b-gpu',
    otherwise: 'gemma4-e2b-fast',
    wrongOnGpus: ['PowerVR'],
    drafts: true,
    name: 'Gemma 4 E2B',
    summary: 'Best balance of speed and quality. Understands images.',
    url:
        '$_hf/litert-community/gemma-4-E2B-it-litert-lm/resolve/c6a1202a829ddd234650c1adaebfa7215c935c8b/gemma-4-E2B-it-gpu.litertlm',
    fileName: 'gemma4-e2b-gpu.litertlm',
    sha256: '3128b3d7ac7f261fce24d69fb25f1c6138be9abda54f54d6693c759564121396',
    sizeBytes: 2386877044,
    runtime: Runtime.litertlm,
    backends: [BackendOption.gpu],
    vision: true,
    contextTokens: 4096,
    kvBytesPerToken: 6 * 1024,
    cacheBytes: 1000 * 1000 * 1000,
  ),
  ModelSpec(
    id: 'gemma4-e2b-fast',
    name: 'Gemma 4 E2B',
    summary: 'Best balance of speed and quality. Understands images.',
    url:
        '$_hf/litert-community/gemma-4-E2B-it-litert-lm/resolve/ee5aff3ceb300961612fa38b314dd4ff8dfabea0/gemma-4-E2B-it.litertlm',
    fileName: 'gemma4-e2b-fast.litertlm',
    sha256: '3bbd6af6e175fec302cf1a0ebbbf13a0dd15a446215e20abec980042d9f27415',
    sizeBytes: 2481831936,
    runtime: Runtime.litertlm,
    backends: [BackendOption.gpu, BackendOption.cpu],
    vision: true,
    contextTokens: 4096,
    kvBytesPerToken: 6 * 1024,
    cacheBytes: 1000 * 1000 * 1000,
  ),
  // Reduced precision changes digits in this file's answers on some GPUs
  // (LiteRT-LM issue 4001), so it is not among its backends.
  ModelSpec(
    id: 'gemma4-e2b',
    replacedBy: 'gemma4-e2b-gpu',
    name: 'Gemma 4 E2B',
    summary: 'Best balance of speed and quality. Understands images.',
    url:
        '$_hf/litert-community/gemma-4-E2B-it-litert-lm/resolve/2d74ac41a33d7da82f39f7d5720a04c68514a103/gemma-4-E2B-it.litertlm',
    fileName: 'gemma-4-E2B-it.litertlm',
    sha256: '181938105e0eefd105961417e8da75903eacda102c4fce9ce90f50b97139a63c',
    sizeBytes: 2588147712,
    runtime: Runtime.litertlm,
    backends: [BackendOption.gpuFp32, BackendOption.cpu],
    vision: true,
    contextTokens: 4096,
    kvBytesPerToken: 6 * 1024,
  ),
  ModelSpec(
    id: 'gemma4-e4b',
    name: 'Gemma 4 E4B',
    summary: 'Smarter, slower, needs more memory. Understands images.',
    url:
        '$_hf/litert-community/gemma-4-E4B-it-litert-lm/resolve/f254b5ba6e36f7d89cc7892e268e9877bc20f0a0/gemma-4-E4B-it.litertlm',
    fileName: 'gemma-4-E4B-it.litertlm',
    sha256: '0b2a8980ce155fd97673d8e820b4d29d9c7d99b8fa6806f425d969b145bd52e0',
    sizeBytes: 3659530240,
    runtime: Runtime.litertlm,
    backends: [BackendOption.gpu, BackendOption.gpuFp32, BackendOption.cpu],
    vision: true,
    contextTokens: 4096,
    kvBytesPerToken: 16 * 1024,
  ),
  ModelSpec(
    id: 'gemma3-1b-g3-npu',
    name: 'Gemma 3 1B · Pixel 8 NPU',
    summary: 'Community build for the Tensor G3 NPU. Text only.',
    url:
        '$_hf/litert-community/Gemma3-1B-IT-Tensor-NPU/resolve/1e14d0b91070f0fab29071364412299b688e5b68/Gemma3-1B-IT_int4hadamard_aot_ekv4096_G3.litertlm',
    fileName: 'Gemma3-1B-IT_int4hadamard_aot_ekv4096_G3.litertlm',
    sha256: '43f1b935cc24fb2e636f3ef910ad02ee838cebe2393900da3d2a629ffd091c3e',
    sizeBytes: 874631968,
    runtime: Runtime.litertlm,
    backends: [BackendOption.npu, BackendOption.tensor],
    vision: false,
    contextTokens: 4096,
    fixedContext: true,
    experimental: true,
    kvBytesPerToken: 26 * 1 * 256 * 2 * 2,
  ),
  ModelSpec(
    id: 'qwen35-2b-q4',
    name: 'Qwen 3.5 2B',
    summary: 'Runs on llama.cpp. Text only.',
    url:
        '$_hf/unsloth/Qwen3.5-2B-GGUF/resolve/f6d5376be1edb4d416d56da11e5397a961aca8ae/Qwen3.5-2B-Q4_0.gguf',
    fileName: 'Qwen3.5-2B-Q4_0.gguf',
    sha256: 'cd70221bebaee0503e0f6717e174250cd7825aa88438b3aabec9ad55731d9bb1',
    sizeBytes: 1214873856,
    runtime: Runtime.llamacpp,
    backends: [BackendOption.cpu4, BackendOption.cpu6],
    vision: false,
    contextTokens: 4096,
    experimental: true,
    sampling: Sampling.qwen,
    kvBytesPerToken: 6 * 2 * 256 * 2 * 2,
  ),
  ModelSpec(
    id: 'gemma3-1b-q4',
    name: 'Gemma 3 1B',
    summary: 'Small and quick on llama.cpp. Text only.',
    url:
        '$_hf/unsloth/gemma-3-1b-it-GGUF/resolve/f0b45be0aac41bd6a100a4b5734cad5f67255bfb/gemma-3-1b-it-Q4_0.gguf',
    fileName: 'gemma-3-1b-it-Q4_0.gguf',
    sha256: '27ee88e03be02e9ba73def9a819d570d8ad73716e50769e87f374ae394b0276e',
    sizeBytes: 721918496,
    runtime: Runtime.llamacpp,
    backends: [BackendOption.cpu4, BackendOption.cpu6],
    vision: false,
    contextTokens: 4096,
    experimental: true,
    kvBytesPerToken: 26 * 1 * 256 * 2 * 2,
  ),
  ModelSpec(
    id: 'llama32-1b-q4',
    name: 'Llama 3.2 1B',
    summary: 'The smallest Llama from Meta. Quick on llama.cpp. Text only.',
    url:
        '$_hf/unsloth/Llama-3.2-1B-Instruct-GGUF/resolve/b69aef112e9f895e6f98d7ae0949f72ff09aa401/Llama-3.2-1B-Instruct-Q4_0.gguf',
    fileName: 'Llama-3.2-1B-Instruct-Q4_0.gguf',
    sha256: '66bfbb2d48bdb77cd56bd03ef820deff3c4a74b1a09de3b917ae13e72c1a70c2',
    sizeBytes: 773025824,
    runtime: Runtime.llamacpp,
    backends: [BackendOption.cpu4, BackendOption.cpu6],
    vision: false,
    contextTokens: 4096,
    experimental: true,
    kvBytesPerToken: 16 * 8 * 64 * 2 * 2,
  ),
  ModelSpec(
    id: 'llama32-3b-q4',
    name: 'Llama 3.2 3B',
    summary: 'Llama from Meta for phones, a step up in quality. Text only.',
    url:
        '$_hf/unsloth/Llama-3.2-3B-Instruct-GGUF/resolve/e7d0997e49c9cb00d88b4c1a6a16aa894b0bbc31/Llama-3.2-3B-Instruct-Q4_0.gguf',
    fileName: 'Llama-3.2-3B-Instruct-Q4_0.gguf',
    sha256: '18eafaccbd0a63d9f2f5bd9d76e718ff57d8fc6e147d1f753f3975ac4a8938f0',
    sizeBytes: 1921909184,
    runtime: Runtime.llamacpp,
    backends: [BackendOption.cpu4, BackendOption.cpu6],
    vision: false,
    contextTokens: 4096,
    experimental: true,
    kvBytesPerToken: 28 * 8 * 128 * 2 * 2,
  ),
  ModelSpec(
    id: 'qwen3-1p7b-q4',
    name: 'Qwen 3 1.7B',
    summary: 'Small Qwen 3 on llama.cpp. Text only.',
    url:
        '$_hf/unsloth/Qwen3-1.7B-GGUF/resolve/d7f544eead698dbd1f15126ef60b45a1e1933222/Qwen3-1.7B-Q4_0.gguf',
    fileName: 'Qwen3-1.7B-Q4_0.gguf',
    sha256: 'c876f159707a4e4f70e045106c69db15bfc935a4981706fd4f65c6e7ea1e81c5',
    sizeBytes: 1056782912,
    runtime: Runtime.llamacpp,
    backends: [BackendOption.cpu4, BackendOption.cpu6],
    vision: false,
    contextTokens: 4096,
    experimental: true,
    sampling: Sampling.qwen,
    kvBytesPerToken: 28 * 8 * 128 * 2 * 2,
  ),
  ModelSpec(
    id: 'qwen3-4b-q4',
    name: 'Qwen 3 4B',
    summary: 'Stronger Qwen 3, needs more memory. Text only.',
    url:
        '$_hf/unsloth/Qwen3-4B-GGUF/resolve/22c9fc8a8c7700b76a1789366280a6a5a1ad1120/Qwen3-4B-Q4_0.gguf',
    fileName: 'Qwen3-4B-Q4_0.gguf',
    sha256: '92f4a83cdfe691b216a949f915e47f35f0ed85b833aa03490c719160ac5cdf7a',
    sizeBytes: 2375773472,
    runtime: Runtime.llamacpp,
    backends: [BackendOption.cpu4, BackendOption.cpu6],
    vision: false,
    contextTokens: 4096,
    experimental: true,
    sampling: Sampling.qwen,
    kvBytesPerToken: 36 * 8 * 128 * 2 * 2,
  ),
  ModelSpec(
    id: 'phi4-mini-q4km',
    name: 'Phi-4 mini',
    summary: 'Compact reasoning model from Microsoft. Text only.',
    url:
        '$_hf/unsloth/Phi-4-mini-instruct-GGUF/resolve/78eb92a46fc37e6b524df991ed9aca9bc6aa7b80/Phi-4-mini-instruct-Q4_K_M.gguf',
    fileName: 'Phi-4-mini-instruct-Q4_K_M.gguf',
    sha256: '88c00229914083cd112853aab84ed51b87bdf6b9ce42f532d8c85c7c63b1730a',
    sizeBytes: 2491874272,
    runtime: Runtime.llamacpp,
    backends: [BackendOption.cpu4, BackendOption.cpu6],
    vision: false,
    contextTokens: 4096,
    experimental: true,
    kvBytesPerToken: 32 * 8 * 128 * 2 * 2,
  ),
  ModelSpec(
    id: 'smollm3-3b-q4',
    name: 'SmolLM3 3B',
    summary: 'Open 3B model from Hugging Face. Text only.',
    url:
        '$_hf/unsloth/SmolLM3-3B-GGUF/resolve/a7bc17204c8a326d6bd6e466e076959eddae2025/SmolLM3-3B-Q4_0.gguf',
    fileName: 'SmolLM3-3B-Q4_0.gguf',
    sha256: '7077558daebcbb2b598aef526e420f82517d766084aff0e03950c56b86429622',
    sizeBytes: 1811456544,
    runtime: Runtime.llamacpp,
    backends: [BackendOption.cpu4, BackendOption.cpu6],
    vision: false,
    contextTokens: 4096,
    experimental: true,
    kvBytesPerToken: 36 * 4 * 128 * 2 * 2,
  ),
];

/// The optional model behind "Memory across chats": EmbeddingGemma, run by
/// llama.cpp in embedding mode. Without it, cross-chat recall is off.
const ModelSpec embeddingModel = ModelSpec(
  id: 'embeddinggemma-300m',
  name: 'Memory across chats',
  summary:
      'Lets Aithra bring up related things from your other chats. '
      'EmbeddingGemma, runs on this phone.',
  url:
      '$_hf/ggml-org/embeddinggemma-300M-GGUF/resolve/0f741b5a6585bd53aeb15cd1372c56f2a0f65e12/embeddinggemma-300M-Q8_0.gguf',
  fileName: 'embeddinggemma-300M-Q8_0.gguf',
  sha256: 'b5ce9d77a3fc4b3b39ccb5643c36777911cc4eb46a66962eadfa3f5f60490d63',
  sizeBytes: 333590944,
  runtime: Runtime.llamacpp,
  backends: [BackendOption.cpu4],
  vision: false,
  contextTokens: 2048,
  kind: ModelKind.embedding,
  kvBytesPerToken: 24 * 1 * 256 * 2 * 2,
);
