import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../controller/error_mapper.dart';
import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/resource_page_scaffold.dart';
import '../../common/slot_visibility_scope.dart';
import '../../common/state_panel.dart';
import 'content.dart' show ScheduleContent;
import 'flow.dart' show ScheduleFlow, ScheduleFlowState;

/// 课表查询类型化页面：直接订阅 `scheduleTerms` / `ScheduleWeeksKey` / `ScheduleWeekKey`，
/// 通过 `ResourcePageScaffold<WeeklySchedule>` + `SlotVisibilityScope` + `ScheduleFlow` 组合展示。
class SchedulePage extends StatefulWidget {
  const SchedulePage({
    super.key,
    required this.store,
    required this.cacheEpoch,
    this.visible = true,
    this.initialTerm,
    this.initialWeek,
    this.initialForceRefresh = false,
    this.loadTerms,
    this.loadWeeks,
    this.imports = const <String, ScheduleImportState>{},
    this.onSave,
    this.onCancelImport,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
    this.onRegisterSelectTerm,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final bool visible;
  final String? initialTerm;
  final int? initialWeek;
  final bool initialForceRefresh;
  final Future<ReadResult<List<Term>>> Function(bool forceRefresh)? loadTerms;
  final Future<ReadResult<List<Week>>> Function(String term, bool forceRefresh)?
  loadWeeks;
  final Map<String, ScheduleImportState> imports;
  final Future<void> Function(String term)? onSave;
  final ValueChanged<String>? onCancelImport;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;
  final ValueChanged<VoidCallback?>? onRegisterSelectTerm;

  @override
  State<SchedulePage> createState() => _SchedulePageState();
}

class _SchedulePageState extends State<SchedulePage> {
  final _flowKey = GlobalKey<ScheduleFlowState>();
  String? _term;
  int? _week;
  List<Term> _terms = const <Term>[];
  List<Week>? _weeks;
  ResourceSlot<ReadResult<WeeklySchedule>>? _weekSlot;
  ReadResult<WeeklySchedule>? _lastSchedule;

  bool _resolving = false;
  bool _selectionNeeded = false;
  UiError? _resolveError;
  int _resolveSerial = 0;
  int _termCheck = 0;
  late bool _pendingInitialForceRefresh = widget.initialForceRefresh;

  bool _consumeInitialForceRefresh() {
    if (!_pendingInitialForceRefresh) return false;
    _pendingInitialForceRefresh = false;
    return true;
  }

  @override
  void initState() {
    super.initState();
    _term = _normalize(widget.initialTerm);
    _week = widget.initialWeek != null && widget.initialWeek! > 0
        ? widget.initialWeek
        : null;
    _terms = widget.store.scheduleTerms.value.data?.data ?? const <Term>[];
    widget.onRegisterRefresh?.call(refresh);
    widget.onRegisterSelectTerm?.call(_selectTerm);
    _scheduleBootstrap();
  }

  @override
  void didUpdateWidget(covariant SchedulePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onRegisterRefresh != widget.onRegisterRefresh) {
      widget.onRegisterRefresh?.call(refresh);
    }
    if (oldWidget.onRegisterSelectTerm != widget.onRegisterSelectTerm) {
      widget.onRegisterSelectTerm?.call(_selectTerm);
    }
    final storeChanged = !identical(oldWidget.store, widget.store);
    if (storeChanged || oldWidget.cacheEpoch != widget.cacheEpoch) {
      _resolveSerial++;
      _termCheck++;
      _lastSchedule = null;
      _weeks = null;
      _terms = widget.store.scheduleTerms.value.data?.data ?? const <Term>[];
      if (storeChanged) {
        _term = _normalize(widget.initialTerm);
        _week = widget.initialWeek != null && widget.initialWeek! > 0
            ? widget.initialWeek
            : null;
      }
      _weekSlot = null;
      widget.onSyncSlotChanged?.call(null);
      if (!storeChanged && _term != null && _week != null) {
        // 清缓存保留查询位置，等用户刷新再读取正文和周次索引。
        _resolving = false;
        _resolveError = null;
      } else {
        _scheduleBootstrap();
      }
    }
  }

  @override
  void dispose() {
    widget.onRegisterRefresh?.call(null);
    widget.onRegisterSelectTerm?.call(null);
    widget.onSyncSlotChanged?.call(null);
    super.dispose();
  }

  String? _normalize(String? value) {
    final trimmed = value?.trim();
    return trimmed != null && trimmed.isNotEmpty ? trimmed : null;
  }

  void _selectTerm() {
    unawaited(_flowKey.currentState?.selectTerm());
  }

  /// 唯一且可查询的学校当前学期；缺失或歧义时为 null。
  String? _uniqueSelectedTerm(List<Term> terms) {
    final selected = terms
        .where((t) => t.selected && t.itemCode.trim().isNotEmpty)
        .toList(growable: false);
    if (selected.length != 1) return null;
    final code = selected.single.itemCode.trim();
    return terms.where((t) => t.itemCode.trim() == code).length == 1
        ? code
        : null;
  }

  Week? _uniqueCurrentWeek(List<Week> weeks, String term) {
    final valid = weeks
        .where((w) => w.term == term && w.serialNumber > 0)
        .toList(growable: false);
    final current = valid.where((w) => w.curWeek).toList(growable: false);
    if (current.length != 1) return null;
    final number = current.single.serialNumber;
    return valid.where((w) => w.serialNumber == number).length == 1
        ? current.single
        : null;
  }

  Future<ReadResult<List<Term>>> _loadTerms(bool forceRefresh) async {
    final store = widget.store;
    final epoch = widget.cacheEpoch;
    final ReadResult<List<Term>> result;
    if (widget.loadTerms case final loader?) {
      result = await loader(forceRefresh);
    } else {
      await store.refreshCoreSlot(
        CoreSlotId.scheduleTerms,
        userInitiated: forceRefresh,
        forceRefresh: forceRefresh,
      );
      final slot = store.scheduleTerms.value;
      if (slot.issue != null) throw slot.issue!;
      result = slot.data ?? const ReadResult<List<Term>>(data: <Term>[]);
    }
    if (mounted &&
        identical(store, widget.store) &&
        epoch == widget.cacheEpoch &&
        result.partialError == null) {
      setState(() => _terms = result.data);
    }
    return result;
  }

  Future<ReadResult<List<Week>>> _loadWeeks(
    String term,
    bool forceRefresh,
  ) async {
    if (widget.loadWeeks case final loader?) {
      return loader(term, forceRefresh);
    }
    final key = ScheduleWeeksKey(term);
    if (!forceRefresh) {
      final shared = widget.store.scheduleWeeks.value.data;
      if (shared != null &&
          shared.partialError == null &&
          shared.data.isNotEmpty &&
          shared.data.every((w) => w.term == term) &&
          !widget.store.scheduleWeeks.isStale(clock.now())) {
        return shared;
      }
      await widget.store.hydrateDynamicIfEmpty<ReadResult<List<Week>>>(key);
    }
    await widget.store.refreshDynamicSlot<ReadResult<List<Week>>>(
      key,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final slot = widget.store.dynamicSlot<ReadResult<List<Week>>>(key).value;
    if (slot.issue != null) throw slot.issue!;
    return slot.data ?? const ReadResult<List<Week>>(data: <Week>[]);
  }

  bool _isSharedCurrentWeek(String term, int week) {
    final selectedTerm = _uniqueSelectedTerm(
      widget.store.scheduleTerms.value.data?.data ?? _terms,
    );
    if (selectedTerm != term) return false;
    final weeks =
        _weeks ??
        widget.store
            .dynamicSlot<ReadResult<List<Week>>>(ScheduleWeeksKey(term))
            .value
            .data
            ?.data ??
        widget.store.scheduleWeeks.value.data?.data;
    if (weeks == null) return false;
    final current = _uniqueCurrentWeek(weeks, term);
    return current != null && current.serialNumber == week;
  }

  ResourceSlot<ReadResult<WeeklySchedule>> _resolveWeekSlot(
    String term,
    int week,
  ) {
    final shared = widget.store.scheduleWeek;
    if (_isSharedCurrentWeek(term, week)) {
      if (shared.value.hasData || shared.value.isBusy) return shared;
      final saved = widget.store.dynamicSlot<ReadResult<WeeklySchedule>>(
        ScheduleWeekKey(term: term, week: week),
      );
      if (saved.value.hasData || saved.value.isBusy) return saved;
      return shared;
    }
    return widget.store.dynamicSlot<ReadResult<WeeklySchedule>>(
      ScheduleWeekKey(term: term, week: week),
    );
  }

  void _scheduleBootstrap() {
    _resolving = true;
    final serial = ++_resolveSerial;
    // 初始化可能同步更新首页共享槽位，等当前构建结束再发起读取。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && serial == _resolveSerial) unawaited(_bootstrap());
    });
  }

