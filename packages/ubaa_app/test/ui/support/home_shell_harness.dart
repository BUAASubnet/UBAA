import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ubaa_app.dart' show ResourceStore;
import 'package:ubaa_app/ui.dart';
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
    this.store,
    this.snapshots = const {},
    this.snapshotListenables = const {},
    this.onLoadYgdkReminder,
    this.onSaveYgdkReminder,
    this.onPublishYgdkReminder,
    this.onYgdkSubmit,
    this.onYgdkPickPhoto,
    this.onYgdkCapturePhoto,
    this.onCgyyOpenLockDisplay,
    this.onCgyyReadLockDisplay,
    this.onCgyyLoadPurposes,
    this.onCgyyLoadDefaults,
    this.onCgyySaveDefaults,
    this.cgyyHangzhou,
    this.onCgyyCancel,
    this.onCgyySubmit,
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
    this.appUpdate,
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
    this.onLoadExamTerms,
    this.onLoadScheduleTerms,
    this.onLoadScheduleWeeks,
    this.scheduleImports = const {},
    this.onSaveScheduleImport,
    this.onCancelScheduleImport,
    this.onLoadAppVersion,
    this.healthCloudRead,
    this.dormitoryRead,
    this.financeService,
    this.onOpenAppLink,
    this.readLibraryLoans,
    this.onLibraryLoanRenew,
    this.onLoadAllGrades,
    this.gradeScoreNotice,
    this.onConsumeGradeScoreNotice,
    this.onFeatureQuery,
    this.onBykcCourseAction,
    this.onBykcSign,
    this.signin = (fetchQr: null, checkStatus: null, scan: null, saveQr: null),
    this.onLibbookReserve,
    this.onLibbookCancel,
    this.onEvaluationSubmit,
    this.spocFiles,
    this.classroomAccess,
    this.onSpocSubmit,
    this.onPickSpocFile,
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
  final ResourceStore? store;
  final Map<FeatureId, FeatureSnapshot> snapshots;
  final Map<FeatureId, ValueListenable<FeatureSnapshot>> snapshotListenables;
  final Future<YgdkReminderSettings> Function()? onLoadYgdkReminder;
  final Future<void> Function(YgdkReminderSettings)? onSaveYgdkReminder;
  final ValueChanged<YgdkReminderSettings?>? onPublishYgdkReminder;
  final YgdkSubmitExecutor? onYgdkSubmit;
  final YgdkPhotoPicker? onYgdkPickPhoto;
  final YgdkPhotoPicker? onYgdkCapturePhoto;
  final CgyyLockDisplayOpen? onCgyyOpenLockDisplay;
  final CgyyLockDisplayRead? onCgyyReadLockDisplay;
  final Future<ReadResult<CgyyPurposeTypes>> Function(bool)? onCgyyLoadPurposes;
  final Future<CgyyReservationDefaults?> Function()? onCgyyLoadDefaults;
  final Future<void> Function(CgyyReservationDefaults)? onCgyySaveDefaults;
  final HangzhouCgyyShellCallbacks? cgyyHangzhou;
  final CgyyCancelExecutor? onCgyyCancel;
  final CgyyReservationExecutor? onCgyySubmit;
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
  final AppUpdateControls? appUpdate;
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
  final Future<BridgeCacheUsage> Function(String)? onReadCacheUsage;
  final Future<CacheClearOutcome> Function(String)? onClearBusinessCache;
  final Future<ReadResult<List<Term>>> Function(bool)? onLoadExamTerms;
  final Future<ReadResult<List<Term>>> Function(bool)? onLoadScheduleTerms;
  final Future<ReadResult<List<Week>>> Function(String, bool)?
  onLoadScheduleWeeks;
  final Map<String, ScheduleImportState> scheduleImports;
  final Future<void> Function(String)? onSaveScheduleImport;
  final ValueChanged<String>? onCancelScheduleImport;
  final Future<String?> Function()? onLoadAppVersion;
  final ReadHealthCloud? healthCloudRead;
  final ReadDormitory? dormitoryRead;
  final FinanceService? financeService;
  final Future<bool> Function(AppLink)? onOpenAppLink;
  final LibraryLoansReader? readLibraryLoans;
  final LibraryLoanRenewExecutor? onLibraryLoanRenew;
  final GradesAggregateLoader? onLoadAllGrades;
  final GradeScoreNotice? gradeScoreNotice;
  final VoidCallback? onConsumeGradeScoreNotice;
  final Future<void> Function(FeatureId feature, FeatureQuery query)?
  onFeatureQuery;
  final Future<ActionResult> Function(WriteOperation operation, int courseId)?
  onBykcCourseAction;
  final BykcSignExecutor? onBykcSign;
  final SigninCallbacks signin;
  final LibbookReserveExecutor? onLibbookReserve;
  final LibbookCancelExecutor? onLibbookCancel;
  final EvaluationSubmitExecutor? onEvaluationSubmit;
  final SpocFilesAccess? spocFiles;
  final SpocClassroomAccess? classroomAccess;
  final SpocSubmitExecutor? onSpocSubmit;
  final SpocSubmitFilePicker? onPickSpocFile;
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
    initialDestination: initialDestination,
    host: _FixtureShellHost(
      this,
      resolvedHomeState: resolvedHomeState,
      onRefreshHomeOverride: onRefreshHomeOverride,
      onRetryHomeSourceOverride: onRetryHomeSourceOverride,
    ),
  );
}

