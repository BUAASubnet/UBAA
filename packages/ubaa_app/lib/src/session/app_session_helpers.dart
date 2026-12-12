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
import 'account_lifecycle.dart';
import 'account_scope_state.dart';

const CacheUsageSummary emptyCacheUsageSummary = CacheUsageSummary(
  accountId: '',
  entryCount: 0,
  contentBytes: 0,
  databaseBytes: 0,
  reusableBytes: 0,
  softLimitBytes: 0,
  hardLimitBytes: 0,
);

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
  if (store is! SecureLocalAccountStore) return null;
  final snapshot = await store.capture();
  if (snapshot == null || snapshot.state.account?.id != account.id) {
    throw const LocalAccountConflict();
  }
  return store.bindSnapshot(snapshot);
}

/// 绑定共享账号代次、诊断身份与原生会话票据。
Future<void> bindSessionSharedAccountAndIbuaa({
  required BridgeSessionClient client,
  required SharedAccountBinding? binding,
  String? username,
  List<int>? cacheKey,
  BridgeAppService? appService,
}) async {
  if (binding != null && client is LiveBridgeSessionClient) {
    final native = await captureNativeAccount(binding);
    try {
      await client.bindSharedAccount(
        native,
        expectedUsername: binding.account.username,
      );
    } on Object {
      native.dispose();
      rethrow;
    }
    appService?.bindAccount(
      scope: native,
      expectedUsername: binding.account.username,
    );
  }
  if (cacheKey == null || username == null) return;
  final keyCopy = Uint8List.fromList(cacheKey);
  try {
    await client.bindIbuaaTicketKey(accountId: username, key: keyCopy);
  } finally {
    keyCopy.fillRange(0, keyCopy.length, 0);
  }
}

/// 准备扫码签到；若冷启后缺少 iBUAA 原生会话，尝试用已保存凭据静默重认证后重试一次。
Future<SigninScanHandle> prepareSigninScanWithRecovery({
  required BridgeSessionClient client,
  required CredentialVault? vault,
  required String expectedUsername,
  required bool autoLoginAllowed,
  required LocalDiagnostics diagnostics,
  required bool Function() isCurrent,
}) async {
  final watch = Stopwatch()..start();
  String? original;
  var operation = DiagnosticOperation.writePrepare;
  try {
    try {
      return await client.prepareSigninScan();
    } on BackendException catch (error, stack) {
      if (!isCurrent()) rethrow;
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
          !autoLoginAllowed ||
          vault == null ||
          !vault.isAvailable) {
        throw error.withIssueId(original);
      }
      operation = DiagnosticOperation.reauthentication;
      watch.reset();
      final saved = await vault.read();
      if (!isCurrent() ||
          saved == null ||
          !saved.autoLogin ||
          saved.password.isEmpty ||
          saved.username.trim().toLowerCase() !=
              expectedUsername.trim().toLowerCase()) {
        throw error.withIssueId(original);
      }
      await client.reauthenticateIbuaa(saved.username, saved.password);
      if (!isCurrent()) {
        throw const BackendException(UbaaErrorCode.operationConflict);
      }
      operation = DiagnosticOperation.writePrepare;
      return await client.prepareSigninScan();
    }
  } on Object catch (error, stack) {
    if (!isCurrent() || error is BackendException && error.issueId != null) {
      rethrow;
    }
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
  required AccountSessionScope scope,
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
    final saved = await vault.read();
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

    // 平台取钥可能跨越其他进程的同号重登。仅在原代次的材料锁内同步回填，不等待网络。
    if (accounts is SecureLocalAccountStore) {
      if (snapshot == null) throw const LocalAccountConflict();
      await accounts.commitIfCurrent(snapshot, deliver);
    } else {
      deliver();
    }
  } on Object {
    if (isCurrent()) client.declineL0bCredential(requestId);
  }
}
