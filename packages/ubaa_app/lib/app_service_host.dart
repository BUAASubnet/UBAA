/// 安装级应用服务的 Flutter 宿主接线。
library;

import 'dart:io';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/telemetry.dart';

import 'src/bridge/app_service.dart';
import 'src/contracts/app_service.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart' show BridgeAppServiceSurface;
export 'src/contracts/app_service.dart'
    show AppBootstrapBackend, AppServiceBackend, HostPrivacyAppServiceBackend;

/// 将原生 `BridgeAppService` 包装为强类型宿主应用服务契约，避免宿主层使用 `dynamic`。
final class BridgeAppServiceBackend
    implements AppBootstrapBackend, HostPrivacyAppServiceBackend {
  const BridgeAppServiceBackend(this._service);

  final BridgeAppService _service;

  @override
  void allowHostPrivacy() => _service.allowHostPrivacy();

  @override
  Future<AppServiceView> appServiceState() async =>
      bridgeAppServiceView(await _service.state());

  @override
  Future<AppServiceView> agreeAppService() async =>
      bridgeAppServiceView(await _service.agree());

  @override
  Future<AppServiceView> enterBasicAppService() async =>
      bridgeAppServiceView(await _service.enterBasic());

  @override
  Future<AppServiceView> setAppServiceTelemetry(bool enabled) async =>
      bridgeAppServiceView(await _service.setTelemetry(enabled: enabled));

  @override
  Future<AppServiceEraseOutcome> eraseAppService() async =>
      bridgeAppServiceErase(await _service.erase());

  @override
  Future<void> uploadAppService({required bool force}) async {
    await _service.upload(force: force, budgetMillis: 2000);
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

const _serviceUrl = String.fromEnvironment('UBAA_APP_SERVICE_URL');
const _channel = String.fromEnvironment('UBAA_DISTRIBUTION_CHANNEL');

/// 构建缺少配置时不读取版本、不打开共享存储。Core 负责地址和版本校验。
Future<BridgeAppService?> openConfiguredAppService({
  required String configDirectory,
  required BridgeAppServiceSurface surface,
  required bool release,
  required Future<String?> Function() readVersion,
  bool pendingHostPrivacy = false,
  Duration budget = const Duration(seconds: 2),
}) async {
  if (_serviceUrl.isEmpty || _channel.isEmpty || budget <= Duration.zero) {
    return null;
  }
  final platform = switch (Platform.operatingSystem) {
    'android' => BridgeAppServicePlatform.android,
    'ios' => BridgeAppServicePlatform.ios,
    'ohos' => BridgeAppServicePlatform.ohos,
    'macos' => BridgeAppServicePlatform.macos,
    'windows' => BridgeAppServicePlatform.windows,
    'linux' => BridgeAppServicePlatform.linux,
    _ => null,
  };
  if (platform == null) return null;
  try {
    final elapsed = Stopwatch()..start();
    final version = await readVersion().timeout(budget);
    final remaining = budget - elapsed.elapsed;
    if (version == null || remaining <= Duration.zero) return null;
    var expired = false;
    return await BridgeAppService.open(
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
        .then<BridgeAppService?>((service) {
          if (!expired) return service;
          service.dispose();
          return null;
        })
        .timeout(
          remaining,
          onTimeout: () {
            expired = true;
            return null;
          },
        );
  } on Object {
    // 安装包信息或共享存储不可用时，业务仍可使用。
    return null;
  }
}
