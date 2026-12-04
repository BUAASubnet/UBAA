import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/src/controller/home/coordinator.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import 'home_todos.dart';

Future<void> _ignore() async {}
Future<void> _ignoreFeature(FeatureId _) async {}
void _ignoreRoute(RoutePolicy _) {}

typedef ShellFixtureWrite = ({
  WriteState state,
  WritePreparationRunner prepare,
  WriteCancellationRunner cancel,
  WriteConfirmationRunner confirm,
});

/// 保存场景传入的替身，让独立、首页和写入测试共用一次主壳构造。
class ShellFixture {
  const ShellFixture({
    this.user = const UserSummary(username: 'synthetic'),
    this.homeClock,
    this.snapshots = const {},
    this.ygdkAccess = const YgdkDetailAccess(),
    this.cgyyAccess = const CgyyDetailAccess(),
    this.homeState,
    this.agendaEpoch = 0,
    this.agendaSchoolRoute,
    this.agenda = const AgendaAccess(),
    this.onLoadBykcFilters,
    this.onSaveBykcFilters,
    this.onLoadRecentFeatures,
    this.onFeatureOpened,
    this.onSaveRecentFeatures,
    this.routePolicy = RoutePolicy.auto,
    this.appService,
    this.appNotices,
    this.onRefresh = _ignore,
    this.onRetryFeature = _ignoreFeature,
    this.onLogout = _ignore,
    this.onLogoutAndClearAccount = _ignore,
    this.onRoutePolicyChanged = _ignoreRoute,
    this.initialDestination = UiDestination.home,
    this.campusAccountService,
    this.bhpanService,
    this.cloudPrintService,
    this.connecting = false,
    this.connectionStatus,
    this.writeReadbacks = const [],
    this.onDismissWriteReadback,
    this.onCompleteLogin,
    this.appearance = const UiAppearanceSettings(),
    this.readCacheEpoch = 0,
    this.businessCacheEpoch = 0,
    this.cacheAccountId,
    this.onReadCacheUsage,
    this.onClearBusinessCache,
    this.examAccess = const ExamDetailAccess(),
    this.scheduleAccess = const ScheduleDetailAccess(),
    this.onLoadAppVersion,
    this.healthCloudRead,
    this.financeService,
    this.onOpenAppLink,
    this.readLibraryLoans,
    this.gradesAccess = const GradesDetailAccess(),
    this.activeRoutes = const [],
    this.writeState = const WriteState.idle(),
    this.onRunWritePrepare,
    this.onCancelWrite,
    this.onConfirmWrite,
    this.onFeatureQuery,
    this.onPrepareBykcWrite,
    this.onPrepareBykcSignWrite,
    this.signinAccess = const SigninDetailAccess(),
    this.libbookAccess = const LibbookDetailAccess(),
    this.onPrepareLibraryLoanRenewWrite,
    this.evaluationAccess = const EvaluationDetailAccess(),
    this.courseHub,
    this.onNeedCourseHub,
    this.onDiscardWriteIntent,
    this.onCommitWrite,
    this.placePreferences = const {},
    this.onSavePlacePreference,
  });

