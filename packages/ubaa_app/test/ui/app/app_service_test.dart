import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/app/about.dart';
import 'package:ubaa_app/src/ui/app/app_service/notices.dart';
import 'package:ubaa_app/src/ui/app/app_service/settings.dart';
import 'package:ubaa_app/ui.dart';

AppServiceView _view({
  AppServiceConsent consent = AppServiceConsent.agreed,
  bool telemetryAllowed = true,
  bool telemetryEnabled = true,
  bool canErase = true,
  AppServiceEraseStatus erase = AppServiceEraseStatus.idle,
}) => AppServiceView(
  available: true,
  telemetryAllowed: telemetryAllowed,
  consent: consent,
  policyVersion: 2,
  agreedPolicyVersion: consent == AppServiceConsent.agreed ? 2 : null,
  telemetryEnabled: telemetryEnabled,
  canErase: canErase,
  erase: erase,
);

class _Calls {
  final log = <String>[];
  Object? failure;

  Future<void> _record(String name) async {
    log.add(name);
    if (failure case final error?) throw error;
  }

  AppServiceControls controls(
    AppServiceView view, {
    AppUpdateControls? update,
  }) => AppServiceControls(
    view: view,
    onTelemetryChanged: (value) => _record('telemetry:$value'),
    update: update,
  );
}

class _FakeUpdateHarness {
  _FakeUpdateHarness(AppUpdateUiSnapshot initial)
    : notifier = ValueNotifier<AppUpdateUiSnapshot>(initial);

  final ValueNotifier<AppUpdateUiSnapshot> notifier;
  final log = <String>[];

  AppUpdateControls get controls => AppUpdateControls(
    listenable: notifier,
    readState: () => notifier.value,
    onCheckNow: () async => log.add('check'),
    onTriggerUpdate: () async => log.add('trigger'),
    onStartDownload: ({bool useMirror = false}) async =>
        log.add('download:${useMirror ? "mirror" : "default"}'),
    onCancelDownload: () => log.add('cancel'),
    onOpenPermissionSettings: () async {
      log.add('permission');
      return true;
    },
    onOpenExternalUrl: (url) async => log.add('open:$url'),
    onSetAutoPrefetchOnWifi: (enabled) async {
      log.add('prefetch:$enabled');
      notifier.value = AppUpdateUiSnapshot(
        stage: notifier.value.stage,
        update: notifier.value.update,
        asset: notifier.value.asset,
        supportsDirectUpdate: notifier.value.supportsDirectUpdate,
        autoPrefetchOnWifi: enabled,
      );
    },
    loadCurrentVersion: () async => '2.3.0+2300',
  );
}

Future<void> _mountSettings(WidgetTester tester, AppServiceControls controls) =>
    tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Card(child: AppServiceSettings(controls: controls)),
          ),
        ),
      ),
    );

