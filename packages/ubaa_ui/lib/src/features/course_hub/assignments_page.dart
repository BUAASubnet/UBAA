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
      switch (courseHubBucket(a.detail, now)) {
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
      courses,
      courseOf,
      localCourseOf,
      now,
      pending,
      overdue,
      other,
      pendingLocal,
      overdueLocal,
      doneLocal,
      wide,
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

  List<WidgetBuilder> _buildRows(
    List<String> courses,
    String Function(CourseHubAssignment) courseOf,
    String Function(AgendaEntry) localCourseOf,
    DateTime now,
    List<CourseHubAssignment> pending,
    List<CourseHubAssignment> overdue,
    List<CourseHubAssignment> other,
    List<AgendaEntry> pendingLocal,
    List<AgendaEntry> overdueLocal,
    List<AgendaEntry> doneLocal,
    bool wide,
  ) {
    final hub = widget.snapshot;
    final theme = Theme.of(context);
    final notices = courseHubAssignmentNotices(hub, const [
      (CourseHubSource.spocAssignments, 'SPOC 作业'),
      (CourseHubSource.judgeAssignments, '希冀作业'),
    ]);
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
    Widget localItem(AgendaEntry e) => Padding(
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
    final overdueCount = overdue.length + overdueLocal.length;
    final doneCount = other.length + doneLocal.length;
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
      ...courseHubNoticeRows(notices, onRetry: widget.onRefresh),
      for (final a in pending) (_) => item(a),
      if (pendingLocal.isNotEmpty) ...[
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
      ],
      if (pending.isEmpty && pendingLocal.isEmpty)
        (_) => CourseHubEmptyPending(
          partial: notices.loading.isNotEmpty || notices.incomplete.isNotEmpty,
        ),
      if (overdueCount > 0) ...[
        (_) => CourseHubCollapseHeader(
          title: overdue.isEmpty ? '已截止未完成' : '已截止未交',
          count: overdueCount,
          expanded: _overdueOpen,
          onTap: () => setState(() => _overdueOpen = !_overdueOpen),
        ),
        if (_overdueOpen) ...[
          for (final a in overdue) (_) => item(a),
          for (final e in overdueLocal) (_) => localItem(e),
        ],
      ],
      if (doneCount > 0) ...[
        (_) => CourseHubCollapseHeader(
          title: other.isEmpty ? '已完成' : '已提交与其他',
          count: doneCount,
          expanded: _otherOpen,
          onTap: () => setState(() => _otherOpen = !_otherOpen),
        ),
        if (_otherOpen) ...[
          for (final a in other) (_) => item(a),
          for (final e in doneLocal) (_) => localItem(e),
        ],
      ],
    ];
  }
}
