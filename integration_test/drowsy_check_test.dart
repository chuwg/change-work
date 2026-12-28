import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import 'package:change/app.dart';
import 'package:change/models/shift.dart';
import 'package:change/models/sleep_record.dart';
import 'package:change/providers/schedule_provider.dart';
import 'package:change/services/database_service.dart';
import 'package:change/services/notification_plan.dart';
import 'package:change/services/notification_scheduler.dart';

/// Drives the drowsy-commute alert end to end on a simulator: a night shift
/// tonight, last night's sleep on record, then the settings toggle and the
/// notification status screen, with the OS pending queue re-read each time.
///
/// Must run between 16:00 and 06:00 local time: the shift below starts at
/// 18:00, and sleep only counts within 2h of the start.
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

final _plugin = FlutterLocalNotificationsPlugin();

Future<List<PendingNotificationRequest>> pendingDrowsy() async {
  final pending = await _plugin.pendingNotificationRequests();
  // ignore: avoid_print
  print('PENDING_ALL:${pending.length} ${pending.map((p) => p.id).toList()}');
  final ids = {
    for (int i = 0; i < NotificationPlanner.slots; i++)
      NotificationPlanner.drowsyBaseId + i
  };
  final drowsy = pending.where((p) => ids.contains(p.id)).toList();
  // ignore: avoid_print
  print('PENDING_DROWSY:${drowsy.map((p) => '${p.id}|${p.title}|${p.body}').toList()}');
  return drowsy;
}

Future<void> toggleDrowsy(WidgetTester tester) async {
  const title = '퇴근길 졸음 알림';
  final tile = find.ancestor(of: find.text(title), matching: find.byType(Row)).first;
  await tester.tap(find.descendant(of: tile, matching: find.byType(Switch)));
  await idle(tester, seconds: 2);
}

Future<void> scrollSettingsTo(WidgetTester tester, Finder target) async {
  await tester.scrollUntilVisible(target, 300,
      scrollable: find
          .descendant(of: find.byType(ListView).last, matching: find.byType(Scrollable))
          .first);
  await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
  await idle(tester, seconds: 1);
}

