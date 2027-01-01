import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/services/cloud_sync.dart';

import '../../shared/feedback.dart';
import '../../shared/loading.dart' show LoadingGlyph;
import '../../theme.dart' show UbaaTheme;
import 'format.dart';

enum CloudSyncEnableResult { full, basicOnly }

/// 一步开启云端同步引导弹窗（中性确认风格，绝不使用红色危险弹窗）。
Future<CloudSyncEnableResult?> showCloudSyncEnableDialog(
  BuildContext context, {
  required CloudSyncService service,
  bool onlySetPassphrase = false,
}) => showDialog<CloudSyncEnableResult>(
  context: context,
  builder: (_) => _EnableCloudSyncDialog(
    service: service,
    onlySetPassphrase: onlySetPassphrase,
  ),
);

class _EnableCloudSyncDialog extends StatefulWidget {
  const _EnableCloudSyncDialog({
    required this.service,
    required this.onlySetPassphrase,
  });

  final CloudSyncService service;
  final bool onlySetPassphrase;

  @override
  State<_EnableCloudSyncDialog> createState() => _EnableCloudSyncDialogState();
}

class _EnableCloudSyncDialogState extends State<_EnableCloudSyncDialog> {
  final _passphrase = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _passphrase.dispose();
    super.dispose();
  }

  Future<void> _generateAndCopy() async {
    final code = widget.service.generateRecoveryPassphrase();
    setState(() {
      _passphrase.text = code;
      _obscure = false;
      _error = null;
    });
    await Clipboard.setData(ClipboardData(text: code));
    if (!mounted) return;
    UbaaFeedback.show(
      context,
      '已生成并复制随机恢复码，请妥善保存',
      kind: UbaaFeedbackKind.success,
    );
  }

  Future<void> _confirmFull() async {
    final value = _passphrase.text.trim();
    if (value.isEmpty) {
      setState(() => _error = '请输入同步口令，或点下方生成随机恢复码');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.service.enableCloudSync(passphrase: value);
      if (mounted) Navigator.pop(context, CloudSyncEnableResult.full);
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = cloudSyncErrorMessage(error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmBasicOnly() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.service.enableBasicCloudSyncOnly();
      if (mounted) Navigator.pop(context, CloudSyncEnableResult.basicOnly);
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = cloudSyncErrorMessage(error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return AlertDialog(
      title: Text(widget.onlySetPassphrase ? '设置同步口令' : '开启云端同步'),
      content: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.onlySetPassphrase
                    ? '设置 1 个同步口令，即可开启 AI 记忆、对话历史、模型密钥、邮箱专用密码、研讨室信息与已导入课表的端到端加密同步。'
                    : '通过个人北航云盘 UBAA/ 目录（校内校外默认直连）自动同步你的全部数据。设置 1 个同步口令，敏感内容将在本机端到端加密后上传。',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                key: const ValueKey('cloud-sync-passphrase-input'),
                controller: _passphrase,
                enabled: !_busy,
                obscureText: _obscure,
                autofocus: true,
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
                onSubmitted: (_) {
                  if (!_busy) _confirmFull();
                },
                decoration: InputDecoration(
                  labelText: '同步口令',
                  hintText: '输入或生成随机恢复码',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    tooltip: _obscure ? '显示口令' : '隐藏口令',
                    onPressed: () => setState(() => _obscure = !_obscure),
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const ValueKey('cloud-sync-generate-passphrase'),
                  onPressed: _busy ? null : _generateAndCopy,
                  icon: const Icon(Icons.key_outlined, size: 18),
                  label: const Text('生成随机恢复码并复制'),
                ),
              ),
              if (_error case final error?) ...[
                const SizedBox(height: 6),
                Text(
                  error,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.error,
                  ),
                ),
              ],
              if (!widget.onlySetPassphrase) ...[
                const SizedBox(height: 12),
                const Divider(height: 1),
                const SizedBox(height: 8),
                TextButton(
                  key: const ValueKey('cloud-sync-basic-only'),
                  onPressed: _busy ? null : _confirmBasicOnly,
                  child: const Text('暂不设口令，仅同步日程与基础偏好'),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('cloud-sync-confirm-enable'),
          onPressed: _busy ? null : _confirmFull,
          child: _busy
              ? LoadingGlyph(dimension: 16, color: colors.onPrimary)
              : Text(widget.onlySetPassphrase ? '确认开启全部同步' : '开启并同步全部'),
        ),
      ],
    );
  }
}

