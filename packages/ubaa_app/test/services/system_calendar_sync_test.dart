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
    // 默认包含课程与自建事项，不含作业与打卡，不含已完成/隐藏；跳过 1 项无日期。
    expect(defaultProjection.events.map((e) => e.title), ['高等数学', '校庆日']);
    expect(defaultProjection.skippedCount, 1);
    expect(defaultProjection.events.last.isAllDay, isTrue);
    expect(defaultProjection.events.last.start, DateTime(2026, 11, 4));
    expect(defaultProjection.events.last.end, DateTime(2026, 11, 5));

    final withHomeworkAndDone = projectSystemCalendarEvents(
      query,
      const SystemCalendarSyncSettings(
        enabled: true,
        sources: {
          SystemCalendarSource.schedule,
          SystemCalendarSource.coursework,
          SystemCalendarSource.personal,
        },
        includeCompleted: true,
      ),
    );
    expect(withHomeworkAndDone.events.map((e) => e.title), [
      '高等数学',
      '实验报告',
      '校庆日',
      '已完成事项',
    ]);
    final homework = withHomeworkAndDone.events[1];
    expect(
      homework.end.difference(homework.start),
      const Duration(minutes: 30),
    );
    expect(homework.description, contains('截止提醒'));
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
}
