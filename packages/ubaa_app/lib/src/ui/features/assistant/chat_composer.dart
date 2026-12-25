import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_app/domain.dart';

import 'chat_files.dart';
import 'chat_images.dart';

class AiChatComposer extends StatefulWidget {
  const AiChatComposer({
    required this.controller,
    required this.images,
    this.files,
    required this.pickImage,
    this.pickFile,
    required this.waiting,
    required this.compact,
    required this.visionUnsupported,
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
  final VoidCallback onSend;
  final VoidCallback? onStop;

  @override
  State<AiChatComposer> createState() => _AiChatComposerState();
}

class _AiChatComposerState extends State<AiChatComposer> {
  bool _attachTrayOpen = false;

  bool get _blocked =>
      widget.images.items.isNotEmpty && widget.visionUnsupported;
  bool get _generating => widget.onStop != null;
  bool get _picking => widget.images.picking || widget.files?.picking == true;
  bool get _hasFiles => widget.files?.items.isNotEmpty == true;
  bool get _hasAttachments => widget.images.items.isNotEmpty || _hasFiles;
  bool get _hasBothPickers =>
      widget.pickImage != null &&
      widget.pickFile != null &&
      widget.files != null;
  bool get _hasAttachButton =>
      widget.pickImage != null ||
      (widget.pickFile != null && widget.files != null);

  @override
  void didUpdateWidget(AiChatComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_hasBothPickers && _attachTrayOpen) {
      _attachTrayOpen = false;
    }
  }

  void _closeTray() {
    if (_attachTrayOpen) setState(() => _attachTrayOpen = false);
  }

  void _send() {
    _closeTray();
    widget.onSend();
  }

  @override
  Widget build(BuildContext context) {
    final listenable = widget.files == null
        ? widget.images
        : Listenable.merge([widget.images, widget.files!]);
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
          if (widget.images.items.isNotEmpty)
            ChatImageStrip(widget.images, _blocked),
          if (widget.files case final selected? when selected.items.isNotEmpty)
            ChatFileStrip(selected),
          AnimatedSize(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOutCubic,
            alignment: Alignment.bottomCenter,
            child: _attachTrayOpen && _hasBothPickers
                ? _attachTray(context)
                : const SizedBox.shrink(),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(child: _input(context)),
                if (_hasAttachButton) ...[
                  const SizedBox(width: 2),
                  _attachButton(context),
                ],
                if (_generating) ...[
                  const SizedBox(width: 4),
                  IconButton.filledTonal(
                    tooltip: '停止生成',
                    onPressed: widget.onStop,
                    icon: const Icon(Icons.stop_rounded),
                  ),
                ],
                if (!_generating || widget.waiting) ...[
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

  Widget _attachTray(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final imagePicker = widget.pickImage;
    final filePicker = widget.files == null ? null : widget.pickFile;
    final canPickImage =
        imagePicker != null &&
        !widget.images.picking &&
        widget.images.items.length < AiImageAttachment.maxCount;
    final canPickFile =
        filePicker != null &&
        widget.files!.picking == false &&
        widget.files!.items.length < ChatFiles.maxCount;
    return Focus(
      canRequestFocus: false,
      descendantsAreFocusable: false,
      child: Container(
        key: const ValueKey('ai-attach-tray'),
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: colors.outlineVariant.withValues(alpha: .45),
            ),
          ),
        ),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _attachOption(
              context,
              icon: Icons.add_photo_alternate_outlined,
              label: '添加图片',
              onPressed: canPickImage
                  ? () {
                      _closeTray();
                      widget.images.pick(context, imagePicker);
                    }
                  : null,
            ),
            _attachOption(
              context,
              icon: Icons.attach_file_rounded,
              label: '添加文件',
              onPressed: canPickFile
                  ? () {
                      _closeTray();
                      widget.files!.pick(context, filePicker);
                    }
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _attachOption(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
  }) {
    final colors = Theme.of(context).colorScheme;
    return FilledButton.tonalIcon(
      style: FilledButton.styleFrom(
        visualDensity: VisualDensity.compact,
        backgroundColor: colors.surface,
        foregroundColor: colors.onSurface,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        minimumSize: const Size(0, 36),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: onPressed,
      icon: Icon(
        icon,
        size: 18,
        color: onPressed == null ? null : colors.primary,
      ),
      label: Text(label),
    );
  }

  Widget _attachButton(BuildContext context) {
    final imagePicker = widget.pickImage;
    final filePicker = widget.files == null ? null : widget.pickFile;
    final canPickImage =
        imagePicker != null &&
        !widget.images.picking &&
        widget.images.items.length < AiImageAttachment.maxCount;
    final canPickFile =
        filePicker != null &&
        widget.files!.picking == false &&
        widget.files!.items.length < ChatFiles.maxCount;

    if (imagePicker != null && filePicker != null) {
      return Focus(
        canRequestFocus: false,
        descendantsAreFocusable: false,
        child: IconButton(
          key: const ValueKey('ai-attach-menu'),
          tooltip: _attachTrayOpen ? '收起附件选项' : '添加图片或文件',
          isSelected: _attachTrayOpen,
          onPressed: canPickImage || canPickFile
              ? () => setState(() => _attachTrayOpen = !_attachTrayOpen)
              : null,
          icon: AnimatedRotation(
            turns: _attachTrayOpen ? 0.125 : 0,
            duration: const Duration(milliseconds: 160),
            child: const Icon(Icons.add_rounded),
          ),
        ),
      );
    }

    if (imagePicker != null) {
      return Focus(
        canRequestFocus: false,
        descendantsAreFocusable: false,
        child: IconButton(
          tooltip: '添加图片',
          icon: const Icon(Icons.add_rounded),
          onPressed: canPickImage
              ? () => widget.images.pick(context, imagePicker)
              : null,
        ),
      );
    }

    return Focus(
      canRequestFocus: false,
      descendantsAreFocusable: false,
      child: IconButton(
        tooltip: '添加文件',
        icon: const Icon(Icons.add_rounded),
        onPressed: canPickFile
            ? () => widget.files!.pick(context, filePicker)
            : null,
      ),
    );
  }

  Widget _input(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter, control: true): _send,
        const SingleActivator(LogicalKeyboardKey.enter, meta: true): _send,
      },
      child: TextField(
        controller: widget.controller,
        keyboardType: TextInputType.multiline,
        textInputAction: TextInputAction.newline,
        minLines: 1,
        maxLines: widget.compact ? 2 : 4,
        decoration: InputDecoration(
          border: InputBorder.none,
          filled: false,
          isDense: true,
          contentPadding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
          hintText: widget.waiting ? '发送新消息将取消当前步骤' : null,
        ),
      ),
    );
  }

  Widget _sendButton() {
    return ValueListenableBuilder(
      valueListenable: widget.controller,
      builder: (context, value, _) => IconButton.filled(
        tooltip: '发送',
        onPressed:
            _blocked ||
                _picking ||
                (value.text.trim().isEmpty && !_hasAttachments)
            ? null
            : _send,
        icon: const Icon(Icons.arrow_upward_rounded),
      ),
    );
  }
}
