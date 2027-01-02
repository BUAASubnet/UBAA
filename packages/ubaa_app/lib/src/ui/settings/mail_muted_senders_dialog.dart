import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../shared/dialogs/sheet.dart' show UiSheetBody, showUiSheet;
import '../shared/loading.dart' show LoadingGlyph;
import '../theme.dart';

/// 打开「发件人免打扰」管理面板（窄屏底部弹出，宽屏居中对话框）。
Future<void> showMailMutedSendersDialog(
  BuildContext context, {
  required NotificationAccess access,
}) => showUiSheet<void>(
  context,
  dialogWidth: 460,
  builder: (_) => MailMutedSendersDialog(access: access),
);

/// 管理不推送新邮件提醒的发件人地址列表。
class MailMutedSendersDialog extends StatefulWidget {
  const MailMutedSendersDialog({super.key, required this.access});

  final NotificationAccess access;

  @override
  State<MailMutedSendersDialog> createState() => _MailMutedSendersDialogState();
}

class _MailMutedSendersDialogState extends State<MailMutedSendersDialog> {
  static const _maxMutedSenders = 200;

  final TextEditingController _input = TextEditingController();
  bool _adding = false;
  String? _removingAddress;
  String? _errorMessage;

  bool get _busy => _adding || _removingAddress != null;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _addSender() async {
    if (_busy) return;
    final normalized = normalizeMutedSenderAddress(_input.text);
    if (normalized == null) {
      setState(() => _errorMessage = '请输入有效的邮箱地址');
      return;
    }
    final current = widget.access.mailMutedSenders;
    if (current.contains(normalized)) {
      setState(() => _errorMessage = '该发件人已在免打扰名单中');
      return;
    }
    if (current.length >= _maxMutedSenders) {
      setState(() => _errorMessage = '最多可屏蔽 $_maxMutedSenders 个发件人');
      return;
    }
    setState(() {
      _adding = true;
      _errorMessage = null;
    });
    try {
      final added = await widget.access.muteMailSender(normalized);
      if (!mounted) return;
      if (!added) {
        setState(() => _errorMessage = '最多可屏蔽 $_maxMutedSenders 个发件人');
        return;
      }
      _input.clear();
    } on Object {
      if (!mounted) return;
      setState(() => _errorMessage = '保存失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _removeSender(String address) async {
    if (_busy) return;
    setState(() {
      _removingAddress = address;
      _errorMessage = null;
    });
    try {
      await widget.access.unmuteMailSender(address);
    } on Object {
      if (!mounted) return;
      setState(() => _errorMessage = '取消屏蔽失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _removingAddress = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return ValueListenableBuilder<NotificationState>(
      valueListenable: widget.access.state,
      builder: (context, state, _) {
        final senders = state.mailMutedSenders;
        return UiSheetBody(
          key: const ValueKey('mail-muted-senders-dialog'),
          title: '发件人免打扰',
          subtitle: '屏蔽后不再推送这些发件人的新邮件提醒，邮件本身仍正常接收',
          actions: [
            OutlinedButton(
              key: const ValueKey('mail-muted-done'),
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
              child: const Text('完成'),
            ),
          ],
          children: [
            if (senders.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 192),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: senders.length,
                  itemBuilder: (context, index) {
                    final address = senders[index];
                    return DecoratedBox(
                      decoration: UbaaTheme.groupedRowDecoration(
                        colors,
                        first: index == 0,
                        last: index == senders.length - 1,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                        child: Row(
                          children: [
                            Icon(
                              Icons.notifications_off_outlined,
                              size: 18,
                              color: colors.onSurfaceVariant,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                address,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium,
                              ),
                            ),
                            if (_removingAddress == address)
                              const Padding(
                                padding: EdgeInsets.all(8),
                                child: LoadingGlyph(dimension: 16),
                              )
                            else
                              IconButton(
                                key: ValueKey('mail-muted-remove-$address'),
                                tooltip: '取消屏蔽',
                                visualDensity: VisualDensity.compact,
                                onPressed: _busy
                                    ? null
                                    : () => unawaited(_removeSender(address)),
                                icon: Icon(
                                  Icons.close_rounded,
                                  size: 18,
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.only(top: 4, left: 2),
                child: Text(
                  '暂未屏蔽任何发件人，可在下方输入邮箱地址添加。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('mail-muted-input'),
              controller: _input,
              enabled: !_busy,
              keyboardType: TextInputType.emailAddress,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => unawaited(_addSender()),
              decoration: const InputDecoration(
                labelText: '添加发件人邮箱',
                hintText: '例如 noreply@example.com',
                prefixIcon: Icon(Icons.mail_outline_rounded, size: 18),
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
                      key: const ValueKey('mail-muted-error'),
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
              key: const ValueKey('mail-muted-add'),
              style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
              onPressed: _busy ? null : () => unawaited(_addSender()),
              icon: _adding
                  ? const LoadingGlyph(dimension: 15)
                  : const Icon(Icons.add_rounded, size: 18),
              label: const Text('添加'),
            ),
          ],
        );
      },
    );
  }
}
