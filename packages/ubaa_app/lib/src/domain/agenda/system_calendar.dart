/// 移动端系统日历单向同步领域模型与网关契约。
library;

import 'package:flutter/foundation.dart' show setEquals;

import 'school.dart';

/// 可同步到系统日历的日程来源分组。
enum SystemCalendarSource {
  schedule,
  exam,
  bykc,
  cgyy,
  coursework,
  personal;

  String get label => switch (this) {
    SystemCalendarSource.schedule => '课程',
    SystemCalendarSource.exam => '考试',
    SystemCalendarSource.bykc => '博雅',
    SystemCalendarSource.cgyy => '研讨室',
    SystemCalendarSource.coursework => '作业与打卡',
    SystemCalendarSource.personal => '我的日程',
  };

  static const Set<SystemCalendarSource> defaults = {
    SystemCalendarSource.schedule,
    SystemCalendarSource.exam,
    SystemCalendarSource.bykc,
    SystemCalendarSource.cgyy,
    SystemCalendarSource.coursework,
    SystemCalendarSource.personal,
  };

  static SystemCalendarSource? fromSchoolFeature(AgendaFeature feature) =>
      switch (feature) {
        AgendaFeature.schedule => SystemCalendarSource.schedule,
        AgendaFeature.exam => SystemCalendarSource.exam,
        AgendaFeature.bykc => SystemCalendarSource.bykc,
        AgendaFeature.cgyy => SystemCalendarSource.cgyy,
        AgendaFeature.spoc ||
        AgendaFeature.judge ||
        AgendaFeature.ygdk => SystemCalendarSource.coursework,
        // 每日课程与课表重叠且只覆盖当天，不重复写入系统日历。
        AgendaFeature.signin => null,
      };
}

/// 每账号持久保存的系统日历单向同步偏好。
final class SystemCalendarSyncSettings {
  const SystemCalendarSyncSettings({
    this.enabled = false,
    this.sources = SystemCalendarSource.defaults,
    this.includeCompleted = false,
    this.calendarId,
  });

  final bool enabled;
  final Set<SystemCalendarSource> sources;
  final bool includeCompleted;
  final String? calendarId;

  SystemCalendarSyncSettings copyWith({
    bool? enabled,
    Set<SystemCalendarSource>? sources,
    bool? includeCompleted,
    String? calendarId,
    bool clearCalendarId = false,
  }) => SystemCalendarSyncSettings(
    enabled: enabled ?? this.enabled,
    sources: sources ?? this.sources,
    includeCompleted: includeCompleted ?? this.includeCompleted,
    calendarId: clearCalendarId ? null : (calendarId ?? this.calendarId),
  );

  @override
  bool operator ==(Object other) =>
      other is SystemCalendarSyncSettings &&
      other.enabled == enabled &&
      setEquals(other.sources, sources) &&
      other.includeCompleted == includeCompleted &&
      other.calendarId == calendarId;

  @override
  int get hashCode => Object.hash(
    enabled,
    Object.hashAllUnordered(sources),
    includeCompleted,
    calendarId,
  );
}

enum SystemCalendarPermissionStatus {
  granted,
  notDetermined,
  denied,
  restricted,
  unsupported,
}

enum SystemCalendarSyncPhase { idle, syncing, synced, permissionDenied, error }

final class SystemCalendarSyncState {
  const SystemCalendarSyncState({
    this.settings = const SystemCalendarSyncSettings(),
    this.permission = SystemCalendarPermissionStatus.notDetermined,
    this.phase = SystemCalendarSyncPhase.idle,
    this.lastSyncedAt,
    this.syncedCount = 0,
    this.skippedCount = 0,
    this.errorMessage,
  });

  final SystemCalendarSyncSettings settings;
  final SystemCalendarPermissionStatus permission;
  final SystemCalendarSyncPhase phase;
  final DateTime? lastSyncedAt;
  final int syncedCount;
  final int skippedCount;
  final String? errorMessage;

  bool get busy => phase == SystemCalendarSyncPhase.syncing;

