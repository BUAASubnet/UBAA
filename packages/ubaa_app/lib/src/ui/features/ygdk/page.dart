import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/paged_list.dart';
import '../../common/resource_page_scaffold.dart';
import '../../common/search_field.dart' show UiSearchField;
import '../../common/section.dart' show UiSectionTitle;
import '../../common/slot_visibility_scope.dart';
import '../../common/state_panel.dart';
import '../../shared/create_button.dart';
import '../../shared/infinite_scroll.dart';
import '../../shared/loading.dart' show LoadingGlyph, LoadingPlaceholder;
import '../../theme.dart' show UbaaTheme;
import '../../write/ygdk/draft.dart' show YgdkFormContext, YgdkFormDraft;
import '../../write/ygdk/form.dart' show uiCollectYgdkForm;
import '../../write_callbacks.dart';
import 'record_card.dart' show YgdkRecordCard, uiYgdkRecordSearchValues;
import 'summary.dart' show YgdkSummary;

typedef YgdkReminderView = ({
  YgdkReminderSettings? settings,
  String? error,
  ValueChanged<bool>? onChanged,
});

/// 阳光打卡类型化页面：直接订阅 `CoreSlotId.ygdk` 与 `YgdkRecordsKey`，组合 `ResourcePageScaffold` 与 `PagedList`。
class YgdkPage extends StatefulWidget {
  const YgdkPage({
    super.key,
    required this.store,
    required this.cacheEpoch,
    required this.reminder,
    this.classifyId,
    this.pageSize = 20,
    this.onSubmit,
    this.onPickPhoto,
    this.onCapturePhoto,
    this.writeBusy = false,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final YgdkReminderView reminder;
  final int? classifyId;
  final int pageSize;
  final YgdkSubmitStarter? onSubmit;
  final YgdkPhotoPicker? onPickPhoto;
  final YgdkPhotoPicker? onCapturePhoto;
  final bool writeBusy;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<YgdkPage> createState() => _YgdkPageState();
}

class _YgdkPageState extends State<YgdkPage> {
  final _draft = YgdkFormDraft();
  final _paged = PagedList<YgdkRecord>(
    keyOf: (record) => record.recordId,
    firstPage: 1,
  );
  late final TextEditingController _searchController;
  late ResourceSlot<ReadResult<YgdkRecordsPage>> _recordsSlot;
  ReadResult<YgdkRecordsPage>? _lastConsumedRecords;
  int? _lastClassifyId;

  YgdkRecordsKey _recordsKey(int page) => YgdkRecordsKey(
    classifyId: widget.classifyId,
    page: page,
    size: widget.pageSize,
  );

  YgdkPhotoPicker? get _pickPhoto =>
      widget.onSubmit == null ? null : widget.onPickPhoto;
  YgdkPhotoPicker? get _capturePhoto =>
      widget.onSubmit == null ? null : widget.onCapturePhoto;

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController();
    _recordsSlot = widget.store.dynamicSlot<ReadResult<YgdkRecordsPage>>(
      _recordsKey(1),
    );
    widget.store.ygdk.addListener(_onOverviewChanged);
    _recordsSlot.addListener(_onRecordsChanged);
    widget.onRegisterRefresh?.call(refresh);
    widget.onSyncSlotChanged?.call(widget.store.ygdk);
    _lastClassifyId = widget.store.ygdk.value.data?.data.classifyId;
    _consumeRecords(initial: true);
    unawaited(_ensureLoaded());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final remembered = PageSearchMemoryScope.readOf(context, 'ygdk');
    if (_searchController.text.isEmpty && remembered.isNotEmpty) {
      _searchController.text = remembered;
    }
  }

  @override
  void didUpdateWidget(covariant YgdkPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store)) {
      oldWidget.store.ygdk.removeListener(_onOverviewChanged);
      widget.store.ygdk.addListener(_onOverviewChanged);
      widget.onSyncSlotChanged?.call(widget.store.ygdk);
    }
    if (!identical(oldWidget.store, widget.store) ||
        oldWidget.cacheEpoch != widget.cacheEpoch ||
        oldWidget.classifyId != widget.classifyId ||
        oldWidget.pageSize != widget.pageSize) {
      if (oldWidget.cacheEpoch != widget.cacheEpoch) _draft.clear();
      _lastClassifyId = widget.store.ygdk.value.data?.data.classifyId;
      unawaited(refresh());
    }
    if (oldWidget.onRegisterRefresh != widget.onRegisterRefresh) {
      widget.onRegisterRefresh?.call(refresh);
    }
  }

  @override
  void dispose() {
    _paged.reset();
    widget.store.ygdk.removeListener(_onOverviewChanged);
    _recordsSlot.removeListener(_onRecordsChanged);
    widget.onRegisterRefresh?.call(null);
    widget.onSyncSlotChanged?.call(null);
    _searchController.dispose();
    _draft.clear();
    _draft.dispose();
    super.dispose();
  }

  void _rebindRecordsSlot(YgdkRecordsKey key) {
    final next = widget.store.dynamicSlot<ReadResult<YgdkRecordsPage>>(key);
    if (!identical(_recordsSlot, next)) {
      _recordsSlot.removeListener(_onRecordsChanged);
      _recordsSlot = next;
      _recordsSlot.addListener(_onRecordsChanged);
    }
  }

  void _onOverviewChanged() {
    if (!mounted) return;
    final nextClassify = widget.store.ygdk.value.data?.data.classifyId;
    if (nextClassify != null &&
        _lastClassifyId != null &&
        nextClassify != _lastClassifyId) {
      _lastClassifyId = nextClassify;
      _paged.reset();
      _lastConsumedRecords = _recordsSlot.value.data;
      _rebindRecordsSlot(_recordsKey(1));
      unawaited(
        widget.store.refreshDynamicSlot<ReadResult<YgdkRecordsPage>>(
          _recordsKey(1),
          forceRefresh: true,
        ),
      );
    } else if (nextClassify != null && _lastClassifyId == null) {
      _lastClassifyId = nextClassify;
    }
    setState(() {});
  }

  void _onRecordsChanged() {
    if (!mounted) return;
    final state = _recordsSlot.value;
    if (state.stale && !state.isBusy && state.issue == null) {
      unawaited(
        widget.store.refreshDynamicSlot<ReadResult<YgdkRecordsPage>>(
          _recordsKey(1),
          forceRefresh: true,
        ),
      );
      return;
    }
    _consumeRecords();
    setState(() {});
  }

  void _consumeRecords({bool initial = false}) {
    final state = _recordsSlot.value;
    if (state.isBusy) {
      _lastConsumedRecords = null;
      return;
    }
    final result = state.data;
    if (result == null || identical(_lastConsumedRecords, result)) return;
    if (!initial && state.issue != null) return;
    _lastConsumedRecords = result;
    _paged.prepareFirstPage();
    _acceptPage(result);
    if (_paged.nextRecoveryRequestPage != null) unawaited(_loadMore());
  }

  void _acceptPage(ReadResult<YgdkRecordsPage> result) {
    final page = result.data.page > 0
        ? result.data.page
        : _paged.lastLoadedPage + 1;
    final size = result.data.size > 0 ? result.data.size : widget.pageSize;
    final pagination =
        result.pagination ??
        PageInfo(
          page: page,
          size: size,
          total: result.data.total,
          hasMore: result.data.hasMore,
        );
    _paged.acceptPage(
      result.data.content,
      pagination: pagination,
      evidence: result.evidence,
      partialError: result.partialError,
    );
  }

  Future<void> _ensureLoaded() async {
    final now = clock.now();
    final tasks = <Future<void>>[];
    final overviewSlot = widget.store.ygdk;
    if (!overviewSlot.value.hasData || overviewSlot.isStale(now)) {
      tasks.add(
        widget.store.refreshCoreSlot(
          CoreSlotId.ygdk,
          userInitiated: false,
          forceRefresh: false,
        ),
      );
    }
    if (!_recordsSlot.value.hasData || _recordsSlot.isStale(now)) {
      tasks.add(
        widget.store.refreshDynamicSlot<ReadResult<YgdkRecordsPage>>(
          _recordsKey(1),
        ),
      );
    }
    if (tasks.isNotEmpty) await Future.wait<void>(tasks);
  }

  Future<void> refresh() async {
    _lastConsumedRecords = null;
    _paged.reset();
    _rebindRecordsSlot(_recordsKey(1));
    if (mounted) setState(() {});
    await Future.wait<void>([
      widget.store.refreshCoreSlot(
        CoreSlotId.ygdk,
        userInitiated: true,
        forceRefresh: true,
      ),
      widget.store.refreshDynamicSlot<ReadResult<YgdkRecordsPage>>(
        _recordsKey(1),
        userInitiated: true,
        forceRefresh: true,
      ),
    ]);
  }

  Future<void> _retryRecords() => _paged.error != null
      ? _loadMore()
      : widget.store.refreshDynamicSlot<ReadResult<YgdkRecordsPage>>(
          _recordsKey(1),
          userInitiated: true,
          forceRefresh: true,
        );

  Future<void> _loadMore() async {
    if (_recordsSlot.value.isBusy || _paged.isLoading) return;
    final loading = _paged.loadNext<YgdkRecordsPage>(
      store: widget.store,
      keyFor: _recordsKey,
      accept: _acceptPage,
    );
    setState(() {});
    await loading;
    if (mounted) setState(() {});
  }

  void _handleSearchChanged(String value) {
    PageSearchMemoryScope.writeOf(context, 'ygdk', value);
    setState(() {});
  }

  Future<void> _add(YgdkOverview overview) async {
    final input = await uiCollectYgdkForm(
      context,
      items: overview.items,
      classifyId: overview.classifyId,
      onPickPhoto: _pickPhoto,
      onCapturePhoto: _capturePhoto,
      formContext: YgdkFormContext(
        draft: _draft,
        route: widget.store.ygdk.value.data?.resolvedRoute,
      ),
    );
    if (!mounted || input == null || widget.writeBusy) return;
    final currentState = widget.store.ygdk.value;
    final currentOverview = currentState.data?.data;
    if (!currentState.canExecuteWrites || currentOverview == null) return;
    final allowed = currentOverview
        .submittableItems(writesEnabled: true)
        .any(
          (entry) =>
              entry.action.classifyId == input.action.classifyId &&
              entry.action.itemId == input.action.itemId &&
              input.action.hasCanonicalTarget,
        );
    if (allowed) {
      await widget.onSubmit?.call(input);
    }
  }

  @override
  Widget build(BuildContext context) {
    final overviewState = widget.store.ygdk.value;
    final recordsState = _recordsSlot.value;
    return SlotVisibilityScope(
      slots: [widget.store.ygdk, _recordsSlot],
      child: ResourcePageScaffold<YgdkOverview>(
        hasWriteActions: widget.onSubmit != null,
        state: overviewState,
        isEmpty: (_) => false,
        emptyTitle: '暂无阳光打卡数据',
        emptyIcon: Icons.directions_run,
        writeBusy: widget.writeBusy,
        onRetry: () => unawaited(refresh()),
        onRefresh: refresh,
        builder: (context, overview, writesEnabled) {
          final records = _paged.items;
          final filter = _searchController.text.trim().toLowerCase();
          final visible = filter.isEmpty
              ? records
              : records
                    .where(
                      (record) => uiYgdkRecordSearchValues(
                        record,
                      ).any((value) => value.toLowerCase().contains(filter)),
                    )
                    .toList(growable: false);
          final recordsLoading = recordsState.isBusy || _paged.isLoading;
          final recordsError =
              recordsState.issue ?? recordsState.data?.partialError;
          final recordsFailed =
              !recordsLoading && (recordsError != null || _paged.error != null);
          final recordsComplete =
              recordsState.data != null &&
              recordsState.issue == null &&
              recordsState.data!.partialError == null &&
              recordsState.data!.evidence?.complete != false;
          final showMore =
              _paged.canLoadNext &&
              recordsState.issue == null &&
              recordsState.data?.partialError == null &&
              recordsState.data?.evidence?.complete != false;
          final statisticsKnown =
              overviewState.data?.evidence?.complete != false ||
              overviewState.data?.evidence?.origin == DataOrigin.mixed;
          final canAdd =
              writesEnabled &&
              !overviewState.isBusy &&
              overview.submittableItems(writesEnabled: true).isNotEmpty;
          final insets = UbaaTheme.pageInsets(context, top: 16, bottom: 96);
          return Stack(
            children: [
              InfiniteScroll(
                onLoadMore: _loadMore,
                loading: recordsLoading,
                error: recordsLoading ? null : _paged.error,
                hasMore: showMore,
                child: CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        insets.left,
                        insets.top,
                        insets.right,
                        0,
                      ),
                      sliver: SliverList.list(
                        children: [
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: YgdkSummary(
                                overview,
                                statisticsKnown: statisticsKnown,
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          if (widget.reminder.onChanged != null)
                            Card(
                              child: SwitchListTile(
                                title: const Text('首页提醒'),
                                subtitle: widget.reminder.error == null
                                    ? null
                                    : Text(widget.reminder.error!),
                                value:
                                    widget.reminder.settings?.enabled ?? false,
                                onChanged: widget.reminder.settings == null
                                    ? null
                                    : widget.reminder.onChanged,
                              ),
                            ),
                          const UiSectionTitle('打卡记录'),
                          UiSearchField(
                            fieldKey: const ValueKey<String>(
                              'resource-search-field',
                            ),
                            controller: _searchController,
                            hintText: '搜索打卡记录',
                            onChanged: _handleSearchChanged,
                            onClear: () {
                              _searchController.clear();
                              _handleSearchChanged('');
                            },
                          ),
                          const SizedBox(height: 12),
                          if (recordsLoading &&
                              visible.isEmpty &&
                              recordsState.data == null)
                            const LoadingPlaceholder(compact: true),
                          if (recordsFailed && _paged.error == null)
                            UiInlineRetry(
                              message: '打卡记录读取失败',
                              error: recordsError,
                              onRetry: _retryRecords,
                            )
                          else if (recordsState.data == null && !recordsLoading)
                            TextButton(
                              onPressed: _retryRecords,
                              child: const Text('加载打卡记录'),
                            ),
                          if (recordsComplete && visible.isEmpty)
                            UiStatePanel(
                              compact: true,
                              icon: filter.isEmpty
                                  ? Icons.inbox_outlined
                                  : Icons.search_off,
                              title: filter.isEmpty ? '暂无打卡记录' : '没有匹配的打卡记录',
                            ),
                        ],
                      ),
                    ),
                    if (visible.isNotEmpty)
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          insets.left,
                          0,
                          insets.right,
                          recordsLoading ? 0 : insets.bottom,
                        ),
                        sliver: SliverList.builder(
                          itemCount: visible.length,
                          itemBuilder: (context, index) => Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: YgdkRecordCard(visible[index]),
                          ),
                        ),
                      ),
                    if (recordsLoading && visible.isNotEmpty)
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          insets.left,
                          0,
                          insets.right,
                          insets.bottom,
                        ),
                        sliver: const SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.symmetric(vertical: 12),
                            child: LoadingGlyph(),
                          ),
                        ),
                      )
                    else if (visible.isEmpty)
                      SliverToBoxAdapter(
                        child: SizedBox(height: insets.bottom),
                      ),
                  ],
                ),
              ),
              if (widget.onSubmit != null)
                ubaaPositionedCreateButton(
                  tooltip: '新增打卡',
                  onPressed: canAdd ? () => _add(overview) : null,
                ),
            ],
          );
        },
      ),
    );
  }
}
