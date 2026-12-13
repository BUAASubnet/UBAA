import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

final class _Client extends Fake implements BridgeClient {
  final calls = <(int, BridgeIhomeReaction, bool, BridgeConnectionMode)>[];
  BridgeConnectionMode? responseRoute;
  BridgeError? failure;

  @override
  Future<BridgeIhomeReactionResult> ihomeSetReaction({
    required int id,
    required BridgeIhomeReaction reaction,
    required bool enabled,
    required BridgeConnectionMode expectedRoute,
  }) async {
    calls.add((id, reaction, enabled, expectedRoute));
    if (failure case final error?) throw error;
    return BridgeIhomeReactionResult(
      data: BridgeIhomeAppeal(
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
      route: BridgeRouteDecision(
        initialRoute: expectedRoute,
        resolvedRoute: responseRoute ?? expectedRoute,
        network: BridgeNetworkState.unknown,
        usedFallback: false,
      ),
    );
  }
}

void main() {
  for (final (mode, route) in [
    (ConnectionMode.direct, BridgeConnectionMode.direct),
    (ConnectionMode.webvpn, BridgeConnectionMode.webVpn),
  ]) {
    test('iHome 两个写入口均传递原读取路线 $mode', () async {
      final native = _Client();
      final client = LiveBridgeSessionClient(native, configDir: 'fixture');
      final result = await client.ihome.setReaction(
        42,
        IhomeReaction.follow,
        true,
        mode,
      );
      expect(result.route, mode);
      await client.ihomeSetReaction(
        id: 42,
        reaction: IhomeReaction.support,
        enabled: false,
        expectedRoute: mode,
      );
      expect(native.calls, [
        (42, BridgeIhomeReaction.follow, true, route),
        (42, BridgeIhomeReaction.support, false, route),
      ]);
    });
  }
  test('iHome 跨路线回执不能交付为成功，两个入口都不会重发', () async {
    final native = _Client()..responseRoute = BridgeConnectionMode.webVpn;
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
            .having((e) => e.action, '操作', UiErrorAction.verify)
            .having((e) => e.resolvedRoute, '实际路线', ConnectionMode.webvpn),
      ),
    );
    await expectLater(
      client.ihomeSetReaction(
        id: 42,
        reaction: IhomeReaction.support,
        enabled: false,
        expectedRoute: ConnectionMode.direct,
      ),
      throwsA(
        isA<BackendException>().having(
          (e) => e.code,
          '错误',
          UbaaErrorCode.outcomeUnknown,
        ),
      ),
    );
    expect(native.calls, hasLength(2));
  });
  test('iHome 发送前路线变化保留输入错误和实际路线', () async {
    final native = _Client()
      ..failure = const BridgeError(
        code: BridgeErrorCode.invalidInput,
        kind: BridgeErrorKind.input,
        retryable: false,
        message: '原路线已变化',
        resolvedRoute: BridgeConnectionMode.direct,
      );
    final client = LiveBridgeSessionClient(native, configDir: 'fixture');
    await expectLater(
      client.ihome.setReaction(
        42,
        IhomeReaction.follow,
        true,
        ConnectionMode.webvpn,
      ),
      throwsA(
        isA<UiError>()
            .having((e) => e.code, '错误', UbaaErrorCode.invalidInput)
            .having((e) => e.resolvedRoute, '实际路线', ConnectionMode.direct),
      ),
    );
    expect(native.calls, hasLength(1));
  });
}
