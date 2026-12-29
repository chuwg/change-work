import '../models/shift.dart';
import '../utils/constants.dart';
import '../utils/helpers.dart';

/// What a planned notification is for. Determines the channel it goes out on
/// and the label the diagnostics screen shows.
enum NotificationKind {
  /// "지금 출발하세요!" — fires [minutesBefore] ahead of a shift start.
  shiftStart,

  /// Recommended bedtime (or pre-night-shift nap) for a given shift.
  bedtime,

  /// Caffeine cutoff, 6h before the matching bedtime.
  caffeineCutoff,

  /// Noon heads-up on the day a night shift starts.
  preShiftNap,

  /// Shortly after a night shift ends: how to sleep and get the rhythm back,
  /// tailored to what comes next.
  recovery,

  /// Just before a night shift ends: how risky the drive home looks.
  drowsyCommute,
}

/// One stretch of sleep, as far as the drowsiness estimate cares.
typedef SleepSpan = ({DateTime start, DateTime end});

enum DrowsyLevel { high, caution }

/// How drowsy the commute after one night shift is likely to be.
///
/// [hoursAwake] and [sleepLast24h] are null when the sleep before the shift
/// is not on record yet — the plan is often built days ahead, and claiming
/// "you slept 1 hour" from a half-recorded day would be wrong.
class DrowsyRisk {
  final DrowsyLevel level;
  final double? hoursAwake;
  final double? sleepLast24h;
  final int nightInRow;
  final double shiftHours;

  const DrowsyRisk({
    required this.level,
    required this.hoursAwake,
    required this.sleepLast24h,
    required this.nightInRow,
    required this.shiftHours,
  });
}

/// One notification the app intends to have sitting in the OS queue.
class PlannedNotification {
  final int id;
  final NotificationKind kind;
  final DateTime time;
  final String title;
  final String body;

  const PlannedNotification({
    required this.id,
    required this.kind,
    required this.time,
    required this.title,
    required this.body,
  });

  @override
  String toString() => 'PlannedNotification($id, ${kind.name}, $time, $title)';
}

/// Works out *what* should be scheduled, without touching the OS.
///
/// Everything here is a pure function of [now] and the shift lookup, which is
/// what makes the schedule testable — and lets the settings screen show the
/// user the exact same list the scheduler is about to hand to the OS.
class NotificationPlanner {
  /// Notifications reserved per category. The OS keeps them queued while the
  /// app is closed, so this is also "how many days offline we cover".
  static const int slots = 7;

  /// How far ahead shift reminders may be pulled from.
  static const int lookaheadDays = 15;

  static const int shiftBaseId = 2000;
  static const int bedtimeBaseId = 1100;
  static const int preShiftBaseId = 4000;
  static const int caffeineBaseId = 5000;
  // 3000 (daily motivation) and 6000 (weekly report) are scheduled outside
  // the planner; everything in [allIds] gets cancelled on reschedule, so the
  // planner must never own them.
  static const int recoveryBaseId = 7000;
  static const int drowsyBaseId = 8000;

  /// Ids scheduled elsewhere that the planner must not collide with.
  static const List<int> reservedIds = [3000, 6000];

  /// Commute home before the recovery guide makes sense to read.
  static const Duration recoveryDelay = Duration(minutes: 30);

  /// When the drowsy alert fires, in minutes after the shift end — it is
  /// for the drive, so never before leaving. The default skips the end time
  /// itself, where the watch already says "근무 종료".
  static const List<int> drowsyOffsetOptions = [0, 10, 20, 30];
  static const int defaultDrowsyOffset = 10;

  /// The recovery guide never lands before (or on top of) the drowsy alert.
  static const Duration _recoveryAfterDrowsy = Duration(minutes: 10);

  static String drowsyOffsetLabel(int minutes) =>
      minutes <= 0 ? '근무 끝날 때' : '근무 끝나고 $minutes분 뒤';

  /// Sleep before a shift counts as on record only once the shift is this
  /// close; earlier, the pre-shift nap may simply not have happened yet.
  static const Duration _sleepSettled = Duration(hours: 2);

