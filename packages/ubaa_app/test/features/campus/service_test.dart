import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/src/controller/features/campus/service.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart' show LocalAccount;

import '../../support/bridge/fixtures.dart' show currentBridgeContractVersion;

void main() {
  test('v96 投影 Core 账号范围，偏好写回 Core 并映射错误', () async {
    final client = _ScopeClient();
    final AccountScopeBackend backend = BridgeBackend(client);
    expect(
      await backend.accountScope(),
      const AccountScope(
        academic: StudentKind.graduate,
        detectedCampus: CampusArea.hangzhou,
      ),
    );
    expect(
      (await backend.setCampusPreference(
        CampusPreference.beijing,
      )).effectiveCampus,
      CampusArea.beijing,
    );
    expect(client.preference, BridgeCampusPreference.beijing);
    client.fail = true;
    await expectLater(
      backend.accountScope(),
      throwsA(
        isA<BackendException>().having(
          (e) => e.code,
          '错误码',
          UbaaErrorCode.operationConflict,
        ),
      ),
    );
  });

  for (final department in ['中法航空学院', '中法未来学院', '杭州国际校园', '中法工程师学院']) {
    test('旧版桥接按明确院系关键字更新校区画像：$department', () async {
      final client = _Client()
        ..gate = Completer<BridgePortalProfileResult>()
        ..gate!.complete(
          BridgePortalProfileResult(
            data: BridgePortalProfile(
              identity: '硕士研究生',
              department: department,
              fetchedAt: 100,
            ),
            route: _route,
          ),
        );
      final backend = BridgeBackend(client);
      await backend.setCampusPreference(CampusPreference.beijing);
      await backend.campusAccount.identity();
      final scope = await backend.accountScope();
      expect(scope.academic, StudentKind.graduate);
      expect(
        scope.detectedCampus,
        department == '中法工程师学院' ? CampusArea.beijing : CampusArea.hangzhou,
      );
      expect(scope.campusPreference, CampusPreference.beijing);
    });
  }

  test('缓存门户资料补齐未知范围，Core 已确认的值优先', () async {
    final client = _ScopeClient()
      ..campus = null
      ..academic = null;
    final backend = BridgeBackend(client);
    backend.courseHubContext.cache
      ..account = const LocalAccount(id: 'fixture-id', username: 'fixture-user')
      ..handle = _CampusCache();
    await backend.setCampusPreference(CampusPreference.beijing);

    expect((await backend.campusAccount.cached()).identity, isNotNull);
    final scope = await backend.accountScope();
    expect(scope.academic, StudentKind.graduate);
    expect(scope.detectedCampus, CampusArea.hangzhou);
    expect(scope.campusPreference, CampusPreference.beijing);

    client.campus = BridgeCampusArea.beijing;
    client.academic = BridgeStudentKind.undergraduate;
    final authoritative = await backend.accountScope();
    expect(authoritative.detectedCampus, CampusArea.beijing);
    expect(authoritative.academic, StudentKind.undergraduate);
  });

  test('门户不识别的身份文案不会撤销已确认的身份', () async {
    final client = _Client();
    final observed = <bool?>[];
    final backend = BridgeBackend(client)..onAcademicIdentity = observed.add;
    await backend.campusAccount.identity();
    client.gate = Completer<BridgePortalProfileResult>()
      ..complete(
        const BridgePortalProfileResult(
          data: BridgePortalProfile(
            identity: '其他',
            department: '合成学院',
            fetchedAt: 100,
          ),
          route: _route,
        ),
      );
    await backend.campusAccount.identity();
    expect(observed, [false]);
  });
  test('无缓存时调用三个只读接口，保留金额、单位、零值与缺失项', () async {
    final client = _Client();
    final service = BridgeBackend(client).campusAccount;
    expect((await service.cached()).isEmpty, isTrue);
    expect((await service.identity()).department, '合成学院');
    final metrics = await service.metrics();
    expect(
      (metrics.cardBalance as CampusMetricValue<CampusAmount>).value.value,
      '10.659999999999998',
    );
    expect((metrics.unreadMail as CampusMetricValue<int>).value, 0);
    expect(metrics.borrowedBooks, isNull);
    expect(metrics.networkBalance, isA<CampusMetricFailure<CampusAmount>>());
    final failure = metrics.networkBalance as CampusMetricFailure<CampusAmount>;
    expect(failure.error?.code, UbaaErrorCode.networkError);
    expect(failure.error?.resolvedRoute, ConnectionMode.direct);
    final network = await service.networkUsage();
    expect(network.remainingExcludesPackages, isTrue);
    expect(
      network.fetchedAt,
      DateTime.fromMillisecondsSinceEpoch(100000, isUtc: true),
    );
    expect(client.calls, ['profile', 'metrics', 'network']);
  });
  test('代次失效拒绝迟到结果与后续请求', () async {
    final client = _Client()..gate = Completer<BridgePortalProfileResult>();
    var current = true;
    final service = GuardedCampusAccountService(
      BridgeBackend(client).campusAccount,
      () => current,
    );
    final pending = service.identity();
    await Future<void>.delayed(Duration.zero);
    current = false;
    final expectation = expectLater(
      pending,
      throwsA(
        isA<UiError>().having(
          (e) => e.code,
          '错误码',
          UbaaErrorCode.operationConflict,
        ),
      ),
    );
    client.gate!.complete(_profile);
    await expectation;
    await expectLater(service.networkUsage(), throwsA(isA<UiError>()));
    expect((await service.cached()).isEmpty, isTrue);
    expect(client.calls, ['profile']);
  });
}

