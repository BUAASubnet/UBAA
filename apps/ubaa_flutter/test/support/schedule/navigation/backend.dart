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
    read: (feature, query) async {
      if (feature != FeatureId.schedule) {
        return const FeatureResult.empty(resolvedRoute: ConnectionMode.direct);
      }
      await beforeRead?.call(query.view);
      if (query.view == log.failOptions) {
        throw const BackendException(UbaaErrorCode.networkError);
      }
      if (query.view == FeatureQueryView.scheduleTerms) {
        log.selections.add(query);
        return FeatureResult.success(
          resolvedRoute: ConnectionMode.direct,
          details: [
            FeatureDetail(
              title: '合成本学期',
              presentation: TermPresentation(
                code: '2026-2027-1',
                selected: state != 'no-current',
                index: 1,
              ),
            ),
            FeatureDetail(
              title: '合成上一学期',
              presentation: TermPresentation(
                code: '2025-2026-2',
                selected: state == 'ambiguous-term',
                index: 2,
              ),
            ),
          ],
        );
      }
      if (query.view == FeatureQueryView.scheduleWeeks) {
        log.selections.add(query);
        if (log.weekGate case final gate?) {
          await gate.future;
        }
        final term = query.term!;
        final numbers = state == 'gapped' ? [3, 7, 12] : [3, 4, 5];
        return FeatureResult.success(
          resolvedRoute: ConnectionMode.direct,
          details: [
            for (final (index, i) in numbers.indexed)
              FeatureDetail(
                title: log.title('合成教学第$i周'),
                presentation: WeekPresentation(
                  requestTerm: term,
                  responseTerm: term,
                  number: i,
                  current:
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
              ),
            if (state == 'duplicate-week')
              FeatureDetail(
                title: '重复编号周',
                presentation: WeekPresentation(
                  requestTerm: term,
                  responseTerm: term,
                  number: 4,
                  current: false,
                  startDate: '未确定',
                  endDate: '未确定',
                ),
              ),
          ],
        );
      }
      if (query.view != FeatureQueryView.scheduleWeek) {
        return const FeatureResult.empty(resolvedRoute: ConnectionMode.direct);
      }
      log.scheduleReads.add(query);
      if (log.fail ||
          (state == 'first-error' && log.scheduleReads.length == 1)) {
        throw const BackendException(UbaaErrorCode.networkError);
      }
      if (state == 'empty') {
        return const FeatureResult.empty(resolvedRoute: ConnectionMode.direct);
      }
      final details = <FeatureDetail>[];
      for (var i = 0; i < (state == 'many' ? 22 : 7); i++) {
        details.add(
          FeatureDetail(
            title: log.title('合成课程${i + 1}'),
            presentation: ScheduleCoursePresentation(
              courseCode: 'COURSE-SAFE-${i + 1}',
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
              place: log.title('合成A203'),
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
          ),
        );
      }
      details.add(
        const FeatureDetail(
          title: '合成时间待定课程',
          presentation: ScheduleCoursePresentation(
            courseCode: 'UNKNOWN-SAFE',
            dayOfWeek: 9,
            beginSection: 4,
            endSection: 2,
            weeksAndTeachers: '不因缺少学分隐藏教师',
          ),
        ),
      );
      return FeatureResult.success(
        details: details,
        resolvedRoute: ConnectionMode.direct,
      );
    },
  );
}
