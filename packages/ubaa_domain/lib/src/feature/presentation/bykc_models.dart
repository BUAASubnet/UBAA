enum BykcCourseStatus { preview, available, full, selected, ended, expired }

enum BykcCourseCategory {
  boya('博雅课程'),
  unknown('未知分类');

  const BykcCourseCategory(this.displayName);
  final String displayName;
}

enum BykcCourseSubCategory {
  moral('德育'),
  aesthetic('美育'),
  labor('劳动教育'),
  safetyHealth('安全健康'),
  other('其他方面'),
  unknown('未知类型');

  const BykcCourseSubCategory(this.displayName);
  final String displayName;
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
