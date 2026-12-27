import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/app/home.dart' show HomeView;
import 'package:ubaa_app/src/ui/common/resource_page_scaffold.dart';
import 'package:ubaa_app/src/ui/common/state_panel.dart';
import 'package:ubaa_app/src/ui/features/home/shell_helpers.dart';
import 'package:ubaa_app/ui.dart';

import '../support/home_shell_harness.dart';

const _authError = UiError(
  code: UbaaErrorCode.authenticationRequired,
  title: '需要重新登录',
  message: '登录状态已失效，请重新验证',
  issueId: 'UBAA-auth-1',
);

const _networkError = UiError(
  code: UbaaErrorCode.networkError,
  title: '网络异常',
  message: '无法连接学校服务',
  retryable: true,
);

void main() {
  group('顶部 needsInteraction 横幅', () {
    testWidgets('设置 needsInteractionReason 与 onCompleteLogin 时展示横幅并回调', (
      tester,
    ) async {
      var loginCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: ShellFixture(
            needsInteractionReason: '无法读取已保存密码，请重新验证或稍后重试',
            onCompleteLogin: (_) => loginCalls++,
          ).build(),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('shell-reauth-banner')),
        findsOneWidget,
      );
      expect(find.text('无法读取已保存密码，请重新验证或稍后重试'), findsOneWidget);
      await tester.tap(find.text('重新验证'));
      await tester.pump();
      expect(loginCalls, 1);
    });

    testWidgets('未设置 needsInteractionReason 时不渲染横幅，宽屏侧边栏保持完整', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(900, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        MaterialApp(home: ShellFixture(onCompleteLogin: (_) {}).build()),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('shell-reauth-banner')),
        findsNothing,
      );
      expect(find.byType(NavigationRail), findsOneWidget);

      // 宽屏开启横幅后，NavigationRail 仍保持在左侧完整显示
      await tester.pumpWidget(
        MaterialApp(
          home: ShellFixture(
            needsInteractionReason: '登录状态已失效，请重新验证账号',
            onCompleteLogin: (_) {},
          ).build(),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('shell-reauth-banner')),
        findsOneWidget,
      );
      expect(find.byType(NavigationRail), findsOneWidget);
      final railRight = tester.getRect(find.byType(NavigationRail)).right;
      final bannerLeft = tester
          .getRect(find.byKey(const ValueKey<String>('shell-reauth-banner')))
          .left;
      expect(bannerLeft, greaterThanOrEqualTo(railRight));
    });
  });

  group('UiErrorAction.login 统一展示重新登录', () {
    testWidgets('FriendlyErrorCard 无 onRetry 时仍显示重新登录，但登录页自身不重复显示', (
      tester,
    ) async {
      var logins = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: UiDiagnosticsScope(
            onLogin: (_) => logins++,
            child: const Scaffold(body: FriendlyErrorCard(error: _authError)),
          ),
        ),
      );
      expect(find.text('重新登录'), findsOneWidget);
      await tester.tap(find.text('重新登录'));
      await tester.pump();
      expect(logins, 1);

      // 登录页自身不渲染冗余“重新登录”按钮
      await tester.pumpWidget(
        MaterialApp(
          home: UiDiagnosticsScope(
            onLogin: (_) => logins++,
            child: UbaaLoginView(
              username: 'u',
              password: 'p',
              captcha: '',
              rememberPassword: false,
              autoLogin: false,
              error: _authError,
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
        ),
      );
      expect(find.byType(FriendlyErrorCard), findsOneWidget);
      expect(find.text('重新登录'), findsNothing);
    });

    testWidgets('ResourcePageScaffold 在 issue 与 partialError 认证失败横幅显示重新登录', (
      tester,
    ) async {
      var logins = 0;
      var retries = 0;

      Future<void> pumpState(SlotState<ReadResult<List<String>>> state) =>
          tester.pumpWidget(
            MaterialApp(
              home: UiDiagnosticsScope(
                onLogin: (_) => logins++,
                child: Scaffold(
                  body: ResourcePageScaffold<List<String>>(
                    state: state,
                    isEmpty: (data) => data.isEmpty,
                    onRetry: () => retries++,
                    builder: (_, data, _) => ListView(
                      children: [for (final item in data) Text(item)],
                    ),
                  ),
                ),
              ),
            ),
          );

      // issue == UiErrorAction.login
      await pumpState(
        const SlotState<ReadResult<List<String>>>(
          data: ReadResult<List<String>>(data: ['缓存项']),
          issue: _authError,
        ),
      );
      expect(find.text('重新登录'), findsOneWidget);
      expect(find.text('重试'), findsNothing);
      await tester.tap(find.text('重新登录'));
      await tester.pump();
      expect(logins, 1);
      expect(retries, 0);

      // partialError == UiErrorAction.login
      await pumpState(
        const SlotState<ReadResult<List<String>>>(
          data: ReadResult<List<String>>(
            data: ['缓存项'],
            partialError: _authError,
          ),
        ),
      );
      expect(find.text('重新登录'), findsOneWidget);
      expect(find.text('重试'), findsNothing);
      await tester.tap(find.text('重新登录'));
      await tester.pump();
      expect(logins, 2);
      expect(retries, 0);
    });

    testWidgets('UiInlineRetry 与 UiStatePanel 在认证失败时显示重新登录并保留专属动作', (
      tester,
    ) async {
      var logins = 0;
      var retries = 0;
      var customCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: UiDiagnosticsScope(
            onLogin: (_) => logins++,
            child: Scaffold(
              body: Column(
                children: [
                  UiInlineRetry(
                    message: _authError.message,
                    error: _authError,
                    onRetry: () => retries++,
                  ),
                  UiStatePanel(
                    compact: true,
                    icon: Icons.cloud_off_outlined,
                    title: '读取失败',
                    error: _authError,
                    action: '重试',
                    actionIcon: Icons.refresh,
                    onAction: () => retries++,
                  ),
                  UiStatePanel(
                    compact: true,
                    icon: Icons.lock_outline,
                    title: '云盘登录已失效',
                    error: _authError,
                    action: '重新登录云盘',
                    onAction: () => customCalls++,
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      expect(find.text('重试'), findsNothing);
      expect(find.text('重新登录'), findsNWidgets(2));
      expect(find.text('重新登录云盘'), findsOneWidget);

      await tester.tap(find.text('重新登录').first);
      await tester.tap(find.text('重新登录').last);
      await tester.tap(find.text('重新登录云盘'));
      await tester.pump();

      expect(logins, 2);
      expect(retries, 0);
      expect(customCalls, 1);
    });

    testWidgets('HomeView 待办失败行/卡片与首页更新状态弹窗在认证失败时显示重新登录', (tester) async {
      final now = DateTime(2026, 11, 14, 9);
      var logins = 0;
      var refreshes = 0;
      var sourceRetries = 0;

      HomeState buildHome({
        required List<HomeTodo> todos,
        required UiError err,
      }) => HomeState(
        now: now,
        projected: true,
        todos: todos,
        exams: SlotState<ReadResult<ExamArrangement>>(issue: err),
        schedule: const HomeScheduleState(
          date: '2026-11-14',
          remote: true,
          slot: SlotState<ReadResult<BridgeTodaySchedule>>(
            data: ReadResult<BridgeTodaySchedule>(
              data: BridgeTodaySchedule(classes: [], date: '2026-11-14'),
            ),
          ),
        ),
      );

      Future<void> pumpHome(HomeState state) => tester.pumpWidget(
        MaterialApp(
          home: UiDiagnosticsScope(
            onLogin: (_) => logins++,
            child: Scaffold(
              body: HomeView(
                state: state,
                visible: true,
                onFeatureTap: (_) {},
                onRetryFeature: (_) async => sourceRetries++,
                onRefresh: () async => refreshes++,
                onTodoTap: (_) {},
              ),
            ),
          ),
        ),
      );

      // 无待办：home-todos-failed 卡片显示“重新登录”
      await pumpHome(buildHome(todos: const [], err: _authError));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('home-todos-failed')), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('home-todos-failed')),
          matching: find.text('重新登录'),
        ),
      );
      await tester.pump();
      expect(logins, 1);
      expect(refreshes, 0);

      // 有待办：部分失败行显示“重新登录”
      final todo = HomeTodo(
        id: 't1',
        feature: FeatureId.spoc,
        title: '已有待办',
        subtitle: '课程甲',
        statusLabel: '未提交',
        timeLabel: '明天',
        sortTime: now.add(const Duration(days: 1)),
      );
      await pumpHome(buildHome(todos: [todo], err: _authError));
      await tester.pumpAndSettle();
      expect(find.text('部分待办暂时无法刷新。'), findsOneWidget);
      await tester.tap(find.text('重新登录'));
      await tester.pump();
      expect(logins, 2);
      expect(refreshes, 0);

      // 非认证失败仍保持“重试”
      await pumpHome(buildHome(todos: const [], err: _networkError));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重试'));
      await tester.pump();
      expect(refreshes, 1);

      // showHomeSyncDetails 对认证失败显示“重新登录”，关闭弹窗后调用 onLogin
      final authHome = buildHome(todos: const [], err: _authError);
      await tester.pumpWidget(
        MaterialApp(
          home: UiDiagnosticsScope(
            onLogin: (_) => logins++,
            child: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showHomeSyncDetails(
                    context,
                    authHome,
                    retrySource: (_) async => sourceRetries++,
                  ),
                  child: const Text('查看更新状态'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('查看更新状态'));
      await tester.pumpAndSettle();
      expect(find.text('重新获取'), findsNothing);
      await tester.tap(find.text('重新登录'));
      await tester.pumpAndSettle();
      expect(logins, 3);
      expect(sourceRetries, 0);
    });

    testWidgets(
      'showHomeSyncDetails 在 projectionFailure 无 issueId 时仍显示重新登录且不显示错误详情',
      (tester) async {
        final now = DateTime(2026, 11, 14, 9);
        var logins = 0;

        const authNoId = UiError(
          code: UbaaErrorCode.authenticationRequired,
          title: '需要重新登录',
          message: '登录状态已失效，请重新验证',
        );

        Future<void> openDetails(HomeState state) async {
          await tester.pumpWidget(
            MaterialApp(
              home: UiDiagnosticsScope(
                onLogin: (_) => logins++,
                child: Scaffold(
                  body: Builder(
                    builder: (context) => TextButton(
                      onPressed: () => showHomeSyncDetails(context, state),
                      child: const Text('查看更新状态'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('查看更新状态'));
          await tester.pumpAndSettle();
        }

        const baseSchedule = HomeScheduleState(
          date: '2026-11-14',
          remote: true,
          slot: SlotState<ReadResult<BridgeTodaySchedule>>(
            data: ReadResult<BridgeTodaySchedule>(
              data: BridgeTodaySchedule(classes: [], date: '2026-11-14'),
            ),
          ),
        );

        // projectionFailure 独立报错且无 issueId：显示“重新登录”，不显示“错误详情”
        await openDetails(
          HomeState(
            now: now,
            projected: true,
            schedule: baseSchedule,
            exams: const SlotState<ReadResult<ExamArrangement>>(
              data: ReadResult<ExamArrangement>(
                data: ExamArrangement(arranged: [], notArranged: []),
              ),
            ),
            projectionFailure: authNoId,
          ),
        );
        expect(find.text('待办更新失败：登录状态已失效，请重新验证'), findsOneWidget);
        expect(find.text('重新登录'), findsOneWidget);
        expect(find.text('错误详情'), findsNothing);
        await tester.tap(find.text('重新登录'));
        await tester.pumpAndSettle();
        expect(logins, 1);

        // projectionFailure 独立报错且有 issueId：同时显示“重新登录”和“错误详情”
        await openDetails(
          HomeState(
            now: now,
            projected: true,
            schedule: baseSchedule,
            projectionFailure: _authError,
          ),
        );
        expect(find.text('待办更新失败：登录状态已失效，请重新验证'), findsOneWidget);
        expect(find.text('重新登录'), findsOneWidget);
        expect(find.text('错误详情'), findsOneWidget);
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();

        // projectionFailure 与某个 sourceSlot 同错且无 issueId：不重复渲染“待办更新失败”
        await openDetails(
          HomeState(
            now: now,
            projected: true,
            schedule: baseSchedule,
            exams: const SlotState<ReadResult<ExamArrangement>>(
              issue: authNoId,
            ),
            projectionFailure: authNoId,
          ),
        );
        expect(find.text('待办更新失败：登录状态已失效，请重新验证'), findsNothing);
        expect(find.text('重新登录'), findsOneWidget);
        expect(find.text('错误详情'), findsNothing);
      },
    );
  });
}
