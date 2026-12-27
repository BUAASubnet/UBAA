import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/state_panel.dart' show UiStatePanel;
import '../../write_callbacks.dart'
    show SigninCourseQrFetcher, SigninStatusChecker;
import '../agenda/format.dart' show AgendaAccess;
import '../coursework/signin_qr_sheet.dart' show SigninQrImageSaver;
import '../../shared/dialogs/sheet.dart' show UiInfoRow;
import '../../shared/refresh.dart' show PullToRefresh, RefreshViewport;
import '../../shared/text.dart' show uiNonBlank;
import '../../shared/when.dart' show uiCampusNow;
import '../../theme.dart' show UbaaTheme;
import '../coursework/assignment_content.dart' show AssignmentCard;
import '../coursework/spoc_classroom_access.dart' show SpocClassroomAccess;
import '../coursework/spoc_files_access.dart' show SpocFilesAccess;
import 'course_classroom_tab.dart' show CourseClassroomTab;
import 'course_files_tab.dart' show CourseFilesTab;
import 'course_format.dart';
import 'local_todo_card.dart';

typedef SetJudgeLink =
    Future<void> Function(String courseKey, String judgeCourseId, bool linked);

/// 课程主页：课头写清下次在哪上课，下面四个页签各自加载、互不拖累。
class CourseHubCoursePage extends StatelessWidget {
  const CourseHubCoursePage({
    super.key,
    required this.snapshot,
    required this.courseKey,
    required this.onOpenAssignment,
    required this.onOpenFeature,
    this.onRefresh,
    this.onSetJudgeLink,
    this.classroomAccess,
    this.filesAccess,
    this.onFetchSigninQr,
    this.onSaveSigninQr,
    this.onCheckSigninStatus,
    this.agendaAccess,
    this.courseHub,
  });
  final CourseHubSnapshot snapshot;
  final String courseKey;
  final ValueChanged<FeatureNavigationTarget> onOpenAssignment;
  final ValueChanged<FeatureId> onOpenFeature;
  final Future<void> Function()? onRefresh;
  final SetJudgeLink? onSetJudgeLink;
  final SpocClassroomAccess? classroomAccess;
  final SpocFilesAccess? filesAccess;

  /// 签到能力暂不在课程主页使用：签到数据与课表没有共用编号，仍由首页和每日课程承担。
  final SigninCourseQrFetcher? onFetchSigninQr;
  final SigninQrImageSaver? onSaveSigninQr;
  final SigninStatusChecker? onCheckSigninStatus;
  final AgendaAccess? agendaAccess;
  final ValueListenable<CourseHubSnapshot>? courseHub;

