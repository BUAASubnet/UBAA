part of 'files.dart';

extension _CourseTasks on _FilesState {
  Future<SpocCourse> _course(SpocRead<List<SpocCourse>> courses) => _choose(
    '选择课程',
    courses.data,
    (c) => c.name,
    facts: (c) => {_Field.course: c.name, _Field.teacher: c.teacher},
    detail: (c) => [?c.teacher, ?c.courseCode].join(' · '),
  );

  Future<_Receipt> _courseFile() async {
    final files = _assignments.files!;
    final service = files.service!;
    final course = await _course(await service.courses());
    SpocCourseFile? folder;
    while (true) {
      final original = _criteria?.courseFolderId;
      final page = await service.courseFiles(
        course.courseId,
        folderId:
            folder?.id ??
            (original == null || original.isEmpty ? null : original),
      );
      final selected = await _choose(
        '下载课件 · ${folder?.name ?? course.name}',
        page.data.where((f) => f.isFolder || f.downloadAllowed),
        (f) => f.name,
        facts: (f) => {
          _Field.course: course.name,
          _Field.teacher: course.teacher,
          if (!f.isFolder) ...{_Field.name: f.name, _Field.number: f.id},
        },
        detail: (f) =>
            f.isFolder ? '文件夹' : [?f.sizeText, ?f.uploadedAtText].join(' · '),
      );
      if (selected.isFolder) {
        folder = selected;
        continue;
      }
      final receipt = await _required(
        files.downloadCourseFile!(selected, _current),
      );
      return _result(
        '课件已下载。',
        '已下载 ${receipt.fileName}（${receipt.byteLen} 字节）',
      );
    }
  }

  Future<_Receipt> _slides() async {
    final room = _assignments.classroom!;
    final course = await _course(await room.courses());
    final catalog = (await room.service.catalog(course.courseId)).data;
    final period = await _choose(
      '选择回放 · ${catalog.title}',
      catalog.sessions.where((s) => s.status == ClassroomStatus.replay),
      (s) => s.title,
      facts: (s) => {
        _Field.name: s.title,
        _Field.course: course.name,
        _Field.number: s.subId,
        _Field.teacher: s.lecturer,
      },
      detail: (s) =>
          '${sessionStart(s).toString().split(' ').first} ${sessionTimeRange(s)} · ${s.lecturer}',
    );
    final session = (await room.service.session(
      catalog.courseId,
      period.subId,
    )).data;
    await _check();
    final guid = session.sources
        .where((s) => s.kind == ClassroomPlaybackKind.teacher)
        .firstOrNull
        ?.resourceGuid;
    if (session.status != ClassroomStatus.replay ||
        guid == null ||
        guid.isEmpty) {
      throw const AiException('这节回放没有可导出的 PPT。');
    }
    final slides = (await room.service.slides(
      catalog.courseId,
      period.subId,
      guid,
    )).data.slides;
    await _check();
    if (slides.isEmpty) throw const AiException('这节回放没有可导出的 PPT。');
    if (!mounted) throw _changed;
    final receipt = await _required(
      Navigator.of(context).push<ClassroomSlidePdfReceipt>(
        MaterialPageRoute(
          builder: (_) => UiScopeBoundary(
            generation: widget.scope,
            child: ClassroomSlideExportPage(
              courseTitle: course.name,
              sessionTitle: period.title,
              slides: slides,
              prepareExport: room.exportSlides!,
              beforeSingleExport: _check,
            ),
          ),
        ),
      ),
    );
    return _result('已导出 ${receipt.pageCount} 页 PDF');
  }

  Future<List<FeatureDetail>> _read(String? id) async {
    await _check();
    final result = await _access.readAssignments!(id);
    await _check();
    if (result.error case final error?) throw error;
    if (result.resolvedRoute == null ||
        (result.evidence != null &&
            (result.evidence!.origin != DataOrigin.online ||
                !result.evidence!.complete))) {
      throw const AiException('请联网核对作业后再提交。');
    }
    _bindRoute(result.resolvedRoute!);
    if (_criteria != null && !result.completeBusinessList) {
      throw const AiException('作业列表不完整，请在课程中核对目标。');
    }
    return result.details;
  }

  Future<(FeatureDetail, SpocAssignmentPresentation, SpocSubmitAction)> _detail(
    SpocAssignmentPresentation target,
  ) async {
    final detail = (await _read(target.assignmentId)).singleOrNull;
    final info = detail?.presentation;
    final action = detail?.action<SpocSubmitAction>();
    if (detail == null ||
        info is! SpocAssignmentPresentation ||
        !info.isDetail ||
        info.assignmentId != target.assignmentId ||
        info.courseId != target.courseId ||
        action == null ||
        info.submitUnavailableReason != null ||
        (action.maxSubmissions != null &&
            info.submissionCount != null &&
            info.submissionCount! >= action.maxSubmissions!) ||
        action.assignmentId != target.assignmentId ||
        action.courseId != target.courseId) {
      throw const AiException('作业已变化或当前不能提交文件，请查看作业详情。');
    }
    return (detail, info, action);
  }

