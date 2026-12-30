import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test(
    '断网 0ms 立即收敛 offline 状态；恢复联网后调用 onNetworkChanged(true) 并仅重验可见超期槽位',
    () async {
      var clock = DateTime.utc(2026, 9, 21, 8, 0);
      final networkStream = StreamController<bool>.broadcast(sync: true);
      addTearDown(networkStream.close);

      final client = FakeBridgeSessionClient(accountId: 'net-user');
      final adapter = FakeBridgeAdapter(accountClientFactory: (_, _) => client);
      final accounts = MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id-net', username: 'net-user'),
      );

      final session = AppSession(
        configDir: '/tmp/ubaa-net',
        bridge: adapter,
        localAccountStore: accounts,
        networkChanges: networkStream.stream,
        now: () => clock,
      );
      addTearDown(session.dispose);

      await session.bootstrap(triggerStartupRevalidation: false);
      session.store.scheduleToday.setPinnedVisible(true);
      session.store.exams.setPinnedVisible(true);
      // 手动将 exams 标记为新鲜（未超期），scheduleToday 保持超期状态（seed stale: true）
      session.store.exams.seed(
        const ReadResult<ExamArrangement>(
          data: ExamArrangement(arranged: <Exam>[], notArranged: <Exam>[]),
        ),
        updatedAt: clock,
        stale: false,
      );

      // 断网事件到达 0ms 立即收敛
      networkStream.add(false);
      expect(session.offline.value, isTrue);
      expect(client.networkChangedCalls, isEmpty);

      // 推进 1 分钟后恢复联网
      clock = clock.add(const Duration(minutes: 1));
      networkStream.add(true);
      expect(session.offline.value, isFalse);
      expect(client.networkChangedCalls, [true]);
      await Future<void>.delayed(Duration.zero);

      expect(client.fetchedCoreSlots, [CoreSlotId.scheduleToday]);

      session.store.scheduleToday.setPinnedVisible(false);
      session.store.exams.setPinnedVisible(false);
    },
  );

  test('resetNetworkRouting 调用 Bridge 重置并重验可见超期槽位', () async {
    final client = FakeBridgeSessionClient(accountId: 'route-user');
    final adapter = FakeBridgeAdapter(accountClientFactory: (_, _) => client);
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id-r', username: 'route-user'),
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-route-reset',
      bridge: adapter,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    session.store.scheduleToday.setPinnedVisible(true);
    await session.resetNetworkRouting();
    expect(client.resetNetworkRoutingCalls, 1);
    expect(client.fetchedCoreSlots, contains(CoreSlotId.scheduleToday));
    session.store.scheduleToday.setPinnedVisible(false);
  });

  test('网络恢复、长后台/换网前台恢复与重置路由清除临时认证交互横幅，保留永久原因', () async {
    final networkStream = StreamController<bool>.broadcast(sync: true);
    addTearDown(networkStream.close);
    final client = FakeBridgeSessionClient(accountId: 'recover-user');
    final adapter = FakeBridgeAdapter(accountClientFactory: (_, _) => client);
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(
        id: 'id-rec',
        username: 'recover-user',
      ),
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-recover-banner',
      bridge: adapter,
      localAccountStore: accounts,
      networkChanges: networkStream.stream,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);

    // 临时原因 l0b_timeout 在复网后清除
    client.emitEvent(const AuthNeedsInteractionEvent(reason: 'l0b_timeout'));
    await Future<void>.delayed(Duration.zero);
    expect(session.needsInteraction.value, isNotNull);
    networkStream.add(true);
    expect(session.needsInteraction.value, isNull);

    // 临时原因 l0b_keystore_unavailable 在短后台且未换网时不清除，换网后清除
    client.emitEvent(
      const AuthNeedsInteractionEvent(reason: 'l0b_keystore_unavailable'),
    );
    await Future<void>.delayed(Duration.zero);
    await session.onForegroundResumed(
      backgroundDuration: const Duration(seconds: 3),
      networkChanged: false,
    );
    expect(session.needsInteraction.value, isNotNull);
    await session.onForegroundResumed(
      backgroundDuration: const Duration(seconds: 3),
      networkChanged: true,
    );
    expect(session.needsInteraction.value, isNull);

    // 临时原因 l0b_login_failed 在 >= 10s 后台恢复及 resetNetworkRouting 时清除
    client.emitEvent(
      const AuthNeedsInteractionEvent(reason: 'l0b_login_failed'),
    );
    await Future<void>.delayed(Duration.zero);
    await session.onForegroundResumed(
      backgroundDuration: const Duration(seconds: 10),
    );
    expect(session.needsInteraction.value, isNull);

    client.emitEvent(const AuthNeedsInteractionEvent(reason: 'l0b_timeout'));
    await Future<void>.delayed(Duration.zero);
    await session.resetNetworkRouting();
    expect(session.needsInteraction.value, isNull);

    // 永久原因在复网、换网前台恢复与 resetNetworkRouting 后均保持
    for (final permanent in const [
      'l0b_invalid_credentials',
      'l0b_captcha_required',
    ]) {
      client.emitEvent(AuthNeedsInteractionEvent(reason: permanent));
      await Future<void>.delayed(Duration.zero);
      final expected = session.needsInteraction.value;
      expect(expected, isNotNull);

      networkStream.add(true);
      await session.onForegroundResumed(
        backgroundDuration: const Duration(seconds: 30),
        networkChanged: true,
      );
      await session.resetNetworkRouting();
      expect(session.needsInteraction.value, expected);
    }
  });

  test('非 home 阶段收到 onNetworkChanged(true) 不通知 Core 或重验槽位', () async {
    final networkStream = StreamController<bool>.broadcast(sync: true);
    addTearDown(networkStream.close);
    final client = FakeBridgeSessionClient(accountId: 'non-home-user');
    final adapter = FakeBridgeAdapter(accountClientFactory: (_, _) => client);
    final session = AppSession(
      configDir: '/tmp/ubaa-non-home',
      bridge: adapter,
      networkChanges: networkStream.stream,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    expect(session.phase.value, AppPhase.login);
    networkStream.add(false);
    networkStream.add(true);
    expect(client.networkChangedCalls, isEmpty);
    expect(client.fetchedCoreSlots, isEmpty);
  });
}
