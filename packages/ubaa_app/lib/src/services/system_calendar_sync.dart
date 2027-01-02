import 'dart:convert' show utf8;

import 'package:crypto/crypto.dart' show sha256;
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart' show DevicePreferences;

/// 系统日历单向同步专属日历名称与账号标识。
const systemCalendarDisplayName = 'UBAA 日程';
const systemCalendarAccountName = 'UBAA';
const systemCalendarColorHex = '#1A56DB';

/// 默认同步窗口：今天前 7 天至后 120 天（半开区间）。
const systemCalendarLookbackDays = 7;
const systemCalendarLookaheadDays = 120;

const _deadlineDuration = Duration(minutes: 30);
final _syncTagPattern = RegExp(r'\[UBAA#([0-9a-f]{16})\]\s*$');

final class SystemCalendarProjection {
  const SystemCalendarProjection({
    required this.events,
    required this.skippedCount,
  });

  final List<SystemCalendarEventDraft> events;
  final int skippedCount;
}

final class SystemCalendarSyncReport {
  const SystemCalendarSyncReport({
    required this.calendarId,
    required this.syncedCount,
    required this.skippedCount,
    required this.createdCount,
    required this.updatedCount,
    required this.deletedCount,
  });

  final String calendarId;
  final int syncedCount;
  final int skippedCount;
  final int createdCount;
  final int updatedCount;
  final int deletedCount;
}

/// 根据同步窗口计算半开日期区间 `[from, to)`（北京时间自然日）。
({DateTime from, DateTime to}) systemCalendarSyncWindow(DateTime now) {
  final today = agendaDay(campusDate(now));
  return (
    from: today.subtract(const Duration(days: systemCalendarLookbackDays)),
    to: today.add(const Duration(days: systemCalendarLookaheadDays + 1)),
  );
}

/// 从已写入事件描述中提取 UBAA 同步标签。
String? extractSystemCalendarSyncTag(String? description) {
  if (description == null || description.isEmpty) return null;
  final match = _syncTagPattern.firstMatch(description);
  return match?.group(1);
}

String _computeSyncTag(String rawKey) =>
    sha256.convert(utf8.encode(rawKey)).toString().substring(0, 16);

String _buildDescription(List<String> lines, String tag) {
  final clean = lines
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
  clean.add('[UBAA#$tag]');
  return clean.join('\n');
}

DateTime _floorToSecond(DateTime value) {
  final local = value.toLocal();
  return DateTime(
    local.year,
    local.month,
    local.day,
    local.hour,
    local.minute,
    local.second,
  );
}

DateTime? _parseFloatingDate(String? isoDate) {
  if (isoDate == null) return null;
  final parts = isoDate.split('-');
  if (parts.length != 3) return null;
  final year = int.tryParse(parts[0]);
  final month = int.tryParse(parts[1]);
  final day = int.tryParse(parts[2]);
  if (year == null || month == null || day == null) return null;
  return DateTime(year, month, day);
}

DateTime? _parseInstant(AgendaTime? time) {
  if (time == null) return null;
  final parsed = DateTime.tryParse(time.rfc3339);
  return parsed == null ? null : _floorToSecond(parsed);
}

