import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/session/account_lifecycle.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/materials.dart';
import 'package:ubaa_test_support/recovery.dart' show MemoryMaterials;

void main() {
  test('历史库删除失败时继续清理附属文件，全部删除成功后才重置业务缓存密钥', () async {
    final dir = await Directory.systemTemp.createTemp('ubaa_history_cleanup_');
    addTearDown(() => dir.delete(recursive: true));
    final materials = syntheticMaterials(MemoryMaterials());
    await materials.probe();
    final store = SecureLocalAccountStore(materials);
    final lifecycle = AccountLifecycle(
      directory: dir.path,
      store: store,
      vault: null,
      useNativeAgenda: false,
    );
    final account = (await store.retain(
      'fixture-a',
      retainSession: true,
    )).account!;
    await store.cacheKey(account);
    final key = 'cache-key.${account.id}';
    final encoded = await materials.read(key);
    expect(encoded, isNotNull);
    final path = '${dir.path}/ai/${account.id}.sqlite';
    final blocked = await Directory(path).create(recursive: true);
    final sidecars = [
      for (final suffix in ['-journal', '-wal', '-shm'])
        await File('$path$suffix').create(),
    ];
    final other = await File('${dir.path}/ai/${'b' * 32}.sqlite').create();
    Future<void> clear() async => lifecycle.logoutAccount(
      account: account,
      snapshot: await store.capture(),
      clearAccount: true,
      logout: (_) async {},
    );

    await expectLater(clear(), throwsA(isA<FileSystemException>()));
    for (final file in sidecars) {
      expect(await file.exists(), isFalse);
    }
    expect(await materials.read(key), encoded);
    await blocked.delete();
    await store.retain(account.username, retainSession: true);
    final db = await File(path).create();
    await clear();
    expect(await db.exists(), isFalse);
    expect(await other.exists(), isTrue);
    expect(await materials.read(key), isNull);
  });
}
