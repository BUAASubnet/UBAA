import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

void main() {
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.macOS);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('断网 0ms 立即收敛，恢复与切换接口经过 800ms 防抖合并并跨平台去重', () {
    for (final platform in [
      TargetPlatform.android,
      TargetPlatform.macOS,
      TargetPlatform.iOS,
      TargetPlatform.linux,
      TargetPlatform.windows,
    ]) {
      debugDefaultTargetPlatformOverride = platform;
      fakeAsync((time) {
        final events = StreamController<Set<String>>.broadcast();
        final monitor = LocalNetworkMonitor(
          readState: () async => {'wifi'},
          events: events.stream,
        );
        final hints = <bool>[];
        final subscription = monitor.changes.listen(hints.add);
        time.flushMicrotasks();
        // 初始在线状态建立基线，不触发伪恢复通知。
        expect(hints, isEmpty);

        // 相同集合（含空字符串过滤去重）不触发防抖或重连。
        events.add({'', 'wifi'});
        time.elapse(const Duration(seconds: 2));
        expect(hints, isEmpty);

        // 抖动切换到 cellular 后迅速回到 wifi：800ms 内合并后抵消。
        events.add({'cellular'});
        time.elapse(const Duration(milliseconds: 400));
        expect(hints, isEmpty);
        events.add({'wifi'});
        time.elapse(const Duration(milliseconds: 800));
        expect(hints, isEmpty);

        // 真实切网：等待 800ms 防抖后触发一次 true。
        events.add({'cellular'});
        time.elapse(const Duration(milliseconds: 799));
        expect(hints, isEmpty);
        time.elapse(const Duration(milliseconds: 1));
        expect(hints, [true]);

        // 断网（空集合）：0ms 立即发射 false，并取消尚未触发的防抖定时器。
        events.add({'wifi'});
        time.elapse(const Duration(milliseconds: 200));
        events.add(<String>{});
        time.flushMicrotasks();
        expect(hints, [true, false]);

        // 连续空集合去重。
        events.add(<String>{});
        time.flushMicrotasks();
        expect(hints, [true, false]);

        // 断网恢复：经过 800ms 防抖后发射 true。
        events.add({'wifi'});
        time.elapse(const Duration(milliseconds: 799));
        expect(hints, [true, false]);
        time.elapse(const Duration(milliseconds: 1));
        expect(hints, [true, false, true]);

        unawaited(subscription.cancel());
        unawaited(events.close());
        time.flushMicrotasks();
      });
    }
  });

  test('系统事件完整交付且没有周期轮询，初始空网立即发射 false', () {
    fakeAsync((time) {
      final events = StreamController<Set<String>>.broadcast();
      var reads = 0;
      final hints = <bool>[];
      final monitor = LocalNetworkMonitor(
        readState: () async {
          reads++;
          return {};
        },
        events: events.stream,
      );
      final subscription = monitor.changes.listen(hints.add);
      time.flushMicrotasks();
      expect(hints, [false]);

      events.add({'wifi'});
      time.elapse(const Duration(milliseconds: 800));
      expect(hints, [false, true]);

      events.add({'wifi'});
      time.elapse(const Duration(seconds: 1));
      expect(hints, [false, true]);

      events.add(<String>{});
      time.flushMicrotasks();
      expect(hints, [false, true, false]);

      events.add({'mobile'});
      time.elapse(const Duration(milliseconds: 800));
      expect(hints, [false, true, false, true]);

      time.elapse(const Duration(minutes: 1));
      time.flushMicrotasks();
      expect(reads, 1);
      expect(time.periodicTimerCount, 0);
      unawaited(subscription.cancel());
      time.flushMicrotasks();
      expect(events.hasListener, isFalse);
    });
  });

  test('迟到初始查询不能覆盖新事件或重新订阅后的状态', () {
    fakeAsync((time) {
      final events = StreamController<Set<String>>.broadcast();
      final gate = Completer<Set<String>>();
      var calls = 0;
      final hints = <bool>[];
      final monitor = LocalNetworkMonitor(
        readState: () => ++calls == 1 ? gate.future : Future.value({'mobile'}),
        events: events.stream,
      );
      final first = monitor.changes.listen(hints.add);
      events.add({'wifi'});
      time.flushMicrotasks();
      unawaited(first.cancel());
      time.flushMicrotasks();

      final second = monitor.changes.listen(hints.add);
      time.flushMicrotasks();
      // 第二次订阅通过 readState 得到 mobile，与前一次的 wifi 不同，触发防抖；
      // 首次订阅的迟到 future 完成时已被 epoch/revision 拦截。
      gate.complete({'ethernet'});
      time.elapse(const Duration(milliseconds: 799));
      expect(hints, isEmpty);
      time.elapse(const Duration(milliseconds: 1));
      expect(hints, [true]);

      events.add({'wifi'});
      time.elapse(const Duration(milliseconds: 800));
      expect(hints, [true, true]);

      unawaited(second.cancel());
      unawaited(events.close());
      time.flushMicrotasks();
    });
  });
}
