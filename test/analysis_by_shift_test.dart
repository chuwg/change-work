import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:change/models/energy_record.dart';
import 'package:change/models/shift.dart';
import 'package:change/models/sleep_record.dart';
import 'package:change/services/database_service.dart';
import 'package:change/utils/constants.dart';

/// 수면·에너지 분석의 "근무 유형별" 칸.
///
/// It used to read only the shift type stamped on each record when it was
/// saved, so sleep synced from HealthKit before the roster existed never showed
/// up there.
void main() {
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    DatabaseService.databaseName = 'analysis_by_shift_test.db';
    await DatabaseService.resetForTesting();
    final file =
        File(p.join(await getDatabasesPath(), DatabaseService.databaseName));
    if (file.existsSync()) file.deleteSync();
  });

  final db = DatabaseService.instance;
  DateTime day(int d) => DateTime(2026, 12, d);

  test('unstamped sleep is grouped by the roster, one total per day',
      () async {
    await db.insertShift(Shift(id: 's1', date: day(1), type: 'day'));
    await db.insertShift(Shift(id: 's2', date: day(2), type: 'night'));
    // Synced before the roster: no shift type on the record.
    await db.insertSleepRecord(SleepRecord(
      id: 'a',
      date: day(1),
      bedTime: DateTime(2026, 11, 30, 22),
      wakeTime: DateTime(2026, 12, 1, 5),
      quality: 4,
    ));
    // Night shift day: main sleep plus a nap, both unstamped.
    await db.insertSleepRecord(SleepRecord(
      id: 'b',
      date: day(2),
      bedTime: DateTime(2026, 12, 2, 8),
      wakeTime: DateTime(2026, 12, 2, 13),
      quality: 3,
    ));
    await db.insertSleepRecord(SleepRecord(
      id: 'c',
      date: day(2),
      bedTime: DateTime(2026, 12, 2, 19),
      wakeTime: DateTime(2026, 12, 2, 20, 30),
      quality: 3,
    ));

    final bySleep = await db.getAverageSleepByShiftType();
    expect(bySleep['day'], closeTo(7.0, 0.01));
    expect(bySleep['night'], closeTo(6.5, 0.01));
  });

  test('a stale stamp loses to the roster as it is now', () async {
    // Stamped 'off' when saved, but the day was later changed to evening.
    await db.insertShift(Shift(id: 's3', date: day(3), type: 'evening'));
    await db.insertSleepRecord(SleepRecord(
      id: 'd',
      date: day(3),
      bedTime: DateTime(2026, 12, 3, 1),
      wakeTime: DateTime(2026, 12, 3, 9),
      quality: 4,
      shiftType: AppConstants.shiftOff,
    ));
    final bySleep = await db.getAverageSleepByShiftType();
    expect(bySleep['evening'], closeTo(8.0, 0.01));
    expect(bySleep.containsKey(AppConstants.shiftOff), isFalse);
  });

  test('energy keeps its own stamp and fills gaps from the roster', () async {
    // 03:00 on day 3 during last night's shift: stamped night, roster says
    // evening for that date — the stamp knows better.
    await db.insertEnergyRecord(EnergyRecord(
      id: 'e1',
      date: day(3),
      timestamp: DateTime(2026, 12, 3, 3),
      energyLevel: 2,
      shiftType: 'night',
    ));
    await db.insertEnergyRecord(EnergyRecord(
      id: 'e2',
      date: day(1),
      timestamp: DateTime(2026, 12, 1, 10),
      energyLevel: 4,
    ));
    final byEnergy = await db.getAverageEnergyByShiftType();
    expect(byEnergy['night'], 2.0);
    expect(byEnergy['day'], 4.0);
    expect(byEnergy.containsKey('evening'), isFalse);
  });
}
