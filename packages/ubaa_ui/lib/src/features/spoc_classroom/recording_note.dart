part of 'recording_learning.dart';

/// 收藏只写入本人笔记和课节位置，不附带识别文字。
class _RecordingNote extends StatefulWidget {
  const _RecordingNote({
    required this.row,
    required this.course,
    required this.lesson,
    required this.term,
    required this.memories,
    required this.onClose,
  });
  final RecordingPassage row;
  final String course, lesson;
  final String? term;
  final AiMemoryService memories;
  final ValueChanged<bool> onClose;
  @override
  State<_RecordingNote> createState() => _RecordingNoteState();
}

class _RecordingNoteState extends State<_RecordingNote> {
  final _note = TextEditingController();
  final _topic = TextEditingController();
  bool _saving = false;
  String? _error;
  String get _anchor =>
      '${widget.lesson} · ${_source(widget.row)} · ${_clock(widget.row.start)}';
  @override
  void dispose() {
    _note.dispose();
    _topic.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final text = _note.text.trim();
    final topic = _topic.text.trim();
    final memories = widget.memories;
    if (text.isEmpty) {
      setState(() => _error = '请写下自己要复习的知识点。');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await memories.save(
        kind: AiMemoryKind.learningExperience,
        topic: topic.isEmpty ? text.characters.take(24).toString() : topic,
        text: '$_anchor\n$text',
        study: AiMemoryStudy(
          course: widget.course,
          term: widget.term,
          favorite: true,
        ),
      );
      if (mounted) widget.onClose(true);
    } on Object {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '收藏失败，请检查当前账号是否已开启个人记忆。';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (popped, _) {
      if (!popped && !_saving) widget.onClose(false);
    },
    child: Scaffold(
      appBar: AppBar(
        title: const Text('收藏知识点'),
        leading: BackButton(
          onPressed: _saving ? null : () => widget.onClose(false),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text([widget.course, ?widget.term, _anchor].join(' · ')),
          const SizedBox(height: 12),
          const Text('仅将上方课程与位置、主题和本人笔记加密保存到当前账号的个人记忆。启用助手同步后会随记忆同步。本次不发送给模型。'),
          TextField(
            controller: _topic,
            enabled: !_saving,
            maxLength: 24,
            decoration: const InputDecoration(labelText: '主题（可选，默认取笔记开头）'),
          ),
          TextField(
            controller: _note,
            enabled: !_saving,
            minLines: 3,
            maxLines: 8,
            maxLength: 300,
            decoration: const InputDecoration(labelText: '我的笔记'),
          ),
          if (_error case final error?) Text(error),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: const Text('确认收藏'),
          ),
        ],
      ),
    ),
  );
}
