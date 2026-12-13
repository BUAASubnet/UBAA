import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/dialogs/form_page.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/text.dart' show uiNonBlank;
import '../../shared/when.dart' show uiCampusNow;

extension AiGoalLabel on AiGoalStatus {
  String get label => switch (this) {
    AiGoalStatus.active => '进行中',
    AiGoalStatus.paused => '已暂停',
    AiGoalStatus.completed => '已完成',
  };
}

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
    this.courseHub,
    required this.item,
    super.key,
  });
  final ValueListenable<int> generation;
  final AiMemoryService service;
  final CourseHubSnapshot Function()? courseHub;
  final AiMemory? item;
  @override
  State<AiMemoryEditor> createState() => _AiMemoryEditorState();
}

class _AiMemoryEditorState extends State<AiMemoryEditor> {
  late final _topic = TextEditingController(text: widget.item?.topic);
  late final _text = TextEditingController(text: widget.item?.text);
  late AiMemoryKind _kind = widget.item?.kind ?? AiMemoryKind.preference;
  late final _due = TextEditingController(text: widget.item?.study?.dueDate);
  late final _progress = TextEditingController(
    text: widget.item?.study?.progress?.toString(),
  );
  late final _course = TextEditingController(text: widget.item?.study?.course);
  late final _term = TextEditingController(text: widget.item?.study?.term);
  late final _hub = widget.courseHub?.call();
  late AiGoalStatus _status = widget.item?.study?.status ?? AiGoalStatus.active;
  late bool _follow = widget.item?.study?.followUp ?? false;
  late bool _favorite = widget.item?.study?.favorite ?? false;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _topic.dispose();
    _text.dispose();
    _due.dispose();
    _progress.dispose();
    _course.dispose();
    _term.dispose();
    super.dispose();
  }

  String? _goalError() {
    if (_kind != AiMemoryKind.goal) return null;
    final raw = _due.text.trim();
    final date = homeParseDate(raw);
    if (raw.isNotEmpty &&
        (date == null || date.year < 1 || homeDateKey(date) != raw)) {
      return '请填写有效的目标期限，例如 2027-06-30';
    }
    final value = int.tryParse(_progress.text.trim());
    if (_progress.text.trim().isNotEmpty &&
        (value == null || value < 0 || value > 100)) {
      return '进度请填 0 到 100 之间的整数';
    }
    return null;
  }

  AiMemoryStudy? _study() {
    switch (_kind) {
      case AiMemoryKind.preference:
        return null;
      case AiMemoryKind.goal:
        final date = homeParseDate(_due.text);
        final progress = int.tryParse(_progress.text.trim());
        final completed = progress == 100 || _status == AiGoalStatus.completed;
        return AiMemoryStudy(
          dueDate: date == null ? null : homeDateKey(date),
          progress: completed ? 100 : progress,
          status: completed ? AiGoalStatus.completed : _status,
          followUp: !completed && _follow,
        );
      case AiMemoryKind.learningExperience:
        final course = uiNonBlank(_course.text.trim());
        final term = uiNonBlank(_term.text.trim());
        if (course == null && term == null && !_favorite) return null;
        return AiMemoryStudy(course: course, term: term, favorite: _favorite);
    }
  }

  Future<void> _pickDeadline() async {
    final first = DateTime(1);
    final last = DateTime(9999, 12, 31);
    final initial = homeParseDate(_due.text) ?? uiCampusNow();
    final day = await showDatePicker(
      context: context,
      builder: (_, child) =>
          UiScopeBoundary(generation: widget.generation, child: child!),
      initialDate: initial.isBefore(first) ? first : initial,
      firstDate: first,
      lastDate: last,
      helpText: '目标期限',
    );
    if (mounted && day != null) _due.text = homeDateKey(day);
  }

  List<Widget> _goalFields() => [
    const SizedBox(height: 16),
    TextField(
      controller: _due,
      enabled: !_saving,
      decoration: InputDecoration(
        labelText: '目标期限',
        hintText: '选填，YYYY-MM-DD',
        suffixIcon: IconButton(
          tooltip: '选择期限',
          icon: const Icon(Icons.calendar_month_outlined),
          onPressed: _saving ? null : _pickDeadline,
        ),
      ),
    ),
    const SizedBox(height: 16),
    TextField(
      controller: _progress,
      enabled: !_saving,
      keyboardType: TextInputType.number,
      onChanged: (value) {
        final done = int.tryParse(value) == 100;
        if (done || _status == AiGoalStatus.completed) {
          setState(
            () => _status = done ? AiGoalStatus.completed : AiGoalStatus.active,
          );
        }
      },
      decoration: const InputDecoration(
        labelText: '进度（%）',
        hintText: '选填，0–100',
      ),
    ),
    const SizedBox(height: 12),
    Wrap(
      spacing: 8,
      children: [
        for (final status in AiGoalStatus.values)
          ChoiceChip(
            label: Text(status.label),
            selected: _status == status,
            onSelected: _saving
                ? null
                : (_) => setState(() {
                    if (status == AiGoalStatus.completed) {
                      _progress.text = '100';
                    } else if (_status == AiGoalStatus.completed) {
                      _progress.clear();
                    }
                    _status = status;
                  }),
          ),
      ],
    ),
    SwitchListTile.adaptive(
      contentPadding: EdgeInsets.zero,
      title: const Text('持续跟进这个目标'),
      subtitle: const Text('在个人记忆页显示。可在首页「目标跟进」开启本机定时提醒。暂停或完成后不提醒。'),
      value: _follow && _status != AiGoalStatus.completed,
      onChanged: _saving || _status == AiGoalStatus.completed
          ? null
          : (value) => setState(() => _follow = value),
    ),
  ];

  List<Widget> _experienceFields() {
    final courses = {
      for (final c in _hub?.courses ?? const <CourseHubCourse>[])
        if (c.name.trim().isNotEmpty) c.name.trim(),
    };
    return [
      const SizedBox(height: 16),
      TextField(
        controller: _course,
        enabled: !_saving,
        decoration: InputDecoration(
          labelText: '课程',
          hintText: '选填，输入课程名',
          suffixIcon: courses.isEmpty
              ? null
              : PopupMenuButton<String>(
                  tooltip: '选择已加载课程',
                  enabled: !_saving,
                  icon: const Icon(Icons.school_outlined),
                  itemBuilder: (_) => [
                    for (final name in courses)
                      PopupMenuItem(
                        value: name,
                        child: UiScopeBoundary(
                          generation: widget.generation,
                          child: Text(name),
                        ),
                      ),
                  ],
                  onSelected: (name) {
                    _course.text = name;
                    _term.text =
                        uiNonBlank(_hub?.termName) ?? _hub?.termCode ?? '';
                  },
                ),
        ),
      ),
      const SizedBox(height: 16),
      TextField(
        controller: _term,
        enabled: !_saving,
        decoration: const InputDecoration(
          labelText: '学期',
          hintText: '选填，例如 2026 秋季',
        ),
      ),
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        value: _favorite,
        onChanged: _saving
            ? null
            : (value) => setState(() => _favorite = value == true),
        title: const Text('收藏知识点'),
        subtitle: const Text('复习时先看主题，再翻看笔记。'),
      ),
    ];
  }

  Future<void> _save() async {
    if (_saving) return;
    final topic = _topic.text.trim();
    final text = _text.text.trim();
    if (topic.isEmpty || text.isEmpty) {
      setState(() => _error = '请填写主题和内容');
      return;
    }
    if (_goalError() case final error?) {
      setState(() => _error = error);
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
        study: _study(),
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
        if (_kind == AiMemoryKind.goal) ..._goalFields(),
        if (_kind == AiMemoryKind.learningExperience) ..._experienceFields(),
        const SizedBox(height: 12),
        const Text('本轮授权参考记忆时，模型服务可能收到匹配的正文。学习信息不会随正文自动发送。'),
      ],
    ),
  );
}