  CourseHubCourse? get _course {
    for (final c in snapshot.courses) {
      if (c.key == courseKey) return c;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final course = _course;
    if (course == null) {
      return ListView(
        padding: UbaaTheme.pageInsets(context, top: 8),
        children: const [
          UiStatePanel(
            icon: Icons.school_outlined,
            title: '找不到这门课',
            detail: '课程列表已更新，请返回学习页重新选择',
          ),
        ],
      );
    }
    final now = uiCampusNow();
    final pending =
        course.assignments
            .where(
              (a) =>
                  courseHubAssignmentBucket(a, now) == CourseHubBucket.pending,
            )
            .length +
        course.localTodos
            .where(
              (e) =>
                  courseHubLocalTodoBucket(e, now) == CourseHubBucket.pending,
            )
            .length;
    final hasSpoc = course.spocCourses.isNotEmpty;
    final tabs = TabBar(
      key: const ValueKey('course-hub-tabs'),
      // 页签切换时收起键盘，避免输入法候选条留在新页签上。
      onTap: (_) => FocusManager.instance.primaryFocus?.unfocus(),
      tabs: [
        Tab(text: pending == 0 ? '作业' : '作业 $pending'),
        const Tab(text: '课堂'),
        const Tab(text: '课件'),
        const Tab(text: '信息'),
      ],
    );
    return DefaultTabController(
      length: 4,
      // 固定课头和页签栏，避免 NestedScrollView 协调多个保活页签的滚动控制器引起卡顿。
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: UbaaTheme.pageInsets(context, top: 4, bottom: 8),
            child: _CourseHeader(course: course, now: now, pending: pending),
          ),
          ColoredBox(
            color: Theme.of(context).scaffoldBackgroundColor,
            child: Padding(
              padding: UbaaTheme.pageInsets(context, top: 0, bottom: 0),
              child: tabs,
            ),
          ),
          Expanded(
            child: TabBarView(
              children: [
                _AssignmentsTab(
                  snapshot: snapshot,
                  course: course,
                  now: now,
                  onOpen: onOpenAssignment,
                  onRetry: onRefresh,
                  agendaAccess: agendaAccess,
                  courseHub: courseHub,
                ),
                hasSpoc && classroomAccess != null
                    ? CourseClassroomTab(
                        access: classroomAccess!,
                        courses: course.spocCourses,
                        courseName: course.name,
                      )
                    : _NoSpoc(what: '课堂', onRefresh: onRefresh),
                hasSpoc && filesAccess?.canBrowseCourses == true
                    ? CourseFilesTab(
                        access: filesAccess!,
                        courses: course.spocCourses,
                        courseName: course.name,
                      )
                    : _NoSpoc(what: '课件', onRefresh: onRefresh),
                _InfoTab(
                  snapshot: snapshot,
                  course: course,
                  onSetJudgeLink: onSetJudgeLink,
                  onRefresh: onRefresh,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CourseHeader extends StatelessWidget {
  const _CourseHeader({
    required this.course,
    required this.now,
    required this.pending,
  });
  final int pending;
  final CourseHubCourse course;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final meta = [
      ?courseHubTeachers(course.teachers),
      if (uiNonBlank(course.credit) case final c?) '$c 学分',
    ];
    final next = course.nextClass;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (meta.isNotEmpty)
          Text(
            meta.join(' · '),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        const SizedBox(height: 8),
        if (next != null)
          Card(
            key: const ValueKey('course-hub-next-class'),
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  Icon(Icons.schedule_outlined, color: scheme.primary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '下次上课 ${courseHubWhen(next.start, now)}'
                          '${next.end == null ? '' : '–${courseHubClock(next.end!)}'}',
                          style: theme.textTheme.titleSmall,
                        ),
                        Text(
                          [
                            uiNonBlank(next.place) ?? '地点待公布',
                            if (next.beginSection case final s?)
                              next.endSection == null || next.endSection == s
                                  ? '第 $s 节'
                                  : '第 $s–${next.endSection} 节',
                          ].join(' · '),
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          Text(
            course.scheduleLinked ? '本学期没有后续排课' : '这门课没有出现在课表里，只显示 SPOC 内容',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

/// 作业页签：待交按来源分组排前，已截止未交与其他两组折叠在后，按需懒构建卡片。
class _AssignmentsTab extends StatefulWidget {
  const _AssignmentsTab({
    required this.snapshot,
    required this.course,
    required this.now,
    required this.onOpen,
    required this.onRetry,
    this.agendaAccess,
    this.courseHub,
  });
  final CourseHubSnapshot snapshot;
  final CourseHubCourse course;
  final DateTime now;
  final ValueChanged<FeatureNavigationTarget> onOpen;
  final Future<void> Function()? onRetry;
  final AgendaAccess? agendaAccess;
  final ValueListenable<CourseHubSnapshot>? courseHub;

  @override
  State<_AssignmentsTab> createState() => _AssignmentsTabState();
}

class _AssignmentsTabState extends State<_AssignmentsTab> {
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
  void didUpdateWidget(covariant _AssignmentsTab oldWidget) {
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
    final items = sortCourseHubByDue(widget.course.assignments);
    final pending = <FeatureId, List<CourseHubAssignment>>{};
    final overdue = <CourseHubAssignment>[];
    final other = <CourseHubAssignment>[];
    for (final item in items) {
      switch (courseHubAssignmentBucket(item, widget.now)) {
        case CourseHubBucket.pending:
          pending.putIfAbsent(item.feature, () => []).add(item);
        case CourseHubBucket.overdue:
          overdue.add(item);
        case CourseHubBucket.other:
          other.add(item);
      }
    }
    final localItems = sortCourseHubLocalTodos(widget.course.localTodos);
    final pendingLocal = <AgendaEntry>[];
    final overdueLocal = <AgendaEntry>[];
    final doneLocal = <AgendaEntry>[];
    for (final entry in localItems) {
      switch (courseHubLocalTodoBucket(entry, widget.now)) {
        case CourseHubBucket.pending:
          pendingLocal.add(entry);
        case CourseHubBucket.overdue:
          overdueLocal.add(entry);
        case CourseHubBucket.other:
          doneLocal.add(entry);
      }
    }
    final notices = courseHubAssignmentNotices(widget.snapshot, const [
      (CourseHubSource.spocCourses, 'SPOC 课程'),
      (CourseHubSource.spocAssignments, 'SPOC 作业'),
      (CourseHubSource.judgeAssignments, '希冀作业'),
    ]);
    final rows = _buildRows(
      assignments: (pending: pending, overdue: overdue, other: other),
      localTodos: (
        pending: pendingLocal,
        overdue: overdueLocal,
        done: doneLocal,
      ),
      notices: notices,
    );
    return PullToRefresh(
      enabled: widget.onRetry != null,
      onRefresh: widget.onRetry ?? () async {},
      child: ListView.builder(
        key: const ValueKey('course-hub-assignments'),
        padding: UbaaTheme.pageInsets(context, top: 12, bottom: 24),
        itemCount: rows.length,
        itemBuilder: (context, index) => rows[index](context),
      ),
    );
  }

  List<WidgetBuilder> _buildRows({
    required ({
      Map<FeatureId, List<CourseHubAssignment>> pending,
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
    required ({List<String> loading, List<String> incomplete, UiError? error})
    notices,
  }) {
    Widget card(CourseHubAssignment a) {
      final nav = a.navigation;
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: AssignmentCard.hub(
          a,
          onTap: nav == null ? null : () => widget.onOpen(nav),
        ),
      );
    }

    Widget localCard(AgendaEntry entry) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: CourseHubLocalTodoCard(
        entry: entry,
        now: widget.now,
        busy: _busy,
        onToggleComplete: widget.agendaAccess?.service == null
            ? null
            : () => unawaited(_interactor.toggleComplete(entry)),
        onTap: () => unawaited(_interactor.openDetail(entry)),
      ),
    );
    final doneTitle = _doneSectionTitle(assignments.other, localTodos.done);
    return [
      ...courseHubNoticeRows(notices, onRetry: widget.onRetry),
      for (final source in const [FeatureId.spoc, FeatureId.judge])
        if (assignments.pending[source] case final list?) ...[
          (_) => _GroupLabel(
            source == FeatureId.spoc ? 'SPOC 作业' : '希冀作业',
            count: list.length,
          ),
          for (final item in list) (_) => card(item),
        ],
      if (localTodos.pending.isNotEmpty) ...[
        (_) => _GroupLabel('自建待办', count: localTodos.pending.length),
        for (final entry in localTodos.pending) (_) => localCard(entry),
      ],
      if (assignments.pending.isEmpty && localTodos.pending.isEmpty)
        (_) => CourseHubEmptyPending(
          partial: courseHubHasIncompleteSources(widget.snapshot, const [
            CourseHubSource.spocCourses,
            CourseHubSource.spocAssignments,
            CourseHubSource.judgeAssignments,
          ]),
        ),
      ..._buildCollapsibleSection(
        headerKey: const ValueKey('course-hub-overdue'),
        title: assignments.overdue.isEmpty ? '已截止未完成' : '已截止未交',
        expanded: _overdueOpen,
        onToggle: () => setState(() => _overdueOpen = !_overdueOpen),
        children: [
          for (final item in assignments.overdue) (_) => card(item),
          for (final entry in localTodos.overdue) (_) => localCard(entry),
        ],
      ),
      ..._buildCollapsibleSection(
        headerKey: const ValueKey('course-hub-done'),
        title: doneTitle,
        expanded: _otherOpen,
        onToggle: () => setState(() => _otherOpen = !_otherOpen),
        children: [
          for (final item in assignments.other) (_) => card(item),
          for (final entry in localTodos.done) (_) => localCard(entry),
        ],
      ),
    ];
  }

  String _doneSectionTitle(
    List<CourseHubAssignment> other,
    List<AgendaEntry> doneLocal,
  ) {
    final allOtherSubmitted = other.every(
      (a) =>
          a.spoc?.submissionStatus == SpocSubmissionStatus.submitted ||
          a.judge?.submissionStatus == JudgeSubmissionStatus.submitted,
    );
    if (doneLocal.isEmpty) return allOtherSubmitted ? '已提交' : '已提交与其他';
    if (other.isEmpty) return '已完成';
    return allOtherSubmitted ? '已完成与已提交' : '已提交与其他';
  }

  List<WidgetBuilder> _buildCollapsibleSection({
    required Key headerKey,
    required String title,
    required bool expanded,
    required VoidCallback onToggle,
    required List<WidgetBuilder> children,
  }) {
    if (children.isEmpty) return const [];
    return [
      (_) => CourseHubCollapseHeader(
        key: headerKey,
        title: title,
        count: children.length,
        expanded: expanded,
        onTap: onToggle,
      ),
      if (expanded) ...children,
    ];
  }
}

class _GroupLabel extends StatelessWidget {
  const _GroupLabel(this.text, {required this.count});
  final String text;
  final int count;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      '$text · $count',
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        fontWeight: FontWeight.w500,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
}

class _NoSpoc extends StatelessWidget {
  const _NoSpoc({required this.what, this.onRefresh});
  final String what;
  final Future<void> Function()? onRefresh;

  @override
  Widget build(BuildContext context) => PullToRefresh(
    enabled: onRefresh != null,
    onRefresh: onRefresh ?? () async {},
    child: RefreshViewport(
      child: UiStatePanel(
        icon: Icons.school_outlined,
        title: '这门课没有 SPOC $what',
        detail: '没有在 SPOC 课程列表里找到这门课',
      ),
    ),
  );
}

/// 信息页签：完整排课、考试、成绩，以及希冀关联开关；没读到的内容不写“无”。
class _InfoTab extends StatelessWidget {
  const _InfoTab({
    required this.snapshot,
    required this.course,
    required this.onSetJudgeLink,
    this.onRefresh,
  });
  final CourseHubSnapshot snapshot;
  final CourseHubCourse course;
  final SetJudgeLink? onSetJudgeLink;
  final Future<void> Function()? onRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final slots = List<CourseClass>.of(course.slots)
      ..sort((a, b) {
        final day = (a.dayOfWeek ?? 9).compareTo(b.dayOfWeek ?? 9);
        return day != 0
            ? day
            : (a.beginSection ?? 99).compareTo(b.beginSection ?? 99);
      });
    final exams = course.exams;
    final grades = course.grades;
    final hasMeta =
        courseHubTeachers(course.teachers) != null ||
        course.courseCode != null ||
        uiNonBlank(course.credit) != null;
    final isEmpty =
        slots.isEmpty &&
        !hasMeta &&
        exams.isEmpty &&
        grades.isEmpty &&
        course.judgeLinks.isEmpty;
    return PullToRefresh(
      enabled: onRefresh != null,
      onRefresh: onRefresh ?? () async {},
      child: isEmpty
          ? const RefreshViewport(
              key: ValueKey('course-hub-info'),
              child: UiStatePanel(icon: Icons.info_outline, title: '暂无更多课程信息'),
            )
          : ListView(
              key: const ValueKey('course-hub-info'),
              padding: UbaaTheme.pageInsets(context, top: 12, bottom: 24),
              children: [
                if (slots.isNotEmpty) ...[
                  _InfoTitle('上课安排'),
                  Card(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final p in slots)
                            UiInfoRow(
                              icon: Icons.schedule_outlined,
                              text: courseHubSlotWhen(p) ?? '时间待公布',
                              detail: [
                                uiNonBlank(p.placeName) ?? '地点待公布',
                                ?uiNonBlank(p.weeksAndTeachers),
                              ].join(' · '),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
                if (hasMeta) ..._courseMetaSection(),
                if (exams.isNotEmpty) ..._examsSection(exams),
                if (grades.isNotEmpty) ..._gradesSection(grades),
                if (course.judgeLinks.isNotEmpty) ..._judgeLinksSection(theme),
              ],
            ),
    );
  }

  List<Widget> _courseMetaSection() => [
    _InfoTitle('课程'),
    Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Column(
          children: [
            if (courseHubTeachers(course.teachers) case final t?)
              UiInfoRow(icon: Icons.person_outline, label: '教师', text: t),
            if (uiNonBlank(course.credit) case final c?)
              UiInfoRow(icon: Icons.school_outlined, label: '学分', text: c),
            if (course.courseCode case final code?)
              UiInfoRow(icon: Icons.tag, label: '课程代码', text: code),
          ],
        ),
      ),
    ),
  ];

  List<Widget> _examsSection(List<Exam> exams) => [
    _InfoTitle('考试'),
    Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Column(
          children: [
            for (final e in exams)
              UiInfoRow(
                icon: Icons.event_note_outlined,
                text:
                    uiNonBlank(e.examTimeDescription) ??
                    [
                      ?uiNonBlank(e.examDate),
                      ?uiNonBlank(e.startTime),
                    ].join(' '),
                detail: [
                  uiNonBlank(e.examPlace) ?? '考场待公布',
                  if (uiNonBlank(e.examSeatNo) case final s?) '座位 $s',
                ].join(' · '),
              ),
          ],
        ),
      ),
    ),
  ];

  List<Widget> _gradesSection(List<Grade> grades) => [
    _InfoTitle('成绩'),
    Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Column(
          children: [
            for (final g in grades)
              UiInfoRow(
                icon: Icons.grade_outlined,
                label: '成绩',
                text: uiNonBlank(g.score) ?? '未公布',
                detail: uiNonBlank(g.gradePoint) == null
                    ? null
                    : '绩点 ${g.gradePoint}',
              ),
          ],
        ),
      ),
    ),
  ];

  List<Widget> _judgeLinksSection(ThemeData theme) => [
    _InfoTitle('希冀课程'),
    Card(
      margin: EdgeInsets.zero,
      child: Column(
        children: [
          for (final link in course.judgeLinks)
            SwitchListTile(
              key: ValueKey('course-hub-judge-${link.judgeCourseId}'),
              title: Text(link.name),
              subtitle: Text(
                link.linked ? '作业显示在这门课里' : '已取消关联，作业仍在“全部作业”和希冀作业中',
              ),
              value: link.linked,
              onChanged: onSetJudgeLink == null
                  ? null
                  : (value) =>
                        onSetJudgeLink!(course.key, link.judgeCourseId, value),
            ),
        ],
      ),
    ),
    Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(
        '按课程名自动关联；关联错了可以在这里关掉',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    ),
  ];
}

class _InfoTitle extends StatelessWidget {
  const _InfoTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12, bottom: 8),
    child: Text(
      text,
      style: Theme.of(context).textTheme.titleSmall?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
}
