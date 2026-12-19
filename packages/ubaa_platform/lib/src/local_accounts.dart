import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:meta/meta.dart';

import 'material/material_coordination.dart';
import 'material/secure_material_core.dart';

/// 随机内部别名与已核实的账号；只保存在系统安全材料层。
final class LocalAccount {
  const LocalAccount({required this.id, required this.username});
  final String id;
  final String username;
  @override
  String toString() => 'LocalAccount([REDACTED])';
}

/// 首页启动所需的最小本机状态，不包含密码、Cookie 或业务正文。
final class LocalAccountState {
  const LocalAccountState({
    required this.account,
    required this.canRestore,
    required this.generation,
  });
  final LocalAccount? account;
  final bool canRestore;
  final int generation;
  @override
  String toString() =>
      'LocalAccountState(canRestore: $canRestore, generation: $generation)';
}

/// 同一材料域共用的本机账号索引；不得将业务快照保存在这里。
abstract interface class LocalAccountStore {
  Future<LocalAccountState?> read();
  Future<LocalAccountState> retain(
    String username, {
    required bool retainSession,
  });
  Future<Uint8List> cacheKey(LocalAccount account);
  Future<void> signOut();
  Future<void> removeAccount(String accountId);
  Future<void> resetAccountCacheKey(String accountId);
}

enum MaterialTransactionRecovery { reconciled, reset }

abstract class AccountStateStore implements LocalAccountStore {
  bool get isAvailable;
  Future<LocalAccountSnapshot?> capture();
  Future<SharedAccountBinding> bindSnapshot(
    LocalAccountSnapshot snapshot, {
    bool requireRestore = true,
  });
  Future<bool> validate(
    LocalAccountSnapshot snapshot, {
    bool requireRestore = true,
    bool authoritative = false,
  });
  Future<LocalAccountSnapshot> recoverySuccessor(LocalAccountSnapshot snapshot);
  Future<LocalAccountSnapshot> refreshIfCurrent(LocalAccountSnapshot snapshot);
  Future<SharedAccountBinding> revokeBinding(LocalAccountSnapshot? snapshot);
  Future<LocalAccountState> revokeIfCurrent(
    LocalAccountSnapshot snapshot,
  ) async => (await revokeBinding(snapshot)).snapshot.state;
  Future<void> commitIfCurrent(
    LocalAccountSnapshot snapshot,
    void Function() commit, {
    bool requireRestore = true,
  });
}

enum AssistantMaterial { profiles, enabled, syncCode }

abstract class DesktopAccountStore extends AccountStateStore {
  @override
  bool get isAvailable => true;

  @protected
  LocalAccountSnapshot snapshotOf(LocalAccountState state, int continuity) =>
      LocalAccountSnapshot._(this, state, continuity);

  @protected
  SharedAccountBinding bindingOf(
    LocalAccountSnapshot snapshot,
    String directory, {
    bool revoked = false,
  }) =>
      SharedAccountBinding._(this, snapshot, directory, isRevocation: revoked);

  @protected
  int generationOf(LocalAccountSnapshot snapshot) {
    if (!identical(snapshot._owner, this)) throw const LocalAccountConflict();
    return snapshot.state.generation;
  }

  @override
  Future<LocalAccountSnapshot> recoverySuccessor(
    LocalAccountSnapshot snapshot,
  ) async {
    final current = await capture();
    if (current == null ||
        !current.state.canRestore ||
        current._continuity != snapshot._continuity ||
        current.state.generation < generationOf(snapshot) ||
        current.state.account?.id != snapshot.state.account?.id ||
        current.state.account?.username != snapshot.state.account?.username) {
      throw const LocalAccountConflict();
    }
    return current;
  }

  @override
  Future<void> commitIfCurrent(
    LocalAccountSnapshot snapshot,
    void Function() commit, {
    bool requireRestore = true,
  }) async {
    if (!await validate(snapshot, requireRestore: requireRestore)) {
      throw const LocalAccountConflict();
    }
    commit();
  }

