import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('十四天内缺下一周缓存时保留已缓存的教学周', () async {
    final now = DateTime.utc(2026, 9, 26, 8);
    const weeks = [
      FeatureDetail(
        title: '第一周',
        presentation: WeekPresentation(
          number: 1,
          current: true,
          requestTerm: 'term',
          responseTerm: 'term',
          startDate: '2026-09-21',
          endDate: '2026-09-27',
        ),
      ),
      FeatureDetail(
        title: '第二周',
        presentation: WeekPresentation(
          number: 2,
          current: false,
          requestTerm: 'term',
          responseTerm: 'term',
          startDate: '2026-09-28',
          endDate: '2026-10-04',
        ),
      ),
    ];
    final result = await readScheduleWidgetSnapshot(
      owner: 'owner',
      isCurrent: () => true,
      now: now,
      readCache: (query) async {
        final details = switch (query.view) {
          FeatureQueryView.scheduleTerms => const [
            FeatureDetail(
              title: '合成学期',
              presentation: TermPresentation(
                code: 'term',
                selected: true,
                index: 0,
              ),
            ),
          ],
          FeatureQueryView.scheduleWeeks => weeks,
          FeatureQueryView.scheduleWeek when query.week == 1 =>
            const <FeatureDetail>[],
          _ => null,
        };
        return details == null
            ? null
            : CachedFeatureProjection(
                accountId: 'owner',
                feature: FeatureId.schedule,
                route: ConnectionMode.direct,
                query: query,
                complete: true,
                details: details,
                fetchedAt: now,
              );
      },
    );
    expect(result.semesters, hasLength(1));
    final exported = result.semesters.single['weeks']! as List;
    expect(exported, hasLength(1));
    expect(exported.single['number'], 1);
  });
}
