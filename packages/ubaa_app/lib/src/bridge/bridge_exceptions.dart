import 'package:ubaa_domain/ubaa_domain.dart';

/// Core 当前认证状态的最小表示。
enum AuthStatus { signedOut, signedIn }

/// 仅向拥有同账号作用域的本地偏好服务暴露的稳定账号边界。
final class LocalDataOwnerScope {
  const LocalDataOwnerScope({
    required this.accountKey,
    required this.isCurrent,
  });

  final String accountKey;
  final bool Function() isCurrent;

  void checkCurrent() {
    if (!isCurrent()) {
      throw const BackendException(UbaaErrorCode.operationConflict);
    }
  }
}

/// Bridge/Core 错误的安全边界。`detail` 只能记录脱敏诊断，不得传给 UI。
class BackendException implements Exception {
  const BackendException(
    this.code, {
    this.detail,
    this.libraryLoanRejectionReason,
    this.kind,
    this.retryable,
    this.resolvedRoute,
    this.issueId,
    this.authStage,
    this.authReason,
    this.diagnostic,
    this.accountMismatch = false,
    this.clientDisposed = false,
    this.captchaRequired = false,
    this.cacheFailure,
  });

  factory BackendException.fromUi(UiError error) => BackendException(
    error.code,
    kind: error.kind,
    retryable: error.retryable,
    resolvedRoute: error.resolvedRoute,
    issueId: error.issueId,
    authStage: error.authStage,
    authReason: error.authReason,
    diagnostic: error.diagnostic,
  );

  BackendException withIssueId(String? id) => BackendException(
    code,
    detail: detail,
    libraryLoanRejectionReason: libraryLoanRejectionReason,
    kind: kind,
    retryable: retryable,
    resolvedRoute: resolvedRoute,
    issueId: id,
    authStage: authStage,
    authReason: authReason,
    diagnostic: diagnostic,
    accountMismatch: accountMismatch,
    clientDisposed: clientDisposed,
    captchaRequired: captchaRequired,
    cacheFailure: cacheFailure,
  );

  final UbaaErrorCode code;
  final String? detail;

  /// 只在本次续借反馈里显示，通用错误和诊断沿用安全提示。
  final String? libraryLoanRejectionReason;
  final UbaaErrorKind? kind;
  final bool? retryable;
  final ConnectionMode? resolvedRoute;
  final String? issueId;
  final AuthFailureStage? authStage;
  final AuthFailureReason? authReason;
  final ErrorDiagnostic? diagnostic;

  /// 缓存身份不一致必须关闭账号投影，不能只作为局部查询错误。
  final bool accountMismatch;

  /// 仅对应 Bridge 明确已释放的客户端，不从通用错误或消息推断。
  final bool clientDisposed;

  /// Core 已完成有限自动尝试，当前账号需要专用人工验证码窗口。
  final bool captchaRequired;

  /// 与学校错误分列的本地缓存处理故障。
  final CacheMaintenanceFailure? cacheFailure;

  @override
  String toString() => 'BackendException(${code.wireName})';
}
