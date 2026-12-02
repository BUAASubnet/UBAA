import 'package:flutter/services.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

/// 扫码及相册选图均由 HarmonyOS 默认扫码界面处理。
final class OhosQrScanner implements PlatformQrScanner {
  const OhosQrScanner();

  static const _channel = MethodChannel('cn.edu.buaa.ubaa/qr-scan');

  @override
  Future<String?> scan() async {
    try {
      return await _channel.invokeMethod<String>('scan');
    } on Object {
      throw const PlatformQrScanException(PlatformQrScanFailure.unavailable);
    }
  }
}
