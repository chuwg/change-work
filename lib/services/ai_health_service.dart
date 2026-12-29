import 'dart:math' as math;

import '../models/daily_sleep.dart';
import '../models/health_tip.dart';
import '../models/shift.dart';
import '../models/sleep_record.dart';
import '../models/energy_record.dart';
import '../providers/health_provider.dart';
import '../utils/constants.dart';
import 'notification_plan.dart';
import 'shift_focus.dart';

/// Shift schedule with actual start/end times.
class ShiftSchedule {
  final String type;
  final int startHour;
  final int startMinute;
  final int endHour;
  final int endMinute;

  /// A training day: coached as a day shift, but bedtime stays by 23:00.
  final bool training;

  /// The sleep the user aims for before a shift (설정 → 목표 수면 시간).
  final int sleepHours;

  const ShiftSchedule({
    required this.type,
    required this.startHour,
    required this.startMinute,
    required this.endHour,
    required this.endMinute,
    this.training = false,
    this.sleepHours = NotificationPlanner.defaultSleepHours,
  });

  String get startTimeStr =>
      '${startHour.toString().padLeft(2, '0')}:${startMinute.toString().padLeft(2, '0')}';
  String get endTimeStr =>
      '${endHour.toString().padLeft(2, '0')}:${endMinute.toString().padLeft(2, '0')}';

  bool get isNight => type == AppConstants.shiftNight;

  int get _startMin => startHour * 60 + startMinute;
  static int _wrap(int m) => ((m % 1440) + 1440) % 1440;

  /// Main sleep start, in minutes of the day — the same rule as the bedtime
  /// notification: shift start − sleep − 1h prep (training: by 23:00, off:
  /// 23:00). A night shift's main sleep is the one after it, an hour after
  /// the shift ends; before the shift there is only [napStr].
  int get bedMinute {
    if (type == AppConstants.shiftOff) return 23 * 60;
    if (isNight) {
      return _wrap(NotificationPlanner.recoverySleepStart(
              DateTime(2000, 1, 1, endHour, endMinute))
          .difference(DateTime(2000, 1, 1))
          .inMinutes);
    }
    final fromStart = _startMin - (sleepHours + 1) * 60;
    if (training && fromStart > -60) return 23 * 60;
    return _wrap(fromStart);
  }

  /// End of the main sleep: shift start − 1h, or after the full goal on an
  /// off day, or after the goal minus the nap following a night shift.
  int get wakeMinute {
    if (type == AppConstants.shiftOff) return _wrap((23 + sleepHours) * 60);
    if (isNight) {
      return _wrap(bedMinute +
          NotificationPlanner.mainSleepAfterNight(sleepHours).inMinutes);
    }
    return _wrap(_startMin - 60);
  }

  int get recommendedBedHour => bedMinute ~/ 60;
  int get recommendedWakeHour => wakeMinute ~/ 60;

  /// Caffeine cutoff: 6 hours before the main sleep.
  int get caffeineCutoffMinute => _wrap(bedMinute - 360);
  int get caffeineCutoffHour => caffeineCutoffMinute ~/ 60;

  /// Last meal: 2 hours before the main sleep.
  int get lastMealMinute => _wrap(bedMinute - 120);
  int get lastMealHour => lastMealMinute ~/ 60;

  /// Pre-night-shift nap (at most 90 min) ending at the prep hour.
  int get napStartMinute =>
      _wrap(_startMin - 60 - NotificationPlanner.nightNap.inMinutes);
  int get napEndMinute => _wrap(_startMin - 60);

  static String _formatMinute(int m) =>
      '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';

  String get recommendedBedTimeStr => _formatMinute(bedMinute);
  String get recommendedWakeTimeStr => _formatMinute(wakeMinute);
  String get caffeineCutoffStr => _formatMinute(caffeineCutoffMinute);
  String get lastMealStr => _formatMinute(lastMealMinute);
  String get napStr =>
      '${_formatMinute(napStartMinute)}~${_formatMinute(napEndMinute)}';

  /// The advice written for day shifts fits a training day too; only the
  /// hours differ, and those come from the real schedule.
  static String _coachType(String type) =>
      type == AppConstants.shiftTraining ? AppConstants.shiftDay : type;

  /// Default schedule when no actual times are available.
  factory ShiftSchedule.defaultForType(String type,
      {int sleepHours = NotificationPlanner.defaultSleepHours}) {
    final times = AppConstants.defaultShiftTimes[type];
    if (times != null) {
      final startParts = times['start']!.split(':');
      final endParts = times['end']!.split(':');
      return ShiftSchedule(
        type: _coachType(type),
        training: type == AppConstants.shiftTraining,
        sleepHours: sleepHours,
        startHour: int.parse(startParts[0]),
        startMinute: int.parse(startParts[1]),
        endHour: int.parse(endParts[0]),
        endMinute: int.parse(endParts[1]),
      );
    }
    // Off day defaults
    return ShiftSchedule(
      type: type,
      sleepHours: sleepHours,
      startHour: 9,
      startMinute: 0,
      endHour: 17,
      endMinute: 0,
    );
  }

