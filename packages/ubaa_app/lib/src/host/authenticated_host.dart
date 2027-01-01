import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/ui.dart';

import 'coordinators/app_service_popups.dart';
import 'coordinators/feature_access.dart';
import 'coordinators/grade_score_watch.dart';
import 'coordinators/host_stores.dart';
import 'coordinators/login_presenter.dart';
import 'coordinators/place_preferences.dart';
import 'coordinators/schedule_widgets.dart';
import 'local_data.dart';
import 'session_bindings.dart';

class AuthenticatedHost extends StatefulWidget {
  const AuthenticatedHost({
    required super.key,
    required this.controller,
    required this.session,
    required this.navigator,
    required this.stores,
    required this.localStores,
    required this.inputs,
    required this.login,
    required this.popups,
    required this.appearance,
    required this.initialDestination,
    required this.launch,
    required this.onFeatureOpened,
    this.onGradeCheckComplete,
    required this.foregroundResumed,
    required this.backgrounded,
    required this.resumed,
  });

  final AppSession controller;
  final AuthenticatedSession session;
  final Widget navigator;
  final HostStores stores;
  final HostLocalDataStores localStores;
  final HostFeatureInputs inputs;
  final HostLoginPresenter login;
  final HostAppServicePopups popups;
  final UiAppearanceSettings appearance;
  final UiDestination initialDestination;
  final ({WidgetLaunchChannel? channel, String? Function() takePending}) launch;
  final ValueChanged<String> onFeatureOpened;
  final ValueChanged<bool>? onGradeCheckComplete;
  final Listenable foregroundResumed;
  final ValueListenable<bool> backgrounded;
  final Listenable resumed;

  static Widget shellOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SessionShell>()?.shell ??
      const UbaaSigningOutView();

  @override
  State<AuthenticatedHost> createState() => _AuthenticatedHostState();
}

class _SessionShell extends InheritedWidget {
  const _SessionShell({required this.shell, required super.child});
  final Widget shell;
  @override
  bool updateShouldNotify(_SessionShell oldWidget) => oldWidget.shell != shell;
}

class _AuthenticatedHostState extends State<AuthenticatedHost> {
  late final _session = widget.controller;
  late final _auth = widget.session;
  HostStores get _stores => widget.stores;
  final _shellKey = GlobalKey<WidgetNavigationState>();
  late final HostSessionBindings _bindings;
  late final HostFeatureAccess _features;
  HostGradeScoreWatch? _gradeWatch;
  ScheduleWidgetCoordinator? _widgets;
  bool _homeFrameReported = false;
  bool _homeFrameCallbackScheduled = false;
  bool _disposed = false;
  int _preferenceRevision = 0;
  late final HostLocalData _localData = HostLocalData(
    session: _session,
    stores: widget.localStores,
    isMounted: () => mounted && _auth.isActive,
    restorePlaces: _places.restore,
    preferencesChanged: () => setState(() => _preferenceRevision++),
  );
  late final _places = HostPlacePreferences(
    store: () => _stores.place,
    migration: () => _localData.preferenceMigration,
    isDisposed: () => _disposed,
    onChanged: () {
      if (mounted) setState(() {});
    },
  );
  @override
  void initState() {
    super.initState();
    _bindings = HostSessionBindings(session: _session);
    if (widget.backgrounded.value) {
      _bindings.onBackgrounded();
    }
    _gradeWatch = HostGradeScoreWatch(
      session: _session,
      store: widget.localStores.gradeScoreStore,
      onCheckComplete: widget.onGradeCheckComplete,
      autoCheckAllowed: _canCheckGrades,
      onChanged: () {
        if (mounted && _auth.isActive) setState(() {});
      },
    );
    _bindings.homeState.addListener(_checkHomeGrades);
    widget.foregroundResumed.addListener(_onForegroundResumed);
    widget.backgrounded.addListener(_onBackgroundedChanged);
    widget.resumed.addListener(_onAppResumed);
    _installFeatures();
    _session.user.addListener(_syncLocalPreferences);
    unawaited(_places.restore(_auth));
    _syncLocalPreferences();
  }

