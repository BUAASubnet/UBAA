part of '../assistant_business.dart';

extension on BusinessJob {
  Future<List<BusinessChoice>> loans() async {
    final rows = await client.fetchDynamicSlot(
      const LibraryLoansKey(),
      forceRefresh: true,
    );
    if (rows is! List<LibraryLoan>) throw const AiException('无法读取最新借阅，未提交。');
    return [
      for (final loan in rows)
        if (loan.id.trim().isNotEmpty &&
            (loan.canRenewTimes ?? 0) > 0 &&
            inTime(day: loan.dueDate))
          BusinessChoice(
            (
              loan.id,
              loan.dueDate,
              loan.renewTimes,
              loan.canRenewTimes,
              loan.loanDate,
              loan.status,
            ),
            businessLabel([
              loan.title,
              loan.author,
              loan.location,
              loan.dueDate,
              '还可续借${loan.canRenewTimes}次',
            ]),
            (_, _) => submit(
              () => writes.libraryLoanRenew(
                LibraryLoanRenewRequest.fromLoan(loan),
              ),
            ),
            facts: {
              TargetField.name: loan.title,
              TargetField.number: loan.id,
              TargetField.author: loan.author,
              TargetField.location: loan.location,
            },
            verify: () async {
              final rows = await client.fetchDynamicSlot(
                const LibraryLoansKey(),
                forceRefresh: true,
              );
              if (rows is! List<LibraryLoan>) return null;
              final latest = rows.where((item) => item.id == loan.id);
              if (latest.length != 1) return null;
              final book = latest.single;
              return businessLabel([
                book.title,
                if (book.dueDate != null) '应还日期：${book.dueDate}',
                if (book.renewTimes != null) '续借次数：${book.renewTimes}',
              ]);
            },
          ),
    ];
  }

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
    final time = BykcCourseInterval.parse(
      course.courseStartDate,
      course.courseEndDate,
    );
    return BusinessChoice(
      key,
      title,
      (_, _) => submit(() => writes.bykcSelectCourse(action)),
      facts: {
        TargetField.name: course.courseName,
        TargetField.number: course.id.toString(),
        TargetField.teacher: course.courseTeacher,
        TargetField.category: course.categoryDisplayName,
        TargetField.location: course.coursePosition,
      },
      course: allowChoice && time != null
          ? (start: time.start, page: page, id: course.id)
          : null,
      verify: () => _courseStatus(course.id),
    );
  }

  Future<List<BusinessChoice>> courses(BridgeAiBusiness op) async {
    final catalog = op == BridgeAiBusiness.bykcSelect;
    final data = await read(
      catalog ? BykcCoursesKey(all: true, page: page) : CoreSlotId.bykcChosen,
    );
    final blocked = catalog && allowChoice
        ? await conflicts(data)
        : const <int>{};
    final result = <BusinessChoice>[];
    for (final row in data.details) {
      final p = row.presentation;
      final int id;
      final String title;
      if (p is BykcCoursePresentation && catalog) {
        if (p.status != BykcCourseStatus.available ||
            !inTime(start: p.courseStartDate, end: p.courseEndDate) ||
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
        if (!inTime(start: p.courseStartDate, end: p.courseEndDate)) continue;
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
      if (id <= 0 || blocked.contains(id)) continue;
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
              (_, _) => submit(() => writes.bykcDeselectCourse(a)),
              facts: _chosenFacts(p),
              verify: () => _courseStatus(id),
            ),
          );
        } else if (p is BykcChosenPresentation &&
            a is BykcSignAction &&
            a.courseId == id &&
            op ==
                (a.kind == BykcSignKind.signIn
                    ? BridgeAiBusiness.bykcSignIn
                    : BridgeAiBusiness.bykcSignOut)) {
          result.add(
            BusinessChoice(
              key,
              title,
              (pos, _) => submit(
                () => writes.bykcSignCourse(a, lat: pos?.lat, lng: pos?.lng),
              ),
              locate: a.requiresCoordinates,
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
