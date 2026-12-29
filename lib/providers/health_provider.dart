import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/health_tip.dart';
import '../services/ai_health_service.dart';
import '../services/database_service.dart';
import '../services/notification_plan.dart';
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

  const HealthState({
    this.currentTips = const [],
    this.currentPhase = CircadianPhase.alert,
    this.todayPhases = const [],
    this.circadianScore = 0.0,
    this.isLoading = false,
    this.currentSchedule,
  });

  HealthState copyWith({
    List<HealthTip>? currentTips,
    CircadianPhase? currentPhase,
    List<CircadianPhase>? todayPhases,
    double? circadianScore,
    bool? isLoading,
    ShiftSchedule? currentSchedule,
  }) {
    return HealthState(
      currentTips: currentTips ?? this.currentTips,
      currentPhase: currentPhase ?? this.currentPhase,
      todayPhases: todayPhases ?? this.todayPhases,
      circadianScore: circadianScore ?? this.circadianScore,
      isLoading: isLoading ?? this.isLoading,
      currentSchedule: currentSchedule ?? this.currentSchedule,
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

    final todayShift = scheduleState.todayShift;
    final shiftType = todayShift?.type ?? 'day';

    // Always use the latest custom shift times from settings,
    // not the stored shift times (which may be outdated).
    final prefs = await SharedPreferences.getInstance();
    final sleepHours = prefs.getInt(AppConstants.sleepHoursKey) ??
        NotificationPlanner.defaultSleepHours;
    ShiftSchedule? schedule;
    if (todayShift != null && shiftType != 'off') {
      final latestTimes = await ScheduleNotifier.getShiftTimes(shiftType);
      if (latestTimes != null &&
          latestTimes['start'] != null &&
          latestTimes['end'] != null) {
        schedule = ShiftSchedule.fromTimeStrings(
            shiftType, latestTimes['start']!, latestTimes['end']!,
            sleepHours: sleepHours);
      } else if (todayShift.startTime != null && todayShift.endTime != null) {
        schedule = ShiftSchedule.fromTimeStrings(
            shiftType, todayShift.startTime!, todayShift.endTime!,
            sleepHours: sleepHours);
      }
    }
    // Always set one, so the coach follows the sleep goal on off days too and
    // an off day does not keep yesterday's schedule (copyWith keeps non-null).
    schedule ??= ShiftSchedule.defaultForType(shiftType, sleepHours: sleepHours);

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
    );

    // Calculate circadian phase with actual schedule
    final phase = _healthService.getCurrentCircadianPhase(
      shiftType: shiftType,
      schedule: schedule,
    );
    final score = _healthService.calculateCircadianScore(
      shiftType: shiftType,
      sleepRecords: sleepState.last7Days,
    );

    state = state.copyWith(
      currentTips: tips,
      currentPhase: phase,
      circadianScore: score,
      isLoading: false,
      currentSchedule: schedule,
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
