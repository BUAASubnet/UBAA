import '../../write_callbacks.dart';

/// 宿主提供的每日课程二维码读取、保存和签到状态读取能力。
final class SigninDetailAccess {
  const SigninDetailAccess({this.fetchQr, this.saveQr, this.checkStatus});

  final SigninCourseQrFetcher? fetchQr;
  final SigninQrImageSaver? saveQr;
  final SigninStatusChecker? checkStatus;
}
