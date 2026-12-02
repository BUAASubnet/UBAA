import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../common/state_panel.dart' show UiInlineRetry;
import '../../shared/refresh.dart' show PullToRefresh;
import '../../shared/text.dart' show uiNonBlank;
import '../../shared/when.dart' show uiCampusNow;
import '../../theme.dart' show UbaaTheme;
import '../coursework/assignment_content.dart' show AssignmentCard;
import 'course_format.dart';

/// 全部作业：SPOC 与希冀跨课程平铺，按截止时间排；可按课程筛选。
/// 已截止未交、已提交两组折叠在后；来源不全时提示，不误报“没有作业”。
class CourseHubAssignmentsPage extends StatefulWidget {
  const CourseHubAssignmentsPage({
    super.key,
    required this.snapshot,
    required this.onOpenAssignment,
    this.onRefresh,
  });
  final CourseHubSnapshot snapshot;
  final ValueChanged<FeatureReadNavigation> onOpenAssignment;
  final Future<void> Function()? onRefresh;

  @override
  State<CourseHubAssignmentsPage> createState() =>
      _CourseHubAssignmentsPageState();
}

class _CourseHubAssignmentsPageState extends State<CourseHubAssignmentsPage> {
  String? _course; // null = 全部课程
  var _overdueOpen = false, _otherOpen = false;

  @override
  Widget build(BuildContext context) {
    final hub = widget.snapshot;
    final now = uiCampusNow();
    final all = sortCourseHubByDue(hub.allAssignments);
    // 课程名优先用课程中心里的名字，对不上的沿用作业自带的课程名。
    String courseOf(CourseHubAssignment a) =>
        a.courseName ??
        (uiNonBlank(courseHubAssignmentCourse(a.detail)) ?? '其他');
    // 筛选按学习页的课程顺序排列，对不上课程的作业按课程名排在后面。
    final present = {for (final a in all) courseOf(a)};
    final ordered = [
      for (final c in hub.courses)
        if (present.contains(c.name)) c.name,
    ];
    final courses = [
      ...ordered,
      ...(present.difference(ordered.toSet()).toList()..sort()),
    ];
    final visible = [
      for (final a in all)
        if (_course == null || courseOf(a) == _course) a,
    ];
    final pending = <CourseHubAssignment>[];
    final overdue = <CourseHubAssignment>[];
    final other = <CourseHubAssignment>[];
    for (final a in visible) {
      switch (courseHubBucket(a.detail, now)) {
        case CourseHubBucket.pending:
          pending.add(a);
        case CourseHubBucket.overdue:
          overdue.add(a);
        case CourseHubBucket.other:
          other.add(a);
      }
    }
    final wide = MediaQuery.sizeOf(context).width >= 740;
    final rows = _buildRows(courses, courseOf, pending, overdue, other, wide);
    return PullToRefresh(
      onRefresh: widget.onRefresh ?? () async {},
      child: ListView.builder(
        key: const ValueKey('course-hub-all-assignments'),
        padding: UbaaTheme.pageInsets(context, top: 8, bottom: 24),
        itemCount: rows.length,
        itemBuilder: (context, index) => rows[index](context),
      ),
    );
  }

  List<WidgetBuilder> _buildRows(
    List<String> courses,
    String Function(CourseHubAssignment) courseOf,
    List<CourseHubAssignment> pending,
    List<CourseHubAssignment> overdue,
    List<CourseHubAssignment> other,
    bool wide,
  ) {
    final hub = widget.snapshot;
    final theme = Theme.of(context);
    bool complete(CourseHubSource source) {
      final state = hub.sources[source]?.state;
      return state == CourseHubSourceState.ready ||
          state == CourseHubSourceState.notApplicable;
    }

    final missing = [
      if (!complete(CourseHubSource.spocAssignments)) 'SPOC 作业',
      if (!complete(CourseHubSource.judgeAssignments)) '希冀作业',
    ];
    Widget item(CourseHubAssignment a) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 4),
            child: Text(
              '${courseOf(a)} · ${a.feature == FeatureId.spoc ? 'SPOC' : '希冀'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          AssignmentCard(
            detail: a.detail,
            wide: wide,
            onNavigate: (target) async => widget.onOpenAssignment(target),
          ),
        ],
      ),
    );
    return [
      if (courses.length > 1)
        (_) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final name in [null, ...courses])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(name ?? '全部课程'),
                    selected: _course == name,
                    onSelected: (_) => setState(() => _course = name),
                  ),
                ),
            ],
          ),
        ),
      (_) => const SizedBox(height: 12),
      if (missing.isNotEmpty)
        (_) => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: UiInlineRetry(
            message: '${missing.join('、')}未加载完整',
            onRetry: widget.onRefresh == null
                ? null
                : () => widget.onRefresh!(),
          ),
        ),
      for (final a in pending) (_) => item(a),
      if (pending.isEmpty)
        (_) => CourseHubEmptyPending(partial: missing.isNotEmpty),
      if (overdue.isNotEmpty) ...[
        (_) => CourseHubCollapseHeader(
          title: '已截止未交',
          count: overdue.length,
          expanded: _overdueOpen,
          onTap: () => setState(() => _overdueOpen = !_overdueOpen),
        ),
        if (_overdueOpen)
          for (final a in overdue) (_) => item(a),
      ],
      if (other.isNotEmpty) ...[
        (_) => CourseHubCollapseHeader(
          title: '已提交与其他',
          count: other.length,
          expanded: _otherOpen,
          onTap: () => setState(() => _otherOpen = !_otherOpen),
        ),
        if (_otherOpen)
          for (final a in other) (_) => item(a),
      ],
    ];
  }
}
