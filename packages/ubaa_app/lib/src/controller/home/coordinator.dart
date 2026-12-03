import 'dart:async';
import 'package:clock/clock.dart' as system_clock;
import 'package:flutter/foundation.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

part 'projection.dart';
part 'sources.dart';

/// 首页的补充读取、展示日期和投影由应用层统一持有。
/// 回调沿用 Controller 的账号与路线检查，本类不接触学校协议。
final class HomeCoordinator {
  HomeCoordinator({
    required this.loadSupplement,
    required this.loadDay,
    required this.project,
    required this.refreshMain,
    required this.retryMain,
    required this.changed,
    this.readCachedWeek,
    this.readCachedDay,
    this.readScheduleSource,
    this.scheduleRefreshDue,
    this.reportUserRejection,
    this.scheduleBackground = scheduleMicrotask,
    DateTime Function()? now,
  }) : clock = now ?? (() => system_clock.clock.now());
  final Future<FeatureResult> Function(HomeSupplement, bool) loadSupplement;
  final Future<FeatureResult> Function(String, bool) loadDay;
  final HomeTodoReader project;
  final Future<void> Function() refreshMain;
  final Future<void> Function(FeatureId) retryMain;
  final Future<FeatureResult?> Function(DateTime)? readCachedWeek;
  final Future<FeatureResult?> Function(String)? readCachedDay;
  final ({bool weekly, int revision}) Function()? readScheduleSource;
  final bool Function()? scheduleRefreshDue;
  final void Function(Object?)? reportUserRejection;
  final void Function(void Function()) scheduleBackground;
  final VoidCallback changed;
  final DateTime Function() clock;
  final _supplements = <HomeSupplement, FeatureResult>{};
  final _supplementTimes = <HomeSupplement, DateTime>{};
  final _supplementTasks = <HomeSupplement, Future<UiError?>>{};
  final _days = <String, FeatureSnapshot>{};
  final _dayTasks = <String, Future<UiError?>>{};
  final _dayAttempts = <String>{};
  final _supplementAttempts = <HomeSupplement>{};
  Future<void>? _projectionDone;
  Future<void>? _cachedWeekTask;
  final _cachedDayTasks = <String, Future<void>>{};
  late String _observedToday = homeDateKey(homeCampusTime(clock()));
  Map<FeatureId, FeatureSnapshot> _snapshots = const {};
  AccountScope _accountScope = AccountScope.initial;
  Object? _owner;
  Object? _contentScope;
  int _epoch = -1, _generation = 0, _agenda = -1;
  bool _active = false, _online = false, _blocked = false, _disposed = false;
  bool _readDays = false;
  bool _weeklySchedule = false;
  bool _ygdkAutoRetriedForWeek = false;
  bool _recoveredWeekPending = false;
  int _scheduleRevision = 0;
  bool _forceDayReads = false;
  bool _scheduled = false, _projecting = false, _dirtyProjection = false;
  bool _inSchedule = false;
  bool _projected = false;
  List<HomeTodo> _todos = const [];
  Object? _projectionFailure;
  Timer? _timer, _projectionRetry;
  Future<void>? _refresh;
  YgdkReminderSettings _reminder = const YgdkReminderSettings(enabled: false);
  YgdkReminderSettings get reminder => _reminder;
  late DateTime _now = clock();
  late HomeState _state = _compose();
  HomeState get state => _state;
  bool _offline = false;

  bool get _canRefreshSchedule =>
      _active &&
      !_blocked &&
      _weeklySchedule &&
      !_supplementTasks.containsKey(HomeSupplement.currentWeek) &&
      scheduleRefreshDue?.call() == true;

  bool _supplementEnabled(HomeSupplement source) => switch (source) {
    HomeSupplement.bykcChosen => featureAudience(
      FeatureId.bykc,
    ).matches(_accountScope),
    HomeSupplement.cgyyOrders => featureAudience(
      FeatureId.cgyy,
    ).matches(_accountScope),
    HomeSupplement.currentWeek => true,
  };

  void setAccountScope(AccountScope value) {
    if (_disposed || value == _accountScope) return;
    _accountScope = value;
    for (final source in HomeSupplement.values) {
      if (!_supplementEnabled(source)) {
        _supplements.remove(source);
        _supplementTimes.remove(source);
        _supplementAttempts.remove(source);
      }
    }
    _dirtyProjection = true;
    _state = _compose();
    _schedule();
  }

