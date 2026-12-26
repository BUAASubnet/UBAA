import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/resource_page_scaffold.dart';
import '../../common/slot_visibility_scope.dart';
import '../../theme.dart';
import '../../write_callbacks.dart';
import 'order_row.dart' show CgyyOrderCard;

/// 北京研讨室单笔订单详情页：直接订阅 `CgyyOrderDetailKey(orderId)`。
class CgyyOrderDetailPage extends StatefulWidget {
  const CgyyOrderDetailPage({
    super.key,
    required this.store,
    required this.cacheEpoch,
    required this.orderId,
    this.onCancel,
    this.writeBusy = false,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final int orderId;
  final CgyyCancelStarter? onCancel;
  final bool writeBusy;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<CgyyOrderDetailPage> createState() => _CgyyOrderDetailPageState();
}

class _CgyyOrderDetailPageState extends State<CgyyOrderDetailPage> {
  late ResourceSlot<ReadResult<CgyyOrder>> _slot;

  CgyyOrderDetailKey get _key => CgyyOrderDetailKey(widget.orderId);

  @override
  void initState() {
    super.initState();
    _slot = widget.store.dynamicSlot<ReadResult<CgyyOrder>>(_key);
    _slot.addListener(_onChanged);
    widget.onRegisterRefresh?.call(refresh);
    widget.onSyncSlotChanged?.call(_slot);
    unawaited(_ensureLoaded());
  }

  @override
  void didUpdateWidget(covariant CgyyOrderDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store) ||
        oldWidget.orderId != widget.orderId ||
        oldWidget.cacheEpoch != widget.cacheEpoch) {
      final next = widget.store.dynamicSlot<ReadResult<CgyyOrder>>(_key);
      if (!identical(_slot, next)) {
        _slot.removeListener(_onChanged);
        _slot = next;
        _slot.addListener(_onChanged);
        widget.onSyncSlotChanged?.call(_slot);
      }
      unawaited(refresh());
    }
    if (oldWidget.onRegisterRefresh != widget.onRegisterRefresh) {
      widget.onRegisterRefresh?.call(refresh);
    }
  }

  @override
  void dispose() {
    _slot.removeListener(_onChanged);
    widget.onRegisterRefresh?.call(null);
    widget.onSyncSlotChanged?.call(null);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _ensureLoaded() {
    if (!_slot.value.hasData || _slot.isStale(clock.now())) {
      return widget.store.refreshDynamicSlot<ReadResult<CgyyOrder>>(
        _key,
        userInitiated: false,
        forceRefresh: false,
      );
    }
    return Future<void>.value();
  }

  Future<void> refresh() =>
      widget.store.refreshDynamicSlot<ReadResult<CgyyOrder>>(
        _key,
        userInitiated: true,
        forceRefresh: true,
      );

  @override
  Widget build(BuildContext context) => SlotVisibilityScope(
    slots: [_slot],
    child: ResourcePageScaffold<CgyyOrder>(
      hasWriteActions: true,
      state: _slot.value,
      isEmpty: (order) => order.id <= 0,
      emptyTitle: '暂无订单详情',
      emptyIcon: Icons.meeting_room_outlined,
      writeBusy: widget.writeBusy,
      onRetry: () => unawaited(refresh()),
      onRefresh: refresh,
      builder: (context, order, writesEnabled) => ListView(
        padding: UbaaTheme.pageInsets(context, top: 8),
        children: [
          CgyyOrderCard(
            order: order,
            hangzhou: false,
            isDetail: true,
            writesEnabled: writesEnabled,
            onCancel: widget.onCancel,
          ),
        ],
      ),
    ),
  );
}
