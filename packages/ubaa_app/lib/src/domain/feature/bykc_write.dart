import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        ActionEligibility,
        BykcChosenCourse,
        BykcCourse,
        BykcCourseCatalogItem,
        BykcCourseStatus,
        BykcSignConfig;

import '../write/actions.dart';
import 'bykc_filters.dart'
    show BykcCourseCategoryText, BykcCourseSubCategoryText;

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        BykcChosenCourse,
        BykcCourse,
        BykcCourseAttendanceDisplay,
        BykcCourseCatalogItem,
        BykcCourseCatalogPage,
        BykcCourseCategory,
        BykcCourseFullDetail,
        BykcCourseImage,
        BykcCourseStatus,
        BykcCourseSubCategory,
        BykcSignConfig,
        BykcSignPoint,
        BykcStatistic,
        BykcStatistics,
        BykcUserProfile;

export 'bykc_filters.dart'
    show BykcCourseCategoryText, BykcCourseSubCategoryText;

/// 列表的“人数已满”展示规则。界面和助手均隐藏选课入口，任何写入仍须通过独立资格判定。
bool bykcDisplayedFull(BykcCourse course) =>
    course.status == BykcCourseStatus.full ||
    (course.status == BykcCourseStatus.available &&
        course.courseCurrentCount != null &&
        (course.courseMaxCount ?? 0) > 0 &&
        course.courseCurrentCount! >= course.courseMaxCount!);

/// 签到点缺失、为空或坐标/半径无效时，需要外部坐标（应用不提供）。
bool bykcRequiresCoordinates(BykcSignConfig? config) {
  if (config == null || config.signPoints.isEmpty) return true;
  return config.signPoints.any(
    (point) =>
        !point.lat.isFinite ||
        !point.lng.isFinite ||
        !point.radius.isFinite ||
        point.lat < -90 ||
        point.lat > 90 ||
        point.lng < -180 ||
        point.lng > 180 ||
        point.radius <= 0,
  );
}

extension BykcCourseCatalogItemX on BykcCourseCatalogItem {
  String? get categoryDisplayName =>
      subCategory?.displayName ?? category?.displayName;
}

extension BykcCourseWriteX on BykcCourse {
  bool get displayedFull => bykcDisplayedFull(this);

  BykcSelectAction selectAction({required bool writesEnabled}) =>
      BykcSelectAction(
        courseId: id,
        eligibility: writesEnabled
            ? selectEligibility
            : ActionEligibility.unknown,
      );

  BykcDeselectAction deselectAction({required bool writesEnabled}) =>
      BykcDeselectAction(
        courseId: id,
        eligibility: writesEnabled
            ? deselectEligibility
            : ActionEligibility.unknown,
      );
}

extension BykcChosenCourseWriteX on BykcChosenCourse {
  String? get categoryDisplayName =>
      subCategory?.displayName ?? category?.displayName;

  bool get requiresCoordinates => bykcRequiresCoordinates(signConfig);

  bool get hasValidSignPoints => signConfig != null && !requiresCoordinates;

  BykcDeselectAction deselectAction({required bool writesEnabled}) =>
      BykcDeselectAction(
        courseId: courseId,
        eligibility: writesEnabled
            ? deselectEligibility
            : ActionEligibility.unknown,
      );

  BykcSignAction signInAction({required bool writesEnabled}) => BykcSignAction(
    courseId: courseId,
    kind: BykcSignKind.signIn,
    eligibility: writesEnabled ? signEligibility : ActionEligibility.unknown,
    requiresCoordinates: requiresCoordinates,
  );

  BykcSignAction signOutAction({required bool writesEnabled}) => BykcSignAction(
    courseId: courseId,
    kind: BykcSignKind.signOut,
    eligibility: writesEnabled ? signOutEligibility : ActionEligibility.unknown,
    requiresCoordinates: requiresCoordinates,
  );

  List<BykcSignAction> signActions({required bool writesEnabled}) =>
      <BykcSignAction>[
        signInAction(writesEnabled: writesEnabled),
        signOutAction(writesEnabled: writesEnabled),
      ];
}
