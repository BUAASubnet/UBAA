import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/resource_page_scaffold.dart';
import '../../common/slot_visibility_scope.dart';
import '../../common/state_panel.dart';
import '../../shared/dialogs/sheet.dart' show UiSheetBody, showUiSheet;
import '../../shared/refresh.dart' show RefreshViewport;
import 'assignment_content.dart' show JudgeAssignmentList, SpocAssignmentList;
import 'assignment_filters.dart';
import 'coursework_overview.dart';

export 'judge_detail_page.dart' show JudgeDetailPage;
export 'spoc_detail_page.dart' show SpocDetailPage;

/// SPOC 作业列表页：直接订阅 `CoreSlotId.spocAssignments`。
class SpocPage extends StatefulWidget {
  const SpocPage({
    super.key,
    required this.store,
    required this.cacheEpoch,
    this.onOpenDetail,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final ValueChanged<String>? onOpenDetail;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<SpocPage> createState() => _SpocPageState();
}

class _SpocPageState extends State<SpocPage> {
  AssignmentListFilters _filters = const AssignmentListFilters(isSpoc: true);
  String _searchText = '';

  ResourceSlot<ReadResult<SpocAssignments>> get _slot =>
      widget.store.spocAssignments;

  @override
  void initState() {
    super.initState();
    widget.onRegisterRefresh?.call(refresh);
    widget.onSyncSlotChanged?.call(_slot);
    unawaited(_ensureLoaded());
  }

  @override
  void didUpdateWidget(covariant SpocPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store)) {
      widget.onSyncSlotChanged?.call(_slot);
      unawaited(_ensureLoaded());
    } else if (oldWidget.cacheEpoch != widget.cacheEpoch) {
      unawaited(_ensureLoaded());
    }
    if (oldWidget.onRegisterRefresh != widget.onRegisterRefresh) {
      widget.onRegisterRefresh?.call(refresh);
    }
  }

  @override
  void dispose() {
    widget.onRegisterRefresh?.call(null);
    widget.onSyncSlotChanged?.call(null);
    super.dispose();
  }

  Future<void> _ensureLoaded() async {
    if (_slot.value.hasData && !_slot.isStale(clock.now())) return;
    await widget.store.refreshCoreSlot(
      CoreSlotId.spocAssignments,
      userInitiated: false,
      forceRefresh: false,
    );
  }

  Future<void> refresh() => widget.store.refreshCoreSlot(
    CoreSlotId.spocAssignments,
    userInitiated: true,
    forceRefresh: true,
  );

  Future<void> _openFilterSheet() => showUiSheet<void>(
    context,
    builder: (sheetContext) => StatefulBuilder(
      builder: (context, setSheetState) => UiSheetBody(
        title: '筛选',
        closeTooltip: '关闭筛选',
        actions: [
          TextButton(
            onPressed: _filters.activeCount == 0
                ? null
                : () {
                    setState(
                      () =>
                          _filters = const AssignmentListFilters(isSpoc: true),
                    );
                    setSheetState(() {});
                  },
            child: const Text('恢复默认'),
          ),
        ],
        children: [
          AssignmentFilterControls(
            filters: _filters,
            onChanged: (next) {
              setState(() => _filters = next);
              setSheetState(() {});
            },
          ),
        ],
      ),
    ),
  );

  Widget _buildEmptyFiltered() {
    final hasSearch = _searchText.trim().isNotEmpty;
    final hidesItems = _filters.onlyUnfinished || !_filters.showExpired;
    final title = hasSearch ? '没有匹配的 SPOC 作业' : '当前筛选下没有 SPOC 作业';
    final detail = hasSearch
        ? (hidesItems ? '可修改搜索词，或显示全部作业后再查' : '请尝试更换或清除搜索关键词')
        : (hidesItems ? '已提交或已截止的作业默认已隐藏' : null);
    final action = hidesItems
        ? '显示全部作业'
        : _filters.activeCount > 0
        ? '重置筛选'
        : null;
    final onAction = hidesItems
        ? () => setState(
            () => _filters = _filters.copyWith(
              onlyUnfinished: false,
              showExpired: true,
            ),
          )
        : _filters.activeCount > 0
        ? () => setState(
            () => _filters = const AssignmentListFilters(isSpoc: true),
          )
        : null;
    return RefreshViewport(
      child: hasSearch
          ? UiStatePanel.noMatches(
              title: title,
              detail: detail,
              action: action,
              onReset: onAction,
            )
          : UiStatePanel(
              icon: Icons.task_alt_outlined,
              title: title,
              detail: detail,
              action: action,
              onAction: onAction,
            ),
    );
  }

