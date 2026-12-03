import 'package:ubaa_domain/ubaa_domain.dart' show LoginInput;

/// 本地解析后的排课及其二维码时间戳。
final class ScannedSigninQr {
  const ScannedSigninQr({required this.courseId, required this.timestamp});

  final String courseId;
  final String timestamp;
}

abstract interface class SigninScanBackend {
  /// 仅在本机检查输入。
  ScannedSigninQr parseSigninScanQr(String raw);

  /// 在打开扫码界面前准备当前账号和路线的签名材料。
  Future<SigninScanPreparation> prepareSigninScan();
}

abstract interface class IbuaaReauthBackend {
  /// 仅重建当前账号的 i 北航原生会话，不修改已有 CAS 会话。
  Future<void> reauthenticateIbuaa(LoginInput input);
}

/// 单次扫码准备句柄，宿主不能读取签名材料。
abstract interface class SigninScanPreparation {
  Future<bool> submit(String qrContent);
  void cancel();
}