  /// Awake this long, reaction times drop to roughly a 0.05% blood alcohol
  /// level (Williamson & Feyer, 2000).
  static const double _awakeLimitHours = 17;

  /// Under this much sleep in a day, crash risk climbs steeply (AAA
  /// Foundation, 2016).
  static const double _shortSleepHours = 5;

  /// How long the user wants to sleep before a shift; chosen in settings.
  static const List<int> sleepHourOptions = [6, 7, 8, 9];
  static const int defaultSleepHours = 7;

  /// Getting ready after waking, on top of the sleep itself.
  static const Duration _prepTime = Duration(hours: 1);

  /// Around a night shift the day's sleep is split: the main sleep right after
  /// the shift and a nap of at most this long before the next one. Together
  /// they still make the sleep goal.
  static const Duration nightNap = Duration(minutes: 90);

  /// The main sleep after a night shift: the goal minus the pre-shift nap.
  static Duration mainSleepAfterNight(int sleepHours) =>
      Duration(hours: sleepHours) - nightNap;

  /// When the main sleep after a night shift ending at [end] begins: the same
  /// hour as the prep before a shift, spent getting home and winding down.
  static DateTime recoverySleepStart(DateTime end) => end.add(_prepTime);

  /// How long before the target bedtime its reminder fires; chosen in settings.
  static const List<int> bedtimeLeadOptions = [0, 15, 30, 60];
  static const int defaultBedtimeLead = 0;

  static String bedtimeLeadLabel(int minutes) => switch (minutes) {
        0 => '취침 시각에',
        60 => '취침 1시간 전',
        _ => '취침 $minutes분 전',
      };

  /// How long before bedtime caffeine should stop.
  static const Duration _caffeineWindow = Duration(hours: 6);

  /// Every notification id this planner owns, so callers can clear the old
  /// generation before scheduling a new one.
  static List<int> get allIds => <int>[
        for (int i = 0; i < slots; i++) ...<int>[
          shiftBaseId + i,
          bedtimeBaseId + i,
          preShiftBaseId + i,
          caffeineBaseId + i,
          recoveryBaseId + i,
          drowsyBaseId + i,
        ],
      ];

