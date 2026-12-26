import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../feature_adapter.dart';

FakeBridgeAdapter createCourseworkAdapter({String state = 'normal'}) =>
    featureAdapter(
      read: (feature, query) =>
          const FeatureResult.empty(resolvedRoute: ConnectionMode.direct),
      readSpocAssignments: () => _courseworkSpoc(state),
      readSpocDetail: (id) => _courseworkSpocDetail(state, id),
      readJudgeSummaries: (includeExpired) =>
          _courseworkJudge(state, includeExpired: includeExpired),
      readJudgeDetail: (courseId, assignmentId) =>
          _courseworkJudgeDetail(state, courseId, assignmentId),
      readSigninToday: () => _courseworkSignin(state),
      configure: (client) {
        client.onWrite = (_) async => throw StateError('本测试不允许提交写入');
        client.onPrepareSigninScan = () async => FakeSigninScanHandle(
          onCommit: (_) async => throw StateError('本测试不允许提交写入'),
        );
      },
    );

String _title(String state, String base) =>
    state == 'long' ? '$base——合成跨学院课程长标题与状态布局检查' : base;

String _body(String state, String marker) => state == 'long'
    ? '${List.generate(24, (i) => '$marker 第${i + 1}段：这是明确合成的课程正文，用于检验长段落的换行、连续阅读与尾部可达。不得由时间字符串推断作业资格。').join('\n\n')}\n$marker 正文尾部'
    : '$marker 合成正文\n$marker 正文尾部';

String _spocSuffix(int i) => i == 0
    ? 'a'
    : i == 1
    ? 'b'
    : '$i';

ReadResult<SpocAssignments> _courseworkSpoc(String state) {
  final empty = state == 'empty';
  final count = state == 'many' ? 42 : 2;
  return ReadResult<SpocAssignments>(
    resolvedRoute: ConnectionMode.direct,
    data: SpocAssignments(
      termCode: '2026-2027-1',
      termName: '合成秋季学期',
      assignments: empty
          ? const <SpocAssignmentSummary>[]
          : List.generate(count, (i) {
              final suffix = _spocSuffix(i);
              return SpocAssignmentSummary(
                assignmentId: 'spoc-$suffix',
                courseId: 'spoc-course-$suffix',
                courseName: 'SPOC课程$suffix',
                teacherName: '合成教师$suffix',
                title: _title(state, '同名合成作业'),
                startTime: '时间待确认',
                dueTime: '2099-09-20 23:59',
                score: i == 0 ? null : '优秀',
                submissionStatus: i == 0
                    ? SpocSubmissionStatus.unsubmitted
                    : SpocSubmissionStatus.submitted,
                submissionStatusText: i == 0 ? '未提交' : '已提交',
              );
            }),
    ),
  );
}

ReadResult<SpocAssignmentDetail> _courseworkSpocDetail(
  String state,
  String id,
) {
  final index = id == 'spoc-a'
      ? 0
      : id == 'spoc-b'
      ? 1
      : int.tryParse(id.replaceFirst('spoc-', ''));
  if (index == null) {
    throw const BackendException(UbaaErrorCode.invalidInput);
  }
  final suffix = _spocSuffix(index);
  return ReadResult<SpocAssignmentDetail>(
    resolvedRoute: ConnectionMode.direct,
    data: SpocAssignmentDetail(
      assignmentId: id,
      courseId: 'spoc-course-$suffix',
      courseName: 'SPOC课程$suffix',
      teacherName: '合成教师$suffix',
      title: _title(state, '同名合成作业'),
      startTime: '时间待确认',
      dueTime: '2099-09-20 23:59',
      score: index == 0 ? null : '优秀',
      submissionStatus: index == 0
          ? SpocSubmissionStatus.unsubmitted
          : SpocSubmissionStatus.submitted,
      submissionStatusText: index == 0 ? '未提交' : '已提交',
      contentPlainText: _body(state, 'SPOC$suffix'),
      submittedAt: index == 0 ? null : '2026-09-08',
      submitModes: const <String>[],
      allowedExtensions: const <String>[],
      isGroupAssignment: false,
    ),
  );
}

