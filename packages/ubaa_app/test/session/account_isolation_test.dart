import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('同号重认证和清缓存保留资源树，正式退出后重登新建资源树', () async {
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'local', username: 'fixture'),
    );
    final session = AppSession(
      configDir: '/fixture',
      bridge: FakeBridgeAdapter(),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final first = session.store;
    final id = session.current.sessionId;
    const input = LoginInput(username: 'fixture', password: 'fixture');
    await session.reauthenticateInPlace(input);
    await session.current.clearBusinessCache();
    expect(session.store, same(first));
    expect(session.current.sessionId, id);
    await session.logout();
    expect(first.isDisposed, isTrue);
    await session.login(input, triggerStartupRevalidation: false);
    expect(session.store, isNot(same(first)));
    expect(session.current.sessionId, greaterThan(id));
    await session.dispose();
    expect(accounts.activeAccountId != null, isTrue);
  });

  test('退出先撤销本地许可，拒绝新写入，等待已发送的写入结束后再注销', () async {
    final pause = AsyncPause();
    final client = FakeBridgeSessionClient()
      ..onWrite = (operation) async {
        await pause.pause();
        return ActionResult(
          operation: operation,
          success: true,
          message: '已提交',
        );
      };
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
    );
    final session = AppSession(
      configDir: '/fixture',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final auth = session.current;
    const action = BykcSelectAction(
      courseId: 42,
      eligibility: ActionEligibility.allowed,
    );
    final write = auth.bykcSelectCourse(action);
    await pause.reached;
    final closing = session.logout();
    try {
      expect(session.phase.value, AppPhase.signingOut);
      expect(auth.store.activeBridgeClient, isNull);
      await expectLater(
        auth.bykcSelectCourse(action),
        throwsA(isA<BackendException>()),
      );
      expect(accounts.activeAccountId != null, isFalse);
      expect(client.logoutCalls, 0);
      expect(client.disposeCalls, 0);
    } finally {
      pause.release();
      await expectLater(
        write,
        throwsA(
          isA<BackendException>().having(
            (error) => error.code,
            'code',
            UbaaErrorCode.operationConflict,
          ),
        ),
      );
      await closing;
    }
    expect(client.logoutCalls, 1);
    expect(client.disposeCalls, 1);
    expect(session.phase.value, AppPhase.login);
  });

  test('AsyncPause 并发交错：登出或换号后，旧账号迟到异步读取与事件不得泄漏到新账号作用域', () async {
    final lateReadPause = AsyncPause();
    final clientA = FakeBridgeSessionClient(accountId: 'user-a')
      ..corePauseFor = ((id) =>
          id == CoreSlotId.scheduleToday ? lateReadPause : null)
      ..remoteCoreData[CoreSlotId.scheduleToday] =
          const ReadResult<BridgeTodaySchedule>(
            data: BridgeTodaySchedule(
              date: '2026-09-21',
              classes: <TodayClass>[TodayClass(bizName: '账号A私密课程')],
            ),
          );
    final clientB = FakeBridgeSessionClient(accountId: 'user-b')
      ..activateSnapshot = sampleBootstrapData(
        accountId: 'user-b',
        todayClasses: const <TodayClass>[TodayClass(bizName: 'B 初始课表')],
      );
    final adapter = FakeBridgeAdapter(
      openClientFactory: () => clientB,
      accountClientFactory: (_, expectedIdentity) =>
          expectedIdentity == 'user-a' ? clientA : clientB,
      bootstrapByAccount: <String, BootstrapData>{
        'user-a': sampleBootstrapData(
          accountId: 'user-a',
          todayClasses: const <TodayClass>[TodayClass(bizName: 'A 初始课表')],
        ),
        'user-b': sampleBootstrapData(
          accountId: 'user-b',
          todayClasses: const <TodayClass>[TodayClass(bizName: 'B 初始课表')],
        ),
      },
    );

    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id-a', username: 'user-a'),
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-isolation',
      bridge: adapter,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    expect(session.user.value?.username, 'user-a');
    final previous = session.current;

    // 账号 A 发起一次会被暂停的读取
    final inFlightA = session.store.refreshCoreSlot(CoreSlotId.scheduleToday);
    await lateReadPause.reached;

    // 显式登出清理：clientA 被 logout + dispose，ResourceStore 立即重置
    await session.logout(clearAccount: true);
    expect(session.phase.value, AppPhase.login);
    expect(session.user.value, isNull);
    expect(session.authenticated, isNull);
    expect(previous.store.isDisposed, isTrue);
    expect(clientA.logoutCalls, 1);
    expect(clientA.disposeCalls, 1);
    expect(accounts.removedAccountIds, ['id-a']);
    expect(accounts.activeAccount, isNull);
    expect(await accounts.schoolPassword('id-a'), isNull);

    // 切换登录账号 B（复用 preAuth clientB）
    await session.login(
      const LoginInput(username: 'user-b', password: 'pw-b'),
      triggerStartupRevalidation: false,
    );
    expect(session.phase.value, AppPhase.home);
    expect(session.current.sessionId, greaterThan(previous.sessionId));
    expect(session.user.value?.username, 'user-b');
    expect(
      session.store.scheduleToday.value.data?.data.classes.single.bizName,
      'B 初始课表',
    );

    // 放行账号 A 迟到的异步读取，并向已关闭的 clientA 推事件（若未关闭也不会命中）
    lateReadPause.release();
    await inFlightA;
    clientA.emitEvent(const AuthNeedsInteractionEvent(reason: 'A 的过期弹窗不应污染 B'));
    await Future<void>.delayed(Duration.zero);

    expect(session.user.value?.username, 'user-b');
    expect(session.needsInteraction.value, isNull);
    expect(
      session.store.scheduleToday.value.data?.data.classes.single.bizName,
      'B 初始课表',
    );
  });

  test('AccountInvalidatedEvent 触发干净退出并重置所有槽位进入登录态', () async {
    final client = FakeBridgeSessionClient(accountId: 'user-x');
    final adapter = FakeBridgeAdapter(accountClientFactory: (_, _) => client);
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id-x', username: 'user-x'),
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-invalidated',
      bridge: adapter,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    expect(session.phase.value, AppPhase.home);
    expect(session.store.scheduleToday.value.hasData, isTrue);

    client.emitEvent(const AccountInvalidatedEvent(reason: '身份版本已撤销'));
    await Future<void>.delayed(Duration.zero);

    expect(session.phase.value, AppPhase.login);
    expect(session.user.value, isNull);
    expect(session.needsInteraction.value, '身份版本已撤销');
    expect(session.authenticated, isNull);
    expect(client.disposeCalls, 1);
  });

  test(
    'FRB 2.13.0 StreamSink 销毁序：dispose 与 logout 均先调用 client.dispose() 再等待 subscription.cancel()',
    () async {
      final eventsA = <String>[];
      final clientA = _FrbSinkOrderClient(eventsA, accountId: 'sink-a');
      final eventsB = <String>[];
      final clientB = _FrbSinkOrderClient(eventsB, accountId: 'sink-b');

      final adapter = _SinkOrderAdapter(
        openClient: clientB,
        clientA: clientA,
        clientB: clientB,
      );
      final accounts = MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id-sa', username: 'sink-a'),
      );
      final session = AppSession(
        configDir: '/tmp/ubaa-frb-sink-order',
        bridge: adapter,
        localAccountStore: accounts,
      );
      addTearDown(session.dispose);

      // 1) logout 路径：若先 await sub.cancel() 会死锁，先 client.dispose() 则立即解锁
      await session.bootstrap(triggerStartupRevalidation: false);
      await session
          .logout(clearAccount: true)
          .timeout(const Duration(seconds: 2));
      expect(
        eventsA,
        containsAllInOrder(['logout', 'client.dispose', 'sink.cancel']),
      );

      // 2) AuthenticatedSession.dispose / session.dispose 路径
      await session.login(
        const LoginInput(username: 'sink-b', password: 'pw'),
        triggerStartupRevalidation: false,
      );
      await session.dispose().timeout(const Duration(seconds: 2));
      expect(eventsB, containsAllInOrder(['client.dispose', 'sink.cancel']));
    },
  );

  test('已退出状态下外部 retain 新账号后再次调用 logout() 不得撤销外部账号许可', () async {
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id-ext', username: 'ext-user'),
    );
    final adapter = FakeBridgeAdapter();
    final session = AppSession(
      configDir: '/tmp/ubaa-already-logged-out',
      bridge: adapter,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    expect(session.phase.value, AppPhase.home);

    await session.logout();
    expect(session.phase.value, AppPhase.login);
    expect(accounts.activeAccountId != null, isFalse);

    final retained = await accounts.activate('ext-user', 'pw');
    await session.logout();
    expect(accounts.activeAccountId, retained.id);
  });

  test('logoutOwner 对已退出或已切换的旧 owner 幂等返回且绝不误退新账号', () async {
    final clientA = FakeBridgeSessionClient(accountId: 'user-a');
    final clientB = FakeBridgeSessionClient(accountId: 'user-b');
    final adapter = FakeBridgeAdapter(
      openClientFactory: () => clientB,
      accountClientFactory: (_, expectedIdentity) =>
          expectedIdentity == 'user-a' ? clientA : clientB,
    );
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id-a', username: 'user-a'),
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-owner-logout',
      bridge: adapter,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    final ownerA = session.current;

    await session.logoutOwner(ownerA);
    expect(session.phase.value, AppPhase.login);
    // 对旧 ownerA 重复调用必须幂等成功，不抛 BackendException
    await session.logoutOwner(ownerA);

    await session.login(
      const LoginInput(username: 'user-b', password: 'pw-b'),
      triggerStartupRevalidation: false,
    );
    final ownerB = session.current;
    expect(session.phase.value, AppPhase.home);

    // 迟到的旧 ownerA 退出回调绝不能误登出新账号 ownerB
    await session.logoutOwner(ownerA);
    expect(session.phase.value, AppPhase.home);
    expect(identical(session.authenticated, ownerB), isTrue);
    expect(clientB.logoutCalls, 0);
  });

  test('退出收尾阶段非致命 dispose 异常写入诊断而非抛未捕获崩溃，并正常进入登录页', () async {
    final client = _DisposeThrowingClient(accountId: 'user-d');
    final adapter = FakeBridgeAdapter(accountClientFactory: (_, _) => client);
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id-d', username: 'user-d'),
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-dispose-noise',
      bridge: adapter,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    await session.logout();
    expect(session.phase.value, AppPhase.login);
    expect(session.authenticated, isNull);
    expect(client.logoutCalls, 1);
  });
}

