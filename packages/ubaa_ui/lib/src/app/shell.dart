import 'dart:async';
import '../features/assistant/guide.dart' show AssistantLink;
import '../features/assistant/guide_shell.dart';
import '../features/course_hub/navigation.dart';
import '../features/course_hub/entries.dart';
import '../features/bykc/agenda_conflicts.dart';
import '../features/bykc/detail_access.dart';
import '../features/bykc/detail_view.dart';
import '../shared/layout/rail_identity.dart';
import '../shared/dialogs/confirmation.dart';
import 'navigation/layers.dart';
import 'navigation/shell_inputs.dart';
import '../features/bhpan/write_flow.dart';
import '../features/bhpan/view.dart' show BhpanAccess, BhpanBackHandle;
import '../features/agenda/format.dart' show AgendaLiveState;
import '../features/agenda/view.dart';
import '../shared/tab_navigation.dart' show TabPager, currentTabPager;
import '../features/health_cloud/view.dart' show healthCloudTitle;
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import '../shared/app_bar_slot.dart' show UiAppBarSlot;
import '../shared/create_button.dart' show UiCreateButtonHost;
import '../shared/place_memory.dart' show UiPlaceMemory, UiPlaceKeys;
import '../shared/layout/refresh_shortcuts.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/write_callbacks.dart';
import '../shared/sync_status.dart' show uiIsTouchPlatform;
import '../shared/feedback.dart';
import '../shared/refresh.dart' show PullToRefresh;
import 'about.dart' show AboutView;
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
import '../features/coursework/assignment_access.dart'
    show AssignmentDetailAccess;
import '../features/coursework/assignment_view.dart' show AssignmentDetailView;
import '../common/read_navigator.dart'
    show FeatureReadNavigator, FeatureReadNavigatorState, FeatureReadPage;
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

/// 主界面容器：窄屏使用底部导航，桌面宽屏使用侧边导航。
class UbaaMainShell extends StatefulWidget {
  const UbaaMainShell({
    required this.user,
    this.initialDestination = UiDestination.home,
    required this.session,
    required this.reads,
    this.write = const ShellWriteInputs(),
    this.cache = const ShellCacheInputs(),
    this.home = const ShellHomeInputs(),
    this.files = const ShellFileInputs(),
    this.campus = const ShellCampusInputs(),
    this.loans = const ShellLibraryInputs(),
    this.hub = const ShellCourseHubInputs(),
    this.app = const ShellAppInputs(),
    this.prefs = const ShellPreferenceInputs(),
    this.details = const ShellDetailInputs(),
    super.key,
  });

  final UserSummary? user;
  final UiDestination initialDestination;
  final ShellSessionInputs session;
  final ShellReadInputs reads;
  final ShellWriteInputs write;
  final ShellCacheInputs cache;
  final ShellHomeInputs home;
  final ShellFileInputs files;
  final ShellCampusInputs campus;
  final ShellLibraryInputs loans;
  final ShellCourseHubInputs hub;
  final ShellAppInputs app;
  final ShellPreferenceInputs prefs;
  final ShellDetailInputs details;

  @override
  State<UbaaMainShell> createState() => _UbaaMainShellState();
}

abstract class WidgetNavigationState extends State<UbaaMainShell> {
  List<AssistantLink> assistantLinks();
  GuideShell? assistantDevice();

  Future<void> openWidget(
    WidgetLaunch target,
    Future<WeekPresentation?> Function(DateTime) weekOn,
    bool Function() isCurrent,
  );
}

class _UbaaMainShellState extends WidgetNavigationState {
  @override
  List<AssistantLink> assistantLinks() =>
      assistantDevice()?.links.values.toList() ?? const [];

