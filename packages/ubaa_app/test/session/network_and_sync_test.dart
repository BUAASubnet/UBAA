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
}
