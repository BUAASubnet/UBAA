import 'package:flutter/widgets.dart';
import 'package:ubaa_app/platform.dart';

/// 宿主使用的图片、定位、权限、扫码、播放与内嵌网页能力。
final class UbaaHostMedia {
  const UbaaHostMedia({
    this.photoPicker,
    this.permissionGateway,
    this.locationProvider,
    this.galleryImageSaver = const UnavailableGalleryImageSaver(),
    this.qrScanner = const UnavailableQrScanner(),
    this.videoPlayback = const UnavailableVideoPlayback(),
    this.webView = const UnavailableWebViewCapability(),
  });

  final PlatformPhotoPicker? photoPicker;
  final PlatformPermissionGateway? permissionGateway;
  final PlatformLocationProvider? locationProvider;
  final GalleryImageSaver galleryImageSaver;
  final PlatformQrScanner qrScanner;
  final VideoPlaybackCapability videoPlayback;
  final PlatformWebViewCapability webView;

  /// 读取当前宿主注入的媒体与内嵌 WebView 能力；未挂载宿主作用域时回退安全默认值。
  static UbaaHostMedia of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<UbaaHostMediaScope>()?.media ??
      const UbaaHostMedia();
}

/// 向界面子树提供宿主媒体与内嵌 WebView 能力边界。
class UbaaHostMediaScope extends InheritedWidget {
  const UbaaHostMediaScope({
    super.key,
    required this.media,
    required super.child,
  });

  final UbaaHostMedia media;

  @override
  bool updateShouldNotify(UbaaHostMediaScope oldWidget) =>
      !identical(media, oldWidget.media);
}