final class _DisposeThrowingClient extends FakeBridgeSessionClient {
  _DisposeThrowingClient({super.accountId});

  @override
  Future<void> dispose() async {
    await super.dispose();
    throw const BackendException(
      UbaaErrorCode.operationConflict,
      clientDisposed: true,
    );
  }
}

final class _FrbSinkOrderClient implements BridgeSessionClient {
  _FrbSinkOrderClient(this.trace, {required String accountId})
    : _inner = FakeBridgeSessionClient(accountId: accountId);

  final FakeBridgeSessionClient _inner;
  final List<String> trace;
  bool _clientDisposed = false;
  final Completer<void> _sinkClosed = Completer<void>();
  late final StreamController<AppBridgeEvent> _controller =
      StreamController<AppBridgeEvent>(
        onCancel: () async {
          if (!_clientDisposed) {
            await _sinkClosed.future;
          }
          trace.add('sink.cancel');
        },
      );

  @override
  Stream<AppBridgeEvent> subscribeEvents() => _controller.stream;
  @override
  void bindAccountGeneration({
    required int generation,
    required bool retainSession,
    String? expectedUsername,
  }) => _inner.bindAccountGeneration(
    generation: generation,
    retainSession: retainSession,
    expectedUsername: expectedUsername,
  );

  @override
  CloudSyncBackend? get cloudSyncBackend => null;