  void update({
    required Object owner,
    Object? contentScope,
    required Map<FeatureId, FeatureSnapshot> snapshots,
    required int epoch,
    required int agenda,
    required bool active,
    required bool online,
    required bool blocked,
    required bool foreground,
    bool readDays = true,
    bool offline = false,
  }) {
    if (_disposed) return;
    final offlineChanged = offline != _offline;
    _offline = offline;
    final scheduleChanged = _updateScheduleSource();
    final newOwner = owner != _owner;
    final nextContentScope = contentScope ?? owner;
    final newContentScope = nextContentScope != _contentScope;
    final newEpoch = epoch != _epoch;
    final contentChanged = !_sameHomeInputs(_snapshots, snapshots);
    final signinChanged =
        snapshots[FeatureId.signin] != _snapshots[FeatureId.signin];
    final agendaChanged = agenda != _agenda;
    if (newOwner) {
      _generation++;
      _owner = owner;
      _contentScope = nextContentScope;
      _observedToday = homeDateKey(homeCampusTime(clock()));
      _cachedWeekTask = null;
      _cachedDayTasks.clear();
      _refresh = null;
      _supplementTasks.clear();
      _dayTasks.clear();
      if (newContentScope) {
        _supplements.clear();
        _supplementTimes.clear();
        _days.clear();
        _todos = const [];
        _projected = false;
      } else {
        // 同账号客户端恢复保留只读内容，旧客户端的签到操作立即撤销。
        _todos = _todos.map((todo) => todo.withoutSigninAction()).toList();
      }
      _projectionFailure = null;
      _projectionRetry?.cancel();
    }
    final resumed = active && !_active;
    final blockingChanged = blocked != _blocked;
    final unblocked = _blocked && !blocked;
    final ready = online && !_online;
    final daysReady = readDays && !_readDays;
    _readDays = readDays;
    _active = active;
    if (!active) {
      _todos = const [];
      _projected = false;
    }
    _online = online;
    if (blocked && !_blocked) {
      _todos = _todos.map((todo) => todo.withoutSigninAction()).toList();
    }
    _blocked = blocked;
    if (contentChanged) _snapshots = _copyHomeSnapshots(snapshots);
    if (newOwner || newEpoch) {
      _ygdkAutoRetriedForWeek = false;
      _recoveredWeekPending = false;
      _forceDayReads = _weeklySchedule ? _refresh != null : !newOwner;
      _epoch = epoch;
      // 新的一轮刷新重新核验展示日期；当前内容仍保留。
      _dayAttempts.clear();
      _supplementAttempts.clear();
    }
    if (foreground && active) {
      _timer ??= Timer.periodic(const Duration(minutes: 1), (_) => tick());
    } else {
      _timer?.cancel();
      _timer = null;
    }
    if (newOwner || resumed) _restoreWeek();
    if (_active &&
        _readDays &&
        (newOwner ||
            resumed ||
            newEpoch ||
            daysReady ||
            scheduleChanged ||
            contentChanged ||
            _cachedDayTasks.isEmpty)) {
      _restoreVisibleDay();
    }
    final projectionInputsChanged =
        newOwner || newEpoch || contentChanged || agendaChanged || resumed;
    if (projectionInputsChanged || unblocked) {
      _agenda = agenda;
      _dirtyProjection = true;
      // 其他来源重算不改变签到资格；读取范围或签到来源变化才撤销旧操作。
      if (newEpoch || signinChanged) _clearTodoSigninActions();
    }
    if (projectionInputsChanged ||
        blockingChanged ||
        ready ||
        daysReady ||
        offlineChanged ||
        scheduleChanged ||
        _canRefreshSchedule) {
      _state = _compose();
      _schedule();
    }
  }

  Map<FeatureId, FeatureSnapshot> _copyHomeSnapshots(
    Map<FeatureId, FeatureSnapshot> snapshots,
  ) => {
    for (final feature in _homeRelevantFeatures)
      if (snapshots[feature] case final snapshot?) feature: snapshot,
  };

  void _clearTodoSigninActions() {
    if (!_todos.any(
      (todo) => todo.signinAction != null || todo.signin != null,
    )) {
      return;
    }
    _todos = _todos
        .map(
          (todo) => todo.signinAction == null && todo.signin == null
              ? todo
              : todo.withoutSigninAction(),
        )
        .toList();
  }

