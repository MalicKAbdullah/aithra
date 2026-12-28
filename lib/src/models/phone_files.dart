import 'catalog.dart';

/// Which of the catalog's files are for this phone. A model can have one
/// file for most phones and another ([ModelSpec.otherwise]) for those the
/// first does not run on.
class PhoneFiles {
  const PhoneFiles({required this.gpu, required this.failed});

  /// The GPU, as its driver names it.
  final String gpu;

  /// Whether a file was tuned on this phone and no backend passed.
  final bool Function(ModelSpec) failed;

  /// Whether [m] can be expected to answer correctly here.
  bool runs(ModelSpec m) => !m.wrongOnGpus.any(gpu.contains) && !failed(m);

  /// [m], or the file that takes its place on this phone.
  ModelSpec pick(ModelSpec m) => switch (m.otherwise) {
    final id? when !runs(m) => pick(catalog.firstWhere((o) => o.id == id)),
    _ => m,
  };

  /// The chat models to offer, each with the file for this phone.
  List<ModelSpec> get chat => [
    for (final m in catalog)
      if (m.kind == ModelKind.chat &&
          m.replacedBy == null &&
          !catalog.any((o) => o.otherwise == m.id))
        pick(m),
  ];
}