final class _FixtureShellHost implements UbaaShellHost {
  const _FixtureShellHost(
    this._f, {
    HomeState? resolvedHomeState,
    Future<void> Function()? onRefreshHomeOverride,
    Future<void> Function(FeatureId)? onRetryHomeSourceOverride,
  }) : _resolvedHomeState = resolvedHomeState,
       _onRefreshHomeOverride = onRefreshHomeOverride,
       _onRetryHomeSourceOverride = onRetryHomeSourceOverride;

  final ShellFixture _f;
  final HomeState? _resolvedHomeState;
  final Future<void> Function()? _onRefreshHomeOverride;
  final Future<void> Function(FeatureId)? _onRetryHomeSourceOverride;

  @override
  UserSummary? get user => _f.user;
  @override
  bool get connecting => _f.connecting;
  @override
  String? get connectionStatus => _f.connectionStatus;
  @override
  VoidCallback? get onReconnect => _f.onReconnect;
  @override
  ValueChanged<BuildContext>? get onCompleteLogin => _f.onCompleteLogin;
  @override
  Future<void> logout() => _f.onLogout();
  @override
  Future<void> logoutAndClearAccount() => _f.onLogoutAndClearAccount();
  @override
  String Function()? get readDiagnostics => _f.onReadDiagnostics;
  @override
  Future<void> Function()? get resetNetworkRouting => _f.onResetNetworkRouting;

  @override
  int get readCacheEpoch => _f.readCacheEpoch;
  @override
  int get businessCacheEpoch => _f.businessCacheEpoch;
  @override
  int get localPreferencesRevision => _f.localPreferencesRevision;
  @override
  String? get cacheAccountId => _f.cacheAccountId;
  @override
  bool get canClearBusinessCache => _f.canClearBusinessCache;
  @override
  Map<FeatureId, int> get featureMutations => const {};
  @override
  Future<BridgeCacheUsage> Function(String)? get readCacheUsage =>
      _f.onReadCacheUsage;
  @override
  Future<CacheClearOutcome> Function(String)? get clearBusinessCache =>
      _f.onClearBusinessCache;

  @override
  bool get writesEnabled => _f.writeEnabled;
  @override
  Future<ActionResult> Function(BhpanMutation)? get bhpanWrite =>
      _f.onBhpanWrite;
  @override
  Future<void> Function(WriteOperation)? get onWriteCompleted =>
      _f.onWriteCompleted;

