import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';

import '../bridge/bridge_adapter.dart';
import '../bridge/bridge_exceptions.dart';
import '../bridge/live_bridge_adapter.dart';
import '../bridge/support/mapping.dart';
import '../controller/error_mapper.dart';
import '../controller/diagnostic_calls.dart';
import 'package:ubaa_platform/ubaa_platform.dart'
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
    'l0b_timeout' => '自动续登超时，请重新验证账号',
    'l0b_missing_username' => '缺少账号信息，请重新验证登录',
    'l0b_login_failed' => '自动续登失败，请重新验证账号',
    'needs_interaction' => '登录状态已失效，请重新验证账号',
    'account_invalidated' => '当前账号状态已变更，请重新登录',
    _ => raw,
  };
}

UiError resolveLoginFailureUiError(BridgeLoginOutcome outcome) {
  final err = outcome.routes
      .map((r) => r.error)
      .whereType<BridgeSafeError>()
      .firstOrNull;
  return err == null
      ? UbaaErrorMapper.fromCode(UbaaErrorCode.authenticationRequired)
      : UbaaErrorMapper.fromCode(
          UbaaErrorCode.values.firstWhere(
            (c) => c.wireName == err.code || c.name == err.code,
            orElse: () => UbaaErrorCode.authenticationRequired,
          ),
        );
}

UserSummary? mergeSessionUserSummary({
  String? dataId,
  required String? activeUsername,
  UserSummary? base,
  UserSummary? override,
  PortalIdentity? identity,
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

Future<SharedAccountBinding?> captureStoredAccount(
  LocalAccountStore store,
  LocalAccount account,
) async {
  if (store is! AccountStateStore) return null;
  final snapshot = await store.capture();
  if (snapshot == null || snapshot.state.account?.id != account.id) {
    throw const LocalAccountConflict();
  }
  return store.bindSnapshot(snapshot);
}

/// 绑定本机账号代次、诊断身份与原生会话票据。
Future<void> bindSessionSharedAccountAndIbuaa({
  required BridgeSessionClient client,
  required SharedAccountBinding? binding,
  String? username,
  List<int>? cacheKey,
  BridgeAppService? appService,
}) async {
  if (binding != null) {
    final accounts = binding.accounts;
    if (accounts is LocalAccountStateStore) {
      await accounts.materials.coordinate(() async {
        await binding.validate();
        client.bindAccountGeneration(
          generation: binding.generation,
          retainSession: binding.snapshot.state.canRestore,
          expectedUsername: binding.account.username,
        );
        accounts.materials.revokeAuthorization = () async {
          client.revokeAccountGeneration();
        };
      });
    } else {
      await binding.validate();
      client.bindAccountGeneration(
        generation: binding.generation,
        retainSession: binding.snapshot.state.canRestore,
        expectedUsername: binding.account.username,
      );
    }
    if (client is LiveBridgeSessionClient) {
      appService?.bindAccount(
        client: client.agentClient,
        expectedUsername: binding.account.username,
      );
    }
  }
  if (cacheKey == null || username == null) return;
  final keyCopy = Uint8List.fromList(cacheKey);
  try {
    await client.bindIbuaaTicketKey(accountId: username, key: keyCopy);
  } finally {
    keyCopy.fillRange(0, keyCopy.length, 0);
  }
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
  required LocalAccountStore? accounts,
  required CredentialVault? vault,
  required LocalDiagnostics diagnostics,
  required bool Function() isCurrent,
}) async {
  final snapshot = scope.sharedSnapshot;
  final client = scope.client;

  // 原地重认证会复用客户端，另一进程也可能推进同号代次。只在本机校验期间持有材料锁。
  Future<void> check({bool restoring = false}) async {
    if (accounts is AccountStateStore &&
        (snapshot == null ||
            !await accounts.validate(
              snapshot,
              requireRestore: restoring,
              authoritative: true,
            ))) {
      throw const BackendException(UbaaErrorCode.operationConflict);
    }
    if (!isCurrent() ||
        !identical(scope.sharedSnapshot, snapshot) ||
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
          !scope.autoLoginAllowed ||
          vault == null ||
          !vault.isAvailable) {
        throw error.withIssueId(original);
      }
      operation = DiagnosticOperation.reauthentication;
      watch.reset();
      final saved = await vault.readForRestore(snapshot);
      await check(restoring: true);
      if (saved == null ||
          !saved.autoLogin ||
          saved.password.isEmpty ||
          saved.username.trim().toLowerCase() !=
              scope.account.username.trim().toLowerCase()) {
        throw error.withIssueId(original);
      }
      await client.reauthenticateIbuaa(saved.username, saved.password);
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
  required LocalAccountStore? accounts,
  required CredentialVault? vault,
  required String requestId,
  required bool Function() isCurrent,
}) async {
  final client = scope.client;
  final snapshot = scope.sharedSnapshot;
  if (!scope.autoLoginAllowed || vault == null || !vault.isAvailable) {
    client.declineL0bCredential(requestId);
    return;
  }
  try {
    final saved = await vault.readForRestore(snapshot);
    if (!isCurrent()) return;
    if (saved == null ||
        !saved.isUsable ||
        !saved.autoLogin ||
        saved.username.trim() != scope.account.username.trim()) {
      client.declineL0bCredential(requestId);
      return;
    }
    void deliver() {
      if (!isCurrent()) return;
      if (scope.autoLoginAllowed && identical(scope.sharedSnapshot, snapshot)) {
        client.supplyL0bCredential(requestId, saved.password);
      } else {
        client.declineL0bCredential(requestId);
      }
    }

    // 平台取钥可能跨越其他进程的同号重登，回填前再次核对原代次。
    if (accounts is AccountStateStore) {
      if (snapshot == null) throw const LocalAccountConflict();
      await accounts.commitIfCurrent(snapshot, deliver);
    } else {
      deliver();
    }
  } on Object {
    if (isCurrent()) client.declineL0bCredential(requestId);
  }
}
