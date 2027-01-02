import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/src/host/coordinators/system_calendar.dart';
import 'package:ubaa_app/src/host/coordinators/telemetry_recorder.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../support/host_harness.dart';

const _accountHex = 'b1c2d3e4f5a678901234567890abcdef';

final class _HostAgendaBackend implements AgendaBackend {
  bool active = false;

  @override
  Future<void> openAccount(String accountId) async {
    active = true;
  }

  @override
  Future<void> deactivate() async {
    active = false;
  }

  @override
  Future<AgendaQueryResult> query(AgendaQuery query) async {
    if (!active) throw const AgendaException(AgendaFailure.inactive);
    return AgendaQueryResult(
      entries: [
        AgendaEntry(
          school: SchoolAgendaItem(
            key: SchoolAgendaKey(source: 'schedule', upstreamId: 'c-host-1'),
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
            title: '编译原理',
            subtitle: '周一 1-2 节',
            location: '主M301',
            statusLabel: '',
            upstreamStatus: AgendaUpstreamStatus(
              feature: AgendaFeature.schedule,
              completed: false,
            ),
            navigation: AgendaNavigation(feature: AgendaFeature.schedule),
            homeTodo: false,
          ),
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
          soon: false,
          completed: false,
          hidden: false,
        ),
      ],
      sources: const [],
    );
  }

