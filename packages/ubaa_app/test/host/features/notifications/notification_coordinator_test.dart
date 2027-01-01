import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/ui/features/agenda/view.dart' show AgendaView;
import 'package:ubaa_app/src/ui/features/exam/page.dart' show ExamPage;
import 'package:ubaa_app/src/ui/features/schedule/page.dart' show SchedulePage;
import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        BridgeAgendaTime,
        BridgeLocalReminderItem,
        BridgeReminderTargetKind,
        ReminderChannel,
        ReminderSource,
        ValueDomain;
import 'package:ubaa_test_support/recovery.dart' as startup;
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../support/host_harness.dart';

final class _FakeNotificationGateway implements NotificationGateway {
  _FakeNotificationGateway({
    this.capabilities = const NotificationCapabilities(
      supported: true,
      permissionStatus: NotificationPermissionStatus.granted,
      canScheduleLocal: true,
      supportsAgentReminder: true,
      supportsBackgroundPoll: false,
    ),
    this.throwOnGetCapabilities = false,
  });

  NotificationCapabilities capabilities;
  bool throwOnGetCapabilities;
  final List<
    ({
      String accountId,
      bool hideDetailsOnLockScreen,
      List<LocalReminderPayload> items,
    })
  >
  synced = [];
  int cancelCalls = 0;
  int requestPermissionCalls = 0;

  @override
  Future<NotificationCapabilities> getCapabilities() async {
    if (throwOnGetCapabilities) {
      throw StateError('capability probe failed');
    }
    return capabilities;
  }

  @override
  Future<bool> requestPermission() async {
    requestPermissionCalls++;
    capabilities = NotificationCapabilities(
      supported: capabilities.supported,
      permissionStatus: NotificationPermissionStatus.granted,
      canScheduleLocal: capabilities.canScheduleLocal,
      supportsAgentReminder: capabilities.supportsAgentReminder,
      supportsBackgroundPoll: capabilities.supportsBackgroundPoll,
    );
    return true;
  }

  @override
  Future<void> syncLocalReminders({
    required String accountId,
    required bool hideDetailsOnLockScreen,
    required List<LocalReminderPayload> items,
  }) async {
    synced.add((
      accountId: accountId,
      hideDetailsOnLockScreen: hideDetailsOnLockScreen,
      items: items,
    ));
  }

  @override
  Future<void> showImmediate({
    required LocalReminderPayload item,
    required bool hideDetailsOnLockScreen,
  }) async {}

  @override
  Future<void> cancelAll() async {
    cancelCalls++;
  }
}

final class _TestSystemCalendarGateway implements SystemCalendarGateway {
  final Map<String, SystemCalendarInfo> calendars = {};
  final Map<String, Map<String, SystemCalendarExistingEvent>> events = {};
  int updateCalls = 0;
  int deleteCalendarCalls = 0;

  @override
  Future<SystemCalendarPermissionStatus> permissionStatus() async =>
      SystemCalendarPermissionStatus.granted;

  @override
  Future<SystemCalendarPermissionStatus> requestPermission() async =>
      SystemCalendarPermissionStatus.granted;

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
    const id = 'ubaa-cal';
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
    deleteCalendarCalls++;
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
    final id = 'evt-${(events[calendarId]?.length ?? 0) + 1}';
    events.putIfAbsent(calendarId, () => {})[id] = SystemCalendarExistingEvent(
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
    events[calendarId]![eventId] = SystemCalendarExistingEvent(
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
    events[calendarId]?.remove(eventId);
  }
}

final class _ControlledAgendaBackend implements AgendaBackend {
  Completer<void>? openCompleter;
  AgendaFailure? failOpenWith;

  @override
  Future<void> openAccount(String accountId) async {
    if (openCompleter case final completer?) {
      await completer.future;
    }
    if (failOpenWith case final failure?) {
      throw AgendaException(failure);
    }
  }

  @override
  Future<void> deactivate() async {}

