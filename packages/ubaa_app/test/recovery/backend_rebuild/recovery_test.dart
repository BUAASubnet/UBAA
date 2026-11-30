import 'dart:async';
import 'dart:convert';
import 'package:ubaa_app/src/contracts/lifecycle.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/async_pause.dart';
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
      final home = controller.homeSnapshots[FeatureId.spoc];
      final feature = controller.snapshots[FeatureId.spoc];
      final diagnostics = controller.diagnostics.records.toList();
      reading.release();
      await pending;
      expect(controller.homeSnapshots[FeatureId.spoc], same(home));
      expect(controller.snapshots[FeatureId.spoc], same(feature));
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
    expect(first.exportRawDiagnostics(), contains('synthetic-prior-response'));

    final recovering = controller.resumeSession();
    await first.disposeStarted.future;
    final logout = controller.logout();
    try {
      expect(controller.phase, AppPhase.login);
      expect(
        (jsonDecode(controller.exportFullDiagnostics())
            as Map)['raw_http']['records'],
        isEmpty,
      );
      expect(
        (jsonDecode(first.exportRawDiagnostics()) as Map)['records'],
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
  String exportRawDiagnostics() => _bridge.exportRawDiagnostics();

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
  String exportRawDiagnostics() =>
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

  @override
  Future<FeatureReadTask?> beginFeatureRead(
    FeatureId feature,
    FeatureQuery? query,
  ) async => null;

  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async {
    if (feature != FeatureId.spoc) return const FeatureResult.empty();
    await pause?.pause();
    if (fails) throw const BackendException(UbaaErrorCode.networkError);
    return FeatureResult.success(details: [FeatureDetail(title: title)]);
  }
}
