import '../models/shift.dart';
import '../utils/constants.dart';
import 'notification_plan.dart';

/// The shift the body should be working or preparing for at [now].
///
/// "Today's shift" is the wrong anchor around midnight: at 03:00 the user may
/// be halfway through yesterday's night shift, and at 21:00 after a day shift
/// what matters is tomorrow's 06:00 start, whose bedtime is tonight.
class ShiftFocus {
  /// Calendar day the focused shift belongs to.
  final DateTime date;

  /// Shift type; [AppConstants.shiftOff] when nothing needs preparing for.
  final String type;

  /// Real start and end of the focused work shift; null on an off rhythm.
  final DateTime? start;
  final DateTime? end;

  const ShiftFocus({
    required this.date,
    required this.type,
    this.start,
    this.end,
  });

  bool get isWork => start != null;

  bool inProgress(DateTime now) =>
      start != null && !now.isBefore(start!) && now.isBefore(end!);

  /// A tomorrow shift takes over once its bedtime is this close.
  static const Duration lookAhead = Duration(hours: 12);

  static ShiftFocus pick({
    required DateTime now,
    required Shift? Function(DateTime day) shiftFor,
    required ({String start, String end})? Function(Shift shift) timesFor,
    int sleepHours = NotificationPlanner.defaultSleepHours,
  }) {
    final today = DateTime(now.year, now.month, now.day);

    ShiftFocus? work(DateTime day) {
      final shift = shiftFor(day);
      if (shift == null || shift.type == AppConstants.shiftOff) return null;
      final times = timesFor(shift);
      if (times == null) return null;
      final start = _at(day, times.start);
      var end = _at(day, times.end);
      if (!end.isAfter(start)) end = end.add(const Duration(days: 1));
      return ShiftFocus(date: day, type: shift.type, start: start, end: end);
    }

    // Last night's shift stays in focus until the main sleep after it is
    // over: that sleep belongs to it, not to whatever comes next.
    final yesterday = work(today.subtract(const Duration(days: 1)));
    if (yesterday != null && yesterday.inProgress(now)) return yesterday;
    if (yesterday != null &&
        yesterday.type == AppConstants.shiftNight &&
        now.isBefore(NotificationPlanner.recoverySleepStart(yesterday.end!)
            .add(NotificationPlanner.mainSleepAfterNight(sleepHours)))) {
      return yesterday;
    }

    final current = work(today);
    if (current != null && now.isBefore(current.end!)) return current;

    final tomorrow = work(today.add(const Duration(days: 1)));
    if (tomorrow != null) {
      final bedtime = NotificationPlanner.bedtimeFor(
        shiftDate: tomorrow.date,
        shiftStart: tomorrow.start,
        type: tomorrow.type,
        sleepHours: sleepHours,
      );
      if (bedtime.difference(now) <= lookAhead) return tomorrow;
    }

    return ShiftFocus(date: today, type: AppConstants.shiftOff);
  }

  static DateTime _at(DateTime day, String hhmm) {
    final parts = hhmm.split(':');
    return DateTime(day.year, day.month, day.day, int.parse(parts[0]),
        int.parse(parts[1]));
  }
}
