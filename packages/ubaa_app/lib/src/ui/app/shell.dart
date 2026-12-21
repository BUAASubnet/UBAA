import 'dart:async';
import '../features/assistant/assistant_shell.dart';
import '../features/course_hub/navigation.dart';
import '../features/course_hub/entries.dart';
import '../features/course_hub/pages.dart' show SetJudgeLink;
import '../features/bykc/agenda_conflicts.dart';
import '../features/bykc/detail_view.dart';
import '../features/cloud_print/access.dart' show CloudPrintAccess;
import '../features/coursework/spoc_classroom_access.dart'
    show SpocClassroomAccess;
import '../features/coursework/spoc_files_access.dart' show SpocFilesAccess;
import '../shared/layout/rail_identity.dart';
import '../shared/dialogs/confirmation.dart';
import 'navigation/layers.dart';
import '../features/bhpan/write_flow.dart';
import '../features/bhpan/view.dart' show BhpanAccess, BhpanBackHandle;
import '../features/agenda/format.dart' show AgendaAccess, AgendaLiveState;
import '../features/agenda/view.dart';
import '../shared/tab_navigation.dart' show TabPager, currentTabPager;
import '../features/health_cloud/view.dart' show healthCloudTitle;
import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import '../shared/app_bar_slot.dart' show UiAppBarSlot;
import '../shared/create_button.dart' show UiCreateButtonHost;
import '../shared/place_memory.dart' show UiPlaceMemory, UiPlaceKeys;
import '../shared/layout/refresh_shortcuts.dart';
import 'package:ubaa_app/domain.dart';
import '../write_callbacks.dart';
import '../shared/sync_status.dart' show uiIsTouchPlatform;
import '../shared/feedback.dart';
import '../shared/refresh.dart' show PullToRefresh;
import 'about.dart' show AboutView;
import 'app_service/notices.dart' show AppServiceNotices;
import 'app_service/settings.dart' show AppServiceControls;
import 'home.dart'
    show FeatureGridView, HomeView, HomeViewState, uiBuildCampusTab;
import '../shared/feature_catalog.dart' show UiDestination;
import 'navigation/rail.dart' show uiShellRail;
import 'navigation/bottom_bar.dart' show uiShellBottomBar;
import 'navigation/sync.dart';
import '../features/home/shell_helpers.dart';
import '../features/home/shortcuts.dart';
import '../features/course_hub/study_root.dart';
import '../features/home/ygdk_schedule.dart';
import '../features/schedule/detail_view.dart' show ScheduleDetailView;
import '../features/ygdk/detail_view.dart' show YgdkDetailView;
import '../features/cgyy/detail_view.dart' show CgyyDetailView;
import '../features/libbook/detail_view.dart' show LibbookDetailView;
import '../features/exam/detail_view.dart' show ExamDetailView;
import '../features/grades/detail_view.dart' show GradesDetailView;
import '../features/evaluation/detail_view.dart' show EvaluationDetailView;
import '../features/signin/detail_view.dart' show SigninDetailView;
import 'account/me.dart' show MeView;
import 'profile.dart' show ProfileView;
import '../common/feature_detail.dart' show FeatureDetailView;
import '../features/coursework/assignment_view.dart' show AssignmentDetailView;
import '../common/read_navigator.dart'
    show FeatureReadNavigator, FeatureReadNavigatorState, FeatureReadPage;
import '../theme.dart' show UiAppearanceSettings;
import 'account/campus_account_loader.dart';
import 'account/account_scope.dart' show AccountScopeScope;
import 'bykc_preferences.dart';
import 'preferences/places.dart';
import 'preferences/recent_features.dart';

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
  ReadHealthCloud? get healthCloudRead;
  FinanceService? get financeService;

  LibraryLoansReader? get readLibraryLoans;
  ValueChanged<bool>? get onLoansVisibilityChanged;
  LibraryLoanRenewExecutor? get libraryLoanRenew;
  LibbookReserveExecutor? get libbookReserve;
  LibbookCancelExecutor? get libbookCancel;

  AppServiceControls? get appService;
  AppServiceNotices? get appNotices;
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