  /// Build the notification plan for the next [lookaheadDays].
  ///
  /// [shiftFor] is called with midnight-normalised dates and should return the
  /// shift on that day, or null when there is none.
  static List<PlannedNotification> build({
    required DateTime now,
    required Shift? Function(DateTime date) shiftFor,
    bool shiftEnabled = true,
    bool sleepEnabled = true,
    bool recoveryEnabled = true,
    bool drowsyEnabled = true,
    int drowsyOffsetMinutes = defaultDrowsyOffset,
    int minutesBefore = 60,
    int sleepHours = defaultSleepHours,
    int bedtimeLeadMinutes = defaultBedtimeLead,
    List<SleepSpan> sleep = const [],
  }) {
    final today = DateTime(now.year, now.month, now.day);
    final plan = <PlannedNotification>[];

    if (shiftEnabled) {
      // Slots are handed out in date order and only to shifts whose reminder
      // is still ahead of us, so a shift that already started today does not
      // burn one of the seven.
      int slot = 0;
      for (int i = 0; i < lookaheadDays && slot < slots; i++) {
        final date = today.add(Duration(days: i));
        final shift = shiftFor(date);
        if (shift == null || shift.type == AppConstants.shiftOff) continue;

        final start = _atTime(date, shift.startTime);
        if (start == null) continue;

        final remindAt = start.subtract(Duration(minutes: minutesBefore));
        if (!remindAt.isAfter(now)) continue;

        plan.add(PlannedNotification(
          id: shiftBaseId + slot,
          kind: NotificationKind.shiftStart,
          time: remindAt,
          title: '지금 출발하세요!',
          body: '${AppHelpers.getShiftDisplayName(shift.type)} ${_hhmm(start)} 시작 '
              '· 이동 시간 $minutesBefore분',
        ));
        slot++;
      }
    }

    if (sleepEnabled) {
      // Slot i covers the shift on today+i. Times are derived from that shift,
      // so slot 0 still covers a night shift that starts tonight.
      for (int i = 0; i < slots; i++) {
        final shiftDate = today.add(Duration(days: i));
        final shift = shiftFor(shiftDate);
        final type = shift?.type ?? AppConstants.shiftOff;
        final start = type == AppConstants.shiftOff
            ? null
            : _atTime(shiftDate, shift?.startTime);

        final bedtime =
            bedtimeFor(
                shiftDate: shiftDate,
                shiftStart: start,
                type: type,
                sleepHours: sleepHours);

        // The off-day 23:00 after a last night shift falls inside that shift:
        // the user is at work, and the sleep that matters is the one after it.
        final prev = shiftFor(shiftDate.subtract(const Duration(days: 1)));
        final prevStart = (prev == null || prev.type == AppConstants.shiftOff)
            ? null
            : _atTime(shiftDate.subtract(const Duration(days: 1)),
                prev.startTime);
        var prevEnd = prevStart == null
            ? null
            : _atTime(shiftDate.subtract(const Duration(days: 1)),
                prev!.endTime);
        if (prevStart != null && prevEnd != null && !prevEnd.isAfter(prevStart)) {
          prevEnd = prevEnd.add(const Duration(days: 1));
        }
        final duringWork = prevStart != null &&
            prevEnd != null &&
            !bedtime.isBefore(prevStart) &&
            bedtime.isBefore(prevEnd);

        if (bedtime.isAfter(now) && !duringWork) {
          // A bedtime landing on the shift day itself (night/evening shifts)
          // must not say "내일".
          final onShiftDay = _isSameDay(bedtime, shiftDate);
          final when = onShiftDay ? '오늘' : '내일';
          final nap = type == AppConstants.shiftNight;
          final remindAt =
              bedtime.subtract(Duration(minutes: bedtimeLeadMinutes));

          if (remindAt.isAfter(now)) {
            plan.add(PlannedNotification(
              id: bedtimeBaseId + i,
              kind: NotificationKind.bedtime,
              time: remindAt,
              title: bedtimeLeadMinutes == 0
                  ? (nap ? '낮잠 시간이에요' : '취침 시간이에요')
                  : (nap ? '곧 낮잠 시간이에요' : '곧 취침 시간이에요'),
              body: bedtimeLeadMinutes == 0
                  ? _bedtimeBody(type, when)
                  : '${_hhmm(bedtime)} ${nap ? '낮잠' : '취침'} 목표예요. '
                      '지금부터 조명과 화면을 줄이고 잠자리를 준비하세요',
            ));
          }

          if (!nap) {
            final cutoff = bedtime.subtract(_caffeineWindow);
            if (cutoff.isAfter(now)) {
              plan.add(PlannedNotification(
                id: caffeineBaseId + i,
                kind: NotificationKind.caffeineCutoff,
                time: cutoff,
                title: '카페인 마감 시간',
                body: '목표 취침 ${_hhmm(bedtime)} 기준, 지금부터 카페인을 피하세요',
              ));
            }
          }
        }

        // A night shift's caffeine matters for the main sleep after it, not
        // for the short nap before it: stop 6h before that sleep, mid-shift.
        if (type == AppConstants.shiftNight && start != null) {
          var end = _atTime(shiftDate, shift?.endTime);
          if (end != null) {
            if (!end.isAfter(start)) end = end.add(const Duration(days: 1));
            final sleepAt = recoverySleepStart(end);
            final cutoff = sleepAt.subtract(_caffeineWindow);
            if (cutoff.isAfter(now)) {
              plan.add(PlannedNotification(
                id: caffeineBaseId + i,
                kind: NotificationKind.caffeineCutoff,
                time: cutoff,
                title: '카페인 마감 시간',
                body: '퇴근 후 ${_hhmm(sleepAt)} 수면 기준, 지금부터 카페인을 피하세요',
              ));
            }
          }
        }

        if (type == AppConstants.shiftNight) {
          final noon =
              DateTime(shiftDate.year, shiftDate.month, shiftDate.day, 12, 0);
          if (noon.isAfter(now)) {
            plan.add(PlannedNotification(
              id: preShiftBaseId + i,
              kind: NotificationKind.preShiftNap,
              time: noon,
              title: '오늘 밤 야간근무 준비',
              body: '오늘 수면은 합계 $sleepHours시간 이상이 목표예요. '
                  '${_hhmm(bedtime)}에 90분 이내 낮잠을 더하세요',
            ));
          }
        }
      }
    }

    if (recoveryEnabled) {
      // Starts at yesterday: a night shift that began yesterday ends this
      // morning, and that is exactly the one whose guide is still ahead.
      int slot = 0;
      for (int i = -1; i < lookaheadDays && slot < slots; i++) {
        final date = today.add(Duration(days: i));
        final shift = shiftFor(date);
        if (shift == null || shift.type != AppConstants.shiftNight) continue;

        final start = _atTime(date, shift.startTime);
        var end = _atTime(date, shift.endTime);
        if (start == null || end == null) continue;
        if (!end.isAfter(start)) end = end.add(const Duration(days: 1));

        var remindAt = end.add(recoveryDelay);
        final drowsyAt = end.add(Duration(minutes: drowsyOffsetMinutes));
        if (drowsyEnabled && !remindAt.isAfter(drowsyAt)) {
          remindAt = drowsyAt.add(_recoveryAfterDrowsy);
        }
        if (!remindAt.isAfter(now)) continue;

        final endDay = DateTime(end.year, end.month, end.day);
        final next = _nextWorkingShift(end, endDay, shiftFor);

        plan.add(PlannedNotification(
          id: recoveryBaseId + slot,
          kind: NotificationKind.recovery,
          time: remindAt,
          title: '야간근무 수고했어요',
          body: recoveryBody(end: end, next: next, sleepHours: sleepHours),
        ));
        slot++;
      }
    }

    if (drowsyEnabled) {
      // From yesterday, like the recovery guide: last night's shift ends this
      // morning.
      int slot = 0;
      for (int i = -1; i < lookaheadDays && slot < slots; i++) {
        final date = today.add(Duration(days: i));
        final shift = shiftFor(date);
        if (shift == null || shift.type != AppConstants.shiftNight) continue;

        final start = _atTime(date, shift.startTime);
        var end = _atTime(date, shift.endTime);
        if (start == null || end == null) continue;
        if (!end.isAfter(start)) end = end.add(const Duration(days: 1));

        final remindAt = end.add(Duration(minutes: drowsyOffsetMinutes));
        if (!remindAt.isAfter(now)) continue;

        int nightInRow = 1;
        while (nightInRow < 7 &&
            shiftFor(date.subtract(Duration(days: nightInRow)))?.type ==
                AppConstants.shiftNight) {
          nightInRow++;
        }

        final risk = drowsyRisk(
          now: now,
          shiftStart: start,
          shiftEnd: end,
          nightInRow: nightInRow,
          sleep: sleep,
        );
        plan.add(PlannedNotification(
          id: drowsyBaseId + slot,
          kind: NotificationKind.drowsyCommute,
          time: remindAt,
          title: risk.level == DrowsyLevel.high ? '퇴근길 졸음 위험이 높아요' : '퇴근길 졸음 체크',
          body: drowsyBody(risk),
        ));
        slot++;
      }
    }

    plan.sort((a, b) => a.time.compareTo(b.time));
    return plan;
  }

