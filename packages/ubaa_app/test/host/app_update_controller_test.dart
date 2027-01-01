import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/app_service_host.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/src/bridge/app_service.dart' show consumeUpdateEvent;
import 'package:ubaa_app/src/host/coordinators/telemetry_recorder.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart' as bridge;

const _asset = AppUpdateAsset(
  version: '2.10.0',
  build: '45',
  name: 'update.apk',
  sizeBytes: 100,
  sha256: 'abc',
  hasBhpan: true,
  hasMirror: true,
);
const _ready = AppUpdateDownloadEvent(
  kind: AppUpdateDownloadEventKind.ready,
  filePath: '/updates/update.apk',
);
AppServiceView _view({
  AppUpdateStatus status = AppUpdateStatus.updateAvailable,
  String version = '2.10.0+45',
  int? age,
}) => AppServiceView(
  available: true,
  telemetryAllowed: false,
  consent: AppServiceConsent.agreed,
  policyVersion: 1,
  agreedPolicyVersion: 1,
  telemetryEnabled: false,
  canErase: false,
  erase: AppServiceEraseStatus.idle,
  update: AppUpdateView(
    status: status,
    latestVersion: version,
    gateActive: false,
    availableDismissed: false,
    firstSeenAgeHours: age,
    url: Uri.parse('https://apps.apple.com/cn/app/app-name/id12345?mt=8'),
  ),
);

class _Handle extends Fake implements bridge.BridgeUpdateDownloadEvent {
  _Handle({this.fail = false});
  final bool fail;
  int releases = 0;
  @override
  void dispose() {
    releases++;
  }

  @override
  bridge.BridgeUpdateDownloadEventKind get kind =>
      bridge.BridgeUpdateDownloadEventKind.ready;
  @override
  String get filePath => fail ? throw StateError('读取失败') : '/updates/app.apk';
  @override
  bridge.UpdateActiveSource? get source => null;
  @override
  int? get downloadedBytes => null;
  @override
  int? get totalBytes => null;
  @override
  int? get speedBytesPerSec => null;
  @override
  String? get code => null;
  @override
  String? get message => null;
  @override
  bool get canFallbackMirror => false;
}

class _Backend implements AppUpdateBackend {
  AppServiceView? view = _view();
  final sources = <AppUpdateDownloadSource>[];
  final streams = <StreamController<AppUpdateDownloadEvent>>[];
  int cancellations = 0;
  int fetches = 0;
  Object? fetchError;
  List<String>? requestedAbis;
  Completer<AppUpdateAsset?>? pending;
  @override
  Future<AppServiceView> checkAppUpdateNow() async =>
      view ?? (throw Exception());
  @override
  Future<AppUpdateAsset?> fetchAppUpdateAsset(List<String> abis) async {
    fetches++;
    requestedAbis = abis;
    if (fetchError case final error?) throw error;
    if (pending != null) return pending!.future;
    return _asset;
  }

  @override
  Stream<AppUpdateDownloadEvent> startAppUpdateDownload({
    required String targetDir,
    required List<String> abis,
    required AppUpdateDownloadSource source,
  }) {
    sources.add(source);
    final stream = StreamController<AppUpdateDownloadEvent>(sync: true);
    streams.add(stream);
    return stream.stream;
  }

