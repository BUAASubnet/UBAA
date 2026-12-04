import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/async_pause.dart';

void main() {
  for (final fails in <bool>[false, true]) {
    test('再次选择原策略使较早${fails ? '失败' : '成功'}失效', () async {
      final backend = _RouteBackend(RoutePolicy.direct);
      final controller = AppController(backend: backend);
      addTearDown(controller.dispose);
      await controller.initialize();
      final pending = backend.delayNext();
      final old = controller.setRoutePolicy(RoutePolicy.webvpn);
      await pending.started.future;
      await controller.setRoutePolicy(RoutePolicy.direct);
      pending.finish(fails);
      await old;
      expect(controller.loginForm.routePolicy, RoutePolicy.direct);
      expect(controller.error, isNull);
      expect(backend.requested, <RoutePolicy>[
        RoutePolicy.webvpn,
        RoutePolicy.direct,
      ]);
    });
    test('路线切换在途时禁止重建，收尾后重建核对真实策略：$fails', () async {
      final previous = _RouteBackend(RoutePolicy.direct);
      final replacement = _RouteBackend(RoutePolicy.webvpn);
      final controller = AppController(
        backend: previous,
        backendFactory: () => replacement,
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      final pending = previous.delayNext();
      final change = controller.setRoutePolicy(RoutePolicy.webvpn);
      await pending.started.future;
      expect(await controller.rebuildBackend(), isFalse);
      expect(previous.disposed, isFalse);
      pending.finish(fails);
      await change;
      expect(await controller.rebuildBackend(), isTrue);
      expect(controller.loginForm.routePolicy, RoutePolicy.webvpn);
      expect(controller.error, isNull);
      expect(replacement.loginCalls, 0);
    });

    test('后续路线选择不能被旧${fails ? '失败' : '成功'}覆盖', () async {
      final backend = _RouteBackend(RoutePolicy.direct);
      final controller = AppController(backend: backend);
      addTearDown(controller.dispose);
      await controller.initialize();
      final pending = backend.delayNext();
      final old = controller.setRoutePolicy(RoutePolicy.webvpn);
      await pending.started.future;
      await controller.setRoutePolicy(RoutePolicy.auto);
      expect(controller.loginForm.routePolicy, RoutePolicy.auto);
      pending.finish(fails);
      await old;
      expect(controller.loginForm.routePolicy, RoutePolicy.auto);
      expect(controller.error, isNull);
      expect(backend.loginCalls, 0);
    });

    test('退出后旧路线${fails ? '失败' : '成功'}不能恢复状态', () async {
      final backend = _RouteBackend(RoutePolicy.direct);
      final controller = AppController(backend: backend);
      addTearDown(controller.dispose);
      await controller.initialize();
      final pending = backend.delayNext();
      final change = controller.setRoutePolicy(RoutePolicy.webvpn);
      await pending.started.future;
      await controller.logout();
      pending.finish(fails);
      await change;
      expect(controller.phase, AppPhase.login);
      expect(controller.user, isNull);
      expect(controller.activeRoutes, isEmpty);
      expect(controller.loginForm.routePolicy, RoutePolicy.direct);
      expect(controller.error, isNull);
    });
  }

  test('首页恢复重建期间只把最后一次路线选择写入继任后端', () async {
    const limit = Duration(seconds: 5);
    final factory = AsyncPause();
    final saved = _SavedRoute();
    final previous = _PersistentRouteBackend(saved);
    final replacement = _PersistentRouteBackend(saved);
    final controller = AppController(
      backend: previous,
      backendFactory: () async {
        await factory.pause();
        return replacement;
      },
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    expect(controller.phase, AppPhase.home);
    previous.dead = true;
    final recovering = controller.resumeSession();
    Future<void>? first;
    Future<void>? last;
    try {
      await factory.reached.timeout(limit);
      first = controller.setRoutePolicy(RoutePolicy.webvpn);
      last = controller.setRoutePolicy(RoutePolicy.auto);
      expect(previous.requested, isEmpty);
      expect(saved.policy, RoutePolicy.direct);
    } finally {
      factory.release();
      await recovering.timeout(limit);
      await first?.timeout(limit);
      await last?.timeout(limit);
    }
    expect(previous.requested, isEmpty);
    expect(previous.disposed, isTrue);
    expect(replacement.requested, [RoutePolicy.auto]);
    expect(saved.policy, RoutePolicy.auto);
    expect(controller.loginForm.routePolicy, RoutePolicy.auto);
  });

  for (final outcome in ['网络失败', '退出', '销毁']) {
    test('继任后端开始恢复会话后遇到$outcome，丢弃暂存路线', () async {
      const limit = Duration(seconds: 5);
      final factory = AsyncPause();
      final auth = AsyncPause();
      final saved = _SavedRoute();
      final previous = _PersistentRouteBackend(saved);
      final replacement = _PersistentRouteBackend(saved)
        ..authPause = auth
        ..authFails = outcome == '网络失败';
      final controller = AppController(
        backend: previous,
        backendFactory: () async {
          await factory.pause();
          return replacement;
        },
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      previous.dead = true;
      final recovering = controller.resumeSession();
      Future<void>? selection;
      try {
        try {
          await factory.reached.timeout(limit);
          selection = controller.setRoutePolicy(RoutePolicy.webvpn);
        } finally {
          factory.release();
        }
        await auth.reached.timeout(limit);
        expect(previous.disposed, isTrue);
        if (outcome == '退出') await controller.logout().timeout(limit);
        if (outcome == '销毁') controller.dispose();
      } finally {
        auth.release();
        await recovering.timeout(limit);
        await selection?.timeout(limit);
      }
      expect(previous.requested, isEmpty);
      expect(replacement.requested, isEmpty);
      expect(controller.hasQueuedRouteSelection, isFalse);
      expect(saved.policy, RoutePolicy.direct);
      expect(controller.loginForm.routePolicy, RoutePolicy.direct);
      if (outcome == '网络失败') {
        expect(
          controller.sessionRecoveryStatus,
          SessionRecoveryStatus.unavailable,
        );
        expect(controller.error?.code, UbaaErrorCode.networkError);
      }
    });
  }

  test('路线切换的同步通知中再次选择时只保存后一次', () async {
    const limit = Duration(seconds: 5);
    final saved = _SavedRoute();
    final backend = _PersistentRouteBackend(saved);
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    await controller.initialize();
    Future<void>? latest;
    void reselect() {
      controller.removeListener(reselect);
      latest = controller.setRoutePolicy(RoutePolicy.auto);
    }

    controller.addListener(reselect);
    await controller.setRoutePolicy(RoutePolicy.webvpn).timeout(limit);
    expect(latest, isNotNull);
    await latest!.timeout(limit);
    expect(backend.requested, [RoutePolicy.auto]);
    expect(backend.policy, RoutePolicy.auto);
    expect(saved.policy, RoutePolicy.auto);
    expect(controller.loginForm.routePolicy, RoutePolicy.auto);
  });
}

class _SavedRoute {
  RoutePolicy policy = RoutePolicy.direct;
}

class _PersistentRouteBackend extends _RouteBackend
    implements RoutePolicyBackend {
  _PersistentRouteBackend(this.saved) : super(saved.policy);

  final _SavedRoute saved;
  bool dead = false;
  AsyncPause? authPause;
  bool authFails = false;

  @override
  Future<AuthStatus> authStatus() async {
    if (dead) {
      throw const BackendException(
        UbaaErrorCode.internalError,
        clientDisposed: true,
      );
    }
    final pause = authPause;
    authPause = null;
    await pause?.pause();
    if (authFails) throw const BackendException(UbaaErrorCode.networkError);
    return super.authStatus();
  }

  @override
  Future<BackendRouteSettings> setDefaultRoutePolicy(RoutePolicy value) async {
    requested.add(value);
    saved.policy = policy = value;
    return routeSettings();
  }
}

class _PendingRoute {
  final started = Completer<void>();
  final release = Completer<void>();

  void finish(bool fails) {
    if (fails) {
      release.completeError(
        const BackendException(UbaaErrorCode.internalError),
      );
    } else {
      release.complete();
    }
  }
}

class _RouteBackend
    implements UbaaBackend, RouteSettingsBackend, BackendLifecycle {
  _RouteBackend(this.policy);

  RoutePolicy policy;
  _PendingRoute? pending;
  bool disposed = false;
  int loginCalls = 0;
  final requested = <RoutePolicy>[];

  _PendingRoute delayNext() => pending = _PendingRoute();

  @override
  Future<AuthStatus> authStatus() async => AuthStatus.signedIn;

  @override
  Future<UserSummary?> userInfo() async =>
      const UserSummary(username: 'synthetic-route-account');

  @override
  Future<BackendRouteSettings> routeSettings() async => BackendRouteSettings(
    defaultPolicy: policy,
    activeRoutes: ConnectionMode.values,
  );

  @override
  Future<void> prepareLogin(RoutePolicy value) async {
    requested.add(value);
    final waiting = pending;
    pending = null;
    if (waiting != null) {
      waiting.started.complete();
      await waiting.release.future;
    }
    policy = value;
  }

  @override
  Future<void> login(LoginInput input) async => loginCalls++;

  @override
  Future<void> logout() async {}

  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async =>
      const FeatureResult.empty();

  @override
  Future<void> dispose() async => disposed = true;
}
