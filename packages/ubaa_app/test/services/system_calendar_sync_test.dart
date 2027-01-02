import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';

final class _FakeSystemCalendarGateway implements SystemCalendarGateway {
  SystemCalendarPermissionStatus permission =
      SystemCalendarPermissionStatus.granted;
  final Map<String, SystemCalendarInfo> calendars = {};
  final Map<String, Map<String, SystemCalendarExistingEvent>> eventsByCalendar =
      {};
  int _nextCalId = 1;
  int _nextEventId = 1;
  int createCalls = 0;
  int updateCalls = 0;
  int deleteCalls = 0;
  int requestPermissionCalls = 0;

  @override
  Future<SystemCalendarPermissionStatus> permissionStatus() async => permission;

  @override
  Future<SystemCalendarPermissionStatus> requestPermission() async {
    requestPermissionCalls++;
    return permission;
  }

  @override
  Future<void> openAppSettings() async {}

  @override
  Future<List<SystemCalendarInfo>> listCalendars() async =>
      calendars.values.toList();

  @override
  Future<String> createCalendar({
    required String name,
    required String accountName,
    String? colorHex,
  }) async {
    final id = 'cal-${_nextCalId++}';
    calendars[id] = SystemCalendarInfo(
      id: id,
      name: name,
      accountName: accountName,
    );
    eventsByCalendar[id] = {};
    return id;
  }

  @override
  Future<void> deleteCalendar(String calendarId) async {
    calendars.remove(calendarId);
    eventsByCalendar.remove(calendarId);
  }

  @override
  Future<List<SystemCalendarExistingEvent>> listEvents(
    String calendarId,
    DateTime start,
    DateTime end,
  ) async => (eventsByCalendar[calendarId]?.values ?? const []).toList();

  @override
  Future<String> createEvent(
    String calendarId,
    SystemCalendarEventDraft event,
  ) async {
    createCalls++;
    final id = 'evt-${_nextEventId++}';
    eventsByCalendar.putIfAbsent(
      calendarId,
      () => {},
    )[id] = SystemCalendarExistingEvent(
      eventId: id,
      title: event.title,
      start: event.start,
      end: event.end,
      isAllDay: event.isAllDay,
      location: event.location,
      description: event.description,
      reminderMinutes: event.reminderMinutes,
    );
    return id;
  }

  @override
  Future<void> updateEvent(
    String calendarId,
    String eventId,
    SystemCalendarEventDraft event,
  ) async {
    updateCalls++;
    eventsByCalendar[calendarId]![eventId] = SystemCalendarExistingEvent(
      eventId: eventId,
      title: event.title,
      start: event.start,
      end: event.end,
      isAllDay: event.isAllDay,
      location: event.location,
      description: event.description,
      reminderMinutes: event.reminderMinutes,
    );
  }

  @override
  Future<void> deleteEvent(String calendarId, String eventId) async {
    deleteCalls++;
    eventsByCalendar[calendarId]?.remove(eventId);
  }
}

AgendaEntry _schoolEntry({
  required AgendaFeature feature,
  required String upstreamId,
  required String title,
  required AgendaTiming timing,
  String? location,
  String subtitle = '',
  String statusLabel = '',
  bool completed = false,
  bool hidden = false,
  String? note,
}) => AgendaEntry(
  school: SchoolAgendaItem(
    key: SchoolAgendaKey(source: feature.name, upstreamId: upstreamId),
    timing: timing,
    title: title,
    subtitle: subtitle,
    location: location,
    statusLabel: statusLabel,
    upstreamStatus: AgendaUpstreamStatus(
      feature: feature,
      completed: completed,
    ),
    navigation: AgendaNavigation(feature: feature),
    homeTodo: false,
  ),
  timing: timing,
  soon: false,
  completed: completed,
  hidden: hidden,
  note: note,
);

