import 'package:meta/meta.dart';

import 'cache_management.dart';
import 'route.dart';
import 'error_diagnostic.dart';

/// 登录诊断只接受固定阶段和原因，不携带学校返回的文字。
enum AuthFailureStage {
  loginPage('login_page'),
  submission('submission'),
  redirect('redirect'),
  captcha('captcha'),
  identityValidation('identity_validation');

  const AuthFailureStage(this.wireName);
  final String wireName;
  static AuthFailureStage? parse(String? value) {
    for (final stage in values) {
      if (stage.wireName == value) return stage;
    }
    return null;
  }
}

enum AuthFailureReason {
  loginPageInvalid('login_page_invalid'),
  redirectInvalid('redirect_invalid'),
  identityResponseInvalid('identity_response_invalid'),
  identityMismatch('identity_mismatch'),
  captchaExpired('captcha_expired'),
  verificationIncomplete('verification_incomplete');

  const AuthFailureReason(this.wireName);
  final String wireName;
  static AuthFailureReason? parse(String? value) {
    for (final reason in values) {
      if (reason.wireName == value) return reason;
    }
    return null;
  }
}

/// 本地启动原因只接受枚举，不接受路径或异常正文。
enum InitializationFailure {
  configuration,
  session,
  resourceBusy,
  bridgeIncompatible,
  componentUnavailable,
}

final class InitializationException implements Exception {
  const InitializationException(this.failure);
  final InitializationFailure failure;
  @override
  String toString() => 'InitializationException(${failure.name})';
}

/// 错误类别属于共享领域模型，平台与应用层使用同一个类型。
enum UbaaErrorKind {
  input,
  authentication,
  network,
  upstream,
  parse,
  internal,
  unknown;

  static UbaaErrorKind? tryParse(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    if (normalized == null || normalized.isEmpty) return null;
    for (final kind in values) {
      if (kind.name == normalized) return kind;
    }
    return null;
  }
}

/// 稳定错误代码。值与 Rust Core/CLI 合同保持一致，UI 不直接展示上游文本。
enum UbaaErrorCode {
  invalidInput,
  authenticationRequired,
  invalidCredentials,
  passwordRiskConfirmationFailed,
  permissionDenied,
  networkError,
  timeout,
  upstreamUnavailable,
  businessUnavailable,
  businessRejected,
  upstreamChanged,
  parseError,
  internalError,
  unsupported,
  confirmationRequired,
  intentExpired,
  operationConflict,
  outcomeUnknown,
  updateRequired;

  static UbaaErrorCode? tryParse(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    if (normalized == null || normalized.isEmpty) return null;
    for (final code in values) {
      if (code.wireName == normalized ||
          code.name.toLowerCase() == normalized) {
        return code;
      }
    }
    return null;
  }
}

/// 更新门控的默认提示；页面可根据当前交互补充说明。
const appUpdateRequiredMessage = '请更新应用后再使用学校功能';

extension UbaaErrorCodeText on UbaaErrorCode {
  String get wireName => switch (this) {
    UbaaErrorCode.invalidInput => 'invalid_input',
    UbaaErrorCode.authenticationRequired => 'authentication_required',
    UbaaErrorCode.invalidCredentials => 'invalid_credentials',
    UbaaErrorCode.passwordRiskConfirmationFailed =>
      'password_risk_confirmation_failed',
    UbaaErrorCode.permissionDenied => 'permission_denied',
    UbaaErrorCode.networkError => 'network_error',
    UbaaErrorCode.timeout => 'timeout',
    UbaaErrorCode.upstreamUnavailable => 'upstream_unavailable',
    UbaaErrorCode.businessUnavailable => 'business_unavailable',
    UbaaErrorCode.businessRejected => 'business_rejected',
    UbaaErrorCode.upstreamChanged => 'upstream_changed',
    UbaaErrorCode.parseError => 'parse_error',
    UbaaErrorCode.internalError => 'internal_error',
    UbaaErrorCode.unsupported => 'unsupported',
    UbaaErrorCode.confirmationRequired => 'confirmation_required',
    UbaaErrorCode.intentExpired => 'intent_expired',
    UbaaErrorCode.operationConflict => 'operation_conflict',
    UbaaErrorCode.outcomeUnknown => 'outcome_unknown',
    UbaaErrorCode.updateRequired => 'update_required',
  };
}

/// 描述下一步的意图；具体页面只连接自己支持的操作。
enum UiErrorAction {
  retryRead,
  login,
  settings,
  verify,
  feedback,
  update,
  none,
}

/// 面向用户的安全错误模型。
///
/// `technicalDetail` 只允许在开发日志中使用，不能直接渲染到界面或遥测。
@immutable
class UiError {
  const UiError({
    required this.code,
    required this.title,
    required this.message,
    this.actionLabel,
    this.needsSystemSettings = false,
    this.retryable = false,
    this.issueId,
    this.technicalDetail,
    this.kind = UbaaErrorKind.unknown,
    this.resolvedRoute,
    this.routeDecision,
    this.initializationFailure,
    this.authStage,
    this.authReason,
    this.diagnostic,
    this.cacheFailure,
  });

