import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import '../support/controller/fakes.dart'
    show
        FixtureDelayedFeatureBackend,
        FixtureDelayedLoginBackend,
        FixtureDelayedLogoutBackend,
        FixtureDelayedRoutePolicyBackend,
        FixtureDelayedSignedInInitializeBackend,
        FixtureFlakyBackend,
        FixtureRebuildBackend;

void _registerRaceTests() {
  for (final completionOrder in const <List<FeatureId>>[
    <FeatureId>[FeatureId.schedule, FeatureId.evaluation],
    <FeatureId>[FeatureId.evaluation, FeatureId.schedule],
  ]) {
    test('无关领域并发刷新均保留各自最新结果：${completionOrder.first.name}先完成', () async {
      final backend = _IndependentFeatureBackend();
      final controller = AppController(backend: backend);

      final schedule = controller.refreshHome(
        only: const <FeatureId>[FeatureId.schedule],
      );
      await backend.started(FeatureId.schedule);
      final evaluation = controller.refreshHome(
        only: const <FeatureId>[FeatureId.evaluation],
      );
      await backend.started(FeatureId.evaluation);

      for (final feature in completionOrder) {
        backend.complete(
          feature,
          FeatureResult.success(
            summary: '${feature.name}-fresh',
            details: <FeatureDetail>[FeatureDetail(title: feature.name)],
          ),
        );
      }
      await Future.wait(<Future<void>>[schedule, evaluation]);

      expect(
        controller.snapshots[FeatureId.schedule]!.summary,
        'schedule-fresh',
      );
      expect(
        controller.snapshots[FeatureId.evaluation]!.summary,
        'evaluation-fresh',
      );
      controller.dispose();
    });
  }

  test('controller 销毁后初始化不会继续读取用户或刷新首页', () async {
    final backend = FixtureDelayedSignedInInitializeBackend();
    final controller = AppController(backend: backend);
    final initializing = controller.initialize();
    await backend.authStarted.future;

    controller.dispose();
    backend.releaseAuth.complete();
    await initializing;

    expect(backend.userInfoCalls, 0);
    expect(backend.featureLoads, 0);
  });

  test('销毁后路线设置初始化不会继续读取认证状态', () async {
    final backend = _DelayedRouteInitializeBackend();
    final controller = AppController(backend: backend);
    final initializing = controller.initialize();
    await backend.routeSettingsStarted.future;

    controller.dispose();
    backend.releaseRouteSettings.complete();
    await initializing;

    expect(backend.authStatusCalls, 0);
    expect(controller.loginForm.routePolicy, RoutePolicy.auto);
  });

  test('初始化读取资料期间改填账号后不发布旧账号的失败', () async {
    const limit = Duration(seconds: 5);
    final backend = _PendingProfileBackend();
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    final initializing = controller.initialize();
    try {
      await backend.profileStarted.future.timeout(limit);
      controller.setUsername('fixture-next-account');
    } finally {
      backend.profile.completeError(
        const BackendException(UbaaErrorCode.invalidCredentials),
      );
      await initializing.timeout(limit);
    }

    expect(controller.phase, AppPhase.login);
    expect(controller.loginForm.username, 'fixture-next-account');
    expect(controller.user, isNull);
    expect(controller.error, isNull);
    expect(controller.diagnostics.records, isEmpty);
  });

  for (final editUsername in [true, false]) {
    for (final code in [
      UbaaErrorCode.networkError,
      UbaaErrorCode.updateRequired,
    ]) {
      test(
        '初始化期间修改${editUsername ? '用户名' : '密码'}后保留 ${code.wireName}',
        () async {
          const limit = Duration(seconds: 5);
          final backend = _PendingProfileBackend();
          final controller = AppController(backend: backend);
          addTearDown(controller.dispose);
          final initializing = controller.initialize();
          try {
            await backend.profileStarted.future.timeout(limit);
            if (editUsername) {
              controller.setUsername('fixture-next-account');
            } else {
              controller.setPassword('fixture-next-password');
            }
          } finally {
            backend.profile.completeError(BackendException(code));
            await initializing.timeout(limit);
          }
          expect(controller.phase, AppPhase.login);
          expect(controller.user, isNull);
          expect(
            controller.loginForm.username,
            editUsername ? 'fixture-next-account' : '',
          );
          expect(
            controller.loginForm.password,
            editUsername ? '' : 'fixture-next-password',
          );
          expect(controller.error?.code, code);
          final record = controller.diagnostics.records.single;
          expect(record.code, code);
          expect(record.operation, DiagnosticOperation.initialization);
          expect(
            record.initializationStage,
            DiagnosticInitializationStage.sessionState,
          );
        },
      );
    }
  }

  test('初始化读取路线期间改填账号后丢弃迟到的路线设置', () async {
    const limit = Duration(seconds: 5);
    final backend = _DelayedRouteInitializeBackend();
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    final initializing = controller.initialize();
    try {
      await backend.routeSettingsStarted.future.timeout(limit);
      controller.setUsername('fixture-next-account');
    } finally {
      backend.releaseRouteSettings.complete();
      await initializing.timeout(limit);
    }
    expect(controller.phase, AppPhase.login);
    expect(controller.loginForm.routePolicy, RoutePolicy.auto);
    expect(controller.loginForm.username, 'fixture-next-account');
    expect(backend.authStatusCalls, 0);
  });

  test('controller 销毁后延迟登录不会继续读取用户或保存凭据', () async {
    final backend = FixtureDelayedLoginBackend();
    final vault = MemoryCredentialVault();
    final controller = AppController(backend: backend, credentialVault: vault);
    controller.setUsername('student');
    controller.setPassword('secret');

    final loggingIn = controller.submitLogin();
    await backend.loginStarted.future;
    controller.dispose();
    backend.releaseLogin.complete();
    await loggingIn;

    expect(backend.userInfoCalls, 0);
    expect(vault.saveCount, 0);
  });

  test('controller 销毁后延迟路线设置不会回写策略', () async {
    final backend = FixtureDelayedRoutePolicyBackend();
    final controller = AppController(backend: backend);

    final changing = controller.setRoutePolicy(RoutePolicy.webvpn);
    await backend.prepareStarted.future;
    controller.dispose();
    backend.releasePrepare.complete();
    await changing;

    expect(backend.routeSettingsCalls, 0);
    expect(controller.loginForm.routePolicy, RoutePolicy.auto);
  });

  test('controller 销毁后延迟注销不会回写登录状态', () async {
    final backend = FixtureDelayedLogoutBackend();
    final controller = AppController(backend: backend);

    final loggingOut = controller.logout();
    await backend.logoutStarted.future;
    expect(controller.phase, AppPhase.login);
    var lateNotifications = 0;
    controller.addListener(() => lateNotifications++);
    controller.dispose();
    backend.releaseLogout.complete();
    await loggingOut;

    expect(controller.phase, AppPhase.login);
    expect(lateNotifications, 0);
  });

  test('销毁后延迟的注销失败不会发布错误', () async {
    final backend = FixtureDelayedLogoutBackend();
    final controller = AppController(backend: backend);

    final loggingOut = controller.logout();
    await backend.logoutStarted.future;
    controller.dispose();
    backend.releaseLogout.completeError(
      const BackendException(UbaaErrorCode.networkError),
    );
    await loggingOut;

    expect(controller.error, isNull);
    expect(controller.diagnostics.records, isEmpty);
  });

  test('controller 销毁后延迟的功能读取不会回写快照', () async {
    final backend = FixtureDelayedFeatureBackend();
    final controller = AppController(backend: backend);
    final refreshing = controller.refreshHome(
      only: const <FeatureId>[FeatureId.schedule],
    );
    await backend.loadStarted.future;

    expect(
      controller.snapshots[FeatureId.schedule]!.status,
      FeatureLoadStatus.loading,
    );
    controller.dispose();
    backend.releaseLoad.complete(
      const FeatureResult.success(
        summary: '不应回写',
        details: <FeatureDetail>[FeatureDetail(title: '不应回写')],
      ),
    );
    await refreshing;

    final snapshot = controller.snapshots[FeatureId.schedule]!;
    expect(snapshot.status, FeatureLoadStatus.loading);
    expect(snapshot.summary, isNull);
    expect(snapshot.details, isEmpty);
  });

  test('销毁后延迟的功能读取错误不会回写快照或诊断', () async {
    final backend = FixtureDelayedFeatureBackend();
    final controller = AppController(backend: backend);
    final refreshing = controller.refreshHome(
      only: const <FeatureId>[FeatureId.schedule],
    );
    await backend.loadStarted.future;

    controller.dispose();
    backend.releaseLoad.completeError(
      const BackendException(UbaaErrorCode.networkError),
    );
    await refreshing;

    final snapshot = controller.snapshots[FeatureId.schedule]!;
    expect(snapshot.status, FeatureLoadStatus.loading);
    expect(snapshot.error, isNull);
    expect(controller.diagnostics.records, isEmpty);
  });

  test('同一功能并发读取只交付较新的结果', () async {
    final started = List.generate(2, (_) => Completer<void>());
    final results = List.generate(2, (_) => Completer<FeatureResult>());
    var loads = 0;
    final backend = FixtureFlakyBackend(
      load: (_) {
        final index = loads++;
        started[index].complete();
        return results[index].future;
      },
    );
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    final first = controller.refreshHome(
      only: const <FeatureId>[FeatureId.schedule],
    );
    await started[0].future;
    final second = controller.refreshHome(
      only: const <FeatureId>[FeatureId.schedule],
    );
    await started[1].future;

    results[1].complete(const FeatureResult.success(summary: '较新结果'));
    await second;
    expect(controller.snapshots[FeatureId.schedule]!.summary, '较新结果');
    results[0].complete(const FeatureResult.success(summary: '较旧结果'));
    await first;

    expect(controller.snapshots[FeatureId.schedule]!.summary, '较新结果');
  });
}