  Future<void> _bootstrap() async {
    final serial = ++_resolveSerial;
    // 只有普通入口恢复手动选择，日程和小组件指定的学期、周次优先。
    if (_term == null && _week == null) {
      final saved = PageStorage.maybeOf(
        context,
      )?.readState(context, identifier: FeatureId.schedule);
      if (saved is OpenScheduleTarget) {
        _term = saved.term;
        _week = saved.week;
      }
    }
    if (_term != null && _week != null) {
      setState(() => _resolving = false);
      final term = _term!;
      final week = _week!;
      _bindWeekSlot(term, week);
      unawaited(
        _ensureWeekLoaded(
          term,
          week,
          forceRefresh: _consumeInitialForceRefresh(),
        ),
      );
      unawaited(_loadWeeksMetadata(term, serial));
      unawaited(_hydrateTermTitles());
      return;
    }
    if (_term != null) {
      await _resolveWeekForTerm(_term!, serial);
      return;
    }
    await _resolveTermAndWeek(serial);
  }

  Future<void> _hydrateTermTitles() async {
    if (_terms.isNotEmpty) return;
    final slot = widget.store.scheduleTerms;
    if (slot.value.hasData) {
      if (mounted) setState(() => _terms = slot.value.data!.data);
      return;
    }
    try {
      await _loadTerms(false);
    } on Object {
      // 标题加载失败不影响已定位的周课表。
    }
  }

