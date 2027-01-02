import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/src/host/coordinators/feature_access.dart';
import 'package:ubaa_app/src/host/host_config.dart';
import 'package:ubaa_app/src/host/session_bindings.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('凭据与别名分开存储，移除失败会报告，其他账号读不到原账号邮箱', () async {
    final transport = _MemoryMaterialTransport();
    final accounts = LocalAccountStore(SecureStorage(transport: transport));
    final a = await accounts.activate('a', 'pw');
    await accounts.attach(a, initialPrefs: {});
    final box = accounts.secrets;
    const mail = MailCredential(
      email: 'test@example.invalid',
      password: 'synthetic',
      aliases: ['alias@example.invalid'],
    );
    await box.saveMail(mail);
    expect(await box.readMail(), mail);
    expect(mail.toString(), isNot(contains('synthetic')));
    expect(await box.encodeForSync(), isNot(contains('alias')));
    await box.updateAliases([
      mail.email,
      'new@example.invalid',
      'NEW@example.invalid',
    ]);
    expect((await box.readMail())!.aliases, ['new@example.invalid']);
    transport.failDelete = true;
    await expectLater(box.clearMail(), throwsA(isA<SecureMaterialException>()));
    final b = await accounts.activate('b', 'pw');
    await accounts.attach(b, initialPrefs: {});
    expect(await accounts.secrets.readMail(), isNull);
    await expectLater(box.readMail(), throwsA(isA<LocalAccountConflict>()));
  });
  test('AppSession 冷启动恢复邮箱凭据与别名且退出时仅清除会话与 WebView 数据', () async {
    final root = await Directory.systemTemp.createTemp('mail-session-');
    addTearDown(() => root.delete(recursive: true));
    final transport = _MemoryMaterialTransport();
    final accounts = LocalAccountStore(SecureStorage(transport: transport));
    final account = await accounts.activate('20260002', 'pw');
    final accountId = account.id;
    await accounts.attach(account, initialPrefs: {});
    await accounts.secrets.saveMail(
      const MailCredential(
        email: '20260002@buaa.edu.cn',
        password: 'fixture-secret-pwd',
        aliases: ['alias@buaa.edu.cn'],
      ),
    );

    final fakeMail = _RecordingMailService();
    final fakeBridge = FakeBridgeAdapter(
      accountClientFactory: (id, identity) =>
          FakeBridgeSessionClient(accountId: identity)
            ..fakeMailService = fakeMail,
    );
    final session = AppSession(
      configDir: root.path,
      bridge: fakeBridge,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    expect(session.phase.value, AppPhase.home);
    expect(fakeMail.restoredCredentials, hasLength(1));
    expect(fakeMail.restoredCredentials.single.email, '20260002@buaa.edu.cn');
    expect(fakeMail.restoredCredentials.single.password, 'fixture-secret-pwd');
    expect(fakeMail.restoredCredentials.single.aliases, ['alias@buaa.edu.cn']);

    // 冷启动已恢复邮箱凭据时，HostFeatureAccess 应立即同步 boundListenable 为 true。
    final bindings = HostSessionBindings(session: session);
    final features = HostFeatureAccess(
      session: session,
      bindings: bindings,
      onTaskLogin: (_, _) {},
      inputs: () => HostFeatureInputs(
        media: const UbaaHostMedia(),
        agendaFileSaver: const SystemAgendaFileSaver(),
        bhpanFilePicker: const SystemBhpanFilePicker(),
        bhpanFileSaver: const SystemBhpanFileSaver(),
        bhpanFilePreviewer: const SystemBhpanFilePreviewer(),
        appInformation: null,
        urlOpener: null,
        openExternalUrl: (_) async => true,
      ),
    );
    expect(features.mailAccess!.boundListenable!.value, isTrue);
    features.dispose();
    bindings.dispose();

    var webViewCleared = 0;
    session.clearPlatformState = (_, {accountId}) async {
      webViewCleared++;
    };

    await session.logout();

    expect(webViewCleared, 1);
    expect(await accounts.storage.read('mail_cred.$accountId'), isNotNull);
  });

  test('AccountSecretBox 邮箱变更经 _edit 串行化，不发生交错覆盖；解绑清理临时附件目录', () async {
    final transport = _DelayedWriteTransport();
    final accounts = LocalAccountStore(SecureStorage(transport: transport));
    final account = await accounts.activate('20260003', 'pw');
    await accounts.attach(account, initialPrefs: {});

    final firstSave = accounts.secrets.saveMail(
      const MailCredential(email: '20260003@buaa.edu.cn', password: 'p1'),
    );
    await transport.firstWriteStarted.future;
    final secondSync = accounts.secrets.restoreFromSync(
      jsonEncode({'email': '20260003@buaa.edu.cn', 'password': 'p2'}),
    );
    final thirdClear = accounts.secrets.clearMail();
    transport.firstWriteGate.complete();
    await Future.wait([firstSave, secondSync, thirdClear]);
    expect(await accounts.secrets.readMail(), isNull);

    final tempRoot = await Directory.systemTemp.createTemp('mail-unbind-');
    addTearDown(() => tempRoot.delete(recursive: true));
    final mailTmp = await createMailTemporaryDirectory(root: tempRoot);
    await File('${mailTmp.path}/sample.pdf').writeAsString('data');
    expect(await mailTmp.exists(), isTrue);

    final fakeMail = _RecordingMailService();
    final session = AppSession(
      configDir: tempRoot.path,
      temporaryDirectory: tempRoot,
      bridge: FakeBridgeAdapter(
        accountClientFactory: (id, identity) =>
            FakeBridgeSessionClient(accountId: identity)
              ..fakeMailService = fakeMail,
      ),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final bindings = HostSessionBindings(session: session);
    addTearDown(bindings.dispose);
    final features = HostFeatureAccess(
      session: session,
      bindings: bindings,
      onTaskLogin: (_, _) {},
      inputs: () => HostFeatureInputs(
        media: const UbaaHostMedia(),
        agendaFileSaver: const SystemAgendaFileSaver(),
        bhpanFilePicker: const SystemBhpanFilePicker(),
        bhpanFileSaver: const SystemBhpanFileSaver(),
        bhpanFilePreviewer: const SystemBhpanFilePreviewer(),
        appInformation: null,
        urlOpener: null,
        openExternalUrl: (_) async => true,
      ),
    );
    addTearDown(features.dispose);

    expect(await mailTmp.exists(), isFalse);
    await mailTmp.create();
    await File('${mailTmp.path}/sample.pdf').writeAsString('data');
    final mailAccess = features.mailAccess!;
    expect(
      await mailAccess.setSenderMuted('外部 <Notice@Example.test>', muted: true),
      isTrue,
    );
    expect(mailAccess.isSenderMuted('notice@example.test'), isTrue);
    expect(features.notificationAccess.mailMutedSenders, [
      'notice@example.test',
    ]);
    expect(
      await mailAccess.setSenderMuted('notice@example.test', muted: false),
      isTrue,
    );
    expect(features.notificationAccess.mailMutedSenders, isEmpty);
    await mailAccess.unbind();
    expect(fakeMail.clearCalls, 1);
    expect(await mailTmp.exists(), isFalse);
  });

  test(
    'P0-1 回归：Core IMAP 认证失败已清空内存绑定后，clearStoredMailIfStale 仍清理旧凭据并保护并发换绑与云端轮换',
    () async {
      final root = await Directory.systemTemp.createTemp('mail-p0-1-');
      addTearDown(() => root.delete(recursive: true));
      final transport = _MemoryMaterialTransport();
      final accounts = LocalAccountStore(SecureStorage(transport: transport));
      final account = await accounts.activate('20260011', 'pw');
      await accounts.attach(account, initialPrefs: {});
      await accounts.secrets.saveMail(
        const MailCredential(
          email: '20260011@buaa.edu.cn',
          password: 'stale-password',
        ),
      );

      final fakeMail = _RecordingMailService();
      final session = AppSession(
        configDir: root.path,
        temporaryDirectory: root,
        bridge: FakeBridgeAdapter(
          accountClientFactory: (id, identity) =>
              FakeBridgeSessionClient(accountId: identity)
                ..fakeMailService = fakeMail,
        ),
        localAccountStore: accounts,
      );
      addTearDown(session.dispose);
      await session.bootstrap(triggerStartupRevalidation: false);

      final auth = session.current;
      final attachments = await createMailTemporaryDirectory(root: root);
      final boundEpoch = auth.activeMailBindingEpoch!;
      expect(boundEpoch, 1);

      // 1. 模拟 Core 收到 IMAP AUTHENTICATIONFAILED 后先清空内存绑定并递增 bindingEpoch -> 2。
      await fakeMail.clearCredential();
      final revBefore = auth.backgroundGrantRevision.value;
      await auth.clearStoredMailIfStale(failedBindingEpoch: boundEpoch);
      expect(await accounts.secrets.readMail(), isNull);
      expect(auth.backgroundGrantRevision.value, greaterThan(revBefore));
      expect(await attachments.exists(), isFalse);

      // 2. 并发换绑保护：新凭据已绑定到 epoch=3，旧请求携带 epoch=1 失败不得误删新凭据。
      await accounts.secrets.saveMail(
        const MailCredential(
          email: '20260011@buaa.edu.cn',
          password: 'fresh-password',
        ),
      );
      final rebound = await fakeMail.setCredential(
        email: '20260011@buaa.edu.cn',
        password: 'fresh-password',
      );
      auth.recordCoreMailBinding(
        rebound,
        email: '20260011@buaa.edu.cn',
        password: 'fresh-password',
      );
      await auth.clearStoredMailIfStale(failedBindingEpoch: boundEpoch);
      expect((await accounts.secrets.readMail())?.password, 'fresh-password');

      // 3. 云端轮换保护：Core 刚清空旧 epoch，安全存储已落盘云端新密码 -> 不得删除新密码，并恢复到 Core。
      final epochBeforeCloud = rebound.bindingEpoch;
      await fakeMail.clearCredential();
      await accounts.secrets.saveMail(
        const MailCredential(
          email: '20260011@buaa.edu.cn',
          password: 'cloud-rotated-password',
        ),
        notify: false,
      );
      await auth.clearStoredMailIfStale(failedBindingEpoch: epochBeforeCloud);
      expect(
        (await accounts.secrets.readMail())?.password,
        'cloud-rotated-password',
      );
      expect((await fakeMail.bindingStatus()).bound, isTrue);
      expect(
        fakeMail.restoredCredentials.last.password,
        'cloud-rotated-password',
      );
    },
  );

  test('P1-3 回归：退登与 notif_key 创建并发时不会重新落盘，且删除 notif_key 失败会向上报告', () async {
    final transport = _DelayedNotifReadTransport();
    final accounts = LocalAccountStore(SecureStorage(transport: transport));
    final account = await accounts.activate('20260012', 'pw');
    await accounts.attach(account, initialPrefs: {});
    final accountId = account.id;

    // 发起 readOrCreateNotificationKeyBase64，在异步 read 处挂起。
    final createFuture = accounts.secrets.readOrCreateNotificationKeyBase64();
    await transport.notifReadStarted.future;

    // 并发退登：detach() 推进 sessionEpoch，并等待在途 _edit 结束再执行最终删除。
    final signOutFuture = accounts.signOut();
    transport.notifReadGate.complete();

    await expectLater(createFuture, throwsA(isA<LocalAccountConflict>()));
    await signOutFuture;
    expect(await accounts.storage.read('notif_key.$accountId'), isNull);

    // 删除 notif_key 失败时，仍先清理 activeAccountId 索引，并向外报告删除错误。
    final account2 = await accounts.activate('20260012', 'pw');
    await accounts.attach(account2, initialPrefs: {});
    await accounts.secrets.readOrCreateNotificationKeyBase64();
    expect(await accounts.storage.read('notif_key.$accountId'), isNotNull);

    transport.failDeleteKey = 'notif_key.$accountId';
    await expectLater(
      accounts.signOut(),
      throwsA(isA<SecureMaterialException>()),
    );
    final index = await AccountSecretBox.readIndex(accounts.storage);
    expect(index.active, isNull);
  });
}

final class _DelayedNotifReadTransport extends MemorySecureStorageTransport {
  final notifReadStarted = Completer<void>();
  final notifReadGate = Completer<void>();
  var _pausedOnce = false;
  String? failDeleteKey;

  @override
  Future<String?> read(String key) async {
    if (!_pausedOnce && key.contains('notif_key.')) {
      _pausedOnce = true;
      notifReadStarted.complete();
      await notifReadGate.future;
    }
    return super.read(key);
  }

  @override
  Future<void> delete(String key) async {
    final target = failDeleteKey;
    if (target != null && key.endsWith(target)) {
      throw StateError('合成删除 notif_key 失败');
    }
    await super.delete(key);
  }
}

final class _DelayedWriteTransport extends _MemoryMaterialTransport {
  final firstWriteStarted = Completer<void>();
  final firstWriteGate = Completer<void>();
  var _pausedOnce = false;

  @override
  Future<void> write(String key, String value) async {
    if (!_pausedOnce && key.contains('mail_cred.')) {
      _pausedOnce = true;
      firstWriteStarted.complete();
      await firstWriteGate.future;
    }
    await super.write(key, value);
  }
}

final class _MemoryMaterialTransport extends MemorySecureStorageTransport {
  bool failDelete = false;

  @override
  Future<void> delete(String key) async {
    if (failDelete) throw StateError('合成删除失败');
    await super.delete(key);
  }
}

final class _RecordingMailService implements MailService {
  MailBindingStatus _status = const MailBindingStatus(
    aliases: [],
    bound: false,
    bindingEpoch: 0,
  );
  final List<({String email, String password, List<String> aliases})>
  restoredCredentials = [];
  int clearCalls = 0;

  @override
  Future<MailBindingStatus> bindingStatus() async => _status;

  @override
  Future<MailBindingStatus> setCredential({
    required String email,
    required String password,
    List<String> aliases = const [],
  }) async {
    restoredCredentials.add((
      email: email,
      password: password,
      aliases: List<String>.of(aliases),
    ));
    _status = MailBindingStatus(
      aliases: List<String>.of(aliases),
      bound: true,
      email: email,
      bindingEpoch: _status.bindingEpoch + 1,
    );
    return _status;
  }

  @override
  Future<MailBindingStatus> clearCredential() async {
    clearCalls++;
    _status = MailBindingStatus(
      aliases: const [],
      bound: false,
      bindingEpoch: _status.bindingEpoch + 1,
    );
    return _status;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