  factory ShiftSchedule.fromTimeStrings(
      String type, String startTime, String endTime,
      {int sleepHours = NotificationPlanner.defaultSleepHours}) {
    final startParts = startTime.split(':');
    final endParts = endTime.split(':');
    return ShiftSchedule(
      type: _coachType(type),
      training: type == AppConstants.shiftTraining,
      sleepHours: sleepHours,
      startHour: int.parse(startParts[0]),
      startMinute: int.parse(startParts[1]),
      endHour: int.parse(endParts[0]),
      endMinute: int.parse(endParts[1]),
    );
  }
}

class AiHealthService {
  List<HealthTip> generateTips({
    required String currentShiftType,
    required double averageSleepHours,
    required double averageSleepQuality,
    double averageEnergy = 0,
    ShiftSchedule? schedule,
    int? userAge,
    SleepRecord? yesterdaySleep,
    List<SleepRecord> recentSleep = const [],
    List<EnergyRecord> recentEnergy = const [],
    int? todaySteps,
    double? lastHeartRate,
    String? Function(DateTime day)? shiftTypeFor,
  }) {
    final sched = schedule ?? ShiftSchedule.defaultForType(currentShiftType);
    final tips = <HealthTip>[];
    final now = DateTime.now();
    final hour = now.hour;

    // Data-driven insights first (highest priority)
    tips.addAll(_getPersonalInsights(
      sched: sched,
      yesterdaySleep: yesterdaySleep,
      recentSleep: recentSleep,
      recentEnergy: recentEnergy,
      todaySteps: todaySteps,
      lastHeartRate: lastHeartRate,
      userAge: userAge,
      shiftTypeFor: shiftTypeFor,
    ));

    // Time-aware contextual tips
    tips.addAll(_getTimeAwareTips(sched, hour));

    // Base guidance tips (lower priority)
    tips.addAll(_getSleepTips(sched, averageSleepHours, userAge));
    tips.addAll(_getMealTips(sched, hour));
    tips.addAll(_getExerciseTips(sched, hour));
    tips.addAll(_getCaffeineTips(sched, hour));
    tips.addAll(_getLightTips(sched, hour));
    tips.addAll(_getEnergyTips(sched, averageEnergy, averageSleepHours));

    tips.sort((a, b) => a.priority.compareTo(b.priority));
    return tips;
  }