  Future<SharedAccountBinding> login({
    required String username,
    required String password,
    required bool remember,
    required bool autoLogin,
    required LocalAccountSnapshot? previous,
    required bool checkPrevious,
  });
  Future<bool> clearRejected(
    LocalAccountSnapshot snapshot,
    String username,
    String password,
  );
  Future<void> clearLocal(SharedAccountBinding revoked, String accountId);
  Future<Uint8List> boundCacheKey(LocalAccountSnapshot snapshot);
  Future<String?> readAssistant(
    LocalAccountSnapshot snapshot,
    AssistantMaterial slot,
  );
  Future<void> writeAssistant(
    LocalAccountSnapshot snapshot,
    AssistantMaterial slot,
    String? previous,
    String value,
  );
}

/// 持久代次快照只能由安全索引捕获；不接受文件或命令参数构造身份。
final class LocalAccountSnapshot {
  LocalAccountSnapshot._(this._owner, this.state, this._continuity);
  final int _continuity;
  final Object _owner;
  final LocalAccountState state;
  @override
  String toString() => 'LocalAccountSnapshot(generation: ${state.generation})';
}

/// 只能从安全索引捕获的本机版本，不能从裸 alias 或用户名构造。
final class SharedAccountBinding {
  SharedAccountBinding._(
    this.accounts,
    this.snapshot,
    this.directory, {
    this.isRevocation = false,
  });
  final AccountStateStore accounts;
  final LocalAccountSnapshot snapshot;
  final String directory;
  final bool isRevocation;
  int get generation => snapshot.state.generation;
  LocalAccount get account => snapshot.state.account!;
  Future<void> validate() async {
    if (!await accounts.validate(snapshot, requireRestore: false)) {
      throw const LocalAccountConflict();
    }
  }

  Future<void> commit(void Function() deliver) =>
      accounts.commitIfCurrent(snapshot, deliver, requireRestore: false);
  @override
  String toString() => 'SharedAccountBinding([REDACTED])';
}

final class LocalAccountConflict extends SecureMaterialException {
  const LocalAccountConflict();
  @override
  String toString() => '本机账号状态已变化';
}

/// 安全索引与随机缓存密钥分开保存；失去密钥不生成替代密钥覆盖旧数据。
final class SecureLocalAccountStore extends AccountStateStore {
  SecureLocalAccountStore(this.materials);
  final SecureMaterialStore materials;
  @override
  bool get isAvailable => materials.isAvailable;
  static const _indexKey = 'account-index.v1';
  static final _caches = Expando<_AccountStoreCache>();

  static String aiProfilesKey(String accountId) => 'ai-profiles.v1.$accountId';

  static String aiEnabledKey(String accountId) => 'ai-enabled.v1.$accountId';

  static String aiSyncKey(String accountId) => 'ai-sync.v1.$accountId';

  Future<void> _deleteAssistantSecrets(String accountId) async {
    for (final key in [
      aiEnabledKey(accountId),
      aiSyncKey(accountId),
      'mcp-grant.v1.$accountId',
    ]) {
      if (await materials.read(key) != null) await materials.delete(key);
    }
  }

  _AccountStoreCache get _cache => _caches[materials] ??= _AccountStoreCache();

  Future<T> _serial<T>(Future<T> Function() action) =>
      materials.coordinate(action);

