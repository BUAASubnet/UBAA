import 'dart:async';
import 'dart:typed_data';

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart' hide SpocSubmitAction;

import 'async_pause.dart';
import 'demo_classroom.dart';

BootstrapData sampleBootstrapData({
  String accountId = 'fixture-user',
  Map<String, String> initialPrefs = const {},
  String? displayName = '测试同学',
  int mutationSeq = 1,
  int accountEpoch = 1,
  DateTime? fetchedAt,
  List<TodayClass> todayClasses = const <TodayClass>[
    TodayClass(bizName: '高等数学', time: '08:00-09:35', place: '沙河 J3-201'),
  ],
  List<HomeTodo> homeTodos = const <HomeTodo>[],
  ReadResult<WeeklySchedule>? weekSchedule,
}) {
  final ts = fetchedAt ?? DateTime.now();
  final scopeDate = homeDateKey(homeCampusTime(ts));
  final evidence = DataEvidence(
    origin: DataOrigin.persisted,
    fetchedAt: ts,
    complete: true,
    savedForOffline: true,
    accountId: accountId,
    scopeDate: scopeDate,
  );
  return BootstrapData(
    initialPrefs: initialPrefs,
    todaySchedule: ReadResult<BridgeTodaySchedule>(
      data: BridgeTodaySchedule(classes: todayClasses, date: scopeDate),
      evidence: evidence,
    ),
    weekSchedule: weekSchedule,
    homeTodos: homeTodos,
    maskedProfile: UserSummary(username: accountId, displayName: displayName),
    displayProfile: UserSummary(username: accountId, displayName: displayName),
    campusProfile: PortalProfile(
      identity: '本科生',
      department: '计算机学院',
      fetchedAt: ts.millisecondsSinceEpoch ~/ 1000,
    ),
    mutationSeq: mutationSeq,
    accountEpoch: accountEpoch,
    fetchedAt: ts,
  );
}

final class FakeSigninScanHandle implements SigninScanHandle {
  FakeSigninScanHandle({
    Future<ActionResult> Function(String qrContent)? onCommit,
  }) : _onCommit = onCommit;

  final Future<ActionResult> Function(String qrContent)? _onCommit;
  bool cancelled = false;
  final List<String> committedQrs = <String>[];

  @override
  Future<ActionResult> commit(String qrContent) async {
    committedQrs.add(qrContent);
    if (_onCommit != null) return _onCommit(qrContent);
    return const ActionResult(
      operation: WriteOperation.signinCommitScan,
      success: true,
      message: '合成签到成功',
    );
  }

  @override
  void cancel() {
    cancelled = true;
  }
}

final class FakeBridgeAdapter implements BridgeAdapter {
  FakeBridgeAdapter({
    this.openClientFactory,
    this.accountClientFactory,
    this.bootstrapFactory,
    this.bootstrapByAccount = const <String, BootstrapData>{},
    this.openError,
    this.openAccountError,
  });

  FakeBridgeSessionClient Function()? openClientFactory;
  FakeBridgeSessionClient Function(String accountId, String expectedIdentity)?
  accountClientFactory;
  BootstrapData Function(String accountId, String expectedIdentity)?
  bootstrapFactory;
  Map<String, BootstrapData> bootstrapByAccount;
  Object? openError;
  Object? openAccountError;

  final List<FakeBridgeSessionClient> openedPreAuthClients =
      <FakeBridgeSessionClient>[];
  final Map<String, FakeBridgeSessionClient> accountClients =
      <String, FakeBridgeSessionClient>{};

  @override
  Future<BridgeSessionClient> openEphemeral({
    required String configDir,
    BridgeAppService? appService,
  }) async {
    final client =
        await open(configDir: configDir, appService: appService)
            as FakeBridgeSessionClient;
    client.ephemeral = true;
    return client;
  }

  @override
  Future<void> clearAccountData({
    required String configDir,
    required String accountId,
  }) async {
    await onClearAccount?.call(accountId);
    clearedAccounts.add(accountId);
  }

  @override
  Future<void> revokeNotificationStorage({
    required String configDir,
    required String accountId,
  }) async {
    await onRevokeNotificationStorage?.call(configDir, accountId);
    revokedNotificationAccounts.add((
      configDir: configDir,
      accountId: accountId,
    ));
  }

  Future<void> Function(String id)? onClearAccount;
  Future<void> Function(String configDir, String accountId)?
  onRevokeNotificationStorage;
  final clearedAccounts = <String>[];
  final revokedNotificationAccounts =
      <({String configDir, String accountId})>[];
  @override
  Future<BridgeSessionClient> open({
    required String configDir,
    BridgeAppService? appService,
  }) async {
    if (openError != null) throw openError!;
    final client = openClientFactory?.call() ?? FakeBridgeSessionClient();
    client._bootstrapFactory = bootstrapFactory;
    openedPreAuthClients.add(client);
    return client;
  }

  @override
  ({BridgeSessionClient client, BootstrapData snapshot}) openAccount({
    required String configDir,
    BridgeAppService? appService,
    required String accountId,
    required String expectedIdentity,
    required List<int> accountKey,
  }) {
    if (openAccountError != null) throw openAccountError!;
    final client =
        accountClientFactory?.call(accountId, expectedIdentity) ??
        FakeBridgeSessionClient(accountId: expectedIdentity);
    accountClients[accountId] = client;
    final snapshot =
        bootstrapFactory?.call(accountId, expectedIdentity) ??
        bootstrapByAccount[expectedIdentity] ??
        bootstrapByAccount[accountId] ??
        sampleBootstrapData(accountId: expectedIdentity);
    client._bootstrapHomeTodos = snapshot.homeTodos;
    return (client: client, snapshot: snapshot);
  }
}

class FakeBridgeSessionClient implements BridgeSessionClient {
  FakeBridgeSessionClient({
    this.accountId = 'fixture-user',
    this.classroom = const DemoClassroomService(),
    this.spocFiles = const DemoClassroomService(),
    AccountScope scope = const AccountScope(
      academic: StudentKind.undergraduate,
      detectedCampus: CampusArea.beijing,
      campusPreference: CampusPreference.auto,
    ),
  }) : _scope = scope;

  final String accountId;
  @override
  final ClassroomService classroom;
  @override
  final SpocFilesService spocFiles;