  /// Generate personalized insights based on actual user data.
  List<HealthTip> _getPersonalInsights({
    required ShiftSchedule sched,
    SleepRecord? yesterdaySleep,
    List<SleepRecord> recentSleep = const [],
    List<EnergyRecord> recentEnergy = const [],
    int? todaySteps,
    double? lastHeartRate,
    int? userAge,
    String? Function(DateTime day)? shiftTypeFor,
  }) {
    final tips = <HealthTip>[];
    final type = sched.type;
    // The goal the user picked in settings, also used by the bedtime alert.
    final targetHours = sched.sleepHours.toDouble();

    // --- Yesterday's sleep analysis ---
    if (yesterdaySleep != null) {
      final hours = yesterdaySleep.durationHours;
      final bedHour = yesterdaySleep.bedTime.hour;
      final bedMin = yesterdaySleep.bedTime.minute;
      final bedStr =
          '${bedHour.toString().padLeft(2, '0')}:${bedMin.toString().padLeft(2, '0')}';
      final wakeHour = yesterdaySleep.wakeTime.hour;
      final wakeMin = yesterdaySleep.wakeTime.minute;
      final wakeStr =
          '${wakeHour.toString().padLeft(2, '0')}:${wakeMin.toString().padLeft(2, '0')}';

      if (hours < targetHours - 1) {
        final deficit = targetHours - hours;
        tips.add(HealthTip(
          id: 'insight_sleep_deficit',
          category: AppConstants.tipSleep,
          title: '어제 수면 ${hours.toStringAsFixed(1)}시간 - 부족',
          description:
              '어제 $bedStr~$wakeStr에 ${hours.toStringAsFixed(1)}시간 수면했습니다. '
              '권장 ${targetHours.toStringAsFixed(0)}시간 대비 ${deficit.toStringAsFixed(1)}시간 부족합니다. '
              '오늘은 ${sched.recommendedBedTimeStr}까지 취침을 목표로 하세요.',
          shiftType: type,
          timing: '오늘 ${sched.recommendedBedTimeStr} 취침 권장',
          priority: 0,
        ));
      } else if (hours >= targetHours && yesterdaySleep.quality >= 4) {
        tips.add(HealthTip(
          id: 'insight_sleep_good',
          category: AppConstants.tipSleep,
          title: '어제 수면 ${hours.toStringAsFixed(1)}시간 - 충분',
          description: '어제 $bedStr~$wakeStr에 충분히 잘 수면했습니다. '
              '이 패턴을 유지하면 서카디안 리듬이 안정됩니다. '
              '오늘도 비슷한 시간에 취침하세요.',
          shiftType: type,
          timing: '$bedStr 취침 패턴 유지',
          priority: 1,
        ));
      } else {
        tips.add(HealthTip(
          id: 'insight_sleep_ok',
          category: AppConstants.tipSleep,
          title: '어제 수면 ${hours.toStringAsFixed(1)}시간',
          description: '어제 $bedStr~$wakeStr에 수면했습니다. '
              '${hours < targetHours ? "조금 더 수면 시간을 확보하면 컨디션이 좋아집니다." : "수면 시간은 적절합니다."} '
              '${yesterdaySleep.quality < 3 ? "수면 품질 개선을 위해 취침 전 스마트폰 사용을 줄여보세요." : ""}',
          shiftType: type,
          priority: 1,
        ));
      }
    }

    // --- Weekly sleep trend ---
    // Per day: a pre-shift nap is part of that day's sleep, not a short night.
    final recentDays = DailySleep.groupByDay(recentSleep);
    if (recentDays.length >= 3) {
      final avgHours =
          recentDays.fold<double>(0, (sum, d) => sum + d.totalHours) /
              recentDays.length;
      final avgQuality = recentDays.fold<int>(0, (sum, d) => sum + d.quality) /
          recentDays.length;

      // A rotating roster moves bedtime on purpose, so only nights before
      // the same kind of shift are compared with each other.
      final spread =
          bedtimeSpreadMinutes(recentDays, shiftTypeFor ?? (_) => null);

      if (spread != null && spread > 90) {
        tips.add(HealthTip(
          id: 'insight_bed_irregular',
          category: AppConstants.tipSleep,
          title: '같은 근무인데 취침 시각이 들쭉날쭉해요',
          description:
              '같은 근무 전날끼리 비교해도 취침 시각이 평균 ${(spread / 60).toStringAsFixed(1)}시간씩 달라요. '
              '근무가 같으면 취침도 같은 시각에 맞추면 리듬이 빨리 적응합니다.',
          shiftType: type,
          timing: '${sched.recommendedBedTimeStr} 취침 권장',
          priority: 0,
        ));
      } else if (spread != null &&
          spread < 30 &&
          avgHours >= targetHours - 0.5) {
        tips.add(HealthTip(
          id: 'insight_bed_consistent',
          category: AppConstants.tipSleep,
          title: '수면 패턴이 안정적입니다',
          description:
              '최근 ${recentDays.length}일간 평균 ${avgHours.toStringAsFixed(1)}시간, '
              '품질 ${avgQuality.toStringAsFixed(1)}/5로 좋은 수면 패턴을 유지하고 있습니다. '
              '이 리듬을 유지하세요!',
          shiftType: type,
          priority: 2,
        ));
      }

      // Sleep debt accumulation
      if (avgHours < targetHours - 0.5 && recentDays.length >= 5) {
        final totalDebt = recentDays.fold<double>(
            0, (sum, d) => sum + (targetHours - d.totalHours).clamp(0, 24));
        tips.add(HealthTip(
          id: 'insight_sleep_debt',
          category: AppConstants.tipSleep,
          title: '수면 부채 ${totalDebt.toStringAsFixed(1)}시간 누적',
          description:
              '최근 ${recentDays.length}일간 평균 ${avgHours.toStringAsFixed(1)}시간 수면으로 '
              '총 ${totalDebt.toStringAsFixed(1)}시간의 수면 부채가 쌓였습니다. '
              '휴무일에 1-2시간 더 자거나, 근무일에 30분씩 일찍 취침해 회복하세요.',
          shiftType: type,
          priority: 0,
        ));
      }
    }

    // --- Activity insights ---
    if (todaySteps != null && todaySteps > 0) {
      if (todaySteps < 3000 && DateTime.now().hour >= 15) {
        tips.add(HealthTip(
          id: 'insight_steps_low',
          category: AppConstants.tipExercise,
          title: '오늘 활동량이 적습니다',
          description: '현재 ${_formatSteps(todaySteps)}걸음입니다. '
              '가벼운 산책이라도 하면 수면 품질과 에너지에 도움됩니다. '
              '${type == AppConstants.shiftNight ? "야간 근무 전 10-15분 산책을 추천합니다." : "퇴근 후 20분 산책을 추천합니다."}',
          shiftType: type,
          timing: '지금 가벼운 산책 추천',
          priority: 1,
        ));
      } else if (todaySteps >= 8000) {
        tips.add(HealthTip(
          id: 'insight_steps_good',
          category: AppConstants.tipExercise,
          title: '활동량 충분 - ${_formatSteps(todaySteps)}걸음',
          description: '오늘 충분히 활동했습니다. '
              '적절한 신체 활동은 수면 품질을 높여줍니다. '
              '다만 취침 2시간 전부터는 격렬한 운동을 피하세요.',
          shiftType: type,
          priority: 3,
        ));
      }
    }

    // --- Heart rate insight ---
    if (lastHeartRate != null) {
      if (lastHeartRate > 100 && type != AppConstants.shiftOff) {
        tips.add(HealthTip(
          id: 'insight_hr_high',
          category: AppConstants.tipEnergy,
          title: '심박수가 높습니다 (${lastHeartRate.round()} BPM)',
          description: '안정 시 심박수가 높으면 스트레스나 피로가 원인일 수 있습니다. '
              '심호흡을 5분간 해보세요 (4초 들이쉬고, 7초 참고, 8초 내쉬기). '
              '카페인 섭취도 확인해보세요.',
          shiftType: type,
          timing: '지금 심호흡 5분',
          priority: 1,
        ));
      }
    }

    // --- Energy pattern insight ---
    if (recentEnergy.length >= 3) {
      final avgEnergy =
          recentEnergy.fold<int>(0, (sum, r) => sum + r.energyLevel) /
              recentEnergy.length;

      if (avgEnergy < 2.5) {
        tips.add(HealthTip(
          id: 'insight_energy_declining',
          category: AppConstants.tipEnergy,
          title: '최근 에너지가 낮은 상태입니다',
          description: '최근 평균 에너지 ${avgEnergy.toStringAsFixed(1)}/5입니다. '
              '${recentSleep.isNotEmpty && recentSleep.fold<double>(0, (s, r) => s + r.durationHours) / recentSleep.length < 6 ? "수면 부족이 주요 원인으로 보입니다. 수면 시간 확보가 우선입니다." : "규칙적인 식사, 수분 섭취, 가벼운 산책으로 회복해보세요."}',
          shiftType: type,
          priority: 0,
        ));
      }
    }

    return tips;
  }

