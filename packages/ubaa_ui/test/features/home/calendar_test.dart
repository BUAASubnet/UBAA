import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/home/schedule.dart';

void main() {
  testWidgets('刷新失败保留同日期课表并提供重试按钮', (tester) async {
    var retries = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeScheduleSection(
            state: HomeScheduleState(
              date: '2026-10-26',
              tomorrow: true,
              remote: true,
              snapshot: FeatureSnapshot(
                feature: FeatureId.schedule,
                status: FeatureLoadStatus.stale,
                evidence: DataEvidence(
                  accountId: 'synthetic',
                  origin: DataOrigin.persisted,
                  fetchedAt: DateTime(2026, 10, 25),
                  complete: true,
                  savedForOffline: true,
                  scopeDate: '2026-10-26',
                ),
                error: const UiError(
                  code: UbaaErrorCode.networkError,
                  title: '失败',
                  message: '合成网络失败',
                ),
                details: const [
                  FeatureDetail(
                    title: '缓存课程',
                    presentation: TodayCoursePresentation(time: '08:00-09:35'),
                  ),
                ],
              ),
            ),
            now: DateTime(2026, 10, 25, 20),
            onOpenSchedule: () {},
            onRetry: () async => retries++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('缓存课程'), findsOneWidget);
    expect(find.text('合成网络失败'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(retries, 1);
  });
}
