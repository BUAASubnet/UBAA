import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../theme.dart';
import '../../write/cgyy/draft.dart' show CgyyFormContext, CgyyFormDraft;
import '../../write_callbacks.dart';
import 'orders_view.dart';
import 'reservation_flow.dart';

export 'order_detail_page.dart' show CgyyOrderDetailPage;

enum CgyyTab { reservation, orders }

/// 研讨室 / 杭州空间预约类型化页面：直接订阅 `CgyySitesKey`/`CgyyDayKey`/`CgyyOrdersKey`。
class CgyyPage extends StatefulWidget {
  const CgyyPage({
    super.key,
    required this.store,
    required this.cacheEpoch,
    this.hangzhou = false,
    this.initialTab = CgyyTab.reservation,
    this.onTabChanged,
    this.initialSiteId,
    this.initialDate,
    this.onlyAvailable = true,
    this.onShowAll,
    this.loadPurposes,
    this.loadDefaults,
    this.saveDefaults,
    this.onSubmit,
    this.onCancel,
    this.hangzhouCallbacks,
    this.onOpenLockCode,
    this.onOpenOrderDetail,
    this.writeBusy = false,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final bool hangzhou;
  final CgyyTab initialTab;
  final ValueChanged<CgyyTab>? onTabChanged;
  final int? initialSiteId;
  final DateTime? initialDate;
  final bool onlyAvailable;
  final VoidCallback? onShowAll;
  final Future<ReadResult<CgyyPurposeTypes>> Function(bool forceRefresh)?
  loadPurposes;
  final Future<CgyyReservationDefaults?> Function()? loadDefaults;
  final Future<void> Function(CgyyReservationDefaults)? saveDefaults;
  final CgyyReservationStarter? onSubmit;
  final CgyyCancelStarter? onCancel;
  final HangzhouCgyyWriteCallbacks? hangzhouCallbacks;
  final VoidCallback? onOpenLockCode;
  final ValueChanged<int>? onOpenOrderDetail;
  final bool writeBusy;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<CgyyPage> createState() => _CgyyPageState();
}

class _CgyyPageState extends State<CgyyPage> {
  final _draft = CgyyFormDraft();
  late CgyyTab _tab = widget.initialTab;

  void _registerTabRefresh(CgyyTab tab, Future<void> Function()? action) {
    if (tab != _tab) return;
    widget.onRegisterRefresh?.call(action);
  }

  void _setTabSyncSlot(CgyyTab tab, ResourceSlot<dynamic>? slot) {
    if (tab != _tab) return;
    widget.onSyncSlotChanged?.call(slot);
  }

  CgyyFormContext get _formContext => CgyyFormContext(
    draft: _draft,
    loadPurposes: widget.loadPurposes,
    loadDefaults: widget.loadDefaults,
    saveDefaults: widget.saveDefaults,
  );

  @override
  void didUpdateWidget(covariant CgyyPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cacheEpoch != widget.cacheEpoch) {
      _draft.clear();
    }
  }

  @override
  void dispose() {
    _draft.clear();
    _draft.dispose();
    widget.onRegisterRefresh?.call(null);
    widget.onSyncSlotChanged?.call(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final feature = widget.hangzhou ? FeatureId.hangzhouCgyy : FeatureId.cgyy;
    final tabs = SegmentedButton<CgyyTab>(
      key: ValueKey(('feature-tabs', feature)),
      showSelectedIcon: false,
      segments: [
        ButtonSegment<CgyyTab>(
          value: CgyyTab.reservation,
          label: Text(widget.hangzhou ? '场馆' : '预约'),
        ),
        const ButtonSegment<CgyyTab>(
          value: CgyyTab.orders,
          label: Text('我的预约'),
        ),
      ],
      selected: {_tab},
      onSelectionChanged: (selection) {
        final next = selection.single;
        if (next == _tab) return;
        setState(() => _tab = next);
        widget.onTabChanged?.call(next);
      },
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: UbaaTheme.pageInsets(context, top: 8, bottom: 4),
          child: !widget.hangzhou
              ? Row(
                  children: [
                    Expanded(child: tabs),
                    const SizedBox(width: 8),
                    IconButton.outlined(
                      key: const ValueKey('cgyy-lock-code'),
                      tooltip: '查看密码',
                      onPressed: widget.onOpenLockCode,
                      icon: const Icon(Icons.lock_outline),
                    ),
                  ],
                )
              : SizedBox(width: double.infinity, child: tabs),
        ),
        Expanded(
          child: _tab == CgyyTab.reservation
              ? CgyyReservationFlow(
                  store: widget.store,
                  cacheEpoch: widget.cacheEpoch,
                  hangzhouVenue: widget.hangzhou,
                  initialSiteId: widget.initialSiteId,
                  initialDate: widget.initialDate,
                  onlyAvailable: widget.onlyAvailable,
                  onShowAll: widget.onShowAll,
                  formContext: _formContext,
                  onSubmit: widget.hangzhou ? null : widget.onSubmit,
                  hangzhou: widget.hangzhou ? widget.hangzhouCallbacks : null,
                  writeBusy: widget.writeBusy,
                  onRegisterRefresh: (action) =>
                      _registerTabRefresh(CgyyTab.reservation, action),
                  onSyncSlotChanged: (slot) =>
                      _setTabSyncSlot(CgyyTab.reservation, slot),
                )
              : CgyyOrdersView(
                  store: widget.store,
                  cacheEpoch: widget.cacheEpoch,
                  hangzhou: widget.hangzhou,
                  onOpenDetail: widget.hangzhou
                      ? null
                      : widget.onOpenOrderDetail,
                  onCancel: widget.hangzhou ? null : widget.onCancel,
                  hangzhouCallbacks: widget.hangzhou
                      ? widget.hangzhouCallbacks
                      : null,
                  writeBusy: widget.writeBusy,
                  onRegisterRefresh: (action) =>
                      _registerTabRefresh(CgyyTab.orders, action),
                  onSyncSlotChanged: (slot) =>
                      _setTabSyncSlot(CgyyTab.orders, slot),
                ),
        ),
      ],
    );
  }
}
