import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('同账号原地重认证仅成功后替换助手，新助手能读原配置且旧助手失效', () async {
    final accounts = await savedAccounts() as MobileAccountStateStore;
    final client = FakeBridgeSessionClient();
    final session = AppSession(
      configDir: '/fixture',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    await session.setAssistantEnabled(true);
    final previous = session.assistant!;
    final reader = (previous as AccountAssistant).resources!;
    expect(reader, same(session.store));
    expect(reader.activeBridgeClient, same(client));
    await previous.save(
      const AiModelProfile(
        consentConfirmed: true,
        id: '',
        name: '原服务',
        baseUrl: 'https://example.invalid',
        model: 'fixture-model',
      ),
      'fixture-key',
    );
    final target = (await previous.profiles()).single;
    const login = LoginInput(
      username: 'fixture-user',
      password: 'fixture-password',
    );
    client.loginError = const BackendException(
      UbaaErrorCode.invalidCredentials,
    );
    await expectLater(
      session.reauthenticateInPlace(login),
      throwsA(isA<BackendException>()),
    );
    expect(session.assistant, same(previous));
    expect((await previous.profiles()).single.id, target.id);

    client.loginError = null;
    client.loginOutcome = const BridgeLoginOutcome(
      readiness: BridgeLoginReadiness.allReady,
      routes: [],
      profile: BridgeUserProfile(username: 'fixture-other'),
    );
    await expectLater(
      session.reauthenticateInPlace(login),
      throwsA(isA<BackendException>()),
    );
    expect(session.assistant, same(previous));
    expect((await previous.profiles()).single.id, target.id);

    client.loginOutcome = null;
    await session.reauthenticateInPlace(login);
    final current = session.assistant!;
    expect((await current.profiles()).single.id, target.id);
    expect(current, isNot(same(previous)));
    expect((current as AccountAssistant).resources, same(reader));
    await expectLater(previous.profiles(), throwsA(isA<AiException>()));
    await expectLater(
      previous.draft('合成通知', expectedProfile: target),
      throwsA(isA<AiException>()),
    );
    await session.logout();
    await expectLater(current.profiles(), throwsA(isA<AiException>()));
  });

  test('启动恢复后尚未使用的助手不能续接同名账号的新登录', () async {
    final accounts = await savedAccounts() as MobileAccountStateStore;
    final session = AppSession(
      configDir: '/fixture',
      bridge: FakeBridgeAdapter(),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    await session.setAssistantEnabled(true);
    final previous = session.assistant!;
    await accounts.signOut();
    await accounts.retain('fixture-user', retainSession: true);
    await expectLater(previous.profiles(), throwsA(isA<AiException>()));
  });

  test('重认证后尚未使用的新助手不能续接下一次同名显式登录', () async {
    final accounts = await savedAccounts() as MobileAccountStateStore;
    final session = AppSession(
      configDir: '/fixture',
      bridge: FakeBridgeAdapter(),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    await session.setAssistantEnabled(true);
    await session.reauthenticateInPlace(
      const LoginInput(username: 'fixture-user', password: 'fixture-password'),
    );
    final current = session.assistant!;
    await accounts.signOut();
    await accounts.retain('fixture-user', retainSession: true);
    await expectLater(current.profiles(), throwsA(isA<AiException>()));
  });

  test('AppSession 暴露 32hex localAccountId，登录保留资料且取消记住密码清空凭据', () async {
    final accounts = MemoryLocalAccountStore();
    final vault = MemoryCredentialVault();
    await vault.save(
      const Credential(username: 'old', password: 'pw', autoLogin: true),
    );
    final preAuthClient = FakeBridgeSessionClient(accountId: '2020111')
      ..loginOutcome = const BridgeLoginOutcome(
        readiness: BridgeLoginReadiness.allReady,
        routes: <BridgeRouteLoginResult>[],
        profile: BridgeUserProfile(
          username: '2020111',
          name: '张三',
          schoolId: '2020111',
        ),
      );
    final adapter = FakeBridgeAdapter(
      openClientFactory: () => preAuthClient,
      bootstrapByAccount: {
        '2020111': sampleBootstrapData(accountId: '2020111', displayName: null),
      },
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-profile-reg',
      bridge: adapter,
      localAccountStore: accounts,
      credentialVault: vault,
    );
    addTearDown(session.dispose);

    await session.bootstrap();
    await session.login(
      const LoginInput(
        username: '2020111',
        password: 'secret',
        rememberPassword: false,
        autoLogin: false,
      ),
      triggerStartupRevalidation: false,
    );

    expect(session.localAccountId, 'id-2020111');
    expect(session.user.value?.displayName, '张三');
    expect(await vault.read(), isNull);
  });

  test('campusProfile 与 portalIdentity 更新同步刷新 user 且不将槽位标记为可见', () async {
    final client = FakeBridgeSessionClient(accountId: '2020222');
    final adapter = FakeBridgeAdapter(accountClientFactory: (_, _) => client);
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(
        id: '0123456789abcdef0123456789abcdef',
        username: '2020222',
      ),
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-profile-sync',
      bridge: adapter,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    expect(session.store.campusProfile.isVisible, isFalse);
    expect(session.store.portalIdentity.isVisible, isFalse);

    client.remoteCoreData[CoreSlotId.campusProfile] = const UserSummary(
      username: '2020222',
      displayName: '李四',
      schoolId: '2020222',
    );
    client.remoteCoreData[CoreSlotId.portalIdentity] = PortalIdentity(
      identity: '硕士研究生',
      department: '人工智能学院',
      fetchedAt: DateTime.utc(2026, 9, 21),
    );

    await session.store.refreshCoreSlot(CoreSlotId.campusProfile);
    await session.store.refreshCoreSlot(CoreSlotId.portalIdentity);

    expect(session.user.value?.displayName, '李四');
    expect(session.user.value?.department, '人工智能学院');
    expect(session.user.value?.idCardTypeName, '硕士研究生');
    expect(session.store.campusProfile.isVisible, isFalse);
    expect(session.store.portalIdentity.isVisible, isFalse);
  });

  test('reauthenticateInPlace 失败时不退出主页，成功后清除 needsInteraction', () async {
    final client = FakeBridgeSessionClient(accountId: '2020333');
    final adapter = FakeBridgeAdapter(accountClientFactory: (_, _) => client);
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(
        id: 'fedcba9876543210fedcba9876543210',
        username: '2020333',
      ),
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-reauth',
      bridge: adapter,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    client.emitEvent(const AuthNeedsInteractionEvent(reason: '会话已过期'));
    expect(session.needsInteraction.value, '会话已过期');

    client.loginError = const BackendException(
      UbaaErrorCode.invalidCredentials,
    );
    await expectLater(
      session.reauthenticateInPlace(
        const LoginInput(username: '2020333', password: 'bad'),
      ),
      throwsA(isA<BackendException>()),
    );
    expect(session.phase.value, AppPhase.home);

    client.loginError = null;
    await session.reauthenticateInPlace(
      const LoginInput(username: '2020333', password: 'good'),
    );
    expect(session.phase.value, AppPhase.home);
    expect(session.needsInteraction.value, isNull);
  });
}
