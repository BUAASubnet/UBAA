import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/tag.dart';
import '../../shared/dialogs/sheet.dart' show UiSheetBody, showUiSheet;
import '../../shared/feedback.dart' show UbaaFeedback, UbaaFeedbackKind;
import '../../shared/loading.dart' show LoadingGlyph;
import '../../theme.dart';
import 'access.dart';
import 'format.dart';

/// 打开「管理发件邮箱（学号 / 别名）」面板（窄屏底部弹出，宽屏居中对话框）。
///
/// 使用本机已保存的同一把专用密码验证北航邮箱别名，无需重登网页；
/// 验证失败明确报错且绝不解绑主邮箱。
Future<MailBindingStatus?> showMailAliasDialog(
  BuildContext context, {
  required MailAccess access,
  required MailBindingStatus binding,
  ValueChanged<MailBindingStatus>? onChanged,
}) => showUiSheet<MailBindingStatus>(
  context,
  dialogWidth: 460,
  builder: (_) =>
      MailAliasDialog(access: access, binding: binding, onChanged: onChanged),
);

/// 管理已验证发件邮箱（主邮箱 + 别名）面板。
class MailAliasDialog extends StatefulWidget {
  const MailAliasDialog({
    super.key,
    required this.access,
    required this.binding,
    this.onChanged,
  });

  final MailAccess access;
  final MailBindingStatus binding;
  final ValueChanged<MailBindingStatus>? onChanged;

  @override
  State<MailAliasDialog> createState() => _MailAliasDialogState();
}

class _MailAliasDialogState extends State<MailAliasDialog> {
  final TextEditingController _input = TextEditingController();
  late MailBindingStatus _binding = widget.binding;
  bool _adding = false;
  String? _removingAlias;
  String? _errorMessage;

  bool get _busy => _adding || _removingAlias != null;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _addAlias() async {
    if (_busy) return;
    final normalized = normalizeBuaaMailAddress(_input.text);
    if (normalized == null) {
      setState(() => _errorMessage = '请输入有效的北航邮箱别名（可省略 @buaa.edu.cn）');
      return;
    }
    final normalizedLower = normalized.toLowerCase();
    if (_binding.email?.trim().toLowerCase() == normalizedLower) {
      setState(() => _errorMessage = '该地址已是当前主邮箱');
      return;
    }
    if (_binding.aliases.any(
      (item) => item.trim().toLowerCase() == normalizedLower,
    )) {
      setState(() => _errorMessage = '该别名已在发件列表中');
      return;
    }
    setState(() {
      _adding = true;
      _errorMessage = null;
    });
    try {
      final updated = await widget.access.addAlias(normalized);
      if (!mounted) return;
      _input.clear();
      setState(() => _binding = updated);
      widget.onChanged?.call(updated);
      UbaaFeedback.show(
        context,
        '已添加发件别名：$normalized',
        kind: UbaaFeedbackKind.success,
      );
    } on Object catch (error) {
      if (!mounted) return;
      final issue = mailUiError(error, '验证别名失败，请确认该别名属于当前北航邮箱且网络直连可达');
      setState(() => _errorMessage = issue.message);
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _removeAlias(String alias) async {
    if (_busy) return;
    setState(() {
      _removingAlias = alias;
      _errorMessage = null;
    });
    try {
      final updated = await widget.access.removeAlias(alias);
      if (!mounted) return;
      setState(() => _binding = updated);
      widget.onChanged?.call(updated);
    } on Object catch (error) {
      if (!mounted) return;
      final issue = mailUiError(error, '移除别名失败，请稍后重试');
      setState(() => _errorMessage = issue.message);
    } finally {
      if (mounted) setState(() => _removingAlias = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final primaryEmail = _binding.email?.trim() ?? '';
    final entries = <({String address, bool primary})>[
      if (primaryEmail.isNotEmpty) (address: primaryEmail, primary: true),
      for (final alias in _binding.aliases) (address: alias, primary: false),
    ];

    return UiSheetBody(
      key: const ValueKey('mail-alias-dialog'),
      title: '管理发件邮箱',
      subtitle: '沿用当前专用密码直接验证别名，无需重新登录网页',
      actions: [
        OutlinedButton(
          key: const ValueKey('mail-alias-done'),
          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
          onPressed: _busy ? null : () => Navigator.of(context).pop(_binding),
          child: const Text('完成'),
        ),
      ],
      children: [
        if (entries.isNotEmpty)
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (index, entry) in entries.indexed)
                DecoratedBox(
                  decoration: UbaaTheme.groupedRowDecoration(
                    colors,
                    first: index == 0,
                    last: index == entries.length - 1,
                  ),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      14,
                      entry.primary ? 12 : 6,
                      entry.primary ? 14 : 6,
                      entry.primary ? 12 : 6,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          entry.primary
                              ? Icons.mail_outline_rounded
                              : Icons.alternate_email_rounded,
                          size: 18,
                          color: entry.primary
                              ? colors.primary
                              : colors.onSurfaceVariant,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            entry.address,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: entry.primary
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (entry.primary)
                          const UiTag('主邮箱', tone: UiTagTone.primary)
                        else if (_removingAlias == entry.address)
                          const Padding(
                            padding: EdgeInsets.all(8),
                            child: LoadingGlyph(dimension: 16),
                          )
                        else
                          IconButton(
                            key: ValueKey('mail-alias-remove-${entry.address}'),
                            tooltip: '移除别名',
                            visualDensity: VisualDensity.compact,
                            onPressed: _busy
                                ? null
                                : () => _removeAlias(entry.address),
                            icon: Icon(
                              Icons.close_rounded,
                              size: 18,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        if (_binding.aliases.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8, left: 2),
            child: Text(
              '暂未添加发件别名，可在下方输入同账号北航别名地址。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
        const SizedBox(height: 16),
        Text(
          '添加新别名',
          style: theme.textTheme.labelLarge?.copyWith(
            color: colors.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('mail-alias-input'),
          controller: _input,
          enabled: !_busy,
          keyboardType: TextInputType.emailAddress,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _addAlias(),
          decoration: const InputDecoration(
            labelText: '添加邮箱别名',
            hintText: '输入别名，可省略 @buaa.edu.cn',
            prefixIcon: Icon(Icons.alternate_email_rounded, size: 18),
            isDense: true,
          ),
        ),
        if (_errorMessage case final error?) ...[
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  Icons.error_outline_rounded,
                  size: 15,
                  color: colors.error,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  error,
                  key: const ValueKey('mail-alias-error'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.error,
                  ),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        FilledButton.tonalIcon(
          key: const ValueKey('mail-alias-add'),
          style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
          onPressed: _busy ? null : _addAlias,
          icon: _adding
              ? const LoadingGlyph(dimension: 15)
              : const Icon(Icons.add_rounded, size: 18),
          label: Text(_adding ? '正在验证并添加…' : '验证并添加'),
        ),
      ],
    );
  }
}