  Future<void> _loadWeeksMetadata(String term, int serial) async {
    try {
      final result = await _loadWeeks(term, false);
      if (!mounted || serial != _resolveSerial || _term != term) return;
      if (result.partialError == null) {
        setState(() => _weeks = result.data);
      }
    } on Object {
      // 周次元数据加载失败不阻断已打开的周课表。
    }
  }

  Future<void> _resolveTermAndWeek(int serial) async {
    setState(() {
      _resolving = true;
      _selectionNeeded = false;
      _resolveError = null;
    });
    final store = widget.store;
    final termsSlot = store.scheduleTerms;
    if (!termsSlot.value.hasData && store.activeBridgeClient != null) {
      await store.reloadLocalCoreSlot(
        store.activeBridgeClient!,
        CoreSlotId.scheduleTerms,
        store.sessionGeneration,
      );
      if (!mounted || serial != _resolveSerial) return;
    }
    final cachedTerms = termsSlot.value.data;
    final hasCompleteCachedTerms =
        cachedTerms != null &&
        cachedTerms.partialError == null &&
        cachedTerms.evidence?.complete != false;
    if (hasCompleteCachedTerms) {
      _terms = cachedTerms.data;
      final cachedTerm = _uniqueSelectedTerm(cachedTerms.data);
      if (cachedTerm != null) {
        if (termsSlot.value.stale ||
            termsSlot.isStale(clock.now()) ||
            termsSlot.value.isBusy) {
          unawaited(_verifyOnlineTerm(cachedTerm, ++_termCheck));
        }
        await _resolveWeekForTerm(cachedTerm, serial);
        return;
      }
      if (!termsSlot.value.stale && !termsSlot.isStale(clock.now())) {
        setState(() {
          _resolving = false;
          _selectionNeeded = true;
        });
        return;
      }
    }
    try {
      final result = await _loadTerms(false);
      if (!mounted || serial != _resolveSerial) return;
      if (result.partialError != null) {
        setState(() {
          _resolving = false;
          _resolveError = result.partialError;
        });
        return;
      }
      _terms = result.data;
      if (result.evidence?.complete == false) {
        setState(() {
          _resolving = false;
          _selectionNeeded = true;
        });
        return;
      }
      final term = _uniqueSelectedTerm(result.data);
      if (term == null) {
        setState(() {
          _resolving = false;
          _selectionNeeded = true;
        });
        return;
      }
      await _resolveWeekForTerm(term, serial);
    } on Object catch (error) {
      if (!mounted || serial != _resolveSerial) return;
      setState(() {
        _resolving = false;
        _resolveError = error is UiError
            ? error
            : UbaaErrorMapper.fromObject(error);
      });
    }
  }