  final UserSummary? user;
  final Clock? homeClock;
  final Map<FeatureId, FeatureSnapshot> snapshots;
  final YgdkDetailAccess ygdkAccess;
  final CgyyDetailAccess cgyyAccess;
  final HomeState? homeState;
  final int agendaEpoch;
  final ConnectionMode? agendaSchoolRoute;
  final AgendaAccess agenda;
  final Future<BykcCourseFilters?> Function()? onLoadBykcFilters;
  final Future<void> Function(BykcCourseFilters)? onSaveBykcFilters;
  final Future<List<FeatureId>> Function()? onLoadRecentFeatures;
  final ValueChanged<String>? onFeatureOpened;
  final Future<void> Function(List<FeatureId>)? onSaveRecentFeatures;
  final RoutePolicy routePolicy;
  final AppServiceControls? appService;
  final AppServiceNotices? appNotices;
  final Future<void> Function() onRefresh;
  final Future<void> Function(FeatureId feature) onRetryFeature;
  final Future<void> Function() onLogout;
  final Future<void> Function() onLogoutAndClearAccount;
  final ValueChanged<RoutePolicy> onRoutePolicyChanged;
  final UiDestination initialDestination;
  final CampusAccountService? campusAccountService;
  final BhpanService? bhpanService;
  final CloudPrintAccess? cloudPrintService;
  final bool connecting;
  final String? connectionStatus;
  final List<WriteReadbackHint> writeReadbacks;
  final Future<void> Function(String)? onDismissWriteReadback;
  final ValueChanged<BuildContext>? onCompleteLogin;
  final UiAppearanceSettings appearance;
  final int readCacheEpoch;
  final int businessCacheEpoch;
  final String? cacheAccountId;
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
  final GradesDetailAccess gradesAccess;
  final List<ConnectionMode> activeRoutes;
  final WriteState writeState;
  final WritePreparationRunner? onRunWritePrepare;
  final WriteCancellationRunner? onCancelWrite;
  final WriteConfirmationRunner? onConfirmWrite;
  final Future<void> Function(FeatureId feature, FeatureQuery query)?
  onFeatureQuery;
  final Future<WriteIntent> Function(WriteOperation operation, int courseId)?
  onPrepareBykcWrite;
  final BykcSignPreparer? onPrepareBykcSignWrite;
  final SigninDetailAccess signinAccess;
  final LibbookDetailAccess libbookAccess;
  final LibraryLoanRenewPreparer? onPrepareLibraryLoanRenewWrite;
  final EvaluationDetailAccess evaluationAccess;
  final ValueListenable<CourseHubSnapshot>? courseHub;
  final VoidCallback? onNeedCourseHub;
  final WriteIntentDiscarder? onDiscardWriteIntent;
  final Future<WriteCommitResult> Function(String intentId)? onCommitWrite;

  UbaaMainShell build({HomeCoordinator? home, ShellFixtureWrite? write}) =>
      UbaaMainShell(
        user: user,
        initialDestination: initialDestination,
        session: ShellSessionInputs(
          routePolicy: routePolicy,
          activeRoutes: activeRoutes,
          onRoutePolicyChanged: onRoutePolicyChanged,
          connecting: connecting,
          connectionStatus: connectionStatus,
          onCompleteLogin: onCompleteLogin,
          onLogout: onLogout,
          onLogoutAndClearAccount: onLogoutAndClearAccount,
        ),
        reads: ShellReadInputs(
          snapshots: snapshots,
          onRefresh: onRefresh,
          onRetryFeature: onRetryFeature,
          onFeatureQuery: onFeatureQuery,
          agendaEpoch: agendaEpoch,
          agendaSchoolRoute: agendaSchoolRoute,
        ),
        write: ShellWriteInputs(
          writeState: write?.state ?? writeState,
          onRunWritePrepare: write?.prepare ?? onRunWritePrepare,
          onCancelWrite: write?.cancel ?? onCancelWrite,
          onConfirmWrite: write?.confirm ?? onConfirmWrite,
          onDiscardWriteIntent: onDiscardWriteIntent,
          onCommitWrite: onCommitWrite,
          writeReadbacks: writeReadbacks,
          onDismissWriteReadback: onDismissWriteReadback,
        ),
        cache: ShellCacheInputs(
          readCacheEpoch: readCacheEpoch,
          businessCacheEpoch: businessCacheEpoch,
          cacheAccountId: cacheAccountId,
          onReadCacheUsage: onReadCacheUsage,
          onClearBusinessCache: onClearBusinessCache,
        ),
        home: ShellHomeInputs(
          homeState: home?.state ?? homeState,
          homeClock: homeClock,
          onRefreshHome: home?.refresh,
          onRetryHomeSource: home?.retry,
          onFeatureOpened: onFeatureOpened,
          onLoadRecentFeatures: onLoadRecentFeatures,
          onSaveRecentFeatures: onSaveRecentFeatures,
        ),
        files: ShellFileInputs(
          bhpanService: bhpanService,
          cloudPrintService: cloudPrintService,
        ),
        campus: ShellCampusInputs(
          campusAccountService: campusAccountService,
          healthCloudRead: healthCloudRead,
          financeService: financeService,
        ),
        loans: ShellLibraryInputs(
          readLibraryLoans: readLibraryLoans,
          libbookAccess: libbookAccess,
          onPrepareLibraryLoanRenewWrite: onPrepareLibraryLoanRenewWrite,
        ),
        hub: ShellCourseHubInputs(
          courseHub: courseHub,
          onNeedCourseHub: onNeedCourseHub,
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
          ygdkAccess: home == null ? ygdkAccess : _homeYgdkAccess(home),
          cgyyAccess: cgyyAccess,
          signinAccess: signinAccess,
          evaluationAccess: evaluationAccess,
          onPrepareBykcWrite: onPrepareBykcWrite,
          onPrepareBykcSignWrite: onPrepareBykcSignWrite,
        ),
      );

