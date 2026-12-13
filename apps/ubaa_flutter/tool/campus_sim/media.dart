import 'package:ubaa_host/ubaa_host.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

/// 本轮考勤是否继续由上层交互决定。模拟器不连接系统权限和定位插件。
UbaaHostMedia campusSimMedia({
  required VideoPlaybackCapability videoPlayback,
}) => UbaaHostMedia(
  videoPlayback: videoPlayback,
  permissionGateway: CallbackPermissionGateway(
    request: (permission) async =>
        permission == PlatformPermission.foregroundLocation
        ? PlatformPermissionStatus.granted
        : PlatformPermissionStatus.unavailable,
  ),
  locationProvider: MemoryLocationProvider(
    location: PlatformLocation(lat: 1, lng: 2),
  ),
);
