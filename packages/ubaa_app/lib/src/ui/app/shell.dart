import 'dart:async';
import 'dart:math' as math;
import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:ubaa_app/domain.dart';
import '../../store/resource_keys.dart';
import '../../store/resource_slot.dart';
import '../../store/resource_store.dart';
import '../common/resource_page_scaffold.dart' show PageSearchMemoryScope;
import '../features/agenda/format.dart' show AgendaAccess, AgendaLiveState;
import '../features/agenda/page/system_calendar_card.dart'
    show AgendaSystemCalendarCard;
import '../features/agenda/view.dart';
import '../features/assistant/assistant_shell.dart';
import '../features/assistant/entry.dart';
import '../features/bhpan/view.dart' show BhpanAccess, BhpanBackHandle;
import '../features/bhpan/write_flow.dart';
import '../features/cloud_sync/format.dart' show summarizeCloudSync;
import '../features/cloud_sync/scope.dart' show CloudSyncScope;
import '../../services/cloud_sync.dart' show CloudSyncService;
import '../features/bykc/agenda_conflicts.dart';
import '../features/bykc/page.dart'
    show BykcChosenDetailPage, BykcCourseDetailPage, BykcPage, BykcTab;
import '../features/bykc/supplement.dart'
    show BykcCourseImageLoader, BykcCourseImageSaver;
import '../features/bykc/write_coordinator.dart';
import '../features/cgyy/lock_display.dart' show UbaaCgyyLockDisplayView;
import '../features/cgyy/page.dart' show CgyyOrderDetailPage, CgyyPage, CgyyTab;
import '../features/classroom/page.dart' show ClassroomPage;
import '../features/cloud_print/access.dart' show CloudPrintAccess;
import '../features/course_hub/entries.dart';
import '../features/course_hub/navigation.dart';
import '../features/course_hub/pages.dart' show SetJudgeLink;
import '../features/course_hub/study_root.dart';
import '../features/coursework/page.dart'
    show JudgeDetailPage, JudgePage, SpocDetailPage, SpocPage;
import '../features/coursework/spoc_classroom_access.dart'
    show SpocClassroomAccess;
import '../features/coursework/spoc_files_access.dart' show SpocFilesAccess;
import '../features/evaluation/page.dart' show EvaluationPage;
import '../features/exam/page.dart' show ExamFilter, ExamPage;
import '../features/grades/page.dart' show GradesPage;
import '../features/home/shell_helpers.dart';
import '../features/home/shortcuts.dart';
import '../features/home/ygdk_schedule.dart';
import '../features/libbook/page.dart' show LibbookPage, LibbookTab;
import '../features/mail/access.dart' show MailAccess;
import '../features/repair/access.dart' show RepairAccess;
import '../features/schedule/page.dart' show SchedulePage;
import '../features/signin/page.dart' show SigninFilter, SigninPage;
import '../features/ygdk/page.dart' show YgdkPage;
import '../shared/app_bar_slot.dart'
    show UiAppBarSlot, UiUtilitySyncScope, UiUtilitySyncState;