Future<void> openStatusAndFind(WidgetTester tester, String cp, {required bool expectAlert}) async {
  await scrollSettingsTo(tester, find.text('알림 상태 확인'));
  await tester.tap(find.text('알림 상태 확인'));
  await idle(tester, seconds: 3);
  final label = find.text('퇴근 졸음 체크');
  if (expectAlert) {
    // One per upcoming night shift; tonight's is the first.
    await tester.scrollUntilVisible(label.first, 200,
        scrollable: find.byType(Scrollable).last);
    await Scrollable.ensureVisible(tester.element(label.first), alignment: 0.3);
    await idle(tester, seconds: 1);
    expect(label, findsWidgets);
    expect(find.textContaining('최근 24시간 수면 2시간, 깨어 있은 지 22시간째예요'), findsOneWidget);
    expect(find.text('내일 06:10'), findsWidgets);
  } else {
    for (int i = 0; i < 8; i++) {
      expect(label, findsNothing);
      await tester.drag(find.byType(Scrollable).last, const Offset(0, -500));
      await idle(tester, seconds: 1);
    }
  }
  await hold(tester, cp);
  await tester.pageBack();
  await idle(tester, seconds: 2);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('퇴근길 졸음 알림 실측', (tester) async {
    await initializeDateFormatting('ko_KR', null);
    tz_data.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation('Asia/Seoul'));
    // Same plugin singleton NotificationService uses, initialised without the
    // permission prompt that would block on a system alert.
    await _plugin.initialize(const InitializationSettings(
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
    ));
    await tester.pumpWidget(const ProviderScope(child: ChangeApp()));
    await idle(tester, seconds: 3);

    for (int i = 0; i < 3; i++) {
      await tester.tap(find.text('다음'));
      await idle(tester, seconds: 1);
    }
    await tester.tap(find.text('시작하기'));
    await idle(tester, seconds: 4);

    final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    // Tonight: 18:00–06:00 night shift, reusing the day's row id.
    final existing = container.read(scheduleProvider).shifts[today];
    await DatabaseService.instance.insertShift(Shift(
      id: existing?.id ?? 'drowsy-check',
      date: today,
      type: 'night',
      startTime: '18:00',
      endTime: '06:00',
    ));
    await container.read(scheduleProvider.notifier).loadShiftsForMonth(today.year, today.month);

    // Last night: 00:00–08:00, as a HealthKit import would file it.
    await DatabaseService.instance.insertSleepRecord(SleepRecord(
      id: 'drowsy-check-sleep',
      date: today,
      bedTime: today,
      wakeTime: today.add(const Duration(hours: 8)),
      quality: 3,
      source: 'healthkit',
    ));
    await NotificationScheduler.rescheduleForSchedule(container.read(scheduleProvider));
    await idle(tester, seconds: 1);

    final plan = await NotificationScheduler.buildPlan(container.read(scheduleProvider));
    final planned = plan.where((p) => p.kind == NotificationKind.drowsyCommute).toList();
    // ignore: avoid_print
    print('PLAN_DROWSY:${planned.map((p) => '${p.id}|${p.time}|${p.title}|${p.body}').toList()}');
    expect(planned.first.title, '퇴근길 졸음 위험이 높아요');
    final queued = await pendingDrowsy();
    // ignore: avoid_print
    print('OS_QUEUE_HAS_DROWSY:${queued.isNotEmpty}');

    await tester.tap(find.text('설정').last);
    await idle(tester, seconds: 2);
    await scrollSettingsTo(tester, find.text('퇴근길 졸음 알림'));
    await hold(tester, 'drowsy_toggle_on');

    await openStatusAndFind(tester, 'status_with_alert', expectAlert: true);

    // Off: gone from the OS queue and from the status screen.
    await scrollSettingsTo(tester, find.text('퇴근길 졸음 알림'));
    await toggleDrowsy(tester);
    await hold(tester, 'drowsy_toggle_off');
    // ignore: avoid_print
    print('AFTER_OFF_PLAN_DROWSY:${(await NotificationScheduler.buildPlan(container.read(scheduleProvider))).where((p) => p.kind == NotificationKind.drowsyCommute).length}');
    await pendingDrowsy();
    await openStatusAndFind(tester, 'status_without_alert', expectAlert: false);

    // Back on.
    await scrollSettingsTo(tester, find.text('퇴근길 졸음 알림'));
    await toggleDrowsy(tester);
    await pendingDrowsy();
    await hold(tester, 'drowsy_toggle_back_on');

    // Pick "30분 뒤": the row shows it, the alert moves to 06:30 and the
    // recovery guide steps back to 06:40.
    expect(find.text('근무 끝나고 10분 뒤'), findsOneWidget);
    await tester.tap(find.text('근무 끝나고 10분 뒤'));
    await idle(tester, seconds: 1);
    expect(find.text('근무 끝나기 10분 전'), findsNothing);
    await hold(tester, 'offset_dialog', seconds: 2);
    await tester.tap(find.text('근무 끝나고 30분 뒤'));
    await idle(tester, seconds: 2);
    expect(find.text('근무 끝나고 30분 뒤'), findsOneWidget);
    await hold(tester, 'offset_picked');

    final moved = await NotificationScheduler.buildPlan(container.read(scheduleProvider));
    final drowsyAt = moved.firstWhere((p) => p.kind == NotificationKind.drowsyCommute).time;
    final recoveryAt = moved.firstWhere((p) => p.kind == NotificationKind.recovery).time;
    // ignore: avoid_print
    print('MOVED:drowsy=$drowsyAt recovery=$recoveryAt');
    expect(drowsyAt, today.add(const Duration(days: 1, hours: 6, minutes: 30)));
    expect(recoveryAt, today.add(const Duration(days: 1, hours: 6, minutes: 40)));

    await scrollSettingsTo(tester, find.text('알림 상태 확인'));
    await tester.tap(find.text('알림 상태 확인'));
    await idle(tester, seconds: 3);
    final label = find.text('퇴근 졸음 체크');
    await tester.scrollUntilVisible(label.first, 200, scrollable: find.byType(Scrollable).last);
    await Scrollable.ensureVisible(tester.element(label.first), alignment: 0.3);
    await idle(tester, seconds: 1);
    expect(find.text('내일 06:30'), findsWidgets);
    expect(find.text('내일 06:40'), findsWidgets);
    await hold(tester, 'status_offset_30');
  });
}
