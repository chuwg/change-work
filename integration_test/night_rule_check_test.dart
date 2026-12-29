import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import 'package:change/app.dart';
import 'package:change/models/shift.dart';
import 'package:change/services/database_service.dart';
import 'package:change/utils/constants.dart';

import 'sleep_goal_check_test.dart' show hold, idle, centre;

/// 야간근무 수면 규칙: 하루 합계 7시간 = 퇴근 후 본수면 + 출근 전 90분 낮잠.
///
/// Yesterday, today and tomorrow are 22:00–06:00 night shifts, so the alerts
/// and the 리듬 screen must both show 07:00–12:30 sleep, a 19:30–21:00 nap
/// and a 01:00 caffeine cutoff.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('야간 수면 규칙 실측', (tester) async {
    await initializeDateFormatting('ko_KR', null);
    tz_data.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation('Asia/Seoul'));
    await FlutterLocalNotificationsPlugin().initialize(const InitializationSettings(
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
    ));

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('onboarding_complete', true);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final times = AppConstants.defaultShiftTimes[AppConstants.shiftNight]!;
    await DatabaseService.instance.insertShifts([
      for (int i = -1; i <= 1; i++)
        Shift(
          id: 'n$i',
          date: today.add(Duration(days: i)),
          type: AppConstants.shiftNight,
          startTime: times['start'],
          endTime: times['end'],
        ),
    ]);

    await tester.pumpWidget(const ProviderScope(child: ChangeApp()));
    await idle(tester, seconds: 4);

    // 리듬
    await tester.tap(find.text('컨디션').last);
    await idle(tester, seconds: 3);
    await tester.tap(find.byTooltip('서카디안 리듬'));
    await idle(tester, seconds: 3);
    await hold(tester, 'circadian_top');
    final nap = find.text('출근 전 낮잠');
    await centre(tester, nap);
    expect(find.text('퇴근 후 수면'), findsOneWidget);
    expect(find.text('07:00'), findsOneWidget);
    expect(find.text('12:30'), findsOneWidget);
    expect(find.text('19:30~21:00'), findsOneWidget);
    expect(find.text('01:00'), findsOneWidget, reason: '카페인 컷오프');
    await hold(tester, 'circadian_times');
    await tester.drag(find.byType(Scrollable).last, const Offset(0, -700));
    await idle(tester, seconds: 2);
    await hold(tester, 'circadian_guide');
    await tester.tap(find.byIcon(Icons.arrow_back_ios_rounded).last);
    await idle(tester, seconds: 2);

    // 알림 상태
    await tester.tap(find.text('설정').last);
    await idle(tester, seconds: 2);
    await centre(tester, find.text('알림 상태 확인'));
    await tester.tap(find.text('알림 상태 확인'));
    await idle(tester, seconds: 3);
    expect(find.textContaining('90분 이내로 낮잠'), findsWidgets);
    expect(find.textContaining('퇴근 후 07:00 수면 기준'), findsWidgets);
    expect(find.textContaining('7시간은 충분히'), findsNothing);
    // Nights on day −1..+1, off after. The off day right after the last night
    // (+2) would put 23:00 mid-shift and is dropped; +3..+6 stay: 4 cutoffs.
    expect(find.textContaining('목표 취침 23:00'), findsNWidgets(4));
    final caffeine = find.textContaining('퇴근 후 07:00 수면 기준').first;
    await centre(tester, caffeine);
    await hold(tester, 'alerts_1');
    final recovery = find.textContaining('5시간 반 이상');
    expect(recovery, findsWidgets, reason: '회복 가이드: 본수면 5.5h + 낮잠');
    await centre(tester, recovery.first);
    await hold(tester, 'alerts_2');
    final noon = find.textContaining('합계 7시간 이상');
    expect(noon, findsWidgets);
    await centre(tester, noon.first);
    await hold(tester, 'alerts_3');
  });
}
