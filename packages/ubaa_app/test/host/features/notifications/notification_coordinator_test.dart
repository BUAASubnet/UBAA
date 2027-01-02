import 'dart:async';
import 'dart:convert';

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
        BridgeCachedDormitoryMeter,
        BridgeLocalReminderItem,
        BridgeReminderTargetKind,
        MeterKind,
        ReminderChannel,
        ReminderSource,
        SeededGradeBaseline,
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
    this.scheduleBackgroundResult = true,
    this.syncLocalRemindersResult,
  });

  NotificationCapabilities capabilities;
  bool throwOnGetCapabilities;
  bool scheduleBackgroundResult;
  int? Function(List<LocalReminderPayload> items)? syncLocalRemindersResult;
  Future<void> Function()? onBeforeRevokeGrant;
  final List<({String accountId, List<LocalReminderPayload> items})> synced =
      [];
  int cancelCalls = 0;
  int requestPermissionCalls = 0;
  Completer<void>? permissionDialog;
  final List<
    ({
      String accountId,
      String configDir,
      String grantJson,
      bool enabled,
      int intervalMinutes,
    })
  >
  syncedGrants = [];
  final List<({String accountId, String configDir, bool clearForeignActive})>
  revokedGrants = [];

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
    await permissionDialog?.future;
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
  Future<int> syncLocalReminders({
    required String accountId,
    required List<LocalReminderPayload> items,
  }) async {
    synced.add((accountId: accountId, items: items));
    return syncLocalRemindersResult?.call(items) ?? items.length;
  }

  @override
  Future<void> cancelAll() async {
    cancelCalls++;
  }

  @override
  Future<bool> syncBackgroundGrant({
    required String accountId,
    required String configDir,
    required String grantJson,
    required bool enabled,
    required int intervalMinutes,
  }) async {
    syncedGrants.add((
      accountId: accountId,
      configDir: configDir,
      grantJson: grantJson,
      enabled: enabled,
      intervalMinutes: intervalMinutes,
    ));
    return scheduleBackgroundResult;
  }

  @override
  Future<void> revokeBackgroundGrant({
    required String accountId,
    required String configDir,
    bool clearForeignActive = false,
  }) async {
    await onBeforeRevokeGrant?.call();
    revokedGrants.add((
      accountId: accountId,
      configDir: configDir,
      clearForeignActive: clearForeignActive,
    ));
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

final class _FailingNotificationSettingsAccounts
    extends startup.WidgetAccounts {
  bool failRead = true;
  bool failWrite = false;
  @override
  Future<NotificationSettings> readNotificationSettings() => failRead
      ? Future.error(StateError('读取失败'))
      : super.readNotificationSettings();

  @override
  Future<void> saveNotificationSettings(NotificationSettings value) => failWrite
      ? Future.error(StateError('写入失败'))
      : super.saveNotificationSettings(value);
}

final class _PendingGradeClient extends FakeBridgeSessionClient {
  _PendingGradeClient({required super.accountId});

  final merge = Completer<void>();
  int baselineReads = 0;
  @override
  Future<List<GradeScoreNotice>> consumeBackgroundGradeEvents({
    required String configDir,
    required String accountId,
    required List<int> notificationsDbKey,
  }) async {
    await merge.future;
    return const [];
  }

  @override
  Future<List<SeededGradeBaseline>> listGradeScoreBaselines() async {
    baselineReads++;
    return super.listGradeScoreBaselines();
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
        expect(access.state.value.settings.enabled, isTrue);

        // 默认开启 -> 立即触发同步（也可手动切换总开关持久化）。
        await tester.runAsync(() => access.setEnabled(false));
        await tester.pumpAndSettle();
        final offPersisted = await tester.runAsync(
          accounts.readNotificationSettings,
        );
        expect(offPersisted?.enabled, isFalse);

        // 重新开启总开关 -> 持久化到 LocalAccountStore 并立即同步本地提醒。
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

  testWidgets('AppLaunch 拒绝旧 username 降级 owner，接受同会话乱序后台通知', (tester) async {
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
    await pushLink(
      'ubaa://open?owner=$owner&target=agendaTodo&generation=5&forceRefresh=true',
    );
    expect(find.byType(AgendaView), findsOneWidget);

    await pushLink(
      'ubaa://open?owner=$owner&target=schedule&generation=4&forceRefresh=true',
    );
    expect(find.byType(SchedulePage), findsOneWidget);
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
    expect(gateway.cancelCalls, 0);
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

  testWidgets('Stage 6B 后台授权包生成、变更触发重同步、关闭轮换密钥、退登与清除账号双端撤销', (tester) async {
    final accounts = await startup.widgetAccounts(tester);
    await tester.runAsync(
      () => accounts.saveNotificationSettings(
        const NotificationSettings(enabled: false),
      ),
    );
    final owner = accounts.activeAccountId!;
    final gateway = _FakeNotificationGateway(
      capabilities: const NotificationCapabilities(
        supported: true,
        permissionStatus: NotificationPermissionStatus.granted,
        canScheduleLocal: true,
        supportsAgentReminder: true,
        supportsBackgroundPoll: true,
      ),
    );
    final client = FakeBridgeSessionClient(accountId: owner)
      ..cachedDormitoryMeters = [
        const BridgeCachedDormitoryMeter(
          source: 'shsd',
          id: 40558,
          kind: MeterKind.airConditioning,
          address: '1公寓-312[空调]',
          boundAtEpochMs: 1700000000000,
        ),
        const BridgeCachedDormitoryMeter(
          source: 'shsd',
          id: 41073,
          kind: MeterKind.lighting,
          address: '1公寓-312[照明]',
          boundAtEpochMs: 1700000000000,
        ),
      ];
    final adapter = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
    );

    await tester.pumpWidget(
      buildTestHost(
        backend: adapter,
        localAccountStore: accounts,
        notificationGateway: gateway,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();

    // 绑定邮箱凭据（含别名）。
    await tester.runAsync(
      () => accounts.secrets.saveMail(
        const MailCredential(
          email: 'fixture@buaa.edu.cn',
          password: 'synthetic-app-password',
          aliases: ['alias@buaa.edu.cn'],
        ),
      ),
    );
    await tester.pumpAndSettle();

    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final access = shell.host.notificationAccess!;

    // 开启总开关 + 邮箱与宿舍低电量后台推送（显式关闭 ssoUpdatesEnabled 验证零 SSO 授权）-> 同步 Stage 6A 精确 Schema。
    await tester.runAsync(
      () => access.updateSettings(
        const NotificationSettings(
          enabled: true,
          mailEnabled: true,
          dormitoryEnabled: true,
          dormitoryLowThreshold: 30.0,
          ssoUpdatesEnabled: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(gateway.syncedGrants, hasLength(1));
    final firstSync = gateway.syncedGrants.last;
    expect(firstSync.accountId, owner);
    expect(firstSync.enabled, isTrue);
    expect(firstSync.intervalMinutes, 30);

    final firstGrant = jsonDecode(firstSync.grantJson) as Map<String, Object?>;
    expect(firstGrant['version'], 1);
    expect(firstGrant['account_id'], owner);
    final gen1 = firstGrant['grant_generation']! as int;
    expect(gen1, greaterThanOrEqualTo(2));
    final dbKey1 = firstGrant['notifications_db_key']! as String;
    expect(base64Decode(dbKey1), hasLength(32));
    expect(firstGrant['sso'], isNull);

    final mail = firstGrant['mail']! as Map<String, Object?>;
    expect(mail['enabled'], isTrue);
    expect(mail['email'], 'fixture@buaa.edu.cn');
    expect(mail['password'], 'synthetic-app-password');
    expect(mail['self_addresses'], [
      'fixture@buaa.edu.cn',
      'alias@buaa.edu.cn',
    ]);
    expect(mail['mail_binding_epoch'], greaterThanOrEqualTo(1));

    final dorm = firstGrant['dormitory']! as Map<String, Object?>;
    expect(dorm['enabled'], isTrue);
    expect(dorm['low_threshold_kwh'], 30.0);
    expect(dorm['bound_at_epoch_ms'], 1700000000000);
    expect(dorm.containsKey('binding'), isFalse);
    final bindings = dorm['bindings']! as List<Object?>;
    expect(bindings, hasLength(2));
    final acBinding = bindings[0]! as Map<String, Object?>;
    final lightBinding = bindings[1]! as Map<String, Object?>;
    expect(acBinding, {
      'source': 'shsd',
      'id': 40558,
      'kind': 'air_conditioning',
      'address': '1公寓-312[空调]',
    });
    expect(lightBinding, {
      'source': 'shsd',
      'id': 41073,
      'kind': 'lighting',
      'address': '1公寓-312[照明]',
    });

    // 编辑邮箱别名 -> 自动重同步，grant_generation 单调递增，notifications_db_key 保持不变！
    final sessionGenBeforeAlias = await tester.runAsync(
      accounts.readNotificationGeneration,
    );
    await tester.runAsync(
      () => accounts.secrets.updateAliases(['alias2@buaa.edu.cn']),
    );
    await tester.runAsync(
      () => startup.pumpRecoveryUntil(
        tester,
        () => gateway.syncedGrants.length == 2,
      ),
    );
    expect(gateway.syncedGrants, hasLength(2));
    final secondGrant =
        jsonDecode(gateway.syncedGrants.last.grantJson) as Map<String, Object?>;
    expect(secondGrant['grant_generation']! as int, greaterThan(gen1));
    expect(secondGrant['notifications_db_key'], dbKey1);
    expect((secondGrant['mail']! as Map<String, Object?>)['self_addresses'], [
      'fixture@buaa.edu.cn',
      'alias2@buaa.edu.cn',
    ]);
    // P1-1：后台授权代次递增不得污染本地提醒会话代次 notifications.generation。
    expect(
      await tester.runAsync(accounts.readNotificationGeneration),
      sessionGenBeforeAlias,
    );

    // 宿舍电表刷新 -> 自动重同步更新绑定。
    client.cachedDormitoryMeters = [
      const BridgeCachedDormitoryMeter(
        source: 'xylktsd',
        id: 99999,
        kind: MeterKind.lighting,
        address: '新公寓-402[照明]',
        boundAtEpochMs: 1700000099000,
      ),
    ];
    await tester.runAsync(
      () => shell.host.store!.refreshDynamicSlot<ReadResult<DormitorySnapshot>>(
        const DormitoryKey(),
        forceRefresh: true,
      ),
    );
    await tester.runAsync(
      () => startup.pumpRecoveryUntil(
        tester,
        () => gateway.syncedGrants.length == 3,
      ),
    );
    expect(gateway.syncedGrants, hasLength(3));
    final thirdGrant =
        jsonDecode(gateway.syncedGrants.last.grantJson) as Map<String, Object?>;
    final thirdDorm = thirdGrant['dormitory']! as Map<String, Object?>;
    final thirdBindings = thirdDorm['bindings']! as List<Object?>;
    expect(thirdBindings, hasLength(1));
    expect(
      (thirdBindings.single! as Map<String, Object?>)['source'],
      'xylktsd',
    );
    expect((thirdBindings.single! as Map<String, Object?>)['id'], 99999);

    await access.muteMailSender('通知 <Sender@External.test>');
    expect(access.isMailSenderMuted('SENDER@external.test'), isTrue);
    final mutedGrant = jsonDecode(gateway.syncedGrants.last.grantJson) as Map;
    expect((mutedGrant['mail'] as Map)['muted_senders'], [
      'sender@external.test',
    ]);
    await access.unmuteMailSender('Sender@External.test');
    expect(await accounts.readMailMutedSenders(), isEmpty);
    await access.dismissNotifPermission();
    expect(access.onboardingHints!.notifPermissionDismissed, isTrue);
    expect(access.onboardingHints!.cloudSyncNudgeDismissed, isFalse);

    // 同时关闭邮箱与宿舍低电量 -> 触发 revokeBackgroundGrant 并轮换 notif_key。
    final revokesBeforeDisable = gateway.revokedGrants.length;
    await tester.runAsync(
      () => access.updateSettings(
        access.state.value.settings.copyWith(
          mailEnabled: false,
          dormitoryEnabled: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(gateway.revokedGrants.length, greaterThan(revokesBeforeDisable));

    // 重新开启后应生成全新 32B notifications_db_key。
    await tester.runAsync(
      () => access.updateSettings(
        access.state.value.settings.copyWith(dormitoryEnabled: true),
      ),
    );
    await tester.pumpAndSettle();
    final rotatedGrant =
        jsonDecode(gateway.syncedGrants.last.grantJson) as Map<String, Object?>;
    expect(rotatedGrant['notifications_db_key'], isNot(dbKey1));

    // 退登（clearData: false）-> 必须同时调用 revokeBackgroundGrant、revokeNotificationStorage 与 cancelAll。
    final revokesBeforeLogout = gateway.revokedGrants.length;
    final storageRevokesBeforeLogout =
        adapter.revokedNotificationAccounts.length;
    final cancelsBeforeLogout = gateway.cancelCalls;
    await pumpHostLogout(tester, shell.host.logout);
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    expect(gateway.revokedGrants.length, greaterThan(revokesBeforeLogout));
    expect(gateway.revokedGrants.last.accountId, owner);
    expect(
      adapter.revokedNotificationAccounts.length,
      greaterThan(storageRevokesBeforeLogout),
    );
    expect(adapter.revokedNotificationAccounts.last.accountId, owner);
    expect(gateway.cancelCalls, greaterThan(cancelsBeforeLogout));

    // 重新登录后执行「退出并清除本机数据」（clearData: true）-> 同样调用三者。
    final loginView = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
    loginView.onUsernameChanged(accounts.savedAccounts.first.username);
    loginView.onPasswordChanged('synthetic-password');
    loginView.onSubmit();
    await accounts.settle(tester);
    await tester.pumpAndSettle();

    final shell2 = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final revokesBeforeClear = gateway.revokedGrants.length;
    final storageRevokesBeforeClear =
        adapter.revokedNotificationAccounts.length;
    final cancelsBeforeClear = gateway.cancelCalls;
    await pumpHostLogout(tester, shell2.host.logoutAndClearAccount);
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    expect(gateway.revokedGrants.length, greaterThan(revokesBeforeClear));
    expect(
      adapter.revokedNotificationAccounts.length,
      greaterThan(storageRevokesBeforeClear),
    );
    expect(gateway.cancelCalls, greaterThan(cancelsBeforeClear));
  });

  testWidgets('P0-2/P1-1/P1-4/P1-5/P1-6/P1-8 回归：冷启动核销、代次隔离、等待撤销、读失败保活、清缓存重同步与调度重试', (
    tester,
  ) async {
    const channel = MethodChannel('cn.edu.buaa.ubaa/app-launch');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await withClock(
      Clock.fixed(DateTime.parse('2026-11-16T08:00:00+08:00')),
      () async {
        final accounts = await startup.widgetAccounts(tester);
        // 显式落盘关闭通知，以覆盖冷启动幂等撤销遗留授权的 P0-2 回归场景。
        await tester.runAsync(
          () => accounts.saveNotificationSettings(
            const NotificationSettings(enabled: false),
          ),
        );
        final owner = accounts.activeAccountId!;
        final gateway = _FakeNotificationGateway(
          capabilities: const NotificationCapabilities(
            supported: true,
            permissionStatus: NotificationPermissionStatus.granted,
            canScheduleLocal: true,
            supportsAgentReminder: true,
            supportsBackgroundPoll: true,
          ),
          scheduleBackgroundResult: false, // P1-8: 首次调度失败。
        );
        final client = FakeBridgeSessionClient(accountId: owner)
          ..localReminders = [
            BridgeLocalReminderItem(
              id: 'sch-1',
              source: ReminderSource.schedule,
              channel: ReminderChannel.scheduleExam,
              title: '计算机网络',
              body: '主M202',
              eventAt: const BridgeAgendaTime(
                rfc3339: '2026-11-16T10:00:00+08:00',
                timezone: 'Asia/Shanghai',
              ),
              targetKind: BridgeReminderTargetKind.school,
            ),
          ]
          ..cachedDormitoryMeters = [
            const BridgeCachedDormitoryMeter(
              source: 'shsd',
              id: 50001,
              kind: MeterKind.lighting,
              address: '2公寓-201[照明]',
              boundAtEpochMs: 1700000000000,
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
            appLaunchChannel: AppLaunchChannel(),
          ),
        );
        await accounts.settle(tester);
        await tester.pumpAndSettle();

        // P0-2：即使默认关闭通知（_backgroundGrantActive==false），冷启动仍必须幂等撤销遗留原生授权并清理异账号指针。
        expect(gateway.revokedGrants, isNotEmpty);
        expect(gateway.revokedGrants.first.accountId, owner);
        expect(gateway.revokedGrants.first.clearForeignActive, isTrue);

        final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
        final access = shell.host.notificationAccess!;

        // 开启通知与宿舍低电量 -> 原生调度返回 false（P1-8），不得缓存去重摘要。
        await tester.runAsync(
          () => access.updateSettings(
            const NotificationSettings(
              enabled: true,
              dormitoryEnabled: true,
              ssoUpdatesEnabled: false,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(gateway.syncedGrants, hasLength(1));
        expect(gateway.synced, isNotEmpty);
        final localReminderLink = gateway.synced.last.items.single.deepLink;
        final localGen = parseAppLaunch(
          localReminderLink,
          owner: owner,
        )!.generation!;

        // 恢复前台（应用生命周期 resumed）-> 因为上次 scheduleBackgroundResult=false，未命中去重并自动重试！
        gateway.scheduleBackgroundResult = true;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.runAsync(
          () => startup.pumpRecoveryUntil(
            tester,
            () => gateway.syncedGrants.length == 2,
          ),
        );
        expect(gateway.syncedGrants, hasLength(2));
        final bgGrantGen =
            (jsonDecode(gateway.syncedGrants.last.grantJson)
                    as Map<String, Object?>)['grant_generation']!
                as int;
        expect(bgGrantGen, greaterThan(localGen));

        // P1-1：先点开更高代次的后台通知，再点开同会话已排期的本地课程提醒，两者都必须成功打开！
        Future<void> pushLink(String uri) async {
          await messenger.handlePlatformMessage(
            channel.name,
            channel.codec.encodeMethodCall(MethodCall('launch', uri)),
            (_) {},
          );
          await tester.pumpAndSettle();
        }

        await pushLink(
          'ubaa://open?target=utility&utility=dormitory&owner=$owner&generation=$bgGrantGen&forceRefresh=true',
        );
        await pushLink(localReminderLink);
        expect(find.byType(SchedulePage), findsOneWidget);

        // P1-5：电表缓存读取发生临时异常时，必须保留现有后台授权，不得触发 revokeBackgroundGrant！
        final revokesBeforeTransientError = gateway.revokedGrants.length;
        client.cachedDormitoryMetersError = StateError('sqlite busy');
        await tester.runAsync(
          () => shell.host.store!.onResourceUpdated(
            'dormitory',
            mutationSeq: 1,
            batchFinal: true,
          ),
        );
        await tester.pumpAndSettle();
        expect(gateway.revokedGrants.length, revokesBeforeTransientError);
        client.cachedDormitoryMetersError = null;

        // P1-6：清理业务缓存（clearBusinessSlots）清空电表后必须立即触发后台授权撤销！
        client.cachedDormitoryMeters = const [];
        shell.host.store!.clearBusinessSlots();
        await tester.runAsync(
          () => startup.pumpRecoveryUntil(
            tester,
            () => gateway.revokedGrants.length > revokesBeforeTransientError,
          ),
        );
        expect(
          gateway.revokedGrants.length,
          greaterThan(revokesBeforeTransientError),
        );

        // P1-6：助手更新电表并推送 ResourceUpdated('dormitory') 后自动重建后台授权。
        client.cachedDormitoryMeters = [
          const BridgeCachedDormitoryMeter(
            source: 'shsd',
            id: 50002,
            kind: MeterKind.airConditioning,
            address: '2公寓-201[空调]',
            boundAtEpochMs: 1700000050000,
          ),
        ];
        final syncsBeforeAssistant = gateway.syncedGrants.length;
        await tester.runAsync(
          () => shell.host.store!.onResourceUpdated(
            'dormitory',
            mutationSeq: 2,
            batchFinal: true,
          ),
        );
        await tester.runAsync(
          () => startup.pumpRecoveryUntil(
            tester,
            () => gateway.syncedGrants.length > syncsBeforeAssistant,
          ),
        );
        expect(gateway.syncedGrants.length, greaterThan(syncsBeforeAssistant));
        await tester.pumpAndSettle();

        // P1-4：setEnabled(false) 必须等待原生撤销完成才返回，绝不提前返回。
        final revokeStarted = Completer<void>();
        final revokeGate = Completer<void>();
        var revokeCompleted = false;
        gateway.onBeforeRevokeGrant = () async {
          if (!revokeStarted.isCompleted) revokeStarted.complete();
          await revokeGate.future;
          revokeCompleted = true;
        };
        var setEnabledFinished = false;
        final disableFuture = access.setEnabled(false).whenComplete(() {
          setEnabledFinished = true;
        });
        await tester.pump();
        await revokeStarted.future.timeout(const Duration(seconds: 3));
        expect(setEnabledFinished, isFalse);
        revokeGate.complete();
        await disableFuture.timeout(const Duration(seconds: 3));
        expect(revokeCompleted, isTrue);
        expect(setEnabledFinished, isTrue);
        gateway.onBeforeRevokeGrant = null;
      },
    );
  });

  test('P0-2 回归：冷启动恢复账号失败与无活跃会话切号登录均立即撤销旧账号通知', () async {
    final accounts = await savedAccounts();
    final oldAccountId = accounts.activeAccountId!;
    final cleanedAccounts = <String>[];
    var reconciledStale = 0;
    final bridge = FakeBridgeAdapter(
      accountClientFactory: (_, _) => throw StateError('corrupt db'),
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-p0-2',
      bridge: bridge,
      localAccountStore: accounts,
      cleanupNotifications: (id) async => cleanedAccounts.add(id),
      reconcileStaleNotifications: () async => reconciledStale++,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    expect(session.phase.value, AppPhase.login);
    expect(cleanedAccounts, [oldAccountId]);
    expect(
      bridge.revokedNotificationAccounts.map((e) => e.accountId),
      contains(oldAccountId),
    );
    expect(reconciledStale, 1);

    // 紧接着直接以另一账号 B 登录（此时无活动 AuthenticatedSession）-> 同样触发旧账号清理。
    final accounts2 = await savedAccounts();
    final prevId = accounts2.activeAccountId!;
    final cleanedOnSwitch = <String>[];
    final bridge2 = FakeBridgeAdapter(
      accountClientFactory: (id, _) => throw StateError('restore fail'),
    );
    final session2 = AppSession(
      configDir: '/tmp/ubaa-p0-2-switch',
      bridge: bridge2,
      localAccountStore: accounts2,
      cleanupNotifications: (id) async => cleanedOnSwitch.add(id),
    );
    addTearDown(session2.dispose);
    await session2.bootstrap(triggerStartupRevalidation: false);
    cleanedOnSwitch.clear();
    bridge2.revokedNotificationAccounts.clear();

    await session2.login(
      const LoginInput(username: '23999999', password: 'pw'),
      triggerStartupRevalidation: false,
    );
    expect(session2.localAccountId, isNot(prevId));
    expect(cleanedOnSwitch, contains(prevId));
    expect(
      bridge2.revokedNotificationAccounts.map((e) => e.accountId),
      contains(prevId),
    );
  });

  testWidgets('Stage 8B 普通 SSO 后台授权前提、基线种子、onRevokeSso 剥离/撤销与重认证恢复', (
    tester,
  ) async {
    final accounts = await startup.widgetAccounts(tester);
    await tester.runAsync(
      () => accounts.saveNotificationSettings(
        const NotificationSettings(enabled: false),
      ),
    );
    final owner = accounts.activeAccountId!;
    final username = accounts.activeAccount!.username;
    final gateway = _FakeNotificationGateway(
      capabilities: const NotificationCapabilities(
        supported: true,
        permissionStatus: NotificationPermissionStatus.granted,
        canScheduleLocal: true,
        supportsAgentReminder: true,
        supportsBackgroundPoll: true,
      ),
    );
    final client = FakeBridgeSessionClient(accountId: owner)
      ..cachedDormitoryMeters = [
        const BridgeCachedDormitoryMeter(
          source: 'shsd',
          id: 40558,
          kind: MeterKind.airConditioning,
          address: '1公寓-312[空调]',
          boundAtEpochMs: 1700000000000,
        ),
      ]
      ..gradeScoreBaselines = const [
        SeededGradeBaseline(
          degree: GradeBaselineDegree.undergraduate,
          baseline: GradeScoreBaseline(
            termCode: '2026-2027-1',
            termName: '2026秋',
            scores: [
              GradeScoreEntry(
                key: 'course-1',
                courseName: '编译原理',
                courseCode: 'B3J061010',
                score: '95',
              ),
            ],
          ),
        ),
        SeededGradeBaseline(
          degree: GradeBaselineDegree.graduate,
          baseline: GradeScoreBaseline(
            termCode: '2026-2027-1',
            termName: '2026秋',
            scores: [
              GradeScoreEntry(
                key: 'grad-course-1',
                courseName: '高级操作系统',
                courseCode: 'G061010',
                score: '92',
              ),
            ],
          ),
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

    await tester.runAsync(
      () => access.updateSettings(
        const NotificationSettings(
          enabled: true,
          dormitoryEnabled: true,
          ssoUpdatesEnabled: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(gateway.syncedGrants, hasLength(1));
    final withoutSso =
        jsonDecode(gateway.syncedGrants.last.grantJson) as Map<String, Object?>;
    expect(withoutSso['sso'], isNull);

    // 显式开启 ssoUpdatesEnabled=true -> 写入精确 SsoPollGrant schema 与 seed_grade_baselines。
    await tester.runAsync(
      () => access.updateSettings(
        access.state.value.settings.copyWith(ssoUpdatesEnabled: true),
      ),
    );
    await tester.pumpAndSettle();
    expect(gateway.syncedGrants, hasLength(2));
    final withSso =
        jsonDecode(gateway.syncedGrants.last.grantJson) as Map<String, Object?>;
    final sso = withSso['sso']! as Map<String, Object?>;
    expect(sso['enabled'], isTrue);
    expect(sso['username'], username);
    expect(sso['password'], 'fixture-password');
    expect(sso['grades_enabled'], isTrue);
    expect(sso['coursework_enabled'], isTrue);
    expect(sso['allow_ocr'], isTrue);
    expect(sso['campus_preference'], 'auto');
    expect(sso['seed_grade_baselines'], [
      {
        'degree': 'undergraduate',
        'baseline': {
          'term_code': '2026-2027-1',
          'term_name': '2026秋',
          'scores': [
            {
              'key': 'course-1',
              'course_name': '编译原理',
              'course_code': 'B3J061010',
              'score': '95',
            },
          ],
        },
      },
      {
        'degree': 'graduate',
        'baseline': {
          'term_code': '2026-2027-1',
          'term_name': '2026秋',
          'scores': [
            {
              'key': 'grad-course-1',
              'course_name': '高级操作系统',
              'course_code': 'G061010',
              'score': '92',
            },
          ],
        },
      },
    ]);

    // 触发 l0b_invalid_credentials -> 删除 school_cred 并经 onRevokeSso 立即剥离 sso（保留宿舍低电量）。
    client.emitEvent(
      const AuthNeedsInteractionEvent(reason: 'l0b_invalid_credentials'),
    );
    await tester.runAsync(
      () => startup.pumpRecoveryUntil(
        tester,
        () => gateway.syncedGrants.length == 3,
      ),
    );
    expect(await tester.runAsync(() => accounts.schoolPassword(owner)), isNull);
    expect(access.state.value.ssoCredentialInvalidated, isTrue);
    final strippedGrant =
        jsonDecode(gateway.syncedGrants.last.grantJson) as Map<String, Object?>;
    expect(strippedGrant['sso'], isNull);
    expect(strippedGrant['dormitory'], isNotNull);

    // 关闭宿舍低电量后仅保留 ssoUpdatesEnabled=true，无有效 school_cred -> 立即撤销整个后台授权。
    final revokesBeforeOnlySso = gateway.revokedGrants.length;
    await tester.runAsync(
      () => access.updateSettings(
        access.state.value.settings.copyWith(dormitoryEnabled: false),
      ),
    );
    await tester.pumpAndSettle();
    expect(gateway.revokedGrants.length, greaterThan(revokesBeforeOnlySso));

    // 单独开启 ssoUpdatesEnabled=true（无零 SSO 源）后触发 l0b_invalid_credentials -> 直接撤销整个后台授权。
    final accounts2 = await startup.widgetAccounts(tester);
    final owner2 = accounts2.activeAccountId!;
    final gateway2 = _FakeNotificationGateway(
      capabilities: const NotificationCapabilities(
        supported: true,
        permissionStatus: NotificationPermissionStatus.granted,
        canScheduleLocal: true,
        supportsAgentReminder: true,
        supportsBackgroundPoll: true,
      ),
    );
    final client2 = FakeBridgeSessionClient(accountId: owner2);
    await tester.pumpWidget(
      buildTestHost(
        key: const ValueKey('sso-only-revoke-host'),
        backend: FakeBridgeAdapter(
          openClientFactory: () => client2,
          accountClientFactory: (_, _) => client2,
        ),
        localAccountStore: accounts2,
        notificationGateway: gateway2,
      ),
    );
    await accounts2.settle(tester);
    await tester.pumpAndSettle();
    final shell2 = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    await tester.runAsync(
      () => shell2.host.notificationAccess!.updateSettings(
        const NotificationSettings(enabled: true, ssoUpdatesEnabled: true),
      ),
    );
    await tester.pumpAndSettle();
    expect(gateway2.syncedGrants, hasLength(1));

    final revokes2Before = gateway2.revokedGrants.length;
    client2.emitEvent(
      const AuthNeedsInteractionEvent(reason: 'l0b_invalid_credentials'),
    );
    await tester.runAsync(
      () => startup.pumpRecoveryUntil(
        tester,
        () => gateway2.revokedGrants.length > revokes2Before,
      ),
    );
    expect(gateway2.revokedGrants.length, greaterThan(revokes2Before));
  });

  testWidgets(
    'Helium 8B P1-1 回归：相邻源读取临时失败不得阻止 l0b_invalid_credentials 剥离或撤销 sso',
    (tester) async {
      // 场景 A：mail 健康 + dormitory 临时读失败 -> 立即重写授权剥离 sso（保留 mail，置 dormitory=null），
      // 且不缓存降级摘要，dormitory 恢复后自动补回（同时保持 sso=null）。
      final accounts = await startup.widgetAccounts(tester);
      final owner = accounts.activeAccountId!;
      final gateway = _FakeNotificationGateway(
        capabilities: const NotificationCapabilities(
          supported: true,
          permissionStatus: NotificationPermissionStatus.granted,
          canScheduleLocal: true,
          supportsAgentReminder: true,
          supportsBackgroundPoll: true,
        ),
      );
      final client = FakeBridgeSessionClient(accountId: owner)
        ..cachedDormitoryMeters = [
          const BridgeCachedDormitoryMeter(
            source: 'shsd',
            id: 40558,
            kind: MeterKind.airConditioning,
            address: '1公寓-312[空调]',
            boundAtEpochMs: 1700000000000,
          ),
        ];

      await tester.pumpWidget(
        buildTestHost(
          key: const ValueKey('revoke-sso-sibling-strip-host'),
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

      await tester.runAsync(
        () => accounts.secrets.saveMail(
          const MailCredential(
            email: 'fixture@buaa.edu.cn',
            password: 'synthetic-app-password',
            aliases: ['alias@buaa.edu.cn'],
          ),
        ),
      );
      final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
      final access = shell.host.notificationAccess!;
      await tester.runAsync(
        () => access.updateSettings(
          const NotificationSettings(
            enabled: true,
            mailEnabled: true,
            dormitoryEnabled: true,
            ssoUpdatesEnabled: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final initialGrant =
          jsonDecode(gateway.syncedGrants.last.grantJson)
              as Map<String, Object?>;
      expect(initialGrant['sso'], isNotNull);
      expect(initialGrant['mail'], isNotNull);
      expect(initialGrant['dormitory'], isNotNull);

      client.cachedDormitoryMetersError = StateError('sqlite busy');
      await tester.runAsync(
        () => access.updateSettings(
          access.state.value.settings.copyWith(ssoUpdatesEnabled: false),
        ),
      );
      final reduced = jsonDecode(gateway.syncedGrants.last.grantJson) as Map;
      expect(reduced['sso'], isNull);
      expect(reduced['mail'], isNotNull);
      client.cachedDormitoryMetersError = null;
      await tester.runAsync(
        () => access.updateSettings(const NotificationSettings()),
      );
      final syncsBeforeRevoke = gateway.syncedGrants.length;
      client.cachedDormitoryMetersError = StateError('sqlite busy');
      client.emitEvent(
        const AuthNeedsInteractionEvent(reason: 'l0b_invalid_credentials'),
      );
      await tester.runAsync(
        () => startup.pumpRecoveryUntil(
          tester,
          () => gateway.syncedGrants.length > syncsBeforeRevoke,
        ),
      );
      final strippedGrant =
          jsonDecode(gateway.syncedGrants.last.grantJson)
              as Map<String, Object?>;
      expect(strippedGrant['sso'], isNull);
      expect(strippedGrant['mail'], isNotNull);
      expect(strippedGrant['dormitory'], isNull);
      expect(access.state.value.ssoCredentialInvalidated, isTrue);

      // dormitory 恢复后再次触发同步 -> 补回 dormitory，同时保持 sso=null。
      final syncsBeforeRecover = gateway.syncedGrants.length;
      client.cachedDormitoryMetersError = null;
      await tester.runAsync(
        () => shell.host.store!.onResourceUpdated(
          'dormitory',
          mutationSeq: 2,
          batchFinal: true,
        ),
      );
      await tester.runAsync(
        () => startup.pumpRecoveryUntil(
          tester,
          () => gateway.syncedGrants.length > syncsBeforeRecover,
        ),
      );
      final recoveredGrant =
          jsonDecode(gateway.syncedGrants.last.grantJson)
              as Map<String, Object?>;
      expect(recoveredGrant['sso'], isNull);
      expect(recoveredGrant['mail'], isNotNull);
      expect(recoveredGrant['dormitory'], isNotNull);

      // 场景 B：无健康零 SSO 源（仅 dormitory + sso），且 dormitory 读取临时失败 -> 立即撤销整个后台授权。
      final accounts2 = await startup.widgetAccounts(tester);
      final owner2 = accounts2.activeAccountId!;
      final gateway2 = _FakeNotificationGateway(
        capabilities: const NotificationCapabilities(
          supported: true,
          permissionStatus: NotificationPermissionStatus.granted,
          canScheduleLocal: true,
          supportsAgentReminder: true,
          supportsBackgroundPoll: true,
        ),
      );
      final client2 = FakeBridgeSessionClient(accountId: owner2)
        ..cachedDormitoryMeters = [
          const BridgeCachedDormitoryMeter(
            source: 'shsd',
            id: 40558,
            kind: MeterKind.airConditioning,
            address: '1公寓-312[空调]',
            boundAtEpochMs: 1700000000000,
          ),
        ];

      await tester.pumpWidget(
        buildTestHost(
          key: const ValueKey('revoke-sso-sibling-full-revoke-host'),
          backend: FakeBridgeAdapter(
            openClientFactory: () => client2,
            accountClientFactory: (_, _) => client2,
          ),
          localAccountStore: accounts2,
          notificationGateway: gateway2,
        ),
      );
      await accounts2.settle(tester);
      await tester.pumpAndSettle();

      final shell2 = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
      await tester.runAsync(
        () => shell2.host.notificationAccess!.updateSettings(
          const NotificationSettings(
            enabled: true,
            dormitoryEnabled: true,
            ssoUpdatesEnabled: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final seededGrant =
          jsonDecode(gateway2.syncedGrants.last.grantJson)
              as Map<String, Object?>;
      expect(seededGrant['sso'], isNotNull);

      final revokesBefore = gateway2.revokedGrants.length;
      client2.cachedDormitoryMetersError = StateError('sqlite busy');
      client2.emitEvent(
        const AuthNeedsInteractionEvent(reason: 'l0b_invalid_credentials'),
      );
      await tester.runAsync(
        () => startup.pumpRecoveryUntil(
          tester,
          () => gateway2.revokedGrants.length > revokesBefore,
        ),
      );
      expect(gateway2.revokedGrants.length, greaterThan(revokesBefore));
    },
  );

  for (final granted in [true, false]) {
    testWidgets('后台成绩并入前不读取基线或删除密钥，已授权=$granted', (tester) async {
      final accounts = await startup.widgetAccounts(tester);
      await accounts.attach(accounts.activeAccount!, initialPrefs: {});
      await accounts.secrets.readOrCreateNotificationKeyBase64();
      final client = _PendingGradeClient(accountId: accounts.activeAccountId!);
      final gateway = _FakeNotificationGateway(
        capabilities: NotificationCapabilities(
          supported: true,
          permissionStatus: granted
              ? NotificationPermissionStatus.granted
              : NotificationPermissionStatus.denied,
          canScheduleLocal: true,
          supportsAgentReminder: true,
          supportsBackgroundPoll: true,
        ),
      );
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
          localAccountStore: accounts,
          notificationGateway: gateway,
        ),
      );
      await tester.pumpAndSettle();
      expect(client.baselineReads, 0);
      expect(gateway.revokedGrants, isEmpty);
      expect(
        await accounts.secrets.readExistingNotificationKeyBytes(),
        isNotNull,
      );
      client.merge.complete();
      await tester.pumpAndSettle();
      if (granted) {
        expect(client.baselineReads, greaterThan(0));
        expect(gateway.syncedGrants, isNotEmpty);
      } else {
        expect(gateway.revokedGrants, isNotEmpty);
        expect(
          await accounts.secrets.readExistingNotificationKeyBytes(),
          isNull,
        );
      }
    });
  }

  testWidgets('系统权限弹窗期间可更新设置和撤销凭据，重启后不会重复自动询问', (tester) async {
    final accounts = await startup.widgetAccounts(tester);
    const caps = NotificationCapabilities(
      supported: true,
      permissionStatus: NotificationPermissionStatus.notDetermined,
      canScheduleLocal: true,
      supportsAgentReminder: true,
      supportsBackgroundPoll: true,
    );
    Future<NotificationAccess> open(_FakeNotificationGateway gateway) async {
      final client = FakeBridgeSessionClient(
        accountId: accounts.activeAccountId!,
      );
      await tester.pumpWidget(
        buildTestHost(
          key: UniqueKey(),
          backend: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
          localAccountStore: accounts,
          notificationGateway: gateway,
        ),
      );
      await tester.pumpAndSettle();
      return tester
          .widget<UbaaMainShell>(find.byType(UbaaMainShell))
          .host
          .notificationAccess!;
    }

    final gateway = _FakeNotificationGateway(capabilities: caps)
      ..permissionDialog = Completer<void>();
    final access = await open(gateway);
    expect(gateway.requestPermissionCalls, 1);
    expect(
      await accounts.readValue(
        'notifications.permission_prompted',
        domain: ValueDomain.localOnly,
      ),
      isTrue,
    );
    await access.updateSettings(
      const NotificationSettings(scheduleLeadMinutes: 25),
    );
    await accounts.rejectPassword(accounts.activeAccountId!);
    expect(gateway.revokedGrants, isNotEmpty);
    gateway.permissionDialog!.complete();
    await tester.pumpAndSettle();
    expect(access.state.value.settings.scheduleLeadMinutes, 25);
    expect(access.state.value.capabilities.permissionGranted, isTrue);
    await access.resync();
    expect(gateway.synced, isNotEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    final restarted = _FakeNotificationGateway(capabilities: caps);
    await open(restarted);
    expect(restarted.requestPermissionCalls, 0);
  });

  testWidgets('默认开启时 notDetermined 自动请求权限一次，显式关闭不弹窗', (tester) async {
    await withClock(
      Clock.fixed(DateTime.parse('2026-11-16T08:00:00+08:00')),
      () async {
        final accounts = await startup.widgetAccounts(tester);
        final owner = accounts.activeAccountId!;
        final gateway = _FakeNotificationGateway(
          capabilities: const NotificationCapabilities(
            supported: true,
            permissionStatus: NotificationPermissionStatus.notDetermined,
            canScheduleLocal: true,
            supportsAgentReminder: true,
            supportsBackgroundPoll: true,
          ),
        );
        final client = FakeBridgeSessionClient(accountId: owner)
          ..localReminders = [
            BridgeLocalReminderItem(
              id: 'auto-1',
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
          ];

        await tester.pumpWidget(
          buildTestHost(
            key: const ValueKey('auto-permission-host'),
            backend: FakeBridgeAdapter(
              openClientFactory: () => client,
              accountClientFactory: (_, _) => client,
            ),
            localAccountStore: accounts,
            notificationGateway: gateway,
          ),
        );
        await accounts.settle(tester);
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();

        expect(gateway.requestPermissionCalls, 1);
        final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
        expect(
          shell
              .host
              .notificationAccess!
              .state
              .value
              .capabilities
              .permissionGranted,
          isTrue,
        );
        expect(gateway.synced, isNotEmpty);
        expect(gateway.syncedGrants, isNotEmpty);

        // 已显式关闭通知且权限为 notDetermined -> 冷启动不自动弹窗。
        final accountsOff = await startup.widgetAccounts(tester);
        await tester.runAsync(
          () => accountsOff.saveNotificationSettings(
            const NotificationSettings(enabled: false),
          ),
        );
        final gatewayOff = _FakeNotificationGateway(
          capabilities: const NotificationCapabilities(
            supported: true,
            permissionStatus: NotificationPermissionStatus.notDetermined,
            canScheduleLocal: true,
            supportsAgentReminder: true,
            supportsBackgroundPoll: true,
          ),
        );
        final clientOff = FakeBridgeSessionClient(
          accountId: accountsOff.activeAccountId!,
        );
        await tester.pumpWidget(
          buildTestHost(
            key: const ValueKey('explicit-off-no-prompt-host'),
            backend: FakeBridgeAdapter(
              openClientFactory: () => clientOff,
              accountClientFactory: (_, _) => clientOff,
            ),
            localAccountStore: accountsOff,
            notificationGateway: gatewayOff,
          ),
        );
        await accountsOff.settle(tester);
        await tester.pumpAndSettle();
        expect(gatewayOff.requestPermissionCalls, 0);
      },
    );
  });

  testWidgets('权限 denied 时不弹窗、不写入后台授权、不排期本地提醒，恢复授权后自动同步', (tester) async {
    await withClock(
      Clock.fixed(DateTime.parse('2026-11-16T08:00:00+08:00')),
      () async {
        final accounts = await startup.widgetAccounts(tester);
        final owner = accounts.activeAccountId!;
        final gateway = _FakeNotificationGateway(
          capabilities: const NotificationCapabilities(
            supported: true,
            permissionStatus: NotificationPermissionStatus.denied,
            canScheduleLocal: true,
            supportsAgentReminder: true,
            supportsBackgroundPoll: true,
          ),
        );
        final client = FakeBridgeSessionClient(accountId: owner)
          ..localReminders = [
            BridgeLocalReminderItem(
              id: 'denied-1',
              source: ReminderSource.schedule,
              channel: ReminderChannel.scheduleExam,
              title: '大学物理',
              body: '主M301',
              eventAt: const BridgeAgendaTime(
                rfc3339: '2026-11-16T10:00:00+08:00',
                timezone: 'Asia/Shanghai',
              ),
              targetKind: BridgeReminderTargetKind.school,
            ),
          ];

        await tester.pumpWidget(
          buildTestHost(
            key: const ValueKey('permission-denied-host'),
            backend: FakeBridgeAdapter(
              openClientFactory: () => client,
              accountClientFactory: (_, _) => client,
            ),
            localAccountStore: accounts,
            notificationGateway: gateway,
          ),
        );
        await accounts.settle(tester);
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();

        expect(gateway.requestPermissionCalls, 0);
        expect(gateway.synced, isEmpty);
        expect(gateway.syncedGrants, isEmpty);
        expect(gateway.revokedGrants, isNotEmpty);

        final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
        final access = shell.host.notificationAccess!;
        expect(
          access.state.value.capabilities.nativeLocalSchedulingActive,
          isFalse,
        );
        expect(access.state.value.antiDoubleRingActive, isFalse);

        // 用户在系统设置中授予权限并回到前台 -> 自动恢复本地排期与后台授权同步。
        gateway.capabilities = const NotificationCapabilities(
          supported: true,
          permissionStatus: NotificationPermissionStatus.granted,
          canScheduleLocal: true,
          supportsAgentReminder: true,
          supportsBackgroundPoll: true,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.runAsync(
          () => startup.pumpRecoveryUntil(
            tester,
            () => gateway.synced.isNotEmpty && gateway.syncedGrants.isNotEmpty,
          ),
        );
        expect(gateway.synced.last.items, hasLength(1));
        expect(gateway.syncedGrants, isNotEmpty);
        expect(
          access.state.value.capabilities.nativeLocalSchedulingActive,
          isTrue,
        );

        // 权限后续被用户在系统设置中撤销 -> 回到前台自动撤销活跃后台授权并停止本地排期。
        final revokesBeforeDeny = gateway.revokedGrants.length;
        final syncedBeforeDeny = gateway.synced.length;
        gateway.capabilities = const NotificationCapabilities(
          supported: true,
          permissionStatus: NotificationPermissionStatus.denied,
          canScheduleLocal: true,
          supportsAgentReminder: true,
          supportsBackgroundPoll: true,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.runAsync(
          () => startup.pumpRecoveryUntil(
            tester,
            () => gateway.revokedGrants.length > revokesBeforeDeny,
          ),
        );
        expect(gateway.synced.length, syncedBeforeDeny);
        expect(access.state.value.scheduledCount, 0);
      },
    );
  });

  testWidgets('读取通知设置失败时 Fail-Closed：禁用且不弹窗、不同步、不撤销原活跃授权', (tester) async {
    await withClock(
      Clock.fixed(DateTime.parse('2026-11-16T08:00:00+08:00')),
      () async {
        final accounts = _FailingNotificationSettingsAccounts();
        await accounts.activate('fixture-user', 'fixture-password');
        addTearDown(() => tester.pumpWidget(const SizedBox()));
        final owner = accounts.activeAccountId!;
        final gateway = _FakeNotificationGateway(
          capabilities: const NotificationCapabilities(
            supported: true,
            permissionStatus: NotificationPermissionStatus.notDetermined,
            canScheduleLocal: true,
            supportsAgentReminder: true,
            supportsBackgroundPoll: true,
          ),
        );
        final client = FakeBridgeSessionClient(accountId: owner)
          ..localReminders = [
            BridgeLocalReminderItem(
              id: 'fail-closed-1',
              source: ReminderSource.schedule,
              channel: ReminderChannel.scheduleExam,
              title: '数据结构',
              body: '主M102',
              eventAt: const BridgeAgendaTime(
                rfc3339: '2026-11-16T10:00:00+08:00',
                timezone: 'Asia/Shanghai',
              ),
              targetKind: BridgeReminderTargetKind.school,
            ),
          ];

        await tester.pumpWidget(
          buildTestHost(
            key: const ValueKey('settings-load-failed-host'),
            backend: FakeBridgeAdapter(
              openClientFactory: () => client,
              accountClientFactory: (_, _) => client,
            ),
            localAccountStore: accounts,
            notificationGateway: gateway,
          ),
        );
        await accounts.settle(tester);
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();

        final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
        final access = shell.host.notificationAccess!;
        expect(gateway.requestPermissionCalls, 0);
        expect(gateway.synced, isEmpty);
        expect(gateway.syncedGrants, isEmpty);
        expect(gateway.revokedGrants, isEmpty);
        expect(access.state.value.enabled, isFalse);
        expect(access.state.value.errorMessage, isNotNull);
        expect(access.state.value.errorMessage, isNotEmpty);
        const original = NotificationSettings(
          enabled: false,
          ddlLeadMinutes: 10,
          mailEnabled: false,
        );
        await accounts.saveNotificationSettings(original);
        await access.setEnabled(true);
        accounts.failRead = false;
        expect(await accounts.readNotificationSettings(), original);
        await access.setEnabled(true);
        expect(
          await accounts.readNotificationSettings(),
          original.copyWith(enabled: true),
        );
        expect(access.state.value.enabled, isTrue);
        accounts.failWrite = true;
        await expectLater(access.setEnabled(false), throwsStateError);
        expect(access.state.value.enabled, isTrue);
        expect(access.state.value.errorMessage, isNotEmpty);
      },
    );
  });

  testWidgets('OHOS syncLocalReminders 部分失败(2/3)与全部失败(0/3)准确回传数量并显示错误', (
    tester,
  ) async {
    await withClock(Clock.fixed(DateTime.utc(2026, 11, 16, 0, 0)), () async {
      const owner = 'ohos-partial-fail-account';
      var publishedToReturn = 2;
      final gateway = _FakeNotificationGateway(
        capabilities: const NotificationCapabilities(
          supported: true,
          permissionStatus: NotificationPermissionStatus.granted,
          canScheduleLocal: true,
          supportsAgentReminder: true,
          supportsBackgroundPoll: true,
        ),
        syncLocalRemindersResult: (_) => publishedToReturn,
      );
      final client = FakeBridgeSessionClient(accountId: owner)
        ..localReminders = [
          for (var i = 1; i <= 3; i++)
            BridgeLocalReminderItem(
              id: 'ohos-item-$i',
              source: ReminderSource.schedule,
              channel: ReminderChannel.scheduleExam,
              title: '课程 $i',
              body: '教室 $i',
              eventAt: BridgeAgendaTime(
                rfc3339:
                    '2026-11-16T${(9 + i).toString().padLeft(2, '0')}:00:00+08:00',
                timezone: 'Asia/Shanghai',
              ),
              targetKind: BridgeReminderTargetKind.school,
            ),
        ];
      final accounts = MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: owner, username: '22379999'),
      );

      await tester.pumpWidget(
        buildTestHost(
          key: const ValueKey('ohos-partial-fail-host'),
          backend: FakeBridgeAdapter(
            openClientFactory: () => client,
            accountClientFactory: (_, _) => client,
          ),
          localAccountStore: accounts,
          notificationGateway: gateway,
        ),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
      final access = shell.host.notificationAccess!;
      expect(access.state.value.scheduledCount, 2);
      expect(access.state.value.errorMessage, '部分提醒排期失败（已排期 2/3 条）');

      // 全部失败 (0/3)
      publishedToReturn = 0;
      await access.resync();
      await tester.pumpAndSettle();
      expect(access.state.value.scheduledCount, 0);
      expect(access.state.value.errorMessage, '系统提醒排期失败，请检查系统提醒权限');

      // 恢复全部成功 (3/3) 清除错误
      publishedToReturn = 3;
      await access.resync();
      await tester.pumpAndSettle();
      expect(access.state.value.scheduledCount, 3);
      expect(access.state.value.errorMessage, isNull);

      await tester.pumpWidget(const SizedBox());
    });
  });
}
