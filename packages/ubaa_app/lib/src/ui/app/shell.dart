import 'dart:async';
import 'dart:math' as math;
import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:ubaa_app/domain.dart';
import '../common/feature_detail.dart'
    show FeatureDetailView, FeatureSearchMemoryScope;
import '../common/feature_feed_controller.dart';
import '../features/agenda/format.dart' show AgendaAccess, AgendaLiveState;
import '../features/agenda/view.dart';
import '../features/assistant/assistant_shell.dart';
import '../features/assistant/controls.dart';
import '../features/assistant/entry.dart';
import '../features/bhpan/view.dart' show BhpanAccess, BhpanBackHandle;
import '../features/bhpan/write_flow.dart';
import '../features/bykc/agenda_conflicts.dart';
import '../features/bykc/detail_view.dart';
import '../features/bykc/write_coordinator.dart';
import '../features/cgyy/detail_view.dart' show CgyyDetailView;
import '../features/cloud_print/access.dart' show CloudPrintAccess;
import '../features/course_hub/entries.dart';
import '../features/course_hub/navigation.dart';
import '../features/course_hub/pages.dart' show SetJudgeLink;
import '../features/course_hub/study_root.dart';
import '../features/coursework/assignment_view.dart' show AssignmentDetailView;
import '../features/coursework/spoc_classroom_access.dart'
    show SpocClassroomAccess;
import '../features/coursework/spoc_files_access.dart' show SpocFilesAccess;
import '../features/evaluation/detail_view.dart' show EvaluationDetailView;
import '../features/exam/detail_view.dart' show ExamDetailView;
import '../features/grades/detail_view.dart' show GradesDetailView;
import '../features/home/shell_helpers.dart';
import '../features/home/shortcuts.dart';
import '../features/home/ygdk_schedule.dart';
import '../features/libbook/detail_view.dart' show LibbookDetailView;
import '../features/repair/access.dart' show RepairAccess;
import '../features/schedule/detail_view.dart' show ScheduleDetailView;
import '../features/signin/detail_view.dart' show SigninDetailView;
import '../features/ygdk/detail_view.dart' show YgdkDetailView;
import '../shared/app_bar_slot.dart' show UiAppBarSlot;
import '../shared/create_button.dart' show UiCreateButtonHost;
import '../shared/dialogs/confirmation.dart';
import '../shared/feature_catalog.dart' show UiDestination;
import '../shared/feedback.dart';
import '../shared/layout/rail_identity.dart';
import '../shared/layout/refresh_shortcuts.dart';
import '../shared/place_memory.dart' show UiPlaceKeys, UiPlaceMemory;
import '../shared/refresh.dart' show PullToRefresh;
import '../shared/sync_status.dart' show uiIsTouchPlatform;
import '../theme.dart' show UbaaTheme, UiAppearanceSettings;
import '../write_callbacks.dart';
import 'about.dart' show AboutView;
import 'account/account_scope.dart' show AccountScopeScope;
import 'account/campus_account_loader.dart';
import 'account/me.dart' show MeView;
import 'app_service/notices.dart' show AppServiceNotices;
import 'app_service/settings.dart' show AppServiceControls;
import 'app_service/update_controls.dart' show AppUpdateControls;
import 'bykc_preferences.dart';
import 'home.dart'
    show FeatureGridView, HomeView, HomeViewState, uiBuildCampusTab;
import 'navigation/bottom_bar.dart'
    show uiShellBottomBar, uiShellBottomBarHeight;
import 'navigation/content.dart' show uiShellPane;
import 'navigation/header.dart' show UiShellHeaderSpec;
import 'navigation/rail.dart' show uiShellRail;
import 'navigation/shell_utility.dart';
import 'navigation/sync.dart';
import 'navigation/tab_navigator.dart';
import 'preferences/places.dart';
import 'preferences/recent_features.dart';
import 'profile.dart' show ProfileView;

