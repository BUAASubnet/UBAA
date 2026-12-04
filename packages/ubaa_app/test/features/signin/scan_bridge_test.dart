import '../../support/bridge/fixtures.dart'
    show currentBridgeContractVersion, FixtureBridgeAccountScope;
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('扫码认证错误保留实际路线与验证码要求', () async {
    final backend = BridgeBackend(_Client());
    await expectLater(
      backend.prepareSigninScan(),
      throwsA(
        isA<BackendException>()
            .having((e) => e.code, '认证错误', UbaaErrorCode.authenticationRequired)
            .having((e) => e.resolvedRoute, '实际路线', ConnectionMode.webvpn)
            .having((e) => e.captchaRequired, '验证码要求', isTrue),
      ),
    );
  });

  test('原生重认证透传凭据并映射安全诊断错误', () async {
    final client = _Client();
    final backend = BridgeBackend(client);
    await backend.reauthenticateIbuaa(
      const LoginInput(
        username: 'fixture-user',
        password: 'synthetic-password',
      ),
    );
    expect(client.reauthCalls, [('fixture-user', 'synthetic-password')]);

    client.reauthError = const BridgeError(
      code: BridgeErrorCode.authenticationRequired,
      message: '合成原生拒绝',
      kind: BridgeErrorKind.authentication,
      retryable: false,
      diagnosticJson:
          '{"source":"crates/ubaa_core/src/auth/ibuaa/reauth.rs:74","stage":"ibuaa_native","reason":"native_reauth_rejected"}',
    );
    await expectLater(
      backend.reauthenticateIbuaa(
        const LoginInput(
          username: 'fixture-user',
          password: 'synthetic-password',
        ),
      ),
      throwsA(
        isA<BackendException>()
            .having((e) => e.code, '认证错误', UbaaErrorCode.authenticationRequired)
            .having((e) => e.diagnostic?.stage, '阶段', 'ibuaa_native')
            .having(
              (e) => e.diagnostic?.reason,
              '原因',
              'native_reauth_rejected',
            ),
      ),
    );
  });
}

class _Client with FixtureBridgeAccountScope {
  final reauthCalls = <(String, String)>[];
  BridgeError? reauthError;

  @override
  int contractVersion() => currentBridgeContractVersion;

  @override
  Future<BridgeSigninScanPreparation> prepareSigninScan() async {
    throw const BridgeError(
      code: BridgeErrorCode.captchaRequired,
      message: '合成验证码要求',
      kind: BridgeErrorKind.authentication,
      retryable: false,
      resolvedRoute: BridgeConnectionMode.webVpn,
    );
  }

  @override
  Future<void> reauthenticateIbuaa({
    required String username,
    required String password,
  }) async {
    reauthCalls.add((username, password));
    if (reauthError case final error?) throw error;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
