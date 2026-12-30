import 'dart:convert';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import '../models/shift.dart';
import '../models/shift_pattern.dart';
import '../services/database_service.dart';
import '../services/widget_service.dart';
import '../services/backup_service.dart';
import '../services/calendar_sync_service.dart';
import '../services/notification_scheduler.dart';
import '../utils/constants.dart';

const _uuid = Uuid();

class ScheduleState {
  final Map<DateTime, Shift> shifts;
  final ShiftPattern? activePattern;
  final DateTime? patternStartDate;
  final bool isLoading;

  const ScheduleState({
    this.shifts = const {},
    this.activePattern,
    this.patternStartDate,
    this.isLoading = false,
  });

  ScheduleState copyWith({
    Map<DateTime, Shift>? shifts,
    ShiftPattern? activePattern,
    DateTime? patternStartDate,
    bool? isLoading,
  }) {
    return ScheduleState(
      shifts: shifts ?? this.shifts,
      activePattern: activePattern ?? this.activePattern,
      patternStartDate: patternStartDate ?? this.patternStartDate,
      isLoading: isLoading ?? this.isLoading,
    );
  }

  Shift? getShiftForDate(DateTime date) {
    final key = DateTime(date.year, date.month, date.day);
    return shifts[key];
  }

  String getShiftTypeForDate(DateTime date) {
    return getShiftForDate(date)?.type ?? '';
  }

  Shift? get todayShift => getShiftForDate(DateTime.now());

  Shift? get nextShift {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    // Check today's shift first — only if start time hasn't passed yet
    final todayShift = getShiftForDate(today);
    if (todayShift != null &&
        todayShift.type != AppConstants.shiftOff &&
        todayShift.startTime != null) {
      final parts = todayShift.startTime!.split(':');
      final shiftStart = DateTime(today.year, today.month, today.day,
          int.parse(parts[0]), int.parse(parts[1]));
      if (shiftStart.isAfter(now)) return todayShift;
    }

    for (int i = 1; i <= 30; i++) {
      final date = today.add(Duration(days: i));
      final shift = getShiftForDate(date);
      if (shift != null && shift.type != AppConstants.shiftOff) {
        return shift;
      }
    }
    return null;
  }

  int get daysUntilNextOff {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    for (int i = 1; i <= 30; i++) {
      final date = today.add(Duration(days: i));
      final shift = getShiftForDate(date);
      if (shift?.type == AppConstants.shiftOff) return i;
    }
    return -1;
  }
}

class ScheduleNotifier extends StateNotifier<ScheduleState> {
  final DatabaseService _db;

  ScheduleNotifier(this._db) : super(const ScheduleState());

  /// Get shift times for a type, using custom times if set, otherwise defaults.
  /// Everything downstream of the schedule: OS notifications now, the iOS
  /// calendar mirror and the iCloud backup shortly after (debounced).
  Future<void> _onScheduleChanged() async {
    // The shifts are already saved; a notification failure must not turn the
    // edit itself into an error and leave the screen waiting on it.
    try {
      await NotificationScheduler.rescheduleForSchedule(state);
    } catch (e) {
      debugPrint('[Schedule] reschedule failed: $e');
    }
    CalendarSyncService.instance.scheduleSync();
    BackupService.instance.scheduleBackup();
  }

