import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'package:change/app.dart';
import 'package:change/services/notification_service.dart';
import 'package:change/services/widget_service.dart';

/// A first launch the way App Review sees it: a fresh install started the way
/// `main()` starts the app, then straight through onboarding to the home tab.
///
/// The notification permission prompt is left pending (a system alert the
/// test cannot answer); synthetic taps still reach Flutter underneath it.
/// Pass `--dart-define=BIRTH_YEAR=1990` to also fill in the profile page.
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

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('새로 설치 → 온보딩 → 시작하기 → 홈', (tester) async {
    final errors = <String>[];
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      errors.add('FlutterError: ${details.exceptionAsString()}\n${details.stack}');
    };
    PlatformDispatcher.instance.onError = (e, st) {
      errors.add('Uncaught: $e\n$st');
      return true;
    };

    // ignore: avoid_print
    print('TZ_NOW:${DateTime.now()} ${DateTime.now().timeZoneName} ${DateTime.now().timeZoneOffset}');

    await initializeDateFormatting('ko_KR', null);
    unawaited(NotificationService.instance.initialize());
    await WidgetService.instance.initialize();

    await tester.pumpWidget(const ProviderScope(child: ChangeApp()));
    await idle(tester, seconds: 3);
    await hold(tester, 'welcome', seconds: 1);

    await tester.tap(find.text('다음'));
    await idle(tester, seconds: 1);

    const birthYear = String.fromEnvironment('BIRTH_YEAR');
    if (birthYear.isNotEmpty) {
      await tester.enterText(find.byType(TextField).first, birthYear);
      await idle(tester, seconds: 1);
      FocusManager.instance.primaryFocus?.unfocus();
      await idle(tester, seconds: 1);
    }

    await tester.tap(find.text('다음'));
    await idle(tester, seconds: 1);
    await tester.tap(find.text('다음'));
    await idle(tester, seconds: 1);
    await hold(tester, 'ready', seconds: 1);

    final sw = Stopwatch()..start();
    await tester.tap(find.text('시작하기'));
    bool home = false;
    for (int i = 0; i < 150 && !home; i++) {
      await idle(tester);
      home = find.byType(MainShell).evaluate().isNotEmpty;
    }
    // ignore: avoid_print
    print('REACHED_HOME:$home after ${sw.elapsedMilliseconds}ms');
    await hold(tester, 'after_start', seconds: 2);

    // ignore: avoid_print
    print('ERRORS:${errors.length}\n${errors.take(5).join('\n----\n')}');
    FlutterError.onError = previous;
    expect(home, isTrue, reason: errors.join('\n'));
  });
}