  Future<void> _verifyOnlineTerm(String cachedTerm, int check) async {
    final ReadResult<List<Term>> result;
    try {
      result = await _loadTerms(false);
    } on Object {
      return; // 核对失败保留缓存课表，学期面板仍可手动重试。
    }
    if (!mounted ||
        check != _termCheck ||
        result.partialError != null ||
        result.evidence?.complete == false) {
      return;
    }
    setState(() => _terms = result.data);
    final online = _uniqueSelectedTerm(result.data);
    if (online == null ||
        online == cachedTerm ||
        !widget.visible ||
        _term != cachedTerm) {
      return;
    }
    final serial = ++_resolveSerial;
    await _resolveWeekForTerm(online, serial);
  }

  Future<void> _resolveWeekForTerm(String term, int serial) async {
    setState(() {
      _term = term;
      _week = null;
      _weeks = null;
      _resolving = true;
      _selectionNeeded = false;
      _resolveError = null;
    });
    final store = widget.store;
    // 先尝试读取本地已缓存教学周，实现离线/弱网零等待进入已保存周课表。
    final sharedWeeks = store.scheduleWeeks.value.data;
    ReadResult<List<Week>>? cachedWeeks;
    if (sharedWeeks != null &&
        sharedWeeks.partialError == null &&
        sharedWeeks.data.isNotEmpty &&
        sharedWeeks.data.every((w) => w.term == term)) {
      cachedWeeks = sharedWeeks;
    } else {
      final key = ScheduleWeeksKey(term);
      await store.hydrateDynamicIfEmpty<ReadResult<List<Week>>>(key);
      if (!mounted || serial != _resolveSerial) return;
      final dynamicWeeks = store
          .dynamicSlot<ReadResult<List<Week>>>(key)
          .value
          .data;
      if (dynamicWeeks != null && dynamicWeeks.partialError == null) {
        cachedWeeks = dynamicWeeks;
      }
    }
    if (cachedWeeks != null && cachedWeeks.evidence?.complete != false) {
      final current = _uniqueCurrentWeek(cachedWeeks.data, term);
      if (current != null) {
        setState(() {
          _weeks = cachedWeeks!.data;
          _week = current.serialNumber;
          _resolving = false;
          _selectionNeeded = false;
        });
        _bindWeekSlot(term, current.serialNumber);
        unawaited(
          _ensureWeekLoaded(
            term,
            current.serialNumber,
            forceRefresh: _consumeInitialForceRefresh(),
          ),
        );
        return;
      }
    }
    try {
      final result = await _loadWeeks(term, false);
      if (!mounted || serial != _resolveSerial) return;
      if (result.partialError != null) {
        setState(() {
          _resolving = false;
          _resolveError = result.partialError;
        });
        return;
      }
      final current = result.evidence?.complete == false
          ? null
          : _uniqueCurrentWeek(result.data, term);
      if (current == null) {
        setState(() {
          _weeks = result.data;
          _resolving = false;
          _selectionNeeded = true;
        });
        return;
      }
      setState(() {
        _weeks = result.data;
        _week = current.serialNumber;
        _resolving = false;
        _selectionNeeded = false;
      });
      _bindWeekSlot(term, current.serialNumber);
      unawaited(
        _ensureWeekLoaded(
          term,
          current.serialNumber,
          forceRefresh: _consumeInitialForceRefresh(),
        ),
      );
    } on Object catch (error) {
      if (!mounted || serial != _resolveSerial) return;
      setState(() {
        _resolving = false;
        _resolveError = error is UiError
            ? error
            : UbaaErrorMapper.fromObject(error);
      });
    }
  }

  void _bindWeekSlot(String term, int week) {
    final slot = _resolveWeekSlot(term, week);
    if (!identical(_weekSlot, slot)) {
      setState(() => _weekSlot = slot);
    }
    widget.onSyncSlotChanged?.call(slot);
  }

  Future<void> _ensureWeekLoaded(
    String term,
    int week, {
    required bool forceRefresh,
  }) async {
    final slot = _weekSlot!;
    final isShared = identical(slot, widget.store.scheduleWeek);
    if (!forceRefresh && slot.value.hasData && !slot.isStale(clock.now())) {
      return;
    }
    if (isShared) {
      await widget.store.refreshCoreSlot(
        CoreSlotId.scheduleWeek,
        userInitiated: forceRefresh,
        forceRefresh: forceRefresh,
        supersedeInFlight: forceRefresh,
      );
      return;
    }
    final key = ScheduleWeekKey(term: term, week: week);
    if (!forceRefresh && !slot.value.hasData) {
      await widget.store.hydrateDynamicIfEmpty<ReadResult<WeeklySchedule>>(key);
      if (!mounted) return;
      if (slot.value.hasData && !slot.isStale(clock.now())) return;
    }
    await widget.store.refreshDynamicSlot<ReadResult<WeeklySchedule>>(
      key,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
      supersedeInFlight: forceRefresh,
    );
  }

