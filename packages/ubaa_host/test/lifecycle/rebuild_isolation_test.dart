import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('控制器业务通知不重建根 MaterialApp 与诊断作用域，且复用稳定的 Access 对象', (
    tester,
  ) async {
    final backend = _InteractiveBackend();
    await tester.pumpWidget(buildTestHost(backend: backend));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).at(0), 'fixture-student');
    await tester.enterText(find.byType(TextField).at(1), 'fixture-password');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pumpAndSettle();

    expect(find.byType(UbaaMainShell), findsOneWidget);

    final appBefore = tester.widget<MaterialApp>(find.byType(MaterialApp));
    final scopeBefore = tester.widget<UiDiagnosticsScope>(
      find.byType(UiDiagnosticsScope),
    );
    final shellBefore = tester.widget<UbaaMainShell>(
      find.byType(UbaaMainShell),
    );

    // 触发一次首页刷新，产生控制器进度与快照通知
    final shellElement = tester.element(find.byType(UbaaMainShell));
    backend.pauseNextRefresh();
    unawaited(
      shellBefore.home.onRefreshHome?.call() ?? shellBefore.reads.onRefresh(),
    );
    await tester.pump();

    final appDuring = tester.widget<MaterialApp>(find.byType(MaterialApp));
    final scopeDuring = tester.widget<UiDiagnosticsScope>(
      find.byType(UiDiagnosticsScope),
    );
    final shellDuring = tester.widget<UbaaMainShell>(
      find.byType(UbaaMainShell),
    );

    expect(identical(appDuring, appBefore), isTrue, reason: 'MaterialApp 不应重建');
    expect(
      identical(scopeDuring, scopeBefore),
      isTrue,
      reason: 'UiDiagnosticsScope 不应重建',
    );
    expect(
      identical(shellDuring.details.examAccess, shellBefore.details.examAccess),
      isTrue,
    );
    expect(
      identical(
        shellDuring.details.scheduleAccess,
        shellBefore.details.scheduleAccess,
      ),
      isTrue,
    );
    expect(
      identical(
        shellDuring.loans.libbookAccess,
        shellBefore.loans.libbookAccess,
      ),
      isTrue,
    );
    expect(
      identical(
        shellDuring.details.signinAccess,
        shellBefore.details.signinAccess,
      ),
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

    backend.completeRefresh();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    final appAfter = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(identical(appAfter, appBefore), isTrue);
    expect(shellElement.mounted, isTrue);

    // 切到深色主题时 MaterialApp 重建，但 UiDiagnosticsScope 的回调保持稳定（updateShouldNotify 为 false）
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
    final gate = Completer<DemoBackend>();
    await tester.pumpWidget(
      buildTestHost(
        backendFactory: () => gate.future,
        credentialVault: MemoryCredentialVault(),
      ),
    );
    await tester.pump();
    expect(find.byType(UbaaSplashView), findsOneWidget);
    final navBefore = tester.state<NavigatorState>(find.byType(Navigator));

    gate.complete(DemoBackend());
    await tester.pumpAndSettle();
    expect(find.byType(UbaaLoginView), findsOneWidget);
    final navAfter = tester.state<NavigatorState>(find.byType(Navigator));
    expect(
      identical(navAfter, navBefore),
      isTrue,
      reason: '从启动等待页进入宿主应用不应销毁并重建 MaterialApp/Navigator',
    );
  });

  testWidgets('首帧回调执行前登出并同账号重登，不复用已失效的 OwnerBundle', (tester) async {
    final backend = _InteractiveBackend();
    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        recentFeatureStore: MemoryRecentFeatureStore(),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> signIn() async {
      await tester.enterText(find.byType(TextField).at(0), 'fixture-student');
      await tester.enterText(find.byType(TextField).at(1), 'fixture-password');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, '登录'));
    }

    // 在首个 home build 完成之后、post-frame 上报首帧之前立即登出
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
    await tester.pump();
    await pendingLogout;
    await tester.pumpAndSettle();

    expect(logoutTriggered, isTrue);
    expect(find.byType(UbaaLoginView), findsOneWidget);

    await signIn();
    await tester.pumpAndSettle();
    expect(find.byType(UbaaMainShell), findsOneWidget);

    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    await shell.home.onSaveRecentFeatures!(const [FeatureId.grades]);
    expect(await shell.home.onLoadRecentFeatures!(), [FeatureId.grades]);
  });
}

UbaaMainShell shellAfterOrBefore(WidgetTester tester) =>
    tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));

class _InteractiveBackend extends DemoBackend {
  _InteractiveBackend() : super(loginDelay: Duration.zero);

  Completer<void>? _refreshGate;

  void pauseNextRefresh() {
    _refreshGate ??= Completer<void>();
  }

  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async {
    if (_refreshGate case final gate?) {
      await gate.future;
    }
    return super.loadFeature(feature);
  }

  void completeRefresh() {
    _refreshGate?.complete();
    _refreshGate = null;
  }
}
