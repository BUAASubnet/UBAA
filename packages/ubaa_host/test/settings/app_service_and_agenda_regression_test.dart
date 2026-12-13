import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/app_service_host.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/src/callback_cache.dart';
import 'package:ubaa_host/src/coordinators/app_service_popups.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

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

  test('日程入口随 liveState 更新重建并保留系统保存结果', () async {
    final cache = HostCallbackCache();
    final liveState = ValueNotifier<AgendaLiveState>(
      const AgendaLiveState(
        service: null,
        failure: null,
        term: '',
        revision: 0,
      ),
    );
    addTearDown(liveState.dispose);
    final saver = _NoopAgendaFileSaver();

    final first = cache.resolveAgendaAccess(
      liveState: liveState,
      onChanged: () {},
      prepareSync: (_, _) =>
          () async => const AgendaSyncReport(
            status: AgendaSyncStatus.upToDate,
            pendingCount: 0,
            changedCount: 0,
          ),
      ensureSchedule: null,
      saver: saver,
    );
    expect(first.service, isNull);
    expect(first.term, isEmpty);

    final service = AgendaService(_StubAgendaBackend());
    addTearDown(service.dispose);
    liveState.value = AgendaLiveState(
      service: service,
      failure: null,
      term: '2026-2027-1',
      revision: 1,
    );

    final second = cache.resolveAgendaAccess(
      liveState: liveState,
      onChanged: () {},
      prepareSync: (_, _) =>
          () async => const AgendaSyncReport(
            status: AgendaSyncStatus.upToDate,
            pendingCount: 0,
            changedCount: 0,
          ),
      ensureSchedule: null,
      saver: saver,
    );
    expect(identical(second, first), isFalse);
    expect(identical(second.service, service), isTrue);
    expect(second.term, '2026-2027-1');
    const file = AgendaExportResult(
      ics: '合成日历',
      exportedCount: 1,
      skippedUnknownTimeCount: 0,
    );
    for (final result in AgendaFileResult.values) {
      saver.result = result;
      expect(await second.saveFile!(file, '合成.ics', () => true), result);
    }
  });
}

final class _FakeAppBootstrapBackend implements AppBootstrapBackend {
  _FakeAppBootstrapBackend(this._view);

  final AppServiceView _view;
  int refreshCalls = 0;

  @override
  Future<AppServiceView> appServiceState() async => _view;

  @override
  Future<AppServiceView> agreeAppService() async => _view;

  @override
  Future<AppServiceView> enterBasicAppService() async => _view;

  @override
  Future<AppServiceView> setAppServiceTelemetry(bool enabled) async => _view;

  @override
  Future<AppServiceEraseOutcome> eraseAppService() async =>
      AppServiceEraseOutcome.unavailable;

  @override
  Future<void> uploadAppService({required bool force}) async {}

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

final class _NoopAgendaFileSaver implements AgendaFileSaver {
  late AgendaFileResult result;
  @override
  Future<AgendaFileResult> save(
    String ics,
    String fileName,
    bool Function() isCurrent,
  ) async => result;
}

final class _StubAgendaBackend implements AgendaBackend {
  @override
  Future<void> openAccount(String accountId) async {}

  @override
  Future<void> deactivate() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
