import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/schedule_values.dart' show uiWeekdays;
import '../../shared/text.dart' show uiNonBlank;
import '../../shared/when.dart' show uiClock, uiDay, uiParseCampusTime;
import '../agenda/format.dart' show agendaCachedValue;

final _teacherSplit = RegExp(r'\s*[,，、]\s*');

/// 作业在课程中心里的三种去向，口径与 SPOC、希冀列表的默认筛选一致：
/// 未提交（希冀含部分提交）且未过截止 → 待交；未提交且已过截止 → 已截止未交；
/// 其余（已提交、状态未知）→ 其他。
enum CourseHubBucket { pending, overdue, other }

CourseHubBucket courseHubBucket(
  FeatureDetail detail,
  DateTime now, {
  bool? agendaCompleted,
}) {
  if (agendaCompleted == true) return CourseHubBucket.other;
  final (status, due, spoc) = switch (detail.presentation) {
    SpocAssignmentPresentation p => (p.status, p.dueTime, true),
    JudgeAssignmentPresentation p => (p.status, p.dueTime, false),
    // structure: open-set 课程主页仅消费 SPOC 与希冀作业表现类型
    _ => (AssignmentSubmissionStatus.unknown, null, true),
  };
  final unfinished =
      agendaCompleted == false ||
      status == AssignmentSubmissionStatus.unsubmitted ||
      (!spoc && status == AssignmentSubmissionStatus.partial);
  if (!unfinished) return CourseHubBucket.other;
  final deadline = uiParseCampusTime(due);
  if (deadline != null && !deadline.isAfter(now)) {
    return CourseHubBucket.overdue;
  }
  return CourseHubBucket.pending;
}

CourseHubBucket courseHubAssignmentBucket(
  CourseHubAssignment item,
  DateTime now,
) => courseHubBucket(item.detail, now, agendaCompleted: item.agendaCompleted);

DateTime? courseHubDue(FeatureDetail detail) =>
    uiParseCampusTime(switch (detail.presentation) {
      SpocAssignmentPresentation p => p.dueTime,
      JudgeAssignmentPresentation p => p.dueTime,
      // structure: open-set 课程主页仅解析 SPOC 与希冀作业截止时间
      _ => null,
    });

/// 截止时间升序；没有截止时间的排在最后，再按标题稳定排序。
int courseHubByDue(FeatureDetail a, FeatureDetail b) {
  final x = courseHubDue(a), y = courseHubDue(b);
  final order = x == null
      ? (y == null ? 0 : 1)
      : (y == null ? -1 : x.compareTo(y));
  return order != 0 ? order : a.title.compareTo(b.title);
}

/// 按截止时间升序排列；提前只解析一次截止时间，避免比较器内重复正则解析。
List<CourseHubAssignment> sortCourseHubByDue(
  Iterable<CourseHubAssignment> items,
) {
  final keyed = [
    for (final item in items) (item: item, due: courseHubDue(item.detail)),
  ];
  keyed.sort((a, b) {
    final x = a.due, y = b.due;
    final order = x == null
        ? (y == null ? 0 : 1)
        : (y == null ? -1 : x.compareTo(y));
    return order != 0
        ? order
        : a.item.detail.title.compareTo(b.item.detail.title);
  });
  return [for (final entry in keyed) entry.item];
}

CourseHubBucket courseHubLocalTodoBucket(AgendaEntry entry, DateTime now) {
  if (entry.completed) return CourseHubBucket.other;
  final due = agendaCachedValue(entry.local?.content.due);
  if (due != null && !due.isAfter(now)) {
    return CourseHubBucket.overdue;
  }
  return CourseHubBucket.pending;
}

List<AgendaEntry> sortCourseHubLocalTodos(Iterable<AgendaEntry> items) {
  final keyed = [
    for (final entry in items)
      (entry: entry, due: agendaCachedValue(entry.local?.content.due)),
  ];
  keyed.sort((a, b) {
    final x = a.due, y = b.due;
    final order = x == null
        ? (y == null ? 0 : 1)
        : (y == null ? -1 : x.compareTo(y));
    if (order != 0) return order;
    final titleOrder = (a.entry.local?.content.title ?? '').compareTo(
      b.entry.local?.content.title ?? '',
    );
    if (titleOrder != 0) return titleOrder;
    final idOrder = (a.entry.local?.itemId ?? '').compareTo(
      b.entry.local?.itemId ?? '',
    );
    return idOrder != 0
        ? idOrder
        : (a.entry.local?.recurrenceId ?? '').compareTo(
            b.entry.local?.recurrenceId ?? '',
          );
  });
  return [for (final item in keyed) item.entry];
}

String courseHubAssignmentCourse(FeatureDetail detail) =>
    switch (detail.presentation) {
      SpocAssignmentPresentation p => p.courseName,
      JudgeAssignmentPresentation p => p.courseName,
      // structure: open-set 课程主页仅从 SPOC 与希冀作业读取课程名称
      _ => '',
    };

