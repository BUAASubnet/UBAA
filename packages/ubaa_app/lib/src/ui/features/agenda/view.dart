import 'package:clock/clock.dart' show Clock, clock;
import '../../shared/dialogs/sheet.dart'
    show showUiSheet, UiSheetBody, UiInfoRow;
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import '../../common/chip_strip.dart';
import '../../common/filters/filter_section.dart';
import '../../common/search_field.dart';
import 'package:ubaa_app/domain.dart';
import '../../shared/feedback.dart';
import '../../shared/loading.dart';
import '../../shared/sync_status.dart';
import 'entry_actions.dart';
import 'format.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/dialogs/date_range.dart';
import 'page/data_sheet.dart';
import 'page/layout.dart';
import 'calendar_values.dart';
import 'month_calendar.dart';
import 'calendar/month_grid.dart';
import 'week_content.dart';
import 'list_content.dart';
import 'sync_status.dart';
import 'detail_content.dart';
import '../../shared/refresh.dart';
import '../../shared/layout/page_transition.dart' show UiPageTransition;
import '../../common/state_panel.dart';
import '../../common/tag.dart';
import '../../write_callbacks.dart' show SigninCallbacks, emptySigninCallbacks;
import '../coursework/signin_qr_button.dart';
import '../coursework/signin_qr_sheet.dart' show showSigninQrSheet;
import '../course_hub/entries.dart';
import '../cloud_sync/format.dart' show CloudSyncWeakBanner, summarizeCloudSync;
import '../cloud_sync/scope.dart' show CloudSyncScope;
import '../../app/account/account_scope.dart' show AccountScopeScope;
import '../../theme.dart';
part 'details.dart';
part 'export.dart';
part 'filters.dart';
part 'toolbar.dart';
part 'signin.dart';

enum AgendaViewMode { list, week, month }

final class _SheetTickNotifier extends ValueNotifier<int> {
  _SheetTickNotifier() : super(0);
  bool get listening => hasListeners;
}

class AgendaView extends StatefulWidget {
  const AgendaView({
    super.key,
    this.service,
    this.signedIn = false,
    required this.scopeKey,
    this.projectionKey,
    this.syncScopeKey,
    this.route = ConnectionMode.direct,
    required this.term,
    required this.onOpenSchool,
    this.onSaveFile,
    this.systemCalendar,
    this.onOpenNotifications,
    this.notificationsState,
    this.antiDoubleRingActive = false,
    this.onChanged,
    this.reminder,
    this.display = const AgendaDisplayOptions(),
    this.school = const AgendaSchoolOptions(),
  });
  final AgendaService? service;
  final bool signedIn;
  final Object scopeKey;
  final Object? projectionKey;
  final Object? syncScopeKey;
  final ConnectionMode route;
  final String term;
  final ValueChanged<FeatureNavigationTarget> onOpenSchool;
  final AgendaSaveFile? onSaveFile;
  final SystemCalendarSyncAccess? systemCalendar;
  final VoidCallback? onOpenNotifications;
  final ValueListenable<NotificationState>? notificationsState;
  final bool antiDoubleRingActive;
  final VoidCallback? onChanged;
  final YgdkReminderSettings? reminder;
  final AgendaDisplayOptions display;
  final AgendaSchoolOptions school;

  int get todoRequest => display.todoRequest;
  DateTime? get initialDate => display.initialDate;
  int get dateRequest => display.dateRequest;
  bool get visible => display.visible;
  DateTime? get now => display.now;
  Clock? get agendaClock => display.agendaClock;
  SlotState<ReadResult<List<SigninClass>>>? get signinState =>
      school.signinState;
  SigninCallbacks get signin => school.signin;
  AgendaFailure? get failure => school.failure;
  bool get schoolRefreshing => school.schoolRefreshing;
  Future<void> Function()? get onRefreshSchool => school.onRefreshSchool;
  AgendaSyncPrepare? get prepareSync => school.prepareSync;
  VoidCallback? get onImportSchedule => school.onImportSchedule;
  Future<void> Function()? get onEnsureSchedule => school.onEnsureSchedule;
  @override
  State<AgendaView> createState() => AgendaViewState();
}