  Future<bool> syncEnabled() async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeGateway implements SystemCalendarGateway {
  bool failListCalendars = false;
  SystemCalendarPermissionStatus permission =
      SystemCalendarPermissionStatus.notDetermined;
  bool grantOnRequest = true;
  final Map<String, SystemCalendarInfo> calendars = {
    'personal': const SystemCalendarInfo(
      id: 'personal',
      name: '个人',
      accountName: 'iCloud',
    ),
  };
  final Map<String, Map<String, SystemCalendarExistingEvent>> events = {};
  int _calSeq = 1;
  int _evtSeq = 1;

  @override
  Future<SystemCalendarPermissionStatus> permissionStatus() async => permission;

  @override
  Future<SystemCalendarPermissionStatus> requestPermission() async {
    permission = grantOnRequest
        ? SystemCalendarPermissionStatus.granted
        : SystemCalendarPermissionStatus.denied;
    return permission;
  }

  @override
  Future<void> openAppSettings() async {}

  @override
  Future<List<SystemCalendarInfo>> listCalendars() async {
    if (failListCalendars) throw StateError('calendar unavailable');
    return calendars.values.toList();
  }

  @override
  Future<String> createCalendar({
    required String name,
    required String accountName,
    String? colorHex,
  }) async {
    final id = 'ubaa-${_calSeq++}';
    calendars[id] = SystemCalendarInfo(
      id: id,
      name: name,
      accountName: accountName,
    );
    events[id] = {};
    return id;
  }

  @override
  Future<void> deleteCalendar(String calendarId) async {
    calendars.remove(calendarId);
    events.remove(calendarId);
  }

  @override
  Future<List<SystemCalendarExistingEvent>> listEvents(
    String calendarId,
    DateTime start,
    DateTime end,
  ) async => (events[calendarId]?.values ?? const []).toList();

  @override
  Future<String> createEvent(
    String calendarId,
    SystemCalendarEventDraft event,
  ) async {
    final id = 'e-${_evtSeq++}';
    events.putIfAbsent(calendarId, () => {})[id] = SystemCalendarExistingEvent(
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
    events[calendarId]![eventId] = SystemCalendarExistingEvent(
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
    events[calendarId]?.remove(eventId);
  }
}

void main() {
  testWidgets('宿主开关系统日历单向同步：授权后写入专属日历，关闭时清理专属日历', (tester) async {
    final gateway = _FakeGateway();

    final client = FakeBridgeSessionClient(accountId: _accountHex)
      ..savedSession = true
      ..fakeAgendaBackend = _HostAgendaBackend()
      ..localCoreData[CoreSlotId.scheduleTerms] = const ReadResult<List<Term>>(
        data: [
          Term(
            itemCode: '2026-2027-1',
            itemName: '2026年秋季',
            selected: true,
            itemIndex: 0,
          ),
        ],
      );
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: _accountHex, username: '22379999'),
    );

    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: accounts,
        preferenceValues: acceptedPrivacyPreferences(),
        initialDestination: UiDestination.agenda,
        systemCalendarGateway: gateway,
      ),
    );
    await tester.pumpAndSettle();

    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final calAccess = shell.host.agenda.systemCalendar;
    expect(calAccess, isNotNull);

    await calAccess!.setEnabled(true);
    await tester.pumpAndSettle();

    expect(calAccess.state.value.settings.enabled, isTrue);
    expect(calAccess.state.value.phase, SystemCalendarSyncPhase.synced);
    expect(calAccess.state.value.syncedCount, 1);
    final ubaaCalId = calAccess.state.value.settings.calendarId;
    expect(ubaaCalId, isNotNull);
    expect(gateway.events[ubaaCalId]!.values.single.title, '编译原理');

    // 关闭开关应删除 UBAA 专属日历，同时保留用户自己的日历。
    await calAccess.setEnabled(false);
    await tester.pumpAndSettle();
    expect(calAccess.state.value.settings.enabled, isFalse);
    expect(gateway.calendars.keys, ['personal']);

    await tester.pumpWidget(const SizedBox());
  });

  test(
    'SystemCalendarSyncCoordinator 仅在有变更或失败时上报 agenda 遥测，失败带 route: none',
    () async {
      final gateway = _FakeGateway()
        ..permission = SystemCalendarPermissionStatus.granted;

      final sink = MockTelemetryClient();
      final recorder = HostTelemetryRecorder(LocalDiagnostics())..connect(sink);
      final agendaBackend = _HostAgendaBackend()..active = true;
      final agendaService = AgendaService(agendaBackend);
      await agendaService.openAccount(_accountHex);
      addTearDown(agendaService.dispose);
      final client = FakeBridgeSessionClient(accountId: _accountHex)
        ..savedSession = true
        ..fakeAgendaBackend = agendaBackend;
      final session = AppSession(
        configDir: 'fixture',
        telemetry: recorder,
        bridge: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: _accountHex,
            username: '22379999',
          ),
        ),
      );
      addTearDown(session.dispose);
      await session.bootstrap(triggerStartupRevalidation: false);
      sink.reset();
      final agendaLive = ValueNotifier(
        AgendaLiveState(term: '2026-2027-1', service: agendaService),
      );
      addTearDown(agendaLive.dispose);
      final reminder =
          ValueNotifier<({String? owner, YgdkReminderSettings settings})>((
            owner: _accountHex,
            settings: const YgdkReminderSettings(),
          ));
      addTearDown(reminder.dispose);
      final coordinator = SystemCalendarSyncCoordinator(
        session: session,
        gateway: gateway,
        agendaLiveState: agendaLive,
        reminder: reminder,
        isDisposed: () => false,
      );
      addTearDown(coordinator.dispose);

      // 首次同步创建事件 -> 上报 write_completed(success) + write_commit
      await coordinator.syncNow();
      expect(sink.records.map((r) => r.name), [
        'write_completed',
        'write_commit',
      ]);
      expect(sink.records.first.properties, {
        'feature': 'agenda',
        'route': 'none',
        'result': 'success',
      });

      // 无变化空跑同步 -> 零上报
      sink.reset();
      await coordinator.syncNow();
      expect(sink.records, isEmpty);

      // 同步失败 -> write_completed(failure) + write_failed + write_commit(route: none)
      gateway.failListCalendars = true;
      await coordinator.syncNow();
      expect(sink.records.map((r) => r.name), [
        'write_completed',
        'write_failed',
        'write_commit',
      ]);
      expect(sink.records.first.properties['result'], 'failure');
      expect(sink.records.last.properties['route'], 'none');
    },
  );

  testWidgets('跨账号系统日历归属：移除账号 B 保留账号 A 的系统日历，移除账号 A 时清理', (tester) async {
    final gateway = _FakeGateway();
    final prefs = acceptedPrivacyPreferences();
    final accounts = MemoryLocalAccountStore();
    final savedA = await accounts.activate('22370001', 'pw-a');
    await accounts.signOut();
    final savedB = await accounts.activate('22370002', 'pw-b');
    await accounts.signOut();
    // 激活账号 A 作为当前登录账号。
    final activeA = await accounts.activate(savedA.username, 'pw-a');
    expect(activeA.id, savedA.id);
    expect(savedB.id, isNot(savedA.id));

    final clientA = FakeBridgeSessionClient(accountId: activeA.id)
      ..savedSession = true
      ..fakeAgendaBackend = _HostAgendaBackend()
      ..localCoreData[CoreSlotId.scheduleTerms] = const ReadResult<List<Term>>(
        data: [
          Term(
            itemCode: '2026-2027-1',
            itemName: '2026年秋季',
            selected: true,
            itemIndex: 0,
          ),
        ],
      );

    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => clientA,
          accountClientFactory: (_, _) => clientA,
        ),
        localAccountStore: accounts,
        preferenceValues: prefs,
        initialDestination: UiDestination.agenda,
        systemCalendarGateway: gateway,
      ),
    );
    await tester.pumpAndSettle();

    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final calAccess = shell.host.agenda.systemCalendar!;
    await calAccess.setEnabled(true);
    await tester.pumpAndSettle();

    final ubaaCalId = calAccess.state.value.settings.calendarId;
    expect(ubaaCalId, isNotNull);
    expect(gateway.calendars.containsKey(ubaaCalId), isTrue);
    expect(
      await DevicePreferences(values: prefs).readCalendarOwnerAccountId(),
      activeA.id,
    );

    // 账号 A 普通退出登录：保留系统日历与归属记录。
    await pumpHostLogout(tester, shell.host.logout);
    await tester.pumpAndSettle();
    expect(gateway.calendars.containsKey(ubaaCalId), isTrue);
    expect(
      await DevicePreferences(values: prefs).readCalendarOwnerAccountId(),
      activeA.id,
    );

    // 在登录页移除已保存账号 B：不得删除账号 A 的系统日历与归属记录。
    final loginView = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
    await pumpHostLogout(tester, () => loginView.onRemove!(savedB));
    await tester.pumpAndSettle();
    expect(gateway.calendars.containsKey(ubaaCalId), isTrue);
    expect(
      await DevicePreferences(values: prefs).readCalendarOwnerAccountId(),
      activeA.id,
    );

    // 在登录页移除账号 A：清理其托管系统日历并清除归属记录。
    final loginViewAfterB = tester.widget<UbaaLoginView>(
      find.byType(UbaaLoginView),
    );
    await pumpHostLogout(tester, () => loginViewAfterB.onRemove!(activeA));
    await tester.pumpAndSettle();
    expect(gateway.calendars.keys, ['personal']);
    expect(
      await DevicePreferences(values: prefs).readCalendarOwnerAccountId(),
      isNull,
    );

    await tester.pumpWidget(const SizedBox());
  });
}