  /// 仅供平台启动入口在能力探测前调用。
  Future<MaterialTransactionRecovery?> reconcileForStartup() async {
    _cache.clear();
    try {
      final result = await materials.reconcileForStartup((mutation) async {
        if (mutation == MaterialMutation.probe) {
          return MaterialTransactionRecovery.reconciled;
        }
        final raw = await materials.read(_indexKey);
        final published = await materials.coordinator
            .readGenerationForReconciliation();
        if (raw == null || raw.length > 65536 || published == null) {
          throw const MaterialTransactionUnrecoverable();
        }
        final _AccountIndex index;
        try {
          index = _AccountIndex.decode(jsonDecode(raw));
        } on FormatException {
          throw const MaterialTransactionUnrecoverable();
        } on SecureMaterialException {
          throw const MaterialTransactionUnrecoverable();
        }
        final canResume = mutation == MaterialMutation.save;
        final resumingReset =
            mutation == MaterialMutation.remove && index.resetPending;
        var consistent = index.generation == published;
        final presentKeys = <String>[];
        for (final account in index.accounts) {
          final name = 'cache-key.${account.id}';
          final encoded = await materials.read(name);
          if (encoded == null) {
            if (!index.pendingCacheKeys.contains(account.id)) {
              consistent = false;
            }
          } else {
            presentKeys.add(name);
            if (canResume) {
              try {
                final key = _decodeCacheKey(encoded);
                key.fillRange(0, key.length, 0);
              } on SecureMaterialException {
                consistent = false;
              }
            }
          }
        }
        if (canResume && consistent) {
          return MaterialTransactionRecovery.reconciled;
        }
        if (resumingReset && consistent && index.accounts.isEmpty) {
          return MaterialTransactionRecovery.reset;
        }
        if (!resumingReset || index.generation < published) {
          index.generation = max(index.generation, published);
          if (index.generation == 0x7fffffffffffffff) {
            throw const MaterialTransactionUnrecoverable();
          }
          index.resetPending = true;
          await _revoke(index);
        } else if (index.generation > published) {
          // 上次已保存撤销索引，尚未发布代次。
          await materials.coordinator.publishAccountGeneration(
            index.generation,
          );
        }
        for (final account in index.accounts) {
          final key = aiProfilesKey(account.id);
          if (await materials.read(key) != null) await materials.delete(key);
          await _deleteAssistantSecrets(account.id);
        }
        for (final key in presentKeys) {
          await materials.delete(key);
        }
        // 删除全部成功后才清空索引，保留代次供下一次登录接续。
        index.accounts.clear();
        index.pendingCacheKeys.clear();
        index.activeId = null;
        await _writeIndex(index, mutation: MaterialMutation.remove);
        return MaterialTransactionRecovery.reset;
      });
      _cache.clear();
      return result;
    } on Object {
      _cache.clear();
      rethrow;
    }
  }

  /// 仅捕获本机状态，不签发已核实的 Core 身份或学校写资格。
  @override
  Future<LocalAccountSnapshot?> capture() => _serial(() async {
    final index = await _load();
    return index == null
        ? null
        : LocalAccountSnapshot._(materials, index.state, index.continuity);
  });

  /// 在权威索引事务内捕获本机撤销版本，不签发学校身份。
  @override
  Future<SharedAccountBinding> bindSnapshot(
    LocalAccountSnapshot snapshot, {
    bool requireRestore = true,
  }) => _serial(() async {
    final index = await _load();
    if (!_matches(index, snapshot, requireRestore) ||
        snapshot.state.account == null) {
      throw const LocalAccountConflict();
    }
    final directory = await materials.coordinator.accountGenerationDirectory(
      snapshot.state.generation,
    );
    _cache.set(index, directory: directory);
    return SharedAccountBinding._(this, snapshot, directory);
  });

  bool _matches(
    _AccountIndex? index,
    LocalAccountSnapshot snapshot,
    bool requireRestore,
  ) =>
      identical(snapshot._owner, materials) &&
      index != null &&
      index.generation == snapshot.state.generation &&
      index.state.account?.id == snapshot.state.account?.id &&
      index.canRestore == snapshot.state.canRestore &&
      (!requireRestore || index.state.canRestore);

  @override
  Future<bool> validate(
    LocalAccountSnapshot snapshot, {
    bool requireRestore = true,
    bool authoritative = false,
  }) {
    if (!authoritative) {
      final cached = _fastReadCachedIndex();
      if (cached != null) {
        return Future.value(_matches(cached, snapshot, requireRestore));
      }
    }
    return _serial(
      () async => _matches(await _load(), snapshot, requireRestore),
    );
  }

  /// 只延续已允许恢复的同一账号；失效快照不能开启许可或切换账号。
  @override
  Future<LocalAccountSnapshot> refreshIfCurrent(
    LocalAccountSnapshot snapshot,
  ) => _serial(() async {
    final index = await _load();
    if (!_matches(index, snapshot, true)) throw const LocalAccountConflict();
    index!.advance();
    await _save(index);
    return LocalAccountSnapshot._(materials, index.state, index.continuity);
  });