import '../shared/create_button.dart' show UiCreateButtonHost;
import '../settings/notifications_page.dart' show NotificationsSettingsPage;
import '../shared/dialogs/confirmation.dart';
import '../shared/dialogs/sheet.dart' show UiSheetBody, showUiSheet;
import '../shared/feature_catalog.dart' show UiDestination;
import '../shared/feedback.dart';
import '../shared/layout/rail_identity.dart';
import '../shared/layout/refresh_shortcuts.dart';
import '../shared/place_memory.dart' show UiPlaceKeys, UiPlaceMemory;
import '../shared/refresh.dart' show PullToRefresh;
import '../shared/sync_status.dart' show UiSyncStatus, uiIsTouchPlatform;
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
  String? get needsInteractionReason;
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
  Future<BridgeCacheUsage> Function(String)? get readCacheUsage;
  Future<CacheClearOutcome> Function(String)? get clearBusinessCache;

  bool get writesEnabled;
  Future<ActionResult> Function(BhpanMutation)? get bhpanWrite;
  Future<void> Function(WriteOperation)? get onWriteCompleted;

  ResourceStore? get store;
  Future<void> refresh();
  Future<void> retryFeature(FeatureId feature);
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
  CloudSyncService? get cloudSync;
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
  MailAccess? get mailAccess;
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
  Future<ReadResult<List<Term>>> Function(bool)? get loadExamTerms;
  Future<ReadResult<List<Term>>> Function(bool)? get loadScheduleTerms;
  Future<ReadResult<List<Week>>> Function(String, bool)? get loadScheduleWeeks;
  Map<String, ScheduleImportState> get scheduleImports;
  Future<void> Function(String)? get saveScheduleImport;
  ValueChanged<String>? get cancelScheduleImport;
  GradesAggregateLoader? get loadAllGrades;
  GradeScoreNotice? get gradeScoreNotice;
  VoidCallback? get consumeGradeScoreNotice;
  Future<YgdkReminderSettings> Function()? get loadYgdkReminder;
  Future<void> Function(YgdkReminderSettings)? get saveYgdkReminder;
  ValueChanged<YgdkReminderSettings?>? get publishYgdkReminder;
  ValueListenable<({String? owner, YgdkReminderSettings settings})>?
  get ygdkReminderListenable;
  NotificationAccess? get notificationAccess;
  YgdkSubmitExecutor? get ygdkSubmit;
  YgdkPhotoPicker? get ygdkPickPhoto;
  YgdkPhotoPicker? get ygdkCapturePhoto;
  CgyyLockDisplayOpen? get cgyyOpenLockDisplay;
  CgyyLockDisplayRead? get cgyyReadLockDisplay;
  Future<ReadResult<CgyyPurposeTypes>> Function(bool)? get cgyyLoadPurposes;
  Future<CgyyReservationDefaults?> Function()? get cgyyLoadDefaults;
  Future<void> Function(CgyyReservationDefaults)? get cgyySaveDefaults;
  HangzhouCgyyShellCallbacks? get cgyyHangzhou;
  CgyyCancelExecutor? get cgyyCancel;
  CgyyReservationExecutor? get cgyySubmit;
  SigninCallbacks get signin;
  EvaluationSubmitExecutor? get evaluationSubmit;
  ValueListenable<EvaluationSubmitProgress?>? get evaluationSubmitProgress;
  SpocFilesAccess? get spocFiles;
  SpocClassroomAccess? get classroomAccess;
  SpocSubmitExecutor? get spocSubmit;
  SpocSubmitFilePicker? get pickSpocFile;
  Future<ActionResult> Function(WriteOperation, int)? get bykcCourseAction;
  BykcSignExecutor? get bykcSign;
  BykcCourseImageLoader? get loadBykcCourseImage;
  BykcCourseImageSaver? get saveBykcCourseImage;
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

  Future<void> openLaunch(
    AppLaunch target,
    Future<Week?> Function(DateTime) weekOn,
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
      hasMail: true,
      mailAccess: _host.mailAccess,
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
        openHub: (page, [key]) => _openHub(page, key, UiDestination.study),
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
      tab: (index) => _selectTab(index, popToRoot: true),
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
  Future<void> openLaunch(
    AppLaunch target,
    Future<Week?> Function(DateTime) weekOn,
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
    if (!current()) return;
    switch (target) {
      case HomeAppLaunch(:final forceRefresh):
        _selectTab(UiDestination.home.index, popToRoot: true);
        if (forceRefresh) unawaited(_refreshHome());
      case AgendaTodoAppLaunch(:final forceRefresh):
        _openAgenda();
        if (forceRefresh) unawaited(_joinRefresh('home-core', _host.refresh));
      case AgendaAppLaunch(:final date, :final forceRefresh):
        _openAgenda(date);
        if (forceRefresh) unawaited(_joinRefresh('home-core', _host.refresh));
      case ScheduleAppLaunch(:final forceRefresh):
        final nav = await target.scheduleNavigation(weekOn);
        if (!current()) return;
        if (nav != null) {
          _openHomeNavigation(
            nav,
            replaceTopFeature: true,
            forceRefresh: forceRefresh,
          );
        } else {
          _openFeatureList(FeatureId.schedule, forceRefresh: forceRefresh);
        }
      case FeatureAppLaunch(:final navigation, :final forceRefresh):
        _openHomeNavigation(
          navigation,
          replaceTopFeature: true,
          forceRefresh: forceRefresh,
        );
      case UtilityAppLaunch(
        :final utility,
        :final openUid,
        :final forceRefresh,
      ):
        _openUtility(
          ShellUtility.fromLaunchUtility(utility),
          forceRefresh: forceRefresh,
          openUid: openUid,
        );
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
  late Set<UiDestination> _visitedTabs;
  late Map<UiDestination, GlobalKey<NavigatorState>> _tabNavKeys;
  late Map<UiDestination, TabRouteObserver> _tabObservers;
  final _pageStorage = <FeatureId, PageStorageBucket>{};
  final _cgyyTabs = <FeatureId, CgyyTab>{};
  ExamFilter _examFilter = ExamFilter.all;
  final _featureRefreshes = <FeatureId, Future<void> Function()>{};
  final _searchMemory = <String, String>{};
  final _bykcWriter = BykcWriteCoordinator();

  final _navRevision = ValueNotifier<int>(0);
  final _bottomBarVisible = ValueNotifier<bool>(true);
  final _rootCanPop = ValueNotifier<bool>(true);
  bool _navSyncScheduled = false;
  bool _breakpointSyncScheduled = false;
  int _envRevision = 0;
  final _appBarSlot = ValueNotifier<Map<FeatureId, Widget>>(const {});
  final _utilitySync = ValueNotifier<Map<Object, UiUtilitySyncState>>(const {});
  final _utilitySyncKeys = <Route<dynamic>, Object>{};
  final _utilityBhpanBacks = <Route<dynamic>, BhpanBackHandle>{};
  final _utilityLaunches =
      <ShellUtility, ValueNotifier<UtilityLaunchRequest?>>{};
  int _utilityLaunchSeq = 0;

  ValueNotifier<UtilityLaunchRequest?> _utilityLaunchNotifier(
    ShellUtility page,
  ) => _utilityLaunches.putIfAbsent(
    page,
    () => ValueNotifier<UtilityLaunchRequest?>(null),
  );
  late final _shortcutListenable = Listenable.merge([
    _navRevision,
    _utilitySync,
  ]);
  late final _places = <String, String>{..._host.placePreferences};
  bool _cgyyOnlyAvailable = true;
  HangzhouCgyyShellCallbacks? _lastHangzhouCallbacks;
  HangzhouCgyyWriteCallbacks? _hangzhouCallbacks;
  RepairAccess? _lastRepairAccess;
  RepairAccess? _boundRepairAccess;
  final _bhpanModalScope = ValueNotifier<int>(0);
  final _bhpanBack = BhpanBackHandle();
  final _homeKey = GlobalKey<HomeViewState>();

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
  bool _repairWriteActive = false;
  void _setRepairWriteActive(bool active) =>
      _updateShell(() => _repairWriteActive = active);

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
    _host.ygdkReminderListenable?.addListener(_onExternalYgdkReminderChanged);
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
    if (!identical(
      oldWidget.host.ygdkReminderListenable,
      _host.ygdkReminderListenable,
    )) {
      oldWidget.host.ygdkReminderListenable?.removeListener(
        _onExternalYgdkReminderChanged,
      );
      _host.ygdkReminderListenable?.addListener(_onExternalYgdkReminderChanged);
    }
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
      _visitedTabs = {widget.initialDestination};
      _pageStorage.clear();
      _examFilter = ExamFilter.all;
      _featureRefreshes.clear();
      _searchMemory.clear();
      _utilitySyncKeys.clear();
      _utilityBhpanBacks.clear();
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
      _cgyyTabs.clear();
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

  void _openFeatureList(FeatureId feature, {bool forceRefresh = false}) {
    if (_writeBusy) return;
    _pushFeatureRoute(
      OpenFeatureRootTarget(feature: feature),
      recordVisit: true,
      forceRefresh: forceRefresh,
    );
  }

  @override
  void dispose() {
    _host.ygdkReminderListenable?.removeListener(
      _onExternalYgdkReminderChanged,
    );
    _bykcWriter.cancel();
    if (_reportedHubVisible) _host.onLeaveCourseHub?.call();
    if (_reportedMeVisible) _host.onCampusVisibilityChanged?.call(false);
    if (_reportedLoansVisible) _host.onLoansVisibilityChanged?.call(false);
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
    _utilitySync.dispose();
    for (final notifier in _utilityLaunches.values) {
      notifier.dispose();
    }
    super.dispose();
  }

  int _agendaTodoRequest = 0;
  DateTime? _widgetAgendaDate;
  int _widgetDateRequest = 0;
  bool _shellRouteCurrent = true;
  static const _tabs = UiDestination.values;

  @override
  Widget build(BuildContext context) {
    _envRevision++;
    _shellRouteCurrent = ModalRoute.isCurrentOf(context) ?? true;
    final wide = MediaQuery.sizeOf(context).width >= 600;
    _syncWideUtilityLayout(wide);
    final touchRefresh = uiIsTouchPlatform(context);
    final reauthReason = _host.needsInteractionReason?.trim();
    final completeLogin = _host.onCompleteLogin;
    final showReauthBanner =
        reauthReason != null &&
        reauthReason.isNotEmpty &&
        completeLogin != null;
    final pagesStack = IndexedStack(
      key: ValueKey<int>(_navEpoch),
      index: _selectedIndex,
      children: [
        for (final tab in _tabs)
          TabNavigatorSlot(
            key: ValueKey<UiDestination>(tab),
            tab: tab,
            active: tab.index == _selectedIndex,
            visited: _visitedTabs.contains(tab),
            navigatorKey: _tabNavKeys[tab]!,
            observer: _tabObservers[tab]!,
            rootBuilder: (routeContext) => _buildTabRootPane(routeContext, tab),
          ),
      ],
    );
    final shellBody = _ShellEnvScope(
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
            child: Column(
              children: [
                if (showReauthBanner)
                  _ReauthBanner(
                    reason: reauthReason,
                    onReauthenticate: completeLogin,
                  ),
                Expanded(
                  child: Builder(
                    builder: (innerContext) => MediaQuery.removePadding(
                      context: innerContext,
                      removeTop: showReauthBanner,
                      child: pagesStack,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    final mainScaffold = UiCreateButtonHost(
      builder: (_, createButton) => UiAppBarSlot(
        slot: _appBarSlot,
        isAlive: () => mounted,
        child: UiUtilitySyncScope(
          slot: _utilitySync,
          isAlive: () => mounted,
          child: UiPlaceMemory(
            values: _places,
            onChanged: _savePlace,
            child: ValueListenableBuilder<bool>(
              valueListenable: _bottomBarVisible,
              builder: (context, showBar, body) {
                final bottom = math.max(
                  0.0,
                  MediaQuery.paddingOf(context).bottom -
                      MediaQuery.viewInsetsOf(context).bottom,
                );
                return Scaffold(
                  extendBody: true,
                  floatingActionButton: createButton,
                  body: Builder(
                    builder: (bodyContext) {
                      final media = MediaQuery.of(bodyContext);
                      return MediaQuery(
                        data: media.copyWith(
                          padding: media.padding.copyWith(bottom: bottom),
                        ),
                        child: body!,
                      );
                    },
                  ),
                  // 可见底栏画在各 Tab 根路由内，确保 Android 预测性返回拖动时背景就带着底栏；
                  // 此处仅保留同高度不可交互占位，供 FAB 与 SnackBar 避让底栏且不挤压 body。
                  bottomNavigationBar: !wide && showBar
                      ? IgnorePointer(
                          child: ExcludeSemantics(
                            child: SizedBox(
                              height: uiShellBottomBarHeight(context),
                            ),
                          ),
                        )
                      : null,
                );
              },
              child: shellBody,
            ),
          ),
        ),
      ),
    );
    final shell = ValueListenableBuilder<bool>(
      valueListenable: _rootCanPop,
      builder: (context, canPop, child) => PopScope<void>(
        canPop: canPop,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && !_writeBusy) _goBack();
        },
        child: child!,
      ),
      child: mainScaffold,
    );
    return touchRefresh
        ? shell
        : ListenableBuilder(
            listenable: _shortcutListenable,
            child: FocusScope(child: shell),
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

/// 持有单个校园服务二级路由实例的局部句柄并在路由销毁时安全回收。
class _UtilityRouteHost extends StatefulWidget {
  const _UtilityRouteHost({
    required this.bhpanBack,
    required this.onDispose,
    required this.child,
  });

  final BhpanBackHandle? bhpanBack;
  final VoidCallback onDispose;
  final Widget child;

  @override
  State<_UtilityRouteHost> createState() => _UtilityRouteHostState();
}

class _UtilityRouteHostState extends State<_UtilityRouteHost> {
  @override
  void dispose() {
    widget.onDispose();
    widget.bhpanBack?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 需要人工介入重新认证时展示在页面区顶部的 Material 3 提示横幅。
class _ReauthBanner extends StatelessWidget {
  const _ReauthBanner({required this.reason, required this.onReauthenticate});

  final String reason;
  final ValueChanged<BuildContext> onReauthenticate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final fg = colors.onErrorContainer;
    return Material(
      key: const ValueKey<String>('shell-reauth-banner'),
      color: colors.errorContainer,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: colors.outlineVariant.withValues(alpha: 0.5),
            ),
          ),
        ),
        child: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: UbaaTheme.pageMaxWidth,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Icon(Icons.lock_outline, size: 18, color: fg),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        reason,
                        style: theme.textTheme.bodyMedium?.copyWith(color: fg),
                      ),
                    ),
                    const SizedBox(width: 12),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: colors.error,
                        foregroundColor: colors.onError,
                        visualDensity: VisualDensity.compact,
                        minimumSize: const Size(0, 36),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                      ),
                      onPressed: () => onReauthenticate(context),
                      child: const Text('重新验证'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
