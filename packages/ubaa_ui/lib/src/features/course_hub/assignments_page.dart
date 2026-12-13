import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/refresh.dart' show PullToRefresh;
import '../../shared/text.dart' show uiNonBlank;
import '../../shared/when.dart' show uiCampusNow;
import '../../theme.dart' show UbaaTheme;
import '../agenda/format.dart' show AgendaAccess;
import '../coursework/assignment_content.dart' show AssignmentCard;
import '../assistant/suggestions.dart';
import 'course_format.dart';
import 'entries.dart';
import 'local_todo_card.dart';

/// 全部作业：SPOC 与希冀跨课程平铺，按截止时间排；可按课程筛选。
/// 已截止未交、已提交两组折叠在后；来源不全时提示，不误报“没有作业”。
class CourseHubAssignmentsPage extends StatefulWidget {
  const CourseHubAssignmentsPage({
    super.key,
    required this.snapshot,
    required this.onOpenAssignment,
    this.onRefresh,
    this.agendaAccess,
    this.courseHub,
  });
  final CourseHubSnapshot snapshot;
  final ValueChanged<FeatureReadNavigation> onOpenAssignment;
  final Future<void> Function()? onRefresh;
  final AgendaAccess? agendaAccess;
  final ValueListenable<CourseHubSnapshot>? courseHub;

  @override
  State<CourseHubAssignmentsPage> createState() =>
      _CourseHubAssignmentsPageState();
}

class _CourseHubAssignmentsPageState extends State<CourseHubAssignmentsPage> {
  String? _course; // null = 全部课程
  var _overdueOpen = false, _otherOpen = false, _busy = false;
  late final CourseHubLocalTodoInteractor _interactor =
      CourseHubLocalTodoInteractor(
        context: () => context,
        isMounted: () => mounted,
        setBusy: (v) {
          if (mounted) setState(() => _busy = v);
        },
        isBusy: () => _busy,
        agendaAccess: widget.agendaAccess,
        courseHub: widget.courseHub,
      );

  @override
  void didUpdateWidget(covariant CourseHubAssignmentsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _interactor.updateScope(oldWidget.agendaAccess, widget.agendaAccess);
    _interactor.courseHub = widget.courseHub;
  }