  /// Drowsiness for the drive home after a shift from [shiftStart] to
  /// [shiftEnd], judged from [sleep] when the pre-shift sleep is settled.
  static DrowsyRisk drowsyRisk({
    required DateTime now,
    required DateTime shiftStart,
    required DateTime shiftEnd,
    required int nightInRow,
    required List<SleepSpan> sleep,
  }) {
    final shiftHours = shiftEnd.difference(shiftStart).inMinutes / 60.0;

    double? hoursAwake;
    double? sleepLast24h;
    if (!now.isBefore(shiftStart.subtract(_sleepSettled))) {
      final dayStart = shiftEnd.subtract(const Duration(hours: 24));
      int minutes = 0;
      DateTime? lastWake;
      for (final s in sleep) {
        final from = s.start.isAfter(dayStart) ? s.start : dayStart;
        final to = s.end.isBefore(shiftEnd) ? s.end : shiftEnd;
        if (to.isAfter(from)) minutes += to.difference(from).inMinutes;
        if (!s.end.isAfter(shiftEnd) &&
            (lastWake == null || s.end.isAfter(lastWake))) {
          lastWake = s.end;
        }
      }
      // Nothing recorded around this shift at all means no data, not "no
      // sleep": the user may simply not track it.
      final anyNearby = sleep.any((s) =>
          s.end.isAfter(shiftEnd.subtract(const Duration(hours: 36))) &&
          s.start.isBefore(shiftEnd));
      if (anyNearby) {
        sleepLast24h = minutes / 60.0;
        if (lastWake != null) {
          hoursAwake = shiftEnd.difference(lastWake).inMinutes / 60.0;
        }
      }
    }

    final high = (hoursAwake != null && hoursAwake >= _awakeLimitHours) ||
        (sleepLast24h != null && sleepLast24h < _shortSleepHours);
    return DrowsyRisk(
      level: high ? DrowsyLevel.high : DrowsyLevel.caution,
      hoursAwake: hoursAwake,
      sleepLast24h: sleepLast24h,
      nightInRow: nightInRow,
      shiftHours: shiftHours,
    );
  }

