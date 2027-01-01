import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/telemetry.dart';

/// 应用服务能力独立于学校读写；本地状态和队列由 Core 持有。
abstract interface class AppServiceBackend {
  Future<AppServiceView> appServiceState();
  Future<AppServiceView> agreeAppService();
  Future<AppServiceView> setAppServiceTelemetry(bool enabled);
  Future<AppServiceEraseOutcome> eraseAppService();
  Future<AppServiceEraseOutcome> uploadAppService({required bool force});
  Future<void> recordAppService(TelemetryRecord record);
}

/// 将宿主的政策接受结果交给本进程的应用服务句柄。
abstract interface class HostPrivacyAppServiceBackend {
  void allowHostPrivacy();
}

/// 与统计交付独立，状态和公告偏好仍由同一个 Core 句柄持有。
abstract interface class AppBootstrapBackend implements AppServiceBackend {
  Future<void> refreshAppBootstrap({required bool force});
  Future<AppServiceView> markAppAnnouncementRead(String id);
  Future<AppServiceView> dismissAppUpdateAvailable(String latestVersion);
}

abstract interface class AppUpdateBackend {
  Future<AppServiceView> checkAppUpdateNow();
  Future<AppUpdateAsset?> fetchAppUpdateAsset(List<String> abis);
  Stream<AppUpdateDownloadEvent> startAppUpdateDownload({
    required String targetDir,
    required List<String> abis,
    required AppUpdateDownloadSource source,
  });
  void cancelAppUpdateDownload();
}
