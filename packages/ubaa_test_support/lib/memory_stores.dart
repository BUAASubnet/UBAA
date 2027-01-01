import 'dart:typed_data';
import 'package:ubaa_app/platform.dart';

class MemorySecureStorageTransport implements SecureStorageTransport {
  final values = <String, String>{};
  @override
  Future<Map<String, String>> readAll() async => Map.of(values);
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

final class MemoryLocalAccountStore extends LocalAccountStore {
  MemoryLocalAccountStore({
    LocalAccount? initialAccount,
    bool canRestore = true,
    String? password,
    MemorySecureStorageTransport? transport,
  }) : super(
         SecureStorage(transport: transport ?? MemorySecureStorageTransport()),
       ) {
    if (initialAccount != null) {
      final id = initialAccount.id;
      _seed = Future.wait<void>([
        AccountSecretBox.writeIndex(storage, canRestore ? id : null, [
          initialAccount,
        ]),
        AccountSecretBox.createKey(storage, id),
        if (password != null) AccountSecretBox.setSchool(storage, id, password),
      ]).then((_) {});
    }
  }
  Future<void>? _seed;
  Object? readError, cacheKeyError;
  final removedAccountIds = <String>[];
  @override
  Future<void> load() async {
    if (readError != null) throw readError!;
    await _seed;
    await super.load();
  }

  @override
  Future<Uint8List> accountKey(String id) async {
    if (cacheKeyError != null) throw cacheKeyError!;
    return super.accountKey(id);
  }

  @override
  Future<void> removeAccount(String id) async {
    await super.removeAccount(id);
    removedAccountIds.add(id);
  }
}