  void _rememberSelection(String term, [int? week]) {
    PageStorage.maybeOf(context)?.writeState(
      context,
      OpenScheduleTarget(term: term, week: week),
      identifier: FeatureId.schedule,
    );
  }

  Future<void> _onUserSelectTerm(String term) async {
    _rememberSelection(term);
    _termCheck++;
    _lastSchedule = null;
    final serial = ++_resolveSerial;
    await _resolveWeekForTerm(term, serial);
  }

  Future<void> _onUserSelectWeek(String term, int week) async {
    _rememberSelection(term, week);
    _termCheck++;
    final previous = _weekSlot?.value.data;
    if (previous != null) _lastSchedule = previous;
    setState(() {
      _term = term;
      _week = week;
      _resolving = false;
      _selectionNeeded = false;
      _resolveError = null;
    });
    _bindWeekSlot(term, week);
    await _ensureWeekLoaded(term, week, forceRefresh: false);
  }

  Future<void> _refreshCurrentWeek() {
    final term = _term;
    final week = _week;
    if (term == null || week == null || _weekSlot == null) {
      return _bootstrap();
    }
    return _ensureWeekLoaded(term, week, forceRefresh: true);
  }

  Future<void> refresh() async {
    final term = _term;
    if (term != null &&
        term.trim().isNotEmpty &&
        widget.onSave != null &&
        widget.imports[term]?.status == ScheduleImportStatus.saved) {
      await widget.onSave!(term);
      return;
    }
    await _refreshCurrentWeek();
  }

  @override
  Widget build(BuildContext context) {
    final weekSlot = _weekSlot;
    final visibilitySlots = <ResourceSlot<dynamic>>[
      widget.store.scheduleTerms,
      widget.store.scheduleWeeks,
      ?weekSlot,
    ];
    Widget buildFlow(SlotState<ReadResult<WeeklySchedule>> state) {
      final currentData = state.data;
      if (currentData != null) {
        _lastSchedule = currentData;
      }
      final effectiveState =
          currentData == null && state.isBusy && _lastSchedule != null
          ? SlotState<ReadResult<WeeklySchedule>>(
              data: _lastSchedule,
              activity: state.activity,
              updatedAt: state.updatedAt,
              stale: state.stale,
              issue: state.issue,
            )
          : state;
      final settled = _term != null && _week != null && currentData != null;
      return ScheduleFlow(
        key: _flowKey,
        visible: widget.visible,
        epoch: widget.cacheEpoch,
        term: _term,
        week: _week,
        terms: _terms,
        weeks: _weeks,
        settled: settled,
        loading: state.isBusy && currentData == null,
        resolving:
            _resolving ||
            (weekSlot != null &&
                effectiveState.data == null &&
                state.issue == null),
        selectionNeeded: _selectionNeeded,
        error: _resolveError,
        loadTerms: _loadTerms,
        loadWeeks: _loadWeeks,
        onSelectTerm: _onUserSelectTerm,
        onSelectWeek: _onUserSelectWeek,
        onRetry: () => unawaited(_bootstrap()),
        imports: widget.imports,
        onSave: widget.onSave,
        onCancelImport: widget.onCancelImport,
        child: weekSlot == null
            ? UiStatePanel(
                icon: Icons.calendar_today,
                title: '课表缓存已清空',
                action: '刷新',
                onAction: () => unawaited(_refreshCurrentWeek()),
              )
            : ResourcePageScaffold<WeeklySchedule>(
                state: effectiveState,
                isEmpty: (_) => false,
                onRetry: () => unawaited(_refreshCurrentWeek()),
                onRefresh: _refreshCurrentWeek,
                builder: (context, schedule, _) =>
                    ScheduleContent.fromSchedule(schedule),
              ),
      );
    }

    return SlotVisibilityScope(
      slots: visibilitySlots,
      child: weekSlot != null
          ? ValueListenableBuilder<SlotState<ReadResult<WeeklySchedule>>>(
              valueListenable: weekSlot,
              builder: (_, state, _) => buildFlow(state),
            )
          : buildFlow(const SlotState<ReadResult<WeeklySchedule>>()),
    );
  }
}
