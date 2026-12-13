import 'package:ubaa_domain/ubaa_domain.dart';

import '../presentation/course_hub.dart' show courseHubAssignmentAgendaKey;
import '../store/course_hub_store.dart';
import '../store/resource_store.dart';

typedef AgendaCourseScope = ({String name, String? teacher, String? code});
typedef AgendaAssignmentScope = ({
  FeatureId? source,
  String title,
  String? date,
  AgendaCourseScope? course,
});

/// 仅在已获校园读取许可的本轮内，按课程主页的当前学期投影锁定真实目标。
final class AssistantAgendaTasks {
  AssistantAgendaTasks(this.store, this.authorize, this.valid);
  final ResourceStore? store;
  final Future<bool> Function() authorize;
  final Future<bool> Function() valid;
  String? _term;
  AgendaCourseScope? _scope;
  String? _courseKey;
  AgendaAssignmentScope? _assignment;
  SchoolAgendaKey? _key;
  SchoolAgendaKey? get key => _key;
  AgendaContent? preview;

  CourseHubSnapshot? get _snapshot {
    final data = store;
    if (data == null || data.isDisposed || data.courseHub.value.stale) {
      return null;
    }
    final hub = data.courseHub.value.data;
    final term = data.effectiveGraduate == true
        ? data.activeTermCode ?? ''
        : data.currentAgendaTerm;
    if (term.isEmpty ||
        hub?.termCode != term ||
        (_term != null && _term != term)) {
      return null;
    }
    return hub;
  }

  Future<CourseHubSnapshot?> _read({required bool course}) async {
    final data = store;
    final epoch = data?.sessionGeneration;
    if (!await valid() || !await authorize() || !await valid()) return null;
    if (data == null || data.isDisposed || epoch != data.sessionGeneration) {
      return null;
    }
    if (course) {
      await data.ensureCourseCatalog(valid);
      if (!await valid() || epoch != data.sessionGeneration) return null;
    }
    final hub = _snapshot;
    _term ??= hub?.termCode;
    return hub;
  }

  String? _resolve(CourseHubSnapshot hub, AgendaCourseScope scope) {
    final status = hub.sources[CourseHubSource.schedule]?.state;
    if (store?.courseCatalogTerm != hub.termCode ||
        hub.sources[CourseHubSource.spocCourses]?.state !=
            CourseHubSourceState.ready ||
        status !=
            (store?.effectiveGraduate == true
                ? CourseHubSourceState.notApplicable
                : CourseHubSourceState.ready)) {
      return null;
    }
    final match = hub.courses
        .where(
          (course) =>
              course.name.trim() == scope.name &&
              (scope.teacher == null ||
                  course.teachers.contains(scope.teacher)) &&
              (scope.code == null || course.courseCode == scope.code),
        )
        .singleOrNull;
    if (match == null || match.key.trim().isEmpty) return null;
    return match.key;
  }

  Future<String?> course(AgendaCourseScope scope) async {
    final hub = await _read(course: true);
    _scope = scope;
    return _courseKey = hub == null ? null : _resolve(hub, scope);
  }

  String? resolvedKey(AgendaCourseScope scope) {
    final key = _courseKey;
    return _scope == scope && key != null && currentCourse(key) ? key : null;
  }

  bool currentCourse(String key) {
    final hub = _snapshot;
    final scope = _scope;
    return hub != null &&
        scope != null &&
        _courseKey == key &&
        _resolve(hub, scope) == key;
  }

  CourseHubAssignment? _find(
    CourseHubSnapshot hub,
    AgendaAssignmentScope scope,
  ) {
    final course = scope.course;
    final courseKey = course == null ? null : _resolve(hub, course);
    if (course != null && courseKey == null) return null;
    for (final source in [
      if (scope.source != FeatureId.judge) CourseHubSource.spocAssignments,
      if (scope.source != FeatureId.spoc) CourseHubSource.judgeAssignments,
    ]) {
      final state = hub.sources[source]?.state;
      if (state != CourseHubSourceState.ready &&
          state != CourseHubSourceState.notApplicable) {
        return null;
      }
    }
    return hub.allAssignments.where((row) {
      if (row.detail.title != scope.title ||
          (scope.source != null && row.feature != scope.source) ||
          (courseKey != null && row.courseKey != courseKey)) {
        return false;
      }
      if (scope.date == null) return true;
      final due = switch (row.detail.presentation) {
        SpocAssignmentPresentation p => p.dueTime,
        JudgeAssignmentPresentation p => p.dueTime,
        // structure: open-set 课程主页仅有两种作业来源
        _ => null,
      };
      final time = due == null ? null : DateTime.tryParse(due);
      return time != null &&
          agendaDate(time.isUtc ? campusDate(time) : time) == scope.date;
    }).singleOrNull;
  }

  Future<bool> assignment(AgendaAssignmentScope scope) async {
    final hub = await _read(course: scope.course != null);
    final row = hub == null ? null : _find(hub, scope);
    _assignment = scope;
    _key = row == null
        ? null
        : courseHubAssignmentAgendaKey(row.feature, row.detail);
    preview = row == null
        ? null
        : AgendaContent(
            kind: AgendaKind.task,
            title: row.detail.title,
            courseName: row.courseName,
            allDay: false,
          );
    return _key != null;
  }

  bool currentAssignment() {
    final hub = _snapshot;
    final scope = _assignment;
    if (hub == null || scope == null || _key == null) return false;
    final row = _find(hub, scope);
    if (row == null) return false;
    final k = courseHubAssignmentAgendaKey(row.feature, row.detail);
    return k != null &&
        k.source == _key!.source &&
        k.upstreamId == _key!.upstreamId;
  }

  /// 保留隐藏状态和备注。学校提交状态不参与覆盖的写入或成功判定。
  Future<bool> overlay(
    AgendaService service,
    bool completed,
    AgendaTime now,
  ) async {
    final target = _key;
    if (target == null || !currentAssignment()) return false;
    final old = await service.overlay(target);
    final draft = AgendaOverlayDraft(
      key: target,
      completedAt: completed ? now : null,
      completionOverride: true,
      hidden: old?.value.hidden ?? false,
      note: old?.value.note,
    );
    await service.setOverlay(
      draft,
      now,
      beforeWrite: () async {
        final latest = await service.overlay(target);
        return await valid() &&
            currentAssignment() &&
            latest?.updatedAt.rfc3339 == old?.updatedAt.rfc3339 &&
            latest?.value.hidden == old?.value.hidden &&
            latest?.value.note == old?.value.note &&
            latest?.value.completedAt?.rfc3339 ==
                old?.value.completedAt?.rfc3339;
      },
    );
    final AgendaOverlay? read;
    try {
      read = await service.overlay(target);
    } on AgendaException {
      // 已经交付的写入不能因回查失败而被视作未执行。
      return false;
    }
    return await valid() &&
        read != null &&
        read.deletedAt == null &&
        read.value.key.source == target.source &&
        read.value.key.upstreamId == target.upstreamId &&
        read.value.completionOverride &&
        (read.value.completedAt != null) == completed &&
        read.value.hidden == draft.hidden &&
        read.value.note == draft.note;
  }
}
