# 교대리듬 (구 Change)

교대근무자 건강 관리 Flutter 앱 — iOS + watchOS(워치앱·컴플리케이션) + 위젯. Riverpod, sqflite, flutter_local_notifications, `health` 패키지.
할일·결정 이력은 옵시디언 `03-개발/change/change.md`.

## 명령

- 테스트: `flutter test` — 알림·근무 날짜 로직을 고치면 `test/notification_plan_test.dart`, `test/shift_db_test.dart` 는 반드시 돌린다.
- 워치 빌드 확인: `xcodebuild -workspace ios/Runner.xcworkspace -scheme ChangeWatch -destination 'generic/platform=watchOS Simulator' CODE_SIGNING_ALLOWED=NO build` — 유니버설 시뮬레이터 빌드가 실패하면 `ONLY_ACTIVE_ARCH=YES ARCHS=arm64` 추가.
- `flutter build ios` 는 워치 컴패니언 때문에 `-d` 없이는 실패한다.
- 워치 스크린샷: `tool/capture_watch_screenshots.sh "<시뮬레이터명>" <접두사>`
- iPhone·iPad 스크린샷: `integration_test/screenshot_test.dart` 가 데모 데이터를 넣고 `CHECKPOINT:<이름>` 마다 멈춘다 — 그때 `simctl io <udid> screenshot` 으로 캡처, 상태표시줄은 `simctl status_bar <udid> override --time 9:41`. 6.9"는 iPhone 16 Pro Max(1320×2868), 13"는 iPad Pro 13 M4(2064×2752). 결과는 `screenshots/iphone_6.9`, `screenshots/ipad_13`.
- 업로드: `xcrun altool --validate-app` 먼저(실패해도 빌드번호 안 씀) → `--upload-app`. API 키는 `~/.appstoreconnect/private_keys/`, Issuer ID는 `~/.appstoreconnect/issuer_id`.

## 알림 — 가장 자주 깨지는 곳

- 알림 시각·문구는 `lib/services/notification_plan.dart` 의 `NotificationPlanner.build` 한 곳에서만 정한다(알림 상태 화면·테스트가 공유).
- 재예약은 `NotificationScheduler.rescheduleForSchedule(state)` 로만 — 이전 슬롯을 먼저 취소해 중복을 막는다.
- iOS 27은 알림 권한이 없으면 `zonedSchedule` 이 예외(UNErrorDomain 2003)를 던진다 — `_schedule` 이 권한 없음이면 삼킨다. 알림 실패가 근무 저장·온보딩 흐름을 막으면 안 된다(1.0.15 심사 거절 원인).
- `zonedSchedule` 직접 호출 금지 — `NotificationService._schedule` 이 Android 12+ exact 실패를 inexact로 폴백한다.
- 슬롯 ID: 스마트수면 1100~1106, 근무 2000~2006, 동기부여 3000, 사전알림 4000~4006, 카페인 5000~5006, 주간리포트 6000(플래너 밖·`reservedIds`), 회복가이드 7000~7006, 퇴근졸음 8000~8006. 새 알림은 겹치지 않는 대역을 쓴다.
- 수면·낮잠·카페인 알림은 해당 근무 **당일** 기준(취침 = 근무 시작 − 목표 수면 − 1h). "내일 근무 + 오늘 날짜"로 짜면 야간 낮잠 알림이 하루 일찍 뜬다.
- 야간근무는 본수면이 퇴근 후(종료 + 1h, 목표 − 90분)이고 근무 전엔 90분 낮잠(시작 − 1h − 90분)만, 카페인 마감은 퇴근 후 수면 − 6h. 리듬 화면(`ShiftSchedule`·`phaseAt`)도 같은 규칙을 `NotificationPlanner` 에서 가져다 쓴다.

## 데이터

- `shifts` 는 날짜당 1행 — 근무 수정 시 기존 행 id를 재사용한다. 새 uuid를 만들면 옛 근무가 되살아난다.
- `loadShiftsForMonth` 는 그 달 캐시를 비우고 다시 채운다 — merge 하면 지운 근무가 알림으로 되살아난다.
- DB 버전 6. 백업 복원은 모르는 컬럼을 버리므로 컬럼 추가는 호환된다.
- `health` 는 사용 전 `Health().configure()` 필수 — 빠지면 iOS 수면 데이터 0건.
- HealthKit 동기화를 먼저 await 한 뒤 `healthProvider.refreshHealthData()`. `HealthSyncNotifier` 설정은 비동기 로드라 `syncEnabled` 를 바로 읽으면 항상 false.

## 화면

- `MainShell` 은 `IndexedStack` — 탭의 `initState` 는 앱 시작 때 한 번뿐이다. 탭이 보일 때 갱신하려면 `tabIndexProvider` 를 `ref.listen`.

## 네이티브·워치

