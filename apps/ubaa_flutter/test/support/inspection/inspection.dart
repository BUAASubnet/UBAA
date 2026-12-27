part of 'backend.dart';

final class _InspectionData {
  _InspectionData(this._state, this.failingReads, this.beforeRead);
  final committedOperations = <WriteOperation>{};
  bool bykcSelected = false;
  final String _state;
  final Set<FeatureId>? failingReads;
  final Future<void> Function()? beforeRead;
  final Map<String, int> _inspectionLoads = <String, int>{};

  Future<void> _guardTypedRead(FeatureId feature, String view) async {
    final key = '${feature.name}/$view';
    final count = _inspectionLoads.update(
      key,
      (value) => value + 1,
      ifAbsent: () => 1,
    );
    if (beforeRead != null) {
      await beforeRead!();
    } else if (_state == 'loading') {
      await Future<void>.delayed(const Duration(seconds: 8));
    }
    if ((_state == 'first-error' && count == 1) ||
        (failingReads?.contains(feature) ?? (_state == 'stale' && count > 1))) {
      throw const BackendException(UbaaErrorCode.networkError);
    }
  }

  Future<ReadResult<SpocAssignments>> readSpocAssignments() async {
    await _guardTypedRead(FeatureId.spoc, 'summary');
    if (_state == 'empty') {
      return const ReadResult<SpocAssignments>(
        resolvedRoute: ConnectionMode.direct,
        data: SpocAssignments(
          termCode: '2026-2027-1',
          assignments: <SpocAssignmentSummary>[],
        ),
      );
    }
    final count = _state == 'many' ? 40 : 1;
    final titleBase = _state == 'long'
        ? '第三章：算法复杂度练习——跨学科探索与实践中的长标题展示和换行检查'
        : '第三章：算法复杂度练习';
    return ReadResult<SpocAssignments>(
      resolvedRoute: ConnectionMode.direct,
      data: SpocAssignments(
        termCode: '2026-2027-1',
        assignments: [
          for (var i = 0; i < count; i++)
            SpocAssignmentSummary(
              assignmentId: i == 0 ? 'assignment-demo' : 'assignment-demo-$i',
              courseId: 'course-demo',
              courseName: '数据结构与算法（合成课程）',
              teacherName: '示例教师甲',
              title: _state == 'many' ? '$titleBase（合成条目 ${i + 1}）' : titleBase,
              startTime: '2026-09-07 08:00',
              dueTime: '2099-09-14 23:59',
              score: '100',
              submissionStatus: SpocSubmissionStatus.unsubmitted,
              submissionStatusText: '未提交',
            ),
        ],
      ),
    );
  }

  Future<ReadResult<SpocAssignmentDetail>> readSpocDetail(
    String assignmentId,
  ) async {
    await _guardTypedRead(FeatureId.spoc, 'spocDetail');
    return ReadResult<SpocAssignmentDetail>(
      resolvedRoute: ConnectionMode.direct,
      data: SpocAssignmentDetail(
        assignmentId: assignmentId,
        courseId: 'course-demo',
        courseName: '数据结构与算法（合成课程）',
        teacherName: '示例教师甲',
        title: _state == 'long'
            ? '第三章：算法复杂度练习——跨学科探索与实践中的长标题展示和换行检查'
            : '第三章：算法复杂度练习',
        startTime: '2026-09-07 08:00',
        dueTime: '2099-09-14 23:59',
        score: '100',
        submissionStatus: SpocSubmissionStatus.unsubmitted,
        submissionStatusText: '未提交',
        contentPlainText: '这是一份合成作业，用于核对正文与换行。',
        submitModes: const <String>[],
        allowedExtensions: const <String>[],
        isGroupAssignment: false,
      ),
    );
  }

  Future<ReadResult<List<JudgeAssignmentSummary>>> readJudgeSummaries(
    bool includeExpired,
  ) async {
    await _guardTypedRead(FeatureId.judge, 'summary');
    if (_state == 'empty') {
      return const ReadResult<List<JudgeAssignmentSummary>>(
        resolvedRoute: ConnectionMode.direct,
        data: <JudgeAssignmentSummary>[],
      );
    }
    final count = _state == 'many' ? 40 : 1;
    final titleBase = _state == 'long'
        ? '实验二：树与递归——跨学科探索与实践中的长标题展示和换行检查'
        : '实验二：树与递归';
    return ReadResult<List<JudgeAssignmentSummary>>(
      resolvedRoute: ConnectionMode.direct,
      data: [
        for (var i = 0; i < count; i++)
          JudgeAssignmentSummary(
            courseId: 'course-demo',
            courseName: '数据结构与算法（合成课程）',
            assignmentId: i == 0 ? 'assignment-demo' : 'assignment-demo-$i',
            title: _state == 'many' ? '$titleBase（合成条目 ${i + 1}）' : titleBase,
            startTime: '2026-09-07 08:00',
            dueTime: '2099-09-14 23:59',
            maxScore: '100',
            myScore: '40',
            totalProblems: 5,
            submittedCount: 2,
            submissionStatus: JudgeSubmissionStatus.partial,
            submissionStatusText: '部分提交',
          ),
      ],
    );
  }

  Future<ReadResult<JudgeAssignmentDetail>> readJudgeDetail(
    String courseId,
    String assignmentId,
  ) async {
    await _guardTypedRead(FeatureId.judge, 'judgeDetail');
    return ReadResult<JudgeAssignmentDetail>(
      resolvedRoute: ConnectionMode.direct,
      data: JudgeAssignmentDetail(
        courseId: courseId,
        courseName: '数据结构与算法（合成课程）',
        assignmentId: assignmentId,
        title: _state == 'long' ? '实验二：树与递归——跨学科探索与实践中的长标题展示和换行检查' : '实验二：树与递归',
        startTime: '2026-09-07 08:00',
        dueTime: '2099-09-14 23:59',
        maxScore: '100',
        myScore: '40',
        totalProblems: 5,
        submittedCount: 2,
        submissionStatus: JudgeSubmissionStatus.partial,
        submissionStatusText: '部分提交',
        contentPlainText: '这是一份合成作业，用于核对正文与换行。',
        problems: const <JudgeProblem>[
          JudgeProblem(
            name: '题目一：二叉树遍历',
            score: '20',
            maxScore: '20',
            status: JudgeSubmissionStatus.submitted,
            statusText: '已通过',
          ),
          JudgeProblem(
            name: '题目二：递归边界',
            score: '0',
            maxScore: '20',
            status: JudgeSubmissionStatus.unsubmitted,
            statusText: '未通过',
          ),
        ],
      ),
    );
  }
}
