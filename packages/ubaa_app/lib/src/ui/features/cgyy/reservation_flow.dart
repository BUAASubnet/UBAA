import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/chip_strip.dart';
import '../../common/error_card.dart' show FriendlyErrorCard;
import '../../common/slot_visibility_scope.dart';
import '../../common/state_panel.dart';
import '../../shared/layout/page_transition.dart' show uiIsRouteEnteringOf;
import '../../shared/loading.dart' show LoadingPlaceholder;
import '../../shared/refresh.dart' show PullToRefresh, RefreshViewport;
import '../../shared/when.dart' show uiCampusNow, uiDay, uiWeekdayLabel;
import '../../theme.dart';
import '../../write/cgyy/draft.dart' show CgyyFormContext;
import '../../write/cgyy/form.dart'
    show
        uiCgyyActionKey,
        uiCollectCgyyReservation,
        uiSelectCgyyAction,
        uiSelectHangzhouCgyyAction;
import '../../write/cgyy/hangzhou_form.dart'
    show uiCollectHangzhouCgyyReservation;
import '../../write_callbacks.dart';

part 'table.dart';
part 'choices.dart';
part 'selection_bar.dart';

class CgyyReservationFlow extends StatefulWidget {
  const CgyyReservationFlow({
    super.key,
    required this.store,
    required this.cacheEpoch,
    required this.formContext,
    this.initialSiteId,
    this.initialDate,
    this.onSubmit,
    this.onlyAvailable = true,
    this.onShowAll,
    this.hangzhou,
    this.hangzhouVenue = false,
    this.writeBusy = false,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final int? initialSiteId;
  final DateTime? initialDate;

  /// 写入进行中时禁用预约流程的提交与清空入口。
  final bool writeBusy;

  /// 杭州空间预约的场馆（篮球、羽毛球、健康中心等），表头与空态不再写“研讨室”，
  /// 并按官网显示“教学使用”“已售”等占用说明。
  final bool hangzhouVenue;

  /// 杭州空间预约：设置后“下一步”改为手机号与用户拖动的滑块验证码。
  final HangzhouCgyyWriteCallbacks? hangzhou;

  /// 初始值；页面内的“只看可预约”开关在切换日期或楼层时保持。
  final bool onlyAvailable;
  final VoidCallback? onShowAll;
  final CgyyReservationStarter? onSubmit;
  final CgyyFormContext formContext;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<CgyyReservationFlow> createState() => CgyyReservationFlowState();
}

class CgyyReservationFlowState extends State<CgyyReservationFlow> {
  static const _storageKey = 'cgyy_reservation_flow';

  late ResourceSlot<ReadResult<List<CgyyVenueSite>>> _sitesSlot;
  ResourceSlot<ReadResult<CgyyDayInfo>>? _daySlot;
  CgyyDayKey? _dayKey;

  List<CgyyVenueSite> _sites = [];
  String _campus = '全部';
  int? _site;
  String? _date;
  final _selected = <String>{};

  // 切换日期或楼层时保留上一张表，避免整页闪成加载圈。
  SlotState<ReadResult<CgyyDayInfo>>? _lastDayState;
  _CgyyDayIndex? _dayIndex;
  int _generation = 0;
  bool _pending = false;
  bool _visible = true;
  final _headerTimes = ScrollController();
  final _bodyTimes = ScrollController();
  bool _syncingTimes = false;
  late bool _onlyAvailable = widget.onlyAvailable;
  bool _readyAfterTransition = false;

  CgyySitesKey get _sitesKey => CgyySitesKey(hangzhou: widget.hangzhouVenue);

  String _todayString() => homeDateKey(homeCampusTime(clock.now()));

  static String? _formatExplicitDate(DateTime? date) => date == null
      ? null
      : '${date.year.toString().padLeft(4, '0')}-'
            '${date.month.toString().padLeft(2, '0')}-'
            '${date.day.toString().padLeft(2, '0')}';

  void _restoreFromStorage() {
    final saved = PageStorage.maybeOf(
      context,
    )?.readState(context, identifier: _storageKey);
    if (saved is! _CgyyFlowMemory ||
        saved.cacheEpoch != widget.cacheEpoch ||
        saved.hangzhou != widget.hangzhouVenue) {
      return;
    }
    _sites = List<CgyyVenueSite>.of(saved.sites);
    _campus = saved.campus;
    _site = saved.site;
    _date = saved.date;
  }

  void _saveToStorage() {
    final bucket = PageStorage.maybeOf(context);
    if (bucket == null) return;
    bucket.writeState(
      context,
      _CgyyFlowMemory(
        cacheEpoch: widget.cacheEpoch,
        hangzhou: widget.hangzhouVenue,
        sites: List<CgyyVenueSite>.unmodifiable(_sites),
        campus: _campus,
        site: _site,
        date: _date,
      ),
      identifier: _storageKey,
    );
  }

  void _showAll() {
    _change(() => _onlyAvailable = false);
    widget.onShowAll?.call();
  }

  void _syncTimes(ScrollController source, ScrollController target) {
    if (_syncingTimes || !source.hasClients || !target.hasClients) return;
    final offset = source.offset.clamp(
      target.position.minScrollExtent,
      target.position.maxScrollExtent,
    );
    if ((target.offset - offset).abs() < .01) return;
    _syncingTimes = true;
    target.jumpTo(offset);
    _syncingTimes = false;
  }

  void _change(VoidCallback update) => setState(update);

  @override
  void initState() {
    super.initState();
    _headerTimes.addListener(() => _syncTimes(_headerTimes, _bodyTimes));
    _bodyTimes.addListener(() => _syncTimes(_bodyTimes, _headerTimes));
    _sitesSlot = widget.store.dynamicSlot<ReadResult<List<CgyyVenueSite>>>(
      _sitesKey,
    );
    _sitesSlot.addListener(_onSitesChanged);
    widget.onRegisterRefresh?.call(refresh);
    _restoreFromStorage();
    _initData();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 整页表单遮住时段表时，提交成功只会标记数据过期。
    final visible = TickerMode.valuesOf(context).enabled;
    final key = _dayKey;
    if (visible &&
        !_visible &&
        key != null &&
        _daySlot!.value.stale &&
        !_busy) {
      unawaited(_refreshDaySlot(key, userInitiated: false, forceRefresh: true));
    }
    _visible = visible;
  }

  void _initData() {
    final initialDate = _formatExplicitDate(widget.initialDate);
    if (initialDate != null) _date = initialDate;
    if (_sitesSlot.value.hasData) {
      _absorbSites(_sitesSlot.value.data!.data);
    }
    if (widget.initialSiteId case final siteId? when siteId > 0) {
      _site = siteId;
      _date ??= _todayString();
      _bindDaySlot(
        CgyyDayKey(
          siteId: siteId,
          date: _date!,
          hangzhou: widget.hangzhouVenue,
        ),
      );
      widget.onSyncSlotChanged?.call(_daySlot ?? _sitesSlot);
      if (!_daySlot!.value.hasData || _daySlot!.isStale(clock.now())) {
        unawaited(
          _refreshDaySlot(_dayKey!, userInitiated: false, forceRefresh: false),
        );
      }
      if (_sites.isEmpty && !_sitesSlot.value.hasData) {
        unawaited(_refreshSites(userInitiated: false, forceRefresh: false));
      }
      return;
    }
    if (_visibleSites.isNotEmpty) {
      final choices = _visibleSites;
      final previous = choices.where((s) => s.id == _site);
      final chosen = previous.isEmpty ? choices.first : previous.single;
      _site = chosen.id;
      _date ??= _todayString();
      _bindDaySlot(
        CgyyDayKey(
          siteId: chosen.id,
          date: _date!,
          hangzhou: widget.hangzhouVenue,
        ),
      );
      widget.onSyncSlotChanged?.call(_daySlot ?? _sitesSlot);
      if (!_daySlot!.value.hasData || _daySlot!.isStale(clock.now())) {
        unawaited(
          _refreshDaySlot(_dayKey!, userInitiated: false, forceRefresh: false),
        );
      }
      if (!_sitesSlot.value.hasData || _sitesSlot.isStale(clock.now())) {
        unawaited(_refreshSites(userInitiated: false, forceRefresh: false));
      }
      return;
    }
    widget.onSyncSlotChanged?.call(_sitesSlot);
    if (!_sitesSlot.value.hasData || _sitesSlot.isStale(clock.now())) {
      unawaited(_refreshSites(userInitiated: false, forceRefresh: false));
    }
  }

  @override
  void didUpdateWidget(covariant CgyyReservationFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onlyAvailable != widget.onlyAvailable) {
      _onlyAvailable = widget.onlyAvailable;
    }
    if (!identical(oldWidget.store, widget.store) ||
        oldWidget.cacheEpoch != widget.cacheEpoch ||
        oldWidget.hangzhouVenue != widget.hangzhouVenue) {
      _generation++;
      _sitesSlot.removeListener(_onSitesChanged);
      _daySlot?.removeListener(_onDayChanged);
      _daySlot = null;
      _dayKey = null;
      _sites = [];
      _site = null;
      _date = _formatExplicitDate(widget.initialDate);
      _selected.clear();
      _lastDayState = null;
      _dayIndex = null;
      _pending = false;
      _sitesSlot = widget.store.dynamicSlot<ReadResult<List<CgyyVenueSite>>>(
        _sitesKey,
      );
      _sitesSlot.addListener(_onSitesChanged);
      _saveToStorage();
      _initData();
    }
    if (oldWidget.onRegisterRefresh != widget.onRegisterRefresh) {
      widget.onRegisterRefresh?.call(refresh);
    }
  }

  @override
  void dispose() {
    _sitesSlot.removeListener(_onSitesChanged);
    _daySlot?.removeListener(_onDayChanged);
    widget.onRegisterRefresh?.call(null);
    widget.onSyncSlotChanged?.call(null);
    _headerTimes.dispose();
    _bodyTimes.dispose();
    super.dispose();
  }

  void _bindDaySlot(CgyyDayKey key) {
    final next = widget.store.dynamicSlot<ReadResult<CgyyDayInfo>>(key);
    if (!identical(_daySlot, next)) {
      _daySlot?.removeListener(_onDayChanged);
      _daySlot = next;
      _dayKey = key;
      _daySlot!.addListener(_onDayChanged);
      widget.onSyncSlotChanged?.call(_daySlot);
    } else {
      _dayKey = key;
    }
  }

  void _absorbSites(List<CgyyVenueSite> sites) {
    _sites = List<CgyyVenueSite>.of(sites);
    if (_campus != '全部' && !_sites.any((s) => s.campusName == _campus)) {
      _campus = '全部';
    }
    _saveToStorage();
  }

  void _onSitesChanged() {
    if (!mounted) return;
    final state = _sitesSlot.value;
    final result = state.data;
    if (result != null) {
      _absorbSites(result.data);
      final choices = _visibleSites;
      if (_daySlot == null && choices.isNotEmpty) {
        final previous = choices.where((s) => s.id == _site);
        final next = previous.isEmpty ? choices.first : previous.single;
        final generation = _generation;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || generation != _generation || _daySlot != null) return;
          if (!TickerMode.valuesOf(context).enabled) return;
          unawaited(
            _selectSite(next.id, _parseDay(_date) ?? widget.initialDate),
          );
        });
      }
    }
    setState(() {});
  }

  void _onDayChanged() {
    if (!mounted) return;
    final dayState = _daySlot?.value;
    final day = dayState?.data?.data;
    if (day != null) {
      _lastDayState = dayState;
      _site = day.venueSiteId;
      _date = day.reservationDate;
      _saveToStorage();
    }
    final valid = _actions.keys.toSet();
    _selected.removeWhere((key) => !valid.contains(key));
    setState(() {});
  }

  Future<void> _refreshSites({
    required bool userInitiated,
    required bool forceRefresh,
  }) => widget.store.refreshDynamicSlot<ReadResult<List<CgyyVenueSite>>>(
    _sitesKey,
    userInitiated: userInitiated,
    forceRefresh: forceRefresh,
  );

  Future<void> _refreshDaySlot(
    CgyyDayKey key, {
    required bool userInitiated,
    required bool forceRefresh,
  }) async {
    final generation = ++_generation;
    if (mounted) setState(() => _pending = true);
    try {
      await widget.store.refreshDynamicSlot<ReadResult<CgyyDayInfo>>(
        key,
        userInitiated: userInitiated,
        forceRefresh: forceRefresh,
      );
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _pending = false);
      }
    }
  }

  Future<void> refresh() async {
    _selected.clear();
    _lastDayState = null;
    if (mounted) setState(() {});
    final key = _dayKey;
    if (key != null) {
      await _refreshDaySlot(key, userInitiated: true, forceRefresh: true);
    } else {
      await _refreshSites(userInitiated: true, forceRefresh: true);
    }
  }

  SlotState<ReadResult<CgyyDayInfo>>? get _viewState {
    final current = _daySlot?.value;
    if (current?.data != null) return current;
    if (_busy && _lastDayState != null) return _lastDayState;
    return current;
  }

  CgyyDayInfo? get _day => _viewState?.data?.data;

  bool _canWriteState(SlotState<ReadResult<CgyyDayInfo>>? state) {
    final res = state?.data;
    if (state == null ||
        res == null ||
        state.stale ||
        state.issue != null ||
        res.partialError != null) {
      return false;
    }
    final ev = res.evidence;
    return ev == null || (ev.origin != DataOrigin.persisted && ev.complete);
  }

  _CgyyDayIndex _indexFor(CgyyDayInfo day, {required bool writesEnabled}) {
    final cached = _dayIndex;
    if (cached != null &&
        identical(cached.day, day) &&
        cached.writesEnabled == writesEnabled) {
      return cached;
    }
    return _dayIndex = _CgyyDayIndex(day, writesEnabled: writesEnabled);
  }

  bool get _busy =>
      _pending ||
      (_daySlot?.value.isBusy ?? false) ||
      (_daySlot == null && _sitesSlot.value.isBusy);

  List<CgyyVenueSite> get _visibleSites {
    final counts = <int, int>{};
    for (final site in _sites) {
      counts[site.id] = (counts[site.id] ?? 0) + 1;
    }
    return [
      for (final s in _sites)
        if (s.id > 0 &&
            (_campus == '全部' || s.campusName == _campus) &&
            counts[s.id] == 1)
          s,
    ];
  }

  Future<void> _selectSite(int id, DateTime? date) async {
    final dateStr = _formatExplicitDate(date) ?? _date ?? _todayString();
    final key = CgyyDayKey(
      siteId: id,
      date: dateStr,
      hangzhou: widget.hangzhouVenue,
    );
    _change(() {
      _site = id;
      _date = dateStr;
      _selected.clear();
    });
    _saveToStorage();
    _bindDaySlot(key);
    await _refreshDaySlot(key, userInitiated: false, forceRefresh: false);
  }

  DateTime? _parseDay(String? value) {
    if (value == null) return null;
    final date = DateTime.tryParse(value);
    if (date == null || date.toIso8601String().split('T').first != value) {
      return null;
    }
    return date;
  }

  @override
  Widget build(BuildContext context) {
    final sitesState = _sitesSlot.value;
    final currentDayState = _daySlot?.value;
    if (currentDayState?.data != null) {
      _lastDayState = currentDayState;
    }
    final viewState = _viewState;
    final day = viewState?.data?.data;
    final canWriteDay = _canWriteState(viewState);
    final dayIndex = day == null
        ? null
        : _indexFor(day, writesEnabled: canWriteDay);
    final actions = _busy || dayIndex == null
        ? const <String, CgyyReserveAction>{}
        : dayIndex.eligibleActions;

    return SlotVisibilityScope(
      slots: [_sitesSlot, ?_daySlot],
      child: PullToRefresh(
        onRefresh: refresh,
        enabled: !widget.writeBusy,
        child: _buildBody(
          context,
          sitesState: sitesState,
          dayState: currentDayState,
          viewState: viewState,
          day: day,
          dayIndex: dayIndex,
          actions: actions,
        ),
      ),
    );
  }

  Widget _buildBody(
    BuildContext context, {
    required SlotState<ReadResult<List<CgyyVenueSite>>> sitesState,
    required SlotState<ReadResult<CgyyDayInfo>>? dayState,
    required SlotState<ReadResult<CgyyDayInfo>>? viewState,
    required CgyyDayInfo? day,
    required _CgyyDayIndex? dayIndex,
    required Map<String, CgyyReserveAction> actions,
  }) {
    if (_sites.isEmpty && day == null) {
      if (_busy || sitesState.isBusy) {
        return const LoadingPlaceholder();
      }
      if (sitesState.issue case final issue?) {
        return RefreshViewport(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: FriendlyErrorCard(
                  error: issue,
                  onRetry: () => unawaited(refresh()),
                ),
              ),
            ),
          ),
        );
      }
      return RefreshViewport(
        child: UiStatePanel(
          icon: Icons.meeting_room_outlined,
          title: widget.hangzhouVenue ? '暂无杭州空间场馆' : '暂无研讨室预约站点',
        ),
      );
    }

    final dayIssue = dayState?.issue ?? dayState?.data?.partialError;

    return Column(
      children: [
        buildInlineChips(context),
        const SizedBox(height: 2),
        Expanded(
          child:
              day == null &&
                  (_busy || (_site == null && _visibleSites.isNotEmpty))
              ? const LoadingPlaceholder()
              : day == null && dayIssue != null
              ? RefreshViewport(
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 560),
                        child: FriendlyErrorCard(
                          error: dayIssue,
                          onRetry: () => unawaited(refresh()),
                        ),
                      ),
                    ),
                  ),
                )
              : day == null
              ? RefreshViewport(
                  child: UiStatePanel(
                    icon: Icons.meeting_room_outlined,
                    title: widget.hangzhouVenue ? '当前暂无可预约时段' : '当前暂无研讨室时段',
                  ),
                )
              : !_readyAfterTransition && uiIsRouteEnteringOf(context)
              ? const LoadingPlaceholder()
              : Padding(
                  padding: UbaaTheme.pageInsets(context, top: 0, bottom: 0),
                  child: Builder(
                    builder: (context) {
                      _readyAfterTransition = true;
                      return RepaintBoundary(
                        child: _table(
                          context,
                          viewState!,
                          day,
                          dayIndex!,
                          actions,
                        ),
                      );
                    },
                  ),
                ),
        ),
        if (_selected.isNotEmpty) _selectionBar(context, actions),
      ],
    );
  }

  String _selectionLabel(List<CgyyReserveAction> selected) {
    final first = selected.first;
    final sites = _sites.where((s) => s.id == first.venueSiteId);
    final day = _day;
    final space = day?.spaces
        .where(
          (s) =>
              s.spaceId == first.spaceId &&
              s.venueSiteId == first.venueSiteId &&
              s.venueSpaceGroupId == first.venueSpaceGroupId,
        )
        .firstOrNull;
    final ranges = <String>[
      for (final action in selected)
        if (day != null)
          for (final time in day.timeSlots.where((t) => t.id == action.timeId))
            '${time.beginTime}–${time.endTime}',
    ];
    return [
      if (sites.length == 1) _siteLabel(sites.single),
      if (space != null) space.spaceName,
      first.reservationDate,
      ranges.join('、'),
    ].join('\n');
  }

  void _toggleSlot(String key, Map<String, CgyyReserveAction> actions) =>
      _change(() {
        if (_selected.contains(key)) {
          _selected.remove(key);
          return;
        }
        if (widget.hangzhouVenue) {
          uiSelectHangzhouCgyyAction(_selected, actions, key);
        } else {
          uiSelectCgyyAction(_selected, actions, key);
        }
      });

  static final _venueSuffixPattern = RegExp(r'研讨室$');

  String _siteLabel(CgyyVenueSite site) {
    final venue = site.venueName.trim();
    final floor = site.siteName.trim();
    final short = venue.replaceFirst(_venueSuffixPattern, '');
    return [
      short.isEmpty ? venue : short,
      if (floor != venue) floor,
    ].where((value) => value.isNotEmpty).toSet().join(' / ');
  }

  String _campusLabel(String name) => name.contains('学院路')
      ? '学院路'
      : name.contains('沙河')
      ? '沙河'
      : name;
  int _campusRank(String name) => name.contains('学院路')
      ? 0
      : name.contains('沙河')
      ? 1
      : 99;
}

/// 时段格子图例，供筛选行的说明按钮弹出。
class CgyySlotLegend extends StatelessWidget {
  const CgyySlotLegend({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget item(IconData icon, String label, Color background, Color fg) =>
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: background,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Icon(icon, size: 16, color: fg),
              ),
              const SizedBox(width: 10),
              Text(label),
            ],
          ),
        );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        item(
          Icons.add,
          '可预约',
          colors.primaryContainer,
          colors.onPrimaryContainer,
        ),
        item(Icons.check, '已选择', colors.primary, colors.onPrimary),
        item(
          Icons.remove,
          '不可预约',
          colors.surfaceContainerHighest,
          colors.onSurfaceVariant,
        ),
      ],
    );
  }
}

final class _CgyyFlowMemory {
  const _CgyyFlowMemory({
    required this.cacheEpoch,
    required this.hangzhou,
    required this.sites,
    required this.campus,
    required this.site,
    required this.date,
  });

  final int cacheEpoch;
  final bool hangzhou;
  final List<CgyyVenueSite> sites;
  final String campus;
  final int? site;
  final String? date;
}
