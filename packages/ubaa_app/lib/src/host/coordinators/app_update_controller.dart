import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';

import '../../contracts/app_service.dart';
import '../../controller/error_mapper.dart';
import 'telemetry_recorder.dart';

enum AppUpdateStage {
  idle,
  checking,
  upToDate,
  checkFailed,
  available,
  downloading,
  verifying,
  readyToInstall,
  awaitingPermission,
  installing,
  installFailed,
}

final class AppUpdateController extends ChangeNotifier {
  AppUpdateController({
    required AppUpdateBackend backend,
    this.diagnostics,
    this.telemetry,
    required PreferenceValues preferences,
    AppUpdatePlatform? platform,
    String? currentVersion,
    String channel = const String.fromEnvironment('UBAA_DISTRIBUTION_CHANNEL'),
    Future<bool> Function(Uri) openExternal = openExternalUrl,
  }) : _backend = backend,
       _preferences = preferences,
       _platform = platform ?? NativeAppUpdatePlatform(),
       _openExternal = openExternal,
       _channel = channel {
    initialized = _initialize(currentVersion);
  }

  static const _wifiKey = 'flutter.ubaa.update_auto_prefetch_wifi';
  final AppUpdateBackend _backend;
  final LocalDiagnostics? diagnostics;
  final HostTelemetryRecorder? telemetry;
  String? _issueId;
  String? get issueId => _issueId;
  final _watch = Stopwatch();

  void _startOperation() {
    _issueId = null;
    _watch
      ..reset()
      ..start();
  }

  void _recordFailure(DiagnosticStage step, {Object? cause, bool? background}) {
    final elapsed = _watch.elapsed;
    final error = cause == null
        ? const UiErrorMapper().fromCore(
            CoreErrorPayload(code: UbaaErrorCode.upstreamUnavailable),
          )
        : UbaaErrorMapper.fromObject(cause);
    final issue = diagnostics?.record(
      operation: DiagnosticOperation.appUpdate,
      stage: step,
      latency: elapsed,
      background: background ?? _background,
      cause: cause,
      error: error,
    );
    telemetry?.read('app_update', elapsed, error: issue ?? error, cause: cause);
    _issueId = issue?.issueId;
  }

  final PreferenceValues _preferences;
  final AppUpdatePlatform _platform;
  final Future<bool> Function(Uri) _openExternal;
  final String _channel;
  late final Future<void> initialized;
  bool _disposed = false;
  // 切换版本、取消或结束操作后，忽略旧请求和旧下载流的回调。
  int _epoch = 0;
  bool _userCancelled = false;
  StreamSubscription<AppUpdateDownloadEvent>? _subscription;

  bool _auto = true;
  bool get autoPrefetchOnWifi => _auto;
  AppUpdateStage _stage = AppUpdateStage.idle;
  AppUpdateStage get stage => _stage;
  AppUpdateView? _update;
  AppUpdateView? get update => _update;
  AppUpdateAsset? _asset;
  AppUpdateAsset? get asset => _asset;
  int _downloaded = 0;
  int get downloadedBytes => _downloaded;
  int _total = 0;
  int get totalBytes => _total;
  int _speed = 0;
  int get speedBytesPerSec => _speed;
  AppUpdateActiveSource? _source;
  AppUpdateActiveSource? get activeSource => _source;
  bool _background = false;
  bool get isBackgroundPrefetch => _background;
  String? _ready;
  String? get readyFilePath => _ready;
  bool _fallback = false;
  bool get canFallbackMirror => _fallback;
  String? _downloadError;
  String? get downloadError => _downloadError;
  String? _checkError;
  String? get checkError => _checkError;
  String? _installError;
  String? get installError => _installError;
  AppInstallOutcome? _outcome;
  AppInstallOutcome? get installOutcome => _outcome;
  String? get installNotice => switch (_outcome) {
    AppInstallOutcome.launchedAndExit => '安装程序已启动，请退出 UBAA 以继续安装。',
    AppInstallOutcome.openedExternal => switch (_platform.operatingSystem) {
      'android' => '已打开系统安装程序，请按系统提示完成更新。',
      'macos' => '请在打开的磁盘映像中安装 UBAA。',
      _ => '请在打开的目录中解压更新包。',
    },
    _ => null,
  };