part 'shell_write.dart';
part 'shell_navigation.dart';
part 'shell_course_hub.dart';
part 'shell_reminders.dart';
part 'shell_feature_pages.dart';
part 'shell_sync.dart';

/// 主界面所需的单一宿主接口：生产由 `AuthenticatedHost` 实现，隔离界面测试由夹具实现。
abstract interface class UbaaShellHost {
  UserSummary? get user;
  bool get connecting;
  String? get connectionStatus;
  VoidCallback? get onReconnect;
  ValueChanged<BuildContext>? get onCompleteLogin;
  Future<void> logout();
  Future<void> logoutAndClearAccount();
  String Function()? get readDiagnostics;
  Future<void> Function()? get resetNetworkRouting;

  int get readCacheEpoch;
  int get businessCacheEpoch;
  int get localPreferencesRevision;
  String? get cacheAccountId;
  bool get canClearBusinessCache;
  Map<FeatureId, int> get featureMutations;
  Future<CacheUsageSummary> Function(String)? get readCacheUsage;
  Future<CacheClearOutcome> Function(String)? get clearBusinessCache;

  bool get writesEnabled;
  Future<ActionResult> Function(BhpanMutation)? get bhpanWrite;
  Future<void> Function(WriteOperation)? get onWriteCompleted;

  Map<FeatureId, FeatureSnapshot> get snapshots;
  Map<FeatureId, ValueListenable<FeatureSnapshot>> get snapshotListenables;
  Future<void> refresh();
  Future<void> retryFeature(FeatureId feature);
  Future<void> Function(FeatureId, FeatureQuery)? get queryFeature;
  void Function(FeatureId)? get onFeatureEnter;
  void Function(FeatureId)? get onFeatureExit;
  int get agendaEpoch;

  HomeState? get homeState;
  ValueListenable<HomeState>? get homeStateListenable;
  ValueListenable<SyncActivity>? get homeActivity;
  Clock? get homeClock;
  Future<void> Function()? get onRefreshHome;
  Future<void> Function(FeatureId)? get onRetryHomeSource;
  ValueChanged<bool>? get onHomeVisibilityChanged;
  ValueChanged<String>? get onFeatureOpened;
  Future<List<FeatureId>> Function()? get loadRecentFeatures;
  Future<void> Function(List<FeatureId>)? get saveRecentFeatures;

  ValueListenable<CourseHubSnapshot>? get courseHub;
  VoidCallback? get onEnterCourseHub;
  VoidCallback? get onLeaveCourseHub;
  Future<void> Function()? get refreshCourseHub;
  SetJudgeLink? get setCourseHubJudgeLink;

  BhpanService? get bhpanService;
  Future<BhpanLocalFile?> Function()? get pickBhpanFile;
  Future<BhpanDownloadDestination?> Function(String, bool Function())?
  get pickBhpanDownload;
  Future<BhpanDownloadDestination?> Function(String, bool Function())?
  get previewBhpanFile;
  UiError Function(BhpanService, Object, StackTrace)?
  get recordBhpanDeliveryFailure;
  CloudPrintAccess? get cloudPrintService;

  CampusAccountService? get campusAccountService;
  ValueListenable<CampusAccountOverview>? get campusOverview;
  ValueChanged<bool>? get onCampusVisibilityChanged;
  IhomeService? get ihomeService;
  RepairAccess? get repairAccess;
  ReadHealthCloud? get healthCloudRead;
  ReadDormitory? get dormitoryRead;
  FinanceService? get financeService;

  LibraryLoansReader? get readLibraryLoans;
  ValueChanged<bool>? get onLoansVisibilityChanged;
  LibraryLoanRenewExecutor? get libraryLoanRenew;
  LibbookReserveExecutor? get libbookReserve;
  LibbookCancelExecutor? get libbookCancel;

  AppServiceControls? get appService;
  AppServiceNotices? get appNotices;
  AppUpdateControls? get appUpdate;
  Future<String?> Function()? get loadAppVersion;
  Future<bool> Function(AppLink)? get openAppLink;
  UiAppearanceSettings get appearance;

