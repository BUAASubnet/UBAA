import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/when.dart' show uiClock;
import 'suggestions.dart';

String _when(DateTime at) => '${homeDateKey(at)} ${uiClock(at)}';

/// 只比较同一账号内两次已完成的投影，不把离线缓存恢复当作新增任务。
class HomeSuggestions extends StatefulWidget {
  const HomeSuggestions({
    required this.state,
    required this.tasks,
    required this.now,
    super.key,
  });
  final HomeState state;
  final List<HomeTodo> tasks;
  final DateTime now;
  @override
  State<HomeSuggestions> createState() => _HomeSuggestionsState();
}

class _HomeSuggestionsState extends State<HomeSuggestions> {
  Map<(FeatureId, String), DateTime>? _previous;
  ({(FeatureId, String) key, DateTime? before, DateTime due, String day})?
  _change;

  @override
  void initState() {
    super.initState();
    _observe();
  }

  @override
  void didUpdateWidget(HomeSuggestions oldWidget) {
    super.didUpdateWidget(oldWidget);
    _observe();
  }

  bool get _ready {
    final state = widget.state;
    return state.projected &&
        !state.busy &&
        !state.refining &&
        !state.offline &&
        state.projectionFailure == null;
  }

  void _observe() {
    if (!_ready) return;
    final now = widget.now;
    final today = homeDateKey(now);
    final next = {
      for (final task in widget.tasks)
        if (task.local ||
            task.feature == FeatureId.spoc ||
            task.feature == FeatureId.judge)
          if (task.deadline case final due? when due.isAfter(now))
            (task.feature, task.id): due,
    };
    final old = _previous;
    _previous = next;
    if (old == null) return;
    if (_change?.day != today || next[_change?.key] != _change?.due) {
      _change = null;
    }
    for (final entry in next.entries) {
      final before = old[entry.key];
      if (before == entry.value ||
          entry.value.difference(now) > const Duration(days: 7)) {
        continue;
      }
      if (_change == null || entry.value.isBefore(_change!.due)) {
        _change = (
          key: entry.key,
          before: before,
          due: entry.value,
          day: today,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ask = AssistantSuggestions.of(context);
    if (ask == null || !_ready) return const SizedBox.shrink();
    final change = _change;
    if (change != null) {
      final before = change.before;
      final title = before == null
          ? '新增待办，截止'
          : change.due.isBefore(before)
          ? '截止提前至'
          : '截止推迟至';
      final details = before == null
          ? '新增了一项待办，截止时间是'
          : '一项待办的截止时间从 ${_when(before)} 改到';
      return Row(
        children: [
          Expanded(
            child: TextButton.icon(
              icon: const Icon(Icons.auto_awesome_outlined),
              label: Text('$title ${_when(change.due)}，调整计划'),
              onPressed: () {
                setState(() => _change = null);
                ask(
                  '$details ${_when(change.due)}（北京时间）。请根据变化帮我重新分配时间，留出检查时间。',
                );
              },
            ),
          ),
          IconButton(
            tooltip: '忽略这条建议',
            onPressed: () => setState(() => _change = null),
            icon: const Icon(Icons.close),
          ),
        ],
      );
    }
    final schedule = widget.state.schedule;
    final courses = [
      for (final detail in schedule.snapshot.details)
        if (detail.presentation case final TodayCoursePresentation course)
          if (homeCoursePeriod(course.time, schedule.day) case final period?)
            (name: detail.title, at: period.start),
    ]..sort((a, b) => a.at.compareTo(b.at));
    final next = courses.where((e) => e.at.isAfter(widget.now)).firstOrNull;
    if (next == null) return const SizedBox.shrink();
    final count = widget.tasks
        .where(
          (e) =>
              e.deadline?.isAfter(widget.now) == true &&
              !e.deadline!.isAfter(next.at),
        )
        .length;
    return assistantSuggestion(
          context,
          '安排 ${uiClock(next.at)} 上课前的时间',
          '北京时间 ${_when(next.at)} 有一节《${next.name}》，首页显示课前截止的待办有 $count 项。请帮我安排预习和准备时间。',
        ) ??
        const SizedBox.shrink();
  }
}
