import 'dart:async';

import 'package:aithra/src/platform/native.dart';
import 'package:aithra/src/ui/screens/report_screen.dart';
import 'package:aithra/src/ui/aithra_type.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a long report fits a landscape phone, with its buttons on '
      'screen', (tester) async {
    // A Pixel 8 on its side.
    tester.view.physicalSize = const Size(2400, 1080);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: aithraTheme(Brightness.light),
        home: ReportScreen.lastCrash(
          native: NativeBridge(
            channel: const MethodChannel('fake'),
            events: StreamController<Object?>.broadcast().stream,
          ),
          report: List.filled(200, 'A RenderFlex overflowed.').join('\n'),
          onContinue: () {},
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('Continue').hitTestable(), findsOneWidget);
    expect(find.text('Aithra ran into a problem last time'), findsOneWidget);
  });
}
