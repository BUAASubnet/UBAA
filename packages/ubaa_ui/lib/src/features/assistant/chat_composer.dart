import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class AiChatComposer extends StatelessWidget {
  const AiChatComposer({
    required this.controller,
    required this.business,
    required this.narrow,
    required this.compact,
    required this.modelLabel,
    required this.selections,
    required this.onToggleBusiness,
    required this.onCampus,
    required this.onMemory,
    required this.onModelInfo,
    required this.onSend,
    required this.onStop,
    super.key,
  });

  final TextEditingController controller;
  final bool business;
  final bool narrow;
  final bool compact;
  final String modelLabel;
  final List<({String label, VoidCallback remove})> selections;
  final VoidCallback onToggleBusiness;
  final VoidCallback onCampus;
  final VoidCallback? onMemory;
  final VoidCallback onModelInfo;
  final VoidCallback onSend;
  final VoidCallback? onStop;

  bool get _generating => onStop != null;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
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
              ..._toolButtons(),
              Expanded(child: _input(context)),
              const SizedBox(width: 8),
              _sendButton(),
            ],
          ),
          _modelInfo(context),
        ],
      ),
    );
  }

  List<Widget> _toolButtons() => [
    Tooltip(
      message: '办理业务',
      child: TextButton(
        style: TextButton.styleFrom(
          minimumSize: const Size(48, 48),
          padding: const EdgeInsets.symmetric(horizontal: 6),
        ),
        onPressed: _generating ? null : onToggleBusiness,
        child: Text(
          business
              ? '取消'
              : narrow
              ? '办理'
              : '办理业务',
        ),
      ),
    ),
    if (!business)
      IconButton(
        tooltip: '校园查询',
        icon: const Icon(Icons.school_outlined),
        onPressed: _generating ? null : onCampus,
      ),
    if (!narrow && onMemory != null)
      IconButton(
        tooltip: '本轮参考记忆',
        icon: const Icon(Icons.bookmark_outline),
        onPressed: _generating ? null : onMemory,
      ),
  ];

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
        maxLines: compact ? 1 : 4,
        decoration: InputDecoration(hintText: business ? '只写操作，不填个人信息' : hint),
      ),
    );
  }

  Widget _sendButton() {
    if (_generating) {
      return IconButton.filledTonal(
        tooltip: '停止生成',
        onPressed: onStop,
        icon: const Icon(Icons.stop_rounded),
      );
    }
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
    if (compact) return label;
    return Tooltip(
      message: '工具能力',
      child: TextButton.icon(
        onPressed: _generating ? null : onModelInfo,
        icon: const Icon(Icons.info_outline, size: 15),
        label: label,
      ),
    );
  }
}