  static String drowsyBody(DrowsyRisk risk) {
    if (risk.level == DrowsyLevel.high) {
      final facts = <String>[
        if (risk.sleepLast24h != null)
          '최근 24시간 수면 ${_hours(risk.sleepLast24h!)}',
        if (risk.hoursAwake != null) '깨어 있은 지 ${_hours(risk.hoursAwake!)}째',
      ];
      return '${facts.join(', ')}예요. 운전은 15~20분 눈을 붙인 뒤에 하거나 '
          '대중교통·카풀을 이용하세요.';
    }
    final context = [
      if (risk.nightInRow >= 2) '야간 ${risk.nightInRow}일째라 피로가 쌓였어요.',
      if (risk.shiftHours >= 12) '12시간 근무를 마쳤어요.',
    ].join(' ');
    return '${context.isEmpty ? '' : '$context '}밤샘 근무 직후엔 반응이 느려져요. '
        '졸리면 바로 운전하지 말고 15~20분 쉬었다 출발하세요.';
  }

  /// "3시간", "3.5시간" — half-hour steps read better than decimals.
  static String _hours(double h) {
    final halves = (h * 2).round();
    return halves.isEven ? '${halves ~/ 2}시간' : '${halves / 2}시간';
  }

  /// The first shift starting after [end] within the next two days, as its
  /// type and start instant.
  static ({String type, DateTime start})? _nextWorkingShift(
    DateTime end,
    DateTime endDay,
    Shift? Function(DateTime date) shiftFor,
  ) {
    for (int d = 0; d <= 1; d++) {
      final date = endDay.add(Duration(days: d));
      final shift = shiftFor(date);
      if (shift == null || shift.type == AppConstants.shiftOff) continue;
      final start = _atTime(date, shift.startTime);
      if (start != null && start.isAfter(end)) {
        return (type: shift.type, start: start);
      }
    }
    return null;
  }

  /// Recovery advice after a night shift ending at [end], depending on how
  /// soon and with what the user is back at work.
  static String recoveryBody({
    required DateTime end,
    required ({String type, DateTime start})? next,
    int sleepHours = defaultSleepHours,
  }) {
    const home = '퇴근길엔 선글라스로 햇빛을 줄이고, 암막·귀마개로 바로 주무세요.';
    if (next == null) {
      return '$home 오늘은 3~4시간만 자고 오후엔 햇빛을 쬐세요. '
          '밤에 평소 시간에 자면 리듬이 빨리 돌아와요.';
    }
    final gap = next.start.difference(end).inHours;
    if (next.type == AppConstants.shiftNight) {
      final main = mainSleepAfterNight(sleepHours).inMinutes / 60;
      final mainText = main == main.roundToDouble()
          ? '${main.toInt()}시간'
          : '${main.floor()}시간 반';
      return '$home 오늘 밤도 야간이니 지금 $mainText 이상 자고, '
          '출근 전 90분 이내 낮잠을 더해 하루 $sleepHours시간 이상 채우세요.';
    }
    if (gap < 16) {
      return '$home ${gap}시간 뒤 ${AppHelpers.getShiftDisplayName(next.type)}라 '
          '지금 최대한 길게 자고, 출근 전 20분 낮잠을 더하세요.';
    }
    return '$home 오늘은 3~4시간만 자고 저녁엔 조금 일찍 주무세요. '
        '내일 ${AppHelpers.getShiftDisplayName(next.type)} 준비가 수월해져요.';
  }

