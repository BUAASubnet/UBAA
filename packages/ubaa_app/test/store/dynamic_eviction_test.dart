import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('借阅槽位离开 3 分钟后仍复用 4 分钟内的在线结果', () {
    fakeAsync((async) {
      final client = FakeBridgeSessionClient();
      final store = ResourceStore(
        client: client,
        now: async.getClock(DateTime.utc(2026, 9, 21)).now,
      );
      const key = LibraryLoansKey();
      final slot = store.dynamicSlot<List<LibraryLoan>>(key);
      slot.seed(const [], updatedAt: store.currentTimestamp());
      async.elapse(const Duration(minutes: 3));
      expect(store.dynamicSlot<List<LibraryLoan>>(key), same(slot));
      unawaited(store.refreshDynamicSlot<List<LibraryLoan>>(key));
      async.flushMicrotasks();
      expect(client.fetchedDynamicSlots, isEmpty);
      store.dispose();
    });
  });

  test('动态槽位无监听者满 60 秒后取消在途请求并从内存驱逐，60 秒内重新挂载可取消回收', () {
    fakeAsync((async) {
      final client = FakeBridgeSessionClient();
      final evicted = <DynamicResourceKey>[];
      final store = ResourceStore(
        client: client,
        now: () => async.getClock(DateTime.utc(2026, 9, 21, 8, 0)).now(),
        onDynamicEvicted: evicted.add,
      );
      const key = CgyyDayKey(siteId: 1, date: '2026-09-21');
      client.remoteDynamicData[key] = null;
      final slot = store.dynamicSlot<FeatureResult>(key);
      void listener() {}

      slot.addListener(listener);
      unawaited(store.refreshDynamicSlot<FeatureResult>(key));
      async.flushMicrotasks();
      expect(store.hasDynamicSlot(key), isTrue);

      // 离开页面，监听计数归零，但 30 秒后切回页面
      slot.removeListener(listener);
      async.elapse(const Duration(seconds: 30));
      expect(store.hasDynamicSlot(key), isTrue);
      expect(evicted, isEmpty);

      final reattached = store.dynamicSlot<FeatureResult>(key);
      reattached.addListener(listener);
      async.elapse(const Duration(seconds: 40));
      expect(store.hasDynamicSlot(key), isTrue);
      expect(evicted, isEmpty);

      // 再次离开页面并挂起一个在途请求，满 60 秒后应触发取消与驱逐
      final pause = AsyncPause();
      client.dynamicPauseFor = (k) => k == key ? pause : null;
      final inFlight = store.refreshDynamicSlot<FeatureResult>(
        key,
        forceRefresh: true,
      );
      async.flushMicrotasks();
      reattached.removeListener(listener);

      async.elapse(const Duration(seconds: 59));
      expect(store.hasDynamicSlot(key), isTrue);
      expect(client.cancelledDynamicKeys, isEmpty);

      async.elapse(const Duration(seconds: 1));
      expect(store.hasDynamicSlot(key), isFalse);
      expect(evicted, [key]);
      expect(client.cancelledDynamicKeys, [key]);

      // 释放迟到的在途请求，不得复活旧槽位或崩溃
      var inFlightCompleted = false;
      unawaited(inFlight.whenComplete(() => inFlightCompleted = true));
      pause.release();
      async.flushMicrotasks();
      expect(inFlightCompleted, isTrue);
      expect(store.hasDynamicSlot(key), isFalse);
      store.dispose();
    });
  });

  test('AsyncPause 并发交错：60 秒驱逐后重新打开同一动态键，旧请求迟到返回不得污染新槽位', () async {
    final pause = AsyncPause();
    var callCount = 0;
    final client = FakeBridgeSessionClient();
    client.onFetchDynamicSlot = (key, forceRefresh, cancellation) async {
      callCount++;
      if (callCount == 1) {
        await pause.pause();
        return const FeatureResult.success(summary: '旧请求迟到结果');
      }
      return const FeatureResult.success(summary: '新页面最新结果');
    };

    const key = LibbookSeatsKey(
      areaId: '10',
      day: '2026-09-21',
      segment: '1',
      startTime: '08:00',
      endTime: '22:00',
    );
    final store = ResourceStore(
      client: client,
      dynamicEvictionDuration: const Duration(milliseconds: 20),
    );
    addTearDown(store.dispose);

    final oldSlot = store.dynamicSlot<FeatureResult>(key);
    void noop() {}
    oldSlot.addListener(noop);
    final oldReq = store.refreshDynamicSlot<FeatureResult>(key);
    await pause.reached;

    // 离开页面并在宽限期满后驱逐旧槽位
    oldSlot.removeListener(noop);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(store.hasDynamicSlot(key), isFalse);
    expect(client.cancelledDynamicKeys, [key]);

    // 重新进入同一页面并完成第二次请求
    final newSlot = store.dynamicSlot<FeatureResult>(key);
    newSlot.addListener(noop);
    await store.refreshDynamicSlot<FeatureResult>(key);
    expect(newSlot.value.data?.summary, '新页面最新结果');

    // 放行旧请求：既不复活旧槽位，也不覆写新槽位
    pause.release();
    await oldReq;
    expect(store.dynamicSlot<FeatureResult>(key), same(newSlot));
    expect(newSlot.value.data?.summary, '新页面最新结果');
    newSlot.removeListener(noop);
  });
}