String? _cleanOptional(String? value) {
  final trimmed = value?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

bool _isCalendarReminderEligible(AgendaEntry entry) {
  if (entry.hidden || entry.completed) return false;
  if (entry.school case final school?) {
    final status = school.upstreamStatus;
    if (status.completed) return false;
    if (status.feature == AgendaFeature.cgyy) {
      if (status.orderStatus == 2) return false;
      if ((status.checkStatus ?? 0) < 0) return false;
      if (!school.homeTodo) return false;
    }
  }
  return true;
}

int? _computeCalendarReminderMinutes({
  required AgendaEntry entry,
  required SystemCalendarSource source,
  required bool isAllDay,
  required SystemCalendarReminderPolicy reminderPolicy,
  required int eventDurationMinutes,
}) {
  if (isAllDay || !_isCalendarReminderEligible(entry)) return null;
  final configured = reminderPolicy.minutesFor(source);
  if (configured == null) return null;
  if (entry.timing.kind == AgendaTimingKind.deadline) {
    // 截止事件表示为 [due - effectiveDuration, due]，而系统日历按事件开始时间倒推提前量；
    // 扣除实际事件时长以对齐真实截止时间（5–29m -> 0m 即 due - configured；>=30m -> configured - 30m）。
    final relativeToStart = configured - eventDurationMinutes;
    return relativeToStart < 0 ? 0 : relativeToStart;
  }
  return configured;
}

/// 将 UBAA 日程查询结果投影为待写入系统日历的规范事件列表。
SystemCalendarProjection projectSystemCalendarEvents(
  AgendaQueryResult data,
  SystemCalendarSyncSettings settings, {
  SystemCalendarReminderPolicy reminderPolicy =
      SystemCalendarReminderPolicy.none,
}) {
  final events = <SystemCalendarEventDraft>[];
  final seenTags = <String>{};
  var skipped = 0;

  for (final entry in data.entries) {
    if (entry.hidden) continue;
    if (entry.completed && !settings.includeCompleted) continue;

    final SystemCalendarSource? source;
    final String rawKey;
    final String rawTitle;
    final String? location;
    final descriptionLines = <String>[];

    if (entry.local case final local?) {
      source = SystemCalendarSource.personal;
      rawKey = 'local:${local.itemId}:${local.recurrenceId}';
      rawTitle = local.content.title;
      location = _cleanOptional(local.content.location);
      if (_cleanOptional(local.content.courseName) case final course?) {
        descriptionLines.add('关联课程：$course');
      }
      if (_cleanOptional(local.content.notes) case final notes?) {
        descriptionLines.add(notes);
      }
    } else if (entry.school case final school?) {
      source = SystemCalendarSource.fromSchoolFeature(
        school.upstreamStatus.feature,
      );
      if (source == null) continue;
      rawKey = 'school:${school.key.source}:${school.key.upstreamId}';
      rawTitle = school.title;
      location = _cleanOptional(school.location);
      descriptionLines.add('来源：${source.label}');
      if (_cleanOptional(school.subtitle) case final subtitle?) {
        descriptionLines.add(subtitle);
      }
      if (_cleanOptional(school.statusLabel) case final status?) {
        descriptionLines.add('状态：$status');
      }
      if (_cleanOptional(entry.note) case final note?) {
        descriptionLines.add('备注：$note');
      }
    } else {
      continue;
    }

    if (!settings.sources.contains(source)) continue;

    final title = rawTitle.trim();
    if (title.isEmpty) {
      skipped++;
      continue;
    }

    final ({DateTime start, DateTime end, bool isAllDay})? span;
    switch (entry.timing.kind) {
      case AgendaTimingKind.allDay:
        final start = _parseFloatingDate(entry.timing.from);
        final rawEnd = _parseFloatingDate(entry.timing.to);
        if (start == null) {
          span = null;
        } else {
          final end = rawEnd != null && rawEnd.isAfter(start)
              ? rawEnd
              : DateTime(start.year, start.month, start.day + 1);
          span = (start: start, end: end, isAllDay: true);
        }
      case AgendaTimingKind.period:
        final start = _parseInstant(entry.timing.start);
        final rawEnd = _parseInstant(entry.timing.end);
        if (start == null || rawEnd == null) {
          span = null;
        } else {
          final end = rawEnd.isBefore(start) ? start : rawEnd;
          span = (start: start, end: end, isAllDay: false);
        }
      case AgendaTimingKind.deadline:
        final due = _parseInstant(entry.timing.due);
        if (due == null) {
          span = null;
        } else {
          descriptionLines.insert(0, '截止提醒');
          final configured = reminderPolicy.minutesFor(source);
          final effectiveDuration =
              configured != null && configured < _deadlineDuration.inMinutes
              ? Duration(minutes: configured)
              : _deadlineDuration;
          span = (
            start: due.subtract(effectiveDuration),
            end: due,
            isAllDay: false,
          );
        }
      case AgendaTimingKind.undated:
        span = null;
    }

    if (span == null) {
      skipped++;
      continue;
    }

    final tag = _computeSyncTag(rawKey);
    if (!seenTags.add(tag)) continue;

    final reminderMinutes = _computeCalendarReminderMinutes(
      entry: entry,
      source: source,
      isAllDay: span.isAllDay,
      reminderPolicy: reminderPolicy,
      eventDurationMinutes: span.end.difference(span.start).inMinutes,
    );

    events.add(
      SystemCalendarEventDraft(
        syncTag: tag,
        title: title,
        start: span.start,
        end: span.end,
        isAllDay: span.isAllDay,
        location: location,
        description: _buildDescription(descriptionLines, tag),
        reminderMinutes: reminderMinutes,
      ),
    );
  }

  return SystemCalendarProjection(events: events, skippedCount: skipped);
}

bool _matchesExisting(
  SystemCalendarExistingEvent existing,
  SystemCalendarEventDraft draft,
) {
  if (existing.title != draft.title || existing.isAllDay != draft.isAllDay) {
    return false;
  }
  if (_cleanOptional(existing.location) != _cleanOptional(draft.location)) {
    return false;
  }
  if (_cleanOptional(existing.description) !=
      _cleanOptional(draft.description)) {
    return false;
  }
  if (existing.reminderMinutes != draft.reminderMinutes) {
    return false;
  }
  if (draft.isAllDay) {
    final es = existing.start;
    final ee = existing.end;
    return es.year == draft.start.year &&
        es.month == draft.start.month &&
        es.day == draft.start.day &&
        ee.year == draft.end.year &&
        ee.month == draft.end.month &&
        ee.day == draft.end.day;
  }
  return _floorToSecond(existing.start).millisecondsSinceEpoch ==
          draft.start.millisecondsSinceEpoch &&
      _floorToSecond(existing.end).millisecondsSinceEpoch ==
          draft.end.millisecondsSinceEpoch;
}

/// 将投影结果单向同步到 UBAA 专属系统日历。
final class SystemCalendarSyncEngine {
  const SystemCalendarSyncEngine(
    this._gateway, {
    DevicePreferences? preferences,
  }) : _preferences = preferences;

  final SystemCalendarGateway _gateway;
  final DevicePreferences? _preferences;

  Future<String> _ensureCalendar(String? preferredId) async {
    final calendars = await _gateway.listCalendars();
    if (preferredId != null && preferredId.isNotEmpty) {
      for (final calendar in calendars) {
        if (calendar.id == preferredId && !calendar.readOnly) {
          return calendar.id;
        }
      }
    }
    for (final calendar in calendars) {
      if (_isManagedCalendar(calendar) && !calendar.readOnly) {
        return calendar.id;
      }
    }
    return _gateway.createCalendar(
      name: systemCalendarDisplayName,
      accountName: systemCalendarAccountName,
      colorHex: systemCalendarColorHex,
    );
  }

  static bool _isManagedCalendar(SystemCalendarInfo calendar) =>
      calendar.name == systemCalendarDisplayName &&
      (calendar.accountName == null ||
          calendar.accountName!.isEmpty ||
          calendar.accountName == systemCalendarAccountName ||
          calendar.accountName == 'iCloud' ||
          calendar.accountName == 'Local' ||
          calendar.accountName == 'local');

  /// 单向 diff 同步：仅对变化的事件执行增删改，未变更项跳过写入。
  Future<SystemCalendarSyncReport> sync({
    required AgendaQueryResult data,
    required SystemCalendarSyncSettings settings,
    required DateTime windowStart,
    required DateTime windowEnd,
    required bool Function() isCurrent,
    String? accountId,
    SystemCalendarReminderPolicy reminderPolicy =
        SystemCalendarReminderPolicy.none,
  }) async {
    final projection = projectSystemCalendarEvents(
      data,
      settings,
      reminderPolicy: reminderPolicy,
    );
    final calendarId = await _ensureCalendar(settings.calendarId);
    if (!isCurrent()) {
      return SystemCalendarSyncReport(
        calendarId: calendarId,
        syncedCount: 0,
        skippedCount: projection.skippedCount,
        createdCount: 0,
        updatedCount: 0,
        deletedCount: 0,
      );
    }
    if (accountId != null && accountId.isNotEmpty) {
      try {
        await _preferences?.writeCalendarOwnerAccountId(accountId);
      } on Object {
        // 忽略日历归属标识写入失败，不阻断事件同步。
      }
    }

    // 放宽 1 天缓冲读取窗口，避免跨时区全天事件边界遗漏。
    final queryStart = DateTime(
      windowStart.year,
      windowStart.month,
      windowStart.day,
    ).subtract(const Duration(days: 1));
    final queryEnd = DateTime(
      windowEnd.year,
      windowEnd.month,
      windowEnd.day,
    ).add(const Duration(days: 1));

    final existing = await _gateway.listEvents(
      calendarId,
      queryStart,
      queryEnd,
    );
    if (!isCurrent()) {
      return SystemCalendarSyncReport(
        calendarId: calendarId,
        syncedCount: 0,
        skippedCount: projection.skippedCount,
        createdCount: 0,
        updatedCount: 0,
        deletedCount: 0,
      );
    }

    final existingByTag = <String, SystemCalendarExistingEvent>{};
    final staleEventIds = <String>[];

    for (final event in existing) {
      final tag = extractSystemCalendarSyncTag(event.description);
      if (tag == null || existingByTag.containsKey(tag)) {
        // 专属日历内无标签或重复标签的事件一律视为陈旧项清理。
        staleEventIds.add(event.eventId);
      } else {
        existingByTag[tag] = event;
      }
    }

    var created = 0;
    var updated = 0;
    var deleted = 0;

    for (final draft in projection.events) {
      if (!isCurrent()) break;
      final current = existingByTag.remove(draft.syncTag);
      if (current == null) {
        await _gateway.createEvent(calendarId, draft);
        created++;
      } else if (!_matchesExisting(current, draft)) {
        await _gateway.updateEvent(calendarId, current.eventId, draft);
        updated++;
      }
    }

    for (final leftover in existingByTag.values) {
      staleEventIds.add(leftover.eventId);
    }

    for (final eventId in staleEventIds) {
      if (!isCurrent()) break;
      await _gateway.deleteEvent(calendarId, eventId);
      deleted++;
    }

    return SystemCalendarSyncReport(
      calendarId: calendarId,
      syncedCount: projection.events.length,
      skippedCount: projection.skippedCount,
      createdCount: created,
      updatedCount: updated,
      deletedCount: deleted,
    );
  }

  /// 仅撤销 UBAA 专属日历中托管事件的提前提醒闹钟，保留事件本身（普通退登时撤销降级闹钟）。
  /// 未获得权限时不弹窗请求，直接跳过。
  Future<int> clearManagedEventReminders({
    String? preferredId,
    DateTime? now,
  }) async {
    final permission = await _gateway.permissionStatus();
    if (permission != SystemCalendarPermissionStatus.granted) return 0;

    final calendars = await _gateway.listCalendars();
    final targetIds = <String>{};
    for (final calendar in calendars) {
      if (calendar.readOnly) continue;
      if ((preferredId != null && calendar.id == preferredId) ||
          _isManagedCalendar(calendar)) {
        targetIds.add(calendar.id);
      }
    }
    if (targetIds.isEmpty) return 0;

    final window = systemCalendarSyncWindow(now ?? DateTime.now());
    final queryStart = DateTime(
      window.from.year,
      window.from.month,
      window.from.day,
    ).subtract(const Duration(days: 1));
    final queryEnd = DateTime(
      window.to.year,
      window.to.month,
      window.to.day,
    ).add(const Duration(days: 1));

    var cleared = 0;
    for (final calendarId in targetIds) {
      try {
        final events = await _gateway.listEvents(
          calendarId,
          queryStart,
          queryEnd,
        );
        for (final event in events) {
          if (event.reminderMinutes == null) continue;
          final tag = extractSystemCalendarSyncTag(event.description);
          if (tag == null) continue;
          await _gateway.updateEvent(
            calendarId,
            event.eventId,
            SystemCalendarEventDraft(
              syncTag: tag,
              title: event.title,
              start: event.start,
              end: event.end,
              isAllDay: event.isAllDay,
              location: event.location,
              description: event.description,
              reminderMinutes: null,
            ),
          );
          cleared++;
        }
      } on Object {
        // 忽略单本日历的闹钟撤销失败，不阻断退登流程。
      }
    }
    return cleared;
  }

  /// 清理 UBAA 专属日历（退出登录、切号或关闭同步时调用）。
  /// 未获得权限时不弹窗请求，直接跳过。
  Future<void> clearManagedCalendars({String? preferredId}) async {
    try {
      final permission = await _gateway.permissionStatus();
      if (permission != SystemCalendarPermissionStatus.granted) return;

      final calendars = await _gateway.listCalendars();
      final idsToDelete = <String>{};
      for (final calendar in calendars) {
        if (calendar.readOnly) continue;
        if ((preferredId != null && calendar.id == preferredId) ||
            _isManagedCalendar(calendar)) {
          idsToDelete.add(calendar.id);
        }
      }
      for (final id in idsToDelete) {
        try {
          await _gateway.deleteCalendar(id);
        } on Object {
          // 日历可能已被系统或用户提前移除，忽略单条清理失败。
        }
      }
    } finally {
      try {
        await _preferences?.clearCalendarOwnerAccountId();
      } on Object {
        // 忽略日历归属标识清理失败。
      }
    }
  }
}