  Future<List<(String, SpocAssignmentPresentation)>>
  _availableAssignments() async {
    final rows = await _read(null);
    final tasks = [
      for (final row in rows)
        if (row.presentation case final SpocAssignmentPresentation info
            when !info.isDetail &&
                row.title.trim().isNotEmpty &&
                info.assignmentId.isNotEmpty &&
                info.courseId.isNotEmpty)
          (row.title, info),
    ];
    if (_criteria?.isBatch == true &&
        tasks.map((row) => row.$2.assignmentId).toSet().length != rows.length) {
      throw const AiException('作业清单缺项或编号重复，未下载。');
    }
    return tasks;
  }

  Future<_Receipt> _submit() async {
    final options = await _availableAssignments();
    final (title, target) = await _choose(
      '选择要提交的作业',
      options,
      (x) => x.$1,
      facts: (x) => _assignmentFacts(x.$1, x.$2),
      detail: (x) => [
        x.$2.courseName,
        ?x.$2.teacherName,
        ?x.$2.dueTime,
        x.$2.statusText,
      ].join(' · '),
    );
    final (detail, info, action) = await _detail(target);
    if (title != detail.title ||
        target.courseName != info.courseName ||
        !(_criteria?.matches(_assignmentFacts(detail.title, info)) ?? true))
      throw const AiException('作业名称已变化，未提交。');
    final file = await _assignments.pickFile!();
    if (file == null) return _cancelled;
    try {
      await _check();
      if (action.allowedExtensions.isNotEmpty &&
          !action.allowedExtensions.any(
            (e) => file.name.toLowerCase().endsWith(
              '.${e.replaceFirst(RegExp(r'^\.'), '').toLowerCase()}',
            ),
          ))
        throw const AiException('文件类型不符合本次作业要求，未提交。');
      await _confirm(
        '确认提交这份作业？',
        [
          '${info.courseName} · ${detail.title}',
          '文件：${file.name}',
          if (info.submittedFile case final previous?)
            '原文件：${previous.fileName ?? '已提交'}',
          if (action.maxSubmissions case final max?) '最多提交 $max 次。',
          if (info.submissionCount case final count?) '已提交 $count 次。',
          '提交将占用一次机会，可能替换原文件。',
        ].join('\n'),
        '确认提交',
      );
      if (_criteria case final filter?) {
        final latest = (await _availableAssignments()).where(
          (entry) => filter.matches(_assignmentFacts(entry.$1, entry.$2)),
        );
        if ((!_manualTarget && latest.length != 1) ||
            latest
                    .where(
                      (entry) =>
                          entry.$2.assignmentId == target.assignmentId &&
                          entry.$2.courseId == target.courseId &&
                          entry.$1 == title,
                    )
                    .length !=
                1)
          throw const AiException('作业目标已变化，未提交。');
      }
      final (fresh, next, approved) = await _detail(target);
      if (!(_criteria?.matches(_assignmentFacts(fresh.title, next)) ?? true) ||
          detail.title != fresh.title ||
          info.courseName != next.courseName ||
          info.status != next.status ||
          info.submissionCount != next.submissionCount ||
          info.submittedAt != next.submittedAt ||
          info.submittedFile?.fileId != next.submittedFile?.fileId ||
          action.maxSubmissions != approved.maxSubmissions ||
          action.dueTime != approved.dueTime ||
          action.lateSubmissionDeadline != approved.lateSubmissionDeadline ||
          !listEquals(action.allowedExtensions, approved.allowedExtensions)) {
        throw const AiException('作业或提交记录已变化，未提交。');
      }
      final result = await _dispatch(
        () => _assignments.submit!(approved, file.path, file.name),
      );
      if (!result.success) return _failure(result.issue);
      final receipt = result.spocReceipt;
      if (receipt == null ||
          result.operation != WriteOperation.spocSubmitAssignment) {
        return _uncertainReceipt;
      }
      return _result(
        '已提交 SPOC 文件作业。',
        [
          '已提交 ${detail.title}：${receipt.fileName}',
          ?receipt.submittedAt,
        ].join('\n'),
      );
    } finally {
      await _release(file.release);
    }
  }
}

AiBusinessFacts _assignmentFacts(
  String name,
  SpocAssignmentPresentation item,
) => {
  _Field.name: name,
  _Field.number: item.assignmentId,
  _Field.course: item.courseName,
  _Field.teacher: item.teacherName,
};
