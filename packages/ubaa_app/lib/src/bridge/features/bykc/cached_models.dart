part of 'projection.dart';

bool bridgeIsBykcCacheQuery(FeatureId feature, FeatureQuery query) =>
    feature == FeatureId.bykc &&
    {
      FeatureQueryView.bykcProfile,
      FeatureQueryView.bykcChosenCourses,
      FeatureQueryView.bykcStatistics,
    }.contains(query.view);

BridgeBykcChosenCourse bridgeCachedBykcChosen(BridgeCachedBykcChosenCourse v) =>
    BridgeBykcChosenCourse(
      id: v.id,
      courseId: v.courseId,
      courseName: v.courseName,
      coursePosition: v.coursePosition,
      courseTeacher: v.courseTeacher,
      courseStartDate: v.courseStartDate,
      courseEndDate: v.courseEndDate,
      selectDate: v.selectDate,
      courseCancelEndDate: v.courseCancelEndDate,
      category: v.category,
      subCategory: v.subCategory,
      checkin: v.checkin,
      score: v.score,
      pass: v.pass,
      signEligibility: BridgeActionEligibility.unknown,
      signOutEligibility: BridgeActionEligibility.unknown,
      deselectEligibility: BridgeActionEligibility.unknown,
      signConfig: v.signWindow == null
          ? null
          : BridgeBykcSignConfig(
              signStartDate: v.signWindow!.signStartDate,
              signEndDate: v.signWindow!.signEndDate,
              signOutStartDate: v.signWindow!.signOutStartDate,
              signOutEndDate: v.signWindow!.signOutEndDate,
              signPoints: const [],
            ),
      courseSignType: v.courseSignType,
    );
