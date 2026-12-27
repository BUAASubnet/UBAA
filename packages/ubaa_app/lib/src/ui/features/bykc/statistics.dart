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
import '../../theme.dart';
import 'display.dart' show uiBykcStatisticSearchValues;

/// 博雅修读统计视图：直接订阅 `BykcStatisticsKey`。
class BykcStatisticsView extends StatefulWidget {
  const BykcStatisticsView({
    super.key,
    required this.store,
    required this.cacheEpoch,
    this.writeBusy = false,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final bool writeBusy;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<BykcStatisticsView> createState() => _BykcStatisticsViewState();
}

class _BykcStatisticsViewState extends State<BykcStatisticsView> {
  late ResourceSlot<ReadResult<BykcStatistics>> _slot;
  String _searchText = '';

  @override
  void initState() {
    super.initState();
    _slot = widget.store.dynamicSlot<ReadResult<BykcStatistics>>(
      const BykcStatisticsKey(),
    );
    _slot.addListener(_onChanged);
    widget.onRegisterRefresh?.call(refresh);
    widget.onSyncSlotChanged?.call(_slot);
    unawaited(_ensureLoaded());
  }

  @override
  void didUpdateWidget(covariant BykcStatisticsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store) ||
        oldWidget.cacheEpoch != widget.cacheEpoch) {
      final next = widget.store.dynamicSlot<ReadResult<BykcStatistics>>(
        const BykcStatisticsKey(),
      );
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
      return widget.store.refreshDynamicSlot<ReadResult<BykcStatistics>>(
        const BykcStatisticsKey(),
        userInitiated: false,
        forceRefresh: false,
      );
    }
    return Future<void>.value();
  }

  Future<void> refresh() =>
      widget.store.refreshDynamicSlot<ReadResult<BykcStatistics>>(
        const BykcStatisticsKey(),
        userInitiated: true,
        forceRefresh: true,
      );

  @override
  Widget build(BuildContext context) {
    final state = _slot.value;
    final issue = state.issue;
    final allowManualRetry =
        issue?.code == UbaaErrorCode.networkError &&
        issue?.resolvedRoute == ConnectionMode.direct &&
        issue?.diagnostic?.reason == 'campus_network_required';
    return SlotVisibilityScope(
      slots: [_slot],
      child: ResourcePageScaffold<BykcStatistics>(
        state: state,
        isEmpty: (_) => false,
        emptyTitle: '暂无修读统计',
        emptyIcon: Icons.bar_chart_outlined,
        writeBusy: widget.writeBusy,
        allowManualRetry: allowManualRetry,
        searchHint: '搜索分类统计',
        searchMemoryKey: 'bykc_statistics',
        onSearchChanged: (value) {
          if (_searchText != value) setState(() => _searchText = value);
        },
        onRetry: () => unawaited(refresh()),
        onRefresh: refresh,
        builder: (context, data, _) =>
            BykcStatisticsContent(statistics: data, filter: _searchText),
      ),
    );
  }
}

class BykcStatisticsContent extends StatelessWidget {
  const BykcStatisticsContent({
    required this.statistics,
    this.filter = '',
    super.key,
  });

  final BykcStatistics statistics;
  final String filter;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final query = filter.trim().toLowerCase();
    final categories = query.isEmpty
        ? statistics.categories
        : statistics.categories
              .where(
                (category) => uiBykcStatisticSearchValues(
                  category,
                ).any((value) => value.toLowerCase().contains(query)),
              )
              .toList(growable: false);
    // 大类都相同（通常都是“博雅课程”）时不再逐行重复。
    final mixedParents =
        categories.map((c) => c.categoryName).toSet().length > 1;
    final knownCategories = statistics.categories
        .where((c) => c.qualified != null)
        .toList(growable: false);
    return ListView(
      padding: UbaaTheme.pageInsets(context, top: 8),
      children: [
        // 总次数与达标进度压成一行，表格才是主体。
        Card(
          margin: EdgeInsets.zero,
          color: theme.colorScheme.primaryContainer,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  '有效次数',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: theme.colorScheme.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  statistics.totalValidCount?.toString() ?? '未提供',
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                    color: theme.colorScheme.onPrimaryContainer,
                  ),
                ),
                const Spacer(),
                if (knownCategories.isNotEmpty)
                  Text(
                    '达标 ${knownCategories.where((c) => c.qualified!).length}/${knownCategories.length} 类',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onPrimaryContainer,
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              Container(
                color: theme.colorScheme.surfaceContainerHighest,
                padding: const EdgeInsets.all(12),
                child: const Row(
                  children: [
                    Expanded(flex: 3, child: Text('课程小类')),
                    Expanded(
                      flex: 2,
                      child: Text('通过/指标', textAlign: TextAlign.center),
                    ),
                    Expanded(
                      flex: 2,
                      child: Text('达标情况', textAlign: TextAlign.end),
                    ),
                  ],
                ),
              ),
              if (categories.isEmpty)
                const UiStatePanel(
                  compact: true,
                  icon: Icons.search_off,
                  title: '没有匹配的分类统计',
                ),
              for (final category in categories) ...[
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              category.subCategoryName ?? '未提供小类',
                              style: theme.textTheme.bodyMedium,
                            ),
                            if (category.categoryName != null && mixedParents)
                              Text(
                                category.categoryName!,
                                style: theme.textTheme.labelSmall,
                              ),
                          ],
                        ),
                      ),
                      Expanded(
                        flex: 2,
                        child: Text(
                          '${category.passedCount ?? '—'} / ${category.requiredCount ?? '—'}',
                          textAlign: TextAlign.center,
                        ),
                      ),
                      Expanded(
                        flex: 2,
                        child: Text(
                          category.qualified == null
                              ? '未知'
                              : category.qualified!
                              ? '达标'
                              : '未达标',
                          textAlign: TextAlign.end,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: category.qualified == null
                                ? theme.colorScheme.onSurfaceVariant
                                : category.qualified!
                                // 达标用成功色，未达标是待完成提醒而非错误，用提醒色。
                                ? UbaaTheme.success(theme.colorScheme)
                                : UbaaTheme.warning(theme.colorScheme),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
