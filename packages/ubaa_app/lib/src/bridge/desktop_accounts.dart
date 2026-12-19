import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

Future<T> _material<T>(Future<T> Function() operation) async {
  try {
    return await operation();
  } on BridgeError catch (error) {
    if (error.code == BridgeErrorCode.operationConflict) {
      throw const LocalAccountConflict();
    }
    if (error.code == BridgeErrorCode.parseError) {
      throw const MaterialTransactionUnrecoverable();
    }
    throw const SecureMaterialException();
  }
}

Future<SessionPlatformCapabilities> desktopSessionCapabilities({
  BridgeDesktopAccounts? backend,
}) async {
  final bridge =
      backend ??
      await _material<BridgeDesktopAccounts>(BridgeDesktopAccounts.open);
  useDesktopConfigDirectory(await _material(bridge.configDirectory));
  final recovery = switch (await _material(bridge.reconcile)) {
    null => null,
    true => MaterialTransactionRecovery.reset,
    false => MaterialTransactionRecovery.reconciled,
  };
  try {
    await _material(bridge.probe);
  } on SecureMaterialException {
    bridge.dispose();
    return SessionPlatformCapabilities(
      credentialVault: CredentialVault.noop(),
      materialRecovery: recovery,
    );
  }
  final accounts = _DesktopAccounts(bridge);
  return SessionPlatformCapabilities(
    credentialVault: _Credentials(accounts),
    accountStore: accounts,
    materialRecovery: recovery,
  );
}

final class _DesktopAccounts extends DesktopAccountStore {
  _DesktopAccounts(this.bridge);
  final BridgeDesktopAccounts bridge;

  BigInt expected(LocalAccountSnapshot snapshot) =>
      BigInt.from(generationOf(snapshot));

  LocalAccountSnapshot _snapshot(BridgeDesktopState value) => snapshotOf(
    LocalAccountState(
      account: value.id == null
          ? null
          : LocalAccount(id: value.id!, username: value.username!),
      canRestore: value.canRestore,
      generation: value.generation.toInt(),
    ),
    value.continuity.toInt(),
  );

  @override
  Future<LocalAccountSnapshot?> capture() async {
    final current = await _material(bridge.capture);
    return current == null ? null : _snapshot(current);
  }

  @override
  Future<LocalAccountState?> read() async => (await capture())?.state;

  @override
  Future<LocalAccountSnapshot> refreshIfCurrent(
    LocalAccountSnapshot snapshot,
  ) async => _snapshot(
    await _material(() => bridge.refresh(expected: expected(snapshot))),
  );

  Future<BridgeDesktopState?> _bind(
    LocalAccountSnapshot snapshot,
    bool requireRestore,
  ) async {
    final state = snapshot.state;
    if (requireRestore && !state.canRestore) return null;
    return _material(
      () => bridge.bind(
        expected: expected(snapshot),
        id: state.account?.id,
        username: state.account?.username,
        canRestore: state.canRestore,
      ),
    );
  }

  @override
  Future<bool> validate(
    LocalAccountSnapshot snapshot, {
    bool requireRestore = true,
    bool authoritative = false,
  }) async => await _bind(snapshot, requireRestore) != null;

  @override
  Future<SharedAccountBinding> bindSnapshot(
    LocalAccountSnapshot snapshot, {
    bool requireRestore = true,
  }) async {
    final current = await _bind(snapshot, requireRestore);
    if (current == null || current.id == null) {
      throw const LocalAccountConflict();
    }
    return bindingOf(snapshot, current.directory);
  }

  @override
  Future<SharedAccountBinding> login({
    required String username,
    required String password,
    required bool remember,
    required bool autoLogin,
    required LocalAccountSnapshot? previous,
    required bool checkPrevious,
  }) async {
    final state = await _material(
      () => bridge.login(
        expected: previous == null
            ? (checkPrevious ? BigInt.zero : null)
            : expected(previous),
        credential: BridgeDesktopCredential(
          username: username,
          password: password,
          autoLogin: autoLogin,
        ),
        remember: remember,
      ),
    );
    return bindingOf(_snapshot(state), state.directory);
  }

