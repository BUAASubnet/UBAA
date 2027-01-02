import 'dart:async';
import 'package:clock/clock.dart';
import 'navigation/shell_utility.dart' show ShellUtility;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/theme.dart';
import '../write_callbacks.dart' show SigninCallbacks, emptySigninCallbacks;
import '../common/error_card.dart'
    show UiDiagnosticsScope, uiErrorDetailsAction;
import '../common/section.dart';
import '../features/coursework/assignment_filters.dart'
    show AssignmentListFilters;
import '../features/coursework/signin_qr_sheet.dart' show showSigninQrSheet;
import '../features/home/schedule.dart';
import '../features/home/shell_helpers.dart' show showHomeSyncDetails;
import '../features/home/shortcuts.dart';
import '../features/home/todo_card.dart';

export '../features/home/shortcuts.dart' show uiQuickEntryLabel;
import '../features/home/todo_grid.dart';
import '../shared/loading.dart' show LoadingPlaceholder;
import '../features/grades/notice.dart' show GradeScoreBanner;
import '../features/assistant/controls.dart' show AssistantControls;
import '../features/cloud_sync/format.dart'
    show CloudSyncRestoreBanner, CloudSyncWeakBanner;
import '../features/cloud_sync/scope.dart' show CloudSyncScope;
import '../settings/notifications_page.dart' show NotificationsSettingsPage;
import '../../services/cloud_sync.dart' show CloudSyncService;
import 'account/account_scope.dart' show AccountScopeScope;
import 'app_service/notices.dart' show AppServiceNoticeList, AppServiceNotices;
import '../shared/feature_catalog.dart' show UiDestination, uiFeatureIcon;
import '../shared/refresh.dart' show PullToRefresh;

class HomeView extends StatefulWidget {
  const HomeView({
    super.key,
    required this.state,
    required this.onFeatureTap,
    required this.onRetryFeature,
    required this.onRefresh,
    required this.visible,
    required this.onTodoTap,
    this.onVisibilityChanged,
    this.signin = emptySigninCallbacks,
    this.onObserveProgress,
    this.gradeScoreNotice,
    this.onOpenGradeNotice,
    this.onDismissGradeNotice,
    this.appNotices,
    this.homeClock,
    this.onViewAllTodos,
    this.recentFeatures = const [],
    this.ygdkReminderEnabled = true,
    this.shortcuts,
    this.onPullRefresh,
    this.cloudSync,
    this.onOpenCloudSync,
    this.notifications,
    this.mailBound,
  });
  final HomeState state;
  final ValueChanged<bool>? onVisibilityChanged;
  final ValueChanged<FeatureId> onFeatureTap;
  final Future<void> Function(FeatureId) onRetryFeature;
  final Future<void> Function() onRefresh;
  final bool visible;
  final ValueChanged<HomeTodo> onTodoTap;
  final SigninCallbacks signin;
  final void Function(Week, YgdkOverview)? onObserveProgress;
  final GradeScoreNotice? gradeScoreNotice;
  final VoidCallback? onOpenGradeNotice, onDismissGradeNotice, onViewAllTodos;

  /// 应用服务的更新与公告横幅，排在首页最前。
  final AppServiceNotices? appNotices;
  final Clock? homeClock;
  final List<FeatureId> recentFeatures;
  final bool ygdkReminderEnabled;
  final ({
    String? savedRaw,
    List<HomeShortcutItem> available,
    ValueChanged<String> onSaveRaw,
  })?
  shortcuts;
  final Future<void> Function(Future<void> Function() refresh)? onPullRefresh;
  final CloudSyncService? cloudSync;
  final VoidCallback? onOpenCloudSync;
  final NotificationAccess? notifications;
  final ValueListenable<bool>? mailBound;
  @override
  State<HomeView> createState() => HomeViewState();
}

