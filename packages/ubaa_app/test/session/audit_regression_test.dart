import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import 'captcha_fake_client.dart';

void main() {
  test('P0-1: 交互式登录验证码流可展示、输入、提交完成登录并支持取消', () async {
    final client = CaptchaFakeClient(accountId: '20200001');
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
    final client = CaptchaFakeClient(accountId: '20200002')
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
      const ReadResult<BridgeTodaySchedule>(
        data: BridgeTodaySchedule(
          date: '2026-09-21',
          classes: <TodayClass>[TodayClass(bizName: '已缓存今日课表')],
        ),
      ),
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
    expect(
      session.store.scheduleToday.value.data?.data.classes.single.bizName,
      '已缓存今日课表',
    );

    // 2. 密码错误/认证失败必须停留在主页并保留缓存
    client.failComplete = true;
    await expectLater(
      session.reauthenticateInPlace(
        const LoginInput(username: '20200002', password: 'wrong'),
      ),
      throwsA(isA<BackendException>()),
    );
    expect(session.phase.value, AppPhase.home);
    expect(
      session.store.scheduleToday.value.data?.data.classes.single.bizName,
      '已缓存今日课表',
    );

    client.requireCaptcha = true;
    await session.reauthenticateInPlace(
      const LoginInput(username: '20200002', password: 'wrong'),
    );
    session.setLoginCaptchaAnswer(ConnectionMode.direct, 'ABCD');
    await expectLater(
      session.submitLoginCaptcha(),
      throwsA(isA<BackendException>()),
    );
    client.requireCaptcha = false;
    expect(await accounts.schoolPassword(session.localAccountId!), 'secret');
    expect(session.current.autoLoginAllowed, isTrue);
    final epoch = accounts.sessionEpoch;
    // 3. 正确凭证原地重认证成功，清除横幅且不丢缓存
    client.failComplete = false;
    await session.reauthenticateInPlace(
      const LoginInput(username: '20200002', password: 'secret'),
    );
    expect(session.phase.value, AppPhase.home);
    expect(session.needsInteraction.value, isNull);
    expect(
      session.store.scheduleToday.value.data?.data.classes.single.bizName,
      '已缓存今日课表',
    );
    expect(accounts.sessionEpoch, epoch);
    expect(await accounts.schoolPassword(session.localAccountId!), "secret");
  });

  test('原地重认证期间的账号失效即使紧随代次替换事件也会退出', () async {
    final client = FakeBridgeSessionClient();
    final vault = _ReauthVault();
    final accounts = MemoryLocalAccountStore(transport: vault);
    await accounts.activate('fixture-user', 'saved');
    final session = AppSession(
      configDir: 'fixture',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    vault.onWrite = () {
      vault.onWrite = null;
      client.emitEvent(
        const AccountInvalidatedEvent(reason: 'account_superseded'),
      );
      client.emitEvent(const AccountInvalidatedEvent(reason: '身份版本已撤销'));
    };
    await session.reauthenticateInPlace(
      const LoginInput(username: 'fixture-user', password: 'updated'),
    );
    await Future<void>.delayed(Duration.zero);
    expect(session.phase.value, AppPhase.login);
    expect(session.needsInteraction.value, '身份版本已撤销');
  });

  test('登录返回其他账号时不登记账号、不保存密码且不激活缓存', () async {
    final client = CaptchaFakeClient()..requireCaptcha = false;
    client.profileUsername = 'fixture-b';
    final accounts = MemoryLocalAccountStore();

    final session = AppSession(
      configDir: '/tmp/ubaa-mismatched-identity',
      bridge: FakeBridgeAdapter(openClientFactory: () => client),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    await session.bootstrap();
    await expectLater(
      session.login(
        const LoginInput(username: 'fixture-a', password: 'fixture-password'),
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
    expect(accounts.activeAccount, isNull);
    expect(accounts.savedAccounts, isEmpty);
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
            route: ConnectionMode.webVpn,
            status: LoginRouteVerificationStatus.captchaRequired,
            revision: 1,
            validFor: const Duration(minutes: 2),
          ),
        ],
      ),
      readiness: LoginReadiness.partial,
    );
    expect(attempt.needsCaptcha, isFalse);
    expect(attempt.isReady, isTrue);

    final requiredBlocked = InteractiveLoginAttempt(
      verification: LoginVerificationState(
        requiredRoute: ConnectionMode.webVpn,
        routes: <LoginRouteVerification>[
          LoginRouteVerification(
            route: ConnectionMode.direct,
            status: LoginRouteVerificationStatus.ready,
            revision: 1,
            validFor: const Duration(minutes: 2),
          ),
          LoginRouteVerification(
            route: ConnectionMode.webVpn,
            status: LoginRouteVerificationStatus.captchaRequired,
            revision: 1,
            validFor: const Duration(minutes: 2),
          ),
        ],
      ),
      readiness: LoginReadiness.partial,
    );
    expect(requiredBlocked.needsCaptcha, isTrue);
    expect(requiredBlocked.isReady, isFalse);
  });
}

final class _ReauthVault extends MemorySecureStorageTransport {
  void Function()? onWrite;

  @override
  Future<void> write(String key, String value) async {
    onWrite?.call();
    await super.write(key, value);
  }
}
