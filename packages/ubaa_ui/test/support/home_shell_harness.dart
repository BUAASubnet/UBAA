import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import 'home_todos.dart';

Future<void> _ignore() async {}
Future<void> _ignoreFeature(FeatureId _) async {}

Map<FeatureId, FeatureSnapshot> resolvedHomeSnapshots([
  Map<FeatureId, FeatureSnapshot> overrides = const {},
]) => {
  for (final feature in FeatureId.values)
    feature: FeatureSnapshot(feature: feature, status: FeatureLoadStatus.empty),
  ...overrides,
};

/// 保存场景传入的替身，让独立、首页和写入测试共用一次主壳构造。
class ShellFixture {
  const ShellFixture({
    this.user = const UserSummary(username: 'synthetic'),
    this.homeClock,
    this.snapshots = const {},
    this.snapshotListenables = const {},
    this.ygdkAccess = const YgdkDetailAccess(),
    this.cgyyAccess = const CgyyDetailAccess(),
    this.homeState,
    this.homeStateListenable,
    this.homeActivity,
    this.agendaEpoch = 0,
    this.agenda = const AgendaAccess(),
    this.onLoadBykcFilters,
    this.onSaveBykcFilters,
    this.onLoadRecentFeatures,
    this.onFeatureOpened,
    this.onSaveRecentFeatures,
    this.appService,
    this.appNotices,
    this.onRefresh = _ignore,
    this.onRetryFeature = _ignoreFeature,
    this.onLogout = _ignore,
    this.onLogoutAndClearAccount = _ignore,
    this.onReadDiagnostics,
    this.onResetNetworkRouting,
    this.onReconnect,
    this.initialDestination = UiDestination.home,
    this.campusAccountService,
    this.campusOverview,
    this.ihomeService,
    this.bhpanService,
    this.onPickBhpanFile,
    this.onPickBhpanDownload,
    this.onPreviewBhpanFile,
    this.onBhpanDeliveryFailure,
    this.cloudPrintService,
    this.connecting = false,
    this.connectionStatus,
    this.onCompleteLogin,
    this.appearance = const UiAppearanceSettings(),
    this.readCacheEpoch = 0,
    this.businessCacheEpoch = 0,
    this.localPreferencesRevision = 0,
    this.cacheAccountId,
    this.canClearBusinessCache = true,
    this.onReadCacheUsage,
    this.onClearBusinessCache,
    this.examAccess = const ExamDetailAccess(),
    this.scheduleAccess = const ScheduleDetailAccess(),
    this.onLoadAppVersion,
    this.healthCloudRead,
    this.financeService,
    this.onOpenAppLink,
    this.readLibraryLoans,
    this.onLibraryLoanRenew,
    this.gradesAccess = const GradesDetailAccess(),
    this.onFeatureQuery,
    this.onBykcCourseAction,
    this.onBykcSign,
    this.signinAccess = const SigninDetailAccess(),
    this.libbookAccess = const LibbookDetailAccess(),
    this.evaluationAccess = const EvaluationDetailAccess(),
    this.assignmentAccess = const AssignmentDetailAccess(),
    this.courseHub,
    this.onNeedCourseHub,
    this.onLeaveCourseHub,
    this.onRefreshCourseHub,
    this.onSetJudgeLink,
    this.placePreferences = const {},
    this.onSavePlacePreference,
    this.writeEnabled = true,
    this.onBhpanWrite,
    this.onWriteCompleted,
    this.onRefreshHome,
    this.onRetryHomeSource,
    this.onHomeVisibilityChanged,
  });

