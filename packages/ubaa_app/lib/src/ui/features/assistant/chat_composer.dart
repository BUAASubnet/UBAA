import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_app/domain.dart';

import 'chat_files.dart';
import 'chat_images.dart';

enum _AttachKind { image, file }

class AiChatComposer extends StatelessWidget {
  const AiChatComposer({
    required this.controller,
    required this.images,
    this.files,
    required this.pickImage,
    this.pickFile,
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
  final ChatFiles? files;
  final AiImagePicker? pickImage;
  final AiFilePicker? pickFile;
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
  bool get _picking => images.picking || files?.picking == true;
  bool get _hasFiles => files?.items.isNotEmpty == true;
  bool get _hasAttachments => images.items.isNotEmpty || _hasFiles;
  bool get _hasAttachButton =>
      pickImage != null || (pickFile != null && files != null);

  @override
  Widget build(BuildContext context) {
    final listenable = files == null
        ? images
        : Listenable.merge([images, files!]);
    return ListenableBuilder(
      listenable: listenable,
      builder: (context, _) => _content(context),
    );
  }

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
          if (files case final selected? when selected.items.isNotEmpty)
            ChatFileStrip(selected),
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (_hasAttachButton) _attachButton(context),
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

  Widget _attachButton(BuildContext context) {
    final imagePicker = pickImage;
    final filePicker = files == null ? null : pickFile;
    final canPickImage =
        imagePicker != null &&
        !images.picking &&
        images.items.length < AiImageAttachment.maxCount;
    final canPickFile =
        filePicker != null &&
        files!.picking == false &&
        files!.items.length < ChatFiles.maxCount;

    if (imagePicker != null && filePicker != null) {
      return PopupMenuButton<_AttachKind>(
        key: const ValueKey('ai-attach-menu'),
        tooltip: '添加图片或文件',
        enabled: canPickImage || canPickFile,
        icon: const Icon(Icons.add_rounded),
        onSelected: (kind) {
          switch (kind) {
            case _AttachKind.image:
              images.pick(context, imagePicker);
            case _AttachKind.file:
              files!.pick(context, filePicker);
          }
        },
        itemBuilder: (_) => [
          PopupMenuItem(
            value: _AttachKind.image,
            enabled: canPickImage,
            child: const ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.add_photo_alternate_outlined),
              title: Text('添加图片'),
            ),
          ),
          PopupMenuItem(
            value: _AttachKind.file,
            enabled: canPickFile,
            child: const ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.attach_file_rounded),
              title: Text('添加文件'),
            ),
          ),
        ],
      );
    }

    if (imagePicker != null) {
      return IconButton(
        tooltip: '添加图片',
        icon: const Icon(Icons.add_rounded),
        onPressed: canPickImage
            ? () => images.pick(context, imagePicker)
            : null,
      );
    }

    return IconButton(
      tooltip: '添加文件',
      icon: const Icon(Icons.add_rounded),
      onPressed: canPickFile ? () => files!.pick(context, filePicker) : null,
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
            _hasAttachButton ? 4 : 14,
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
                _picking ||
                (value.text.trim().isEmpty && !_hasAttachments)
            ? null
            : onSend,
        icon: const Icon(Icons.arrow_upward_rounded),
      ),
    );
  }
}