  @override
  Future<LocalAccountState> retain(
    String username, {
    required bool retainSession,
  }) async => _snapshot(
    await _material(
      () => bridge.retain(username: username, retainSession: retainSession),
    ),
  ).state;

  @override
  Future<SharedAccountBinding> revokeBinding(
    LocalAccountSnapshot? snapshot,
  ) async {
    final state = await _material(
      () => bridge.revoke(
        expected: snapshot == null ? BigInt.zero : expected(snapshot),
      ),
    );
    return bindingOf(_snapshot(state), state.directory, revoked: true);
  }

  @override
  Future<void> signOut() async {
    await _material(bridge.revoke);
  }

  @override
  Future<bool> clearRejected(
    LocalAccountSnapshot snapshot,
    String username,
    String password,
  ) => _material(
    () => bridge.clearRejected(
      expected: expected(snapshot),
      username: username,
      password: password,
    ),
  );

  @override
  Future<void> clearLocal(SharedAccountBinding revoked, String accountId) =>
      _material(
        () => bridge.clearLocal(
          expected: expected(revoked.snapshot),
          id: accountId,
        ),
      );

  @override
  Future<Uint8List> cacheKey(LocalAccount account) => _material(
    () => bridge.cacheKey(id: account.id, username: account.username),
  );

  @override
  Future<Uint8List> boundCacheKey(LocalAccountSnapshot snapshot) {
    final account = snapshot.state.account!;
    return _material(
      () => bridge.cacheKey(
        id: account.id,
        username: account.username,
        expected: expected(snapshot),
      ),
    );
  }

  @override
  Future<void> resetAccountCacheKey(String accountId) =>
      _material(() => bridge.resetKey(id: accountId, remove: false));

  @override
  Future<void> removeAccount(String accountId) =>
      _material(() => bridge.resetKey(id: accountId, remove: true));

  BridgeAssistantSlot _slot(AssistantMaterial slot) => switch (slot) {
    AssistantMaterial.profiles => BridgeAssistantSlot.profiles,
    AssistantMaterial.enabled => BridgeAssistantSlot.enabled,
    AssistantMaterial.syncCode => BridgeAssistantSlot.sync_,
  };

  @override
  Future<String?> readAssistant(
    LocalAccountSnapshot snapshot,
    AssistantMaterial slot,
  ) => _material(
    () => bridge.readAssistant(expected: expected(snapshot), slot: _slot(slot)),
  );

  @override
  Future<void> writeAssistant(
    LocalAccountSnapshot snapshot,
    AssistantMaterial slot,
    String? previous,
    String value,
  ) => _material(
    () => bridge.writeAssistant(
      expected: expected(snapshot),
      slot: _slot(slot),
      previous: previous,
      value: value,
    ),
  );
}

final class _Credentials extends CredentialVault {
  _Credentials(this.accounts);
  final _DesktopAccounts accounts;
  @override
  bool get isAvailable => true;

  Future<T> _request<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on BridgeError {
      throw const CredentialVaultException(
        CredentialVaultErrorCode.storageFailure,
      );
    }
  }

  Future<Credential?> _load(BigInt? restore) async {
    final value = await _request(
      () => accounts.bridge.credential(restore: restore),
    );
    return value == null
        ? null
        : Credential(
            username: value.username,
            password: value.password,
            autoLogin: value.autoLogin,
          );
  }

  @override
  Future<Credential?> load() => _load(null);

  @override
  Future<Credential?> readForRestore(LocalAccountSnapshot? snapshot) async =>
      snapshot == null || !snapshot.state.canRestore
      ? null
      : _load(accounts.expected(snapshot));

  @override
  Future<void> save(Credential credential) async {
    CredentialVault.validate(credential);
    await _request(
      () => accounts.bridge.replaceCredential(
        value: BridgeDesktopCredential(
          username: credential.username,
          password: credential.password,
          autoLogin: credential.autoLogin,
        ),
      ),
    );
  }

  @override
  Future<void> clear() => _request(() => accounts.bridge.replaceCredential());
}