  final UserSummary? user;
  final Clock? homeClock;
  final Map<FeatureId, FeatureSnapshot> snapshots;
  final Map<FeatureId, ValueListenable<FeatureSnapshot>> snapshotListenables;
  final YgdkDetailAccess ygdkAccess;
  final CgyyDetailAccess cgyyAccess;
  final HomeState? homeState;
  final ValueListenable<HomeState>? homeStateListenable;
  final ValueListenable<SyncActivity>? homeActivity;
  final int agendaEpoch;
  final AgendaAccess agenda;
  final Future<BykcCourseFilters?> Function()? onLoadBykcFilters;
  final Future<void> Function(BykcCourseFilters)? onSaveBykcFilters;
  final Future<List<FeatureId>> Function()? onLoadRecentFeatures;
  final ValueChanged<String>? onFeatureOpened;
  final Future<void> Function(List<FeatureId>)? onSaveRecentFeatures;
  final AppServiceControls? appService;
  final AppServiceNotices? appNotices;
  final Future<void> Function() onRefresh;
  final Future<void> Function(FeatureId feature) onRetryFeature;
  final Future<void> Function() onLogout;
  final Future<void> Function() onLogoutAndClearAccount;
  final String Function()? onReadDiagnostics;
  final Future<void> Function()? onResetNetworkRouting;
  final VoidCallback? onReconnect;
  final UiDestination initialDestination;
  final CampusAccountService? campusAccountService;
  final ValueListenable<CampusAccountOverview>? campusOverview;
  final IhomeService? ihomeService;
  final BhpanService? bhpanService;
  final Future<BhpanLocalFile?> Function()? onPickBhpanFile;
  final Future<BhpanDownloadDestination?> Function(String, bool Function())?
  onPickBhpanDownload;
  final Future<BhpanDownloadDestination?> Function(String, bool Function())?
  onPreviewBhpanFile;
  final UiError Function(BhpanService, Object, StackTrace)?
  onBhpanDeliveryFailure;
  final CloudPrintAccess? cloudPrintService;
  final bool connecting;
  final String? connectionStatus;
  final ValueChanged<BuildContext>? onCompleteLogin;
  final UiAppearanceSettings appearance;
  final int readCacheEpoch;
  final int businessCacheEpoch;
  final int localPreferencesRevision;
  final String? cacheAccountId;
  final bool canClearBusinessCache;
  final Map<String, String> placePreferences;
  final Future<void> Function(String key, String value)? onSavePlacePreference;
  final Future<CacheUsageSummary> Function(String)? onReadCacheUsage;
  final Future<CacheClearOutcome> Function(String)? onClearBusinessCache;
  final ExamDetailAccess examAccess;
  final ScheduleDetailAccess scheduleAccess;
  final Future<String?> Function()? onLoadAppVersion;
  final ReadHealthCloud? healthCloudRead;
  final FinanceService? financeService;
  final Future<bool> Function(AppLink)? onOpenAppLink;
  final LibraryLoansReader? readLibraryLoans;
  final LibraryLoanRenewExecutor? onLibraryLoanRenew;
  final GradesDetailAccess gradesAccess;
  final Future<void> Function(FeatureId feature, FeatureQuery query)?
  onFeatureQuery;
  final Future<ActionResult> Function(WriteOperation operation, int courseId)?
  onBykcCourseAction;
  final BykcSignExecutor? onBykcSign;
  final SigninDetailAccess signinAccess;
  final LibbookDetailAccess libbookAccess;
  final EvaluationDetailAccess evaluationAccess;
  final AssignmentDetailAccess assignmentAccess;
  final ValueListenable<CourseHubSnapshot>? courseHub;
  final VoidCallback? onNeedCourseHub;
  final VoidCallback? onLeaveCourseHub;
  final Future<void> Function()? onRefreshCourseHub;
  final SetJudgeLink? onSetJudgeLink;
  final bool writeEnabled;
  final Future<ActionResult> Function(BhpanMutation request)? onBhpanWrite;
  final Future<void> Function(WriteOperation operation)? onWriteCompleted;
  final Future<void> Function()? onRefreshHome;
  final Future<void> Function(FeatureId)? onRetryHomeSource;
  final ValueChanged<bool>? onHomeVisibilityChanged;

