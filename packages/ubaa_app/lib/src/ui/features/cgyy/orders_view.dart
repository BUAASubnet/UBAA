import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/paged_list.dart';
import '../../common/resource_page_scaffold.dart';
import '../../common/slot_visibility_scope.dart';
import '../../shared/infinite_scroll.dart';
import '../../shared/refresh.dart' show RefreshViewport;
import '../../theme.dart';
import '../../write_callbacks.dart';
import 'order_row.dart' show CgyyOrderCard, uiCgyyOrderSearchValues;

/// 研讨室 / 杭州空间“我的预约”分页列表：直接订阅 `CgyyOrdersKey`（0-based）与 `PagedList<CgyyOrder>`。
class CgyyOrdersView extends StatefulWidget {
  const CgyyOrdersView({
    super.key,
    required this.store,
    required this.cacheEpoch,
    this.hangzhou = false,
    this.pageSize = 20,
    this.onOpenDetail,
    this.onCancel,
    this.hangzhouCallbacks,
    this.writeBusy = false,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final bool hangzhou;
  final int pageSize;
  final ValueChanged<int>? onOpenDetail;
  final CgyyCancelStarter? onCancel;
  final HangzhouCgyyWriteCallbacks? hangzhouCallbacks;
  final bool writeBusy;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<CgyyOrdersView> createState() => CgyyOrdersViewState();
}

class CgyyOrdersViewState extends State<CgyyOrdersView> {
  final _paged = PagedList<CgyyOrder>(keyOf: (order) => order.id, firstPage: 0);
  final _scrollController = ScrollController();
  int _requestedPage = 0;
  String _searchText = '';
  int _filterGeneration = 0;
  ReadResult<CgyyOrdersPage>? _lastConsumed;
  late ResourceSlot<ReadResult<CgyyOrdersPage>> _slot;
  int _generation = 0;

  CgyyOrdersKey _keyFor(int page) => CgyyOrdersKey(
    page: page,
    size: widget.pageSize,
    hangzhou: widget.hangzhou,
  );

  @override
  void initState() {
    super.initState();
    _slot = widget.store.dynamicSlot<ReadResult<CgyyOrdersPage>>(
      _keyFor(_requestedPage),
    );
    _slot.addListener(_onSlotChanged);
    widget.onRegisterRefresh?.call(refresh);
    widget.onSyncSlotChanged?.call(_slot);
    _consumeCurrentSlot();
    unawaited(_ensureLoaded());
  }

  @override
  void didUpdateWidget(covariant CgyyOrdersView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store) ||
        oldWidget.cacheEpoch != widget.cacheEpoch ||
        oldWidget.hangzhou != widget.hangzhou ||
        oldWidget.pageSize != widget.pageSize) {
      _generation++;
      _paged.reset();
      _requestedPage = 0;
      _lastConsumed = null;
      _rebindSlot(_keyFor(0));
      unawaited(refresh());
    }
    if (oldWidget.onRegisterRefresh != widget.onRegisterRefresh) {
      widget.onRegisterRefresh?.call(refresh);
    }
  }

  @override
  void dispose() {
    _slot.removeListener(_onSlotChanged);
    widget.onRegisterRefresh?.call(null);
    widget.onSyncSlotChanged?.call(null);
    _scrollController.dispose();
    super.dispose();
  }

  void _rebindSlot(CgyyOrdersKey key) {
    final next = widget.store.dynamicSlot<ReadResult<CgyyOrdersPage>>(key);
    if (!identical(_slot, next)) {
      _slot.removeListener(_onSlotChanged);
      _slot = next;
      _slot.addListener(_onSlotChanged);
      widget.onSyncSlotChanged?.call(_slot);
    }
  }

  void _onSlotChanged() {
    if (!mounted) return;
    _consumeCurrentSlot();
    setState(() {});
  }

  // 失效后的首屏重读不能让旧订单重新进入已经清空的分页列表。
  SlotState<ReadResult<CgyyOrdersPage>> get _pageState {
    final state = _slot.value;
    if (_requestedPage == 0 &&
        _paged.items.isEmpty &&
        state.stale &&
        (state.isBusy || state.issue != null)) {
      return SlotState(activity: state.activity, issue: state.issue);
    }
    return state;
  }

  void _consumeCurrentSlot() {
    final state = _pageState;
    final result = state.data;
    if (result == null) {
      if (!state.isBusy && state.issue != null && _paged.isLoading) {
        _paged.fail();
      }
      return;
    }
    if (identical(_lastConsumed, result)) return;
    _lastConsumed = result;
    final data = result.data;
    final pagination =
        result.pagination ??
        PageInfo(
          page: data.number + 1,
          size: data.size <= 0 ? widget.pageSize : data.size,
          total: data.totalElements < 0 ? 0 : data.totalElements,
          totalPages: data.totalPages > 0 ? data.totalPages : null,
        );
    _paged.acceptPage(
      data.content,
      pagination: pagination,
      evidence: result.evidence,
      partialError: result.partialError,
    );
  }

