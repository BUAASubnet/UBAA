import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../shared/feedback.dart' show UbaaFeedback, UbaaFeedbackKind;
import '../../shared/file_list/file_tile.dart' show UiFileTypeIcon;
import '../../shared/layout/sub_page_scaffold.dart';
import '../../shared/loading.dart' show LoadingGlyph;
import '../../theme.dart';
import 'access.dart';
import 'alias_dialog.dart';
import 'format.dart';

/// 校园邮箱写信、回复、转发、草稿续编与助手跳转修改页。
class MailComposePage extends StatefulWidget {
  const MailComposePage({
    super.key,
    required this.access,
    required this.bindingEpoch,
    this.binding,
    this.initialFrom,
    this.initialFromName,
    this.initialTo,
    this.initialRequest,
    this.isEditingDraft = false,
    this.tempDirToCleanup,
    this.title = '写邮件',
    this.onBindingUpdated,
    this.onBindingRevoked,
  });

  final MailAccess access;
  final int bindingEpoch;
  final MailBindingStatus? binding;
  final String? initialFrom;
  final String? initialFromName;
  final List<String>? initialTo;
  final MailComposeRequest? initialRequest;
  final bool isEditingDraft;
  final Directory? tempDirToCleanup;
  final String title;
  final ValueChanged<MailBindingStatus>? onBindingUpdated;
  final VoidCallback? onBindingRevoked;

  @override
  State<MailComposePage> createState() => _MailComposePageState();
}

final class _ComposeAttachment {
  const _ComposeAttachment({
    required this.attachment,
    this.sizeBytes,
    this.ownedFile,
  });

  final MailComposeAttachment attachment;
  final int? sizeBytes;
  final BhpanLocalFile? ownedFile;
}

class _MailComposePageState extends State<MailComposePage> {
  late final TextEditingController _fromName;
  late final TextEditingController _to;
  late final TextEditingController _cc;
  late final TextEditingController _subject;
  late final TextEditingController _body;
  late bool _showCc;
  MailBindingStatus? _binding;
  String? _selectedFrom;
  final List<_ComposeAttachment> _attachments = [];
  bool _submitting = false;
  bool _pickingAttachment = false;
  BuildContext? _feedbackContext;

  BuildContext get _toastContext =>
      (_feedbackContext != null && _feedbackContext!.mounted)
      ? _feedbackContext!
      : context;