AgendaEntry _localEntry({
  required String id,
  required String title,
  required AgendaTiming timing,
  AgendaKind kind = AgendaKind.event,
  bool allDay = false,
  bool completed = false,
  bool hidden = false,
  String? location,
  String? notes,
}) => AgendaEntry(
  local: AgendaOccurrence(
    itemId: id,
    recurrenceId: 'single',
    content: AgendaContent(
      kind: kind,
      title: title,
      location: location,
      notes: notes,
      start: timing.start,
      end: timing.end,
      allDay: allDay,
      due: timing.due,
    ),
    overridden: false,
  ),
  timing: timing,
  soon: false,
  completed: completed,
  hidden: hidden,
);

void main() {
  test('投影正确处理时段、全天、截止、隐藏、完成与未知时间', () {
    final query = AgendaQueryResult(
      entries: [
        _schoolEntry(
          feature: AgendaFeature.schedule,
          upstreamId: 'course-1',
          title: '高等数学',
          location: '主M101',
          timing: AgendaTiming(
            kind: AgendaTimingKind.period,
            start: AgendaTime(
              rfc3339: '2026-11-02T08:00:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
            end: AgendaTime(
              rfc3339: '2026-11-02T09:35:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
          ),
        ),
        // 每日课程不重复写入系统日历。
        _schoolEntry(
          feature: AgendaFeature.signin,
          upstreamId: 'signin-1',
          title: '高等数学（签到）',
          timing: AgendaTiming(
            kind: AgendaTimingKind.period,
            start: AgendaTime(
              rfc3339: '2026-11-02T08:00:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
            end: AgendaTime(
              rfc3339: '2026-11-02T09:35:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
          ),
        ),
        _schoolEntry(
          feature: AgendaFeature.spoc,
          upstreamId: 'hw-1',
          title: '实验报告',
          timing: AgendaTiming(
            kind: AgendaTimingKind.deadline,
            due: AgendaTime(
              rfc3339: '2026-11-03T23:00:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
          ),
        ),
        _localEntry(
          id: 'all-day-1',
          title: '校庆日',
          allDay: true,
          timing: AgendaTiming(
            kind: AgendaTimingKind.allDay,
            from: '2026-11-04',
            to: '2026-11-05',
          ),
        ),
        _localEntry(
          id: 'undated-1',
          title: '无日期待办',
          kind: AgendaKind.task,
          timing: AgendaTiming(kind: AgendaTimingKind.undated),
        ),
        _localEntry(
          id: 'done-1',
          title: '已完成事项',
          completed: true,
          timing: AgendaTiming(
            kind: AgendaTimingKind.allDay,
            from: '2026-11-05',
            to: '2026-11-06',
          ),
        ),
        _localEntry(
          id: 'hidden-1',
          title: '已隐藏事项',
          hidden: true,
          timing: AgendaTiming(
            kind: AgendaTimingKind.allDay,
            from: '2026-11-05',
            to: '2026-11-06',
          ),
        ),
      ],
      sources: const [],
    );

    final defaultProjection = projectSystemCalendarEvents(
      query,
      const SystemCalendarSyncSettings(enabled: true),
    );
    // 默认包含全部来源（含作业与打卡），不含已完成/隐藏；跳过 1 项无日期。
    expect(defaultProjection.events.map((e) => e.title), [
      '高等数学',
      '实验报告',
      '校庆日',
    ]);
    expect(defaultProjection.skippedCount, 1);
    final homework = defaultProjection.events[1];
    expect(
      homework.end.difference(homework.start),
      const Duration(minutes: 30),
    );
    expect(homework.description, contains('截止提醒'));
    expect(defaultProjection.events.last.isAllDay, isTrue);
    expect(defaultProjection.events.last.start, DateTime(2026, 11, 4));
    expect(defaultProjection.events.last.end, DateTime(2026, 11, 5));

    final withoutCourseworkWithDone = projectSystemCalendarEvents(
      query,
      const SystemCalendarSyncSettings(
        enabled: true,
        sources: {SystemCalendarSource.schedule, SystemCalendarSource.personal},
        includeCompleted: true,
      ),
    );
    expect(withoutCourseworkWithDone.events.map((e) => e.title), [
      '高等数学',
      '校庆日',
      '已完成事项',
    ]);
  });

  test('单向 diff 同步保证幂等更新、变更覆盖、移除清理与安全清除', () async {
    final gateway = _FakeSystemCalendarGateway();
    // 预先存在用户自己的日历，绝不可被删除。
    gateway.calendars['user-cal'] = const SystemCalendarInfo(
      id: 'user-cal',
      name: '个人',
      accountName: 'iCloud',
    );
    final engine = SystemCalendarSyncEngine(gateway);
    final settings = const SystemCalendarSyncSettings(enabled: true);
    final windowStart = DateTime.utc(2026, 11, 1);
    final windowEnd = DateTime.utc(2026, 12, 1);

    final firstData = AgendaQueryResult(
      entries: [
        _schoolEntry(
          feature: AgendaFeature.schedule,
          upstreamId: 'c1',
          title: '线性代数',
          location: 'J3-101',
          timing: AgendaTiming(
            kind: AgendaTimingKind.period,
            start: AgendaTime(
              rfc3339: '2026-11-02T10:00:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
            end: AgendaTime(
              rfc3339: '2026-11-02T11:35:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
          ),
        ),
        _localEntry(
          id: 'l1',
          title: '组会',
          timing: AgendaTiming(
            kind: AgendaTimingKind.period,
            start: AgendaTime(
              rfc3339: '2026-11-03T14:00:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
            end: AgendaTime(
              rfc3339: '2026-11-03T15:00:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
          ),
        ),
      ],
      sources: const [],
    );

    final first = await engine.sync(
      data: firstData,
      settings: settings,
      windowStart: windowStart,
      windowEnd: windowEnd,
      isCurrent: () => true,
    );
    expect(first.createdCount, 2);
    expect(first.updatedCount, 0);
    expect(first.deletedCount, 0);
    expect(gateway.calendars.containsKey(first.calendarId), isTrue);

    // 二次同步内容不变，零写操作。
    final second = await engine.sync(
      data: firstData,
      settings: settings.copyWith(calendarId: first.calendarId),
      windowStart: windowStart,
      windowEnd: windowEnd,
      isCurrent: () => true,
    );
    expect(second.createdCount, 0);
    expect(second.updatedCount, 0);
    expect(second.deletedCount, 0);
    expect(gateway.createCalls, 2);
    expect(gateway.updateCalls, 0);

    // 修改地点并移除自建日程，仅更新 1 条、删除 1 条。
    final changedData = AgendaQueryResult(
      entries: [
        _schoolEntry(
          feature: AgendaFeature.schedule,
          upstreamId: 'c1',
          title: '线性代数',
          location: '新主楼F201',
          timing: AgendaTiming(
            kind: AgendaTimingKind.period,
            start: AgendaTime(
              rfc3339: '2026-11-02T10:00:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
            end: AgendaTime(
              rfc3339: '2026-11-02T11:35:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
          ),
        ),
      ],
      sources: const [],
    );
    final third = await engine.sync(
      data: changedData,
      settings: settings.copyWith(calendarId: first.calendarId),
      windowStart: windowStart,
      windowEnd: windowEnd,
      isCurrent: () => true,
    );
    expect(third.createdCount, 0);
    expect(third.updatedCount, 1);
    expect(third.deletedCount, 1);
    expect(gateway.eventsByCalendar[first.calendarId]!.length, 1);
    expect(
      gateway.eventsByCalendar[first.calendarId]!.values.single.location,
      '新主楼F201',
    );

    // 清理仅删 UBAA 专属日历，不动用户原有日历。
    await engine.clearManagedCalendars(preferredId: first.calendarId);
    expect(gateway.calendars.keys, ['user-cal']);

    // 无权限时清理不弹窗请求权限。
    gateway.permission = SystemCalendarPermissionStatus.denied;
    await engine.clearManagedCalendars();
    expect(gateway.requestPermissionCalls, 0);
  });

  test('reminderMinutes 差异触发更新、防双响静音与 OHOS CalendarKit 降级协调', () async {
    const activeNativeCaps = NotificationCapabilities(
      supported: true,
      permissionStatus: NotificationPermissionStatus.granted,
      canScheduleLocal: true,
      supportsAgentReminder: true,
      supportsBackgroundPoll: true,
    );
    const ohosNoAclCaps = NotificationCapabilities(
      supported: true,
      permissionStatus: NotificationPermissionStatus.granted,
      canScheduleLocal: false,
      supportsAgentReminder: false,
      supportsBackgroundPoll: true,
    );
    const notifyEnabled = NotificationSettings(
      enabled: true,
      scheduleExamEnabled: true,
      scheduleLeadMinutes: 15,
      agendaDdlEnabled: true,
      ddlLeadMinutes: 30,
    );

    // 1. UBAA 本地通知已激活时 -> 防双响返回 none（全部 reminderMinutes = null）。
    final antiDoubleRing = computeSystemCalendarReminderPolicy(
      settings: notifyEnabled,
      capabilities: activeNativeCaps,
    );
    expect(antiDoubleRing, SystemCalendarReminderPolicy.none);

    // 2. OHOS 无代理提醒 ACL -> 自动填充系统日历提前量作为 CalendarKit 降级。
    final ohosFallback = computeSystemCalendarReminderPolicy(
      settings: notifyEnabled,
      capabilities: ohosNoAclCaps,
    );
    expect(ohosFallback.scheduleExamMinutes, 15);
    expect(ohosFallback.agendaDdlMinutes, 30);

    final gateway = _FakeSystemCalendarGateway();
    final engine = SystemCalendarSyncEngine(gateway);
    final settings = const SystemCalendarSyncSettings(enabled: true);
    final windowStart = DateTime.utc(2026, 11, 1);
    final windowEnd = DateTime.utc(2026, 12, 1);
    final data = AgendaQueryResult(
      entries: [
        _schoolEntry(
          feature: AgendaFeature.schedule,
          upstreamId: 'c1',
          title: '线性代数',
          timing: AgendaTiming(
            kind: AgendaTimingKind.period,
            start: AgendaTime(
              rfc3339: '2026-11-02T10:00:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
            end: AgendaTime(
              rfc3339: '2026-11-02T11:35:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
          ),
        ),
        _schoolEntry(
          feature: AgendaFeature.spoc,
          upstreamId: 'hw1',
          title: '实验报告',
          timing: AgendaTiming(
            kind: AgendaTimingKind.deadline,
            due: AgendaTime(
              rfc3339: '2026-11-03T23:00:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
          ),
        ),
      ],
      sources: const [],
    );

    // OHOS 降级同步：课程写入 15m 闹钟；截止事件 [22:30, 23:00] 按真实截止时间 23:00 提前 30m -> 0m（即 22:30 触发）。
    final r1 = await engine.sync(
      data: data,
      settings: settings,
      windowStart: windowStart,
      windowEnd: windowEnd,
      isCurrent: () => true,
      reminderPolicy: ohosFallback,
    );
    expect(r1.createdCount, 2);
    final saved = gateway.eventsByCalendar[r1.calendarId]!.values.toList();
    final courseEvent = saved.singleWhere((e) => e.title == '线性代数');
    final ddlEvent = saved.singleWhere((e) => e.title == '实验报告');
    expect(courseEvent.reminderMinutes, 15);
    expect(ddlEvent.reminderMinutes, 0);
    // 校验最终触发时刻精确等于真实截止时间减去 30 分钟。
    final ddlFireAt = ddlEvent.start.subtract(
      Duration(minutes: ddlEvent.reminderMinutes!),
    );
    expect(ddlFireAt, ddlEvent.end.subtract(const Duration(minutes: 30)));

    // 60 分钟截止提醒 -> 相对事件开始（due - 30m）为 30 分钟，即 due - 60m 触发。
    final r60 = await engine.sync(
      data: data,
      settings: settings.copyWith(calendarId: r1.calendarId),
      windowStart: windowStart,
      windowEnd: windowEnd,
      isCurrent: () => true,
      reminderPolicy: const SystemCalendarReminderPolicy(
        scheduleExamMinutes: 15,
        agendaDdlMinutes: 60,
      ),
    );
    expect(r60.updatedCount, 1);
    final ddlEvent60 = gateway.eventsByCalendar[r1.calendarId]!.values
        .singleWhere((e) => e.title == '实验报告');
    expect(ddlEvent60.reminderMinutes, 30);
    expect(
      ddlEvent60.start.subtract(Duration(minutes: ddlEvent60.reminderMinutes!)),
      ddlEvent60.end.subtract(const Duration(minutes: 60)),
    );

    // 15 分钟截止提醒不会产生负数，钳制在事件开始时刻（0m）。
    final p15 = projectSystemCalendarEvents(
      data,
      settings,
      reminderPolicy: const SystemCalendarReminderPolicy(agendaDdlMinutes: 15),
    );
    expect(p15.events.singleWhere((e) => e.title == '实验报告').reminderMinutes, 0);

    // 切换为防双响（none）-> _matchesExisting 检测到 reminderMinutes 变化并清空全部闹钟。
    final r2 = await engine.sync(
      data: data,
      settings: settings.copyWith(calendarId: r1.calendarId),
      windowStart: windowStart,
      windowEnd: windowEnd,
      isCurrent: () => true,
      reminderPolicy: antiDoubleRing,
    );
    expect(r2.updatedCount, 2);
    for (final e in gateway.eventsByCalendar[r1.calendarId]!.values) {
      expect(e.reminderMinutes, isNull);
    }
  });

  test('截止事件在 5/15/30/45/60 分钟提醒下实际触发时刻精确等于 due - configured', () {
    final due = DateTime.parse('2026-11-03T23:00:00+08:00').toLocal();
    final data = AgendaQueryResult(
      entries: [
        _schoolEntry(
          feature: AgendaFeature.spoc,
          upstreamId: 'hw-ddl',
          title: '课程作业',
          timing: AgendaTiming(
            kind: AgendaTimingKind.deadline,
            due: AgendaTime(
              rfc3339: '2026-11-03T23:00:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
          ),
        ),
      ],
      sources: const [],
    );
    const settings = SystemCalendarSyncSettings(enabled: true);

    for (final configured in const [5, 15, 30, 45, 60]) {
      final projection = projectSystemCalendarEvents(
        data,
        settings,
        reminderPolicy: SystemCalendarReminderPolicy(
          agendaDdlMinutes: configured,
        ),
      );
      final event = projection.events.single;
      final expectedDuration = Duration(
        minutes: configured < 30 ? configured : 30,
      );
      expect(event.end, due, reason: 'configured=$configured');
      expect(
        event.end.difference(event.start),
        expectedDuration,
        reason: 'configured=$configured',
      );
      final actualFireAt = event.start.subtract(
        Duration(minutes: event.reminderMinutes!),
      );
      expect(
        actualFireAt,
        due.subtract(Duration(minutes: configured)),
        reason: 'configured=$configured',
      );
    }
  });

  test('CalendarKit 降级跳过已取消/驳回预约及已完成事项闹钟，同时保留展示事件', () {
    final query = AgendaQueryResult(
      entries: [
        AgendaEntry(
          school: SchoolAgendaItem(
            key: SchoolAgendaKey(source: 'cgyy', upstreamId: 'beijing:1'),
            timing: AgendaTiming(
              kind: AgendaTimingKind.period,
              start: AgendaTime(
                rfc3339: '2026-11-04T14:00:00+08:00',
                timezone: 'Asia/Shanghai',
              ),
              end: AgendaTime(
                rfc3339: '2026-11-04T16:00:00+08:00',
                timezone: 'Asia/Shanghai',
              ),
            ),
            title: '已取消研讨室',
            subtitle: '',
            statusLabel: '已取消',
            upstreamStatus: AgendaUpstreamStatus(
              feature: AgendaFeature.cgyy,
              completed: false,
              orderStatus: 2,
            ),
            navigation: AgendaNavigation(feature: AgendaFeature.cgyy),
            homeTodo: false,
          ),
          timing: AgendaTiming(
            kind: AgendaTimingKind.period,
            start: AgendaTime(
              rfc3339: '2026-11-04T14:00:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
            end: AgendaTime(
              rfc3339: '2026-11-04T16:00:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
          ),
          soon: false,
          completed: false,
          hidden: false,
        ),
        AgendaEntry(
          school: SchoolAgendaItem(
            key: SchoolAgendaKey(source: 'cgyy', upstreamId: 'beijing:2'),
            timing: AgendaTiming(
              kind: AgendaTimingKind.period,
              start: AgendaTime(
                rfc3339: '2026-11-04T16:00:00+08:00',
                timezone: 'Asia/Shanghai',
              ),
              end: AgendaTime(
                rfc3339: '2026-11-04T18:00:00+08:00',
                timezone: 'Asia/Shanghai',
              ),
            ),
            title: '审批驳回研讨室',
            subtitle: '',
            statusLabel: '审批驳回',
            upstreamStatus: AgendaUpstreamStatus(
              feature: AgendaFeature.cgyy,
              completed: false,
              orderStatus: 1,
              checkStatus: -1,
            ),
            navigation: AgendaNavigation(feature: AgendaFeature.cgyy),
            homeTodo: false,
          ),
          timing: AgendaTiming(
            kind: AgendaTimingKind.period,
            start: AgendaTime(
              rfc3339: '2026-11-04T16:00:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
            end: AgendaTime(
              rfc3339: '2026-11-04T18:00:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
          ),
          soon: false,
          completed: false,
          hidden: false,
        ),
        AgendaEntry(
          school: SchoolAgendaItem(
            key: SchoolAgendaKey(source: 'cgyy', upstreamId: 'beijing:3'),
            timing: AgendaTiming(
              kind: AgendaTimingKind.period,
              start: AgendaTime(
                rfc3339: '2026-11-05T10:00:00+08:00',
                timezone: 'Asia/Shanghai',
              ),
              end: AgendaTime(
                rfc3339: '2026-11-05T12:00:00+08:00',
                timezone: 'Asia/Shanghai',
              ),
            ),
            title: '待使用研讨室',
            subtitle: '',
            statusLabel: '待使用',
            upstreamStatus: AgendaUpstreamStatus(
              feature: AgendaFeature.cgyy,
              completed: false,
              orderStatus: 1,
              checkStatus: 1,
            ),
            navigation: AgendaNavigation(feature: AgendaFeature.cgyy),
            homeTodo: true,
          ),
          timing: AgendaTiming(
            kind: AgendaTimingKind.period,
            start: AgendaTime(
              rfc3339: '2026-11-05T10:00:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
            end: AgendaTime(
              rfc3339: '2026-11-05T12:00:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
          ),
          soon: false,
          completed: false,
          hidden: false,
        ),
        _schoolEntry(
          feature: AgendaFeature.spoc,
          upstreamId: 'hw-done',
          title: '已提交作业',
          completed: true,
          timing: AgendaTiming(
            kind: AgendaTimingKind.deadline,
            due: AgendaTime(
              rfc3339: '2026-11-05T23:00:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
          ),
        ),
      ],
      sources: const [],
    );

    final projection = projectSystemCalendarEvents(
      query,
      const SystemCalendarSyncSettings(enabled: true, includeCompleted: true),
      reminderPolicy: const SystemCalendarReminderPolicy(
        scheduleExamMinutes: 15,
        agendaDdlMinutes: 15,
      ),
    );
    expect(projection.events, hasLength(4));
    final completed = projection.events.singleWhere((e) => e.title == '已提交作业');
    expect(
      completed.end.difference(completed.start),
      const Duration(minutes: 15),
    );
    expect(
      projection.events.singleWhere((e) => e.title == '已取消研讨室').reminderMinutes,
      isNull,
    );
    expect(
      projection.events
          .singleWhere((e) => e.title == '审批驳回研讨室')
          .reminderMinutes,
      isNull,
    );
    expect(
      projection.events.singleWhere((e) => e.title == '已提交作业').reminderMinutes,
      isNull,
    );
    expect(
      projection.events.singleWhere((e) => e.title == '待使用研讨室').reminderMinutes,
      15,
    );
  });

  test('clearManagedEventReminders 仅撤销托管事件闹钟并保留日历与事件本身', () async {
    final gateway = _FakeSystemCalendarGateway();
    final engine = SystemCalendarSyncEngine(gateway);
    final calId = await gateway.createCalendar(
      name: systemCalendarDisplayName,
      accountName: systemCalendarAccountName,
    );
    await gateway.createEvent(
      calId,
      SystemCalendarEventDraft(
        syncTag: '0123456789abcdef',
        title: '高等数学',
        start: DateTime(2026, 11, 2, 8),
        end: DateTime(2026, 11, 2, 9, 35),
        isAllDay: false,
        description: '来源：课程\n[UBAA#0123456789abcdef]',
        reminderMinutes: 15,
      ),
    );
    // 非 UBAA 标签事件不应被修改。
    await gateway.createEvent(
      calId,
      SystemCalendarEventDraft(
        syncTag: 'manual',
        title: '手动事件',
        start: DateTime(2026, 11, 2, 10),
        end: DateTime(2026, 11, 2, 11),
        isAllDay: false,
        description: '用户自建',
        reminderMinutes: 10,
      ),
    );

    final cleared = await engine.clearManagedEventReminders(
      now: DateTime(2026, 11, 1),
    );
    expect(cleared, 1);
    expect(gateway.calendars.containsKey(calId), isTrue);
    final events = gateway.eventsByCalendar[calId]!.values.toList();
    expect(events, hasLength(2));
    expect(
      events.singleWhere((e) => e.title == '高等数学').reminderMinutes,
      isNull,
    );
    expect(events.singleWhere((e) => e.title == '手动事件').reminderMinutes, 10);
  });

  test('OhosSystemCalendarGateway 透传并回读 reminderMinutes', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('cn.edu.buaa.ubaa/system-calendar');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'createEvent' => 'ohos-evt-1',
        'listEvents' => [
          {
            'eventId': 'ohos-evt-1',
            'title': '高等数学',
            'startMs': DateTime(2026, 11, 2, 8).millisecondsSinceEpoch,
            'endMs': DateTime(2026, 11, 2, 9, 35).millisecondsSinceEpoch,
            'isAllDay': false,
            'reminderMinutes': 15,
          },
        ],
        _ => null,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    const gateway = OhosSystemCalendarGateway();
    final draft = SystemCalendarEventDraft(
      syncTag: '0123456789abcdef',
      title: '高等数学',
      start: DateTime(2026, 11, 2, 8),
      end: DateTime(2026, 11, 2, 9, 35),
      isAllDay: false,
      reminderMinutes: 15,
    );
    final id = await gateway.createEvent('cal-1', draft);
    expect(id, 'ohos-evt-1');
    expect((calls.first.arguments as Map)['reminderMinutes'], 15);

    await gateway.updateEvent(
      'cal-1',
      'ohos-evt-1',
      SystemCalendarEventDraft(
        syncTag: '0123456789abcdef',
        title: '高等数学',
        start: DateTime(2026, 11, 2, 8),
        end: DateTime(2026, 11, 2, 9, 35),
        isAllDay: false,
        reminderMinutes: null,
      ),
    );
    expect((calls[1].arguments as Map)['reminderMinutes'], isNull);

    final listed = await gateway.listEvents(
      'cal-1',
      DateTime(2026, 11, 1),
      DateTime(2026, 11, 10),
    );
    expect(listed.single.reminderMinutes, 15);
  });
}