  @override
  void declineL0bCredentialTransient(String requestId) =>
      _inner.declineL0bCredentialTransient(requestId);

  @override
  void prepareManualRetry() => _inner.prepareManualRetry();

  @override
  MailService? get mail => _inner.mail;

  @override
  Future<BridgeLoginOutcome> login(String username, String password) =>
      _inner.login(username, password);

  @override
  Future<BootstrapData> activateAccount({
    required String accountId,
    required String expectedIdentity,
    required List<int> accountKey,
  }) => _inner.activateAccount(
    accountId: accountId,
    expectedIdentity: expectedIdentity,
    accountKey: accountKey,
  );

  @override
  Future<void> logout() async {
    trace.add('logout');
    await _inner.logout();
  }

  @override
  Future<void> dispose() async {
    _clientDisposed = true;
    trace.add('client.dispose');
    if (!_sinkClosed.isCompleted) {
      _sinkClosed.complete();
    }
    await _controller.close();
    await _inner.dispose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _SinkOrderAdapter implements BridgeAdapter {
  @override
  Future<BridgeSessionClient> openEphemeral({
    required String configDir,
    dynamic appService,
  }) => open(configDir: configDir, appService: appService);
  @override
  Future<void> clearAccountData({
    required String configDir,
    required String accountId,
  }) async {}

  @override
  Future<void> revokeNotificationStorage({
    required String configDir,
    required String accountId,
  }) async {}

  _SinkOrderAdapter({
    required this.openClient,
    required this.clientA,
    required this.clientB,
  });

  final BridgeSessionClient openClient;
  final BridgeSessionClient clientA;
  final BridgeSessionClient clientB;

  @override
  Future<BridgeSessionClient> open({
    required String configDir,
    BridgeAppService? appService,
  }) async => openClient;

  @override
  ({BridgeSessionClient client, BootstrapData snapshot}) openAccount({
    required String configDir,
    BridgeAppService? appService,
    required String accountId,
    required String expectedIdentity,
    required List<int> accountKey,
  }) => (
    client: expectedIdentity == 'sink-a' ? clientA : clientB,
    snapshot: sampleBootstrapData(accountId: expectedIdentity),
  );
}
