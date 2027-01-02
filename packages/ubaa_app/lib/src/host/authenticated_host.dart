import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';

import 'coordinators/app_service_popups.dart';
import 'coordinators/feature_access.dart';
import 'coordinators/grade_score_watch.dart';
import 'coordinators/login_presenter.dart';
import 'coordinators/schedule_widgets.dart';
import 'session_bindings.dart';

class AuthenticatedHost extends StatefulWidget {
  const AuthenticatedHost({
    required super.key,
    required this.controller,
    required this.session,
    required this.navigator,
    this.gateway,
    this.systemCalendarGateway,
    this.notificationGateway,
    this.preferenceValues,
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
  final ScheduleWidgetGateway? gateway;
  final SystemCalendarGateway? systemCalendarGateway;
  final NotificationGateway? notificationGateway;
  final PreferenceValues? preferenceValues;
  final HostFeatureInputs inputs;
  final HostLoginPresenter login;
  final HostAppServicePopups popups;
  final UiAppearanceSettings appearance;
  final UiDestination initialDestination;
  final ({AppLaunchChannel? channel, String? Function() takePending}) launch;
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
  final _shellKey = GlobalKey<WidgetNavigationState>();
  late final HostSessionBindings _bindings;
  late final HostFeatureAccess _features;
  HostGradeScoreWatch? _gradeWatch;
  ScheduleWidgetCoordinator? _widgets;
  bool _homeFrameReported = false;
  bool _homeFrameCallbackScheduled = false;
  bool _disposed = false;
  Map<String, String> _places = {};
  Future<void> _savePlace(String key, String value) async {
    if (!_auth.isActive || !UiPlaceKeys.all.contains(key)) return;
    setState(() => _places = {..._places, key: value});
    await _auth.trackWrite(_auth.accounts.savePlace(key, _places));
  }

  Future<void> _changeCampus(CampusPreference value) async {
    _auth.checkCurrent();
    await _auth.trackWrite(
      _auth.accounts.writeValue(
        'campus_preference',
        value == CampusPreference.auto ? null : value.wireName,
      ),
    );
    _auth.checkCurrent();
    await _session.setCampusPreference(value);
  }

  @override
  void initState() {
    super.initState();
    _bindings = HostSessionBindings(session: _session);
    if (widget.backgrounded.value) {
      _bindings.onBackgrounded();
    }
    _gradeWatch = HostGradeScoreWatch(
      session: _session,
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
    _places = _auth.accounts.initialPlaces(UiPlaceKeys.all);
  }

  void _installFeatures() {
    _features = HostFeatureAccess(
      beforeBackgroundSync: () =>
          _gradeWatch?.consumeBackgroundEvents() ?? Future<void>.value(),
      onTaskLogin: (context, task) =>
          widget.login.showInPlaceLogin(context, task: task),
      session: _session,
      bindings: _bindings,
      inputs: () => widget.inputs,
      systemCalendarGateway: _auth.accounts.ephemeral
          ? null
          : widget.systemCalendarGateway,
      notificationGateway: _auth.accounts.ephemeral
          ? null
          : widget.notificationGateway,
      preferenceValues: widget.preferenceValues,
    );
    _widgets = ScheduleWidgetCoordinator(
      session: _session,
      gateway: _auth.accounts.ephemeral ? null : widget.gateway,
      launch: widget.launch.channel,
      pendingLink: widget.launch.takePending(),
      shellKey: _shellKey,
      agendaRevision: _bindings.agendaRevision,
      reminder: _features.widgetReminder,
      isDisposed: () => _disposed,
    );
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
          onCampusPreferenceChanged: _changeCampus,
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
        placePreferences: _places,
        savePlacePreference: _savePlace,
        popups: widget.popups,
        appearance: widget.appearance,
        onCompleteLogin: _session.needsInteraction.value != null
            ? widget.login.showInPlaceLogin
            : null,
        gradeWatch: _gradeWatch,
        localPreferencesRevision: _auth.sessionId,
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
    required this.placePreferences,
    required this.savePlacePreference,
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
       _popups = popups,
       _gradeWatch = gradeWatch,
       _onCacheCleared = onCacheCleared,
       connecting = auth.offline.value,
       businessCacheEpoch = bindings.businessCacheEpoch,
       bhpanService = features.bhpan,
       campusAccountService = bindings.campusAccountService;

  final AppSession _session;
  final AuthenticatedSession _auth;
  final HostSessionBindings _bindings;
  final HostFeatureAccess _features;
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
  Future<void> logout() => _session.logoutOwner(_auth);
  @override
  Future<void> logoutAndClearAccount() =>
      _session.logoutOwner(_auth, clearAccount: true);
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
      () => _auth.guard(_auth.accounts.readRecentFeatures);
  @override
  Future<void> Function(List<FeatureId>)? get saveRecentFeatures =>
      (value) => _auth.guard(
        () => _auth.trackWrite(_auth.accounts.saveRecentFeatures(value)),
      );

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
  final Future<void> Function(String, String) savePlacePreference;
  @override
  Future<BykcCourseFilters?> Function()? get loadBykcFilters =>
      () => _auth.guard(_auth.accounts.readBykcFilters);
  @override
  Future<void> Function(BykcCourseFilters)? get saveBykcFilters =>
      (value) => _auth.guard(
        () => _auth.trackWrite(_auth.accounts.saveBykcFilters(value)),
      );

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
  GradesAggregateLoader? get loadAllGrades => (forceRefresh, onProgress) async {
    if (_gradeWatch case final watch?) {
      await watch.consumeBackgroundEvents();
    }
    return _features.loadAllGrades(forceRefresh, onProgress);
  };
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
  ValueListenable<({String? owner, YgdkReminderSettings settings})>?
  get ygdkReminderListenable => _features.widgetReminder;
  @override
  NotificationAccess? get notificationAccess => _features.notificationAccess;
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