ReadResult<List<JudgeAssignmentSummary>> _courseworkJudge(
  String state, {
  required bool includeExpired,
}) {
  if (state == 'empty') {
    return const ReadResult<List<JudgeAssignmentSummary>>(
      resolvedRoute: ConnectionMode.direct,
      data: <JudgeAssignmentSummary>[],
    );
  }
  final count = state == 'many' ? 42 : 2;
  JudgeAssignmentSummary item(String course, String id) {
    final b = course == 'judge-b';
    return JudgeAssignmentSummary(
      courseId: course,
      courseName: '希冀课程$course',
      assignmentId: id,
      title: _title(state, '同名合成实验'),
      startTime: '时间待确认',
      dueTime: '原始截止字符串',
      maxScore: '100',
      myScore: b ? '22' : null,
      totalProblems: 2,
      submittedCount: 1,
      submissionStatus: JudgeSubmissionStatus.partial,
      submissionStatusText: '部分提交',
    );
  }

  return ReadResult<List<JudgeAssignmentSummary>>(
    resolvedRoute: ConnectionMode.direct,
    data: [
      for (var i = 0; i < count; i++)
        item(
          i == 0
              ? 'judge-a'
              : i == 1
              ? 'judge-b'
              : 'judge-$i',
          'shared',
        ),
      if (includeExpired) item('judge-expired', 'expired'),
    ],
  );
}

ReadResult<JudgeAssignmentDetail> _courseworkJudgeDetail(
  String state,
  String course,
  String id,
) {
  final b = course == 'judge-b';
  return ReadResult<JudgeAssignmentDetail>(
    resolvedRoute: ConnectionMode.direct,
    data: JudgeAssignmentDetail(
      courseId: course,
      courseName: '希冀课程$course',
      assignmentId: id,
      title: _title(state, '同名合成实验'),
      startTime: '时间待确认',
      dueTime: '原始截止字符串',
      maxScore: '100',
      myScore: b ? '22' : null,
      totalProblems: 2,
      submittedCount: 1,
      submissionStatus: JudgeSubmissionStatus.partial,
      submissionStatusText: '部分提交',
      contentPlainText: _body(state, course),
      problems: [
        JudgeProblem(
          name: '同名题目',
          status: JudgeSubmissionStatus.submitted,
          statusText: '$course 题目已通过',
          score: b ? '22' : '11',
          maxScore: '50',
        ),
        JudgeProblem(
          name: '$course 嵌套检索标记',
          status: JudgeSubmissionStatus.unknown,
          statusText: '状态待确认',
          score: null,
          maxScore: '50',
        ),
      ],
    ),
  );
}

ReadResult<List<SigninClass>> _courseworkSignin(String state) {
  if (state == 'empty') {
    return const ReadResult<List<SigninClass>>(
      data: <SigninClass>[],
      resolvedRoute: ConnectionMode.direct,
    );
  }
  final rows = <SigninClass>[];
  for (var i = 0; i < (state == 'many' ? 42 : 6); i++) {
    final status = <int?>[0, 1, 0, 1, null, 2][i % 6];
    final eligibility = i % 6 == 0
        ? ActionEligibility.allowed
        : i % 6 == 1
        ? ActionEligibility.denied
        : ActionEligibility.unknown;
    rows.add(
      SigninClass(
        courseId: 'schedule-$i',
        courseName: _title(state, '合成上课课程$i'),
        classBeginTime: '08:00',
        classEndTime: '09:35',
        signStatus: status,
        signinEligibility: eligibility,
        signinTarget: i % 6 < 2 || i % 6 >= 4 ? 'schedule-$i' : null,
      ),
    );
  }
  return ReadResult<List<SigninClass>>(
    data: rows,
    resolvedRoute: ConnectionMode.direct,
  );
}
