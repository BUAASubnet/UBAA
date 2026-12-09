import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/app/home.dart';
import 'package:ubaa_ui/src/features/signin/access.dart';
import 'package:ubaa_ui/src/write_callbacks.dart' show SigninCourseQrFetcher;

/// 首页纯展示夹具：由测试输入与投影回调直接构造 [HomeState]，不再依赖已移除的协调器。
class HomeHarness extends StatefulWidget {
  const HomeHarness({
    Key? key,
    required this.user,
    required this.snapshots,
    required this.onFeatureTap,
    required this.onRetryFeature,
    required this.onRefresh,
    required this.visible,
    required this.cacheEpoch,
    this.businessCacheEpoch = 0,
    required this.onTodoTap,
    this.onLoadSupplement,
    this.onLoadDaySchedule,
    this.onFetchSigninQr,
    this.reminderSettings,
    this.onObserveProgress,
    this.gradeScoreNotice,
    this.onCheckGradeUpdates,
    this.onOpenGradeNotice,
    this.onDismissGradeNotice,
    this.homeClock,
    this.onProjectTodos,
    this.onViewAllTodos,
    this.agendaEpoch = 0,
    this.recentFeatures = const [],
    this.onSyncStatus,
    this.onPullRefresh,
    this.deferSupplements = false,
  }) : viewKey = key;

  final Key? viewKey;
  final Clock? homeClock;
  final HomeTodoReader? onProjectTodos;
  final VoidCallback? onViewAllTodos;
  final int agendaEpoch;
  final List<FeatureId> recentFeatures;
  final void Function(bool busy, DateTime? updatedAt)? onSyncStatus;
  final Future<void> Function(Future<void> Function() refresh)? onPullRefresh;
  final bool deferSupplements;
  final GradeScoreNotice? gradeScoreNotice;
  final Future<void> Function()? onCheckGradeUpdates;
  final VoidCallback? onOpenGradeNotice, onDismissGradeNotice;
  final UserSummary? user;
  final Map<FeatureId, FeatureSnapshot> snapshots;
  final ValueChanged<FeatureId> onFeatureTap;
  final Future<void> Function(FeatureId) onRetryFeature;
  final Future<void> Function() onRefresh;
  final bool visible;
  final int cacheEpoch;
  final int businessCacheEpoch;
  final ValueChanged<HomeTodo> onTodoTap;
  final SigninCourseQrFetcher? onFetchSigninQr;
  final Future<FeatureResult> Function(HomeSupplement, bool)? onLoadSupplement;
  final Future<FeatureResult> Function(String, bool)? onLoadDaySchedule;
  final YgdkReminderSettings? reminderSettings;
  final void Function(WeekPresentation, YgdkOverview)? onObserveProgress;

  @override
  State<HomeHarness> createState() => _HomeHarnessState();
}

class _HomeHarnessState extends State<HomeHarness> {
  late HomeState _state;
  int _generation = 0;
  Timer? _minuteTimer;

