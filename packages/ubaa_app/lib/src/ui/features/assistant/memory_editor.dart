import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_app/domain.dart';

import '../../shared/dialogs/form_page.dart';
import '../../theme.dart';

class AiMemoryEditor extends StatefulWidget {
  const AiMemoryEditor({
    required this.service,
    required this.generation,
    required this.item,
    super.key,
  });
  final ValueListenable<int> generation;
  final AiMemoryService service;
  final AiMemory? item;
  @override
  State<AiMemoryEditor> createState() => _AiMemoryEditorState();
}

class _AiMemoryEditorState extends State<AiMemoryEditor> {
  late final _content = TextEditingController(text: widget.item?.content);
  bool _saving = false;
  String? _fieldError;
  String? _error;

  @override
  void dispose() {
    _content.dispose();
    super.dispose();
  }

  int get _charCount => _content.text.trim().length;

  Future<void> _save() async {
    if (_saving) return;
    final content = _content.text.trim();
    if (content.isEmpty) {
      setState(() {
        _fieldError = '请填写记忆内容';
        _error = null;
      });
      return;
    }
    setState(() {
      _saving = true;
      _fieldError = null;
      _error = null;
    });
    try {
      await widget.service.save(id: widget.item?.id, content: content);
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        Navigator.of(context).pop(true);
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = error is AiException ? error.message : '保存失败，请重试';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final item = widget.item;
    final inDialog = uiInDialogPage(context);
    final charCount = _charCount;
    return PopScope(
      canPop: !_saving,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.enter, meta: true): _save,
          const SingleActivator(LogicalKeyboardKey.enter, control: true): _save,
        },
        child: UiFormScaffold(
          title: item == null ? '添加记忆' : '编辑记忆',
          canClose: !_saving,
          error: _error,
          secondary: inDialog
              ? TextButton(
                  onPressed: _saving ? null : () => Navigator.maybePop(context),
                  child: const Text('取消'),
                )
              : null,
          primary: FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(_saving ? '保存中…' : '保存'),
          ),
          children: [
            if (item != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Row(
                  children: [
                    Icon(
                      Icons.schedule_outlined,
                      size: 14,
                      color: colors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '上次更新 · ${MaterialLocalizations.of(context).formatCompactDate(item.updatedAt)}',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              )
            else
              const SizedBox(height: 4),
            TextField(
              controller: _content,
              enabled: !_saving,
              autofocus: true,
              minLines: 5,
              maxLines: 12,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              style: theme.textTheme.bodyLarge?.copyWith(height: 1.55),
              onChanged: (_) => setState(() {
                _fieldError = null;
                _error = null;
              }),
              decoration: InputDecoration(
                labelText: '记忆内容',
                alignLabelWithHint: true,
                hintText: '例如：回答尽量简短直接、平时主用 Python、每周三下午有实验课',
                hintMaxLines: 2,
                errorText: _fieldError,
                fillColor: colors.surface,
                contentPadding: const EdgeInsets.all(16),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '建议每条只写一个清晰的偏好、习惯或背景信息',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
                if (charCount > 0) ...[
                  const SizedBox(width: 12),
                  Text(
                    '$charCount 字',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: UbaaTheme.insetFill(colors),
                borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(
                      Icons.shield_outlined,
                      size: 16,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '本机记忆按账号保存，对话时按需提供给所选模型服务，你可随时修改或删除。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        height: 1.45,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
