part of 'files.dart';

typedef _AssignmentFile = ({
  String title,
  SpocAssignmentPresentation task,
  SpocSubmittedFile file,
});
AiBusinessFacts _fileFacts(_AssignmentFile item) => {
  _Field.course: item.task.courseName,
  _Field.teacher: item.task.teacherName,
  _Field.assignment: item.title,
  _Field.number: item.task.assignmentId,
  _Field.name: item.file.fileName,
};
String _fileTitle(_AssignmentFile item) => [
  item.task.courseName,
  item.title,
  item.file.fileName ?? '未命名文件',
].join(' · ');

extension _AssignmentDownloads on _FilesState {
  Future<_AssignmentFile?> _downloadDetail(
    String title,
    SpocAssignmentPresentation task,
    bool submitted,
  ) async {
    final row = (await _read(task.assignmentId)).singleOrNull;
    final detail = row?.presentation;
    if (detail is! SpocAssignmentPresentation ||
        !detail.isDetail ||
        row?.title != title ||
        (
              detail.courseId,
              detail.assignmentId,
              detail.courseName,
              detail.teacherName,
            ) !=
            (
              task.courseId,
              task.assignmentId,
              task.courseName,
              task.teacherName,
            )) {
      throw const AiException('作业身份或课程已变化，未下载。');
    }
    final file = submitted ? detail.submittedFile : detail.attachment;
    if (file == null || file.fileId.trim().isEmpty) return null;
    return (title: title, task: detail, file: file);
  }

  Future<List<_AssignmentFile>> _assignmentFiles(bool submitted) async {
    final filter = _criteria;
    final ref = filter?.reference;
    final tasks = await _availableAssignments();
    final rows = tasks.where(
      (row) =>
          ref == null ||
          (ref.title, ref.parent, ref.id) ==
              (row.$1, row.$2.courseId, row.$2.assignmentId),
    );
    if (ref != null && (rows.length != 1 || filter!.isBatch))
      throw const AiException('无法唯一核对上轮作业，未下载。');
    // 被排除的作业只用列表事实核对范围，不再读取详情。
    final candidates = <(AiBusinessFacts, _AssignmentFile?)>[];
    for (final (title, task) in rows) {
      final facts = {
        _Field.assignment: title,
        _Field.course: task.courseName,
        _Field.number: task.assignmentId,
        _Field.teacher: task.teacherName,
      };
      if (filter != null &&
          !filter.matches(facts, partial: true, batch: true)) {
        candidates.add((facts, null));
        continue;
      }
      final file = await _downloadDetail(title, task, submitted);
      if (file == null) {
        if (filter?.batchAll == true ||
            filter?.batchNames.contains(title) == true) {
          throw const AiException('作业文件不完整，未下载。');
        }
        continue;
      }
      candidates.add((_fileFacts(file), file));
    }
    final selected = filter?.isBatch == true
        ? filter!.batchTargets(candidates, (row) => row.$1)
        : candidates.where((row) => filter?.matches(row.$1) ?? true);
    return [for (final row in selected) ?row.$2];
  }

  Future<_Receipt> _assignmentDownload({required bool submitted}) async {
    final options = await _assignmentFiles(submitted);
    if (options.isEmpty) throw const AiException('未找到符合条件的作业文件，未下载。');
    final batch = _criteria?.isBatch == true;
    final selected = batch || _criteria?.reference != null
        ? options
        : [await _choose(_operation!, options, _fileTitle, facts: _fileFacts)];
    if (selected.map((item) => item.file.fileId).toSet().length !=
            selected.length ||
        selected.map(_fileTitle).toSet().length != selected.length)
      throw const AiException('作业文件不唯一，未下载。');
    if (batch) await _confirmBatch('下载', selected.map(_fileTitle));
    final results = <(String, BhpanBatchStatus)>[];
    var cancelled = false;
    var stopped = false;
    for (final item in selected) {
      final name = _fileTitle(item);
      if (stopped) {
        results.add((name, BhpanBatchStatus.skipped));
        continue;
      }
      try {
        if (!batch && !_autonomous)
          await _confirm('确认$_operation？', name, '下载');
        // 批次在首次列举时固定。交付每项前只复查这份详情，避免重复下载整份清单。
        final fresh = batch || _criteria == null || _manualTarget
            ? [
                if (await _downloadDetail(item.title, item.task, submitted)
                    case final next?)
                  next,
              ]
            : await _assignmentFiles(submitted);
        final match = fresh
            .where(
              (f) =>
                  f.task.assignmentId == item.task.assignmentId &&
                  f.task.courseId == item.task.courseId &&
                  f.file.fileId == item.file.fileId &&
                  f.file.fileName == item.file.fileName &&
                  f.title == item.title &&
                  f.task.courseName == item.task.courseName,
            )
            .singleOrNull;
        if (match == null ||
            !(_criteria?.matches(_fileFacts(match), batch: batch) ?? true) ||
            (!batch && !_manualTarget && fresh.length != 1))
          throw const AiException('作业文件已变更，未下载。');
        await _check();
        final receipt = await _assignments.files!.downloadFile!(
          match.file,
          _current,
        );
        await _check();
        if (!batch) return receipt == null ? _cancelled : _result('作业文件已保存。');
        cancelled = receipt == null;
        stopped = receipt == null;
        results.add((
          name,
          stopped ? BhpanBatchStatus.skipped : BhpanBatchStatus.done,
        ));
      } on Object catch (error) {
        if (!batch) rethrow;
        stopped = true;
        results.add((
          name,
          error is AiException
              ? BhpanBatchStatus.skipped
              : BhpanBatchStatus.unknown,
        ));
      }
    }
    return _batchReceipt(results, cancelled: cancelled);
  }
}
