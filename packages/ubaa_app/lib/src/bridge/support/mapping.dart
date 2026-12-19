import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_app/src/bridge/bridge_exceptions.dart';
part 'cache_failures.dart';
part 'time.dart';

UserSummary? bridgeProfileSummary(
  BridgeUserProfile profile, {
  bool allowSchoolIdIdentity = false,
}) {
  final username =
      bridgeNonBlank(profile.username) ??
      (allowSchoolIdIdentity ? bridgeNonBlank(profile.schoolId) : null);
  if (username == null || username.isEmpty) return null;
  return UserSummary(
    username: username,
    displayName: bridgeNonBlank(profile.name),
    schoolId: bridgeNonBlank(profile.schoolId),
    email: bridgeNonBlank(profile.email),
    phone: bridgeNonBlank(profile.phone),
    idCardTypeName: bridgeNonBlank(profile.idCardTypeName),
  );
}

ActionEligibility bridgeActionEligibility(
  BridgeActionEligibility eligibility,
) => switch (eligibility) {
  BridgeActionEligibility.allowed => ActionEligibility.allowed,
  BridgeActionEligibility.denied => ActionEligibility.denied,
  BridgeActionEligibility.unknown => ActionEligibility.unknown,
};

ConnectionMode bridgeToConnectionMode(BridgeConnectionMode mode) =>
    switch (mode) {
      BridgeConnectionMode.direct => ConnectionMode.direct,
      BridgeConnectionMode.webVpn => ConnectionMode.webvpn,
    };

BridgeConnectionMode bridgeToBridgeConnectionMode(ConnectionMode mode) =>
    switch (mode) {
      ConnectionMode.direct => BridgeConnectionMode.direct,
      ConnectionMode.webvpn => BridgeConnectionMode.webVpn,
    };

FeatureResult bridgeCountResult(
  int count,
  String unit, {
  List<FeatureDetail> details = const <FeatureDetail>[],
  FeaturePagination? pagination,
  FeatureOverview? overview,
  ConnectionMode? resolvedRoute,
  DataEvidence? evidence,
}) => count == 0
    ? FeatureResult.empty(
        resolvedRoute: resolvedRoute,
        pagination: pagination,
        overview: overview,
        evidence: evidence,
      )
    : FeatureResult.success(
        summary: '$count$unit',
        overview: overview,
        evidence: evidence,
        details: details,
        pagination: pagination,
        resolvedRoute: resolvedRoute,
      );

FeatureResult bridgeOnlineRead(
  FeatureResult result, {
  required bool complete,
  bool mixed = false,
  String accountId = '',
}) {
  final evidence = DataEvidence(
    accountId: accountId,
    origin: mixed ? DataOrigin.mixed : DataOrigin.online,
    fetchedAt: DateTime.now(),
    complete: complete,
    savedForOffline: false,
  );
  return bridgeWithEvidence(result, evidence, incomplete: !complete);
}

DataEvidence bridgePersistedEvidence(
  int fetchedAtSeconds,
  bool complete,
  String accountId, {
  String? scopeDate,
}) => DataEvidence(
  origin: DataOrigin.persisted,
  fetchedAt: bridgeCacheTime(fetchedAtSeconds),
  complete: complete,
  savedForOffline: true,
  accountId: accountId,
  scopeDate: scopeDate,
);

FeatureResult bridgeWithEvidence(
  FeatureResult res,
  DataEvidence evidence, {
  bool incomplete = false,
}) {
  if (incomplete || res.error != null) {
    return FeatureResult.partial(
      error:
          res.error ??
          const UiError(
            code: UbaaErrorCode.upstreamUnavailable,
            title: '读取不完整',
            message: '学校只返回了部分数据。',
            retryable: true,
          ),
      summary: res.summary,
      overview: res.overview,
      details: res.details,
      resolvedRoute: res.resolvedRoute,
      pagination: res.pagination,
      evidence: evidence,
    );
  }
  if (res.isEmpty) {
    return FeatureResult.empty(
      overview: res.overview,
      resolvedRoute: res.resolvedRoute,
      pagination: res.pagination,
      evidence: evidence,
    );
  }
  return FeatureResult.success(
    summary: res.summary,
    overview: res.overview,
    details: res.details,
    resolvedRoute: res.resolvedRoute,
    pagination: res.pagination,
    evidence: evidence,
  );
}

