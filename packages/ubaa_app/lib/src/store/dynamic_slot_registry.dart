import 'dart:async';

import 'resource_keys.dart';
import 'resource_slot.dart';

final class _DynamicSlotEntry {
  _DynamicSlotEntry(this.slot);

  final ResourceSlot<dynamic> slot;
  Timer? evictionTimer;
}

/// 按需复用动态槽位，并在槽位不再使用且数据过期后回收。
final class DynamicSlotRegistry {
  DynamicSlotRegistry({
    required Duration evictionDuration,
    required DateTime Function() now,
    void Function(DynamicResourceKey)? onEvicted,
  }) : _evictionDuration = evictionDuration,
       _now = now,
       _onEvicted = onEvicted;

  final Duration _evictionDuration;
  final DateTime Function() _now;
  final void Function(DynamicResourceKey)? _onEvicted;
  final _entries = <DynamicResourceKey, _DynamicSlotEntry>{};
  bool _disposed = false;

  int get count => _entries.length;
  bool contains(DynamicResourceKey key) => _entries.containsKey(key);

  Iterable<MapEntry<DynamicResourceKey, ResourceSlot<dynamic>>> get entries =>
      _entries.entries.map((entry) => MapEntry(entry.key, entry.value.slot));

  /// 无订阅的槽位在宽限期结束后回收，仍新鲜的数据保留至自身时效结束。
  ResourceSlot<T> slot<T>(DynamicResourceKey key) {
    final existing = _entries[key];
    if (existing != null) {
      _scheduleEviction(key, existing);
      return existing.slot as ResourceSlot<T>;
    }
    late final _DynamicSlotEntry entry;
    final slot = ResourceSlot<T>(
      staleTime: key.staleTime,
      backing: key.backing,
      onListenerCountChanged: (_) => _scheduleEviction(key, entry),
    );
    entry = _DynamicSlotEntry(slot);
    _entries[key] = entry;
    _scheduleEviction(key, entry);
    return slot;
  }

  void _scheduleEviction(DynamicResourceKey key, _DynamicSlotEntry entry) {
    entry.evictionTimer?.cancel();
    entry.evictionTimer = null;
    if (_disposed || entry.slot.listenerCount > 0 || entry.slot.isVisible) {
      return;
    }
    entry.evictionTimer = Timer(_evictionDuration, () => _evict(key));
  }

  void _evict(DynamicResourceKey key) {
    if (_disposed) return;
    final entry = _entries[key];
    if (entry == null || entry.slot.listenerCount > 0 || entry.slot.isVisible) {
      return;
    }
    final state = entry.slot.value;
    final at = state.updatedAt;
    if (state.hasData && !state.stale && at != null) {
      final remaining = at.add(entry.slot.staleTime).difference(_now());
      if (remaining > Duration.zero) {
        entry.evictionTimer = Timer(remaining, () => _evict(key));
        return;
      }
    }
    _entries.remove(key);
    entry.slot.dispose();
    _onEvicted?.call(key);
  }

  void clear() {
    for (final entry in _entries.values) {
      entry.evictionTimer?.cancel();
      entry.evictionTimer = null;
      entry.slot.dispose();
    }
    _entries.clear();
  }

  void dispose() {
    _disposed = true;
    clear();
  }
}
