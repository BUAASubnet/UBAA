import 'dart:async';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_app/src/backend.dart';
import 'package:ubaa_app/src/bridge/context.dart';
import '../support/mapping.dart'
    show
        bridgeErrorCode,
        bridgeMapError,
        bridgeNonBlank,
        bridgeProfileSummary,
        bridgeSafeErrorKind,
        bridgeToBridgeConnectionMode,
        bridgeToBridgePolicy,
        bridgeToConnectionMode,
        bridgeToRoutePolicy;
import 'required_session.dart';
part 'recovery.dart';
part 'interactive.dart';

Future<AuthStatus> bridgeAuthStatus(BridgeContext backend) async {
  _interruptInteractiveLogin(backend);
  try {
    final outcome = await backend.client.authStatus();
    if (outcome.readiness != BridgeLoginReadiness.noneReady)
      return AuthStatus.signedIn;
    for (final route in outcome.routes) {
      final failed = route.error;
      if (failed == null)
        throw const BackendException(UbaaErrorCode.internalError);
      if (failed.code != 'authentication_required') {
        throw BackendException(
          bridgeErrorCode(failed.code),
          kind: bridgeSafeErrorKind(failed.kind),
          retryable: failed.retryable,
          authStage: AuthFailureStage.parse(failed.authStage),
          authReason: AuthFailureReason.parse(failed.authReason),
          diagnostic: ErrorDiagnostic.parse(failed.diagnosticJson),
          resolvedRoute: bridgeToConnectionMode(route.route),
        );
      }
    }
    if (outcome.routes.length != 2)
      throw const BackendException(UbaaErrorCode.internalError);
    return AuthStatus.signedOut;
  } on BridgeError catch (error, stack) {
    Error.throwWithStackTrace(bridgeMapError(error), stack);
  }
}

Future<UserSummary?> bridgeUserInfo(BridgeContext backend) async {
  final scope = backend.accountScopeGeneration;
  try {
    final result = await backend.client.userInfo();
    final profile = bridgeProfileSummary(result.data);
    if (profile != null && scope == backend.accountScopeGeneration) {
      backend.selectAccountScopeOwner(profile.username);
    }
    return profile;
  } on BridgeError catch (error, stack) {
    Error.throwWithStackTrace(bridgeMapError(error), stack);
  }
}

Future<void> bridgePrepareLogin(
  BridgeContext backend,
  RoutePolicy policy,
  Future<BackendRouteSettings> Function(RoutePolicy) setPolicy,
) async {
  _interruptInteractiveLogin(backend);
  try {
    await setPolicy(policy);
    await backend.client.prepareLogin();
  } on BridgeError catch (error, stack) {
    Error.throwWithStackTrace(bridgeMapError(error), stack);
  }
}

Future<BackendRouteSettings> bridgeSetDefaultRoutePolicy(
  BridgeContext backend,
  RoutePolicy policy,
) async {
  _interruptInteractiveLogin(backend);
  try {
    final settings = await backend.client.setDefaultRoutePolicy(
      policy: bridgeToBridgePolicy(policy),
    );
    return BackendRouteSettings(
      defaultPolicy: bridgeToRoutePolicy(settings.defaultPolicy),
      activeRoutes: List<ConnectionMode>.unmodifiable(
        settings.activeRoutes.map(bridgeToConnectionMode),
      ),
    );
  } on BridgeError catch (error, stack) {
    Error.throwWithStackTrace(bridgeMapError(error), stack);
  }
}

Future<BackendRouteSettings> bridgeRouteSettings(BridgeContext backend) async {
  try {
    final settings = await backend.client.routeSettings();
    return BackendRouteSettings(
      defaultPolicy: bridgeToRoutePolicy(settings.defaultPolicy),
      activeRoutes: List<ConnectionMode>.unmodifiable(
        settings.activeRoutes.map(bridgeToConnectionMode),
      ),
    );
  } on BridgeError catch (error, stack) {
    Error.throwWithStackTrace(bridgeMapError(error), stack);
  }
}

Future<void> bridgeLogin(BridgeContext backend, LoginInput input) async {
  _interruptInteractiveLogin(backend);
  backend.selectAccountScopeOwner(input.username);
  try {
    if (backend.sharedAccount != null)
      await backend.client.releaseSharedAccountForLogin();
    await backend.client.setDefaultRoutePolicy(
      policy: bridgeToBridgePolicy(input.routePolicy),
    );
    final outcome = await backend.client.login(
      username: input.username.trim(),
      password: input.password,
    );
    if (outcome.readiness == BridgeLoginReadiness.noneReady) {
      for (final route in outcome.routes) {
        final failed = route.error;
        if (failed != null) {
          throw BackendException(
            bridgeErrorCode(failed.code),
            kind: bridgeSafeErrorKind(failed.kind),
            retryable: failed.retryable,
            authStage: AuthFailureStage.parse(failed.authStage),
            authReason: AuthFailureReason.parse(failed.authReason),
            diagnostic: ErrorDiagnostic.parse(failed.diagnosticJson),
            resolvedRoute: bridgeToConnectionMode(route.route),
          );
        }
      }
      throw const BackendException(UbaaErrorCode.internalError);
    }
  } on BridgeError catch (error, stack) {
    Error.throwWithStackTrace(bridgeMapError(error), stack);
  }
}

Future<void> bridgeLogout(BridgeContext backend) async {
  _interruptInteractiveLogin(backend);
  backend.resetAccountScope();
  try {
    await backend.client.logout();
  } on BridgeError catch (error, stack) {
    Error.throwWithStackTrace(bridgeMapError(error), stack);
  }
}

Future<void> bridgeDispose(BridgeContext backend) {
  _interruptInteractiveLogin(backend);
  return backend.client.dispose();
}