- 네이티브 채널은 `AppDelegate` 에서 `self.registrar(forPlugin:)?.messenger()` 로 등록한다 — UIScene이라 `window` 가 nil이고 rootViewController 방식은 조용히 실패한다. 채널: `com.change.app/watch`, `/calendar`, `/icloud`.
- 채널을 바꾸면 빌드 성공으로 끝내지 말고 시뮬레이터에서 실제 호출이 응답하는지 확인한다.
- 워치↔폰은 WatchConnectivity만(App Group은 기기 간 공유 안 됨): 폰→워치 `updateApplicationContext`, 워치→폰 `transferUserInfo`.
- 워치·위젯의 "오늘"은 날짜가 든 `widget_week_shifts` 에서 도출한다 — `widget_today_*` 는 구버전 폴백용 스냅샷.
- 워치 뷰는 `WatchScheduleStore`(ObservableObject)로만 읽는다 — `let` 으로 읽으면 갱신되지 않는다.
- `ios/ChangeWidget/WidgetDataReader.swift` 는 Runner·워치·컴플리케이션 3타깃 공용이다.
- 워치 타깃에 `SUPPORTED_PLATFORMS = "watchos watchsimulator"` 필수.
- 출발 알림은 폰 단독, 워치는 근무 종료 알림만 — 워치에 출발 알림을 넣으면 중복된다.

## 시뮬레이터

- Flutter 프리퍼런스는 `simctl spawn <udid> defaults write <앱 데이터 컨테이너>/Library/Preferences/com.change.app.change flutter.<키> …` 로 쓴다 — 도메인 이름만 쓰면 다른 plist에 써져 조용히 무시된다.
- 시작 탭 지정은 `flutter.debug_initial_tab` 프리퍼런스.
- 워치 캡처는 재설치 없이 `defaults write` 하면 cfprefsd 캐시에 막힌다 — 캡처마다 uninstall/install.
- 화면 실측은 `integration_test/` + `flutter test integration_test/<파일> -d <udid>` — 테스트 끝나면 앱이 지워진다. 앱 `main()`·`NotificationService.initialize()` 는 알림 권한 팝업에서 멈추므로 테스트는 권한 요청 없이 초기화한다(예: `drowsy_check_test.dart`). 권한이 없으면 OS 알림 대기열은 비어 있다. 알림·첫 실행 흐름은 iOS 27 시뮬레이터(`iPhone 17 Pro Max iOS27`)에서도 돌린다 — 26.5에선 권한 없는 예약이 조용히 통과해 버그가 안 보인다(`onboarding_fresh_test.dart`).
- 캘린더 전체 접근은 앱이 **설치된 채 꺼져 있을 때** `simctl privacy <udid> grant calendar com.change.app.change` 로 준다 — 설치 전에 주면 권한 팝업이 떠서 테스트가 멈추고, 실행 중에 주면 앱이 종료된다. 테스트가 끝나 앱이 지워지면 권한 기록도 지워진다. 결과는 `data/Library/Calendar/Calendar.sqlitedb` 를 읽어 확인하고, 앱 실행 중에 DB를 고치면 EventKit 캐시 때문에 앱이 못 본다.
- 통합 테스트를 돌리면 `ios/Flutter/Generated.xcconfig` 의 `FLUTTER_TARGET` 이 임시 파일로 바뀌어 이후 xcodebuild가 실패한다 — `flutter build ios --config-only --no-codesign` 으로 되돌린다.

## 출시

- 버전은 pubspec과 pbxproj의 워치·컴플리케이션·위젯 3타깃 `MARKETING_VERSION`/`CURRENT_PROJECT_VERSION` 을 함께 올린다(불일치 시 ITMS-90473).
- 변경 내역은 `CHANGELOG.md` 에 버전별로(추가/버그 수정/정리, 사용자가 읽는 문장). README의 옛 "수정 내역" 절은 더 쓰지 않는다.
- 업로드 성공 ≠ 출시 — appStoreVersion 상태까지 확인한다.
- 시뮬레이터 통합 테스트 뒤 바로 아카이브하면 `objective_c`·`sqlite3` 프레임워크가 시뮬레이터용으로 들어가 검증이 실패한다(90208·91169) — 아카이브 전에 `flutter clean`.
- 거절 후 재제출은 새 빌드를 연결해도 API `submitted:true` 가 409("not ready")로 막힌다 — 웹 버전 화면의 "심사 업데이트" → 제출 화면 "앱 심사에 다시 제출".
- 제출은 App Store Connect API(앱 ID 6759284358): 버전 생성 → whatsNew(ko) → 빌드 연결 → 스크린샷 → reviewSubmission. 심사 연락처 4개(이름·성·이메일·전화 `+82 10-…`)는 한 PATCH에 같이 보낸다.
- Apple이 연령 등급 질문을 추가하면 제출이 409(`ageRatingDeclarations` 속성 누락)로 막힌다 — 앱에 위치·소셜·데이팅 기능이 없으니 해당 bool을 `false` 로 PATCH 한다(GET은 `appInfos/<id>/ageRatingDeclaration` 으로만 된다).
- 워치 스크린샷 타입은 `APP_WATCH_SERIES_10`(416×496). iPhone·iPad 스크린샷은 새 버전에 자동 승계된다.
- iPhone은 6.9" 사진이 `APP_IPHONE_67`, 6.3"(1206×2622)이 `APP_IPHONE_61` 세트 — 바꿀 땐 둘 다 교체한다(남겨 두면 그 크기엔 옛 사진이 뜬다). simctl 캡처는 알파 채널이 있어 `ffmpeg -pix_fmt rgb24` 로 빼고 올린다.
- iCloud 프로비저닝은 `xcodebuild -allowProvisioningUpdates`(Xcode 계정)로 — ASC API 키로는 안 된다.
- 최소 iOS 15.0.
