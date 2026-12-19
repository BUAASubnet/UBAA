import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/session/account_lifecycle.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/recovery.dart' show MemoryMaterials;

void main() {
  for (final failedLogout in [false, true]) {
    test('撤销后同号重登优先报告代次冲突，保留历史和密钥（客户端退出失败：$failedLogout）', () async {
      final dir = await Directory.systemTemp.createTemp('ubaa_logout_relogin_');
      addTearDown(() => dir.delete(recursive: true));
      final materials = SecureMaterialStore(
        transport: MemoryMaterials(),
        configDirectory: dir.path,
      );
      await materials.probe();
      final store = MobileAccountStateStore(materials);
      final cli = MobileAccountStateStore(materials);
      final account = (await store.retain(
        'fixture-a',
        retainSession: true,
      )).account!;
      final snapshot = await store.capture();
      final key = await store.cacheKey(account);
      final db = await File(
        '${dir.path}/ai/${account.id}.sqlite',
      ).create(recursive: true);
      await db.writeAsString('synthetic');
      final lifecycle = AccountLifecycle(
        directory: dir.path,
        store: store,
        vault: null,
        useNativeAgenda: false,
      );
      late LocalAccountState newer;
      await expectLater(
        lifecycle.logoutAccount(
          account: account,
          snapshot: snapshot,
          clearAccount: true,
          logout: (revoked) async {
            expect(revoked!.isRevocation, isTrue);
            newer = await cli.retain(account.username, retainSession: true);
            if (failedLogout) throw StateError('合成退出失败');
          },
        ),
        throwsA(isA<LocalAccountConflict>()),
      );
      expect((await store.read())?.generation, newer.generation);
      expect((await store.read())?.canRestore, isTrue);
      expect(await store.cacheKey(account), key);
      expect(await db.readAsString(), 'synthetic');
    });
  }

  test('历史库删除失败时继续清理附属文件，全部删除成功后才重置业务缓存密钥', () async {
    final dir = await Directory.systemTemp.createTemp('ubaa_history_cleanup_');
    addTearDown(() => dir.delete(recursive: true));
    final materials = SecureMaterialStore(
      transport: MemoryMaterials(),
      configDirectory: dir.path,
    );
    await materials.probe();
    final store = MobileAccountStateStore(materials);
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
    final db = await File(path).create();
    await MobileAccountStateStore(materials).reconcileForStartup();
    expect(await db.exists(), isFalse);
    expect(await other.exists(), isTrue);
    expect(await materials.read(key), isNull);
  });
}