  @override
  IhomeService? get ihome => null;
  @override
  MailService? get mail => fakeMailService;
  @override
  RepairService? get repair => null;
  @override
  BhpanService? get bhpan => fakeBhpanService;
  @override
  CloudPrintService? get cloudPrint => null;
  @override
  AgendaBackend? get agendaBackend => fakeAgendaBackend;
  @override
  CloudSyncBackend? get cloudSyncBackend => fakeCloudSyncBackend;

  MailService? fakeMailService;
  BhpanService? fakeBhpanService;
  AgendaBackend? fakeAgendaBackend;
  CloudSyncBackend? fakeCloudSyncBackend;

  final StreamController<AppBridgeEvent> _events =
      StreamController<AppBridgeEvent>.broadcast(sync: true);

  bool savedSession = false;
  int mutationSeq = 1;
  final localImportedSchedules = <String, List<BridgeCourseHubWeek>>{};
  final remoteImportedSchedules = <String, List<BridgeCourseHubWeek>>{};
  final importedScheduleRequests = <String>[];
  int disposeCalls = 0;
  int logoutCalls = 0;
  int resetNetworkRoutingCalls = 0;
  int prepareManualRetryCalls = 0;
  int clearBusinessCacheCalls = 0;
  int? boundGeneration;
  bool? boundRetainSession;
  String? boundExpectedUsername;
  int revokeGenerationCalls = 0;

  final List<bool> networkChangedCalls = <bool>[];
  final List<({Duration backgroundDuration, bool networkChanged})>
  foregroundResumes = <({Duration backgroundDuration, bool networkChanged})>[];
  final List<({String requestId, String password})> suppliedL0bCredentials =
      <({String requestId, String password})>[];
  final List<String> declinedL0bRequestIds = <String>[];
  final List<String> declinedTransientL0bRequestIds = <String>[];
  final List<CoreSlotId> fetchedCoreSlots = <CoreSlotId>[];
  final List<CoreSlotId> localReadCoreSlots = <CoreSlotId>[];
  final List<DynamicResourceKey> fetchedDynamicSlots = <DynamicResourceKey>[];
  final List<DynamicResourceKey> cancelledDynamicKeys = <DynamicResourceKey>[];
  final List<WriteOperation> writeOperations = <WriteOperation>[];

  final Map<CoreSlotId, Object?> localCoreData = <CoreSlotId, Object?>{};
  final Map<CoreSlotId, Object?> remoteCoreData = <CoreSlotId, Object?>{};
  final Map<DynamicResourceKey, Object?> localDynamicData =
      <DynamicResourceKey, Object?>{};
  final Map<DynamicResourceKey, Object?> remoteDynamicData =
      <DynamicResourceKey, Object?>{};

  AsyncPause? loginPause;
  Object? loginError;
  BridgeLoginOutcome? loginOutcome;
  AsyncPause? activatePause;
  BootstrapData? activateSnapshot;
  BootstrapData Function(String, String)? _bootstrapFactory;
  AsyncPause? Function(CoreSlotId id)? corePauseFor;
  AsyncPause? Function(DynamicResourceKey key)? dynamicPauseFor;
  Future<Object?> Function(
    CoreSlotId id,
    bool forceRefresh,
    RequestCancellation? cancellation,
  )?
  onFetchCoreSlot;
  Future<Object?> Function(
    DynamicResourceKey key,
    bool forceRefresh,
    RequestCancellation? cancellation,
  )?
  onFetchDynamicSlot;
  Future<Object?> Function(
    CoreSlotId id,
    String? scopeKey,
    bool forceRefresh,
    RequestCancellation? cancellation,
  )?
  onFetchCoreSlotWithScope;
  Future<Object?> Function(CoreSlotId id, {String? scopeKey})?
  onReadLocalCoreSlot;
  Future<Object?> Function(DynamicResourceKey key)? onReadLocalDynamicSlot;
  bool localCoreFallsThroughToFetch = false;
  Future<SigninScanHandle> Function()? onPrepareSigninScan;
  ScannedSigninQr Function(String raw)? onParseSigninScanQr;
  Future<ActionResult> Function(int courseId)? onBykcSelect;
  Future<ActionResult> Function(int courseId)? onBykcDeselect;
  Future<ActionResult> Function({
    required int courseId,
    required BykcSignKind kind,
    double? lat,
    double? lng,
  })?
  onBykcSign;
  Future<ActionResult> Function(LibbookReserveAction action)? onLibbookReserve;
  Future<ActionResult> Function(LibbookCancelAction action)?
  onLibbookCancelBooking;
  Future<ActionResult> Function(String loanId)? onLibraryLoanRenew;
  Future<ActionResult> Function(YgdkSubmitInput input)? onYgdkSubmit;
  Future<ActionResult> Function(CgyySubmitInput input)? onCgyySubmitReservation;
  Future<ActionResult> Function(int orderId)? onCgyyCancelOrder;
  Future<ActionResult> Function(HangzhouCgyySubmitInput input)?
  onHangzhouCgyySubmitReservation;
  Future<ActionResult> Function({required int orderId, required String reason})?
  onHangzhouCgyyCancelOrder;
  Future<ActionResult> Function(List<EvaluationSubmitTarget> targets)?
  onEvaluationSubmitCourses;
  Future<ActionResult> Function({
    required SpocSubmitAction action,
    required String path,
    required String name,
  })?
  onSpocSubmitAssignment;
  Future<ActionResult> Function(WriteOperation op)? onWrite;
  Future<List<HomeTodo>?> Function(HomeTodoRequest request)? onProjectHomeTodos;
  final Map<String, List<String>> judgeOverridesByTerm =
      <String, List<String>>{};
  bool ephemeral = false;
  final gradeChecks = <String>[];
  final gradeNotices = <String, GradeScoreNotice>{};
  BridgeCacheUsage? fakeCacheUsage;
  CampusAccountSnapshot cachedCampusAccount = const CampusAccountSnapshot();
  ReadResult<FinanceIncomes>? cachedFinance;
  ReadResult<FinancePrivateReimbursements>? cachedFinancePrivateReimbursements;

  AccountScope _scope;
  List<HomeTodo>? _bootstrapHomeTodos;

  void emitEvent(AppBridgeEvent event) {
    if (!_events.isClosed) _events.add(event);
  }

  @override
  Stream<AppBridgeEvent> subscribeEvents() => _events.stream;

