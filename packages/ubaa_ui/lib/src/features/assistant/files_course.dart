part of 'files.dart';

extension _CourseTasks on _FilesState {
  Future<SpocCourse> _course(SpocRead<List<SpocCourse>> courses) => _choose(
    '选择课程',
    courses.data,
    (c) => c.name,
    intermediate: true,
    detail: (c) => [?c.teacher, ?c.courseCode].join(' · '),
  );

  Future<_Receipt> _courseFile() async {
    final files = _assignments.files!;
    final service = files.service!;
    final course = await _course(await service.courses());
    SpocCourseFile? folder;
    while (true) {
      final page = await service.courseFiles(
        course.courseId,
        folderId: folder?.id,
      );
      final selected = await _choose(
        '下载课件 · ${folder?.name ?? course.name}',
        page.data.where((f) => f.isFolder || f.downloadAllowed),
        (f) => f.name,
        parent: course.name,
        intermediate: true,
        detail: (f) =>
            f.isFolder ? '文件夹' : [?f.sizeText, ?f.uploadedAtText].join(' · '),
      );
      if (selected.isFolder) {
        folder = selected;
        continue;
      }
      if (!(_criteria?.matches('${course.name} · ${selected.name}') ?? true))
        throw const AiException('没有符合条件的课件。');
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
      parent: course.name,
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
    if (result.pagination case final page? when _criteria != null) {
      if (page.hasMore == true || page.effectiveTotalPages > 1)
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

  Future<_Receipt> _submit() async {
    final options = [
      for (final row in await _read(null))
        if (row.presentation case final SpocAssignmentPresentation info
            when !info.isDetail &&
                info.assignmentId.isNotEmpty &&
                info.courseId.isNotEmpty)
          (row.title, info),
    ];
    final (title, target) = await _choose(
      '选择要提交的作业',
      options,
      (x) => x.$1,
      detail: (x) => [
        x.$2.courseName,
        ?x.$2.teacherName,
        ?x.$2.dueTime,
        x.$2.statusText,
      ].join(' · '),
    );
    final (detail, info, action) = await _detail(target);
    if (title != detail.title || target.courseName != info.courseName)
      throw const AiException('作业名称已变化，未提交。');
    final file = await _assignments.pickFile!();
    if (file == null) return _result(_cancelled);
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
      final (fresh, next, approved) = await _detail(target);
      if (detail.title != fresh.title ||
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
        return _result(_unknown);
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
