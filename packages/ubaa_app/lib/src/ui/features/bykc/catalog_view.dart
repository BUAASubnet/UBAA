import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/paged_list.dart';
import '../../common/resource_page_scaffold.dart';
import '../../common/slot_visibility_scope.dart';
import '../../common/state_panel.dart';
import '../../shared/dialogs/sheet.dart' show UiSheetBody, showUiSheet;
import '../../shared/infinite_scroll.dart';
import '../../shared/loading.dart' show LoadingGlyph;
import '../../shared/refresh.dart' show RefreshViewport;
import '../../theme.dart';
import 'agenda_conflicts.dart';
import 'course_card.dart';
import 'detail_actions.dart';
import 'display.dart';
import 'filters.dart';

typedef BykcCourseWriteRunner =
    Future<void> Function(
      WriteOperation operation,
      int courseId, {
      Future<bool> Function()? refreshAfterWrite,
    });

/// 博雅课程目录视图：直接订阅 `BykcCoursesKey`（1-based）与 `PagedList<BykcCourseCatalogItem>`。
class BykcCatalogView extends StatefulWidget {
  const BykcCatalogView({
    super.key,
    required this.store,
    required this.cacheEpoch,
    this.pageSize = 20,
    this.visible = true,
    this.filters = const BykcCourseFilters.defaults(),
    this.onFiltersChanged,
    this.filterError,
    this.agenda,
    this.pendingCourseId,
    this.writeBusy = false,
    this.onOpenCourseDetail,
    this.onWrite,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final int pageSize;
  final bool visible;
  final BykcCourseFilters filters;
  final ValueChanged<BykcCourseFilters>? onFiltersChanged;
  final String? filterError;
  final BykcAgendaContext? agenda;
  final int? pendingCourseId;
  final bool writeBusy;
  final ValueChanged<BykcCourseCatalogItem>? onOpenCourseDetail;
  final BykcCourseWriteRunner? onWrite;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<BykcCatalogView> createState() => _BykcCatalogViewState();
}

class _BykcCatalogViewState extends State<BykcCatalogView> {
  final _paged = PagedList<BykcCourseCatalogItem>(
    keyOf: (item) => item.course.id,
    firstPage: 1,
  );
  final _scrollController = ScrollController();
  final _filterRevision = ValueNotifier<int>(0);
  bool _filterSheetOpen = false;
  bool _filterBumpScheduled = false;
  int _requestedPage = 1;
  String _searchText = '';
  int _listGeneration = 0;
  ReadResult<BykcCourseCatalogPage>? _lastConsumed;
  late ResourceSlot<ReadResult<BykcCourseCatalogPage>> _slot;
  int _generation = 0;
  bool _writeRefreshing = false;

  BykcCoursesKey _keyFor(int page) =>
      BykcCoursesKey(page: page, size: widget.pageSize, all: true);

  @override
  void initState() {
    super.initState();
    _slot = widget.store.dynamicSlot<ReadResult<BykcCourseCatalogPage>>(
      _keyFor(_requestedPage),
    );
    _slot.addListener(_onSlotChanged);
    widget.onRegisterRefresh?.call(refresh);
    widget.onSyncSlotChanged?.call(_slot);
    _consumeCurrentSlot();
    unawaited(_ensureLoaded());
  }

  @override
  void didUpdateWidget(covariant BykcCatalogView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store) ||
        oldWidget.cacheEpoch != widget.cacheEpoch ||
        oldWidget.pageSize != widget.pageSize) {
      _generation++;
      _paged.reset();
      _listGeneration++;
      _requestedPage = 1;
      _lastConsumed = null;
      _rebindSlot(_keyFor(1));
      unawaited(_reloadFirstPage(userInitiated: false));
    } else if (!oldWidget.visible &&
        widget.visible &&
        _slot.value.stale &&
        !_writeRefreshing) {
      unawaited(_refreshUpToCourse(null));
    }
    if (oldWidget.onRegisterRefresh != widget.onRegisterRefresh) {
      widget.onRegisterRefresh?.call(refresh);
    }
    final before = oldWidget.filters;
    final after = widget.filters;
    if (before != after) {
      if (!setEquals(before.statuses, after.statuses) ||
          !setEquals(before.categories, after.categories) ||
          !setEquals(before.campuses, after.campuses)) {
        _listGeneration++;
      }
      _scheduleFilterRefresh();
    }
  }

