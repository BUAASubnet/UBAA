import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PanicException;
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/live_bridge_mappers.dart';
import 'package:ubaa_app/src/bridge/live_bridge_writes.dart';
import 'package:ubaa_app/src/bridge/support/mapping.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

final class _Preparation extends Fake implements BridgeSigninScanPreparation {}

final class _Client extends Fake implements BridgeClient {
  @override
  Future<(SigninActionResult, ConnectionMode)> commitSigninScan({
    required BridgeSigninScanPreparation preparation,
    required String qrContent,
  }) async => const (
    SigninActionResult(code: 0, success: false, message: '上课未完成'),
    ConnectionMode.webVpn,
  );
}

void main() {
  test('桥接层异常不可重试，界面不泄露异常正文', () {
    const text = 'bridge operation failed internally';
    final panic = PanicException(text);
    try {
      throwMappedBridgeError(panic, StackTrace.current);
    } on BackendException catch (error) {
      expect(error.code, UbaaErrorCode.internalError);
      expect(error.kind, UbaaErrorKind.internal);
      expect(error.retryable, isFalse);
      for (final cause in [panic, error]) {
        final issue = UbaaErrorMapper.fromObject(cause);
        expect(issue.code, UbaaErrorCode.internalError);
        expect(issue.message, isNot(contains(text)));
      }
    }
  });

  test('扫码明确拒绝保留实际连接，云打印逐项错误使用安全模板', () async {
    final result = await LiveSigninScanHandle(
      _Client(),
      _Preparation(),
    ).commit('fixture');
    expect(result.resolvedRoute, ConnectionMode.webVpn);
    expect(result.success, isFalse);
    const unknown = BridgeError(
      code: BridgeErrorCode.outcomeUnknown,
      kind: BridgeErrorKind.upstream,
      retryable: true,
      message: 'PRIVATE',
      resolvedRoute: ConnectionMode.direct,
    );
    for (final issue in [
      mapCloudPrintErrors([unknown]).single!,
      UbaaErrorMapper.fromException(bridgeMapError(unknown)),
    ]) {
      expect(issue.code, UbaaErrorCode.outcomeUnknown);
      expect(issue.retryable, isFalse);
      expect(issue.action, UiErrorAction.verify);
      expect(issue.message, contains('勿重复提交'));
      expect(issue.message, isNot(contains('PRIVATE')));
      expect(issue.resolvedRoute, ConnectionMode.direct);
    }
  });
}
