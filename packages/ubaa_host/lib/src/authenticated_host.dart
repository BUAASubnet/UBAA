import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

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

  static Widget shellOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SessionShell>()!.shell;

  @override
  State<AuthenticatedHost> createState() => _AuthenticatedHostState();
}

class _SessionShell extends InheritedWidget {
  const _SessionShell({required this.shell, required super.child});
  final Widget shell;
  @override
  bool updateShouldNotify(_SessionShell oldWidget) => oldWidget.shell != shell;
}

class _AuthenticatedHostState extends State<AuthenticatedHost>
    with WidgetsBindingObserver {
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
  late bool _background = switch (WidgetsBinding.instance.lifecycleState) {
    AppLifecycleState.hidden ||
    AppLifecycleState.paused ||
    AppLifecycleState.detached => true,
    _ => false,
  };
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
    WidgetsBinding.instance.addObserver(this);
    _bindings = HostSessionBindings(session: _session);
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
      gradeWatch: () => _gradeWatch,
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
      !_background &&
      _homeFrameReported &&
      _session.phase.value == AppPhase.home;

  void _checkHomeGrades() {
    if (_canCheckGrades()) _gradeWatch?.onHomeReady(_bindings.homeState.value);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_auth.isActive) return;
    if (state == AppLifecycleState.resumed) _widgets?.onResumed();
    final hidden =
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
    if (_background == hidden) return;
    _background = hidden;
    if (hidden) {
      _widgets?.publish(immediate: true);
    } else {
      _syncLocalPreferences();
      _bindings.onForegroundResumed();
      _gradeWatch?.onForegroundResumed();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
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
        child: _SessionShell(
          shell: _shell == null
              ? const UbaaSplashView()
              : _features.withAssistant(_shell!, _shellKey),
          child: AbsorbPointer(
            absorbing: !_auth.isActive,
            child: widget.navigator,
          ),
        ),
      );
    },
  );

  Widget _buildMainShell() {
    _syncHomeFrameCallback();
    final appInfo = _features.appInfo;
    return UbaaMainShell(
      key: _shellKey,
      user: _session.user.value,
      initialDestination: widget.initialDestination,
      session: ShellSessionInputs(
        connecting: false,
        connectionStatus: _features.connectionStatus,
        onReconnect: () {
          if (_auth.isActive) unawaited(_session.onForegroundResumed());
        },
        onCompleteLogin: _session.needsInteraction.value != null
            ? widget.login.showInPlaceLogin
            : null,
        onLogout: _localData.logoutLocalOwner,
        onLogoutAndClearAccount: _localData.logoutAndClearLocalData,
        onReadDiagnostics: _session.diagnostics.exportText,
        onResetNetworkRouting: () {
          _auth.checkCurrent();
          return _session.resetNetworkRouting();
        },
      ),
      reads: _features.shellReads,
      write: _features.shellWrite,
      cache: ShellCacheInputs(
        readCacheEpoch: _auth.sessionId,
        businessCacheEpoch: _bindings.businessCacheEpoch,
        localPreferencesRevision: _preferenceRevision,
        cacheAccountId: _auth.account.id,
        canClearBusinessCache: true,
        onReadCacheUsage: (_) => _auth.cacheUsage(),
        onClearBusinessCache: (_) async {
          _auth.checkCurrent();
          final result = _auth.clearBusinessCache();
          final values = await Future.wait<Object?>([
            result,
            _widgets?.revoke() ?? Future<void>.value(),
          ]);
          if (mounted && _auth.isActive) setState(() {});
          return values.first! as CacheClearOutcome;
        },
      ),
      home: ShellHomeInputs(
        homeState: _bindings.homeState.value,
        homeStateListenable: _bindings.homeState,
        homeActivity: _bindings.homeActivity,
        onRefreshHome: () async {
          if (_gradeWatch case final watch?) {
            unawaited(watch.check(forceRefresh: true));
          }
          await _features.refreshHome();
        },
        onRetryHomeSource: _bindings.refreshHomeSource,
        onHomeVisibilityChanged: _bindings.onHomeVisibilityChanged,
        onFeatureOpened: widget.onFeatureOpened,
        onLoadRecentFeatures: _localData.readRecentFeatures,
        onSaveRecentFeatures: _localData.saveRecentFeatures,
      ),
      files: _features.shellFiles,
      campus: _features.shellCampus,
      loans: _features.shellLoans,
      hub: _bindings.shellCourseHub,
      app: ShellAppInputs(
        appService: widget.popups.controls,
        appNotices: widget.popups.notices,
        onLoadAppVersion: appInfo.version,
        onOpenAppLink: appInfo.open,
        appearance: widget.appearance,
      ),
      prefs: ShellPreferenceInputs(
        placePreferences: _places.values,
        onSavePlacePreference: (key, value) => _places.save(_auth, key, value),
        onLoadBykcFilters: _localData.readBykcFilters,
        onSaveBykcFilters: _localData.saveBykcFilters,
      ),
      details: _features.shellDetails,
    );
  }
}
