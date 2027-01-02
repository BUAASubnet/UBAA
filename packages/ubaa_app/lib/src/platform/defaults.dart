import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import 'local_account_store.dart';
import 'secure_storage.dart';
import 'storage_cutover.dart';
import 'device_preferences.dart';
import 'infrastructure/gallery_image_saver.dart';
import 'location.dart';
import 'media.dart';
import 'paths.dart';
import 'media/video_playback.dart';
import 'web_view.dart';

/// 生产宿主的默认平台能力组合。
///
/// 全平台统一使用系统安全存储插件。
/// 尚未接通的位置能力明确不可用，不向业务层泄露插件细节。
final class PlatformCapabilities {
  const PlatformCapabilities({
    required this.accountStore,
    required this.photoPicker,
    required this.permissionGateway,
    required this.locationProvider,
    this.galleryImageSaver = const UnavailableGalleryImageSaver(),
    this.videoPlayback = const UnavailableVideoPlayback(),
    this.qrScanner = const UnavailableQrScanner(),
    this.webView = const UnavailableWebViewCapability(),
  });

  final LocalAccountStore accountStore;
  final PlatformPhotoPicker photoPicker;
  final PlatformPermissionGateway permissionGateway;
  final PlatformLocationProvider locationProvider;
  final GalleryImageSaver galleryImageSaver;
  final VideoPlaybackCapability videoPlayback;
  final PlatformQrScanner qrScanner;
  final PlatformWebViewCapability webView;
}

/// 命令与 GUI 共用的最小账号能力，不初始化图片、位置或首页。
final class SessionPlatformCapabilities {
  const SessionPlatformCapabilities(this.accountStore);
  final LocalAccountStore accountStore;
}

Future<SessionPlatformCapabilities> createDefaultSessionPlatformCapabilities({
  String? configDirectory,
  SecureStorageTransport? transport,
  PreferenceValues? preferences,
  Future<void> Function()? resetAndroidStorage,
}) async {
  String? legacyDir;
  if (configDirectory == null && transport == null) {
    await initializePrivateDirectory();
    configDirectory = defaultConfigDirectory();
    legacyDir = legacyDesktopDirectory();
  }
  final resolvedDirectory = configDirectory ?? '';
  final resolvedPreferences = preferences ?? PluginPreferenceValues();
  final storage = SecureStorage(transport: transport);
  try {
    await StorageCutover(
      storage,
      resolvedPreferences,
      resolvedDirectory,
    ).ensureEpoch3(legacyDir: legacyDir);
    final store = LocalAccountStore(storage);
    await store.load();
    return SessionPlatformCapabilities(store);
  } on Object catch (error) {
    return SessionPlatformCapabilities(
      LocalAccountStore.ephemeral(
        persistentStorage: storage,
        resetAndroid: error is AndroidKeyInvalidated
            ? () async {
                await (resetAndroidStorage ??
                    PlatformSecureStorageTransport
                        .resetConfirmedAndroidStorage)();
                await _wipeResetArtifacts(
                  configDirectory: resolvedDirectory,
                  preferences: resolvedPreferences,
                );
                await StorageCutover(
                  storage,
                  resolvedPreferences,
                  resolvedDirectory,
                ).ensureEpoch3();
              }
            : null,
      ),
    );
  }
}

Future<void> _wipeResetArtifacts({
  required String configDirectory,
  required PreferenceValues preferences,
}) async {
  if (configDirectory.isNotEmpty) {
    try {
      final accountsDir = Directory(path.join(configDirectory, 'accounts'));
      if (await accountsDir.exists()) {
        await accountsDir.delete(recursive: true);
      }
    } on FileSystemException {
      // 忽略单个本机账户目录清理失败，继续完成重置。
    }
  }
  try {
    final mailDir = await mailTemporaryDirectory();
    if (await mailDir.exists()) {
      await mailDir.delete(recursive: true);
    }
  } on Object {
    // 忽略临时邮件目录清理失败。
  }
  try {
    await DevicePreferences(
      values: preferences,
    ).clearMirror(clearCalendarOwner: true);
  } on Object {
    // 忽略冷启动外观投影清理失败。
  }
}

Future<PlatformCapabilities> createDefaultPlatformCapabilities({
  String? configDirectory,
  SecureStorageTransport? transport,
  SessionPlatformCapabilities? sessionCapabilities,
  VideoPlaybackCapability videoPlayback = const UnavailableVideoPlayback(),
  PlatformQrScanner qrScanner = const UnavailableQrScanner(),
  PlatformWebViewCapability webView = const UnavailableWebViewCapability(),
}) async {
  final session =
      sessionCapabilities ??
      await createDefaultSessionPlatformCapabilities(
        configDirectory: configDirectory,
        transport: transport,
      );
  final photos = await createDefaultPhotoCapabilities();
  const locationProvider = UnavailableLocationProvider();
  return PlatformCapabilities(
    accountStore: session.accountStore,
    photoPicker: photos.picker,
    permissionGateway: photos.permissions,
    locationProvider: locationProvider,
    galleryImageSaver: createDefaultGalleryImageSaver(),
    videoPlayback: videoPlayback,
    qrScanner: qrScanner,
    webView: webView,
  );
}

GalleryImageSaver createDefaultGalleryImageSaver({String? operatingSystem}) =>
    switch (operatingSystem ?? Platform.operatingSystem) {
      'android' || 'ios' => MobileGalleryImageSaver(),
      'ohos' => const OhosGalleryImageSaver(),
      'macos' || 'windows' || 'linux' => const DesktopGalleryImageSaver(),
      _ => const UnavailableGalleryImageSaver(),
    };

/// 选图与权限需配对，避免桌面入口被不存在的移动相册权限挡住。
final class PhotoCapabilities {
  const PhotoCapabilities(this.picker, this.permissions);
  final PlatformPhotoPicker picker;
  final PlatformPermissionGateway permissions;
}

Future<PhotoCapabilities> createDefaultPhotoCapabilities({
  TargetPlatform? targetPlatform,
}) async {
  final target = targetPlatform ?? defaultTargetPlatform;
  if (target == TargetPlatform.windows ||
      target == TargetPlatform.linux ||
      target == TargetPlatform.macOS) {
    return PhotoCapabilities(
      DesktopFilePhotoPicker(),
      const PickerPermissionGateway(),
    );
  }
  final camera =
      Platform.operatingSystem != 'ohos' && target == TargetPlatform.android;
  final picker = PluginPhotoPicker(canCapturePhoto: camera);
  if (camera) {
    try {
      await picker.discardLostPhotos();
    } on Object {
      /* 旧结果不附回新表单。 */
    }
  }
  return PhotoCapabilities(picker, PickerPermissionGateway(camera: camera));
}
