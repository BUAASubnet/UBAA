import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_app/domain.dart';

import 'chat_images.dart';

class AiChatComposer extends StatelessWidget {
  const AiChatComposer({
    required this.controller,
    required this.images,
    required this.pickImage,
    required this.waiting,
    required this.compact,
    required this.visionUnsupported,
    this.webSearchSupported = false,
    this.webSearchEnabled = true,
    this.onToggleWebSearch,
    required this.onSend,
    required this.onStop,
    super.key,
  });

  final TextEditingController controller;
  final ChatImages images;
  final AiImagePicker? pickImage;
  final bool waiting;
  final bool compact;
  final bool visionUnsupported;
  final bool webSearchSupported;
  final bool webSearchEnabled;
  final VoidCallback? onToggleWebSearch;
  final VoidCallback onSend;
  final VoidCallback? onStop;

  bool get _blocked => images.items.isNotEmpty && visionUnsupported;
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
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
            child: Row(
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
                if (webSearchSupported)
                  IconButton(
                    key: const ValueKey('ai-web-search-toggle'),
                    tooltip: webSearchEnabled
                        ? '联网搜索已开启（点击关闭）'
                        : '联网搜索已关闭（点击开启）',
                    isSelected: webSearchEnabled,
                    color: webSearchEnabled
                        ? colors.primary
                        : colors.onSurfaceVariant,
                    icon: Icon(
                      webSearchEnabled
                          ? Icons.travel_explore
                          : Icons.public_off_outlined,
                    ),
                    onPressed: onToggleWebSearch,
                  ),
                Expanded(child: _input(context)),
                if (_generating) ...[
                  const SizedBox(width: 4),
                  IconButton.filledTonal(
                    tooltip: '停止生成',
                    onPressed: onStop,
                    icon: const Icon(Icons.stop_rounded),
                  ),
                ],
                if (!_generating || waiting) ...[
                  const SizedBox(width: 4),
                  _sendButton(),
                ],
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
          contentPadding: EdgeInsets.fromLTRB(
            pickImage == null ? 14 : 4,
            12,
            4,
            12,
          ),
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
}