/// 解锁同步保险库弹窗；遇到多分支 `vaultIds` 时支持选择保留哪一分支。
Future<bool> showCloudSyncUnlockDialog(
  BuildContext context, {
  required CloudSyncService service,
  List<String> initialVaultIds = const [],
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _UnlockVaultDialog(
        service: service,
        initialVaultIds: initialVaultIds,
      ),
    ) ==
    true;

class _UnlockVaultDialog extends StatefulWidget {
  const _UnlockVaultDialog({
    required this.service,
    required this.initialVaultIds,
  });

  final CloudSyncService service;
  final List<String> initialVaultIds;

  @override
  State<_UnlockVaultDialog> createState() => _UnlockVaultDialogState();
}

class _UnlockVaultDialogState extends State<_UnlockVaultDialog> {
  final _passphrase = TextEditingController();
  late List<String> _vaultIds = List.of(widget.initialVaultIds);
  String? _selectedVaultId;
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (_vaultIds.isNotEmpty) _selectedVaultId = _vaultIds.first;
  }

  @override
  void dispose() {
    _passphrase.dispose();
    super.dispose();
  }

  Future<void> _unlock() async {
    final value = _passphrase.text.trim();
    if (value.isEmpty) {
      setState(() => _error = '请输入同步口令');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.service.unlockVault(value, vaultId: _selectedVaultId);
      if (mounted) Navigator.pop(context, true);
    } on CloudSyncError catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        if (error.vaultIds.isNotEmpty) {
          _vaultIds = error.vaultIds;
          if (_selectedVaultId == null ||
              !_vaultIds.contains(_selectedVaultId)) {
            _selectedVaultId = _vaultIds.first;
          }
        }
      });
    } on Object catch (error) {
      if (mounted) setState(() => _error = cloudSyncErrorMessage(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return AlertDialog(
      title: const Text('解锁同步口令'),
      content: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '输入同步口令以解锁本机的 AI 记忆、对话历史、模型密钥与邮箱专用密码同步。',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              if (_vaultIds.length > 1) ...[
                const SizedBox(height: 12),
                Text(
                  '检测到多个加密分支，请选择要保留的一份：',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: UbaaTheme.warning(colors),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final (i, id) in _vaultIds.indexed)
                      ChoiceChip(
                        key: ValueKey('cloud-sync-vault-branch-$id'),
                        label: Text(
                          '分支 ${i + 1} (${id.length > 8 ? id.substring(0, 8) : id})',
                        ),
                        selected: _selectedVaultId == id,
                        onSelected: _busy
                            ? null
                            : (_) => setState(() => _selectedVaultId = id),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 14),
              TextField(
                key: const ValueKey('cloud-sync-unlock-input'),
                controller: _passphrase,
                enabled: !_busy,
                obscureText: _obscure,
                autofocus: true,
                onSubmitted: (_) {
                  if (!_busy) _unlock();
                },
                decoration: InputDecoration(
                  labelText: '同步口令',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    tooltip: _obscure ? '显示口令' : '隐藏口令',
                    onPressed: () => setState(() => _obscure = !_obscure),
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                  ),
                ),
              ),
              if (_error case final error?) ...[
                const SizedBox(height: 8),
                Text(
                  error,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('cloud-sync-unlock-confirm'),
          onPressed: _busy ? null : _unlock,
          child: _busy
              ? LoadingGlyph(dimension: 16, color: colors.onPrimary)
              : const Text('解锁'),
        ),
      ],
    );
  }
}

/// 修改同步口令弹窗（仅重包密钥信封，不重写历史加密块）。
Future<bool> showCloudSyncChangePassphraseDialog(
  BuildContext context, {
  required CloudSyncService service,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _ChangePassphraseDialog(service: service),
    ) ==
    true;

class _ChangePassphraseDialog extends StatefulWidget {
  const _ChangePassphraseDialog({required this.service});
  final CloudSyncService service;

  @override
  State<_ChangePassphraseDialog> createState() =>
      _ChangePassphraseDialogState();
}

class _ChangePassphraseDialogState extends State<_ChangePassphraseDialog> {
  final _passphrase = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _passphrase.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final value = _passphrase.text.trim();
    if (value.isEmpty) {
      setState(() => _error = '请输入新口令');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.service.changePassphrase(value);
      if (mounted) Navigator.pop(context, true);
    } on Object catch (error) {
      if (mounted) setState(() => _error = cloudSyncErrorMessage(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('修改同步口令'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '修改后仅更新密钥信封，不会重新上传历史对话与记忆。其他设备下次同步时需输入新口令。',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('cloud-sync-new-passphrase-input'),
          controller: _passphrase,
          enabled: !_busy,
          obscureText: _obscure,
          autofocus: true,
          decoration: InputDecoration(
            labelText: '新同步口令',
            border: const OutlineInputBorder(),
            suffixIcon: IconButton(
              onPressed: () => setState(() => _obscure = !_obscure),
              icon: Icon(
                _obscure
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _busy
                ? null
                : () async {
                    final code = widget.service.generateRecoveryPassphrase();
                    setState(() {
                      _passphrase.text = code;
                      _obscure = false;
                      _error = null;
                    });
                    await Clipboard.setData(ClipboardData(text: code));
                  },
            icon: const Icon(Icons.key_outlined, size: 18),
            label: const Text('生成随机恢复码并复制'),
          ),
        ),
        if (_error case final error?)
          Text(
            error,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.error,
            ),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context, false),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: _busy ? null : _submit,
        child: _busy ? const LoadingGlyph(dimension: 16) : const Text('保存新口令'),
      ),
    ],
  );
}

/// 忘记口令 → 重置加密同步。
Future<bool> showCloudSyncResetVaultDialog(
  BuildContext context, {
  required CloudSyncService service,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _ResetVaultDialog(service: service),
    ) ==
    true;

class _ResetVaultDialog extends StatefulWidget {
  const _ResetVaultDialog({required this.service});
  final CloudSyncService service;

  @override
  State<_ResetVaultDialog> createState() => _ResetVaultDialogState();
}

class _ResetVaultDialogState extends State<_ResetVaultDialog> {
  final _passphrase = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _passphrase.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final value = _passphrase.text.trim();
    if (value.isEmpty) {
      setState(() => _error = '请设置新的同步口令');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.service.resetVault(value);
      if (mounted) Navigator.pop(context, true);
    } on Object catch (error) {
      if (mounted) setState(() => _error = cloudSyncErrorMessage(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('重置加密同步'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '忘记旧口令时，可用当前设备的明文数据创建全新的加密同步库。旧加密副本将不再解密，日程与基础偏好不受影响。',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('cloud-sync-reset-passphrase-input'),
            controller: _passphrase,
            enabled: !_busy,
            obscureText: _obscure,
            autofocus: true,
            onSubmitted: (_) {
              if (!_busy) _submit();
            },
            decoration: InputDecoration(
              labelText: '新的同步口令',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                tooltip: _obscure ? '显示口令' : '隐藏口令',
                onPressed: () => setState(() => _obscure = !_obscure),
                icon: Icon(
                  _obscure
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy
                  ? null
                  : () async {
                      final code = widget.service.generateRecoveryPassphrase();
                      setState(() {
                        _passphrase.text = code;
                        _obscure = false;
                        _error = null;
                      });
                      await Clipboard.setData(ClipboardData(text: code));
                    },
              icon: const Icon(Icons.key_outlined, size: 18),
              label: const Text('生成随机恢复码并复制'),
            ),
          ),
          if (_error case final error?) ...[
            const SizedBox(height: 8),
            Text(
              error,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: colors.error),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('cloud-sync-reset-confirm'),
          onPressed: _busy ? null : _submit,
          child: _busy ? const LoadingGlyph(dimension: 16) : const Text('确认重置'),
        ),
      ],
    );
  }
}

/// 停用云端同步确认弹窗（中性选项，默认保留本机与云端数据）。
Future<bool> showCloudSyncDisableDialog(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('停用云端同步？'),
        content: const Text('仅在本机停用，保留本机与云端数据。之后可随时重新开启。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('cloud-sync-disable-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('停用同步'),
          ),
        ],
      ),
    ) ==
    true;
