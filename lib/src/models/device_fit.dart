import 'catalog.dart';

/// A model file bigger than this share of the phone's RAM is warned about
/// before it is imported (the user's own line); it is never blocked, since
/// the user knows their phone.
const double ramWarnShare = 0.55;

/// Whether a model file of [fileBytes] is likely too big for [ramMb].
bool exceedsRam(int fileBytes, int ramMb) =>
    fileBytes > ramMb * 1024 * 1024 * ramWarnShare;

/// Bytes [m] needs resident to run: its weights and the key and value
/// caches of its context. An imported LiteRT-LM bundle does not say what
/// its cache costs: its weights are all that can be counted.
int residentBytes(ModelSpec m) => switch (m.kvBytesPerToken) {
  final kv? => m.sizeBytes + kv * m.contextTokens,
  null => m.sizeBytes,
};

/// The model of [offered] to offer first on a phone with [totalRamMb] of
/// RAM, [availRamMb] of it free: the largest whose [fitFor] is
/// [Fit.comfortable], else the smallest that is [Fit.tight] (the closest to
/// fitting). Null when every
/// model is [Fit.tooBig], so a model the fit badge calls too big is never
/// the recommendation.
ModelSpec? recommendFor(
  List<ModelSpec> offered, {
  required int totalRamMb,
  required int availRamMb,
}) {
  final chat = [
    for (final m in offered)
      if (!m.experimental) m,
  ]..sort((a, b) => b.sizeBytes.compareTo(a.sizeBytes));
  Fit fit(ModelSpec m) =>
      fitFor(m, totalRamMb: totalRamMb, availRamMb: availRamMb);
  return chat.where((m) => fit(m) == Fit.comfortable).firstOrNull ??
      chat.where((m) => fit(m) == Fit.tight).lastOrNull;
}

/// The context to load a model with when its size is chosen at load: what
/// its file supports ([trainedTokens]), held to what the phone's RAM
/// ([totalRamMb]) can hold of its key and value caches beside the weights,
/// in steps of [contextStep]. It depends on the phone, not on the memory
/// free at the moment, so every load of a model asks for the same size.
/// The file's own size stands when nothing bounds it: the file does not
/// say what its cache costs, the RAM is not read yet, or the weights alone
/// fill the RAM (the fit badge calls that too big; the load itself fails).
int deviceContext({
  required int trainedTokens,
  required int? kvBytesPerToken,
  required int fileBytes,
  required int? totalRamMb,
}) {
  if (kvBytesPerToken == null || totalRamMb == null) return trainedTokens;
  final fits = (totalRamMb * 1024 * 1024 - fileBytes) ~/ kvBytesPerToken;
  if (fits < contextStep) return trainedTokens;
  final capped = fits < trainedTokens ? fits : trainedTokens;
  return capped - capped % contextStep;
}

/// Contexts chosen at load are sized in multiples of this many tokens.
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

/// [m]'s fit on a phone with [totalRamMb] of RAM, [availRamMb] of it free,
/// by its [residentBytes].
Fit fitFor(ModelSpec m, {required int totalRamMb, required int availRamMb}) {
  final bytes = residentBytes(m);
  if (exceedsRam(bytes, totalRamMb)) return Fit.tooBig;
  return bytes <= availRamMb * 1024 * 1024 ? Fit.comfortable : Fit.tight;
}