  @override
  GuideShell? assistantDevice() {
    if (!mounted || _writeBusy) return null;
    final cache = widget.cache, audience = _accountScope;
    final scope = _contentEpoch,
        navigation = _navigationGeneration,
        account = _accountGeneration;
    bool current() =>
        mounted &&
        !_writeBusy &&
        scope == _contentEpoch &&
        audience == _accountScope &&
        cache.canClearBusinessCache == widget.cache.canClearBusinessCache &&
        cache.cacheAccountId == widget.cache.cacheAccountId &&
        navigation == _navigationGeneration &&
        account == _accountGeneration;
    final recent = widget.home.onSaveRecentFeatures;
    return GuideShell(
      current: current,
      account: context
          .getInheritedWidgetOfExactType<AccountScopeScope>()
          ?.controls,
      app: widget.app,
      cache: widget.cache,
      files: widget.files,
      campus: widget.campus,
      details: widget.details,
      pages: GuidePages(
        context: context,
        hub: widget.hub,
        openHub: _openHub,
        diagnostics: widget.session.onReadDiagnostics,
        data: _buildProfile().hasDataSettings,
        loans: widget.loans.readLibraryLoans != null,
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
      resetRoute: widget.session.onResetNetworkRouting,
      resetRecent: recent == null
          ? null
          : () async {
              _recentRevision++;
              await recent(const []);
              if (current()) _setRecentFeatures([]);
            },
      resetBoya:
          widget.prefs.onSaveBykcFilters == null ||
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
    widget.cache.cacheAccountId ??
        widget.user?.accountScope ??
        widget.user?.username,
    widget.cache.businessCacheEpoch,
  );
  HomeState? get _effectiveHomeState =>
      widget.home.homeStateListenable?.value ?? widget.home.homeState;
  List<FeatureId> _recentFeatures = [];
  int _recentRevision = 0;
  void _setRecentFeatures(List<FeatureId> value) {
    setState(() => _recentFeatures = value);
  }

  Future<void> _loadRecentFeatures() {
    final generation = _accountGeneration;
    final revision = _recentRevision;
    return loadShellRecentFeatures(
      load: widget.home.onLoadRecentFeatures,
      save: widget.home.onSaveRecentFeatures,
      isCurrent: () =>
          mounted &&
          generation == _accountGeneration &&
          revision == _recentRevision,
      currentFeatures: () => _recentFeatures,
      apply: _setRecentFeatures,
    );
  }

  void _recordFeatureVisit(FeatureId feature) => recordShellFeatureVisit(
    feature: feature,
    currentFeatures: _recentFeatures,
    apply: _setRecentFeatures,
    save: widget.home.onSaveRecentFeatures,
  );

  void _updatePlaces(UbaaMainShell oldWidget, bool accountChanged) =>
      syncShellPlaces(
        _places,
        widget.prefs.placePreferences,
        reset:
            accountChanged ||
            oldWidget.prefs.placePreferences != widget.prefs.placePreferences,
      );

  void _savePlace(String key, String value) =>
      saveShellPlace(_places, widget.prefs.onSavePlacePreference, key, value);

  void _saveHomeShortcuts(String value) {
    if (!mounted) return;
    setState(() => _savePlace(UiPlaceKeys.homeShortcuts, value));
  }

  YgdkReminderSettings? _reminderSettings;
  final _ygdkSchedule = YgdkScheduleCheck();
  bool? _publishedReminderEnabled;
  AccountScope _accountScope = AccountScope.initial;

  String? _reminderError;
  int _reminderRevision = 0;
  final _bykcPrefs = BykcFilterPreferences();

  Future<void> _loadBykcFilters() {
    final generation = _accountGeneration;
    return _bykcPrefs.load(
      reader: widget.prefs.onLoadBykcFilters,
      isCurrentAccount: () => mounted && generation == _accountGeneration,
      notify: () {
        if (mounted) setState(() {});
      },
    );
  }

  Future<void> _saveBykcFilters(BykcCourseFilters value) {
    final generation = _accountGeneration;
    return _bykcPrefs.save(
      next: value,
      writer: widget.prefs.onSaveBykcFilters,
      isCurrentAccount: () => mounted && generation == _accountGeneration,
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
  late final _places = <String, String>{...widget.prefs.placePreferences};
  bool _cgyyOnlyAvailable = true;
  final Set<FeatureId> _visitedFeatures = <FeatureId>{};
  FeatureId? _lastOpenedFeature;
  int _accountGeneration = 0;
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
    service: widget.campus.campusAccountService,
    now: () => (widget.home.homeClock ?? clock).now(),
    changed: () => mounted ? setState(() {}) : null,
  );
  void _updateShell(VoidCallback change) => setState(change);
  CourseHubPage? _hubPage;
  String? _courseKey, _courseTerm;
  bool get _hubVisible =>
      _selectedIndex == UiDestination.study.index &&
      _utilityPage == null &&
      _openedFeature == null;

  VoidCallback? get _onEnterCourseHub =>
      widget.hub.onEnterCourseHub ?? widget.hub.onNeedCourseHub;

  void _changeNavigation(VoidCallback change, {String? openedFeature}) {
    _navigationGeneration++;
    _widgetAgendaDate = null;
    final wasVisible = _hubVisible;
    final previousFeature = _openedFeature;
    final meWasVisible = _onMeTab;
    final loansWereVisible = _utilityPage == '当前借阅';
    _updateShell(change);
    if (previousFeature != _openedFeature) {
      if (previousFeature != null)
        widget.reads.onFeatureExit?.call(previousFeature);
      if (_openedFeature case final feature?)
        widget.reads.onFeatureEnter?.call(feature);
    }
    if (meWasVisible != _onMeTab)
      widget.campus.onVisibilityChanged?.call(_onMeTab);
    final loansVisible = _utilityPage == '当前借阅';
    if (loansWereVisible != loansVisible)
      widget.loans.onVisibilityChanged?.call(loansVisible);
    if (wasVisible != _hubVisible) {
      (_hubVisible ? _onEnterCourseHub : widget.hub.onLeaveCourseHub)?.call();
    }
    if (openedFeature != null) widget.home.onFeatureOpened?.call(openedFeature);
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
    if (_selectedIndex == UiDestination.study.index)
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _hubVisible) _onEnterCourseHub?.call();
      });
    _tabPager = PageController(keepPage: false);
    _checkYgdkSchedule();
    unawaited(_loadReminderSettings());
    unawaited(_loadBykcFilters());
    unawaited(_loadRecentFeatures());
    if (_onMeTab) {
      widget.campus.onVisibilityChanged?.call(true);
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
    Object? account(UbaaMainShell shell) =>
        shell.cache.cacheAccountId ??
        shell.user?.accountScope ??
        shell.user?.username;
    final accountChanged =
        account(oldWidget) != account(widget) ||
        (widget.cache.cacheAccountId == null &&
            widget.user?.accountScope == null &&
            oldWidget.user?.schoolId != null &&
            widget.user?.schoolId != null &&
            oldWidget.user?.schoolId != widget.user?.schoolId);
    final contentChanged =
        accountChanged ||
        oldWidget.cache.businessCacheEpoch != widget.cache.businessCacheEpoch;
    if (contentChanged) _contentEpoch++;
    _updatePlaces(oldWidget, accountChanged);
    if (accountChanged ||
        !identical(oldWidget.files.bhpanService, widget.files.bhpanService))
      _bhpanModalScope.value++;
    final oldCampus = oldWidget.campus.campusAccountService;
    final campusChanged =
        contentChanged ||
        !identical(oldCampus, widget.campus.campusAccountService);
    if (campusChanged) _resetCampusAccount(keepContent: !contentChanged);
    if ((_onMeTab || _campusLoader.campusRefreshPending) &&
        (campusChanged ||
            oldWidget.session.connecting && !widget.session.connecting)) {
      _afterCampusFrame(_ensureCampusAccountLoaded);
    }
    if (contentChanged) {
      _hubPage = null;
      _refreshes.clear();
      _readPageKeys[FeatureId.bykc]?.currentState?.cancelBykcCourseWrite();
    }
    if (accountChanged) {
      _widgetAgendaDate = null;
      _widgetDateRequest = 0;
      _agendaTodoRequest = 0;
      _tabPager.dispose();
      _tabPager = PageController(initialPage: _selectedIndex, keepPage: false);
      _accountGeneration++;
      _reminderSettings = null;
      _reminderError = null;
      _reminderRevision++;
      unawaited(_loadReminderSettings());
      _visitedFeatures.clear();
      _lastOpenedFeature = null;
      _readPageKeys.clear();
      _readDepths.clear();
      _openedFeature = null;
      _utilityPage = null;
      _visiblePage.value = null;
      if (_hubVisible)
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _hubVisible) _onEnterCourseHub?.call();
        });
      _recentRevision++;
      _recentFeatures = [];
      unawaited(_loadRecentFeatures());
      _bykcPrefs.reset();
      unawaited(_loadBykcFilters());
    } else if (oldWidget.cache.localPreferencesRevision !=
        widget.cache.localPreferencesRevision) {
      _recentRevision++;
      _bykcPrefs.bumpRevision();
      _reminderRevision++;
      unawaited(_loadRecentFeatures());
      unawaited(_loadBykcFilters());
      unawaited(_loadReminderSettings());
    }
    if (!accountChanged &&
        _publishedReminderEnabled != _effectiveReminder?.enabled) {
      _publishReminder();
    }
  }

  void _openGradeNotice() {
    final notice = widget.details.gradesAccess.scoreNotice;
    if (notice == null) return;
    widget.details.gradesAccess.consumeNotice?.call();
    _openHomeNavigation(gradeNoticeTarget(notice));
  }

  void _openFeatureList(FeatureId feature) {
    final generation = _accountGeneration;
    // 打开功能列表会回到第一层；先按第一层播放进入过渡，避免随后再反向播放一次。
    _readDepths[feature] = 1;
    _changeNavigation(
      () => _openedFeature = feature,
      openedFeature: feature.wireName,
    );
    _recordFeatureVisit(feature);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          generation == _accountGeneration &&
          _openedFeature == feature) {
        _readPageKeys[feature]?.currentState?.openList();
      }
    });
  }

  @override
  void dispose() {
    if (_hubVisible) widget.hub.onLeaveCourseHub?.call();
    if (_onMeTab) widget.campus.onVisibilityChanged?.call(false);
    if (_utilityPage == '当前借阅') widget.loans.onVisibilityChanged?.call(false);
    if (_openedFeature case final feature?)
      widget.reads.onFeatureExit?.call(feature);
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