  /// 仅恢复发布产生的同一连续身份可以续接；显式登录和退出永久撤销旧快照。
  @override
  Future<LocalAccountSnapshot> recoverySuccessor(
    LocalAccountSnapshot snapshot,
  ) => _serial(() async {
    final index = await _load();
    if (!identical(snapshot._owner, materials) ||
        index == null ||
        !index.state.canRestore ||
        index.continuity != snapshot._continuity ||
        index.generation < snapshot.state.generation ||
        index.state.account?.id != snapshot.state.account?.id ||
        index.state.account?.username != snapshot.state.account?.username) {
      throw const LocalAccountConflict();
    }
    return LocalAccountSnapshot._(materials, index.state, index.continuity);
  });

  /// 结果交付的短提交边界；回调同步执行，不允许在材料锁内进行网络或管道等待。
  @override
  Future<void> commitIfCurrent(
    LocalAccountSnapshot snapshot,
    void Function() commit, {
    bool requireRestore = true,
  }) => _serial(() async {
    if (!_matches(await _load(), snapshot, requireRestore)) {
      throw const LocalAccountConflict();
    }
    commit();
  });

  /// 显式退出只撤销原快照，返回本次撤销所属的固定版本供受限清理。
  @override
  Future<SharedAccountBinding> revokeBinding(LocalAccountSnapshot? snapshot) =>
      _serial(() async {
        final current = await _load();
        if (snapshot == null
            ? current != null
            : !_matches(current, snapshot, false)) {
          throw const LocalAccountConflict();
        }
        final index = current ?? _AccountIndex();
        await _revoke(index);
        final revoked = LocalAccountSnapshot._(
          materials,
          index.state,
          index.continuity,
        );
        final directory = await materials.coordinator
            .accountGenerationDirectory(index.generation);
        _cache.set(index, directory: directory);
        return SharedAccountBinding._(
          this,
          revoked,
          directory,
          isRevocation: true,
        );
      });

  @override
  Future<LocalAccountState> revokeIfCurrent(LocalAccountSnapshot snapshot) =>
      _serial(() async {
        final index = await _load();
        if (!_matches(index, snapshot, false)) {
          throw const LocalAccountConflict();
        }
        await _revoke(index!);
        return index.state;
      });

  @override
  Future<LocalAccountState?> read() {
    final cached = _fastReadCachedIndex();
    if (cached != null) return Future.value(cached.state);
    return _serial(() async => (await _load())?.state);
  }

  /// 仅供显式登录验证身份后的宿主调用。恢复流程使用代次条件接口。
  @override
  Future<LocalAccountState> retain(
    String username, {
    required bool retainSession,
  }) => _serial(() async {
    final normalized = username.trim();
    if (normalized.isEmpty || normalized.length > 128) {
      throw const SecureMaterialException();
    }
    final index = await _load() ?? _AccountIndex();
    LocalAccount? account;
    for (final known in index.accounts) {
      if (known.username == normalized) {
        account = known;
        break;
      }
    }
    if (account == null) {
      if (index.accounts.length >= 16) throw const SecureMaterialException();
      final random = Random.secure();
      final id = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      account = LocalAccount(id: id, username: normalized);
      index.accounts.add(account);
      index.pendingCacheKeys.add(id);
    }
    index.activeId = account.id;
    index.canRestore = retainSession;
    index.advanceIdentity();
    await _save(index);
    return index.state;
  });

  @override
  Future<Uint8List> cacheKey(LocalAccount account) => _serial(() async {
    final index = await _load();
    if (index == null ||
        !index.accounts.any(
          (item) => item.id == account.id && item.username == account.username,
        )) {
      throw const SecureMaterialException();
    }
    if (!index.pendingCacheKeys.contains(account.id)) return _readKey(account);
    // 只有索引明确登记为从未打开缓存的新别名可以首次建密钥。
    // 先前写密钥后索引保存失败时，复用该密钥，避免覆盖已写材料。
    final encoded = await materials.read('cache-key.${account.id}');
    final key = encoded == null
        ? Uint8List.fromList(
            List.generate(32, (_) => Random.secure().nextInt(256)),
          )
        : await _readKey(account);
    try {
      if (encoded == null) {
        await materials.write('cache-key.${account.id}', base64Encode(key));
      }
      index.pendingCacheKeys.remove(account.id);
      await _save(index);
      return key;
    } on Object {
      key.fillRange(0, key.length, 0);
      rethrow;
    }
  });

  @override
  Future<void> signOut() =>
      _serial(() async => _revoke(await _load() ?? _AccountIndex()));

