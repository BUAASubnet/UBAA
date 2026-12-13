import 'package:ubaa_host/ubaa_host.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

/// 模拟校园只接入回环播放器，不提供定位权限或设备坐标。
UbaaHostMedia campusSimMedia({
  required VideoPlaybackCapability videoPlayback,
}) => UbaaHostMedia(videoPlayback: videoPlayback);
