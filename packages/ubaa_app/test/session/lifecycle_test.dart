import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../support/controller/fakes.dart'
    show
        FixtureBlockingDisposeBackend,
        FixtureDelayedInitializeBackend,
        FixtureDelayedLogoutBackend,
        FixtureRebuildBackend;

void _registerLifecycleTests() {
  test('宿主重建 backend 后重新读取认证和路线状态', () async {
    final first = FixtureRebuildBackend(
      signedIn: false,
      activeRoutes: const <ConnectionMode>[],
    );
    final second = FixtureRebuildBackend(
      signedIn: true,
      activeRoutes: const <ConnectionMode>[ConnectionMode.webvpn],
    );
    var factoryCalls = 0;
    final controller = AppController(
      backend: first,
      backendFactory: () {
        factoryCalls++;
        return second;
      },
    );
    await controller.initialize();
    expect(controller.phase, AppPhase.login);

    expect(await controller.rebuildBackend(), isTrue);
    expect(factoryCalls, 1);
    expect(first.disposed, isTrue);
    expect(controller.phase, AppPhase.home);
    expect(controller.user?.username, 'student');
    expect(controller.activeRoutes, <ConnectionMode>[ConnectionMode.webvpn]);
    controller.dispose();
  });

  test('初始化进行中时生命周期重建安全拒绝且不释放旧 backend', () async {
    final first = FixtureDelayedInitializeBackend();
    final second = FixtureRebuildBackend(
      signedIn: true,
      activeRoutes: const <ConnectionMode>[ConnectionMode.direct],
    );
    var factoryCalls = 0;
    final controller = AppController(
      backend: first,
      backendFactory: () {
        factoryCalls++;
        return second;
      },
    );
    addTearDown(controller.dispose);
    final initializing = controller.initialize();
    await first.authStarted.future;

    expect(controller.phase, AppPhase.checkingSession);
    expect(await controller.rebuildBackend(), isFalse);
    await controller.initialize();
    expect(controller.phase, AppPhase.checkingSession);
    expect(factoryCalls, 0);
    expect(first.disposed, isFalse);
    expect(second.disposed, isFalse);

    first.releaseAuth.complete();
    await initializing;
    expect(controller.phase, AppPhase.login);
    expect(await controller.rebuildBackend(), isTrue);
    expect(factoryCalls, 1);
    expect(first.disposed, isTrue);
    expect(controller.user?.username, 'student');
  });

  test('controller 销毁与 backend 重建并发时每个 backend 只释放一次', () async {
    final first = FixtureBlockingDisposeBackend();
    final replacement = FixtureRebuildBackend(
      signedIn: false,
      activeRoutes: const <ConnectionMode>[],
    );
    final controller = AppController(
      backend: first,
      backendFactory: () => replacement,
    );
    await controller.initialize();

    final rebuilding = controller.rebuildBackend();
    await first.disposeStarted.future;
    controller.dispose();
    final firstCallsWhileBlocked = first.disposeCalls;

    first.releaseDispose.complete();
    expect(await rebuilding, isFalse);
    expect(firstCallsWhileBlocked, 1);
    expect(first.disposeCalls, 1);
    expect(replacement.disposeCalls, 1);
  });

  test('销毁后工厂返回原后端只保留销毁结果', () async {
    final first = FixtureRebuildBackend(
      signedIn: false,
      activeRoutes: const <ConnectionMode>[],
    );
    final factoryStarted = Completer<void>();
    final factory = Completer<UbaaBackend>();
    final controller = AppController(
      backend: first,
      backendFactory: () {
        factoryStarted.complete();
        return factory.future;
      },
    );
    await controller.initialize();
    final rebuilding = controller.rebuildBackend();
    await factoryStarted.future;
    final phase = controller.phase;
    controller.dispose();
    factory.complete(first);

    expect(await rebuilding, isFalse);
    expect(first.disposeCalls, 1);
    expect(controller.phase, phase);
    expect(controller.error, isNull);
  });

  test('并发重建只运行一次工厂，退出接管后不发布工厂的迟到失败', () async {
    final first = FixtureDelayedLogoutBackend();
    final factoryStarted = Completer<void>();
    final factory = Completer<UbaaBackend>();
    var factoryCalls = 0;
    final controller = AppController(
      backend: first,
      backendFactory: () {
        factoryCalls++;
        if (factoryCalls == 1) factoryStarted.complete();
        return factory.future;
      },
    );
    addTearDown(controller.dispose);
    final rebuilding = controller.rebuildBackend();
    await factoryStarted.future;
    final competing = controller.rebuildBackend();
    final signingOut = controller.logout();
    factory.completeError(const BackendException(UbaaErrorCode.internalError));
    expect(await competing, isFalse);
    expect(await rebuilding, isFalse);
    await first.logoutStarted.future;
    first.releaseLogout.complete();
    await signingOut;

    expect(factoryCalls, 1);
    expect(controller.phase, AppPhase.login);
    expect(controller.error, isNull);
    expect(controller.diagnostics.records, isEmpty);
  });
}

void main() {
  _registerLifecycleTests();
}
