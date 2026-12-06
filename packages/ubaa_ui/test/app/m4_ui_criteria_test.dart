import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/app/home.dart';
import 'package:ubaa_ui/src/app/profile.dart';
import 'package:ubaa_ui/src/features/agenda/view.dart';
import 'package:ubaa_ui/src/shared/sync_status.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../agenda/support.dart';
import '../support/navigation.dart';
import '../support/write_harness.dart';

void main() {
  testWidgets('UiSyncStatus 遵守 600ms 最短展示与 500ms 冷却且静默重验证不转圈', (tester) async {
    final activity = ValueNotifier<SyncActivity>(
      SyncActivity.silentRevalidating,
    );
    addTearDown(activity.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(
            actions: [
              ValueListenableBuilder<SyncActivity>(
                valueListenable: activity,
                builder: (_, value, _) => UiSyncStatus(
                  activity: value,
                  updatedAt: DateTime(2026, 11, 14, 9),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('sync-busy')), findsNothing);
    expect(find.text('更新中'), findsNothing);

    // 切换到 userRefreshing：经过 showDelay (400ms) 后出现“更新中”。
    activity.value = SyncActivity.userRefreshing;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byKey(const ValueKey('sync-busy')), findsOneWidget);

    // 200ms 后立即回落为 idle，由于 minShowDuration=600ms，仍保持展示。
    activity.value = SyncActivity.idle;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('sync-busy')), findsOneWidget);

    // 满 600ms 后隐藏并进入 500ms cooldown。
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byKey(const ValueKey('sync-busy')), findsNothing);

    // cooldown 期内再次进入 initialLoading，不会立刻转圈。
    activity.value = SyncActivity.initialLoading;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('sync-busy')), findsNothing);

    // cooldown (500ms) + showDelay (400ms) 过后再次正常展示。
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.byKey(const ValueKey('sync-busy')), findsOneWidget);
  });

  testWidgets('设置诊断与排障底部仅保留重置网络连接与路由状态且防重入，登录页无路线UI', (tester) async {
    final resetGate = Completer<void>();
    var resetCalls = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: UbaaLoginView(
          username: '',
          password: '',
          captcha: '',
          rememberPassword: false,
          autoLogin: false,
          error: null,
          isLoading: false,
          credentialPersistenceAvailable: true,
          onUsernameChanged: (_) {},
          onPasswordChanged: (_) {},
          onCaptchaChanged: (_) {},
          onRememberPasswordChanged: (_) {},
          onAutoLoginChanged: (_) {},
          onSubmit: () {},
          privacyAccepted: true,
          onAcceptPrivacy: () async {},
        ),
      ),
    );
    await tester.pump();
    expect(find.text('连接模式'), findsNothing);
    expect(find.text('自动'), findsNothing);

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: ProfileView(
            user: const UserSummary(username: 'student'),
            settingsOnly: true,
            onLogout: () async {},
            onLogoutAndClearAccount: () async {},
            onResetNetworkRouting: () {
              resetCalls++;
              return resetGate.future;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('连接模式'), findsNothing);
    expect(find.text('诊断与排障'), findsOneWidget);

    final resetFinder = find.byKey(
      const ValueKey('settings-reset-network-routing'),
    );
    await tester.ensureVisible(resetFinder);
    await tester.pumpAndSettle();
    expect(find.text('重置网络连接与路由状态'), findsOneWidget);

    await tester.tap(resetFinder);
    await tester.pump();
    await tester.tap(resetFinder);
    await tester.pump();
    expect(resetCalls, 1);

    resetGate.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('首页课表与待办使用单骨架 Key、零假空态且已有数据永不退回骨架', (tester) async {
    final now = DateTime(2026, 10, 25, 10);
    Widget buildHome(HomeState state) => MaterialApp(
      home: Scaffold(
        body: HomeView(
          state: state,
          homeClock: Clock.fixed(now),
          visible: true,
          onFeatureTap: (_) {},
          onRetryFeature: (_) async {},
          onRefresh: () async {},
          onTodoTap: (_) {},
        ),
      ),
    );

    // 1. 首次加载未投影：使用单骨架 Key，不闪现“当前没有待办”。
    await tester.pumpWidget(
      buildHome(
        HomeState(
          now: now,
          sources: const {
            FeatureId.spoc: FeatureSnapshot(
              feature: FeatureId.spoc,
              status: FeatureLoadStatus.loading,
            ),
          },
          schedule: const HomeScheduleState(
            date: '2026-10-25',
            snapshot: FeatureSnapshot(
              feature: FeatureId.schedule,
              status: FeatureLoadStatus.loading,
            ),
          ),
          projected: false,
        ),
      ),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('home-schedule-skeleton')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('home-todos-skeleton')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-schedule-loading')), findsNothing);
    expect(find.byKey(const ValueKey('home-schedule-prestart')), findsNothing);
    expect(find.byKey(const ValueKey('home-todos-loading')), findsNothing);
    expect(find.byKey(const ValueKey('home-todos-prestart')), findsNothing);
    expect(find.text('当前没有待办'), findsNothing);
    expect(find.byType(AnimatedSize), findsWidgets);

    // 2. 加载出真实数据。
    await tester.pumpWidget(
      buildHome(
        HomeState(
          now: now,
          sources: const {
            FeatureId.spoc: FeatureSnapshot(
              feature: FeatureId.spoc,
              status: FeatureLoadStatus.success,
            ),
          },
          schedule: const HomeScheduleState(
            date: '2026-10-25',
            snapshot: FeatureSnapshot(
              feature: FeatureId.schedule,
              status: FeatureLoadStatus.success,
              details: [
                FeatureDetail(
                  title: '真实课程',
                  presentation: TodayCoursePresentation(time: '08:00-09:35'),
                ),
              ],
            ),
          ),
          todos: [
            HomeTodo(
              id: 't1',
              feature: FeatureId.spoc,
              title: '真实待办',
              subtitle: '课程',
              statusLabel: '未提交',
              timeLabel: '明天截止',
              sortTime: now,
            ),
          ],
          projected: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('真实课程'), findsOneWidget);
    expect(find.text('真实待办'), findsOneWidget);

    // 3. 刷新期切回 loading 且详情暂时清空，已显示的数据绝不退回骨架屏。
    await tester.pumpWidget(
      buildHome(
        HomeState(
          now: now,
          sources: const {
            FeatureId.spoc: FeatureSnapshot(
              feature: FeatureId.spoc,
              status: FeatureLoadStatus.loading,
            ),
          },
          schedule: const HomeScheduleState(
            date: '2026-10-25',
            snapshot: FeatureSnapshot(
              feature: FeatureId.schedule,
              status: FeatureLoadStatus.loading,
            ),
          ),
          todos: const [],
          projected: false,
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('home-schedule-skeleton')), findsNothing);
    expect(find.byKey(const ValueKey('home-todos-skeleton')), findsNothing);
    expect(find.text('真实课程'), findsOneWidget);
    expect(find.text('真实待办'), findsOneWidget);
  });

  testWidgets('AgendaView 在假期/未观测来源时不渲染虚假未完整提示', (tester) async {
    final backend = MemoryAgenda();
    backend.sources.add(
      AgendaSource(
        feature: AgendaFeature.ygdk,
        observations: const [],
        missingScopes: [
          AgendaCacheScope(
            route: ConnectionMode.direct,
            kind: AgendaCacheKind.ygdkOverviewSelection,
          ),
        ],
        unprojectableCount: 0,
      ),
    );
    final service = AgendaService(backend);
    await service.openAccount('student');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgendaView(
            service: service,
            scopeKey: 'student',
            term: '2026-1',
            onOpenSchool: (_) {},
            display: AgendaDisplayOptions(now: DateTime(2026, 8, 1)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('未加载完整'), findsNothing);
    expect(find.textContaining('范围不完整'), findsNothing);
  });

  testWidgets('直接写入确认弹窗后提交期间防重入，连点仅执行一次', (tester) async {
    final gate = Completer<ActionResult>();
    var submits = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          snapshots: {
            for (final feature in FeatureId.values)
              feature: FeatureSnapshot(
                feature: feature,
                status: FeatureLoadStatus.success,
                details: feature == FeatureId.cgyy
                    ? const [
                        FeatureDetail(
                          title: '研讨室订单',
                          actions: [
                            CgyyCancelAction(
                              orderId: 11,
                              orderStatus: 1,
                              checkStatus: 1,
                              targetOrderId: 11,
                              eligibility: ActionEligibility.allowed,
                            ),
                          ],
                        ),
                      ]
                    : const [],
              ),
          },
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onCancelCgyy: (_) {
            submits++;
            return gate.future;
          },
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await tester.tap(find.byIcon(UiDestination.campus.icon));
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.cgyy);
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消预约'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认取消'));
    await tester.pump();
    // 提交期间防重入。
    expect(submits, 1);
    gate.complete(
      const ActionResult(
        operation: WriteOperation.cgyyCancelOrder,
        success: true,
        message: '已取消',
      ),
    );
    await tester.pumpAndSettle();
    expect(submits, 1);
    expect(find.text('已取消'), findsOneWidget);
  });
}