  Map<String, String> get placePreferences;
  Future<void> Function(String, String)? get savePlacePreference;
  Future<BykcCourseFilters?> Function()? get loadBykcFilters;
  Future<void> Function(BykcCourseFilters)? get saveBykcFilters;

  AgendaAccess get agenda;
  Future<FeatureResult> Function(bool)? get loadExamTerms;
  Future<FeatureResult> Function(bool)? get loadScheduleTerms;
  Future<FeatureResult> Function(String, bool)? get loadScheduleWeeks;
  Map<String, ScheduleImportState> get scheduleImports;
  Future<void> Function(String)? get saveScheduleImport;
  ValueChanged<String>? get cancelScheduleImport;
  GradesAggregateLoader? get loadAllGrades;
  GradeScoreNotice? get gradeScoreNotice;
  VoidCallback? get consumeGradeScoreNotice;
  Future<YgdkReminderSettings> Function()? get loadYgdkReminder;
  Future<void> Function(YgdkReminderSettings)? get saveYgdkReminder;
  ValueChanged<YgdkReminderSettings?>? get publishYgdkReminder;
  YgdkSubmitExecutor? get ygdkSubmit;
  YgdkPhotoPicker? get ygdkPickPhoto;
  YgdkPhotoPicker? get ygdkCapturePhoto;
  CgyyLockDisplayOpen? get cgyyOpenLockDisplay;
  CgyyLockDisplayRead? get cgyyReadLockDisplay;
  Future<FeatureResult> Function(bool)? get cgyyLoadPurposes;
  Future<CgyyReservationDefaults?> Function()? get cgyyLoadDefaults;
  Future<void> Function(CgyyReservationDefaults)? get cgyySaveDefaults;
  HangzhouCgyyShellCallbacks? get cgyyHangzhou;
  CgyyCancelExecutor? get cgyyCancel;
  CgyyReservationExecutor? get cgyySubmit;
  SigninCallbacks get signin;
  EvaluationSubmitExecutor? get evaluationSubmit;
  SpocFilesAccess? get spocFiles;
  SpocClassroomAccess? get classroomAccess;
  SpocSubmitExecutor? get spocSubmit;
  SpocSubmitFilePicker? get pickSpocFile;
  Future<ActionResult> Function(WriteOperation, int)? get bykcCourseAction;
  BykcSignExecutor? get bykcSign;
}

/// 主界面容器：窄屏使用底部导航，桌面宽屏使用侧边导航，各标签页持有独立嵌套导航栈。
class UbaaMainShell extends StatefulWidget {
  const UbaaMainShell({
    required this.host,
    this.initialDestination = UiDestination.home,
    super.key,
  });

  final UbaaShellHost host;
  final UiDestination initialDestination;

  @override
  State<UbaaMainShell> createState() => _UbaaMainShellState();
}

abstract class WidgetNavigationState extends State<UbaaMainShell> {
  AssistantShell? assistantDevice();

  Future<void> openWidget(
    WidgetLaunch target,
    Future<WeekPresentation?> Function(DateTime) weekOn,
    bool Function() isCurrent,
  );
}

class _UbaaMainShellState extends WidgetNavigationState {
  UbaaShellHost get _host => widget.host;

