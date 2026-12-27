import 'dart:collection';

import 'package:ubaa_app/domain.dart';

/// 绑定到单个 [BhpanService] 实例的会话内元数据缓存（SWR，仅缓存目录与文档库快照）。
///
/// 通过 [Expando] 按服务身份隔离不同账号与会话，服务回收后自动释放；
/// 绝不缓存收到的分享（`receivedShare`）。
final class BhpanMemoryCache {
  BhpanMemoryCache._();

  static const int _maxEntries = 32;
  static final Expando<BhpanMemoryCache> _byService = Expando<BhpanMemoryCache>(
    'bhpan-memory-cache',
  );

  static BhpanMemoryCache of(BhpanService service, {Object? scopeKey}) {
    final cache = _byService[service] ??= BhpanMemoryCache._();
    if (scopeKey != null && cache._scopeKey != scopeKey) {
      cache.clearAll();
      cache._scopeKey = scopeKey;
    }
    return cache;
  }

  Object? _scopeKey;
  BhpanItem? personalRoot;
  final LinkedHashMap<Object, BhpanPage> _pages =
      LinkedHashMap<Object, BhpanPage>();

  static Object? _keyFor(BhpanRead query) => switch (query.view) {
    BhpanReadView.directory when query.target != null => (
      BhpanReadView.directory,
      query.target!,
    ),
    BhpanReadView.roots => (BhpanReadView.roots, query.root),
    _ => null,
  };

  BhpanPage? pageFor(BhpanRead query) {
    final key = _keyFor(query);
    if (key == null) return null;
    final page = _pages.remove(key);
    if (page == null) return null;
    _pages[key] = page;
    return page;
  }

  BhpanPage? directoryPage(String handle) =>
      pageFor(BhpanRead(BhpanReadView.directory, target: handle));

  void putPage(BhpanRead query, BhpanPage page) {
    final key = _keyFor(query);
    if (key == null) return;
    _pages.remove(key);
    _pages[key] = page;
    while (_pages.length > _maxEntries) {
      _pages.remove(_pages.keys.first);
    }
  }

  void clearPages() {
    _pages.clear();
  }

  void clearAll() {
    personalRoot = null;
    _pages.clear();
  }
}