  @override
  ResourceStore? get store => _f.store;
  @override
  Map<FeatureId, FeatureSnapshot> get snapshots => _f.snapshots;
  @override
  Map<FeatureId, ValueListenable<FeatureSnapshot>> get snapshotListenables =>
      _f.snapshotListenables;
  @override
  Future<void> refresh() => _f.onRefresh();
  @override
  Future<void> retryFeature(FeatureId feature) => _f.onRetryFeature(feature);
  @override
  Future<void> Function(FeatureId, FeatureQuery)? get queryFeature =>
      _f.onFeatureQuery;
  @override
  void Function(FeatureId)? get onFeatureEnter => null;
  @override
  void Function(FeatureId)? get onFeatureExit => null;
  @override
  int get agendaEpoch => _f.agendaEpoch;

  @override
  HomeState? get homeState => _resolvedHomeState ?? _f.homeState;
  @override
  ValueListenable<HomeState>? get homeStateListenable => _f.homeStateListenable;
  @override
  ValueListenable<SyncActivity>? get homeActivity => _f.homeActivity;
  @override
  Clock? get homeClock => _f.homeClock;
  @override
  Future<void> Function()? get onRefreshHome =>
      _onRefreshHomeOverride ?? _f.onRefreshHome;
  @override
  Future<void> Function(FeatureId)? get onRetryHomeSource =>
      _onRetryHomeSourceOverride ?? _f.onRetryHomeSource;
  @override
  ValueChanged<bool>? get onHomeVisibilityChanged => _f.onHomeVisibilityChanged;
  @override
  ValueChanged<String>? get onFeatureOpened => _f.onFeatureOpened;
  @override
  Future<List<FeatureId>> Function()? get loadRecentFeatures =>
      _f.onLoadRecentFeatures;
  @override
  Future<void> Function(List<FeatureId>)? get saveRecentFeatures =>
      _f.onSaveRecentFeatures;

  @override
  ValueListenable<CourseHubSnapshot>? get courseHub => _f.courseHub;
  @override
  VoidCallback? get onEnterCourseHub => _f.onNeedCourseHub;
  @override
  VoidCallback? get onLeaveCourseHub => _f.onLeaveCourseHub;
  @override
  Future<void> Function()? get refreshCourseHub => _f.onRefreshCourseHub;
  @override
  SetJudgeLink? get setCourseHubJudgeLink => _f.onSetJudgeLink;

  @override
  BhpanService? get bhpanService => _f.bhpanService;
  @override
  Future<BhpanLocalFile?> Function()? get pickBhpanFile => _f.onPickBhpanFile;
  @override
  Future<BhpanDownloadDestination?> Function(String, bool Function())?
  get pickBhpanDownload => _f.onPickBhpanDownload;
  @override
  Future<BhpanDownloadDestination?> Function(String, bool Function())?
  get previewBhpanFile => _f.onPreviewBhpanFile;
  @override
  UiError Function(BhpanService, Object, StackTrace)?
  get recordBhpanDeliveryFailure => _f.onBhpanDeliveryFailure;
  @override
  CloudPrintAccess? get cloudPrintService => _f.cloudPrintService;

  @override
  CampusAccountService? get campusAccountService => _f.campusAccountService;
  @override
  ValueListenable<CampusAccountOverview>? get campusOverview =>
      _f.campusOverview;
  @override
  ValueChanged<bool>? get onCampusVisibilityChanged => null;
  @override
  IhomeService? get ihomeService => _f.ihomeService;
  @override
  ReadHealthCloud? get healthCloudRead => _f.healthCloudRead;
  @override
  ReadDormitory? get dormitoryRead => _f.dormitoryRead;
  @override
  FinanceService? get financeService => _f.financeService;

  @override
  LibraryLoansReader? get readLibraryLoans => _f.readLibraryLoans;
  @override
  ValueChanged<bool>? get onLoansVisibilityChanged => null;
  @override
  LibraryLoanRenewExecutor? get libraryLoanRenew => _f.onLibraryLoanRenew;
  @override
  LibbookReserveExecutor? get libbookReserve => _f.onLibbookReserve;
  @override
  LibbookCancelExecutor? get libbookCancel => _f.onLibbookCancel;

  @override
  AppServiceControls? get appService => _f.appService;
  @override
  AppServiceNotices? get appNotices => _f.appNotices;
  @override
  AppUpdateControls? get appUpdate => _f.appUpdate;
  @override
  Future<String?> Function()? get loadAppVersion => _f.onLoadAppVersion;
  @override
  Future<bool> Function(AppLink)? get openAppLink => _f.onOpenAppLink;
  @override
  UiAppearanceSettings get appearance => _f.appearance;

