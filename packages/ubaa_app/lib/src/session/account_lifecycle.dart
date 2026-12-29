import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/shared_accounts.dart';

import '../bridge/bridge_exceptions.dart';

final class AccountSwitchCancelled implements Exception {
  const AccountSwitchCancelled();
}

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
    if (accounts is DesktopAccountStore && snapshot != null) {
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
      if (accounts is DesktopAccountStore) {
        return snapshot != null &&
            isCurrent() &&
            await accounts.clearRejected(
              snapshot,
              attempt.username,
              attempt.password,
            );
      }
      if (accounts is LocalAccountStateStore &&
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
      return accounts is LocalAccountStateStore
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
    Future<bool> Function()? confirmSwitch,
    Future<void> Function(LocalAccount)? clearPreferences,
    LocalAccountSnapshot? previous,
    bool captured = false,
  }) async {
    final accounts = store;
    if (!captured && accounts is AccountStateStore) {
      previous = await accounts.capture();
    }
    final old = previous?.state.owner;
    final verified = _matchingLoginUsername(profile, input.username);
    if (accounts != null && verified == null) _rejectIdentity(profile);
    final same =
        old != null && _matchingLoginUsername(profile, old.username) != null;
    final username = same ? old.username : verified ?? input.username.trim();
    if (old != null && !same && accounts is AccountStateStore) {
      if (await confirmSwitch?.call() != true) {
        throw const AccountSwitchCancelled();
      }
      final revoked = await accounts.revokeBinding(previous);
      await _clear(old, revoked);
      previous = await accounts.capture();
      if (previous?.state.revision != revoked.generation + 1 ||
          previous?.state.owner != null) {
        throw const LocalAccountConflict();
      }
      await clearPreferences?.call(old);
    }
    String? adoptDataId;
    if (previous == null && accounts is LocalAccountStateStore) {
      final orphanId = await _findOrphanAgendaDataId();
      if (orphanId != null) {
        final ownerAccount = await _readBusinessSessionAccount();
        final matchesOwner =
            ownerAccount != null &&
            (_fold(ownerAccount) == _fold(username) ||
                _matchingLoginUsername(profile, ownerAccount) != null);
        if (matchesOwner) {
          adoptDataId = orphanId;
        } else {
          if (await confirmSwitch?.call() != true) {
            throw const AccountSwitchCancelled();
          }
          await deleteAccountSqliteFiles(directory, orphanId);
          await clearPreferences?.call(
            LocalAccount(id: orphanId, username: ownerAccount ?? orphanId),
          );
        }
      }
    }
    final account = await _retain(
      input,
      username,
      previous: previous,
      adoptDataId: adoptDataId,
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
    String? adoptDataId,
  }) async {
    final accounts = store;
    if (accounts is DesktopAccountStore) {
      final binding = await accounts.login(
        username: username,
        password: input.password,
        remember: input.rememberPassword,
        autoLogin: input.autoLogin,
        previous: previous,
        checkPrevious: true,
      );
      return (binding.account, binding);
    }
    Future<(LocalAccount, SharedAccountBinding?)> update() async {
      if (accounts is LocalAccountStateStore) {
        final current = previous == null
            ? await accounts.capture() == null
            : await accounts.validate(previous, requireRestore: false);
        if (!current) throw const LocalAccountConflict();
      }

      Future<void> saveCredential() async {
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
      }

      final LocalAccountState? state;
      if (accounts is LocalAccountStateStore) {
        state = await accounts.activate(
          username,
          retainSession: input.rememberPassword,
          saveCredential: saveCredential,
          adoptDataId: adoptDataId,
          directory: directory,
        );
      } else {
        await saveCredential();
        state = await accounts?.retain(
          username,
          retainSession: input.rememberPassword,
        );
      }
      final binding = accounts is LocalAccountStateStore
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

    return accounts is LocalAccountStateStore
        ? accounts.materials.coordinate(update)
        : update();
  }

  /// 撤销一次本机代次，并用该代次完成各项清理。
  Future<void> logoutAccount({
    required LocalAccount? account,
    required LocalAccountSnapshot? snapshot,
    required bool clearAccount,
    required Future<void> Function(SharedAccountBinding?) logout,
    Future<void> Function()? drain,
    Future<bool> Function()? deactivateAgenda,
    Future<void> Function()? beforeClear,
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
            accounts is LocalAccountStateStore &&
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

    if (drain != null) await attempt(drain);
    if (account != null) {
      var deactivatedOpenHandle = false;
      if (deactivateAgenda != null) {
        await attempt(() async {
          deactivatedOpenHandle = await deactivateAgenda();
        });
      }
      if (!deactivatedOpenHandle) {
        await attempt(
          () => _setExistingAgendaActive(account, revoked, active: false),
        );
      }
    }
    await attempt(() => logout(revoked));
    if (beforeClear != null) await attempt(beforeClear);
    if (clearAccount && account != null) {
      final cleared = await attempt(() => _clear(account, revoked));
      if (!cleared && onMaterialClearFailure != null) {
        await attempt(onMaterialClearFailure);
      }
    }
    if (failure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
  }

  Future<void> _clear(
    LocalAccount account,
    SharedAccountBinding? revoked,
  ) async {
    final accounts = store;
    if (accounts is DesktopAccountStore) {
      await accounts.clearLocal(revoked!, account.id);
    } else if (accounts is LocalAccountStateStore) {
      await accounts.materials.coordinate(() async {
        await revoked!.validate();
        if (vault is! PlatformCredentialVault) {
          await vault?.clearForAccountTransition();
        }
        await accounts.clear(
          account.id,
          directory: directory,
          expected: revoked.snapshot,
        );
      });
    } else {
      await deleteAccountSqliteFiles(directory, account.id);
      await vault?.clearForAccountTransition();
      await accounts?.removeAccount(account.id);
    }
  }

  // 索引写入失败也要保留原有的偏好清理能力，但只在锁内仍可核实原账号时执行。
  Future<SharedAccountBinding> _revokeForClear(
    LocalAccountStateStore accounts,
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
    final authority = binding?.directory;
    final agenda = authority == null
        ? await BridgeAgendaStore.open(
            configDir: directory,
            accountId: account.id,
          )
        : await BridgeAgendaStore.openDesktop(
            configDir: directory,
            accountId: account.id,
            directory: authority,
            generation: binding!.generation,
          );
    try {
      await (active ? agenda.activate() : agenda.deactivate());
    } finally {
      agenda.dispose();
    }
  }

  Future<String?> _findOrphanAgendaDataId() async {
    final agendaDir = Directory('$directory/agenda');
    if (!await agendaDir.exists()) return null;
    final pattern = RegExp(r'^([0-9a-f]{32})\.sqlite$');
    final matches = <String>[];
    await for (final entity in agendaDir.list(followLinks: false)) {
      if (entity is! File) continue;
      final segments = entity.uri.pathSegments;
      final name = segments.isEmpty ? '' : segments.last;
      final match = pattern.firstMatch(name);
      if (match != null) {
        matches.add(match.group(1)!);
        if (matches.length > 1) return null;
      }
    }
    return matches.length == 1 ? matches.single : null;
  }

  Future<String?> _readBusinessSessionAccount() async {
    final file = File('$directory/business_session.json');
    try {
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map &&
          decoded['schema'] == 2 &&
          decoded['account'] is String) {
        final value = (decoded['account'] as String).trim();
        return value.isEmpty ? null : value;
      }
    } on Object {
      // 会话文件缺失或损坏按归属未知处理，绝不静默接管明文日程库。
    }
    return null;
  }
}

String? _matchingLoginUsername(UserSummary? profile, String requested) {
  final expected = _fold(requested.trim());
  if (expected.isEmpty) return null;
  for (final value in [profile?.username, profile?.schoolId]) {
    if (value != null && _fold(value.trim()) == expected) {
      final schoolId = profile?.schoolId?.trim();
      return schoolId != null && schoolId.isNotEmpty ? schoolId : value.trim();
    }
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
