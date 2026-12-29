import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart' show defaultConfigDirectory;
import 'package:ubaa_app/shared_accounts.dart';
import 'package:ubaa_app/src/session/account_lifecycle.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        BridgeAccountMaterial,
        BridgeDesktopAccounts,
        BridgeDesktopCredential,
        BridgeDesktopState;
import 'package:ubaa_test_support/ubaa_test_support.dart';

const _id = '0123456789abcdef0123456789abcdef';

final class _Accounts implements BridgeDesktopAccounts {
  _Accounts(this.directory);
  final String directory;
  BridgeDesktopState? state;
  final slots = <BridgeAccountMaterial, String>{};
  BridgeDesktopCredential? saved;
  int clears = 0;

  @override
  Future<String> configDirectory() async => directory;
  @override
  Future<String> coordinationDirectory() async => directory;
  @override
  Future<bool> reconcile() async => false;
  @override
  Future<void> probe() async {}
  @override
  Future<BridgeDesktopState?> capture() async => state;

  @override
  Future<BridgeDesktopState?> bind({
    required int expected,
    String? id,
    String? username,
    required bool canRestore,
  }) async =>
      state?.revision == expected &&
          id == state?.id &&
          username == state?.username &&
          state?.canRestore == canRestore
      ? state
      : null;

  @override
  Future<Uint8List> cacheKey({
    required String id,
    required String username,
    int? expected,
  }) async {
    expect(expected, state!.revision);
    expect(id, state!.id);
    return Uint8List.fromList(List.filled(32, 7));
  }

  void change(int revision, {bool restore = true, CampusPreference? campus}) {
    state = BridgeDesktopState(
      directory: directory,
      id: _id,
      username: 'fixture',
      canRestore: restore,
      revision: revision,
      mailRevision: 0,
      campusPreference: campus,
    );
  }

  @override
  Future<BridgeDesktopState> login({
    int? expected,
    required BridgeDesktopCredential credential,
    required bool remember,
  }) async {
    expect(expected, state?.revision ?? 0);
    saved = remember ? credential : null;
    change(expected! + 1, restore: remember);
    return state!;
  }

  @override
  Future<BridgeDesktopCredential?> credential({int? restore}) async => saved;

  @override
  Future<String?> readMaterial({
    required int expected,
    required BridgeAccountMaterial slot,
  }) async {
    expect(expected, state!.revision);
    return slots[slot];
  }

  @override
  Future<void> writeMaterial({
    required int expected,
    required BridgeAccountMaterial slot,
    String? previous,
    String? value,
  }) async {
    expect(expected, state!.revision);
    expect(previous, slots[slot]);
    if (value == null) {
      slots.remove(slot);
    } else {
      slots[slot] = value;
    }
  }

  @override
  Future<BridgeDesktopState> revoke({int? expected}) async {
    expect(expected, state!.revision);
    change(expected! + 1, restore: false);
    return state!;
  }

  @override
  Future<void> clearLocal({required int expected, required String id}) async {
    expect(state!.canRestore, isFalse);
    expect(expected, state!.revision);
    expect(id, state!.id);
    clears++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory directory;
  late _Accounts backend;
  late SessionPlatformCapabilities capabilities;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('ubaa_desktop_test_');
    backend = _Accounts(directory.path);
    capabilities = await desktopSessionCapabilities(backend: backend);
  });
  tearDown(() async => directory.delete(recursive: true));

  test('桌面登录一次提交身份与凭据，材料读写比较原值，取消切号不清除数据', () async {
    final accounts = capabilities.accountStore!;
    final lifecycle = AccountLifecycle(
      directory: directory.path,
      store: accounts,
      vault: capabilities.credentialVault,
      useNativeAgenda: false,
    );
    final binding = await lifecycle.completeLoginAndActivate(
      const LoginInput(
        username: 'fixture',
        password: 'synthetic-only',
        rememberPassword: true,
        autoLogin: true,
      ),
      const UserSummary(username: 'fixture'),
      (activation) async {
        expect(activation.key.first, 7);
        return activation.binding!;
      },
    );
    expect(defaultConfigDirectory(), directory.path);
    expect(binding.directory, directory.path);
    expect((await capabilities.credentialVault.read())?.autoLogin, isTrue);
    final profiles = AiProfileStore.fromBinding(binding);
    await profiles.setAssistantEnabled(true);
    await profiles.setAssistantEnabled(false);
    expect(await profiles.assistantEnabled(), isFalse);
    final mail = MailCredentialStore.fromBinding(binding);
    await mail.save(
      const MailCredential(
        email: 'fixture@example.invalid',
        password: 'synthetic-only',
      ),
    );
    await mail.updateAliases(['alias@example.invalid']);
    expect((await mail.read())?.aliases, ['alias@example.invalid']);
    await mail.clear();
    expect(await mail.read(), isNull);
    await expectLater(
      lifecycle.completeLoginAndActivate(
        const LoginInput(username: 'other', password: 'synthetic-only'),
        const UserSummary(username: 'other'),
        (_) async => fail('取消切号后不能激活'),
        confirmSwitch: () async => false,
      ),
      throwsA(isA<AccountSwitchCancelled>()),
    );
    expect(backend.clears, 0);
    await lifecycle.logoutAccount(
      account: binding.account,
      snapshot: binding.snapshot,
      clearAccount: true,
      logout: (_) async {},
    );
    expect(backend.clears, 1);
    await expectLater(profiles.load(), throwsA(isA<LocalAccountConflict>()));
  });

  test('驻留桌面在前台核对命令登录、校区修改与退出，不反向注销新账号', () async {
    final bridge = FakeBridgeAdapter();
    final session = AppSession(
      configDir: directory.path,
      bridge: bridge,
      localAccountStore: capabilities.accountStore,
      credentialVault: capabilities.credentialVault,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    expect(session.phase.value, AppPhase.login);
    backend.change(1);
    await session.onForegroundResumed(online: false);
    expect(session.phase.value, AppPhase.home);
    final client = bridge.accountClients[_id]!;
    expect(client.boundGeneration, 1);
    expect(client.boundAuthorityDirectory, directory.path);
    backend.change(1, campus: CampusPreference.hangzhou);
    await session.onForegroundResumed(online: false);
    expect(
      session.accountScope.value.campusPreference,
      CampusPreference.hangzhou,
    );
    backend.change(2);
    await session.onForegroundResumed(online: false);
    expect(client.disposeCalls, 1);
    expect(client.logoutCalls, 0);
    expect(bridge.accountClients[_id]!.boundGeneration, 2);
    final changed = Completer<void>();
    session.phase.addListener(() {
      if (session.phase.value == AppPhase.login && !changed.isCompleted)
        changed.complete();
    });
    backend.change(3, restore: false);
    await File('${directory.path}/changes.v1').writeAsString('');
    await changed.future.timeout(const Duration(seconds: 5));
    expect(session.localAccountId, isNull);
    expect(bridge.accountClients[_id]!.logoutCalls, 0);
  });
}