  SystemCalendarSyncState copyWith({
    SystemCalendarSyncSettings? settings,
    SystemCalendarPermissionStatus? permission,
    SystemCalendarSyncPhase? phase,
    DateTime? lastSyncedAt,
    bool clearLastSyncedAt = false,
    int? syncedCount,
    int? skippedCount,
    String? errorMessage,
    bool clearError = false,
  }) => SystemCalendarSyncState(
    settings: settings ?? this.settings,
    permission: permission ?? this.permission,
    phase: phase ?? this.phase,
    lastSyncedAt: clearLastSyncedAt
        ? null
        : (lastSyncedAt ?? this.lastSyncedAt),
    syncedCount: syncedCount ?? this.syncedCount,
    skippedCount: skippedCount ?? this.skippedCount,
    errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
  );
}

/// 系统日历元数据。
final class SystemCalendarInfo {
  const SystemCalendarInfo({
    required this.id,
    required this.name,
    this.accountName,
    this.readOnly = false,
  });

  final String id;
  final String name;
  final String? accountName;
  final bool readOnly;
}

/// 待写入系统日历的规范化事件。
final class SystemCalendarEventDraft {
  const SystemCalendarEventDraft({
    required this.syncTag,
    required this.title,
    required this.start,
    required this.end,
    required this.isAllDay,
    this.location,
    this.description,
    this.reminderMinutes,
  });

  /// 16 位十六进制稳定标识，用于单向 diff 匹配。
  final String syncTag;
  final String title;
  final DateTime start;
  final DateTime end;
  final bool isAllDay;
  final String? location;
  final String? description;

  /// 系统日历事件提前提醒分钟数；为 null 表示不附加闹钟（防双响）。
  final int? reminderMinutes;
}

/// 系统日历事件提醒策略：按来源返回提前提醒分钟数，或全部为 null 以避免双响。
final class SystemCalendarReminderPolicy {
  const SystemCalendarReminderPolicy({
    this.scheduleExamMinutes,
    this.agendaDdlMinutes,
  });

  static const none = SystemCalendarReminderPolicy();

  final int? scheduleExamMinutes;
  final int? agendaDdlMinutes;

  bool get hasAnyReminder =>
      scheduleExamMinutes != null || agendaDdlMinutes != null;

  int? minutesFor(SystemCalendarSource source) => switch (source) {
    SystemCalendarSource.schedule ||
    SystemCalendarSource.exam => scheduleExamMinutes,
    SystemCalendarSource.bykc ||
    SystemCalendarSource.cgyy ||
    SystemCalendarSource.coursework ||
    SystemCalendarSource.personal => agendaDdlMinutes,
  };

  @override
  bool operator ==(Object other) =>
      other is SystemCalendarReminderPolicy &&
      other.scheduleExamMinutes == scheduleExamMinutes &&
      other.agendaDdlMinutes == agendaDdlMinutes;

  @override
  int get hashCode => Object.hash(scheduleExamMinutes, agendaDdlMinutes);
}

/// 系统日历中已存在的事件快照。
final class SystemCalendarExistingEvent {
  const SystemCalendarExistingEvent({
    required this.eventId,
    required this.title,
    required this.start,
    required this.end,
    required this.isAllDay,
    this.location,
    this.description,
    this.reminderMinutes,
  });

  final String eventId;
  final String title;
  final DateTime start;
  final DateTime end;
  final bool isAllDay;
  final String? location;
  final String? description;
  final int? reminderMinutes;
}

/// 平台系统日历写入抽象；桌面端不提供该网关。
abstract interface class SystemCalendarGateway {
  Future<SystemCalendarPermissionStatus> permissionStatus();
  Future<SystemCalendarPermissionStatus> requestPermission();
  Future<void> openAppSettings();
  Future<List<SystemCalendarInfo>> listCalendars();
  Future<String> createCalendar({
    required String name,
    required String accountName,
    String? colorHex,
  });
  Future<void> deleteCalendar(String calendarId);
  Future<List<SystemCalendarExistingEvent>> listEvents(
    String calendarId,
    DateTime start,
    DateTime end,
  );
  Future<String> createEvent(String calendarId, SystemCalendarEventDraft event);
  Future<void> updateEvent(
    String calendarId,
    String eventId,
    SystemCalendarEventDraft event,
  );
  Future<void> deleteEvent(String calendarId, String eventId);
}
