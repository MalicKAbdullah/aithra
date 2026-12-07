import 'catalog.dart';

/// A model file bigger than this share of the phone's RAM is warned about
/// before it is imported (the user's own line); it is never blocked, since
/// the user knows their phone.
const double ramWarnShare = 0.55;

/// Whether a model file of [fileBytes] is likely too big for [ramMb].
bool exceedsRam(int fileBytes, int ramMb) =>
    fileBytes > ramMb * 1024 * 1024 * ramWarnShare;

/// Bytes [m] needs resident to run: its weights and the key and value
/// caches of its context; null when the catalog does not know the cache
/// cost, so its footprint cannot be judged.
int? residentBytes(ModelSpec m) => switch (m.kvBytesPerToken) {
  final kv? => m.sizeBytes + kv * m.contextTokens,
  null => null,
};

/// The most capable catalog chat model that fits in the memory the phone
/// has free right now ([availRamMb]): the largest whose known
/// [residentBytes] fit; the smallest chat model when none does, as nothing
/// smaller exists.
ModelSpec recommendFor(int availRamMb) {
  final chat = [
    for (final m in catalog)
      if (m.kind == ModelKind.chat && !m.experimental) m,
  ]..sort((a, b) => b.sizeBytes.compareTo(a.sizeBytes));
  final free = availRamMb * 1024 * 1024;
  for (final m in chat) {
    if (residentBytes(m) case final bytes? when bytes <= free) return m;
  }
  return chat.last;
}

/// The context to load an imported model with: what it was trained for,
/// held to what the phone's free memory ([availRamMb]) can carry beside the
/// weights, in steps of [contextStep]. [kvBytesPerToken] null means the file
/// does not say what its cache costs, and the trained size is used as it
/// stands; so it is before the free memory has been read.
int importContext({
  required int trainedTokens,
  required int? kvBytesPerToken,
  required int fileBytes,
  required int? availRamMb,
}) {
  if (kvBytesPerToken == null || availRamMb == null) return trainedTokens;
  final room = availRamMb * 1024 * 1024 - fileBytes;
  final fits = room <= 0 ? 0 : room ~/ kvBytesPerToken;
  final capped = fits < trainedTokens ? fits : trainedTokens;
  final stepped = capped - capped % contextStep;
  return stepped < contextStep ? contextStep : stepped;
}

/// Imported contexts are sized in multiples of this many tokens.
const int contextStep = 256;

/// How a model sits in this phone's memory.
enum Fit {
  /// Its resident size fits in the memory free right now.
  comfortable,

  /// It is within what the phone can hold but not in the memory free right
  /// now: other apps would have to give some back.
  tight,

  /// Past [ramWarnShare] of the phone's RAM.
  tooBig,
}

/// [m]'s fit on a phone with [totalRamMb] of RAM, [availRamMb] of it free:
/// by its [residentBytes] when the catalog knows its cache cost, by its file
/// size otherwise.
Fit fitFor(ModelSpec m, {required int totalRamMb, required int availRamMb}) {
  final bytes = residentBytes(m) ?? m.sizeBytes;
  if (exceedsRam(bytes, totalRamMb)) return Fit.tooBig;
  return bytes <= availRamMb * 1024 * 1024 ? Fit.comfortable : Fit.tight;
}