  UbaaMainShell build({
    HomeState? resolvedHomeState,
    Future<void> Function()? onRefreshHomeOverride,
    Future<void> Function(FeatureId)? onRetryHomeSourceOverride,
  }) => UbaaMainShell(
    key: ValueKey(user?.accountScope ?? user?.username),
    user: user,
    initialDestination: initialDestination,
    session: ShellSessionInputs(
      connecting: connecting,
      connectionStatus: connectionStatus,
      onReconnect: onReconnect,
      onCompleteLogin: onCompleteLogin,
      onLogout: onLogout,
      onLogoutAndClearAccount: onLogoutAndClearAccount,
      onReadDiagnostics: onReadDiagnostics,
      onResetNetworkRouting: onResetNetworkRouting,
    ),
    reads: ShellReadInputs(
      snapshots: snapshots,
      snapshotListenables: snapshotListenables,
      onRefresh: onRefresh,
      onRetryFeature: onRetryFeature,
      onFeatureQuery: onFeatureQuery,
      agendaEpoch: agendaEpoch,
    ),
    write: ShellWriteInputs(
      enabled: writeEnabled,
      onBhpanWrite: onBhpanWrite,
      onWriteCompleted: onWriteCompleted,
    ),
    cache: ShellCacheInputs(
      readCacheEpoch: readCacheEpoch,
      businessCacheEpoch: businessCacheEpoch,
      localPreferencesRevision: localPreferencesRevision,
      cacheAccountId: cacheAccountId,
      canClearBusinessCache: canClearBusinessCache,
      onReadCacheUsage: onReadCacheUsage,
      onClearBusinessCache: onClearBusinessCache,
    ),
    home: ShellHomeInputs(
      homeState: resolvedHomeState ?? homeState,
      homeStateListenable: homeStateListenable,
      homeActivity: homeActivity,
      homeClock: homeClock,
      onRefreshHome: onRefreshHomeOverride ?? onRefreshHome,
      onRetryHomeSource: onRetryHomeSourceOverride ?? onRetryHomeSource,
      onHomeVisibilityChanged: onHomeVisibilityChanged,
      onFeatureOpened: onFeatureOpened,
      onLoadRecentFeatures: onLoadRecentFeatures,
      onSaveRecentFeatures: onSaveRecentFeatures,
    ),
    files: ShellFileInputs(
      bhpanService: bhpanService,
      onPickBhpanFile: onPickBhpanFile,
      onPickBhpanDownload: onPickBhpanDownload,
      onPreviewBhpanFile: onPreviewBhpanFile,
      onBhpanDeliveryFailure: onBhpanDeliveryFailure,
      cloudPrintService: cloudPrintService,
    ),
    campus: ShellCampusInputs(
      campusAccountService: campusAccountService,
      campusOverview: campusOverview,
      ihomeService: ihomeService,
      healthCloudRead: healthCloudRead,
      financeService: financeService,
    ),
    loans: ShellLibraryInputs(
      readLibraryLoans: readLibraryLoans,
      onLibraryLoanRenew: onLibraryLoanRenew,
      libbookAccess: libbookAccess,
    ),
    hub: ShellCourseHubInputs(
      courseHub: courseHub,
      onNeedCourseHub: onNeedCourseHub,
      onLeaveCourseHub: onLeaveCourseHub,
      onRefreshCourseHub: onRefreshCourseHub,
      onSetJudgeLink: onSetJudgeLink,
    ),
    app: ShellAppInputs(
      appService: appService,
      appNotices: appNotices,
      onLoadAppVersion: onLoadAppVersion,
      onOpenAppLink: onOpenAppLink,
      appearance: appearance,
    ),
    prefs: ShellPreferenceInputs(
      placePreferences: placePreferences,
      onSavePlacePreference: onSavePlacePreference,
      onLoadBykcFilters: onLoadBykcFilters,
      onSaveBykcFilters: onSaveBykcFilters,
    ),
    details: ShellDetailInputs(
      agenda: agenda,
      examAccess: examAccess,
      scheduleAccess: scheduleAccess,
      gradesAccess: gradesAccess,
      ygdkAccess: ygdkAccess,
      cgyyAccess: cgyyAccess,
      signinAccess: signinAccess,
      evaluationAccess: evaluationAccess,
      assignmentAccess: assignmentAccess,
      onBykcCourseAction: onBykcCourseAction,
      onBykcSign: onBykcSign,
    ),
  );
}

/// 界面夹具直接使用领域态投影构造首页状态，不再依赖已移除的协调器。
class HomeShellHarness extends StatefulWidget {
  const HomeShellHarness({
    super.key,
    required this.fixture,
    this.project,
    this.loadSupplement,
  });

