import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/error_card.dart' show FriendlyErrorCard;
import '../../common/filters/filter_section.dart';
import '../../common/resource_page_scaffold.dart';
import '../../common/slot_visibility_scope.dart';
import '../../common/state_panel.dart';
import '../../common/tag.dart';
import '../../shared/dialogs/sheet.dart' show UiSheetBody, showUiSheet;
import '../../shared/feedback.dart';
import '../../shared/loading.dart' show LoadingGlyph;
import '../../shared/refresh.dart' show RefreshViewport;
import 'timeline.dart' show ExamTimeline;

enum ExamFilter { all, arranged, notArranged }

/// 考试查询类型化页面：直接订阅 `CoreSlotId.exams` 或 `ExamArrangementKey`，组合 `ResourcePageScaffold` 与 `ExamTimeline`。
class ExamPage extends StatefulWidget {
  const ExamPage({
    super.key,
    required this.store,
    required this.cacheEpoch,
    this.initialTerm,
    this.initialFilter = ExamFilter.all,
    this.onFilterChanged,
    this.loadTerms,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final String? initialTerm;
  final ExamFilter initialFilter;
  final ValueChanged<ExamFilter>? onFilterChanged;
  final Future<ReadResult<List<Term>>> Function(bool forceRefresh)? loadTerms;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<ExamPage> createState() => _ExamPageState();
}

class _ExamPageState extends State<ExamPage> {
  late ResourceSlot<ReadResult<ExamArrangement>> _slot;
  late String? _selectedTerm = widget.initialTerm?.trim().isNotEmpty == true
      ? widget.initialTerm!.trim()
      : null;
  late ExamFilter _filter = widget.initialFilter;
  String _searchText = '';

  ExamArrangementKey? get _termKey =>
      _selectedTerm != null ? ExamArrangementKey(_selectedTerm!) : null;

  ResourceSlot<ReadResult<ExamArrangement>> _resolveSlot() {
    if (_termKey case final key?) {
      return widget.store.dynamicSlot<ReadResult<ExamArrangement>>(key);
    }
    return widget.store.exams;
  }

  @override
  void initState() {
    super.initState();
    _slot = _resolveSlot();
    widget.onRegisterRefresh?.call(refresh);
    widget.onSyncSlotChanged?.call(_slot);
    _scheduleLoad();
  }

  @override
  void didUpdateWidget(covariant ExamPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store)) {
      _slot = _resolveSlot();
      widget.onSyncSlotChanged?.call(_slot);
      _scheduleLoad();
    } else if (oldWidget.cacheEpoch != widget.cacheEpoch) {
      _scheduleLoad();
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

  void _scheduleLoad() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_ensureLoaded());
    });
  }

  void _selectTerm(String? term) {
    final normalized = term?.trim().isNotEmpty == true ? term!.trim() : null;
    if (normalized == _selectedTerm) return;
    setState(() {
      _selectedTerm = normalized;
      _slot = _resolveSlot();
    });
    widget.onSyncSlotChanged?.call(_slot);
    unawaited(_ensureLoaded());
  }

  Future<void> _ensureLoaded() async {
    if (_slot.value.hasData && !_slot.isStale(clock.now())) return;
    if (_termKey case final key?) {
      if (!_slot.value.hasData) {
        await widget.store.hydrateDynamicIfEmpty<ReadResult<ExamArrangement>>(
          key,
        );
      }
      if (!mounted) return;
      await widget.store.refreshDynamicSlot<ReadResult<ExamArrangement>>(
        key,
        userInitiated: false,
        forceRefresh: false,
      );
      return;
    }
    await widget.store.refreshCoreSlot(
      CoreSlotId.exams,
      userInitiated: false,
      forceRefresh: false,
    );
  }

  Future<void> refresh() {
    if (_termKey case final key?) {
      return widget.store.refreshDynamicSlot<ReadResult<ExamArrangement>>(
        key,
        userInitiated: true,
        forceRefresh: true,
      );
    }
    return widget.store.refreshCoreSlot(
      CoreSlotId.exams,
      userInitiated: true,
      forceRefresh: true,
    );
  }

  Future<bool> _chooseTerm(BuildContext sheetContext) async {
    final loader = widget.loadTerms;
    if (loader == null) return false;
    final epoch = widget.cacheEpoch;
    final selected = await showUiSheet<String>(
      sheetContext,
      builder: (_) =>
          _ExamTermSheet(loader: loader, selected: _selectedTerm ?? ''),
    );
    if (selected == null || !mounted) return false;
    if (widget.cacheEpoch != epoch) {
      UbaaFeedback.show(
        context,
        '网络已切换，请重新选择学期',
        kind: UbaaFeedbackKind.warning,
      );
      return false;
    }
    _selectTerm(selected);
    return true;
  }

  Future<void> _openFilterSheet() => showUiSheet<void>(
    context,
    builder: (context) => StatefulBuilder(
      builder: (context, setSheetState) {
        final hasActive = _filter != ExamFilter.all || _selectedTerm != null;
        return UiSheetBody(
          title: '筛选',
          closeTooltip: '关闭筛选',
          children: [
            UiFilterSection(
              title: '状态',
              chips: [
                for (final (value, label) in const [
                  (ExamFilter.all, '全部'),
                  (ExamFilter.arranged, '已安排'),
                  (ExamFilter.notArranged, '未安排'),
                ])
                  ChoiceChip(
                    label: Text(label),
                    selected: _filter == value,
                    onSelected: (_) {
                      if (_filter == value) return;
                      setState(() => _filter = value);
                      widget.onFilterChanged?.call(value);
                      setSheetState(() {});
                    },
                  ),
              ],
            ),
            if (widget.loadTerms != null)
              UiFilterSection(
                title: '学期',
                chips: [
                  ActionChip(
                    avatar: const Icon(Icons.calendar_month_outlined, size: 18),
                    label: Text(_selectedTerm ?? '当前学期'),
                    onPressed: () async {
                      final picked = await _chooseTerm(context);
                      if (picked && context.mounted) {
                        Navigator.of(context).pop();
                      } else if (context.mounted) {
                        setSheetState(() {});
                      }
                    },
                  ),
                ],
              ),
            const SizedBox(height: 16),
            TextButton(
              onPressed: !hasActive
                  ? null
                  : () {
                      setState(() => _filter = ExamFilter.all);
                      widget.onFilterChanged?.call(_filter);
                      _selectTerm(null);
                      setSheetState(() {});
                    },
              child: const Text('恢复默认'),
            ),
          ],
        );
      },
    ),
  );

  bool _matchesSearch(Exam exam, String query) =>
      query.isEmpty ||
      exam.searchValues.any((value) => value.toLowerCase().contains(query));

  @override
  Widget build(BuildContext context) {
    final filterCount =
        (_filter == ExamFilter.all ? 0 : 1) + (_selectedTerm == null ? 0 : 1);
    return SlotVisibilityScope(
      slots: [_slot],
      child: ValueListenableBuilder<SlotState<ReadResult<ExamArrangement>>>(
        valueListenable: _slot,
        builder: (context, state, _) => ResourcePageScaffold<ExamArrangement>(
          state: state,
          isEmpty: (arrangement) => arrangement.isEmpty,
          emptyTitle: '暂无考试安排',
          emptyIcon: Icons.event_note_outlined,
          searchHint: '搜索考试',
          searchMemoryKey: 'exam',
          hasActiveFilter: filterCount > 0,
          activeFilterCount: filterCount,
          onSearchChanged: (value) {
            if (_searchText != value) {
              setState(() => _searchText = value);
            }
          },
          onOpenFilter: _openFilterSheet,
          onRetry: () => unawaited(refresh()),
          onRefresh: refresh,
          builder: (context, arrangement, _) {
            final query = _searchText.trim().toLowerCase();
            final arranged = _filter == ExamFilter.notArranged
                ? const <Exam>[]
                : arrangement.arranged
                      .where((exam) => _matchesSearch(exam, query))
                      .toList(growable: false);
            final notArranged = _filter == ExamFilter.arranged
                ? const <Exam>[]
                : arrangement.notArranged
                      .where((exam) => _matchesSearch(exam, query))
                      .toList(growable: false);
            if (arranged.isEmpty && notArranged.isEmpty) {
              return const RefreshViewport(
                child: Center(child: Text('没有匹配的考试')),
              );
            }
            return ExamTimeline(arranged: arranged, notArranged: notArranged);
          },
        ),
      ),
    );
  }
}