FeaturePagination bridgePagination({
  required int page,
  required int size,
  required int total,
  int? totalPages,
  bool? hasMore,
}) {
  final normalizedSize = size <= 0 ? 1 : size;
  final normalizedTotal = total < 0 ? 0 : total;
  final normalizedTotalPages = totalPages != null && totalPages > 0
      ? totalPages
      : null;
  return FeaturePagination(
    page: page <= 0 ? 1 : page,
    size: normalizedSize,
    total: normalizedTotal,
    totalPages: normalizedTotalPages,
    hasMore:
        hasMore ??
        (normalizedTotalPages == null
            ? null
            : (page <= 0 ? 1 : page) < normalizedTotalPages),
  );
}

FeatureField? bridgeField(String label, String? value) {
  final trimmed = value?.trim();
  return trimmed == null || trimmed.isEmpty
      ? null
      : FeatureField(label: label, value: trimmed);
}

List<FeatureField> bridgeCompactFields(Iterable<FeatureField?> fields) =>
    List<FeatureField>.unmodifiable(fields.whereType<FeatureField>());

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
    cacheFailure: bridgeCacheMaintenanceFailure(error.cacheFailure),
    accountMismatch: error.code == BridgeErrorCode.cacheIdentityMismatch,
    clientDisposed: error.code == BridgeErrorCode.clientDisposed,
    captchaRequired: error.code == BridgeErrorCode.captchaRequired,
    kind: _typedErrorKind(error.kind),
    retryable: error.retryable,
    resolvedRoute: error.resolvedRoute == null
        ? null
        : bridgeToConnectionMode(error.resolvedRoute!),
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

UbaaErrorKind _typedErrorKind(BridgeErrorKind kind) => switch (kind) {
  BridgeErrorKind.input => UbaaErrorKind.input,
  BridgeErrorKind.authentication => UbaaErrorKind.authentication,
  BridgeErrorKind.network => UbaaErrorKind.network,
  BridgeErrorKind.upstream => UbaaErrorKind.upstream,
  BridgeErrorKind.parse => UbaaErrorKind.parse,
  BridgeErrorKind.internal => UbaaErrorKind.internal,
};

UbaaErrorKind bridgeSafeErrorKind(String value) => switch (value) {
  'input' => UbaaErrorKind.input,
  'authentication' => UbaaErrorKind.authentication,
  'network' => UbaaErrorKind.network,
  'upstream' => UbaaErrorKind.upstream,
  'parse' => UbaaErrorKind.parse,
  'internal' => UbaaErrorKind.internal,
  _ => UbaaErrorKind.unknown,
};

UbaaErrorCode bridgeErrorCode(String? code) => switch (code) {
  'unsupported' => UbaaErrorCode.unsupported,
  'invalidInput' || 'invalid_input' => UbaaErrorCode.invalidInput,
  'authenticationRequired' ||
  'authentication_required' => UbaaErrorCode.authenticationRequired,
  'invalidCredentials' ||
  'invalid_credentials' => UbaaErrorCode.invalidCredentials,
  'passwordRiskConfirmationFailed' || 'password_risk_confirmation_failed' =>
    UbaaErrorCode.passwordRiskConfirmationFailed,
  'permissionDenied' || 'permission_denied' => UbaaErrorCode.permissionDenied,
  'networkError' || 'network_error' => UbaaErrorCode.networkError,
  'timeout' => UbaaErrorCode.timeout,
  'upstreamUnavailable' ||
  'upstream_unavailable' => UbaaErrorCode.upstreamUnavailable,
  'businessUnavailable' ||
  'business_unavailable' => UbaaErrorCode.businessUnavailable,
  'businessRejected' || 'business_rejected' => UbaaErrorCode.businessRejected,
  'upstreamChanged' || 'upstream_changed' => UbaaErrorCode.upstreamChanged,
  'parseError' || 'parse_error' => UbaaErrorCode.parseError,
  'clientDisposed' || 'client_disposed' => UbaaErrorCode.internalError,
  'confirmationRequired' ||
  'confirmation_required' => UbaaErrorCode.confirmationRequired,
  'intentExpired' || 'intent_expired' => UbaaErrorCode.intentExpired,
  'operationConflict' ||
  'operation_conflict' => UbaaErrorCode.operationConflict,
  'outcomeUnknown' || 'outcome_unknown' => UbaaErrorCode.outcomeUnknown,
  'updateRequired' || 'update_required' => UbaaErrorCode.updateRequired,
  _ => UbaaErrorCode.internalError,
};
