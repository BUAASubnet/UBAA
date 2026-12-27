import 'package:flutter/widgets.dart';

import '../../store/resource_slot.dart';

/// 在子树处于活跃可见状态期间持有槽位可见性引用，离屏或销毁时自动释放。
///
/// 配合 `DynamicSlotRegistry` 的宽限期回收机制，避免前台正在查看的动态槽位被误回收。
class SlotVisibilityScope extends StatefulWidget {
  const SlotVisibilityScope({
    super.key,
    required this.slots,
    required this.child,
  });

  final Iterable<ResourceSlot<dynamic>> slots;
  final Widget child;

  @override
  State<SlotVisibilityScope> createState() => _SlotVisibilityScopeState();
}

class _SlotVisibilityScopeState extends State<SlotVisibilityScope> {
  final Map<ResourceSlot<dynamic>, VoidCallback> _releases =
      <ResourceSlot<dynamic>, VoidCallback>{};
  bool _active = false;

  void _sync({required bool active}) {
    if (!active) {
      for (final release in _releases.values) {
        release();
      }
      _releases.clear();
      return;
    }
    final next = widget.slots.toSet();
    final stale = _releases.keys
        .where((slot) => !next.contains(slot) || slot.isDisposed)
        .toList(growable: false);
    for (final slot in stale) {
      _releases.remove(slot)?.call();
    }
    for (final slot in next) {
      if (!slot.isDisposed && !_releases.containsKey(slot)) {
        _releases[slot] = slot.retainVisibility();
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _active = TickerMode.valuesOf(context).enabled;
    _sync(active: _active);
  }

  @override
  void didUpdateWidget(covariant SlotVisibilityScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync(active: _active);
  }

  @override
  void dispose() {
    _sync(active: false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