  static String? _cleanAddress(String? raw) {
    final trimmed = raw?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  List<String> get _senderAddresses {
    final result = <String>[];
    final seen = <String>{};
    void add(String? raw) {
      final cleaned = _cleanAddress(raw);
      if (cleaned == null) return;
      if (seen.add(cleaned.toLowerCase())) result.add(cleaned);
    }

    add(_binding?.email);
    if (_binding case final b?) {
      for (final alias in b.aliases) {
        add(alias);
      }
    }
    return result;
  }

  String? get _effectiveFrom {
    final candidates = _senderAddresses;
    final current = _cleanAddress(_selectedFrom);
    if (candidates.isEmpty) return current;
    if (current != null) {
      for (final item in candidates) {
        if (item.toLowerCase() == current.toLowerCase()) return item;
      }
    }
    return candidates.first;
  }

  void _applyBinding(MailBindingStatus status) {
    _binding = status;
    final candidates = _senderAddresses;
    if (candidates.isEmpty) return;
    final current = _cleanAddress(_selectedFrom);
    if (current != null) {
      for (final item in candidates) {
        if (item.toLowerCase() == current.toLowerCase()) {
          _selectedFrom = item;
          return;
        }
      }
    }
    _selectedFrom = candidates.first;
  }

  @override
  void initState() {
    super.initState();
    final initial = widget.initialRequest;
    final initialName =
        widget.initialFromName?.trim() ??
        initial?.fromName?.trim() ??
        widget.access.defaultSenderName?.trim() ??
        '';
    _fromName = TextEditingController(text: initialName);
    final initialToList = widget.initialTo ?? initial?.to ?? const <String>[];
    _to = TextEditingController(text: initialToList.join(', '));
    _cc = TextEditingController(text: initial?.cc.join(', ') ?? '');
    _subject = TextEditingController(text: initial?.subject ?? '');
    _body = TextEditingController(text: initial?.body ?? '');
    _showCc = initial != null && initial.cc.isNotEmpty;
    _selectedFrom =
        _cleanAddress(widget.initialFrom) ?? _cleanAddress(initial?.from);
    if (widget.binding case final initialBinding?) {
      _applyBinding(initialBinding);
    } else {
      unawaited(_loadBinding());
    }
    if (initial != null) {
      for (final item in initial.attachments) {
        _attachments.add(
          _ComposeAttachment(
            attachment: item,
            sizeBytes: _safeFileLength(item.path),
          ),
        );
      }
    }
  }

  Future<void> _loadBinding() async {
    try {
      final status = await widget.access.service.bindingStatus();
      if (!mounted) return;
      setState(() => _applyBinding(status));
    } on Object {
      // 读取失败不阻断写信，发信时由 Core 校验当前绑定。
    }
  }

  Future<void> _openAliasDialog() async {
    if (_submitting) return;
    var current = _binding;
    if (current == null) {
      try {
        current = await widget.access.service.bindingStatus();
      } on Object {
        return;
      }
    }
    if (!mounted || !current.bound) return;
    await showMailAliasDialog(
      context,
      access: widget.access,
      binding: current,
      onChanged: (updated) {
        if (!mounted) return;
        setState(() => _applyBinding(updated));
        widget.onBindingUpdated?.call(updated);
      },
    );
  }

  @override
  void dispose() {
    _fromName.dispose();
    _to.dispose();
    _cc.dispose();
    _subject.dispose();
    _body.dispose();
    for (final item in _attachments) {
      if (item.ownedFile case final owned?) {
        unawaited(_safeRelease(owned));
      }
    }
    if (widget.tempDirToCleanup case final dir?) {
      unawaited(_safeDeleteDir(dir));
    }
    super.dispose();
  }

  static int? _safeFileLength(String path) {
    try {
      final file = File(path);
      return file.existsSync() ? file.lengthSync() : null;
    } on Object {
      return null;
    }
  }

  static Future<void> _safeRelease(BhpanLocalFile file) async {
    try {
      await file.release();
    } on Object {
      // 忽略临时文件句柄释放失败。
    }
  }

  static Future<void> _safeDeleteDir(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on Object {
      // 忽略临时目录清理失败。
    }
  }

  int get _totalRawBytes {
    var total = 0;
    for (final item in _attachments) {
      total += item.sizeBytes ?? 0;
    }
    return total;
  }

  String? get _effectiveFromName {
    final trimmed = _fromName.text.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  MailComposeRequest _buildRequest() => MailComposeRequest(
    from: _effectiveFrom,
    fromName: _effectiveFromName,
    to: parseMailRecipients(_to.text),
    cc: _showCc ? parseMailRecipients(_cc.text) : const [],
    subject: _subject.text.trim(),
    body: _body.text,
    replyToTarget: widget.initialRequest?.replyToTarget,
    replyAll: widget.initialRequest?.replyAll ?? false,
    attachments: [for (final item in _attachments) item.attachment],
  );

  Future<void> _pickAttachment() async {
    final picker = widget.access.pickAttachmentFile;
    if (picker == null || _pickingAttachment || _submitting) return;
    setState(() => _pickingAttachment = true);
    try {
      final picked = await picker();
      if (picked == null) return;
      if (!mounted) {
        unawaited(_safeRelease(picked));
        return;
      }
      setState(() {
        _attachments.add(
          _ComposeAttachment(
            attachment: MailComposeAttachment(
              filename: picked.name,
              path: picked.path,
            ),
            sizeBytes: _safeFileLength(picked.path),
            ownedFile: picked,
          ),
        );
      });
    } on Object catch (error) {
      if (!mounted) return;
      final issue = mailUiError(error, '无法选择附件文件');
      UbaaFeedback.showError(_toastContext, issue.message, issue);
    } finally {
      if (mounted) setState(() => _pickingAttachment = false);
    }
  }

  void _removeAttachment(int index) {
    if (_submitting || index < 0 || index >= _attachments.length) return;
    final removed = _attachments.removeAt(index);
    if (removed.ownedFile case final owned?) {
      unawaited(_safeRelease(owned));
    }
    setState(() {});
  }

  Future<void> _handlePotentialAuthFailure(Object error) async {
    if (!isMailAuthFailure(error)) return;
    try {
      await widget.access.clearStoredCredential?.call(
        failedBindingEpoch: _binding?.bindingEpoch ?? widget.bindingEpoch,
      );
    } on Object {
      // 失效凭据本地清理失败不阻断提示重新绑定。
    }
    if (mounted) widget.onBindingRevoked?.call();
  }

  Future<void> _saveDraft() async {
    if (_submitting) return;
    final request = _buildRequest();
    setState(() => _submitting = true);
    try {
      final saved = await widget.access.service.saveDraft(
        bindingEpoch: _binding?.bindingEpoch ?? widget.bindingEpoch,
        request: request,
      );
      if (!mounted) return;
      widget.access.onMailboxMutated?.call();
      UbaaFeedback.show(
        _toastContext,
        '草稿已保存至 ${saved.folder}',
        kind: UbaaFeedbackKind.success,
      );
    } on Object catch (error) {
      await _handlePotentialAuthFailure(error);
      if (!mounted) return;
      final issue = mailUiError(error, '保存草稿失败，请稍后重试');
      UbaaFeedback.showError(_toastContext, issue.message, issue);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _confirmAndSend() async {
    if (_submitting) return;
    final request = _buildRequest();
    if (request.to.isEmpty) {
      UbaaFeedback.show(
        _toastContext,
        '请至少填写一位收件人',
        kind: UbaaFeedbackKind.error,
      );
      return;
    }
    final fromDisplay = switch (request.from) {
      final from? when from.isNotEmpty =>
        request.fromName != null && request.fromName!.isNotEmpty
            ? '${request.fromName} <$from>'
            : from,
      _ => null,
    };
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        final colors = theme.colorScheme;
        return AlertDialog(
          title: const Text('确认发送邮件'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: UbaaTheme.insetFill(colors),
                    borderRadius: BorderRadius.circular(
                      UbaaTheme.controlRadius,
                    ),
                    border: Border.all(
                      color: colors.outlineVariant.withValues(alpha: 0.6),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (fromDisplay != null) ...[
                        Text(
                          '发件人：$fromDisplay',
                          style: theme.textTheme.bodyMedium,
                        ),
                        const SizedBox(height: 5),
                      ],
                      Text(
                        '收件人：${request.to.join('、')}',
                        style: theme.textTheme.bodyMedium,
                      ),
                      if (request.cc.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        Text(
                          '抄送：${request.cc.join('、')}',
                          style: theme.textTheme.bodyMedium,
                        ),
                      ],
                      const SizedBox(height: 5),
                      Text(
                        '主题：${mailSubjectDisplay(request.subject)}',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (request.attachments.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        Text(
                          '附件：${request.attachments.length} 个',
                          style: theme.textTheme.bodyMedium,
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: colors.errorContainer.withValues(alpha: .75),
                    borderRadius: BorderRadius.circular(
                      UbaaTheme.controlRadius,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        size: 18,
                        color: colors.onErrorContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '发送后不可撤回，请核对发件人、收件人与正文内容。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onErrorContainer,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 40),
                padding: const EdgeInsets.symmetric(horizontal: 18),
              ),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('确认发送'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    setState(() => _submitting = true);
    try {
      final outcome = await widget.access.service.send(
        bindingEpoch: _binding?.bindingEpoch ?? widget.bindingEpoch,
        request: request,
      );
      if (!mounted) return;
      widget.access.onMailboxMutated?.call();
      final copy = mailSendStatusCopy(outcome.status);
      if (outcome.status == MailSendStatus.sent) {
        UbaaFeedback.show(context, copy.label, kind: UbaaFeedbackKind.success);
        Navigator.of(context).pop(true);
        return;
      }
      setState(() => _submitting = false);
      await showDialog<void>(
        context: context,
        barrierDismissible: !copy.isUnknown,
        builder: (dialogContext) => AlertDialog(
          title: Text(copy.label),
          content: Text(copy.detail),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
      if (mounted) Navigator.of(context).pop(true);
    } on Object catch (error) {
      await _handlePotentialAuthFailure(error);
      if (!mounted) return;
      final issue = mailUiError(error, '发送邮件失败，请检查后重试');
      UbaaFeedback.showError(_toastContext, issue.message, issue);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Widget _buildHeaderCard(ThemeData theme, ColorScheme colors) {
    final addresses = _senderAddresses;
    final activeFrom = _effectiveFrom;
    final hasAddress = addresses.isNotEmpty || activeFrom != null;
    final multi = addresses.length >= 2;

    Widget labeledRow({
      required String label,
      required Widget child,
      Widget? trailing,
      CrossAxisAlignment crossAxisAlignment = CrossAxisAlignment.center,
    }) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: Row(
        crossAxisAlignment: crossAxisAlignment,
        children: [
          Padding(
            padding: EdgeInsets.only(
              top: crossAxisAlignment == CrossAxisAlignment.start ? 7 : 0,
            ),
            child: SizedBox(
              width: 56,
              child: Text(
                label,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
          Expanded(child: child),
          ?trailing,
        ],
      ),
    );

    const rowDivider = Divider(height: 1, indent: 14, endIndent: 14);

    return Card(
      key: const ValueKey('mail-compose-sender-bar'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (hasAddress && multi)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        '发件人',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        key: const ValueKey('mail-compose-manage-aliases'),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 30),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: _submitting ? null : _openAliasDialog,
                        icon: const Icon(Icons.tune_rounded, size: 15),
                        label: const Text('管理别名'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final address in addresses)
                        ChoiceChip(
                          key: ValueKey('mail-sender-chip-$address'),
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                          label: Text(address),
                          selected:
                              activeFrom?.toLowerCase() ==
                              address.toLowerCase(),
                          onSelected: _submitting
                              ? null
                              : (_) => setState(() => _selectedFrom = address),
                        ),
                    ],
                  ),
                ],
              ),
            )
          else if (hasAddress)
            labeledRow(
              label: '发件人',
              child: Text(
                activeFrom ?? addresses.first,
                key: const ValueKey('mail-sender-single'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                ),
              ),
              trailing: TextButton.icon(
                key: const ValueKey('mail-compose-manage-aliases'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: _submitting ? null : _openAliasDialog,
                icon: const Icon(Icons.add_rounded, size: 15),
                label: const Text('添加别名'),
              ),
            ),
          if (hasAddress) rowDivider,
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _fromName,
            builder: (context, value, _) => labeledRow(
              label: '发件名',
              child: TextField(
                key: const ValueKey('mail-compose-from-name'),
                controller: _fromName,
                enabled: !_submitting,
                textInputAction: TextInputAction.next,
                style: theme.textTheme.bodyMedium,
                decoration: InputDecoration(
                  isDense: true,
                  filled: false,
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                  hintText: '可选，留空仅显示邮箱地址',
                  hintStyle: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant.withValues(alpha: .72),
                  ),
                ),
              ),
              trailing: value.text.isEmpty
                  ? null
                  : IconButton(
                      key: const ValueKey('mail-compose-from-name-clear'),
                      tooltip: '清空发件人名称',
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 28,
                        minHeight: 28,
                      ),
                      onPressed: _submitting ? null : _fromName.clear,
                      icon: Icon(
                        Icons.close_rounded,
                        size: 16,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
            ),
          ),
          rowDivider,
          labeledRow(
            label: '收件人',
            child: TextField(
              key: const ValueKey('mail-compose-to'),
              controller: _to,
              enabled: !_submitting,
              keyboardType: TextInputType.emailAddress,
              textInputAction: TextInputAction.next,
              style: theme.textTheme.bodyMedium,
              decoration: InputDecoration(
                isDense: true,
                filled: false,
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 8),
                hintText: '多个地址可用逗号或分号分隔',
                hintStyle: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant.withValues(alpha: .72),
                ),
              ),
            ),
            trailing: _showCc
                ? null
                : TextButton(
                    key: const ValueKey('mail-toggle-cc'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 30),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: _submitting
                        ? null
                        : () => setState(() => _showCc = true),
                    child: const Text('抄送'),
                  ),
          ),
          if (_showCc) ...[
            rowDivider,
            labeledRow(
              label: '抄送',
              child: TextField(
                key: const ValueKey('mail-compose-cc'),
                controller: _cc,
                enabled: !_submitting,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.next,
                style: theme.textTheme.bodyMedium,
                decoration: InputDecoration(
                  isDense: true,
                  filled: false,
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                  hintText: '可选，多个地址可用逗号分隔',
                  hintStyle: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant.withValues(alpha: .72),
                  ),
                ),
              ),
            ),
          ],
          rowDivider,
          labeledRow(
            label: '主题',
            child: TextField(
              key: const ValueKey('mail-compose-subject'),
              controller: _subject,
              enabled: !_submitting,
              textInputAction: TextInputAction.next,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w500,
              ),
              decoration: InputDecoration(
                isDense: true,
                filled: false,
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 8),
                hintText: '输入邮件主题',
                hintStyle: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant.withValues(alpha: .72),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final totalBytes = _totalRawBytes;
    final overWarn = totalBytes > mailRawAttachmentWarnBytes;
    return UiSubPageScaffold(
      topFeedbackHost: true,
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          TextButton(
            key: const ValueKey('mail-save-draft'),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 36),
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            onPressed: _submitting ? null : _saveDraft,
            child: const Text('存草稿'),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              key: const ValueKey('mail-send'),
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 36),
                padding: const EdgeInsets.symmetric(horizontal: 14),
              ),
              onPressed: _submitting ? null : _confirmAndSend,
              icon: _submitting
                  ? LoadingGlyph(dimension: 14, color: colors.onPrimary)
                  : const Icon(Icons.send_rounded, size: 15),
              label: const Text('发送'),
            ),
          ),
        ],
      ),
      maxWidth: UbaaTheme.pageMaxWidth,
      body: Builder(
        builder: (bodyContext) {
          _feedbackContext = bodyContext;
          return ListView(
            padding: UbaaTheme.pageInsets(context, top: 12, bottom: 28),
            children: [
              if (widget.isEditingDraft)
                Container(
                  key: const ValueKey('mail-draft-continue-notice'),
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: colors.secondaryContainer.withValues(alpha: .65),
                    borderRadius: BorderRadius.circular(
                      UbaaTheme.controlRadius,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.drafts_outlined,
                        size: 18,
                        color: colors.onSecondaryContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '继续编辑草稿：保存时将另存为新草稿，原草稿将保留。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSecondaryContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              _buildHeaderCard(theme, colors),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                  child: TextField(
                    key: const ValueKey('mail-compose-body'),
                    controller: _body,
                    enabled: !_submitting,
                    minLines: 10,
                    maxLines: null,
                    keyboardType: TextInputType.multiline,
                    style: theme.textTheme.bodyMedium?.copyWith(height: 1.6),
                    decoration: InputDecoration(
                      filled: false,
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                      hintText: '输入邮件正文…',
                      hintStyle: theme.textTheme.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant.withValues(alpha: .72),
                      ),
                    ),
                  ),
                ),
              ),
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
                    '附件（${_attachments.length}）',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (totalBytes > 0) ...[
                    const SizedBox(width: 8),
                    Text(
                      '约 ${formatByteSize(totalBytes)}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: overWarn
                            ? UbaaTheme.warning(colors)
                            : colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const Spacer(),
                  if (widget.access.pickAttachmentFile != null)
                    FilledButton.tonalIcon(
                      key: const ValueKey('mail-add-attachment'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 36),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                      ),
                      onPressed: _submitting || _pickingAttachment
                          ? null
                          : _pickAttachment,
                      icon: const Icon(Icons.attach_file_rounded, size: 16),
                      label: Text(_pickingAttachment ? '选择中…' : '添加附件'),
                    ),
                ],
              ),
              if (overWarn) ...[
                const SizedBox(height: 8),
                Container(
                  key: const ValueKey('mail-attachment-size-warning'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: colors.errorContainer.withValues(alpha: .65),
                    borderRadius: BorderRadius.circular(
                      UbaaTheme.controlRadius,
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Icon(
                          Icons.warning_amber_rounded,
                          size: 17,
                          color: colors.onErrorContainer,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '附件原始体积已超过 14 MiB，MIME 编码后可能超出北航邮箱 19 MiB 限制，发送时由核心最终校验。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onErrorContainer,
                            height: 1.45,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (_attachments.isNotEmpty) ...[
                const SizedBox(height: 8),
                for (final (index, item) in _attachments.indexed)
                  DecoratedBox(
                    decoration: UbaaTheme.groupedRowDecoration(
                      colors,
                      first: index == 0,
                      last: index == _attachments.length - 1,
                    ),
                    child: ListTile(
                      contentPadding: const EdgeInsets.fromLTRB(14, 2, 6, 2),
                      leading: UiFileTypeIcon(
                        name: item.attachment.filename,
                        size: 36,
                      ),
                      title: Text(
                        item.attachment.filename,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      subtitle: item.sizeBytes != null
                          ? Text(
                              formatByteSize(item.sizeBytes!),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            )
                          : null,
                      trailing: IconButton(
                        key: ValueKey('mail-remove-attachment-$index'),
                        tooltip: '移除附件',
                        onPressed: _submitting
                            ? null
                            : () => _removeAttachment(index),
                        icon: const Icon(Icons.close_rounded, size: 18),
                      ),
                    ),
                  ),
              ],
            ],
          );
        },
      ),
    );
  }
}