/// 课程中心给出的是时刻（UTC），显示前换成校园时区的钟面时间。
DateTime courseHubCampus(DateTime instant) => homeCampusTime(instant);

/// “14:00”：时刻按校园时区显示。
String courseHubClock(DateTime instant) => uiClock(courseHubCampus(instant));

/// “今天 14:00” “明天 08:00” “周三 09:50” “12月3日 08:00”。
/// instant 是时刻；now 是校园钟面时间（uiCampusNow 的结果）。
String courseHubWhen(DateTime instant, DateTime now) {
  final start = courseHubCampus(instant);
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(start.year, start.month, start.day);
  final days = day.difference(today).inDays;
  final label = switch (days) {
    0 => '今天',
    1 => '明天',
    2 => '后天',
    < 7 => '周${'一二三四五六日'[start.weekday - 1]}',
    _ => uiDay(start, now: now),
  };
  return '$label ${uiClock(start)}';
}

/// 一条每周排课：“星期三 · 第 3–4 节 · 09:50–11:25”。
String? courseHubSlotWhen(ScheduleCoursePresentation p) {
  final day = p.dayOfWeek;
  final parts = [
    if (day != null && day >= 1 && day <= 7) uiWeekdays[day - 1],
    if (p.beginSection case final s?)
      p.endSection == null || p.endSection == s
          ? '第 $s 节'
          : '第 $s–${p.endSection} 节',
    if (uiNonBlank(p.beginTime) case final b?)
      if (uiNonBlank(p.endTime) case final e?) '$b–$e' else b,
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// 教师名统一用顿号分隔；上游有的用逗号连写在一个字段里。
String? courseHubTeachers(List<String> teachers) {
  final names = [
    for (final t in teachers)
      for (final n in t.split(_teacherSplit))
        if (n.trim().isNotEmpty) n.trim(),
  ];
  return names.isEmpty ? null : {...names}.join('、');
}

/// 课程作业与全部作业页共用的无待交提示。
class CourseHubEmptyPending extends StatelessWidget {
  const CourseHubEmptyPending({super.key, required this.partial});

  final bool partial;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.task_alt_outlined,
              size: 32,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 8),
            Text(
              partial ? '已加载的作业里没有待交项' : '没有待交作业',
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 作业列表使用的轻量折叠组头，避免一次性挂载大量折叠卡片。
class CourseHubCollapseHeader extends StatelessWidget {
  const CourseHubCollapseHeader({
    super.key,
    required this.title,
    required this.count,
    required this.expanded,
    required this.onTap,
  });

  final String title;
  final int count;
  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text('$title（$count）'),
    trailing: Icon(expanded ? Icons.expand_less : Icons.expand_more),
    onTap: onTap,
  );
}

/// 判断待追踪作业来源是否仍未完整就绪，仅用于避免空白空态误报“没有待交”。
bool courseHubHasIncompleteSources(
  CourseHubSnapshot hub,
  List<CourseHubSource> tracked,
) => tracked.any((source) {
  final state = hub.sources[source]?.state;
  return state != null && state != CourseHubSourceState.ready;
});

/// 把作业来源分成「正在更新」和真实失败两组；notLoaded/loading/stale/partial 等不弹报错条，
/// 但明确失败（`CourseHubSourceState.failed`）必须如实提示并提供重试入口。
({List<String> loading, List<String> incomplete}) courseHubAssignmentNotices(
  CourseHubSnapshot hub,
  List<(CourseHubSource, String)> tracked,
) {
  final loading = <String>[];
  final incomplete = <String>[];
  for (final (source, label) in tracked) {
    final state = hub.sources[source]?.state;
    if (state == CourseHubSourceState.loading) {
      loading.add(label);
    } else if (state == CourseHubSourceState.failed) {
      incomplete.add(label);
    }
  }
  return (loading: loading, incomplete: incomplete);
}

/// 作业来源仍在后台更新时的轻量提示，与错误重试条区分。
class CourseHubLoadingNotice extends StatelessWidget {
  const CourseHubLoadingNotice({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    return Semantics(
      liveRegion: true,
      child: Row(
        children: [
          Icon(Icons.sync, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodyMedium?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

/// 生成作业列表顶部的轻量状态提示；仅对真实失败来源展示错误与重试按钮。
List<WidgetBuilder> courseHubNoticeRows(
  ({List<String> loading, List<String> incomplete}) notices, {
  Future<void> Function()? onRetry,
}) => [
  if (notices.loading.isNotEmpty)
    (_) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: CourseHubLoadingNotice(
        message: '正在更新${notices.loading.join('、')}',
      ),
    ),
  if (notices.incomplete.isNotEmpty)
    (context) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Icon(
            Icons.error_outline,
            size: 18,
            color: Theme.of(context).colorScheme.error,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${notices.incomplete.join('、')}加载失败，可能遗漏待交作业',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ),
          if (onRetry != null)
            TextButton(onPressed: onRetry, child: const Text('重试')),
        ],
      ),
    ),
];
