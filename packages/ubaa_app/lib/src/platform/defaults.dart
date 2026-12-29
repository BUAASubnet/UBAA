import 'dart:io';
import 'package:flutter/foundation.dart';

import 'credentials.dart';
import 'account_state.dart';
import 'secure_material.dart';
import 'infrastructure/gallery_image_saver.dart';
import 'location.dart';
import 'media.dart';
import 'paths.dart';
import 'media/video_playback.dart';
import 'web_view.dart';

/// 生产宿主的默认平台能力组合。
///
/// 桌面宿主注入与 CLI、MCP 共用的 Rust 存储，移动端使用系统安全存储插件。
/// 尚未接通的位置能力明确不可用，不向业务层泄露插件细节。
final class PlatformCapabilities {
  const PlatformCapabilities({
    required this.credentialVault,
    required this.photoPicker,
    required this.permissionGateway,
    required this.locationProvider,
    this.secureMaterials,
    this.accountStore,
    this.materialRecovery,
    this.galleryImageSaver = const UnavailableGalleryImageSaver(),
    this.videoPlayback = const UnavailableVideoPlayback(),
    this.qrScanner = const UnavailableQrScanner(),
    this.webView = const UnavailableWebViewCapability(),
  });

  final CredentialVault credentialVault;
  final SecureMaterialStore? secureMaterials;
  final AccountStateStore? accountStore;
  final MaterialTransactionRecovery? materialRecovery;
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
  const SessionPlatformCapabilities({
    required this.credentialVault,
    this.secureMaterials,
    this.accountStore,
    this.materialRecovery,
  });
  final CredentialVault credentialVault;
  final SecureMaterialStore? secureMaterials;
  final AccountStateStore? accountStore;
  final MaterialTransactionRecovery? materialRecovery;
  LocalAccountStore? createAccountStore() =>
      accountStore ??
      (secureMaterials == null
          ? null
          : LocalAccountStateStore(secureMaterials!));
}

Future<SessionPlatformCapabilities> createDefaultSessionPlatformCapabilities({
  String? configDirectory,
  SecureMaterialTransport? transport,
}) async {
  if (configDirectory == null && transport == null) {
    await initializePrivateDirectory();
    configDirectory = defaultConfigDirectory();
  }
  final materials = SecureMaterialStore(
    configDirectory: configDirectory,
    transport: transport,
  );
  await materials.probe();
  final recovery = materials.isAvailable
      ? await LocalAccountStateStore(materials).reconcileForStartup()
      : null;
  return SessionPlatformCapabilities(
    credentialVault: PlatformCredentialVault(
      store: MaterialCredentialStore(materials),
    ),
    secureMaterials: materials.isAvailable ? materials : null,
    materialRecovery: recovery,
  );
}

Future<PlatformCapabilities> createDefaultPlatformCapabilities({
  String? configDirectory,
  SecureMaterialTransport? transport,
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
    credentialVault: session.credentialVault,
    // 探测失败时不把不可用的句柄交给宿主，避免宿主把它误当成可用
    // 的本地账号仓库，随后所有加密缓存写入才会统一返回 unavailable。
    secureMaterials: session.secureMaterials,
    accountStore: session.accountStore,
    materialRecovery: session.materialRecovery,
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