  @override
  Widget build(BuildContext context) => SlotVisibilityScope(
    slots: [_slot],
    child: ValueListenableBuilder<SlotState<ReadResult<SpocAssignments>>>(
      valueListenable: _slot,
      builder: (context, state, _) => ResourcePageScaffold<SpocAssignments>(
        state: state,
        isEmpty: (data) => data.assignments.isEmpty,
        emptyTitle: '暂无 SPOC 作业',
        emptyIcon: Icons.assignment_outlined,
        searchHint: '搜索 SPOC 作业',
        searchMemoryKey: 'spoc',
        hasActiveFilter: _filters.activeCount > 0,
        activeFilterCount: _filters.activeCount,
        onSearchChanged: (value) {
          if (_searchText != value) setState(() => _searchText = value);
        },
        onOpenFilter: _openFilterSheet,
        overviewBuilder: (context, data) => CourseworkOverview(
          termCode: data.termCode,
          termName: data.termName,
        ),
        onRetry: () => unawaited(refresh()),
        onRefresh: refresh,
        builder: (context, data, _) {
          final visible = _filters.applySpoc(data.assignments, _searchText);
          if (visible.isEmpty) return _buildEmptyFiltered();
          return SpocAssignmentList(
            assignments: visible,
            onOpenDetail: widget.onOpenDetail,
          );
        },
      ),
    ),
  );
}

/// 希冀作业列表页：默认订阅 `CoreSlotId.judgeSummaries`，点击“加载历史作业”后切换到
/// `JudgeSummariesKey(includeExpired: true)` 且只读取一次历史范围。
class JudgePage extends StatefulWidget {
  const JudgePage({
    super.key,
    required this.store,
    required this.cacheEpoch,
    this.initialIncludeExpired = false,
    this.onOpenDetail,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final bool initialIncludeExpired;
  final void Function(String courseId, String assignmentId)? onOpenDetail;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<JudgePage> createState() => _JudgePageState();
}

class _JudgePageState extends State<JudgePage> {
  static const _historyKey = JudgeSummariesKey(includeExpired: true);

  late bool _includeExpired = widget.initialIncludeExpired;
  late ResourceSlot<ReadResult<List<JudgeAssignmentSummary>>> _slot;
  AssignmentListFilters _filters = const AssignmentListFilters(isSpoc: false);
  String _searchText = '';

  ResourceSlot<ReadResult<List<JudgeAssignmentSummary>>> _resolveSlot() =>
      _includeExpired
      ? widget.store.dynamicSlot<ReadResult<List<JudgeAssignmentSummary>>>(
          _historyKey,
        )
      : widget.store.judgeSummaries;

  @override
  void initState() {
    super.initState();
    _slot = _resolveSlot();
    widget.onRegisterRefresh?.call(refresh);
    widget.onSyncSlotChanged?.call(_slot);
    unawaited(_ensureLoaded());
  }

  @override
  void didUpdateWidget(covariant JudgePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store)) {
      _slot = _resolveSlot();
      widget.onSyncSlotChanged?.call(_slot);
      unawaited(_ensureLoaded());
    } else if (oldWidget.cacheEpoch != widget.cacheEpoch) {
      unawaited(_ensureLoaded());
    }
    if (oldWidget.onRegisterRefresh != widget.onRegisterRefresh) {
      widget.onRegisterRefresh?.call(refresh);
    }
  }

  @override
  void dispose() {
    widget.onRegisterRefresh?.call(null);
    widget.onSyncSlotChanged?.call(null);
    super.dispose();
  }

  Future<void> _ensureLoaded() async {
    if (_slot.value.hasData && !_slot.isStale(clock.now())) return;
    if (_includeExpired) {
      if (!_slot.value.hasData) {
        await widget.store
            .hydrateDynamicIfEmpty<ReadResult<List<JudgeAssignmentSummary>>>(
              _historyKey,
            );
        if (!mounted) return;
      }
      await widget.store
          .refreshDynamicSlot<ReadResult<List<JudgeAssignmentSummary>>>(
            _historyKey,
            userInitiated: false,
            forceRefresh: false,
          );
      return;
    }
    await widget.store.refreshCoreSlot(
      CoreSlotId.judgeSummaries,
      userInitiated: false,
      forceRefresh: false,
    );
  }

