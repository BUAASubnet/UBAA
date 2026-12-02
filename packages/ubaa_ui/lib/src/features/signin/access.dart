import '../../write_callbacks.dart';

/// 宿主提供的签到二维码的读取、保存、扫码和状态查询能力。
final class SigninDetailAccess {
  const SigninDetailAccess({
    this.fetchQr,
    this.saveQr,
    this.checkStatus,
    this.scan,
  });

  final SigninCourseQrFetcher? fetchQr;
  final SigninQrImageSaver? saveQr;
  final SigninStatusChecker? checkStatus;
  final SigninScanRunner? scan;
}