  void _installFeatures() {
    _features = HostFeatureAccess(
      onTaskLogin: (context, task) =>
          widget.login.showInPlaceLogin(context, task: task),
      session: _session,
      bindings: _bindings,
      inputs: () => widget.inputs,
      localData: () => _localData,
      stores: () => _stores,
      systemCalendarGateway: widget.localStores.systemCalendarGateway,
    );
    _widgets = ScheduleWidgetCoordinator(
      session: _session,
      gateway: widget.localStores.gateway,
      launch: widget.launch.channel,
      pendingLink: widget.launch.takePending(),
      shellKey: _shellKey,
      agendaRevision: _bindings.agendaRevision,
      reminder: _features.widgetReminder,
      isDisposed: () => _disposed,
    );
  }

  void _syncLocalPreferences() {
    if (!_auth.isActive) return;
    final user = _session.user.value;
    final migrating = _localData.migratePreferences([
      if (user != null && user.username.isNotEmpty) user.username,
      if (user?.schoolId case final id? when id.isNotEmpty) id,
    ]);
    _localData.syncCampusPreference(migrating: migrating);
  }

  void _syncHomeFrameCallback() {
    if (_disposed || !_auth.isActive) return;
    if (_session.phase.value != AppPhase.home) {
      _homeFrameReported = false;
      _homeFrameCallbackScheduled = false;
      return;
    }
    final needsWidgetLink = _widgets?.needsHomeFrame ?? false;
    if ((_homeFrameReported && !needsWidgetLink) ||
        _homeFrameCallbackScheduled) {
      return;
    }
    _homeFrameCallbackScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _homeFrameCallbackScheduled = false;
      if (!_disposed && _session.phase.value == AppPhase.home) {
        _homeFrameReported = true;
        _widgets?.onHomeFrame();
        _checkHomeGrades();
      }
    });
  }

  bool _canCheckGrades() =>
      !_disposed &&
      !widget.backgrounded.value &&
      _homeFrameReported &&
      _session.phase.value == AppPhase.home;

  void _checkHomeGrades() {
    if (_canCheckGrades()) _gradeWatch?.onHomeReady(_bindings.homeState.value);
  }

  void _onForegroundResumed() {
    if (_disposed || !_auth.isActive) return;
    _gradeWatch?.onForegroundResumed(_bindings.homeState.value);
  }

  void _onBackgroundedChanged() {
    if (_disposed || !_auth.isActive) return;
    if (widget.backgrounded.value) {
      _bindings.onBackgrounded();
      _widgets?.publish(immediate: true);
    } else {
      _syncLocalPreferences();
      _bindings.onForegroundResumed();
    }
  }

  void _onAppResumed() {
    if (_disposed || !_auth.isActive) return;
    _widgets?.onResumed();
    _features.onAppResumed();
  }

  @override
  void didUpdateWidget(covariant AuthenticatedHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.foregroundResumed != widget.foregroundResumed) {
      oldWidget.foregroundResumed.removeListener(_onForegroundResumed);
      widget.foregroundResumed.addListener(_onForegroundResumed);
    }
    if (oldWidget.backgrounded != widget.backgrounded) {
      oldWidget.backgrounded.removeListener(_onBackgroundedChanged);
      widget.backgrounded.addListener(_onBackgroundedChanged);
    }
    if (oldWidget.resumed != widget.resumed) {
      oldWidget.resumed.removeListener(_onAppResumed);
      widget.resumed.addListener(_onAppResumed);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    widget.foregroundResumed.removeListener(_onForegroundResumed);
    widget.backgrounded.removeListener(_onBackgroundedChanged);
    widget.resumed.removeListener(_onAppResumed);
    _session.user.removeListener(_syncLocalPreferences);
    _widgets?.dispose();
    _bindings.homeState.removeListener(_checkHomeGrades);
    _gradeWatch?.dispose();
    _features.dispose();
    _bindings.dispose();
    super.dispose();
  }

  late final _signals = Listenable.merge([
    _session.accountScope,
    _session.user,
    _session.offline,
    _session.needsInteraction,
    _session.assistantListenable,
    _session.assistantExplicitlyDisabledListenable,
    _auth.mutationEpoch,
    _features.scheduleImports.state,
  ]);
  Widget? _shell;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _signals,
    builder: (_, _) {
      if (_auth.isActive) _shell = _buildMainShell();
      return AccountScopeScope(
        controls: AccountScopeControls(
          scope: _session.accountScope.value,
          onCampusPreferenceChanged: _localData.campusPreferenceChanged,
        ),
        child: CloudSyncScope(
          service: _auth.cloudSync,
          bhpanService: _features.bhpan,
          child: _SessionShell(
            shell: _shell == null
                ? const UbaaSplashView()
                : _features.withAssistant(_shell!, _shellKey),
            child: AbsorbPointer(
              absorbing: !_auth.isActive,
              child: widget.navigator,
            ),
          ),
        ),
      );
    },
  );

  Widget _buildMainShell() {
    _syncHomeFrameCallback();
    return UbaaMainShell(
      key: _shellKey,
      initialDestination: widget.initialDestination,
      host: _HostShellAdapter(
        session: _session,
        auth: _auth,
        bindings: _bindings,
        features: _features,
        localData: _localData,
        places: _places,
        popups: widget.popups,
        appearance: widget.appearance,
        onCompleteLogin: _session.needsInteraction.value != null
            ? widget.login.showInPlaceLogin
            : null,
        gradeWatch: _gradeWatch,
        localPreferencesRevision: _preferenceRevision,
        onFeatureOpened: widget.onFeatureOpened,
        onCacheCleared: () {
          if (mounted && _auth.isActive) setState(() {});
        },
      ),
    );
  }
}

