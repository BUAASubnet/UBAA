import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../controller/error_mapper.dart';
import 'bridge_adapter.dart';
import 'bridge_exceptions.dart';
import 'live_bridge_mappers.dart';
import 'support/mapping.dart';

/// Live FRB 交互式登录（SSO 图片验证码）独立辅助实现。
Future<InteractiveLoginAttempt> startLiveInteractiveLogin(
  BridgeClient client,
  String username,
  String password,
) async {
  try {
    final login = client.beginInteractiveLogin(username: username);
    final outcome = await client.loginQuietly(
      login: login,
      username: username,
      password: password,
    );
    return _mapInteractiveAttempt(outcome);
  } on Object catch (error, stack) {
    throwMappedBridgeError(error, stack);
  }
}

Future<InteractiveLoginAttempt> submitLiveInteractiveCaptcha(
  BridgeClient client,
  InteractiveLoginAttempt current, {
  required String username,
  required String password,
  required Map<ConnectionMode, String> answers,
}) async {
  final raw = current.rawOutcome;
  if (raw is! BridgeInteractiveLoginOutcome) {
    throw const BackendException(UbaaErrorCode.invalidInput);
  }
  final payload = <BridgeCaptchaAnswer>[];
  for (final route in raw.routes) {
    final challenge = route.challenge;
    if (route.state != BridgeInteractiveRouteState.captchaRequired ||
        challenge == null) {
      continue;
    }
    final mode = bridgeToConnectionMode(route.route);
    final answer = answers[mode]?.trim() ?? '';
    if (answer.isNotEmpty) {
      payload.add(BridgeCaptchaAnswer(challenge: challenge, answer: answer));
    }
  }
  try {
    final next = await client.submitInteractiveLogin(
      login: raw.login,
      username: username,
      password: password,
      answers: payload,
    );
    return _mapInteractiveAttempt(next);
  } on Object catch (error, stack) {
    throwMappedBridgeError(error, stack);
  }
}

Future<InteractiveLoginAttempt> refreshLiveInteractiveCaptcha(
  BridgeClient client,
  InteractiveLoginAttempt current,
  ConnectionMode route,
) async {
  final raw = current.rawOutcome;
  if (raw is! BridgeInteractiveLoginOutcome) {
    throw const BackendException(UbaaErrorCode.invalidInput);
  }
  try {
    final next = await client.refreshInteractiveCaptcha(
      login: raw.login,
      route: route == ConnectionMode.direct
          ? BridgeConnectionMode.direct
          : BridgeConnectionMode.webVpn,
    );
    return _mapInteractiveAttempt(next);
  } on Object catch (error, stack) {
    throwMappedBridgeError(error, stack);
  }
}

Future<BridgeLoginOutcome> completeLiveInteractiveLogin(
  BridgeClient client,
  InteractiveLoginAttempt current,
) async {
  final raw = current.rawOutcome;
  if (raw is! BridgeInteractiveLoginOutcome) {
    throw const BackendException(UbaaErrorCode.invalidInput);
  }
  final readyRoute =
      raw.requiredRoute ??
      raw.routes
          .where((item) => item.state == BridgeInteractiveRouteState.ready)
          .map((item) => item.route)
          .firstOrNull ??
      BridgeConnectionMode.direct;
  try {
    final completion = await client.continueInteractiveLogin(
      login: raw.login,
      selectedRoute: readyRoute,
      pinReadyRoute: false,
    );
    return completion.outcome;
  } on Object catch (error, stack) {
    throwMappedBridgeError(error, stack);
  }
}

void cancelLiveInteractiveLogin(
  BridgeClient client,
  InteractiveLoginAttempt? current,
) {
  current?.verification.releaseFrames();
  try {
    client.cancelInteractiveLogin();
  } on Object {}
}

InteractiveLoginAttempt _mapInteractiveAttempt(
  BridgeInteractiveLoginOutcome outcome,
) {
  final routes = <LoginRouteVerification>[
    for (final item in outcome.routes)
      LoginRouteVerification(
        route: bridgeToConnectionMode(item.route),
        status: switch (item.state) {
          BridgeInteractiveRouteState.prepared =>
            LoginRouteVerificationStatus.prepared,
          BridgeInteractiveRouteState.captchaRequired =>
            LoginRouteVerificationStatus.captchaRequired,
          BridgeInteractiveRouteState.ready =>
            LoginRouteVerificationStatus.ready,
          BridgeInteractiveRouteState.failed =>
            LoginRouteVerificationStatus.failed,
        },
        revision: item.revision.toInt(),
        frame: item.frame == null
            ? null
            : CaptchaPixelFrame(
                width: item.frame!.width,
                height: item.frame!.height,
                rgba: Uint8List.fromList(item.frame!.rgba),
              ),
        validFor: Duration(milliseconds: item.validForMillis),
        error: item.error == null
            ? null
            : UbaaErrorMapper.fromCode(bridgeErrorCode(item.error!.code)),
      ),
  ];
  return InteractiveLoginAttempt(
    verification: LoginVerificationState(
      routes: routes,
      profile: outcome.profile == null
          ? null
          : bridgeProfileSummary(outcome.profile!, allowSchoolIdIdentity: true),
      requiredRoute: outcome.requiredRoute == null
          ? null
          : bridgeToConnectionMode(outcome.requiredRoute!),
    ),
    readiness: outcome.readiness,
    rawOutcome: outcome,
  );
}