void main() {
  group('设置页应用服务条目', () {
    testWidgets('未同意或硬关闭时开关显示为关闭且不可操作', (tester) async {
      final calls = _Calls();
      for (final view in [
        _view(telemetryAllowed: false),
        _view(consent: AppServiceConsent.unasked),
        _view(consent: AppServiceConsent.reconsentRequired),
      ]) {
        await _mountSettings(tester, calls.controls(view));
        final tile = tester.widget<SwitchListTile>(
          find.byKey(const ValueKey('settings-product-telemetry')),
        );
        expect(tile.value, isFalse, reason: '保存值为开启也不能误报统计正在进行');
        expect(tile.onChanged, isNull);
      }
      expect(calls.log, isEmpty);
      expect(find.textContaining('匿名统计'), findsNothing);
    });

    testWidgets('关闭统计失败时提示重试', (tester) async {
      final calls = _Calls()..failure = StateError('合成保存失败');
      await _mountSettings(tester, calls.controls(_view()));
      await tester.tap(
        find.byKey(const ValueKey('settings-product-telemetry')),
      );
      await tester.pumpAndSettle();
      expect(calls.log, ['telemetry:false']);
      expect(find.text('统计设置未能保存，请重试'), findsOneWidget);
    });

    testWidgets('已同意时直接开启统计', (tester) async {
      final calls = _Calls();
      await _mountSettings(
        tester,
        calls.controls(_view(telemetryEnabled: false)),
      );
      await tester.tap(
        find.byKey(const ValueKey('settings-product-telemetry')),
      );
      await tester.pumpAndSettle();
      expect(calls.log, ['telemetry:true']);
    });

    testWidgets('删除进行中统计开关不能修改', (tester) async {
      final calls = _Calls();
      await _mountSettings(
        tester,
        calls.controls(_view(erase: AppServiceEraseStatus.running)),
      );
      final tile = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('settings-product-telemetry')),
      );
      expect(tile.onChanged, isNull);
      expect(calls.log, isEmpty);
      expect(find.textContaining('匿名统计'), findsNothing);
    });

    testWidgets('直装平台展示并切换 Wi-Fi 下自动准备更新开关', (tester) async {
      final calls = _Calls();
      final harness = _FakeUpdateHarness(
        const AppUpdateUiSnapshot(
          supportsDirectUpdate: true,
          autoPrefetchOnWifi: true,
        ),
      );
      await _mountSettings(
        tester,
        calls.controls(_view(), update: harness.controls),
      );
      final finder = find.byKey(
        const ValueKey('settings-auto-prefetch-update'),
      );
      expect(finder, findsOneWidget);
      await tester.tap(finder);
      await tester.pumpAndSettle();
      expect(harness.log, ['prefetch:false']);
    });
  });

  group('首页更新与公告提示', () {
    final url = Uri.parse('https://example.invalid/update');
    AppUpdateView update({
      AppUpdateStatus status = AppUpdateStatus.updateAvailable,
      bool gate = false,
      bool dismissed = false,
      int? firstSeenAgeHours,
    }) => AppUpdateView(
      status: status,
      latestVersion: '2.4.0+2400',
      minSupportedVersion: gate ? '2.4.0' : null,
      url: url,
      releaseNotes: '合成更新说明',
      gateActive: gate,
      availableDismissed: dismissed,
      firstSeenAgeHours: firstSeenAgeHours,
    );

    Future<List<String>> mountNotices(
      WidgetTester tester,
      AppUpdateView? view, {
      AppUpdateControls? controls,
    }) async {
      final log = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: Scaffold(
            body: AppServiceNoticeList(
              notices: AppServiceNotices(
                update: view,
                updateControls: controls,
                onOpenUrl: (url) async => log.add('open:$url'),
                onDismissAnnouncement: (id) async => log.add('read:$id'),
              ),
            ),
          ),
        ),
      );
      return log;
    }

    testWidgets('新版本提示不提供永久忽略，点击可查看说明并前往更新', (tester) async {
      final log = await mountNotices(tester, update());
      expect(find.text('忽略'), findsNothing);
      await tester.tap(find.text('立即更新'));
      await tester.pumpAndSettle();
      expect(find.text('合成更新说明'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '前往更新'));
      await tester.pumpAndSettle();
      expect(log, ['open:$url']);
    });

    testWidgets('下载中与已就绪状态在首页横幅实时切换', (tester) async {
      final harness = _FakeUpdateHarness(
        AppUpdateUiSnapshot(
          stage: AppUpdateUiStage.downloading,
          update: update(),
          supportsDirectUpdate: true,
          downloadedBytes: 50,
          totalBytes: 100,
        ),
      );
      await mountNotices(tester, update(), controls: harness.controls);
      expect(
        find.byKey(const ValueKey('home-update-downloading')),
        findsOneWidget,
      );
      expect(find.textContaining('50%'), findsOneWidget);

      harness.notifier.value = AppUpdateUiSnapshot(
        stage: AppUpdateUiStage.readyToInstall,
        update: update(),
        supportsDirectUpdate: true,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('home-update-ready')), findsOneWidget);
      await tester.tap(find.text('立即安装'));
      await tester.pumpAndSettle();
      expect(harness.log, ['trigger']);
    });

    test('已是最新或服务未给判断时没有首页提示', () {
      for (final view in [
        update(status: AppUpdateStatus.upToDate),
        update(status: AppUpdateStatus.unknown),
        null,
      ]) {
        final notices = AppServiceNotices(
          update: view,
          onOpenUrl: (_) async {},
          onDismissAnnouncement: (_) async {},
        );
        expect(notices.isEmpty, isTrue, reason: '$view');
      }
    });

    testWidgets('门控生效时只显示更新要求，服务未给判断也保持', (tester) async {
      final log = await mountNotices(
        tester,
        update(status: AppUpdateStatus.unknown, gate: true),
      );
      expect(
        find.byKey(const ValueKey('home-update-required')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('home-update-available')), findsNothing);
      await tester.tap(find.text('立即更新'));
      await tester.pumpAndSettle();
      expect(log, ['open:$url']);
    });

    testWidgets('统一更新弹窗在发现、下载、权限引导与就绪态之间原地切换', (tester) async {
      final harness = _FakeUpdateHarness(
        AppUpdateUiSnapshot(
          stage: AppUpdateUiStage.available,
          update: update(firstSeenAgeHours: 80),
          asset: const AppUpdateAsset(
            version: '2.4.0',
            build: '2400',
            name: 'UBAA-2.4.0-android-arm64-v8a.apk',
            sizeBytes: 46 * 1024 * 1024,
            sha256: 'a',
            hasBhpan: true,
            hasMirror: true,
          ),
          supportsDirectUpdate: true,
          downloadError: '北航云盘暂不可用',
          canFallbackMirror: true,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  uiShowUpdateDialog(context, controls: harness.controls),
              child: const Text('打开弹窗'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开弹窗'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('update-available-dialog')),
        findsOneWidget,
      );
      expect(find.textContaining('当前版本已落后较多'), findsOneWidget);
      await tester.tap(find.text('使用备用服务器下载'));
      await tester.pump();
      expect(harness.log, contains('download:mirror'));

      harness.notifier.value = AppUpdateUiSnapshot(
        stage: AppUpdateUiStage.downloading,
        update: update(),
        supportsDirectUpdate: true,
        activeSource: AppUpdateActiveSource.bhpan,
        downloadedBytes: 10 * 1024 * 1024,
        totalBytes: 20 * 1024 * 1024,
        speedBytesPerSec: 2 * 1024 * 1024,
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('update-downloading-dialog')),
        findsOneWidget,
      );
      expect(find.text('北航云盘'), findsOneWidget);

      harness.notifier.value = AppUpdateUiSnapshot(
        stage: AppUpdateUiStage.awaitingPermission,
        update: update(),
        supportsDirectUpdate: true,
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('update-permission-dialog')),
        findsOneWidget,
      );
      await tester.tap(find.text('前往设置'));
      await tester.pump();
      expect(harness.log, contains('permission'));

      harness.notifier.value = AppUpdateUiSnapshot(
        stage: AppUpdateUiStage.readyToInstall,
        update: update(),
        supportsDirectUpdate: true,
        installNotice: '已打开系统安装程序，请按系统提示完成更新。',
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('update-ready-dialog')), findsOneWidget);
      expect(find.text('已打开系统安装程序，请按系统提示完成更新。'), findsOneWidget);
      await tester.tap(find.text('浏览器手动下载'));
      await tester.pump();
      expect(harness.log, contains('open:$url'));
    });

    testWidgets('关于页展示检查更新状态并触发手动查更', (tester) async {
      final harness = _FakeUpdateHarness(
        const AppUpdateUiSnapshot(stage: AppUpdateUiStage.upToDate),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: Scaffold(
            body: AboutView(
              loadVersion: () async => '2.3.0+2300',
              updateControls: harness.controls,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('about-check-update')), findsOneWidget);
      expect(find.text('已是最新版本'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('about-check-update')));
      await tester.pumpAndSettle();
      expect(harness.log, ['check']);
    });

    testWidgets('更新弹窗在携带 issueId 的下载/安装错误框中提供内联错误详情入口', (tester) async {
      final harness = _FakeUpdateHarness(
        AppUpdateUiSnapshot(
          stage: AppUpdateUiStage.available,
          update: update(),
          supportsDirectUpdate: true,
          downloadError: '北航云盘下载失败',
          issueId: 'UBAA-update-1',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: UiDiagnosticsScope(
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    uiShowUpdateDialog(context, controls: harness.controls),
                child: const Text('打开更新弹窗'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开更新弹窗'));
      await tester.pumpAndSettle();

      expect(find.text('错误详情'), findsOneWidget);
      await tester.tap(find.text('错误详情'));
      await tester.pumpAndSettle();
      expect(find.text('错误编号：UBAA-update-1'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      harness.notifier.value = AppUpdateUiSnapshot(
        stage: AppUpdateUiStage.installFailed,
        update: update(),
        supportsDirectUpdate: true,
        installError: '安装包校验失败',
        issueId: 'UBAA-update-2',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('update-install-failed-dialog')),
        findsOneWidget,
      );
      expect(find.text('错误详情'), findsOneWidget);
      await tester.tap(find.text('错误详情'));
      await tester.pumpAndSettle();
      expect(find.text('错误编号：UBAA-update-2'), findsOneWidget);
    });
  });
}
