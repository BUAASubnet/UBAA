part of 'account_state.dart';

final class LocalAccountStateStore extends AccountStateStore {
  LocalAccountStateStore(this.materials);
  final SecureMaterialStore materials;
  @override
  bool get isAvailable => materials.isAvailable;
  static const _indexKey = 'account-index.v1';
  static const _stateKey = 'account-state.v1';

  static String aiProfilesKey(String accountId) => 'ai-profiles.v1.$accountId';

  static String aiEnabledKey(String accountId) => 'ai-enabled.v1.$accountId';

  static String mailCredentialKey(String accountId) =>
      'mail-credential.v1.$accountId';

  static String syncRvkKey(String accountId) => 'sync-rvk.v1.$accountId';

  Future<MaterialTransactionRecovery?> reconcileForStartup() =>
      materials.coordinate(() async {
        final raw = await materials.read(_stateKey);
        if (raw == null) {
          await _inherit();
          return null;
        }
        final state = _LocalState.decode(jsonDecode(raw));
        if (state.pending == null) return null;
        await _resume(state);
        return MaterialTransactionRecovery.reconciled;
      });

  Future<_LocalState?> _inherit() async {
    final raw = await materials.read(_indexKey);
    if (raw == null) return null;
    final state = _LocalState.inherit(jsonDecode(raw));
    if (state.owner case final owner?) {
      (await _readKey(owner.id)).fillRange(0, 32, 0);
    }
    await _save(state);
    await materials.delete(_indexKey);
    return state;
  }

  Future<_LocalState?> _load() async {
    final raw = await materials.read(_stateKey);
    if (raw == null) return _inherit();
    final state = _LocalState.decode(jsonDecode(raw));
    if (state.pending != null) await _resume(state);
    return state;
  }

  Future<void> _save(_LocalState state) async {
    await materials.revokeAuthorization?.call();
    materials.revokeAuthorization = null;
    await materials.write(_stateKey, jsonEncode(state));
  }

  @override
  Future<LocalAccountState?> read() =>
      materials.coordinate(() async => (await _load())?.state);
  @override
  Future<LocalAccountSnapshot?> capture() => materials.coordinate(() async {
    final state = await read();
    return state == null ? null : LocalAccountSnapshot._(materials, state);
  });
  @override
  Future<bool> validate(
    LocalAccountSnapshot snapshot, {
    bool requireRestore = true,
    bool authoritative = false,
  }) async {
    final state = await read();
    return identical(snapshot._owner, materials) &&
        state != null &&
        state.revision == snapshot.state.revision &&
        state.owner?.id == snapshot.state.owner?.id &&
        (!requireRestore || state.canRestore);
  }

  @override
  Future<void> commitIfCurrent(
    LocalAccountSnapshot snapshot,
    void Function() commit, {
    bool requireRestore = true,
  }) => materials.coordinate(() async {
    if (!await validate(snapshot, requireRestore: requireRestore)) {
      throw const LocalAccountConflict();
    }
    commit();
  });
  @override
  Future<SharedAccountBinding> bindSnapshot(
    LocalAccountSnapshot snapshot, {
    bool requireRestore = true,
  }) async {
    if (snapshot.state.owner == null ||
        !await validate(snapshot, requireRestore: requireRestore)) {
      throw const LocalAccountConflict();
    }
    return SharedAccountBinding._(this, snapshot);
  }

  @override
  Future<SharedAccountBinding> revokeBinding(LocalAccountSnapshot? snapshot) =>
      materials.coordinate(() async {
        final state = await _load() ?? _LocalState();
        if (snapshot == null
            ? state.revision != 0
            : !await validate(snapshot, requireRestore: false)) {
          throw const LocalAccountConflict();
        }
        if (state.owner case final owner?) {
          final mailKey = mailCredentialKey(owner.id);
          if (await materials.read(mailKey) != null) {
            await materials.delete(mailKey);
          }
          final rvkKey = syncRvkKey(owner.id);
          if (await materials.read(rvkKey) != null) {
            await materials.delete(rvkKey);
          }
        }
        state.advance();
        await _save(state);
        return SharedAccountBinding._(
          this,
          LocalAccountSnapshot._(materials, state.state),
          isRevocation: true,
        );
      });
  @override
  Future<void> signOut() => materials.coordinate(() async {
    await revokeBinding(await capture());
  });

