import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:meta/meta.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart' show CampusPreference;

import 'material/secure_material_core.dart';
part 'local_account_state.dart';

/// 随机内部别名与已核实的账号；只保存在系统安全材料层。
final class LocalAccount {
  const LocalAccount({required this.id, required this.username});
  final String id;
  String get dataId => id;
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
    this.mailRevision = 0,
    this.campusPreference,
  });
  final LocalAccount? account;
  final bool canRestore;
  final int generation;
  final int mailRevision;
  final CampusPreference? campusPreference;
  int get revision => generation;
  LocalAccount? get owner => account;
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
}

enum MaterialTransactionRecovery { reconciled }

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

enum AccountMaterial {
  profiles,
  enabled,
  mail;

  String _key(String id) => switch (this) {
    profiles => LocalAccountStateStore.aiProfilesKey(id),
    enabled => LocalAccountStateStore.aiEnabledKey(id),
    mail => LocalAccountStateStore.mailCredentialKey(id),
  };
}

extension AccountMaterials on AccountStateStore {
  Future<String?> readAccountMaterial(
    LocalAccountSnapshot owner,
    AccountMaterial slot,
  ) {
    final store = this;
    if (store is DesktopAccountStore) return store.readMaterial(owner, slot);
    if (store is LocalAccountStateStore) {
      return store.materials.read(slot._key(owner.state.account!.id));
    }
    throw const SecureMaterialException();
  }

  Future<void> writeAccountMaterial(
    LocalAccountSnapshot owner,
    AccountMaterial slot,
    String? value, {
    String? previous,
    bool compare = false,
  }) async {
    final store = this;
    if (store is DesktopAccountStore) {
      final expected = compare
          ? previous
          : await store.readMaterial(owner, slot);
      await store.writeMaterial(owner, slot, expected, value);
    } else if (store is LocalAccountStateStore) {
      final key = slot._key(owner.state.account!.id);
      if (value == null) {
        await store.materials.delete(key);
      } else {
        await store.materials.write(key, value);
      }
    } else {
      throw const SecureMaterialException();
    }
  }
}

abstract class DesktopAccountStore extends AccountStateStore {
  @override
  bool get isAvailable => true;

  @protected
  LocalAccountSnapshot snapshotOf(LocalAccountState state) =>
      LocalAccountSnapshot._(this, state);

  @protected
  SharedAccountBinding bindingOf(
    LocalAccountSnapshot snapshot,
    String directory, {
    bool revoked = false,
  }) => SharedAccountBinding._(
    this,
    snapshot,
    directory: directory,
    isRevocation: revoked,
  );

  @protected
  int generationOf(LocalAccountSnapshot snapshot) {
    if (!identical(snapshot._owner, this)) throw const LocalAccountConflict();
    return snapshot.state.generation;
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
  Future<String?> readMaterial(
    LocalAccountSnapshot snapshot,
    AccountMaterial slot,
  );
  Future<void> writeMaterial(
    LocalAccountSnapshot snapshot,
    AccountMaterial slot,
    String? previous,
    String? value,
  );
  Future<CampusPreference> saveCampus(
    LocalAccountSnapshot snapshot,
    CampusPreference value, {
    bool migrate = false,
  });

  /// 事件仅提示重新读取安全存储，本身不携带账号或授权。
  Stream<void> get changes => Directory(coordinationDirectory)
      .watch(
        events:
            FileSystemEvent.create |
            FileSystemEvent.modify |
            FileSystemEvent.move,
      )
      .where(
        (event) => event.path.endsWith('${Platform.pathSeparator}changes.v1'),
      )
      .map((_) {});
  String get coordinationDirectory;

  /// Windows 删除 SQLite 前必须让占用方先关库。这里只识别撤销，绝不据此恢复账号。
  Future<bool> wasRevoked(LocalAccountSnapshot snapshot) async {
    if (!Platform.isWindows) return false;
    try {
      final file = File('$coordinationDirectory/account-generation.v1');
      if (await file.length() > 64) return false;
      final value = await file.readAsString();
      if (!value.startsWith('UBAA1:')) return false;
      final revision = int.tryParse(value.substring(6));
      return revision != null &&
          value == 'UBAA1:$revision' &&
          revision > generationOf(snapshot);
    } on FileSystemException {
      return false;
    } on FormatException {
      return false;
    }
  }
}

/// 持久代次快照只能由安全索引捕获；不接受文件或命令参数构造身份。
final class LocalAccountSnapshot {
  LocalAccountSnapshot._(this._owner, this.state);

  final Object _owner;
  final LocalAccountState state;
  @override
  String toString() => 'LocalAccountSnapshot(generation: ${state.generation})';
}

/// 只能从安全索引捕获的本机版本，不能从裸 alias 或用户名构造。
final class SharedAccountBinding {
  SharedAccountBinding._(
    this.accounts,
    this.snapshot, {
    this.directory,
    this.isRevocation = false,
  });
  final AccountStateStore accounts;
  final LocalAccountSnapshot snapshot;
  final String? directory;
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
