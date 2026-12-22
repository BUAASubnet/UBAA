import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_app/domain.dart';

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
    final colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 10),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: .6)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (images.items.isNotEmpty) ChatImageStrip(images, _blocked),
          _input(context),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
            child: Row(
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
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: _modelInfo(context),
                  ),
                ),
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
          ),
        ],
      ),
    );
  }

  Widget _input(BuildContext context) {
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
          border: InputBorder.none,
          filled: false,
          isDense: true,
          contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
          hintText: waiting ? '发送新消息将取消当前步骤' : null,
        ),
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
    final selectable = profiles.length >= 2;
    final pill = Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(20),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.auto_awesome_outlined, size: 15),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              modelLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          if (selectable) const Icon(Icons.keyboard_arrow_down, size: 18),
        ],
      ),
    );
    if (!selectable) return pill;
    final counts = <String, int>{};
    for (final profile in profiles) {
      counts[profile.model] = (counts[profile.model] ?? 0) + 1;
    }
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
              child: Text(
                (counts[profile.model] ?? 0) > 1
                    ? '${profile.model} · ${profile.name}'
                    : profile.model,
              ),
            ),
          ),
      ],
      borderRadius: BorderRadius.circular(20),
      child: pill,
    );
  }
}
