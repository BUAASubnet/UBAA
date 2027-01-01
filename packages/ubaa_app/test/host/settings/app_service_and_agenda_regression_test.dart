import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/app_service_host.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/host/coordinators/app_service_popups.dart';
import 'package:ubaa_app/src/host/coordinators/app_service_sync.dart';
import 'package:ubaa_app/platform.dart';

void main() {
  testWidgets('强更按门控激活去重，补元数据不重弹，门控解除后重置', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    final popups = HostAppServicePopups(
      preferences: MemoryPreferenceValues(),
      navigatorKey: nav,
      messengerKey: GlobalKey<ScaffoldMessengerState>(),
      openExternalUrl: (_) async => true,
      lifecycle: (isDisposed: () => false, isBackgrounded: () => false),
    );
    addTearDown(popups.dispose);
    await tester.pumpWidget(
      MaterialApp(navigatorKey: nav, home: const Scaffold()),
    );
    AppServiceView view(AppUpdateView? update) => AppServiceView(
      available: true,
      telemetryAllowed: false,
      consent: AppServiceConsent.agreed,
      policyVersion: 1,
      agreedPolicyVersion: 1,
      telemetryEnabled: false,
      canErase: false,
      erase: AppServiceEraseStatus.idle,
      update: update,
    );
    AppUpdateView gate(String? min, String? latest) => AppUpdateView(
      status: latest == null
          ? AppUpdateStatus.unknown
          : AppUpdateStatus.updateRequired,
      minSupportedVersion: min,
      latestVersion: latest,
      gateActive: true,
      availableDismissed: false,
    );
    final dialog = find.byKey(const ValueKey('update-required-dialog'));
    Future<void> dismiss() async {
      await tester.pumpAndSettle();
      expect(dialog, findsOneWidget);
      await tester.tap(find.text('返回'));
      await tester.pumpAndSettle();
    }

    await popups.showUpdateRequiredPrompt();
    await dismiss();
    for (final latest in ['2.9.0', '2.9.1', null]) {
      popups.applyView(view(gate('2.8.0', latest)));
      await popups.showUpdateRequiredPrompt();
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
    }
    popups.applyView(view(gate('2.9.0', '2.9.1')));
    await dismiss();
    popups.applyView(view(null));
    popups.applyView(view(gate('2.9.0', '2.9.1')));
    await dismiss();
  });

  testWidgets('HostAppServicePopups 正确暴露设置开关、更新横幅并弹出新版本更新对话框', (tester) async {
    final navKey = GlobalKey<NavigatorState>();
    final messengerKey = GlobalKey<ScaffoldMessengerState>();
    final backend = _FakeAppBootstrapBackend(
      AppServiceView(
        available: true,
        telemetryAllowed: true,
        consent: AppServiceConsent.agreed,
        policyVersion: bundledPrivacyPolicy.version,
        agreedPolicyVersion: bundledPrivacyPolicy.version,
        telemetryEnabled: true,
        canErase: false,
        erase: AppServiceEraseStatus.idle,
        update: AppUpdateView(
          status: AppUpdateStatus.updateAvailable,
          latestVersion: '2.9.0',
          url: Uri.parse('https://example.com/release'),
          releaseNotes: '修复关键问题',
          gateActive: false,
          availableDismissed: false,
        ),
        announcements: [
          AppAnnouncement(
            id: 'banner-1',
            level: AppAnnouncementLevel.banner,
            title: '系统通知',
            body: '今晚维护',
            startsAt: DateTime.now().subtract(const Duration(hours: 1)),
          ),
        ],
      ),
    );
    var changed = 0;
    final log = LocalDiagnostics();
    final popups = HostAppServicePopups(
      diagnostics: log,
      preferences: MemoryPreferenceValues(),
      navigatorKey: navKey,
      messengerKey: messengerKey,
      openExternalUrl: (_) async => true,
      lifecycle: (isDisposed: () => false, isBackgrounded: () => false),
      onChanged: () => changed++,
      appService: backend,
    );
    addTearDown(popups.dispose);

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navKey,
        scaffoldMessengerKey: messengerKey,
        home: const Scaffold(body: SizedBox.shrink()),
      ),
    );
    await popups.refresh(force: true);
    await tester.pumpAndSettle();

    expect(backend.refreshCalls, 1);
    expect(log.records.single.operation, DiagnosticOperation.appService);
    expect(log.exportText(), isNot(contains('PRIVATE')));
    expect(changed, greaterThan(0));
    expect(popups.controls, isNotNull);
    expect(popups.controls!.view.telemetryEnabled, isTrue);
    expect(popups.notices, isNotNull);
    expect(popups.notices!.update?.latestVersion, '2.9.0');
    expect(popups.notices!.banners, hasLength(1));
    expect(find.textContaining('2.9.0'), findsWidgets);
  });

  test('应用服务首次打开失败后在同意隐私时只重开一次', () async {
    final backend = _FakeAppBootstrapBackend(
      const AppServiceView(
        available: true,
        telemetryAllowed: true,
        consent: AppServiceConsent.agreed,
        policyVersion: 1,
        agreedPolicyVersion: 1,
        telemetryEnabled: true,
        canErase: false,
        erase: AppServiceEraseStatus.idle,
      ),
    );
    var opens = 0;
    var connected = false;
    final sync = HostAppServiceSync(
      preferences: MemoryPreferenceValues(),
      navigatorKey: GlobalKey<NavigatorState>(),
      isDisposed: () => false,
      isBackgrounded: () => false,
      onChanged: () {},
      onPrivacyAccepted: () => connected = true,
      retryOpen: () async {
        opens++;
        return backend;
      },
    );
    addTearDown(sync.dispose);
    await sync.initialize(
      shouldPromptAtStartup: () async => false,
      onReady: ({required privacyAccepted}) async =>
          expect(privacyAccepted, isFalse),
    );
    expect(opens, 0);
    await sync.acceptPrivacy();
    await sync.attempt(force: true);
    await sync.acceptPrivacy();
    expect(opens, 1);
    expect(connected, isTrue);
    expect(sync.backend, same(backend));
    expect(backend.uploads, greaterThan(0));
  });

  test('D-09: openConfiguredAppServiceDetailed 区分未配置与超时状态', () async {
    var versionReads = 0;
    final result = await openConfiguredAppServiceDetailed(
      configDirectory: '/tmp/ubaa-d09-test',
      surface: Surface.gui,
      release: false,
      readVersion: () async {
        versionReads++;
        return '1.0.0';
      },
    );
    expect(result.service, isNull);
    expect(result.status, AppServiceOpenStatus.unconfigured);
    expect(result.status, isNot(AppServiceOpenStatus.timedOut));
    expect(versionReads, 0);
  });

  test('后台同步自动擦除完成时刷新视图状态避免残留 pending', () async {
    final backend = _FakeAppBootstrapBackend(
      const AppServiceView(
        available: true,
        telemetryAllowed: false,
        consent: AppServiceConsent.agreed,
        policyVersion: 1,
        agreedPolicyVersion: 1,
        telemetryEnabled: true,
        canErase: false,
        erase: AppServiceEraseStatus.pending,
      ),
    );
    final updated = <AppServiceView>[];
    final sync = HostAppServiceSync(
      preferences: MemoryPreferenceValues(),
      navigatorKey: GlobalKey<NavigatorState>(),
      isDisposed: () => false,
      isBackgrounded: () => false,
      onChanged: () {},
      onViewUpdated: updated.add,
      appService: backend,
    );
    addTearDown(sync.dispose);

    backend.uploadEraseOutcome = AppServiceEraseOutcome.succeeded;
    backend.stateView = const AppServiceView(
      available: true,
      telemetryAllowed: true,
      consent: AppServiceConsent.agreed,
      policyVersion: 1,
      agreedPolicyVersion: 1,
      telemetryEnabled: true,
      canErase: false,
      erase: AppServiceEraseStatus.idle,
    );
    await sync.attempt(force: true);
    expect(updated, hasLength(1));
    expect(updated.single.erase, AppServiceEraseStatus.idle);
    expect(updated.single.telemetryAllowed, isTrue);
  });
}

