import 'package:ubaa_bindings/ubaa_bindings.dart'
    show BridgeSafeError, BridgeError, BridgeErrorCode, ErrorKind, UserProfile;
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/bridge/bridge_exceptions.dart';
part 'time.dart';

UserSummary? bridgeProfileSummary(
  UserProfile profile, {
  bool allowSchoolIdIdentity = false,
}) {
  final username =
      bridgeNonBlank(profile.username) ??
      (allowSchoolIdIdentity ? bridgeNonBlank(profile.schoolId) : null);
  if (username == null || username.isEmpty) return null;
  // Intentionally omit profile.idCardNumber and profile.idCardType (PII).
  return UserSummary(
    username: username,
    displayName: bridgeNonBlank(profile.name),
    schoolId: bridgeNonBlank(profile.schoolId),
    email: bridgeNonBlank(profile.email),
    phone: bridgeNonBlank(profile.phone),
    idCardTypeName: bridgeNonBlank(profile.idCardTypeName),
  );
}

T bridgeRequireOnlineRead<T extends Object>(T? read) {
  if (read == null) {
    throw const BackendException(
      UbaaErrorCode.internalError,
      kind: UbaaErrorKind.internal,
      retryable: false,
    );
  }
  return read;
}

DataEvidence bridgePersistedEvidence(
  int fetchedAtSeconds,
  bool complete,
  String accountId, {
  String? scopeDate,
  String? scopeTerm,
}) => DataEvidence(
  origin: DataOrigin.persisted,
  fetchedAt: bridgeCacheTime(fetchedAtSeconds),
  complete: complete,
  savedForOffline: true,
  accountId: accountId,
  scopeDate: scopeDate,
  scopeTerm: scopeTerm,
);

String bridgeRequiredQueryValue(String? value, String label) {
  final trimmed = value?.trim();
  if (trimmed == null || trimmed.isEmpty) {
    throw BackendException(UbaaErrorCode.invalidInput, detail: '$label 不能为空');
  }
  return trimmed;
}

String? bridgeNonBlank(String? value) {
  final trimmed = value?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

BackendException bridgeLoginError(
  BridgeSafeError error,
  ConnectionMode route,
) => BackendException(
  bridgeTypedErrorCode(error.code),
  kind: _typedErrorKind(error.kind),
  retryable: error.retryable,
  resolvedRoute: route,
  authStage: AuthFailureStage.parse(error.authStage),
  authReason: AuthFailureReason.parse(error.authReason),
  diagnostic: ErrorDiagnostic.parse(error.diagnosticJson),
  clientDisposed: error.code == BridgeErrorCode.clientDisposed,
);

BackendException bridgeMapError(BridgeError error) {
  final diagnostic = ErrorDiagnostic.parse(error.diagnosticJson);
  return BackendException(
    bridgeTypedErrorCode(error.code),
    authStage: AuthFailureStage.parse(error.authStage),
    authReason: AuthFailureReason.parse(error.authReason),
    diagnostic: diagnostic,
    libraryLoanRejectionReason:
        error.code == BridgeErrorCode.businessRejected &&
            diagnostic?.reason == 'library_renew_rejected_with_message'
        ? bridgeNonBlank(error.message)
        : null,
    cacheFailure: error.cacheFailure,
    accountMismatch: error.code == BridgeErrorCode.cacheIdentityMismatch,
    clientDisposed: error.code == BridgeErrorCode.clientDisposed,
    captchaRequired: error.code == BridgeErrorCode.captchaRequired,
    kind: _typedErrorKind(error.kind),
    retryable: error.retryable,
    resolvedRoute: error.resolvedRoute,
  );
}

UbaaErrorCode bridgeTypedErrorCode(BridgeErrorCode code) => switch (code) {
  BridgeErrorCode.invalidInput => UbaaErrorCode.invalidInput,
  BridgeErrorCode.cacheIdentityMismatch ||
  BridgeErrorCode.captchaRequired ||
  BridgeErrorCode.authenticationRequired =>
    UbaaErrorCode.authenticationRequired,
  BridgeErrorCode.invalidCredentials => UbaaErrorCode.invalidCredentials,
  BridgeErrorCode.passwordRiskConfirmationFailed =>
    UbaaErrorCode.passwordRiskConfirmationFailed,
  BridgeErrorCode.permissionDenied => UbaaErrorCode.permissionDenied,
  BridgeErrorCode.networkError => UbaaErrorCode.networkError,
  BridgeErrorCode.timeout => UbaaErrorCode.timeout,
  BridgeErrorCode.upstreamUnavailable => UbaaErrorCode.upstreamUnavailable,
  BridgeErrorCode.outcomeUnknown => UbaaErrorCode.outcomeUnknown,
  BridgeErrorCode.unsupported => UbaaErrorCode.unsupported,
  BridgeErrorCode.businessUnavailable => UbaaErrorCode.businessUnavailable,
  BridgeErrorCode.businessRejected => UbaaErrorCode.businessRejected,
  BridgeErrorCode.upstreamChanged => UbaaErrorCode.upstreamChanged,
  BridgeErrorCode.parseError => UbaaErrorCode.parseError,
  BridgeErrorCode.internalError ||
  BridgeErrorCode.clientDisposed => UbaaErrorCode.internalError,
  BridgeErrorCode.operationConflict => UbaaErrorCode.operationConflict,
  BridgeErrorCode.updateRequired => UbaaErrorCode.updateRequired,
};

UbaaErrorKind _typedErrorKind(ErrorKind kind) => switch (kind) {
  ErrorKind.input => UbaaErrorKind.input,
  ErrorKind.authentication => UbaaErrorKind.authentication,
  ErrorKind.network => UbaaErrorKind.network,
  ErrorKind.upstream => UbaaErrorKind.upstream,
  ErrorKind.parse => UbaaErrorKind.parse,
  ErrorKind.internal => UbaaErrorKind.internal,
};