  /// Recommended bedtime for the shift on [shiftDate].
  ///
  /// Derived from the shift's own start time (start − [sleepHours] − 1h prep),
  /// so it lands on whichever calendar day that actually falls on: a 06:00 day
  /// shift means 22:00 the night before. A night shift's main sleep comes
  /// after the shift instead, so before it there is only a [nightNap] ending
  /// at the same prep hour: 19:30–21:00 for a 22:00 start. An off day (or a shift with no known start time)
  /// winds down at 23:00 the evening before. A training day keeps a normal
  /// daytime rhythm, so it never goes past that 23:00 either: start − 8h would
  /// put a 09:00 class at 01:00.
  static DateTime bedtimeFor({
    required DateTime shiftDate,
    required DateTime? shiftStart,
    String? type,
    int sleepHours = defaultSleepHours,
  }) {
    final day = DateTime(shiftDate.year, shiftDate.month, shiftDate.day);
    final eveningBefore =
        day.subtract(const Duration(days: 1)).add(const Duration(hours: 23));
    if (shiftStart == null) return eveningBefore;
    if (type == AppConstants.shiftNight) {
      return shiftStart.subtract(nightNap + _prepTime);
    }
    final fromStart =
        shiftStart.subtract(Duration(hours: sleepHours) + _prepTime);
    if (type == AppConstants.shiftTraining && fromStart.isAfter(eveningBefore)) {
      return eveningBefore;
    }
    return fromStart;
  }

  static String _bedtimeBody(String type, String when) {
    switch (type) {
      case AppConstants.shiftDay:
        return '$when 주간근무, 지금 잠들면 충분한 수면을 확보할 수 있어요';
      case AppConstants.shiftEvening:
        return '$when 오후근무, 여유 있게 수면을 취하세요';
      case AppConstants.shiftNight:
        return '$when 밤 야간근무, 90분 이내로 낮잠을 자두세요';
      case AppConstants.shiftOff:
        return '$when은 휴무! 편하게 쉬되 수면 리듬을 유지하세요';
      case AppConstants.shiftTraining:
        return '$when 교육, 지금 잠들면 맑은 정신으로 들을 수 있어요';
      default:
        return '충분한 수면을 위해 잠자리에 드세요';
    }
  }

  /// Combine [date] with an "HH:mm" string. Returns null for an off shift, a
  /// missing time, or anything that does not parse.
  static DateTime? _atTime(DateTime date, String? hhmm) {
    if (hhmm == null) return null;
    final parts = hhmm.split(':');
    if (parts.length < 2) return null;
    final hour = int.tryParse(parts[0]);
    final minute = int.tryParse(parts[1]);
    if (hour == null || minute == null) return null;
    return DateTime(date.year, date.month, date.day, hour, minute);
  }

  static bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  static String _hhmm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:'
      '${t.minute.toString().padLeft(2, '0')}';
}

/// Human-readable category label for the diagnostics screen.
extension NotificationKindLabel on NotificationKind {
  String get label {
    switch (this) {
      case NotificationKind.shiftStart:
        return '출발 알림';
      case NotificationKind.bedtime:
        return '취침·낮잠';
      case NotificationKind.caffeineCutoff:
        return '카페인 마감';
      case NotificationKind.preShiftNap:
        return '야간근무 준비';
      case NotificationKind.recovery:
        return '회복 가이드';
      case NotificationKind.drowsyCommute:
        return '퇴근 졸음 체크';
    }
  }
}