  @override
  void cancelAppUpdateDownload() {
    cancellations++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('cn.edu.buaa.ubaa/app-update');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _Backend backend;
  late LocalDiagnostics diagnostics;
  late MemoryPreferenceValues preferences;
  late Map<String, Object> environment;
  late Directory directory;
  late List<MethodCall> calls;
  late List<Uri> opened;
  late bool card;
  late String installStatus;
  AppUpdateController create({
    String os = 'android',
    String distribution = 'github',
  }) {
    final controller = AppUpdateController(
      diagnostics: diagnostics,
      backend: backend,
      preferences: preferences,
      platform: NativeAppUpdatePlatform(operatingSystem: os),
      channel: distribution,
      currentVersion: '2.9.0+42',
      openExternal: (url) async {
        opened.add(url);
        return true;
      },
    );
    addTearDown(controller.dispose);
    return controller;
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('app-update-');
    diagnostics = LocalDiagnostics();
    backend = _Backend();
    preferences = MemoryPreferenceValues();
    calls = [];
    opened = [];
    card = true;
    installStatus = 'opened_external';
    environment = {
      'supportedAbis': ['arm64-v8a'],
      'cacheDir': directory.path,
      'availableBytes': 250,
      'unmeteredNetwork': true,
      'batteryLow': false,
      'canRequestPackageInstalls': true,
      'currentVersionCode': 42,
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'environment' => environment,
        'openStoreCard' => card,
        'installApk' => {'status': installStatus},
        'openUnknownAppSourcesSettings' ||
        'checkStoreUpdate' ||
        'showStoreUpdateDialog' => true,
        _ => throw MissingPluginException(),
      };
    });
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    for (final stream in backend.streams) {
      await stream.close();
    }
    await directory.delete(recursive: true);
  });
  test('手动检查区分有更新、最新、未知和请求失败', () async {
    final c = create();
    await c.setAutoPrefetchOnWifi(false);
    final check = c.checkNow();
    expect(c.stage, AppUpdateStage.checking);
    await check;
    expect(c.stage, AppUpdateStage.available);
    expect(c.hasAttentionBadge, isTrue);
    backend.view = _view(status: AppUpdateStatus.upToDate);
    await c.checkNow();
    expect(c.stage, AppUpdateStage.upToDate);
    expect(c.hasAttentionBadge, isFalse);
    for (final view in [_view(status: AppUpdateStatus.unknown), null]) {
      backend.view = view;
      await c.checkNow();
      expect(c.stage, AppUpdateStage.checkFailed);
      expect(c.checkError, isNotEmpty);
      expect(diagnostics.issue(c.issueId!)?.event["stage"], "check");
    }
  });
  test('后台仅走云盘，校验后等待安装，重复同步不丢失文件', () async {
    final c = create();
    await c.syncView(_view());
    expect(backend.requestedAbis, ['arm64-v8a']);
    expect(backend.sources, [AppUpdateDownloadSource.bhpanOnly]);
    expect(c.isBackgroundPrefetch, isTrue);
    final stream = backend.streams.single;
    stream.add(
      const AppUpdateDownloadEvent(
        kind: AppUpdateDownloadEventKind.downloading,
        source: AppUpdateActiveSource.bhpan,
        downloadedBytes: 30,
        totalBytes: 100,
        speedBytesPerSec: 10,
      ),
    );
    expect(
      (c.downloadedBytes, c.totalBytes, c.speedBytesPerSec, c.activeSource),
      (30, 100, 10, AppUpdateActiveSource.bhpan),
    );
    stream.add(
      const AppUpdateDownloadEvent(kind: AppUpdateDownloadEventKind.verifying),
    );
    expect(c.stage, AppUpdateStage.verifying);
    stream.add(_ready);
    await c.syncView(_view(age: 73));
    expect(c.stage, AppUpdateStage.readyToInstall);
    expect(c.readyFilePath, _ready.filePath);
    expect(c.isBackgroundPrefetch, isFalse);
    expect(backend.sources, hasLength(1));
    expect(calls.where((call) => call.method == 'installApk'), isEmpty);
  });
  for (final entry in {
    'batteryLow': true,
    'unmeteredNetwork': false,
    'availableBytes': 249,
  }.entries) {
    test('${entry.key} 不满足条件时仍取得安装包信息', () async {
      environment[entry.key] = entry.value;
      final c = create();
      await c.syncView(_view());
      expect(c.asset?.sizeBytes, 100);
      expect(backend.sources, isEmpty);
    });
  }
  test('开关跨实例保留，读取偏好前不触发预下载', () async {
    await create().setAutoPrefetchOnWifi(false);
    expect(
      await preferences.read('flutter.ubaa.update_auto_prefetch_wifi'),
      'false',
    );
    final c = create();
    await c.syncView(_view());
    expect(c.autoPrefetchOnWifi, isFalse);
    expect(backend.sources, isEmpty);
  });
  test('切换计费网络取消预下载并保留断点，主动下载不受影响', () async {
    final part = await File('${directory.path}/cached.bhpan.part').create();
    final c = create();
    await c.syncView(_view());
    environment['unmeteredNetwork'] = false;
    await c.onNetworkChanged();
    expect(c.stage, AppUpdateStage.available);
    expect(await part.exists(), isTrue);
    await c.triggerUpdateAction();
    await c.onNetworkChanged();
    expect(backend.cancellations, 1);
    expect(c.stage, AppUpdateStage.downloading);
    backend.streams.first.add(_ready);
    expect(c.readyFilePath, isNull);
    c.cancelDownload();
    expect(backend.cancellations, 2);
  });
  test('后台失败静默，主动失败后可单独切换备用源', () async {
    final c = create();
    await c.syncView(_view());
    const failure = AppUpdateDownloadEvent(
      kind: AppUpdateDownloadEventKind.failed,
      message: '下载失败',
      canFallbackMirror: true,
    );
    backend.streams.single.add(failure);
    expect(c.stage, AppUpdateStage.available);
    expect(c.downloadError, isNull);
    await c.startDownload();
    backend.streams.last.add(failure);
    expect(c.downloadError, '下载失败');
    expect(diagnostics.issue(c.issueId!)?.event['stage'], 'download');
    expect(diagnostics.exportText(), isNot(contains('下载失败')));
    expect(c.canFallbackMirror, isTrue);
    await c.startDownload(useMirror: true);
    expect(backend.sources, [
      AppUpdateDownloadSource.bhpanOnly,
      AppUpdateDownloadSource.bhpanWithMirrorFallback,
      AppUpdateDownloadSource.mirrorOnly,
    ]);
    backend.streams.last.add(_ready);
    expect(c.stage, AppUpdateStage.readyToInstall);
  });
  test('清单与校验失败分阶段记录，取消不增加记录', () async {
    final c = create();
    await c.setAutoPrefetchOnWifi(false);
    backend.pending = Completer<AppUpdateAsset?>()..complete(null);
    await c.checkNow();
    expect(diagnostics.issue(c.issueId!)?.event['stage'], 'manifest');
    backend.pending = null;
    await c.startDownload();
    c.cancelDownload();
    expect(c.issueId, isNull);
    expect(diagnostics.records, hasLength(1));
    await c.startDownload();
    backend.streams.last.add(
      const AppUpdateDownloadEvent(kind: AppUpdateDownloadEventKind.verifying),
    );
    backend.streams.last.add(
      const AppUpdateDownloadEvent(
        kind: AppUpdateDownloadEventKind.failed,
        message: 'PRIVATE',
      ),
    );
    expect(diagnostics.issue(c.issueId!)?.event['stage'], 'verify');
    expect(diagnostics.exportText(), isNot(contains('PRIVATE')));
  });

  test('清单失败保留 BridgeError 语义并按手动/后台区分 background 标记', () async {
    final c = create();
    await c.setAutoPrefetchOnWifi(false);
    backend.fetchError = const bridge.BridgeError(
      code: bridge.BridgeErrorCode.networkError,
      kind: bridge.ErrorKind.network,
      retryable: true,
      message: 'PRIVATE',
    );
    await c.syncView(_view());
    final bgEvent = diagnostics.issue(c.issueId!)!.event;
    expect(bgEvent['stage'], 'manifest');
    expect(bgEvent['code'], 'network_error');
    expect(bgEvent['background'], isTrue);

    await c.checkNow();
    final manualEvent = diagnostics.issue(c.issueId!)!.event;
    expect(manualEvent['stage'], 'manifest');
    expect(manualEvent['code'], 'network_error');
    expect(manualEvent['background'], isNot(true));
  });

  test('安装权限恢复后只续装一次', () async {
    final c = create();
    await c.syncView(_view());
    backend.streams.single.add(_ready);
    environment['canRequestPackageInstalls'] = false;
    installStatus = 'permission_required';
    await c.triggerUpdateAction();
    expect(c.stage, AppUpdateStage.awaitingPermission);
    expect(await c.openInstallPermissionSettings(), isTrue);
    await c.onAppResumed();
    expect(c.stage, AppUpdateStage.awaitingPermission);
    environment['canRequestPackageInstalls'] = true;
    installStatus = 'opened_external';
    await c.onAppResumed();
    await c.onAppResumed();
    expect(c.installOutcome, AppInstallOutcome.openedExternal);
    expect(c.stage, AppUpdateStage.readyToInstall);
    expect(c.installNotice, '已打开系统安装程序，请按系统提示完成更新。');
    final installs = calls.where((call) => call.method == 'installApk');
    expect(installs, hasLength(2));
    expect(installs.last.arguments, {
      'path': _ready.filePath,
      'expectedVersionCode': 45,
    });
    expect(backend.sources, hasLength(1));
  });
  test('新的视图淘汰仍在查询的安装包', () async {
    backend.pending = Completer();
    final c = create();
    await c.initialized;
    final old = c.syncView(_view());
    await Future<void>.delayed(Duration.zero);
    expect(backend.fetches, 1);
    await c.syncView(_view(status: AppUpdateStatus.upToDate));
    backend.pending!.complete(_asset);
    await old;
    expect(c.asset, isNull);
    expect(backend.sources, isEmpty);
  });
  for (final pair in [('ios', 'app_store'), ('ohos', 'app_gallery')]) {
    test('${pair.$1} 商店卡片优先，失败降级到外链', () async {
      final c = create(os: pair.$1, distribution: pair.$2);
      await c.syncView(_view());
      await c.triggerUpdateAction();
      expect(calls.last.method, 'openStoreCard');
      if (pair.$1 == 'ios') {
        expect(calls.last.arguments, {'appStoreId': '12345'});
      }
      expect(opened, isEmpty);
      card = false;
      await c.triggerUpdateAction();
      expect(opened, [_view().update!.url]);
      expect(backend.fetches, 0);
    });
  }
  test('商店通道限制平台和 App Store 域名', () async {
    final ios = NativeAppUpdatePlatform(operatingSystem: 'ios');
    expect(
      await ios.openStoreCard(
        Uri.parse('https://example.org/apps.apple.com/id123'),
      ),
      isFalse,
    );
    expect(calls, isEmpty);
    final ohos = NativeAppUpdatePlatform(operatingSystem: 'ohos');
    expect(await ohos.checkStoreUpdate(), isTrue);
    expect(await ohos.showStoreUpdateDialog(), isTrue);
    expect(calls.map((c) => c.method), [
      'checkStoreUpdate',
      'showStoreUpdateDialog',
    ]);
  });
  test('首次发现满三天后缩短提醒间隔', () async {
    final c = create();
    await c.initialized;
    for (final age in [null, 71, 72, 73]) {
      expect(
        c.reminderCooldown(_view(age: age).update!),
        Duration(hours: (age ?? 0) >= 72 ? 12 : 24),
      );
    }
  });
  test('启动按数值版本和构建号清理缓存，只删超过七天的断点', () async {
    final files = <String, bool>{
      'UBAA-2.8.9-99-012345abcdef.tar.gz': false,
      'UBAA-2.9.0-42-012345abcdef.apk': false,
      'UBAA-2.9.0-43-012345abcdef.exe': true,
      'UBAA-2.10.0-1-012345abcdef.dmg': true,
      'old.bhpan.part': false,
      'recent.part': true,
      'notes.txt': true,
    };
    for (final name in files.keys) {
      final file = await File('${directory.path}/$name').create();
      if (name.startsWith('old')) {
        await file.setLastModified(
          DateTime.now().subtract(const Duration(days: 8)),
        );
      }
    }
    await create().initialized;
    for (final entry in files.entries) {
      expect(
        await File('${directory.path}/${entry.key}').exists(),
        entry.value,
        reason: entry.key,
      );
    }
  });

  test('下载事件投影成功和读取异常都立即释放句柄', () {
    final handle = _Handle();
    final event = consumeUpdateEvent(handle);
    expect(handle.releases, 1);
    expect(event.filePath, '/updates/app.apk');
    final broken = _Handle(fail: true);
    expect(() => consumeUpdateEvent(broken), throwsStateError);
    expect(broken.releases, 1);
  });

  test('断流结束预下载，关闭开关阻止后续网络事件重启', () async {
    final c = create();
    await c.syncView(_view(status: AppUpdateStatus.updateRequired));
    expect(c.hasAttentionBadge, isTrue);
    await backend.streams.single.close();
    expect(c.stage, AppUpdateStage.available);
    expect(c.downloadError, isNull);
    await c.onNetworkChanged();
    expect(c.isBackgroundPrefetch, isTrue);
    await c.setAutoPrefetchOnWifi(false);
    await c.onNetworkChanged();
    expect(backend.cancellations, 1);
    expect(c.stage, AppUpdateStage.available);
  });

  test('拉起系统安装器保留就绪状态，失败保留文件，安装包失效则重新下载', () async {
    final c = create();
    await c.syncView(_view());
    backend.streams.single.add(_ready);
    installStatus = 'opened_external';
    await c.triggerUpdateAction();
    expect(c.stage, AppUpdateStage.readyToInstall);
    expect(c.installOutcome, AppInstallOutcome.openedExternal);
    expect(c.installNotice, '已打开系统安装程序，请按系统提示完成更新。');
    expect(c.readyFilePath, _ready.filePath);
    installStatus = 'failed';
    await c.triggerUpdateAction();
    expect(c.installOutcome, AppInstallOutcome.failed);
    expect(c.installError, isNotEmpty);
    expect(c.readyFilePath, _ready.filePath);
    installStatus = 'invalid_package';
    await c.triggerUpdateAction();
    expect(c.stage, AppUpdateStage.installFailed);
    expect(c.readyFilePath, isNull);
    await c.triggerUpdateAction();
    expect(c.installError, isNull);
    expect(c.stage, AppUpdateStage.downloading);
    expect(backend.sources, hasLength(2));
  });

  test('主动取消下载后网络变化不会擅自恢复', () async {
    final c = create();
    await c.syncView(_view());
    c.cancelDownload();
    await c.startDownload();
    c.cancelDownload();
    await c.onNetworkChanged();
    expect(c.stage, AppUpdateStage.available);
    expect(backend.sources, hasLength(2));
  });

  for (final os in ['windows', 'macos', 'linux']) {
    test('$os 使用私有目录，按平台打开已校验的文件或目录', () async {
      final commands = <String>[];
      final platform = NativeAppUpdatePlatform(
        operatingSystem: os,
        supportDirectory: () async => directory,
        launchDetached: (command, args) async {
          commands.addAll([command, ...args]);
        },
      );
      final env = await platform.environment();
      expect(
        env.supportedAbis.single,
        os == 'windows' ? 'x64' : isIn(['arm64', 'x86_64']),
      );
      expect(env.unmeteredNetwork, isTrue);
      expect(env.batteryLow, isFalse);
      expect(env.cacheDir, endsWith('UBAA${Platform.pathSeparator}updates'));
      final file = File('${env.cacheDir}/update file');
      expect(
        (await platform.installPackage(file.path, 45)).outcome,
        AppInstallOutcome.invalidPackage,
      );
      expect(commands, isEmpty);
      await file.create();
      final c = AppUpdateController(
        backend: backend,
        preferences: preferences,
        channel: 'github',
        platform: platform,
        currentVersion: '2.9.0+42',
      );
      addTearDown(c.dispose);
      await c.syncView(_view());
      expect(backend.requestedAbis, env.supportedAbis);
      backend.streams.single.add(
        AppUpdateDownloadEvent(
          kind: AppUpdateDownloadEventKind.ready,
          filePath: file.path,
        ),
      );
      await c.triggerUpdateAction();
      expect(commands, switch (os) {
        'windows' => [file.path],
        'macos' => ['open', file.path],
        _ => ['xdg-open', file.parent.path],
      });
      expect(
        c.installOutcome,
        os == 'windows'
            ? AppInstallOutcome.launchedAndExit
            : AppInstallOutcome.openedExternal,
      );
    });
  }

  test('checkNow、下载与安装拉起上报成败对称，外部安装器不计入 write_completed(success)', () async {
    final sink = MockTelemetryClient();
    final recorder = HostTelemetryRecorder(diagnostics)..connect(sink);
    final controller = AppUpdateController(
      diagnostics: diagnostics,
      telemetry: recorder,
      backend: backend,
      preferences: preferences,
      platform: NativeAppUpdatePlatform(operatingSystem: 'android'),
      channel: 'github',
      currentVersion: '2.9.0+42',
    );
    addTearDown(controller.dispose);
    await controller.setAutoPrefetchOnWifi(false);

    // 1. checkNow 成功（upToDate）
    backend.view = _view(status: AppUpdateStatus.upToDate);
    await controller.checkNow();
    expect(sink.records.map((r) => (r.name, r.properties['result'])), [
      ('feature_loaded', 'success'),
      ('feature_load', null),
    ]);
    sink.reset();

    // 2. checkNow 成功（发现新版本且拿到清单）
    backend.view = _view();
    await controller.checkNow();
    expect(sink.records.map((r) => (r.name, r.properties['result'])), [
      ('feature_loaded', 'success'),
      ('feature_load', null),
    ]);
    sink.reset();

    // 3. checkNow 失败
    backend.view = null;
    await controller.checkNow();
    expect(sink.records.map((r) => (r.name, r.properties['result'])), [
      ('feature_loaded', 'failure'),
      ('feature_failed', null),
    ]);
    sink.reset();

    // 4. 下载校验就绪
    backend.view = _view();
    await controller.checkNow();
    sink.reset();
    await controller.startDownload();
    backend.streams.last.add(_ready);
    expect(sink.records.map((r) => (r.name, r.properties['result'])), [
      ('feature_loaded', 'success'),
      ('feature_load', null),
    ]);
    sink.reset();

    // 5. 拉起外部安装器不计入 write_completed(success)
    installStatus = 'opened_external';
    await controller.installReadyPackage();
    expect(sink.records, isEmpty);

    // 6. 安装启动失败计入 write_completed(failure) + write_failed
    installStatus = 'failed';
    await controller.installReadyPackage();
    expect(sink.records.map((r) => (r.name, r.properties['result'])), [
      ('write_completed', 'failure'),
      ('write_failed', null),
    ]);
  });
}
