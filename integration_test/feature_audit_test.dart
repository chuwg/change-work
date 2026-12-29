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
import 'package:change/utils/constants.dart';

import 'screenshot_test.dart' as demo;

/// 리듬·수면 분석·에너지 분석·이번 주 인사이트를 데모 데이터로 훑어본다.
///
/// Uses the App Store demo data (3-shift rotation, two weeks of sleep and
/// energy). Every screen is captured at `CHECKPOINT:` for the host.
Future<void> scrollDown(WidgetTester tester, {double by = 700}) async {
  await tester.drag(find.byType(Scrollable).last, Offset(0, -by));
  await demo.idle(tester, seconds: 2);
}

Future<void> back(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.arrow_back_ios_rounded).last);
  await demo.idle(tester, seconds: 2);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('기능 점검', (tester) async {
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
    await demo.seed(DateTime.now());

    await tester.pumpWidget(const ProviderScope(child: ChangeApp()));
    await demo.idle(tester, seconds: 5);
    await demo.hold(tester, 'home');
    await scrollDown(tester, by: 600);
    await demo.hold(tester, 'home_2');

    // 주간 리포트 → 이번 주 인사이트
    await tester.drag(find.byType(Scrollable).last, const Offset(0, 1200));
    await demo.idle(tester, seconds: 1);
    await tester.tap(find.text('주간 리포트'));
    await demo.idle(tester, seconds: 3);
    await demo.hold(tester, 'report_1');
    for (int i = 2; i <= 5; i++) {
      await scrollDown(tester);
      await demo.hold(tester, 'report_$i');
    }
    await back(tester);

    // 컨디션 → 리듬(서카디안), 수면 통계, 에너지 통계
    await tester.tap(find.text('컨디션').last);
    await demo.idle(tester, seconds: 4);
    await demo.hold(tester, 'condition');
    // The demo keeps each kind of night on time; a rotating roster alone is
    // not "irregular".
    expect(find.text('같은 근무인데 취침 시각이 들쭉날쭉해요'), findsNothing);

    await tester.tap(find.byTooltip('서카디안 리듬'));
    await demo.idle(tester, seconds: 3);
    expect(find.text('낮잠'), findsNothing, reason: '수면과 겹치는 낮잠 행 없음');
    for (int i = 1; i <= 4; i++) {
      await demo.hold(tester, 'circadian_$i');
      await scrollDown(tester);
    }
    await back(tester);

    final statsLinks = find.text('통계');
    // ignore: avoid_print
    print('STATS_LINKS:${statsLinks.evaluate().length}');
    await tester.tap(statsLinks.first);
    await demo.idle(tester, seconds: 3);
    for (int i = 1; i <= 3; i++) {
      await demo.hold(tester, 'sleep_stats_$i');
      await scrollDown(tester);
    }
    // Demo sleep carries no shift stamp, like nights synced before the roster.
    expect(find.text('수면 기록이 쌓이면 분석 결과를 보여드립니다'), findsNothing,
        reason: '근무 유형별 수면 분석이 근무표로 채워져야 함');
    await back(tester);

    await tester.tap(find.text('통계').last);
    await demo.idle(tester, seconds: 3);
    for (int i = 1; i <= 3; i++) {
      await demo.hold(tester, 'energy_stats_$i');
      await scrollDown(tester);
    }
    await back(tester);

    // 설정 → 취침 알림 받을 때: 30분 전으로 바꾸면 알림 계획이 따라 움직인다.
    await tester.tap(find.text('설정').last);
    await demo.idle(tester, seconds: 2);
    final leadRow = find.text('취침 알림');
    await Scrollable.ensureVisible(tester.element(leadRow), alignment: 0.5);
    await demo.idle(tester, seconds: 1);
    expect(find.text('취침 시각에'), findsOneWidget, reason: '기본값');
    await demo.hold(tester, 'settings_lead_default');
    await tester.tap(leadRow);
    await demo.idle(tester, seconds: 2);
    await demo.hold(tester, 'lead_picker');
    await tester.tap(find.descendant(
        of: find.byType(SimpleDialog), matching: find.text('취침 30분 전')));
    await demo.idle(tester, seconds: 3);
    expect(prefs.getInt(AppConstants.bedtimeLeadKey), 30);
    expect(find.text('취침 30분 전'), findsOneWidget);
    await demo.hold(tester, 'settings_lead_30');

    final status = find.text('알림 상태 확인');
    await Scrollable.ensureVisible(tester.element(status), alignment: 0.5);
    await demo.idle(tester, seconds: 1);
    await tester.tap(status);
    await demo.idle(tester, seconds: 3);
    final early = find.textContaining('목표예요');
    expect(early, findsWidgets, reason: '30분 앞당긴 취침 알림');
    await Scrollable.ensureVisible(tester.element(early.first), alignment: 0.4);
    await demo.idle(tester, seconds: 1);
    await demo.hold(tester, 'alerts_lead_30');
  });
}
