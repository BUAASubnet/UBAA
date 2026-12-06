import '../../support/home_harness.dart';
import '../../support/home_todos.dart';
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/home/schedule.dart';

void main() {
  testWidgets('明日空课表展示明天没有课程安排', (tester) async {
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
                status: FeatureLoadStatus.empty,
                evidence: DataEvidence(
                  accountId: 'synthetic',
                  origin: DataOrigin.online,
                  fetchedAt: DateTime(2026, 10, 25),
                  complete: true,
                  savedForOffline: true,
                  scopeDate: '2026-10-26',
                ),
              ),
            ),
            now: DateTime(2026, 10, 25, 20),
            onOpenSchedule: () {},
            onRetry: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('明日课表'), findsOneWidget);
    expect(find.text('明天没有课程安排'), findsOneWidget);
  });

  testWidgets('未知时间显示时间待定，错误日期显示课表日期未确认', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeScheduleSection(
            state: HomeScheduleState(
              date: '2026-10-25',
              snapshot: FeatureSnapshot(
                feature: FeatureId.schedule,
                status: FeatureLoadStatus.success,
                evidence: DataEvidence(
                  accountId: 'synthetic',
                  origin: DataOrigin.online,
                  fetchedAt: DateTime(2026, 10, 25),
                  complete: true,
                  savedForOffline: true,
                  scopeDate: '2026-10-25',
                ),
                details: const [
                  FeatureDetail(
                    title: '今日课程',
                    presentation: TodayCoursePresentation(time: '09:50-待定'),
                  ),
                ],
              ),
            ),
            now: DateTime(2026, 10, 25, 20),
            onOpenSchedule: () {},
            onRetry: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('时间待定'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeScheduleSection(
            state: HomeScheduleState(
              date: '2026-10-27',
              snapshot: FeatureSnapshot(
                feature: FeatureId.schedule,
                status: FeatureLoadStatus.failure,
                error: const UiError(
                  code: UbaaErrorCode.upstreamChanged,
                  title: '课表日期未确认',
                  message: '课表日期未确认',
                ),
                details: const [],
              ),
            ),
            now: DateTime(2026, 10, 27),
            onOpenSchedule: () {},
            onRetry: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('错误日期课程'), findsNothing);
    expect(find.text('课表日期未确认'), findsOneWidget);
  });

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

  testWidgets('今日课程按校园时间显示已结束状态', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeHarness(
            onProjectTodos: homeTodoFixture,
            user: null,
            visible: true,
            cacheEpoch: 0,
            homeClock: Clock.fixed(DateTime.utc(2026, 10, 25, 6)),
            snapshots: {
              for (final f in FeatureId.values)
                f: FeatureSnapshot(
                  feature: f,
                  status: FeatureLoadStatus.success,
                  details: f == FeatureId.schedule
                      ? const [
                          FeatureDetail(
                            title: '合成课程',
                            subtitle: '课',
                            presentation: TodayCoursePresentation(
                              time: '09:50-12:15',
                              place: '教学楼',
                            ),
                          ),
                        ]
                      : const [],
                ),
            },
            onFeatureTap: (_) {},
            onRetryFeature: (_) async {},
            onRefresh: () async {},
            onTodoTap: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('已结束'), findsOneWidget);
  });
}
