import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

const _login = LoginInput(
  username: 'fixture-user',
  password: 'fixture-password',
);

// 账号索引可用，单独模拟助手装配时的安全存储能力探测结果。
class _Materials extends SecureMaterialStore {
  _Materials(MemoryMaterials transport)
    : super(
        transport: transport,
        coordinator: syntheticMaterials(transport).coordinator,
      );
  bool enabled = false;
  @override
  bool get isAvailable => enabled && super.isAvailable;
}

void main() {
  test('启动时安全存储尚不可用，原地重认证成功后补建完整助手', () async {
    final materials = _Materials(MemoryMaterials());
    await materials.probe();
    final accounts = SecureLocalAccountStore(materials);
    await accounts.retain(_login.username, retainSession: true);
    await AiProfileStore.fromSnapshot(
      accounts,
      (await accounts.capture())!,
    ).setAssistantEnabled(true);
    final session = AppSession(
      configDir: '/fixture',
      bridge: FakeBridgeAdapter(),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    expect(session.phase.value, AppPhase.home);
    final events = <AiService?>[];
    session.assistantListenable.addListener(
      () => events.add(session.assistant),
    );
    expect(session.assistant, isNull);
    await session.reauthenticateInPlace(_login);
    expect(session.assistant, isNull);
    materials.enabled = true;
    await session.reauthenticateInPlace(_login);
    final assistant = session.assistant;
    expect(assistant, isA<AccountAssistant>());
    expect(events, [assistant]);
    final current = assistant as AccountAssistant;
    expect(current.resources, same(session.store));
    expect(current.records!.client, same(session.activeClient));
    expect(current.business, isNotNull);
    expect(current.configDir, '/fixture');
    expect(await current.profiles(), isEmpty);
  });

  test('助手通知区分同号原地换绑、显式登录前拆除、登出和销毁', () async {
    final accounts = await savedAccounts();
    final session = AppSession(
      configDir: '/fixture',
      bridge: FakeBridgeAdapter(),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    final events = <AiService?>[];
    session.assistantListenable.addListener(() {
      expect(session.assistantListenable.value, same(session.assistant));
      events.add(session.assistant);
    });
    await session.bootstrap(triggerStartupRevalidation: false);
    await session.setAssistantEnabled(true);
    final first = session.assistant!;
    final generation = session.accountGeneration;
    await expectLater(
      session.reauthenticateInPlace(
        const LoginInput(
          username: 'another-user',
          password: 'fixture-password',
        ),
      ),
      throwsA(isA<BackendException>()),
    );
    expect(events, [first]);
    await session.reauthenticateInPlace(_login);
    final rebound = session.assistant!;
    expect(rebound, isNot(same(first)));
    expect(session.accountGeneration, generation);
    expect(events, [first, rebound]);
    await session.login(_login, triggerStartupRevalidation: false);
    final replacement = session.assistant!;
    expect(session.accountGeneration, greaterThan(generation));
    expect(events, [first, rebound, null, replacement]);
    final logout = session.logout();
    expect(events.last, isNull);
    await logout;
    await session.login(_login, triggerStartupRevalidation: false);
    final last = session.assistant!;
    await session.dispose();
    expect(events, [first, rebound, null, replacement, null, last, null]);
  });

  test('账号失效在登录页切换前撤销并通知助手', () async {
    final client = FakeBridgeSessionClient();
    final session = AppSession(
      configDir: '/fixture',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: await savedAccounts(),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    await session.setAssistantEnabled(true);
    final previous = session.assistant!;
    final login = Completer<void>();
    final removals = <AppPhase>[];
    session.phase.addListener(() {
      if (session.phase.value == AppPhase.login) login.complete();
    });
    session.assistantListenable.addListener(() {
      if (session.assistant == null) removals.add(session.phase.value);
    });
    client.emitEvent(const AccountInvalidatedEvent(reason: '账号失效'));
    await login.future;
    expect(removals, [AppPhase.home]);
    await expectLater(previous.profiles(), throwsA(isA<AiException>()));
  });
}
