part of '../assistant_business.dart';

extension on _Job {
  Future<List<_Choice>> loans() async {
    final rows = await client.fetchDynamicSlot(
      const LibraryLoansKey(),
      forceRefresh: true,
    );
    if (rows is! List<LibraryLoan>) throw const AiException('无法读取最新借阅，未提交。');
    return [
      for (final loan in rows)
        if (loan.id.isNotEmpty && (loan.canRenewTimes ?? 0) > 0)
          _Choice(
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
            (_, _) => receipt(
              writes.libraryLoanRenew(LibraryLoanRenewRequest.fromLoan(loan)),
            ),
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

  Future<List<_Choice>> courses(BridgeAiBusiness op) async {
    final catalog = op == BridgeAiBusiness.bykcSelect;
    final data = await read(
      catalog ? BykcCoursesKey(all: true, page: page) : CoreSlotId.bykcChosen,
    );
    final result = <_Choice>[];
    for (final row in data.details) {
      final p = row.presentation;
      final int id;
      final String title;
      if (p is BykcCoursePresentation && catalog) {
        if (p.selected == true ||
            p.status == BykcCourseStatus.selected ||
            bykcDisplayedFull(p))
          continue;
        id = p.id;
        title = businessLabel([
          p.courseName,
          p.courseTeacher,
          p.courseStartDate,
          p.courseEndDate,
          p.coursePosition,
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
      Future<String?> verify() async {
        final latest = await read(CoreSlotId.bykcChosen);
        final found = presentations<BykcChosenPresentation>(
          latest,
        ).where((p) => p.courseId == id);
        return found.length == 1
            ? '最新已选列表包含：${found.single.courseName}。请打开课程核对考勤。'
            : '最新已选列表未匹配唯一课程。';
      }

      for (final a in row.actions) {
        if (a.eligibility != ActionEligibility.allowed) continue;
        if (a is BykcSelectAction && catalog && a.courseId == id) {
          result.add(
            _Choice(
              key,
              title,
              (_, _) => receipt(writes.bykcSelectCourse(a)),
              verify: verify,
            ),
          );
        } else if (a is BykcDeselectAction &&
            op == BridgeAiBusiness.bykcDeselect &&
            a.courseId == id) {
          result.add(
            _Choice(
              key,
              title,
              (_, _) => receipt(writes.bykcDeselectCourse(a)),
              verify: verify,
            ),
          );
        } else if (a is BykcSignAction &&
            a.courseId == id &&
            op ==
                (a.kind == BykcSignKind.signIn
                    ? BridgeAiBusiness.bykcSignIn
                    : BridgeAiBusiness.bykcSignOut)) {
          result.add(
            _Choice(
              key,
              title,
              (pos, _) => receipt(
                writes.bykcSignCourse(a, lat: pos?.lat, lng: pos?.lng),
              ),
              locate: a.requiresCoordinates,
              verify: verify,
            ),
          );
        }
      }
    }
    return result;
  }
}