class _ExamTermSheet extends StatefulWidget {
  const _ExamTermSheet({required this.loader, required this.selected});

  final Future<ReadResult<List<Term>>> Function(bool forceRefresh) loader;
  final String selected;

  @override
  State<_ExamTermSheet> createState() => _ExamTermSheetState();
}

class _ExamTermSheetState extends State<_ExamTermSheet> {
  bool _loading = true;
  ReadResult<List<Term>>? _result;
  Object? _error;
  int _serial = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load(false));
  }

  Future<void> _load(bool force) async {
    final serial = ++_serial;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await widget.loader(force);
      if (!mounted || serial != _serial) return;
      setState(() {
        _result = data;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted || serial != _serial) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  void _reload() => unawaited(_load(true));

  @override
  Widget build(BuildContext context) => UiSheetBody(
    title: '选择学期',
    headerActions: [
      IconButton(
        tooltip: '重新获取',
        onPressed: _reload,
        icon: const Icon(Icons.refresh),
      ),
    ],
    children: [_buildBody()],
  );

  Widget _buildBody() {
    if (_loading) {
      return const SizedBox(
        height: 64,
        child: Center(child: LoadingGlyph(dimension: 32)),
      );
    }
    if (_error case final UiError error) {
      return FriendlyErrorCard(error: error, onRetry: _reload);
    }
    if (_result?.partialError case final error?) {
      return FriendlyErrorCard(error: error, onRetry: _reload);
    }
    final result = _result;
    if (_error != null || result == null) {
      return UiStatePanel(
        compact: true,
        icon: Icons.cloud_off_outlined,
        title: '学期读取失败',
        detail: '可以重试，或关闭后手动填写学期编码',
        action: '重试',
        onAction: _reload,
      );
    }
    final terms = <String, Term>{};
    for (final term in result.data) {
      final code = term.itemCode.trim();
      if (code.isNotEmpty) terms.putIfAbsent(code, () => term);
    }
    if (terms.isEmpty) {
      return const UiStatePanel(
        compact: true,
        icon: Icons.event_busy_outlined,
        title: '暂无可选学期',
        detail: '可关闭后手动填写学期编码',
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final entry in terms.entries)
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(entry.value.itemName),
                if (entry.value.selected)
                  const UiTag('当前学期', tone: UiTagTone.primary),
              ],
            ),
            selected: entry.key == widget.selected,
            trailing: entry.key == widget.selected
                ? const Icon(Icons.check)
                : null,
            onTap: () => Navigator.of(context).pop(entry.key),
          ),
      ],
    );
  }
}