  /// Generate time-aware contextual tips based on current time and shift.
  List<HealthTip> _getTimeAwareTips(ShiftSchedule sched, int hour) {
    final tips = <HealthTip>[];
    final type = sched.type;
    final bedH = sched.recommendedBedHour;

    // 2 hours before recommended bedtime
    if (_inHourRange(hour, (bedH - 2 + 24) % 24, bedH)) {
      tips.add(HealthTip(
        id: 'time_pre_sleep',
        category: AppConstants.tipSleep,
        title: '취침 준비 시간입니다',
        description:
            '${sched.recommendedBedTimeStr} 취침까지 약 ${(bedH - hour + 24) % 24}시간 남았습니다. '
            '스마트폰 블루라이트를 줄이고, 카페인을 피하세요. '
            '따뜻한 물 한 잔이나 가벼운 스트레칭이 도움됩니다.',
        shiftType: type,
        timing: '지금 ~ ${sched.recommendedBedTimeStr}',
        priority: 0,
      ));
    }

    // Just woke up (within 2 hours of recommended wake time)
    if (_inHourRange(hour, sched.recommendedWakeHour,
        (sched.recommendedWakeHour + 2) % 24)) {
      if (type == AppConstants.shiftNight) {
        tips.add(HealthTip(
          id: 'time_wake_night',
          category: AppConstants.tipLight,
          title: '기상 후 빛 차단 유지',
          description: '야간 근무 후 기상했다면 실내를 어둡게 유지하세요. '
              '다음 수면을 위해 밝은 빛 노출을 최소화하는 것이 중요합니다.',
          shiftType: type,
          timing: '지금',
          priority: 1,
        ));
      } else {
        tips.add(HealthTip(
          id: 'time_wake_day',
          category: AppConstants.tipLight,
          title: '기상 후 햇빛을 쬐세요',
          description: '15-30분 햇빛 노출로 멜라토닌 분비를 억제하고 각성도를 높이세요. '
              '창가에서 아침 식사를 하는 것도 좋은 방법입니다.',
          shiftType: type,
          timing: '지금 ~ 30분',
          priority: 1,
        ));
      }
    }

    // During shift - mid-point energy dip warning
    final midShift =
        (sched.startHour + ((sched.endHour - sched.startHour + 24) % 24) ~/ 2) %
            24;
    if (_inHourRange(hour, midShift, (midShift + 2) % 24)) {
      tips.add(HealthTip(
        id: 'time_mid_shift',
        category: AppConstants.tipEnergy,
        title: '근무 중반 - 에너지 관리',
        description: '근무 중간에 에너지가 떨어지기 쉽습니다. '
            '물 한 잔 마시고, 가능하면 2-3분 스트레칭을 하세요. '
            '${type == AppConstants.shiftNight ? "냉수로 세안하면 각성에 도움됩니다." : "짧은 걷기도 효과적입니다."}',
        shiftType: type,
        timing: '지금',
        priority: 2,
      ));
    }

    return tips;
  }

