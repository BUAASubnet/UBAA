import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('AsyncPause 并发交错：登出或换号后，旧账号迟到异步读取与事件不得泄漏到新账号作用域', () async {
    final lateReadPause = AsyncPause();
    final clientA = FakeBridgeSessionClient(accountId: 'user-a')
      ..corePauseFor = ((id) =>
          id == CoreSlotId.scheduleToday ? lateReadPause : null)
      ..remoteCoreData[CoreSlotId.scheduleToday] = const FeatureResult.success(
        summary: 'A 的课表',
        details: <FeatureDetail>[FeatureDetail(title: '账号A私密课程')],
      );
    final clientB = FakeBridgeSessionClient(accountId: 'user-b')
      ..activateSnapshot = sampleBootstrapData(
        accountId: 'user-b',
        todayDetails: const <FeatureDetail>[FeatureDetail(title: 'B 初始课表')],
      );
    final adapter = FakeBridgeAdapter(
      openClientFactory: () => clientB,
      accountClientFactory: (_, expectedIdentity) =>
          expectedIdentity == 'user-a' ? clientA : clientB,
      bootstrapByAccount: <String, BootstrapData>{
        'user-a': sampleBootstrapData(
          accountId: 'user-a',
          todayDetails: const <FeatureDetail>[FeatureDetail(title: 'A 初始课表')],
        ),
        'user-b': sampleBootstrapData(
          accountId: 'user-b',
          todayDetails: const <FeatureDetail>[FeatureDetail(title: 'B 初始课表')],
        ),
      },
    );

    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id-a', username: 'user-a'),
    );
    final vault = MemoryCredentialVault(
      initial: const Credential(
        username: 'user-a',
        password: 'pw-a',
        autoLogin: true,
      ),
    );

    final session = AppSession(
      configDir: '/tmp/ubaa-isolation',
      bridge: adapter,
      localAccountStore: accounts,
      credentialVault: vault,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    expect(session.user.value?.username, 'user-a');
    final staleGen = session.accountGeneration;

    // 账号 A 发起一次会被暂停的读取
    final inFlightA = session.store.refreshCoreSlot(CoreSlotId.scheduleToday);
    await lateReadPause.reached;

    // 显式登出清理：clientA 被 logout + dispose，ResourceStore 立即重置
    await session.logout(clearAccount: true);
    expect(session.phase.value, AppPhase.login);
    expect(session.user.value, isNull);
    expect(session.store.scheduleToday.value.data, isNull);
    expect(session.accountGeneration, greaterThan(staleGen));
    expect(clientA.logoutCalls, 1);
    expect(clientA.disposeCalls, 1);
    expect(accounts.resetCacheKeyIds, ['id-a']);
    expect((await accounts.read())?.account?.id, 'id-a');
    expect(await vault.read(), isNull);

    // 切换登录账号 B（复用 preAuth clientB）
    await session.login(
      const LoginInput(username: 'user-b', password: 'pw-b'),
      triggerStartupRevalidation: false,
    );
    expect(session.phase.value, AppPhase.home);
    expect(session.user.value?.username, 'user-b');
    expect(
      session.store.scheduleToday.value.data?.details.single.title,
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
      session.store.scheduleToday.value.data?.details.single.title,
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
    expect(session.store.scheduleToday.value.data, isNull);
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

      // 2) AccountSessionScope.dispose / session.dispose 路径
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
    expect((await accounts.read())?.canRestore, isFalse);

    final retained = await accounts.retain('ext-user', retainSession: true);
    await session.logout();

    final current = await accounts.read();
    expect(current?.generation, retained.generation);
    expect(current?.canRestore, isTrue);
  });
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
  int get contractVersion => _inner.contractVersion;

  @override
  Stream<AppBridgeEvent> subscribeEvents() => _controller.stream;

  @override
  Future<void> bindIbuaaTicketKey({String? accountId, Uint8List? key}) =>
      _inner.bindIbuaaTicketKey(accountId: accountId, key: key);

  @override
  Future<BridgeLoginOutcome> login(String username, String password) =>
      _inner.login(username, password);

  @override
  Future<BootstrapData> activateAccount({
    required String accountId,
    required String expectedIdentity,
    required List<int> cacheKey,
  }) => _inner.activateAccount(
    accountId: accountId,
    expectedIdentity: expectedIdentity,
    cacheKey: cacheKey,
  );

  @override
  Future<void> logout({BridgeSharedAccount? sharedScope}) async {
    trace.add('logout');
    await _inner.logout(sharedScope: sharedScope);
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
    required List<int> cacheKey,
  }) => (
    client: expectedIdentity == 'sink-a' ? clientA : clientB,
    snapshot: sampleBootstrapData(accountId: expectedIdentity),
  );
}
