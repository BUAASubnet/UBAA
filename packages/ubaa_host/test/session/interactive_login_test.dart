import 'dart:async';
import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_host/src/coordinators/login_presenter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/materials.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' as offline;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('原地登录双击只推入一条路由，验证码成功只移除自己的两条路由', (tester) async {
    final client = _CaptchaClient()..savedSession = true;
    final session = AppSession(
      configDir: '/tmp/ubaa-presenter-captcha',
      bridge: FakeBridgeAdapter(
        openClientFactory: () => client,
        accountClientFactory: (_, _) => client,
      ),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final nav = GlobalKey<NavigatorState>();
    final presenter = HostLoginPresenter(
      session: session,
      navigatorKey: nav,
      credentialPersistenceAvailable: false,
      isDisposed: () => false,
      privacyAccepted: () => true,
      acceptPrivacy: () async {},
      openAppLink: (_) async => false,
      appServiceAvailable: () => false,
      readDiagnostics: () => '',
    );
    addTearDown(presenter.dispose);
    final observer = _RouteObserver();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        navigatorObservers: [observer],
        home: const Scaffold(body: Text('底层主页')),
      ),
    );
    unawaited(
      nav.currentState!.push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold(body: Text('原有功能页'))),
      ),
    );
    await tester.pumpAndSettle();
    final page = observer.routes.last;
    final context = tester.element(find.text('原有功能页'));
    presenter.showInPlaceLogin(context);
    presenter.showInPlaceLogin(context);
    await tester.pumpAndSettle();
    expect(
      observer.routes.whereType<ModalBottomSheetRoute<void>>(),
      hasLength(1),
    );
    final form = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
    form.onUsernameChanged('fixture-user');
    form.onPasswordChanged('合成密码');
    form.onSubmit();
    await tester.pumpAndSettle();
    final captcha = tester.widget<UbaaCaptchaDialog>(
      find.byType(UbaaCaptchaDialog),
    );
    captcha.onAnswerChanged('1234');
    captcha.onSubmit();
    captcha.onSubmit();
    await tester.pump();
    expect(client.submits, 1);
    expect(
      tester
          .widget<UbaaCaptchaDialog>(find.byType(UbaaCaptchaDialog))
          .isLoading,
      isTrue,
    );
    client.pause.release();
    await tester.pumpAndSettle();
    expect(page.isCurrent, isTrue);
    expect(find.text('原有功能页'), findsOneWidget);
    expect(find.byType(UbaaLoginView), findsNothing);
    expect(find.byType(UbaaCaptchaDialog), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('关闭原地登录面板会丢弃迟到的首次验证码', (tester) async {
    final pause = AsyncPause();
    final client = _CaptchaClient()..startPause = pause;
    final session = AppSession(
      configDir: '/tmp/ubaa-presenter-cancel',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final nav = GlobalKey<NavigatorState>();
    final presenter = HostLoginPresenter(
      session: session,
      navigatorKey: nav,
      credentialPersistenceAvailable: false,
      isDisposed: () => false,
      privacyAccepted: () => true,
      acceptPrivacy: () async {},
      openAppLink: (_) async => false,
      appServiceAvailable: () => false,
      readDiagnostics: () => '',
    );
    addTearDown(presenter.dispose);
    await tester.pumpWidget(
      MaterialApp(navigatorKey: nav, home: const Scaffold()),
    );
    presenter.showInPlaceLogin(nav.currentContext!);
    await tester.pumpAndSettle();
    final form = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
    form.onPasswordChanged('合成密码');
    form.onSubmit();
    await pause.reached;
    expect(session.loginVerification.value, isNull);
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(client.cancelledAttempts, 1);
    pause.release();
    await tester.pumpAndSettle();
    expect(client.cancelledAttempts, 1);
    expect(session.loginVerification.value, isNull);
    expect(find.byType(UbaaCaptchaDialog), findsNothing);
    presenter.showInPlaceLogin(nav.currentContext!);
    await tester.pumpAndSettle();
    expect(
      tester.widget<UbaaLoginView>(find.byType(UbaaLoginView)).password,
      isEmpty,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('任务登录未打开、放弃或原交接已失效时释放等待，不转成普通登录', (tester) async {
    final client = _CaptchaClient();
    final session = AppSession(
      configDir: '/fixture',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final nav = GlobalKey<NavigatorState>();
    final presenter = HostLoginPresenter(
      session: session,
      navigatorKey: nav,
      credentialPersistenceAvailable: false,
      isDisposed: () => false,
      privacyAccepted: () => true,
      acceptPrivacy: () async {},
      openAppLink: (_) async => false,
      appServiceAvailable: () => false,
      readDiagnostics: () => '',
    );
    addTearDown(presenter.dispose);
    await tester.pumpWidget(
      MaterialApp(navigatorKey: nav, home: const Scaffold()),
    );
    final cancelled = <int>[];
    AiTaskAuthentication request(int index) => AiTaskAuthentication(
      cancel: () => cancelled.add(index),
      continuesWith: (_) => false,
    );
    final first = request(1);
    presenter.showInPlaceLogin(nav.currentContext!, task: first);
    presenter.showInPlaceLogin(nav.currentContext!, task: first);
    presenter.showInPlaceLogin(nav.currentContext!, task: request(2));
    await tester.pumpAndSettle();
    expect(cancelled, [2]);
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(cancelled, [2, 1]);
    presenter.showInPlaceLogin(nav.currentContext!, task: request(3));
    await tester.pumpAndSettle();
    final form = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
    form.onPasswordChanged('合成密码');
    form.onSubmit();
    await tester.pumpAndSettle();
    expect(cancelled, [2, 1, 3]);
    expect(session.loginVerification.value, isNull);
    expect(find.byType(UbaaCaptchaDialog), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  test('验证码完成阶段抛错后立即清除尝试与验证码', () async {
    final client = _CaptchaClient()
      ..completionError = const BackendException(UbaaErrorCode.networkError);
    final session = AppSession(
      configDir: '/tmp/ubaa-captcha-completion',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    await session.reauthenticateInPlace(
      const LoginInput(username: 'fixture-user', password: '合成密码'),
    );
    expect(session.loginVerification.value, isNotNull);
    session.setLoginCaptchaAnswer(ConnectionMode.direct, '1234');
    final submitting = session.submitLoginCaptcha();
    final failed = expectLater(submitting, throwsA(isA<BackendException>()));
    await client.pause.reached;
    client.pause.release();
    await failed;
    expect(session.loginVerification.value, isNull);
    await session.submitLoginCaptcha();
    expect(client.submits, 1);
  });

  testWidgets('登录挂起期间展示加载态，完成后进入主页且无路线 UI', (tester) async {
    await tester.binding.setSurfaceSize(const Size(950, 1300));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final loginPause = AsyncPause();
    final client = FakeBridgeSessionClient()..loginPause = loginPause;
    final backend = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        localAccountStore: MemoryLocalAccountStore(),
        preferenceValues: acceptedPrivacyPreferences(),
        credentialVault: MemoryCredentialVault(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('连接模式'), findsNothing);
    await tester.enterText(
      find.widgetWithText(TextField, '学号'),
      'synthetic-account',
    );
    await tester.enterText(
      find.widgetWithText(TextField, '密码'),
      'synthetic-password',
    );
    await tester.pump();
    await tester.ensureVisible(find.widgetWithText(FilledButton, '登录'));
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pump();
    await loginPause.reached;

    expect(
      tester.widget<UbaaLoginView>(find.byType(UbaaLoginView)).isLoading,
      isTrue,
    );
    loginPause.release();
    await tester.pumpAndSettle();
    expect(find.byType(UbaaMainShell), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('需要人工验证的离线首页可原位完成登录，保留导航并更新本地账号凭证', (tester) async {
    await tester.runAsync(() async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final materials = syntheticMaterials(
        offline.MemoryMaterials(),
        tester: tester,
      );
      await materials.probe();
      final accounts = SecureLocalAccountStore(materials);
      final before = await accounts.retain(
        'synthetic-account',
        retainSession: true,
      );
      final originalKey = await accounts.cacheKey(before.account!);
      final vault = PlatformCredentialVault(
        store: MaterialCredentialStore(materials),
      );
      final client = FakeBridgeSessionClient(accountId: 'synthetic-account')
        ..savedSession = true;
      final backend = FakeBridgeAdapter(
        openClientFactory: () => client,
        accountClientFactory: (_, _) => client,
      );
      await tester.pumpWidget(
        buildTestHost(
          backend: backend,
          localAccountStore: accounts,
          preferenceValues: acceptedPrivacyPreferences(),
          credentialVault: vault,
        ),
      );
      await offline.pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
      );

      client.emitEvent(const AuthNeedsInteractionEvent(reason: '需要人工验证'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('完成登录'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey<String>('tab-校园')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('完成登录'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, '学号'),
        'synthetic-account',
      );
      await tester.enterText(
        find.widgetWithText(TextField, '密码'),
        'synthetic-password',
      );
      await tester.tap(find.text('记住密码'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.widgetWithText(FilledButton, '登录'));
      await tester.tap(find.widgetWithText(FilledButton, '登录'));
      await offline.pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isEmpty,
      );

      expect(find.byType(UbaaLoginView), findsNothing);
      expect(find.byType(UbaaMainShell), findsOneWidget);
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        UiDestination.campus.index,
      );
      expect((await accounts.read())!.canRestore, isTrue);
      expect((await accounts.read())!.account!.username, 'synthetic-account');
      expect((await accounts.read())!.account!.id, before.account!.id);
      expect(await accounts.cacheKey(before.account!), originalKey);
      expect(
        (await accounts.read())!.generation,
        greaterThan(before.generation),
      );
      expect((await vault.read())!.username, 'synthetic-account');
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('登录失败展示领域错误并允许修改输入重试', (tester) async {
    final client = FakeBridgeSessionClient()
      ..loginError = const BackendException(
        UbaaErrorCode.authenticationRequired,
      );
    final backend = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        localAccountStore: MemoryLocalAccountStore(),
        preferenceValues: acceptedPrivacyPreferences(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextField, '学号'), 'u1');
    await tester.enterText(find.widgetWithText(TextField, '密码'), 'bad-pass');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pumpAndSettle();

    expect(find.byType(UbaaMainShell), findsNothing);
    expect(find.byType(UbaaLoginView), findsOneWidget);
    expect(
      tester.widget<UbaaLoginView>(find.byType(UbaaLoginView)).error,
      isNotNull,
    );

    client.loginError = null;
    await tester.enterText(find.widgetWithText(TextField, '密码'), 'good-pass');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pumpAndSettle();
    expect(find.byType(UbaaMainShell), findsOneWidget);
  });
}

class _RouteObserver extends NavigatorObserver {
  final routes = <Route<dynamic>>[];
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      routes.add(route);
}

class _CaptchaClient extends FakeBridgeSessionClient
    implements InteractiveLoginSessionClient {
  final pause = AsyncPause();
  int submits = 0;
  int cancelledAttempts = 0;
  AsyncPause? startPause;
  Object? completionError;

  @override
  Future<InteractiveLoginAttempt> startInteractiveLogin(
    String username,
    String password,
  ) async {
    await startPause?.pause();
    return InteractiveLoginAttempt(
      verification: LoginVerificationState(
        routes: [
          LoginRouteVerification(
            route: ConnectionMode.direct,
            status: LoginRouteVerificationStatus.captchaRequired,
            frame: CaptchaPixelFrame(width: 1, height: 1, rgba: Uint8List(4)),
            validFor: const Duration(minutes: 2),
          ),
        ],
      ),
      readiness: BridgeLoginReadiness.noneReady,
      rawOutcome: 'synthetic-captcha',
    );
  }

  @override
  Future<InteractiveLoginAttempt> submitInteractiveCaptcha(
    InteractiveLoginAttempt current, {
    required String username,
    required String password,
    required Map<ConnectionMode, String> answers,
  }) async {
    submits++;
    await pause.pause();
    return InteractiveLoginAttempt(
      verification: LoginVerificationState(
        routes: const [
          LoginRouteVerification(
            route: ConnectionMode.direct,
            status: LoginRouteVerificationStatus.ready,
          ),
        ],
      ),
      readiness: BridgeLoginReadiness.allReady,
      rawOutcome: 'synthetic-ready',
    );
  }

  @override
  Future<InteractiveLoginAttempt> refreshInteractiveCaptcha(
    InteractiveLoginAttempt current,
    ConnectionMode route,
  ) async => current;

  @override
  Future<BridgeLoginOutcome> completeInteractiveLogin(
    InteractiveLoginAttempt current,
  ) async {
    if (completionError case final error?) throw error;
    return const BridgeLoginOutcome(
      readiness: BridgeLoginReadiness.allReady,
      routes: [],
      profile: BridgeUserProfile(username: 'fixture-user'),
    );
  }

  @override
  void cancelInteractiveLogin(InteractiveLoginAttempt? current) {
    cancelledAttempts++;
    current?.verification.releaseFrames();
  }
}
