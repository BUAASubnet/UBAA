import 'package:flutter/foundation.dart';
import 'package:ubaa_app/domain.dart';

const _buaaMailDomain = 'buaa.edu.cn';
final _invalidMailChars = RegExp(r'[\s\x00-\x1F\x7F]');

/// 规范化北航邮箱地址。
///
/// - 去空白；
/// - 无 `@` 时校验本地部分非空且无空白/控制字符，自动补全 `@buaa.edu.cn`；
/// - 含 `@` 时校验标准单 `@` 且以 `@buaa.edu.cn` 结尾（不区分大小写，域名规范化为小写）；
/// - 非法输入返回 `null`。
String? normalizeBuaaMailAddress(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || _invalidMailChars.hasMatch(trimmed)) return null;
  final parts = trimmed.split('@');
  if (parts.length == 1) {
    final local = parts.single;
    if (local.isEmpty) return null;
    return '$local@$_buaaMailDomain';
  }
  if (parts.length == 2) {
    final local = parts[0];
    final domain = parts[1].toLowerCase();
    if (local.isEmpty || domain != _buaaMailDomain) return null;
    return '$local@$_buaaMailDomain';
  }
  return null;
}

/// 根据当前学校账号学号（回退用户名）推导默认北航邮箱地址（不读取 UC 个人邮箱）。
String? defaultMailAddressForUser(UserSummary? user) {
  final id =
      (user?.schoolId?.trim().isNotEmpty == true
              ? user!.schoolId!
              : user?.username)
          ?.trim();
  if (id == null || id.isEmpty) return null;
  return normalizeBuaaMailAddress(id);
}

/// 校园邮箱界面所需的组合能力边界（由宿主按当前账号代次装配）。
final class MailAccess {
  const MailAccess({
    required this.service,
    required this.ensureRestored,
    required this.bind,
    required this.unbind,
    required this.addAlias,
    required this.removeAlias,
    required this.openExternalUrl,
    this.clearStoredCredential,
    this.pickAttachmentFile,
    this.pickDownloadDestination,
    String? defaultEmail,
    String? Function()? defaultEmailResolver,
    String? defaultSenderName,
    String? Function()? defaultSenderNameResolver,
    this.onMailboxMutated,
    this.boundListenable,
    bool Function()? canMuteSenders,
    bool Function(String address)? isSenderMuted,
    Future<bool> Function(String address, {required bool muted})?
    setSenderMuted,
  }) : _defaultEmail = defaultEmail,
       _defaultEmailResolver = defaultEmailResolver,
       _defaultSenderName = defaultSenderName,
       _defaultSenderNameResolver = defaultSenderNameResolver,
       _canMuteSenders = canMuteSenders,
       _isSenderMuted = isSenderMuted,
       _setSenderMuted = setSenderMuted;

  final MailService service;

  /// 进入邮箱前确保安全存储中的专用密码已恢复到 Core 内存并返回当前绑定态。
  final Future<MailBindingStatus> Function() ensureRestored;

  /// 验证专用密码并持久化到 `AccountSecretBox`。
  final Future<MailBindingStatus> Function(String email, String password) bind;

  /// 解除绑定：清除 `AccountSecretBox`、调用 Core `mailClearCredential` 并清空 WebView 数据。
  final Future<void> Function() unbind;

  /// 使用当前已保存专用密码验证并添加同账号北航邮箱别名，同时写回账号私有偏好。
  final Future<MailBindingStatus> Function(String alias) addAlias;

  /// 移除已保存的北航邮箱别名，同时写回账号私有偏好。
  final Future<MailBindingStatus> Function(String alias) removeAlias;

  /// 外部浏览器打开链接（Win/Linux 引导与邮件正文外链确认后跳转）。
  final Future<bool> Function(Uri url) openExternalUrl;

  /// 邮箱认证失效时清理本机安全存储中的失效专用密码，避免下次进入自动复活旧密码。
  final Future<void> Function({int? failedBindingEpoch})? clearStoredCredential;

  /// 从本机选择邮件附件文件。
  final Future<BhpanLocalFile?> Function()? pickAttachmentFile;

  /// 选择附件下载保存位置。
  final Future<BhpanDownloadDestination?> Function(
    String name,
    bool Function() isCurrent,
  )?
  pickDownloadDestination;

  final String? _defaultEmail;
  final String? Function()? _defaultEmailResolver;
  final String? _defaultSenderName;
  final String? Function()? _defaultSenderNameResolver;

  /// 预填的默认北航邮箱地址（优先动态读取当前会话账号，避免启动初期缓存空值）。
  String? get defaultEmail => _defaultEmailResolver?.call() ?? _defaultEmail;

  /// 预填的默认发件人显示名（来自当前登录账号姓名，可为空）。
  String? get defaultSenderName =>
      _defaultSenderNameResolver?.call() ?? _defaultSenderName;

  /// 发信、标已读等可能影响未读数的操作完成后的轻量通知。
  final VoidCallback? onMailboxMutated;

  /// 当前邮箱是否已完成绑定的只读状态提示（供首页引导条无额外 I/O 判断）。
  final ValueListenable<bool>? boundListenable;

  final bool Function()? _canMuteSenders;
  final bool Function(String address)? _isSenderMuted;
  final Future<bool> Function(String address, {required bool muted})?
  _setSenderMuted;

  /// 是否已接入发件人提醒静音能力。
  bool get canMuteSenders =>
      (_canMuteSenders?.call() ?? true) &&
      _isSenderMuted != null &&
      _setSenderMuted != null;

  /// 判断指定发件人地址是否已静音新邮件提醒。
  bool isSenderMuted(String address) => _isSenderMuted?.call(address) ?? false;

  /// 静音或取消静音指定发件人地址的新邮件提醒；静音达到上限时返回 `false`。
  Future<bool> setSenderMuted(String address, {required bool muted}) async {
    final setter = _setSenderMuted;
    if (setter == null) return false;
    return setter(address, muted: muted);
  }
}
