import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import 'package:change/app.dart';
import 'package:change/models/shift.dart';
import 'package:change/services/calendar_sync_service.dart';
import 'package:change/services/database_service.dart';
import 'package:change/utils/constants.dart';

/// iPhone 캘린더 연동: 하루 종일·이모지 제목, 휴무 표시 끄기, 형식 버전 재동기화.
///
/// Grant calendar access before installing
/// (`simctl privacy <udid> grant calendar com.change.app.change`). At each
/// `CHECKPOINT:` the host reads the simulator's Calendar.sqlitedb.
const _rotation = ['day', 'day', 'evening', 'evening', 'night', 'night', 'off', 'off'];
const calendarSubtitle = '"교대리듬 근무" 캘린더로 추가돼요 · 가족과 공유 가능';

Future<void> hold(WidgetTester tester, String name, {int seconds = 4}) async {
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
  final settingsList = find.byType(ListView).last;
  await tester.scrollUntilVisible(target, 300,
      scrollable: find
          .descendant(of: settingsList, matching: find.byType(Scrollable))
          .first);
  await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
  await idle(tester, seconds: 1);
}

Future<void> tapSwitchOf(WidgetTester tester, Finder label) async {
  final tile = find.ancestor(of: label, matching: find.byType(Row)).first;
  await tester.tap(find.descendant(of: tile, matching: find.byType(Switch)));
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('캘린더 연동 형식 실측', (tester) async {
    await initializeDateFormatting('ko_KR', null);
    tz_data.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation('Asia/Seoul'));

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('onboarding_complete', true);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final start = today.subtract(const Duration(days: 4));
    await DatabaseService.instance.insertShifts([
      for (int i = 0; i < 16; i++)
        () {
          final type = _rotation[i % _rotation.length];
          final times = AppConstants.defaultShiftTimes[type];
          return Shift(
            id: 'cal-$i',
            date: start.add(Duration(days: i)),
            type: type,
            startTime: times?['start'],
            endTime: times?['end'],
          );
        }(),
    ]);

    await tester.pumpWidget(const ProviderScope(child: ChangeApp()));
    await idle(tester, seconds: 4);
    await tester.tap(find.text('설정').last);
    await idle(tester, seconds: 2);

    expect(find.text('휴무도 표시'), findsNothing,
        reason: '연동이 꺼져 있으면 휴무 스위치는 숨김');
    await centre(tester, find.text(calendarSubtitle));
    await tapSwitchOf(tester, find.text(calendarSubtitle));
    final done = find.text('캘린더 앱의 "교대리듬 근무" 캘린더에 근무를 표시했어요');
    bool shown = false;
    for (int i = 0; i < 60 && !shown; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      shown = done.evaluate().isNotEmpty;
    }
    if (!shown) {
      for (final t in find
          .descendant(of: find.byType(SnackBar), matching: find.byType(Text))
          .evaluate()) {
        // ignore: avoid_print
        print('SNACKBAR:${(t.widget as Text).data}');
      }
      await hold(tester, 'after_tap');
    }
    expect(shown, isTrue, reason: '캘린더 연동 완료 스낵바');
    await idle(tester, seconds: 2);

    await centre(tester, find.text('휴무도 표시'));
    await hold(tester, 'with_off');

    await tapSwitchOf(tester, find.text('휴무도 표시'));
    await idle(tester, seconds: 3);
    expect(prefs.getBool(AppConstants.calendarShowOffKey), isFalse);
    await hold(tester, 'without_off');

    // An update from the old layout: synced today but in format 1. The daily
    // check must still rewrite it.
    await prefs.setBool(AppConstants.calendarShowOffKey, true);
    await prefs.remove('calendar_sync_format');
    await CalendarSyncService.instance.syncIfStale();
    await idle(tester, seconds: 2);
    expect(prefs.getInt('calendar_sync_format'), 2);
    await hold(tester, 'after_format_bump');
  });
}
