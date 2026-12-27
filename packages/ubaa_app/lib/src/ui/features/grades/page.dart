import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/filters/filter_section.dart';
import '../../common/resource_page_scaffold.dart';
import '../../common/slot_visibility_scope.dart';
import '../../shared/dialogs/sheet.dart' show UiSheetBody, showUiSheet;
import 'flow.dart';

/// 成绩查询类型化页面：直接订阅 `CoreSlotId.grades` 或 `GradesTermKey`，组合 `ResourcePageScaffold` 与 `GradesFlow`。
class GradesPage extends StatefulWidget {
  const GradesPage({
    super.key,
    required this.store,
    required this.cacheEpoch,
    required this.visible,
    this.initialTermCode,
    this.initialFilter = GradeScoreFilter.all,
    this.loadAllGrades,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final bool visible;
  final String? initialTermCode;
  final GradeScoreFilter initialFilter;
  final GradesAggregateLoader? loadAllGrades;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<GradesPage> createState() => _GradesPageState();
}

class _GradesPageState extends State<GradesPage> {
  final _flowKey = GlobalKey<GradesFlowState>();
  late ResourceSlot<ReadResult<GradeData>> _slot;
  late GradeScoreFilter _scoreFilter = widget.initialFilter;
  String _searchText = '';

  GradesTermKey? get _termKey {
    final term = widget.initialTermCode?.trim();
    return term != null && term.isNotEmpty ? GradesTermKey(term) : null;
  }

  ResourceSlot<ReadResult<GradeData>> _resolveSlot() {
    if (_termKey case final key?) {
      return widget.store.dynamicSlot<ReadResult<GradeData>>(key);
    }
    return widget.store.grades;
  }

  @override
  void initState() {
    super.initState();
    _slot = _resolveSlot();
    widget.onRegisterRefresh?.call(refresh);
    widget.onSyncSlotChanged?.call(_slot);
    unawaited(_ensureLoaded());
  }

  @override
  void didUpdateWidget(covariant GradesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextSlot = _resolveSlot();
    if (!identical(_slot, nextSlot)) {
      _slot = nextSlot;
      widget.onSyncSlotChanged?.call(_slot);
      unawaited(_ensureLoaded());
    }
    if (oldWidget.cacheEpoch != widget.cacheEpoch) {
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
    if (_termKey case final key?) {
      if (!_slot.value.hasData) {
        await widget.store.hydrateDynamicIfEmpty<ReadResult<GradeData>>(key);
      }
      if (!mounted) return;
      await widget.store.refreshDynamicSlot<ReadResult<GradeData>>(
        key,
        userInitiated: false,
        forceRefresh: false,
      );
      return;
    }
    await widget.store.refreshCoreSlot(
      CoreSlotId.grades,
      userInitiated: false,
      forceRefresh: false,
    );
  }

  Future<void> refresh() async {
    final futures = <Future<void>>[
      if (_termKey case final key?)
        widget.store.refreshDynamicSlot<ReadResult<GradeData>>(
          key,
          userInitiated: true,
          forceRefresh: true,
        )
      else
        widget.store.refreshCoreSlot(
          CoreSlotId.grades,
          userInitiated: true,
          forceRefresh: true,
        ),
      if (_flowKey.currentState case final flow?) flow.reload(force: true),
    ];
    await Future.wait<void>(futures);
  }

  Future<void> _openFilterSheet() => showUiSheet<void>(
    context,
    builder: (context) => StatefulBuilder(
      builder: (context, setSheetState) => UiSheetBody(
        title: '筛选',
        closeTooltip: '关闭筛选',
        actions: [
          TextButton(
            onPressed: _scoreFilter == GradeScoreFilter.all
                ? null
                : () {
                    setState(() => _scoreFilter = GradeScoreFilter.all);
                    setSheetState(() {});
                  },
            child: const Text('恢复默认'),
          ),
        ],
        children: [
          UiFilterSection(
            title: '状态',
            chips: [
              for (final (value, label) in const [
                (GradeScoreFilter.all, '全部'),
                (GradeScoreFilter.scored, '已出成绩'),
                (GradeScoreFilter.missing, '待出成绩'),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: _scoreFilter == value,
                  onSelected: (_) {
                    if (_scoreFilter == value) return;
                    setState(() => _scoreFilter = value);
                    setSheetState(() {});
                  },
                ),
            ],
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return SlotVisibilityScope(
      slots: [_slot],
      child: ValueListenableBuilder<SlotState<ReadResult<GradeData>>>(
        valueListenable: _slot,
        builder: (context, state, _) => GradesFlow(
          key: _flowKey,
          currentData: state.data?.data,
          isLoading: state.isBusy,
          visible: widget.visible,
          cacheEpoch: widget.cacheEpoch,
          filter: _searchText,
          scoreFilter: _scoreFilter,
          onResetFilter: _scoreFilter == GradeScoreFilter.all
              ? null
              : () => setState(() => _scoreFilter = GradeScoreFilter.all),
          initialTermCode: widget.initialTermCode,
          loader: widget.loadAllGrades,
          pageBuilder: (content) => ResourcePageScaffold<GradeData>(
            contentWhenMissing: content,
            state: state,
            isEmpty: (_) => false,
            emptyTitle: '暂无成绩查询数据',
            emptyIcon: Icons.grade_outlined,
            searchHint: '搜索成绩',
            searchMemoryKey: 'grades',
            hasActiveFilter: _scoreFilter != GradeScoreFilter.all,
            activeFilterCount: _scoreFilter == GradeScoreFilter.all ? null : 1,
            onSearchChanged: (value) {
              if (_searchText != value) {
                setState(() => _searchText = value);
              }
            },
            onOpenFilter: _openFilterSheet,
            onRetry: () => unawaited(refresh()),
            onRefresh: refresh,
            builder: (_, _, _) => content!,
          ),
        ),
      ),
    );
  }
}
