import 'package:aithra/src/tools/builtin/calendar/calendar.dart';
import 'package:aithra/src/tools/builtin/reminders/reminders.dart';
import 'package:aithra/src/tools/schema.dart';
import 'package:aithra/src/tools/tool.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // A Tuesday.
  final now = DateTime(2026, 12, 8, 9);

  test('a day word is its date; a weekday is the next one after today', () {
    String of(String day, [DateTime? at]) => isoDay(dayOf(day, at ?? now));
    expect(of('today'), '2026-12-08');
    expect(of('tomorrow'), '2026-12-09');
    expect(of('wednesday'), '2026-12-09');
    expect(of('monday'), '2026-12-14');
    expect(of('tuesday'), '2026-12-15');
    expect(of('sunday', DateTime(2026, 12, 13)), '2026-12-20');
    expect(of('monday', DateTime(2026, 12, 13)), '2026-12-14');
    expect(of('friday', DateTime(2026, 12, 30)), '2027-01-01');
  });

  test('a date without its year is the next one', () {
    String? of(String date) => switch (dateOf(date, now)) {
      final d? => isoDay(d),
      _ => null,
    };
    expect(of('12-20'), '2026-12-20');
    expect(of('12-08'), '2026-12-08');
    expect(of('01-14'), '2027-01-14');
    expect(of('2027-02-09'), '2027-02-09');
    expect(of('02-29'), '2028-02-29');
    expect(of('02-30'), isNull);
    expect(of('02-09-2027'), isNull);
    expect(of('tomorrow'), '2026-12-09');
  });

  group('reminder time', () {
    DateTime? when(Map<String, Object?> args, {DateTime? current}) =>
        switch (settleReminderTime(args, now, current: current)) {
          Resolved(:final args) => reminderTime(args, now),
          _ => null,
        };

    test('a time alone is its next occurrence', () {
      expect(when({'time': '16:00'}), DateTime(2026, 12, 8, 16));
      expect(when({'time': '08:00'}), DateTime(2026, 12, 9, 8));
    });

    test('a day and time, or days from now at a time', () {
      expect(
        when({'day': 'friday', 'time': '09:00'}),
        DateTime(2026, 12, 11, 9),
      );
      expect(when({'in': 'P3D', 'time': '10:00'}), DateTime(2026, 12, 11, 10));
    });

    test('a wait from now', () {
      expect(when({'in': 'PT20M'}), DateTime(2026, 12, 8, 9, 20));
      expect(when({'in': 'PT1H30M'}), DateTime(2026, 12, 8, 10, 30));
      expect(when({'in': 'P7D'}), DateTime(2026, 12, 15, 9));
    });

    test(
      'a day without a time, no time, or one that passed is not guessed',
      () {
        expect(when({'day': 'friday'}), isNull);
        expect(when({}), isNull);
        expect(when({'day': 'today', 'time': '08:00'}), isNull);
      },
    );

    test('a change keeps the day or the time it does not name', () {
      final current = DateTime(2026, 12, 11, 9);
      expect(
        when({'time': '18:00'}, current: current),
        DateTime(2026, 12, 11, 18),
      );
      expect(
        when({'day': 'monday'}, current: current),
        DateTime(2026, 12, 14, 9),
      );
    });
  });

  test('an event ends by its end, its length or its last day', () {
    (DateTime, DateTime)? span(Map<String, Object?> a) =>
        eventSpan({'date': '2026-12-14', ...a});
    final nine = DateTime(2026, 12, 14, 9);
    expect(span({'start': '09:00'}), (nine, nine));
    expect(span({'start': '09:00', 'end': '17:00'}), (
      nine,
      DateTime(2026, 12, 14, 17),
    ));
    expect(span({'start': '09:00', 'length': 'PT1H30M'}), (
      nine,
      DateTime(2026, 12, 14, 10, 30),
    ));
    expect(span({'start': '22:00', 'end': '01:00'}), (
      DateTime(2026, 12, 14, 22),
      DateTime(2026, 12, 15, 1),
    ));
    expect(
      span({'start': '09:00', 'end': '12:00', 'last_date': '2026-12-16'}),
      (nine, DateTime(2026, 12, 16, 12)),
    );
    expect(span({}), isNull);
  });
}
