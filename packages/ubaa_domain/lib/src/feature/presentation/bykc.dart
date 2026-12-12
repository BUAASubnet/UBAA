part of '../presentation.dart';

/// 课程列表与详情的公开投影；显示状态、人数不承担写资格判断。
final class BykcCoursePresentation extends FeaturePresentation {
  const BykcCoursePresentation({
    required this.id,
    required this.courseName,
    required this.status,
    this.courseTeacher,
    this.coursePosition,
    this.courseStartDate,
    this.courseEndDate,
    this.courseSelectStartDate,
    this.courseSelectEndDate,
    this.courseCancelEndDate,
    this.courseCurrentCount,
    this.courseMaxCount,
    this.selected,
    this.isDetail = false,
    this.category,
    this.subCategory,
    this.audienceCampuses = const [],
    this.hasSignPoints = false,
    this.supplement,
  });
  final int id;
  final String courseName;
  final BykcCourseStatus status;
  final String? courseTeacher, coursePosition, courseStartDate, courseEndDate;
  final String? courseSelectStartDate, courseSelectEndDate, courseCancelEndDate;
  final int? courseCurrentCount, courseMaxCount;
  final bool? selected;
  final bool isDetail;
  final BykcCourseCategory? category;
  final BykcCourseSubCategory? subCategory;
  final List<String> audienceCampuses;
  final bool hasSignPoints;
  final BykcCourseSupplement? supplement;
  String? get categoryDisplayName =>
      subCategory?.displayName ?? category?.displayName;
}

final class BykcChosenPresentation extends FeaturePresentation {
  const BykcChosenPresentation({
    required this.recordId,
    required this.courseId,
    required this.courseName,
    this.courseTeacher,
    this.coursePosition,
    this.courseStartDate,
    this.courseEndDate,
    this.courseCancelEndDate,
    this.selectDate,
    this.category,
    this.subCategory,
    this.checkin,
    this.pass,
    this.score,
    this.signStartDate,
    this.signEndDate,
    this.signOutStartDate,
    this.signOutEndDate,
    this.hasSignPoints,
    this.signPointCount,
    this.courseSignType,
    this.fullDetail,
  });
  final int recordId, courseId;
  final String courseName;
  final String? courseTeacher, coursePosition, courseStartDate, courseEndDate;
  final String? courseCancelEndDate, selectDate, category, subCategory;
  final int? checkin, pass, score;
  final String? signStartDate, signEndDate, signOutStartDate, signOutEndDate;
  final bool? hasSignPoints;
  final int? signPointCount, courseSignType;
  final BykcCoursePresentation? fullDetail;

  BykcChosenPresentation withFullDetail(BykcCoursePresentation detail) =>
      BykcChosenPresentation(
        recordId: recordId,
        courseId: courseId,
        courseName: courseName,
        courseTeacher: courseTeacher,
        coursePosition: coursePosition,
        courseStartDate: courseStartDate,
        courseEndDate: courseEndDate,
        courseCancelEndDate: courseCancelEndDate,
        selectDate: selectDate,
        category: category,
        subCategory: subCategory,
        checkin: checkin,
        pass: pass,
        score: score,
        signStartDate: signStartDate,
        signEndDate: signEndDate,
        signOutStartDate: signOutStartDate,
        signOutEndDate: signOutEndDate,
        hasSignPoints: hasSignPoints,
        signPointCount: signPointCount,
        courseSignType: courseSignType,
        fullDetail: detail,
      );
}

final class BykcStatisticsPresentation extends FeaturePresentation {
  const BykcStatisticsPresentation({this.totalValidCount});
  final int? totalValidCount;
}

final class BykcCategoryPresentation extends FeaturePresentation {
  const BykcCategoryPresentation({
    this.categoryName,
    this.subCategoryName,
    this.requiredCount,
    this.passedCount,
    this.qualified,
  });
  final String? categoryName, subCategoryName;
  final int? requiredCount, passedCount;
  final bool? qualified;
}

final class BykcProfilePresentation extends FeaturePresentation {
  const BykcProfilePresentation({
    required this.id,
    this.realName,
    this.studentNo,
    this.collegeName,
  });
  final int id;
  final String? realName, studentNo, collegeName;
}

// 列表的“人数已满”展示规则。界面和助手均隐藏选课入口，任何写入仍须通过独立资格判定。
bool bykcDisplayedFull(BykcCoursePresentation course) =>
    course.status == BykcCourseStatus.full ||
    (course.status == BykcCourseStatus.available &&
        course.courseCurrentCount != null &&
        (course.courseMaxCount ?? 0) > 0 &&
        course.courseCurrentCount! >= course.courseMaxCount!);
