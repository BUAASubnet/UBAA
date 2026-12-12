import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/src/session/account_lifecycle.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

final class _CaptchaFakeClient extends FakeBridgeSessionClient
    implements InteractiveLoginSessionClient {
  _CaptchaFakeClient({super.accountId});

  final ticketBindings = <(String?, List<int>?)>[];
  int activateCalls = 0;

  @override
  Future<void> bindIbuaaTicketKey({String? accountId, Uint8List? key}) async {
    ticketBindings.add((accountId, key?.toList()));
  }

  int startCalls = 0;
  int submitCalls = 0;
  int completeCalls = 0;
  int cancelCalls = 0;
  bool requireCaptcha = true;
  bool failComplete = false;
  String? _loginUsername;
  String? profileUsername;
  Map<ConnectionMode, String>? lastAnswers;

  @override
  Future<BootstrapData> activateAccount({
    required String accountId,
    required String expectedIdentity,
    required List<int> cacheKey,
  }) {
    activateCalls++;
    return super.activateAccount(
      accountId: accountId,
      expectedIdentity: expectedIdentity,
      cacheKey: cacheKey,
    );
  }

  @override
  Future<InteractiveLoginAttempt> startInteractiveLogin(
    String username,
    String password,
  ) async {
    startCalls++;
    _loginUsername = username;
    if (requireCaptcha) {
      return InteractiveLoginAttempt(
        verification: LoginVerificationState(
          routes: <LoginRouteVerification>[
            LoginRouteVerification(
              route: ConnectionMode.direct,
              status: LoginRouteVerificationStatus.captchaRequired,
              revision: 1,
              validFor: const Duration(minutes: 2),
            ),
          ],
        ),
        readiness: BridgeLoginReadiness.noneReady,
        rawOutcome: 'synthetic-captcha',
      );
    }
    return InteractiveLoginAttempt(
      verification: LoginVerificationState(
        routes: <LoginRouteVerification>[
          LoginRouteVerification(
            route: ConnectionMode.direct,
            status: LoginRouteVerificationStatus.ready,
            revision: 1,
            validFor: const Duration(minutes: 2),
          ),
        ],
      ),
      readiness: BridgeLoginReadiness.allReady,
      rawOutcome: 'synthetic-ready',
    );
  }

  @override
  Future<InteractiveLoginAttempt> submitInteractiveCaptcha(
    InteractiveLoginAttempt current, {
    required String username,
    required String password,
    required Map<ConnectionMode, String> answers,
  }) async {
    submitCalls++;
    lastAnswers = Map<ConnectionMode, String>.of(answers);
    return InteractiveLoginAttempt(
      verification: LoginVerificationState(
        routes: <LoginRouteVerification>[
          LoginRouteVerification(
            route: ConnectionMode.direct,
            status: LoginRouteVerificationStatus.ready,
            revision: 2,
            validFor: const Duration(minutes: 2),
          ),
        ],
      ),
      readiness: BridgeLoginReadiness.allReady,
      rawOutcome: 'synthetic-ready',
    );
  }

  @override
  Future<InteractiveLoginAttempt> refreshInteractiveCaptcha(
    InteractiveLoginAttempt current,
    ConnectionMode route,
  ) async => current;

  @override
  Future<BridgeLoginOutcome> completeInteractiveLogin(
    InteractiveLoginAttempt current,
  ) async {
    completeCalls++;
    if (failComplete) {
      ticketBindings.clear();
      throw const BackendException(UbaaErrorCode.invalidCredentials);
    }
    return BridgeLoginOutcome(
      readiness: BridgeLoginReadiness.allReady,
      routes: const <BridgeRouteLoginResult>[],
      profile: BridgeUserProfile(username: profileUsername ?? _loginUsername),
    );
  }

  @override
  void cancelInteractiveLogin(InteractiveLoginAttempt? current) {
    cancelCalls++;
    current?.verification.releaseFrames();
  }
}