final class _HostShellAdapter implements UbaaShellHost {
  _HostShellAdapter({
    required AppSession session,
    required AuthenticatedSession auth,
    required HostSessionBindings bindings,
    required HostFeatureAccess features,
    required HostLocalData localData,
    required HostPlacePreferences places,
    required HostAppServicePopups popups,
    required this.appearance,
    required this.onCompleteLogin,
    required HostGradeScoreWatch? gradeWatch,
    required this.localPreferencesRevision,
    required this.onFeatureOpened,
    required VoidCallback onCacheCleared,
  }) : _session = session,
       _auth = auth,
       _bindings = bindings,
       _features = features,
       _localData = localData,
       _places = places,
       _popups = popups,
       _gradeWatch = gradeWatch,
       _onCacheCleared = onCacheCleared,
       connecting = auth.offline.value,
       businessCacheEpoch = bindings.businessCacheEpoch,
       placePreferences = places.values,
       bhpanService = features.bhpan,
       campusAccountService = bindings.campusAccountService;

  final AppSession _session;
  final AuthenticatedSession _auth;
  final HostSessionBindings _bindings;
  final HostFeatureAccess _features;
  final HostLocalData _localData;
  final HostPlacePreferences _places;
  final HostAppServicePopups _popups;
  final HostGradeScoreWatch? _gradeWatch;
  final VoidCallback _onCacheCleared;

  @override
  UserSummary? get user => _session.user.value;
  @override
  final bool connecting;
  @override
  String? get connectionStatus => _features.connectionStatus;
  @override
  String? get needsInteractionReason => _session.needsInteraction.value;
  @override
  VoidCallback? get onReconnect =>
      () => unawaited(_session.resetNetworkRouting().catchError((Object _) {}));
  @override
  final ValueChanged<BuildContext>? onCompleteLogin;
  @override
  Future<void> logout() => _localData.logoutLocalOwner();
  @override
  Future<void> logoutAndClearAccount() => _localData.logoutAndClearLocalData();
  @override
  String Function()? get readDiagnostics => _session.diagnostics.exportText;
  @override
  Future<void> Function()? get resetNetworkRouting =>
      _session.resetNetworkRouting;

  @override
  int get readCacheEpoch => _auth.store.accountEpoch;
  @override
  final int businessCacheEpoch;
  @override
  final int localPreferencesRevision;
  @override
  String? get cacheAccountId => _auth.account.id;
  @override
  bool get canClearBusinessCache => _auth.isActive;
  @override
  Future<BridgeCacheUsage> Function(String)? get readCacheUsage =>
      (accountId) async {
        _auth.checkCurrent();
        if (_auth.account.id != accountId) {
          throw UbaaErrorMapper.fromCode(UbaaErrorCode.operationConflict);
        }
        return _auth.cacheUsage();
      };
  @override
  Future<CacheClearOutcome> Function(String)? get clearBusinessCache =>
      (accountId) async {
        _auth.checkCurrent();
        if (_auth.account.id != accountId) {
          throw UbaaErrorMapper.fromCode(UbaaErrorCode.operationConflict);
        }
        final outcome = await _auth.clearBusinessCache();
        _onCacheCleared();
        return outcome;
      };

  @override
  bool get writesEnabled => true;
  @override
  Future<ActionResult> Function(BhpanMutation)? get bhpanWrite =>
      _features.bhpanWrite;
  @override
  Future<void> Function(WriteOperation)? get onWriteCompleted =>
      _features.onWriteCompleted;