const _route = BridgeRouteDecision(
  policy: BridgeRoutePolicy.direct,
  resolvedRoute: BridgeConnectionMode.direct,
  network: BridgeNetworkState.campus,
  initialRoute: BridgeConnectionMode.direct,
  usedFallback: false,
);
const _profile = BridgePortalProfileResult(
  data: BridgePortalProfile(
    identity: '本科生',
    department: '合成学院',
    fetchedAt: 100,
  ),
  route: _route,
);

class _Client implements BridgeClient {
  final calls = <String>[];
  Completer<BridgePortalProfileResult>? gate;
  @override
  int contractVersion() => 54;
  @override
  Future<BridgePortalProfileResult> portalProfile() {
    calls.add('profile');
    return gate?.future ?? Future.value(_profile);
  }

  @override
  Future<BridgeCampusMetricsResult> campusMetrics() async {
    calls.add('metrics');
    return const BridgeCampusMetricsResult(
      route: _route,
      data: BridgeCampusMetrics(
        cardBalance: BridgeCampusAmountMetric(
          value: BridgeCampusAmount(value: '10.659999999999998', unit: '元'),
          fetchedAt: 100,
        ),
        networkBalance: BridgeCampusAmountMetric(
          failure: BridgeCampusMetricFailure(
            code: BridgeErrorCode.networkError,
            message: '不展示上游原文',
          ),
          fetchedAt: 100,
        ),
        unreadMail: BridgeCampusCountMetric(value: 0, fetchedAt: 100),
        borrowedBooks: BridgeCampusCountMetric(fetchedAt: 0),
        cloudStorageRemaining: BridgeCampusAmountMetric(fetchedAt: 0),
      ),
    );
  }

  @override
  Future<BridgeNetworkUsageResult> networkUsage() async {
    calls.add('network');
    return const BridgeNetworkUsageResult(
      route: _route,
      data: BridgeNetworkUsage(
        products: [],
        remainingExcludesPackages: true,
        fetchedAt: 100,
      ),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ScopeClient extends _Client {
  BridgeCampusPreference preference = BridgeCampusPreference.auto;
  bool fail = false;
  BridgeCampusArea? campus = BridgeCampusArea.hangzhou;
  BridgeStudentKind? academic = BridgeStudentKind.graduate;

  @override
  int contractVersion() => currentBridgeContractVersion;

  @override
  Future<BridgeAccountScope> accountScope() async {
    if (fail) {
      throw const BridgeError(
        code: BridgeErrorCode.operationConflict,
        kind: BridgeErrorKind.internal,
        message: '合成错误',
        retryable: false,
      );
    }
    return BridgeAccountScope(
      academic: academic,
      detectedCampus: campus,
      campusPreference: preference,
      effectiveCampus: switch (preference) {
        BridgeCampusPreference.beijing => BridgeCampusArea.beijing,
        BridgeCampusPreference.hangzhou => BridgeCampusArea.hangzhou,
        BridgeCampusPreference.auto => campus ?? BridgeCampusArea.beijing,
      },
    );
  }

  @override
  Future<BridgeAccountScope> setCampusPreference({
    required BridgeCampusPreference preference,
  }) {
    this.preference = preference;
    return accountScope();
  }
}

class _CampusCache implements BridgeOfflineCache {
  @override
  Future<BridgeCachedCampusSection?> readCampus({
    required BridgeConnectionMode route,
    required BridgeCampusCacheQuery query,
  }) async => query == BridgeCampusCacheQuery.profile
      ? BridgeCachedCampusSection(
          data: const BridgeCampusSection(
            profile: BridgePortalProfile(
              identity: '研究生',
              department: '中法航空学院',
              fetchedAt: 100,
            ),
          ),
          sourceRoute: route,
          fetchedAt: 100,
        )
      : null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
