import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

void main() {
  test('无旧缓存密钥时接管孤立 dataId 仅清理旧加密业务缓存并保留日程文件', () async {
    final root = await Directory.systemTemp.createTemp('account-adopt-');
    addTearDown(() => root.delete(recursive: true));
    final materials = SecureMaterialStore(
      transport: _MemoryTransport(),
      configDirectory: root.path,
    );
    await materials.probe();
    final existingId = 'b' * 32;
    final agendaFile = await File(
      '${root.path}/agenda/$existingId.sqlite',
    ).create(recursive: true);
    await agendaFile.writeAsString('keep-agenda');
    final staleCache = await File(
      '${root.path}/business-cache/$existingId.sqlite',
    ).create(recursive: true);
    await staleCache.writeAsString('old-encrypted-cache');
    final staleWal = await File(
      '${root.path}/business-cache/$existingId.sqlite-wal',
    ).create(recursive: true);
    await staleWal.writeAsString('old-wal');

    final accounts = LocalAccountStateStore(materials);
    final state = await accounts.activate(
      'fixture-user',
      retainSession: true,
      adoptDataId: existingId,
      directory: root.path,
    );
    expect(state.owner?.id, existingId);
    expect(await agendaFile.exists(), isTrue);
    expect(await agendaFile.readAsString(), 'keep-agenda');
    expect(await staleCache.exists(), isFalse);
    expect(await staleWal.exists(), isFalse);
    expect((await accounts.cacheKey(state.owner!)).length, 32);
  });

  test('账号索引可重开，缓存密钥与密码分离，退出不会自动恢复', () async {
    final transport = _MemoryTransport();
    final materials = SecureMaterialStore(transport: transport);
    await materials.probe();
    final accounts = LocalAccountStateStore(materials);
    expect(await accounts.read(), isNull);
    final saved = await accounts.retain('fixture-user', retainSession: true);
    final key = await accounts.cacheKey(saved.account!);
    expect(key.length, 32);
    expect(saved.canRestore, isTrue);
    expect(saved.toString(), isNot(contains('fixture-user')));
    final reopened = LocalAccountStateStore(materials);
    expect((await reopened.read())?.account?.id, saved.account!.id);
    await reopened.signOut();
    final signedOut = await accounts.read();
    expect(signedOut?.canRestore, isFalse);
    expect(signedOut!.generation, greaterThan(saved.generation));
    final again = await accounts.retain('fixture-user', retainSession: true);
    expect(again.account?.id, saved.account!.id);
    expect(await accounts.cacheKey(again.account!), key);
  });

  test('唯一已退出账号原位继承密码、密钥和日程，清除中断后重开续办', () async {
    final root = await Directory.systemTemp.createTemp('account-inherit-');
    addTearDown(() => root.delete(recursive: true));
    final transport = _MemoryTransport();
    final materials = SecureMaterialStore(
      transport: transport,
      configDirectory: root.path,
    );
    await materials.probe();
    final id = 'a' * 32;
    await materials.write(
      'account-index.v1',
      jsonEncode({
        'version': 2,
        'generation': 3,
        'activeId': null,
        'canRestore': false,
        'accounts': [
          {'id': id, 'username': 'fixture'},
        ],
      }),
    );
    final key = List.filled(32, 9);
    await materials.write('cache-key.$id', base64Encode(key));
    const credentials = 'credentials.com.buaa.ubaa.credentials.v1';
    await materials.write(credentials, 'synthetic');
    final file = await File(
      '${root.path}/agenda/$id.sqlite',
    ).create(recursive: true);
    await file.writeAsString('synthetic');
    final accounts = LocalAccountStateStore(materials);
    final old = (await accounts.capture())!;
    expect(old.state.owner!.dataId, id);
    expect(old.state.canRestore, isFalse);
    expect(await materials.read(credentials), 'synthetic');
    expect(await file.readAsString(), 'synthetic');
    expect(await accounts.cacheKey(old.state.owner!), key);
    expect(await materials.read('account-index.v1'), isNull);
    final blocked = await Directory('${file.path}-wal').create();
    await expectLater(
      accounts.removeAccount(id),
      throwsA(isA<FileSystemException>()),
    );
    expect(await materials.read('cache-key.$id'), base64Encode(key));
    await blocked.delete();
    await LocalAccountStateStore(materials).reconcileForStartup();
    expect(await file.exists(), isFalse);
    expect((await accounts.read())!.owner, isNull);
    expect(await materials.read(credentials), isNull);
    expect(await materials.read('cache-key.$id'), isNull);
    expect(await File('${root.path}/materials.lock').exists(), isFalse);
  });
  test('多账号无活动身份时不删除原件，缺钥不覆盖，命中后原位接管', () async {
    final materials = SecureMaterialStore(transport: _MemoryTransport());
    await materials.probe();
    final first = 'a' * 32;
    final second = 'b' * 32;
    await materials.write(
      'account-index.v1',
      jsonEncode({
        'version': 3,
        'generation': 2,
        'activeId': null,
        'canRestore': false,
        'accounts': [
          {'id': first, 'username': 'one'},
          {'id': second, 'username': 'two'},
        ],
      }),
    );
    await materials.write('cache-key.$first', base64Encode(List.filled(32, 1)));
    final accounts = LocalAccountStateStore(materials);
    expect((await accounts.read())!.owner, isNull);
    await expectLater(
      accounts.retain('two', retainSession: true),
      throwsA(isA<SecureMaterialException>()),
    );
    expect(await materials.read('cache-key.$second'), isNull);
    await materials.write(
      'cache-key.$second',
      base64Encode(List.filled(32, 2)),
    );
    expect(
      (await accounts.retain('two', retainSession: true)).owner!.id,
      second,
    );
    expect(await materials.read('cache-key.$first'), isNotNull);
    await expectLater(
      accounts.retain('one', retainSession: true),
      throwsA(isA<LocalAccountConflict>()),
    );
  });
  test('串行撤销只允许一个相同版本的操作成功', () async {
    final materials = SecureMaterialStore(transport: _MemoryTransport());
    await materials.probe();
    final accounts = LocalAccountStateStore(materials);
    await accounts.retain('fixture', retainSession: true);
    final old = await accounts.capture();
    final first = accounts.revokeBinding(old);
    final second = accounts.revokeBinding(old);
    await first;
    await expectLater(second, throwsA(isA<LocalAccountConflict>()));
  });
}

class _MemoryTransport implements SecureMaterialTransport {
  final values = <String, String>{};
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