  Future<void> _ensureLoaded() {
    final state = _slot.value;
    if (!state.hasData || _slot.isStale(clock.now())) {
      return widget.store.refreshDynamicSlot<ReadResult<CgyyOrdersPage>>(
        _keyFor(_requestedPage),
        userInitiated: false,
        forceRefresh: false,
      );
    }
    return Future<void>.value();
  }

  Future<void> refresh() async {
    final generation = ++_generation;
    _requestedPage = 0;
    _lastConsumed = null;
    _paged.reset();
    _rebindSlot(_keyFor(0));
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    if (mounted) setState(() {});
    await widget.store.refreshDynamicSlot<ReadResult<CgyyOrdersPage>>(
      _keyFor(0),
      userInitiated: true,
      forceRefresh: true,
    );
    if (mounted && generation == _generation) {
      _consumeCurrentSlot();
      setState(() {});
    }
  }

  Future<void> _loadMore() async {
    final nextPage = _paged.beginNextPage();
    if (nextPage == null) return;
    final generation = ++_generation;
    _requestedPage = nextPage;
    _lastConsumed = null;
    _rebindSlot(_keyFor(nextPage));
    if (mounted) setState(() {});
    await widget.store.refreshDynamicSlot<ReadResult<CgyyOrdersPage>>(
      _keyFor(nextPage),
      userInitiated: false,
      forceRefresh: true,
    );
    if (!mounted || generation != _generation) return;
    final state = _slot.value;
    if (state.issue != null && state.data == null) {
      _paged.fail();
    } else {
      _consumeCurrentSlot();
    }
    setState(() {});
  }

  List<CgyyOrder> _filtered(List<CgyyOrder> items) {
    final query = _searchText.trim().toLowerCase();
    if (query.isEmpty) return items;
    return items
        .where(
          (order) => uiCgyyOrderSearchValues(
            order,
            hangzhou: widget.hangzhou,
          ).any((value) => value.toLowerCase().contains(query)),
        )
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final state = _pageState;
    final items = _paged.items;
    final scaffoldState = _requestedPage > 0 && items.isNotEmpty
        ? SlotState<ReadResult<CgyyOrdersPage>>(
            data:
                state.data ??
                ReadResult<CgyyOrdersPage>(
                  data: CgyyOrdersPage(
                    complete: true,
                    content: items,
                    totalElements: _paged.pageInfo?.total ?? items.length,
                    totalPages: _paged.pageInfo?.effectiveTotalPages ?? 1,
                    size: widget.pageSize,
                    number: _paged.lastLoadedPage > 0
                        ? _paged.lastLoadedPage - 1
                        : 0,
                  ),
                  resolvedRoute: _lastConsumed?.resolvedRoute,
                  evidence: _lastConsumed?.evidence,
                  partialError: _lastConsumed?.partialError,
                ),
            activity: SyncActivity.idle,
            updatedAt: state.updatedAt,
            stale: state.stale,
          )
        : state;
    final paging = _paged.pagingState;
    return SlotVisibilityScope(
      slots: [_slot],
      child: ResourcePageScaffold<CgyyOrdersPage>(
        state: scaffoldState,
        isEmpty: (data) => items.isEmpty && data.content.isEmpty,
        emptyTitle: widget.hangzhou ? '暂无杭州空间预约记录' : '暂无研讨室预约记录',
        emptyIcon: Icons.meeting_room_outlined,
        writeBusy: widget.writeBusy,
        searchHint: '搜索预约记录',
        searchMemoryKey: widget.hangzhou
            ? 'hangzhou_cgyy_orders'
            : 'cgyy_orders',
        onSearchChanged: (value) {
          if (_searchText != value) {
            setState(() {
              _searchText = value;
              _filterGeneration++;
            });
          }
        },
        onRetry: () => unawaited(refresh()),
        onRefresh: refresh,
        builder: (context, data, writesEnabled) {
          final visibleItems = _filtered(
            items.isNotEmpty ? items : data.content,
          );
          return InfiniteScroll(
            onLoadMore: _loadMore,
            loading: paging.loading,
            error: paging.error,
            hasMore: paging.hasMore,
            child: KeyedSubtree(
              key: ValueKey((paging.generation, _filterGeneration)),
              child: visibleItems.isEmpty
                  ? const RefreshViewport(child: Center(child: Text('没有匹配的详情')))
                  : ListView.separated(
                      controller: _scrollController,
                      padding: UbaaTheme.pageInsets(context, top: 8),
                      itemCount: visibleItems.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 12),
                      itemBuilder: (context, index) {
                        final order = visibleItems[index];
                        return CgyyOrderCard(
                          order: order,
                          hangzhou: widget.hangzhou,
                          writesEnabled: writesEnabled,
                          onOpenDetail:
                              widget.hangzhou ||
                                  order.id <= 0 ||
                                  widget.onOpenDetail == null
                              ? null
                              : () => widget.onOpenDetail!(order.id),
                          onCancel: widget.hangzhou ? null : widget.onCancel,
                          hangzhouCallbacks: widget.hangzhou
                              ? widget.hangzhouCallbacks
                              : null,
                        );
                      },
                    ),
            ),
          );
        },
      ),
    );
  }
}
