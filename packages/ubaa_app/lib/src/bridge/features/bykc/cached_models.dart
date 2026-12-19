part of 'projection.dart';

FeatureResult bridgeProjectCachedBykcChosen(
  List<BridgeCachedBykcChosenCourse> courses,
  ConnectionMode route,
) => _chosenResult([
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
], route);
