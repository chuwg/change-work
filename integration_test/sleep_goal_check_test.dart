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

/// 목표 수면 시간: 설정에서 고르면 취침·카페인 알림 시각이 따라 움직이는지.
///
/// Tomorrow is a 06:00 day shift: 7h → bed 22:00, 8h → bed 21:00 tonight.
Future<void> hold(WidgetTester tester, String name, {int seconds = 3}) async {
  // ignore: avoid_print
  print('CHECKPOINT:$name');
  await idle(tester, seconds: seconds);
}

Future<void> idle(WidgetTester tester, {int seconds = 1}) async {
  for (int i = 0; i < seconds * 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

Future<void> centre(WidgetTester tester, Finder target) async {
  await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
  await idle(tester, seconds: 1);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('목표 수면 시간 실측', (tester) async {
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
    final times = AppConstants.defaultShiftTimes[AppConstants.shiftDay]!;
    await DatabaseService.instance.insertShifts([
      Shift(id: 'd0', date: today, type: AppConstants.shiftOff),
      Shift(
        id: 'd1',
        date: today.add(const Duration(days: 1)),
        type: AppConstants.shiftDay,
        startTime: times['start'],
        endTime: times['end'],
      ),
    ]);

    await tester.pumpWidget(const ProviderScope(child: ChangeApp()));
    await idle(tester, seconds: 4);
    await tester.tap(find.text('설정').last);
    await idle(tester, seconds: 2);

    final row = find.text('목표 수면 시간');
    await centre(tester, row);
    expect(find.text('7시간'), findsOneWidget, reason: '기본 7시간');
    await hold(tester, 'settings_default');

    await tester.tap(row);
    await idle(tester, seconds: 2);
    expect(find.byType(SimpleDialog), findsOneWidget);
    await hold(tester, 'picker');
    await tester.tap(find.descendant(
        of: find.byType(SimpleDialog), matching: find.text('8시간')));
    await idle(tester, seconds: 3);
    expect(prefs.getInt(AppConstants.sleepHoursKey), 8);
    expect(find.text('8시간'), findsOneWidget);
    await hold(tester, 'settings_8h');

    // The schedule actually moved: 06:00 shift − 8h sleep − 1h = 21:00.
    await centre(tester, find.text('알림 상태 확인'));
    await tester.tap(find.text('알림 상태 확인'));
    await idle(tester, seconds: 3);
    expect(find.textContaining('목표 취침 21:00 기준'), findsWidgets);
    expect(find.textContaining('목표 취침 22:00 기준'), findsNothing);
    final bedtime = find.textContaining('내일 주간근무');
    expect(bedtime, findsWidgets);
    await centre(tester, bedtime.first);
    await hold(tester, 'alerts_8h');
    await tester.pageBack();
    await idle(tester, seconds: 2);

    // Turning the sleep reminder off hides the goal row.
    final sleepSwitchLabel = find.text('스마트 수면 알림');
    await centre(tester, sleepSwitchLabel);
    final tile = find
        .ancestor(of: sleepSwitchLabel, matching: find.byType(Row))
        .first;
    await tester.tap(find.descendant(of: tile, matching: find.byType(Switch)));
    await idle(tester, seconds: 2);
    expect(find.text('목표 수면 시간'), findsNothing);
    await hold(tester, 'sleep_off');
  });
}
