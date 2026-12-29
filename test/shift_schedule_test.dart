import 'package:change/services/ai_health_service.dart';
import 'package:change/utils/constants.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a training day is coached as a day shift with its own hours', () {
    final s = ShiftSchedule.defaultForType(AppConstants.shiftTraining);
    expect(s.type, AppConstants.shiftDay);
    expect(s.startTimeStr, '09:00');
    expect(s.endTimeStr, '18:00');
  });

  test('training bedtime is capped at 23:00, like the notification', () {
    final s = ShiftSchedule.fromTimeStrings(
        AppConstants.shiftTraining, '09:00', '18:00');
    expect(s.recommendedBedTimeStr, '23:00');
    expect(s.caffeineCutoffStr, '17:00');
    expect(s.recommendedWakeTimeStr, '08:00');
  });

  test('an early class and a day shift keep start − 8h', () {
    expect(
        ShiftSchedule.fromTimeStrings(
                AppConstants.shiftTraining, '06:30', '15:00')
            .recommendedBedTimeStr,
        '22:30');
    expect(
        ShiftSchedule.fromTimeStrings(AppConstants.shiftDay, '09:00', '18:00')
            .recommendedBedTimeStr,
        '01:00');
  });

  test('the coach follows the sleep goal', () {
    expect(
        ShiftSchedule.fromTimeStrings(AppConstants.shiftDay, '06:00', '14:00',
                sleepHours: 8)
            .recommendedBedTimeStr,
        '21:00');
    expect(
        ShiftSchedule.fromTimeStrings(
                AppConstants.shiftTraining, '09:00', '18:00',
                sleepHours: 6)
            .recommendedBedTimeStr,
        '23:00');
    // Night: main sleep after the shift, goal − 90 min nap.
    final night =
        ShiftSchedule.defaultForType(AppConstants.shiftNight, sleepHours: 9);
    expect(night.recommendedBedTimeStr, '07:00');
    expect(night.recommendedWakeTimeStr, '14:30');
    expect(night.napStr, '19:30~21:00');
    expect(night.caffeineCutoffStr, '01:00');
  });
}