  List<HealthTip> _getEnergyTips(
      ShiftSchedule sched, double avgEnergy, double avgSleepHours) {
    final tips = <HealthTip>[];
    final type = sched.type;

    if (type == AppConstants.shiftNight) {
      tips.add(HealthTip(
        id: 'energy_night_1',
        category: AppConstants.tipEnergy,
        title: '야간 근무 에너지 관리',
        description: '근무 시작 시 밝은 빛에 노출하고, '
            '02:00-04:00 사이 가벼운 스트레칭으로 각성도를 유지하세요. '
            '짧은 산책이나 냉수 세안도 효과적입니다.',
        shiftType: type,
        timing: '02:00-04:00',
        priority: 4,
      ));
    } else if (type == AppConstants.shiftDay) {
      tips.add(HealthTip(
        id: 'energy_day_1',
        category: AppConstants.tipEnergy,
        title: '오후 슬럼프 극복',
        description: '13:00-15:00 사이 에너지가 떨어질 수 있습니다. '
            '가벼운 산책이나 스트레칭으로 각성도를 유지하세요. '
            '고당분 간식 대신 견과류나 과일을 섭취하세요.',
        shiftType: type,
        timing: '13:00-15:00',
        priority: 4,
      ));
    } else if (type == AppConstants.shiftEvening) {
      tips.add(HealthTip(
        id: 'energy_evening_1',
        category: AppConstants.tipEnergy,
        title: '오후 근무 에너지 관리',
        description: '출근 전 가벼운 운동으로 에너지를 끌어올리세요. '
            '근무 중 규칙적으로 수분을 섭취하면 집중력 유지에 도움됩니다.',
        shiftType: type,
        priority: 4,
      ));
    }

    return tips;
  }

  List<HealthTip> _getSleepTips(
      ShiftSchedule sched, double avgHours, int? userAge) {
    final tips = <HealthTip>[];
    final type = sched.type;

    if (type == AppConstants.shiftNight) {
      tips.add(HealthTip(
        id: 'sleep_night_1',
        category: AppConstants.tipSleep,
        title: '야간 근무 후 수면 가이드',
        description: '퇴근(${sched.endTimeStr}) 후 바로 수면을 취하세요. '
            '암막 커튼과 수면 안대를 사용하고, '
            '실내 온도를 18-20도로 유지하면 깊은 수면에 도움됩니다.',
        shiftType: type,
        timing: '${sched.endTimeStr} 퇴근 후',
        priority: 3,
      ));
    } else if (type == AppConstants.shiftEvening) {
      tips.add(HealthTip(
        id: 'sleep_evening_1',
        category: AppConstants.tipSleep,
        title: '오후 근무 수면 패턴',
        description: '퇴근(${sched.endTimeStr}) 후 1시간 릴랙스 후 수면하세요. '
            '권장 취침: ${sched.recommendedBedTimeStr}, '
            '기상: ${sched.recommendedWakeTimeStr}',
        shiftType: type,
        timing:
            '${sched.recommendedBedTimeStr}~${sched.recommendedWakeTimeStr}',
        priority: 3,
      ));
    } else if (type == AppConstants.shiftDay) {
      tips.add(HealthTip(
        id: 'sleep_day_1',
        category: AppConstants.tipSleep,
        title: '주간 근무 수면 최적화',
        description: '${sched.recommendedBedTimeStr}에 잠자리에 드세요. '
            '취침 1시간 전 블루라이트를 차단하고, '
            '${sched.recommendedWakeTimeStr} 기상을 유지하면 서카디안 리듬이 안정됩니다.',
        shiftType: type,
        timing:
            '${sched.recommendedBedTimeStr}~${sched.recommendedWakeTimeStr}',
        priority: 3,
      ));
    } else {
      tips.add(HealthTip(
        id: 'sleep_off_1',
        category: AppConstants.tipSleep,
        title: '휴무일 수면 리듬 유지',
        description: '휴무일에도 평소 기상 시간과 1시간 이상 차이나지 않도록 하세요. '
            '주말 몰아자기는 서카디안 리듬을 깨뜨립니다.',
        shiftType: type,
        priority: 3,
      ));
    }

    return tips;
  }

