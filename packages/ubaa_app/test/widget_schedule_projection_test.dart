import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ubaa_app.dart';

void main() {
  test('十四天内缺下一周缓存时保留已缓存的教学周', () async {
    final now = DateTime.utc(2026, 9, 26, 8);
    final evidence = DataEvidence(
      accountId: 'owner',
      origin: DataOrigin.persisted,
      fetchedAt: now,
      complete: true,
      savedForOffline: true,
    );
    const weeks = <Week>[
      Week(
        name: '第一周',
        serialNumber: 1,
        curWeek: true,
        term: 'term',
        startDate: '2026-09-21',
        endDate: '2026-09-27',
      ),
      Week(
        name: '第二周',
        serialNumber: 2,
        curWeek: false,
        term: 'term',
        startDate: '2026-09-28',
        endDate: '2026-10-04',
      ),
    ];
    final result = await readScheduleWidgetSnapshot(
      owner: 'owner',
      isCurrent: () => true,
      now: now,
      cache: (
        readTerms: () async => ReadResult<List<Term>>(
          data: const <Term>[
            Term(
              itemCode: 'term',
              itemName: '合成学期',
              selected: true,
              itemIndex: 0,
            ),
          ],
          resolvedRoute: ConnectionMode.direct,
          evidence: evidence,
        ),
        readWeeks: (term) async => term == 'term'
            ? ReadResult<List<Week>>(
                data: weeks,
                resolvedRoute: ConnectionMode.direct,
                evidence: evidence,
              )
            : null,
        readWeek: (term, week) async => term == 'term' && week == 1
            ? ReadResult<WeeklySchedule>(
                data: const WeeklySchedule(
                  arrangedList: <CourseClass>[],
                  code: 'term',
                  name: '',
                  sectionTimes: <SectionTime>[],
                ),
                resolvedRoute: ConnectionMode.direct,
                evidence: evidence,
              )
            : null,
      ),
    );
    expect(result.semesters, hasLength(1));
    final exported = result.semesters.single['weeks']! as List;
    expect(exported, hasLength(1));
    expect(exported.single['number'], 1);
  });
}
