import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/when.dart' show uiCampusNow;
import '../../theme.dart';
import 'memory_editor.dart';

extension StudySummary on AiMemory {
  String get courseLabel => [?study?.course, ?study?.term].join(' · ');

  String get studyLabel {
    final data = study;
    if (data == null) return '';
    if (kind == AiMemoryKind.goal) {
      return [
        (data.status ?? AiGoalStatus.active).label,
        if (data.progress case final progress?) '$progress%',
        if (data.dueDate case final date?) '$date 到期',
      ].join(' · ');
    }
    return [
      if (data.favorite) '已收藏',
      if (courseLabel.isNotEmpty) courseLabel,
    ].join(' · ');
  }
}

List<AiMemory> activeGoals(List<AiMemory> items) {
  final goals = [
    for (final item in items)
      if (item.kind == AiMemoryKind.goal &&
          item.study?.followUp == true &&
          (item.study?.progress ?? 0) < 100 &&
          item.study?.status == AiGoalStatus.active)
        item,
  ];
  goals.sort((a, b) {
    final x = a.study!.dueDate;
    final y = b.study!.dueDate;
    if (x == null) return y == null ? 0 : 1;
    return y == null ? -1 : x.compareTo(y);
  });
  return goals;
}

Widget? goalReminder(List<AiMemory> items, ValueChanged<AiMemory>? edit) {
  final goals = activeGoals(items);
  if (goals.isEmpty) return null;
  final today = homeDateKey(uiCampusNow());
  String when(AiMemory item) {
    final date = item.study!.dueDate;
    if (date == null) return '待跟进';
    if (date == today) return '今天到期';
    return date.compareTo(today) < 0 ? '$date 已过期' : '$date 到期';
  }

  const icon = Icon(Icons.notifications_none);
  final first = goals.first;
  return Card.outlined(
    child: goals.length == 1
        ? ListTile(
            leading: icon,
            title: Text('目标提醒 · ${when(first)}'),
            subtitle: Text(first.topic),
            trailing: const Icon(Icons.chevron_right),
            onTap: edit == null ? null : () => edit(first),
          )
        : ExpansionTile(
            leading: icon,
            title: Text('目标提醒 · ${goals.length} 项'),
            subtitle: Text('最早：${when(first)}'),
            children: [
              for (final goal in goals)
                ListTile(
                  title: Text(goal.topic),
                  subtitle: Text(when(goal)),
                  onTap: edit == null ? null : () => edit(goal),
                ),
            ],
          ),
  );
}

/// 不把跨课程的笔记拼入模型上下文。每次切换卡片，先隐藏答案。
class StudyReviewPage extends StatefulWidget {
  const StudyReviewPage({required this.notes, super.key});
  final List<AiMemory> notes;
  @override
  State<StudyReviewPage> createState() => _StudyReviewPageState();
}

class _StudyReviewPageState extends State<StudyReviewPage> {
  late final _all = List.of(widget.notes)
    ..sort((a, b) {
      final byTopic = a.topic.compareTo(b.topic);
      return byTopic == 0 ? a.courseLabel.compareTo(b.courseLabel) : byTopic;
    });
  late final _favorites = _all.where((e) => e.study?.favorite == true).toList();
  bool _onlyFavorites = false;
  bool _revealed = false;
  int _index = 0;

  void _move(int index) => setState(() {
    _index = index;
    _revealed = false;
  });

  @override
  Widget build(BuildContext context) {
    final notes = _onlyFavorites ? _favorites : _all;
    final current = notes[_index];
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('跨课程复习')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: UbaaTheme.pageInsets(context, top: 12, bottom: 20),
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text('第 ${_index + 1} / ${notes.length} 张'),
                    ),
                    if (_favorites.isNotEmpty &&
                        _favorites.length != _all.length)
                      FilterChip(
                        label: const Text('仅看收藏'),
                        selected: _onlyFavorites,
                        onSelected: (value) {
                          _onlyFavorites = value;
                          _move(0);
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (current.studyLabel.isNotEmpty)
                          Text(
                            current.studyLabel,
                            style: theme.textTheme.labelLarge,
                          ),
                        const SizedBox(height: 12),
                        Text(
                          current.topic,
                          style: theme.textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 20),
                        if (_revealed)
                          SelectableText(current.text)
                        else
                          const Text('先回忆这个知识点，再对照自己的笔记。'),
                        const SizedBox(height: 12),
                        TextButton.icon(
                          onPressed: () =>
                              setState(() => _revealed = !_revealed),
                          icon: Icon(
                            _revealed
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                          ),
                          label: Text(_revealed ? '隐藏笔记' : '查看笔记'),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    TextButton(
                      onPressed: _index == 0 ? null : () => _move(_index - 1),
                      child: const Text('上一张'),
                    ),
                    if (_index + 1 < notes.length)
                      FilledButton(
                        onPressed: () => _move(_index + 1),
                        child: const Text('下一张'),
                      )
                    else
                      FilledButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('结束复习'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