  List<HealthTip> _getMealTips(ShiftSchedule sched, int currentHour) {
    final tips = <HealthTip>[];
    final type = sched.type;

    if (type == AppConstants.shiftNight) {
      final midShiftHour = (sched.startHour + 4) % 24;
      tips.add(HealthTip(
        id: 'meal_night_1',
        category: AppConstants.tipMeal,
        title: '야간 근무 식사 전략',
        description:
            '근무 중 ${midShiftHour.toString().padLeft(2, '0')}:00경 가벼운 식사를 하세요. '
            '고탄수화물 음식은 피하고, 단백질 위주의 가벼운 식사가 좋습니다.',
        shiftType: type,
        timing: '${midShiftHour.toString().padLeft(2, '0')}:00',
        priority: 4,
      ));
    } else if (type == AppConstants.shiftEvening) {
      tips.add(HealthTip(
        id: 'meal_evening_1',
        category: AppConstants.tipMeal,
        title: '오후 근무 식사 가이드',
        description: '출근 전 충분한 식사를 하세요. '
            '마지막 식사는 ${sched.lastMealStr}까지 마치세요.',
        shiftType: type,
        timing: '마지막 식사 ${sched.lastMealStr}',
        priority: 4,
      ));
    } else if (type == AppConstants.shiftDay) {
      final breakfastHour = sched.recommendedWakeHour;
      final lunchHour = (sched.startHour + 6) % 24;
      tips.add(HealthTip(
        id: 'meal_day_1',
        category: AppConstants.tipMeal,
        title: '규칙적 식사 리마인더',
        description: '아침(${breakfastHour.toString().padLeft(2, '0')}:00), '
            '점심(${lunchHour.toString().padLeft(2, '0')}:00), '
            '저녁(${sched.lastMealStr}) 규칙적인 식사를 유지하세요.',
        shiftType: type,
        timing:
            '${breakfastHour.toString().padLeft(2, '0')}:00, ${lunchHour.toString().padLeft(2, '0')}:00, ${sched.lastMealStr}',
        priority: 4,
      ));
    }

    return tips;
  }

  List<HealthTip> _getExerciseTips(ShiftSchedule sched, int currentHour) {
    final tips = <HealthTip>[];
    final type = sched.type;

    if (type == AppConstants.shiftOff) {
      tips.add(HealthTip(
        id: 'exercise_off_1',
        category: AppConstants.tipExercise,
        title: '휴무일 운동 추천',
        description: '30-40분 유산소 운동으로 체력을 회복하세요. '
            '야외 운동으로 햇빛을 충분히 쬐면 서카디안 리듬 회복에 도움됩니다.',
        shiftType: type,
        timing: '오전 10시-오후 2시',
        priority: 4,
      ));
    } else {
      final exerciseStart = (sched.endHour + 1) % 24;
      final exerciseEnd = (sched.recommendedBedHour - 3 + 24) % 24;
      tips.add(HealthTip(
        id: 'exercise_${type}_1',
        category: AppConstants.tipExercise,
        title: '운동 추천 시간',
        description: '퇴근 후 ${exerciseStart.toString().padLeft(2, '0')}:00~'
            '${exerciseEnd.toString().padLeft(2, '0')}:00 사이에 운동하세요. '
            '취침 3시간 전까지 마쳐야 수면에 방해가 되지 않습니다.',
        shiftType: type,
        timing:
            '${exerciseStart.toString().padLeft(2, '0')}:00~${exerciseEnd.toString().padLeft(2, '0')}:00',
        priority: 4,
      ));
    }

    return tips;
  }

  List<HealthTip> _getCaffeineTips(ShiftSchedule sched, int currentHour) {
    final tips = <HealthTip>[];
    final type = sched.type;

    if (type == AppConstants.shiftOff) return tips;

    final cutoff = sched.caffeineCutoffHour;
    final isCutoffPassed = _isHourPassed(currentHour, cutoff);

    if (isCutoffPassed) {
      tips.add(HealthTip(
        id: 'caffeine_cutoff',
        category: AppConstants.tipCaffeine,
        title: '카페인 컷오프 시간 경과',
        description: '${cutoff.toString().padLeft(2, '0')}:00 이후입니다. '
            '카페인 섭취를 자제하세요. '
            '카페인 반감기(5-6시간)를 고려하면 수면에 방해됩니다. '
            '대신 물이나 허브차를 마시세요.',
        shiftType: type,
        timing: '${cutoff.toString().padLeft(2, '0')}:00 이후 금지',
        priority: 2,
      ));
    } else {
      tips.add(HealthTip(
        id: 'caffeine_ok',
        category: AppConstants.tipCaffeine,
        title: '카페인 섭취 가능 시간',
        description: '${cutoff.toString().padLeft(2, '0')}:00까지 카페인 섭취가 가능합니다. '
            '근무 시작 시 커피 한 잔으로 각성도를 높이세요.',
        shiftType: type,
        timing: '${cutoff.toString().padLeft(2, '0')}:00까지',
        priority: 4,
      ));
    }

    return tips;
  }

  bool _isHourPassed(int current, int target) {
    return current >= target && (current - target) < 12;
  }

