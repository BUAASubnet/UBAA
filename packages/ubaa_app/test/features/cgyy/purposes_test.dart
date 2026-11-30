import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/recovery.dart' as support;
import '../../support/controller/fakes.dart' show FixtureQueryBackend;

void _registerCgyyPurposeTests() {
  test('研讨室用途独立读取合并并发且不覆盖原时段快照', () async {
    final gate = Completer<FeatureResult>();
    final backend = _PurposeBackend((_) => gate.future);
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.refreshHome(only: [FeatureId.cgyy]);
    final before = controller.snapshots[FeatureId.cgyy];
    final api = controller;
    final Future<FeatureResult> first = api.loadCgyyPurposes();
    final Future<FeatureResult> second = api.loadCgyyPurposes();
    expect(backend.calls, 1);
    gate.complete(_purposeResult());
    expect(await first, same(await second));
    expect((await api.loadCgyyPurposes()).resolvedRoute, ConnectionMode.webvpn);
    expect(backend.calls, 1);
    expect(controller.snapshots[FeatureId.cgyy], same(before));
  });
  test('研讨室用途失败不缓存且保留原key及回退来源', () async {
    var calls = 0;
    final controller = AppController(
      backend: _PurposeBackend((_) {
        if (++calls == 1)
          throw const BackendException(UbaaErrorCode.networkError);
        return Future.value(_purposeResult());
      }),
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    final api = controller;
    expect(
      (await api.loadCgyyPurposes()).error?.code,
      UbaaErrorCode.networkError,
    );
    final FeatureResult result = await api.loadCgyyPurposes();
    final p = result.details.single.presentation! as CgyyPurposePresentation;
    expect(p.key, 37);
    expect(p.isStaticFallback, isTrue);
    expect(() => result.details.clear(), throwsUnsupportedError);
    expect(calls, 2);
  });
  for (final route in [false, true]) {
    test('研讨室用途在${route ? '换路线' : '注销'}后拒绝迟到结果', () async {
      final gate = Completer<FeatureResult>();
      final controller = AppController(
        backend: _PurposeBackend((_) => gate.future),
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      final api = controller;
      final Future<FeatureResult> pending = api.loadCgyyPurposes();
      if (route) {
        await controller.setRoutePolicy(RoutePolicy.direct);
      } else {
        await controller.logout();
      }
      gate.complete(_purposeResult());
      expect((await pending).error?.code, UbaaErrorCode.operationConflict);
    });
  }
  test('研讨室用途在换账号后拒绝迟到结果并允许新账号重新读取', () async {
    final gate = Completer<FeatureResult>();
    final backend = _PurposeBackend((call) async {
      if (call == 1) return gate.future;
      return _freshPurposeResult;
    });
    final controller = await _signedInController(backend);
    final oldAccountId = controller.cacheAccountId;
    final pending = controller.loadCgyyPurposes();
    expect(backend.calls, 1);
    controller.setUsername('second-fixture');
    controller.setPassword('synthetic-password');
    await controller.submitLogin(preserveHome: true);
    expect(controller.user?.username, 'second-fixture');
    expect(controller.cacheAccountId, allOf(isNotNull, isNot(oldAccountId)));
    final fresh = await controller.loadCgyyPurposes();
    expect(fresh.details.single.title, '新用途');
    gate.complete(_purposeResult());
    expect((await pending).error?.code, UbaaErrorCode.operationConflict);
    expect(await controller.loadCgyyPurposes(), same(fresh));
    expect(backend.calls, 2);
  });
  test('研讨室用途在清缓存后拒绝迟到结果并允许重新读取', () async {
    final gate = Completer<FeatureResult>();
    final backend = _PurposeBackend((call) async {
      if (call == 1) return gate.future;
      return _freshPurposeResult;
    });
    final controller = await _signedInController(backend);
    final pending = controller.loadCgyyPurposes();
    expect(backend.calls, 1);
    await controller.clearBusinessCache(accountId: controller.cacheAccountId!);
    final clearedSlot = controller.internalReadCaches.purposes;
    gate.complete(_purposeResult());
    expect((await pending).error?.code, UbaaErrorCode.operationConflict);
    expect(clearedSlot, isNull);
    expect(controller.internalReadCaches.purposes, isNull);
    final fresh = await controller.loadCgyyPurposes();
    expect(fresh.details.single.title, '新用途');
    expect(await controller.loadCgyyPurposes(), same(fresh));
    expect(backend.calls, 2);
  });
}

Future<AppController> _signedInController(_PurposeBackend backend) async {
  final controller = AppController(
    backend: backend,
    localAccountStore: await support.savedAccounts(),
  );
  addTearDown(controller.dispose);
  await controller.initialize();
  controller.setUsername('fixture-user');
  controller.setPassword('synthetic-password');
  await controller.submitLogin();
  expect(controller.user?.username, 'fixture-user');
  expect(controller.cacheAccountId, isNotNull);
  return controller;
}

const _freshPurposeResult = FeatureResult.success(
  details: [
    FeatureDetail(
      title: '新用途',
      presentation: CgyyPurposePresentation(
        key: 42,
        name: '新用途',
        isStaticFallback: false,
      ),
    ),
  ],
);

FeatureResult _purposeResult() => const FeatureResult.success(
  resolvedRoute: ConnectionMode.webvpn,
  details: [
    FeatureDetail(
      title: '错误展示编号999',
      presentation: CgyyPurposePresentation(
        key: 37,
        name: '合成研讨',
        isStaticFallback: true,
      ),
    ),
  ],
);

class _PurposeBackend extends FixtureQueryBackend
    implements CacheManagementBackend {
  _PurposeBackend(this.load)
    : super(onQuery: (_, _) => const FeatureResult.empty());
  final Future<FeatureResult> Function(int call) load;
  int calls = 0;
  String username = 'synthetic';
  @override
  Future<AuthStatus> authStatus() async => AuthStatus.signedIn;
  @override
  Future<UserSummary?> userInfo() async => UserSummary(username: username);
  @override
  Future<void> login(LoginInput input) async {
    username = input.username;
  }

  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) {
    expect(feature, FeatureId.cgyy);
    expect(query.view, FeatureQueryView.cgyyPurposeTypes);
    return load(++calls);
  }

  @override
  Future<CacheUsageSummary> cacheUsage({required String accountId}) async =>
      CacheUsageSummary(
        accountId: accountId,
        entryCount: 0,
        contentBytes: 0,
        databaseBytes: 0,
        reusableBytes: 0,
        softLimitBytes: 1,
        hardLimitBytes: 1,
      );

  @override
  Future<CacheClearOutcome> clearBusinessCache({
    required String accountId,
  }) async => const CacheClearOutcome(compacted: true);
}

void main() {
  _registerCgyyPurposeTests();
}