  @override
  ResourceStore? get store => _auth.store;
  @override
  Future<void> refresh() => _bindings.refreshHome();
  @override
  Future<void> retryFeature(FeatureId feature) =>
      _bindings.refreshHomeSource(feature);
  @override
  int get agendaEpoch => _features.agendaEpoch;

  @override
  HomeState? get homeState => _bindings.homeState.value;
  @override
  ValueListenable<HomeState>? get homeStateListenable => _bindings.homeState;
  @override
  ValueListenable<SyncActivity>? get homeActivity => _bindings.homeActivity;
  @override
  Clock? get homeClock => null;
  @override
  Future<void> Function()? get onRefreshHome => () async {
    if (_gradeWatch case final watch?) {
      unawaited(watch.check(forceRefresh: true));
    }
    await _features.refreshHome();
  };
  @override
  Future<void> Function(FeatureId)? get onRetryHomeSource =>
      _bindings.refreshHomeSource;
  @override
  ValueChanged<bool>? get onHomeVisibilityChanged =>
      _bindings.onHomeVisibilityChanged;
  @override
  final ValueChanged<String>? onFeatureOpened;
  @override
  Future<List<FeatureId>> Function()? get loadRecentFeatures =>
      _localData.readRecentFeatures;
  @override
  Future<void> Function(List<FeatureId>)? get saveRecentFeatures =>
      _localData.saveRecentFeatures;

  @override
  ValueListenable<CourseHubSnapshot>? get courseHub => _bindings.courseHub;
  @override
  VoidCallback? get onEnterCourseHub => _bindings.onEnterCourseHub;
  @override
  VoidCallback? get onLeaveCourseHub => _bindings.onLeaveCourseHub;
  @override
  Future<void> Function()? get refreshCourseHub => _bindings.refreshCourseHub;
  @override
  SetJudgeLink? get setCourseHubJudgeLink => _bindings.setCourseHubJudgeLink;

  @override
  final BhpanService? bhpanService;
  @override
  Future<BhpanLocalFile?> Function()? get pickBhpanFile =>
      _features.pickBhpanFile;
  @override
  Future<BhpanDownloadDestination?> Function(String, bool Function())?
  get pickBhpanDownload => _features.pickBhpanDownload;
  @override
  Future<BhpanDownloadDestination?> Function(String, bool Function())?
  get previewBhpanFile => _features.previewBhpanFile;
  @override
  UiError Function(BhpanService, Object, StackTrace)?
  get recordBhpanDeliveryFailure => _features.recordBhpanDeliveryFailure;
  @override
  CloudPrintAccess? get cloudPrintService => _features.cloudPrint;

  @override
  final CampusAccountService? campusAccountService;
  @override
  CloudSyncService? get cloudSync => _auth.cloudSync;
  @override
  ValueListenable<CampusAccountOverview>? get campusOverview =>
      _bindings.campusOverview;
  @override
  ValueChanged<bool>? get onCampusVisibilityChanged =>
      _bindings.onCampusVisibilityChanged;
  @override
  IhomeService? get ihomeService => _features.ihome;
  @override
  MailAccess? get mailAccess => _features.mailAccess;
  @override
  RepairAccess? get repairAccess => _features.repairAccess;
  @override
  ReadHealthCloud? get healthCloudRead => _features.readHealthCloud;
  @override
  ReadDormitory? get dormitoryRead => _features.readDormitory;
  @override
  FinanceService? get financeService => _features.finance;

  @override
  LibraryLoansReader? get readLibraryLoans => _bindings.readLibraryLoans;
  @override
  ValueChanged<bool>? get onLoansVisibilityChanged =>
      _bindings.onLoansVisibilityChanged;
  @override
  LibraryLoanRenewExecutor? get libraryLoanRenew => _features.libraryLoanRenew;
  @override
  LibbookReserveExecutor? get libbookReserve => _features.libbookReserve;
  @override
  LibbookCancelExecutor? get libbookCancel => _features.libbookCancel;

  @override
  AppServiceControls? get appService => _popups.controls;
  @override
  AppServiceNotices? get appNotices => _popups.notices;
  @override
  AppUpdateControls? get appUpdate => _popups.updateControls;
  @override
  Future<String?> Function()? get loadAppVersion => _features.appInfo.version;
  @override
  Future<bool> Function(AppLink)? get openAppLink => _features.appInfo.open;
  @override
  final UiAppearanceSettings appearance;

