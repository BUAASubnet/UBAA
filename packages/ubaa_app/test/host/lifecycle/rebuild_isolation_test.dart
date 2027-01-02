import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/host/phase_home.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart'
    show pumpRecoveryUntil, widgetAccounts;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('宿主用同一白名单出口记录功能打开和净化后的崩溃', (tester) async {
    final client = FakeBridgeSessionClient()..savedSession = true;
    client.onFetchCoreSlot = (id, _, _) async => switch (id) {
      CoreSlotId.campusProfile ||
      CoreSlotId.portalIdentity ||
      CoreSlotId.campusMetrics ||
      CoreSlotId.networkUsage => null,
      _ => client.defaultCoreValue(id),
    };
    final log = LocalDiagnostics();
    final telemetry = InMemoryTelemetryClient(enabled: true);
    final dispatcher = PlatformDispatcher.instance;
    final previousHandler = dispatcher.onError;
    var delegated = false;
    dispatcher.onError = (error, trace) {
      delegated = true;
      return true;
    };
    addTearDown(() => dispatcher.onError = previousHandler);
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
          bootstrapByAccount: {'fixture-user': sampleBootstrapData()},
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'fixture-user',
            username: 'fixture-user',
          ),
        ),
        telemetry: telemetry,
        startupDiagnostics: log,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));

    final shell = shellAfterOrBefore(tester);
    shell.host.onFeatureOpened?.call('health_cloud');
    shell.host.onFeatureOpened?.call('library_loans');
    dispatcher.onError!(
      StateError('合成异常正文'),
      StackTrace.fromString(
        '#0 test (package:ubaa_app/src/host/lifecycle.dart:42:3)',
      ),
    );
    await tester.pump();
    expect(delegated, isTrue);
    expect(
      log.records.where((r) => r.operation == DiagnosticOperation.crash),
      hasLength(1),
    );
    expect(log.exportText(), isNot(contains('合成异常正文')));
    for (final name in ['cold_start', 'first_content', 'app_started']) {
      expect(
        telemetry.records.where((event) => event.name == name),
        hasLength(1),
      );
    }
    expect(
      telemetry.records
          .where(
            (event) => event.name == 'feature_opened' || event.name == 'crash',
          )
          .map((event) => event.toJson()),
      [
        {
          'event': 'feature_opened',
          'feature': 'health_cloud',
          'route': 'none',
          'result': 'success',
        },
        {
          'event': 'feature_opened',
          'feature': 'library_loans',
          'route': 'none',
          'result': 'success',
        },
        {
          'event': 'crash',
          'feature': 'app',
          'route': 'none',
          'error_code': 'StateError',
          'error_kind': 'internal',
          'retryable': false,
          'source': 'package:ubaa_app/src/host/lifecycle.dart:42',
        },
      ],
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('后台刷新与主题切换时，宿主保留已挂载的主壳', (tester) async {
    final accounts = await widgetAccounts(tester);
    Completer<void>? gate;
    final client = FakeBridgeSessionClient()..savedSession = true;
    client.onFetchCoreSlot = (id, _, _) async {
      await gate?.future;
      if (id == CoreSlotId.campusProfile ||
          id == CoreSlotId.portalIdentity ||
          id == CoreSlotId.campusMetrics ||
          id == CoreSlotId.networkUsage) {
        return null;
      }
      return client.defaultCoreValue(id);
    };
    final backend = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        localAccountStore: accounts,
        preferenceValues: acceptedPrivacyPreferences(),
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();

    final appBefore = tester.widget<MaterialApp>(find.byType(MaterialApp));
    final shellBefore = tester.widget<UbaaMainShell>(
      find.byType(UbaaMainShell),
    );
    final shellElement = tester.element(find.byType(UbaaMainShell));

    gate = Completer<void>();
    final refreshFuture = shellBefore.host.onRefreshHome!();
    await tester.pump();

    final appDuring = tester.widget<MaterialApp>(find.byType(MaterialApp));
    final shellDuring = tester.widget<UbaaMainShell>(
      find.byType(UbaaMainShell),
    );

    expect(identical(appDuring, appBefore), isTrue);
    expect(shellElement.mounted, isTrue);
    expect(
      identical(shellDuring.host.appearance, shellBefore.host.appearance),
      isTrue,
    );

    gate.complete();
    await refreshFuture;
    await tester.pumpAndSettle();

    final appAfter = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(identical(appAfter, appBefore), isTrue);
    expect(shellElement.mounted, isTrue);

    shellAfterOrBefore(
      tester,
    ).host.appearance.onThemeModeChanged?.call(ThemeMode.dark);
    await tester.pumpAndSettle();
    final appDark = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(appDark.themeMode, ThemeMode.dark);
  });

  testWidgets('启动打开后端期间与装配完成后复用同一个 MaterialApp 与 Navigator', (tester) async {
    final gate = Completer<BridgeAdapter>();
    await tester.pumpWidget(buildTestHost(backendFactory: () => gate.future));
    await tester.pump();
    expect(find.byType(UbaaSplashView), findsOneWidget);
    final navBefore = tester.state<NavigatorState>(find.byType(Navigator));

    gate.complete(FakeBridgeAdapter());
    await tester.pumpAndSettle();
    expect(find.byType(UbaaLoginView), findsOneWidget);
    final navAfter = tester.state<NavigatorState>(find.byType(Navigator));
    expect(
      identical(navAfter, navBefore),
      isTrue,
      reason: '从启动等待页进入宿主应用不应销毁并重建 MaterialApp/Navigator',
    );
  });

  testWidgets('HostPhaseHome 局部 ValueListenableBuilder 隔离：更新业务槽位不重建根阶段组件', (
    tester,
  ) async {
    final session = AppSession(
      configDir: 'synthetic',
      bridge: FakeBridgeAdapter(),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'u1', username: 'u1'),
      ),
    );
    addTearDown(() => tester.runAsync(session.dispose));
    await session.bootstrap();
    var phaseBuilds = 0;
    var scheduleBuilds = 0;
    var todoBuilds = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: HostPhaseHome(
          session: session,
          buildLogin: () => const SizedBox(key: ValueKey('login')),
          buildShell: () {
            phaseBuilds++;
            return Column(
              children: [
                ValueListenableBuilder<
                  SlotState<ReadResult<BridgeTodaySchedule>>
                >(
                  valueListenable: session.store.scheduleToday,
                  builder: (_, slot, _) {
                    scheduleBuilds++;
                    return Text(
                      slot.data?.data.classes.firstOrNull?.bizName ?? 'empty',
                    );
                  },
                ),
                ValueListenableBuilder<SlotState<List<HomeTodo>>>(
                  valueListenable: session.store.homeTodos,
                  builder: (_, slot, _) {
                    todoBuilds++;
                    return Text('todos:${slot.data?.length ?? 0}');
                  },
                ),
              ],
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    final initialPhaseBuilds = phaseBuilds;
    final initialTodoBuilds = todoBuilds;

    session.store.scheduleToday.seed(
      const ReadResult<BridgeTodaySchedule>(
        data: BridgeTodaySchedule(
          classes: [TodayClass(bizName: '更新后课表')],
          date: '2026-09-21',
        ),
      ),
      updatedAt: DateTime.utc(2026, 9, 21, 9),
    );
    await tester.pump();

    expect(find.text('更新后课表'), findsOneWidget);
    expect(scheduleBuilds, greaterThan(1));
    expect(phaseBuilds, initialPhaseBuilds, reason: '更新课表槽位不应重建 HostPhaseHome');
    expect(todoBuilds, initialTodoBuilds, reason: '更新课表槽位不应重建无关待办监听者');
  });

  testWidgets('首帧回调执行前登出并同账号重登，不复用已失效的 OwnerBundle', (tester) async {
    await tester.runAsync(() async {
      final backend = FakeBridgeAdapter();
      await tester.pumpWidget(
        buildTestHost(
          backend: backend,
          localAccountStore: MemoryLocalAccountStore(),
          preferenceValues: acceptedPrivacyPreferences(),
        ),
      );
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isNotEmpty,
      );

      Future<void> signIn() async {
        if (find.text('登录其他账号').evaluate().isNotEmpty) {
          await tester.tap(find.text('登录其他账号'));
          await tester.pumpAndSettle();
        }

        await tester.enterText(find.byType(TextField).at(0), 'fixture-student');
        await tester.enterText(
          find.byType(TextField).at(1),
          'fixture-password',
        );
        await tester.pump();
        await tester.tap(find.widgetWithText(FilledButton, '登录'));
      }

      var logoutTriggered = false;
      Future<void>? pendingLogout;
      WidgetsBinding.instance.addPersistentFrameCallback((_) {
        if (logoutTriggered) return;
        final shells = find.byType(UbaaMainShell).evaluate();
        if (shells.isEmpty) return;
        logoutTriggered = true;
        pendingLogout = (shells.single.widget as UbaaMainShell).host.logout();
      });

      await signIn();
      await pumpRecoveryUntil(tester, () => logoutTriggered);
      await pendingLogout;
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isNotEmpty,
      );

      expect(logoutTriggered, isTrue);
      expect(find.byType(UbaaLoginView), findsOneWidget);

      await signIn();
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
      );
      expect(find.byType(UbaaMainShell), findsOneWidget);

      final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
      await shell.host.saveRecentFeatures!(const [FeatureId.grades]);
      expect(await shell.host.loadRecentFeatures!(), [FeatureId.grades]);
    });
  });
}

UbaaMainShell shellAfterOrBefore(WidgetTester tester) =>
    tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
