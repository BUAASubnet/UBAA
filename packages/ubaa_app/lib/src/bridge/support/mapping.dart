import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        BridgeCacheFailure,
        BridgeCacheUsage,
        BridgeError,
        BridgeErrorCode,
        BridgeErrorKind,
        BridgeReadMeta,
        UserProfile;
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/bridge/bridge_exceptions.dart';
part 'cache_failures.dart';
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

(T, BridgeReadMeta) bridgeRequireOnlineRead<T>((T, BridgeReadMeta)? read) {
  if (read == null) {
    throw const BackendException(
      UbaaErrorCode.internalError,
      kind: UbaaErrorKind.internal,
      retryable: false,
    );
  }
  return read;
}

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

UbaaErrorKind _typedErrorKind(BridgeErrorKind kind) => switch (kind) {
  BridgeErrorKind.input => UbaaErrorKind.input,
  BridgeErrorKind.authentication => UbaaErrorKind.authentication,
  BridgeErrorKind.network => UbaaErrorKind.network,
  BridgeErrorKind.upstream => UbaaErrorKind.upstream,
  BridgeErrorKind.parse => UbaaErrorKind.parse,
  BridgeErrorKind.internal => UbaaErrorKind.internal,
};
