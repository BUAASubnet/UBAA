import 'dart:async';

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../feature_adapter.dart';

final class ScheduleTrace {
  ScheduleTrace({this.state = 'normal'});
  final String state;
  final scheduleReads = <FeatureQuery>[];
  bool fail = false;
  final selections = <FeatureQuery>[];
  Completer<void>? weekGate;
  FeatureQueryView? failOptions;
  String title(String value) => state == 'long'
      ? '$value 大学生校园学习与课程安排的完整较长名称 大学生校园学习与课程安排的完整较长名称'
      : value;
}

FakeBridgeAdapter createScheduleNavigationAdapter({
  ScheduleTrace? trace,
  Future<void> Function(FeatureQueryView)? beforeRead,
}) {
  final log = trace ?? ScheduleTrace();
  final state = log.state;
  return featureAdapter(
    readScheduleTerms: () async {
      await beforeRead?.call(FeatureQueryView.scheduleTerms);
      if (log.failOptions == FeatureQueryView.scheduleTerms) {
        throw const BackendException(UbaaErrorCode.networkError);
      }
      log.selections.add(
        const FeatureQuery(view: FeatureQueryView.scheduleTerms),
      );
      return ReadResult<List<Term>>(
        resolvedRoute: ConnectionMode.direct,
        data: <Term>[
          Term(
            itemCode: '2026-2027-1',
            itemName: '合成本学期',
            selected: state != 'no-current',
            itemIndex: 1,
          ),
          Term(
            itemCode: '2025-2026-2',
            itemName: '合成上一学期',
            selected: state == 'ambiguous-term',
            itemIndex: 2,
          ),
        ],
      );
    },
    readScheduleWeeks: (term) async {
      await beforeRead?.call(FeatureQueryView.scheduleWeeks);
      if (log.failOptions == FeatureQueryView.scheduleWeeks) {
        throw const BackendException(UbaaErrorCode.networkError);
      }
      log.selections.add(
        FeatureQuery(view: FeatureQueryView.scheduleWeeks, term: term),
      );
      if (log.weekGate case final gate?) {
        await gate.future;
      }
      final numbers = state == 'gapped' ? [3, 7, 12] : [3, 4, 5];
      return ReadResult<List<Week>>(
        resolvedRoute: ConnectionMode.direct,
        data: <Week>[
          for (final (index, i) in numbers.indexed)
            Week(
              term: term,
              serialNumber: i,
              name: log.title('合成教学第$i周'),
              curWeek:
                  !{'no-current', 'no-current-week'}.contains(state) &&
                  index == 1,
              startDate: term == '2025-2026-2'
                  ? '2025-03-${(3 + index * 7).toString().padLeft(2, '0')}'
                  : index == 1
                  ? '2026-09-07'
                  : index == 0
                  ? '2026-08-31'
                  : '2026-09-14',
              endDate: term == '2025-2026-2'
                  ? '2025-03-${(9 + index * 7).toString().padLeft(2, '0')}'
                  : index == 1
                  ? '2026-09-13'
                  : index == 0
                  ? '2026-09-06'
                  : '2026-09-20',
            ),
          if (state == 'duplicate-week')
            Week(
              term: term,
              serialNumber: 4,
              name: '重复编号周',
              curWeek: false,
              startDate: '未确定',
              endDate: '未确定',
            ),
        ],
      );
    },
    readScheduleWeek: (term, week) async {
      await beforeRead?.call(FeatureQueryView.scheduleWeek);
      if (log.failOptions == FeatureQueryView.scheduleWeek) {
        throw const BackendException(UbaaErrorCode.networkError);
      }
      log.scheduleReads.add(
        FeatureQuery(
          view: FeatureQueryView.scheduleWeek,
          term: term,
          week: week,
        ),
      );
      if (log.fail ||
          (state == 'first-error' && log.scheduleReads.length == 1)) {
        throw const BackendException(UbaaErrorCode.networkError);
      }
      if (state == 'empty') {
        return const ReadResult<WeeklySchedule>(
          resolvedRoute: ConnectionMode.direct,
          data: WeeklySchedule(
            arrangedList: <CourseClass>[],
            code: '',
            name: '',
            sectionTimes: <SectionTime>[],
          ),
        );
      }
      final courses = <CourseClass>[];
      for (var i = 0; i < (state == 'many' ? 22 : 7); i++) {
        courses.add(
          CourseClass(
            courseCode: 'COURSE-SAFE-${i + 1}',
            courseName: log.title('合成课程${i + 1}'),
            dayOfWeek: state == 'many' ? 1 : i + 1,
            beginSection: state == 'many' ? 1 : [1, 3, 5, 7, 9, 11, 13][i],
            endSection: state == 'many' ? 2 : [2, 4, 6, 8, 10, 12, 13][i],
            beginTime: state == 'many'
                ? '08:00'
                : [
                    '08:00',
                    '09:50',
                    '11:30',
                    '14:50',
                    '16:40',
                    '19:00',
                    '20:40',
                  ][i],
            endTime: state == 'many'
                ? '09:35'
                : [
                    '09:35',
                    '11:25',
                    '14:45',
                    '16:35',
                    '18:15',
                    '20:35',
                    '21:25',
                  ][i],
            placeName: log.title('合成A203'),
            weeksAndTeachers: log.title('合成教师与周次'),
            teachingTarget: '合成教学对象',
            color: [
              '#89C8F0',
              '#AFE1AF',
              '#FFCC99',
              '#C4B0EB',
              '#E6B8CC',
              '#B2DFDB',
              '无效颜色',
            ][i % 7],
          ),
        );
      }
      courses.add(
        const CourseClass(
          courseCode: 'UNKNOWN-SAFE',
          courseName: '合成时间待定课程',
          dayOfWeek: 9,
          beginSection: 4,
          endSection: 2,
          weeksAndTeachers: '不因缺少学分隐藏教师',
        ),
      );
      return ReadResult<WeeklySchedule>(
        resolvedRoute: ConnectionMode.direct,
        data: WeeklySchedule(
          arrangedList: courses,
          code: term,
          name: '',
          sectionTimes: const <SectionTime>[],
        ),
      );
    },
  );
}