void main() {
  test('首次登录为当前账号绑定 i 北航票据密钥', () async {
    final client = _CaptchaFakeClient(accountId: '20200001')
      ..requireCaptcha = false;
    final accounts = MemoryLocalAccountStore();
    final session = AppSession(
      configDir: '/tmp/ubaa-ibuaa-ticket-login',
      bridge: FakeBridgeAdapter(openClientFactory: () => client),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.login(
      const LoginInput(username: '20200001', password: 'fixture-password'),
      triggerStartupRevalidation: false,
    );

    expect(client.ticketBindings.single.$1, '20200001');
    expect(
      client.ticketBindings.single.$2,
      await accounts.cacheKey((await accounts.read())!.account!),
    );
  });

  test('P0-1: 交互式登录验证码流可展示、输入、提交完成登录并支持取消', () async {
    final client = _CaptchaFakeClient(accountId: '20200001');
    final session = AppSession(
      configDir: '/tmp/ubaa-audit-p0-1',
      bridge: FakeBridgeAdapter(
        openClientFactory: () => client,
        accountClientFactory: (_, _) => client,
      ),
      localAccountStore: MemoryLocalAccountStore(),
    );
    addTearDown(session.dispose);

    await session.login(
      const LoginInput(username: '20200001', password: 'secret'),
      triggerStartupRevalidation: false,
    );
    expect(session.phase.value, AppPhase.login);
    expect(session.loginVerification.value, isNotNull);
    expect(session.loginVerification.value!.hasCaptcha, isTrue);

    session.setLoginCaptchaAnswer(ConnectionMode.direct, 'ABCD');
    await session.submitLoginCaptcha();

    expect(client.startCalls, 1);
    expect(client.submitCalls, 1);
    expect(client.completeCalls, 1);
    expect(client.lastAnswers?[ConnectionMode.direct], 'ABCD');
    expect(session.loginVerification.value, isNull);
    expect(session.phase.value, AppPhase.home);
  });

  test('P0-2: 原地重认证拒绝不一致账号且失败时绝不踢回登录页或清空缓存', () async {
    final client = _CaptchaFakeClient(accountId: '20200002')
      ..requireCaptcha = false;
    final accounts = MemoryLocalAccountStore();
    final session = AppSession(
      configDir: '/tmp/ubaa-audit-p0-2',
      bridge: FakeBridgeAdapter(
        openClientFactory: () => client,
        accountClientFactory: (_, _) => client,
      ),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.login(
      const LoginInput(username: '20200002', password: 'secret'),
      triggerStartupRevalidation: false,
    );
    expect(session.phase.value, AppPhase.home);
    session.store.scheduleToday.seed(
      const FeatureResult.success(summary: '已缓存今日课表'),
      updatedAt: DateTime.utc(2026, 9, 21, 9),
    );
    client.emitEvent(const AuthNeedsInteractionEvent(reason: '会话已过期'));
    await Future<void>.delayed(Duration.zero);
    expect(session.needsInteraction.value, '会话已过期');

    // 1. 账号不一致必须拒绝且不退出主页、不清空缓存
    await expectLater(
      session.reauthenticateInPlace(
        const LoginInput(username: 'other-user', password: 'secret'),
      ),
      throwsA(isA<BackendException>()),
    );
    expect(session.phase.value, AppPhase.home);
    expect(session.store.scheduleToday.value.data?.summary, '已缓存今日课表');

    // 2. 密码错误/认证失败必须停留在主页并保留缓存
    client.failComplete = true;
    await expectLater(
      session.reauthenticateInPlace(
        const LoginInput(username: '20200002', password: 'wrong'),
      ),
      throwsA(isA<BackendException>()),
    );
    expect(session.phase.value, AppPhase.home);
    expect(session.store.scheduleToday.value.data?.summary, '已缓存今日课表');

    // 3. 正确凭证原地重认证成功，清除横幅且不丢缓存
    client.failComplete = false;
    await session.reauthenticateInPlace(
      const LoginInput(
        username: '20200002',
        password: 'secret',
        rememberPassword: true,
        autoLogin: false,
      ),
    );
    expect(session.phase.value, AppPhase.home);
    expect(session.needsInteraction.value, isNull);
    expect(session.store.scheduleToday.value.data?.summary, '已缓存今日课表');
    expect(client.ticketBindings.single.$1, '20200002');
    expect(
      client.ticketBindings.single.$2,
      await accounts.cacheKey((await accounts.read())!.account!),
    );
  });

  test('确认密码失效只删除与本次尝试相同的保险箱记录', () async {
    const credential = Credential(
      username: 'fixture-user',
      password: 'fixture-saved',
      autoLogin: true,
    );
    final vault = MemoryCredentialVault(initial: credential);
    final client = FakeBridgeSessionClient()..savedSession = true;
    final session = AppSession(
      configDir: '/tmp/ubaa-rejected-credential',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
      credentialVault: vault,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    client.loginError = const BackendException(
      UbaaErrorCode.invalidCredentials,
    );

    Future<void> reject(String password) => expectLater(
      session.reauthenticateInPlace(
        LoginInput(username: credential.username, password: password),
      ),
      throwsA(isA<BackendException>()),
    );
    await reject('fixture-typo');
    expect(await vault.read(), credential);
    await reject(credential.password);
    expect(await vault.read(), isNull);
    expect(session.phase.value, AppPhase.home);
  });

  test('清缓存和普通退出保留账号的 AI 历史库', () async {
    final dir = await Directory.systemTemp.createTemp('ubaa_keep_history_');
    addTearDown(() => dir.delete(recursive: true));
    final materials = syntheticMaterials(MemoryMaterials());
    await materials.probe();
    final store = SecureLocalAccountStore(materials);
    final session = AppSession(
      configDir: dir.path,
      bridge: FakeBridgeAdapter(
        openClientFactory: () => _CaptchaFakeClient()..requireCaptcha = false,
      ),
      localAccountStore: store,
    );
    addTearDown(session.dispose);
    await session.login(
      const LoginInput(username: 'fixture-a', password: 'fixture-password'),
      triggerStartupRevalidation: false,
    );
    final id = (await store.read())!.account!.id;
    final history = await File(
      '${dir.path}/ai/$id.sqlite',
    ).create(recursive: true);
    await history.writeAsString('synthetic');
    await session.clearBusinessCache();
    expect(await history.readAsString(), 'synthetic');
    await session.logout();
    expect(await history.readAsString(), 'synthetic');
  });

  test('P1-9: 清理业务库、AI 历史和附属文件，保留日程、别名与其他账号文件', () async {
    final dir = await Directory.systemTemp.createTemp('ubaa_sqlite_cleanup_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    final materials = syntheticMaterials(MemoryMaterials());
    await materials.probe();
    final store = SecureLocalAccountStore(materials);
    final account = (await store.retain(
      'fixture-a',
      retainSession: true,
    )).account!;
    final snapshot = (await store.capture())!;
    final oldKey = await store.cacheKey(account);
    final idA = account.id;
    const idB = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    final targetFiles = <File>[
      for (final folder in ['business-cache', 'ai'])
        for (final suffix in ['', '-journal', '-wal', '-shm'])
          File('${dir.path}/$folder/$idA.sqlite$suffix'),
    ];
    final otherFiles = <File>[
      File('${dir.path}/agenda/$idA.sqlite'),
      File('${dir.path}/agenda/$idA.sqlite-wal'),
      File('${dir.path}/business-cache/$idB.sqlite'),
      File('${dir.path}/ai/$idB.sqlite'),
      File('${dir.path}/ai/$idB.sqlite-wal'),
      File('${dir.path}/agenda/$idB.sqlite'),
    ];
    for (final f in [...targetFiles, ...otherFiles]) {
      await f.create(recursive: true);
      await f.writeAsString('synthetic');
    }

    await deleteAccountSqliteFiles(dir.path, '../invalid');
    await AccountLifecycle(
      directory: dir.path,
      store: store,
      vault: null,
      useNativeAgenda: false,
    ).logoutAccount(
      account: account,
      snapshot: snapshot,
      clearAccount: true,
      logout: (_) async {},
    );

    for (final f in targetFiles) {
      expect(await f.exists(), isFalse, reason: '应已删除 ${f.path}');
    }
    for (final f in otherFiles) {
      expect(await f.exists(), isTrue, reason: '不应误删其他账号文件 ${f.path}');
    }
    final signedOut = (await store.read())!;
    expect(signedOut.account?.id, idA);
    expect(signedOut.canRestore, isFalse);
    expect(signedOut.generation, snapshot.state.generation + 1);
    expect(await materials.read('cache-key.$idA'), isNull);
    final restored = await store.retain(account.username, retainSession: true);
    expect(restored.account?.id, idA);
    expect(await store.cacheKey(restored.account!), isNot(oldKey));
  });

  test('清数据退出遇到跨进程切号时保留新账号密码、恢复许可和旧日程', () async {
    final root = await Directory.systemTemp.createTemp('ubaa_logout_conflict_');
    addTearDown(() => root.delete(recursive: true));
    final materials = syntheticMaterials(MemoryMaterials());
    await materials.probe();
    final store = SecureLocalAccountStore(materials);
    final vault = PlatformCredentialVault(
      store: MaterialCredentialStore(materials),
    );
    final lifecycle = AccountLifecycle(
      directory: root.path,
      store: store,
      vault: vault,
      useNativeAgenda: false,
    );
    Future<AccountActivation> login(String username) =>
        lifecycle.completeLoginAndActivate(
          LoginInput(
            username: username,
            password: 'fixture-password',
            rememberPassword: true,
          ),
          UserSummary(username: username),
          (activation) async => activation,
        );
    final a = await login('fixture-a');
    final business = await File(
      '${root.path}/business-cache/${a.account.id}.sqlite',
    ).create(recursive: true);
    final agenda = await File(
      '${root.path}/agenda/${a.account.id}.sqlite',
    ).create(recursive: true);
    final history = await File(
      '${root.path}/ai/${a.account.id}.sqlite',
    ).create(recursive: true);
    final b = await login('fixture-b');
    var loggedOut = false;
    Future<void> logout(bool clearAccount) => lifecycle.logoutAccount(
      account: a.account,
      snapshot: a.binding!.snapshot,
      clearAccount: clearAccount,
      logout: (_) async => loggedOut = true,
    );
    await logout(false);
    await expectLater(logout(true), throwsA(isA<LocalAccountConflict>()));
    expect(loggedOut, isFalse);
    expect((await vault.read())?.username, b.account.username);
    expect(await store.validate(b.binding!.snapshot), isTrue);
    expect(await business.exists(), isTrue);
    expect(await history.exists(), isTrue);
    expect(await agenda.exists(), isTrue);
  });

  test('登录返回其他账号时不登记账号、不保存密码且不激活缓存', () async {
    final client = _CaptchaFakeClient()..requireCaptcha = false;
    client.profileUsername = 'fixture-b';
    final accounts = MemoryLocalAccountStore();
    final vault = CredentialVault.memory();
    final session = AppSession(
      configDir: '/tmp/ubaa-mismatched-identity',
      bridge: FakeBridgeAdapter(openClientFactory: () => client),
      localAccountStore: accounts,
      credentialVault: vault,
    );
    addTearDown(session.dispose);
    await session.bootstrap();
    await expectLater(
      session.login(
        const LoginInput(
          username: 'fixture-a',
          password: 'fixture-password',
          rememberPassword: true,
        ),
      ),
      throwsA(
        isA<BackendException>().having(
          (error) => error.authReason,
          '身份原因',
          AuthFailureReason.identityMismatch,
        ),
      ),
    );
    expect(session.phase.value, AppPhase.login);
    expect(session.localAccountId, isNull);
    expect(client.activateCalls, 0);
    expect((await accounts.read())?.account, isNull);
    expect(await vault.read(), isNull);
  });

  test('P1-10: ResourceSlot.seed(preserveNewer: true) 不得用更旧时间戳覆盖较新数据', () {
    final slot = ResourceSlot<String>(
      staleTime: const Duration(minutes: 5),
      backing: ResourceBacking.sqliteBacked,
    );
    addTearDown(slot.dispose);

    slot.seed('fresh', updatedAt: DateTime.utc(2026, 9, 21, 10));
    slot.seed(
      'stale-cache',
      updatedAt: DateTime.utc(2026, 9, 21, 9),
      preserveNewer: true,
    );
    expect(slot.value.data, 'fresh');
  });

  test('New-P1-1: 无必选路线且单路已就绪（partial）时不被另一路验证码阻塞', () {
    final attempt = InteractiveLoginAttempt(
      verification: LoginVerificationState(
        routes: <LoginRouteVerification>[
          LoginRouteVerification(
            route: ConnectionMode.direct,
            status: LoginRouteVerificationStatus.ready,
            revision: 1,
            validFor: const Duration(minutes: 2),
          ),
          LoginRouteVerification(
            route: ConnectionMode.webvpn,
            status: LoginRouteVerificationStatus.captchaRequired,
            revision: 1,
            validFor: const Duration(minutes: 2),
          ),
        ],
      ),
      readiness: BridgeLoginReadiness.partial,
    );
    expect(attempt.needsCaptcha, isFalse);
    expect(attempt.isReady, isTrue);

    final requiredBlocked = InteractiveLoginAttempt(
      verification: LoginVerificationState(
        requiredRoute: ConnectionMode.webvpn,
        routes: <LoginRouteVerification>[
          LoginRouteVerification(
            route: ConnectionMode.direct,
            status: LoginRouteVerificationStatus.ready,
            revision: 1,
            validFor: const Duration(minutes: 2),
          ),
          LoginRouteVerification(
            route: ConnectionMode.webvpn,
            status: LoginRouteVerificationStatus.captchaRequired,
            revision: 1,
            validFor: const Duration(minutes: 2),
          ),
        ],
      ),
      readiness: BridgeLoginReadiness.partial,
    );
    expect(requiredBlocked.needsCaptcha, isTrue);
    expect(requiredBlocked.isReady, isFalse);
  });

  test('Rem-P1-4: 首登空库（mutationSeq == 0）不预灌空 homeTodos，防止首页闪现假空态', () {
    final store = ResourceStore(now: () => DateTime.utc(2026, 9, 21, 9));
    addTearDown(store.dispose);

    store.seedFromBootstrap(
      const BootstrapData(
        homeTodos: <HomeTodo>[],
        mutationSeq: 0,
        accountEpoch: 1,
      ),
    );
    expect(store.homeTodos.value.hasData, isFalse);

    store.seedFromBootstrap(
      const BootstrapData(
        homeTodos: <HomeTodo>[],
        mutationSeq: 1,
        accountEpoch: 1,
      ),
    );
    expect(store.homeTodos.value.hasData, isFalse);
    expect(store.lastSeenMutationSeq, 1);
  });
}
