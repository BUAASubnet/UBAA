import 'package:flutter/material.dart';

import '../../shared/dialogs/confirmation.dart';
import '../../shared/dialogs/scope_boundary.dart';
import 'entry.dart';

/// 普通设置持有账号级操作，即使没有安装助手入口仍可开启和清理。
class AssistantControls extends InheritedWidget {
  const AssistantControls({
    required this.enabled,
    required this.setEnabled,
    required this.recipient,
    required this.clearLocalData,
    required super.child,
    super.key,
  });
  final bool enabled;
  final Future<void> Function(bool) setEnabled;
  final Future<String?> Function() recipient;
  final Future<void> Function() clearLocalData;

  static AssistantControls? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AssistantControls>();

  @override
  bool updateShouldNotify(AssistantControls oldWidget) =>
      enabled != oldWidget.enabled;
}

class AssistantSettingsCard extends StatefulWidget {
  const AssistantSettingsCard({super.key});
  @override
  State<AssistantSettingsCard> createState() => _AssistantSettingsCardState();
}

class _AssistantSettingsCardState extends State<AssistantSettingsCard> {
  final _scope = ValueNotifier(0);
  bool _busy = false;
  String? _status;

  @override
  void dispose() {
    _scope.value++;
    _scope.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action, String error) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      await action();
    } on Object {
      if (mounted) _status = error;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggle(AssistantControls controls, bool enabled) =>
      _run(() async {
        var setup = false;
        if (enabled) {
          final recipient = await controls.recipient();
          if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
          setup = recipient == null;
          final agreed = await showDialog<bool>(
            context: context,
            builder: (context) => UiScopeBoundary(
              generation: _scope,
              child: AlertDialog(
                title: const Text('开启校园助手？'),
                content: Text(
                  recipient == null
                      ? '接收方：尚未配置模型服务。开启后，你可以选择模型和允许使用的资料。'
                      : '接收方：$recipient。提问时，助手会按这个服务已有的权限发送消息和必要的上下文。',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('开启助手'),
                  ),
                ],
              ),
            ),
          );
          if (!mounted || agreed != true) return;
        }
        await controls.setEnabled(enabled);
        if (!mounted || !setup) return;
        // 宿主根据开关重建入口后，才有当前账号的助手服务。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              ModalRoute.isCurrentOf(context) == true &&
              AssistantControls.maybeOf(context)?.enabled == true) {
            AssistantEntry.openSetup(context);
          }
        });
      }, enabled ? '未能开启助手，请检查本机安全存储后重试。' : '未能保存关闭状态或撤销系统提醒，请重试。');

  Future<void> _clear(AssistantControls controls) => _run(() async {
    final agreed = await uiConfirmIrreversible(
      context,
      generation: _scope,
      title: '清除本机 AI 数据？',
      message: '删除当前账号在本机的对话、个人记忆、模型配置和 API 密钥，并停用助手同步。保留同步密钥、云盘快照和日程。此操作无法撤销。',
      danger: true,
      action: '确认清除',
    );
    if (!mounted || !agreed) return;
    await controls.clearLocalData();
    if (mounted && controls.enabled) {
      await AssistantEntry.refreshAvailability(context);
    }
    if (mounted) _status = '本机 AI 数据已清除';
  }, '本机 AI 数据未全部清除，请检查账号和安全存储后重试。');

  @override
  Widget build(BuildContext context) {
    final controls = AssistantControls.maybeOf(context)!;
    return Card(
      child: Column(
        children: [
          SwitchListTile(
            key: const ValueKey('assistant-switch'),
            secondary: const Icon(Icons.auto_awesome_outlined),
            title: const Text('启用校园助手'),
            subtitle: const Text('关闭后停止助手和目标提醒，保留本机数据。'),
            value: controls.enabled,
            onChanged: _busy ? null : (value) => _toggle(controls, value),
          ),
          if (controls.enabled) ...[
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.tune_outlined),
              title: const Text('模型服务'),
              subtitle: const Text('管理模型、密钥和资料权限'),
              trailing: const Icon(Icons.chevron_right),
              onTap: _busy ? null : () => AssistantEntry.openSettings(context),
            ),
          ],
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.delete_sweep_outlined),
            title: const Text('清除本机 AI 数据'),
            subtitle: Text(_status ?? '仅清除当前账号的模型配置、对话和记忆'),
            onTap: _busy ? null : () => _clear(controls),
          ),
        ],
      ),
    );
  }
}
