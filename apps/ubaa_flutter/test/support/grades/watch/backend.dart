import 'package:clock/clock.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../feature_adapter.dart';

FakeBridgeAdapter createGradeWatchAdapter() => featureAdapter(
  read: (feature, query) {
    if (query.view == FeatureQueryView.scheduleTerms) {
      return const FeatureResult.success(
        resolvedRoute: ConnectionMode.direct,
        details: [
          FeatureDetail(
            title: '合成当前学期',
            presentation: TermPresentation(
              code: '2026-2027-1',
              selected: true,
              index: 1,
            ),
          ),
        ],
      );
    }
    if (feature == FeatureId.schedule) {
      final today = homeCampusTime(clock.now());
      if (query.view == FeatureQueryView.scheduleWeeks && query.term != null) {
        final monday = DateTime(
          today.year,
          today.month,
          today.day - today.weekday + 1,
        );
        return FeatureResult.success(
          resolvedRoute: ConnectionMode.direct,
          details: [
            FeatureDetail(
              title: '合成教学周',
              presentation: WeekPresentation(
                requestTerm: query.term!,
                responseTerm: query.term!,
                number: 1,
                current: true,
                startDate: homeDateKey(monday),
                endDate: homeDateKey(monday.add(const Duration(days: 6))),
              ),
            ),
          ],
        );
      }
      if (query.view == FeatureQueryView.scheduleWeek) {
        return FeatureResult.success(
          resolvedRoute: ConnectionMode.direct,
          details: [
            FeatureDetail(
              title: '合成今日课程',
              presentation: ScheduleCoursePresentation(
                courseCode: 'SCHEDULE-SAFE',
                dayOfWeek: today.weekday,
                // 时间待定让成绩提醒用例保留今日课表。
                beginTime: '09:00',
                place: '合成教学楼 A101',
              ),
            ),
          ],
        );
      }
    }
    return const FeatureResult.empty(resolvedRoute: ConnectionMode.direct);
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
