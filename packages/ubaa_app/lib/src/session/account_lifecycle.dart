import 'dart:io';
import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';

import '../bridge/bridge_exceptions.dart';

typedef AccountActivation = ({
  LocalAccount account,
  Uint8List key,
  SharedAccountBinding? binding,
});

extension SessionAccountKey on LocalAccountStore {
  Future<Uint8List> sessionKey(
    LocalAccount account,
    LocalAccountSnapshot? snapshot,
  ) {
    final accounts = this;
    if (accounts is DesktopAccountStore) {
      if (snapshot == null || snapshot.state.account?.id != account.id) {
        throw const LocalAccountConflict();
      }
      return accounts.boundCacheKey(snapshot);
    }
    return cacheKey(account);
  }
}

final class AccountLifecycle {
  const AccountLifecycle({
    required this.directory,
    required this.store,
    required this.vault,
    required this.useNativeAgenda,
  });

  final String directory;
  final LocalAccountStore? store;
  final CredentialVault? vault;
  final bool useNativeAgenda;

  Future<bool> clearRejectedReauthCredential(
    LoginInput attempt,
    Object error, {
    required LocalAccountSnapshot? snapshot,
    required bool Function() isCurrent,
  }) async {
    final credentials = vault;
    if (credentials == null ||
        !credentials.isAvailable ||
        error is! BackendException ||
        error.code != UbaaErrorCode.invalidCredentials) {
      return false;
    }
    final accounts = store;
    Future<bool> removeMatchingCredential() async {
      if (accounts is SecureLocalAccountStore &&
          (snapshot == null ||
              !await accounts.validate(
                snapshot,
                requireRestore: false,
                authoritative: true,
              ))) {
        return false;
      }
      final saved = await credentials.read();
      if (!isCurrent() ||
          saved == null ||
          _fold(saved.username.trim()) != _fold(attempt.username.trim()) ||
          saved.password != attempt.password) {
        return false;
      }
      await credentials.clearForAccountTransition();
      return true;
    }

    try {
      if (accounts is DesktopAccountStore) {
        if (snapshot == null || !isCurrent()) return false;
        return await accounts.clearRejected(
          snapshot,
          attempt.username,
          attempt.password,
        );
      }
      return accounts is SecureLocalAccountStore
          ? await accounts.materials.coordinate(removeMatchingCredential)
          : await removeMatchingCredential();
    } on Object {
      // 保留学校返回的认证错误，供用户重新输入密码。
      return false;
    }
  }

