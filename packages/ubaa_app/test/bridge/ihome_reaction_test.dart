import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

final class _Client extends Fake implements BridgeClient {
  final calls = <(int, IhomeReaction, bool, ConnectionMode)>[];
  final createCalls = <(IhomeCreateAppealRequest, ConnectionMode)>[];
  final waitEvalCalls = <int>[];
  final evalCalls = <(IhomeSubmitEvaluationRequest, ConnectionMode)>[];
  int agreeCalls = 0;
  ConnectionMode? responseRoute;
  IhomePendingEvaluationDepartment? nextDepartment;
  BridgeError? failure;

  BridgeReadMeta _meta(ConnectionMode initial) {
    final route = responseRoute ?? initial;
    return BridgeReadMeta(
      origin: BridgeReadOrigin.online,
      route: route,
      complete: true,
      failedSubscopes: const [],
      authRecovered: false,
      decision: BridgeRouteDecision(
        initialRoute: initial,
        resolvedRoute: route,
        network: NetworkState.unknown,
        usedFallback: false,
        switchedFallback: false,
        authRecovered: false,
      ),
    );
  }

  @override
  Future<BridgeReadMeta> ihomeAcceptAgreement() async {
    agreeCalls++;
    if (failure case final error?) throw error;
    return _meta(ConnectionMode.webVpn);
  }

  @override
  Future<BridgeReadMeta> ihomeCreateAppeal({
    required IhomeCreateAppealRequest request,
    required ConnectionMode expectedRoute,
  }) async {
    createCalls.add((request, expectedRoute));
    if (failure case final error?) throw error;
    return _meta(expectedRoute);
  }

  @override
  Future<(IhomePendingEvaluationDepartment?, BridgeReadMeta)>
  ihomeWaitEvaluationDepartment({required int appealId}) async {
    waitEvalCalls.add(appealId);
    if (failure case final error?) throw error;
    return (nextDepartment, _meta(ConnectionMode.webVpn));
  }

  @override
  Future<(IhomePendingEvaluationDepartment?, BridgeReadMeta)>
  ihomeSubmitEvaluation({
    required IhomeSubmitEvaluationRequest request,
    required ConnectionMode expectedRoute,
  }) async {
    evalCalls.add((request, expectedRoute));
    if (failure case final error?) throw error;
    return (nextDepartment, _meta(expectedRoute));
  }

  @override
  Future<(IhomeAppeal, BridgeReadMeta)> ihomeSetReaction({
    required int id,
    required IhomeReaction reaction,
    required bool enabled,
    required ConnectionMode expectedRoute,
  }) async {
    calls.add((id, reaction, enabled, expectedRoute));
    if (failure case final error?) throw error;
    return (
      IhomeAppeal(
        id: id,
        content: '合成诉求',
        status: '',
        category: '',
        publishedAt: '',
        departments: const [],
        isMine: false,
        canEvaluate: false,
        isFollowed: enabled,
        isSupported: enabled,
        replies: const [],
        evaluations: const [],
        history: const [],
      ),
      _meta(expectedRoute),
    );
  }
}

