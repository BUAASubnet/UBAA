part of '../assistant_business.dart';

extension BusinessCourses on BusinessJob {
  Future<String?> _courseStatus(int id) async {
    final latest = await read(CoreSlotId.bykcChosen);
    final found = presentations<BykcChosenPresentation>(
      latest,
    ).where((p) => p.courseId == id);
    return found.length == 1
        ? '最新已选列表包含：${found.single.courseName}。请打开课程核对考勤。'
        : '最新已选列表未匹配唯一课程。';
  }

  BusinessChoice _selection(
    BykcCoursePresentation course,
    BykcSelectAction action,
    Object key,
    String title,
  ) {
    return BusinessChoice(
      key,
      title,
      (_) => submit(() => writes.bykcSelectCourse(action)),
      facts: {
        TargetField.name: course.courseName,
        TargetField.number: course.id.toString(),
        TargetField.teacher: course.courseTeacher,
        TargetField.category: course.categoryDisplayName,
        TargetField.location: course.coursePosition,
      },
      verify: () => _courseStatus(course.id),
    );
  }

  Future<List<BusinessChoice>> courses(BridgeAiBusiness op) async {
    final catalog = op == BridgeAiBusiness.bykcSelect;
    final data = await read(
      catalog ? BykcCoursesKey(all: true, page: page) : CoreSlotId.bykcChosen,
    );
    final result = <BusinessChoice>[];
    for (final row in data.details) {
      final p = row.presentation;
      final int id;
      final String title;
      if (p is BykcCoursePresentation && catalog) {
        if (p.status != BykcCourseStatus.available ||
            p.selected == true ||
            bykcDisplayedFull(p))
          continue;
        id = p.id;
        title = businessLabel([
          p.courseName,
          p.courseTeacher,
          p.courseStartDate,
          p.courseEndDate,
          p.coursePosition,
          p.categoryDisplayName,
        ]);
      } else if (p is BykcChosenPresentation && !catalog) {
        id = p.courseId;
        title = businessLabel([
          p.courseName,
          p.courseTeacher,
          p.courseStartDate,
          p.courseEndDate,
          p.coursePosition,
        ]);
      } else {
        continue;
      }
      if (id <= 0) continue;
      final key = (
        id,
        data.resolvedRoute,
        p is BykcChosenPresentation ? p.recordId : null,
      );
      if (title.isEmpty) continue;
      for (final a in row.actions) {
        if (a.eligibility != ActionEligibility.allowed) continue;
        if (a is BykcSelectAction &&
            catalog &&
            a.courseId == id &&
            p is BykcCoursePresentation) {
          result.add(_selection(p, a, key, title));
        } else if (p is BykcChosenPresentation &&
            a is BykcDeselectAction &&
            op == BridgeAiBusiness.bykcDeselect &&
            a.courseId == id) {
          result.add(
            BusinessChoice(
              key,
              title,
              (_) => submit(() => writes.bykcDeselectCourse(a)),
              facts: _chosenFacts(p),
              verify: () => _courseStatus(id),
            ),
          );
        } else if (p is BykcChosenPresentation &&
            a is BykcSignAction &&
            a.canSubmit &&
            a.courseId == id &&
            op ==
                (a.kind == BykcSignKind.signIn
                    ? BridgeAiBusiness.bykcSignIn
                    : BridgeAiBusiness.bykcSignOut)) {
          result.add(
            BusinessChoice(
              key,
              title,
              (_) => submit(() => writes.bykcSignCourse(a)),
              facts: _chosenFacts(p),
              verify: () => _courseStatus(id),
            ),
          );
        }
      }
    }
    return result;
  }
}

AiBusinessFacts _chosenFacts(BykcChosenPresentation c) => {
  TargetField.name: c.courseName,
  TargetField.number: c.courseId.toString(),
  TargetField.teacher: c.courseTeacher,
  TargetField.category: c.subCategory ?? c.category,
  TargetField.location: c.coursePosition,
};
