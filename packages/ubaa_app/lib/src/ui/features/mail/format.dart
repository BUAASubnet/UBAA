import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../shared/when.dart' show uiClock;
import '../../theme.dart';

/// 原始附件总大小预警线（14 MiB；终审由 Core 按编码后 ≤19 MiB MIME 字节数校验）。
const int mailRawAttachmentWarnBytes = 14 * 1024 * 1024;

/// `imap_limit_day` 轻提示文案。
const String mailImapLimitHint = '受北航邮箱「客户端收取天数」设置影响，较早邮件可能仅在网页端可见';

/// 文件夹中文显示名（遵循 `SPECIAL-USE` 角色映射）。
String mailFolderTitle(MailFolder folder) => switch (folder.kind) {
  MailFolderKind.inbox => '收件箱',
  MailFolderKind.sent => '已发送',
  MailFolderKind.drafts => '草稿箱',
  MailFolderKind.trash => '回收站',
  MailFolderKind.junk => '垃圾邮件',
  MailFolderKind.custom =>
    folder.displayName.trim().isNotEmpty
        ? folder.displayName.trim()
        : folder.name,
};

IconData mailFolderIcon(MailFolderKind kind) => switch (kind) {
  MailFolderKind.inbox => Icons.inbox_outlined,
  MailFolderKind.sent => Icons.send_outlined,
  MailFolderKind.drafts => Icons.drafts_outlined,
  MailFolderKind.trash => Icons.delete_outline,
  MailFolderKind.junk => Icons.report_gmailerrorred_outlined,
  MailFolderKind.custom => Icons.folder_outlined,
};

String mailAddressShort(MailAddress address) {
  final name = address.name?.trim();
  if (name != null && name.isNotEmpty) return name;
  return address.address;
}

String mailAddressFull(MailAddress address) {
  final name = address.name?.trim();
  if (name != null && name.isNotEmpty && name != address.address) {
    return '$name <${address.address}>';
  }
  return address.address;
}

String mailSenderSummary(List<MailAddress> from) {
  if (from.isEmpty) return '未知发件人';
  return from.map(mailAddressShort).join('、');
}

String mailRecipientsSummary(List<MailAddress> list) {
  if (list.isEmpty) return '（未填写）';
  return list.map(mailAddressFull).join('、');
}

String mailSubjectDisplay(String subject) {
  final trimmed = subject.trim();
  return trimmed.isEmpty ? '（无主题）' : trimmed;
}

String mailDateShort(int? unixSecs, {DateTime? now}) {
  if (unixSecs == null || unixSecs <= 0) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(unixSecs * 1000).toLocal();
  final ref = (now ?? DateTime.now()).toLocal();
  if (dt.year == ref.year && dt.month == ref.month && dt.day == ref.day) {
    return uiClock(dt);
  }
  final mm = dt.month.toString().padLeft(2, '0');
  final dd = dt.day.toString().padLeft(2, '0');
  if (dt.year == ref.year) return '$mm-$dd';
  return '${dt.year}-$mm-$dd';
}

String mailDateFull(int? unixSecs) {
  if (unixSecs == null || unixSecs <= 0) return '时间未知';
  final dt = DateTime.fromMillisecondsSinceEpoch(unixSecs * 1000).toLocal();
  final mm = dt.month.toString().padLeft(2, '0');
  final dd = dt.day.toString().padLeft(2, '0');
  return '${dt.year}-$mm-$dd ${uiClock(dt)}';
}

/// 将用户输入的收件人/抄送文本按逗号、分号、换行或空白拆分并去重。
List<String> parseMailRecipients(String raw) {
  final result = <String>[];
  final seen = <String>{};
  for (final part in raw.split(RegExp(r'[,;，；\s]+'))) {
    final trimmed = part.trim();
    if (trimmed.isEmpty) continue;
    final key = trimmed.toLowerCase();
    if (seen.add(key)) result.add(trimmed);
  }
  return result;
}

