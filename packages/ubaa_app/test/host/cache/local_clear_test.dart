import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('退出保留密钥和偏好，移除仅删除目标账号，两者均清掉临时邮件与通知', () async {
    final temp = await Directory.systemTemp.createTemp();
    addTearDown(() => temp.delete(recursive: true));
    final accounts = MemoryLocalAccountStore();
    final bridge = FakeBridgeAdapter();
    final notifications = <String>[];
    final cleanup = <bool>[];
    final session = AppSession(
      configDir: temp.path,
      localAccountStore: accounts,
      bridge: bridge,
      temporaryDirectory: temp,
      cleanupNotifications: (id) async {
        notifications.add(id);
      },
    );
    session.clearPlatformState = (clear, {accountId}) async {
      cleanup.add(clear);
    };
    addTearDown(session.dispose);
    await session.bootstrap();
    const input = LoginInput(username: 'A001', password: 'first');
    await session.login(input, triggerStartupRevalidation: false);
    final id = session.localAccountId!;
    final key = await accounts.accountKey(id);
    await accounts.secrets.saveMail(
      const MailCredential(email: 'demo@example.invalid', password: 'fixture'),
    );
    await accounts.writeValue('accent', 'teal');
    final client = session.current.client as FakeBridgeSessionClient;
    final mail = await mailTemporaryDirectory(root: temp);
    final attachment = File('${mail.path}/fwd/attachment');
    await attachment.create(recursive: true);
    await session.beforeLogoutOrClear(id, clearData: false);
    expect(client.logoutCalls, 1);
    expect(client.disposeCalls, 1);
    expect(await mail.exists(), isFalse);
    expect(bridge.clearedAccounts, isEmpty);
    expect(accounts.activeAccountId, isNull);
    expect(await accounts.schoolPassword(id), 'first');
    expect(await accounts.accountKey(id), key);
    await session.login(
      const LoginInput(username: 'a001', password: 'second'),
      triggerStartupRevalidation: false,
    );
    expect(session.localAccountId, id);
    expect(await accounts.schoolPassword(id), 'second');
    expect(await accounts.readValue('accent'), 'teal');
    expect((await accounts.secrets.readMail())!.password, 'fixture');
    await session.login(
      const LoginInput(username: 'b002', password: 'third'),
      triggerStartupRevalidation: false,
    );
    final other = session.localAccountId!;
    await session.logout();
    expect(accounts.savedAccounts, hasLength(2));
    await attachment.create(recursive: true);
    await session.beforeLogoutOrClear(id, clearData: true);
    expect(await mail.exists(), isFalse);
    expect(bridge.clearedAccounts, [id]);
    expect(notifications, [id, id, other, id]);
    expect(cleanup, [false, false, false, true]);
    expect(accounts.savedAccounts.single.id, other);
    expect(await accounts.schoolPassword(other), 'third');
    expect(
      (await accounts.storage.readAll()).keys.where((k) => k.endsWith('.$id')),
      isEmpty,
    );
  });
  test('目录清理失败仍先撤销恢复许可并完成安全存储加密擦除', () async {
    final accounts = await savedAccounts();
    final id = accounts.activeAccountId!;
    final bridge = FakeBridgeAdapter()
      ..onClearAccount = (_) => throw StateError('fixture');
    final session = AppSession(
      configDir: 'fixture',
      bridge: bridge,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    await expectLater(session.logout(clearAccount: true), throwsStateError);
    expect(session.phase.value, AppPhase.login);
    expect(accounts.activeAccountId, isNull);
    expect(accounts.savedAccounts, isEmpty);
    expect(
      (await accounts.storage.readAll()).keys.where((k) => k.endsWith('.$id')),
      isEmpty,
    );
  });
}