class AgendaViewState extends State<AgendaView> with WidgetsBindingObserver {
  AgendaQueryResult? result;
  String? error;
  bool loading = false,
      pulling = false,
      busy = false,
      includeCompleted = true,
      includeHidden = false;
  late bool todos;
  String filter = '全部', search = '';
  late DateTime from, to, focusDate;
  AgendaViewMode mode = AgendaViewMode.list;
  bool customRange = false;
  bool searchVisible = false, noticesDismissed = false;
  String? selectedKey;
  final searchField = TextEditingController();
  final contentScroll = ScrollController();
  // 页面外层 Focus 已持有焦点，SearchBar 的 autoFocus 不会生效，打开时显式聚焦。
  final searchFocus = FocusNode(debugLabel: 'agenda-search');
  int revision = 0;
  final generation = ValueNotifier<int>(0);
  final editorGeneration = ValueNotifier<int>(0);

  /// 每次日程页重建后递增，供打开中的底部面板同步刷新。
  final _SheetTickNotifier sheetTick = _SheetTickNotifier();
  StreamSubscription<AgendaSyncState>? _syncSubscription;
  Object? _lastSyncKey;
  late Object _scope;
  late Object _contentScope;
  String? _contentAccount;
  bool _projectionDirty = false;
  bool _widgetDateActive = false;
  DateTime? _loadedAt;
  Timer? _signinTick;
  bool _tickerEnabled = true;
  Object get _liveScope => (
    widget.service,
    widget.service?.accountGeneration,
    widget.scopeKey,
    widget.term,
  );
  // 同账号自动恢复时保留列表和草稿，路线、学期变化只更新查询。
  Object get _liveContentScope => (widget.scopeKey, _contentAccount);

  bool _refreshScope() {
    final next = _liveScope;
    if (_scope == next) return false;
    _scope = next;
    // 共享账号重新绑定期间服务会暂时关闭，保留原账号的草稿归属。
    if (widget.service?.accountId case final account?) {
      _contentAccount = account;
    }
    final sameContent =
        _contentScope == _liveContentScope && _contentAccount != null;
    _contentScope = _liveContentScope;
    generation.value++;
    if (!sameContent) editorGeneration.value++;
    if (!sameContent) selectedKey = null;
    revision++;
    if (!sameContent) result = null;
    if (!sameContent) _loadedAt = null;
    error = null;
    loading = false;
    busy = false;
    _activeExternalRefreshToken = null;
    _projectionDirty = true;
    return true;
  }

  void _invalidateProjection() {
    _projectionDirty = true;
    if (widget.visible) {
      unawaited(load(silent: result != null, reportError: true));
    } else {
      revision++;
    }
  }

  Object get _syncKey => (widget.service, service.accountGeneration);

  void _listenSync() {
    unawaited(_syncSubscription?.cancel());
    final watched = widget.service;
    _syncSubscription = watched?.syncUpdates.listen((state) {
      if (!mounted || !identical(watched, widget.service)) return;
      if (_refreshScope()) {
        if (widget.visible) {
          unawaited(load(silent: result != null, reportError: true));
        }
        _pullSync();
        return;
      }
      if (available &&
          service.syncEnabled &&
          (state.running || state.report != null || state.error != null)) {
        _lastSyncKey = _syncKey;
      }
      // 上传失败时，前面的只读合并也可能已落库。
      if (available &&
          !state.running &&
          (state.error != null || (state.report?.changedCount ?? 0) > 0)) {
        widget.onChanged?.call();
        _invalidateProjection();
      }
    });
  }

  void _pullSync() {
    if (!widget.visible ||
        !available ||
        !service.supportsSync ||
        !service.syncEnabled)
      return;
    final key = _syncKey;
    if (_lastSyncKey == key) return;
    _lastSyncKey = key;
    unawaited(
      service
          .sync(AgendaSyncAction.pull, agendaTime(now))
          .then<void>((_) {}, onError: (Object _) {}),
    );
  }