  @override
  AssistantShell? assistantDevice() {
    if (!mounted || _writeBusy) return null;
    final audience = _accountScope;
    final scope = _contentEpoch, navigation = _navigationGeneration;
    final accountId = _host.cacheAccountId;
    final canClear = _host.canClearBusinessCache;
    bool current() =>
        mounted &&
        !_writeBusy &&
        scope == _contentEpoch &&
        audience == _accountScope &&
        canClear == _host.canClearBusinessCache &&
        accountId == _host.cacheAccountId &&
        navigation == _navigationGeneration;
    final saveRecent = _host.saveRecentFeatures;
    return AssistantShell(
      current: current,
      account: context
          .getInheritedWidgetOfExactType<AccountScopeScope>()
          ?.controls,
      appearance: _host.appearance,
      appService: _host.appService,
      onOpenAppLink: _host.openAppLink,
      cacheAccountId: accountId,
      canClearBusinessCache: canClear,
      onClearBusinessCache: _host.clearBusinessCache,
      hasBhpan: _host.bhpanService != null,
      hasCloudPrint: _host.cloudPrintService != null,
      hasRepair: _host.repairAccess != null,
      hasFinance: _host.financeService != null,
      hasDormitory: _host.dormitoryRead != null,
      hasHealthCloud: _host.healthCloudRead != null,
      canSaveReminder: _host.saveYgdkReminder != null,
      classroomAccess: _host.classroomAccess,
      agendaAccess: _host.agenda,
      pages: AssistantPages(
        context: context,
        courseHub: _host.courseHub,
        onRefreshCourseHub: _host.refreshCourseHub,
        openHub: _openHub,
        diagnostics: _host.readDiagnostics,
        data: _buildProfile(
          dataOnly: false,
          settingsOnly: false,
        ).hasDataSettings,
        loans: _host.readLibraryLoans != null,
      ),
      reminder: (
        enabled: _effectiveReminder?.enabled,
        value: () => _reminderSettings,
        save: (value) async {
          await _saveReminderSettings(value);
          return current() &&
              _reminderError == null &&
              _effectiveReminder?.enabled == value.enabled;
        },
      ),
      tab: _selectTab,
      utility: _openUtility,
      feature: _openFeatureList,
      resetRoute: _host.resetNetworkRouting,
      resetRecent: saveRecent == null
          ? null
          : () async {
              _recentRevision++;
              await saveRecent(const []);
              if (current()) _setRecentFeatures([]);
            },
      resetBoya:
          _host.saveBykcFilters == null ||
              !featureAudience(FeatureId.bykc).matches(_accountScope)
          ? null
          : () async {
              await _saveBykcFilters(const BykcCourseFilters.defaults());
              if (_bykcPrefs.error != null) throw const AiException('筛选偏好未能保存');
            },
    );
  }

  @override
  Future<void> openWidget(
    WidgetLaunch target,
    Future<WeekPresentation?> Function(DateTime) weekOn,
    bool Function() isCurrent,
  ) async {
    final scope = _contentEpoch;
    final navigation = ++_navigationGeneration;
    bool current() =>
        mounted &&
        isCurrent() &&
        scope == _contentEpoch &&
        navigation == _navigationGeneration &&
        !_writeBusy;
    if (!current() || target.target == 'home') return;
    switch (target.target) {
      case 'schedule' || 'feature':
        final nav =
            target.navigation ?? await target.scheduleNavigation(weekOn);
        if (!current()) return;
        _wideAbout = false;
        if (nav != null) {
          _openHomeNavigation(nav, replaceTopFeature: true);
        } else {
          _openFeatureList(FeatureId.schedule);
        }
      case 'agendaTodo' || 'agenda':
        _openAgenda(target.date);
    }
  }

  // 页面内容只随账号、路线策略和明确清理变化；网络请求代次独立推进。
  int _contentEpoch = 0;
  int _navEpoch = 0;
  int _navigationGeneration = 0;
  int _nextRouteId = 0;
  Object get _pageContentScope => (
    _host.cacheAccountId ?? _host.user?.accountScope ?? _host.user?.username,
    _host.businessCacheEpoch,
  );
  HomeState? get _effectiveHomeState =>
      _host.homeStateListenable?.value ?? _host.homeState;
  List<FeatureId> _recentFeatures = [];
  int _recentRevision = 0;
  void _setRecentFeatures(List<FeatureId> value) {
    setState(() => _recentFeatures = value);
  }

