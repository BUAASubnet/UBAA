import 'package:flutter/foundation.dart';

/// 轻量级派生可监听对象：仅在按结构相等性（`==`）判定值真正变化时通知下游。
final class ComputedListenable<T> extends ChangeNotifier
    implements ValueListenable<T> {
  ComputedListenable({
    required List<Listenable> dependencies,
    required T Function() compute,
    bool Function(T previous, T next)? equals,
  }) : _dependencies = List<Listenable>.unmodifiable(dependencies),
       _compute = compute,
       _equals = equals ?? _defaultEquals {
    _cached = _compute();
  }

  final List<Listenable> _dependencies;
  final T Function() _compute;
  final bool Function(T previous, T next) _equals;
  late T _cached;
  final Map<VoidCallback, int> _listenerRefs = <VoidCallback, int>{};
  bool _disposed = false;

  static bool _defaultEquals<V>(V a, V b) => a == b;

  static ComputedListenable<R> combine2<A, B, R>(
    ValueListenable<A> first,
    ValueListenable<B> second,
    R Function(A a, B b) compute, {
    bool Function(R previous, R next)? equals,
  }) => ComputedListenable<R>(
    dependencies: <Listenable>[first, second],
    compute: () => compute(first.value, second.value),
    equals: equals,
  );

  static ComputedListenable<R> combine3<A, B, C, R>(
    ValueListenable<A> first,
    ValueListenable<B> second,
    ValueListenable<C> third,
    R Function(A a, B b, C c) compute, {
    bool Function(R previous, R next)? equals,
  }) => ComputedListenable<R>(
    dependencies: <Listenable>[first, second, third],
    compute: () => compute(first.value, second.value, third.value),
    equals: equals,
  );

  static ComputedListenable<R> combine4<A, B, C, D, R>(
    ValueListenable<A> first,
    ValueListenable<B> second,
    ValueListenable<C> third,
    ValueListenable<D> fourth,
    R Function(A a, B b, C c, D d) compute, {
    bool Function(R previous, R next)? equals,
  }) => ComputedListenable<R>(
    dependencies: <Listenable>[first, second, third, fourth],
    compute: () =>
        compute(first.value, second.value, third.value, fourth.value),
    equals: equals,
  );

  @override
  T get value => _listenerRefs.isNotEmpty ? _cached : _compute();

  void _onDependencyChanged() {
    if (_disposed) return;
    final next = _compute();
    if (_equals(_cached, next)) return;
    _cached = next;
    notifyListeners();
  }

  @override
  void addListener(VoidCallback listener) {
    if (_disposed) return;
    final wasIdle = _listenerRefs.isEmpty;
    super.addListener(listener);
    _listenerRefs.update(listener, (count) => count + 1, ifAbsent: () => 1);
    if (wasIdle) {
      _cached = _compute();
      for (final dep in _dependencies) {
        dep.addListener(_onDependencyChanged);
      }
    }
  }

  @override
  void removeListener(VoidCallback listener) {
    final count = _listenerRefs[listener];
    if (_disposed || count == null) return;
    super.removeListener(listener);
    if (count == 1) {
      _listenerRefs.remove(listener);
    } else {
      _listenerRefs[listener] = count - 1;
    }
    if (_listenerRefs.isEmpty) {
      for (final dep in _dependencies) {
        dep.removeListener(_onDependencyChanged);
      }
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_listenerRefs.isNotEmpty) {
      for (final dep in _dependencies) {
        dep.removeListener(_onDependencyChanged);
      }
      _listenerRefs.clear();
    }
    super.dispose();
  }
}
