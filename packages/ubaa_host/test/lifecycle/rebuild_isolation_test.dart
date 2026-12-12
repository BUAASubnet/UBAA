import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/src/phase_home.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart'
    show pumpRecoveryUntil, widgetAccounts;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('未启用统计也在本机保留 Dart 异常，不记录正文', (tester) async {
    final log = LocalDiagnostics();
    final dispatcher = PlatformDispatcher.instance;
    final previous = dispatcher.onError;
    dispatcher.onError = (_, _) => true;
    addTearDown(() => dispatcher.onError = previous);
    await tester.pumpWidget(
      buildTestHost(backend: FakeBridgeAdapter(), startupDiagnostics: log),
    );
    await tester.pumpAndSettle();
    dispatcher.onError!(StateError('PRIVATE'), StackTrace.current);
    await tester.pump();
    expect(
      log.records.where((r) => r.operation == DiagnosticOperation.crash),
      hasLength(1),
    );
    expect(log.exportText(), isNot(contains('PRIVATE')));
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('宿主用同一白名单出口记录功能打开和净化后的崩溃', (tester) async {
    final client = FakeBridgeSessionClient()
      ..savedSession = true
      ..onFetchCoreSlot = (id, _, _) async => switch (id) {
        CoreSlotId.campusProfile ||
        CoreSlotId.portalIdentity ||
        CoreSlotId.campusMetrics ||
        CoreSlotId.networkUsage => null,
        _ => const FeatureResult.empty(),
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
    shell.home.onFeatureOpened?.call('health_cloud');
    shell.home.onFeatureOpened?.call('library_loans');
    dispatcher.onError!(
      StateError('合成异常正文'),
      StackTrace.fromString(
        '#0 test (package:ubaa_host/src/lifecycle.dart:42:3)',
      ),
    );
    await tester.pump();
    expect(delegated, isTrue);
    expect(
      log.records.where((r) => r.operation == DiagnosticOperation.crash),
      hasLength(1),
    );
    expect(log.exportText(), isNot(contains('合成异常正文')));
    expect(telemetry.records.map((event) => event.toJson()), [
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
        'source': 'package:ubaa_host/src/lifecycle.dart:42',
      },
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('后台刷新与主题切换时，宿主保留已挂载的主壳与诊断回调身份', (tester) async {
    final accounts = await widgetAccounts(tester);
    Completer<void>? gate;
    final client = FakeBridgeSessionClient()
      ..savedSession = true
      ..onFetchCoreSlot = (id, _, _) async {
        await gate?.future;
        if (id == CoreSlotId.campusProfile ||
            id == CoreSlotId.portalIdentity ||
            id == CoreSlotId.campusMetrics ||
            id == CoreSlotId.networkUsage)
          return null;
        return const FeatureResult.empty();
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
    final scopeBefore = tester.widget<UiDiagnosticsScope>(
      find.byType(UiDiagnosticsScope),
    );
    final shellBefore = tester.widget<UbaaMainShell>(
      find.byType(UbaaMainShell),
    );
    final shellElement = tester.element(find.byType(UbaaMainShell));

    gate = Completer<void>();
    final refreshFuture = shellBefore.home.onRefreshHome!();
    await tester.pump();

    final appDuring = tester.widget<MaterialApp>(find.byType(MaterialApp));
    final scopeDuring = tester.widget<UiDiagnosticsScope>(
      find.byType(UiDiagnosticsScope),
    );
    final shellDuring = tester.widget<UbaaMainShell>(
      find.byType(UbaaMainShell),
    );

    expect(identical(appDuring, appBefore), isTrue);
    expect(shellElement.mounted, isTrue);
    expect(scopeDuring.updateShouldNotify(scopeBefore), isFalse);
    expect(
      identical(shellDuring.session.onLogout, shellBefore.session.onLogout),
      isTrue,
    );
    expect(
      identical(shellDuring.details.cgyyAccess, shellBefore.details.cgyyAccess),
      isTrue,
    );
    expect(
      identical(shellDuring.app.appearance, shellBefore.app.appearance),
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
    ).app.appearance.onThemeModeChanged?.call(ThemeMode.dark);
    await tester.pumpAndSettle();
    final appDark = tester.widget<MaterialApp>(find.byType(MaterialApp));
    final scopeDark = tester.widget<UiDiagnosticsScope>(
      find.byType(UiDiagnosticsScope),
    );
    expect(appDark.themeMode, ThemeMode.dark);
    expect(scopeDark.updateShouldNotify(scopeBefore), isFalse);
  });

  testWidgets('启动打开后端期间与装配完成后复用同一个 MaterialApp 与 Navigator', (tester) async {
    final gate = Completer<BridgeAdapter>();
    await tester.pumpWidget(
      buildTestHost(
        backendFactory: () => gate.future,
        credentialVault: MemoryCredentialVault(),
      ),
    );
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
                ValueListenableBuilder<SlotState<FeatureResult>>(
                  valueListenable: session.store.scheduleToday,
                  builder: (_, slot, _) {
                    scheduleBuilds++;
                    return Text(slot.data?.summary ?? 'empty');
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
      const FeatureResult.success(summary: '更新后课表'),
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
          recentFeatureStore: MemoryRecentFeatureStore(),
        ),
      );
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isNotEmpty,
      );

      Future<void> signIn() async {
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
        pendingLogout = (shells.single.widget as UbaaMainShell).session
            .onLogout();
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
      await shell.home.onSaveRecentFeatures!(const [FeatureId.grades]);
      expect(await shell.home.onLoadRecentFeatures!(), [FeatureId.grades]);
    });
  });
}

UbaaMainShell shellAfterOrBefore(WidgetTester tester) =>
    tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