class _PendingProfileBackend extends FixtureDelayedSignedInInitializeBackend {
  final profileStarted = Completer<void>();
  final profile = Completer<UserSummary?>();

  @override
  Future<AuthStatus> authStatus() async => AuthStatus.signedIn;

  @override
  Future<UserSummary?> userInfo() {
    profileStarted.complete();
    return profile.future;
  }
}

class _DelayedRouteInitializeBackend extends FixtureRebuildBackend {
  _DelayedRouteInitializeBackend()
    : super(signedIn: false, activeRoutes: const <ConnectionMode>[]);

  final routeSettingsStarted = Completer<void>();
  final releaseRouteSettings = Completer<void>();
  int authStatusCalls = 0;

  @override
  Future<AuthStatus> authStatus() async {
    authStatusCalls++;
    return super.authStatus();
  }

  @override
  Future<BackendRouteSettings> routeSettings() async {
    routeSettingsStarted.complete();
    await releaseRouteSettings.future;
    return const BackendRouteSettings(
      defaultPolicy: RoutePolicy.direct,
      activeRoutes: <ConnectionMode>[],
    );
  }
}

class _IndependentFeatureBackend implements UbaaBackend {
  final Map<FeatureId, Completer<void>> _started =
      <FeatureId, Completer<void>>{};
  final Map<FeatureId, Completer<FeatureResult>> _results =
      <FeatureId, Completer<FeatureResult>>{};

  Future<void> started(FeatureId feature) =>
      (_started[feature] ??= Completer<void>()).future;

  void complete(FeatureId feature, FeatureResult result) =>
      (_results[feature] ??= Completer<FeatureResult>()).complete(result);

  @override
  Future<AuthStatus> authStatus() async => AuthStatus.signedOut;

  @override
  Future<UserSummary?> userInfo() async => null;

  @override
  Future<void> prepareLogin(RoutePolicy policy) async {}

  @override
  Future<void> login(LoginInput input) async {}

  @override
  Future<void> logout() async {}

  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async {
    final started = _started[feature] ??= Completer<void>();
    if (!started.isCompleted) started.complete();
    return (_results[feature] ??= Completer<FeatureResult>()).future;
  }
}

void main() {
  _registerRaceTests();
}
