final class AgentHostResourceStore {
  static int _next = 0;
  final _resources = <String, ({Object value, void Function()? dispose})>{};
  bool _closed = false;

  String put(Object value, {void Function()? dispose}) {
    if (_closed) {
      dispose?.call();
      throw StateError('轮次已结束');
    }
    final token = 'resource_${++_next}';
    _resources[token] = (value: value, dispose: dispose);
    return token;
  }

  T? take<T extends Object>(String token) {
    final value = _resources[token]?.value;
    if (value is! T) return null;
    _resources.remove(token);
    return value;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    for (final resource in _resources.values) {
      resource.dispose?.call();
    }
    _resources.clear();
  }
}