  Future<void> _loadRecentFeatures() {
    final revision = _recentRevision;
    return loadShellRecentFeatures(
      load: _host.loadRecentFeatures,
      save: _host.saveRecentFeatures,
      isCurrent: () => mounted && revision == _recentRevision,
      currentFeatures: () => _recentFeatures,
      apply: _setRecentFeatures,
    );
  }

  void _recordFeatureVisit(FeatureId feature) => recordShellFeatureVisit(
    feature: feature,
    currentFeatures: _recentFeatures,
    apply: _setRecentFeatures,
    save: _host.saveRecentFeatures,
  );

  void _updatePlaces(UbaaMainShell oldWidget) => syncShellPlaces(
    _places,
    _host.placePreferences,
    reset: oldWidget.host.placePreferences != _host.placePreferences,
  );

  void _savePlace(String key, String value) =>
      saveShellPlace(_places, _host.savePlacePreference, key, value);

  void _saveHomeShortcuts(String value) {
    if (!mounted) return;
    setState(() => _savePlace(UiPlaceKeys.homeShortcuts, value));
  }

  YgdkReminderSettings? _reminderSettings;
  final _ygdkSchedule = YgdkScheduleCheck();
  bool? _publishedReminderEnabled;
  AccountScope _accountScope = initialAccountScope;

  String? _reminderError;
  int _reminderRevision = 0;
  final _bykcPrefs = BykcFilterPreferences();

  Future<void> _loadBykcFilters() {
    return _bykcPrefs.load(
      reader: _host.loadBykcFilters,
      isCurrentAccount: () => mounted,
      notify: () {
        if (mounted) _updateShell(() {});
      },
    );
  }

  Future<void> _saveBykcFilters(BykcCourseFilters value) {
    return _bykcPrefs.save(
      next: value,
      writer: _host.saveBykcFilters,
      isCurrentAccount: () => mounted,
      notify: () {
        if (mounted) _updateShell(() {});
      },
    );
  }

  late int _selectedIndex;
  bool _wideAbout = false;
  bool _onNegativeOneScreen = false;
  bool _hadAssistantEntry = false;
  late final PageController _negativeOneController = PageController(
    initialPage: 1,
  );
  late Set<UiDestination> _visitedTabs;
  late Map<UiDestination, GlobalKey<NavigatorState>> _tabNavKeys;
  late Map<UiDestination, TabRouteObserver> _tabObservers;
  final _featureMemory = FeatureViewMemory();
  final _featureControllers = <(FeatureId, FeatureFeedController)>[];
  final _bykcWriter = BykcWriteCoordinator();

  final _navRevision = ValueNotifier<int>(0);
  final _bottomBarVisible = ValueNotifier<bool>(true);
  final _rootCanPop = ValueNotifier<bool>(true);
  bool _navSyncScheduled = false;
  int _envRevision = 0;
  final _appBarSlot = ValueNotifier<Map<FeatureId, Widget>>(const {});
  late final _places = <String, String>{..._host.placePreferences};
  bool _cgyyOnlyAvailable = true;
  HangzhouCgyyShellCallbacks? _lastHangzhouCallbacks;
  HangzhouCgyyWriteCallbacks? _hangzhouCallbacks;
  final _bhpanModalScope = ValueNotifier<int>(0);
  final _bhpanBack = BhpanBackHandle();
  final _homeKey = GlobalKey<HomeViewState>();

  FeatureId? _reportedFeature;
  bool _reportedMeVisible = false;
  bool _reportedLoansVisible = false;
  bool _reportedHubVisible = false;

  int _pulling = 0;
  Future<void> _pull(Future<void> Function() refresh) async {
    _updateShell(() => _pulling++);
    try {
      await refresh();
    } finally {
      if (mounted) _updateShell(() => _pulling--);
    }
  }

  late final _campusLoader = CampusAccountLoader(
    service: _host.campusAccountService,
    now: () => (_host.homeClock ?? clock).now(),
    changed: () => mounted ? _updateShell(() {}) : null,
  );

  void _updateShell(VoidCallback change) {
    setState(change);
    _syncNavNotifiers();
  }