  /// 核对学校返回的身份，再切换本机账号及恢复许可。
  Future<T> completeLoginAndActivate<T>(
    LoginInput input,
    UserSummary? profile,
    Future<T> Function(AccountActivation) activate, {
    Future<void> Function()? confirmIdentity,
    LocalAccountSnapshot? previous,
  }) async {
    final username = _matchingLoginUsername(profile, input.username);
    if (store != null && username == null) _rejectIdentity(profile);
    final account = await _retain(
      input,
      username ?? input.username.trim(),
      previous: previous,
      confirmIdentity: confirmIdentity,
    );
    final (identity, binding) = account;
    final key =
        await store?.sessionKey(identity, binding?.snapshot) ?? Uint8List(32);
    try {
      await _setExistingAgendaActive(identity, binding, active: true);
      return await activate((account: identity, key: key, binding: binding));
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  Future<SharedAccountBinding?> completeInPlaceReauth(
    LoginInput input,
    UserSummary? profile,
    LocalAccount account,
    LocalAccountSnapshot? previous,
  ) async {
    if (_matchingLoginUsername(profile, account.username) == null) {
      _rejectIdentity(profile);
    }
    final (_, binding) = await _retain(
      input,
      account.username,
      previous: previous,
    );
    return binding;
  }

  Future<(LocalAccount, SharedAccountBinding?)> _retain(
    LoginInput input,
    String username, {
    LocalAccountSnapshot? previous,
    Future<void> Function()? confirmIdentity,
  }) async {
    final accounts = store;
    if (accounts is DesktopAccountStore) {
      await confirmIdentity?.call();
      final binding = await accounts.login(
        username: username,
        password: input.password,
        remember: input.rememberPassword,
        autoLogin: input.autoLogin,
        previous: previous,
        checkPrevious: previous != null || confirmIdentity != null,
      );
      return (binding.account, binding);
    }
    Future<(LocalAccount, SharedAccountBinding?)> update() async {
      if (accounts is SecureLocalAccountStore &&
          (previous != null || confirmIdentity != null)) {
        final current = previous == null
            ? await accounts.capture() == null
            : await accounts.validate(previous, requireRestore: false);
        if (!current) throw const LocalAccountConflict();
      }
      await confirmIdentity?.call();
      final credentials = vault;
      if (credentials != null) {
        if (input.rememberPassword && input.password.isNotEmpty) {
          await credentials.saveForAccountTransition(
            Credential(
              username: username,
              password: input.password,
              autoLogin: input.autoLogin,
            ),
          );
        } else if (!input.rememberPassword ||
            _fold((await credentials.read())?.username ?? '') !=
                _fold(username)) {
          await credentials.clearForAccountTransition();
        }
      }
      final state = await accounts?.retain(
        username,
        retainSession: input.rememberPassword,
      );
      final binding = accounts is SecureLocalAccountStore
          ? await accounts.bindSnapshot(
              (await accounts.capture())!,
              requireRestore: false,
            )
          : null;
      return (
        state?.account ?? LocalAccount(id: username, username: username),
        binding,
      );
    }

    return accounts is SecureLocalAccountStore
        ? accounts.materials.coordinate(update)
        : update();
  }

  /// 撤销一次本机代次，并用该代次完成各项清理。
  Future<void> logoutAccount({
    required LocalAccount? account,
    required LocalAccountSnapshot? snapshot,
    required bool clearAccount,
    required Future<void> Function(SharedAccountBinding?) logout,
    Future<void> Function()? onMaterialClearFailure,
  }) async {
    final accounts = store;
    SharedAccountBinding? revoked;
    (Object, StackTrace)? failure;
    Future<bool> attempt(Future<void> Function() action) async {
      try {
        await action();
        return true;
      } on Object catch (error, stack) {
        // 代次冲突优先于普通清理错误，宿主不能再按旧账号或别名删除偏好。
        if (clearAccount && error is LocalAccountConflict) rethrow;
        failure ??= (error, stack);
        return false;
      }
    }

    if (accounts is AccountStateStore) {
      try {
        revoked =
            accounts is SecureLocalAccountStore &&
                clearAccount &&
                onMaterialClearFailure != null
            ? await _revokeForClear(accounts, snapshot, onMaterialClearFailure)
            : await accounts.revokeBinding(snapshot);
      } on LocalAccountConflict {
        if (clearAccount) rethrow;
        return;
      }
    } else {
      await attempt(() async => accounts?.signOut());
    }

    if (account != null) {
      await attempt(
        () => _setExistingAgendaActive(account, revoked, active: false),
      );
    }
    await attempt(() => logout(revoked));
    if (clearAccount && account != null) {
      Future<void> clear() async {
        if (revoked != null) await revoked.validate();
        final deleted = await attempt(
          () => deleteAccountSqliteFiles(directory, account.id),
        );
        final credentialsCleared = await attempt(
          () async => vault?.clearForAccountTransition(),
        );
        var keyResetFailed = false;
        if (deleted) {
          keyResetFailed = !await attempt(
            () async => accounts?.resetAccountCacheKey(account.id),
          );
        }
        // 安全存储写入失败可能阻止下一次材料事务。仍在已核实的撤销代次内完成偏好清理。
        if ((!credentialsCleared || keyResetFailed) &&
            onMaterialClearFailure != null) {
          await attempt(onMaterialClearFailure);
        }
      }

      if (accounts is DesktopAccountStore) {
        final cleared = await attempt(
          () => accounts.clearLocal(revoked!, account.id),
        );
        if (!cleared && onMaterialClearFailure != null) {
          await revoked!.validate();
          await attempt(onMaterialClearFailure);
        }
      } else if (accounts is SecureLocalAccountStore) {
        await accounts.materials.coordinate(clear);
      } else {
        await clear();
      }
    }
    if (failure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
  }

  // 索引写入失败也要保留原有的偏好清理能力，但只在锁内仍可核实原账号时执行。
  Future<SharedAccountBinding> _revokeForClear(
    SecureLocalAccountStore accounts,
    LocalAccountSnapshot? snapshot,
    Future<void> Function() clearPreferences,
  ) => accounts.materials.coordinate(() async {
    try {
      return await accounts.revokeBinding(snapshot);
    } on LocalAccountConflict {
      rethrow;
    } on SecureMaterialException {
      if (snapshot != null &&
          await accounts.validate(
            snapshot,
            requireRestore: false,
            authoritative: true,
          )) {
        await clearPreferences();
      }
      rethrow;
    }
  });

  Future<void> _setExistingAgendaActive(
    LocalAccount account,
    SharedAccountBinding? binding, {
    required bool active,
  }) async {
    if (!useNativeAgenda ||
        !await File('$directory/agenda/${account.id}.sqlite').exists()) {
      return;
    }
    final scope = binding == null ? null : await captureNativeAccount(binding);
    try {
      final agenda = scope == null
          ? await BridgeAgendaStore.open(
              configDir: directory,
              accountId: account.id,
            )
          : await BridgeAgendaStore.openShared(
              configDir: directory,
              accountId: account.id,
              scope: scope,
            );
      try {
        await (active ? agenda.activate() : agenda.deactivate());
      } finally {
        agenda.dispose();
      }
    } finally {
      scope?.dispose();
    }
  }
}

Future<BridgeSharedAccount> captureNativeAccount(
  SharedAccountBinding binding,
) => BridgeSharedAccount.capture(
  directory: binding.directory,
  generation: BigInt.from(binding.generation),
  retainSession: binding.snapshot.state.canRestore,
);

String? _matchingLoginUsername(UserSummary? profile, String requested) {
  final expected = _fold(requested.trim());
  if (expected.isEmpty) return null;
  for (final value in [profile?.username, profile?.schoolId]) {
    if (value != null && _fold(value.trim()) == expected) return value.trim();
  }
  return null;
}

String _fold(String value) =>
    value.replaceAllMapped(RegExp('[A-Z]'), (match) => match[0]!.toLowerCase());

Never _rejectIdentity(UserSummary? profile) => throw BackendException(
  UbaaErrorCode.authenticationRequired,
  authStage: AuthFailureStage.identityValidation,
  authReason: profile == null
      ? AuthFailureReason.identityResponseInvalid
      : AuthFailureReason.identityMismatch,
);

/// 清除账号数据时删除业务缓存、AI 历史和 SQLite 附属文件，保留自建日程库。
Future<void> deleteAccountSqliteFiles(
  String directory,
  String accountId,
) async {
  if (directory.trim().isEmpty ||
      !RegExp(r'^[0-9a-f]{32}$').hasMatch(accountId)) {
    return;
  }
  (Object, StackTrace)? failure;
  for (final folder in const ['business-cache', 'ai']) {
    for (final suffix in const ['', '-journal', '-wal', '-shm']) {
      final file = File('$directory/$folder/$accountId.sqlite$suffix');
      try {
        if (await FileSystemEntity.type(file.path) !=
            FileSystemEntityType.notFound) {
          await file.delete();
        }
      } on Object catch (error, stack) {
        failure ??= (error, stack);
      }
    }
  }
  if (failure case (final error, final stack)) {
    Error.throwWithStackTrace(error, stack);
  }
}
