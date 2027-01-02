import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/services/cloud_sync.dart';
import 'package:ubaa_app/src/ui/app/home.dart';
import 'package:ubaa_app/src/ui/app/profile.dart';
import 'package:ubaa_app/src/ui/features/agenda/format.dart'
    show SystemCalendarSyncAccess;
import 'package:ubaa_app/src/ui/features/home/shortcuts.dart'
    show uiDefaultHomeState;
import 'package:ubaa_app/ui.dart';

import '../support/home_shell_harness.dart';

class _StubCloudSyncBackend implements CloudSyncBackend {
  bool master = false;
  CloudSyncPresence presence = const CloudSyncPresence(
    hasAgenda: false,
    hasPreferences: false,
    hasEncryptedVault: false,
    availableDomains: [],
  );
  final Map<SyncDomain, SyncDomainSummary> summaries = {
    for (final d in SyncDomain.values)
      d: SyncDomainSummary(
        domain: d,
        enabled: false,
        status: SyncStatus.upToDate,
      ),
  };
  final _events = StreamController<SyncEvent>.broadcast();

  @override
  Future<void> openAccount(String accountId) async {}
  @override
  Future<void> deactivate() async {}
  @override
  Future<void> resetSyncMetadata() async {}
  @override
  Future<void> disableSync() => setMasterEnabled(false);
  @override
  Future<bool> masterEnabled() async => master;
  @override
  Future<void> setMasterEnabled(bool enabled) async => master = enabled;
  @override
  Future<bool> domainEnabled(SyncDomain domain) async =>
      summaries[domain]?.enabled ?? false;
  @override
  Future<void> setDomainEnabled(SyncDomain domain, bool enabled) async {
    summaries[domain] = summaries[domain]!.copyWith(enabled: enabled);
  }

