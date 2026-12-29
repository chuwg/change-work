import 'package:change/models/daily_sleep.dart';
import 'package:change/models/shift.dart';
import 'package:change/models/sleep_record.dart';
import 'package:change/providers/health_provider.dart';
import 'package:change/services/ai_health_service.dart';
import 'package:change/services/shift_focus.dart';
import 'package:change/utils/constants.dart';
import 'package:flutter_test/flutter_test.dart';

/// 리듬: which shift the circadian guide follows, the phase it shows now, and
/// the score.
void main() {
  // Mon 28 Dec: evening, Tue 29: night, Wed 30: night, Thu 31: off,
  // Fri 1 Jan: day.
  final roster = <DateTime, String>{
    DateTime(2026, 12, 28): AppConstants.shiftEvening,
    DateTime(2026, 12, 29): AppConstants.shiftNight,
    DateTime(2026, 12, 30): AppConstants.shiftNight,
    DateTime(2026, 12, 31): AppConstants.shiftOff,
    DateTime(2027, 1, 1): AppConstants.shiftDay,
  };
  Shift? shiftFor(DateTime d) {
    final type = roster[DateTime(d.year, d.month, d.day)];
    return type == null ? null : Shift(id: '$d', date: d, type: type);
  }

  ({String start, String end})? timesFor(Shift s) {
    final t = AppConstants.defaultShiftTimes[s.type];
    return t == null ? null : (start: t['start']!, end: t['end']!);
  }

  ShiftFocus focusAt(DateTime now) =>
      ShiftFocus.pick(now: now, shiftFor: shiftFor, timesFor: timesFor);

  group('which shift the guide follows', () {
    test('03:00 inside last night\'s shift follows that shift', () {
      final f = focusAt(DateTime(2026, 12, 30, 3));
      expect(f.type, AppConstants.shiftNight);
      expect(f.date, DateTime(2026, 12, 29));
      expect(f.inProgress(DateTime(2026, 12, 30, 3)), isTrue);
    });

    test('after it ends, today\'s own shift takes over', () {
      final f = focusAt(DateTime(2026, 12, 30, 8));
      expect(f.date, DateTime(2026, 12, 30));
      expect(f.inProgress(DateTime(2026, 12, 30, 8)), isFalse);
    });

    test('an off day hands over to tomorrow once its bedtime is near', () {
      // Fri 06:00 day shift → bedtime Thu 22:00.
      expect(focusAt(DateTime(2026, 12, 31, 8)).type, AppConstants.shiftOff);
      final evening = focusAt(DateTime(2026, 12, 31, 18));
      expect(evening.type, AppConstants.shiftDay);
      expect(evening.date, DateTime(2027, 1, 1));
    });
  });

  group('phase now', () {
    final service = AiHealthService();
    CircadianPhase phase(DateTime now) {
      final f = focusAt(now);
      final s = f.isWork
          ? ShiftSchedule.defaultForType(f.type)
          : ShiftSchedule.defaultForType(AppConstants.shiftOff);
      return service.phaseAt(now: now, focus: f, schedule: s);
    }

    test('working at 03:00 during a night shift', () {
      expect(phase(DateTime(2026, 12, 30, 3)), CircadianPhase.active);
    });

    test('03:00 before tonight\'s night shift is not "working"', () {
      // Mon was an evening shift (ended 22:00), Tue night starts 22:00.
      expect(phase(DateTime(2026, 12, 29, 3)), isNot(CircadianPhase.active));
    });

    test('pre-night sleep starts at 14:00 like the bedtime alert', () {
      expect(phase(DateTime(2026, 12, 29, 12)), CircadianPhase.drowsy);
      expect(phase(DateTime(2026, 12, 29, 14, 30)), CircadianPhase.sleep);
      expect(phase(DateTime(2026, 12, 29, 20, 30)), CircadianPhase.waking);
    });

    test('the night before a day shift is sleep time', () {
      expect(phase(DateTime(2026, 12, 31, 23)), CircadianPhase.sleep);
    });
  });

  group('recommended times', () {
    test('no nap row overlapping the pre-night sleep', () {
      final times = AiHealthService().getRecommendedSleepTimes(
        shiftType: AppConstants.shiftNight,
        schedule: ShiftSchedule.defaultForType(AppConstants.shiftNight),
      );
      expect(times['bedTime'], '14:00');
      expect(times['wakeTime'], '21:00');
      expect(times.containsKey('napTime'), isFalse);
    });

    test('an off day winds down at 23:00 and wakes after the goal', () {
      final s = ShiftSchedule.defaultForType(AppConstants.shiftOff,
          sleepHours: 8);
      expect(s.recommendedBedTimeStr, '23:00');
      expect(s.recommendedWakeTimeStr, '07:00');
    });

    test('the 24h guide marks the start of a night shift as working', () {
      final hours = AiHealthService().generatePhaseTimeline(
        shiftType: AppConstants.shiftNight,
        schedule: ShiftSchedule.defaultForType(AppConstants.shiftNight),
      );
      expect(hours[22]['phase'], CircadianPhase.active);
      expect(hours[23]['phase'], CircadianPhase.active);
    });
  });

  group('score', () {
    SleepRecord rec(DateTime bed, double hours, {int q = 4}) => SleepRecord(
          id: '$bed',
          date: DateTime(bed.add(Duration(minutes: (hours * 60).round())).year,
              bed.add(Duration(minutes: (hours * 60).round())).month,
              bed.add(Duration(minutes: (hours * 60).round())).day),
          bedTime: bed,
          wakeTime: bed.add(Duration(minutes: (hours * 60).round())),
          quality: q,
        );

    test('a rotating roster kept on time is not called irregular', () {
      // Day shifts: bed 22:00. Night shifts: sleep 08:00 after work.
      final records = [
        rec(DateTime(2026, 12, 1, 22), 7),
        rec(DateTime(2026, 12, 2, 22), 7),
        rec(DateTime(2026, 12, 4, 8), 7),
        rec(DateTime(2026, 12, 5, 8), 7),
      ];
      final days = DailySleep.groupByDay(records);
      String typeFor(DateTime d) =>
          d.day <= 3 ? AppConstants.shiftDay : AppConstants.shiftNight;
      expect(AiHealthService.bedtimeSpreadMinutes(days, typeFor), 0);
      expect(
        AiHealthService()
            .calculateCircadianScore(sleepDays: days, shiftTypeFor: typeFor),
        closeTo(95, 0.01),
      );
    });

    test('nights are compared within yesterday→today, not today alone', () {
      // Both end on a night-shift day: recovery sleep after a night shift and
      // the normal night before a first night shift.
      final days = DailySleep.groupByDay([
        rec(DateTime(2026, 12, 2, 7, 10), 5.5),
        rec(DateTime(2026, 12, 3, 7, 10), 5.5),
        rec(DateTime(2026, 12, 4, 23, 50), 7.8),
        rec(DateTime(2026, 12, 7, 23, 50), 7.8),
      ]);
      String byDay(DateTime d) => 'night';
      String byPair(DateTime d) =>
          d.day <= 3 ? 'night>night' : 'evening>night';
      expect(AiHealthService.bedtimeSpreadMinutes(days, byDay),
          greaterThan(240));
      expect(AiHealthService.bedtimeSpreadMinutes(days, byPair), 0);
    });

    test('23:30 and 00:30 are an hour apart, not 23 hours', () {
      final days = DailySleep.groupByDay([
        rec(DateTime(2026, 12, 1, 23, 30), 7),
        rec(DateTime(2026, 12, 3, 0, 30), 7),
      ]);
      final spread = AiHealthService.bedtimeSpreadMinutes(days, (_) => 'day');
      expect(spread, closeTo(42.4, 0.5)); // sample sd of ±30 min
    });

    test('a nap counts toward the day, not as a short night', () {
      final days = DailySleep.groupByDay([
        rec(DateTime(2026, 12, 2, 8), 5.5),
        rec(DateTime(2026, 12, 2, 19), 1.5),
      ]);
      // 7h total meets a 7h goal (+20), quality 4 (+10).
      expect(AiHealthService().calculateCircadianScore(sleepDays: days), 80);
    });
  });
}