/// 主界面容器：窄屏使用底部导航，桌面宽屏使用侧边导航。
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
      hasFinance: _host.financeService != null,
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
        data: _buildProfile().hasDataSettings,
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
        _utilityPage = null;
        _hubPage = null;
        if (nav != null) {
          _openHomeNavigation(nav);
        } else {
          _openFeatureList(FeatureId.schedule);
        }
      case 'agendaTodo' || 'agenda':
        _openAgenda(target.date);
    }
  }

  // 页面内容只随账号、路线策略和明确清理变化；网络请求代次独立推进。
  int _contentEpoch = 0;
  int _navigationGeneration = 0;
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
        if (mounted) setState(() {});
      },
    );
  }

  Future<void> _saveBykcFilters(BykcCourseFilters value) {
    return _bykcPrefs.save(
      next: value,
      writer: _host.saveBykcFilters,
      isCurrentAccount: () => mounted,
      notify: () {
        if (mounted) setState(() {});
      },
    );
  }

  late int _selectedIndex;
  late PageController _tabPager;
  FeatureId? _openedFeature;
  FeatureReadNavigation? _pendingHomeTarget;
  String? _utilityPage;
  final _visiblePage = ValueNotifier<(FeatureSnapshot, String)?>(null);

  /// 各功能内部的页面层数，由其导航器上报；变化时只重建页面过渡。
  final Map<FeatureId, int> _readDepths = {};
  final _depthRevision = ValueNotifier<int>(0);
  final _appBarSlot = ValueNotifier<Map<FeatureId, Widget>>(const {});
  late final _places = <String, String>{..._host.placePreferences};
  bool _cgyyOnlyAvailable = true;
  final Set<FeatureId> _visitedFeatures = <FeatureId>{};
  FeatureId? _lastOpenedFeature;
  HangzhouCgyyShellCallbacks? _lastHangzhouCallbacks;
  HangzhouCgyyWriteCallbacks? _hangzhouCallbacks;
  final _bhpanModalScope = ValueNotifier<int>(0);
  final _bhpanBack = BhpanBackHandle();
  final _homeKey = GlobalKey<HomeViewState>();

  int _pulling = 0;
  Future<void> _pull(Future<void> Function() refresh) async {
    setState(() => _pulling++);
    try {
      await refresh();
    } finally {
      if (mounted) setState(() => _pulling--);
    }
  }

  late final _campusLoader = CampusAccountLoader(
    service: _host.campusAccountService,
    now: () => (_host.homeClock ?? clock).now(),
    changed: () => mounted ? setState(() {}) : null,
  );
  void _updateShell(VoidCallback change) => setState(change);
  CourseHubPage? _hubPage;
  String? _courseKey, _courseTerm;
  bool get _hubVisible =>
      _selectedIndex == UiDestination.study.index &&
      _utilityPage == null &&
      _openedFeature == null;

  void _changeNavigation(VoidCallback change, {String? openedFeature}) {
    _navigationGeneration++;
    _widgetAgendaDate = null;
    final wasVisible = _hubVisible;
    final previousFeature = _openedFeature;
    final meWasVisible = _onMeTab;
    final loansWereVisible = _utilityPage == '当前借阅';
    _updateShell(change);
    if (previousFeature != _openedFeature) {
      if (previousFeature != null) _host.onFeatureExit?.call(previousFeature);
      if (_openedFeature case final feature?)
        _host.onFeatureEnter?.call(feature);
    }
    if (meWasVisible != _onMeTab) {
      _host.onCampusVisibilityChanged?.call(_onMeTab);
    }
    final loansVisible = _utilityPage == '当前借阅';
    if (loansWereVisible != loansVisible) {
      _host.onLoansVisibilityChanged?.call(loansVisible);
    }
    if (wasVisible != _hubVisible) {
      (_hubVisible ? _host.onEnterCourseHub : _host.onLeaveCourseHub)?.call();
    }
    if (openedFeature != null) _host.onFeatureOpened?.call(openedFeature);
  }

  int _lockRefreshRevision = 0;
  void _refreshLockDisplay() => setState(() => _lockRefreshRevision++);
  final Map<FeatureId, GlobalKey<FeatureReadNavigatorState>> _readPageKeys = {};
  WriteOperation? _directWriteActive;
  void _setDirectWriteActive(WriteOperation? operation) =>
      setState(() => _directWriteActive = operation);
  (WriteOperation, int)? _bykcWriteActive;
  void _setBykcWriteActive((WriteOperation, int)? action) =>
      setState(() => _bykcWriteActive = action);
  @override
  void initState() {
    super.initState();
    _selectedIndex = widget.initialDestination.index;
    if (_selectedIndex == UiDestination.study.index) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _hubVisible) _host.onEnterCourseHub?.call();
      });
    }
    _tabPager = PageController(keepPage: false);
    _checkYgdkSchedule();
    unawaited(_loadReminderSettings());
    unawaited(_loadBykcFilters());
    unawaited(_loadRecentFeatures());
    if (_onMeTab) {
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
    final contentChanged =
        oldWidget.host.businessCacheEpoch != _host.businessCacheEpoch;
    if (contentChanged) _contentEpoch++;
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
      _readPageKeys[FeatureId.bykc]?.currentState?.cancelBykcCourseWrite();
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
    // 打开功能列表会回到第一层；先按第一层播放进入过渡，避免随后再反向播放一次。
    _readDepths[feature] = 1;
    _changeNavigation(
      () => _openedFeature = feature,
      openedFeature: feature.wireName,
    );
    _recordFeatureVisit(feature);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _openedFeature == feature) {
        _readPageKeys[feature]?.currentState?.openList();
      }
    });
  }

  @override
  void dispose() {
    if (_hubVisible) _host.onLeaveCourseHub?.call();
    if (_onMeTab) _host.onCampusVisibilityChanged?.call(false);
    if (_utilityPage == '当前借阅') _host.onLoansVisibilityChanged?.call(false);
    if (_openedFeature case final feature?) _host.onFeatureExit?.call(feature);
    _ygdkSchedule.dispose();
    _campusLoader.dispose();
    _bhpanModalScope.value++;
    _bhpanModalScope.dispose();
    _bhpanBack.dispose();
    _visiblePage.dispose();
    _depthRevision.dispose();
    _appBarSlot.dispose();
    _tabPager.dispose();
    super.dispose();
  }

  int _agendaTodoRequest = 0;
  DateTime? _widgetAgendaDate;
  int _widgetDateRequest = 0;
  static const _tabs = UiDestination.values;

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 600;
    final touchRefresh = uiIsTouchPlatform(context);
    final refreshPage = _currentRefreshAction();
    final shell = PopScope<void>(
      canPop:
          !_writeBusy &&
          _openedFeature == null &&
          _utilityPage == null &&
          _hubPage == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_writeBusy) _goBack();
      },
      // 创建按钮叠在页面里；占位让浮动提示排在当前可见的创建按钮上方。
      child: UiCreateButtonHost(
        builder: (_, createButton) => UiAppBarSlot(
          slot: _appBarSlot,
          isAlive: () => mounted,
          child: UiPlaceMemory(
            values: _places,
            onChanged: _savePlace,
            child: _buildTwoLayerShell(
              context,
              wide: wide,
              touchRefresh: touchRefresh,
              createButton: createButton,
            ),
          ),
        ),
      ),
    );
    return touchRefresh ? shell : withRefreshShortcuts(shell, refreshPage);
  }

  final _refreshes = <Object, Future<void>>{};
}