  bool get _direct =>
      (_channel == 'github' || _channel.isEmpty) &&
      const {
        'android',
        'windows',
        'macos',
        'linux',
      }.contains(_platform.operatingSystem);
  bool get supportsDirectUpdate => _direct;
  bool get isHarmonyStore => !_direct && _platform.operatingSystem == 'ohos';
  bool get _available =>
      _update?.status == AppUpdateStatus.updateAvailable ||
      _update?.status == AppUpdateStatus.updateRequired;
  bool get _downloading =>
      stage == AppUpdateStage.downloading || stage == AppUpdateStage.verifying;
  bool get isDownloading => _downloading;
  bool get isReadyToInstall => stage == AppUpdateStage.readyToInstall;
  bool get hasAttentionBadge =>
      _available || stage == AppUpdateStage.readyToInstall;

  Future<bool> showStoreUpdateDialog() => _platform.showStoreUpdateDialog();

  Duration reminderCooldown(AppUpdateView update) =>
      Duration(hours: (update.firstSeenAgeHours ?? 0) >= 72 ? 12 : 24);

  void _setStage(AppUpdateStage next) {
    _stage = next;
    notifyListeners();
  }

  Future<void> _initialize(String? currentVersion) async {
    try {
      _auto = await _preferences.read(_wifiKey) != 'false';
    } on Object {
      // 无法确定用户偏好时，保留主动下载能力。
      _auto = false;
    }
    if (_disposed) return;
    notifyListeners();
    if (!_direct) return;
    try {
      final version = currentVersion ?? await SystemAppInformation().version();
      final env = await _platform.environment();
      await _platform.cleanupStalePackages(env.cacheDir, version ?? '');
    } on Object {
      // 缓存清理失败不阻止本次检查。
    }
  }

  Future<void> setAutoPrefetchOnWifi(bool enabled) async {
    await initialized;
    if (_disposed) return;
    await _preferences.write(_wifiKey, enabled.toString());
    if (_disposed) return;
    _auto = enabled;
    if (enabled) _userCancelled = false;
    if (!enabled && _background) {
      cancelDownload();
    } else {
      notifyListeners();
      if (enabled) await _prefetch();
    }
  }

  Future<void> syncView(AppServiceView view) => _apply(view, manual: false);

  Future<void> _apply(AppServiceView view, {required bool manual}) async {
    if (_disposed) return;
    final next = view.update;
    final same = _available && next?.latestVersion == _update?.latestVersion;
    _update = next;
    _checkError = null;
    if (same && _available) {
      if (!manual && stage != AppUpdateStage.checkFailed) {
        notifyListeners();
        return;
      }
      if (_ready != null) {
        _setStage(AppUpdateStage.readyToInstall);
        return;
      }
    }
    _stopStream();
    if (!manual) _startOperation();
    _userCancelled = false;
    final epoch = _epoch;
    _resetProgress();
    _ready = null;
    _asset = null;
    if (!_available) {
      if (next?.status == AppUpdateStatus.upToDate) {
        if (manual) {
          telemetry?.read('app_update', _watch.elapsed, data: true);
        }
        _setStage(AppUpdateStage.upToDate);
      } else if (manual) {
        _checkFailed();
      } else {
        _setStage(AppUpdateStage.idle);
      }
      return;
    }
    _setStage(AppUpdateStage.available);
    if (!_direct) {
      if (manual) {
        telemetry?.read('app_update', _watch.elapsed, data: true);
      }
      return;
    }
    await initialized;
    if (epoch != _epoch) return;
    try {
      final env = await _platform.environment();
      if (epoch != _epoch) return;
      final asset = await _backend.fetchAppUpdateAsset(env.supportedAbis);
      if (epoch != _epoch) return;
      _asset = asset;
      if (asset == null) {
        _recordFailure(DiagnosticStage.manifest, background: !manual);
      } else if (manual) {
        telemetry?.read('app_update', _watch.elapsed, data: true);
      }
      _total = asset?.sizeBytes ?? 0;
      notifyListeners();
      if (!manual) await _prefetch();
    } on Object catch (error) {
      if (epoch == _epoch) {
        _recordFailure(
          DiagnosticStage.manifest,
          cause: error,
          background: !manual,
        );
        notifyListeners();
      }
    }
  }

  Future<AppServiceView?> checkNow() async {
    if (_disposed ||
        _downloading ||
        stage == AppUpdateStage.checking ||
        stage == AppUpdateStage.installing) {
      return null;
    }
    final epoch = ++_epoch;
    _checkError = null;
    _startOperation();
    _setStage(AppUpdateStage.checking);
    try {
      final view = await _backend.checkAppUpdateNow();
      if (epoch != _epoch) return null;
      await _apply(view, manual: true);
      return view;
    } on Object catch (error) {
      if (epoch == _epoch) _checkFailed(error);
      return null;
    }
  }

  void _checkFailed([Object? error]) {
    _recordFailure(DiagnosticStage.check, cause: error);
    _checkError = '检查更新失败，请稍后重试';
    _setStage(AppUpdateStage.checkFailed);
  }

