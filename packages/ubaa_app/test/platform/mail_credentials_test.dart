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
    final accounts = syntheticMaterials(transport);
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
    final accounts = syntheticMaterials(transport);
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

    var webViewCleared = 0;
    session.clearPlatformState = (_) async {
      webViewCleared++;
    };

    await session.logout();

    expect(webViewCleared, 1);
    expect(await accounts.storage.read('mail_cred.$accountId'), isNotNull);
  });

  test('AccountSecretBox 邮箱变更经 _edit 串行化，不发生交错覆盖；解绑清理临时附件目录', () async {
    final transport = _DelayedWriteTransport();
    final accounts = syntheticMaterials(transport);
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

    await features.mailAccess!.unbind();
    expect(fakeMail.clearCalls, 1);
    expect(await mailTmp.exists(), isFalse);
  });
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

final class _MemoryMaterialTransport implements SecureStorageTransport {
  final Map<String, String> _values = <String, String>{};
  @override
  Future<Map<String, String>> readAll() async => Map.of(_values);
  bool failDelete = false;

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (failDelete) throw StateError('simulated keychain delete failure');
    _values.remove(key);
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