  @override
  Future<AgendaQueryResult> query(AgendaQuery query) async =>
      AgendaQueryResult(entries: const [], sources: const []);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('NotificationCoordinator 同步提醒、锁定 YGDK 单开关、退登与清除账号均调用 cancelAll', (
    tester,
  ) async {
    await withClock(
      Clock.fixed(DateTime.parse('2026-11-16T08:00:00+08:00')),
      () async {
        final accounts = await startup.widgetAccounts(tester);
        final owner = accounts.activeAccountId!;
        final gateway = _FakeNotificationGateway();
        final client = FakeBridgeSessionClient(accountId: owner)
          ..localReminders = [
            BridgeLocalReminderItem(
              id: 'course-1',
              source: ReminderSource.schedule,
              channel: ReminderChannel.scheduleExam,
              title: '操作系统',
              body: '主M201',
              location: '主M201',
              eventAt: const BridgeAgendaTime(
                rfc3339: '2026-11-16T10:00:00+08:00',
                timezone: 'Asia/Shanghai',
              ),
              targetKind: BridgeReminderTargetKind.school,
            ),
          ];

        await tester.pumpWidget(
          buildTestHost(
            backend: FakeBridgeAdapter(
              openClientFactory: () => client,
              accountClientFactory: (_, _) => client,
            ),
            localAccountStore: accounts,
            notificationGateway: gateway,
          ),
        );
        await accounts.settle(tester);
        await tester.pumpAndSettle();

        final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
        final access = shell.host.notificationAccess!;
        expect(access.state.value.supportedOnPlatform, isTrue);
        expect(access.state.value.settings.enabled, isFalse);

        // 开启总开关 -> 持久化到 LocalAccountStore 并立即同步本地提醒。
        await tester.runAsync(() => access.setEnabled(true));
        await tester.pumpAndSettle();
        expect(gateway.synced, isNotEmpty);
        expect(gateway.synced.last.accountId, owner);
        expect(gateway.synced.last.items, hasLength(1));
        expect(gateway.synced.last.items.single.title, '操作系统');
        final persisted = await tester.runAsync(
          accounts.readNotificationSettings,
        );
        expect(persisted?.enabled, isTrue);

        // 切换锁屏隐藏详情 -> 重新同步带 hideDetailsOnLockScreen=true。
        await tester.runAsync(
          () => access.updateSettings(
            access.state.value.settings.copyWith(hideDetailsOnLockScreen: true),
          ),
        );
        await tester.pumpAndSettle();
        expect(gateway.synced.last.hideDetailsOnLockScreen, isTrue);

        // 锁定 YgdkReminderSettings 唯一权威开关：在通知设置中关闭 -> LocalAccountStore 与 shell 同步更新并重排。
        final syncsBeforeYgdk = gateway.synced.length;
        await tester.runAsync(() => access.setYgdkReminderEnabled(false));
        await tester.pumpAndSettle();
        expect(access.state.value.ygdkReminder.enabled, isFalse);
        final savedYgdk = await tester.runAsync(accounts.readReminder);
        expect(savedYgdk?.enabled, isFalse);
        expect(gateway.synced.length, greaterThan(syncsBeforeYgdk));

        // 退登（clearData: false）-> beforeLogoutOrClear 必须调用 cancelAll()。
        final cancelsBeforeLogout = gateway.cancelCalls;
        await pumpHostLogout(tester, shell.host.logout);
        await accounts.settle(tester);
        await tester.pumpAndSettle();
        expect(gateway.cancelCalls, greaterThan(cancelsBeforeLogout));

        // 重新登录后执行「退出并清除本机数据」（clearData: true）-> 同样立即调用 cancelAll()。
        final loginView = tester.widget<UbaaLoginView>(
          find.byType(UbaaLoginView),
        );
        loginView.onUsernameChanged(accounts.savedAccounts.first.username);
        loginView.onPasswordChanged('synthetic-password');
        loginView.onSubmit();
        await accounts.settle(tester);
        await tester.pumpAndSettle();
        final shell2 = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
        final cancelsBeforeClear = gateway.cancelCalls;
        await pumpHostLogout(tester, shell2.host.logoutAndClearAccount);
        await accounts.settle(tester);
        await tester.pumpAndSettle();
        expect(gateway.cancelCalls, greaterThan(cancelsBeforeClear));
      },
    );
  });