  @override
  Map<String, String> get placePreferences => _f.placePreferences;
  @override
  Future<void> Function(String, String)? get savePlacePreference =>
      _f.onSavePlacePreference;
  @override
  Future<BykcCourseFilters?> Function()? get loadBykcFilters =>
      _f.onLoadBykcFilters;
  @override
  Future<void> Function(BykcCourseFilters)? get saveBykcFilters =>
      _f.onSaveBykcFilters;

  @override
  AgendaAccess get agenda => _f.agenda;
  @override
  Future<ReadResult<List<Term>>> Function(bool)? get loadExamTerms =>
      _f.onLoadExamTerms;
  @override
  Future<ReadResult<List<Term>>> Function(bool)? get loadScheduleTerms =>
      _f.onLoadScheduleTerms;
  @override
  Future<ReadResult<List<Week>>> Function(String, bool)?
  get loadScheduleWeeks => _f.onLoadScheduleWeeks;
  @override
  Map<String, ScheduleImportState> get scheduleImports => _f.scheduleImports;
  @override
  Future<void> Function(String)? get saveScheduleImport =>
      _f.onSaveScheduleImport;
  @override
  ValueChanged<String>? get cancelScheduleImport => _f.onCancelScheduleImport;
  @override
  GradesAggregateLoader? get loadAllGrades => _f.onLoadAllGrades;
  @override
  GradeScoreNotice? get gradeScoreNotice => _f.gradeScoreNotice;
  @override
  VoidCallback? get consumeGradeScoreNotice => _f.onConsumeGradeScoreNotice;
  @override
  Future<YgdkReminderSettings> Function()? get loadYgdkReminder =>
      _f.onLoadYgdkReminder;
  @override
  Future<void> Function(YgdkReminderSettings)? get saveYgdkReminder =>
      _f.onSaveYgdkReminder;
  @override
  ValueChanged<YgdkReminderSettings?>? get publishYgdkReminder =>
      _f.onPublishYgdkReminder;
  @override
  YgdkSubmitExecutor? get ygdkSubmit => _f.onYgdkSubmit;
  @override
  YgdkPhotoPicker? get ygdkPickPhoto => _f.onYgdkPickPhoto;
  @override
  YgdkPhotoPicker? get ygdkCapturePhoto => _f.onYgdkCapturePhoto;
  @override
  CgyyLockDisplayOpen? get cgyyOpenLockDisplay => _f.onCgyyOpenLockDisplay;
  @override
  CgyyLockDisplayRead? get cgyyReadLockDisplay => _f.onCgyyReadLockDisplay;
  @override
  Future<ReadResult<CgyyPurposeTypes>> Function(bool)? get cgyyLoadPurposes =>
      _f.onCgyyLoadPurposes;
  @override
  Future<CgyyReservationDefaults?> Function()? get cgyyLoadDefaults =>
      _f.onCgyyLoadDefaults;
  @override
  Future<void> Function(CgyyReservationDefaults)? get cgyySaveDefaults =>
      _f.onCgyySaveDefaults;
  @override
  HangzhouCgyyShellCallbacks? get cgyyHangzhou => _f.cgyyHangzhou;
  @override
  CgyyCancelExecutor? get cgyyCancel => _f.onCgyyCancel;
  @override
  CgyyReservationExecutor? get cgyySubmit => _f.onCgyySubmit;
  @override
  SigninCallbacks get signin => _f.signin;
  @override
  EvaluationSubmitExecutor? get evaluationSubmit => _f.onEvaluationSubmit;
  @override
  SpocFilesAccess? get spocFiles => _f.spocFiles;
  @override
  SpocClassroomAccess? get classroomAccess => _f.classroomAccess;
  @override
  SpocSubmitExecutor? get spocSubmit => _f.onSpocSubmit;
  @override
  SpocSubmitFilePicker? get pickSpocFile => _f.onPickSpocFile;
  @override
  Future<ActionResult> Function(WriteOperation, int)? get bykcCourseAction =>
      _f.onBykcCourseAction;
  @override
  BykcSignExecutor? get bykcSign => _f.onBykcSign;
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
    this.store,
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
  final Future<ReadResult<List<Week>>> Function(HomeSupplement, bool)?
  Function()
  loadSupplement;
  final YgdkReminderSettings Function() reminder;
  final bool Function() isActive;
  final void Function(VoidCallback) applyState;
  final ResourceStore? Function()? store;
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

