import 'catalog.dart';

/// A model whose weights take more than this share of the phone's RAM is
/// warned about before it is imported, and is not recommended; it is never
/// blocked, since the user knows their phone.
const double ramWarnShare = 0.55;

/// A recommended model's weights should be at most this share of RAM, so
/// the system, the KV cache and other apps keep the rest.
const double comfortableRamShare = 0.35;

/// Whether a model file of [fileBytes] is likely too big for [ramMb].
bool exceedsRam(int fileBytes, int ramMb) =>
    fileBytes > ramMb * 1024 * 1024 * ramWarnShare;

/// The most capable catalog chat model that fits [ramMb] comfortably: the
/// largest model is the most capable, so the first that fits; the smallest chat model when none does, as nothing smaller exists.
ModelSpec recommendFor(int ramMb) {
  final chat = [
    for (final m in catalog)
      if (m.kind == ModelKind.chat && !m.experimental) m,
  ]..sort((a, b) => b.sizeBytes.compareTo(a.sizeBytes));
  return chat.firstWhere(
    (m) => m.sizeBytes <= ramMb * 1024 * 1024 * comfortableRamShare,
    orElse: () => chat.last,
  );
}

/// The context to load an imported model with: what it was trained for,
/// held to what the phone's RAM can carry beside the weights, in steps of
/// [contextStep]. [kvBytesPerToken] null means the file does not say what
/// its cache costs, and the trained size is used as it stands.
int importContext({
  required int trainedTokens,
  required int? kvBytesPerToken,
  required int fileBytes,
  required int? ramMb,
}) {
  // Without the cache cost, or before the phone's RAM is read, the trained
  // size stands; loading waits for the RAM (see Assistant.prepare).
  if (kvBytesPerToken == null || ramMb == null) return trainedTokens;
  final room = ramMb * 1024 * 1024 * ramWarnShare - fileBytes;
  final fits = room <= 0 ? 0 : room ~/ kvBytesPerToken;
  final capped = fits < trainedTokens ? fits : trainedTokens;
  final stepped = capped - capped % contextStep;
  return stepped < contextStep ? contextStep : stepped;
}

/// Imported contexts are sized in multiples of this many tokens.
const int contextStep = 256;
