import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ubaa_app.dart' show ResourceStore;
import 'package:ubaa_app/src/ui/app/home.dart';
import 'package:ubaa_app/src/ui/write_callbacks.dart'
    show SigninCourseQrFetcher;
import 'home_shell_harness.dart' show HomeProjectionController;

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
    this.store,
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
  final ResourceStore? store;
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
  late final _controller = HomeProjectionController(
    homeClock: () => widget.homeClock,
    snapshots: () => widget.snapshots,
    accountId: () => widget.user?.username,
    reader: () => widget.onProjectTodos,
    loadSupplement: () => widget.onLoadSupplement,
    reminder: () => widget.reminderSettings ?? const YgdkReminderSettings(),
    store: () => widget.store,
    deferSupplements: widget.deferSupplements,
    retrySuperseded: true,
    onSyncStatus: (busy, updatedAt) =>
        widget.onSyncStatus?.call(busy, updatedAt),
    isActive: () => mounted,
    applyState: setState,
  );

  @override
  void initState() {
    super.initState();
    _controller.start();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant HomeHarness oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.recompute();
  }

  @override
  Widget build(BuildContext context) => HomeView(
    key: widget.viewKey,
    state: _controller.state!,
    onFeatureTap: widget.onFeatureTap,
    onRetryFeature: widget.onRetryFeature,
    onRefresh: () async {
      await widget.onRefresh();
      _controller.recompute();
    },
    visible: widget.visible,
    onTodoTap: widget.onTodoTap,
    signin: (
      fetchQr: widget.onFetchSigninQr,
      checkStatus: null,
      scan: null,
      saveQr: null,
    ),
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
