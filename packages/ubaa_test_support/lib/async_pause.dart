import 'dart:async';

/// 让测试在任意异步边界等待任务到达，再按指定顺序放行。每个暂停点使用一次。
final class AsyncPause {
  final _reached = Completer<void>();
  final _released = Completer<void>();

  Future<void> get reached => _reached.future;

  Future<void> pause() {
    _reached.complete();
    return _released.future;
  }

  void release() => _released.complete();
}