class HomeViewState extends State<HomeView> {
  void _reportVisibility() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) widget.onVisibilityChanged?.call(widget.visible);
  });
  @override
  void initState() {
    super.initState();
    _reportVisibility();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _observeProgress();
  }

  @override
  void didUpdateWidget(covariant HomeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible != widget.visible) {
      _reportVisibility();
      if (widget.visible) _lastObservedProgress = null;
    }
    if (oldWidget.onObserveProgress != widget.onObserveProgress) {
      _lastObservedProgress = null;
    }
    _observeProgress();
  }

  Future<void> refresh() => widget.onRefresh();
  DateTime get _now => widget.state.now;
  bool _signinQrOpen = false;
  String? _refreshingSignin;
  (Week, YgdkOverview)? _lastObservedProgress;
  bool _todosExpanded = false;
  bool _cloudSyncBannerDismissed = false;
  bool _autoDismissedPerm = false;
  bool _autoDismissedSync = false;

  Future<void> _openSigninQr(HomeTodo item) async {
    if (_signinQrOpen || !widget.visible) return;
    final now = homeCampusTime((widget.homeClock ?? clock).now());
    if (homeDateKey(now) != homeDateKey(homeCampusTime(_now))) {
      await _refreshSignin(item);
      return;
    }
    final course = item.signin;
    final fetch = widget.signin.fetchQr;
    if (course == null || fetch == null) return;
    final phase = signinPhase(course, now);
    if (!phase.canOpenQr) return;
    final target = course.normalizedSigninTarget!;
    final check = phase.isCompleted ? null : widget.signin.checkStatus;
    _signinQrOpen = true;
    try {
      await showSigninQrSheet(
        context,
        courseTitle: item.title,
        fetch: (offset) => fetch(target, offset),
        save: widget.signin.saveQr,
        closeWhenSigned: check == null ? null : () => check(target),
      );
    } finally {
      _signinQrOpen = false;
    }
  }

  Future<ActionResult?> _scanSignin(
    HomeTodo item,
    Future<bool> Function() confirmMismatch,
  ) async {
    final scan = widget.signin.scan;
    final course = item.signin;
    final now = homeCampusTime((widget.homeClock ?? clock).now());
    if (!widget.visible ||
        scan == null ||
        course == null ||
        homeDateKey(now) != homeDateKey(homeCampusTime(_now)) ||
        signinPhase(course, now) != SigninPhase.open) {
      return null;
    }
    return scan(course.normalizedSigninTarget!, confirmMismatch);
  }

  Future<void> _refreshSignin(HomeTodo item) async {
    if (_refreshingSignin != null) return;
    setState(() => _refreshingSignin = item.id);
    try {
      await widget.onRetryFeature(FeatureId.signin);
    } finally {
      if (mounted) setState(() => _refreshingSignin = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final campusNow = homeCampusTime(_now);
    final sources = widget.state.sourceSlots;

    final scope = AccountScopeScope.effectiveScopeOf(context);
    final courseSection = HomeScheduleSection(
      state: widget.state.schedule,
      weeks: widget.state.scheduleWeeks?.data?.data ?? const <Week>[],
      now: campusNow,
      onRetry: () => widget.onRetryFeature(FeatureId.schedule),
      onOpenSchedule: () => widget.onFeatureTap(FeatureId.schedule),
    );
    // 最近使用不足四个时用常用功能补齐，入口位置保持稳定。
    final quickEntries = _buildQuickEntries(context, scope);
    final tasks = widget.state.todos
        .where(
          (task) =>
              featureAudience(task.feature).matches(scope) &&
              !(task.feature == FeatureId.ygdk && !widget.ygdkReminderEnabled),
        )
        .toList(growable: false);
    final preview = _todoPreview(tasks, campusNow);
    return PullToRefresh(
      onRefresh: () => widget.onPullRefresh?.call(refresh) ?? refresh(),
      child: ListView(
        key: const ValueKey('home-scroll'),
        padding: UbaaTheme.pageInsets(context, top: 8),
        children: [
          ..._buildNotices(),
          LayoutBuilder(
            builder: (layoutContext, constraints) =>
                constraints.maxWidth >=
                    MediaQuery.textScalerOf(layoutContext).scale(840)
                // 桌面宽度下课表与待办并排，减少整页只占上半屏的空白。
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        flex: 5,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            courseSection,
                            const SizedBox(height: 12),
                            quickEntries,
                          ],
                        ),
                      ),
                      const SizedBox(width: 24),
                      Expanded(
                        flex: 6,
                        child: _buildTodos(
                          context,
                          campusNow,
                          sources,
                          tasks,
                          preview,
                          6,
                        ),
                      ),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      courseSection,
                      const SizedBox(height: 4),
                      quickEntries,
                      const SizedBox(height: 24),
                      _buildTodos(
                        context,
                        campusNow,
                        sources,
                        tasks,
                        preview,
                        4,
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickEntries(BuildContext context, AccountScope scope) {
    final shortcuts = widget.shortcuts;
    final quick = shortcuts != null
        ? resolveHomeShortcuts(
            savedRaw: shortcuts.savedRaw,
            scope: scope,
            available: shortcuts.available,
          )
        : [
            for (final feature in const [
              FeatureId.schedule,
              FeatureId.bykc,
              FeatureId.classroom,
              FeatureId.grades,
              FeatureId.exam,
            ])
              if (featureAudience(feature).matches(scope))
                HomeShortcutItem(
                  id: feature.name,
                  title: feature.title,
                  shortTitle: uiQuickEntryLabel(feature),
                  icon: uiFeatureIcon(feature),
                  onTap: () => widget.onFeatureTap(feature),
                ),
          ].take(4).toList();
    return _QuickEntries(
      items: quick,
      onCustomize: shortcuts == null
          ? null
          : () => showHomeShortcutsSheet(
              context,
              available: shortcuts.available,
              selectedIds: [for (final item in quick) item.id],
              onSaveRaw: shortcuts.onSaveRaw,
            ),
    );
  }

  List<Widget> _buildNotices() => [
    if (widget.appNotices case final notices? when !notices.isEmpty)
      AppServiceNoticeList(notices: notices),
    if (!_cloudSyncBannerDismissed)
      if ((widget.cloudSync ?? CloudSyncScope.maybeOf(context))
          case final sync?)
        ValueListenableBuilder<CloudSyncSnapshot>(
          valueListenable: sync,
          builder: (context, snapshot, _) {
            final show =
                !snapshot.masterEnabled &&
                snapshot.detectedCloudPresence?.hasAnyData == true;
            if (!show) return const SizedBox.shrink();
            return CloudSyncRestoreBanner(
              onRestore: () {
                if (widget.onOpenCloudSync case final open?) {
                  open();
                } else {
                  unawaited(CloudSyncScope.openPage(context, service: sync));
                }
              },
              onDismiss: () => setState(() => _cloudSyncBannerDismissed = true),
            );
          },
        ),
    if (widget.gradeScoreNotice case final notice?) ...[
      GradeScoreBanner(
        notice: notice,
        onOpen: widget.onOpenGradeNotice,
        onDismiss: widget.onDismissGradeNotice,
      ),
      const SizedBox(height: 12),
    ],
    _buildOnboardingBanner(context),
    if (widget.state.sourceSlots.values.any(
      (s) => !s.isBusy && s.data?.evidence?.cacheFailure == CacheError.capacity,
    ))
      const Padding(
        padding: EdgeInsets.only(bottom: 12),
        child: Text('手机存储空间不足，本次内容未能保存。'),
      ),
  ];

  Widget _buildOnboardingBanner(BuildContext context) {
    final notify = widget.notifications;
    final sync = widget.cloudSync ?? CloudSyncScope.maybeOf(context);
    final mailBound = widget.mailBound;
    final listenables = <Listenable>[?notify?.state, ?sync, ?mailBound];
    if (listenables.isEmpty || notify == null) return const SizedBox.shrink();

    void openCloudSync() {
      if (sync == null) return;
      if (widget.onOpenCloudSync case final open?) {
        open();
      } else {
        unawaited(CloudSyncScope.openPage(context, service: sync));
      }
    }

    return ListenableBuilder(
      listenable: Listenable.merge(listenables),
      builder: (context, _) {
        final state = notify.state.value;
        final hints = state.onboardingHints;
        if (hints == null || state.ephemeralDisabled) {
          return const SizedBox.shrink();
        }
        if (!_autoDismissedPerm &&
            !hints.notifPermissionDismissed &&
            state.supportedOnPlatform &&
            state.capabilities.permissionGranted) {
          _autoDismissedPerm = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) unawaited(notify.dismissNotifPermission());
          });
        }
        final snapshot = sync?.value;
        if (!_autoDismissedSync &&
            !hints.cloudSyncNudgeDismissed &&
            snapshot != null &&
            snapshot.masterEnabled) {
          _autoDismissedSync = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) unawaited(notify.dismissCloudSyncNudge());
          });
        }

        final showPermission =
            !hints.notifPermissionDismissed &&
            state.supportedOnPlatform &&
            !state.capabilityProbeFailed &&
            state.enabled &&
            !state.capabilities.permissionGranted &&
            widget.state.schedule.slot.hasData;
        if (showPermission) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: CloudSyncWeakBanner(
              key: const ValueKey('home-notif-permission-banner'),
              icon: Icons.notifications_none_outlined,
              message: '开启通知权限，上课、邮件与成绩动态准时提醒',
              actionLabel: '开启',
              dismissKey: const ValueKey('home-notif-permission-dismiss'),
              onDismiss: () => unawaited(notify.dismissNotifPermission()),
              onTap: () {
                if (state.capabilities.permissionStatus ==
                    NotificationPermissionStatus.notDetermined) {
                  unawaited(notify.requestPermission());
                } else {
                  unawaited(
                    Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            NotificationsSettingsPage(access: notify),
                      ),
                    ),
                  );
                }
              },
            ),
          );
        }

        final hasCustomAgenda = widget.state.todos.any((t) => t.local);
        final hasMailBinding = mailBound?.value ?? false;
        final hasAiProfile =
            AssistantControls.maybeOf(context)?.enabled ?? false;
        final showCloudNudge =
            !hints.cloudSyncNudgeDismissed &&
            sync != null &&
            snapshot != null &&
            !snapshot.masterEnabled &&
            snapshot.detectedCloudPresence?.hasAnyData != true &&
            (hasCustomAgenda || hasMailBinding || hasAiProfile);
        if (showCloudNudge) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: CloudSyncWeakBanner(
              key: const ValueKey('home-cloud-sync-nudge-banner'),
              icon: Icons.cloud_outlined,
              message: '开启北航云盘同步，换设备也能保留日程、邮箱与 AI 配置',
              actionLabel: '了解同步',
              dismissKey: const ValueKey('home-cloud-sync-nudge-dismiss'),
              onDismiss: () => unawaited(notify.dismissCloudSyncNudge()),
              onTap: openCloudSync,
            ),
          );
        }
        return const SizedBox.shrink();
      },
    );
  }

  void _observeProgress() {
    final scope = AccountScopeScope.effectiveScopeOf(context);
    if (!featureAudience(FeatureId.ygdk).matches(scope)) return;
    final weeks =
        widget.state.scheduleWeeks?.data?.data
            .where((w) => w.curWeek)
            .toList(growable: false) ??
        const <Week>[];
    final week = weeks.length == 1 ? weeks.single : null;
    final ygdk = widget.state.ygdk;
    final ygdkResult = ygdk?.data;
    if (widget.visible &&
        week != null &&
        ygdk != null &&
        !ygdk.isBusy &&
        !ygdk.stale &&
        ygdk.issue == null &&
        ygdkResult != null &&
        ygdkResult.partialError == null) {
      final overview = ygdkResult.data;
      final prev = _lastObservedProgress;
      if (prev != null &&
          identical(prev.$1, week) &&
          identical(prev.$2, overview)) {
        return;
      }
      _lastObservedProgress = (week, overview);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.visible)
          widget.onObserveProgress?.call(week, overview);
      });
    }
  }

  List<(HomeTodo, int)> _todoPreview(List<HomeTodo> tasks, DateTime campusNow) {
    // 一周后才截止的同课程待办只保留最早一项，其余合并提示。
    final preview = <(HomeTodo, int)>[];
    final farGroups = <(FeatureId, String), int>{};
    for (final task in tasks) {
      final deadline = task.deadline;
      final course = task.subtitle.trim();
      if (deadline == null ||
          course.isEmpty ||
          deadline.difference(campusNow) < const Duration(days: 7)) {
        preview.add((task, 0));
        continue;
      }
      final key = (task.feature, course);
      if (farGroups[key] case final index?) {
        preview[index] = (preview[index].$1, preview[index].$2 + 1);
      } else {
        farGroups[key] = preview.length;
        preview.add((task, 0));
      }
    }
    return preview;
  }

  Widget _buildTodos(
    BuildContext context,
    DateTime campusNow,
    Map<FeatureId, SlotState<ReadResult<dynamic>>> sources,
    List<HomeTodo> tasks,
    List<(HomeTodo, int)> preview,
    int limit,
  ) {
    final scope = AccountScopeScope.effectiveScopeOf(context);
    final features = const [
      FeatureId.bykc,
      FeatureId.spoc,
      FeatureId.judge,
      FeatureId.cgyy,
      FeatureId.signin,
      FeatureId.ygdk,
      FeatureId.exam,
    ].where((f) => featureAudience(f).matches(scope)).toList(growable: false);
    final hasFailed =
        widget.state.projectionFailure != null ||
        features.any((feature) {
          final s = sources[feature];
          return s != null &&
              (s.issue != null || (!s.isBusy && s.data?.partialError != null));
        });
    final login = UiDiagnosticsScope.of(context)?.onLogin;
    final projection = widget.state.projectionFailure;
    final distinctIssues = <String, UiError>{
      for (final feature in features)
        if (sources[feature] case final s?)
          if (s.issue ?? (s.isBusy ? null : s.data?.partialError)
              case final err?)
            if (uiErrorDetailsAction(context, err) != null &&
                err.issueId != null)
              err.issueId!: err,
      if (projection is UiError &&
          uiErrorDetailsAction(context, projection) != null &&
          projection.issueId != null)
        projection.issueId!: projection,
    };
    final VoidCallback? todoErrorDetails = switch (distinctIssues.length) {
      0 => null,
      1 => uiErrorDetailsAction(context, distinctIssues.values.single),
      _ => () => showHomeSyncDetails(
        context,
        widget.state,
        retrySource: widget.onRetryFeature,
      ),
    };
    final needsLogin =
        login != null &&
        ((projection is UiError && projection.action == UiErrorAction.login) ||
            features.any((feature) {
              final s = sources[feature];
              if (s == null) return false;
              final issue = s.issue ?? (s.isBusy ? null : s.data?.partialError);
              return issue?.action == UiErrorAction.login;
            }));
    final retryLabel = needsLogin ? '重新登录' : '重试';
    final VoidCallback retryAction = needsLogin
        ? () => login(context)
        : widget.onRefresh;
    final loading =
        !widget.state.hasCachedTodos &&
        features.any((feature) => sources[feature]?.isBusy ?? false);
    final showingTodoSkeleton =
        tasks.isEmpty && (!widget.state.projected || loading);
    final judgeSlot = sources[FeatureId.judge];
    final judgeRefining =
        !widget.state.offline &&
        judgeSlot != null &&
        judgeSlot.activity == SyncActivity.silentRevalidating &&
        judgeSlot.hasData;
    final showJudgeRefiningBar =
        judgeRefining &&
        !showingTodoSkeleton &&
        !widget.state.schedule.needsPlaceholder;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 与课表同一分节标题；刷新状态统一显示在标题栏右侧，渐进更新条叠入底部留白不推移待办。
        Stack(
          children: [
            UiSectionHeader(
              title: '待办',
              trailing: widget.onViewAllTodos != null && tasks.isNotEmpty
                  ? TextButton.icon(
                      key: const ValueKey('home-todos-agenda'),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: const Size(0, 36),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: widget.onViewAllTodos,
                      iconAlignment: IconAlignment.end,
                      icon: const Icon(Icons.chevron_right, size: 18),
                      label: const Text('去日程'),
                    )
                  : null,
            ),
            if (showJudgeRefiningBar)
              const Positioned(
                left: 0,
                right: 0,
                bottom: 4,
                child: LoadingPlaceholder(
                  key: ValueKey('home-todos-refining'),
                  compact: true,
                  padding: EdgeInsets.zero,
                ),
              ),
          ],
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          alignment: Alignment.topCenter,
          child: _buildTodoBody(
            campusNow: campusNow,
            tasks: tasks,
            preview: preview,
            limit: limit,
            loading: loading,
            hasFailed: hasFailed,
            retryLabel: retryLabel,
            onRetryAction: retryAction,
            onErrorDetails: todoErrorDetails,
          ),
        ),
        if (hasFailed && (tasks.isNotEmpty || _hasConfirmedEmptyCache))
          Row(
            children: [
              const Expanded(child: Text('部分待办暂时无法刷新。')),
              if (todoErrorDetails != null)
                TextButton(
                  onPressed: todoErrorDetails,
                  child: const Text('错误详情'),
                ),
              TextButton(onPressed: retryAction, child: Text(retryLabel)),
            ],
          ),
      ],
    );
  }

  bool get _hasConfirmedEmptyCache =>
      widget.state.hasCachedTodos && widget.state.todos.isEmpty;

  Widget _buildTodoBody({
    required DateTime campusNow,
    required List<HomeTodo> tasks,
    required List<(HomeTodo, int)> preview,
    required int limit,
    required bool loading,
    required bool hasFailed,
    required String retryLabel,
    required VoidCallback onRetryAction,
    required VoidCallback? onErrorDetails,
  }) {
    if (tasks.isNotEmpty) {
      return _buildTodoList(tasks, preview, limit, campusNow);
    }
    if (!widget.state.projected || loading) {
      return const LoadingPlaceholder(
        key: ValueKey('home-todos-skeleton'),
        compact: true,
      );
    }
    if (hasFailed && !_hasConfirmedEmptyCache) {
      return Card(
        key: const ValueKey('home-todos-failed'),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              const Expanded(child: Text('部分待办来源加载失败，暂时无法确认待办列表。')),
              if (onErrorDetails != null)
                TextButton(
                  onPressed: onErrorDetails,
                  child: const Text('错误详情'),
                ),
              TextButton(onPressed: onRetryAction, child: Text(retryLabel)),
            ],
          ),
        ),
      );
    }
    return const Card(
      key: ValueKey('home-todos-empty'),
      child: Padding(padding: EdgeInsets.all(16), child: Text('当前没有待办')),
    );
  }

  Widget _buildTodoList(
    List<HomeTodo> tasks,
    List<(HomeTodo, int)> preview,
    int limit,
    DateTime campusNow,
  ) {
    final visiblePreview = preview.take(limit).toList(growable: false);
    final hiddenCount = tasks.length - visiblePreview.length;
    final expanded = _todosExpanded && hiddenCount > 0;
    final shown = expanded
        ? [for (final task in tasks) (task, 0)]
        : visiblePreview;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        HomeTodoGrid(
          key: const ValueKey('home-todos'),
          children: [
            for (final (task, more) in shown)
              HomeTodoCard(
                key: ValueKey(task.id),
                item: task,
                moreCount: more,
                now: campusNow,
                onTap: () => widget.onTodoTap(task),
                refreshingSignin: _refreshingSignin == task.id,
                onOpenSigninQr: widget.signin.fetchQr != null
                    ? () => _openSigninQr(task)
                    : null,
                onScanSignin: widget.signin.scan == null
                    ? null
                    : (confirmMismatch) => _scanSignin(task, confirmMismatch),
                onRefreshSignin: _refreshingSignin == null
                    ? () => _refreshSignin(task)
                    : null,
              ),
          ],
        ),
        if (hiddenCount > 0) ...[
          const SizedBox(height: 8),
          HomeTodoExpandButton(
            key: const ValueKey('home-todos-toggle'),
            expanded: expanded,
            hiddenCount: hiddenCount,
            onPressed: () => setState(() => _todosExpanded = !expanded),
          ),
        ],
      ],
    );
  }
}

