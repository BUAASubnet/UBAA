import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/app/home.dart';

void main() {
  testWidgets('确认空态后重新加载显示骨架，全源失败提供重试', (tester) async {
    final now = DateTime(2026, 10, 25, 10);
    var retries = 0;
    Future<void> mount(FeatureLoadStatus status, {bool projected = true}) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: HomeView(
                state: HomeState(
                  now: now,
                  sources: {
                    for (final feature in FeatureId.values)
                      feature: FeatureSnapshot(
                        feature: feature,
                        status: status,
                      ),
                  },
                  schedule: const HomeScheduleState(
                    date: '2026-10-25',
                    snapshot: FeatureSnapshot(
                      feature: FeatureId.schedule,
                      status: FeatureLoadStatus.empty,
                    ),
                  ),
                  projected: projected,
                ),
                homeClock: Clock.fixed(now),
                visible: true,
                onFeatureTap: (_) {},
                onRetryFeature: (_) async {},
                onRefresh: () async => retries++,
                onTodoTap: (_) {},
              ),
            ),
          ),
        );
    await mount(FeatureLoadStatus.empty);
    expect(find.text('当前没有待办'), findsOneWidget);
    await mount(FeatureLoadStatus.loading);
    expect(find.byKey(const ValueKey('home-todos-skeleton')), findsOneWidget);
    expect(find.text('当前没有待办'), findsNothing);
    await mount(FeatureLoadStatus.failure);
    expect(find.text('当前没有待办'), findsNothing);
    expect(find.text('暂无近期待办'), findsNothing);
    await tester.ensureVisible(find.widgetWithText(TextButton, '重试'));
    await tester.tap(find.widgetWithText(TextButton, '重试'));
    expect(retries, 1);
  });

  testWidgets('HomeView 待办在部分来源已有缓存更新时间而另一来源仍在首次加载时不得闪现假空态', (tester) async {
    final now = DateTime(2026, 10, 25, 10);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeView(
            state: HomeState(
              now: now,
              sources: <FeatureId, FeatureSnapshot>{
                FeatureId.spoc: FeatureSnapshot(
                  feature: FeatureId.spoc,
                  status: FeatureLoadStatus.loading,
                  updatedAt: now.subtract(const Duration(minutes: 5)),
                ),
                FeatureId.judge: const FeatureSnapshot(
                  feature: FeatureId.judge,
                  status: FeatureLoadStatus.loading,
                ),
                FeatureId.bykc: const FeatureSnapshot(
                  feature: FeatureId.bykc,
                  status: FeatureLoadStatus.empty,
                ),
                FeatureId.cgyy: const FeatureSnapshot(
                  feature: FeatureId.cgyy,
                  status: FeatureLoadStatus.empty,
                ),
                FeatureId.signin: const FeatureSnapshot(
                  feature: FeatureId.signin,
                  status: FeatureLoadStatus.empty,
                ),
                FeatureId.ygdk: const FeatureSnapshot(
                  feature: FeatureId.ygdk,
                  status: FeatureLoadStatus.empty,
                ),
                FeatureId.exam: const FeatureSnapshot(
                  feature: FeatureId.exam,
                  status: FeatureLoadStatus.empty,
                ),
              },
              schedule: const HomeScheduleState(
                date: '2026-10-25',
                snapshot: FeatureSnapshot(
                  feature: FeatureId.schedule,
                  status: FeatureLoadStatus.empty,
                ),
              ),
              projected: true,
            ),
            homeClock: Clock.fixed(now),
            visible: true,
            onFeatureTap: (_) {},
            onRetryFeature: (_) async {},
            onRefresh: () async {},
            onTodoTap: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('当前没有待办'), findsNothing);
    expect(find.byKey(const ValueKey('home-todos-skeleton')), findsOneWidget);
  });
}
