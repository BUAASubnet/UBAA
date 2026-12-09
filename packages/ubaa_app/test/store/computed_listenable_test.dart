import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';

void main() {
  test('重复移除同一回调和移除未注册回调后仍通知其余订阅者', () {
    final source = ValueNotifier(0);
    final derived = ComputedListenable(
      dependencies: [source],
      compute: () => source.value,
    );
    addTearDown(source.dispose);
    addTearDown(derived.dispose);
    var notifications = 0;
    void active() => notifications++;
    void removed() {}
    derived.addListener(active);
    derived.addListener(removed);
    derived.addListener(removed);
    derived.removeListener(removed);
    derived.removeListener(removed);
    derived.removeListener(removed);
    derived.removeListener(() {});
    source.value = 1;
    expect(notifications, 1);
    expect(derived.value, 1);
  });

  test('ComputedListenable 仅在输出值变化（!=）时通知下游订阅者', () {
    final left = ValueNotifier<int>(1);
    final right = ValueNotifier<int>(2);
    final paritySum = ComputedListenable.combine2(
      left,
      right,
      (a, b) => (a + b).isEven,
    );
    addTearDown(() {
      paritySum.dispose();
      left.dispose();
      right.dispose();
    });

    var notifications = 0;
    void listener() => notifications++;
    paritySum.addListener(listener);

    expect(paritySum.value, isFalse);
    left.value = 3; // 3 + 2 = 5，依然是奇数，结构相等去重不触发通知
    expect(paritySum.value, isFalse);
    expect(notifications, 0);

    right.value = 3; // 3 + 3 = 6，变成偶数，触发 1 次通知
    expect(paritySum.value, isTrue);
    expect(notifications, 1);

    paritySum.removeListener(listener);
    left.value = 4; // 无人监听时不向外部通知
    expect(notifications, 1);
    expect(paritySum.value, isFalse);
  });

  test('combine3 与 combine4 正确绑定并在无监听者时解除上游订阅', () {
    final a = ValueNotifier<int>(1);
    final b = ValueNotifier<int>(10);
    final c = ValueNotifier<int>(100);
    final d = ValueNotifier<int>(1000);

    final c3 = ComputedListenable.combine3(a, b, c, (x, y, z) => x + y + z);
    final c4 = ComputedListenable.combine4(
      a,
      b,
      c,
      d,
      (w, x, y, z) => w + x + y + z,
    );
    addTearDown(() {
      c3.dispose();
      c4.dispose();
      a.dispose();
      b.dispose();
      c.dispose();
      d.dispose();
    });

    var c3Hits = 0;
    var c4Hits = 0;
    void onC3() => c3Hits++;
    void onC4() => c4Hits++;

    c3.addListener(onC3);
    c4.addListener(onC4);
    expect(c3.value, 111);
    expect(c4.value, 1111);

    d.value = 2000;
    expect(c3Hits, 0);
    expect(c4Hits, 1);
    expect(c4.value, 2111);

    c3.removeListener(onC3);
    c4.removeListener(onC4);
    a.value = 2;
    expect(c3Hits, 0);
    expect(c4Hits, 1);
    // 重新读取仍返回实时组合值
    expect(c3.value, 112);
    expect(c4.value, 2112);
  });
}