  @override
  void dispose() {
    _slot.removeListener(_onSlotChanged);
    widget.onRegisterRefresh?.call(null);
    widget.onSyncSlotChanged?.call(null);
    _scrollController.dispose();
    _filterRevision.dispose();
    super.dispose();
  }

  void _scheduleFilterRefresh() {
    if (!_filterSheetOpen || _filterBumpScheduled) return;
    _filterBumpScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _filterBumpScheduled = false;
      if (mounted && _filterSheetOpen) _filterRevision.value++;
    });
  }

  void _rebindSlot(BykcCoursesKey key) {
    final next = widget.store.dynamicSlot<ReadResult<BykcCourseCatalogPage>>(
      key,
    );
    if (!identical(_slot, next)) {
      _slot.removeListener(_onSlotChanged);
      _slot = next;
      _slot.addListener(_onSlotChanged);
      widget.onSyncSlotChanged?.call(_slot);
    }
  }

  void _onSlotChanged() {
    if (!mounted || _writeRefreshing) return;
    if (_requestedPage == 1) _consumeCurrentSlot();
    _scheduleFilterRefresh();
    setState(() {});
  }

  void _consumeCurrentSlot() {
    final state = _slot.value;
    final result = state.data;
    if (result == null || identical(_lastConsumed, result)) return;
    _lastConsumed = result;
    final data = result.data;
    final pagination =
        result.pagination ??
        PageInfo(
          page: _requestedPage,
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
      return widget.store.refreshDynamicSlot<ReadResult<BykcCourseCatalogPage>>(
        _keyFor(_requestedPage),
        userInitiated: false,
        forceRefresh: false,
      );
    }
    return Future<void>.value();
  }

  Future<void> _reloadFirstPage({required bool userInitiated}) async {
    final generation = ++_generation;
    await widget.store.refreshDynamicSlot<ReadResult<BykcCourseCatalogPage>>(
      _keyFor(1),
      userInitiated: userInitiated,
      forceRefresh: true,
    );
    if (mounted && generation == _generation) {
      _consumeCurrentSlot();
      _scheduleFilterRefresh();
      setState(() {});
    }
  }

  Future<void> refresh() async {
    _requestedPage = 1;
    _lastConsumed = null;
    _paged.reset();
    _listGeneration++;
    _rebindSlot(_keyFor(1));
    if (mounted) setState(() {});
    await _reloadFirstPage(userInitiated: true);
  }

  Future<void> _loadMore() async {
    if (_writeRefreshing) return;
    final nextPage = _paged.beginNextPage();
    if (nextPage == null) return;
    final generation = ++_generation;
    _requestedPage = nextPage;
    _lastConsumed = null;
    _rebindSlot(_keyFor(nextPage));
    if (mounted) setState(() {});
    await widget.store.refreshDynamicSlot<ReadResult<BykcCourseCatalogPage>>(
      _keyFor(nextPage),
      userInitiated: false,
      forceRefresh: true,
    );
    if (!mounted || generation != _generation) return;
    final state = _slot.value;
    if (!state.canExecuteWrites) {
      _paged.fail();
    } else {
      _consumeCurrentSlot();
    }
    _scheduleFilterRefresh();
    setState(() {});
  }

  /// 只重刷到目标课程所在页，避免自动翻页越过大量已结束课程后选退课串行重拉十几页。
  Future<bool> _refreshUpToCourse(int? courseId) async {
    if (!mounted) return false;
    final generation = ++_generation;
    final loadedPage = _paged.lastLoadedPage > 0 ? _paged.lastLoadedPage : 1;
    final index = courseId == null
        ? -1
        : _paged.items.indexWhere((item) => item.course.id == courseId);
    final pageSize = _paged.pageInfo?.size ?? widget.pageSize;
    final targetPage = index < 0 || pageSize <= 0 || loadedPage <= 1
        ? loadedPage
        : ((index ~/ pageSize) + 1).clamp(1, loadedPage);
    _writeRefreshing = true;
    final collected = <ReadResult<BykcCourseCatalogPage>>[];
    try {
      for (var page = 1; page <= targetPage; page++) {
        if (!mounted || generation != _generation) return false;
        final key = _keyFor(page);
        await widget.store
            .refreshDynamicSlot<ReadResult<BykcCourseCatalogPage>>(
              key,
              userInitiated: false,
              forceRefresh: true,
            );
        if (!mounted || generation != _generation) return false;
        final state = widget.store
            .dynamicSlot<ReadResult<BykcCourseCatalogPage>>(key)
            .value;
        final result = state.data;
        if (!state.canExecuteWrites || result == null) {
          return false;
        }
        collected.add(result);
        final pageInfo =
            result.pagination ??
            PageInfo(
              page: page,
              size: result.data.size <= 0 ? widget.pageSize : result.data.size,
              total: result.data.totalElements < 0
                  ? 0
                  : result.data.totalElements,
              totalPages: result.data.totalPages > 0
                  ? result.data.totalPages
                  : null,
            );
        if (!pageInfo.canLoadNext) break;
      }
      if (!mounted || generation != _generation || collected.isEmpty) {
        return false;
      }
      _paged.reset();
      for (var i = 0; i < collected.length; i++) {
        final result = collected[i];
        final page = i + 1;
        final pageInfo =
            result.pagination ??
            PageInfo(
              page: page,
              size: result.data.size <= 0 ? widget.pageSize : result.data.size,
              total: result.data.totalElements < 0
                  ? 0
                  : result.data.totalElements,
              totalPages: result.data.totalPages > 0
                  ? result.data.totalPages
                  : null,
            );
        _paged.acceptPage(
          result.data.content,
          pagination: pageInfo,
          evidence: result.evidence,
          partialError: result.partialError,
        );
      }
      _requestedPage = collected.length;
      _lastConsumed = collected.last;
      _rebindSlot(_keyFor(_requestedPage));
      _scheduleFilterRefresh();
      setState(() {});
      return true;
    } finally {
      _writeRefreshing = false;
      if (mounted) setState(() {});
    }
  }

  void _openFilterSheet() {
    if (_filterSheetOpen) {
      Navigator.maybePop(context);
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    _filterSheetOpen = true;
    unawaited(
      showUiSheet<void>(
        context,
        builder: (sheetContext) => ValueListenableBuilder<int>(
          valueListenable: _filterRevision,
          builder: (_, _, _) {
            final filters = widget.filters;
            final activeCount = uiBykcActiveFilterCount(filters);
            return UiSheetBody(
              title: '筛选',
              closeTooltip: '关闭筛选',
              actions: [
                TextButton(
                  onPressed:
                      widget.onFiltersChanged == null ||
                          filters.statuses.isEmpty
                      ? null
                      : () => widget.onFiltersChanged!(
                          filters.copyWith(statuses: const {}),
                        ),
                  child: const Text('状态不限'),
                ),
                TextButton(
                  onPressed: widget.onFiltersChanged == null || activeCount == 0
                      ? null
                      : () => widget.onFiltersChanged!(
                          const BykcCourseFilters.defaults(),
                        ),
                  child: const Text('恢复默认'),
                ),
              ],
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: BykcFilterControls(
                    filters: filters,
                    items: _paged.items,
                    onChanged: widget.onFiltersChanged,
                  ),
                ),
              ],
            );
          },
        ),
      ).whenComplete(() {
        _filterSheetOpen = false;
      }),
    );
  }

  List<BykcCourseCatalogItem> _filterItems(
    List<BykcCourseCatalogItem> source,
    Set<int> conflictIds,
  ) {
    final query = _searchText.trim().toLowerCase();
    final filters = widget.filters;
    return source
        .where((item) {
          if (conflictIds.contains(item.course.id) ||
              !uiMatchesBykcFilters(
                item,
                filters.statuses,
                filters.categories,
                filters.campuses,
              )) {
            return false;
          }
          if (query.isEmpty) return true;
          return uiBykcCourseSearchValues(
            item,
          ).any((value) => value.toLowerCase().contains(query));
        })
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final state = _slot.value;
    final items = _paged.items;
    final scaffoldState = _requestedPage > 1 && items.isNotEmpty
        ? SlotState<ReadResult<BykcCourseCatalogPage>>(
            data:
                state.data ??
                ReadResult<BykcCourseCatalogPage>(
                  data: BykcCourseCatalogPage(
                    complete: true,
                    content: items,
                    totalElements: _paged.pageInfo?.total ?? items.length,
                    totalPages: _paged.pageInfo?.effectiveTotalPages ?? 1,
                    size: widget.pageSize,
                    number: _paged.lastLoadedPage,
                  ),
                  resolvedRoute: _lastConsumed?.resolvedRoute,
                  evidence: _lastConsumed?.evidence,
                  partialError: _lastConsumed?.partialError,
                ),
            activity: state.activity,
            updatedAt: state.updatedAt,
            stale: state.stale,
          )
        : state;
    final paging = _paged.pagingState;
    final endReached =
        !paging.loading &&
        !state.isBusy &&
        !state.stale &&
        paging.error == null &&
        !paging.hasMore &&
        state.issue == null &&
        state.data?.partialError == null &&
        state.data?.evidence?.complete != false &&
        state.data?.evidence?.origin != DataOrigin.persisted &&
        _paged.pageInfo != null;
    final filterCount = uiBykcActiveFilterCount(widget.filters);
    final hasActiveFilter = filterCount > 0;
    return SlotVisibilityScope(
      slots: [_slot],
      child: ResourcePageScaffold<BykcCourseCatalogPage>(
        hasWriteActions: true,
        state: scaffoldState,
        isEmpty: (_) => false,
        emptyTitle: '暂无博雅课程数据',
        emptyIcon: Icons.school_outlined,
        writeBusy: widget.writeBusy,
        searchHint: '搜索博雅课程',
        searchMemoryKey: 'bykc_catalog',
        onSearchChanged: (value) {
          if (_searchText != value) {
            setState(() {
              _searchText = value;
              _listGeneration++;
            });
          }
        },
        onOpenFilter: _openFilterSheet,
        hasActiveFilter: hasActiveFilter,
        activeFilterCount: hasActiveFilter ? filterCount : null,
        overviewBuilder: widget.filterError == null
            ? null
            : (_, _) => Semantics(
                liveRegion: true,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(widget.filterError!),
                ),
              ),
        onRetry: () => unawaited(refresh()),
        onRefresh: refresh,
        builder: (context, data, scaffoldWritesEnabled) {
          final loaded = items.isNotEmpty ? items : data.content;
          final courses = [for (final item in loaded) item.course];
          return BykcAgendaGuard(
            agenda: widget.agenda,
            courses: courses,
            hideConflicts: widget.filters.hideAgendaConflicts,
            visible: widget.visible,
            onWrite: widget.onWrite == null
                ? null
                : (operation, courseId) => widget.onWrite!(
                    operation,
                    courseId,
                    refreshAfterWrite: () => _refreshUpToCourse(courseId),
                  ),
            builder: (hidden, checkingSelection, guardedWrite) {
              final visibleItems = _filterItems(loaded, hidden);
              final writesEnabled =
                  (scaffoldWritesEnabled || paging.loading) &&
                  widget.pendingCourseId == null &&
                  !widget.writeBusy &&
                  !_writeRefreshing &&
                  !checkingSelection &&
                  state.data?.evidence?.origin != DataOrigin.persisted &&
                  state.data?.evidence?.complete != false &&
                  state.issue == null &&
                  state.data?.partialError == null &&
                  !state.stale;
              return InfiniteScroll(
                onLoadMore: _loadMore,
                loading: paging.loading,
                error: paging.error,
                hasMore: paging.hasMore,
                child: KeyedSubtree(
                  key: ValueKey(_listGeneration),
                  child: visibleItems.isEmpty
                      ? RefreshViewport(
                          child: paging.loading
                              ? const Center(
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      LoadingGlyph(dimension: 20),
                                      SizedBox(width: 8),
                                      Text('正在加载更多课程…'),
                                    ],
                                  ),
                                )
                              : !endReached &&
                                    !hasActiveFilter &&
                                    paging.hasMore
                              ? UiStatePanel(
                                  icon: Icons.search_off,
                                  title: '已加载内容中没有匹配项',
                                  action: '加载更多',
                                  onAction: () => unawaited(_loadMore()),
                                )
                              : hasActiveFilter
                              ? UiStatePanel(
                                  icon: Icons.search_off,
                                  title: !endReached
                                      ? '已加载内容中没有匹配项'
                                      : '没有匹配的课程',
                                  action: widget.onFiltersChanged == null
                                      ? null
                                      : '恢复默认筛选',
                                  onAction: widget.onFiltersChanged == null
                                      ? null
                                      : () => widget.onFiltersChanged!(
                                          const BykcCourseFilters.defaults(),
                                        ),
                                )
                              : !endReached
                              ? const UiStatePanel(
                                  icon: Icons.search_off,
                                  title: '已加载内容中没有匹配项',
                                )
                              : UiStatePanel(
                                  icon: loaded.isEmpty
                                      ? Icons.school_outlined
                                      : Icons.search_off,
                                  title: loaded.isEmpty
                                      ? '暂无博雅课程数据'
                                      : '没有匹配的课程',
                                ),
                        )
                      : ListView.separated(
                          controller: _scrollController,
                          padding: UbaaTheme.pageInsets(context, top: 8),
                          itemCount:
                              visibleItems.length +
                              (paging.loading
                                  ? 1
                                  : endReached
                                  ? 1
                                  : 0),
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: 12),
                          itemBuilder: (context, index) {
                            if (index == visibleItems.length) {
                              return paging.loading
                                  ? const Padding(
                                      padding: EdgeInsets.symmetric(
                                        vertical: 16,
                                      ),
                                      child: Center(
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            LoadingGlyph(dimension: 18),
                                            SizedBox(width: 8),
                                            Text('正在加载更多课程…'),
                                          ],
                                        ),
                                      ),
                                    )
                                  : const _BykcListEnd();
                            }
                            final item = visibleItems[index];
                            final pending = widget.pendingCourseId != null;
                            return BykcCourseCard(
                              item: item,
                              action: bykcCourseListAction(
                                item.course,
                                writesEnabled: writesEnabled,
                                pendingCourseId: widget.pendingCourseId,
                                onWrite: guardedWrite,
                              ),
                              onTap:
                                  pending ||
                                      item.course.id <= 0 ||
                                      widget.onOpenCourseDetail == null
                                  ? null
                                  : () => widget.onOpenCourseDetail!(item),
                            );
                          },
                        ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _BykcListEnd extends StatelessWidget {
  const _BykcListEnd();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 24),
    child: Row(
      children: [
        const Expanded(child: Divider()),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            '没有更多课程',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const Expanded(child: Divider()),
      ],
    ),
  );
}
