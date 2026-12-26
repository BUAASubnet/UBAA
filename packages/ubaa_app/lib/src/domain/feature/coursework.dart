import 'package:ubaa_bindings/ubaa_bindings.dart' as rust;

import '../write/actions.dart';
import 'catalog.dart';
import 'navigation.dart';
import 'query.dart';
import 'read_navigation.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        JudgeAssignmentDetail,
        JudgeAssignmentKey,
        JudgeAssignmentSummary,
        JudgeProblem,
        JudgeSubmissionStatus,
        SpocAssignmentDetail,
        SpocAssignmentSummary,
        SpocAssignments,
        SpocAttachment,
        SpocSubmissionStatus,
        SpocSubmittedFile;

/// Rust 镜像中的 SPOC 提交目标载荷，避免与域写入能力 [SpocSubmitAction] 重名。
typedef SpocSubmitCapability = rust.SpocSubmitAction;

extension SpocAssignmentSummaryX on rust.SpocAssignmentSummary {
  /// 摘要项不携带写入资格，只有 fresh 详情读取可授予提交动作。
  SpocSubmitAction? resolveSubmitAction({required bool writesEnabled}) => null;

  OpenSpocDetailTarget? get navigationTarget => assignmentId.trim().isEmpty
      ? null
      : OpenSpocDetailTarget(assignmentId: assignmentId);

  FeatureReadNavigation? get readNavigation => assignmentId.trim().isEmpty
      ? null
      : FeatureReadNavigation(
          feature: FeatureId.spoc,
          query: FeatureQuery(
            view: FeatureQueryView.spocDetail,
            assignmentId: assignmentId,
          ),
        );

  List<String> get searchValues => <String>[
    title,
    courseName,
    courseId,
    assignmentId,
    submissionStatusText,
    if (teacherName case final teacher?) teacher,
    if (score case final value?) value,
  ];
}

extension SpocAssignmentDetailWriteX on rust.SpocAssignmentDetail {
  /// 仅在 fresh 在线读取允许写入且 Core 明确提供 [submitAction] 时构造提交能力。
  SpocSubmitAction? resolveSubmitAction({required bool writesEnabled}) {
    if (!writesEnabled) return null;
    final action = submitAction;
    if (action == null) return null;
    return SpocSubmitAction(
      assignmentId: assignmentId,
      courseId: action.courseId,
      allowedExtensions: List<String>.unmodifiable(action.allowedExtensions),
      maxSubmissions: action.maxSubmissions,
      dueTime: action.dueTime,
      lateSubmissionDeadline: action.lateSubmissionDeadline,
    );
  }

  List<String> get searchValues => <String>[
    title,
    courseName,
    courseId,
    assignmentId,
    submissionStatusText,
    if (teacherName case final teacher?) teacher,
    if (score case final value?) value,
    if (contentPlainText case final content?) content,
  ];
}

extension JudgeAssignmentSummaryX on rust.JudgeAssignmentSummary {
  OpenJudgeDetailTarget? navigationTarget({bool includeExpired = false}) =>
      courseId.trim().isEmpty || assignmentId.trim().isEmpty
      ? null
      : OpenJudgeDetailTarget(
          courseId: courseId,
          assignmentId: assignmentId,
          includeExpired: includeExpired,
        );

  FeatureReadNavigation? readNavigation({bool includeExpired = false}) =>
      courseId.trim().isEmpty || assignmentId.trim().isEmpty
      ? null
      : FeatureReadNavigation(
          feature: FeatureId.judge,
          query: FeatureQuery(
            view: FeatureQueryView.judgeDetail,
            includeExpired: includeExpired,
            courseId: courseId,
            assignmentId: assignmentId,
          ),
        );

  List<String> get searchValues => <String>[
    title,
    courseName,
    courseId,
    assignmentId,
    submissionStatusText,
  ];
}

extension JudgeAssignmentDetailX on rust.JudgeAssignmentDetail {
  List<String> get searchValues => <String>[
    title,
    courseName,
    courseId,
    assignmentId,
    submissionStatusText,
    if (contentPlainText case final content?) content,
    for (final problem in problems) ...[
      problem.name,
      problem.statusText,
      if (problem.score case final value?) value,
      if (problem.maxScore case final value?) value,
    ],
  ];
}
