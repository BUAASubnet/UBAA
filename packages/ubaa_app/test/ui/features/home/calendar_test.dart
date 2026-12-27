import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/home/schedule.dart';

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
              slot: SlotState<ReadResult<BridgeTodaySchedule>>(
                data: ReadResult<BridgeTodaySchedule>(
                  evidence: DataEvidence(
                    accountId: 'synthetic',
                    origin: DataOrigin.persisted,
                    fetchedAt: DateTime(2026, 10, 25),
                    complete: true,
                    savedForOffline: true,
                    scopeDate: '2026-10-26',
                  ),
                  data: const BridgeTodaySchedule(
                    date: '2026-10-26',
                    classes: [TodayClass(bizName: '缓存课程', time: '08:00-09:35')],
                  ),
                ),
                stale: true,
                issue: const UiError(
                  code: UbaaErrorCode.networkError,
                  title: '失败',
                  message: '合成网络失败',
                ),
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

  testWidgets('无课且读取失败时仅展示错误卡片并直接重试，不重复堆叠提示或跳转课表页', (tester) async {
    var retries = 0;
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeScheduleSection(
            state: const HomeScheduleState(
              date: '2026-10-26',
              remote: true,
              slot: SlotState<ReadResult<BridgeTodaySchedule>>(
                issue: UiError(
                  code: UbaaErrorCode.networkError,
                  title: '课表读取失败',
                  message: '合成网络失败',
                  retryable: true,
                ),
              ),
            ),
            now: DateTime(2026, 10, 26, 9),
            onOpenSchedule: () => opened++,
            onRetry: () => retries++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('home-schedule-error')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-schedule-empty')), findsNothing);
    expect(find.text('合成网络失败'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(retries, 1);
    expect(opened, 0);
  });
}