  @override
  void initState() {
    super.initState();
    _minuteTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(_recompute);
    });
    _recompute();
  }

  @override
  void dispose() {
    _minuteTimer?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant HomeHarness oldWidget) {
    super.didUpdateWidget(oldWidget);
    _recompute();
  }

  String _formatDate(DateTime dt) {
    final c = homeCampusTime(dt);
    return '${c.year.toString().padLeft(4, '0')}-'
        '${c.month.toString().padLeft(2, '0')}-'
        '${c.day.toString().padLeft(2, '0')}';
  }

  DateTime? _latestUpdatedAt(Iterable<FeatureSnapshot> items) {
    DateTime? latest;
    for (final s in items) {
      final t = s.updatedAt;
      if (t != null && (latest == null || t.isAfter(latest))) {
        latest = t;
      }
    }
    return latest;
  }

  void _recompute() {
    final now = (widget.homeClock ?? clock).now();
    final date = _formatDate(now);
    final scheduleSnapshot =
        widget.snapshots[FeatureId.schedule] ??
        FeatureSnapshot(
          feature: FeatureId.schedule,
          status: FeatureLoadStatus.loading,
        );
    final busy = widget.snapshots.values.any(
      (s) => s.status == FeatureLoadStatus.loading,
    );
    final previousProjected = _generation > 0 && _state.projected;
    _state = HomeState(
      now: now,
      sources: widget.snapshots,
      schedule: HomeScheduleState(date: date, snapshot: scheduleSnapshot),
      week: _generation > 0 ? _state.week : null,
      todos: _generation > 0 ? _state.todos : const [],
      projected: previousProjected || widget.onProjectTodos == null,
      busy: busy,
      updatedAt: _latestUpdatedAt(widget.snapshots.values),
    );
    widget.onSyncStatus?.call(_state.busy, _state.updatedAt);
    final token = ++_generation;
    if (widget.onProjectTodos != null ||
        (widget.onLoadSupplement != null && !widget.deferSupplements)) {
      unawaited(_resolveAsync(token, now, date, scheduleSnapshot, busy));
    }
  }

  Future<void> _resolveAsync(
    int token,
    DateTime now,
    String date,
    FeatureSnapshot scheduleSnapshot,
    bool busy,
  ) async {
    FeatureResult? week = _state.week;
    if (widget.onLoadSupplement != null && !widget.deferSupplements) {
      try {
        week = await widget.onLoadSupplement!(
          HomeSupplement.currentWeek,
          false,
        );
      } catch (_) {}
    }
    HomeTodoProjection? projection;
    Object? failure;
    var superseded = false;
    if (widget.onProjectTodos != null) {
      try {
        projection = await widget.onProjectTodos!(
          HomeTodoRequest(
            snapshots: widget.snapshots,
            now: now,
            accountId: widget.user?.username,
            currentWeek: week?.details
                .map((d) => d.presentation)
                .whereType<WeekPresentation>()
                .firstOrNull,
            reminder: widget.reminderSettings ?? const YgdkReminderSettings(),
          ),
        );
      } on AgendaException catch (e) {
        if (e.failure == AgendaFailure.superseded) {
          superseded = true;
        } else {
          failure = e;
        }
      } catch (e) {
        failure = e;
      }
    }
    if (!mounted || token != _generation) return;
    if (superseded) {
      Future<void>.delayed(const Duration(milliseconds: 250), () {
        if (!mounted || token != _generation) return;
        unawaited(_resolveAsync(token, now, date, scheduleSnapshot, busy));
      });
      return;
    }
    setState(() {
      _state = HomeState(
        now: now,
        sources: widget.snapshots,
        schedule: HomeScheduleState(date: date, snapshot: scheduleSnapshot),
        week: week,
        todos: projection?.todos ?? _state.todos,
        projected: widget.onProjectTodos == null || projection != null,
        projectionFailure: failure,
        busy: busy,
        updatedAt: _latestUpdatedAt(widget.snapshots.values),
      );
      widget.onSyncStatus?.call(_state.busy, _state.updatedAt);
    });
  }

  @override
  Widget build(BuildContext context) => HomeView(
    key: widget.viewKey,
    state: _state,
    onFeatureTap: widget.onFeatureTap,
    onRetryFeature: widget.onRetryFeature,
    onRefresh: () async {
      await widget.onRefresh();
      _recompute();
    },
    visible: widget.visible,
    onTodoTap: widget.onTodoTap,
    signinAccess: SigninDetailAccess(fetchQr: widget.onFetchSigninQr),
    onObserveProgress: widget.onObserveProgress,
    gradeScoreNotice: widget.gradeScoreNotice,
    onOpenGradeNotice: widget.onOpenGradeNotice,
    onDismissGradeNotice: widget.onDismissGradeNotice,
    homeClock: widget.homeClock,
    onViewAllTodos: widget.onViewAllTodos,
    recentFeatures: widget.recentFeatures,
    onPullRefresh: widget.onPullRefresh,
  );
}