  Future<void> _revoke(_AccountIndex index) async {
    index.canRestore = false;
    index.advanceIdentity();
    await _save(index, mutation: MaterialMutation.remove);
  }

  /// 先持久关闭恢复，再删除密钥；失败时保留禁止恢复状态并返回错误。
  /// 调用方必须先删除业务缓存和 AI 历史库，再调用此方法。
  @override
  Future<void> removeAccount(String accountId) => _serial(() async {
    final index = await _load() ?? _AccountIndex();
    if (!_AccountIndex.validId(accountId)) {
      throw const SecureMaterialException();
    }
    await _revoke(index);
    await materials.delete(aiProfilesKey(accountId));
    await _deleteAssistantSecrets(accountId);
    await materials.delete('cache-key.$accountId');
    index.accounts.removeWhere((item) => item.id == accountId);
    index.pendingCacheKeys.remove(accountId);
    if (index.activeId == accountId) index.activeId = null;
    await _save(index, mutation: MaterialMutation.remove);
  });

  /// 业务库和 AI 历史库删除后清除助手开关、模型配置、助手同步密钥与 MCP 许可、轮换缓存密钥，保留日程别名和当前撤销代次。
  @override
  Future<void> resetAccountCacheKey(String accountId) => _serial(() async {
    final index = await _load();
    if (index == null ||
        index.canRestore ||
        !index.accounts.any((account) => account.id == accountId)) {
      throw const LocalAccountConflict();
    }
    await materials.delete(aiProfilesKey(accountId));
    await _deleteAssistantSecrets(accountId);
    await materials.delete('cache-key.$accountId');
    index.pendingCacheKeys.add(accountId);
    await _writeIndex(index, mutation: MaterialMutation.remove);
    _cache.clear();
  });

  Future<Uint8List> _readKey(LocalAccount account) async {
    try {
      final encoded = await materials.read('cache-key.${account.id}');
      if (encoded == null) throw const SecureMaterialException();
      return _decodeCacheKey(encoded);
    } on Object {
      throw const SecureMaterialException();
    }
  }

  Uint8List _decodeCacheKey(String encoded) {
    if (encoded.length > 65536) throw const SecureMaterialException();
    try {
      final key = base64Decode(encoded);
      if (key.length == 32) return key;
      key.fillRange(0, key.length, 0);
    } on FormatException {
      throw const SecureMaterialException();
    }
    throw const SecureMaterialException();
  }

  _AccountIndex? _fastReadCachedIndex() {
    final cache = _cache;
    final cached = cache.index;
    final directory = cache.directory;
    if (cached == null || directory == null || cached.generation < 1) {
      return null;
    }
    try {
      final txFile = File('$directory/transaction.v1');
      final genFile = File('$directory/account-generation.v1');
      if (txFile.readAsStringSync() != 'UBAA1:C') return null;
      if (genFile.readAsStringSync() != 'UBAA1:${cached.generation}') {
        return null;
      }
      // 二次核对提交标志，防止并发跨进程写事务恰好在这两读之间介入。
      if (txFile.readAsStringSync() != 'UBAA1:C') return null;
      return cached.clone();
    } on Object {
      return null;
    }
  }

  Future<_AccountIndex?> _load() async {
    try {
      final raw = await materials.read(_indexKey);
      if (raw == null) {
        _cache.set(null);
        return null;
      }
      // 普通事务以 C 为前提，下次写入索引时可以丢弃本次撤销的恢复记录。
      final loaded = _AccountIndex.decode(jsonDecode(raw))
        ..resetPending = false;
      _cache.set(loaded);
      return loaded.clone();
    } on Object {
      _cache.clear();
      throw const SecureMaterialException();
    }
  }

  Future<void> _save(
    _AccountIndex index, {
    MaterialMutation mutation = MaterialMutation.save,
  }) async {
    try {
      await _writeIndex(index, mutation: mutation);
      await materials.coordinator.publishAccountGeneration(index.generation);
      final directory =
          _cache.directory ??
          await materials.coordinator.accountGenerationDirectory(
            index.generation,
          );
      _cache.set(index, directory: directory);
    } on Object {
      _cache.clear();
      rethrow;
    }
  }

