import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/command.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

import 'fixtures.dart';

class _LoginIdentity extends FakeBridgeOpaque
    implements BridgeCommandLoginIdentity {
  @override
  void dispose() {}
}

class _LoginClient extends FakeCommandClient {
  _LoginClient()
    : super((_) async => FakeCommandAttempt(FakeCommandResult('logged_in')));
  final events = <String>[];

  @override
  Future<void> releaseSharedAccountForLogin() async => events.add('prepare');

  @override
  Future<void> activateAccountShared({
    required String accountId,
    required String expectedIdentity,
    required List<int> cacheKey,
    required BridgeSharedAccount scope,
  }) async => events.add('activate');

  @override
  Future<BridgeCommandAttempt> executeCommand({
    required BridgeCommand command,
    String? expectedIdentity,
  }) {
    events.add('login');
    return super.executeCommand(command: command);
  }

  @override
  Future<BridgeCommandLoginIdentity> takeCommandLoginIdentity() async =>
      _LoginIdentity();

  @override
  Future<String> commandLoginUsername({
    required BridgeCommandLoginIdentity identity,
  }) async => 'synthetic-b';

  @override
  Future<void> consumeCommandLoginIdentity({
    required BridgeCommandLoginIdentity identity,
  }) async => events.add('register');

  @override
  Future<void> bindIbuaaTicketKey({String? accountId, Uint8List? key}) async {
    events.add('bind');
    await super.bindIbuaaTicketKey(accountId: accountId, key: key);
  }
}

void main() {
  setUpAll(() => RustLib.initMock(api: FakeCommandApi()));

  test('未登记账号的显式退出创建受限撤销版本并保留成功退出码', () async {
    final fixture = await commandRuntimeFixture(retain: false);
    final io = FakeCommandIo();
    final command = FakeCommand(
      BridgeCommandClass.explicitAuth,
      auth: BridgeCommandAuth.logout,
    );
    final client = FakeCommandClient(
      (_) async => FakeCommandAttempt(FakeCommandResult('logged_out')),
    );
    try {
      final runtime = CommandRuntime(
        io: io,
        parse: ({required argv, required remainingMillis}) => command,
        openMaterials: (_) async => fixture.environment,
        openClient: ({required configDir}) async => client,
      );
      expect(await runtime.run(['ubaa-cli', 'auth', 'logout']), 0);
      expect(client.attempts, 1);
      expect(client.logouts, 0);
      final state = (await fixture.accounts.capture())!.state;
      expect(state.account, null);
      expect(state.canRestore, false);
    } finally {
      await fixture.root.delete(recursive: true);
    }
  });
  test('命令验证后用一次代次登记、激活账号库并绑定密钥', () async {
    final fixture = await commandRuntimeFixture();
    final previous = (await fixture.accounts.capture())!;
    final client = _LoginClient();
    final command = FakeCommand(
      BridgeCommandClass.explicitAuth,
      auth: BridgeCommandAuth.login,
    );
    final runtime = CommandRuntime(
      io: FakeCommandIo(),
      parse: ({required argv, required remainingMillis}) => command,
      openMaterials: (_) async => fixture.environment,
      openClient: ({required configDir}) async => client,
    );

    expect(await runtime.run(['ubaa-cli', 'auth', 'login']), 0);
    expect(client.events, ['prepare', 'login', 'register', 'activate', 'bind']);
    expect(
      (await fixture.accounts.capture())!.state.generation,
      previous.state.generation + 1,
    );
    expect(client.ticketAccounts, ['synthetic-b']);
    expect(
      (await fixture.accounts.capture())?.state.account?.username,
      'synthetic-b',
    );
  });
}