  DateTime? _latestUpdatedAt(
    Iterable<FeatureSnapshot> items,
    ResourceStore? currentStore,
  ) {
    DateTime? latest;
    void consider(DateTime? t) {
      if (t != null && (latest == null || t.isAfter(latest!))) {
        latest = t;
      }
    }

    for (final s in items) {
      consider(s.updatedAt);
    }
    if (currentStore != null) {
      for (final slot in <SlotState<dynamic>>[
        currentStore.scheduleToday.value,
        currentStore.scheduleWeeks.value,
        currentStore.spocAssignments.value,
        currentStore.judgeSummaries.value,
        currentStore.ygdk.value,
        currentStore.bykcChosen.value,
        currentStore.cgyyOrders.value,
        currentStore.signinToday.value,
        currentStore.exams.value,
      ]) {
        consider(slot.updatedAt);
      }
    }
    return latest;
  }

  SlotState<ReadResult<BridgeTodaySchedule>> _resolveScheduleSlot(
    Map<FeatureId, FeatureSnapshot> currentSnapshots,
    ResourceStore? currentStore,
    String date,
  ) {
    final storeSlot = currentStore?.scheduleToday.value;
    final SlotState<ReadResult<BridgeTodaySchedule>> raw;
    if (storeSlot != null &&
        (storeSlot.hasData || storeSlot.isBusy || storeSlot.issue != null)) {
      raw = storeSlot;
    } else {
      final snap = currentSnapshots[FeatureId.schedule];
      if (snap == null || snap.status == FeatureLoadStatus.loading) {
        raw = const SlotState<ReadResult<BridgeTodaySchedule>>(
          activity: SyncActivity.initialLoading,
        );
      } else if (snap.status == FeatureLoadStatus.idle) {
        raw = const SlotState<ReadResult<BridgeTodaySchedule>>();
      } else if (snap.status == FeatureLoadStatus.failure) {
        raw = SlotState<ReadResult<BridgeTodaySchedule>>(
          issue: snap.error,
          updatedAt: snap.updatedAt,
        );
      } else {
        raw = SlotState<ReadResult<BridgeTodaySchedule>>(
          data: ReadResult<BridgeTodaySchedule>(
            data: BridgeTodaySchedule(classes: const [], date: date),
            evidence: snap.evidence,
            resolvedRoute: snap.resolvedRoute,
          ),
          updatedAt: snap.updatedAt,
          stale: snap.status == FeatureLoadStatus.stale,
          issue: snap.error,
        );
      }
    }
    final scopeDate = raw.data?.evidence?.scopeDate;
    if (checkScheduleScopeDate && scopeDate != null && scopeDate != date) {
      return const SlotState<ReadResult<BridgeTodaySchedule>>(stale: true);
    }
    return raw;
  }

  HomeState _buildHomeState({
    required DateTime now,
    required String date,
    required Map<FeatureId, FeatureSnapshot> currentSnapshots,
    required SlotState<ReadResult<BridgeTodaySchedule>> scheduleSlot,
    required SlotState<ReadResult<List<Week>>>? scheduleWeeksSlot,
    required ResourceStore? currentStore,
    required List<HomeTodo> todos,
    required bool projected,
    required bool busy,
    Object? projectionFailure,
  }) {
    final weeks = scheduleWeeksSlot ?? currentStore?.scheduleWeeks.value;
    final currentWeek = weeks?.data?.data.where((w) => w.curWeek).firstOrNull;
    return HomeState(
      now: now,
      schedule: HomeScheduleState(
        date: date,
        slot: scheduleSlot,
        week: currentWeek,
      ),
      scheduleWeeks: weeks,
      spocAssignments: currentStore?.spocAssignments.value,
      judgeSummaries: currentStore?.judgeSummaries.value,
      ygdk: currentStore?.ygdk.value,
      bykcChosen: currentStore?.bykcChosen.value,
      cgyyOrders: currentStore?.cgyyOrders.value,
      signinToday: currentStore?.signinToday.value,
      exams: currentStore?.exams.value,
      todos: todos,
      projected: projected,
      projectionFailure: projectionFailure,
      busy: busy,
      updatedAt: _latestUpdatedAt(currentSnapshots.values, currentStore),
    );
  }

