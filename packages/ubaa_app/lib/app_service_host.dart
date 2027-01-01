/// 安装级应用服务的 Flutter 宿主接线。
library;

import 'dart:async';
import 'dart:io' as io;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:ubaa_bindings/ubaa_bindings.dart'
    show BridgeAppService, Platform, Surface;
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/telemetry.dart';

import 'src/bridge/app_service.dart';
import 'src/contracts/app_service.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart' show Surface;
export 'src/host/coordinators/app_update_controller.dart';
export 'src/contracts/app_service.dart'
    show
        AppUpdateBackend,
        AppBootstrapBackend,
        AppServiceBackend,
        HostPrivacyAppServiceBackend;

/// 将原生 `BridgeAppService` 包装为强类型宿主应用服务契约，避免宿主层使用 `dynamic`。
final class BridgeAppServiceBackend
    implements
        AppUpdateBackend,
        AppBootstrapBackend,
        HostPrivacyAppServiceBackend {
  const BridgeAppServiceBackend(this._service);

  final BridgeAppService _service;

  @override
  Future<AppServiceView> checkAppUpdateNow() async =>
      bridgeAppServiceView(await _service.checkUpdateNow());

  @override
  Future<AppUpdateAsset?> fetchAppUpdateAsset(List<String> abis) async {
    final asset = await _service.fetchUpdateAsset(abis: abis);
    return asset == null ? null : bridgeUpdateAsset(asset);
  }

  @override
  Stream<AppUpdateDownloadEvent> startAppUpdateDownload({
    required String targetDir,
    required List<String> abis,
    required AppUpdateDownloadSource source,
  }) => _service
      .startUpdateDownload(
        targetDir: targetDir,
        abis: abis,
        source: bridgeUpdateSource(source),
      )
      .map(consumeUpdateEvent);

  @override
  void cancelAppUpdateDownload() => _service.cancelUpdateDownload();

  @override
  void allowHostPrivacy() => _service.allowHostPrivacy();

  @override
  Future<AppServiceView> appServiceState() async =>
      bridgeAppServiceView(await _service.state());

  @override
  Future<AppServiceView> agreeAppService() async =>
      bridgeAppServiceView(await _service.agree());

  @override
  Future<AppServiceView> setAppServiceTelemetry(bool enabled) async =>
      bridgeAppServiceView(await _service.setTelemetry(enabled: enabled));

  @override
  Future<AppServiceEraseOutcome> eraseAppService() async =>
      bridgeAppServiceErase(await _service.erase());

  @override
  Future<AppServiceEraseOutcome> uploadAppService({required bool force}) async {
    final upload = await _service.upload(force: force);
    return bridgeAppServiceErase(upload.erase);
  }

  @override
  Future<void> recordAppService(TelemetryRecord record) =>
      bridgeRecordAppService(_service, record);

  @override
  Future<void> refreshAppBootstrap({required bool force}) async {
    await _service.refreshBootstrap(force: force);
  }

  @override
  Future<AppServiceView> markAppAnnouncementRead(String id) async =>
      bridgeAppServiceView(await _service.markAnnouncementRead(id: id));

  @override
  Future<AppServiceView> dismissAppUpdateAvailable(
    String latestVersion,
  ) async => bridgeAppServiceView(
    await _service.dismissUpdateAvailable(latestVersion: latestVersion),
  );
}

enum AppServiceOpenStatus { opened, unconfigured, timedOut, failed }

typedef AppServiceOpenResult = ({
  BridgeAppService? service,
  AppServiceOpenStatus status,
});

const _serviceUrl = String.fromEnvironment('UBAA_APP_SERVICE_URL');
const _channel = String.fromEnvironment('UBAA_DISTRIBUTION_CHANNEL');

/// 构建缺少配置时不读取版本、不打开共享存储。区分未配置、超时与失败。
Future<AppServiceOpenResult> openConfiguredAppServiceDetailed({
  required String configDirectory,
  required Surface surface,
  required bool release,
  required Future<String?> Function() readVersion,
  bool pendingHostPrivacy = false,
  Duration budget = const Duration(seconds: 2),
}) async {
  if (_serviceUrl.isEmpty || _channel.isEmpty || budget <= Duration.zero) {
    return (service: null, status: AppServiceOpenStatus.unconfigured);
  }
  final platform = switch (io.Platform.operatingSystem) {
    'android' => Platform.android,
    'ios' => Platform.ios,
    'ohos' => Platform.ohos,
    'macos' => Platform.macos,
    'windows' => Platform.windows,
    'linux' => Platform.linux,
    _ => null,
  };
  if (platform == null) {
    return (service: null, status: AppServiceOpenStatus.unconfigured);
  }
  try {
    final elapsed = Stopwatch()..start();
    final version = await readVersion().timeout(budget);
    final remaining = budget - elapsed.elapsed;
    if (version == null) {
      return (service: null, status: AppServiceOpenStatus.failed);
    }
    if (remaining <= Duration.zero) {
      return (service: null, status: AppServiceOpenStatus.timedOut);
    }
    var expired = false;
    final service =
        await BridgeAppService.open(
              configDir: configDirectory,
              serviceUrl: _serviceUrl,
              channel: _channel,
              appVersion: version,
              platform: platform,
              release: release,
              surface: surface,
              policyVersion: bundledPrivacyPolicy.version,
              pendingHostPrivacy: pendingHostPrivacy,
            )
            .then<BridgeAppService?>((opened) {
              if (!expired) return opened;
              opened.dispose();
              return null;
            })
            .timeout(
              remaining,
              onTimeout: () {
                expired = true;
                return null;
              },
            );
    if (expired) {
      return (service: null, status: AppServiceOpenStatus.timedOut);
    }
    return service == null
        ? (service: null, status: AppServiceOpenStatus.failed)
        : (service: service, status: AppServiceOpenStatus.opened);
  } on TimeoutException {
    debugPrint('app_service open timed out after ${budget.inMilliseconds}ms');
    return (service: null, status: AppServiceOpenStatus.timedOut);
  } on Exception catch (error) {
    debugPrint('app_service open failed: ${error.runtimeType}');
    return (service: null, status: AppServiceOpenStatus.failed);
  }
}

Future<BridgeAppService?> openConfiguredAppService({
  required String configDirectory,
  required Surface surface,
  required bool release,
  required Future<String?> Function() readVersion,
  bool pendingHostPrivacy = false,
  Duration budget = const Duration(seconds: 2),
}) async => (await openConfiguredAppServiceDetailed(
  configDirectory: configDirectory,
  surface: surface,
  release: release,
  readVersion: readVersion,
  pendingHostPrivacy: pendingHostPrivacy,
  budget: budget,
)).service;