  final UbaaErrorCode code;
  final String title;
  final String message;
  final String? actionLabel;
  final bool needsSystemSettings;
  final bool retryable;
  final String? issueId;
  final UbaaErrorKind kind;

  UiErrorAction get action => switch (code) {
    UbaaErrorCode.outcomeUnknown => UiErrorAction.verify,
    UbaaErrorCode.updateRequired => UiErrorAction.update,
    UbaaErrorCode.authenticationRequired ||
    UbaaErrorCode.invalidCredentials ||
    UbaaErrorCode.passwordRiskConfirmationFailed => UiErrorAction.login,
    UbaaErrorCode.upstreamChanged ||
    UbaaErrorCode.parseError => UiErrorAction.feedback,
    UbaaErrorCode.permissionDenied =>
      needsSystemSettings ? UiErrorAction.settings : UiErrorAction.feedback,
    UbaaErrorCode.networkError ||
    UbaaErrorCode.timeout ||
    UbaaErrorCode.upstreamUnavailable ||
    UbaaErrorCode.businessUnavailable ||
    UbaaErrorCode.businessRejected ||
    UbaaErrorCode.internalError ||
    UbaaErrorCode.unsupported ||
    UbaaErrorCode.invalidInput ||
    UbaaErrorCode.confirmationRequired ||
    UbaaErrorCode.intentExpired ||
    UbaaErrorCode.operationConflict =>
      retryable
          ? UiErrorAction.retryRead
          : issueId == null
          ? UiErrorAction.none
          : UiErrorAction.feedback,
  };

  /// 学校上游或网络可用性/延迟问题，应用端无法直接修复，用于归因与反馈降噪。
  bool get isUpstreamServiceIssue => switch (code) {
    UbaaErrorCode.timeout =>
      kind != UbaaErrorKind.internal && !(diagnostic?.isCacheBusy ?? false),
    UbaaErrorCode.networkError ||
    UbaaErrorCode.upstreamUnavailable => kind != UbaaErrorKind.internal,
    UbaaErrorCode.businessUnavailable =>
      kind != UbaaErrorKind.internal &&
          !const {
            'bind_id_missing',
            'mapping_unbound_page',
            'outside_reservation_hours',
          }.contains(diagnostic?.reason),
    _ => false,
  };

  /// 本次失败的实际路线，不能用配置策略或上一份成功快照代替。
  final ConnectionMode? resolvedRoute;
  final BridgeRouteDecision? routeDecision;
  final InitializationFailure? initializationFailure;
  final AuthFailureStage? authStage;
  final AuthFailureReason? authReason;
  final ErrorDiagnostic? diagnostic;
  final CacheError? cacheFailure;

  /// 不得包含密码、Cookie、URL、上游响应正文或个人信息。
  final String? technicalDetail;

  /// 附加本地诊断编号时完整保留 Core 的错误语义。
  UiError withIssueId(String value) => withPresentation(issueId: value);

  UiError withPresentation({String? title, String? message, String? issueId}) =>
      UiError(
        code: code,
        title: title ?? this.title,
        message: message ?? this.message,
        actionLabel: actionLabel,
        needsSystemSettings: needsSystemSettings,
        retryable: retryable,
        issueId: issueId ?? this.issueId,
        kind: kind,
        resolvedRoute: resolvedRoute,
        routeDecision: routeDecision,
        technicalDetail: technicalDetail,
        initializationFailure: initializationFailure,
        authStage: authStage,
        authReason: authReason,
        diagnostic: diagnostic,
        cacheFailure: cacheFailure,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is UiError &&
          code == other.code &&
          title == other.title &&
          message == other.message &&
          actionLabel == other.actionLabel &&
          needsSystemSettings == other.needsSystemSettings &&
          retryable == other.retryable &&
          issueId == other.issueId &&
          kind == other.kind &&
          resolvedRoute == other.resolvedRoute &&
          routeDecision == other.routeDecision &&
          initializationFailure == other.initializationFailure &&
          authStage == other.authStage &&
          authReason == other.authReason &&
          diagnostic == other.diagnostic &&
          cacheFailure == other.cacheFailure &&
          technicalDetail == other.technicalDetail;

  @override
  int get hashCode => Object.hash(
    code,
    title,
    message,
    actionLabel,
    needsSystemSettings,
    retryable,
    issueId,
    kind,
    resolvedRoute,
    routeDecision,
    initializationFailure,
    authStage,
    authReason,
    diagnostic,
    cacheFailure,
    technicalDetail,
  );

  @override
  String toString() => 'UiError(${code.wireName}, retryable: $retryable)';
}