  void recompute() {
    if (shouldSkip?.call() ?? false) return;
    final currentSnapshots = snapshots();
    final currentStore = store?.call();
    final now = (homeClock() ?? clock).now();
    final date = _formatDate(now);
    final scheduleSlot = _resolveScheduleSlot(
      currentSnapshots,
      currentStore,
      date,
    );
    final busy =
        currentSnapshots.values.any(
          (s) => s.status == FeatureLoadStatus.loading,
        ) ||
        scheduleSlot.isBusy;
    final activeReader = reader();
    final activeSupplement = deferSupplements ? null : loadSupplement();
    final previousProjected = _generation > 0 && (state?.projected ?? false);
    final next = _buildHomeState(
      now: now,
      date: date,
      currentSnapshots: currentSnapshots,
      scheduleSlot: scheduleSlot,
      scheduleWeeksSlot: _generation > 0 ? state?.scheduleWeeks : null,
      currentStore: currentStore,
      todos: _generation > 0 ? (state?.todos ?? const []) : const [],
      projected: previousProjected || activeReader == null,
      busy: busy,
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
          scheduleSlot,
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
    SlotState<ReadResult<BridgeTodaySchedule>> scheduleSlot,
    bool busy,
    HomeTodoReader? activeReader,
    Future<ReadResult<List<Week>>> Function(HomeSupplement, bool)?
    activeSupplement,
  ) async {
    SlotState<ReadResult<List<Week>>>? weeksSlot = state?.scheduleWeeks;
    if (activeSupplement != null) {
      try {
        final result = await activeSupplement(
          HomeSupplement.currentWeek,
          false,
        );
        weeksSlot = SlotState<ReadResult<List<Week>>>(
          data: result,
          updatedAt: now,
          issue: result.partialError,
        );
      } catch (e) {
        if (e is UiError) {
          weeksSlot = SlotState<ReadResult<List<Week>>>(issue: e);
        }
      }
    }
    HomeTodoProjection? projection;
    Object? failure;
    var superseded = false;
    final currentStore = store?.call();
    if (activeReader != null) {
      try {
        final resolvedWeeks = weeksSlot ?? currentStore?.scheduleWeeks.value;
        projection = await activeReader(
          HomeTodoRequest(
            spocAssignments: currentStore?.spocAssignments.value,
            judgeSummaries: currentStore?.judgeSummaries.value,
            ygdk: currentStore?.ygdk.value,
            signinToday: currentStore?.signinToday.value,
            cgyyOrders: currentStore?.cgyyOrders.value,
            bykcChosen: currentStore?.bykcChosen.value,
            exams: currentStore?.exams.value,
            now: now,
            accountId: accountId(),
            currentWeek: resolvedWeeks?.data?.data
                .where((w) => w.curWeek)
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
            scheduleSlot,
            busy,
            activeReader,
            activeSupplement,
          ),
        );
      });
      return;
    }
    applyState(() {
      final next = _buildHomeState(
        now: now,
        date: date,
        currentSnapshots: currentSnapshots,
        scheduleSlot: scheduleSlot,
        scheduleWeeksSlot: weeksSlot,
        currentStore: currentStore,
        todos: projection?.todos ?? state?.todos ?? const [],
        projected: activeReader == null || projection != null,
        projectionFailure: failure,
        busy: busy,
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
  final Future<ReadResult<List<Week>>> Function(HomeSupplement, bool)?
  loadSupplement;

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
    store: () => widget.fixture.store,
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
