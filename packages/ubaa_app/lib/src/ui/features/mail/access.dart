import 'package:flutter/foundation.dart';
import 'package:ubaa_app/domain.dart';

/// 根据当前学校账号资料推导默认北航邮箱地址（优先 `@buaa.edu.cn`，否则 `<学号>@buaa.edu.cn`）。
String? defaultMailAddressForUser(UserSummary? user) {
  final rawEmail = user?.email?.trim();
  if (rawEmail != null &&
      rawEmail.isNotEmpty &&
      rawEmail.toLowerCase().endsWith('@buaa.edu.cn')) {
    return rawEmail;
  }
  final id =
      (user?.schoolId?.trim().isNotEmpty == true
              ? user!.schoolId!
              : user?.username)
          ?.trim();
  if (id == null || id.isEmpty) return null;
  if (id.contains('@')) {
    return id.toLowerCase().endsWith('@buaa.edu.cn') ? id : null;
  }
  return '$id@buaa.edu.cn';
}

/// 校园邮箱界面所需的组合能力边界（由宿主按当前账号代次装配）。
final class MailAccess {
  const MailAccess({
    required this.service,
    required this.ensureRestored,
    required this.bind,
    required this.unbind,
    required this.openExternalUrl,
    this.clearStoredCredential,
    this.pickAttachmentFile,
    this.pickDownloadDestination,
    this.defaultEmail,
    this.onMailboxMutated,
  });

  final MailService service;

  /// 进入邮箱前确保安全存储中的专用密码已恢复到 Core 内存并返回当前绑定态。
  final Future<MailBindingStatus> Function() ensureRestored;

  /// 验证专用密码并持久化到 `SecureMaterialStore`。
  final Future<MailBindingStatus> Function(String email, String password) bind;

  /// 解除绑定：清除 `SecureMaterialStore`、调用 Core `mailClearCredential` 并清空 WebView 数据。
  final Future<void> Function() unbind;

  /// 外部浏览器打开链接（Win/Linux 引导与邮件正文外链确认后跳转）。
  final Future<bool> Function(Uri url) openExternalUrl;

  /// 邮箱认证失效时清理本机安全存储中的失效专用密码，避免下次进入自动复活旧密码。
  final Future<void> Function()? clearStoredCredential;

  /// 从本机选择邮件附件文件。
  final Future<BhpanLocalFile?> Function()? pickAttachmentFile;

  /// 选择附件下载保存位置。
  final Future<BhpanDownloadDestination?> Function(
    String name,
    bool Function() isCurrent,
  )?
  pickDownloadDestination;

  /// 预填的默认北航邮箱地址。
  final String? defaultEmail;

  /// 发信、标已读等可能影响未读数的操作完成后的轻量通知。
  final VoidCallback? onMailboxMutated;
}
