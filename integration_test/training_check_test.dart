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

/// 교육일: 달력에서 휴무를 교육으로 바꾸기, 홈·근무 시간 설정·알림 상태 표시.
///
/// Today is seeded as an off day and changed to 교육 through the edit sheet;
/// tomorrow is seeded as 교육 so its departure reminder is always ahead.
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

Shift seeded(DateTime day, String type, String id) {
  final times = AppConstants.defaultShiftTimes[type];
  return Shift(
    id: id,
    date: day,
    type: type,
    startTime: times?['start'],
    endTime: times?['end'],
  );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('교육일 실측', (tester) async {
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
    DateTime day(int offset) => today.add(Duration(days: offset));
    await DatabaseService.instance.insertShifts([
      seeded(day(-2), AppConstants.shiftNight, 'd-2'),
      seeded(day(-1), AppConstants.shiftOff, 'd-1'),
      seeded(day(0), AppConstants.shiftOff, 'today-row'),
      seeded(day(1), AppConstants.shiftTraining, 'd1'),
      seeded(day(2), AppConstants.shiftDay, 'd2'),
    ]);

    await tester.pumpWidget(const ProviderScope(child: ChangeApp()));
    await idle(tester, seconds: 4);

    // Calendar: legend, then today's 휴무 → 교육 through the edit sheet.
    await tester.tap(find.text('캘린더').last);
    await idle(tester, seconds: 3);
    expect(find.text('교육'), findsWidgets, reason: '범례에 교육');
    await tester.tap(find.byIcon(Icons.edit_rounded).first);
    await idle(tester, seconds: 2);
    expect(find.text('근무 수정'), findsOneWidget);
    await hold(tester, 'edit_sheet');
    await tester.tap(find.descendant(
        of: find.byType(BottomSheet), matching: find.text('교육')));
    await idle(tester, seconds: 3);
    expect(find.text('09:00 - 18:00'), findsOneWidget, reason: '교육 기본 시간');
    await hold(tester, 'calendar');

    final rows = await DatabaseService.instance.getAllShifts();
    final todayRows = rows.where((s) =>
        s.date.year == today.year &&
        s.date.month == today.month &&
        s.date.day == today.day);
    expect(todayRows, hasLength(1), reason: '날짜당 1행');
    expect(todayRows.single.id, 'today-row', reason: '기존 행 id 재사용');
    expect(todayRows.single.type, AppConstants.shiftTraining);
    // ignore: avoid_print
    print('TODAY_ROW:${todayRows.single.type} ${todayRows.single.startTime}-${todayRows.single.endTime}');

    // Home shows today as 교육.
    await tester.tap(find.text('홈').last);
    await idle(tester, seconds: 3);
    expect(find.text('교육'), findsWidgets);
    await hold(tester, 'home');

    // Settings → 근무 시간 설정 lists 교육 with its default hours.
    await tester.tap(find.text('설정').last);
    await idle(tester, seconds: 2);
    await Scrollable.ensureVisible(tester.element(find.text('근무 시간 설정')),
        alignment: 0.5);
    await idle(tester, seconds: 1);
    await tester.tap(find.text('근무 시간 설정'));
    await idle(tester, seconds: 3);
    final trainingCard = find.text('교육');
    await Scrollable.ensureVisible(tester.element(trainingCard), alignment: 0.5);
    await idle(tester, seconds: 1);
    expect(find.text('09:00'), findsWidgets);
    expect(find.text('18:00'), findsWidgets);
    expect(find.text('오후 근무'), findsOneWidget);
    expect(find.text('저녁 근무'), findsNothing);
    await hold(tester, 'shift_times');
    await tester.pageBack();
    await idle(tester, seconds: 2);

    // Notification status: tomorrow's 교육 gets a departure reminder.
    await Scrollable.ensureVisible(tester.element(find.text('알림 상태 확인')),
        alignment: 0.5);
    await idle(tester, seconds: 1);
    await tester.tap(find.text('알림 상태 확인'));
    await idle(tester, seconds: 3);
    final departure = find.textContaining('교육 09:00 시작');
    expect(departure, findsWidgets, reason: '교육 출발 알림');
    await Scrollable.ensureVisible(tester.element(departure.first),
        alignment: 0.3);
    await idle(tester, seconds: 1);
    // Tomorrow's 09:00 class: wind down at 23:00 tonight, caffeine off at 17:00.
    expect(find.textContaining('목표 취침 23:00 기준'), findsWidgets);
    expect(find.textContaining('목표 취침 01:00'), findsNothing);
    final bedtime = find.textContaining('내일 교육, 지금 잠들면');
    expect(bedtime, findsWidgets);
    await hold(tester, 'alerts');
    await Scrollable.ensureVisible(tester.element(bedtime.first),
        alignment: 0.5);
    await idle(tester, seconds: 1);
    await hold(tester, 'alerts_bedtime');
  });
}
