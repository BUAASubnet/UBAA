import 'package:ubaa_platform/ubaa_platform.dart';

/// 宿主使用的图片、定位、权限、扫码与播放能力。
final class UbaaHostMedia {
  const UbaaHostMedia({
    this.photoPicker,
    this.permissionGateway,
    this.locationProvider,
    this.galleryImageSaver = const UnavailableGalleryImageSaver(),
    this.qrScanner = const UnavailableQrScanner(),
    this.videoPlayback = const UnavailableVideoPlayback(),
  });

  final PlatformPhotoPicker? photoPicker;
  final PlatformPermissionGateway? permissionGateway;
  final PlatformLocationProvider? locationProvider;
  final GalleryImageSaver galleryImageSaver;
  final PlatformQrScanner qrScanner;
  final VideoPlaybackCapability videoPlayback;
}
