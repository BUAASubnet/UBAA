part of 'projection.dart';

FeatureResult bridgeProjectCachedBykcChosen(
  List<BridgeCachedBykcChosenCourse> courses,
  ConnectionMode route,
) => _chosenResult(
  [
    for (final item in courses)
      _chosenDetail(
        BykcChosenPresentation(
          recordId: item.id,
          courseId: item.courseId,
          courseName: item.courseName,
          courseTeacher: item.courseTeacher,
          coursePosition: item.coursePosition,
          courseStartDate: item.courseStartDate,
          courseEndDate: item.courseEndDate,
          courseCancelEndDate: item.courseCancelEndDate,
          selectDate: item.selectDate,
          category: _categoryLabel(item.category),
          subCategory: _subCategoryLabel(item.subCategory),
          checkin: item.checkin,
          pass: item.pass,
          score: item.score,
          signStartDate: item.signWindow?.signStartDate,
          signEndDate: item.signWindow?.signEndDate,
          signOutStartDate: item.signWindow?.signOutStartDate,
          signOutEndDate: item.signWindow?.signOutEndDate,
          courseSignType: item.courseSignType,
        ),
      ),
  ],
  route,
  [
    for (final item in courses)
      BykcCourseRecord(
        id: item.courseId,
        recordId: item.id,
        title: item.courseName,
        category:
            _subCategoryLabel(item.subCategory) ??
            _categoryLabel(item.category),
        location: item.coursePosition,
        start: item.courseStartDate,
        end: item.courseEndDate,
        checkin: item.checkin,
      ),
  ],
);