  @override
  void dispose() {
    _interactor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hub = widget.snapshot;
    final now = uiCampusNow();
    final all = sortCourseHubByDue(hub.allAssignments);
    final allLocal = sortCourseHubLocalTodos(hub.allLocalTodos);
    final courseNames = {for (final c in hub.courses) c.key: c.name};
    // 课程名优先用课程中心里的名字，对不上的沿用作业/待办自带的课程名。
    String courseOf(CourseHubAssignment a) =>
        a.courseName ??
        (uiNonBlank(courseHubAssignmentCourse(a.detail)) ?? '其他');
    String localCourseOf(AgendaEntry e) {
      final key = e.local?.content.courseKey?.trim();
      if (key != null && courseNames[key] != null) return courseNames[key]!;
      return uiNonBlank(e.local?.content.courseName) ?? '其他';
    }

    // 筛选按学习页的课程顺序排列，对不上课程的作业按课程名排在后面。
    final present = {
      for (final a in all) courseOf(a),
      for (final e in allLocal) localCourseOf(e),
    };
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
    final visibleLocal = [
      for (final e in allLocal)
        if (_course == null || localCourseOf(e) == _course) e,
    ];
    final pending = <CourseHubAssignment>[];
    final overdue = <CourseHubAssignment>[];
    final other = <CourseHubAssignment>[];
    for (final a in visible) {
      switch (courseHubAssignmentBucket(a, now)) {
        case CourseHubBucket.pending:
          pending.add(a);
        case CourseHubBucket.overdue:
          overdue.add(a);
        case CourseHubBucket.other:
          other.add(a);
      }
    }
    final pendingLocal = <AgendaEntry>[];
    final overdueLocal = <AgendaEntry>[];
    final doneLocal = <AgendaEntry>[];
    for (final e in visibleLocal) {
      switch (courseHubLocalTodoBucket(e, now)) {
        case CourseHubBucket.pending:
          pendingLocal.add(e);
        case CourseHubBucket.overdue:
          overdueLocal.add(e);
        case CourseHubBucket.other:
          doneLocal.add(e);
      }
    }
    final wide = MediaQuery.sizeOf(context).width >= 740;
    final rows = _buildRows(
      courses: courses,
      labels: (assignment: courseOf, local: localCourseOf),
      now: now,
      assignments: (pending: pending, overdue: overdue, other: other),
      localTodos: (
        pending: pendingLocal,
        overdue: overdueLocal,
        done: doneLocal,
      ),
      wide: wide,
    );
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

  List<WidgetBuilder> _buildRows({
    required List<String> courses,
    required ({
      String Function(CourseHubAssignment) assignment,
      String Function(AgendaEntry) local,
    })
    labels,
    required DateTime now,
    required ({
      List<CourseHubAssignment> pending,
      List<CourseHubAssignment> overdue,
      List<CourseHubAssignment> other,
    })
    assignments,
    required ({
      List<AgendaEntry> pending,
      List<AgendaEntry> overdue,
      List<AgendaEntry> done,
    })
    localTodos,
    required bool wide,
  }) {
    final notices = courseHubAssignmentNotices(widget.snapshot, const [
      (CourseHubSource.spocAssignments, 'SPOC 作业'),
      (CourseHubSource.judgeAssignments, '希冀作业'),
    ]);
    Widget item(CourseHubAssignment a) =>
        _buildAssignmentRow(a, labels.assignment, wide);
    Widget localItem(AgendaEntry e) => _buildLocalTodoRow(e, labels.local, now);
    final pending = assignments.pending;
    final suggestion = pending.isEmpty
        ? null
        : assignmentSuggestion(
            context,
            pending.length,
            courseHubDue(pending.first.detail),
          );
    final rows = <WidgetBuilder>[
      if (courses.length > 1) (_) => _buildCourseChips(courses),
      (_) => const SizedBox(height: 12),
      ...courseHubNoticeRows(notices, onRetry: widget.onRefresh),
      if (suggestion != null) (_) => suggestion,
      for (final a in pending) (_) => item(a),
      ..._buildPendingLocalRows(localTodos.pending, localItem),
      if (assignments.pending.isEmpty && localTodos.pending.isEmpty)
        (_) => CourseHubEmptyPending(
          partial: courseHubHasIncompleteSources(widget.snapshot, const [
            CourseHubSource.spocAssignments,
            CourseHubSource.judgeAssignments,
          ]),
        ),
      ..._buildCollapsibleRows(
        title: assignments.overdue.isEmpty ? '已截止未完成' : '已截止未交',
        expanded: _overdueOpen,
        onToggle: () => setState(() => _overdueOpen = !_overdueOpen),
        assignments: assignments.overdue,
        localTodos: localTodos.overdue,
        item: item,
        localItem: localItem,
      ),
      ..._buildCollapsibleRows(
        title: assignments.other.isEmpty ? '已完成' : '已提交与其他',
        expanded: _otherOpen,
        onToggle: () => setState(() => _otherOpen = !_otherOpen),
        assignments: assignments.other,
        localTodos: localTodos.done,
        item: item,
        localItem: localItem,
      ),
    ];
    return rows;
  }

  Widget _buildCourseChips(List<String> courses) => SingleChildScrollView(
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
  );

  List<WidgetBuilder> _buildPendingLocalRows(
    List<AgendaEntry> pendingLocal,
    Widget Function(AgendaEntry) localItem,
  ) {
    if (pendingLocal.isEmpty) return const [];
    final theme = Theme.of(context);
    return [
      (_) => Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 8),
        child: Text(
          '自建待办 · ${pendingLocal.length}',
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w500,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
      for (final e in pendingLocal) (_) => localItem(e),
    ];
  }

  List<WidgetBuilder> _buildCollapsibleRows({
    required String title,
    required bool expanded,
    required VoidCallback onToggle,
    required List<CourseHubAssignment> assignments,
    required List<AgendaEntry> localTodos,
    required Widget Function(CourseHubAssignment) item,
    required Widget Function(AgendaEntry) localItem,
  }) {
    final count = assignments.length + localTodos.length;
    if (count == 0) return const [];
    return [
      (_) => CourseHubCollapseHeader(
        title: title,
        count: count,
        expanded: expanded,
        onTap: onToggle,
      ),
      if (expanded) ...[
        for (final a in assignments) (_) => item(a),
        for (final e in localTodos) (_) => localItem(e),
      ],
    ];
  }

  Widget _buildAssignmentRow(
    CourseHubAssignment a,
    String Function(CourseHubAssignment) courseOf,
    bool wide,
  ) {
    final theme = Theme.of(context);
    return Padding(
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
            agendaCompleted: a.agendaCompleted,
            onNavigate: (target) async => widget.onOpenAssignment(target),
          ),
        ],
      ),
    );
  }

  Widget _buildLocalTodoRow(
    AgendaEntry e,
    String Function(AgendaEntry) localCourseOf,
    DateTime now,
  ) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 4),
            child: Text(
              '${localCourseOf(e)} · 自建待办',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          CourseHubLocalTodoCard(
            entry: e,
            now: now,
            busy: _busy,
            onToggleComplete: widget.agendaAccess?.service == null
                ? null
                : () => unawaited(_interactor.toggleComplete(e)),
            onTap: () => unawaited(
              _interactor.openDetail(
                e,
                onOpenCourse: CourseHubEntries.of(
                  context,
                )?.course(e.local?.content.courseKey),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