  Future<void> refresh() {
    if (_includeExpired) {
      return widget.store
          .refreshDynamicSlot<ReadResult<List<JudgeAssignmentSummary>>>(
            _historyKey,
            userInitiated: true,
            forceRefresh: true,
          );
    }
    return widget.store.refreshCoreSlot(
      CoreSlotId.judgeSummaries,
      userInitiated: true,
      forceRefresh: true,
    );
  }

  void _loadHistory() {
    if (_includeExpired || _slot.value.isBusy) return;
    setState(() {
      _includeExpired = true;
      _filters = _filters.copyWith(showExpired: true);
      _slot = _resolveSlot();
    });
    widget.onSyncSlotChanged?.call(_slot);
    unawaited(_ensureLoaded());
  }

  Future<void> _openFilterSheet() => showUiSheet<void>(
    context,
    builder: (sheetContext) => StatefulBuilder(
      builder: (context, setSheetState) => UiSheetBody(
        title: '筛选',
        closeTooltip: '关闭筛选',
        actions: [
          TextButton(
            onPressed: _filters.activeCount == 0
                ? null
                : () {
                    setState(
                      () =>
                          _filters = const AssignmentListFilters(isSpoc: false),
                    );
                    setSheetState(() {});
                  },
            child: const Text('恢复默认'),
          ),
        ],
        children: [
          AssignmentFilterControls(
            filters: _filters,
            onChanged: (next) {
              setState(() => _filters = next);
              setSheetState(() {});
            },
            onLoadHistory: _includeExpired || _slot.value.isBusy
                ? null
                : () {
                    Navigator.of(sheetContext).pop();
                    _loadHistory();
                  },
          ),
        ],
      ),
    ),
  );

  Widget _buildEmptyFiltered() {
    final hasSearch = _searchText.trim().isNotEmpty;
    final hidesItems = _filters.onlyUnfinished || !_filters.showExpired;
    final title = hasSearch ? '没有匹配的希冀作业' : '当前筛选下没有希冀作业';
    final detail = hasSearch
        ? (hidesItems ? '可修改搜索词，或显示全部作业后再查' : '请尝试更换或清除搜索关键词')
        : (hidesItems
              ? (_includeExpired
                    ? '已完成或已截止的作业默认已隐藏'
                    : '已完成或已截止的作业默认已隐藏，也可在筛选中加载历史作业')
              : null);
    final action = hidesItems
        ? '显示全部作业'
        : _filters.activeCount > 0
        ? '重置筛选'
        : null;
    final onAction = hidesItems
        ? () => setState(
            () => _filters = _filters.copyWith(
              onlyUnfinished: false,
              showExpired: true,
            ),
          )
        : _filters.activeCount > 0
        ? () => setState(
            () => _filters = const AssignmentListFilters(isSpoc: false),
          )
        : null;
    return RefreshViewport(
      child: hasSearch
          ? UiStatePanel.noMatches(
              title: title,
              detail: detail,
              action: action,
              onReset: onAction,
            )
          : UiStatePanel(
              icon: Icons.task_alt_outlined,
              title: title,
              detail: detail,
              action: action,
              onAction: onAction,
            ),
    );
  }

  @override
  Widget build(BuildContext context) => SlotVisibilityScope(
    slots: [_slot],
    child:
        ValueListenableBuilder<
          SlotState<ReadResult<List<JudgeAssignmentSummary>>>
        >(
          valueListenable: _slot,
          builder: (context, state, _) =>
              ResourcePageScaffold<List<JudgeAssignmentSummary>>(
                state: state,
                isEmpty: (items) => items.isEmpty,
                emptyTitle: '暂无希冀作业',
                emptyIcon: Icons.code_outlined,
                emptyState: _includeExpired
                    ? null
                    : RefreshViewport(
                        child: UiStatePanel(
                          icon: Icons.code_outlined,
                          title: '暂无希冀作业',
                          action: '加载历史作业',
                          onAction: _loadHistory,
                        ),
                      ),
                searchHint: '搜索希冀作业',
                searchMemoryKey: 'judge',
                hasActiveFilter: _filters.activeCount > 0,
                activeFilterCount: _filters.activeCount,
                onSearchChanged: (value) {
                  if (_searchText != value) setState(() => _searchText = value);
                },
                onOpenFilter: _openFilterSheet,
                onRetry: () => unawaited(refresh()),
                onRefresh: refresh,
                builder: (context, items, _) {
                  final visible = _filters.applyJudge(items, _searchText);
                  if (visible.isEmpty) return _buildEmptyFiltered();
                  return JudgeAssignmentList(
                    assignments: visible,
                    onOpenDetail: widget.onOpenDetail,
                  );
                },
              ),
        ),
  );
}