final class _FakeAppBootstrapBackend implements AppBootstrapBackend {
  _FakeAppBootstrapBackend(this._view) : stateView = _view;

  final AppServiceView _view;
  AppServiceView stateView;
  AppServiceEraseOutcome uploadEraseOutcome =
      AppServiceEraseOutcome.unavailable;
  int refreshCalls = 0;

  @override
  Future<AppServiceView> appServiceState() async => stateView;

  @override
  Future<AppServiceView> agreeAppService() async => _view;

  @override
  Future<AppServiceView> setAppServiceTelemetry(bool enabled) async => _view;

  @override
  Future<AppServiceEraseOutcome> eraseAppService() async =>
      AppServiceEraseOutcome.unavailable;

  @override
  Future<AppServiceEraseOutcome> uploadAppService({required bool force}) async {
    uploads++;
    return uploadEraseOutcome;
  }

  int uploads = 0;

  @override
  Future<void> recordAppService(TelemetryRecord record) async {}

  @override
  Future<void> refreshAppBootstrap({required bool force}) async {
    refreshCalls++;
    throw StateError('PRIVATE');
  }

  @override
  Future<AppServiceView> markAppAnnouncementRead(String id) async => _view;

  @override
  Future<AppServiceView> dismissAppUpdateAvailable(
    String latestVersion,
  ) async => _view;
}
