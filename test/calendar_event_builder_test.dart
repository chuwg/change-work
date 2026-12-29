import 'package:change/models/shift.dart';
import 'package:change/services/calendar_sync_service.dart';
import 'package:flutter_test/flutter_test.dart';

Shift _shift(String type,
        {String? start, String? end, String? note, String? swap}) =>
    Shift(
      id: type,
      date: DateTime(2026, 9, 18),
      type: type,
      startTime: start,
      endTime: end,
      note: note,
      swapWith: swap,
    );

void main() {
  test('working shifts are all-day events with emoji and hours in the title', () {
    final e = CalendarEventBuilder.build(
        [_shift('night', start: '21:30', end: '07:00')]).single;
    expect(e.date, '2026-09-18');
    expect(e.title, '🌙 야간 21:30–07');
    expect(e.toMap().containsKey('start'), isFalse);
  });

  test('a shift without stored times falls back to the default times', () {
    expect(CalendarEventBuilder.build([_shift('day')]).single.title,
        '☀️ 주간 06–14');
    expect(CalendarEventBuilder.build([_shift('evening')]).single.title,
        '🌆 오후 14–22');
    expect(CalendarEventBuilder.build([_shift('night')]).single.title,
        '🌙 야간 22–06');
  });

  test('a training day is "📚 교육" with its hours', () {
    expect(CalendarEventBuilder.build([_shift('training')]).single.title,
        '📚 교육 09–18');
  });

  test('off days are "휴무" events by default', () {
    final e = CalendarEventBuilder.build([_shift('off')]).single;
    expect(e.title, '🏖️ 휴무');
  });

  test('off days can be left out, working days stay', () {
    final events = CalendarEventBuilder.build(
        [_shift('day'), _shift('off'), _shift('night')],
        includeOff: false);
    expect(events.map((e) => e.title),
        ['☀️ 주간 06–14', '🌙 야간 22–06']);
  });

  test('the shift note is carried over, empty notes are not', () {
    expect(
      CalendarEventBuilder.build([_shift('day', note: '김OO과 교대')]).single.note,
      '김OO과 교대',
    );
    expect(CalendarEventBuilder.build([_shift('day', note: '')]).single.note,
        isNull);
  });

  test('a swap goes into the event note, ahead of the memo', () {
    final e = CalendarEventBuilder.build(
        [_shift('night', swap: '김간호사', note: '화요일에 갚기')]).single;
    expect(e.note, '김간호사과(와) 근무 교환\n화요일에 갚기');
  });
}
