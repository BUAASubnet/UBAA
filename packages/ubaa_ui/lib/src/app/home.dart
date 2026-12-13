import 'dart:async';
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/theme.dart';
import '../features/signin/access.dart';
import '../common/section.dart';
import '../features/coursework/assignment_filters.dart'
    show AssignmentListFilters;
import '../features/coursework/signin_qr_sheet.dart' show showSigninQrSheet;
import '../features/assistant/entry.dart';
import '../features/assistant/home_suggestions.dart';
import '../features/assistant/suggestions.dart';
import '../shared/when.dart' show uiClock, uiDay;
import '../features/home/schedule.dart';
import '../features/home/shortcuts.dart';
import '../features/home/todo_card.dart';

export '../features/home/shortcuts.dart' show uiQuickEntryLabel;
import '../features/home/todo_grid.dart';
import '../shared/loading.dart' show LoadingPlaceholder;
import '../features/grades/notice.dart' show GradeScoreBanner;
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
    this.signinAccess = const SigninDetailAccess(),
    this.onObserveProgress,
    this.gradeScoreNotice,
    this.onOpenGradeNotice,
    this.onDismissGradeNotice,
    this.appNotices,
    this.homeClock,
    this.onViewAllTodos,
    this.recentFeatures = const [],
    this.ygdkReminderEnabled = true,
    this.onPullRefresh,
  });
  final HomeState state;
  final ValueChanged<bool>? onVisibilityChanged;
  final ValueChanged<FeatureId> onFeatureTap;
  final Future<void> Function(FeatureId) onRetryFeature;
  final Future<void> Function() onRefresh;
  final bool visible;
  final ValueChanged<HomeTodo> onTodoTap;
  final SigninDetailAccess signinAccess;
  final void Function(WeekPresentation, YgdkOverview)? onObserveProgress;
  final GradeScoreNotice? gradeScoreNotice;
  final VoidCallback? onOpenGradeNotice, onDismissGradeNotice, onViewAllTodos;

  /// 应用服务的更新与公告横幅，排在首页最前。
  final AppServiceNotices? appNotices;
  final Clock? homeClock;
  final List<FeatureId> recentFeatures;
  final bool ygdkReminderEnabled;
  final Future<void> Function(Future<void> Function() refresh)? onPullRefresh;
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
  (WeekPresentation, YgdkOverview)? _lastObservedProgress;
  bool _todosExpanded = false;

  Future<void> _openSigninQr(HomeTodo item) async {
    if (_signinQrOpen || !widget.visible) return;
    final now = homeCampusTime((widget.homeClock ?? clock).now());
    if (homeDateKey(now) != homeDateKey(homeCampusTime(_now))) {
      await _refreshSignin(item);
      return;
    }
    final course = item.signin;
    final fetch = widget.signinAccess.fetchQr;
    if (course == null || fetch == null) return;
    final phase = signinPhase(course, now);
    if (!phase.canOpenQr) return;
    final target = course.actionTarget!.trim();
    final check = phase.isCompleted ? null : widget.signinAccess.checkStatus;
    _signinQrOpen = true;
    try {
      await showSigninQrSheet(
        context,
        courseTitle: item.title,
        fetch: (offset) => fetch(target, offset),
        save: widget.signinAccess.saveQr,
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
    final scan = widget.signinAccess.scan;
    final course = item.signin;
    final now = homeCampusTime((widget.homeClock ?? clock).now());
    if (!widget.visible ||
        scan == null ||
        course == null ||
        homeDateKey(now) != homeDateKey(homeCampusTime(_now)) ||
        signinPhase(course, now) != SigninPhase.open) {
      return null;
    }
    return scan(course.actionTarget!.trim(), confirmMismatch);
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
    final sources = widget.state.sources;

    final scope = AccountScopeScope.effectiveScopeOf(context);
    final courseSection = HomeScheduleSection(
      state: widget.state.schedule,
      weekResult: widget.state.week,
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
          AssistantEntry.home(context),
          if (AssistantSuggestions.of(context) case final ask?)
            HomeSuggestions(
              key: ValueKey(ask),
              state: widget.state,
              tasks: tasks,
              now: campusNow,
            ),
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
    final shortcutsScope = HomeShortcutsScope.maybeOf(context);
    final quick = shortcutsScope != null
        ? resolveHomeShortcuts(
            savedRaw: shortcutsScope.savedRaw,
            scope: scope,
            available: shortcutsScope.available,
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
      onCustomize: shortcutsScope == null
          ? null
          : () => showHomeShortcutsSheet(
              context,
              available: shortcutsScope.available,
              selectedIds: [for (final item in quick) item.id],
              onSaveRaw: shortcutsScope.onSaveRaw,
            ),
    );
  }

  List<Widget> _buildNotices() => [
    if (widget.appNotices case final notices? when !notices.isEmpty)
      AppServiceNoticeList(notices: notices),
    if (widget.gradeScoreNotice case final notice?) ...[
      GradeScoreBanner(
        notice: notice,
        onOpen: widget.onOpenGradeNotice,
        onDismiss: widget.onDismissGradeNotice,
      ),
      const SizedBox(height: 12),
    ],
    if (widget.state.sources.values.any(
      (s) =>
          s.status != FeatureLoadStatus.loading &&
          s.evidence?.cacheFailure == CacheMaintenanceFailure.capacity,
    ))
      const Padding(
        padding: EdgeInsets.only(bottom: 12),
        child: Text('手机存储空间不足，本次内容未能保存。'),
      ),
  ];

  void _observeProgress() {
    final scope = AccountScopeScope.effectiveScopeOf(context);
    final sources = widget.state.sources;
    if (!featureAudience(FeatureId.ygdk).matches(scope)) return;
    final weeks =
        widget.state.week?.details
            .map((d) => d.presentation)
            .whereType<WeekPresentation>()
            .toList() ??
        [];
    final week = weeks.length == 1 ? weeks.single : null;
    final overview = sources[FeatureId.ygdk]?.overview;
    if (widget.visible &&
        week != null &&
        overview is YgdkOverview &&
        sources[FeatureId.ygdk]?.status == FeatureLoadStatus.success) {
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

  Widget? _deadlineSuggestion(
    BuildContext context,
    DateTime now,
    Iterable<(HomeTodo, int)> preview,
  ) {
    if (AssistantSuggestions.of(context) == null) return null;
    for (final (item, _) in preview) {
      final due = item.deadline;
      if (item.local ||
          (item.feature != FeatureId.spoc && item.feature != FeatureId.judge) ||
          due == null ||
          due.difference(now) <= const Duration(minutes: 15) ||
          !uiHomeTodoUrgent(item, now)) {
        continue;
      }
      final finish = due.subtract(const Duration(minutes: 15));
      return assistantSuggestion(
        context,
        '作业建议${uiDay(finish, now: now)} ${uiClock(finish)} 前收尾',
        '我有作业在北京时间 ${homeDateKey(due)} ${uiClock(due)} 截止。请帮我找出截止前可用的时间，预留 15 分钟提交和检查。如果看不到日程，请先问我。',
      );
    }
    return null;
  }

  Widget _buildTodos(
    BuildContext context,
    DateTime campusNow,
    Map<FeatureId, FeatureSnapshot> sources,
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
        features.any(
          (feature) =>
              sources[feature]?.error != null ||
              sources[feature]?.status == FeatureLoadStatus.failure,
        );
    final loading =
        !widget.state.hasCachedTodos &&
        features.any(
          (feature) => sources[feature]?.status == FeatureLoadStatus.loading,
        );
    final showingTodoSkeleton =
        tasks.isEmpty && (!widget.state.projected || loading);
    final judgeRefining =
        !widget.state.offline && (sources[FeatureId.judge]?.refining ?? false);
    final showJudgeRefiningBar =
        judgeRefining && !showingTodoSkeleton && !_showsScheduleSkeleton();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 与课表同一分节标题；刷新状态统一显示在标题栏右侧，渐进更新条叠入底部留白不推移待办。
        Stack(
          children: [
            UiSectionHeader(
              title: '待办',
              subtitle: tasks.isEmpty ? '近期截止与提醒' : null,
              trailing: widget.onViewAllTodos != null && tasks.isNotEmpty
                  ? TextButton.icon(
                      key: const ValueKey('home-todos-agenda'),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: const Size(0, 36),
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
        if (widget.visible &&
            widget.state.projected &&
            !widget.state.offline &&
            !loading &&
            !hasFailed)
          ?_deadlineSuggestion(context, campusNow, preview.take(limit)),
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
          ),
        ),
        if (hasFailed && (tasks.isNotEmpty || _hasConfirmedEmptyCache))
          Row(
            children: [
              const Expanded(child: Text('部分待办暂时无法刷新。')),
              TextButton(onPressed: widget.onRefresh, child: const Text('重试')),
            ],
          ),
      ],
    );
  }

  bool _showsScheduleSkeleton() {
    final schedule = widget.state.schedule;
    final snapshot = schedule.snapshot;
    if (snapshot.details.any(
      (d) => d.presentation is TodayCoursePresentation,
    )) {
      return false;
    }
    final loading =
        snapshot.status == FeatureLoadStatus.loading &&
        snapshot.evidence == null &&
        snapshot.updatedAt == null;
    return loading ||
        (!schedule.remote &&
            snapshot.evidence == null &&
            snapshot.updatedAt == null &&
            snapshot.status == FeatureLoadStatus.idle);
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
              TextButton(onPressed: widget.onRefresh, child: const Text('重试')),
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
                onOpenSigninQr: widget.signinAccess.fetchQr != null
                    ? () => _openSigninQr(task)
                    : null,
                onScanSignin: widget.signinAccess.scan == null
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

/// 提示存储空间不足或刷新已被替代，其他保存失败不影响已显示内容。
String? uiCacheReadFailureText(CacheMaintenanceFailure failure) =>
    switch (failure) {
      CacheMaintenanceFailure.capacity => '手机存储空间不足，本次内容未能保存。',
      CacheMaintenanceFailure.superseded => '本次刷新已被较新的请求替代。',
      _ => null,
    };

/// 构建“校园”顶层分页网格，按当前账号作用域过滤功能与校园服务。
Widget uiBuildCampusTab({
  required AccountScope scope,
  required HomeState? homeState,
  required Map<FeatureId, FeatureSnapshot> snapshots,
  required ValueChanged<FeatureId> onFeatureTap,
  required Future<void> Function(FeatureId) onRetryFeature,
  required ValueChanged<String> onOpenUtility,
  required ({bool cloudPrint, bool finance, bool healthCloud}) services,
}) => FeatureGridView(
  onOpenCloudPrint: services.cloudPrint ? () => onOpenUtility('图书馆云打印') : null,
  onOpenBhpan: () => onOpenUtility('云盘'),
  onOpenIhome: () => onOpenUtility('iHome'),
  onOpenHealthCloud:
      !services.healthCloud || scope.academic == StudentKind.graduate
      ? null
      : () => onOpenUtility('健康云'),
  onOpenFinance: services.finance ? () => onOpenUtility('财务查询') : null,
  features: UiDestination.campus.features
      .where((feature) => featureAudience(feature).matches(scope))
      .toList(growable: false),
  homeState: homeState,
  snapshots: snapshots,
  onFeatureTap: onFeatureTap,
  onRetryFeature: onRetryFeature,
);

class FeatureGridView extends StatelessWidget {
  const FeatureGridView({
    required this.snapshots,
    required this.onFeatureTap,
    required this.onRetryFeature,
    required this.features,
    this.homeState,
    this.onOpenIhome,
    this.onOpenHealthCloud,
    this.onOpenBhpan,
    this.onOpenFinance,
    this.onOpenCloudPrint,
  });
  final Map<FeatureId, FeatureSnapshot> snapshots;
  final ValueChanged<FeatureId> onFeatureTap;
  final Future<void> Function(FeatureId) onRetryFeature;
  final List<FeatureId> features;

  /// 首页已读到的课表与待办；有内容时入口副标题显示实时摘要，否则显示功能说明。
  final HomeState? homeState;
  final VoidCallback? onOpenIhome;
  final VoidCallback? onOpenHealthCloud;
  final VoidCallback? onOpenBhpan;
  final VoidCallback? onOpenFinance;
  final VoidCallback? onOpenCloudPrint;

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
      final snapshot = snapshots[feature];
      if (snapshot == null) return null;
      final count = const AssignmentListFilters(
        isSpoc: true,
      ).apply(snapshot.details, '').length;
      return count == 0 ? null : '$count 项作业待交';
    }
    final state = homeState;
    if (state == null) return null;
    if (feature == FeatureId.schedule) {
      final schedule = state.schedule;
      final count = schedule.snapshot.details
          .where((d) => d.presentation is TodayCoursePresentation)
          .length;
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
    String? semanticsLabel,
  }) => Semantics(
    container: true,
    button: true,
    excludeSemantics: true,
    onTap: onTap,
    label: semanticsLabel ?? '$title：$subtitle。点击查看详情',
    child: UiEntryCard(
      title: title,
      icon: icon,
      subtitle: subtitle,
      onTap: onTap,
    ),
  );

  Widget _grid() => UiEntryList(
    children: [
      if (onOpenIhome != null)
        _entryItem(
          title: 'iHome',
          icon: Icons.forum_outlined,
          subtitle: '校园诉求、回复与公告',
          onTap: onOpenIhome!,
        ),
      if (onOpenBhpan != null)
        _entryItem(
          title: '云盘',
          icon: Icons.cloud_outlined,
          subtitle: '文档库、文件管理、分享与回收站',
          onTap: onOpenBhpan!,
        ),
      if (onOpenCloudPrint != null)
        _entryItem(
          title: '图书馆云打印',
          icon: Icons.print_outlined,
          subtitle: '上传待打印文件、下载已扫描文档',
          onTap: onOpenCloudPrint!,
        ),
      if (onOpenFinance != null)
        _entryItem(
          title: '财务查询',
          icon: Icons.account_balance_wallet_outlined,
          subtitle: '酬金、助学金等收入发放记录',
          onTap: onOpenFinance!,
        ),
      for (final feature in features) ...[
        _entryItem(
          title: feature.title,
          icon: uiFeatureIcon(feature),
          subtitle: _live(feature) ?? feature.description,
          semanticsLabel:
              '${feature.title}：${snapshots[feature]?.summary ?? feature.description}。点击查看详情',
          onTap: () => onFeatureTap(feature),
        ),
        if (feature == FeatureId.ygdk && onOpenHealthCloud != null)
          _entryItem(
            title: '健康云',
            subtitle: '查看体测成绩',
            icon: Icons.monitor_heart_outlined,
            onTap: onOpenHealthCloud!,
          ),
      ],
    ],
  );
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
                        borderRadius: BorderRadius.circular(14),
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