  final ShellFixture fixture;
  final HomeTodoReader? project;
  final Future<FeatureResult> Function(HomeSupplement, bool)? loadSupplement;

  @override
  State<HomeShellHarness> createState() => _HomeShellHarnessState();
}

class _HomeShellHarnessState extends State<HomeShellHarness> {
  HomeState? _computed;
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
  void didUpdateWidget(covariant HomeShellHarness oldWidget) {
    super.didUpdateWidget(oldWidget);
    _recompute();
  }

  void _recompute() {
    if (widget.fixture.homeState != null ||
        widget.fixture.homeStateListenable != null) {
      return;
    }
    final shell = widget.fixture;
    final now = (shell.homeClock ?? clock).now();
    final campus = homeCampusTime(now);
    final date =
        '${campus.year.toString().padLeft(4, '0')}-'
        '${campus.month.toString().padLeft(2, '0')}-'
        '${campus.day.toString().padLeft(2, '0')}';
    final rawSchedule =
        shell.snapshots[FeatureId.schedule] ??
        FeatureSnapshot(
          feature: FeatureId.schedule,
          status: FeatureLoadStatus.loading,
        );
    final scopeDate = rawSchedule.evidence?.scopeDate;
    final scheduleSnapshot = scopeDate != null && scopeDate != date
        ? const FeatureSnapshot(
            feature: FeatureId.schedule,
            status: FeatureLoadStatus.idle,
          )
        : rawSchedule;
    final hadTodos = _computed?.projected ?? false;
    final previousTodos = _computed?.todos ?? const <HomeTodo>[];
    final previousWeek = _computed?.week;
    _computed = HomeState(
      now: now,
      sources: shell.snapshots,
      schedule: HomeScheduleState(date: date, snapshot: scheduleSnapshot),
      week: previousWeek,
      todos: previousTodos,
      projected: hadTodos || widget.project == null,
      busy: shell.snapshots.values.any(
        (s) => s.status == FeatureLoadStatus.loading,
      ),
      updatedAt: _latestUpdatedAt(shell.snapshots.values),
    );
    final token = ++_generation;
    unawaited(_resolveAsync(token, now, date, scheduleSnapshot));
  }

  Future<void> _resolveAsync(
    int token,
    DateTime now,
    String date,
    FeatureSnapshot scheduleSnapshot,
  ) async {
    final shell = widget.fixture;
    FeatureResult? week = _computed?.week;
    if (widget.loadSupplement != null) {
      try {
        week = await widget.loadSupplement!(HomeSupplement.currentWeek, false);
      } catch (_) {}
    }
    HomeTodoProjection? projection;
    Object? failure;
    final reader = widget.project ?? homeTodoFixture;
    try {
      projection = await reader(
        HomeTodoRequest(
          snapshots: shell.snapshots,
          now: now,
          accountId: shell.cacheAccountId ?? shell.user?.username,
          currentWeek: week?.details
              .map((d) => d.presentation)
              .whereType<WeekPresentation>()
              .firstOrNull,
        ),
      );
    } catch (e) {
      failure = e;
    }
    if (!mounted || token != _generation) return;
    setState(() {
      _computed = HomeState(
        now: now,
        sources: shell.snapshots,
        schedule: HomeScheduleState(date: date, snapshot: scheduleSnapshot),
        week: week,
        todos: projection?.todos ?? _computed?.todos ?? const [],
        projected: projection != null,
        projectionFailure: failure,
        busy: shell.snapshots.values.any(
          (s) => s.status == FeatureLoadStatus.loading,
        ),
        updatedAt: _latestUpdatedAt(shell.snapshots.values),
      );
    });
  }

  DateTime? _latestUpdatedAt(Iterable<FeatureSnapshot> snapshots) {
    DateTime? latest;
    for (final s in snapshots) {
      final t = s.updatedAt;
      if (t != null && (latest == null || t.isAfter(latest))) {
        latest = t;
      }
    }
    return latest;
  }

  @override
  Widget build(BuildContext context) => widget.fixture.build(
    resolvedHomeState: _computed,
    onRefreshHomeOverride: () async {
      await widget.fixture.onRefresh();
      _recompute();
    },
    onRetryHomeSourceOverride: widget.fixture.onRetryFeature,
  );
}
