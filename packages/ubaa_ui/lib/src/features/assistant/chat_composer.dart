import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/dialogs/scope_boundary.dart';

class AiChatComposer extends StatelessWidget {
  const AiChatComposer({
    required this.controller,
    required this.business,
    required this.waiting,
    required this.compact,
    required this.modelLabel,
    required this.automatic,
    required this.selections,
    required this.onToggleBusiness,
    required this.profiles,
    required this.generation,
    required this.onSelect,
    required this.onSend,
    required this.onStop,
    super.key,
  });

  final TextEditingController controller;
  final bool business;
  final bool waiting;
  final bool compact;
  final String modelLabel;
  final bool automatic;
  final List<({String label, VoidCallback remove})> selections;
  final VoidCallback onToggleBusiness;
  final List<AiModelProfile> profiles;
  final ValueListenable<int> generation;
  final ValueChanged<String> onSelect;
  final VoidCallback onSend;
  final VoidCallback? onStop;

  bool get _generating => onStop != null;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 16, vertical: compact ? 4 : 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (business)
            Align(
              alignment: Alignment.centerLeft,
              child: InputChip(
                label: const Text('单笔办理 · 只发送本条消息'),
                onDeleted: onToggleBusiness,
              ),
            ),
          if (selections.isNotEmpty)
            Wrap(
              spacing: 8,
              children: [
                for (final item in selections)
                  InputChip(
                    label: Text(item.label, overflow: TextOverflow.ellipsis),
                    onDeleted: item.remove,
                  ),
              ],
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(child: _input(context)),
              const SizedBox(width: 8),
              if (_generating)
                IconButton.filledTonal(
                  tooltip: '停止生成',
                  onPressed: onStop,
                  icon: const Icon(Icons.stop_rounded),
                ),
              if (!_generating || waiting) _sendButton(),
            ],
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (automatic) ...[
                Tooltip(
                  message: '仅免确认续借单本图书',
                  child: Text(
                    '自动办理 · 单本续借',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Flexible(child: _modelInfo(context)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _input(BuildContext context) {
    final hint = switch (Theme.of(context).platform) {
      TargetPlatform.macOS => '输入消息，⌘ + Enter 发送',
      TargetPlatform.linux || TargetPlatform.windows => '输入消息，Ctrl + Enter 发送',
      _ => '输入消息',
    };
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter, control: true): onSend,
        const SingleActivator(LogicalKeyboardKey.enter, meta: true): onSend,
      },
      child: TextField(
        controller: controller,
        keyboardType: TextInputType.multiline,
        textInputAction: TextInputAction.newline,
        minLines: 1,
        maxLines: compact ? 2 : 4,
        decoration: InputDecoration(
          hintText: business
              ? '只写操作，不填个人信息'
              : waiting
              ? '发送新消息将取消当前步骤'
              : hint,
        ),
      ),
    );
  }

  Widget _sendButton() {
    return ValueListenableBuilder(
      valueListenable: controller,
      builder: (context, value, _) => IconButton.filled(
        tooltip: '发送',
        onPressed: value.text.trim().isEmpty ? null : onSend,
        icon: const Icon(Icons.arrow_upward_rounded),
      ),
    );
  }

  Widget _modelInfo(BuildContext context) {
    final theme = Theme.of(context);
    final label = Text(
      modelLabel,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: compact
          ? theme.textTheme.bodySmall
          : theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
    );
    if (profiles.length < 2) return label;
    return PopupMenuButton<String>(
      tooltip: '切换模型',
      enabled: !_generating,
      initialValue: profiles.first.id,
      onSelected: onSelect,
      itemBuilder: (_) => [
        for (final profile in profiles)
          PopupMenuItem(
            value: profile.id,
            child: UiScopeBoundary(
              generation: generation,
              child: Text('${profile.name} · ${profile.model}'),
            ),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: label),
            const Icon(Icons.arrow_drop_down, size: 18),
          ],
        ),
      ),
    );
  }
}