/// 构建“校园”顶层分页网格，按当前账号作用域过滤功能与校园服务。
Widget uiBuildCampusTab({
  required AccountScope scope,
  required HomeState? homeState,
  required ValueChanged<FeatureId> onFeatureTap,
  required ValueChanged<ShellUtility> onOpenUtility,
  required ({
    bool cloudPrint,
    bool dormitory,
    bool finance,
    bool healthCloud,
    bool repair,
  })
  services,
}) => FeatureGridView(
  utilities: ShellUtility.visibleCampusServices(
    scope: scope,
    cloudPrint: services.cloudPrint,
    dormitory: services.dormitory,
    finance: services.finance,
    healthCloud: services.healthCloud,
    repair: services.repair,
  ),
  onOpenUtility: onOpenUtility,
  features: UiDestination.campus.features
      .where((feature) => featureAudience(feature).matches(scope))
      .toList(growable: false),
  homeState: homeState,
  onFeatureTap: onFeatureTap,
);

class FeatureGridView extends StatelessWidget {
  const FeatureGridView({
    required this.onFeatureTap,
    required this.features,
    this.homeState,
    this.utilities = const [],
    this.onOpenUtility,
  });
  final ValueChanged<FeatureId> onFeatureTap;
  final List<FeatureId> features;

