import 'package:clock/clock.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../feature_adapter.dart';

FakeBridgeAdapter createGradeWatchAdapter() => featureAdapter(
  readScheduleTerms: () => const ReadResult<List<Term>>(
    resolvedRoute: ConnectionMode.direct,
    data: <Term>[
      Term(
        itemCode: '2026-2027-1',
        itemName: '合成当前学期',
        selected: true,
        itemIndex: 1,
      ),
    ],
  ),
  readScheduleWeeks: (term) {
    final today = homeCampusTime(clock.now());
    final monday = DateTime(
      today.year,
      today.month,
      today.day - today.weekday + 1,
    );
    return ReadResult<List<Week>>(
      resolvedRoute: ConnectionMode.direct,
      data: <Week>[
        Week(
          term: term,
          serialNumber: 1,
          curWeek: true,
          startDate: homeDateKey(monday),
          endDate: homeDateKey(monday.add(const Duration(days: 6))),
          name: '合成教学周',
        ),
      ],
    );
  },
  readScheduleWeek: (term, week) {
    final today = homeCampusTime(clock.now());
    return ReadResult<WeeklySchedule>(
      resolvedRoute: ConnectionMode.direct,
      data: WeeklySchedule(
        code: term,
        name: '',
        sectionTimes: const <SectionTime>[],
        arrangedList: <CourseClass>[
          CourseClass(
            courseCode: 'SCHEDULE-SAFE',
            courseName: '合成今日课程',
            dayOfWeek: today.weekday,
            // 时间待定让成绩提醒用例保留今日课表。
            beginTime: '09:00',
            placeName: '合成教学楼 A101',
          ),
        ],
      ),
    );
  },
  readGrades: (requestedTerm) {
    final term = requestedTerm ?? '2026-2027-1';
    return ReadResult<GradeData>(
      resolvedRoute: ConnectionMode.direct,
      evidence: DataEvidence(
        accountId: 'grade-watch-fixture',
        origin: DataOrigin.online,
        fetchedAt: clock.now(),
        complete: true,
        savedForOffline: false,
      ),
      data: GradeData(
        termCode: term,
        grades: [
          Grade(
            courseName: '合成数学课程',
            courseCode: 'GRADE-SAFE',
            score: '80',
            credit: 2,
            termCode: term,
          ),
        ],
      ),
    );
  },
);