void main() {
  for (final mode in ConnectionMode.values) {
    test('iHome 写入传递原读取路线 $mode', () async {
      final native = _Client();
      final client = LiveBridgeSessionClient(native, configDir: 'fixture');
      final result = await client.ihome.setReaction(
        42,
        IhomeReaction.follow,
        true,
        mode,
      );
      expect(result.resolvedRoute, mode);
      expect(native.calls, [(42, IhomeReaction.follow, true, mode)]);
    });
  }
  test('iHome 跨路线回执不能交付为成功，不会重发', () async {
    final native = _Client()..responseRoute = ConnectionMode.webVpn;
    final client = LiveBridgeSessionClient(native, configDir: 'fixture');
    await expectLater(
      client.ihome.setReaction(
        42,
        IhomeReaction.follow,
        true,
        ConnectionMode.direct,
      ),
      throwsA(
        isA<UiError>()
            .having((error) => error.code, '错误', UbaaErrorCode.outcomeUnknown)
            .having((e) => e.action, '操作', UiErrorAction.verify)
            .having((e) => e.resolvedRoute, '实际路线', ConnectionMode.webVpn),
      ),
    );
    expect(native.calls, hasLength(1));
  });
  test('iHome 发送前路线变化保留输入错误和实际路线', () async {
    final native = _Client()
      ..failure = const BridgeError(
        code: BridgeErrorCode.invalidInput,
        kind: ErrorKind.input,
        retryable: false,
        message: '原路线已变化',
        resolvedRoute: ConnectionMode.direct,
      );
    final client = LiveBridgeSessionClient(native, configDir: 'fixture');
    await expectLater(
      client.ihome.setReaction(
        42,
        IhomeReaction.follow,
        true,
        ConnectionMode.webVpn,
      ),
      throwsA(
        isA<UiError>()
            .having((e) => e.code, '错误', UbaaErrorCode.invalidInput)
            .having((e) => e.resolvedRoute, '实际路线', ConnectionMode.direct),
      ),
    );
    expect(native.calls, hasLength(1));
  });

  test('iHome 同意用户须知经 Bridge 单次提交并保留解析路线', () async {
    final native = _Client()..responseRoute = ConnectionMode.webVpn;
    final client = LiveBridgeSessionClient(native, configDir: 'fixture');
    final result = await client.ihome.acceptAgreement();
    expect(native.agreeCalls, 1);
    expect(result.resolvedRoute, ConnectionMode.webVpn);
  });

  const createRequest = IhomeCreateAppealRequest(
    categoryId: 7,
    content: '合成诉求内容',
    publicVisible: true,
    anonymous: false,
  );
  const evalRequest = IhomeSubmitEvaluationRequest(
    appealId: 42,
    departmentCode: 'dept_a',
    speed: 5,
    satisfaction: 4,
    degree: 5,
    content: '满意',
  );

  for (final mode in ConnectionMode.values) {
    test('iHome 提诉求传递原配置路线 $mode', () async {
      final native = _Client();
      final client = LiveBridgeSessionClient(native, configDir: 'fixture');
      final result = await client.ihome.createAppeal(createRequest, mode);
      expect(result.resolvedRoute, mode);
      expect(native.createCalls, [(createRequest, mode)]);
    });

    test('iHome 提交评价传递原读取路线 $mode 并返回下一部门', () async {
      const nextDept = IhomePendingEvaluationDepartment(
        code: 'dept_b',
        name: '后勤处',
      );
      final native = _Client()..nextDepartment = nextDept;
      final client = LiveBridgeSessionClient(native, configDir: 'fixture');
      final result = await client.ihome.submitEvaluation(evalRequest, mode);
      expect(result.resolvedRoute, mode);
      expect(result.data, nextDept);
      expect(native.evalCalls, [(evalRequest, mode)]);
    });
  }

  test('iHome 提诉求跨路线回执记为未知且不重发', () async {
    final native = _Client()..responseRoute = ConnectionMode.webVpn;
    final client = LiveBridgeSessionClient(native, configDir: 'fixture');
    await expectLater(
      client.ihome.createAppeal(createRequest, ConnectionMode.direct),
      throwsA(
        isA<UiError>()
            .having((e) => e.code, '错误', UbaaErrorCode.outcomeUnknown)
            .having((e) => e.action, '操作', UiErrorAction.verify)
            .having((e) => e.resolvedRoute, '实际路线', ConnectionMode.webVpn),
      ),
    );
    expect(native.createCalls, hasLength(1));
  });

  test('iHome 提交评价跨路线回执记为未知且不重发', () async {
    final native = _Client()..responseRoute = ConnectionMode.direct;
    final client = LiveBridgeSessionClient(native, configDir: 'fixture');
    await expectLater(
      client.ihome.submitEvaluation(evalRequest, ConnectionMode.webVpn),
      throwsA(
        isA<UiError>()
            .having((e) => e.code, '错误', UbaaErrorCode.outcomeUnknown)
            .having((e) => e.action, '操作', UiErrorAction.verify)
            .having((e) => e.resolvedRoute, '实际路线', ConnectionMode.direct),
      ),
    );
    expect(native.evalCalls, hasLength(1));
  });

  test('iHome 读取待评价部门保留路线与空结果', () async {
    final native = _Client()..responseRoute = ConnectionMode.direct;
    final client = LiveBridgeSessionClient(native, configDir: 'fixture');
    final result = await client.ihome.waitEvaluationDepartment(42);
    expect(native.waitEvalCalls, [42]);
    expect(result.data, isNull);
    expect(result.resolvedRoute, ConnectionMode.direct);
  });
}
