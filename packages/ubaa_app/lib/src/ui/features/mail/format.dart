import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../shared/when.dart' show uiClock;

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
