import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/dialogs/form_page.dart';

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
  String? _error;

  @override
  void dispose() {
    _content.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final content = _content.text.trim();
    if (content.isEmpty) {
      setState(() => _error = '请填写记忆内容');
      return;
    }
    setState(() {
      _saving = true;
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
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: UiFormScaffold(
      title: widget.item == null ? '添加记忆' : '编辑记忆',
      canClose: !_saving,
      error: _error,
      primary: FilledButton(
        onPressed: _saving ? null : _save,
        child: Text(_saving ? '保存中…' : '保存'),
      ),
      children: [
        TextField(
          controller: _content,
          enabled: !_saving,
          autofocus: true,
          minLines: 4,
          maxLines: 10,
          decoration: const InputDecoration(
            labelText: '记忆内容',
            hintText: '写下希望助手记住的偏好、习惯、目标或背景信息',
          ),
        ),
        const SizedBox(height: 12),
        const Text('本机记忆会在对话中按需提供给所选模型服务，你可随时在此修改或删除。'),
      ],
    ),
  );
}
