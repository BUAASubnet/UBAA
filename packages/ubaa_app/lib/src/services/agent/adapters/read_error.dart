import 'package:ubaa_domain/ubaa_domain.dart';
import '../../../bridge/bridge_exceptions.dart';

bool requiresAgentAuth(Object error) => switch (error) {
  UiError() => error.code == UbaaErrorCode.authenticationRequired,
  BackendException() =>
    !error.accountMismatch &&
        (error.code == UbaaErrorCode.authenticationRequired ||
            error.captchaRequired),
  _ => false,
};

bool canDegradeRead(Exception error) =>
    error is! BackendException ||
    !error.accountMismatch &&
        !error.clientDisposed &&
        !requiresAgentAuth(error);