  Future<void> _writeIndex(
    _AccountIndex index, {
    MaterialMutation mutation = MaterialMutation.save,
  }) => materials.write(
    _indexKey,
    jsonEncode({
      'version': 3,
      'continuity': index.continuity,
      'generation': index.generation,
      'activeId': index.activeId,
      'canRestore': index.canRestore,
      if (index.resetPending) 'resetPending': true,
      'accounts': [
        for (final account in index.accounts)
          {
            'id': account.id,
            'username': account.username,
            'cacheKeyPending': index.pendingCacheKeys.contains(account.id),
          },
      ],
    }),
    mutation: mutation,
  );
}

class _AccountStoreCache {
  _AccountIndex? index;
  String? directory;

  void set(_AccountIndex? next, {String? directory}) {
    index = next?.clone();
    if (directory != null) this.directory = directory;
  }

  void clear() {
    index = null;
    directory = null;
  }
}

class _AccountIndex {
  final accounts = <LocalAccount>[];
  final pendingCacheKeys = <String>{};
  String? activeId;
  bool canRestore = false;
  bool resetPending = false;
  int generation = 0;
  int continuity = 0;

  _AccountIndex clone() {
    final copy = _AccountIndex()
      ..activeId = activeId
      ..canRestore = canRestore
      ..resetPending = resetPending
      ..generation = generation
      ..continuity = continuity;
    copy.accounts.addAll(accounts);
    copy.pendingCacheKeys.addAll(pendingCacheKeys);
    return copy;
  }

  void advanceIdentity() {
    advance();
    continuity = generation;
  }

  void advance() {
    if (generation == 0x7fffffffffffffff) throw const SecureMaterialException();
    generation++;
  }

  static bool validId(String value) =>
      RegExp(r'^[a-f0-9]{32}$').hasMatch(value);
  LocalAccountState get state {
    LocalAccount? active;
    for (final account in accounts) {
      if (account.id == activeId) active = account;
    }
    return LocalAccountState(
      account: active,
      canRestore: canRestore && active != null,
      generation: generation,
    );
  }

  static _AccountIndex decode(dynamic value) {
    if (value is! Map<String, dynamic> ||
        (value['version'] != 1 &&
            value['version'] != 2 &&
            value['version'] != 3) ||
        value['generation'] is! int ||
        (value['generation'] as int) < 0 ||
        value['canRestore'] is! bool ||
        (value['version'] == 3 &&
            (value['continuity'] is! int ||
                (value['continuity'] as int) < 0 ||
                (value['continuity'] as int) > (value['generation'] as int))) ||
        value['accounts'] is! List ||
        (value['accounts'] as List).length > 16 ||
        (value['activeId'] != null && value['activeId'] is! String)) {
      throw const SecureMaterialException();
    }
    final index = _AccountIndex()
      ..generation = value['generation'] as int
      ..continuity =
          (value['version'] == 3 ? value['continuity'] : value['generation'])
              as int
      ..canRestore = value['canRestore'] as bool
      ..resetPending = value['resetPending'] == true
      ..activeId = value['activeId'] as String?;
    if (value.containsKey('resetPending') &&
        (value['version'] != 3 ||
            !index.resetPending ||
            index.canRestore ||
            index.generation == 0 ||
            index.continuity != index.generation)) {
      throw const SecureMaterialException();
    }
    for (final item in value['accounts'] as List) {
      if (item is! Map<String, dynamic> ||
          (value['version'] != 1 && item['cacheKeyPending'] is! bool) ||
          item['id'] is! String ||
          !validId(item['id'] as String) ||
          item['username'] is! String ||
          (item['username'] as String).trim().isEmpty ||
          (item['username'] as String).length > 128 ||
          index.accounts.any(
            (old) => old.id == item['id'] || old.username == item['username'],
          )) {
        throw const SecureMaterialException();
      }
      if (value['version'] != 1 && item['cacheKeyPending'] == true) {
        index.pendingCacheKeys.add(item['id'] as String);
      }
      index.accounts.add(
        LocalAccount(
          id: item['id'] as String,
          username: item['username'] as String,
        ),
      );
    }
    if ((index.activeId != null &&
            !index.accounts.any((a) => a.id == index.activeId)) ||
        (index.canRestore && index.activeId == null)) {
      throw const SecureMaterialException();
    }
    return index;
  }
}