  static Future<Map<String, String>?> getShiftTimes(String type) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(AppConstants.customShiftTimesKey);
    if (saved != null) {
      final decoded = jsonDecode(saved) as Map<String, dynamic>;
      final typeMap = decoded[type] as Map<String, dynamic>?;
      if (typeMap != null) {
        return Map<String, String>.from(typeMap);
      }
    }
    return AppConstants.defaultShiftTimes[type] != null
        ? Map<String, String>.from(AppConstants.defaultShiftTimes[type]!)
        : null;
  }

  Future<void> loadShiftsForMonth(int year, int month) async {
    state = state.copyWith(isLoading: true);
    final shifts = await _db.getShiftsForMonth(year, month);
    final shiftMap = Map<DateTime, Shift>.from(state.shifts);
    // Drop this month's cached days first: merging blindly kept shifts that no
    // longer exist in the DB (deleted / reset days) alive in memory, and those
    // ghosts fed straight back into the notification scheduler.
    final monthStart = DateTime(year, month, 1);
    final monthEnd = DateTime(year, month + 1, 0);
    shiftMap.removeWhere(
        (key, _) => !key.isBefore(monthStart) && !key.isAfter(monthEnd));
    for (final shift in shifts) {
      final key = DateTime(shift.date.year, shift.date.month, shift.date.day);
      shiftMap[key] = shift;
    }
    state = state.copyWith(shifts: shiftMap, isLoading: false);
    WidgetService.instance.updateWidgetData(state);
  }

  Future<void> addShift(DateTime date, String type, {String? note}) async {
    final dateKey = DateTime(date.year, date.month, date.day);
    final times = await getShiftTimes(type);
    // Editing a day must overwrite that day's shift, not add another one:
    // reuse the existing row's id so the write replaces it in place.
    final existing = state.shifts[dateKey];
    final shift = Shift(
      id: existing?.id ?? _uuid.v4(),
      date: dateKey,
      type: type,
      startTime: times?['start'],
      endTime: times?['end'],
      // Changing the type (which is usually *why* there is a swap memo) must
      // not throw the memo away.
      note: note ?? existing?.note,
      swapWith: existing?.swapWith,
    );
    await _db.insertShift(shift);

    final shiftMap = Map<DateTime, Shift>.from(state.shifts);
    shiftMap[dateKey] = shift;
    state = state.copyWith(shifts: shiftMap);
    WidgetService.instance.updateWidgetData(state);
    await _onScheduleChanged();
  }

  Future<void> applyPattern(
    ShiftPattern pattern,
    DateTime startDate,
    int months,
  ) async {
    state = state.copyWith(
      activePattern: pattern,
      patternStartDate: startDate,
      isLoading: true,
    );

    final shifts = <Shift>[];
    final endDate = DateTime(
      startDate.year,
      startDate.month + months,
      startDate.day,
    );
    final totalDays = endDate.difference(startDate).inDays;

    // Load custom times once
    final prefs = await SharedPreferences.getInstance();
    final savedTimes = prefs.getString(AppConstants.customShiftTimesKey);
    final customTimes = savedTimes != null
        ? (jsonDecode(savedTimes) as Map<String, dynamic>)
            .map((k, v) => MapEntry(k, Map<String, String>.from(v as Map)))
        : <String, Map<String, String>>{};

    for (int i = 0; i < totalDays; i++) {
      final date = startDate.add(Duration(days: i));
      final dateKey = DateTime(date.year, date.month, date.day);
      final patternIndex = i % pattern.pattern.length;
      final type = pattern.pattern[patternIndex];
      final times = customTimes[type] ?? AppConstants.defaultShiftTimes[type];

      shifts.add(Shift(
        id: _uuid.v4(),
        date: dateKey,
        type: type,
        startTime: times?['start'],
        endTime: times?['end'],
      ));
    }

    await _db.insertShifts(shifts);

    final shiftMap = Map<DateTime, Shift>.from(state.shifts);
    for (final shift in shifts) {
      final key = DateTime(shift.date.year, shift.date.month, shift.date.day);
      shiftMap[key] = shift;
    }

    state = state.copyWith(shifts: shiftMap, isLoading: false);
    WidgetService.instance.updateWidgetData(state);

    await _db.setSetting('active_pattern_id', pattern.id);
    await _db.setSetting('pattern_start_date', startDate.toIso8601String());
    await _onScheduleChanged();
  }

  /// Rebuild the cache from the DB after a bulk write (CSV import): this month
  /// and next, which is what the notification lookahead needs, then
  /// reschedule so imported shifts actually get their reminders.
  Future<void> reloadAfterImport() async {
    state = state.copyWith(shifts: {});
    final now = DateTime.now();
    await loadShiftsForMonth(now.year, now.month);
    final next = DateTime(now.year, now.month + 1, 1);
    await loadShiftsForMonth(next.year, next.month);
    await _onScheduleChanged();
  }

  /// Wipe every cached shift (used after a full data reset) and drop the
  /// notifications that were scheduled from them.
  Future<void> clearAll() async {
    state = state.copyWith(shifts: {});
    WidgetService.instance.updateWidgetData(state);
    await _onScheduleChanged();
  }

  /// Set or clear the swap partner and note on an existing day. Empty strings
  /// clear the field.
  Future<void> updateMemo(
    DateTime date, {
    required String swapWith,
    required String note,
  }) async {
    final dateKey = DateTime(date.year, date.month, date.day);
    final existing = state.shifts[dateKey];
    if (existing == null) return;
    final updated = Shift(
      id: existing.id,
      date: existing.date,
      type: existing.type,
      startTime: existing.startTime,
      endTime: existing.endTime,
      note: note.trim().isEmpty ? null : note.trim(),
      swapWith: swapWith.trim().isEmpty ? null : swapWith.trim(),
      createdAt: existing.createdAt,
    );
    await _db.insertShift(updated);
    final shiftMap = Map<DateTime, Shift>.from(state.shifts);
    shiftMap[dateKey] = updated;
    state = state.copyWith(shifts: shiftMap);
    // Notifications don't depend on memos, but the calendar mirror and the
    // backup do.
    CalendarSyncService.instance.scheduleSync();
    BackupService.instance.scheduleBackup();
  }

  Future<void> removeShift(DateTime date) async {
    final dateKey = DateTime(date.year, date.month, date.day);
    final shift = state.shifts[dateKey];
    if (shift != null) {
      await _db.deleteShift(shift.id);
      final shiftMap = Map<DateTime, Shift>.from(state.shifts);
      shiftMap.remove(dateKey);
      state = state.copyWith(shifts: shiftMap);
      WidgetService.instance.updateWidgetData(state);
      await _onScheduleChanged();
    }
  }
}

final scheduleProvider =
    StateNotifierProvider<ScheduleNotifier, ScheduleState>((ref) {
  return ScheduleNotifier(DatabaseService.instance);
});