  void _initNavContainers() {
    _tabNavKeys = {
      for (final tab in UiDestination.values) tab: GlobalKey<NavigatorState>(),
    };
    _tabObservers = {
      for (final tab in UiDestination.values)
        tab: TabRouteObserver(onChanged: _onRouteStackChanged),
    };
  }

  void _disposeNavObservers() {
    for (final observer in _tabObservers.values) {
      observer.dispose();
    }
  }

  int _lockRefreshRevision = 0;
  void _refreshLockDisplay() => _updateShell(() => _lockRefreshRevision++);

  WriteOperation? _directWriteActive;
  void _setDirectWriteActive(WriteOperation? operation) =>
      _updateShell(() => _directWriteActive = operation);
  (WriteOperation, int)? _bykcWriteActive;
  void _setBykcWriteActive((WriteOperation, int)? action) =>
      _updateShell(() => _bykcWriteActive = action);

  @override
  void initState() {
    super.initState();
    _selectedIndex = widget.initialDestination.index;
    _visitedTabs = {widget.initialDestination};
    _rootCanPop.value = _selectedIndex == UiDestination.home.index;
    _initNavContainers();
    _reportedMeVisible = _selectedIndex == UiDestination.me.index;
    _reportedHubVisible = _selectedIndex == UiDestination.study.index;
    if (_reportedHubVisible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _reportedHubVisible) _host.onEnterCourseHub?.call();
      });
    }
    _checkYgdkSchedule();
    unawaited(_loadReminderSettings());
    unawaited(_loadBykcFilters());
    unawaited(_loadRecentFeatures());
    if (_reportedMeVisible) {
      _host.onCampusVisibilityChanged?.call(true);
      _afterCampusFrame(_ensureCampusAccountLoaded);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateCampusArea();
  }

  @override
  void didUpdateWidget(covariant UbaaMainShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    _checkYgdkSchedule();
    final accountChanged =
        oldWidget.host.cacheAccountId != _host.cacheAccountId;
    final contentChanged =
        accountChanged ||
        oldWidget.host.businessCacheEpoch != _host.businessCacheEpoch;
    if (contentChanged) _contentEpoch++;
    if (accountChanged) {
      _disposeNavObservers();
      _navEpoch++;
      _selectedIndex = widget.initialDestination.index;
      _wideAbout = false;
      _onNegativeOneScreen = false;
      if (_negativeOneController.hasClients) {
        _negativeOneController.jumpToPage(1);
      }
      _visitedTabs = {widget.initialDestination};
      _featureMemory.clear();
      _featureControllers.clear();
      _initNavContainers();
      _syncNavNotifiers();
    }
    _updatePlaces(oldWidget);
    if (!identical(oldWidget.host.bhpanService, _host.bhpanService)) {
      _bhpanModalScope.value++;
    }
    final oldCampus = oldWidget.host.campusAccountService;
    final campusChanged =
        contentChanged || !identical(oldCampus, _host.campusAccountService);
    if (campusChanged) _resetCampusAccount(keepContent: !contentChanged);
    if ((_onMeTab || _campusLoader.campusRefreshPending) &&
        (campusChanged || oldWidget.host.connecting && !_host.connecting)) {
      _afterCampusFrame(_ensureCampusAccountLoaded);
    }
    if (contentChanged) {
      _refreshes.clear();
      _bykcWriter.cancel();
      if (!accountChanged) {
        for (final feature in const [
          FeatureId.libbook,
          FeatureId.cgyy,
          FeatureId.hangzhouCgyy,
        ]) {
          _featureMemory.of(feature).activeQuery = null;
        }
      }
    }
    if (oldWidget.host.localPreferencesRevision !=
        _host.localPreferencesRevision) {
      _recentRevision++;
      _bykcPrefs.bumpRevision();
      _reminderRevision++;
      unawaited(_loadRecentFeatures());
      unawaited(_loadBykcFilters());
      unawaited(_loadReminderSettings());
    }
    if (_publishedReminderEnabled != _effectiveReminder?.enabled) {
      _publishReminder();
    }
  }

  void _openGradeNotice() {
    final notice = _host.gradeScoreNotice;
    if (notice == null) return;
    _host.consumeGradeScoreNotice?.call();
    _openHomeNavigation(gradeNoticeTarget(notice));
  }

  void _openFeatureList(FeatureId feature) {
    if (_writeBusy) return;
    final snapshot =
        _host.snapshotListenables[feature]?.value ?? _host.snapshots[feature]!;
    final restoreDetailAsList = uiIsDetailOnlySnapshot(
      snapshot,
      snapshot.readContext?.query,
    );
    if (restoreDetailAsList) {
      _featureMemory.of(feature).activeQuery = null;
    }
    final memory = _featureMemory.of(feature);
    _pushFeatureRoute(
      feature,
      initialQuery: memory.activeQuery,
      forceInitialQuery: false,
      restoreDetailAsList: restoreDetailAsList,
      isRootRoute: true,
      fromHome: false,
      recordVisit: true,
    );
  }

  @override
  void dispose() {
    _bykcWriter.cancel();
    if (_reportedHubVisible) _host.onLeaveCourseHub?.call();
    if (_reportedMeVisible) _host.onCampusVisibilityChanged?.call(false);
    if (_reportedLoansVisible) _host.onLoansVisibilityChanged?.call(false);
    if (_reportedFeature case final feature?) {
      _host.onFeatureExit?.call(feature);
    }
    _disposeNavObservers();
    _ygdkSchedule.dispose();
    _campusLoader.dispose();
    _bhpanModalScope.value++;
    _bhpanModalScope.dispose();
    _bhpanBack.dispose();
    _navRevision.dispose();
    _bottomBarVisible.dispose();
    _rootCanPop.dispose();
    _appBarSlot.dispose();
    _negativeOneController.dispose();
    super.dispose();
  }

  int _agendaTodoRequest = 0;
  DateTime? _widgetAgendaDate;
  int _widgetDateRequest = 0;
  static const _tabs = UiDestination.values;

  @override
  Widget build(BuildContext context) {
    _envRevision++;
    final wide = MediaQuery.sizeOf(context).width >= 600;
    if (!wide && _wideAbout) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _wideAbout && MediaQuery.sizeOf(context).width < 600) {
          _updateShell(() => _wideAbout = false);
        }
      });
    }
    if (wide && _onNegativeOneScreen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            _onNegativeOneScreen &&
            MediaQuery.sizeOf(context).width >= 600) {
          _updateShell(() => _onNegativeOneScreen = false);
        }
      });
    }
    final hasAssistantEntry = AssistantEntry.isAvailable(context);
    final hasAssistantControls = AssistantControls.maybeOf(context) != null;
    if (_hadAssistantEntry && !hasAssistantEntry && _onNegativeOneScreen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            _onNegativeOneScreen &&
            !AssistantEntry.isAvailable(context)) {
          _jumpToMainShell();
        }
      });
    }
    _hadAssistantEntry = hasAssistantEntry;
    final enableNegativeOne =
        !wide && (hasAssistantControls || hasAssistantEntry);
    final touchRefresh = uiIsTouchPlatform(context);
    final outerMedia = MediaQuery.of(context);
    final shellBody = Builder(
      builder: (bodyContext) {
        final bodyMedia = MediaQuery.of(bodyContext);
        final restoredBottom = math.max(
          0.0,
          outerMedia.padding.bottom - outerMedia.viewInsets.bottom,
        );
        final restoredMedia = bodyMedia.copyWith(
          padding: bodyMedia.padding.copyWith(bottom: restoredBottom),
        );
        return MediaQuery(
          data: restoredMedia,
          child: _ShellEnvScope(
            revision: _envRevision,
            child: Row(
              children: [
                if (wide)
                  homeRailScroll(
                    context,
                    ListenableBuilder(
                      listenable: _navRevision,
                      builder: (context, _) => _buildRailContent(context),
                    ),
                  ),
                Expanded(
                  key: const ValueKey<String>('feature-pages'),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Offstage(
                        offstage: wide && _wideAbout,
                        child: TickerMode(
                          enabled: !(wide && _wideAbout),
                          child: IndexedStack(
                            key: ValueKey<int>(_navEpoch),
                            index: _selectedIndex,
                            children: [
                              for (final tab in _tabs)
                                TabNavigatorSlot(
                                  key: ValueKey<UiDestination>(tab),
                                  tab: tab,
                                  active:
                                      tab.index == _selectedIndex &&
                                      !(wide && _wideAbout),
                                  visited: _visitedTabs.contains(tab),
                                  navigatorKey: _tabNavKeys[tab]!,
                                  observer: _tabObservers[tab]!,
                                  rootBuilder: (routeContext) =>
                                      _buildTabRootPane(routeContext, tab),
                                ),
                            ],
                          ),
                        ),
                      ),
                      if (wide && _wideAbout)
                        _buildWideAboutPane(context, wide: wide),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    final mainScaffold = UiCreateButtonHost(
      builder: (_, createButton) => UiAppBarSlot(
        slot: _appBarSlot,
        isAlive: () => mounted,
        child: UiPlaceMemory(
          values: _places,
          onChanged: _savePlace,
          child: ValueListenableBuilder<bool>(
            valueListenable: _bottomBarVisible,
            builder: (context, showBar, body) => Scaffold(
              extendBody: true,
              floatingActionButton: createButton,
              body: body,
              // 可见底栏画在各 Tab 根路由内，确保 Android 预测性返回拖动时背景就带着底栏；
              // 此处仅保留同高度不可交互占位，供 FAB 与 SnackBar 避让底栏且不挤压 body。
              bottomNavigationBar:
                  !wide &&
                      (showBar ||
                          (_wideAbout && _activeObserver.depth.value <= 1))
                  ? IgnorePointer(
                      child: ExcludeSemantics(
                        child: SizedBox(
                          height: uiShellBottomBarHeight(context),
                        ),
                      ),
                    )
                  : null,
            ),
            child: shellBody,
          ),
        ),
      ),
    );
    final content = enableNegativeOne
        ? _buildNegativeOnePager(context, mainScaffold)
        : mainScaffold;
    final shell = ValueListenableBuilder<bool>(
      valueListenable: _rootCanPop,
      builder: (context, canPop, child) => PopScope<void>(
        canPop: canPop,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && !_writeBusy) _goBack();
        },
        child: child!,
      ),
      child: content,
    );
    return touchRefresh
        ? shell
        : ListenableBuilder(
            listenable: _navRevision,
            child: shell,
            builder: (_, child) =>
                withRefreshShortcuts(child!, _currentRefreshAction()),
          );
  }

  final _refreshes = <Object, Future<void>>{};
  bool _confirmingLogout = false;
}

/// 同步通知嵌套导航器内的二级路由读取最新宿主状态，同时不惊动未订阅的离屏根页面。
class _ShellEnvScope extends InheritedWidget {
  const _ShellEnvScope({required this.revision, required super.child});

  final int revision;

  static void depend(BuildContext context) {
    context.dependOnInheritedWidgetOfExactType<_ShellEnvScope>();
  }

  @override
  bool updateShouldNotify(_ShellEnvScope oldWidget) =>
      oldWidget.revision != revision;
}

/// 在负一屏双页 PageView 中保持主壳层存活，避免滑到负一屏时销毁各 Tab 嵌套导航栈与滚动状态。
class _KeepAlivePage extends StatefulWidget {
  const _KeepAlivePage({required this.child});
  final Widget child;

  @override
  State<_KeepAlivePage> createState() => _KeepAlivePageState();
}

class _KeepAlivePageState extends State<_KeepAlivePage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