  YgdkDetailAccess _homeYgdkAccess(HomeCoordinator home) => YgdkDetailAccess(
    recordsReadback: ygdkAccess.recordsReadback,
    loadReminder: ygdkAccess.loadReminder,
    saveReminder: ygdkAccess.saveReminder,
    publishReminder: home.setReminder,
    prepareSubmit: ygdkAccess.prepareSubmit,
    pickPhoto: ygdkAccess.pickPhoto,
    capturePhoto: ygdkAccess.capturePhoto,
    refreshAfterWrite: ygdkAccess.refreshAfterWrite,
  );
}

/// 界面夹具复用生产首页编排，模拟后端只提供既有来源数据。
class HomeShellHarness extends StatefulWidget {
  const HomeShellHarness({
    super.key,
    required this.fixture,
    this.write,
    this.project,
    this.loadSupplement,
  });
  final ShellFixture fixture;
  final ShellFixtureWrite? write;
  final HomeTodoReader? project;
  final Future<FeatureResult> Function(HomeSupplement, bool)? loadSupplement;
  @override
  State<HomeShellHarness> createState() => _HomeShellHarnessState();
}

class _HomeShellHarnessState extends State<HomeShellHarness> {
  late final HomeCoordinator model;
  @override
  void initState() {
    super.initState();
    model = HomeCoordinator(
      loadSupplement: (s, f) =>
          widget.loadSupplement?.call(s, f) ??
          Future.value(const FeatureResult.empty()),
      loadDay: (_, _) async => const FeatureResult.empty(),
      project: (r) => (widget.project ?? homeTodoFixture)(r),
      refreshMain: () => widget.fixture.onRefresh(),
      retryMain: (f) => widget.fixture.onRetryFeature(f),
      changed: () {
        if (mounted) setState(() {});
      },
      now: () => (widget.fixture.homeClock ?? clock).now(),
    );
    sync();
  }

  void sync() {
    final shell = widget.fixture;
    model.update(
      owner: (
        shell.user?.username,
        shell.routePolicy,
        shell.businessCacheEpoch,
      ),
      snapshots: shell.snapshots,
      epoch: shell.readCacheEpoch,
      agenda: shell.agendaEpoch,
      active: true,
      online: widget.loadSupplement != null && !shell.connecting,
      blocked: false,
      foreground: true,
      readDays: false,
    );
  }

  @override
  void didUpdateWidget(covariant HomeShellHarness oldWidget) {
    super.didUpdateWidget(oldWidget);
    sync();
  }

  @override
  void dispose() {
    model.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.fixture.build(home: model, write: widget.write);
}