  bool _updateScheduleSource() {
    final source = readScheduleSource?.call();
    final weekly = source?.weekly ?? false;
    final revision = source?.revision ?? 0;
    if (weekly == _weeklySchedule && revision == _scheduleRevision)
      return false;
    _weeklySchedule = weekly;
    _scheduleRevision = revision;
    _cachedDayTasks.clear();
    return true;
  }

  void setReminder(YgdkReminderSettings? value) {
    final next = value ?? const YgdkReminderSettings(enabled: false);
    if (_reminder.enabled == next.enabled &&
        _reminder.weekDoneKey == next.weekDoneKey &&
        _reminder.termDoneKey == next.termDoneKey)
      return;
    _reminder = next;
    _dirtyProjection = true;
    _schedule();
  }

  void tick() {
    if (_disposed || !_active) return;
    _now = clock();
    _dirtyProjection = true;
    _schedule();
  }

  void _schedule() {
    if (_scheduled || _disposed) return;
    _scheduled = true;
    scheduleBackground(() {
      _scheduled = false;
      if (_disposed) return;
      _now = clock();
      _inSchedule = true;
      try {
        if (_active && !_blocked) {
          _syncRecoveredWeekIfOnline();
          if (_canRefreshSchedule) {
            unawaited(_load(HomeSupplement.currentWeek, force: true));
          }
          if (_online) {
            for (final source in HomeSupplement.values) {
              if (!_supplementEnabled(source)) continue;
              if (_weeklySchedule && source == HomeSupplement.currentWeek) {
                continue;
              }
              if (_supplementAttempts.add(source)) unawaited(_load(source));
            }
          }
          if (_readDays) _restoreVisibleDay();
          if (_online && _readDays) {
            for (final date in _scheduleDates()) {
              if (_dayAttempts.add(date)) {
                unawaited(_loadDay(date, force: _forceDayReads));
              }
            }
          }
          if (_dirtyProjection && !_projecting) unawaited(_project());
        }
      } finally {
        _inSchedule = false;
      }
      _publish();
    });
  }

  HomeState _compose() {
    final sources = _sources();
    final schedule = _scheduleState();
    final dates = [
      for (final s in sources.values)
        if (s.status != FeatureLoadStatus.failure && s.updatedAt != null)
          s.updatedAt!,
      if (schedule.snapshot.status != FeatureLoadStatus.failure &&
          schedule.snapshot.updatedAt != null)
        schedule.snapshot.updatedAt!,
      if (_supplements[HomeSupplement.currentWeek]?.evidence?.fetchedAt
          case final at?)
        at,
    ];
    dates.sort();
    return HomeState(
      now: _now,
      offline: _offline,
      sources: sources,
      schedule: schedule,
      week: _supplements[HomeSupplement.currentWeek],
      todos: _todos,
      projected: _projected,
      projectionFailure: _projectionFailure,
      // 考试保留独立的来源状态，首页加载指示由其余来源决定。
      busy:
          sources.entries.any(
            (entry) =>
                entry.key != FeatureId.exam &&
                entry.value.status == FeatureLoadStatus.loading &&
                !entry.value.refining,
          ) ||
          _supplementTasks.isNotEmpty ||
          _dayTasks.containsKey(schedule.date),
      refining: sources.values.any((s) => s.refining),
      // 首页展示最近取得数据的时间，旧缓存与失败由界面单独提示。
      updatedAt: dates.lastOrNull,
    );
  }

  void _publish() {
    if (_disposed) return;
    final next = _compose();
    if (_sameHomeState(_state, next)) return;
    _state = next;
    changed();
  }

  Future<void> refresh() {
    if (_refresh case final pending?) return pending;
    final complete = Completer<void>();
    final generation = _generation;
    _refresh = complete.future;
    unawaited(() async {
      try {
        _dayAttempts.clear();
        _forceDayReads = true;
        final main = refreshMain();
        final checkedDays = <(int, String)>{};
        await Future.wait([
          main,
          _refreshVisibleDay(generation, checkedDays),
          for (final source in HomeSupplement.values)
            if (_supplementEnabled(source)) _report(_load(source, force: true)),
        ]);
        if (_disposed || generation != _generation || !_active) {
          complete.complete();
          return;
        }
        await _refreshVisibleDay(generation, checkedDays);
        await flushProjection();
        complete.complete();
      } on Object catch (error, stack) {
        complete.completeError(error, stack);
      } finally {
        if (identical(_refresh, complete.future)) {
          _refresh = null;
          if (_weeklySchedule) _forceDayReads = false;
        }
        _publish();
      }
    }());
    return complete.future;
  }

