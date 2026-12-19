import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/dialogs/form_page.dart';

extension AiMemoryLabel on AiMemoryKind {
  String get label => switch (this) {
    AiMemoryKind.preference => '偏好',
    AiMemoryKind.goal => '目标',
    AiMemoryKind.learningExperience => '学习经历',
  };
}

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
  late final _topic = TextEditingController(text: widget.item?.topic);
  late final _text = TextEditingController(text: widget.item?.text);
  late AiMemoryKind _kind = widget.item?.kind ?? AiMemoryKind.preference;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _topic.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final topic = _topic.text.trim();
    final text = _text.text.trim();
    if (topic.isEmpty || text.isEmpty) {
      setState(() => _error = '请填写主题和内容');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.service.save(
        id: widget.item?.id,
        kind: _kind,
        topic: topic,
        text: text,
      );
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
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final kind in AiMemoryKind.values)
              ChoiceChip(
                label: Text(kind.label),
                selected: kind == _kind,
                onSelected: _saving
                    ? null
                    : (_) => setState(() => _kind = kind),
              ),
          ],
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _topic,
          enabled: !_saving,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(
            labelText: '主题',
            hintText: _kind == AiMemoryKind.learningExperience
                ? '写下知识点，例如：向量'
                : '例如：复习安排',
          ),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _text,
          enabled: !_saving,
          minLines: 3,
          maxLines: 8,
          decoration: const InputDecoration(
            labelText: '内容',
            hintText: '写下希望助手记住的信息',
          ),
        ),
        const SizedBox(height: 12),
        const Text('开启个人记忆后，模型服务可能收到匹配的正文。'),
      ],
    ),
  );
}
