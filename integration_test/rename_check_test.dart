import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import 'package:change/app.dart';
import 'package:change/services/calendar_sync_service.dart';
import 'package:change/services/widget_service.dart';

/// Drives the real app on a simulator for the 교대리듬 rename / salary removal.
///
/// Mirrors main() minus notification setup: initialize() asks for permission
/// and blocks on a system alert Flutter cannot tap. Each `CHECKPOINT:` line is a cue for
/// the host to grab a simulator screenshot while the test holds still.
///
/// Run with `--dart-define=PHASE=fresh` on a fresh install (onboarding →
/// home → settings → calendar on). `PHASE=calendar` only turns the calendar
/// on; `PHASE=resync` waits for the host to link an existing calendar, then
/// syncs once (the upgrade path for calendars made before the rename).
const phase = String.fromEnvironment('PHASE', defaultValue: 'fresh');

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

const calendarSubtitle = '"교대리듬 근무" 캘린더로 추가돼요 · 가족과 공유 가능';

Future<void> turnOnCalendar(WidgetTester tester) async {
  final settingsList = find.byType(ListView).last;
  await tester.scrollUntilVisible(find.text(calendarSubtitle), 300,
      scrollable: find.descendant(
          of: settingsList, matching: find.byType(Scrollable)).first);
  // Centre it: ensureVisible alone parks the tile under the top edge, where
  // the tap misses.
  await Scrollable.ensureVisible(tester.element(find.text(calendarSubtitle)),
      alignment: 0.5);
  await idle(tester, seconds: 1);
  await hold(tester, 'settings_calendar');

  final tile = find.ancestor(
      of: find.text(calendarSubtitle), matching: find.byType(Row)).first;
  await tester.tap(find.descendant(of: tile, matching: find.byType(Switch)));
  // The SnackBar only lives 4s, so look for it while waiting, not after.
  final done = find.text('캘린더 앱의 "교대리듬 근무" 캘린더에 근무를 표시했어요');
  bool shown = false;
  for (int i = 0; i < 60 && !shown; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    shown = done.evaluate().isNotEmpty;
  }
  expect(shown, isTrue, reason: '캘린더 연동 완료 스낵바');
  await hold(tester, 'calendar_enabled', seconds: 1);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('교대리듬 이름·급여 제거 실측', (tester) async {
    await initializeDateFormatting('ko_KR', null);
    // What NotificationService.initialize() sets up besides the permission.
    tz_data.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation('Asia/Seoul'));
    await WidgetService.instance.initialize();
    await tester.pumpWidget(const ProviderScope(child: ChangeApp()));
    await idle(tester, seconds: 3);

    if (phase == 'resync') {
      // Host points the app at a pre-existing "Change 근무" calendar here.
      await hold(tester, 'set_calendar_id', seconds: 12);
      final result = await CalendarSyncService.instance.syncNow();
      // ignore: avoid_print
      print('RESYNC_RESULT:$result');
      expect(result, CalendarSyncResult.synced);
      await hold(tester, 'resync_done', seconds: 2);
      return;
    }

    if (phase == 'calendar') {
      await tester.tap(find.text('설정').last);
      await idle(tester, seconds: 2);
      await turnOnCalendar(tester);
      return;
    }

    // Onboarding: welcome page
    expect(find.text('교대리듬에 오신 걸 환영해요'), findsOneWidget);
    expect(find.textContaining('Change'), findsNothing);
    expect(find.textContaining('급여'), findsNothing);
    await hold(tester, 'onboarding_welcome');

    for (int i = 0; i < 3; i++) {
      await tester.tap(find.text('다음'));
      await idle(tester, seconds: 1);
    }

    // Onboarding: ready page
    expect(find.textContaining('교대리듬이 당신의 교대근무 생활을'), findsOneWidget);
    expect(find.textContaining('급여'), findsNothing);
    await hold(tester, 'onboarding_ready');

    await tester.tap(find.text('시작하기'));
    await idle(tester, seconds: 4);

    // Home
    expect(find.text('교대리듬'), findsOneWidget);
    expect(find.textContaining('급여'), findsNothing);
    expect(find.textContaining('Change'), findsNothing);
    await hold(tester, 'home');

    // Home scrolled to the bottom: the salary card used to sit mid-page.
    final homeScroll = find.byType(Scrollable).first;
    for (int i = 0; i < 6; i++) {
      await tester.drag(homeScroll, const Offset(0, -500));
      await idle(tester, seconds: 1);
      expect(find.textContaining('급여'), findsNothing);
    }
    await hold(tester, 'home_bottom');

    // Settings: walk the whole (lazy) list so every tile gets built once.
    await tester.tap(find.text('설정').last);
    await idle(tester, seconds: 2);
    await hold(tester, 'settings_top');

    final settingsList = find.byType(ListView).last;
    bool sawCalendarTile = false;
    for (int i = 0; i < 12; i++) {
      expect(find.textContaining('급여'), findsNothing);
      if (find.text(calendarSubtitle).evaluate().isNotEmpty && !sawCalendarTile) {
        sawCalendarTile = true;
        await turnOnCalendar(tester);
      }
      await tester.drag(settingsList, const Offset(0, -400));
      await idle(tester, seconds: 1);
    }
    expect(sawCalendarTile, isTrue);
    await hold(tester, 'settings_bottom');

    // Upgrade path: the host renames the calendar back to the pre-rename
    // default while this holds, then the next sync must migrate the title.
    await hold(tester, 'rename_window', seconds: 15);
    final result = await CalendarSyncService.instance.syncNow();
    // ignore: avoid_print
    print('RESYNC_RESULT:$result');
    expect(result, CalendarSyncResult.synced);
    await hold(tester, 'resync_done', seconds: 3);
  });
}