  @override
  Future<SyncDomainSummary> domainSummary(SyncDomain domain) async =>
      summaries[domain]!;
  @override
  Future<List<SyncDomainSummary>> allDomainSummaries() async =>
      summaries.values.toList(growable: false);
  @override
  Future<VaultIdentity?> vaultIdentity() async => null;
  @override
  Future<SyncKvEntry?> getKv(SyncDomain domain, String key) async => null;
  @override
  Future<List<SyncKvEntry>> listKv(SyncDomain domain) async => const [];
  @override
  Future<void> setKv(
    SyncDomain domain,
    String key,
    String? valueJson,
    int nowMs,
  ) async {}
  @override
  Future<void> recordSecretChanged(String key, bool present, int nowMs) async {}
  @override
  Future<void> clearPending(SyncDomain domain) async {}
  @override
  Future<void> confirmSecretsApplied(String tokenId) async {}
  @override
  Stream<SyncEvent> subscribeEvents() => _events.stream;
  @override
  Future<CloudSyncPresence> detectPresence() async => presence;
  @override
  Future<List<RemoteVaultHead>> discoverVaults() async => const [];
  @override
  Future<String> initVault(String passphrase, int nowMs) async => 'rvk';
  @override
  Future<String> unlockVault(String passphrase, {String? vaultId}) async =>
      'rvk';
  @override
  Future<int> changePassphrase(String rvkBase64, String newPassphrase) async =>
      1;
  @override
  Future<String> resetVault(String newPassphrase, int nowMs) async => 'rvk';
  @override
  String generateRecoveryPassphrase() => 'SYNTH-RECOV';
  @override
  Future<SyncDomainSummary> syncPreferences({
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) async => summaries[SyncDomain.preferences]!;
  @override
  Future<SyncDomainSummary> syncPrivatePreferences({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) async => summaries[SyncDomain.privatePreferences]!;
  @override
  Future<SyncDomainSummary> syncImportedSchedules({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) async => summaries[SyncDomain.importedSchedules]!;
  @override
  Future<SecretsSyncOutcome> syncSecretsVault({
    required String rvkBase64,
    required Map<String, String> localSecrets,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) async => SecretsSyncOutcome(
    summary: summaries[SyncDomain.secretsVault]!,
    secretsToStore: const {},
    keysToDelete: const [],
  );
  @override
  Future<SyncDomainSummary> syncAiMemories({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) async => summaries[SyncDomain.aiMemory]!;
  @override
  Future<SyncDomainSummary> syncAiHistory({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) async => summaries[SyncDomain.aiHistory]!;
  @override
  Future<int> fetchAiConversationChunks({
    required String rvkBase64,
    required String conversationId,
  }) async => 0;

  void dispose() => unawaited(_events.close());
}

Future<CloudSyncService> _openSync(_StubCloudSyncBackend backend) async {
  final service = CloudSyncService(
    backend,
    debounceDuration: const Duration(milliseconds: 5),
    aiHistoryDebounceDuration: const Duration(milliseconds: 5),
  );
  await service.openAccount('acc-1');
  return service;
}

NotificationAccess _fakeNotify(
  ValueNotifier<NotificationState> state, {
  Future<bool> Function()? onRequestPermission,
}) => NotificationAccess(
  state: state,
  requestPermission:
      onRequestPermission ??
      () async {
        final caps = state.value.capabilities;
        state.value = state.value.copyWith(
          capabilities: NotificationCapabilities(
            supported: caps.supported,
            permissionStatus: NotificationPermissionStatus.granted,
            canScheduleLocal: caps.canScheduleLocal,
            supportsAgentReminder: caps.supportsAgentReminder,
            supportsBackgroundPoll: caps.supportsBackgroundPoll,
          ),
        );
        return true;
      },
  setEnabled: (enabled) async {
    state.value = state.value.copyWith(
      settings: state.value.settings.copyWith(enabled: enabled),
    );
  },
  updateSettings: (next) async {
    state.value = state.value.copyWith(settings: next);
  },
  setYgdkReminderEnabled: (_) async {},
  resync: () async {},
  setMailMutedSenders: (_) async {},
  muteMailSender: (_) async => true,
  unmuteMailSender: (_) async {},
  dismissNotifPermission: () async {
    final hints = state.value.onboardingHints ?? const OnboardingHints();
    state.value = state.value.copyWith(
      onboardingHints: OnboardingHints(
        notifPermissionDismissed: true,
        cloudSyncNudgeDismissed: hints.cloudSyncNudgeDismissed,
      ),
    );
  },
  dismissCloudSyncNudge: () async {
    final hints = state.value.onboardingHints ?? const OnboardingHints();
    state.value = state.value.copyWith(
      onboardingHints: OnboardingHints(
        notifPermissionDismissed: hints.notifPermissionDismissed,
        cloudSyncNudgeDismissed: true,
      ),
    );
  },
);

SystemCalendarSyncAccess _fakeCalendar(
  ValueNotifier<SystemCalendarSyncState> state,
) => SystemCalendarSyncAccess(
  state: state,
  setEnabled: (enabled) async {
    state.value = state.value.copyWith(
      settings: state.value.settings.copyWith(enabled: enabled),
    );
  },
  updateSources: (_) async {},
  setIncludeCompleted: (_) async {},
  syncNow: () async {},
  openAppSettings: () async {},
);

HomeState _homeWithSchedule({List<HomeTodo> todos = const []}) {
  final base = uiDefaultHomeState(null);
  return HomeState(
    now: base.now,
    projected: true,
    schedule: HomeScheduleState(
      date: base.schedule.date,
      slot: const SlotState<ReadResult<BridgeTodaySchedule>>(
        data: ReadResult<BridgeTodaySchedule>(
          data: BridgeTodaySchedule(date: '2026-10-01', classes: []),
        ),
      ),
    ),
    todos: todos,
  );
}

void main() {
  testWidgets('设置页顶部「提醒与同步」卡片：移动端 3 行 + 2 分隔线，桌面端 1 行无分隔线', (tester) async {
    final backend = _StubCloudSyncBackend();
    final sync = await _openSync(backend);
    final notifyState = ValueNotifier<NotificationState>(
      const NotificationState(
        supportedOnPlatform: true,
        capabilities: NotificationCapabilities(
          supported: true,
          permissionStatus: NotificationPermissionStatus.granted,
          canScheduleLocal: true,
          supportsAgentReminder: true,
          supportsBackgroundPoll: true,
        ),
        settings: NotificationSettings(enabled: true),
        scheduledCount: 4,
      ),
    );
    final calState = ValueNotifier<SystemCalendarSyncState>(
      const SystemCalendarSyncState(
        settings: SystemCalendarSyncSettings(enabled: true),
        phase: SystemCalendarSyncPhase.synced,
        syncedCount: 7,
        skippedCount: 2,
      ),
    );
    addTearDown(() {
      sync.dispose();
      backend.dispose();
      notifyState.dispose();
      calState.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: ProfileView(
            user: const UserSummary(username: 'u1'),
            settingsOnly: true,
            onLogout: () async {},
            onLogoutAndClearAccount: () async {},
            notifications: _fakeNotify(notifyState),
            systemCalendar: _fakeCalendar(calState),
            cloudSync: sync,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('提醒与同步'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('settings-notifications')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('settings-system-calendar')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('settings-cloud-sync')), findsOneWidget);
    expect(find.text('北航云盘同步'), findsOneWidget);
    expect(find.text('已开启 · 已排期 4 条'), findsOneWidget);
    expect(find.text('已同步 7 项，2 项跳过'), findsOneWidget);

    // 卡片位于「个性化」之前，且 3 行间恰有 2 条分隔线。
    expect(
      tester.getTopLeft(find.text('提醒与同步')).dy,
      lessThan(tester.getTopLeft(find.text('个性化')).dy),
    );
    final topCard = find.ancestor(
      of: find.byKey(const ValueKey('settings-cloud-sync')),
      matching: find.byType(Card),
    );
    expect(
      find.descendant(of: topCard, matching: find.byType(Divider)),
      findsNWidgets(2),
    );

    // 桌面端：不支持本地通知、无系统日历，仅渲染 1 行且无分隔线。
    notifyState.value = const NotificationState(supportedOnPlatform: false);
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: ProfileView(
            user: const UserSummary(username: 'u1'),
            settingsOnly: true,
            onLogout: () async {},
            onLogoutAndClearAccount: () async {},
            notifications: _fakeNotify(notifyState),
            systemCalendar: null,
            cloudSync: sync,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-notifications')), findsNothing);
    expect(
      find.byKey(const ValueKey('settings-system-calendar')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('settings-cloud-sync')), findsOneWidget);
    expect(
      find.descendant(
        of: find.ancestor(
          of: find.byKey(const ValueKey('settings-cloud-sync')),
          matching: find.byType(Card),
        ),
        matching: find.byType(Divider),
      ),
      findsNothing,
    );
  });

  testWidgets('「我的」页设置入口显示精简实时副标题（异常态优先）', (tester) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final backend = _StubCloudSyncBackend();
    final sync = await _openSync(backend);
    final notifyState = ValueNotifier<NotificationState>(
      const NotificationState(
        supportedOnPlatform: true,
        capabilities: NotificationCapabilities(
          supported: true,
          permissionStatus: NotificationPermissionStatus.denied,
          canScheduleLocal: true,
          supportsAgentReminder: true,
          supportsBackgroundPoll: true,
        ),
        settings: NotificationSettings(enabled: true),
      ),
    );
    addTearDown(() {
      sync.dispose();
      backend.dispose();
      notifyState.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: ShellFixture(
          initialDestination: UiDestination.me,
          notificationAccess: _fakeNotify(notifyState),
          cloudSync: sync,
        ).build(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('通知权限未开启'), findsOneWidget);

    // 权限恢复、同步未开
    notifyState.value = notifyState.value.copyWith(
      capabilities: const NotificationCapabilities(
        supported: true,
        permissionStatus: NotificationPermissionStatus.granted,
        canScheduleLocal: true,
        supportsAgentReminder: true,
        supportsBackgroundPoll: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('提醒已开启'), findsOneWidget);

    // 提醒关闭、同步未开
    notifyState.value = notifyState.value.copyWith(
      settings: const NotificationSettings(enabled: false),
    );
    await tester.pumpAndSettle();
    expect(find.text('提醒、云盘同步与外观'), findsOneWidget);

    // 提醒设置读取失败时按 fail-closed 视为未启用，不误报权限未开启或提醒已开启。
    notifyState.value = const NotificationState(
      supportedOnPlatform: true,
      settingsLoadFailed: true,
      capabilities: NotificationCapabilities(
        supported: true,
        permissionStatus: NotificationPermissionStatus.denied,
        canScheduleLocal: true,
        supportsAgentReminder: true,
        supportsBackgroundPoll: true,
      ),
      settings: NotificationSettings(enabled: true),
    );
    await tester.pumpAndSettle();
    expect(find.text('通知权限未开启'), findsNothing);
    expect(find.text('提醒、云盘同步与外观'), findsOneWidget);

    // 云盘同步存在待上传变更时显示「云盘待同步」而非「云盘已同步」。
    final pendingBackend = _StubCloudSyncBackend()
      ..master = true
      ..summaries[SyncDomain.agenda] = const SyncDomainSummary(
        domain: SyncDomain.agenda,
        enabled: true,
        status: SyncStatus.pending,
        pendingCount: 2,
      );
    final pendingSync = await _openSync(pendingBackend);
    addTearDown(() {
      pendingSync.dispose();
      pendingBackend.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: ShellFixture(
          initialDestination: UiDestination.me,
          notificationAccess: _fakeNotify(notifyState),
          cloudSync: pendingSync,
        ).build(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('云盘待同步'), findsOneWidget);
    expect(find.text('云盘已同步'), findsNothing);
  });

  testWidgets('设置页 OHOS 日历降级在未开启系统日历时显示「需开启系统日历同步」', (tester) async {
    final notifyState = ValueNotifier<NotificationState>(
      const NotificationState(
        supportedOnPlatform: true,
        capabilities: NotificationCapabilities(
          supported: true,
          permissionStatus: NotificationPermissionStatus.granted,
          canScheduleLocal: false,
          supportsAgentReminder: false,
          supportsBackgroundPoll: true,
        ),
        settings: NotificationSettings(enabled: true),
        calendarFallbackActive: true,
      ),
    );
    final calState = ValueNotifier<SystemCalendarSyncState>(
      const SystemCalendarSyncState(
        settings: SystemCalendarSyncSettings(enabled: false),
      ),
    );
    addTearDown(() {
      notifyState.dispose();
      calState.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: ProfileView(
            user: const UserSummary(username: 'u1'),
            settingsOnly: true,
            onLogout: () async {},
            onLogoutAndClearAccount: () async {},
            notifications: _fakeNotify(notifyState),
            systemCalendar: _fakeCalendar(calState),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('需开启系统日历同步'), findsOneWidget);
    expect(find.text('已开启 · 系统日历提醒'), findsNothing);

    calState.value = const SystemCalendarSyncState(
      settings: SystemCalendarSyncSettings(enabled: true),
      phase: SystemCalendarSyncPhase.permissionDenied,
    );
    await tester.pumpAndSettle();
    expect(find.text('日历权限未开启'), findsOneWidget);

    calState.value = const SystemCalendarSyncState(
      settings: SystemCalendarSyncSettings(enabled: true),
      phase: SystemCalendarSyncPhase.synced,
      syncedCount: 3,
    );
    await tester.pumpAndSettle();
    expect(find.text('已开启 · 系统日历提醒'), findsOneWidget);
  });

  testWidgets('首页轻量引导条严格互斥，关闭与授权后永久隐藏', (tester) async {
    final backend = _StubCloudSyncBackend();
    final sync = await _openSync(backend);
    final notifyState = ValueNotifier<NotificationState>(
      const NotificationState(
        supportedOnPlatform: true,
        onboardingHints: OnboardingHints(),
        capabilities: NotificationCapabilities(
          supported: true,
          permissionStatus: NotificationPermissionStatus.notDetermined,
          canScheduleLocal: true,
          supportsAgentReminder: true,
          supportsBackgroundPoll: true,
        ),
        settings: NotificationSettings(enabled: true),
      ),
    );
    final mailBound = ValueNotifier<bool>(true);
    addTearDown(() {
      sync.dispose();
      backend.dispose();
      notifyState.dispose();
      mailBound.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: HomeView(
            state: _homeWithSchedule(),
            visible: true,
            onFeatureTap: (_) {},
            onRetryFeature: (_) async {},
            onRefresh: () async {},
            onTodoTap: (_) {},
            notifications: _fakeNotify(notifyState),
            cloudSync: sync,
            mailBound: mailBound,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 两个条件同时满足时严格互斥，仅显示权限引导条。
    expect(
      find.byKey(const ValueKey('home-notif-permission-banner')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('home-cloud-sync-nudge-banner')),
      findsNothing,
    );

    // 关闭权限引导条后，云盘引导条接替出现。
    await tester.tap(
      find.byKey(const ValueKey('home-notif-permission-dismiss')),
    );
    await tester.pumpAndSettle();
    expect(notifyState.value.onboardingHints?.notifPermissionDismissed, isTrue);
    expect(
      find.byKey(const ValueKey('home-notif-permission-banner')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('home-cloud-sync-nudge-banner')),
      findsOneWidget,
    );

    // 关闭云盘引导条后两者都不再显示。
    await tester.tap(
      find.byKey(const ValueKey('home-cloud-sync-nudge-dismiss')),
    );
    await tester.pumpAndSettle();
    expect(notifyState.value.onboardingHints?.cloudSyncNudgeDismissed, isTrue);
    expect(
      find.byKey(const ValueKey('home-cloud-sync-nudge-banner')),
      findsNothing,
    );
  });

  testWidgets('首页权限引导条在用户授权后自动记录永久关闭', (tester) async {
    final notifyState = ValueNotifier<NotificationState>(
      const NotificationState(
        supportedOnPlatform: true,
        onboardingHints: OnboardingHints(),
        capabilities: NotificationCapabilities(
          supported: true,
          permissionStatus: NotificationPermissionStatus.notDetermined,
          canScheduleLocal: true,
          supportsAgentReminder: true,
          supportsBackgroundPoll: true,
        ),
        settings: NotificationSettings(enabled: true),
      ),
    );
    addTearDown(notifyState.dispose);
    var requested = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: HomeView(
            state: _homeWithSchedule(),
            visible: true,
            onFeatureTap: (_) {},
            onRetryFeature: (_) async {},
            onRefresh: () async {},
            onTodoTap: (_) {},
            notifications: _fakeNotify(
              notifyState,
              onRequestPermission: () async {
                requested++;
                notifyState.value = notifyState.value.copyWith(
                  capabilities: const NotificationCapabilities(
                    supported: true,
                    permissionStatus: NotificationPermissionStatus.granted,
                    canScheduleLocal: true,
                    supportsAgentReminder: true,
                    supportsBackgroundPoll: true,
                  ),
                );
                return true;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('home-notif-permission-banner')),
    );
    await tester.pumpAndSettle();
    expect(requested, 1);
    expect(notifyState.value.onboardingHints?.notifPermissionDismissed, isTrue);
    expect(
      find.byKey(const ValueKey('home-notif-permission-banner')),
      findsNothing,
    );
  });
}
