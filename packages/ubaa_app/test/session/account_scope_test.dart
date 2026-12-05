import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/contracts/query.dart';
import 'package:ubaa_app/ubaa_app.dart' hide FeatureQueryBackend;
import 'package:ubaa_domain/ubaa_domain.dart';

import 'completion_boundary_test.dart' show ProbeBackend;

void main() {
  test('登录同步学段校区，实际切区时重置研讨室快照', () async {
    final backend = _Backend();
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);

    await _login(controller, 'synthetic-a');
    expect(controller.accountScope, _beijing);
    await controller.refreshHome(only: [FeatureId.cgyy]);
    expect(
      controller.snapshots[FeatureId.cgyy]?.status,
      FeatureLoadStatus.empty,
    );
    final epoch = controller.readCacheEpoch;
    await controller.setCampusPreference(CampusPreference.beijing);
    expect(controller.readCacheEpoch, epoch);
    await controller.setCampusPreference(CampusPreference.hangzhou);
    expect(controller.accountScope.effectiveCampus, CampusArea.hangzhou);
    expect(
      controller.snapshots[FeatureId.cgyy]?.status,
      FeatureLoadStatus.idle,
    );
    expect(
      controller.snapshots[FeatureId.hangzhouCgyy]?.status,
      FeatureLoadStatus.idle,
    );
    expect(controller.readCacheEpoch, greaterThan(epoch));
  });

  test('登出丢弃旧画像，原位换号读取接任账号的范围', () async {
    final backend = _Backend();
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);

    await _login(controller, 'synthetic-a');
    await controller.setCampusPreference(CampusPreference.beijing);
    backend.profile = const UserSummary(username: 'synthetic-b');
    backend.nextScope = const AccountScope(
      academic: StudentKind.graduate,
      detectedCampus: CampusArea.hangzhou,
    );
    await _login(controller, 'synthetic-b', preserveHome: true);
    expect(controller.accountScope, backend.nextScope);
    await controller.logout();
    expect(controller.accountScope, AccountScope.initial);
  });

  test('迟到的账号范围读取不能覆盖用户新选择', () async {
    final backend = _Backend();
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    await _login(controller, 'synthetic-a');
    final gate = backend.pendingRead = Completer<AccountScope>();

    final read = controller.syncAccountScope();
    await controller.setCampusPreference(CampusPreference.hangzhou);
    gate.complete(_beijing);
    await read;

    expect(controller.accountScope.campusPreference, CampusPreference.hangzhou);
  });

  test('显式重建同步接任后端的账号范围', () async {
    final backend = _Backend();
    final replacement = _Backend()
      ..signedIn = true
      ..scope = const AccountScope(detectedCampus: CampusArea.hangzhou);
    final controller = AppController(
      backend: backend,
      backendFactory: () => replacement,
    );
    addTearDown(controller.dispose);

    await _login(controller, 'synthetic-a');
    await controller.setCampusPreference(CampusPreference.beijing);
    expect(await controller.rebuildBackend(), isTrue);
    expect(controller.accountScope, replacement.scope);
  });

  test('研究生登录与刷新首页不请求博雅和阳光打卡，识别为研究生后重置既有快照', () async {
    final backend = _GraduateQueryBackend()
      ..scope = const AccountScope(
        academic: StudentKind.graduate,
        detectedCampus: CampusArea.beijing,
      );
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    controller.attachHomePresentation();

    await _login(controller, 'synthetic-g');
    backend.requestedFeatures.clear();
    backend.requestedQueries.clear();
    await controller.refreshHomePage();

    expect(backend.requestedFeatures, isNot(contains(FeatureId.ygdk)));
    expect(
      backend.requestedQueries.where((entry) => entry.$1 == FeatureId.bykc),
      isEmpty,
    );
    expect(controller.homeState.sources.containsKey(FeatureId.bykc), isFalse);
    expect(controller.homeState.sources.containsKey(FeatureId.ygdk), isFalse);

    backend.scope = AccountScope.initial;
    await _login(controller, 'synthetic-u');
    await controller.refreshHome(only: [FeatureId.bykc, FeatureId.ygdk]);
    expect(
      controller.snapshots[FeatureId.bykc]?.status,
      FeatureLoadStatus.empty,
    );
    expect(
      controller.snapshots[FeatureId.ygdk]?.status,
      FeatureLoadStatus.empty,
    );

    backend.scope = const AccountScope(
      academic: StudentKind.graduate,
      detectedCampus: CampusArea.beijing,
    );
    await controller.syncAccountScope();
    expect(
      controller.snapshots[FeatureId.bykc]?.status,
      FeatureLoadStatus.idle,
    );
    expect(
      controller.snapshots[FeatureId.ygdk]?.status,
      FeatureLoadStatus.idle,
    );
  });
}

Future<void> _login(
  AppController controller,
  String username, {
  bool preserveHome = false,
}) async {
  await controller.initialize();
  controller.setUsername(username);
  controller.setPassword('synthetic-password');
  await controller.submitLogin(preserveHome: preserveHome);
  expect(controller.phase, AppPhase.home);
}

const _beijing = AccountScope(
  academic: StudentKind.undergraduate,
  detectedCampus: CampusArea.beijing,
);

class _Backend extends ProbeBackend implements AccountScopeBackend {
  bool signedIn = false;
  AccountScope scope = _beijing;
  AccountScope? nextScope;
  Completer<AccountScope>? pendingRead;

  @override
  Future<AuthStatus> authStatus() async =>
      signedIn ? AuthStatus.signedIn : AuthStatus.signedOut;

  @override
  Future<void> login(LoginInput input) async {
    if (nextScope case final value?) scope = value;
  }

  @override
  Future<AccountScope> accountScope() async => pendingRead?.future ?? scope;

  @override
  Future<AccountScope> setCampusPreference(CampusPreference preference) async =>
      scope = scope.copyWith(campusPreference: preference);
}

class _GraduateQueryBackend extends _Backend implements FeatureQueryBackend {
  final requestedFeatures = <FeatureId>[];
  final requestedQueries = <(FeatureId, FeatureQuery)>[];

  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async {
    requestedFeatures.add(feature);
    return const FeatureResult.empty();
  }

  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) async {
    requestedQueries.add((feature, query));
    return const FeatureResult.empty();
  }
}