  @override
  void supplyL0bCredential(String requestId, String password) {
    suppliedL0bCredentials.add((requestId: requestId, password: password));
  }

  @override
  void declineL0bCredential(String requestId) {
    declinedL0bRequestIds.add(requestId);
  }

  @override
  void declineL0bCredentialTransient(String requestId) {
    declinedTransientL0bRequestIds.add(requestId);
  }

  @override
  void prepareManualRetry() {
    prepareManualRetryCalls++;
  }

  @override
  Future<BridgeLoginOutcome> login(String username, String password) async {
    await loginPause?.pause();
    if (loginError != null) throw loginError!;
    savedSession = true;
    return loginOutcome ??
        BridgeLoginOutcome(
          readiness: LoginReadiness.allReady,
          routes: const <BridgeRouteLoginResult>[],
          profile: UserProfile(username: username, name: '测试同学'),
        );
  }

  @override
  Future<BootstrapData> activateAccount({
    required String accountId,
    required String expectedIdentity,
    required List<int> accountKey,
  }) async {
    return _activate(accountId, expectedIdentity);
  }

  Future<BootstrapData> _activate(
    String accountId,
    String expectedIdentity,
  ) async {
    await activatePause?.pause();
    final snapshot =
        activateSnapshot ??
        _bootstrapFactory?.call(accountId, expectedIdentity) ??
        sampleBootstrapData(
          accountId: expectedIdentity,
          mutationSeq: mutationSeq,
        );
    _bootstrapHomeTodos = snapshot.homeTodos;
    return snapshot;
  }

  @override
  Future<void> logout() async {
    logoutCalls++;
    savedSession = false;
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    if (!_events.isClosed) await _events.close();
  }

  @override
  void onNetworkChanged({required bool online}) {
    networkChangedCalls.add(online);
  }

  @override
  void onForegroundResumed({
    required Duration backgroundDuration,
    required bool networkChanged,
  }) {
    foregroundResumes.add((
      backgroundDuration: backgroundDuration,
      networkChanged: networkChanged,
    ));
  }

  @override
  Future<void> resetNetworkRouting() async {
    resetNetworkRoutingCalls++;
  }

  @override
  void bindAccountGeneration({
    required int generation,
    required bool retainSession,
    String? expectedUsername,
  }) {
    boundGeneration = generation;
    boundRetainSession = retainSession;
    boundExpectedUsername = expectedUsername;
  }

  @override
  void revokeAccountGeneration() {
    revokeGenerationCalls++;
  }

  @override
  Future<void> reauthenticateIbuaa(String username, String password) async {}
  bool _rawDiagnosticsEnabled = true;
  @override
  Future<String> exportRawDiagnostics() async => '{}';

  @override
  bool rawDiagnosticsEnabled() => _rawDiagnosticsEnabled;

  @override
  void setRawDiagnosticsEnabled(bool enabled) {
    _rawDiagnosticsEnabled = enabled;
  }

  @override
  Future<AccountScope> accountScope() async => _scope;

  @override
  Future<AccountScope> setCampusPreference(CampusPreference preference) async {
    _scope = AccountScope(
      academic: _scope.academic,
      detectedCampus: _scope.detectedCampus,
      campusPreference: preference,
    );
    return _scope;
  }

  @override
  Future<Object?> readLocalCoreSlot(CoreSlotId id, {String? scopeKey}) async {
    localReadCoreSlots.add(id);
    if (onReadLocalCoreSlot != null) {
      return onReadLocalCoreSlot!(id, scopeKey: scopeKey);
    }
    if (id == CoreSlotId.importedSchedule && scopeKey != null) {
      if (localImportedSchedules.containsKey(scopeKey)) {
        return localImportedSchedules[scopeKey];
      }
    }
    if (localCoreData.containsKey(id)) return localCoreData[id];
    if (localCoreFallsThroughToFetch) {
      return fetchCoreSlot(id, scopeKey: scopeKey);
    }
    if (id == CoreSlotId.homeTodos) return _bootstrapHomeTodos;
    return null;
  }

