import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/shared_accounts.dart';

import '../bridge/bridge_adapter.dart';
import '../bridge/bridge_exceptions.dart';
import '../bridge/support/mapping.dart';
import '../controller/diagnostic_calls.dart';
import 'package:ubaa_app/platform.dart'
    show LocalDiagnostics, DiagnosticOperation;
import 'authenticated_session.dart';

/// 将 Core 下发的认证交互原因码映射为面向用户的中文文案。
String formatAuthInteractionReason(String? reason) {
  final raw = reason?.trim() ?? '';
  if (raw.isEmpty) return '需要重新验证账号';
  return switch (raw) {
    'l0b_captcha_required' => '校园网统一身份认证需要完成验证码校验，请重新验证',
    'l0b_invalid_credentials' => '已保存的登录凭据已失效，请重新输入密码',
    'l0b_declined' => '未启用自动续登或未保存密码，请手动重新验证',
    'l0b_keystore_unavailable' => '无法读取已保存密码，请重新验证或稍后重试',
    'l0b_timeout' => '自动续登超时，请重新验证账号',
    'l0b_missing_username' => '缺少账号信息，请重新验证登录',
    'l0b_login_failed' => '自动续登失败，请重新验证账号',
    'needs_interaction' => '登录状态已失效，请重新验证账号',
    'account_invalidated' => '当前账号状态已变更，请重新登录',
    _ => raw,
  };
}

UserSummary? mergeSessionUserSummary({
  String? dataId,
  required String? activeUsername,
  UserSummary? base,
  UserSummary? override,
  PortalProfile? identity,
}) {
  final username =
      bridgeNonBlank(activeUsername) ??
      bridgeNonBlank(base?.username) ??
      bridgeNonBlank(override?.username);
  if (username == null) return null;
  return UserSummary(
    username: username,
    displayName:
        bridgeNonBlank(override?.displayName) ??
        bridgeNonBlank(base?.displayName),
    department:
        bridgeNonBlank(identity?.department) ??
        bridgeNonBlank(override?.department) ??
        bridgeNonBlank(base?.department),
    schoolId:
        bridgeNonBlank(override?.schoolId) ?? bridgeNonBlank(base?.schoolId),
    email: bridgeNonBlank(override?.email) ?? bridgeNonBlank(base?.email),
    phone: bridgeNonBlank(override?.phone) ?? bridgeNonBlank(base?.phone),
    idCardTypeName:
        bridgeNonBlank(identity?.identity) ??
        bridgeNonBlank(override?.idCardTypeName) ??
        bridgeNonBlank(base?.idCardTypeName),
    accountScope:
        dataId ??
        bridgeNonBlank(override?.accountScope) ??
        bridgeNonBlank(base?.accountScope),
    profileEvidence: override?.profileEvidence ?? base?.profileEvidence,
    profileRoute: override?.profileRoute ?? base?.profileRoute,
    profileNotice: override?.profileNotice ?? base?.profileNotice,
  );
}

// 首次准备和恢复后补跑都须核对原代次。过期的句柄必须立即取消。
Future<SigninScanHandle> _prepareCheckedScan(
  BridgeSessionClient client,
  Future<void> Function() check,
) async {
  final handle = await client.prepareSigninScan();
  try {
    await check();
    return handle;
  } on Object {
    handle.cancel();
    rethrow;
  }
}

/// 准备扫码签到；若冷启后缺少 iBUAA 原生会话，尝试用已保存凭据静默重认证后重试一次。
Future<SigninScanHandle> prepareSigninScanWithRecovery({
  required AuthenticatedSession scope,
  required LocalAccountStore accounts,
  required LocalDiagnostics diagnostics,
  required bool Function() isCurrent,
}) async {
  final snapshot = scope.sessionEpoch;
  final revision = scope.authGeneration;
  final client = scope.client;

  Future<void> check({bool restoring = false}) async {
    if (!isCurrent() ||
        scope.authGeneration != revision ||
        accounts.sessionEpoch != snapshot ||
        (restoring && !scope.autoLoginAllowed)) {
      throw const BackendException(UbaaErrorCode.operationConflict);
    }
  }

  final watch = Stopwatch()..start();
  String? original;
  var operation = DiagnosticOperation.writePrepare;
  try {
    try {
      await check();
      return await _prepareCheckedScan(client, check);
    } on BackendException catch (error, stack) {
      if (error.code == UbaaErrorCode.operationConflict) rethrow;
      await check();
      original = diagnostics
          .capture(
            operation,
            error,
            stack,
            write: WriteOperation.signinCommitScan,
            elapsed: watch.elapsed,
          )
          .issueId;
      if (!(error.diagnostic?.isIbuaaNativeSessionUnavailable ?? false) ||
          !scope.autoLoginAllowed) {
        throw error.withIssueId(original);
      }
      operation = DiagnosticOperation.reauthentication;
      watch.reset();
      final password = await accounts.schoolPassword(scope.account.id);
      await check(restoring: true);
      if (password == null || password.isEmpty) {
        throw error.withIssueId(original);
      }
      try {
        await client.reauthenticateIbuaa(scope.account.username, password);
      } on BackendException catch (reauthError) {
        if (reauthError.code == UbaaErrorCode.invalidCredentials &&
            isCurrent() &&
            scope.authGeneration == revision &&
            accounts.sessionEpoch == snapshot) {
          await scope.rejectPassword(attempted: password);
        }
        rethrow;
      }
      await check(restoring: true);
      operation = DiagnosticOperation.writePrepare;
      return await _prepareCheckedScan(client, check);
    }
  } on Object catch (error, stack) {
    if (error is BackendException &&
        (error.code == UbaaErrorCode.operationConflict ||
            error.issueId != null)) {
      rethrow;
    }
    // 恢复或补跑失败的迟到错误也不能写入下一代的诊断。
    await check();
    final issue = diagnostics.capture(
      operation,
      error,
      stack,
      write: WriteOperation.signinCommitScan,
      elapsed: watch.elapsed,
      relatedIssueId: original,
    );
    if (error is BackendException) {
      Error.throwWithStackTrace(error.withIssueId(issue.issueId), stack);
    }
    Error.throwWithStackTrace(issue, stack);
  }
}

Future<void> replyL0bCredentialRequest({
  required AuthenticatedSession scope,
  required LocalAccountStore accounts,
  required String requestId,
  required bool Function() isCurrent,
}) async {
  final client = scope.client;
  final snapshot = scope.sessionEpoch;
  final revision = scope.authGeneration;
  try {
    final password = scope.autoLoginAllowed
        ? await accounts.schoolPassword(scope.account.id)
        : null;
    if (!isCurrent()) return;
    if (password == null ||
        password.isEmpty ||
        scope.authGeneration != revision ||
        accounts.sessionEpoch != snapshot ||
        !scope.autoLoginAllowed) {
      client.declineL0bCredential(requestId);
    } else {
      client.supplyL0bCredential(requestId, password);
    }
  } on Object {
    if (isCurrent()) client.declineL0bCredentialTransient(requestId);
  }
}