  List<HealthTip> _getLightTips(ShiftSchedule sched, int currentHour) {
    final tips = <HealthTip>[];
    final type = sched.type;

    if (type == AppConstants.shiftNight) {
      tips.add(HealthTip(
        id: 'light_night_1',
        category: AppConstants.tipLight,
        title: '빛 노출 관리 (야간)',
        description: '퇴근(${sched.endTimeStr}) 시 선글라스를 착용해 햇빛을 차단하세요. '
            '암막 커튼으로 수면 환경을 조성하고, '
            '출근 전 15분간 밝은 빛에 노출되면 각성에 도움됩니다.',
        shiftType: type,
        timing: '퇴근 시 차단, 출근 전 노출',
        priority: 3,
      ));
    } else if (type != AppConstants.shiftOff) {
      tips.add(HealthTip(
        id: 'light_${type}_1',
        category: AppConstants.tipLight,
        title: '아침 햇빛 노출',
        description:
            '기상(${sched.recommendedWakeTimeStr}) 후 30분 이내에 15-30분 햇빛을 쬐세요. '
            '멜라토닌 분비를 억제하고 서카디안 리듬을 안정시킵니다.',
        shiftType: type,
        timing: '${sched.recommendedWakeTimeStr} 기상 후 30분 이내',
        priority: 4,
      ));
    }

    return tips;
  }

  /// Phase at [now] for the shift the user is working or preparing for.
  ///
  /// Works on real date-times, not hours of the day: the old hour-only check
  /// read tonight's 22:00–06:00 shift as "working" at 03:00 this morning.
  CircadianPhase phaseAt({
    required DateTime now,
    required ShiftFocus focus,
    required ShiftSchedule schedule,
  }) {
    if (!focus.isWork) {
      return getCurrentCircadianPhase(
          shiftType: AppConstants.shiftOff, schedule: schedule, now: now);
    }
    if (focus.inProgress(now)) return CircadianPhase.active;

    // After a night shift: home and wind down, then the day's main sleep.
    if (focus.type == AppConstants.shiftNight && !now.isBefore(focus.end!)) {
      final sleepAt = NotificationPlanner.recoverySleepStart(focus.end!);
      if (now.isBefore(sleepAt)) return CircadianPhase.drowsy;
      return _sleepPhase(
              now,
              sleepAt,
              sleepAt.add(
                  NotificationPlanner.mainSleepAfterNight(schedule.sleepHours))) ??
          CircadianPhase.alert;
    }

    final bed = NotificationPlanner.bedtimeFor(
      shiftDate: focus.date,
      shiftStart: focus.start,
      type: focus.type,
      sleepHours: schedule.sleepHours,
    );
    final wake = focus.start!.subtract(const Duration(hours: 1));
    final asleep = _sleepPhase(now, bed, wake);
    if (asleep != null) return asleep;
    // Winding down before a full sleep; a short nap needs no run-up.
    if (wake.difference(bed) >= const Duration(hours: 4) &&
        !now.isBefore(bed.subtract(const Duration(hours: 2))) &&
        now.isBefore(bed)) {
      return CircadianPhase.drowsy;
    }
    return CircadianPhase.alert;
  }

  /// Phase inside a sleep from [from] to [to], or null when [now] is outside
  /// it. A full sleep goes light → deep → waking; a nap is just sleep.
  static CircadianPhase? _sleepPhase(DateTime now, DateTime from, DateTime to) {
    if (now.isBefore(from) || !now.isBefore(to)) return null;
    if (to.difference(from) < const Duration(hours: 4)) {
      return CircadianPhase.sleep;
    }
    if (now.isBefore(from.add(const Duration(hours: 2)))) {
      return CircadianPhase.sleep;
    }
    if (now.isBefore(to.subtract(const Duration(hours: 1)))) {
      return CircadianPhase.deepSleep;
    }
    return CircadianPhase.waking;
  }

  /// Hour-of-day phase for a schedule with no real dates (off days).
  CircadianPhase getCurrentCircadianPhase({
    required String shiftType,
    ShiftSchedule? schedule,
    DateTime? now,
  }) {
    final sched = schedule ?? ShiftSchedule.defaultForType(shiftType);
    final hour = (now ?? DateTime.now()).hour;
    final bedH = sched.recommendedBedHour;
    final wakeH = sched.recommendedWakeHour;

    if (_inHourRange(hour, bedH, (bedH + 2) % 24)) return CircadianPhase.sleep;
    if (_inHourRange(hour, (bedH + 2) % 24, (bedH + 5) % 24)) {
      return CircadianPhase.deepSleep;
    }
    if (_inHourRange(hour, (wakeH - 1 + 24) % 24, wakeH)) {
      return CircadianPhase.waking;
    }
    if (_inHourRange(hour, wakeH, (wakeH + 3) % 24)) {
      return CircadianPhase.alert;
    }

    // During work: active (an off day has no work hours)
    if (sched.type != AppConstants.shiftOff &&
        _inHourRange(hour, sched.startHour, sched.endHour)) {
      return CircadianPhase.active;
    }

    // 2 hours before bed: drowsy
    if (_inHourRange(hour, (bedH - 2 + 24) % 24, bedH)) {
      return CircadianPhase.drowsy;
    }

    return CircadianPhase.alert;
  }

  bool _inHourRange(int hour, int start, int end) {
    if (start <= end) {
      return hour >= start && hour < end;
    }
    // Wraps around midnight
    return hour >= start || hour < end;
  }

