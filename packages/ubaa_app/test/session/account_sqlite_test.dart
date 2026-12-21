import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/session/account_lifecycle.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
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
      final store = LocalAccountStateStore(materials);
      final cli = LocalAccountStateStore(materials);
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
    final store = LocalAccountStateStore(materials);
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
    await LocalAccountStateStore(materials).reconcileForStartup();
    expect(await db.exists(), isFalse);
    expect(await other.exists(), isTrue);
    expect(await materials.read(key), isNull);
  });

  group('无 account-state.v1 时孤立 agenda 数据库安全接管', () {
    const existingId = '0123456789abcdef0123456789abcdef';

    Future<
      ({Directory dir, LocalAccountStateStore store, File agenda, File cache})
    >
    prepareOrphan({String? businessSessionAccount}) async {
      final dir = await Directory.systemTemp.createTemp('ubaa_orphan_agenda_');
      addTearDown(() => dir.delete(recursive: true));
      final agenda = await File(
        '${dir.path}/agenda/$existingId.sqlite',
      ).create(recursive: true);
      await agenda.writeAsString('user-agenda-data');
      final cache = await File(
        '${dir.path}/business-cache/$existingId.sqlite',
      ).create(recursive: true);
      await cache.writeAsString('stale-encrypted-cache');
      await File('${dir.path}/business-cache/$existingId.sqlite-wal').create();
      if (businessSessionAccount != null) {
        await File('${dir.path}/business_session.json').writeAsString(
          jsonEncode({'schema': 2, 'account': businessSessionAccount}),
        );
      }
      final materials = SecureMaterialStore(
        transport: MemoryMaterials(),
        configDirectory: dir.path,
      );
      await materials.probe();
      return (
        dir: dir,
        store: LocalAccountStateStore(materials),
        agenda: agenda,
        cache: cache,
      );
    }

    test('同账号自动接管原 dataId、保留 agenda 并清理无密钥的旧业务缓存', () async {
      final env = await prepareOrphan(businessSessionAccount: 'Fixture-A');
      var prompted = false;
      final lifecycle = AccountLifecycle(
        directory: env.dir.path,
        store: env.store,
        vault: null,
        useNativeAgenda: false,
      );
      final activated = await lifecycle.completeLoginAndActivate(
        const LoginInput(username: 'fixture-a', password: 'secret'),
        const UserSummary(username: 'fixture-a'),
        (activation) async => activation.account,
        confirmSwitch: () async {
          prompted = true;
          return true;
        },
      );
      expect(prompted, isFalse);
      expect(activated.id, existingId);
      expect(await env.agenda.exists(), isTrue);
      expect(await env.agenda.readAsString(), 'user-agenda-data');
      expect(await env.cache.exists(), isFalse);
      expect(
        await File(
          '${env.dir.path}/business-cache/$existingId.sqlite-wal',
        ).exists(),
        isFalse,
      );
      expect((await env.store.cacheKey(activated)).length, 32);
    });

    test('不同账号必须确认切换：取消时保留原件并中止，确认时清理旧库并分配新 dataId', () async {
      final env = await prepareOrphan(businessSessionAccount: 'other-user');
      final lifecycle = AccountLifecycle(
        directory: env.dir.path,
        store: env.store,
        vault: null,
        useNativeAgenda: false,
      );
      var prompts = 0;
      await expectLater(
        lifecycle.completeLoginAndActivate(
          const LoginInput(username: 'fixture-a', password: 'secret'),
          const UserSummary(username: 'fixture-a'),
          (activation) async => activation.account,
          confirmSwitch: () async {
            prompts++;
            return false;
          },
        ),
        throwsA(isA<AccountSwitchCancelled>()),
      );
      expect(prompts, 1);
      expect(await env.agenda.exists(), isTrue);
      expect(await env.store.read(), isNull);

      final activated = await lifecycle.completeLoginAndActivate(
        const LoginInput(username: 'fixture-a', password: 'secret'),
        const UserSummary(username: 'fixture-a'),
        (activation) async => activation.account,
        confirmSwitch: () async {
          prompts++;
          return true;
        },
      );
      expect(prompts, 2);
      expect(activated.id, isNot(existingId));
      expect(await env.agenda.exists(), isFalse);
      expect(await env.cache.exists(), isFalse);
    });

    test('缺少归属记录时绝不静默暴露明文日程，必须经用户确认切换', () async {
      final env = await prepareOrphan();
      final lifecycle = AccountLifecycle(
        directory: env.dir.path,
        store: env.store,
        vault: null,
        useNativeAgenda: false,
      );
      var prompts = 0;
      await expectLater(
        lifecycle.completeLoginAndActivate(
          const LoginInput(username: 'fixture-a', password: 'secret'),
          const UserSummary(username: 'fixture-a'),
          (activation) async => activation.account,
          confirmSwitch: () async {
            prompts++;
            return false;
          },
        ),
        throwsA(isA<AccountSwitchCancelled>()),
      );
      expect(prompts, 1);
      expect(await env.agenda.exists(), isTrue);
      expect(await env.store.read(), isNull);

      final activated = await lifecycle.completeLoginAndActivate(
        const LoginInput(username: 'fixture-a', password: 'secret'),
        const UserSummary(username: 'fixture-a'),
        (activation) async => activation.account,
        confirmSwitch: () async {
          prompts++;
          return true;
        },
      );
      expect(prompts, 2);
      expect(activated.id, isNot(existingId));
      expect(await env.agenda.exists(), isFalse);
      expect(await env.cache.exists(), isFalse);
    });
  });
}