  @override
  Future<Object?> fetchCoreSlot(
    CoreSlotId id, {
    String? scopeKey,
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) async {
    fetchedCoreSlots.add(id);
    await corePauseFor?.call(id)?.pause();
    if (cancellation?.isCancelled == true) return null;
    if (onFetchCoreSlotWithScope != null) {
      return onFetchCoreSlotWithScope!(
        id,
        scopeKey,
        forceRefresh,
        cancellation,
      );
    }
    if (onFetchCoreSlot != null) {
      return onFetchCoreSlot!(id, forceRefresh, cancellation);
    }
    if (id == CoreSlotId.importedSchedule && scopeKey != null) {
      importedScheduleRequests.add(scopeKey);
      return remoteImportedSchedules[scopeKey];
    }
    if (remoteCoreData.containsKey(id)) return remoteCoreData[id];
    return defaultCoreValue(id);
  }

  @override
  Future<Object?> readLocalDynamicSlot(DynamicResourceKey key) async =>
      onReadLocalDynamicSlot?.call(key) ?? localDynamicData[key];

  @override
  Future<Object?> fetchDynamicSlot(
    DynamicResourceKey key, {
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) async {
    cancellation?.addListener(() => cancelledDynamicKeys.add(key));
    fetchedDynamicSlots.add(key);
    await dynamicPauseFor?.call(key)?.pause();
    if (cancellation?.isCancelled == true) return null;
    if (onFetchDynamicSlot != null) {
      return onFetchDynamicSlot!(key, forceRefresh, cancellation);
    }
    if (remoteDynamicData.containsKey(key)) return remoteDynamicData[key];
    return defaultDynamicValue(key);
  }

  Object? defaultDynamicValue(DynamicResourceKey key) => switch (key) {
    LibraryLoansKey() => ReadResult<LibraryLoans>(
      data: const LibraryLoans(entries: <LibraryLoan>[], total: 0),
      resolvedRoute: ConnectionMode.direct,
      evidence: DataEvidence(
        accountId: accountId,
        origin: DataOrigin.online,
        fetchedAt: DateTime.now(),
        complete: true,
        savedForOffline: false,
      ),
    ),
    ClassroomsKey() => const ReadResult<BridgeClassroomQuery>(
      data: BridgeClassroomQuery(
        code: 0,
        message: '',
        floors: <BridgeClassroomFloor>[],
      ),
      resolvedRoute: ConnectionMode.direct,
    ),
    ClassroomDetailKey(:final date) => ReadResult<ClassroomDetail>(
      data: ClassroomDetail(
        code: 0,
        message: '',
        campusName: '',
        buildingName: '',
        roomName: '',
        capacity: null,
        weekLabel: '',
        anchorDate: date,
        weekdays: const <String>[],
        sessions: const <ClassroomCourseSession>[],
      ),
      resolvedRoute: ConnectionMode.direct,
    ),
    LibbookLibrariesKey() => const ReadResult<List<LibBookLibrary>>(
      data: <LibBookLibrary>[],
      resolvedRoute: ConnectionMode.direct,
    ),
    LibbookAreasKey() => const ReadResult<List<LibBookArea>>(
      data: <LibBookArea>[],
      resolvedRoute: ConnectionMode.direct,
    ),
    LibbookAreaDetailKey(:final areaId) => ReadResult<LibBookAreaSchedule>(
      data: LibBookAreaSchedule(
        id: areaId,
        name: '',
        days: const <LibBookDaySchedule>[],
      ),
      resolvedRoute: ConnectionMode.direct,
    ),
    LibbookSeatsKey() => const ReadResult<List<LibBookSeat>>(
      data: <LibBookSeat>[],
      resolvedRoute: ConnectionMode.direct,
    ),
    LibbookBookingsKey(:final page, :final limit) =>
      ReadResult<LibBookBookingsPage>(
        data: LibBookBookingsPage(
          complete: true,
          bookings: const <LibBookBooking>[],
          page: page,
          limit: limit,
          total: 0,
        ),
        resolvedRoute: ConnectionMode.direct,
        pagination: PageInfo(page: page, size: limit, total: 0),
      ),
    YgdkRecordsKey(:final page, :final size) => ReadResult<YgdkRecordsPage>(
      data: YgdkRecordsPage(
        content: const <YgdkRecord>[],
        total: 0,
        page: page,
        size: size,
        hasMore: false,
      ),
      resolvedRoute: ConnectionMode.direct,
      pagination: PageInfo(page: page, size: size, total: 0, hasMore: false),
    ),
    CgyySitesKey() => const ReadResult<List<CgyyVenueSite>>(
      data: <CgyyVenueSite>[],
      resolvedRoute: ConnectionMode.direct,
    ),
    CgyyDayKey(:final siteId, :final date) => ReadResult<CgyyDayInfo>(
      data: CgyyDayInfo(
        venueSiteId: siteId,
        reservationDate: date,
        availableDates: const <String>[],
        timeSlots: const <CgyyTimeSlot>[],
        spaces: const <CgyySpaceAvailability>[],
      ),
      resolvedRoute: ConnectionMode.direct,
    ),
    CgyyOrderDetailKey(:final orderId) => ReadResult<CgyyOrder>(
      data: CgyyOrder(
        id: orderId,
        cancelEligibility: ActionEligibility.unknown,
      ),
      resolvedRoute: ConnectionMode.direct,
    ),
    CgyyOrdersKey(:final page, :final size) => ReadResult<CgyyOrdersPage>(
      data: CgyyOrdersPage(
        complete: true,
        content: const <CgyyOrder>[],
        totalElements: 0,
        totalPages: 0,
        size: size,
        number: page,
      ),
      resolvedRoute: ConnectionMode.direct,
      pagination: PageInfo(
        page: page + 1,
        size: size <= 0 ? 1 : size,
        total: 0,
      ),
    ),
    BykcCoursesKey(:final page, :final size) =>
      ReadResult<BykcCourseCatalogPage>(
        data: BykcCourseCatalogPage(
          complete: true,
          content: const <BykcCourseCatalogItem>[],
          totalElements: 0,
          totalPages: 0,
          size: size,
          number: page,
        ),
        resolvedRoute: ConnectionMode.direct,
        pagination: PageInfo(
          page: page,
          size: size <= 0 ? 1 : size,
          total: 0,
          totalPages: 0,
        ),
        evidence: DataEvidence(
          accountId: accountId,
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: true,
          savedForOffline: false,
        ),
      ),
    BykcCourseDetailKey(:final courseId) => ReadResult<BykcCourseFullDetail>(
      data: BykcCourseFullDetail(
        course: BykcCourseCatalogItem(
          course: BykcCourse(
            id: courseId,
            courseName: '',
            status: BykcCourseStatus.available,
            selectEligibility: ActionEligibility.unknown,
            deselectEligibility: ActionEligibility.unknown,
          ),
          audienceCampuses: const <String>[],
          hasSignPoints: false,
        ),
        audienceColleges: const <String>[],
        audienceTerms: const <String>[],
        audienceGroups: const <String>[],
      ),
      resolvedRoute: ConnectionMode.direct,
    ),
    BykcChosenDetailKey() =>
      const ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>(
        data: (null, null),
        resolvedRoute: ConnectionMode.direct,
      ),
    BykcStatisticsKey() => const ReadResult<BykcStatistics>(
      data: BykcStatistics(categories: <BykcStatistic>[]),
      resolvedRoute: ConnectionMode.direct,
    ),
    BykcProfileKey() => const ReadResult<BykcUserProfile>(
      data: BykcUserProfile(id: 0),
      resolvedRoute: ConnectionMode.direct,
    ),
    ExamArrangementKey(:final term) => ReadResult<ExamArrangement>(
      data: const ExamArrangement(arranged: <Exam>[], notArranged: <Exam>[]),
      resolvedRoute: ConnectionMode.direct,
      evidence: DataEvidence(
        accountId: accountId,
        origin: DataOrigin.online,
        fetchedAt: DateTime.now(),
        complete: true,
        savedForOffline: false,
        scopeTerm: term,
      ),
    ),
    GradesTermKey(:final term) => ReadResult<GradeData>(
      data: GradeData(termCode: term, grades: const <Grade>[]),
      resolvedRoute: ConnectionMode.direct,
    ),
    GradesOverviewKey() => const ReadResult<GradeOverview>(
      data: GradeOverview(
        graduate: false,
        grades: <Grade>[],
        terms: <GradeTermStatistics>[],
      ),
      resolvedRoute: ConnectionMode.direct,
    ),
    SpocDetailKey(:final assignmentId) => ReadResult<SpocAssignmentDetail>(
      data: SpocAssignmentDetail(
        assignmentId: assignmentId,
        courseId: '',
        courseName: '',
        title: '',
        submissionStatus: SpocSubmissionStatus.unknown,
        submissionStatusText: '',
        submitModes: const <String>[],
        allowedExtensions: const <String>[],
        isGroupAssignment: false,
      ),
      resolvedRoute: ConnectionMode.direct,
    ),
    JudgeSummariesKey() => const ReadResult<List<JudgeAssignmentSummary>>(
      data: <JudgeAssignmentSummary>[],
      resolvedRoute: ConnectionMode.direct,
    ),
    JudgeDetailKey(:final courseId, :final assignmentId) =>
      ReadResult<JudgeAssignmentDetail>(
        data: JudgeAssignmentDetail(
          courseId: courseId,
          courseName: '',
          assignmentId: assignmentId,
          title: '',
          totalProblems: 0,
          submittedCount: 0,
          submissionStatus: JudgeSubmissionStatus.unknown,
          submissionStatusText: '',
          problems: const <JudgeProblem>[],
        ),
        resolvedRoute: ConnectionMode.direct,
      ),
    ScheduleWeekKey() => const ReadResult<WeeklySchedule>(
      data: WeeklySchedule(
        arrangedList: <CourseClass>[],
        code: '',
        name: '',
        sectionTimes: <SectionTime>[],
      ),
      resolvedRoute: ConnectionMode.direct,
    ),
    ScheduleWeeksKey() => const ReadResult<List<Week>>(
      data: <Week>[],
      resolvedRoute: ConnectionMode.direct,
    ),
    SigninAttendanceCoursesKey(:final termCode) =>
      ReadResult<SigninAttendanceCourses>(
        data: SigninAttendanceCourses(
          terms: const <SigninTerm>[],
          selectedTermCode: termCode ?? '',
          courses: const <SigninCourse>[],
        ),
        resolvedRoute: ConnectionMode.direct,
      ),
    SigninCourseAttendanceKey(:final courseId) =>
      ReadResult<SigninCourseAttendance>(
        data: SigninCourseAttendance(
          courseId: courseId,
          records: const <SigninAttendanceRecord>[],
          totalCount: 0,
          attendedCount: 0,
          absentCount: 0,
          unknownCount: 0,
        ),
        resolvedRoute: ConnectionMode.direct,
      ),
    RepairListKey(:final kind) => ReadResult<RepairPage>(
      data: RepairPage(kind: kind, items: const <RepairRecord>[]),
      resolvedRoute: ConnectionMode.direct,
    ),
    DormitoryKey() => const ReadResult<DormitorySnapshot>(
      data: DormitorySnapshot(
        dormitory: DormitoryInfo(
          campus: '',
          area: '',
          building: '',
          floor: '',
          room: '',
          bed: '',
          bedCode: '',
        ),
        meters: <ElectricityMeter>[],
      ),
      resolvedRoute: ConnectionMode.direct,
    ),
    HealthCloudKey(:final year) => ReadResult<HealthCloudPage>(
      data: HealthCloudPage(
        years: const <HealthCloudYear>[],
        selectedYear: year,
      ),
      resolvedRoute: ConnectionMode.direct,
    ),
    IhomeConfigKey() => const ReadResult<IhomeConfig>(
      data: IhomeConfig(
        supportEnabled: false,
        supportLabel: '',
        appealTitle: '我要提诉求',
        appealPrompt: '',
        openToUsersEnabled: false,
        anonymousEnabled: false,
        distributionDepartment: null,
        categories: <IhomeCategory>[],
      ),
      resolvedRoute: ConnectionMode.direct,
    ),
  };

  List<SpocCourse>? remoteSpocCourses;
  String? importedScheduleTermOverride;

  Object? defaultCoreValue(CoreSlotId id) => switch (id) {
    CoreSlotId.campusProfile => UserSummary(username: accountId),
    CoreSlotId.portalIdentity => PortalProfile(
      identity: '本科生',
      department: '计算机学院',
      fetchedAt: DateTime.utc(2026, 9, 21).millisecondsSinceEpoch ~/ 1000,
    ),
    CoreSlotId.campusMetrics => const CampusMetrics(
      networkBalance: null,
      cardBalance: null,
      unreadMail: null,
      borrowedBooks: null,
      cloudStorageRemaining: null,
    ),
    CoreSlotId.networkUsage => NetworkUsage(
      products: const [],
      remainingExcludesPackages: true,
      fetchedAt: DateTime.utc(2026, 9, 21).millisecondsSinceEpoch ~/ 1000,
    ),
    CoreSlotId.evaluation => ReadResult<EvaluationCoursesResponse>(
      data: const EvaluationCoursesResponse(
        failedScopes: <String>[],
        courses: <EvaluationCourse>[],
        progress: EvaluationProgress(
          totalCourses: 0,
          evaluatedCourses: 0,
          pendingCourses: 0,
        ),
      ),
      resolvedRoute: ConnectionMode.direct,
      evidence: DataEvidence(
        accountId: accountId,
        origin: DataOrigin.online,
        fetchedAt: DateTime.now(),
        complete: true,
        savedForOffline: true,
      ),
    ),
    CoreSlotId.ygdk => const ReadResult<YgdkOverview>(
      data: YgdkOverview(
        complete: true,
        retainedCounts: false,
        summary: YgdkTermSummary(termCount: 0, termCountUnobserved: false),
        classifyId: 0,
        classifyName: '',
        defaultItemId: 0,
        defaultItemName: '',
        items: <YgdkItem>[],
      ),
      resolvedRoute: ConnectionMode.direct,
    ),
    CoreSlotId.signinToday => const ReadResult<List<SigninClass>>(
      data: <SigninClass>[],
      resolvedRoute: ConnectionMode.direct,
    ),
    CoreSlotId.cgyyOrders => const ReadResult<CgyyOrdersPage>(
      data: CgyyOrdersPage(
        complete: true,
        content: <CgyyOrder>[],
        totalElements: 0,
        totalPages: 0,
        size: 20,
        number: 0,
      ),
      resolvedRoute: ConnectionMode.direct,
      pagination: PageInfo(page: 1, size: 20, total: 0),
    ),
    CoreSlotId.bykcChosen => const ReadResult<List<BykcChosenCourse>>(
      data: <BykcChosenCourse>[],
      resolvedRoute: ConnectionMode.direct,
    ),
    CoreSlotId.exams => const ReadResult<ExamArrangement>(
      data: ExamArrangement(arranged: <Exam>[], notArranged: <Exam>[]),
      resolvedRoute: ConnectionMode.direct,
    ),
    CoreSlotId.examTerms => const ReadResult<List<Term>>(
      data: <Term>[],
      resolvedRoute: ConnectionMode.direct,
    ),
    CoreSlotId.grades => const ReadResult<GradeData>(
      data: GradeData(termCode: '', grades: <Grade>[]),
      resolvedRoute: ConnectionMode.direct,
    ),
    CoreSlotId.spocAssignments => const ReadResult<SpocAssignments>(
      data: SpocAssignments(
        termCode: '',
        assignments: <SpocAssignmentSummary>[],
      ),
      resolvedRoute: ConnectionMode.direct,
    ),
    CoreSlotId.judgeSummaries => const ReadResult<List<JudgeAssignmentSummary>>(
      data: <JudgeAssignmentSummary>[],
      resolvedRoute: ConnectionMode.direct,
    ),
    CoreSlotId.scheduleToday => ReadResult<BridgeTodaySchedule>(
      data: BridgeTodaySchedule(
        classes: const <TodayClass>[],
        date: homeDateKey(homeCampusTime(DateTime.now())),
      ),
      resolvedRoute: ConnectionMode.direct,
      evidence: DataEvidence(
        accountId: accountId,
        origin: DataOrigin.online,
        fetchedAt: DateTime.now(),
        complete: true,
        savedForOffline: true,
        scopeDate: homeDateKey(homeCampusTime(DateTime.now())),
      ),
    ),
    CoreSlotId.scheduleWeek => const ReadResult<WeeklySchedule>(
      data: WeeklySchedule(
        arrangedList: <CourseClass>[],
        code: '',
        name: '',
        sectionTimes: <SectionTime>[],
      ),
      resolvedRoute: ConnectionMode.direct,
    ),
    CoreSlotId.scheduleWeeks => const ReadResult<List<Week>>(
      data: <Week>[],
      resolvedRoute: ConnectionMode.direct,
    ),
    CoreSlotId.scheduleTerms => const ReadResult<List<Term>>(
      data: <Term>[],
      resolvedRoute: ConnectionMode.direct,
    ),
    CoreSlotId.spocCourses => remoteSpocCourses ?? const <SpocCourse>[],
    CoreSlotId.importedSchedule => const <BridgeCourseHubWeek>[],
    CoreSlotId.homeTodos => _bootstrapHomeTodos ?? const <HomeTodo>[],
    CoreSlotId.courseHub => const CourseHubSnapshot(sources: {}),
  };

  Future<ActionResult> _runWrite(
    WriteOperation op, [
    Future<ActionResult>? Function()? handler,
  ]) async {
    writeOperations.add(op);
    final result = handler?.call();
    if (result != null) return result;
    if (onWrite != null) return onWrite!(op);
    return ActionResult(operation: op, success: true, message: '合成成功');
  }

  @override
  Future<ActionResult> bykcSelectCourse(int courseId) => _runWrite(
    WriteOperation.bykcSelectCourse,
    () => onBykcSelect?.call(courseId),
  );

  @override
  Future<ActionResult> bykcDeselectCourse(int courseId) => _runWrite(
    WriteOperation.bykcDeselectCourse,
    () => onBykcDeselect?.call(courseId),
  );

  @override
  Future<ActionResult> bykcSignCourse({
    required int courseId,
    required BykcSignKind kind,
    double? lat,
    double? lng,
  }) => _runWrite(
    WriteOperation.bykcSignCourse,
    () => onBykcSign?.call(courseId: courseId, kind: kind, lat: lat, lng: lng),
  );

  @override
  ScannedSigninQr parseSigninScanQr(String raw) =>
      onParseSigninScanQr?.call(raw) ??
      const ScannedSigninQr(courseId: '1', timestamp: '2026-09-21T08:00:00Z');

  @override
  Future<SigninScanHandle> prepareSigninScan() async =>
      onPrepareSigninScan?.call() ?? FakeSigninScanHandle();

  @override
  Future<ActionResult> libbookReserve(LibbookReserveAction action) => _runWrite(
    WriteOperation.libbookReserve,
    () => onLibbookReserve?.call(action),
  );

  @override
  Future<ActionResult> libbookCancelBooking(LibbookCancelAction action) =>
      _runWrite(
        WriteOperation.libbookCancelBooking,
        () => onLibbookCancelBooking?.call(action),
      );

  @override
  Future<ActionResult> libraryLoanRenew(
    LibraryLoanRenewRequest request, {
    ConnectionMode? expectedRoute,
  }) => _runWrite(
    WriteOperation.libraryLoanRenew,
    () => onLibraryLoanRenew?.call(request.loanId),
  );

  @override
  Future<ActionResult> ygdkSubmit(YgdkSubmitInput input) =>
      _runWrite(WriteOperation.ygdkSubmit, () => onYgdkSubmit?.call(input));

  @override
  Future<ActionResult> cgyySubmitReservation(
    CgyySubmitInput input, {
    ConnectionMode? expectedRoute,
  }) => _runWrite(
    WriteOperation.cgyySubmitReservation,
    () => onCgyySubmitReservation?.call(input),
  );

  @override
  Future<ActionResult> cgyyCancelOrder(int orderId) => _runWrite(
    WriteOperation.cgyyCancelOrder,
    () => onCgyyCancelOrder?.call(orderId),
  );

  @override
  Future<HangzhouCgyyCaptcha> hangzhouCgyyCaptcha() async =>
      HangzhouCgyyCaptcha(
        challengeId: 'challenge-1',
        originalImage: Uint8List(4),
        jigsawImage: Uint8List(4),
      );

  @override
  Future<ActionResult> hangzhouCgyySubmitReservation(
    HangzhouCgyySubmitInput input,
  ) => _runWrite(
    WriteOperation.hangzhouCgyySubmitReservation,
    () => onHangzhouCgyySubmitReservation?.call(input),
  );

  @override
  Future<ActionResult> hangzhouCgyyCancelOrder({
    required int orderId,
    required String reason,
  }) => _runWrite(
    WriteOperation.hangzhouCgyyCancelOrder,
    () => onHangzhouCgyyCancelOrder?.call(orderId: orderId, reason: reason),
  );

  @override
  Future<ActionResult> evaluationSubmitCourses(
    List<EvaluationSubmitTarget> targets,
  ) => _runWrite(
    WriteOperation.evaluationSubmitCourses,
    () => onEvaluationSubmitCourses?.call(targets),
  );

  @override
  Future<ActionResult> spocSubmitAssignment({
    required SpocSubmitAction action,
    required String path,
    required String name,
  }) => _runWrite(
    WriteOperation.spocSubmitAssignment,
    () => onSpocSubmitAssignment?.call(action: action, path: path, name: name),
  );

  @override
  Future<void> ihomeSetReaction({
    required int id,
    required IhomeReaction reaction,
    required bool enabled,
    required ConnectionMode expectedRoute,
  }) async {}

  @override
  Future<List<UiError?>> cloudPrintUpload({
    required List<PrintSource> files,
    required PrintOptions options,
  }) async => List<UiError?>.filled(files.length, null);

  @override
  Future<List<UiError?>> cloudPrintDelete({
    required bool scans,
    required List<String> ids,
  }) async => List<UiError?>.filled(ids.length, null);

  @override
  Future<ActionResult> bhpanWrite(BhpanMutation request) =>
      _runWrite(WriteOperation.bhpan);

  @override
  Future<ActionResult> bhpanUpload({
    required String parent,
    required String path,
    required String name,
  }) => _runWrite(WriteOperation.bhpan);

  @override
  Future<void> setCourseHubLink({
    required String term,
    required String courseId,
    required bool linked,
  }) async {
    final set = judgeOverridesByTerm.putIfAbsent(term, () => <String>[]);
    if (linked) {
      set.remove(courseId);
    } else if (!set.contains(courseId)) {
      set.add(courseId);
    }
  }

  @override
  Future<BridgeCacheUsage> cacheUsage() async =>
      fakeCacheUsage ??
      const BridgeCacheUsage(
        entryCount: 0,
        contentBytes: 0,
        databaseBytes: 0,
        reusableBytes: 0,
        softLimitBytes: 0,
        hardLimitBytes: 0,
      );

  @override
  Future<CacheClearOutcome> clearBusinessCache() async {
    clearBusinessCacheCalls++;
    return CacheClearOutcome(usage: await cacheUsage(), compacted: true);
  }

  @override
  Future<List<String>> readJudgeOverrides({required String term}) async =>
      List<String>.unmodifiable(judgeOverridesByTerm[term] ?? const <String>[]);

  @override
  Future<GradeComparison> compareAndUpdateUndergraduateGradeBaseline({
    required ConnectionMode route,
    required String termCode,
    required String termName,
    required GradeData data,
  }) async {
    gradeChecks.add(termCode);
    return GradeComparison(
      baseline: GradeScoreBaseline(
        termCode: termCode,
        termName: termName,
        scores: const [],
      ),
      notice: gradeNotices[termCode],
    );
  }

  @override
  Future<List<GradeComparison>> compareAndUpdateGraduateGradeBaselines({
    required ConnectionMode route,
    required GradeOverview data,
  }) async {
    gradeChecks.addAll(data.terms.map((t) => t.termCode));
    return [
      for (final term in data.terms)
        GradeComparison(
          baseline: GradeScoreBaseline(
            termCode: term.termCode,
            termName: term.termName,
            scores: const [],
          ),
          notice: gradeNotices[term.termCode],
        ),
    ];
  }

  @override
  Future<GradeComparison> compareAndUpdateGradeBaseline({
    required ConnectionMode route,
    required GradeScoreBaseline baseline,
    required GradeBaselineDegree degree,
  }) async => GradeComparison(
    baseline: baseline,
    notice: gradeNotices[baseline.termCode],
  );

  List<SeededGradeBaseline> gradeScoreBaselines = const [];
  Object? gradeScoreBaselinesError;
  List<GradeScoreNotice> pendingBackgroundGradeEvents = [];
  Object? consumeBackgroundGradeEventsError;
  final List<({String configDir, String accountId, int keyLength})>
  consumedBackgroundGradeEventCalls = [];

  @override
  Future<List<SeededGradeBaseline>> listGradeScoreBaselines() async {
    if (gradeScoreBaselinesError case final error?) {
      throw error;
    }
    return List<SeededGradeBaseline>.of(gradeScoreBaselines);
  }

  @override
  Future<List<GradeScoreNotice>> consumeBackgroundGradeEvents({
    required String configDir,
    required String accountId,
    required List<int> notificationsDbKey,
  }) async {
    if (consumeBackgroundGradeEventsError case final error?) {
      throw error;
    }
    consumedBackgroundGradeEventCalls.add((
      configDir: configDir,
      accountId: accountId,
      keyLength: notificationsDbKey.length,
    ));
    final items = List<GradeScoreNotice>.of(pendingBackgroundGradeEvents);
    pendingBackgroundGradeEvents.clear();
    return items;
  }

  List<BridgeLocalReminderItem> localReminders = const [];
  Future<List<BridgeLocalReminderItem>> Function(
    AgendaQuery query,
    ConnectionMode? route,
  )?
  onProjectLocalReminders;

  @override
  Future<List<BridgeLocalReminderItem>> projectLocalReminders({
    required BridgeAgendaStore agenda,
    required BridgeAgendaQuery query,
    ConnectionMode? route,
  }) async => localReminders;
  @override
  Future<List<BridgeLocalReminderItem>> projectAccountLocalReminders({
    required AgendaQuery query,
    ConnectionMode? route,
  }) async => onProjectLocalReminders != null
      ? onProjectLocalReminders!(query, route)
      : localReminders;
  @override
  Future<BootstrapData> activateEphemeralAccount({
    required String accountId,
    required String expectedIdentity,
  }) async {
    ephemeral = true;
    return _activate(accountId, expectedIdentity);
  }

  @override
  Future<CampusAccountSnapshot> readCachedCampusAccount() async =>
      cachedCampusAccount;

  @override
  Future<ReadResult<FinanceIncomes>?> readCachedFinance() async =>
      cachedFinance;

  @override
  Future<ReadResult<FinanceIncomes>> fetchFinanceIncomes() async =>
      cachedFinance ??
      ReadResult(
        data: FinanceIncomes(entries: const [], total: 0),
        resolvedRoute: ConnectionMode.direct,
        evidence: DataEvidence(
          accountId: 'fixture',
          complete: true,
          fetchedAt: DateTime.now(),
          origin: DataOrigin.online,
          savedForOffline: true,
        ),
      );

  @override
  Future<ReadResult<FinancePrivateReimbursements>?>
  readCachedFinancePrivateReimbursements() async =>
      cachedFinancePrivateReimbursements;

  @override
  Future<ReadResult<FinancePrivateReimbursements>>
  fetchFinancePrivateReimbursements() async =>
      cachedFinancePrivateReimbursements ??
      ReadResult(
        data: FinancePrivateReimbursements(entries: const [], total: 0),
        resolvedRoute: ConnectionMode.direct,
        evidence: DataEvidence(
          accountId: 'fixture',
          complete: true,
          fetchedAt: DateTime.now(),
          origin: DataOrigin.online,
          savedForOffline: true,
        ),
      );

  @override
  Future<ReadResult<HealthCloudPage>> fetchHealthCloudPage({
    String? year,
  }) async => ReadResult(
    data: HealthCloudPage(years: const [], selectedYear: year),
    resolvedRoute: ConnectionMode.direct,
  );

  @override
  Future<ReadResult<DormitorySnapshot>> fetchDormitorySnapshot() async =>
      const ReadResult(
        resolvedRoute: ConnectionMode.direct,
        data: DormitorySnapshot(
          dormitory: DormitoryInfo(
            campus: 'fixture-campus',
            area: 'fixture-area',
            building: 'fixture-building',
            floor: '1',
            room: '101',
            bed: '1',
            bedCode: 'fixture-bed-code',
          ),
          meters: [],
          meterNotice: null,
        ),
      );

  @override
  Future<HomeTodoProjection?> projectHomeTodos({
    required HomeTodoRequest request,
  }) async {
    final todos = await onProjectHomeTodos?.call(request);
    return todos == null ? null : HomeTodoProjection(todos);
  }

  @override
  Future<ReadResult<String>> signinQr(
    String courseId, {
    int offsetMs = 0,
  }) async => ReadResult<String>(data: 'signin:$courseId:$offsetMs');

  @override
  Future<BykcCourseImage> bykcCourseImage(String src) async => BykcCourseImage(
    bytes: Uint8List.fromList(const <int>[
      0x89,
      0x50,
      0x4E,
      0x47,
      0x0D,
      0x0A,
      0x1A,
      0x0A,
    ]),
    contentType: 'image/png',
  );

  @override
  Future<ReadResult<CgyyPurposeTypes>> cgyyPurposeTypes({
    bool forceRefresh = false,
  }) async => const ReadResult<CgyyPurposeTypes>(
    data: CgyyPurposeTypes(
      items: <CgyyPurposeType>[CgyyPurposeType(key: 1, name: '学术研讨')],
      source: CgyyPurposeSource.upstream,
    ),
    resolvedRoute: ConnectionMode.direct,
  );

  List<BridgeCachedDormitoryMeter> cachedDormitoryMeters = const [];
  Object? cachedDormitoryMetersError;

  @override
  Future<List<BridgeCachedDormitoryMeter>> readCachedDormitoryMeters() async {
    if (cachedDormitoryMetersError case final error?) {
      throw error;
    }
    return List<BridgeCachedDormitoryMeter>.of(cachedDormitoryMeters);
  }

  @override
  Future<CgyyLockDisplaySession> openCgyyLockDisplay() async =>
      _FakeCgyyLockDisplaySession();

  @override
  UndergraduateGradeStatistics combineUndergraduateStatistics(
    List<UndergraduateGradeStatistics> terms,
  ) {
    var courseCount = 0;
    double? totalCredits;
    var participatingCredits = 0.0;
    var gpaPointsSum = 0.0;
    var weightedScoreSum = 0.0;
    var arithmeticScoreSum = 0.0;
    var scoredCourseCount = 0;
    for (final term in terms) {
      courseCount += term.courseCount;
      if (term.totalCredits case final credits?) {
        totalCredits = (totalCredits ?? 0.0) + credits;
      }
      participatingCredits += term.participatingCredits;
      gpaPointsSum += term.gpaPointsSum;
      weightedScoreSum += term.weightedScoreSum;
      arithmeticScoreSum += term.arithmeticScoreSum;
      scoredCourseCount += term.scoredCourseCount;
    }
    double? round2(double value) =>
        value.isFinite ? (value * 100).roundToDouble() / 100 : null;
    return UndergraduateGradeStatistics(
      courseCount: courseCount,
      totalCredits: totalCredits == null ? null : round2(totalCredits),
      gpa: participatingCredits > 0
          ? round2(gpaPointsSum / participatingCredits)
          : null,
      weightedAverage: participatingCredits > 0
          ? round2(weightedScoreSum / participatingCredits)
          : null,
      arithmeticAverage: scoredCourseCount > 0
          ? round2(arithmeticScoreSum / scoredCourseCount)
          : null,
      participatingCredits: participatingCredits,
      gpaPointsSum: gpaPointsSum,
      weightedScoreSum: weightedScoreSum,
      arithmeticScoreSum: arithmeticScoreSum,
      scoredCourseCount: scoredCourseCount,
    );
  }

  @override
  GradeStatistics combineGraduateStatistics(List<GradeStatistics> terms) {
    var points = 0.0;
    var scores = 0.0;
    var gpaCredits = 0.0;
    var averageCredits = 0.0;
    for (final term in terms) {
      if (term.gpa case final gpa?) {
        points += gpa * term.gpaCredits;
        gpaCredits += term.gpaCredits;
      }
      if (term.averageScore case final score?) {
        scores += score * term.averageCredits;
        averageCredits += term.averageCredits;
      }
    }
    return GradeStatistics(
      gpa: gpaCredits > 0 ? points / gpaCredits : null,
      averageScore: averageCredits > 0 ? scores / averageCredits : null,
      gpaCredits: gpaCredits,
      averageCredits: averageCredits,
    );
  }
}

final class _FakeCgyyLockDisplaySession implements CgyyLockDisplaySession {
  final _cancelled = StreamController<void>.broadcast(sync: true);

  @override
  Stream<void> get cancelled => _cancelled.stream;

  @override
  Future<CgyyLockDisplay> read() async => CgyyLockDisplay(code: '123456');

  @override
  void cancel() {
    if (!_cancelled.isClosed) unawaited(_cancelled.close());
  }
}