  testWidgets('桌面端（gateway=null）与纯内存临时模式安全降级为空操作', (tester) async {
    // 1. 桌面端（gateway == null）正常登录，通知设置为不支持且无报错。
    final desktopAccounts = await startup.widgetAccounts(tester);
    final desktopClient = FakeBridgeSessionClient(
      accountId: desktopAccounts.activeAccountId!,
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => desktopClient,
          accountClientFactory: (_, _) => desktopClient,
        ),
        localAccountStore: desktopAccounts,
        notificationGateway: null,
      ),
    );
    await desktopAccounts.settle(tester);
    await tester.pumpAndSettle();
    final desktopShell = tester.widget<UbaaMainShell>(
      find.byType(UbaaMainShell),
    );
    final desktopAccess = desktopShell.host.notificationAccess!;
    expect(desktopAccess.state.value.supportedOnPlatform, isFalse);
    expect(desktopAccess.state.value.ephemeralDisabled, isFalse);
    await tester.runAsync(() => desktopAccess.resync());

    // 2. 纯内存临时模式即使注入 gateway 也必须禁用通知且不调用原生接口。
    final ephemeralAccounts = LocalAccountStore.ephemeral();
    final ephemeralClient = FakeBridgeSessionClient();
    final gateway = _FakeNotificationGateway();
    await tester.pumpWidget(
      buildTestHost(
        key: const ValueKey('ephemeral-host'),
        backend: FakeBridgeAdapter(
          openClientFactory: () => ephemeralClient,
          accountClientFactory: (_, _) => ephemeralClient,
        ),
        localAccountStore: ephemeralAccounts,
        notificationGateway: gateway,
      ),
    );
    await tester.pumpAndSettle();
    final loginView = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
    loginView.onUsernameChanged('23000001');
    loginView.onPasswordChanged('pw');
    loginView.onSubmit();
    await tester.pumpAndSettle();
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final access = shell.host.notificationAccess!;
    expect(access.state.value.ephemeralDisabled, isTrue);
    expect(access.state.value.supportedOnPlatform, isFalse);
    await tester.runAsync(() => access.setEnabled(true));
    expect(gateway.synced, isEmpty);
    expect(gateway.cancelCalls, 0);
  });

  testWidgets('AppLaunch 拒绝旧 username 降级 owner 并强制 generation 单调递增', (
    tester,
  ) async {
    const channel = MethodChannel('cn.edu.buaa.ubaa/app-launch');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final accounts = await startup.widgetAccounts(tester);
    final owner = accounts.activeAccountId!;
    final username = accounts.activeAccount!.username;
    expect(owner, isNot(username));

    final client = FakeBridgeSessionClient(accountId: owner);
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: accounts,
        appLaunchChannel: AppLaunchChannel(),
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();

    Future<void> pushLink(String uri) async {
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall('launch', uri)),
        (_) {},
      );
      await tester.pumpAndSettle();
    }

    // 使用旧 username 作为 owner 必须被丢弃，页面停留在首页。
    await pushLink(
      'ubaa://open?owner=$username&target=agendaTodo&generation=1',
    );
    expect(find.byType(AgendaView), findsNothing);

    // 使用真实 account.id + generation=5 正常跳转日程页。
    await pushLink('ubaa://open?owner=$owner&target=agendaTodo&generation=5');
    expect(find.byType(AgendaView), findsOneWidget);

    // 较旧的 generation=4 必须被丢弃，不会跳回首页。
    await pushLink('ubaa://open?owner=$owner&target=home&generation=4');
    expect(find.byType(AgendaView), findsOneWidget);
  });

  testWidgets('OHOS 无代理提醒 ACL 时启用 CalendarKit 降级且不向原生排期本地闹钟', (tester) async {
    final accounts = await startup.widgetAccounts(tester);
    final owner = accounts.activeAccountId!;
    final gateway = _FakeNotificationGateway(
      capabilities: const NotificationCapabilities(
        supported: true,
        permissionStatus: NotificationPermissionStatus.granted,
        canScheduleLocal: false,
        supportsAgentReminder: false,
        supportsBackgroundPoll: true,
      ),
    );
    final client = FakeBridgeSessionClient(accountId: owner);
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: accounts,
        notificationGateway: gateway,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();

    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final access = shell.host.notificationAccess!;
    await tester.runAsync(() => access.setEnabled(true));
    await tester.pumpAndSettle();

    expect(access.state.value.calendarFallbackActive, isTrue);
    expect(access.state.value.antiDoubleRingActive, isFalse);
    expect(gateway.synced, isEmpty);
    expect(gateway.cancelCalls, greaterThan(0));
  });

  testWidgets('正式启动路径（backendFactory -> _openBackend）退登与清除数据均调用 cancelAll', (
    tester,
  ) async {
    final accounts = await startup.widgetAccounts(tester);
    final owner = accounts.activeAccountId!;
    final gateway = _FakeNotificationGateway();
    final client = FakeBridgeSessionClient(accountId: owner);

    await tester.pumpWidget(
      buildTestHost(
        backendFactory: () => FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: accounts,
        notificationGateway: gateway,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();

    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final cancelsBeforeLogout = gateway.cancelCalls;
    await pumpHostLogout(tester, shell.host.logout);
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    expect(gateway.cancelCalls, greaterThan(cancelsBeforeLogout));

    // 重新登录后执行 clearData=true 同样触发 cancelAll。
    final loginView = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
    loginView.onUsernameChanged(accounts.savedAccounts.first.username);
    loginView.onPasswordChanged('synthetic-password');
    loginView.onSubmit();
    await accounts.settle(tester);
    await tester.pumpAndSettle();

    final shell2 = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final cancelsBeforeClear = gateway.cancelCalls;
    await pumpHostLogout(tester, shell2.host.logoutAndClearAccount);
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    expect(gateway.cancelCalls, greaterThan(cancelsBeforeClear));
  });

  testWidgets('同批不同提醒均可点击打开、冷启动后旧批仍可打开、退登后前会话链接被拒绝', (tester) async {
    const channel = MethodChannel('cn.edu.buaa.ubaa/app-launch');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final accounts = await startup.widgetAccounts(tester);
    final owner = accounts.activeAccountId!;
    final gateway = _FakeNotificationGateway();
    final client = FakeBridgeSessionClient(accountId: owner)
      ..localReminders = [
        BridgeLocalReminderItem(
          id: 'sch-1',
          source: ReminderSource.schedule,
          channel: ReminderChannel.scheduleExam,
          title: '高等数学',
          body: '主M101',
          eventAt: const BridgeAgendaTime(
            rfc3339: '2026-11-16T10:00:00+08:00',
            timezone: 'Asia/Shanghai',
          ),
          targetKind: BridgeReminderTargetKind.school,
        ),
        BridgeLocalReminderItem(
          id: 'exam-1',
          source: ReminderSource.exam,
          channel: ReminderChannel.scheduleExam,
          title: '线性代数考试',
          body: '新主楼',
          eventAt: const BridgeAgendaTime(
            rfc3339: '2026-11-16T14:00:00+08:00',
            timezone: 'Asia/Shanghai',
          ),
          targetKind: BridgeReminderTargetKind.school,
        ),
      ];

    Future<void> pushLink(String uri) async {
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall('launch', uri)),
        (_) {},
      );
      await tester.pumpAndSettle();
    }

    await withClock(
      Clock.fixed(DateTime.parse('2026-11-16T08:00:00+08:00')),
      () async {
        await tester.pumpWidget(
          buildTestHost(
            key: const ValueKey('batch-host-1'),
            backend: FakeBridgeAdapter(
              openClientFactory: () => client,
              accountClientFactory: (_, _) => client,
            ),
            localAccountStore: accounts,
            notificationGateway: gateway,
            appLaunchChannel: AppLaunchChannel(),
          ),
        );
        await accounts.settle(tester);
        await tester.pumpAndSettle();

        final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
        await tester.runAsync(
          () => shell.host.notificationAccess!.setEnabled(true),
        );
        await tester.pumpAndSettle();
        expect(gateway.synced, isNotEmpty);
        final batch = gateway.synced.last.items;
        expect(batch, hasLength(2));

        final link1 = batch[0].deepLink;
        final link2 = batch[1].deepLink;
        expect(
          parseAppLaunch(link1, owner: owner)?.generation,
          parseAppLaunch(link2, owner: owner)?.generation,
        );

        // 点击同批第 1 条提醒（课表）。
        await pushLink(link1);
        expect(find.byType(SchedulePage), findsOneWidget);

        // 点击同批第 2 条不同提醒（考试），绝不能因为 generation 相同被丢弃！
        await pushLink(link2);
        expect(find.byType(ExamPage), findsOneWidget);

        // 模拟冷重启（不退登，重建宿主恢复会话）：点击同会话排期的通知依然可正常打开。
        await tester.pumpWidget(
          buildTestHost(
            key: const ValueKey('batch-host-2'),
            backend: FakeBridgeAdapter(
              openClientFactory: () => client,
              accountClientFactory: (_, _) => client,
            ),
            localAccountStore: accounts,
            notificationGateway: gateway,
            appLaunchChannel: AppLaunchChannel(),
          ),
        );
        await accounts.settle(tester);
        await tester.pumpAndSettle();
        await pushLink(link1);
        expect(find.byType(SchedulePage), findsOneWidget);

        // 退登后重新登录同一账号 -> 会话代次自增，退登前遗留通知链接被拒绝。
        final shell2 = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
        await pumpHostLogout(tester, shell2.host.logout);
        await accounts.settle(tester);
        await tester.pumpAndSettle();

        final loginView = tester.widget<UbaaLoginView>(
          find.byType(UbaaLoginView),
        );
        loginView.onUsernameChanged(accounts.savedAccounts.first.username);
        loginView.onPasswordChanged('synthetic-password');
        loginView.onSubmit();
        await accounts.settle(tester);
        await tester.pumpAndSettle();

        await pushLink(link2);
        expect(find.byType(ExamPage), findsNothing);
      },
    );
  });

  testWidgets('OHOS CalendarKit 降级时普通退登撤销托管闹钟并保留事件，清除数据时删除日历', (tester) async {
    await withClock(
      Clock.fixed(DateTime.parse('2026-11-16T08:00:00+08:00')),
      () async {
        final accounts = await startup.widgetAccounts(tester);
        final owner = accounts.activeAccountId!;
        final gateway = _FakeNotificationGateway(
          capabilities: const NotificationCapabilities(
            supported: true,
            permissionStatus: NotificationPermissionStatus.granted,
            canScheduleLocal: false,
            supportsAgentReminder: false,
            supportsBackgroundPoll: false,
          ),
        );
        final calendar = _TestSystemCalendarGateway();
        final calId = await calendar.createCalendar(
          name: systemCalendarDisplayName,
          accountName: systemCalendarAccountName,
        );
        await calendar.createEvent(
          calId,
          SystemCalendarEventDraft(
            syncTag: '0123456789abcdef',
            title: '高等数学',
            start: DateTime(2026, 11, 16, 10),
            end: DateTime(2026, 11, 16, 11, 35),
            isAllDay: false,
            description: '来源：课程\n[UBAA#0123456789abcdef]',
            reminderMinutes: 15,
          ),
        );

        final client = FakeBridgeSessionClient(accountId: owner);
        await tester.pumpWidget(
          buildTestHost(
            backendFactory: () => FakeBridgeAdapter(
              openClientFactory: () => client,
              accountClientFactory: (_, _) => client,
            ),
            localAccountStore: accounts,
            notificationGateway: gateway,
            systemCalendarGateway: calendar,
          ),
        );
        await accounts.settle(tester);
        await tester.pumpAndSettle();

        final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
        // 普通退登（clearData: false）：保留日历和事件，但撤销 UBAA 降级闹钟。
        await pumpHostLogout(tester, shell.host.logout);
        await accounts.settle(tester);
        await tester.pumpAndSettle();
        expect(calendar.calendars.containsKey(calId), isTrue);
        expect(calendar.deleteCalendarCalls, 0);
        expect(calendar.events[calId]!.values.single.reminderMinutes, isNull);

        // 重新登录后执行 clearData=true -> 删除整个托管日历。
        final loginView = tester.widget<UbaaLoginView>(
          find.byType(UbaaLoginView),
        );
        loginView.onUsernameChanged(accounts.savedAccounts.first.username);
        loginView.onPasswordChanged('synthetic-password');
        loginView.onSubmit();
        await accounts.settle(tester);
        await tester.pumpAndSettle();
        final shell2 = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
        await pumpHostLogout(tester, shell2.host.logoutAndClearAccount);
        await accounts.settle(tester);
        await tester.pumpAndSettle();
        expect(calendar.deleteCalendarCalls, 1);
        expect(calendar.calendars, isEmpty);
      },
    );
  });

  testWidgets('动态缓存（借阅/图书馆座位/杭州研讨室）更新主动触发通知重排', (tester) async {
    await withClock(
      Clock.fixed(DateTime.parse('2026-11-16T08:00:00+08:00')),
      () async {
        final accounts = await startup.widgetAccounts(tester);
        final owner = accounts.activeAccountId!;
        final gateway = _FakeNotificationGateway();
        final client = FakeBridgeSessionClient(accountId: owner)
          ..localReminders = [
            BridgeLocalReminderItem(
              id: 'loan-1',
              source: ReminderSource.libraryLoans,
              channel: ReminderChannel.agendaDdl,
              title: '深入理解计算机系统',
              body: '图书应还',
              eventAt: const BridgeAgendaTime(
                rfc3339: '2026-11-17T23:59:59+08:00',
                timezone: 'Asia/Shanghai',
              ),
              targetKind: BridgeReminderTargetKind.loan,
            ),
          ];

        await tester.pumpWidget(
          buildTestHost(
            backend: FakeBridgeAdapter(
              openClientFactory: () => client,
              accountClientFactory: (_, _) => client,
            ),
            localAccountStore: accounts,
            notificationGateway: gateway,
          ),
        );
        await accounts.settle(tester);
        await tester.pumpAndSettle();

        final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
        await tester.runAsync(
          () => shell.host.notificationAccess!.setEnabled(true),
        );
        await tester.pumpAndSettle();
        final initialSyncs = gateway.synced.length;
        expect(initialSyncs, greaterThan(0));

        // 触发动态缓存刷新（借阅、图书馆座位、杭州研讨室）均递增 reminderDynamicRevision 并触发防抖重排。
        final store = shell.host.store!;
        final revBefore = store.reminderDynamicRevision.value;
        await tester.runAsync(
          () => store.refreshDynamicSlot<ReadResult<LibraryLoans>>(
            const LibraryLoansKey(),
            forceRefresh: true,
          ),
        );
        expect(store.reminderDynamicRevision.value, greaterThan(revBefore));

        store.invalidateDynamicMatching('libbook');
        store.invalidateDynamicMatching('hangzhou_cgyy');
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        expect(gateway.synced.length, greaterThan(initialSyncs));
      },
    );
  });

  testWidgets('AgendaStore 未就绪或打开失败时不调用 syncLocalReminders([]) 误清空已有排期', (
    tester,
  ) async {
    await withClock(
      Clock.fixed(DateTime.parse('2026-11-16T08:00:00+08:00')),
      () async {
        // 1. AgendaStore 尚未打开完成（openAccount 挂起）-> 不得调用 syncLocalReminders。
        final accounts = await startup.widgetAccounts(tester);
        final owner = accounts.activeAccountId!;
        final pendingAgenda = _ControlledAgendaBackend()
          ..openCompleter = Completer<void>();
        final gateway = _FakeNotificationGateway();
        final client = FakeBridgeSessionClient(accountId: owner)
          ..fakeAgendaBackend = pendingAgenda
          ..localReminders = [
            BridgeLocalReminderItem(
              id: 'course-1',
              source: ReminderSource.schedule,
              channel: ReminderChannel.scheduleExam,
              title: '编译原理',
              body: '',
              eventAt: const BridgeAgendaTime(
                rfc3339: '2026-11-16T10:00:00+08:00',
                timezone: 'Asia/Shanghai',
              ),
              targetKind: BridgeReminderTargetKind.school,
            ),
          ];

        await tester.pumpWidget(
          buildTestHost(
            key: const ValueKey('agenda-pending-host'),
            backend: FakeBridgeAdapter(
              openClientFactory: () => client,
              accountClientFactory: (_, _) => client,
            ),
            localAccountStore: accounts,
            notificationGateway: gateway,
          ),
        );
        await accounts.settle(tester);
        await tester.pump(const Duration(milliseconds: 200));

        final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
        await tester.runAsync(
          () => shell.host.notificationAccess!.setEnabled(true),
        );
        await tester.pump(const Duration(milliseconds: 200));
        // 尚未打开完成时，绝不覆盖/清空原生排期。
        expect(gateway.synced, isEmpty);

        // 打开完成后自动触发正常排期。
        pendingAgenda.openCompleter!.complete();
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        expect(gateway.synced, isNotEmpty);
        expect(gateway.synced.last.items, hasLength(1));

        // 2. AgendaStore 打开失败 -> 同样不调用 syncLocalReminders([])。
        final failedAccounts = await startup.widgetAccounts(tester);
        final failedAgenda = _ControlledAgendaBackend()
          ..failOpenWith = AgendaFailure.unavailable;
        final failedGateway = _FakeNotificationGateway();
        final failedClient = FakeBridgeSessionClient(
          accountId: failedAccounts.activeAccountId!,
        )..fakeAgendaBackend = failedAgenda;
        await tester.pumpWidget(
          buildTestHost(
            key: const ValueKey('agenda-failed-host'),
            backend: FakeBridgeAdapter(
              openClientFactory: () => failedClient,
              accountClientFactory: (_, _) => failedClient,
            ),
            localAccountStore: failedAccounts,
            notificationGateway: failedGateway,
          ),
        );
        await failedAccounts.settle(tester);
        await tester.pumpAndSettle();

        final failedShell = tester.widget<UbaaMainShell>(
          find.byType(UbaaMainShell),
        );
        await tester.runAsync(
          () => failedShell.host.notificationAccess!.setEnabled(true),
        );
        await tester.pumpAndSettle();
        expect(failedGateway.synced, isEmpty);
      },
    );
  });

  testWidgets('notifications.settings 严格写入 ValueDomain.localOnly 且不进入云同步偏好域', (
    tester,
  ) async {
    final accounts = await startup.widgetAccounts(tester);
    await tester.runAsync(
      () => accounts.saveNotificationSettings(
        const NotificationSettings(enabled: true, ssoUpdatesEnabled: true),
      ),
    );
    final localOnly = await tester.runAsync(
      () => accounts.listValues(ValueDomain.localOnly),
    );
    final preferences = await tester.runAsync(
      () => accounts.listValues(ValueDomain.preferences),
    );
    expect(localOnly!.containsKey('notifications.settings'), isTrue);
    expect(preferences!.containsKey('notifications.settings'), isFalse);

    final loaded = await tester.runAsync(accounts.readNotificationSettings);
    expect(loaded!.enabled, isTrue);
    expect(loaded.ssoUpdatesEnabled, isTrue);
  });

  testWidgets('能力探测异常时标记 capabilityProbeFailed 而非误报桌面不支持', (tester) async {
    final accounts = await startup.widgetAccounts(tester);
    final client = FakeBridgeSessionClient(
      accountId: accounts.activeAccountId!,
    );
    final gateway = _FakeNotificationGateway(throwOnGetCapabilities: true);
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: accounts,
        notificationGateway: gateway,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();

    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final state = shell.host.notificationAccess!.state.value;
    expect(state.capabilityProbeFailed, isTrue);
    expect(state.supportedOnPlatform, isFalse);
    expect(state.ephemeralDisabled, isFalse);
  });
}
