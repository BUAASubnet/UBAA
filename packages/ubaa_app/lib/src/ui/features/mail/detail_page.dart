import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:path/path.dart' as p;
import 'package:ubaa_app/platform.dart' show createMailTemporaryDirectory;
import 'package:ubaa_app/domain.dart';

import '../../common/state_panel.dart';
import '../../common/tag.dart';
import '../../shared/dialogs/confirmation.dart' show uiConfirmIrreversible;
import '../../shared/dialogs/sheet.dart' show UiSheetBody, showUiSheet;
import '../../shared/feedback.dart' show UbaaFeedback, UbaaFeedbackKind;
import '../../shared/file_list/file_tile.dart' show UiFileTypeIcon;
import '../../shared/layout/sub_page_scaffold.dart';
import '../../shared/loading.dart' show LoadingGlyph, LoadingPlaceholder;
import '../../theme.dart';
import 'access.dart';
import 'compose_page.dart';
import 'format.dart';

/// 邮件详情页：全 6 端统一使用 `flutter_widget_from_html_core` 渲染 HTML，
/// 默认阻断远程图片、`cid:` 内联图走 `Image.memory`、纯文本直接渲染不走 Markdown。
class MailDetailPage extends StatefulWidget {
  const MailDetailPage({
    super.key,
    required this.access,
    required this.binding,
    required this.envelope,
    required this.folderKind,
    this.onEnvelopeUpdated,
    this.onRemoved,
    this.onRefreshRequested,
    this.onBindingUpdated,
    this.onBindingRevoked,
    this.onSearchAddress,
  });

  final MailAccess access;
  final MailBindingStatus binding;
  final MailEnvelope envelope;
  final MailFolderKind folderKind;
  final ValueChanged<MailEnvelope>? onEnvelopeUpdated;
  final VoidCallback? onRemoved;
  final VoidCallback? onRefreshRequested;
  final ValueChanged<MailBindingStatus>? onBindingUpdated;
  final VoidCallback? onBindingRevoked;
  final ValueChanged<String>? onSearchAddress;

  @override
  State<MailDetailPage> createState() => _MailDetailPageState();
}

class _MailDetailPageState extends State<MailDetailPage> {
  late MailBindingStatus _binding = widget.binding;
  late MailEnvelope _envelope = widget.envelope;
  MailDetail? _detail;
  bool _loading = true;
  bool _loadingFull = false;
  bool _busyAction = false;
  bool _allowRemoteImages = false;
  bool _hasBlockedRemoteImages = false;
  final Set<int> _downloadingIndices = <int>{};
  UiError? _error;
  BuildContext? _feedbackContext;

  BuildContext get _toastContext =>
      (_feedbackContext != null && _feedbackContext!.mounted)
      ? _feedbackContext!
      : context;

  @override
  void initState() {
    super.initState();
    unawaited(_loadDetail(allowLarge: false));
    if (!_envelope.seen) {
      unawaited(_markSeenOnEnter());
    }
  }

