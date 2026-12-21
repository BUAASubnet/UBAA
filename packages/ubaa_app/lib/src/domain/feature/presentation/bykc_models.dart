import 'package:ubaa_bindings/ubaa_bindings.dart'
    show BykcCourseCategory, BykcCourseSubCategory;

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show BykcCourseCategory, BykcCourseStatus, BykcCourseSubCategory;

extension BykcCourseCategoryText on BykcCourseCategory {
  String get displayName => switch (this) {
    BykcCourseCategory.boya => '博雅课程',
    BykcCourseCategory.unknown => '未知分类',
  };
}

extension BykcCourseSubCategoryText on BykcCourseSubCategory {
  String get displayName => switch (this) {
    BykcCourseSubCategory.moral => '德育',
    BykcCourseSubCategory.aesthetic => '美育',
    BykcCourseSubCategory.labor => '劳动教育',
    BykcCourseSubCategory.safetyHealth => '安全健康',
    BykcCourseSubCategory.other => '其他方面',
    BykcCourseSubCategory.unknown => '未知类型',
  };
}

/// 只读详情补充，与已选快照中的动作资格分开。
final class BykcCourseSupplement {
  const BykcCourseSupplement({
    this.courseContact,
    this.courseContactMobile,
    this.organizerCollegeName,
    this.descriptionPlainText,
    this.audienceColleges = const [],
    this.audienceTerms = const [],
    this.audienceGroups = const [],
    this.signConfig,
    this.attendance,
  });
  final String? courseContact,
      courseContactMobile,
      organizerCollegeName,
      descriptionPlainText;
  final List<String> audienceColleges, audienceTerms, audienceGroups;
  final BykcSignDisplayConfig? signConfig;
  final BykcAttendanceDisplay? attendance;
}

final class BykcSignDisplayConfig {
  const BykcSignDisplayConfig({
    this.signStartDate,
    this.signEndDate,
    this.signOutStartDate,
    this.signOutEndDate,
    required this.signPointCount,
  });
  final String? signStartDate, signEndDate, signOutStartDate, signOutEndDate;
  final int signPointCount;
}

/// 补查身份只用于展示，不能转换为 FeatureAction。
final class BykcAttendanceDisplay {
  const BykcAttendanceDisplay({
    required this.recordId,
    required this.courseId,
    this.checkin,
    this.pass,
  });
  final int recordId, courseId;
  final int? checkin, pass;
}
