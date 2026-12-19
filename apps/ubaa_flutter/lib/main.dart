import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:ubaa_app/ubaa_app.dart' show desktopSessionCapabilities;
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_host/ubaa_host.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

import 'flutter_qr_scanner.dart';
import 'media_kit_playback.dart';

export 'package:ubaa_host/ubaa_host.dart' show UbaaHostMedia;

/// 保留官方 Flutter 宿主的既有公开名称。
typedef UbaaFlutterApp = UbaaAppHost;

Future<void> main() => bootstrapUbaaFlutterApp();

/// 按固定顺序完成官方 Flutter 宿主装配。
///
/// 可注入的边界只用于验证入口 wiring；生产调用不传参数，始终使用真实平台实现。
Future<void> bootstrapUbaaFlutterApp({
  void Function()? ensureInitialized,
  Future<void> Function()? initializeRust,
  String Function()? debugHello,
  Future<PlatformCapabilities> Function()? createCapabilities,
  void Function(Widget)? runApplication,
}) => bootstrapUbaaHost(
  ensureFlutterInitialized:
      ensureInitialized ?? WidgetsFlutterBinding.ensureInitialized,
  initializeSdk: initializeRust ?? RustLib.init,
  debugHello: debugHello ?? bridgeHello,
  createCapabilities: (navigatorKey) async =>
      createCapabilities?.call() ??
      createDefaultPlatformCapabilities(
        sessionCapabilities:
            Platform.isMacOS || Platform.isWindows || Platform.isLinux
            ? await desktopSessionCapabilities()
            : null,
        videoPlayback: createMediaKitVideoPlaybackCapability(),
        qrScanner: createFlutterQrScanner(navigatorKey),
      ),
  runApplication: runApplication ?? runApp,
);