  @override
  Future<LocalAccountState> retain(
    String username, {
    required bool retainSession,
  }) => activate(username, retainSession: retainSession);

  Future<LocalAccountState> activate(
    String username, {
    required bool retainSession,
    Future<void> Function()? saveCredential,
    String? adoptDataId,
    String? directory,
  }) => materials.coordinate(() async {
    final state = await _load() ?? _LocalState();
    final name = username.trim();
    if (name.isEmpty ||
        name.length > 128 ||
        (state.owner != null &&
            state.owner!.username.toLowerCase() != name.toLowerCase())) {
      throw const LocalAccountConflict();
    }
    final inherited = state.owner?.id ?? state.aliases.remove(name);
    final adopted =
        inherited == null &&
            adoptDataId != null &&
            RegExp(r'^[0-9a-f]{32}$').hasMatch(adoptDataId)
        ? adoptDataId
        : null;
    final random = Random.secure();
    final id =
        inherited ??
        adopted ??
        List.generate(
          16,
          (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join();
    state.advance();
    if (inherited != null) {
      (await _readKey(id)).fillRange(0, 32, 0);
    } else if (adopted != null) {
      final existingKey = await materials.read('cache-key.$id');
      if (existingKey != null) {
        (await _readKey(id)).fillRange(0, 32, 0);
      } else {
        final root = directory ?? materials.configDirectory;
        if (root != null) {
          await deleteBusinessCacheSqliteFiles(root, id);
        }
        final key = Uint8List.fromList(
          List.generate(32, (_) => random.nextInt(256)),
        );
        try {
          await materials.write('cache-key.$id', base64Encode(key));
        } finally {
          key.fillRange(0, 32, 0);
        }
      }
    } else {
      final key = Uint8List.fromList(
        List.generate(32, (_) => random.nextInt(256)),
      );
      try {
        await materials.write('cache-key.$id', base64Encode(key));
      } finally {
        key.fillRange(0, 32, 0);
      }
    }
    state.owner = LocalAccount(id: id, username: name);
    if (saveCredential != null) {
      state.pending = 'activating';
      await _save(state);
      await saveCredential();
      state.pending = null;
    }
    state.canRestore = retainSession;
    await _save(state);
    return state.state;
  });
  @override
  Future<Uint8List> cacheKey(LocalAccount account) =>
      materials.coordinate(() async {
        final owner = (await _load())?.owner;
        if (owner?.id != account.id || owner?.username != account.username) {
          throw const LocalAccountConflict();
        }
        return _readKey(account.id);
      });
  Future<Uint8List> _readKey(String id) async {
    final encoded = await materials.read('cache-key.$id');
    if (encoded != null) {
      try {
        final bytes = base64Decode(encoded);
        if (bytes.length == 32) return bytes;
      } on FormatException {
        throw const SecureMaterialException();
      }
    }
    throw const SecureMaterialException();
  }

  @override
  Future<void> removeAccount(String accountId) =>
      clear(accountId, directory: materials.configDirectory);
  Future<void> clear(
    String accountId, {
    required String? directory,
    LocalAccountSnapshot? expected,
  }) => materials.coordinate(() async {
    final state = await _load();
    if (state == null ||
        state.owner?.id != accountId ||
        (expected != null &&
            !await validate(expected, requireRestore: false))) {
      throw const LocalAccountConflict();
    }
    (await _readKey(accountId)).fillRange(0, 32, 0);
    state.advance();
    state.pending = 'clearing';
    await _save(state);
    await _resume(state, directory: directory);
  });
  Future<void> _resume(_LocalState state, {String? directory}) async {
    final id = state.owner!.id;
    if (state.pending == 'clearing') {
      (await _readKey(id)).fillRange(0, 32, 0);
      final root = directory ?? materials.configDirectory;
      if (root != null) await deleteAccountSqliteFiles(root, id);
      for (final key in [
        aiProfilesKey(id),
        aiEnabledKey(id),
        mailCredentialKey(id),
        syncRvkKey(id),
        'credentials.com.buaa.ubaa.credentials.v1',
      ]) {
        await materials.delete(key);
      }
      state.pending = 'removingKey';
      await _save(state);
    }
    if (state.pending == 'removingKey') {
      await materials.delete('cache-key.$id');
      state.owner = null;
    }
    state.pending = null;
    state.canRestore = false;
    await _save(state);
  }
}

final class _LocalState {
  LocalAccount? owner;
  bool canRestore = false;
  int revision = 0;
  String? pending;
  final aliases = <String, String>{};
  LocalAccountState get state => LocalAccountState(
    account: owner,
    canRestore: canRestore,
    generation: revision,
  );
  void advance() {
    if (revision == 0x7fffffffffffffff) throw const SecureMaterialException();
    revision++;
    canRestore = false;
  }

  Map<String, Object?> toJson() => {
    'owner': owner == null
        ? null
        : {'username': owner!.username, 'dataId': owner!.id},
    'revision': revision,
    'canRestore': canRestore,
    'pending': pending,
    if (aliases.isNotEmpty) 'legacyAliases': aliases,
  };
  static LocalAccount _owner(dynamic name, dynamic id) {
    if (name is! String ||
        name.trim().isEmpty ||
        name.length > 128 ||
        id is! String ||
        !RegExp(r'^[0-9a-f]{32}$').hasMatch(id)) {
      throw const MaterialTransactionUnrecoverable();
    }
    return LocalAccount(id: id, username: name);
  }

  static _LocalState decode(dynamic value) {
    if (value is! Map ||
        value['revision'] is! int ||
        value['revision'] < 1 ||
        value['canRestore'] is! bool ||
        !const {
          null,
          'activating',
          'clearing',
          'removingKey',
        }.contains(value['pending'])) {
      throw const MaterialTransactionUnrecoverable();
    }
    final state = _LocalState()
      ..revision = value['revision'] as int
      ..canRestore = value['canRestore'] as bool
      ..pending = value['pending'] as String?;
    if (value['owner'] case final Map entry) {
      state.owner = _owner(entry['username'], entry['dataId']);
    } else if (value['owner'] != null ||
        state.canRestore ||
        state.pending != null) {
      throw const MaterialTransactionUnrecoverable();
    }
    if (value['legacyAliases'] case final Map aliases) {
      for (final item in aliases.entries) {
        final owner = _owner(item.key, item.value);
        state.aliases[owner.username] = owner.id;
      }
    }
    return state;
  }

  static _LocalState inherit(dynamic value) {
    if (value is! Map ||
        !const {1, 2, 3}.contains(value['version']) ||
        value['generation'] is! int ||
        value['generation'] < 0 ||
        value['canRestore'] is! bool ||
        value['accounts'] is! List ||
        value['resetPending'] == true) {
      throw const MaterialTransactionUnrecoverable();
    }
    final state = _LocalState()
      ..revision = max(1, value['generation'] as int)
      ..canRestore = value['canRestore'] as bool;
    for (final item in value['accounts'] as List) {
      if (item is! Map) throw const MaterialTransactionUnrecoverable();
      final account = _owner(item['username'], item['id']);
      if (state.aliases.containsKey(account.username) ||
          state.aliases.containsValue(account.id)) {
        throw const MaterialTransactionUnrecoverable();
      }
      state.aliases[account.username] = account.id;
      if (account.id == value['activeId'] ||
          (value['activeId'] == null &&
              (value['accounts'] as List).length == 1)) {
        state.owner = account;
      }
    }
    if ((value['activeId'] != null && state.owner == null) ||
        (value['activeId'] == null && state.canRestore)) {
      throw const MaterialTransactionUnrecoverable();
    }
    state.aliases.remove(state.owner?.username);
    return state;
  }
}

Future<void> deleteAccountSqliteFiles(String directory, String accountId) =>
    _deleteSqliteFilesInFolders(directory, accountId, const [
      'business-cache',
      'ai',
      'agenda',
    ]);

Future<void> deleteBusinessCacheSqliteFiles(
  String directory,
  String accountId,
) =>
    _deleteSqliteFilesInFolders(directory, accountId, const ['business-cache']);

Future<void> _deleteSqliteFilesInFolders(
  String directory,
  String accountId,
  List<String> folders,
) async {
  if (directory.trim().isEmpty ||
      !RegExp(r'^[0-9a-f]{32}$').hasMatch(accountId)) {
    return;
  }
  (Object, StackTrace)? failure;
  for (final folder in folders) {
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
