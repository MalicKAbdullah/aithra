import 'package:aithra/src/ui/aithra_type.dart';
import 'package:aithra/src/ui/widgets/greeting.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('with the keyboard up, the greeting scrolls instead of '
      'overflowing', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: aithraTheme(Brightness.light),
        home: Scaffold(
          body: Column(
            children: [
              // The space left above the composer with the keyboard open.
              SizedBox(
                height: 180,
                child: Greeting(
                  now: DateTime(2026, 12, 9, 21),
                  below: const SizedBox(height: 120),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Good evening'), findsOneWidget);
  });
}