  /// 首页已读到的课表与待办；有内容时入口副标题显示实时摘要，否则显示功能说明。
  final HomeState? homeState;
  final List<ShellUtility> utilities;
  final ValueChanged<ShellUtility>? onOpenUtility;

  @override
  Widget build(BuildContext context) => CustomScrollView(
    slivers: [
      SliverPadding(
        padding: UbaaTheme.pageInsets(context, top: 8),
        sliver: SliverToBoxAdapter(child: _grid()),
      ),
    ],
  );

  /// SPOC 使用默认列表数量，其他入口使用首页课程或待办数量。
  String? _live(FeatureId feature) {
    if (feature == FeatureId.spoc) {
      final assignments = homeState?.spocAssignments?.data?.data.assignments;
      if (assignments == null) return null;
      final count = const AssignmentListFilters(
        isSpoc: true,
      ).applySpoc(assignments, '').length;
      return count == 0 ? null : '$count 项作业待交';
    }
    final state = homeState;
    if (state == null) return null;
    if (feature == FeatureId.schedule) {
      final schedule = state.schedule;
      final count = schedule.slot.data?.data.classes.length ?? 0;
      if (count == 0) return null;
      return '${schedule.tomorrow ? '明天' : '今天'} $count 节课';
    }
    final count = state.todos.where((todo) => todo.feature == feature).length;
    if (count == 0) return null;
    return switch (feature) {
      FeatureId.judge => '$count 项作业待交',
      FeatureId.exam => '近期 $count 场考试',
      _ => '$count 项待办',
    };
  }