  bool _adjustMidnight = false;
  bool _seededCoversAdjustMidnight = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncFilterScope();
    _tickerEnabled = TickerMode.of(context);
    _updateSigninTick();
    final next = UiDisplayPreferencesScope.adjustMidnightDeadlineOf(context);
    if (next != _adjustMidnight) {
      final enabled = next && !_adjustMidnight;
      _adjustMidnight = next;
      // 开启 00:00 前移后，窗口末日次日 00:00 的截止事项需要纳入查询范围；
      // 预热快照已多取 1 天时无需再重复触发一次本地查询。
      if (enabled &&
          !_seededCoversAdjustMidnight &&
          widget.visible &&
          available &&
          result != null) {
        unawaited(load(silent: true));
      }
      _seededCoversAdjustMidnight = false;
    }
  }

  AgendaService get service => widget.service!;
  bool get available => widget.service?.accountId != null;
  bool current(int token) =>
      mounted && token == generation.value && available && _scope == _liveScope;
  ({bool applied, bool exact}) _seedFromPreloaded(
    AgendaPreloadSnapshot? snapshot,
  ) {
    if (snapshot == null ||
        !available ||
        mode != AgendaViewMode.list ||
        customRange) {
      return (applied: false, exact: false);
    }
    if (snapshot.accountId != service.accountId ||
        snapshot.accountGeneration != service.accountGeneration ||
        snapshot.term != widget.term ||
        snapshot.day != focusDate) {
      return (applied: false, exact: false);
    }
    result = snapshot.result;
    _loadedAt = snapshot.loadedAt;
    final needed = agendaDefaultListQueryWindow(
      focusDate,
      to: to,
      adjustMidnight: true,
    );
    final coversWindow =
        !snapshot.start.isAfter(needed.start) &&
        !snapshot.end.isBefore(needed.end);
    _seededCoversAdjustMidnight = coversWindow;
    final ygdkEnabled = widget.reminder?.enabled ?? true;
    final ygdkTermDone = widget.reminder?.termDoneKey == widget.term;
    final exact =
        coversWindow &&
        snapshot.ygdkEnabled == ygdkEnabled &&
        snapshot.ygdkTermDone == ygdkTermDone &&
        !_needsTimeRefresh(now);
    return (applied: true, exact: exact);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    todos = widget.todoRequest > 0 && widget.initialDate == null;
    _widgetDateActive = widget.initialDate != null;
    focusDate = agendaDay(widget.initialDate ?? now);
    alignRange();
    _scope = _liveScope;
    _contentAccount = widget.service?.accountId;
    _contentScope = _liveContentScope;
    _listenSync();
    final seeded = _seedFromPreloaded(
      widget.school.takePreloadedSnapshot?.call(),
    );
    if (widget.visible && !seeded.exact) {
      unawaited(load(silent: seeded.applied));
    }
    _pullSync();
    _ensureSchedule();
  }

  @override
  void didUpdateWidget(covariant AgendaView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateSigninTick();
    final becameVisible = !oldWidget.visible && widget.visible;
    if (becameVisible) _lastSyncKey = null;
    if (oldWidget.service != widget.service) _listenSync();
    final scopeChanged = _refreshScope();
    final externalRefreshFinished =
        oldWidget.schoolRefreshing &&
        !widget.schoolRefreshing &&
        !_localSchoolRefreshing;
    if (widget.visible &&
        widget.initialDate != null &&
        (becameVisible ||
            widget.dateRequest != oldWidget.dateRequest ||
            widget.initialDate != oldWidget.initialDate)) {
      _resetNavigationFilters(showTodos: false, widgetDateActive: true);
      goDate(widget.initialDate!);
    } else if (oldWidget.todoRequest != widget.todoRequest) {
      _showAllTodos();
    } else if (oldWidget.visible && !widget.visible && _widgetDateActive) {
      _widgetDateActive = false;
      focusDate = agendaDay(now);
      customRange = false;
      alignRange();
      _invalidateProjection();
    } else if (externalRefreshFinished && widget.visible && available) {
      unawaited(_reloadAfterExternalRefresh());
    } else if (scopeChanged ||
        oldWidget.projectionKey != widget.projectionKey ||
        externalRefreshFinished) {
      _invalidateProjection();
    } else if (becameVisible &&
        (_projectionDirty || result == null || _needsTimeRefresh(now))) {
      unawaited(
        load(
          silent: result != null,
          reportError: _projectionDirty || result == null,
        ),
      );
    }
    _pullSync();
    if (becameVisible ||
        scopeChanged ||
        (oldWidget.onEnsureSchedule == null &&
            widget.onEnsureSchedule != null)) {
      _ensureSchedule();
    }
  }

  void _ensureSchedule() {
    if (!widget.visible || widget.onEnsureSchedule == null) return;
    final scope = _scope;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || !widget.visible || scope != _scope) return;
      try {
        await widget.onEnsureSchedule?.call();
      } on Object {
        if (mounted && widget.visible && scope == _scope) {
          UbaaFeedback.show(
            context,
            '课表同步失败，请刷新后重试',
            kind: UbaaFeedbackKind.warning,
          );
        }
      }
    });
  }

  void _clearSearch({bool close = true}) {
    searchField.clear();
    search = '';
    if (close) searchVisible = false;
  }

  void _resetNavigationFilters({
    required bool showTodos,
    required bool widgetDateActive,
  }) {
    _widgetDateActive = widgetDateActive;
    todos = showTodos;
    filter = '全部';
    _clearSearch();
    mode = AgendaViewMode.list;
    selectedKey = null;
  }

  /// 首页「查看全部」：清除遗留筛选与搜索，回到列表并显示全部待办。
  void _showAllTodos() {
    _resetNavigationFilters(showTodos: true, widgetDateActive: false);
    customRange = false;
    focusDate = agendaDay(now);
    alignRange();
    if (widget.visible) unawaited(load());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(CloudSyncScope.maybeOf(context)?.onAppResumed());
      if (widget.visible) {
        _lastSyncKey = null;
        _pullSync();
        if (_needsTimeRefresh(now)) {
          unawaited(load(silent: true));
        }
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _signinTick?.cancel();
    generation.value++;
    editorGeneration.value++;
    sheetTick.dispose();
    unawaited(_syncSubscription?.cancel());
    searchField.dispose();
    contentScroll.dispose();
    searchFocus.dispose();
    super.dispose();
  }

  Widget bound(Widget child) =>
      UiScopeBoundary(generation: generation, child: child);
  Widget _syncStatusCard() {
    final token = generation.value;
    return AgendaSyncStatusCard(
      service: service,
      prepareSync: widget.prepareSync,
      now: agendaTime(now),
      boundary: bound,
      isCurrent: () => current(token),
    );
  }

  AgendaQuery query({
    DateTime? start,
    DateTime? end,
    bool? hidden,
    DateTime? at,
  }) => AgendaQuery(
    route: ConnectionMode.direct,
    term: widget.term,
    from: agendaDate(start ?? from),
    to: agendaDate(end ?? to),
    now: agendaTime(at ?? now),
    includeHidden: hidden ?? includeHidden,
    ygdkEnabled: widget.reminder?.enabled ?? true,
    ygdkWeekDone: false,
    ygdkTermDone: widget.reminder?.termDoneKey == widget.term,
  );

  bool _needsTimeRefresh(DateTime current) {
    final previous = _loadedAt;
    final entries = result?.entries;
    if (previous == null || entries == null) return false;
    if (current.isBefore(previous) ||
        agendaDay(current) != agendaDay(previous)) {
      return true;
    }
    bool crossed(DateTime? target) =>
        target != null &&
        ((!previous.isAfter(target) && current.isAfter(target)) ||
            (previous.isBefore(target) && !current.isBefore(target)));
    for (final entry in entries) {
      if (entry.school == null) continue;
      final start = agendaCachedStart(entry);
      final end = agendaCachedEnd(entry);
      final due = agendaCachedValue(entry.timing.due);
      if (crossed(start) || crossed(end) || crossed(due)) return true;
      if (entry.school!.navigation.feature == AgendaFeature.exam &&
          end == null) {
        final day = agendaEntryDate(entry);
        if (day != null &&
            crossed(DateTime.utc(day.year, day.month, day.day, 23, 59))) {
          return true;
        }
      }
    }
    return false;
  }

  void update(VoidCallback action) {
    final wasTodos = todos;
    setState(action);
    // 待办列表的范围更长，切换时重新对齐并读取。
    if (wasTodos != todos && mode == AgendaViewMode.list && !customRange) {
      setState(alignRange);
      unawaited(load());
    }
  }

  Future<void> load({bool silent = false, bool? reportError}) async {
    final token = ++revision;
    final scopeToken = generation.value;
    bool queryCurrent() => current(scopeToken) && token == revision;
    final wasDirty = _projectionDirty;
    final shouldReportError = reportError ?? !silent;
    if (!available) {
      _projectionDirty = false;
      setState(() {
        error = null;
        loading = false;
      });
      return;
    }
    final queryNow = now;
    if (!silent) {
      setState(() {
        loading = true;
        error = null;
      });
    }
    try {
      final window = customRange
          ? (
              start: from,
              end: _adjustMidnight ? to.add(const Duration(days: 1)) : to,
            )
          : agendaDefaultListQueryWindow(
              focusDate,
              from: from,
              to: to,
              adjustMidnight: _adjustMidnight,
            );
      final value = await service.query(
        query(start: window.start, end: window.end, hidden: true, at: queryNow),
      );
      if (queryCurrent()) {
        _projectionDirty = false;
        setState(() {
          result = value;
          _loadedAt = queryNow;
          error = null;
        });
      }
    } on Object {
      if (queryCurrent()) {
        if (wasDirty) _projectionDirty = true;
        if (shouldReportError) {
          setState(() {
            error = '日程读取失败，原数据已保留';
          });
        }
      }
    } finally {
      if (queryCurrent() && loading) setState(() => loading = false);
    }
  }

  Future<void> change(Future<void> Function() action) async {
    if (busy || !available) return;
    final token = generation.value;
    setState(() => busy = true);
    try {
      await action();
      if (!current(token)) return;
      widget.onChanged?.call();
      await load();
    } on Object {
      if (current(token))
        UbaaFeedback.show(context, '操作失败，请重试', kind: UbaaFeedbackKind.error);
    } finally {
      if (current(token)) setState(() => busy = false);
    }
  }

  Future<void> edit({
    AgendaItem? item,
    AgendaOccurrence? occurrence,
    AgendaEditScope scope = AgendaEditScope.all,
  }) async {
    if (busy || !available) return;
    final token = editorGeneration.value;
    final initialService = service;
    final entries = CourseHubEntries.of(context);
    entries?.ensureLoaded?.call();
    bool editingCurrent() =>
        mounted &&
        token == editorGeneration.value &&
        available &&
        widget.service?.accountId == _contentAccount;
    final done = await agendaOpenEditor(
      context,
      service: () => widget.service ?? initialService,
      editorGeneration: editorGeneration,
      dialogGeneration: generation,
      isCurrent: editingCurrent,
      isConflictCurrent: current,
      now: now,
      buildConflictQuery: (start, end) =>
          query(start: start, end: end, hidden: true),
      item: item,
      occurrence: occurrence,
      scope: scope,
      courseHub: entries?.source,
      tick: sheetTick,
    );
    if (editingCurrent() && done) {
      widget.onChanged?.call();
      await load();
    }
  }

  bool accepts(AgendaEntry e) {
    if (!includeCompleted && e.completed || !includeHidden && e.hidden)
      return false;
    if (todos &&
        !(e.local?.content.kind == AgendaKind.task ||
            e.school?.homeTodo == true))
      return false;
    final source = agendaSource(e);
    if (filter != '全部' &&
        !(filter == '作业' ? source.contains('作业') : filter == source))
      return false;
    final needle = search.trim().toLowerCase();
    if (needle.isEmpty) return true;
    return [
      agendaTitle(e),
      e.note ?? '',
      e.local?.content.courseName ?? '',
      e.local?.content.location ?? '',
      e.local?.content.notes ?? '',
      e.school?.subtitle ?? '',
      e.school?.location ?? '',
    ].join(' ').toLowerCase().contains(needle);
  }

  void alignRange() {
    if (mode == AgendaViewMode.list) {
      from = focusDate;
      // 只看待办时覆盖首页待办可能出现的远期截止，与首页数量一致。
      to = from.add(Duration(days: todos ? 180 : 38));
    } else if (mode == AgendaViewMode.week) {
      from = agendaWeekStart(focusDate);
      to = from.add(const Duration(days: 7));
    } else {
      from = DateTime.utc(focusDate.year, focusDate.month);
      to = DateTime.utc(focusDate.year, focusDate.month + 1);
    }
  }

  void goDate(DateTime date) {
    // 所选日期成为列表起点，同时清除手动滚动留下的偏移。重选同一天也要归位。
    if (contentScroll.hasClients) contentScroll.jumpTo(0);
    setState(() {
      focusDate = agendaDay(date);
      customRange = false;
      alignRange();
    });
    unawaited(load());
  }

  void goMode(AgendaViewMode value) {
    setState(() {
      // 待办只有截止时刻，周、月网格里几乎为空；离开列表时退回全部。
      if (value != AgendaViewMode.list) todos = false;
      mode = value;
      customRange = false;
      alignRange();
    });
    unawaited(load());
  }

  void move(int offset) {
    setState(() {
      if (mode == AgendaViewMode.list) {
        // 列表翻周从那周周一列起；回到本周时从今天列起。
        final week = agendaWeekStart(focusDate).add(Duration(days: offset * 7));
        final today = agendaDay(now);
        focusDate = agendaWeekStart(today) == week ? today : week;
      } else {
        focusDate = mode == AgendaViewMode.month
            ? agendaShiftMonth(focusDate, offset)
            : focusDate.add(Duration(days: offset * 7));
      }
      if (customRange) {
        from = from.add(Duration(days: offset * 7));
        to = to.add(Duration(days: offset * 7));
      } else {
        alignRange();
      }
    });
    unawaited(load());
  }

  Widget filters({VoidCallback? onUpdate, bool showReset = false}) =>
      _buildFilters(onUpdate: onUpdate, showReset: showReset);

  void _resetFilters() {
    filter = '全部';
    todos = false;
    includeCompleted = true;
    includeHidden = false;
  }

  Future<void> showFilters() => _showFilters();

  void importSchedule() {
    if (widget.onImportSchedule case final action?) {
      action();
    } else {
      widget.onOpenSchool(OpenScheduleTarget(term: widget.term));
    }
  }

  bool _localSchoolRefreshing = false;
  int _externalRefreshToken = 0;
  int? _activeExternalRefreshToken;

  bool get schoolRefreshing =>
      _localSchoolRefreshing ||
      widget.schoolRefreshing ||
      _activeExternalRefreshToken != null;

  Future<void> _reloadAfterExternalRefresh() async {
    final token = ++_externalRefreshToken;
    _activeExternalRefreshToken = token;
    _projectionDirty = true;
    try {
      await load(silent: result != null, reportError: true);
    } finally {
      if (mounted && _activeExternalRefreshToken == token) {
        setState(() => _activeExternalRefreshToken = null);
      }
    }
  }

  Future<void> refreshSchool() async {
    if (widget.onRefreshSchool case final action?) {
      if (_localSchoolRefreshing) return;
      setState(() => _localSchoolRefreshing = true);
      try {
        await action();
        if (mounted) await load();
      } finally {
        if (mounted) setState(() => _localSchoolRefreshing = false);
      }
    } else {
      importSchedule();
    }
  }

  Future<void> _refreshAgenda() async {
    if (widget.onRefreshSchool != null) {
      await refreshSchool();
    } else {
      await load();
    }
  }

  Widget toolbar({required bool wide}) => _buildToolbar(wide: wide);

  List<AgendaEntry> _visibleEntries(
    List<AgendaEntry> filtered, {
    required bool adjustMidnight,
  }) => filtered.where((entry) {
    final date = agendaEntryDate(entry, adjustMidnight: adjustMidnight);
    if (date == null) return true;
    final end = agendaCachedEnd(entry), start = agendaCachedStart(entry);
    return start != null && end != null
        ? agendaOverlaps(start, end, from, to)
        : !date.isBefore(from) && date.isBefore(to);
  }).toList();

  String get rangeLabel {
    if (mode == AgendaViewMode.month)
      return '${focusDate.year}年${focusDate.month}月';
    final start = customRange ? from : agendaWeekStart(focusDate);
    final end = customRange
        ? to.subtract(const Duration(days: 1))
        : start.add(const Duration(days: 6));
    return '${start.month}月${start.day}日–${start.month == end.month ? '' : '${end.month}月'}${end.day}日';
  }

  bool get _onToday => mode == AgendaViewMode.month
      ? focusDate.year == agendaDay(now).year &&
            focusDate.month == agendaDay(now).month
      : agendaWeekStart(focusDate) == agendaWeekStart(agendaDay(now)) &&
            (mode == AgendaViewMode.week || focusDate == agendaDay(now));

  Widget viewControls() => _buildViewControls();

  static const _quickFilters = [
    '全部',
    '待办',
    '课程',
    '作业',
    '考试',
    '博雅',
    '研讨室',
    '每日课程',
    '阳光打卡',
    '我的',
  ];

  Widget quickFilters() => _buildQuickFilters();

  Future<void> dataSheet() => showUiSheet<void>(
    context,
    builder: (sheetContext) => bound(
      // 跟随日程页重建，刷新完成后面板内容同步更新。
      ValueListenableBuilder<int>(
        valueListenable: sheetTick,
        builder: (_, _, _) => AgendaDataSheet(
          data: result,
          syncStatus: available && service.supportsSync
              ? _syncStatusCard()
              : null,
          systemCalendar: widget.systemCalendar,
          onOpenNotifications: widget.onOpenNotifications == null
              ? null
              : () {
                  Navigator.of(sheetContext).pop();
                  widget.onOpenNotifications!();
                },
          notificationsState: widget.notificationsState,
          antiDoubleRingActive: widget.antiDoubleRingActive,
          now: agendaTime(now),
          available: available,
          schoolRefreshing: schoolRefreshing,
          onRefreshSchool: refreshSchool,
          onImportSchedule: importSchedule,
        ),
      ),
    ),
  );

  Widget statusLine() => AgendaDataNotice(data: result, onOpen: dataSheet);

  List<Widget> notices() {
    final gutter = UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width);
    return [
      if (error != null)
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, 8, gutter, 0),
          child: UiInlineRetry(message: error!, onRetry: load),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (sheetTick.listening) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && sheetTick.listening) sheetTick.value++;
      });
    }
    return _buildView(context);
  }

  Widget _buildView(BuildContext context) => Focus(
    autofocus: widget.visible,
    canRequestFocus: widget.visible,
    skipTraversal: true,
    descendantsAreFocusable: widget.visible,
    onKeyEvent: (node, event) {
      final editing =
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorStateOfType<EditableTextState>() !=
          null;
      // Esc 关闭搜索（焦点在搜索框里时也生效）。
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.escape &&
          searchVisible) {
        setState(_clearSearch);
        node.requestFocus();
        return KeyEventResult.handled;
      }
      if (event is! KeyDownEvent ||
          !HardwareKeyboard.instance.isAltPressed ||
          editing)
        return KeyEventResult.ignored;
      if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
        move(-1);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
        move(1);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
    child: LayoutBuilder(
      builder: (context, constraints) {
        final scale = math.min(
          1.4,
          MediaQuery.textScalerOf(context).scale(14) / 14,
        );
        final wide = constraints.maxWidth >= 1000 * scale;
        final detailPane = constraints.maxWidth >= 1420 * scale;
        final adjustMidnight =
            UiDisplayPreferencesScope.adjustMidnightDeadlineOf(context);
        final all = result?.entries ?? <AgendaEntry>[];
        final filtered = all.where(accepts).toList();
        final visible = _visibleEntries(
          filtered,
          adjustMidnight: adjustMidnight,
        );
        final list = mode == AgendaViewMode.month
            ? visible
                  .where(
                    (e) =>
                        agendaEntryDate(e, adjustMidnight: adjustMidnight) ==
                            null ||
                        agendaOnDay(
                          e,
                          focusDate,
                          adjustMidnight: adjustMidnight,
                        ),
                  )
                  .toList()
            : visible;
        void open(AgendaEntry entry) {
          if (detailPane) {
            setState(() => selectedKey = agendaEntryKey(entry));
          } else {
            unawaited(details(entry));
          }
        }

        final selected =
            (mode == AgendaViewMode.week ||
                        (wide && mode == AgendaViewMode.month)
                    ? visible
                    : list)
                .where((e) => agendaEntryKey(e) == selectedKey)
                .firstOrNull;
        final header = _buildAgendaHeader(wide: wide, filtered: filtered);
        final fillsWeek = constraints.maxHeight >= 640;
        final week = AgendaWeekContent(
          key: const ValueKey('agenda-week-content'),
          date: focusDate,
          entries: visible,
          allEntries: all,
          onOpen: open,
          onDate: goDate,
        );
        // 宽屏左栏已有小月历，月视图主区改为整月网格。
        final monthGrid = wide && mode == AgendaViewMode.month;
        final grid = AgendaMonthGrid(
          date: focusDate,
          today: agendaDay(now),
          entries: filtered,
          allEntries: all,
          onSelected: goDate,
          onOpen: open,
        );
        final gutter = UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width);
        // 翻周、翻月和选日按日期先后滑入；切换列表、周、月视图只淡入。
        final content = UiPageTransition(
          pageKey: (mode, from),
          order: from.millisecondsSinceEpoch ~/ Duration.millisecondsPerDay,
          lane: mode,
          active: widget.visible,
          child: PullToRefresh(
            onRefresh: () async {
              setState(() => pulling = true);
              try {
                await _refreshAgenda();
              } finally {
                if (mounted) setState(() => pulling = false);
              }
            },
            child: CustomScrollView(
              key: const ValueKey('agenda-main-scroll'),
              controller: contentScroll,
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                if (!available && result == null)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: UiStatePanel(
                      icon: widget.failure != null
                          ? Icons.error_outline
                          : Icons.event_note_outlined,
                      title: widget.failure != null
                          ? '日程暂时无法打开，数据未丢失'
                          : widget.signedIn
                          ? '日程暂不可用，请检查设备安全存储是否已启用'
                          : '登录后可使用日程',
                    ),
                  )
                else if (result == null && loading)
                  const SliverToBoxAdapter(child: LoadingPlaceholder())
                else if (result != null && monthGrid)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 12),
                    sliver: fillsWeek
                        ? SliverFillRemaining(child: grid)
                        : SliverToBoxAdapter(
                            child: SizedBox(height: 560, child: grid),
                          ),
                  )
                else if (result != null && mode == AgendaViewMode.week)
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: gutter),
                    // 周网格撑满到底栏；矮窗口保留最小高度，整页可滚动。
                    sliver: fillsWeek
                        ? SliverFillRemaining(child: week)
                        : SliverToBoxAdapter(
                            child: SizedBox(height: 440, child: week),
                          ),
                  )
                else if (result != null) ...[
                  if (mode == AgendaViewMode.month && !wide)
                    SliverPadding(
                      padding: EdgeInsets.symmetric(horizontal: gutter),
                      sliver: SliverToBoxAdapter(
                        child: AgendaMonthCalendar(
                          date: focusDate,
                          entries: filtered,
                          onSelected: goDate,
                          today: agendaDay(now),
                          colorOf: (e) => agendaSourceColor(
                            e,
                            Theme.of(context).colorScheme,
                          ),
                        ),
                      ),
                    ),
                  ...agendaListSlivers(
                    context: context,
                    entries: list,
                    allEntries: all,
                    now: now,
                    onOpen: open,
                    onComplete: (e, v) => unawaited(complete(e, v)),
                    options: (
                      signinAction: _signinAction,
                      onCreate: available && !busy ? () => edit() : null,
                      busy: busy,
                      compactEmpty: mode == AgendaViewMode.month
                          ? '${agendaMonthDay(focusDate)} 没有安排'
                          : null,
                      search: search,
                      onClearSearch: () =>
                          setState(() => _clearSearch(close: false)),
                      filtered: _selectedFilterCount > 0,
                      onResetFilters: () => update(_resetFilters),
                    ),
                  ),
                ],
                if (!(fillsWeek && (mode == AgendaViewMode.week || monthGrid)))
                  const SliverToBoxAdapter(child: SizedBox(height: 88)),
              ],
            ),
          ),
        );
        return AgendaPageLayout(
          scale: scale,
          toolbar: toolbar(wide: wide),
          header: header,
          content: content,
          onMove: move,
          onCreate: !available || busy ? null : () => edit(),
          sidebar: wide
              ? [
                  AgendaMonthCalendar(
                    date: focusDate,
                    entries: filtered,
                    onSelected: goDate,
                    today: agendaDay(now),
                    colorOf: (e) =>
                        agendaSourceColor(e, Theme.of(context).colorScheme),
                  ),
                  const SizedBox(height: 16),
                  filters(showReset: true),
                ]
              : null,
          detail: !detailPane
              ? null
              : selected == null
              ? const UiStatePanel(
                  compact: true,
                  icon: Icons.event_note_outlined,
                  title: '选择事项查看详情',
                )
              : detailContent(
                  selected,
                  () => setState(() => selectedKey = null),
                ),
        );
      },
    ),
  );

  Future<void> range() async {
    final token = generation.value;
    final selected = await uiShowDateRangePicker(
      context,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      initialDateRange: DateTimeRange(
        start: DateTime(from.year, from.month, from.day),
        end: DateTime(
          to.year,
          to.month,
          to.day,
        ).subtract(const Duration(days: 1)),
      ),
      builder: (_, child) => bound(child!),
    );
    if (!current(token) || selected == null) return;
    setState(() {
      from = agendaDay(selected.start);
      to = agendaDay(selected.end).add(const Duration(days: 1));
      focusDate = from;
      mode = AgendaViewMode.list;
      customRange = true;
    });
    await load();
  }
}