  Future<void> _prefetch() async {
    final asset = _asset;
    if (!_direct ||
        !_auto ||
        _userCancelled ||
        asset == null ||
        !asset.hasBhpan ||
        stage != AppUpdateStage.available ||
        _disposed) {
      return;
    }
    final epoch = _epoch;
    try {
      final env = await _platform.environment();
      if (epoch != _epoch ||
          !_auto ||
          !env.unmeteredNetwork ||
          env.batteryLow ||
          (env.availableBytes != null &&
              env.availableBytes! < asset.sizeBytes * 2.5)) {
        return;
      }
      _begin(env, AppUpdateDownloadSource.bhpanOnly);
    } on Object {
      // 无法确认网络或电量时不预下载。
    }
  }

  Future<void> onNetworkChanged() async {
    if (_disposed || !_direct) return;
    if (!_background) {
      if (_downloadError == null) await _prefetch();
      return;
    }
    final epoch = _epoch;
    bool unmetered;
    try {
      unmetered = (await _platform.environment()).unmeteredNetwork;
    } on Object {
      unmetered = false;
    }
    if (epoch == _epoch && _background && !unmetered) {
      _stopStream();
      _setStage(AppUpdateStage.available);
    }
  }

  Future<void> startDownload({bool useMirror = false}) async {
    if (_disposed ||
        !_available ||
        !_direct ||
        _ready != null ||
        _downloading ||
        stage == AppUpdateStage.checking) {
      return;
    }
    final epoch = ++_epoch;
    _resetProgress();
    _startOperation();
    _setStage(AppUpdateStage.downloading);
    await initialized;
    if (epoch != _epoch) return;
    try {
      final env = await _platform.environment();
      if (epoch != _epoch) return;
      final asset =
          _asset ?? await _backend.fetchAppUpdateAsset(env.supportedAbis);
      if (epoch != _epoch) return;
      if (asset == null) {
        _failed('没有适用于当前设备的安装包', step: DiagnosticStage.manifest);
        return;
      }
      _asset = asset;
      _begin(
        env,
        useMirror
            ? AppUpdateDownloadSource.mirrorOnly
            : AppUpdateDownloadSource.bhpanWithMirrorFallback,
      );
    } on Object catch (error) {
      if (epoch == _epoch) {
        _failed('无法获取安装包信息', step: DiagnosticStage.manifest, cause: error);
      }
    }
  }

  void _begin(AppUpdateEnvironment env, AppUpdateDownloadSource source) {
    final epoch = ++_epoch;
    _resetProgress();
    _total = _asset!.sizeBytes;
    _startOperation();
    _background = source == AppUpdateDownloadSource.bhpanOnly;
    _setStage(AppUpdateStage.downloading);
    if (epoch != _epoch) return;
    try {
      _subscription = _backend
          .startAppUpdateDownload(
            targetDir: env.cacheDir,
            abis: env.supportedAbis,
            source: source,
          )
          .listen(
            (event) {
              if (epoch == _epoch) _event(event);
            },
            onError: (Object error) {
              if (epoch == _epoch) _failed('下载失败，请重试', cause: error);
            },
            onDone: () {
              if (epoch == _epoch) _failed('下载中断，请重试');
            },
          );
    } on Object catch (error) {
      _failed('无法开始下载', cause: error);
    }
  }

  void _event(AppUpdateDownloadEvent event) {
    switch (event.kind) {
      case AppUpdateDownloadEventKind.resolving:
      case AppUpdateDownloadEventKind.downloading:
        _source = event.source;
        _downloaded = event.downloadedBytes ?? 0;
        _total = event.totalBytes ?? _asset!.sizeBytes;
        _speed = event.speedBytesPerSec ?? 0;
        _setStage(AppUpdateStage.downloading);
      case AppUpdateDownloadEventKind.verifying:
        _speed = 0;
        _setStage(AppUpdateStage.verifying);
      case AppUpdateDownloadEventKind.ready:
        if (event.filePath?.isNotEmpty != true) {
          _failed('未找到已校验的安装包', step: DiagnosticStage.verify);
          return;
        }
        telemetry?.read('app_update', _watch.elapsed, data: true);
        _finishStream();
        _ready = event.filePath;
        _downloaded = _total;
        _setStage(AppUpdateStage.readyToInstall);
      case AppUpdateDownloadEventKind.cancelled:
        _finishStream();
        _setStage(AppUpdateStage.available);
      case AppUpdateDownloadEventKind.failed:
        _failed(event.message ?? '下载失败，请重试', fallback: event.canFallbackMirror);
    }
  }

