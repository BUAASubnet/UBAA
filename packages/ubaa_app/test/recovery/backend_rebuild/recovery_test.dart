import 'dart:async';
import 'dart:convert';
import 'package:ubaa_app/src/backend/unavailable.dart';
import 'package:ubaa_app/src/contracts/lifecycle.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/async_pause.dart';
import 'package:ubaa_test_support/materials.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/recovery.dart' as support;
import 'fakes.dart';

void main() {
  for (final fails in [false, true]) {
    test('继任工厂等待期间旧首页来源的${fails ? "失败" : "成功"}不交付', () async {
      final reading = AsyncPause();
      final factory = AsyncPause();
      final previous = _PausedHomeBackend(
        '旧首页来源',
        pause: reading,
        fails: fails,
      );
      final next = _PausedHomeBackend('新首页来源');
      final controller = AppController(
        backend: previous,
        backendFactory: () async {
          await factory.pause();
          return next;
        },
        localAccountStore: await support.savedAccounts(),
      );
      addTearDown(controller.dispose);
      await cachedHome(controller, previous);
      await controller.recoverSession(refreshHomeAfter: false);
      final pending = controller.refreshHome(only: [FeatureId.spoc]);
      await reading.reached;

      previous.dead = true;
      final recovering = controller.recoverSession(refreshHomeAfter: false);
      await factory.reached;
      final diagnostics = controller.diagnostics.records.toList();
      reading.release();
      await pending;
      for (final snapshots in [
        controller.homeSnapshots,
        controller.snapshots,
      ]) {
        final snapshot = snapshots[FeatureId.spoc]!;
        expect(snapshot.status, FeatureLoadStatus.idle);
        expect(snapshot.details, isEmpty);
        expect(snapshot.error, isNull);
      }
      expect(controller.diagnostics.records, diagnostics);

      factory.release();
      await recovering;
      await controller.refreshHome(only: [FeatureId.spoc]);
      expect(
        controller.homeSnapshots[FeatureId.spoc]!.details.single.title,
        '新首页来源',
      );
    });
  }

  for (final unavailable in [false, true]) {
    for (final readFails in [false, true]) {
      test(
        '工厂${unavailable ? '不可用' : '抛错'}时旧首页${readFails ? '失败' : '成功'}结束加载并保留内容',
        () async {
          const limit = Duration(seconds: 5);
          final reading = Completer<void>();
          final factory = Completer<void>();
          final factoryEntered = Completer<void>();
          final previous = _PausedHomeBackend('已展示课程');
          final controller = AppController(
            backend: previous,
            backendFactory: () async {
              factoryEntered.complete();
              await factory.future;
              if (unavailable) return const UnavailableBackend();
              throw StateError('合成工厂失败');
            },
            localAccountStore: await support.savedAccounts(),
          );
          addTearDown(controller.dispose);
          await cachedHome(controller, previous);
          await controller.recoverSession(refreshHomeAfter: false);
          await controller.refreshHome(only: [FeatureId.spoc]);
          final readEntered = Completer<void>();
          previous.nextSpoc = () async {
            readEntered.complete();
            await reading.future;
            if (readFails) {
              throw const BackendException(UbaaErrorCode.upstreamChanged);
            }
            return const FeatureResult.success(
              details: [FeatureDetail(title: '作废的课程')],
            );
          };

          final pending = controller.retryFeature(FeatureId.spoc);
          Future<void>? recovering;
          try {
            await readEntered.future.timeout(limit);
            expect(
              controller.homeSnapshots[FeatureId.spoc]!.status,
              FeatureLoadStatus.loading,
            );
            previous.dead = true;
            recovering = controller.recoverSession(refreshHomeAfter: false);
            await factoryEntered.future.timeout(limit);
            reading.complete();
            await pending.timeout(limit);
            factory.complete();
            await recovering.timeout(limit);

            expect(controller.homeState.busy, isFalse);
            for (final snapshots in [
              controller.homeSnapshots,
              controller.snapshots,
            ]) {
              final snapshot = snapshots[FeatureId.spoc]!;
              expect(snapshot.status, FeatureLoadStatus.stale);
              expect(snapshot.details.single.title, '已展示课程');
              expect(snapshot.error, isNull);
              expect(snapshot.refining, isFalse);
            }
            expect(
              controller.diagnostics.records.where(
                (record) =>
                    record.feature == FeatureId.spoc && record.code != null,
              ),
              isEmpty,
            );
          } finally {
            if (!reading.isCompleted) reading.complete();
            if (!factory.isCompleted) factory.complete();
            await pending.timeout(limit);
            await recovering?.timeout(limit);
          }
        },
      );
    }
  }

  for (final dispose in [false, true]) {
    test('工厂仍在等待时${dispose ? '销毁' : '退出'}会结束首页重试', () async {
      const limit = Duration(seconds: 5);
      final factory = AsyncPause();
      var reads = 0;
      Future<FeatureResult> read() async {
        reads++;
        return const FeatureResult.success(
          details: [FeatureDetail(title: '已撤销的读取')],
        );
      }

      final previous = _PausedHomeBackend('原后端')..nextSpoc = read;
      final next = _PausedHomeBackend('继任后端')..nextSpoc = read;
      final controller = AppController(
        backend: previous,
        backendFactory: () async {
          await factory.pause();
          return next;
        },
        localAccountStore: await support.savedAccounts(),
      );
      addTearDown(controller.dispose);
      await cachedHome(controller, previous);
      await controller.recoverSession(refreshHomeAfter: false);
      previous.dead = true;
      final recovering = controller.recoverSession(refreshHomeAfter: false);
      Future<void>? retry;
      try {
        await factory.reached.timeout(limit);
        retry = controller.retryFeature(FeatureId.spoc);
        if (dispose) {
          controller.dispose();
        } else {
          await controller.logout().timeout(limit);
        }
        final snapshot = controller.homeSnapshots[FeatureId.spoc];
        await retry.timeout(limit);
        expect(next.disposed, 0);
        expect(reads, 0);
        expect(controller.homeSnapshots[FeatureId.spoc], same(snapshot));
      } finally {
        factory.release();
        await recovering.timeout(limit);
        await retry?.timeout(limit);
      }
      expect(next.disposed, 1);
      expect(reads, 0);
      expect(controller.homeSnapshots[FeatureId.spoc]!.details, isEmpty);
    });
  }

  test('持久账号末次校验期间重试首页来源，继任后端交付结果', () async {
    const limit = Duration(seconds: 5);
    final validation = _PausingAccountIndex();
    final materials = syntheticMaterials(validation);
    await materials.probe();
    final accounts = SecureLocalAccountStore(materials);
    await accounts.retain('fixture-user', retainSession: true);
    final previous = _PersistentHomeBackend(validation);
    final next = _PausedHomeBackend('继任课堂');
    final controller = AppController(
      backend: previous,
      backendFactory: () => next,
      localAccountStore: accounts,
    );
    addTearDown(controller.dispose);
    await cachedHome(controller, previous);
    await controller.recoverSession(refreshHomeAfter: false);

    final oldRead = Completer<void>();
    final delivered = Completer<void>();
    var oldCalls = 0;
    var nextCalls = 0;
    previous.nextSpoc = () async {
      oldCalls++;
      await oldRead.future;
      return const FeatureResult.success(
        details: [FeatureDetail(title: '旧课堂')],
      );
    };
    next.nextSpoc = () async {
      nextCalls++;
      return const FeatureResult.success(
        details: [FeatureDetail(title: '继任课堂')],
      );
    };
    controller.addListener(() {
      if (!delivered.isCompleted &&
          controller
                  .homeSnapshots[FeatureId.spoc]!
                  .details
                  .firstOrNull
                  ?.title ==
              '继任课堂') {
        delivered.complete();
      }
    });
    previous.dead = true;
    final recovering = controller.recoverSession();
    Future<void>? retry;
    try {
      await validation.entered.future.timeout(
        limit,
        onTimeout: () {
          throw TestFailure(
            '未等到末次账号校验，旧后端释放次数 ${previous.disposed}，恢复状态 ${controller.sessionRecoveryStatus}',
          );
        },
      );
      expect(previous.disposed, 1);
      final beforeRetry = controller.homeSnapshots[FeatureId.spoc];
      retry = controller.retryFeature(FeatureId.spoc);
      expect(controller.homeSnapshots[FeatureId.spoc], same(beforeRetry));
      validation.release.complete();
      await recovering.timeout(limit);
      await delivered.future.timeout(limit);
      await retry.timeout(limit);
      expect(nextCalls, 1);
      expect(oldCalls, 0);
      expect(
        controller.homeSnapshots[FeatureId.spoc]!.details.single.title,
        '继任课堂',
      );
    } finally {
      if (!validation.release.isCompleted) validation.release.complete();
      oldRead.complete();
      await recovering.timeout(limit);
      await retry?.timeout(limit);
    }
  });

  test('重建等待工厂时重试首页来源不加入在途旧读取', () async {
    const limit = Duration(seconds: 5);
    final oldRead = Completer<void>();
    final oldEntered = Completer<void>();
    final factory = Completer<void>();
    final factoryEntered = Completer<void>();
    var oldCalls = 0;
    var nextCalls = 0;
    final previous = _PausedHomeBackend('旧课堂')
      ..nextSpoc = () async {
        oldCalls++;
        oldEntered.complete();
        await oldRead.future;
        return const FeatureResult.success(
          details: [FeatureDetail(title: '旧课堂')],
        );
      };
    final next = _PausedHomeBackend('继任课堂');
    next.nextSpoc = () async {
      nextCalls++;
      return const FeatureResult.success(
        details: [FeatureDetail(title: '继任课堂')],
      );
    };
    final controller = AppController(
      backend: previous,
      backendFactory: () async {
        factoryEntered.complete();
        await factory.future;
        return next;
      },
      localAccountStore: await support.savedAccounts(),
    );
    addTearDown(controller.dispose);
    await cachedHome(controller, previous);
    await controller.recoverSession(refreshHomeAfter: false);

    final previousRead = controller.retryFeature(FeatureId.spoc);
    Future<void>? recovering;
    Future<void>? retry;
    try {
      await oldEntered.future.timeout(limit);
      previous.dead = true;
      recovering = controller.recoverSession(refreshHomeAfter: false);
      await factoryEntered.future.timeout(limit);
      retry = controller.retryFeature(FeatureId.spoc);
      factory.complete();
      await recovering.timeout(limit);
      oldRead.complete();
      await previousRead.timeout(limit);
      await retry.timeout(limit);
      expect(oldCalls, 1);
      expect(nextCalls, 1);
      expect(
        controller.homeSnapshots[FeatureId.spoc]!.details.single.title,
        '继任课堂',
      );
    } finally {
      if (!factory.isCompleted) factory.complete();
      if (!oldRead.isCompleted) oldRead.complete();
      await recovering?.timeout(limit);
      await previousRead.timeout(limit);
      await retry?.timeout(limit);
    }
  });

  test('同账号刷新重建客户端时保留已展示待办，退出后立即清空', () async {
    final first = _TodoBackend()..dead = true;
    final next = _TodoBackend();
    final controller = AppController(
      backend: first,
      backendFactory: () => next,
      localAccountStore: await support.savedAccounts(),
    );
    controller.attachHomePresentation(visible: false);
    addTearDown(controller.dispose);
    await cachedHome(controller, first);
    expect(controller.homeState.todos.single.title, '缓存待办');
    final visible = <List<String>>[];
    controller.addListener(() {
      visible.add(controller.homeState.todos.map((t) => t.title).toList());
    });
    await controller.resumeSession();
    await next.cached.future;
    expect(visible, everyElement(['缓存待办']));
    await controller.logout();
    expect(controller.homeState.todos, isEmpty);
  });

  test('明确已释放句柄只重建一次，恢复期间缓存首页和时间不消失', () async {
    final first = Backend()..dead = true;
    final next = Backend();
    var created = 0;
    final controller = AppController(
      backend: first,
      backendFactory: () {
        created++;
        return next;
      },
      localAccountStore: await support.savedAccounts(),
    );
    addTearDown(controller.dispose);
    await cachedHome(controller, first);
    final phases = <AppPhase>[];
    final content = <String?>[];
    controller.addListener(() {
      phases.add(controller.phase);
      content.add(
        controller
            .homeSnapshots[FeatureId.schedule]!
            .details
            .firstOrNull
            ?.title,
      );
    });
    final one = controller.resumeSession();
    final two = controller.resumeSession();
    expect(identical(one, two), isTrue);
    await Future.wait([one, two]);
    await next.cached.future;
    expect(created, 1);
    expect(first.disposed, 1);
    expect(next.authCalls, 1);
    expect(next.opens, 1);
    expect(controller.sessionRecoveryStatus, SessionRecoveryStatus.ready);
    expect(phases, everyElement(AppPhase.home));
    expect(content, everyElement('合成缓存课程'));
    expect(
      controller.homeSnapshots[FeatureId.schedule]!.updatedAt,
      first.fetched,
    );
  });

  for (final code in [
    UbaaErrorCode.networkError,
    UbaaErrorCode.internalError,
  ]) {
    test('普通${code.name}不触发客户端重建', () async {
      final first = Backend()..authError = BackendException(code);
      var created = 0;
      final controller = AppController(
        backend: first,
        backendFactory: () {
          created++;
          return Backend();
        },
        localAccountStore: await support.savedAccounts(),
      );
      addTearDown(controller.dispose);
      await cachedHome(controller, first);
      await controller.resumeSession();
      expect(created, 0);
      expect(first.disposed, 0);
      expect(controller.error?.code, code);
      expect(controller.phase, AppPhase.home);
    });
  }

  test('继任句柄仍失效时原位报错，不循环重建', () async {
    final first = Backend()..dead = true;
    var created = 0;
    final controller = AppController(
      backend: first,
      backendFactory: () {
        created++;
        return Backend()..dead = true;
      },
      localAccountStore: await support.savedAccounts(),
    );
    addTearDown(controller.dispose);
    await cachedHome(controller, first);
    await controller.resumeSession();
    expect(created, 1);
    expect(controller.sessionRecoveryStatus, SessionRecoveryStatus.unavailable);
    expect(controller.phase, AppPhase.home);
    expect(
      controller.homeSnapshots[FeatureId.schedule]!.details.single.title,
      '合成缓存课程',
    );
  });

  test('写意图未结束时不检查或重建，取消后恢复一次且不提交', () async {
    final first = Backend();
    var created = 0;
    final controller = AppController(
      backend: first,
      backendFactory: () {
        created++;
        return Backend();
      },
      localAccountStore: await support.savedAccounts(),
    );
    addTearDown(controller.dispose);
    await cachedHome(controller, first);
    await controller.recoverSession(refreshHomeAfter: false);
    controller.writeCoordinator.setIntent(intent());
    first.dead = true;
    final recovery = controller.resumeSession();
    expect(created, 0);
    expect(controller.writeCoordinator.intent, isNotNull);
    await controller.writeCoordinator.cancelForUi();
    await recovery;
    expect(created, 1);
    expect(controller.writeCoordinator.intent, isNull);
  });

  test('旧 Bridge 后端释放挂起期间退出，登录页和旧后端均导出空报告', () async {
    final first = _DiagnosticsBackend()
      ..dead = true
      ..disposeGate = Completer<void>();
    final controller = AppController(
      backend: first,
      backendFactory: Backend.new,
      localAccountStore: await support.savedAccounts(),
    );
    addTearDown(controller.dispose);
    await cachedHome(controller, first);
    expect(
      await first.exportRawDiagnostics(),
      contains('synthetic-prior-response'),
    );

    final recovering = controller.resumeSession();
    await first.disposeStarted.future;
    final logout = controller.logout();
    try {
      expect(controller.phase, AppPhase.login);
      expect(
        (jsonDecode(await controller.exportFullDiagnostics())
            as Map)['raw_http']['records'],
        isEmpty,
      );
      expect(
        (jsonDecode(await first.exportRawDiagnostics()) as Map)['records'],
        isEmpty,
      );
    } finally {
      first.disposeGate!.complete();
      await recovering;
      await logout;
    }
  });

  for (final destroy in [false, true]) {
    test('旧实例释放挂起时${destroy ? "销毁" : "退出"}拒绝继任实例与迟到缓存', () async {
      final first = Backend()
        ..dead = true
        ..disposeGate = Completer<void>();
      final next = Backend();
      final controller = AppController(
        backend: first,
        backendFactory: () => next,
        localAccountStore: await support.savedAccounts(),
      );
      addTearDown(controller.dispose);
      await cachedHome(controller, first);
      final recovering = controller.resumeSession();
      await Future<void>.delayed(Duration.zero);
      try {
        expect(first.disposed, 1);
        if (destroy) {
          controller.dispose();
        } else {
          await controller.logout();
        }
      } finally {
        first.disposeGate!.complete();
        await recovering;
      }
      expect(next.disposed, 1);
      expect(next.authCalls, 0);
      expect(next.opens, 0);
      if (!destroy) {
        expect(controller.phase, AppPhase.login);
        expect(controller.homeSnapshots[FeatureId.schedule]!.details, isEmpty);
      }
    });
  }
}

