/// 本地解析后的排课及其二维码时间戳。
final class ScannedSigninQr {
  const ScannedSigninQr({required this.courseId, required this.timestamp});

  final String courseId;
  final String timestamp;
}

abstract interface class SigninScanBackend {
  /// 仅在本机检查输入。
  ScannedSigninQr parseSigninScanQr(String raw);

  /// 向当前账号提交一次，返回学校是否接受本次签到。
  Future<bool> performSigninScan(String qrContent);
}
