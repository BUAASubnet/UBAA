import 'package:ubaa_domain/ubaa_domain.dart';

import 'write.dart';

/// Core 当前认证状态的最小表示。
enum AuthStatus { signedOut, signedIn }

/// 仅检查是否有可恢复的本机会话，不执行学校请求。
abstract interface class SavedSessionBackend {
  Future<bool> hasSavedSession();
}

/// Bridge/Core 错误的安全边界。`detail` 只能记录脱敏诊断，不得传给 UI。
class BackendException implements Exception {
  const BackendException(
    this.code, {
    this.detail,
    this.libraryLoanRejectionReason,
    this.readbackHintId,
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

  /// 跨协调器兼容入口重新抛出时，不再把完整错误压缩成单个代码。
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

  final UbaaErrorCode code;
  final String? detail;

  /// 只在本次续借反馈里显示，通用错误和诊断沿用安全提示。
  final String? libraryLoanRejectionReason;
  final String? readbackHintId;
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

/// Flutter 宿主唯一需要依赖的业务接口。
///
/// 生产实现由 FRB 绑定适配；URL、Cookie、路由探测和会话文件均留在 Rust
/// Core 内部，Dart 层不拼接请求。
abstract interface class UbaaBackend {
  Future<AuthStatus> authStatus();

  Future<UserSummary?> userInfo();

  Future<void> prepareLogin(RoutePolicy policy);

  Future<void> login(LoginInput input);

  Future<void> logout();

  /// 首发只读功能统一返回摘要。详情 DTO 接入时保持此接口的错误语义。
  Future<FeatureResult> loadFeature(FeatureId feature);
}

abstract interface class IhomeBackend {
  IhomeService get ihome;
}

abstract interface class SpocFilesBackend {
  SpocFilesService? get spocFiles;
}

abstract interface class ClassroomBackend {
  ClassroomService? get classroom;
}

abstract interface class HealthCloudBackend {
  ReadHealthCloud? get healthCloud;
}

/// 门户资料、校园账户指标与网费流量的在线只读能力。
abstract interface class CampusAccountBackend {
  CampusAccountService get campusAccount;
}

/// 当前账号的学段、校区识别与本次会话校区偏好。
abstract interface class AccountScopeBackend {
  Future<AccountScope> accountScope();
  Future<AccountScope> setCampusPreference(CampusPreference preference);
}

abstract interface class FinanceBackend {
  FinanceService get finance;
}

/// 仅由用户主动导出的完整学校响应，不用于错误摘要或自动统计。
abstract interface class RawDiagnosticsBackend {
  Future<String> exportRawDiagnostics();
}

abstract interface class LibraryLoansBackend {
  Future<List<LibraryLoan>> readLibraryLoans();
}

/// 当前借阅的 typed 续借能力；提交仍通过统一写入协调器。
abstract interface class LibraryLoanWriteBackend implements WriteCommitBackend {
  Future<WriteIntent> prepareLibraryLoanRenew({required String loanId});
}