  @override
  final Map<String, String> placePreferences;
  @override
  Future<void> Function(String, String)? get savePlacePreference =>
      (key, value) => _places.save(_auth, key, value);
  @override
  Future<BykcCourseFilters?> Function()? get loadBykcFilters =>
      _localData.readBykcFilters;
  @override
  Future<void> Function(BykcCourseFilters)? get saveBykcFilters =>
      _localData.saveBykcFilters;

  @override
  AgendaAccess get agenda => _features.agendaAccess;
  @override
  Future<ReadResult<List<Term>>> Function(bool)? get loadExamTerms =>
      _features.loadExamTerms;
  @override
  Future<ReadResult<List<Term>>> Function(bool)? get loadScheduleTerms =>
      _features.loadScheduleTerms;
  @override
  Future<ReadResult<List<Week>>> Function(String, bool)?
  get loadScheduleWeeks => _features.loadScheduleWeeks;
  @override
  Map<String, ScheduleImportState> get scheduleImports =>
      _features.scheduleImports.state.value;
  @override
  Future<void> Function(String)? get saveScheduleImport =>
      _features.scheduleImports.save;
  @override
  ValueChanged<String>? get cancelScheduleImport =>
      _features.scheduleImports.cancel;
  @override
  GradesAggregateLoader? get loadAllGrades => _features.loadAllGrades;
  @override
  GradeScoreNotice? get gradeScoreNotice => _gradeWatch?.notice;
  @override
  VoidCallback? get consumeGradeScoreNotice => _gradeWatch?.consumeNotice;
  @override
  Future<YgdkReminderSettings> Function()? get loadYgdkReminder =>
      _features.ygdkLoadReminder;
  @override
  Future<void> Function(YgdkReminderSettings)? get saveYgdkReminder =>
      _features.ygdkSaveReminder;
  @override
  ValueChanged<YgdkReminderSettings?>? get publishYgdkReminder =>
      _features.publishYgdkReminder;
  @override
  YgdkSubmitExecutor? get ygdkSubmit => _features.ygdkSubmit;
  @override
  YgdkPhotoPicker? get ygdkPickPhoto => _features.ygdkPickPhoto;
  @override
  YgdkPhotoPicker? get ygdkCapturePhoto => _features.ygdkCapturePhoto;
  @override
  CgyyLockDisplayOpen? get cgyyOpenLockDisplay => _features.cgyyOpenLockDisplay;
  @override
  CgyyLockDisplayRead? get cgyyReadLockDisplay => _features.cgyyReadLockDisplay;
  @override
  Future<ReadResult<CgyyPurposeTypes>> Function(bool)? get cgyyLoadPurposes =>
      _features.cgyyLoadPurposes;
  @override
  Future<CgyyReservationDefaults?> Function()? get cgyyLoadDefaults =>
      _features.cgyyLoadDefaults;
  @override
  Future<void> Function(CgyyReservationDefaults)? get cgyySaveDefaults =>
      _features.cgyySaveDefaults;
  @override
  HangzhouCgyyShellCallbacks? get cgyyHangzhou => _features.cgyyHangzhou;
  @override
  CgyyCancelExecutor? get cgyyCancel => _features.cgyyCancel;
  @override
  CgyyReservationExecutor? get cgyySubmit => _features.cgyySubmit;
  @override
  SigninCallbacks get signin => _features.signin;
  @override
  EvaluationSubmitExecutor? get evaluationSubmit => _features.evaluationSubmit;
  @override
  ValueListenable<EvaluationSubmitProgress?>? get evaluationSubmitProgress =>
      _auth.evaluationSubmitProgress;
  @override
  SpocFilesAccess? get spocFiles => _features.spocFiles;
  @override
  SpocClassroomAccess? get classroomAccess => _features.classroomAccess;
  @override
  SpocSubmitExecutor? get spocSubmit => _features.spocSubmit;
  @override
  SpocSubmitFilePicker? get pickSpocFile => _features.pickSpocFile;
  @override
  Future<ActionResult> Function(WriteOperation, int)? get bykcCourseAction =>
      _features.bykcCourseAction;
  @override
  BykcSignExecutor? get bykcSign => _features.bykcSign;
  @override
  BykcCourseImageLoader? get loadBykcCourseImage =>
      _features.loadBykcCourseImage;
  @override
  BykcCourseImageSaver? get saveBykcCourseImage =>
      _features.saveBykcCourseImage;
}
