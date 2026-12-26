import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/detail_fields.dart' show DetailField;
import '../../common/paged_list.dart';
import '../../common/resource_page_scaffold.dart';
import '../../common/slot_visibility_scope.dart';
import '../../common/tag.dart';
import '../../shared/dialogs/sheet.dart' show UiSheetBody, showUiSheet;
import '../../shared/infinite_scroll.dart';
import '../../shared/refresh.dart' show RefreshViewport;
import '../../shared/when.dart' show uiShortRange;
import '../../theme.dart';
import '../../write_callbacks.dart';

/// 图书馆“我的预约”分页视图：直接订阅 `LibbookBookingsKey` 与 `PagedList<LibBookBooking>`。
class LibbookBookingsView extends StatefulWidget {
  const LibbookBookingsView({
    super.key,
    required this.store,
    required this.cacheEpoch,
    this.onCancel,
    this.writeBusy = false,
    this.pageSize = 20,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final LibbookCancelStarter? onCancel;
  final bool writeBusy;
  final int pageSize;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<LibbookBookingsView> createState() => LibbookBookingsViewState();
}

class LibbookBookingsViewState extends State<LibbookBookingsView> {
  final _paged = PagedList<LibBookBooking>(
    keyOf: (booking) => booking.id,
    firstPage: 1,
  );
  final Map<String, (int page, int limit)> _bookingPages =
      <String, (int, int)>{};
  int _requestedPage = 1;
  String _searchText = '';
  int _filterGeneration = 0;
  ReadResult<LibBookBookingsPage>? _lastConsumed;
  late ResourceSlot<ReadResult<LibBookBookingsPage>> _slot;
  int _generation = 0;

  LibbookBookingsKey _keyFor(int page) =>
      LibbookBookingsKey(page: page, limit: widget.pageSize);

  @override
  void initState() {
    super.initState();
    _slot = widget.store.dynamicSlot<ReadResult<LibBookBookingsPage>>(
      _keyFor(_requestedPage),
    );
    _slot.addListener(_onSlotChanged);
    widget.onRegisterRefresh?.call(refresh);
    widget.onSyncSlotChanged?.call(_slot);
    _consumeCurrentSlot();
    unawaited(_ensureLoaded());
  }

  @override
  void didUpdateWidget(covariant LibbookBookingsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store) ||
        oldWidget.cacheEpoch != widget.cacheEpoch ||
        oldWidget.pageSize != widget.pageSize) {
      _generation++;
      _paged.reset();
      _bookingPages.clear();
      _requestedPage = 1;
      _lastConsumed = null;
      _rebindSlot(_keyFor(1));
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
    super.dispose();
  }

  void _rebindSlot(LibbookBookingsKey key) {
    final next = widget.store.dynamicSlot<ReadResult<LibBookBookingsPage>>(key);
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

  void _consumeCurrentSlot() {
    final state = _slot.value;
    final result = state.data;
    if (result == null) {
      if (!state.isBusy && state.issue != null && _paged.isLoading) {
        _paged.fail();
      }
      return;
    }
    if (identical(_lastConsumed, result)) return;
    _lastConsumed = result;
    final page = result.data.page > 0 ? result.data.page : _requestedPage;
    final limit = result.data.limit > 0 ? result.data.limit : widget.pageSize;
    if (page <= 1) _bookingPages.clear();
    for (final booking in result.data.bookings) {
      _bookingPages[booking.id] = (page, limit);
    }
    _paged.acceptResult(result, (data) => data.bookings);
  }

  Future<void> _ensureLoaded() {
    final state = _slot.value;
    if (!state.hasData || _slot.isStale(clock.now())) {
      return widget.store.refreshDynamicSlot<ReadResult<LibBookBookingsPage>>(
        _keyFor(_requestedPage),
        userInitiated: false,
        forceRefresh: false,
      );
    }
    return Future<void>.value();
  }

  Future<void> refresh() async {
    final generation = ++_generation;
    _requestedPage = 1;
    _lastConsumed = null;
    _paged.reset();
    _bookingPages.clear();
    _rebindSlot(_keyFor(1));
    if (mounted) setState(() {});
    await widget.store.refreshDynamicSlot<ReadResult<LibBookBookingsPage>>(
      _keyFor(1),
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
    await widget.store.refreshDynamicSlot<ReadResult<LibBookBookingsPage>>(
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

  List<LibBookBooking> _filtered(List<LibBookBooking> items) {
    final query = _searchText.trim().toLowerCase();
    if (query.isEmpty) return items;
    return items
        .where(
          (booking) => <String>[
            booking.nameMerge,
            booking.areaName,
            booking.seatNo,
            booking.day,
            booking.beginTime,
            booking.endTime,
            booking.statusName,
            booking.id,
          ].any((value) => value.toLowerCase().contains(query)),
        )
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final state = _slot.value;
    final items = _paged.items;
    final scaffoldState = _requestedPage > 1 && items.isNotEmpty
        ? SlotState<ReadResult<LibBookBookingsPage>>(
            data:
                state.data ??
                ReadResult<LibBookBookingsPage>(
                  data: LibBookBookingsPage(
                    complete: true,
                    bookings: items,
                    page: _paged.lastLoadedPage,
                    limit: widget.pageSize,
                    total: _paged.pageInfo?.total ?? items.length,
                  ),
                ),
            activity: SyncActivity.idle,
            updatedAt: state.updatedAt,
            stale: state.stale,
          )
        : state;
    final paging = _paged.pagingState;
    return SlotVisibilityScope(
      slots: [_slot],
      child: ResourcePageScaffold<LibBookBookingsPage>(
        state: scaffoldState,
        isEmpty: (data) => items.isEmpty && data.bookings.isEmpty,
        emptyTitle: '暂无预约记录',
        emptyIcon: Icons.event_seat_outlined,
        writeBusy: widget.writeBusy,
        searchHint: '搜索预约记录',
        searchMemoryKey: 'libbook_bookings',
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
            items.isNotEmpty ? items : data.bookings,
          );
          return InfiniteScroll(
            onLoadMore: _loadMore,
            loading: paging.loading,
            error: paging.error,
            hasMore: paging.hasMore,
            child: KeyedSubtree(
              key: ValueKey((paging.generation, _filterGeneration)),
              child: visibleItems.isEmpty
                  ? const RefreshViewport(child: Center(child: Text('没有匹配的预约')))
                  : ListView.separated(
                      padding: UbaaTheme.pageInsets(context, top: 8),
                      itemCount: visibleItems.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 12),
                      itemBuilder: (context, index) => _bookingCard(
                        context,
                        visibleItems[index],
                        writesEnabled: writesEnabled,
                        fallbackPage: data.page > 0 ? data.page : 1,
                        fallbackLimit: data.limit > 0
                            ? data.limit
                            : widget.pageSize,
                      ),
                    ),
            ),
          );
        },
      ),
    );
  }

  Widget _bookingCard(
    BuildContext context,
    LibBookBooking booking, {
    required bool writesEnabled,
    required int fallbackPage,
    required int fallbackLimit,
  }) {
    final (page, limit) =
        _bookingPages[booking.id] ?? (fallbackPage, fallbackLimit);
    final action = booking.cancelAction(
      page: page,
      limit: limit,
      writesEnabled: writesEnabled,
    );
    final canCancel =
        action?.eligibility == ActionEligibility.allowed &&
        action!.bookingId.trim().isNotEmpty &&
        action.page > 0 &&
        action.limit > 0;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final range =
        uiShortRange(
          booking.beginTime.contains('-') || booking.day.trim().isEmpty
              ? booking.beginTime
              : '${booking.day} ${booking.beginTime}',
          booking.endTime.contains('-') || booking.day.trim().isEmpty
              ? booking.endTime
              : '${booking.day} ${booking.endTime}',
        ) ??
        '${booking.beginTime}–${booking.endTime}';
    final seat = '座位 ${booking.seatNo}';
    final place =
        booking.areaName.trim().isEmpty ||
            booking.areaName.trim() == booking.seatNo.trim()
        ? seat
        : '${booking.areaName} · $seat';
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    booking.nameMerge,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                UiTag(
                  booking.statusName.isEmpty ? '状态未说明' : booking.statusName,
                ),
                IconButton(
                  tooltip: '预约详情',
                  icon: const Icon(Icons.info_outline, size: 20),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => showUiSheet<void>(
                    context,
                    builder: (context) => UiSheetBody(
                      title: booking.nameMerge,
                      subtitle: booking.statusName.isEmpty
                          ? null
                          : booking.statusName,
                      children: [
                        if (booking.id.trim().isNotEmpty)
                          DetailField(label: '预约编号', value: booking.id),
                        if (booking.areaName.trim().isNotEmpty)
                          DetailField(label: '分区', value: booking.areaName),
                        if (booking.seatNo.trim().isNotEmpty)
                          DetailField(label: '座位', value: booking.seatNo),
                        if (booking.day.trim().isNotEmpty)
                          DetailField(label: '日期', value: booking.day),
                        DetailField(
                          label: '时段',
                          value: '${booking.beginTime}–${booking.endTime}',
                        ),
                        if (booking.statusName.trim().isNotEmpty)
                          DetailField(label: '状态', value: booking.statusName),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(range, style: theme.textTheme.bodyMedium),
                  const SizedBox(height: 2),
                  Text(
                    place,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (action != null &&
                widget.onCancel != null &&
                booking.cancelEligibility != ActionEligibility.denied) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: writesEnabled && canCancel
                    ? () => widget.onCancel!(action)
                    : null,
                icon: const Icon(Icons.event_busy),
                label: const Text('取消预约'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
