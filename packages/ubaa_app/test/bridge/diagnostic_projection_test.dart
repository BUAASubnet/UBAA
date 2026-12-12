import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/live_bridge_writes.dart';
import 'package:ubaa_app/src/bridge/support/mapping.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('扫码明确拒绝保留实际连接，云打印逐项错误使用安全模板', () {
    final result = mapSigninScanResult(
      const BridgeSigninActionResult(
        code: 0,
        success: false,
        message: '上课未完成',
        resolvedRoute: BridgeConnectionMode.webVpn,
      ),
    );
    expect(result.resolvedRoute, ConnectionMode.webvpn);
    expect(result.success, isFalse);
    const unknown = BridgeError(
      code: BridgeErrorCode.outcomeUnknown,
      kind: BridgeErrorKind.upstream,
      retryable: true,
      message: 'PRIVATE',
      resolvedRoute: BridgeConnectionMode.direct,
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
