import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'chat_markdown.dart';
import '../../shared/dialogs/confirmation.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../theme.dart';

class AiSyncPage extends StatefulWidget {
  const AiSyncPage({
    required this.service,
    required this.clearLocalData,
    this.onClearing,
    this.onSync,
    required this.generation,
    super.key,
  });
  final AiSyncService service;
  final Future<void> Function() clearLocalData;
  final VoidCallback? onClearing;
  final VoidCallback? onSync;
  final ValueListenable<int> generation;
  @override
  State<AiSyncPage> createState() => _AiSyncPageState();
}

class _AiSyncPageState extends State<AiSyncPage> {
  AiSyncState? _state;
  String? _message;
  bool _busy = false;
  bool _failed = false;
  bool get _current => mounted && ModalRoute.isCurrentOf(context) == true;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run([Future<String> Function()? operation]) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
      _failed = false;
    });
    String? message;
    var failed = false;
    AiSyncState? state;
    try {
      message = await operation?.call();
    } on Object catch (e) {
      failed = true;
      message = e is AiException ? e.message : '操作未完成，请检查当前账号和云盘。';
    }
    if (!mounted) return;
    try {
      state = await widget.service.state();
    } on Object catch (e) {
      failed = true;
      message ??= e is AiException ? e.message : '无法读取同步状态。';
    }
    if (!mounted) return;
    setState(() {
      _state = state;
      _busy = false;
      _message = message;
      _failed = failed;
    });
  }

  Future<void> _confirm(
    String title,
    String details,
    String action,
    Future<String> Function() work, {
    bool danger = true,
  }) async {
    final agreed = await showDialog<bool>(
      context: context,
      builder: (context) => UiScopeBoundary(
        generation: widget.generation,
        child: AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(details),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              style: danger ? uiDangerButtonStyle(context) : null,
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        ),
      ),
    );
    if (agreed == true && _current) await _run(work);
  }

  Future<void> _enable(bool recover) async {
    final code = await showDialog<String>(
      context: context,
      builder: (context) => UiScopeBoundary(
        generation: widget.generation,
        child: _SetupDialog(
          recover: recover,
          replace: recover && _state?.hasKey == true,
        ),
      ),
    );
    if (code == null || !_current) return;
    await _run(() async {
      await widget.service.enableConfirmed(recoveryCode: recover ? code : null);
      return '已启用。请点“手动同步”合并对话和记忆。';
    });
  }

  Future<void> _showCode() => _confirm(
    '查看恢复码？',
    '恢复码就是密钥。请在私密环境中查看并妥善保管，勿发送给模型或他人。丢失所有设备和恢复码后无法解密。',
    '查看',
    () async {
      final code = await widget.service.recoveryCode();
      if (mounted && _current) {
        await showDialog<void>(
          context: context,
          builder: (context) => UiScopeBoundary(
            generation: widget.generation,
            child: _RecoveryDialog(code: code),
          ),
        );
      }
      return '恢复码仅用于同一账号的其他设备。';
    },
    danger: false,
  );

  Future<void> _clear(bool remote) => _confirm(
    remote ? '清除本机和云端？' : '仅清除本机？',
    remote
        ? '删除本账号的本机对话和个人记忆，保留模型配置和密钥。在北航云盘发布删除记录，并将已核实的旧快照移入回收站。其他设备下次同步时会应用删除。即使云盘操作失败，本机内容也可能已删除。'
        : '停用本机同步并关闭个人记忆，删除本机对话、个人记忆、模型配置和 API 密钥。保留同步密钥，不改动云盘和其他设备。再次同步可下载已上传的记录。',
    remote ? '确认清除两端' : '确认仅清除本机',
    () async {
      if (remote) {
        try {
          widget.onClearing?.call();
          return await widget.service.run(clearConfirmed: true);
        } on AiException catch (e) {
          throw AiException('${e.message} 本机内容可能已删除，请分别核对两端。');
        }
      }
      widget.onClearing?.call();
      try {
        await widget.clearLocalData();
      } on Object {
        throw const AiException('本机 AI 数据未全部清除，请检查账号和安全存储。此操作不会删除云端内容。');
      }
      return '本机内容已清除，同步已停用。云盘内容未改动。';
    },
  );

  Future<void> _dismiss(String id) => _confirm(
    '已人工核对云盘？',
    '请先检查北航云盘 UBAA/ai_snapshots 和回收站。只有确认上次操作已结束、无法再自动核实时，才解除待核对状态。此操作不会重发请求、撤销写入或恢复已删数据。',
    '已核对，解除',
    () async {
      await widget.service.dismissPending(id);
      return '已解除待核对状态，未发起新写入。';
    },
  );

  Widget _action(
    String label,
    IconData icon,
    VoidCallback onTap, {
    String? hint,
  }) => ListTile(
    leading: Icon(icon),
    title: Text(label),
    subtitle: hint == null ? null : Text(hint),
    enabled: !_busy,
    onTap: _busy ? null : onTap,
  );

  Widget _disableTile() => _action(
    '停用同步',
    Icons.cloud_off_outlined,
    () => _run(() async {
      await widget.service.disable();
      return '已停用。本机密钥、对话、记忆和云端快照均保留。';
    }),
    hint: '保留本机数据、密钥和云端快照',
  );

  List<Widget> _actions(AiSyncState state) => [
    if (!state.enabled) ...[
      _action(
        '启用同步',
        Icons.cloud_outlined,
        () => _enable(false),
        hint: state.hasKey ? '使用本机保存的密钥' : '首次使用，仅在云端没有快照时建立新密钥',
      ),
      _action(
        '用恢复码启用',
        Icons.key_outlined,
        () => _enable(true),
        hint: '先在原设备手动同步并查看恢复码',
      ),
    ] else ...[
      if (!state.hasKey)
        const Text('本机缺少密钥。请停用后使用另一设备的恢复码启用。')
      else if (state.pendingId case final id?) ...[
        const Text('上次云盘写入结果未知。请先只读核对，不要重复提交。'),
        _action(
          '核对上次操作',
          Icons.search,
          () => _run(() => widget.service.checkPending(id)),
        ),
        _action('人工核对后解除', Icons.fact_check_outlined, () => _dismiss(id)),
      ] else ...[
        _action(
          '手动同步',
          Icons.sync,
          () => _run(() {
            // 合并可能先于上传完成，离开同步页后也不能继续使用旧对话的上下文。
            widget.onSync?.call();
            return widget.service.run();
          }),
          hint: '合并修改和删除记录，必要时上传加密快照。当前对话会关闭，可从历史重新打开',
        ),
        _action(
          '清除本机和云端',
          Icons.delete_outline,
          () => _clear(true),
          hint: '清除对话和个人记忆，其他设备下次同步时也将删除',
        ),
      ],
      _disableTile(),
    ],
    if (state.hasKey) _action('查看恢复码', Icons.key_outlined, _showCode),
    _action(
      '仅清除本机',
      Icons.phone_android,
      () => _clear(false),
      hint: '停用助手同步，保留同步密钥、云盘快照和其他设备数据',
    ),
  ];

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('助手加密同步')),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: EdgeInsets.all(
              UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width),
            ),
            children: [
              Text(switch (_state?.enabled) {
                true => '本机已启用',
                false => '本机未启用',
                null => '同步状态',
              }, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              const Text('仅手动同步当前账号的普通对话和个人记忆。使用北航云盘直连，与日程同步相互独立。'),
              if (_busy && _current) const LinearProgressIndicator(),
              if (_message case final message?)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    message,
                    style: TextStyle(
                      color: _failed
                          ? Theme.of(context).colorScheme.error
                          : null,
                    ),
                  ),
                ),
              if (_state case final state?)
                ..._actions(state)
              else if (!_busy) ...[
                TextButton(onPressed: _run, child: const Text('重新读取状态')),
                _disableTile(),
              ],
              const ExpansionTile(
                title: Text('两台设备首次同步冲突怎么办？'),
                children: [
                  Padding(
                    padding: EdgeInsets.all(12),
                    child: Text(
                      '1. 两台设备都先保管各自的恢复码，核对未决写入后停用同步。不要删除快照或清除本机数据。\n\n'
                      '2. 在北航云盘备份 UBAA/ai_snapshots 中的全部原件。若各有一份初始快照，将其中一份移到该目录外，保留文件名。\n\n'
                      '3. 在一台设备上用“启用同步”核实剩余快照。若密钥不符，再到另一台核实。两台都不匹配时停止操作并保留原件。\n\n'
                      '4. 在另一台设备用验证成功的恢复码启用。先在这台设备手动同步，再在原设备同步，核对两端记录。隔离的文件不会自动导入，请保留备份。',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _SetupDialog extends StatefulWidget {
  const _SetupDialog({required this.recover, required this.replace});
  final bool replace;
  final bool recover;
  @override
  State<_SetupDialog> createState() => _SetupDialogState();
}

class _SetupDialogState extends State<_SetupDialog> {
  final _code = TextEditingController();
  bool _backedUp = false;
  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('同意启用助手同步？'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text(
          '同意后先只读核实当前账号的北航云盘。手动同步会在本机加密普通对话标题、问答和个人记忆，并合并修改和删除记录。同步范围包括目标进度、期限、状态和提醒选择，学习经历的课程、学期和收藏标记，以及关闭记忆后保留的记录。回答中可能含校园信息。旧快照会移入云盘回收站。\n\n不上传临时对话、学校缓存、模型配置、授权或密钥。继续导入的对话时，当前模型服务会收到相关上下文。密钥只保存在本机系统安全存储，请另行保管恢复码。',
        ),
        if (widget.replace)
          CheckboxListTile(
            value: _backedUp,
            onChanged: (value) => setState(() => _backedUp = value == true),
            title: const Text('我已保管原恢复码和快照'),
            subtitle: const Text('核实云端快照后将替换本机同步密钥，保留本机记录。请先核实原设备的记录仍在本机。'),
          ),
        if (widget.recover)
          TextField(
            controller: _code,
            decoration: const InputDecoration(labelText: '恢复码'),
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            onChanged: (_) => setState(() {}),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed:
            (widget.replace && !_backedUp) ||
                widget.recover &&
                    !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(_code.text.trim())
            ? null
            : () => Navigator.pop(context, _code.text.trim()),
        child: const Text('同意并启用'),
      ),
    ],
  );
}

class _RecoveryDialog extends StatefulWidget {
  const _RecoveryDialog({required this.code});
  final String code;
  @override
  State<_RecoveryDialog> createState() => _RecoveryDialogState();
}

class _RecoveryDialogState extends State<_RecoveryDialog>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed &&
        ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Row(
      children: [
        const Expanded(child: Text('恢复码')),
        ChatCopy('恢复码', () => widget.code),
      ],
    ),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SelectableText(
          widget.code,
          style: const TextStyle(fontFamily: 'monospace'),
        ),
        const SizedBox(height: 12),
        const Text('复制后其他应用可能读取剪贴板，请在安全的地方保存。'),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
    ],
  );
}
