import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/platform.dart';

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
  final directory = await _material(bridge.configDirectory);
  useDesktopConfigDirectory(directory);
  final recovery = await _material(bridge.reconcile)
      ? MaterialTransactionRecovery.reconciled
      : null;
  await _material(bridge.probe);
  final accounts = _DesktopAccounts(
    bridge,
    await _material(bridge.coordinationDirectory),
  );
  return SessionPlatformCapabilities(
    credentialVault: _Credentials(accounts),
    accountStore: accounts,
    materialRecovery: recovery,
  );
}

final class _DesktopAccounts extends DesktopAccountStore {
  _DesktopAccounts(this.bridge, this.coordinationDirectory);
  @override
  final String coordinationDirectory;
  final BridgeDesktopAccounts bridge;

  int expected(LocalAccountSnapshot snapshot) => generationOf(snapshot);

  LocalAccountSnapshot _snapshot(BridgeDesktopState value) => snapshotOf(
    LocalAccountState(
      account: value.id == null
          ? null
          : LocalAccount(id: value.id!, username: value.username!),
      canRestore: value.canRestore,
      generation: value.revision,
      mailRevision: value.mailRevision,
      campusPreference: value.campusPreference,
    ),
  );

  @override
  Future<LocalAccountSnapshot?> capture() async {
    final current = await _material(bridge.capture);
    return current == null ? null : _snapshot(current);
  }

  @override
  Future<LocalAccountState?> read() async => (await capture())?.state;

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
            ? (checkPrevious ? 0 : null)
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
  }) async => (await login(
    username: username,
    password: '',
    remember: retainSession,
    autoLogin: false,
    previous: await capture(),
    checkPrevious: true,
  )).snapshot.state;

  @override
  Future<SharedAccountBinding> revokeBinding(
    LocalAccountSnapshot? snapshot,
  ) async {
    final state = await _material(
      () => bridge.revoke(expected: snapshot == null ? 0 : expected(snapshot)),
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
  Future<void> removeAccount(String accountId) async {
    final snapshot = await capture();
    if (snapshot?.state.owner?.id != accountId)
      throw const LocalAccountConflict();
    await clearLocal(await revokeBinding(snapshot), accountId);
  }

  BridgeAccountMaterial _slot(AccountMaterial slot) => switch (slot) {
    AccountMaterial.profiles => BridgeAccountMaterial.profiles,
    AccountMaterial.enabled => BridgeAccountMaterial.enabled,
    AccountMaterial.mail => BridgeAccountMaterial.mail,
  };

  @override
  Future<String?> readMaterial(
    LocalAccountSnapshot snapshot,
    AccountMaterial slot,
  ) => _material(
    () => bridge.readMaterial(expected: expected(snapshot), slot: _slot(slot)),
  );

  @override
  Future<void> writeMaterial(
    LocalAccountSnapshot snapshot,
    AccountMaterial slot,
    String? previous,
    String? value,
  ) => _material(
    () => bridge.writeMaterial(
      expected: expected(snapshot),
      slot: _slot(slot),
      previous: previous,
      value: value,
    ),
  );
  @override
  Future<CampusPreference> saveCampus(
    LocalAccountSnapshot snapshot,
    CampusPreference value, {
    bool migrate = false,
  }) => _material(
    () => bridge.saveCampus(
      expected: expected(snapshot),
      value: value,
      migrate: migrate,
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

  Future<Credential?> _load(int? restore) async {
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
