import 'package:flutter_test/flutter_test.dart';

import 'package:change/models/shift.dart';
import 'package:change/services/notification_plan.dart';
import 'package:change/utils/constants.dart';

/// Regression tests for the notification schedule.
///
/// The bugs these lock down were all "the notification fires, but for the
/// wrong shift or on the wrong day", which is invisible until a user misses
/// work — so the timing is asserted to the minute.
void main() {
  Shift shift(DateTime date, String type, {String? start}) => Shift(
        id: '$type-${date.toIso8601String()}',
        date: DateTime(date.year, date.month, date.day),
        type: type,
        startTime: start ??
            AppConstants.defaultShiftTimes[type]?['start'],
        endTime: AppConstants.defaultShiftTimes[type]?['end'],
      );

  /// Build a lookup from a day-offset -> shift type map, relative to [base].
  Shift? Function(DateTime) scheduleOf(
    DateTime base,
    Map<int, String> byOffset,
  ) {
    final byDate = <DateTime, Shift>{};
    byOffset.forEach((offset, type) {
      final date = DateTime(base.year, base.month, base.day + offset);
      byDate[date] = shift(date, type);
    });
    return (date) => byDate[DateTime(date.year, date.month, date.day)];
  }

  PlannedNotification? firstOfKind(
    List<PlannedNotification> plan,
    NotificationKind kind,
  ) =>
      plan.where((p) => p.kind == kind).firstOrNull;

  List<PlannedNotification> ofKind(
    List<PlannedNotification> plan,
    NotificationKind kind,
  ) =>
      plan.where((p) => p.kind == kind).toList();

  group('bedtime lands on the right calendar day', () {
    // The night-shift case is the one that used to fire a full day early.
    test('night shift (22:00) naps 19:30–21:00 on the shift day itself', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {0: AppConstants.shiftNight}),
        shiftEnabled: false,
      );

      final bedtime = firstOfKind(plan, NotificationKind.bedtime)!;
      expect(bedtime.time, DateTime(2026, 9, 5, 19, 30));
      expect(bedtime.body, contains('오늘 밤 야간근무'));
      expect(bedtime.body, contains('90분'));
      expect(bedtime.title, '낮잠 시간이에요');
    });

    test('day shift (06:00) sleeps at 22:00 the night before', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {1: AppConstants.shiftDay}),
        shiftEnabled: false,
      );

      final bedtime = ofKind(plan, NotificationKind.bedtime)
          .firstWhere((p) => p.body.contains('주간근무'));
      expect(bedtime.time, DateTime(2026, 9, 5, 22, 0));
      expect(bedtime.body, startsWith('내일'));
    });

    test('evening shift (14:00) sleeps at 06:00 on the shift day', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {1: AppConstants.shiftEvening}),
        shiftEnabled: false,
      );

      final bedtime = ofKind(plan, NotificationKind.bedtime)
          .firstWhere((p) => p.body.contains('오후근무'));
      expect(bedtime.time, DateTime(2026, 9, 6, 6, 0));
      expect(bedtime.body, startsWith('오늘'));
    });

    test('off day winds down at 23:00 the evening before', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {1: AppConstants.shiftOff}),
        shiftEnabled: false,
      );

      final bedtime = ofKind(plan, NotificationKind.bedtime)
          .firstWhere((p) => p.body.contains('휴무'));
      expect(bedtime.time, DateTime(2026, 9, 5, 23, 0));
      expect(bedtime.body, startsWith('내일'));
    });
  });

  group('night-shift nap alert', () {
    test('fires at noon on the shift day, not the day before', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {2: AppConstants.shiftNight}),
        shiftEnabled: false,
      );

      final nap = firstOfKind(plan, NotificationKind.preShiftNap)!;
      expect(nap.time, DateTime(2026, 9, 7, 12, 0));
    });

    test('is not scheduled for non-night shifts', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {
          1: AppConstants.shiftDay,
          2: AppConstants.shiftEvening,
          3: AppConstants.shiftOff,
        }),
        shiftEnabled: false,
      );

      expect(ofKind(plan, NotificationKind.preShiftNap), isEmpty);
    });
  });

  group('caffeine cutoff', () {
    test('is 6h before the matching bedtime', () {
      final now = DateTime(2026, 9, 5, 3, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {1: AppConstants.shiftDay}),
        shiftEnabled: false,
      );

      final cutoff = ofKind(plan, NotificationKind.caffeineCutoff)
          .firstWhere((p) => p.id == NotificationPlanner.caffeineBaseId + 1);
      expect(cutoff.time, DateTime(2026, 9, 5, 16, 0));
      expect(cutoff.body, contains('22:00'));
    });

    test('a night shift stops caffeine 6h before the sleep after it', () {
      // 22:00–06:00 → home and asleep by 07:00 → cutoff 01:00 mid-shift,
      // not before the short 19:30 nap.
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {0: AppConstants.shiftNight}),
        shiftEnabled: false,
      );
      final cutoff = ofKind(plan, NotificationKind.caffeineCutoff)
          .firstWhere((p) => p.id == NotificationPlanner.caffeineBaseId);
      expect(cutoff.time, DateTime(2026, 9, 6, 1, 0));
      expect(cutoff.body, contains('퇴근 후 07:00'));
    });

    test('is dropped when it has already passed', () {
      // Bedtime 22:00 -> cutoff 16:00, and it is already 17:00.
      final now = DateTime(2026, 9, 5, 17, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {1: AppConstants.shiftDay}),
        shiftEnabled: false,
      );

      expect(firstOfKind(plan, NotificationKind.bedtime), isNotNull);
      expect(
        ofKind(plan, NotificationKind.caffeineCutoff)
            .where((p) => p.id == NotificationPlanner.caffeineBaseId),
        isEmpty,
      );
    });
  });

  group('shift start reminders', () {
    test('fire minutesBefore ahead of the shift start', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {1: AppConstants.shiftDay}),
        sleepEnabled: false,
        minutesBefore: 90,
      );

      final reminder = firstOfKind(plan, NotificationKind.shiftStart)!;
      expect(reminder.time, DateTime(2026, 9, 6, 4, 30));
      expect(reminder.body, contains('주간 근무 06:00 시작'));
      expect(reminder.body, contains('90분'));
    });

    test('a shift whose reminder already passed does not burn a slot', () {
      // 06:00 day shift today: its 05:00 reminder is gone by 08:00, so all
      // seven slots must still be available to the following days.
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {
          for (int i = 0; i <= 7; i++) i: AppConstants.shiftDay,
        }),
        sleepEnabled: false,
      );

      final reminders = ofKind(plan, NotificationKind.shiftStart);
      expect(reminders, hasLength(NotificationPlanner.slots));
      // Slot 0 belongs to tomorrow, not to today's already-past shift.
      expect(reminders.first.id, NotificationPlanner.shiftBaseId);
      expect(reminders.first.time, DateTime(2026, 9, 6, 5, 0));
      // Ids are contiguous and unique.
      expect(
        reminders.map((r) => r.id).toSet(),
        {for (int i = 0; i < 7; i++) NotificationPlanner.shiftBaseId + i},
      );
    });

    test('off days are skipped and the next working day takes the slot', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {
          1: AppConstants.shiftOff,
          2: AppConstants.shiftOff,
          3: AppConstants.shiftNight,
        }),
        sleepEnabled: false,
      );

      final reminders = ofKind(plan, NotificationKind.shiftStart);
      expect(reminders, hasLength(1));
      expect(reminders.single.time, DateTime(2026, 9, 8, 21, 0));
    });

    test('reaches shifts in the following month', () {
      final now = DateTime(2026, 9, 28, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {5: AppConstants.shiftDay}),
        sleepEnabled: false,
      );

      final reminder = firstOfKind(plan, NotificationKind.shiftStart)!;
      expect(reminder.time, DateTime(2026, 10, 3, 5, 0));
    });
  });

  test('no off-day 23:00 bedtime while the last night shift is on', () {
    // Night 22:00–06:00 tonight, off tomorrow: tomorrow's "evening before"
    // bedtime would be 23:00 tonight, mid-shift.
    final now = DateTime(2026, 9, 5, 8, 0);
    final plan = NotificationPlanner.build(
      now: now,
      shiftFor: scheduleOf(now, {0: AppConstants.shiftNight}),
      shiftEnabled: false,
    );
    expect(
      plan.where((p) =>
          p.id == NotificationPlanner.bedtimeBaseId + 1 ||
          p.id == NotificationPlanner.caffeineBaseId + 1),
      isEmpty,
    );
    // Tonight's own nap and the 01:00 cutoff are still there.
    expect(plan.where((p) => p.id == NotificationPlanner.bedtimeBaseId),
        isNotEmpty);
    expect(plan.where((p) => p.id == NotificationPlanner.caffeineBaseId),
        isNotEmpty);
  });

  group('sleep goal setting', () {
    DateTime bedFor(String type, int sleepHours) {
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {1: type}),
        shiftEnabled: false,
        sleepHours: sleepHours,
      );
      return ofKind(plan, NotificationKind.bedtime)
          .firstWhere((p) => p.id == NotificationPlanner.bedtimeBaseId + 1)
          .time;
    }

    test('the default 7h keeps the old start − 8h timing', () {
      expect(NotificationPlanner.defaultSleepHours, 7);
      expect(bedFor(AppConstants.shiftDay, 7), DateTime(2026, 9, 5, 22, 0));
    });

    test('bedtime moves with the chosen sleep, caffeine follows', () {
      expect(bedFor(AppConstants.shiftDay, 6), DateTime(2026, 9, 5, 23, 0));
      expect(bedFor(AppConstants.shiftDay, 8), DateTime(2026, 9, 5, 21, 0));
      // A night shift's nap stays 90 min whatever the goal; the goal moves the
      // sleep after the shift instead.
      expect(bedFor(AppConstants.shiftNight, 9), DateTime(2026, 9, 6, 19, 30));

      final plan = NotificationPlanner.build(
        now: DateTime(2026, 9, 5, 8, 0),
        shiftFor: scheduleOf(DateTime(2026, 9, 5), {1: AppConstants.shiftDay}),
        shiftEnabled: false,
        sleepHours: 8,
      );
      final cutoff = ofKind(plan, NotificationKind.caffeineCutoff).firstWhere(
          (p) => p.id == NotificationPlanner.caffeineBaseId + 1);
      expect(cutoff.time, DateTime(2026, 9, 5, 15, 0));
    });

    test('training stays capped at 23:00 even with a short goal', () {
      expect(bedFor(AppConstants.shiftTraining, 6), DateTime(2026, 9, 5, 23, 0));
      expect(bedFor(AppConstants.shiftTraining, 9), DateTime(2026, 9, 5, 23, 0));
    });

    test('an off day stays at 23:00 whatever the goal', () {
      expect(bedFor(AppConstants.shiftOff, 9), DateTime(2026, 9, 5, 23, 0));
    });
  });

  group('bedtime reminder lead', () {
    List<PlannedNotification> planWith(int lead,
            {int hour = 8, int minute = 0}) =>
        NotificationPlanner.build(
          now: DateTime(2026, 9, 5, hour, minute),
          shiftFor: scheduleOf(
              DateTime(2026, 9, 5), {1: AppConstants.shiftDay}),
          shiftEnabled: false,
          bedtimeLeadMinutes: lead,
        );
    PlannedNotification bedtimeOf(List<PlannedNotification> plan) =>
        ofKind(plan, NotificationKind.bedtime)
            .firstWhere((p) => p.id == NotificationPlanner.bedtimeBaseId + 1);

    test('default fires at the bedtime itself, as before', () {
      final b = bedtimeOf(planWith(0));
      expect(b.time, DateTime(2026, 9, 5, 22, 0));
      expect(b.title, '취침 시간이에요');
    });

    test('a lead moves only the reminder, the target stays 22:00', () {
      final b = bedtimeOf(planWith(30));
      expect(b.time, DateTime(2026, 9, 5, 21, 30));
      expect(b.title, '곧 취침 시간이에요');
      expect(b.body, startsWith('22:00 취침 목표예요'));
      final cutoff = ofKind(planWith(30), NotificationKind.caffeineCutoff)
          .firstWhere((p) => p.id == NotificationPlanner.caffeineBaseId + 1);
      expect(cutoff.time, DateTime(2026, 9, 5, 16, 0));
    });

    test('a night-shift nap says 낮잠', () {
      final plan = NotificationPlanner.build(
        now: DateTime(2026, 9, 5, 8, 0),
        shiftFor:
            scheduleOf(DateTime(2026, 9, 5), {0: AppConstants.shiftNight}),
        shiftEnabled: false,
        bedtimeLeadMinutes: 60,
      );
      final b = ofKind(plan, NotificationKind.bedtime).first;
      expect(b.time, DateTime(2026, 9, 5, 18, 30));
      expect(b.title, '곧 낮잠 시간이에요');
    });

    test('a reminder whose lead already passed is skipped', () {
      // 21:45: bedtime 22:00 is ahead, but the 21:30 reminder is gone.
      final plan = planWith(30, hour: 21, minute: 45).where((p) =>
          p.kind == NotificationKind.bedtime &&
          p.id == NotificationPlanner.bedtimeBaseId + 1);
      expect(plan, isEmpty);
    });

    test('labels', () {
      expect(NotificationPlanner.bedtimeLeadLabel(0), '취침 시각에');
      expect(NotificationPlanner.bedtimeLeadLabel(30), '취침 30분 전');
      expect(NotificationPlanner.bedtimeLeadLabel(60), '취침 1시간 전');
    });
  });

  group('training day', () {
    test('gets a departure reminder like a working shift', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {1: AppConstants.shiftTraining}),
        sleepEnabled: false,
      );

      final reminder = firstOfKind(plan, NotificationKind.shiftStart)!;
      expect(reminder.time, DateTime(2026, 9, 6, 8, 0));
      expect(reminder.body, startsWith('교육 09:00 시작'));
    });

    test('bedtime stays at 23:00 the evening before a 09:00 class', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {1: AppConstants.shiftTraining}),
        shiftEnabled: false,
      );

      final bedtime = ofKind(plan, NotificationKind.bedtime)
          .firstWhere((p) => p.id == NotificationPlanner.bedtimeBaseId + 1);
      expect(bedtime.time, DateTime(2026, 9, 5, 23, 0));
      expect(bedtime.body, contains('내일 교육'));
      final cutoff = ofKind(plan, NotificationKind.caffeineCutoff).firstWhere(
          (p) => p.id == NotificationPlanner.caffeineBaseId + 1);
      expect(cutoff.time, DateTime(2026, 9, 5, 17, 0));
    });

    test('an earlier class still gets start − 8h', () {
      final shiftDate = DateTime(2026, 9, 6);
      DateTime bed(int h, int m) => NotificationPlanner.bedtimeFor(
            shiftDate: shiftDate,
            shiftStart: DateTime(2026, 9, 6, h, m),
            type: AppConstants.shiftTraining,
          );
      expect(bed(6, 30), DateTime(2026, 9, 5, 22, 30));
      expect(bed(7, 0), DateTime(2026, 9, 5, 23, 0));
      expect(bed(10, 0), DateTime(2026, 9, 5, 23, 0));
    });

    test('the 23:00 cap is for training only, not a 09:00 day shift', () {
      expect(
        NotificationPlanner.bedtimeFor(
          shiftDate: DateTime(2026, 9, 6),
          shiftStart: DateTime(2026, 9, 6, 9, 0),
          type: AppConstants.shiftDay,
        ),
        DateTime(2026, 9, 6, 1, 0),
      );
    });

    test('is never treated as a night shift', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {0: AppConstants.shiftTraining}),
      );
      expect(ofKind(plan, NotificationKind.preShiftNap), isEmpty);
      expect(ofKind(plan, NotificationKind.recovery), isEmpty);
      expect(ofKind(plan, NotificationKind.drowsyCommute), isEmpty);
    });
  });

  group('settings toggles', () {
    test('shiftEnabled: false drops only the shift reminders', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {1: AppConstants.shiftDay}),
        shiftEnabled: false,
      );

      expect(ofKind(plan, NotificationKind.shiftStart), isEmpty);
      expect(ofKind(plan, NotificationKind.bedtime), isNotEmpty);
    });

    test('sleepEnabled: false drops sleep, caffeine and nap alerts', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {1: AppConstants.shiftNight}),
        sleepEnabled: false,
      );

      expect(ofKind(plan, NotificationKind.bedtime), isEmpty);
      expect(ofKind(plan, NotificationKind.caffeineCutoff), isEmpty);
      expect(ofKind(plan, NotificationKind.preShiftNap), isEmpty);
      expect(ofKind(plan, NotificationKind.shiftStart), isNotEmpty);
    });
  });

  group('night-shift recovery guide', () {
    test('fires 30 minutes after the night shift ends, the next morning', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {0: AppConstants.shiftNight}),
      );
      expect(firstOfKind(plan, NotificationKind.recovery)!.time,
          DateTime(2026, 9, 6, 6, 30));
    });

    test('covers the night shift that started yesterday and ends today', () {
      final now = DateTime(2026, 9, 5, 3, 0); // mid-shift
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {-1: AppConstants.shiftNight}),
      );
      expect(firstOfKind(plan, NotificationKind.recovery)!.time,
          DateTime(2026, 9, 5, 6, 30));
    });

    test('is not scheduled once it has passed', () {
      final now = DateTime(2026, 9, 5, 9, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {-1: AppConstants.shiftNight}),
      );
      expect(ofKind(plan, NotificationKind.recovery), isEmpty);
    });

    test('only follows night shifts', () {
      final now = DateTime(2026, 9, 5, 0, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {
          0: AppConstants.shiftDay,
          1: AppConstants.shiftEvening,
          2: AppConstants.shiftOff,
        }),
      );
      expect(ofKind(plan, NotificationKind.recovery), isEmpty);
    });

    test('advice depends on what comes next', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      String bodyFor(Map<int, String> schedule) => firstOfKind(
            NotificationPlanner.build(
                now: now, shiftFor: scheduleOf(now, schedule)),
            NotificationKind.recovery,
          )!
              .body;

      // Another night tonight: bank a full sleep.
      expect(
        bodyFor({0: AppConstants.shiftNight, 1: AppConstants.shiftNight}),
        contains('오늘 밤도 야간'),
      );
      // Evening shift the same afternoon: quick turnaround warning.
      expect(
        bodyFor({0: AppConstants.shiftNight, 1: AppConstants.shiftEvening}),
        contains('8시간 뒤 오후 근무'),
      );
      // Nothing soon: short sleep, reset to a normal night.
      expect(bodyFor({0: AppConstants.shiftNight}), contains('3~4시간'));
    });

    test('recoveryEnabled: false drops only the recovery guide', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {0: AppConstants.shiftNight}),
        recoveryEnabled: false,
      );
      expect(ofKind(plan, NotificationKind.recovery), isEmpty);
      expect(ofKind(plan, NotificationKind.shiftStart), isNotEmpty);
    });
  });

  group('drowsy commute alert', () {
    // Night shift 22:00 on Sep 5 → ends 06:00 on Sep 6.
    final shiftStart = DateTime(2026, 9, 5, 22, 0);
    final shiftEnd = DateTime(2026, 9, 6, 6, 0);
    SleepSpan span(DateTime start, DateTime end) => (start: start, end: end);

    test('fires 10 minutes after a night shift ends by default', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {0: AppConstants.shiftNight}),
      );

      final alert = firstOfKind(plan, NotificationKind.drowsyCommute)!;
      expect(alert.time, DateTime(2026, 9, 6, 6, 10));
      expect(alert.id, NotificationPlanner.drowsyBaseId);
      // Days ahead of the shift the nap has not happened yet: no claims
      // about hours slept, just the general warning.
      expect(alert.title, '퇴근길 졸음 체크');
      expect(alert.body, isNot(contains('수면')));
    });

    test('day and evening shifts get none', () {
      final now = DateTime(2026, 9, 5, 0, 30);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {
          0: AppConstants.shiftDay,
          1: AppConstants.shiftEvening,
          2: AppConstants.shiftOff,
        }),
      );
      expect(ofKind(plan, NotificationKind.drowsyCommute), isEmpty);
    });

    test("covers last night's shift until its alert time passes", () {
      final shifts = {-1: AppConstants.shiftNight};
      // After the shift ended but before the alert: still ahead.
      final before = DateTime(2026, 9, 6, 6, 5);
      final after = DateTime(2026, 9, 6, 6, 15);

      final early = NotificationPlanner.build(
          now: before, shiftFor: scheduleOf(before, shifts));
      expect(firstOfKind(early, NotificationKind.drowsyCommute)!.time,
          DateTime(2026, 9, 6, 6, 10));

      final late = NotificationPlanner.build(
          now: after, shiftFor: scheduleOf(after, shifts));
      expect(ofKind(late, NotificationKind.drowsyCommute), isEmpty);
    });

    test('the chosen offset moves it; the recovery guide stays after it', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      DateTime timeOf(int offset, NotificationKind kind, {bool on = true}) =>
          firstOfKind(
                  NotificationPlanner.build(
                    now: now,
                    shiftFor: scheduleOf(now, {0: AppConstants.shiftNight}),
                    drowsyEnabled: on,
                    drowsyOffsetMinutes: offset,
                  ),
                  kind)!
              .time;

      expect(timeOf(0, NotificationKind.drowsyCommute),
          DateTime(2026, 9, 6, 6, 0));
      expect(timeOf(0, NotificationKind.recovery), DateTime(2026, 9, 6, 6, 30));
      expect(timeOf(20, NotificationKind.recovery), DateTime(2026, 9, 6, 6, 30));
      // 30 would collide with the recovery guide, so the guide moves back.
      expect(timeOf(30, NotificationKind.drowsyCommute),
          DateTime(2026, 9, 6, 6, 30));
      expect(timeOf(30, NotificationKind.recovery), DateTime(2026, 9, 6, 6, 40));
      expect(timeOf(30, NotificationKind.recovery, on: false),
          DateTime(2026, 9, 6, 6, 30));
    });

    test('offset labels', () {
      expect(NotificationPlanner.drowsyOffsetLabel(0), '근무 끝날 때');
      expect(NotificationPlanner.drowsyOffsetLabel(20), '근무 끝나고 20분 뒤');
      expect(NotificationPlanner.drowsyOffsetOptions,
          contains(NotificationPlanner.defaultDrowsyOffset));
      expect(NotificationPlanner.drowsyOffsetOptions.every((m) => m >= 0),
          isTrue, reason: '퇴근 전 알림은 두지 않는다');
    });

    test('drowsyEnabled: false drops it and nothing else', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {0: AppConstants.shiftNight}),
        drowsyEnabled: false,
      );
      expect(ofKind(plan, NotificationKind.drowsyCommute), isEmpty);
      expect(ofKind(plan, NotificationKind.recovery), isNotEmpty);
    });

    test('no nap after a normal night: high, with the numbers', () {
      final risk = NotificationPlanner.drowsyRisk(
        now: DateTime(2026, 9, 5, 23, 0),
        shiftStart: shiftStart,
        shiftEnd: shiftEnd,
        nightInRow: 1,
        sleep: [span(DateTime(2026, 9, 4, 23, 0), DateTime(2026, 9, 5, 7, 0))],
      );

      expect(risk.level, DrowsyLevel.high);
      expect(risk.hoursAwake, 23);
      // Only 06:00–07:00 of that sleep falls in the 24h before 06:00.
      expect(risk.sleepLast24h, 1);
      final body = NotificationPlanner.drowsyBody(risk);
      expect(body, contains('최근 24시간 수면 1시간'));
      expect(body, contains('깨어 있은 지 23시간째'));
    });

    test('a full day sleep before the shift: only a caution', () {
      final risk = NotificationPlanner.drowsyRisk(
        now: DateTime(2026, 9, 5, 21, 0),
        shiftStart: shiftStart,
        shiftEnd: shiftEnd,
        nightInRow: 2,
        sleep: [span(DateTime(2026, 9, 5, 8, 0), DateTime(2026, 9, 5, 15, 30))],
      );

      expect(risk.level, DrowsyLevel.caution);
      expect(risk.sleepLast24h, 7.5);
      expect(NotificationPlanner.drowsyBody(risk), contains('야간 2일째'));
    });

    test('sleep is not judged before the pre-shift nap could have happened',
        () {
      final risk = NotificationPlanner.drowsyRisk(
        now: DateTime(2026, 9, 5, 10, 0),
        shiftStart: shiftStart,
        shiftEnd: shiftEnd,
        nightInRow: 1,
        sleep: [span(DateTime(2026, 9, 4, 23, 0), DateTime(2026, 9, 5, 7, 0))],
      );

      expect(risk.level, DrowsyLevel.caution);
      expect(risk.sleepLast24h, isNull);
      expect(risk.hoursAwake, isNull);
    });

    test('no sleep on record at all is unknown, not zero', () {
      final risk = NotificationPlanner.drowsyRisk(
        now: DateTime(2026, 9, 5, 23, 0),
        shiftStart: shiftStart,
        shiftEnd: shiftEnd,
        nightInRow: 1,
        sleep: const [],
      );
      expect(risk.level, DrowsyLevel.caution);
      expect(risk.sleepLast24h, isNull);
    });

    test('counts consecutive nights from the schedule', () {
      final now = DateTime(2026, 9, 5, 23, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {
          -2: AppConstants.shiftNight,
          -1: AppConstants.shiftNight,
          0: AppConstants.shiftNight,
        }),
      );
      expect(firstOfKind(plan, NotificationKind.drowsyCommute)!.body,
          contains('야간 3일째'));
    });

    test('12-hour night shifts say so', () {
      final risk = NotificationPlanner.drowsyRisk(
        now: DateTime(2026, 9, 5, 10, 0),
        shiftStart: DateTime(2026, 9, 5, 19, 0),
        shiftEnd: DateTime(2026, 9, 6, 7, 0),
        nightInRow: 1,
        sleep: const [],
      );
      expect(NotificationPlanner.drowsyBody(risk), contains('12시간 근무'));
    });
  });

  group('plan invariants', () {
    test('planner ids never touch notifications scheduled elsewhere', () {
      // A collision here silently cancelled the weekly report on every
      // reschedule.
      for (final id in NotificationPlanner.reservedIds) {
        expect(NotificationPlanner.allIds, isNot(contains(id)));
      }
    });

    test('no notification is ever scheduled in the past', () {
      final now = DateTime(2026, 9, 5, 13, 30);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {
          0: AppConstants.shiftNight,
          1: AppConstants.shiftNight,
          2: AppConstants.shiftDay,
          3: AppConstants.shiftOff,
          4: AppConstants.shiftEvening,
        }),
      );

      expect(plan, isNotEmpty);
      for (final p in plan) {
        expect(p.time.isAfter(now), isTrue,
            reason: '${p.kind.name} scheduled at ${p.time}, now is $now');
      }
    });

    test('ids are unique and owned by the planner', () {
      final now = DateTime(2026, 9, 5, 0, 30);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {
          for (int i = 0; i <= 10; i++)
            i: [
              AppConstants.shiftDay,
              AppConstants.shiftEvening,
              AppConstants.shiftNight,
              AppConstants.shiftOff,
            ][i % 4],
        }),
      );

      final ids = plan.map((p) => p.id).toList();
      expect(ids.toSet(), hasLength(ids.length), reason: 'duplicate ids');
      expect(NotificationPlanner.allIds.toSet().containsAll(ids), isTrue,
          reason: 'an id outside the cancelled ranges would never be cleared');
    });

    test('plan is ordered by time', () {
      final now = DateTime(2026, 9, 5, 0, 30);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: scheduleOf(now, {
          for (int i = 0; i <= 8; i++)
            i: i.isEven ? AppConstants.shiftNight : AppConstants.shiftDay,
        }),
      );

      for (int i = 1; i < plan.length; i++) {
        expect(plan[i].time.isBefore(plan[i - 1].time), isFalse);
      }
    });

    test('an empty schedule still plans the off-day wind-down only', () {
      final now = DateTime(2026, 9, 5, 8, 0);
      final plan = NotificationPlanner.build(
        now: now,
        shiftFor: (_) => null,
      );

      expect(ofKind(plan, NotificationKind.shiftStart), isEmpty);
      expect(ofKind(plan, NotificationKind.preShiftNap), isEmpty);
      expect(
        ofKind(plan, NotificationKind.bedtime).every(
          (p) => p.body.contains('휴무'),
        ),
        isTrue,
      );
    });
  });
}
