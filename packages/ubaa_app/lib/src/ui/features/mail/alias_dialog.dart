import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../shared/feedback.dart' show UbaaFeedback, UbaaFeedbackKind;
import '../../shared/loading.dart' show LoadingGlyph;
import '../../theme.dart';
import 'access.dart';
import 'format.dart';

/// 打开「管理发件邮箱（学号 / 别名）」弹窗。
///
/// 使用本机已保存的同一把专用密码验证北航邮箱别名，无需重登网页；
/// 验证失败明确报错且绝不解绑主邮箱。
Future<MailBindingStatus?> showMailAliasDialog(
  BuildContext context, {
  required MailAccess access,
  required MailBindingStatus binding,
  ValueChanged<MailBindingStatus>? onChanged,
}) => showDialog<MailBindingStatus>(
  context: context,
  builder: (_) =>
      MailAliasDialog(access: access, binding: binding, onChanged: onChanged),
);

/// 管理已验证发件邮箱（主邮箱 + 别名）对话框。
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
    return AlertDialog(
      key: const ValueKey('mail-alias-dialog'),
      title: const Text('管理发件邮箱'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '将使用本机已保存的同一把客户端专用密码验证别名，无需重新登录网页或生成新密码。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              if (primaryEmail.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: UbaaTheme.insetFill(colors),
                    borderRadius: BorderRadius.circular(
                      UbaaTheme.controlRadius,
                    ),
                    border: Border.all(
                      color: colors.outlineVariant.withValues(alpha: .6),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          primaryEmail,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colors.primaryContainer,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '主邮箱',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onPrimaryContainer,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              if (_binding.aliases.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text(
                    '暂未添加发件别名',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                )
              else
                for (final alias in _binding.aliases)
                  Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                    decoration: BoxDecoration(
                      color: UbaaTheme.insetFill(colors),
                      borderRadius: BorderRadius.circular(
                        UbaaTheme.controlRadius,
                      ),
                      border: Border.all(
                        color: colors.outlineVariant.withValues(alpha: .5),
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(alias, style: theme.textTheme.bodyMedium),
                        ),
                        if (_removingAlias == alias)
                          const Padding(
                            padding: EdgeInsets.all(8),
                            child: LoadingGlyph(dimension: 16),
                          )
                        else
                          IconButton(
                            key: ValueKey('mail-alias-remove-$alias'),
                            tooltip: '移除别名',
                            visualDensity: VisualDensity.compact,
                            onPressed: _busy ? null : () => _removeAlias(alias),
                            icon: const Icon(Icons.close, size: 18),
                          ),
                      ],
                    ),
                  ),
              const SizedBox(height: 10),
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
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              if (_errorMessage case final error?) ...[
                const SizedBox(height: 8),
                Text(
                  error,
                  key: const ValueKey('mail-alias-error'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.error,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              FilledButton.tonalIcon(
                key: const ValueKey('mail-alias-add'),
                onPressed: _busy ? null : _addAlias,
                icon: _adding
                    ? const LoadingGlyph(dimension: 15)
                    : const Icon(Icons.add_rounded, size: 18),
                label: Text(_adding ? '正在验证并添加…' : '验证并添加'),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('mail-alias-done'),
          onPressed: _busy ? null : () => Navigator.of(context).pop(_binding),
          child: const Text('完成'),
        ),
      ],
    );
  }
}
