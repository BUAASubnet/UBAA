import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/feedback.dart';
import 'entry.dart';

/// 普通设置持有账号级操作，即使没有安装助手入口仍可开启。
class AssistantControls extends InheritedWidget {
  const AssistantControls({
    required this.enabled,
    required this.setEnabled,
    required this.recipient,
    this.entryHidden = false,
    required super.child,
    super.key,
  });
  final bool enabled;
  final bool entryHidden;
  final Future<void> Function(bool) setEnabled;
  final Future<String?> Function() recipient;

  static AssistantControls? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AssistantControls>();

  /// 弹窗引导开启校园助手，供顶栏胶囊、宽屏侧栏入口和设置页共用。
  static Future<bool> promptEnable(
    BuildContext context, {
    ValueListenable<int>? generation,
    VoidCallback? onEnabled,
    bool openSetupIfEmpty = true,
  }) async {
    final controls = maybeOf(context);
    if (controls == null || controls.enabled) return false;
    final route = ModalRoute.of(context);
    try {
      final recipient = await controls.recipient();
      if (!context.mounted || route?.isCurrent != true) return false;
      final setup = recipient == null;
      final agreed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) {
          final dialog = AlertDialog(
            title: const Text('开启校园助手？'),
            content: Text(
              recipient == null
                  ? '接收方：尚未配置模型服务。开启后，你可以添加模型服务。'
                  : '接收方：$recipient。提问时，助手会发送当前对话上下文和完成任务所需的资料。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('开启助手'),
              ),
            ],
          );
          return generation == null
              ? dialog
              : UiScopeBoundary(generation: generation, child: dialog);
        },
      );
      if (!context.mounted || agreed != true) return false;
      await controls.setEnabled(true);
      if (!context.mounted) return true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted ||
            ModalRoute.isCurrentOf(context) != true ||
            AssistantControls.maybeOf(context)?.enabled != true) {
          return;
        }
        if (setup && openSetupIfEmpty) {
          AssistantEntry.openSetup(context, onReady: onEnabled);
        } else {
          onEnabled?.call();
        }
      });
      return true;
    } on Object {
      if (context.mounted) {
        UbaaFeedback.show(
          context,
          '未能开启助手，请检查本机安全存储后重试。',
          kind: UbaaFeedbackKind.error,
        );
      }
      return false;
    }
  }

  @override
  bool updateShouldNotify(AssistantControls oldWidget) =>
      enabled != oldWidget.enabled || entryHidden != oldWidget.entryHidden;
}

class AssistantSettingsCard extends StatefulWidget {
  const AssistantSettingsCard({super.key});
  @override
  State<AssistantSettingsCard> createState() => _AssistantSettingsCardState();
}

class _AssistantSettingsCardState extends State<AssistantSettingsCard> {
  final _scope = ValueNotifier(0);
  bool _busy = false;

  @override
  void dispose() {
    _scope.value++;
    _scope.dispose();
    super.dispose();
  }

  Future<void> _toggle(AssistantControls controls, bool enabled) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (enabled) {
        await AssistantControls.promptEnable(context, generation: _scope);
      } else {
        await controls.setEnabled(false);
      }
    } on Object {
      if (mounted) {
        UbaaFeedback.show(
          context,
          '未能保存关闭状态，请重试。',
          kind: UbaaFeedbackKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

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
            subtitle: const Text('关闭后停止助手，保留本机数据。'),
            value: controls.enabled,
            onChanged: _busy ? null : (value) => _toggle(controls, value),
          ),
          if (controls.enabled) ...[
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.tune_outlined),
              title: const Text('模型服务'),
              subtitle: const Text('管理模型服务和 API 密钥'),
              trailing: const Icon(Icons.chevron_right),
              onTap: _busy ? null : () => AssistantEntry.openSettings(context),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.bookmarks_outlined),
              title: const Text('个人记忆'),
              subtitle: const Text('查看和管理助手记住的个人偏好'),
              trailing: const Icon(Icons.chevron_right),
              onTap: _busy ? null : () => AssistantEntry.openMemories(context),
            ),
          ],
        ],
      ),
    );
  }
}
