import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

final class _Client extends Fake implements BridgeClient {
  final calls = <(int, IhomeReaction, bool, ConnectionMode)>[];
  int agreeCalls = 0;
  ConnectionMode? responseRoute;
  BridgeError? failure;

  @override
  Future<BridgeReadMeta> ihomeAcceptAgreement() async {
    agreeCalls++;
    if (failure case final error?) throw error;
    final route = responseRoute ?? ConnectionMode.webVpn;
    return BridgeReadMeta(
      origin: BridgeReadOrigin.online,
      route: route,
      complete: true,
      failedSubscopes: const [],
      authRecovered: false,
      decision: BridgeRouteDecision(
        initialRoute: route,
        resolvedRoute: route,
        network: NetworkState.unknown,
        usedFallback: false,
        switchedFallback: false,
        authRecovered: false,
      ),
    );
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
        isFollowed: enabled,
        isSupported: enabled,
        replies: const [],
        evaluations: const [],
        history: const [],
      ),
      BridgeReadMeta(
        origin: BridgeReadOrigin.online,
        route: responseRoute ?? expectedRoute,
        complete: true,
        failedSubscopes: const [],
        authRecovered: false,
        decision: BridgeRouteDecision(
          initialRoute: expectedRoute,
          resolvedRoute: responseRoute ?? expectedRoute,
          network: NetworkState.unknown,
          usedFallback: false,
          switchedFallback: false,
          authRecovered: false,
        ),
      ),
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
}
