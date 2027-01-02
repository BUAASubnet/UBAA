import 'catalog.dart';

/// 跨功能跳转只携带定位目标所需的公开参数。
sealed class FeatureNavigationTarget {
  const FeatureNavigationTarget(this.feature);

  final FeatureId feature;
}

final class OpenFeatureRootTarget extends FeatureNavigationTarget {
  const OpenFeatureRootTarget({required FeatureId feature, this.term})
    : super(feature);

  /// 成绩通知和考试日程可指定学期。
  final String? term;
}

final class OpenScheduleTarget extends FeatureNavigationTarget {
  const OpenScheduleTarget({this.term, this.week}) : super(FeatureId.schedule);

  final String? term;
  final int? week;
}

final class OpenSpocDetailTarget extends FeatureNavigationTarget {
  const OpenSpocDetailTarget({required this.assignmentId})
    : super(FeatureId.spoc);

  final String assignmentId;
}

final class OpenJudgeDetailTarget extends FeatureNavigationTarget {
  const OpenJudgeDetailTarget({
    required this.courseId,
    required this.assignmentId,
  }) : super(FeatureId.judge);

  final String courseId;
  final String assignmentId;
}

final class OpenBykcCourseTarget extends FeatureNavigationTarget {
  const OpenBykcCourseTarget({required this.courseId}) : super(FeatureId.bykc);

  /// 日程没有课程编号时打开已选课程列表。
  final int? courseId;
}

final class OpenCgyyOrdersTarget extends FeatureNavigationTarget {
  const OpenCgyyOrdersTarget({FeatureId feature = FeatureId.cgyy})
    : super(feature);
}

final class OpenCgyyLockCodeTarget extends FeatureNavigationTarget {
  const OpenCgyyLockCodeTarget() : super(FeatureId.cgyy);
}

final class OpenLibbookBookingsTarget extends FeatureNavigationTarget {
  const OpenLibbookBookingsTarget() : super(FeatureId.libbook);
}