  Future<void> retry(FeatureId feature) async {
    switch (feature) {
      case FeatureId.bykc:
        await _report(_load(HomeSupplement.bykcChosen, force: true));
      case FeatureId.cgyy:
        await _report(_load(HomeSupplement.cgyyOrders, force: true));
      case FeatureId.schedule:
        final schedule = _scheduleState();
        await Future.wait([
          if (schedule.remote)
            _report(_loadDay(schedule.date, force: true))
          else
            retryMain(feature),
          if (_hasInvalidOrMissingWeek())
            _report(_load(HomeSupplement.currentWeek, force: true)),
        ]);
      default:
        await retryMain(feature);
    }
  }

  void syncRecoveredWeek() {
    if (_disposed ||
        !_active ||
        !_hasInvalidOrMissingWeek() ||
        _supplementTasks.containsKey(HomeSupplement.currentWeek)) {
      return;
    }
    // 教务页面关闭后，首页可从已更新的教学周缓存恢复。
    _recoveredWeekPending = true;
    _syncRecoveredWeekIfOnline();
  }

  void _syncRecoveredWeekIfOnline() {
    if (!_recoveredWeekPending || !_active || _blocked || !_online) return;
    _recoveredWeekPending = false;
    if (_hasInvalidOrMissingWeek() &&
        !_supplementTasks.containsKey(HomeSupplement.currentWeek)) {
      unawaited(_load(HomeSupplement.currentWeek));
    }
  }

  Future<void> _report(Future<UiError?> result) async {
    final error = await result;
    reportUserRejection?.call(error);
  }

  Future<void> flushProjection() => _flushProjection();

  void dispose() {
    _disposed = true;
    _generation++;
    _timer?.cancel();
    _projectionRetry?.cancel();
  }
}

const _homeRelevantFeatures = <FeatureId>[
  FeatureId.schedule,
  FeatureId.signin,
  FeatureId.spoc,
  FeatureId.judge,
  FeatureId.ygdk,
  FeatureId.exam,
  FeatureId.bykc,
  FeatureId.cgyy,
];

bool _sameHomeInputs(
  Map<FeatureId, FeatureSnapshot> current,
  Map<FeatureId, FeatureSnapshot> next,
) {
  for (final feature in _homeRelevantFeatures) {
    if (current[feature] != next[feature]) return false;
  }
  return true;
}

bool _sameHomeState(HomeState a, HomeState b) {
  if (a.offline != b.offline ||
      a.projected != b.projected ||
      a.busy != b.busy ||
      a.refining != b.refining ||
      a.projectionFailure != b.projectionFailure ||
      a.updatedAt != b.updatedAt ||
      !identical(a.week, b.week) ||
      a.schedule.date != b.schedule.date ||
      a.schedule.tomorrow != b.schedule.tomorrow ||
      a.schedule.remote != b.schedule.remote ||
      !_sameSnapshot(a.schedule.snapshot, b.schedule.snapshot) ||
      a.now.year != b.now.year ||
      a.now.month != b.now.month ||
      a.now.day != b.now.day ||
      a.now.hour != b.now.hour ||
      a.now.minute != b.now.minute) {
    return false;
  }
  if (a.sources.length != b.sources.length) return false;
  for (final entry in a.sources.entries) {
    final other = b.sources[entry.key];
    if (other == null || !_sameSnapshot(entry.value, other)) return false;
  }
  return _sameTodos(a.todos, b.todos);
}

bool _sameReadContext(FeatureReadContext? a, FeatureReadContext? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null) return false;
  return a.requestRevision == b.requestRevision && a.hasSameQuery(b.query);
}

bool _sameSnapshot(FeatureSnapshot a, FeatureSnapshot b) =>
    identical(a, b) ||
    (a.feature == b.feature &&
        a.status == b.status &&
        a.summary == b.summary &&
        a.overview == b.overview &&
        listEquals(a.details, b.details) &&
        a.error == b.error &&
        a.resolvedRoute == b.resolvedRoute &&
        a.pagination == b.pagination &&
        a.updatedAt == b.updatedAt &&
        _sameReadContext(a.readContext, b.readContext) &&
        a.evidence == b.evidence &&
        a.refining == b.refining);
