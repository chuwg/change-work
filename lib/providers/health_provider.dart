import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/health_tip.dart';
import '../services/ai_health_service.dart';
import '../services/database_service.dart';
import '../services/notification_plan.dart';
import '../services/shift_focus.dart';
import '../utils/constants.dart';
import 'schedule_provider.dart';
import 'sleep_provider.dart';
import 'energy_provider.dart';
import 'health_sync_provider.dart';

class HealthState {
  final List<HealthTip> currentTips;
  final CircadianPhase currentPhase;
  final List<CircadianPhase> todayPhases;
  final double circadianScore;
  final bool isLoading;
  final ShiftSchedule? currentSchedule;

  /// Which shift [currentSchedule] describes — today's, tomorrow's or last
  /// night's — so the screens can say so.
  final ShiftFocus? focus;

  const HealthState({
    this.currentTips = const [],
    this.currentPhase = CircadianPhase.alert,
    this.todayPhases = const [],
    this.circadianScore = 0.0,
    this.isLoading = false,
    this.currentSchedule,
    this.focus,
  });

  HealthState copyWith({
    List<HealthTip>? currentTips,
    CircadianPhase? currentPhase,
    List<CircadianPhase>? todayPhases,
    double? circadianScore,
    bool? isLoading,
    ShiftSchedule? currentSchedule,
    ShiftFocus? focus,
  }) {
    return HealthState(
      currentTips: currentTips ?? this.currentTips,
      currentPhase: currentPhase ?? this.currentPhase,
      todayPhases: todayPhases ?? this.todayPhases,
      circadianScore: circadianScore ?? this.circadianScore,
      isLoading: isLoading ?? this.isLoading,
      currentSchedule: currentSchedule ?? this.currentSchedule,
      focus: focus ?? this.focus,
    );
  }
}

enum CircadianPhase {
  alert,
  active,
  drowsy,
  sleep,
  deepSleep,
  waking,
}

class HealthNotifier extends StateNotifier<HealthState> {
  final AiHealthService _healthService;
  final Ref _ref;

  HealthNotifier(this._healthService, this._ref) : super(const HealthState());

  Future<void> refreshHealthData() async {
    state = state.copyWith(isLoading: true);

    final scheduleState = _ref.read(scheduleProvider);
    final sleepState = _ref.read(sleepProvider);

    final prefs = await SharedPreferences.getInstance();
    final sleepHours = prefs.getInt(AppConstants.sleepHoursKey) ??
        NotificationPlanner.defaultSleepHours;

    // Always use the latest custom shift times from settings, not the times
    // stored on the shift (which may be outdated).
    final customTimes = <String, ({String start, String end})?>{};
    for (final type in AppConstants.shiftTypes) {
      final t = await ScheduleNotifier.getShiftTimes(type);
      customTimes[type] = (t?['start'] != null && t?['end'] != null)
          ? (start: t!['start']!, end: t['end']!)
          : null;
    }

    final now = DateTime.now();
    final focus = ShiftFocus.pick(
      now: now,
      shiftFor: scheduleState.getShiftForDate,
      timesFor: (shift) =>
          customTimes[shift.type] ??
          (shift.startTime != null && shift.endTime != null
              ? (start: shift.startTime!, end: shift.endTime!)
              : null),
      sleepHours: sleepHours,
    );
    final shiftType = focus.type;
    String hhmm(DateTime t) =>
        '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    final schedule = focus.isWork
        ? ShiftSchedule.fromTimeStrings(
            shiftType, hhmm(focus.start!), hhmm(focus.end!),
            sleepHours: sleepHours)
        : ShiftSchedule.defaultForType(shiftType, sleepHours: sleepHours);
    // A night is compared with nights in the same situation: the sleep after a
    // night shift (07:00) and the sleep before a first night shift (23:00)
    // both end on a "night" day but are different sleeps.
    String? shiftTypeFor(DateTime day) {
      final today = scheduleState.getShiftForDate(day)?.type;
      if (today == null) return null;
      final before = scheduleState
          .getShiftForDate(day.subtract(const Duration(days: 1)))
          ?.type;
      return '${before ?? ''}>$today';
    }

    // Get user profile for age-based recommendations
    final profile = await DatabaseService.instance.getUserProfile();
    final userAge = profile?.age;

    // Read energy state for tip generation
    final energyState = _ref.read(energyProvider);

    // Get yesterday's sleep record
    final yesterday = DateTime.now().subtract(const Duration(days: 1));
    final yesterdaySleep =
        await DatabaseService.instance.getSleepRecordForDate(yesterday);

    // Get health sync data (steps, heart rate)
    final healthSync = _ref.read(healthSyncProvider);

    // Generate tips with actual data
    final tips = _healthService.generateTips(
      currentShiftType: shiftType,
      averageSleepHours: sleepState.averageSleepHours,
      averageSleepQuality: sleepState.averageQuality,
      averageEnergy: energyState.averageEnergy,
      schedule: schedule,
      userAge: userAge,
      yesterdaySleep: yesterdaySleep,
      recentSleep: sleepState.last7Days,
      recentEnergy: energyState.last7Days,
      todaySteps: healthSync.todaySteps,
      lastHeartRate: healthSync.lastHeartRate,
      shiftTypeFor: shiftTypeFor,
    );

    // Calculate circadian phase with actual schedule
    final phase = _healthService.phaseAt(
      now: now,
      focus: focus,
      schedule: schedule,
    );
    final score = _healthService.calculateCircadianScore(
      sleepDays: sleepState.last7DaysByDay,
      goalHours: sleepHours,
      shiftTypeFor: shiftTypeFor,
    );

    state = state.copyWith(
      currentTips: tips,
      currentPhase: phase,
      circadianScore: score,
      isLoading: false,
      currentSchedule: schedule,
      focus: focus,
    );
  }
}

final healthProvider =
    StateNotifierProvider<HealthNotifier, HealthState>((ref) {
  final notifier = HealthNotifier(AiHealthService(), ref);

  // Steps and heart rate arrive from HealthKit asynchronously, well after the
  // first refreshHealthData() call. Nothing used to re-run the tip generator
  // when they landed, so activity- and heart-rate-based insights were built
  // from nulls and stayed that way for the life of the app session.
  ref.listen<HealthSyncState>(healthSyncProvider, (previous, next) {
    final changed = previous?.todaySteps != next.todaySteps ||
        previous?.lastHeartRate != next.lastHeartRate;
    if (changed && !next.isSyncing) {
      notifier.refreshHealthData();
    }
  });

  return notifier;
});