  @override
  void didUpdateWidget(covariant MailDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.binding != widget.binding) {
      _binding = widget.binding;
    }
  }

  void _handleBindingUpdated(MailBindingStatus updated) {
    if (!mounted) return;
    setState(() => _binding = updated);
    widget.onBindingUpdated?.call(updated);
  }

  String? _matchBoundAddress(String? raw) {
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    final primary = _binding.email?.trim();
    if (primary != null && primary.toLowerCase() == lower) return primary;
    for (final alias in _binding.aliases) {
      if (alias.trim().toLowerCase() == lower) return alias.trim();
    }
    return null;
  }

  Future<void> _handlePotentialAuthFailure(Object error) async {
    if (!isMailAuthFailure(error)) return;
    try {
      await widget.access.clearStoredCredential?.call(
        failedBindingEpoch: _binding.bindingEpoch,
      );
    } on Object {
      // 失效凭据本地清理失败不阻断提示重新绑定。
    }
    if (mounted) widget.onBindingRevoked?.call();
  }

  Future<void> _markSeenOnEnter() async {
    try {
      await widget.access.service.setSeen(
        bindingEpoch: widget.binding.bindingEpoch,
        target: _envelope.target,
        value: true,
      );
      if (!mounted) return;
      _updateEnvelope(seen: true);
      widget.access.onMailboxMutated?.call();
    } on Object catch (error) {
      await _handlePotentialAuthFailure(error);
    }
  }

  void _updateEnvelope({bool? seen, bool? flagged}) {
    final next = MailEnvelope(
      target: _envelope.target,
      messageId: _envelope.messageId,
      subject: _envelope.subject,
      from: _envelope.from,
      to: _envelope.to,
      dateUnixSecs: _envelope.dateUnixSecs,
      seen: seen ?? _envelope.seen,
      flagged: flagged ?? _envelope.flagged,
      hasAttachments: _envelope.hasAttachments,
      sizeBytes: _envelope.sizeBytes,
    );
    setState(() => _envelope = next);
    widget.onEnvelopeUpdated?.call(next);
  }

  Future<void> _loadDetail({required bool allowLarge}) async {
    setState(() {
      if (allowLarge) {
        _loadingFull = true;
      } else {
        _loading = true;
      }
      _error = null;
    });
    try {
      final detail = await widget.access.service.detail(
        bindingEpoch: widget.binding.bindingEpoch,
        target: _envelope.target,
        allowLarge: allowLarge,
      );
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _envelope = MailEnvelope(
          target: detail.envelope.target,
          messageId: detail.envelope.messageId,
          subject: detail.envelope.subject,
          from: detail.envelope.from,
          to: detail.envelope.to,
          dateUnixSecs: detail.envelope.dateUnixSecs,
          seen: _envelope.seen || detail.envelope.seen,
          flagged: detail.envelope.flagged,
          hasAttachments: detail.envelope.hasAttachments,
          sizeBytes: detail.envelope.sizeBytes,
        );
        _hasBlockedRemoteImages = false;
      });
    } on Object catch (error) {
      await _handlePotentialAuthFailure(error);
      if (!mounted) return;
      setState(() => _error = mailUiError(error, '读取邮件内容失败，请稍后重试'));
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _loadingFull = false;
        });
      }
    }
  }

  void _markRemoteImageBlocked() {
    if (_hasBlockedRemoteImages || _allowRemoteImages) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_hasBlockedRemoteImages && !_allowRemoteImages) {
        setState(() => _hasBlockedRemoteImages = true);
      }
    });
  }

  Future<bool> _confirmAndOpenUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null ||
        !const {'http', 'https', 'mailto'}.contains(uri.scheme.toLowerCase())) {
      if (mounted) {
        UbaaFeedback.show(_toastContext, '不支持打开此链接');
      }
      return true;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('打开外部链接？'),
        content: SelectableText('即将通过系统浏览器打开以下链接，请确认来源可信：\n\n$uri'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('打开'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await widget.access.openExternalUrl(uri);
    }
    return true;
  }

  Future<void> _toggleSenderMute(String senderAddress) async {
    if (_busyAction) return;
    final nextMuted = !widget.access.isSenderMuted(senderAddress);
    setState(() => _busyAction = true);
    try {
      final applied = await widget.access.setSenderMuted(
        senderAddress,
        muted: nextMuted,
      );
      if (!mounted) return;
      if (!applied && nextMuted) {
        UbaaFeedback.show(
          _toastContext,
          '发件人免打扰最多支持 200 个',
          kind: UbaaFeedbackKind.warning,
        );
        return;
      }
      UbaaFeedback.show(
        _toastContext,
        nextMuted ? '已静音来自 $senderAddress 的提醒' : '已恢复来自 $senderAddress 的提醒',
        kind: UbaaFeedbackKind.success,
      );
    } on Object catch (error) {
      if (!mounted) return;
      UbaaFeedback.showError(_toastContext, '更新发件人提醒设置失败，请重试', error);
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  Future<void> _toggleSeen() async {
    if (_busyAction) return;
    final nextSeen = !_envelope.seen;
    setState(() => _busyAction = true);
    try {
      await widget.access.service.setSeen(
        bindingEpoch: widget.binding.bindingEpoch,
        target: _envelope.target,
        value: nextSeen,
      );
      if (!mounted) return;
      _updateEnvelope(seen: nextSeen);
      widget.access.onMailboxMutated?.call();
      UbaaFeedback.show(_toastContext, nextSeen ? '已标为已读' : '已标为未读');
    } on Object catch (error) {
      await _handlePotentialAuthFailure(error);
      if (!mounted) return;
      final issue = mailUiError(error, '更新已读状态失败');
      UbaaFeedback.showError(_toastContext, issue.message, issue);
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  Future<void> _toggleFlagged() async {
    if (_busyAction) return;
    final nextFlagged = !_envelope.flagged;
    setState(() => _busyAction = true);
    try {
      await widget.access.service.setFlagged(
        bindingEpoch: widget.binding.bindingEpoch,
        target: _envelope.target,
        value: nextFlagged,
      );
      if (!mounted) return;
      _updateEnvelope(flagged: nextFlagged);
    } on Object catch (error) {
      await _handlePotentialAuthFailure(error);
      if (!mounted) return;
      final issue = mailUiError(error, '更新星标状态失败');
      UbaaFeedback.showError(_toastContext, issue.message, issue);
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  Future<void> _moveToTrash() async {
    if (_busyAction || widget.folderKind == MailFolderKind.trash) return;
    final route = ModalRoute.of(context);
    final confirmed = await uiConfirmIrreversible(
      context,
      title: '移至回收站？',
      message: '将把「${mailSubjectDisplay(_envelope.subject)}」移至回收站。',
      action: '移至回收站',
      danger: true,
    );
    if (!confirmed || !mounted) return;
    setState(() => _busyAction = true);
    try {
      final outcome = await widget.access.service.moveToTrash(
        bindingEpoch: widget.binding.bindingEpoch,
        target: _envelope.target,
      );
      if (!mounted) return;
      switch (outcome.status) {
        case MailTrashStatus.moved:
          widget.access.onMailboxMutated?.call();
          UbaaFeedback.show(context, '已移至回收站', kind: UbaaFeedbackKind.success);
          widget.onRemoved?.call();
          if (route != null && route.isActive) {
            final navigator = Navigator.of(context);
            if (route.isCurrent) {
              if (navigator.canPop()) navigator.pop(true);
            } else {
              navigator.removeRoute(route);
            }
          }
        case MailTrashStatus.failedBeforeCopy:
          UbaaFeedback.show(
            _toastContext,
            '移至回收站失败，原邮件未被移动',
            kind: UbaaFeedbackKind.error,
          );
        case MailTrashStatus.partialOrUnknown:
          await showDialog<void>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('移至回收站状态不确定'),
              content: const Text(
                '邮件可能已复制到回收站，但原文件夹清理未完成。请刷新邮件列表并核对原文件夹与回收站，切勿重复操作。',
              ),
              actions: [
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('知道了'),
                ),
              ],
            ),
          );
          widget.access.onMailboxMutated?.call();
          widget.onRefreshRequested?.call();
      }
    } on Object catch (error) {
      await _handlePotentialAuthFailure(error);
      if (!mounted) return;
      final issue = mailUiError(error, '移至回收站失败');
      UbaaFeedback.showError(_toastContext, issue.message, issue);
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  Future<void> _downloadAttachment(MailAttachmentMeta attachment) async {
    if (_downloadingIndices.contains(attachment.index)) return;
    setState(() => _downloadingIndices.add(attachment.index));
    BhpanDownloadDestination? destination;
    var delivered = false;
    try {
      final safeName = sanitizeFileName(
        attachment.filename,
        fallback: 'attachment-${attachment.index}',
      );
      final picker = widget.access.pickDownloadDestination;
      if (picker != null) {
        destination = await picker(safeName, () => mounted);
        if (destination == null || !mounted) return;
        await widget.access.service.downloadAttachment(
          bindingEpoch: widget.binding.bindingEpoch,
          target: _envelope.target,
          index: attachment.index,
          path: destination.path,
        );
        if (!mounted) return;
        await destination.deliver(() => mounted);
        delivered = true;
        if (!mounted) return;
        UbaaFeedback.show(
          _toastContext,
          '附件已保存：$safeName',
          kind: UbaaFeedbackKind.success,
        );
      } else {
        final parent = await createMailTemporaryDirectory();
        final dir = await parent.createTemp('ubaa-mail-dl-');
        final destPath = p.join(dir.path, safeName);
        await widget.access.service.downloadAttachment(
          bindingEpoch: widget.binding.bindingEpoch,
          target: _envelope.target,
          index: attachment.index,
          path: destPath,
        );
        if (!mounted) return;
        UbaaFeedback.show(
          _toastContext,
          '附件已下载至：$destPath',
          kind: UbaaFeedbackKind.success,
        );
      }
    } on Object catch (error) {
      await _handlePotentialAuthFailure(error);
      if (!mounted) return;
      final issue = mailUiError(error, '下载附件失败，请稍后重试');
      UbaaFeedback.showError(_toastContext, issue.message, issue);
    } finally {
      if (destination != null && !delivered) {
        try {
          await destination.discard();
        } on Object {
          // 忽略暂存清理异常。
        }
      }
      if (mounted) setState(() => _downloadingIndices.remove(attachment.index));
    }
  }

  Future<({Directory? tempDir, List<MailComposeAttachment> attachments})>
  _materializeNonInlineAttachments(MailDetail detail, String prefix) async {
    final nonInline = detail.attachments
        .where((item) => !item.isInline)
        .toList(growable: false);
    if (nonInline.isEmpty) {
      return (tempDir: null, attachments: const <MailComposeAttachment>[]);
    }
    final parent = await createMailTemporaryDirectory();
    final tempDir = await parent.createTemp(prefix);
    final result = <MailComposeAttachment>[];
    try {
      for (final (i, item) in nonInline.indexed) {
        final safeName = sanitizeFileName(
          item.filename,
          fallback: 'attachment-${item.index}',
        );
        final filePath = p.join(tempDir.path, '${i}_$safeName');
        await widget.access.service.downloadAttachment(
          bindingEpoch: widget.binding.bindingEpoch,
          target: _envelope.target,
          index: item.index,
          path: filePath,
        );
        result.add(
          MailComposeAttachment(
            filename: item.filename,
            contentType: item.contentType,
            path: filePath,
          ),
        );
      }
      return (tempDir: tempDir, attachments: result);
    } on Object {
      try {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      } on Object {
        // 忽略清理异常。
      }
      rethrow;
    }
  }

  Future<void> _openReply({required bool replyAll}) async {
    if (_busyAction) return;
    setState(() => _busyAction = true);
    try {
      final template = await widget.access.service.replyTemplate(
        bindingEpoch: widget.binding.bindingEpoch,
        target: _envelope.target,
        replyAll: replyAll,
      );
      if (!mounted) return;
      final originalBody = (_detail?.textBody ?? _detail?.plainText ?? '')
          .trim();
      final quoted = originalBody.isEmpty
          ? '\n\n${template.quotedHeader}'
          : '\n\n${template.quotedHeader}\n'
                '${originalBody.split('\n').map((line) => '> $line').join('\n')}';
      await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => MailComposePage(
            access: widget.access,
            bindingEpoch: _binding.bindingEpoch,
            binding: _binding,
            title: replyAll ? '回复全部' : '回复邮件',
            onBindingUpdated: _handleBindingUpdated,
            onBindingRevoked: widget.onBindingRevoked,
            initialRequest: MailComposeRequest(
              from: template.suggestedFrom,
              to: template.to,
              cc: template.cc,
              subject: template.subject,
              body: quoted,
              replyToTarget: _envelope.target,
              replyAll: replyAll,
              attachments: const [],
            ),
          ),
        ),
      );
    } on Object catch (error) {
      await _handlePotentialAuthFailure(error);
      if (!mounted) return;
      final issue = mailUiError(error, '生成回复内容失败');
      UbaaFeedback.showError(_toastContext, issue.message, issue);
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  Future<void> _openForward() async {
    final detail = _detail;
    if (_busyAction || detail == null) return;
    if (detail.truncatedDueToSize) {
      UbaaFeedback.show(_toastContext, '请先点击「加载完整邮件」后再转发，避免丢失正文或附件');
      return;
    }
    setState(() => _busyAction = true);
    Directory? tempDir;
    try {
      final materialized = await _materializeNonInlineAttachments(
        detail,
        'ubaa-mail-fwd-',
      );
      tempDir = materialized.tempDir;
      if (!mounted) {
        if (tempDir != null && await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
        return;
      }
      final rawSubject = detail.envelope.subject.trim();
      final subject = rawSubject.toLowerCase().startsWith('fwd:')
          ? rawSubject
          : 'Fwd: $rawSubject';
      final bodyText = (detail.textBody ?? detail.plainText).trim();
      final forwardBody =
          '\n\n---------- 转发的邮件 ----------\n'
          '发件人：${mailRecipientsSummary(detail.envelope.from)}\n'
          '时间：${mailDateFull(detail.envelope.dateUnixSecs)}\n'
          '主题：${mailSubjectDisplay(detail.envelope.subject)}\n'
          '收件人：${mailRecipientsSummary(detail.envelope.to)}\n'
          '\n$bodyText';
      final passedDir = tempDir;
      tempDir = null;
      await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => MailComposePage(
            access: widget.access,
            bindingEpoch: _binding.bindingEpoch,
            binding: _binding,
            title: '转发邮件',
            tempDirToCleanup: passedDir,
            onBindingUpdated: _handleBindingUpdated,
            onBindingRevoked: widget.onBindingRevoked,
            initialRequest: MailComposeRequest(
              to: const [],
              cc: const [],
              subject: subject,
              body: forwardBody,
              replyAll: false,
              attachments: materialized.attachments,
            ),
          ),
        ),
      );
    } on Object catch (error) {
      if (tempDir != null) {
        try {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        } on Object {
          // 忽略清理异常。
        }
      }
      await _handlePotentialAuthFailure(error);
      if (!mounted) return;
      final issue = mailUiError(error, '准备转发附件失败，请稍后重试');
      UbaaFeedback.showError(_toastContext, issue.message, issue);
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  Future<void> _continueDraft() async {
    final detail = _detail;
    if (_busyAction || detail == null) return;
    if (detail.truncatedDueToSize) {
      UbaaFeedback.show(_toastContext, '请先点击「加载完整邮件」后再继续编辑草稿，避免丢失正文或附件');
      return;
    }
    setState(() => _busyAction = true);
    Directory? tempDir;
    try {
      final materialized = await _materializeNonInlineAttachments(
        detail,
        'ubaa-mail-draft-',
      );
      tempDir = materialized.tempDir;
      if (!mounted) {
        if (tempDir != null && await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
        return;
      }
      final passedDir = tempDir;
      tempDir = null;
      final draftFrom = _matchBoundAddress(
        detail.envelope.from.firstOrNull?.address,
      );
      final draftFromName = detail.envelope.from.firstOrNull?.name?.trim();
      await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => MailComposePage(
            access: widget.access,
            bindingEpoch: _binding.bindingEpoch,
            binding: _binding,
            title: '继续编辑草稿',
            isEditingDraft: true,
            tempDirToCleanup: passedDir,
            onBindingUpdated: _handleBindingUpdated,
            onBindingRevoked: widget.onBindingRevoked,
            initialRequest: MailComposeRequest(
              from: draftFrom,
              fromName: draftFromName != null && draftFromName.isNotEmpty
                  ? draftFromName
                  : null,
              to: [for (final a in detail.envelope.to) a.address],
              cc: [for (final a in detail.cc) a.address],
              subject: detail.envelope.subject,
              body: detail.textBody ?? detail.plainText,
              replyAll: false,
              attachments: materialized.attachments,
            ),
          ),
        ),
      );
    } on Object catch (error) {
      if (tempDir != null) {
        try {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        } on Object {
          // 忽略清理异常。
        }
      }
      await _handlePotentialAuthFailure(error);
      if (!mounted) return;
      final issue = mailUiError(error, '加载草稿附件失败，请稍后重试');
      UbaaFeedback.showError(_toastContext, issue.message, issue);
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  static String _contactInitial(MailAddress address) {
    final source = mailAddressShort(address).trim();
    if (source.isEmpty) return '?';
    return source.characters.first.toUpperCase();
  }

  Future<void> _showContactCard(MailAddress address) async {
    if (_busyAction) return;
    final trimmedName = address.name?.trim();
    final hasName =
        trimmedName != null &&
        trimmedName.isNotEmpty &&
        trimmedName != address.address;
    final canSearch = widget.onSearchAddress != null;
    final action = await showUiSheet<_ContactCardAction>(
      context,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final colors = theme.colorScheme;
        return UiSheetBody(
          title: hasName ? trimmedName : '联系人',
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 22,
                  backgroundColor: colors.primaryContainer,
                  foregroundColor: colors.onPrimaryContainer,
                  child: Text(
                    _contactInitial(address),
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: colors.onPrimaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SelectableText(
                    address.address,
                    key: const ValueKey('mail-contact-card-address'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: hasName
                          ? colors.onSurfaceVariant
                          : colors.onSurface,
                      fontWeight: hasName ? null : FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Divider(height: 1),
            const SizedBox(height: 6),
            ListTile(
              key: const ValueKey('mail-contact-copy'),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
              ),
              leading: const Icon(Icons.copy_rounded),
              title: const Text('复制地址'),
              onTap: () => Navigator.pop(sheetContext, _ContactCardAction.copy),
            ),
            ListTile(
              key: const ValueKey('mail-contact-compose'),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
              ),
              leading: const Icon(Icons.edit_outlined),
              title: const Text('给 TA 写信'),
              onTap: () =>
                  Navigator.pop(sheetContext, _ContactCardAction.compose),
            ),
            if (canSearch)
              ListTile(
                key: const ValueKey('mail-contact-search'),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
                ),
                leading: const Icon(Icons.manage_search_rounded),
                title: const Text('查看往来邮件'),
                onTap: () =>
                    Navigator.pop(sheetContext, _ContactCardAction.search),
              ),
          ],
        );
      },
    );
    if (action == null || !mounted || _busyAction) return;
    switch (action) {
      case _ContactCardAction.copy:
        await Clipboard.setData(ClipboardData(text: address.address));
        if (!mounted) return;
        UbaaFeedback.show(
          _toastContext,
          '已复制邮箱地址',
          kind: UbaaFeedbackKind.success,
        );
      case _ContactCardAction.compose:
        await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (_) => MailComposePage(
              access: widget.access,
              bindingEpoch: _binding.bindingEpoch,
              binding: _binding,
              initialTo: [address.address],
              onBindingUpdated: _handleBindingUpdated,
              onBindingRevoked: widget.onBindingRevoked,
            ),
          ),
        );
      case _ContactCardAction.search:
        final onSearch = widget.onSearchAddress;
        if (onSearch == null) return;
        if (Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
        onSearch(address.address);
    }
  }

  Widget _buildBodyContent(MailDetail detail, ThemeData theme) {
    final colors = theme.colorScheme;
    final html = detail.htmlBody?.trim();
    if (html != null && html.isNotEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_hasBlockedRemoteImages && !_allowRemoteImages)
            Container(
              key: const ValueKey('mail-remote-image-banner'),
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: colors.secondaryContainer.withValues(alpha: .7),
                borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.hide_image_outlined,
                    size: 18,
                    color: colors.onSecondaryContainer,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '已隐藏远程图片以保护隐私',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSecondaryContainer,
                      ),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('mail-show-remote-images'),
                    onPressed: () => setState(() => _allowRemoteImages = true),
                    child: const Text('点击显示'),
                  ),
                ],
              ),
            ),
          SelectionArea(
            child: HtmlWidget(
              html,
              key: ValueKey('mail-html-$_allowRemoteImages'),
              textStyle: theme.textTheme.bodyMedium?.copyWith(height: 1.55),
              customStylesBuilder: (element) =>
                  element.attributes.containsKey('style')
                  ? const {
                      'background-color': 'transparent',
                      'color': 'inherit',
                    }
                  : null,
              onTapUrl: _confirmAndOpenUrl,
              factoryBuilder: () => _MailHtmlWidgetFactory(
                inlineAssets: detail.inlineAssets,
                allowRemoteImages: _allowRemoteImages,
                onRemoteImageBlocked: _markRemoteImageBlocked,
              ),
            ),
          ),
        ],
      );
    }
    final plain = detail.textBody ?? detail.plainText;
    return SelectableText(
      plain.isEmpty ? '（无正文内容）' : plain,
      key: const ValueKey('mail-plain-body'),
      style: theme.textTheme.bodyMedium?.copyWith(height: 1.6),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final detail = _detail;
    final nonInlineAttachments = detail == null
        ? const <MailAttachmentMeta>[]
        : detail.attachments.where((a) => !a.isInline).toList(growable: false);
    final isDraft = widget.folderKind == MailFolderKind.drafts;
    final isTrash = widget.folderKind == MailFolderKind.trash;
    final isSent = widget.folderKind == MailFolderKind.sent;
    final senderAddress = _envelope.from.firstOrNull?.address
        .trim()
        .toLowerCase();
    final canMuteSender =
        widget.access.canMuteSenders &&
        !isDraft &&
        !isTrash &&
        !isSent &&
        senderAddress != null &&
        senderAddress.isNotEmpty;

    return UiSubPageScaffold(
      topFeedbackHost: true,
      appBar: AppBar(
        title: const Text('邮件详情'),
        actions: [
          IconButton(
            tooltip: _envelope.flagged ? '取消星标' : '添加星标',
            onPressed: _busyAction ? null : _toggleFlagged,
            icon: Icon(
              _envelope.flagged
                  ? Icons.star_rounded
                  : Icons.star_border_rounded,
              color: _envelope.flagged ? UbaaTheme.warning(colors) : null,
            ),
          ),
          IconButton(
            tooltip: _envelope.seen ? '标为未读' : '标为已读',
            onPressed: _busyAction ? null : _toggleSeen,
            icon: Icon(
              _envelope.seen
                  ? Icons.mark_email_unread_outlined
                  : Icons.mark_email_read_outlined,
            ),
          ),
          if (!isTrash)
            IconButton(
              key: const ValueKey('mail-detail-trash'),
              tooltip: '移至回收站',
              onPressed: _busyAction ? null : _moveToTrash,
              icon: const Icon(Icons.delete_outline),
            ),
          if (canMuteSender)
            PopupMenuButton<String>(
              key: const ValueKey('mail-detail-more-menu'),
              tooltip: '更多操作',
              enabled: !_busyAction,
              onSelected: (action) {
                if (action == 'toggle-mute') {
                  unawaited(_toggleSenderMute(senderAddress));
                }
              },
              itemBuilder: (_) {
                final muted = widget.access.isSenderMuted(senderAddress);
                return [
                  PopupMenuItem<String>(
                    key: const ValueKey('mail-detail-toggle-mute'),
                    value: 'toggle-mute',
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          muted
                              ? Icons.notifications_active_outlined
                              : Icons.notifications_off_outlined,
                          size: 20,
                        ),
                        const SizedBox(width: 12),
                        Text(muted ? '取消静音此发件人提醒' : '静音此发件人提醒'),
                      ],
                    ),
                  ),
                ];
              },
            ),
        ],
      ),
      maxWidth: UbaaTheme.pageMaxWidth,
      body: Builder(
        builder: (bodyContext) {
          _feedbackContext = bodyContext;
          if (_loading) return const LoadingPlaceholder();
          if (_error != null && detail == null) {
            return UiStatePanel(
              icon: Icons.error_outline,
              title: '无法读取邮件',
              detail: _error!.message,
              error: _error,
              action: '重试',
              onAction: () => _loadDetail(allowLarge: false),
            );
          }
          return ListView(
            padding: UbaaTheme.pageInsets(context, top: 12, bottom: 24),
            children: [
              Text(
                mailSubjectDisplay(_envelope.subject),
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                  height: 1.35,
                ),
              ),
              if (isDraft || nonInlineAttachments.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (isDraft)
                      const UiTag(
                        '草稿',
                        tone: UiTagTone.warning,
                        icon: Icons.drafts_outlined,
                      ),
                    if (nonInlineAttachments.isNotEmpty)
                      UiTag(
                        '${nonInlineAttachments.length} 个附件',
                        tone: UiTagTone.neutral,
                        icon: Icons.attach_file_rounded,
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 14),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          MailSenderAvatar(
                            address: _envelope.from.firstOrNull,
                            size: 40,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _envelope.from.isEmpty
                                    ? Text(
                                        '未知发件人',
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
                                              color: colors.onSurfaceVariant,
                                            ),
                                      )
                                    : Wrap(
                                        spacing: 6,
                                        runSpacing: 6,
                                        children: [
                                          for (final (index, address)
                                              in _envelope.from.indexed)
                                            _ContactChip(
                                              key: ValueKey(
                                                'mail-contact-chip-from-$index',
                                              ),
                                              address: address,
                                              emphasize: true,
                                              onTap: _busyAction
                                                  ? null
                                                  : () => _showContactCard(
                                                      address,
                                                    ),
                                            ),
                                        ],
                                      ),
                                const SizedBox(height: 4),
                                Text(
                                  mailDateFull(_envelope.dateUnixSecs),
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 10),
                        child: Divider(height: 1),
                      ),
                      _ContactMetaRow(
                        label: '收件人',
                        role: 'to',
                        addresses: _envelope.to,
                        onTapAddress: _busyAction ? null : _showContactCard,
                      ),
                      if (detail != null && detail.cc.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        _ContactMetaRow(
                          label: '抄送',
                          role: 'cc',
                          addresses: detail.cc,
                          onTapAddress: _busyAction ? null : _showContactCard,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (detail != null && detail.truncatedDueToSize) ...[
                const SizedBox(height: 12),
                Container(
                  key: const ValueKey('mail-truncated-card'),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(UbaaTheme.cardRadius),
                    border: Border.all(
                      color: colors.outlineVariant.withValues(alpha: 0.7),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Icon(
                              Icons.unfold_more_rounded,
                              size: 20,
                              color: colors.primary,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              '此邮件体积较大（${formatByteSize(detail.rawSizeBytes)}），当前仅展示摘要；转发或继续编辑草稿前请先加载完整邮件。',
                              style: theme.textTheme.bodySmall?.copyWith(
                                height: 1.45,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton.tonal(
                          key: const ValueKey('mail-load-full'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 38),
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                          ),
                          onPressed: _loadingFull
                              ? null
                              : () => _loadDetail(allowLarge: true),
                          child: Text(_loadingFull ? '加载中…' : '加载完整邮件'),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (detail != null) ...[
                const SizedBox(height: 12),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: _buildBodyContent(detail, theme),
                  ),
                ),
              ],
              if (nonInlineAttachments.isNotEmpty) ...[
                const SizedBox(height: 16),
                Row(
                  children: [
                    Icon(
                      Icons.attach_file_rounded,
                      size: 16,
                      color: colors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '附件（${nonInlineAttachments.length}）',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final (index, att) in nonInlineAttachments.indexed)
                  DecoratedBox(
                    decoration: UbaaTheme.groupedRowDecoration(
                      colors,
                      first: index == 0,
                      last: index == nonInlineAttachments.length - 1,
                    ),
                    child: Material(
                      type: MaterialType.transparency,
                      borderRadius: UbaaTheme.groupedRowRadius(
                        first: index == 0,
                        last: index == nonInlineAttachments.length - 1,
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: ListTile(
                        contentPadding: const EdgeInsets.fromLTRB(14, 2, 6, 2),
                        leading: UiFileTypeIcon(name: att.filename, size: 36),
                        title: Text(
                          att.filename,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        subtitle: Text(
                          formatByteSize(att.sizeBytes),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        trailing: _downloadingIndices.contains(att.index)
                            ? const Padding(
                                padding: EdgeInsets.all(10),
                                child: LoadingGlyph(dimension: 18),
                              )
                            : IconButton(
                                key: ValueKey('mail-download-att-${att.index}'),
                                tooltip: '下载附件',
                                onPressed: () => _downloadAttachment(att),
                                icon: const Icon(Icons.download_outlined),
                              ),
                        onTap: () => _downloadAttachment(att),
                      ),
                    ),
                  ),
              ],
            ],
          );
        },
      ),
      bottomNavigationBar: detail == null
          ? null
          : Container(
              decoration: BoxDecoration(
                color: colors.surfaceContainerLow,
                border: Border(
                  top: BorderSide(
                    color: colors.outlineVariant.withValues(alpha: 0.75),
                  ),
                ),
              ),
              child: SafeArea(
                top: false,
                child: Center(
                  heightFactor: 1,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: UbaaTheme.pageMaxWidth,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      child: _buildBottomActionBar(
                        isDraft: isDraft,
                        wide: MediaQuery.sizeOf(context).width >= 600,
                      ),
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  Widget _buildBottomActionBar({required bool isDraft, required bool wide}) {
    final compactFilled = FilledButton.styleFrom(
      minimumSize: const Size(0, 40),
      padding: EdgeInsets.symmetric(horizontal: wide ? 20 : 14),
    );
    final compactOutlined = OutlinedButton.styleFrom(
      minimumSize: const Size(0, 40),
      padding: EdgeInsets.symmetric(horizontal: wide ? 18 : 12),
    );
    Widget wrapSlot(Widget child, {int flex = 1}) =>
        wide ? child : Expanded(flex: flex, child: child);
    final row = isDraft
        ? Row(
            mainAxisSize: wide ? MainAxisSize.min : MainAxisSize.max,
            children: [
              wrapSlot(
                FilledButton.icon(
                  key: const ValueKey('mail-continue-draft'),
                  style: compactFilled,
                  onPressed: _busyAction ? null : _continueDraft,
                  icon: const Icon(Icons.edit_outlined, size: 17),
                  label: const Text('继续编辑'),
                ),
                flex: 2,
              ),
              SizedBox(width: wide ? 10 : 8),
              wrapSlot(
                OutlinedButton.icon(
                  key: const ValueKey('mail-reply'),
                  style: compactOutlined,
                  onPressed: _busyAction
                      ? null
                      : () => _openReply(replyAll: false),
                  icon: const Icon(Icons.reply_rounded, size: 17),
                  label: const Text('回复'),
                ),
              ),
              SizedBox(width: wide ? 10 : 8),
              wrapSlot(
                OutlinedButton.icon(
                  key: const ValueKey('mail-forward'),
                  style: compactOutlined,
                  onPressed: _busyAction ? null : _openForward,
                  icon: const Icon(Icons.forward_rounded, size: 17),
                  label: const Text('转发'),
                ),
              ),
            ],
          )
        : Row(
            mainAxisSize: wide ? MainAxisSize.min : MainAxisSize.max,
            children: [
              wrapSlot(
                FilledButton.tonalIcon(
                  key: const ValueKey('mail-reply'),
                  style: compactFilled,
                  onPressed: _busyAction
                      ? null
                      : () => _openReply(replyAll: false),
                  icon: const Icon(Icons.reply_rounded, size: 17),
                  label: const Text('回复'),
                ),
              ),
              SizedBox(width: wide ? 10 : 8),
              wrapSlot(
                OutlinedButton.icon(
                  key: const ValueKey('mail-reply-all'),
                  style: compactOutlined,
                  onPressed: _busyAction
                      ? null
                      : () => _openReply(replyAll: true),
                  icon: const Icon(Icons.reply_all_rounded, size: 17),
                  label: const Text('回复全部'),
                ),
              ),
              SizedBox(width: wide ? 10 : 8),
              wrapSlot(
                OutlinedButton.icon(
                  key: const ValueKey('mail-forward'),
                  style: compactOutlined,
                  onPressed: _busyAction ? null : _openForward,
                  icon: const Icon(Icons.forward_rounded, size: 17),
                  label: const Text('转发'),
                ),
              ),
            ],
          );
    return wide
        ? Align(alignment: Alignment.centerRight, heightFactor: 1, child: row)
        : row;
  }
}

enum _ContactCardAction { copy, compose, search }

class _ContactMetaRow extends StatelessWidget {
  const _ContactMetaRow({
    required this.label,
    required this.role,
    required this.addresses,
    required this.onTapAddress,
  });

  final String label;
  final String role;
  final List<MailAddress> addresses;
  final ValueChanged<MailAddress>? onTapAddress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final onTap = onTapAddress;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(top: addresses.isEmpty ? 0 : 4),
          child: SizedBox(
            width: 48,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
        ),
        Expanded(
          child: addresses.isEmpty
              ? Text(
                  '（未填写）',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                )
              : Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final (index, address) in addresses.indexed)
                      _ContactChip(
                        key: ValueKey('mail-contact-chip-$role-$index'),
                        address: address,
                        onTap: onTap == null ? null : () => onTap(address),
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}

class _ContactChip extends StatelessWidget {
  const _ContactChip({
    super.key,
    required this.address,
    required this.onTap,
    this.emphasize = false,
  });

  final MailAddress address;
  final VoidCallback? onTap;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: emphasize
          ? colors.primaryContainer.withValues(alpha: 0.72)
          : colors.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220),
            child: Text(
              mailAddressShort(address),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                color: emphasize
                    ? colors.onPrimaryContainer
                    : colors.onSurfaceVariant,
                fontWeight: emphasize ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MailHtmlWidgetFactory extends WidgetFactory {
  _MailHtmlWidgetFactory({
    required this.inlineAssets,
    required this.allowRemoteImages,
    required this.onRemoteImageBlocked,
  });

  final List<MailInlineAsset> inlineAssets;
  final bool allowRemoteImages;
  final VoidCallback onRemoteImageBlocked;

  static String _normalizeCid(String raw) =>
      raw.trim().replaceAll(RegExp(r'^<|>$'), '').toLowerCase();

  MailInlineAsset? _findInlineAsset(String cidUrl) {
    final trimmed = cidUrl.trim();
    if (!trimmed.toLowerCase().startsWith('cid:')) return null;
    final targetCid = _normalizeCid(trimmed.substring(4));
    for (final asset in inlineAssets) {
      if (_normalizeCid(asset.contentId) == targetCid) {
        return asset;
      }
    }
    return null;
  }

  ImageProvider? _resolveImageProvider(String rawUrl) {
    final url = rawUrl.trim();
    if (url.isEmpty) return null;
    if (url.toLowerCase().startsWith('cid:')) {
      final asset = _findInlineAsset(url);
      if (asset == null || asset.bytes.isEmpty) return null;
      return MemoryImage(asset.bytes);
    }
    if (url.toLowerCase().startsWith('data:image/')) {
      return imageProviderFromDataUri(url);
    }
    final scheme = Uri.tryParse(url)?.scheme.toLowerCase();
    if (scheme == 'http' || scheme == 'https' || url.startsWith('//')) {
      if (!allowRemoteImages) {
        onRemoteImageBlocked();
        return null;
      }
      final normalized = url.startsWith('//') ? 'https:$url' : url;
      return super.imageProviderFromNetwork(normalized);
    }
    // 禁止 HTML/CSS 访问本地 file/asset 等非安全协议。
    return null;
  }

  @override
  ImageProvider? imageProviderFromAsset(String url) => null;

  @override
  ImageProvider? imageProviderFromFileUri(String url) => null;

  @override
  ImageProvider? imageProviderFromNetwork(String url) =>
      _resolveImageProvider(url);

  @override
  DecorationImage? buildDecorationImage(
    BuildTree tree,
    String? url, {
    AlignmentGeometry alignment = Alignment.topLeft,
    BoxFit fit = BoxFit.scaleDown,
    ImageRepeat repeat = ImageRepeat.noRepeat,
  }) {
    if (url == null) return null;
    final provider = _resolveImageProvider(url);
    if (provider == null) return null;
    return DecorationImage(
      alignment: alignment,
      fit: fit,
      image: provider,
      repeat: repeat,
      onError: (_, _) {},
    );
  }

  @override
  Widget? buildImage(BuildTree tree, ImageMetadata data) {
    final src = data.sources.firstOrNull;
    if (src == null) return null;
    final url = src.url.trim();
    if (url.toLowerCase().startsWith('cid:')) {
      final targetCid = _normalizeCid(url.substring(4));
      final asset = _findInlineAsset(url);
      if (asset == null) return null;
      return Image.memory(
        asset.bytes,
        key: ValueKey('mail-cid-$targetCid'),
        fit: BoxFit.contain,
        semanticLabel: data.alt ?? '内联图片',
        errorBuilder: (context, _, _) => Container(
          key: ValueKey('mail-cid-error-$targetCid'),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Icon(
            Icons.broken_image_outlined,
            size: 20,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    if (url.toLowerCase().startsWith('data:image/')) {
      return super.buildImageWidget(tree, src);
    }
    final scheme = Uri.tryParse(url)?.scheme.toLowerCase();
    if (scheme == 'http' || scheme == 'https' || url.startsWith('//')) {
      if (!allowRemoteImages) {
        onRemoteImageBlocked();
        return null;
      }
      return super.buildImageWidget(tree, src);
    }
    // 禁止 HTML 访问本地 file/asset 等非安全协议。
    return null;
  }
}
