import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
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
      void noop() {}
      session.store.scheduleToday.addListener(noop);
      session.store.exams.addListener(noop);
      // 手动将 exams 标记为新鲜（未超期），scheduleToday 保持超期状态（seed stale: true）
      session.store.exams.seed(
        const FeatureResult.empty(),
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

      // scheduleToday 过期且可见 -> 重验；exams 未超 30m 且不 stale -> 不刷新
      expect(client.fetchedCoreSlots, [CoreSlotId.scheduleToday]);

      session.store.scheduleToday.removeListener(noop);
      session.store.exams.removeListener(noop);
    },
  );

  test('CLI 写入后 GUI 切回前台通过 checkMutationSeq 立即同步 SqliteBacked 槽位', () async {
    var clock = DateTime.utc(2026, 9, 21, 9, 0);
    final client = FakeBridgeSessionClient(accountId: 'cli-sync-user')
      ..mutationSeq = 10
      ..localCoreData[CoreSlotId.cgyyOrders] = const FeatureResult.success(
        summary: '1条最新预约',
        details: <FeatureDetail>[FeatureDetail(title: 'CLI 新建预约 #99')],
      );
    final adapter = FakeBridgeAdapter(
      accountClientFactory: (_, _) => client,
      bootstrapByAccount: <String, BootstrapData>{
        'cli-sync-user': sampleBootstrapData(
          accountId: 'cli-sync-user',
          mutationSeq: 10,
          fetchedAt: clock,
        ),
      },
    );
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(
        id: 'id-cli',
        username: 'cli-sync-user',
      ),
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-cli-sync',
      bridge: adapter,
      localAccountStore: accounts,
      now: () => clock,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    expect(session.store.lastSeenMutationSeq, 10);

    // 模拟另一个进程（CLI）完成一次写入并推进 mutation_seq
    client.mutationSeq = 11;
    clock = clock.add(const Duration(minutes: 1));
    await session.onForegroundResumed();

    expect(client.checkMutationSeqCalls, 1);
    expect(session.store.lastSeenMutationSeq, 11);
    expect(
      session.store.cgyyOrders.value.data?.details.single.title,
      'CLI 新建预约 #99',
    );
  });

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
    void noop() {}
    session.store.scheduleToday.addListener(noop);
    await session.resetNetworkRouting();
    expect(client.resetNetworkRoutingCalls, 1);
    expect(client.fetchedCoreSlots, contains(CoreSlotId.scheduleToday));
    session.store.scheduleToday.removeListener(noop);
  });
}
