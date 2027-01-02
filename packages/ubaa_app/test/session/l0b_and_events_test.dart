import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/src/host/coordinators/telemetry_recorder.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import 'captcha_fake_client.dart';

void main() {
  for (final inPlace in [true, false]) {
    test('密码失效清除学校密码并撤销通知授权，原地认证=$inPlace', () async {
      final accounts = await savedAccounts();
      final id = accounts.activeAccountId!;
      final revoked = <String>[];
      accounts.onRevokeSso = (id) async {
        revoked.add(id);
      };
      final client = FakeBridgeSessionClient();
      final session = AppSession(
        configDir: 'fixture',
        bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
        localAccountStore: accounts,
      );
      addTearDown(session.dispose);
      await session.bootstrap(triggerStartupRevalidation: false);
      if (inPlace) {
        client.loginError = const BackendException(
          UbaaErrorCode.invalidCredentials,
        );
        await expectLater(
          session.reauthenticateInPlace(
            const LoginInput(
              username: 'fixture-user',
              password: 'fixture-password',
            ),
          ),
          throwsA(isA<BackendException>()),
        );
      } else {
        client.emitEvent(
          const AuthNeedsInteractionEvent(reason: 'l0b_invalid_credentials'),
        );
        await Future<void>.delayed(Duration.zero);
      }
      expect(await accounts.schoolPassword(id), isNull);
      expect(revoked, [id]);
      expect(session.phase.value, AppPhase.home);
      client.emitEvent(const RequestL0bCredentialEvent(requestId: 'again'));
      await Future<void>.delayed(Duration.zero);
      expect(client.declinedL0bRequestIds, ['again']);
    });
  }

  test('已保存账号验证码登录密码失效时清理密码并撤销通知授权', () async {
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'saved-cap', username: '20260099'),
      canRestore: false,
      password: 'stale-password',
    );
    final revoked = <String>[];
    accounts.onRevokeSso = (id) async => revoked.add(id);
    final client = CaptchaFakeClient()..failComplete = true;
    final session = AppSession(
      configDir: 'fixture',
      bridge: FakeBridgeAdapter(openClientFactory: () => client),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    await session.login(
      const LoginInput(username: '20260099', password: 'stale-password'),
      triggerStartupRevalidation: false,
    );
    expect(session.loginVerification.value?.hasCaptcha, isTrue);
    session.setLoginCaptchaAnswer(ConnectionMode.direct, '1234');
    await expectLater(
      session.submitLoginCaptcha(),
      throwsA(
        isA<BackendException>().having(
          (e) => e.code,
          'code',
          UbaaErrorCode.invalidCredentials,
        ),
      ),
    );
    expect(await accounts.schoolPassword('saved-cap'), isNull);
    expect(revoked, ['saved-cap']);
  });

  test('iBUAA 扫码静默重认证密码失效时撤销学校密码与通知授权', () async {
    final accounts = await savedAccounts();
    final id = accounts.activeAccountId!;
    final revoked = <String>[];
    accounts.onRevokeSso = (accountId) async => revoked.add(accountId);
    final client = _InvalidIbuaaReauthClient();
    final session = AppSession(
      configDir: 'fixture',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    await expectLater(
      session.prepareSigninScan(),
      throwsA(
        isA<BackendException>().having(
          (e) => e.code,
          'code',
          UbaaErrorCode.invalidCredentials,
        ),
      ),
    );
    expect(await accounts.schoolPassword(id), isNull);
    expect(revoked, [id]);
    expect(session.current.autoLoginAllowed, isFalse);
  });

  test('RequestL0bCredential：开启自动登录且账号匹配时一次性供给密码，否则拒绝', () async {
    final client = FakeBridgeSessionClient(accountId: 'l0b-user');
    final adapter = FakeBridgeAdapter(accountClientFactory: (_, _) => client);
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id-l0b', username: 'l0b-user'),
      password: 'vault-secret',
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-l0b-supply',
      bridge: adapter,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    client.emitEvent(const RequestL0bCredentialEvent(requestId: 'req-1'));
    await Future<void>.delayed(Duration.zero);

    expect(client.suppliedL0bCredentials, [
      (requestId: 'req-1', password: 'vault-secret'),
    ]);
    expect(client.declinedL0bRequestIds, isEmpty);

    await accounts.rejectPassword('id-l0b');
    client.emitEvent(const RequestL0bCredentialEvent(requestId: 'req-2'));
    await Future<void>.delayed(Duration.zero);
    expect(client.declinedL0bRequestIds, ['req-2']);
  });

  test('L0b 拒绝/超时后 AuthNeedsInteraction 弹出横幅提示但保留所有缓存页面可读（不踢出主页）', () async {
    final client = FakeBridgeSessionClient(accountId: 'l0b-user');
    final adapter = FakeBridgeAdapter(
      accountClientFactory: (_, _) => client,
      bootstrapByAccount: <String, BootstrapData>{
        'l0b-user': sampleBootstrapData(
          accountId: 'l0b-user',
          todayClasses: const <TodayClass>[TodayClass(bizName: '缓存课表依然可读')],
        ),
      },
    );
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id-l0b2', username: 'l0b-user'),
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-l0b-decline',
      bridge: adapter,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    expect(session.phase.value, AppPhase.home);

    client.emitEvent(const RequestL0bCredentialEvent(requestId: 'req-deny'));
    await Future<void>.delayed(Duration.zero);
    expect(client.declinedL0bRequestIds, ['req-deny']);

    client.emitEvent(const AuthNeedsInteractionEvent(reason: '需要手工输入验证码'));
    await Future<void>.delayed(Duration.zero);

    expect(session.phase.value, AppPhase.home);
    expect(session.needsInteraction.value, '需要手工输入验证码');
    expect(
      session.store.scheduleToday.value.data?.data.classes.single.bizName,
      '缓存课表依然可读',
    );

    // 重新认证通过 SessionChanged(authenticated: true) 自动清除横幅
    client.emitEvent(
      const SessionChangedEvent(
        route: ConnectionMode.direct,
        authenticated: true,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(session.needsInteraction.value, isNull);
  });

  for (final changed in [false, true]) {
    test('共享运行时：只给取钥前的账号代次回填，期间同号重登：$changed', () async {
      final client = _CredentialClient();
      final pause = AsyncPause();
      final accounts = MemoryLocalAccountStore(
        transport: _PausedVault(pause),
        initialAccount: const LocalAccount(
          id: 'demo-id',
          username: 'fixture-user',
        ),
        password: 'fixture',
      );
      final session = AppSession(
        configDir: '/fixture',
        bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
        localAccountStore: accounts,
      );
      addTearDown(session.dispose);
      await session.bootstrap(triggerStartupRevalidation: false);
      client.emitEvent(const RequestL0bCredentialEvent(requestId: 'old'));
      await pause.reached;
      if (changed) await accounts.activate('fixture-user', 'next');
      pause.release();
      await client.finished.future;
      expect(client.suppliedL0bCredentials.length, changed ? 0 : 1);
      expect(client.declinedL0bRequestIds, changed ? ['old'] : isEmpty);
    });
  }

  test('AsyncPause 并发：保险箱读取滞后且期间账号切换时丢弃旧 L0b 响应不泄漏', () async {
    final vaultPause = AsyncPause();
    final clientA = FakeBridgeSessionClient(accountId: 'user-a');
    final clientB = FakeBridgeSessionClient(accountId: 'user-b');
    final adapter = FakeBridgeAdapter(
      openClientFactory: () => clientB,
      accountClientFactory: (_, id) => id == 'user-a' ? clientA : clientB,
    );
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id-a', username: 'user-a'),
      transport: _PausedVault(vaultPause),
      password: 'pw-a',
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-l0b-race',
      bridge: adapter,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    clientA.emitEvent(const RequestL0bCredentialEvent(requestId: 'req-a'));
    await vaultPause.reached;

    await session.logout();
    vaultPause.release();
    await Future<void>.delayed(Duration.zero);

    expect(clientA.suppliedL0bCredentials, isEmpty);
    expect(clientA.declinedL0bRequestIds, isEmpty);
  });

  test(
    'L0b Keystore 临时异常走 declineL0bCredentialTransient，手动关闭/缺凭据/账号不匹配走永久拒绝',
    () async {
      final client = FakeBridgeSessionClient(accountId: 'l0b-user');
      final adapter = FakeBridgeAdapter(accountClientFactory: (_, _) => client);
      final accounts = MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id-ks', username: 'l0b-user'),
        transport: _ThrowingReadVault(),
      );

      final session = AppSession(
        configDir: '/tmp/ubaa-l0b-keystore',
        bridge: adapter,
        localAccountStore: accounts,
      );
      addTearDown(session.dispose);

      await session.bootstrap(triggerStartupRevalidation: false);
      client.emitEvent(const RequestL0bCredentialEvent(requestId: 'req-ks'));
      await Future<void>.delayed(Duration.zero);

      expect(client.declinedTransientL0bRequestIds, ['req-ks']);
      expect(client.declinedL0bRequestIds, isEmpty);
      expect(client.suppliedL0bCredentials, isEmpty);

      // 第二次读取没有凭据。
      client.emitEvent(
        const RequestL0bCredentialEvent(requestId: 'req-mismatch'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(client.declinedL0bRequestIds, ['req-mismatch']);
      expect(client.declinedTransientL0bRequestIds, ['req-ks']);

      // l0b_keystore_unavailable 原因码映射为清晰中文文案
      client.emitEvent(
        const AuthNeedsInteractionEvent(reason: 'l0b_keystore_unavailable'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(session.needsInteraction.value, '无法读取已保存密码，请重新验证或稍后重试');
    },
  );

  test('AuthNeedsInteractionEvent 记录白名单原始原因、原因变更时更新且不重复上报 expired', () async {
    final diagnostics = LocalDiagnostics();
    final telemetry = HostTelemetryRecorder(diagnostics);
    final mockTelemetry = MockTelemetryClient();
    telemetry.connect(mockTelemetry);
    final client = FakeBridgeSessionClient(accountId: 'reason-user');
    final adapter = FakeBridgeAdapter(accountClientFactory: (_, _) => client);
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(
        id: 'id-reason',
        username: 'reason-user',
      ),
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-auth-reason',
      diagnostics: diagnostics,
      telemetry: telemetry,
      bridge: adapter,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    int expiredCount() => mockTelemetry.events
        .where((e) => e.name == TelemetryEvents.sessionExpired)
        .length;

    // 首次临时原因：记录 local_reason 并上报 expired
    client.emitEvent(const AuthNeedsInteractionEvent(reason: 'l0b_timeout'));
    await Future<void>.delayed(Duration.zero);
    expect(session.needsInteraction.value, '自动续登超时，请重新验证账号');
    expect(expiredCount(), 1);
    expect(diagnostics.records, hasLength(1));
    expect(diagnostics.records.single.localReason, 'l0b_timeout');

    // 相同原因重复到达：去重
    client.emitEvent(const AuthNeedsInteractionEvent(reason: 'l0b_timeout'));
    await Future<void>.delayed(Duration.zero);
    expect(expiredCount(), 1);
    expect(diagnostics.records, hasLength(1));

    // 原因变更为永久原因：更新文案并记录新原因，不重复上报 expired
    client.emitEvent(
      const AuthNeedsInteractionEvent(reason: 'l0b_invalid_credentials'),
    );
    await Future<void>.delayed(Duration.zero);
    expect(session.needsInteraction.value, '已保存的登录凭据已失效，请重新输入密码');
    expect(expiredCount(), 1);
    expect(diagnostics.records, hasLength(2));
    expect(diagnostics.records.last.localReason, 'l0b_invalid_credentials');
    final events =
        (jsonDecode(diagnostics.exportText()) as Map)['events'] as List;
    expect(events.map((e) => e['local_reason']), [
      'l0b_timeout',
      'l0b_invalid_credentials',
    ]);

    // 未知/任意文本不得进入 diagnostics local_reason
    client.emitEvent(const AuthNeedsInteractionEvent(reason: '任意未脱敏文本'));
    await Future<void>.delayed(Duration.zero);
    expect(diagnostics.records.last.localReason, isNull);
    expect(diagnostics.exportText(), isNot(contains('任意未脱敏文本')));
  });

  test(
    'SessionChangedEvent(authenticated: true) 清除激活交互状态时触发可见槽位抢占重验',
    () async {
      final client = FakeBridgeSessionClient(accountId: 'reauth-user');
      final adapter = FakeBridgeAdapter(accountClientFactory: (_, _) => client);
      final accounts = MemoryLocalAccountStore(
        initialAccount: const LocalAccount(
          id: 'id-reauth',
          username: 'reauth-user',
        ),
      );
      final session = AppSession(
        configDir: '/tmp/ubaa-reauth-revalidate',
        bridge: adapter,
        localAccountStore: accounts,
      );
      addTearDown(session.dispose);

      await session.bootstrap(triggerStartupRevalidation: false);
      session.store.scheduleToday.setPinnedVisible(true);
      addTearDown(() => session.store.scheduleToday.setPinnedVisible(false));

      // 无激活交互状态时不额外重验
      client.emitEvent(
        const SessionChangedEvent(
          route: ConnectionMode.direct,
          authenticated: true,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(client.fetchedCoreSlots, isEmpty);

      // 激活交互状态期间卡住在途请求，重认证成功后应打断并重验
      final stuck = Completer<Object?>();
      RequestCancellation? stuckCancel;
      var calls = 0;
      client.onFetchCoreSlot = (id, _, cancellation) {
        if (id == CoreSlotId.scheduleToday) {
          calls++;
          if (calls == 1) {
            stuckCancel = cancellation;
            return stuck.future;
          }
          return Future<Object?>.value(
            const ReadResult<BridgeTodaySchedule>(
              data: BridgeTodaySchedule(
                date: '2026-09-21',
                classes: <TodayClass>[TodayClass(bizName: '重认证后课表')],
              ),
            ),
          );
        }
        return Future<Object?>.value(null);
      };
      final oldFetch = session.store.refreshCoreSlot(
        CoreSlotId.scheduleToday,
        userInitiated: false,
        forceRefresh: false,
      );
      await Future<void>.delayed(Duration.zero);
      client.emitEvent(const AuthNeedsInteractionEvent(reason: 'l0b_timeout'));
      await Future<void>.delayed(Duration.zero);
      expect(session.needsInteraction.value, isNotNull);

      client.emitEvent(
        const SessionChangedEvent(
          route: ConnectionMode.direct,
          authenticated: true,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(session.needsInteraction.value, isNull);
      expect(stuckCancel?.isCancelled, isTrue);
      expect(calls, 2);

      stuck.completeError(const BackendException(UbaaErrorCode.networkError));
      await oldFetch;
      await Future<void>.delayed(Duration.zero);
      expect(session.store.scheduleToday.value.issue, isNull);
      expect(
        session.store.scheduleToday.value.data?.data.classes.single.bizName,
        '重认证后课表',
      );
    },
  );
}

final class _ThrowingReadVault extends MemorySecureStorageTransport {
  bool fail = true;
  @override
  Future<String?> read(String key) async {
    if (fail && key.contains('school_cred.')) {
      fail = false;
      throw const SecureMaterialException();
    }
    return super.read(key);
  }
}

final class _PausedVault extends MemorySecureStorageTransport {
  _PausedVault(this.pause);
  final AsyncPause pause;
  @override
  Future<String?> read(String key) async {
    final value = await super.read(key);
    if (key.contains('school_cred.')) await pause.pause();
    return value;
  }
}

final class _CredentialClient extends FakeBridgeSessionClient {
  final finished = Completer<void>();

  @override
  void supplyL0bCredential(String requestId, String password) {
    super.supplyL0bCredential(requestId, password);
    finished.complete();
  }

  @override
  void declineL0bCredential(String requestId) {
    super.declineL0bCredential(requestId);
    finished.complete();
  }

  @override
  void declineL0bCredentialTransient(String requestId) {
    super.declineL0bCredentialTransient(requestId);
    finished.complete();
  }
}

final class _InvalidIbuaaReauthClient extends FakeBridgeSessionClient {
  @override
  Future<SigninScanHandle> prepareSigninScan() async {
    throw BackendException(
      UbaaErrorCode.authenticationRequired,
      diagnostic: ErrorDiagnostic.parse(
        '{"source":"crates/ubaa_core/src/auth/ibuaa/mod.rs:152","stage":"ibuaa_native","reason":"native_session_unavailable"}',
      ),
    );
  }

  @override
  Future<void> reauthenticateIbuaa(String username, String password) async {
    throw const BackendException(UbaaErrorCode.invalidCredentials);
  }
}
