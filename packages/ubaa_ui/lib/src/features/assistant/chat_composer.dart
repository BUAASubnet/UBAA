import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/dialogs/scope_boundary.dart';
import 'chat_images.dart';

class AiChatComposer extends StatelessWidget {
  const AiChatComposer({
    required this.controller,
    required this.images,
    required this.pickImage,
    required this.waiting,
    required this.compact,
    required this.modelLabel,
    required this.profiles,
    required this.generation,
    required this.onSelect,
    required this.onSend,
    required this.onStop,
    super.key,
  });

  final TextEditingController controller;
  final ChatImages images;
  final AiImagePicker? pickImage;
  bool get _blocked =>
      images.items.isNotEmpty &&
      profiles.first.probe?.vision == AiSupport.unsupported;
  final bool waiting;
  final bool compact;
  final String modelLabel;
  final List<AiModelProfile> profiles;
  final ValueListenable<int> generation;
  final ValueChanged<String> onSelect;
  final VoidCallback onSend;
  final VoidCallback? onStop;

  bool get _generating => onStop != null;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: images,
    builder: (context, _) => _content(context),
  );

  Widget _content(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 16, vertical: compact ? 4 : 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (images.items.isNotEmpty) ChatImageStrip(images, _blocked),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (pickImage case final picker?)
                IconButton(
                  tooltip: '添加图片',
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  onPressed:
                      images.picking ||
                          images.items.length >= AiImageAttachment.maxCount
                      ? null
                      : () => images.pick(context, picker),
                ),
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
            children: [Flexible(child: _modelInfo(context))],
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
        decoration: InputDecoration(hintText: waiting ? '发送新消息将取消当前步骤' : hint),
      ),
    );
  }

  Widget _sendButton() {
    return ValueListenableBuilder(
      valueListenable: controller,
      builder: (context, value, _) => IconButton.filled(
        tooltip: '发送',
        onPressed:
            _blocked ||
                images.picking ||
                (value.text.trim().isEmpty && images.items.isEmpty)
            ? null
            : onSend,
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
