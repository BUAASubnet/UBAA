import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/materials.dart';
import 'package:ubaa_test_support/recovery.dart' as offline;
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('签到二维码状态查询共用正在进行的强刷且保持静默', () async {
    final pause = AsyncPause();
    final client = FakeBridgeSessionClient()
      ..corePauseFor = ((id) => id == CoreSlotId.signinToday ? pause : null);
    final session = AppSession(
      configDir: '/tmp/ubaa-signin-poll',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    session.store.signinToday.seed(
      const FeatureResult.empty(),
      updatedAt: DateTime.now(),
    );
    final first = session.current.checkSigninSigned('fixture-course');
    await pause.reached;
    final second = session.current.checkSigninSigned('fixture-course');
    expect(
      session.store.signinToday.value.activity,
      SyncActivity.silentRevalidating,
    );
    expect(
      client.fetchedCoreSlots.where((id) => id == CoreSlotId.signinToday),
      hasLength(1),
    );
    pause.release();
    expect(await Future.wait([first, second]), [false, false]);
  });

  test(
    '冷启动携带 BootstrapSnapshot 在切入 AppPhase.home 前同步灌入首页槽位（0 帧骨架屏）并仅触发 1 次静默重验',
    () async {
      final pause = AsyncPause();
      final client = FakeBridgeSessionClient(accountId: '2020001');
      client.corePauseFor = (id) =>
          id == CoreSlotId.scheduleToday ? pause : null;
      client.remoteCoreData[CoreSlotId.scheduleToday] =
          const FeatureResult.success(
            summary: '今日 2 门课',
            details: <FeatureDetail>[FeatureDetail(title: '数字逻辑')],
          );

      final adapter = FakeBridgeAdapter(
        accountClientFactory: (_, _) => client,
        bootstrapByAccount: <String, BootstrapData>{
          '2020001': sampleBootstrapData(
            accountId: '2020001',
            todayDetails: const <FeatureDetail>[FeatureDetail(title: '缓存高数')],
            homeTodos: <HomeTodo>[
              HomeTodo(
                id: 'todo-1',
                feature: FeatureId.spoc,
                title: '实验报告',
                subtitle: 'SPOC',
                statusLabel: '待提交',
                timeLabel: '明天 12:00',
                sortTime: DateTime.utc(2026, 9, 22),
                navigation: const FeatureReadNavigation(
                  feature: FeatureId.spoc,
                  query: FeatureQuery(),
                ),
              ),
            ],
          ),
        },
      );

      final accounts = MemoryLocalAccountStore(
        initialAccount: const LocalAccount(
          id: 'id-2020001',
          username: '2020001',
        ),
      );
      final session = AppSession(
        configDir: '/tmp/ubaa-startup',
        bridge: adapter,
        localAccountStore: accounts,
      );
      addTearDown(session.dispose);

      final observedOnHomeFlip =
          <({bool hasSchedule, bool hasTodos, bool showsSpinner})>[];
      session.phase.addListener(() {
        if (session.phase.value == AppPhase.home) {
          observedOnHomeFlip.add((
            hasSchedule: session.store.scheduleToday.value.hasData,
            hasTodos: session.store.homeTodos.value.hasData,
            showsSpinner: session.store.scheduleToday.value.showsSpinner,
          ));
        }
      });

      await session.bootstrap();
      expect(session.phase.value, AppPhase.home);
      expect(observedOnHomeFlip, [
        (hasSchedule: true, hasTodos: true, showsSpinner: false),
      ]);
      expect(
        session.store.scheduleToday.value.data?.details.single.title,
        '缓存高数',
      );
      expect(session.user.value?.username, '2020001');

      // 启动静默重验只触发 1 次且不显示转圈
      await pause.reached;
      expect(
        session.store.scheduleToday.value.activity,
        SyncActivity.silentRevalidating,
      );
      expect(session.store.scheduleToday.value.showsSpinner, isFalse);
      pause.release();
      await Future<void>.delayed(Duration.zero);

      expect(
        client.fetchedCoreSlots
            .where((id) => id == CoreSlotId.scheduleToday)
            .length,
        1,
      );
      expect(
        session.store.scheduleToday.value.data?.details.single.title,
        '数字逻辑',
      );
    },
  );

  test('SecureMaterialStore 锁定或密钥缺失时安全回退登录页而非崩溃', () async {
    final accounts =
        MemoryLocalAccountStore(
            initialAccount: const LocalAccount(id: 'id-1', username: 'user1'),
          )
          ..cacheKeyError = const CredentialVaultException(
            CredentialVaultErrorCode.unavailable,
          );
    final adapter = FakeBridgeAdapter();
    final session = AppSession(
      configDir: '/tmp/ubaa-locked',
      bridge: adapter,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap();
    expect(session.phase.value, AppPhase.login);
    expect(adapter.openedPreAuthClients, hasLength(1));
    expect(adapter.accountClients, isEmpty);
  });

  test('openAccount 异常（库损坏/身份不匹配）安全回退登录页并释放资源', () async {
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id-1', username: 'user1'),
    );
    final adapter = FakeBridgeAdapter()
      ..openAccountError = const BackendException(UbaaErrorCode.internalError);
    final session = AppSession(
      configDir: '/tmp/ubaa-corrupt',
      bridge: adapter,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap();
    expect(session.phase.value, AppPhase.login);
    expect(adapter.openedPreAuthClients, hasLength(1));
  });

  test('交互式登录保留本地账号并按 rememberPassword 保存凭据且预填快照进入主页', () async {
    final accounts = MemoryLocalAccountStore();
    final vault = MemoryCredentialVault();
    final preAuthClient = FakeBridgeSessionClient(accountId: '2020999');
    final adapter = FakeBridgeAdapter(openClientFactory: () => preAuthClient);

    final session = AppSession(
      configDir: '/tmp/ubaa-login',
      bridge: adapter,
      localAccountStore: accounts,
      credentialVault: vault,
    );
    addTearDown(session.dispose);

    await session.bootstrap();
    expect(session.phase.value, AppPhase.login);

    await session.login(
      const LoginInput(
        username: '2020999',
        password: 'secret',
        rememberPassword: true,
        autoLogin: true,
      ),
      triggerStartupRevalidation: false,
    );

    expect(session.phase.value, AppPhase.home);
    expect(session.user.value?.username, '2020999');
    expect((await accounts.read())?.account?.username, '2020999');
    final saved = await vault.read();
    expect(saved?.username, '2020999');
    expect(saved?.autoLogin, isTrue);
    expect(session.store.scheduleToday.value.hasData, isTrue);
  });

  test('Contract 版本不匹配拒绝打开登录客户端', () async {
    final badClient = FakeBridgeSessionClient(contractVersion: 99);
    final adapter = FakeBridgeAdapter(openClientFactory: () => badClient);
    final session = AppSession(
      configDir: '/tmp/ubaa-bad-contract',
      bridge: adapter,
    );
    addTearDown(session.dispose);

    await expectLater(
      session.bootstrap(),
      throwsA(
        isA<InitializationException>().having(
          (e) => e.failure,
          'failure',
          InitializationFailure.bridgeIncompatible,
        ),
      ),
    );
    expect(badClient.disposeCalls, 1);
  });

  test('取消记住密码后冷启动进入登录页', () async {
    final accounts = MemoryLocalAccountStore();
    final adapter = FakeBridgeAdapter();
    AppSession open() => AppSession(
      configDir: '/tmp/ubaa-session-only',
      bridge: adapter,
      localAccountStore: accounts,
    );
    final session = open();
    addTearDown(session.dispose);
    await session.bootstrap();
    await session.login(
      const LoginInput(username: 'fixture-user', password: 'secret'),
      triggerStartupRevalidation: false,
    );
    expect(session.phase.value, AppPhase.home);
    expect((await accounts.read())?.canRestore, isFalse);
    final restarted = open();
    addTearDown(restarted.dispose);
    await restarted.bootstrap();
    expect(restarted.phase.value, AppPhase.login);
  });

  test(
    '记住密码登录搭配 MaterialCredentialStore 时先写凭据再保留会话，canRestore 保持 true',
    () async {
      final materials = syntheticMaterials(offline.MemoryMaterials());
      await materials.probe();
      final accounts = MobileAccountStateStore(materials);
      final vault = PlatformCredentialVault(
        store: MaterialCredentialStore(materials),
      );
      final openClient = FakeBridgeSessionClient();
      final accountClient = FakeBridgeSessionClient(accountId: '2020888')
        ..savedSession = true;
      final adapter = FakeBridgeAdapter(
        openClientFactory: () => openClient,
        accountClientFactory: (_, _) => accountClient,
      );

      final session = AppSession(
        configDir: '/tmp/ubaa-login-can-restore',
        bridge: adapter,
        localAccountStore: accounts,
        credentialVault: vault,
      );
      addTearDown(session.dispose);

      await session.bootstrap();
      expect(session.phase.value, AppPhase.login);

      await session.login(
        const LoginInput(
          username: '2020888',
          password: 'secret',
          rememberPassword: true,
          autoLogin: false,
        ),
        triggerStartupRevalidation: false,
      );

      final retained = await accounts.read();
      expect(retained?.account?.username, '2020888');
      expect(retained?.canRestore, isTrue);
      expect(retained?.generation, 1);
      final saved = await vault.read();
      expect(saved?.username, '2020888');
      expect(saved?.password, 'secret');
    },
  );
}