  Widget _entryItem({
    required String title,
    required IconData icon,
    required String subtitle,
    required VoidCallback onTap,
  }) => Semantics(
    container: true,
    button: true,
    excludeSemantics: true,
    onTap: onTap,
    label: '$title：$subtitle。点击查看详情',
    child: UiEntryCard(
      title: title,
      icon: icon,
      subtitle: subtitle,
      onTap: onTap,
    ),
  );

  Widget _grid() {
    final openUtility = onOpenUtility;
    return UiEntryList(
      children: [
        if (openUtility != null)
          for (final utility in utilities)
            if (utility.campusEntry case final entry?
                when entry.campusAfterFeature == null)
              _entryItem(
                title: utility.title,
                icon: entry.icon,
                subtitle: entry.description,
                onTap: () => openUtility(utility),
              ),
        for (final feature in features) ...[
          _entryItem(
            title: feature.title,
            icon: uiFeatureIcon(feature),
            subtitle: _live(feature) ?? feature.description,
            onTap: () => onFeatureTap(feature),
          ),
          if (openUtility != null)
            for (final utility in utilities)
              if (utility.campusEntry case final entry?
                  when entry.campusAfterFeature == feature)
                _entryItem(
                  title: utility.title,
                  icon: entry.icon,
                  subtitle: entry.description,
                  onTap: () => openUtility(utility),
                ),
        ],
      ],
    );
  }
}

/// 快捷入口：今日课表与待办之间的一行固定入口，支持用户按偏好自定义。
class _QuickEntries extends StatelessWidget {
  const _QuickEntries({required this.items, this.onCustomize});
  final List<HomeShortcutItem> items;
  final VoidCallback? onCustomize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final item in items)
          Expanded(
            child: InkWell(
              key: ValueKey('recent-${item.id}'),
              borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
              onTap: item.onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
                child: Column(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(
                          UbaaTheme.controlRadius,
                        ),
                      ),
                      child: Icon(item.icon, size: 22, color: scheme.primary),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      item.shortTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: scheme.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        for (var i = items.length; i < 4; i++) const Spacer(),
        if (onCustomize != null)
          SizedBox(
            width: 36,
            height: 68,
            child: IconButton(
              tooltip: '自定义快捷入口',
              padding: EdgeInsets.zero,
              icon: Icon(
                Icons.tune_outlined,
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
              onPressed: onCustomize,
            ),
          ),
      ],
    );
  }
}
