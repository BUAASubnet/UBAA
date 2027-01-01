import 'dart:convert';

import 'account_state.dart';
import 'material/secure_material_core.dart';

/// 账号级同步主密钥（RVK）在系统安全存储中的本机缓存。
///
/// 绝不写入 `SharedPreferences`、SQLite 或日志；
/// 账号退出、换号、清除本机数据或显式锁定保险库时必须立即删除。
final class SyncVaultKeyStore {
  SyncVaultKeyStore(SecureMaterialStore materials, this.accountId)
    : _accounts = LocalAccountStateStore(materials);

  SyncVaultKeyStore.fromSnapshot(this._accounts, LocalAccountSnapshot snapshot)
    : accountId = snapshot.state.account!.id,
      _owner = snapshot;

  SyncVaultKeyStore.fromBinding(SharedAccountBinding binding)
    : this.fromSnapshot(binding.accounts, binding.snapshot);

  final AccountStateStore _accounts;
  final String accountId;
  LocalAccountSnapshot? _owner;

  static String storageKey(String accountId) =>
      LocalAccountStateStore.syncRvkKey(accountId);

  @override
  String toString() => 'SyncVaultKeyStore([REDACTED])';

  Future<T> _access<T>(Future<T> Function(LocalAccountSnapshot) action) {
    Future<T> run() async {
      final current = await _accounts.capture();
      if (current == null || current.state.account?.id != accountId) {
        throw const LocalAccountConflict();
      }
      final previous = _owner;
      if (previous != null &&
          previous.state.generation != current.state.generation) {
        throw const LocalAccountConflict();
      }
      _owner = current;
      return action(current);
    }

    final accounts = _accounts;
    return accounts is LocalAccountStateStore
        ? accounts.materials.coordinate(run)
        : run();
  }

  SecureMaterialStore _materials() {
    final accounts = _accounts;
    if (accounts is LocalAccountStateStore) return accounts.materials;
    throw const SecureMaterialException();
  }

  String get _key => storageKey(accountId);

  static String _validateRvkBase64(String rvkBase64) {
    final trimmed = rvkBase64.trim();
    if (trimmed.isEmpty) throw const SecureMaterialException();
    try {
      final bytes = base64Decode(trimmed);
      if (bytes.length != 32) {
        throw const SecureMaterialException();
      }
    } on FormatException {
      throw const SecureMaterialException();
    }
    return trimmed;
  }

  Future<String?> read() => _access((_) async {
    final raw = await _materials().read(_key);
    if (raw == null) return null;
    return _validateRvkBase64(raw);
  });

  Future<void> write(String rvkBase64) => _access((_) async {
    final validated = _validateRvkBase64(rvkBase64);
    await _materials().write(_key, validated);
  });

  Future<void> clear() => _access((_) async {
    await _materials().delete(_key);
  });
}