  /// 0–100: enough sleep against the user's goal, its quality, and whether
  /// nights before the same kind of shift start at the same time.
  ///
  /// Counted per day (a nap is part of that day's sleep, not a short night)
  /// and never compares bedtimes across shift types — a rotating roster moves
  /// bedtime on purpose and used to be scored as an irregular sleeper.
  double calculateCircadianScore({
    required List<DailySleep> sleepDays,
    int goalHours = NotificationPlanner.defaultSleepHours,
    String? Function(DateTime day)? shiftTypeFor,
  }) {
    if (sleepDays.isEmpty) return 50.0;

    double score = 50.0;

    final avgHours =
        sleepDays.fold<double>(0, (sum, d) => sum + d.totalHours) /
            sleepDays.length;
    if (avgHours >= goalHours - 0.25 && avgHours <= goalHours + 2) {
      score += 20;
    } else if (avgHours >= goalHours - 1) {
      score += 10;
    } else {
      score -= 10;
    }

    final avgQuality =
        sleepDays.fold<int>(0, (sum, d) => sum + d.quality) / sleepDays.length;
    score += (avgQuality - 3) * 10;

    final spread = bedtimeSpreadMinutes(sleepDays, shiftTypeFor ?? (_) => null);
    if (spread != null) {
      if (spread < 30) {
        score += 15;
      } else if (spread < 60) {
        score += 5;
      } else {
        score -= 5;
      }
    }

    return score.clamp(0, 100);
  }

  /// Typical gap, in minutes, between a day's main bedtime and the usual
  /// bedtime of other days in the same group ([groupFor], e.g. yesterday's
  /// shift → today's). Null when no group has two days.
  ///
  /// Bedtimes are compared on a 24h circle so 23:30 and 00:30 are an hour
  /// apart, not 23 hours.
  static double? bedtimeSpreadMinutes(
    List<DailySleep> days,
    String? Function(DateTime day) groupFor,
  ) {
    final groups = <String, List<int>>{};
    for (final d in days) {
      final type = groupFor(d.date) ?? d.shiftType ?? '';
      final bed = d.mainSession.bedTime;
      groups.putIfAbsent(type, () => []).add(bed.hour * 60 + bed.minute);
    }

    double squares = 0;
    int degrees = 0;
    for (final minutes in groups.values) {
      if (minutes.length < 2) continue;
      double sinSum = 0, cosSum = 0;
      for (final m in minutes) {
        final a = m / 1440 * 2 * math.pi;
        sinSum += math.sin(a);
        cosSum += math.cos(a);
      }
      final mean = (math.atan2(sinSum, cosSum) / (2 * math.pi) * 1440) % 1440;
      for (final m in minutes) {
        final diff = ((m - mean + 720) % 1440) - 720;
        squares += diff * diff;
      }
      degrees += minutes.length - 1;
    }
    if (degrees == 0) return null;
    return math.sqrt(squares / degrees);
  }

  /// Get recommended sleep times based on actual shift schedule.
  Map<String, String> getRecommendedSleepTimes({
    required String shiftType,
    ShiftSchedule? schedule,
  }) {
    final sched = schedule ?? ShiftSchedule.defaultForType(shiftType);
    return <String, String>{
      'bedTime': sched.recommendedBedTimeStr,
      'wakeTime': sched.recommendedWakeTimeStr,
      if (sched.isNight) 'napTime': sched.napStr,
    };
  }

  /// Generate 24-hour phase timeline for the circadian screen.
  List<Map<String, dynamic>> generatePhaseTimeline({
    required String shiftType,
    ShiftSchedule? schedule,
  }) {
    final sched = schedule ?? ShiftSchedule.defaultForType(shiftType);
    // A typical day of this shift: the same shift every day, sampled at the
    // middle of each hour with the same rule as the "now" phase, so the guide,
    // the clock and the current phase can never disagree.
    final type = sched.training ? AppConstants.shiftTraining : sched.type;
    final ref = DateTime(2026, 1, 15);
    Shift? everyDay(DateTime day) => sched.type == AppConstants.shiftOff
        ? null
        : Shift(id: 'template', date: day, type: type);
    final phases = <Map<String, dynamic>>[];

    for (int h = 0; h < 24; h++) {
      final now = ref.add(Duration(hours: h, minutes: 30));
      final focus = ShiftFocus.pick(
        now: now,
        shiftFor: everyDay,
        timesFor: (_) =>
            (start: sched.startTimeStr, end: sched.endTimeStr),
        sleepHours: sched.sleepHours,
      );
      final phase = phaseAt(now: now, focus: focus, schedule: sched);

      phases.add({
        'hour': h,
        'phase': phase,
      });
    }

    return phases;
  }

  static String _formatSteps(int steps) {
    if (steps >= 10000) {
      return '${(steps / 10000).toStringAsFixed(1)}만';
    }
    if (steps >= 1000) {
      return '${(steps / 1000).toStringAsFixed(1)}천';
    }
    return steps.toString();
  }
}
