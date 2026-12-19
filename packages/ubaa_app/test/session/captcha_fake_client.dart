import 'dart:typed_data';
import 'package:ubaa_app/src/bridge/live_bridge_adapter.dart'
    show AgentClientSource;
import 'package:flutter_test/flutter_test.dart' show Fake;

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/fake_bridge.dart';

final class _Handle extends Fake implements BridgeClient {}

final class CaptchaFakeClient extends FakeBridgeSessionClient
    implements InteractiveLoginSessionClient, AgentClientSource {
  @override
  final BridgeClient agentClient = _Handle();
  CaptchaFakeClient({super.accountId});

  final ticketBindings = <(String?, List<int>?)>[];
  int activateCalls = 0;

  @override
  Future<void> bindIbuaaTicketKey({String? accountId, Uint8List? key}) async {
    ticketBindings.add((accountId, key?.toList()));
  }

  int startCalls = 0;
  int submitCalls = 0;
  int completeCalls = 0;
  int cancelCalls = 0;
  bool requireCaptcha = true;
  bool failComplete = false;
  String? _loginUsername;
  String? profileUsername;
  Map<ConnectionMode, String>? lastAnswers;

  @override
  Future<BootstrapData> activateAccount({
    required String accountId,
    required String expectedIdentity,
    required List<int> cacheKey,
  }) {
    activateCalls++;
    return super.activateAccount(
      accountId: accountId,
      expectedIdentity: expectedIdentity,
      cacheKey: cacheKey,
    );
  }

  @override
  Future<InteractiveLoginAttempt> startInteractiveLogin(
    String username,
    String password,
  ) async {
    startCalls++;
    _loginUsername = username;
    if (requireCaptcha) {
      return InteractiveLoginAttempt(
        verification: LoginVerificationState(
          routes: <LoginRouteVerification>[
            LoginRouteVerification(
              route: ConnectionMode.direct,
              status: LoginRouteVerificationStatus.captchaRequired,
              revision: 1,
              validFor: const Duration(minutes: 2),
            ),
          ],
        ),
        readiness: BridgeLoginReadiness.noneReady,
        rawOutcome: 'synthetic-captcha',
      );
    }
    return InteractiveLoginAttempt(
      verification: LoginVerificationState(
        routes: <LoginRouteVerification>[
          LoginRouteVerification(
            route: ConnectionMode.direct,
            status: LoginRouteVerificationStatus.ready,
            revision: 1,
            validFor: const Duration(minutes: 2),
          ),
        ],
      ),
      readiness: BridgeLoginReadiness.allReady,
      rawOutcome: 'synthetic-ready',
    );
  }

  @override
  Future<InteractiveLoginAttempt> submitInteractiveCaptcha(
    InteractiveLoginAttempt current, {
    required String username,
    required String password,
    required Map<ConnectionMode, String> answers,
  }) async {
    submitCalls++;
    lastAnswers = Map<ConnectionMode, String>.of(answers);
    return InteractiveLoginAttempt(
      verification: LoginVerificationState(
        routes: <LoginRouteVerification>[
          LoginRouteVerification(
            route: ConnectionMode.direct,
            status: LoginRouteVerificationStatus.ready,
            revision: 2,
            validFor: const Duration(minutes: 2),
          ),
        ],
      ),
      readiness: BridgeLoginReadiness.allReady,
      rawOutcome: 'synthetic-ready',
    );
  }

  @override
  Future<InteractiveLoginAttempt> refreshInteractiveCaptcha(
    InteractiveLoginAttempt current,
    ConnectionMode route,
  ) async => current;

  @override
  Future<BridgeLoginOutcome> completeInteractiveLogin(
    InteractiveLoginAttempt current,
  ) async {
    completeCalls++;
    if (failComplete) {
      ticketBindings.clear();
      throw const BackendException(UbaaErrorCode.invalidCredentials);
    }
    return BridgeLoginOutcome(
      readiness: BridgeLoginReadiness.allReady,
      routes: const <BridgeRouteLoginResult>[],
      profile: BridgeUserProfile(username: profileUsername ?? _loginUsername),
    );
  }

  @override
  void cancelInteractiveLogin(InteractiveLoginAttempt? current) {
    cancelCalls++;
    current?.verification.releaseFrames();
  }
}