  void _resetProgress() {
    _source = null;
    _speed = _downloaded = _total = 0;
    _installError = null;
    _outcome = null;
    _downloadError = null;
    _fallback = false;
  }

  void _failed(
    String message, {
    bool fallback = false,
    DiagnosticStage? step,
    Object? cause,
  }) {
    _recordFailure(
      step ??
          (stage == AppUpdateStage.verifying
              ? DiagnosticStage.verify
              : DiagnosticStage.download),
      cause: cause,
    );
    if (!_background) {
      _downloadError = message;
      _fallback = fallback;
    }
    _finishStream();
    _setStage(AppUpdateStage.available);
  }

  void _finishStream() {
    ++_epoch;
    _speed = 0;
    _background = false;
    unawaited(_subscription?.cancel());
    _subscription = null;
  }

  void _stopStream() {
    if (_subscription != null) _backend.cancelAppUpdateDownload();
    _finishStream();
  }

  void cancelDownload() {
    if (_disposed || !_downloading) return;
    _userCancelled = true;
    _stopStream();
    _setStage(AppUpdateStage.available);
  }

  Future<void> triggerUpdateAction() async {
    if (_disposed ||
        !_available ||
        stage == AppUpdateStage.installing ||
        stage == AppUpdateStage.checking) {
      return;
    }
    if (_direct) {
      if (_ready != null) {
        await installReadyPackage();
      } else {
        await startDownload();
      }
      return;
    }
    final epoch = ++_epoch;
    final url = _update?.url;
    _installError = null;
    _setStage(AppUpdateStage.installing);
    var opened = false;
    try {
      opened = await _platform.openStoreCard(url);
      if (!opened && epoch == _epoch && url != null) {
        opened = await _openExternal(url);
      }
    } on Object {
      opened = false;
    }
    if (epoch != _epoch) return;
    if (!opened) _installError = '无法打开应用商店';
    _setStage(opened ? AppUpdateStage.available : AppUpdateStage.installFailed);
  }

  Future<AppInstallOutcome?> installReadyPackage() async {
    final path = _ready;
    final build = _asset?.buildNumber;
    if (_disposed ||
        path == null ||
        stage == AppUpdateStage.installing ||
        stage == AppUpdateStage.checking) {
      return null;
    }
    final epoch = ++_epoch;
    final installWatch = Stopwatch()..start();
    _installError = null;
    _outcome = null;
    _setStage(AppUpdateStage.installing);
    AppInstallResult result;
    try {
      result = build == null
          ? (outcome: AppInstallOutcome.invalidPackage, message: '安装包构建号无效')
          : await _platform.installPackage(path, build);
    } on Object {
      result = (outcome: AppInstallOutcome.failed, message: '无法启动安装程序');
    }
    if (epoch != _epoch) return null;
    _outcome = result.outcome;
    switch (result.outcome) {
      case AppInstallOutcome.permissionRequired:
        _setStage(AppUpdateStage.awaitingPermission);
      case AppInstallOutcome.launchedAndExit:
      case AppInstallOutcome.openedExternal:
        _setStage(AppUpdateStage.readyToInstall);
      case AppInstallOutcome.invalidPackage:
        telemetry?.write(
          'app_update',
          elapsed: installWatch.elapsed,
          error: const UiErrorMapper().fromCore(
            CoreErrorPayload(code: UbaaErrorCode.parseError),
          ),
        );
        _ready = null;
        _installError = result.message ?? '安装失败，请重试';
        _setStage(AppUpdateStage.installFailed);
      case AppInstallOutcome.failed:
        telemetry?.write(
          'app_update',
          elapsed: installWatch.elapsed,
          error: const UiErrorMapper().fromCore(
            CoreErrorPayload(code: UbaaErrorCode.internalError),
          ),
        );
        _installError = result.message ?? '安装失败，请重试';
        _setStage(AppUpdateStage.installFailed);
    }
    return result.outcome;
  }

  Future<bool> openInstallPermissionSettings() async =>
      !_disposed &&
      stage == AppUpdateStage.awaitingPermission &&
      await _platform.openUnknownAppSourcesSettings();

  Future<void> onAppResumed() async {
    if (_disposed || stage != AppUpdateStage.awaitingPermission) return;
    final epoch = _epoch;
    try {
      final env = await _platform.environment();
      if (epoch == _epoch && env.canRequestPackageInstalls) {
        await installReadyPackage();
      }
    } on Object {
      if (epoch == _epoch) {
        _installError = '无法读取安装权限';
        _setStage(AppUpdateStage.installFailed);
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _stopStream();
    super.dispose();
  }
}
