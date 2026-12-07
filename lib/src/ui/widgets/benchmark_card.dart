import 'dart:ui' as ui;

import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../calibration/calibration.dart';
import '../../calibration/report.dart';
import '../../models/catalog.dart';
import '../../services.dart';
import '../aithra_type.dart';
import 'aithra_mark.dart';

/// What the shared benchmark card says: the phone, the model, the backend
/// that was chosen for it and that backend's measured speed. A figure the
/// speed test did not measure is null and shown as "—".
class BenchmarkFacts {
  const BenchmarkFacts({
    required this.device,
    required this.soc,
    required this.ram,
    required this.model,
    required this.backend,
    required this.decodeTps,
    required this.prefillTps,
    required this.ttftSeconds,
    required this.peakRamMb,
  });

  /// The facts of [calibration]'s chosen backend on the phone described by
  /// [device] (see NativeChannels `device.info`), or null when no backend
  /// was chosen.
  static BenchmarkFacts? of({
    required Map<String, Object?> device,
    required String modelName,
    required Calibration calibration,
  }) {
    final chosen = calibration.chosenBackend;
    if (chosen == null) return null;
    final r = calibration.results.firstWhere((r) => r.backendId == chosen);
    String s(String k) => '${device[k] ?? '?'}';
    final ramMb = device['totalRamMb'] as int?;
    return BenchmarkFacts(
      device: '${s('manufacturer')} ${s('model')}',
      soc: '${s('socManufacturer')} ${s('socModel')}',
      ram: ramMb == null ? '?' : '${(ramMb / 1024).toStringAsFixed(1)} GB',
      model: modelName,
      backend: BackendOption.byId(chosen).label,
      decodeTps: r.speed?.decodeTps,
      prefillTps: r.speed?.prefillTps,
      ttftSeconds: r.speed?.ttftMs == null ? null : r.speed!.ttftMs! / 1000,
      peakRamMb: r.speed?.peakRssMb ?? r.loadPeakRssMb,
    );
  }

  final String device;
  final String soc;
  final String ram;
  final String model;
  final String backend;
  final double? decodeTps;
  final double? prefillTps;
  final double? ttftSeconds;
  final double? peakRamMb;

  /// The figures as (label, value) pairs for the card.
  List<(String, String)> get figures => [
    ('Decode', '${fmt(decodeTps)} tok/s'),
    ('Prefill', '${fmt(prefillTps, digits: 0)} tok/s'),
    (
      'First word',
      ttftSeconds == null ? '—' : '${fmt(ttftSeconds, digits: 2)} s',
    ),
    ('Peak RAM', peakRamMb == null ? '—' : '${fmt(peakRamMb, digits: 0)} MB'),
  ];
}

const Color _ink = Color(0xFF17120F);
const Color _paper = Color(0xFFF6EFE8);

/// The branded card, drawn in its own fixed colours so the shared image
/// looks the same in either theme.
class BenchmarkCard extends StatelessWidget {
  const BenchmarkCard(this.facts, {super.key});

  final BenchmarkFacts facts;

  @override
  Widget build(BuildContext context) {
    final muted = _paper.withValues(alpha: 0.6);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: _ink,
        borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        border: Border.all(color: aithraBrand.withValues(alpha: 0.6)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const AithraMark(size: 32),
                const SizedBox(width: AppSpacing.smd),
                Text('Aithra', style: AithraType.h2.copyWith(color: _paper)),
              ],
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(facts.device, style: AithraType.title.copyWith(color: _paper)),
            const SizedBox(height: 2),
            Text(
              '${facts.soc} · ${facts.ram} RAM',
              style: AithraType.bodySmall.copyWith(color: muted),
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              '${facts.model} · ${facts.backend}',
              style: AithraType.bodySmall.copyWith(color: aithraBrand),
            ),
            const SizedBox(height: AppSpacing.md),
            Wrap(
              spacing: AppSpacing.lg,
              runSpacing: AppSpacing.md,
              children: [
                for (final (label, value) in facts.figures)
                  SizedBox(
                    width: 130,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          label,
                          style: AithraType.caption.copyWith(color: muted),
                        ),
                        Text(
                          value,
                          style: AithraType.number.copyWith(
                            color: _paper,
                            fontSize: 18,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              'Runs fully offline on this phone',
              style: AithraType.caption.copyWith(color: muted),
            ),
          ],
        ),
      ),
    );
  }
}

/// Previews [facts] as the card and shares it as a PNG through Android's
/// share sheet.
Future<void> showBenchmarkShare(BuildContext context, BenchmarkFacts facts) {
  final native = context.services.native;
  final boundary = GlobalKey();
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.gutter),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            RepaintBoundary(key: boundary, child: BenchmarkCard(facts)),
            const SizedBox(height: AppSpacing.md),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                icon: const Icon(Icons.ios_share_rounded, size: 18),
                label: const Text('Share'),
                onPressed: () async {
                  final render =
                      boundary.currentContext!.findRenderObject()!
                          as RenderRepaintBoundary;
                  final image = await render.toImage(pixelRatio: 3);
                  final data = await image.toByteData(
                    format: ui.ImageByteFormat.png,
                  );
                  image.dispose();
                  await native.shareImage(
                    data!.buffer.asUint8List(),
                    'Aithra benchmark',
                  );
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
