import 'device_fit.dart';

/// A picked model file, inspected before anything is copied.
class ImportCandidate {
  const ImportCandidate({
    required this.name,
    required this.sizeBytes,
    required this.error,
    required this.warning,
    required this.contextTokens,
    required this.details,
  });

  factory ImportCandidate.from(
    Map<String, Object?> m,
    int ramMb,
    int availRamMb,
  ) {
    final size = m['size']! as int;
    final gguf = m['gguf'] as Map?;
    final trained = gguf?['contextLength'] as int?;
    final kv = gguf?['kvBytesPerToken'] as int?;
    final context = trained == null
        ? null
        : importContext(
            trainedTokens: trained,
            kvBytesPerToken: kv,
            fileBytes: size,
            availRamMb: availRamMb,
          );
    final warn = exceedsRam(size, ramMb);
    final gb = (size / (1 << 30)).toStringAsFixed(1);
    return ImportCandidate(
      name: (gguf?['name'] as String?) ?? m['name']! as String,
      sizeBytes: size,
      error: m['error'] as String?,
      warning: warn
          ? 'This is $gb GB, more than ${(ramWarnShare * 100).round()}% of '
                "this phone's memory. It may be slow or be closed by Android."
          : null,
      contextTokens: context,
      details: [
        ?gguf?['sizeLabel'] as String?,
        ?gguf?['quant'] as String?,
        '$gb GB',
        if (context != null) '$context tokens of context',
      ].join(' · '),
    );
  }

  final String name;
  final int sizeBytes;

  /// Why the file cannot be imported; null when it can.
  final String? error;

  /// A reason to think twice, with "Import anyway"; never blocks.
  final String? warning;

  /// The context the model will be loaded with (GGUF files).
  final int? contextTokens;

  /// "7.6B · Q4_K_M · 4.4 GB · 8192 tokens of context".
  final String details;
}
