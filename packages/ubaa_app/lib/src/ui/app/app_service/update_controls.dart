import 'package:flutter/foundation.dart';
import 'package:ubaa_app/domain.dart';

/// UI 层可见的应用更新阶段，避免 `ui/` 反向依赖 `host/`。
enum AppUpdateUiStage {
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

/// 更新界面在某一时刻所需的只读状态快照。
final class AppUpdateUiSnapshot {
  const AppUpdateUiSnapshot({
    this.stage = AppUpdateUiStage.idle,
    this.update,
    this.asset,
    this.supportsDirectUpdate = false,
    this.autoPrefetchOnWifi = true,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.speedBytesPerSec = 0,
    this.activeSource,
    this.isBackgroundPrefetch = false,
    this.downloadError,
    this.canFallbackMirror = false,
    this.checkError,
    this.installError,
    this.issueId,
    this.installNotice,
    this.hasAttentionBadge = false,
  });

  final AppUpdateUiStage stage;
  final AppUpdateView? update;
  final AppUpdateAsset? asset;
  final bool supportsDirectUpdate;
  final bool autoPrefetchOnWifi;
  final int downloadedBytes;
  final int totalBytes;
  final int speedBytesPerSec;
  final AppUpdateActiveSource? activeSource;
  final bool isBackgroundPrefetch;
  final String? downloadError;
  final bool canFallbackMirror;
  final String? checkError;
  final String? installError;
  final String? issueId;
  final String? installNotice;
  final bool hasAttentionBadge;

  bool get isDownloading =>
      stage == AppUpdateUiStage.downloading ||
      stage == AppUpdateUiStage.verifying;

  bool get isReadyToInstall => stage == AppUpdateUiStage.readyToInstall;

  bool get isAvailable =>
      update?.status == AppUpdateStatus.updateAvailable ||
      update?.status == AppUpdateStatus.updateRequired;

  bool get isUrgentReminder => (update?.firstSeenAgeHours ?? 0) >= 72;

  double? get progress {
    if (stage == AppUpdateUiStage.verifying) return null;
    if (totalBytes <= 0) return null;
    return (downloadedBytes / totalBytes).clamp(0.0, 1.0);
  }
}

/// 供弹窗、首页横幅、关于页与设置页共用的更新控制器投影。
final class AppUpdateControls {
  const AppUpdateControls({
    required this.listenable,
    required this.readState,
    required this.onCheckNow,
    required this.onTriggerUpdate,
    required this.onStartDownload,
    required this.onCancelDownload,
    required this.onOpenPermissionSettings,
    required this.onOpenExternalUrl,
    required this.onSetAutoPrefetchOnWifi,
    this.onShowStoreUpdateDialog,
    this.isHarmonyStore = false,
    this.loadCurrentVersion,
  });

  final Listenable listenable;
  final AppUpdateUiSnapshot Function() readState;
  final Future<void> Function() onCheckNow;
  final Future<void> Function() onTriggerUpdate;
  final Future<void> Function({bool useMirror}) onStartDownload;
  final VoidCallback onCancelDownload;
  final Future<bool> Function() onOpenPermissionSettings;
  final Future<void> Function(Uri url) onOpenExternalUrl;
  final Future<void> Function(bool enabled) onSetAutoPrefetchOnWifi;
  final Future<bool> Function()? onShowStoreUpdateDialog;
  final bool isHarmonyStore;
  final Future<String?> Function()? loadCurrentVersion;

  AppUpdateUiSnapshot get state => readState();
}

String uiFormatByteSize(int bytes) {
  if (bytes <= 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

String uiFormatTransferSpeed(int bytesPerSec) {
  if (bytesPerSec <= 0) return '';
  return '${uiFormatByteSize(bytesPerSec)}/s';
}