class _TodoBackend extends Backend implements HomeTodoBackend {
  @override
  Future<HomeTodoProjection> projectHomeTodos(HomeTodoRequest request) async =>
      HomeTodoProjection([
        HomeTodo(
          id: 'exam:cached',
          feature: FeatureId.exam,
          title: '缓存待办',
          subtitle: '',
          statusLabel: '',
          timeLabel: '',
          sortTime: request.now,
        ),
      ]);
}

class _DiagnosticsBackend extends Backend
    implements RawDiagnosticsBackend, RawDiagnosticsLifecycle {
  late final _bridge = BridgeBackend(_RawClient(super.dispose));

  @override
  Future<String> exportRawDiagnostics() => _bridge.exportRawDiagnostics();

  @override
  void endLocalSession() => _bridge.endLocalSession();

  @override
  Future<void> dispose() => _bridge.dispose();
}

class _RawClient implements BridgeClient {
  _RawClient(this.close);

  final Future<void> Function() close;

  @override
  int contractVersion() => 54;

  @override
  Future<String> exportRawDiagnostics() async =>
      '{"records":[{"body":"synthetic-prior-response"}]}';

  @override
  Future<void> dispose() => close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PausedHomeBackend extends Backend implements ProgressiveReadBackend {
  _PausedHomeBackend(this.title, {this.pause, this.fails = false});
  final String title;
  final AsyncPause? pause;
  final bool fails;
  Future<FeatureResult> Function()? nextSpoc;

  @override
  Future<FeatureReadTask?> beginFeatureRead(
    FeatureId feature,
    FeatureQuery? query,
  ) async => null;

  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async {
    if (feature != FeatureId.spoc) return const FeatureResult.empty();
    if (nextSpoc case final read?) return read();
    await pause?.pause();
    if (fails) throw const BackendException(UbaaErrorCode.networkError);
    return FeatureResult.success(details: [FeatureDetail(title: title)]);
  }
}

class _PausingAccountIndex extends support.MemoryMaterials {
  final entered = Completer<void>();
  final release = Completer<void>();
  bool armed = false;

  @override
  Future<String?> read(String key) async {
    if (armed && key.endsWith('account-index.v1')) {
      armed = false;
      entered.complete();
      await release.future;
    }
    return super.read(key);
  }
}

class _PersistentHomeBackend extends _PausedHomeBackend
    implements RequiredSessionBackend {
  _PersistentHomeBackend(this.validation) : super('旧课堂');
  final _PausingAccountIndex validation;

  @override
  Future<void> dispose() async {
    await super.dispose();
    validation.armed = true;
  }

  @override
  Future<RecoveredRouteSession> recoverRequiredSession(
    FeatureId feature,
  ) async {
    if (dead) {
      throw const BackendException(
        UbaaErrorCode.internalError,
        clientDisposed: true,
      );
    }
    return const RecoveredRouteSession(
      route: ConnectionMode.direct,
      profile: UserSummary(username: 'fixture-user'),
    );
  }

  @override
  Future<RecoveredRouteSession> loginRequiredRoute(
    ConnectionMode route,
    LoginInput input,
  ) => throw StateError('测试仅复用合成会话');
}
