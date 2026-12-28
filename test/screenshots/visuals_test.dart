// Renders every kind of visual answer from the real widgets, light and dark,
// laid out like the design, and the hard cases:
//
//   VISUALS_DIR=/path/to/dir flutter test test/screenshots/visuals_test.dart
//
// Without VISUALS_DIR the scenarios are skipped.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:aithra/src/ui/aithra_type.dart';
import 'package:aithra/src/ui/widgets/markdown_view.dart';
import 'package:aithra/src/ui/widgets/visual_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'visual_samples.dart';

final String? _outDir = Platform.environment['VISUALS_DIR'];
final _rootKey = GlobalKey();

/// The test engine draws a glyph the app's font lacks as missing, where a
/// phone takes it from its own fonts. With VISUALS_SCRIPT set, a system font
/// that has the script stands in for the app's, to check its layout:
///
///   VISUALS_SCRIPT=1 VISUALS_DIR=out flutter test test/screenshots/visuals_test.dart --plain-name urdu
final _otherScript = Platform.environment['VISUALS_SCRIPT'] != null;

Future<void> _loadFonts() async {
  final manifest =
      jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
  for (final f in manifest.cast<Map<String, Object?>>()) {
    final family = f['family']! as String;
    final loader = FontLoader(family);
    if (_otherScript && family == AithraType.body.fontFamily) {
      final file = File('/System/Library/Fonts/Supplemental/Arial Unicode.ttf');
      loader.addFont(
        Future.value(ByteData.sublistView(file.readAsBytesSync())),
      );
    } else {
      for (final a in (f['fonts']! as List).cast<Map<String, Object?>>()) {
        loader.addFont(rootBundle.load(a['asset']! as String));
      }
    }
    await loader.load();
  }
}

Widget _article(BuildContext context, Sample s) {
  final c = VisualColors.of(context);
  final theme = Theme.of(context);
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Align(
        alignment: Alignment.centerRight,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          decoration: BoxDecoration(
            color: c.chip,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(
            s.ask,
            style: AithraType.body.copyWith(color: theme.colorScheme.onSurface),
          ),
        ),
      ),
      const SizedBox(height: 12),
      MarkdownView(
        s.reply,
        caret: s.streaming ? kAlwaysCompleteAnimation : null,
      ),
    ],
  );
}

/// One picture of [samples] in [columns] columns of [width].
Future<void> _sheet(
  WidgetTester tester,
  String name,
  List<Sample> samples,
  Brightness brightness, {
  double width = 360,
  int columns = 4,
  double textScale = 1,
}) async {
  final page = width * columns + 40 * (columns - 1) + 80;
  tester.view
    ..physicalSize = Size(page, 6000)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: aithraTheme(brightness),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        backgroundColor: brightness == Brightness.light
            ? const Color(0xFFF6F7F9)
            : const Color(0xFF0E1014),
        body: SingleChildScrollView(
          child: RepaintBoundary(
            key: _rootKey,
            child: Material(
              color: brightness == Brightness.light
                  ? const Color(0xFFF6F7F9)
                  : const Color(0xFF0E1014),
              child: Padding(
                padding: const EdgeInsets.all(40),
                child: Builder(
                  builder: (context) => Column(
                    children: [
                      for (var i = 0; i < samples.length; i += columns)
                        Padding(
                          padding: EdgeInsets.only(top: i == 0 ? 0 : 36),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 40,
                            children: [
                              for (var j = i; j < i + columns; j++)
                                SizedBox(
                                  width: width,
                                  child: j < samples.length
                                      ? _article(context, samples[j])
                                      : null,
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 100));
  expect(tester.takeException(), isNull);
  await tester.runAsync(() async {
    final boundary =
        _rootKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1.5);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$_outDir/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(data!.buffer.asUint8List());
    image.dispose();
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadFonts);

  group('visuals', skip: _outDir == null ? 'set VISUALS_DIR' : null, () {
    for (final b in Brightness.values) {
      testWidgets('the eight ${b.name}', (tester) async {
        await _sheet(tester, 'built-${b.name}', designSamples, b);
      });
    }

    for (final (name, samples) in hardSamples) {
      // Cards on screens 320, 392 and 600 wide, and at each text size.
      for (final (width, scale) in [
        (280.0, 1.0),
        (280.0, 2.0),
        (352.0, 1.3),
        (560.0, 1.0),
      ]) {
        testWidgets('$name ${width.toInt()} x$scale', (tester) async {
          await _sheet(
            tester,
            'hard/$name-${width.toInt()}-${(scale * 10).toInt()}',
            samples,
            Brightness.light,
            width: width,
            textScale: scale,
          );
        });
      }
    }
  });
}
