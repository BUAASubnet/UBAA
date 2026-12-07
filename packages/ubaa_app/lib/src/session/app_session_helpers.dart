import 'dart:io';
import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';

import '../bridge/bridge_adapter.dart';
import '../bridge/bridge_exceptions.dart';
import '../bridge/support/mapping.dart';
import '../controller/error_mapper.dart';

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

Future<void> persistLoginCredentials({
  required CredentialVault? vault,
  required LoginInput input,
  required String username,
}) async {
  if (vault == null) return;
  if (input.rememberPassword) {
    await vault.save(
      Credential(
        username: username,
        password: input.password,
        autoLogin: input.autoLogin,
      ),
    );
    return;
  }
  try {
    await vault.clear();
  } on Object {}
}

Future<(LocalAccount, Uint8List)> retainLoginAccount({
  required LocalAccountStore? store,
  required String username,
}) async {
  var account = LocalAccount(id: username, username: username);
  if (store != null) {
    final retained = await store.retain(username, retainSession: true);
    account = retained.account ?? account;
    final cacheKey = await store.cacheKey(account);
    return (account, cacheKey);
  }
  return (account, Uint8List(32));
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

/// 绑定共享账号代次守卫、AppService 账号上下文与 iBUAA 原生会话票据密钥。
Future<LocalAccountSnapshot?> bindSessionSharedAccountAndIbuaa({
  required BridgeSessionClient client,
  required LocalAccountStore? store,
  required LocalAccount account,
  required List<int> cacheKey,
  BridgeAppService? appService,
}) async {
  LocalAccountSnapshot? capturedSnapshot;
  if (store is SecureLocalAccountStore) {
    try {
      final snapshot = await store.capture();
      if (snapshot != null && snapshot.state.account?.id == account.id) {
        final binding = await store.bindSnapshot(
          snapshot,
          requireRestore: false,
        );
        final native = await BridgeSharedAccount.capture(
          directory: binding.directory,
          generation: BigInt.from(binding.generation),
          retainSession: binding.snapshot.state.canRestore,
        );
        var adopted = false;
        try {
          await client.bindSharedAccount(
            native,
            expectedUsername: account.username,
          );
          adopted = true;
          appService?.bindAccount(
            scope: native,
            expectedUsername: account.username,
          );
          capturedSnapshot = snapshot;
        } finally {
          if (!adopted) native.dispose();
        }
      }
    } on Object {
      // 测试假客户端或无共享目录场景降级，不阻断正常打开。
    }
  }
  final keyCopy = Uint8List.fromList(cacheKey);
  try {
    await client.bindIbuaaTicketKey(accountId: account.username, key: keyCopy);
  } on Object {
    // 票据绑定失败不阻断冷启动，扫码时会走原生重认证兜底。
  } finally {
    keyCopy.fillRange(0, keyCopy.length, 0);
  }
  return capturedSnapshot;
}

/// 退出前撤销共享账号代次并在必要时向 Core 传入撤销守卫。
Future<void> revokeAndLogoutSharedAccount({
  required BridgeSessionClient client,
  required LocalAccountStore? store,
  required LocalAccountSnapshot? snapshot,
  BridgeAppService? appService,
}) async {
  appService?.clearAccount();
  BridgeSharedAccount? revokedScope;
  if (store is SecureLocalAccountStore && snapshot != null) {
    try {
      final revoked = await store.revokeBinding(snapshot);
      revokedScope = await BridgeSharedAccount.capture(
        directory: revoked.directory,
        generation: BigInt.from(revoked.generation),
        retainSession: false,
      );
    } on Object {
      revokedScope = null;
    }
  }
  try {
    await client.logout(sharedScope: revokedScope);
  } finally {
    revokedScope?.dispose();
  }
}

/// 准备扫码签到；若冷启后缺少 iBUAA 原生会话，尝试用已保存凭据静默重认证后重试一次。
Future<SigninScanHandle> prepareSigninScanWithRecovery({
  required BridgeSessionClient client,
  required CredentialVault? vault,
  required String expectedUsername,
  required bool autoLoginAllowed,
}) async {
  try {
    return await client.prepareSigninScan();
  } on BackendException catch (error) {
    if (!(error.diagnostic?.isIbuaaNativeSessionUnavailable ?? false) ||
        !autoLoginAllowed ||
        vault == null ||
        !vault.isAvailable) {
      rethrow;
    }
    final saved = await vault.read();
    if (saved == null ||
        !saved.autoLogin ||
        saved.password.isEmpty ||
        saved.username.trim().toLowerCase() !=
            expectedUsername.trim().toLowerCase()) {
      rethrow;
    }
    await client.reauthenticateIbuaa(saved.username, saved.password);
    return client.prepareSigninScan();
  }
}

/// 退出并清除本地数据时删除对应账号的加密业务缓存库与日程库文件（含 journal/wal/shm）。
Future<void> deleteAccountSqliteFiles(
  String configDir,
  String accountId,
) async {
  final normalized = accountId.trim().toLowerCase();
  if (configDir.trim().isEmpty ||
      !RegExp(r'^[0-9a-f]{32}$').hasMatch(normalized)) {
    return;
  }
  for (final folder in const <String>['business-cache', 'agenda']) {
    for (final suffix in const <String>['', '-journal', '-wal', '-shm']) {
      final file = File('$configDir/$folder/$normalized.sqlite$suffix');
      try {
        if (file.existsSync()) {
          await file.delete();
        }
      } on Object {}
    }
  }
}

Future<void> replyL0bCredentialRequest({
  required BridgeSessionClient client,
  required CredentialVault? vault,
  required String expectedUsername,
  required String requestId,
  required bool autoLoginAllowed,
  required bool Function() isCurrent,
}) async {
  if (!autoLoginAllowed || vault == null || !vault.isAvailable) {
    client.declineL0bCredential(requestId);
    return;
  }
  try {
    final saved = await vault.read();
    if (!isCurrent()) return;
    if (saved != null &&
        saved.isUsable &&
        saved.autoLogin &&
        saved.username.trim() == expectedUsername.trim()) {
      client.supplyL0bCredential(requestId, saved.password);
    } else {
      client.declineL0bCredential(requestId);
    }
  } on Object {
    if (isCurrent()) client.declineL0bCredential(requestId);
  }
}