/// 发信 4 种终态的统一展示文案（供写信页与校园助手回执卡共用）。
({String label, String detail, bool isWarning, bool isUnknown})
mailSendStatusCopy(MailSendStatus status) => switch (status) {
  MailSendStatus.sent => (
    label: '已发送并保存至已发送箱',
    detail: '邮件已成功发送，并已在已发送箱保存副本。',
    isWarning: false,
    isUnknown: false,
  ),
  MailSendStatus.sentWithoutSavedCopy => (
    label: '已发送但未保存副本',
    detail: '邮件已成功发送，但未能保存副本到已发送箱。',
    isWarning: true,
    isUnknown: false,
  ),
  MailSendStatus.sentCopyUncertain => (
    label: '已发送，已发送箱保存状态不确定',
    detail: '邮件已成功发送，但已发送箱副本保存状态不确定，请稍后前往已发送箱核对。',
    isWarning: true,
    isUnknown: false,
  ),
  MailSendStatus.outcomeUnknown => (
    label: '发送结果未知',
    detail: '发信请求可能已提交到服务器。由于北航邮箱默认未开启自动存件，已发送箱未必有记录，请与收件人核实或检查网页端，切勿重复发送。',
    isWarning: true,
    isUnknown: true,
  ),
};

UiError mailUiError(Object error, String fallback) => error is UiError
    ? error
    : UiError(
        code: UbaaErrorCode.internalError,
        title: fallback,
        message: fallback,
      );

bool isMailAuthFailure(Object error) =>
    error is UiError &&
    ((error.code == UbaaErrorCode.businessRejected &&
            error.diagnostic?.reason == 'mail_authentication_failed') ||
        error.code == UbaaErrorCode.invalidCredentials);

/// 发件人/联系人首字提取（优先展示名，回退邮箱地址）。
String mailAvatarInitial(MailAddress? address) {
  if (address == null) return '?';
  final source = mailAddressShort(address).trim();
  if (source.isEmpty) return '?';
  return source.characters.first.toUpperCase();
}

const List<Color> _mailAvatarPalette = <Color>[
  Color(0xFF1976D2), // 蓝
  Color(0xFF00838F), // 青碧
  Color(0xFF2E7D4F), // 松绿
  Color(0xFF7B4FC2), // 紫罗兰
  Color(0xFFC25E00), // 琥珀
  Color(0xFF3F51B5), // 靛蓝
  Color(0xFFB82E8A), // 玫红
  Color(0xFF546E7A), // 蓝灰
];

/// 按发件人地址稳定映射柔和语义色，确保同一联系人跨列表与详情颜色一致。
Color mailAvatarColor(MailAddress? address, ColorScheme colors) {
  final seed =
      (address?.address.trim().isNotEmpty == true
              ? address!.address
              : address?.name ?? '')
          .trim()
          .toLowerCase();
  if (seed.isEmpty) return colors.primary;
  var hash = 0;
  for (final codeUnit in seed.codeUnits) {
    hash = (hash * 31 + codeUnit) & 0x7FFFFFFF;
  }
  return UbaaTheme.category(
    _mailAvatarPalette[hash % _mailAvatarPalette.length],
    colors,
  );
}

/// 轻量发件人圆形首字头像（使用 Container 绘制，避免干扰弹窗内 CircleAvatar 语义）。
class MailSenderAvatar extends StatelessWidget {
  const MailSenderAvatar({
    super.key,
    required this.address,
    this.size = 38,
    this.muted = false,
  });

  final MailAddress? address;
  final double size;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final accent = mailAvatarColor(address, colors);
    final bgAlpha = muted ? (dark ? 0.14 : 0.09) : (dark ? 0.22 : 0.14);
    final fgColor = muted
        ? accent.withValues(alpha: dark ? 0.85 : 0.8)
        : accent;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: accent.withValues(alpha: bgAlpha),
        border: Border.all(
          color: accent.withValues(alpha: dark ? 0.26 : 0.18),
          width: 0.75,
        ),
      ),
      child: Text(
        mailAvatarInitial(address),
        style: theme.textTheme.titleSmall?.copyWith(
          fontSize: size * 0.41,
          height: 1.0,
          fontWeight: FontWeight.w600,
          color: fgColor,
        ),
      ),
    );
  }
}
