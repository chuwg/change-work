import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/shift.dart';
import '../utils/constants.dart';
import '../utils/helpers.dart';
import 'database_service.dart';

/// One calendar event as the native side expects it: always all-day.
class CalendarShiftEvent {
  final String date; // yyyy-MM-dd
  final String title;
  final String? note;

  const CalendarShiftEvent({
    required this.date,
    required this.title,
    this.note,
  });

  Map<String, Object?> toMap() => {
        'date': date,
        'title': title,
        'note': note,
      };
}

/// Turns shifts into calendar events. Pure, so the mapping is unit-tested.
///
/// Shifts go in as all-day events with the hours in the title: timed blocks
/// filled the Calendar app's day view and a night shift spilled onto the next
/// day. Every event shares the one calendar's colour (EventKit colours whole
/// calendars, not events), so an emoji tells the shift types apart.
class CalendarEventBuilder {
  static const Map<String, String> emoji = {
    AppConstants.shiftDay: '☀️',
    AppConstants.shiftEvening: '🌆',
    AppConstants.shiftNight: '🌙',
    AppConstants.shiftOff: '🏖️',
    AppConstants.shiftTraining: '📚',
  };

  static List<CalendarShiftEvent> build(Iterable<Shift> shifts,
      {bool includeOff = true}) {
    final fmt = DateFormat('yyyy-MM-dd');
    final events = <CalendarShiftEvent>[];
    for (final shift in shifts) {
      if (shift.type == AppConstants.shiftOff && !includeOff) continue;

      final note = [
        if (shift.isSwapped) '${shift.swapWith}과(와) 근무 교환',
        if (shift.hasNote) shift.note!,
      ].join('\n');
      events.add(CalendarShiftEvent(
        date: fmt.format(shift.date),
        title: title(shift),
        note: note.isEmpty ? null : note,
      ));
    }
    return events;
  }

  /// "🌙 야간 22–06", "🏖️ 휴무".
  static String title(Shift shift) {
    final label = [
      if (emoji[shift.type] != null) emoji[shift.type]!,
      AppHelpers.getShiftLabel(shift.type),
    ].join(' ');
    if (shift.type == AppConstants.shiftOff) return label;

    final defaults = AppConstants.defaultShiftTimes[shift.type];
    final start = _orNull(shift.startTime) ?? defaults?['start'];
    final end = _orNull(shift.endTime) ?? defaults?['end'];
    if (start == null) return label;
    return end == null
        ? '$label ${_short(start)}~'
        : '$label ${_short(start)}–${_short(end)}';
  }

  /// "06:00" → "06", "21:30" stays.
  static String _short(String hhmm) =>
      hhmm.endsWith(':00') ? hhmm.substring(0, hhmm.length - 3) : hhmm;

  static String? _orNull(String? s) => (s == null || s.isEmpty) ? null : s;
}

enum CalendarSyncResult { synced, denied, failed, unsupported }

/// Keeps the app's own calendar in the iOS Calendar app in step with the
/// schedule. iOS only: the native side is EventKit.
class CalendarSyncService {
  static final CalendarSyncService instance = CalendarSyncService._();
  CalendarSyncService._();

  static const _channel = MethodChannel('com.change.app/calendar');

  /// How far back and ahead the calendar mirrors.
  static const int pastDays = 30;
  static const int futureDays = 180;

  Timer? _debounce;

  bool get isSupported => !kIsWeb && Platform.isIOS;

  Future<bool> isEnabled() async {
    if (!isSupported) return false;
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(AppConstants.calendarSyncKey) ?? false;
  }

  /// Ask for access, then do a first full sync. Leaves the setting off if the
  /// user declines.
  Future<CalendarSyncResult> enable() async {
    if (!isSupported) return CalendarSyncResult.unsupported;
    try {
      final granted =
          await _channel.invokeMethod<bool>('requestAccess') ?? false;
      if (!granted) return CalendarSyncResult.denied;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(AppConstants.calendarSyncKey, true);
      return await syncNow();
    } catch (e) {
      if (kDebugMode) debugPrint('[CalendarSync] enable failed: $e');
      return CalendarSyncResult.failed;
    }
  }

  /// Turn off and delete the app's calendar (only ever its own events).
  Future<void> disable() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConstants.calendarSyncKey, false);
    if (!isSupported) return;
    try {
      await _channel.invokeMethod<bool>('removeCalendar');
    } catch (e) {
      if (kDebugMode) debugPrint('[CalendarSync] remove failed: $e');
    }
  }

  /// Coalesce bursts (applying a pattern writes dozens of days) into one sync.
  void scheduleSync() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 2), () async {
      if (await isEnabled()) await syncNow();
    });
  }

  /// The mirrored window slides one day a day, so re-sync once per day on
  /// launch/resume — also catches edits made while access was revoked.
  Future<void> syncIfStale() async {
    if (!await isEnabled()) return;
    final prefs = await SharedPreferences.getInstance();
    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    if (prefs.getString(_lastSyncKey) == today &&
        prefs.getInt(_formatKey) == _format) {
      return;
    }
    await syncNow();
  }

  static const _lastSyncKey = 'calendar_sync_last_day';

  /// Bump when the event layout changes, so calendars written in the old
  /// layout are rewritten on the next launch rather than the next day.
  static const _formatKey = 'calendar_sync_format';
  static const _format = 2;

  Future<CalendarSyncResult> syncNow() async {
    if (!isSupported) return CalendarSyncResult.unsupported;
    try {
      final status = await _channel.invokeMethod<String>('authorizationStatus');
      if (status != 'authorized') return CalendarSyncResult.denied;

      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final from = today.subtract(const Duration(days: pastDays));
      final to = today.add(const Duration(days: futureDays));

      final shifts = (await DatabaseService.instance.getAllShifts()).where(
          (s) => !s.date.isBefore(from) && !s.date.isAfter(to));

      final prefs = await SharedPreferences.getInstance();
      final includeOff = prefs.getBool(AppConstants.calendarShowOffKey) ?? true;

      final fmt = DateFormat('yyyy-MM-dd');
      await _channel.invokeMethod<int>('sync', {
        'from': fmt.format(from),
        'to': fmt.format(to),
        'events': CalendarEventBuilder.build(shifts, includeOff: includeOff)
            .map((e) => e.toMap())
            .toList(),
      });
      await prefs.setString(_lastSyncKey, fmt.format(now));
      await prefs.setInt(_formatKey, _format);
      return CalendarSyncResult.synced;
    } catch (e) {
      if (kDebugMode) debugPrint('[CalendarSync] sync failed: $e');
      return CalendarSyncResult.failed;
    }
  }
}
