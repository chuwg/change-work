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
import 'package:change/models/energy_record.dart';
import 'package:change/models/shift.dart';
import 'package:change/models/sleep_record.dart';
import 'package:change/services/database_service.dart';
import 'package:change/utils/constants.dart';

/// App Store screenshots with believable demo data.
///
/// A 3-shift rotation (주주오오야야휴휴) started 20 days ago, so today is the
/// first night shift; two weeks of sleep and energy that fit those shifts.
/// Each `CHECKPOINT:<name>` is the host's cue to run
/// `xcrun simctl io <udid> screenshot <name>.png` while the test holds still.
const _rotation = ['day', 'day', 'evening', 'evening', 'night', 'night', 'off', 'off'];
const _historyDays = 20;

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

DateTime at(DateTime day, int hour, int minute) =>
    DateTime(day.year, day.month, day.day, hour, minute);

String typeOn(DateTime today, DateTime day) {
  final i = day.difference(today).inDays + _historyDays;
  return _rotation[i % _rotation.length];
}

Future<void> seed(DateTime now) async {
  final today = DateTime(now.year, now.month, now.day);
  final start = today.subtract(const Duration(days: _historyDays));

  final shifts = <Shift>[];
  for (int i = 0; i < _historyDays + 90; i++) {
    final day = start.add(Duration(days: i));
    final type = typeOn(today, day);
    final times = AppConstants.defaultShiftTimes[type];
    shifts.add(Shift(
      id: 'demo-shift-$i',
      date: day,
      type: type,
      startTime: times?['start'],
      endTime: times?['end'],
    ));
  }
  await DatabaseService.instance.insertShifts(shifts);

  int n = 0;
  Future<void> sleep(DateTime bed, DateTime wake, int quality) async {
    if (wake.isAfter(now)) return;
    await DatabaseService.instance.insertSleepRecord(SleepRecord(
      id: 'demo-sleep-${n++}',
      date: DateTime(wake.year, wake.month, wake.day),
      bedTime: bed,
      wakeTime: wake,
      quality: quality,
      source: 'healthkit',
    ));
  }

  for (int back = 14; back >= 0; back--) {
    final d = today.subtract(Duration(days: back));
    final prev = d.subtract(const Duration(days: 1));
    final type = typeOn(today, d);
    final jitter = (back * 7) % 25 - 12;
    if (typeOn(today, prev) == 'night') {
      await sleep(at(d, 7, 10 + jitter), at(d, 12, 40), 3);
      if (type == 'night') await sleep(at(d, 16, 30), at(d, 18, 20), 3);
    } else if (type == 'day') {
      await sleep(at(prev, 21, 50 + jitter), at(d, 5, 0), 4);
    } else if (type == 'evening') {
      await sleep(at(prev, 23, 55 + jitter), at(d, 7, 50), 4);
    } else if (type == 'night') {
      await sleep(at(prev, 23, 50 + jitter), at(d, 7, 40), 4);
      await sleep(at(d, 15, 0), at(d, 16, 10), 3);
    } else {
      await sleep(at(prev, 23, 20 + jitter), at(d, 8, 20), 5);
    }
  }

  const energyByType = {
    'day': [4, 3, 2],
    'evening': [4, 4, 3],
    'night': [3, 3, 4],
    'off': [5, 4, 4],
  };
  for (int back = 7; back >= 0; back--) {
    final d = today.subtract(Duration(days: back));
    final type = typeOn(today, d);
    final levels = energyByType[type]!;
    final hours = [9, 14, 20];
    for (int k = 0; k < 3; k++) {
      final t = at(d, hours[k], 10);
      if (t.isAfter(now)) continue;
      final level = (levels[k] + ((back + k) % 3 == 0 ? -1 : 0)).clamp(1, 5);
      await DatabaseService.instance.insertEnergyRecord(EnergyRecord(
        id: 'demo-energy-$back-$k',
        date: d,
        timestamp: t,
        energyLevel: level,
        shiftType: type,
      ));
    }
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('App Store 스크린샷', (tester) async {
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
    await seed(DateTime.now());

    await tester.pumpWidget(const ProviderScope(child: ChangeApp()));
    await idle(tester, seconds: 5);
    await hold(tester, 'home');

    await tester.tap(find.text('캘린더').last);
    await idle(tester, seconds: 3);
    await hold(tester, 'calendar');

    await tester.tap(find.text('컨디션').last);
    await idle(tester, seconds: 4);
    await hold(tester, 'condition');
    await tester.drag(find.byType(Scrollable).last, const Offset(0, -600));
    await idle(tester, seconds: 2);
    await hold(tester, 'condition_2');

    await tester.tap(find.text('설정').last);
    await idle(tester, seconds: 2);
    await tester.tap(find.text('알림 상태 확인'));
    await idle(tester, seconds: 3);
    final header = find.textContaining('예정된 알림');
    await Scrollable.ensureVisible(tester.element(header));
    await idle(tester, seconds: 2);
    await hold(tester, 'alerts');
  });
}
