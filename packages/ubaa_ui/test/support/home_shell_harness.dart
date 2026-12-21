import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import 'package:ubaa_test_support/home_todos.dart';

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

/// 共享首页投影与分钟刷新控制器，供 [HomeShellHarness] 与 `HomeHarness` 复用。
class HomeProjectionController {
  HomeProjectionController({
    required this.homeClock,
    required this.snapshots,
    required this.accountId,
    required this.reader,
    required this.loadSupplement,
    required this.reminder,
    required this.isActive,
    required this.applyState,
    this.shouldSkip,
    this.checkScheduleScopeDate = false,
    this.deferSupplements = false,
    this.retrySuperseded = false,
    this.onSyncStatus,
  });

  final Clock? Function() homeClock;
  final Map<FeatureId, FeatureSnapshot> Function() snapshots;
  final String? Function() accountId;
  final HomeTodoReader? Function() reader;
  final Future<FeatureResult> Function(HomeSupplement, bool)? Function()
  loadSupplement;
  final YgdkReminderSettings Function() reminder;
  final bool Function() isActive;
  final void Function(VoidCallback) applyState;
  final bool Function()? shouldSkip;
  final bool checkScheduleScopeDate;
  final bool deferSupplements;
  final bool retrySuperseded;
  final void Function(bool busy, DateTime? updatedAt)? onSyncStatus;

  HomeState? state;
  int _generation = 0;
  Timer? _minuteTimer;

  void start() {
    _minuteTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (isActive()) applyState(recompute);
    });
    recompute();
  }

  void dispose() {
    _generation++;
    _minuteTimer?.cancel();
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

  void recompute() {
    if (shouldSkip?.call() ?? false) return;
    final currentSnapshots = snapshots();
    final now = (homeClock() ?? clock).now();
    final date = _formatDate(now);
    final rawSchedule =
        currentSnapshots[FeatureId.schedule] ??
        const FeatureSnapshot(
          feature: FeatureId.schedule,
          status: FeatureLoadStatus.loading,
        );
    final scopeDate = rawSchedule.evidence?.scopeDate;
    final scheduleSnapshot =
        checkScheduleScopeDate && scopeDate != null && scopeDate != date
        ? const FeatureSnapshot(
            feature: FeatureId.schedule,
            status: FeatureLoadStatus.idle,
          )
        : rawSchedule;
    final busy = currentSnapshots.values.any(
      (s) => s.status == FeatureLoadStatus.loading,
    );
    final activeReader = reader();
    final activeSupplement = deferSupplements ? null : loadSupplement();
    final previousProjected = _generation > 0 && (state?.projected ?? false);
    final next = HomeState(
      now: now,
      sources: currentSnapshots,
      schedule: HomeScheduleState(date: date, snapshot: scheduleSnapshot),
      week: _generation > 0 ? state?.week : null,
      todos: _generation > 0 ? (state?.todos ?? const []) : const [],
      projected: previousProjected || activeReader == null,
      busy: busy,
      updatedAt: _latestUpdatedAt(currentSnapshots.values),
    );
    state = next;
    onSyncStatus?.call(next.busy, next.updatedAt);
    final token = ++_generation;
    if (activeReader != null || activeSupplement != null) {
      unawaited(
        _resolveAsync(
          token,
          now,
          date,
          currentSnapshots,
          scheduleSnapshot,
          busy,
          activeReader,
          activeSupplement,
        ),
      );
    }
  }

  Future<void> _resolveAsync(
    int token,
    DateTime now,
    String date,
    Map<FeatureId, FeatureSnapshot> currentSnapshots,
    FeatureSnapshot scheduleSnapshot,
    bool busy,
    HomeTodoReader? activeReader,
    Future<FeatureResult> Function(HomeSupplement, bool)? activeSupplement,
  ) async {
    FeatureResult? week = state?.week;
    if (activeSupplement != null) {
      try {
        week = await activeSupplement(HomeSupplement.currentWeek, false);
      } catch (_) {}
    }
    HomeTodoProjection? projection;
    Object? failure;
    var superseded = false;
    if (activeReader != null) {
      try {
        projection = await activeReader(
          HomeTodoRequest(
            snapshots: currentSnapshots,
            now: now,
            accountId: accountId(),
            currentWeek: week?.details
                .map((d) => d.presentation)
                .whereType<WeekPresentation>()
                .firstOrNull,
            reminder: reminder(),
          ),
        );
      } on AgendaException catch (e) {
        if (retrySuperseded && e.failure == AgendaFailure.superseded) {
          superseded = true;
        } else {
          failure = e;
        }
      } catch (e) {
        failure = e;
      }
    }
    if (!isActive() || token != _generation) return;
    if (superseded) {
      Future<void>.delayed(const Duration(milliseconds: 250), () {
        if (!isActive() || token != _generation) return;
        unawaited(
          _resolveAsync(
            token,
            now,
            date,
            currentSnapshots,
            scheduleSnapshot,
            busy,
            activeReader,
            activeSupplement,
          ),
        );
      });
      return;
    }
    applyState(() {
      final next = HomeState(
        now: now,
        sources: currentSnapshots,
        schedule: HomeScheduleState(date: date, snapshot: scheduleSnapshot),
        week: week,
        todos: projection?.todos ?? state?.todos ?? const [],
        projected: activeReader == null || projection != null,
        projectionFailure: failure,
        busy: busy,
        updatedAt: _latestUpdatedAt(currentSnapshots.values),
      );
      state = next;
      onSyncStatus?.call(next.busy, next.updatedAt);
    });
  }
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
  late final _controller = HomeProjectionController(
    homeClock: () => widget.fixture.homeClock,
    snapshots: () => widget.fixture.snapshots,
    accountId: () =>
        widget.fixture.cacheAccountId ?? widget.fixture.user?.username,
    reader: () => widget.project ?? homeTodoFixture,
    loadSupplement: () => widget.loadSupplement,
    reminder: () => const YgdkReminderSettings(),
    checkScheduleScopeDate: true,
    shouldSkip: () =>
        widget.fixture.homeState != null ||
        widget.fixture.homeStateListenable != null,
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
  void didUpdateWidget(covariant HomeShellHarness oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.recompute();
  }

  @override
  Widget build(BuildContext context) => widget.fixture.build(
    resolvedHomeState: _controller.state,
    onRefreshHomeOverride: () async {
      await widget.fixture.onRefresh();
      _controller.recompute();
    },
    onRetryHomeSourceOverride: widget.fixture.onRetryFeature,
  );
}
